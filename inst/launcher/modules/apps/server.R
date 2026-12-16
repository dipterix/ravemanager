# Apps: one card per kind of app. RAVE Sessions lists the sessions of every
# profile, newest first, with New session in its header. Each session is a
# job (jobs.dcf, R/jobs.R), and its row has the job's id, its type ("RAVE
# Session"), its metadata (the session's id), the profile it was started
# with, its address (host and port: where it runs, a link that opens it, or
# where it ran last), its status and its operations as icons with tooltips:
# Start (Stop while it runs or starts: `rave host job stop <job>`), Open in
# browser, Log, Open folder and Delete. New session asks for the profile (the
# default one first), the host and the port (apps_start_dialog()); Start asks
# for the host and the port, those of the session's last start first, and
# starts with the session's own profile (or asks for one when it has none).
# A remote user's session (started through the RAVE server) has a "remote"
# badge naming the user, and its host is their address, which Start shows
# and does not offer to change.
# Under it, a card for each user this account has on another RAVE server
# (Remote Connection's "Users on other RAVE servers"; R/remote-client.R asks
# each server every 5 s): the jobs that user sees there, with who started
# each, Start or Stop on their own (`rave remote ... job run|stop`), Open in
# browser, and New session in its header (`rave remote ... job run
# --no-wait`; the session opens in the browser here once it runs). A server
# that cannot be reached, or does not know the user, shows why instead.
# What an action did, or why it did not, shows as a toast (launcher_toast()).
# The work is done by R/sessions.R, R/remote-client.R and R/supervisor.R;
# this file is the page.

apps_ui <- function(ns) {
  shiny::tagList(
    shidashi::card(
      "RAVE Sessions",
      class = "ravedash-input-card",
      tools = shiny::actionButton(
        ns("new_session"), "New session", icon = shiny::icon("plus"), class = "btn-sm btn-primary"
      ),
      shiny::uiOutput(ns("sessions"))
    ),
    shiny::uiOutput(ns("remote_cards"))
  )
}

# The dialog's profile: the session's own (`profiles$fixed`), or a menu of
# `profiles$choices` with `profiles$selected` chosen (apps_start_choices())
apps_start_profile_ui <- function(ns, profiles) {
  if (isTRUE(profiles$fixed)) {
    return(shiny::div(
      class = "mb-3",
      shiny::tags$label(class = "form-label", "Profile"),
      shiny::div(class = "launcher-start-profile", title = profiles$selected, profiles$choices$label[[1]]),
      shiny::p(class = "small text-muted launcher-field-help mb-0", "The profile it was started with.")
    ))
  }
  shiny::tagList(
    shiny::selectInput(
      ns("start_profile"), "Profile", choices = launcher_profile_options(profiles$choices),
      selected = profiles$selected, selectize = FALSE, width = "100%"
    ),
    shiny::p(
      class = "small text-muted launcher-field-help",
      if (length(profiles$note)) profiles$note else "The session keeps this profile."
    )
  )
}

# The dialog's host: a menu of session_hosts with `address$host` chosen, or
# for a remote user's session (`address$fixed`) its host as text, with whose
# it is (`address$user`)
apps_start_host_ui <- function(ns, address) {
  if (isTRUE(address$fixed)) {
    return(shiny::div(
      class = "mb-3",
      shiny::tags$label(class = "form-label", "Host"),
      shiny::div(class = "launcher-start-host", address$host),
      shiny::p(
        class = "small text-muted launcher-field-help mb-0",
        sprintf("A session of %s: it listens on the address of this Mac that %s reaches the RAVE server at.",
                address$user, address$user)
      )
    ))
  }
  shiny::tagList(
    shiny::selectInput(
      ns("start_host"), "Host", choices = session_hosts, selected = address$host, selectize = FALSE
    ),
    shiny::p(
      class = "small text-muted launcher-field-help",
      "With all network interfaces, other computers on the network can open the session too."
    )
  )
}

