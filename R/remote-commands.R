# The R side of `rave host ...` and `rave remote ...` of installer/macos
# (payload/bin/rave): the jobs, and the users and groups of the RAVE server,
# of this computer; and the users this account added on other RAVE servers,
# and their jobs there. bin/rave runs R with --no-init-file and calls
# host_command(args, root), with `--profile=<file>` among the arguments when
# the command was given one, or remote_command(args). The launcher's pages
# run the same commands, with RAVE_RESULT_FILE naming a file for what they
# did (write_command_result()), which the page shows. Internal; base R, and
# for `rave remote` openssl, curl and jsonlite (R/remote-http.R).
#
# Keep this contract stable, as the one of R/launcher-commands.R: an
# installed bin/rave calls ravemanager:::host_command(args, root) and
# ravemanager:::remote_command(args) with positional arguments, and
# `rave update` replaces ravemanager under it.

# `args` as list(words, options): "--name=value" is the option `name` (the
# value may hold "="), "--name" alone is "true", and anything else is a
# word, in order
command_args <- function(args) {
  args <- as.character(args)
  is_option <- startsWith(args, "--") & nchar(args) > 2L
  given <- args[is_option]
  options <- character()
  if (length(given)) {
    options <- ifelse(grepl("=", given, fixed = TRUE), sub("^[^=]*=", "", given), "true")
    names(options) <- sub("=.*$", "", substring(given, 3L))
  }
  list(words = args[!is_option], options = options)
}

# The option `name` of `options` (command_args()), or `default`
command_option <- function(options, name, default = "") {
  if (name %in% names(options)) options[[name]] else default
}

# Writes `fields` (a named character vector) as one DCF record to the file
# RAVE_RESULT_FILE names, for the launcher's page; FALSE, and nothing
# written, when it is not set
write_command_result <- function(fields) {
  path <- Sys.getenv("RAVE_RESULT_FILE", unset = "")
  if (!nzchar(path)) {
    return(FALSE)
  }
  write_state_dcf(path, fields)
  TRUE
}

# Runs `action(result)`, which gives the exit status (0 or 1), as the
# actions of `rave host` and `rave remote` run: what it prints goes to
# standard output as it comes, its messages to standard error, and an error
# ends it with "<label>: <why>" on standard error and status 1. With
# RAVE_RESULT_FILE set, the file gets Status ("ok" or "error"), Message (what
# it printed and its messages, joined by "; ") and the fields the action puts
# in `result$fields`.
command_run <- function(label, action) {
  result <- new.env(parent = emptyenv())
  messages <- character()
  output <- utils::capture.output(status <- withCallingHandlers(
    tryCatch(action(result), error = function(e) {
      message(sprintf("%s: %s", label, conditionMessage(e)))
      1L
    }),
    message = function(m) {
      messages <<- c(messages, sub("\n$", "", conditionMessage(m)))
    }
  ), split = TRUE)
  write_command_result(c(
    Status = if (identical(status, 0L)) "ok" else "error",
    Message = paste(c(output, messages), collapse = "; "),
    result$fields
  ))
  status
}

# What `rave host` takes, as a message (standard error)
host_usage <- function() {
  message(paste(c(
    "Usage: rave host <topic> <action> [--option=value ...] [arguments]",
    "  rave host user add [--group=<group>] [--address=<ip>] <name>",
    "  rave host user list",
    "  rave host user delete [--group=<group>] <name>",
    "  rave host group add --profile=<profile file> <group>",
    "  rave host group set --profile=<profile file> <group>",
    "  rave host group list",
    "  rave host group delete <group>",
    "  rave host job list",
    "  rave host job stop <job>... | --type=rave_session --session_id=<session> | --all"
  ), collapse = "\n"))
}

