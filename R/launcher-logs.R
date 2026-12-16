# Logs of the RAVE launcher under ~/Library/Logs/RAVE: line format, rotation
# and pruning. Base R only; everything is internal.
#
# The launcher has one log, Launcher/launcher.log (launcher_paths()$launcher_log).
# Several processes add to it at once, each opening it for appending
# (O_APPEND), so their lines may interleave but none is overwritten: the
# launcher's event lines (append_launcher_log()), RAVE.app's capture of the
# launcher's console and its own "# RAVE.app" notes, and every command the
# launcher runs (`rave --log <launcher.log> ...`, with its `# command:`
# header and `# finished` footer). A RAVE session writes its own output to
# Session-<ID>/console.log instead. The file is rotated only where none of
# the launcher's own commands writes into it (rotate_log()), never as a line
# is added.

launcher_log_levels <- c("INFO", "WARN", "ERROR")

# One launcher.log line: "<iso time> INFO  text" (the level is padded to 5
# characters, then one space)
log_line <- function(text, level = "INFO", time = Sys.time()) {
  level <- match.arg(level, launcher_log_levels)
  sprintf("%s %-5s %s", iso_time(time), level, text)
}

# Adds a line to Launcher/launcher.log. It never rotates the file: a command
# may be writing into it (rotate_log() says who rotates it, and when).
append_launcher_log <- function(text, level = "INFO", paths = launcher_paths()) {
  path <- paths$launcher_log
  dir.create(dirname(path), recursive = TRUE, showWarnings = FALSE)
  cat(log_line(text, level), "\n", file = path, append = TRUE, sep = "")
  invisible(path)
}

# When `path` is bigger than `max_bytes`: copies it to `path.1` (replacing an
# older one), then empties it (copy and truncate); TRUE when it did. The file
# itself stays, so every process that has it open for appending (RAVE.app,
# a command that runs) writes on into it, from its new end. A rename would
# leave them writing into `path.1`. What another process writes between the
# copy and the truncation is lost. launcher.log is rotated where none of the
# launcher's own commands writes into it, so a command's output, its footer
# and the launcher's line about its end stay in one file: by the launcher
# when it starts (run_launcher()) and before it starts a job while no other
# job writes into it (start_job() in inst/launcher/R/supervisor.R), and by
# RAVE.app before it starts a launcher and, at a shut down, once no install
# or update runs. The output of a command these points do not wait for, such
# as one another launcher started, can still be split
# (installer/macos/README.md says which).
rotate_log <- function(path, max_bytes = 10 * 1024^2) {
  size <- file.size(path)
  if (is.na(size) || size <= max_bytes) {
    return(FALSE)
  }
  if (!isTRUE(file.copy(path, paste0(path, ".1"), overwrite = TRUE))) {
    return(FALSE)
  }
  # Opening for writing empties the file in place
  con <- tryCatch(file(path, open = "wb"), error = function(e) NULL)
  if (is.null(con)) {
    return(FALSE)
  }
  close(con)
  TRUE
}

# How many days the launcher keeps the log folder of a session that is not
# running: LogKeepDays of user-settings.dcf (settings_days()), 0 for ever
launcher_log_keep_days <- function(paths = launcher_paths()) {
  settings_days(read_launcher_settings(paths$settings), "LogKeepDays")
}

# Deletes old launcher logs and returns the deleted paths, invisibly: a
# `Session-*` folder goes when its server.dcf (or, without one, the folder)
# is older than `days` and `session_running(<session id>)` is FALSE. The
# files of Launcher/ (launcher.log, launcher.log.1, launcher.dcf) are never
# deleted; launcher.log keeps one older part, launcher.log.1 (rotate_log()).
prune_launcher_logs <- function(paths = launcher_paths(), now = Sys.time(),
                                days = 30, session_running = function(id) FALSE) {
  deleted <- character()
  cutoff <- now - days * 86400

  folders <- list.files(paths$logs, pattern = "^Session-", full.names = TRUE)
  for (folder in folders[dir.exists(folders)]) {
    marker <- file.path(folder, "server.dcf")
    stamp <- file.mtime(if (file.exists(marker)) marker else folder)
    if (is.na(stamp) || stamp >= cutoff) {
      next
    }
    id <- paste0("session-", sub("^Session-", "", basename(folder)))
    if (!isTRUE(session_running(id))) {
      unlink(folder, recursive = TRUE)
      deleted <- c(deleted, folder)
    }
  }
  invisible(deleted)
}

# Deletes the log files that earlier RAVE builds wrote and this one does not,
# and returns the paths it deleted, invisibly. The launcher calls it at each
# start, after pruning.
# - First, the files of the RAVE.app of phase 2, from before the launcher:
#   rave.log, rave.log.1, rave.pid, rave.port and rave-warnings.txt. While
#   rave.pid names a RAVE that runs (a process with the marker
#   rave-pkg-start:, of any build), all five stay: that app finds its RAVE
#   through them.
# - Then, in any case, the logs of the B3 build (phase 3, before the one
#   launcher.log): the folder Launcher/commands/ (a log per command) and
#   Launcher/console.log and console.log.1 (RAVE.app's capture of the
#   launcher). No released build wrote them; launcher.log holds all of it now.
remove_legacy_logs <- function(paths = launcher_paths()) {
  deleted <- character()
  old <- file.path(paths$logs, c(
    "rave.log", "rave.log.1", "rave.pid", "rave.port", "rave-warnings.txt"
  ))
  pid_file <- old[[3]]
  phase2_runs <- FALSE
  if (file.exists(pid_file) && !dir.exists(pid_file)) {
    pid <- tryCatch(
      suppressWarnings(as.integer(trimws(readLines(pid_file, n = 1L, warn = FALSE)))),
      error = function(e) NA_integer_
    )
    phase2_runs <- length(pid) == 1 && !is.na(pid) && process_has_marker(pid, session_marker_prefix)
  }
  if (!phase2_runs) {
    old <- old[file.exists(old) & !dir.exists(old)]
    unlink(old)
    deleted <- old[!file.exists(old)]
  }

  b3 <- file.path(paths$launcher, c("commands", "console.log", "console.log.1"))
  b3 <- b3[file.exists(b3)]
  unlink(b3, recursive = TRUE)
  deleted <- c(deleted, b3[!file.exists(b3)])
  invisible(deleted)
}
