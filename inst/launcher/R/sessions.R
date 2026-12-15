# RAVE sessions as Apps handles them: list, start, stop, delete, open in the
# browser, open the folder, show the log. A session is started by the
# supervisor (R/supervisor.R) as `rave --log <Session-ID>/console.log
# --profile <p> start --session <ID> --host <host> --port <n> --no-browser`;
# its record, `<logs>/Session-<ID>/server.dcf`, is written once its process
# carries the session marker (Status: starting) and again when its port
# answers (Status: running) or it fails.
#
# The functions that act return a notice for the page, list(type, text),
# with type one of "info", "success", "warning" and "danger"; or NULL when
# what they did shows by itself (a log in the terminal panel, a folder in
# Finder).

apps_notice <- function(type, text) {
  list(type = type, text = text)
}

# The notice `expr` gives, or its error as a notice: an error in an observer
# would end the page's session
apps_try <- function(expr) {
  tryCatch(expr, error = function(e) apps_notice("danger", conditionMessage(e)))
}

# The folder that holds the profile's sessions
apps_session_root <- function(ctx, profile) {
  as.character(ravemanager:::session_root_for_profile(profile, ctx$user))
}

# The ids of the sessions a start task is working on
session_task_ids <- function(sup) {
  ids <- vapply(sup$tasks, function(task) {
    if (identical(task$type, "session-start") && length(task$id) == 1) task$id else NA_character_
  }, "")
  unname(ids[!is.na(ids)])
}

# The start task of session `id`, or NULL
session_task_for <- function(sup, id) {
  for (task in sup$tasks) {
    if (identical(task$type, "session-start") && identical(task$id, id)) {
      return(task)
    }
  }
  NULL
}

session_console_log <- function(ctx, id) {
  file.path(ravemanager:::session_log_dir(id, ctx$paths), "console.log")
}

# The active profile's sessions, newest first (list_launcher_sessions()), with
# those a task is starting shown as "starting". A session of any build runs.
apps_sessions <- function(ctx) {
  profile <- launcher_profile_path(ctx)
  listed <- ravemanager:::list_launcher_sessions(
    profile, ctx$paths, marker = ctx$markers[["session"]], user = ctx$user
  )
  starting <- listed$id %in% session_task_ids(ctx$supervisor) & listed$status != "running"
  listed$status[starting] <- "starting"
  ctx$sessions_listed <- listed
  listed
}

# What the Apps list depends on; it is read again when this changes, and
# every 5 s for sessions started or ended elsewhere
apps_poll_key <- function(ctx) {
  list(
    ctx$serial, ctx$supervisor$serial, launcher_profile_path(ctx),
    floor(as.numeric(Sys.time()) / 5)
  )
}

# The state of one session of `profile` now, as session_status() gives it (a
# session of any build runs)
session_state <- function(ctx, id, profile) {
  path <- file.path(apps_session_root(ctx, profile), id)
  ravemanager:::session_status(id, path, ctx$paths, ctx$markers[["session"]])
}

# The hosts a session can listen on, named by what the start dialog shows:
# this Mac only, or every network interface, so that other computers can
# open it too. Either way the launcher reaches the session at 127.0.0.1,
# where it checks that it answers and opens it; a session on one address of
# the network only would never look like it runs, so there is no such choice.
session_hosts <- c(
  "localhost (this Mac only)" = "127.0.0.1",
  "All network interfaces (0.0.0.0)" = "0.0.0.0"
)

# Whether `id` is one session id
apps_valid_id <- function(id) {
  is.character(id) && length(id) == 1 && !is.na(id) && grepl(ravemanager:::session_id_pattern, id)
}

# A notice about the start dialog's `field` ("host" or "port"): the dialog
# stays open and shows it
apps_field_notice <- function(field, text) {
  c(apps_notice("danger", text), list(field = field))
}

