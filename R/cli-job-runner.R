# The runner of a job: an R that `rave job start` spawns detached (Rscript,
# in a process group and session of its own), which outlives that command.
# A change job's runner waits its turn in the queue (job_queue_ahead()),
# spawns `rave --log <job>/output.log --profile=<profile> <words>`, records
# its pid and ends; `rave` itself writes the log and its footer
# (job_status() reads them). A session job's runner starts its session and
# records how that went (job_run_session(), R/cli-job-session.R). Internal;
# processx through asNamespace().
#
# A runner may wait while a job before it runs `rave update`, which replaces
# the packages in the library this R loaded them from. R reads a function
# from a package's lazy-load database the first time it is used, so the
# runner first reads every object of the packages it uses (job_preload()):
# after that, nothing is read from those files again.

# The R code a runner runs (Rscript -e) when the option
# ravemanager.job_runner_code is not set: ravemanager from the library this
# one was loaded from (the 5th argument), then job_runner_main(job, root,
# script). Its arguments come on the command line, never inside the code.
job_runner_default_code <- paste(
  ".libPaths(c(commandArgs(TRUE)[[5]], .libPaths()));",
  "ravemanager:::job_runner_main(commandArgs(TRUE)[[2]], commandArgs(TRUE)[[3]], commandArgs(TRUE)[[4]])"
)

# Spawns the runner of job `job` and returns its pid: `Rscript --no-init-file
# -e <code> job-runner <job> <root> <script> <lib>`, with its output in
# <job>/runner.log. The job id on its command line is what job_status()
# knows it by. Not tied to this R (cleanup = FALSE): it runs on after `rave
# job start` has ended. On Windows it must not keep that command's output open
# (keep_output_private()), and it gets a console nobody sees: without one,
# each program it starts would open a window of its own. On Linux, when
# launcher 2 runs as a systemd user service, the runner starts in a systemd
# scope of its own (detached_command()), so that a restart of the service does
# not stop it; the pid stays the runner's.
job_spawn_runner <- function(job, root, script, paths = rave_paths()) {
  dir <- job_dir(job, paths)
  code <- getOption("ravemanager.job_runner_code", job_runner_default_code)
  lib <- dirname(getNamespaceInfo("ravemanager", "path"))
  processx <- asNamespace("processx")
  keep_output_private()
  words <- detached_command(
    rscript_program(),
    c("--no-init-file", "-e", code, "job-runner", job, root, script, lib)
  )
  runner <- processx$process$new(
    words[[1]], words[-1],
    stdin = NULL, stdout = file.path(dir, "runner.log"), stderr = "2>&1",
    cleanup = FALSE, cleanup_tree = FALSE,
    windows_hide_window = TRUE, windows_detached_process = FALSE
  )
  runner$get_pid()
}

# What a runner runs: job_preload(), then for a rave_session job the steps
# that start its session (job_run_session(), R/cli-job-session.R), for the
# other types the job's turn and its command (job_run_command()). `root` is
# the RAVE root, which neither uses yet. An error is recorded as the job's
# Error, so that the job reads as failed; nothing is printed and nothing is
# returned.
job_runner_main <- function(job, root, script, paths = rave_paths()) {
  tryCatch({
    job_preload()
    record <- job_read(job, paths)
    if (identical(state_field(record, "Type"), "rave_session")) {
      job_run_session(job, record, script, paths)
    } else {
      job_run_command(job, record, script, paths)
    }
  }, error = function(e) {
    # The job may be gone (rave job delete): then nothing is recorded
    tryCatch(job_update(job, c(Error = conditionMessage(e)), paths), error = function(e) NULL)
  })
  invisible()
}

# Loads each of `packages` and reads every object in it (get() on each name),
# so that a promise of a lazy-load database is never forced later: the
# packages a runner uses, ravemanager and processx with its imports (the
# session code uses no other package). Base R's own packages are R's and are
# not replaced by `rave update`.
job_preload <- function(packages = c("ravemanager", "processx", "ps", "R6")) {
  for (package in packages) {
    ns <- asNamespace(package)
    for (name in ls(ns, all.names = TRUE)) {
      get(name, envir = ns, inherits = FALSE)
    }
  }
  invisible()
}

