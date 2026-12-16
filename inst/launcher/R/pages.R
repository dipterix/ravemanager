# Pieces the pages share: the notice, the buttons launcher.js handles (with a
# label or an icon), a command with Copy and a table. A page's sections are
# shidashi's cards (shidashi::card(), from the launcher's views/card.html).

# Shows a notice (list(type, text), apps_notice()) as one of shidashi's
# toasts, at the top right of the page; NULL shows nothing. `items`, a
# character vector, are listed under the text. A notice with `restart` TRUE
# (an install or update queued) adds what happens when the command ends
# (restart_note_ui()). An error stays until it is closed; the others go
# after 6 s. Returns the notice, invisibly.
launcher_toast <- function(notice, session = shiny::getDefaultReactiveDomain()) {
  if (is.null(notice) || is.null(session)) {
    return(invisible(notice))
  }
  type <- if (isTRUE(notice$type %in% c("success", "info", "warning", "danger"))) notice$type else "info"
  title <- c(success = "Done", info = "Note", warning = "Warning", danger = "Error")[[type]]
  text <- gsub("\n", "<br>", htmltools::htmlEscape(paste(notice$text, collapse = " ")), fixed = TRUE)
  body <- shiny::tagList(
    shiny::HTML(text),
    if (length(notice$items)) shiny::tags$ul(class = "mb-0 mt-1 ps-3", lapply(notice$items, shiny::tags$li)),
    if (isTRUE(notice$restart)) shiny::div(class = "mt-1", restart_note_ui())
  )
  shidashi::show_notification(
    as.character(body), title = title, type = type, class = paste0("text-bg-", type),
    autohide = type != "danger", delay = 6000, session = session
  )
  invisible(notice)
}

# The note a list that could not be read carries (its attribute "problem",
# R/content.R), as a line in its card; NULL when there is none
problem_note <- function(x) {
  note <- attr(x, "problem", exact = TRUE)
  if (length(note) == 1 && !is.na(note) && nzchar(note)) {
    shiny::p(class = "small text-danger mb-1", note)
  }
}

# A button whose click launcher.js sends as list(action, id, nonce) to the
# input `input`
page_button <- function(label, action, id, input, class = "btn-outline-secondary", disabled = FALSE) {
  shiny::tags$button(
    type = "button", class = paste("btn btn-sm", class), label,
    `data-launcher-action` = action, `data-launcher-id` = id, `data-launcher-input` = input,
    disabled = if (isTRUE(disabled)) NA
  )
}

# A button, shown only in RAVE.app's window, that asks the app for a file
# (`what` "file") or a folder ("folder"); the app answers with the path in
# the input `input` (launcher.js, window.raveNative)
choose_button <- function(label, what, input) {
  shiny::tags$button(
    type = "button", class = "btn btn-sm btn-outline-secondary rave-native-only",
    `data-launcher-choose` = what, `data-launcher-input` = input, label
  )
}

# The command an administrator runs, with Copy (the action "copy" with id
# `key`, sent to `input`), for a standard account
command_row_ui <- function(text, key, input) {
  shiny::div(
    class = "d-flex flex-wrap align-items-center gap-2 small mt-1",
    shiny::span(class = "text-muted", "An administrator runs:"),
    shiny::tags$code(class = "launcher-command", text),
    page_button("Copy", "copy", key, input)
  )
}

# An icon button whose click launcher.js sends as list(action, id, nonce) to
# the input `input`. `tip` is its tooltip (launcher.js shows it, from the
# title) and its name for screen readers. A `disabled` button stays in its
# place, faded, with its tooltip, and launcher.js ignores its clicks. With
# `confirm`, the first click shows that text and a second click within 4 s
# does it.
icon_button <- function(icon, tip, action, id, input, class = NULL, disabled = FALSE, confirm = NULL) {
  shiny::tags$button(
    type = "button", class = paste(c("btn btn-sm launcher-icon-button", class), collapse = " "),
    title = tip, `aria-label` = tip, `data-launcher-tooltip` = NA,
    `aria-disabled` = if (isTRUE(disabled)) "true",
    `data-launcher-action` = action, `data-launcher-id` = id, `data-launcher-input` = input,
    `data-launcher-confirm` = confirm,
    shiny::icon(icon, `aria-hidden` = "true")
  )
}

# A small text field without a label, for one row of a card's footer: its
# placeholder says what to type, and `label` names it for screen readers
footer_text_input <- function(id, label, placeholder) {
  field <- shiny::textInput(id, NULL, placeholder = placeholder, width = "100%")
  htmltools::tagQuery(field)$find("input")$addClass("form-control-sm")$addAttrs(`aria-label` = label)$allTags()
}

# A session's status as a badge (Apps, and the Jobs of Remote Connection)
apps_status_badge <- function(status) {
  badge <- switch(status, running = "success", starting = "info", failed = "danger", "secondary")
  shiny::span(class = paste("badge", paste0("text-bg-", badge)), status)
}

# A job's id in its row; "-" when the session's job is not known (jobs.dcf
# could not be read)
apps_job_cell <- function(job) {
  if (length(job) != 1 || is.na(job)) {
    return(shiny::span(class = "text-muted", title = "Not known: the table of jobs could not be read", "-"))
  }
  job
}

# A data.frame's `columns` as a small table that scrolls
page_table <- function(table, columns) {
  shiny::div(
    class = "launcher-scroll",
    shiny::tags$table(
      class = "table table-sm table-striped mb-0",
      shiny::tags$thead(shiny::tags$tr(lapply(columns, shiny::tags$th))),
      shiny::tags$tbody(lapply(seq_len(nrow(table)), function(i) {
        shiny::tags$tr(lapply(columns, function(column) shiny::tags$td(table[[column]][[i]])))
      }))
    )
  )
}
