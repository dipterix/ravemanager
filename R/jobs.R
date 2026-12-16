# Jobs: the launcher's unit of work on every computer. Each RAVE session is a
# job with an id, a type ("rave_session", shown as "RAVE Session") and
# metadata (for a RAVE session, its session id), kept in jobs.dcf under
# Application Support with whom it belongs to: this account's user (User "")
# or a remote user of the RAVE server ("<group>:<name>", with the address of
# the server it was started at and the client that asked). The launcher gives
# every session it lists a job (jobs_sync()), and `rave host job ...` lists
# and stops them. The supervisor of the launcher's app calls its command runs
# jobs too; those are not these. Internal; base R.

jobs_columns <- c("Job", "Type", "Meta", "Created", "User", "Address", "Client", "Error")

# The job types this version knows, with how the pages name them
job_types <- c(rave_session = "RAVE Session")

# Every job of this account, in the order they were made (read_records())
jobs_read <- function(paths = launcher_paths()) {
  read_records(paths$jobs, jobs_columns)
}

# A new job id, job-<yymmdd>-<HHMMSS>-<4 of A-Z and 0-9>, for a job made at
# `time`
jobs_new_id <- function(time = Sys.time()) {
  sprintf(
    "job-%s-%s", format(time, "%y%m%d-%H%M%S"),
    paste(sample(c(LETTERS, 0:9), 4, replace = TRUE), collapse = "")
  )
}

# `table` with a new job of `type` and its fields; the job's id (one the
# table does not have) is the attribute "job"
jobs_add_row <- function(table, type, meta = "", user = "", address = "", client = "",
                         now = Sys.time()) {
  repeat {
    job <- jobs_new_id(now)
    if (!job %in% table$Job) {
      break
    }
  }
  table <- add_record(table, list(
    Job = job, Type = type, Meta = meta, Created = iso_time(now), User = user,
    Address = address, Client = client, Error = ""
  ))
  attr(table, "job") <- job
  table
}

# Adds a job of `type` (one of names(job_types)) and returns its id. `meta`
# is its metadata (a RAVE session's id; "" while a new session is made),
# `user` the remote user it belongs to ("" for this account's user), and
# `address` and `client` the server's address and the client of a remote
# user's job.
jobs_add <- function(type, meta = "", user = "", address = "", client = "",
                     paths = launcher_paths()) {
  job <- NULL
  update_records(paths$jobs, jobs_columns, function(table) {
    table <- jobs_add_row(table, type, meta, user, address, client)
    job <<- attr(table, "job")
    attr(table, "job") <- NULL
    table
  })
  job
}

# Sets `fields` (a named character vector or list of jobs_columns) of job
# `job`; FALSE when there is no such job
jobs_update <- function(job, fields, paths = launcher_paths()) {
  found <- FALSE
  update_records(paths$jobs, jobs_columns, function(table) {
    hit <- which(table$Job == job)
    found <<- length(hit) > 0
    for (name in intersect(names(fields), jobs_columns)) {
      table[[name]][hit] <- as.character(fields[[name]])
    }
    table
  })
  found
}

# Drops the jobs `jobs` (ids)
jobs_drop <- function(jobs, paths = launcher_paths()) {
  update_records(paths$jobs, jobs_columns, function(table) {
    table[!(table$Job %in% jobs), , drop = FALSE]
  })
  invisible()
}

# The job of RAVE session `session` in `jobs` (jobs_read()), or NA
jobs_for_session <- function(jobs, session) {
  hit <- which(jobs$Type == "rave_session" & jobs$Meta == session)
  if (length(hit)) jobs$Job[[hit[[1]]]] else NA_character_
}

# Gives job `job`, made before its session was (a new session's start), the
# session `session` it has now, and clears its Error. A listing in between
# may have given the session a job of this account's user: it goes, so the
# session has one job, `job`.
jobs_claim <- function(job, session, paths = launcher_paths()) {
  update_records(paths$jobs, jobs_columns, function(table) {
    other <- table$Job != job & table$Type == "rave_session" & table$Meta == session & table$User == ""
    table <- table[!other, , drop = FALSE]
    hit <- table$Job == job
    table$Meta[hit] <- session
    table$Error[hit] <- ""
    table
  })
  invisible(job)
}