# The dialog before a start: the profile (apps_start_profile_ui()), where
# RAVE listens (session_hosts) and the port (empty or 0 for a random free
# one), then Cancel and Start. The host and the port are first those of
# `address` (apps_start_address(): the session's last start; localhost and a
# random port for a new session), and can be changed; a remote user's
# session (`address$fixed`) shows its host as text. `id` NULL is a new
# session. A profile, host or port refused shows as a toast, and the dialog
# stays as it is.
apps_start_dialog <- function(ns, id = NULL, profiles = apps_start_choices(launcher_context(), id),
                              address = apps_start_address(launcher_context(), id)) {
  port_input <- shiny::numericInput(
    ns("start_port"), "Port", value = address$port, min = 0, max = 65535, step = 1
  )
  port_input <- htmltools::tagQuery(port_input)$find("input")$addAttrs(placeholder = "random")$allTags()
  port_help <- "Leave it empty, or 0, for a random free port; otherwise a number from 1024 to 65535."
  if (length(address$port)) {
    port_help <- paste("Its last start used this port.", port_help)
  }
  shiny::modalDialog(
    title = if (is.null(id)) "New RAVE session" else paste("Start", id),
    easyClose = TRUE,
    apps_start_profile_ui(ns, profiles),
    apps_start_host_ui(ns, address),
    port_input,
    shiny::p(class = "small text-muted launcher-field-help mb-0", port_help),
    footer = shiny::tagList(
      shiny::modalButton("Cancel"),
      shiny::actionButton(ns("start_confirm"), "Start", class = "btn-primary")
    )
  )
}

# A row's operations, in this order whatever its status, so they line up:
# Start (Stop while the session runs or starts), Open in browser (while it
# runs), Log, Open folder and Delete (when it is stopped or failed; a second
# click within 4 s deletes). The ones that do not apply now are faded.
apps_session_buttons <- function(id, status, input) {
  running <- identical(status, "running")
  busy <- status %in% c("running", "starting")
  shiny::div(
    class = "launcher-icon-buttons",
    if (busy) {
      icon_button("stop", "Stop", "stop", id, input, class = "launcher-icon-stop")
    } else {
      icon_button("play", "Start", "start", id, input, class = "launcher-icon-start")
    },
    icon_button(
      "arrow-up-right-from-square", if (running) "Open in browser" else "Open in browser (once it runs)",
      "browse", id, input, class = "launcher-icon-browse", disabled = !running
    ),
    icon_button("file-lines", "Show log", "log", id, input),
    icon_button("folder-open", "Open folder in Finder", "folder", id, input),
    icon_button(
      "trash-can", if (busy) "Delete (stop it first)" else "Delete", "delete", id, input,
      class = "launcher-icon-delete", disabled = busy, confirm = "Delete?"
    )
  )
}

# "remote", with the user as its tooltip, for a session a remote user started
# through the RAVE server (`user`, the job's User); nothing for this Mac's
# user's own
apps_remote_badge <- function(user) {
  if (length(user) != 1 || is.na(user) || !nzchar(user)) {
    return(NULL)
  }
  shiny::span(class = "badge text-bg-light launcher-remote", title = user, "remote")
}

# A session's profile in its row: its name, with its file as the tooltip;
# "unknown" when it was not recorded (a session made in Terminal, or by an
# older launcher)
apps_profile_cell <- function(path, label) {
  if (is.na(path)) {
    return(shiny::span(class = "text-muted", title = "Not recorded: made in Terminal, or by an older launcher", "unknown"))
  }
  shiny::span(title = path, label)
}

# A session's address in its row (session_address()): while it runs, a link
# that opens it as Open in browser does (the same action, sent to `input`;
# the page does not follow the link itself); otherwise the address its start
# listens on, or its last start listened on, in grey; "-" when it is not
# known (a session that has not started from the launcher, and is not
# running)
apps_address_cell <- function(id, status, host, port, url, input) {
  address <- session_address(host, port)
  if (!nzchar(address)) {
    return(shiny::span(class = "text-muted", title = "Not known: not started from the launcher, and not running", "-"))
  }
  if (identical(status, "running")) {
    return(shiny::tags$a(
      href = session_link(url, port), title = "Open in browser", `data-launcher-tooltip` = NA,
      `data-launcher-action` = "browse", `data-launcher-id` = id, `data-launcher-input` = input,
      address
    ))
  }
  tip <- if (identical(status, "starting")) {
    "Starting here: a link once it runs"
  } else {
    "Where its last start listened: it is not running"
  }
  shiny::span(class = "text-muted", title = tip, address)
}

