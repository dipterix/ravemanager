# The runner of a change job (R/cli-job-runner.R) and `rave job start` and
# `rave job wait` (R/cli-job-commands.R). The first tests use tables made by
# hand and stand-ins, and start no process. The tests after them run jobs end
# to end: each job's runner is a child R running this package's code, and
# its `rave` is fake_rave() (helper-cli.R). Everything lives in a scratch HOME
# named "home with space", and each test kills, with its group, every process
# it started that still runs.


# A scratch rave_paths() under a HOME, "home with space", in `base`
runner_test_paths <- function(base = cli_test_home()) {
  home <- file.path(base, "home with space")
  dir.create(home)
  ravemanager:::rave_paths(home = home)
}

# A process table as process_command_table() gives it, with this R in it
# unless `self` is FALSE: a real table always lists the R that reads it
runner_table <- function(pid = integer(), command = character(), self = TRUE) {
  if (self) {
    pid <- c(Sys.getpid(), pid)
    command <- c("/R/bin/exec/R (this test)", command)
  }
  data.frame(
    pid = as.integer(pid), uid = rep(501L, length(pid)), command = as.character(command),
    stringsAsFactors = FALSE
  )
}

# The command line of a job's runner, and of the `rave` a change job runs
runner_command <- function(job) {
  sprintf("/R/bin/exec/R --no-echo --no-restore --no-init-file -e code --args job-runner %s /apps rave /apps rave/bin/rave /lib", job)
}
rave_command <- function(job, paths) {
  sprintf("/bin/bash /apps rave/bin/rave --log %s/%s/output.log --profile=/p.dcf install r-foo", paths$jobs, job)
}

# A stand-in for job_new_id() that hands out `ids` in turn
mock_job_ids <- function(ids, env = parent.frame()) {
  testthat::local_mocked_bindings(job_new_id = function(time = Sys.time()) {
    id <- ids[[1]]
    ids <<- ids[-1]
    id
  }, .env = env)
}

# A context as cli_command() makes it, with `profile` given as --profile
runner_test_ctx <- function(paths, profile = "") {
  list(
    root = "/apps rave", script = "/apps rave/r4.6/bin/rave", build = "/apps rave/r4.6", paths = paths,
    profile_given = profile, json = FALSE, owner = "alice"
  )
}

# A pkg profile under `dir` that `rave` takes: one with a library holding
# ravemanager and rave (check_profile(require_library = TRUE))
usable_profile <- function(dir) {
  library <- file.path(dir, "library")
  for (pkg in c("ravemanager", "rave")) {
    dir.create(file.path(library, pkg), recursive = TRUE)
    writeLines(paste("Package:", pkg), file.path(library, pkg, "DESCRIPTION"))
  }
  make_test_profile(dir, extra = list("paths/library" = library))
}

# `rave <args>` through cli_command(), as bin/rave runs it: the exit status,
# the lines printed and the messages
job_cli <- function(args, paths, root = "/apps rave", script = "script") {
  status <- NULL
  messages <- character()
  out <- withCallingHandlers(
    capture.output(status <- ravemanager:::cli_command(args, root, script, paths = paths)),
    message = function(m) {
      messages <<- c(messages, conditionMessage(m))
      invokeRestart("muffleMessage")
    }
  )
  list(status = status, out = out, messages = messages)
}

