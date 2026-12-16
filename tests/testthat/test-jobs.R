# Jobs on this computer (R/jobs.R): every RAVE session is a job with an id, a
# type and metadata (its session id), kept in jobs.dcf; and the R side of
# `rave host job list|stop` (R/remote-commands.R). Every test uses a scratch
# home; the sessions are R processes the tests start, with a marker of their
# own.

# What an expression prints, the messages it gives, and its value
run_host <- function(expr) {
  messages <- character()
  output <- utils::capture.output(value <- withCallingHandlers(expr, message = function(m) {
    messages <<- c(messages, sub("\n$", "", conditionMessage(m)))
    invokeRestart("muffleMessage")
  }))
  list(value = value, output = output, messages = messages)
}

# Records Session-<id>/server.dcf with these fields
write_record <- function(paths, id, fields) {
  dir <- ravemanager:::session_log_dir(id, paths)
  dir.create(dir, recursive = TRUE, showWarnings = FALSE)
  path <- file.path(dir, "server.dcf")
  ravemanager:::write_state_dcf(path, c(SessionId = id, fields))
  path
}

no_sessions <- data.frame(id = character(), stringsAsFactors = FALSE)
iso_pattern <- "^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}[+-][0-9]{2}:[0-9]{2}$"

test_that("job ids are job-<yymmdd>-<HHMMSS>-<4 letters or digits>", {
  id <- ravemanager:::jobs_new_id(as.POSIXct("2026-12-16 10:11:12"))
  expect_match(id, "^job-261216-101112-[A-Z0-9]{4}$")
  expect_identical(ravemanager:::job_types, c(rave_session = "RAVE Session"))
  expect_identical(
    ravemanager:::jobs_columns,
    c("Job", "Type", "Meta", "Created", "User", "Address", "Client", "Error")
  )
})

test_that("jobs are added, changed and dropped in jobs.dcf", {
  paths <- ravemanager:::launcher_paths(launcher_test_home())
  id <- "session-261216-101112-EST-AB12"
  a <- ravemanager:::jobs_add("rave_session", meta = id, paths = paths)
  b <- ravemanager:::jobs_add(
    "rave_session", user = "lab-a:alice", address = "10.0.0.5", client = "10.0.0.9", paths = paths
  )
  expect_false(identical(a, b))
  jobs <- ravemanager:::jobs_read(paths)
  expect_identical(jobs$Job, c(a, b))
  expect_identical(jobs$Type, c("rave_session", "rave_session"))
  expect_identical(jobs$Meta, c(id, ""))
  expect_identical(jobs$User, c("", "lab-a:alice"))
  expect_identical(jobs$Address, c("", "10.0.0.5"))
  expect_identical(jobs$Client, c("", "10.0.0.9"))
  expect_match(jobs$Created, iso_pattern)
  expect_true(file.exists(paths$jobs))

  expect_true(ravemanager:::jobs_update(b, c(Error = "no port"), paths))
  expect_identical(ravemanager:::jobs_read(paths)$Error, c("", "no port"))
  expect_false(ravemanager:::jobs_update("job-261216-101112-ZZZZ", c(Error = "x"), paths))
  ravemanager:::jobs_drop(a, paths)
  expect_identical(ravemanager:::jobs_read(paths)$Job, b)
})

test_that("a session gets one job, keeps it, and loses it when the session goes", {
  paths <- ravemanager:::launcher_paths(launcher_test_home())
  id <- "session-261216-101112-EST-AB12"
  sessions <- data.frame(id = id, stringsAsFactors = FALSE)
  jobs <- ravemanager:::jobs_sync(sessions, paths)
  expect_identical(nrow(jobs), 1L)
  expect_identical(jobs$Type, "rave_session")
  expect_identical(jobs$Meta, id)
  expect_identical(jobs$User, "")
  job <- jobs$Job
  expect_identical(ravemanager:::jobs_for_session(jobs, id), job)
  expect_identical(ravemanager:::jobs_for_session(jobs, "session-261216-101112-EST-ZZ99"), NA_character_)
  # Listed again: the same job
  expect_identical(ravemanager:::jobs_sync(sessions, paths)$Job, job)
  # Not listed, but its log folder is there (its folder may be one no
  # profile lists now): kept
  dir.create(ravemanager:::session_log_dir(id, paths), recursive = TRUE)
  expect_identical(ravemanager:::jobs_sync(no_sessions, paths)$Job, job)
  # Not listed and its log folder gone: dropped
  unlink(ravemanager:::session_log_dir(id, paths), recursive = TRUE)
  expect_identical(nrow(ravemanager:::jobs_sync(no_sessions, paths)), 0L)
  expect_identical(nrow(ravemanager:::jobs_read(paths)), 0L)
})

