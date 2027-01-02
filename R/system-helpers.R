# Everything in the R code behind `rave`, and in start_launcher2(), that
# differs between macOS, Windows and Linux.
#
# Each helper checks the system inside, so the code that calls it never asks
# which system it runs on. The macOS side is the code as it was. The Windows
# side follows installer/windows/windows-notes.md, whose items the numbers
# are; what is left for later there (HTTPS) is marked "FIXME: To be
# implemented on windows". The Linux side is for the RAVE installer's .deb
# for Ubuntu: RAVE in /opt/rave, CRAN's R, and the account's files in its
# XDG folders (~/.local/share and ~/.local/state). Where a helper has no
# Linux branch, Linux does what macOS does. The launcher's own helpers are in
# inst/launcher2/launcher/system.py.
#
# Every function here has the line "# NOTE: OS-specific" above it, as has
# every other function or block of code that depends on the system: a search
# for that line lists what a new system has to handle.
#
# Internal; base R, and on Windows the packages ps (processes) and processx
# through asNamespace(). Functions that only Windows' R has (Sys.junction(),
# readRegistry()) are looked up when they are needed, so that the package
# checks clean on macOS and Linux.

# NOTE: OS-specific
# Whether this is Windows (`os`: a .Platform$OS.type to use instead)
on_windows <- function(os = .Platform$OS.type) {
  identical(os, "windows")
}

# NOTE: OS-specific
# Whether this is Linux. .Platform$OS.type is "unix" on Linux and on macOS
# alike, so the name of the system tells them apart.
on_linux <- function() {
  identical(Sys.info()[["sysname"]], "Linux")
}

# ---- 3. Stopping the launcher ------------------------------------------------

# NOTE: OS-specific
# Asks the launcher's Python, a processx process, to stop cleanly (it stops
# its poller and Caddy and removes its records, then ends): SIGTERM. A
# process that is gone already is no error.
#
# On Windows a signal kills at once, and Ctrl+C reaches only the programs of
# one console, which the launcher does not share. There the launcher's
# standard input, a pipe of this R, is closed: with the variable of
# stop_launcher_env() set, the launcher stops when its input ends
# (launcher/system.py catch_stop()), also when this R is killed.
stop_launcher <- function(process) {
  if (on_windows()) {
    return(invisible(try(close(process$get_input_connection()), silent = TRUE)))
  }
  invisible(try(process$signal(15L), silent = TRUE))
}

# NOTE: OS-specific
# The environment variables stop_launcher() needs the launcher's Python to
# have, as a named character vector (none on macOS)
stop_launcher_env <- function() {
  if (on_windows()) c(RAVE_LAUNCHER2_STOP_ON_EOF = "yes") else character()
}

# ---- 6. Saved remote servers -------------------------------------------------

# NOTE: OS-specific
# The openssl program `rave remote` encrypts the saved servers' tokens with:
# macOS's own, else the one on the search path; "" on Windows, which has none
# of its own
openssl_program <- function() {
  if (on_windows()) {
    return("")
  }
  if (file.exists("/usr/bin/openssl")) "/usr/bin/openssl" else unname(Sys.which("openssl"))
}

# NOTE: OS-specific
# The format the tokens of saved servers are encrypted in (R/cli-remote.R, and
# launcher/system.py token_format()): "v1" needs the openssl program; "v2",
# on Windows, only HMAC-SHA256
remote_token_format <- function() {
  if (on_windows()) "v2" else "v1"
}

# NOTE: OS-specific
# The curl program `rave remote` runs: the system's own (Windows 10 and later
# have one too), else the one on the search path
curl_program <- function() {
  own <- if (on_windows()) {
    file_path(Sys.getenv("SystemRoot", "C:/Windows"), "System32", "curl.exe")
  } else {
    "/usr/bin/curl"
  }
  if (file.exists(own)) own else unname(Sys.which("curl"))
}

# ---- 11. RAVE's folders ------------------------------------------------------

# NOTE: OS-specific
# The account's home folder, which a leading "~" in a profile stands for: HOME
# on macOS, the user folder (USERPROFILE, such as C:/Users/<name>) on Windows.
# There HOME and R's own "~" are never used: they are the Documents folder or
# the user folder, depending on where R was started from. "" when it is not
# known.
account_home <- function() {
  if (on_windows()) {
    return(file_path(Sys.getenv("USERPROFILE")))
  }
  Sys.getenv("HOME")
}

# NOTE: OS-specific
# Whether each of `path` starts at the home folder: "~" alone, or "~/..." (on
# Windows also "~\...")
is_home_path <- function(path) {
  grepl(if (on_windows()) "^~($|[/\\\\])" else "^~($|/)", path)
}

# NOTE: OS-specific
# `path` with a leading "~" replaced by the home folder it stands for, as R
# does it on macOS
expand_own_home <- function(path) {
  if (on_windows()) {
    return(replace_r_home(path))
  }
  path.expand(path)
}

# NOTE: OS-specific
# `path` as R may read it: on Windows R would take a leading "~" for its own
# home folder, so it is replaced by the account's (account_home())
replace_r_home <- function(path) {
  if (on_windows() && is.character(path)) {
    ours <- is_home_path(path)
    path[ours] <- paste0(account_home(), substring(path[ours], 2L))
  }
  path
}

# NOTE: OS-specific
# Windows' two folders for an account's program files, as c(local =, roaming
# =): %LOCALAPPDATA%, which stays on this computer, and %APPDATA%, which may
# follow the account to others. For a `home` that is not this account's own (a
# test's), the usual places below it.
windows_app_folders <- function(home = account_home()) {
  own <- identical(home, account_home())
  folder <- function(variable, name) {
    value <- if (own) Sys.getenv(variable) else ""
    file_path(if (nzchar(value)) value else file.path(home, "AppData", name))
  }
  c(local = folder("LOCALAPPDATA", "Local"), roaming = folder("APPDATA", "Roaming"))
}

