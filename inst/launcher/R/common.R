# The launcher's page frame and the state its pages share. shidashi sources
# every file in R/ into each page's environment (the frame and each module
# page), so these files only define functions. The state lives in the
# launcher context, an environment ravemanager::start_launcher() creates once
# and puts in options(rave.launcher.context).

# ---- the launcher context ----

launcher_context <- function() {
  ctx <- getOption("rave.launcher.context")
  if (!is.environment(ctx)) {
    stop("The RAVE launcher is not running: start it with `rave launcher` ",
         "or ravemanager::start_launcher().", call. = FALSE)
  }
  ctx
}

# A context for the build `build` (BUILD, bin/rave, library/) and the account
# whose home is `home`: the build record, the launcher's folders, the
# supervisor, the terminal panel's state and the launcher's one poll (`poll`,
# R/poll.R). With no build (NULL or NA) the build, its root and `rave` are NA
# and the record's fields are "".
# `installer_profile` is the default profile until the account saves another
# on the Profile page (launcher_default_profile()).
# What reaches outside the page, so tests give recorders: `reveal(path)` shows
# a file in Finder, `open(path)` opens a folder, `copy(text)` puts text on the
# clipboard, and `processes(marker)` lists the processes, of any account,
# whose command line has `marker` (marker_processes()). `remote` is the
# state of the RAVE server (R/remote-server.R), off until it is turned on.
# `name_packages` are
# the packages the lists of template brains, ANTs templates and demo subjects
# come from (R/content.R) and the one that reads a RAVE module's description
# (`modules`, ravepipeline, for About). `modules_dir` is the folder where
# ravepipeline installs RAVE's modules (modules.yaml and modules/<id>/).
# `addresses()` gives the IP addresses of this Mac (launcher_addresses()): a
# remote user's session listens on one of them.
new_launcher_context <- function(build, home = Sys.getenv("HOME"),
                                 rave = if (launcher_build_known(build)) file.path(build, "bin", "rave") else NA_character_,
                                 installer_profile = ravemanager:::launcher_installer_profile(),
                                 reveal = reveal_in_finder, open = open_in_finder,
                                 copy = copy_to_clipboard, processes = marker_processes,
                                 addresses = launcher_addresses) {
  if (!launcher_build_known(build)) {
    build <- NA_character_
  }
  ctx <- new.env(parent = emptyenv())
  ctx$build <- build
  ctx$root <- if (is.na(build)) NA_character_ else dirname(build)
  ctx$rave <- rave
  ctx$paths <- ravemanager:::launcher_paths(home)
  ctx$record <- ravemanager:::launcher_build_record(build)
  build_id <- ctx$record[["BuildId"]]
  # start: this build's sessions (`rave start` writes it), for the start of a
  # session and the sessions in other accounts before an install; session:
  # the prefix of every build's, for whether a session runs (Shut down and
  # `rave session stop` stop the sessions of every build)
  ctx$markers <- c(
    start = paste0("rave-pkg-start:", build_id),
    session = ravemanager:::session_marker_prefix,
    launcher = paste0("rave-pkg-launcher:", build_id),
    change = paste0("rave-pkg-change:", build_id)
  )
  ctx$installer_profile <- installer_profile
  ctx$reveal <- reveal
  ctx$open <- open
  ctx$copy <- copy
  ctx$processes <- processes
  ctx$addresses <- addresses
  ctx$name_packages <- c(threebrain = "threeBrain", ants = "rpyANTs", demo = "ravecore", modules = "ravepipeline")
  ctx$modules_dir <- file.path(tools::R_user_dir("raveio", "data"), "shidashi_modules")
  ctx$user <- ravemanager:::profile_user()
  # Goes up when something pages list has changed (profile, deleted session)
  ctx$serial <- 0L
  ctx$message <- NULL
  # The errors launcher_warn() has logged for each repeating handler
  ctx$warned <- list()
  ctx$terminal <- new.env(parent = emptyenv())
  ctx$terminal$path <- ctx$paths$launcher_log
  ctx$terminal$open <- identical(launcher_settings(ctx)[["TerminalOpen"]], "yes")
  ctx$terminal$serial <- 0L
  ctx$supervisor <- new_supervisor(rave, ctx$paths, on_start = function(job) {
    terminal_show(ctx, job$log, open = TRUE)
  })
  # The launcher's one poll, a round once a second: the supervisor's round
  # (launcher_start_ticking()) and what each page watches (launcher_poll()).
  # A function that fails is logged once for each distinct error.
  ctx$poll <- new_poll_registry(1, on_error = function(key, error) launcher_poll_failed(ctx, key, error))
  ctx$remote <- new_remote_state()
  ctx
}

