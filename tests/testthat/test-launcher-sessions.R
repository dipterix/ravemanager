skip_on_os("windows")

test_that("session_log_dir() drops the session- prefix", {
  paths <- ravemanager:::launcher_paths(home = "/h")
  expect_identical(
    ravemanager:::session_log_dir("session-261214-153000-EST-AB12", paths),
    "/h/Library/Logs/RAVE/Session-261214-153000-EST-AB12"
  )
  expect_error(ravemanager:::session_log_dir("../x", paths))
  expect_error(ravemanager:::session_log_dir("session-261214-153000-EST-ab12", paths))
  expect_true(grepl(ravemanager:::session_id_pattern, "session-261214-153000-EST-AB12"))
})

test_that("a session id's zone may be a signed offset, as %Z gives it for a zone without letters", {
  pattern <- ravemanager:::session_id_pattern
  # America/Sao_Paulo gives "-03", Asia/Kathmandu "+0545"
  for (id in c("session-261215-063751--03-AB12", "session-261215-063751-+0545-AB12",
               "session-261215-063751-EST-AB12")) {
    expect_true(grepl(pattern, id), info = id)
  }
  # An empty zone, or a dash too many, is not an id
  for (id in c("session-261215-063751--AB12", "session-261215-063751---03-AB12")) {
    expect_false(grepl(pattern, id), info = id)
  }
  paths <- ravemanager:::launcher_paths(home = "/h")
  expect_identical(
    ravemanager:::session_log_dir("session-261215-063751--03-AB12", paths),
    "/h/Library/Logs/RAVE/Session-261215-063751--03-AB12"
  )
  expect_identical(
    format(ravemanager:::session_id_time("session-261215-063751--03-AB12"), "%Y-%m-%d %H:%M:%S"),
    "2026-12-15 06:37:51"
  )
})

test_that("session_root_for_profile() matches use_profile()", {
  root <- tempfile("pkgroot-")
  on.exit(unlink(root, recursive = TRUE))
  profile <- make_launcher_profile(root)
  runtime <- file.path(root, "runtime", ravemanager:::user_md5("alice"))
  # A pkg profile's runtime folder is one account's own: the sessions are
  # right in `sessions`, with no folder named after the account
  # the folder is not made yet, and is given with its links resolved
  runtime <- file.path(normalizePath(dirname(root)), basename(root), "runtime", ravemanager:::user_md5("alice"))
  expected <- file.path(runtime, "sessions")
  expect_identical(
    as.character(ravemanager:::session_root_for_profile(profile, user = "alice")),
    expected
  )
  # computing the folder makes nothing
  expect_false(dir.exists(file.path(root, "runtime")))

  config <- ravemanager:::expand_profile_paths(ravemanager:::read_profile(profile), user = "alice")
  expect_identical(
    as.character(ravemanager:::session_root_for_config(config, "alice")), expected
  )
  made <- ravemanager:::session_root_for_config(config, "alice", ensure = TRUE)
  expect_true(dir.exists(file.path(root, "runtime", ravemanager:::user_md5("alice"))))
  expected <- file.path(normalizePath(runtime), "sessions")
  expect_identical(as.character(made), expected)
  expect_identical(attr(made, "runtime"), dirname(as.character(made)))
  # RAVE's cache (`tensor_temp_path`) is next to the sessions, the account's own too
  expect_identical(attr(made, "cache"), file.path(normalizePath(runtime), "cache"))
})

test_that("session_root_for_config() leaves a plain profile's folder as written", {
  root <- tempfile("plain-")
  config <- list(paths = list(runtime_root = root))
  made <- ravemanager:::session_root_for_config(config, "bob", ensure = TRUE)
  resolved_root <- file.path(normalizePath(dirname(root)), basename(root))
  # Accounts may share its runtime folder (make_profile() puts it under
  # share_root): each account's sessions have a folder, and the cache is `shared`
  expect_identical(
    as.character(made),
    file.path(resolved_root, "sessions", "bob")
  )
  expect_identical(attr(made, "cache"), file.path(resolved_root, "shared"))
  expect_false(dir.exists(root))
})

