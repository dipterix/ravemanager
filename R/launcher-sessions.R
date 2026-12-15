# RAVE sessions as the launcher sees them: where a session's files are, whether
# its process is alive, and how to stop it. Base R only; everything is
# internal.
#
# A process is looked up with /bin/ps (it sees every account's processes) and
# signalled with /bin/kill. Ports are tried with base R sockets, never a URL
# function that could go through a proxy.

# A session id: session-<yymmdd>-<HHMMSS>-<zone>-<4 characters>, where the
# zone is what %Z gives, letters ("EST") or, in a zone without letters, a
# signed offset ("-03", "+0545"). The one copy: inst/shell/launcher.R reads
# it, and bin/rave and ci/test-install.sh of installer/macos repeat it (their
# tests check that they agree).
session_id_pattern <- "^session-[0-9]{6}-[0-9]{6}-[+-]?[^-]+-[A-Z0-9]{4}$"

# The folder of a session's own logs, `<logs>/Session-<id without "session-">`
session_log_dir <- function(id, paths = launcher_paths()) {
  if (!is.character(id) || length(id) != 1 || is.na(id) ||
      !grepl(session_id_pattern, id)) {
    stop(sprintf("`%s` is not a session id", paste(id, collapse = " ")), call. = FALSE)
  }
  file_path(paths$logs, paste0("Session-", sub("^session-", "", id)))
}

# `path` with its links resolved, also when the folder does not exist yet:
# normalizePath() leaves a missing path as written (/var stays, a doubled slash
# stays), so the deepest existing parent is resolved and the missing parts are
# added to it one by one. Returns a single string.
resolve_missing_path <- function(path) {
  path <- path.expand(path)
  rest <- character()
  while (!file.exists(path)) {
    parent <- dirname(path)
    if (identical(parent, path)) {
      break
    }
    rest <- c(basename(path), rest)
    path <- parent
  }
  path <- normalizePath(path, mustWork = FALSE)
  for (part in rest) {
    path <- file.path(sub("/+$", "", path), part)
  }
  path
}

# The folder `use_profile()` sets as `ravedash_session_root`. The installer's
# profile (it has `build/root`) gives each account a runtime folder of its
# own, so its sessions are right in `<runtime_root>/sessions` and RAVE's cache
# (`tensor_temp_path`) is `<runtime_root>/cache`. Accounts may share the
# runtime folder of another profile (make_profile() puts it under
# `share_root`): there the sessions are in `<runtime_root>/sessions/<user>`
# and the cache is `<runtime_root>/shared`. The folder is only computed,
# unless `ensure` is TRUE and the profile is the installer's: then the runtime
# folder is made, with a fallback (`ensure_runtime_dir()`) when it cannot be
# made or written to. The runtime folder is the value's "runtime" attribute,
# and the cache folder its "cache" attribute.
session_root_for_config <- function(config, user, ensure = FALSE) {
  runtime_root <- config$paths$runtime_root
  is_build_profile <- is.list(config$build) && length(config$build$root) > 0
  if (is_build_profile && ensure) {
    runtime <- normalizePath(ensure_runtime_dir(runtime_root), mustWork = FALSE)
  } else {
    runtime <- resolve_missing_path(runtime_root)
  }
  if (is_build_profile) {
    root <- file.path(runtime, "sessions")
    cache <- file.path(runtime, "cache")
  } else {
    root <- file.path(runtime, "sessions", user)
    cache <- file.path(runtime, "shared")
  }
  attr(root, "runtime") <- runtime
  attr(root, "cache") <- cache
  root
}

# The same folder for a profile file; nothing is made
session_root_for_profile <- function(profile_path, user = profile_user()) {
  config <- expand_profile_paths(read_profile(profile_path), user = user)
  session_root_for_config(config, user, ensure = FALSE)
}

# Numbers or text from `ps`: the value of one output column of a process, or NA
# when the process is not there
ps_value <- function(pid, field) {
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
  out <- trimws(out[nzchar(trimws(out))])
  if (!length(out) || !is.null(attr(out, "status"))) {
    return(NA_character_)
  }
  out[[1]]
}

# Whether a process exists and is not a zombie
process_alive <- function(pid) {
  state <- ps_value(pid, "stat")
  !is.na(state) && !startsWith(state, "Z")
}

# The command line of a process, or NA when it is not there
process_command <- function(pid) {
  if (!process_alive(pid)) {
    return(NA_character_)
  }
  ps_value(pid, "command")
}

# Whether the process's command line holds `marker`, for example
# "rave-pkg-start:<BuildId>". A pid that another program has taken over does
# not.
process_has_marker <- function(pid, marker) {
  command <- process_command(pid)
  !is.na(command) && grepl(marker, command, fixed = TRUE)
}

