# Tests for the RAVE launcher app, ravemanager's inst/launcher: start-launcher.R
# through `rave launcher` in a fake root, ravemanager::start_launcher() from a
# vanilla R, the supervisor, the terminal panel, the status bar, and the Apps,
# Profile, Configuration and About modules (shiny::testServer()). Run from the
# repository root:
# env -u TEST_INSTALLATION -u CI -u GITHUB_ACTIONS Rscript -e 'testthat::test_file("installer/macos/tests/test-launcher-app.R", stop_on_failure = TRUE)'
#
# The tests need shiny, shidashi and processx; they are skipped without them.
# In-process tests load this checkout's ravemanager (the one
# helper-fake-root.R builds) and source the app's R/ files from
# inst/launcher. Every HOME, build and log folder is temporary, no browser or
# Finder opens (options(browser =) records the URLs, and Show in Finder is a
# recorder), and every process a test starts is killed, with its process
# group, when the test ends.
#
# skip_without_launcher_packages(), launcher_app_env() and the other loaders
# are in helper-launcher.R, which test-launcher-poll.R uses too.

library(testthat)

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
# - `--version` sleeps 30 s; `slow <name>` adds "start <name>" and, a second
#   later, "end <name>" to fx$order.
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

# The calls the stand-in recorded, as "<profile>|<arguments>"
stand_in_calls <- function(fx) {
  if (file.exists(fx$calls)) readLines(fx$calls) else character()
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

# ---- copy and start ----

test_that("the installed package ships every file of the launcher app", {
  skip_without_launcher_packages()
  installed <- file.path(fake_root_sources()$ravemanager, "launcher")
  expect_true(dir.exists(installed))
  expect_identical(
    sort(list.files(installed, recursive = TRUE, all.files = TRUE)),
    sort(list.files(launcher_source(), recursive = TRUE, all.files = TRUE))
  )
})

# The tags of an HTML text that load something from the network: any tag but
# a link to follow (<a>) whose href= or src= is an http(s) or
# protocol-relative URL. A tag may span lines.
network_loads <- function(html) {
  html <- paste(html, collapse = "\n")
  tags <- regmatches(html, gregexpr("<[A-Za-z][^>]*>", html))[[1]]
  tags <- tags[!grepl("^<a[[:space:]>]", tags, ignore.case = TRUE)]
  tags[grepl("(href|src)[[:space:]]*=[[:space:]]*[\"']?[[:space:]]*(https?:)?//", tags, ignore.case = TRUE)]
}

test_that("the launcher's pages load nothing from the network", {
  source <- launcher_source()
  files <- c(
    file.path(source, "index.html"),
    list.files(file.path(source, "views"), pattern = "[.]html$", full.names = TRUE),
    Sys.glob(file.path(source, "modules", "*", "module-ui.html"))
  )
  expect_true(all(file.exists(files)))
  expect_gt(length(Sys.glob(file.path(source, "modules", "*", "module-ui.html"))), 0)
  for (file in files) {
    expect_identical(network_loads(readLines(file, warn = FALSE)), character(), info = file)
  }
  # The scan finds a tag that does, over lines, and lets links be
  expect_length(network_loads(c('<link rel="stylesheet"', '  href="https://x.org/a.css" />')), 1)
  expect_length(network_loads('<script src="//x.org/a.js"></script>'), 1)
  expect_length(network_loads('<a href="https://rave.wiki">RAVE</a>'), 0)
  expect_length(network_loads('<link rel="stylesheet" href="shidashi/css/shidashi.css">'), 0)
})

test_that("the pages' cards are shidashi's, from the launcher's own views/card.html", {
  skip_without_launcher_packages()
  app <- launcher_app_env()
  # As when the launcher runs (R/launcher-app.R), shidashi reads its views
  # from the launcher's folder
  expect_identical(normalizePath(shidashi::template_root()), normalizePath(launcher_source()))
  expect_false(exists("page_card", envir = app, inherits = FALSE))
  fx <- new_launcher_fixture()
  ctx <- fixture_context(app, fx)
  page_ui <- function(id, ...) {
    as.character(environment(launcher_module_server(app, id))[[paste0(id, "_ui")]](shiny::NS(id), ...))
  }
  pages <- list(apps = page_ui("apps"), profile = page_ui("profile"),
                configure = page_ui("configure", ctx), about = page_ui("about", ctx))
  # Every card is one of RAVE's input cards (ravedash::input_card() is
  # shidashi::card() with this class): shidashi.css lets their body and
  # footer grow with what they hold instead of scrolling, so a menu's list
  # or a tooltip is not cut off at the card's edge
  for (id in names(pages)) {
    cards <- regmatches(pages[[id]], gregexpr("<div class=\"card card-single[^\"]*\"", pages[[id]]))[[1]]
    expect_gt(length(cards), 0L, label = id)
    expect_true(all(grepl("ravedash-input-card", cards, fixed = TRUE)), info = id)
  }
  css <- paste(readLines(file.path(launcher_source(), "www", "shidashi", "css", "shidashi.css"), warn = FALSE),
               collapse = "\n")
  expect_match(css, ".ravedash-input-card.card>.card-body,.ravedash-input-card.card>.card-footer{overflow-y:visible}",
               fixed = TRUE)
  expect_match(pages$apps, "<h5 class=\"card-title\">RAVE Sessions</h5>", fixed = TRUE)
  # New session is one of the card's tools, at the right of its header
  expect_match(pages$apps, "(?s)<div class=\"card-tools\">\\s*<button[^>]*id=\"apps-new_session\"", perl = TRUE)
  # No page, style or script keeps a card of its own
  files <- list.files(launcher_source(), pattern = "[.](R|css|js|html)$", recursive = TRUE, full.names = TRUE)
  files <- files[!grepl("/www/shidashi/", files, fixed = TRUE)]
  code <- unlist(lapply(files, readLines, warn = FALSE))
  expect_identical(grep("page_card|launcher-card", code, value = TRUE), character())
})

test_that("start-launcher.R reuses a live launcher named in launcher.dcf", {
  skip_without_launcher_packages()
  fx <- new_fake_root()
  port <- launcher_free_port()
  pid <- spawn_http_server(fx$tmp, port, marker = paste0("rave-pkg-launcher:", fx$build_id))
  dcf <- launcher_dcf_path(fx$home)
  dir.create(dirname(dcf), recursive = TRUE)
  url <- sprintf("http://127.0.0.1:%d/", port)
  write.dcf(data.frame(
    Pid = pid, Port = port, URL = url, Started = "2026-12-14T15:31:02-05:00",
    Build = fx$build_id, RVersion = "4.6.2", Updated = "", stringsAsFactors = FALSE
  ), dcf)
  before <- readLines(dcf)

  res <- run_rave(fx, c("launcher", "--no-browser"), timeout = 120)
  expect_identical(res$status, 0L, info = res$output)
  expect_true(paste("URL:", url) %in% strsplit(res$output, "\n", fixed = TRUE)[[1]], info = res$output)
  # Nothing was started, copied or pruned: the record still names the live one
  expect_identical(readLines(dcf), before)
  expect_false(dir.exists(file.path(fx$home, "Library", "Application Support", "RAVE", "LauncherApp")))
  expect_true(launcher_alive(pid))
})

test_that("start-launcher.R refuses a port outside 1024-65535", {
  skip_without_launcher_packages()
  fx <- new_fake_root()
  for (port in c("80", "70000")) {
    res <- run_rave(fx, c("launcher", paste0("--port=", port), "--no-browser"), timeout = 120)
    expect_identical(res$status, 1L, info = res$output)
    lines <- strsplit(res$output, "\n", fixed = TRUE)[[1]]
    expect_true(any(grepl("--port must be a number from 1024 to 65535", lines, fixed = TRUE)), info = res$output)
  }
  expect_false(file.exists(launcher_dcf_path(fx$home)))
})

test_that("start-launcher.R writes launcher.dcf with the build record", {
  skip_without_launcher_packages()
  fx <- new_fake_root()
  write.dcf(data.frame(
    BuildId = fx$build_id, RVersion = "4.6.2", Updated = "2026-12-14T15:31:02-05:00",
    UpdatedBy = "alice", Change = "rave install r-foo", stringsAsFactors = FALSE
  ), file.path(fx$build, "UPDATED"))
  build_r_version <- unname(read.dcf(file.path(fx$build, "BUILD"), fields = "RVersion")[1, 1])
  logs <- file.path(fx$home, "Library", "Logs", "RAVE")
  dcf <- launcher_dcf_path(fx$home)
  dir.create(dirname(dcf), recursive = TRUE)
  # A record that names a live process without the launcher's marker (this R)
  # is not reused
  write.dcf(data.frame(Pid = Sys.getpid(), Port = 1, URL = "http://127.0.0.1:1/",
                       stringsAsFactors = FALSE), dcf)
  # Files of the RAVE.app before the launcher go; settings of an earlier
  # launcher stay; an old stray Session-x folder (not a session id) is pruned
  # and does not stop the launcher
  for (legacy in file.path(logs, c("rave.log", "rave.pid"))) {
    writeLines("old", legacy)
  }
  stray <- file.path(logs, "Session-x")
  dir.create(stray)
  Sys.setFileTime(stray, Sys.time() - 40 * 86400)
  app <- file.path(fx$home, "Library", "Application Support", "RAVE", "LauncherApp")
  dir.create(app, recursive = TRUE)
  writeLines(c("Profile: ", "PortMode: random", "Future: kept"), file.path(app, "user-settings.dcf"))
  writeLines("stale", file.path(app, "stale.R"))
  # launcher.log past 10 MB is rotated when the launcher starts, before it
  # runs any command
  old_log <- file.path(logs, "Launcher", "launcher.log")
  writeLines(c("an old line", rep(strrep("x", 1023), 10 * 1024)), old_log)

  port <- launcher_free_port()
  launcher <- start_rave_background(fx, c("launcher", "--port", port, "--no-browser"))
  started <- wait_until(function() {
    record <- tryCatch(read.dcf(dcf), error = function(e) NULL)
    !is.null(record) && "Pid" %in% colnames(record) &&
      identical(unname(record[1, "Pid"]), as.character(launcher$pid)) &&
      ravemanager:::port_answers(port, timeout = 1)
  }, timeout = 120)
  expect_true(started, info = paste(readLines(launcher$output, warn = FALSE), collapse = "\n"))

  record <- read.dcf(dcf)
  expect_identical(
    colnames(record), c("Pid", "Port", "URL", "Started", "Build", "RVersion", "Updated")
  )
  expect_identical(unname(record[1, "Port"]), as.character(port))
  expect_identical(unname(record[1, "URL"]), sprintf("http://127.0.0.1:%d/", port))
  expect_match(unname(record[1, "Started"]), iso_pattern)
  expect_identical(unname(record[1, "Build"]), fx$build_id)
  expect_identical(unname(record[1, "RVersion"]), build_r_version)
  expect_identical(unname(record[1, "Updated"]), "2026-12-14T15:31:02-05:00")
  # The launcher's process has its marker
  expect_true(ravemanager:::process_has_marker(launcher$pid, paste0("rave-pkg-launcher:", fx$build_id)))

  launcher_log <- readLines(file.path(logs, "Launcher", "launcher.log"))
  expect_true(any(grepl(paste0(" INFO  started "), launcher_log, fixed = TRUE)), info = launcher_log)
  expect_identical(readLines(paste0(old_log, ".1"), n = 1L), "an old line")
  expect_false("an old line" %in% launcher_log)
  expect_lt(file.size(old_log), 1024^2)
  expect_false(any(file.exists(file.path(logs, c("rave.log", "rave.pid")))))
  expect_false(dir.exists(stray))
  expect_true(any(grepl(sprintf("URL: http://127.0.0.1:%d/", port),
                        readLines(launcher$output, warn = FALSE), fixed = TRUE)))

  # The account's copy of the app: replaced, with the settings kept and ui.R
  # naming the copy
  expect_true(file.exists(file.path(app, "index.html")))
  expect_false(file.exists(file.path(app, "stale.R")))
  expect_identical(readLines(file.path(app, "user-settings.dcf"))[[3]], "Future: kept")
  expect_true(any(grepl(normalizePath(app), readLines(file.path(app, "ui.R")), fixed = TRUE)))

  # The frame: the build, the launcher's top bar, status bar and terminal
  # panel, and the four modules; then the Apps module's page
  page <- launcher_http_get(port, "/")
  expect_match(page, "^HTTP/1.[01] 200")
  expect_match(page, fx$build_id, fixed = TRUE)
  for (id in c("launcher_terminal_toggle", "launcher_terminal_output", "launcher_statusbar",
               "?module=apps", "?module=profile", "?module=configure",
               "?module=about", "launcher/launcher.js")) {
    expect_match(page, id, fixed = TRUE)
  }
  # No profile menu in the top bar: each page that uses a profile has its own
  expect_false(grepl("launcher_profile", page, fixed = TRUE))
  # The status bar's items: the account and its kind, the build with its age
  # mark (its color depends on the day the test runs; no "Last updated",
  # which About shows) and the launcher's R (the fake root has no Python)
  for (item in c(sprintf("%s (admin)", Sys.info()[["user"]]), paste("R", as.character(getRversion())))) {
    expect_match(page, sprintf(">%s</span>", item), fixed = TRUE)
  }
  build_items <- sprintf(">RAVE %s %s</span>", fx$build_id, c("\U0001F7E2", "\U0001F7E1", "\U0001F534"))
  expect_true(any(vapply(build_items, grepl, TRUE, x = page, fixed = TRUE)))
  expect_false(grepl("Last updated", page, fixed = TRUE))
  # rave-pipelines' own buttons are not in the launcher's frame
  expect_false(grepl("ravedash_shutdown_btn", page, fixed = TRUE))
  # Nothing on the page comes from the network: Font Awesome (the icons) is
  # the copy shiny serves
  expect_identical(network_loads(page), character())
  expect_match(page, "font-awesome-[0-9.]+/css/all[.]min[.]css")
  page <- launcher_http_get(port, "/?module=apps")
  expect_match(page, "^HTTP/1.[01] 200")
  expect_match(page, "New session", fixed = TRUE)
  expect_identical(network_loads(page), character())
  expect_match(page, "font-awesome-[0-9.]+/css/all[.]min[.]css")
  # Profile, Configuration and About, rendered by the launcher (the parts
  # their servers fill are placeholders on the first page)
  page <- launcher_http_get(port, "/?module=profile")
  expect_match(page, "^HTTP/1.[01] 200")
  expect_match(page, "<h5 class=\"card-title\">RAVE Profile</h5>", fixed = TRUE)
  for (id in c("profile-picker", "profile-editor")) {
    expect_match(page, sprintf("id=\"%s\"", id), fixed = TRUE)
  }
  expect_identical(network_loads(page), character())
  page <- launcher_http_get(port, "/?module=configure")
  expect_match(page, "^HTTP/1.[01] 200")
  for (text in c("Add new subjects", "Code snippets", "Templates", "R packages", "Python packages",
                 "id=\"configure-profile\"", "id=\"configure-r_add_button\"", "id=\"configure-snippets\"",
                 "data-launcher-choose=\"file\"")) {
    expect_match(page, text, fixed = TRUE)
  }
  expect_false(grepl("RAVE modules", page, fixed = TRUE))
  expect_identical(network_loads(page), character())
  page <- launcher_http_get(port, "/?module=about")
  expect_match(page, "^HTTP/1.[01] 200")
  expect_match(page, "id=\"about-about\"", fixed = TRUE)
  expect_identical(network_loads(page), character())

  # On exit (an interrupt here) the record of this launcher goes
  tools::pskill(launcher$pid, tools::SIGINT)
  expect_true(wait_until(function() !launcher$process$is_alive(), 30))
  expect_identical(launcher$process$get_exit_status(), 0L)
  expect_false(file.exists(dcf))
  expect_true(any(grepl(" INFO  stopped", readLines(file.path(logs, "Launcher", "launcher.log")), fixed = TRUE)))
})

# ---- ravemanager::start_launcher() from a plain R ----

test_that("ravemanager::start_launcher() opens the launcher from a vanilla R", {
  skip_without_launcher_packages()
  fx <- new_fake_root()
  dcf <- launcher_dcf_path(fx$home)
  port <- launcher_free_port()
  url <- sprintf("http://127.0.0.1:%d/", port)
  # R on the build's library, as a person might start it: no profile applied,
  # no launcher marker
  launcher <- start_vanilla_r(fx, sprintf(
    "status <- ravemanager::start_launcher(port = %d, launch_browser = FALSE); cat('status:', status, '\\n')",
    port
  ), libs = fx$lib)
  expect_true(wait_for_launcher(fx, launcher, port),
              info = paste(vanilla_output(launcher), collapse = "\n"))
  expect_true(paste("URL:", url) %in% vanilla_output(launcher))
  record <- ravemanager:::read_state_dcf(dcf)
  # The build is the folder above the library ravemanager came from
  expect_identical(unname(record[["Build"]]), fx$build_id)
  expect_identical(unname(record[["URL"]]), url)
  expect_false(ravemanager:::process_has_marker(launcher$pid, "rave-pkg-launcher:"))
  page <- launcher_http_get(port, "/")
  expect_match(page, "^HTTP/1.[01] 200")
  expect_match(page, fx$build_id, fixed = TRUE)
  page <- launcher_http_get(port, "/?module=apps")
  expect_match(page, "New session", fixed = TRUE)

  # A second start while it runs reuses it, marker or not: it prints the URL,
  # returns 0 and leaves the record alone
  before <- readLines(dcf)
  second <- start_vanilla_r(
    fx, "cat('status:', ravemanager::start_launcher(launch_browser = FALSE), '\\n')", libs = fx$lib
  )
  expect_true(wait_until(function() !second$process$is_alive(), 120))
  expect_identical(second$process$get_exit_status(), 0L)
  expect_true(paste("URL:", url) %in% vanilla_output(second), info = paste(vanilla_output(second), collapse = "\n"))
  expect_true(any(grepl("^status: 0", vanilla_output(second))))
  expect_identical(readLines(dcf), before)
  launcher_log <- readLines(file.path(fx$home, "Library", "Logs", "RAVE", "Launcher", "launcher.log"))
  expect_true(any(grepl(" INFO  reused the launcher at ", launcher_log, fixed = TRUE)))

  # An interrupt ends it: start_launcher() returns 0 and the record goes
  tools::pskill(launcher$pid, tools::SIGINT)
  expect_true(wait_until(function() !launcher$process$is_alive(), 30))
  expect_identical(launcher$process$get_exit_status(), 0L)
  expect_true(any(grepl("^status: 0", vanilla_output(launcher))), info = paste(vanilla_output(launcher), collapse = "\n"))
  # Nothing asks to start it again
  expect_false(any(grepl(restart_console_line, vanilla_output(launcher), fixed = TRUE)))
  expect_false(file.exists(dcf))
})

test_that("start_launcher() returns 75 when the launcher stops to be restarted", {
  skip_without_launcher_packages()
  fx <- new_fake_root()
  port <- launcher_free_port()
  flag <- file.path(fx$tmp, "restart-now")
  # The app stops with 75, as launcher_restart() makes it, once `flag` exists
  launcher <- start_vanilla_r(fx, paste(
    sprintf("flag <- %s", deparse(flag)),
    "check <- function() if (file.exists(flag)) shiny::stopApp(75L) else later::later(check, 0.2)",
    "later::later(check, 0.2)",
    sprintf("status <- ravemanager::start_launcher(port = %d, launch_browser = FALSE)", port),
    "cat('status:', status, '\\n')",
    "quit(save = 'no', status = status)",
    sep = "\n"
  ), libs = fx$lib)
  expect_true(wait_for_launcher(fx, launcher, port),
              info = paste(vanilla_output(launcher), collapse = "\n"))
  file.create(flag)
  expect_true(wait_until(function() !launcher$process$is_alive(), 30))
  expect_identical(launcher$process$get_exit_status(), 75L)
  expect_true(any(grepl("^status: 75", vanilla_output(launcher))))
  # The console (stderr) says to start it again: outside RAVE.app nothing does
  expect_true(any(grepl(restart_console_line, vanilla_output(launcher), fixed = TRUE)),
              info = paste(vanilla_output(launcher), collapse = "\n"))
  expect_false(file.exists(launcher_dcf_path(fx$home)))
  launcher_log <- readLines(file.path(fx$home, "Library", "Logs", "RAVE", "Launcher", "launcher.log"))
  expect_true(any(grepl(" INFO  stopped to restart (exit status 75)", launcher_log, fixed = TRUE)))

  # launcher_restart() is that stop
  app <- launcher_app_env()
  ctx <- app$new_launcher_context(build = fx$build, home = fx$home, installer_profile = fx$profile)
  stopped <- NULL
  local_mocked_bindings(stopApp = function(returnValue = invisible()) stopped <<- returnValue, .package = "shiny")
  app$launcher_restart(ctx)
  expect_identical(stopped, 75L)
  expect_identical(ctx$exit_status, 75L)
})

test_that("start_launcher() from a plain R finds the build through the installer's profile", {
  skip_without_launcher_packages()
  fx <- new_fake_root()
  port <- launcher_free_port()
  # ravemanager from a library that is not a build's (no bin/rave above it),
  # the other packages from the fake build's library; no RAVE_PKG_PROFILE.
  # The installer's folder (RAVE_PKG_ROOT here, /Applications/rave on a Mac)
  # has profiles/rave.dcf, whose build/root is <root>/current, the build.
  libs <- c(dirname(fake_root_sources()$ravemanager), fx$lib)
  launcher <- start_vanilla_r(fx, sprintf(
    "ravemanager::start_launcher(port = %d, launch_browser = FALSE)", port
  ), libs = libs, root = fx$root)
  expect_true(wait_for_launcher(fx, launcher, port),
              info = paste(vanilla_output(launcher), collapse = "\n"))
  record <- ravemanager:::read_state_dcf(launcher_dcf_path(fx$home))
  expect_identical(unname(record[["Build"]]), fx$build_id)
  page <- launcher_http_get(port, "/")
  expect_match(page, "^HTTP/1.[01] 200")
  expect_match(page, fx$build_id, fixed = TRUE)
  launcher_log <- readLines(file.path(fx$home, "Library", "Logs", "RAVE", "Launcher", "launcher.log"))
  expect_true(any(grepl(sprintf("build %s)", fx$build_id), launcher_log, fixed = TRUE)), info = launcher_log)
})

test_that("start_launcher() opens without a RAVE build", {
  skip_without_launcher_packages()
  fx <- new_fake_root()
  port <- launcher_free_port()
  # ravemanager from a library that is not a build's (no bin/rave above it),
  # the other packages from the fake build's library; no RAVE_PKG_PROFILE,
  # and the installer's folder (RAVE_PKG_ROOT) is empty
  libs <- c(dirname(fake_root_sources()$ravemanager), fx$lib)
  launcher <- start_vanilla_r(fx, sprintf(
    "ravemanager::start_launcher(port = %d, launch_browser = FALSE)", port
  ), libs = libs)
  expect_true(wait_for_launcher(fx, launcher, port),
              info = paste(vanilla_output(launcher), collapse = "\n"))
  record <- ravemanager:::read_state_dcf(launcher_dcf_path(fx$home))
  expect_identical(unname(record[["Build"]]), "")
  # No build facts in the top bar
  page <- launcher_http_get(port, "/")
  expect_match(page, "^HTTP/1.[01] 200")
  expect_match(page, "launcher_statusbar", fixed = TRUE)
  expect_false(grepl(fx$build_id, page, fixed = TRUE))
  expect_false(grepl("Last updated", page, fixed = TRUE))
  # The status bar has the account, without its kind, and R
  expect_match(page, sprintf(">%s</span>", Sys.info()[["user"]]), fixed = TRUE)
  expect_match(page, sprintf(">R %s</span>", as.character(getRversion())), fixed = TRUE)
  expect_false(grepl("(admin)", page, fixed = TRUE))
  expect_false(grepl("(standard)", page, fixed = TRUE))
  page <- launcher_http_get(port, "/?module=apps")
  expect_match(page, "^HTTP/1.[01] 200")
  expect_match(page, "New session", fixed = TRUE)
  # The other modules render too, and say what is missing
  page <- launcher_http_get(port, "/?module=configure")
  expect_match(page, "^HTTP/1.[01] 200")
  expect_match(page, "RAVE&#39;s rave command was not found.|RAVE's rave command was not found.")
  for (module in c("profile", "about")) {
    expect_match(launcher_http_get(port, paste0("/?module=", module)), "^HTTP/1.[01] 200", info = module)
  }
})

test_that("without a build, actions that need rave say it was not found", {
  skip_without_launcher_packages()
  app <- launcher_app_env()
  fx <- new_launcher_fixture()
  ctx <- app$new_launcher_context(build = NULL, home = fx$home, installer_profile = fx$profile)
  expect_true(is.na(ctx$build))
  expect_true(is.na(ctx$rave))
  expect_false(app$launcher_is_admin(ctx))
  expect_identical(app$launcher_tool_versions(ctx), c(python = ""))
  # The status bar: the account and R, no kind and no build
  bar <- as.character(app$launcher_statusbar(ctx))
  expect_identical(unname(app$launcher_status_items(ctx)),
                   c(ctx$user, paste("R", as.character(getRversion()))))
  expect_false(grepl("account|[(]admin[)]|[(]standard[)]|RAVE|launcher-status-build", bar))

  notice <- app$apps_start_session(ctx, NULL)
  expect_identical(notice, list(type = "danger", text = "RAVE's rave command was not found."))
  notice <- app$apps_stop_session(ctx, "session-261214-101010-TST-STP1")
  expect_identical(notice$type, "danger")
  expect_identical(notice$text, "RAVE's rave command was not found.")
  # A command does not start: it fails, and its log says why
  job <- app$run_rave(c("session", "list"), sup = ctx$supervisor, show = FALSE)
  expect_identical(job$status, "failed")
  expect_true(any(grepl("RAVE's rave command was not found.", readLines(job$log), fixed = TRUE)))
  expect_identical(stand_in_calls(fx), character())
})

# ---- supervisor ----

test_that("the supervisor's child outlives the launcher process", {
  skip_without_launcher_packages()
  lib <- use_checkout_ravemanager()
  fx <- new_launcher_fixture()
  pidfile <- file.path(fx$tmp, "child.pid")
  log <- file.path(fx$tmp, "logs", "version.log")
  script <- file.path(fx$tmp, "supervising.R")
  writeLines(c(
    sprintf("loadNamespace('ravemanager', lib.loc = %s)", deparse(lib)),
    "app <- new.env()",
    sprintf("for (f in sort(list.files(%s, pattern = '[.]R$', full.names = TRUE))) sys.source(f, envir = app)",
            deparse(file.path(launcher_source(), "R"))),
    sprintf("sup <- app$new_supervisor(%s, ravemanager:::launcher_paths(%s))", deparse(fx$rave), deparse(fx$home)),
    sprintf("job <- app$run_rave('--version', %s, sup = sup)", deparse(log)),
    sprintf("writeLines(as.character(job$pid), %s)", deparse(pidfile)),
    "if (identical(commandArgs(TRUE), 'quit')) quit(save = 'no')",
    "Sys.sleep(600)"
  ), script)
  rscript <- file.path(R.home("bin"), "Rscript")

  for (how in c("quit", "kill")) {
    unlink(pidfile)
    supervising <- processx::process$new(rscript, c("--vanilla", script, how), cleanup = FALSE,
                                         stdout = NULL, stderr = NULL)
    supervising_pid <- supervising$get_pid()
    withr::defer(launcher_kill_group(supervising_pid))
    expect_true(wait_until(function() file.exists(pidfile) && length(readLines(pidfile)) == 1, 60))
    child <- as.integer(readLines(pidfile))
    withr::defer(launcher_kill_group(child))
    # The child leads a process group of its own
    expect_identical(launcher_pgid(child), child)
    expect_false(identical(launcher_pgid(child), launcher_pgid(supervising_pid)))
    if (how == "kill") {
      launcher_kill_group(supervising_pid)
    }
    expect_true(wait_until(function() !supervising$is_alive(), 30), info = how)
    Sys.sleep(0.5)
    expect_true(launcher_alive(child), info = how)
    # It writes its log itself: the header with its pid
    expect_true(paste("# pid:", child) %in% readLines(log), info = how)
    launcher_kill_group(child)
  }
})

test_that("the change queue runs one command at a time", {
  skip_without_launcher_packages()
  app <- launcher_app_env()
  fx <- new_launcher_fixture()
  sup <- app$new_supervisor(fx$rave, ravemanager:::launcher_paths(fx$home))
  jobs <- lapply(c("a", "b", "c"), function(name) {
    app$queue_change(c("slow", name), profile = fx$profile, sup = sup)
  })
  app$supervisor_tick(sup)
  status <- app$queue_status(sup)
  expect_identical(status$running, 1L)
  expect_identical(status$queued, 2L)
  expect_true(wait_until(function() {
    app$supervisor_tick(sup)
    app$queue_status(sup)$running == 0L && app$queue_status(sup)$queued == 0L
  }, 60))
  expect_identical(readLines(fx$order), c("start a", "end a", "start b", "end b", "start c", "end c"))
  launcher_log <- file.path(fx$logs, "Launcher", "launcher.log")
  lines <- readLines(launcher_log)
  for (job in jobs) {
    expect_identical(job$status, "done")
    expect_identical(job$exit_status, 0L)
    # Each change writes into the launcher's one log
    expect_identical(job$log, launcher_log)
    expect_true(paste("# pid:", job$pid) %in% lines)
  }
  expect_identical(stand_in_calls(fx), paste0(fx$profile, "|slow ", c("a", "b", "c")))
  expect_identical(sum(grepl(" INFO  started rave slow ", lines, fixed = TRUE)), 3L)
  expect_identical(sum(grepl(" INFO  finished rave slow .*exit status 0", lines)), 3L)
})

test_that("the supervisor's commands write into launcher.log, each with its header, and no folder of command logs is made", {
  skip_without_launcher_packages()
  app <- launcher_app_env()
  fx <- new_launcher_fixture()
  sup <- app$new_supervisor(fx$rave, ravemanager:::launcher_paths(fx$home))
  launcher_log <- file.path(fx$logs, "Launcher", "launcher.log")
  # Two commands at once, as two clicks make them
  jobs <- list(
    app$run_rave(c("slow", "one"), profile = fx$profile, sup = sup, show = FALSE),
    app$run_rave(c("slow", "two"), sup = sup, show = FALSE)
  )
  withr::defer(for (job in jobs) launcher_kill_group(job$pid))
  for (job in jobs) {
    expect_identical(job$log, launcher_log)
  }
  expect_true(wait_until(function() {
    app$supervisor_tick(sup)
    app$queue_status(sup)$running == 0L
  }, 30))
  lines <- readLines(launcher_log)
  for (job in jobs) {
    expect_identical(job$exit_status, 0L)
    # Each command's header, with its own pid, among the launcher's lines
    expect_true(paste("# pid:", job$pid) %in% lines, info = paste(lines, collapse = "\n"))
  }
  expect_true(all(c("# command: rave slow one", "# command: rave slow two") %in% lines),
              info = paste(lines, collapse = "\n"))
  expect_identical(sum(grepl(" INFO  started rave slow (one|two) [(]pid [0-9]+", lines)), 2L)
  expect_identical(sum(grepl(" INFO  finished rave slow (one|two) [(]exit status 0", lines)), 2L)
  expect_false(dir.exists(file.path(fx$logs, "Launcher", "commands")))
  expect_identical(list.files(file.path(fx$logs, "Launcher"), all.files = TRUE, no.. = TRUE), "launcher.log")
})

# ---- the rotation of launcher.log ----

# Replaces the fixture's stand-in `rave` with one that writes as bin/rave's
# run_logged() does: with --log, a header, the command's output, then a
# `# finished` footer. `say <name>` prints three lines, "<name> line <i>";
# `hold <name>` runs until the file fx$tmp/release-<name> exists (60 s at
# most).
logged_stand_in <- function(fx) {
  writeLines(c(
    "#!/bin/bash",
    "log=/dev/null",
    "if [ \"$1\" = --log ]; then log=\"$2\"; shift 2; fi",
    "if [ \"$1\" = --profile ]; then shift 2; fi",
    "mkdir -p \"$(dirname \"$log\")\"",
    "printf '# command: rave %s\\n# pid: %s\\n' \"$*\" \"$$\" >> \"$log\"",
    "{",
    "  case \"$1\" in",
    "    say) for i in 1 2 3; do echo \"$2 line $i\"; done ;;",
    sprintf("    hold) n=0; while [ ! -e %s/\"release-$2\" ] && [ $n -lt 600 ]; do n=$((n + 1)); sleep 0.1; done ;;",
            shQuote(fx$tmp)),
    "  esac",
    "} >> \"$log\" 2>&1",
    "printf '# finished %s, exit status 0\\n' \"$*\" >> \"$log\""
  ), fx$rave)
  Sys.chmod(fx$rave, "0755", use_umask = FALSE)
  invisible(fx$rave)
}

test_that("launcher.log is rotated before a job starts while no other job writes into it, never during one: a command's output and its finished lines stay together", {
  skip_without_launcher_packages()
  app <- launcher_app_env()
  fx <- new_launcher_fixture()
  logged_stand_in(fx)
  paths <- ravemanager:::launcher_paths(fx$home)
  sup <- app$new_supervisor(fx$rave, paths)
  log <- paths$launcher_log
  previous <- paste0(log, ".1")
  dir.create(dirname(log), recursive = TRUE)
  # Adds `bytes` to launcher.log, in lines of 1 KB and a shorter last one,
  # as a command's output would
  fill <- function(bytes) {
    con <- file(log, open = "a")
    on.exit(close(con))
    kb <- bytes %/% 1024
    writeLines(rep(strrep("x", 1023), kb), con)
    rest <- bytes - kb * 1024
    if (rest > 0) {
      writeLines(strrep("y", rest - 1), con)
    }
  }
  jobs <- list()
  # A job of this test that still runs at its end is stopped
  withr::defer(for (job in jobs) {
    if (!is.null(job$process) && job$process$is_alive()) {
      launcher_kill_group(job$pid)
    }
  })
  run <- function(args, ...) {
    job <- app$run_rave(args, sup = sup, show = FALSE, ...)
    jobs[[length(jobs) + 1L]] <<- job
    job
  }
  ended <- function(job) {
    wait_until(function() {
      app$supervisor_tick(sup)
      !identical(job$status, "running")
    }, 30)
  }
  release <- function(name) file.create(file.path(fx$tmp, paste0("release-", name)))
  lines_of <- function(path) if (file.exists(path)) readLines(path) else character()

  # launcher.log is 50 bytes short of 10 MB; `say one` takes it past. Its
  # output, its footer and the supervisor's finished line stay in launcher.log
  fill(10 * 1024^2 - 50)
  one <- run(c("say", "one"))
  expect_true(ended(one))
  expect_gt(file.size(log), 10 * 1024^2)
  expect_false(file.exists(previous))
  lines <- lines_of(log)
  expect_true(all(c("# command: rave say one", "one line 1", "one line 3",
                    "# finished say one, exit status 0") %in% lines))
  expect_match(lines[[length(lines)]], " INFO  finished rave say one (exit status 0", fixed = TRUE)

  # The next job, with no other job running: launcher.log is rotated before
  # it starts, so all of `say one` is in launcher.log.1
  two <- run(c("hold", "two"))
  old <- lines_of(previous)
  expect_true(all(c("# command: rave say one", "one line 3", "# finished say one, exit status 0") %in% old))
  expect_match(old[[length(old)]], " INFO  finished rave say one (exit status 0", fixed = TRUE)
  expect_lt(file.size(log), 1024)
  expect_true(wait_until(function() "# command: rave hold two" %in% lines_of(log), 10))
  expect_false(any(grepl("one line", lines_of(log), fixed = TRUE)))

  # While `hold two` runs, launcher.log passes 10 MB (its output, say): a job
  # that starts then leaves both files as they are
  fill(10 * 1024^2)
  size <- file.size(log)
  three <- run(c("say", "three"))
  expect_true(ended(three))
  expect_identical(lines_of(previous), old)
  expect_gt(file.size(log), size)
  expect_true(all(c("# command: rave hold two", "# command: rave say three", "three line 3",
                    "# finished say three, exit status 0") %in% lines_of(log)))

  # Once `hold two` has ended, nothing writes into launcher.log: a session
  # that starts then (it writes its own console.log) finds it rotated
  release("two")
  expect_true(ended(two))
  console <- file.path(paths$logs, "Session-261215-120000-TST-ROT1", "console.log")
  session <- run(c("hold", "session"), log = console, kind = "session")
  old <- lines_of(previous)
  expect_true(all(c("# command: rave say three", "# finished hold two, exit status 0") %in% old))
  expect_match(old[[length(old)]], " INFO  finished rave hold two (exit status 0", fixed = TRUE)
  expect_true(wait_until(function() "# command: rave hold session" %in% lines_of(console), 10))

  # A session that runs does not hold the rotation back
  fill(10 * 1024^2)
  four <- run(c("say", "four"))
  expect_true(ended(four))
  expect_true(any(grepl(" INFO  started rave hold session ", lines_of(previous), fixed = TRUE)))
  expect_false(any(grepl("four", lines_of(previous), fixed = TRUE)))
  expect_true(all(c("# command: rave say four", "four line 3", "# finished say four, exit status 0") %in% lines_of(log)))
  expect_identical(session$status, "running")
  release("session")
  expect_true(ended(session))
  # The session's own lines are in its console.log only
  expect_true("# finished hold session, exit status 0" %in% lines_of(console))
  expect_false(any(c("# command: rave hold session", "# finished hold session, exit status 0") %in%
                     c(lines_of(log), lines_of(previous))))
})

# ---- a new session's id (RAVE_SESSION_ID_FILE) ----

# Replaces the fixture's stand-in `rave` for `session new` (every other
# command goes to the fixture's): with --log, it adds a header and `decoy`, a
# session id, as its last line to the log, as another `session new` running
# at the same time would; it writes `real` to the file RAVE_SESSION_ID_FILE
# names (`file` "real"), leaves that file empty ("empty") or deletes it
# ("missing"); and it records the variable's value in fx$tmp/id-files.txt.
id_file_stand_in <- function(fx, real, decoy, file = "real") {
  real_rave <- paste0(fx$rave, ".real")
  file.rename(fx$rave, real_rave)
  writeLines(c(
    "#!/bin/bash",
    "case \" $* \" in",
    "  *\" session new \"*) ;;",
    sprintf("  *) exec %s \"$@\" ;;", shQuote(real_rave)),
    "esac",
    "log=/dev/null",
    "[ \"$1\" = --log ] && log=\"$2\"",
    sprintf("printf '%%s\\n' \"${RAVE_SESSION_ID_FILE:-none}\" >> %s", shQuote(file.path(fx$tmp, "id-files.txt"))),
    "if [ -n \"${RAVE_SESSION_ID_FILE:-}\" ]; then",
    switch(file,
      real = sprintf("  printf '%%s\\n' %s > \"$RAVE_SESSION_ID_FILE\"", real),
      empty = "  : > \"$RAVE_SESSION_ID_FILE\"",
      missing = "  rm -f \"$RAVE_SESSION_ID_FILE\""
    ),
    "fi",
    sprintf("mkdir -p %s/%s", shQuote(fx$session_root), real),
    sprintf("printf '# command: rave session new\\n# pid: %%s\\n%%s\\n' \"$$\" %s >> \"$log\"", decoy)
  ), fx$rave)
  Sys.chmod(fx$rave, "0755", use_umask = FALSE)
  invisible(fx$rave)
}

# The values RAVE_SESSION_ID_FILE had for id_file_stand_in()
id_files_given <- function(fx) {
  path <- file.path(fx$tmp, "id-files.txt")
  if (file.exists(path)) readLines(path) else character()
}

test_that("a new session takes its id from RAVE_SESSION_ID_FILE, not from the end of the shared launcher.log", {
  skip_without_launcher_packages()
  app <- launcher_app_env()
  fx <- new_launcher_fixture()
  ctx <- fixture_context(app, fx)
  real <- "session-261215-101011-TST-REAL"
  decoy <- "session-261215-101012-TST-DCOY"
  id_file_stand_in(fx, real, decoy)
  port <- launcher_free_port()
  notice <- app$apps_start_session(ctx, NULL, port)
  expect_identical(notice$type, "info", info = notice$text)
  expect_true(wait_until(function() {
    app$supervisor_tick(ctx$supervisor)
    !length(ctx$supervisor$tasks)
  }, 120), info = paste(stand_in_calls(fx), collapse = "\n"))
  # The id the file had: the session runs under it
  expect_identical(unname(server_dcf(fx, real)["Status"]), "running")
  expect_identical(server_dcf(fx, decoy), character())
  expect_identical(stand_in_calls(fx), sprintf("%s|start --session %s --host 127.0.0.1 --port %d --no-browser",
                                               fx$profile, real, port))
  expect_identical(ctx$message$type, "success")
  # The decoy is the last id launcher.log has
  lines <- readLines(file.path(fx$logs, "Launcher", "launcher.log"))
  ids <- grep(ravemanager:::session_id_pattern, trimws(lines), value = TRUE)
  expect_identical(ids[[length(ids)]], decoy)
  # The variable named a file of the launcher's, which the task deleted once read
  given <- id_files_given(fx)
  expect_length(given, 1L)
  expect_true(nzchar(given) && given != "none")
  expect_false(file.exists(given))
})

test_that("a start fails when RAVE_SESSION_ID_FILE is left empty or missing, whatever launcher.log says", {
  skip_without_launcher_packages()
  app <- launcher_app_env()
  real <- "session-261215-101011-TST-REAL"
  decoy <- "session-261215-101012-TST-DCOY"
  for (file in c("empty", "missing")) {
    fx <- new_launcher_fixture()
    ctx <- fixture_context(app, fx)
    id_file_stand_in(fx, real, decoy, file = file)
    notice <- app$apps_start_session(ctx, NULL)
    expect_identical(notice$type, "info", info = file)
    expect_true(wait_until(function() {
      app$supervisor_tick(ctx$supervisor)
      !length(ctx$supervisor$tasks)
    }, 60), info = file)
    expect_identical(ctx$message$type, "danger", info = file)
    expect_identical(
      ctx$message$text,
      "RAVE could not start a new session: rave session new ended with exit status 0 and no session id.",
      info = file
    )
    expect_identical(stand_in_calls(fx), character(), info = file)
    expect_identical(server_dcf(fx, decoy), character(), info = file)
    # The panel shows launcher.log, where the command wrote
    expect_identical(ctx$terminal$path, file.path(fx$logs, "Launcher", "launcher.log"), info = file)
    given <- id_files_given(fx)
    expect_length(given, 1L)
    expect_false(file.exists(given), info = file)
  }
})

# ---- the launcher's end: downloads stop, installs and updates go on ----

# A stand-in `rave` (in `dir`) whose every command runs until it is stopped:
# it records its arguments in <dir>/calls and its pid in <dir>/<arguments,
# joined by _>.pid, then becomes `sleep 120`. A command whose third argument
# is `stubborn` ignores TERM, so only KILL stops it. Every process whose pid
# it wrote is killed, with its group, when the calling test ends.
sleeper_rave <- function(dir, env = parent.frame()) {
  dir.create(dir, recursive = TRUE, showWarnings = FALSE)
  path <- file.path(dir, "rave")
  writeLines(c(
    "#!/bin/bash",
    "while [ $# -gt 0 ]; do",
    "  case \"$1\" in",
    "    --log|--profile) shift 2 ;;",
    "    *) break ;;",
    "  esac",
    "done",
    "[ \"$3\" = stubborn ] && trap '' TERM",
    sprintf("echo \"$*\" >> %s", shQuote(file.path(dir, "calls"))),
    sprintf("echo \"$$\" > %s/\"$(echo \"$*\" | tr ' /' '__')\".pid", shQuote(dir)),
    "exec sleep 120"
  ), path)
  Sys.chmod(path, "0755", use_umask = FALSE)
  withr::defer({
    for (file in list.files(dir, pattern = "[.]pid$", full.names = TRUE)) {
      launcher_kill_group(suppressWarnings(as.integer(readLines(file, warn = FALSE)[1])))
    }
  }, envir = env, priority = "first")
  path
}

# The calls sleeper_rave() in `dir` recorded
sleeper_calls <- function(dir) {
  path <- file.path(dir, "calls")
  if (file.exists(path)) readLines(path, warn = FALSE) else character()
}

# Whether every one of the jobs' children has written its pid (so its trap,
# if any, is set)
sleepers_started <- function(dir, jobs) {
  all(vapply(jobs, function(job) {
    file.exists(file.path(dir, paste0(gsub("[ /]", "_", paste(job$args, collapse = " ")), ".pid")))
  }, TRUE))
}

test_that("an interrupt stops the downloads that run or wait, never an install, an update or a session", {
  skip_without_launcher_packages()
  app <- launcher_app_env()
  fx <- new_launcher_fixture()
  ctx <- fixture_context(app, fx)
  sup <- ctx$supervisor
  dir <- file.path(fx$tmp, "sleeper")
  sup$rave <- sleeper_rave(dir)
  change <- function(args) app$run_rave(args, kind = "change", sup = sup, show = FALSE)
  # Every kind of change running (the queue runs one at a time; here they all
  # run at once), a command and a session, and two changes that wait
  downloads <- list(
    change(c("template", "add", "N27")),
    change(c("subject", "openneuro", "ds000001")),
    change(c("snippets", "update")),
    change(c("template", "add", "stubborn"))
  )
  others <- list(
    change(c("install", "r-foo")),
    change("update"),
    app$run_rave(c("session", "new"), sup = sup, show = FALSE),
    app$run_rave(c("start", "x"), kind = "session", sup = sup, show = FALSE)
  )
  queued_download <- app$queue_change(c("template", "add", "fsaverage"), sup = sup, show = FALSE)
  queued_install <- app$queue_change(c("install", "r-bar"), sup = sup, show = FALSE)
  expect_true(wait_until(function() sleepers_started(dir, c(downloads, others)), 30))
  log_path <- file.path(fx$logs, "Launcher", "launcher.log")
  log_lines <- function() if (file.exists(log_path)) readLines(log_path, warn = FALSE) else character()
  lines_before <- length(log_lines())

  # A launcher that stops to restart (exit status 75) cancels nothing
  ctx$exit_status <- 75L
  expect_length(app$launcher_cancel_downloads(ctx, wait = 1), 0)
  Sys.sleep(0.5)
  for (job in c(downloads, others)) {
    expect_true(launcher_alive(job$pid), info = job$label)
    expect_identical(job$status, "running", info = job$label)
  }
  expect_identical(queued_download$status, "queued")
  expect_identical(length(log_lines()), lines_before)

  # An interrupt: the downloads get TERM (their process groups), the one that
  # ignores it KILL `wait` seconds later, and the download that waits leaves
  # the queue; installs, updates, commands and sessions go on
  ctx$exit_status <- NULL
  started <- Sys.time()
  cancelled <- app$launcher_cancel_downloads(ctx, wait = 1)
  took <- as.numeric(difftime(Sys.time(), started, units = "secs"))
  expect_setequal(
    vapply(cancelled, function(job) job$label, ""),
    c(vapply(downloads, function(job) job$label, ""), queued_download$label)
  )
  for (job in downloads) {
    # (KILL takes a moment to land)
    expect_true(wait_until(function() !launcher_alive(job$pid), 2), info = job$label)
  }
  expect_gte(took, 1)
  expect_lt(took, 10)
  for (job in others) {
    expect_true(launcher_alive(job$pid), info = job$label)
  }
  expect_identical(queued_download$status, "cancelled")
  expect_identical(queued_install$status, "queued")
  expect_identical(vapply(sup$queue, function(job) job$label, ""), queued_install$label)
  expect_false(any(grepl("fsaverage|r-bar", sleeper_calls(dir))))
  lines <- utils::tail(log_lines(), -lines_before)
  for (job in downloads) {
    expect_true(any(grepl(sprintf(" INFO  stopping %s (pid %d)", job$label, job$pid), lines, fixed = TRUE)),
                info = paste(lines, collapse = "\n"))
  }
  expect_true(any(grepl(" INFO  cancelled rave template add fsaverage before it started", lines, fixed = TRUE)),
              info = paste(lines, collapse = "\n"))
  expect_true(any(grepl(sprintf(" WARN  killed rave template add stubborn (pid %d)", downloads[[4]]$pid),
                        lines, fixed = TRUE)), info = paste(lines, collapse = "\n"))
  expect_false(any(grepl("r-foo|r-bar|rave update|session new|start x", lines)), info = paste(lines, collapse = "\n"))
})

# `ravemanager::start_launcher()` in a vanilla R on the fake root's library,
# whose supervisor runs sleeper_rave() in `dir`: once the launcher runs, it
# starts a download (`rave template add N27`) and an install (`rave install
# r-foo`), both as running changes, and queues another download (`rave
# subject openneuro ds000001`); it writes the two pids to <dir>/ready. When
# <dir>/restart exists, the launcher stops to restart (launcher_restart(),
# exit status 75).
start_downloading_launcher <- function(fx, dir, port, env = parent.frame()) {
  rave <- sleeper_rave(dir, env = env)
  start_vanilla_r(fx, paste(
    sprintf("dir <- %s", deparse(dir)),
    "setup <- function() {",
    "  ctx <- getOption('rave.launcher.context')",
    "  if (!is.environment(ctx)) return(later::later(setup, 0.2))",
    "  app <- new.env()",
    "  for (f in sort(list.files(system.file('launcher', 'R', package = 'ravemanager'),",
    "                           pattern = '[.]R$', full.names = TRUE))) sys.source(f, envir = app)",
    "  sup <- ctx$supervisor",
    sprintf("  sup$rave <- %s", deparse(rave)),
    "  download <- app$run_rave(c('template', 'add', 'N27'), kind = 'change', sup = sup, show = FALSE)",
    "  install <- app$run_rave(c('install', 'r-foo'), kind = 'change', sup = sup, show = FALSE)",
    "  app$queue_change(c('subject', 'openneuro', 'ds000001'), sup = sup, show = FALSE)",
    "  writeLines(as.character(c(download$pid, install$pid)), file.path(dir, 'ready.tmp'))",
    "  file.rename(file.path(dir, 'ready.tmp'), file.path(dir, 'ready'))",
    "  watch <- function() {",
    "    if (file.exists(file.path(dir, 'restart'))) app$launcher_restart(ctx) else later::later(watch, 0.2)",
    "  }",
    "  later::later(watch, 0.2)",
    "}",
    "later::later(setup, 0.2)",
    sprintf("status <- ravemanager::start_launcher(port = %d, launch_browser = FALSE)", port),
    "cat('status:', status, '\\n')",
    "quit(save = 'no', status = status)",
    sep = "\n"
  ), libs = fx$lib, env = env)
}

# The pids start_downloading_launcher() wrote: download and install
downloading_pids <- function(dir) {
  pids <- suppressWarnings(as.integer(readLines(file.path(dir, "ready"), warn = FALSE)))
  withr::defer(for (pid in pids) launcher_kill_group(pid), envir = parent.frame())
  list(download = pids[[1]], install = pids[[2]])
}

test_that("a launcher ended by an interrupt stops its downloads and leaves an install running", {
  skip_without_launcher_packages()
  fx <- new_fake_root()
  dir <- file.path(fx$tmp, "sleeper")
  port <- launcher_free_port()
  launcher <- start_downloading_launcher(fx, dir, port)
  wait_until(function() file.exists(file.path(dir, "ready")) || !launcher$process$is_alive(), 120)
  expect_true(file.exists(file.path(dir, "ready")), info = paste(vanilla_output(launcher), collapse = "\n"))
  pids <- downloading_pids(dir)
  expect_true(wait_until(function() length(sleeper_calls(dir)) == 2L, 30))
  expect_true(launcher_alive(pids$download))
  expect_true(launcher_alive(pids$install))

  # RAVE.app's stop, or Ctrl+C on `rave launcher`
  tools::pskill(launcher$pid, tools::SIGINT)
  expect_true(wait_until(function() !launcher$process$is_alive(), 60))
  expect_identical(launcher$process$get_exit_status(), 0L)
  output <- paste(vanilla_output(launcher), collapse = "\n")
  expect_true(wait_until(function() !launcher_alive(pids$download), 10), info = output)
  expect_true(launcher_alive(pids$install), info = output)
  # The download that waited never started
  Sys.sleep(1)
  expect_setequal(sleeper_calls(dir), c("template add N27", "install r-foo"))
  lines <- readLines(file.path(fx$home, "Library", "Logs", "RAVE", "Launcher", "launcher.log"))
  expect_true(any(grepl(sprintf(" INFO  stopping rave template add N27 (pid %d)", pids$download), lines,
                        fixed = TRUE)), info = paste(lines, collapse = "\n"))
  expect_true(any(grepl(" INFO  cancelled rave subject openneuro ds000001 before it started", lines,
                        fixed = TRUE)), info = paste(lines, collapse = "\n"))
  expect_false(any(grepl("stopping rave install", lines, fixed = TRUE)))
  expect_true(any(grepl(" INFO  stopped$", lines)), info = paste(lines, collapse = "\n"))
})

test_that("a launcher that stops to restart (75) stops none of its downloads", {
  skip_without_launcher_packages()
  fx <- new_fake_root()
  dir <- file.path(fx$tmp, "sleeper")
  port <- launcher_free_port()
  launcher <- start_downloading_launcher(fx, dir, port)
  wait_until(function() file.exists(file.path(dir, "ready")) || !launcher$process$is_alive(), 120)
  expect_true(file.exists(file.path(dir, "ready")), info = paste(vanilla_output(launcher), collapse = "\n"))
  pids <- downloading_pids(dir)
  expect_true(wait_until(function() length(sleeper_calls(dir)) == 2L, 30))

  file.create(file.path(dir, "restart"))
  expect_true(wait_until(function() !launcher$process$is_alive(), 60))
  expect_identical(launcher$process$get_exit_status(), 75L)
  output <- paste(vanilla_output(launcher), collapse = "\n")
  Sys.sleep(1)
  expect_true(launcher_alive(pids$download), info = output)
  expect_true(launcher_alive(pids$install), info = output)
  lines <- readLines(file.path(fx$home, "Library", "Logs", "RAVE", "Launcher", "launcher.log"))
  expect_false(any(grepl(" (stopping|cancelled|killed) ", lines)), info = paste(lines, collapse = "\n"))
  expect_true(any(grepl(" INFO  stopped to restart (exit status 75)", lines, fixed = TRUE)),
              info = paste(lines, collapse = "\n"))
})

# ---- terminal panel ----

test_that("the terminal panel reads a log from an offset and lists the logs", {
  skip_without_launcher_packages()
  app <- launcher_app_env()
  fx <- new_launcher_fixture()
  path <- file.path(fx$tmp, "x.log")
  expect_identical(app$terminal_read(path, 0)$text, "")
  writeLines("one", path)
  chunk <- app$terminal_read(path, 0)
  expect_identical(chunk$text, "one\n")
  expect_identical(chunk$offset, 4)
  cat("two\n", file = path, append = TRUE)
  chunk <- app$terminal_read(path, chunk$offset)
  expect_identical(chunk$text, "two\n")
  expect_false(chunk$reset)
  # A file that shrank (rotated) is read again from its start
  writeLines("x", path)
  chunk <- app$terminal_read(path, chunk$offset)
  expect_true(chunk$reset)
  expect_identical(chunk$text, "x\n")
  # A character cut in two waits for its second byte
  writeBin(as.raw(c(0x61, 0xc3)), path)
  chunk <- app$terminal_read(path, 0)
  expect_identical(chunk$text, "a")
  expect_identical(chunk$offset, 1)
  con <- file(path, "ab")
  writeBin(as.raw(0xa9), con)
  close(con)
  chunk <- app$terminal_read(path, chunk$offset)
  expect_identical(chunk$text, "\u00e9")
  expect_identical(chunk$offset, 3)

  # launcher.log past its limit is copied to launcher.log.1 and emptied in
  # place: a reader at its old end starts again from the new start, and a
  # writer that had it open before goes on writing into it
  log <- file.path(fx$tmp, "launcher.log")
  writeLines(c("first line", "second line"), log)
  writer <- file(log, open = "a")
  withr::defer(close(writer))
  chunk <- app$terminal_read(log, 0)
  expect_identical(chunk$text, "first line\nsecond line\n")
  expect_true(ravemanager:::rotate_log(log, max_bytes = 10))
  writeLines("after the rotation", writer)
  flush(writer)
  chunk <- app$terminal_read(log, chunk$offset)
  expect_true(chunk$reset)
  expect_identical(chunk$text, "after the rotation\n")
  expect_identical(readLines(paste0(log, ".1")), c("first line", "second line"))

  ctx <- fixture_context(app, fx)
  # What a launcher of the B3 build left (command logs, RAVE.app's
  # console.log) is not offered: the launcher has one log
  commands <- file.path(fx$logs, "Launcher", "commands")
  dir.create(commands, recursive = TRUE)
  writeLines("a", file.path(commands, "20261213-100000-install-r-a.log"))
  writeLines("b", file.path(fx$logs, "Launcher", "console.log"))
  writeLines("c", file.path(fx$logs, "Launcher", "console.log.1"))
  dir.create(file.path(fx$logs, "Session-261215-153000-EST-AB12"))
  logs <- app$terminal_logs(ctx)
  expect_identical(logs$label, c("Launcher", "Session 261215-153000-EST-AB12"))
  expect_identical(logs$path, c(file.path(fx$logs, "Launcher", "launcher.log"),
                                file.path(fx$logs, "Session-261215-153000-EST-AB12", "console.log")))
  expect_identical(logs$kind, c("launcher", "session"))

  # launcher.log.1, once a rotation has made it, comes right after launcher.log
  writeLines("an older line", file.path(fx$logs, "Launcher", "launcher.log.1"))
  logs <- app$terminal_logs(ctx)
  expect_identical(logs$label, c("Launcher", "Launcher (previous)", "Session 261215-153000-EST-AB12"))
  expect_identical(logs$path, c(file.path(fx$logs, "Launcher", c("launcher.log", "launcher.log.1")),
                                file.path(fx$logs, "Session-261215-153000-EST-AB12", "console.log")))
  expect_identical(logs$kind, c("launcher", "previous", "session"))
})

# Makes a folder Session-<id> under the fixture's logs for each `ids`
# (without "session-"), and gives the console.log path of each
make_session_logs <- function(fx, ids) {
  folders <- file.path(fx$logs, paste0("Session-", ids))
  for (folder in folders) {
    dir.create(folder, recursive = TRUE, showWarnings = FALSE)
  }
  file.path(folders, "console.log")
}

test_that("the panel's menu lists launcher.log, then the logs of the sessions started since the build last changed, newest first", {
  skip_without_launcher_packages()
  app <- launcher_app_env()
  fx <- new_launcher_fixture()
  # The build last changed at 2026-12-14T15:31:02-05:00 (the fixture's
  # UPDATED), 05:31:02 on 15 December in Tokyo. A session id is the local
  # time it was made.
  withr::local_timezone("Asia/Tokyo")
  ctx <- fixture_context(app, fx)
  launcher_log <- file.path(fx$logs, "Launcher", "launcher.log")
  log <- as.list(stats::setNames(make_session_logs(fx, c(
    "261215-090000-JST-NEW2", "261215-053200-JST-NEW1", "261215-053102-JST-ATAT",
    "261215-053101-JST-OLD2", "261215-053000-JST-OLD1", "261201-000000-JST-DAY1",
    "261130-235959-JST-DAY0", "251201-090000-EST-OLD3", "notatime"
  )), c("new2", "new1", "at", "old2", "old1", "day1", "day0", "old3", "notatime")))
  # A file named as a session's folder is not one
  writeLines("x", file.path(fx$logs, "Session-261215-100000-JST-FILE"))
  menu <- function() app$terminal_logs(ctx)

  # From the instant of the last change on (an id at that second included)
  logs <- menu()
  expect_identical(logs$path, c(launcher_log, log$new2, log$new1, log$at))
  expect_identical(logs$label, c("Launcher", "Session 261215-090000-JST-NEW2", "Session 261215-053200-JST-NEW1",
                                 "Session 261215-053102-JST-ATAT"))
  expect_identical(logs$kind, c("launcher", "session", "session", "session"))

  # The log the panel shows stays listed, in its place
  ctx$terminal$path <- log$old1
  expect_identical(menu()$path, c(launcher_log, log$new2, log$new1, log$at, log$old1))
  ctx$terminal$path <- launcher_log
  expect_identical(menu()$path, c(launcher_log, log$new2, log$new1, log$at))

  # An Updated that cannot be read, or no UPDATED: from the start of the day
  # of BUILD's Date (2026-12-01)
  since_date <- c(launcher_log, log$new2, log$new1, log$at, log$old2, log$old1, log$day1)
  updated <- file.path(fx$build, "UPDATED")
  write.dcf(data.frame(BuildId = fx$build_id, Updated = "soon", stringsAsFactors = FALSE), updated)
  expect_identical(menu()$path, since_date)
  unlink(updated)
  expect_identical(menu()$path, since_date)

  # Neither: every session's log, those whose id is not a time last
  build <- file.path(fx$build, "BUILD")
  write.dcf(data.frame(BuildId = fx$build_id, Date = "unknown", stringsAsFactors = FALSE), build)
  everything <- c(since_date, log$day0, log$old3, log$notatime)
  expect_identical(menu()$path, everything)
  unlink(build)
  expect_identical(menu()$path, everything)
  # Nor without a build
  expect_identical(app$terminal_logs(fixture_context(app, fx, build = NULL))$path, everything)
})

test_that("the panel's menu follows another account's update of the build, keeps the log it shows, and refuses a hidden one", {
  skip_without_launcher_packages()
  app <- launcher_app_env()
  fx <- new_launcher_fixture()
  # The build last changed at 15:31:02 on 14 December (New York time)
  withr::local_timezone("America/New_York")
  ctx <- fixture_context(app, fx)
  launcher_log <- file.path(fx$logs, "Launcher", "launcher.log")
  log <- as.list(stats::setNames(make_session_logs(fx, c(
    "261215-120000-EST-NEW1", "261215-090000-EST-MID1", "261214-150000-EST-OLD1"
  )), c("new", "mid", "old")))
  mock <- recording_session()
  frame <- function(input, output, session) app$launcher_frame_server(input, output, session, ctx = ctx)
  # The paths of the menu the page got last
  last_menu <- function() {
    menus <- Filter(function(x) identical(x$type, "ravelauncher.terminal_logs"), mock$sent())
    vapply(menus[[length(menus)]]$message$logs, `[[`, "", "path")
  }

  shiny::testServer(frame, session = mock$session, {
    poll_round(ctx, session)
    expect_identical(last_menu(), c(launcher_log, log$new, log$mid))
    # The page cannot ask for a log the menu hides
    session$setInputs(launcher_terminal_state = list(path = log$old, nonce = 1))
    expect_identical(ctx$terminal$path, launcher_log)
    # Apps' Log shows it: the menu lists it while the panel shows it
    app$terminal_show(ctx, log$old, open = FALSE)
    poll_round(ctx, session)
    expect_identical(last_menu(), c(launcher_log, log$new, log$mid, log$old))
    session$setInputs(launcher_terminal_state = list(path = launcher_log, nonce = 2))
    expect_identical(ctx$terminal$path, launcher_log)
    poll_round(ctx, session)
    expect_identical(last_menu(), c(launcher_log, log$new, log$mid))

    # Another account updates the build at 10:00 on 15 December: the next
    # refresh of the menu, within 2 s, reads it
    ravemanager:::write_updated_record(
      fx$build, "rave update", user = "bob",
      time = as.POSIXct("2026-12-15 10:00:00", tz = "America/New_York")
    )
    Sys.sleep(2.2)
    poll_round(ctx, session)
    expect_identical(last_menu(), c(launcher_log, log$new))
  })
})

test_that("the panel's menu is launcher.log, and launcher.log.1 once it exists, when the build's last change hides every session or there is none", {
  skip_without_launcher_packages()
  app <- launcher_app_env()
  fx <- new_launcher_fixture()
  # The build last changed at 15:31:02 on 14 December (New York time)
  withr::local_timezone("America/New_York")
  ctx <- fixture_context(app, fx)
  launcher_log <- file.path(fx$logs, "Launcher", "launcher.log")
  previous <- paste0(launcher_log, ".1")
  # The menu, or a one-row data.frame that names the error
  menu <- function() {
    tryCatch(app$terminal_logs(ctx), error = function(e) {
      data.frame(label = paste("error:", conditionMessage(e)), path = NA_character_, kind = NA_character_,
                 stringsAsFactors = FALSE)
    })
  }
  rows <- function(label, path, kind) data.frame(label = label, path = path, kind = kind, stringsAsFactors = FALSE)
  launcher_only <- rows("Launcher", launcher_log, "launcher")
  with_previous <- rows(c("Launcher", "Launcher (previous)"), c(launcher_log, previous), c("launcher", "previous"))
  old <- c("Session-261214-150000-EST-OLD1", "Session-261201-100000-EST-OLD2")

  # No session folder at all
  expect_identical(menu(), launcher_only)
  # Only folders of sessions made before the last change: no row for them
  make_session_logs(fx, sub("^Session-", "", old))
  expect_identical(menu(), launcher_only)
  # The same with launcher.log.1, which a rotation made
  dir.create(dirname(launcher_log), recursive = TRUE, showWarnings = FALSE)
  writeLines("an older line", previous)
  expect_identical(menu(), with_previous)
  # and with launcher.log.1 but no session folder
  unlink(file.path(fx$logs, old), recursive = TRUE)
  expect_identical(menu(), with_previous)
})

test_that("a log chosen while the menu cannot be read: the log shown stays, a WARN line says why, and the page's session stays open", {
  skip_without_launcher_packages()
  app <- launcher_app_env()
  fx <- new_launcher_fixture()
  ctx <- fixture_context(app, fx)
  launcher_log <- file.path(fx$logs, "Launcher", "launcher.log")
  previous <- paste0(launcher_log, ".1")
  dir.create(dirname(launcher_log), recursive = TRUE, showWarnings = FALSE)
  writeLines("an older line", previous)
  mock <- recording_session()
  frame <- function(input, output, session) app$launcher_frame_server(input, output, session, ctx = ctx)
  warn_lines <- function() {
    grep(" WARN  ", if (file.exists(launcher_log)) readLines(launcher_log) else character(), fixed = TRUE, value = TRUE)
  }
  listed <- app$terminal_logs
  withr::defer(assign("terminal_logs", listed, envir = app))

  shiny::testServer(frame, session = mock$session, {
    poll_round(ctx, session)
    before <- length(warn_lines())
    # The menu cannot be read: the page's choice is not taken, and is logged
    assign("terminal_logs", function(...) stop("the logs folder cannot be read"), envir = app)
    session$setInputs(launcher_terminal_state = list(path = previous, nonce = 1))
    expect_false(session$isClosed())
    expect_identical(ctx$terminal$path, launcher_log)
    added <- utils::tail(warn_lines(), length(warn_lines()) - before)
    expect_length(added, 1L)
    expect_match(added, "the logs folder cannot be read", fixed = TRUE)
    # Once it can be read again, the same choice is taken
    assign("terminal_logs", listed, envir = app)
    session$setInputs(launcher_terminal_state = list(path = previous, nonce = 2))
    expect_identical(ctx$terminal$path, previous)
  })
})

test_that("the panel shows launcher.log.1 once a rotation has made it, and reads it again from its start when another rotation replaces it", {
  skip_without_launcher_packages()
  app <- launcher_app_env()
  fx <- new_launcher_fixture()
  ctx <- fixture_context(app, fx)
  launcher_log <- file.path(fx$logs, "Launcher", "launcher.log")
  previous <- paste0(launcher_log, ".1")
  dir.create(dirname(launcher_log), recursive = TRUE, showWarnings = FALSE)
  writeLines("a line", launcher_log)
  mock <- recording_session()
  frame <- function(input, output, session) app$launcher_frame_server(input, output, session, ctx = ctx)
  sent <- function(type) Filter(function(x) identical(x$type, paste0("ravelauncher.", type)), mock$sent())
  # The labels of the menu the page got last, and the last text it got
  last_menu <- function() {
    menus <- sent("terminal_logs")
    vapply(menus[[length(menus)]]$message$logs, `[[`, "", "label")
  }
  last_text <- function() {
    texts <- sent("terminal_append")
    texts[[length(texts)]]$message
  }

  shiny::testServer(frame, session = mock$session, {
    poll_round(ctx, session)
    # Before any rotation there is no previous log, and the page cannot ask
    # for one
    expect_identical(last_menu(), "Launcher")
    session$setInputs(launcher_terminal_state = list(path = previous, nonce = 1))
    expect_identical(ctx$terminal$path, launcher_log)

    # A rotation makes it: the next refresh of the menu lists it, and the
    # page can show it
    writeLines(c("first part", "of the old log"), launcher_log)
    expect_true(ravemanager:::rotate_log(launcher_log, max_bytes = 10))
    Sys.sleep(2.2)
    poll_round(ctx, session)
    expect_identical(last_menu(), c("Launcher", "Launcher (previous)"))
    session$setInputs(launcher_terminal_state = list(path = previous, nonce = 2))
    expect_identical(ctx$terminal$path, previous)
    poll_round(ctx, session)
    expect_identical(last_text()$path, previous)
    expect_identical(last_text()$text, "first part\nof the old log\n")

    # Another rotation replaces it with a longer file: the panel shows that
    # one from its start, not its bytes past where it had read to
    writeLines(c("second part, longer than the first", "of the old log, and more"), launcher_log)
    expect_true(ravemanager:::rotate_log(launcher_log, max_bytes = 10))
    poll_round(ctx, session)
    expect_true(last_text()$reset)
    expect_identical(last_text()$text, "second part, longer than the first\nof the old log, and more\n")
    # It is not read again while it stays as it is
    count <- length(sent("terminal_append"))
    for (i in 1:2) {
      poll_round(ctx, session)
    }
    expect_identical(length(sent("terminal_append")), count)
  })
})

test_that("the panel appends what its log gains at each round of the launcher's poll, and nothing is sent when nothing changed", {
  skip_without_launcher_packages()
  app <- launcher_app_env()
  fx <- new_launcher_fixture()
  ctx <- fixture_context(app, fx)
  launcher_log <- file.path(fx$logs, "Launcher", "launcher.log")
  dir.create(dirname(launcher_log), recursive = TRUE, showWarnings = FALSE)
  writeLines("a first line", launcher_log)
  mock <- recording_session()
  frame <- function(input, output, session) app$launcher_frame_server(input, output, session, ctx = ctx)
  appended <- function() {
    texts <- Filter(function(x) identical(x$type, "ravelauncher.terminal_append"), mock$sent())
    vapply(texts, function(x) x$message$text, "")
  }

  shiny::testServer(frame, session = mock$session, {
    # The page opens with the log as it is
    expect_identical(appended(), "a first line\n")
    # Nothing changed: the round sends nothing at all
    count <- length(mock$sent())
    poll_round(ctx, session)
    expect_identical(length(mock$sent()), count)
    # A line more: the next round sends that line
    cat("a second line\n", file = launcher_log, append = TRUE)
    poll_round(ctx, session)
    expect_identical(appended(), c("a first line\n", "a second line\n"))
  })
})

# ---- errors the handlers catch ----

test_that("settings that cannot be saved: the terminal panel still opens, the default profile stays, and both are logged or said", {
  skip_without_launcher_packages()
  app <- launcher_app_env()
  fx <- new_launcher_fixture()
  ctx <- fixture_context(app, fx)
  other <- file.path(fx$tmp, "other.dcf")
  file.copy(fx$profile, other)
  # The account's settings cannot be written: a folder is where the file goes
  dir.create(ctx$paths$settings, recursive = TRUE)
  mock <- recording_session()
  frame <- function(input, output, session) app$launcher_frame_server(input, output, session, ctx = ctx)

  shiny::testServer(frame, session = mock$session, {
    poll_round(ctx, session)
    suppressWarnings(session$setInputs(launcher_terminal_state = list(open = TRUE, nonce = 1)))
    expect_true(ctx$terminal$open)
    # The frame sends no menu of profiles
    expect_false(any(vapply(mock$sent(), function(x) identical(x$type, "ravelauncher.profiles"), NA)))
  })
  warnings <- warn_lines(fx)
  expect_identical(sum(grepl("could not save the terminal panel's state: cannot write",
                             warnings, fixed = TRUE)), 1L, info = warnings)
  # The default profile cannot change: an error (the Profile page shows it
  # as a toast), and it stays as it was
  expect_error(suppressWarnings(app$set_default_profile(ctx, other)), "cannot write", fixed = TRUE)
  expect_identical(app$launcher_default_profile(ctx), fx$profile)
})

test_that("the default profile is changed, and not called failed, when launcher.log cannot be written", {
  skip_without_launcher_packages()
  app <- launcher_app_env()
  fx <- new_launcher_fixture()
  ctx <- fixture_context(app, fx)
  other <- file.path(fx$tmp, "other.dcf")
  file.copy(fx$profile, other)
  # A file is where the launcher's log folder goes
  dir.create(dirname(ctx$paths$launcher), recursive = TRUE)
  file.create(ctx$paths$launcher)
  expect_no_error(suppressWarnings(app$set_default_profile(ctx, other)))
  expect_identical(app$launcher_default_profile(ctx), other)
})

test_that("a poll that keeps failing is logged once for each distinct error", {
  skip_without_launcher_packages()
  app <- launcher_app_env()
  fx <- new_launcher_fixture()
  ctx <- fixture_context(app, fx)
  mock <- recording_session()
  frame <- function(input, output, session) app$launcher_frame_server(input, output, session, ctx = ctx)
  # What the status bar and the terminal panel read, at each round of the
  # launcher's poll, fails at every round
  app$queue_status <- function(sup) stop("queue gone")
  app$terminal_read <- function(path, offset) stop("log gone")

  shiny::testServer(frame, session = mock$session, {
    for (i in 1:12) {
      poll_round(ctx, session)
    }
    expect_false(session$isClosed())
    warnings <- warn_lines(fx)
    expect_identical(sum(grepl("the status poll failed: queue gone", warnings, fixed = TRUE)), 1L,
                     info = warnings)
    expect_identical(sum(grepl("the terminal poll failed: log gone", warnings, fixed = TRUE)), 1L,
                     info = warnings)
    # Another error is logged too, once
    app$queue_status <- function(sup) stop("queue still gone")
    for (i in 1:5) {
      poll_round(ctx, session)
    }
    warnings <- warn_lines(fx)
    expect_identical(sum(grepl("the status poll failed: queue still gone", warnings, fixed = TRUE)), 1L,
                     info = warnings)
    expect_identical(length(warnings), 3L, info = warnings)
  })
})

test_that("a job's follow-up that fails is logged", {
  skip_without_launcher_packages()
  app <- launcher_app_env()
  fx <- new_launcher_fixture()
  paths <- ravemanager:::launcher_paths(fx$home)
  sup <- app$new_supervisor(fx$rave, paths, on_start = function(job) stop("no panel"))
  job <- app$run_rave(c("slow", "x"), sup = sup, on_exit = function(job) stop("boom"))
  expect_identical(job$status, "running")
  expect_true(wait_until(function() {
    app$supervisor_tick(sup)
    !identical(job$status, "running")
  }, 30))
  expect_identical(job$status, "done")
  warnings <- warn_lines(fx)
  expect_true(any(grepl("could not show rave slow x in the terminal panel: no panel", warnings, fixed = TRUE)),
              info = warnings)
  expect_true(any(grepl("the follow-up to rave slow x failed: boom", warnings, fixed = TRUE)), info = warnings)

  # A job that cannot start (no rave) has its follow-up too
  sup <- app$new_supervisor(NA_character_, paths)
  job <- app$run_rave(c("session", "list"), sup = sup, show = FALSE, on_exit = function(job) stop("bang"))
  expect_identical(job$status, "failed")
  expect_true(any(grepl("the follow-up to rave session list failed: bang", warn_lines(fx), fixed = TRUE)))
})

# ---- the launcher's poll: what each page adds ----

test_that("each page adds its polls to the launcher's poll while it is open, and only they go when its session ends", {
  skip_without_launcher_packages()
  app <- launcher_app_env()
  fx <- new_launcher_fixture()
  configure_fixture(app, fx)
  ctx <- fixture_context(app, fx)
  frame <- function(input, output, session) app$launcher_frame_server(input, output, session, ctx = ctx)
  pages <- list(
    frame = frame, apps = launcher_module_server(app, "apps"), profile = launcher_module_server(app, "profile"),
    configure = launcher_module_server(app, "configure"), about = launcher_module_server(app, "about")
  )
  # The frame: the status bar and the terminal panel; Apps: its sessions and
  # what a start found out; Profile: the profiles its menu lists;
  # Configuration: the profile's lists, the profiles its menu lists and the
  # snippet folders; About: nothing
  added <- c(frame = 2L, apps = 2L, profile = 1L, configure = 3L, about = 0L)
  # Something else in the poll, which stays
  other <- ctx$poll$add(function() NULL, key = "other")
  for (name in names(pages)) {
    shiny::testServer(pages[[name]], session = recording_session()$session, {
      expect_identical(ctx$poll$size(), 1L + added[[name]], info = name)
    })
    expect_identical(ctx$poll$size(), 1L, info = name)
  }
  ctx$poll$remove(other)
  expect_identical(ctx$poll$size(), 0L)
})

# ---- Apps ----

# The row of session `id` in the Apps table's HTML
apps_row <- function(html, id) {
  rows <- regmatches(html, gregexpr("(?s)<tr>.*?</tr>", html, perl = TRUE))[[1]]
  rows[grepl(id, rows, fixed = TRUE)]
}

# The operations of a row (or of apps_session_buttons()), in order, each
# TRUE when it can be clicked and FALSE when it is faded (aria-disabled)
row_actions <- function(html) {
  buttons <- regmatches(html, gregexpr("<button[^>]*>", html))[[1]]
  action <- sub(".*data-launcher-action=\"([^\"]+)\".*", "\\1", buttons)
  stats::setNames(!grepl("aria-disabled=\"true\"", buttons, fixed = TRUE), action)
}

test_that("Apps lists sessions newest first with their profile, and New session asks for the profile, host and port, then starts one", {
  skip_without_launcher_packages()
  app <- launcher_app_env()
  fx <- new_launcher_fixture()
  ctx <- fixture_context(app, fx)
  old <- "session-251201-090200-EST-AA11"
  mid <- "session-251213-101500-EST-BB22"
  for (folder in file.path(fx$session_root, c(old, mid))) {
    dir.create(folder, recursive = TRUE)
  }
  server <- launcher_module_server(app, "apps")
  port <- launcher_free_port()
  mock <- recording_session()

  shiny::testServer(server, session = mock$session, {
    session$flushReact()
    expect_identical(sessions()$id, c(mid, old))
    html <- output$sessions$html
    expect_true(regexpr(mid, html, fixed = TRUE) < regexpr(old, html, fixed = TRUE))
    # The columns: Session, Profile, Address, Status and Operation (the id
    # has the time). Sessions made in Terminal have no profile on record,
    # and no address until they run.
    expect_identical(regmatches(html, gregexpr("(?<=<th)(?:\\s[^>]*)?>[^<]*", html, perl = TRUE))[[1]],
                     c(">Session", ">Profile", " class=\"launcher-fit\">Address", " class=\"launcher-fit\">Status",
                       " class=\"launcher-fit\">Operation"))
    expect_match(apps_row(html, mid), ">unknown</span>", fixed = TRUE)
    expect_identical(sessions()$profile, c(NA_character_, NA_character_))
    expect_match(apps_row(html, mid), paste0(
      "<td class=\"launcher-fit launcher-session-address\">\\s*",
      "<span class=\"text-muted\" title=\"Not known: not started from the launcher, and not running\">-</span>"
    ))
    expect_identical(sessions()$host, c(NA_character_, NA_character_))
    expect_identical(sessions()$port, c(NA_integer_, NA_integer_))

    # New session asks first: the profile, the default one unless chosen,
    # the host, localhost unless chosen, and the port
    session$setInputs(new_session = 1)
    dialog <- last_modal(mock)
    expect_match(dialog, "New RAVE session", fixed = TRUE)
    expect_match(dialog, sprintf("id=\"%s\"", session$ns("start_profile")), fixed = TRUE)
    expect_match(dialog, sprintf("<option value=\"%s\" selected>default (Application)</option>", fx$profile),
                 fixed = TRUE)
    expect_match(dialog, "The session keeps this profile.", fixed = TRUE)
    expect_match(dialog, sprintf("id=\"%s\"", session$ns("start_host")), fixed = TRUE)
    expect_match(dialog, sprintf("id=\"%s\"", session$ns("start_port")), fixed = TRUE)
    expect_match(dialog, "<option value=\"127.0.0.1\" selected>", fixed = TRUE)
    expect_match(dialog, "<option value=\"0.0.0.0\">", fixed = TRUE)
    # and a random port: the field is empty
    expect_match(dialog, sprintf("<input id=\"%s\" type=\"number\"[^>]*placeholder=\"random\"", session$ns("start_port")))
    expect_false(grepl(sprintf("<input id=\"%s\"[^>]*value=", session$ns("start_port")), dialog))
    expect_false(grepl("Its last start used this port.", dialog, fixed = TRUE))
    expect_identical(stand_in_calls(fx), character())

    # Start: `rave session new`, then `rave start` on the host and port asked
    # for; the dialog closes
    session$setInputs(start_host = "127.0.0.1", start_port = port)
    session$setInputs(start_confirm = 1)
    expect_identical(last_modal(mock), "")
    expect_identical(notice()$type, "info")
    running <- wait_until(function() {
      app$supervisor_tick(ctx$supervisor)
      ids <- list.files(fx$session_root, pattern = "NEW1$")
      length(ids) == 1 && identical(unname(server_dcf(fx, ids)["Status"]), "running")
    }, timeout = 120)
    expect_true(running, info = paste(stand_in_calls(fx), collapse = "\n"))
    id <- list.files(fx$session_root, pattern = "NEW1$")
    record <- server_dcf(fx, id)
    url <- sprintf("http://127.0.0.1:%d/", port)
    expect_identical(record[["SessionId"]], id)
    expect_identical(record[["Host"]], "127.0.0.1")
    expect_identical(record[["Port"]], as.character(port))
    expect_identical(record[["URL"]], url)
    expect_identical(record[["Build"]], fx$build_id)
    expect_identical(record[["RVersion"]], fx$r_version)
    expect_identical(record[["Updated"]], "2026-12-14T15:31:02-05:00")
    expect_identical(record[["Profile"]], fx$profile)
    expect_identical(record[["SessionPath"]], file.path(fx$session_root, id))
    expect_match(record[["Command"]], sprintf("start --session %s --host 127.0.0.1 --port %d --no-browser", id, port),
                 fixed = TRUE)
    expect_match(record[["Started"]], iso_pattern)
    pid <- as.integer(record[["Pid"]])
    expect_true(ravemanager:::process_has_marker(pid, paste0("rave-pkg-start:", fx$build_id)))
    # The process started through `rave --log <Session-ID>/console.log`
    console <- file.path(fx$logs, paste0("Session-", sub("^session-", "", id)), "console.log")
    expect_true(paste("# pid:", pid) %in% readLines(console))
    expect_identical(stand_in_calls(fx), c(
      paste0(fx$profile, "|session new"),
      sprintf("%s|start --session %s --host 127.0.0.1 --port %d --no-browser", fx$profile, id, port)
    ))
    expect_identical(ctx$test_record$opened, url)

    # The list shows it first, running, with its address: a link to it that
    # does what Open in browser does (the same action, which the page sends
    # in place of following the link). Its row has Stop in place of Start,
    # Open in browser, and Delete faded.
    poll_round(ctx, session)
    listed <- sessions()
    expect_identical(listed$id, c(id, mid, old))
    expect_identical(listed$status[[1]], "running")
    expect_identical(listed$profile, c(fx$profile, NA, NA))
    expect_identical(listed$host, c("127.0.0.1", NA, NA))
    expect_identical(listed$port, c(as.integer(port), NA, NA))
    html <- output$sessions$html
    expect_match(apps_row(html, id), sprintf("<span title=\"%s\">default (Application)</span>", fx$profile),
                 fixed = TRUE)
    expect_match(apps_row(html, id), sprintf(paste0(
      "<a href=\"%s\" title=\"Open in browser\" data-launcher-tooltip data-launcher-action=\"browse\" ",
      "data-launcher-id=\"%s\" data-launcher-input=\"%s\">127.0.0.1:%d</a>"
    ), url, id, session$ns("action"), port), fixed = TRUE)
    # Only its row has a link, and only its row has the port
    expect_identical(lengths(regmatches(html, gregexpr("<a ", html, fixed = TRUE))), 1L)
    expect_false(grepl(as.character(port), paste(apps_row(html, mid), apps_row(html, old)), fixed = TRUE))
    expect_identical(row_actions(apps_row(html, id)),
                     c(stop = TRUE, browse = TRUE, log = TRUE, folder = TRUE, delete = FALSE))
    expect_identical(row_actions(apps_row(html, mid)),
                     c(start = TRUE, browse = FALSE, log = TRUE, folder = TRUE, delete = TRUE))

    # Open in browser opens its address; nothing else runs
    session$setInputs(action = list(action = "browse", id = id, nonce = 1))
    expect_identical(ctx$test_record$opened, c(url, url))
    expect_identical(length(stand_in_calls(fx)), 2L)

    # Open folder shows the session's folder in Finder
    session$setInputs(action = list(action = "folder", id = id, nonce = 2))
    expect_identical(ctx$test_record$open_paths, file.path(fx$session_root, id))

    # Log shows its console.log in the terminal panel
    session$setInputs(action = list(action = "log", id = id, nonce = 3))
    expect_identical(ctx$terminal$path, console)

    # Delete is for stopped sessions only
    session$setInputs(action = list(action = "delete", id = id, nonce = 4))
    expect_true(dir.exists(file.path(fx$session_root, id)))
    expect_match(notice()$text, "running", fixed = TRUE)

    # Stop: `rave session stop <id>` through the supervisor. It writes into
    # launcher.log, as `session new` did: no command logs of their own.
    session$setInputs(action = list(action = "stop", id = id, nonce = 5))
    expect_true(wait_until(function() {
      app$supervisor_tick(ctx$supervisor)
      !launcher_alive(pid) && app$queue_status(ctx$supervisor)$running == 0L
    }, 60))
    expect_identical(stand_in_calls(fx)[[3]], paste0(fx$profile, "|session stop ", id))
    launcher_lines <- readLines(file.path(fx$logs, "Launcher", "launcher.log"))
    expect_true(all(c("# command: rave session new", paste("# command: rave session stop", id),
                      paste("Stopped", id)) %in% launcher_lines),
                info = paste(launcher_lines, collapse = "\n"))
    expect_false(dir.exists(file.path(fx$logs, "Launcher", "commands")))

    # Stopped: Start is back, Open in browser is faded and says so, and the
    # address is where it listened last, in grey, without a link
    poll_round(ctx, session)
    expect_identical(row_actions(apps_row(output$sessions$html, id)),
                     c(start = TRUE, browse = FALSE, log = TRUE, folder = TRUE, delete = TRUE))
    expect_match(apps_row(output$sessions$html, id), sprintf(
      "<span class=\"text-muted\" title=\"Where its last start listened: it is not running\">127.0.0.1:%d</span>", port
    ), fixed = TRUE)
    expect_false(grepl("<a ", apps_row(output$sessions$html, id), fixed = TRUE))
    session$setInputs(action = list(action = "browse", id = id, nonce = 6))
    expect_identical(notice()$type, "warning")
    expect_identical(ctx$test_record$opened, c(url, url))

    # Then Delete removes its session folder and its log folder
    session$setInputs(action = list(action = "delete", id = id, nonce = 7))
    expect_false(dir.exists(file.path(fx$session_root, id)))
    expect_false(dir.exists(dirname(console)))
    poll_round(ctx, session)
    expect_identical(sessions()$id, c(mid, old))
    # Open folder of a session whose folder has gone says so
    session$setInputs(action = list(action = "folder", id = id, nonce = 8))
    expect_identical(notice()$type, "warning")
    expect_identical(ctx$test_record$open_paths, file.path(fx$session_root, id))
  })
})

test_that("Apps draws its table again only when the listing changes", {
  skip_without_launcher_packages()
  app <- launcher_app_env()
  fx <- new_launcher_fixture()
  ctx <- fixture_context(app, fx)
  id <- "session-251213-101500-EST-BB22"
  dir.create(file.path(fx$session_root, id), recursive = TRUE)
  server <- launcher_module_server(app, "apps")
  # Counts the table's draws: each one replaces the rows, and with them the
  # second click launcher.js waits 4 s for (Delete?)
  module <- environment(server)
  draw <- module$apps_sessions_ui
  draws <- 0L
  module$apps_sessions_ui <- function(...) {
    draws <<- draws + 1L
    draw(...)
  }

  shiny::testServer(server, {
    session$flushReact()
    expect_identical(draws, 1L)
    # Polls whose key changes (here a job of the supervisor; also every 5 s)
    # but whose listing is the same
    for (i in 1:2) {
      ctx$supervisor$serial <- ctx$supervisor$serial + 1L
      poll_round(ctx, session)
    }
    expect_identical(draws, 1L)

    # A status that changes shows at the next poll
    dir <- ravemanager:::session_log_dir(id, ctx$paths)
    dir.create(dir, recursive = TRUE)
    ravemanager:::write_state_dcf(file.path(dir, "server.dcf"), c(SessionId = id, Status = "failed"))
    ctx$supervisor$serial <- ctx$supervisor$serial + 1L
    poll_round(ctx, session)
    expect_identical(draws, 2L)
    expect_identical(sessions()$status, "failed")
    expect_match(output$sessions$html, "failed", fixed = TRUE)
  })
})

test_that("a row's operations line up, as icons with tooltips: Start or Stop, Open in browser, Log, Open folder, Delete", {
  skip_without_launcher_packages()
  app <- launcher_app_env()
  module <- environment(launcher_module_server(app, "apps"))
  id <- "session-251213-101500-EST-BB22"
  html <- function(status) as.character(module$apps_session_buttons(id, status, "apps-action"))
  expect_identical(row_actions(html("running")), c(stop = TRUE, browse = TRUE, log = TRUE, folder = TRUE, delete = FALSE))
  expect_identical(row_actions(html("starting")), c(stop = TRUE, browse = FALSE, log = TRUE, folder = TRUE, delete = FALSE))
  for (status in c("stopped", "failed")) {
    expect_identical(row_actions(html(status)), c(start = TRUE, browse = FALSE, log = TRUE, folder = TRUE, delete = TRUE),
                     info = status)
  }
  stopped <- html("stopped")
  # Each is an icon, no words, with its tooltip (title) and its name for
  # screen readers (aria-label)
  expect_false(grepl(">[[:space:]]*[[:alpha:]][^<]*<", stopped))
  for (tip in c("Start", "Open in browser (once it runs)", "Show log", "Open folder in Finder", "Delete")) {
    expect_match(stopped, sprintf("title=\"%s\" aria-label=\"%s\" data-launcher-tooltip", tip, tip), fixed = TRUE)
  }
  expect_match(html("running"), "title=\"Delete (stop it first)\"", fixed = TRUE)
  # Delete asks with a second click
  expect_match(stopped, "data-launcher-confirm=\"Delete?\"", fixed = TRUE)
})

test_that("Start asks for the host and port too, and its dialog stays open, with the problem as a toast, when the port is refused", {
  skip_without_launcher_packages()
  app <- launcher_app_env()
  fx <- new_launcher_fixture()
  ctx <- fixture_context(app, fx)
  id <- "session-251213-101500-EST-BB22"
  dir.create(file.path(fx$session_root, id), recursive = TRUE)
  port <- launcher_free_port()
  pid <- spawn_http_server(fx$tmp, port)
  owner <- ravemanager:::port_owner(port)
  server <- launcher_module_server(app, "apps")
  mock <- recording_session()

  shiny::testServer(server, session = mock$session, {
    session$flushReact()
    session$setInputs(action = list(action = "start", id = id, nonce = 1))
    expect_match(last_modal(mock), paste("Start", id), fixed = TRUE)
    # Made in Terminal: its profile was not recorded, so the dialog asks for
    # one that keeps its sessions where it is
    expect_match(last_modal(mock), "Its profile was not recorded: choose one.", fixed = TRUE)
    shown <- length(mock$modals())
    # A port another program uses: the dialog stays as it is (it is not
    # closed or shown again, so the host and port given stay), and an error
    # toast names the program
    session$setInputs(start_host = "0.0.0.0", start_port = port)
    session$setInputs(start_confirm = 1)
    expect_identical(length(mock$modals()), shown)
    expect_identical(notice()$type, "danger")
    expect_identical(notice()$field, "port")
    toast <- last_toast(mock)
    expect_match(toast$class, "text-bg-danger", fixed = TRUE)
    expect_false(toast$autohide)
    expect_match(toast$body, sprintf("Port %d", port), fixed = TRUE)
    expect_match(toast$body, as.character(pid), fixed = TRUE)
    expect_match(toast$body, owner[["command"]], fixed = TRUE)
    # A port that is not a number from 1024 to 65535 is refused the same way
    clicks <- 1
    for (bad in list(80, 70000, 8788.5, "abc")) {
      clicks <- clicks + 1
      session$setInputs(start_port = bad)
      session$setInputs(start_confirm = clicks)
      expect_match(last_toast(mock)$body, "The port must be a number from 1024 to 65535", fixed = TRUE, info = bad)
      expect_identical(length(mock$modals()), shown, info = bad)
    }
    expect_identical(length(toasts(mock)), 5L)
    # Nothing was started
    for (i in 1:5) {
      app$supervisor_tick(ctx$supervisor)
    }
    expect_identical(stand_in_calls(fx), character())
    expect_identical(server_dcf(fx, id), character())
    expect_identical(ctx$test_record$opened, character())
  })
})

test_that("a session can listen on every network interface, on a random free port when the port is empty or 0", {
  skip_without_launcher_packages()
  app <- launcher_app_env()
  fx <- new_launcher_fixture()
  ctx <- fixture_context(app, fx)
  server <- launcher_module_server(app, "apps")
  mock <- recording_session()

  shiny::testServer(server, session = mock$session, {
    session$flushReact()
    session$setInputs(new_session = 1)
    session$setInputs(start_host = "0.0.0.0", start_port = 0)
    session$setInputs(start_confirm = 1)
    expect_identical(last_modal(mock), "")
    running <- wait_until(function() {
      app$supervisor_tick(ctx$supervisor)
      ids <- list.files(fx$session_root, pattern = "NEW1$")
      length(ids) == 1 && identical(unname(server_dcf(fx, ids)["Status"]), "running")
    }, timeout = 120)
    expect_true(running, info = paste(stand_in_calls(fx), collapse = "\n"))
    id <- list.files(fx$session_root, pattern = "NEW1$")
    record <- server_dcf(fx, id)
    expect_identical(record[["Host"]], "0.0.0.0")
    port <- as.integer(record[["Port"]])
    expect_true(port >= 1024L && port <= 65535L)
    # The launcher reaches it, and opens it, at 127.0.0.1
    url <- sprintf("http://127.0.0.1:%d/", port)
    expect_identical(record[["URL"]], url)
    expect_identical(ctx$test_record$opened, url)
    expect_identical(stand_in_calls(fx)[[2]],
                     sprintf("%s|start --session %s --host 0.0.0.0 --port %d --no-browser", fx$profile, id, port))
    # The notice names the port other computers use
    expect_identical(ctx$message$type, "success")
    expect_match(ctx$message$text, sprintf("on port %d of this Mac", port), fixed = TRUE)
    poll_round(ctx, session)
    expect_identical(sessions()$status, "running")
    # and the notice shows what the start found out
    expect_identical(notice()$type, "success")
    expect_match(notice()$text, sprintf("on port %d of this Mac", port), fixed = TRUE)
    # The row shows where it listens, all interfaces; its link opens it at
    # 127.0.0.1
    expect_identical(sessions()$host, "0.0.0.0")
    expect_match(apps_row(output$sessions$html, id), sprintf(
      "<a href=\"%s\" title=\"Open in browser\"[^>]*>0\\.0\\.0\\.0:%d</a>", gsub(".", "\\.", url, fixed = TRUE), port
    ))
  })
})

test_that("the start dialog's port is a random free one when empty, NA or 0, and otherwise a free one from 1024 to 65535; the host one of two", {
  skip_without_launcher_packages()
  app <- launcher_app_env()
  for (random in list(NULL, NA, NA_real_, NA_character_, "", " ", 0, 0L, "0")) {
    chosen <- app$choose_session_port(random)
    expect_null(chosen$notice, info = deparse(random))
    expect_true(is.integer(chosen$port) && chosen$port >= 1024L, info = deparse(random))
  }
  for (bad in list(80, 1023, 65536, 8788.5, -1, "abc", c(8788, 8789))) {
    chosen <- app$choose_session_port(bad)
    expect_null(chosen$port, info = deparse(bad))
    expect_identical(chosen$notice$type, "danger", info = deparse(bad))
    expect_identical(chosen$notice$field, "port", info = deparse(bad))
  }
  port <- launcher_free_port()
  expect_identical(app$choose_session_port(port), list(port = as.integer(port)))
  expect_identical(app$choose_session_port(as.character(port), "0.0.0.0"), list(port = as.integer(port)))

  # A host other than the two the dialog has is refused, and nothing starts
  fx <- new_launcher_fixture()
  ctx <- fixture_context(app, fx)
  for (host in list("10.1.2.3", "localhost", NULL, c("127.0.0.1", "0.0.0.0"))) {
    notice <- app$apps_start_session(ctx, NULL, NA, host)
    expect_identical(notice$field, "host", info = deparse(host))
  }
  expect_identical(length(ctx$supervisor$tasks), 0L)
  expect_identical(stand_in_calls(fx), character())
})

test_that("a row's address is where its session listens, or listened last, and Start's dialog starts from it", {
  skip_without_launcher_packages()
  app <- launcher_app_env()
  module <- environment(launcher_module_server(app, "apps"))
  fx <- new_launcher_fixture()
  ctx <- fixture_context(app, fx)
  # Stopped, last on all interfaces; one a start task holds, on another port
  # than its last start's; one whose record has a host and a port the dialog
  # does not offer (written by hand: a start in Terminal records none); one
  # made in Terminal and never started from the launcher
  last <- "session-251213-101500-EST-BB22"
  busy <- "session-251203-090200-EST-DD44"
  odd <- "session-251202-090200-EST-CC33"
  never <- "session-251201-090200-EST-AA11"
  for (id in c(last, busy, odd, never)) {
    dir.create(file.path(fx$session_root, id), recursive = TRUE)
  }
  record <- function(id, fields) {
    dir <- ravemanager:::session_log_dir(id, ctx$paths)
    dir.create(dir, recursive = TRUE)
    ravemanager:::write_state_dcf(file.path(dir, "server.dcf"), c(SessionId = id, Status = "stopped", fields))
  }
  record(last, c(Host = "0.0.0.0", Port = "8123", URL = "http://127.0.0.1:8123/"))
  record(busy, c(Host = "127.0.0.1", Port = "8125"))
  record(odd, c(Host = "::1", Port = "80"))
  # Not run: nothing ticks the supervisor here
  task <- app$start_session_task(ctx, busy, 8124L, fx$profile, "0.0.0.0")

  listed <- app$apps_sessions(ctx)
  expect_identical(listed$id, c(last, busy, odd, never))
  expect_identical(listed$status, c("stopped", "starting", "stopped", "stopped"))
  # A start under way listens where its task says, not where it did last
  expect_identical(listed$host, c("0.0.0.0", "0.0.0.0", "::1", NA))
  expect_identical(listed$port, c(8123L, 8124L, 80L, NA))
  html <- as.character(module$apps_sessions_ui(listed, "apps-action"))
  address <- function(id) {
    sub("(?s).*<td class=\"launcher-fit launcher-session-address\">\\s*(.*?)\\s*</td>.*", "\\1",
        apps_row(html, id), perl = TRUE)
  }
  expect_identical(address(last), paste0(
    "<span class=\"text-muted\" title=\"Where its last start listened: it is not running\">0.0.0.0:8123</span>"
  ))
  expect_identical(address(busy), paste0(
    "<span class=\"text-muted\" title=\"Starting here: a link once it runs\">0.0.0.0:8124</span>"
  ))
  # An IPv6 host is in brackets
  expect_identical(address(odd), paste0(
    "<span class=\"text-muted\" title=\"Where its last start listened: it is not running\">[::1]:80</span>"
  ))
  expect_identical(address(never), paste0(
    "<span class=\"text-muted\" title=\"Not known: not started from the launcher, and not running\">-</span>"
  ))
  # A link only for a session that runs
  expect_false(grepl("<a ", html, fixed = TRUE))
  # A port recorded without its host (an older launcher's record)
  expect_identical(app$session_address(NA_character_, 8123L), "port 8123")
  expect_identical(app$session_address("127.0.0.1", NA_integer_), "")
  expect_identical(app$session_link(NA_character_, 8123L), "http://127.0.0.1:8123/")
  expect_identical(app$session_link("http://127.0.0.1:8126/", 8123L), "http://127.0.0.1:8126/")

  # Start's dialog starts from the host and the port of the session's last
  # start; a new session's, and one whose host or port it would refuse,
  # from localhost and a random port
  expect_identical(app$apps_start_address(ctx, last), list(host = "0.0.0.0", port = 8123L))
  for (id in list(NULL, odd, never)) {
    expect_identical(app$apps_start_address(ctx, id), list(host = "127.0.0.1", port = NULL), info = deparse(id))
  }
  ns <- shiny::NS("apps")
  dialog <- function(id) {
    as.character(module$apps_start_dialog(ns, id, app$apps_start_choices(ctx, id), app$apps_start_address(ctx, id)))
  }
  shown <- dialog(last)
  expect_match(shown, "<option value=\"0.0.0.0\" selected>", fixed = TRUE)
  expect_match(shown, "<input id=\"apps-start_port\" type=\"number\"[^>]*value=\"8123\"")
  expect_match(shown, "Its last start used this port.", fixed = TRUE)
  shown <- dialog(odd)
  expect_match(shown, "<option value=\"127.0.0.1\" selected>", fixed = TRUE)
  expect_false(grepl("<input id=\"apps-start_port\"[^>]*value=", shown))
  expect_false(grepl("Its last start used this port.", shown, fixed = TRUE))

  app$session_task_cancel(ctx, task)
  expect_identical(app$apps_sessions(ctx)$port, c(8123L, 8125L, 80L, NA))
})

test_that("the session keeps the profile it was started with: Start uses it again, whatever the page sends", {
  skip_without_launcher_packages()
  app <- launcher_app_env()
  fx <- new_launcher_fixture()
  ctx <- fixture_context(app, fx)
  # The account's own copy of the installer's profile, the default one: the
  # same session folder (the stand-in makes new sessions there)
  dir.create(ctx$paths$profiles, recursive = TRUE)
  mine <- file.path(ctx$paths$profiles, "mine.dcf")
  file.copy(fx$profile, mine)
  app$set_default_profile(ctx, mine)
  server <- launcher_module_server(app, "apps")
  port <- launcher_free_port()
  mock <- recording_session()
  running <- function(id) {
    wait_until(function() {
      app$supervisor_tick(ctx$supervisor)
      identical(unname(server_dcf(fx, id)["Status"]), "running")
    }, timeout = 120)
  }

  shiny::testServer(server, session = mock$session, {
    session$flushReact()
    session$setInputs(new_session = 1)
    dialog <- last_modal(mock)
    expect_match(dialog, sprintf("<option value=\"%s\" selected>mine (User)</option>", mine), fixed = TRUE)
    expect_match(dialog, sprintf("<option value=\"%s\">default (Application)</option>", fx$profile), fixed = TRUE)
    # The menu's value, as the page sends it
    session$setInputs(start_profile = mine, start_host = "127.0.0.1", start_port = port, start_confirm = 1)
    expect_true(wait_until(function() {
      app$supervisor_tick(ctx$supervisor)
      length(list.files(fx$session_root, pattern = "NEW1$")) == 1
    }, timeout = 60))
    id <- list.files(fx$session_root, pattern = "NEW1$")
    expect_true(running(id), info = paste(stand_in_calls(fx), collapse = "\n"))
    expect_identical(server_dcf(fx, id)[["Profile"]], mine)
    poll_round(ctx, session)
    expect_identical(sessions()$profile, mine)
    expect_match(apps_row(output$sessions$html, id), sprintf("<span title=\"%s\">mine (User)</span>", mine),
                 fixed = TRUE)

    # Stop: with its profile too
    session$setInputs(action = list(action = "stop", id = id, nonce = 1))
    expect_true(wait_until(function() {
      app$supervisor_tick(ctx$supervisor)
      app$queue_status(ctx$supervisor)$running == 0L &&
        identical(unname(server_dcf(fx, id)["Status"]), "stopped")
    }, 60))
    poll_round(ctx, session)

    # Start: its own profile, as text, and no menu; the host and the port of
    # its last start first
    session$setInputs(action = list(action = "start", id = id, nonce = 2))
    dialog <- last_modal(mock)
    expect_false(grepl(session$ns("start_profile"), dialog, fixed = TRUE))
    expect_match(dialog, sprintf("title=\"%s\">mine (User)</div>", mine), fixed = TRUE)
    expect_match(dialog, "The profile it was started with.", fixed = TRUE)
    expect_match(dialog, "<option value=\"127.0.0.1\" selected>", fixed = TRUE)
    expect_match(dialog, sprintf("<input id=\"%s\" type=\"number\"[^>]*value=\"%d\"", session$ns("start_port"), port))
    expect_match(dialog, "Its last start used this port. Leave it empty, or 0, for a random free port", fixed = TRUE)
    # The menu's value the page kept from before is not used; the port,
    # emptied, is a random one
    session$setInputs(start_profile = fx$profile, start_port = NA, start_confirm = 2)
    expect_true(running(id), info = paste(stand_in_calls(fx), collapse = "\n"))
  })
  calls <- stand_in_calls(fx)
  expect_identical(calls[1:3], c(
    paste0(mine, "|session new"),
    sprintf("%s|start --session %s --host 127.0.0.1 --port %d --no-browser", mine, list.files(fx$session_root), port),
    sprintf("%s|session stop %s", mine, list.files(fx$session_root))
  ))
  expect_match(calls[[4]], sprintf("%s|start --session %s --host 127.0.0.1 --port", mine, list.files(fx$session_root)),
               fixed = TRUE)
  # Starting chose no default: it is still the one saved last
  expect_identical(app$launcher_default_profile(ctx), mine)
})

test_that("Apps lists the sessions of every profile; Start asks for a profile when the session's is not known or gone, and refuses one that cannot start it", {
  skip_without_launcher_packages()
  app <- launcher_app_env()
  fx <- new_launcher_fixture()
  ctx <- fixture_context(app, fx)
  dir.create(ctx$paths$profiles, recursive = TRUE)
  write_fields <- function(path, changes) {
    fields <- read_profile_fields(fx$profile)
    fields[names(changes)] <- changes
    write.dcf(matrix(unname(fields), nrow = 1, dimnames = list(NULL, names(fields))), path,
              width = 10000, keep.white = names(fields))
    path
  }
  # A profile with its own session folder, and one with a problem `rave
  # --profile` refuses (no library) whose session folder is the installer's
  elsewhere <- write_fields(file.path(ctx$paths$profiles, "elsewhere.dcf"),
                            c("paths/runtime_root" = file.path(fx$tmp, "runtime-elsewhere")))
  broken <- write_fields(file.path(ctx$paths$profiles, "broken.dcf"),
                         c("paths/library" = file.path(fx$tmp, "no library")))
  elsewhere_root <- as.character(ravemanager:::session_root_for_profile(elsewhere, user = fx$user))
  # Made in Terminal, in the installer's folder; started by the launcher with
  # a profile deleted since; made in Terminal, in elsewhere's folder
  plain <- "session-251213-101500-EST-BB22"
  gone <- "session-251214-101500-EST-CC33"
  away <- "session-251215-090000-EST-DD44"
  dir.create(file.path(fx$session_root, plain))
  dir.create(file.path(fx$session_root, gone))
  dir.create(file.path(elsewhere_root, away), recursive = TRUE)
  record_dir <- ravemanager:::session_log_dir(gone, ctx$paths)
  dir.create(record_dir, recursive = TRUE)
  ravemanager:::write_state_dcf(
    file.path(record_dir, "server.dcf"),
    c(SessionId = gone, Status = "stopped", Profile = file.path(ctx$paths$profiles, "gone.dcf"),
      SessionPath = file.path(fx$session_root, gone))
  )
  server <- launcher_module_server(app, "apps")
  mock <- recording_session()

  shiny::testServer(server, session = mock$session, {
    session$flushReact()
    listed <- sessions()
    expect_identical(listed$id, c(away, gone, plain))
    expect_identical(listed$profile, c(NA, file.path(ctx$paths$profiles, "gone.dcf"), NA))
    html <- output$sessions$html
    expect_match(apps_row(html, gone), ">gone (missing)</span>", fixed = TRUE)
    expect_match(apps_row(html, away), ">unknown</span>", fixed = TRUE)

    # Not recorded: the profiles that keep their sessions where it is, the
    # default one first
    session$setInputs(action = list(action = "start", id = plain, nonce = 1))
    dialog <- last_modal(mock)
    expect_match(dialog, "Its profile was not recorded: choose one.", fixed = TRUE)
    expect_match(dialog, sprintf("<option value=\"%s\" selected>default (Application)</option>", fx$profile),
                 fixed = TRUE)
    expect_match(dialog, sprintf("<option value=\"%s\">broken (User)</option>", broken), fixed = TRUE)
    expect_false(grepl("elsewhere", dialog, fixed = TRUE))
    shown <- length(mock$modals())
    # One with problems is refused: a toast lists them, and the dialog stays
    session$setInputs(start_profile = broken, start_port = NA, start_confirm = 1)
    expect_identical(notice()$field, "profile")
    expect_match(notice()$text, "broken (User) has problems, so RAVE cannot start with it.", fixed = TRUE)
    expect_true(any(grepl("paths/library", notice()$items, fixed = TRUE)))
    expect_match(last_toast(mock)$body, "<li>", fixed = TRUE)
    expect_identical(length(mock$modals()), shown)
    # One whose sessions are elsewhere cannot start it either
    refused <- app$apps_start_session(ctx, plain, NA, "127.0.0.1", elsewhere)
    expect_identical(refused$field, "profile")
    expect_match(refused$text, sprintf("elsewhere (User) keeps its sessions in another folder, so it cannot start %s.", plain),
                 fixed = TRUE)

    # Its profile is gone: the dialog says so
    session$setInputs(action = list(action = "start", id = gone, nonce = 2))
    expect_match(last_modal(mock), "Its profile, gone (missing), is gone or keeps its sessions elsewhere now: choose another.",
                 fixed = TRUE)
    # In elsewhere's folder: only elsewhere
    session$setInputs(action = list(action = "start", id = away, nonce = 3))
    dialog <- last_modal(mock)
    expect_match(dialog, sprintf("<option value=\"%s\" selected>elsewhere (User)</option>", elsewhere), fixed = TRUE)
    expect_false(grepl("default (Application)", dialog, fixed = TRUE))
  })
  # Stop runs with the session's profile, or one that keeps its sessions
  # where it is and that `rave` takes
  expect_identical(app$apps_stop_profile(ctx, app$apps_session_row(ctx, gone)), fx$profile)
  expect_identical(app$apps_stop_profile(ctx, app$apps_session_row(ctx, away)), elsewhere)
  # Nothing was started
  expect_identical(stand_in_calls(fx), character())
})

# ---- Profile ----

# The labels of a menu's options, in order
option_labels <- function(html) {
  options <- regmatches(html, gregexpr("<option[^>]*>[^<]*</option>", html))[[1]]
  gsub("&amp;", "&", gsub("<[^>]*>", "", options), fixed = TRUE)
}

# A file as shiny's file input gives it to the server: its own name and the
# path of the copy
uploaded_file <- function(path, name = basename(path)) {
  data.frame(name = name, size = file.size(path), type = "", datapath = path, stringsAsFactors = FALSE)
}

# The editor's text fields, by input id without the namespace
text_field_ids <- function(html, ns) {
  ids <- regmatches(html, gregexpr("<input id=\"[^\"]+\" type=\"text\"", html))[[1]]
  sub(ns(""), "", sub("<input id=\"([^\"]+)\".*", "\\1", ids), fixed = TRUE)
}

test_that("Profile is a card: the menu of profiles in its header, the fields with what each is, the read-only ones folded", {
  skip_without_launcher_packages()
  app <- launcher_app_env()
  fx <- new_launcher_fixture()
  ctx <- fixture_context(app, fx)
  server <- launcher_module_server(app, "profile")
  before <- read_profile_fields(fx$profile)
  ui <- as.character(environment(server)$profile_ui(shiny::NS("profile")))
  expect_match(ui, "class=\"card card-single", fixed = TRUE)
  expect_match(ui, "<h5 class=\"card-title\">RAVE Profile</h5>", fixed = TRUE)
  expect_false(grepl("<h4", ui, fixed = TRUE))
  mock <- recording_session()

  shiny::testServer(server, session = mock$session, {
    session$flushReact()
    # The menu: the installer's profile, the default one, chosen, then
    # [Import profile]
    picker <- output$picker$html
    expect_match(picker, ">Profile</label>", fixed = TRUE)
    expect_identical(option_labels(picker), c("default (Application)", "[Import profile]"))
    expect_match(picker, sprintf("<option value=\"%s\" selected>", fx$profile), fixed = TRUE)
    html <- output$editor$html
    expect_match(html, sprintf("<span class=\"badge text-bg-secondary me-1\">Application</span>\n  %s", fx$profile),
                 fixed = TRUE)
    # An application profile: the data folders and the template brain, each
    # with what it is
    expect_identical(text_field_ids(html, session$ns), c("data", "raw", "bids"))
    expect_match(html, "Path to processing folder (<code>paths/data</code>)", fixed = TRUE)
    expect_match(html, "Path to raw input folder (<code>paths/raw</code>)", fixed = TRUE)
    expect_match(html, "Path to BIDS root (<code>paths/bids</code>)", fixed = TRUE)
    expect_match(html, "Default template brain (<code>threeBrain/template_subject</code>)", fixed = TRUE)
    for (field in c("paths/data", "paths/raw", "paths/bids")) {
      expect_match(html, before[[field]], fixed = TRUE)
    }
    # The runtime folder and the library are read only: no field, but
    # folded with the other fields not edited here, with what each is
    details <- regmatches(html, regexpr("(?s)<details.*</details>", html, perl = TRUE))
    expect_length(details, 1)
    expect_false(grepl("<details[^>]*\\sopen", details))
    expect_match(details, "Read-only fields (4)", fixed = TRUE)
    expect_match(details, "Path to R library (<code>paths/library</code>)", fixed = TRUE)
    expect_match(details, "Path to runtime folder (sessions and cache) (<code>paths/runtime_root</code>)", fixed = TRUE)
    expect_match(details, "Path to RAVE build (<code>build/root</code>)", fixed = TRUE)
    expect_match(details, "Path to shared root (<code>paths/share_root</code>)", fixed = TRUE)
    expect_match(details, before[["paths/runtime_root"]], fixed = TRUE)
    # Validate & Save, Validate and Revert; no Save as, and no alert
    for (id in c("save", "validate", "revert")) {
      expect_false(button_disabled(html, session$ns(id)), info = id)
    }
    expect_match(html, "Validate &amp; Save", fixed = TRUE)
    expect_false(grepl("Save as", html, fixed = TRUE))
    expect_false(grepl("alert", paste(html, picker), fixed = TRUE))
    # RAVE.app's folder chooser fills a field
    session$setInputs(raw_chosen = "/Volumes/lab/raw")
    updates <- Filter(function(x) identical(x$id, "raw"), mock$input_messages())
    expect_length(updates, 1)
    expect_identical(updates[[1]]$message$value, "/Volumes/lab/raw")
  })
})

test_that("a profile of the account's own lets the library, pandoc and the conda environment be edited too, and not conda", {
  skip_without_launcher_packages()
  app <- launcher_app_env()
  fx <- new_launcher_fixture()
  ctx <- fixture_context(app, fx)
  server <- launcher_module_server(app, "profile")
  dir.create(ctx$paths$profiles, recursive = TRUE)
  mine <- file.path(ctx$paths$profiles, "mine.dcf")
  # The fixture's profile has the library already
  fields <- read_profile_fields(fx$profile)
  fields[c("paths/library", "paths/pandoc", "paths/conda", "paths/bin")] <- c(
    file.path(fx$build, "library"), file.path(fx$tmp, "pandoc"), file.path(fx$tmp, "conda"), file.path(fx$tmp, "bin")
  )
  write.dcf(matrix(unname(fields), nrow = 1, dimnames = list(NULL, names(fields))), mine,
            width = 10000, keep.white = names(fields))
  pandoc <- file.path(fx$tmp, "other pandoc")
  # The account's own Python, as rpymat makes it; it need not be there yet
  environment <- file.path(fx$tmp, "my conda", "envs", "rpymat-conda-env")
  mock <- recording_session()

  shiny::testServer(server, session = mock$session, {
    session$flushReact()
    session$setInputs(profile = mine)
    expect_null(notice())
    html <- output$editor$html
    expect_match(html, "<span class=\"badge text-bg-primary me-1\">User</span>", fixed = TRUE)
    expect_identical(text_field_ids(html, session$ns), c("data", "raw", "bids", "library", "pandoc", "conda_env"))
    expect_match(html, "Path to R library (<code>paths/library</code>)", fixed = TRUE)
    expect_match(html, "Path to pandoc (<code>paths/pandoc</code>)", fixed = TRUE)
    expect_match(html, "Path to RAVE's conda environment (<code>paths/conda_env</code>)", fixed = TRUE)
    # conda is read only
    details <- regmatches(html, regexpr("(?s)<details.*</details>", html, perl = TRUE))
    expect_match(details, "Read-only fields (5)", fixed = TRUE)
    expect_match(details, "Path to RAVE's programs (<code>paths/bin</code>)", fixed = TRUE)
    expect_match(details, "Path to conda (<code>paths/conda</code>)", fixed = TRUE)
    expect_false(grepl("paths/library", details, fixed = TRUE))
    # RAVE.app's folder chooser fills them too
    session$setInputs(pandoc_chosen = pandoc)
    updates <- Filter(function(x) identical(x$id, "pandoc"), mock$input_messages())
    expect_identical(updates[[length(updates)]]$message$value, pandoc)
    session$setInputs(conda_env_chosen = environment)
    updates <- Filter(function(x) identical(x$id, "conda_env"), mock$input_messages())
    expect_identical(updates[[length(updates)]]$message$value, environment)
    # An environment rpymat cannot use is a problem: rpymat names its own
    # rpymat-conda-env or <name>-rpymat-conda-env
    elsewhere <- file.path(fx$tmp, "my conda", "envs", "rave")
    session$setInputs(conda_env = elsewhere, validate = 1)
    expect_match(last_toast(mock)$body, sprintf("paths/conda_env %s is not an environment rpymat can use", elsewhere),
                 fixed = TRUE)
    session$setInputs(pandoc = pandoc, conda_env = environment, save = 1)
    expect_identical(notice(), list(type = "success", text = "Saved mine (User)."))

    # On an application profile they are read only, whatever the page sends
    session$setInputs(profile = fx$profile)
    html <- output$editor$html
    expect_identical(text_field_ids(html, session$ns), c("data", "raw", "bids"))
    expect_match(regmatches(html, regexpr("(?s)<details.*</details>", html, perl = TRUE)), "Read-only fields (4)",
                 fixed = TRUE)
    session$setInputs(library = "/elsewhere/library", save = 2)
    expect_identical(notice(), list(type = "info", text = "Nothing to save."))
  })
  saved <- read_profile_fields(mine)
  expect_identical(saved[["paths/pandoc"]], pandoc)
  expect_identical(saved[["paths/conda_env"]], environment)
  expect_identical(saved[["paths/conda"]], file.path(fx$tmp, "conda"))
  expect_false(file.exists(file.path(ctx$paths$profiles, "default.dcf")))
})

test_that("Validate & Save on an application profile saves the account's own copy, only once it is valid, with only the edited fields changed", {
  skip_without_launcher_packages()
  app <- launcher_app_env()
  fx <- new_launcher_fixture()
  ctx <- fixture_context(app, fx)
  server <- launcher_module_server(app, "profile")
  before <- read_profile_fields(fx$profile)
  copy <- file.path(ctx$paths$profiles, "default.dcf")
  data <- file.path(fx$tmp, "lab", "data")
  mock <- recording_session()

  shiny::testServer(server, session = mock$session, {
    session$flushReact()
    expect_identical(state$path, fx$profile)
    # Nothing changed: nothing to save
    session$setInputs(save = 1)
    expect_identical(notice(), list(type = "info", text = "Nothing to save."))
    expect_identical(last_toast(mock)$body, "Nothing to save.")
    expect_false(file.exists(copy))
    # A change Validate finds a problem in is not saved: an error, with the
    # problems, that stays until it is closed
    session$setInputs(data = "/nonexistent-rave-launcher-test/data", save = 2)
    expect_identical(notice()$type, "danger")
    toast <- last_toast(mock)
    expect_match(toast$class, "text-bg-danger", fixed = TRUE)
    expect_false(toast$autohide)
    expect_match(toast$body, "Not saved. Fix these problems first:", fixed = TRUE)
    expect_match(toast$body, "<li>paths/data /nonexistent-rave-launcher-test/data does not exist and cannot be created</li>",
                 fixed = TRUE)
    expect_false(file.exists(copy))
    expect_identical(state$path, fx$profile)
    # A valid one is saved as the account's own copy, the default profile
    # now
    session$setInputs(data = data, save = 3)
    expect_identical(notice(), list(type = "success", text = "Saved as default (User)."))
    expect_true(last_toast(mock)$autohide)
    expect_identical(state$path, copy)
    expect_identical(app$launcher_default_profile(ctx), copy)
    expect_identical(fixture_settings(fx)[["Profile"]], copy)
    expect_identical(option_labels(output$picker$html),
                     c("default (Application)", "default (User)", "[Import profile]"))
    expect_identical(problems(), character())

    # Back on the application profile, a second copy is not made: the
    # account changes its own one
    session$setInputs(profile = fx$profile)
    expect_identical(state$path, fx$profile)
    html <- output$editor$html
    expect_true(button_disabled(html, session$ns("save")))
    expect_match(html, "default (User) exists: choose it to make changes.", fixed = TRUE)
    session$setInputs(data = file.path(fx$tmp, "other"), save = 4)
    expect_identical(notice(), list(type = "danger", text = "default (User) exists: choose it to make changes."))
  })
  after <- read_profile_fields(copy)
  # Only the edited field changed: same fields, in the same order
  expect_identical(names(after), names(before))
  expect_identical(after[["paths/data"]], data)
  expect_identical(after[names(after) != "paths/data"], before[names(before) != "paths/data"])
  expect_identical(read_profile_fields(fx$profile), before)
  expect_identical(list.files(ctx$paths$profiles), "default.dcf")
})

test_that("Validate & Save saves a profile of the account's own in place and makes it the default, and not one this account cannot write", {
  skip_without_launcher_packages()
  skip_if(identical(Sys.info()[["effective_user"]], "root"), "root can write anywhere")
  app <- launcher_app_env()
  fx <- new_launcher_fixture()
  ctx <- fixture_context(app, fx)
  server <- launcher_module_server(app, "profile")
  dir.create(ctx$paths$profiles, recursive = TRUE)
  mine <- file.path(ctx$paths$profiles, "mine.dcf")
  locked <- file.path(ctx$paths$profiles, "locked.dcf")
  file.copy(fx$profile, c(mine, locked))
  Sys.chmod(locked, "0444", use_umask = FALSE)
  before <- read_profile_fields(mine)
  locked_before <- read_profile_fields(locked)
  bids <- file.path(fx$tmp, "mine", "bids")
  mock <- recording_session()

  shiny::testServer(server, session = mock$session, {
    session$flushReact()
    # Choosing it only shows it
    session$setInputs(profile = mine)
    expect_identical(state$path, mine)
    expect_identical(app$launcher_default_profile(ctx), fx$profile)
    html <- output$editor$html
    expect_match(html, sprintf("<span class=\"badge text-bg-primary me-1\">User</span>\n  %s", mine), fixed = TRUE)
    expect_false(button_disabled(html, session$ns("save")))
    session$setInputs(bids = bids, save = 1)
    expect_identical(notice(), list(type = "success", text = "Saved mine (User)."))
    expect_identical(state$path, mine)
    expect_identical(app$launcher_default_profile(ctx), mine)
    # A profile this account cannot write: Validate & Save is disabled with
    # why, and refuses whatever the page sends
    session$setInputs(profile = locked)
    html <- output$editor$html
    expect_true(button_disabled(html, session$ns("save")))
    expect_match(html, "This account cannot write this profile.", fixed = TRUE)
    session$setInputs(bids = file.path(fx$tmp, "x"), save = 2)
    expect_identical(notice(), list(type = "danger", text = "This account cannot write this profile."))
    expect_identical(app$launcher_default_profile(ctx), mine)
  })
  after <- read_profile_fields(mine)
  expect_identical(after[["paths/bids"]], bids)
  expect_identical(after[names(after) != "paths/bids"], before[names(before) != "paths/bids"])
  expect_identical(read_profile_fields(locked), locked_before)
  expect_identical(sort(list.files(ctx$paths$profiles)), c("locked.dcf", "mine.dcf"))
})

test_that("Import profile asks for a .dcf file and a name; the profile is Unsaved until Validate & Save finds no problems in it", {
  skip_without_launcher_packages()
  app <- launcher_app_env()
  fx <- new_launcher_fixture()
  ctx <- fixture_context(app, fx)
  server <- launcher_module_server(app, "profile")
  before <- read_profile_fields(fx$profile)
  # The files to import, as uploaded: a profile, and files that are not one
  uploads <- file.path(fx$tmp, "uploads")
  dir.create(uploads)
  profile_file <- file.path(uploads, "Lab Copy.dcf")
  file.copy(fx$profile, profile_file)
  additions <- file.path(uploads, "additions.dcf")
  write.dcf(data.frame(Package = c("foo", "bar"), Added = "2026-12-01T09:00:00-05:00",
                       stringsAsFactors = FALSE), additions)
  text <- file.path(uploads, "profile.txt")
  file.copy(fx$profile, text)
  saved <- file.path(ctx$paths$profiles, "mine.dcf")
  data <- file.path(fx$tmp, "mine", "data")
  mock <- recording_session()

  shiny::testServer(server, session = mock$session, {
    session$flushReact()
    # [Import profile] opens the dialog, and the menu goes back to the
    # profile shown
    session$setInputs(profile = "[import]")
    dialog <- last_modal(mock)
    expect_match(dialog, "Import a profile", fixed = TRUE)
    expect_match(dialog, sprintf("id=\"%s\"", session$ns("import_file")), fixed = TRUE)
    expect_match(dialog, sprintf("id=\"%s\"", session$ns("import_name")), fixed = TRUE)
    if (requireNamespace("dipsaus", quietly = TRUE)) {
      expect_match(dialog, "dipsaus-fancy-file-input", fixed = TRUE)
    }
    expect_false(grepl("alert", dialog, fixed = TRUE))
    menu <- Filter(function(x) identical(x$id, "profile"), mock$input_messages())
    expect_identical(menu[[length(menu)]]$message$value, fx$profile)
    expect_identical(state$path, fx$profile)
    shown <- length(mock$modals())

    # What is wrong shows as a toast, and the dialog stays
    refused <- function(text) {
      expect_identical(notice(), list(type = "danger", text = text))
      expect_identical(last_toast(mock)$body, htmltools::htmlEscape(text))
      expect_identical(length(mock$modals()), shown)
    }
    session$setInputs(import_name = "mine", import_confirm = 1)
    refused("Choose a .dcf file first.")
    session$setInputs(import_file = uploaded_file(additions))
    session$setInputs(import_confirm = 2)
    expect_match(notice()$text, "additions.dcf is not a RAVE profile", fixed = TRUE)
    session$setInputs(import_file = uploaded_file(text))
    session$setInputs(import_confirm = 3)
    refused("profile.txt is not a .dcf file.")
    # The file's name fills an empty name field
    session$setInputs(import_name = "")
    session$setInputs(import_file = uploaded_file(profile_file))
    name_updates <- Filter(function(x) identical(x$id, "import_name"), mock$input_messages())
    expect_identical(name_updates[[length(name_updates)]]$message$value, "Lab-Copy")
    # A name a profile has already, case aside, is refused, as is one that
    # is not a file name
    session$setInputs(import_name = "DEFAULT", import_confirm = 4)
    refused("default (Application) exists already. Choose another name.")
    session$setInputs(import_name = "../lab", import_confirm = 5)
    refused("../lab: use letters, digits, '.', '_' or '-', starting with a letter or a digit.")
    expect_false(dir.exists(ctx$paths$profiles))

    # Imported: shown as Unsaved, not the default, and nothing is written
    session$setInputs(import_name = "mine", import_confirm = 6)
    expect_identical(last_modal(mock), "")
    expect_identical(notice(), list(type = "info", text = "Imported mine, not saved yet."))
    imported <- state$path
    expect_false(identical(imported, fx$profile))
    expect_identical(option_labels(output$picker$html),
                     c("default (Application)", "mine (Unsaved)", "[Import profile]"))
    expect_match(output$picker$html, sprintf("<option value=\"%s\" selected>", imported), fixed = TRUE)
    html <- output$editor$html
    expect_match(html, "<span class=\"badge text-bg-warning me-1\">Unsaved</span>\n  Imported from Lab Copy.dcf",
                 fixed = TRUE)
    expect_identical(text_field_ids(html, session$ns), c("data", "raw", "bids", "library", "pandoc", "conda_env"))
    expect_false(dir.exists(ctx$paths$profiles))
    expect_identical(app$launcher_default_profile(ctx), fx$profile)
    expect_false("Profile" %in% names(fixture_settings(fx)) && nzchar(fixture_settings(fx)[["Profile"]]))
    # The launcher's poll leaves it on the page
    poll_round(ctx, session)
    expect_identical(state$path, imported)
    # Another profile and back: it is still there, not saved
    session$setInputs(profile = fx$profile)
    expect_identical(state$path, fx$profile)
    session$setInputs(profile = imported)
    expect_identical(state$path, imported)
    expect_identical(app$launcher_default_profile(ctx), fx$profile)

    # Validate & Save with a problem: nothing is saved
    session$setInputs(data = "/nonexistent-rave-launcher-test/data", save = 1)
    expect_identical(notice()$type, "danger")
    expect_match(last_toast(mock)$body, "paths/data /nonexistent-rave-launcher-test/data does not exist", fixed = TRUE)
    expect_false(file.exists(saved))
    expect_identical(state$path, imported)
    # Without problems, it is saved in the account's profiles and is the
    # default profile
    session$setInputs(data = data, save = 2)
    expect_identical(notice(), list(type = "success", text = "Saved as mine (User)."))
    expect_identical(state$path, saved)
    expect_identical(app$launcher_default_profile(ctx), saved)
    expect_identical(option_labels(output$picker$html),
                     c("default (Application)", "mine (User)", "[Import profile]"))
    expect_false(file.exists(imported))

    # Its name is taken now
    session$setInputs(profile = "[import]")
    session$setInputs(import_file = uploaded_file(profile_file))
    session$setInputs(import_name = "Mine", import_confirm = 7)
    expect_identical(notice(), list(type = "danger", text = "mine (User) exists already. Choose another name."))
  })
  after <- read_profile_fields(saved)
  expect_identical(after[["paths/data"]], data)
  expect_identical(after[names(after) != "paths/data"], before[names(before) != "paths/data"])
  expect_identical(read_profile_fields(fx$profile), before)
  expect_identical(list.files(ctx$paths$profiles), "mine.dcf")
})

test_that("an imported profile not saved goes with the page", {
  skip_without_launcher_packages()
  app <- launcher_app_env()
  fx <- new_launcher_fixture()
  ctx <- fixture_context(app, fx)
  server <- launcher_module_server(app, "profile")
  # Outside the application's folder (the fixture's installer profile is in
  # fx$tmp), as an upload is
  profile_file <- file.path(fx$tmp, "uploads", "lab.dcf")
  dir.create(dirname(profile_file))
  file.copy(fx$profile, profile_file)
  seen <- new.env(parent = emptyenv())
  shiny::testServer(server, {
    session$flushReact()
    session$setInputs(profile = "[import]")
    session$setInputs(import_file = uploaded_file(profile_file))
    session$setInputs(import_name = "kept", import_confirm = 1)
    seen$path <- state$path
    expect_true(file.exists(seen$path))
  })
  expect_false(file.exists(seen$path))
  expect_false(dir.exists(ctx$paths$profiles))
})

test_that("Validate shows the problems as a toast", {
  skip_without_launcher_packages()
  app <- launcher_app_env()
  fx <- new_launcher_fixture()
  ctx <- fixture_context(app, fx)
  server <- launcher_module_server(app, "profile")
  before <- read_profile_fields(fx$profile)
  mock <- recording_session()

  shiny::testServer(server, session = mock$session, {
    session$flushReact()
    session$setInputs(validate = 1)
    expect_identical(notice(), list(type = "success", text = "No problems found."))
    expect_match(last_toast(mock)$class, "text-bg-success", fixed = TRUE)
    # The values on the page are checked, before they are saved
    session$setInputs(data = "/nonexistent-rave-launcher-test/data", template_subject = "NoSuchBrain")
    session$setInputs(validate = 2)
    toast <- last_toast(mock)
    expect_match(toast$class, "text-bg-warning", fixed = TRUE)
    expect_match(toast$body, "This profile has problems:", fixed = TRUE)
    expect_match(toast$body, "paths/data /nonexistent-rave-launcher-test/data does not exist and cannot be created",
                 fixed = TRUE)
    expect_match(toast$body, "threeBrain/template_subject NoSuchBrain is not an installed template brain", fixed = TRUE)
    expect_length(problems(), 2)
    # Revert puts the saved values back, without a toast
    count <- length(toasts(mock))
    session$setInputs(revert = 1)
    expect_null(problems())
    expect_identical(length(toasts(mock)), count)
  })
  expect_identical(read_profile_fields(fx$profile), before)
})

test_that("the profiles to choose from are the application's and the account's; the one saved last is the default, remembered in user-settings.dcf", {
  skip_without_launcher_packages()
  app <- launcher_app_env()
  fx <- new_launcher_fixture()
  ctx <- fixture_context(app, fx)
  server <- launcher_module_server(app, "profile")
  dir.create(ctx$paths$profiles, recursive = TRUE)
  mine <- file.path(ctx$paths$profiles, "mine.dcf")
  file.copy(fx$profile, mine)
  # An administrator's profile next to the installer's, and a .dcf file
  # there that is not a profile (the packages added)
  shared <- file.path(fx$tmp, "shared-lab.dcf")
  file.copy(fx$profile, shared)
  write.dcf(data.frame(Package = c("foo", "bar"), Added = "2026-12-01T09:00:00-05:00",
                       stringsAsFactors = FALSE), file.path(fx$tmp, "additions.dcf"))
  # A profile in another folder, which an earlier launcher could open
  opened <- file.path(fx$tmp, "elsewhere", "opened.dcf")
  dir.create(dirname(opened))
  file.copy(fx$profile, opened)
  mock <- recording_session()

  choices <- app$launcher_profile_choices(ctx)
  expect_identical(choices$label, c("default (Application)", "shared-lab (Application)", "mine (User)"))
  expect_identical(choices$path, c(fx$profile, shared, mine))
  expect_identical(choices$kind, c("application", "application", "user"))

  shiny::testServer(server, session = mock$session, {
    session$flushReact()
    expect_identical(option_labels(output$picker$html),
                     c("default (Application)", "shared-lab (Application)", "mine (User)", "[Import profile]"))
    # Choosing one shows it; the default profile stays
    session$setInputs(profile = mine)
    expect_identical(state$path, mine)
    expect_identical(app$launcher_default_profile(ctx), fx$profile)
    expect_identical(fixture_settings(fx)[["Profile"]], "")
    # A path that is not one of them is not taken
    session$setInputs(profile = opened)
    expect_identical(notice(), list(type = "danger", text = "This profile is not listed any more."))
    expect_identical(state$path, mine)
    # Validate & Save makes the profile it saved the default, remembered in
    # user-settings.dcf
    session$setInputs(bids = file.path(fx$tmp, "mine", "bids"), save = 1)
    expect_identical(notice(), list(type = "success", text = "Saved mine (User)."))
    expect_identical(fixture_settings(fx)[["Profile"]], mine)
    expect_identical(app$launcher_default_profile(ctx), mine)
    # Another window saves another profile: this page keeps the one it shows
    app$set_default_profile(ctx, shared)
    poll_round(ctx, session)
    expect_identical(state$path, mine)
    expect_identical(app$launcher_default_profile(ctx), shared)
  })
  # A default in another folder is not used: the installer's is
  app$update_launcher_settings(ctx, Profile = opened)
  expect_identical(app$launcher_default_profile(ctx), fx$profile)
  expect_false(opened %in% app$launcher_profile_choices(ctx)$path)
})

test_that("the top bar has no profile menu: the launcher's poll sends none, and launcher.js has no handler for one", {
  skip_without_launcher_packages()
  app <- launcher_app_env()
  fx <- new_launcher_fixture()
  ctx <- fixture_context(app, fx)
  dir.create(ctx$paths$profiles, recursive = TRUE)
  mine <- file.path(ctx$paths$profiles, "mine.dcf")
  file.copy(fx$profile, mine)
  mock <- recording_session()
  frame <- function(input, output, session) app$launcher_frame_server(input, output, session, ctx = ctx)

  shiny::testServer(frame, session = mock$session, {
    poll_round(ctx, session)
    # A new default, and a new profile: still nothing about profiles is sent
    app$set_default_profile(ctx, mine)
    file.copy(fx$profile, file.path(ctx$paths$profiles, "two.dcf"))
    poll_round(ctx, session)
  })
  types <- vapply(mock$sent(), `[[`, "", "type")
  expect_false(any(grepl("profile", types, fixed = TRUE)))
  expect_false(grepl("launcher_profile", as.character(app$launcher_navbar(ctx)), fixed = TRUE))
  expect_false(exists("launcher_profile_menu", envir = app, inherits = FALSE))
  js <- readLines(file.path(launcher_source(), "www", "launcher", "launcher.js"))
  expect_false(any(grepl("onMessage('profiles'", js, fixed = TRUE)))
})

test_that("the Profile page opens on the default profile and keeps the one it shows; its menu lists a new profile at the next round of the launcher's poll", {
  skip_without_launcher_packages()
  app <- launcher_app_env()
  fx <- new_launcher_fixture()
  ctx <- fixture_context(app, fx)
  server <- launcher_module_server(app, "profile")
  dir.create(ctx$paths$profiles, recursive = TRUE)
  mine <- file.path(ctx$paths$profiles, "mine.dcf")
  file.copy(fx$profile, mine)

  shiny::testServer(server, {
    session$flushReact()
    # The page opens on the default profile
    expect_identical(state$path, fx$profile)
    loads <- state$serial
    # Nothing changed: the round loads nothing
    poll_round(ctx, session)
    expect_identical(state$serial, loads)
    # Another window makes another profile the default: this page stays
    app$set_default_profile(ctx, mine)
    poll_round(ctx, session)
    expect_identical(state$path, fx$profile)
    expect_identical(state$serial, loads)
    # A profile saved elsewhere is listed at the next round; the editor is
    # not loaded again
    file.copy(fx$profile, file.path(ctx$paths$profiles, "two.dcf"))
    poll_round(ctx, session)
    expect_identical(option_labels(output$picker$html),
                     c("default (Application)", "mine (User)", "two (User)", "[Import profile]"))
    expect_identical(state$serial, loads)
  })
  # A page opened now opens on the new default
  shiny::testServer(server, {
    session$flushReact()
    expect_identical(state$path, mine)
  })
})

# ---- Configuration ----

test_that("Configuration: the menu of profiles, then Add new subjects, Code snippets, Templates, and R and Python packages side by side, each with its Add row in its footer", {
  skip_without_launcher_packages()
  app <- launcher_app_env()
  fx <- new_launcher_fixture()
  configure_fixture(app, fx)
  ctx <- fixture_context(app, fx)
  dir.create(ctx$paths$profiles, recursive = TRUE)
  file.copy(fx$profile, file.path(ctx$paths$profiles, "mine.dcf"))
  server <- launcher_module_server(app, "configure")
  ui <- as.character(environment(server)$configure_ui(shiny::NS("configure"), ctx))
  at <- function(text) regexpr(text, ui, fixed = TRUE)[[1]]
  # No heading: the sidebar names the page
  page <- readLines(file.path(launcher_source(), "modules", "configure", "module-ui.html"))
  expect_false(any(grepl("<h4", page, fixed = TRUE)))
  # The menu first: the profiles to choose from, the default one chosen
  menu <- regmatches(ui, regexpr("(?s)<select[^>]* id=\"configure-profile\".*?</select>", ui, perl = TRUE))
  expect_identical(option_labels(menu), c("default (Application)", "mine (User)"))
  expect_match(menu, sprintf("<option value=\"%s\" selected>", fx$profile), fixed = TRUE)
  expect_match(ui, "<h([1-6])[^>]*>Choose a profile</h\\1>", perl = TRUE)
  # The cards, in this order; RAVE modules is hidden for now
  titles <- regmatches(ui, gregexpr("<h5 class=\"card-title\">[^<]*</h5>", ui))[[1]]
  expect_identical(gsub("<[^>]*>", "", titles),
                   c("Add new subjects", "Code snippets", "Templates", "R packages", "Python packages"))
  expect_true(at("id=\"configure-profile\"") < at(">Add new subjects<"))
  expect_false(grepl("RAVE modules", ui, fixed = TRUE))

  # Add new subjects: the method first, then what it needs, shown for that
  # method only; no upload (an archive can be tens of GB), but RAVE.app's
  # file chooser
  methods <- regmatches(ui, regexpr("(?s)<select[^>]* id=\"configure-subject_method\".*?</select>", ui, perl = TRUE))
  expect_identical(option_labels(methods), c("Sample data or URL", "OpenNeuro", "RAVE subject archive (.zip)"))
  shown <- regmatches(ui, gregexpr("data-display-if=\"[^\"]*\"", ui))[[1]]
  expect_identical(shown, sprintf("data-display-if=\"input.subject_method === &#39;%s&#39;\"",
                                  c("sample", "openneuro", "archive")))
  expect_match(ui, "data-launcher-input=\"configure-archive_chosen\"", fixed = TRUE)
  expect_false(grepl("type=\"file\"", ui, fixed = TRUE))
  expect_identical(lengths(regmatches(ui, gregexpr("id=\"configure-subject_install\"", ui, fixed = TRUE))), 1L)

  # R and Python packages: half the width each on a wide window
  expect_identical(lengths(regmatches(ui, gregexpr("class=\"col-12 col-lg-6\"", ui, fixed = TRUE))), 2L)
  footers <- gregexpr("class=\"card-footer", ui, fixed = TRUE)[[1]]
  expect_length(footers, 2)
  # R packages: Update RAVE in its header, then the list, then the Add row
  # in its footer
  expect_true(at(">R packages</h5>") < at("id=\"configure-update_button\""))
  expect_true(at("id=\"configure-update_button\"") < at("id=\"configure-r_packages\""))
  expect_true(at("id=\"configure-r_packages\"") < footers[[1]])
  expect_true(footers[[1]] < at("id=\"configure-r_name\""))
  expect_true(at("id=\"configure-r_name\"") < at("id=\"configure-r_add_button\""))
  expect_true(at("id=\"configure-r_add_button\"") < at(">Python packages</h5>"))
  expect_match(ui, "placeholder=\"Add R packages: ggplot2 user/repo@ref\"", fixed = TRUE)
  # Python packages: the Add row, with conda or pip, in its footer
  expect_true(at(">Python packages</h5>") < footers[[2]])
  for (id in c("py_name", "py_method", "py_add_button")) {
    expect_true(footers[[2]] < at(sprintf("id=\"configure-%s\"", id)), info = id)
  }
  py_method <- regmatches(ui, regexpr("(?s)<select[^>]* id=\"configure-py_method\".*?</select>", ui, perl = TRUE))
  expect_identical(option_labels(py_method), c("conda", "pip"))

  # The page's server fills them for the profile chosen
  shiny::testServer(server, {
    session$flushReact()
    expect_match(output$update_button$html, "action-label\">Update RAVE<", fixed = TRUE)
    expect_match(output$r_add_button$html, "action-label\">Add<", fixed = TRUE)
    expect_match(output$py_add_button$html, "action-label\">Add<", fixed = TRUE)
  })
})

test_that("a standard account sees admin actions disabled with the rave command", {
  skip_without_launcher_packages()
  app <- launcher_app_env()
  fx <- new_launcher_fixture()
  configure_fixture(app, fx)
  make_standard_account(fx)
  ctx <- fixture_context(app, fx)
  expect_false(app$launcher_is_admin(ctx))
  server <- launcher_module_server(app, "configure")
  ui <- as.character(environment(server)$configure_ui(shiny::NS(NULL), ctx))
  # Every account may add subjects and templates and update snippets
  for (id in c("snippets", "subject_install")) {
    expect_false(button_disabled(ui, id), info = id)
  }
  mock <- recording_session()

  shiny::testServer(server, session = mock$session, {
    session$flushReact()
    # The installer's profile has the build's library and Python for RAVE,
    # which every account shares: Add and Update RAVE are disabled, with the
    # commands an administrator runs
    expect_true(button_disabled(output$r_add_button$html, session$ns("r_add")))
    expect_true(button_disabled(output$update_button$html, session$ns("update")))
    expect_true(button_disabled(output$py_add_button$html, session$ns("py_add")))
    expect_match(output$r_packages$html, "(shared by all accounts)", fixed = TRUE)
    expect_match(output$py_packages$html, "(shared by all accounts)", fixed = TRUE)
    expect_match(output$r_lock$html, "rave install r-&lt;name&gt;", fixed = TRUE)
    expect_match(output$r_lock$html, "rave update", fixed = TRUE)
    expect_match(output$py_lock$html, "rave install py-&lt;name&gt;", fixed = TRUE)
    # The command has the name typed
    session$setInputs(r_name = "foo")
    expect_match(output$r_lock$html, "rave install r-foo", fixed = TRUE)
    session$setInputs(py_name = "nibabel", py_method = "pip")
    expect_match(output$py_lock$html, "rave install pip-nibabel", fixed = TRUE)
    # Copy puts that exact command on the clipboard
    session$setInputs(action = list(action = "copy", id = "r", nonce = 1))
    expect_identical(ctx$test_record$copied, "rave install r-foo")
    session$setInputs(action = list(action = "copy", id = "update", nonce = 2))
    session$setInputs(action = list(action = "copy", id = "py", nonce = 3))
    expect_identical(ctx$test_record$copied, c("rave install r-foo", "rave update", "rave install pip-nibabel"))
    expect_identical(notice()$type, "success")
    # The server refuses the actions themselves too
    session$setInputs(r_add = 1)
    expect_identical(notice(), list(type = "danger", text = paste(
      "Adding R packages changes RAVE for every account, so it needs an administrator.",
      "An administrator runs: rave install r-foo"
    )))
    session$setInputs(update = 1)
    expect_identical(notice()$type, "danger")
    expect_match(notice()$text, "An administrator runs: rave update", fixed = TRUE)
    expect_identical(last_modal(mock), "")
  })
  for (i in 1:3) {
    app$supervisor_tick(ctx$supervisor)
  }
  expect_identical(stand_in_calls(fx), character())
})

test_that("Add R packages queues rave install r-<name> into the build's library, after the dialog", {
  skip_without_launcher_packages()
  app <- launcher_app_env()
  fx <- new_launcher_fixture()
  configure_fixture(app, fx)
  ctx <- fixture_context(app, fx)
  expect_true(app$launcher_is_admin(ctx))
  stops <- mock_stop_app()
  add_library_package(fx, "present", "2.3.4")
  server <- launcher_module_server(app, "configure")
  mock <- recording_session()

  shiny::testServer(server, session = mock$session, {
    session$flushReact()
    # The library's packages with their versions, and those of Python for
    # RAVE, from its environment: conda's records, and what pip put there
    expect_match(output$r_packages$html, "present", fixed = TRUE)
    expect_match(output$r_packages$html, "2.3.4", fixed = TRUE)
    py <- output$py_packages$html
    expect_match(py, "3 packages in ", fixed = TRUE)
    for (cell in c("<td>nibabel</td>\\s*<td>5.2.1</td>\\s*<td>conda</td>",
                   "<td>antspyx</td>\\s*<td>0.5.4</td>\\s*<td>pip</td>")) {
      expect_match(py, cell, info = cell)
    }
    expect_identical(as.character(output$r_lock$html), "")
    # Names are separate arguments; nothing runs before Continue
    session$setInputs(r_name = "foo  dipterix/bar@main")
    session$setInputs(r_add = 1)
    expect_match(last_modal(mock), "Close RAVE.app in every account first", fixed = TRUE)
    expect_match(last_modal(mock), "rave install r-foo r-dipterix/bar@main", fixed = TRUE)
    expect_identical(app$queue_status(ctx$supervisor)$queued, 0L)
    session$setInputs(change_continue = 1)
    expect_identical(last_modal(mock), "")
    expect_identical(app$queue_status(ctx$supervisor)$queued, 1L)
    expect_true(run_queue(app, ctx))
    # Python packages, with conda or pip
    session$setInputs(py_name = "nibabel", py_method = "conda", py_add = 1)
    session$setInputs(change_continue = 2)
    expect_true(run_queue(app, ctx))
    session$setInputs(py_method = "pip", py_add = 2)
    session$setInputs(change_continue = 3)
    expect_true(run_queue(app, ctx))
    # Cancel leaves the queue alone
    session$setInputs(update = 1)
    expect_match(last_modal(mock), "rave update", fixed = TRUE)
    expect_identical(app$queue_status(ctx$supervisor)$queued, 0L)
    # No name: nothing to ask
    session$setInputs(r_name = "  ", r_add = 2)
    expect_identical(notice()$type, "danger")
  })
  expect_identical(stand_in_calls(fx), paste0(fx$profile, "|", c(
    "install r-foo r-dipterix/bar@main", "install py-nibabel", "install pip-nibabel"
  )))
  # Each install restarted the launcher once it ended
  expect_true(length(stops()) >= 1L)
  expect_true(all(vapply(stops(), identical, TRUE, 75L)))
})

test_that("install asks to close RAVE.app in other accounts and restarts after (status 75)", {
  skip_without_launcher_packages()
  app <- launcher_app_env()
  fx <- new_launcher_fixture()
  configure_fixture(app, fx)
  ctx <- fixture_context(app, fx)
  me <- this_account()
  looked <- character()
  # RAVE.app is open in alice's and bob's accounts, and in this one
  ctx$processes <- function(marker) {
    looked <<- c(looked, marker)
    if (identical(marker, paste0("rave-pkg-launcher:", fx$build_id))) {
      data.frame(pid = c(101L, 102L, 103L, 104L), user = c("alice", me, "bob", "alice"),
                 stringsAsFactors = FALSE)
    } else {
      data.frame(pid = integer(), user = character(), stringsAsFactors = FALSE)
    }
  }
  stops <- mock_stop_app()
  server <- launcher_module_server(app, "configure")
  mock <- recording_session()

  shiny::testServer(server, session = mock$session, {
    session$setInputs(r_name = "foo", r_add = 1)
    modal <- last_modal(mock)
    expect_match(modal, "Close RAVE.app in every account first", fixed = TRUE)
    expect_match(modal, "alice", fixed = TRUE)
    expect_match(modal, "bob", fixed = TRUE)
    expect_identical(lengths(regmatches(modal, gregexpr("alice", modal, fixed = TRUE))), 1L)
    expect_false(grepl(me, modal, fixed = TRUE))
    expect_false(button_disabled(modal, session$ns("change_continue")))
    expect_true(all(c(paste0("rave-pkg-launcher:", fx$build_id), paste0("rave-pkg-start:", fx$build_id)) %in% looked))
    # What happens when it ends: RAVE.app restarts the launcher; in a web
    # browser it has to be started again
    expect_match(modal, restart_native_line, fixed = TRUE)
    expect_match(modal, restart_browser_line, fixed = TRUE)
    session$setInputs(change_continue = 1)
    expect_identical(notice()$type, "info")
    # The toast says so, with what happens when the command ends
    toast <- last_toast(mock)
    expect_match(toast$class, "text-bg-info", fixed = TRUE)
    expect_match(toast$body, "Queued rave install r-foo.", fixed = TRUE)
    expect_match(toast$body, restart_native_line, fixed = TRUE)
    expect_match(toast$body, restart_browser_line, fixed = TRUE)
    expect_true(run_queue(app, ctx))
    # One more round: the restart waits for a tick with nothing running
    app$supervisor_tick(ctx$supervisor)
  })
  expect_identical(stand_in_calls(fx), paste0(fx$profile, "|install r-foo"))
  expect_identical(stops(), list(75L))
  expect_identical(ctx$exit_status, 75L)
  launcher_log <- readLines(file.path(fx$logs, "Launcher", "launcher.log"))
  expect_true(any(grepl("restarting the launcher", launcher_log, fixed = TRUE)), info = launcher_log)
})

test_that("the install dialog names running RAVE sessions, and Continue waits until they stop", {
  skip_without_launcher_packages()
  app <- launcher_app_env()
  fx <- new_launcher_fixture()
  configure_fixture(app, fx)
  ctx <- fixture_context(app, fx)
  me <- this_account()
  ctx$processes <- function(marker) {
    if (identical(marker, paste0("rave-pkg-start:", fx$build_id))) {
      data.frame(pid = c(4242L, 777L), user = c("carol", me), stringsAsFactors = FALSE)
    } else {
      data.frame(pid = integer(), user = character(), stringsAsFactors = FALSE)
    }
  }
  stops <- mock_stop_app()
  server <- launcher_module_server(app, "configure")
  mock <- recording_session()

  shiny::testServer(server, session = mock$session, {
    session$setInputs(update = 1)
    modal <- last_modal(mock)
    expect_match(modal, "Close RAVE.app in every account first", fixed = TRUE)
    expect_match(modal, "RAVE.app is not open in any other account", fixed = TRUE)
    for (text in c("carol", "4242", me, "777", "refuses")) {
      expect_match(modal, text, fixed = TRUE)
    }
    expect_true(button_disabled(modal, session$ns("change_continue")))
    # A Continue sent anyway starts nothing while they run
    session$setInputs(change_continue = 1)
    expect_identical(notice()$type, "danger")
    expect_identical(app$queue_status(ctx$supervisor)$queued, 0L)
    # Once they stopped, Continue goes ahead
    ctx$processes <- function(marker) data.frame(pid = integer(), user = character(), stringsAsFactors = FALSE)
    session$setInputs(update = 2)
    expect_false(button_disabled(last_modal(mock), session$ns("change_continue")))
    session$setInputs(change_continue = 2)
    expect_true(run_queue(app, ctx))
    app$supervisor_tick(ctx$supervisor)
  })
  expect_identical(stand_in_calls(fx), paste0(fx$profile, "|update"))
  expect_identical(stops(), list(75L))
})

test_that("the launcher restarts after an install only when nothing else runs or waits", {
  skip_without_launcher_packages()
  app <- launcher_app_env()
  fx <- new_launcher_fixture()
  ctx <- fixture_context(app, fx)
  seen <- list()
  testthat::local_mocked_bindings(stopApp = function(returnValue = invisible()) {
    seen[[length(seen) + 1L]] <<- list(value = returnValue, status = app$queue_status(ctx$supervisor))
    invisible()
  }, .package = "shiny")
  install <- app$queue_package_change(ctx, c("install", "r-a"))
  # Then a change and a command that take a second each
  slow <- app$queue_change(c("slow", "b"), profile = fx$profile, sup = ctx$supervisor)
  app$supervisor_tick(ctx$supervisor)
  command <- app$run_rave(c("slow", "c"), profile = fx$profile, sup = ctx$supervisor)
  expect_true(wait_until(function() {
    app$supervisor_tick(ctx$supervisor)
    length(seen) > 0L
  }, 60))
  expect_identical(install$status, "done")
  expect_identical(slow$status, "done")
  expect_identical(command$status, "done")
  expect_length(seen, 1)
  expect_identical(seen[[1]]$value, 75L)
  expect_identical(seen[[1]]$status$running, 0L)
  expect_identical(seen[[1]]$status$queued, 0L)
  # Once only
  for (i in 1:3) {
    app$supervisor_tick(ctx$supervisor)
  }
  expect_length(seen, 1)
  # A change other than an install or update restarts nothing
  fx2 <- new_launcher_fixture()
  ctx2 <- fixture_context(app, fx2)
  app$queue_change(c("template", "add", "N27"), profile = fx2$profile, sup = ctx2$supervisor)
  expect_true(run_queue(app, ctx2))
  app$supervisor_tick(ctx2$supervisor)
  expect_length(seen, 1)
})

test_that("a profile with a library and Python of its own installs into them at once: no dialog, no restart, and not while this account's RAVE sessions run", {
  skip_without_launcher_packages()
  skip_if(identical(Sys.info()[["effective_user"]], "root"), "root can write anywhere")
  app <- launcher_app_env()
  fx <- new_launcher_fixture()
  configure_fixture(app, fx, python = FALSE)
  # A standard account: the build's library is an administrator's
  make_standard_account(fx)
  ctx <- fixture_context(app, fx)
  stops <- mock_stop_app()
  # The account's own profile, with a library and a Python environment of its
  # own
  dir.create(ctx$paths$profiles, recursive = TRUE)
  mine <- file.path(ctx$paths$profiles, "mine.dcf")
  library <- file.path(fx$tmp, "my library")
  for (pkg in c("ravemanager", "rave")) {
    dir.create(file.path(library, pkg), recursive = TRUE)
    writeLines(c(paste("Package:", pkg), "Version: 1.0"), file.path(library, pkg, "DESCRIPTION"))
  }
  fields <- read_profile_fields(fx$profile)
  fields[["paths/library"]] <- library
  write.dcf(matrix(unname(fields), nrow = 1, dimnames = list(NULL, names(fields))), mine,
            width = 10000, keep.white = names(fields))
  environment <- file.path(fx$tmp, "my conda", "envs", "rave")
  dir.create(file.path(environment, "conda-meta"), recursive = TRUE)
  file.create(file.path(environment, "conda-meta", "python-3.11.9-hb806964_0_cpython.json"))
  environment <- normalizePath(environment)
  targets <- app$launcher_profile_targets
  app$launcher_profile_targets <- function(path) {
    found <- targets(path)
    if (app$same_file(path, mine)) {
      found[["python"]] <- environment
    }
    found
  }
  none <- function(marker) data.frame(pid = integer(), user = character(), stringsAsFactors = FALSE)
  ctx$processes <- none
  server <- launcher_module_server(app, "configure")
  mock <- recording_session()

  shiny::testServer(server, session = mock$session, {
    session$flushReact()
    # The installer's profile, the default one: the build's library
    expect_true(button_disabled(output$r_add_button$html, session$ns("r_add")))
    session$setInputs(profile = mine)
    for (id in c("r_add", "update", "py_add")) {
      expect_false(button_disabled(output[[paste0(id, "_button")]]$html, session$ns(id)), info = id)
    }
    expect_identical(as.character(output$r_lock$html), "")
    expect_identical(as.character(output$py_lock$html), "")
    expect_match(output$r_packages$html, sprintf("2 packages in %s<", normalizePath(library)), fixed = TRUE)
    expect_match(output$py_packages$html, sprintf("1 package in %s<", environment), fixed = TRUE)
    expect_false(grepl("shared by all accounts", paste(output$r_packages$html, output$py_packages$html), fixed = TRUE))
    # No reinstall offer: the packages added to the build are the build's
    expect_identical(as.character(output$reinstall$html), "")
    # Add and Update RAVE: queued at once, with the profile; no dialog
    session$setInputs(r_name = "foo", r_add = 1)
    expect_identical(last_modal(mock), "")
    expect_identical(notice(), list(type = "info", text = "Queued rave install r-foo. The terminal panel shows it when it runs."))
    session$setInputs(py_name = "nibabel", py_method = "pip", py_add = 1)
    session$setInputs(update = 1)
    expect_identical(last_modal(mock), "")
    expect_true(run_queue(app, ctx))
    app$supervisor_tick(ctx$supervisor)
    # Not while a RAVE session of this account (of this build) runs; another
    # account's does not matter
    ctx$processes <- function(marker) {
      if (identical(marker, paste0("rave-pkg-start:", fx$build_id))) {
        data.frame(pid = c(4242L, 777L), user = c("carol", this_account()), stringsAsFactors = FALSE)
      } else {
        none(marker)
      }
    }
    session$setInputs(r_add = 2)
    expect_identical(notice(), list(type = "danger", text = paste(
      "RAVE is running (process 777): stop your RAVE sessions in Apps first, since they may use the",
      "packages rave install r-foo replaces."
    )))
    expect_identical(app$queue_status(ctx$supervisor)$queued, 0L)
  })
  expect_identical(stand_in_calls(fx), paste0(mine, "|", c("install r-foo", "install pip-nibabel", "update")))
  # The launcher has not loaded these packages: no restart
  expect_identical(stops(), list())

  # A library this account cannot write: Add is disabled, with why
  Sys.chmod(library, "0555", use_umask = FALSE)
  withr::defer(Sys.chmod(library, "0755", use_umask = FALSE))
  ctx$processes <- none
  mock <- recording_session()
  shiny::testServer(server, session = mock$session, {
    session$setInputs(profile = mine)
    why <- sprintf("This account cannot write %s.", normalizePath(library))
    expect_true(button_disabled(output$r_add_button$html, session$ns("r_add")))
    expect_match(output$r_lock$html, why, fixed = TRUE)
    session$setInputs(r_name = "foo", r_add = 1)
    expect_identical(notice(), list(type = "danger", text = why))
  })
  expect_identical(length(stand_in_calls(fx)), 3L)
})

test_that("Python packages says where the profile expects its Python environment while it is not there", {
  skip_without_launcher_packages()
  app <- launcher_app_env()
  fx <- new_launcher_fixture()
  configure_fixture(app, fx, python = FALSE)
  ctx <- fixture_context(app, fx)
  dir.create(ctx$paths$profiles, recursive = TRUE)
  fields <- read_profile_fields(fx$profile)
  profile_with <- function(name, extra) {
    path <- file.path(ctx$paths$profiles, paste0(name, ".dcf"))
    all <- c(fields, extra)
    write.dcf(matrix(unname(all), nrow = 1, dimnames = list(NULL, names(all))), path,
              width = 10000, keep.white = names(all))
    path
  }
  # The installer's conda, which is not there (Python for RAVE unticked)
  conda <- file.path(dirname(fx$build), "ExternBin", "conda")
  shipped <- profile_with("shipped", c("paths/conda" = conda, "conda/env_prefix" = "rave"))
  # The account's own conda in paths/conda, as the Profile page let it be
  # set before: the environment is still named by conda/env_prefix
  own_conda <- file.path(fx$tmp, "my conda")
  theirs <- profile_with("theirs", c(
    "paths/conda" = file.path(own_conda, "condabin", "conda"), "conda/env_prefix" = "rave"
  ))
  # The account's own environment by paths/conda_env, which is not there
  # either
  own <- file.path(own_conda, "envs", "rpymat-conda-env")
  mine <- profile_with("mine", c("paths/conda_env" = own))
  server <- launcher_module_server(app, "configure")
  mock <- recording_session()

  shiny::testServer(server, session = mock$session, {
    session$flushReact()
    # The fixture's profile names no conda: only why
    html <- output$py_packages$html
    expect_match(html, "Python for RAVE isn't installed", fixed = TRUE)
    expect_false(grepl("Expected at", html, fixed = TRUE))
    # Where the installer puts Python for RAVE
    session$setInputs(profile = shipped)
    html <- output$py_packages$html
    expect_match(html, "Python for RAVE isn't installed", fixed = TRUE)
    expect_match(html, sprintf("Expected at <code>%s</code>", file.path(conda, "envs", "rave-rpymat-conda-env")),
                 fixed = TRUE)
    # Environments in another conda: the installer would not make them
    session$setInputs(profile = theirs)
    html <- output$py_packages$html
    expect_match(html, "This profile has no Python environment.", fixed = TRUE)
    expect_false(grepl("Python for RAVE isn't installed", html, fixed = TRUE))
    expect_match(html, sprintf("Expected at <code>%s</code>", file.path(own_conda, "envs", "rave-rpymat-conda-env")),
                 fixed = TRUE)
    session$setInputs(profile = mine)
    html <- output$py_packages$html
    expect_match(html, "This profile has no Python environment.", fixed = TRUE)
    expect_false(grepl("Python for RAVE isn't installed", html, fixed = TRUE))
    expect_match(html, sprintf("Expected at <code>%s</code>", own), fixed = TRUE)
  })
})

test_that("Reinstall lists additions missing from the library", {
  skip_without_launcher_packages()
  app <- launcher_app_env()
  fx <- new_launcher_fixture()
  # No Python for RAVE first
  configure_fixture(app, fx, python = FALSE)
  ctx <- fixture_context(app, fx)
  add_library_package(fx, "present")
  additions <- file.path(dirname(fx$build), "profiles", "additions.dcf")
  dir.create(dirname(additions), recursive = TRUE)
  ravemanager:::record_additions(additions, c("r-present", "r-gone", "py-numpy"), "2026.11.0", user = "alice")
  stops <- mock_stop_app()
  server <- launcher_module_server(app, "configure")
  mock <- recording_session()

  shiny::testServer(server, session = mock$session, {
    session$flushReact()
    html <- output$reinstall$html
    expect_match(html, "Reinstall 1 package added before", fixed = TRUE)
    expect_match(html, "r-gone", fixed = TRUE)
    expect_false(grepl("r-present", html, fixed = TRUE))
    # Without Python for RAVE its packages are shown, not reinstalled
    expect_match(html, "py-numpy", fixed = TRUE)
    expect_match(html, "Python for RAVE isn't installed", fixed = TRUE)
    session$setInputs(reinstall = 1)
    expect_match(last_modal(mock), "Close RAVE.app in every account first", fixed = TRUE)
    expect_match(last_modal(mock), "rave install r-gone", fixed = TRUE)
    session$setInputs(change_continue = 1)
    expect_true(run_queue(app, ctx))
  })
  expect_identical(stand_in_calls(fx), paste0(fx$profile, "|install r-gone"))

  # With Python for RAVE, its missing packages are offered too; nothing
  # missing, no offer
  environment <- fixture_python(fx)
  targets <- app$launcher_profile_targets
  app$launcher_profile_targets <- function(path) {
    found <- targets(path)
    found[["python"]] <- environment
    found
  }
  mock <- recording_session()
  shiny::testServer(server, session = mock$session, {
    session$flushReact()
    html <- output$reinstall$html
    expect_match(html, "Reinstall 2 packages added before", fixed = TRUE)
    expect_false(grepl("Python for RAVE isn't installed", html, fixed = TRUE))
    session$setInputs(reinstall = 1)
    expect_match(last_modal(mock), "rave install r-gone py-numpy", fixed = TRUE)
  })
  add_library_package(fx, "gone")
  file.create(file.path(environment, "conda-meta", "numpy-1.26.4-py311h1.json"))
  shiny::testServer(server, {
    session$flushReact()
    expect_identical(as.character(output$reinstall$html), "")
  })

  # A standard account sees the offer with the command, disabled
  file.remove(file.path(environment, "conda-meta", "numpy-1.26.4-py311h1.json"))
  make_standard_account(fx)
  shiny::testServer(server, {
    session$flushReact()
    html <- output$reinstall$html
    expect_true(button_disabled(html, session$ns("reinstall")))
    expect_match(html, "rave install py-numpy", fixed = TRUE)
    session$setInputs(action = list(action = "copy", id = "reinstall", nonce = 1))
    expect_identical(ctx$test_record$copied, "rave install py-numpy")
  })
})

test_that("templates, snippets and subjects go through the queue with the profile chosen", {
  skip_without_launcher_packages()
  app <- launcher_app_env()
  fx <- new_launcher_fixture()
  configure_fixture(app, fx)
  ctx <- fixture_context(app, fx)
  stops <- mock_stop_app()
  dir.create(ctx$paths$profiles, recursive = TRUE)
  mine <- file.path(ctx$paths$profiles, "mine.dcf")
  file.copy(fx$profile, mine)
  # A subject's archive, and a file that is not one
  archive <- file.path(fx$tmp, "my subject.zip")
  file.create(archive)
  not_zip <- file.path(fx$tmp, "subject.tar")
  file.create(not_zip)
  server <- launcher_module_server(app, "configure")
  mock <- recording_session()

  shiny::testServer(server, session = mock$session, {
    session$flushReact()
    html <- output$templates$html
    # N27 is installed (Make default); fsaverage and bert can be added
    expect_match(html, "data-launcher-action=\"tb-default\" data-launcher-id=\"N27\"", fixed = TRUE)
    expect_match(html, "data-launcher-action=\"tb-add\" data-launcher-id=\"fsaverage\"", fixed = TRUE)
    expect_match(html, "data-launcher-action=\"tb-add\" data-launcher-id=\"bert\"", fixed = TRUE)
    expect_false(grepl("data-launcher-action=\"tb-add\" data-launcher-id=\"N27\"", html, fixed = TRUE))
    expect_match(html, "data-launcher-action=\"ants-add\" data-launcher-id=\"mni_icbm152_nlin_asym_09a\"", fixed = TRUE)
    expect_false(grepl("data-launcher-action=\"ants-add\" data-launcher-id=\"fsaverage\"", html, fixed = TRUE))

    session$setInputs(action = list(action = "tb-add", id = "fsaverage", nonce = 1))
    session$setInputs(action = list(action = "ants-add", id = "mni_icbm152_nlin_asym_09a", nonce = 2))
    # Only the names offered
    session$setInputs(action = list(action = "tb-add", id = "--help", nonce = 3))
    expect_identical(notice()$type, "danger")
    session$setInputs(snippets = 1)
    # Add new subjects, by the method chosen: a sample subject or a URL
    # (sample data first), an archive on this Mac, a data set of OpenNeuro
    session$setInputs(subject_sample = "DemoSubject", subject_install = 1)
    session$setInputs(subject_method = "sample", subject_sample = "https://example.org/subject.zip", subject_install = 2)
    session$setInputs(subject_method = "archive", subject_archive = archive, subject_install = 3)
    # RAVE.app's file chooser fills the archive's field
    session$setInputs(archive_chosen = "/data/other subject.zip")
    updates <- Filter(function(x) identical(x$id, "subject_archive"), mock$input_messages())
    expect_identical(updates[[length(updates)]]$message$value, "/data/other subject.zip")
    session$setInputs(subject_method = "openneuro", openneuro = "ds000001", openneuro_subjects = "a, b",
                      openneuro_tag = "1.0.0", subject_install = 4)
    # What each method refuses, with why
    refused <- function(step, text) {
      do.call(session$setInputs, step)
      expect_identical(notice(), list(type = "danger", text = text), info = text)
    }
    refused(list(openneuro = "-x", subject_install = 5),
            "Type the OpenNeuro data set's accession number first, for example ds000001.")
    refused(list(subject_method = "sample", subject_sample = "", subject_install = 6),
            "Choose a sample subject, or paste a URL, first.")
    refused(list(subject_sample = "--help", subject_install = 7),
            "--help is neither a sample subject nor a URL that starts with http:// or https://.")
    refused(list(subject_method = "archive", subject_archive = "", subject_install = 8),
            "Choose the subject's archive (.zip) first, or type its full path.")
    refused(list(subject_archive = "data/subject.zip", subject_install = 9),
            "Type the full path of the archive, starting with /: data/subject.zip")
    refused(list(subject_archive = not_zip, subject_install = 10), sprintf("%s is not a .zip file.", not_zip))
    refused(list(subject_archive = file.path(fx$tmp, "gone.zip"), subject_install = 11),
            sprintf("%s is not there.", file.path(fx$tmp, "gone.zip")))
    # Another profile chosen: what runs next runs with it
    session$setInputs(profile = mine)
    session$setInputs(action = list(action = "tb-add", id = "bert", nonce = 4))
    # None of these asks first
    expect_identical(last_modal(mock), "")
    expect_true(run_queue(app, ctx))
  })
  expect_identical(stand_in_calls(fx), c(paste0(fx$profile, "|", c(
    "template add fsaverage", "template add ants-mni_icbm152_nlin_asym_09a", "snippets update",
    "subject install DemoSubject", "subject install https://example.org/subject.zip",
    paste("subject install", archive),
    "subject openneuro ds000001 --subjects a,b --tag 1.0.0"
  )), paste0(mine, "|template add bert")))
  # They change no package: no restart
  app$supervisor_tick(ctx$supervisor)
  expect_identical(stops(), list())
})

test_that("Use the shared snippets shows for a snippet folder of the account's own, and queues rave snippets use-shared", {
  skip_without_launcher_packages()
  app <- launcher_app_env()
  fx <- new_launcher_fixture()
  configure_fixture(app, fx)
  # Any account may: a standard one here
  make_standard_account(fx)
  ctx <- fixture_context(app, fx)
  own <- file.path(fx$tmp, "r user cache", "R", "raveio", "rave-gists-main")
  shared <- file.path(dirname(fx$build), "UserPreferences", "shared", "data", "R", "raveio", "rave-gists-main")
  dir.create(own, recursive = TRUE)
  server <- launcher_module_server(app, "configure")
  mock <- recording_session()

  shiny::testServer(server, session = mock$session, {
    id <- session$ns("snippets_shared")
    # No shared folder: nothing to offer
    session$flushReact()
    expect_false(grepl(id, output$snippets_shared$html, fixed = TRUE))

    # A folder of the account's own, and the shared folder: the offer, which
    # says what it does
    dir.create(shared, recursive = TRUE)
    poll_round(ctx, session)
    html <- output$snippets_shared$html
    expect_false(button_disabled(html, id))
    expect_match(html, "Use the shared snippets", fixed = TRUE)
    expect_match(html, "Your own snippet folder is kept as rave-gists-main.own-&lt;time&gt;", fixed = TRUE)
    session$setInputs(snippets_shared = 1)
    expect_identical(notice()$type, "info")
    expect_match(notice()$text, "rave snippets use-shared", fixed = TRUE)
    # It asks nothing first
    expect_identical(last_modal(mock), "")
    expect_true(run_queue(app, ctx))

    # A link (what the command makes): nothing to offer, at the next poll
    unlink(own, recursive = TRUE)
    file.symlink(shared, own)
    poll_round(ctx, session)
    expect_false(grepl(id, output$snippets_shared$html, fixed = TRUE))
  })
  expect_identical(stand_in_calls(fx), paste0(fx$profile, "|snippets use-shared"))
})

test_that("Configuration lists the templates again at the next round of the launcher's poll once a command ends, and not while nothing changed", {
  skip_without_launcher_packages()
  app <- launcher_app_env()
  fx <- new_launcher_fixture()
  configure_fixture(app, fx)
  ctx <- fixture_context(app, fx)
  server <- launcher_module_server(app, "configure")
  # Counts the lists of templates drawn
  module <- environment(server)
  draw <- module$configure_templates_ui
  draws <- 0L
  module$configure_templates_ui <- function(...) {
    draws <<- draws + 1L
    draw(...)
  }
  brains <- file.path(fx$tmp, "share", "UserPreferences", "shared", "data", "R", "threeBrain")
  fsaverage_added <- "data-launcher-action=\"tb-add\" data-launcher-id=\"fsaverage\""
  fsaverage_installed <- "data-launcher-action=\"tb-default\" data-launcher-id=\"fsaverage\""

  shiny::testServer(server, {
    session$flushReact()
    expect_identical(draws, 1L)
    expect_match(output$templates$html, fsaverage_added, fixed = TRUE)
    # Nothing changed: the round draws nothing
    poll_round(ctx, session)
    expect_identical(draws, 1L)
    # A command starts (the list is drawn again), and while it runs it
    # installs fsaverage, which shows once it has ended
    job <- app$run_rave(c("slow", "fsaverage"), profile = fx$profile, sup = ctx$supervisor, show = FALSE)
    poll_round(ctx, session)
    expect_identical(draws, 2L)
    dir.create(file.path(brains, "fsaverage"))
    poll_round(ctx, session)
    expect_identical(draws, 2L)
    expect_true(wait_until(function() {
      app$supervisor_tick(ctx$supervisor)
      identical(job$status, "done")
    }, 30))
    poll_round(ctx, session)
    expect_identical(draws, 3L)
    html <- output$templates$html
    expect_match(html, fsaverage_installed, fixed = TRUE)
    expect_false(grepl(fsaverage_added, html, fixed = TRUE))
  })
})

test_that("Make default sets the template in the account's own profile, or in its own copy of an application profile, which the menu chooses then", {
  skip_without_launcher_packages()
  app <- launcher_app_env()
  fx <- new_launcher_fixture()
  configure_fixture(app, fx)
  ctx <- fixture_context(app, fx)
  server <- launcher_module_server(app, "configure")
  before <- read_profile_fields(fx$profile)
  copy <- file.path(ctx$paths$profiles, "default.dcf")
  mock <- recording_session()

  shiny::testServer(server, session = mock$session, {
    session$flushReact()
    # The installer's profile: the template goes into the account's own copy,
    # which the menu chooses now; no dialog. The default profile stays.
    session$setInputs(action = list(action = "tb-default", id = "N27", nonce = 1))
    expect_identical(length(mock$modals()), 0L)
    expect_identical(notice(), list(type = "success", text = "N27 is the default template brain of default (User) now."))
    expect_identical(last_toast(mock)$body, "N27 is the default template brain of default (User) now.")
    menu <- Filter(function(x) identical(x$id, "profile"), mock$input_messages())
    expect_identical(menu[[length(menu)]]$message$value, copy)
    expect_identical(chosen(), copy)
    expect_identical(app$launcher_default_profile(ctx), fx$profile)
    session$flushReact()
    expect_match(output$templates$html, "<span class=\"badge text-bg-success\">default</span>", fixed = TRUE)
    # A template that is not installed cannot be the default
    session$setInputs(action = list(action = "tb-default", id = "bert", nonce = 2))
    expect_identical(notice()$type, "danger")
  })
  expect_identical(read_profile_fields(copy)[["threeBrain/template_subject"]], "N27")
  expect_identical(read_profile_fields(fx$profile), before)

  # The account's own profile is saved in place, without asking, in a
  # standard account too
  make_standard_account(fx)
  ravemanager:::save_profile_fields(copy, c("threeBrain/template_subject" = ""))
  mock <- recording_session()
  shiny::testServer(server, session = mock$session, {
    session$setInputs(profile = copy)
    session$setInputs(action = list(action = "tb-default", id = "N27", nonce = 1))
    expect_identical(length(mock$modals()), 0L)
    expect_identical(notice(), list(type = "success", text = "N27 is the default template brain of default (User) now."))
    # The list shows it at once
    session$flushReact()
    expect_match(output$templates$html, "<span class=\"badge text-bg-success\">default</span>", fixed = TRUE)
  })
  expect_identical(read_profile_fields(copy)[["threeBrain/template_subject"]], "N27")
  expect_identical(app$launcher_default_profile(ctx), fx$profile)

  # On the installer's profile, which the page opens on (the default one), no
  # second copy is made
  mock <- recording_session()
  shiny::testServer(server, session = mock$session, {
    session$setInputs(action = list(action = "tb-default", id = "N27", nonce = 1))
    expect_identical(notice(), list(type = "danger", text = "default (User) exists: choose it to make changes."))
  })
  expect_identical(read_profile_fields(fx$profile), before)
  expect_identical(list.files(ctx$paths$profiles), "default.dcf")
})

# ---- About ----

# Writes <fx$tmp>/shidashi_modules: modules.yaml and the module folders of
# the About tests; returns that folder
about_modules_fixture <- function(fx) {
  dir <- file.path(fx$tmp, "shidashi_modules")
  for (id in c("broken_module", "custom_3d_viewer", "import_lfp_native", "notch_filter", "standalone_viewer")) {
    dir.create(file.path(dir, "modules", id), recursive = TRUE, showWarnings = FALSE)
  }
  writeLines(c(
    "groups:",
    "  Images & Electrodes:",
    "    order: 7",
    "  Import Signals:",
    "    order: 1",
    "modules:",
    "  standalone_viewer:",
    "    label: Standalone Viewer",
    "    hidden: yes",
    "  custom_3d_viewer:",
    "    label: 3D Viewer",
    "    group: Images & Electrodes",
    "    order: 7.1",
    "  import_lfp_native:",
    "    label: Native Standard",
    "    group: Import Signals",
    "    order: 1.2",
    "  notch_filter:",
    "    label: Notch Filter",
    "    order: 2",
    "  not_installed:",
    "    label: Not Installed",
    "    order: 3",
    "  broken_module:",
    "    label: Broken Module",
    "    order: 4"
  ), file.path(dir, "modules.yaml"))
  description <- function(id, title, url = NULL) {
    c(
      paste("Package:", id), "Type: rave-pipeline", paste("Title:", title), "Version: 0.0.1",
      "License: MIT",
      "Authors@R: c(",
      "    person(\"Zhengjia\", \"Wang\", role = c(\"aut\", \"cre\"))",
      "    )",
      "Description:", "    A module for the tests.",
      if (length(url)) c(paste("URL:", url), "BugReports: https://github.com/orgs/rave-ieeg/discussions")
    )
  }
  mod <- function(id) file.path(dir, "modules", id)
  writeLines(description("custom_3d_viewer", "3D Brain Viewer", "https://rave.wiki/x"),
             file.path(mod("custom_3d_viewer"), "DESCRIPTION"))
  writeLines(c(
    "bibentry(bibtype = \"Article\",",
    "         title = \"{YAEL}: Your advanced electrode localizer\",",
    "         author = c(as.person(\"Zhengjia Wang\"), as.person(\"John F. Magnotti\"),",
    "                    as.person(\"Xiang Zhang\"), as.person(\"Michael S. Beauchamp\")),",
    "         header = \"[YAEL] To cite this module in publications use:\",",
    "         year = \"2023\", volume = \"10\", number = \"10\",",
    "         doi = \"10.1523/ENEURO.0328-23.2023\", journal = \"eNeuro\")"
  ), file.path(mod("custom_3d_viewer"), "CITATION"))
  writeLines(description("notch_filter", "Notch Filter"), file.path(mod("notch_filter"), "DESCRIPTION"))
  writeLines(c("Package: broken_module", "this line is not a field"),
             file.path(mod("broken_module"), "DESCRIPTION"))
  dir
}

test_that("About shows RAVE, its papers and the build in two cards", {
  skip_without_launcher_packages()
  app <- launcher_app_env()
  fx <- new_launcher_fixture()
  ctx <- fixture_context(app, fx)
  server <- launcher_module_server(app, "about")

  shiny::testServer(server, {
    session$flushReact()
    html <- output$about$html
    for (text in c(fx$build_id, fx$r_version, "Last updated 14 Dec 2026 by alice", "rave install r-foo",
                   fx$logs, file.path(fx$build, "uninstall.sh"), "Uninstall",
                   "About RAVE", "Build", "10.1016/j.neuroimage.2020.117341", "10.1523/ENEURO.0328-23.2023",
                   "Magnotti", "Logs")) {
      expect_match(html, text, fixed = TRUE)
    }
    expect_match(html, "<a[^>]*href=\"https://rave.wiki\"[^>]*target=\"_blank\"|<a[^>]*target=\"_blank\"[^>]*href=\"https://rave.wiki\"")
    # The page works offline: the cover of the RAVE paper is the launcher's
    # own copy, and nothing else on it loads from the network either
    expect_identical(network_loads(html), character())
    expect_match(html, "<img[^>]*src=\"launcher/rave-neuroimage.webp\"")
    expect_true(file.exists(file.path(launcher_source(), "www", "launcher", "rave-neuroimage.webp")))
    expect_false(grepl("onerror", html, fixed = TRUE))
    # The default folder is not there in a scratch HOME
    expect_match(html, "No RAVE modules are installed.", fixed = TRUE)
    session$setInputs(open_logs = 1)
    expect_identical(ctx$test_record$open_paths, fx$logs)
    expect_true(dir.exists(fx$logs))
  })
  # The page is a fixed-width container
  template <- paste(readLines(file.path(launcher_source(), "modules", "about", "module-ui.html")), collapse = "\n")
  expect_match(template, "class=\"container", fixed = TRUE)
  expect_false(grepl("container-fluid", template, fixed = TRUE))
  # The status bar's build has only its age mark: the change is About's
  bar <- as.character(app$launcher_statusbar(ctx))
  expect_match(bar, sprintf(">RAVE %s ", fx$build_id), fixed = TRUE)
  expect_false(grepl("Last updated|rave install r-foo|title=", bar))
})

test_that("About lists the visible modules in the sidebar's order", {
  skip_without_launcher_packages()
  app <- launcher_app_env()
  fx <- new_launcher_fixture()
  ctx <- fixture_context(app, fx)
  dir <- about_modules_fixture(fx)
  ctx$modules_dir <- dir
  server <- launcher_module_server(app, "about")
  about_modules <- environment(server)$about_modules

  shiny::testServer(server, {
    session$flushReact()
    html <- output$about$html
    labels <- c("Native Standard", "Notch Filter", "Broken Module", "3D Viewer")
    at <- vapply(labels, function(x) as.integer(regexpr(x, html, fixed = TRUE)), 1L)
    expect_true(all(at > 0L))
    expect_false(is.unsorted(at))
    for (text in c("Standalone Viewer", "Not Installed", "No RAVE modules are installed.")) {
      expect_false(grepl(text, html, fixed = TRUE))
    }
  })
  modules <- about_modules(dir)
  expect_identical(modules$id, c("import_lfp_native", "notch_filter", "broken_module", "custom_3d_viewer"))
  expect_identical(modules$label, c("Native Standard", "Notch Filter", "Broken Module", "3D Viewer"))
  expect_identical(modules$path, file.path(dir, "modules", modules$id))

  # Without a readable modules.yaml: the folders, by id
  ids <- c("broken_module", "custom_3d_viewer", "import_lfp_native", "notch_filter", "standalone_viewer")
  for (yaml_lines in list(NULL, "modules: [")) {
    if (is.null(yaml_lines)) {
      unlink(file.path(dir, "modules.yaml"))
    } else {
      writeLines(yaml_lines, file.path(dir, "modules.yaml"))
    }
    modules <- about_modules(dir)
    expect_identical(modules$id, ids)
    expect_identical(modules$label, ids)
  }

  # A folder that does not exist
  ctx$modules_dir <- file.path(fx$tmp, "nowhere")
  expect_identical(nrow(about_modules(ctx$modules_dir)), 0L)
  shiny::testServer(server, {
    session$flushReact()
    expect_match(output$about$html, "No RAVE modules are installed.", fixed = TRUE)
  })
})

test_that("A module's dialog shows its details and citations", {
  skip_without_launcher_packages()
  app <- launcher_app_env()
  fx <- new_launcher_fixture()
  ctx <- fixture_context(app, fx)
  ctx$modules_dir <- about_modules_fixture(fx)
  server <- launcher_module_server(app, "about")
  open_module <- function(session, id, nonce) {
    session$setInputs(action = list(action = "module", id = id, nonce = nonce))
  }

  if (requireNamespace("ravepipeline", quietly = TRUE)) {
    mock <- recording_session()
    shiny::testServer(server, session = mock$session, {
      session$flushReact()
      open_module(session, "custom_3d_viewer", 1)
      dialog <- last_modal(mock)
      for (text in c("Module Information", "3D Brain Viewer", "MIT", "Zhengjia Wang",
                     "[YAEL] To cite this module in publications use:", "10.1523/ENEURO.0328-23.2023")) {
        expect_match(dialog, text, fixed = TRUE)
      }
      links <- regmatches(dialog, gregexpr("<a [^>]*>", dialog))[[1]]
      expect_gt(length(links), 0L)
      expect_true(all(grepl("target=[\"']_blank[\"']", links)))

      # No citation file: no citation list
      open_module(session, "notch_filter", 2)
      dialog <- last_modal(mock)
      expect_match(dialog, "Module Information", fixed = TRUE)
      expect_match(dialog, "Notch Filter", fixed = TRUE)
      expect_false(grepl("Citation", dialog, fixed = TRUE))

      # A description that cannot be read is said, and the page goes on
      open_module(session, "broken_module", 3)
      expect_match(last_modal(mock), "could not be read", fixed = TRUE)
      open_module(session, "custom_3d_viewer", 4)
      expect_match(last_modal(mock), "3D Brain Viewer", fixed = TRUE)

      # An id that is not in the list: nothing opens
      before <- length(mock$modals())
      open_module(session, "nope", 5)
      expect_length(mock$modals(), before)
    })
  }

  # ravepipeline cannot be loaded
  ctx$name_packages[["modules"]] <- "ravelaunchertest.nopackage"
  mock <- recording_session()
  shiny::testServer(server, session = mock$session, {
    session$flushReact()
    open_module(session, "custom_3d_viewer", 1)
    expect_match(last_modal(mock), "ravepipeline", fixed = TRUE)
    expect_match(last_modal(mock), "needs", fixed = TRUE)
    # The list is still there
    expect_match(output$about$html, "3D Viewer", fixed = TRUE)
  })
})

# ---- without a build ----

test_that("without a build, the modules work and their actions say rave was not found", {
  skip_without_launcher_packages()
  app <- launcher_app_env()
  fx <- new_launcher_fixture()
  configure_fixture(app, fx)
  ctx <- fixture_context(app, fx, build = NULL)
  expect_true(is.na(ctx$build))
  # Nothing is looked up for a build that is not there
  ctx$processes <- function(marker) stop("no process lookup without a build")
  blockers <- app$change_blockers(ctx)
  expect_identical(blockers$launchers, character())
  expect_identical(nrow(blockers$sessions), 0L)

  # Profile editing works
  server <- launcher_module_server(app, "profile")
  bids <- file.path(fx$tmp, "lab", "bids")
  shiny::testServer(server, {
    session$flushReact()
    expect_identical(state$path, fx$profile)
    session$setInputs(bids = bids, save = 1)
    expect_identical(notice()$type, "success")
  })
  expect_identical(read_profile_fields(file.path(ctx$paths$profiles, "default.dcf"))[["paths/bids"]], bids)

  # Configuration renders; every action that runs rave says it was not found
  server <- launcher_module_server(app, "configure")
  ui <- as.character(environment(server)$configure_ui(shiny::NS(NULL), ctx))
  expect_match(ui, "RAVE&#39;s rave command was not found.|RAVE's rave command was not found.")
  mock <- recording_session()
  shiny::testServer(server, session = mock$session, {
    session$flushReact()
    expect_identical(as.character(output$reinstall$html), "")
    expect_identical(as.character(output$r_lock$html), "")
    expect_identical(as.character(output$py_lock$html), "")
    expect_identical(as.character(output$snippets_shared$html), "")
    for (step in list(
      list(r_name = "foo", r_add = 1), list(update = 1), list(py_name = "x", py_add = 1),
      list(snippets = 1), list(snippets_shared = 1),
      list(subject_method = "sample", subject_sample = "DemoSubject", subject_install = 1),
      list(subject_method = "archive", subject_archive = "/x.zip", subject_install = 2),
      list(subject_method = "openneuro", openneuro = "ds000001", subject_install = 3),
      list(action = list(action = "tb-add", id = "fsaverage", nonce = 1))
    )) {
      do.call(session$setInputs, step)
      expect_identical(notice(), list(type = "danger", text = "RAVE's rave command was not found."),
                       info = names(step)[[1]])
    }
    expect_identical(last_modal(mock), "")
  })
  expect_identical(app$queue_status(ctx$supervisor)$queued, 0L)

  # About leaves the build out
  server <- launcher_module_server(app, "about")
  shiny::testServer(server, {
    session$flushReact()
    html <- output$about$html
    expect_match(html, fx$logs, fixed = TRUE)
    expect_match(html, "About RAVE", fixed = TRUE)
    expect_match(html, "10.1016/j.neuroimage.2020.117341", fixed = TRUE)
    expect_match(html, "10.1523/ENEURO.0328-23.2023", fixed = TRUE)
    expect_false(grepl("Last updated", html, fixed = TRUE))
    expect_false(grepl(fx$build_id, html, fixed = TRUE))
    session$setInputs(open_logs = 1)
    expect_identical(ctx$test_record$open_paths, fx$logs)
  })
  expect_identical(stand_in_calls(fx), character())
})

# ---- what cannot be read is logged and said ----

test_that("a list of names that cannot be read is logged once and noted in its card", {
  skip_without_launcher_packages()
  app <- launcher_app_env()
  fx <- new_launcher_fixture()
  ctx <- fixture_context(app, fx)
  # The packages the lists come from cannot be loaded: asNamespace() fails
  missing <- "ravelaunchertest.nopackage"
  ctx$name_packages[c("threebrain", "ants", "demo")] <- missing
  # A package whose DESCRIPTION cannot be read
  add_library_package(fx, "present", "2.3.4")
  dir.create(file.path(fx$build, "library", "broken"))
  writeLines(c("Package: broken", "this line is not a field"),
             file.path(fx$build, "library", "broken", "DESCRIPTION"))
  server <- launcher_module_server(app, "configure")

  # The sample subjects' menu, drawn twice (each page draws it)
  for (i in 1:2) {
    ui <- as.character(environment(server)$configure_ui(shiny::NS(NULL), ctx))
    expect_match(ui, sprintf("Could not read the list of sample subjects from %s", missing), fixed = TRUE)
  }
  shiny::testServer(server, {
    session$flushReact()
    html <- output$templates$html
    expect_match(html, sprintf("Could not read the list of template brains from %s", missing), fixed = TRUE)
    expect_match(html, sprintf("Could not read the list of ANTs templates from %s", missing), fixed = TRUE)
    html <- output$r_packages$html
    expect_match(html, "2.3.4", fixed = TRUE)
    expect_match(html, "Could not read the version of broken", fixed = TRUE)
  })
  # One WARN line each in launcher.log, however often they are read
  warnings <- warn_lines(fx)
  for (text in c(
    sprintf("could not read the list of sample subjects from %s: there is no package called", missing),
    sprintf("could not read the list of template brains from %s: there is no package called", missing),
    sprintf("could not read the list of ANTs templates from %s: there is no package called", missing),
    "could not read the version of the R package broken: Line starting"
  )) {
    expect_identical(sum(grepl(text, warnings, fixed = TRUE)), 1L, info = paste(c(text, warnings), collapse = "\n"))
  }
})

test_that("a profile with problems chosen in Configuration is noted, and nothing runs with it", {
  skip_without_launcher_packages()
  app <- launcher_app_env()
  fx <- new_launcher_fixture()
  configure_fixture(app, fx)
  ctx <- fixture_context(app, fx)
  # A profile of the account's own whose library is not there, which `rave
  # --profile` refuses
  dir.create(ctx$paths$profiles, recursive = TRUE)
  broken <- file.path(ctx$paths$profiles, "broken.dcf")
  fields <- read_profile_fields(fx$profile)
  fields[["paths/library"]] <- file.path(fx$tmp, "no library")
  write.dcf(matrix(unname(fields), nrow = 1, dimnames = list(NULL, names(fields))), broken,
            width = 10000, keep.white = names(fields))
  server <- launcher_module_server(app, "configure")
  mock <- recording_session()

  shiny::testServer(server, session = mock$session, {
    session$flushReact()
    expect_identical(as.character(output$profile_note$html), "")
    session$setInputs(profile = broken)
    note <- output$profile_note$html
    expect_match(note, "broken (User) has problems, so nothing runs with it. Fix them on the Profile page:", fixed = TRUE)
    expect_match(note, "<li>paths/library", fixed = TRUE)
    for (card in c("templates", "r_packages", "py_packages")) {
      expect_match(output[[card]]$html, "Not available while the profile has problems.", fixed = TRUE, info = card)
    }
    for (id in c("r_add", "update", "py_add")) {
      expect_true(button_disabled(output[[paste0(id, "_button")]]$html, session$ns(id)), info = id)
    }
    # What is sent anyway runs nothing, and says why
    session$setInputs(snippets = 1)
    expect_identical(notice()$type, "danger")
    expect_match(notice()$text, "broken (User) has problems, so nothing runs with it.", fixed = TRUE)
    expect_match(last_toast(mock)$body, "<li>paths/library", fixed = TRUE)
    session$setInputs(r_name = "foo", r_add = 1)
    expect_match(notice()$text, "broken (User) has problems", fixed = TRUE)
    session$setInputs(subject_sample = "DemoSubject", subject_install = 1)
    expect_match(notice()$text, "broken (User) has problems", fixed = TRUE)
    expect_identical(last_modal(mock), "")
    # Back on the installer's profile, the cards are back
    session$setInputs(profile = fx$profile)
    expect_identical(as.character(output$profile_note$html), "")
    expect_false(grepl("Not available", output$templates$html, fixed = TRUE))
  })
  expect_identical(app$queue_status(ctx$supervisor)$queued, 0L)
})

test_that("a default profile that cannot be read is not listed to choose from; where its template brains are listed, that is noted and logged once", {
  skip_without_launcher_packages()
  app <- launcher_app_env()
  fx <- new_launcher_fixture()
  configure_fixture(app, fx)
  ctx <- fixture_context(app, fx)
  # A file read_profile() refuses (a field that is not <section>/<key>),
  # saved as the default before it broke
  bad <- file.path(fx$tmp, "bad.dcf")
  writeLines(c(readLines(fx$profile), "nosection: x"), bad)
  app$set_default_profile(ctx, bad)
  expect_false(bad %in% app$launcher_profile_choices(ctx)$path)
  profile <- launcher_module_server(app, "profile")
  configure <- launcher_module_server(app, "configure")

  # The Profile page opens on it, and its template menu says what is wrong
  shiny::testServer(profile, {
    session$flushReact()
    expect_identical(state$path, bad)
    expect_match(output$editor$html, "Could not read which template brains are installed", fixed = TRUE)
  })
  # Configuration chooses a profile it lists: the installer's
  shiny::testServer(configure, {
    session$flushReact()
    expect_identical(chosen(), fx$profile)
    expect_false(grepl("Could not read", output$templates$html, fixed = TRUE))
  })
  # Configuration's list of template brains, for a profile file that changed
  # between the listing and the drawing
  module <- environment(configure)
  state <- list(path = bad, problems = character(), data = file.path(fx$tmp, "share"))
  for (i in 1:2) {
    html <- as.character(module$configure_templates_ui(ctx, state, "action"))
    expect_match(html, "Could not read which template brains are installed", fixed = TRUE)
  }
  # A file of two records: its default template brain is not known either
  two <- file.path(fx$tmp, "two.dcf")
  writeLines(c(readLines(fx$profile), "", readLines(fx$profile)), two)
  state$path <- two
  html <- as.character(module$configure_templates_ui(ctx, state, "action"))
  expect_match(html, "Could not read the profile, so its default template brain is not known", fixed = TRUE)
  warnings <- warn_lines(fx)
  for (text in c(
    sprintf("could not list the template brains installed for %s: Field `nosection`", bad),
    sprintf("could not read the profile %s: %s must hold one record", two, two)
  )) {
    expect_identical(sum(grepl(text, warnings, fixed = TRUE)), 1L, info = paste(c(text, warnings), collapse = "\n"))
  }
})

test_that("the install dialog says so when it could not look for RAVE in other accounts", {
  skip_without_launcher_packages()
  app <- launcher_app_env()
  fx <- new_launcher_fixture()
  configure_fixture(app, fx)
  ctx <- fixture_context(app, fx)
  # A pgrep that fails, as when the process table cannot be read
  pgrep <- file.path(fx$tmp, "pgrep")
  writeLines(c("#!/bin/sh", "echo 'pgrep: cannot read the process table' >&2", "exit 3"), pgrep)
  Sys.chmod(pgrep, "0755", use_umask = FALSE)
  expect_error(app$marker_processes("rave-pkg-start:x", pgrep = pgrep), "exit status 3")
  expect_error(app$marker_processes("rave-pkg-start:x", pgrep = file.path(fx$tmp, "no-pgrep")), "no-pgrep")
  # No process matched is not a failure (pgrep's exit status 1)
  expect_identical(nrow(app$marker_processes(paste0("rave-pkg-start:", fx$build_id, "-none"))), 0L)
  ctx$processes <- function(marker) app$marker_processes(marker, pgrep = pgrep)
  stops <- mock_stop_app()
  server <- launcher_module_server(app, "configure")
  mock <- recording_session()

  shiny::testServer(server, session = mock$session, {
    session$setInputs(r_name = "foo", r_add = 1)
    modal <- last_modal(mock)
    expect_match(modal, "Close RAVE.app in every account first", fixed = TRUE)
    expect_match(modal, "Could not check whether RAVE.app is open in other accounts", fixed = TRUE)
    expect_match(modal, "cannot read the process table", fixed = TRUE)
    # It does not say that nobody else runs RAVE
    expect_false(grepl("RAVE.app is not open in any other account", modal, fixed = TRUE))
    # `rave install` checks for running sessions again, so Continue stays
    expect_false(button_disabled(modal, session$ns("change_continue")))
  })
  warnings <- warn_lines(fx)
  expect_identical(sum(grepl("could not look for RAVE.app and RAVE sessions of this build", warnings, fixed = TRUE)), 1L,
                   info = paste(warnings, collapse = "\n"))
  expect_true(any(grepl("cannot read the process table", warnings, fixed = TRUE)))
})

# ---- processes and the page's bridge ----

test_that("marker_processes() finds the processes of a marker, with their account", {
  skip_without_launcher_packages()
  app <- launcher_app_env()
  fx <- new_launcher_fixture()
  ctx <- fixture_context(app, fx)
  marker <- paste0("rave-pkg-start:", fx$build_id)
  pid <- spawn_http_server(fx$tmp, launcher_free_port(), marker = marker)
  found <- app$marker_processes(marker)
  expect_identical(names(found), c("pid", "user"))
  expect_true(pid %in% found$pid)
  expect_identical(found$user[found$pid == pid], this_account())
  expect_identical(nrow(app$marker_processes(paste0(marker, "-none"))), 0L)
  # The install dialog's lookup: the session, in this account; a launcher of
  # this account is not another account's
  blockers <- app$change_blockers(ctx)
  expect_true(pid %in% blockers$sessions$pid)
  expect_identical(blockers$launchers, character())
})

test_that("launcher.js asks RAVE.app for a file or a folder through the bridge", {
  node <- Sys.which("node")
  skip_if_not(nzchar(node), "node is not installed")
  script <- tempfile("bridge-", fileext = ".js")
  on.exit(unlink(script), add = TRUE)
  writeLines(c(
    "const vm = require('vm');",
    "const fs = require('fs');",
    "const posted = [];",
    "const handlers = {};",
    "const button = { disabled: false, getAttribute: (name) => ({ 'data-launcher-choose': 'file', 'data-launcher-input': 'configure-archive_chosen' })[name] || null };",
    "const window = { webkit: { messageHandlers: { rave: { postMessage: (m) => posted.push(m) } } } };",
    "const document = { readyState: 'complete', addEventListener: (type, f) => { handlers[type] = f; },",
    "  body: { classList: { add: () => {}, contains: () => false, toggle: () => {} } }, getElementById: () => null };",
    "const context = { window, document, navigator: {}, setTimeout, Date };",
    "vm.createContext(context);",
    "vm.runInContext(fs.readFileSync(process.argv[2], 'utf8'), context);",
    "posted.push(window.raveNative.chooseFile('profile-open_chosen'));",
    "posted.push(window.raveNative.chooseFolder('profile-data_chosen'));",
    "handlers.click({ target: { closest: (s) => s === '[data-launcher-choose]' ? button : null }, preventDefault: () => {} });",
    "delete window.webkit;",
    "posted.push(window.raveNative.chooseFile('x'));",
    "console.log(JSON.stringify(posted));"
  ), script)
  out <- system2(node, c(shQuote(script), shQuote(file.path(launcher_source(), "www", "launcher", "launcher.js"))),
                 stdout = TRUE, stderr = TRUE)
  expect_identical(out, paste0(
    "[{\"type\":\"chooseFile\",\"inputId\":\"profile-open_chosen\"},true,",
    "{\"type\":\"chooseFolder\",\"inputId\":\"profile-data_chosen\"},true,",
    "{\"type\":\"chooseFile\",\"inputId\":\"configure-archive_chosen\"},false]"
  ))
})

# ---- RAVE.app's window size ----

test_that("the window size the page reports is kept in user-settings.dcf, for RAVE.app's next start", {
  skip_without_launcher_packages()
  app <- launcher_app_env()
  fx <- new_launcher_fixture()
  ctx <- fixture_context(app, fx)
  app$update_launcher_settings(ctx, Profile = fx$profile, TerminalOpen = "yes")
  mock <- recording_session()
  frame <- function(input, output, session) app$launcher_frame_server(input, output, session, ctx = ctx)
  size <- function() unname(fixture_settings(fx)[c("WindowWidth", "WindowHeight")])

  shiny::testServer(frame, session = mock$session, {
    poll_round(ctx, session)
    expect_identical(size(), c("1100", "720"))
    session$setInputs(launcher_window_size = list(width = 1280.4, height = 800))
    expect_identical(size(), c("1280", "800"))
    # The other settings are kept
    expect_identical(fixture_settings(fx)[["Profile"]], fx$profile)
    expect_identical(fixture_settings(fx)[["TerminalOpen"]], "yes")
    # What is not a size is ignored
    for (bad in list(list(width = "wide", height = 800), list(width = 0, height = 800), list(width = 1300),
                     list(width = Inf, height = 900), list(width = c(1300, 1400), height = 900), "1300x900",
                     list(width = 1300, height = NA))) {
      session$setInputs(launcher_window_size = bad)
      expect_identical(size(), c("1280", "800"), info = deparse(bad))
    }
    session$setInputs(launcher_window_size = list(width = 1500L, height = 950L))
    expect_identical(size(), c("1500", "950"))
  })
  expect_identical(warn_lines(fx), character())
})

test_that("a window size that cannot be saved is logged, and the page goes on", {
  skip_without_launcher_packages()
  app <- launcher_app_env()
  fx <- new_launcher_fixture()
  ctx <- fixture_context(app, fx)
  # The account's settings cannot be written: a folder is where the file goes
  dir.create(ctx$paths$settings, recursive = TRUE)
  mock <- recording_session()
  frame <- function(input, output, session) app$launcher_frame_server(input, output, session, ctx = ctx)

  shiny::testServer(frame, session = mock$session, {
    poll_round(ctx, session)
    expect_no_error(suppressWarnings(session$setInputs(launcher_window_size = list(width = 1280, height = 800))))
    expect_no_error(suppressWarnings(session$setInputs(launcher_window_size = list(width = 1290, height = 800))))
  })
  warnings <- warn_lines(fx)
  expect_identical(sum(grepl("could not save the window size: cannot write", warnings, fixed = TRUE)), 1L,
                   info = warnings)
})

test_that("launcher.js reports the window size from RAVE.app's frame once a resize ends", {
  node <- Sys.which("node")
  skip_if_not(nzchar(node), "node is not installed")
  script <- tempfile("window-size-", fileext = ".js")
  on.exit(unlink(script), add = TRUE)
  writeLines(c(
    "const vm = require('vm');",
    "const fs = require('fs');",
    "const source = fs.readFileSync(process.argv[2], 'utf8');",
    "function element() {",
    "  return { addEventListener: () => {}, querySelector: () => element(), setAttribute: () => {},",
    "    appendChild: () => {}, classList: { add: () => {}, remove: () => {}, toggle: () => {}, contains: () => false } };",
    "}",
    "// launcher.js on a page: the frame (it has the terminal panel) or a module's,",
    "// inside RAVE.app (the bridge is there) or in a web browser. Timers run only",
    "// when settle() says so.",
    "function page(frame, native) {",
    "  const sent = [];",
    "  const timers = [];",
    "  const listeners = {};",
    "  const window = { innerWidth: 1100, innerHeight: 720,",
    "    addEventListener: (type, f) => { (listeners[type] = listeners[type] || []).push(f); },",
    "    Shiny: { setInputValue: (id, value, opts) => sent.push([id, value, opts]), addCustomMessageHandler: () => {} } };",
    "  window.top = window;",
    "  if (native) { window.webkit = { messageHandlers: { rave: { postMessage: () => {} } } }; }",
    "  const document = { readyState: 'complete', addEventListener: () => {},",
    "    body: { classList: { add: () => {}, contains: () => false, toggle: () => {} } },",
    "    getElementById: () => (frame ? element() : null) };",
    "  const setTimeout = (f, ms) => { timers.push({ f: f, live: true }); return timers.length; };",
    "  const clearTimeout = (id) => { if (timers[id - 1]) { timers[id - 1].live = false; } };",
    "  const context = { window, document, navigator: {}, setTimeout, clearTimeout, Date };",
    "  vm.createContext(context);",
    "  vm.runInContext(source, context);",
    "  return {",
    "    resize: (w, h) => { window.innerWidth = w; window.innerHeight = h; (listeners.resize || []).forEach((f) => f({})); },",
    "    settle: () => { timers.forEach((t) => { if (t.live) { t.live = false; t.f(); } }); },",
    "    sent: sent",
    "  };",
    "}",
    "const results = {};",
    "let p = page(true, true);",
    "p.resize(1000, 700); p.resize(1200, 760); p.resize(1280.6, 800.2);",
    "results.before = p.sent.length;",
    "p.settle();",
    "p.resize(1300, 820); p.settle();",
    "results.frame = p.sent;",
    "p = page(false, true); p.resize(1300, 820); p.settle(); results.module = p.sent;",
    "p = page(true, false); p.resize(1300, 820); p.settle(); results.browser = p.sent;",
    "console.log(JSON.stringify(results));"
  ), script)
  out <- system2(node, c(shQuote(script), shQuote(file.path(launcher_source(), "www", "launcher", "launcher.js"))),
                 stdout = TRUE, stderr = TRUE)
  expect_identical(out, paste0(
    "{\"before\":0,\"frame\":[",
    "[\"launcher_window_size\",{\"width\":1281,\"height\":800},{\"priority\":\"event\"}],",
    "[\"launcher_window_size\",{\"width\":1300,\"height\":820},{\"priority\":\"event\"}]],",
    "\"module\":[],\"browser\":[]}"
  ))
})

# ---- the status bar ----

test_that("the status bar's items: the account and its kind, the build and its age mark, R and Python", {
  skip_without_launcher_packages()
  app <- launcher_app_env()
  r_item <- paste("R", as.character(getRversion()))
  # The age marks: green, yellow and red circles
  marks <- c(green = "\U0001F7E2", yellow = "\U0001F7E1", red = "\U0001F534")
  # The bar's items, in order: the text of each status item span
  items_of <- function(bar) {
    spans <- regmatches(bar, gregexpr("<span class=\"launcher-status-item [^>]*>[^<]*</span>", bar))[[1]]
    sub("^<span[^>]*>([^<]*)</span>$", "\\1", spans)
  }
  # The fixture's build changed `updated` days ago (UPDATED, as
  # write_updated_record() writes it; none when NA), and made `made` days ago
  # (BUILD's Date; none when NA)
  set_dates <- function(fx, updated = NA, made = NA) {
    path <- file.path(fx$build, "BUILD")
    build <- as.data.frame(read.dcf(path), stringsAsFactors = FALSE)
    build$Date <- if (!is.na(made)) format(Sys.Date() - made)
    write.dcf(build, path)
    unlink(file.path(fx$build, "UPDATED"))
    if (!is.na(updated)) {
      write.dcf(data.frame(
        BuildId = fx$build_id, RVersion = fx$r_version,
        Updated = paste0(format(Sys.Date() - updated), "T15:31:02-05:00"), UpdatedBy = "alice",
        Change = "rave install r-foo", stringsAsFactors = FALSE
      ), file.path(fx$build, "UPDATED"))
    }
  }
  build_item <- function(fx) {
    app$launcher_status_items(fixture_context(app, fx, env = parent.frame()))[["build"]]
  }

  # An admin account, with Python for RAVE, Node.js and pandoc installed:
  # Node.js and pandoc are left out
  fx <- new_launcher_fixture()
  root <- dirname(fx$build)
  fake_root_python(list(root = root), "3.11.18")
  fake_root_node(list(root = root), "26.15.0")
  fake_root_pandoc(list(root = root), "3.6.4")
  set_dates(fx, updated = 10, made = 300)
  ctx <- fixture_context(app, fx)
  expected <- c(sprintf("%s (admin)", ctx$user), paste("RAVE", fx$build_id, marks[["green"]]), r_item,
                "Python 3.11.18")
  expect_identical(unname(app$launcher_status_items(ctx)), expected)
  expect_identical(names(app$launcher_status_items(ctx)), c("user", "build", "r", "python"))
  bar <- as.character(app$launcher_statusbar(ctx))
  expect_identical(items_of(bar), expected, info = bar)
  expect_false(grepl("Node|Pandoc|26[.]15[.]0|3[.]6[.]4", bar))
  # The build says nothing on hover: no "Last updated", and no title on it or
  # its mark (About has the change)
  expect_false(grepl("Last updated|rave install r-foo|title=", bar))
  # Each item is a span of its own (the style sheet draws the rule between
  # them), all in one row
  expect_match(bar, "<span class=\"launcher-status-items\">", fixed = TRUE)
  for (name in c("user", "build", "r", "python")) {
    expect_match(bar, sprintf("class=\"launcher-status-item launcher-status-%s\"", name), fixed = TRUE)
  }
  expect_identical(ctx$user, ravemanager:::profile_user())
  expect_false(grepl("account", bar, fixed = TRUE))
  # The sessions running stay an item of their own, last
  expect_match(bar, "<span id=\"launcher_sessions_running\" class=\"launcher-sessions-running\"></span>\\s*</footer>")

  # The mark is the age of the build's last change: yellow from 91 days, red
  # from 182
  set_dates(fx, updated = 100, made = 1)
  expect_identical(build_item(fx), paste("RAVE", fx$build_id, marks[["yellow"]]))
  set_dates(fx, updated = 200, made = 1)
  expect_identical(build_item(fx), paste("RAVE", fx$build_id, marks[["red"]]))
  # Without UPDATED, the day the build was made (BUILD's Date)
  set_dates(fx, made = 200)
  expect_identical(build_item(fx), paste("RAVE", fx$build_id, marks[["red"]]))
  set_dates(fx, made = 10)
  expect_identical(build_item(fx), paste("RAVE", fx$build_id, marks[["green"]]))
  # Neither date: no mark
  set_dates(fx)
  expect_identical(build_item(fx), paste("RAVE", fx$build_id))

  # The days, from the day of the change: green up to 90, yellow from 91 to
  # 181, red from 182; an Updated that cannot be read gives way to BUILD's
  # Date, and neither gives no mark
  today <- as.Date("2026-12-15")
  mark <- function(updated = "", date = "") {
    app$launcher_age_mark(c(Updated = updated, Date = date), today = today)
  }
  changed <- function(days) paste0(format(today - days), "T23:59:59-05:00")
  expect_identical(mark(updated = changed(0)), marks[["green"]])
  expect_identical(mark(updated = changed(90)), marks[["green"]])
  expect_identical(mark(updated = changed(91)), marks[["yellow"]])
  expect_identical(mark(updated = changed(181)), marks[["yellow"]])
  expect_identical(mark(updated = changed(182)), marks[["red"]])
  expect_identical(mark(updated = changed(90), date = format(today - 400)), marks[["green"]])
  expect_identical(mark(updated = "soon", date = format(today - 400)), marks[["red"]])
  expect_identical(mark(updated = "2026-02-30T10:00:00-05:00", date = format(today - 100)), marks[["yellow"]])
  expect_identical(mark(), "")
  expect_identical(mark(updated = "soon", date = "unknown"), "")

  # A standard account without Python: it is left out
  fx <- new_launcher_fixture()
  make_standard_account(fx)
  set_dates(fx, updated = 10)
  ctx <- fixture_context(app, fx)
  bar <- as.character(app$launcher_statusbar(ctx))
  expect_identical(items_of(bar), c(sprintf("%s (standard)", ctx$user),
                                    paste("RAVE", fx$build_id, marks[["green"]]), r_item),
                   info = bar)
  expect_false(grepl("Python|Node|Pandoc", bar))

  # No build: no kind and no build
  ctx <- fixture_context(app, fx, build = NULL)
  bar <- as.character(app$launcher_statusbar(ctx))
  expect_identical(items_of(bar), c(ctx$user, r_item), info = bar)
  expect_false(grepl("admin|standard|account|RAVE", bar))
})

test_that("the Terminal badge counts the sessions and the commands running", {
  skip_without_launcher_packages()
  app <- launcher_app_env()
  fx <- new_launcher_fixture()
  ctx <- fixture_context(app, fx)
  # The button's title names it, whatever runs
  navbar <- as.character(app$launcher_navbar(ctx))
  button <- regmatches(navbar, regexpr("<button[^>]*id=\"launcher_terminal_toggle\"[^>]*>", navbar))
  expect_match(button, "title=\"Terminal\"", fixed = TRUE)
  expect_false(grepl("Commands running", navbar, fixed = TRUE))

  # A session of this build runs: its record names a live process with the
  # session marker (a stand-in this test started)
  port <- launcher_free_port()
  pid <- spawn_http_server(fx$tmp, port, marker = paste0("rave-pkg-start:", fx$build_id))
  folder <- file.path(fx$logs, "Session-261215-120000-EST-RUN1")
  dir.create(folder, recursive = TRUE)
  write.dcf(data.frame(SessionId = "session-261215-120000-EST-RUN1", Pid = pid, Port = port,
                       Status = "running", stringsAsFactors = FALSE), file.path(folder, "server.dcf"))
  # One command runs (the stand-in's --version sleeps 30 s) and a change
  # waits (nothing ticks the supervisor here)
  job <- app$run_rave("--version", sup = ctx$supervisor, show = FALSE)
  withr::defer(launcher_kill_group(job$pid))
  app$queue_change(c("slow", "x"), sup = ctx$supervisor, show = FALSE)
  expect_identical(app$launcher_sessions_running(ctx), 1L)

  mock <- recording_session()
  frame <- function(input, output, session) app$launcher_frame_server(input, output, session, ctx = ctx)
  statuses <- function() Filter(function(x) identical(x$type, "ravelauncher.status"), mock$sent())
  shiny::testServer(frame, session = mock$session, {
    # The page gets the counts when it opens
    expect_length(statuses(), 1L)
    status <- statuses()[[1]]$message
    expect_identical(status$sessions, 1L)
    expect_identical(status$commands, 1L)
    expect_identical(status$queued, 1L)
    expect_identical(status$badge, 2L)
    # Rounds of the launcher's poll with the same counts send no counts
    count <- length(statuses())
    for (i in 1:3) {
      poll_round(ctx, session)
    }
    expect_identical(length(statuses()), count)
    # A change that waits more: the next round sends the counts
    app$queue_change(c("slow", "y"), sup = ctx$supervisor, show = FALSE)
    poll_round(ctx, session)
    expect_length(statuses(), 2L)
    status <- statuses()[[2]]$message
    expect_identical(status$queued, 2L)
    expect_identical(status$commands, 1L)
    expect_identical(status$badge, 2L)
  })
})

test_that("launcher.js shows the badge's number and says on hover what runs and waits", {
  node <- Sys.which("node")
  skip_if_not(nzchar(node), "node is not installed")
  script <- tempfile("badge-", fileext = ".js")
  on.exit(unlink(script), add = TRUE)
  writeLines(c(
    "const vm = require('vm');",
    "const fs = require('fs');",
    "const handlers = {};",
    "const elements = {};",
    "function element() {",
    "  return { addEventListener: () => {}, querySelector: () => element(), setAttribute: () => {},",
    "    appendChild: () => {}, classList: { add: () => {}, remove: () => {}, toggle: () => {}, contains: () => false } };",
    "}",
    "const window = { addEventListener: () => {},",
    "  Shiny: { setInputValue: () => {}, addCustomMessageHandler: (type, f) => { handlers[type] = f; } } };",
    "window.top = window;",
    "const document = { readyState: 'complete', addEventListener: () => {},",
    "  body: { classList: { add: () => {}, contains: () => false, toggle: () => {} } },",
    "  getElementById: (id) => (elements[id] = elements[id] || element()) };",
    "const context = { window, document, navigator: {}, setTimeout, clearTimeout, Date };",
    "vm.createContext(context);",
    "vm.runInContext(fs.readFileSync(process.argv[2], 'utf8'), context);",
    "const shown = [];",
    "[[1, 1, 0], [2, 3, 1], [0, 0, 0], [0, 2, 4]].forEach((n) => {",
    "  handlers['ravelauncher.status']({ sessions: n[0], commands: n[1], queued: n[2], badge: n[0] + n[1] });",
    "  const count = elements.launcher_terminal_count;",
    "  shown.push([count.textContent, count.title]);",
    "});",
    "console.log(JSON.stringify(shown));"
  ), script)
  out <- system2(node, c(shQuote(script), shQuote(file.path(launcher_source(), "www", "launcher", "launcher.js"))),
                 stdout = TRUE, stderr = TRUE)
  expect_identical(out, paste0(
    "[[\"2\",\"1 session running, 1 command running, 0 waiting\"],",
    "[\"5\",\"2 sessions running, 3 commands running, 1 waiting\"],",
    "[\"0\",\"0 sessions running, 0 commands running, 0 waiting\"],",
    "[\"2\",\"0 sessions running, 2 commands running, 4 waiting\"]]"
  ))
})

# ---- the warnings of a session's start (Session-<ID>/warnings.txt) ----

# The fixture's stand-in `rave`, wrapped so that `start` behaves as the real
# one does with RAVE_WARNING_FILE: it records the size the file has when the
# start begins (fx$tmp/warning-sizes.txt), then adds the lines of
# fx$tmp/warning-text, when that file exists, to the file; the start then
# fails (exit 3) when fx$tmp/start-fails exists, and serves HTTP otherwise.
warning_stand_in <- function(fx) {
  real <- paste0(fx$rave, ".real")
  file.rename(fx$rave, real)
  writeLines(c(
    "#!/bin/bash",
    "case \" $* \" in",
    "  *\" start \"*)",
    "    f=\"${RAVE_WARNING_FILE:-}\"",
    "    if [ -z \"$f\" ] || [ ! -f \"$f\" ]; then",
    sprintf("      echo 'no-file' >> %s", shQuote(file.path(fx$tmp, "warning-sizes.txt"))),
    "    else",
    sprintf("      wc -c < \"$f\" | tr -d ' ' >> %s", shQuote(file.path(fx$tmp, "warning-sizes.txt"))),
    sprintf("      [ ! -f %s ] || cat %s >> \"$f\"", shQuote(file.path(fx$tmp, "warning-text")),
            shQuote(file.path(fx$tmp, "warning-text"))),
    "    fi",
    sprintf("    if [ -f %s ]; then exit 3; fi", shQuote(file.path(fx$tmp, "start-fails"))),
    "    ;;",
    "esac",
    sprintf("exec %s \"$@\"", shQuote(real))
  ), fx$rave)
  Sys.chmod(fx$rave, "0755", use_umask = FALSE)
  invisible(fx)
}

test_that("a session's start gets an empty warnings.txt to write to, and its warnings show once as a notice", {
  skip_without_launcher_packages()
  app <- launcher_app_env()
  fx <- warning_stand_in(new_launcher_fixture())
  ctx <- fixture_context(app, fx)
  sizes <- function() {
    path <- file.path(fx$tmp, "warning-sizes.txt")
    if (file.exists(path)) readLines(path) else character()
  }
  run_start <- function(id, port) {
    app$apps_start_session(ctx, id, port)
    wait_until(function() {
      app$supervisor_tick(ctx$supervisor)
      length(ctx$supervisor$tasks) == 0L
    }, 120)
  }
  # The real rave writes a warning with a line break and a trailing one
  writeLines(c("Warning one", "Warning two"), file.path(fx$tmp, "warning-text"))

  port <- launcher_free_port()
  expect_true(run_start(NULL, port))
  id <- list.files(fx$session_root, pattern = "NEW1$")
  expect_length(id, 1)
  warnings <- file.path(fx$logs, paste0("Session-", sub("^session-", "", id)), "warnings.txt")
  # The file was there, empty, when rave started; then rave wrote to it
  expect_identical(sizes(), "0")
  expect_identical(readLines(warnings), c("Warning one", "Warning two"))
  expect_identical(unname(server_dcf(fx, id)["Status"]), "running")
  # One notice, a warning, with the text and the address
  expect_identical(ctx$message$serial, 1L)
  expect_identical(ctx$message$type, "warning")
  expect_match(ctx$message$text, "Warning one", fixed = TRUE)
  expect_match(ctx$message$text, "Warning two", fixed = TRUE)
  expect_match(ctx$message$text, sprintf("http://127.0.0.1:%d/", port), fixed = TRUE)
  # Ticks after the start show nothing more
  for (i in 1:3) {
    app$supervisor_tick(ctx$supervisor)
  }
  expect_identical(ctx$message$serial, 1L)

  # Stop it; the next start of the same session empties the file first, and a
  # start without warnings shows the plain notice
  app$apps_stop_session(ctx, id)
  expect_true(run_queue(app, ctx))
  expect_true(wait_until(function() identical(unname(server_dcf(fx, id)["Status"]), "stopped"), 30))
  file.remove(file.path(fx$tmp, "warning-text"))
  port2 <- launcher_free_port()
  expect_true(run_start(id, port2))
  expect_identical(sizes(), c("0", "0"))
  expect_identical(readLines(warnings), character())
  expect_identical(unname(server_dcf(fx, id)["Status"]), "running")
  expect_identical(ctx$message$serial, 2L)
  expect_identical(ctx$message$type, "success")
  expect_false(grepl("Warning", ctx$message$text, fixed = TRUE))
})

test_that("a start that fails shows its warnings with the failure, and long warnings are cut", {
  skip_without_launcher_packages()
  app <- launcher_app_env()
  fx <- warning_stand_in(new_launcher_fixture())
  ctx <- fixture_context(app, fx)
  file.create(file.path(fx$tmp, "start-fails"))
  long <- paste(rep("word", 200), collapse = " ")
  writeLines(c("Warning one", long), file.path(fx$tmp, "warning-text"))
  app$apps_start_session(ctx, NULL, launcher_free_port())
  expect_true(wait_until(function() {
    app$supervisor_tick(ctx$supervisor)
    length(ctx$supervisor$tasks) == 0L
  }, 120))
  id <- list.files(fx$session_root, pattern = "NEW1$")
  expect_identical(unname(server_dcf(fx, id)["Status"]), "failed")
  expect_identical(ctx$message$serial, 1L)
  expect_identical(ctx$message$type, "danger")
  expect_match(ctx$message$text, "could not start", fixed = TRUE)
  expect_match(ctx$message$text, "Warning one", fixed = TRUE)
  expect_match(ctx$message$text, "see warnings.txt", fixed = TRUE)
  expect_lt(nchar(ctx$message$text), 600)
})

test_that("a session's warnings are trimmed to a sensible length, and an empty file says nothing", {
  skip_without_launcher_packages()
  app <- launcher_app_env()
  path <- tempfile("warnings-")
  withr::defer(unlink(path))
  expect_identical(app$session_warning_text(path), "")
  expect_identical(app$session_warning_text(file.path(tempdir(), "no-such-warnings.txt")), "")
  file.create(path)
  expect_identical(app$session_warning_text(path), "")
  writeLines(c("", "  ", "A  warning", "  another one "), path)
  expect_identical(app$session_warning_text(path), "A warning another one")
  writeLines(paste(rep("long", 200), collapse = " "), path)
  cut <- app$session_warning_text(path)
  expect_lte(nchar(cut), 300)
  expect_match(cut, "(see warnings.txt)", fixed = TRUE)
  expect_true(startsWith(cut, "long long"))
})

test_that("launcher.log names the libraries the launcher runs on, which CI reads", {
  skip_without_launcher_packages()
  fx <- new_fake_root()
  port <- launcher_free_port()
  launcher <- start_vanilla_r(fx, sprintf(
    "invisible(ravemanager::start_launcher(port = %d, launch_browser = FALSE))", port
  ), libs = fx$lib)
  expect_true(wait_for_launcher(fx, launcher, port),
              info = paste(vanilla_output(launcher), collapse = "\n"))
  log <- readLines(file.path(fx$home, "Library", "Logs", "RAVE", "Launcher", "launcher.log"))
  line <- grep(" INFO  library paths: ", log, value = TRUE, fixed = TRUE)
  expect_length(line, 1)
  # The line holds the paths of .libPaths(), in order, after the text
  paths <- strsplit(sub("^.* INFO  library paths: ", "", line), ", ", fixed = TRUE)[[1]]
  expect_identical(paths, c(normalizePath(fx$lib), normalizePath(.Library)))
  tools::pskill(launcher$pid, tools::SIGINT)
  expect_true(wait_until(function() !launcher$process$is_alive(), 30))
})
