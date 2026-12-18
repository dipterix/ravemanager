# `rave session list --all --json` and `rave session delete`: session_list_all(),
# session_delete() and the handlers of cli_topic_session(). Every test works in
# a scratch HOME whose name has a space; the processes a test starts are
# killed with their group.

skip_on_os("windows")

sc_paths <- function() {
  home <- file.path(cli_test_home(), "home with space")
  dir.create(home)
  ravemanager:::rave_paths(home = home)
}

sc_table <- function(pid = integer(), command = character()) {
  data.frame(
    pid = as.integer(pid), uid = rep(501L, length(pid)), command = as.character(command),
    stringsAsFactors = FALSE
  )
}

# A session folder `id` in `root`, with a record in the logs folder when
# `fields` is given; returns the session folder
sc_session <- function(paths, root, id, fields = NULL) {
  folder <- file.path(root, id)
  dir.create(folder, recursive = TRUE)
  log <- ravemanager:::session_log_dir(id, paths)
  dir.create(log, recursive = TRUE, showWarnings = FALSE)
  writeLines("log", file.path(log, "console.log"))
  if (length(fields)) {
    ravemanager:::write_state_dcf(file.path(log, "server.dcf"), c(SessionId = id, fields))
  }
  folder
}

# A pkg profile whose session folder is under `root`; returns list(path, sessions)
sc_profile <- function(root) {
  dir.create(root, recursive = TRUE)
  path <- make_test_profile(root, runtime = file.path(root, "runtime"))
  list(path = path, sessions = as.character(ravemanager:::session_root_for_profile(path)))
}

sc_run <- function(args, paths, script = "script") {
  status <- NULL
  messages <- character()
  out <- withCallingHandlers(
    capture.output(status <- ravemanager:::cli_command(args, "root", script, paths = paths)),
    message = function(m) {
      messages <<- c(messages, sub("\n$", "", conditionMessage(m)))
      invokeRestart("muffleMessage")
    }
  )
  list(status = status, out = out, messages = messages)
}

sc_script <- function() {
  script <- tempfile("rave-script-")
  writeLines(c("#!/bin/bash", 'echo "Usage: test"'), script)
  Sys.chmod(script, "0755")
  script
}

sc_ids <- c(
  a = "session-261216-150000-EST-AAAA", b = "session-261216-160000-EST-BBBB",
  c = "session-261216-140000-EST-CCCC", d = "session-261216-143000-EST-DDDD"
)

# Two profiles with runtime folders of their own, and a third folder that
# only a record names
sc_fixture <- function(paths) {
  base <- tempfile("sc-")
  dir.create(base)
  p1 <- sc_profile(file.path(base, "one"))
  p2 <- sc_profile(file.path(base, "two"))
  third <- file.path(base, "third")
  sc_session(paths, p1$sessions, sc_ids[["a"]])
  sc_session(paths, p1$sessions, sc_ids[["d"]], c(Status = "stopped"))
  sc_session(paths, p2$sessions, sc_ids[["b"]])
  sc_session(paths, third, sc_ids[["c"]], c(
    Status = "stopped", SessionPath = file.path(third, sc_ids[["c"]]), Profile = "/some/profile.dcf",
    Port = "8123"
  ))
  # A record whose folder is gone lists nothing
  sc_session(paths, tempfile("gone-"), "session-261216-120000-EST-GONE", c(
    Status = "stopped", SessionPath = file.path(base, "nothing", "session-261216-120000-EST-GONE")
  ))
  unlink(file.path(base, "nothing"), recursive = TRUE)
  job <- ravemanager:::job_create("rave_session", fields = c(
    SessionId = sc_ids[["a"]], Profile = "/p/a.dcf"
  ), paths = paths, time = as.POSIXct("2026-12-16 14:00:00"))
  list(base = base, p1 = p1, p2 = p2, third = third, job = job)
}

