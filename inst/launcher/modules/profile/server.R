# Profile: one card, RAVE Profile, with "Profile in use" in its header: the
# application's profiles (the installer's, "default", and those an
# administrator put in its folder), the account's own, the imported ones not
# saved yet, and [Import profile], which asks for a .dcf file and a name
# (profile_import_dialog()). The card shows the fields the profile lets the
# page edit (profile_editable_ids()), each with what it is, the other fields
# read only, folded in a <details>, and Validate & Save, Validate and Revert.
# Validate & Save saves only a profile without problems, and only into the
# account's profiles folder (profile_save_target() in R/profile-edit.R, which
# has the shared parts). What an action did, or why it did not, shows as a
# toast (launcher_toast()). Choosing a profile here or in the top bar makes
# it the profile in use (Profile in user-settings.dcf), and this page follows
# the top bar; an imported profile is in use once it is saved.

# The value of [Import profile] in the menu, which no file's path can be
profile_import_choice <- "[import]"

# The folder fields; the template brain is a menu
profile_folder_ids <- c("data", "raw", "bids", "library", "pandoc", "conda")

profile_ui <- function(ns) {
  page_card(
    "RAVE Profile",
    tools = shiny::uiOutput(ns("picker"), class = "d-flex align-items-center gap-2"),
    shiny::uiOutput(ns("editor"))
  )
}

# A folder field: its text field and, in RAVE.app's window, Choose, which
# asks the app for a folder (the answer comes to the input `<id>_chosen`)
profile_folder_input <- function(ns, id, value) {
  shiny::div(
    class = "col-12 col-lg-6",
    shiny::div(
      class = "d-flex align-items-end gap-2",
      shiny::div(
        class = "flex-grow-1",
        shiny::textInput(ns(id), profile_field_label(profile_field_ids[[id]]), value = value, width = "100%")
      ),
      shiny::div(class = "mb-3", choose_button("Choose...", "folder", ns(paste0(id, "_chosen"))))
    )
  )
}

# The menu "Profile in use": the profiles to choose from, then the imported
# ones not saved yet (`unsaved`, list(name, path) each) as "<name>
# (Unsaved)", then [Import profile]; `path`, the profile shown, is chosen.
# When no profile is shown, the menu starts on an empty choice: the page
# would otherwise send its first entry back and make that the profile in use.
profile_picker_ui <- function(ns, ctx, path, unsaved = list()) {
  choices <- launcher_profile_choices(ctx)
  values <- c(choices$path, vapply(unsaved, `[[`, "", "path"), profile_import_choice)
  labels <- c(
    choices$label, sprintf("%s (Unsaved)", vapply(unsaved, `[[`, "", "name")), "[Import profile]"
  )
  if (!(path %in% values)) {
    values <- c("", values)
    labels <- c("(choose a profile)", labels)
  }
  shiny::tagList(
    shiny::tags$label(`for` = ns("profile"), class = "small text-nowrap mb-0", "Profile in use"),
    shiny::tags$select(
      id = ns("profile"), class = "form-select form-select-sm launcher-profile-select",
      lapply(seq_along(values), function(i) {
        shiny::tags$option(value = values[[i]], selected = if (identical(values[[i]], path)) NA, labels[[i]])
      })
    )
  )
}

# Where the profile shown comes from: its kind and its file, or, for an
# imported one (`unsaved`), the name of the file it came from
profile_source_ui <- function(path, kind, unsaved) {
  badge <- switch(
    kind %||% "",
    unsaved = shiny::span(class = "badge text-bg-warning me-1", "Unsaved"),
    user = shiny::span(class = "badge text-bg-primary me-1", "User"),
    application = shiny::span(class = "badge text-bg-secondary me-1", "Application")
  )
  shiny::p(
    class = "small text-muted text-break mb-2",
    badge, if (is.null(unsaved)) path else sprintf("Imported from %s", unsaved$file)
  )
}

