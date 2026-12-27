# `rave job start --type=rave_session`: the check made before any job is
# made (session_job_check()), the port a session gets (choose_session_port()),
# the lock a start of a session holds (session_start_lock()), and the steps
# the job's runner takes to start the session (job_run_session()), with the
# session's record, Session-<id>/server.dcf (write_session_record()). The rules and the texts are the old launcher's
# (inst/launcher/R/sessions.R of commit 185bb7c: apps_start_choices(),
# apps_profile_problem(), apps_start_session(), choose_session_port(),
# write_server_record() and session_task_step()). Internal; httpuv and
# processx through asNamespace().

# A random free port at `host`, as an integer: httpuv's randomPort(). It
# tries a port by starting an httpuv server there and stopping it, which
# leaves a job in the queue of the later package in this R; later runs it
# only when R is idle. While a job waits there, R's own time limit never
# ends a blocking socket read that gets no data (measured: 120 s on a port
# that takes connections and never replies, with a limit of 1 s), so
# port_answers() keeps its own clock. Tests call this function only in a
# child R, so that no other read in the R that runs them loses its limit.
session_random_port <- function(host = "127.0.0.1") {
  as.integer(asNamespace("httpuv")$randomPort(host = host))
}

# The port to start a session on, as an integer. Empty, NA or 0 is a random
# free port at `host` (session_random_port()). Any other value must be a
# whole number from 1024 to 65535 that no program listens on (port_owner())
# and that gives no HTTP answer within 1 s at `host` (port_answers() at
# session_probe_host()). On Windows, when netstat shows that nothing listens
# on it (port_is_closed()), it is taken without either: port_owner() goes
# through every process there. Stops with the old start dialog's texts.
choose_session_port <- function(port, host = "127.0.0.1") {
  value <- suppressWarnings(as.numeric(port))
  given <- is.character(port) && length(port) == 1L && !is.na(port) && nzchar(trimws(port))
  if (!length(value) || (length(value) == 1L && is.na(value) && !given) || identical(value, 0)) {
    return(session_random_port(host))
  }
  if (length(value) != 1L || is.na(value) || value != round(value) || value < 1024 || value > 65535) {
    stop("The port must be a number from 1024 to 65535, or empty (or 0) for a random free one.", call. = FALSE)
  }
  port <- as.integer(value)
  if (port_is_closed(port)) {
    return(port)
  }
  owner <- port_owner(port)
  if (!is.null(owner)) {
    stop(sprintf(
      "Port %d is in use by %s (process %s). Choose another port, or leave it empty for a random free one.",
      port, owner[["command"]], owner[["pid"]]
    ), call. = FALSE)
  }
  if (port_answers(port, host = session_probe_host(host), timeout = 1)) {
    stop(sprintf(
      "Port %d is in use by another program. Choose another port, or leave it empty for a random free one.",
      port
    ), call. = FALSE)
  }
  port
}

# The path whose lock (with_file_lock(): the folder <path>.lock) a start of
# session `id` holds, `rave job start --type=rave_session --session=<id>`
# (cli_job_start()): <jobs>/.session-<id>. The start holds it from its check
# (session_job_check() reads whether the session is starting) until it has
# written the record that makes the session read starting (job_restart()'s
# update with RestartedAt, or job_start()'s new job with the SessionId).
# So a second start of the same session waits for the lock, then finds the
# session starting and is refused ("<id> is starting."). "" (no lock) for an
# id that cannot be a session's (not session_id_pattern, or a path:
# is_path_text()), which the check refuses.
session_start_lock <- function(id, paths = rave_paths()) {
  id <- as.character(id)
  if (length(id) != 1L || is.na(id) || !grepl(session_id_pattern, id) || is_path_text(id)) {
    return("")
  }
  file.path(paths$jobs, paste0(".session-", id))
}

