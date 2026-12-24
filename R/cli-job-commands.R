# `rave job start` and `rave job wait`: a job is made, its runner spawned
# (R/cli-job-runner.R), and its end waited for. Internal; base R (JSON
# through cli_json()).

# Stops, saying why, when profile `profile` has problems (check_profile()):
# a job never runs with a profile `rave` would refuse
job_profile_usable <- function(profile, ctx) {
  problems <- check_profile(profile, require_library = TRUE)
  if (length(problems)) {
    label <- profile_label(profile, list_profiles(personal_dir = ctx$paths$profiles))
    stop(paste(c(sprintf("%s has problems, so nothing runs with it:", label), problems), collapse = "\n"),
         call. = FALSE)
  }
  invisible(profile)
}

# Makes a job of `type` from `checked` (job_check()) and spawns its runner;
# returns the job's id. The profile is checked$profile when the check gave
# one (the check has looked at it), else cli_profile_path(ctx), which must
# then have no problems (job_profile_usable()). The record gets Title, Owner
# (--owner, else the account), Client (--client), Profile (absolute), Command
# (the `rave` words, unless checked$fields has one), Open (--open: yes or
# no), checked$fields and StartLog. Then its runner starts
# (job_start_runner()).
job_start <- function(type, checked, options, ctx) {
  profile <- checked$profile
  if (is.null(profile)) {
    profile <- job_profile_usable(cli_profile_path(ctx), ctx)
  }
  owner <- command_option(options, "owner")
  if (!nzchar(owner)) {
    owner <- ctx$owner
  }
  fields <- c(
    Title = checked$title,
    Owner = owner,
    Client = command_option(options, "client"),
    Profile = normalizePath(profile, mustWork = FALSE),
    Command = paste(c("rave", checked$words), collapse = " "),
    Open = if (identical(command_option(options, "open"), "true")) "yes" else "no"
  )
  extra <- checked$fields
  if (length(extra)) {
    fields[names(extra)] <- extra
  }
  job <- job_create(type, fields, checked$words, ctx$paths)
  # The id, and so the folder, is known once the job is made
  job_update(job, c(StartLog = file.path(job_dir(job, ctx$paths), "start.log")), ctx$paths)
  job_start_runner(job, ctx)
  job
}

# Spawns the runner of job `job` (job_spawn_runner()) and records RunnerPid
# as soon as it is spawned; returns its pid. A runner that cannot be spawned
# fails the job at once (its Error, recorded first), so that it never holds
# the queue, and stops with why.
job_start_runner <- function(job, ctx) {
  pid <- tryCatch(job_spawn_runner(job, ctx$root, ctx$script, ctx$paths), error = function(e) {
    why <- sprintf("its runner could not start: %s", conditionMessage(e))
    job_update(job, c(Error = why), ctx$paths)
    stop(sprintf("rave job start: %s failed: %s", job, why), call. = FALSE)
  })
  job_update(job, c(RunnerPid = as.character(pid)), ctx$paths)
  invisible(pid)
}

# The fields of a session job that belong to one start of its session: a
# restart (job_restart()) clears them
job_restart_cleared <- c(
  "RunnerPid", "Pid", "Started", "URL", "StopRequested", "StoppedBy", "Error", "ExitStatus", "Finished",
  "Message", "Warnings", "FromComment", "CommentModule"
)

# Starts session job `job` again, for `rave job start --type=rave_session
# --session=<id>` of the session it owns (`checked` is session_job_check()'s);
# returns the job's id. One job_update() clears the fields of its last start
# (job_restart_cleared) and sets Profile (absolute), Open (--open: yes or
# no), checked$fields (Host, Port, Command, SessionId, SessionPath) and
# RestartedAt (the time in seconds with 6 decimals, as CreatedAt): until the
# new runner's pid is recorded, job_status() counts the job's age from it
# (job_began_at()), so the job reads as starting, not as a job whose runner
# never started. Owner and Client stay those of the job (spec call 21), as
# do its other fields. Then the new runner starts (job_start_runner()).
job_restart <- function(job, checked, options, ctx) {
  fields <- stats::setNames(rep("", length(job_restart_cleared)), job_restart_cleared)
  fields[["Profile"]] <- normalizePath(checked$profile, mustWork = FALSE)
  fields[["Open"]] <- if (identical(command_option(options, "open"), "true")) "yes" else "no"
  extra <- checked$fields
  if (length(extra)) {
    fields[names(extra)] <- extra
  }
  fields[["RestartedAt"]] <- sprintf("%.6f", as.numeric(Sys.time()))
  job_update(job, fields, ctx$paths)
  job_start_runner(job, ctx)
  job
}

