# The RAVE launcher's app (inst/launcher, a shidashi app) as each account runs
# it: start_launcher(), which start-launcher.R (`rave launcher`) calls and
# people can call from R, and its helpers. Base R and utils only: shiny,
# shidashi and httpuv are reached through asNamespace() once the launcher
# starts; RAVE's library has them, this package does not depend on them.

#' Open the 'RAVE' launcher
#'
#' @description
#' Opens the 'RAVE' launcher, the page that lists, starts and stops 'RAVE'
#' sessions and shows the logs of the commands it runs. The 'RAVE' installer
#' for 'macOS' shows it in a window of its own (\verb{rave launcher}); this
#' function opens the same launcher from a plain R session, for example
#' \code{Rscript --vanilla -e 'ravemanager::start_launcher()'}.
#'
#' @details
#' This is the vanilla launcher in one call, for the R of a 'RAVE' build or
#' for a developer's R. The launcher needs the packages \pkg{shiny},
#' \pkg{shidashi}, \pkg{processx} and \pkg{httpuv}, which the 'RAVE'
#' library has. This package uses base R and \pkg{utils} only and reaches
#' those packages through their namespaces once the launcher starts, so it
#' depends on none of them.
#'
#' One launcher runs for each account. When it runs already, the function
#' prints its address as \verb{URL: <address>}, opens it when
#' \code{launch_browser} is true, and returns. Otherwise it prunes old
#' launcher logs, copies the launcher's files to the account's
#' \verb{~/Library/Application Support/RAVE/LauncherApp} folder, picks the
#' port, records the launcher in
#' \verb{~/Library/Logs/RAVE/Launcher/launcher.dcf}, prints its address, and
#' runs it until it is stopped, for example with an interrupt. The record is
#' removed when the launcher stops.
#'
#' An interrupt (\verb{Ctrl+C}, or the one the 'RAVE' window sends when it
#' closes) stops the launcher. It cancels the downloads of templates,
#' subjects and snippets that run or wait, and never an install or an update:
#' one that runs goes on to its end, and its 'RAVE' sessions go on as well.
#'
#' The 'RAVE' build the launcher works with is the folder above the library
#' this package was loaded from, when that folder has \verb{bin/rave};
#' otherwise the build named in the installer's profile, when that build has
#' \verb{bin/rave}. The installer's profile is the file that the environment
#' variable \verb{RAVE_PKG_PROFILE} names (\verb{rave launcher} sets it),
#' otherwise \verb{/Applications/rave/profiles/rave.dcf}, which the 'RAVE'
#' installer for 'macOS' puts there. Without a build the launcher still
#' opens, but cannot run 'RAVE' commands. The function applies no profile
#' and changes no environment variable.
#'
#' @param port the port to listen on, a number from 1024 to 65535; default is
#' \code{NULL}, a free port
#' @param launch_browser whether to open the launcher in the web browser;
#' default is true
#' @returns Invisibly, an integer: 0 when the launcher has stopped or was
#' running already, or 75 when it stopped to be started again (after 'RAVE'
#' was updated). Errors, such as a port that is in use, are signaled.
#' @examples
#'
#' if (interactive()) {
#'   ravemanager::start_launcher()
#' }
#'
#' @export
start_launcher <- function(port = NULL, launch_browser = TRUE) {
  if (!is.null(port)) {
    port <- suppressWarnings(as.integer(port))
    if (length(port) != 1 || is.na(port) || port < 1024L || port > 65535L) {
      stop("`port` must be a number from 1024 to 65535, or NULL for a free port", call. = FALSE)
    }
  }
  launch_browser <- isTRUE(launch_browser)

  installer_profile <- launcher_installer_profile()
  build <- launcher_build(installer_profile = installer_profile)
  record <- launcher_build_record(build)
  paths <- launcher_paths()
  log <- function(text, level = "INFO") {
    tryCatch(append_launcher_log(text, level = level, paths = paths), error = function(e) NULL)
  }

  # A launcher that runs already is reused
  other <- read_state_dcf(file.path(paths$launcher, "launcher.dcf"))
  if (launcher_is_live(other, record[["BuildId"]])) {
    url <- state_field(other, "URL")
    if (!nzchar(url)) {
      url <- sprintf("http://127.0.0.1:%s/", state_field(other, "Port"))
    }
    log(sprintf("reused the launcher at %s (pid %s)", url, state_field(other, "Pid")))
    cat("URL: ", url, "\n", sep = "")
    flush(stdout())
    if (launch_browser) {
      utils::browseURL(url)
    }
    return(invisible(0L))
  }

  status <- run_launcher(
    paths = paths, build = build, record = record,
    installer_profile = installer_profile,
    port = port, launch_browser = launch_browser, log = log
  )
  invisible(status)
}