# rave_session's check (job_types()), for `rave job start --type=rave_session
# [--host=<h>] [--port=<n>] [--session=<id>] [--open] [--from-comment=<comment
# folder>]`; job_check() has checked the options. Returns job_checked() of no
# words, the title "RAVE session", the fields Host, Port and Command (with
# --session also SessionId and SessionPath; with --from-comment also
# FromComment, the comment's folder, and CommentModule, the module it was
# made in) and the profile, plus:
# - `job`: the job that owns the session --session names, which starts it
#   again (job_restart()); "" for none, and then a new job is made;
# - `running`: NULL; for a session that runs already, the view (job_view())
#   of the job that owns it, or, when none does, of a record made from its
#   row of the session list (Type, SessionId, SessionPath, Host, Port, URL
#   and Pid; its `job` is null). Then nothing is started, and the other
#   fields are empty.
# The rules, each with its text:
# - no words;
# - --from-comment: a new session that starts with the settings a comment
#   was made with (R/cli-comments.R), so never with --session; the folder
#   must be a comment's that names its module and has saved settings
#   (comment_reproduce_check());
# - --session: the id of a session that session_list_all() lists, else "rave
#   job start: no session <id>". One that is starting (its row, or its
#   job), or whose job is stopping, is refused. Its job is the job its row
#   names when that is a rave_session job of the same session id.
# - the profile: --profile's; for --session without --profile, the one the
#   session was started with (its job's Profile, else server.dcf's) when it
#   is listed (list_profiles()) and keeps its sessions in the session's
#   folder (profile_session_folder()); otherwise the one `rave` uses
#   (pkg_profile_path()). It must have no problems (check_profile() with
#   require_library), its R data folder must hold RAVE's pipelines
#   (R/raveio/rave-pipelines, which Update RAVE installs), and for --session
#   it must keep its sessions in the session's folder: the texts then name
#   the listed profiles that do.
# - the host: --host, else for --session the host of its last start (its
#   row, else its job's), else 127.0.0.1. The port: --port (empty or 0 is a
#   random one), else for --session the port of its last start when it is
#   from 1024 to 65535, else a random one; then choose_session_port().
# - Command: "rave start [--session <id>] --host <h> --port <n>
#   --no-browser". For a new session the runner writes it again with
#   --session <id> once it has the id: one it makes, or for a session made
#   from a comment the one `rave session new` gave.
session_job_check <- function(words, options, ctx) {
  if (length(words)) {
    stop("rave job start: --type=rave_session takes no arguments.", call. = FALSE)
  }
  paths <- ctx$paths
  profiles <- list_profiles(personal_dir = paths$profiles)
  restart <- "session" %in% names(options)
  id <- command_option(options, "session")
  comment <- NULL
  if ("from-comment" %in% names(options)) {
    if (restart) {
      stop("rave job start: --from-comment starts a new session, so it cannot go with --session.", call. = FALSE)
    }
    comment <- comment_reproduce_check(command_option(options, "from-comment"))
  }
  row <- NULL
  owner <- ""
  owner_record <- character()
  text <- function(value) {
    value <- as.character(value)
    if (length(value) == 1L && !is.na(value)) value else ""
  }
  if (restart) {
    no_session <- sprintf("rave job start: no session %s", id)
    if (!grepl(session_id_pattern, id)) {
      stop(no_session, call. = FALSE)
    }
    listed <- session_list_all(paths, profiles)
    row <- listed[listed$id == id, , drop = FALSE]
    if (!nrow(row)) {
      stop(no_session, call. = FALSE)
    }
    row <- as.list(row[1L, , drop = FALSE])
    job_state <- text(unname(attr(listed, "job_status")[id]))
    named <- text(row$job)
    if (grepl(job_id_pattern, named)) {
      record <- job_read(named, paths)
      if (identical(state_field(record, "Type"), "rave_session") && identical(state_field(record, "SessionId"), id)) {
        owner <- named
        owner_record <- record
      }
    }
    if (identical(row$status, "starting") || identical(job_state, "starting")) {
      stop(sprintf("%s is starting.", id), call. = FALSE)
    }
    if (identical(job_state, "stopping")) {
      stop(sprintf("%s is stopping.", id), call. = FALSE)
    }
    if (identical(row$status, "running")) {
      return(c(job_checked(character(), "RAVE session"),
               list(job = owner, running = session_running_view(row, owner, paths))))
    }
  }

  # The profile
  folder <- function(path) text(profile_session_folder(path))
  listed_profile <- function(path) {
    any(file_key(profiles$path) == file_key(path))
  }
  profile <- ctx$profile_given
  if (!nzchar(profile) && restart) {
    recorded <- state_field(owner_record, "Profile")
    if (!nzchar(recorded)) {
      server <- read_state_dcf(file.path(session_log_dir(id, paths), "server.dcf"))
      recorded <- state_field(server, "Profile")
    }
    if (nzchar(recorded) && listed_profile(recorded) && identical(folder(recorded), row$root)) {
      profile <- recorded
    }
  }
  if (!nzchar(profile)) {
    profile <- pkg_profile_path()
  }
  label <- profile_label(profile, profiles)
  problems <- check_profile(profile, require_library = TRUE)
  if (length(problems)) {
    stop(paste(c(sprintf("%s has problems, so RAVE cannot start with it:", label), problems), collapse = "\n"),
         call. = FALSE)
  }
  # RAVE's pipelines are in R's data folder, and a profile may name its own
  # (paths/r_user_data), which Update RAVE fills: without them RAVE would
  # start with no module
  r_data <- tryCatch(unname(pkg_profile_env(profile)[["R_USER_DATA_DIR"]]), error = function(e) "")
  if (length(r_data) == 1L && !is.na(r_data) && nzchar(r_data) &&
      !dir.exists(file.path(r_data, "R", "raveio", "rave-pipelines"))) {
    stop(paste(
      sprintf("%s has no RAVE pipelines in its R data folder, %s, so RAVE cannot start with it.", label, r_data),
      "Choose it on the Profile page and run Update RAVE, which installs them."
    ), call. = FALSE)
  }
  if (restart && !identical(folder(profile), row$root)) {
    here <- profiles$label[vapply(profiles$path, function(path) identical(folder(path), row$root), NA)]
    if (length(here)) {
      stop(sprintf(
        "%s keeps its sessions in another folder, so it cannot start %s. These profiles keep them there: %s.",
        label, id, paste(here, collapse = ", ")
      ), call. = FALSE)
    }
    stop(sprintf("No profile keeps its sessions in %s, so %s cannot start.", row$root, id), call. = FALSE)
  }

  # Where it listens
  host <- command_option(options, "host")
  if (!nzchar(host) && restart) {
    host <- text(row$host)
    if (!nzchar(host)) {
      host <- state_field(owner_record, "Host")
    }
  }
  if (!nzchar(host)) {
    host <- "127.0.0.1"
  }
  port <- ""
  if ("port" %in% names(options)) {
    port <- options[["port"]]
  } else if (restart) {
    last <- suppressWarnings(as.integer(row$port))
    if (length(last) != 1L || is.na(last)) {
      last <- suppressWarnings(as.integer(state_field(owner_record, "Port")))
    }
    if (length(last) == 1L && !is.na(last) && last >= 1024L && last <= 65535L) {
      port <- as.character(last)
    }
  }
  port <- choose_session_port(port, host)

  words <- c("start", if (restart) c("--session", id), "--host", host, "--port", port, "--no-browser")
  fields <- c(Host = host, Port = as.character(port), Command = paste(c("rave", words), collapse = " "))
  if (restart) {
    fields <- c(fields, SessionId = id, SessionPath = row$path)
  }
  if (!is.null(comment)) {
    fields <- c(fields, FromComment = comment$folder, CommentModule = comment$module)
  }
  c(job_checked(character(), "RAVE session", fields, profile), list(job = owner, running = NULL))
}

