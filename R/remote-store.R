# The launcher's tables of many records: jobs.dcf (R/jobs.R) and, in the
# remote folder, the RAVE server's users and groups and the users this
# computer keeps for other servers (connections). Each is a DCF file with a
# blank line between records, rewritten whole and atomically. The pages, the
# RAVE server and the commands in Terminal all change them, so every
# read-modify-write holds the table's lock: a folder `<table>.lock`, made with
# dir.create(), which only one program at a time can do. Internal; base R.

# The group of a user added without one. Its users see only their own jobs.
remote_no_group <- "(no-group)"

# The columns of each table in the remote folder
remote_tables <- list(
  users = c("User", "Group", "Name", "Address", "Fingerprint", "Created", "ClientKey", "Client", "Connected"),
  groups = c("Group", "Profile"),
  connections = c("Address", "Port", "Group", "Name", "Profile", "ServerName", "Fingerprint", "Connected")
)

# Where a table of the remote folder lives: <remote>/<name>.dcf
remote_table_path <- function(paths, name) {
  file_path(paths$remote, paste0(name, ".dcf"))
}

# A table with `columns` and no rows, every column character
empty_records <- function(columns) {
  as.data.frame(
    matrix(character(), ncol = length(columns), dimnames = list(NULL, columns)),
    stringsAsFactors = FALSE
  )
}

# The records of `path` as a data.frame with exactly `columns`, all character
# (a field a record lacks is ""), in the file's order; no rows when the file
# is missing, empty or unreadable. Lines starting with `#` are comments.
read_records <- function(path, columns) {
  out <- empty_records(columns)
  if (!file.exists(path) || dir.exists(path)) {
    return(out)
  }
  lines <- readLines(path, warn = FALSE)
  lines <- lines[!startsWith(lines, "#")]
  if (!any(nzchar(trimws(lines)))) {
    return(out)
  }
  con <- textConnection(lines)
  on.exit(close(con), add = TRUE)
  records <- tryCatch(read.dcf(con, keep.white = columns), error = function(e) NULL)
  if (is.null(records) || !nrow(records)) {
    return(out)
  }
  table <- lapply(columns, function(column) {
    value <- if (column %in% colnames(records)) unname(records[, column]) else rep("", nrow(records))
    value[is.na(value)] <- ""
    value
  })
  names(table) <- columns
  data.frame(table, stringsAsFactors = FALSE, check.names = FALSE)
}

# Rewrites `path` (atomically, making its folder) with the records of
# `table`, a data.frame; NA is written as "". A table with no rows writes an
# empty file.
write_records <- function(path, table) {
  lines <- character()
  if (nrow(table)) {
    values <- vapply(table, function(value) {
      value <- as.character(value)
      value[is.na(value)] <- ""
      value
    }, character(nrow(table)))
    values <- matrix(values, nrow = nrow(table), dimnames = list(NULL, names(table)))
    con <- textConnection("lines", "w", local = TRUE)
    write.dcf(values, con, width = 10000, keep.white = names(table))
    close(con)
  }
  write_lines_atomic(path, lines)
}

# `table` with one more record. `fields` is a named list or character vector;
# a column it does not name is "".
add_record <- function(table, fields) {
  row <- lapply(names(table), function(column) {
    value <- if (column %in% names(fields)) as.character(fields[[column]]) else ""
    if (length(value) != 1 || is.na(value)) "" else value
  })
  names(row) <- names(table)
  rbind(table, data.frame(row, stringsAsFactors = FALSE, check.names = FALSE))
}

# The locks this R holds now, by lock folder
records_locks_held <- new.env(parent = emptyenv())

# Evaluates `expr` while holding the lock of the table at `path`: the folder
# `<path>.lock`. Waits for another program's lock in steps of 0.05 s, and
# stops after `wait` seconds with "<path> is locked by another program". A
# lock older than 60 s belongs to a program that ended while holding it, and
# is taken over. Taking a lock this R holds already stops at once: a change
# nested in another change of the same table would lose one of them.
with_records_lock <- function(path, expr, wait = 10) {
  lock <- paste0(path, ".lock")
  if (isTRUE(records_locks_held[[lock]])) {
    stop(sprintf(
      "This program already holds the lock of %s: a change of a table cannot be made inside another change of it.",
      path
    ), call. = FALSE)
  }
  dir.create(dirname(path), recursive = TRUE, showWarnings = FALSE)
  deadline <- Sys.time() + wait
  repeat {
    if (dir.create(lock, showWarnings = FALSE)) {
      break
    }
    age <- as.numeric(difftime(Sys.time(), file.mtime(lock), units = "secs"))
    if (!is.na(age) && age > 60) {
      unlink(lock, recursive = TRUE)
      if (dir.create(lock, showWarnings = FALSE)) {
        break
      }
    }
    if (Sys.time() >= deadline) {
      stop(sprintf("%s is locked by another program; try again in a moment.", path), call. = FALSE)
    }
    Sys.sleep(0.05)
  }
  records_locks_held[[lock]] <- TRUE
  on.exit({
    rm(list = lock, envir = records_locks_held)
    unlink(lock, recursive = TRUE)
  }, add = TRUE)
  expr
}

