# Jobs on this computer as the launcher handles them; ravemanager's R/jobs.R
# keeps the table, jobs.dcf. Every session Apps lists has a job there
# (apps_job_sync()); a new session's start makes its job first and gives it
# the session once `rave session new` has made it (start_session_task() in
# R/sessions.R); and a session still running SessionMaxDays after its start
# is stopped (jobs_age_check(), from the launcher's poll: jobs_age_poll()).

# The job ids of the session starts under way (their task$job_id): the job
# of a new session has no session until `rave session new` has made it
session_task_jobs <- function(sup) {
  ids <- vapply(sup$tasks, function(task) {
    if (identical(task$type, "session-start") && length(task$job_id) == 1) task$job_id else NA_character_
  }, "")
  unname(ids[!is.na(ids)])
}

# `listed` (apps_sessions()) with two more columns: `job`, the id of each
# session's job (jobs_sync() makes one for a session without), and
# `job_user`, the remote user it belongs to ("" for this account's user).
# When jobs.dcf cannot be written, the jobs it has are shown, and the error
# is logged once.
apps_job_sync <- function(ctx, listed) {
  jobs <- tryCatch(
    ravemanager:::jobs_sync(listed, ctx$paths, pending = session_task_jobs(ctx$supervisor)),
    error = function(e) {
      launcher_warn(ctx, "could not update the jobs", e, key = "jobs-sync")
      tryCatch(ravemanager:::jobs_read(ctx$paths), error = function(e) NULL)
    }
  )
  listed$job <- rep(NA_character_, nrow(listed))
  listed$job_user <- rep("", nrow(listed))
  if (is.data.frame(jobs) && nrow(listed)) {
    sessions <- ifelse(jobs$Type == "rave_session" & nzchar(jobs$Meta), jobs$Meta, NA_character_)
    hit <- match(listed$id, sessions)
    listed$job <- jobs$Job[hit]
    listed$job_user <- ifelse(is.na(hit), "", jobs$User[hit])
  }
  listed
}

# The job of a session start (`id` NULL: a new session): `job` when the start
# has one already (a remote user's: their job, made by the RAVE server), else
# a new job without a session for a new session, else the session's own job
# (made when it has none); its Error is cleared. NA, and the error logged,
# when jobs.dcf cannot be written: the start goes on without a job.
apps_start_job <- function(ctx, id = NULL, job = NULL) {
  tryCatch({
    if (!is.null(job)) {
      ravemanager:::jobs_update(job, c(Error = ""), ctx$paths)
      return(job)
    }
    if (is.null(id)) {
      return(ravemanager:::jobs_add("rave_session", paths = ctx$paths))
    }
    job <- ravemanager:::jobs_for_session(ravemanager:::jobs_read(ctx$paths), id)
    if (is.na(job)) {
      return(ravemanager:::jobs_add("rave_session", meta = id, paths = ctx$paths))
    }
    ravemanager:::jobs_update(job, c(Error = ""), ctx$paths)
    job
  }, error = function(e) {
    launcher_warn(ctx, "could not record the job of a session start", e, key = "jobs-start")
    NA_character_
  })
}

# Whose session `row` (apps_session_row()) is when a remote user started it
# through the RAVE server: list(job, user, address, client, by) from its job
# in jobs.dcf, `by` "" (this Mac's user starts it now); NULL for a session of
# this Mac's user (its job has no User) or with no job known
apps_session_remote <- function(ctx, row) {
  job <- row$job
  if (length(job) != 1 || is.na(job)) {
    return(NULL)
  }
  jobs <- ravemanager:::jobs_read(ctx$paths)
  hit <- match(job, jobs$Job)
  if (is.na(hit) || !nzchar(jobs$User[[hit]])) {
    return(NULL)
  }
  list(job = job, user = jobs$User[[hit]], address = jobs$Address[[hit]], client = jobs$Client[[hit]], by = "")
}

