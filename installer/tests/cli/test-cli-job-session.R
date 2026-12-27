# rave_session jobs (R/cli-job-session.R): the check `rave job start
# --type=rave_session` makes before any job is made, the port a session gets,
# the runner's steps that start the session, and restarts with --session. The
# first tests start no process. The tests after them run sessions: `rave` is
# fake_rave() (helper-cli.R), whose `start` runs an R with the session marker
# that answers HTTP; a job's runner is a child R running this package's code,
# or this R runs job_run_session() itself, with short waits. Every HOME is a
# scratch one named "home with space", and each test kills, with its group,
# every process it started: its runners, and each process whose command line
# holds one of its session ids.


# ---- Helpers -----------------------------------------------------------------

# A scratch rave_paths() under a HOME named "home with space" in `base`
js_paths <- function(base = cli_test_home()) {
  home <- file.path(base, "home with space")
  dir.create(home, showWarnings = FALSE)
  ravemanager:::rave_paths(home = home)
}

# A pkg profile `<dir>/<name>` that `rave` takes (check_profile(require_library
# = TRUE)): a library with ravemanager and rave, and its runtime folder, so
# its sessions, under `dir`
js_profile <- function(dir, name = "installer.dcf") {
  library <- file.path(dir, "library")
  for (pkg in c("ravemanager", "rave")) {
    dir.create(file.path(library, pkg), recursive = TRUE, showWarnings = FALSE)
    writeLines(paste("Package:", pkg), file.path(library, pkg, "DESCRIPTION"))
  }
  make_test_profile(dir, name = name, extra = list("paths/library" = library),
                    runtime = file.path(dir, "runtime"))
}

# The folder of a profile's sessions, as `rave` works it out
js_sessions <- function(profile) {
  as.character(ravemanager:::session_root_for_profile(profile))
}

# A context as cli_command() makes it, with `profile` given as --profile
js_ctx <- function(paths, profile = "", root = "/apps rave", script = "/apps rave/r4.6/bin/rave") {
  list(root = root, script = script, build = dirname(dirname(script)), paths = paths, profile_given = profile,
       json = FALSE, owner = "alice")
}

# A process table as process_command_table() gives it, with this R in it
js_table <- function(pid = integer(), command = character()) {
  data.frame(
    pid = as.integer(c(Sys.getpid(), pid)), uid = rep(501L, length(pid) + 1L),
    command = c("/R/bin/exec/R (this test)", as.character(command)), stringsAsFactors = FALSE
  )
}

# `rave <args>` through cli_command(), as bin/rave runs it: the exit status,
# the lines printed and the messages (without their last line break)
js_cli <- function(args, paths, root = "/apps rave", script = "script") {
  status <- NULL
  messages <- character()
  out <- withCallingHandlers(
    capture.output(status <- ravemanager:::cli_command(args, root, script, paths = paths)),
    message = function(m) {
      messages <<- c(messages, sub("\n$", "", conditionMessage(m)))
      invokeRestart("muffleMessage")
    }
  )
  list(status = status, out = out, messages = messages)
}

# TRUE once `condition()` is TRUE, FALSE when `seconds` pass first
js_wait_for <- function(condition, seconds) {
  deadline <- Sys.time() + seconds
  repeat {
    if (isTRUE(condition())) {
      return(TRUE)
    }
    if (Sys.time() > deadline) {
      return(FALSE)
    }
    Sys.sleep(0.1)
  }
}

# A session folder `id` in `folder`, with its log folder, and its server.dcf
# when `fields` are given; returns the session folder
js_session <- function(paths, folder, id, fields = NULL) {
  path <- file.path(folder, id)
  dir.create(path, recursive = TRUE, showWarnings = FALSE)
  log <- ravemanager:::session_log_dir(id, paths)
  dir.create(log, recursive = TRUE, showWarnings = FALSE)
  if (length(fields)) {
    ravemanager:::write_state_dcf(file.path(log, "server.dcf"), c(SessionId = id, fields))
  }
  path
}

# The server.dcf of session `id`
js_server <- function(paths, id) {
  ravemanager:::read_state_dcf(file.path(ravemanager:::session_log_dir(id, paths), "server.dcf"))
}

# Two profiles with session folders of their own: `one`, the installer's
# (RAVE_PKG_PROFILE, until the calling test ends), listed as "default
# (Application)", and `two`, the account's own, listed as "two (User)"
js_two_profiles <- function(paths, env = parent.frame()) {
  base <- cli_test_home()
  one <- js_profile(file.path(base, "one"))
  made <- js_profile(file.path(base, "two"))
  dir.create(paths$profiles, recursive = TRUE, showWarnings = FALSE)
  two <- file.path(paths$profiles, "two.dcf")
  file.rename(made, two)
  asNamespace("withr")$local_envvar(
    c(RAVE_PKG_PROFILE = one, RAVE_PROFILE_PATH = NA, RAVE_PROFILE_STRICT = NA), .local_envir = env
  )
  list(one = one, two = two, folder_one = js_sessions(one), folder_two = js_sessions(two), base = base)
}

# Kills, with its group, each runner of the jobs under `paths` that still
# runs, and each process whose command line holds the id of a session of
# these jobs, of a log folder under `paths`, or of `ids`. A process counts
# only with a job id or a session id of this test on its command line, so no
# other program is ever signalled.
js_kill <- function(paths, ids = character()) {
  records <- ravemanager:::job_list_records(paths)
  table <- ravemanager:::process_command_table()
  for (job in names(records)) {
    pid <- ravemanager:::state_field(records[[job]], "RunnerPid")
    if (ravemanager:::job_process_alive(pid, job, table)) {
      kill_process_group(pid)
    }
  }
  logged <- paste0("session-", sub("^Session-", "", list.files(paths$logs, pattern = "^Session-")))
  ids <- c(ids, logged, vapply(records, function(record) ravemanager:::state_field(record, "SessionId"), ""))
  ids <- unique(ids[grepl(ravemanager:::session_id_pattern, ids)])
  for (id in ids) {
    pids <- table$pid[grepl(id, table$command, fixed = TRUE) & table$pid != Sys.getpid()]
    for (pid in pids) {
      kill_process_group(pid)
    }
  }
  invisible()
}

# Whether a process with session `id` on its command line still runs
js_session_lives <- function(id) {
  table <- ravemanager:::process_command_table()
  any(grepl(id, table$command, fixed = TRUE) & table$pid != Sys.getpid())
}

# A browser for a child R, which adds each address to a file: `path`, a
# script for R_BROWSER in a folder without spaces (browseURL() puts the
# browser on a shell command line unquoted); on Windows, whose R reads no
# R_BROWSER, `code`, R code that the child runs first
js_browser_stub <- function() {
  dir <- cli_test_home()
  file <- file.path(dir, "opened.txt")
  if (test_on_windows()) {
    code <- "options(browser = function(url) cat(url, '\\n', sep = '', file = %s, append = TRUE)); "
    return(list(path = NA, file = file, code = sprintf(code, deparse(file))))
  }
  path <- file.path(dir, "browser")
  writeLines(c("#!/bin/bash", sprintf("printf '%%s\\n' \"$1\" >>%s", shQuote(file))), path)
  Sys.chmod(path, "755", use_umask = FALSE)
  list(path = path, file = file, code = "")
}

# The lines the browser stub `stub` was given
js_opened <- function(stub) {
  if (file.exists(stub$file)) readLines(stub$file) else character()
}

# A scratch HOME named "home with space" and, beside it, a root "apps rave"
# with a usable profile, the installer's (RAVE_PKG_PROFILE), whose sessions are
# under the root, BUILD 2026.12.1, and fake_rave() as its bin/rave. Until the
# calling test ends: HOME is the scratch HOME and children get this R's
# libraries (child_vars()), a runner's browser is a stub (js_browser_stub())
# and this R's `browser` option a function that records what it is given, so
# that no test opens a browser; RAVE_BUILD_DIR, the other profile variables
# and the FAKE_RAVE_ variables are unset but FAKE_RAVE_SESSION_ROOT, the
# profile's session folder; a runner runs this package's code
# (child_package_code()). Then every process of the test's jobs and sessions
# is killed with its group (js_kill()).
js_fixture <- function(env = parent.frame()) {
  skip_on_cran()
  skip_if_no_processes()
  skip_if_not_installed("processx")
  skip_if_not_installed("httpuv")
  base <- cli_test_home()
  home <- file.path(base, "home with space")
  dir.create(home)
  root <- file.path(base, "apps rave")
  profile <- js_profile(root)
  dir.create(file.path(root, "bin"))
  script <- fake_rave(file.path(root, "bin"))
  sessions <- js_sessions(profile)
  dir.create(sessions, recursive = TRUE, showWarnings = FALSE)
  stub <- js_browser_stub()
  withr <- asNamespace("withr")
  withr$local_envvar(c(
    child_vars(home), R_BROWSER = stub$path, RAVE_PKG_PROFILE = profile,
    RAVE_PROFILE_PATH = NA, RAVE_PROFILE_STRICT = NA, RAVE_BUILD_DIR = NA, FAKE_RAVE_SESSION_ROOT = sessions,
    FAKE_RAVE_START = NA, FAKE_RAVE_NEW_STATUS = NA, FAKE_RAVE_WARN = NA, FAKE_RAVE_TRACE = NA,
    FAKE_RAVE_SLEEP = NA, FAKE_RAVE_STATUS = NA, FAKE_RAVE_ENV_FILE = NA
  ), .local_envir = env)
  opened <- new.env(parent = emptyenv())
  opened$urls <- character()
  withr$local_options(list(
    ravemanager.job_runner_code = paste0(
      stub$code, child_package_code(),
      "; ns$job_runner_main(commandArgs(TRUE)[[2]], commandArgs(TRUE)[[3]], commandArgs(TRUE)[[4]])"
    ),
    browser = function(url) opened$urls <- c(opened$urls, url)
  ), .local_envir = env)
  paths <- ravemanager:::rave_paths(home = home)
  withr$defer(js_kill(paths), envir = env)
  list(base = base, home = home, root = root, profile = profile, script = script, sessions = sessions,
       paths = paths, stub = stub, opened = opened)
}