# The view (job_view()) of session `row` (a row of session_list_all(), as a
# list) that runs: the view of its job `owner`, else of a record made from
# the row, with no Job. Its url is the recorded one, else the address of its
# host and port (session_url_for()). The record is read before the table of
# processes (job_status() says why).
session_running_view <- function(row, owner, paths) {
  text <- function(value) {
    value <- as.character(value)
    if (length(value) == 1L && !is.na(value)) value else ""
  }
  url <- text(row$url)
  if (!nzchar(url) && nzchar(text(row$port))) {
    url <- session_url_for(text(row$host), row$port)
  }
  if (nzchar(owner)) {
    record <- job_read(owner, paths)
  } else {
    record <- c(
      Type = "rave_session", SessionId = text(row$id), SessionPath = text(row$path), Host = text(row$host),
      Port = text(row$port), URL = url, Pid = text(row$pid)
    )
    record <- record[nzchar(record)]
  }
  view <- job_view(record, process_command_table(), paths)
  if (is.null(view$url) && nzchar(url)) {
    view$url <- url
  }
  view
}

# The last line a `rave --log <log>` command printed: the last line of `log`
# after its last "# command:" line that is not empty and not one of --log's
# own (bin/rave's run_logged(): "# command:", "# profile:", "# account:", "#
# build:", "# pid:", "# started:" and "# finished ..."); "" when there is
# none or the log cannot be read
log_last_output <- function(log) {
  lines <- if (file.exists(log)) {
    tryCatch(suppressWarnings(readLines(log, warn = FALSE)), error = function(e) character())
  } else {
    character()
  }
  started <- which(startsWith(lines, "# command: "))
  if (length(started)) {
    lines <- lines[-seq_len(max(started))]
  }
  lines <- trimws(lines[!grepl("^# ((profile|account|build|pid|started): |finished )", lines)])
  lines <- lines[nzchar(lines)]
  if (length(lines)) lines[[length(lines)]] else ""
}