test_that("session_root_for_config() resolves a runtime folder that does not exist yet", {
  # tempdir() is under /var on macOS, a link to /private/var
  root <- file.path(tempdir(), "missing-runtime", "deeper")
  expect_false(dir.exists(dirname(root)))
  real_tmp <- normalizePath(tempdir())
  for (build in list(TRUE, FALSE)) {
    config <- list(paths = list(runtime_root = root))
    if (build) config$build <- list(root = "/some/build")
    made <- ravemanager:::session_root_for_config(config, "carol")
    for (value in list(as.character(made), attr(made, "runtime"), attr(made, "cache"))) {
      expect_true(startsWith(value, real_tmp), info = value)
      expect_false(grepl("//", value, fixed = TRUE), info = value)
    }
    expect_identical(attr(made, "runtime"), file.path(real_tmp, "missing-runtime", "deeper"))
  }
  expect_false(dir.exists(dirname(root)))
})

test_that("process_has_marker() finds a marker on a child R's command line", {
  skip_on_cran()
  skip_if_not_macos()
  pid <- spawn_marked_r("Sys.sleep(30)", marker = "rave-pkg-start:T1")
  on.exit(kill_process_group(pid), add = TRUE)
  expect_match(ravemanager:::process_command(pid), "rave-pkg-start:T1", fixed = TRUE)
  expect_true(ravemanager:::process_has_marker(pid, "rave-pkg-start:T1"))
  expect_false(ravemanager:::process_has_marker(pid, "rave-pkg-start:T2"))
  expect_false(ravemanager:::process_has_marker(NA, "rave-pkg-start:T1"))
  expect_true(is.na(ravemanager:::process_command(999999L)))
  expect_false(ravemanager:::process_has_marker(999999L, "rave-pkg-start:T1"))
})

test_that("port_answers() needs an HTTP reply; port_owner() names the listener", {
  skip_on_cran()
  skip_if_not_macos()
  port <- free_port()
  expect_false(ravemanager:::port_answers(port, timeout = 1))
  expect_null(ravemanager:::port_owner(port))
  pid <- spawn_marked_r(http_server_code(port), marker = "rave-pkg-start:T1")
  on.exit(kill_process_group(pid), add = TRUE)
  for (i in 1:100) {
    if (ravemanager:::port_answers(port, timeout = 1)) break
    Sys.sleep(0.1)
  }
  expect_true(ravemanager:::port_answers(port, timeout = 2))
  owner <- ravemanager:::port_owner(port)
  expect_identical(unname(owner[["pid"]]), as.character(pid))
  expect_true(nzchar(owner[["command"]]))

  # a listener that never speaks HTTP does not count
  silent <- free_port()
  silent_pid <- spawn_marked_r(sprintf("srv <- serverSocket(%d); repeat { con <- socketAccept(srv, blocking = TRUE, open = 'r+'); Sys.sleep(5); close(con) }", silent))
  on.exit(kill_process_group(silent_pid), add = TRUE)
  Sys.sleep(1.5)
  expect_false(ravemanager:::port_answers(silent, timeout = 1))
})

test_that("session_status() ignores a live pid without the session marker", {
  skip_on_cran()
  skip_if_not_macos()
  paths <- ravemanager:::launcher_paths(home = launcher_test_home())
  id <- "session-261214-153000-EST-AB12"
  dir <- ravemanager:::session_log_dir(id, paths)
  dir.create(dir, recursive = TRUE)
  ravemanager:::write_state_dcf(file.path(dir, "server.dcf"), c(
    SessionId = id, Status = "running", Pid = as.character(Sys.getpid()), Port = "8124"
  ))
  status <- ravemanager:::session_status(id, tempfile(), paths, "rave-pkg-start:NOPE")
  expect_false(identical(as.character(status), "running"))
  expect_identical(as.character(status), "stopped")
})