# Runs the package's launcher app for the account until it stops: what
# start_launcher() does when no launcher runs. Returns 0, or 75 when the app
# stopped to be restarted; an error is logged and signaled again. An
# interrupt returns 0 once the downloads the launcher runs or has queued are
# stopped. The options it sets and shidashi's root_path are put back when it
# stops.
run_launcher <- function(paths, build, record, installer_profile, port, launch_browser, log) {
  shiny <- asNamespace("shiny")
  shidashi <- asNamespace("shidashi")
  dcf <- file.path(paths$launcher, "launcher.dcf")
  build_id <- record[["BuildId"]]
  wrote_record <- FALSE
  ctx <- NULL
  old_options <- NULL
  set_root <- FALSE
  old_root <- NULL

  status <- tryCatch({
    # launcher.log past 10 MB is rotated now, before this launcher runs any
    # command (rotate_log())
    tryCatch(
      rotate_log(paths$launcher_log),
      error = function(e) log(sprintf("could not rotate launcher.log: %s", conditionMessage(e)), "WARN")
    )
    # Old logs go (LogKeepDays of user-settings.dcf; 0 keeps them); a
    # session's log folder stays while the session runs. A folder that is
    # not a session's never counts as running.
    session_running <- function(id) {
      tryCatch({
        if (!grepl(session_id_pattern, id)) {
          return(FALSE)
        }
        server <- read_state_dcf(file.path(session_log_dir(id, paths), "server.dcf"))
        process_has_marker(state_field(server, "Pid"), session_marker_prefix)
      }, error = function(e) FALSE)
    }
    tryCatch({
      keep_days <- launcher_log_keep_days(paths)
      if (keep_days > 0) {
        prune_launcher_logs(paths, days = keep_days, session_running = session_running)
      }
    }, error = function(e) log(sprintf("could not prune old logs: %s", conditionMessage(e)), "WARN"))
    tryCatch(
      remove_legacy_logs(paths),
      error = function(e) log(sprintf("could not remove old logs: %s", conditionMessage(e)), "WARN")
    )

    # The account's copy of the app, with a ui.R that names it
    app <- normalizePath(copy_launcher_app(system.file("launcher", package = "ravemanager"), paths$app))
    writeLines(c(
      "# Written by ravemanager::start_launcher() at each start: shidashi's page of this copy",
      sprintf("shidashi::template_settings$set(root_path = %s)", deparse(app)),
      "shidashi::adminlte_ui()"
    ), file.path(app, "ui.R"))

    if (is.null(port)) {
      port <- asNamespace("httpuv")$randomPort(host = "127.0.0.1")
    } else {
      owner <- port_owner(port)
      if (!is.null(owner)) {
        stop(sprintf("port %d is in use by %s (process %s).", port, owner[["command"]], owner[["pid"]]),
             call. = FALSE)
      }
    }
    url <- sprintf("http://127.0.0.1:%d/", port)
    write_state_dcf(dcf, c(
      Pid = Sys.getpid(), Port = port, URL = url, Started = iso_time(),
      Build = build_id, RVersion = record[["RVersion"]], Updated = record[["Updated"]]
    ))
    wrote_record <- TRUE
    log(sprintf("started (pid %d, %s, build %s)", Sys.getpid(), url, if (nzchar(build_id)) build_id else "none"))
    # What CI reads to see that the launcher runs on the build's library
    log(sprintf("library paths: %s", paste(.libPaths(), collapse = ", ")))
    cat("URL: ", url, "\n", sep = "")
    flush(stdout())

    # The launcher's functions, its context and the supervisor's rounds
    launcher <- new.env(parent = globalenv())
    for (file in sort(list.files(file.path(app, "R"), pattern = "[.]R$", full.names = TRUE))) {
      sys.source(file, envir = launcher)
    }
    ctx <- launcher$new_launcher_context(build = build, installer_profile = installer_profile)
    # A plot device (shidashi sets graphics colors for each page) writes
    # nowhere
    old_options <- options(rave.launcher.context = ctx, device = function(...) grDevices::pdf(NULL))
    launcher$launcher_start_ticking(ctx)
    # The RAVE server listens again when it was on (ServerEnabled); why it
    # cannot is logged and shows on the Remote Connection page
    tryCatch(
      launcher$remote_server_resume(ctx),
      error = function(e) log(sprintf("could not start the RAVE server: %s", conditionMessage(e)), "WARN")
    )
    old_root <- shidashi$template_settings$get("root_path")
    set_root <- TRUE
    shidashi$template_settings$set(root_path = app)

    value <- tryCatch(
      shiny$runApp(shiny$shinyAppDir(app), host = "127.0.0.1", port = port, launch.browser = launch_browser),
      interrupt = function(e) {
        # An interrupt (RAVE.app's SIGINT, Ctrl+C on `rave launcher`) ends
        # the launcher, and the downloads it runs or has queued with it;
        # installs and updates go on (launcher_cancel_downloads() in the
        # app's R/supervisor.R). A second interrupt cuts the wait short.
        tryCatch(
          launcher$launcher_cancel_downloads(ctx),
          error = function(e) log(sprintf("could not stop the downloads: %s", conditionMessage(e)), "WARN"),
          interrupt = function(e) log("interrupted while stopping the downloads", "WARN")
        )
        0L
      }
    )
    launcher_exit_status(value)
  }, error = function(e) {
    log(conditionMessage(e), "ERROR")
    e
  }, finally = {
    if (is.environment(ctx)) {
      ctx$stopping <- TRUE
      # The RAVE server goes with the launcher; the sessions it started go on
      tryCatch(
        launcher$remote_server_stop(ctx),
        error = function(e) log(sprintf("could not stop the RAVE server: %s", conditionMessage(e)), "WARN")
      )
    }
    if (!is.null(old_options)) {
      options(old_options)
    }
    if (set_root) {
      shidashi$template_settings$set(root_path = old_root)
    }
    if (wrote_record && identical(state_field(read_state_dcf(dcf), "Pid"), as.character(Sys.getpid()))) {
      unlink(dcf)
    }
  })

  if (inherits(status, "error")) {
    log("stopped after an error", "ERROR")
    stop(conditionMessage(status), call. = FALSE)
  }
  log(if (identical(status, 75L)) "stopped to restart (exit status 75)" else "stopped")
  status
}

