# The jobs of the `rave` command: the store, the rules that work out a job's
# status, and `rave job list` and `rave job show`.
#
# A job is a folder, `<paths$jobs>/<job>/` (rave_paths()), that holds its
# record, job.dcf, and `args`, the `rave` words it runs. Nothing runs in the
# background to keep a status up to date: job_status() works it out each time
# a job is read, from the record, one table of processes
# (process_command_table()) and, for a session, the session's own record and
# port. Internal; base R (JSON through cli_json()).

# A job id: job-<yymmdd>-<HHMMSS>-<4 of A-Z and 0-9>, in local time
job_id_pattern <- "^job-[0-9]{6}-[0-9]{6}-[A-Z0-9]{4}$"

# A new job id for a job made at `time`. Jobs made in the same second differ
# in their last four characters; job_create() draws again when an id is taken.
job_new_id <- function(time = Sys.time()) {
  sprintf(
    "job-%s-%s", format(time, "%y%m%d-%H%M%S"),
    paste(sample(c(LETTERS, 0:9), 4, replace = TRUE), collapse = "")
  )
}

# The folder of job `job`, <paths$jobs>/<job>. Stops on a string that is not a
# job id, so no other folder is ever reached through it.
job_dir <- function(job, paths = rave_paths()) {
  if (!is.character(job) || length(job) != 1L || is.na(job) || !grepl(job_id_pattern, job)) {
    stop(sprintf("`%s` is not a job id", paste(job, collapse = " ")), call. = FALSE)
  }
  file_path(paths$jobs, job)
}

# `fields` (a named character vector or list) as a named character vector, a
# value that is not one string being ""
job_fields <- function(fields) {
  if (!length(fields)) {
    return(character())
  }
  if (is.null(names(fields)) || anyNA(names(fields)) || !all(nzchar(names(fields)))) {
    stop("Every field of a job needs a name.", call. = FALSE)
  }
  vapply(fields, function(value) {
    value <- as.character(value)
    if (length(value) != 1L || is.na(value)) "" else value
  }, "")
}

# Makes a job of `type` and returns its id. Its folder is made with a
# non-recursive dir.create(): a folder that is there already means the id is
# taken, and another one is drawn. Then `args` gets `words`, one per line (a
# word with a line break is refused before anything is made), and job.dcf
# gets Job, Type, Created, CreatedAt and `fields` (a named character vector or
# list; empty values are left out, and the four fields stay the job's own).
# CreatedAt is the time in seconds with 6 decimals: the order the queue keeps,
# also between jobs made in the same second. A failure leaves no folder.
job_create <- function(type, fields = character(), words = character(), paths = rave_paths(),
                       time = Sys.time()) {
  words <- as.character(words)
  if (any(grepl("[\r\n]", words))) {
    stop("A job's words cannot hold a line break.", call. = FALSE)
  }
  if (!is.character(type) || length(type) != 1L || is.na(type) || !nzchar(type)) {
    stop("A job needs a type.", call. = FALSE)
  }
  fields <- job_fields(fields)
  dir.create(paths$jobs, recursive = TRUE, showWarnings = FALSE)
  job <- NULL
  for (attempt in seq_len(100L)) {
    id <- job_new_id(time)
    dir <- job_dir(id, paths)
    if (dir.create(dir, showWarnings = FALSE)) {
      job <- id
      break
    }
    if (!dir.exists(dir)) {
      stop(sprintf("Cannot make the job folder %s.", dir), call. = FALSE)
    }
  }
  if (is.null(job)) {
    stop("Cannot find a job id that is not taken.", call. = FALSE)
  }
  made <- FALSE
  on.exit(if (!made) unlink(dir, recursive = TRUE), add = TRUE)
  write_lines_atomic(file.path(dir, "args"), words)
  record <- c(
    Job = job, Type = type, Created = iso_time(time),
    CreatedAt = sprintf("%.6f", as.numeric(time))
  )
  fields <- fields[nzchar(fields) & !(names(fields) %in% names(record))]
  write_state_dcf(file.path(dir, "job.dcf"), c(record, fields))
  made <- TRUE
  job
}

