# The launcher's supervisor: every piece of work runs as a `rave` child
# process, `<build>/bin/rave --log <log> [--profile <p>] <args>`, which writes
# its own output to its log: a session to Session-<ID>/console.log, every
# other command to the launcher's one log, Launcher/launcher.log, each between
# its `# command:` header and `# finished` footer; launcher.log is rotated
# (past 10 MB) only before a job starts while no other job writes into it,
# so a command's output, its footer and its finished line stay together.
# processx starts each child in a process group of its own and leaves it
# running when the launcher ends (`cleanup = FALSE`), so a launcher that stops
# or crashes never takes a command or a session with it. Nothing is read from
# a child's output pipes: there are none.
#
# - Jobs: one child each, of kind "command" (Stop, `session new`), "change"
#   (installs and updates: one at a time, in a queue) or "session" (a running
#   RAVE). Sessions and commands run in parallel.
# - Tasks: steps that wait for something (a session start, the restart after
#   an install), advanced a little at each tick.
# supervisor_tick() collects the children that ended, starts the next change
# and steps the tasks; launcher_start_ticking() adds it to the launcher's
# poll (R/poll.R), which calls it once a second.
# When the launcher ends by an interrupt, launcher_cancel_downloads() stops
# the downloads (templates, subjects, snippets); installs and updates go on.

`%||%` <- function(x, y) if (is.null(x)) y else x

# What an action that needs `rave` says when the launcher has no build (it
# was started from an R that is not a RAVE build's)
rave_not_found_text <- "RAVE's rave command was not found."

rave_found <- function(rave) {
  length(rave) == 1 && !is.na(rave) && nzchar(rave) && file.exists(rave)
}

# Whether the build's `rave` (ctx$rave) takes `rave host`: a bin/rave that
# runs ravemanager:::host_command() does. An older build's has no `rave host`
# (`rave update` brings a newer launcher, not a newer bin/rave), so Stop and
# the age limit then stop a session with `rave session stop <id>`, as before
# jobs. The script is read again when it changes.
rave_has_host <- function(ctx) {
  rave <- ctx$rave
  if (!rave_found(rave)) {
    return(FALSE)
  }
  info <- file.info(rave)
  key <- paste(rave, info$size, as.numeric(info$mtime))
  if (!identical(ctx$rave_host$key, key)) {
    text <- tryCatch(readLines(rave, warn = FALSE), error = function(e) character())
    ctx$rave_host <- list(key = key, value = any(grepl("ravemanager:::host_command(", text, fixed = TRUE)))
  }
  isTRUE(ctx$rave_host$value)
}

# A supervisor for the `rave` command `rave` that logs to the launcher's
# folders `paths` (launcher_paths()). `on_start(job)` is called when a job
# that is shown (`show`) starts, so the terminal panel can follow it.
new_supervisor <- function(rave, paths, on_start = NULL) {
  sup <- new.env(parent = emptyenv())
  sup$rave <- rave
  sup$paths <- paths
  sup$on_start <- on_start
  sup$jobs <- list()
  sup$queue <- list()
  sup$tasks <- list()
  sup$counter <- 0L
  # Goes up whenever a job or task changes, so pages know when to look again
  sup$serial <- 0L
  sup$ticking <- FALSE
  sup
}

# The supervisor of the running launcher
launcher_supervisor <- function() {
  launcher_context()$supervisor
}

# Arguments as one line of text, quoted where a shell would need it
command_text <- function(args) {
  args <- as.character(args)
  plain <- grepl("^[A-Za-z0-9_./:=@%+,-]+$", args)
  args[!plain] <- shQuote(args[!plain])
  paste(args, collapse = " ")
}

supervisor_log <- function(sup, text, level = "INFO") {
  tryCatch(
    ravemanager:::append_launcher_log(text, level = level, paths = sup$paths),
    error = function(e) NULL
  )
  invisible()
}

new_job <- function(sup, args, log, profile, kind, label, on_exit, show, env = NULL) {
  sup$counter <- sup$counter + 1L
  job <- new.env(parent = emptyenv())
  job$id <- sup$counter
  job$kind <- kind
  job$args <- as.character(args)
  job$label <- label %||% command_text(c("rave", args))
  job$log <- log
  job$profile <- if (length(profile) == 1 && !is.na(profile) && nzchar(profile)) profile else NULL
  job$status <- "new"
  job$pid <- NA_integer_
  job$exit_status <- NA_integer_
  job$started <- NULL
  job$finished <- NULL
  job$kill_at <- NULL
  job$on_exit <- on_exit
  job$show <- isTRUE(show)
  job$env <- env
  job
}