# The exit status of a launcher app that stopped with `value` (what
# shiny::runApp() returned): 75 when it stopped to be started again
# (launcher_restart(), after an install or update replaced packages it has
# loaded), otherwise 0. RAVE.app starts it again by itself; a launcher
# started in Terminal (`rave launcher`) or from R does not, so for 75 one
# line on the console (stderr) says to start it again.
launcher_exit_status <- function(value) {
  value <- suppressWarnings(as.integer(value))
  if (length(value) != 1 || is.na(value) || value != 75L) {
    return(0L)
  }
  message(
    "The RAVE launcher stopped to load the new packages. Start it again: `rave launcher` in ",
    "Terminal, or ravemanager::start_launcher() in R (RAVE.app does this by itself)."
  )
  75L
}

# A field of a record read_state_dcf() gave, "" when it is not there
state_field <- function(values, name) {
  if (name %in% names(values)) values[[name]] else ""
}

# The RAVE build the launcher works with, or NULL: the folder above the
# library ravemanager was loaded from (`rave launcher` runs R on
# <build>/library), otherwise the installer profile's build/root (see
# launcher_installer_profile()); either one only when it has bin/rave
launcher_build <- function(package_path = system.file(package = "ravemanager"),
                           installer_profile = launcher_installer_profile()) {
  candidates <- character()
  if (length(package_path) == 1 && !is.na(package_path) && nzchar(package_path)) {
    candidates <- dirname(dirname(package_path))
  }
  if (length(installer_profile) == 1 && !is.na(installer_profile) && nzchar(installer_profile)) {
    candidates <- c(candidates, state_field(read_state_dcf(installer_profile), "build/root"))
  }
  for (build in candidates) {
    if (nzchar(build) && file.exists(file.path(build, "bin", "rave"))) {
      return(build)
    }
  }
  NULL
}

