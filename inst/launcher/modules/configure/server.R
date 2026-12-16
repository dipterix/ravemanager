# Configuration: what a profile has, and how to add to it. The menu "Profile"
# at the top chooses the profile, the default one first
# (launcher_default_profile()); every card is about that profile, in this
# order: Add new subjects, Code snippets, Templates, then R packages and
# Python packages side by side. (RAVE modules is hidden until ravepipeline
# can add modules from here.) Everything runs as `rave --profile <profile>
# ...` in the change queue (R/supervisor.R); a profile `rave` would refuse
# (one with problems) shows them, and nothing runs with it. The code
# snippets are the account's, whatever the profile.
#
# R packages, Update RAVE and Python packages change the profile's library
# or Python environment (ravemanager:::profile_targets()). The build's, which
# every account shares (the installer's library and Python for RAVE), need
# an administrator: a standard account sees the buttons disabled, with the
# command an administrator runs and Copy; an administrator's install first
# asks to close RAVE.app in every account (R/changes.R), and the launcher
# restarts once it has ended. A profile's own library and Python need an
# account that can write them, and none of this account's RAVE sessions of
# this build running; there is no dialog and no restart.

# The methods of Add new subjects
configure_subject_methods <- c(
  "Sample data or URL" = "sample",
  "OpenNeuro" = "openneuro",
  "RAVE subject archive (.zip)" = "archive"
)

# The profile the menu chooses first: the default one when it is one of the
# profiles to choose from (`choices`, launcher_profile_choices()), otherwise
# the first of them; "" when there is none
configure_first_profile <- function(ctx, choices = launcher_profile_choices(ctx)) {
  default <- launcher_default_profile(ctx)
  hit <- which(vapply(choices$path, same_file, NA, b = default, USE.NAMES = FALSE))
  if (length(hit)) {
    choices$path[[hit[[1]]]]
  } else if (nrow(choices)) {
    choices$path[[1]]
  } else {
    ""
  }
}

# Whether this account can add to `target`, a library or a Python
# environment, now: NULL when it can, otherwise list(admin, reason). The
# build's (`shared`) need an administrator (`admin` TRUE: the page shows the
# command one runs); a profile's own need an account that can write it.
configure_lock <- function(ctx, target, shared) {
  if (shared) {
    if (launcher_is_admin(ctx)) {
      return(NULL)
    }
    return(list(admin = TRUE, reason = "Only an administrator can change what every account shares."))
  }
  if (isTRUE(file.access(target, 2L) == 0L)) {
    return(NULL)
  }
  list(admin = FALSE, reason = sprintf("This account cannot write %s.", target))
}

