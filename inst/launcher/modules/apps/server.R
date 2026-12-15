# Apps: the active profile's RAVE sessions, newest first, each with Open,
# Start, Stop, Delete and Log, and New session. The work is done by
# R/sessions.R and R/supervisor.R; this file is the page.

# The port choice (random, or a port given), as last saved
apps_controls_ui <- function(ns, ctx = launcher_context()) {
  settings <- launcher_settings(ctx)
  port <- suppressWarnings(as.integer(settings[["Port"]]))
  shiny::div(
    class = "d-flex align-items-center gap-2 flex-wrap",
    shiny::radioButtons(
      ns("port_mode"), NULL, inline = TRUE,
      choices = c("Random port" = "random", "Port" = "fixed"),
      selected = if (identical(settings[["PortMode"]], "fixed")) "fixed" else "random"
    ),
    shiny::numericInput(ns("port"), NULL, value = port, min = 1024, max = 65535, width = "7rem"),
    shiny::actionButton(ns("new_session"), "New session", icon = shiny::icon("plus"), class = "btn-primary btn-sm")
  )
}

apps_notice_ui <- function(notice) {
  if (is.null(notice)) {
    return(NULL)
  }
  shiny::div(class = sprintf("alert alert-%s py-2", notice$type), role = "alert", notice$text)
}

# A row's button; launcher.js sends list(action, id, nonce) to `input`
apps_button <- function(label, action, id, input, class = "btn-outline-secondary", confirm = NULL) {
  shiny::tags$button(
    type = "button", class = paste("btn btn-sm", class), label,
    `data-launcher-action` = action, `data-launcher-id` = id, `data-launcher-input` = input,
    `data-launcher-confirm` = confirm
  )
}

apps_sessions_ui <- function(sessions, input) {
  problems <- attr(sessions, "problems")
  if (length(problems)) {
    return(shiny::div(
      class = "alert alert-warning", role = "alert",
      shiny::p("The active profile has problems, so its sessions cannot be listed:"),
      shiny::tags$ul(lapply(problems, shiny::tags$li))
    ))
  }
  if (!nrow(sessions)) {
    return(shiny::p(class = "text-muted", "No sessions yet. New session makes one and starts it."))
  }
  rows <- lapply(seq_len(nrow(sessions)), function(i) {
    id <- sessions$id[[i]]
    status <- sessions$status[[i]]
    created <- sessions$created[[i]]
    when <- if (is.na(created)) "" else sprintf(
      "%d %s %s", as.integer(format(created, "%d")), month.abb[as.integer(format(created, "%m"))],
      format(created, "%H:%M")
    )
    shown <- switch(
      status,
      running = sprintf("running on %s", sessions$port[[i]]),
      status
    )
    badge <- switch(status, running = "success", starting = "info", failed = "danger", "secondary")
    buttons <- switch(
      status,
      running = list(
        apps_button("Open", "open", id, input, "btn-outline-primary"),
        apps_button("Stop", "stop", id, input)
      ),
      starting = list(apps_button("Stop", "stop", id, input)),
      list(
        apps_button("Start", "start", id, input, "btn-outline-primary"),
        apps_button("Delete", "delete", id, input, "btn-outline-danger", confirm = "Delete?")
      )
    )
    shiny::tags$tr(
      shiny::tags$td(when),
      shiny::tags$td(class = "launcher-session-id", id),
      shiny::tags$td(shiny::span(class = paste("badge", paste0("text-bg-", badge)), shown)),
      shiny::tags$td(class = "text-end", shiny::div(
        class = "btn-group", buttons, apps_button("Log", "log", id, input)
      ))
    )
  })
  shiny::tags$table(
    class = "table table-sm table-hover align-middle launcher-sessions",
    shiny::tags$thead(shiny::tags$tr(
      shiny::tags$th("Made"), shiny::tags$th("Session"), shiny::tags$th("Status"), shiny::tags$th()
    )),
    shiny::tags$tbody(rows)
  )
}

server <- function(input, output, session, ...) {
  ctx <- launcher_context()
  notice <- shiny::reactiveVal(NULL)

  polled <- shiny::reactivePoll(
    1000, session,
    checkFunc = function() apps_poll_key(ctx),
    valueFunc = function() apps_sessions(ctx)
  )
  # The table's listing changes only when the sessions do: the poll's key
  # changes every 5 s and with every job, and drawing the table again would
  # drop a click launcher.js waits on (Delete? needs a second one)
  sessions <- shiny::reactiveVal(NULL)
  shiny::observe({
    listed <- polled()
    if (!identical(listed, shiny::isolate(sessions()))) {
      sessions(listed)
    }
  })
  output$sessions <- shiny::renderUI({
    shiny::req(!is.null(sessions()))
    apps_sessions_ui(sessions(), session$ns("action"))
  })
  output$notice <- shiny::renderUI({
    apps_notice_ui(notice())
  })

  # What a start found out later (it runs, or it failed)
  message <- shiny::reactivePoll(
    1000, session,
    checkFunc = function() ctx$message$serial,
    valueFunc = function() ctx$message
  )
  shiny::observeEvent(message(), {
    notice(message()[c("type", "text")])
  }, ignoreInit = TRUE)

  # The port choice is kept for the next start of the launcher
  shiny::observeEvent(list(input$port_mode, input$port), {
    port <- suppressWarnings(as.integer(input$port))
    tryCatch(
      update_launcher_settings(
        ctx, PortMode = if (identical(input$port_mode, "fixed")) "fixed" else "random",
        Port = if (length(port) == 1 && !is.na(port)) port else ""
      ),
      error = function(e) notice(apps_notice("danger", conditionMessage(e)))
    )
  }, ignoreInit = TRUE)

  shiny::observeEvent(input$new_session, {
    notice(apps_try(apps_start_session(ctx, NULL, input$port_mode, input$port)))
  })

  shiny::observeEvent(input$action, {
    action <- input$action
    result <- apps_try(apps_action(ctx, action$action, action$id, input$port_mode, input$port))
    if (!is.null(result)) {
      notice(result)
    }
  })
}