test_that("a sync that changes nothing leaves jobs.dcf as it is", {
  paths <- ravemanager:::launcher_paths(launcher_test_home())
  sessions <- data.frame(id = "session-261216-101112-EST-AB12", stringsAsFactors = FALSE)
  ravemanager:::jobs_sync(sessions, paths)
  then <- Sys.time() - 3600
  Sys.setFileTime(paths$jobs, then)
  ravemanager:::jobs_sync(sessions, paths)
  expect_lt(abs(as.numeric(file.mtime(paths$jobs)) - as.numeric(then)), 2)
})

test_that("a start under way never makes two jobs for one session", {
  paths <- ravemanager:::launcher_paths(launcher_test_home())
  id <- "session-261216-101112-EST-AB12"
  job <- ravemanager:::jobs_add("rave_session", user = "lab-a:alice", paths = paths)
  # The listing sees the new session before its start has claimed it
  jobs <- ravemanager:::jobs_sync(data.frame(id = id, stringsAsFactors = FALSE), paths, pending = job)
  expect_identical(nrow(jobs), 2L)
  expect_identical(jobs$Error, c("", ""))
  ravemanager:::jobs_claim(job, id, paths)
  jobs <- ravemanager:::jobs_read(paths)
  expect_identical(jobs$Job, job)
  expect_identical(jobs$Meta, id)
  expect_identical(jobs$User, "lab-a:alice")
  # The next listing makes no other
  expect_identical(ravemanager:::jobs_sync(data.frame(id = id, stringsAsFactors = FALSE), paths)$Job, job)
})

test_that("a job left without its session by an ended launcher fails, then goes", {
  paths <- ravemanager:::launcher_paths(launcher_test_home())
  job <- ravemanager:::jobs_add("rave_session", user = "lab-a:alice", paths = paths)
  now <- Sys.time()
  # While its start is under way, it is not failed
  expect_identical(ravemanager:::jobs_sync(no_sessions, paths, pending = job, now = now)$Error, "")
  # Once no start works on it
  jobs <- ravemanager:::jobs_sync(no_sessions, paths, now = now)
  expect_identical(jobs$Job, job)
  expect_identical(jobs$Error, "its start ended with the launcher")
  # A day later it goes
  expect_identical(nrow(ravemanager:::jobs_sync(no_sessions, paths, now = now + 2 * 86400)), 0L)
})

test_that("a process's elapsed time is read from ps's etime, which no locale changes", {
  seconds <- ravemanager:::etime_seconds
  expect_identical(seconds("01:02"), 62)
  expect_identical(seconds("01:02:03"), 3723)
  expect_identical(seconds("2-01:02:03"), 2 * 86400 + 3723)
  expect_identical(seconds("  12:34  "), 754)
  expect_identical(seconds("mer. 16"), NA_real_)
  expect_identical(seconds(NA_character_), NA_real_)
})

test_that("a session's start comes from server.dcf, else from its process", {
  skip_on_cran()
  skip_if_not_macos()
  paths <- ravemanager:::launcher_paths(launcher_test_home())
  id <- "session-261216-101112-EST-AB12"
  write_record(paths, id, c(Status = "running", Started = "2026-12-13T10:00:00-05:00"))
  expect_equal(
    as.numeric(ravemanager:::jobs_session_start(id, paths)),
    as.numeric(ravemanager:::parse_iso_time("2026-12-13T10:00:00-05:00"))
  )
  # A session started in Terminal has no record: its process's start
  pid <- spawn_marked_r("Sys.sleep(60)", marker = "rave-pkg-start:test")
  on.exit(kill_process_group(pid), add = TRUE)
  other <- "session-261216-101200-EST-CD34"
  start <- ravemanager:::jobs_session_start(other, paths, pid = pid)
  expect_lt(abs(as.numeric(difftime(Sys.time(), start, units = "secs"))), 60)
  # Neither
  expect_true(is.na(ravemanager:::jobs_session_start(other, paths)))
})

test_that("command_args() splits words from --name=value options, and a --name alone is \"true\"", {
  args <- ravemanager:::command_args(c(
    "job", "stop", "--type=rave_session", "--session_id=session-x", "--no-wait", "job-1"
  ))
  expect_identical(args$words, c("job", "stop", "job-1"))
  expect_identical(args$options, c(type = "rave_session", session_id = "session-x", "no-wait" = "true"))
  # A value may hold "=" and ":"
  expect_identical(
    ravemanager:::command_args("--key=rave-key-1:ab+/c=")$options,
    c(key = "rave-key-1:ab+/c=")
  )
  expect_identical(ravemanager:::command_args(character()), list(words = character(), options = character()))
})