# `rave host <topic> <action> [--option=value ...] [arguments]` (`args`):
# runs the action and returns the exit status, 0 or 1. `root` is the
# installation's root (bin/rave's ROOT_DIR). What it prints goes to standard
# output, problems to standard error ("rave host <topic> <action>: <why>");
# with RAVE_RESULT_FILE set, its Status ("ok" or "error") and Message (the
# lines it printed, joined by "; ") are written there too, with what an
# action adds (user add: its key, which it then does not print).
# - user add [--group=<group>] [--address=<ip>] <name>: a user of the RAVE
#   server, bound to --address or the server's saved address, with a new
#   key; prints what to give the user (host_user_add()).
# - user list: one line per user, tab-separated: user, address, where they
#   connected from, when they were added.
# - user delete [--group=<group>] <name>: stops the user's running jobs,
#   then removes their key and the user; their jobs become this account's.
# - group add|set --profile=<profile file> <group>: a group, or a new
#   profile for one, which must be one the launcher lists.
# - group list: one line per group, tab-separated: group, profile ("(default)"
#   for "(no-group)" without one), number of users.
# - group delete <group>: refused while it has users, and for "(no-group)".
# - job list: one line per job, tab-separated: job, type, metadata, user,
#   address, status (jobs_session_info()).
# - job stop <job>... | --type=rave_session --session_id=<session> | --all:
#   stops jobs by id; the job of a session (one is made for a session
#   without one); or every running job of a remote user
#   (jobs_command_stop()).
host_command <- function(args, root, paths = launcher_paths(), wait = 10) {
  parsed <- command_args(args)
  words <- parsed$words
  options <- parsed$options
  topic <- if (length(words) >= 1) words[[1]] else ""
  action <- if (length(words) >= 2) words[[2]] else ""
  rest <- if (length(words) > 2) words[-(1:2)] else character()
  profile <- function() command_option(options, "profile", pkg_profile_path())
  command_run(sprintf("rave host %s %s", topic, action), function(result) {
    switch(
      paste(topic, action),
      "user add" = host_user_add(rest, options, paths, result),
      "user list" = host_user_list(rest, paths),
      "user delete" = host_user_delete(rest, options, paths, profile, wait),
      "group add" = host_group_change(rest, options, root, paths, add = TRUE),
      "group set" = host_group_change(rest, options, root, paths, add = FALSE),
      "group list" = host_group_list(rest, paths),
      "group delete" = host_group_delete(rest, paths),
      "job list" = host_job_list(rest, paths, profile()),
      "job stop" = host_job_stop(rest, options, paths, profile(), wait),
      {
        host_usage()
        1L
      }
    )
  })
}

# The address and port of the RAVE server, as the launcher saved them
# (ServerAddress, "" when none was chosen, and ServerPort)
host_server_address <- function(paths) {
  settings <- read_launcher_settings(paths$settings)
  list(address = unname(settings[["ServerAddress"]]), port = unname(settings[["ServerPort"]]))
}

# `rave host user add [--group=<group>] [--address=<ip>] <name>`: adds the
# user (remote_user_add()), bound to --address or the server's saved
# address, and prints what to give them: the user, the address and port,
# the key's fingerprint, the key, and the `rave remote ... user add` line to
# run on their computer. With RAVE_RESULT_FILE set (the launcher's page), the
# key and the line go to that file instead (`result`), so that launcher.log
# never has them; one line says what was added.
host_user_add <- function(words, options, paths, result) {
  if (length(words) != 1) {
    host_usage()
    return(1L)
  }
  name <- words[[1]]
  server <- host_server_address(paths)
  address <- command_option(options, "address", server$address)
  added <- remote_user_add(command_option(options, "group"), name, address, paths)
  line <- remote_user_line(address, server$port, added$user, added$key_text)
  if (nzchar(Sys.getenv("RAVE_RESULT_FILE", unset = ""))) {
    cat(sprintf("Added %s, bound to %s (fingerprint %s).\n", added$user, address, added$fingerprint))
    result$fields <- c(
      User = added$user, Address = address, Port = server$port, Fingerprint = added$fingerprint,
      Key = added$key_text, Line = line
    )
    return(0L)
  }
  cat(paste0(c(
    sprintf("Added %s, bound to %s.", added$user, address),
    paste("User:", added$user),
    paste("Address:", address),
    paste("Port:", server$port),
    paste("Fingerprint:", added$fingerprint),
    paste("Key:", added$key_text),
    "On the user's computer, run:",
    line
  ), "\n"), sep = "")
  0L
}

