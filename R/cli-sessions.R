# RAVE sessions as `rave` sees them: where a session's files are, whether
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

# The session marker without its build id. `rave start` of installer/macos
# (payload/bin/rave) puts `# rave-pkg-start:<BuildId>` in the code it gives R,
# so R's command line has it; with this prefix, a session of any build of the
# pkg counts. It is written out only here: no R code that bin/rave passes on
# a command line may hold it, or that R process would look like a session to
# pkg_session_pids(). RAVE.app's Launcher.swift has the same value.
session_marker_prefix <- "rave-pkg-start:"

# The folder of a session's own logs, `<logs>/Session-<id without "session-">`
session_log_dir <- function(id, paths = rave_paths()) {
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
# when the process is not there. The text is trimmed byte by byte: a command
# line may hold bytes that are not valid in the locale's encoding, and a
# character-wise regular expression stops with an error on them.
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
  trim <- function(x) {
    sub("^[ \t\r\n]+", "", sub("[ \t\r\n]+$", "", x, useBytes = TRUE), useBytes = TRUE)
  }
  out <- trim(out[nzchar(trim(out))])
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
  !is.na(command) && grepl(marker, command, fixed = TRUE, useBytes = TRUE)
}

# TRUE when something on host:port replies to `HEAD / HTTP/1.0` with a line
# starting `HTTP/` within `timeout` seconds. The reply is read from a socket
# that does not block, on this function's own clock. R's time limit for a
# blocking read counts only while nothing else wakes R, and a job that waits
# in the later package's queue (httpuv's randomPort() leaves one, see
# session_random_port()) wakes R many times a second: such a read would end
# only when the other side replies or closes.
port_answers <- function(port, host = "127.0.0.1", timeout = 2) {
  port <- suppressWarnings(as.integer(port))
  if (length(port) != 1 || is.na(port)) {
    return(FALSE)
  }
  con <- tryCatch(
    suppressWarnings(socketConnection(
      host, port, open = "r+", blocking = FALSE, timeout = timeout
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
    deadline <- Sys.time() + timeout
    repeat {
      line <- suppressWarnings(readLines(con, n = 1L, warn = FALSE))
      # Stop at a line, when the other side closed (isIncomplete() is FALSE:
      # nothing more will come), or when the time is over
      if (length(line) || !isIncomplete(con) || Sys.time() >= deadline) {
        break
      }
      Sys.sleep(0.02)
    }
    line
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

# Where a session that listens on `host` is probed (session_status(), and the
# runner that starts it, job_run_session()): 127.0.0.1 for a session on this
# Mac only, on every interface ("0.0.0.0", "::"), or with no host recorded;
# otherwise the address itself, since a session bound to one address of the
# network (a remote user's, on the RAVE server's address) answers only there
session_probe_host <- function(host) {
  host <- as.character(host)
  if (length(host) != 1 || is.na(host) || host %in% c("", "0.0.0.0", "::", "127.0.0.1", "localhost")) {
    return("127.0.0.1")
  }
  host
}

# Where a session listens, as `rave job list` shows it: "<host>:<port>" (an
# IPv6 host in brackets), or "port <port>" when its host was not recorded; ""
# when its port is not known
session_address <- function(host, port) {
  if (length(port) != 1 || is.na(port)) {
    return("")
  }
  if (length(host) != 1 || is.na(host) || !nzchar(host)) {
    return(sprintf("port %d", as.integer(port)))
  }
  if (grepl(":", host, fixed = TRUE)) {
    host <- sprintf("[%s]", host)
  }
  sprintf("%s:%d", host, as.integer(port))
}

# The address of a session that listens on `host` and `port`, where `rave`
# opens it and checks that it answers: 127.0.0.1 for every interface and
# localhost (session_probe_host()), the host itself otherwise, an IPv6 one in
# brackets
session_url_for <- function(host, port) {
  host <- session_probe_host(host)
  if (grepl(":", host, fixed = TRUE)) {
    host <- sprintf("[%s]", host)
  }
  sprintf("http://%s:%d/", host, as.integer(port))
}

# The state of a session, one of "running", "starting", "stopped" and "failed",
# with attributes `pid`, `host`, `port` and `url` (NA when unknown): those of
# its last start, also once it has stopped.
# The record is `Session-<id>/server.dcf` (fields Status, Pid, Host, Port,
# URL); a session started from Terminal has none, and shidashi's
# server-info.log in `session_path` stands in for it while it runs. A session
# runs only when its pid is alive and has `marker` on its command line (a pid
# another program has taken over never runs), and for a session with a record
# the session id too: such a session was started with `--session <id>` (by a
# job's runner, or by the old launcher), so its R holds the id, and a pid that
# another session's process has taken over never runs. A session known only
# from server-info.log (a plain `rave start` in Terminal makes its id inside
# R) has the marker alone to go by. Then its port must show it serves:
# - recorded "running", or known from server-info.log (shidashi writes it for
#   a running app and removes it when the app stops): the port takes a TCP
#   connection, or `port_owner()` names the pid. A busy R does not reply to
#   HTTP in time, and stays running.
# The port is tried at the host it listens on (session_probe_host()).
# - otherwise: the port answers HTTP. Only that makes a starting session
#   running.
# A recorded "running" whose process lives but whose port takes no
# connection is "starting"; one whose process is gone (or not RAVE) is
# "stopped".
# `table` (process_command_table()), when given, holds the command lines: a
# list reads the processes once (job_process_alive()) instead of one `ps` per
# session. `record` (read_state_dcf() of the session's server.dcf), when given,
# is used instead of reading the file: a list reads the records before the
# table of processes and works the status out from those.
session_status <- function(id, session_path, paths = rave_paths(), marker, table = NULL,
                           record = NULL) {
  if (is.null(record)) {
    record <- read_state_dcf(file.path(session_log_dir(id, paths), "server.dcf"))
  }
  recorded <- NA_character_
  if (length(record)) {
    recorded <- tolower(if ("Status" %in% names(record)) record[["Status"]] else "")
    pick <- function(name) if (name %in% names(record)) record[[name]] else ""
    pid <- pick("Pid")
    host <- pick("Host")
    port <- pick("Port")
    url <- pick("URL")
  } else {
    info <- read_server_info(session_path)
    pick <- function(name) if (name %in% names(info)) info[[name]] else ""
    pid <- pick("pid")
    host <- pick("host")
    port <- pick("port")
    url <- pick("url")
  }
  pid <- suppressWarnings(as.integer(pid))
  port <- suppressWarnings(as.integer(port))
  host <- if (!is.na(host) && nzchar(host)) unname(host) else NA_character_
  url <- if (nzchar(url)) url else NA_character_

  holds <- function(needle) {
    if (is.null(table)) process_has_marker(pid, needle) else job_process_alive(pid, needle, table)
  }
  # With a record, the process must hold the session id as well
  ours <- holds(marker) && (is.na(recorded) || holds(id))
  probe <- session_probe_host(host)
  serves <- ours && (
    if (is.na(recorded) || recorded == "running") {
      port_accepts(port, host = probe) || process_owns_port(pid, port)
    } else {
      port_answers(port, host = probe)
    }
  )
  status <- if (serves) {
    "running"
  } else if (is.na(recorded)) {
    "stopped"
  } else if (recorded == "failed") {
    "failed"
  } else if (recorded == "starting") {
    # no pid yet means the process has not been started
    if (ours || is.na(pid)) "starting" else "failed"
  } else if (recorded == "running" && ours) {
    # alive, but its port takes no connection (yet)
    "starting"
  } else {
    "stopped"
  }
  structure(status, pid = pid, host = host, port = port, url = url)
}

# The id of a session folder as a time, or NA. The id is
# session-<yymmdd>-<HHMMSS>-<time zone>-<4 characters>, in local time.
session_id_time <- function(id) {
  stamp <- sub("^session-([0-9]{6}-[0-9]{6})-.*$", "\\1", id)
  as.POSIXct(strptime(stamp, "%y%m%d-%H%M%S"))
}

# The folder of the sessions of a profile file, links resolved, from the one
# computation `rave` uses (session_root_for_config()), after the checks of a
# profile that is used: it must read and have no problems. The value is NA
# for a profile that does not, and its attribute `problems` says why (empty
# otherwise).
profile_session_folder <- function(profile_path, user = profile_user()) {
  config <- tryCatch(
    suppressWarnings(expand_profile_paths(read_profile(profile_path), user = user)),
    error = function(e) e
  )
  if (inherits(config, "error")) {
    return(structure(NA_character_, problems = conditionMessage(config)))
  }
  problems <- profile_problems(config)
  if (length(problems)) {
    return(structure(NA_character_, problems = as.character(problems)))
  }
  root <- resolve_missing_path(as.character(session_root_for_config(config, user, ensure = FALSE)))
  structure(root, problems = character())
}

# The sessions of a profile, newest first, as a data.frame of id, created,
# path, status, pid, host, port and url (session_status(), given `table`). A
# profile that cannot be read or has problems gives no rows; its problems are
# the attribute `problems`. `records`, a list of server.dcf records named by
# session id (read_state_dcf()), gives each session's record to
# session_status(); a session it lacks has its file read.
list_profile_sessions <- function(profile_path, paths = rave_paths(), marker,
                                  user = profile_user(), table = NULL, records = NULL) {
  fail <- function(problems) {
    empty <- list_sessions_in_root(character(), paths, marker)
    attr(empty, "problems") <- as.character(problems)
    empty
  }
  folder <- profile_session_folder(profile_path, user)
  if (length(attr(folder, "problems"))) {
    return(fail(attr(folder, "problems")))
  }
  root <- as.character(folder)
  out <- list_sessions_in_root(root, paths, marker, table, records)
  attr(out, "problems") <- character()
  out
}

# The sessions in the folder `root` (session folders, named by
# session_id_pattern; other names and files are skipped), newest first, as a
# data.frame of id, created, path, status, pid, host, port and url
# (session_status(), given `table` and `records` as in list_profile_sessions()).
# A folder that is not there has none.
list_sessions_in_root <- function(root, paths = rave_paths(), marker, table = NULL, records = NULL) {
  out <- data.frame(
    id = character(), created = as.POSIXct(character()), path = character(),
    status = character(), pid = integer(), host = character(), port = integer(), url = character(),
    stringsAsFactors = FALSE
  )
  root <- as.character(root)
  if (length(root) != 1L || is.na(root) || !nzchar(root)) {
    return(out)
  }
  ids <- list.files(root, pattern = session_id_pattern)
  ids <- ids[dir.exists(file.path(root, ids))]
  if (!length(ids)) {
    return(out)
  }
  created <- do.call(c, lapply(ids, session_id_time))
  ids <- ids[order(created, ids, decreasing = TRUE)]
  rows <- lapply(ids, function(id) {
    session_path <- file.path(root, id)
    record <- if (id %in% names(records)) records[[id]] else NULL
    status <- session_status(id, session_path, paths, marker, table, record)
    data.frame(
      id = id, created = session_id_time(id), path = session_path,
      status = as.character(status), pid = attr(status, "pid"), host = attr(status, "host"),
      port = attr(status, "port"), url = attr(status, "url"),
      stringsAsFactors = FALSE
    )
  })
  out <- do.call(rbind, rows)
  rownames(out) <- NULL
  out
}

# ---- The processes a stop takes ------------------------------------------------
#
# A RAVE session starts R processes of its own, and its stop takes them too.
# RAVE's helpers leave them in three places: forked workers (mcparallel,
# future::multicore) are the session's children in its process group; a
# parallelly PSOCK worker is an orphan (parent 1) in the session's group; a
# callr job or future.callr worker (processx calls setsid) leads a process
# group of its own, with the session as its parent. So a stop takes the
# session, its descendants, and the process groups that any of them leads.

# The lines `/bin/ps -axww -o <columns>` prints, without a header (each column
# is given as `name=`), or `character()` when ps fails. ps shows a newline
# inside an argument as \012, so each process is one line.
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

# Every process from one `ps` call, as a data.frame of pid, ppid, pgid, uid and
# start (the `lstart` text, such as "Fri Dec  4 10:48:23 2026"). The pid and
# the start time together name a process: a pid that another program has
# taken over since has another start time. No rows when ps fails.
process_table <- function() {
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

# `pid` and its ancestors (parent, its parent, ...) in `table`
process_lineage <- function(pid, table) {
  lineage <- integer()
  pid <- suppressWarnings(as.integer(pid))
  while (length(pid) == 1 && !is.na(pid) && pid > 0L && !(pid %in% lineage)) {
    lineage <- c(lineage, pid)
    pid <- table$ppid[match(pid, table$pid)]
  }
  lineage
}

# The pids to stop with session `pid`, from `table` (process_table()): the
# session, its descendants (ppid links), and every process whose process group
# is led by one of them (pgid == the pid of a member), until no more join.
# Only processes of the session's account; never `self` (the stopper), its
# ancestors, or launchd (pid 1) and the kernel. `integer()` when `table` does
# not have the session, or when the session is the stopper or its ancestor.
session_process_set <- function(pid, table, self = Sys.getpid()) {
  pid <- suppressWarnings(as.integer(pid))
  if (length(pid) != 1 || is.na(pid) || pid <= 1L || !(pid %in% table$pid)) {
    return(integer())
  }
  excluded <- process_lineage(self, table)
  if (pid %in% excluded) {
    return(integer())
  }
  uid <- table$uid[match(pid, table$pid)]
  candidates <- table[!is.na(table$pid) & table$pid > 1L & !is.na(table$uid) & table$uid == uid &
                        !(table$pid %in% excluded), , drop = FALSE]
  members <- pid
  repeat {
    joining <- candidates$pid[!(candidates$pid %in% members) &
                                (candidates$ppid %in% members | candidates$pgid %in% members)]
    if (!length(joining)) {
      break
    }
    members <- c(members, joining)
  }
  sort(unique(members))
}

# The process groups that processes of `set` lead (pgid == pid), but not the
# group of `self` (the stopper) or of any of its ancestors: a signal to one of
# these groups never reaches the stopper
session_led_groups <- function(set, table, self = Sys.getpid()) {
  set <- as.integer(set)
  own <- table$pgid[match(process_lineage(self, table), table$pid)]
  if (identical(as.integer(self), Sys.getpid())) {
    own <- c(own, suppressWarnings(as.integer(ps_value(self, "pgid"))))
  }
  pgid <- table$pgid[match(set, table$pid)]
  led <- set[!is.na(pgid) & pgid == set]
  sort(unique(setdiff(led, own)))
}

# The pids of `pids` that `after` shows with the same start time as `before`
# (two process_table() snapshots): the same processes, still there
same_processes <- function(pids, before, after) {
  pids <- as.integer(pids)
  then <- before$start[match(pids, before$pid)]
  now <- after$start[match(pids, after$pid)]
  pids[!is.na(then) & !is.na(now) & then == now]
}

# Whether process `pid` still runs (not a zombie) and is the process that
# started at `start` (its lstart text)
process_still_runs <- function(pid, start) {
  !is.na(start) && process_alive(pid) && identical(ps_value(pid, "lstart"), start)
}

# Sends `signal` to `targets` (pids, and "-<pgid>" for a process group) with
# one /bin/kill call
send_signal <- function(signal, targets) {
  if (length(targets)) {
    suppressWarnings(system2(
      "/bin/kill", c(paste0("-", signal), "--", targets), stdout = FALSE, stderr = FALSE
    ))
  }
  invisible()
}

# Stops RAVE sessions with the processes they started. Only a pid that is
# alive and has `marker` on its command line (by default the prefix of any
# build) is stopped. One process_table() snapshot, taken before the first
# signal, gives each session's processes (session_process_set()). TERM goes to
# each of them, and to each process group one of them leads
# (session_led_groups(): the group signal also reaches orphans in it); then
# one wait, until every session's process has ended or `wait` seconds have
# passed; then KILL to each of those processes that still runs with the start
# time of the snapshot, so a pid that another program has taken over in the
# meantime is never signalled; then up to 5 s more for the sessions to end.
# A session that is this process or its ancestor is never signalled.
# Returns one logical per pid: TRUE when that session's process is gone,
# FALSE when it lacked the marker or still runs.
stop_session_processes <- function(pids, marker = session_marker_prefix, wait = 10) {
  pids <- suppressWarnings(as.integer(pids))
  ours <- vapply(pids, function(pid) !is.na(pid) && process_has_marker(pid, marker), NA)
  if (!any(ours)) {
    return(rep(FALSE, length(pids)))
  }
  table <- process_table()
  sessions <- unique(pids[ours])
  sets <- lapply(sessions, session_process_set, table = table)
  members <- sort(unique(unlist(sets)))
  groups <- session_led_groups(members, table)
  starts <- table$start[match(sessions, table$pid)]
  # Whether session i still runs: the process of the snapshot (same start
  # time); one the snapshot does not have, while it has the marker
  still_runs <- function(i) {
    if (is.na(starts[[i]])) {
      process_has_marker(sessions[[i]], marker)
    } else {
      process_still_runs(sessions[[i]], starts[[i]])
    }
  }
  # The sessions that still run, `among` those signalled (a session with no
  # processes to signal is not waited for)
  signalled <- which(lengths(sets) > 0L)
  running <- function(among = signalled) {
    sessions[among][vapply(among, still_runs, NA)]
  }
  send_signal("TERM", c(members, if (length(groups)) paste0("-", groups)))
  deadline <- Sys.time() + wait
  while (length(running()) && Sys.time() < deadline) {
    Sys.sleep(0.1)
  }
  left <- same_processes(members, table, process_table())
  if (length(left)) {
    send_signal("KILL", left)
    deadline <- Sys.time() + 5
    while (length(running()) && Sys.time() < deadline) {
      Sys.sleep(0.1)
    }
  }
  ours & !(pids %in% running(seq_along(sessions)))
}

# The pids of this account's processes that `rave start` of the installation
# at `root` started, of any build: their command line holds the session marker
# prefix and `"<root>/`, the start of the library line `rave start` writes
# (.libPaths(c("<root>/<build>/library", ...))), with each space of `root`
# written as ~+~ (R's front end shows the code that way). `root` is the
# installation root (bin/rave's ROOT_DIR, links resolved): another
# installation's sessions, the real /Applications/rave's included, never
# match a test's root, or the other way round. `table` is
# process_command_table(); `uid` the account's user id.
pkg_session_pids <- function(root, table = process_command_table(),
                             uid = suppressWarnings(as.integer(ps_value(Sys.getpid(), "uid")))) {
  root <- sub("/+$", "", as.character(root))
  if (length(root) != 1 || is.na(root) || !nzchar(root) || length(uid) != 1 || is.na(uid)) {
    return(integer())
  }
  needle <- paste0("\"", gsub(" ", "~+~", root, fixed = TRUE), "/")
  hit <- !is.na(table$uid) & table$uid == uid &
    grepl(session_marker_prefix, table$command, fixed = TRUE, useBytes = TRUE) &
    grepl(needle, table$command, fixed = TRUE, useBytes = TRUE)
  as.integer(table$pid[hit])
}

# The sessions among `hits` (pkg_session_pids()) that no record names: the
# hits that are not one of `known`, the pids of the recorded sessions, and
# none of whose ancestors (parent, its parent, ... in `table`,
# process_table()) is another hit or one of `known`. A worker that a session
# forks (parallel::mcparallel(), future's multicore) keeps the session's
# command line, so it is a hit too; it is one of the processes of its session
# (session_process_set()), never a session of its own. A hit that `table`
# lacks (it has ended) stays. RAVE.app's unrecordedSessions() (Launcher.swift)
# has the same rule.
unrecorded_session_pids <- function(hits, known = integer(), table = process_table()) {
  hits <- unique(suppressWarnings(as.integer(hits)))
  hits <- hits[!is.na(hits)]
  known <- suppressWarnings(as.integer(known))
  others <- c(hits, known)
  alone <- vapply(hits, function(pid) {
    !(pid %in% known) && !any(process_lineage(pid, table)[-1] %in% others)
  }, NA)
  hits[alone]
}

# Seconds from ps's etime, "[[dd-]hh:]mm:ss" (the same in every locale, as
# lstart is not), or NA
etime_seconds <- function(text) {
  text <- trimws(as.character(text))
  pattern <- "^(?:([0-9]+)-)?(?:([0-9]+):)?([0-9]+):([0-9]+)$"
  if (length(text) != 1 || is.na(text) || !grepl(pattern, text, perl = TRUE)) {
    return(NA_real_)
  }
  parts <- regmatches(text, regexec(pattern, text, perl = TRUE))[[1]][-1]
  values <- suppressWarnings(as.numeric(parts))
  values[is.na(values)] <- 0
  sum(values * c(86400, 3600, 60, 1))
}

# When RAVE session `session` started, as a POSIXct: `Started` of its record
# (Session-<id>/server.dcf, rewritten at each start), else `now` less how long
# its process `pid` has run (a session started in Terminal has no record); NA
# when neither is known
session_start_time <- function(session, paths = rave_paths(), pid = NA, now = Sys.time()) {
  record <- read_state_dcf(file.path(session_log_dir(session, paths), "server.dcf"))
  started <- parse_iso_time(state_field(record, "Started"))
  if (!is.na(started)) {
    return(started)
  }
  elapsed <- etime_seconds(ps_value(pid, "etime"))
  if (is.na(elapsed)) {
    return(as.POSIXct(NA))
  }
  now - elapsed
}

# ---- What a session's start leaves --------------------------------------------

# The warnings of a session's start, from Session-<id>/warnings.txt (`rave
# start` adds them to the file RAVE_WARNING_FILE names), as one line of
# text: "" when the file is missing or empty, and cut to 300 characters, with
# "(see warnings.txt)" at the end, when it is longer
session_warning_text <- function(path) {
  lines <- tryCatch(
    suppressWarnings(readLines(path, warn = FALSE)), error = function(e) character()
  )
  lines <- trimws(gsub("[[:space:]]+", " ", lines))
  text <- paste(lines[nzchar(lines)], collapse = " ")
  if (nchar(text) > 300L) {
    text <- paste0(trimws(substr(text, 1L, 270L)), " ... (see warnings.txt)")
  }
  text
}

# The id `rave session new` wrote to `path`, the file RAVE_SESSION_ID_FILE
# named (its last line that is an id), or NA. The id is not read from the
# command's log, which can hold other lines.
new_session_id <- function(path) {
  # A missing file (the command failed early) is no id, and no warning
  lines <- tryCatch(suppressWarnings(readLines(path, warn = FALSE)), error = function(e) character())
  ids <- trimws(lines)
  ids <- ids[grepl(session_id_pattern, ids)]
  if (length(ids)) ids[[length(ids)]] else NA_character_
}