test_that("session_list_all() lists the sessions of every listed profile and of recorded folders, each once, newest first", {
  paths <- sc_paths()
  fx <- sc_fixture(paths)
  # The same session through a profile and a record: listed once
  ravemanager:::write_state_dcf(
    file.path(ravemanager:::session_log_dir(sc_ids[["d"]], paths), "server.dcf"),
    c(SessionId = sc_ids[["d"]], Status = "stopped", Job = "job-261216-143000-ZZZZ",
      SessionPath = file.path(fx$p1$sessions, sc_ids[["d"]]))
  )
  profiles <- data.frame(path = c(fx$p1$path, fx$p2$path, tempfile("missing-")))
  listed <- ravemanager:::session_list_all(paths, profiles, sc_table())
  expect_identical(listed$id, unname(sc_ids[c("b", "a", "d", "c")]))
  expect_identical(
    names(listed),
    c("id", "created", "path", "status", "pid", "host", "port", "url", "root", "profile", "log", "job")
  )
  expect_true(all(listed$status == "stopped"))
  roots <- vapply(c(fx$p2$sessions, fx$p1$sessions, fx$p1$sessions, fx$third),
                  ravemanager:::resolve_missing_path, "")
  expect_identical(listed$root, unname(roots))
  expect_identical(listed$path, file.path(listed$root, listed$id))
  expect_identical(
    listed$log,
    file.path(ravemanager:::session_log_dir("session-261216-160000-EST-BBBB", paths), "console.log") |>
      c(vapply(sc_ids[c("a", "d", "c")], function(id) {
        file.path(ravemanager:::session_log_dir(id, paths), "console.log")
      }, "", USE.NAMES = FALSE))
  )
  # profile: the record's, else the job's, else NA; job: the record's, else
  # the job whose SessionId it is, else NA
  expect_identical(listed$profile, c(NA, "/p/a.dcf", NA, "/some/profile.dcf"))
  expect_identical(listed$job, c(NA, fx$job, "job-261216-143000-ZZZZ", NA))
  expect_identical(listed$port, c(NA, NA, NA, 8123L))
  expect_type(listed$port, "integer")
  # Newest first: also across the folders
  expect_identical(order(listed$created, decreasing = TRUE), seq_len(4))
})

test_that("a session whose job is starting is listed starting, at the job's host and port", {
  skip_on_cran()
  skip_if_not_macos()
  paths <- sc_paths()
  base <- tempfile("sc-")
  profile <- sc_profile(base)
  sc_session(paths, profile$sessions, sc_ids[["a"]], c(
    Status = "running", Pid = "1", Host = "127.0.0.1", Port = "1111", URL = "http://127.0.0.1:1111/"
  ))
  # A session that runs: its own status stays, at the job's address. Its
  # command line holds the marker and its id, as `rave start --session <id>`
  port <- free_port()
  pid <- spawn_marked_r(http_server_code(port), marker = paste("rave-pkg-start:test --session", sc_ids[["b"]]))
  on.exit(kill_process_group(pid), add = TRUE)
  sc_session(paths, profile$sessions, sc_ids[["b"]], c(
    Status = "running", Pid = pid, Host = "127.0.0.1", Port = port, URL = sprintf("http://127.0.0.1:%d/", port)
  ))
  # One that is not starting
  sc_session(paths, profile$sessions, sc_ids[["c"]], c(Status = "stopped", Port = "3333"))
  old <- as.POSIXct("2026-12-16 14:00:00")
  job_a <- ravemanager:::job_create("rave_session", fields = c(
    SessionId = sc_ids[["a"]], Host = "127.0.0.1", Port = "2222"
  ), paths = paths, time = old)
  job_b <- ravemanager:::job_create("rave_session", fields = c(
    SessionId = sc_ids[["b"]], Host = "localhost", Port = "4444"
  ), paths = paths, time = old)
  job_c <- ravemanager:::job_create("rave_session", fields = c(SessionId = sc_ids[["c"]]),
                                    paths = paths, time = old)
  asked <- character()
  real_job_status <- ravemanager:::job_status
  testthat::local_mocked_bindings(
    job_status = function(record, table, paths, now) {
      asked <<- c(asked, ravemanager:::state_field(record, "Job"))
      structure(if (ravemanager:::state_field(record, "Job") == job_c) "failed" else "starting", why = "")
    }
  )
  table <- ravemanager:::process_command_table()
  listed <- ravemanager:::session_list_all(paths, data.frame(path = profile$path), table)
  row <- function(key) listed[listed$id == sc_ids[[key]], , drop = FALSE]
  expect_identical(row("a")$status, "starting")
  expect_identical(row("a")$port, 2222L)
  expect_identical(row("a")$host, "127.0.0.1")
  expect_true(is.na(row("a")$url))
  expect_identical(row("b")$status, "running")
  expect_identical(row("b")$port, 4444L)
  expect_identical(row("b")$host, "localhost")
  expect_identical(row("b")$url, sprintf("http://127.0.0.1:%d/", port))
  expect_identical(row("c")$status, "stopped")
  expect_identical(row("c")$port, 3333L)
  expect_type(listed$port, "integer")
  expect_setequal(asked, c(job_a, job_b, job_c))
  # The real status of a job: a young job whose runner has not recorded
  # itself yet is starting
  testthat::local_mocked_bindings(job_status = real_job_status)
  young <- ravemanager:::job_create("rave_session", fields = c(
    SessionId = sc_ids[["d"]], Port = "5555"), paths = paths)
  sc_session(paths, profile$sessions, sc_ids[["d"]])
  listed <- ravemanager:::session_list_all(paths, data.frame(path = profile$path), table)
  expect_identical(listed$status[listed$id == sc_ids[["d"]]], "starting")
  expect_identical(listed$port[listed$id == sc_ids[["d"]]], 5555L)
  expect_identical(listed$job[listed$id == sc_ids[["d"]]], young)
})

