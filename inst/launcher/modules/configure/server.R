# Configuration: what RAVE has and how to add to it. R and Python packages,
# Update RAVE and the reinstall of packages a new build left out are for
# administrators (the build's library is theirs): a standard account sees
# them disabled, with the `rave` command an administrator runs and Copy.
# Templates, snippets and subjects are for every account. Everything runs as
# a `rave` command in the change queue (R/supervisor.R), with the profile in
# use. An install or update first asks to close RAVE.app in every account
# (R/changes.R), and the launcher restarts once it has ended.

# Whether the administrators' actions are shown disabled: a build whose
# library this account cannot change. Without a build they stay enabled, and
# say that `rave` was not found.
configure_locked <- function(ctx) {
  rave_found(ctx$rave) && !launcher_is_admin(ctx)
}

# The page; the parts that change are outputs the server fills
configure_ui <- function(ns, ctx = launcher_context()) {
  locked <- configure_locked(ctx)
  demos <- demo_subject_names(ctx)
  action <- ns("action")
  shiny::tagList(
    if (!rave_found(ctx$rave)) {
      shiny::div(
        class = "alert alert-warning py-2", role = "alert",
        rave_not_found_text, " This launcher runs without a RAVE build, so nothing can be installed from here."
      )
    },
    if (locked) {
      shiny::div(
        class = "alert alert-secondary py-2", role = "alert",
        "Adding packages and updating RAVE change it for every account, so they need an administrator. ",
        "Each shows the command an administrator runs in Terminal."
      )
    },
    page_card(
      "R packages",
      shiny::uiOutput(ns("r_packages")),
      shiny::div(
        class = "d-flex flex-wrap align-items-end gap-2 mt-2",
        shiny::textInput(ns("r_name"), "Add R packages", placeholder = "ggplot2 user/repo@ref"),
        shiny::div(class = "mb-3", shiny::actionButton(
          ns("r_add"), "Add", class = "btn-sm btn-primary", disabled = locked
        ))
      ),
      shiny::uiOutput(ns("r_command")),
      shiny::div(
        class = "d-flex flex-wrap align-items-center gap-2 mt-2",
        shiny::actionButton(ns("update"), "Update RAVE", class = "btn-sm btn-outline-primary", disabled = locked),
        shiny::span(class = "small text-muted", "RAVE's packages and pipelines, from the internet.")
      ),
      shiny::uiOutput(ns("update_command")),
      shiny::uiOutput(ns("reinstall"))
    ),
    page_card(
      "Python packages",
      shiny::uiOutput(ns("py_packages")),
      shiny::div(
        class = "d-flex flex-wrap align-items-end gap-2 mt-2",
        shiny::textInput(ns("py_name"), "Add Python packages", placeholder = "nibabel"),
        shiny::radioButtons(ns("py_method"), "With", choices = c(conda = "conda", pip = "pip"), inline = TRUE),
        shiny::div(class = "mb-3", shiny::actionButton(
          ns("py_add"), "Add", class = "btn-sm btn-primary", disabled = locked
        ))
      ),
      shiny::uiOutput(ns("py_command"))
    ),
    page_card(
      "Templates",
      shiny::p(class = "small text-muted", "Template brains for the 3D viewer and the ANTs templates for registration."),
      shiny::uiOutput(ns("templates"))
    ),
    page_card(
      "Snippets",
      shiny::div(
        class = "d-flex flex-wrap align-items-center gap-2",
        shiny::actionButton(ns("snippets"), "Update snippets", class = "btn-sm btn-outline-primary"),
        shiny::span(class = "small text-muted", "The latest RAVE code snippets, from the internet.")
      ),
      shiny::uiOutput(ns("snippets_shared"))
    ),
    page_card(
      "RAVE modules",
      shiny::div(
        class = "d-flex flex-wrap align-items-center gap-2",
        shiny::actionButton(ns("modules_add"), "Add a module", class = "btn-sm btn-outline-secondary", disabled = TRUE),
        shiny::span(class = "small text-muted", "Adding RAVE modules here needs ravepipeline support, which is not there yet.")
      )
    ),
    page_card(
      "Subjects",
      shiny::div(
        class = "d-flex flex-wrap align-items-end gap-2",
        shiny::selectInput(ns("demo"), "Demo subject", choices = demos, selectize = FALSE),
        shiny::div(class = "mb-3", shiny::actionButton(ns("demo_install"), "Install", class = "btn-sm btn-outline-primary"))
      ),
      problem_note(demos),
      shiny::div(
        class = "d-flex flex-wrap align-items-end gap-2",
        shiny::textInput(ns("subject_path"), "A subject's zip file, folder or URL", placeholder = "/path/to/subject.zip"),
        shiny::div(class = "mb-3", choose_button("Choose file...", "file", ns("subject_chosen"))),
        shiny::div(class = "mb-3", choose_button("Choose folder...", "folder", ns("subject_chosen"))),
        shiny::div(class = "mb-3", shiny::actionButton(ns("subject_install"), "Install", class = "btn-sm btn-outline-primary"))
      ),
      shiny::div(
        class = "d-flex flex-wrap align-items-end gap-2",
        shiny::textInput(ns("openneuro"), "OpenNeuro data set", placeholder = "ds000001"),
        shiny::textInput(ns("openneuro_subjects"), "Subjects (optional)", placeholder = "01, 02"),
        shiny::textInput(ns("openneuro_tag"), "Version (optional)", placeholder = "1.0.0"),
        shiny::div(class = "mb-3", shiny::actionButton(ns("openneuro_install"), "Install", class = "btn-sm btn-outline-primary"))
      )
    )
  )
}