# The command the user `user` ("<group>:<name>") of the RAVE server at
# `address` and `port` runs on their computer to connect, with the key
# `key_text` the server made for them
remote_user_line <- function(address, port, user, key_text) {
  split <- remote_split_user(user)
  where <- if (grepl(":", address, fixed = TRUE)) sprintf("[%s]", address) else address
  paste(c(
    sprintf("rave remote --addr=%s:%s user add", where, port),
    if (!identical(split$group, remote_no_group)) paste0("--group=", split$group),
    paste0("--key=", key_text), split$name
  ), collapse = " ")
}

# `rave host user list`: one line per user, tab-separated: user, address,
# where they connected from ("" before their handshake), when they were
# added
host_user_list <- function(words, paths) {
  if (length(words)) {
    host_usage()
    return(1L)
  }
  users <- remote_users_read(paths)
  for (i in seq_len(nrow(users))) {
    cat(paste(users$User[[i]], users$Address[[i]], users$Client[[i]], users$Created[[i]], sep = "\t"), "\n", sep = "")
  }
  0L
}

# `rave host user delete [--group=<group>] <name>`: stops the user's jobs
# that run (jobs_command_stop(), with `profile()` for sessions without a
# record), then removes their key and the user; their jobs become this
# account's (remote_user_remove()). 1 when a session could not be stopped:
# the user is removed all the same, so that their key works no more.
host_user_delete <- function(words, options, paths, profile, wait) {
  if (length(words) != 1) {
    host_usage()
    return(1L)
  }
  user <- remote_user_id(command_option(options, "group"), words[[1]])
  status <- 0L
  removed <- remote_user_remove(user, paths, stop_jobs = function(jobs) {
    status <<- jobs_command_stop(jobs, paths, profile(), wait, running_only = TRUE)
  })
  if (!removed) {
    stop(sprintf("There is no user %s.", user), call. = FALSE)
  }
  cat(sprintf("Deleted %s: their key works no more, and their sessions stay here as yours.\n", user))
  status
}

# The profile a group's sessions start with, from --profile (`profile`): a
# file among the profiles the launcher lists (list_launcher_profiles(): the
# installer's folder under `root`, and the account's), with none of the
# problems `rave --profile` refuses a profile for. Stops with why otherwise.
host_group_profile <- function(profile, root, paths) {
  if (!nzchar(profile) || identical(profile, "true")) {
    stop("Give the group's profile with --profile=<profile file>.", call. = FALSE)
  }
  listed <- list_launcher_profiles(launcher_installer_profile(root = root), paths$profiles)
  if (!(normalizePath(profile, mustWork = FALSE) %in% normalizePath(listed$path, mustWork = FALSE))) {
    stop(sprintf("%s is not one of the launcher's profiles: put it in %s first.", profile, paths$profiles),
         call. = FALSE)
  }
  problems <- check_profile(profile, require_library = TRUE)
  if (length(problems)) {
    stop(paste(c(sprintf("%s has problems:", profile), paste("  -", problems)), collapse = "\n"), call. = FALSE)
  }
  profile
}

# `rave host group add --profile=<profile file> <group>` (`add`) and
# `rave host group set --profile=<profile file> <group>`
host_group_change <- function(words, options, root, paths, add) {
  if (length(words) != 1) {
    host_usage()
    return(1L)
  }
  group <- words[[1]]
  profile <- host_group_profile(command_option(options, "profile"), root, paths)
  if (add) {
    remote_group_add(group, profile, paths)
    cat(sprintf("Added group %s, whose sessions start with %s.\n", group, profile))
  } else {
    remote_group_set(group, profile, paths)
    cat(sprintf("Group %s now starts sessions with %s.\n", group, profile))
  }
  0L
}

