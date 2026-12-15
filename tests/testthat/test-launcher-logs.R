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

test_that("command_log_path() slugs and never reuses a name", {
  paths <- ravemanager:::launcher_paths(home = launcher_test_home())
  time <- as.POSIXct("2026-12-14 15:31:02")
  first <- ravemanager:::command_log_path("rave install r-foo", paths = paths, time = time)
  expect_identical(basename(first), "20261214-153102-rave-install-r-foo.log")
  expect_identical(dirname(first), paths$commands)
  file.create(first)
  second <- ravemanager:::command_log_path("rave install r-foo", paths = paths, time = time)
  expect_identical(basename(second), "20261214-153102-rave-install-r-foo-2.log")
  file.create(second)
  third <- ravemanager:::command_log_path("rave install r-foo", paths = paths, time = time)
  expect_identical(basename(third), "20261214-153102-rave-install-r-foo-3.log")

  long <- ravemanager:::command_log_path(strrep("ab ", 60), paths = paths, time = time)
  slug <- sub("\\.log$", "", sub("^[0-9]{8}-[0-9]{6}-", "", basename(long)))
  expect_lte(nchar(slug), 60)
  expect_false(grepl("^-|-$", slug))
  odd <- ravemanager:::command_log_path("  Rave!! Update  ", paths = paths, time = time)
  expect_identical(basename(odd), "20261214-153102-rave-update.log")
})

test_that("rotate_log() renames only past max_bytes", {
  dir <- tempfile("rotate-")
  dir.create(dir)
  on.exit(unlink(dir, recursive = TRUE))
  path <- file.path(dir, "console.log")
  expect_false(ravemanager:::rotate_log(path))
  writeLines(strrep("x", 100), path)
  expect_false(ravemanager:::rotate_log(path, max_bytes = 1000))
  expect_true(file.exists(path))
  expect_true(ravemanager:::rotate_log(path, max_bytes = 50))
  expect_false(file.exists(path))
  expect_true(file.exists(paste0(path, ".1")))
  # an older .1 is replaced
  writeLines(strrep("y", 100), path)
  expect_true(ravemanager:::rotate_log(path, max_bytes = 50))
  expect_match(readLines(paste0(path, ".1")), "^y+$")
})

write_command_log <- function(paths, name, age_days = 0, now, lines = character(), pid = NULL) {
  path <- file.path(paths$commands, name)
  dir.create(paths$commands, recursive = TRUE, showWarnings = FALSE)
  header <- c("# command: rave install r-foo", if (length(pid)) paste("# pid:", pid))
  writeLines(c(header, lines), path)
  Sys.setFileTime(path, now - age_days * 86400)
  path
}

test_that("prune_launcher_logs() deletes command logs older than 30 days or beyond the newest 200", {
  paths <- ravemanager:::launcher_paths(home = launcher_test_home())
  now <- Sys.time()
  recent <- vapply(1:250, function(i) {
    name <- sprintf("recent-%03d.log", i)
    write_command_log(paths, name, now = now - i * 60)
    name
  }, "")
  old <- write_command_log(paths, "old.log", age_days = 40, now = now)
  deleted <- ravemanager:::prune_launcher_logs(paths = paths, now = now)
  expect_true(file.exists(file.path(paths$commands, "recent-001.log")))
  expect_true(file.exists(file.path(paths$commands, "recent-200.log")))
  expect_false(file.exists(file.path(paths$commands, "recent-201.log")))
  expect_false(file.exists(file.path(paths$commands, "recent-250.log")))
  expect_false(file.exists(old))
  expect_length(list.files(paths$commands), 200)
  expect_length(deleted, 51)
  expect_true(old %in% deleted)

  # the age bound alone
  expect_length(ravemanager:::prune_launcher_logs(paths = paths, now = now + 31 * 86400), 200)
  expect_length(list.files(paths$commands), 0)
})

test_that("prune_launcher_logs() keeps old folders of running sessions and open command logs", {
  paths <- ravemanager:::launcher_paths(home = launcher_test_home())
  now <- Sys.time()
  dir.create(paths$launcher, recursive = TRUE)
  for (name in c("launcher.log", "launcher.log.1", "console.log", "console.log.1")) {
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
  expect_true(all(file.exists(file.path(
    paths$launcher, c("launcher.log", "launcher.log.1", "console.log", "console.log.1")
  ))))

  # command logs: open (no footer, pid alive) is kept; finished, or a dead pid, goes
  open <- write_command_log(paths, "open.log", 40, now, pid = Sys.getpid())
  finished <- write_command_log(
    paths, "finished.log", 40, now, pid = Sys.getpid(),
    lines = "# finished 2026-12-14T15:33:10-05:00, exit status 0, 128 s"
  )
  dead <- write_command_log(paths, "dead.log", 40, now, pid = 999999)
  nopid <- write_command_log(paths, "nopid.log", 40, now)
  ravemanager:::prune_launcher_logs(paths = paths, now = now)
  expect_true(file.exists(open))
  expect_false(file.exists(finished))
  expect_false(file.exists(dead))
  expect_false(file.exists(nopid))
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
  # files stay
  pid <- spawn_marked_r("Sys.sleep(60)", marker = "rave-pkg-start:2026.1.1")
  on.exit(kill_process_group(pid), add = TRUE)
  write_old(pid)
  ravemanager:::remove_legacy_logs(paths = paths)
  expect_true(all(file.exists(file.path(paths$logs, old))))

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