# The IP addresses of this Mac a session or the RAVE server can listen on:
# 127.0.0.1 first, then the others `read()` finds (dipsaus' get_ip(), which
# reads ifconfig), without 0.0.0.0, which is every address rather than one.
# Only 127.0.0.1 when they cannot be read.
launcher_addresses <- function(read = function() asNamespace("dipsaus")$get_ip(FALSE)$available) {
  found <- tryCatch(as.character(read()), error = function(e) character())
  found <- found[!is.na(found) & nzchar(found) & found != "0.0.0.0"]
  unique(c("127.0.0.1", found))
}

# Whether `build` names a build (a launcher can run without one)
launcher_build_known <- function(build) {
  length(build) == 1 && !is.na(build) && nzchar(build)
}

# The launcher's settings for the account (user-settings.dcf)
launcher_settings <- function(ctx) {
  ravemanager:::read_launcher_settings(ctx$paths$settings)
}

# Changes some settings, keeping the others (and fields a newer launcher
# wrote)
update_launcher_settings <- function(ctx, ...) {
  values <- c(...)
  settings <- launcher_settings(ctx)
  settings[names(values)] <- as.character(values)
  ravemanager:::write_launcher_settings(settings, ctx$paths$settings)
  invisible(settings)
}

# Keeps the window size the frame page reported inside RAVE.app (`size`,
# list(width, height) in points) as WindowWidth and WindowHeight in
# user-settings.dcf: RAVE.app reads them when it opens its window, and never
# writes that file itself. Returns, invisibly, whether it saved: a value that
# is not two positive finite numbers is ignored.
save_window_size <- function(ctx, size) {
  value <- function(name) {
    if (!name %in% names(size)) {
      return(NA_real_)
    }
    number <- suppressWarnings(as.numeric(unlist(size[[name]], use.names = FALSE)))
    if (length(number) == 1 && is.finite(number) && number >= 1) round(number) else NA_real_
  }
  width <- value("width")
  height <- value("height")
  if (is.na(width) || is.na(height)) {
    return(invisible(FALSE))
  }
  update_launcher_settings(ctx, WindowWidth = format(width, scientific = FALSE),
                           WindowHeight = format(height, scientific = FALSE))
  invisible(TRUE)
}

# The default profile: the one the Profile page saved last (Profile in
# user-settings.dcf), while its file is there in the account's profiles
# folder or the application's (launcher_profile_listed()), otherwise the
# installer's. The pages start on it: the Profile page shows it, New session
# and Configuration choose it until another is chosen there.
launcher_default_profile <- function(ctx) {
  chosen <- launcher_settings(ctx)[["Profile"]]
  if (launcher_profile_listed(ctx, chosen)) chosen else ctx$installer_profile
}

# Whether `path` is a .dcf file in one of the two folders profiles are
# chosen from: the account's (~/Library/Application Support/RAVE/profiles)
# and the application's (the installer profile's folder). A file elsewhere,
# one an earlier launcher opened among them, is not used.
launcher_profile_listed <- function(ctx, path) {
  if (length(path) != 1 || is.na(path) || !nzchar(path) || !file.exists(path) || dir.exists(path) ||
      !grepl("[.]dcf$", path, ignore.case = TRUE)) {
    return(FALSE)
  }
  folders <- c(ctx$paths$profiles, ravemanager:::launcher_application_dir(ctx$installer_profile))
  folders <- folders[nzchar(folders)]
  normalizePath(dirname(path), mustWork = FALSE) %in% normalizePath(folders, mustWork = FALSE)
}

