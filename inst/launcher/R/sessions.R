# RAVE sessions as Apps handles them: list, start, stop, delete, open in the
# browser, open the folder, show the log. A session is started by the
# supervisor (R/supervisor.R) as `rave --log <Session-ID>/console.log
# --profile <p> start --session <ID> --host <host> --port <n> --no-browser`;
# its record, `<logs>/Session-<ID>/server.dcf`, is written once its process
# carries the session marker (Status: starting) and again when its port
# answers (Status: running) or it fails. The record names the profile the
# session was started with (Profile): the session keeps it, and starts with
# it again. Apps lists the sessions of every profile to choose from.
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

# A folder as Apps compares them, with its links resolved, also when it does
# not exist yet
apps_folder <- function(path) {
  vapply(path, function(p) {
    if (is.na(p) || !nzchar(p)) NA_character_ else ravemanager:::resolve_missing_path(p)
  }, "", USE.NAMES = FALSE)
}

# The session folder of each of the profiles to choose from (`choices`,
# launcher_profile_choices()), NA for one whose folder cannot be worked out
# (the error is logged once)
apps_profile_roots <- function(ctx, choices) {
  vapply(choices$path, function(path) {
    tryCatch(apps_folder(apps_session_root(ctx, path)), error = function(e) {
      launcher_warn(ctx, sprintf("could not tell where %s keeps its sessions", path), e, key = "session-roots")
      NA_character_
    })
  }, "", USE.NAMES = FALSE)
}