# The fields not edited here, with what each is, folded in a <details>
profile_read_only_ui <- function(fields) {
  if (!length(fields)) {
    return(NULL)
  }
  shiny::tags$details(
    class = "launcher-details mb-3",
    shiny::tags$summary(class = "small", sprintf("Read-only fields (%d)", length(fields))),
    shiny::tags$table(
      class = "table table-sm small mb-0 mt-1",
      shiny::tags$tbody(lapply(names(fields), function(field) {
        shiny::tags$tr(
          shiny::tags$td(profile_field_label(field)),
          shiny::tags$td(class = "text-break", fields[[field]])
        )
      }))
    )
  )
}

# The kind of the profile shown: "unsaved" for an imported one (`unsaved`),
# otherwise its kind among the profiles to choose from (`entry`); NULL when
# it is neither
profile_kind <- function(entry, unsaved) {
  if (!is.null(unsaved)) "unsaved" else entry$kind
}

# The editor of the profile shown (`path`, with its saved `fields`;
# `unsaved` when it is an imported one, list(name, path, file)): where it
# comes from, the fields it lets the page edit, the others read only, then
# Validate & Save (disabled, with why, when it cannot save), Validate and
# Revert
profile_editor_ui <- function(ns, ctx, path, fields, unsaved = NULL) {
  if (length(path) != 1 || is.na(path) || !nzchar(path)) {
    return(shiny::p(class = "text-muted mb-0", "No profile is in use. Choose one, or import one."))
  }
  entry <- if (is.null(unsaved)) profile_entry(ctx, path)
  ids <- profile_editable_ids(profile_kind(entry, unsaved))
  target <- profile_save_target(ctx, path, unsaved)
  saved <- profile_saved_values(fields)
  templates <- installed_brains(ctx, path)
  template_choices <- unique(c("", templates, saved[["template_subject"]]))
  names(template_choices) <- ifelse(nzchar(template_choices), template_choices, "(none: RAVE's default)")
  folder <- function(id) if (id %in% ids) profile_folder_input(ns, id, saved[[id]])
  shiny::tagList(
    profile_source_ui(path, profile_kind(entry, unsaved), unsaved),
    shiny::div(
      class = "row",
      lapply(c("data", "raw", "bids"), folder),
      shiny::div(
        class = "col-12 col-lg-6",
        shiny::selectInput(
          ns("template_subject"), profile_field_label(profile_field_ids[["template_subject"]]),
          choices = template_choices, selected = saved[["template_subject"]], selectize = FALSE, width = "100%"
        ),
        problem_note(templates)
      ),
      lapply(c("library", "pandoc", "conda"), folder)
    ),
    profile_read_only_ui(fields[!(names(fields) %in% profile_field_ids[ids])]),
    shiny::div(
      class = "d-flex flex-wrap align-items-center gap-2",
      shiny::actionButton(ns("save"), "Validate & Save", class = "btn-sm btn-primary", disabled = !is.null(target$problem)),
      shiny::actionButton(ns("validate"), "Validate", class = "btn-sm btn-outline-secondary"),
      shiny::actionButton(ns("revert"), "Revert", class = "btn-sm btn-outline-secondary"),
      if (!is.null(target$problem)) shiny::span(class = "small text-muted", target$problem)
    )
  )
}

# The file field of the import dialog: dipsaus's drop zone, or shiny's own
# file field where dipsaus is not installed
profile_file_input <- function(id, label) {
  if (requireNamespace("dipsaus", quietly = TRUE)) {
    dipsaus::fancyFileInput(id, label, accept = ".dcf", size = "s",
                            after_content = "Drop a .dcf file here, or Browse")
  } else {
    shiny::fileInput(id, label, accept = ".dcf", width = "100%")
  }
}

# The dialog of [Import profile]: the profile's file (.dcf) and its name
# (filled from the file's name while it is empty). What is wrong with them
# shows as a toast, and the dialog stays open.
profile_import_dialog <- function(ns) {
  shiny::modalDialog(
    title = "Import a profile",
    easyClose = TRUE,
    profile_file_input(ns("import_file"), "Profile file (.dcf)"),
    shiny::textInput(ns("import_name"), "Profile name", placeholder = "my-profile", width = "100%"),
    shiny::p(
      class = "small text-muted launcher-field-help mb-0",
      "Letters, digits, '.', '_' or '-'; not the name of another profile."
    ),
    footer = shiny::tagList(
      shiny::modalButton("Cancel"),
      shiny::actionButton(ns("import_confirm"), "Import", class = "btn-primary")
    )
  )
}

