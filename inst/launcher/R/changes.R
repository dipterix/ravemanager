# Installs and updates as the Configuration page starts them: what stops one
# (RAVE.app open in other accounts, RAVE sessions of this build running) and
# the dialog shown before one into the build's library or Python is queued;
# one into a profile's own waits only for this account's sessions. The `rave`
# command checks the same things again when it runs (warn_other_launchers,
# require_not_running, require_not_running_here).

# The processes, of any account, whose command line has `marker` (a fixed
# string such as "rave-pkg-start:<BuildId>"), as a data.frame of pid and user
# (the account, as `ps -o user=` gives it). `pgrep -f` reads `marker` as a
# pattern, so each process it finds is checked again for the marker itself.
# No process found is an empty data.frame; a `pgrep` that is not there or
# fails (an exit status other than 0, found, or 1, none found) is an error.
marker_processes <- function(marker, pgrep = "/usr/bin/pgrep") {
  none <- data.frame(pid = integer(), user = character(), stringsAsFactors = FALSE)
  if (!is.character(marker) || length(marker) != 1 || is.na(marker) || !nzchar(marker)) {
    return(none)
  }
  if (!file.exists(pgrep)) {
    stop(sprintf("%s is not there", pgrep), call. = FALSE)
  }
  out <- suppressWarnings(system2(pgrep, c("-f", shQuote(marker)), stdout = TRUE, stderr = TRUE))
  status <- attr(out, "status")
  if (length(status) && !(status %in% c(0L, 1L))) {
    stop(sprintf(
      "%s failed (exit status %s): %s", pgrep, status, paste(trimws(out), collapse = " ")
    ), call. = FALSE)
  }
  pids <- unique(suppressWarnings(as.integer(trimws(out))))
  pids <- pids[!is.na(pids)]
  pids <- pids[vapply(pids, function(pid) ravemanager:::process_has_marker(pid, marker), TRUE)]
  if (!length(pids)) {
    return(none)
  }
  users <- vapply(pids, function(pid) ravemanager:::ps_value(pid, "user"), "")
  keep <- !is.na(users)
  data.frame(pid = pids[keep], user = users[keep], stringsAsFactors = FALSE)
}

# The account the launcher runs as (`id -un`)
launcher_account <- function() {
  Sys.info()[["effective_user"]]
}

# Whether each of `users` (as ps shows them: a long name can be cut and end
# in "+") is the account `me`
same_account <- function(users, me = launcher_account()) {
  users <- as.character(users)
  cut <- endsWith(users, "+") & nchar(users) > 1L
  users == me | (cut & startsWith(me, substr(users, 1L, nchar(users) - 1L)))
}

# What stands in the way of an install or update now: `launchers`, the other
# accounts with this build's RAVE.app (its launcher) open, each named once,
# and `sessions`, the RAVE sessions of this build running in any account
# (pid and user). Without a build id nothing is looked up: the bare markers
# would match every build's processes. When the processes cannot be looked
# up, both are empty and `problem` says why (the error is logged once).
change_blockers <- function(ctx) {
  none <- list(
    launchers = character(),
    sessions = data.frame(pid = integer(), user = character(), stringsAsFactors = FALSE)
  )
  build_id <- ctx$record[["BuildId"]]
  if (!launcher_build_known(ctx$build) || length(build_id) != 1 || is.na(build_id) ||
      !nzchar(build_id)) {
    return(none)
  }
  tryCatch({
    launchers <- ctx$processes(ctx$markers[["launcher"]])
    sessions <- ctx$processes(ctx$markers[["start"]])
    others <- launchers$user[!same_account(launchers$user)]
    rownames(sessions) <- NULL
    list(launchers = unique(as.character(others)), sessions = sessions)
  }, error = function(e) {
    launcher_warn(ctx, "could not look for RAVE.app and RAVE sessions of this build", e, key = "blockers")
    none$problem <- conditionMessage(e)
    none
  })
}