# Checks both browser stubs of `fx` before a test passes --open: a child R
# with this environment, or on Windows with the stub's code, takes the stub as
# its browser, and this R's browser is a function. Each stub is tried only
# once it is known to be the stub. Stops when one does not work.
js_check_browser_stubs <- function(fx) {
  code <- paste0(
    fx$stub$code, "b <- getOption('browser'); ",
    "if (", if (test_on_windows()) "is.function(b)" else {
      "identical(b, Sys.getenv('R_BROWSER')) && identical(b, commandArgs(TRUE)[[1]])"
    }, ") { utils::browseURL('http://stub.check/'); cat('stub') } else cat('not the stub:', b)"
  )
  # Rscript adds --args itself: the stub's path is the first argument
  child <- asNamespace("processx")$run(
    ravemanager:::rscript_program(), c("--no-init-file", "-e", code, if (!test_on_windows()) fx$stub$path),
    error_on_status = FALSE
  )
  if (!identical(child$stdout, "stub")) {
    stop("A child R does not take the browser stub: ", child$stdout, child$stderr)
  }
  if (!js_wait_for(function() "http://stub.check/" %in% js_opened(fx$stub), 10)) {
    stop("The browser stub of a child R was not called.")
  }
  unlink(fx$stub$file)
  if (!is.function(getOption("browser"))) {
    stop("This R's browser is not the stub.")
  }
  utils::browseURL("http://stub.check/")
  if (!identical(fx$opened$urls, "http://stub.check/")) {
    stop("This R's browser stub was not called.")
  }
  fx$opened$urls <- character()
  invisible(TRUE)
}

# `rave job start --type=rave_session <options> --profile=<fx's profile>`
js_start <- function(fx, options = character()) {
  js_cli(c("job", "start", "--type=rave_session", options, paste0("--profile=", fx$profile)),
         fx$paths, fx$root, fx$script)
}

# A rave_session job of `fx` made as `rave job start` makes it (job_check(),
# then the record of job_start()), without its runner: the test runs
# job_run_session() itself
js_make_job <- function(fx, options = character()) {
  ctx <- js_ctx(fx$paths, fx$profile, fx$root, fx$script)
  options <- c(type = "rave_session", options)
  checked <- ravemanager:::job_check("rave_session", character(), options, ctx)
  fields <- c(Title = checked$title, Owner = "alice", Profile = true_path(checked$profile), Open = "no",
              checked$fields)
  job <- ravemanager:::job_create("rave_session", fields, paths = fx$paths)
  ravemanager:::job_update(
    job, c(StartLog = file.path(ravemanager:::job_dir(job, fx$paths), "start.log")), fx$paths
  )
  job
}

# job_run_session() of job `job` in this R, with short waits
js_run <- function(fx, job, ...) {
  ravemanager:::job_run_session(job, ravemanager:::job_read(job, fx$paths), fx$script, fx$paths, poll = 0.1, ...)
}

# ---- The old launcher's helpers, the port, server.dcf ------------------------

test_that("session_url_for(), session_warning_text() and new_session_id() keep the old launcher's rules", {
  url <- ravemanager:::session_url_for
  expect_identical(url("127.0.0.1", 8123L), "http://127.0.0.1:8123/")
  for (host in list("0.0.0.0", "localhost", "::", "", NA_character_)) {
    expect_identical(url(host, "8123"), "http://127.0.0.1:8123/")
  }
  expect_identical(url("10.0.0.5", 8123), "http://10.0.0.5:8123/")
  expect_identical(url("fe80::1", 8123L), "http://[fe80::1]:8123/")

  dir <- file.path(cli_test_home(), "Session x")
  dir.create(dir)
  warnings <- file.path(dir, "warnings.txt")
  text <- ravemanager:::session_warning_text
  expect_identical(text(warnings), "")
  file.create(warnings)
  expect_identical(text(warnings), "")
  writeLines(c("  Package  foo is old ", "", "\tsecond\twarning"), warnings)
  expect_identical(text(warnings), "Package foo is old second warning")
  long <- paste(rep("warning", 60), collapse = " ")
  writeLines(long, warnings)
  expect_identical(text(warnings), paste0(trimws(substr(long, 1L, 270L)), " ... (see warnings.txt)"))
  writeLines(substr(long, 1L, 300L), warnings)
  expect_identical(text(warnings), substr(long, 1L, 300L))

  id_file <- file.path(dir, "session-id")
  expect_identical(ravemanager:::new_session_id(id_file), NA_character_)
  writeLines(c("session-261216-143005-EST-AB12", "a line", " session-261216-143006-UTC-CD34 ", "session-x"), id_file)
  expect_identical(ravemanager:::new_session_id(id_file), "session-261216-143006-UTC-CD34")
  writeLines("no id here", id_file)
  expect_identical(ravemanager:::new_session_id(id_file), NA_character_)
})

test_that("session_new_id() makes the ids that ravemanager and ravedash take, in UTC for a zone that cannot be in one", {
  time <- as.POSIXct("2026-12-27 03:13:50", tz = "UTC")
  new_id <- ravemanager:::session_new_id
  ids <- c(new_id(time), new_id(time, "EST"), new_id(time, "-03"), new_id(time, "+0545"))
  expect_match(ids, "^session-261227-031350-(UTC|EST|-03|\\+0545)-[A-Z0-9]{4}$")
  expect_identical(sub("-[A-Z0-9]{4}$", "", ids), paste0("session-261227-031350-", c("UTC", "EST", "-03", "+0545")))
  expect_true(all(grepl(ravemanager:::session_id_pattern, ids)))
  for (zone in c("", "GMT-3", "Etc/GMT", "a:b")) {
    expect_match(new_id(time, zone), "^session-261227-031350-UTC-[A-Z0-9]{4}$", info = zone)
  }
  # In local time by default, the zone being what %Z gives there
  now <- Sys.time()
  local <- new_id(now)
  expect_true(grepl(ravemanager:::session_id_pattern, local))
  expect_true(startsWith(local, paste0("session-", format(now, "%y%m%d-%H%M%S-%Z-"))) ||
                startsWith(local, paste0("session-", format(now, "%y%m%d-%H%M%S", tz = "UTC"), "-UTC-")))

  # ravedash's own check of an id given to new_session(), in a child R (no
  # ravedash in this one), with a session folder that has none of them
  skip_if_not_installed("ravedash")
  skip_if_not_installed("processx")
  code <- sprintf(paste(
    ".libPaths(%s); ns <- asNamespace('ravedash');",
    "if (!exists('assert_session_id', ns)) cat('old') else {",
    "for (id in %s) ns$assert_session_id(id, app_root = %s); cat('ok') }"
  ), paste(deparse(.libPaths()), collapse = ""), paste(deparse(c(ids, local)), collapse = ""),
  deparse(file.path(cli_test_home(), "no sessions")))
  child <- asNamespace("processx")$run(ravemanager:::rscript_program(), c("--no-init-file", "-e", code),
                                       error_on_status = FALSE)
  if (identical(child$stdout, "old")) {
    skip("this ravedash cannot be given a session id")
  }
  expect_identical(child$stdout, "ok", info = child$stderr)
})

test_that("choose_session_port() takes 1024-65535 and refuses a port in use, with the old texts", {
  choose <- ravemanager:::choose_session_port
  bad <- "The port must be a number from 1024 to 65535, or empty (or 0) for a random free one."
  asked <- list()
  random <- list()
  owner <- NULL
  answers <- FALSE
  # httpuv's randomPort() is never called in this R (session_random_port()
  # says why): the next test calls it in a child R
  testthat::local_mocked_bindings(
    session_random_port = function(host = "127.0.0.1") {
      random[[length(random) + 1L]] <<- host
      40123L
    },
    # netstat does not know (always so on macOS): the next test has a port it
    # knows to be closed
    port_is_closed = function(port) FALSE,
    port_owner = function(port) owner,
    port_answers = function(port, host = "127.0.0.1", timeout = 2, pid = NULL) {
      asked[[length(asked) + 1L]] <<- list(port = port, host = host, timeout = timeout)
      answers
    }
  )
  # Empty, NA or 0: a random free port at the host; nothing is asked
  for (port in list("", " ", NA, NULL, "0", 0, 0L)) {
    expect_identical(choose(port, "0.0.0.0"), 40123L)
  }
  expect_identical(random, as.list(rep("0.0.0.0", 7L)))
  expect_length(asked, 0L)
  # A port from 1024 to 65535 that is free: asked at the probe host, for 1 s
  expect_identical(choose("8123", "127.0.0.1"), 8123L)
  expect_identical(choose(1024, "0.0.0.0"), 1024L)
  expect_identical(choose(" 65535 ", "10.0.0.5"), 65535L)
  expect_identical(asked, list(
    list(port = 8123L, host = "127.0.0.1", timeout = 1), list(port = 1024L, host = "127.0.0.1", timeout = 1),
    list(port = 65535L, host = "10.0.0.5", timeout = 1)
  ))
  for (port in list("1023", 80, "65536", "-1", "8123.5", "abc", "true", c(8123, 8124))) {
    expect_error(choose(port), bad, fixed = TRUE)
  }
  # In use: by a program that listens (lsof names it), or by one that answers
  owner <- c(pid = "4242", command = "nginx")
  expect_error(
    choose("8123"),
    "Port 8123 is in use by nginx (process 4242). Choose another port, or leave it empty for a random free one.",
    fixed = TRUE
  )
  owner <- NULL
  answers <- TRUE
  expect_error(
    choose("8123"),
    "Port 8123 is in use by another program. Choose another port, or leave it empty for a random free one.",
    fixed = TRUE
  )
  expect_length(random, 7L)
})

test_that("on Windows choose_session_port() takes a port that netstat shows closed without searching every process", {
  closed <- TRUE
  testthat::local_mocked_bindings(
    port_is_closed = function(port) closed,
    port_owner = function(port) stop("every process was searched"),
    port_answers = function(port, host = "127.0.0.1", timeout = 2, pid = NULL) stop("the port was asked")
  )
  expect_identical(ravemanager:::choose_session_port("8123", "127.0.0.1"), 8123L)
  # A port that is still not valid is refused all the same
  expect_error(ravemanager:::choose_session_port("80"), "from 1024 to 65535", fixed = TRUE)
  # Not closed, or not known: the search as before
  closed <- FALSE
  expect_error(ravemanager:::choose_session_port("8123"), "every process was searched", fixed = TRUE)
})

