# Helpers for test-launcher-app.R, test-launcher-poll.R and
# test-launcher-remote.R: the launcher app (inst/launcher) in this R, on this
# checkout's ravemanager, and the fixture its tests share (a build with a
# stand-in `rave`, a scratch HOME and a context with recorders).
#
# testthat sources every helper-*.R in this folder before the tests of any file
# here, testthat::test_file() on one file included (as CI runs them), so this
# file only defines functions. They use helper-fake-root.R's fake_root_state
# and fake_root_sources() when they are called.

# Skips the test without macOS or a package the launcher needs; otherwise
# loads this checkout's ravemanager
skip_without_launcher_packages <- function() {
  testthat::skip_if_not(identical(Sys.info()[["sysname"]], "Darwin"), "the launcher runs on macOS only")
  for (pkg in c("shiny", "shidashi", "processx", "httpuv", "later")) {
    # Loading shidashi can warn about its own imports (ellmer, S7); that is
    # this R's library, not the launcher
    suppressWarnings(requireNamespace(pkg, quietly = TRUE))
    testthat::skip_if_not_installed(pkg)
  }
  # The tests call ravemanager::: before any app environment exists, so this
  # checkout's ravemanager is loaded here, not left to the library's
  use_checkout_ravemanager()
}

# The repository's root
launcher_repo <- function() {
  normalizePath(file.path(fake_root_state$installer, "..", ".."))
}

# The launcher app's folder, inst/launcher
launcher_source <- function() {
  file.path(launcher_repo(), "inst", "launcher")
}

# This checkout's ravemanager in this R, from the library helper-fake-root.R
# builds, so the app's ravemanager::: calls reach the code under test
use_checkout_ravemanager <- function() {
  lib <- dirname(fake_root_sources()$ravemanager)
  loaded <- "ravemanager" %in% loadedNamespaces()
  if (loaded && !identical(
    normalizePath(getNamespaceInfo("ravemanager", "path")),
    normalizePath(file.path(lib, "ravemanager"))
  )) {
    unloadNamespace("ravemanager")
    loaded <- FALSE
  }
  if (!loaded) {
    loadNamespace("ravemanager", lib.loc = lib)
  }
  invisible(lib)
}

# The app's R/ files, sourced into an environment of their own as shidashi
# sources them into each page's environment. shidashi reads its views
# (shidashi::card() reads views/card.html) from the launcher's folder, as it
# does when the launcher runs (R/launcher-app.R); without that root it would
# make and read a template of its own in R_user_dir("shidashi", "data").
launcher_app_env <- function() {
  use_checkout_ravemanager()
  shidashi::template_settings$set(root_path = launcher_source())
  env <- new.env(parent = globalenv())
  for (file in sort(list.files(file.path(launcher_source(), "R"), pattern = "\\.R$", full.names = TRUE))) {
    sys.source(file, envir = env)
  }
  env
}

# ---- the fixture and the helpers of the launcher's tests ----

# A module's server function: the app's R/ files, then modules/<id>/server.R,
# in one environment
launcher_module_server <- function(app, id) {
  env <- new.env(parent = app)
  sys.source(file.path(launcher_source(), "modules", id, "server.R"), envir = env)
  env$server
}

# Kills a process and its process group
launcher_kill_group <- function(pid) {
  if (length(pid) == 1 && !is.na(pid)) {
    system2("/bin/kill", c("-KILL", "--", paste0("-", pid)), stdout = FALSE, stderr = FALSE)
    system2("/bin/kill", c("-KILL", pid), stdout = FALSE, stderr = FALSE)
  }
  invisible()
}

launcher_alive <- function(pid) {
  out <- suppressWarnings(system2("/bin/ps", c("-o", "stat=", "-p", pid), stdout = TRUE, stderr = FALSE))
  out <- trimws(out)
  length(out) == 1 && nzchar(out) && !startsWith(out, "Z")
}

launcher_pgid <- function(pid) {
  out <- suppressWarnings(system2("/bin/ps", c("-o", "pgid=", "-p", pid), stdout = TRUE, stderr = FALSE))
  suppressWarnings(as.integer(trimws(out[1])))
}

# Waits until `condition()` is TRUE; FALSE when `timeout` seconds pass first
wait_until <- function(condition, timeout = 30, interval = 0.2) {
  deadline <- Sys.time() + timeout
  repeat {
    if (isTRUE(condition())) {
      return(TRUE)
    }
    if (Sys.time() > deadline) {
      return(FALSE)
    }
    Sys.sleep(interval)
  }
}