# `rave host group list`: one line per group, "(no-group)" first,
# tab-separated: group, profile ("(default)": the launcher's default
# profile, for "(no-group)" without its own) and its number of users
host_group_list <- function(words, paths) {
  if (length(words)) {
    host_usage()
    return(1L)
  }
  groups <- remote_groups_read(paths)
  users <- remote_users_read(paths)
  for (group in unique(c(remote_no_group, groups$Group))) {
    profile <- groups$Profile[match(group, groups$Group)]
    if (is.na(profile) || !nzchar(profile)) {
      profile <- "(default)"
    }
    cat(paste(group, profile, sum(users$Group == group), sep = "\t"), "\n", sep = "")
  }
  0L
}

# `rave host group delete <group>` (remote_group_delete())
host_group_delete <- function(words, paths) {
  if (length(words) != 1) {
    host_usage()
    return(1L)
  }
  remote_group_delete(words[[1]], paths)
  cat(sprintf("Deleted group %s.\n", words[[1]]))
  0L
}

# `rave host job list`: one line per job of this account, tab-separated:
# job, type, metadata, user, address and status
host_job_list <- function(words, paths, profile) {
  if (length(words)) {
    host_usage()
    return(1L)
  }
  jobs <- jobs_read(paths)
  info <- jobs_session_info(jobs, paths, profile)
  for (problem in attr(info, "problems")) {
    message(problem)
  }
  for (i in seq_len(nrow(jobs))) {
    cat(paste(
      jobs$Job[[i]], jobs$Type[[i]], jobs$Meta[[i]], jobs$User[[i]], jobs$Address[[i]], info$status[[i]],
      sep = "\t"
    ), "\n", sep = "")
  }
  0L
}

# `rave host job stop <job>... | --type=rave_session --session_id=<session> |
# --all`
host_job_stop <- function(words, options, paths, profile, wait) {
  all <- identical(command_option(options, "all"), "true")
  session <- command_option(options, "session_id")
  type <- command_option(options, "type")
  ways <- (length(words) > 0) + nzchar(session) + all
  if (ways != 1 || (nzchar(type) && !nzchar(session))) {
    host_usage()
    return(1L)
  }
  if (nzchar(session)) {
    if (nzchar(type) && !identical(type, "rave_session")) {
      message(sprintf("rave host job stop: %s is not a job type this version knows", type))
      return(1L)
    }
    job <- jobs_for_session(jobs_read(paths), session)
    if (is.na(job)) {
      known <- grepl(session_id_pattern, session) && (
        dir.exists(session_log_dir(session, paths)) ||
          session %in% list_launcher_sessions(profile, paths, marker = session_marker_prefix)$id
      )
      if (!known) {
        message("rave host job stop: no session ", session)
        return(1L)
      }
      job <- jobs_add("rave_session", meta = session, paths = paths)
    }
    words <- job
  }
  jobs_command_stop(words, paths, profile, wait, all = all)
}

# ---- rave remote ----

# What `rave remote` takes, as a message (standard error)
remote_usage <- function() {
  message(paste(c(
    "Usage: rave remote --addr=<ip>[:<port>] <topic> <action> [--option=value ...] [arguments]",
    "  rave remote --addr=<ip>[:<port>] user add [--group=<group>] --key=<key> <name>",
    "  rave remote [--addr=<ip>[:<port>]] user list [--group=<group> --user=<name>]",
    "  rave remote --addr=<ip>[:<port>] user delete [--group=<group>] [--local] <name>",
    "  rave remote --addr=<ip>[:<port>] job list [--group=<group>] --user=<name>",
    "  rave remote --addr=<ip>[:<port>] job run [--group=<group>] --user=<name> [--port=<n>] [--no-wait] [<job>]",
    "  rave remote --addr=<ip>[:<port>] job stop [--group=<group>] --user=<name> <job> | --type=rave_session --session_id=<session>",
    "The port of --addr defaults to the one saved for the user, else 17282."
  ), collapse = "\n"))
}