# Starts a job's child; a child that cannot be started (or no `rave`) fails
# the job, and its log says why. A job without a log of its own writes into
# the launcher's log, launcher.log.
start_job <- function(sup, job) {
  if (is.null(job$log) || is.na(job$log)) {
    job$log <- sup$paths$launcher_log
  }
  dir.create(dirname(job$log), recursive = TRUE, showWarnings = FALSE)
  # launcher.log past 10 MB is rotated here, while no other job of this
  # launcher writes into it: never in the middle of one's output
  if (!launcher_log_in_use(sup)) {
    tryCatch(ravemanager:::rotate_log(sup$paths$launcher_log), error = function(e) FALSE)
  }
  argv <- c("--log", job$log, if (length(job$profile)) c("--profile", job$profile), job$args)
  job$command <- command_text(c(sup$rave, argv))
  sup$jobs[[as.character(job$id)]] <- job
  sup$serial <- sup$serial + 1L
  process <- if (!rave_found(sup$rave)) {
    simpleError(rave_not_found_text)
  } else {
    tryCatch(
      processx::process$new(
        sup$rave, argv, stdin = NULL, stdout = NULL, stderr = NULL,
        # The launcher's own environment, and the variables the job adds
        env = if (length(job$env)) c("current", job$env),
        cleanup = FALSE, cleanup_tree = FALSE
      ),
      error = function(e) e
    )
  }
  job$started <- Sys.time()
  if (inherits(process, "error")) {
    job$status <- "failed"
    job$finished <- job$started
    supervisor_log(sup, sprintf("cannot start %s: %s", job$label, conditionMessage(process)), "ERROR")
    # launcher.log has just said why; a session's console.log says it too
    if (!identical(job$log, sup$paths$launcher_log)) {
      tryCatch(
        cat(conditionMessage(process), "\n", sep = "", file = job$log, append = TRUE),
        error = function(e) NULL
      )
    }
    finish_job(sup, job)
    return(invisible(job))
  }
  job$process <- process
  job$pid <- process$get_pid()
  job$status <- "running"
  supervisor_log(sup, sprintf(
    "started %s (pid %d%s, log %s)", job$label, job$pid,
    if (length(job$profile)) paste0(", profile ", job$profile) else "", job$log
  ))
  if (job$show && is.function(sup$on_start)) {
    tryCatch(sup$on_start(job), error = function(e) {
      supervisor_log(sup, sprintf("could not show %s in the terminal panel: %s",
                                  job$label, conditionMessage(e)), "WARN")
    })
  }
  invisible(job)
}

# Whether a job that writes into launcher.log runs. A session writes its own
# console.log, so one that runs does not count.
launcher_log_in_use <- function(sup) {
  any(vapply(sup$jobs, function(job) {
    identical(job$status, "running") && identical(job$log, sup$paths$launcher_log)
  }, TRUE))
}

# Calls the job's on_exit(job) once it has ended; an error there is logged
finish_job <- function(sup, job) {
  if (is.function(job$on_exit)) {
    tryCatch(job$on_exit(job), error = function(e) {
      supervisor_log(sup, sprintf("the follow-up to %s failed: %s", job$label, conditionMessage(e)), "WARN")
    })
  }
}

# Starts `<rave> --log <log> [--profile <profile>] <args>` now and returns the
# job, an environment with id, kind, args, label, log, pid, command, status
# ("running", then "done" or "failed"), exit_status, started and finished.
# `log` NULL is the launcher's log, Launcher/launcher.log, which every
# command but a session's writes into. `on_exit(job)` is called once the
# child has ended. `env` is a named character vector of environment variables
# the child gets besides the launcher's own (a session start gets
# RAVE_WARNING_FILE, `session new` RAVE_SESSION_ID_FILE).
run_rave <- function(args, log = NULL, profile = NULL, sup = launcher_supervisor(),
                     kind = "command", label = NULL, on_exit = NULL, show = TRUE, env = NULL) {
  job <- new_job(sup, args, log, profile, kind, label, on_exit, show, env)
  start_job(sup, job)
}