test_that("session_list_all() reads the records first and one table of processes after", {
  paths <- sc_paths()
  profile <- sc_profile(tempfile("sc-"))
  sc_session(paths, profile$sessions, sc_ids[["a"]], c(Status = "stopped"))
  sc_session(paths, profile$sessions, sc_ids[["b"]], c(Status = "stopped"))
  order <- character()
  real_records <- ravemanager:::session_record_list
  real_jobs <- ravemanager:::job_list_records
  testthat::local_mocked_bindings(
    session_record_list = function(paths) {
      order <<- c(order, "sessions")
      real_records(paths)
    },
    job_list_records = function(paths) {
      order <<- c(order, "jobs")
      real_jobs(paths)
    },
    process_command_table = function() {
      order <<- c(order, "table")
      sc_table()
    }
  )
  listed <- ravemanager:::session_list_all(paths, data.frame(path = profile$path))
  expect_identical(nrow(listed), 2L)
  expect_identical(order, c("sessions", "jobs", "table"))
  order <- character()
  listed <- ravemanager:::session_list_profile(profile$path, paths)
  expect_identical(nrow(listed), 2L)
  expect_identical(order, c("sessions", "jobs", "table"))
  # session_delete() reads them the same way
  order <- character()
  ravemanager:::session_delete(sc_ids[["a"]], paths, profiles = data.frame(path = profile$path))
  expect_identical(order, c("sessions", "jobs", "table"))
})

test_that("rave session list --all prints id, status and port with tabs; --json the full rows", {
  skip_if_not_installed("jsonlite")
  paths <- sc_paths()
  fx <- sc_fixture(paths)
  dir.create(paths$profiles, recursive = TRUE)
  file.copy(fx$p1$path, file.path(paths$profiles, "one.dcf"))
  file.copy(fx$p2$path, file.path(paths$profiles, "two.dcf"))
  script <- sc_script()
  res <- sc_run(c("session", "list", "--all"), paths, script)
  expect_identical(res$status, 0L)
  expect_identical(res$out, c(
    paste(sc_ids[["b"]], "stopped", "", sep = "\t"),
    paste(sc_ids[["a"]], "stopped", "", sep = "\t"),
    paste(sc_ids[["d"]], "stopped", "", sep = "\t"),
    paste(sc_ids[["c"]], "stopped", "8123", sep = "\t")
  ))
  expect_identical(res$messages, character())

  res <- sc_run(c("session", "list", "--all", "--json"), paths, script)
  expect_identical(res$status, 0L)
  expect_length(res$out, 1L)
  rows <- asNamespace("jsonlite")$fromJSON(res$out, simplifyVector = FALSE)
  keys <- c("id", "created", "path", "status", "pid", "host", "port", "url", "root", "profile", "log", "job")
  expect_length(rows, 4L)
  for (row in rows) {
    expect_identical(names(row), keys)
  }
  expect_identical(vapply(rows, function(row) row$id, ""), unname(sc_ids[c("b", "a", "d", "c")]))
  last <- rows[[4]]
  expect_identical(last$created, ravemanager:::iso_time(as.POSIXct("2026-12-16 14:00:00")))
  expect_identical(last$port, 8123L)
  expect_identical(last$profile, "/some/profile.dcf")
  expect_null(last$pid)
  expect_null(last$job)
  expect_identical(rows[[2]]$job, fx$job)
  # No sessions: an empty array
  empty <- sc_run(c("session", "list", "--all", "--json"), sc_paths(), script)
  expect_identical(empty$out, "[]")
  expect_identical(empty$status, 0L)
  # Anything else of the topic gets the usage
  bad <- sc_run(c("session", "frobnicate"), paths, script)
  expect_identical(bad$status, 1L)
  expect_identical(bad$messages, "Usage: test")
})