# `rave remote --addr=<ip>[:<port>] <topic> <action> [--option=value ...]
# [arguments]` (`args`): runs the action on the RAVE server at --addr as a
# user this account added there, and returns the exit status, 0 or 1, as
# host_command() does (command_run()). A reply changes something here only
# when it is signed by the server; one that is not is an error, shown marked
# "unverified" when it is a refusal.
# - user add [--group=<group>] --key=<key> <name>: the handshake with the key
#   the server user gave; saves the user and its keys here.
# - user list [--group=<group> --user=<name>]: the users saved here (with
#   --addr, of that server; with --user, that one, whose state goes to the
#   result file as State), each checked with GET /me: one line each,
#   tab-separated: address, user, profile, server name, when it was added,
#   and "ok" or why not.
# - user delete [--group=<group>] [--local] <name>: the server removes the
#   user (DELETE /me), which stops their running jobs there; then it is
#   forgotten here. When the server does not confirm, nothing changes,
#   unless --local forgets it here all the same.
# - job list [--group=<group>] --user=<name>: the jobs the user sees, one
#   line each, tab-separated: job, type, metadata, user, address, status, URL.
# - job run [--group=<group>] --user=<name> [--type=rave_session]
#   [--port=<n>] [--no-wait] [<job>]: a new job, or the session of <job>
#   again; prints the job, then (not with --no-wait) waits up to `wait`
#   seconds for its session and prints its URL.
# - job stop [--group=<group>] --user=<name> <job> | --type=rave_session
#   --session_id=<session>: stops a job of the user.
remote_command <- function(args, paths = launcher_paths(), wait = 200) {
  parsed <- command_args(args)
  words <- parsed$words
  options <- parsed$options
  topic <- if (length(words) >= 1) words[[1]] else ""
  action <- if (length(words) >= 2) words[[2]] else ""
  rest <- if (length(words) > 2) words[-(1:2)] else character()
  command_run(sprintf("rave remote %s %s", topic, action), function(result) {
    switch(
      paste(topic, action),
      "user add" = remote_cli_user_add(rest, options, paths, result),
      "user list" = remote_cli_user_list(rest, options, paths, result),
      "user delete" = remote_cli_user_delete(rest, options, paths),
      "job list" = remote_cli_job_list(rest, options, paths),
      "job run" = remote_cli_job_run(rest, options, paths, result, wait),
      "job stop" = remote_cli_job_stop(rest, options, paths),
      {
        remote_usage()
        1L
      }
    )
  })
}

# Whether option `name` of `options` has a value, not left out or given
# alone ("true")
command_given <- function(options, name) {
  value <- command_option(options, name)
  nzchar(value) && !identical(value, "true")
}

# The RAVE server's address from --addr (remote_parse_addr()); stops when it
# is not given
remote_option_addr <- function(options) {
  if (!command_given(options, "addr")) {
    stop("Give the RAVE server's address with --addr=<ip>[:<port>].", call. = FALSE)
  }
  remote_parse_addr(command_option(options, "addr"))
}

# The user a job action is for, "<group>:<name>", from --user and --group;
# stops without --user
remote_option_user <- function(options) {
  if (!command_given(options, "user")) {
    stop("Give the user with --user=<name> (and --group=<group> for a user of a group).", call. = FALSE)
  }
  remote_user_id(command_option(options, "group"), command_option(options, "user"))
}

# A job id as a command takes it: letters, digits, dots, dashes and
# underscores, as the server makes them. Stops otherwise.
remote_job_word <- function(job) {
  if (!grepl("^[A-Za-z0-9._-]{1,128}$", job)) {
    stop(sprintf("%s is not a job id.", job), call. = FALSE)
  }
  job
}

# User `user` of the RAVE server at `addr`, saved here (remote_saved_user());
# stops when it is not, or when its keys are not kept here any more
remote_command_user <- function(addr, user, paths) {
  saved <- remote_saved_user(addr$ip, user, addr$port, paths)
  if (is.null(saved)) {
    stop(sprintf(
      "There is no user %s of the RAVE server at %s saved here: add it first (rave remote --addr=%s user add ...).",
      user, addr$ip, addr$ip
    ), call. = FALSE)
  }
  if (is.null(saved$conn)) {
    stop(sprintf(
      "The keys of %s of the RAVE server at %s are not kept here any more: add the user again with a new key from the server user.",
      user, addr$ip
    ), call. = FALSE)
  }
  saved
}