# TRUE when something on host:port replies to `HEAD / HTTP/1.0` with a line
# starting `HTTP/`
port_answers <- function(port, host = "127.0.0.1", timeout = 2) {
  port <- suppressWarnings(as.integer(port))
  if (length(port) != 1 || is.na(port)) {
    return(FALSE)
  }
  con <- tryCatch(
    suppressWarnings(socketConnection(
      host, port, open = "r+", blocking = TRUE, timeout = timeout
    )),
    error = function(e) NULL
  )
  if (is.null(con)) {
    return(FALSE)
  }
  on.exit(close(con), add = TRUE)
  reply <- tryCatch({
    writeLines(c("HEAD / HTTP/1.0", ""), con, sep = "\r\n")
    flush(con)
    suppressWarnings(readLines(con, n = 1L, warn = FALSE))
  }, error = function(e) character())
  length(reply) == 1 && startsWith(reply, "HTTP/")
}

# TRUE when host:port takes a TCP connection within `timeout` seconds; it need
# not reply. A RAVE whose R is busy still takes them: the system completes a
# connection to a listening socket before the program reads it.
port_accepts <- function(port, host = "127.0.0.1", timeout = 0.3) {
  port <- suppressWarnings(as.integer(port))
  if (length(port) != 1 || is.na(port) || port < 1L || port > 65535L) {
    return(FALSE)
  }
  con <- tryCatch(
    suppressWarnings(socketConnection(
      host, port, open = "r+b", blocking = TRUE, timeout = timeout
    )),
    error = function(e) NULL
  )
  if (is.null(con)) {
    return(FALSE)
  }
  close(con)
  TRUE
}

# TRUE when process `pid` listens on `port` (port_owner())
process_owns_port <- function(pid, port) {
  owner <- port_owner(port)
  !is.null(owner) && identical(unname(owner[["pid"]]), as.character(as.integer(pid)))
}