test_that("rave session list without --all lists the profile's sessions; its problems are messages", {
  skip_if_not_installed("jsonlite")
  paths <- sc_paths()
  fx <- sc_fixture(paths)
  script <- sc_script()
  res <- sc_run(c("session", "list", paste0("--profile=", fx$p1$path)), paths, script)
  expect_identical(res$status, 0L)
  expect_identical(res$out, c(
    paste(sc_ids[["a"]], "stopped", "", sep = "\t"),
    paste(sc_ids[["d"]], "stopped", "", sep = "\t")
  ))
  res <- sc_run(c("session", "list", "--json", paste0("--profile=", fx$p1$path)), paths, script)
  rows <- asNamespace("jsonlite")$fromJSON(res$out, simplifyVector = FALSE)
  expect_identical(vapply(rows, function(row) row$id, ""), unname(sc_ids[c("a", "d")]))
  expect_identical(rows[[1]]$job, fx$job)
  expect_identical(rows[[1]]$profile, "/p/a.dcf")
  expect_identical(rows[[1]]$log, file.path(ravemanager:::session_log_dir(sc_ids[["a"]], paths), "console.log"))
  broken <- sc_run(c("session", "list", "--json", paste0("--profile=", tempfile("missing-"))), paths, script)
  expect_identical(broken$status, 0L)
  expect_identical(broken$out, "[]")
  expect_gt(length(broken$messages), 0L)
  unknown <- sc_run(c("session", "list", "--bogus"), paths, script)
  expect_identical(unknown$status, 1L)
})