# The jobs after the launcher listed `sessions` (a data.frame with the
# column `id`, such as list_sessions_in_root() gives), as jobs_read() gives
# them:
# - a listed session without a job gets one, of this account's user;
# - a job of a session that is not listed and whose log folder
#   (Session-<id>) is gone goes;
# - a job still without its session that no start works on (`pending`, the
#   job ids of the starts under way) has ended with the launcher that made
#   it: its Error says so, and it goes once a day old.
# jobs.dcf is written only when something changed.
jobs_sync <- function(sessions, paths = launcher_paths(), pending = character(), now = Sys.time()) {
  listed <- as.character(sessions$id)
  change <- function(table) {
    sessions_jobs <- table$Type == "rave_session"
    for (id in setdiff(listed, table$Meta[sessions_jobs & nzchar(table$Meta)])) {
      table <- jobs_add_row(table, "rave_session", meta = id, now = now)
    }
    attr(table, "job") <- NULL
    known <- table$Type == "rave_session" & nzchar(table$Meta)
    gone <- known & !(table$Meta %in% listed) & !vapply(table$Meta, function(id) {
      dir <- tryCatch(session_log_dir(id, paths), error = function(e) NA_character_)
      !is.na(dir) && dir.exists(dir)
    }, NA, USE.NAMES = FALSE)
    orphan <- table$Type == "rave_session" & !nzchar(table$Meta) & !(table$Job %in% pending)
    table$Error[orphan & !nzchar(table$Error)] <- "its start ended with the launcher"
    created <- parse_iso_time(table$Created)
    old <- orphan & !is.na(created) & as.numeric(difftime(now, created, units = "secs")) > 86400
    table <- table[!(gone | old), , drop = FALSE]
    rownames(table) <- NULL
    table
  }
  current <- jobs_read(paths)
  if (identical(change(current), current)) {
    return(current)
  }
  update_records(paths$jobs, jobs_columns, change)
}

# Seconds from ps's etime, "[[dd-]hh:]mm:ss" (the same in every locale, as
# lstart is not), or NA
etime_seconds <- function(text) {
  text <- trimws(as.character(text))
  pattern <- "^(?:([0-9]+)-)?(?:([0-9]+):)?([0-9]+):([0-9]+)$"
  if (length(text) != 1 || is.na(text) || !grepl(pattern, text, perl = TRUE)) {
    return(NA_real_)
  }
  parts <- regmatches(text, regexec(pattern, text, perl = TRUE))[[1]][-1]
  values <- suppressWarnings(as.numeric(parts))
  values[is.na(values)] <- 0
  sum(values * c(86400, 3600, 60, 1))
}

# When RAVE session `session` started, as a POSIXct: `Started` of its record
# (Session-<id>/server.dcf, rewritten at each start from the launcher), else
# `now` less how long its process `pid` has run (a session started in
# Terminal has no record); NA when neither is known
jobs_session_start <- function(session, paths = launcher_paths(), pid = NA, now = Sys.time()) {
  record <- read_state_dcf(file.path(session_log_dir(session, paths), "server.dcf"))
  started <- parse_iso_time(state_field(record, "Started"))
  if (!is.na(started)) {
    return(started)
  }
  elapsed <- etime_seconds(ps_value(pid, "etime"))
  if (is.na(elapsed)) {
    return(as.POSIXct(NA))
  }
  now - elapsed
}

