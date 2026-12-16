skip_on_os("windows")

test_that("log_line() pads the level", {
  time <- as.POSIXct("2026-12-14 15:31:02", tz = "America/New_York")
  expect_identical(ravemanager:::log_line("x", time = time), "2026-12-14T15:31:02-05:00 INFO  x")
  expect_identical(ravemanager:::log_line("x", "ERROR", time = time), "2026-12-14T15:31:02-05:00 ERROR x")
  expect_identical(ravemanager:::log_line("x", "WARN", time = time), "2026-12-14T15:31:02-05:00 WARN  x")
  expect_error(ravemanager:::log_line("x", "DEBUG"))
})

test_that("append_launcher_log() adds lines to launcher.log", {
  paths <- ravemanager:::launcher_paths(home = launcher_test_home())
  ravemanager:::append_launcher_log("one", paths = paths)
  ravemanager:::append_launcher_log("two", "WARN", paths = paths)
  lines <- readLines(file.path(paths$launcher, "launcher.log"))
  expect_length(lines, 2)
  expect_match(lines[[1]], " INFO  one$")
  expect_match(lines[[2]], " WARN  two$")
})

test_that("append_launcher_log() never rotates launcher.log, even past 10 MB: a command may be writing into it", {
  paths <- ravemanager:::launcher_paths(home = launcher_test_home())
  dir.create(paths$launcher, recursive = TRUE)
  log <- paths$launcher_log
  old <- 10 * 1024^2 + 1
  writeBin(rep(as.raw(0x41), old), log)
  ravemanager:::append_launcher_log("after", paths = paths)
  # The launcher rotates it where no command writes into it: at its own start
  # and before a job starts while no other job writes there
  # (inst/launcher/R/supervisor.R)
  expect_false(file.exists(paste0(log, ".1")))
  expect_gt(file.size(log), old)
  con <- file(log, "rb")
  seek(con, old)
  added <- rawToChar(readBin(con, "raw", 1000))
  close(con)
  expect_match(added, " INFO  after\n$")
})

test_that("rotate_log() copies the file to .1 past max_bytes, then empties it, so its open appenders write on into it", {
  dir <- tempfile("rotate-")
  dir.create(dir)
  on.exit(unlink(dir, recursive = TRUE))
  path <- file.path(dir, "launcher.log")
  older <- paste0(path, ".1")
  expect_false(ravemanager:::rotate_log(path))
  expect_false(file.exists(path))
  expect_false(file.exists(older))
  writeLines(strrep("x", 100), path)
  expect_false(ravemanager:::rotate_log(path, max_bytes = 1000))
  expect_identical(readLines(path), strrep("x", 100))
  expect_false(file.exists(older))

  # A writer that opened the file for appending before the rotation, as
  # RAVE.app and a running command (`rave --log`) do
  con <- file(path, open = "a")
  on.exit(close(con), add = TRUE, after = FALSE)
  writeLines("before", con)
  flush(con)
  expect_true(ravemanager:::rotate_log(path, max_bytes = 50))
  # .1 has the old bytes; the file is still there, empty
  expect_identical(readLines(older), c(strrep("x", 100), "before"))
  expect_true(file.exists(path))
  expect_identical(file.size(path), 0)
  # The writer writes on into the file, from its start
  writeLines("after", con)
  flush(con)
  expect_identical(readLines(path), "after")

  # An older .1 is replaced
  writeLines(strrep("y", 100), con)
  flush(con)
  expect_true(ravemanager:::rotate_log(path, max_bytes = 50))
  expect_identical(readLines(older), c("after", strrep("y", 100)))
  expect_identical(file.size(path), 0)
  writeLines("again", con)
  flush(con)
  expect_identical(readLines(path), "again")
})