# Runs `rave <args>` as run_rave() does, with RAVE_RESULT_FILE naming a file
# of its own, where `rave host` and `rave remote` write their outcome (Status
# "ok" or "error", Message, and fields such as Key). Once the command has
# ended, `on_result(result)` gets that record as a named list, and the file
# goes. For a command that wrote none (it could not start, was stopped, or is
# an older build's), Status comes from its exit status, and Message says
# where its output is. Returns the job.
run_rave_result <- function(ctx, args, on_result, profile = NULL, label = NULL) {
  file <- tempfile("rave-result-", fileext = ".dcf")
  run_rave(args, NULL, profile, ctx$supervisor, label = label, env = c(RAVE_RESULT_FILE = file),
           on_exit = function(job) {
             fields <- ravemanager:::read_state_dcf(file)
             unlink(file)
             if (!("Status" %in% names(fields))) {
               ok <- identical(job$exit_status, 0L)
               why <- if (!rave_found(ctx$rave)) rave_not_found_text else "It failed: the terminal panel shows why."
               fields <- c(Status = if (ok) "ok" else "error", Message = if (ok) "" else why)
             }
             on_result(as.list(fields))
           })
}

# A command's outcome (run_rave_result()) as a notice for the page: its
# Message, or what its exit status says
command_result_notice <- function(result) {
  message <- result$Message %||% ""
  if (identical(result$Status, "ok")) {
    apps_notice("success", if (nzchar(message)) message else "Done: the terminal panel shows its output.")
  } else {
    apps_notice("danger", if (nzchar(message)) message else "It failed: the terminal panel shows why.")
  }
}

# The commands a page runs (run_rave_result()), whose outcomes it shows:
# `run(args, done, profile)` starts one, and `deliver()`, which the page's
# poll calls, hands each outcome that came in since to its `done(result)`,
# in the page's session. `done` shows the outcome (command_result_notice())
# unless given; `show(notice)` is the page's toast, which also gets an error
# of a `done`.
page_commands <- function(ctx, show) {
  ended <- new.env(parent = emptyenv())
  ended$items <- list()
  run <- function(args, done = function(result) show(command_result_notice(result)), profile = NULL) {
    run_rave_result(ctx, args, profile = profile, on_result = function(result) {
      ended$items[[length(ended$items) + 1L]] <- list(result = result, done = done)
    })
    invisible()
  }
  deliver <- function() {
    items <- ended$items
    ended$items <- list()
    for (item in items) {
      show(apps_try({
        item$done(item$result)
        NULL
      }))
    }
    invisible()
  }
  list(run = run, deliver = deliver)
}

# Puts a change (an install, an update: anything that changes the build or
# shared files) in the queue and returns its job. Changes run one at a time,
# in order, and write into launcher.log as every command does.
queue_change <- function(args, profile = NULL, sup = launcher_supervisor(), label = NULL,
                         on_exit = NULL, show = TRUE) {
  job <- new_job(sup, args, NULL, profile, "change", label, on_exit, show)
  job$status <- "queued"
  sup$queue <- c(sup$queue, list(job))
  sup$serial <- sup$serial + 1L
  supervisor_log(sup, sprintf("queued %s", job$label))
  job
}

# What runs and waits, for the page: `running` (commands and changes, not
# sessions), `queued` (changes waiting) and `jobs`, a data.frame of every job
# the supervisor still remembers, newest first
queue_status <- function(sup = launcher_supervisor()) {
  jobs <- c(sup$jobs, sup$queue)
  pick <- function(name, value) vapply(jobs, function(job) {
    x <- job[[name]]
    if (length(x) == 1 && !is.na(x)) as.character(x) else value
  }, "")
  table <- data.frame(
    id = as.integer(pick("id", NA_character_)), kind = pick("kind", ""),
    label = pick("label", ""), status = pick("status", ""),
    pid = as.integer(pick("pid", NA_character_)), log = pick("log", ""),
    stringsAsFactors = FALSE
  )
  table <- table[order(-table$id), , drop = FALSE]
  rownames(table) <- NULL
  list(
    running = sum(table$kind != "session" & table$status == "running"),
    queued = length(sup$queue),
    jobs = table
  )
}