test_that("session_status() is running when pid, marker and port all answer", {
  skip_on_cran()
  skip_if_not_macos()
  paths <- ravemanager:::launcher_paths(home = launcher_test_home())
  id <- "session-261214-153000-EST-AB12"
  port <- free_port()
  marker <- "rave-pkg-start:T1"
  pid <- spawn_marked_r(http_server_code(port), marker = marker)
  on.exit(kill_process_group(pid), add = TRUE)
  for (i in 1:100) {
    if (ravemanager:::port_answers(port, timeout = 1)) break
    Sys.sleep(0.1)
  }
  dir <- ravemanager:::session_log_dir(id, paths)
  dir.create(dir, recursive = TRUE)
  dcf <- file.path(dir, "server.dcf")
  ravemanager:::write_state_dcf(dcf, c(
    SessionId = id, Status = "running", Pid = as.character(pid), Port = as.character(port),
    URL = sprintf("http://127.0.0.1:%d/", port)
  ))
  status <- ravemanager:::session_status(id, tempfile(), paths, marker)
  expect_identical(as.character(status), "running")
  expect_identical(attr(status, "pid"), pid)
  expect_identical(attr(status, "port"), port)
  expect_identical(attr(status, "url"), sprintf("http://127.0.0.1:%d/", port))

  # a different marker: not ours
  expect_identical(
    as.character(ravemanager:::session_status(id, tempfile(), paths, "rave-pkg-start:T2")),
    "stopped"
  )

  # still starting: the process lives, the port does not answer yet
  ravemanager:::write_state_dcf(dcf, c(
    SessionId = id, Status = "starting", Pid = as.character(pid), Port = as.character(free_port())
  ))
  expect_identical(as.character(ravemanager:::session_status(id, tempfile(), paths, marker)), "starting")

  # the process died while starting
  ravemanager:::write_state_dcf(dcf, c(
    SessionId = id, Status = "starting", Pid = "999999", Port = as.character(port)
  ))
  expect_identical(as.character(ravemanager:::session_status(id, tempfile(), paths, marker)), "failed")

  ravemanager:::write_state_dcf(dcf, c(SessionId = id, Status = "failed"))
  expect_identical(as.character(ravemanager:::session_status(id, tempfile(), paths, marker)), "failed")
  ravemanager:::write_state_dcf(dcf, c(SessionId = id, Status = "stopped", ExitStatus = "0"))
  expect_identical(as.character(ravemanager:::session_status(id, tempfile(), paths, marker)), "stopped")
})

test_that("session_status() reads server-info.log for a session started from Terminal", {
  skip_on_cran()
  skip_if_not_macos()
  paths <- ravemanager:::launcher_paths(home = launcher_test_home())
  id <- "session-261214-153000-EST-AB12"
  session_path <- tempfile("session-")
  dir.create(file.path(session_path, "logs"), recursive = TRUE)
  on.exit(unlink(session_path, recursive = TRUE), add = TRUE)
  expect_identical(character(), ravemanager:::read_server_info(session_path))
  port <- free_port()
  marker <- "rave-pkg-start:T1"
  pid <- spawn_marked_r(http_server_code(port), marker = marker)
  on.exit(kill_process_group(pid), add = TRUE)
  for (i in 1:100) {
    if (ravemanager:::port_answers(port, timeout = 1)) break
    Sys.sleep(0.1)
  }
  writeLines(c(
    "app_id: abc", paste("pid:", pid), "started: 2026-12-14 15:30:00",
    "host: 127.0.0.1", paste("port:", port),
    sprintf("url: http://127.0.0.1:%d/", port)
  ), file.path(session_path, "logs", "server-info.log"))
  info <- ravemanager:::read_server_info(session_path)
  expect_identical(info[["port"]], as.character(port))
  expect_identical(info[["started"]], "2026-12-14 15:30:00")

  status <- ravemanager:::session_status(id, session_path, paths, marker)
  expect_identical(as.character(status), "running")
  expect_identical(attr(status, "pid"), pid)
  expect_identical(attr(status, "port"), port)

  # no record at all: stopped
  expect_identical(
    as.character(ravemanager:::session_status(id, tempfile(), paths, marker)), "stopped"
  )
})

# R code for a child that holds a listening socket and never reads it, as a
# RAVE whose R is busy: connections are taken (by the system), nothing replies
busy_server_code <- function(port) {
  sprintf("srv <- serverSocket(%d); Sys.sleep(120)", port)
}