# What the page shows and does for the profile at `path`, a list of `path`,
# `label` and `problems`, the problems `rave --profile` refuses it for
# (character() for none). A profile without problems has also `library`,
# `python` ("" for none), `data` and `conda_env` (the Python environment the
# profile names, there or not; "" for none) (launcher_profile_targets()),
# `shared_library` and `shared_python` (whether they are the build's, which
# every account shares, as `rave install` tells), and `r_lock` and `py_lock`
# (configure_lock(); no Python is a lock too).
configure_state <- function(ctx, path) {
  if (length(path) != 1 || is.na(path) || !nzchar(path)) {
    return(list(path = "", label = "", problems = "There is no profile to choose: save one on the Profile page."))
  }
  state <- list(path = path, label = launcher_profile_label(path, launcher_profile_choices(ctx)))
  problems <- tryCatch(
    ravemanager:::check_profile(path, require_library = TRUE),
    error = function(e) conditionMessage(e)
  )
  targets <- if (!length(problems)) {
    tryCatch(launcher_profile_targets(path), error = function(e) {
      problems <<- conditionMessage(e)
      NULL
    })
  }
  state$problems <- as.character(problems)
  if (length(problems)) {
    return(state)
  }
  state$library <- targets[["library"]]
  state$python <- targets[["python"]]
  state$data <- targets[["data"]]
  state$conda_env <- if ("conda_env" %in% names(targets)) targets[["conda_env"]] else ""
  state$shared_library <- launcher_build_known(ctx$build) && same_file(state$library, file.path(ctx$build, "library"))
  conda <- if (!is.na(ctx$root)) normalizePath(file.path(ctx$root, "ExternBin", "conda"), mustWork = FALSE)
  state$shared_python <- nzchar(state$python) && length(conda) == 1 &&
    startsWith(normalizePath(state$python, mustWork = FALSE), paste0(conda, "/"))
  state$r_lock <- configure_lock(ctx, state$library, state$shared_library)
  state$py_lock <- if (nzchar(state$python)) {
    configure_lock(ctx, state$python, state$shared_python)
  } else {
    # The installer's message is for its own Python, or a profile that names
    # none, not for an environment in another conda, such as the account's
    # own: the installer would not make that one. The folder is missing, so
    # it is compared as written, and with the links normalizePath() resolves.
    expected <- state$conda_env
    shipped <- if (!is.na(ctx$root)) file.path(ctx$root, "ExternBin", "conda")
    under <- function(folder) length(folder) == 1 && startsWith(expected, paste0(folder, "/"))
    installers <- !nzchar(expected) || under(shipped) || under(conda)
    fields <- tryCatch(ravemanager:::read_dcf_record(path), error = function(e) character())
    list(admin = FALSE, reason = if ("build/root" %in% names(fields) && installers) {
      ravemanager:::no_pkg_python_message
    } else {
      "This profile has no Python environment."
    })
  }
  state
}

# The notice for an action with a profile `rave` refuses (`state`,
# configure_state())
configure_unusable_notice <- function(state) {
  if (!nzchar(state$path)) {
    return(apps_notice("danger", state$problems[[1]]))
  }
  notice <- apps_notice("danger", sprintf(
    "%s has problems, so nothing runs with it. Fix them on the Profile page:", state$label
  ))
  notice$items <- state$problems
  notice
}

# Under the menu: the problems of the profile chosen, when it has any
configure_profile_note <- function(state) {
  if (!length(state$problems)) {
    return("")
  }
  if (!nzchar(state$path)) {
    return(shiny::p(class = "small text-muted mb-0", state$problems[[1]]))
  }
  shiny::div(
    class = "small text-danger",
    shiny::p(class = "mb-1", sprintf(
      "%s has problems, so nothing runs with it. Fix them on the Profile page:", state$label
    )),
    shiny::tags$ul(class = "mb-0", lapply(state$problems, shiny::tags$li))
  )
}

# A card's body while the profile chosen has problems
configure_unusable_ui <- function() {
  shiny::p(class = "small text-muted mb-0", "Not available while the profile has problems.")
}

# The menu "Profile": the profiles to choose from (`choices`), `selected`
# chosen, and under it what is wrong with the one chosen
configure_profile_menu <- function(ns, choices, selected) {
  shiny::div(
    class = "d-flex flex-wrap align-items-center gap-2 mb-3 mt-0 m-4",
    shiny::tags$h5(class = "text-nowrap mb-0", "Choose a profile"),
    shiny::tags$select(
      id = ns("profile"), class = "form-select form-select-sm launcher-profile-select",
      lapply(seq_len(nrow(choices)), function(i) {
        shiny::tags$option(
          value = choices$path[[i]], selected = if (identical(choices$path[[i]], selected)) NA,
          choices$label[[i]]
        )
      })
    ),
    shiny::uiOutput(ns("profile_note"), class = "w-100")
  )
}