# Reads the table at `path` (read_records()), changes it with `fn` (a function
# of the table that gives the new one) and writes the result, all under the
# table's lock. Gives the new table. When `fn` stops, nothing is written.
update_records <- function(path, columns, fn) {
  with_records_lock(path, {
    table <- fn(read_records(path, columns))
    write_records(path, table)
    table
  })
}

# NULL when `x` may be a user's or a group's name (`what`: "user" or
# "group"), else the reason it may not: 1 to 64 letters, digits, dots, dashes
# and underscores, starting with a letter or a digit. "(no-group)" is a group.
remote_name_problem <- function(x, what = c("user", "group")) {
  what <- match.arg(what)
  one <- is.character(x) && length(x) == 1 && !is.na(x)
  if (one && (grepl("^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$", x, perl = TRUE) ||
              (what == "group" && identical(x, remote_no_group)))) {
    return(NULL)
  }
  sprintf(
    "%s is not a valid %s name: use 1 to 64 letters, digits, dots, dashes and underscores, starting with a letter or a digit.",
    if (one) sprintf("\"%s\"", x) else "That", what
  )
}

# A user as the server and its clients name it: "<group>:<name>". No group
# (NULL or "") is "(no-group)".
remote_user_id <- function(group, name) {
  if (!length(group) || is.na(group[[1]]) || !nzchar(group[[1]])) {
    group <- remote_no_group
  }
  paste0(group, ":", name)
}

# The group and the name of a user "<group>:<name>", as a list; text without
# a colon is a name in "(no-group)"
remote_split_user <- function(text) {
  text <- as.character(text)
  at <- regexpr(":", text, fixed = TRUE)
  if (at < 1) {
    return(list(group = remote_no_group, name = text))
  }
  list(group = substr(text, 1L, at - 1L), name = substring(text, at + 1L))
}

# ---- users and groups of the RAVE server ----

# The secret service of the private half of each user key the server made
# (account "<group>:<name>", value "1;<base64 of its DER>")
remote_user_key_service <- "RAVE host user key"

# The users of the RAVE server (users.dcf) and its groups (groups.dcf), as
# read_records() gives them
remote_users_read <- function(paths = launcher_paths()) {
  read_records(remote_table_path(paths, "users"), remote_tables$users)
}

remote_groups_read <- function(paths = launcher_paths()) {
  read_records(remote_table_path(paths, "groups"), remote_tables$groups)
}

# Adds the user `name` of `group` ("" is "(no-group)"), bound to `address`,
# the server's address the user reaches it at, with a new key pair: the
# private half is kept as a secret (remote_user_key_service), the public half
# is the key to give the user. Returns list(user, key_text, fingerprint).
# Stops when a name is not valid, the group is not there ("(no-group)"
# always is), the user is there already, or there is no address; then
# nothing is kept.
remote_user_add <- function(group, name, address, paths = launcher_paths(), now = Sys.time()) {
  if (!length(group) || is.na(group[[1]]) || !nzchar(group[[1]])) {
    group <- remote_no_group
  }
  problem <- remote_name_problem(name, "user")
  if (is.null(problem)) {
    problem <- remote_name_problem(group, "group")
  }
  if (!is.null(problem)) {
    stop(problem, call. = FALSE)
  }
  if (!is.character(address) || length(address) != 1 || is.na(address) || !nzchar(address)) {
    stop("The RAVE server has no address to bind the user to: choose one on the Remote Connection page, ",
         "or give --address.", call. = FALSE)
  }
  if (!identical(group, remote_no_group) && !(group %in% remote_groups_read(paths)$Group)) {
    stop(sprintf("There is no group %s: add it first (rave host group add --profile=<profile> %s).", group, group),
         call. = FALSE)
  }
  user <- remote_user_id(group, name)
  key <- remote_keygen()
  fingerprint <- remote_fingerprint(key$public)
  update_records(remote_table_path(paths, "users"), remote_tables$users, function(table) {
    if (user %in% table$User) {
      stop(sprintf("%s exists already.", user), call. = FALSE)
    }
    # Under the lock of users.dcf, so that two adds of one user cannot both
    # keep a key; nothing is written when this fails
    secret_set(remote_user_key_service, user, paste0("1;", remote_private_text(key$private)), paths = paths)
    add_record(table, list(
      User = user, Group = group, Name = name, Address = address, Fingerprint = fingerprint,
      Created = iso_time(now)
    ))
  })
  list(user = user, key_text = remote_key_text(key$public), fingerprint = fingerprint)
}