test_that("choose_session_port() takes a random free port from httpuv for an empty port, in a child R", {
  skip_on_cran()
  skip_if_not_installed("processx")
  skip_if_not_installed("httpuv")
  code <- paste0(
    child_package_code(), "; ",
    "ports <- c(ns$choose_session_port('', '127.0.0.1'), ns$choose_session_port('0', '0.0.0.0'), ",
    "ns$choose_session_port(NA)); cat(class(ports), ports)"
  )
  child <- asNamespace("processx")$run(
    ravemanager:::rscript_program(), c("--no-init-file", "-e", code), error_on_status = FALSE,
    env = c("current", R_LIBS = r_libs_text()), timeout = 120
  )
  expect_identical(child$status, 0L, info = child$stderr)
  words <- strsplit(trimws(child$stdout), " ", fixed = TRUE)[[1]]
  expect_identical(words[[1]], "integer")
  ports <- as.integer(words[-1])
  expect_length(ports, 3L)
  expect_true(all(ports >= 1024L & ports <= 65535L))
})

test_that("choose_session_port() names the program that listens on a port", {
  skip_on_cran()
  skip_if_no_processes()
  port <- free_port()
  pid <- spawn_marked_r(http_server_code(port))
  on.exit(kill_process_group(pid), add = TRUE)
  expect_true(js_wait_for(function() !is.null(ravemanager:::port_owner(port)), 10))
  expect_error(
    ravemanager:::choose_session_port(as.character(port)),
    sprintf(
      "^Port %d is in use by .+ \\(process %d\\)\\. Choose another port, or leave it empty for a random free one\\.$",
      port, pid
    )
  )
})

test_that("write_session_record() writes server.dcf with the old fields in their order, Job last, Finished once it has ended", {
  paths <- js_paths()
  id <- "session-261216-143005-EST-AB12"
  job <- "job-261216-143005-AB12"
  given <- c(
    Job = job, Command = "rave start --session x", Status = "starting", Pid = "101", Host = "0.0.0.0",
    Port = "8123", Started = "2026-12-16T14:30:05-05:00", Build = "2026.12.1", RVersion = "4.6.0",
    Updated = "", Profile = "/p q.dcf", SessionPath = "/sessions/x", Finished = "stale"
  )
  ravemanager:::write_session_record(paths, id, given)
  expect_identical(js_server(paths, id), c(
    SessionId = id, Status = "starting", Pid = "101", Host = "0.0.0.0", Port = "8123",
    Started = "2026-12-16T14:30:05-05:00", Build = "2026.12.1", RVersion = "4.6.0", Updated = "",
    Profile = "/p q.dcf", Command = "rave start --session x", SessionPath = "/sessions/x", Job = job
  ))
  given[["Status"]] <- "running"
  ravemanager:::write_session_record(paths, id, c(given, URL = "http://127.0.0.1:8123/"))
  server <- js_server(paths, id)
  expect_identical(names(server), c(
    "SessionId", "Status", "Pid", "Host", "Port", "URL", "Started", "Build", "RVersion", "Updated", "Profile",
    "Command", "SessionPath", "Job"
  ))
  expect_identical(server[["URL"]], "http://127.0.0.1:8123/")
  # Ended: Finished is the time it was written, before Job
  given[["Status"]] <- "failed"
  before <- Sys.time()
  ravemanager:::write_session_record(paths, id, c(given, ExitStatus = "3"))
  server <- js_server(paths, id)
  expect_identical(names(server), c(
    "SessionId", "Status", "Pid", "Host", "Port", "Started", "Build", "RVersion", "Updated", "Profile",
    "Command", "SessionPath", "ExitStatus", "Finished", "Job"
  ))
  expect_identical(server[["ExitStatus"]], "3")
  finished <- as.numeric(ravemanager:::parse_iso_time(server[["Finished"]]))
  expect_true(finished >= floor(as.numeric(before)) && finished <= as.numeric(Sys.time()))
})

# ---- The check ---------------------------------------------------------------

test_that("the check of a new session: no words, the address, the command it runs and its profile", {
  base <- cli_test_home()
  paths <- js_paths(base)
  profile <- js_profile(file.path(base, "apps rave"))
  chosen <- list()
  testthat::local_mocked_bindings(choose_session_port = function(port, host = "127.0.0.1") {
    chosen[[length(chosen) + 1L]] <<- list(port = port, host = host)
    8123L
  })
  check <- function(..., words = character(), ctx = js_ctx(paths, profile)) {
    ravemanager:::job_check("rave_session", words, c(type = "rave_session", ...), ctx)
  }
  expect_identical(check(), list(
    words = character(), title = "RAVE session",
    fields = c(Host = "127.0.0.1", Port = "8123", Command = "rave start --host 127.0.0.1 --port 8123 --no-browser"),
    profile = profile, job = "", running = NULL
  ))
  expect_identical(chosen, list(list(port = "", host = "127.0.0.1")))
  checked <- check(host = "0.0.0.0", port = "9000", open = "true", owner = "bob", client = "10.0.0.2",
                   wait = "true", json = "true")
  expect_identical(checked$fields, c(
    Host = "0.0.0.0", Port = "8123", Command = "rave start --host 0.0.0.0 --port 8123 --no-browser"
  ))
  expect_identical(chosen[[2]], list(port = "9000", host = "0.0.0.0"))
  # An empty --host is no host
  expect_identical(check(host = "")$fields[["Host"]], "127.0.0.1")
  expect_error(check(words = "now"), "rave job start: --type=rave_session takes no arguments.", fixed = TRUE)
  expect_error(check(method = "native"), "rave: unknown option --method for job start.", fixed = TRUE)
  # Without --profile: the one `rave` uses
  asNamespace("withr")$local_envvar(RAVE_PKG_PROFILE = profile, RAVE_PROFILE_PATH = NA, RAVE_PROFILE_STRICT = NA)
  expect_identical(check(ctx = js_ctx(paths))$profile, profile)
  # The port's own refusals stop the check
  testthat::local_mocked_bindings(choose_session_port = function(port, host = "127.0.0.1") stop("Port refused."))
  expect_error(check(port = "80"), "Port refused.", fixed = TRUE)
})

test_that("--from-comment takes a comment that has settings, records it and its module, and never goes with --session", {
  skip_if_not_installed("jsonlite")
  base <- cli_test_home()
  paths <- js_paths(base)
  profile <- js_profile(file.path(base, "apps rave"))
  testthat::local_mocked_bindings(choose_session_port = function(port, host = "127.0.0.1") 8123L)
  check <- function(..., type = "rave_session") {
    ravemanager:::job_check(type, character(), c(type = type, ...), js_ctx(paths, profile))
  }
  comments <- file.path(base, "comments folder")
  folder <- make_test_comment(comments)
  expect_identical(check("from-comment" = folder)$fields, c(
    Host = "127.0.0.1", Port = "8123", Command = "rave start --host 127.0.0.1 --port 8123 --no-browser",
    FromComment = true_path(folder), CommentModule = "power_explorer"
  ))
  expect_error(
    check("from-comment" = folder, session = "session-261222-103441-EST-S6BX"),
    "rave job start: --from-comment starts a new session, so it cannot go with --session.", fixed = TRUE
  )
  expect_error(check("from-comment" = dirname(folder)), "is not a comment's folder.", fixed = TRUE)
  expect_error(check("from-comment" = ""), "is not a comment's folder.", fixed = TRUE)
  bare <- make_test_comment(comments, id = "comment-261222T103500-7qju", settings = NULL)
  expect_error(check("from-comment" = bare),
               "comment-261222T103500-7qju has no saved pipeline settings, so it cannot be reproduced.", fixed = TRUE)
  odd <- make_test_comment(comments, id = "comment-261222T103500-odd1", module = "../x")
  expect_error(check("from-comment" = odd),
               "comment-261222T103500-odd1 does not say which module it was made in, so it cannot be reproduced.",
               fixed = TRUE)
  # only a session job takes it
  expect_error(check("from-comment" = folder, type = "update"),
               "rave: unknown option --from-comment for job start.", fixed = TRUE)
})

test_that("log_last_output() gives the last line a logged command printed", {
  log <- tempfile("start-", fileext = ".log")
  on.exit(unlink(log), add = TRUE)
  expect_identical(ravemanager:::log_last_output(log), "")
  writeLines(c(
    "# command: rave session new", "# pid: 1", "session-261222-103441-EST-S6BX",
    "# finished 2026-12-23T10:00:00-05:00, exit status 0, 1 s",
    "# command: rave comment apply x", "# profile: installer", "# account: alice", "# build: 2026.12.1",
    "# pid: 2", "# started: 2026-12-23T10:00:01-05:00", "Loading", "  comment-1 has no saved pipeline settings.  ",
    "", "# finished 2026-12-23T10:00:02-05:00, exit status 1, 1 s"
  ), log)
  expect_identical(ravemanager:::log_last_output(log), "comment-1 has no saved pipeline settings.")
  # a command that printed nothing
  writeLines(c("# command: rave comment apply x", "# started: now",
               "# finished 2026-12-23T10:00:02-05:00, exit status 1, 1 s"), log)
  expect_identical(ravemanager:::log_last_output(log), "")
})