# `rave job start --type=rave_session --session=<id>` of a session that
# already runs (`view` is the job_view() list session_job_check() gave):
# prints "<id> runs at <url>", or with --json that view, and with --open
# opens it in this Mac's browser (utils::browseURL()). No job is made or
# started; returns 0.
job_show_running <- function(view, options, ctx) {
  cli_out(if (ctx$json) cli_json(view) else sprintf("%s runs at %s", view$session_id, view$url))
  if (identical(command_option(options, "open"), "true")) {
    utils::browseURL(view$url)
  }
  0L
}

# `rave job start --type=<type> [words] [options] [--wait] [--json]`: makes
# the job (job_check(), job_start()) and prints its id, or with --json its
# job_view() object. With --wait it then waits as `rave job wait` does and
# ends with that status, printing the line (with --json: only the object,
# once the wait is over). For rave_session with --session=<id>: a session
# that runs is only shown (job_show_running()), and one that a job owns
# starts again under that job (job_restart()) instead of a new one. The
# check and the record of such a start are made under the session's lock
# (session_start_lock()), which every exit lets go: a second start of the
# same session waits for it, then finds the session starting. A new session
# takes no lock.
cli_job_start <- function(words, options, ctx) {
  type <- command_option(options, "type")
  start <- function() {
    checked <- job_check(type, words, options, ctx)
    if (!is.null(checked$running)) {
      return(list(running = checked$running))
    }
    owner <- checked$job
    if (is.character(owner) && length(owner) == 1L && !is.na(owner) && nzchar(owner)) {
      return(list(job = job_restart(owner, checked, options, ctx)))
    }
    list(job = job_start(type, checked, options, ctx))
  }
  lock <- ""
  if (identical(type, "rave_session") && "session" %in% names(options)) {
    lock <- session_start_lock(command_option(options, "session"), ctx$paths)
  }
  started <- if (nzchar(lock)) with_file_lock(lock, start()) else start()
  if (!is.null(started$running)) {
    return(job_show_running(started$running, options, ctx))
  }
  job <- started$job
  view <- function() cli_json(job_view(job_read(job, ctx$paths), paths = ctx$paths))
  if (!identical(command_option(options, "wait"), "true")) {
    cli_out(if (ctx$json) view() else job)
    return(0L)
  }
  if (!ctx$json) {
    cli_out(job)
  }
  result <- job_wait(job, paths = ctx$paths)
  cli_out(if (ctx$json) view() else result$line)
  result$status
}

# The words of a change job that say what to do about a RAVE that runs
# (job_running_words())
job_running_flags <- c("--stop-running", "--ignore-running")

# `rave job restart <job> [--owner=<name>] [--client=<address>]
# [--stop-running] [--ignore-running] [--json]`: runs the work of job `job`,
# which must have failed, again, as a new job (job_start()) with its type,
# Title, Profile, Method and words (its `args`, so a word with a space comes
# back as it was). A new job, not the old one started again: the queue goes
# by CreatedAt (job_queue_ahead()), so a job started again in its old place
# would not wait for the change jobs made after it. The old job stays as it
# is, with its log. What its words said about a RAVE that runs is not kept:
# an install or update takes --stop-running or --ignore-running again, as
# `rave job start` does (job_running_words()), and the other types take
# neither. Owner is --owner, else the account; Client is --client. The
# profile must have no problems (job_profile_usable()), as for a new job.
# Prints the new job's id, or with --json its job_view() object. Refused,
# with exit status 1 and no job made: a word that is not a job id, a job
# that is not there, a session's job (`rave job start --type=rave_session
# --session=<id>` starts its session again), a type this ravemanager does
# not know, a job whose status is not failed (the record is read before the
# table, as job_status() says), and a job with no words.
cli_job_restart <- function(words, options, ctx) {
  cli_allow(options, c("owner", "client", "json", "stop-running", "ignore-running"), "job restart")
  if (length(words) != 1L) {
    return(cli_usage(ctx))
  }
  job <- words[[1]]
  refuse <- function(text) {
    message("rave job restart: ", text)
    1L
  }
  if (!grepl(job_id_pattern, job)) {
    return(refuse(sprintf("`%s` is not a job id.", job)))
  }
  record <- job_read(job, ctx$paths)
  if (!length(record)) {
    return(refuse(paste("no job", job)))
  }
  type <- state_field(record, "Type")
  if (identical(type, "rave_session")) {
    return(refuse(sprintf(
      "%s is a RAVE session's job: start its session again with rave job start --type=rave_session --session=<id>.",
      job
    )))
  }
  if (!type %in% names(job_types())) {
    return(refuse(sprintf("%s is of a type this RAVE does not know: %s.", job, type)))
  }
  changes_packages <- type %in% c("install", "update")
  allowed <- c("owner", "client", "json", if (changes_packages) c("stop-running", "ignore-running"))
  cli_allow(options, allowed, "job restart")
  status <- job_status(record, process_command_table(), ctx$paths)
  if (!is.null(attr(status, "record"))) {
    record <- attr(status, "record")
  }
  if (!identical(as.character(status), "failed")) {
    return(refuse(sprintf("%s has not failed: it is %s.", job, as.character(status))))
  }
  again <- job_words(job, ctx$paths)
  again <- again[!again %in% job_running_flags]
  if (!length(again)) {
    return(refuse(sprintf("%s has no words to run again.", job)))
  }
  if (changes_packages) {
    again <- c(again, job_running_words(options, command = "job restart"))
  }
  profile <- job_profile_usable(state_field(record, "Profile"), ctx)
  method <- state_field(record, "Method")
  checked <- job_checked(again, state_field(record, "Title"),
                         if (nzchar(method)) c(Method = method) else character(), profile)
  new <- job_start(type, checked, options, ctx)
  cli_out(if (ctx$json) cli_json(job_view(job_read(new, ctx$paths), paths = ctx$paths)) else new)
  0L
}