# The port to start a session on, from the start dialog: list(port =), or
# list(notice =) with the field "port". Empty, NA or 0 is a random free port
# on `host`; any other value must be a whole number from 1024 to 65535 that
# no program uses.
choose_session_port <- function(port, host = "127.0.0.1") {
  value <- suppressWarnings(as.numeric(port))
  given <- is.character(port) && length(port) == 1 && !is.na(port) && nzchar(trimws(port))
  if (!length(value) || (length(value) == 1 && is.na(value) && !given) ||
      identical(value, 0)) {
    return(list(port = httpuv::randomPort(host = host)))
  }
  if (length(value) != 1 || is.na(value) || value != round(value) || value < 1024 || value > 65535) {
    return(list(notice = apps_field_notice(
      "port", "The port must be a number from 1024 to 65535, or empty (or 0) for a random free one."
    )))
  }
  port <- as.integer(value)
  owner <- ravemanager:::port_owner(port)
  if (!is.null(owner)) {
    return(list(notice = apps_field_notice("port", sprintf(
      "Port %d is in use by %s (process %s). Choose another port, or leave it empty for a random free one.",
      port, owner[["command"]], owner[["pid"]]
    ))))
  }
  if (ravemanager:::port_answers(port, timeout = 1)) {
    return(list(notice = apps_field_notice("port", sprintf(
      "Port %d is in use by another program. Choose another port, or leave it empty for a random free one.",
      port
    ))))
  }
  list(port = port)
}

# The address of a running session, from its session_state()
session_url <- function(status) {
  url <- attr(status, "url")
  if (is.na(url)) sprintf("http://127.0.0.1:%d/", attr(status, "port")) else url
}

# Start, from the start dialog: session `id` (NULL: a new one, made first) on
# `host` (one of session_hosts) and `port` (choose_session_port()). A session
# that runs just opens. A notice about the host or the port has the field
# "host" or "port" (apps_field_notice()), and nothing was started.
apps_start_session <- function(ctx, id = NULL, port = NA, host = "127.0.0.1") {
  profile <- launcher_profile_path(ctx)
  if (!length(profile) || !nzchar(profile) || !file.exists(profile)) {
    # Without a build there is usually no profile either: say what is missing
    return(apps_notice("danger", if (rave_found(ctx$rave)) {
      "There is no profile to start RAVE with: choose one first."
    } else {
      rave_not_found_text
    }))
  }
  if (!is.null(id)) {
    if (id %in% session_task_ids(ctx$supervisor)) {
      return(apps_notice("info", sprintf("%s is starting.", id)))
    }
    status <- session_state(ctx, id, profile)
    if (identical(as.character(status), "running")) {
      utils::browseURL(session_url(status))
      return(apps_notice("success", sprintf("Opened %s.", id)))
    }
    if (identical(as.character(status), "starting")) {
      return(apps_notice("info", sprintf("%s is starting.", id)))
    }
  }
  if (!rave_found(ctx$rave)) {
    return(apps_notice("danger", rave_not_found_text))
  }
  if (!is.character(host) || length(host) != 1 || !(host %in% session_hosts)) {
    return(apps_field_notice("host", "Choose where RAVE listens: this Mac only, or all network interfaces."))
  }
  chosen <- choose_session_port(port, host)
  if (!is.null(chosen$notice)) {
    return(chosen$notice)
  }
  start_session_task(ctx, id, chosen$port, profile, host)
  supervisor_tick(ctx$supervisor)
  if (is.null(id)) {
    apps_notice("info", "Making a new session and starting it.")
  } else {
    apps_notice("info", sprintf("Starting %s.", id))
  }
}

# Open in browser: the address of a session that runs
apps_browse_session <- function(ctx, id) {
  status <- session_state(ctx, id, launcher_profile_path(ctx))
  if (!identical(as.character(status), "running")) {
    return(apps_notice("warning", sprintf("%s is not running: start it first.", id)))
  }
  utils::browseURL(session_url(status))
  apps_notice("success", sprintf("Opened %s.", id))
}

# Open folder: the session's folder in Finder (the context's `open`)
apps_open_folder <- function(ctx, id) {
  path <- file.path(apps_session_root(ctx, launcher_profile_path(ctx)), id)
  if (!dir.exists(path)) {
    return(apps_notice("warning", sprintf("The folder of %s is not there: %s", id, path)))
  }
  ctx$open(path)
  NULL
}