# The record of job `job` as a named character vector (read_state_dcf());
# `character()` when there is no such job
job_read <- function(job, paths = rave_paths()) {
  read_state_dcf(file.path(job_dir(job, paths), "job.dcf"))
}

# Sets `fields` of job `job` (a named character vector or list) and returns
# the new record. The record is read, changed and written while this R holds
# the lock of its job.dcf (with_file_lock()), so two changes at the same time
# never lose one. An empty value clears a field; a new field goes last. Stops
# when there is no such job, and then makes no folder for it.
job_update <- function(job, fields, paths = rave_paths()) {
  fields <- job_fields(fields)
  path <- file.path(job_dir(job, paths), "job.dcf")
  no_job <- function() stop(sprintf("no job %s", job), call. = FALSE)
  # with_file_lock() makes the folder of its file: never for a job that is gone
  if (!file.exists(path)) {
    no_job()
  }
  with_file_lock(path, {
    record <- read_state_dcf(path)
    if (!length(record)) {
      no_job()
    }
    for (name in names(fields)) {
      if (nzchar(fields[[name]])) {
        record[[name]] <- fields[[name]]
      } else {
        record <- record[names(record) != name]
      }
    }
    write_state_dcf(path, record)
    read_state_dcf(path)
  })
}

# The words of job `job`: its `args`, one word per line
job_words <- function(job, paths = rave_paths()) {
  path <- file.path(job_dir(job, paths), "args")
  if (!file.exists(path)) {
    return(character())
  }
  readLines(path, warn = FALSE, encoding = "UTF-8")
}

# The records of the jobs (job_read()), newest first: by CreatedAt, then by
# id; a list named by job id. A job is a folder of paths$jobs named by
# job_id_pattern that holds a job.dcf; a folder without one is still being
# made. Each job.dcf is read once.
job_list_records <- function(paths = rave_paths()) {
  ids <- list.files(paths$jobs, pattern = job_id_pattern)
  ids <- ids[file.exists(file.path(paths$jobs, ids, "job.dcf"))]
  if (!length(ids)) {
    return(structure(list(), names = character()))
  }
  records <- lapply(ids, job_read, paths = paths)
  created <- vapply(records, function(record) {
    suppressWarnings(as.numeric(state_field(record, "CreatedAt")))
  }, 0)
  names(records) <- ids
  records[order(created, ids, decreasing = TRUE, na.last = TRUE)]
}

# The ids of the jobs, newest first (job_list_records())
job_list_ids <- function(paths = rave_paths()) {
  as.character(names(job_list_records(paths)))
}

# How many bytes at the end of a log job_log_footer() reads
job_log_tail_bytes <- 8192

# The longest message job_log_message() gives, in characters
job_log_message_chars <- 200L