# Makes `path` the default profile (the Profile page's Validate & Save); an
# error means it is not. The change is made once the settings are saved: a
# log line that cannot be written does not make it fail.
set_default_profile <- function(ctx, path) {
  update_launcher_settings(ctx, Profile = path)
  ctx$serial <- ctx$serial + 1L
  tryCatch(
    ravemanager:::append_launcher_log(sprintf("default profile %s", path), paths = ctx$paths),
    error = function(e) NULL
  )
  invisible(path)
}

# What the menus of profiles depend on: the .dcf files in the two folders
# profiles are chosen from, with the times they changed, and the default
# profile. A page's poll draws its menu again when this changes.
launcher_profiles_key <- function(ctx) {
  folders <- c(ctx$paths$profiles, ravemanager:::launcher_application_dir(ctx$installer_profile))
  files <- unlist(lapply(folders[nzchar(folders)], function(folder) {
    sort(list.files(folder, pattern = "[.]dcf$", ignore.case = TRUE, full.names = TRUE))
  }), use.names = FALSE)
  list(files, file.mtime(files), launcher_settings(ctx)[["Profile"]])
}

# A profile's name for the pages: its label among the profiles to choose
# from (`choices`, launcher_profile_choices()), or, for a file not listed
# (deleted since), its name with "(missing)"
launcher_profile_label <- function(path, choices) {
  hit <- which(vapply(choices$path, same_file, NA, b = path, USE.NAMES = FALSE))
  if (length(hit)) {
    return(choices$label[[hit[[1]]]])
  }
  sprintf("%s (missing)", sub("[.]dcf$", "", basename(path), ignore.case = TRUE))
}

# The profiles of a menu, `choices` (launcher_profile_choices()), as shiny's
# choices: their paths, named by their labels
launcher_profile_options <- function(choices) {
  stats::setNames(choices$path, choices$label)
}

# Where the profile at `path` keeps RAVE's packages and downloads
# (ravemanager:::profile_targets(): library, python and data); a seam for
# tests
launcher_profile_targets <- function(path) {
  ravemanager:::profile_targets(path)
}

# Logs an error a handler caught, so the page's session goes on and the
# error is still on record: a WARN line "<what>: <message>" in launcher.log.
# A handler that repeats (a poll) gives `key`: each distinct message of that
# key is logged once (the newest 50 are remembered), not at every round.
launcher_warn <- function(ctx, what, error, key = NULL) {
  text <- sprintf("%s: %s", what, conditionMessage(error))
  if (length(key)) {
    seen <- ctx$warned[[key]]
    if (text %in% seen) {
      return(invisible(FALSE))
    }
    ctx$warned[[key]] <- utils::tail(c(seen, text), 50L)
  }
  tryCatch(
    ravemanager:::append_launcher_log(text, level = "WARN", paths = ctx$paths),
    error = function(e) NULL
  )
  invisible(TRUE)
}

# A message for the pages (what a task found out later): list(type, text)
launcher_message <- function(ctx, type, text) {
  ctx$message <- list(type = type, text = text, serial = (ctx$message$serial %||% 0L) + 1L)
  invisible(ctx$message)
}

# Ends the launcher so that `rave launcher` exits with status 75, "restart
# me" (after an install or update replaced packages the launcher has loaded)
launcher_restart <- function(ctx = launcher_context()) {
  ctx$exit_status <- 75L
  shiny::stopApp(75L)
}

# Opens a folder in Finder (`open`), the default of the context's `open`
open_in_finder <- function(path) {
  system2("/usr/bin/open", shQuote(path), wait = FALSE)
  invisible(path)
}

