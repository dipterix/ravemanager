#' @title Open launcher 2 of 'RAVE'
#' @description Starts launcher 2, a web page (a \pkg{Django} application
#' that ships with this package) that lists, starts and stops 'RAVE' sessions
#' and jobs by running the \code{rave} command. The function finds the Python
#' of the R package \pkg{rpymat}, checks that it imports \pkg{Django},
#' \pkg{waitress}, \pkg{whitenoise} and \pkg{psutil}, then runs the launcher
#' in the foreground until it stops; it runs it again when the launcher asks
#' for a restart (exit status 75).
#' @details Right after its first poll, and then every 10 minutes, the
#' launcher runs \code{rave job sweep}. The sweep stops every 'RAVE' session
#' of the account that has run longer than \code{SessionMaxDays} days (2 by
#' default; 0 turns this off), sessions started in the terminal included, and
#' deletes the logs of jobs that ended more than \code{LogKeepDays} days ago
#' (30 by default; 0 turns this off). So at the first start, such sessions
#' are stopped within seconds, before the launcher's settings page can
#' change the limit, and work not saved in them is lost. To keep them, write
#' the line \code{SessionMaxDays: 0} into the file \file{settings.dcf} in
#' \code{home} before the first start.
#'
#' Each person who uses the launcher may have at most \code{SessionLimit}
#' 'RAVE' sessions at a time (4 by default; 0 means no limit); sessions
#' started with \code{rave start} in the terminal do not count. When a start
#' goes beyond the limit, \code{SessionLimitAction} decides what happens:
#' \code{stop-oldest} (the default) starts the new session and then stops
#' that person's sessions with the earliest launch time, while \code{refuse}
#' refuses the new session; both settings apply from the next start, without
#' a restart of the launcher.
#'
#' \verb{HTTPS} is off by default (\code{HTTPS: no} in \file{settings.dcf}),
#' because some browsers with Secure DNS enabled block private-network DNS
#' answers. When turned on in Admin Tools (or with \code{HTTPS: auto} to
#' request a certificate automatically) with \verb{Caddy} (see \code{caddy}),
#' the launcher asks \code{CertBroker} (\url{https://cert.dipterix.org} by
#' default) for an \verb{HTTPS} certificate for its own name under
#' \verb{local.dipterix.org}. The private key is made on this computer and
#' never leaves it, while the name and this computer's private network address
#' become public in \verb{DNS}, and the name in Certificate Transparency logs.
#' When active, \verb{Caddy} serves both the launcher and its 'RAVE' sessions
#' over \verb{HTTPS}.
#' @param launch_browser whether the launcher opens the page in the default
#' web browser when it starts; after a restart, it opens the page only when
#' the address of the launcher changed; default is true
#' @param rave path of the \code{rave} command; the default is the
#' environment variable \verb{RAVE_CLI} when it is not empty, otherwise
#' \code{/Applications/rave/current/bin/rave}, or on \verb{Windows}
#' \code{bin/rave.exe} in the folder of the 'RAVE' installer (by default
#' \verb{Programs/RAVE} in the account's local application data)
#' @param python path of the Python executable; the default \code{NULL} is
#' the Python of the environment of \pkg{rpymat}
#' @param home folder where the launcher keeps its data; the default is the
#' environment variable \verb{RAVE_LAUNCHER2_HOME} when it is not empty,
#' otherwise the \code{launcher2} folder in the 'RAVE' folder of the
#' account's application support (on \verb{Windows}, of its local application
#' data)
#' @param caddy path of the \verb{Caddy} program, which serves the launcher
#' over \verb{HTTPS}; the default \code{NULL} is
#' \file{/Applications/rave/ExternBin/caddy/caddy} when it exists, otherwise
#' the \code{caddy} on the search path; without one, and for now always on
#' \verb{Windows}, the launcher serves \verb{HTTP} only
#' @param restart whether to run the launcher again inside this call when it
#' exits with status 75 (Restart); when \code{FALSE}, return \code{75L} so a
#' supervisor such as \code{RAVE.app} can restart and reload it; default is
#' true
#' @returns Invisible \code{0L} when the launcher stopped normally, invisible
#' \code{75L} when \code{restart} is \code{FALSE} and the launcher asked for a
#' restart, or an error when it could not start or ended with another exit
#' status.
#' @examples
#' if (interactive()) {
#'   ravemanager::start_launcher2()
#' }
#' @export
start_launcher2 <- function(launch_browser = TRUE, rave = launcher2_default_rave(),
                            python = NULL, home = launcher2_home(),
                            caddy = NULL, restart = TRUE) {
  # 1. Python
  if (is.null(python)) {
    if (!is_installed("rpymat")) {
      stop("Launcher 2 finds its Python through the R package rpymat, which is not installed.",
           call. = FALSE)
    }
    python <- launcher2_python()
  }
  # Absolute paths from here on, for the checks and for the launcher, which
  # runs `rave` in its data folder
  python <- launcher2_path(python)
  rave <- launcher2_path(rave)
  home <- launcher2_path(home)
  if (is.null(caddy)) {
    caddy <- launcher2_default_caddy()
  }
  caddy <- if (nzchar(caddy)) launcher2_path(caddy) else ""
  if (!file.exists(python)) {
    stop(sprintf("Launcher 2 needs rpymat's Python, which is not at %s.", python), call. = FALSE)
  }

  # 2. Python packages
  missing_modules <- launcher2_missing_modules(python)
  if (length(missing_modules)) {
    stop(sprintf(
      "Launcher 2 needs the Python packages django, waitress, whitenoise and psutil in %s; these do not import: %s.",
      python_folder(python), paste(missing_modules, collapse = ", ")
    ), call. = FALSE)
  }

  # 3. rave and the launcher itself
  if (!is_program(rave)) {
    stop(sprintf(
      "Launcher 2 runs the rave command, which is not at %s. Give its path: start_launcher2(rave = \"<path>\").",
      rave
    ), call. = FALSE)
  }
  manage <- launcher2_manage()
  if (!nzchar(manage) || !file.exists(manage)) {
    stop("This ravemanager has no launcher 2 (inst/launcher2/manage.py).", call. = FALSE)
  }

  # 4. Environment, put back on exit
  assets <- launcher2_assets()
  lacking <- setdiff(c("bootstrap", "fontawesome", "shidashi"), names(assets))
  if (length(lacking)) {
    message(sprintf(
      "Launcher 2 runs without the styles of %s: their R packages are not installed.",
      paste(lacking, collapse = ", ")
    ))
  }
  dir.create(home, showWarnings = FALSE, recursive = TRUE)
  comments <- launcher2_comment_dirs()
  new_env <- c(
    RAVE_LAUNCHER2_HOME = home,
    RAVE_LAUNCHER2_RAVE = rave,
    RAVE_LAUNCHER2_CADDY = caddy,
    RAVE_LAUNCHER2_ASSETS = paste(sprintf("%s=%s", names(assets), assets), collapse = "\n"),
    RAVE_LAUNCHER2_TIME_ZONE = launcher2_time_zone(),
    RAVE_LAUNCHER2_COMMENTS = comments[["launcher"]],
    RAVE_LAUNCHER2_VANILLA_COMMENTS = comments[["vanilla"]],
    DJANGO_SETTINGS_MODULE = "launcher2.settings",
    PYTHONDONTWRITEBYTECODE = "1"
  )
  old_env <- Sys.getenv(names(new_env), unset = NA_character_)
  on.exit({
    for (name in names(old_env)) {
      if (is.na(old_env[[name]])) {
        Sys.unsetenv(name)
      } else {
        restore <- list(old_env[[name]])
        names(restore) <- name
        do.call(Sys.setenv, restore)
      }
    }
  }, add = TRUE)
  do.call(Sys.setenv, as.list(new_env))

  # 5. Run, again after exit status 75. A run after a 75 is told so
  # (--restarted): it opens the browser only when its address changed, as
  # the page that asked for the restart reconnects by itself
  args <- c("-B", "-E", "-s", manage, "runlauncher", if (!launch_browser) "--no-browser")
  restarted <- FALSE

  if (is_installed("processx")) {
    processx <- asNamespace("processx")
  } else {
    processx <- NULL
  }
  
  repeat {
    status <- launcher2_run_python(
      python = python,
      args = c(args, if (restarted) "--restarted"),
      processx = processx
    )

    if (is.null(status)) {
      message("User interruption triggered.")
      return(invisible(0L))
    }

    status <- as.integer(status)
    if (identical(status, 75L)) {
      message("Launcher 2 restarts.")
      if (!isTRUE(restart)) {
        return(invisible(75L))
      }
      restarted <- TRUE
      Sys.sleep(0.5)
      next
    }
    if (!identical(status, 0L)) {
      stop(sprintf("Launcher 2 stopped with exit status %s; its messages are above.", status),
            call. = FALSE)
    }
    break
  }
  invisible(0L)
}