# Sends `signal` to a job's process group (the child leads it), never to the
# `rave` wrapper's pid alone
signal_job <- function(job, signal = "TERM") {
  pid <- suppressWarnings(as.integer(job$pid))
  if (length(pid) != 1 || is.na(pid) || pid <= 1L) {
    return(invisible(FALSE))
  }
  status <- suppressWarnings(system2(
    "/bin/kill", c(paste0("-", signal), "--", paste0("-", pid)),
    stdout = FALSE, stderr = FALSE
  ))
  invisible(identical(as.integer(status), 0L))
}

# Stops a job: a queued one leaves the queue; a running one gets TERM (its
# process group), and KILL when it is still there `wait` seconds later
cancel_job <- function(job, sup = launcher_supervisor(), wait = 10) {
  if (identical(job$status, "queued")) {
    sup$queue <- Filter(function(other) !identical(other$id, job$id), sup$queue)
    job$status <- "cancelled"
    sup$serial <- sup$serial + 1L
    supervisor_log(sup, sprintf("cancelled %s before it started", job$label))
  } else if (identical(job$status, "running")) {
    signal_job(job, "TERM")
    job$kill_at <- Sys.time() + wait
    supervisor_log(sup, sprintf("stopping %s (pid %d)", job$label, job$pid))
  }
  invisible(job)
}

# The changes that only fetch content: `rave template ...`, `rave subject
# ...` and `rave snippets ...`, which the Configuration page queues. Installs
# and updates (`rave install ...`, `rave update`) are not among them.
download_commands <- c("template", "subject", "snippets")

is_download <- function(job) {
  identical(job$kind, "change") && length(job$args) > 0L && job$args[[1]] %in% download_commands
}

# What the launcher does when it ends by an interrupt (RAVE.app's SIGINT, or
# Ctrl+C on `rave launcher`): it cancels the downloads that run or wait
# (cancel_job()), waits up to `wait` seconds for the running ones to end, and
# sends KILL to the process group of each one still there, since no
# supervisor round comes once the launcher has ended. Installs and updates
# are left alone: one that runs finishes on its own (its child outlives the
# launcher), one that waits goes with the launcher. Commands and sessions go
# on too. A launcher that stops to be started again (ctx$exit_status 75)
# cancels nothing. Returns the jobs it cancelled.
launcher_cancel_downloads <- function(ctx, wait = 5) {
  if (identical(ctx$exit_status, 75L)) {
    return(invisible(list()))
  }
  sup <- ctx$supervisor
  jobs <- Filter(function(job) {
    is_download(job) && (identical(job$status, "queued") || identical(job$status, "running"))
  }, c(sup$queue, unname(sup$jobs)))
  running <- Filter(function(job) identical(job$status, "running"), jobs)
  for (job in jobs) {
    cancel_job(job, sup = sup, wait = wait)
  }
  alive <- function(job) isTRUE(tryCatch(job$process$is_alive(), error = function(e) FALSE))
  deadline <- Sys.time() + wait
  repeat {
    running <- Filter(alive, running)
    if (!length(running) || Sys.time() >= deadline) {
      break
    }
    Sys.sleep(0.1)
  }
  for (job in running) {
    signal_job(job, "KILL")
    supervisor_log(sup, sprintf("killed %s (pid %d): it was still running %s s after TERM",
                                job$label, job$pid, format(wait)), "WARN")
  }
  invisible(jobs)
}

# Records the children that ended
supervisor_collect <- function(sup) {
  for (job in sup$jobs) {
    if (!identical(job$status, "running")) {
      next
    }
    if (job$process$is_alive()) {
      if (!is.null(job$kill_at) && Sys.time() > job$kill_at) {
        signal_job(job, "KILL")
        job$kill_at <- NULL
      }
      next
    }
    status <- job$process$get_exit_status()
    job$exit_status <- if (length(status) == 1) as.integer(status) else NA_integer_
    job$finished <- Sys.time()
    job$status <- if (identical(job$exit_status, 0L)) "done" else "failed"
    sup$serial <- sup$serial + 1L
    seconds <- as.numeric(difftime(job$finished, job$started, units = "secs"))
    supervisor_log(
      sup,
      sprintf("finished %s (exit status %s, %.0f s)", job$label, job$exit_status, seconds),
      if (identical(job$status, "done")) "INFO" else "WARN"
    )
    finish_job(sup, job)
  }
  # Ended jobs are kept for the page, the newest 100
  ended <- names(sup$jobs)[!vapply(sup$jobs, function(job) identical(job$status, "running"), TRUE)]
  if (length(ended) > 100) {
    sup$jobs[utils::head(ended, length(ended) - 100)] <- NULL
  }
  invisible()
}

