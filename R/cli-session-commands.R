# The R side of `rave session list` and `rave session stop` of the `rave`
# command (installer/cli, which bin/rave runs). The command runs R with
# --no-init-file and only calls these functions, so the code on that R's
# command line never holds the session marker prefix (session_marker_prefix):
# an R process with it would
# look like a RAVE session to pkg_session_pids(). Both read the profile
# (pkg_profile_path() honors --profile) but never apply it, because
# use_profile() rewrites the account's RAVE settings. Base R only; internal.
#
# Keep this contract stable: an installed `rave` command (the front, or the
# bash script that pkgs before 2026-12-29 installed as bin/rave) calls
# ravemanager:::session_list_command() and
# ravemanager:::session_stop_command(target, root) (positional arguments),
# and ravemanager:::cli_command(args, root, script) (R/cli.R) for the
# commands it hands to R (`rave session list --all`, `rave session delete`,
# `rave job`, `rave status`, ...), and `rave session new` hands the session
# id over through the file named by RAVE_SESSION_ID_FILE, while `rave
# update` replaces ravemanager under that bin/rave. A renamed function, a
# reordered argument, or a change in what they print and return breaks
# `rave session list`, `rave session stop` and those commands of every
# installed build after an update. Keep the names, the argument order and
# the output stable, or give bin/rave a fallback first.

# `rave session list`: one line per session of the profile, newest first, with
# its id, status and port separated by tabs. A session of any build of the pkg
# counts as running. The profile's problems go to standard error, as
# messages. Returns the exit status, 0.
session_list_command <- function(paths = rave_paths(), profile = pkg_profile_path()) {
  sessions <- list_profile_sessions(profile, paths, marker = session_marker_prefix)
  for (problem in attr(sessions, "problems")) {
    message(problem)
  }
  lines <- session_plain_lines(sessions)
  cat(sprintf("%s\n", lines), sep = "")
  0L
}

# The plain lines of a session list: id, status and port, separated by tabs
# (an unknown port is empty)
session_plain_lines <- function(sessions) {
  port <- ifelse(is.na(sessions$port), "", as.character(sessions$port))
  if (!nrow(sessions)) {
    return(character())
  }
  paste(sessions$id, sessions$status, port, sep = "\t")
}

# The ids of the sessions whose logs folder holds a server.dcf record,
# Session-<id>/server.dcf (any installation or profile made it), in the order
# of the folder names
session_record_ids <- function(paths = rave_paths()) {
  ids <- paste0("session-", sub("^Session-", "", list.files(paths$logs, pattern = "^Session-")))
  ids <- ids[grepl(session_id_pattern, ids)]
  ids[file.exists(vapply(ids, function(id) file.path(session_log_dir(id, paths), "server.dcf"), ""))]
}