# What the launcher recorded of the sessions it started (Session-*/server.dcf):
# a data.frame of id, profile (the profile it was started with) and root (the
# folder of its session folder, SessionPath), NA where the record has none
apps_session_records <- function(ctx) {
  files <- Sys.glob(file.path(ctx$paths$logs, "Session-*", "server.dcf"))
  ids <- paste0("session-", sub("^Session-", "", basename(dirname(files))))
  rows <- lapply(seq_along(files), function(i) {
    record <- ravemanager:::read_state_dcf(files[[i]])
    field <- function(name) {
      value <- if (name %in% names(record)) unname(record[[name]]) else NA_character_
      if (length(value) == 1 && !is.na(value) && nzchar(value)) value else NA_character_
    }
    path <- field("SessionPath")
    data.frame(
      id = ids[[i]], profile = field("Profile"), root = if (is.na(path)) NA_character_ else dirname(path),
      stringsAsFactors = FALSE
    )
  })
  out <- do.call(rbind, c(
    list(data.frame(id = character(), profile = character(), root = character(), stringsAsFactors = FALSE)),
    rows
  ))
  out[grepl(ravemanager:::session_id_pattern, out$id), , drop = FALSE]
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

# The sessions in the session folders of every profile to choose from, and
# in the folders of the sessions the launcher recorded (a profile deleted
# since leaves its sessions listed, so they can still be stopped), newest
# first (list_sessions_in_root()), with those a task is starting shown as
# "starting". A session of any build runs. Each row has `root`, the folder
# its session folder is in, and `profile`, the profile it was started with
# (its record's, or its start task's; NA when neither names one: a session
# made in Terminal, or by an older launcher), `profile_label`, how the page
# names it, and `job` and `job_user`, its job in jobs.dcf (apps_job_sync()).
apps_sessions <- function(ctx) {
  marker <- ctx$markers[["session"]]
  choices <- launcher_profile_choices(ctx)
  records <- apps_session_records(ctx)
  roots <- unique(c(apps_profile_roots(ctx, choices), apps_folder(records$root)))
  roots <- roots[!is.na(roots)]
  listed <- do.call(rbind, c(
    list(ravemanager:::list_sessions_in_root(character(), ctx$paths, marker)),
    lapply(roots, function(root) ravemanager:::list_sessions_in_root(root, ctx$paths, marker))
  ))
  listed <- listed[!duplicated(listed$id), , drop = FALSE]
  listed <- listed[order(listed$created, listed$id, decreasing = TRUE), , drop = FALSE]
  rownames(listed) <- NULL
  starting <- listed$id %in% session_task_ids(ctx$supervisor) & listed$status != "running"
  listed$status[starting] <- "starting"
  # A start under way listens where its task says: the record may still be
  # the last start's
  for (i in which(listed$id %in% session_task_ids(ctx$supervisor))) {
    task <- session_task_for(ctx$supervisor, listed$id[[i]])
    listed$host[[i]] <- task$host
    listed$port[[i]] <- task$port
  }
  listed$root <- dirname(listed$path)
  listed$profile <- vapply(listed$id, function(id) {
    recorded <- records$profile[records$id == id]
    if (length(recorded) && !is.na(recorded[[1]])) {
      return(recorded[[1]])
    }
    task <- session_task_for(ctx$supervisor, id)
    if (!is.null(task) && length(task$profile) == 1) task$profile else NA_character_
  }, "", USE.NAMES = FALSE)
  listed$profile_label <- vapply(listed$profile, function(path) {
    if (is.na(path)) "" else launcher_profile_label(path, choices)
  }, "", USE.NAMES = FALSE)
  listed <- apps_job_sync(ctx, listed)
  ctx$sessions_listed <- listed
  listed
}

# What the Apps list depends on; it is read again when this changes, and
# every 5 s for sessions started or ended elsewhere
apps_poll_key <- function(ctx) {
  list(
    ctx$serial, ctx$supervisor$serial, launcher_profiles_key(ctx),
    floor(as.numeric(Sys.time()) / 5)
  )
}

# Session `id` as Apps lists it (apps_sessions()), a list of its row's
# values; the sessions are listed again when the last listing does not have
# it. NULL when it is not there.
apps_session_row <- function(ctx, id) {
  find <- function(listed) {
    hit <- if (is.data.frame(listed)) which(listed$id == id) else integer()
    if (length(hit)) as.list(listed[hit[[1]], , drop = FALSE])
  }
  find(ctx$sessions_listed) %||% find(apps_sessions(ctx))
}

# The state of a session now (`row`, apps_session_row()), as session_status()
# gives it (a session of any build runs)
apps_session_status <- function(ctx, row) {
  ravemanager:::session_status(row$id, row$path, ctx$paths, ctx$markers[["session"]])
}

# The profiles the start dialog offers for session `id` (NULL: a new one),
# as list(choices, selected, fixed, note): `choices` are rows of
# launcher_profile_choices(), `selected` the one chosen first; `fixed` TRUE
# when the session starts with its own profile, the only choice; `note` says
# why a session that has a profile cannot start with it. Or list(notice =)
# when the session cannot start. A new session can start with any profile,
# the default one first. `rave start --session <ID>` looks for the session in
# the profile's session folder, so a session made in Terminal (or by an older
# launcher), or whose profile is gone, starts with a profile that keeps its
# sessions where it is.
apps_start_choices <- function(ctx, id = NULL) {
  choices <- launcher_profile_choices(ctx)
  first <- function(paths) {
    default <- which(vapply(paths, same_file, NA, b = launcher_default_profile(ctx), USE.NAMES = FALSE))
    if (length(default)) paths[[default[[1]]]] else if (length(paths)) paths[[1]] else NULL
  }
  if (is.null(id)) {
    return(list(choices = choices, selected = first(choices$path), fixed = FALSE))
  }
  row <- apps_session_row(ctx, id)
  if (is.null(row)) {
    return(list(notice = apps_notice("warning", sprintf("%s is not there any more.", id))))
  }
  roots <- apps_profile_roots(ctx, choices)
  here <- !is.na(roots) & roots == apps_folder(row$root)
  own <- row$profile
  if (!is.na(own)) {
    hit <- which(here & vapply(choices$path, same_file, NA, b = own, USE.NAMES = FALSE))
    if (length(hit)) {
      return(list(choices = choices[hit[[1]], , drop = FALSE], selected = choices$path[[hit[[1]]]], fixed = TRUE))
    }
  }
  choices <- choices[here, , drop = FALSE]
  if (!nrow(choices)) {
    return(list(notice = apps_notice("danger", sprintf(
      "No profile keeps its sessions in %s, so %s cannot start.", row$root, id
    ))))
  }
  note <- if (is.na(own)) {
    "Its profile was not recorded: choose one."
  } else {
    sprintf("Its profile, %s, is gone or keeps its sessions elsewhere now: choose another.", row$profile_label)
  }
  list(choices = choices, selected = first(choices$path), fixed = FALSE, note = note)
}

# Why `profile` cannot start session `row` (apps_session_row(); NULL for a
# new session), as a notice about the start dialog's field "profile", or
# NULL when it can: it is one of the profiles to choose from, has none of the
# problems `rave --profile` refuses a profile for, and, for a session there
# is, keeps its sessions where that session is
apps_profile_problem <- function(ctx, profile, row = NULL) {
  if (!is.character(profile) || length(profile) != 1 || is.na(profile) || !nzchar(profile)) {
    return(apps_field_notice("profile", "Choose a profile to start RAVE with."))
  }
  choices <- launcher_profile_choices(ctx)
  if (!any(vapply(choices$path, same_file, NA, b = profile, USE.NAMES = FALSE))) {
    return(apps_field_notice("profile", "That profile is not listed any more: choose another."))
  }
  label <- launcher_profile_label(profile, choices)
  problems <- ravemanager:::check_profile(profile, require_library = TRUE)
  if (length(problems)) {
    notice <- apps_field_notice("profile", sprintf(
      "%s has problems, so RAVE cannot start with it. Fix them on the Profile page:", label
    ))
    notice$items <- problems
    return(notice)
  }
  if (!is.null(row)) {
    root <- tryCatch(apps_folder(apps_session_root(ctx, profile)), error = function(e) NA_character_)
    if (!identical(root, apps_folder(row$root))) {
      return(apps_field_notice("profile", sprintf(
        "%s keeps its sessions in another folder, so it cannot start %s.", label, row$id
      )))
    }
  }
  NULL
}

# The profile `rave session stop` runs with for session `row`
# (apps_session_row()): its own, or else one that keeps its sessions where it
# is, the first that `rave --profile` takes; NULL, the command's own profile,
# when none does. `rave session stop` finds a session the launcher started by
# its record; the profile matters for the others.
apps_stop_profile <- function(ctx, row) {
  if (is.null(row)) {
    return(NULL)
  }
  choices <- launcher_profile_choices(ctx)
  roots <- apps_profile_roots(ctx, choices)
  here <- choices$path[!is.na(roots) & roots == apps_folder(row$root)]
  for (path in unique(c(if (!is.na(row$profile)) row$profile, here))) {
    if (file.exists(path) && !length(ravemanager:::check_profile(path, require_library = TRUE))) {
      return(path)
    }
  }
  NULL
}

# The hosts a session can listen on, named by what the start dialog shows:
# this Mac only, or every network interface, so that other computers can
# open it too. Either way the launcher reaches the session at 127.0.0.1
# (session_url_for()). A remote user's session listens instead on the one
# address of this Mac their user is bound to (apps_session_remote()), which
# the dialog shows and does not offer to change.
session_hosts <- c(
  "localhost (this Mac only)" = "127.0.0.1",
  "All network interfaces (0.0.0.0)" = "0.0.0.0"
)

# Whether `id` is one session id
apps_valid_id <- function(id) {
  is.character(id) && length(id) == 1 && !is.na(id) && grepl(ravemanager:::session_id_pattern, id)
}

# A notice about the start dialog's `field` ("profile", "host" or "port"):
# the dialog stays open and shows it
apps_field_notice <- function(field, text) {
  c(apps_notice("danger", text), list(field = field))
}

# The port to start a session on, from the start dialog: list(port =), or
# list(notice =) with the field "port". Empty, NA or 0 is a random free port
# on `host`; any other value must be a whole number from 1024 to 65535 that
# no program uses (nothing answers on it at `host`: session_probe_host()).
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
  if (ravemanager:::port_answers(port, host = ravemanager:::session_probe_host(host), timeout = 1)) {
    return(list(notice = apps_field_notice("port", sprintf(
      "Port %d is in use by another program. Choose another port, or leave it empty for a random free one.",
      port
    ))))
  }
  list(port = port)
}