# Add new subjects: the method first, then what it needs (a conditional panel
# for each), then Install. A sample subject is one of `samples` (ravecore's),
# or a URL typed in its place; an archive is a .zip file on this Mac, which
# RAVE.app's window can choose (no upload: an archive can be tens of GB).
configure_subjects_ui <- function(ns, samples) {
  when <- function(method) sprintf("input.subject_method === '%s'", method)
  shiny::tagList(
    shiny::div(
      class = "d-flex flex-wrap align-items-end gap-2",
      shiny::div(shiny::selectInput(
        ns("subject_method"), "Method", choices = configure_subject_methods, selectize = FALSE
      )),
      shiny::conditionalPanel(
        when("sample"), ns = ns, class = "flex-grow-1",
        shiny::selectizeInput(
          ns("subject_sample"), "Sample subject or URL", choices = c("", samples), selected = "",
          width = "100%", options = list(
            create = TRUE, createOnBlur = TRUE, placeholder = "Choose a sample, or paste a URL"
          )
        )
      ),
      shiny::conditionalPanel(
        when("openneuro"), ns = ns,
        shiny::div(
          class = "d-flex flex-wrap gap-2",
          shiny::textInput(ns("openneuro"), "Data set", placeholder = "ds000001"),
          shiny::textInput(ns("openneuro_subjects"), "Subjects (optional)", placeholder = "01, 02"),
          shiny::textInput(ns("openneuro_tag"), "Version (optional)", placeholder = "1.0.0")
        )
      ),
      shiny::conditionalPanel(
        when("archive"), ns = ns, class = "flex-grow-1",
        shiny::div(
          class = "d-flex align-items-end gap-2",
          shiny::div(
            class = "flex-grow-1",
            shiny::textInput(ns("subject_archive"), "Archive (.zip)", placeholder = "/path/to/subject.zip", width = "100%")
          ),
          shiny::div(class = "mb-3", choose_button("Choose file...", "file", ns("archive_chosen")))
        )
      ),
      shiny::div(class = "mb-3", shiny::actionButton(ns("subject_install"), "Install", class = "btn-sm btn-primary"))
    ),
    problem_note(samples)
  )
}

# The page; the parts that change with the profile are outputs the server
# fills
configure_ui <- function(ns, ctx = launcher_context()) {
  choices <- launcher_profile_choices(ctx)
  shiny::tagList(
    configure_profile_menu(ns, choices, configure_first_profile(ctx, choices)),
    if (!rave_found(ctx$rave)) {
      shiny::p(class = "small text-muted", rave_not_found_text, " Nothing can be installed from here.")
    },
    shidashi::card("Add new subjects", class = "ravedash-input-card", configure_subjects_ui(ns, demo_subject_names(ctx))),
    # RAVE modules: hidden until ravepipeline can add modules from here
    # shidashi::card(
    #   "RAVE modules",
    #   class = "ravedash-input-card",
    #   shiny::div(
    #     class = "d-flex flex-wrap align-items-center gap-2",
    #     shiny::actionButton(ns("modules_add"), "Add a module", class = "btn-sm btn-outline-secondary", disabled = TRUE),
    #     shiny::span(class = "small text-muted", "Adding RAVE modules here needs ravepipeline support, which is not there yet.")
    #   )
    # ),
    shidashi::card(
      "Code snippets",
      class = "ravedash-input-card",
      shiny::div(
        class = "d-flex flex-wrap align-items-center gap-2",
        shiny::actionButton(ns("snippets"), "Update snippets", class = "btn-sm btn-outline-primary"),
        shiny::span(class = "small text-muted", "The latest RAVE code snippets, from the internet.")
      ),
      shiny::uiOutput(ns("snippets_shared"))
    ),
    shidashi::card(
      "Templates",
      class = "ravedash-input-card",
      shiny::p(class = "small text-muted", "Template brains for the 3D viewer and the ANTs templates for registration."),
      shiny::uiOutput(ns("templates"))
    ),
    shiny::div(
      class = "row",
      shiny::div(class = "col-12 col-lg-6", shidashi::card(
        "R packages",
        class = "ravedash-input-card",
        tools = shiny::uiOutput(ns("update_button"), inline = TRUE),
        shiny::uiOutput(ns("r_packages")),
        shiny::uiOutput(ns("reinstall")),
        footer = shiny::tagList(
          shiny::div(
            class = "d-flex align-items-center gap-2",
            shiny::div(class = "flex-grow-1", footer_text_input(
              ns("r_name"), "Add R packages", "Add R packages: ggplot2 user/repo@ref"
            )),
            shiny::uiOutput(ns("r_add_button"), inline = TRUE)
          ),
          shiny::uiOutput(ns("r_lock"))
        )
      )),
      shiny::div(class = "col-12 col-lg-6", shidashi::card(
        "Python packages",
        class = "ravedash-input-card",
        shiny::uiOutput(ns("py_packages")),
        footer = shiny::tagList(
          shiny::div(
            class = "d-flex align-items-center gap-2",
            shiny::div(class = "flex-grow-1", footer_text_input(
              ns("py_name"), "Add Python packages", "Add Python packages: nibabel"
            )),
            shiny::tags$select(
              id = ns("py_method"), class = "form-select form-select-sm w-auto", `aria-label` = "Install with",
              shiny::tags$option(value = "conda", selected = NA, "conda"),
              shiny::tags$option(value = "pip", "pip")
            ),
            shiny::uiOutput(ns("py_add_button"), inline = TRUE)
          ),
          shiny::uiOutput(ns("py_lock"))
        )
      ))
    )
  )
}