# A request of the saved user `saved` (remote_command_user()): its reply,
# when it is a success the server signed; else stops with why. The port is
# saved when it succeeded on another one than the user's.
remote_command_request <- function(saved, method, path, body = NULL, paths) {
  reply <- remote_request(method, saved$addr, path, body, saved$conn)
  if (!is.null(reply$error)) {
    stop(reply$error, call. = FALSE)
  }
  if (!identical(as.character(saved$addr$port), saved$row$Port)) {
    remote_connection_update(saved$addr$ip, saved$conn$user, list(Port = saved$addr$port), paths)
  }
  reply
}

# The Profile and ServerName of a reply of the handshake or GET /me
remote_me_fields <- function(body) {
  c(Profile = remote_text(body$user$profile), ServerName = remote_text(body$server$name))
}

# `rave remote --addr=<ip>[:<port>] user add [--group=<group>] --key=<key>
# <name>`: the handshake (POST /handshake, signed with K_pair from a key pair
# made here and the key the server user gave), then the user and its keys
# are saved here (remote_connection_save()), in place of one saved before.
remote_cli_user_add <- function(words, options, paths, result) {
  if (length(words) != 1) {
    remote_usage()
    return(1L)
  }
  addr <- remote_option_addr(options)
  group <- command_option(options, "group")
  name <- words[[1]]
  for (problem in list(remote_name_problem(name, "user"), if (nzchar(group)) remote_name_problem(group, "group"))) {
    if (!is.null(problem)) {
      stop(problem, call. = FALSE)
    }
  }
  if (!command_given(options, "key")) {
    stop("Give the key the server user gave with --key=<key>.", call. = FALSE)
  }
  user_public <- remote_parse_key(command_option(options, "key"))
  user <- remote_user_id(group, name)
  if (is.na(addr$port)) {
    addr$port <- remote_default_port
  }
  pair <- remote_keygen()
  public <- remote_b64(pair$public)
  shared <- remote_shared(pair$private, user_public)
  reply <- remote_request(
    "POST", addr, "/api/v1/handshake",
    conn = list(user = user, key = remote_pair_key(shared, addr$ip, user, public), public = public), pair = TRUE
  )
  if (!is.null(reply$error)) {
    stop(reply$error, call. = FALSE)
  }
  me <- remote_me_fields(reply$body)
  fingerprint <- remote_fingerprint(user_public)
  remote_connection_save(
    addr, user, c(me, Fingerprint = fingerprint, Connected = iso_time()),
    remote_connection_secret(user_public, pair$private), paths
  )
  cat(sprintf(
    "Added %s of the RAVE server %s at %s (fingerprint %s); its sessions start with the profile %s.\n",
    user, me[["ServerName"]], remote_where(addr), fingerprint, me[["Profile"]]
  ))
  result$fields <- c(
    User = user, Address = addr$ip, Port = as.character(addr$port), Fingerprint = fingerprint, me
  )
  0L
}

# `rave remote [--addr=<ip>[:<port>]] user list [--group=<group>
# --user=<name>]`: each user saved here (with --addr, those of that server;
# with --user, that one, whose User and State go to the result file),
# checked with GET /me; a verified reply brings its profile and server name
# up to date
remote_cli_user_list <- function(words, options, paths, result) {
  if (length(words)) {
    remote_usage()
    return(1L)
  }
  addr <- if ("addr" %in% names(options)) remote_option_addr(options)
  saved <- remote_connections_read(paths)
  if (!is.null(addr)) {
    saved <- saved[saved$Address == addr$ip, , drop = FALSE]
  }
  one_user <- NULL
  if (command_given(options, "user")) {
    one_user <- remote_option_user(options)
    saved <- saved[paste0(saved$Group, ":", saved$Name) == one_user, , drop = FALSE]
    if (!nrow(saved)) {
      stop(sprintf(
        "There is no user %s of the RAVE server at %s saved here.", one_user, if (is.null(addr)) "any address" else addr$ip
      ), call. = FALSE)
    }
  }
  for (i in seq_len(nrow(saved))) {
    row <- as.list(saved[i, , drop = FALSE])
    user <- paste0(row$Group, ":", row$Name)
    one <- remote_saved_user(row$Address, user, if (is.null(addr)) NA_integer_ else addr$port, paths)
    state <- "Its keys are not kept here any more: add the user again."
    if (!is.null(one$conn)) {
      reply <- remote_request("GET", one$addr, "/api/v1/me", conn = one$conn)
      state <- reply$error
      if (is.null(state)) {
        me <- remote_me_fields(reply$body)
        remote_connection_update(row$Address, user, c(as.list(me), Port = one$addr$port), paths)
        row$Profile <- me[["Profile"]]
        row$ServerName <- me[["ServerName"]]
        state <- "ok"
      }
    }
    cat(paste(remote_where(one$addr), user, row$Profile, row$ServerName, row$Connected, state, sep = "\t"), "\n", sep = "")
    if (identical(user, one_user)) {
      result$fields <- c(User = user, State = state)
    }
  }
  0L
}

