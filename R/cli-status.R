# `rave status [--json]`: the sessions and the jobs, for the Django launcher
# that polls it. It reads every session and job record once, before the one
# process table, and shares them with session_list_all() and the job views.

# `list(sessions = <session_json_rows()>, jobs = <list of job_view()>)`
rave_status <- function(paths = rave_paths(), profiles = list_profiles(personal_dir = paths$profiles),
                        table = NULL, now = Sys.time()) {
  records <- session_record_list(paths)
  jobs <- job_list_records(paths)
  # The table is read after the records
  if (is.null(table)) {
    table <- process_command_table()
  }
  sessions <- session_list_all(paths, profiles, table, records = records, jobs = jobs, now = now)
  # As cli_job_list() (R/cli-jobs.R) builds its views: a record that cannot be
  # read still lists under its folder's name
  views <- lapply(names(jobs), function(job) {
    record <- jobs[[job]]
    if (!nzchar(state_field(record, "Job"))) {
      record[["Job"]] <- job
    }
    job_view(record, table, paths, now)
  })
  list(sessions = session_json_rows(sessions), jobs = views)
}

# The two lines of `rave status` without --json
status_summary_lines <- function(status) {
  count <- function(rows, field, value) {
    sum(vapply(rows, function(row) identical(row[[field]], value), NA))
  }
  sessions <- status$sessions
  jobs <- status$jobs
  cli_record(list(
    Sessions = sprintf(
      "%d running, %d starting, %d in all", count(sessions, "status", "running"),
      count(sessions, "status", "starting"), length(sessions)
    ),
    Jobs = sprintf(
      "%d queued, %d starting, %d running, %d in all", count(jobs, "status", "queued"),
      count(jobs, "status", "starting"), count(jobs, "status", "running"), length(jobs)
    )
  ))
}

cli_topic_status <- function(words, options, ctx) {
  cli_allow(options, "json", "status")
  if (length(words)) {
    return(cli_usage(ctx))
  }
  status <- rave_status(ctx$paths, list_profiles(personal_dir = ctx$paths$profiles))
  if (ctx$json) {
    cli_out(cli_json(status))
  } else {
    cli_out(status_summary_lines(status))
  }
  0L
}