# Stop: `rave session stop <ID>`, which writes into launcher.log as every
# command does (the terminal panel shows it). A session still starting has
# its start cancelled.
apps_stop_session <- function(ctx, id) {
  profile <- launcher_profile_path(ctx)
  task <- session_task_for(ctx$supervisor, id)
  if (!is.null(task) && !identical(task$state, "port")) {
    session_task_cancel(ctx, task)
    return(apps_notice("info", sprintf("Stopped starting %s.", id)))
  }
  if (!rave_found(ctx$rave)) {
    return(apps_notice("danger", rave_not_found_text))
  }
  if (!is.null(task)) {
    task$cancelled <- TRUE
  }
  run_rave(c("session", "stop", id), NULL, profile, ctx$supervisor)
  apps_notice("info", sprintf("Stopping %s.", id))
}

# Delete: a stopped (or failed) session's folder and its log folder
apps_delete_session <- function(ctx, id) {
  profile <- launcher_profile_path(ctx)
  if (id %in% session_task_ids(ctx$supervisor)) {
    return(apps_notice("warning", sprintf("%s is starting: stop it before you delete it.", id)))
  }
  status <- as.character(session_state(ctx, id, profile))
  if (status %in% c("running", "starting")) {
    return(apps_notice("warning", sprintf("%s is %s: stop it before you delete it.", id, status)))
  }
  folders <- c(
    file.path(apps_session_root(ctx, profile), id),
    ravemanager:::session_log_dir(id, ctx$paths)
  )
  unlink(folders, recursive = TRUE)
  ctx$serial <- ctx$serial + 1L
  left <- folders[dir.exists(folders)]
  if (length(left)) {
    return(apps_notice("danger", sprintf("Could not delete %s.", paste(left, collapse = " and "))))
  }
  ravemanager:::append_launcher_log(sprintf("deleted %s", id), paths = ctx$paths)
  apps_notice("success", sprintf("Deleted %s.", id))
}

# The buttons of a session row, list(action = , id = ), all but Start, which
# asks for the host and the port first (the page's start dialog)
apps_action <- function(ctx, action, id) {
  if (!apps_valid_id(id)) {
    return(apps_notice("danger", "That is not a RAVE session."))
  }
  if (!is.character(action) || length(action) != 1) {
    action <- ""
  }
  switch(
    action,
    browse = apps_browse_session(ctx, id),
    stop = apps_stop_session(ctx, id),
    delete = apps_delete_session(ctx, id),
    log = {
      terminal_show(ctx, session_console_log(ctx, id), open = TRUE)
      NULL
    },
    folder = apps_open_folder(ctx, id),
    apps_notice("danger", sprintf("Unknown action %s.", action))
  )
}

# ---- starting a session ----

# A task that starts session `id` (NULL: `rave session new` makes one first)
# on `host` (one of session_hosts) and `port` with `profile`. Its steps, one
# per tick:
# new -> new-wait (the id, from the file RAVE_SESSION_ID_FILE names) ->
# spawn -> marker (10 s for the session marker on the process; then
# server.dcf, Status: starting) -> port (180 s for the port to answer; then
# Status: running and the browser opens). A process that dies, or a wait
# that runs out, makes the session "failed" and shows its console.log in the
# terminal panel.
start_session_task <- function(ctx, id, port, profile, host = "127.0.0.1") {
  task <- new.env(parent = emptyenv())
  task$type <- "session-start"
  task$id <- id
  task$host <- host
  task$port <- as.integer(port)
  task$profile <- profile
  task$state <- if (is.null(id)) "new" else "spawn"
  task$cancelled <- FALSE
  task$step <- function() session_task_step(ctx, task)
  add_task(ctx$supervisor, task)
}