# Whether job `view` (job_view()) has got as far as `rave job wait` waits
# for: a rave_session job past starting (running, or ended), another type
# ended
job_wait_settled <- function(view) {
  ended <- c("done", "failed", "stopped")
  if (identical(view$type, "rave_session")) {
    view$status %in% c("running", ended)
  } else {
    view$status %in% ended
  }
}

# Waits until job `job` has got as far as job_wait_settled() says, and
# returns list(status, line): "<job> runs at <url>" or "<job> is done"
# (status 0L), "<job> failed: <why>" or "<job> was stopped" (1L), "<job> did
# not finish within <timeout> s" (1L). Every `poll` s it reads the record and
# then the table (job_view()). It decides only when two views in a row say
# so, and takes the line from the second: one view can fall between two
# writes, such as a session's port answering before its runner has recorded
# the URL. The timeout ends only a wait whose last view had not got that
# far. Stops when there is no such job.
job_wait <- function(job, timeout = Inf, paths = rave_paths(), poll = 1) {
  deadline <- Sys.time() + timeout
  settled_before <- FALSE
  repeat {
    record <- job_read(job, paths)
    if (!length(record)) {
      stop(sprintf("no job %s", job), call. = FALSE)
    }
    view <- job_view(record, process_command_table(), paths)
    settled <- job_wait_settled(view)
    if (settled && settled_before) {
      text <- function(value) if (is.null(value)) "" else as.character(value)
      return(switch(
        view$status,
        running = list(status = 0L, line = sprintf("%s runs at %s", job, text(view$url))),
        done = list(status = 0L, line = sprintf("%s is done", job)),
        stopped = list(status = 1L, line = sprintf("%s was stopped", job)),
        list(status = 1L, line = sprintf("%s failed: %s", job, text(view$error)))
      ))
    }
    if (!settled && Sys.time() >= deadline) {
      return(list(status = 1L, line = sprintf(
        "%s did not finish within %s s", job, format(timeout, scientific = FALSE)
      )))
    }
    settled_before <- settled
    Sys.sleep(poll)
  }
}

# `rave job wait <job> [--timeout=<seconds>]`: job_wait(); prints its line and
# ends with its status
cli_job_wait <- function(words, options, ctx) {
  cli_allow(options, "timeout", "job wait")
  if (length(words) != 1L) {
    return(cli_usage(ctx))
  }
  job <- words[[1]]
  if (!grepl(job_id_pattern, job)) {
    message(sprintf("rave job wait: `%s` is not a job id.", job))
    return(1L)
  }
  timeout <- suppressWarnings(as.numeric(command_option(options, "timeout", "Inf")))
  if (is.na(timeout) || timeout < 0) {
    message("rave job wait: --timeout must be a number of seconds.")
    return(1L)
  }
  if (!length(job_read(job, ctx$paths))) {
    message("rave job wait: no job ", job)
    return(1L)
  }
  result <- job_wait(job, timeout, ctx$paths)
  cli_out(result$line)
  result$status
}

# ---- `rave job stop`, `rave job delete` and `rave job sweep` ---------------
#
# A stop finds a job's processes by texts on their command lines, never by
# the job id alone: `rave job wait <job>` and `rave job log --follow <job>`
# name the job too, and a pid that another program has taken over may be one
# of them. The stopper and its ancestors are never signalled.