# The ids of the jobs made before job `job` (by CreatedAt, then id, as
# job_list_records() orders them) whose type queues (job_types(); a type this
# ravemanager does not know counts as one that queues, since a newer one made
# it) and whose status is queued, starting, running or stopping; the oldest
# first. Every record is read before `table` (job_status() says why), so its
# default is taken after the reads.
#
# NA when `table` does not hold this R: `ps` failed, and a table without the
# processes would make every live job read as ended. Without a job of a
# queueing type made before `job`, nothing is ahead and no table is read.
job_queue_ahead <- function(job, paths = rave_paths(), table = process_command_table()) {
  records <- job_list_records(paths)
  ids <- names(records)
  position <- match(job, ids)
  if (is.na(position)) {
    stop(sprintf("no job %s", job), call. = FALSE)
  }
  # Newest first: the jobs made before `job` come after it
  before <- rev(ids[seq_along(ids) > position])
  types <- job_types()
  queues <- vapply(before, function(id) {
    type <- state_field(records[[id]], "Type")
    !type %in% names(types) || isTRUE(types[[type]]$queue)
  }, NA, USE.NAMES = FALSE)
  before <- before[queues]
  if (!length(before)) {
    return(character())
  }
  if (!NROW(table) || !Sys.getpid() %in% table$pid) {
    return(NA_character_)
  }
  now <- Sys.time()
  live <- vapply(before, function(id) {
    as.character(job_status(records[[id]], table, paths, now)) %in% c("queued", "starting", "running", "stopping")
  }, NA, USE.NAMES = FALSE)
  before[live]
}

# The runner of a change job: checks the queue (job_queue_ahead()) every
# `poll` s, and appends "Waiting for <ids> to end." to its StartLog each time
# the jobs it waits for change. Its turn comes when two checks in a row find
# nothing ahead: a check that misreads a live job as ended would let two
# changes run at once (two installs in one library), and the second check, a
# poll later, guards against a misread of one check. A queue it cannot read
# (NA) is checked again, and nothing runs on it. A stop that was asked
# (StopRequested) ends the wait, and nothing runs. On its turn it spawns
# `rave` (job_spawn_rave()) with the job's words and profile, and records
# Pid, Started and Log in one write, so the job reads as running from then
# on.
job_run_command <- function(job, record, script, paths = rave_paths(), poll = 1) {
  start_log <- state_field(record, "StartLog")
  said <- NULL
  clear <- 0L
  repeat {
    ahead <- job_queue_ahead(job, paths)
    if (nzchar(state_field(job_read(job, paths), "StopRequested"))) {
      return(invisible(FALSE))
    }
    if (anyNA(ahead)) {
      clear <- 0L
    } else if (!length(ahead)) {
      clear <- clear + 1L
      if (clear >= 2L) {
        break
      }
    } else {
      clear <- 0L
      if (is.null(said) || !setequal(ahead, said)) {
        line <- sprintf("Waiting for %s to end.", paste(ahead, collapse = ", "))
        cat(line, "\n", sep = "", file = if (nzchar(start_log)) start_log else "", append = TRUE)
        said <- ahead
      }
    }
    Sys.sleep(poll)
  }
  log <- file.path(job_dir(job, paths), "output.log")
  command <- job_spawn_rave(script, job_words(job, paths), log, state_field(record, "Profile"))
  job_update(job, c(Pid = as.character(command$get_pid()), Started = iso_time(), Log = log), paths)
  invisible(TRUE)
}

# Spawns `<script> --log <log> --profile=<profile> <words>` and returns its
# processx process. bin/rave's --log keeps its own process (the pid a job
# records) until it has written the log's footer, and the log's path holds
# the job id, so the job's command line names the job. Not tied to this R
# (cleanup = FALSE), and with an invisible console on Windows, as
# job_spawn_runner() has it; `env` adds variables to this R's.
job_spawn_rave <- function(script, words, log, profile, env = character()) {
  processx <- asNamespace("processx")
  rave <- rave_program(script)
  keep_output_private()
  processx$process$new(
    rave$command, c(rave$args, "--log", log, paste0("--profile=", profile), words),
    stdin = NULL, stdout = NULL, stderr = NULL, cleanup = FALSE, env = c("current", env),
    windows_hide_window = TRUE, windows_detached_process = FALSE
  )
}
