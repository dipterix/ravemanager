# Apps: one card per kind of app. RAVE Sessions lists the active profile's
# sessions, newest first, with New session in its header. Each row has its
# id, its status and its operations as icons with tooltips: Start (Stop while
# it runs or starts), Open in browser, Log, Open folder and Delete. New
# session and Start ask for the host and the port first (apps_start_dialog()).
# What an action did, or why it did not, shows as a toast (launcher_toast()).
# The work is done by R/sessions.R and R/supervisor.R; this file is the page.

apps_ui <- function(ns) {
  page_card(
    "RAVE Sessions",
    tools = shiny::actionButton(
      ns("new_session"), "New session", icon = shiny::icon("plus"), class = "btn-sm btn-primary"
    ),
    shiny::uiOutput(ns("sessions"))
  )
}

# The dialog before a start: where RAVE listens (session_hosts; localhost by
# default) and the port (empty or 0 for a random free one), then Cancel and
# Start. `id` NULL is a new session. A host or port refused shows as a toast,
# and the dialog stays as it is.
apps_start_dialog <- function(ns, id = NULL) {
  port_input <- shiny::numericInput(ns("start_port"), "Port", value = NULL, min = 0, max = 65535, step = 1)
  port_input <- htmltools::tagQuery(port_input)$find("input")$addAttrs(placeholder = "random")$allTags()
  shiny::modalDialog(
    title = if (is.null(id)) "New RAVE session" else paste("Start", id),
    easyClose = TRUE,
    shiny::selectInput(
      ns("start_host"), "Host", choices = session_hosts, selected = session_hosts[[1]], selectize = FALSE
    ),
    shiny::p(
      class = "small text-muted launcher-field-help",
      "With all network interfaces, other computers on the network can open the session too."
    ),
    port_input,
    shiny::p(
      class = "small text-muted launcher-field-help mb-0",
      "Leave it empty, or 0, for a random free port; otherwise a number from 1024 to 65535."
    ),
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

apps_sessions_ui <- function(sessions, input) {
  problems <- attr(sessions, "problems")
  if (length(problems)) {
    return(shiny::div(
      class = "text-danger small my-1",
      shiny::p(class = "mb-1", "The profile in use has problems, so its sessions cannot be listed:"),
      shiny::tags$ul(class = "mb-0", lapply(problems, shiny::tags$li))
    ))
  }
  if (!nrow(sessions)) {
    return(shiny::p(class = "text-muted my-1", "No sessions yet. New session makes one and starts it."))
  }
  rows <- lapply(seq_len(nrow(sessions)), function(i) {
    id <- sessions$id[[i]]
    status <- sessions$status[[i]]
    shiny::tags$tr(
      shiny::tags$td(class = "launcher-session-id", id),
      shiny::tags$td(apps_status_badge(status)),
      shiny::tags$td(apps_session_buttons(id, status, input))
    )
  })
  shiny::tags$table(
    class = "table table-sm table-hover align-middle mb-0 launcher-sessions",
    shiny::tags$thead(shiny::tags$tr(
      shiny::tags$th("Session"),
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
  # What the start dialog is open for: list(id = <id>), or list(id = NULL)
  # for a new session; NULL when it is closed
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
  # What a start found out later (it runs, or it failed)
  message <- shiny::reactivePoll(
    1000, session,
    checkFunc = function() ctx$message$serial,
    valueFunc = function() ctx$message
  )
  shiny::observeEvent(message(), {
    show(message()[c("type", "text")])
  }, ignoreInit = TRUE)

  open_start_dialog <- function(id) {
    pending(list(id = id))
    shiny::showModal(apps_start_dialog(ns, id))
  }

  shiny::observeEvent(input$new_session, {
    open_start_dialog(NULL)
  })

  shiny::observeEvent(input$action, {
    action <- input$action
    if (identical(action$action, "start")) {
      if (apps_valid_id(action$id)) {
        open_start_dialog(action$id)
      } else {
        show(apps_notice("danger", "That is not a RAVE session."))
      }
      return()
    }
    show(apps_try(apps_action(ctx, action$action, action$id)))
  })

  # Start in the dialog: a host or port refused keeps it open, as it is, and
  # shows why; anything else closes it
  shiny::observeEvent(input$start_confirm, {
    target <- pending()
    if (is.null(target)) {
      shiny::removeModal()
      return()
    }
    result <- apps_try(apps_start_session(ctx, target$id, input$start_port, input$start_host))
    if (length(result$field)) {
      show(result)
      return()
    }
    pending(NULL)
    shiny::removeModal()
    show(result)
  })
}