# The text on the command line of job `job`'s runner (job_spawn_runner())
job_runner_needle <- function(job) {
  paste("job-runner", job)
}

# The texts on the command line of the `rave` that change job `job` runs
# (job_run_command()): "--log <its output.log>", for the output.log of the
# job's folder and, when it differs, the log its record names (Log). A
# `rave job log --follow <job>` follows that file with `tail -f`, so it
# holds neither.
job_command_needles <- function(job, record, paths) {
  logs <- c(file.path(job_dir(job, paths), "output.log"), state_field(record, "Log"))
  paste("--log", unique(logs[nzchar(logs)]))
}

# The text on the command line of the `rave start` of session `session` that
# a session job's runner spawns (job_run_session())
job_session_needle <- function(session) {
  paste("start --session", session)
}

# The pids of `table` (process_command_table()) whose command line holds
# `needle`, less those in `spare` (the stopper and its ancestors) and those
# whose command line holds "job wait" or "job log": `rave job wait <job>` and
# `rave job log <job>` are never stopped with a job
job_needle_pids <- function(needle, table, spare = integer()) {
  if (!NROW(table)) {
    return(integer())
  }
  command <- table$command
  hit <- grepl(needle, command, fixed = TRUE, useBytes = TRUE) &
    !grepl("job wait", command, fixed = TRUE, useBytes = TRUE) &
    !grepl("job log", command, fixed = TRUE, useBytes = TRUE)
  pids <- suppressWarnings(as.integer(table$pid[hit]))
  setdiff(unique(pids[!is.na(pids)]), suppressWarnings(as.integer(spare)))
}

# Stops `pids`, each with the processes it started (stop_session_processes():
# only a pid whose command line holds `marker` is signalled), and returns the
# ones that still run with `marker`. One that has ended in the meantime, or
# whose pid another program has taken over, is not left.
job_stop_pids <- function(pids, marker, wait = 10) {
  pids <- unique(suppressWarnings(as.integer(pids)))
  pids <- pids[!is.na(pids)]
  if (!length(pids)) {
    return(integer())
  }
  stopped <- stop_session_processes(pids, marker = marker, wait = wait)
  left <- pids[!stopped]
  left[vapply(left, process_has_marker, NA, marker = marker)]
}

# Whether stopping job `job` (its `record`) needs --force: its type changes
# packages (job_types()'s force; a type this ravemanager does not know
# counts as one) and its command (Pid) runs in `table`
job_needs_force <- function(job, record, table, paths) {
  type <- state_field(record, "Type")
  types <- job_types()
  if (identical(type, "rave_session") || (type %in% names(types) && !isTRUE(types[[type]]$force))) {
    return(FALSE)
  }
  pid <- state_field(record, "Pid")
  any(vapply(job_command_needles(job, record, paths), function(needle) {
    job_process_alive(pid, needle, table)
  }, NA))
}

# What a stop of a running install or update without --force says
job_force_text <- function(job) {
  sprintf(
    "%s is changing packages: stop it with --force. A library or Python environment left half-changed breaks RAVE.",
    job
  )
}

# Records session `session` as stopped, in its server.dcf, when that says
# starting or running: Status stopped, Stopped (now) and an empty ExitStatus
# (not known), through write_session_record() (which adds Finished). With
# `job`, only a record that names no other job. A record that says failed or
# stopped stays as it is. Returns whether it wrote.
job_session_stopped <- function(session, paths, job = NULL) {
  record <- read_state_dcf(file.path(session_log_dir(session, paths), "server.dcf"))
  if (!length(record) || !tolower(state_field(record, "Status")) %in% c("starting", "running")) {
    return(invisible(FALSE))
  }
  owner <- state_field(record, "Job")
  if (!is.null(job) && nzchar(owner) && !identical(owner, job)) {
    return(invisible(FALSE))
  }
  record[c("Status", "Stopped", "ExitStatus")] <- c("stopped", iso_time(), "")
  write_session_record(paths, session, record)
  invisible(TRUE)
}