# The pids of this build's RAVE sessions running in this account, which an
# install or update of a profile's own library or Python waits for: `rave`
# refuses while any runs (require_not_running_here), since a session may use
# the packages it would replace. Empty without a build id, as in
# change_blockers(); when the processes cannot be looked up, empty with the
# attribute `problem` (the error is logged once).
own_sessions_running <- function(ctx) {
  build_id <- ctx$record[["BuildId"]]
  if (!launcher_build_known(ctx$build) || length(build_id) != 1 || is.na(build_id) ||
      !nzchar(build_id)) {
    return(integer())
  }
  tryCatch({
    sessions <- ctx$processes(ctx$markers[["start"]])
    as.integer(sessions$pid[same_account(sessions$user)])
  }, error = function(e) {
    launcher_warn(ctx, "could not look for this account's RAVE sessions of this build", e, key = "own-sessions")
    structure(integer(), problem = conditionMessage(e))
  })
}

# What happens when an install or update ends. RAVE.app starts the launcher
# again when it stops with exit status 75 (launcher_restart()) and reloads
# its window; a launcher started in Terminal (`rave launcher`) or from R
# just stops, so the page in a web browser says to start it again. Each line
# shows in one place only (.rave-native-only, .rave-browser-only).
restart_note_ui <- function() {
  shiny::tagList(
    shiny::span(
      class = "rave-native-only",
      "When the command ends, the launcher restarts and this window reloads."
    ),
    shiny::span(class = "rave-browser-only", shiny::HTML(paste0(
      "When the command ends, the launcher stops so that it loads the new packages: ",
      "start it again (<code>rave launcher</code>)."
    )))
  )
}

# The dialog before an install or update: the command, the other accounts
# whose RAVE.app should close first, and the RAVE sessions that must stop
# (while any runs, Continue is disabled: `rave` would refuse). When they
# could not be looked up, it says so instead. `ns` gives the id of the
# Continue button, "change_continue".
change_dialog <- function(ns, command, blockers) {
  sessions <- blockers$sessions
  running <- is.data.frame(sessions) && nrow(sessions) > 0
  shiny::modalDialog(
    title = "Close RAVE.app in every account first",
    easyClose = FALSE,
    shiny::p("This command changes the packages of RAVE for every account on this Mac:"),
    shiny::tags$pre(class = "launcher-command", command),
    if (length(blockers$problem)) {
      shiny::div(
        class = "alert alert-warning", role = "alert",
        shiny::p(
          class = "mb-1",
          "Could not check whether RAVE.app is open in other accounts, or whether RAVE sessions of",
          " this build are running: ", blockers$problem
        ),
        shiny::p(
          class = "mb-0",
          "Make sure that RAVE.app is closed in every account and that RAVE sessions are stopped",
          " before you go on."
        )
      )
    } else if (length(blockers$launchers)) {
      shiny::tagList(
        shiny::p("RAVE.app is open in these accounts. Ask them to close it before you go on:"),
        shiny::tags$ul(lapply(blockers$launchers, shiny::tags$li))
      )
    } else {
      shiny::p("RAVE.app is not open in any other account.")
    },
    if (running) {
      shiny::div(
        class = "alert alert-danger", role = "alert",
        shiny::p(
          class = "mb-1",
          "RAVE is running. The install refuses to start until these sessions stop",
          " (Stop them in Apps, or ask their account to):"
        ),
        shiny::tags$ul(class = "mb-0", lapply(seq_len(nrow(sessions)), function(i) {
          shiny::tags$li(sprintf("%s: process %s", sessions$user[[i]], sessions$pid[[i]]))
        }))
      )
    },
    shiny::p(restart_note_ui()),
    footer = shiny::tagList(
      shiny::modalButton("Cancel"),
      shiny::actionButton(ns("change_continue"), "Continue", class = "btn-primary", disabled = running)
    )
  )
}

# The notice for an install refused because sessions run
change_sessions_text <- function(sessions) {
  sprintf(
    "RAVE is running (%s). The install refuses to start until these sessions stop.",
    paste(sprintf("%s: process %s", sessions$user, sessions$pid), collapse = ", ")
  )
}
