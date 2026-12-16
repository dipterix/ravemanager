# About: the build (its id, R version and date), when it was last changed,
# by whom and how (the build record, BUILD and UPDATED), the logs folder
# with Open, and how to uninstall RAVE. Without a build only the logs and
# the uninstall note are there.

about_ui <- function(ns, ctx) {
  record <- ctx$record
  known <- launcher_build_known(ctx$build)
  updated <- launcher_updated_text(record)
  item <- function(name, ...) {
    shiny::tagList(shiny::tags$dt(class = "col-sm-3", name), shiny::tags$dd(class = "col-sm-9", ...))
  }
  uninstall <- if (known) {
    command_text(c("sudo", file.path(ctx$build, "uninstall.sh")))
  } else {
    "sudo /Applications/rave/r<x.y>/uninstall.sh"
  }
  shiny::tagList(
    if (known) {
      shiny::tags$dl(
        class = "row mb-3",
        item("Build", shiny::tags$strong(record[["BuildId"]])),
        if (nzchar(record[["RVersion"]])) item("R", record[["RVersion"]]),
        if (nzchar(record[["Date"]])) item("Made on", record[["Date"]]),
        if (nzchar(updated)) {
          item(
            "Changed", updated,
            if (nzchar(record[["Change"]])) shiny::tagList(": ", shiny::tags$code(record[["Change"]]))
          )
        },
        item("Folder", shiny::tags$code(ctx$build))
      )
    } else {
      shiny::p(class = "text-muted", rave_not_found_text, " This launcher runs without a RAVE build.")
    },
    shiny::tags$h5("Logs"),
    shiny::div(
      class = "d-flex flex-wrap align-items-center gap-2 mb-3",
      shiny::tags$code(ctx$paths$logs),
      shiny::actionButton(ns("open_logs"), "Open", class = "btn-sm btn-outline-secondary")
    ),
    shiny::tags$h5("Uninstall"),
    shiny::p(
      "To remove RAVE, an administrator runs this in Terminal:"
    ),
    shiny::tags$pre(class = "launcher-command", uninstall),
    shiny::p(
      class = "small text-muted",
      "It lists what it removes and asks first; --dry-run only lists. It keeps R, the subject data ",
      "and the profiles. The installer's README says more, under \"Install, replace and uninstall\", ",
      "\"Uninstall\"."
    )
  )
}

server <- function(input, output, session, ...) {
  ctx <- launcher_context()
  # The last notice, which shows as a toast
  notice <- shiny::reactiveVal(NULL)

  output$about <- shiny::renderUI(about_ui(session$ns, ctx))

  shiny::observeEvent(input$open_logs, {
    result <- apps_try({
      dir.create(ctx$paths$logs, recursive = TRUE, showWarnings = FALSE)
      ctx$open(ctx$paths$logs)
      NULL
    })
    if (!is.null(result)) {
      notice(result)
      launcher_toast(result, session)
    }
  })
}