test_that("a profile with problems is refused with them, and no job is made", {
  base <- cli_test_home()
  paths <- js_paths(base)
  root <- file.path(base, "apps rave")
  fields <- ravemanager:::read_dcf_record(js_profile(root))
  fields <- fields[names(fields) != "paths/library"]
  fields[["build/root"]] <- file.path(root, "gone")
  dir.create(paths$profiles, recursive = TRUE)
  broken <- file.path(paths$profiles, "broken.dcf")
  ravemanager:::write_state_dcf(broken, fields)
  asNamespace("withr")$local_envvar(RAVE_PKG_PROFILE = NA, RAVE_PROFILE_PATH = NA, RAVE_PROFILE_STRICT = NA)
  r <- js_cli(c("job", "start", "--type=rave_session", "--wait", paste0("--profile=", broken)), paths)
  expect_identical(r, list(status = 1L, out = character(), messages = paste(c(
    "broken (User) has problems, so RAVE cannot start with it:",
    sprintf("build/root %s has no BUILD file", file.path(root, "gone")),
    "paths/library is missing; a profile for the RAVE installer must name its library"
  ), collapse = "\n")))
  gone <- file.path(root, "gone.dcf")
  r <- js_cli(c("job", "start", "--type=rave_session", paste0("--profile=", gone)), paths)
  expect_identical(r, list(
    status = 1L, out = character(),
    messages = "gone (not listed) has problems, so RAVE cannot start with it:\nprofile not found"
  ))
  # Words, and a port it refuses
  r <- js_cli(c("job", "start", "--type=rave_session", "now", paste0("--profile=", broken)), paths)
  expect_identical(r$messages, "rave job start: --type=rave_session takes no arguments.")
  expect_identical(ravemanager:::job_list_ids(paths), character())
})

test_that("a profile whose R data folder has no pipelines is refused, with how to get them, and no job is made", {
  base <- cli_test_home()
  paths <- js_paths(base)
  root <- file.path(base, "apps rave")
  fields <- ravemanager:::read_dcf_record(js_profile(root))
  # a data folder of its own that Update RAVE has not filled yet
  own_data <- file.path(base, "own data")
  fields[["paths/r_user_data"]] <- own_data
  dir.create(paths$profiles, recursive = TRUE)
  fresh <- file.path(paths$profiles, "fresh.dcf")
  ravemanager:::write_state_dcf(fresh, fields)
  asNamespace("withr")$local_envvar(
    RAVE_PKG_PROFILE = NA, RAVE_PROFILE_PATH = NA, RAVE_PROFILE_STRICT = NA,
    R_USER_DATA_DIR = NA, RAVE_PROFILE_R_USER_DATA_DIR = NA
  )
  expect_identical(ravemanager:::validate_profile_file(fresh), character())
  r <- js_cli(c("job", "start", "--type=rave_session", "--wait", paste0("--profile=", fresh)), paths)
  expect_identical(r$status, 1L)
  expect_identical(r$out, character())
  expect_identical(r$messages, paste(
    sprintf("fresh (User) has no RAVE pipelines in its R data folder, %s, so RAVE cannot start with it.",
            gsub("/+", "/", own_data)),
    "Choose it on the Profile page and run Update RAVE, which installs them."
  ))
  expect_identical(ravemanager:::job_list_ids(paths), character())
  # nothing was made by checking
  expect_false(dir.exists(own_data))

  # With the pipelines there, the check passes. The port is given by a
  # stand-in: httpuv's randomPort() is never called in this R
  # (session_random_port() says why)
  dir.create(file.path(own_data, "R", "raveio", "rave-pipelines"), recursive = TRUE)
  ctx <- js_ctx(paths, fresh)
  testthat::local_mocked_bindings(choose_session_port = function(port, host = "127.0.0.1") 8123L)
  checked <- ravemanager:::session_job_check(character(), c(port = "0"), ctx)
  expect_null(checked$running)
})

test_that("--session uses the profile the session was started with when it is listed and keeps its sessions there, and its last address", {
  paths <- js_paths()
  p <- js_two_profiles(paths)
  ids <- c(one = "session-261216-150000-EST-ONE1", gone = "session-261216-150100-EST-GONE",
           two = "session-261216-150200-EST-TWO2", other = "session-261216-150300-EST-OTHR")
  old <- Sys.time() - 86400
  session_job <- function(id, folder, profile, ...) {
    ravemanager:::job_create("rave_session", fields = c(
      Title = "RAVE session", Profile = profile, SessionId = id, SessionPath = file.path(folder, id),
      Pid = "999999", ...
    ), paths = paths, time = old)
  }
  # Started by a job with the installer's profile, on every interface
  job_one <- session_job(ids[["one"]], p$folder_one, true_path(p$one), Host = "0.0.0.0", Port = "8123")
  path_one <- js_session(paths, p$folder_one, ids[["one"]], c(
    Status = "stopped", Pid = "999999", Host = "0.0.0.0", Port = "8123", Profile = true_path(p$one),
    SessionPath = file.path(p$folder_one, ids[["one"]]), Job = job_one
  ))
  # Its job's profile is not listed any more: the installer's, which keeps
  # its sessions elsewhere
  job_gone <- session_job(ids[["gone"]], p$folder_two, "/gone/p.dcf")
  js_session(paths, p$folder_two, ids[["gone"]], c(Status = "stopped", Port = "80", Job = job_gone))
  # No job: server.dcf names its profile, the account's own
  path_two <- js_session(paths, p$folder_two, ids[["two"]], c(Status = "failed", Profile = p$two))
  # No job, and server.dcf names a profile that keeps its sessions elsewhere
  js_session(paths, p$folder_two, ids[["other"]], c(Status = "stopped", Profile = true_path(p$one)))

  chosen <- list()
  testthat::local_mocked_bindings(choose_session_port = function(port, host = "127.0.0.1") {
    chosen[[length(chosen) + 1L]] <<- list(port = port, host = host)
    9999L
  })
  check <- function(id, ..., profile = "") {
    ravemanager:::job_check("rave_session", character(), c(type = "rave_session", session = id, ...),
                            js_ctx(paths, profile))
  }
  resolved <- function(path) ravemanager:::resolve_missing_path(path)

  checked <- check(ids[["one"]])
  expect_identical(checked, list(
    words = character(), title = "RAVE session",
    fields = c(
      Host = "0.0.0.0", Port = "9999",
      Command = sprintf("rave start --session %s --host 0.0.0.0 --port 9999 --no-browser", ids[["one"]]),
      SessionId = ids[["one"]], SessionPath = resolved(path_one)
    ),
    profile = true_path(p$one), job = job_one, running = NULL
  ))
  expect_identical(chosen, list(list(port = "8123", host = "0.0.0.0")))
  # --host and --port come first
  checked <- check(ids[["one"]], host = "127.0.0.1", port = "9000")
  expect_identical(checked$fields[["Host"]], "127.0.0.1")
  expect_identical(chosen[[2]], list(port = "9000", host = "127.0.0.1"))
  # server.dcf's profile, when no job owns it; a last port below 1024 is not
  # taken, and no host recorded is 127.0.0.1
  checked <- check(ids[["two"]])
  expect_identical(checked[c("profile", "job")], list(profile = p$two, job = ""))
  expect_identical(checked$fields[c("Host", "SessionId", "SessionPath")],
                   c(Host = "127.0.0.1", SessionId = ids[["two"]], SessionPath = resolved(path_two)))
  expect_identical(chosen[[3]], list(port = "", host = "127.0.0.1"))

  # A profile that keeps its sessions elsewhere, naming those that do
  elsewhere <- function(label, id, here) {
    sprintf("%s keeps its sessions in another folder, so it cannot start %s. These profiles keep them there: %s.",
            label, id, here)
  }
  expect_error(check(ids[["one"]], profile = p$two), elsewhere("two (User)", ids[["one"]], "default (Application)"),
               fixed = TRUE)
  expect_error(check(ids[["gone"]]), elsewhere("default (Application)", ids[["gone"]], "two (User)"), fixed = TRUE)
  expect_error(check(ids[["other"]]), elsewhere("default (Application)", ids[["other"]], "two (User)"), fixed = TRUE)
  expect_length(chosen, 3L)
})

test_that("--session refuses a starting session, and a profile that keeps its sessions elsewhere, naming those that do", {
  paths <- js_paths()
  p <- js_two_profiles(paths)
  ids <- c(start = "session-261216-160000-EST-STRT", restarted = "session-261216-160100-EST-RSTD",
           stop = "session-261216-160200-EST-STOP", third = "session-261216-160300-EST-THRD",
           one = "session-261216-160400-EST-ONE1")
  testthat::local_mocked_bindings(choose_session_port = function(port, host = "127.0.0.1") 9999L)
  check <- function(id, ..., profile = "") {
    ravemanager:::job_check("rave_session", character(), c(type = "rave_session", session = id, ...),
                            js_ctx(paths, profile))
  }
  old <- Sys.time() - 86400

  # A job whose runner is not recorded yet starts its session: the session's
  # record still names a job that is gone, and the new one has its id
  js_session(paths, p$folder_one, ids[["start"]], c(Status = "stopped", Port = "8123",
                                                    Job = "job-261216-100000-GONE"))
  young <- ravemanager:::job_create("rave_session", fields = c(SessionId = ids[["start"]], Host = "127.0.0.1",
                                                               Port = "9001"), paths = paths)
  expect_error(check(ids[["start"]]), sprintf("%s is starting.", ids[["start"]]), fixed = TRUE)
  listed <- ravemanager:::session_list_all(paths, ravemanager:::list_profiles(personal_dir = paths$profiles))
  row <- listed[listed$id == ids[["start"]], , drop = FALSE]
  expect_identical(as.list(row[c("status", "port", "job")]), list(status = "starting", port = 9001L, job = young))
  expect_identical(
    ravemanager:::session_delete(ids[["start"]], paths)$text,
    sprintf("%s is starting: stop it before you delete it.", ids[["start"]])
  )
  # A job made a day ago and restarted now (RestartedAt) starts it too
  js_session(paths, p$folder_one, ids[["restarted"]], c(Status = "stopped"))
  restarted <- ravemanager:::job_create("rave_session", fields = c(
    SessionId = ids[["restarted"]], RestartedAt = sprintf("%.6f", as.numeric(Sys.time()))
  ), paths = paths, time = old)
  expect_error(check(ids[["restarted"]]), sprintf("%s is starting.", ids[["restarted"]]), fixed = TRUE)
  # One whose job is stopping
  js_session(paths, p$folder_one, ids[["stop"]], c(Status = "stopped"))
  ravemanager:::job_create("rave_session", fields = c(SessionId = ids[["stop"]], StopRequested = "2026-12-16T16:02:00-05:00"),
                           paths = paths)
  expect_error(check(ids[["stop"]]), sprintf("%s is stopping.", ids[["stop"]]), fixed = TRUE)
  # The record of a job that is gone still names it when no job has the id
  unlink(ravemanager:::job_dir(young, paths), recursive = TRUE)
  listed <- ravemanager:::session_list_all(paths, ravemanager:::list_profiles(personal_dir = paths$profiles))
  expect_identical(listed$job[listed$id == ids[["start"]]], "job-261216-100000-GONE")

  # Profiles: --profile keeps its sessions elsewhere, naming those that do;
  # none keeps them where the session is
  js_session(paths, p$folder_one, ids[["one"]], c(Status = "stopped"))
  expect_error(
    check(ids[["one"]], profile = p$two),
    sprintf(paste(
      "two (User) keeps its sessions in another folder, so it cannot start %s.",
      "These profiles keep them there: default (Application)."
    ), ids[["one"]]),
    fixed = TRUE
  )
  third <- file.path(p$base, "third")
  js_session(paths, third, ids[["third"]], c(Status = "stopped", SessionPath = file.path(third, ids[["third"]])))
  expect_error(
    check(ids[["third"]]),
    sprintf("No profile keeps its sessions in %s, so %s cannot start.",
            ravemanager:::resolve_missing_path(third), ids[["third"]]),
    fixed = TRUE
  )
  # A profile with problems is refused for them first
  expect_error(check(ids[["third"]], profile = file.path(p$base, "missing.dcf")),
               "missing (not listed) has problems, so RAVE cannot start with it:\nprofile not found", fixed = TRUE)
  # Not a session, or not one listed
  for (id in c("../x", "session-261216-170000-EST-NONE", "true", "")) {
    expect_error(check(id), paste("rave job start: no session", id), fixed = TRUE)
  }
  # Through the command: a message, status 1, and no job is made
  before <- ravemanager:::job_list_ids(paths)
  r <- js_cli(c("job", "start", "--type=rave_session", paste0("--session=", ids[["stop"]])), paths)
  expect_identical(r, list(status = 1L, out = character(), messages = sprintf("%s is stopping.", ids[["stop"]])))
  expect_identical(ravemanager:::job_list_ids(paths), before)
})