# An R script that answers every request with HTTP 200. Its arguments are a
# marker (put on its command line, unused otherwise) and the port.
launcher_http_script <- function(dir) {
  path <- file.path(dir, "serve-http.R")
  writeLines(c(
    "args <- commandArgs(TRUE)",
    "srv <- serverSocket(as.integer(args[[2]]))",
    "repeat {",
    "  con <- socketAccept(srv, blocking = TRUE, open = 'r+')",
    "  try(readLines(con, n = 1), silent = TRUE)",
    "  try({ writeLines(c('HTTP/1.0 200 OK', 'Content-Type: text/plain', '', 'stand-in'), con, sep = '\\r\\n'); flush(con) }, silent = TRUE)",
    "  close(con)",
    "}"
  ), path)
  path
}

# Starts an HTTP server on `port` in a process group of its own, with `marker`
# on its command line; it is killed when the calling test ends
spawn_http_server <- function(dir, port, marker = "no-marker", env = parent.frame()) {
  process <- processx::process$new(
    file.path(R.home("bin"), "Rscript"),
    c("--vanilla", launcher_http_script(dir), marker, port),
    stdout = NULL, stderr = NULL, cleanup = FALSE
  )
  pid <- process$get_pid()
  withr::defer(launcher_kill_group(pid), envir = env)
  expect_true(wait_until(function() ravemanager:::port_answers(port, timeout = 1), 30))
  pid
}

# A GET of `path` on the local port, as text: the status line, the headers
# and the body. Sockets, never a URL function a proxy could intercept.
launcher_http_get <- function(port, path = "/", timeout = 60) {
  con <- socketConnection("127.0.0.1", port, open = "r+", blocking = TRUE, timeout = timeout)
  on.exit(close(con), add = TRUE)
  writeLines(c(sprintf("GET %s HTTP/1.0", path), "Host: 127.0.0.1", ""), con, sep = "\r\n")
  flush(con)
  paste(readLines(con, warn = FALSE), collapse = "\n")
}