# The build library's packages
configure_r_packages_ui <- function(ctx) {
  if (!launcher_build_known(ctx$build)) {
    return("")
  }
  library <- file.path(ctx$build, "library")
  packages <- library_packages(ctx, library)
  shiny::tagList(
    shiny::p(class = "small text-muted mb-1", sprintf("%d packages in %s", nrow(packages), library)),
    problem_note(packages),
    page_table(packages, c("Package", "Version"))
  )
}

# Python for RAVE's packages, from its LOCK file
configure_py_packages_ui <- function(ctx) {
  if (!launcher_build_known(ctx$build)) {
    return("")
  }
  lock <- tryCatch(python_lock(ctx$root), error = function(e) e)
  if (inherits(lock, "error")) {
    return(shiny::p(class = "small text-danger", sprintf(
      "Could not read %s: %s", python_lock_path(ctx$root), conditionMessage(lock)
    )))
  }
  if (is.null(lock)) {
    return(shiny::p(class = "small text-muted", ravemanager:::no_pkg_python_message))
  }
  columns <- intersect(c("Package", "Version", "Environment", "Repository"), names(lock))
  shiny::tagList(
    shiny::p(class = "small text-muted mb-1", sprintf("%d packages in Python for RAVE", nrow(lock))),
    page_table(lock, columns)
  )
}

# The packages added before (profiles/additions.dcf) that this build lacks,
# as list(names, skipped): `names` can be installed again, `skipped` are
# Python packages that cannot while Python for RAVE is not installed. NULL
# without a build, or when the check fails (that is logged).
configure_reinstall_state <- function(ctx) {
  if (!rave_found(ctx$rave) || is.na(ctx$root)) {
    return(NULL)
  }
  missing <- tryCatch(
    ravemanager:::missing_additions(
      file.path(ctx$root, "profiles", "additions.dcf"), file.path(ctx$build, "library"),
      launcher_python_environment()
    ),
    error = function(e) {
      launcher_warn(ctx, "could not look for the packages added before", e, key = "reinstall")
      NULL
    }
  )
  if (is.null(missing)) {
    return(NULL)
  }
  python <- isTRUE(attr(missing, "python"))
  can <- missing$kind == "r" | python
  list(names = missing$Package[can], skipped = missing$Package[!can])
}

# The offer to install them again (an administrator's action)
configure_reinstall_ui <- function(state, locked, ns) {
  if (is.null(state) || !(length(state$names) + length(state$skipped))) {
    return("")
  }
  n <- length(state$names)
  shiny::div(
    class = "alert alert-info py-2 mt-3 mb-0", role = "alert",
    shiny::p(class = "mb-1", "These packages were added to RAVE before, and this build does not have them:"),
    if (n) {
      shiny::tagList(
        shiny::tags$ul(class = "mb-2", lapply(state$names, function(name) shiny::tags$li(shiny::tags$code(name)))),
        shiny::actionButton(
          ns("reinstall"), sprintf("Reinstall %d %s added before", n, if (n == 1) "package" else "packages"),
          class = "btn-sm btn-primary", disabled = locked
        ),
        if (locked) command_row_ui(command_text(c("rave", "install", state$names)), "reinstall", ns("action"))
      )
    },
    if (length(state$skipped)) {
      shiny::div(
        class = "mt-2",
        shiny::p(class = "mb-1", ravemanager:::no_pkg_python_message, " These cannot be installed again until it is:"),
        shiny::tags$ul(class = "mb-0", lapply(state$skipped, function(name) shiny::tags$li(shiny::tags$code(name))))
      )
    }
  )
}

