# Profile: the profile in use, chosen from the installer's and the personal
# ones or opened from a file, with its five editable fields and Save, Save
# as, Validate and Revert. Choosing a profile here or in the top bar makes it
# the profile in use (Profile in user-settings.dcf), and this page follows
# the top bar. The shared parts are in R/profile-edit.R.

# A folder field: its text field and, in RAVE.app's window, Choose, which
# asks the app for a folder (the answer comes to the input `<id>_chosen`)
profile_folder_input <- function(ns, id, value) {
  shiny::div(
    class = "col-12 col-lg-6",
    shiny::div(
      class = "d-flex align-items-end gap-2",
      shiny::div(
        class = "flex-grow-1",
        shiny::textInput(ns(id), profile_field_ids[[id]], value = value, width = "100%")
      ),
      shiny::div(class = "mb-3", choose_button("Choose...", "folder", ns(paste0(id, "_chosen"))))
    )
  )
}

# The menu of profiles and Open file: in RAVE.app, a button that asks the
# app for a file (the answer comes to `open_chosen`); in a web browser, a
# field for the file's path and Open. When no profile is in use, the menu
# starts on an empty choice: the page would otherwise send its first entry
# back and make that the profile in use.
profile_picker_ui <- function(ns, ctx, path) {
  choices <- launcher_profile_choices(ctx, path)
  menu <- stats::setNames(choices$path, choices$label)
  if (!(path %in% choices$path)) {
    menu <- c("(choose a profile)" = "", menu)
  }
  shiny::div(
    class = "d-flex flex-wrap align-items-end gap-2 mb-2",
    if (nrow(choices)) {
      shiny::selectInput(ns("profile"), "Profile in use", choices = menu, selected = path, selectize = FALSE)
    } else {
      shiny::p(class = "text-muted", "There is no profile yet: open a profile file.")
    },
    shiny::div(class = "mb-3", choose_button("Open file...", "file", ns("open_chosen"))),
    shiny::div(
      class = "rave-browser-only d-flex align-items-end gap-2",
      shiny::textInput(ns("open_path"), "Open file", placeholder = "/path/to/profile.dcf"),
      shiny::div(class = "mb-3", shiny::actionButton(ns("open"), "Open", class = "btn-sm btn-outline-secondary"))
    )
  )
}

# The editor: the five fields, the profile's other fields (shown, not
# edited), Save (disabled with the reason when this account cannot save into
# this profile), Save as with its name, Validate and Revert
profile_editor_ui <- function(ns, ctx, path, fields, save_as_name = "") {
  if (length(path) != 1 || is.na(path) || !nzchar(path)) {
    return(shiny::p(class = "text-muted", "No profile is in use. Choose one, or open a profile file."))
  }
  saved <- profile_saved_values(fields)
  refusal <- profile_save_refusal(ctx, path)
  templates <- installed_brains(ctx, path)
  template_choices <- unique(c("", templates, saved[["template_subject"]]))
  names(template_choices) <- ifelse(nzchar(template_choices), template_choices, "(none: RAVE's default)")
  other <- fields[!(names(fields) %in% profile_field_ids)]
  shiny::tagList(
    shiny::p(
      class = "small text-muted",
      path, if (profile_is_installer(ctx, path)) " - the installer's profile, which every account uses"
    ),
    shiny::div(
      class = "row",
      lapply(c("data", "raw", "bids", "runtime_root"), function(id) profile_folder_input(ns, id, saved[[id]])),
      shiny::div(
        class = "col-12 col-lg-6",
        shiny::selectInput(
          ns("template_subject"), profile_field_ids[["template_subject"]], choices = template_choices,
          selected = saved[["template_subject"]], selectize = FALSE, width = "100%"
        ),
        problem_note(templates)
      )
    ),
    if (length(other)) {
      shiny::div(
        class = "mb-3",
        shiny::p(class = "small text-muted mb-1", "Other fields of this profile (not changed here):"),
        shiny::tags$table(
          class = "table table-sm small mb-0",
          shiny::tags$tbody(lapply(names(other), function(field) {
            shiny::tags$tr(shiny::tags$td(shiny::tags$code(field)), shiny::tags$td(other[[field]]))
          }))
        )
      )
    },
    shiny::div(
      class = "d-flex flex-wrap align-items-end gap-2",
      shiny::div(class = "mb-3", shiny::actionButton(
        ns("save"), "Save", class = "btn-sm btn-primary", disabled = !is.null(refusal)
      )),
      shiny::textInput(ns("save_as_name"), "New profile's name", value = save_as_name, placeholder = "my-profile"),
      shiny::div(class = "mb-3", shiny::actionButton(ns("save_as"), "Save as", class = "btn-sm btn-outline-primary")),
      shiny::div(class = "mb-3", shiny::actionButton(ns("validate"), "Validate", class = "btn-sm btn-outline-secondary")),
      shiny::div(class = "mb-3", shiny::actionButton(ns("revert"), "Revert", class = "btn-sm btn-outline-secondary"))
    ),
    if (!is.null(refusal)) shiny::p(class = "small text-muted", refusal)
  )
}