# A build, a pkg profile and a scratch HOME for in-process tests, with a
# stand-in for <build>/bin/rave. The stand-in takes --log and --profile as the
# real one does (--log writes a header with its pid, then the output) and
# records each call (without --log) in fx$calls:
# - `session new` makes a session folder under the profile's session root and
#   prints its id, session-<now>-TST-NEW1, which it also writes to the file
#   RAVE_SESSION_ID_FILE names, when that is set;
# - `start --session <id> --host <host> --port <n> --no-browser` becomes an R
#   that serves
#   HTTP on the port with rave-pkg-start:<BuildId> on its command line;
# - `session stop <id>` stops the process server.dcf names, by its group, and
#   records Status: stopped;
# - `host job stop <job>` finds the job's session in jobs.dcf and does what
#   `session stop` does, printing "Stopped <job> (<session>)";
# - `--version` sleeps 30 s; `slow <name>` adds "start <name>" and, a second
#   later, "end <name>" to fx$order;
# - with RAVE_RESULT_FILE set, any call moves the outcome stage_result() put
#   in fx$result there, as `rave host` and `rave remote` write theirs.
# It names ravemanager:::host_command() as this repository's bin/rave does,
# which is how the launcher knows a build's `rave` takes `rave host`
# (stand_in_without_host() makes it an older build's).
new_launcher_fixture <- function(env = parent.frame()) {
  # launcher_paths() writes paths with single slashes; tempdir() can end in one
  tmp <- gsub("/+", "/", tempfile("launcher-app-"))
  withr::defer(unlink(tmp, recursive = TRUE), envir = env)
  build <- file.path(tmp, "apps rave", "r4.x")
  fx <- list(
    tmp = tmp,
    build = build,
    home = file.path(tmp, "scratch home"),
    rave = file.path(build, "bin", "rave"),
    calls = file.path(tmp, "calls.txt"),
    order = file.path(tmp, "order.txt"),
    result = file.path(tmp, "result-next.dcf"),
    build_id = sprintf("2026.12.%d%02d", Sys.getpid(), sample(10:99, 1)),
    user = Sys.info()[["user"]]
  )
  for (folder in c(file.path(build, c("bin", "library")), fx$home,
                   file.path(tmp, "share"), file.path(tmp, "data"))) {
    dir.create(folder, recursive = TRUE, showWarnings = FALSE)
  }
  # The build's library holds what a profile's library must, ravemanager and
  # rave, so the fixture's profile is one `rave --profile` takes
  for (pkg in c("ravemanager", "rave")) {
    dir.create(file.path(build, "library", pkg))
    writeLines(c(paste("Package:", pkg), "Version: 1.0"), file.path(build, "library", pkg, "DESCRIPTION"))
  }
  minor <- sprintf("%s.%s", R.version$major, strsplit(R.version$minor, ".", fixed = TRUE)[[1]][[1]])
  fx$r_version <- paste(R.version$major, R.version$minor, sep = ".")
  write.dcf(data.frame(
    BuildId = fx$build_id, Date = "2026-12-01", RVersion = fx$r_version, RMinor = minor,
    stringsAsFactors = FALSE
  ), file.path(build, "BUILD"))
  write.dcf(data.frame(
    BuildId = fx$build_id, RVersion = fx$r_version, Updated = "2026-12-14T15:31:02-05:00",
    UpdatedBy = "alice", Change = "rave install r-foo", stringsAsFactors = FALSE
  ), file.path(build, "UPDATED"))

  fx$profile <- file.path(tmp, "lab.dcf")
  fields <- c(
    "build/root" = build,
    "paths/library" = file.path(build, "library"),
    "paths/share_root" = file.path(tmp, "share"),
    "paths/runtime_root" = file.path(tmp, "runtime", "{user_md5}"),
    "paths/data" = file.path(tmp, "data", "data_dir"),
    "paths/raw" = file.path(tmp, "data", "raw_dir"),
    "paths/bids" = file.path(tmp, "data", "bids_dir")
  )
  write.dcf(matrix(unname(fields), nrow = 1, dimnames = list(NULL, names(fields))),
            fx$profile, width = 10000, keep.white = names(fields))
  # The session folder exists, as after a first `rave start`: its path is the
  # same before and after (a temporary folder can be behind a link)
  dir.create(as.character(ravemanager:::session_root_for_profile(fx$profile, user = fx$user)),
             recursive = TRUE, showWarnings = FALSE)
  fx$session_root <- as.character(ravemanager:::session_root_for_profile(fx$profile, user = fx$user))
  fx$logs <- file.path(fx$home, "Library", "Logs", "RAVE")

  serve <- launcher_http_script(tmp)
  writeLines(c(
    "#!/bin/bash",
    "# Takes `rave host`, as a bin/rave does that runs ravemanager:::host_command()",
    "log=''",
    "profile=''",
    "while [ $# -gt 0 ]; do",
    "  case \"$1\" in",
    "    --log) log=\"$2\"; shift 2 ;;",
    "    --profile) profile=\"$2\"; shift 2 ;;",
    "    *) break ;;",
    "  esac",
    "done",
    sprintf("printf '%%s|%%s\\n' \"$profile\" \"$*\" >> %s", shQuote(fx$calls)),
    sprintf("if [ -n \"${RAVE_RESULT_FILE:-}\" ] && [ -f %s ]; then mv %s \"$RAVE_RESULT_FILE\"; fi",
            shQuote(fx$result), shQuote(fx$result)),
    "if [ -n \"$log\" ]; then",
    "  mkdir -p \"$(dirname \"$log\")\"",
    "  printf '# command: rave %s\\n# pid: %s\\n' \"$*\" \"$$\" >> \"$log\"",
    "  exec >> \"$log\" 2>&1",
    "fi",
    "case \"$1\" in",
    "  session)",
    "    if [ \"$2\" = new ]; then",
    "      id=\"session-$(date +%y%m%d-%H%M%S)-TST-NEW1\"",
    sprintf("      mkdir -p %s/\"$id\"", shQuote(fx$session_root)),
    "      echo \"Loaded profile from: $profile\" >&2",
    "      [ -z \"${RAVE_SESSION_ID_FILE:-}\" ] || echo \"$id\" > \"$RAVE_SESSION_ID_FILE\"",
    "      echo \"$id\"",
    "    elif [ \"$2\" = stop ]; then",
    sprintf("      dcf=%s/\"Session-${3#session-}\"/server.dcf", shQuote(fx$logs)),
    "      pid=$(sed -n 's/^Pid: *//p' \"$dcf\")",
    "      kill -TERM -- \"-$pid\" 2>/dev/null || kill -TERM \"$pid\"",
    "      sed -i '' 's/^Status: .*/Status: stopped/' \"$dcf\"",
    "      echo \"Stopped $3\"",
    "    fi",
    "    ;;",
    "  host)",
    "    if [ \"$2 $3\" = 'job stop' ]; then",
    sprintf("      jobs=%s", shQuote(file.path(fx$home, "Library", "Application Support", "RAVE", "jobs.dcf"))),
    paste0(
      "      session=$(awk -v job=\"$4\" 'BEGIN { RS = \"\"; FS = \"\\n\" } ",
      "{ j = \"\"; m = \"\"; for (i = 1; i <= NF; i++) { if ($i ~ /^Job: /) j = substr($i, 6); ",
      "if ($i ~ /^Meta: /) m = substr($i, 7) } if (j == job) print m }' \"$jobs\")"
    ),
    sprintf("      dcf=%s/\"Session-${session#session-}\"/server.dcf", shQuote(fx$logs)),
    "      pid=$(sed -n 's/^Pid: *//p' \"$dcf\")",
    "      kill -TERM -- \"-$pid\" 2>/dev/null || kill -TERM \"$pid\"",
    "      sed -i '' 's/^Status: .*/Status: stopped/' \"$dcf\"",
    "      echo \"Stopped $4 ($session)\"",
    "    fi",
    "    ;;",
    "  start)",
    "    port=''",
    "    while [ $# -gt 0 ]; do",
    "      case \"$1\" in",
    "        --port) port=\"$2\"; shift 2 ;;",
    "        *) shift ;;",
    "      esac",
    "    done",
    sprintf("    exec %s --vanilla %s %s \"$port\"",
            shQuote(file.path(R.home("bin"), "Rscript")), shQuote(serve),
            paste0("rave-pkg-start:", fx$build_id)),
    "    ;;",
    "  --version) sleep 30; echo 'RAVE installer build (stand-in)' ;;",
    sprintf("  slow) echo \"start $2\" >> %s; sleep 1; echo \"end $2\" >> %s ;;",
            shQuote(fx$order), shQuote(fx$order)),
    "esac"
  ), fx$rave)
  Sys.chmod(fx$rave, "0755", use_umask = FALSE)

  # Every session process the stand-in started (its command line has this
  # fixture's marker, with or without a server.dcf) is stopped when the test
  # ends
  withr::defer({
    marker <- paste0("rave-pkg-start:", fx$build_id)
    pids <- suppressWarnings(system2("/usr/bin/pgrep", c("-f", marker), stdout = TRUE, stderr = FALSE))
    for (pid in suppressWarnings(as.integer(pids))) {
      if (!is.na(pid) && ravemanager:::process_has_marker(pid, marker)) {
        launcher_kill_group(pid)
      }
    }
  }, envir = env, priority = "first")
  fx
}

