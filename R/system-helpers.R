# Everything in the R code behind `rave`, and in start_launcher2(), that
# differs between macOS and Windows.
#
# Each helper checks the system inside, so the code that calls it never asks
# which system it runs on. The macOS side is the code as it was. Each Windows
# side is marked "FIXME: To be implemented on windows", names the way
# proposed in installer/windows/windows-notes.md, and stops with "not on
# Windows yet: <helper>()" until it is written; a few give their Windows
# answer already (no Caddy on Windows for now, a loaded package cannot be
# replaced there). The launcher's own helpers are in
# inst/launcher2/launcher/system.py. The numbers are the note's items.
#
# Internal; base R only.

# Whether this is Windows (`os`: a .Platform$OS.type to use instead)
on_windows <- function(os = .Platform$OS.type) {
  identical(os, "windows")
}

# What a helper whose Windows side is not written yet stops with
not_on_windows_yet <- function(helper) {
  stop(sprintf("not on Windows yet: %s()", helper), call. = FALSE)
}

# ---- 3. Stopping the launcher ------------------------------------------------

# Asks the launcher's Python, a processx process, to stop cleanly (it stops
# its poller and Caddy and removes its records, then ends): SIGTERM. A
# process that is gone already is no error.
stop_launcher <- function(process) {
  if (on_windows()) {
    # FIXME: To be implemented on windows
    # Proposed: process$interrupt() (Ctrl+Break), which the launcher catches as SIGBREAK
    # (launcher/system.py catch_stop()); signal(15) there kills at once
    not_on_windows_yet("stop_launcher")
  }
  invisible(try(process$signal(15L), silent = TRUE))
}

# ---- 6. Saved remote servers -------------------------------------------------

# The openssl program `rave remote` encrypts the saved servers' tokens with:
# macOS's own, else the one on the search path
openssl_program <- function() {
  if (on_windows()) {
    # FIXME: To be implemented on windows
    # Proposed: the openssl.exe of the installer's conda Python (<env>/Library/bin/openssl.exe),
    # the one launcher/system.py openssl_program() names
    not_on_windows_yet("openssl_program")
  }
  if (file.exists("/usr/bin/openssl")) "/usr/bin/openssl" else unname(Sys.which("openssl"))
}

# ---- 11. RAVE's folders ------------------------------------------------------

# The folders `rave` uses, as a named list. `home` is the account's home
# folder; a test passes its own. `jobs` is the folder of job folders (one per
# job) under the logs; `profiles` is the account's own profiles, in
# Application Support, out of reach of log pruning.
rave_paths <- function(home = Sys.getenv("HOME")) {
  if (on_windows()) {
    # FIXME: To be implemented on windows
    # Proposed: support = %APPDATA%/RAVE (Sys.getenv("APPDATA"); never R's HOME, which is
    # Documents there), with the same sub-folders: profiles, Logs, Logs/Jobs; logs and jobs
    # maybe in %LOCALAPPDATA%/RAVE (open decision 2 of the note)
    not_on_windows_yet("rave_paths")
  }
  logs <- file_path(home, "Library", "Logs", "RAVE")
  support <- file_path(home, "Library", "Application Support", "RAVE")
  list(
    logs = logs,
    jobs = file_path(logs, "Jobs"),
    support = support,
    profiles = file_path(support, "profiles")
  )
}

# What `paths/comments` is in a profile made by the RAVE installer that has
# no such field: `comments` in the account's RAVE folder (rave_paths()$support),
# where launcher 2 looks for the comments of its sessions. A function, not a
# value: a value at the top of a package file is fixed when the package is
# installed, and this one depends on the system it runs on.
profile_default_comments <- function() {
  if (on_windows()) {
    # FIXME: To be implemented on windows
    # Proposed: file_path(rave_paths()$support, "comments"), a full path (no "~": R's ~ is
    # Documents there); profile_comment_dir() keeps a full path as it is
    not_on_windows_yet("profile_default_comments")
  }
  "~/Library/Application Support/RAVE/comments"
}

# ---- 13. Program paths -------------------------------------------------------