# What Validate found: nothing before it ran, "No problems found", or the list
profile_problems_ui <- function(problems) {
  if (is.null(problems)) {
    return("")
  }
  if (!length(problems)) {
    return(shiny::div(class = "alert alert-success py-2", role = "alert", "No problems found."))
  }
  shiny::div(
    class = "alert alert-warning py-2", role = "alert",
    shiny::p(class = "mb-1", "This profile has problems that would stop RAVE:"),
    shiny::tags$ul(class = "mb-0", lapply(problems, shiny::tags$li))
  )
}

# Why `path` cannot be opened as a profile, or NULL when it can: an existing
# .dcf file that reads as a RAVE profile
profile_open_problem <- function(path) {
  if (!nzchar(path)) {
    return("Type the path of a profile file first.")
  }
  if (!file.exists(path) || dir.exists(path)) {
    return(sprintf("There is no file %s.", path))
  }
  if (!grepl("[.]dcf$", path, ignore.case = TRUE)) {
    return(sprintf("%s is not a RAVE profile: a profile is a .dcf file.", path))
  }
  problem <- tryCatch({
    ravemanager:::read_profile(path)
    NULL
  }, error = function(e) conditionMessage(e))
  if (length(problem)) {
    return(sprintf("%s is not a RAVE profile: %s", path, problem))
  }
  NULL
}