# Runs `python` with stdout/stderr inherited (so output goes straight to
# RAVE.app's O_APPEND launcher.log without pipe buffering). With processx,
# cleanup_tree tracks Python and its Caddy child (rave.py strips PROCESSX_*
# so detached RAVE sessions and jobs survive a restart) and SIGINT triggers a
# graceful TERM (stop_launcher()) followed by KILL within 5 s, inside
# RAVE.app's 10 s limit.
launcher2_run_python <- function(python, args, processx) {
  if (is.null(processx)) {
    status <- tryCatch(
      system2(python, shQuote(args), stdout = "", stderr = "", wait = TRUE),
      interrupt = function(e) NULL
    )
    return(if (is.null(status)) NULL else as.integer(status))
  }
  pr <- tryCatch(
    processx$process$new(
      command = python,
      args = args,
      stdin = "|",
      stdout = "",
      stderr = "",
      cleanup_tree = TRUE,
      wd = getwd(),
      env = if (length(stop_launcher_env())) c("current", stop_launcher_env())
    ),
    error = function(e) NULL
  )
  if (is.null(pr)) {
    return(NA_integer_)
  }
  on.exit({
    try(pr$kill_tree(), silent = TRUE)
  }, add = TRUE)
  tryCatch({
    while (pr$is_alive()) {
      pr$wait(200L)
    }
    as.integer(pr$get_exit_status() %||% NA_integer_)
  }, interrupt = function(e) {
    # Ask Python to stop cleanly first (so Caddy shuts down and removes
    # caddy.pid and launcher.dcf), then kill_tree() sweeps any survivor.
    stop_launcher(pr)
    deadline <- proc.time()[["elapsed"]] + 5
    while (isTRUE(tryCatch(pr$is_alive(), error = function(e) FALSE)) &&
           proc.time()[["elapsed"]] < deadline) {
      try(pr$wait(100L), silent = TRUE)
    }
    try(pr$kill_tree(), silent = TRUE)
    NULL
  })
}