# The Python program of the conda environment in the folder `env`
conda_env_python <- function(env) {
  if (on_windows()) {
    # FIXME: To be implemented on windows
    # Proposed: file.path(env, "python.exe") (a conda environment keeps it at its top there)
    not_on_windows_yet("conda_env_python")
  }
  file.path(env, "bin", "python")
}

# The `rave` command start_launcher2() runs by default: RAVE_CLI when it is
# set, else the installer's
launcher2_default_rave <- function() {
  path <- Sys.getenv("RAVE_CLI", unset = "")
  if (nzchar(path)) {
    return(path)
  }
  if (on_windows()) {
    # FIXME: To be implemented on windows
    # Proposed: rave.exe in the install folder (C:/Program Files/RAVE, or AppData/Local for one
    # account), found from this R's own place as bin/rave finds its build
    not_on_windows_yet("launcher2_default_rave")
  }
  "/Applications/rave/current/bin/rave"
}

# The Caddy start_launcher2() gives the launcher by default: the installer's,
# else the one on PATH; "" when there is none, and on Windows, where the
# launcher serves HTTP only for now
launcher2_default_caddy <- function() {
  if (on_windows()) {
    # FIXME: To be implemented on windows
    # Proposed: no Caddy while HTTPS is off on Windows (launcher/system.py https_supported());
    # later caddy.exe in the install folder
    return("")
  }
  path <- "/Applications/rave/ExternBin/caddy/caddy"
  if (file.exists(path)) {
    return(path)
  }
  unname(Sys.which("caddy"))
}

# ---- 14. Full path or not ----------------------------------------------------

# Whether each of `path` is a full path, one that names the same place from
# any working folder: on macOS one that starts with "/". A leading "~" does
# not count here; callers that take it say so.
is_full_path <- function(path) {
  if (on_windows()) {
    # FIXME: To be implemented on windows
    # Proposed: also a drive (C:\ or C:/) and \\server\share:
    # grepl("^([A-Za-z]:)?[/\\\\]", path)
    not_on_windows_yet("is_full_path")
  }
  startsWith(path, "/")
}

# ---- 16. Processes -----------------------------------------------------------
#
# A process is looked up with /bin/ps (it sees every account's processes),
# the owner of a port with /usr/sbin/lsof, and processes are signalled with
# /bin/kill. On Windows there are no such programs and no process groups.

# Numbers or text from `ps`: the value of one output column of a process, or NA
# when the process is not there. The text is trimmed byte by byte: a command
# line may hold bytes that are not valid in the locale's encoding, and a
# character-wise regular expression stops with an error on them.
ps_value <- function(pid, field) {
  if (on_windows()) {
    # FIXME: To be implemented on windows
    # Proposed: the R package ps (asNamespace("ps")): ps_handle(pid), then ps_status() (stat),
    # ps_cmdline() (command), ps_create_time() (lstart, written as process_table() writes it);
    # no process groups (pgid)
    not_on_windows_yet("ps_value")
  }
  pid <- suppressWarnings(as.integer(pid))
  if (length(pid) != 1 || is.na(pid) || pid < 1L || !file.exists("/bin/ps")) {
    return(NA_character_)
  }
  out <- tryCatch(
    suppressWarnings(system2(
      "/bin/ps", c("-ww", "-p", pid, "-o", paste0(field, "=")),
      stdout = TRUE, stderr = FALSE
    )),
    error = function(e) character()
  )
  trim <- function(x) {
    sub("^[ \t\r\n]+", "", sub("[ \t\r\n]+$", "", x, useBytes = TRUE), useBytes = TRUE)
  }
  out <- trim(out[nzchar(trim(out))])
  if (!length(out) || !is.null(attr(out, "status"))) {
    return(NA_character_)
  }
  out[[1]]
}

# The lines `/bin/ps -axww -o <columns>` prints, without a header (each column
# is given as `name=`), or `character()` when ps fails. ps shows a newline
# inside an argument as \012, so each process is one line.
ps_lines <- function(columns) {
  if (on_windows()) {
    # FIXME: To be implemented on windows
    # Proposed: no ps program there; process_table() and process_command_table() read the
    # R package ps instead, and this helper goes
    not_on_windows_yet("ps_lines")
  }
  if (!file.exists("/bin/ps")) {
    return(character())
  }
  out <- tryCatch(
    suppressWarnings(system2(
      "/bin/ps", c("-axww", "-o", paste0(columns, "=", collapse = ",")),
      stdout = TRUE, stderr = FALSE
    )),
    error = function(e) character()
  )
  if (!is.null(attr(out, "status"))) {
    return(character())
  }
  out
}