# The processes of job `job` that job_stop() stops once the job's runner has
# ended, from its `record` read again and a fresh `table`; returns the pids
# that still run:
# - rave_session: the session's process, Pid, by the session id; or, when no
#   Pid is recorded, any process with job_session_needle() (a runner ended
#   between its spawn of `rave start` and its record of Pid). Once none
#   runs, server.dcf says stopped (job_session_stopped()): a runner ended by
#   the stop has not written it;
# - another type: its command, Pid, and any process with one of
#   job_command_needles() (a runner may have spawned it after its last look
#   at StopRequested, and ended before it recorded it).
# A process of `spare` (the stopper and its ancestors) is never signalled: a
# recorded Pid among them that runs is returned as left, while one that a
# needle alone finds is the stopper's own command line, and is passed over.
job_stop_left <- function(job, record, table, spare, paths, wait = 10) {
  pid <- suppressWarnings(as.integer(state_field(record, "Pid")))
  recorded <- length(pid) == 1L && !is.na(pid)
  if (identical(state_field(record, "Type"), "rave_session")) {
    session <- state_field(record, "SessionId")
    if (!grepl(session_id_pattern, session)) {
      return(integer())
    }
    pids <- integer()
    spared <- integer()
    if (!recorded) {
      pids <- job_needle_pids(job_session_needle(session), table, spare)
    } else if (job_process_alive(pid, session, table)) {
      if (pid %in% spare) spared <- pid else pids <- pid
    }
    left <- c(spared, job_stop_pids(pids, session, wait))
    if (!length(left)) {
      job_session_stopped(session, paths, job)
    }
    return(left)
  }
  left <- integer()
  for (needle in job_command_needles(job, record, paths)) {
    pids <- job_needle_pids(needle, table, spare)
    if (recorded && job_process_alive(pid, needle, table)) {
      if (pid %in% spare) {
        left <- c(left, pid)
      } else {
        pids <- unique(c(pid, pids))
      }
    }
    left <- c(left, job_stop_pids(pids, needle, wait))
  }
  unique(left)
}

# `rave job stop <job>`: stops job `job` and returns list(ok, text). The
# record is read first, then the table (`table`, a default read after it; see
# job_status()):
# - an id with no record: "rave job stop: no job <id>" (not ok);
# - a job that has ended (done, failed or stopped): "<job> is not running"
#   (ok), and nothing is written: a StopRequested would turn a done job into
#   a stopped one;
# - a running install or update without `force`: job_force_text() (not ok);
# - otherwise StopRequested (the time) and StoppedBy (`by`, a label) are
#   written, so that a runner that looks spawns nothing more. A live runner
#   (job_runner_needle()) is stopped with its tree, which holds what it has
#   spawned; once it has ended, the record is read again and the job's
#   processes are stopped from a fresh table (job_stop_left()).
# "Stopped <job>" (ok), or "Could not stop <job> (process <pid>)" (not ok) for
# a process that still runs `wait` s after TERM, and KILL, or that is the
# stopper or its ancestor (a job's command that stops its own job), which is
# never signalled.
job_stop <- function(job, force = FALSE, by = "you", paths = rave_paths(), table = process_command_table(),
                     wait = 10) {
  no_job <- list(ok = FALSE, text = sprintf("rave job stop: no job %s", paste(job, collapse = " ")))
  if (!is.character(job) || length(job) != 1L || is.na(job) || !grepl(job_id_pattern, job)) {
    return(no_job)
  }
  record <- job_read(job, paths)
  if (!length(record)) {
    return(no_job)
  }
  # The table only now, after the record
  if (is.null(table)) {
    table <- process_command_table()
  }
  status <- job_status(record, table, paths)
  if (!is.null(attr(status, "record"))) {
    record <- attr(status, "record")
  }
  if (as.character(status) %in% c("done", "failed", "stopped")) {
    return(list(ok = TRUE, text = sprintf("%s is not running", job)))
  }
  if (!isTRUE(force) && job_needs_force(job, record, table, paths)) {
    return(list(ok = FALSE, text = job_force_text(job)))
  }
  by <- as.character(by)
  if (length(by) != 1L || is.na(by) || !nzchar(by)) {
    by <- "you"
  }
  asked <- tryCatch(job_update(job, c(StopRequested = iso_time(), StoppedBy = by), paths), error = function(e) e)
  if (inherits(asked, "error")) {
    return(list(ok = FALSE, text = paste("rave job stop:", conditionMessage(asked))))
  }
  could_not <- function(pids) {
    list(ok = FALSE, text = sprintf("Could not stop %s (process %s)", job, paste(pids, collapse = ", ")))
  }
  spare <- process_lineage(Sys.getpid(), process_table())
  runner <- suppressWarnings(as.integer(state_field(record, "RunnerPid")))
  needle <- job_runner_needle(job)
  if (length(runner) == 1L && !is.na(runner) && job_process_alive(runner, needle, table)) {
    left <- if (runner %in% spare) runner else job_stop_pids(runner, needle, wait)
    if (length(left)) {
      return(could_not(left))
    }
  }
  again <- tryCatch(job_read(job, paths), error = function(e) character())
  if (length(again)) {
    record <- again
  }
  left <- job_stop_left(job, record, process_command_table(), spare, paths, wait)
  if (length(left)) {
    return(could_not(left))
  }
  list(ok = TRUE, text = sprintf("Stopped %s", job))
}