# Entry point for the RAVE installer's `rave launcher`: records this R process's
# pid in <logs>/Launcher/launcher.dcf (rave_paths()$logs; written by runlauncher
# only when it holds the account lock) so RAVE.app recognizes ownership, stops
# it on quit, adopts it across relaunches, and handles exit status 75.
pkg_start_launcher <- function(launch_browser = TRUE, rave = launcher2_default_rave(),
                               python = NULL, home = launcher2_home(), caddy = NULL,
                               restart = TRUE, build_id = "") {
  record <- if (nzchar(account_home())) {
    file.path(rave_paths()$logs, "Launcher", "launcher.dcf")
  } else {
    ""
  }
  pid <- as.character(Sys.getpid())
  vars <- c(
    RAVE_LAUNCHER2_RECORD = record,
    RAVE_LAUNCHER2_OWNER_PID = pid,
    RAVE_LAUNCHER2_BUILD = as.character(build_id %||% "")
  )
  old <- Sys.getenv(names(vars), unset = NA_character_)
  on.exit({
    launcher2_remove_record(record, pid)
    for (name in names(old)) {
      if (is.na(old[[name]])) {
        Sys.unsetenv(name)
      } else {
        restore <- list(old[[name]])
        names(restore) <- name
        do.call(Sys.setenv, restore)
      }
    }
  }, add = TRUE)
  do.call(Sys.setenv, as.list(vars))
  start_launcher2(
    launch_browser = launch_browser,
    rave = rave,
    python = python,
    home = home,
    caddy = caddy,
    restart = restart
  )
}

launcher2_remove_record <- function(path, pid) {
  if (!nzchar(path) || !file.exists(path)) {
    return(invisible(FALSE))
  }
  lines <- tryCatch(readLines(path, warn = FALSE), error = function(e) character())
  owner <- sub("^Pid:[[:space:]]*", "", grep("^Pid:[[:space:]]*", lines, value = TRUE))
  if (length(owner) && identical(trimws(owner[[1L]]), as.character(pid))) {
    unlink(path)
    return(invisible(TRUE))
  }
  invisible(FALSE)
}