# Every process from one `ps` call, as a data.frame of pid, ppid, pgid, uid and
# start (the `lstart` text, such as "Fri Dec  4 10:48:23 2026"). The pid and
# the start time together name a process: a pid that another program has
# taken over since has another start time. No rows when ps fails.
process_table <- function() {
  if (on_windows()) {
    # FIXME: To be implemented on windows
    # Proposed: the R package ps: ps::ps() gives pid, ppid, username and created; pgid = pid
    # (no process groups: a stop takes the tree by parent ids); the account by name, not uid;
    # start as text that reads the same in both places it is written (records and this table)
    not_on_windows_yet("process_table")
  }
  lines <- ps_lines(c("pid", "ppid", "pgid", "uid", "lstart"))
  pattern <- "^[[:space:]]*(-?[0-9]+)[[:space:]]+(-?[0-9]+)[[:space:]]+(-?[0-9]+)[[:space:]]+(-?[0-9]+)[[:space:]]+(.*[^[:space:]])[[:space:]]*$"
  lines <- lines[grepl(pattern, lines, useBytes = TRUE)]
  part <- function(i) sub(pattern, paste0("\\", i), lines, useBytes = TRUE)
  number <- function(i) suppressWarnings(as.integer(part(i)))
  data.frame(
    pid = number(1), ppid = number(2), pgid = number(3), uid = number(4), start = part(5),
    stringsAsFactors = FALSE
  )
}

# Every process from one `ps` call, as a data.frame of pid, uid and command
# (the whole command line). No rows when ps fails. The lines are read byte by
# byte (see ps_value()): one process whose arguments are not valid in the
# locale's encoding must not stop the scan of all of them.
process_command_table <- function() {
  if (on_windows()) {
    # FIXME: To be implemented on windows
    # Proposed: the R package ps: ps::ps() for pid and username, ps_cmdline() of each process
    # joined into one line (a process that refuses gives "")
    not_on_windows_yet("process_command_table")
  }
  lines <- ps_lines(c("pid", "uid", "command"))
  pattern <- "^[[:space:]]*(-?[0-9]+)[[:space:]]+(-?[0-9]+)[[:space:]](.*)$"
  lines <- lines[grepl(pattern, lines, useBytes = TRUE)]
  part <- function(i) sub(pattern, paste0("\\", i), lines, useBytes = TRUE)
  data.frame(
    pid = suppressWarnings(as.integer(part(1))),
    uid = suppressWarnings(as.integer(part(2))),
    command = sub("[[:space:]]+$", "", part(3), useBytes = TRUE),
    stringsAsFactors = FALSE
  )
}

# The process listening on a TCP port, `c(pid = , command = )`, or NULL
port_owner <- function(port) {
  if (on_windows()) {
    # FIXME: To be implemented on windows
    # Proposed: the R package ps: ps_connections() of each process, the one with a LISTEN
    # socket on `port`
    not_on_windows_yet("port_owner")
  }
  lsof <- "/usr/sbin/lsof"
  port <- suppressWarnings(as.integer(port))
  if (length(port) != 1 || is.na(port) || !file.exists(lsof)) {
    return(NULL)
  }
  out <- tryCatch(
    suppressWarnings(system2(
      lsof, c("-nP", sprintf("-iTCP:%d", port), "-sTCP:LISTEN", "-Fpc"),
      stdout = TRUE, stderr = FALSE
    )),
    error = function(e) character()
  )
  pid <- sub("^p", "", out[startsWith(out, "p")])
  command <- sub("^c", "", out[startsWith(out, "c")])
  if (!length(pid)) {
    return(NULL)
  }
  c(pid = pid[[1]], command = if (length(command)) command[[1]] else "")
}