# Puts `text` on the clipboard (`pbcopy`), the default of the context's
# `copy`. The launcher runs in the account's own session, so the page needs
# no permission for it, in RAVE.app's window or in a browser.
copy_to_clipboard <- function(text) {
  con <- pipe("/usr/bin/pbcopy", "w")
  on.exit(close(con), add = TRUE)
  cat(text, file = con)
  invisible(text)
}

# ---- what the frame shows ----

# Whether the account may change the build's library (admins may); FALSE
# without a build
launcher_is_admin <- function(ctx) {
  launcher_build_known(ctx$build) && isTRUE(file.access(file.path(ctx$build, "library"), 2L) == 0L)
}

# The version of the installer's Python, "" when it is not installed (or
# there is no build); asked once
launcher_tool_versions <- function(ctx) {
  if (is.null(ctx$tools)) {
    version <- function(program) {
      if (is.na(ctx$root) || !file.exists(program)) {
        return("")
      }
      out <- tryCatch(suppressWarnings(system2(
        program, "--version", stdout = TRUE, stderr = TRUE, timeout = 10
      )), error = function(e) character())
      out <- trimws(out[nzchar(trimws(out))])
      if (length(out) && is.null(attr(out, "status"))) out[[1]] else ""
    }
    ctx$tools <- c(
      python = version(file.path(
        ctx$root, "ExternBin", "conda", "envs", "rave-rpymat-conda-env", "bin", "python"
      ))
    )
  }
  ctx$tools
}

# The build's age mark: how long ago the build last changed, from Updated in
# its UPDATED (BUILD's Date when there is no Updated that can be read), as a
# green circle under 91 days, a yellow one from 91 days and a red one from
# 182; "" when neither date can be read. (The escapes keep this file ASCII.)
launcher_age_mark <- function(record, today = Sys.Date()) {
  day <- function(name) {
    value <- if (name %in% names(record)) record[[name]] else ""
    if (length(value) != 1 || is.na(value) || !grepl("^[0-9]{4}-[0-9]{2}-[0-9]{2}", value)) {
      return(NA)
    }
    as.Date(substr(value, 1, 10), format = "%Y-%m-%d")
  }
  changed <- day("Updated")
  if (is.na(changed)) {
    changed <- day("Date")
  }
  if (is.na(changed)) {
    return("")
  }
  age <- as.numeric(as.Date(today) - changed)
  if (age >= 182) {
    "\U0001F534"
  } else if (age >= 91) {
    "\U0001F7E1"
  } else {
    "\U0001F7E2"
  }
}

# "Last updated 14 Dec 2026 by alice" from the build record (the day as the
# record has it), or "" when the build was never changed
launcher_updated_text <- function(record) {
  updated <- record[["Updated"]]
  if (!grepl("^[0-9]{4}-[0-9]{2}-[0-9]{2}", updated)) {
    return("")
  }
  day <- sprintf(
    "%d %s %s", as.integer(substr(updated, 9, 10)),
    month.abb[as.integer(substr(updated, 6, 7))], substr(updated, 1, 4)
  )
  by <- record[["UpdatedBy"]]
  paste0("Last updated ", day, if (nzchar(by)) paste0(" by ", by))
}

# The launcher's own script and style sheet (www/launcher)
launcher_dependency <- function() {
  htmltools::htmlDependency(
    "ravelauncher", "1.0", src = c(href = "launcher"),
    script = "launcher.js", stylesheet = "launcher.css"
  )
}