# The stand-in of `fx` as an older build's `rave`, which has no `rave host`
# (nor `rave remote`): it no longer names ravemanager:::host_command()
stand_in_without_host <- function(fx) {
  lines <- readLines(fx$rave)
  writeLines(lines[!grepl("ravemanager:::host_command(", lines, fixed = TRUE)], fx$rave)
  invisible(fx)
}

# The calls the stand-in recorded, as "<profile>|<arguments>"
stand_in_calls <- function(fx) {
  if (file.exists(fx$calls)) readLines(fx$calls) else character()
}

# Stages the outcome of the stand-in's next call with RAVE_RESULT_FILE set:
# `fields` (Status, Message and what else the command writes), a named
# character vector
stage_result <- function(fx, fields) {
  ravemanager:::write_state_dcf(fx$result, fields)
}

# A launcher context for the fixture, with the browser, Finder and the
# clipboard replaced by recorders: ctx$test_record has `opened` (URLs),
# `revealed` (Show in Finder), `open_paths` (folders opened) and `copied`.
# `build` NULL is a launcher without a build.
fixture_context <- function(app, fx, env = parent.frame(), build = fx$build) {
  record <- new.env(parent = emptyenv())
  record$opened <- character()
  record$revealed <- character()
  record$open_paths <- character()
  record$copied <- character()
  ctx <- app$new_launcher_context(
    build = build, home = fx$home, installer_profile = fx$profile,
    reveal = function(path) record$revealed <- c(record$revealed, path),
    open = function(path) record$open_paths <- c(record$open_paths, path),
    copy = function(text) record$copied <- c(record$copied, text)
  )
  withr::local_options(
    rave.launcher.context = ctx,
    browser = function(url) record$opened <- c(record$opened, url),
    .local_envir = env
  )
  ctx$test_record <- record
  ctx
}

