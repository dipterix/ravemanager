# Logs of the RAVE launcher under ~/Library/Logs/RAVE: line format, command
# log names, rotation and pruning. Base R only; everything is internal.

launcher_log_levels <- c("INFO", "WARN", "ERROR")

# One launcher.log line: "<iso time> INFO  text" (the level is padded to 5
# characters, then one space)
log_line <- function(text, level = "INFO", time = Sys.time()) {
  level <- match.arg(level, launcher_log_levels)
  sprintf("%s %-5s %s", iso_time(time), level, text)
}

# Adds a line to Launcher/launcher.log; the file is rotated first when it
# is past 10 MB
append_launcher_log <- function(text, level = "INFO", paths = launcher_paths()) {
  path <- file.path(paths$launcher, "launcher.log")
  dir.create(paths$launcher, recursive = TRUE, showWarnings = FALSE)
  rotate_log(path)
  cat(log_line(text, level), "\n", file = path, append = TRUE, sep = "")
  invisible(path)
}

# The file a command's output goes to,
# `<commands>/<YYYYMMDD-HHMMSS>-<slug>.log`; the slug is the command in lower
# case with every run of other characters as "-", at most 60 characters. A
# name that is taken gets "-2", "-3" and so on. The file is not made.
command_log_path <- function(what, paths = launcher_paths(), time = Sys.time()) {
  slug <- tolower(paste(what, collapse = " "))
  slug <- gsub("[^a-z0-9]+", "-", slug)
  slug <- gsub("^-+|-+$", "", substr(slug, 1, 60))
  slug <- gsub("-+$", "", slug)
  if (!nzchar(slug)) {
    slug <- "command"
  }
  dir.create(paths$commands, recursive = TRUE, showWarnings = FALSE)
  stem <- sprintf("%s-%s", format(time, "%Y%m%d-%H%M%S"), slug)
  path <- file.path(paths$commands, paste0(stem, ".log"))
  counter <- 1L
  while (file.exists(path)) {
    counter <- counter + 1L
    path <- file.path(paths$commands, sprintf("%s-%d.log", stem, counter))
  }
  path
}

# Renames `path` to `path.1` (replacing an older one) when it is bigger than
# `max_bytes`; TRUE when it did
rotate_log <- function(path, max_bytes = 10 * 1024^2) {
  size <- file.size(path)
  if (is.na(size) || size <= max_bytes) {
    return(FALSE)
  }
  isTRUE(file.rename(path, paste0(path, ".1")))
}

# Whether a command log is still being written: it has no `# finished` line
# and the process named by its `# pid:` header line is alive
command_log_is_open <- function(path) {
  lines <- tryCatch(readLines(path, warn = FALSE), error = function(e) character())
  if (any(startsWith(lines, "# finished "))) {
    return(FALSE)
  }
  header <- lines[startsWith(lines, "# pid:")]
  if (!length(header)) {
    return(FALSE)
  }
  pid <- suppressWarnings(as.integer(trimws(sub("^# pid:", "", header[[1]]))))
  process_alive(pid)
}

# Deletes old launcher logs and returns the deleted paths, invisibly.
# - A command log goes when it is older than `days` or not among the newest
#   `keep`, unless it is still open (`command_log_is_open()`).
# - A `Session-*` folder goes when its server.dcf (or, without one, the folder)
#   is older than `days` and `session_running(<session id>)` is FALSE.
# - launcher.log and console.log* are never deleted.
prune_launcher_logs <- function(paths = launcher_paths(), now = Sys.time(),
                                days = 30, keep = 200,
                                session_running = function(id) FALSE) {
  deleted <- character()
  cutoff <- now - days * 86400

  logs <- list.files(paths$commands, pattern = "\\.log$", full.names = TRUE)
  if (length(logs)) {
    mtime <- file.mtime(logs)
    order <- order(mtime, logs, decreasing = TRUE)
    logs <- logs[order]
    mtime <- mtime[order]
    doomed <- mtime < cutoff | seq_along(logs) > keep
    for (path in logs[doomed]) {
      if (!command_log_is_open(path) && isTRUE(unlink(path) == 0)) {
        deleted <- c(deleted, path)
      }
    }
  }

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

# Deletes the log files RAVE wrote before the launcher existed (the RAVE.app
# of phase 2), and returns the paths it deleted. While rave.pid names a RAVE
# that runs (a process with the marker rave-pkg-start:, of any build), all
# five stay: that app finds its RAVE through them.
remove_legacy_logs <- function(paths = launcher_paths()) {
  old <- file.path(paths$logs, c(
    "rave.log", "rave.log.1", "rave.pid", "rave.port", "rave-warnings.txt"
  ))
  pid_file <- old[[3]]
  if (file.exists(pid_file) && !dir.exists(pid_file)) {
    pid <- tryCatch(
      suppressWarnings(as.integer(trimws(readLines(pid_file, n = 1L, warn = FALSE)))),
      error = function(e) NA_integer_
    )
    if (length(pid) == 1 && !is.na(pid) && process_has_marker(pid, session_marker_prefix)) {
      return(invisible(character()))
    }
  }
  old <- old[file.exists(old) & !dir.exists(old)]
  unlink(old)
  invisible(old)
}