# The process listening on a TCP port, `c(pid = , command = )`, or NULL
port_owner <- function(port) {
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

# shidashi's `<session_path>/logs/server-info.log` (`key: value` lines) as a
# named character vector; `character()` when it is not there
read_server_info <- function(session_path) {
  path <- file.path(session_path, "logs", "server-info.log")
  if (!file.exists(path)) {
    return(character())
  }
  lines <- readLines(path, warn = FALSE)
  lines <- lines[grepl("^[^:]+:", lines)]
  values <- sub("^[^:]+:[[:space:]]*", "", lines)
  names(values) <- sub(":.*$", "", lines)
  values
}

# The state of a session, one of "running", "starting", "stopped" and "failed",
# with attributes `pid`, `port` and `url` (NA when unknown).
# The record is `Session-<id>/server.dcf` (fields Status, Pid, Port, URL); a
# session started from Terminal has none, and shidashi's server-info.log in
# `session_path` stands in for it. A session runs only when its pid is alive
# and has `marker` on its command line (a pid another program has taken over
# never runs), and its port shows it serves:
# - recorded "running", or known from server-info.log (shidashi writes it for
#   a running app and removes it when the app stops): the port takes a TCP
#   connection, or `port_owner()` names the pid. A busy R does not reply to
#   HTTP in time, and stays running.
# - otherwise: the port answers HTTP. Only that makes a starting session
#   running.
# A recorded "running" whose process lives but whose port takes no
# connection is "starting"; one whose process is gone (or not RAVE) is
# "stopped".
session_status <- function(id, session_path, paths = launcher_paths(), marker) {
  dcf <- file.path(session_log_dir(id, paths), "server.dcf")
  record <- read_state_dcf(dcf)
  recorded <- NA_character_
  if (length(record)) {
    recorded <- tolower(if ("Status" %in% names(record)) record[["Status"]] else "")
    pick <- function(name) if (name %in% names(record)) record[[name]] else ""
    pid <- pick("Pid")
    port <- pick("Port")
    url <- pick("URL")
  } else {
    info <- read_server_info(session_path)
    pick <- function(name) if (name %in% names(info)) info[[name]] else ""
    pid <- pick("pid")
    port <- pick("port")
    url <- pick("url")
  }
  pid <- suppressWarnings(as.integer(pid))
  port <- suppressWarnings(as.integer(port))
  url <- if (nzchar(url)) url else NA_character_

  ours <- process_has_marker(pid, marker)
  serves <- ours && (
    if (is.na(recorded) || recorded == "running") {
      port_accepts(port) || process_owns_port(pid, port)
    } else {
      port_answers(port)
    }
  )
  status <- if (serves) {
    "running"
  } else if (is.na(recorded)) {
    "stopped"
  } else if (recorded == "failed") {
    "failed"
  } else if (recorded == "starting") {
    # no pid yet means the launcher has not started the process
    if (ours || is.na(pid)) "starting" else "failed"
  } else if (recorded == "running" && ours) {
    # alive, but its port takes no connection (yet)
    "starting"
  } else {
    "stopped"
  }
  structure(status, pid = pid, port = port, url = url)
}

# The id of a session folder as a time, or NA. The id is
# session-<yymmdd>-<HHMMSS>-<time zone>-<4 characters>, in local time.
session_id_time <- function(id) {
  stamp <- sub("^session-([0-9]{6}-[0-9]{6})-.*$", "\\1", id)
  as.POSIXct(strptime(stamp, "%y%m%d-%H%M%S"))
}

# The sessions of a profile, newest first, as a data.frame of id, created,
# path, status, pid, port and url. A profile that cannot be read or has
# problems gives no rows; its problems are the attribute `problems`.
list_launcher_sessions <- function(profile_path, paths = launcher_paths(), marker,
                                   user = profile_user()) {
  empty <- data.frame(
    id = character(), created = as.POSIXct(character()), path = character(),
    status = character(), pid = integer(), port = integer(), url = character(),
    stringsAsFactors = FALSE
  )
  fail <- function(problems) {
    attr(empty, "problems") <- as.character(problems)
    empty
  }
  config <- tryCatch(
    suppressWarnings(expand_profile_paths(read_profile(profile_path), user = user)),
    error = function(e) e
  )
  if (inherits(config, "error")) {
    return(fail(conditionMessage(config)))
  }
  problems <- profile_problems(config)
  if (length(problems)) {
    return(fail(problems))
  }

  root <- as.character(session_root_for_config(config, user, ensure = FALSE))
  ids <- list.files(root, pattern = session_id_pattern)
  ids <- ids[dir.exists(file.path(root, ids))]
  if (!length(ids)) {
    return(fail(character()))
  }
  created <- do.call(c, lapply(ids, session_id_time))
  ids <- ids[order(created, ids, decreasing = TRUE)]
  rows <- lapply(ids, function(id) {
    session_path <- file.path(root, id)
    status <- session_status(id, session_path, paths, marker)
    data.frame(
      id = id, created = session_id_time(id), path = session_path,
      status = as.character(status), pid = attr(status, "pid"),
      port = attr(status, "port"), url = attr(status, "url"),
      stringsAsFactors = FALSE
    )
  })
  out <- do.call(rbind, rows)
  rownames(out) <- NULL
  attr(out, "problems") <- character()
  out
}

# The pids of a process's children, their children, and so on
# (`pgrep -P`), as installer/macos/app/rave-app.sh finds them
process_descendants <- function(pid) {
  kids <- suppressWarnings(system2(
    "/usr/bin/pgrep", c("-P", as.integer(pid)), stdout = TRUE, stderr = FALSE
  ))
  kids <- suppressWarnings(as.integer(kids))
  kids <- kids[!is.na(kids)]
  as.integer(unlist(lapply(kids, function(kid) c(kid, process_descendants(kid)))))
}

# Stops a session's process: TERM, then KILL after `wait` seconds. The
# signals go to the process group only when it is the session's: the session
# leads it, or the group's leader is gone (what is left of a group whose
# leader started the session). Otherwise (the group of a shell, a terminal or
# this R) they go to the pid and its descendants, so the group's other
# processes are never signalled. Does nothing and returns FALSE when `pid` is
# not alive or lacks `marker`; TRUE when the process is gone.
stop_session_process <- function(pid, marker, wait = 10) {
  if (!process_has_marker(pid, marker)) {
    return(FALSE)
  }
  pid <- as.integer(pid)
  pgid <- suppressWarnings(as.integer(ps_value(pid, "pgid")))
  own <- suppressWarnings(as.integer(ps_value(Sys.getpid(), "pgid")))
  use_group <- !is.na(pgid) && !(!is.na(own) && pgid == own) &&
    (pgid == pid || !process_alive(pgid))
  targets <- if (use_group) paste0("-", pgid) else as.character(c(pid, process_descendants(pid)))
  send <- function(signal, targets) {
    suppressWarnings(system2(
      "/bin/kill", c(paste0("-", signal), "--", targets), stdout = FALSE, stderr = FALSE
    ))
  }
  # The pids of the TERM, for the KILL: the group, or those still alive
  remaining <- function() {
    if (use_group) {
      return(if (process_alive(pid)) targets else character())
    }
    targets[vapply(as.integer(targets), process_alive, NA)]
  }
  send("TERM", targets)
  deadline <- Sys.time() + wait
  while (length(remaining()) && Sys.time() < deadline) {
    Sys.sleep(0.1)
  }
  left <- remaining()
  if (length(left)) {
    send("KILL", left)
    deadline <- Sys.time() + 5
    while (process_alive(pid) && Sys.time() < deadline) {
      Sys.sleep(0.1)
    }
  }
  !process_alive(pid)
}