# The warnings of a session's start, from Session-<ID>/warnings.txt, as one
# line of text for a notice: "" when the file is missing or empty, and cut to
# 300 characters, with "(see warnings.txt)" at the end, when it is longer
session_warning_text <- function(path) {
  lines <- tryCatch(
    suppressWarnings(readLines(path, warn = FALSE)), error = function(e) character()
  )
  lines <- trimws(gsub("[[:space:]]+", " ", lines))
  text <- paste(lines[nzchar(lines)], collapse = " ")
  if (nchar(text) > 300L) {
    text <- paste0(trimws(substr(text, 1L, 270L)), " ... (see warnings.txt)")
  }
  text
}

# The warnings of the start of `task`'s session, "" for none
session_task_warnings <- function(ctx, task) {
  session_warning_text(file.path(ravemanager:::session_log_dir(task$id, ctx$paths), "warnings.txt"))
}

# The id `rave session new` wrote to `path`, the file RAVE_SESSION_ID_FILE
# named (its last line that is an id), or NA. The id is not read from the
# command's log: launcher.log is shared, and another command's lines can come
# after.
new_session_id <- function(path) {
  # A missing file (the command failed early) is no id, and no warning
  lines <- tryCatch(suppressWarnings(readLines(path, warn = FALSE)), error = function(e) character())
  ids <- trimws(lines)
  ids <- ids[grepl(ravemanager:::session_id_pattern, ids)]
  if (length(ids)) ids[[length(ids)]] else NA_character_
}

# Deletes the file a `session new` of `task` was to write its id to
session_task_forget_id_file <- function(task) {
  if (length(task$id_file) == 1 && !is.na(task$id_file)) {
    unlink(task$id_file)
  }
  task$id_file <- NULL
  invisible()
}

# Writes the session's record, server.dcf, from what the task knows
write_server_record <- function(ctx, task, status, url = NULL, exit_status = NULL) {
  job <- task$job
  fields <- c(
    SessionId = task$id, Status = status, Pid = job$pid, Host = task$host, Port = task$port,
    URL = url, Started = ravemanager:::iso_time(job$started),
    Build = ctx$record[["BuildId"]], RVersion = ctx$record[["RVersion"]],
    Updated = ctx$record[["Updated"]], Profile = task$profile,
    Command = job$command, SessionPath = task$session_path,
    ExitStatus = exit_status
  )
  if (!identical(status, "starting") && !identical(status, "running")) {
    fields[["Finished"]] <- ravemanager:::iso_time()
  }
  ravemanager:::write_state_dcf(
    file.path(ravemanager:::session_log_dir(task$id, ctx$paths), "server.dcf"), fields
  )
}

session_task_fail <- function(ctx, task, why) {
  job <- task$job
  if (!is.null(job) && identical(job$kind, "session")) {
    exit_status <- if (!is.na(job$exit_status)) job$exit_status
    write_server_record(ctx, task, "failed", exit_status = exit_status)
    terminal_show(ctx, session_console_log(ctx, task$id), open = TRUE)
  } else if (!is.null(job)) {
    terminal_show(ctx, job$log, open = TRUE)
  }
  what <- if (length(task$id)) task$id else "a new session"
  ravemanager:::append_launcher_log(sprintf("%s failed: %s", what, why), "WARN", ctx$paths)
  # The page shows one notice at a time: the warnings go with the failure
  warned <- if (length(task$id)) session_task_warnings(ctx, task) else ""
  launcher_message(ctx, "danger", paste0(
    sprintf("RAVE could not start %s: %s.", what, why),
    if (nzchar(warned)) paste0(" It warned: ", warned)
  ))
  ctx$serial <- ctx$serial + 1L
  TRUE
}

# Ends a start that has not written its record yet: its process group goes
session_task_cancel <- function(ctx, task) {
  task$cancelled <- TRUE
  if (!is.null(task$job) && identical(task$job$status, "running")) {
    cancel_job(task$job, ctx$supervisor)
  }
  session_task_forget_id_file(task)
  ctx$supervisor$tasks[[task$key]] <- NULL
  ctx$supervisor$serial <- ctx$supervisor$serial + 1L
  invisible()
}