test_that("prune_launcher_logs() has no rule for command logs: only Session-* folders go", {
  paths <- ravemanager:::launcher_paths(home = launcher_test_home())
  now <- Sys.time()
  # Files like the command logs of the B3 build, old and many: pruning leaves
  # them (remove_legacy_logs() deletes their folder)
  commands <- file.path(paths$launcher, "commands")
  dir.create(commands, recursive = TRUE)
  logs <- file.path(commands, sprintf("20261101-1000%02d-install-r-foo.log", 0:59))
  for (path in logs) {
    writeLines("# command: rave install r-foo", path)
    Sys.setFileTime(path, now - 40 * 86400)
  }
  expect_identical(ravemanager:::prune_launcher_logs(paths = paths, now = now), character())
  expect_true(all(file.exists(logs)))
  expect_identical(names(formals(ravemanager:::prune_launcher_logs)), c("paths", "now", "days", "session_running"))
})

test_that("prune_launcher_logs() keeps old folders of running sessions, and never the launcher's own files", {
  paths <- ravemanager:::launcher_paths(home = launcher_test_home())
  now <- Sys.time()
  dir.create(paths$launcher, recursive = TRUE)
  for (name in c("launcher.log", "launcher.log.1", "launcher.dcf")) {
    file.create(file.path(paths$launcher, name))
    Sys.setFileTime(file.path(paths$launcher, name), now - 90 * 86400)
  }
  make_session <- function(suffix, age_days) {
    dir <- file.path(paths$logs, paste0("Session-", suffix))
    dir.create(dir, recursive = TRUE)
    file.create(file.path(dir, "server.dcf"))
    Sys.setFileTime(file.path(dir, "server.dcf"), now - age_days * 86400)
    dir
  }
  running <- make_session("261101-100000-EST-AAAA", 40)
  gone <- make_session("261101-100000-EST-BBBB", 40)
  fresh <- make_session("261213-100000-EST-CCCC", 1)
  asked <- character()
  deleted <- ravemanager:::prune_launcher_logs(
    paths = paths, now = now,
    session_running = function(id) {
      asked <<- c(asked, id)
      id == "session-261101-100000-EST-AAAA"
    }
  )
  expect_true(dir.exists(running))
  expect_false(dir.exists(gone))
  expect_true(dir.exists(fresh))
  expect_true("session-261101-100000-EST-AAAA" %in% asked)
  expect_true("session-261101-100000-EST-BBBB" %in% asked)
  expect_true(gone %in% deleted)
  expect_identical(deleted, gone)
  expect_true(all(file.exists(file.path(paths$launcher, c("launcher.log", "launcher.log.1", "launcher.dcf")))))
})

test_that("remove_legacy_logs() removes the five old files only", {
  paths <- ravemanager:::launcher_paths(home = launcher_test_home())
  dir.create(paths$logs, recursive = TRUE)
  old <- c("rave.log", "rave.log.1", "rave.pid", "rave.port", "rave-warnings.txt")
  keep <- c("other.log", "rave.log.2")
  for (name in c(old, keep)) {
    writeLines("x", file.path(paths$logs, name))
  }
  ravemanager:::remove_legacy_logs(paths = paths)
  expect_false(any(file.exists(file.path(paths$logs, old))))
  expect_true(all(file.exists(file.path(paths$logs, keep))))
  # nothing to do is fine
  expect_no_error(ravemanager:::remove_legacy_logs(paths = paths))
})

# The logs of the B3 build, which the one launcher.log replaces: a folder of
# command logs, and the app's console.log and console.log.1. Returns their
# paths.
write_b3_logs <- function(paths) {
  commands <- file.path(paths$launcher, "commands")
  dir.create(commands, recursive = TRUE, showWarnings = FALSE)
  writeLines("# command: rave session new", file.path(commands, "20261214-153102-session-new.log"))
  writeLines("# command: rave install r-foo", file.path(commands, "20261214-153200-install-r-foo.log"))
  for (name in c("console.log", "console.log.1")) {
    writeLines("# RAVE.app 2026-12-14T15:31:00-05:00: starting rave launcher", file.path(paths$launcher, name))
  }
  file.path(paths$launcher, c("commands", "console.log", "console.log.1"))
}