# `rave session stop <id> | --all`: stops session `target`, or with "--all"
# the sessions recorded in this account, of any build, and the sessions that
# the installation at `root` (bin/rave's ROOT_DIR, links resolved) started
# without a record. The sessions are:
# - those of the Session-<id>/server.dcf records of the logs folder (any
#   installation or profile made them: a record does not say which), and the
#   profile's sessions known only from shidashi's server-info.log (chosen by
#   pid, not by status: a busy RAVE may not answer on its port in time), when
#   their process has the session marker prefix, and for a record the
#   session id too (as session_status() counts it);
# - with --all, also the processes pkg_session_pids(root) finds that no
#   record names, such as a session started in Terminal, less the workers a
#   session forked (unrecorded_session_pids()): they go with their session.
# All of them are stopped through one stop_session_processes() call (TERM to
# all, then one wait), each with the processes it started. Prints "Stopped
# <id>" for each (or "Stopped RAVE (process <pid>)" for a session no record
# names), and records Status stopped, Stopped (the time) and ExitStatus
# (empty: unknown) in its server.dcf; "Could not stop <id> (process <pid>)" on
# standard error for one that still runs; "<id> is not running"; or "No
# running sessions." when --all finds none. Returns the exit status: 1 when a
# session could not be stopped, or the id is not a session of the logs folder
# or of the profile ("rave session stop: no session <id>").
session_stop_command <- function(target, root, paths = rave_paths(),
                                 profile = pkg_profile_path(), wait = 10) {
  marker <- session_marker_prefix
  sessions <- list_profile_sessions(profile, paths, marker = marker)
  for (problem in attr(sessions, "problems")) {
    message(problem)
  }
  dcf_path <- function(id) file.path(session_log_dir(id, paths), "server.dcf")
  ids <- session_record_ids(paths)
  record_pid <- function(id) {
    record <- read_state_dcf(dcf_path(id))
    suppressWarnings(as.integer(if ("Pid" %in% names(record)) record[["Pid"]] else NA))
  }
  from_log <- sessions[!is.na(sessions$pid) & !(sessions$id %in% ids), , drop = FALSE]
  candidates <- data.frame(
    id = c(ids, from_log$id),
    pid = c(unname(vapply(ids, record_pid, 0L)), as.integer(from_log$pid)),
    stringsAsFactors = FALSE
  )

  single <- !identical(target, "--all")
  if (single) {
    candidates <- candidates[candidates$id == target, , drop = FALSE]
    if (!nrow(candidates)) {
      if (target %in% sessions$id) {
        cat(target, " is not running\n", sep = "")
        return(0L)
      }
      message("rave session stop: no session ", target)
      return(1L)
    }
  }
  # A recorded session's process holds its id as well (session_status() says
  # why): a pid that another session's process has taken over is not it
  recorded <- candidates$id %in% ids
  live <- vapply(seq_len(nrow(candidates)), function(i) {
    pid <- candidates$pid[[i]]
    !is.na(pid) && process_has_marker(pid, marker) && (!recorded[[i]] || process_has_marker(pid, candidates$id[[i]]))
  }, NA)
  if (single && !any(live)) {
    cat(target, " is not running\n", sep = "")
    return(0L)
  }
  known <- candidates[live, , drop = FALSE]
  # The scan's sessions without a record; the workers a session forked are
  # hits too, and go with their session
  unknown <- if (single) integer() else unrecorded_session_pids(pkg_session_pids(root), known$pid)
  pids <- unique(c(known$pid, unknown))
  if (!length(pids)) {
    cat("No running sessions.\n")
    return(0L)
  }

  stopped <- stop_session_processes(pids, marker, wait)
  # A session that has ended by itself in the meantime is not a failure
  ended <- stopped | !vapply(pids, process_has_marker, NA, marker = marker)
  failed <- 0L
  for (i in seq_len(nrow(known))) {
    id <- known$id[[i]]
    pid <- known$pid[[i]]
    if (!ended[[match(pid, pids)]]) {
      message("Could not stop ", id, " (process ", pid, ")")
      failed <- failed + 1L
      next
    }
    path <- dcf_path(id)
    if (file.exists(path)) {
      record <- read_state_dcf(path)
      record[c("Status", "Stopped", "ExitStatus")] <- c("stopped", iso_time(), "")
      write_state_dcf(path, record)
    }
    cat("Stopped ", id, "\n", sep = "")
  }
  for (pid in unknown) {
    if (ended[[match(pid, pids)]]) {
      cat("Stopped RAVE (process ", pid, ")\n", sep = "")
    } else {
      message("Could not stop RAVE (process ", pid, ")")
      failed <- failed + 1L
    }
  }
  if (failed > 0L) 1L else 0L
}

# The RAVE sessions of build `build_id` that run, as a data.frame of pid, user
# and uid: the processes of `table` (process_command_table()) whose command
# line holds "rave-pkg-start:<build_id>" (build_sessions_everywhere()): with
# `everyone` those of every account, otherwise this account's (`uid`) only. A
# worker that a session forked keeps the session's command line; it goes with
# its session (unrecorded_session_pids()).
running_build_sessions <- function(build_id, everyone, table, uid) {
  if (!isTRUE(everyone)) {
    table <- table[!is.na(table$uid) & table$uid == uid, , drop = FALSE]
  }
  found <- build_sessions_everywhere(build_id, table)
  found <- found[found$pid %in% unrecorded_session_pids(found$pid), , drop = FALSE]
  found$uid <- table$uid[match(found$pid, table$pid)]
  found
}

# What pgrep does for `rave update` and `rave install` on macOS, for Windows,
# which has no such program (running_pids() in installer/cli/rave_cli/system.py):
# prints the process id of each session of build `build_id` that runs
# (running_build_sessions()), one per line. Returns the exit status: 1 when
# this account's user id could not be read. Keep the name and the first two
# arguments stable, as those of stop_build_sessions().
list_build_sessions <- function(build_id, everyone = TRUE, table = process_command_table(),
                                uid = suppressWarnings(as.integer(ps_value(Sys.getpid(), "uid")))) {
  if (length(uid) != 1L || is.na(uid)) {
    message("Could not look for RAVE: this account's user id could not be read.")
    return(1L)
  }
  writeLines(as.character(running_build_sessions(build_id, everyone, table, uid)$pid))
  0L
}