test_that("session_status() keeps a busy session running: its port takes connections, nothing replies", {
  skip_on_cran()
  skip_if_not_macos()
  paths <- ravemanager:::launcher_paths(home = launcher_test_home())
  id <- "session-261214-153000-EST-AB12"
  port <- free_port()
  marker <- "rave-pkg-start:T1"
  pid <- spawn_marked_r(busy_server_code(port), marker = marker)
  on.exit(kill_process_group(pid), add = TRUE)
  for (i in 1:100) {
    if (!is.null(ravemanager:::port_owner(port))) break
    Sys.sleep(0.1)
  }
  expect_true(ravemanager:::port_accepts(port))
  expect_false(ravemanager:::port_answers(port, timeout = 1))
  dir <- ravemanager:::session_log_dir(id, paths)
  dir.create(dir, recursive = TRUE)
  dcf <- file.path(dir, "server.dcf")
  ravemanager:::write_state_dcf(dcf, c(
    SessionId = id, Status = "running", Pid = as.character(pid), Port = as.character(port)
  ))
  started <- Sys.time()
  status <- ravemanager:::session_status(id, tempfile(), paths, marker)
  elapsed <- as.numeric(difftime(Sys.time(), started, units = "secs"))
  expect_identical(as.character(status), "running")
  expect_lt(elapsed, 1)

  # A pid without the marker never runs, whatever its port does
  ravemanager:::write_state_dcf(dcf, c(
    SessionId = id, Status = "running", Pid = as.character(Sys.getpid()), Port = as.character(port)
  ))
  expect_identical(as.character(ravemanager:::session_status(id, tempfile(), paths, marker)), "stopped")

  # Only an HTTP reply makes a starting session running
  ravemanager:::write_state_dcf(dcf, c(
    SessionId = id, Status = "starting", Pid = as.character(pid), Port = as.character(port)
  ))
  expect_identical(as.character(ravemanager:::session_status(id, tempfile(), paths, marker)), "starting")

  # A refused port: not running
  ravemanager:::write_state_dcf(dcf, c(
    SessionId = id, Status = "running", Pid = as.character(pid), Port = as.character(free_port())
  ))
  expect_identical(as.character(ravemanager:::session_status(id, tempfile(), paths, marker)), "starting")

  # A session started from Terminal (shidashi's server-info.log, which it
  # removes when the app stops) is running too
  unlink(dcf)
  session_path <- tempfile("session-")
  dir.create(file.path(session_path, "logs"), recursive = TRUE)
  on.exit(unlink(session_path, recursive = TRUE), add = TRUE)
  writeLines(c(paste("pid:", pid), paste("port:", port)),
             file.path(session_path, "logs", "server-info.log"))
  expect_identical(as.character(ravemanager:::session_status(id, session_path, paths, marker)), "running")
})

test_that("port_accepts() is TRUE only while something listens on the port", {
  skip_on_cran()
  skip_if_not_macos()
  port <- free_port()
  expect_false(ravemanager:::port_accepts(port))
  expect_false(ravemanager:::port_accepts(NA))
  expect_false(ravemanager:::port_accepts("x"))
  srv <- serverSocket(port)
  expect_true(ravemanager:::port_accepts(port))
  close(srv)
  expect_false(ravemanager:::port_accepts(port))
})

test_that("list_launcher_sessions() returns no rows and the problems for a broken profile", {
  paths <- ravemanager:::launcher_paths(home = launcher_test_home())
  sessions <- ravemanager:::list_launcher_sessions(
    tempfile("missing-"), paths, marker = "rave-pkg-start:T1", user = "alice"
  )
  expect_identical(nrow(sessions), 0L)
  expect_identical(
    names(sessions), c("id", "created", "path", "status", "pid", "port", "url")
  )
  expect_gt(length(attr(sessions, "problems")), 0)

  # a profile whose share root does not exist
  root <- tempfile("pkgroot-")
  on.exit(unlink(root, recursive = TRUE))
  profile <- make_launcher_profile(root, extra = list("paths/share_root" = file.path(root, "nope")))
  sessions <- ravemanager:::list_launcher_sessions(profile, paths, "rave-pkg-start:T1", user = "alice")
  expect_identical(nrow(sessions), 0L)
  expect_match(paste(attr(sessions, "problems"), collapse = "\n"), "nope", fixed = TRUE)
})

test_that("list_launcher_sessions() lists session folders newest first and skips other names", {
  paths <- ravemanager:::launcher_paths(home = launcher_test_home())
  root <- tempfile("pkgroot-")
  on.exit(unlink(root, recursive = TRUE))
  profile <- make_launcher_profile(root)
  session_root <- as.character(ravemanager:::session_root_for_profile(profile, user = "alice"))
  dir.create(session_root, recursive = TRUE)
  session_root <- normalizePath(session_root)
  ids <- c("session-261201-090000-EST-AAAA", "session-261214-153000-EST-BBBB",
           "session-261207-120000-EST-CCCC")
  for (id in ids) {
    dir.create(file.path(session_root, id), recursive = TRUE)
  }
  dir.create(file.path(session_root, "not-a-session"))
  dir.create(file.path(session_root, "session-bad"))
  file.create(file.path(session_root, "session-261215-000000-EST-DDDD"))  # a file, not a folder

  sessions <- ravemanager:::list_launcher_sessions(profile, paths, "rave-pkg-start:T1", user = "alice")
  expect_identical(attr(sessions, "problems"), character())
  expect_identical(sessions$id, ids[c(2, 3, 1)])
  expect_s3_class(sessions$created, "POSIXct")
  expect_identical(format(sessions$created[[1]], "%Y-%m-%d %H:%M:%S"), "2026-12-14 15:30:00")
  expect_identical(sessions$path[[1]], file.path(session_root, ids[[2]]))
  expect_identical(sessions$status, rep("stopped", 3))

  # no session folder at all
  empty <- ravemanager:::list_launcher_sessions(
    profile, paths, "rave-pkg-start:T1", user = "nobody"
  )
  expect_identical(nrow(empty), 0L)
  expect_identical(attr(empty, "problems"), character())
})