# The footer bin/rave's run_logged() writes as the last line of a `--log`
# file once the command has ended, "# finished <time>, exit status <n>, <s>
# s", as list(finished = <POSIXct>, exit_status = <integer>, message =
# <text>); the last such line counts. message is the command's last message,
# job_log_message() of the lines the command printed above that footer
# (below the header run_logged() wrote, or below an earlier run's footer);
# "" when it printed none. NULL when the log is not there or has no footer:
# the command still runs, or it ended without writing one (it was killed, or
# it stopped before its log began). Only the last 8 KB of the log are read,
# since the footer is its last line and a status is read often: the output
# of an install can be long.
job_log_footer <- function(path) {
  path <- as.character(path)
  if (length(path) != 1L || is.na(path) || !nzchar(path) || !file.exists(path) || dir.exists(path)) {
    return(NULL)
  }
  read_tail <- function() {
    size <- file.size(path)
    con <- file(path, open = "rb")
    on.exit(close(con), add = TRUE)
    skip <- max(0, size - job_log_tail_bytes)
    if (skip > 0) {
      seek(con, where = skip, origin = "start")
    }
    bytes <- readBin(con, "raw", n = size - skip)
    # rawToChar() refuses a NUL byte
    bytes[bytes == as.raw(0L)] <- as.raw(32L)
    lines <- strsplit(rawToChar(bytes), "\r?\n", useBytes = TRUE)[[1]]
    # Read from its middle, the first line is the end of a line
    if (skip > 0) lines[-1] else lines
  }
  lines <- tryCatch(read_tail(), error = function(e) character())
  pattern <- "^# finished (\\S+), exit status (-?[0-9]+), [0-9]+ s$"
  at <- which(grepl(pattern, lines, perl = TRUE, useBytes = TRUE))
  if (!length(at)) {
    return(NULL)
  }
  footer <- lines[[at[[length(at)]]]]
  # The command's lines: below the header, or an earlier footer, above it
  printed <- lines[seq_len(at[[length(at)]] - 1L)]
  header <- "^# (command|profile|account|build|pid|started): "
  above <- which(grepl(pattern, printed, perl = TRUE, useBytes = TRUE) |
                   grepl(header, printed, perl = TRUE, useBytes = TRUE))
  if (length(above)) {
    printed <- printed[-seq_len(above[[length(above)]])]
  }
  list(
    finished = parse_iso_time(sub(pattern, "\\1", footer, perl = TRUE, useBytes = TRUE)),
    exit_status = suppressWarnings(as.integer(sub(pattern, "\\2", footer, perl = TRUE, useBytes = TRUE))),
    message = job_log_message(printed)
  )
}

# The message of a command's output `lines`, as one short line: its last
# line that is not blank, without spaces at its ends. A line that was redrawn
# with carriage returns (a progress bar) counts as what was drawn last, and
# terminal colors go. When the output ends with R's "Execution halted", R's
# error is the message: its "Error" line with the lines R wrapped it onto,
# not the calls and the warnings R prints below it. Bytes that are not
# UTF-8 become "?"; a line longer than job_log_message_chars is cut, with
# " ..." at its end. "" when there is no such line.
job_log_message <- function(lines) {
  lines <- iconv(as.character(lines), "UTF-8", "UTF-8", sub = "?")
  lines <- gsub("\033\\[[0-9;?]*[ -/]*[@-~]", "", lines, perl = TRUE)
  lines <- vapply(strsplit(lines, "\r", fixed = TRUE), function(parts) {
    if (length(parts)) parts[[length(parts)]] else ""
  }, "")
  lines <- trimws(lines)
  lines <- lines[nzchar(lines)]
  n <- length(lines)
  if (n && identical(lines[[n]], "Execution halted")) {
    lines <- lines[-n]
    errors <- which(grepl("^Error\\b", lines, perl = TRUE))
    if (length(errors)) {
      block <- lines[errors[[length(errors)]]:length(lines)]
      below <- which(grepl("^(Calls|In addition): ", block, perl = TRUE))
      if (length(below)) {
        block <- block[seq_len(below[[1]] - 1L)]
      }
      lines <- paste(block, collapse = " ")
    }
  }
  if (!length(lines)) {
    return("")
  }
  line <- lines[[length(lines)]]
  if (nchar(line) > job_log_message_chars) {
    line <- paste0(substr(line, 1L, job_log_message_chars - 4L), " ...")
  }
  line
}

# TRUE when process `pid` is a row of `table` (process_command_table()) whose
# command line holds `needle`, a fixed string: the job id for a job's runner
# and the `rave` it runs, the session marker for a session. A pid alone never
# counts (an empty needle matches nothing): a pid that another program has
# taken over since is not the job's.
job_process_alive <- function(pid, needle, table) {
  pid <- suppressWarnings(as.integer(pid))
  needle <- as.character(needle)
  if (length(pid) != 1L || is.na(pid) || pid < 1L ||
      length(needle) != 1L || is.na(needle) || !nzchar(needle) || !NROW(table)) {
    return(FALSE)
  }
  commands <- table$command[!is.na(table$pid) & table$pid == pid]
  any(grepl(needle, commands, fixed = TRUE, useBytes = TRUE))
}