# Sends `signal` to `targets` (pids, and "-<pgid>" for a process group) with
# one /bin/kill call
send_signal <- function(signal, targets) {
  if (on_windows()) {
    # FIXME: To be implemented on windows
    # Proposed: the R package ps: TERM as ps_interrupt() (Ctrl+Break) or ps_terminate(), KILL as
    # ps_kill(); no process groups, so a "-<pgid>" target takes the tree under that pid
    not_on_windows_yet("send_signal")
  }
  if (length(targets)) {
    suppressWarnings(system2(
      "/bin/kill", c(paste0("-", signal), "--", targets), stdout = FALSE, stderr = FALSE
    ))
  }
  invisible()
}

# ---- 17. Starting R ----------------------------------------------------------

# The Rscript of this R, which job runners and the plain R of `rave profile
# vanilla` run
rscript_program <- function() {
  if (on_windows()) {
    # FIXME: To be implemented on windows
    # Proposed: file.path(R.home("bin"), "Rscript.exe"), or Rterm.exe when Rscript.exe runs R
    # as a separate child (to verify): the pid a job records must be R's own
    not_on_windows_yet("rscript_program")
  }
  file.path(R.home("bin"), "Rscript")
}

# ---- 18. Profile tools -------------------------------------------------------

# What each link at `path` links to, as Sys.readlink() gives it: "" for a
# path that is not a link, NA when nothing is there
read_folder_link <- function(path) {
  if (on_windows()) {
    # FIXME: To be implemented on windows
    # Proposed: Sys.readlink() gives "" for every path there (no readlink); a junction is a
    # folder whose normalizePath() is another folder (to verify)
    not_on_windows_yet("read_folder_link")
  }
  Sys.readlink(path)
}

# Makes `link` a link to the folder `target`, replacing a link already there
# in one step: the link is made under a temporary name next to it and
# renamed onto `link` (file.symlink() onto a link to a folder would make the
# link inside that folder instead). The folder `link` goes in must be there.
# Stops with the reason when the link cannot be made, and leaves no
# temporary link. Returns `link`, invisibly.
link_folder <- function(target, link) {
  if (on_windows()) {
    # FIXME: To be implemented on windows
    # Proposed: Sys.junction(target, link) (base R, no administrator rights); a junction
    # cannot be renamed over another, so an old one is removed first (a moment without a link)
    not_on_windows_yet("link_folder")
  }
  parent <- dirname(link)
  temp <- file.path(parent, basename(tempfile(paste0(".", basename(link), ".link-"))))
  problem <- NULL
  made <- withCallingHandlers(
    file.symlink(target, temp),
    warning = function(w) {
      problem <<- conditionMessage(w)
      invokeRestart("muffleWarning")
    }
  )
  if (!isTRUE(made)) {
    stop(sprintf("could not make a link in %s: %s", parent, if (is.null(problem)) "file.symlink() failed" else problem),
         call. = FALSE)
  }
  renamed <- withCallingHandlers(
    file.rename(temp, link),
    warning = function(w) {
      problem <<- conditionMessage(w)
      invokeRestart("muffleWarning")
    }
  )
  if (!isTRUE(renamed)) {
    unlink(temp)
    stop(sprintf("could not put the link at %s: %s", link, if (is.null(problem)) "file.rename() failed" else problem),
         call. = FALSE)
  }
  invisible(link)
}