server_dcf <- function(fx, id) {
  path <- file.path(fx$logs, paste0("Session-", sub("^session-", "", id)), "server.dcf")
  if (!file.exists(path)) {
    return(character())
  }
  record <- read.dcf(path)
  stats::setNames(as.vector(record), colnames(record))
}

iso_pattern <- "^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}[+-][0-9]{2}:[0-9]{2}$"

# `rave launcher ...` of a fake root, in the background and in a process group
# of its own, with the scratch environment run_rave() gives the script; output
# to a file. The process is killed (with its group) when the test ends.
start_rave_background <- function(fx, args, env = parent.frame()) {
  user <- Sys.info()[["user"]]
  vars <- c(
    HOME = fx$home,
    PATH = paste(c(fx$stub_bin, "/usr/bin", "/bin", "/usr/sbin", "/sbin"), collapse = ":"),
    TMPDIR = fx$tmpdir, USER = user, LOGNAME = user,
    R_LIBS_USER = file.path(fx$tmp, "no user library"),
    R_LIBS_SITE = file.path(fx$tmp, "no site library"),
    RAVE_RLIB = fx$rlib
  )
  proxies <- c("http_proxy", "https_proxy", "HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "all_proxy")
  vars[proxies] <- fake_root_dead_proxy
  output <- file.path(fx$tmp, sprintf("launcher-%s.out", format(Sys.time(), "%H%M%OS3")))
  process <- processx::process$new(
    "/usr/bin/env", c("-i", paste0(names(vars), "=", vars), fx$script, args),
    stdout = output, stderr = "2>&1", cleanup = FALSE
  )
  pid <- process$get_pid()
  withr::defer(launcher_kill_group(pid), envir = env)
  list(process = process, pid = pid, output = output)
}

launcher_dcf_path <- function(home) {
  file.path(home, "Library", "Logs", "RAVE", "Launcher", "launcher.dcf")
}

# `Rscript --vanilla -e <code>` of this R with the fake root's scratch HOME
# and `libs` as its only libraries (R_LIBS; no user or site library), in the
# background and in a process group of its own; output to a file. `root` is
# the installer's folder start_launcher() looks in (RAVE_PKG_ROOT, which
# stands in for /Applications/rave); by default an empty folder, so the real
# /Applications/rave is never read. The process is killed (with its group)
# when the test ends.
start_vanilla_r <- function(fx, code, libs, root = NULL, env = parent.frame()) {
  if (is.null(root)) {
    root <- file.path(fx$tmp, "no installer root")
    dir.create(root, showWarnings = FALSE)
  }
  user <- Sys.info()[["user"]]
  vars <- c(
    HOME = fx$home,
    PATH = "/usr/bin:/bin:/usr/sbin:/sbin",
    TMPDIR = fx$tmpdir, USER = user, LOGNAME = user,
    R_LIBS = paste(libs, collapse = ":"),
    R_LIBS_USER = file.path(fx$tmp, "no user library"),
    R_LIBS_SITE = file.path(fx$tmp, "no site library"),
    RAVE_PKG_ROOT = root
  )
  proxies <- c("http_proxy", "https_proxy", "HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "all_proxy")
  vars[proxies] <- fake_root_dead_proxy
  output <- tempfile("vanilla-r-", tmpdir = fx$tmp, fileext = ".out")
  process <- processx::process$new(
    "/usr/bin/env",
    c("-i", paste0(names(vars), "=", vars), file.path(R.home("bin"), "Rscript"), "--vanilla", "-e", code),
    stdout = output, stderr = "2>&1", cleanup = FALSE
  )
  pid <- process$get_pid()
  withr::defer(launcher_kill_group(pid), envir = env)
  list(process = process, pid = pid, output = output)
}

vanilla_output <- function(run) {
  readLines(run$output, warn = FALSE)
}

# A mock shiny session that keeps the custom messages the server sends:
# `sent()` gives them, list(type, message) each, oldest first. It keeps the
# dialogs too (`modals()`, list(type = "show" or "remove", html) each) and
# the updates of inputs (`input_messages()`, list(id, message) each).
recording_session <- function() {
  record <- new.env(parent = emptyenv())
  record$sent <- list()
  record$modals <- list()
  record$inputs <- list()
  session <- shiny::MockShinySession$new()
  unlockBinding("sendCustomMessage", session)
  session$sendCustomMessage <- function(type, message) {
    record$sent[[length(record$sent) + 1L]] <- list(type = type, message = message)
    invisible()
  }
  unlockBinding("sendModal", session)
  session$sendModal <- function(type, message) {
    record$modals[[length(record$modals) + 1L]] <- list(type = type, html = as.character(message$html))
    invisible()
  }
  unlockBinding("sendInputMessage", session)
  session$sendInputMessage <- function(inputId, message) {
    record$inputs[[length(record$inputs) + 1L]] <- list(id = inputId, message = message)
    invisible()
  }
  list(
    session = session, sent = function() record$sent,
    modals = function() record$modals, input_messages = function() record$inputs
  )
}

# One round of the launcher's poll (ctx$poll, R/poll.R), which later's loop
# runs once a second in the app, then shiny's flush, so what the round
# changed is drawn. A page's polls run once when it opens, too.
poll_round <- function(ctx, session) {
  ctx$poll$run_once()
  session$flushReact()
}

# The HTML of the dialog shown last ("" when the last one was removed or
# none was shown)
last_modal <- function(mock) {
  modals <- mock$modals()
  if (!length(modals) || !identical(modals[[length(modals)]]$type, "show")) {
    return("")
  }
  paste(modals[[length(modals)]]$html, collapse = "")
}

# The toasts a server showed (shidashi::show_notification()), oldest first:
# list(title, body, class, autohide, delay, ...) each, `body` its HTML
toasts <- function(mock) {
  sent <- Filter(function(x) identical(x$type, "shidashi.show_notification"), mock$sent())
  lapply(sent, `[[`, "message")
}

# The toast shown last, or NULL when none was shown
last_toast <- function(mock) {
  shown <- toasts(mock)
  if (length(shown)) shown[[length(shown)]]
}

# Whether the button with id `id` in `html` is disabled; an error when there
# is no such button, or more than one. A server's ids carry its session's
# namespace: inside testServer(), give session$ns(<id>).
button_disabled <- function(html, id) {
  html <- paste(html, collapse = "\n")
  tags <- regmatches(html, gregexpr("<button[^>]*>", html))[[1]]
  tag <- tags[grepl(sprintf(" id=\"%s\"", id), tags, fixed = TRUE)]
  if (length(tag) != 1) {
    stop(sprintf("%d buttons with id %s", length(tag), id))
  }
  grepl("[[:space:]]disabled([[:space:]>=]|$)", tag)
}

# A one-record DCF file as a named character vector
read_profile_fields <- function(path) {
  record <- read.dcf(path)
  stats::setNames(as.vector(record), colnames(record))
}

# The fixture's launcher settings (user-settings.dcf)
fixture_settings <- function(fx) {
  ravemanager:::read_launcher_settings(
    file.path(fx$home, "Library", "Application Support", "RAVE", "LauncherApp", "user-settings.dcf")
  )
}

# The account the launcher runs as (`id -un`)
this_account <- function() {
  Sys.info()[["effective_user"]]
}

# Ticks the supervisor until no command or change runs or waits
run_queue <- function(app, ctx, timeout = 60) {
  wait_until(function() {
    app$supervisor_tick(ctx$supervisor)
    status <- app$queue_status(ctx$supervisor)
    status$running == 0L && status$queued == 0L
  }, timeout)
}

# shiny::stopApp() as a recorder: `stops()` gives the values it got, so
# launcher_restart() can be tested without an app
mock_stop_app <- function(env = parent.frame()) {
  record <- new.env(parent = emptyenv())
  record$values <- list()
  testthat::local_mocked_bindings(stopApp = function(returnValue = invisible()) {
    record$values[[length(record$values) + 1L]] <- returnValue
    invisible()
  }, .package = "shiny", .env = env)
  function() record$values
}

# The fixture's build library made read-only (a standard account) until the
# calling test ends
make_standard_account <- function(fx, env = parent.frame()) {
  library <- file.path(fx$build, "library")
  Sys.chmod(library, "0555", use_umask = FALSE)
  withr::defer(Sys.chmod(library, "0755", use_umask = FALSE), envir = env)
  invisible(library)
}

# A package in the fixture's build library
add_library_package <- function(fx, name, version = "1.0") {
  folder <- file.path(fx$build, "library", name)
  dir.create(folder, recursive = TRUE, showWarnings = FALSE)
  writeLines(c(paste("Package:", name), paste("Version:", version)), file.path(folder, "DESCRIPTION"))
  invisible(folder)
}

# Python for RAVE in the fixture: an environment in the build's root with
# conda's records (python, nibabel) and a package pip put there (antspyx);
# returns its folder, with its links resolved
fixture_python <- function(fx) {
  environment <- file.path(dirname(fx$build), "ExternBin", "conda", "envs", "rave-rpymat-conda-env")
  dir.create(file.path(environment, "conda-meta"), recursive = TRUE, showWarnings = FALSE)
  file.create(file.path(environment, "conda-meta", c(
    "python-3.11.9-hb806964_0_cpython.json", "nibabel-5.2.1-pyha770c72_0.json"
  )))
  site <- file.path(environment, "lib", "python3.11", "site-packages")
  for (package in c("antspyx-0.5.4", "nibabel-5.2.1")) {
    dir.create(file.path(site, paste0(package, ".dist-info")), recursive = TRUE, showWarnings = FALSE)
  }
  writeLines("pip", file.path(site, "antspyx-0.5.4.dist-info", "INSTALLER"))
  writeLines("conda", file.path(site, "nibabel-5.2.1.dist-info", "INSTALLER"))
  normalizePath(environment)
}

# What the Configuration page reads, in the fixture: the profile's Python
# (`python`: Python for RAVE, fixture_python(), for every profile, since the
# fixture's profiles name no conda; launcher_profile_targets() gives it), the
# template folders in the profile's shared data folder, and the lists of
# template names; the account's R cache folder (the snippets) is a scratch
# one
configure_fixture <- function(app, fx, python = TRUE, env = parent.frame()) {
  root <- dirname(fx$build)
  environment <- if (python) fixture_python(fx) else ""
  data <- file.path(fx$tmp, "share", "UserPreferences", "shared", "data")
  dir.create(file.path(data, "R", "rpyANTs", "templates", "fsaverage"), recursive = TRUE, showWarnings = FALSE)
  dir.create(file.path(data, "R", "threeBrain", "N27"), recursive = TRUE, showWarnings = FALSE)
  withr::local_envvar(R_USER_CACHE_DIR = file.path(fx$tmp, "r user cache"), .local_envir = env)
  app$threebrain_template_names <- function(ctx) c("N27", "fsaverage", "bert")
  app$ants_template_names <- function(ctx) c("fsaverage", "mni_icbm152_nlin_asym_09a")
  targets <- app$launcher_profile_targets
  app$launcher_profile_targets <- function(path) {
    found <- targets(path)
    found[["python"]] <- environment
    found
  }
  invisible(root)
}

# What happens when an install or update ends, as the page says it: the first
# line shows in RAVE.app's window only, the second in a web browser only
restart_native_line <- paste0(
  "<span class=\"rave-native-only\">When the command ends, the launcher restarts and ",
  "this window reloads.</span>"
)
restart_browser_line <- paste0(
  "<span class=\"rave-browser-only\">When the command ends, the launcher stops so that ",
  "it loads the new packages: start it again (<code>rave launcher</code>).</span>"
)

# What start_launcher() prints when the launcher stopped to be restarted
restart_console_line <- "The RAVE launcher stopped to load the new packages."

# The WARN lines of the fixture's launcher.log
warn_lines <- function(fx) {
  path <- file.path(fx$logs, "Launcher", "launcher.log")
  lines <- if (file.exists(path)) readLines(path) else character()
  grep(" WARN  ", lines, value = TRUE, fixed = TRUE)
}

# Waits until launcher.dcf names the process `run` and its port answers;
# FALSE as soon as the process has ended
wait_for_launcher <- function(fx, run, port, timeout = 120) {
  dcf <- launcher_dcf_path(fx$home)
  deadline <- Sys.time() + timeout
  repeat {
    record <- ravemanager:::read_state_dcf(dcf)
    if ("Pid" %in% names(record) && identical(unname(record[["Pid"]]), as.character(run$pid)) &&
        ravemanager:::port_answers(port, timeout = 1)) {
      return(TRUE)
    }
    if (!run$process$is_alive() || Sys.time() > deadline) {
      return(FALSE)
    }
    Sys.sleep(0.2)
  }
}