test_that("write_command_result() writes DCF to the file RAVE_RESULT_FILE names, and nothing without it", {
  file <- tempfile("result-")
  old <- Sys.getenv("RAVE_RESULT_FILE", unset = NA)
  on.exit(if (is.na(old)) Sys.unsetenv("RAVE_RESULT_FILE") else Sys.setenv(RAVE_RESULT_FILE = old), add = TRUE)
  Sys.unsetenv("RAVE_RESULT_FILE")
  expect_false(ravemanager:::write_command_result(c(Status = "ok")))
  Sys.setenv(RAVE_RESULT_FILE = file)
  expect_true(ravemanager:::write_command_result(c(Status = "ok", Message = "Stopped job-1 (session-x)", Job = "job-1")))
  record <- read.dcf(file)
  expect_identical(unname(record[1, ]), c("ok", "Stopped job-1 (session-x)", "job-1"))
  expect_identical(colnames(record), c("Status", "Message", "Job"))
})

test_that("host job list prints one tab-separated line per job", {
  skip_on_cran()
  skip_if_not_macos()
  paths <- ravemanager:::launcher_paths(launcher_test_home())
  root <- tempfile("pkgroot-")
  on.exit(unlink(root, recursive = TRUE), add = TRUE)
  profile <- make_launcher_profile(root)
  ids <- c("session-261216-101112-EST-AB12", "session-261216-101200-EST-CD34")
  mine <- ravemanager:::jobs_add("rave_session", meta = ids[[1]], paths = paths)
  alice <- ravemanager:::jobs_add(
    "rave_session", meta = ids[[2]], user = "lab-a:alice", address = "10.0.0.5", paths = paths
  )
  starting <- ravemanager:::jobs_add("rave_session", paths = paths)
  failed <- ravemanager:::jobs_add("rave_session", paths = paths)
  ravemanager:::jobs_update(failed, c(Error = "port 8788 did not answer"), paths)
  write_record(paths, ids[[1]], c(Status = "stopped", Pid = "1", Port = "8788"))

  res <- run_host(ravemanager:::host_command(c("job", "list", paste0("--profile=", profile)), root, paths))
  expect_identical(res$value, 0L)
  expect_identical(res$messages, character())
  expect_identical(res$output, c(
    paste(mine, "rave_session", ids[[1]], "", "", "stopped", sep = "\t"),
    paste(alice, "rave_session", ids[[2]], "lab-a:alice", "10.0.0.5", "stopped", sep = "\t"),
    paste(starting, "rave_session", "", "", "", "starting", sep = "\t"),
    paste(failed, "rave_session", "", "", "", "failed", sep = "\t")
  ))
})

test_that("host job stop stops a job's session by its id, by its session, or all remote users' jobs", {
  skip_on_cran()
  skip_if_not_macos()
  paths <- ravemanager:::launcher_paths(launcher_test_home())
  root <- tempfile("pkgroot-")
  on.exit(unlink(root, recursive = TRUE), add = TRUE)
  profile <- make_launcher_profile(root)
  marker <- "rave-pkg-start:test"
  pids <- vapply(1:4, function(i) spawn_marked_r("Sys.sleep(60)", marker = marker), 0L)
  on.exit(for (pid in pids) kill_process_group(pid), add = TRUE)
  ids <- sprintf("session-261216-10111%d-EST-AB1%d", 1:4, 1:4)
  records <- vapply(1:4, function(i) {
    write_record(paths, ids[[i]], c(Status = "running", Pid = pids[[i]], Port = "8788"))
  }, "")
  mine <- ravemanager:::jobs_add("rave_session", meta = ids[[1]], paths = paths)
  alice <- ravemanager:::jobs_add("rave_session", meta = ids[[2]], user = "lab-a:alice", paths = paths)
  bob <- ravemanager:::jobs_add("rave_session", meta = ids[[3]], user = "(no-group):bob", paths = paths)
  # ids[[4]] has no job yet: a session the launcher has not listed
  stop <- function(...) {
    run_host(ravemanager:::host_command(c("job", "stop", ..., paste0("--profile=", profile)), root, paths))
  }

  # By its id
  res <- stop(alice)
  expect_identical(res$value, 0L)
  expect_identical(res$output, sprintf("Stopped %s (%s)", alice, ids[[2]]))
  expect_false(ravemanager:::process_alive(pids[[2]]))
  expect_true(ravemanager:::process_alive(pids[[1]]))
  record <- ravemanager:::read_state_dcf(records[[2]])
  expect_identical(record[["Status"]], "stopped")
  expect_match(record[["Stopped"]], iso_pattern)
  # Again: it is not running
  res <- stop(alice)
  expect_identical(res$value, 0L)
  expect_identical(res$output, paste(alice, "is not running"))

  # --all: every running job of a remote user, and never this account's own
  res <- stop("--all")
  expect_identical(res$value, 0L)
  expect_identical(res$output, sprintf("Stopped %s (%s)", bob, ids[[3]]))
  expect_false(ravemanager:::process_alive(pids[[3]]))
  expect_true(ravemanager:::process_alive(pids[[1]]))
  res <- stop("--all")
  expect_identical(res$output, "No running jobs of remote users.")

  # By its session, with or without a job
  res <- stop("--type=rave_session", paste0("--session_id=", ids[[1]]))
  expect_identical(res$value, 0L)
  expect_identical(res$output, sprintf("Stopped %s (%s)", mine, ids[[1]]))
  expect_false(ravemanager:::process_alive(pids[[1]]))
  res <- stop("--type=rave_session", paste0("--session_id=", ids[[4]]))
  expect_identical(res$value, 0L)
  made <- ravemanager:::jobs_for_session(ravemanager:::jobs_read(paths), ids[[4]])
  expect_match(made, "^job-")
  expect_identical(res$output, sprintf("Stopped %s (%s)", made, ids[[4]]))
  expect_false(ravemanager:::process_alive(pids[[4]]))
})