# Starts the next change when none runs
supervisor_next_change <- function(sup) {
  busy <- any(vapply(sup$jobs, function(job) {
    identical(job$kind, "change") && identical(job$status, "running")
  }, TRUE))
  if (!busy && length(sup$queue)) {
    job <- sup$queue[[1]]
    sup$queue <- sup$queue[-1]
    start_job(sup, job)
  }
  invisible()
}

# Adds a task: an environment whose `step()` does what can be done now and
# returns TRUE when the task is over
add_task <- function(sup, task) {
  sup$task_counter <- (sup$task_counter %||% 0L) + 1L
  task$key <- paste0("task-", sup$task_counter)
  sup$tasks[[task$key]] <- task
  sup$serial <- sup$serial + 1L
  invisible(task)
}

# One round of the supervisor: collect ended children, start the next change,
# step every task. A failing step is logged and ends its task; nothing stops
# the next round.
supervisor_tick <- function(sup = launcher_supervisor()) {
  if (isTRUE(sup$ticking)) {
    return(invisible(FALSE))
  }
  sup$ticking <- TRUE
  on.exit(sup$ticking <- FALSE, add = TRUE)
  guard <- function(expr, what) {
    tryCatch(expr, error = function(e) {
      supervisor_log(sup, sprintf("%s: %s", what, conditionMessage(e)), "ERROR")
      NULL
    })
  }
  guard(supervisor_collect(sup), "supervisor")
  guard(supervisor_next_change(sup), "supervisor")
  for (key in names(sup$tasks)) {
    task <- sup$tasks[[key]]
    if (is.null(task)) {
      next
    }
    done <- guard(task$step(), paste("task", key))
    if (is.null(done) || isTRUE(done)) {
      sup$tasks[[key]] <- NULL
      sup$serial <- sup$serial + 1L
    }
  }
  invisible(TRUE)
}

# ---- installs and updates ----

# Queues a change that replaces packages every account shares (`rave install
# r-/py-/pip-<name>`, `rave update`, into the build's library or Python for
# RAVE) with `profile`, by default the default profile, and returns its job.
# When it ends, whatever its exit status, the launcher restarts (exit status
# 75: packages it has loaded may have been replaced), once no other command
# or change runs or waits (restart_when_idle()). A profile's own library and
# Python are not the launcher's: their changes are queued with queue_change().
queue_package_change <- function(ctx, args, profile = launcher_default_profile(ctx)) {
  queue_change(args, profile = profile, sup = ctx$supervisor, on_exit = function(job) {
    restart_when_idle(ctx, job$label)
  })
}

# Adds the task that restarts the launcher (launcher_restart()) at the first
# tick with no command or change running and none queued; sessions do not
# count, they run on their own. There is one such task at a time: a second
# install that ends before the restart joins it. Returns the task.
restart_when_idle <- function(ctx, after) {
  sup <- ctx$supervisor
  for (task in sup$tasks) {
    if (identical(task$type, "restart")) {
      return(invisible(task))
    }
  }
  task <- new.env(parent = emptyenv())
  task$type <- "restart"
  task$after <- after
  task$step <- function() {
    status <- queue_status(sup)
    if (status$running > 0L || status$queued > 0L) {
      return(FALSE)
    }
    supervisor_log(sup, sprintf("restarting the launcher after %s", task$after))
    launcher_restart(ctx)
    TRUE
  }
  add_task(sup, task)
}

# Adds the supervisor's round, supervisor_tick(), and the age check of the
# sessions (jobs_age_poll(), R/jobs.R: at the first round, then every 10
# minutes) to the launcher's poll (ctx$poll, R/poll.R) and starts the poll: a
# round once a second while the launcher runs, in later's event loop, which
# shiny runs. Once ctx$stopping is TRUE (the launcher has ended), the next
# round ends the poll instead of running the supervisor's round, so no
# change that waits starts after the launcher has ended.
launcher_start_ticking <- function(ctx) {
  poll <- ctx$poll
  poll$add(function() {
    if (isTRUE(ctx$stopping)) {
      poll$stop()
    } else {
      supervisor_tick(ctx$supervisor)
    }
  }, key = "supervisor")
  poll$add(function() jobs_age_poll(ctx), key = "jobs-age")
  poll$start()
  invisible()
}
