# The job store and the status rules of the `rave` command (R/cli-jobs.R):
# one folder per job under rave_paths()$jobs, and a status worked out on each
# read from the record and a table of processes. The tables here are made by
# hand, as process_command_table() gives them, so no process is started.

skip_on_os("windows")

# A scratch rave_paths() under a HOME whose name has spaces
jobs_test_paths <- function() {
  home <- file.path(cli_test_home(), "home with space")
  dir.create(home)
  ravemanager:::rave_paths(home = home)
}

# A process table as process_command_table() gives it
ps_rows <- function(pid = integer(), command = character()) {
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

job_view_keys <- c(
  "job", "type", "title", "status", "owner", "client", "created", "started", "finished",
  "profile", "command", "method", "session_id", "session_path", "host", "port", "url", "log",
  "start_log", "pid", "exit_status", "error", "stopped_by", "message", "warnings"
)

test_that("job_new_id() makes job-<yymmdd>-<HHMMSS>-<4> ids", {
  expect_identical(ravemanager:::job_id_pattern, "^job-[0-9]{6}-[0-9]{6}-[A-Z0-9]{4}$")
  time <- as.POSIXct("2026-12-16 14:30:05")
  ids <- vapply(1:50, function(i) ravemanager:::job_new_id(time), "")
  expect_true(all(grepl(ravemanager:::job_id_pattern, ids)))
  expect_true(all(startsWith(ids, "job-261216-143005-")))
  expect_gt(length(unique(ids)), 1L)
  expect_match(ravemanager:::job_new_id(), ravemanager:::job_id_pattern)
})

test_that("job_dir() is <jobs>/<job>, and refuses a string that is not a job id", {
  paths <- jobs_test_paths()
  job <- "job-261216-143005-AB12"
  expect_identical(ravemanager:::job_dir(job, paths), file.path(paths$jobs, job))
  for (bad in list("../x", "job-261216-143005-ab12", paste0(job, "/.."), NA_character_, character(), c(job, job))) {
    expect_error(ravemanager:::job_dir(bad, paths), "is not a job id", fixed = TRUE)
  }
})

test_that("job_create() twice in one second makes two jobs, and job_list_ids() lists the second first", {
  paths <- jobs_test_paths()
  t <- as.POSIXct("2026-12-16 14:30:05") + 0.2
  # The second job draws the first one's id first (taken: it draws again),
  # and its id sorts before the first one's: the order comes from CreatedAt
  drawn <- c("job-261216-143005-ZZZZ", "job-261216-143005-ZZZZ", "job-261216-143005-AAAA",
             "job-261216-143005-MMMM")
  testthat::local_mocked_bindings(job_new_id = function(time = Sys.time()) {
    id <- drawn[[1]]
    drawn <<- drawn[-1]
    id
  })
  a <- ravemanager:::job_create(
    "install", fields = c(Title = "Install r-a", Owner = "alice", Client = ""),
    words = c("install", "r-a"), paths = paths, time = t
  )
  b <- ravemanager:::job_create(
    "install", fields = list(Title = "Install r-b"), words = c("install", "r-b"), paths = paths,
    time = t + 0.1
  )
  expect_identical(a, "job-261216-143005-ZZZZ")
  expect_identical(b, "job-261216-143005-AAAA")
  expect_identical(ravemanager:::job_list_ids(paths), c(b, a))

  record <- ravemanager:::job_read(a, paths)
  expect_identical(record, c(
    Job = a, Type = "install", Created = ravemanager:::iso_time(t),
    CreatedAt = sprintf("%.6f", as.numeric(t)), Title = "Install r-a", Owner = "alice"
  ))
  expect_identical(ravemanager:::job_read(b, paths)[["CreatedAt"]], sprintf("%.6f", as.numeric(t + 0.1)))
  expect_identical(ravemanager:::job_words(a, paths), c("install", "r-a"))
  expect_identical(ravemanager:::job_words(b, paths), c("install", "r-b"))

  # Made at the same instant: then by id, the larger first
  m <- ravemanager:::job_create("update", words = "update", paths = paths, time = t + 0.1)
  expect_identical(ravemanager:::job_list_ids(paths), c(m, b, a))
})

test_that("job_create() keeps words as given, one per line, and no words is an empty args", {
  paths <- jobs_test_paths()
  words <- c("subject", "install", "/Users/a b/sub ject.zip", "", "--tag", "1.0")
  job <- ravemanager:::job_create("add_subject", words = words, paths = paths)
  expect_identical(ravemanager:::job_words(job, paths), words)
  none <- ravemanager:::job_create("update", paths = paths)
  expect_identical(ravemanager:::job_words(none, paths), character())
  expect_true(file.exists(file.path(ravemanager:::job_dir(none, paths), "args")))
  # The core fields stay the job's own
  other <- ravemanager:::job_create("update", fields = c(Job = "x", Type = "y", Title = "Update RAVE"), paths = paths)
  expect_identical(ravemanager:::job_read(other, paths)[c("Job", "Type", "Title")],
                   c(Job = other, Type = "update", Title = "Update RAVE"))
})

test_that("job_create() refuses a word with a line break and leaves no folder", {
  paths <- jobs_test_paths()
  for (word in c("r-a\nb", "r-a\rb", "\n")) {
    expect_error(
      ravemanager:::job_create("install", words = c("install", word), paths = paths),
      "A job's words cannot hold a line break.", fixed = TRUE
    )
  }
  expect_identical(list.files(paths$jobs, all.files = TRUE, no.. = TRUE), character())
  expect_identical(ravemanager:::job_list_ids(paths), character())
})

test_that("job_list_ids() lists the job folders that hold a record, and none without the folder", {
  paths <- jobs_test_paths()
  expect_identical(ravemanager:::job_list_ids(paths), character())
  job <- ravemanager:::job_create("update", paths = paths)
  # A folder still being made (no job.dcf yet), other names, and a file
  dir.create(file.path(paths$jobs, "job-261216-143005-MAKE"))
  dir.create(file.path(paths$jobs, "notes"))
  file.create(file.path(paths$jobs, "job-261216-143005-FILE"))
  expect_identical(ravemanager:::job_list_ids(paths), job)
})

test_that("job_update() changes fields under the lock, and an empty value clears one", {
  paths <- jobs_test_paths()
  job <- ravemanager:::job_create(
    "install", fields = c(Title = "Install r-a", Owner = "alice"), words = "install", paths = paths
  )
  record <- ravemanager:::job_update(job, c(RunnerPid = "123", Title = "Install r-a and r-b"), paths)
  expect_identical(names(record), c("Job", "Type", "Created", "CreatedAt", "Title", "Owner", "RunnerPid"))
  expect_identical(record[["RunnerPid"]], "123")
  expect_identical(record[["Title"]], "Install r-a and r-b")
  expect_identical(ravemanager:::job_read(job, paths), record)

  # An empty value clears a field; a value of a list is written as text
  record <- ravemanager:::job_update(job, c(RunnerPid = "", Pid = "456"), paths)
  expect_false("RunnerPid" %in% names(record))
  expect_identical(record[["Pid"]], "456")
  expect_identical(ravemanager:::job_read(job, paths), record)
  record <- ravemanager:::job_update(job, list(Pid = 789L, Error = "it failed\nwith two lines"), paths)
  expect_identical(record[["Pid"]], "789")
  expect_identical(ravemanager:::job_read(job, paths)[["Error"]], "it failed\nwith two lines")

  # The change is made holding the lock of <dir>/job.dcf: while this R holds
  # it already, the change stops and the record stays as it was
  dcf <- file.path(ravemanager:::job_dir(job, paths), "job.dcf")
  expect_error(
    ravemanager:::with_file_lock(dcf, ravemanager:::job_update(job, c(Pid = "1"), paths)),
    "already holds the lock", fixed = TRUE
  )
  expect_identical(ravemanager:::job_read(job, paths)[["Pid"]], "789")
  expect_false(dir.exists(paste0(dcf, ".lock")))

  # No such job: an error, and no folder is made for it
  other <- "job-261216-143005-NONE"
  expect_error(ravemanager:::job_update(other, c(Pid = "1"), paths), "no job job-261216-143005-NONE", fixed = TRUE)
  expect_false(dir.exists(ravemanager:::job_dir(other, paths)))
  expect_identical(ravemanager:::job_read(other, paths), character())
})

test_that("job_log_footer() reads run_logged()'s footer, and is NULL without one", {
  dir <- cli_test_home()
  log <- file.path(dir, "output.log")
  writeLines(c(
    "# command: rave install r-foo", "# profile: installer", "# started: 2026-12-16T14:30:05-05:00",
    "ran install r-foo",
    "# finished 2026-12-16T14:30:07-05:00, exit status 0, 2 s",
    "# command: rave install r-foo",
    "# finished 2026-12-16T14:31:00-05:00, exit status 3, 1 s"
  ), log)
  footer <- ravemanager:::job_log_footer(log)
  expect_identical(names(footer), c("finished", "exit_status", "message"))
  expect_identical(footer$exit_status, 3L)
  expect_s3_class(footer$finished, "POSIXct")
  expect_equal(as.numeric(footer$finished),
               as.numeric(ravemanager:::parse_iso_time("2026-12-16T14:31:00-05:00")))
  # The last run printed nothing: the line above its header is an earlier run's
  expect_identical(footer$message, "")

  # Lines that are not the footer
  writeLines(c(
    "# command: rave install r-foo", "ran install r-foo",
    "# finished 2026-12-16T14:30:07-05:00, exit status 0, 2 s and more",
    "# finished 2026-12-16T14:30:07-05:00, exit status zero, 2 s",
    " # finished 2026-12-16T14:30:07-05:00, exit status 0, 2 s"
  ), log)
  expect_null(ravemanager:::job_log_footer(log))
  for (none in list(file.path(dir, "missing.log"), dir, "", NA_character_, character(), NULL)) {
    expect_null(ravemanager:::job_log_footer(none))
  }
  file.create(log)
  expect_null(ravemanager:::job_log_footer(log))

  # A long log: the footer is its last line
  writeLines(c(rep(strrep("x", 100), 3000), "# finished 2026-12-16T14:30:07-05:00, exit status 0, 2 s"), log)
  expect_identical(ravemanager:::job_log_footer(log)$exit_status, 0L)
  # Bytes that are not valid text do not stop it
  con <- file(log, "ab")
  writeBin(as.raw(c(0xff, 0xfe, 0x00, 0x0a)), con)
  writeLines("# finished 2026-12-16T14:30:09-05:00, exit status 1, 4 s", con)
  close(con)
  footer <- ravemanager:::job_log_footer(log)
  expect_identical(footer$exit_status, 1L)
  expect_identical(footer$message, "??")
  expect_true(validUTF8(footer$message))
})

test_that("job_log_footer() gives the command's last message before the footer, one short line", {
  dir <- cli_test_home()
  log <- file.path(dir, "output.log")
  header <- c(
    "# command: rave install r-foo", "# profile: installer", "# account: alice", "# build: 2026.12.9",
    "# pid: 4242", "# started: 2026-12-16T14:30:05-05:00"
  )
  footer <- "# finished 2026-12-16T14:30:07-05:00, exit status 1, 2 s"
  message_of <- function(...) {
    writeLines(c(...), log, useBytes = TRUE)
    ravemanager:::job_log_footer(log)$message
  }
  # A refusal of bin/rave, below the command's own output and blank lines
  refusal <- "RAVE is running (process 4242). Quit RAVE, then run rave install r-foo again."
  expect_identical(message_of(header, "Installing r-foo", "", refusal, "", "  ", footer), refusal)
  # A command that printed nothing has no message, nor does a log without a
  # footer (the command still runs)
  expect_identical(message_of(header, footer), "")
  expect_identical(message_of(footer), "")
  writeLines(c(header, refusal), log)
  expect_null(ravemanager:::job_log_footer(log))
  # Only the last run counts
  expect_identical(message_of(header, refusal, footer, header, "it went fine", footer), "it went fine")
  expect_identical(message_of(header, refusal, footer, header, footer), "")

  # R's error: its "Error" line, not the lines R adds below it (the calls,
  # the warnings, "Execution halted")
  error <- "Error in loadNamespace(x) : there is no package called 'ravemanager'"
  expect_identical(message_of(header, error, "Calls: loadNamespace -> withRestarts -> withOneRestart",
                              "Execution halted", footer), error)
  expect_identical(
    message_of(header, "Error in import_subject(project = \"demo\", subject = \"DemoSubject\") : ",
               "  the subject has no epochs", "In addition: Warning message:", "In f() : careful",
               "Execution halted", footer),
    "Error in import_subject(project = \"demo\", subject = \"DemoSubject\") : the subject has no epochs"
  )
  expect_identical(message_of(header, "Error: no Python", "Execution halted", footer), "Error: no Python")
  # Without an "Error" line, "Execution halted" is still not the message
  expect_identical(message_of(header, "something broke", "Execution halted", footer), "something broke")
  # Text as R prints it in a UTF-8 locale
  quoted <- "Error in library(foo) : there is no package called \u2018foo\u2019"
  expect_identical(message_of(header, enc2utf8(quoted), "Execution halted", footer), enc2utf8(quoted))

  # A line redrawn with carriage returns shows what was drawn last; colors go
  expect_identical(message_of(header, "\033[31mDownloading 10%\rDownloading 100%\033[0m", footer),
                   "Downloading 100%")
  # A long line is cut, to 200 characters with " ..." at the end
  long <- message_of(header, strrep("x", 500), footer)
  expect_identical(long, paste0(strrep("x", 196), " ..."))
  # A long log: only its end is read, and the message is still there
  expect_identical(message_of(header, rep(strrep("y", 100), 3000), refusal, footer), refusal)
})

test_that("job_process_alive() needs the pid in the table with the needle on its command line", {
  table <- ps_rows(c(101, 202), c("R --args job-runner job-261216-143005-AB12", "/usr/bin/vim notes"))
  expect_true(ravemanager:::job_process_alive(101L, "job-261216-143005-AB12", table))
  expect_true(ravemanager:::job_process_alive("101", "job-runner", table))
  expect_false(ravemanager:::job_process_alive(202L, "job-261216-143005-AB12", table))
  expect_false(ravemanager:::job_process_alive(303L, "job-261216-143005-AB12", table))
  # A pid alone never counts: no needle matches nothing
  for (needle in list("", NA_character_, character())) {
    expect_false(ravemanager:::job_process_alive(101L, needle, table))
  }
  for (pid in list(NA, "", character(), "x", 0L, -101L)) {
    expect_false(ravemanager:::job_process_alive(pid, "job-runner", table))
  }
  expect_false(ravemanager:::job_process_alive(101L, "job-runner", ps_rows()))
  # The needle is text, not a pattern
  expect_false(ravemanager:::job_process_alive(101L, "job-.*", table))
})

test_that("job_status() of a change job follows its runner, its command and its log footer", {
  paths <- jobs_test_paths()
  job <- "job-261216-143005-AB12"
  log <- file.path(paths$jobs, job, "output.log")
  dir.create(dirname(log), recursive = TRUE)
  table <- ps_rows(c(1, 101, 202), c("/sbin/launchd", runner_command(job), rave_command(job, paths)))
  no_runner <- table[table$pid != 101L, ]
  ended <- table[table$pid == 1L, ]
  status <- function(..., tab = table) {
    ravemanager:::job_status(c(Job = job, Type = "install", ...), tab, paths)
  }
  is_status <- function(value, expected, why = "") {
    expect_identical(as.character(value), expected)
    expect_identical(attr(value, "why"), why)
  }
  asked <- "2026-12-16T14:31:00-05:00"

  # queued: its runner waits for its turn (no Pid yet)
  is_status(status(RunnerPid = "101"), "queued")
  is_status(status(RunnerPid = "101", StopRequested = asked), "stopping")
  # running: its command lives, with or without its runner
  is_status(status(RunnerPid = "101", Pid = "202", Log = log), "running")
  is_status(status(Pid = "202", Log = log, tab = no_runner), "running")
  is_status(status(Pid = "202", Log = log, StopRequested = asked, tab = no_runner), "stopping")

  # Ended: the log's footer says how
  writeLines(c("ran install r-foo", "# finished 2026-12-16T14:30:07-05:00, exit status 0, 2 s"), log)
  is_status(status(RunnerPid = "101", Pid = "202", Log = log, tab = ended), "done")
  writeLines(c("ran install r-foo", "# finished 2026-12-16T14:30:07-05:00, exit status 3, 2 s"), log)
  is_status(status(Pid = "202", Log = log, tab = ended), "failed", "ran install r-foo (exit status 3)")
  # A command that printed nothing: the exit status alone
  writeLines(c("# command: rave install r-foo", "# finished 2026-12-16T14:30:07-05:00, exit status 3, 2 s"), log)
  is_status(status(Pid = "202", Log = log, tab = ended), "failed", "its command ended with exit status 3")
  writeLines("ran install r-foo", log)
  is_status(status(Pid = "202", Log = log, tab = ended), "failed",
            "its command ended without an exit status in its log")
  is_status(status(Pid = "202", tab = ended), "failed", "its command ended without an exit status in its log")
  # A stop was asked and it ended: stopped, whatever the log says
  is_status(status(Pid = "202", Log = log, StopRequested = asked, tab = ended), "stopped")

  # The runner ended before it started the command
  is_status(status(RunnerPid = "101", tab = no_runner), "failed", "its runner ended before the command started")
  is_status(status(RunnerPid = "101", StopRequested = asked, tab = no_runner), "stopped")
  # No runner was ever recorded, and the record has no time to say it is new
  is_status(status(tab = no_runner), "failed", "its runner did not start")
  # ... with the reason it recorded: the record holds it, so no `why`
  is_status(status(RunnerPid = "101", Error = "cannot start rave", tab = no_runner), "failed")

  # A change job is never "starting": the runner records Pid as its wait ends
  for (fields in list(c(RunnerPid = "101"), c(RunnerPid = "101", Pid = "202"))) {
    expect_false(identical(as.character(do.call(status, as.list(fields))), "starting"))
  }
})

test_that("job_status() of a job whose runner is not recorded yet reads queued (starting for a session) for 30 s, then failed", {
  # job_start() makes the record, spawns the runner, then records RunnerPid:
  # a new record without RunnerPid and Pid is in that moment, and the queue
  # must count it; an old one never got a runner
  paths <- jobs_test_paths()
  none <- ps_rows()
  made <- as.POSIXct("2026-12-16 14:30:05") + 0.25
  job <- "job-261216-143005-AB12"
  record <- function(type, ...) {
    c(Job = job, Type = type, Created = ravemanager:::iso_time(made),
      CreatedAt = sprintf("%.6f", as.numeric(made)), ...)
  }
  status_at <- function(record, seconds) {
    ravemanager:::job_status(record, none, paths, now = made + seconds)
  }
  is_status <- function(value, expected, why = "") {
    expect_identical(as.character(value), expected)
    expect_identical(attr(value, "why"), why)
  }
  asked <- "2026-12-16T14:30:06-05:00"

  # 5 s after it was made: queued, or starting for a session; a stop that was
  # asked makes it stopping
  for (type in c("install", "update", "add_subject")) {
    is_status(status_at(record(type), 5), "queued")
    is_status(status_at(record(type, StopRequested = asked), 5), "stopping")
  }
  is_status(status_at(record("rave_session"), 5), "starting")
  is_status(status_at(record("rave_session", StopRequested = asked), 5), "stopping")

  # 31 s after (and from 30 s on): its runner did not start
  for (type in c("install", "rave_session")) {
    is_status(status_at(record(type), 31), "failed", "its runner did not start")
    is_status(status_at(record(type, StopRequested = asked), 31), "stopped")
    is_status(status_at(record(type), 30), "failed", "its runner did not start")
    is_status(status_at(record(type), 29.5), if (type == "install") "queued" else "starting")
  }

  # The age comes from Created when CreatedAt is not there; a record with
  # neither is not new
  created_only <- record("install")
  created_only <- created_only[names(created_only) != "CreatedAt"]
  is_status(status_at(created_only, 5), "queued")
  is_status(status_at(created_only, 31), "failed", "its runner did not start")
  is_status(status_at(c(Job = job, Type = "install"), 5), "failed", "its runner did not start")

  # A runner that was recorded and has ended keeps its own reason, at any age
  is_status(status_at(record("install", RunnerPid = "101"), 5), "failed",
            "its runner ended before the command started")
  is_status(status_at(record("rave_session", RunnerPid = "101"), 5), "failed",
            "its runner ended before the session started")
  # A failure recorded before any runner: failed at once, the record says why
  is_status(status_at(record("install", Error = "cannot start its runner"), 5), "failed")
  is_status(status_at(record("install", Error = "cannot start its runner", StopRequested = asked), 5), "stopped")

  # job_view() passes `now` on
  view <- ravemanager:::job_view(record("install"), none, paths, now = made + 5)
  expect_identical(view$status, "queued")
  expect_null(view$error)
  view <- ravemanager:::job_view(record("install"), none, paths, now = made + 31)
  expect_identical(view$status, "failed")
  expect_identical(view$error, "its runner did not start")
})

test_that("job_status() never counts a pid whose command line lacks the job id or the session id", {
  paths <- jobs_test_paths()
  job <- "job-261216-143005-AB12"
  other <- "job-261216-143005-CD34"
  # The pids that the record names belong to other programs now
  table <- ps_rows(c(101, 202), c(runner_command(other), rave_command(other, paths)))
  s <- ravemanager:::job_status(c(Job = job, Type = "install", RunnerPid = "101"), table, paths)
  expect_identical(as.character(s), "failed")
  expect_identical(attr(s, "why"), "its runner ended before the command started")
  s <- ravemanager:::job_status(c(Job = job, Type = "install", RunnerPid = "101", Pid = "202"), table, paths)
  expect_identical(as.character(s), "failed")
  expect_identical(attr(s, "why"), "its command ended without an exit status in its log")
  # A record without a job id trusts no pid
  s <- ravemanager:::job_status(c(Type = "install", RunnerPid = "101"), ps_rows(101, "R --args job-runner"), paths)
  expect_identical(as.character(s), "failed")

  # A session counts only with the session marker and its id on the command
  # line of the process at its Pid
  session <- "session-261216-143005-EST-AB12"
  dir <- ravemanager:::session_log_dir(session, paths)
  dir.create(dir, recursive = TRUE)
  port <- free_port()
  ravemanager:::write_state_dcf(file.path(dir, "server.dcf"), c(
    SessionId = session, Status = "running", Pid = "303", Host = "127.0.0.1", Port = as.character(port)
  ))
  record <- c(
    Job = job, Type = "rave_session", SessionId = session, SessionPath = file.path(dirname(dir), "nowhere"),
    Host = "127.0.0.1", Port = as.character(port), Pid = "303"
  )
  status_with <- function(command) {
    as.character(ravemanager:::job_status(record, ps_rows(303, command), paths))
  }
  marker <- "/R/bin/exec/R --no-echo -e # rave-pkg-start:2026.12.1 --args start"
  # Ours: alive (its port takes no connection, so it still starts)
  expect_identical(status_with(paste(marker, "--session", session, "--port", port)), "starting")
  # The marker with another session's id: another session has the pid now
  expect_identical(status_with(paste(marker, "--session session-261216-150000-EST-ZZ99")), "stopped")
  # A plain `rave start` (no id on its command line) that has the pid now
  expect_identical(status_with(marker), "stopped")
  # The session id without the marker: a program that only names the session
  expect_identical(status_with(paste("tail -f /logs/", session, "/console.log")), "stopped")

  # A record that is no job's (a session no job owns, viewed from its row in
  # the session list) is what session_status() says, as `rave session list`.
  # Its server.dcf means it was started with `--session <id>`: the marker
  # and its id count, and a plain `rave start` that has the pid now is not it
  record <- record[names(record) != "Job"]
  expect_identical(status_with(paste(marker, "--session", session, "--port", port)), "starting")
  expect_identical(status_with(marker), "stopped")
  expect_identical(status_with(paste(marker, "--session session-261216-150000-EST-ZZ99")), "stopped")
  expect_identical(status_with(paste("tail -f /logs/", session, "/console.log")), "stopped")
  # Known only from shidashi's server-info.log, as a plain `rave start` in
  # Terminal (it makes its id inside R): the marker alone counts
  unlink(file.path(dir, "server.dcf"))
  session_path <- record[["SessionPath"]]
  dir.create(file.path(session_path, "logs"), recursive = TRUE)
  writeLines(c("pid: 303", "host: 127.0.0.1", paste("port:", port)),
             file.path(session_path, "logs", "server-info.log"))
  listening <- serverSocket(port)
  on.exit(close(listening), add = TRUE)
  expect_identical(status_with(marker), "running")
  expect_identical(status_with(paste("tail -f /logs/", session, "/console.log")), "stopped")
})

test_that("job_status() of a session job: starting while the runner works, then what session_status() says", {
  paths <- jobs_test_paths()
  job <- "job-261216-143005-AB12"
  session <- "session-261216-143005-EST-AB12"
  said <- "running"
  seen <- NULL
  testthat::local_mocked_bindings(session_status = function(id, session_path, paths = rave_paths(),
                                                            marker, table = NULL) {
    seen <<- list(id = id, session_path = session_path, marker = marker, table = table)
    structure(said, pid = NA_integer_, host = NA_character_, port = NA_integer_, url = NA_character_)
  })
  table <- ps_rows(
    c(101, 303, 404),
    c(runner_command(job), paste("R -e # rave-pkg-start:B1 --args start --session", session),
      "R -e # rave-pkg-start:B1 --args start --session session-261216-150000-EST-ZZ99")
  )
  no_runner <- table[table$pid != 101L, ]
  status <- function(tab, ...) {
    ravemanager:::job_status(c(Job = job, Type = "rave_session", RunnerPid = "101", ...), tab, paths)
  }
  is_status <- function(value, expected, why = "") {
    expect_identical(as.character(value), expected)
    expect_identical(attr(value, "why"), why)
  }
  asked <- "2026-12-16T14:31:00-05:00"

  # Before the spawn (no Pid): the runner works on the start
  is_status(status(table), "starting")
  is_status(status(table, StopRequested = asked), "stopping")
  # ... or ended without a session
  is_status(status(no_runner), "failed", "its runner ended before the session started")
  is_status(status(no_runner, Error = "rave session new ended with exit status 1 and no session id"), "failed")
  is_status(status(no_runner, StopRequested = asked), "stopped")
  expect_null(seen)

  spawned <- c(Pid = "303", SessionId = session, SessionPath = "/sessions/x")
  started <- function(tab, ...) do.call(status, c(list(tab), as.list(spawned), list(...)))
  # While the runner lives it still starts the session, whatever the session
  # looks like (no server.dcf yet, or its port answers before the runner has
  # recorded the URL)
  for (said in c("stopped", "failed", "starting", "running")) {
    is_status(started(table), "starting")
    is_status(started(table, StopRequested = asked), "stopping")
  }
  # Once the runner has ended, session_status() decides
  for (said in c("running", "starting", "stopped")) {
    is_status(started(no_runner), said)
  }
  said <- "failed"
  is_status(started(no_runner), "failed", "its session failed to start")
  # session_status() was asked about the session, with the session marker,
  # over the processes whose command line has the session id
  expect_identical(seen$id, session)
  expect_identical(seen$session_path, "/sessions/x")
  expect_identical(seen$marker, ravemanager:::session_marker_prefix)
  expect_identical(seen$table$pid, 303L)

  # A stop was asked: a live session is stopping, an ended one stopped
  for (said in c("running", "starting")) {
    is_status(started(no_runner, StopRequested = asked), "stopping")
  }
  for (said in c("stopped", "failed")) {
    is_status(started(no_runner, StopRequested = asked), "stopped")
  }
  # An Error makes an ended session failed; a live one is what it says
  for (said in c("stopped", "failed")) {
    is_status(started(no_runner, Error = "port 8123 did not answer within 180 s"), "failed")
  }
  said <- "running"
  is_status(started(no_runner, Error = "it warned"), "running")

  # A Pid without a session id to check is no session
  seen <- NULL
  is_status(status(no_runner, Pid = "303"), "failed", "its runner ended before the session started")
  expect_null(seen)
})

test_that("a job read before its runner recorded Pid reads running when its record is read again", {
  # The runner spawns the command, records Pid, and ends. A reader that read
  # the record before the runner recorded Pid, and the table of processes
  # after the runner ended, has RunnerPid without Pid and no runner in the
  # table: job_status() reads the record once more, and only once, and when
  # that read has Pid, the processes once more after it
  paths <- jobs_test_paths()
  job <- ravemanager:::job_create("install", fields = c(Title = "Install r-foo", RunnerPid = "101"),
                                  words = c("install", "r-foo"), paths = paths)
  real_read <- ravemanager:::job_read
  stale <- real_read(job, paths)
  # The runner (101) has ended; the command runs at 202
  table <- ps_rows(c(1, 202), c("/sbin/launchd", rave_command(job, paths)))
  reads <- 0L
  broken <- FALSE
  # Records job_read() gives, one per read, before it reads the disk again
  given <- list()
  # The reads in order ("record" for job_read(), "table" for
  # process_command_table()), and the table process_command_table() gives
  order <- character()
  fresh_table <- table
  testthat::local_mocked_bindings(
    job_read = function(job, paths) {
      reads <<- reads + 1L
      order <<- c(order, "record")
      if (broken) {
        stop("cannot read the record")
      }
      if (length(given)) {
        record <- given[[1]]
        given <<- given[-1]
        return(record)
      }
      real_read(job, paths)
    },
    process_command_table = function() {
      order <<- c(order, "table")
      fresh_table
    }
  )
  # The status of `record` with the table `tab`; a table read later gives
  # `fresh`, by default the same processes
  status_of <- function(record, tab = table, fresh = tab) {
    reads <<- 0L
    order <<- character()
    fresh_table <<- fresh
    ravemanager:::job_status(record, tab, paths)
  }
  is_status <- function(value, expected, why = "") {
    expect_identical(as.character(value), expected)
    expect_identical(attr(value, "why"), why)
  }

  # Control: the record on disk has no Pid either, so the runner ended before
  # it started the command
  s <- status_of(stale)
  is_status(s, "failed", "its runner ended before the command started")
  expect_identical(reads, 1L)
  expect_identical(order, "record")
  expect_null(attr(s, "record"))

  # The runner recorded Pid before it ended: the second read has it, and the
  # status comes from that record, with a table read after it
  log <- file.path(ravemanager:::job_dir(job, paths), "output.log")
  started <- "2026-12-16T14:30:06-05:00"
  ravemanager:::job_update(job, c(Pid = "202", Started = started, Log = log), paths)
  s <- status_of(stale)
  is_status(s, "running")
  expect_identical(reads, 1L)
  expect_identical(order, c("record", "table"))
  expect_identical(attr(s, "record"), real_read(job, paths))
  # job_view() shows the record that gave the status
  fresh_table <- table
  view <- ravemanager:::job_view(stale, table, paths)
  expect_identical(view[c("status", "pid", "started", "log")],
                   list(status = "running", pid = 202L, started = started, log = log))
  # Its command has ended since: the footer of the log that record names
  writeLines("# finished 2026-12-16T14:30:07-05:00, exit status 0, 2 s", log)
  is_status(status_of(stale, tab = table[table$pid == 1L, ]), "done")
  # A stop asked after the first read is in the second
  ravemanager:::job_update(job, c(StopRequested = "2026-12-16T14:30:07-05:00"), paths)
  is_status(status_of(stale), "stopping")
  # rave job show, whose first read came before Pid: the lines of the second
  fresh_table <- table
  given <- list(stale)
  out <- capture.output(code <- ravemanager:::cli_command(c("job", "show", job), "root", "script", paths = paths))
  expect_identical(code, 0L)
  expect_true(all(c("Status: stopping", "Pid: 202", paste("Log:", log)) %in% out))

  # No second read while the runner lives, when the record has Pid, or when
  # its Job is not a job id
  is_status(status_of(stale, tab = rbind(table, ps_rows(101, runner_command(job)))), "queued")
  expect_identical(reads, 0L)
  is_status(status_of(real_read(job, paths)), "stopping")
  expect_identical(reads, 0L)
  for (record in list(stale[names(stale) != "Job"], replace(stale, "Job", "x"))) {
    is_status(status_of(record), "failed", "its runner ended before the command started")
    expect_identical(reads, 0L)
  }
  # A second read that fails, or that finds no record, changes nothing
  broken <- TRUE
  is_status(status_of(stale), "failed", "its runner ended before the command started")
  expect_identical(reads, 1L)
  broken <- FALSE
  unlink(ravemanager:::job_dir(job, paths), recursive = TRUE)
  s <- status_of(stale)
  is_status(s, "failed", "its runner ended before the command started")
  expect_identical(reads, 1L)
  expect_null(attr(s, "record"))

  # A session job: its runner records Pid and the session's id once it has
  # spawned the session, and ends
  said <- "running"
  seen <- NULL
  testthat::local_mocked_bindings(session_status = function(id, session_path, paths, marker, table = NULL) {
    seen <<- list(id = id, session_path = session_path, table = table)
    structure(said, pid = NA_integer_, host = NA_character_, port = NA_integer_, url = NA_character_)
  })
  session <- "session-261216-143005-EST-AB12"
  sjob <- ravemanager:::job_create("rave_session", fields = c(Title = "RAVE session", RunnerPid = "111"),
                                   paths = paths)
  stale <- real_read(sjob, paths)
  stable <- ps_rows(c(1, 303), c("/sbin/launchd", paste("R -e # rave-pkg-start:B1 --args start --session", session)))
  # Control: the runner (111) ended without a session
  is_status(status_of(stale, tab = stable), "failed", "its runner ended before the session started")
  expect_identical(reads, 1L)
  expect_identical(order, "record")
  expect_null(seen)
  ravemanager:::job_update(sjob, c(Pid = "303", SessionId = session, SessionPath = "/sessions/x",
                                   Host = "127.0.0.1", Port = "8123"), paths)
  is_status(status_of(stale, tab = stable), "running")
  expect_identical(reads, 1L)
  expect_identical(order, c("record", "table"))
  expect_identical(seen$id, session)
  expect_identical(seen$session_path, "/sessions/x")
  expect_identical(seen$table$pid, 303L)
  fresh_table <- stable
  view <- ravemanager:::job_view(stale, stable, paths)
  expect_identical(view[c("status", "session_id", "pid", "port")],
                   list(status = "running", session_id = session, pid = 303L, port = 8123L))
})

test_that("a runner that ps lists as (R) as it ends: the status comes from the record read again and a table read after it", {
  # ps lists the processes before it reads their command lines. A runner that
  # records Pid and ends in between is listed, with "(R)" for its command
  # line, and the command it spawned is not in the list yet: only a table
  # read after the record that has Pid shows that command
  paths <- jobs_test_paths()
  job <- ravemanager:::job_create("install", fields = c(Title = "Install r-foo", RunnerPid = "101"),
                                  words = c("install", "r-foo"), paths = paths)
  other <- ravemanager:::job_create("install", fields = c(Title = "Install r-bar", RunnerPid = "102"),
                                    words = c("install", "r-bar"), paths = paths)
  stale <- ravemanager:::job_read(job, paths)
  log <- file.path(ravemanager:::job_dir(job, paths), "output.log")
  ravemanager:::job_update(job, c(Pid = "202", Started = "2026-12-16T14:30:06-05:00", Log = log), paths)
  # The table the reader has: the runner as "(R)", no command, and the runner
  # of another job, which waits
  listed <- ps_rows(c(1, 101, 102), c("/sbin/launchd", "(R)", runner_command(other)))
  real_read <- ravemanager:::job_read
  order <- character()
  testthat::local_mocked_bindings(
    job_read = function(job, paths) {
      order <<- c(order, "record")
      real_read(job, paths)
    },
    process_command_table = function() {
      order <<- c(order, "table")
      ps_rows(c(1, 202), c("/sbin/launchd", rave_command(job, paths)))
    }
  )
  s <- ravemanager:::job_status(stale, listed, paths)
  expect_identical(as.character(s), "running")
  expect_identical(attr(s, "why"), "")
  expect_identical(attr(s, "record"), real_read(job, paths))
  expect_identical(order, c("record", "table"))
  order <- character()
  view <- ravemanager:::job_view(stale, listed, paths)
  expect_identical(view[c("status", "pid", "error")], list(status = "running", pid = 202L, error = NULL))
  expect_identical(order, c("record", "table"))
  # The table given still serves the reader's other records: no read of
  # its own for a record whose runner it shows
  order <- character()
  expect_identical(as.character(ravemanager:::job_status(real_read(other, paths), listed, paths)), "queued")
  expect_identical(order, character())
})

test_that("a session job whose runner ps lists as (R) as it ends: session_status() gets a table read after the record", {
  paths <- jobs_test_paths()
  session <- "session-261216-143005-EST-AB12"
  job <- ravemanager:::job_create("rave_session", fields = c(Title = "RAVE session", RunnerPid = "111"),
                                  paths = paths)
  stale <- ravemanager:::job_read(job, paths)
  ravemanager:::job_update(job, c(Pid = "303", SessionId = session, SessionPath = "/sessions/x",
                                  Host = "127.0.0.1", Port = "8123"), paths)
  listed <- ps_rows(c(1, 111), c("/sbin/launchd", "(R)"))
  seen <- NULL
  testthat::local_mocked_bindings(
    process_command_table = function() {
      ps_rows(c(1, 303), c("/sbin/launchd", paste("R -e # rave-pkg-start:B1 --args start --session", session)))
    },
    # As the real one: running while a process of the session is in the table
    session_status = function(id, session_path, paths, marker, table = NULL) {
      seen <<- table
      structure(if (NROW(table)) "running" else "stopped", pid = NA_integer_, host = NA_character_,
                port = NA_integer_, url = NA_character_)
    }
  )
  s <- ravemanager:::job_status(stale, listed, paths)
  expect_identical(as.character(s), "running")
  expect_identical(seen$pid, 303L)
  expect_identical(attr(s, "record"), ravemanager:::job_read(job, paths))
})

test_that("job_status() and job_view() read a record given as a call before their default table", {
  # R evaluates an argument when it is first used: a record given as a call,
  # job_status(job_read(...)), must still be read before the table
  paths <- jobs_test_paths()
  job <- ravemanager:::job_create("install", fields = c(Title = "Install r-foo"), paths = paths)
  real_read <- ravemanager:::job_read
  reads <- character()
  testthat::local_mocked_bindings(
    job_read = function(job, paths) {
      reads <<- c(reads, "record")
      real_read(job, paths)
    },
    process_command_table = function() {
      reads <<- c(reads, "table")
      ps_rows(c(1, Sys.getpid()), c("/sbin/launchd", "R"))
    }
  )
  expect_identical(as.character(ravemanager:::job_status(ravemanager:::job_read(job, paths), paths = paths)),
                   "queued")
  expect_identical(reads, c("record", "table"))
  reads <- character()
  expect_identical(ravemanager:::job_view(ravemanager:::job_read(job, paths), paths = paths)$status, "queued")
  expect_identical(reads, c("record", "table"))
})

test_that("job_view() gives every JSON key, NULL for empty fields", {
  paths <- jobs_test_paths()
  none <- ps_rows()
  job <- ravemanager:::job_create("install", fields = c(
    Title = "Install r-foo", Owner = "alice", Profile = "/p.dcf", Command = "rave install r-foo",
    Open = "no", StartLog = "/x/start.log"
  ), words = c("install", "r-foo"), paths = paths)
  ravemanager:::job_update(job, c(RunnerPid = "101"), paths)
  record <- ravemanager:::job_read(job, paths)

  # Queued
  view <- ravemanager:::job_view(record, ps_rows(101, runner_command(job)), paths)
  expect_identical(names(view), job_view_keys)
  expect_identical(view[c("job", "type", "title", "status", "owner", "created", "profile", "command", "start_log")], list(
    job = job, type = "install", title = "Install r-foo", status = "queued", owner = "alice",
    created = record[["Created"]], profile = "/p.dcf", command = "rave install r-foo", start_log = "/x/start.log"
  ))
  for (key in c("client", "started", "finished", "method", "session_id", "session_path", "host", "port",
                "url", "log", "pid", "exit_status", "error", "stopped_by", "message", "warnings")) {
    expect_null(view[[key]], label = key)
  }

  # Ended: the exit status and the time come from the log's footer
  log <- file.path(ravemanager:::job_dir(job, paths), "output.log")
  writeLines(c("ran install r-foo", "# finished 2026-12-16T14:30:07-05:00, exit status 3, 2 s"), log)
  ravemanager:::job_update(job, c(Pid = "202", Started = "2026-12-16T14:30:05-05:00", Log = log), paths)
  view <- ravemanager:::job_view(ravemanager:::job_read(job, paths), none, paths)
  expect_identical(view$status, "failed")
  expect_identical(view$pid, 202L)
  expect_identical(view$exit_status, 3L)
  expect_identical(view$started, "2026-12-16T14:30:05-05:00")
  expect_identical(view$finished, ravemanager:::iso_time(ravemanager:::parse_iso_time("2026-12-16T14:30:07-05:00")))
  expect_identical(view$log, log)
  # error: the status's reason, unless the record has its Error
  expect_identical(view$error, "ran install r-foo (exit status 3)")
  ravemanager:::job_update(job, c(Error = "it broke", StoppedBy = "you"), paths)
  view <- ravemanager:::job_view(ravemanager:::job_read(job, paths), none, paths)
  expect_identical(view$error, "it broke")
  expect_identical(view$stopped_by, "you")

  # A session job: the exit status and the time come from server.dcf
  session <- "session-261216-143005-EST-AB12"
  sjob <- ravemanager:::job_create("rave_session", fields = c(
    Title = "RAVE session", SessionId = session, SessionPath = "/sessions/x", Host = "0.0.0.0",
    Port = "8123", Pid = "303", URL = "http://127.0.0.1:8123/", Message = "It runs.", Warnings = "a\nb"
  ), paths = paths)
  dir <- ravemanager:::session_log_dir(session, paths)
  dir.create(dir, recursive = TRUE)
  dcf <- file.path(dir, "server.dcf")
  ravemanager:::write_state_dcf(dcf, c(
    SessionId = session, Status = "failed", Pid = "303", Port = "8123", ExitStatus = "1",
    Finished = "2026-12-16T15:00:00-05:00"
  ))
  view <- ravemanager:::job_view(ravemanager:::job_read(sjob, paths), none, paths)
  expect_identical(names(view), job_view_keys)
  expect_identical(view[c("status", "session_id", "session_path", "host", "port", "pid", "url", "message", "warnings",
                          "exit_status", "finished", "error")], list(
    status = "failed", session_id = session, session_path = "/sessions/x", host = "0.0.0.0", port = 8123L,
    pid = 303L, url = "http://127.0.0.1:8123/", message = "It runs.", warnings = "a\nb", exit_status = 1L,
    finished = "2026-12-16T15:00:00-05:00", error = "its session failed to start"
  ))
  # Stopped by `rave session stop`: its Stopped time, no exit status
  ravemanager:::write_state_dcf(dcf, c(
    SessionId = session, Status = "stopped", Pid = "303", Port = "8123", Stopped = "2026-12-16T15:05:00-05:00",
    ExitStatus = ""
  ))
  view <- ravemanager:::job_view(ravemanager:::job_read(sjob, paths), none, paths)
  expect_identical(view$status, "stopped")
  expect_identical(view$finished, "2026-12-16T15:05:00-05:00")
  expect_null(view$exit_status)
  expect_null(view$error)
  # Started again: until it has ended, the last start's end is not its own
  ravemanager:::job_update(sjob, c(RunnerPid = "101", Pid = "", URL = "", Message = "", Warnings = ""), paths)
  view <- ravemanager:::job_view(ravemanager:::job_read(sjob, paths), ps_rows(101, runner_command(sjob)), paths)
  expect_identical(view$status, "starting")
  expect_null(view$finished)
  expect_null(view$exit_status)

  # A record without Job (a running session that no job owns): job is null
  view <- ravemanager:::job_view(c(Type = "rave_session", SessionId = session, Pid = "303"), none, paths)
  expect_identical(names(view), job_view_keys)
  expect_null(view$job)

  # In JSON, the empty ones are null
  skip_if_not_installed("jsonlite")
  json <- as.character(ravemanager:::cli_json(view))
  expect_match(json, '^\\{"job":null,"type":"rave_session",')
  parsed <- asNamespace("jsonlite")$fromJSON(json, simplifyVector = FALSE)
  expect_identical(names(parsed), job_view_keys)
})

# `rave job list` and `rave job show` run through cli_command(), as bin/rave
# runs them; `script` is a stand-in bin/rave that prints `Usage: test`
cli_jobs_script <- function() {
  script <- tempfile("rave-script-")
  writeLines(c("#!/bin/bash", 'echo "Usage: test"'), script)
  Sys.chmod(script, "0755")
  script
}

cli_jobs_run <- function(args, paths, script = "script") {
  status <- NULL
  messages <- character()
  out <- withCallingHandlers(
    capture.output(status <- ravemanager:::cli_command(args, "root", script, paths = paths)),
    message = function(m) {
      messages <<- c(messages, conditionMessage(m))
      invokeRestart("muffleMessage")
    }
  )
  list(status = status, out = out, messages = messages)
}

# Two ended jobs: an install that is done, and a session that has stopped
cli_jobs_fixture <- function(paths) {
  t <- as.POSIXct("2026-12-16 14:30:05")
  a <- ravemanager:::job_create("install", fields = c(Title = "Install r-foo", Owner = "alice", Pid = "999999"),
                                words = c("install", "r-foo"), paths = paths, time = t)
  log <- file.path(ravemanager:::job_dir(a, paths), "output.log")
  writeLines("# finished 2026-12-16T14:30:07-05:00, exit status 0, 2 s", log)
  ravemanager:::job_update(a, c(Log = log), paths)
  session <- "session-261216-143100-EST-AB12"
  b <- ravemanager:::job_create("rave_session", fields = c(
    Title = "RAVE session", Owner = "bob", SessionId = session, SessionPath = "/sessions/x",
    Host = "127.0.0.1", Port = "8123", Pid = "999999"
  ), paths = paths, time = t + 60)
  dir <- ravemanager:::session_log_dir(session, paths)
  dir.create(dir, recursive = TRUE)
  ravemanager:::write_state_dcf(file.path(dir, "server.dcf"), c(
    SessionId = session, Status = "stopped", Pid = "999999", Host = "127.0.0.1", Port = "8123"
  ))
  list(a = a, b = b, t = t, session = session)
}

test_that("rave job list prints aligned columns newest first, and --json an array", {
  paths <- jobs_test_paths()
  jobs <- cli_jobs_fixture(paths)
  reads <- 0L
  testthat::local_mocked_bindings(process_command_table = function() {
    reads <<- reads + 1L
    ps_rows(1, "/sbin/launchd")
  })
  # Each column is as wide as its widest cell among the lines printed
  line <- function(widths, ...) sub(" +$", "", paste(sprintf("%-*s", c(widths, 0L), c(...)), collapse = "  "))
  created <- function(time) format(time, "%Y-%m-%d %H:%M")
  columns <- c("JOB", "TYPE", "STATUS", "OWNER", "CREATED", "WHAT")
  cells_b <- c(jobs$b, "rave_session", "stopped", "bob", created(jobs$t + 60), paste(jobs$session, "at 127.0.0.1:8123"))
  cells_a <- c(jobs$a, "install", "done", "alice", created(jobs$t), "Install r-foo")
  both <- c(22L, 12L, 7L, 5L, 16L)
  only_a <- c(22L, 7L, 6L, 5L, 16L)

  r <- cli_jobs_run(c("job", "list"), paths)
  expect_identical(r$status, 0L)
  expect_identical(r$out, c(line(both, columns), line(both, cells_b), line(both, cells_a)))
  expect_identical(r$out[[1]], "JOB                     TYPE          STATUS   OWNER  CREATED           WHAT")
  # One table of processes for the whole list
  expect_identical(reads, 1L)

  # Filters
  expect_identical(cli_jobs_run(c("job", "list", "--type=install"), paths)$out,
                   c(line(only_a, columns), line(only_a, cells_a)))
  expect_identical(cli_jobs_run(c("job", "list", "--owner=bob"), paths)$out,
                   c(line(both, columns), line(both, cells_b)))
  expect_identical(cli_jobs_run(c("job", "list", "--status=done", "--owner=alice"), paths)$out,
                   c(line(only_a, columns), line(only_a, cells_a)))
  expect_identical(cli_jobs_run(c("job", "list", "--status=running"), paths)$out,
                   "JOB  TYPE  STATUS  OWNER  CREATED  WHAT")

  # An option the command does not take
  r <- cli_jobs_run(c("job", "list", "--typo=1"), paths)
  expect_identical(r$status, 1L)
  expect_identical(r$messages, "rave: unknown option --typo for job list.\n")

  # --json: an array of the jobs as job_view() gives them, newest first
  skip_if_not_installed("jsonlite")
  r <- cli_jobs_run(c("job", "list", "--json"), paths)
  expect_identical(r$status, 0L)
  expect_length(r$out, 1L)
  parsed <- asNamespace("jsonlite")$fromJSON(r$out, simplifyVector = FALSE)
  expect_length(parsed, 2L)
  expect_identical(names(parsed[[1]]), job_view_keys)
  expect_identical(vapply(parsed, function(x) x$job, ""), c(jobs$b, jobs$a))
  expect_identical(parsed[[2]]$status, "done")
  expect_identical(parsed[[2]]$exit_status, 0L)
  expect_identical(parsed[[1]]$port, 8123L)
  expect_null(parsed[[1]]$client)
  # No job: an empty array
  expect_identical(cli_jobs_run(c("job", "list", "--json", "--type=update"), paths)$out, "[]")
  expect_identical(cli_jobs_run(c("job", "list", "--json"), jobs_test_paths())$out, "[]")
})

test_that("rave job list reads the job records before the process table", {
  # A table read after the records shows each process they name that still
  # lives (job_status()). Here the read of the table changes a record: the
  # list must show that record as it was before, each record read once
  paths <- jobs_test_paths()
  jobs <- cli_jobs_fixture(paths)
  dcf <- file.path(ravemanager:::job_dir(jobs$a, paths), "job.dcf")
  real_dcf <- ravemanager:::read_state_dcf
  title <- "Install r-foo"
  changed <- "Changed after the records were read"
  set_title <- function(value) {
    record <- real_dcf(dcf)
    record[["Title"]] <- value
    ravemanager:::write_state_dcf(dcf, record)
  }
  reads <- character()
  before_table <- NULL
  testthat::local_mocked_bindings(
    read_state_dcf = function(path) {
      if (identical(basename(path), "job.dcf")) {
        reads <<- c(reads, basename(dirname(path)))
      }
      real_dcf(path)
    },
    process_command_table = function() {
      before_table <<- reads
      set_title(changed)
      ps_rows(1, "/sbin/launchd")
    }
  )

  r <- cli_jobs_run(c("job", "list"), paths)
  expect_identical(r$status, 0L)
  expect_match(r$out[[3]], paste0(jobs$a, " .* ", title, "$"))
  expect_false(any(grepl(changed, r$out, fixed = TRUE)))
  # Each record was read once, all of them before the table
  expect_identical(sort(before_table), sort(c(jobs$a, jobs$b)))
  expect_identical(reads, before_table)

  # rave job show reads its record first, too
  set_title(title)
  reads <- character()
  r <- cli_jobs_run(c("job", "show", jobs$a), paths)
  expect_true(paste("Title:", title) %in% r$out)
  expect_identical(before_table, jobs$a)

  skip_if_not_installed("jsonlite")
  set_title(title)
  r <- cli_jobs_run(c("job", "list", "--json"), paths)
  parsed <- asNamespace("jsonlite")$fromJSON(r$out, simplifyVector = FALSE)
  expect_identical(parsed[[2]]$job, jobs$a)
  expect_identical(parsed[[2]]$title, title)
})

test_that("rave job show prints Name: value lines, and an unknown job is status 1", {
  paths <- jobs_test_paths()
  jobs <- cli_jobs_fixture(paths)
  testthat::local_mocked_bindings(process_command_table = function() ps_rows(1, "/sbin/launchd"))
  record <- ravemanager:::job_read(jobs$a, paths)

  r <- cli_jobs_run(c("job", "show", jobs$a), paths)
  expect_identical(r$status, 0L)
  expect_identical(r$out, c(
    paste("Job:", jobs$a), "Type: install", "Status: done", paste("Created:", record[["Created"]]),
    paste("CreatedAt:", record[["CreatedAt"]]), "Title: Install r-foo", "Owner: alice", "Pid: 999999",
    paste("Log:", record[["Log"]])
  ))
  # A failure the record does not explain shows why
  job <- ravemanager:::job_create("update", fields = c(Title = "Update RAVE", RunnerPid = "101"), paths = paths)
  r <- cli_jobs_run(c("job", "show", job), paths)
  expect_identical(r$out[[3]], "Status: failed")
  expect_identical(r$out[[length(r$out)]], "Error: its runner ended before the command started")

  # Unknown jobs, and words that are not a job id
  r <- cli_jobs_run(c("job", "show", "job-261216-143005-NONE"), paths)
  expect_identical(r$status, 1L)
  expect_identical(r$out, character())
  expect_identical(r$messages, "rave job show: no job job-261216-143005-NONE\n")
  r <- cli_jobs_run(c("job", "show", "../x"), paths)
  expect_identical(r$status, 1L)
  expect_identical(r$messages, "rave job show: `../x` is not a job id.\n")
  # No job, or two: the usage
  script <- cli_jobs_script()
  on.exit(unlink(script), add = TRUE)
  for (args in list(c("job", "show"), c("job", "show", jobs$a, jobs$b), c("job", "list", "extra"))) {
    r <- cli_jobs_run(args, paths, script = script)
    expect_identical(r$status, 1L)
    expect_identical(r$messages, "Usage: test\n")
  }
  r <- cli_jobs_run(c("job", "show", jobs$a, "--type=x"), paths)
  expect_identical(r$messages, "rave: unknown option --type for job show.\n")

  # --json: one object
  skip_if_not_installed("jsonlite")
  r <- cli_jobs_run(c("job", "show", jobs$b, "--json"), paths)
  expect_identical(r$status, 0L)
  parsed <- asNamespace("jsonlite")$fromJSON(r$out, simplifyVector = FALSE)
  expect_identical(names(parsed), job_view_keys)
  expect_identical(parsed$job, jobs$b)
  expect_identical(parsed$status, "stopped")
  expect_identical(parsed$session_id, jobs$session)
})