# Whether a button that changes the profile's library or Python is shown
# disabled: the profile has problems, or `lock` (configure_lock()) says this
# account cannot. Without a build they stay enabled, and say that `rave` was
# not found.
configure_disabled <- function(ctx, state, lock) {
  rave_found(ctx$rave) && (length(state$problems) > 0 || !is.null(lock))
}

# Under an Add row: why this account cannot add to the profile's library or
# Python now (`lock`): for the build's, the commands an administrator runs
# (`commands`, named by the key Copy sends), each with Copy; for a profile's
# own, the reason. "" when it can, or without a build.
configure_lock_ui <- function(ctx, state, lock, commands, input) {
  if (!rave_found(ctx$rave) || length(state$problems) || is.null(lock)) {
    return("")
  }
  if (isTRUE(lock$admin)) {
    return(shiny::tagList(lapply(names(commands), function(key) command_row_ui(commands[[key]], key, input))))
  }
  shiny::p(class = "small text-muted mb-0 mt-1", lock$reason)
}

# "1 package", "<n> packages"
configure_count <- function(n) {
  sprintf("%d %s", n, if (n == 1) "package" else "packages")
}

# The packages in the profile's library
configure_r_packages_ui <- function(ctx, state) {
  if (length(state$problems)) {
    return(configure_unusable_ui())
  }
  packages <- library_packages(ctx, state$library)
  shiny::tagList(
    shiny::p(class = "small text-muted mb-1", sprintf(
      "%s in %s%s", configure_count(nrow(packages)), state$library,
      if (state$shared_library) " (shared by all accounts)" else ""
    )),
    problem_note(packages),
    page_table(packages, c("Package", "Version"))
  )
}

# The packages in the profile's Python environment (python_packages()); without
# one, why, and the folder the profile names for it, when it names one
configure_py_packages_ui <- function(state) {
  if (length(state$problems)) {
    return(configure_unusable_ui())
  }
  packages <- python_packages(state$python)
  if (is.null(packages)) {
    expected <- state$conda_env
    return(shiny::tagList(
      shiny::p(class = "small text-muted mb-0", state$py_lock$reason),
      # One piece of HTML: htmltools would put a line break before <code>
      if (length(expected) == 1 && !is.na(expected) && nzchar(expected)) {
        shiny::p(class = "small text-muted text-break mb-0 mt-1", shiny::HTML(sprintf(
          "Expected at <code>%s</code>", htmltools::htmlEscape(expected)
        )))
      }
    ))
  }
  shiny::tagList(
    shiny::p(class = "small text-muted mb-1", sprintf(
      "%s in %s%s", configure_count(nrow(packages)), state$python,
      if (state$shared_python) " (shared by all accounts)" else ""
    )),
    page_table(packages, c("Package", "Version", "Installer"))
  )
}