# The record of `build` as read_build_record() gives it; with no build (NULL
# or NA) every field is ""
launcher_build_record <- function(build) {
  if (length(build) != 1 || is.na(build)) {
    build <- tempfile("no-build-")
  }
  read_build_record(build)
}

# The installer's profile: RAVE_PKG_PROFILE, which `rave` sets, otherwise
# the installer's <root>/profiles/rave.dcf when that file is there (the file
# `rave` sets RAVE_PKG_PROFILE to), otherwise "". The root is
# /Applications/rave. RAVE_PKG_ROOT replaces it only as a test seam (tests
# point it at a fake root, or at an empty folder so the real
# /Applications/rave is never read); it is not for users.
launcher_installer_profile <- function(env = Sys.getenv("RAVE_PKG_PROFILE"),
                                       root = Sys.getenv("RAVE_PKG_ROOT", "/Applications/rave")) {
  if (length(env) == 1 && !is.na(env) && nzchar(env)) {
    return(env)
  }
  if (length(root) == 1 && !is.na(root) && nzchar(root)) {
    path <- file.path(root, "profiles", "rave.dcf")
    if (file.exists(path) && !dir.exists(path)) {
      return(path)
    }
  }
  ""
}

# Whether launcher.dcf's record `other` names a launcher that runs now for the
# build `build_id` ("" for none): another process, recorded for the same
# build, that has the launcher marker (`rave launcher` puts it on R's command
# line) or listens on the recorded port itself (a launcher started from R has
# no marker), and whose port takes a TCP connection. A reply is not needed: a
# launcher whose R is busy does not reply in time, and is still reused.
launcher_is_live <- function(other, build_id) {
  pid <- suppressWarnings(as.integer(state_field(other, "Pid")))
  if (length(pid) != 1 || is.na(pid) || pid == Sys.getpid() ||
      !identical(state_field(other, "Build"), build_id)) {
    return(FALSE)
  }
  port <- state_field(other, "Port")
  marked <- nzchar(build_id) && process_has_marker(pid, paste0("rave-pkg-launcher:", build_id))
  (marked || process_owns_port(pid, port)) && port_accepts(port)
}

# Copies the launcher app in `source` (the package's launcher folder) into
# `target`, the account's LauncherApp folder, and returns `target`. A shidashi
# app writes into its own folder, and the package's folder may be read-only,
# so each account runs a copy. Everything in `target` is replaced, so a file
# left by an older launcher or by shidashi goes, except user-settings.dcf: the
# launcher's own settings for the account. The copies are the account's (they
# do not keep the package's read-only modes), so the next start can replace
# them. A `source` that is not the app stops before `target` is touched.
copy_launcher_app <- function(source, target) {
  if (length(source) != 1 || is.na(source) || !dir.exists(source) ||
      !file.exists(file.path(source, "index.html"))) {
    stop(sprintf("%s is not the launcher app: it has no index.html", source), call. = FALSE)
  }
  dir.create(target, recursive = TRUE, showWarnings = FALSE)
  if (!dir.exists(target)) {
    stop(sprintf("Cannot make the launcher's folder %s", target), call. = FALSE)
  }
  keep <- "user-settings.dcf"
  old <- list.files(target, all.files = TRUE, no.. = TRUE, full.names = TRUE)
  unlink(old[basename(old) != keep], recursive = TRUE, force = TRUE)

  entries <- list.files(source, all.files = TRUE, no.. = TRUE, full.names = TRUE)
  entries <- entries[basename(entries) != keep]
  copied <- file.copy(entries, target, recursive = TRUE, overwrite = TRUE, copy.mode = FALSE)
  if (!all(copied)) {
    stop(sprintf(
      "Cannot copy the launcher app to %s: %s", target,
      paste(basename(entries[!copied]), collapse = ", ")
    ), call. = FALSE)
  }
  target
}