# Where the session of each job of `jobs` (rows of jobs_read()) is, as a
# data.frame of session (its Meta), path (its folder, NA when not known),
# status (session_status(); a job still without a session is "starting", or
# "failed" once it has an Error) and pid. A session's folder and pid come
# from its record, Session-<id>/server.dcf, else from the sessions of
# `profile` (list_launcher_sessions(), read only when a session has no
# record: shidashi's server-info.log of a session started in Terminal); a
# session in neither is "stopped". The profile's problems are the attribute
# `problems`.
jobs_session_info <- function(jobs, paths = launcher_paths(), profile = pkg_profile_path(),
                              marker = session_marker_prefix) {
  n <- nrow(jobs)
  out <- data.frame(
    session = jobs$Meta, path = rep(NA_character_, n), status = rep("stopped", n),
    pid = rep(NA_integer_, n), stringsAsFactors = FALSE
  )
  valid <- grepl(session_id_pattern, jobs$Meta)
  records <- lapply(seq_len(n), function(i) {
    if (!valid[[i]]) {
      return(character())
    }
    read_state_dcf(file.path(session_log_dir(jobs$Meta[[i]], paths), "server.dcf"))
  })
  listed <- NULL
  if (any(valid & !lengths(records))) {
    listed <- list_launcher_sessions(profile, paths, marker = marker)
  }
  for (i in seq_len(n)) {
    id <- jobs$Meta[[i]]
    if (!nzchar(id)) {
      out$status[[i]] <- if (nzchar(jobs$Error[[i]])) "failed" else "starting"
      next
    }
    hit <- if (is.data.frame(listed)) which(listed$id == id) else integer()
    if (length(records[[i]])) {
      path <- state_field(records[[i]], "SessionPath")
      status <- session_status(id, path, paths, marker)
      out$path[[i]] <- if (nzchar(path)) path else NA_character_
      out$status[[i]] <- as.character(status)
      out$pid[[i]] <- suppressWarnings(as.integer(attr(status, "pid")))
    } else if (length(hit)) {
      out$path[[i]] <- listed$path[[hit[[1]]]]
      out$status[[i]] <- listed$status[[hit[[1]]]]
      out$pid[[i]] <- suppressWarnings(as.integer(listed$pid[[hit[[1]]]]))
    }
  }
  attr(out, "problems") <- if (is.data.frame(listed)) attr(listed, "problems") else character()
  out
}

# Stops the sessions of the jobs `targets` (ids), or with `all` those of
# every job of a remote user that runs, and prints for each "Stopped <job>
# (<session>)", or "<job> is not running" (not with `running_only`, which
# `all` implies: the jobs that do not run are left out; with `all`, "No
# running jobs of remote users." when none runs). "rave host job stop: no job <job>" and
# "Could not stop <job> (<session>, process <pid>)" go to standard error, as
# messages. Only a session whose process has the session marker is stopped,
# with every process it started, all at once (stop_session_processes()); its
# record gets Status stopped, Stopped (the time) and ExitStatus (empty:
# unknown), as `rave session stop` writes it. Returns the exit status: 1
# when a job is unknown or a session still runs.
jobs_command_stop <- function(targets, paths = launcher_paths(), profile = pkg_profile_path(),
                              wait = 10, all = FALSE, running_only = all) {
  marker <- session_marker_prefix
  jobs <- jobs_read(paths)
  if (all) {
    targets <- jobs$Job[nzchar(jobs$User)]
  }
  targets <- unique(as.character(targets))
  unknown <- targets[!(targets %in% jobs$Job)]
  for (job in unknown) {
    message("rave host job stop: no job ", job)
  }
  rows <- jobs[match(setdiff(targets, unknown), jobs$Job), , drop = FALSE]
  info <- jobs_session_info(rows, paths, profile, marker)
  for (problem in attr(info, "problems")) {
    message(problem)
  }
  live <- vapply(info$pid, function(pid) !is.na(pid) && process_has_marker(pid, marker), NA)
  if (running_only) {
    rows <- rows[live, , drop = FALSE]
    info <- info[live, , drop = FALSE]
    live <- live[live]
    if (!nrow(rows)) {
      if (all) {
        cat("No running jobs of remote users.\n")
      }
      return(if (length(unknown)) 1L else 0L)
    }
  }
  pids <- unique(info$pid[live])
  ended <- logical()
  if (length(pids)) {
    stopped <- stop_session_processes(pids, marker, wait)
    # A session that has ended by itself in the meantime is not a failure
    ended <- stopped | !vapply(pids, process_has_marker, NA, marker = marker)
  }
  failed <- length(unknown)
  for (i in seq_len(nrow(rows))) {
    job <- rows$Job[[i]]
    session <- info$session[[i]]
    if (!live[[i]]) {
      cat(job, " is not running\n", sep = "")
      next
    }
    pid <- info$pid[[i]]
    if (!ended[[match(pid, pids)]]) {
      message("Could not stop ", job, " (", session, ", process ", pid, ")")
      failed <- failed + 1L
      next
    }
    record <- file.path(session_log_dir(session, paths), "server.dcf")
    if (file.exists(record)) {
      fields <- read_state_dcf(record)
      fields[c("Status", "Stopped", "ExitStatus")] <- c("stopped", iso_time(), "")
      write_state_dcf(record, fields)
    }
    cat("Stopped ", job, " (", session, ")\n", sep = "")
  }
  if (failed > 0L) 1L else 0L
}