test_that("rave session delete refuses a running session and deletes a stopped one with its log folder and its job", {
  skip_on_cran()
  skip_if_not_macos()
  paths <- sc_paths()
  base <- tempfile("sc-")
  profile <- sc_profile(base)
  profiles <- data.frame(path = profile$path)
  port <- free_port()
  # The session marker and its id on its command line
  pid <- spawn_marked_r(http_server_code(port), marker = paste("rave-pkg-start:test --session", sc_ids[["a"]]))
  on.exit(kill_process_group(pid), add = TRUE)
  running <- sc_session(paths, profile$sessions, sc_ids[["a"]], c(
    Status = "running", Pid = pid, Host = "127.0.0.1", Port = port
  ))
  gone <- sc_session(paths, profile$sessions, sc_ids[["b"]], c(Status = "stopped"))
  other <- sc_session(paths, profile$sessions, sc_ids[["c"]], c(Status = "stopped"))
  old <- as.POSIXct("2026-12-16 14:00:00")
  job_run <- ravemanager:::job_create("rave_session", fields = c(SessionId = sc_ids[["a"]]), paths = paths, time = old)
  job_gone <- ravemanager:::job_create("rave_session", fields = c(SessionId = sc_ids[["b"]]), paths = paths, time = old)
  job_other <- ravemanager:::job_create("rave_session", fields = c(SessionId = sc_ids[["c"]]), paths = paths, time = old)
  table <- ravemanager:::process_command_table()

  res <- ravemanager:::session_delete(sc_ids[["a"]], paths, table, profiles)
  expect_false(res$ok)
  expect_identical(res$text, sprintf("%s is running: stop it before you delete it.", sc_ids[["a"]]))
  expect_true(dir.exists(running))

  res <- ravemanager:::session_delete(sc_ids[["b"]], paths, table, profiles)
  expect_identical(res, list(ok = TRUE, text = sprintf("Deleted %s.", sc_ids[["b"]])))
  expect_false(dir.exists(gone))
  expect_false(dir.exists(ravemanager:::session_log_dir(sc_ids[["b"]], paths)))
  expect_false(dir.exists(ravemanager:::job_dir(job_gone, paths)))
  # Nothing else went
  expect_true(dir.exists(other))
  expect_true(dir.exists(ravemanager:::session_log_dir(sc_ids[["c"]], paths)))
  expect_true(dir.exists(ravemanager:::job_dir(job_other, paths)))
  expect_true(dir.exists(ravemanager:::job_dir(job_run, paths)))

  # Not listed: no session
  res <- ravemanager:::session_delete(sc_ids[["b"]], paths, table, profiles)
  expect_identical(res, list(ok = FALSE, text = paste("rave session delete: no session", sc_ids[["b"]])))
  res <- ravemanager:::session_delete("../x", paths, table, profiles)
  expect_identical(res, list(ok = FALSE, text = "rave session delete: no session ../x"))

  # Through the command, with the profile among the account's own
  dir.create(paths$profiles, recursive = TRUE)
  file.copy(profile$path, file.path(paths$profiles, "one.dcf"))
  script <- sc_script()
  res <- sc_run(c("session", "delete", sc_ids[["a"]]), paths, script)
  expect_identical(res$status, 1L)
  expect_identical(res$out, character())
  expect_match(res$messages, "is running: stop it before you delete it.", fixed = TRUE)
  res <- sc_run(c("session", "delete", "session-261216-170000-EST-NONE"), paths, script)
  expect_identical(res$status, 1L)
  expect_identical(res$messages, "rave session delete: no session session-261216-170000-EST-NONE")
  for (args in list(c("session", "delete"), c("session", "delete", sc_ids[["c"]], sc_ids[["a"]]))) {
    res <- sc_run(args, paths, script)
    expect_identical(res$status, 1L)
    expect_identical(res$messages, "Usage: test")
  }
  expect_true(dir.exists(other))
})

test_that("rave session delete deletes through the command, with the profiles of the account", {
  paths <- sc_paths()
  fx <- sc_fixture(paths)
  dir.create(paths$profiles, recursive = TRUE)
  file.copy(fx$p2$path, file.path(paths$profiles, "two.dcf"))
  res <- sc_run(c("session", "delete", sc_ids[["b"]]), paths, sc_script())
  expect_identical(res$status, 0L)
  expect_identical(res$out, sprintf("Deleted %s.", sc_ids[["b"]]))
  expect_false(dir.exists(file.path(fx$p2$sessions, sc_ids[["b"]])))
  # A session only a record names can be deleted too
  res <- sc_run(c("session", "delete", sc_ids[["c"]]), paths, sc_script())
  expect_identical(res$out, sprintf("Deleted %s.", sc_ids[["c"]]))
  expect_false(dir.exists(file.path(fx$third, sc_ids[["c"]])))
})

test_that("rave session delete --json prints the session and deleted: true; a refusal stays on standard error", {
  skip_if_not_installed("jsonlite")
  paths <- sc_paths()
  fx <- sc_fixture(paths)
  dir.create(paths$profiles, recursive = TRUE)
  file.copy(fx$p2$path, file.path(paths$profiles, "two.dcf"))
  res <- sc_run(c("session", "delete", sc_ids[["b"]], "--json"), paths, sc_script())
  expect_identical(res[c("status", "messages")], list(status = 0L, messages = character()))
  expect_length(res$out, 1L)
  expect_identical(asNamespace("jsonlite")$fromJSON(res$out, simplifyVector = FALSE),
                   list(session = sc_ids[["b"]], deleted = TRUE))
  expect_false(dir.exists(file.path(fx$p2$sessions, sc_ids[["b"]])))
  # Not deleted: the text on standard error, nothing on standard output
  res <- sc_run(c("session", "delete", "--json", sc_ids[["b"]]), paths, sc_script())
  expect_identical(res, list(status = 1L, out = character(),
                             messages = paste("rave session delete: no session", sc_ids[["b"]])))
})