# `rave job stop [--force] [--by=<name>] <job>...`, or `--all
# [--owner=<name>]` instead of ids: job_stop() of each job given, or of every
# queued, starting and running job (of --owner: its record's Owner), newest
# first, so that a queued job is stopped before the job it waits for has
# ended. --all skips a running install or update without --force, saying
# job_force_text() on standard error, and says "No running jobs." when there
# is none. --by (default "you") is written as StoppedBy, a label that is
# never checked. "Stopped <job>" and "<job> is not running" go to standard
# output, the rest to standard error; the exit status is 1 when a job could
# not be stopped or is not one. An empty --owner or --by ("--owner=", as a
# script with an empty variable gives it) gets the usage: an empty owner
# would pick every owner's jobs.
cli_job_stop <- function(words, options, ctx) {
  cli_allow(options, c("force", "by", "all", "owner"), "job stop")
  all <- identical(command_option(options, "all"), "true")
  if (all == (length(words) > 0L) || (!all && "owner" %in% names(options)) ||
      command_option_empty(options, "owner") || command_option_empty(options, "by")) {
    return(cli_usage(ctx))
  }
  force <- identical(command_option(options, "force"), "true")
  by <- command_option(options, "by", "you")
  failed <- FALSE
  stop_job <- function(job) {
    result <- job_stop(job, force = force, by = by, paths = ctx$paths)
    if (isTRUE(result$ok)) {
      cli_out(result$text)
    } else {
      message(result$text)
      failed <<- TRUE
    }
  }
  if (!all) {
    for (job in words) {
      if (grepl(job_id_pattern, job)) {
        stop_job(job)
      } else {
        message(sprintf("rave job stop: `%s` is not a job id.", job))
        failed <- TRUE
      }
    }
    return(if (failed) 1L else 0L)
  }
  records <- job_list_records(ctx$paths)
  table <- process_command_table()
  now <- Sys.time()
  owner <- command_option(options, "owner")
  live <- Filter(function(job) {
    record <- records[[job]]
    (!nzchar(owner) || identical(state_field(record, "Owner"), owner)) &&
      as.character(job_status(record, table, ctx$paths, now)) %in% c("queued", "starting", "running")
  }, names(records))
  if (!length(live)) {
    cli_out("No running jobs.")
    return(0L)
  }
  for (job in live) {
    if (!force && job_needs_force(job, records[[job]], table, ctx$paths)) {
      message(job_force_text(job))
    } else {
      stop_job(job)
    }
  }
  if (failed) 1L else 0L
}

# Removes the folders of job `job` (its `record`), as remove_folders() does,
# and returns the ones that remain. For a rave_session job with a session id:
# its session folder (SessionPath), when `session_folder` is TRUE, and only
# when that is an absolute path whose name is the session id (otherwise it is
# returned and nothing is removed), and its log folder (Session-<id>/), first;
# the job's folder (Jobs/<job>/) only once those are gone, so that a session
# that remains can still be listed and deleted again.
job_remove_folders <- function(job, record, paths, session_folder = TRUE) {
  folders <- character()
  session <- state_field(record, "SessionId")
  if (identical(state_field(record, "Type"), "rave_session") && grepl(session_id_pattern, session)) {
    path <- state_field(record, "SessionPath")
    if (session_folder && nzchar(path)) {
      if (!startsWith(path, "/") || !identical(basename(path), session)) {
        return(path)
      }
      folders <- path
    }
    folders <- c(folders, session_log_dir(session, paths))
  }
  left <- remove_folders(folders)
  if (!length(left)) {
    left <- remove_folders(job_dir(job, paths))
  }
  left
}