# The address of a session that listens on `host` and `port`, as the launcher
# opens it and checks that it answers: 127.0.0.1 for every interface and
# localhost (session_probe_host()), the host itself otherwise, an IPv6 one in
# brackets
session_url_for <- function(host, port) {
  host <- ravemanager:::session_probe_host(host)
  if (grepl(":", host, fixed = TRUE)) {
    host <- sprintf("[%s]", host)
  }
  sprintf("http://%s:%d/", host, as.integer(port))
}

# The address the launcher opens a session at: its recorded `url`, or else
# its `port` on 127.0.0.1, where a session on every interface answers too
session_link <- function(url, port) {
  if (length(url) != 1 || is.na(url) || !nzchar(url)) sprintf("http://127.0.0.1:%d/", as.integer(port)) else url
}

# The address of a running session, from its apps_session_status()
session_url <- function(status) {
  session_link(attr(status, "url"), attr(status, "port"))
}

# Where a session listens, as its row shows it: "<host>:<port>" (an IPv6
# host in brackets), or "port <port>" when its host was not recorded; ""
# when its port is not known
session_address <- function(host, port) {
  if (length(port) != 1 || is.na(port)) {
    return("")
  }
  if (length(host) != 1 || is.na(host) || !nzchar(host)) {
    return(sprintf("port %d", as.integer(port)))
  }
  if (grepl(":", host, fixed = TRUE)) {
    host <- sprintf("[%s]", host)
  }
  sprintf("%s:%d", host, as.integer(port))
}