# `rave remote --addr=<ip>[:<port>] user delete [--group=<group>] [--local]
# <name>`: DELETE /me, then the user is forgotten here. Without a verified
# reply, nothing changes, unless --local forgets the user here all the same.
remote_cli_user_delete <- function(words, options, paths) {
  if (length(words) != 1) {
    remote_usage()
    return(1L)
  }
  addr <- remote_option_addr(options)
  user <- remote_user_id(command_option(options, "group"), words[[1]])
  saved <- remote_saved_user(addr$ip, user, addr$port, paths)
  if (is.null(saved)) {
    stop(sprintf("There is no user %s of the RAVE server at %s saved here.", user, addr$ip), call. = FALSE)
  }
  where <- remote_where(saved$addr)
  reply <- if (is.null(saved$conn)) {
    list(error = "its keys are not kept here any more")
  } else {
    remote_request("DELETE", saved$addr, "/api/v1/me", conn = saved$conn)
  }
  if (!is.null(reply$error)) {
    if (!identical(command_option(options, "local"), "true")) {
      stop(sprintf("%s Nothing changed here: to forget %s here all the same, add --local.", reply$error, user), call. = FALSE)
    }
    remote_connection_forget(addr$ip, user, paths)
    cat(sprintf(
      "Forgot %s of the RAVE server at %s here. The server did not confirm (%s): ask its user to delete %s there.\n",
      user, where, reply$error, user
    ))
    return(0L)
  }
  remote_connection_forget(addr$ip, user, paths)
  stopping <- vapply(reply$body$stopping, remote_text, "")
  cat(sprintf(
    "Deleted %s on the RAVE server at %s and here%s.\n", user, where,
    if (length(stopping)) paste0("; it stops ", paste(stopping, collapse = ", ")) else ""
  ))
  0L
}

# A job of a reply of GET /jobs as the fields of a line: job, type, metadata,
# user, address ("<host>:<port>" while known), status, URL
remote_job_fields <- function(job) {
  host <- remote_text(job$host)
  port <- if (is.numeric(job$port) && length(job$port) == 1) as.integer(job$port) else NA_integer_
  c(
    remote_text(job$id), remote_text(job$type), remote_text(job$meta), remote_text(job$owner$user),
    if (nzchar(host) && !is.na(port)) remote_where(list(ip = host, port = port)) else "",
    remote_text(job$status), remote_text(job$url)
  )
}

# `rave remote --addr=<ip>[:<port>] job list [--group=<group>] --user=<name>`
remote_cli_job_list <- function(words, options, paths) {
  if (length(words)) {
    remote_usage()
    return(1L)
  }
  saved <- remote_command_user(remote_option_addr(options), remote_option_user(options), paths)
  reply <- remote_command_request(saved, "GET", "/api/v1/jobs", paths = paths)
  for (job in reply$body$jobs) {
    cat(paste(remote_job_fields(job), collapse = "\t"), "\n", sep = "")
  }
  0L
}