# The account's snippet folder and the build's shared one, as list(own,
# shared), when the account's is a folder of its own (not a link) and the
# shared one is there: what "Use the shared snippets" changes. NULL
# otherwise, and without a build.
configure_snippets_state <- function(ctx) {
  if (!launcher_build_known(ctx$build)) {
    return(NULL)
  }
  tryCatch({
    own <- ravemanager:::account_snippet_dir()
    shared <- ravemanager:::shared_snippet_dir(ctx$build)
    link <- Sys.readlink(own)
    if (dir.exists(own) && identical(link, "") && dir.exists(shared)) list(own = own, shared = shared)
  }, error = function(e) {
    launcher_warn(ctx, "could not look at the snippet folders", e, key = "snippets")
    NULL
  })
}

# The offer to link the account's snippet folder to the shared one, next to
# Update snippets ("" when there is nothing to offer). Any account may.
configure_snippets_ui <- function(state, ns) {
  if (is.null(state)) {
    return("")
  }
  shiny::div(
    class = "d-flex flex-wrap align-items-center gap-2 mt-2",
    shiny::actionButton(ns("snippets_shared"), "Use the shared snippets", class = "btn-sm btn-outline-primary"),
    shiny::span(class = "small text-muted", sprintf(paste(
      "Your snippets are in a folder of your own, %s. This links it to the shared snippet",
      "folder every account uses. Your own snippet folder is kept as rave-gists-main.own-<time>."
    ), state$own))
  )
}

# The template brains (installed with Make default, or Add) and the ANTs
# templates (installed, or Add), with the profile in use's default. A list
# that cannot be read says so in a note above its table.
configure_templates_ui <- function(ctx, input) {
  profile <- launcher_profile_path(ctx)
  installed <- character()
  fields <- character()
  default <- ""
  if (length(profile) == 1 && nzchar(profile) && file.exists(profile)) {
    installed <- installed_brains(ctx, profile)
    fields <- tryCatch(ravemanager:::read_dcf_record(profile), error = function(e) {
      launcher_warn(ctx, sprintf("could not read the profile %s", profile), e, key = "profile-fields")
      structure(character(), problem = sprintf(
        "Could not read the profile in use, so its default template brain is not known: %s",
        conditionMessage(e)
      ))
    })
    default <- profile_saved_values(fields)[["template_subject"]]
  }
  offered <- threebrain_template_names(ctx)
  brains <- unique(c(offered, installed))
  ants <- ants_template_names(ctx)
  ants_installed <- ants_installed_templates()
  row <- function(name, status, button) {
    shiny::tags$tr(shiny::tags$td(shiny::tags$code(name)), shiny::tags$td(status), shiny::tags$td(class = "text-end", button))
  }
  shiny::div(
    class = "row",
    shiny::div(
      class = "col-12 col-lg-6",
      shiny::tags$strong(class = "small", "Template brains (threeBrain)"),
      problem_note(offered),
      problem_note(installed),
      problem_note(fields),
      shiny::tags$table(class = "table table-sm align-middle", shiny::tags$tbody(lapply(brains, function(name) {
        if (!(name %in% installed)) {
          row(name, "not installed", page_button("Add", "tb-add", name, input))
        } else if (identical(name, default)) {
          row(name, shiny::span(class = "badge text-bg-success", "default"), NULL)
        } else {
          row(name, "installed", page_button("Make default", "tb-default", name, input))
        }
      })))
    ),
    shiny::div(
      class = "col-12 col-lg-6",
      shiny::tags$strong(class = "small", "ANTs templates"),
      problem_note(ants),
      shiny::tags$table(class = "table table-sm align-middle", shiny::tags$tbody(lapply(ants, function(name) {
        if (name %in% ants_installed) {
          row(name, "installed", NULL)
        } else {
          row(name, "not installed", page_button("Add", "ants-add", name, input))
        }
      })))
    )
  )
}