# ---- Restarts, and the status of a restarted job ------------------------------

test_that("a restarted job reads starting for 30 s from RestartedAt, even when it was made a day ago, then failed", {
  paths <- js_paths()
  none <- js_table()
  made <- as.POSIXct("2026-12-15 14:30:05") + 0.25
  restarted <- made + 86400
  record <- function(type, ..., at = restarted) {
    c(Job = "job-261215-143005-AB12", Type = type, Created = ravemanager:::iso_time(made),
      CreatedAt = sprintf("%.6f", as.numeric(made)), RestartedAt = sprintf("%.6f", as.numeric(at)), ...)
  }
  status_at <- function(record, seconds) {
    ravemanager:::job_status(record, none, paths, now = restarted + seconds)
  }
  is_status <- function(value, expected, why = "") {
    expect_identical(as.character(value), expected)
    expect_identical(attr(value, "why"), why)
  }
  asked <- "2026-12-16T14:30:06-05:00"
  for (seconds in c(0, 5, 29.5)) {
    is_status(status_at(record("rave_session"), seconds), "starting")
  }
  is_status(status_at(record("rave_session", StopRequested = asked), 5), "stopping")
  is_status(status_at(record("install"), 5), "queued")
  for (seconds in c(30, 31)) {
    is_status(status_at(record("rave_session"), seconds), "failed", "its runner did not start")
  }
  is_status(status_at(record("rave_session", StopRequested = asked), 31), "stopped")
  # The later of the two counts: a RestartedAt before CreatedAt, or one that
  # cannot be read, leaves CreatedAt's
  is_status(status_at(record("rave_session", at = made - 100), -86400 + 5), "starting")
  is_status(status_at(record("rave_session", at = made - 100), 5), "failed", "its runner did not start")
  bad <- record("rave_session")
  bad[["RestartedAt"]] <- "soon"
  is_status(ravemanager:::job_status(bad, none, paths, now = made + 5), "starting")
  # An Error with nothing started still fails at once
  is_status(status_at(record("rave_session", Error = "its runner could not start: gone"), 5), "failed")
})

test_that("--session of a stopped session restarts the job that owns it: one update clears its last start, then a new runner", {
  base <- cli_test_home()
  paths <- js_paths(base)
  p <- js_two_profiles(paths)
  id <- "session-261216-150000-EST-AB12"
  made <- Sys.time() - 86400
  path <- file.path(p$folder_one, id)
  job <- ravemanager:::job_create("rave_session", fields = c(
    Title = "RAVE session", Owner = "bob", Client = "10.0.0.2", Profile = true_path(p$one),
    Command = sprintf("rave start --session %s --host 0.0.0.0 --port 8123 --no-browser", id), Open = "yes",
    StartLog = "/jobs/x/start.log", SessionId = id, SessionPath = path, Host = "0.0.0.0", Port = "8123",
    RunnerPid = "101", Pid = "999999", Started = "2026-12-15T14:30:06-05:00", Log = "/logs/console.log",
    URL = "http://127.0.0.1:8123/", Message = "It ran.", Warnings = "It warned.", Error = "port 8123 did not answer",
    ExitStatus = "1", Finished = "2026-12-15T15:00:00-05:00", StopRequested = "2026-12-15T15:00:00-05:00",
    StoppedBy = "you"
  ), paths = paths, time = made)
  js_session(paths, p$folder_one, id, c(Status = "stopped", Pid = "999999", Host = "0.0.0.0", Port = "8123",
                                        Profile = true_path(p$one), SessionPath = path, Job = job))
  before <- ravemanager:::job_read(job, paths)
  chosen <- list()
  spawned <- list()
  testthat::local_mocked_bindings(
    choose_session_port = function(port, host = "127.0.0.1") {
      chosen[[length(chosen) + 1L]] <<- list(port = port, host = host)
      as.integer(port)
    },
    job_spawn_runner = function(job, root, script, paths = rave_paths()) {
      spawned[[length(spawned) + 1L]] <<- list(job = job, root = root, script = script,
                                               record = ravemanager:::job_read(job, paths))
      4242L
    }
  )
  started <- Sys.time()
  r <- js_cli(c("job", "start", "--type=rave_session", paste0("--session=", id), "--owner=carol",
                "--client=10.9.9.9"), paths, root = "/apps rave", script = "/apps rave/r4.6/bin/rave")
  expect_identical(r, list(status = 0L, out = job, messages = character()))
  expect_identical(chosen, list(list(port = "8123", host = "0.0.0.0")))
  expect_identical(ravemanager:::job_list_ids(paths), job)
  # At the spawn: the last start's fields are gone, RestartedAt is set, and
  # the rest is kept, Owner and Client among them
  expect_length(spawned, 1L)
  at_spawn <- spawned[[1]]$record
  cleared <- c("RunnerPid", "Pid", "Started", "URL", "StopRequested", "StoppedBy", "Error", "ExitStatus",
               "Finished", "Message", "Warnings")
  expect_false(any(cleared %in% names(at_spawn)))
  kept <- c("Job", "Type", "Created", "CreatedAt", "Title", "Owner", "Client", "Profile", "Command", "StartLog",
            "SessionId", "SessionPath", "Host", "Port", "Log")
  expect_identical(at_spawn[kept], before[kept])
  expect_identical(at_spawn[["Open"]], "no")
  restarted_at <- as.numeric(at_spawn[["RestartedAt"]])
  expect_true(restarted_at >= as.numeric(started) && restarted_at <= as.numeric(Sys.time()))
  expect_match(at_spawn[["RestartedAt"]], "^[0-9]+[.][0-9]{6}$")
  expect_identical(spawned[[1]][c("job", "root", "script")],
                   list(job = job, root = "/apps rave", script = "/apps rave/r4.6/bin/rave"))
  # Then RunnerPid
  expect_identical(ravemanager:::job_read(job, paths), c(at_spawn, RunnerPid = "4242"))

  # A runner that cannot start fails the job at once, its Error recorded first.
  # The job reads failed now (the runner of pid 4242 never ran), so it may
  # start again.
  expect_identical(as.character(ravemanager:::job_status(ravemanager:::job_read(job, paths), js_table(), paths)),
                   "failed")
  testthat::local_mocked_bindings(job_spawn_runner = function(job, root, script, paths = rave_paths()) {
    stop("Rscript is gone")
  })
  r <- js_cli(c("job", "start", "--type=rave_session", paste0("--session=", id), "--open"), paths)
  expect_identical(r, list(status = 1L, out = character(), messages = sprintf(
    "rave job start: %s failed: its runner could not start: Rscript is gone", job
  )))
  record <- ravemanager:::job_read(job, paths)
  expect_identical(record[["Error"]], "its runner could not start: Rscript is gone")
  expect_identical(record[["Open"]], "yes")
  expect_false("RunnerPid" %in% names(record))
  expect_identical(as.character(ravemanager:::job_status(record, js_table(), paths)), "failed")
  expect_identical(ravemanager:::job_list_ids(paths), job)
})

