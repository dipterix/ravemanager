# The R side of `rave session list` and `rave session stop` of installer/macos
# (payload/bin/rave). The bash script runs R with --no-init-file and only calls
# these functions, so the code on that R's command line never holds the
# session marker prefix (session_marker_prefix): an R process with it would
# look like a RAVE session to pkg_session_pids(). Both read the profile
# (pkg_profile_path() honors --profile) but never apply it, because
# use_profile() rewrites the account's RAVE settings. Base R only; internal.
#
# Keep this contract stable: an installed payload/bin/rave calls
# ravemanager:::session_list_command() and
# ravemanager:::session_stop_command(target, root) (positional arguments),
# and `rave session new` hands the session id over through the file named by
# RAVE_SESSION_ID_FILE, while `rave update` replaces ravemanager under that
# bin/rave. A renamed function, a reordered argument, or a change in what
# they print and return breaks `rave session list` and `rave session stop`
# of every installed build after an update. Keep the names, the argument
# order and the output stable, or give bin/rave a fallback first.

# `rave session list`: one line per session of the profile, newest first, with
# its id, status and port separated by tabs. A session of any build of the pkg
# counts as running. The profile's problems go to standard error, as
# messages. Returns the exit status, 0.
session_list_command <- function(paths = launcher_paths(), profile = pkg_profile_path()) {
  sessions <- list_launcher_sessions(profile, paths, marker = session_marker_prefix)
  for (problem in attr(sessions, "problems")) {
    message(problem)
  }
  for (i in seq_len(nrow(sessions))) {
    port <- if (is.na(sessions$port[[i]])) "" else as.character(sessions$port[[i]])
    cat(sessions$id[[i]], "\t", sessions$status[[i]], "\t", port, "\n", sep = "")
  }
  0L
}

# `rave session stop <id> | --all`: stops session `target`, or with "--all"
# the sessions recorded in this account, of any build, and the sessions that
# the installation at `root` (bin/rave's ROOT_DIR, links resolved) started
# without a record. The sessions are:
# - those of the Session-<id>/server.dcf records of the logs folder (any
#   installation or profile made them: a record does not say which), and the
#   profile's sessions known only from shidashi's server-info.log (chosen by
#   pid, not by status: a busy RAVE may not answer on its port in time), when
#   their process has the session marker prefix;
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
session_stop_command <- function(target, root, paths = launcher_paths(),
                                 profile = pkg_profile_path(), wait = 10) {
  marker <- session_marker_prefix
  sessions <- list_launcher_sessions(profile, paths, marker = marker)
  for (problem in attr(sessions, "problems")) {
    message(problem)
  }
  dcf_path <- function(id) file.path(session_log_dir(id, paths), "server.dcf")
  ids <- paste0("session-", sub("^Session-", "", list.files(paths$logs, pattern = "^Session-")))
  ids <- ids[grepl(session_id_pattern, ids)]
  ids <- ids[file.exists(vapply(ids, dcf_path, ""))]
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
  live <- vapply(candidates$pid, function(pid) !is.na(pid) && process_has_marker(pid, marker), NA)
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