# Changes the fields of job `job` (jobs_update()); nothing for no job (NA),
# and an error is logged
apps_job_update <- function(ctx, job, fields) {
  if (length(job) != 1 || is.na(job)) {
    return(invisible(FALSE))
  }
  tryCatch(ravemanager:::jobs_update(job, fields, ctx$paths), error = function(e) {
    launcher_warn(ctx, sprintf("could not update %s", job), e, key = "jobs-update")
    FALSE
  })
}

# The age limit of the sessions in days: SessionMaxDays of user-settings.dcf
# (settings_days()), 0 for none
launcher_session_max_days <- function(ctx) {
  ravemanager:::settings_days(launcher_settings(ctx), "SessionMaxDays")
}

# Stops each session Apps lists that runs (or starts) and has run longer
# than SessionMaxDays, counted to `now`, with `rave host job stop <job>`
# (`rave session stop <id>` with an older build's `rave`: rave_has_host()); a
# session a start task works on is left alone. Its start is its record's
# Started, else its process's start (jobs_session_start(): a session started
# in Terminal has no record). Its job's Error says why, launcher.log has a
# line, and the page shows a warning. Returns the job ids stopped (or, for a
# session without a job, the session ids).
jobs_age_check <- function(ctx, now = Sys.time()) {
  days <- launcher_session_max_days(ctx)
  if (days <= 0 || !rave_found(ctx$rave)) {
    return(character())
  }
  listed <- apps_sessions(ctx)
  busy <- which(listed$status %in% c("running", "starting") & !(listed$id %in% session_task_ids(ctx$supervisor)))
  stopped <- character()
  sessions <- character()
  for (i in busy) {
    id <- listed$id[[i]]
    start <- ravemanager:::jobs_session_start(id, ctx$paths, pid = listed$pid[[i]])
    if (is.na(start) || as.numeric(difftime(now, start, units = "days")) <= days) {
      next
    }
    job <- listed$job[[i]]
    apps_job_update(ctx, job, c(Error = sprintf(
      "stopped on %s: it ran for more than %s days (SessionMaxDays)", ravemanager:::iso_time(now), format(days)
    )))
    args <- if (!rave_has_host(ctx)) {
      c("session", "stop", id)
    } else if (is.na(job)) {
      c("host", "job", "stop", "--type=rave_session", paste0("--session_id=", id))
    } else {
      c("host", "job", "stop", job)
    }
    ravemanager:::append_launcher_log(sprintf(
      "stopping %s (%s): it has run for more than %s days (SessionMaxDays)",
      if (is.na(job)) "its job" else job, id, format(days)
    ), paths = ctx$paths)
    run_rave(args, NULL, apps_stop_profile(ctx, as.list(listed[i, , drop = FALSE])), ctx$supervisor)
    stopped <- c(stopped, if (is.na(job)) id else job)
    sessions <- c(sessions, id)
  }
  if (length(stopped)) {
    launcher_message(ctx, "warning", sprintf(
      "Stopped %s: a RAVE session stops %s days after it starts (SessionMaxDays in user-settings.dcf).",
      paste(sessions, collapse = ", "), format(days)
    ))
    ctx$serial <- ctx$serial + 1L
  }
  stopped
}

# The age check, at the first round of the launcher's poll and then every
# 600 s (launcher_start_ticking() adds it); nothing once the launcher has
# ended. Returns, invisibly, whether it checked.
jobs_age_poll <- function(ctx, now = Sys.time()) {
  if (isTRUE(ctx$stopping)) {
    return(invisible(FALSE))
  }
  last <- ctx$jobs_age_checked
  if (!is.null(last) && as.numeric(difftime(now, last, units = "secs")) < 600) {
    return(invisible(FALSE))
  }
  ctx$jobs_age_checked <- now
  tryCatch(jobs_age_check(ctx, now), error = function(e) {
    launcher_warn(ctx, "could not check how long the sessions have run", e, key = "jobs-age")
  })
  invisible(TRUE)
}