# The profiles to choose from (list_launcher_profiles()), as a data.frame of
# name, path, kind ("application" or "user"), writable and label: "default
# (Application)" for the installer's, "<name> (Application)" for one an
# administrator put in its folder, "<name> (User)" for the account's own
launcher_profile_choices <- function(ctx) {
  profiles <- ravemanager:::list_launcher_profiles(ctx$installer_profile, ctx$paths$profiles)
  where <- unname(c(application = "Application", user = "User")[profiles$kind])
  data.frame(
    name = as.character(profiles$name), path = as.character(profiles$path),
    kind = as.character(profiles$kind), writable = as.logical(profiles$writable),
    label = as.character(sprintf("%s (%s)", profiles$name, where)),
    stringsAsFactors = FALSE
  )
}

# The top bar's contents (index.html keeps the bar itself); the build is in
# the status bar. There is no profile here: each page that uses one has its
# own menu.
launcher_navbar <- function(ctx = launcher_context()) {
  shiny::tagList(
    launcher_dependency(),
    shiny::tags$ul(
      class = "navbar-nav",
      shiny::tags$li(class = "nav-item", shiny::tags$a(
        class = "nav-link", `data-shidashi-toggle` = "sidebar", href = "#", role = "button",
        `aria-label` = "Menu", shiny::icon("bars")
      ))
    ),
    shiny::tags$ul(
      class = "navbar-nav ms-auto",
      # The badge counts the sessions and the commands running; launcher.js
      # sets it, and its title says what runs and waits
      shiny::tags$li(class = "nav-item me-1", shiny::tags$button(
        id = "launcher_terminal_toggle", type = "button",
        class = "btn btn-sm btn-outline-secondary", title = "Terminal",
        shiny::icon("terminal"), " Terminal ",
        shiny::tags$span(id = "launcher_terminal_count", class = "badge text-bg-secondary", "0")
      )),
      shiny::tags$li(class = "nav-item", shiny::tags$a(
        class = "nav-link", href = "#", `data-shidashi-action` = "theme-toggle",
        role = "button", title = "Toggle theme", shiny::icon("moon")
      ))
    )
  )
}

# The status bar's items, a named character vector in this order:
# user, "<account> (admin)" (the kind, "admin" or "standard", only with a
# build); build, "RAVE <BuildId>" and the build's age mark
# (launcher_age_mark(), when it has one; only when the build record has an
# id); r, "R <version>" (the launcher's own R); python, "Python <version>"
# (only when installed)
launcher_status_items <- function(ctx) {
  tools <- launcher_tool_versions(ctx)
  python <- sub("^Python[[:space:]]+", "", tools[["python"]])
  build_id <- ctx$record[["BuildId"]]
  known <- launcher_build_known(ctx$build)
  c(
    user = paste(c(ctx$user, if (known) {
      if (launcher_is_admin(ctx)) "(admin)" else "(standard)"
    }), collapse = " "),
    build = if (length(build_id) == 1 && !is.na(build_id) && nzchar(build_id)) {
      mark <- launcher_age_mark(ctx$record)
      paste(c("RAVE", build_id, if (nzchar(mark)) mark), collapse = " ")
    },
    r = paste("R", as.character(getRversion())),
    python = if (nzchar(python)) paste("Python", python)
  )
}

# The status bar at the bottom of the window: its items, each a span the
# style sheet separates with a rule, then the sessions running, which the
# page fills. Nothing shows on hover: About has when the build last changed,
# by whom and how.
launcher_statusbar <- function(ctx = launcher_context()) {
  items <- launcher_status_items(ctx)
  shiny::tags$footer(
    id = "launcher_statusbar", class = "launcher-statusbar",
    shiny::tags$span(class = "launcher-status-items", lapply(names(items), function(name) {
      shiny::tags$span(
        class = paste0("launcher-status-item launcher-status-", name),
        items[[name]]
      )
    })),
    shiny::tags$span(id = "launcher_sessions_running", class = "launcher-sessions-running", "")
  )
}