# The key the server made for user `user` ("<group>:<name>"), as the text to
# give them (remote_key_text()), from the private half it keeps; NULL when
# it keeps none
remote_user_key_text <- function(user, paths = launcher_paths()) {
  secret <- secret_get(remote_user_key_service, user, paths = paths)
  if (!is.character(secret) || length(secret) != 1 || !startsWith(secret, "1;")) {
    return(NULL)
  }
  tryCatch(remote_key_text(remote_public_raw(remote_read_private(substring(secret, 3L)))), error = function(e) NULL)
}

# Removes user `user` ("<group>:<name>"). `stop_jobs(jobs)` is called first
# with the ids of the user's jobs, to stop those that run (the launcher asks
# its supervisor; `rave host user delete` stops them itself); then their key
# and their record go, and their jobs become this Mac's user's (User and
# Address emptied; Client stays). FALSE when there is no such user.
remote_user_remove <- function(user, paths = launcher_paths(), stop_jobs = NULL) {
  if (!(user %in% remote_users_read(paths)$User)) {
    return(FALSE)
  }
  jobs <- jobs_read(paths)
  theirs <- jobs$Job[jobs$User == user]
  if (is.function(stop_jobs) && length(theirs)) {
    stop_jobs(theirs)
  }
  update_records(remote_table_path(paths, "users"), remote_tables$users, function(table) {
    table[table$User != user, , drop = FALSE]
  })
  secret_delete(remote_user_key_service, user, paths = paths)
  update_records(paths$jobs, jobs_columns, function(table) {
    hit <- table$User == user
    table$User[hit] <- ""
    table$Address[hit] <- ""
    table
  })
  TRUE
}

# The profile a group's users start RAVE with: its row's in groups.dcf, else
# `default` (the launcher's default profile, for "(no-group)" until it has a
# row)
remote_group_profile <- function(group, paths = launcher_paths(), default = "") {
  groups <- remote_groups_read(paths)
  hit <- match(group, groups$Group)
  if (is.na(hit) || !nzchar(groups$Profile[[hit]])) default else groups$Profile[[hit]]
}

# Adds group `group` whose users' sessions start with `profile` (a profile
# file, checked by the caller). Stops when the name is not valid, for
# "(no-group)" (always there: remote_group_set() gives it a profile), and
# when the group is there already.
remote_group_add <- function(group, profile, paths = launcher_paths()) {
  problem <- remote_name_problem(group, "group")
  if (!is.null(problem)) {
    stop(problem, call. = FALSE)
  }
  if (identical(group, remote_no_group)) {
    stop(sprintf("%s is always there: change its profile with rave host group set.", remote_no_group), call. = FALSE)
  }
  update_records(remote_table_path(paths, "groups"), remote_tables$groups, function(table) {
    if (group %in% table$Group) {
      stop(sprintf("Group %s exists already: change its profile with rave host group set.", group), call. = FALSE)
    }
    add_record(table, list(Group = group, Profile = profile))
  })
  invisible(group)
}

# Changes the profile of group `group` to `profile`; "(no-group)" gets a row
# the first time. Stops when there is no such group.
remote_group_set <- function(group, profile, paths = launcher_paths()) {
  update_records(remote_table_path(paths, "groups"), remote_tables$groups, function(table) {
    hit <- table$Group == group
    if (!any(hit)) {
      if (!identical(group, remote_no_group)) {
        stop(sprintf("There is no group %s.", group), call. = FALSE)
      }
      return(add_record(table, list(Group = group, Profile = profile)))
    }
    table$Profile[hit] <- profile
    table
  })
  invisible(group)
}

# Deletes group `group`. Stops for "(no-group)", for a group that is not
# there, and while the group has users.
remote_group_delete <- function(group, paths = launcher_paths()) {
  if (identical(group, remote_no_group)) {
    stop(sprintf("%s cannot be deleted.", remote_no_group), call. = FALSE)
  }
  update_records(remote_table_path(paths, "groups"), remote_tables$groups, function(table) {
    if (!(group %in% table$Group)) {
      stop(sprintf("There is no group %s.", group), call. = FALSE)
    }
    # Read under the lock of groups.dcf, so that no user is added to the
    # group while it goes
    n <- sum(remote_users_read(paths)$Group == group)
    if (n > 0) {
      stop(sprintf("%s has %d user%s: delete them first.", group, n, if (n == 1) "" else "s"), call. = FALSE)
    }
    table[table$Group != group, , drop = FALSE]
  })
  invisible(group)
}