test_that("host job stop names an unknown job, session or type, and returns 1", {
  paths <- ravemanager:::launcher_paths(launcher_test_home())
  root <- tempfile("pkgroot-")
  on.exit(unlink(root, recursive = TRUE), add = TRUE)
  profile <- make_launcher_profile(root)
  host <- function(...) run_host(ravemanager:::host_command(c(..., paste0("--profile=", profile)), root, paths))

  res <- host("job", "stop", "job-261216-101112-ZZZZ")
  expect_identical(res$value, 1L)
  expect_identical(res$messages, "rave host job stop: no job job-261216-101112-ZZZZ")
  res <- host("job", "stop", "--type=rave_session", "--session_id=session-261216-101112-EST-ZZ99")
  expect_identical(res$value, 1L)
  expect_identical(res$messages, "rave host job stop: no session session-261216-101112-EST-ZZ99")
  res <- host("job", "stop", "--type=pipeline", "--session_id=session-261216-101112-EST-ZZ99")
  expect_identical(res$value, 1L)
  expect_identical(res$messages, "rave host job stop: pipeline is not a job type this version knows")
  # Nothing to stop, or a topic or action it does not know: the usage
  for (args in list(c("job", "stop"), c("job", "bogus"), "bogus", character())) {
    res <- do.call(host, as.list(args))
    expect_identical(res$value, 1L, info = paste(args, collapse = " "))
    expect_true(any(grepl("Usage: rave host", res$messages, fixed = TRUE)), info = paste(args, collapse = " "))
  }
})

test_that("host job stop writes what it did to RAVE_RESULT_FILE for the launcher's page", {
  paths <- ravemanager:::launcher_paths(launcher_test_home())
  root <- tempfile("pkgroot-")
  on.exit(unlink(root, recursive = TRUE), add = TRUE)
  profile <- make_launcher_profile(root)
  file <- tempfile("result-")
  old <- Sys.getenv("RAVE_RESULT_FILE", unset = NA)
  on.exit(if (is.na(old)) Sys.unsetenv("RAVE_RESULT_FILE") else Sys.setenv(RAVE_RESULT_FILE = old), add = TRUE)
  Sys.setenv(RAVE_RESULT_FILE = file)
  job <- ravemanager:::jobs_add("rave_session", meta = "session-261216-101112-EST-AB12", paths = paths)
  res <- run_host(ravemanager:::host_command(c("job", "stop", job, paste0("--profile=", profile)), root, paths))
  expect_identical(res$value, 0L)
  record <- read.dcf(file)
  expect_identical(unname(record[1, "Status"]), "ok")
  expect_identical(unname(record[1, "Message"]), paste(job, "is not running"))
  res <- run_host(ravemanager:::host_command(c("job", "stop", "job-261216-101112-ZZZZ", paste0("--profile=", profile)), root, paths))
  record <- read.dcf(file)
  expect_identical(unname(record[1, "Status"]), "error")
  expect_identical(unname(record[1, "Message"]), "rave host job stop: no job job-261216-101112-ZZZZ")
})
