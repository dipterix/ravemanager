# `rave status [--json]`: rave_status() and cli_topic_status(). Every test
# works in a scratch HOME whose name has a space.

skip_on_os("windows")
skip_if_not_installed("jsonlite")

st_paths <- function() {
  home <- file.path(cli_test_home(), "home with space")
  dir.create(home)
  ravemanager:::rave_paths(home = home)
}

st_session <- function(paths, root, id, fields) {
  folder <- file.path(root, id)
  dir.create(folder, recursive = TRUE)
  log <- ravemanager:::session_log_dir(id, paths)
  dir.create(log, recursive = TRUE, showWarnings = FALSE)
  writeLines("log", file.path(log, "console.log"))
  ravemanager:::write_state_dcf(
    file.path(log, "server.dcf"), c(SessionId = id, fields, SessionPath = folder)
  )
  folder
}

st_run <- function(args, paths, script = "script") {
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

st_script <- function() {
  script <- tempfile("rave-script-")
  writeLines(c("#!/bin/bash", 'echo "Usage: test"'), script)
  Sys.chmod(script, "0755")
  script
}

st_ids <- c(a = "session-261216-150000-EST-AAAA", c = "session-261216-140000-EST-CCCC")

# Returns list(paths, profiles, j1, j2, table)
st_fixture <- function() {
  paths <- st_paths()
  base <- tempfile("st-")
  dir.create(base)
  root <- file.path(base, "one")
  dir.create(root)
  profile <- make_test_profile(root, runtime = file.path(root, "runtime"))
  folder <- as.character(ravemanager:::profile_session_folder(profile))
  a <- st_session(paths, folder, st_ids[["a"]], c(Status = "stopped", Port = "8123"))
  st_session(paths, file.path(base, "other"), st_ids[["c"]], c(Status = "stopped"))
  t <- as.POSIXct("2026-12-16 14:00:00")
  j1 <- ravemanager:::job_create(
    "install", c(Title = "Install r-foo", Owner = "alice", RunnerPid = "999998", Pid = "999999"),
    c("install", "r-foo"), paths, time = t
  )
  log1 <- file.path(ravemanager:::job_dir(j1, paths), "output.log")
  ravemanager:::job_update(j1, c(Log = log1), paths)
  j2 <- ravemanager:::job_create("rave_session", c(
    Title = "RAVE session", RunnerPid = "999996", Pid = "999997", SessionId = st_ids[["a"]],
    SessionPath = a, Host = "127.0.0.1", Port = "8123"
  ), paths = paths, time = t + 1)
  table <- data.frame(
    pid = 999999L, uid = 501L, command = paste("tail -f", log1), stringsAsFactors = FALSE
  )
  profiles <- data.frame(
    name = "one", path = profile, kind = "user", writable = TRUE, label = "one",
    stringsAsFactors = FALSE
  )
  list(paths = paths, profiles = profiles, j1 = j1, j2 = j2, table = table)
}

st_mock <- function(fx, env = parent.frame()) {
  testthat::local_mocked_bindings(
    process_command_table = function() fx$table,
    list_profiles = function(...) fx$profiles,
    .package = "ravemanager", .env = env
  )
}

st_parse <- function(line) asNamespace("jsonlite")$fromJSON(line, simplifyVector = FALSE)

test_that("rave status --json gives the sessions of session list --all --json and the jobs of job list --json", {
  fx <- st_fixture()
  st_mock(fx)
  script <- st_script()
  sessions <- st_run(c("session", "list", "--all", "--json"), fx$paths, script)
  jobs <- st_run(c("job", "list", "--json"), fx$paths, script)
  status <- st_run(c("status", "--json"), fx$paths, script)
  expect_identical(status$status, 0L)
  expect_length(status$out, 1L)
  parsed <- st_parse(status$out)
  expect_identical(names(parsed), c("sessions", "jobs"))
  expect_identical(parsed$sessions, st_parse(sessions$out))
  expect_identical(parsed$jobs, st_parse(jobs$out))
  expect_identical(
    vapply(parsed$jobs, function(job) job$status, ""), c("stopped", "running")
  )
  expect_setequal(vapply(parsed$sessions, function(s) s$id, ""), unname(st_ids))
})

test_that("rave status reads each job record once and the process table once", {
  fx <- st_fixture()
  reads <- 0L
  tables <- 0L
  real <- ravemanager:::job_read
  testthat::local_mocked_bindings(
    job_read = function(...) {
      reads <<- reads + 1L
      real(...)
    },
    process_command_table = function() {
      tables <<- tables + 1L
      fx$table
    },
    .package = "ravemanager"
  )
  status <- ravemanager:::rave_status(fx$paths, fx$profiles)
  expect_identical(reads, 2L)
  expect_identical(tables, 1L)
  expect_length(status$jobs, 2L)
})

test_that("rave status prints one line for sessions and one for jobs", {
  fx <- st_fixture()
  st_mock(fx)
  run <- st_run("status", fx$paths, st_script())
  expect_identical(run$status, 0L)
  expect_identical(run$out, c(
    "Sessions: 0 running, 0 starting, 2 in all", "Jobs: 0 queued, 0 starting, 1 running, 2 in all"
  ))
})

test_that("rave status --json with nothing gives two empty arrays", {
  paths <- st_paths()
  testthat::local_mocked_bindings(
    process_command_table = function() {
      data.frame(pid = integer(), uid = integer(), command = character(), stringsAsFactors = FALSE)
    },
    list_profiles = function(...) {
      data.frame(
        name = character(), path = character(), kind = character(), writable = logical(),
        label = character(), stringsAsFactors = FALSE
      )
    },
    .package = "ravemanager"
  )
  run <- st_run(c("status", "--json"), paths, st_script())
  expect_identical(run$status, 0L)
  expect_identical(run$out, '{"sessions":[],"jobs":[]}')
})

test_that("rave status refuses an option it does not take, and words", {
  paths <- st_paths()
  run <- st_run(c("status", "--typo"), paths, st_script())
  expect_identical(run$status, 1L)
  expect_true("rave: unknown option --typo for status." %in% run$messages)
  run <- st_run(c("status", "extra"), paths, st_script())
  expect_identical(run$status, 1L)
  expect_identical(run$messages, "Usage: test")
})