apps_sessions_ui <- function(sessions, input) {
  if (!nrow(sessions)) {
    return(shiny::p(class = "text-muted my-1", "No sessions yet. New session makes one and starts it."))
  }
  rows <- lapply(seq_len(nrow(sessions)), function(i) {
    id <- sessions$id[[i]]
    status <- sessions$status[[i]]
    shiny::tags$tr(
      shiny::tags$td(class = "launcher-job-id", apps_job_cell(sessions$job[[i]])),
      shiny::tags$td(class = "launcher-job-type", ravemanager:::job_types[["rave_session"]]),
      shiny::tags$td(class = "launcher-session-id", id),
      shiny::tags$td(class = "launcher-session-profile", apps_profile_cell(
        sessions$profile[[i]], sessions$profile_label[[i]]
      )),
      shiny::tags$td(class = "launcher-fit launcher-session-address", apps_address_cell(
        id, status, sessions$host[[i]], sessions$port[[i]], sessions$url[[i]], input
      )),
      shiny::tags$td(apps_status_badge(status), apps_remote_badge(sessions$job_user[[i]])),
      shiny::tags$td(apps_session_buttons(id, status, input))
    )
  })
  shiny::tags$table(
    class = "table table-sm table-hover align-middle mb-0 launcher-sessions",
    shiny::tags$thead(shiny::tags$tr(
      shiny::tags$th("Job ID"),
      shiny::tags$th("Type"),
      shiny::tags$th("Meta Data"),
      shiny::tags$th("Profile"),
      shiny::tags$th(class = "launcher-fit", "Address"),
      shiny::tags$th(class = "launcher-fit", "Status"),
      shiny::tags$th(class = "launcher-fit", "Operation")
    )),
    shiny::tags$tbody(rows)
  )
}

# ---- users on other RAVE servers ----

# A job's type as the pages name it ("RAVE Session"), or the type itself
apps_job_type <- function(type) {
  type <- remote_job_text(type)
  if (type %in% names(ravemanager:::job_types)) ravemanager:::job_types[[type]] else type
}

# A job's address on its server: while it runs, a link that opens it here
# (the action "remote-browse"); otherwise in grey, or "-" when not known
apps_remote_address <- function(id, job, input) {
  port <- suppressWarnings(as.integer(job$port))
  address <- session_address(remote_job_text(job$host), if (length(port) == 1) port else NA_integer_)
  if (!nzchar(address)) {
    return(shiny::span(class = "text-muted", "-"))
  }
  if (identical(remote_job_text(job$status), "running") && nzchar(remote_job_text(job$url))) {
    return(shiny::tags$a(
      href = remote_job_text(job$url), title = "Open in browser", `data-launcher-tooltip` = NA,
      `data-launcher-action` = "remote-browse", `data-launcher-id` = id, `data-launcher-input` = input,
      address
    ))
  }
  shiny::span(class = "text-muted", address)
}