# `rave update --stop-running` and `rave install ... --stop-running`
# (bin/rave's check_running()): stops the RAVE sessions of build `build_id`
# that run (running_build_sessions()), through one stop_session_processes()
# call, each with the processes it started. A session of another account is
# not tried unless this account is root: no one else can signal it, and the
# stop would only wait for it.
#
# Prints "Stopped RAVE (process <pid>)" for each session that ended, and
# "Could not stop RAVE (process <pid>, account <user>)" on standard error for
# one that still runs; nothing when none runs. Returns the exit status: 1
# when a session still runs. No server.dcf is written: session_status() and
# job_status() read a session whose process is gone as stopped.
#
# Keep the name and the first two arguments stable: bin/rave calls
# ravemanager:::stop_build_sessions(<build id>, everyone = ) by name (see
# cli_command()).
stop_build_sessions <- function(build_id, everyone = TRUE, wait = 10,
                                table = process_command_table(),
                                uid = suppressWarnings(as.integer(ps_value(Sys.getpid(), "uid")))) {
  if (length(uid) != 1L || is.na(uid)) {
    message("Could not stop RAVE: this account's user id could not be read.")
    return(1L)
  }
  found <- running_build_sessions(build_id, everyone, table, uid)
  sessions <- found$pid
  if (!length(sessions)) {
    return(0L)
  }
  marker <- paste0(session_marker_prefix, build_id)
  reachable <- uid == 0L | (!is.na(found$uid) & found$uid == uid)
  ended <- rep(FALSE, length(sessions))
  if (any(reachable)) {
    ended[reachable] <- stop_session_processes(sessions[reachable], marker, wait)
  }
  # A session that has ended by itself in the meantime is not a failure
  ended <- ended | !vapply(sessions, process_has_marker, NA, marker = marker)
  for (i in seq_along(sessions)) {
    pid <- sessions[[i]]
    if (ended[[i]]) {
      cat("Stopped RAVE (process ", pid, ")\n", sep = "")
    } else {
      message("Could not stop RAVE (process ", pid, ", account ", found$user[[i]], ")")
    }
  }
  if (all(ended)) 0L else 1L
}

# ---- `rave session list --all --json` and `rave session delete` -------------

# The server.dcf records of the logs folder (session_record_ids()), as a list
# of records (read_state_dcf()) named by session id
session_record_list <- function(paths = rave_paths()) {
  ids <- session_record_ids(paths)
  records <- lapply(ids, function(id) read_state_dcf(file.path(session_log_dir(id, paths), "server.dcf")))
  names(records) <- ids
  records
}

# The folders to list sessions in: the session folder of each profile of
# `profiles` (a data.frame with a `path` column, list_profiles()) that can be
# read and has no problems (one that cannot adds none), then the folder of
# each SessionPath that a record of `records` names; links resolved, each once
session_list_roots <- function(profiles, records, user = profile_user()) {
  roots <- character()
  for (path in as.character(profiles$path)) {
    roots <- c(roots, as.character(profile_session_folder(path, user)))
  }
  for (record in records) {
    session_path <- state_field(record, "SessionPath")
    roots <- c(roots, if (nzchar(session_path)) dirname(session_path) else NA_character_)
  }
  roots <- roots[!is.na(roots) & nzchar(roots)]
  unique(vapply(roots, resolve_missing_path, "", USE.NAMES = FALSE))
}