# How many seconds a job may be without RunnerPid and Pid before it counts as
# a job whose runner did not start (job_status())
job_runner_grace <- 30

# When the job of `record` was made, in seconds since 1970: its CreatedAt,
# else its Created; NA when neither can be read
job_created_at <- function(record) {
  at <- suppressWarnings(as.numeric(state_field(record, "CreatedAt")))
  if (length(at) == 1L && !is.na(at)) {
    return(at)
  }
  as.numeric(parse_iso_time(state_field(record, "Created")))
}

# When the job of `record` last began, in seconds since 1970: the later of
# job_created_at() and its RestartedAt (written by a restart of a session job,
# `rave job start --session`, before it spawns the new runner; seconds with 6
# decimals, as CreatedAt). A RestartedAt that cannot be read does not count.
# NA when neither can be read.
job_began_at <- function(record) {
  times <- c(job_created_at(record), suppressWarnings(as.numeric(state_field(record, "RestartedAt"))))
  times <- times[!is.na(times)]
  if (length(times)) max(times) else NA_real_
}

# The status of a job, from its record (job_read()): one of "queued",
# "starting", "running", "stopping", "stopped", "done" and "failed", with the
# attribute `why`, the reason of a failure that the record does not hold (its
# Error), else "". `table` is process_command_table(), read once for a whole
# list; `now` is the time the job's age is taken at. A process counts only
# when its command line holds the job id (the runner, the `rave` a job runs)
# or the session marker and the session id (a job's session), so a pid that
# another program has taken over never counts.
#
# The order of the reads: the record (for a list, every record) first, the
# table after. A runner spawns its command or its session before it records
# Pid, and `rave job start` spawns the runner before it records RunnerPid:
# so each process a record names was spawned before a table read after the
# record, and that table shows it while it lives. A table read first can
# miss a process the record names, and a live job would read as ended.
#
# A runner may still record Pid and end between the two reads: the record
# has RunnerPid without Pid, and the runner does not match in the table.
# Then the record is read once more (job_read(); only when its Job is a job
# id, and a read that fails or finds nothing changes nothing). When that read
# has Pid, the status comes from it and from a table read right after it
# (process_command_table()), not from the table given: `ps` lists the
# processes before it reads their command lines, so a runner that records
# Pid and ends in between is listed as "(R)", while the command or session
# it spawned is not in that table yet. The fresh table serves the rest of
# this status (the runner, and the command or the session); the table given
# stays the caller's, for its other records. The record read again is then
# the attribute `record` of the status, so that job_view() and `rave job
# show` show its fields; without a second read there is no such attribute.
#
# A job's runner lives while job_process_alive(RunnerPid, Job). A stop that
# was asked (StopRequested) makes a job stopping while a process of it lives,
# and stopped once none does.
#
# Nothing started yet (no RunnerPid and no Pid): `rave job start` makes the
# record, then spawns the runner and records its pid, and another runner may
# read the queue in between. A restart of a session job (`--session`) clears
# RunnerPid and Pid and writes RestartedAt before it spawns the new runner.
# So a job made or restarted less than job_runner_grace (30) s before `now`
# (job_began_at(): the later of CreatedAt, else Created, and RestartedAt) is
# queued, or starting for a rave_session (stopping when a stop was asked); an
# older one, one whose age cannot be read, or one with an Error never got a
# runner: failed with "its runner did not start" (stopped when a stop was
# asked).
#
# rave_session (the runner starts the session, records its outcome, and
# ends):
# - while its runner lives, the session is starting, whatever the session
#   itself looks like: before its process has the marker it has no
#   server.dcf (or the last start's), and its port may answer before the
#   runner has recorded the URL;
# - with RunnerPid but without Pid, also after the second read (or with no
#   session id to check it by), the runner ended before it spawned the
#   session: failed (its Error, else "its runner ended before the session
#   started");
# - with Pid, session_status() decides (running, starting, stopped, failed),
#   over the processes whose command line has the session id (for a record
#   without Job, the session of no job, over all of them, as session_status()
#   counts a session of the list); an Error makes an
#   ended session failed, and a session that failed with no Error fails with
#   "its session failed to start".
# The other types (the runner waits for its turn, spawns `rave`, records Pid
# in the write that ends its wait, and ends; so "starting" is never shown):
# - with RunnerPid but without Pid: queued while the runner lives, else
#   (without Pid after the second read too) failed with "its runner ended
#   before the command started";
# - with Pid: running while the command lives; once it has ended, the footer
#   of its log (job_log_footer()) says done (exit status 0) or failed ("<the
#   command's last message> (exit status <n>)", "its command ended with exit
#   status <n>" when it printed nothing, or "its command ended without an
#   exit status in its log").
job_status <- function(record, table = process_command_table(), paths = rave_paths(),
                       now = Sys.time()) {
  # A record given as a call (job_status(job_read(...))) is read now, before
  # the table: R would read it where it is first used, after the table
  force(record)
  if (is.null(table)) {
    table <- process_command_table()
  }
  field <- function(name) state_field(record, name)
  # The record read once more, when it is (below): the attribute `record`
  again <- NULL
  status <- function(value) structure(value, why = "", record = again)
  failed <- function(why) {
    structure("failed", why = if (nzchar(field("Error"))) "" else why, record = again)
  }
  job <- field("Job")
  session_job <- identical(field("Type"), "rave_session")
  stop_asked <- nzchar(field("StopRequested"))

  if (!nzchar(field("RunnerPid")) && !nzchar(field("Pid"))) {
    age <- as.numeric(now) - job_began_at(record)
    over <- nzchar(field("Error")) || is.na(age) || age >= job_runner_grace
    if (stop_asked) {
      return(status(if (over) "stopped" else "stopping"))
    }
    if (!over) {
      return(status(if (session_job) "starting" else "queued"))
    }
    return(failed("its runner did not start"))
  }

  runner <- job_process_alive(field("RunnerPid"), job, table)
  # The runner may have recorded Pid and ended after the record was read: one
  # more read of the record, and with Pid, of the processes (see above)
  if (!runner && nzchar(field("RunnerPid")) && !nzchar(field("Pid")) && grepl(job_id_pattern, job)) {
    fresh <- tryCatch(job_read(job, paths), error = function(e) character())
    if (nzchar(state_field(fresh, "Pid"))) {
      again <- fresh
      record <- fresh
      table <- process_command_table()
      stop_asked <- nzchar(field("StopRequested"))
      runner <- job_process_alive(field("RunnerPid"), job, table)
    }
  }
  if (session_job) {
    if (runner) {
      return(status(if (stop_asked) "stopping" else "starting"))
    }
    session <- field("SessionId")
    if (!nzchar(field("Pid")) || !grepl(session_id_pattern, session)) {
      if (stop_asked) {
        return(status("stopped"))
      }
      return(failed("its runner ended before the session started"))
    }
    # A job's session always starts with `--session <id>`. A record that is
    # no job's (a session no job owns, seen through its row of the session
    # list) counts as `rave session list` counts it (session_status()): by
    # the marker and the id when the session has a server.dcf, by the marker
    # alone when it is known only from server-info.log (a plain `rave start`
    # makes its id inside R).
    if (nzchar(job)) {
      table <- table[grepl(session, table$command, fixed = TRUE, useBytes = TRUE), , drop = FALSE]
    }
    said <- as.character(session_status(
      session, field("SessionPath"), paths, marker = session_marker_prefix, table = table
    ))
    live <- said %in% c("running", "starting")
    if (stop_asked) {
      return(status(if (live) "stopping" else "stopped"))
    }
    if (live) {
      return(status(said))
    }
    if (nzchar(field("Error"))) {
      return(failed(""))
    }
    if (identical(said, "failed")) {
      return(failed("its session failed to start"))
    }
    return(status("stopped"))
  }

  if (!nzchar(field("Pid"))) {
    if (runner) {
      return(status(if (stop_asked) "stopping" else "queued"))
    }
    if (stop_asked) {
      return(status("stopped"))
    }
    return(failed("its runner ended before the command started"))
  }
  if (job_process_alive(field("Pid"), job, table)) {
    return(status(if (stop_asked) "stopping" else "running"))
  }
  if (stop_asked) {
    return(status("stopped"))
  }
  footer <- job_log_footer(field("Log"))
  if (is.null(footer) || is.na(footer$exit_status)) {
    return(failed("its command ended without an exit status in its log"))
  }
  if (footer$exit_status == 0L) {
    return(status("done"))
  }
  failed(if (nzchar(footer$message)) {
    sprintf("%s (exit status %d)", footer$message, footer$exit_status)
  } else {
    sprintf("its command ended with exit status %d", footer$exit_status)
  })
}