test_that("remove_legacy_logs() removes the B3 build's Launcher/commands/ and console.log*, and keeps launcher.log and launcher.dcf", {
  paths <- ravemanager:::launcher_paths(home = launcher_test_home())
  b3 <- write_b3_logs(paths)
  kept <- file.path(paths$launcher, c("launcher.log", "launcher.log.1", "launcher.dcf", "other.log"))
  for (path in kept) {
    writeLines("x", path)
  }
  session <- file.path(paths$logs, "Session-261214-153000-EST-AB12")
  dir.create(session)
  writeLines("x", file.path(session, "console.log"))
  deleted <- ravemanager:::remove_legacy_logs(paths = paths)
  expect_false(any(file.exists(b3)))
  expect_setequal(deleted, b3)
  expect_true(all(file.exists(kept)))
  expect_true(file.exists(file.path(session, "console.log")))
  # Each part on its own, and nothing to do, are fine
  writeLines("x", file.path(paths$launcher, "console.log.1"))
  expect_identical(ravemanager:::remove_legacy_logs(paths = paths), file.path(paths$launcher, "console.log.1"))
  expect_identical(ravemanager:::remove_legacy_logs(paths = paths), character())
  # Together with the phase-2 files
  writeLines("x", file.path(paths$logs, "rave.log"))
  b3 <- write_b3_logs(paths)
  deleted <- ravemanager:::remove_legacy_logs(paths = paths)
  expect_setequal(deleted, c(file.path(paths$logs, "rave.log"), b3))
  expect_true(all(file.exists(kept)))
})

test_that("remove_legacy_logs() keeps the old files while rave.pid names a running RAVE", {
  # It starts an R process
  skip_on_cran()
  skip_if_not_macos()
  paths <- ravemanager:::launcher_paths(home = launcher_test_home())
  dir.create(paths$logs, recursive = TRUE)
  old <- c("rave.log", "rave.log.1", "rave.pid", "rave.port", "rave-warnings.txt")
  write_old <- function(pid) {
    for (name in old) {
      writeLines("x", file.path(paths$logs, name))
    }
    writeLines(as.character(pid), file.path(paths$logs, "rave.pid"))
  }

  # A RAVE that the app of phase 2 started (of any build) runs now: its
  # files stay. The B3 build's logs go all the same: that app never used them.
  pid <- spawn_marked_r("Sys.sleep(60)", marker = "rave-pkg-start:2026.1.1")
  on.exit(kill_process_group(pid), add = TRUE)
  write_old(pid)
  b3 <- write_b3_logs(paths)
  deleted <- ravemanager:::remove_legacy_logs(paths = paths)
  expect_true(all(file.exists(file.path(paths$logs, old))))
  expect_false(any(file.exists(b3)))
  expect_setequal(deleted, b3)

  # Once it has ended, they go
  kill_process_group(pid)
  for (i in seq_len(50)) {
    if (!ravemanager:::process_alive(pid)) {
      break
    }
    Sys.sleep(0.1)
  }
  expect_false(ravemanager:::process_alive(pid))
  ravemanager:::remove_legacy_logs(paths = paths)
  expect_false(any(file.exists(file.path(paths$logs, old))))

  # A process without the marker (the number was reused) does not count
  write_old(Sys.getpid())
  ravemanager:::remove_legacy_logs(paths = paths)
  expect_false(any(file.exists(file.path(paths$logs, old))))
})

test_that("the launcher keeps its logs LogKeepDays days (user-settings.dcf), 30 by default, and 0 keeps them", {
  paths <- ravemanager:::launcher_paths(home = launcher_test_home())
  expect_identical(ravemanager:::launcher_log_keep_days(paths), 30)
  ravemanager:::write_state_dcf(paths$settings, c(Profile = "", LogKeepDays = "7"))
  expect_identical(ravemanager:::launcher_log_keep_days(paths), 7)
  ravemanager:::write_state_dcf(paths$settings, c(LogKeepDays = "0"))
  expect_identical(ravemanager:::launcher_log_keep_days(paths), 0)
})
