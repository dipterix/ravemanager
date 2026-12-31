
test_that("session_log_dir() drops the session- prefix", {
  paths <- ravemanager:::rave_paths(home = "/h")
  expect_identical(
    ravemanager:::session_log_dir("session-261214-153000-EST-AB12", paths),
    file.path(paths$logs, "Session-261214-153000-EST-AB12")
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
  paths <- ravemanager:::rave_paths(home = "/h")
  expect_identical(
    ravemanager:::session_log_dir("session-261215-063751--03-AB12", paths),
    file.path(paths$logs, "Session-261215-063751--03-AB12")
  )
  expect_identical(
    format(ravemanager:::session_id_time("session-261215-063751--03-AB12"), "%Y-%m-%d %H:%M:%S"),
    "2026-12-15 06:37:51"
  )
})

test_that("session_root_for_profile() matches use_profile()", {
  root <- temp_path("pkgroot-")
  on.exit(unlink(root, recursive = TRUE))
  profile <- make_test_profile(root)
  runtime <- file.path(root, "runtime", ravemanager:::user_md5("alice"))
  # A pkg profile's runtime folder is one account's own: the sessions are
  # right in `sessions`, with no folder named after the account
  # the folder is not made yet, and is given with its links resolved
  runtime <- file.path(true_path(dirname(root)), basename(root), "runtime", ravemanager:::user_md5("alice"))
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
  expected <- file.path(true_path(runtime), "sessions")
  expect_identical(as.character(made), expected)
  expect_identical(attr(made, "runtime"), dirname(as.character(made)))
  # RAVE's cache (`tensor_temp_path`) is next to the sessions, the account's own too
  expect_identical(attr(made, "cache"), file.path(true_path(runtime), "cache"))
})

test_that("session_root_for_config() leaves a plain profile's folder as written", {
  root <- tempfile("plain-")
  config <- list(paths = list(runtime_root = root))
  made <- ravemanager:::session_root_for_config(config, "bob", ensure = TRUE)
  resolved_root <- file.path(true_path(dirname(root)), basename(root))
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
  real_tmp <- true_path(tempdir())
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
  skip_if_no_processes()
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
  skip_if_no_processes()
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

test_that("process_listens() asks one process for its port; on Windows port_answers() asks the session's process, not netstat", {
  skip_on_cran()
  skip_if_no_processes()
  port <- free_port()
  pid <- spawn_marked_r(http_server_code(port), marker = "rave-pkg-start:T1")
  on.exit(kill_process_group(pid), add = TRUE)
  for (i in 1:100) {
    if (ravemanager:::port_answers(port, timeout = 1)) break
    Sys.sleep(0.1)
  }
  expect_true(ravemanager:::process_listens(pid, port))
  expect_false(ravemanager:::process_listens(Sys.getpid(), port))
  # no such process, or no pid: not known
  expect_identical(ravemanager:::process_listens(999999L, port), NA)
  expect_identical(ravemanager:::process_listens(NA, port), NA)

  netstat <- 0L
  testthat::local_mocked_bindings(port_is_closed = function(port) {
    netstat <<- netstat + 1L
    FALSE
  })
  as_windows({
    expect_true(ravemanager:::port_answers(port, timeout = 2, pid = pid))
    # a process that does not listen there: no answer, though the port has one
    expect_false(ravemanager:::port_answers(port, timeout = 2, pid = Sys.getpid()))
  })
  expect_identical(netstat, 0L)
  # a process that cannot be asked: netstat, as without one
  as_windows(expect_true(ravemanager:::port_answers(port, timeout = 2, pid = 999999L)))
  expect_identical(netstat, 1L)
  # macOS asks no process: port_is_closed() is FALSE there at once
  as_macos(expect_true(ravemanager:::port_answers(port, timeout = 2, pid = Sys.getpid())))
  expect_identical(netstat, 2L)
})

test_that("session_status() ignores a live pid without the session marker", {
  skip_on_cran()
  skip_if_no_processes()
  paths <- ravemanager:::rave_paths(home = cli_test_home())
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
  skip_if_no_processes()
  paths <- ravemanager:::rave_paths(home = cli_test_home())
  id <- "session-261214-153000-EST-AB12"
  port <- free_port()
  marker <- "rave-pkg-start:T1"
  # The marker and the session id on its command line, as `rave start
  # --session <id>` has them
  pid <- spawn_marked_r(http_server_code(port), marker = paste(marker, "--session", id))
  on.exit(kill_process_group(pid), add = TRUE)
  for (i in 1:100) {
    if (ravemanager:::port_answers(port, timeout = 1)) break
    Sys.sleep(0.1)
  }
  dir <- ravemanager:::session_log_dir(id, paths)
  dir.create(dir, recursive = TRUE)
  dcf <- file.path(dir, "server.dcf")
  ravemanager:::write_state_dcf(dcf, c(
    SessionId = id, Status = "running", Pid = as.character(pid), Host = "127.0.0.1", Port = as.character(port),
    URL = sprintf("http://127.0.0.1:%d/", port)
  ))
  status <- ravemanager:::session_status(id, tempfile(), paths, marker)
  expect_identical(as.character(status), "running")
  expect_identical(attr(status, "pid"), pid)
  expect_identical(attr(status, "host"), "127.0.0.1")
  expect_identical(attr(status, "port"), port)
  expect_identical(attr(status, "url"), sprintf("http://127.0.0.1:%d/", port))

  # a different marker: not ours
  expect_identical(
    as.character(ravemanager:::session_status(id, tempfile(), paths, "rave-pkg-start:T2")),
    "stopped"
  )
  # the record of another session that names this pid: the process holds
  # the marker but not that session's id, so it is not that session
  other <- "session-261214-153000-EST-CD34"
  other_dir <- ravemanager:::session_log_dir(other, paths)
  dir.create(other_dir, recursive = TRUE)
  ravemanager:::write_state_dcf(file.path(other_dir, "server.dcf"), c(
    SessionId = other, Status = "running", Pid = as.character(pid), Host = "127.0.0.1", Port = as.character(port)
  ))
  expect_identical(as.character(ravemanager:::session_status(other, tempfile(), paths, marker)), "stopped")
  expect_identical(
    as.character(ravemanager:::session_status(other, tempfile(), paths, marker,
                                              table = ravemanager:::process_command_table())),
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
  status <- ravemanager:::session_status(id, tempfile(), paths, marker)
  expect_identical(as.character(status), "stopped")
  # nothing recorded of where it listened
  expect_identical(attributes(status)[c("pid", "host", "port", "url")],
                   list(pid = NA_integer_, host = NA_character_, port = NA_integer_, url = NA_character_))

  # once stopped, the address of its last start
  ravemanager:::write_state_dcf(dcf, c(
    SessionId = id, Status = "stopped", Host = "0.0.0.0", Port = "8123",
    URL = "http://127.0.0.1:8123/", ExitStatus = "0"
  ))
  status <- ravemanager:::session_status(id, tempfile(), paths, marker)
  expect_identical(as.character(status), "stopped")
  expect_identical(attr(status, "host"), "0.0.0.0")
  expect_identical(attr(status, "port"), 8123L)
  expect_identical(attr(status, "url"), "http://127.0.0.1:8123/")
})

test_that("session_probe_host() maps the wildcard and localhost to 127.0.0.1 and keeps an address", {
  probe <- ravemanager:::session_probe_host
  for (host in list(NA_character_, "", "0.0.0.0", "::", "127.0.0.1", "localhost", NULL, character())) {
    expect_identical(probe(host), "127.0.0.1", info = paste(format(host), collapse = ""))
  }
  expect_identical(probe("10.0.0.5"), "10.0.0.5")
  expect_identical(probe("fe80::1"), "fe80::1")
})

test_that("session_status() probes the host the session listens on", {
  skip_on_cran()
  skip_if_no_processes()
  paths <- ravemanager:::rave_paths(home = cli_test_home())
  id <- "session-261214-153000-EST-AB12"
  port <- free_port()
  marker <- "rave-pkg-start:T1"
  # The session's process has the marker (and its id) but no port; a program
  # that is no session answers on the port (every interface)
  pid <- spawn_marked_r("Sys.sleep(60)", marker = paste(marker, "--session", id))
  on.exit(kill_process_group(pid), add = TRUE)
  server <- spawn_marked_r(http_server_code(port))
  on.exit(kill_process_group(server), add = TRUE)
  for (i in 1:100) {
    if (ravemanager:::port_answers(port, timeout = 1)) break
    Sys.sleep(0.1)
  }
  dir <- ravemanager:::session_log_dir(id, paths)
  dir.create(dir, recursive = TRUE)
  record <- function(host) {
    ravemanager:::write_state_dcf(file.path(dir, "server.dcf"), c(
      SessionId = id, Status = "running", Pid = as.character(pid), Host = host, Port = as.character(port)
    ))
    as.character(ravemanager:::session_status(id, tempfile(), paths, marker))
  }
  # Probed at 127.0.0.1: on this computer only, or on every interface
  expect_identical(record("127.0.0.1"), "running")
  expect_identical(record("0.0.0.0"), "running")
  # NOTE: OS-specific
  # Probed where it listens: nothing answers there, so it is still starting.
  # On Windows and Linux every address 127.x.x.x is this computer's, so there
  # the address is ::1, where R's server (IPv4 only) does not listen.
  expect_identical(record(if (test_on_windows() || test_on_linux()) "::1" else "127.0.0.2"), "starting")
})

test_that("session_status() reads server-info.log for a session started from Terminal", {
  skip_on_cran()
  skip_if_no_processes()
  paths <- ravemanager:::rave_paths(home = cli_test_home())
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
  expect_identical(attr(status, "host"), "127.0.0.1")
  expect_identical(attr(status, "port"), port)
  expect_identical(attr(status, "url"), sprintf("http://127.0.0.1:%d/", port))

  # no record at all: stopped, and where it listened is not known
  status <- ravemanager:::session_status(id, tempfile(), paths, marker)
  expect_identical(as.character(status), "stopped")
  expect_identical(attr(status, "host"), NA_character_)
  expect_identical(attr(status, "port"), NA_integer_)
})

# R code for a child that holds a listening socket and never reads it, as a
# RAVE whose R is busy: connections are taken (by the system), nothing replies
busy_server_code <- function(port) {
  sprintf("srv <- serverSocket(%d); Sys.sleep(120)", port)
}

test_that("session_status() keeps a busy session running: its port takes connections, nothing replies", {
  skip_on_cran()
  skip_if_no_processes()
  paths <- ravemanager:::rave_paths(home = cli_test_home())
  id <- "session-261214-153000-EST-AB12"
  port <- free_port()
  marker <- "rave-pkg-start:T1"
  # The marker and the session id on its command line
  pid <- spawn_marked_r(busy_server_code(port), marker = paste(marker, "--session", id))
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
  # Waiting for an answer takes 2 s
  expect_lt(elapsed, 2)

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

test_that("port_answers() keeps its time limit while a job of the later package waits", {
  skip_on_cran()
  skip_if_no_processes()
  skip_if_not_installed("later")
  later <- asNamespace("later")
  port <- free_port()
  # takes connections and never replies, for a minute
  pid <- spawn_marked_r(sprintf("srv <- serverSocket(%d); Sys.sleep(60)", port))
  on.exit(kill_process_group(pid), add = TRUE)
  for (i in 1:100) {
    if (!is.null(ravemanager:::port_owner(port))) break
    Sys.sleep(0.1)
  }
  # As after httpuv's randomPort() (session_random_port()): a job waits in
  # later's queue, and later runs it only when R is idle. While one waits,
  # R's own time limit never ends a socket read.
  later$later(function() NULL, 0)
  on.exit(later$run_now(), add = TRUE)
  expect_false(later$loop_empty())
  started <- Sys.time()
  expect_false(ravemanager:::port_answers(port, timeout = 1))
  expect_lt(as.numeric(difftime(Sys.time(), started, units = "secs")), 20)
})

test_that("port_accepts() and port_answers() give up in time on a port that takes no more connections", {
  skip_on_cran()
  skip_if_not_installed("later")
  skip_if(test_on_windows(), "Windows refuses such connections")
  python <- test_python()
  port <- free_port()
  # A program with room for one waiting connection (two on Linux; for 0, macOS
  # makes room for 128), which it fills itself. It says whether one more gets
  # in: macOS 26 answers that one too.
  file <- tempfile("full-", fileext = ".py")
  writeLines(c(
    "import socket, sys, time",
    "address = ('127.0.0.1', int(sys.argv[1]))",
    "server = socket.socket()",
    "server.bind(address)",
    "server.listen(1)",
    "waiting = [socket.socket() for i in range(5)]",
    "for client in waiting:",
    "    client.setblocking(False)",
    "    client.connect_ex(address)",
    "one_more = socket.socket()",
    "one_more.settimeout(1)",
    "print('full' if one_more.connect_ex(address) else 'room for more', flush=True)",
    "time.sleep(60)"
  ), file)
  process <- asNamespace("processx")$process$new(python, c("-I", file, port), stdout = "|")
  on.exit(process$kill(), add = TRUE)
  process$poll_io(10000)
  skip_if_not(identical(process$read_output_lines(), "full"), "a port of this system is never full")
  gives_up <- function(tries) {
    started <- Sys.time()
    expect_false(tries(port, timeout = 1))
    expect_lt(as.numeric(difftime(Sys.time(), started, units = "secs")), 5)
  }
  gives_up(ravemanager:::port_accepts)
  gives_up(ravemanager:::port_answers)
  # While a job of the later package waits, R's own time limit never ends the
  # try
  later <- asNamespace("later")
  later$later(function() NULL, 0)
  on.exit(later$run_now(), add = TRUE)
  gives_up(ravemanager:::port_accepts)
  gives_up(ravemanager:::port_answers)
  # And the limit does not outlast the try
  expect_no_error(Sys.sleep(2))
})

test_that("port_accepts() is TRUE only while something listens on the port", {
  skip_on_cran()
  skip_if_no_processes()
  port <- free_port()
  expect_false(ravemanager:::port_accepts(port))
  expect_false(ravemanager:::port_accepts(NA))
  expect_false(ravemanager:::port_accepts("x"))
  srv <- serverSocket(port)
  expect_true(ravemanager:::port_accepts(port))
  close(srv)
  expect_false(ravemanager:::port_accepts(port))
})

test_that("list_profile_sessions() returns no rows and the problems for a broken profile", {
  paths <- ravemanager:::rave_paths(home = cli_test_home())
  sessions <- ravemanager:::list_profile_sessions(
    tempfile("missing-"), paths, marker = "rave-pkg-start:T1", user = "alice"
  )
  expect_identical(nrow(sessions), 0L)
  expect_identical(
    names(sessions), c("id", "created", "path", "status", "pid", "host", "port", "url")
  )
  expect_gt(length(attr(sessions, "problems")), 0)

  # a profile whose share root does not exist
  root <- temp_path("pkgroot-")
  on.exit(unlink(root, recursive = TRUE))
  profile <- make_test_profile(root, extra = list("paths/share_root" = file.path(root, "nope")))
  sessions <- ravemanager:::list_profile_sessions(profile, paths, "rave-pkg-start:T1", user = "alice")
  expect_identical(nrow(sessions), 0L)
  expect_match(paste(attr(sessions, "problems"), collapse = "\n"), "nope", fixed = TRUE)
})

test_that("list_profile_sessions() lists session folders newest first and skips other names", {
  paths <- ravemanager:::rave_paths(home = cli_test_home())
  root <- temp_path("pkgroot-")
  on.exit(unlink(root, recursive = TRUE))
  profile <- make_test_profile(root)
  session_root <- as.character(ravemanager:::session_root_for_profile(profile, user = "alice"))
  dir.create(session_root, recursive = TRUE)
  session_root <- true_path(session_root)
  ids <- c("session-261201-090000-EST-AAAA", "session-261214-153000-EST-BBBB",
           "session-261207-120000-EST-CCCC")
  for (id in ids) {
    dir.create(file.path(session_root, id), recursive = TRUE)
  }
  dir.create(file.path(session_root, "not-a-session"))
  dir.create(file.path(session_root, "session-bad"))
  file.create(file.path(session_root, "session-261215-000000-EST-DDDD"))  # a file, not a folder

  sessions <- ravemanager:::list_profile_sessions(profile, paths, "rave-pkg-start:T1", user = "alice")
  expect_identical(attr(sessions, "problems"), character())
  expect_identical(sessions$id, ids[c(2, 3, 1)])
  expect_s3_class(sessions$created, "POSIXct")
  expect_identical(format(sessions$created[[1]], "%Y-%m-%d %H:%M:%S"), "2026-12-14 15:30:00")
  expect_identical(sessions$path[[1]], file.path(session_root, ids[[2]]))
  expect_identical(sessions$status, rep("stopped", 3))

  # no session folder at all
  empty <- ravemanager:::list_profile_sessions(
    profile, paths, "rave-pkg-start:T1", user = "nobody"
  )
  expect_identical(nrow(empty), 0L)
  expect_identical(attr(empty, "problems"), character())
})

test_that("list_sessions_in_root() lists the session folders of one folder", {
  paths <- ravemanager:::rave_paths(home = cli_test_home())
  root <- tempfile("sessions-")
  on.exit(unlink(root, recursive = TRUE))
  ids <- c("session-261201-090000-EST-AAAA", "session-261214-153000-EST-BBBB")
  for (id in ids) {
    dir.create(file.path(root, id), recursive = TRUE)
  }
  dir.create(file.path(root, "not-a-session"))
  file.create(file.path(root, "session-261215-000000-EST-DDDD"))

  # the newer one has a record, with where it listened
  dir <- ravemanager:::session_log_dir(ids[[2]], paths)
  dir.create(dir, recursive = TRUE)
  ravemanager:::write_state_dcf(file.path(dir, "server.dcf"), c(
    SessionId = ids[[2]], Status = "stopped", Host = "0.0.0.0", Port = "8123", URL = "http://127.0.0.1:8123/"
  ))

  sessions <- ravemanager:::list_sessions_in_root(root, paths, "rave-pkg-start:T1")
  expect_identical(sessions$id, rev(ids))
  expect_identical(sessions$path, file.path(root, rev(ids)))
  expect_identical(sessions$status, rep("stopped", 2))
  expect_identical(sessions$host, c("0.0.0.0", NA))
  expect_identical(sessions$port, c(8123L, NA))
  expect_identical(sessions$url, c("http://127.0.0.1:8123/", NA))
  expect_null(attr(sessions, "problems"))

  # a folder that is not there, or no folder, has none
  for (none in list(file.path(root, "nope"), character(), NA_character_, "")) {
    empty <- ravemanager:::list_sessions_in_root(none, paths, "rave-pkg-start:T1")
    expect_identical(nrow(empty), 0L)
    expect_identical(
      names(empty), c("id", "created", "path", "status", "pid", "host", "port", "url")
    )
  }
})

test_that("session_status() and the lists read the marker from a given process table, with no ps per pid", {
  paths <- ravemanager:::rave_paths(home = cli_test_home())
  id <- "session-261214-153000-EST-AB12"
  dir <- ravemanager:::session_log_dir(id, paths)
  dir.create(dir, recursive = TRUE)
  ravemanager:::write_state_dcf(file.path(dir, "server.dcf"), c(
    SessionId = id, Status = "starting", Pid = "4242", Port = as.character(free_port())
  ))
  testthat::local_mocked_bindings(process_has_marker = function(pid, marker) stop("ps was asked"))
  marked <- data.frame(pid = 4242L, uid = 501L, command = paste("R -e # rave-pkg-start:T1 --args start --session", id),
                       stringsAsFactors = FALSE)
  status <- function(marker, table) {
    as.character(ravemanager:::session_status(id, tempfile(), paths, marker, table = table))
  }
  # Its process has the marker and its id, its port does not answer yet
  expect_identical(status("rave-pkg-start:T1", marked), "starting")
  # The pid is not in the table, or its command line lacks the marker, or
  # (it has a record) the session id
  expect_identical(status("rave-pkg-start:T1", marked[0, ]), "failed")
  expect_identical(status("rave-pkg-start:T2", marked), "failed")
  expect_identical(status("rave-pkg-start:T1", transform(marked, command = "R -e # rave-pkg-start:T1 --args start")),
                   "failed")
  marked$pid <- 4243L
  expect_identical(status("rave-pkg-start:T1", marked), "failed")
  marked$pid <- 4242L

  # The lists pass the table on
  root <- temp_path("pkgroot-")
  on.exit(unlink(root, recursive = TRUE), add = TRUE)
  profile <- make_test_profile(root)
  session_root <- as.character(ravemanager:::session_root_for_profile(profile, user = "alice"))
  dir.create(file.path(session_root, id), recursive = TRUE)
  sessions <- ravemanager:::list_sessions_in_root(session_root, paths, "rave-pkg-start:T1", table = marked)
  expect_identical(sessions$status, "starting")
  sessions <- ravemanager:::list_profile_sessions(profile, paths, "rave-pkg-start:T1", user = "alice",
                                                  table = marked)
  expect_identical(sessions$status, "starting")
  # Without a table, each pid is looked up with ps
  expect_error(ravemanager:::session_status(id, tempfile(), paths, "rave-pkg-start:T1"), "ps was asked")
})

test_that("session_address() gives host:port, an IPv6 host in brackets, or port <n> without a host", {
  address <- ravemanager:::session_address
  expect_identical(address("127.0.0.1", 8123L), "127.0.0.1:8123")
  expect_identical(address("0.0.0.0", "8123"), "0.0.0.0:8123")
  expect_identical(address("::1", 8123L), "[::1]:8123")
  expect_identical(address("", 8123L), "port 8123")
  expect_identical(address(NA, 8123L), "port 8123")
  expect_identical(address(NULL, 8123L), "port 8123")
  expect_identical(address("127.0.0.1", NA), "")
  expect_identical(address("127.0.0.1", NULL), "")
})

process_alive <- function(pid) {
  !is.na(ravemanager:::process_command(pid))
}

test_that("stop_session_processes() refuses a pid without the marker", {
  skip_on_cran()
  skip_if_no_processes()
  pid <- spawn_marked_r("Sys.sleep(30)", marker = "rave-pkg-start:T1")
  on.exit(kill_process_group(pid), add = TRUE)
  # One answer per pid; none of them is stopped
  expect_identical(
    ravemanager:::stop_session_processes(c(pid, 999999L, NA, Sys.getpid()), "rave-pkg-start:OTHER", wait = 1),
    c(FALSE, FALSE, FALSE, FALSE)
  )
  # A pid that is not there, and this very process, which has no marker
  # either and survives
  expect_identical(ravemanager:::stop_session_processes(c(999999L, Sys.getpid()), "rave-pkg-start:T1", wait = 1),
                   c(FALSE, FALSE))
  expect_identical(ravemanager:::stop_session_processes(integer(), wait = 1), logical())
  expect_true(process_alive(pid))
})

test_that("stop_session_processes() stops a marked child and its group", {
  skip_on_cran()
  # NOTE: OS-specific
  skip_if(test_on_windows(), "Windows has no process groups")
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
  expect_identical(ravemanager:::stop_session_processes(pid, "rave-pkg-start:T1", wait = 5), TRUE)
  expect_false(process_alive(pid))
  expect_false(process_alive(child))
  # already gone: nothing to stop
  expect_identical(ravemanager:::stop_session_processes(pid, "rave-pkg-start:T1", wait = 1), FALSE)
})

test_that("stop_session_processes() signals only the pid when it shares our process group", {
  skip_on_cran()
  # NOTE: OS-specific
  skip_if(test_on_windows(), "Windows has no process groups")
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
  expect_identical(ravemanager:::stop_session_processes(pid, "rave-pkg-start:T3", wait = 5), TRUE)
  expect_false(process_alive(pid))
  expect_true(TRUE)  # still alive to say so
})

# What ends `pids` when a test is done: a function that sends KILL to each
# one (and to the group it leads) while it is still the process it is now
# (the same start time), so a pid that another program has taken over in the
# meantime is left alone. Make it while the processes run:
# `stop_later <- killer(pids); on.exit(stop_later(), add = TRUE)`.
killer <- function(pids) {
  pids <- suppressWarnings(as.integer(pids))
  starts <- vapply(pids, function(pid) {
    if (is.na(pid)) NA_character_ else ravemanager:::ps_value(pid, "lstart")
  }, "")
  function() {
    for (i in seq_along(pids)) {
      if (!is.na(starts[[i]]) && identical(ravemanager:::ps_value(pids[[i]], "lstart"), starts[[i]])) {
        kill_process_group(pids[[i]])
      }
    }
  }
}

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

test_that("stop_session_processes() never signals a process group the session does not lead", {
  skip_on_cran()
  # NOTE: OS-specific
  skip_if(test_on_windows(), "Windows has no process groups")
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

  expect_identical(ravemanager:::stop_session_processes(member, marker, wait = 5), TRUE)
  expect_false(ravemanager:::process_alive(member))
  # Its own child goes with it (a descendant), the group's leader stays
  for (i in 1:50) {
    if (!ravemanager:::process_alive(child)) break
    Sys.sleep(0.1)
  }
  expect_false(ravemanager:::process_alive(child))
  expect_true(ravemanager:::process_alive(leader))
})

test_that("stop_session_processes() leaves a group whose leader is gone, except the session's own processes in it", {
  skip_on_cran()
  # NOTE: OS-specific
  skip_if(test_on_windows(), "Windows has no process groups")
  marker <- "rave-pkg-start:F5"
  dir <- tempfile("group-")
  dir.create(dir)
  on.exit(unlink(dir, recursive = TRUE), add = TRUE)
  write_member_script(dir, marker)
  # The leader starts the session and another process, then ends: both stay
  # in the leader's group, orphans
  spawn_group_script(dir, c(
    'echo $$ > "$1/leader.pid"',
    '/bin/bash "$1/member.sh" "$1" &',
    '/bin/sleep 60 &',
    'echo $! > "$1/sibling.pid"',
    'exit 0'
  ))
  leader <- read_pid_file(file.path(dir, "leader.pid"))
  member <- read_pid_file(file.path(dir, "member.pid"))
  child <- read_pid_file(file.path(dir, "child.pid"))
  sibling <- read_pid_file(file.path(dir, "sibling.pid"))
  stop_child <- killer(child)
  on.exit(kill_process_group(member), add = TRUE)
  on.exit(stop_child(), add = TRUE)
  on.exit(kill_process_group(sibling), add = TRUE)
  on.exit(kill_process_group(leader), add = TRUE)
  expect_true(wait_for_marker(member, marker))
  for (i in 1:50) {
    if (!ravemanager:::process_alive(leader)) break
    Sys.sleep(0.1)
  }
  expect_false(ravemanager:::process_alive(leader))
  expect_identical(as.integer(ravemanager:::ps_value(sibling, "pgid")), leader)
  expect_identical(as.integer(ravemanager:::ps_value(child, "pgid")), leader)

  expect_identical(ravemanager:::stop_session_processes(member, marker, wait = 5), TRUE)
  expect_false(ravemanager:::process_alive(member))
  # The session's child, in that group too, goes with it (a descendant)
  for (i in 1:50) {
    if (!ravemanager:::process_alive(child)) break
    Sys.sleep(0.1)
  }
  expect_false(ravemanager:::process_alive(child))
  # The sibling is not the session's: no member of the set leads the group
  Sys.sleep(0.3)
  expect_true(ravemanager:::process_alive(sibling))
})

test_that("on Windows stop_session_processes() takes the processes the session started, and leaves what started it", {
  skip_on_cran()
  skip_if_not_windows()
  marker <- "rave-pkg-start:F5"
  dir <- temp_path("tree-")
  dir.create(dir)
  on.exit(unlink(dir, recursive = TRUE), add = TRUE)
  # R processes that start each other, each writing its pid to a file: only
  # the session has the marker
  starts <- list(starter = c("bystander", "session"), session = c("job", "helper"), job = "worker",
                 bystander = NULL, helper = NULL, worker = NULL)
  words <- function(name) {
    c("--no-init-file", shQuote(file.path(dir, paste0(name, ".R"))), if (name == "session") marker)
  }
  rscript <- ravemanager:::rscript_program()
  for (name in names(starts)) {
    writeLines(c(
      sprintf("writeLines(as.character(Sys.getpid()), %s)", deparse(file.path(dir, paste0(name, ".pid")))),
      vapply(starts[[name]], function(child) {
        sprintf("system2(%s, %s, wait = FALSE, stdout = FALSE, stderr = FALSE)",
                deparse(rscript), paste(deparse(words(child)), collapse = " "))
      }, ""),
      "Sys.sleep(60)"
    ), file.path(dir, paste0(name, ".R")))
  }
  system2(rscript, words("starter"), wait = FALSE, stdout = FALSE, stderr = FALSE)
  pids <- vapply(names(starts), function(name) read_pid_file(file.path(dir, paste0(name, ".pid"))), 0L)
  stop_later <- killer(pids)
  on.exit(stop_later(), add = TRUE, after = FALSE)
  expect_false(anyNA(pids))
  expect_true(wait_for_marker(pids[["session"]], marker))

  taken <- c("session", "job", "helper", "worker")
  expect_setequal(ravemanager:::session_process_set(pids[["session"]], ravemanager:::process_table()), pids[taken])
  expect_identical(ravemanager:::stop_session_processes(pids[["session"]], marker, wait = 5), TRUE)
  for (name in names(pids)) {
    expect_identical(ravemanager:::process_alive(pids[[name]]), !(name %in% taken), label = name)
  }
})

# ---- the processes a stop takes -------------------------------------------------

# A process table as process_table() gives it, from rows c(pid, ppid, pgid,
# uid); each process gets a start time of its own
fake_process_table <- function(rows) {
  rows <- do.call(rbind, rows)
  data.frame(
    pid = as.integer(rows[, 1]), ppid = as.integer(rows[, 2]), pgid = as.integer(rows[, 3]),
    uid = as.integer(rows[, 4]),
    start = sprintf("Mon Dec 14 10:%02d:%02d 2026", (rows[, 1] %/% 60) %% 60, rows[, 1] %% 60),
    stringsAsFactors = FALSE
  )
}

# A session (100, leading its group) started from a shell (50), as RAVE's
# helpers leave it: forks in its group, a callr job (110) in a group of its
# own with an orphan in it, an orphan in the session's group (a parallelly
# PSOCK worker), and processes that are not the session's
session_tree_rows <- list(
  c(1, 0, 1, 0),          # launchd
  c(50, 1, 50, 501),      # the shell that ran `rave start`
  c(100, 50, 100, 501),   # the session
  c(101, 100, 100, 501),  # its child
  c(102, 101, 100, 501),  # a grandchild
  c(110, 100, 110, 501),  # a callr job, leading a group of its own
  c(111, 110, 110, 501),  # the job's child
  c(112, 1, 110, 501),    # an orphan in the job's group
  c(120, 1, 100, 501),    # an orphan in the session's group
  c(130, 100, 100, 0),    # a child of another account
  c(200, 50, 200, 501),   # another program the shell started
  c(51, 50, 50, 501),     # another process in the shell's group
  c(300, 1, 250, 501)     # an orphan of a group whose leader (250) is gone
)

test_that("session_process_set() takes the session, its descendants and the groups they lead", {
  table <- fake_process_table(session_tree_rows)
  set <- ravemanager:::session_process_set(100L, table, self = 9999L)
  expect_setequal(set, c(100L, 101L, 102L, 110L, 111L, 112L, 120L))
  expect_type(set, "integer")
  # Not in the table, not a pid, launchd: nothing
  expect_identical(ravemanager:::session_process_set(99L, table, self = 9999L), integer())
  expect_identical(ravemanager:::session_process_set(NA, table, self = 9999L), integer())
  expect_identical(ravemanager:::session_process_set(1L, table, self = 9999L), integer())
  # A session that does not lead its group (here the shell's): the group's
  # other processes and its leader are not the session's
  shared <- fake_process_table(list(
    c(1, 0, 1, 0), c(50, 1, 50, 501), c(51, 50, 50, 501),
    c(100, 50, 50, 501), c(101, 100, 50, 501), c(102, 1, 50, 501)
  ))
  expect_setequal(ravemanager:::session_process_set(100L, shared, self = 9999L), c(100L, 101L))
})

test_that("session_process_set() never takes the stopper or its ancestors", {
  table <- fake_process_table(c(session_tree_rows, list(
    c(400, 1, 100, 501),    # an orphan in the session's group that runs the stop
    c(401, 1, 100, 501),    # another orphan in that group ...
    c(402, 401, 402, 501)   # ... whose child runs the stop
  )))
  expect_setequal(
    ravemanager:::session_process_set(100L, table, self = 400L),
    c(100L, 101L, 102L, 110L, 111L, 112L, 120L, 401L, 402L)
  )
  expect_setequal(
    ravemanager:::session_process_set(100L, table, self = 402L),
    c(100L, 101L, 102L, 110L, 111L, 112L, 120L, 400L)
  )
  # The session is an ancestor of the stopper (a session that runs `rave
  # session stop`): nothing
  expect_identical(ravemanager:::session_process_set(100L, table, self = 111L), integer())
  expect_identical(ravemanager:::session_process_set(100L, table, self = 100L), integer())
})

test_that("same_processes() keeps a pid only while the same process has it", {
  before <- fake_process_table(list(c(10, 1, 10, 501), c(11, 10, 10, 501), c(12, 10, 10, 501)))
  after <- before[before$pid != 12L, ]
  # Pid 11 ended, and another program got it
  after$start[after$pid == 11L] <- "Tue Dec 15 09:00:00 2026"
  expect_identical(ravemanager:::same_processes(c(10L, 11L, 12L, 13L), before, after), 10L)
  expect_identical(ravemanager:::same_processes(integer(), before, after), integer())
})

test_that("process_table() and process_command_table() have this process, one line each", {
  skip_on_cran()
  # NOTE: OS-specific
  skip_if(test_on_windows(), "Windows has no /bin/ps")
  ps <- function(field) {
    trimws(system2("/bin/ps", c("-ww", "-p", Sys.getpid(), "-o", paste0(field, "=")), stdout = TRUE))
  }
  table <- ravemanager:::process_table()
  expect_identical(names(table), c("pid", "ppid", "pgid", "uid", "start"))
  expect_identical(anyDuplicated(table$pid), 0L)
  me <- table[table$pid == Sys.getpid(), , drop = FALSE]
  expect_identical(nrow(me), 1L)
  expect_identical(me$ppid, as.integer(ps("ppid")))
  expect_identical(me$pgid, as.integer(ps("pgid")))
  expect_identical(me$uid, as.integer(ps("uid")))
  # The lstart text, such as "Fri Dec  4 10:48:23 2026"
  expect_identical(me$start, ps("lstart"))
  expect_gte(nchar(me$start), 20L)

  # A newline in an argument is shown as \012 on macOS and as a space on
  # Linux: still one line
  dir <- tempfile("args-")
  dir.create(dir)
  on.exit(unlink(dir, recursive = TRUE), add = TRUE)
  spawn_group_script(dir, c('echo $$ > "$1/pid"', 'exec -a "first line\nsecond line" /bin/sleep 30'))
  pid <- read_pid_file(file.path(dir, "pid"))
  stop_later <- killer(pid)
  on.exit(stop_later(), add = TRUE)
  commands <- ravemanager:::process_command_table()
  expect_identical(names(commands), c("pid", "uid", "command"))
  mine <- commands[commands$pid == Sys.getpid(), , drop = FALSE]
  expect_identical(nrow(mine), 1L)
  expect_identical(mine$uid, me$uid)
  expect_identical(mine$command, ps("command"))
  for (i in 1:50) {
    commands <- ravemanager:::process_command_table()
    if (any(commands$pid == pid & startsWith(commands$command, "first"))) break
    Sys.sleep(0.1)
  }
  # NOTE: OS-specific
  expect_identical(commands$command[commands$pid == pid],
                   if (test_on_linux()) "first line second line 30" else "first line\\012second line 30")
})

test_that("process_command_table() and process_has_marker() read a command line that is not valid UTF-8", {
  skip_on_cran()
  # NOTE: OS-specific
  skip_if(test_on_windows(), "Windows has no /bin/ps")
  # In a UTF-8 locale ps prints such bytes as they are, and a character-wise
  # regular expression of R stops with an error on them
  old_ctype <- Sys.getlocale("LC_CTYPE")
  old_lc_all <- Sys.getenv("LC_ALL", unset = NA)
  on.exit({
    Sys.setlocale("LC_CTYPE", old_ctype)
    if (is.na(old_lc_all)) Sys.unsetenv("LC_ALL") else Sys.setenv(LC_ALL = old_lc_all)
  }, add = TRUE)
  # NOTE: OS-specific
  # A UTF-8 locale that the system has: Ubuntu always has C.UTF-8, and often
  # no en_US.UTF-8
  utf8 <- if (test_on_linux()) "C.UTF-8" else "en_US.UTF-8"
  skip_if(identical(suppressWarnings(Sys.setlocale("LC_CTYPE", utf8)), ""), paste("no", utf8, "locale"))
  Sys.setenv(LC_ALL = utf8)
  dir <- tempfile("bytes-")
  dir.create(dir)
  on.exit(unlink(dir, recursive = TRUE), add = TRUE)
  # Its arguments have the bytes 0xff 0xfe, which are no UTF-8 character
  spawn_group_script(dir, c('echo $$ > "$1/pid"', "exec -a $'rave-pkg-start:T22 \\xff\\xfe' /bin/sleep 30"))
  pid <- read_pid_file(file.path(dir, "pid"))
  stop_later <- killer(pid)
  on.exit(stop_later(), add = TRUE)
  expect_true(wait_for_marker(pid, "rave-pkg-start:T22"))
  commands <- ravemanager:::process_command_table()
  expect_true(pid %in% commands$pid)
  uid <- commands$uid[commands$pid == pid]
  expect_identical(ravemanager:::pkg_session_pids("/nowhere", table = commands, uid = uid), integer())
})

# The scripts of a session that RAVE's helpers have used, all writing their
# pids to files in the folder $1. tree.sh, run in this test's process group,
# starts a bystander (a sleep that stays in this group), then session.sh as
# the leader of a process group of its own, and stays as the session's
# parent. session.sh carries `marker`; it leaves an orphan in its own group
# (as a parallelly PSOCK worker: its parent, a subshell, has ended) and starts
# a job with job control (set -m), which leads a group of its own (as a callr
# job) and leaves an orphan in it.
write_tree_scripts <- function(dir, marker) {
  writeLines(c(
    'echo $$ > "$1/starter.pid"',
    '/bin/sleep 60 &',
    'echo $! > "$1/bystander.pid"',
    sprintf('/usr/bin/perl -e %s /bin/bash "$1/session.sh" "$1" &', shQuote("setpgrp(0,0); exec @ARGV")),
    'wait'
  ), file.path(dir, "tree.sh"))
  writeLines(c(
    'echo $$ > "$1/session.pid"',
    '( /bin/sleep 60 & echo $! > "$1/orphan.pid" )',
    'set -m',
    '/bin/bash -c \'( /bin/sleep 60 & echo $! > "$1/job-orphan.pid" ); exec /bin/sleep 60\' job "$1" &',
    'echo $! > "$1/job.pid"',
    'set +m',
    sprintf('exec -a "rave-session %s" /bin/sleep 60', marker)
  ), file.path(dir, "session.sh"))
}

test_that("stop_session_processes() takes the session's descendants and the orphans of the groups they lead", {
  skip_on_cran()
  # NOTE: OS-specific
  skip_if(test_on_windows(), "Windows has no process groups")
  marker <- "rave-pkg-start:T22"
  dir <- tempfile("tree-")
  dir.create(dir)
  on.exit(unlink(dir, recursive = TRUE), add = TRUE)
  write_tree_scripts(dir, marker)
  system2("/bin/bash", c(shQuote(file.path(dir, "tree.sh")), shQuote(dir)),
          wait = FALSE, stdout = FALSE, stderr = FALSE)
  names <- c("starter", "bystander", "session", "orphan", "job", "job-orphan")
  pids <- vapply(names, function(name) read_pid_file(file.path(dir, paste0(name, ".pid"))), 0L)
  # What is left is killed, each process by its pid (the starter and the
  # bystander are in this test's group)
  stop_later <- killer(pids)
  on.exit(stop_later(), add = TRUE)
  expect_false(anyNA(pids))
  expect_true(wait_for_marker(pids[["session"]], marker))
  pgid <- function(pid) as.integer(ravemanager:::ps_value(pid, "pgid"))
  ppid <- function(pid) as.integer(ravemanager:::ps_value(pid, "ppid"))
  # The orphans' parents, two subshells, end at once
  for (i in 1:50) {
    if (identical(ppid(pids[["orphan"]]), 1L) && identical(ppid(pids[["job-orphan"]]), 1L)) break
    Sys.sleep(0.1)
  }
  mine <- pgid(Sys.getpid())
  expect_identical(pgid(pids[["session"]]), pids[["session"]])
  expect_identical(ppid(pids[["session"]]), pids[["starter"]])
  expect_identical(c(pgid(pids[["orphan"]]), ppid(pids[["orphan"]])), c(pids[["session"]], 1L))
  expect_identical(c(pgid(pids[["job"]]), ppid(pids[["job"]])), c(pids[["job"]], pids[["session"]]))
  expect_identical(c(pgid(pids[["job-orphan"]]), ppid(pids[["job-orphan"]])), c(pids[["job"]], 1L))
  expect_identical(c(pgid(pids[["starter"]]), pgid(pids[["bystander"]])), c(mine, mine))

  expect_identical(ravemanager:::stop_session_processes(pids[["session"]], marker, wait = 5), TRUE)
  taken <- pids[c("session", "orphan", "job", "job-orphan")]
  for (i in 1:30) {
    if (!any(vapply(taken, ravemanager:::process_alive, NA))) break
    Sys.sleep(0.1)
  }
  for (name in names(taken)) {
    expect_false(ravemanager:::process_alive(taken[[name]]), label = name)
  }
  # The session's parent and the bystander, in this test's group, stay
  expect_true(ravemanager:::process_alive(pids[["starter"]]))
  expect_true(ravemanager:::process_alive(pids[["bystander"]]))
})

test_that("stop_session_processes() sends KILL to what ignores TERM, after one wait for all the sessions", {
  skip_on_cran()
  # NOTE: OS-specific
  skip_if(test_on_windows(), "Windows has no TERM and KILL signals")
  marker <- "rave-pkg-start:T22"
  sessions <- integer()
  children <- integer()
  for (k in 1:2) {
    dir <- tempfile("stubborn-")
    dir.create(dir)
    on.exit(unlink(dir, recursive = TRUE), add = TRUE)
    # The session and its child ignore TERM (bash's trap '' is kept across
    # fork and exec)
    spawn_group_script(dir, c(
      "trap '' TERM",
      '/bin/sleep 60 &',
      'echo $! > "$1/child.pid"',
      'echo $$ > "$1/session.pid"',
      sprintf('exec -a "rave-session %s" /bin/sleep 60', marker)
    ))
    sessions[[k]] <- read_pid_file(file.path(dir, "session.pid"))
    children[[k]] <- read_pid_file(file.path(dir, "child.pid"))
  }
  stop_later <- killer(c(sessions, children))
  on.exit(stop_later(), add = TRUE)
  for (pid in sessions) {
    expect_true(wait_for_marker(pid, marker))
  }
  started <- Sys.time()
  expect_identical(ravemanager:::stop_session_processes(sessions, marker, wait = 3), c(TRUE, TRUE))
  elapsed <- as.numeric(difftime(Sys.time(), started, units = "secs"))
  # One wait of 3 s for both sessions, then KILL: one wait per session would
  # take 6 s or more. The spawns around the wait (ps, kill) leave room below
  # 5 s on a slow runner
  expect_gte(elapsed, 3)
  expect_lt(elapsed, 5)
  for (pid in c(sessions, children)) {
    for (i in 1:20) {
      if (!ravemanager:::process_alive(pid)) break
      Sys.sleep(0.1)
    }
    expect_false(ravemanager:::process_alive(pid))
  }
})

test_that("stop_session_processes() sends no bare '-' target when the session leads no group", {
  marker <- "rave-pkg-start:T22"
  # One session (pid 4001), in the group of its parent: it leads no group
  table <- data.frame(
    pid = c(1L, 3000L, 4001L), ppid = c(0L, 1L, 3000L), pgid = c(1L, 3000L, 3000L),
    uid = 501L, start = "Mon Dec 14 10:00:00 2026", stringsAsFactors = FALSE
  )
  sent <- list()
  testthat::local_mocked_bindings(
    process_has_marker = function(pid, marker) TRUE,
    process_table = function() table,
    process_still_runs = function(pid, start) FALSE,
    send_signal = function(signal, targets) {
      sent[[length(sent) + 1L]] <<- list(signal = signal, targets = targets)
      invisible()
    },
    .package = "ravemanager"
  )
  expect_identical(ravemanager:::stop_session_processes(4001L, marker, wait = 1), TRUE)
  expect_identical(sent[[1]]$signal, "TERM")
  expect_identical(sent[[1]]$targets, 4001L)
  for (call in sent) {
    expect_false("-" %in% call$targets)
  }
})

# ---- the pkg sessions of an installation ------------------------------------------

# The library line `rave start` writes as its command line shows it: on macOS
# R's front end shows each space of its -e code as ~+~
pkg_library_line <- function(root, build = "r4.6") {
  ravemanager:::code_on_command_line(sprintf('.libPaths(c("%s/%s/library", .libPaths()))', root, build))
}

test_that("pkg_session_pids() finds this account's processes with the session prefix and the root's library line", {
  root <- "/Applications/my rave"
  table <- data.frame(
    pid = 11:16,
    uid = c(501L, 501L, 501L, 0L, 501L, 501L),
    command = c(
      paste("R -e", pkg_library_line(root), "~n~#~+~rave-pkg-start:2026.12.0~n~source(x)"),
      paste("R -e", pkg_library_line("/Applications/rave"), "~n~#~+~rave-pkg-start:2026.12.0"),
      paste("R -e", pkg_library_line(root), "~n~#~+~rave-pkg-launcher:2026.12.0"),
      paste("R -e", pkg_library_line(root), "~n~#~+~rave-pkg-start:2026.12.0"),
      paste("R -e", pkg_library_line(paste0(root, "-old")), "~n~#~+~rave-pkg-start:2026.11.0"),
      paste("R -e", pkg_library_line(root, "r4.5"), "~n~#~+~rave-pkg-start:2025.06.1")
    ),
    stringsAsFactors = FALSE
  )
  # Any build under the root; not another root, not without the prefix, not
  # another account's
  expect_identical(ravemanager:::pkg_session_pids(root, table = table, uid = 501L), c(11L, 16L))
  expect_identical(ravemanager:::pkg_session_pids(paste0(root, "/"), table = table, uid = 501L), c(11L, 16L))
  expect_identical(ravemanager:::pkg_session_pids("/Applications/rave", table = table, uid = 501L), 12L)
  expect_identical(ravemanager:::pkg_session_pids(root, table = table, uid = 0L), 14L)
  expect_identical(ravemanager:::pkg_session_pids("", table = table, uid = 501L), integer())
  expect_identical(ravemanager:::pkg_session_pids("/", table = table, uid = 501L), integer())
  expect_identical(ravemanager:::session_marker_prefix, "rave-pkg-start:")
})

test_that("unrecorded_session_pids() keeps a scan hit only when no other hit and no recorded session is among its ancestors", {
  table <- fake_process_table(list(
    c(1, 0, 1, 0),          # launchd
    c(50, 1, 50, 501),      # a shell in Terminal
    c(100, 50, 100, 501),   # a session it started, with no record
    c(101, 100, 100, 501),  # a worker the session forked (same command line)
    c(102, 101, 100, 501),  # a fork of that worker
    c(300, 1, 300, 501),    # a recorded session
    c(301, 300, 300, 501),  # a worker it forked
    c(400, 1, 400, 501)     # another session with no record
  ))
  hits <- c(100L, 101L, 102L, 300L, 301L, 400L, 500L)
  # 500 has ended since the scan: nothing says it is a fork. The recorded
  # session is not one without a record, nor is its worker.
  expect_identical(ravemanager:::unrecorded_session_pids(hits, known = 300L, table = table), c(100L, 400L, 500L))
  # Without the record, that session has none, and its worker goes with it
  expect_identical(ravemanager:::unrecorded_session_pids(hits, table = table), c(100L, 300L, 400L, 500L))
  # A recorded session that the scan missed still takes its worker
  expect_identical(ravemanager:::unrecorded_session_pids(c(100L, 301L), known = 300L, table = table), 100L)
  expect_identical(ravemanager:::unrecorded_session_pids(integer(), known = 300L, table = table), integer())
})

test_that("pkg_session_pids() finds a stand-in of this account through ps, under a root with a space", {
  skip_on_cran()
  # NOTE: OS-specific
  skip_if(test_on_windows(), "Windows has no /bin/ps")
  root <- file.path(true_path(tempdir()), "pkg sessions root")
  other <- file.path(true_path(tempdir()), "pkg sessions other")
  dirs <- character()
  on.exit(unlink(dirs, recursive = TRUE), add = TRUE)
  # A process whose arguments are `text` (bash's exec -a), in a group of its own
  spawn_args <- function(text) {
    dir <- tempfile("standin-")
    dir.create(dir)
    dirs <<- c(dirs, dir)
    spawn_group_script(dir, c('echo $$ > "$1/pid"', sprintf('exec -a %s /bin/sleep 30', shQuote(text))))
    read_pid_file(file.path(dir, "pid"))
  }
  marker <- "rave-pkg-start:T22"
  found <- spawn_args(paste("R -e", pkg_library_line(root), "~n~#~+~", marker))
  elsewhere <- spawn_args(paste("R -e", pkg_library_line(other), "~n~#~+~", marker))
  unmarked <- spawn_args(paste("R -e", pkg_library_line(root), "~n~#~+~rave-pkg-launcher:T22"))
  stop_later <- killer(c(found, elsewhere, unmarked))
  on.exit(stop_later(), add = TRUE)
  for (pid in c(found, elsewhere)) {
    expect_true(wait_for_marker(pid, marker))
  }
  expect_identical(ravemanager:::pkg_session_pids(root), found)
  expect_identical(ravemanager:::pkg_session_pids(other), elsewhere)
})

test_that("on Windows pkg_session_pids() finds a session of a root with a letter that is not ASCII, in any case", {
  skip_on_cran()
  skip_if_not_windows()
  root <- file.path(true_path(tempdir()), "pkg s\u00e9ssions root")
  pid <- spawn_marked_r(
    sprintf(".libPaths(c(%s, .libPaths())); Sys.sleep(60)", encodeString(file.path(root, "current", "library"), quote = "\"")),
    marker = "rave-pkg-start:T22"
  )
  on.exit(kill_process_group(pid), add = TRUE)
  expect_identical(ravemanager:::pkg_session_pids(root), pid)
  expect_identical(ravemanager:::pkg_session_pids(toupper(root)), pid)
  expect_identical(ravemanager:::pkg_session_pids(gsub("/", "\\", root, fixed = TRUE)), pid)
  expect_identical(ravemanager:::pkg_session_pids(paste(root, "2")), integer())
})

# ---- rave session list and rave session stop -------------------------------------

# Runs `expr` and returns list(value, output, messages): what it printed on
# standard output, and its messages (standard error)
run_command <- function(expr) {
  messages <- character()
  output <- utils::capture.output(value <- withCallingHandlers(expr, message = function(m) {
    messages <<- c(messages, sub("\n$", "", conditionMessage(m)))
    invokeRestart("muffleMessage")
  }))
  list(value = value, output = output, messages = messages)
}

# Records Session-<id>/server.dcf with these fields
write_session_record <- function(paths, id, fields) {
  dir <- ravemanager:::session_log_dir(id, paths)
  dir.create(dir, recursive = TRUE, showWarnings = FALSE)
  path <- file.path(dir, "server.dcf")
  ravemanager:::write_state_dcf(path, c(SessionId = id, fields))
  path
}

test_that("session_list_command() prints the profile's sessions, and a session of any build runs", {
  skip_on_cran()
  skip_if_no_processes()
  paths <- ravemanager:::rave_paths(home = cli_test_home())
  root <- temp_path("pkgroot-")
  on.exit(unlink(root, recursive = TRUE), add = TRUE)
  profile <- make_test_profile(root)
  session_root <- as.character(ravemanager:::session_root_for_profile(profile))
  ids <- c("session-261214-153102-EST-AB12", "session-261214-153200-EST-CD34")
  for (id in ids) {
    dir.create(file.path(session_root, id), recursive = TRUE)
  }
  # The newer session runs in an older build: its process has that build's
  # marker (and its id), and its port takes no connection yet
  pid <- spawn_marked_r("Sys.sleep(60)", marker = paste("rave-pkg-start:2025.01.1 --session", ids[[2]]))
  stop_later <- killer(pid)
  on.exit(stop_later(), add = TRUE)
  port <- free_port()
  write_session_record(paths, ids[[1]], c(Status = "running", Pid = "1", Port = "8788"))
  write_session_record(paths, ids[[2]], c(Status = "running", Pid = pid, Port = port))
  res <- run_command(ravemanager:::session_list_command(paths, profile))
  expect_identical(res$value, 0L)
  expect_identical(res$output, c(
    paste(ids[[2]], "starting", port, sep = "\t"),
    paste(ids[[1]], "stopped", "8788", sep = "\t")
  ))
  expect_identical(res$messages, character())
  # A profile with problems: they go to standard error
  broken <- run_command(ravemanager:::session_list_command(paths, tempfile("missing-")))
  expect_identical(broken$output, character())
  expect_gt(length(broken$messages), 0)
})

test_that("session_stop_command() --all stops the recorded sessions of any build and the installation's unrecorded ones", {
  skip_on_cran()
  skip_if_no_processes()
  paths <- ravemanager:::rave_paths(home = cli_test_home())
  root <- temp_path("pkgroot-")
  on.exit(unlink(root, recursive = TRUE), add = TRUE)
  profile <- make_test_profile(root)
  # The installation's root: only a path, as bin/rave passes it
  install <- file.path(true_path(tempdir()), "install root")
  library_code <- function(root) {
    sprintf(".libPaths(c(%s, .libPaths())); Sys.sleep(60)", deparse(file.path(root, "r4.6", "library")))
  }
  id <- "session-261214-153102-EST-AB12"
  # A recorded session of an older build (the marker and its id on its
  # command line)
  recorded <- spawn_marked_r("Sys.sleep(60)", marker = paste("rave-pkg-start:2025.01.1 --session", id))
  stop_recorded <- killer(recorded)
  on.exit(stop_recorded(), add = TRUE)
  dcf <- write_session_record(paths, id, c(Status = "running", Pid = recorded, Port = "8788"))
  # A session started from Terminal (no record), and one of another
  # installation
  unrecorded <- spawn_marked_r(library_code(install), marker = "rave-pkg-start:2026.12.0")
  elsewhere <- spawn_marked_r(library_code(file.path(true_path(tempdir()), "other root")),
                              marker = "rave-pkg-start:2026.12.0")
  stop_later <- killer(c(unrecorded, elsewhere))
  on.exit(stop_later(), add = TRUE)
  for (pid in c(recorded, unrecorded, elsewhere)) {
    expect_true(wait_for_marker(pid, "rave-pkg-start:"))
  }

  res <- run_command(ravemanager:::session_stop_command("--all", install, paths, profile, wait = 5))
  expect_identical(res$value, 0L)
  expect_identical(res$messages, character())
  expect_identical(res$output, c(paste("Stopped", id), sprintf("Stopped RAVE (process %d)", unrecorded)))
  expect_false(ravemanager:::process_alive(recorded))
  expect_false(ravemanager:::process_alive(unrecorded))
  expect_true(ravemanager:::process_alive(elsewhere))
  record <- ravemanager:::read_state_dcf(dcf)
  expect_identical(record[["Status"]], "stopped")
  expect_match(record[["Stopped"]], "^[0-9]{4}-[0-9]{2}-[0-9]{2}T")
  expect_identical(record[["ExitStatus"]], "")
  expect_identical(record[["Pid"]], as.character(recorded))

  res <- run_command(ravemanager:::session_stop_command("--all", install, paths, profile, wait = 5))
  expect_identical(res$value, 0L)
  expect_identical(res$output, "No running sessions.")
})

test_that("session_stop_command() --all reports an unrecorded session once, and its forked workers end with it", {
  skip_on_cran()
  # NOTE: OS-specific
  skip_if(test_on_windows(), "Windows has no fork (parallel::mcparallel())")
  paths <- ravemanager:::rave_paths(home = cli_test_home())
  root <- temp_path("pkgroot-")
  on.exit(unlink(root, recursive = TRUE), add = TRUE)
  profile <- make_test_profile(root)
  install <- file.path(true_path(tempdir()), "install root")
  forks_file <- tempfile("forks-")
  # A session started from Terminal (no record) that forks two workers, as
  # future's multicore does (parallel::mcparallel()): a fork keeps the
  # session's command line, so it is a scan hit as well
  session <- spawn_marked_r(paste0(
    sprintf(".libPaths(c(%s, .libPaths())); ", deparse(file.path(install, "r4.6", "library"))),
    "jobs <- lapply(1:2, function(i) parallel::mcparallel(Sys.sleep(60))); ",
    sprintf("writeLines(as.character(vapply(jobs, function(job) job$pid, 0L)), %s); ", deparse(forks_file)),
    "Sys.sleep(60)"
  ), marker = "rave-pkg-start:2026.12.0")
  forks <- integer()
  for (i in 1:100) {
    forks <- if (file.exists(forks_file)) suppressWarnings(as.integer(readLines(forks_file, warn = FALSE))) else integer()
    if (length(forks) == 2 && !anyNA(forks)) break
    Sys.sleep(0.1)
  }
  stop_later <- killer(c(session, forks))
  on.exit(stop_later(), add = TRUE)
  expect_length(forks, 2)
  expect_true(wait_for_marker(session, "rave-pkg-start:"))
  expect_setequal(ravemanager:::pkg_session_pids(install), c(session, forks))

  res <- run_command(ravemanager:::session_stop_command("--all", install, paths, profile, wait = 5))
  expect_identical(res$value, 0L)
  expect_identical(res$messages, character())
  expect_identical(res$output, sprintf("Stopped RAVE (process %d)", session))
  for (pid in c(session, forks)) {
    expect_false(ravemanager:::process_alive(pid))
  }
})

test_that("session_stop_command() <id> stops a session of any build, and says when it cannot", {
  skip_on_cran()
  skip_if_no_processes()
  paths <- ravemanager:::rave_paths(home = cli_test_home())
  root <- temp_path("pkgroot-")
  on.exit(unlink(root, recursive = TRUE), add = TRUE)
  profile <- make_test_profile(root)
  install <- file.path(true_path(tempdir()), "install root")
  ids <- c("session-261214-153102-EST-AB12", "session-261214-153200-EST-CD34")
  # Each with the marker and its own id on its command line
  pid <- spawn_marked_r("Sys.sleep(60)", marker = paste("rave-pkg-start:2025.01.1 --session", ids[[1]]))
  other <- spawn_marked_r("Sys.sleep(60)", marker = paste("rave-pkg-start:2025.01.1 --session", ids[[2]]))
  stop_later <- killer(c(pid, other))
  on.exit(stop_later(), add = TRUE)
  dcf <- write_session_record(paths, ids[[1]], c(Status = "running", Pid = pid, Port = "8788"))
  write_session_record(paths, ids[[2]], c(Status = "running", Pid = other, Port = "8789"))
  expect_true(wait_for_marker(pid, "rave-pkg-start:"))

  res <- run_command(ravemanager:::session_stop_command(ids[[1]], install, paths, profile, wait = 5))
  expect_identical(res$value, 0L)
  expect_identical(res$output, paste("Stopped", ids[[1]]))
  expect_false(ravemanager:::process_alive(pid))
  expect_true(ravemanager:::process_alive(other))
  expect_identical(ravemanager:::read_state_dcf(dcf)[["Status"]], "stopped")

  res <- run_command(ravemanager:::session_stop_command(ids[[1]], install, paths, profile, wait = 5))
  expect_identical(res$value, 0L)
  expect_identical(res$output, paste(ids[[1]], "is not running"))

  res <- run_command(ravemanager:::session_stop_command("session-261214-153999-EST-ZZ99", install, paths, profile))
  expect_identical(res$value, 1L)
  expect_identical(res$output, character())
  expect_identical(res$messages, "rave session stop: no session session-261214-153999-EST-ZZ99")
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
  skip_if_no_processes()
  paths <- ravemanager:::rave_paths(cli_test_home())
  id <- "session-261216-101112-EST-AB12"
  dir <- ravemanager:::session_log_dir(id, paths)
  dir.create(dir, recursive = TRUE)
  ravemanager:::write_state_dcf(
    file.path(dir, "server.dcf"),
    c(SessionId = id, Status = "running", Started = "2026-12-13T10:00:00-05:00")
  )
  expect_equal(
    as.numeric(ravemanager:::session_start_time(id, paths)),
    as.numeric(ravemanager:::parse_iso_time("2026-12-13T10:00:00-05:00"))
  )
  # A session started in Terminal has no record: its process's start
  pid <- spawn_marked_r("Sys.sleep(60)", marker = "rave-pkg-start:test")
  on.exit(kill_process_group(pid), add = TRUE)
  other <- "session-261216-101200-EST-CD34"
  start <- ravemanager:::session_start_time(other, paths, pid = pid)
  expect_lt(abs(as.numeric(difftime(Sys.time(), start, units = "secs"))), 60)
  # Neither
  expect_true(is.na(ravemanager:::session_start_time(other, paths)))
})

# ---- stop_build_sessions(): `rave update|install --stop-running` ------------

# The processes of `pids` alone, as process_command_table() shows them: with
# this table, stop_build_sessions() can never reach a real RAVE of this computer
only_these <- function(pids) {
  table <- ravemanager:::process_command_table()
  table[table$pid %in% pids, , drop = FALSE]
}

test_that("stop_build_sessions() stops the sessions of its build and no other build's", {
  skip_on_cran()
  skip_if_no_processes()
  build <- paste0("T-sb-", Sys.getpid())
  other <- paste0("T-sbx-", Sys.getpid())
  pids <- c(
    spawn_marked_r("Sys.sleep(60)", marker = paste0("rave-pkg-start:", build)),
    spawn_marked_r("Sys.sleep(60)", marker = paste0("rave-pkg-start:", build))
  )
  spare <- spawn_marked_r("Sys.sleep(60)", marker = paste0("rave-pkg-start:", other))
  on.exit(for (pid in c(pids, spare)) kill_process_group(pid), add = TRUE)
  stop_them <- function(id, ...) {
    out <- capture.output(
      status <- ravemanager:::stop_build_sessions(id, ..., table = only_these(c(pids, spare)))
    )
    list(status = status, out = out)
  }

  # Without a build id nothing is a session of it: nothing is stopped
  for (id in list("", NA_character_, character(), 1L)) {
    expect_identical(stop_them(id, wait = 1), list(status = 0L, out = character()))
  }
  expect_true(all(vapply(c(pids, spare), process_alive, NA)))

  done <- stop_them(build, wait = 5)
  expect_identical(done$status, 0L)
  expect_setequal(done$out, sprintf("Stopped RAVE (process %d)", pids))
  expect_false(any(vapply(pids, process_alive, NA)))
  expect_true(process_alive(spare))
  # None is left: nothing to say
  expect_identical(stop_them(build, wait = 1), list(status = 0L, out = character()))
})

test_that("list_build_sessions() prints the process of each session of its build, one per line", {
  skip_on_cran()
  skip_if_no_processes()
  build <- paste0("T-lb-", Sys.getpid())
  other <- paste0("T-lbx-", Sys.getpid())
  pids <- c(
    spawn_marked_r("Sys.sleep(60)", marker = paste0("rave-pkg-start:", build)),
    spawn_marked_r("Sys.sleep(60)", marker = paste0("rave-pkg-start:", build))
  )
  spare <- spawn_marked_r("Sys.sleep(60)", marker = paste0("rave-pkg-start:", other))
  on.exit(for (pid in c(pids, spare)) kill_process_group(pid), add = TRUE)
  list_them <- function(id, ...) {
    run_command(ravemanager:::list_build_sessions(id, ..., table = only_these(c(pids, spare))))
  }

  for (everyone in c(TRUE, FALSE)) {
    listed <- list_them(build, everyone = everyone)
    expect_identical(listed$value, 0L)
    expect_setequal(listed$output, as.character(pids))
  }
  expect_identical(list_them("")$output, character())

  # As another account: its own sessions only, unless `everyone`'s are asked for
  expect_identical(list_them(build, everyone = FALSE, uid = 999999L)$output, character())
  expect_setequal(list_them(build, everyone = TRUE, uid = 999999L)$output, as.character(pids))
  # An account whose user id cannot be read cannot tell which are its own
  unknown <- list_them(build, uid = NA_integer_)
  expect_identical(unknown$value, 1L)
  expect_identical(unknown$output, character())
  expect_match(unknown$messages, "user id could not be read", fixed = TRUE)
})

test_that("stop_build_sessions() leaves another account's session: unseen without `everyone`, reported with it", {
  skip_on_cran()
  skip_if_no_processes()
  build <- paste0("T-sbo-", Sys.getpid())
  pid <- spawn_marked_r("Sys.sleep(60)", marker = paste0("rave-pkg-start:", build))
  on.exit(kill_process_group(pid), add = TRUE)
  account <- ravemanager:::ps_value(pid, "user")
  # As an account that is neither the session's nor root
  stranger <- 999999L
  stop_as <- function(...) {
    messages <- character()
    out <- withCallingHandlers(
      capture.output(status <- ravemanager:::stop_build_sessions(build, ..., table = only_these(pid))),
      message = function(m) {
        messages <<- c(messages, conditionMessage(m))
        invokeRestart("muffleMessage")
      }
    )
    list(status = status, out = out, messages = messages)
  }

  expect_identical(
    stop_as(everyone = FALSE, wait = 1, uid = stranger),
    list(status = 0L, out = character(), messages = character())
  )
  expect_identical(
    stop_as(everyone = TRUE, wait = 1, uid = stranger),
    list(status = 1L, out = character(),
         messages = sprintf("Could not stop RAVE (process %d, account %s)\n", pid, account))
  )
  # An account whose user id cannot be read stops nothing
  expect_identical(
    stop_as(everyone = TRUE, wait = 1, uid = NA_integer_),
    list(status = 1L, out = character(),
         messages = "Could not stop RAVE: this account's user id could not be read.\n")
  )
  expect_true(process_alive(pid))

  # The session's own account stops it, with or without `everyone`
  expect_identical(
    stop_as(everyone = FALSE, wait = 5),
    list(status = 0L, out = sprintf("Stopped RAVE (process %d)", pid), messages = character())
  )
  expect_false(process_alive(pid))
})