process_alive <- function(pid) {
  !is.na(ravemanager:::process_command(pid))
}

test_that("stop_session_process() refuses a pid without the marker", {
  skip_on_cran()
  skip_if_not_macos()
  pid <- spawn_marked_r("Sys.sleep(30)", marker = "rave-pkg-start:T1")
  on.exit(kill_process_group(pid), add = TRUE)
  expect_false(ravemanager:::stop_session_process(pid, "rave-pkg-start:OTHER", wait = 1))
  expect_true(process_alive(pid))
  expect_false(ravemanager:::stop_session_process(999999L, "rave-pkg-start:T1", wait = 1))
  # this very process has no marker either, and survives
  expect_false(ravemanager:::stop_session_process(Sys.getpid(), "rave-pkg-start:T1", wait = 1))
})

test_that("stop_session_process() stops a marked child and its group", {
  skip_on_cran()
  skip_if_not_macos()
  pid <- spawn_marked_r(
    "system2('/bin/sleep', '60', wait = FALSE); Sys.sleep(60)",
    marker = "rave-pkg-start:T1"
  )
  on.exit(kill_process_group(pid), add = TRUE)
  child <- NA_integer_
  for (i in 1:50) {
    listing <- system2("/bin/ps", c("-axo", "pid=,pgid="), stdout = TRUE)
    parts <- strsplit(trimws(listing), "[[:space:]]+")
    hit <- vapply(parts, function(p) {
      identical(p[[2]], as.character(pid)) && !identical(p[[1]], as.character(pid))
    }, NA)
    if (any(hit)) {
      child <- as.integer(parts[hit][[1]][[1]])
      break
    }
    Sys.sleep(0.1)
  }
  expect_false(is.na(child))
  expect_true(process_alive(child))
  expect_true(ravemanager:::stop_session_process(pid, "rave-pkg-start:T1", wait = 5))
  expect_false(process_alive(pid))
  expect_false(process_alive(child))
  # already gone: nothing to stop
  expect_false(ravemanager:::stop_session_process(pid, "rave-pkg-start:T1", wait = 1))
})

test_that("stop_session_process() signals only the pid when it shares our process group", {
  skip_on_cran()
  skip_if_not_macos()
  # A child in OUR group (no setpgrp): stopping it must not kill this test
  pidfile <- tempfile("pid-")
  system2(
    file.path(R.home("bin"), "Rscript"),
    c("-e", shQuote("# rave-pkg-start:T3"),
      "-e", shQuote(sprintf("writeLines(as.character(Sys.getpid()), %s); Sys.sleep(60)", deparse(pidfile)))),
    wait = FALSE, stdout = FALSE, stderr = FALSE
  )
  for (i in 1:100) {
    if (file.exists(pidfile) && length(readLines(pidfile, warn = FALSE))) break
    Sys.sleep(0.1)
  }
  pid <- as.integer(readLines(pidfile, warn = FALSE))
  on.exit(kill_process_group(pid), add = TRUE)
  mine <- trimws(system2("/bin/ps", c("-p", Sys.getpid(), "-o", "pgid="), stdout = TRUE))
  theirs <- trimws(system2("/bin/ps", c("-p", pid, "-o", "pgid="), stdout = TRUE))
  skip_if_not(identical(mine, theirs), "the child is not in this process's group here")
  expect_true(ravemanager:::stop_session_process(pid, "rave-pkg-start:T3", wait = 5))
  expect_false(process_alive(pid))
  expect_true(TRUE)  # still alive to say so
})