# launcher2_default_rave() and launcher2_default_caddy(), the defaults of
# `rave` and `caddy`, are in R/system-helpers.R: they differ between macOS,
# Windows and Linux.

launcher2_home <- function() {
  path <- Sys.getenv("RAVE_LAUNCHER2_HOME", unset = "")
  if (nzchar(path)) {
    return(path)
  }
  file.path(rave_paths()$support, "launcher2")
}

launcher2_python <- function() {
  conda_env_python(asNamespace("rpymat")$env_path())
}

# The local time zone, such as "America/New_York", for the launcher to show
# times in, from base R (Sys.timezone(), which knows it on macOS and on
# Windows); "" when R does not know it, and the launcher then looks itself
launcher2_time_zone <- function() {
  zone <- tryCatch(Sys.timezone(), error = function(e) NA_character_)
  if (length(zone) != 1L || is.na(zone)) "" else as.character(zone)
}

# The two comment folders the launcher reads, as R knows them: `launcher`,
# `comments` in the account's RAVE folder (rave_paths()$support), where the
# sessions of the installer's profiles save; `vanilla`, ravepipeline's own
# default comment_dir (~/rave_data/comment_dir, vanilla_rave_data()), where
# RAVE started without a profile saves. A folder that RAVE_LAUNCHER2_COMMENTS
# or RAVE_LAUNCHER2_VANILLA_COMMENTS names is kept. R gives them to the
# launcher so it reads the folders R writes to: on Windows, R's home folder
# (Documents) is not Python's. Without a home folder (`home` empty) the
# others are "", and the launcher uses its own defaults, as before.
launcher2_comment_dirs <- function(home = account_home()) {
  folders <- c(
    launcher = Sys.getenv("RAVE_LAUNCHER2_COMMENTS", unset = ""),
    vanilla = Sys.getenv("RAVE_LAUNCHER2_VANILLA_COMMENTS", unset = "")
  )
  if (!is.character(home) || length(home) != 1L || is.na(home) || !nzchar(home)) {
    return(folders)
  }
  defaults <- c(
    launcher = file.path(rave_paths(home)$support, "comments"),
    vanilla = file.path(vanilla_rave_data(home), "comment_dir")
  )
  empty <- !nzchar(trimws(folders))
  folders[empty] <- defaults[empty]
  folders
}

# `path` with "~" expanded and, when relative, taken from the working folder.
# Links stay as given (no normalizePath()): /Applications/rave/current links
# to the build of an R version, which an update to another R version
# deletes, and a virtual environment's bin/python is a link that Python
# follows only as given (PEP 405).
launcher2_path <- function(path) {
  path <- expand_own_home(path)
  if (nzchar(path) && !is_full_path(path)) {
    path <- file.path(getwd(), path)
  }
  path
}

launcher2_manage <- function() {
  system.file("launcher2", "manage.py", package = "ravemanager")
}

# The names among `modules` that `python` fails to import
launcher2_missing_modules <- function(python, modules = c("django", "waitress", "whitenoise", "psutil")) {
  code <- paste(
    "import importlib",
    sprintf("names = [%s]", paste(sprintf("'%s'", modules), collapse = ", ")),
    "bad = []",
    "for name in names:",
    "    try:",
    "        importlib.import_module(name)",
    "    except Exception:",
    "        bad.append(name)",
    "print(' '.join(bad))",
    sep = "\n"
  )
  out <- suppressWarnings(system2(
    python, shQuote(c("-B", "-E", "-s", "-c", code)), stdout = TRUE, stderr = TRUE
  ))
  status <- attr(out, "status")
  if (!is.null(status) && !identical(as.integer(status), 0L)) {
    stop(sprintf("Could not run %s: %s", python, paste(out, collapse = "\n")), call. = FALSE)
  }
  out <- trimws(out)
  out <- out[nzchar(out)]
  if (!length(out)) {
    return(character())
  }
  found <- strsplit(out[[length(out)]], " +")[[1]]
  found[found %in% modules]
}

# The folders of the R packages whose styles the launcher serves; only those
# that exist
launcher2_assets <- function() {
  assets <- c(
    bootstrap = system.file("css-precompiled", "5", package = "bslib"),
    fontawesome = system.file("fontawesome", package = "fontawesome"),
    shidashi = system.file("builtin-templates", "bslib-bare", "www", package = "shidashi"),
    ravemanager = system.file("www", package = "ravemanager")
  )
  assets[nzchar(assets) & dir.exists(assets)]
}
