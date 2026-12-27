# `rave job stop`, `rave job delete` and `rave job sweep`
# (R/cli-job-commands.R). The first tests use records and process tables made
# by hand, and start no process. The tests after them stop processes they
# started: real runners (a child R running this package's code, the runner
# option of Task 6) with fake_rave() (helper-cli.R) as `rave`; bash
# stand-ins (Python on Windows) whose command lines look like a runner's, a
# command's or a session's, or like a `rave job wait` or `rave job log
# --follow` that a stop must spare; and R processes that look like RAVE
# sessions. Every HOME is a scratch one named "home with space". cli_command()
# runs with RAVE_PKG_PROFILE set to "" (jc_cli()), and job_sweep() is given
# scratch profiles, a table and a fixed time, so that no test lists, stops or
# deletes a session or job of this computer's account. Each test kills, with
# its group, every process it started that still runs (jc_kill()).


# ---- Helpers -----------------------------------------------------------------

# A scratch HOME named "home with space" in `base`, as rave_paths()
jc_paths <- function(base = cli_test_home()) {
  home <- file.path(base, "home with space")
  dir.create(home, showWarnings = FALSE)
  ravemanager:::rave_paths(home = home)
}

# A pkg profile `<dir>/installer.dcf` that `rave` takes (a library with
# ravemanager and rave), whose sessions are under `dir`
jc_profile <- function(dir) {
  library <- file.path(dir, "library")
  for (pkg in c("ravemanager", "rave")) {
    dir.create(file.path(library, pkg), recursive = TRUE, showWarnings = FALSE)
    writeLines(paste("Package:", pkg), file.path(library, pkg, "DESCRIPTION"))
  }
  make_test_profile(dir, extra = list("paths/library" = library), runtime = file.path(dir, "runtime"))
}

# The profiles a sweep lists sessions of: `profile` alone, as list_profiles()
# gives it, never one of this account's
jc_profiles <- function(profile) {
  ravemanager:::list_profiles(installer = "", personal_dir = dirname(profile), application_dir = "")
}

# The folder of a profile's sessions, made
jc_sessions <- function(profile) {
  folder <- as.character(ravemanager:::session_root_for_profile(profile))
  dir.create(folder, recursive = TRUE, showWarnings = FALSE)
  folder
}

# A session id of 2020, unlike any real session's: `n` and four random
# characters
jc_session_id <- function(n) {
  sprintf("session-200101-%06d-UTC-%s", n, paste(sample(c(LETTERS, 0:9), 4, replace = TRUE), collapse = ""))
}

# A process table as process_command_table() gives it: this R, then `pid`
# with `command`. A pid above 99999 is never a real one on macOS, and on
# Windows no pid is one that 4 does not divide.
jc_table <- function(pid = integer(), command = character()) {
  data.frame(
    pid = as.integer(c(Sys.getpid(), pid)), uid = rep(501L, length(pid) + 1L),
    command = c("/R/bin/exec/R (this test)", as.character(command)), stringsAsFactors = FALSE
  )
}

# The command line of a process of session `id`, as fake_rave()'s start
# shows it, and of job `job`'s runner
jc_session_command <- function(id) {
  sprintf("/R/bin/exec/R --no-echo --no-restore --no-init-file -e #~+~rave-pkg-start:test -e code --args start --session %s", id)
}
jc_runner_command <- function(job) {
  sprintf("/R/bin/exec/R --no-echo --no-restore --no-init-file -e code --args job-runner %s /apps rave /apps rave/bin/rave /lib", job)
}

# `rave <args>` through cli_command(), as bin/rave runs it, with
# RAVE_PKG_PROFILE set to "" while it runs: the exit status, the lines
# printed and the messages (without their last line break)
jc_cli <- function(args, paths, root = "/apps rave", script = "script") {
  status <- NULL
  messages <- character()
  out <- asNamespace("withr")$with_envvar(c(RAVE_PKG_PROFILE = ""), withCallingHandlers(
    capture.output(status <- ravemanager:::cli_command(args, root, script, paths = paths)),
    message = function(m) {
      messages <<- c(messages, sub("\n$", "", conditionMessage(m)))
      invokeRestart("muffleMessage")
    }
  ))
  list(status = status, out = out, messages = messages)
}