# A job as `--json` gives it: a named list with these keys, in this order. A
# field that is empty or not there is NULL (null in JSON); port, pid and
# exit_status are integers. exit_status and finished are known once the job
# has ended (stopped, done or failed): for a session job from its server.dcf
# (ExitStatus; Finished, else Stopped), for the other types from the footer
# of their log. error is the record's Error, else the reason of the status.
# `now` goes to job_status(). When job_status() read the record once more,
# the fields come from that read, as the status does. Launcher 2 reads these
# keys by name (JOB_KEYS in inst/launcher2/launcher/rave.py): a renamed or
# removed key breaks it.
job_view <- function(record, table = process_command_table(), paths = rave_paths(),
                     now = Sys.time()) {
  status <- job_status(record, table, paths, now)
  if (!is.null(attr(status, "record"))) {
    record <- attr(status, "record")
  }
  text <- function(name) {
    value <- state_field(record, name)
    if (nzchar(value)) value else NULL
  }
  whole <- function(value) {
    value <- suppressWarnings(as.integer(value))
    if (length(value) == 1L && !is.na(value)) value else NULL
  }
  exit_status <- NULL
  finished <- NULL
  if (as.character(status) %in% c("stopped", "done", "failed")) {
    if (identical(state_field(record, "Type"), "rave_session")) {
      session <- state_field(record, "SessionId")
      if (grepl(session_id_pattern, session)) {
        server <- read_state_dcf(file.path(session_log_dir(session, paths), "server.dcf"))
        exit_status <- whole(state_field(server, "ExitStatus"))
        ended <- state_field(server, "Finished")
        if (!nzchar(ended)) {
          ended <- state_field(server, "Stopped")
        }
        if (nzchar(ended)) {
          finished <- ended
        }
      }
    } else {
      footer <- job_log_footer(state_field(record, "Log"))
      if (!is.null(footer)) {
        exit_status <- whole(footer$exit_status)
        if (!is.na(footer$finished)) {
          finished <- iso_time(footer$finished)
        }
      }
    }
  }
  error <- state_field(record, "Error")
  if (!nzchar(error)) {
    error <- attr(status, "why")
  }
  list(
    job = text("Job"),
    type = text("Type"),
    title = text("Title"),
    status = as.character(status),
    owner = text("Owner"),
    client = text("Client"),
    created = text("Created"),
    started = text("Started"),
    finished = finished,
    profile = text("Profile"),
    command = text("Command"),
    method = text("Method"),
    session_id = text("SessionId"),
    session_path = text("SessionPath"),
    host = text("Host"),
    port = whole(state_field(record, "Port")),
    url = text("URL"),
    log = text("Log"),
    start_log = text("StartLog"),
    pid = whole(state_field(record, "Pid")),
    exit_status = exit_status,
    error = if (nzchar(error)) error else NULL,
    stopped_by = text("StoppedBy"),
    message = text("Message"),
    warnings = text("Warnings")
  )
}