test_that("session_delete() removes only the session folder named by its id, the log folder and a job folder named by a job id", {
  paths <- sc_paths()
  canary <- tempfile("canary-")
  dir.create(file.path(canary, "keep"), recursive = TRUE)
  victim <- tempfile("victim-")
  dir.create(victim)
  dir.create(file.path(paths$jobs, "not-a-job"), recursive = TRUE)
  id <- sc_ids[["a"]]
  dir.create(ravemanager:::session_log_dir(id, paths), recursive = TRUE)
  row <- function(path, job) {
    data.frame(id = id, created = as.POSIXct("2026-12-16 15:00:00"), path = path, status = "stopped",
               pid = NA_integer_, host = NA_character_, port = NA_integer_, url = NA_character_,
               root = dirname(path), profile = NA_character_, log = "", job = job,
               stringsAsFactors = FALSE)
  }
  # A session folder with another name than the id stays, and nothing goes
  testthat::local_mocked_bindings(session_list_all = function(...) row(victim, NA_character_))
  res <- ravemanager:::session_delete(id, paths, sc_table(), data.frame(path = character()))
  expect_false(res$ok)
  expect_identical(res$text, sprintf("Could not delete %s.", victim))
  expect_true(dir.exists(victim))
  expect_true(dir.exists(ravemanager:::session_log_dir(id, paths)))
  # A job that is no job id: its folder is not touched
  folder <- file.path(tempfile("root-"), id)
  dir.create(folder, recursive = TRUE)
  testthat::local_mocked_bindings(session_list_all = function(...) row(folder, "not-a-job"))
  res <- ravemanager:::session_delete(id, paths, sc_table(), data.frame(path = character()))
  expect_true(res$ok)
  expect_false(dir.exists(folder))
  expect_true(dir.exists(file.path(paths$jobs, "not-a-job")))
  expect_true(dir.exists(file.path(canary, "keep")))
  # remove_folders() reports what remains
  expect_identical(ravemanager:::remove_folders(c(canary, canary)), character())
  expect_false(dir.exists(canary))
})

# ---- fix round 1 -------------------------------------------------------------

test_that("a job that is stopping keeps its session from being deleted, and its folders stay", {
  skip_on_cran()
  skip_if_not_macos()
  paths <- sc_paths()
  profile <- sc_profile(tempfile("sc-"))
  folder <- sc_session(paths, profile$sessions, sc_ids[["a"]], c(Status = "stopped"))
  job <- ravemanager:::job_create("rave_session", fields = c(SessionId = sc_ids[["a"]]), paths = paths,
                                  time = as.POSIXct("2026-12-16 14:00:00"))
  # The runner lives: its command line holds the job id
  pid <- spawn_marked_r("Sys.sleep(60)", marker = job)
  on.exit(kill_process_group(pid), add = TRUE)
  ravemanager:::job_update(job, c(RunnerPid = pid, StopRequested = "2026-12-16T14:01:00-05:00"), paths)
  res <- ravemanager:::session_delete(sc_ids[["a"]], paths, ravemanager:::process_command_table(),
                                      data.frame(path = profile$path))
  expect_identical(res, list(ok = FALSE, text = sprintf("%s is stopping: stop it before you delete it.", sc_ids[["a"]])))
  expect_true(dir.exists(folder))
  expect_true(dir.exists(ravemanager:::job_dir(job, paths)))
  expect_true(dir.exists(ravemanager:::session_log_dir(sc_ids[["a"]], paths)))
})