# `rave job delete <job>`: deletes job `job` (job_remove_folders()) unless it
# is queued, starting, running or stopping. Returns list(ok, text): "Deleted
# <job>"; "<job> is <status>: stop it before you delete it." (as `rave session
# delete` says it); "Could not delete <folders joined by ' and '>."; "rave job
# delete: no job <id>". The record is read before the table.
job_delete <- function(job, paths = rave_paths(), table = process_command_table()) {
  no_job <- list(ok = FALSE, text = sprintf("rave job delete: no job %s", paste(job, collapse = " ")))
  if (!is.character(job) || length(job) != 1L || is.na(job) || !grepl(job_id_pattern, job)) {
    return(no_job)
  }
  record <- job_read(job, paths)
  if (!length(record)) {
    return(no_job)
  }
  if (is.null(table)) {
    table <- process_command_table()
  }
  status <- job_status(record, table, paths)
  if (!is.null(attr(status, "record"))) {
    record <- attr(status, "record")
  }
  status <- as.character(status)
  if (status %in% c("queued", "starting", "running", "stopping")) {
    return(list(ok = FALSE, text = sprintf("%s is %s: stop it before you delete it.", job, status)))
  }
  left <- job_remove_folders(job, record, paths)
  if (length(left)) {
    return(list(ok = FALSE, text = sprintf("Could not delete %s.", paste(left, collapse = " and "))))
  }
  list(ok = TRUE, text = sprintf("Deleted %s", job))
}

# `rave job delete <job>...`: job_delete() of each; "Deleted <job>" goes to
# standard output, the rest to standard error with exit status 1
cli_job_delete <- function(words, options, ctx) {
  cli_allow(options, character(), "job delete")
  if (!length(words)) {
    return(cli_usage(ctx))
  }
  failed <- FALSE
  for (job in words) {
    result <- if (grepl(job_id_pattern, job)) {
      job_delete(job, ctx$paths)
    } else {
      list(ok = FALSE, text = sprintf("rave job delete: `%s` is not a job id.", job))
    }
    if (isTRUE(result$ok)) {
      cli_out(result$text)
    } else {
      message(result$text)
      failed <- TRUE
    }
  }
  if (failed) 1L else 0L
}

# The time of the newest change in `folders`: of each folder that is there,
# and of everything in it; NA when there is none
job_newest_change <- function(folders) {
  folders <- folders[dir.exists(folders)]
  inside <- unlist(lapply(folders, list.files, recursive = TRUE, full.names = TRUE, all.files = TRUE,
                          include.dirs = TRUE))
  times <- file.mtime(c(folders, inside))
  times <- times[!is.na(times)]
  if (length(times)) max(times) else as.POSIXct(NA)
}

# Stops session `id` of no job, whose process is `pid`, with the processes it
# started: by its id when it has a record (`recorded`: a session with a
# server.dcf was started with `--session <id>`) or when the command line of
# `pid` holds the id, else by the session marker (a `rave start` from
# Terminal makes its id inside R, and has no record). Then its server.dcf,
# when it says starting or running, says stopped (job_session_stopped()).
# TRUE once it no longer runs.
job_sweep_session <- function(id, pid, paths, wait = 10, recorded = FALSE) {
  marker <- if (isTRUE(recorded) || process_has_marker(pid, id)) id else session_marker_prefix
  if (length(job_stop_pids(pid, marker, wait))) {
    return(FALSE)
  }
  job_session_stopped(id, paths)
  TRUE
}