# TRUE once `condition()` is TRUE, FALSE when `seconds` pass first
wait_for <- function(condition, seconds) {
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

# ---- The queue, the runner's steps, job_start() and job_wait() ------------

test_that("job_queue_ahead() names the live jobs made before a job, oldest first, of the types that queue", {
  paths <- runner_test_paths()
  made <- Sys.time() - 5
  # The ids share one second and sort the other way round from the order the
  # jobs are made in: the order can only come from CreatedAt
  mock_job_ids(paste0("job-", format(made, "%y%m%d-%H%M%S"), "-", strrep(rev(LETTERS)[1:10], 4)))
  n <- 0L
  make <- function(type, ...) {
    n <<- n + 1L
    ravemanager:::job_create(type, fields = c(...), paths = paths, time = made + n / 10)
  }
  a <- make("install", RunnerPid = "101")
  b <- make("update", Pid = "202")
  s <- make("rave_session", RunnerPid = "303")
  d <- make("install", RunnerPid = "404")
  e <- make("add_subject", Pid = "505", Log = file.path(paths$jobs, "e.log"))
  f <- make("a_later_type", RunnerPid = "606")
  g <- make("install", Pid = "707", StopRequested = "2026-12-16T14:30:07-05:00")
  fresh <- make("update_snippets")
  job <- make("install", RunnerPid = "808")
  k <- make("install", RunnerPid = "909")
  writeLines("# finished 2026-12-16T14:30:07-05:00, exit status 0, 1 s", file.path(paths$jobs, "e.log"))
  table <- runner_table(
    c(101, 202, 303, 505, 606, 707, 808, 909),
    c(runner_command(a), rave_command(b, paths), runner_command(s), "/usr/bin/vim notes", runner_command(f),
      rave_command(g, paths), runner_command(job), runner_command(k))
  )
  # a queued, b running, f queued (a type this ravemanager does not know
  # queues), g stopping, fresh queued (its runner is not recorded yet); s is a
  # session (it does not queue), d failed, e done; k was made after
  expect_identical(ravemanager:::job_queue_ahead(job, paths, table), c(a, b, f, g, fresh))
  expect_identical(ravemanager:::job_queue_ahead(k, paths, table), c(a, b, f, g, fresh, job))
  expect_identical(ravemanager:::job_queue_ahead(a, paths, table), character())
  expect_identical(ravemanager:::job_queue_ahead(b, paths, table), a)
  expect_error(ravemanager:::job_queue_ahead("job-261216-143005-NONE", paths, table), "no job job-261216-143005-NONE",
               fixed = TRUE)
})

test_that("job_queue_ahead() reads the records before the table, and does not trust a table without this R", {
  paths <- runner_test_paths()
  a <- ravemanager:::job_create("install", paths = paths)
  b <- ravemanager:::job_create("install", paths = paths, time = Sys.time() + 0.1)
  real_read <- ravemanager:::job_read
  reads <- character()
  table <- runner_table()
  testthat::local_mocked_bindings(
    job_read = function(job, paths) {
      reads <<- c(reads, job)
      real_read(job, paths)
    },
    process_command_table = function() {
      reads <<- c(reads, "table")
      table
    }
  )
  expect_identical(ravemanager:::job_queue_ahead(b, paths), a)
  expect_length(reads, 3L)
  expect_identical(sort(reads[-3]), sort(c(a, b)))
  expect_identical(reads[[3]], "table")

  # A table without this R: `ps` failed, and the queue is not known
  table <- runner_table(self = FALSE)
  expect_identical(ravemanager:::job_queue_ahead(b, paths), NA_character_)
  expect_identical(ravemanager:::job_queue_ahead(b, paths, runner_table(1, "/sbin/launchd", self = FALSE)), NA_character_)
  # Nothing made before: nothing ahead, and no table is read
  reads <- character()
  expect_identical(ravemanager:::job_queue_ahead(a, paths), character())
  expect_false("table" %in% reads)
})

test_that("job_run_command() waits its turn, says whom it waits for, and then spawns rave and records it at once", {
  paths <- runner_test_paths()
  job <- ravemanager:::job_create("install", fields = c(Profile = "/p q.dcf"), words = c("install", "r-foo"),
                                  paths = paths)
  dir <- ravemanager:::job_dir(job, paths)
  start_log <- file.path(dir, "start.log")
  record <- ravemanager:::job_update(job, c(StartLog = start_log, RunnerPid = "101"), paths)
  # What the queue says on each check: NA is a table it cannot trust. Its
  # turn comes on two empty checks in a row; an NA or a job between them
  # starts the count again.
  queue <- list(
    c("job-A", "job-B"), c("job-B", "job-A"), NA_character_, "job-B", character(), "job-B", character(),
    NA_character_, character(), character()
  )
  checks <- 0L
  spawned <- list()
  updates <- list()
  real_update <- ravemanager:::job_update
  testthat::local_mocked_bindings(
    job_queue_ahead = function(job, paths = rave_paths(), table = process_command_table()) {
      checks <<- checks + 1L
      ahead <- queue[[1]]
      queue <<- queue[-1]
      ahead
    },
    job_spawn_rave = function(script, words, log, profile, env = character()) {
      spawned[[length(spawned) + 1L]] <<- list(script = script, words = words, log = log, profile = profile)
      list(get_pid = function() 4242L)
    },
    job_update = function(job, fields, paths = rave_paths()) {
      updates[[length(updates) + 1L]] <<- fields
      real_update(job, fields, paths)
    }
  )
  before <- Sys.time()
  ravemanager:::job_run_command(job, record, "/apps rave/bin/rave", paths, poll = 0.01)
  expect_identical(checks, 10L)
  # A line each time the set changes; none for a table it cannot trust
  expect_identical(readLines(start_log), c("Waiting for job-A, job-B to end.", "Waiting for job-B to end."))
  log <- file.path(dir, "output.log")
  expect_identical(spawned, list(list(
    script = "/apps rave/bin/rave", words = c("install", "r-foo"), log = log, profile = "/p q.dcf"
  )))
  # Pid, Started and Log in one write
  expect_length(updates, 1L)
  expect_identical(names(updates[[1]]), c("Pid", "Started", "Log"))
  record <- ravemanager:::job_read(job, paths)
  expect_identical(record[c("Pid", "Log")], c(Pid = "4242", Log = log))
  started <- as.numeric(ravemanager:::parse_iso_time(record[["Started"]]))
  expect_true(started >= floor(as.numeric(before)) && started <= as.numeric(Sys.time()))
})

test_that("job_run_command() ends without running anything once a stop is asked, also on a table it cannot trust", {
  paths <- runner_test_paths()
  job <- ravemanager:::job_create("install", fields = c(Profile = "/p.dcf"), words = c("install", "r-foo"),
                                  paths = paths)
  start_log <- file.path(ravemanager:::job_dir(job, paths), "start.log")
  record <- ravemanager:::job_update(job, c(StartLog = start_log, RunnerPid = "101"), paths)
  real_update <- ravemanager:::job_update
  checks <- 0L
  answer <- "job-A"
  testthat::local_mocked_bindings(
    job_queue_ahead = function(job, paths = rave_paths(), table = process_command_table()) {
      checks <<- checks + 1L
      if (checks == 3L) {
        real_update(job, c(StopRequested = "2026-12-16T14:30:07-05:00"), paths)
      }
      answer
    },
    job_spawn_rave = function(...) stop("nothing may run")
  )
  ravemanager:::job_run_command(job, record, "/apps rave/bin/rave", paths, poll = 0.01)
  expect_identical(checks, 3L)
  expect_identical(readLines(start_log), "Waiting for job-A to end.")
  expect_false("Pid" %in% names(ravemanager:::job_read(job, paths)))

  # A table it never trusts: it waits, says nothing, and never runs
  job <- ravemanager:::job_create("install", fields = c(Profile = "/p.dcf"), paths = paths)
  start_log <- file.path(ravemanager:::job_dir(job, paths), "start.log")
  record <- ravemanager:::job_update(job, c(StartLog = start_log, RunnerPid = "101"), paths)
  checks <- 0L
  answer <- NA_character_
  ravemanager:::job_run_command(job, record, "/apps rave/bin/rave", paths, poll = 0.01)
  expect_identical(checks, 3L)
  expect_false(file.exists(start_log))
})

test_that("job_runner_main() runs the job's turn and command, records an error as its Error, and ends quietly", {
  paths <- runner_test_paths()
  job <- ravemanager:::job_create("install", fields = c(Profile = "/p.dcf"), paths = paths)
  seen <- NULL
  testthat::local_mocked_bindings(
    job_preload = function(packages = character()) invisible(),
    job_run_command = function(job, record, script, paths = rave_paths(), poll = 1) {
      seen <<- list(job = job, record = record, script = script, paths = paths)
    }
  )
  expect_null(ravemanager:::job_runner_main(job, "/apps rave", "/apps rave/bin/rave", paths))
  expect_identical(seen, list(job = job, record = ravemanager:::job_read(job, paths), script = "/apps rave/bin/rave",
                              paths = paths))

  testthat::local_mocked_bindings(job_preload = function(packages = character()) stop("cannot load processx"))
  expect_silent(ravemanager:::job_runner_main(job, "/apps rave", "/apps rave/bin/rave", paths))
  expect_identical(ravemanager:::job_read(job, paths)[["Error"]], "cannot load processx")
  # Its Error with nothing started: failed at once, not queued
  status <- ravemanager:::job_status(ravemanager:::job_read(job, paths), runner_table(), paths)
  expect_identical(as.character(status), "failed")
  # A job that is gone: the Error cannot be written, and it still ends quietly
  expect_silent(ravemanager:::job_runner_main("job-261216-143005-NONE", "/apps rave", "/apps rave/bin/rave", paths))
})

test_that("job_start() makes the job's record, then spawns its runner and records RunnerPid", {
  base <- cli_test_home()
  paths <- runner_test_paths(base)
  profile <- usable_profile(file.path(base, "apps rave"))
  ctx <- runner_test_ctx(paths, profile)
  spawned <- list()
  testthat::local_mocked_bindings(job_spawn_runner = function(job, root, script, paths = rave_paths()) {
    spawned[[length(spawned) + 1L]] <<- list(job = job, root = root, script = script, paths = paths,
                                              record = ravemanager:::job_read(job, paths))
    4242L
  })
  options <- c(type = "install", owner = "bob", client = "10.0.0.2")
  checked <- ravemanager:::job_check("install", c("r-foo", "r-bar"), options, ctx)
  job <- ravemanager:::job_start("install", checked, options, ctx)
  expect_match(job, ravemanager:::job_id_pattern)
  record <- ravemanager:::job_read(job, paths)
  start_log <- file.path(ravemanager:::job_dir(job, paths), "start.log")
  expect_identical(record[-(3:4)], c(
    Job = job, Type = "install", Title = "Install r-foo r-bar", Owner = "bob", Client = "10.0.0.2",
    Profile = true_path(profile), Command = "rave install r-foo r-bar", Open = "no", StartLog = start_log,
    RunnerPid = "4242"
  ))
  expect_identical(ravemanager:::job_words(job, paths), c("install", "r-foo", "r-bar"))
  # The runner was spawned once, after the record was complete but before it
  # had RunnerPid, with the root, the script and the paths
  expect_length(spawned, 1L)
  expect_identical(spawned[[1]][c("job", "root", "script", "paths")],
                   list(job = job, root = ctx$root, script = ctx$script, paths = paths))
  expect_identical(spawned[[1]]$record, record[names(record) != "RunnerPid"])

  # Without --owner (or with an empty one) the owner is ctx's; no client
  job <- ravemanager:::job_start("update", ravemanager:::job_check("update", character(), c(type = "update"), ctx),
                                 c(type = "update", owner = ""), ctx)
  record <- ravemanager:::job_read(job, paths)
  expect_identical(record[["Owner"]], "alice")
  expect_false("Client" %in% names(record))

  # The check's fields go in, a Command of theirs too; the check's profile is
  # taken as it is, without a check of its own
  broken <- file.path(base, "broken.dcf")
  writeLines("paths/data: /x", broken)
  checked <- list(words = c("start", "--port", "1"), title = "RAVE session",
                  fields = c(Method = "x", Command = "rave start --port 1"), profile = broken)
  job <- ravemanager:::job_start("rave_session", checked, c(type = "rave_session", open = "true"), ctx)
  record <- ravemanager:::job_read(job, paths)
  expect_identical(record[c("Type", "Title", "Profile", "Command", "Open", "Method")], c(
    Type = "rave_session", Title = "RAVE session", Profile = true_path(broken), Command = "rave start --port 1",
    Open = "yes", Method = "x"
  ))
  expect_identical(ravemanager:::job_words(job, paths), c("start", "--port", "1"))
})

test_that("job_start() fails the job at once when its runner cannot start, and says why", {
  base <- cli_test_home()
  paths <- runner_test_paths(base)
  ctx <- runner_test_ctx(paths, usable_profile(file.path(base, "apps rave")))
  testthat::local_mocked_bindings(job_spawn_runner = function(job, root, script, paths = rave_paths()) {
    stop("Rscript is gone")
  })
  checked <- ravemanager:::job_check("update", character(), c(type = "update"), ctx)
  expect_error(
    ravemanager:::job_start("update", checked, c(type = "update"), ctx),
    "^rave job start: job-[0-9]{6}-[0-9]{6}-[A-Z0-9]{4} failed: its runner could not start: Rscript is gone$"
  )
  job <- ravemanager:::job_list_ids(paths)
  expect_length(job, 1L)
  record <- ravemanager:::job_read(job, paths)
  expect_identical(record[["Error"]], "its runner could not start: Rscript is gone")
  expect_false("RunnerPid" %in% names(record))
  # Failed at once: it never holds the queue
  view <- ravemanager:::job_view(record, runner_table(), paths)
  expect_identical(view$status, "failed")
  expect_identical(view$error, "its runner could not start: Rscript is gone")
  later <- ravemanager:::job_create("update", paths = paths, time = Sys.time() + 1)
  expect_identical(ravemanager:::job_queue_ahead(later, paths, runner_table()), character())
})

test_that("job_wait() decides on two settled views in a row, and takes its line from the second", {
  paths <- runner_test_paths()
  job <- ravemanager:::job_create("install", paths = paths)
  view_of <- function(status, type = "install", ...) c(list(job = job, type = type, status = status), list(...))
  views <- list()
  seen <- 0L
  testthat::local_mocked_bindings(
    job_view = function(record, table = process_command_table(), paths = rave_paths(), now = Sys.time()) {
      seen <<- seen + 1L
      view <- views[[1]]
      if (length(views) > 1L) {
        views <<- views[-1]
      }
      view
    },
    process_command_table = function() runner_table()
  )
  wait <- function(..., timeout = Inf) {
    views <<- list(...)
    seen <<- 0L
    ravemanager:::job_wait(job, timeout, paths, poll = 0.01)
  }
  # A stop seen by halves: the command gone but no StopRequested yet, then
  # the stop
  expect_identical(
    wait(view_of("running"), view_of("failed", error = "its command ended without an exit status in its log"),
         view_of("stopped")),
    list(status = 1L, line = paste(job, "was stopped"))
  )
  expect_identical(seen, 3L)
  # A session seen running before its runner recorded the URL
  expect_identical(
    wait(view_of("starting", "rave_session"), view_of("running", "rave_session"),
         view_of("running", "rave_session", url = "http://127.0.0.1:8123/")),
    list(status = 0L, line = paste(job, "runs at http://127.0.0.1:8123/"))
  )
  # Settled, then not: it waits on
  expect_identical(wait(view_of("failed", error = "x"), view_of("running"), view_of("done"), view_of("done")),
                   list(status = 0L, line = paste(job, "is done")))
  expect_identical(seen, 4L)
  expect_identical(
    wait(view_of("failed", error = "its runner did not start"),
         view_of("failed", error = "its command ended with exit status 3")),
    list(status = 1L, line = paste(job, "failed: its command ended with exit status 3"))
  )
  # A session that is stopping is not past starting until it has stopped;
  # one that failed says why
  expect_identical(wait(view_of("stopping", "rave_session"), view_of("stopped", "rave_session"))$line,
                   paste(job, "was stopped"))
  expect_identical(
    wait(view_of("starting", "rave_session"), view_of("failed", "rave_session", error = "port 8123 did not answer")),
    list(status = 1L, line = paste(job, "failed: port 8123 did not answer"))
  )
  # The timeout
  expect_identical(wait(view_of("queued"), timeout = 0.05),
                   list(status = 1L, line = paste(job, "did not finish within 0.05 s")))
  expect_identical(wait(view_of("running"), timeout = 0)$line, paste(job, "did not finish within 0 s"))
})

test_that("job_wait() reads each view's record before its table", {
  paths <- runner_test_paths()
  job <- ravemanager:::job_create("install", fields = c(Pid = "999999"), paths = paths)
  log <- file.path(ravemanager:::job_dir(job, paths), "output.log")
  writeLines("# finished 2026-12-16T14:30:07-05:00, exit status 0, 2 s", log)
  ravemanager:::job_update(job, c(Log = log), paths)
  real_read <- ravemanager:::job_read
  reads <- character()
  testthat::local_mocked_bindings(
    job_read = function(job, paths) {
      reads <<- c(reads, "record")
      real_read(job, paths)
    },
    process_command_table = function() {
      reads <<- c(reads, "table")
      runner_table()
    }
  )
  expect_identical(ravemanager:::job_wait(job, paths = paths, poll = 0.01), list(status = 0L, line = paste(job, "is done")))
  expect_identical(reads, c("record", "table", "record", "table"))
})

test_that("rave job wait prints the line and ends with its status, and refuses what is not a job", {
  base <- cli_test_home()
  paths <- runner_test_paths(base)
  testthat::local_mocked_bindings(process_command_table = function() runner_table())
  done <- ravemanager:::job_create("install", fields = c(Pid = "999999"), paths = paths)
  log <- file.path(ravemanager:::job_dir(done, paths), "output.log")
  writeLines("# finished 2026-12-16T14:30:07-05:00, exit status 0, 2 s", log)
  ravemanager:::job_update(done, c(Log = log), paths)
  queued <- ravemanager:::job_create("install", paths = paths)

  expect_identical(job_cli(c("job", "wait", done), paths), list(status = 0L, out = paste(done, "is done"),
                                                                 messages = character()))
  expect_identical(job_cli(c("job", "wait", queued, "--timeout=0"), paths),
                   list(status = 1L, out = paste(queued, "did not finish within 0 s"), messages = character()))
  expect_identical(job_cli(c("job", "wait", "../x"), paths)$messages, "rave job wait: `../x` is not a job id.\n")
  r <- job_cli(c("job", "wait", "job-261216-143005-NONE"), paths)
  expect_identical(r[c("status", "messages")], list(status = 1L, messages = "rave job wait: no job job-261216-143005-NONE\n"))
  for (timeout in c("--timeout=soon", "--timeout=-1", "--timeout")) {
    r <- job_cli(c("job", "wait", queued, timeout), paths)
    expect_identical(r[c("status", "messages")],
                     list(status = 1L, messages = "rave job wait: --timeout must be a number of seconds.\n"))
  }
  expect_identical(job_cli(c("job", "wait", done, "--json"), paths)$messages,
                   "rave: unknown option --json for job wait.\n")
  # No job, or two: the usage
  script <- usage_script()
  for (args in list(c("job", "wait"), c("job", "wait", done, queued))) {
    expect_identical(job_cli(args, paths, script = script)[c("status", "messages")],
                     list(status = 1L, messages = "Usage: test\n"))
  }
})

test_that("rave job restart refuses what is not a failed job of a type it knows, and makes no job", {
  base <- cli_test_home()
  paths <- runner_test_paths(base)
  testthat::local_mocked_bindings(process_command_table = function() runner_table())
  failed <- ravemanager:::job_create("add_template", fields = c(Error = "boom"), words = c("template", "add", "N27"),
                                     paths = paths)
  done <- ravemanager:::job_create("install", fields = c(Pid = "999999"), words = c("install", "r-foo"), paths = paths)
  log <- file.path(ravemanager:::job_dir(done, paths), "output.log")
  writeLines("# finished 2026-12-16T14:30:07-05:00, exit status 0, 2 s", log)
  ravemanager:::job_update(done, c(Log = log), paths)
  queued <- ravemanager:::job_create("install", words = c("install", "r-foo"), paths = paths)
  session <- ravemanager:::job_create("rave_session", fields = c(Error = "boom"), paths = paths)
  unknown <- ravemanager:::job_create("frobnicate", fields = c(Error = "boom"), words = "frobnicate", paths = paths)
  empty <- ravemanager:::job_create("update", fields = c(Error = "boom"), paths = paths)
  jobs <- ravemanager:::job_list_ids(paths)
  restart <- function(...) job_cli(c("job", "restart", ...), paths)[c("status", "messages")]
  refused <- function(text) list(status = 1L, messages = paste0("rave job restart: ", text, "\n"))

  expect_identical(restart("../x"), refused("`../x` is not a job id."))
  expect_identical(restart("job-261216-143005-NONE"), refused("no job job-261216-143005-NONE"))
  expect_identical(restart(done), refused(paste(done, "has not failed: it is done.")))
  expect_identical(restart(queued), refused(paste(queued, "has not failed: it is queued.")))
  expect_identical(restart(session), refused(paste(
    session, "is a RAVE session's job: start its session again with rave job start --type=rave_session --session=<id>."
  )))
  expect_identical(restart(unknown), refused(paste0(unknown, " is of a type this RAVE does not know: frobnicate.")))
  expect_identical(restart(empty), refused(paste(empty, "has no words to run again.")))
  # Only an install or update takes the options about a RAVE that runs
  expect_identical(restart(failed, "--stop-running"),
                   list(status = 1L, messages = "rave: unknown option --stop-running for job restart.\n"))
  expect_identical(restart(failed, "--wait"),
                   list(status = 1L, messages = "rave: unknown option --wait for job restart.\n"))
  # No job, or two: the usage
  script <- usage_script()
  for (args in list(c("job", "restart"), c("job", "restart", failed, done))) {
    expect_identical(job_cli(args, paths, script = script)[c("status", "messages")],
                     list(status = 1L, messages = "Usage: test\n"))
  }
  expect_identical(ravemanager:::job_list_ids(paths), jobs)
})

# ---- Real runners and processes -------------------------------------------

# Kills, with its group, each runner and command of the jobs under `paths`
# that still runs. A process counts only when its command line holds its
# job's id, so a pid that another program has taken over is never signalled.
kill_job_processes <- function(paths) {
  records <- ravemanager:::job_list_records(paths)
  table <- ravemanager:::process_command_table()
  for (job in names(records)) {
    for (field in c("RunnerPid", "Pid")) {
      pid <- ravemanager:::state_field(records[[job]], field)
      if (ravemanager:::job_process_alive(pid, job, table)) {
        kill_process_group(pid)
      }
    }
  }
}

# A scratch HOME named "home with space" and, beside it, a root "apps rave"
# with a test profile that has a library, and fake_rave() as its bin/rave.
# Until the calling test ends: HOME is the scratch HOME (a runner finds the
# jobs there) and children get this R's libraries (child_vars()), the
# FAKE_RAVE_ and profile variables are unset, and a runner runs this package's
# code (child_package_code()). Then every runner and command of its jobs that
# still runs is killed with its group.
local_job_fixture <- function(env = parent.frame()) {
  skip_on_cran()
  skip_if_no_processes()
  skip_if_not_installed("processx")
  skip_if_not_installed("httpuv")
  base <- cli_test_home()
  home <- file.path(base, "home with space")
  dir.create(home)
  root <- file.path(base, "apps rave")
  profile <- usable_profile(root)
  dir.create(file.path(root, "bin"))
  withr <- asNamespace("withr")
  withr$local_envvar(c(
    child_vars(home), RAVE_PKG_PROFILE = NA, RAVE_PROFILE_PATH = NA, RAVE_PROFILE_STRICT = NA,
    FAKE_RAVE_TRACE = NA, FAKE_RAVE_SLEEP = NA, FAKE_RAVE_STATUS = NA
  ), .local_envir = env)
  withr$local_options(list(ravemanager.job_runner_code = paste0(
    child_package_code(),
    "; ns$job_runner_main(commandArgs(TRUE)[[2]], commandArgs(TRUE)[[3]], commandArgs(TRUE)[[4]])"
  )), .local_envir = env)
  paths <- ravemanager:::rave_paths(home = home)
  withr$defer(kill_job_processes(paths), envir = env)
  list(root = root, script = fake_rave(file.path(root, "bin")), profile = profile, paths = paths,
       trace = file.path(base, "trace.txt"))
}

# `rave job start --type=<type> <words> <options> --profile=<fx's profile>`
# through cli_command(), as job_cli() gives it
start_job <- function(fx, type, ..., options = character()) {
  job_cli(c("job", "start", paste0("--type=", type), ..., options, paste0("--profile=", fx$profile)),
          fx$paths, fx$root, fx$script)
}

# The id `rave job start` printed, once it has ended with status 0 and said
# nothing else
started_job <- function(r) {
  testthat::expect_identical(r[c("status", "messages")], list(status = 0L, messages = character()))
  testthat::expect_length(r$out, 1L)
  r$out[[1]]
}

# The status of job `job` now: its record first, then the table
status_now <- function(job, paths) {
  record <- ravemanager:::job_read(job, paths)
  ravemanager:::job_status(record, ravemanager:::process_command_table(), paths)
}

test_that("job_spawn_runner() starts Rscript with the runner's code and the job's words, detached, logging to runner.log", {
  skip_on_cran()
  skip_if_no_processes()
  skip_if_not_installed("processx")
  base <- cli_test_home()
  paths <- runner_test_paths(base)
  job <- ravemanager:::job_create("install", paths = paths)
  out <- file.path(base, "runner args.txt")
  asNamespace("withr")$local_options(list(ravemanager.job_runner_code = paste(
    "writeLines(commandArgs(TRUE), commandArgs(TRUE)[[4]]); cat('runner output\\n'); Sys.sleep(30)"
  )))
  pid <- ravemanager:::job_spawn_runner(job, "/apps rave", out, paths)
  on.exit(if (ravemanager:::job_process_alive(pid, job, ravemanager:::process_command_table())) {
    kill_process_group(pid)
  }, add = TRUE)
  runner_log <- file.path(ravemanager:::job_dir(job, paths), "runner.log")
  expect_true(wait_for(function() file.exists(out) && identical(readLines(runner_log), "runner output"), 30))
  expect_identical(readLines(out), c("job-runner", job, "/apps rave", out,
                                     dirname(getNamespaceInfo("ravemanager", "path"))))
  # NOTE: OS-specific
  # Its command line holds the job id, and on macOS and Linux it leads a
  # process group of its own: it outlives `rave job start` (the next test)
  expect_true(ravemanager:::job_process_alive(pid, job, ravemanager:::process_command_table()))
  if (!test_on_windows()) {
    expect_identical(as.integer(ravemanager:::ps_value(pid, "pgid")), as.integer(pid))
  }

  # The code a runner runs by default: ravemanager from the library given,
  # then job_runner_main(); never the session marker
  expect_identical(ravemanager:::job_runner_default_code, paste(
    ".libPaths(c(commandArgs(TRUE)[[5]], .libPaths()));",
    "ravemanager:::job_runner_main(commandArgs(TRUE)[[2]], commandArgs(TRUE)[[3]], commandArgs(TRUE)[[4]])"
  ))
  expect_false(grepl(ravemanager:::session_marker_prefix, ravemanager:::job_runner_default_code, fixed = TRUE))
})

test_that("job_spawn_runner() starts the words that detached_command() gives, and returns the runner's pid", {
  skip_on_cran()
  skip_if_no_processes()
  # NOTE: OS-specific
  skip_if(test_on_windows(), "the stand-in for systemd-run is a sh script")
  skip_if_not_installed("processx")
  base <- cli_test_home()
  paths <- runner_test_paths(base)
  job <- ravemanager:::job_create("install", paths = paths)
  # A stand-in for `systemd-run ... --`: it writes its pid to a marker file,
  # then turns into the program it was given, as systemd-run does
  marker <- file.path(base, "wrapper pid.txt")
  wrapper <- file.path(base, "detach wrapper")
  writeLines(c("#!/bin/sh", sprintf("printf '%%s\\n' \"$$\" > %s", shQuote(marker)), 'exec "$@"'), wrapper)
  Sys.chmod(wrapper, "0755", use_umask = FALSE)
  given <- NULL
  testthat::local_mocked_bindings(detached_command = function(command, args) {
    given <<- c(command, args)
    c(wrapper, command, args)
  })
  out <- file.path(base, "runner pid.txt")
  code <- "writeLines(c(Sys.getpid(), commandArgs(TRUE)), commandArgs(TRUE)[[4]]); Sys.sleep(30)"
  asNamespace("withr")$local_options(list(ravemanager.job_runner_code = code))
  pid <- ravemanager:::job_spawn_runner(job, "/apps rave", out, paths)
  on.exit(if (ravemanager:::job_process_alive(pid, job, ravemanager:::process_command_table())) {
    kill_process_group(pid)
  }, add = TRUE)
  lib <- dirname(getNamespaceInfo("ravemanager", "path"))
  expect_identical(given, c(ravemanager:::rscript_program(), "--no-init-file", "-e", code, "job-runner", job,
                            "/apps rave", out, lib))
  expect_true(wait_for(function() file.exists(out) && length(readLines(out, warn = FALSE)) == 6L, 30))
  # The wrapper ran first and turned into the runner: one process, whose pid
  # job_spawn_runner() returned, with the runner's words
  expect_identical(readLines(marker), as.character(pid))
  expect_identical(readLines(out), c(as.character(pid), "job-runner", job, "/apps rave", out, lib))
  expect_true(ravemanager:::job_process_alive(pid, job, ravemanager:::process_command_table()))
})

test_that("a runner outlives the R that started it, and whoever reads that R's output is not kept waiting", {
  skip_on_cran()
  skip_if_no_processes()
  skip_if_not_installed("processx")
  base <- cli_test_home()
  home <- file.path(base, "home with space")
  dir.create(home)
  paths <- ravemanager:::rave_paths(home = home)
  job <- ravemanager:::job_create("install", paths = paths)
  # What `rave job start` does, in an R of its own that then ends: it prints
  # the runner's pid
  code <- paste0(
    child_package_code(), "; options(ravemanager.job_runner_code = 'Sys.sleep(60)'); ",
    sprintf("cat(ns$job_spawn_runner('%s', '/apps rave', '/x', ns$rave_paths(home = %s)))", job, deparse(home))
  )
  starter <- asNamespace("processx")$process$new(
    ravemanager:::rscript_program(), c("--no-init-file", "-e", code), stdout = "|", stderr = "|",
    env = c("current", child_vars(home))
  )
  on.exit(starter$kill(), add = TRUE)
  output <- ""
  read_to_end <- function() {
    output <<- paste0(output, starter$read_output())
    !starter$is_incomplete_output()
  }
  # Its output ends when it ends, as a program that reads it (the launcher)
  # needs: the runner does not hold it open
  expect_true(wait_for(read_to_end, 50), info = output)
  expect_true(wait_for(function() !starter$is_alive(), 10))
  expect_identical(starter$get_exit_status(), 0L, info = starter$read_all_error())
  pid <- as.integer(output)
  on.exit(if (ravemanager:::job_process_alive(pid, job, ravemanager:::process_command_table())) {
    kill_process_group(pid)
  }, add = TRUE)
  expect_true(ravemanager:::job_process_alive(pid, job, ravemanager:::process_command_table()))
})

test_that("job_spawn_rave() runs <script> --log <log> --profile=<profile> <words>, with the variables added", {
  skip_on_cran()
  skip_if_no_processes()
  skip_if_not_installed("processx")
  dir <- file.path(cli_test_home(), "apps rave")
  dir.create(dir)
  withr <- asNamespace("withr")
  if (test_on_windows()) {
    script <- file.path(dir, "rave.py")
    writeLines(c(
      "import os, sys",
      "with open(os.path.join(os.path.dirname(__file__), 'args.txt'), 'w', encoding='utf-8') as out:",
      "    given = [os.environ.get(name, 'unset') for name in ('JOB_TEST_GIVEN', 'JOB_TEST_KEPT')]",
      "    print(*sys.argv[1:], *given, sep='\\n', file=out)"
    ), script)
    withr$local_envvar(RAVE_PYTHON = test_python())
  } else {
    script <- file.path(dir, "rave")
    writeLines(c(
      "#!/bin/bash",
      "out=\"$(dirname \"$0\")/args.txt\"",
      "printf '%s\\n' \"$@\" \"${JOB_TEST_GIVEN:-unset}\" \"${JOB_TEST_KEPT:-unset}\" >\"$out\""
    ), script)
    Sys.chmod(script, "755")
  }
  withr$local_envvar(JOB_TEST_KEPT = "kept", JOB_TEST_GIVEN = NA)
  log <- file.path(dir, "out put.log")
  process <- ravemanager:::job_spawn_rave(script, c("install", "r-a b"), log, "/p q.dcf",
                                          env = c(JOB_TEST_GIVEN = "given"))
  on.exit(if (process$is_alive()) kill_process_group(process$get_pid()), add = TRUE)
  process$wait(10000)
  expect_identical(process$get_exit_status(), 0L)
  expect_identical(readLines(file.path(dir, "args.txt")),
                   c("--log", log, "--profile=/p q.dcf", "install", "r-a b", "given", "kept"))
})

test_that("an install job runs rave --log <job>/output.log --profile=<p> install r-foo and ends done", {
  fx <- local_job_fixture()
  r <- start_job(fx, "install", "r-foo", options = "--wait")
  expect_identical(r[c("status", "messages")], list(status = 0L, messages = character()))
  expect_length(r$out, 2L)
  job <- r$out[[1]]
  expect_match(job, ravemanager:::job_id_pattern)
  expect_identical(r$out[[2]], paste(job, "is done"))
  expect_identical(ravemanager:::job_wait(job, paths = fx$paths, poll = 0.1),
                   list(status = 0L, line = paste(job, "is done")))

  dir <- ravemanager:::job_dir(job, fx$paths)
  log <- file.path(dir, "output.log")
  profile <- true_path(fx$profile)
  record <- ravemanager:::job_read(job, fx$paths)
  expect_identical(record[c("Type", "Title", "Owner", "Profile", "Command", "Open", "StartLog", "Log")], c(
    Type = "install", Title = "Install r-foo", Owner = Sys.info()[["user"]], Profile = profile,
    Command = "rave install r-foo", Open = "no", StartLog = file.path(dir, "start.log"), Log = log
  ))
  lines <- readLines(log)
  expect_length(lines, 3L)
  expect_identical(lines[1:2], c(paste0("# command: rave --profile=", profile, " install r-foo"), "ran install r-foo"))
  expect_match(lines[[3]], "^# finished \\S+, exit status 0, [0-9]+ s$")
  view <- ravemanager:::job_view(record, ravemanager:::process_command_table(), fx$paths)
  expect_identical(view[c("status", "exit_status", "pid", "error")],
                   list(status = "done", exit_status = 0L, pid = as.integer(record[["Pid"]]), error = NULL))
  # Its turn came at once: nothing ahead, so nothing in its start log
  expect_false(file.exists(file.path(dir, "start.log")))
})

test_that("a command that fails makes a failed job with its exit status and its last message", {
  fx <- local_job_fixture()
  skip_if_not_installed("jsonlite")
  # The stand-in prints `ran update`, then exits 1
  asNamespace("withr")$local_envvar(FAKE_RAVE_STATUS = "1")
  r <- start_job(fx, "update", options = "--wait")
  expect_identical(r[c("status", "messages")], list(status = 1L, messages = character()))
  job <- r$out[[1]]
  expect_identical(r$out, c(job, paste(job, "failed: ran update (exit status 1)")))
  view <- ravemanager:::job_view(ravemanager:::job_read(job, fx$paths), ravemanager:::process_command_table(),
                                 fx$paths)
  expect_identical(view[c("status", "exit_status", "error", "command")], list(
    status = "failed", exit_status = 1L, error = "ran update (exit status 1)", command = "rave update"
  ))
  expect_true("ran update" %in% readLines(view$log))
  # The same text in rave job wait, job show and their --json
  expect_identical(job_cli(c("job", "wait", job), fx$paths, fx$root, fx$script)[c("status", "out")],
                   list(status = 1L, out = paste(job, "failed: ran update (exit status 1)")))
  shown <- job_cli(c("job", "show", job), fx$paths, fx$root, fx$script)
  expect_identical(shown$status, 0L)
  expect_identical(shown$out[[length(shown$out)]], "Error: ran update (exit status 1)")
  shown <- job_cli(c("job", "show", job, "--json"), fx$paths, fx$root, fx$script)
  expect_identical(asNamespace("jsonlite")$fromJSON(shown$out)$error, "ran update (exit status 1)")
  listed <- job_cli(c("job", "list", "--json"), fx$paths, fx$root, fx$script)
  expect_identical(asNamespace("jsonlite")$fromJSON(listed$out, simplifyVector = FALSE)[[1]]$error,
                   "ran update (exit status 1)")
})

test_that("rave job start --json prints the job at once, and with --wait one object once it has ended", {
  fx <- local_job_fixture()
  skip_if_not_installed("jsonlite")
  fromJSON <- asNamespace("jsonlite")$fromJSON
  asNamespace("withr")$local_envvar(FAKE_RAVE_STATUS = "3")
  r <- start_job(fx, "use_shared_snippets", options = "--json")
  started <- fromJSON(started_job(r), simplifyVector = FALSE)
  expect_match(started$job, ravemanager:::job_id_pattern)
  expect_identical(started[c("type", "status", "command")],
                   list(type = "use_shared_snippets", status = "queued", command = "rave snippets use-shared"))
  r <- start_job(fx, "update_snippets", options = c("--wait", "--json"))
  expect_identical(r[c("status", "messages")], list(status = 1L, messages = character()))
  expect_length(r$out, 1L)
  ended <- fromJSON(r$out, simplifyVector = FALSE)
  expect_identical(ended[c("type", "status", "exit_status")],
                   list(type = "update_snippets", status = "failed", exit_status = 3L))
  expect_identical(ravemanager:::job_wait(started$job, paths = fx$paths, poll = 0.2)$line,
                   paste(started$job, "failed: ran snippets use-shared (exit status 3)"))
})

test_that("rave job restart runs a failed job's words again as a new job, with new running options, owner and client", {
  fx <- local_job_fixture()
  skip_if_not_installed("jsonlite")
  # Windows refuses --ignore-running (test-cli-job-types.R)
  testthat::local_mocked_bindings(can_replace_loaded_packages = function(os = "") TRUE)
  withr <- asNamespace("withr")
  withr$local_envvar(FAKE_RAVE_TRACE = fx$trace, FAKE_RAVE_STATUS = "1")
  r <- start_job(fx, "install", "r-foo", options = c("--stop-running", "--wait"))
  expect_identical(r$status, 1L)
  old <- r$out[[1]]
  before <- ravemanager:::job_read(old, fx$paths)

  withr$local_envvar(FAKE_RAVE_STATUS = "0")
  r <- job_cli(c("job", "restart", old, "--owner=alice", "--client=10.0.0.2", "--ignore-running"), fx$paths,
               fx$root, fx$script)
  new <- started_job(r)
  expect_match(new, ravemanager:::job_id_pattern)
  expect_false(identical(new, old))
  expect_identical(ravemanager:::job_wait(new, timeout = 60, paths = fx$paths, poll = 0.2)$line, paste(new, "is done"))
  record <- ravemanager:::job_read(new, fx$paths)
  expect_identical(record[c("Type", "Title", "Owner", "Client", "Profile", "Command")], c(
    Type = "install", Title = "Install r-foo", Owner = "alice", Client = "10.0.0.2",
    Profile = true_path(fx$profile), Command = "rave install r-foo --ignore-running"
  ))
  # The old answer about a RAVE that runs is gone, the new one is there
  expect_identical(ravemanager:::job_words(new, fx$paths), c("install", "r-foo", "--ignore-running"))
  expect_identical(readLines(fx$trace), c("install r-foo --stop-running", "install r-foo --ignore-running"))
  # The failed job stays as it was
  expect_identical(ravemanager:::job_read(old, fx$paths), before)
  expect_identical(as.character(status_now(old, fx$paths)), "failed")

  # A failed job made by hand: its words come back word for word (a folder
  # with a space in its name), with its Method; --json prints the new job
  folder <- file.path(dirname(fx$root), "sub ject")
  dir.create(folder)
  hand <- ravemanager:::job_create("add_subject", fields = c(
    Title = "Add subject sub ject", Method = "native", Profile = fx$profile, Error = "boom"
  ), words = c("subject", "install", folder), paths = fx$paths)
  r <- job_cli(c("job", "restart", hand, "--json"), fx$paths, fx$root, fx$script)
  view <- asNamespace("jsonlite")$fromJSON(started_job(r), simplifyVector = FALSE)
  expect_identical(view[c("type", "title", "method", "owner")], list(
    type = "add_subject", title = "Add subject sub ject", method = "native", owner = Sys.info()[["user"]]
  ))
  expect_identical(ravemanager:::job_words(view$job, fx$paths), c("subject", "install", folder))
  expect_identical(ravemanager:::job_wait(view$job, timeout = 60, paths = fx$paths, poll = 0.2)$line,
                   paste(view$job, "is done"))
  expect_identical(readLines(fx$trace)[[3]], paste("subject install", folder))
})

test_that("change jobs run one at a time, oldest first, even when made in the same second", {
  fx <- local_job_fixture()
  asNamespace("withr")$local_envvar(FAKE_RAVE_SLEEP = "1", FAKE_RAVE_TRACE = fx$trace)
  # The ids share one second and sort the other way round from the order the
  # jobs are made in: the queue's order can only come from CreatedAt
  ids <- paste0("job-", format(Sys.time(), "%y%m%d-%H%M%S"), "-", c("ZZZZ", "MMMM", "AAAA"))
  mock_job_ids(ids)
  jobs <- vapply(c("r-a", "r-b", "r-c"), function(name) started_job(start_job(fx, "install", name)), "",
                 USE.NAMES = FALSE)
  expect_identical(jobs, ids)

  # The statuses, sampled until two samples in a row have all three ended
  # (two in a row, as a runner takes its turn: job_run_command())
  samples <- list()
  ended <- function(now) all(now %in% c("done", "failed", "stopped"))
  deadline <- Sys.time() + 60
  repeat {
    records <- lapply(jobs, ravemanager:::job_read, paths = fx$paths)
    table <- ravemanager:::process_command_table()
    now <- vapply(records, function(record) as.character(ravemanager:::job_status(record, table, fx$paths)), "")
    samples[[length(samples) + 1L]] <- now
    if ((length(samples) > 1L && ended(now) && ended(samples[[length(samples) - 1L]])) || Sys.time() > deadline) {
      break
    }
    Sys.sleep(0.1)
  }
  running <- vapply(samples, function(now) sum(now == "running"), 0L)
  expect_true(all(running <= 1L))
  expect_true(any(running == 1L))
  expect_identical(samples[[length(samples)]], rep("done", 3L))
  expect_identical(readLines(fx$trace), c("install r-a", "install r-b", "install r-c"))

  # Each began once the one before it had ended, and ended with status 0
  views <- lapply(jobs, function(job) ravemanager:::job_view(ravemanager:::job_read(job, fx$paths), paths = fx$paths))
  expect_identical(vapply(views, function(view) view$exit_status, 0L), rep(0L, 3L))
  time <- function(text) as.numeric(ravemanager:::parse_iso_time(text))
  for (i in 2:3) {
    expect_gte(time(views[[i]]$started), time(views[[i - 1L]]$finished))
  }
  # The first did not wait; the later ones said whom they waited for
  expect_false(file.exists(views[[1]]$start_log))
  expect_identical(readLines(views[[2]]$start_log), sprintf("Waiting for %s to end.", jobs[[1]]))
  expect_identical(readLines(views[[3]]$start_log)[[1]], sprintf("Waiting for %s, %s to end.", jobs[[1]], jobs[[2]]))
})

test_that("a dead runner fails its job, and the queue moves past it", {
  fx <- local_job_fixture()
  asNamespace("withr")$local_envvar(FAKE_RAVE_SLEEP = "3", FAKE_RAVE_TRACE = fx$trace)
  jobs <- vapply(c("r-a", "r-b", "r-c"), function(name) started_job(start_job(fx, "install", name)), "",
                 USE.NAMES = FALSE)
  # A runs; B and C wait their turn
  statuses <- function() vapply(jobs, function(job) as.character(status_now(job, fx$paths)), "", USE.NAMES = FALSE)
  expect_true(wait_for(function() identical(statuses(), c("running", "queued", "queued")), 30))
  runner <- ravemanager:::job_read(jobs[[2]], fx$paths)[["RunnerPid"]]
  expect_true(ravemanager:::job_process_alive(runner, jobs[[2]], ravemanager:::process_command_table()))
  kill_process_group(runner)
  expect_true(wait_for(function() identical(as.character(status_now(jobs[[2]], fx$paths)), "failed"), 10))
  expect_identical(attr(status_now(jobs[[2]], fx$paths), "why"), "its runner ended before the command started")

  # C runs once A has ended, without waiting for B
  expect_identical(ravemanager:::job_wait(jobs[[3]], timeout = 60, paths = fx$paths, poll = 0.2),
                   list(status = 0L, line = paste(jobs[[3]], "is done")))
  expect_identical(readLines(fx$trace), c("install r-a", "install r-c"))
  views <- lapply(jobs, function(job) ravemanager:::job_view(ravemanager:::job_read(job, fx$paths), paths = fx$paths))
  expect_identical(vapply(views, function(view) view$status, ""), c("done", "failed", "done"))
  expect_identical(views[[2]]$error, "its runner ended before the command started")
  time <- function(text) as.numeric(ravemanager:::parse_iso_time(text))
  expect_gte(time(views[[3]]$started), time(views[[1]]$finished))
})

test_that("job start refuses a profile with problems and makes no job", {
  fx <- local_job_fixture()
  dir.create(fx$paths$profiles, recursive = TRUE)
  fields <- ravemanager:::read_dcf_record(fx$profile)
  fields <- fields[names(fields) != "paths/library"]
  fields[["build/root"]] <- file.path(fx$root, "gone")
  broken <- file.path(fx$paths$profiles, "broken.dcf")
  ravemanager:::write_state_dcf(broken, fields)
  r <- job_cli(c("job", "start", "--type=update", "--wait", paste0("--profile=", broken)), fx$paths, fx$root,
               fx$script)
  expect_identical(r, list(status = 1L, out = character(), messages = paste0(paste(c(
    "broken (User) has problems, so nothing runs with it:",
    sprintf("build/root %s has no BUILD file", file.path(fx$root, "gone")),
    "paths/library is missing; a profile for the RAVE installer must name its library"
  ), collapse = "\n"), "\n")))
  # A profile that is not there, and so not listed
  gone <- file.path(fx$root, "gone.dcf")
  r <- job_cli(c("job", "start", "--type=install", "r-foo", paste0("--profile=", gone)), fx$paths, fx$root,
               fx$script)
  expect_identical(r, list(
    status = 1L, out = character(),
    messages = "gone (not listed) has problems, so nothing runs with it:\nprofile not found\n"
  ))
  expect_identical(ravemanager:::job_list_ids(fx$paths), character())
})

test_that("a waiting runner keeps working after its package's lazy-load database is replaced", {
  skip_on_cran()
  skip_if_no_processes()
  skip_if_not_installed("processx")
  checkout <- getNamespaceInfo(asNamespace("ravemanager"), "path")
  skip_if_not(length(list.files(file.path(checkout, "R"), pattern = "[.][Rr]$")) > 0L,
              "ravemanager was not loaded from a checkout")
  base <- cli_test_home()
  home <- file.path(base, "home with space")
  dir.create(home)
  paths <- ravemanager:::rave_paths(home = home)
  # This checkout, built and then installed into a scratch library, as
  # installer/tests/cli/helper-fake-root.R does: R CMD build first, so that
  # .Rbuildignore holds (it writes the tarball into its working folder)
  r_command <- file.path(R.home("bin"), "R")
  work <- file.path(base, "build")
  dir.create(work)
  output <- asNamespace("withr")$with_dir(work, suppressWarnings(system2(
    r_command, c("CMD", "build", "--no-build-vignettes", "--no-manual", shQuote(checkout)),
    stdout = TRUE, stderr = TRUE
  )))
  tarball <- list.files(work, pattern = "^ravemanager_.*[.]tar[.]gz$", full.names = TRUE)
  if (length(tarball) != 1L) {
    stop(paste(c("R CMD build failed:", output), collapse = "\n"))
  }
  lib <- file.path(base, "scratch library")
  dir.create(lib)
  output <- suppressWarnings(system2(
    r_command, c("CMD", "INSTALL", "--no-docs", "-l", shQuote(lib), shQuote(tarball)), stdout = TRUE, stderr = TRUE
  ))
  rdb <- file.path(lib, "ravemanager", "R", "ravemanager.rdb")
  if (!file.exists(rdb)) {
    stop(paste(c("R CMD INSTALL failed:", output), collapse = "\n"))
  }
  database <- readBin(rdb, "raw", n = file.size(rdb))

  # A child R loads ravemanager from the scratch library and, unless it is
  # the control, calls job_preload(). R keeps a whole lazy-load database in
  # memory once it has read an object from it (loading the package does), and
  # that copy would carry any R past the change: the child drops it, as
  # detach() does, so that only job_preload() can carry it. Then the test
  # replaces the database, as `rave update` does, and the child calls
  # rave_paths() and job_queue_ahead().
  code <- file.path(base, "child.R")
  writeLines(c(
    "args <- commandArgs(TRUE)",
    "ns <- asNamespace(loadNamespace('ravemanager', lib.loc = args[[1]]))",
    "if (identical(args[[7]], 'preload')) ns$job_preload()",
    "for (db in unique(file.path(c(file.path(args[[1]], 'ravemanager'), getNamespaceInfo(ns, 'path')), 'R',",
    "                            'ravemanager.rdb'))) .Internal(lazyLoadDBflush(db))",
    "writeLines(getNamespaceInfo(ns, 'path'), args[[4]])",
    "while (!file.exists(args[[5]])) Sys.sleep(0.05)",
    "result <- tryCatch({",
    "  paths <- ns$rave_paths(home = args[[2]])",
    "  ahead <- ns$job_queue_ahead(args[[3]], paths)",
    "  sprintf('ok: %s ahead in %s', paste(ahead, collapse = ', '), paths$jobs)",
    "}, error = function(e) paste('error:', conditionMessage(e)))",
    "writeLines(result, args[[6]])"
  ), code)
  run_child <- function(mode) {
    # A job, and one made after it whose queue the child reads
    first <- ravemanager:::job_create("install", words = c("install", "r-foo"), paths = paths)
    job <- ravemanager:::job_create("install", words = c("install", "r-bar"), paths = paths,
                                    time = Sys.time() + 0.5)
    files <- file.path(base, paste(mode, c("ready", "go", "result", "log"), sep = "-"))
    child <- asNamespace("processx")$process$new(
      ravemanager:::rscript_program(),
      c("--no-init-file", code, lib, home, job, files[1:3], mode),
      stdout = files[[4]], stderr = "2>&1", cleanup = TRUE, env = c("current", home_vars(home), R_LIBS = r_libs_text())
    )
    on.exit(if (child$is_alive()) kill_process_group(child$get_pid()), add = TRUE)
    # The lines of a file the child writes, once it has written them (or ended)
    lines_of <- function(path) {
      wait_for(function() !child$is_alive() || (file.exists(path) && length(readLines(path)) > 0L), 60)
      if (file.exists(path)) readLines(path) else character()
    }
    # How the child ended, for the message of one that gave no line
    ended <- function() {
      if (child$is_alive()) "still running" else paste("exit status", child$get_exit_status())
    }
    answer <- c(loaded = "", result = "", first = first)
    loaded <- lines_of(files[[1]])
    if (!length(loaded)) {
      answer[["result"]] <- paste(c(sprintf("no answer (child %s):", ended()), readLines(files[[4]])),
                                  collapse = "\n")
      return(answer)
    }
    answer[["loaded"]] <- loaded[[1]]
    # Zeros of the database's own length. R (4.6) copies an object from its
    # copy of the file at the place the index gave when the package was
    # loaded, and does not check that place against the file's length: with
    # a shorter file it reads memory that is not its own, and may end without
    # a word instead of raising its error (seen once on Windows).
    writeBin(raw(length(database)), rdb)
    on.exit(writeBin(database, rdb), add = TRUE)
    file.create(files[[2]])
    result <- lines_of(files[[3]])
    answer[["result"]] <- if (length(result)) result[[1]] else {
      paste(c(sprintf("no result (child %s):", ended()), readLines(files[[4]])), collapse = "\n")
    }
    answer
  }
  installed <- normalizePath(file.path(lib, "ravemanager"))
  preloaded <- run_child("preload")
  expect_identical(normalizePath(preloaded[["loaded"]], mustWork = FALSE), installed)
  expect_identical(preloaded[["result"]], sprintf("ok: %s ahead in %s", preloaded[["first"]], paths$jobs))
  # The control: without job_preload(), the same calls fail
  control <- run_child("control")
  expect_identical(normalizePath(control[["loaded"]], mustWork = FALSE), installed)
  expect_match(control[["result"]], "^error: .*lazy-load database")
})