test_that("a session's status comes from the record read before the table, not from the file read later", {
  skip_on_cran()
  skip_if_not_macos()
  paths <- sc_paths()
  profile <- sc_profile(tempfile("sc-"))
  port <- free_port()
  id <- sc_ids[["a"]]
  # The session marker and its id on its command line
  pid <- spawn_marked_r(http_server_code(port), marker = paste("rave-pkg-start:test --session", id))
  on.exit(kill_process_group(pid), add = TRUE)
  folder <- sc_session(paths, profile$sessions, id, c(
    Status = "running", Pid = pid, Host = "127.0.0.1", Port = port
  ))
  dcf <- file.path(ravemanager:::session_log_dir(id, paths), "server.dcf")
  record <- ravemanager:::read_state_dcf(dcf)
  # The file changes after the read
  ravemanager:::write_state_dcf(dcf, c(SessionId = id, Status = "stopped"))
  table <- ravemanager:::process_command_table()
  marker <- ravemanager:::session_marker_prefix
  expect_identical(
    as.character(ravemanager:::session_status(id, folder, paths, marker, table, record = record)),
    "running"
  )
  # Without a record the file is read, as before
  expect_identical(as.character(ravemanager:::session_status(id, folder, paths, marker, table)), "stopped")
  listed <- ravemanager:::list_sessions_in_root(profile$sessions, paths, marker, table, records = list(a = record))
  expect_identical(listed$status, "stopped")
  listed <- ravemanager:::list_sessions_in_root(profile$sessions, paths, marker, table, records = setNames(list(record), id))
  expect_identical(listed$status, "running")
  # session_list_all() passes the records it read before the table
  real_records <- ravemanager:::session_record_list
  testthat::local_mocked_bindings(session_record_list = function(paths) {
    records <- real_records(paths)
    ravemanager:::write_state_dcf(dcf, c(SessionId = id, Status = "running", Pid = pid, Host = "127.0.0.1", Port = port))
    records
  })
  ravemanager:::write_state_dcf(dcf, c(SessionId = id, Status = "running", Pid = pid, Host = "127.0.0.1", Port = port))
  testthat::local_mocked_bindings(process_command_table = function() {
    ravemanager:::write_state_dcf(dcf, c(SessionId = id, Status = "stopped"))
    table
  })
  listed <- ravemanager:::session_list_all(paths, data.frame(path = profile$path))
  expect_identical(listed$status, "running")
  expect_identical(listed$port, as.integer(port))
})

test_that("one folder step serves both lists: a linked sessions folder gives the same path and root", {
  paths <- sc_paths()
  base <- tempfile("sc-")
  profile <- sc_profile(base)
  target <- file.path(base, "elsewhere")
  dir.create(target)
  runtime <- dirname(profile$sessions)
  dir.create(runtime, recursive = TRUE, showWarnings = FALSE)
  unlink(profile$sessions, recursive = TRUE)
  expect_true(file.symlink(target, profile$sessions))
  sc_session(paths, target, sc_ids[["a"]])
  one <- ravemanager:::session_list_profile(profile$path, paths, sc_table())
  all <- ravemanager:::session_list_all(paths, data.frame(path = profile$path), sc_table())
  expect_identical(one$id, sc_ids[["a"]])
  expect_identical(one$path, all$path)
  expect_identical(one$root, all$root)
  expect_identical(one$root, normalizePath(target))
  expect_identical(
    ravemanager:::list_profile_sessions(profile$path, paths, "m", table = sc_table())$path, one$path
  )
})

test_that("session_delete() keeps the job when a session folder remains, and removes it once both are gone", {
  skip_on_cran()
  skip_if(Sys.info()[["user"]] == "root", "root can remove in a folder that is not writable")
  paths <- sc_paths()
  profile <- sc_profile(tempfile("sc-"))
  id <- sc_ids[["a"]]
  folder <- sc_session(paths, profile$sessions, id, c(Status = "stopped"))
  job <- ravemanager:::job_create("rave_session", fields = c(SessionId = id), paths = paths,
                                  time = as.POSIXct("2026-12-16 14:00:00"))
  profiles <- data.frame(path = profile$path)
  # The session folder cannot go: its parent cannot be written to
  Sys.chmod(profile$sessions, "555")
  restore <- function() Sys.chmod(profile$sessions, "755")
  on.exit(restore(), add = TRUE)
  res <- ravemanager:::session_delete(id, paths, sc_table(), profiles)
  expect_false(res$ok)
  expect_identical(res$text, sprintf("Could not delete %s.", folder))
  expect_true(dir.exists(folder))
  expect_false(dir.exists(ravemanager:::session_log_dir(id, paths)))
  expect_true(dir.exists(ravemanager:::job_dir(job, paths)))
  # Still listed, so it can be deleted again
  restore()
  res <- ravemanager:::session_delete(id, paths, sc_table(), profiles)
  expect_identical(res, list(ok = TRUE, text = sprintf("Deleted %s.", id)))
  expect_false(dir.exists(folder))
  expect_false(dir.exists(ravemanager:::job_dir(job, paths)))
})