# NOTE: OS-specific
# The folders `rave` uses, as a named list. `home` is the account's home
# folder; a test passes its own. `support` is the account's RAVE folder; `jobs`
# is the folder of job folders (one per job) under the logs; `profiles` is the
# account's own profiles, in Application Support, out of reach of log pruning.
# On Windows everything is in %LOCALAPPDATA%/RAVE except the profiles, in
# %APPDATA%/RAVE/profiles. On Linux they are in the account's XDG folders:
# the RAVE folder ~/.local/share/RAVE, with the profiles in it, and the logs
# in ~/.local/state/RAVE/Logs. These places are fixed, and the XDG_*
# variables are not read: a systemd user service (the launcher) does not see
# what a login shell sets, and the two must find the same folders.
rave_paths <- function(home = account_home()) {
  if (on_windows()) {
    folders <- windows_app_folders(home)
    support <- file_path(folders[["local"]], "RAVE")
    logs <- file_path(support, "Logs")
    return(list(
      logs = logs,
      jobs = file_path(logs, "Jobs"),
      support = support,
      profiles = file_path(folders[["roaming"]], "RAVE", "profiles")
    ))
  }
  if (on_linux()) {
    support <- file_path(home, ".local", "share", "RAVE")
    logs <- file_path(home, ".local", "state", "RAVE", "Logs")
    return(list(
      logs = logs,
      jobs = file_path(logs, "Jobs"),
      support = support,
      profiles = file_path(support, "profiles")
    ))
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

# NOTE: OS-specific
# What `paths/comments` is in a profile made by the RAVE installer that has
# no such field: `comments` in the account's RAVE folder (rave_paths()$support),
# where launcher 2 looks for the comments of its sessions. A function, not a
# value: a value at the top of a package file is fixed when the package is
# installed, and this one depends on the system it runs on.
profile_default_comments <- function(home = account_home()) {
  if (on_windows()) {
    return(file_path(rave_paths(home)$support, "comments"))
  }
  if (on_linux()) {
    return("~/.local/share/RAVE/comments")
  }
  "~/Library/Application Support/RAVE/comments"
}

# NOTE: OS-specific
# The folder with what every account of an installation shares
# (UserPreferences/shared), for the build in the folder `build_root`: the root
# next to the build, or on Windows, where programs and files have a root
# each, the account's RAVE folder
shared_files_root <- function(build_root) {
  if (on_windows()) {
    return(rave_paths()$support)
  }
  dirname(build_root)
}

# NOTE: OS-specific
# The file that records the packages `rave install` added, for the
# installation at `root`; `paths` is rave_paths()
additions_file <- function(root, paths = rave_paths()) {
  if (on_windows()) {
    return(file_path(paths$support, "additions.dcf"))
  }
  file.path(root, "profiles", "additions.dcf")
}

# NOTE: OS-specific
# A temporary folder of the account that outlives this R (tempdir() ends with
# it): TMPDIR, which macOS always sets. On Linux, where TMPDIR is mostly not
# set and every account shares /tmp, a folder of the account's own in TMPDIR,
# else in /tmp: rave-<user_md5() of the account's name>. The first account to
# make a folder owns it, so a shared name would keep the others out. The folder
# may not exist yet; whoever uses it makes it.
account_temp_dir <- function(user = Sys.info()[["user"]]) {
  if (on_windows()) {
    return(file_path(windows_app_folders()[["local"]], "Temp"))
  }
  if (on_linux()) {
    return(file.path(Sys.getenv("TMPDIR", "/tmp"), paste0("rave-", user_md5(user))))
  }
  Sys.getenv("TMPDIR", tempdir())
}

# NOTE: OS-specific
# The folder `rave_data` that a RAVE installed without the RAVE installer
# keeps its data in when its settings name none. On Windows it is R's "~",
# which is the Documents folder or the user folder (account_home()): the one
# in Documents when it is there.
vanilla_rave_data <- function(home = account_home()) {
  if (on_windows()) {
    documents <- file_path(windows_documents(home), "rave_data")
    if (dir.exists(documents)) {
      return(documents)
    }
  }
  file_path(home, "rave_data")
}

# NOTE: OS-specific
# The folder `path` that the settings of such a RAVE name, its leading "~"
# replaced: by the home folder, or on Windows by the Documents folder when the
# folder is there (vanilla_rave_data() says why)
expand_vanilla_home <- function(path, home = account_home()) {
  if (on_windows() && is_home_path(path)) {
    there <- expand_home(path, windows_documents(home))
    if (dir.exists(there)) {
      return(there)
    }
  }
  expand_home(path, home)
}

# NOTE: OS-specific
# What `rave profile vanilla` takes from the RAVE the account has: its R
# library and R's own folders as well as its data folders (TRUE), or its data
# folders only. On Windows RAVE runs in an R of its own, and the account's
# packages were built for the computer's R, often another version.
vanilla_takes_library <- function() {
  !on_windows()
}

# NOTE: OS-specific
# The file name of the profile it writes, among the account's own
vanilla_profile_file <- function() {
  if (on_windows()) "user.dcf" else "local.dcf"
}

# NOTE: OS-specific
# The account's Documents folder on Windows, also when it was moved (to
# OneDrive, for one): the registry knows. For a `home` that is not this
# account's own (a test's), the usual place below it.
windows_documents <- function(home = account_home()) {
  usual <- file_path(home, "Documents")
  if (!on_windows() || !identical(home, account_home())) {
    return(usual)
  }
  key <- "Software\\Microsoft\\Windows\\CurrentVersion\\Explorer\\User Shell Folders"
  folder <- tryCatch(
    suppressWarnings(asNamespace("utils")$readRegistry(key, "HCU")$Personal), error = function(e) NULL
  )
  if (!is.character(folder) || length(folder) != 1L || is.na(folder) || !nzchar(folder)) {
    return(usual)
  }
  # The registry writes it with a variable: %USERPROFILE%\Documents
  for (name in unique(regmatches(folder, gregexpr("%[^%]+%", folder))[[1]])) {
    folder <- gsub(name, Sys.getenv(gsub("%", "", name, fixed = TRUE)), folder, fixed = TRUE)
  }
  file_path(folder)
}

# ---- 13. Program paths -------------------------------------------------------

# NOTE: OS-specific
# The Python program of the conda environment in the folder `env`
conda_env_python <- function(env) {
  if (on_windows()) {
    return(file.path(env, "python.exe"))
  }
  file.path(env, "bin", "python")
}

# NOTE: OS-specific
# The folder of the Python whose program is `python`: its environment, for one
# that conda_env_python() gives
python_folder <- function(python) {
  if (on_windows()) dirname(python) else dirname(dirname(python))
}

# NOTE: OS-specific
# Whether `path` is a program this account can run. Windows tells a program by
# its extension, and .py is none there: such a script runs with a Python
# (rave_program(), and launcher/rave.py).
is_program <- function(path) {
  if (!file.exists(path) || dir.exists(path)) {
    return(FALSE)
  }
  file.access(path, 1L) == 0L || (on_windows() && grepl("[.]py$", path, ignore.case = TRUE))
}

# NOTE: OS-specific
# The site-packages folder of the conda environment in the folder `env`, as a
# pattern for Sys.glob(): on macOS its path names the Python version
site_packages_glob <- function(env) {
  if (on_windows()) {
    return(file.path(env, "Lib", "site-packages"))
  }
  file.path(env, "lib", "python*", "site-packages")
}

# NOTE: OS-specific
# The conda program of the conda installation in the folder `conda`: its two
# places, the one to prefer first (the one rpymat runs)
conda_programs <- function(conda) {
  if (on_windows()) {
    return(file.path(conda, c("condabin/conda.bat", "Scripts/conda.exe")))
  }
  file.path(conda, c("condabin", "bin"), "conda")
}

# NOTE: OS-specific
# The folders the RAVE installer puts RAVE in, the likeliest first: on Windows
# the one this R is in (<root>/ExternBin/R), then the account's own places,
# %LOCALAPPDATA%/Programs/RAVE and, for an account whose name or path conda
# cannot take, C:/ProgramData/RAVE-<user_md5()> (installer/windows/setup.iss)
rave_install_roots <- function() {
  if (on_windows()) {
    r <- normalizePath(R.home(), winslash = "/", mustWork = FALSE)
    inside <- identical(tolower(basename(dirname(r))), "externbin")
    return(c(
      if (inside) dirname(dirname(r)),
      file_path(windows_app_folders()[["local"]], "Programs", "RAVE"),
      file_path(Sys.getenv("ProgramData", "C:/ProgramData"), paste0("RAVE-", user_md5(profile_user())))
    ))
  }
  "/Applications/rave"
}

# NOTE: OS-specific
# The `rave` command start_launcher2() runs by default: RAVE_CLI when it is
# set, else the installer's (on Linux the .deb's, in /opt/rave)
launcher2_default_rave <- function() {
  path <- Sys.getenv("RAVE_CLI", unset = "")
  if (nzchar(path)) {
    return(path)
  }
  if (on_windows()) {
    programs <- file.path(rave_install_roots(), "bin", "rave.exe")
    there <- programs[file.exists(programs)]
    return(if (length(there)) there[[1]] else programs[[1]])
  }
  if (on_linux()) {
    return("/opt/rave/current/bin/rave")
  }
  "/Applications/rave/current/bin/rave"
}

# NOTE: OS-specific
# What removes the RAVE installation at `root`, whose build is `build`: the
# build's script on macOS; on Windows the uninstaller, which Settings > Apps
# runs; on Linux the command that removes the .deb, a text to show (no file)
uninstall_program <- function(root, build) {
  if (on_windows()) {
    return(file.path(root, "unins000.exe"))
  }
  if (on_linux()) {
    return("sudo apt remove rave")
  }
  file.path(build, "uninstall.sh")
}

# NOTE: OS-specific
# The folder `folder` as an entry of the search path (PATH)
search_path_entry <- function(folder) {
  if (on_windows()) {
    return(gsub("/", "\\", folder, fixed = TRUE))
  }
  folder
}

# NOTE: OS-specific
# This computer's IP addresses, as mac_addresses() reads them: dipsaus knows
# them on macOS. On Windows it knows 127.0.0.1 only, so the Python RAVE ships
# with (RAVE_PYTHON, set by `rave`) is asked first.
own_addresses <- function() {
  python <- Sys.getenv("RAVE_PYTHON")
  if (on_windows() && nzchar(python)) {
    code <- "import socket; print('\\n'.join(socket.gethostbyname_ex(socket.gethostname())[2]))"
    found <- tryCatch(
      suppressWarnings(system2(python, c("-I", "-c", shQuote(code)), stdout = TRUE, stderr = FALSE, timeout = 10)),
      error = function(e) character()
    )
    found <- trimws(found)
    found <- found[grepl("^[0-9]+([.][0-9]+){3}$", found)]
    if (length(found)) {
      return(found)
    }
  }
  asNamespace("dipsaus")$get_ip(FALSE)$available
}

# NOTE: OS-specific
# The Caddy start_launcher2() gives the launcher by default: the installer's
# (in /opt/rave on Linux), else the one on PATH; "" when there is none, and on
# Windows, where the launcher serves HTTP only for now
launcher2_default_caddy <- function() {
  if (on_windows()) {
    # FIXME: To be implemented on windows
    # Proposed: no Caddy while HTTPS is off on Windows (launcher/system.py https_supported());
    # later caddy.exe in the install folder
    return("")
  }
  path <- if (on_linux()) "/opt/rave/ExternBin/caddy/caddy" else "/Applications/rave/ExternBin/caddy/caddy"
  if (file.exists(path)) {
    return(path)
  }
  unname(Sys.which("caddy"))
}

# ---- 14. Full path or not ----------------------------------------------------

# NOTE: OS-specific
# Whether each of `path` is a full path, one that names the same place from
# any working folder: on macOS one that starts with "/", on Windows one that
# starts with a drive (C:/ or C:\) or a network share (//server/share). There
# "/x" and "C:x" depend on the working folder. A leading "~" does not count
# here; callers that take it say so.
is_full_path <- function(path) {
  if (on_windows()) {
    return(grepl("^([A-Za-z]:[/\\\\]|[/\\\\]{2}[^/\\\\])", path))
  }
  startsWith(path, "/")
}

# NOTE: OS-specific
# What a full path starts with, for a message
full_path_start <- function() {
  if (on_windows()) "a drive, as in C:/" else "/"
}

# NOTE: OS-specific
# Whether each of `text` is written as a path, not as a name: it holds a "/",
# or on Windows a "\"
is_path_text <- function(text) {
  grepl(if (on_windows()) "[/\\\\]" else "/", text)
}

# NOTE: OS-specific
# `path` with "/" for each run of "/" and "\". On Windows the two that start
# a network path (//server/share) stay two.
single_slashes <- function(path) {
  single <- gsub("[/|\\\\]+", "/", path)
  if (on_windows()) {
    network <- !is.na(path) & grepl("^[/\\\\]{2}[^/\\\\]", path)
    single[network] <- paste0("/", single[network])
  }
  single
}

# NOTE: OS-specific
# Whether Windows keeps the file name `name` for a device (NUL, CON, COM1),
# also with an extension: what is written to such a file is lost
is_device_name <- function(name) {
  on_windows() && grepl("^(con|prn|aux|nul|(com|lpt)[0-9])([.]|$)", name, ignore.case = TRUE)
}

# NOTE: OS-specific
# The real path of each of `path`, as normalizePath() gives it: full, with
# links resolved; one that is not there stays as it is. On Windows with "/"
# everywhere, also where a network path starts (R writes \\server/share), so
# that a path is written one way in every list and record.
real_path <- function(path, mustWork = FALSE) {
  path <- normalizePath(path, winslash = "/", mustWork = mustWork)
  if (on_windows()) gsub("\\", "/", path, fixed = TRUE) else path
}

# NOTE: OS-specific
# What two paths are compared by: the path itself, or on Windows, where the
# case of letters does not count, in lower case with "/"
path_key <- function(path) {
  if (on_windows()) {
    return(tolower(gsub("\\", "/", path, fixed = TRUE)))
  }
  path
}

# ---- 16. Processes -----------------------------------------------------------
#
# A process is looked up with /bin/ps (it sees every account's processes),
# the owner of a port with lsof (/usr/sbin/lsof, on Linux /usr/bin/lsof), and
# processes are signalled with /bin/kill. Linux has ps and kill in the same
# places.
#
# On Windows the R package ps reads them. Three things differ there:
# - This account can read only its own processes (an administrator's R more);
#   the others are left out, as if they were not there.
# - There are no process groups. What a program started is found by parent
#   ids; what has lost its parent ends with the job object that bin/rave holds
#   (installer/cli). There are no signals either: a stop ends a program at
#   once, as SIGKILL does.
# - A program cannot turn into another one, as bin/rave turns into R on macOS:
#   `rave start` stays, with R below it (session_process_pid()).

# NOTE: OS-specific
# A handle of process `pid` for the package ps, or NULL when it has ended or
# this account cannot read it
windows_process <- function(pid) {
  pid <- suppressWarnings(as.integer(pid))
  if (length(pid) != 1L || is.na(pid) || pid < 1L) {
    return(NULL)
  }
  ps <- asNamespace("ps")
  tryCatch({
    process <- ps$ps_handle(pid)
    if (isTRUE(ps$ps_is_running(process))) process
  }, error = function(e) NULL)
}

# NOTE: OS-specific
# For each process this account can read, a list of pid, uid (1 for this
# account's, 2 for another's: Windows has no numbers for them) and what
# `read(<handle>)` gives. One that ends in the meantime is left out.
windows_processes <- function(read) {
  ps <- asNamespace("ps")
  own <- ps$ps_username(ps$ps_handle())
  rows <- lapply(ps$ps_pids(), function(pid) {
    tryCatch({
      process <- ps$ps_handle(pid)
      uid <- if (identical(ps$ps_username(process), own)) 1L else 2L
      c(list(pid = as.integer(pid), uid = uid), read(process))
    }, error = function(e) NULL)
  })
  rows[lengths(rows) > 0L]
}

# NOTE: OS-specific
# When a process started (ps_create_time()), as the text process_table() and
# ps_value(<pid>, "lstart") give: in UTC, to the microsecond, so that it is the
# same wherever and whenever it is read
windows_start_text <- function(created) {
  format(created, "%Y-%m-%d %H:%M:%OS6", tz = "UTC")
}

# NOTE: OS-specific
# How long ago `created` was, as ps writes it: "[[dd-]hh:]mm:ss"
windows_etime <- function(created, now = Sys.time()) {
  seconds <- max(0, floor(as.numeric(now) - as.numeric(created)))
  days <- seconds %/% 86400
  hours <- seconds %/% 3600 %% 24
  text <- sprintf("%02.0f:%02.0f", seconds %/% 60 %% 60, seconds %% 60)
  if (days > 0 || hours > 0) {
    text <- sprintf("%02.0f:%s", hours, text)
  }
  if (days > 0) sprintf("%.0f-%s", days, text) else text
}

# NOTE: OS-specific
# The parent id of `process`, 0 when that process has ended. Windows gives a
# pid again soon: a process with the parent's id that is younger than its
# "child" is another program.
windows_parent_pid <- function(process) {
  ps <- asNamespace("ps")
  pid <- ps$ps_ppid(process)
  parent <- windows_process(pid)
  older <- !is.null(parent) && tryCatch(
    ps$ps_create_time(parent) <= ps$ps_create_time(process), error = function(e) FALSE
  )
  if (older) as.integer(pid) else 0L
}

# NOTE: OS-specific
# Numbers or text from `ps`: the value of one output column of a process, or NA
# when the process is not there. The text is trimmed byte by byte: a command
# line may hold bytes that are not valid in the locale's encoding, and a
# character-wise regular expression stops with an error on them.
#
# On Windows: stat (always "R", for a process that runs), command (its
# arguments, separated by spaces, without the quotes they were given with),
# lstart (windows_start_text()), etime, uid (as in windows_processes()), user
# (without the computer's or domain's name) and pgid (always NA).
ps_value <- function(pid, field) {
  if (on_windows()) {
    process <- windows_process(pid)
    if (is.null(process)) {
      return(NA_character_)
    }
    ps <- asNamespace("ps")
    value <- tryCatch(switch(
      field,
      stat = "R",
      command = paste(ps$ps_cmdline(process), collapse = " "),
      lstart = windows_start_text(ps$ps_create_time(process)),
      etime = windows_etime(ps$ps_create_time(process)),
      uid = if (identical(ps$ps_username(process), ps$ps_username(ps$ps_handle()))) "1" else "2",
      user = sub("^.*\\\\", "", ps$ps_username(process)),
      NA_character_
    ), error = function(e) NA_character_)
    return(if (length(value) == 1L) as.character(value) else NA_character_)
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

# NOTE: OS-specific
# The lines `/bin/ps -axww -o <columns>` prints, without a header (each column
# is given as `name=`), or `character()` when ps fails or is missing (on
# Linux, ps comes with the Ubuntu package procps). ps shows a newline inside an
# argument as \012 on macOS and as a space on Linux, so each process is one
# line. macOS and Linux only: Windows has no such program (windows_processes()
# stands in for it).
ps_lines <- function(columns) {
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

# NOTE: OS-specific
# Every process from one `ps` call, as a data.frame of pid, ppid, pgid, uid and
# start (the `lstart` text, such as "Fri Dec  4 10:48:23 2026"). The pid and
# the start time together name a process: a pid that another program has
# taken over since has another start time. No rows when ps fails.
#
# On Windows pgid is NA, and ppid 0 when the parent has ended, also when
# another program has its pid now (as windows_parent_pid() tells them apart).
# Parent ids take about a second to read there, so nothing that is called often
# (a status) uses this table.
process_table <- function() {
  if (on_windows()) {
    ps <- asNamespace("ps")
    rows <- windows_processes(function(process) {
      list(ppid = as.integer(ps$ps_ppid(process)), created = as.numeric(ps$ps_create_time(process)),
           start = windows_start_text(ps$ps_create_time(process)))
    })
    column <- function(name, kind) vapply(rows, function(row) row[[name]], kind)
    pid <- column("pid", 0L)
    ppid <- column("ppid", 0L)
    created <- column("created", 0)
    parent <- created[match(ppid, pid)]
    ppid[is.na(parent) | parent > created] <- 0L
    return(data.frame(
      pid = pid, ppid = ppid, pgid = rep(NA_integer_, length(pid)), uid = column("uid", 0L),
      start = column("start", ""), stringsAsFactors = FALSE
    ))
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

# NOTE: OS-specific
# Every process from one `ps` call, as a data.frame of pid, uid and command
# (the whole command line). No rows when ps fails. The lines are read byte by
# byte (see ps_value()): one process whose arguments are not valid in the
# locale's encoding must not stop the scan of all of them.
process_command_table <- function() {
  if (on_windows()) {
    ps <- asNamespace("ps")
    rows <- windows_processes(function(process) {
      list(command = paste(ps$ps_cmdline(process), collapse = " "))
    })
    return(data.frame(
      pid = vapply(rows, function(row) row$pid, 0L), uid = vapply(rows, function(row) row$uid, 0L),
      command = vapply(rows, function(row) row$command, ""), stringsAsFactors = FALSE
    ))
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

# NOTE: OS-specific
# The process listening on a TCP port, `c(pid = , command = )`, or NULL. lsof
# is /usr/sbin/lsof on macOS; on Linux /usr/bin/lsof (Ubuntu's), else the one
# on PATH.
port_owner <- function(port) {
  port <- suppressWarnings(as.integer(port))
  if (on_windows()) {
    if (length(port) != 1L || is.na(port)) {
      return(NULL)
    }
    ps <- asNamespace("ps")
    for (pid in ps$ps_pids()) {
      owner <- tryCatch({
        process <- ps$ps_handle(pid)
        open <- ps$ps_connections(process)
        if (any(open$state %in% "CONN_LISTEN" & open$lport %in% port)) {
          c(pid = as.character(pid), command = ps$ps_name(process))
        }
      }, error = function(e) NULL)
      if (!is.null(owner)) {
        return(owner)
      }
    }
    return(NULL)
  }
  lsof <- "/usr/sbin/lsof"
  if (on_linux()) {
    lsof <- if (file.exists("/usr/bin/lsof")) "/usr/bin/lsof" else unname(Sys.which("lsof"))
  }
  if (length(port) != 1 || is.na(port) || !nzchar(lsof) || !file.exists(lsof)) {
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

# NOTE: OS-specific
# Whether process `pid` listens on TCP `port`: TRUE or FALSE, or NA when that
# cannot be told (no such process, or its connections cannot be read). Only
# that process is asked, which takes a few milliseconds: port_owner() goes
# through every process on Windows, and netstat (port_is_closed()) takes
# about 0.3 s there.
process_listens <- function(pid, port) {
  pid <- suppressWarnings(as.integer(pid))
  port <- suppressWarnings(as.integer(port))
  if (length(pid) != 1L || is.na(pid) || length(port) != 1L || is.na(port)) {
    return(NA)
  }
  tryCatch({
    ps <- asNamespace("ps")
    open <- ps$ps_connections(ps$ps_handle(pid))
    any(open$state %in% "CONN_LISTEN" & open$lport %in% port)
  }, error = function(e) NA)
}

# NOTE: OS-specific
# Whether nothing listens on `port` of this computer, FALSE also when that is
# not known. macOS refuses a connection to such a port at once, so it is not
# asked; Windows tries it three times, which takes two seconds, and netstat
# knows sooner.
port_is_closed <- function(port) {
  if (!on_windows()) {
    return(FALSE)
  }
  netstat <- file_path(Sys.getenv("SystemRoot", "C:/Windows"), "System32", "netstat.exe")
  lines <- tryCatch(
    suppressWarnings(system2(netstat, c("-a", "-n"), stdout = TRUE, stderr = FALSE)),
    error = function(e) character()
  )
  # In every language: "TCP <address>:<port> <no address>:0 <a word>"
  listening <- "^ *TCP +[^ ]+:([0-9]+) +[^ ]+:0 .*$"
  lines <- lines[grepl(listening, lines, useBytes = TRUE)]
  open <- sub(listening, "\\1", lines, useBytes = TRUE)
  length(open) > 0L && !(as.character(as.integer(port)) %in% open)
}

# NOTE: OS-specific
# Sends `signal` to `targets` (pids, and "-<pgid>" for a process group) with
# one /bin/kill call. On Windows each process is ended at once, whatever the
# signal is, and there are no groups.
send_signal <- function(signal, targets) {
  if (on_windows()) {
    for (pid in targets) {
      process <- windows_process(pid)
      if (!is.null(process)) {
        try(asNamespace("ps")$ps_kill(process), silent = TRUE)
      }
    }
    return(invisible())
  }
  if (length(targets)) {
    suppressWarnings(system2(
      "/bin/kill", c(paste0("-", signal), "--", targets), stdout = FALSE, stderr = FALSE
    ))
  }
  invisible()
}

# NOTE: OS-specific
# The process of the session that `rave start`, the process `pid`, starts: the
# one with `marker` on its command line, or NA while there is none. On macOS
# `rave start` turns into R, so it is `pid` itself; on Windows it is the R
# below it, whose pid is the session's.
session_process_pid <- function(pid, marker) {
  if (on_windows()) {
    pid <- as.integer(pid)
    table <- process_command_table()
    found <- table$pid[grepl(marker, table$command, fixed = TRUE, useBytes = TRUE)]
    for (session in setdiff(found, pid)) {
      above <- windows_process(session)
      while (!is.null(above)) {
        parent <- tryCatch(windows_parent_pid(above), error = function(e) 0L)
        if (identical(parent, pid)) {
          return(as.integer(session))
        }
        above <- windows_process(parent)
      }
    }
    return(if (pid %in% found) pid else NA_integer_)
  }
  if (process_has_marker(pid, marker)) as.integer(pid) else NA_integer_
}

# NOTE: OS-specific
# How long the runner of a session waits for that process, in seconds. On
# Windows an antivirus reads each program before it runs for the first time,
# and three of them start one after the other.
session_process_wait <- function() {
  if (on_windows()) 60 else 10
}

# NOTE: OS-specific
# `text`, a part of the R code a process was started with (-e), as its
# command line shows it: on macOS R's front end writes a space as "~+~"
code_on_command_line <- function(text) {
  if (on_windows()) {
    return(text)
  }
  gsub(" ", "~+~", text, fixed = TRUE)
}

# ---- 17. Starting R ----------------------------------------------------------

# NOTE: OS-specific
# The Rscript of this R, which job runners and the plain R of `rave profile
# vanilla` run
#
# On Windows R.home("bin") is bin/x64, whose Rscript.exe is R itself: its pid
# is R's own, which a job records. The one in bin starts it through cmd.exe.
rscript_program <- function() {
  if (on_windows()) {
    return(file.path(R.home("bin"), "Rscript.exe"))
  }
  file.path(R.home("bin"), "Rscript")
}

# NOTE: OS-specific
# The words that start the program `command` with the arguments `args`, as
# c(<program>, <its arguments>), for a program that must run on after the
# launcher: a job runner (job_spawn_runner()). They are the same words,
# except on Linux when the launcher runs as the account's systemd user
# service (its unit file sets RAVE_LAUNCHER_SERVICE to "systemd") and
# systemd-run is there. systemd stops every process of a service when the
# service stops or restarts, so there systemd-run starts the program in a
# scope of its own, out of the service; systemd chooses the scope's name.
# systemd-run turns into the program, which keeps its process id, process
# group and command line. From systemd 254 on, --expand-environment=no keeps
# systemd from replacing $ words in the arguments (R code), which systemd 259
# does by default; older versions, such as 249 on Ubuntu 22.04, do not know
# that option.
detached_command <- function(command, args) {
  if (!on_linux() || !identical(Sys.getenv("RAVE_LAUNCHER_SERVICE"), "systemd")) {
    return(c(command, args))
  }
  program <- unname(Sys.which("systemd-run"))
  if (!nzchar(program)) {
    return(c(command, args))
  }
  version <- systemd_version(program)
  c(
    program, "--user", "--scope", "--quiet", "--collect",
    if (!is.na(version) && version >= 254L) "--expand-environment=no",
    "--", command, args
  )
}

# NOTE: OS-specific
# The version of systemd that the systemd-run at `program` belongs to, as a
# number such as 255, from the first line of `<program> --version` ("systemd
# 255 (255.4-1ubuntu8)"); NA when it cannot be read. Each program is asked once
# per R session (systemd_versions keeps the answers).
systemd_version <- function(program) {
  known <- systemd_versions[[program]]
  if (!is.null(known)) {
    return(known)
  }
  lines <- tryCatch(
    suppressWarnings(system2(program, "--version", stdout = TRUE, stderr = FALSE)),
    error = function(e) character()
  )
  first <- if (length(lines)) lines[[1]] else ""
  pattern <- "^systemd ([0-9]+).*$"
  version <- if (grepl(pattern, first)) as.integer(sub(pattern, "\\1", first)) else NA_integer_
  assign(program, version, envir = systemd_versions)
  version
}

# The answers of systemd_version(), by program
systemd_versions <- new.env(parent = emptyenv())

# NOTE: OS-specific
# Called before this R starts a program that runs on after it: on Windows such
# a program would hold this R's standard output too, and whoever reads it (the
# launcher, a shell's `$(...)`) would wait until that program ends. This R can
# still print.
keep_output_private <- function() {
  if (on_windows()) {
    asNamespace("processx")$conn_disable_inheritance()
  }
  invisible()
}

# ---- 18. Profile tools -------------------------------------------------------

# NOTE: OS-specific
# What each link at `path` links to, as Sys.readlink() gives it: "" for a
# path that is not a link, NA when nothing is there. Windows' folder links are
# junctions, which Sys.readlink() does not know (windows_link_target()).
read_folder_link <- function(path) {
  if (on_windows()) {
    return(vapply(as.character(path), windows_link_target, "", USE.NAMES = FALSE))
  }
  Sys.readlink(path)
}

# NOTE: OS-specific
# read_folder_link() for one path on Windows: a link is a folder whose real
# path (normalizePath()) is not where it lies. Of a link whose folder is gone R
# can tell no more than that: such a "folder" lists nothing, not even itself
# ("."). Its target reads "(missing)".
windows_link_target <- function(path) {
  if (is.na(path) || !nzchar(path) || !file.exists(path)) {
    return(NA_character_)
  }
  real <- normalizePath(path, winslash = "/", mustWork = FALSE)
  place <- file.path(normalizePath(dirname(path), winslash = "/", mustWork = FALSE), basename(path))
  if (!identical(path_key(real), path_key(single_slashes(place)))) {
    # A short name (RAVE-G~1) is no link: its long name lies in the same folder
    short <- grepl("~[0-9]", basename(path)) && identical(path_key(dirname(real)), path_key(dirname(place)))
    return(if (short) "" else real)
  }
  gone <- dir.exists(path) && !length(list.files(path, all.files = TRUE))
  if (gone) "(missing)" else ""
}

# NOTE: OS-specific
# Whether `path` is a link to a folder that is gone. file.exists() and
# dir.exists() are FALSE for one on macOS, but TRUE on Windows, where they see
# the link itself.
is_dead_link <- function(path) {
  target <- read_folder_link(path)
  if (is.na(target) || !nzchar(target)) {
    return(FALSE)
  }
  if (on_windows()) identical(target, "(missing)") else !file.exists(path)
}

# NOTE: OS-specific
# Makes `link` a link to the folder `target`, replacing a link already there
# in one step: the link is made under a temporary name next to it and
# renamed onto `link` (file.symlink() onto a link to a folder would make the
# link inside that folder instead). The folder `link` goes in must be there.
# Stops with the reason when the link cannot be made, and leaves no
# temporary link. Returns `link`, invisibly.
#
# On Windows the link is a junction, which any account can make. It cannot
# replace another one, so an old link goes first (unlink() removes a junction,
# never what it links to), and for a moment there is none.
link_folder <- function(target, link) {
  parent <- dirname(link)
  temp <- file.path(parent, basename(tempfile(paste0(".", basename(link), ".link-"))))
  problem <- NULL
  make_link <- if (on_windows()) get("Sys.junction", envir = baseenv()) else file.symlink
  made <- withCallingHandlers(
    make_link(target, temp),
    warning = function(w) {
      problem <<- conditionMessage(w)
      invokeRestart("muffleWarning")
    }
  )
  if (!isTRUE(made)) {
    stop(sprintf("could not make a link in %s: %s", parent, if (is.null(problem)) "file.symlink() failed" else problem),
         call. = FALSE)
  }
  if (on_windows()) {
    old <- read_folder_link(link)
    if (!is.na(old) && nzchar(old)) {
      unlink(link)
    }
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
    if (on_windows() && same_folder(link, target)) {
      # Another program made the same link in that moment
      return(invisible(link))
    }
    stop(sprintf("could not put the link at %s: %s", link, if (is.null(problem)) "file.rename() failed" else problem),
         call. = FALSE)
  }
  invisible(link)
}

# NOTE: OS-specific
# Copies the folder or file `from` to `to`, which must not be there: under a
# temporary name next to `to` (`.<name>.copy-<pid>`), renamed when the copy is
# complete, so a copy that is stopped leaves nothing half-made at `to`.
# `cp -c` copies without taking space when both are on one disk (APFS
# clones); when that fails, a plain copy is made. On Linux, whose cp (GNU) has
# no -c, the plain copy is made at once. A link at `from` is copied
# as what it links to. The copy is made readable and writable by the group,
# as the shared folder is, and the folders made for it too. `timeout`
# (seconds; 0 or Inf for none) stops a copy that takes longer. Returns ""
# when the copy is in place, else why it is not.
#
# On Windows base R copies the files one by one (windows_copy()), the time is
# looked at between two files, and there are no modes to set.
copy_tree <- function(from, to, timeout = 0, cp = "/bin/cp") {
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
  if (on_windows()) {
    late <- function() limit > 0 && as.numeric(difftime(Sys.time(), started, units = "secs")) >= limit
    why <- windows_copy(from, temp, late)
    if (nzchar(why)) {
      return(if (identical(why, "late")) too_long else why)
    }
    if (path_there(to)) {
      return(sprintf("%s is there already", to))
    }
    return(if (isTRUE(suppressWarnings(replace_file(temp, to)))) "" else sprintf("the copy could not be renamed to %s", to))
  }
  status <- run(if (on_linux()) "-RH" else "-RHc")
  if (identical(status, 124L)) {
    return(too_long)
  }
  if (!identical(status, 0L) && !on_linux()) {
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

# NOTE: OS-specific
# Copies the folder or file `from` to `to`, which is not there, with base R;
# `late()` is asked before each file. Returns "" when all is copied, "late" when
# there was no time left, else what could not be copied.
windows_copy <- function(from, to, late = function() FALSE) {
  copy <- function(source, target) {
    isTRUE(suppressWarnings(file.copy(source, target, copy.mode = FALSE, copy.date = TRUE)))
  }
  if (!dir.exists(from)) {
    if (late()) {
      return("late")
    }
    return(if (copy(from, to)) "" else sprintf("%s could not be copied", from))
  }
  folders <- list.dirs(from, full.names = FALSE)
  for (folder in folders) {
    folder <- if (nzchar(folder)) file.path(to, folder) else to
    if (!dir.create(folder, showWarnings = FALSE)) {
      return(sprintf("the folder %s cannot be made", folder))
    }
  }
  for (file in list.files(from, recursive = TRUE, all.files = TRUE, no.. = TRUE)) {
    if (late()) {
      return("late")
    }
    if (!copy(file.path(from, file), file.path(to, file))) {
      return(sprintf("%s could not be copied", file.path(from, file)))
    }
  }
  ""
}

# NOTE: OS-specific
# Runs `rscript` with the words `args` (quoted here) and without the
# environment variables named in `unset`, for this one call: the lines it
# prints, or character() when it cannot run. `timeout` is in seconds.
#
# On Windows, which has no /usr/bin/env, this R goes without them for the time
# of the call.
run_plain_r <- function(rscript, args, unset = character(), timeout = 60) {
  if (on_windows()) {
    if (length(unset)) {
      old <- Sys.getenv(unset, unset = NA, names = TRUE)
      on.exit(apply_env(old), add = TRUE)
      Sys.unsetenv(unset)
    }
    return(tryCatch(
      suppressWarnings(system2(rscript, shQuote(args), stdout = TRUE, stderr = FALSE, timeout = timeout)),
      error = function(e) character()
    ))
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

# NOTE: OS-specific
# Renames the file or folder `from` to `to` in one step, replacing a file at
# `to`: a reader sees the old file or the new one, never half of one. TRUE
# when it is renamed; FALSE, with file.rename()'s warning, when not.
#
# Windows refuses while another program has one of them open (the launcher's
# poller, an antivirus), so there it is tried again for up to `within` seconds.
# It is not when that cannot help: `from` or the folder of `to` is not there,
# or `to` is a folder.
replace_file <- function(from, to, within = 3) {
  if (on_windows()) {
    deadline <- Sys.time() + within
    while (file.exists(from) && dir.exists(dirname(to)) && !dir.exists(to) && Sys.time() < deadline) {
      if (isTRUE(suppressWarnings(file.rename(from, to)))) {
        return(TRUE)
      }
      Sys.sleep(0.05)
    }
  }
  file.rename(from, to)
}

# NOTE: OS-specific
# The lines of the text file `path`, a record that replace_file() may be
# replacing: at that moment Windows refuses to open it, so there it is tried
# again for up to `within` seconds, as long as it is there. Else a job or a
# session would look for a moment as if it had no record.
read_record_lines <- function(path, within = 1) {
  if (on_windows()) {
    deadline <- Sys.time() + within
    while (file.exists(path) && !dir.exists(path) && Sys.time() < deadline) {
      lines <- tryCatch(suppressWarnings(readLines(path, warn = FALSE)), error = function(e) NULL)
      if (!is.null(lines)) {
        return(lines)
      }
      Sys.sleep(0.01)
    }
  }
  readLines(path, warn = FALSE)
}

# NOTE: OS-specific
# Deletes the folder `path` with what is in it, and tells whether it is gone.
# Windows refuses a file that a program has open, also one that is just ending
# (a session that was stopped a moment ago), so there it is tried again for up
# to `within` seconds.
remove_folder <- function(path, within = 5) {
  deadline <- Sys.time() + if (on_windows()) within else 0
  repeat {
    unlink(path, recursive = TRUE)
    if (!file.exists(path)) {
      return(TRUE)
    }
    if (Sys.time() >= deadline) {
      return(FALSE)
    }
    Sys.sleep(0.1)
  }
}

# ---- Changing packages -------------------------------------------------------

# NOTE: OS-specific
# Whether an install or update may go on while RAVE runs (--ignore-running):
# not on Windows, where a loaded DLL cannot be overwritten (`os`: a
# .Platform$OS.type to use instead)
can_replace_loaded_packages <- function(os = .Platform$OS.type) {
  !on_windows(os)
}

# NOTE: OS-specific
# The type of package the last step of an update installs (R/install.R): the
# source packages, where a new version is first. The RAVE installer's build on
# Windows (`rave` names its profile in RAVE_PKG_PROFILE) takes ready-made
# packages: building one needs Rtools, and a build that fails leaves the
# library without the package it had.
update_package_type <- function() {
  if (on_windows() && nzchar(Sys.getenv("RAVE_PKG_PROFILE"))) "binary" else "source"
}

# NOTE: OS-specific
# Installs the packages `pkgs` (as pak names them) into `lib` with pak: the
# newest version of each, and with `upgrade` of all they need too. pak looks for
# new versions once a day; with `newest` it looks now. On Windows the launcher's
# R has some packages loaded (ps, processx): pak moves such a package aside,
# where install.packages() warns and keeps the old one.
#
# pak takes a newer source over a ready-made package, and compiles it. Where
# ready-made ones are wanted (update_package_type()) it gets no sources, except
# for those of `pkgs` that are there only as source. "*" is the platform of an
# installed package without compiled code: without it, pak installs all of these
# again. `pak` replaces pak's namespace in tests.
#
# On Linux, Posit Package Manager (P3M) may send a source package where pak
# planned a ready-made one. pak compiles it only when the packages it links to
# (LinkingTo) are in its plan, and the option pkg.include_linkingto puts them
# there. The option pkg.sysreqs = FALSE keeps pak from running sudo to install
# the Ubuntu packages: pak's sudo cannot ask for a password, and when it fails
# pak stops the whole installation. pak then only prints which ones are
# missing, and RAVE prints them before (pak_system_requirements()). Both
# options last for this call only.
pak_install <- function(pkgs, lib, upgrade, newest = FALSE, pak = asNamespace("pak")) {
  install <- function(pkgs) {
    if (length(pkgs)) {
      pak$pkg_install(pkg = pkgs, lib = lib, upgrade = upgrade, ask = FALSE, dependencies = NA)
    }
  }
  # NOTE: OS-specific
  if (on_linux()) {
    linux_options <- options(pkg.include_linkingto = TRUE, pkg.sysreqs = FALSE)
    on.exit(options(linux_options), add = TRUE)
  }
  binary <- identical(update_package_type(), "binary")
  if (binary) {
    old <- options(pkg.platforms = c(R.version$platform, "*"))
    on.exit(options(old), add = TRUE)
  }
  if (newest) {
    pak$meta_update()
  }
  if (binary) {
    names <- sub("^any::", "", pkgs)
    ready_made <- names %in% pak$meta_list(pkg = names)$package
    install(pkgs[ready_made])
    options(old)
    pkgs <- pkgs[!ready_made]
  }
  install(pkgs)
}

# NOTE: OS-specific
# The user agent for R's own install.packages() on Linux, in the form that
# Posit Package Manager (P3M) documents. With R's default, P3M sends the source
# package and R compiles it; with this text P3M sends its ready-made package.
# Returns the text; each caller sets it as the R option HTTPUserAgent for the
# time of its own call (install_packages(), add_r_package()).
p3m_user_agent <- function() {
  sprintf(
    "R/%s R (%s)", getRversion(),
    paste(getRversion(), R.version$platform, R.version$arch, R.version$os)
  )
}

# NOTE: OS-specific
# The Ubuntu packages that the R packages `packages` (as pak names them) and
# the packages they depend on need, and that are not installed, from pak's
# table of system requirements. Returns list(missing, command, by_package,
# rust, note):
# - missing: the names of the Ubuntu packages. pak$pkg_sysreqs() lists a
#   package also when it is installed, so the installed ones are removed: by
#   name, and by the names that an installed package provides
#   (pak$sysreqs_list_system_packages(), the rows whose status ends in "i").
# - command: "sudo apt-get install -y <names>", or "" when none is missing
# - by_package: for each missing name, the R packages that need it
# - rust: TRUE when pak's table runs the installer of Rust (sh.rustup.rs),
#   which RAVE never runs
# - note: "", or why nothing was checked when pak fails (no internet, no
#   pak); missing is then empty, so that the installation goes on.
# It installs nothing, and looks in the repositories of getOption("repos").
# pak 0.11.2 names its column of provided names "provides", and pak's help
# page "capabilities": whichever is there is read. `pak` replaces pak's
# namespace in tests.
pak_system_requirements <- function(packages, pak = asNamespace("pak")) {
  answer <- list(missing = character(), command = "", by_package = list(), rust = FALSE, note = "")
  tryCatch({
    needs <- pak$pkg_sysreqs(packages)
    rows <- needs$packages
    wanted <- as.character(unlist(rows$system_packages))
    wanted <- unique(wanted[!is.na(wanted) & nzchar(wanted)])
    answer$rust <- any(grepl("sh.rustup.rs", c(needs$pre_install, unlist(rows$pre_install)), fixed = TRUE))
    if (length(wanted)) {
      system <- pak$sysreqs_list_system_packages()
      system <- system[grepl("^.i$", system$status), , drop = FALSE]
      provided <- if ("provides" %in% names(system)) system$provides else system$capabilities
      installed <- c(as.character(system$package), as.character(unlist(provided)))
      missing <- sort(setdiff(wanted, installed), method = "radix")
      answer$missing <- missing
      answer$by_package <- structure(lapply(missing, function(name) {
        needed <- vapply(rows$system_packages, function(names) name %in% names, logical(1))
        sort(unique(as.character(unlist(rows$packages[needed]))), method = "radix")
      }), names = missing)
      if (length(missing)) {
        answer$command <- paste(c("sudo apt-get install -y", missing), collapse = " ")
      }
    }
    answer
  }, error = function(e) {
    reason <- trimws(gsub("[[:space:]]+", " ", conditionMessage(e)))
    list(
      missing = character(), command = "", by_package = list(), rust = FALSE,
      note = sprintf("RAVE could not check which Ubuntu packages the R packages need: %s", reason)
    )
  })
}

# NOTE: OS-specific
# For the `rave` command (installer/cli) on Linux, before `rave install
# r-<name>` and `rave update` install R packages: which Ubuntu packages the R
# packages `packages` need and are missing (pak_system_requirements()). Without
# `packages`, those that update_rave() installs (update_rave_packages()). The
# repositories are the ones both commands use (get_mirror()). Writes one line
# of JSON to standard output, the last one:
#   {"missing": ["<Ubuntu name>", ...], "command": "sudo apt-get install -y
#   <names>" or "", "by_package": {"<Ubuntu name>": ["<R package>", ...]},
#   "rust": true or false, "note": "<text>" or ""}
# Messages, pak's among them, go to standard error. When pak fails, "missing"
# is empty and "note" says why. Systems other than Ubuntu and Debian
# (on_debian_like()), such as macOS, Windows or Fedora, have no Ubuntu
# packages: the answer is empty there. Returns 0L, the exit status for R. The
# `rave` command calls it by name, as
# ravemanager:::cli_system_requirements(<packages>): keep its name, its
# argument and what it prints stable.
cli_system_requirements <- function(packages = character()) {
  answer <- list(missing = character(), command = "", by_package = list(), rust = FALSE, note = "")
  if (on_debian_like()) {
    old <- options(repos = getOption("repos"))
    sink(stderr())
    answer <- tryCatch({
      packages <- as.character(packages)
      if (!length(packages)) {
        packages <- update_rave_packages()
      }
      options(repos = get_mirror())
      pak_system_requirements(packages)
    }, error = function(e) {
      reason <- trimws(gsub("[[:space:]]+", " ", conditionMessage(e)))
      list(
        missing = character(), command = "", by_package = list(), rust = FALSE,
        note = sprintf("RAVE could not check which Ubuntu packages the R packages need: %s", reason)
      )
    }, finally = {
      sink()
      options(old)
    })
  }
  by_package <- lapply(answer$by_package, function(names) I(as.character(names)))
  cli_out(cli_json(list(
    missing = I(as.character(answer$missing)),
    command = as.character(answer$command),
    by_package = structure(by_package, names = as.character(names(answer$by_package))),
    rust = isTRUE(answer$rust),
    note = as.character(answer$note)
  )))
  invisible(0L)
}

# NOTE: OS-specific
# For R used directly on Ubuntu or Debian (on_debian_like();
# ravemanager::install(), update_rave() or install_packages() in an R
# console): prints which Ubuntu packages the R packages `packages` need and
# are missing (pak_system_requirements()), with
# the command that installs them, and then the installation goes on. It never
# runs sudo and asks nothing. It prints nothing under the `rave` command,
# which sets RAVE_PKG_PROFILE and checks by itself (cli_system_requirements()),
# and nothing without pak. `repos`: the repositories of the installation, for
# the time of the check. Returns pak_system_requirements()'s list, or NULL
# when it did not check, invisibly.
report_system_requirements <- function(packages, repos = get_mirror()) {
  if (!on_debian_like() || nzchar(Sys.getenv("RAVE_PKG_PROFILE")) || !length(packages) || !is_installed("pak")) {
    return(invisible())
  }
  old <- options(repos = repos)
  on.exit(options(old), add = TRUE)
  answer <- pak_system_requirements(packages)
  lines <- character()
  if (nzchar(answer$note)) {
    lines <- answer$note
  }
  if (length(answer$missing)) {
    needed_by <- vapply(answer$by_package[answer$missing], paste, "", collapse = ", ")
    lines <- c(
      lines,
      "These Ubuntu packages are not installed, and the R packages may need them:",
      sprintf("  %s (for %s)", answer$missing, needed_by),
      "An administrator can install them with this command:",
      paste0("  ", answer$command),
      "The installation goes on now. An R package that must be compiled may fail until these Ubuntu packages are installed."
    )
  }
  if (isTRUE(answer$rust)) {
    lines <- c(lines, "tomledit and yaml12 need the Rust compiler only when they must be compiled, and RAVE does not install it.")
  }
  if (length(lines)) {
    message(paste(lines, collapse = "\n"))
  }
  invisible(answer)
}