# The jobs a user sees on their server (`card`, remote_client_cards()): who
# started each ("you" for this user), and Start or Stop (only on their own)
# and Open in browser
apps_remote_jobs_ui <- function(card, input) {
  if (!length(card$jobs)) {
    return(shiny::p(class = "text-muted my-1", "No sessions on this server yet. New session starts one there."))
  }
  rows <- lapply(card$jobs, function(job) {
    id <- paste0(card$id, "|", remote_job_text(job$id))
    status <- remote_job_text(job$status)
    own <- isTRUE(job$owner$you)
    owner <- if (own) "you" else remote_job_text(job$owner$user)
    running <- identical(status, "running")
    busy <- status %in% c("running", "starting")
    others <- sprintf("Only %s starts or stops it", owner)
    meta <- remote_job_text(job$meta)
    error <- remote_job_text(job$error)
    shiny::tags$tr(
      shiny::tags$td(class = "launcher-job-id", remote_job_text(job$id)),
      shiny::tags$td(class = "launcher-job-type", apps_job_type(job$type)),
      shiny::tags$td(class = "launcher-session-id", if (nzchar(meta)) meta else shiny::span(class = "text-muted", "-")),
      shiny::tags$td(owner),
      shiny::tags$td(class = "launcher-fit launcher-session-address", apps_remote_address(id, job, input)),
      shiny::tags$td(class = "launcher-fit", shiny::span(title = if (nzchar(error)) error, apps_status_badge(status))),
      shiny::tags$td(class = "launcher-fit", shiny::div(
        class = "launcher-icon-buttons",
        if (busy) {
          icon_button("stop", if (own) "Stop" else others, "remote-stop", id, input,
                      class = "launcher-icon-stop", disabled = !own)
        } else {
          icon_button("play", if (own) "Start" else others, "remote-start", id, input,
                      class = "launcher-icon-start", disabled = !own)
        },
        icon_button(
          "arrow-up-right-from-square", if (running) "Open in browser" else "Open in browser (once it runs)",
          "remote-browse", id, input, class = "launcher-icon-browse", disabled = !running
        )
      ))
    )
  })
  shiny::tags$table(
    class = "table table-sm table-hover align-middle mb-0 launcher-sessions",
    shiny::tags$thead(shiny::tags$tr(
      shiny::tags$th("Job ID"),
      shiny::tags$th("Type"),
      shiny::tags$th("Meta Data"),
      shiny::tags$th("Started by"),
      shiny::tags$th(class = "launcher-fit", "Address"),
      shiny::tags$th(class = "launcher-fit", "Status"),
      shiny::tags$th(class = "launcher-fit", "Operation")
    )),
    shiny::tags$tbody(rows)
  )
}

# A user's card: their jobs, or why the launcher cannot list them
apps_remote_card_ui <- function(card, input) {
  again <- "Add the user again on the Remote Connection page, with a new key from the server's user."
  body <- switch(
    card$state,
    ok = apps_remote_jobs_ui(card, input),
    unreachable = shiny::p(class = "text-danger my-1", paste("Not reachable:", card$error)),
    "unknown-user" = ,
    unverified = shiny::p(class = "text-danger my-1", paste(card$error, again)),
    error = shiny::p(class = "text-danger my-1", card$error),
    shiny::p(class = "text-muted my-1", "Asking the RAVE server...")
  )
  shidashi::card(
    sprintf("RAVE Sessions on %s (%s)", card$where, card$user),
    class = "ravedash-input-card",
    tools = page_button(
      shiny::tagList(shiny::icon("plus"), "New session"), "remote-new", card$id, input, class = "btn-primary"
    ),
    body
  )
}

# The dialog before New session on a user's card: the profile (their
# group's on that server, as text) and the port there (empty or 0 for a
# random free one), then Cancel and Start
apps_remote_dialog <- function(ns, card) {
  port_input <- shiny::numericInput(ns("remote_start_port"), "Port", value = NULL, min = 0, max = 65535, step = 1)
  port_input <- htmltools::tagQuery(port_input)$find("input")$addAttrs(placeholder = "random")$allTags()
  shiny::modalDialog(
    title = sprintf("Start RAVE on %s", card$where),
    easyClose = TRUE,
    shiny::div(
      class = "mb-3",
      shiny::tags$label(class = "form-label", "Profile"),
      shiny::div(class = "launcher-start-profile", card$profile),
      shiny::p(
        class = "small text-muted launcher-field-help mb-0",
        sprintf("The profile of the group of %s on that server.", card$user)
      )
    ),
    port_input,
    shiny::p(
      class = "small text-muted launcher-field-help mb-0",
      "A port of that server: leave it empty, or 0, for a random free one; otherwise a number from 1024 to 65535."
    ),
    footer = shiny::tagList(
      shiny::modalButton("Cancel"),
      shiny::actionButton(ns("remote_start_confirm"), "Start", class = "btn-primary")
    )
  )
}