# ---- `rave job` ------------------------------------------------------------

# `rave job <subcommand> ...`: cli_job_<subcommand>()
cli_topic_job <- function(words, options, ctx) {
  cli_subcommand("cli_job_", words, options, ctx)
}

# `rave job list [--type=<type>] [--owner=<name>] [--status=<status>]
# [--json]`: every job, ended ones too, newest first, as columns JOB, TYPE,
# STATUS, OWNER, CREATED (local time) and WHAT (a session's id and address,
# else the title); with --json an array of job_view() objects. Each record
# is read once, all of them before the one table of processes (job_status()
# says why); that table and one time serve the whole list. An empty --owner
# ("--owner=") gets the usage, as `rave job stop` does: it would filter
# nothing.
cli_job_list <- function(words, options, ctx) {
  cli_allow(options, c("type", "owner", "status", "json"), "job list")
  if (length(words) || command_option_empty(options, "owner")) {
    return(cli_usage(ctx))
  }
  records <- job_list_records(ctx$paths)
  table <- process_command_table()
  now <- Sys.time()
  views <- lapply(names(records), function(job) {
    record <- records[[job]]
    # A record that cannot be read still lists under its folder's name
    if (!nzchar(state_field(record, "Job"))) {
      record[["Job"]] <- job
    }
    job_view(record, table, ctx$paths, now)
  })
  for (name in c("type", "owner", "status")) {
    wanted <- command_option(options, name)
    if (nzchar(wanted)) {
      views <- Filter(function(view) identical(view[[name]], wanted), views)
    }
  }
  if (ctx$json) {
    cli_out(cli_json(views))
    return(0L)
  }
  cell <- function(value) if (is.null(value)) "" else as.character(value)
  rows <- lapply(views, function(view) {
    created <- format(parse_iso_time(cell(view$created)), "%Y-%m-%d %H:%M")
    what <- cell(view$title)
    if (identical(view$type, "rave_session") && !is.null(view$session_id)) {
      address <- session_address(view$host, view$port)
      what <- if (nzchar(address)) paste(view$session_id, "at", address) else view$session_id
    }
    c(cell(view$job), cell(view$type), view$status, cell(view$owner), created, what)
  })
  cli_out(cli_table(rows, c("JOB", "TYPE", "STATUS", "OWNER", "CREATED", "WHAT")))
  0L
}