# Why the uploaded file (`file`, list(name, path): its own name and shiny's
# copy) cannot be imported, or NULL when it can: there is none, or it is not
# a .dcf file that reads as a RAVE profile
profile_upload_problem <- function(file) {
  if (is.null(file)) {
    return("Choose a .dcf file first.")
  }
  if (!grepl("[.]dcf$", file$name, ignore.case = TRUE)) {
    return(sprintf("%s is not a .dcf file.", file$name))
  }
  problem <- tryCatch({
    suppressWarnings(ravemanager:::read_profile(file$path))
    NULL
  }, error = function(e) conditionMessage(e))
  if (length(problem)) {
    return(sprintf("%s is not a RAVE profile: %s", file$name, problem))
  }
  NULL
}

server <- function(input, output, session, ...) {
  ctx <- launcher_context()
  ns <- session$ns
  # The profile on the page: its file and saved fields; `serial` goes up at
  # each load, so the page is drawn again. `active` is the profile in use
  # when the page last looked: the page follows it when it changes.
  state <- shiny::reactiveValues(path = NULL, fields = character(), serial = 0L, active = NULL)
  # The last notice, which shows as a toast, and what Validate found last
  notice <- shiny::reactiveVal(NULL)
  problems <- shiny::reactiveVal(NULL)
  # The imported profiles not saved yet, list(name, path, file) each: `path`
  # is the page's copy of the file, `file` its own name
  unsaved <- shiny::reactiveVal(list())
  # The file uploaded in the import dialog shown, list(name, path)
  upload <- shiny::reactiveVal(NULL)

  show <- function(result) {
    if (!is.null(result)) {
      notice(result)
      launcher_toast(result, session)
    }
  }

  # The imported profile not saved yet whose copy is at `path`, or NULL
  unsaved_at <- function(path) {
    for (held in shiny::isolate(unsaved())) {
      if (identical(held$path, path)) {
        return(held)
      }
    }
    NULL
  }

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
    if (length(problem)) {
      show(apps_notice("warning", sprintf("Could not read %s: %s", path, problem)))
    }
    invisible(path)
  }

  # Makes `path` the profile in use and loads it
  use_profile <- function(path) {
    set_launcher_profile(ctx, path)
    state$active <- launcher_profile_path(ctx)
    load_profile(state$active)
  }

  # The fields the page changed in the profile shown, among those it shows
  page_edits <- function() {
    path <- shiny::isolate(state$path)
    held <- unsaved_at(path)
    kind <- profile_kind(if (is.null(held)) profile_entry(ctx, path), held)
    values <- stats::setNames(lapply(names(profile_field_ids), function(id) input[[id]]), names(profile_field_ids))
    profile_edits(shiny::isolate(state$fields), values, profile_editable_ids(kind))
  }

  # A choice of the menu: an imported profile is shown (it is not in use
  # until it is saved); a profile to choose from becomes the profile in use
  choose_profile <- function(path) {
    if (!is.null(unsaved_at(path))) {
      load_profile(path)
      return(NULL)
    }
    entry <- profile_entry(ctx, path)
    if (is.null(entry)) {
      load_profile(shiny::isolate(state$path))
      return(apps_notice("danger", "This profile is not listed any more."))
    }
    use_profile(entry$path)
    NULL
  }

  import_now <- function() {
    file <- upload()
    problem <- profile_upload_problem(file)
    name <- profile_name(input$import_name)
    if (is.null(problem)) {
      problem <- profile_name_problem(ctx, name, vapply(unsaved(), `[[`, "", "name"))
    }
    if (!is.null(problem)) {
      return(apps_notice("danger", problem))
    }
    copy <- tempfile("rave-profile-import-", fileext = ".dcf")
    if (!isTRUE(file.copy(file$path, copy))) {
      return(apps_notice("danger", "Could not keep the uploaded file: import it again."))
    }
    unsaved(c(unsaved(), list(list(name = name, path = copy, file = file$name))))
    upload(NULL)
    shiny::removeModal()
    load_profile(copy)
    apps_notice("info", sprintf("Imported %s, not saved yet.", name))
  }

  save_now <- function() {
    path <- shiny::isolate(state$path)
    if (length(path) != 1 || !nzchar(path) || !file.exists(path)) {
      return(apps_notice("danger", "There is no profile to save."))
    }
    held <- unsaved_at(path)
    edits <- page_edits()
    if (is.null(held) && !length(edits)) {
      return(apps_notice("info", "Nothing to save."))
    }
    target <- profile_save_target(ctx, path, held)
    if (!is.null(target$problem)) {
      return(apps_notice("danger", target$problem))
    }
    found <- profile_check(ctx, path, edits)
    problems(found)
    if (length(found)) {
      result <- apps_notice("danger", "Not saved. Fix these problems first:")
      result$items <- found
      return(result)
    }
    profile_write(ctx, path, edits, target$path)
    if (!is.null(held)) {
      unsaved(Filter(function(x) !identical(x$path, path), unsaved()))
      unlink(path)
    }
    state$active <- launcher_profile_path(ctx)
    load_profile(target$path)
    problems(found)
    saved <- profile_entry(ctx, target$path)
    label <- if (is.null(saved)) target$path else saved$label
    apps_notice("success", sprintf(if (identical(target$path, path)) "Saved %s." else "Saved as %s.", label))
  }

  validate_now <- function() {
    path <- shiny::isolate(state$path)
    if (length(path) != 1 || !nzchar(path) || !file.exists(path)) {
      return(apps_notice("danger", "There is no profile to validate."))
    }
    found <- profile_check(ctx, path, page_edits())
    problems(found)
    if (!length(found)) {
      return(apps_notice("success", "No problems found."))
    }
    result <- apps_notice("warning", "This profile has problems:")
    result$items <- found
    result
  }

  # The page follows the profile in use (the top bar changes it too); this
  # also loads it the first time. An imported profile shown stays until the
  # profile in use changes.
  launcher_poll(ctx, session, function() {
    tryCatch({
      active <- launcher_profile_path(ctx)
      if (!identical(active, shiny::isolate(state$active))) {
        state$active <- active
        load_profile(active)
      }
    }, error = function(e) launcher_warn(ctx, "could not read the profile in use", e, key = "profile-page"))
  }, key = "profile")

  # The copies of imported profiles not saved go with the page
  session$onSessionEnded(function() {
    unlink(vapply(shiny::isolate(unsaved()), `[[`, "", "path"))
  })

  output$picker <- shiny::renderUI({
    state$serial
    shiny::isolate(profile_picker_ui(ns, ctx, state$path %||% "", unsaved()))
  })
  output$editor <- shiny::renderUI({
    state$serial
    shiny::isolate({
      path <- state$path %||% ""
      profile_editor_ui(ns, ctx, path, state$fields, unsaved_at(path))
    })
  })

  shiny::observeEvent(input$profile, {
    choice <- input_text(input$profile)
    if (identical(choice, profile_import_choice)) {
      # The menu goes back to the profile shown; the dialog asks for the file
      shiny::updateSelectInput(session, "profile", selected = shiny::isolate(state$path) %||% "")
      upload(NULL)
      shiny::showModal(profile_import_dialog(ns))
      return()
    }
    if (nzchar(choice) && !identical(choice, shiny::isolate(state$path))) {
      show(apps_try(choose_profile(choice)))
    }
  })

  # The file uploaded in the dialog; its name fills an empty name field
  shiny::observeEvent(input$import_file, {
    file <- input$import_file
    if (is.data.frame(file) && nrow(file) >= 1) {
      upload(list(name = file$name[[1]], path = file$datapath[[1]]))
      if (!nzchar(input_text(input$import_name))) {
        shiny::updateTextInput(session, "import_name", value = profile_name_from_file(file$name[[1]]))
      }
    }
  })
  shiny::observeEvent(input$import_confirm, show(apps_try(import_now())))

  # RAVE.app's folder chooser fills a field
  for (id in profile_folder_ids) {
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
  shiny::observeEvent(input$validate, show(apps_try(validate_now())))
  shiny::observeEvent(input$revert, {
    show(apps_try({
      load_profile(shiny::isolate(state$path))
      NULL
    }))
  })
}