server <- function(input, output, session, ...) {
  ctx <- launcher_context()
  ns <- session$ns
  # The last notice, which shows as a toast
  notice <- shiny::reactiveVal(NULL)
  show <- function(result) {
    if (!is.null(result)) {
      notice(result)
      launcher_toast(result, session)
    }
  }
  # What the start dialog is open for: list(id, fixed, selected), with `id`
  # NULL for a new session, `selected` the profile chosen first and `fixed`
  # TRUE when that is the session's own (apps_start_choices()); NULL when it
  # is closed
  pending <- shiny::reactiveVal(NULL)

  # At each round of the launcher's poll, the sessions are listed again when
  # the poll's key (apps_poll_key()) has changed, every 5 s and with every
  # job. The table's listing changes only when the sessions do: drawing the
  # table again would drop a click launcher.js waits on (Delete? needs a
  # second one).
  sessions <- shiny::reactiveVal(NULL)
  launcher_poll(ctx, session, local({
    seen <- NULL
    function() {
      key <- apps_poll_key(ctx)
      if (!identical(key, seen)) {
        listed <- apps_sessions(ctx)
        seen <<- key
        if (!identical(listed, shiny::isolate(sessions()))) {
          sessions(listed)
        }
      }
    }
  }), key = "apps")
  output$sessions <- shiny::renderUI({
    shiny::req(!is.null(sessions()))
    apps_sessions_ui(sessions(), ns("action"))
  })
  # What a start found out later (it runs, or it failed), at the round of the
  # launcher's poll after it; a message there already when the page opens is
  # not shown
  launcher_poll(ctx, session, local({
    seen <- ctx$message$serial
    function() {
      message <- ctx$message
      if (!is.null(message) && !identical(message$serial, seen)) {
        seen <<- message$serial
        show(message[c("type", "text")])
      }
    }
  }), key = "apps-message")

  open_start_dialog <- function(id) {
    profiles <- apps_start_choices(ctx, id)
    if (!is.null(profiles$notice)) {
      show(profiles$notice)
      return()
    }
    pending(list(id = id, fixed = isTRUE(profiles$fixed), selected = profiles$selected))
    shiny::showModal(apps_start_dialog(ns, id, profiles, apps_start_address(ctx, id)))
  }

  shiny::observeEvent(input$new_session, {
    show(apps_try({
      open_start_dialog(NULL)
      NULL
    }))
  })

  # The users this account has on other RAVE servers: a card each, from what
  # the launcher's client last heard (R/remote-client.R), drawn again only
  # when what it shows changes; the jobs started here open once they run,
  # and what the cards' commands gave shows at the next round
  commands <- page_commands(ctx, show)
  remote_cards <- shiny::reactiveVal(NULL)
  launcher_poll(ctx, session, function() {
    cards <- remote_client_cards(ctx, remote_client_poll(ctx))
    if (!identical(cards, shiny::isolate(remote_cards()))) {
      remote_cards(cards)
    }
    for (opened in remote_client_open(ctx)) {
      show(opened)
    }
    commands$deliver()
  }, key = "apps-remote")
  output$remote_cards <- shiny::renderUI({
    shiny::req(!is.null(remote_cards()))
    shiny::tagList(lapply(remote_cards(), apps_remote_card_ui, input = ns("action")))
  })
  # The card New session's dialog is open for (its id); NULL when closed
  remote_pending <- shiny::reactiveVal(NULL)

  remote_card <- function(id) {
    for (card in shiny::isolate(remote_cards()) %||% list()) {
      if (identical(card$id, id)) {
        return(card)
      }
    }
    NULL
  }

  # `rave remote ... job run [--port=<n>] --no-wait [<job>]` for the user of
  # `card`: the job it starts (or starts again) opens here once it runs
  remote_run <- function(card, port = NULL, job = NULL) {
    commands$run(
      c("remote", paste0("--addr=", card$where), "job", "run", remote_group_option(card$group),
        paste0("--user=", card$name), port, "--no-wait", job),
      done = function(result) {
        started <- remote_job_text(result$Job)
        ctx$remote$due[[card$key]] <- TRUE
        if (!identical(result$Status, "ok") || !nzchar(started)) {
          show(command_result_notice(result))
          return()
        }
        remote_client_expect(ctx, card$key, started, card$where)
        show(apps_notice("success", sprintf("%s is starting on %s; it opens here once it runs.", started, card$where)))
      }
    )
  }

  # The buttons of the cards: New session on a card ("<address>|<user>"),
  # and Start, Stop and Open in browser on a job ("<address>|<user>|<job>")
  remote_action <- function(action, id) {
    if (identical(action, "remote-new")) {
      card <- remote_card(id)
      if (is.null(card)) {
        return(apps_notice("danger", "That user is not saved here any more."))
      }
      remote_pending(card$id)
      shiny::showModal(apps_remote_dialog(ns, card))
      return(NULL)
    }
    at <- regexpr("[|][^|]*$", id)
    card <- if (at > 0) remote_card(substr(id, 1L, at - 1L))
    job <- if (!is.null(card)) remote_client_job(card, substring(id, at + 1L))
    if (is.null(job)) {
      return(apps_notice("danger", "That job is not listed any more."))
    }
    job_id <- remote_job_text(job$id)
    switch(
      action,
      "remote-browse" = {
        url <- remote_job_text(job$url)
        if (!identical(remote_job_text(job$status), "running") || !nzchar(url)) {
          return(apps_notice("info", sprintf("%s is not running: it opens once it runs.", job_id)))
        }
        utils::browseURL(url)
        NULL
      },
      "remote-stop" = ,
      "remote-start" = {
        if (!isTRUE(job$owner$you)) {
          return(apps_notice("warning", sprintf("Only %s starts or stops it.", remote_job_text(job$owner$user))))
        }
        if (identical(action, "remote-start")) {
          remote_run(card, job = job_id)
        } else {
          commands$run(
            c("remote", paste0("--addr=", card$where), "job", "stop", remote_group_option(card$group),
              paste0("--user=", card$name), job_id),
            done = function(result) {
              ctx$remote$due[[card$key]] <- TRUE
              show(command_result_notice(result))
            }
          )
        }
        NULL
      },
      apps_notice("danger", sprintf("Unknown action %s.", action))
    )
  }

  # Start in New session's dialog: a port that is not one keeps it open
  shiny::observeEvent(input$remote_start_confirm, {
    card <- remote_card(remote_pending() %||% "")
    if (is.null(card)) {
      remote_pending(NULL)
      shiny::removeModal()
      return()
    }
    port <- input$remote_start_port
    option <- NULL
    if (is.numeric(port) && length(port) == 1 && !is.na(port) && port != 0) {
      if (port != round(port) || port < 1024 || port > 65535) {
        show(apps_notice("danger", "The port must be a number from 1024 to 65535, or empty for a random free one."))
        return()
      }
      option <- sprintf("--port=%d", as.integer(port))
    }
    remote_pending(NULL)
    shiny::removeModal()
    show(apps_try({
      remote_run(card, port = option)
      NULL
    }))
  })

  shiny::observeEvent(input$action, {
    action <- input$action
    if (is.character(action$action) && length(action$action) == 1 && startsWith(action$action, "remote-")) {
      id <- if (is.character(action$id) && length(action$id) == 1 && !is.na(action$id)) action$id else ""
      show(apps_try(remote_action(action$action, id)))
      return()
    }
    if (identical(action$action, "start")) {
      if (apps_valid_id(action$id)) {
        show(apps_try({
          open_start_dialog(action$id)
          NULL
        }))
      } else {
        show(apps_notice("danger", "That is not a RAVE session."))
      }
      return()
    }
    show(apps_try(apps_action(ctx, action$action, action$id)))
  })

  # Start in the dialog: a profile, host or port refused keeps it open, as it
  # is, and shows why; anything else closes it. The profile is the session's
  # own, or the one chosen in the menu (the one chosen first, until the page
  # has sent the menu's value).
  shiny::observeEvent(input$start_confirm, {
    target <- pending()
    if (is.null(target)) {
      shiny::removeModal()
      return()
    }
    profile <- input_text(input$start_profile)
    if (target$fixed || !nzchar(profile)) {
      profile <- target$selected
    }
    result <- apps_try(apps_start_session(ctx, target$id, input$start_port, input$start_host, profile))
    if (length(result$field)) {
      show(result)
      return()
    }
    pending(NULL)
    shiny::removeModal()
    show(result)
  })
}