# `rave job show <job> [--json]`: the record's fields as `Name: value` lines,
# with Status after Job and Type (and, for a failure the record does not
# explain, Error: <why> last); with --json the job_view() object. An id that
# is not a job's gets "rave job show: no job <id>" and exit status 1.
cli_job_show <- function(words, options, ctx) {
  cli_allow(options, "json", "job show")
  if (length(words) != 1L) {
    return(cli_usage(ctx))
  }
  job <- words[[1]]
  if (!grepl(job_id_pattern, job)) {
    message(sprintf("rave job show: `%s` is not a job id.", job))
    return(1L)
  }
  record <- job_read(job, ctx$paths)
  if (!length(record)) {
    message("rave job show: no job ", job)
    return(1L)
  }
  # The record first, then the table (job_status() says why)
  table <- process_command_table()
  now <- Sys.time()
  if (ctx$json) {
    cli_out(cli_json(job_view(record, table, ctx$paths, now)))
    return(0L)
  }
  status <- job_status(record, table, ctx$paths, now)
  if (!is.null(attr(status, "record"))) {
    record <- attr(status, "record")
  }
  first <- names(record) %in% c("Job", "Type")
  fields <- c(as.list(record[first]), list(Status = as.character(status)), as.list(record[!first]))
  if (!nzchar(state_field(record, "Error")) && nzchar(attr(status, "why"))) {
    fields$Error <- attr(status, "why")
  }
  cli_out(cli_record(fields))
  0L
}