# `listed` (list_sessions_in_root() rows) with the columns `root`, `profile`,
# `log` and `job` added, and starting sessions shown as such:
# - profile: the record's Profile, else its job's, else NA;
# - job: the record's Job when that job has a record; else (no Job, or the
#   job was deleted) the newest job whose SessionId is the id (`jobs` is
#   job_list_records(), newest first), so that a session started again under
#   a new job lists with that job while it starts; else the record's Job (a
#   job that is gone), else NA;
# - a session whose job reads "starting" (job_status()) is listed at the job's
#   Host and Port (the record may still be the last start's), is "starting"
#   unless it is running, and then has no url (the last start's would be stale).
session_add_jobs <- function(listed, records, jobs, table, paths, now = Sys.time()) {
  n <- nrow(listed)
  none <- rep(NA_character_, n)
  listed$root <- if (n) dirname(listed$path) else character()
  listed$profile <- none
  listed$log <- if (n) vapply(listed$id, function(id) file.path(session_log_dir(id, paths), "console.log"), "", USE.NAMES = FALSE) else character()
  listed$job <- none
  text <- function(value) if (nzchar(value)) value else NA_character_
  job_states <- rep(NA_character_, n)
  for (i in seq_len(n)) {
    id <- listed$id[[i]]
    record <- if (id %in% names(records)) records[[id]] else character()
    job <- state_field(record, "Job")
    if (!nzchar(job) || !job %in% names(jobs)) {
      owned <- vapply(jobs, function(r) identical(state_field(r, "SessionId"), id), NA)
      if (any(owned)) {
        job <- names(jobs)[owned][[1]]
      }
    }
    listed$job[[i]] <- text(job)
    job_record <- if (job %in% names(jobs)) jobs[[job]] else character()
    listed$profile[[i]] <- text(state_field(record, "Profile"))
    if (is.na(listed$profile[[i]])) {
      listed$profile[[i]] <- text(state_field(job_record, "Profile"))
    }
    if (identical(state_field(job_record, "Type"), "rave_session")) {
      job_states[[i]] <- as.character(job_status(job_record, table, paths, now))
    }
    if (identical(job_states[[i]], "starting")) {
      listed$host[[i]] <- text(state_field(job_record, "Host"))
      listed$port[[i]] <- suppressWarnings(as.integer(state_field(job_record, "Port")))
      if (listed$status[[i]] != "running") {
        listed$status[[i]] <- "starting"
        listed$url[[i]] <- NA_character_
      }
    }
  }
  attr(listed, "job_status") <- stats::setNames(job_states, listed$id)
  listed
}

# Every session the account can see, newest first, as a data.frame of id,
# created, path, status, pid, host, port, url, root, profile, log and job:
# the sessions in the session folder of each of `profiles` (list_profiles())
# and in the folder of each SessionPath that a Session-*/server.dcf names, each
# id once (session_add_jobs() says what the added columns hold).
#
# The order of the reads: the records (every server.dcf, every job.dcf) first,
# the table of processes (`table`, read once for the whole list) after, as
# job_status() explains: a process that a record names was spawned before the
# record was written, so a table read after the records shows it while it
# lives. `table` is a default, evaluated only after the records are read: do
# not touch it before. `records` (session_record_list()) and `jobs`
# (job_list_records()) are defaults too, read first in that order; a caller
# that passes its own (rave_status()) must have read them before `table`.
session_list_all <- function(paths = rave_paths(), profiles = list_profiles(),
                             table = process_command_table(),
                             records = session_record_list(paths),
                             jobs = job_list_records(paths), now = Sys.time()) {
  force(records)
  force(jobs)
  roots <- session_list_roots(profiles, records)
  force(table)
  listed <- do.call(rbind, c(
    list(list_sessions_in_root(character(), paths, session_marker_prefix)),
    lapply(roots, function(root) list_sessions_in_root(root, paths, session_marker_prefix, table, records))
  ))
  session_add_jobs(session_sort(listed), records, jobs, table, paths, now)
}

# The sessions of one profile (list_profile_sessions()), with the columns of
# session_list_all(), in the same order of reads. The profile's problems are
# the attribute `problems`.
session_list_profile <- function(profile, paths = rave_paths(), table = process_command_table(),
                                 user = profile_user()) {
  records <- session_record_list(paths)
  jobs <- job_list_records(paths)
  force(table)
  listed <- list_profile_sessions(profile, paths, session_marker_prefix, user, table, records)
  out <- session_add_jobs(listed, records, jobs, table, paths)
  attr(out, "problems") <- attr(listed, "problems")
  out
}

# `sessions` with each id once, newest first
session_sort <- function(sessions) {
  sessions <- sessions[!duplicated(sessions$id), , drop = FALSE]
  sessions <- sessions[order(sessions$created, sessions$id, decreasing = TRUE), , drop = FALSE]
  rownames(sessions) <- NULL
  sessions
}

# The rows of a session list as `--json` gives them: a list of objects with
# these keys, in this order; created is an ISO 8601 time; NA is null.
# Launcher 2 reads these keys by name (SESSION_KEYS in
# inst/launcher2/launcher/rave.py): a renamed or removed key breaks it.
session_json_rows <- function(sessions) {
  keys <- c("id", "created", "path", "status", "pid", "host", "port", "url", "root", "profile", "log", "job")
  lapply(seq_len(nrow(sessions)), function(i) {
    row <- lapply(keys, function(key) sessions[[key]][[i]])
    names(row) <- keys
    row$created <- if (is.na(row$created)) NA_character_ else iso_time(row$created)
    row
  })
}