# `rave job sweep`: returns the lines it says, with the attribute `failed`
# (TRUE for a line that tells of a failure). The records (server.dcf, then
# job.dcf) are read first, then `table`, then the sessions are listed
# (session_list_all() of `profiles`).
# - The age limit (`max_days`; 0 is never): each listed session that runs or
#   starts, whose job is not starting it, and that started
#   (session_start_time()) more than `max_days` days before `now` is
#   stopped: through job_stop(by = "age limit") when a rave_session job of
#   that id owns it, else by its process (job_sweep_session()). "Stopped <id>
#   (<job>): it ran more than <n> days.", without " (<job>)" for a session
#   of no job. A stopped session no longer runs, so a second sweep stops it
#   no more.
# - The logs (`keep_days`; 0 is never): each ended job (done, failed or
#   stopped) whose session does not run or start and whose newest change
#   (job_newest_change() of its folder, and for a session job of its
#   Session-<id>/) is more than `keep_days` days before `now` loses its
#   folder and its Session-<id>/ ("Deleted <job>"); its session folder
#   stays. Then prune_session_logs() deletes the other old Session-* folders
#   of sessions that do not run or start and that no job still owns
#   ("Deleted <folder>").
job_sweep <- function(max_days = 2, keep_days = 30, paths = rave_paths(), now = Sys.time(),
                      table = process_command_table(), profiles = list_profiles(personal_dir = paths$profiles)) {
  lines <- character()
  failed <- logical()
  say <- function(text, ok = TRUE) {
    lines <<- c(lines, text)
    failed <<- c(failed, !ok)
  }
  said <- function() structure(lines, failed = failed)
  days <- function(value) {
    value <- suppressWarnings(as.numeric(value))
    if (length(value) == 1L && !is.na(value) && value > 0) value else 0
  }
  max_days <- days(max_days)
  keep_days <- days(keep_days)
  if (max_days == 0 && keep_days == 0) {
    return(said())
  }
  records <- session_record_list(paths)
  jobs <- job_list_records(paths)
  # The table only now, after the records
  if (is.null(table)) {
    table <- process_command_table()
  }
  listed <- session_list_all(paths, profiles, table, records = records, jobs = jobs, now = now)
  starting <- attr(listed, "job_status")
  busy <- listed$status %in% c("running", "starting")
  live <- listed$id[busy]

  if (max_days > 0) {
    for (i in which(busy)) {
      id <- listed$id[[i]]
      if (identical(unname(starting[id]), "starting")) {
        next
      }
      started <- session_start_time(id, paths, listed$pid[[i]], now)
      if (is.na(started) || as.numeric(difftime(now, started, units = "days")) <= max_days) {
        next
      }
      why <- sprintf("it ran more than %s days.", format(max_days))
      job <- listed$job[[i]]
      record <- if (!is.na(job) && job %in% names(jobs)) jobs[[job]] else character()
      if (identical(state_field(record, "Type"), "rave_session") && identical(state_field(record, "SessionId"), id)) {
        result <- tryCatch(job_stop(job, by = "age limit", paths = paths), error = function(e) {
          list(ok = FALSE, text = sprintf("Could not stop %s (%s): %s", id, job, conditionMessage(e)))
        })
        if (!isTRUE(result$ok)) {
          say(result$text, ok = FALSE)
        } else if (identical(result$text, sprintf("Stopped %s", job))) {
          say(sprintf("Stopped %s (%s): %s", id, job, why))
        }
        next
      }
      pid <- suppressWarnings(as.integer(listed$pid[[i]]))
      if (is.na(pid)) {
        next
      }
      if (job_sweep_session(id, pid, paths, recorded = id %in% names(records))) {
        say(sprintf("Stopped %s: %s", id, why))
      } else {
        say(sprintf("Could not stop %s (process %d)", id, pid), ok = FALSE)
      }
    }
  }

  if (keep_days > 0) {
    cutoff <- now - keep_days * 86400
    for (job in names(jobs)) {
      record <- jobs[[job]]
      if (!as.character(job_status(record, table, paths, now)) %in% c("done", "failed", "stopped")) {
        next
      }
      folders <- job_dir(job, paths)
      session <- state_field(record, "SessionId")
      if (identical(state_field(record, "Type"), "rave_session") && grepl(session_id_pattern, session)) {
        if (session %in% live) {
          next
        }
        folders <- c(folders, session_log_dir(session, paths))
      }
      newest <- job_newest_change(folders)
      if (is.na(newest) || newest >= cutoff) {
        next
      }
      left <- job_remove_folders(job, record, paths, session_folder = FALSE)
      if (length(left)) {
        say(sprintf("Could not delete %s.", paste(left, collapse = " and ")), ok = FALSE)
      } else {
        say(sprintf("Deleted %s", job))
      }
    }
    owned <- vapply(job_list_records(paths), function(record) state_field(record, "SessionId"), "")
    deleted <- prune_session_logs(paths, now, keep_days, session_running = function(id) id %in% live,
                                  keep = unname(owned[nzchar(owned)]))
    for (folder in deleted) {
      say(sprintf("Deleted %s", folder))
    }
  }
  said()
}

# `rave job sweep [--max-days=<n>] [--keep-days=<n>]`: job_sweep() with the
# account's profiles (list_profiles() of its own folder), whole numbers of
# days (2 and 30 by default, 0 for never). Each line goes to standard output,
# a failure's to standard error with exit status 1.
cli_job_sweep <- function(words, options, ctx) {
  cli_allow(options, c("max-days", "keep-days"), "job sweep")
  if (length(words)) {
    return(cli_usage(ctx))
  }
  days <- c("max-days" = 2, "keep-days" = 30)
  for (name in names(days)) {
    if (!name %in% names(options)) {
      next
    }
    if (!grepl("^[0-9]+$", options[[name]])) {
      message(sprintf("rave job sweep: --%s needs a whole number of days, 0 for never.", name))
      return(1L)
    }
    days[[name]] <- as.numeric(options[[name]])
  }
  lines <- job_sweep(days[["max-days"]], days[["keep-days"]], ctx$paths,
                     profiles = list_profiles(personal_dir = ctx$paths$profiles))
  failed <- attr(lines, "failed")
  for (i in seq_along(lines)) {
    if (isTRUE(failed[[i]])) {
      message(lines[[i]])
    } else {
      cli_out(lines[[i]])
    }
  }
  if (any(failed)) 1L else 0L
}