# TRUE once `condition()` is TRUE, FALSE when `seconds` pass first
jc_wait_for <- function(condition, seconds) {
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
jc_session <- function(paths, folder, id, fields = NULL) {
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
jc_server <- function(paths, id) {
  ravemanager:::read_state_dcf(file.path(ravemanager:::session_log_dir(id, paths), "server.dcf"))
}

# A job of `type` made by hand (job_create()), with the fields given
jc_job <- function(paths, type, ..., time = Sys.time()) {
  ravemanager:::job_create(type, c(...), paths = paths, time = time)
}

# A done job of `type`: its command (a pid that never runs) ended with exit
# status 0 in its log
jc_done_job <- function(paths, type = "install", time = Sys.time()) {
  job <- jc_job(paths, type, Pid = "900001", time = time)
  log <- file.path(ravemanager:::job_dir(job, paths), "output.log")
  writeLines(c("ran", "# finished 2026-12-16T14:30:07-05:00, exit status 0, 1 s"), log)
  ravemanager:::job_update(job, c(Log = log), paths)
  job
}

# A field of job `job`'s record
jc_field <- function(job, paths, name) {
  ravemanager:::state_field(ravemanager:::job_read(job, paths), name)
}

# The status of job `job` now: its record first, then the table
jc_status <- function(job, paths) {
  record <- ravemanager:::job_read(job, paths)
  ravemanager:::job_status(record, ravemanager:::process_command_table(), paths)
}

# Sets the time of each of `folders`, and of everything in them, to `time`
jc_age <- function(folders, time) {
  for (folder in folders) {
    inside <- list.files(folder, recursive = TRUE, full.names = TRUE, all.files = TRUE, include.dirs = TRUE)
    Sys.setFileTime(c(inside, folder), time)
  }
}

# Whether a process other than this R has one of `needles` on its command
# line
jc_lives <- function(needles) {
  table <- ravemanager:::process_command_table()
  others <- table$pid != Sys.getpid()
  any(vapply(needles, function(needle) {
    any(others & grepl(needle, table$command, fixed = TRUE, useBytes = TRUE))
  }, NA))
}

# Kills, with its group, every process whose command line holds one of
# `needles` (a test's scratch folder) or the id of a job under `paths`, of a
# session of those jobs, or of a log folder under `paths`; never this R.
# Only a test's processes have them.
jc_kill <- function(paths, needles = character()) {
  records <- ravemanager:::job_list_records(paths)
  logged <- paste0("session-", sub("^Session-", "", list.files(paths$logs, pattern = "^Session-")))
  sessions <- vapply(records, function(record) ravemanager:::state_field(record, "SessionId"), "")
  needles <- c(needles, names(records), logged[grepl(ravemanager:::session_id_pattern, logged)], sessions)
  needles <- unique(needles[nzchar(needles)])
  table <- ravemanager:::process_command_table()
  hit <- rep(FALSE, nrow(table))
  for (needle in needles) {
    hit <- hit | grepl(needle, table$command, fixed = TRUE, useBytes = TRUE)
  }
  for (pid in table$pid[hit & table$pid != Sys.getpid()]) {
    kill_process_group(pid)
  }
  invisible()
}

# A bash that sleeps, in a process group of its own, with `words` on its
# command line (`/bin/bash -c sleep 60; exit 0 <words>`): a stand-in for a
# process whose command line holds them. On Windows it is a Python, for longer:
# there each look at the processes takes seconds on a slow computer.
jc_double <- function(words) {
  process <- asNamespace("processx")$process
  if (test_on_windows()) {
    return(process$new(test_python(), c("-c", "import time; time.sleep(300)", words)))
  }
  process$new("/bin/bash", c("-c", "sleep 60; exit 0", words))
}

# A stand-in for job `job`'s runner: a bash with `job-runner <job> <base>` on
# its command line, in a process group of its own, which sleeps until it gets
# TERM. Then it spawns, in a process group of its own, a stand-in for what a
# runner spawns: with `log`, the command `rave --log <log> snippets update`;
# with `session`, `rave start --session <session> --no-browser <base>`. It
# writes that pid to the file `spawned`, appends it to `record` (a job.dcf)
# as Pid when that is given, and ends. What it spawns is given in its
# environment, so its own command line holds neither.
#
# Windows has no TERM: a stop ends a runner at once, and what the runner may
# have spawned by then is what it spawned after the stop had read the
# processes. There this R spawns it, on the first signal of the stop to the
# stand-in (send_signal(), until the test `env` ends).
jc_runner_double <- function(job, base, log = "", session = "", spawned = "", record = "", env = parent.frame()) {
  if (test_on_windows()) {
    runner <- jc_double(c("job-runner", job, base))
    words <- if (nzchar(session)) {
      c("rave", "start", "--session", session, "--no-browser", base)
    } else if (nzchar(log)) {
      c("rave", "--log", log, "snippets", "update")
    }
    child <- NULL
    send <- ravemanager:::send_signal
    testthat::local_mocked_bindings(send_signal = function(signal, targets) {
      if (length(words) && is.null(child) && runner$get_pid() %in% targets) {
        child <<- jc_double(words)
        if (nzchar(spawned)) {
          writeLines(as.character(child$get_pid()), spawned)
        }
        if (nzchar(record)) {
          cat(sprintf("Pid: %d\n", child$get_pid()), file = record, append = TRUE)
        }
      }
      send(signal, targets)
    }, .env = env)
    return(runner)
  }
  script <- paste(c(
    "spawn() {",
    "  if [ -n \"$JC_SESSION\" ]; then",
    "    /usr/bin/perl -e 'setpgrp(0,0); exec @ARGV' /bin/bash -c 'sleep 60; exit 0' rave start --session \"$JC_SESSION\" --no-browser \"$JC_BASE\" &",
    "  elif [ -n \"$JC_LOG\" ]; then",
    "    /usr/bin/perl -e 'setpgrp(0,0); exec @ARGV' /bin/bash -c 'sleep 60; exit 0' rave --log \"$JC_LOG\" snippets update &",
    "  else",
    "    exit 0",
    "  fi",
    "  pid=$!",
    "  [ -z \"$JC_SPAWNED\" ] || printf '%s\\n' \"$pid\" >\"$JC_SPAWNED\"",
    "  [ -z \"$JC_RECORD\" ] || printf 'Pid: %s\\n' \"$pid\" >>\"$JC_RECORD\"",
    "  exit 0",
    "}",
    "trap spawn TERM",
    "while :; do sleep 0.1; done"
  ), collapse = "\n")
  asNamespace("processx")$process$new(
    "/bin/bash", c("-c", script, "job-runner", job, base),
    env = c("current", JC_BASE = base, JC_LOG = log, JC_SESSION = session, JC_SPAWNED = spawned,
            JC_RECORD = record)
  )
}

# An R that looks like a RAVE session: the session marker on its command line
# and an HTTP server at `port`; after its code, the words `start`, with
# `--session <id>` when `id` is given (a `rave start` from Terminal has none),
# and `base`
jc_session_process <- function(port, base, id = NULL) {
  args <- c("--no-init-file", "-e", "# rave-pkg-start:test", "-e", http_server_code(port), "start",
            if (length(id)) c("--session", id), base)
  asNamespace("processx")$process$new(ravemanager:::rscript_program(), args)
}

# An R that stops job `job` (job_stop()), under a bash (a Python on Windows),
# both with `rave --log <the job's output.log> job stop <job>` on their
# command lines. The R writes what the stop returned to the file `out`: its
# text, then TRUE or FALSE. With `own`, that bash is the job's command: it
# records its pid as the job's Pid first.
jc_stopper <- function(job, paths, home, out, own = FALSE) {
  code <- paste0(
    child_package_code(), "; a <- commandArgs(TRUE); ",
    "r <- ns$job_stop(a[[length(a)]], paths = ns$rave_paths(home = Sys.getenv('JC_HOME')), wait = 5); ",
    "writeLines(c(r$text, format(r$ok)), Sys.getenv('JC_OUT'))"
  )
  folder <- ravemanager:::job_dir(job, paths)
  if (test_on_windows()) {
    program <- test_python()
    run <- paste(c(
      "import os, subprocess, sys",
      if (own) "print('Pid:', os.getpid(), file=open(os.environ['JC_RECORD'], 'a'))",
      "subprocess.call([os.environ['JC_RSCRIPT'], '--no-init-file', '-e', os.environ['JC_CODE'], *sys.argv[2:]])"
    ), collapse = "\n")
  } else {
    program <- "/bin/bash"
    run <- paste(c(
      if (own) "printf 'Pid: %s\\n' \"$$\" >>\"$JC_RECORD\";",
      "\"$JC_RSCRIPT\" --no-init-file -e \"$JC_CODE\" \"$@\"; exit 0"
    ), collapse = " ")
  }
  asNamespace("processx")$process$new(
    program, c("-c", run, "rave", "--log", file.path(folder, "output.log"), "job", "stop", job),
    env = c("current", child_vars(home), JC_HOME = home, JC_RSCRIPT = ravemanager:::rscript_program(), JC_CODE = code,
            JC_OUT = out, JC_RECORD = file.path(folder, "job.dcf")),
    stdout = "|", stderr = "2>&1"
  )
}

# Skips a test that starts processes where it cannot
jc_skip_processes <- function() {
  skip_on_cran()
  skip_if_no_processes()
  skip_if_not_installed("processx")
}

# A scratch HOME named "home with space" and, beside it, a root "apps rave"
# with a usable profile whose sessions are under the root, and fake_rave()
# as its bin/rave. Until the calling test ends: HOME is the scratch HOME and
# children get this R's libraries (child_vars()), RAVE_PKG_PROFILE is "", the
# other profile variables, RAVE_BUILD_DIR and the FAKE_RAVE_ variables are
# unset but FAKE_RAVE_SESSION_ROOT, the profile's session folder; a runner runs
# this package's code (child_package_code()). Then every process of the
# test's jobs and sessions, and every process with the scratch folder on its
# command line, is killed with its group (jc_kill()).
jc_fixture <- function(env = parent.frame()) {
  jc_skip_processes()
  base <- cli_test_home()
  home <- file.path(base, "home with space")
  paths <- jc_paths(base)
  root <- file.path(base, "apps rave")
  profile <- jc_profile(root)
  dir.create(file.path(root, "bin"))
  script <- fake_rave(file.path(root, "bin"))
  sessions <- jc_sessions(profile)
  withr <- asNamespace("withr")
  withr$local_envvar(c(
    child_vars(home), RAVE_PKG_PROFILE = "", RAVE_PROFILE_PATH = NA, RAVE_PROFILE_STRICT = NA, RAVE_BUILD_DIR = NA,
    FAKE_RAVE_SESSION_ROOT = sessions, FAKE_RAVE_START = NA, FAKE_RAVE_NEW_STATUS = NA, FAKE_RAVE_WARN = NA,
    FAKE_RAVE_TRACE = NA, FAKE_RAVE_SLEEP = NA, FAKE_RAVE_STATUS = NA
  ), .local_envir = env)
  withr$local_options(list(ravemanager.job_runner_code = paste0(
    child_package_code(),
    "; ns$job_runner_main(commandArgs(TRUE)[[2]], commandArgs(TRUE)[[3]], commandArgs(TRUE)[[4]])"
  )), .local_envir = env)
  withr$defer(jc_kill(paths, base), envir = env)
  list(base = base, home = home, root = root, profile = profile, script = script, sessions = sessions,
       paths = paths)
}

# `rave job start --type=<type> <words> <options> --profile=<fx's profile>`
# through jc_cli()
jc_start <- function(fx, type, ..., options = character()) {
  jc_cli(c("job", "start", paste0("--type=", type), ..., options, paste0("--profile=", fx$profile)),
         fx$paths, fx$root, fx$script)
}

# The id `rave job start` printed, once it has ended with status 0 and said
# nothing else
jc_started <- function(r) {
  testthat::expect_identical(r[c("status", "messages")], list(status = 0L, messages = character()))
  testthat::expect_length(r$out, 1L)
  r$out[[1]]
}

# Whether job `job`'s StartLog says it waits for job `ahead`
jc_waits_for <- function(job, ahead, paths) {
  log <- jc_field(job, paths, "StartLog")
  nzchar(log) && file.exists(log) && any(grepl(ahead, readLines(log, warn = FALSE), fixed = TRUE))
}

# ---- Records made by hand ----------------------------------------------------

test_that("job stop of an ended job says it is not running and leaves it done", {
  paths <- jc_paths()
  table <- jc_table()
  done <- jc_done_job(paths)
  failed <- jc_job(paths, "update", Pid = "900002", Log = "/no/such/output.log")
  sessions <- file.path(cli_test_home(), "sessions")
  id <- jc_session_id(1)
  stopped <- jc_job(paths, "rave_session", Pid = "900003", SessionId = id,
                    SessionPath = jc_session(paths, sessions, id, c(Status = "stopped", Pid = "900003")),
                    StopRequested = "2026-12-16T14:30:07-05:00", StoppedBy = "alice")
  for (job in c(done, failed, stopped)) {
    file <- file.path(ravemanager:::job_dir(job, paths), "job.dcf")
    before <- readLines(file)
    status <- as.character(ravemanager:::job_status(ravemanager:::job_read(job, paths), table, paths))
    expect_identical(ravemanager:::job_stop(job, paths = paths, table = table),
                     list(ok = TRUE, text = paste(job, "is not running")))
    # Nothing is written: a StopRequested would turn a done job into a stopped one
    expect_identical(readLines(file), before)
    expect_identical(as.character(ravemanager:::job_status(ravemanager:::job_read(job, paths), table, paths)),
                     status)
  }
  expect_identical(ravemanager:::job_view(ravemanager:::job_read(done, paths), table, paths)$status, "done")
  expect_identical(ravemanager:::job_view(ravemanager:::job_read(failed, paths), table, paths)$status, "failed")
  expect_identical(ravemanager:::job_view(ravemanager:::job_read(stopped, paths), table, paths)$status, "stopped")

  r <- jc_cli(c("job", "stop", done), paths)
  expect_identical(r, list(status = 0L, out = paste(done, "is not running"), messages = character()))
  expect_identical(ravemanager:::job_view(ravemanager:::job_read(done, paths), ravemanager:::process_command_table(),
                                          paths)$status, "done")
  expect_false("StopRequested" %in% names(ravemanager:::job_read(done, paths)))
})

test_that("rave job stop and job delete refuse what is not a job, an unknown option and a bad mix of ids and --all", {
  paths <- jc_paths()
  missing <- "job-261216-000000-ZZZZ"
  none <- character()
  expect_identical(jc_cli(c("job", "stop", missing), paths),
                   list(status = 1L, out = none, messages = paste("rave job stop: no job", missing)))
  expect_identical(jc_cli(c("job", "delete", missing), paths),
                   list(status = 1L, out = none, messages = paste("rave job delete: no job", missing)))
  expect_identical(jc_cli(c("job", "stop", "nope"), paths),
                   list(status = 1L, out = none, messages = "rave job stop: `nope` is not a job id."))
  expect_identical(jc_cli(c("job", "delete", "nope"), paths),
                   list(status = 1L, out = none, messages = "rave job delete: `nope` is not a job id."))
  expect_identical(ravemanager:::job_stop(missing, paths = paths, table = jc_table()),
                   list(ok = FALSE, text = paste("rave job stop: no job", missing)))
  expect_identical(ravemanager:::job_delete(missing, paths, jc_table()),
                   list(ok = FALSE, text = paste("rave job delete: no job", missing)))

  # A job that is queued, and stays so
  job <- jc_job(paths, "install")
  for (args in list(c("job", "stop"), c("job", "stop", "--all", job), c("job", "stop", "--owner=alice", job),
                    c("job", "delete"))) {
    expect_identical(jc_cli(args, paths)$status, 1L, info = paste(args, collapse = " "))
  }
  expect_identical(jc_cli(c("job", "stop", "--bogus", job), paths),
                   list(status = 1L, out = none, messages = "rave: unknown option --bogus for job stop."))
  expect_identical(jc_cli(c("job", "delete", "--force", job), paths),
                   list(status = 1L, out = none, messages = "rave: unknown option --force for job delete."))
  expect_false("StopRequested" %in% names(ravemanager:::job_read(job, paths)))
  expect_true(dir.exists(ravemanager:::job_dir(job, paths)))

  # --all with no job at work
  other <- jc_paths()
  jc_done_job(other)
  expect_identical(jc_cli(c("job", "stop", "--all"), other),
                   list(status = 0L, out = "No running jobs.", messages = none))
})

test_that("an empty --owner or --by gets the usage: job stop --all --owner= stops nobody's jobs, job list --owner= lists none", {
  paths <- jc_paths()
  script <- usage_script()
  usage <- list(status = 1L, out = character(), messages = "Usage: test")
  # A queued job of alice's (made now, its runner not yet recorded)
  job <- jc_job(paths, "install", Owner = "alice")
  table <- jc_table()
  expect_identical(as.character(ravemanager:::job_status(ravemanager:::job_read(job, paths), table, paths)), "queued")

  # As a script with an empty variable gives them (--owner="$who")
  for (args in list(c("--all", "--owner="), c("--by=", job), c("--all", "--owner=alice", "--by="))) {
    expect_identical(jc_cli(c("job", "stop", args), paths, script = script), usage, info = paste(args, collapse = " "))
  }
  expect_false("StopRequested" %in% names(ravemanager:::job_read(job, paths)))
  expect_identical(as.character(ravemanager:::job_status(ravemanager:::job_read(job, paths), table, paths)), "queued")
  for (args in list("--owner=", c("--owner=", "--json"))) {
    expect_identical(jc_cli(c("job", "list", args), paths, script = script), usage, info = paste(args, collapse = " "))
  }

  # A named owner still picks that owner's jobs
  listed <- jc_cli(c("job", "list", "--owner=alice"), paths, script = script)
  expect_identical(listed$status, 0L)
  expect_length(listed$out, 2L)
  expect_match(listed$out[[2]], paste0("^", job, " +install +queued +alice "))
  expect_length(jc_cli(c("job", "list", "--owner=bob"), paths, script = script)$out, 1L)
})

test_that("job delete refuses a live job and removes an ended session job with its session folder and log folder", {
  paths <- jc_paths()
  sessions <- file.path(cli_test_home(), "session folder")
  live_id <- jc_session_id(1)
  ended_id <- jc_session_id(2)
  port <- free_port()
  table <- jc_table(900011, jc_session_command(live_id))

  queued <- jc_job(paths, "install")
  live_path <- jc_session(paths, sessions, live_id, c(Status = "starting", Pid = "900011", Host = "127.0.0.1",
                                                      Port = port))
  starting <- jc_job(paths, "rave_session", SessionId = live_id, SessionPath = live_path, Pid = "900011",
                     Host = "127.0.0.1", Port = port)
  expect_identical(ravemanager:::job_delete(queued, paths, table),
                   list(ok = FALSE, text = paste(queued, "is queued: stop it before you delete it.")))
  expect_identical(ravemanager:::job_delete(starting, paths, table),
                   list(ok = FALSE, text = paste(starting, "is starting: stop it before you delete it.")))
  expect_true(all(dir.exists(c(ravemanager:::job_dir(queued, paths), ravemanager:::job_dir(starting, paths),
                               live_path, ravemanager:::session_log_dir(live_id, paths)))))

  ended_path <- jc_session(paths, sessions, ended_id, c(Status = "stopped", Pid = "900012"))
  writeLines("RAVE said this", file.path(ravemanager:::session_log_dir(ended_id, paths), "console.log"))
  ended <- jc_job(paths, "rave_session", SessionId = ended_id, SessionPath = ended_path, Pid = "900012",
                  StopRequested = "2026-12-16T14:30:07-05:00", StoppedBy = "you")
  expect_identical(as.character(ravemanager:::job_status(ravemanager:::job_read(ended, paths), table, paths)),
                   "stopped")
  expect_identical(ravemanager:::job_delete(ended, paths, table), list(ok = TRUE, text = paste("Deleted", ended)))
  expect_false(any(dir.exists(c(ravemanager:::job_dir(ended, paths), ended_path,
                                ravemanager:::session_log_dir(ended_id, paths)))))
  # The other session and its job are untouched
  expect_true(all(dir.exists(c(live_path, ravemanager:::session_log_dir(live_id, paths)))))

  # Through `rave job delete`: a done job of another type, then the queued one
  done <- jc_done_job(paths)
  expect_identical(jc_cli(c("job", "delete", done), paths),
                   list(status = 0L, out = paste("Deleted", done), messages = character()))
  expect_false(dir.exists(ravemanager:::job_dir(done, paths)))
  expect_identical(jc_cli(c("job", "delete", queued), paths), list(
    status = 1L, out = character(), messages = paste(queued, "is queued: stop it before you delete it.")
  ))
  expect_true(dir.exists(ravemanager:::job_dir(queued, paths)))
})

test_that("job delete removes a session folder only by its name, and the job's folder only once the session's two folders are gone", {
  base <- cli_test_home()
  paths <- jc_paths(base)
  table <- jc_table()
  stopped_at <- "2026-12-16T14:30:07-05:00"

  # A SessionPath whose name is not the session id: nothing is removed
  id <- jc_session_id(1)
  jc_session(paths, file.path(base, "sessions"), id, c(Status = "stopped"))
  other <- file.path(base, "sessions", "not the session")
  dir.create(other)
  job <- jc_job(paths, "rave_session", SessionId = id, SessionPath = other, Pid = "900021",
                StopRequested = stopped_at)
  expect_identical(ravemanager:::job_delete(job, paths, table),
                   list(ok = FALSE, text = sprintf("Could not delete %s.", other)))
  expect_true(all(dir.exists(c(other, ravemanager:::session_log_dir(id, paths),
                               ravemanager:::job_dir(job, paths)))))

  # A session folder that cannot be removed keeps the job's folder, so the
  # session stays listed and can be deleted again
  id2 <- jc_session_id(2)
  path2 <- jc_session(paths, file.path(base, "locked sessions"), id2, c(Status = "stopped"))
  job2 <- jc_job(paths, "rave_session", SessionId = id2, SessionPath = path2, Pid = "900022",
                 StopRequested = stopped_at)
  release <- keep_folder(path2)
  expect_identical(ravemanager:::job_delete(job2, paths, table),
                   list(ok = FALSE, text = sprintf("Could not delete %s.", path2)))
  expect_true(dir.exists(path2))
  expect_false(dir.exists(ravemanager:::session_log_dir(id2, paths)))
  expect_true(dir.exists(ravemanager:::job_dir(job2, paths)))
  release()
  expect_identical(ravemanager:::job_delete(job2, paths, table), list(ok = TRUE, text = paste("Deleted", job2)))
  expect_false(any(dir.exists(c(path2, ravemanager:::job_dir(job2, paths)))))
})

test_that("job sweep deletes ended jobs and orphan Session-* folders older than --keep-days, and keeps session folders", {
  base <- cli_test_home()
  paths <- jc_paths(base)
  profile <- jc_profile(file.path(base, "apps rave"))
  sessions <- jc_sessions(profile)
  profiles <- jc_profiles(profile)
  now <- Sys.time()
  old <- now - 40 * 86400
  young <- now - 86400
  made <- now - 100
  stopped_at <- "2026-12-16T14:30:07-05:00"
  ids <- vapply(1:6, jc_session_id, "")
  names(ids) <- c("b", "d", "orphan", "young", "running", "spare")

  # a: done, old. b: a stopped session job, old, with its session folder and
  # log folder. c: done, young. d: a stopped session job whose log folder has
  # a young file. e: queued (its runner lives), with old files.
  a <- jc_done_job(paths, time = made + 1)
  b_path <- jc_session(paths, sessions, ids[["b"]], c(Status = "stopped", Pid = "900051"))
  writeLines("RAVE said this", file.path(ravemanager:::session_log_dir(ids[["b"]], paths), "console.log"))
  b <- jc_job(paths, "rave_session", SessionId = ids[["b"]], SessionPath = b_path, Pid = "900051",
              StopRequested = stopped_at, time = made + 2)
  c_job <- jc_done_job(paths, time = made + 3)
  d_path <- jc_session(paths, sessions, ids[["d"]], c(Status = "stopped", Pid = "900052"))
  d <- jc_job(paths, "rave_session", SessionId = ids[["d"]], SessionPath = d_path, Pid = "900052",
              StopRequested = stopped_at, time = made + 4)
  e <- jc_job(paths, "install", RunnerPid = "900053", time = made + 5)
  # Log folders of no job: old, young, and old of a session that starts
  jc_session(paths, sessions, ids[["orphan"]], c(Status = "stopped"))
  jc_session(paths, sessions, ids[["young"]], c(Status = "stopped"))
  running_path <- jc_session(paths, sessions, ids[["running"]], c(
    Status = "starting", Pid = "900054", Host = "127.0.0.1", Port = free_port(),
    SessionPath = file.path(sessions, ids[["running"]])
  ))
  table <- jc_table(c(900053, 900054), c(jc_runner_command(e), jc_session_command(ids[["running"]])))

  log_dir <- function(name) ravemanager:::session_log_dir(ids[[name]], paths)
  job_dir <- function(job) ravemanager:::job_dir(job, paths)
  jc_age(c(job_dir(a), job_dir(b), log_dir("b"), job_dir(d), log_dir("d"), job_dir(e), log_dir("orphan"),
           log_dir("running")), old)
  jc_age(c(job_dir(c_job), log_dir("young")), young)
  writeLines("RAVE said more", file.path(log_dir("d"), "console.log"))
  Sys.setFileTime(file.path(log_dir("d"), "console.log"), young)

  lines <- ravemanager:::job_sweep(max_days = 0, keep_days = 30, paths = paths, now = now, table = table,
                                   profiles = profiles)
  expect_identical(as.character(lines), c(paste("Deleted", b), paste("Deleted", a), paste("Deleted", log_dir("orphan"))))
  expect_identical(attr(lines, "failed"), c(FALSE, FALSE, FALSE))
  expect_false(any(dir.exists(c(job_dir(a), job_dir(b), log_dir("b"), log_dir("orphan")))))
  # The session folder of b stays; so does everything young, live, or of a job that stays
  expect_true(all(dir.exists(c(b_path, job_dir(c_job), job_dir(d), log_dir("d"), d_path, job_dir(e),
                               log_dir("young"), log_dir("running"), running_path))))

  expect_identical(as.character(ravemanager:::job_sweep(0, 30, paths, now, table, profiles)), character())
})

test_that("job sweep with 0 does nothing, and a bad value is refused", {
  base <- cli_test_home()
  paths <- jc_paths(base)
  profile <- jc_profile(file.path(base, "apps rave"))
  sessions <- jc_sessions(profile)
  now <- Sys.time()
  job <- jc_done_job(paths, time = now - 100)
  jc_age(ravemanager:::job_dir(job, paths), now - 400 * 86400)
  id <- jc_session_id(1)
  jc_session(paths, sessions, id, c(Status = "starting", Pid = "900061", Host = "127.0.0.1", Port = free_port(),
                                    Started = ravemanager:::iso_time(now - 400 * 86400)))
  table <- jc_table(900061, jc_session_command(id))
  signals <- list()
  testthat::local_mocked_bindings(send_signal = function(signal, targets) {
    signals[[length(signals) + 1L]] <<- c(signal, targets)
    invisible()
  })
  lines <- ravemanager:::job_sweep(0, 0, paths, now, table, jc_profiles(profile))
  expect_identical(as.character(lines), character())
  expect_length(signals, 0L)
  expect_true(dir.exists(ravemanager:::job_dir(job, paths)))
  expect_identical(jc_server(paths, id)[["Status"]], "starting")

  none <- character()
  for (option in c("--max-days=x", "--max-days=-1", "--max-days=1.5", "--max-days=", "--max-days")) {
    expect_identical(jc_cli(c("job", "sweep", option), paths), list(
      status = 1L, out = none, messages = "rave job sweep: --max-days needs a whole number of days, 0 for never."
    ), info = option)
  }
  expect_identical(jc_cli(c("job", "sweep", "--max-days=3", "--keep-days=2 days"), paths), list(
    status = 1L, out = none, messages = "rave job sweep: --keep-days needs a whole number of days, 0 for never."
  ))
  expect_identical(jc_cli(c("job", "sweep", "--bogus"), paths),
                   list(status = 1L, out = none, messages = "rave: unknown option --bogus for job sweep."))
  expect_identical(jc_cli(c("job", "sweep", "now"), paths)$status, 1L)
  expect_identical(jc_cli(c("job", "sweep", "--max-days=0", "--keep-days=0"), paths),
                   list(status = 0L, out = none, messages = none))
  expect_true(dir.exists(ravemanager:::job_dir(job, paths)))
  expect_length(signals, 0L)
})

# ---- Processes ---------------------------------------------------------------

test_that("job sweep stops sessions older than --max-days, with a job or without, and leaves one whose job is starting", {
  jc_skip_processes()
  base <- cli_test_home()
  paths <- jc_paths(base)
  asNamespace("withr")$defer(jc_kill(paths, base))
  profile <- jc_profile(file.path(base, "apps rave"))
  sessions <- jc_sessions(profile)
  profiles <- jc_profiles(profile)
  now <- Sys.time()
  ago <- function(days) ravemanager:::iso_time(now - days * 86400)
  ids <- vapply(1:5, jc_session_id, "")
  names(ids) <- c("job", "terminal", "young", "starting", "alone")
  ports <- integer()
  while (length(ports) < 3L) {
    ports <- unique(c(ports, free_port()))
  }
  names(ports) <- c("job", "terminal", "alone")

  # Three sessions that run: one of a job, one from Terminal (no --session on
  # its command line, no job, no server.dcf), one of no job with a server.dcf
  with_job <- jc_session_process(ports[["job"]], base, ids[["job"]])
  terminal <- jc_session_process(ports[["terminal"]], base)
  alone <- jc_session_process(ports[["alone"]], base, ids[["alone"]])
  expect_true(jc_wait_for(function() all(vapply(ports, ravemanager:::port_accepts, NA)), 30))
  pids <- c(job = with_job$get_pid(), terminal = terminal$get_pid(), alone = alone$get_pid())
  server <- function(name, ...) {
    c(Status = "running", Pid = pids[[name]], Host = "127.0.0.1", Port = ports[[name]],
      URL = sprintf("http://127.0.0.1:%d/", ports[[name]]), ...)
  }

  job <- jc_job(paths, "rave_session", SessionId = ids[["job"]], SessionPath = file.path(sessions, ids[["job"]]),
                Host = "127.0.0.1", Port = ports[["job"]], Pid = pids[["job"]])
  jc_session(paths, sessions, ids[["job"]], server("job", Started = ago(3), Job = job))
  terminal_path <- file.path(sessions, ids[["terminal"]])
  dir.create(file.path(terminal_path, "logs"), recursive = TRUE)
  writeLines(c(paste("pid:", pids[["terminal"]]), "host: 127.0.0.1", paste("port:", ports[["terminal"]]),
               sprintf("url: http://127.0.0.1:%d/", ports[["terminal"]])),
             file.path(terminal_path, "logs", "server-info.log"))
  jc_session(paths, sessions, ids[["alone"]], server("alone", Started = ago(3)))
  # A young session, and an old one whose job is starting it again (its
  # runner lives): neither is stopped
  jc_session(paths, sessions, ids[["young"]], c(Status = "starting", Pid = "900031", Host = "127.0.0.1",
                                                Port = free_port(), Started = ago(1)))
  starting <- jc_job(paths, "rave_session", SessionId = ids[["starting"]],
                     SessionPath = file.path(sessions, ids[["starting"]]), RunnerPid = "900041")
  jc_session(paths, sessions, ids[["starting"]], c(Status = "running", Pid = "900042", Host = "127.0.0.1",
                                                   Port = free_port(), Started = ago(3), Job = starting))
  real <- ravemanager:::process_command_table()
  table <- rbind(
    real[real$pid %in% c(Sys.getpid(), pids), , drop = FALSE],
    jc_table(c(900031, 900041, 900042), c(jc_session_command(ids[["young"]]), jc_runner_command(starting),
                                          jc_session_command(ids[["starting"]])))[-1, , drop = FALSE]
  )
  young_server <- jc_server(paths, ids[["young"]])
  starting_server <- jc_server(paths, ids[["starting"]])

  # The session from Terminal has run 3 days, by its process's elapsed time
  ps_value <- ravemanager:::ps_value
  testthat::local_mocked_bindings(ps_value = function(pid, field) {
    if (identical(field, "etime") && identical(suppressWarnings(as.integer(pid)), pids[["terminal"]])) {
      return("3-00:00:00")
    }
    ps_value(pid, field)
  })

  lines <- ravemanager:::job_sweep(max_days = 2, keep_days = 0, paths = paths, now = now, table = table,
                                   profiles = profiles)
  expect_identical(sort(as.character(lines)), sort(c(
    sprintf("Stopped %s (%s): it ran more than 2 days.", ids[["job"]], job),
    sprintf("Stopped %s: it ran more than 2 days.", ids[["terminal"]]),
    sprintf("Stopped %s: it ran more than 2 days.", ids[["alone"]])
  )))
  expect_identical(attr(lines, "failed"), c(FALSE, FALSE, FALSE))
  expect_true(jc_wait_for(function() !with_job$is_alive() && !terminal$is_alive() && !alone$is_alive(), 10))
  record <- ravemanager:::job_read(job, paths)
  expect_identical(record[["StoppedBy"]], "age limit")
  view <- ravemanager:::job_view(record, ravemanager:::process_command_table(), paths)
  expect_identical(view[c("status", "stopped_by")], list(status = "stopped", stopped_by = "age limit"))
  for (name in c("job", "alone")) {
    expect_identical(jc_server(paths, ids[[name]])[c("Status", "ExitStatus")], c(Status = "stopped", ExitStatus = ""))
  }
  expect_false(file.exists(file.path(ravemanager:::session_log_dir(ids[["terminal"]], paths), "server.dcf")))
  expect_identical(jc_server(paths, ids[["young"]]), young_server)
  expect_identical(jc_server(paths, ids[["starting"]]), starting_server)
  expect_false("StopRequested" %in% names(ravemanager:::job_read(starting, paths)))

  # A second sweep at the same time, with the same table: nothing to stop,
  # and no signal sent
  signals <- list()
  testthat::local_mocked_bindings(send_signal = function(signal, targets) {
    signals[[length(signals) + 1L]] <<- c(signal, targets)
    invisible()
  })
  expect_identical(as.character(ravemanager:::job_sweep(2, 0, paths, now, table, profiles)), character())
  expect_length(signals, 0L)
})

test_that("a server.dcf whose pid another session's process has taken reads stopped, and neither the sweep nor rave session stop signals that process", {
  jc_skip_processes()
  base <- cli_test_home()
  paths <- jc_paths(base)
  asNamespace("withr")$defer(jc_kill(paths, base))
  root <- file.path(base, "apps rave")
  profile <- jc_profile(root)
  sessions <- jc_sessions(profile)
  profiles <- jc_profiles(profile)
  now <- Sys.time()
  marker <- ravemanager:::session_marker_prefix
  stale <- jc_session_id(1)
  other <- jc_session_id(2)
  port <- free_port()
  # A session that runs: as `rave start --session <id>`, its R holds the
  # build marker and its own id, `other`
  process <- jc_session_process(port, base, other)
  expect_true(jc_wait_for(function() ravemanager:::port_accepts(port), 30))
  pid <- process$get_pid()
  record <- function(...) {
    c(Status = "running", Pid = pid, Host = "127.0.0.1", Port = port, URL = sprintf("http://127.0.0.1:%d/", port),
      ...)
  }
  # Its own record, young; and the record of a session of no job that a crash
  # left saying running 3 days ago, whose Pid the running one has taken
  jc_session(paths, sessions, other, record(Started = ravemanager:::iso_time(now - 60)))
  stale_path <- jc_session(paths, sessions, stale, record(Started = ravemanager:::iso_time(now - 3 * 86400)))
  stale_file <- file.path(ravemanager:::session_log_dir(stale, paths), "server.dcf")
  before <- readLines(stale_file)

  # The pid holds the marker but not the stale id: that session is stopped,
  # with ps or with a table; the running session is its own
  table <- ravemanager:::process_command_table()
  expect_identical(as.character(ravemanager:::session_status(stale, stale_path, paths, marker)), "stopped")
  expect_identical(as.character(ravemanager:::session_status(stale, stale_path, paths, marker, table)), "stopped")
  listed <- ravemanager:::session_list_all(paths, profiles, table)
  expect_identical(listed$status[match(c(stale, other), listed$id)], c("stopped", "running"))

  # The age limit leaves the process alone: no signal is sent (each is only
  # noted here, so that each step shows what it would signal)
  signals <- list()
  testthat::local_mocked_bindings(send_signal = function(signal, targets) {
    signals[[length(signals) + 1L]] <<- c(signal, targets)
    invisible()
  })
  lines <- ravemanager:::job_sweep(max_days = 2, keep_days = 0, paths = paths, now = now, table = table,
                                   profiles = profiles)
  expect_identical(as.character(lines), character())
  expect_length(signals, 0L)
  expect_true(process$is_alive())
  expect_identical(readLines(stale_file), before)

  # So does `rave session stop <the stale id>`
  messages <- character()
  out <- withCallingHandlers(
    capture.output(status <- ravemanager:::session_stop_command(stale, root, paths, profile, wait = 2)),
    message = function(m) {
      messages <<- c(messages, sub("\n$", "", conditionMessage(m)))
      invokeRestart("muffleMessage")
    }
  )
  expect_identical(list(status, out, messages), list(0L, paste(stale, "is not running"), character()))
  expect_length(signals, 0L)
  expect_true(process$is_alive())
  expect_identical(readLines(stale_file), before)

  # The stale session can be deleted; the running one and its folders stay
  expect_identical(ravemanager:::session_delete(stale, paths, ravemanager:::process_command_table(), profiles),
                   list(ok = TRUE, text = sprintf("Deleted %s.", stale)))
  expect_false(dir.exists(stale_path))
  expect_true(process$is_alive())
  expect_true(dir.exists(ravemanager:::session_log_dir(other, paths)))
})

test_that("job stop of a queued job stops a command its runner recorded after the stop was asked", {
  jc_skip_processes()
  base <- cli_test_home()
  paths <- jc_paths(base)
  asNamespace("withr")$defer(jc_kill(paths, base))
  job <- jc_job(paths, "update_snippets")
  dir <- ravemanager:::job_dir(job, paths)
  spawned <- file.path(base, "spawned pid")
  runner <- jc_runner_double(job, base, log = file.path(dir, "output.log"), spawned = spawned,
                             record = file.path(dir, "job.dcf"))
  ravemanager:::job_update(job, c(RunnerPid = runner$get_pid()), paths)
  expect_identical(as.character(jc_status(job, paths)), "queued")

  expect_identical(ravemanager:::job_stop(job, paths = paths, wait = 5), list(ok = TRUE, text = paste("Stopped", job)))
  pid <- as.integer(readLines(spawned))
  # The runner recorded the command it spawned once it was told to stop
  expect_identical(jc_field(job, paths, "Pid"), as.character(pid))
  expect_false(runner$is_alive())
  expect_false(ravemanager:::process_alive(pid))
  expect_identical(as.character(jc_status(job, paths)), "stopped")
  expect_identical(jc_field(job, paths, "StoppedBy"), "you")
})

test_that("job stop finds a command no record names by its --log <jobs>/<job>/output.log", {
  jc_skip_processes()
  base <- cli_test_home()
  paths <- jc_paths(base)
  asNamespace("withr")$defer(jc_kill(paths, base))
  job <- jc_job(paths, "update_snippets")
  spawned <- file.path(base, "spawned pid")
  # The runner spawns its command and ends before it records it
  runner <- jc_runner_double(job, base, log = file.path(ravemanager:::job_dir(job, paths), "output.log"),
                             spawned = spawned)
  ravemanager:::job_update(job, c(RunnerPid = runner$get_pid()), paths)
  expect_identical(as.character(jc_status(job, paths)), "queued")

  expect_identical(ravemanager:::job_stop(job, paths = paths, wait = 5), list(ok = TRUE, text = paste("Stopped", job)))
  pid <- as.integer(readLines(spawned))
  expect_identical(jc_field(job, paths, "Pid"), "")
  expect_false(runner$is_alive())
  expect_false(ravemanager:::process_alive(pid))
  expect_identical(as.character(jc_status(job, paths)), "stopped")
})

test_that("job stop never signals the stopper or its ancestors, though their command lines hold the job's --log", {
  jc_skip_processes()
  base <- cli_test_home()
  home <- file.path(base, "home with space")
  paths <- jc_paths(base)
  asNamespace("withr")$defer(jc_kill(paths, base))
  job <- jc_job(paths, "update_snippets")
  log <- file.path(ravemanager:::job_dir(job, paths), "output.log")
  runner <- jc_runner_double(job, base)
  ravemanager:::job_update(job, c(RunnerPid = runner$get_pid()), paths)
  # A command of the job that no record names
  command <- jc_double(c("rave", "--log", log, "snippets", "update"))

  out <- file.path(base, "stopper said")
  stopper <- jc_stopper(job, paths, home, out)
  stopper$wait(120000)
  said <- stopper$read_all_output()
  expect_identical(stopper$get_exit_status(), 0L, info = said)
  expect_identical(readLines(out), c(paste("Stopped", job), "TRUE"), info = said)
  expect_false(command$is_alive())
  expect_false(runner$is_alive())

  # A stopper that is the job's own command (its bash is the job's Pid, and
  # runs it): that process is never signalled, and the stop says so
  job2 <- jc_job(paths, "update_snippets")
  out2 <- file.path(base, "stopper 2 said")
  stopper2 <- jc_stopper(job2, paths, home, out2, own = TRUE)
  stopper2$wait(120000)
  said <- stopper2$read_all_output()
  expect_identical(stopper2$get_exit_status(), 0L, info = said)
  expect_identical(jc_field(job2, paths, "Pid"), as.character(stopper2$get_pid()))
  expect_identical(readLines(out2), c(sprintf("Could not stop %s (process %d)", job2, stopper2$get_pid()), "FALSE"),
                   info = said)
})

test_that("job stop never signals a rave job wait or a rave job log --follow of the job", {
  jc_skip_processes()
  base <- cli_test_home()
  paths <- jc_paths(base)
  asNamespace("withr")$defer(jc_kill(paths, base))
  job <- jc_job(paths, "update_snippets")
  log <- file.path(ravemanager:::job_dir(job, paths), "output.log")
  writeLines("ran snippets update", log)
  waiting <- jc_double(c("rave", "job", "wait", job))
  # `rave job log --follow` runs tail on macOS; on Windows it is itself
  following <- if (test_on_windows()) {
    jc_double(c("rave", "job", "log", "--follow", job))
  } else {
    asNamespace("processx")$process$new("/usr/bin/tail", c("-n", "+1", "-f", log))
  }
  # The same with the job's output.log after --log
  waiting_logged <- jc_double(c("rave", "--log", log, "job", "wait", job))
  following_logged <- jc_double(c("rave", "--log", log, "job", "log", "--follow", job))
  # As if the pids of the job's runner and command had been taken over by them
  ravemanager:::job_update(job, c(RunnerPid = waiting$get_pid(), Pid = following$get_pid(), Log = log), paths)
  expect_true(jc_wait_for(function() identical(as.character(jc_status(job, paths)), "running"), 10))

  expect_identical(ravemanager:::job_stop(job, paths = paths, wait = 2), list(ok = TRUE, text = paste("Stopped", job)))
  for (process in list(waiting, following, waiting_logged, following_logged)) {
    expect_true(process$is_alive())
  }
})

test_that("job stop of a session job stops the session its runner spawned, recorded or not, and spares a job wait", {
  jc_skip_processes()
  base <- cli_test_home()
  paths <- jc_paths(base)
  asNamespace("withr")$defer(jc_kill(paths, base))
  sessions <- file.path(base, "sessions")

  # No Pid recorded: the session is the process with `start --session <id>`.
  # Its server.dcf, from an earlier start, says stopped, and stays so.
  id <- jc_session_id(1)
  path <- jc_session(paths, sessions, id)
  job <- jc_job(paths, "rave_session", SessionId = id, SessionPath = path)
  ravemanager:::write_state_dcf(file.path(ravemanager:::session_log_dir(id, paths), "server.dcf"), c(
    SessionId = id, Status = "stopped", Pid = "900071", Port = "1", ExitStatus = "", Finished = "2026-12-15T10:00:00-05:00",
    Job = job
  ))
  server_file <- file.path(ravemanager:::session_log_dir(id, paths), "server.dcf")
  before <- readLines(server_file)
  spawned <- file.path(base, "spawned pid")
  runner <- jc_runner_double(job, base, session = id, spawned = spawned)
  ravemanager:::job_update(job, c(RunnerPid = runner$get_pid()), paths)
  waiting <- jc_double(c("rave", "job", "wait", job, "start", "--session", id))
  expect_identical(as.character(jc_status(job, paths)), "starting")

  expect_identical(ravemanager:::job_stop(job, paths = paths, wait = 5), list(ok = TRUE, text = paste("Stopped", job)))
  pid <- as.integer(readLines(spawned))
  expect_false(ravemanager:::process_alive(pid))
  expect_false(runner$is_alive())
  expect_true(waiting$is_alive())
  expect_identical(readLines(server_file), before)
  expect_identical(as.character(jc_status(job, paths)), "stopped")

  # A Pid recorded once the stop was asked: that process, by the session id;
  # server.dcf said starting, and now says stopped
  id2 <- jc_session_id(2)
  path2 <- jc_session(paths, sessions, id2)
  job2 <- jc_job(paths, "rave_session", SessionId = id2, SessionPath = path2)
  ravemanager:::write_session_record(paths, id2, c(Status = "starting", Host = "127.0.0.1", Port = "1", Job = job2))
  spawned2 <- file.path(base, "spawned pid 2")
  runner2 <- jc_runner_double(job2, base, session = id2, spawned = spawned2,
                              record = file.path(ravemanager:::job_dir(job2, paths), "job.dcf"))
  ravemanager:::job_update(job2, c(RunnerPid = runner2$get_pid()), paths)
  expect_identical(as.character(jc_status(job2, paths)), "starting")

  expect_identical(ravemanager:::job_stop(job2, paths = paths, wait = 5), list(ok = TRUE, text = paste("Stopped", job2)))
  pid2 <- as.integer(readLines(spawned2))
  expect_identical(jc_field(job2, paths, "Pid"), as.character(pid2))
  expect_false(ravemanager:::process_alive(pid2))
  expect_false(runner2$is_alive())
  server <- jc_server(paths, id2)
  expect_identical(server[c("Status", "ExitStatus", "Job")], c(Status = "stopped", ExitStatus = "", Job = job2))
  expect_true(nzchar(server[["Stopped"]]) && nzchar(server[["Finished"]]))
  expect_identical(as.character(jc_status(job2, paths)), "stopped")
  expect_true(waiting$is_alive())
})

# ---- Real runners --------------------------------------------------------------

test_that("job stop stops a queued job's runner, a running command's tree and a session, and says so", {
  fx <- jc_fixture()
  asNamespace("withr")$local_envvar(FAKE_RAVE_SLEEP = "60")
  # A command that runs (it sleeps), a job queued behind it, and a session
  running <- jc_started(jc_start(fx, "update_snippets"))
  expect_true(jc_wait_for(function() identical(as.character(jc_status(running, fx$paths)), "running"), 60))
  queued <- jc_started(jc_start(fx, "install", "r-foo"))
  expect_true(jc_wait_for(function() jc_waits_for(queued, running, fx$paths), 60))
  r <- jc_start(fx, "rave_session", options = c(paste0("--port=", free_port()), "--wait"))
  expect_identical(r[c("status", "messages")], list(status = 0L, messages = character()))
  session_job <- r$out[[1]]
  expect_identical(as.character(jc_status(session_job, fx$paths)), "running")

  table <- ravemanager:::process_table()
  tree <- ravemanager:::session_process_set(as.integer(jc_field(running, fx$paths, "Pid")), table)
  expect_gte(length(tree), 3L)
  starts <- table$start[match(tree, table$pid)]
  queued_runner <- as.integer(jc_field(queued, fx$paths, "RunnerPid"))
  session <- jc_field(session_job, fx$paths, "SessionId")
  session_pid <- as.integer(jc_field(session_job, fx$paths, "Pid"))

  # The queued one first: once the running one ends, it would start
  r <- jc_cli(c("job", "stop", queued, running, session_job), fx$paths, fx$root, fx$script)
  expect_identical(r, list(status = 0L, out = paste("Stopped", c(queued, running, session_job)),
                           messages = character()))

  expect_false(ravemanager:::job_process_alive(queued_runner, queued, ravemanager:::process_command_table()))
  expect_identical(jc_field(queued, fx$paths, "Pid"), "")
  expect_false(file.exists(file.path(ravemanager:::job_dir(queued, fx$paths), "output.log")))
  expect_false(any(vapply(seq_along(tree), function(i) {
    ravemanager:::process_still_runs(tree[[i]], starts[[i]])
  }, NA)))
  expect_false(ravemanager:::process_alive(session_pid))
  server <- jc_server(fx$paths, session)
  expect_identical(server[c("Status", "ExitStatus", "Job")], c(Status = "stopped", ExitStatus = "", Job = session_job))
  expect_true(nzchar(server[["Stopped"]]) && nzchar(server[["Finished"]]))
  for (job in c(queued, running, session_job)) {
    view <- ravemanager:::job_view(ravemanager:::job_read(job, fx$paths), ravemanager:::process_command_table(),
                                   fx$paths)
    expect_identical(view[c("status", "stopped_by")], list(status = "stopped", stopped_by = "you"), info = job)
  }
  expect_false(jc_lives(c(queued, running, session_job, session)))
})

test_that("job stop refuses a running install without --force, and --all skips it", {
  skip_if_not_installed("jsonlite")
  fx <- jc_fixture()
  asNamespace("withr")$local_envvar(FAKE_RAVE_SLEEP = "60")
  install <- jc_started(jc_start(fx, "install", "r-foo", options = "--owner=bob"))
  expect_true(jc_wait_for(function() identical(as.character(jc_status(install, fx$paths)), "running"), 60))
  queued <- jc_started(jc_start(fx, "update_snippets", options = "--owner=alice"))
  expect_true(jc_wait_for(function() jc_waits_for(queued, install, fx$paths), 60))
  refusal <- paste(install, "is changing packages: stop it with --force.",
                   "A library or Python environment left half-changed breaks RAVE.")
  stop_cli <- function(...) jc_cli(c("job", "stop", ...), fx$paths, fx$root, fx$script)
  none <- character()

  expect_identical(stop_cli(install), list(status = 1L, out = none, messages = refusal))
  expect_false("StopRequested" %in% names(ravemanager:::job_read(install, fx$paths)))
  expect_identical(as.character(jc_status(install, fx$paths)), "running")

  # --owner picks one owner's jobs, and --by is who stopped them
  expect_identical(stop_cli("--all", "--owner=nobody"), list(status = 0L, out = "No running jobs.", messages = none))
  expect_identical(stop_cli("--all", "--owner=alice", "--by=carol"),
                   list(status = 0L, out = paste("Stopped", queued), messages = none))
  shown <- jc_cli(c("job", "show", queued, "--json"), fx$paths, fx$root, fx$script)
  expect_identical(shown$status, 0L)
  view <- asNamespace("jsonlite")$fromJSON(shown$out)
  expect_identical(view[c("status", "stopped_by")], list(status = "stopped", stopped_by = "carol"))
  expect_identical(jc_field(queued, fx$paths, "Pid"), "")

  # --all skips the install that runs, and says why
  expect_identical(stop_cli("--all"), list(status = 0L, out = none, messages = refusal))
  expect_identical(as.character(jc_status(install, fx$paths)), "running")

  pid <- as.integer(jc_field(install, fx$paths, "Pid"))
  expect_identical(stop_cli("--force", install), list(status = 0L, out = paste("Stopped", install), messages = none))
  expect_identical(as.character(jc_status(install, fx$paths)), "stopped")
  expect_false(ravemanager:::process_alive(pid))
  expect_identical(jc_field(install, fx$paths, "StoppedBy"), "you")
  expect_false(jc_lives(c(install, queued)))
})

test_that("a session job whose runner is stopped during its port wait ends with the job stopped, server.dcf stopped, and no process of the test left", {
  fx <- jc_fixture()
  # Its R has the session marker but never listens: the runner waits for
  # the port until it is stopped
  asNamespace("withr")$local_envvar(FAKE_RAVE_START = "silent")
  in_port_wait <- function(job) {
    session <- jc_field(job, fx$paths, "SessionId")
    nzchar(session) && identical(ravemanager:::state_field(jc_server(fx$paths, session), "Status"), "starting")
  }
  ended <- function(job, stopped_field = TRUE) {
    session <- jc_field(job, fx$paths, "SessionId")
    server <- jc_server(fx$paths, session)
    expect_identical(server[c("Status", "ExitStatus", "Job")], c(Status = "stopped", ExitStatus = "", Job = job))
    expect_true(nzchar(server[["Finished"]]))
    if (stopped_field) {
      expect_true(nzchar(server[["Stopped"]]))
    }
    expect_identical(as.character(jc_status(job, fx$paths)), "stopped")
    expect_false(jc_lives(c(job, session)))
  }

  # A runner that cannot look at its record again (SIGSTOP; suspended on
  # Windows): the stop ends it, stops the session and writes server.dcf itself
  job <- jc_started(jc_start(fx, "rave_session", options = paste0("--port=", free_port())))
  expect_true(jc_wait_for(function() in_port_wait(job), 60))
  runner <- as.integer(jc_field(job, fx$paths, "RunnerPid"))
  expect_true(ravemanager:::job_process_alive(runner, job, ravemanager:::process_command_table()))
  suspend_process(runner)
  expect_identical(ravemanager:::job_stop(job, paths = fx$paths, wait = 2),
                   list(ok = TRUE, text = paste("Stopped", job)))
  ended(job)

  # The same through `rave job stop`, with a runner that runs
  job <- jc_started(jc_start(fx, "rave_session", options = paste0("--port=", free_port())))
  expect_true(jc_wait_for(function() in_port_wait(job), 60))
  expect_identical(jc_cli(c("job", "stop", job), fx$paths, fx$root, fx$script),
                   list(status = 0L, out = paste("Stopped", job), messages = character()))
  ended(job, stopped_field = FALSE)
})