# `rave remote --addr=<ip>[:<port>] job run [--group=<group>] --user=<name>
# [--type=rave_session] [--port=<n>] [--no-wait] [<job>]`: POST /jobs, or
# POST /jobs/<job>/start; prints the job, then waits up to `wait` seconds,
# asking GET /jobs each second, until its session runs, and prints its URL.
# The result file gets Job, and URL.
remote_cli_job_run <- function(words, options, paths, result, wait) {
  if (length(words) > 1) {
    remote_usage()
    return(1L)
  }
  saved <- remote_command_user(remote_option_addr(options), remote_option_user(options), paths)
  type <- command_option(options, "type", "rave_session")
  if (!identical(type, "rave_session")) {
    stop(sprintf("%s is not a job type a RAVE server runs: it runs rave_session.", type), call. = FALSE)
  }
  port <- NULL
  if ("port" %in% names(options)) {
    text <- command_option(options, "port")
    if (!grepl("^[0-9]{4,5}$", text) || as.integer(text) < 1024L || as.integer(text) > 65535L) {
      stop("--port takes a number from 1024 to 65535.", call. = FALSE)
    }
    port <- as.integer(text)
  }
  reply <- if (length(words)) {
    remote_command_request(
      saved, "POST", sprintf("/api/v1/jobs/%s/start", remote_job_word(words[[1]])), list(port = port), paths
    )
  } else {
    remote_command_request(saved, "POST", "/api/v1/jobs", list(type = type, port = port), paths)
  }
  job <- remote_text(reply$body$job$id)
  if (!nzchar(job)) {
    stop(sprintf("The reply of the RAVE server at %s names no job.", remote_where(saved$addr)), call. = FALSE)
  }
  cat(job, "\n", sep = "")
  utils::flush.console()
  result$fields <- c(Job = job)
  if (identical(command_option(options, "no-wait"), "true")) {
    return(0L)
  }
  deadline <- Sys.time() + wait
  repeat {
    Sys.sleep(1)
    listed <- remote_command_request(saved, "GET", "/api/v1/jobs", paths = paths)$body$jobs
    now <- Filter(function(x) identical(remote_text(x$id), job), listed)
    if (!length(now)) {
      stop(sprintf("%s is not on the RAVE server any more.", job), call. = FALSE)
    }
    now <- now[[1]]
    status <- remote_text(now$status)
    url <- remote_text(now$url)
    if (identical(status, "running") && nzchar(url)) {
      cat(url, "\n", sep = "")
      result$fields <- c(Job = job, URL = url)
      return(0L)
    }
    if (status %in% c("failed", "stopped")) {
      why <- remote_text(now$error)
      stop(sprintf("%s did not start%s", job, if (nzchar(why)) paste0(": ", why) else "."), call. = FALSE)
    }
    if (Sys.time() >= deadline) {
      stop(sprintf(
        "%s did not start within %d s; it may still: see rave remote --addr=%s job list --user=<name>.",
        job, as.integer(wait), remote_where(saved$addr)
      ), call. = FALSE)
    }
  }
}

# `rave remote --addr=<ip>[:<port>] job stop [--group=<group>] --user=<name>
# <job> | --type=rave_session --session_id=<session>`: POST
# /jobs/<job>/stop, the job of the session found with GET /jobs
remote_cli_job_stop <- function(words, options, paths) {
  by_session <- command_given(options, "session_id")
  if (by_session == (length(words) == 1) || length(words) > 1 ||
      (by_session && !identical(command_option(options, "type", "rave_session"), "rave_session"))) {
    remote_usage()
    return(1L)
  }
  saved <- remote_command_user(remote_option_addr(options), remote_option_user(options), paths)
  if (by_session) {
    session <- command_option(options, "session_id")
    listed <- remote_command_request(saved, "GET", "/api/v1/jobs", paths = paths)$body$jobs
    hit <- Filter(function(x) identical(remote_text(x$type), "rave_session") && identical(remote_text(x$meta), session), listed)
    if (!length(hit)) {
      stop(sprintf(
        "%s sees no job of session %s on the RAVE server at %s.", saved$conn$user, session, remote_where(saved$addr)
      ), call. = FALSE)
    }
    job <- remote_text(hit[[1]]$id)
  } else {
    job <- words[[1]]
  }
  remote_command_request(saved, "POST", sprintf("/api/v1/jobs/%s/stop", remote_job_word(job)), paths = paths)
  cat(sprintf("%s is stopping.\n", job))
  0L
}