test_that("--session holds the session's lock from its check to the record that makes it starting, and every exit lets it go; a new session takes none", {
  base <- cli_test_home()
  paths <- js_paths(base)
  p <- js_two_profiles(paths)
  id <- "session-261216-150000-EST-LOCK"
  path <- file.path(p$folder_one, id)
  lock <- ravemanager:::session_start_lock(id, paths)
  expect_identical(lock, file.path(paths$jobs, paste0(".session-", id)))
  # No lock for what cannot be a session's id (the check refuses it)
  for (bad in list("", "true", "../x", "session-261216-150000-a/b-LOCK", NA, character())) {
    expect_identical(ravemanager:::session_start_lock(bad, paths), "")
  }
  # The session locks held at each step, as their folders in the jobs folder
  mine <- paste0(".session-", id, ".lock")
  locks <- function() list.files(paths$jobs, pattern = "^[.]session-.+[.]lock$", all.files = TRUE)
  seen <- list()
  note <- function(what) seen[[what]] <<- c(seen[[what]], paste(locks(), collapse = " "))
  real <- list(list = ravemanager:::session_list_all, create = ravemanager:::job_create,
               update = ravemanager:::job_update)
  spawn <- function() 4242L
  testthat::local_mocked_bindings(
    session_list_all = function(...) {
      note("list")
      real$list(...)
    },
    job_create = function(...) {
      note("create")
      real$create(...)
    },
    job_update = function(job, fields, ...) {
      if ("RestartedAt" %in% names(fields)) {
        note("restart")
      }
      real$update(job, fields, ...)
    },
    choose_session_port = function(port, host = "127.0.0.1") 8123L,
    job_spawn_runner = function(job, root, script, paths = rave_paths()) spawn()
  )
  start <- function(...) js_cli(c("job", "start", "--type=rave_session", ...), paths)

  # A stopped session that no job owns: the check, and the new job with its
  # SessionId, under the lock
  js_session(paths, p$folder_one, id, c(Status = "stopped", Host = "127.0.0.1", Port = "8123", SessionPath = path))
  r <- start(paste0("--session=", id))
  expect_identical(r$status, 0L)
  job <- r$out
  expect_identical(ravemanager:::job_read(job, paths)[["SessionId"]], id)
  expect_identical(unique(seen$list), mine)
  expect_identical(seen$create, mine)
  expect_length(locks(), 0L)

  # Its job now owns it, and reads failed (the runner of pid 4242 never ran):
  # the check, and the update with RestartedAt, under the lock
  expect_identical(as.character(ravemanager:::job_status(ravemanager:::job_read(job, paths), js_table(), paths)),
                   "failed")
  seen <- list()
  r <- start(paste0("--session=", id))
  expect_identical(r, list(status = 0L, out = job, messages = character()))
  expect_identical(unique(seen$list), mine)
  expect_identical(seen$restart, mine)
  expect_null(seen$create)
  expect_length(locks(), 0L)

  # Every exit lets it go: a refusal (no runner pid yet: it reads starting)
  ravemanager:::job_update(job, c(RunnerPid = ""), paths)
  r <- start(paste0("--session=", id))
  expect_identical(r, list(status = 1L, out = character(), messages = sprintf("%s is starting.", id)))
  expect_length(locks(), 0L)
  # a profile with problems
  ravemanager:::job_update(job, c(Error = "its runner did not start"), paths)
  r <- start(paste0("--session=", id), paste0("--profile=", file.path(p$base, "missing.dcf")))
  expect_identical(r$status, 1L)
  expect_match(r$messages, "has problems, so RAVE cannot start with it:", fixed = TRUE)
  expect_length(locks(), 0L)
  # a runner that cannot start, after the record was written
  spawn <- function() stop("Rscript is gone")
  r <- start(paste0("--session=", id))
  expect_identical(r, list(status = 1L, out = character(), messages = sprintf(
    "rave job start: %s failed: its runner could not start: Rscript is gone", job
  )))
  expect_length(locks(), 0L)

  # A new session takes no lock
  spawn <- function() 4243L
  seen <- list()
  r <- start("--port=8124")
  expect_identical(r$status, 0L)
  expect_null(seen$list)
  expect_identical(seen$create, "")
  expect_length(locks(), 0L)
})

test_that("a second --session start waits for the lock of the first, then finds the session starting and is refused", {
  skip_on_cran()
  skip_if_no_processes()
  skip_if_not_installed("processx")
  base <- cli_test_home()
  home <- file.path(base, "home with space")
  paths <- js_paths(base)
  p <- js_two_profiles(paths)
  withr <- asNamespace("withr")
  withr$defer(js_kill(paths))
  id <- "session-261216-150000-EST-WAIT"
  path <- file.path(p$folder_one, id)
  port <- as.character(free_port())
  # A stopped session whose job failed a day ago: it may start again
  job <- ravemanager:::job_create("rave_session", fields = c(
    Title = "RAVE session", Owner = "bob", Profile = true_path(p$one), SessionId = id, SessionPath = path,
    Host = "127.0.0.1", Port = port, Error = "its runner did not start"
  ), paths = paths, time = Sys.time() - 86400)
  js_session(paths, p$folder_one, id, c(Status = "stopped", Host = "127.0.0.1", Port = port, SessionPath = path,
                                        Job = job))
  before <- ravemanager:::job_read(job, paths)
  expect_identical(as.character(ravemanager:::job_status(before, paths = paths)), "failed")
  # The second start, `rave job start --type=rave_session --session=<id>` in
  # a child R, which says when it is about to run
  ready <- file.path(base, "ready")
  code <- paste0(
    child_package_code(), "; ",
    sprintf("writeLines('ready', %s); ", deparse(ready)),
    sprintf("status <- ns$cli_command(c('job', 'start', '--type=rave_session', '--session=%s'), ", id),
    sprintf("'/apps rave', '/apps rave/bin/rave', paths = ns$rave_paths(home = %s)); ", deparse(home)),
    "quit(save = 'no', status = status)"
  )
  child <- NULL
  withr$defer(if (!is.null(child) && child$is_alive()) kill_process_group(child$get_pid()))
  # The first start: this R holds the session's lock (the path the test above
  # checks), and writes the record that makes the session starting
  # (job_restart()'s update) before it lets the lock go
  ravemanager:::with_file_lock(file.path(paths$jobs, paste0(".session-", id)), {
    child <- asNamespace("processx")$process$new(
      ravemanager:::rscript_program(), c("--no-init-file", "-e", code),
      env = c("current", home_vars(home), R_LIBS = r_libs_text()), stdout = "|", stderr = "|"
    )
    expect_true(js_wait_for(function() file.exists(ready), 60))
    # The second start waits for the lock: 2 s on, it still runs and has
    # changed nothing
    Sys.sleep(2)
    expect_true(child$is_alive())
    expect_identical(ravemanager:::job_read(job, paths), before)
    ravemanager:::job_update(job, c(Error = "", RestartedAt = sprintf("%.6f", as.numeric(Sys.time()))), paths)
  })
  # Then it checks, finds the session starting, and is refused
  expect_true(js_wait_for(function() !child$is_alive(), 30))
  expect_identical(child$get_exit_status(), 1L)
  expect_identical(child$read_all_output(), "")
  err <- strsplit(child$read_all_error(), "\r?\n")[[1]]
  expect_identical(err[length(err)], sprintf("%s is starting.", id))
  record <- ravemanager:::job_read(job, paths)
  expect_false(any(c("RunnerPid", "Error") %in% names(record)))
  expect_identical(ravemanager:::job_list_ids(paths), job)
  expect_length(list.files(paths$jobs, pattern = "[.]lock$", all.files = TRUE), 0L)
})

test_that("job_runner_main() runs a rave_session job's steps with job_run_session()", {
  paths <- js_paths()
  job <- ravemanager:::job_create("rave_session", fields = c(Profile = "/p.dcf", Host = "127.0.0.1", Port = "8123"),
                                  paths = paths)
  seen <- NULL
  testthat::local_mocked_bindings(
    job_preload = function(packages = character()) invisible(),
    job_run_command = function(...) stop("not a command job"),
    job_run_session = function(job, record, script, paths = rave_paths(), ...) {
      seen <<- list(job = job, record = record, script = script, paths = paths)
    }
  )
  ravemanager:::job_runner_main(job, "/apps rave", "/apps rave/bin/rave", paths)
  expect_identical(seen, list(job = job, record = ravemanager:::job_read(job, paths), script = "/apps rave/bin/rave",
                              paths = paths))
  expect_false("Error" %in% names(ravemanager:::job_read(job, paths)))
})

test_that("job_run_session() spawns nothing once a stop was asked before it began", {
  paths <- js_paths()
  id <- "session-261216-150000-EST-AB12"
  job <- ravemanager:::job_create("rave_session", fields = c(
    Profile = "/p.dcf", Host = "127.0.0.1", Port = "8123", SessionId = id, SessionPath = "/sessions/x",
    StopRequested = "2026-12-16T15:00:00-05:00"
  ), paths = paths)
  testthat::local_mocked_bindings(job_spawn_rave = function(...) stop("nothing may run"))
  expect_false(ravemanager:::job_run_session(job, ravemanager:::job_read(job, paths), "/apps rave/bin/rave", paths))
  record <- ravemanager:::job_read(job, paths)
  expect_false(any(c("Pid", "Error") %in% names(record)))
  expect_false(dir.exists(ravemanager:::session_log_dir(id, paths)))
})

# ---- Sessions that run ---------------------------------------------------------

test_that("--session of a running session prints where it runs and makes no job", {
  skip_on_cran()
  skip_if_no_processes()
  skip_if_not_installed("jsonlite")
  paths <- js_paths()
  p <- js_two_profiles(paths)
  id <- "session-261216-150000-EST-RUNS"
  port <- free_port()
  url <- sprintf("http://127.0.0.1:%d/", port)
  # A session that runs: the session marker and its id on its command line
  pid <- spawn_marked_r(http_server_code(port), marker = paste("rave-pkg-start:test --session", id))
  on.exit(kill_process_group(pid), add = TRUE)
  expect_true(js_wait_for(function() ravemanager:::port_answers(port), 10))
  path <- js_session(paths, p$folder_one, id, c(Status = "running", Pid = pid, Host = "127.0.0.1", Port = port,
                                                URL = url, SessionPath = file.path(p$folder_one, id)))
  fromJSON <- asNamespace("jsonlite")$fromJSON
  start <- function(...) js_cli(c("job", "start", "--type=rave_session", paste0("--session=", id), ...), paths)

  # No job owns it: the view of a record made from its row, whose job is null
  expect_identical(start(), list(status = 0L, out = sprintf("%s runs at %s", id, url), messages = character()))
  r <- start("--json")
  expect_identical(r$status, 0L)
  view <- fromJSON(r$out, simplifyVector = FALSE)
  expect_null(view$job)
  expect_identical(view[c("type", "status", "session_id", "session_path", "host", "port", "url", "pid")], list(
    type = "rave_session", status = "running", session_id = id,
    session_path = ravemanager:::resolve_missing_path(path), host = "127.0.0.1", port = port, url = url, pid = pid
  ))
  expect_identical(ravemanager:::job_list_ids(paths), character())

  # Its job owns it: that job's view
  job <- ravemanager:::job_create("rave_session", fields = c(
    Title = "RAVE session", Owner = "bob", SessionId = id, SessionPath = path, Host = "127.0.0.1",
    Port = port, Pid = pid, URL = url
  ), paths = paths, time = Sys.time() - 3600)
  server <- js_server(paths, id)
  ravemanager:::write_state_dcf(file.path(ravemanager:::session_log_dir(id, paths), "server.dcf"),
                                c(server, Job = job))
  view <- fromJSON(start("--json")$out, simplifyVector = FALSE)
  expect_identical(view[c("job", "owner", "status", "url")], list(job = job, owner = "bob", status = "running",
                                                                    url = url))

  # --open opens it in this R: the browser stub (a function), checked first
  opened <- character()
  asNamespace("withr")$local_options(browser = function(url) opened <<- c(opened, url))
  expect_true(is.function(getOption("browser")))
  utils::browseURL("http://stub.check/")
  expect_identical(opened, "http://stub.check/")
  expect_identical(start("--open"), list(status = 0L, out = sprintf("%s runs at %s", id, url),
                                         messages = character()))
  expect_identical(opened, c("http://stub.check/", url))
  expect_identical(ravemanager:::job_list_ids(paths), job)
})