# Copies the folder or file `from` to `to`, which must not be there: under a
# temporary name next to `to` (`.<name>.copy-<pid>`), renamed when the copy is
# complete, so a copy that is stopped leaves nothing half-made at `to`.
# `cp -c` copies without taking space when both are on one disk (APFS
# clones); when that fails, a plain copy is made. A link at `from` is copied
# as what it links to. The copy is made readable and writable by the group,
# as the shared folder is, and the folders made for it too. `timeout`
# (seconds; 0 or Inf for none) stops a copy that takes longer. Returns ""
# when the copy is in place, else why it is not.
copy_tree <- function(from, to, timeout = 0, cp = "/bin/cp") {
  if (on_windows()) {
    # FIXME: To be implemented on windows
    # Proposed: base R file.copy(recursive = TRUE) into the temporary name, then the rename;
    # no clone copies, and no group modes (no chmod there)
    not_on_windows_yet("copy_tree")
  }
  if (path_there(to)) {
    return(sprintf("%s is there already", to))
  }
  parent <- dirname(to)
  made <- character()
  folder <- parent
  while (!dir.exists(folder) && !identical(dirname(folder), folder)) {
    made <- c(folder, made)
    folder <- dirname(folder)
  }
  dir.create(parent, showWarnings = FALSE, recursive = TRUE)
  if (!dir.exists(parent)) {
    return(sprintf("the folder %s cannot be made", parent))
  }
  if (length(made)) {
    suppressWarnings(try(Sys.chmod(made, "0775", use_umask = FALSE), silent = TRUE))
  }

  limit <- if (is.finite(timeout) && timeout > 0) max(1, floor(timeout)) else 0
  started <- Sys.time()
  left <- function() {
    if (limit == 0) {
      return(0)
    }
    max(1, floor(limit - as.numeric(difftime(Sys.time(), started, units = "secs"))))
  }
  temp <- file.path(parent, sprintf(".%s.copy-%d", basename(to), Sys.getpid()))
  unlink(temp, recursive = TRUE)
  on.exit(unlink(temp, recursive = TRUE), add = TRUE)
  run <- function(flags) {
    status <- tryCatch(
      suppressWarnings(system2(
        cp, c(flags, shQuote(from), shQuote(temp)), stdout = FALSE, stderr = FALSE, timeout = left()
      )),
      error = function(e) 127L
    )
    as.integer(status)
  }
  too_long <- "the copy took too long and was stopped"
  status <- run("-RHc")
  if (identical(status, 124L)) {
    return(too_long)
  }
  if (!identical(status, 0L)) {
    unlink(temp, recursive = TRUE)
    status <- run("-RH")
    if (identical(status, 124L)) {
      return(too_long)
    }
  }
  if (!identical(status, 0L) || !path_there(temp)) {
    return(sprintf("%s could not be copied (cp ended with status %d)", from, status))
  }
  suppressWarnings(system2(
    "/bin/chmod", c("-R", "u+rwX,g+rwX,o+rX", shQuote(temp)), stdout = FALSE, stderr = FALSE
  ))
  if (path_there(to)) {
    return(sprintf("%s is there already", to))
  }
  if (!isTRUE(suppressWarnings(replace_file(temp, to)))) {
    return(sprintf("the copy could not be renamed to %s", to))
  }
  ""
}

# Runs `rscript` with the words `args` (quoted here) and without the
# environment variables named in `unset`, for this one call: the lines it
# prints, or character() when it cannot run. `timeout` is in seconds.
run_plain_r <- function(rscript, args, unset = character(), timeout = 60) {
  if (on_windows()) {
    # FIXME: To be implemented on windows
    # Proposed: Sys.unsetenv(unset) for the call and the old values put back on exit (no
    # /usr/bin/env there), then system2(rscript, ...)
    not_on_windows_yet("run_plain_r")
  }
  words <- c(
    if (length(unset)) as.vector(rbind("-u", unset)),
    shQuote(rscript), shQuote(args)
  )
  tryCatch(
    suppressWarnings(system2("/usr/bin/env", words, stdout = TRUE, stderr = FALSE, timeout = timeout)),
    error = function(e) character()
  )
}

# ---- 19. Writing state files -------------------------------------------------

# Renames the file or folder `from` to `to` in one step, replacing a file at
# `to`: a reader sees the old file or the new one, never half of one. TRUE
# when it is renamed; FALSE, with file.rename()'s warning, when not.
replace_file <- function(from, to) {
  if (on_windows()) {
    # FIXME: To be implemented on windows
    # Proposed: file.rename(), tried again for about a second while it fails: another program
    # (the launcher's poller, an antivirus) has the file open
    not_on_windows_yet("replace_file")
  }
  file.rename(from, to)
}

# ---- Packages that a running RAVE has loaded ---------------------------------

# Whether a package that a running RAVE has loaded can be replaced, so that
# an install or update may go on while RAVE runs (--ignore-running): not on
# Windows (`os`: a .Platform$OS.type to use instead)
can_replace_loaded_packages <- function(os = .Platform$OS.type) {
  if (on_windows(os)) {
    # FIXME: To be implemented on windows
    # Proposed: stays FALSE (Windows keeps a loaded package's files locked); to verify
    return(FALSE)
  }
  TRUE
}