# Where the start dialog starts for session `id` (NULL: a new one), as
# list(host, port): the host and the port of its last start, so that it can
# listen where it did; localhost and no port (a random free one) for a new
# session, or what is not known. A host the dialog does not offer
# (session_hosts) or a port it refuses (choose_session_port()), from a start
# in Terminal, is not known. A remote user's session (apps_session_remote())
# has its user's address as the host, with `fixed` TRUE and `user`: it
# listens there only.
apps_start_address <- function(ctx, id = NULL) {
  address <- list(host = session_hosts[[1]], port = NULL)
  row <- if (!is.null(id)) apps_session_row(ctx, id)
  if (is.null(row)) {
    return(address)
  }
  remote <- apps_session_remote(ctx, row)
  if (!is.null(remote)) {
    address$host <- remote$address
    address$fixed <- TRUE
    address$user <- remote$user
  } else if (isTRUE(row$host %in% session_hosts)) {
    address$host <- row$host
  }
  port <- row$port
  if (length(port) == 1 && !is.na(port) && port >= 1024 && port <= 65535) {
    address$port <- as.integer(port)
  }
  address
}

# Start, from the start dialog: session `id` (NULL: a new one, made first)
# with `profile` (apps_profile_problem()), on `host` (one of session_hosts)
# and `port` (choose_session_port()). A session that runs just opens. A
# remote user's session (apps_session_remote()) keeps its user and listens on
# their address whatever `host` is, and cannot start when that is not an
# address of this Mac any more (ctx$addresses()). A notice about the
# profile, the host or the port has the field "profile", "host" or "port"
# (apps_field_notice()), and nothing was started.
apps_start_session <- function(ctx, id = NULL, port = NA, host = "127.0.0.1",
                               profile = launcher_default_profile(ctx)) {
  row <- NULL
  if (!is.null(id)) {
    if (id %in% session_task_ids(ctx$supervisor)) {
      return(apps_notice("info", sprintf("%s is starting.", id)))
    }
    row <- apps_session_row(ctx, id)
    if (is.null(row)) {
      return(apps_notice("warning", sprintf("%s is not there any more.", id)))
    }
    status <- apps_session_status(ctx, row)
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
  problem <- apps_profile_problem(ctx, profile, row)
  if (!is.null(problem)) {
    return(problem)
  }
  remote <- if (!is.null(row)) apps_session_remote(ctx, row)
  if (!is.null(remote)) {
    host <- remote$address
    if (!(host %in% ctx$addresses())) {
      return(apps_field_notice("host", sprintf(
        "%s is not an address of this Mac any more, and the session of %s listens there only.",
        host, remote$user
      )))
    }
  } else if (!is.character(host) || length(host) != 1 || !(host %in% session_hosts)) {
    return(apps_field_notice("host", "Choose where RAVE listens: this Mac only, or all network interfaces."))
  }
  chosen <- choose_session_port(port, host)
  if (!is.null(chosen$notice)) {
    return(chosen$notice)
  }
  start_session_task(ctx, id, chosen$port, profile, host, remote = remote)
  supervisor_tick(ctx$supervisor)
  if (is.null(id)) {
    apps_notice("info", "Making a new session and starting it.")
  } else {
    apps_notice("info", sprintf("Starting %s.", id))
  }
}

# Open in browser: the address of a session that runs
apps_browse_session <- function(ctx, id) {
  row <- apps_session_row(ctx, id)
  status <- if (!is.null(row)) apps_session_status(ctx, row)
  if (!identical(as.character(status), "running")) {
    return(apps_notice("warning", sprintf("%s is not running: start it first.", id)))
  }
  utils::browseURL(session_url(status))
  apps_notice("success", sprintf("Opened %s.", id))
}

# Open folder: the session's folder in Finder (the context's `open`)
apps_open_folder <- function(ctx, id) {
  row <- apps_session_row(ctx, id)
  if (is.null(row)) {
    return(apps_notice("warning", sprintf("%s is not there any more.", id)))
  }
  if (!dir.exists(row$path)) {
    return(apps_notice("warning", sprintf("The folder of %s is not there: %s", id, row$path)))
  }
  ctx$open(row$path)
  NULL
}

# Stop: `rave host job stop <job>` of the session's job (with
# apps_stop_profile()), or `--type=rave_session --session_id=<ID>` when it
# has none, which writes into launcher.log as every command does (the
# terminal panel shows it); with an older build's `rave`, which has no `rave
# host` (rave_has_host()), `rave session stop <ID>`. A session still starting
# has its start cancelled.
apps_stop_session <- function(ctx, id) {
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
  row <- apps_session_row(ctx, id)
  job <- if (!is.null(row) && length(row$job) == 1 && !is.na(row$job)) row$job
  args <- if (!rave_has_host(ctx)) {
    c("session", "stop", id)
  } else if (length(job)) {
    c("host", "job", "stop", job)
  } else {
    c("host", "job", "stop", "--type=rave_session", paste0("--session_id=", id))
  }
  run_rave(args, NULL, apps_stop_profile(ctx, row), ctx$supervisor)
  apps_notice("info", sprintf("Stopping %s.", id))
}

# Delete: a stopped (or failed) session's folder and its log folder, and
# then its job
apps_delete_session <- function(ctx, id) {
  if (id %in% session_task_ids(ctx$supervisor)) {
    return(apps_notice("warning", sprintf("%s is starting: stop it before you delete it.", id)))
  }
  row <- apps_session_row(ctx, id)
  if (is.null(row)) {
    return(apps_notice("warning", sprintf("%s is not there any more.", id)))
  }
  status <- as.character(apps_session_status(ctx, row))
  if (status %in% c("running", "starting")) {
    return(apps_notice("warning", sprintf("%s is %s: stop it before you delete it.", id, status)))
  }
  folders <- c(row$path, ravemanager:::session_log_dir(id, ctx$paths))
  unlink(folders, recursive = TRUE)
  ctx$serial <- ctx$serial + 1L
  left <- folders[dir.exists(folders)]
  if (length(left)) {
    return(apps_notice("danger", sprintf("Could not delete %s.", paste(left, collapse = " and "))))
  }
  tryCatch({
    job <- ravemanager:::jobs_for_session(ravemanager:::jobs_read(ctx$paths), id)
    if (!is.na(job)) {
      ravemanager:::jobs_drop(job, ctx$paths)
    }
  }, error = function(e) launcher_warn(ctx, sprintf("could not drop the job of %s", id), e))
  ravemanager:::append_launcher_log(sprintf("deleted %s", id), paths = ctx$paths)
  apps_notice("success", sprintf("Deleted %s.", id))
}

# The buttons of a session row, list(action = , id = ), all but Start, which
# asks for the profile, the host and the port first (the page's start dialog)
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
# on `host` (one of session_hosts, or the address of a remote user) and
# `port` with `profile`. Its job in jobs.dcf, `task$job_id` (apps_start_job();
# `task$job` is the supervisor's command run), is made first: for a new
# session, without the session, which it gets once `rave session new` has
# made it (jobs_claim()). A failure is the job's Error. `remote`, for a
# remote user's session, is list(job, user, address, client, by): its job is
# their job, and `by` is who starts it: the user through the RAVE server
# (also when `by` is left out), or "" for this Mac's user. Such a session
# opens no browser here. Its steps, one per tick:
# new -> new-wait (the id, from the file RAVE_SESSION_ID_FILE names) ->
# spawn -> marker (10 s for the session marker on the process; then
# server.dcf, Status: starting) -> port (180 s for the port to answer at
# `host`; then Status: running and the browser opens). A process that dies,
# or a wait that runs out, makes the session "failed" and shows its
# console.log in the terminal panel.
start_session_task <- function(ctx, id, port, profile, host = "127.0.0.1", remote = NULL) {
  task <- new.env(parent = emptyenv())
  task$type <- "session-start"
  task$id <- id
  task$host <- host
  task$port <- as.integer(port)
  task$profile <- profile
  task$remote <- remote
  task$state <- if (is.null(id)) "new" else "spawn"
  task$job_id <- apps_start_job(ctx, id, job = remote$job)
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
  apps_job_update(ctx, task$job_id, c(Error = why))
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

# Ends a start that has not written its record yet: its process group goes.
# A session whose process had started is recorded as stopped, so it keeps
# the profile it was started with. The job of a new session that was not
# made yet goes.
session_task_cancel <- function(ctx, task) {
  task$cancelled <- TRUE
  if (!is.null(task$job) && identical(task$job$status, "running")) {
    cancel_job(task$job, ctx$supervisor)
  }
  if (length(task$id) == 1 && !is.null(task$job) && identical(task$job$kind, "session")) {
    tryCatch(write_server_record(ctx, task, "stopped"), error = function(e) {
      launcher_warn(ctx, sprintf("could not record that %s stopped", task$id), e)
    })
  }
  if (!length(task$id) && length(task$job_id) == 1 && !is.na(task$job_id)) {
    tryCatch(ravemanager:::jobs_drop(task$job_id, ctx$paths), error = function(e) {
      launcher_warn(ctx, sprintf("could not drop %s", task$job_id), e)
    })
  }
  session_task_forget_id_file(task)
  ctx$supervisor$tasks[[task$key]] <- NULL
  ctx$supervisor$serial <- ctx$supervisor$serial + 1L
  invisible()
}

# What the start of `task` says once its session runs at `url`: where it
# runs, and for every interface the port other computers use (the session's
# row shows it too). A remote user's session says whose it is: "<user>
# started <job> (<id>) at <host>:<port>." when they started it through the
# RAVE server.
session_task_where <- function(task, url) {
  remote <- task$remote
  if (!is.null(remote)) {
    address <- session_address(task$host, task$port)
    by <- if (is.null(remote$by)) remote$user else remote$by
    if (nzchar(by)) {
      return(sprintf("%s started %s (%s) at %s.", by, remote$job, task$id, address))
    }
    return(sprintf("%s runs at %s for %s.", task$id, address, remote$user))
  }
  where <- sprintf("%s runs at %s.", task$id, url)
  if (identical(task$host, "0.0.0.0")) {
    where <- paste(where, sprintf("Other computers on the network can open it on port %d of this Mac.", task$port))
  }
  where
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
      if (length(task$job_id) == 1 && !is.na(task$job_id)) {
        tryCatch(ravemanager:::jobs_claim(task$job_id, id, ctx$paths), error = function(e) {
          launcher_warn(ctx, sprintf("could not give %s its session %s", task$job_id, id), e)
        })
      }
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
      probe <- ravemanager:::session_probe_host(task$host)
      if (alive && ravemanager:::port_answers(task$port, host = probe, timeout = 1)) {
        url <- session_url_for(task$host, task$port)
        write_server_record(ctx, task, "running", url = url)
        ravemanager:::append_launcher_log(sprintf("%s runs at %s", task$id, url), paths = ctx$paths)
        where <- session_task_where(task, url)
        warned <- session_task_warnings(ctx, task)
        if (nzchar(warned)) {
          launcher_message(ctx, "warning", paste(where, "RAVE warned:", warned))
        } else {
          launcher_message(ctx, "success", where)
        }
        ctx$serial <- ctx$serial + 1L
        # A remote user's session opens on their computer
        if (is.null(task$remote)) {
          utils::browseURL(url)
        }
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