test_that("a session job makes the id and runs start --new-session alone, and ends running with server.dcf, the URL and the success line", {
  fx <- js_fixture()
  js_check_browser_stubs(fx)
  port <- free_port()
  url <- sprintf("http://127.0.0.1:%d/", port)
  r <- js_start(fx, c(paste0("--port=", port), "--open"))
  expect_identical(r[c("status", "messages")], list(status = 0L, messages = character()))
  job <- r$out
  expect_match(job, ravemanager:::job_id_pattern)
  expect_identical(ravemanager:::job_wait(job, timeout = 60, paths = fx$paths, poll = 0.2),
                   list(status = 0L, line = paste(job, "runs at", url)))

  record <- ravemanager:::job_read(job, fx$paths)
  id <- record[["SessionId"]]
  expect_match(id, ravemanager:::session_id_pattern)
  log_dir <- ravemanager:::session_log_dir(id, fx$paths)
  profile <- true_path(fx$profile)
  command <- sprintf("rave start --session %s --host 127.0.0.1 --port %d --no-browser", id, port)
  expect_identical(record[c("Type", "Title", "Profile", "Open", "Host", "Port", "SessionId", "SessionPath", "Log",
                            "URL", "Message", "Command")], c(
    Type = "rave_session", Title = "RAVE session", Profile = profile, Open = "yes", Host = "127.0.0.1",
    Port = as.character(port), SessionId = id, SessionPath = file.path(fx$sessions, id),
    Log = file.path(log_dir, "console.log"), URL = url, Message = sprintf("%s runs at %s.", id, url),
    Command = command
  ))
  expect_false(any(c("Warnings", "Error") %in% names(record)))
  expect_true(dir.exists(record[["SessionPath"]]))
  # Its process is the session: the marker and the id on its command line
  table <- ravemanager:::process_command_table()
  expect_true(ravemanager:::job_process_alive(record[["Pid"]], ravemanager:::session_marker_prefix, table))
  expect_true(ravemanager:::job_process_alive(record[["Pid"]], id, table))
  expect_false(ravemanager:::job_process_alive(record[["RunnerPid"]], job, table))

  # server.dcf: the old fields, running, and the job
  server <- js_server(fx$paths, id)
  expect_identical(server, c(
    SessionId = id, Status = "running", Pid = record[["Pid"]], Host = "127.0.0.1", Port = as.character(port),
    URL = url, Started = record[["Started"]], Build = "2026.12.1",
    RVersion = paste(R.version$major, R.version$minor, sep = "."), Updated = "", Profile = profile,
    Command = command, SessionPath = record[["SessionPath"]], Job = job
  ))
  # The logs: no `rave session new` ran (it would write start.log), and the
  # session's `rave start` made the session (--new-session), which the
  # command for a later start leaves out
  expect_false(file.exists(record[["StartLog"]]))
  expect_identical(readLines(record[["Log"]])[[1]], paste0(
    "# command: rave --profile=", profile, " start --new-session --session ", id,
    " --host 127.0.0.1 --port ", port, " --no-browser"
  ))
  expect_identical(readLines(file.path(log_dir, "warnings.txt")), character())
  expect_false(file.exists(file.path(ravemanager:::job_dir(job, fx$paths), "session-id")))

  # --open: the runner opened it, with R_BROWSER's stub
  expect_true(js_wait_for(function() url %in% js_opened(fx$stub), 10))
  expect_identical(fx$opened$urls, character())
  # The job and the session list say it runs
  view <- ravemanager:::job_view(ravemanager:::job_read(job, fx$paths), paths = fx$paths)
  expect_identical(view[c("status", "url", "message")], list(status = "running", url = url,
                                                             message = sprintf("%s runs at %s.", id, url)))
  listed <- ravemanager:::session_list_all(fx$paths, ravemanager:::list_profiles(personal_dir = fx$paths$profiles))
  row <- listed[listed$id == id, , drop = FALSE]
  expect_identical(as.list(row[c("status", "port", "url", "job")]),
                   list(status = "running", port = as.integer(port), url = url, job = job))
})

test_that("a session made from a comment loads its settings once, before RAVE starts, opens at its module, and RAVE gets the job's owner", {
  skip_if_not_installed("jsonlite")
  fx <- js_fixture()
  js_check_browser_stubs(fx)
  folder <- true_path(make_test_comment(file.path(fx$base, "comments folder")))
  trace <- file.path(fx$base, "trace.txt")
  env_file <- file.path(fx$base, "env.txt")
  asNamespace("withr")$local_envvar(FAKE_RAVE_TRACE = trace, FAKE_RAVE_ENV_FILE = env_file)
  port <- free_port()
  url <- sprintf("http://127.0.0.1:%d/", port)
  job <- js_make_job(fx, c(port = as.character(port), "from-comment" = folder))
  ravemanager:::job_update(job, c(Open = "yes"), fx$paths)
  expect_true(js_run(fx, job))
  record <- ravemanager:::job_read(job, fx$paths)
  id <- record[["SessionId"]]
  applied <- sprintf("comment apply --session-path=%s %s", record[["SessionPath"]], folder)
  expect_identical(readLines(trace), applied)
  expect_identical(record[c("URL", "Message", "FromComment", "CommentModule")], c(
    URL = url, Message = sprintf("%s runs at %s?module=power_explorer.", id, url), FromComment = folder,
    CommentModule = "power_explorer"
  ))
  expect_false("Error" %in% names(record))
  # the session's own record keeps the plain address, and the browser got the module's
  expect_identical(js_server(fx$paths, id)[["URL"]], url)
  expect_identical(fx$opened$urls, paste0(url, "?module=power_explorer"))
  # RAVE was told who started the session: the job's Owner
  expect_identical(readLines(env_file), "alice")
  # start.log: `session new`, then `comment apply`, each with its footer
  profile <- true_path(fx$profile)
  start_log <- readLines(record[["StartLog"]])
  expect_identical(grep("^# command: ", start_log, value = TRUE), paste0(
    "# command: rave --profile=", profile, " ", c("session new", applied)
  ))
  expect_identical(sum(grepl("^# finished \\S+, exit status 0, [0-9]+ s$", start_log)), 2L)
  # `session new` made the session, so `rave start` only opens it
  expect_identical(readLines(record[["Log"]])[[1]], paste0(
    "# command: rave --profile=", profile, " start --session ", id, " --host 127.0.0.1 --port ", port,
    " --no-browser"
  ))

  # started again, the job has its session: the settings are not loaded twice
  ravemanager:::stop_session_processes(as.integer(record[["Pid"]]), marker = id)
  expect_true(js_wait_for(function() !js_session_lives(id), 10))
  expect_true(js_run(fx, job))
  expect_identical(readLines(trace), applied)
  expect_identical(ravemanager:::job_read(job, fx$paths)[["SessionId"]], id)
})

test_that("a comment whose settings cannot be loaded fails the job with what the command said, and nothing starts", {
  skip_if_not_installed("jsonlite")
  fx <- js_fixture()
  folder <- true_path(make_test_comment(file.path(fx$base, "comments folder")))
  env_file <- file.path(fx$base, "env.txt")
  asNamespace("withr")$local_envvar(FAKE_RAVE_STATUS = "5", FAKE_RAVE_ENV_FILE = env_file)
  job <- js_make_job(fx, c(port = as.character(free_port()), "from-comment" = folder))
  expect_false(js_run(fx, job))
  record <- ravemanager:::job_read(job, fx$paths)
  # the stand-in `rave` prints "ran <words>" and exits with FAKE_RAVE_STATUS
  expect_identical(record[["Error"]], sprintf(
    "the settings of %s could not be loaded into the new session: ran comment apply --session-path=%s %s",
    basename(folder), record[["SessionPath"]], folder
  ))
  expect_false("Pid" %in% names(record))
  expect_false(file.exists(env_file))
  expect_false(js_session_lives(record[["SessionId"]]))
  expect_identical(as.character(ravemanager:::job_status(record, paths = fx$paths)), "failed")

  # From here on the session is an ordinary one. The job keeps its session,
  # so a later start does not load the settings: it must not say that the
  # session runs at the comment's module, as if it had the comment's settings.
  expect_false(any(c("FromComment", "CommentModule") %in% names(record)))
  asNamespace("withr")$local_envvar(FAKE_RAVE_STATUS = NA)
  cleared <- ravemanager:::job_restart_cleared
  expect_true(all(c("FromComment", "CommentModule") %in% cleared))
  ravemanager:::job_update(job, stats::setNames(rep("", length(cleared)), cleared), fx$paths)
  expect_true(js_run(fx, job))
  again <- ravemanager:::job_read(job, fx$paths)
  expect_identical(again[["SessionId"]], record[["SessionId"]])
  expect_identical(again[["Message"]], sprintf("%s runs at %s.", again[["SessionId"]], again[["URL"]]))
})