# Starts `script` with bash as the leader of a process group of its own, with
# the folder `dir` as its argument, and returns the pid it writes to
# `<dir>/<pidfile>`. The scripts below write each pid they start to a file.
spawn_group_script <- function(dir, script) {
  path <- file.path(dir, "script.sh")
  writeLines(script, path)
  system2("/usr/bin/perl", c("-e", shQuote("setpgrp(0,0); exec @ARGV"), "/bin/bash",
                             shQuote(path), shQuote(dir)),
          wait = FALSE, stdout = FALSE, stderr = FALSE)
}
read_pid_file <- function(path) {
  for (i in 1:100) {
    if (file.exists(path)) {
      pid <- suppressWarnings(as.integer(readLines(path, warn = FALSE)))
      if (length(pid) == 1 && !is.na(pid)) {
        return(pid)
      }
    }
    Sys.sleep(0.1)
  }
  NA_integer_
}
# member.sh: a marked session process with a child of its own
write_member_script <- function(dir, marker) {
  writeLines(c(
    'echo $$ > "$1/member.pid"',
    '/bin/sleep 60 &',
    'echo $! > "$1/child.pid"',
    sprintf('exec -a "rave-session %s" /bin/sleep 60', marker)
  ), file.path(dir, "member.sh"))
}
wait_for_marker <- function(pid, marker) {
  for (i in 1:100) {
    if (ravemanager:::process_has_marker(pid, marker)) {
      return(TRUE)
    }
    Sys.sleep(0.1)
  }
  FALSE
}

test_that("stop_session_process() never signals a process group the session does not lead", {
  skip_on_cran()
  skip_on_os("windows")
  skip_if_not_macos()
  marker <- "rave-pkg-start:F5"
  dir <- tempfile("group-")
  dir.create(dir)
  on.exit(unlink(dir, recursive = TRUE), add = TRUE)
  write_member_script(dir, marker)
  # The bystander leads the group and stays; the session is a member of it
  spawn_group_script(dir, c(
    'echo $$ > "$1/leader.pid"',
    '/bin/bash "$1/member.sh" "$1" &',
    'exec /bin/sleep 60'
  ))
  leader <- read_pid_file(file.path(dir, "leader.pid"))
  on.exit(kill_process_group(leader), add = TRUE)
  member <- read_pid_file(file.path(dir, "member.pid"))
  child <- read_pid_file(file.path(dir, "child.pid"))
  on.exit(kill_process_group(member), add = TRUE)
  on.exit(kill_process_group(child), add = TRUE)
  expect_true(wait_for_marker(member, marker))
  expect_identical(as.integer(ravemanager:::ps_value(member, "pgid")), leader)
  mine <- as.integer(ravemanager:::ps_value(Sys.getpid(), "pgid"))
  expect_false(identical(mine, leader))

  expect_true(ravemanager:::stop_session_process(member, marker, wait = 5))
  expect_false(ravemanager:::process_alive(member))
  # Its own child goes with it (pgrep -P), the group's leader stays
  for (i in 1:50) {
    if (!ravemanager:::process_alive(child)) break
    Sys.sleep(0.1)
  }
  expect_false(ravemanager:::process_alive(child))
  expect_true(ravemanager:::process_alive(leader))
})

test_that("stop_session_process() signals the group of a session whose group's leader is gone", {
  skip_on_cran()
  skip_on_os("windows")
  skip_if_not_macos()
  marker <- "rave-pkg-start:F5"
  dir <- tempfile("group-")
  dir.create(dir)
  on.exit(unlink(dir, recursive = TRUE), add = TRUE)
  write_member_script(dir, marker)
  # The leader starts the session and another process, then ends
  spawn_group_script(dir, c(
    'echo $$ > "$1/leader.pid"',
    '/bin/bash "$1/member.sh" "$1" &',
    '/bin/sleep 60 &',
    'echo $! > "$1/sibling.pid"',
    'exit 0'
  ))
  leader <- read_pid_file(file.path(dir, "leader.pid"))
  member <- read_pid_file(file.path(dir, "member.pid"))
  sibling <- read_pid_file(file.path(dir, "sibling.pid"))
  on.exit(kill_process_group(member), add = TRUE)
  on.exit(kill_process_group(sibling), add = TRUE)
  on.exit(kill_process_group(leader), add = TRUE)
  expect_true(wait_for_marker(member, marker))
  for (i in 1:50) {
    if (!ravemanager:::process_alive(leader)) break
    Sys.sleep(0.1)
  }
  expect_false(ravemanager:::process_alive(leader))
  expect_identical(as.integer(ravemanager:::ps_value(sibling, "pgid")), leader)

  expect_true(ravemanager:::stop_session_process(member, marker, wait = 5))
  expect_false(ravemanager:::process_alive(member))
  for (i in 1:50) {
    if (!ravemanager:::process_alive(sibling)) break
    Sys.sleep(0.1)
  }
  expect_false(ravemanager:::process_alive(sibling))
})