# Removes `folders` (files too, with what is in them) and returns the ones
# that remain. A job's deletion can use it for the same three folders.
remove_folders <- function(folders) {
  folders <- unique(folders)
  folders[!vapply(folders, remove_folder, NA)]
}

# `rave session delete <id>`: deletes a stopped (or failed) session: its
# session folder, its logs folder (Session-<id>/) and the folder of the job
# that owns it. Returns list(ok, text): "rave session delete: no session <id>"
# for an id that is not listed (session_list_all()); "<id> is <status>: stop
# it before you delete it." while it runs or starts; "Could not delete <folders
# joined by ' and '>." when a folder remains (the job's folder is only removed
# once the session's two are gone); else "Deleted <id>.". It removes
# nothing else: the session folder only when its name is the id, the job's
# folder only when the job is named by job_id_pattern. A session folder named
# otherwise is not removed, and nothing is.
session_delete <- function(id, paths = rave_paths(), table = process_command_table(),
                           profiles = list_profiles(personal_dir = paths$profiles)) {
  no_session <- list(ok = FALSE, text = paste("rave session delete: no session", id))
  if (!is.character(id) || length(id) != 1L || is.na(id) || !grepl(session_id_pattern, id)) {
    return(no_session)
  }
  listed <- session_list_all(paths, profiles, table)
  row <- listed[listed$id == id, , drop = FALSE]
  if (!nrow(row)) {
    return(no_session)
  }
  # The session itself, then its job (a job that is still queued, starting,
  # running or stopping is still working on it, as for `rave job delete`)
  job_state <- unname(attr(listed, "job_status")[id])
  for (state in c(row$status[[1]], if (length(job_state)) job_state)) {
    if (!is.na(state) && state %in% c("queued", "starting", "running", "stopping")) {
      return(list(ok = FALSE, text = sprintf("%s is %s: stop it before you delete it.", id, state)))
    }
  }
  session_folder <- row$path[[1]]
  if (!identical(basename(session_folder), id)) {
    return(list(ok = FALSE, text = sprintf("Could not delete %s.", session_folder)))
  }
  # The session's folders first; the job's folder only once both are gone, so
  # a session that remains can still be listed and deleted again
  left <- remove_folders(c(session_folder, session_log_dir(id, paths)))
  job <- row$job[[1]]
  if (!length(left) && !is.na(job) && grepl(job_id_pattern, job)) {
    left <- remove_folders(job_dir(job, paths))
  }
  if (length(left)) {
    return(list(ok = FALSE, text = sprintf("Could not delete %s.", paste(left, collapse = " and "))))
  }
  list(ok = TRUE, text = sprintf("Deleted %s.", id))
}

# `rave session <list|delete> ...`; `session new` and `session stop` stay in
# bin/rave
cli_topic_session <- function(words, options, ctx) {
  cli_subcommand("cli_session_", words, options, ctx)
}

# `rave session list [--all] [--json]`: the profile's sessions, or with --all
# every session (session_list_all()), as lines of id, status and port
# separated by tabs; with --json an array of objects of every column. The
# profile's problems go to standard error as messages, with exit status 0.
cli_session_list <- function(words, options, ctx) {
  cli_allow(options, c("all", "json"), "session list")
  if (length(words)) {
    return(cli_usage(ctx))
  }
  if (command_option(options, "all") == "true") {
    sessions <- session_list_all(ctx$paths, list_profiles(personal_dir = ctx$paths$profiles))
  } else {
    sessions <- session_list_profile(cli_profile_path(ctx), ctx$paths)
    for (problem in attr(sessions, "problems")) {
      message(problem)
    }
  }
  if (ctx$json) {
    cli_out(cli_json(session_json_rows(sessions)))
  } else {
    cli_out(session_plain_lines(sessions))
  }
  0L
}

# `rave session delete <id> [--json]`: session_delete(); the text goes to
# standard output, or to standard error when the session was not deleted
# (exit status 1). With --json a deleted session prints {"session": "<id>",
# "deleted": true} instead of its text; a refusal is the same as without it.
cli_session_delete <- function(words, options, ctx) {
  cli_allow(options, "json", "session delete")
  if (length(words) != 1L) {
    return(cli_usage(ctx))
  }
  result <- session_delete(words[[1]], ctx$paths)
  if (result$ok) {
    cli_out(if (ctx$json) cli_json(list(session = words[[1]], deleted = TRUE)) else result$text)
    return(0L)
  }
  message(result$text)
  1L
}