# The packages added before (profiles/additions.dcf) that the build's
# library lacks, for a profile whose library is the build's (`state`), as
# list(names, skipped): `names` can be installed again, `skipped` are Python
# packages that cannot while the profile has no Python for RAVE. NULL
# without a build, for a profile with a library of its own, or when the
# check fails (that is logged).
configure_reinstall_state <- function(ctx, state) {
  if (!rave_found(ctx$rave) || is.na(ctx$root) || !isTRUE(state$shared_library)) {
    return(NULL)
  }
  missing <- tryCatch(
    ravemanager:::missing_additions(
      file.path(ctx$root, "profiles", "additions.dcf"), state$library,
      if (isTRUE(state$shared_python)) state$python else ""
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

# The offer to install them again (an administrator's action), under the
# list of R packages
configure_reinstall_ui <- function(state, locked, ns) {
  if (is.null(state) || !(length(state$names) + length(state$skipped))) {
    return("")
  }
  n <- length(state$names)
  shiny::div(
    class = "small mt-2",
    shiny::p(class = "mb-1", "Added to RAVE before, and missing from this build:"),
    if (n) {
      shiny::tagList(
        shiny::tags$ul(class = "mb-2", lapply(state$names, function(name) shiny::tags$li(shiny::tags$code(name)))),
        shiny::actionButton(
          ns("reinstall"), sprintf("Reinstall %d %s added before", n, if (n == 1) "package" else "packages"),
          class = "btn-sm btn-outline-primary", disabled = locked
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

# The template brains the profile has (installed with Make default, or Add)
# and its ANTs templates (installed, or Add), with the profile's default. A
# list that cannot be read says so in a note above its table.
configure_templates_ui <- function(ctx, state, input) {
  if (length(state$problems)) {
    return(configure_unusable_ui())
  }
  profile <- state$path
  installed <- installed_brains(ctx, profile)
  fields <- tryCatch(ravemanager:::read_dcf_record(profile), error = function(e) {
    launcher_warn(ctx, sprintf("could not read the profile %s", profile), e, key = "profile-fields")
    structure(character(), problem = sprintf(
      "Could not read the profile, so its default template brain is not known: %s", conditionMessage(e)
    ))
  })
  default <- profile_saved_values(fields)[["template_subject"]]
  offered <- threebrain_template_names(ctx)
  brains <- unique(c(offered, installed))
  ants <- ants_template_names(ctx)
  ants_installed <- ants_installed_templates(state$data)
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
  # The install or update the dialog asks about (`args`) and its profile
  pending <- new.env(parent = emptyenv())

  # The last notice, which shows as a toast
  show <- function(result) {
    if (!is.null(result)) {
      notice(result)
      launcher_toast(result, session)
    }
  }

  # The profile chosen in the menu. The page keeps its own copy: Make default
  # can choose the account's own copy of a profile.
  chosen <- shiny::reactiveVal(configure_first_profile(ctx))
  shiny::observeEvent(input$profile, {
    path <- input_text(input$profile)
    if (nzchar(path) && !identical(path, chosen())) {
      chosen(path)
    }
  })

  # The chosen profile's state (configure_state()), which every card shows.
  # It is read again when another profile is chosen, and at the round of the
  # launcher's poll after a command started or ended (an install, a
  # download) or the profile's file changed: what it was read with is `seen`.
  # Each load is a new value (`load`), so the cards are drawn again even when
  # the state is the same: they read their lists (the packages, the
  # templates) as they are drawn.
  state <- shiny::reactiveVal(NULL)
  seen <- new.env(parent = emptyenv())
  seen$loads <- 0L
  state_key <- function(profile) {
    list(ctx$supervisor$serial, profile, if (nzchar(profile)) file.mtime(profile))
  }
  load_state <- function() {
    profile <- shiny::isolate(chosen())
    seen$key <- state_key(profile)
    seen$loads <- seen$loads + 1L
    found <- configure_state(ctx, profile)
    found$load <- seen$loads
    state(found)
  }
  launcher_poll(ctx, session, function() {
    if (!identical(state_key(shiny::isolate(chosen())), seen$key)) {
      load_state()
    }
  }, key = "lists")
  # Another profile chosen: also one chosen before this observer first ran
  # (the page's first value of the menu can differ from the server's), which
  # ignoreInit would miss
  shiny::observeEvent(chosen(), {
    if (!identical(state_key(chosen()), seen$key)) {
      load_state()
    }
  })

  # The menu follows the profiles there are; when the one chosen is gone,
  # the menu chooses the default one (or the first)
  listed <- new.env(parent = emptyenv())
  launcher_poll(ctx, session, function() {
    key <- launcher_profiles_key(ctx)
    if (identical(key, listed$key)) {
      return()
    }
    drawn <- is.null(listed$key)
    listed$key <- key
    if (drawn) {
      # The page was drawn with this list
      return()
    }
    choices <- launcher_profile_choices(ctx)
    current <- shiny::isolate(chosen())
    if (!any(vapply(choices$path, same_file, NA, b = current, USE.NAMES = FALSE))) {
      current <- configure_first_profile(ctx, choices)
      chosen(current)
    }
    shiny::updateSelectInput(session, "profile", choices = launcher_profile_options(choices), selected = current)
  }, key = "profiles")

  r_command <- shiny::reactive(package_command("r-", split_names(input$r_name)))
  py_prefix <- shiny::reactive(if (identical(input$py_method, "pip")) "pip-" else "py-")
  py_command <- shiny::reactive(package_command(py_prefix(), split_names(input$py_name)))
  reinstall <- shiny::reactive({
    shiny::req(state())
    configure_reinstall_state(ctx, state())
  })
  reinstall_command <- function() {
    found <- reinstall()
    if (is.null(found) || !length(found$names)) NULL else command_text(c("rave", "install", found$names))
  }

  output$profile_note <- shiny::renderUI({
    shiny::req(state())
    configure_profile_note(state())
  })
  output$r_packages <- shiny::renderUI({
    shiny::req(state())
    configure_r_packages_ui(ctx, state())
  })
  output$py_packages <- shiny::renderUI({
    shiny::req(state())
    configure_py_packages_ui(state())
  })
  output$update_button <- shiny::renderUI({
    shiny::req(state())
    shiny::actionButton(
      ns("update"), "Update RAVE", class = "btn-sm btn-outline-primary",
      disabled = configure_disabled(ctx, state(), state()$r_lock)
    )
  })
  output$r_add_button <- shiny::renderUI({
    shiny::req(state())
    shiny::actionButton(ns("r_add"), "Add", class = "btn-sm btn-primary",
                        disabled = configure_disabled(ctx, state(), state()$r_lock))
  })
  output$py_add_button <- shiny::renderUI({
    shiny::req(state())
    shiny::actionButton(ns("py_add"), "Add", class = "btn-sm btn-primary",
                        disabled = configure_disabled(ctx, state(), state()$py_lock))
  })
  output$r_lock <- shiny::renderUI({
    shiny::req(state())
    configure_lock_ui(ctx, state(), state()$r_lock, c(r = r_command(), update = "rave update"), ns("action"))
  })
  output$py_lock <- shiny::renderUI({
    shiny::req(state())
    configure_lock_ui(ctx, state(), state()$py_lock, c(py = py_command()), ns("action"))
  })
  output$reinstall <- shiny::renderUI({
    shiny::req(state())
    configure_reinstall_ui(reinstall(), !is.null(state()$r_lock), ns)
  })
  output$templates <- shiny::renderUI({
    shiny::req(state())
    configure_templates_ui(ctx, state(), ns("action"))
  })
  # The offer follows the snippet folders: it goes once the command has
  # linked the account's folder
  snippets_state <- shiny::reactiveVal(NULL)
  launcher_poll(ctx, session, function() {
    found <- configure_snippets_state(ctx)
    if (!identical(found, shiny::isolate(snippets_state()))) {
      snippets_state(found)
    }
  }, key = "snippets")
  output$snippets_shared <- shiny::renderUI(configure_snippets_ui(snippets_state(), ns))

  # ---- installs and updates: into the profile's library or Python ----

  # `rave <args>`, which changes the profile's library (`target` "r") or its
  # Python environment ("py"). The build's: an administrator, after the
  # dialog; a profile's own: now, when this account can write it and none of
  # its RAVE sessions of this build runs. `what` names it in a refusal.
  change_packages <- function(args, target, what) {
    if (!rave_found(ctx$rave)) {
      return(apps_notice("danger", rave_not_found_text))
    }
    profile <- state()
    if (length(profile$problems)) {
      return(configure_unusable_notice(profile))
    }
    lock <- if (target == "r") profile$r_lock else profile$py_lock
    shared <- if (target == "r") profile$shared_library else profile$shared_python
    command <- command_text(c("rave", args))
    if (!is.null(lock)) {
      if (isTRUE(lock$admin)) {
        return(apps_notice("danger", sprintf(
          "%s changes RAVE for every account, so it needs an administrator. An administrator runs: %s",
          what, command
        )))
      }
      return(apps_notice("danger", lock$reason))
    }
    if (isTRUE(shared)) {
      pending$args <- args
      pending$profile <- profile$path
      shiny::showModal(change_dialog(ns, command, change_blockers(ctx)))
      return(NULL)
    }
    running <- own_sessions_running(ctx)
    if (length(running)) {
      return(apps_notice("danger", sprintf(
        "RAVE is running (process %s): stop your RAVE sessions in Apps first, since they may use the packages %s replaces.",
        paste(running, collapse = ", "), command
      )))
    }
    queue_change(args, profile = profile$path, sup = ctx$supervisor)
    apps_notice("info", sprintf("Queued %s. The terminal panel shows it when it runs.", command))
  }

  # Continue in the dialog: an install or update into the build's library or
  # Python, which restarts the launcher when it ends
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
    queue_package_change(ctx, args, profile = pending$profile)
    # The notice adds what happens when it ends (launcher_toast())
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
    change_packages(c("install", paste0(prefix, names)), if (prefix == "r-") "r" else "py", what)
  }

  shiny::observeEvent(input$r_add, show(apps_try(
    add_packages(split_names(input$r_name), "r-", "Adding R packages")
  )))
  shiny::observeEvent(input$py_add, show(apps_try(
    add_packages(split_names(input$py_name), py_prefix(), "Adding Python packages")
  )))
  shiny::observeEvent(input$update, show(apps_try(
    change_packages("update", "r", "Updating RAVE")
  )))
  shiny::observeEvent(input$reinstall, show(apps_try({
    found <- reinstall()
    if (is.null(found)) {
      apps_notice("danger", rave_not_found_text)
    } else if (!length(found$names)) {
      apps_notice("info", "There is nothing to install again.")
    } else {
      change_packages(c("install", found$names), "r", "Installing packages again")
    }
  })))
  shiny::observeEvent(input$change_continue, show(apps_try(continue_change())))

  # ---- templates, snippets and subjects: every account, no dialog ----

  content_change <- function(args) {
    if (!rave_found(ctx$rave)) {
      return(apps_notice("danger", rave_not_found_text))
    }
    profile <- state()
    if (length(profile$problems)) {
      return(configure_unusable_notice(profile))
    }
    queue_change(args, profile = profile$path, sup = ctx$supervisor)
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

  # A sample subject by its name, or a URL, for ravecore::install_subject()
  install_sample <- function(what) {
    what <- input_text(what)
    if (!nzchar(what)) {
      return(apps_notice("danger", "Choose a sample subject, or paste a URL, first."))
    }
    if (!plain_name(what) && !grepl("^https?://[^[:space:]]+$", what, ignore.case = TRUE)) {
      return(apps_notice("danger", sprintf(
        "%s is neither a sample subject nor a URL that starts with http:// or https://.", what
      )))
    }
    content_change(c("subject", "install", what))
  }

  # A RAVE subject archive: a .zip file on this Mac, by its full path
  install_archive <- function(path) {
    path <- path.expand(input_text(path))
    if (!nzchar(path)) {
      return(apps_notice("danger", "Choose the subject's archive (.zip) first, or type its full path."))
    }
    if (!startsWith(path, "/")) {
      return(apps_notice("danger", sprintf("Type the full path of the archive, starting with /: %s", path)))
    }
    if (!grepl("[.]zip$", path, ignore.case = TRUE)) {
      return(apps_notice("danger", sprintf("%s is not a .zip file.", path)))
    }
    if (!file.exists(path) || dir.exists(path)) {
      return(apps_notice("danger", sprintf("%s is not there.", path)))
    }
    content_change(c("subject", "install", path))
  }

  install_openneuro <- function() {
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

  # Install, by the method chosen (sample data or URL first)
  install_subject <- function() {
    if (!rave_found(ctx$rave)) {
      return(apps_notice("danger", rave_not_found_text))
    }
    switch(
      input_text(input$subject_method),
      openneuro = install_openneuro(),
      archive = install_archive(input$subject_archive),
      install_sample(input$subject_sample)
    )
  }

  shiny::observeEvent(input$snippets, show(apps_try(content_change(c("snippets", "update")))))
  shiny::observeEvent(input$snippets_shared, show(apps_try(content_change(c("snippets", "use-shared")))))
  shiny::observeEvent(input$subject_install, show(apps_try(install_subject())))
  # RAVE.app's file chooser fills the archive's path
  shiny::observeEvent(input$archive_chosen, {
    value <- input_text(input$archive_chosen)
    if (nzchar(value)) {
      shiny::updateTextInput(session, "subject_archive", value = value)
    }
  })

  # ---- Make default: the template brain of the profile chosen ----

  # Saved where the Profile page's Validate & Save saves (profile_save_target()):
  # into a profile of the account's own, or, for an application profile, into
  # the account's own copy of it, which the menu then chooses. The default
  # profile stays as it is.
  make_default <- function(name) {
    profile <- state()
    if (length(profile$problems)) {
      return(configure_unusable_notice(profile))
    }
    if (!(name %in% ravemanager:::installed_template_subjects(profile$path))) {
      return(apps_notice("danger", sprintf("%s is not installed. Add it first, then make it the default.", name)))
    }
    target <- profile_save_target(ctx, profile$path)
    if (!is.null(target$problem)) {
      return(apps_notice("danger", target$problem))
    }
    profile_write(ctx, profile$path, c("threeBrain/template_subject" = name), target$path)
    if (same_file(target$path, profile$path)) {
      load_state()
    } else {
      shiny::updateSelectInput(
        session, "profile", choices = launcher_profile_options(launcher_profile_choices(ctx)),
        selected = target$path
      )
      chosen(target$path)
    }
    saved <- profile_entry(ctx, target$path)
    label <- if (is.null(saved)) target$path else saved$label
    apps_notice("success", sprintf("%s is the default template brain of %s now.", name, label))
  }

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