test_that("0.0.0.0 adds the sentence for other computers", {
  fx <- js_fixture()
  asNamespace("withr")$local_envvar(FAKE_RAVE_WARN = "Package  foo is old")
  port <- free_port()
  job <- js_make_job(fx, c(host = "0.0.0.0", port = as.character(port)))
  expect_true(js_run(fx, job))
  record <- ravemanager:::job_read(job, fx$paths)
  id <- record[["SessionId"]]
  url <- sprintf("http://127.0.0.1:%d/", port)
  expect_identical(record[c("Host", "URL", "Message", "Warnings")], c(
    Host = "0.0.0.0", URL = url,
    Message = sprintf("%s runs at %s. Other computers on the network can open it on port %d of this computer.",
                      id, url, port),
    Warnings = "Package foo is old"
  ))
  expect_identical(js_server(fx$paths, id)[c("Status", "Host", "URL")],
                   c(Status = "running", Host = "0.0.0.0", URL = url))
  expect_identical(fx$opened$urls, character())
})

test_that("a start whose process ends fails the job with its exit status", {
  fx <- js_fixture()
  # The runner takes the build from RAVE_BUILD_DIR, as `rave job start` was given it
  build <- file.path(fx$base, "other build")
  dir.create(build)
  write.dcf(data.frame(BuildId = "2026.12.9", RVersion = "4.6.9", RMinor = "4.6"), file.path(build, "BUILD"))
  write.dcf(data.frame(BuildId = "2026.12.9", RVersion = "4.6.9", Updated = "2026-12-16T10:00:00-05:00",
                       UpdatedBy = "admin", Change = "update"), file.path(build, "UPDATED"))
  asNamespace("withr")$local_envvar(FAKE_RAVE_START = "exit", RAVE_BUILD_DIR = build)
  # A port is given: an empty one would call httpuv's randomPort() in this R
  # (session_random_port() says why it must not)
  r <- js_start(fx, c(paste0("--port=", free_port()), "--wait"))
  expect_identical(r[c("status", "messages")], list(status = 1L, messages = character()))
  job <- r$out[[1]]
  expect_identical(r$out, c(job, paste(job, "failed: its process ended (exit status 3)")))
  record <- ravemanager:::job_read(job, fx$paths)
  expect_identical(record[["Error"]], "its process ended (exit status 3)")
  server <- js_server(fx$paths, record[["SessionId"]])
  expect_identical(server[c("Status", "ExitStatus", "Build", "RVersion", "Updated", "Job")], c(
    Status = "failed", ExitStatus = "3", Build = "2026.12.9", RVersion = "4.6.9",
    Updated = "2026-12-16T10:00:00-05:00", Job = job
  ))
  expect_false(is.na(ravemanager:::parse_iso_time(server[["Finished"]])))
  view <- ravemanager:::job_view(record, paths = fx$paths)
  expect_identical(view[c("status", "exit_status", "error", "finished")], list(
    status = "failed", exit_status = 3L, error = "its process ended (exit status 3)", finished = server[["Finished"]]
  ))
})

test_that("a start without the marker fails after the marker wait", {
  fx <- js_fixture()
  asNamespace("withr")$local_envvar(FAKE_RAVE_START = "nomarker")
  job <- js_make_job(fx, c(port = as.character(free_port())))
  # Long enough for its R to run by then, also on a slow computer: on Windows
  # the stand-in for `rave` leaves an R that starts later behind
  expect_false(js_run(fx, job, marker_wait = 5))
  record <- ravemanager:::job_read(job, fx$paths)
  id <- record[["SessionId"]]
  expect_identical(record[["Error"]], "its process did not start RAVE within 5 s")
  expect_identical(js_server(fx$paths, id)[c("Status", "ExitStatus", "Job")],
                   c(Status = "failed", ExitStatus = "", Job = job))
  # Its process, without the marker but with the session id, was stopped
  expect_false(js_session_lives(id))
  expect_identical(as.character(ravemanager:::job_status(record, paths = fx$paths)), "failed")
})

test_that("a port that never answers fails after the port wait, and its processes are stopped", {
  fx <- js_fixture()
  asNamespace("withr")$local_envvar(FAKE_RAVE_START = "silent", FAKE_RAVE_WARN = "RAVE is slow today")
  port <- free_port()
  job <- js_make_job(fx, c(port = as.character(port)))
  began <- Sys.time()
  expect_false(js_run(fx, job, port_wait = 2))
  expect_gte(as.numeric(difftime(Sys.time(), began, units = "secs")), 2)
  record <- ravemanager:::job_read(job, fx$paths)
  id <- record[["SessionId"]]
  expect_identical(record[["Error"]], sprintf("port %d did not answer within 2 s. It warned: RAVE is slow today", port))
  server <- js_server(fx$paths, id)
  expect_identical(server[c("Status", "ExitStatus", "Job")], c(Status = "failed", ExitStatus = "", Job = job))
  expect_true("Finished" %in% names(server))
  expect_false(js_session_lives(id))
  view <- ravemanager:::job_view(record, paths = fx$paths)
  expect_identical(view[c("status", "error")], list(status = "failed", error = record[["Error"]]))
})

test_that("a stop asked while the runner waits stops the session's processes, records it stopped, and ends", {
  fx <- js_fixture()
  asNamespace("withr")$local_envvar(FAKE_RAVE_START = "silent")
  job <- js_make_job(fx, c(port = as.character(free_port())))
  checks <- 0L
  testthat::local_mocked_bindings(port_answers = function(port, host = "127.0.0.1", timeout = 2, pid = NULL) {
    checks <<- checks + 1L
    if (checks == 2L) {
      ravemanager:::job_update(job, c(StopRequested = ravemanager:::iso_time(), StoppedBy = "you"), fx$paths)
    }
    FALSE
  })
  expect_false(js_run(fx, job, port_wait = 60))
  expect_identical(checks, 2L)
  record <- ravemanager:::job_read(job, fx$paths)
  id <- record[["SessionId"]]
  expect_false("Error" %in% names(record))
  server <- js_server(fx$paths, id)
  expect_identical(server[c("Status", "Job")], c(Status = "stopped", Job = job))
  expect_true("Finished" %in% names(server))
  expect_false(js_session_lives(id))
  expect_identical(as.character(ravemanager:::job_status(record, paths = fx$paths)), "stopped")
})

test_that("a new session that its rave start cannot make fails the job with that exit status; the job names the session", {
  fx <- js_fixture()
  asNamespace("withr")$local_envvar(FAKE_RAVE_NEW_STATUS = "4")
  # A runner of its own, as for the other exit statuses (a port is given:
  # an empty one would call httpuv's randomPort() in this R)
  r <- js_start(fx, c(paste0("--port=", free_port()), "--wait"))
  job <- r$out[[1]]
  expect_identical(r$out, c(job, paste(job, "failed: its process ended (exit status 4)")))
  record <- ravemanager:::job_read(job, fx$paths)
  id <- record[["SessionId"]]
  expect_match(id, ravemanager:::session_id_pattern)
  expect_identical(record[["SessionPath"]], file.path(fx$sessions, id))
  expect_false(file.exists(record[["StartLog"]]))
  expect_identical(js_server(fx$paths, id)[c("Status", "ExitStatus", "Job")],
                   c(Status = "failed", ExitStatus = "4", Job = job))
})

test_that("a session made from a comment whose session new fails is failed with its exit status, and nothing starts", {
  skip_if_not_installed("jsonlite")
  fx <- js_fixture()
  folder <- true_path(make_test_comment(file.path(fx$base, "comments folder")))
  asNamespace("withr")$local_envvar(FAKE_RAVE_NEW_STATUS = "1")
  job <- js_make_job(fx, c(port = as.character(free_port()), "from-comment" = folder))
  expect_false(js_run(fx, job))
  record <- ravemanager:::job_read(job, fx$paths)
  expect_identical(record[["Error"]], "rave session new ended with exit status 1 and no session id")
  expect_false(any(c("SessionId", "Pid") %in% names(record)))
  start_log <- readLines(record[["StartLog"]])
  expect_match(start_log[[length(start_log)]], "^# finished \\S+, exit status 1, [0-9]+ s$")
})

test_that("--session restarts a stopped session under its job, with its last host and port, keeping Owner and Client", {
  fx <- js_fixture()
  port <- free_port()
  url <- sprintf("http://127.0.0.1:%d/", port)
  r <- js_start(fx, c("--host=0.0.0.0", paste0("--port=", port), "--owner=bob", "--client=10.0.0.2", "--wait"))
  expect_identical(r[c("status", "messages")], list(status = 0L, messages = character()))
  job <- r$out[[1]]
  expect_identical(r$out[[2]], paste(job, "runs at", url))
  first <- ravemanager:::job_read(job, fx$paths)
  id <- first[["SessionId"]]
  # Stopped as `rave session stop <id>` stops it
  out <- capture.output(status <- ravemanager:::session_stop_command(id, fx$root, fx$paths, profile = fx$profile))
  expect_identical(list(status, out), list(0L, paste("Stopped", id)))
  expect_identical(as.character(ravemanager:::job_status(ravemanager:::job_read(job, fx$paths), paths = fx$paths)),
                   "stopped")

  # Started again by someone else, without --profile, --host or --port
  r <- js_cli(c("job", "start", "--type=rave_session", paste0("--session=", id), "--owner=carol",
                "--client=10.9.9.9", "--wait"), fx$paths, fx$root, fx$script)
  expect_identical(r, list(status = 0L, out = c(job, paste(job, "runs at", url)), messages = character()))
  expect_identical(ravemanager:::job_list_ids(fx$paths), job)
  again <- ravemanager:::job_read(job, fx$paths)
  same <- c("Owner", "Client", "Created", "CreatedAt", "Profile", "Host", "Port", "SessionId", "SessionPath",
            "Command", "URL", "Message", "StartLog", "Log")
  expect_identical(again[same], first[same])
  expect_identical(again[c("Owner", "Client", "Host")], c(Owner = "bob", Client = "10.0.0.2", Host = "0.0.0.0"))
  expect_gt(as.numeric(again[["RestartedAt"]]), as.numeric(again[["CreatedAt"]]))
  expect_false(again[["Pid"]] == first[["Pid"]])
  expect_false(again[["RunnerPid"]] == first[["RunnerPid"]])
  expect_identical(js_server(fx$paths, id)[c("Status", "Pid", "Host", "Port", "Job")], c(
    Status = "running", Pid = again[["Pid"]], Host = "0.0.0.0", Port = as.character(port), Job = job
  ))
  expect_identical(again[["Message"]], sprintf(
    "%s runs at %s. Other computers on the network can open it on port %d of this computer.", id, url, port
  ))
})