# The terminal panel; the page fills it (www/launcher/launcher.js)
launcher_terminal <- function(ctx = launcher_context()) {
  shiny::tags$aside(
    id = "launcher_terminal", class = "launcher-terminal", `aria-label` = "Terminal",
    shiny::tags$div(
      class = "launcher-terminal-head",
      shiny::tags$strong("Terminal"),
      shiny::tags$select(class = "form-select form-select-sm launcher-terminal-select", `aria-label` = "Log"),
      shiny::tags$button(type = "button", class = "btn-close launcher-terminal-close", `aria-label` = "Close")
    ),
    shiny::tags$pre(id = "launcher_terminal_output", class = "launcher-terminal-output"),
    shiny::tags$div(
      class = "launcher-terminal-foot",
      shiny::tags$button(
        type = "button", class = "btn btn-sm btn-outline-secondary launcher-terminal-copy", "Copy"
      ),
      shiny::tags$button(
        type = "button", class = "btn btn-sm btn-outline-secondary launcher-terminal-reveal",
        "Show in Finder"
      ),
      shiny::tags$span(class = "small text-muted text-truncate launcher-terminal-path")
    )
  )
}

# The template functions index.html and the views call
page_title <- function(complete = TRUE) {
  "RAVE Launcher"
}

page_logo <- function(size = c("normal", "small", "large")) {
  "favicon.ico"
}
page_loader <- function() {
  NULL
}
body_class <- function() {
  "launcher-frame"
}
nav_class <- function() {
  c("shidashi-header", "navbar", "navbar-expand")
}
sidebar_class <- function() {
  character()
}
module_breadcrumb <- function() {}
frontpage <- function() {
  shiny::tags$p(class = "text-muted", "Choose a page on the left.")
}

# ---- the frame's server ----

# Sessions running, for the status bar and the Terminal badge: those the
# launcher started (their Session-*/server.dcf names a live process with the
# session marker of any build) and the running ones Apps last listed
launcher_sessions_running <- function(ctx) {
  pids <- integer()
  for (dcf in Sys.glob(file.path(ctx$paths$logs, "Session-*", "server.dcf"))) {
    record <- ravemanager:::read_state_dcf(dcf)
    pid <- suppressWarnings(as.integer(if ("Pid" %in% names(record)) record[["Pid"]] else NA))
    if (ravemanager:::process_has_marker(pid, ctx$markers[["session"]])) {
      pids <- c(pids, pid)
    }
  }
  listed <- ctx$sessions_listed
  if (is.data.frame(listed) && nrow(listed)) {
    pids <- c(pids, listed$pid[listed$status == "running"])
  }
  length(unique(pids[!is.na(pids)]))
}

launcher_frame_server <- function(input, output, session, ctx = launcher_context()) {
  # Apps opens first
  shidashi::switch_module("apps", session = session)
  terminal_server(input, output, session, ctx)

  last <- new.env(parent = emptyenv())
  last$counts <- NULL
  last$sessions_at <- 0
  last$sessions <- 0L
  status_poll <- function() {
    now <- as.numeric(Sys.time())
    if (now - last$sessions_at >= 5) {
      last$sessions_at <- now
      last$sessions <- launcher_sessions_running(ctx)
    }
    # The Terminal badge (`badge`): the sessions running and the commands
    # running, installs and downloads included; its title says the three
    queue <- queue_status(ctx$supervisor)
    counts <- list(
      commands = queue$running, queued = queue$queued, sessions = last$sessions,
      badge = last$sessions + queue$running
    )
    if (!identical(counts, last$counts)) {
      last$counts <- counts
      session$sendCustomMessage("ravelauncher.status", counts)
    }
  }

  # At each round of the launcher's poll (R/poll.R); an error is logged once
  launcher_poll(ctx, session, status_poll, key = "status")

  # Inside RAVE.app, the page reports the window's size after a resize; a
  # size that cannot be saved is logged once for each distinct error
  shiny::observeEvent(input$launcher_window_size, {
    tryCatch(save_window_size(ctx, input$launcher_window_size), error = function(e) {
      launcher_warn(ctx, "could not save the window size", e, key = "window_size")
    })
  }, ignoreInit = TRUE)
  invisible()
}