server <- function(input, output, session, ...) {
  ctx <- launcher_context()
  ns <- session$ns
  notice <- shiny::reactiveVal(NULL)
  # Goes up after this page changed something it lists
  refresh <- shiny::reactiveVal(0L)
  # The install or update the dialog asks about (`args`), and the template
  # Make default is saving (`default`)
  pending <- new.env(parent = emptyenv())

  show <- function(result) {
    if (!is.null(result)) {
      notice(result)
    }
  }
  bump <- function() refresh(shiny::isolate(refresh()) + 1L)
  # The commands are shown in a standard account, with a build
  show_commands <- function() configure_locked(ctx)

  r_command <- shiny::reactive(package_command("r-", split_names(input$r_name)))
  py_prefix <- shiny::reactive(if (identical(input$py_method, "pip")) "pip-" else "py-")
  py_command <- shiny::reactive(package_command(py_prefix(), split_names(input$py_name)))
  reinstall <- shiny::reactive({
    refresh()
    configure_reinstall_state(ctx)
  })
  reinstall_command <- function() {
    state <- reinstall()
    if (is.null(state) || !length(state$names)) NULL else command_text(c("rave", "install", state$names))
  }
  # The templates are listed again when a command ends or the profile in use
  # changes (or its file)
  templates_changed <- shiny::reactivePoll(
    1000, session,
    checkFunc = function() {
      profile <- launcher_profile_path(ctx)
      list(ctx$supervisor$serial, profile, if (nzchar(profile)) file.mtime(profile))
    },
    valueFunc = function() as.numeric(Sys.time())
  )

  output$notice <- shiny::renderUI(launcher_notice_ui(notice()))
  output$r_packages <- shiny::renderUI({
    refresh()
    configure_r_packages_ui(ctx)
  })
  output$py_packages <- shiny::renderUI({
    refresh()
    configure_py_packages_ui(ctx)
  })
  output$r_command <- shiny::renderUI(if (show_commands()) command_row_ui(r_command(), "r", ns("action")) else "")
  output$update_command <- shiny::renderUI(if (show_commands()) command_row_ui("rave update", "update", ns("action")) else "")
  output$py_command <- shiny::renderUI(if (show_commands()) command_row_ui(py_command(), "py", ns("action")) else "")
  output$reinstall <- shiny::renderUI(configure_reinstall_ui(reinstall(), configure_locked(ctx), ns))
  output$templates <- shiny::renderUI({
    refresh()
    templates_changed()
    configure_templates_ui(ctx, ns("action"))
  })
  # The offer follows the snippet folders: it goes once the command has
  # linked the account's folder
  snippets_state <- shiny::reactivePoll(
    1000, session,
    checkFunc = function() configure_snippets_state(ctx),
    valueFunc = function() configure_snippets_state(ctx)
  )
  output$snippets_shared <- shiny::renderUI(configure_snippets_ui(snippets_state(), ns))

  # ---- installs and updates: administrators, after the dialog ----

  request_change <- function(args, what) {
    command <- command_text(c("rave", args))
    if (!launcher_is_admin(ctx)) {
      return(apps_notice("danger", sprintf(
        "%s changes RAVE for every account, so it needs an administrator. An administrator runs: %s",
        what, command
      )))
    }
    pending$args <- args
    shiny::showModal(change_dialog(ns, command, change_blockers(ctx)))
    NULL
  }

  continue_change <- function() {
    args <- pending$args
    if (is.null(args)) {
      return(NULL)
    }
    if (!rave_found(ctx$rave)) {
      return(apps_notice("danger", rave_not_found_text))
    }
    if (!launcher_is_admin(ctx)) {
      return(apps_notice("danger", "Installs and updates need an administrator."))
    }
    blockers <- change_blockers(ctx)
    if (nrow(blockers$sessions)) {
      # The dialog again, as things are now
      shiny::showModal(change_dialog(ns, command_text(c("rave", args)), blockers))
      return(apps_notice("danger", change_sessions_text(blockers$sessions)))
    }
    pending$args <- NULL
    shiny::removeModal()
    queue_package_change(ctx, args)
    # The notice adds what happens when it ends (launcher_notice_ui())
    notice <- apps_notice("info", sprintf("Queued %s.", command_text(c("rave", args))))
    notice$restart <- TRUE
    notice
  }

  add_packages <- function(names, prefix, what) {
    if (!rave_found(ctx$rave)) {
      return(apps_notice("danger", rave_not_found_text))
    }
    if (!length(names)) {
      return(apps_notice("danger", "Type the names of the packages to add first, separated by spaces."))
    }
    if (prefix != "r-" && !python_installed(ctx$root)) {
      return(apps_notice("danger", ravemanager:::no_pkg_python_message))
    }
    request_change(c("install", paste0(prefix, names)), what)
  }

  shiny::observeEvent(input$r_add, show(apps_try(
    add_packages(split_names(input$r_name), "r-", "Adding R packages")
  )))
  shiny::observeEvent(input$py_add, show(apps_try(
    add_packages(split_names(input$py_name), py_prefix(), "Adding Python packages")
  )))
  shiny::observeEvent(input$update, show(apps_try(
    if (!rave_found(ctx$rave)) apps_notice("danger", rave_not_found_text) else request_change("update", "Updating RAVE")
  )))
  shiny::observeEvent(input$reinstall, show(apps_try({
    state <- reinstall()
    if (is.null(state)) {
      apps_notice("danger", rave_not_found_text)
    } else if (!length(state$names)) {
      apps_notice("info", "There is nothing to install again.")
    } else {
      request_change(c("install", state$names), "Installing packages again")
    }
  })))
  shiny::observeEvent(input$change_continue, show(apps_try(continue_change())))

  # ---- templates, snippets and subjects: every account, no dialog ----

  content_change <- function(args) {
    queue_change(args, profile = launcher_profile_path(ctx), sup = ctx$supervisor)
    apps_notice("info", sprintf(
      "Queued %s. The terminal panel shows it when it runs.", command_text(c("rave", args))
    ))
  }

  add_template <- function(name, ants) {
    if (!rave_found(ctx$rave)) {
      return(apps_notice("danger", rave_not_found_text))
    }
    offered <- if (ants) ants_template_names(ctx) else threebrain_template_names(ctx)
    if (!(name %in% offered)) {
      return(apps_notice("danger", sprintf("%s is not a template RAVE offers.", name)))
    }
    content_change(c("template", "add", if (ants) paste0("ants-", name) else name))
  }

  install_subject <- function(what) {
    if (!rave_found(ctx$rave)) {
      return(apps_notice("danger", rave_not_found_text))
    }
    what <- input_text(what)
    if (!nzchar(what)) {
      return(apps_notice("danger", "Type a subject's zip file, folder or URL first, or choose one."))
    }
    if (startsWith(what, "-")) {
      return(apps_notice("danger", sprintf("%s is not a subject's file, folder or URL.", what)))
    }
    content_change(c("subject", "install", path.expand(what)))
  }

  install_demo <- function(name) {
    if (!rave_found(ctx$rave)) {
      return(apps_notice("danger", rave_not_found_text))
    }
    name <- input_text(name)
    if (!plain_name(name)) {
      return(apps_notice("danger", "Choose a demo subject first."))
    }
    content_change(c("subject", "install", name))
  }

  install_openneuro <- function() {
    if (!rave_found(ctx$rave)) {
      return(apps_notice("danger", rave_not_found_text))
    }
    accession <- input_text(input$openneuro)
    if (!plain_name(accession)) {
      return(apps_notice("danger", "Type the OpenNeuro data set's accession number first, for example ds000001."))
    }
    subjects <- trimws(strsplit(input_text(input$openneuro_subjects), ",", fixed = TRUE)[[1]])
    subjects <- subjects[nzchar(subjects)]
    tag <- input_text(input$openneuro_tag)
    if (!all(plain_name(subjects)) || (nzchar(tag) && !plain_name(tag))) {
      return(apps_notice("danger", paste(
        "Subjects (separated by commas) and the version may have only letters, digits,",
        "'.', '_' and '-'."
      )))
    }
    content_change(c(
      "subject", "openneuro", accession,
      if (length(subjects)) c("--subjects", paste(subjects, collapse = ",")),
      if (nzchar(tag)) c("--tag", tag)
    ))
  }

  shiny::observeEvent(input$snippets, show(apps_try(
    if (!rave_found(ctx$rave)) apps_notice("danger", rave_not_found_text) else content_change(c("snippets", "update"))
  )))
  shiny::observeEvent(input$snippets_shared, show(apps_try(
    if (!rave_found(ctx$rave)) apps_notice("danger", rave_not_found_text) else content_change(c("snippets", "use-shared"))
  )))
  shiny::observeEvent(input$demo_install, show(apps_try(install_demo(input$demo))))
  shiny::observeEvent(input$subject_install, show(apps_try(install_subject(input$subject_path))))
  shiny::observeEvent(input$openneuro_install, show(apps_try(install_openneuro())))
  shiny::observeEvent(input$subject_chosen, {
    value <- input_text(input$subject_chosen)
    if (nzchar(value)) {
      shiny::updateTextInput(session, "subject_path", value = value)
    }
  })

  # ---- Make default: the profile in use, through Save or Save as ----

  write_default <- function(job, target = job$path) {
    profile_write(ctx, job$path, job$edits, target)
    bump()
    apps_notice("success", sprintf(
      "%s is the default template brain of %s now.", job$edits[[1]], basename(target)
    ))
  }

  make_default <- function(name) {
    profile <- launcher_profile_path(ctx)
    if (length(profile) != 1 || !nzchar(profile) || !file.exists(profile)) {
      return(apps_notice("danger", "There is no profile in use: choose one on the Profile page first."))
    }
    if (!(name %in% ravemanager:::installed_template_subjects(profile))) {
      return(apps_notice("danger", sprintf("%s is not installed. Add it first, then make it the default.", name)))
    }
    fields <- ravemanager:::read_dcf_record(profile)
    job <- list(path = profile, edits = c("threeBrain/template_subject" = name), fields = fields)
    refusal <- profile_save_refusal(ctx, profile)
    if (is.null(refusal) && !profile_is_installer(ctx, profile)) {
      return(write_default(job))
    }
    if (is.null(refusal)) {
      pending$default <- job
      shiny::showModal(profile_confirm_dialog(ns, profile, job$edits, fields, "default_confirm"))
      return(NULL)
    }
    job$text <- sprintf(
      "%s cannot be changed from this account. Save a copy of it as a profile of your own, with %s as its template brain; the copy becomes the profile in use.",
      basename(profile), name
    )
    pending$default <- job
    shiny::showModal(profile_save_as_dialog(ns, job$text, "default_name", "default_save_as"))
    NULL
  }

  default_confirmed <- function() {
    job <- pending$default
    pending$default <- NULL
    if (is.null(job)) {
      return(NULL)
    }
    refusal <- profile_save_refusal(ctx, job$path)
    if (!is.null(refusal)) {
      return(apps_notice("danger", refusal))
    }
    write_default(job)
  }

  default_saved_as <- function() {
    job <- pending$default
    if (is.null(job)) {
      return(NULL)
    }
    target <- profile_save_as_target(ctx, input$default_name, job$path)
    if (!is.null(target$notice)) {
      shiny::showModal(profile_save_as_dialog(
        ns, job$text, "default_name", "default_save_as", input_text(input$default_name), target$notice$text
      ))
      return(NULL)
    }
    pending$default <- NULL
    shiny::removeModal()
    write_default(job, target$path)
  }

  shiny::observeEvent(input$default_confirm, {
    shiny::removeModal()
    show(apps_try(default_confirmed()))
  })
  shiny::observeEvent(input$default_save_as, show(apps_try(default_saved_as())))

  # ---- the buttons in lists: Copy, Add, Make default ----

  copy_command <- function(key) {
    text <- switch(
      key,
      r = r_command(), update = "rave update", py = py_command(), reinstall = reinstall_command(),
      NULL
    )
    if (is.null(text)) {
      return(apps_notice("danger", "There is no command to copy."))
    }
    ctx$copy(text)
    apps_notice("success", sprintf("Copied: %s", text))
  }

  shiny::observeEvent(input$action, show(apps_try({
    action <- input_text(input$action$action)
    id <- input_text(input$action$id)
    switch(
      action,
      copy = copy_command(id),
      "tb-add" = add_template(id, ants = FALSE),
      "ants-add" = add_template(id, ants = TRUE),
      "tb-default" = make_default(id),
      apps_notice("danger", sprintf("Unknown action %s.", action))
    )
  })))
}