# ---- users of other RAVE servers (`rave remote`) ----

# The secret service of the keys this account keeps for each user it added
# on a RAVE server (account remote_connection_account(), value
# remote_connection_secret())
remote_client_key_service <- "RAVE remote key"

# The users this account added on RAVE servers (connections.dcf), as
# read_records() gives them
remote_connections_read <- function(paths = launcher_paths()) {
  read_records(remote_table_path(paths, "connections"), remote_tables$connections)
}

# The secret account of user `user` ("<group>:<name>") of the RAVE server
# at `ip`
remote_connection_account <- function(ip, user) {
  paste(ip, user)
}

# What a user added here keeps as its secret: "1;<base64 of the user key
# (its 32 bytes)>;<base64 of the DER of this account's private key for it>"
remote_connection_secret <- function(user_public, client_private) {
  paste("1", remote_b64(user_public), remote_private_text(client_private), sep = ";")
}

# Which records of `table` (connections) are user `user` at `ip`
remote_connection_hit <- function(table, ip, user) {
  table$Address == ip & paste0(table$Group, ":", table$Name) == user
}

# Saves user `user` of the RAVE server at `addr` (list(ip, port)), with
# `fields` (Profile, ServerName, Fingerprint, Connected) and its keys
# (`secret`, remote_connection_secret()), in place of one saved before
remote_connection_save <- function(addr, user, fields, secret, paths = launcher_paths()) {
  split <- remote_split_user(user)
  update_records(remote_table_path(paths, "connections"), remote_tables$connections, function(table) {
    secret_set(remote_client_key_service, remote_connection_account(addr$ip, user), secret, paths = paths)
    table <- table[!remote_connection_hit(table, addr$ip, user), , drop = FALSE]
    add_record(table, c(
      list(Address = addr$ip, Port = as.character(addr$port), Group = split$group, Name = split$name),
      as.list(fields)
    ))
  })
  invisible(user)
}

# Changes `fields` (a named list or character vector: Port, Profile,
# ServerName) of the saved user `user` at `ip`
remote_connection_update <- function(ip, user, fields, paths = launcher_paths()) {
  update_records(remote_table_path(paths, "connections"), remote_tables$connections, function(table) {
    hit <- remote_connection_hit(table, ip, user)
    for (name in names(fields)) {
      table[[name]][hit] <- as.character(fields[[name]])
    }
    table
  })
  invisible(user)
}

# Forgets user `user` of the RAVE server at `ip`, with its keys; FALSE when
# it was not saved here
remote_connection_forget <- function(ip, user, paths = launcher_paths()) {
  found <- FALSE
  update_records(remote_table_path(paths, "connections"), remote_tables$connections, function(table) {
    hit <- remote_connection_hit(table, ip, user)
    found <<- any(hit)
    table[!hit, , drop = FALSE]
  })
  secret_delete(remote_client_key_service, remote_connection_account(ip, user), paths = paths)
  found
}

# The saved user `user` of the RAVE server at `ip`, with what its requests
# need: list(row (its record, as a list), addr (list(ip, port): `port`, else
# the one saved, else remote_default_port), conn (list(user, key = K_user),
# from the keys it keeps; NULL when they are not kept here any more)). NULL
# when the user is not saved here.
remote_saved_user <- function(ip, user, port = NA_integer_, paths = launcher_paths()) {
  saved <- remote_connections_read(paths)
  hit <- which(remote_connection_hit(saved, ip, user))
  if (!length(hit)) {
    return(NULL)
  }
  row <- as.list(saved[hit[[1]], , drop = FALSE])
  kept <- suppressWarnings(as.integer(row$Port))
  port <- if (length(port) == 1 && !is.na(port)) as.integer(port) else if (!is.na(kept)) kept else remote_default_port
  secret <- secret_get(remote_client_key_service, remote_connection_account(ip, user), paths = paths)
  parts <- if (is.character(secret) && length(secret) == 1) strsplit(secret, ";", fixed = TRUE)[[1]]
  key <- NULL
  if (length(parts) == 3 && identical(parts[[1]], "1")) {
    key <- tryCatch(
      remote_user_key(remote_shared(remote_read_private(parts[[3]]), remote_unb64(parts[[2]])), ip, user),
      error = function(e) NULL
    )
  }
  list(row = row, addr = list(ip = ip, port = port), conn = if (!is.null(key)) list(user = user, key = key))
}