# The fields of a session's record, server.dcf, in their order: the old
# launcher's (write_server_record()), then Job, the job that started it
session_record_fields <- c(
  "SessionId", "Status", "Pid", "Host", "Port", "URL", "Started", "Build", "RVersion", "Updated", "Profile",
  "Command", "SessionPath", "ExitStatus", "Finished", "Job"
)

# Writes the record of session `id`, Session-<id>/server.dcf, from `fields`
# (a named character vector or list; a value that is not one string is
# written empty): SessionId is `id`, and Finished is the time it is written
# unless Status is starting or running (a Finished given is not kept). The
# fields go in the order of session_record_fields, any other field before
# Job.
write_session_record <- function(paths, id, fields) {
  fields <- job_fields(fields)
  fields <- c(SessionId = id, fields[!names(fields) %in% c("SessionId", "Finished")])
  if (!state_field(fields, "Status") %in% c("starting", "running")) {
    fields[["Finished"]] <- iso_time()
  }
  known <- intersect(session_record_fields, names(fields))
  order <- c(setdiff(known, "Job"), setdiff(names(fields), session_record_fields), intersect("Job", names(fields)))
  write_state_dcf(file.path(session_log_dir(id, paths), "server.dcf"), fields[order])
}

# What the runner of rave_session job `job` does (job_runner_main()), from
# its `record` (job_read()); `script` is the `rave` to run, `build` the build
# folder whose BUILD and UPDATED give server.dcf's Build, RVersion and
# Updated. Returns TRUE once the session runs, FALSE otherwise. The steps (the
# old launcher's session_task_step()):
# 1. without SessionId (a new session): the runner makes the id
#    (session_new_id(), drawn again while <session root>/<id> is there), and
#    `rave start --new-session` makes the session in step 3, so that R starts
#    once. A session made from a comment (FromComment) needs its folder before
#    RAVE starts, for the comment's settings: `rave --log <job>/start.log
#    --profile=<p> session new` makes it, with
#    RAVE_SESSION_ID_FILE=<job>/session-id, waited for; the id is the file's
#    (new_session_id()). An exit status other than 0, or no id, fails the job:
#    "rave session new ended with exit status <n> and no session id". Then
#    the job gets SessionId, SessionPath (<session_root_for_profile(p)>/<id>)
#    and Command (with --session <id>, without --new-session: the command
#    that starts the session again).
#    With FromComment, `rave --log
#    <job>/start.log --profile=<p> comment apply --session-path=<SessionPath>
#    <FromComment>` then loads the comment's settings into the new session's
#    module, waited for; an exit status other than 0 fails the job: "the
#    settings of <comment id> could not be loaded into the new session: <the
#    last line it printed>" (log_last_output()), and takes FromComment and
#    CommentModule off the job: its session is an ordinary one from then on.
#    A restart of the job has its SessionId, so the settings are loaded once.
# 2. Session-<id>/ is made and its warnings.txt emptied; a server.dcf there
#    (a restart) gets this job as its Job at once, so that the session lists
#    with this job while it starts.
# 3. `rave --log Session-<id>/console.log --profile=<p> start --session <id>
#    --host <h> --port <n> --no-browser` is spawned, with --new-session after
#    `start` when the runner made the id in step 1 (that R makes the session
#    with ravedash::new_session(session_id = <id>), then opens it; a restart
#    of the job never has it), with RAVE_WARNING_FILE
#    and RAVE_SESSION_OWNER, the job's Owner: who started the session, the
#    name RAVE gives the comments made in it (inst/shell/launcher.R)
#    (job_spawn_rave()); the job gets SessionId, SessionPath, Host, Port, Pid,
#    Started and Log in one write.
# 4. Within `marker_wait` s the session marker must be on the command line of
#    Pid, or of a process below it (session_process_pid(): on Windows RAVE's R
#    is a process of its own, and becomes the job's Pid); then server.dcf says
#    starting.
# 5. Within `port_wait` s the port must answer HTTP at the probe host
#    (port_answers() at session_probe_host(), 1 s each), for a session that
#    `rave start` makes (--new-session) including the making; then server.dcf
#    says running with its URL (session_url_for()), the job gets URL, Message
#    ("<id> runs at <url>.", plus " Other computers on the network can open
#    it on port <n> of this computer." for 0.0.0.0) and Warnings
#    (session_warning_text()), and with Open yes the session opens in this
#    computer's browser (utils::browseURL()). With CommentModule (a session made
#    from a comment), the address the Message names and the browser opens is
#    that module's: <url>?module=<CommentModule>.
# Every `poll` s while it waits, the record is read first (a stop that was
# asked, StopRequested), then the process. A process that ends ("its process
# ended (exit status <n>)", that status also server.dcf's ExitStatus) or a
# wait that runs out ("its process did not start RAVE within <marker_wait>
# s", "port <n> did not answer within <port_wait> s") fails the job: the
# session's processes are stopped, server.dcf says failed (with ExitStatus,
# empty when not known, and Finished), and the job's Error is the reason,
# plus ". It warned: <warnings>" when warnings.txt has any. A stop asked
# before the spawn ends the runner with nothing spawned; one asked while it
# waits stops the session's processes and makes server.dcf say stopped.
# The processes are stopped with stop_session_processes() by the session id,
# which their command lines hold (`--session <id>`), so a stop reaches no
# other session; an error after the spawn stops them too, and server.dcf
# then says failed.
job_run_session <- function(job, record, script, paths = rave_paths(), build = rave_build_dir(script),
                            marker_wait = session_process_wait(), port_wait = 180, poll = 0.25) {
  field <- function(name) state_field(record, name)
  stop_asked <- function() nzchar(state_field(job_read(job, paths), "StopRequested"))
  if (stop_asked()) {
    return(invisible(FALSE))
  }
  dir <- job_dir(job, paths)
  profile <- field("Profile")
  host <- field("Host")
  if (!nzchar(host)) {
    host <- "127.0.0.1"
  }
  port <- suppressWarnings(as.integer(field("Port")))
  if (length(port) != 1L || is.na(port)) {
    stop("the job has no port to start its session on", call. = FALSE)
  }
  id <- field("SessionId")
  session_path <- field("SessionPath")
  command <- field("Command")
  exit_text <- function(status) {
    if (length(status) == 1L && !is.na(status)) as.character(status) else ""
  }

  # 1. A new session: its id. `rave start --new-session` makes the session
  # (step 3), but one made from a comment needs its folder first.
  make_session <- FALSE
  if (!nzchar(id)) {
    root <- as.character(session_root_for_profile(profile))
    start_log <- field("StartLog")
    if (!nzchar(start_log)) {
      start_log <- file.path(dir, "start.log")
    }
    from_comment <- field("FromComment")
    if (nzchar(from_comment)) {
      id_file <- file.path(dir, "session-id")
      unlink(id_file)
      made <- job_spawn_rave(script, c("session", "new"), start_log, profile,
                             env = c(RAVE_SESSION_ID_FILE = id_file))
      made$wait()
      status <- exit_text(made$get_exit_status())
      id <- new_session_id(id_file)
      unlink(id_file)
      if (!identical(status, "0") || is.na(id)) {
        job_update(job, c(Error = sprintf(
          "rave session new ended with exit status %s and no session id", if (nzchar(status)) status else "NA"
        )), paths)
        return(invisible(FALSE))
      }
    } else {
      for (attempt in 1:20) {
        id <- session_new_id()
        if (!file.exists(file.path(root, id))) {
          break
        }
      }
      make_session <- TRUE
    }
    session_path <- file.path(root, id)
    command <- paste("rave start --session", id, "--host", host, "--port", port, "--no-browser")
    job_update(job, c(SessionId = id, SessionPath = session_path, Command = command), paths)

    # A session made from a comment: the comment's settings, before RAVE starts
    if (nzchar(from_comment)) {
      loaded <- job_spawn_rave(
        script, c("comment", "apply", paste0("--session-path=", session_path), from_comment), start_log, profile
      )
      loaded$wait()
      status <- exit_text(loaded$get_exit_status())
      if (!identical(status, "0")) {
        why <- log_last_output(start_log)
        if (!nzchar(why)) {
          why <- sprintf("rave comment apply ended with exit status %s", if (nzchar(status)) status else "NA")
        }
        # The job keeps its session, and a later start of it (job_restart())
        # skips this step: without the two fields that start is an ordinary
        # session's, and never names the comment's module as if the settings
        # had been loaded.
        job_update(job, c(Error = sprintf(
          "the settings of %s could not be loaded into the new session: %s", basename(from_comment), why
        ), FromComment = "", CommentModule = ""), paths)
        return(invisible(FALSE))
      }
    }
  }
  if (!nzchar(session_path)) {
    session_path <- file.path(as.character(session_root_for_profile(profile)), id)
  }

  # 2. Its log folder, an empty warnings.txt, and this job in its record
  log_dir <- session_log_dir(id, paths)
  dir.create(log_dir, recursive = TRUE, showWarnings = FALSE)
  warnings <- file.path(log_dir, "warnings.txt")
  file.create(warnings, showWarnings = FALSE)
  server_path <- file.path(log_dir, "server.dcf")
  last <- read_state_dcf(server_path)
  if (length(last) && !identical(state_field(last, "Job"), job)) {
    last[["Job"]] <- job
    write_state_dcf(server_path, last)
  }
  if (stop_asked()) {
    return(invisible(FALSE))
  }

  # 3. `rave start`
  log <- file.path(log_dir, "console.log")
  words <- c("start", if (make_session) "--new-session", "--session", id, "--host", host, "--port", port,
             "--no-browser")
  process <- job_spawn_rave(script, words, log, profile,
                            env = c(RAVE_WARNING_FILE = warnings, RAVE_SESSION_OWNER = field("Owner")))
  pid <- process$get_pid()
  started <- iso_time()
  build_record <- read_build_record(build)
  server <- function(status, ...) {
    write_session_record(paths, id, c(
      Status = status, Pid = pid, Host = host, Port = port, ..., Started = started,
      Build = build_record[["BuildId"]], RVersion = build_record[["RVersion"]],
      Updated = build_record[["Updated"]], Profile = profile, Command = command, SessionPath = session_path,
      Job = job
    ))
  }
  settled <- FALSE
  on.exit(if (!settled) {
    tryCatch({
      stop_session_processes(pid, marker = id)
      server("failed", ExitStatus = "")
    }, error = function(e) NULL)
  }, add = TRUE)
  fail <- function(why, exit_status = "") {
    settled <<- TRUE
    stop_session_processes(pid, marker = id)
    server("failed", ExitStatus = exit_status)
    warned <- session_warning_text(warnings)
    job_update(job, c(Error = if (nzchar(warned)) paste0(why, ". It warned: ", warned) else why), paths)
    invisible(FALSE)
  }
  ended <- function() {
    status <- exit_text(process$get_exit_status())
    fail(sprintf("its process ended (exit status %s)", if (nzchar(status)) status else "NA"), status)
  }
  stopped <- function() {
    settled <<- TRUE
    stop_session_processes(pid, marker = id)
    server("stopped", ExitStatus = "")
    invisible(FALSE)
  }
  job_update(job, c(
    SessionId = id, SessionPath = session_path, Host = host, Port = port, Pid = pid, Started = started, Log = log
  ), paths)

  # 4. The session marker on its command line. From here on `pid`, which the
  # functions above read, is the process that has it.
  deadline <- Sys.time() + marker_wait
  repeat {
    if (stop_asked()) {
      return(stopped())
    }
    alive <- process$is_alive()
    session <- if (alive) session_process_pid(pid, session_marker_prefix) else NA_integer_
    if (!is.na(session)) {
      if (!identical(session, as.integer(pid))) {
        pid <- session
        job_update(job, c(Pid = pid), paths)
      }
      break
    }
    if (!alive) {
      return(ended())
    }
    if (Sys.time() > deadline) {
      return(fail(sprintf("its process did not start RAVE within %s s", format(marker_wait))))
    }
    Sys.sleep(poll)
  }
  server("starting")

  # 5. Its port answers
  probe <- session_probe_host(host)
  deadline <- Sys.time() + port_wait
  repeat {
    if (stop_asked()) {
      return(stopped())
    }
    alive <- process$is_alive()
    # `pid`: on Windows only the session's process is asked whether it listens
    if (alive && port_answers(port, host = probe, timeout = 1, pid = pid)) {
      break
    }
    if (!alive) {
      return(ended())
    }
    if (Sys.time() > deadline) {
      return(fail(sprintf("port %d did not answer within %s s", port, format(port_wait))))
    }
    Sys.sleep(poll)
  }
  url <- session_url_for(host, port)
  server("running", URL = url)
  settled <- TRUE
  # A session made from a comment opens at the comment's module
  shown <- url
  module <- field("CommentModule")
  if (nzchar(module)) {
    shown <- paste0(url, "?module=", utils::URLencode(module, reserved = TRUE))
  }
  where <- sprintf("%s runs at %s.", id, shown)
  if (identical(host, "0.0.0.0")) {
    where <- paste(where, sprintf("Other computers on the network can open it on port %d of this computer.", port))
  }
  job_update(job, c(URL = url, Message = where, Warnings = session_warning_text(warnings)), paths)
  if (identical(field("Open"), "yes")) {
    utils::browseURL(shown)
  }
  invisible(TRUE)
}
