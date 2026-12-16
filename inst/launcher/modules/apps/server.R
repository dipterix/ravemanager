# Apps: one card per kind of app. RAVE Sessions lists the sessions of every
# profile, newest first, with New session in its header. Each row has its id,
# the profile it was started with, its address (host and port: where it runs,
# a link that opens it, or where it ran last), its status and its operations
# as icons with tooltips: Start (Stop while it runs or starts), Open in
# browser, Log, Open folder and Delete. New session asks for the profile (the
# default one first), the host and the port (apps_start_dialog()); Start asks
# for the host and the port, those of the session's last start first, and
# starts with the session's own profile (or asks for one when it has none).
# What an action did, or why it did not, shows as a toast (launcher_toast()).
# The work is done by R/sessions.R and R/supervisor.R; this file is the page.

apps_ui <- function(ns) {
  shidashi::card(
    "RAVE Sessions",
    class = "ravedash-input-card",
    tools = shiny::actionButton(
      ns("new_session"), "New session", icon = shiny::icon("plus"), class = "btn-sm btn-primary"
    ),
    shiny::uiOutput(ns("sessions"))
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

# The dialog before a start: the profile (apps_start_profile_ui()), where
# RAVE listens (session_hosts) and the port (empty or 0 for a random free
# one), then Cancel and Start. The host and the port are first those of
# `address` (apps_start_address(): the session's last start; localhost and a
# random port for a new session), and can be changed. `id` NULL is a new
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
    shiny::selectInput(
      ns("start_host"), "Host", choices = session_hosts, selected = address$host, selectize = FALSE
    ),
    shiny::p(
      class = "small text-muted launcher-field-help",
      "With all network interfaces, other computers on the network can open the session too."
    ),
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

apps_status_badge <- function(status) {
  badge <- switch(status, running = "success", starting = "info", failed = "danger", "secondary")
  shiny::span(class = paste("badge", paste0("text-bg-", badge)), status)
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
      shiny::tags$td(class = "launcher-session-id", id),
      shiny::tags$td(class = "launcher-session-profile", apps_profile_cell(
        sessions$profile[[i]], sessions$profile_label[[i]]
      )),
      shiny::tags$td(class = "launcher-fit launcher-session-address", apps_address_cell(
        id, status, sessions$host[[i]], sessions$port[[i]], sessions$url[[i]], input
      )),
      shiny::tags$td(apps_status_badge(status)),
      shiny::tags$td(apps_session_buttons(id, status, input))
    )
  })
  shiny::tags$table(
    class = "table table-sm table-hover align-middle mb-0 launcher-sessions",
    shiny::tags$thead(shiny::tags$tr(
      shiny::tags$th("Session"),
      shiny::tags$th("Profile"),
      shiny::tags$th(class = "launcher-fit", "Address"),
      shiny::tags$th(class = "launcher-fit", "Status"),
      shiny::tags$th(class = "launcher-fit", "Operation")
    )),
    shiny::tags$tbody(rows)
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

  shiny::observeEvent(input$action, {
    action <- input$action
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