session_task_step <- function(ctx, task) {
  sup <- ctx$supervisor
  if (isTRUE(task$cancelled)) {
    return(TRUE)
  }
  job <- task$job
  alive <- !is.null(job) && identical(job$status, "running") && job$process$is_alive()
  switch(
    task$state,
    new = {
      # The id comes back in a file of the launcher's own (an empty file
      # until then), not from the log the command shares with others
      task$id_file <- tempfile("session-id-", tmpdir = tempdir(check = TRUE))
      file.create(task$id_file, showWarnings = FALSE)
      task$job <- run_rave(
        c("session", "new"), NULL, task$profile, sup, show = FALSE,
        env = c(RAVE_SESSION_ID_FILE = task$id_file)
      )
      task$state <- "new-wait"
      FALSE
    },
    "new-wait" = {
      if (alive) {
        return(FALSE)
      }
      if (identical(job$status, "running")) {
        # ended since the supervisor last looked
        return(FALSE)
      }
      id <- new_session_id(task$id_file)
      session_task_forget_id_file(task)
      if (!identical(job$exit_status, 0L) || is.na(id)) {
        return(session_task_fail(ctx, task, sprintf(
          "rave session new ended with exit status %s and no session id", job$exit_status
        )))
      }
      task$id <- id
      task$state <- "spawn"
      session_task_step(ctx, task)
    },
    spawn = {
      task$session_path <- file.path(apps_session_root(ctx, task$profile), task$id)
      log_dir <- ravemanager:::session_log_dir(task$id, ctx$paths)
      dir.create(log_dir, recursive = TRUE, showWarnings = FALSE)
      args <- c("start", "--session", task$id, "--host", task$host, "--port", task$port, "--no-browser")
      # `rave start` adds the warnings it gives to this file (RAVE_WARNING_FILE);
      # each start begins with it empty
      warnings <- file.path(log_dir, "warnings.txt")
      file.create(warnings, showWarnings = FALSE)
      task$job <- run_rave(
        args, file.path(log_dir, "console.log"), task$profile, sup,
        kind = "session", show = FALSE, env = c(RAVE_WARNING_FILE = warnings)
      )
      task$deadline <- Sys.time() + 10
      task$state <- "marker"
      FALSE
    },
    marker = {
      if (alive && ravemanager:::process_has_marker(job$pid, ctx$markers[["start"]])) {
        write_server_record(ctx, task, "starting")
        task$deadline <- Sys.time() + 180
        task$state <- "port"
        return(FALSE)
      }
      if (!alive && !identical(job$status, "running")) {
        return(session_task_fail(ctx, task, sprintf(
          "its process ended (exit status %s)", job$exit_status
        )))
      }
      if (Sys.time() > task$deadline) {
        cancel_job(job, sup)
        return(session_task_fail(ctx, task, "its process did not start RAVE within 10 s"))
      }
      FALSE
    },
    port = {
      if (alive && ravemanager:::port_answers(task$port, timeout = 1)) {
        url <- sprintf("http://127.0.0.1:%d/", task$port)
        write_server_record(ctx, task, "running", url = url)
        ravemanager:::append_launcher_log(sprintf("%s runs at %s", task$id, url), paths = ctx$paths)
        # The page shows no ports: other computers need this one
        where <- sprintf("%s runs at %s.", task$id, url)
        if (identical(task$host, "0.0.0.0")) {
          where <- paste(where, sprintf("Other computers on the network can open it on port %d of this Mac.", task$port))
        }
        warned <- session_task_warnings(ctx, task)
        if (nzchar(warned)) {
          launcher_message(ctx, "warning", paste(where, "RAVE warned:", warned))
        } else {
          launcher_message(ctx, "success", where)
        }
        ctx$serial <- ctx$serial + 1L
        utils::browseURL(url)
        return(TRUE)
      }
      if (!alive && !identical(job$status, "running")) {
        return(session_task_fail(ctx, task, sprintf(
          "its process ended (exit status %s)", job$exit_status
        )))
      }
      if (Sys.time() > task$deadline) {
        cancel_job(job, sup)
        return(session_task_fail(ctx, task, sprintf("port %d did not answer within 180 s", task$port)))
      }
      FALSE
    },
    TRUE
  )
}