server <- function(input, output, session, ...) {
  ctx <- launcher_context()
  ns <- session$ns
  # The profile on the page: its file and saved fields; `serial` goes up at
  # each load, so the page is drawn again
  state <- shiny::reactiveValues(path = NULL, fields = character(), serial = 0L)
  notice <- shiny::reactiveVal(NULL)
  problems <- shiny::reactiveVal(NULL)
  # The Save the dialog asks about
  pending <- new.env(parent = emptyenv())

  load_profile <- function(path) {
    if (length(path) != 1 || is.na(path)) {
      path <- ""
    }
    fields <- character()
    problem <- NULL
    if (nzchar(path) && file.exists(path)) {
      fields <- tryCatch(ravemanager:::read_dcf_record(path), error = function(e) {
        problem <<- conditionMessage(e)
        character()
      })
    }
    state$path <- path
    state$fields <- fields
    state$serial <- shiny::isolate(state$serial) + 1L
    problems(problem)
    invisible(path)
  }

  # Makes `path` the profile in use and loads it
  use_profile <- function(path) {
    set_launcher_profile(ctx, path)
    load_profile(path)
  }

  page_values <- function() {
    stats::setNames(lapply(names(profile_field_ids), function(id) input[[id]]), names(profile_field_ids))
  }

  open_profile <- function(path) {
    path <- path.expand(input_text(path))
    problem <- profile_open_problem(path)
    if (!is.null(problem)) {
      return(apps_notice("danger", problem))
    }
    use_profile(path)
    apps_notice("success", sprintf("%s is the profile in use.", path))
  }

  write_now <- function(source, edits, target = source) {
    profile_write(ctx, source, edits, target)
    load_profile(target)
    problems(profile_check(ctx, target))
    apps_notice("success", sprintf("Saved %s.", target))
  }

  save_now <- function() {
    path <- shiny::isolate(state$path)
    refusal <- profile_save_refusal(ctx, path)
    if (!is.null(refusal)) {
      return(apps_notice("danger", refusal))
    }
    fields <- shiny::isolate(state$fields)
    edits <- profile_edits(fields, page_values())
    if (!length(edits)) {
      return(apps_notice("info", "Nothing to save: the fields are as saved."))
    }
    if (profile_is_installer(ctx, path)) {
      pending$path <- path
      pending$edits <- edits
      shiny::showModal(profile_confirm_dialog(ns, path, edits, fields, "save_confirm"))
      return(NULL)
    }
    write_now(path, edits)
  }

  save_confirmed <- function() {
    path <- pending$path
    edits <- pending$edits
    pending$path <- NULL
    if (is.null(path)) {
      return(NULL)
    }
    refusal <- profile_save_refusal(ctx, path)
    if (!is.null(refusal)) {
      return(apps_notice("danger", refusal))
    }
    write_now(path, edits)
  }

  save_as_now <- function() {
    source <- shiny::isolate(state$path)
    if (length(source) != 1 || !nzchar(source) || !file.exists(source)) {
      return(apps_notice("danger", "There is no profile to copy: choose one, or open a profile file."))
    }
    target <- profile_save_as_target(ctx, input$save_as_name, source)
    if (!is.null(target$notice)) {
      return(target$notice)
    }
    write_now(source, profile_edits(shiny::isolate(state$fields), page_values()), target$path)
  }

  validate_now <- function() {
    path <- shiny::isolate(state$path)
    if (length(path) != 1 || !nzchar(path) || !file.exists(path)) {
      return(apps_notice("danger", "There is no profile to validate."))
    }
    problems(profile_check(ctx, path, profile_edits(shiny::isolate(state$fields), page_values())))
    NULL
  }

  # The page follows the profile in use (the top bar changes it too); this
  # also loads it the first time
  shiny::observe({
    shiny::invalidateLater(1000)
    tryCatch({
      active <- launcher_profile_path(ctx)
      if (!identical(active, shiny::isolate(state$path))) {
        load_profile(active)
      }
    }, error = function(e) launcher_warn(ctx, "could not read the profile in use", e, key = "profile-page"))
  })

  output$notice <- shiny::renderUI(launcher_notice_ui(notice()))
  output$picker <- shiny::renderUI({
    state$serial
    shiny::isolate(profile_picker_ui(ns, ctx, state$path %||% ""))
  })
  output$editor <- shiny::renderUI({
    state$serial
    shiny::isolate(profile_editor_ui(ns, ctx, state$path %||% "", state$fields, input_text(input$save_as_name)))
  })
  output$problems <- shiny::renderUI(profile_problems_ui(problems()))

  show <- function(result) {
    if (!is.null(result)) {
      notice(result)
    }
  }

  shiny::observeEvent(input$profile, {
    path <- input_text(input$profile)
    if (nzchar(path) && !identical(path, shiny::isolate(state$path))) {
      show(apps_try(open_profile(path)))
    }
  })
  shiny::observeEvent(input$open_chosen, show(apps_try(open_profile(input$open_chosen))))
  shiny::observeEvent(input$open, show(apps_try(open_profile(input$open_path))))

  # RAVE.app's folder chooser fills a field
  for (id in c("data", "raw", "bids", "runtime_root")) {
    local({
      field <- id
      chosen <- paste0(field, "_chosen")
      shiny::observeEvent(input[[chosen]], {
        value <- input_text(input[[chosen]])
        if (nzchar(value)) {
          shiny::updateTextInput(session, field, value = value)
        }
      })
    })
  }

  shiny::observeEvent(input$save, show(apps_try(save_now())))
  shiny::observeEvent(input$save_confirm, {
    shiny::removeModal()
    show(apps_try(save_confirmed()))
  })
  shiny::observeEvent(input$save_as, show(apps_try(save_as_now())))
  shiny::observeEvent(input$validate, show(apps_try(validate_now())))
  shiny::observeEvent(input$revert, {
    show(apps_try({
      load_profile(shiny::isolate(state$path))
      apps_notice("info", "The fields are as saved again.")
    }))
  })
}
