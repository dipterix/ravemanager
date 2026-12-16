# `rave host user ...` and `rave host group ...` (R/remote-commands.R): the
# users and groups of the launcher's RAVE server, through host_command() as
# bin/rave calls it; and what `rave remote ...` (remote_command()) does
# without a RAVE server to answer: installer/macos/tests/test-launcher-remote.R
# runs it against one. Every test uses a scratch home and an installation
# root with no profiles; keys go to the plain secrets file. The only address
# a request goes to is 127.0.0.1.

# Runs `expr`, keeping what it prints and its messages apart
run_host <- function(expr) {
  messages <- character()
  output <- utils::capture.output(value <- withCallingHandlers(expr, message = function(m) {
    messages <<- c(messages, sub("\n$", "", conditionMessage(m)))
    invokeRestart("muffleMessage")
  }))
  list(value = value, output = output, messages = messages)
}

# A scratch account and installation: `paths` (launcher_paths() of a scratch
# home), `root` (an installation root without profiles), `host(...)`, which
# runs `rave host ...` there, and `remote(...)`, which runs `rave remote ...`
host_fixture <- function() {
  paths <- ravemanager:::launcher_paths(launcher_test_home())
  root <- tempfile("pkgroot-")
  dir.create(root)
  list(
    paths = paths, root = root,
    host = function(...) run_host(ravemanager:::host_command(c(...), root, paths, wait = 5)),
    remote = function(...) run_host(ravemanager:::remote_command(c(...), paths, wait = 5))
  )
}

# Saves the RAVE server's address and port in the launcher's settings
save_server <- function(paths, address = "10.0.0.5", port = "17282") {
  settings <- ravemanager:::launcher_settings_defaults()
  settings[c("ServerAddress", "ServerPort")] <- c(address, port)
  dir.create(dirname(paths$settings), recursive = TRUE, showWarnings = FALSE)
  ravemanager:::write_launcher_settings(settings, paths$settings)
}

# A profile the launcher lists, `<name>.dcf` in the account's profiles
# folder, with a library that has ravemanager and rave; its path
listed_profile <- function(paths, name = "lab") {
  root <- tempfile("profile-root-")
  lib <- file.path(root, "library")
  for (pkg in c("ravemanager", "rave")) {
    dir.create(file.path(lib, pkg), recursive = TRUE)
    writeLines(c(paste("Package:", pkg), "Version: 1.0"), file.path(lib, pkg, "DESCRIPTION"))
  }
  made <- make_launcher_profile(root, name = paste0(name, ".dcf"), extra = list("paths/library" = lib))
  dir.create(paths$profiles, recursive = TRUE, showWarnings = FALSE)
  path <- file.path(paths$profiles, basename(made))
  file.copy(made, path)
  path
}

test_that("user add makes a key and prints the line to give", {
  skip_if_not_installed("openssl")
  fx <- host_fixture()
  save_server(fx$paths, "10.0.0.5", "17282")
  expect_identical(fx$host("group", "add", paste0("--profile=", listed_profile(fx$paths)), "lab-a")$value, 0L)

  res <- fx$host("user", "add", "--group=lab-a", "alice")
  expect_identical(res$value, 0L, info = paste(res$messages, collapse = "\n"))
  users <- ravemanager:::remote_users_read(fx$paths)
  expect_identical(users$User, "lab-a:alice")
  expect_identical(users$Address, "10.0.0.5")
  key <- sub("^Key: ", "", grep("^Key: ", res$output, value = TRUE))
  expect_identical(ravemanager:::remote_fingerprint(ravemanager:::remote_parse_key(key)), users$Fingerprint)
  expect_identical(res$output, c(
    "Added lab-a:alice, bound to 10.0.0.5.",
    "User: lab-a:alice",
    "Address: 10.0.0.5",
    "Port: 17282",
    paste("Fingerprint:", users$Fingerprint),
    paste("Key:", key),
    "On the user's computer, run:",
    sprintf("rave remote --addr=10.0.0.5:17282 user add --group=lab-a --key=%s alice", key)
  ))

  # No group: (no-group), left out of the line; --address binds it elsewhere
  res <- fx$host("user", "add", "--address=127.0.0.1", "bob")
  expect_identical(res$value, 0L, info = paste(res$messages, collapse = "\n"))
  key <- sub("^Key: ", "", grep("^Key: ", res$output, value = TRUE))
  expect_identical(
    res$output[[length(res$output)]], sprintf("rave remote --addr=127.0.0.1:17282 user add --key=%s bob", key)
  )
  users <- ravemanager:::remote_users_read(fx$paths)
  expect_identical(users$User, c("lab-a:alice", "(no-group):bob"))
  expect_identical(users$Address, c("10.0.0.5", "127.0.0.1"))
})

test_that("user add refuses an unknown group, a bad name, a user that exists and no address", {
  skip_if_not_installed("openssl")
  fx <- host_fixture()
  # No server address saved, none given
  res <- fx$host("user", "add", "alice")
  expect_identical(res$value, 1L)
  expect_match(res$messages, "^rave host user add: The RAVE server has no address")
  save_server(fx$paths)
  res <- fx$host("user", "add", "--group=lab-z", "alice")
  expect_identical(res$value, 1L)
  expect_identical(
    res$messages,
    "rave host user add: There is no group lab-z: add it first (rave host group add --profile=<profile> lab-z)."
  )
  res <- fx$host("user", "add", "al ice")
  expect_identical(res$value, 1L)
  expect_match(res$messages, "is not a valid user name", fixed = TRUE)
  expect_identical(fx$host("user", "add", "alice")$value, 0L)
  res <- fx$host("user", "add", "alice")
  expect_identical(res$value, 1L)
  expect_identical(res$messages, "rave host user add: (no-group):alice exists already.")
  # No name, or two: the usage
  for (args in list(c("user", "add"), c("user", "add", "a", "b"))) {
    res <- do.call(fx$host, as.list(args))
    expect_identical(res$value, 1L)
    expect_true(any(grepl("Usage: rave host", res$messages, fixed = TRUE)))
  }
  expect_identical(ravemanager:::remote_users_read(fx$paths)$User, "(no-group):alice")
})

test_that("user list prints each user's address, where they connected from and when they were added", {
  skip_if_not_installed("openssl")
  fx <- host_fixture()
  save_server(fx$paths)
  ravemanager:::remote_user_add("", "alice", "10.0.0.5", fx$paths)
  ravemanager:::remote_user_add("", "bob", "10.0.0.6", fx$paths)
  ravemanager:::update_records(
    ravemanager:::remote_table_path(fx$paths, "users"), ravemanager:::remote_tables$users, function(table) {
      table$Client[[1]] <- "10.0.0.9"
      table
    }
  )
  users <- ravemanager:::remote_users_read(fx$paths)
  res <- fx$host("user", "list")
  expect_identical(res$value, 0L)
  expect_identical(res$output, c(
    paste("(no-group):alice", "10.0.0.5", "10.0.0.9", users$Created[[1]], sep = "\t"),
    paste("(no-group):bob", "10.0.0.6", "", users$Created[[2]], sep = "\t")
  ))
})

test_that("user delete stops the user's running jobs and keeps their sessions", {
  skip_on_cran()
  skip_if_not_macos()
  skip_if_not_installed("openssl")
  fx <- host_fixture()
  save_server(fx$paths)
  profile <- make_launcher_profile(fx$root)
  alice <- ravemanager:::remote_user_add("", "alice", "10.0.0.5", fx$paths)$user
  bob <- ravemanager:::remote_user_add("", "bob", "10.0.0.5", fx$paths)$user
  marker <- "rave-pkg-start:test"
  pids <- vapply(1:2, function(i) spawn_marked_r("Sys.sleep(60)", marker = marker), 0L)
  on.exit(for (pid in pids) kill_process_group(pid), add = TRUE)
  ids <- sprintf("session-261216-10111%d-EST-CD1%d", 1:3, 1:3)
  record <- function(id, fields) {
    dir <- ravemanager:::session_log_dir(id, fx$paths)
    dir.create(dir, recursive = TRUE, showWarnings = FALSE)
    ravemanager:::write_state_dcf(file.path(dir, "server.dcf"), c(SessionId = id, fields))
    file.path(dir, "server.dcf")
  }
  running <- record(ids[[1]], c(Status = "running", Pid = pids[[1]], Port = "8788"))
  record(ids[[2]], c(Status = "stopped", Pid = "1", Port = "8789"))
  record(ids[[3]], c(Status = "running", Pid = pids[[2]], Port = "8790"))
  jobs <- c(
    ravemanager:::jobs_add("rave_session", meta = ids[[1]], user = alice, address = "10.0.0.5", paths = fx$paths),
    ravemanager:::jobs_add("rave_session", meta = ids[[2]], user = alice, address = "10.0.0.5", paths = fx$paths),
    ravemanager:::jobs_add("rave_session", meta = ids[[3]], user = bob, address = "10.0.0.5", paths = fx$paths)
  )

  res <- fx$host("user", "delete", "alice", paste0("--profile=", profile))
  expect_identical(res$value, 0L, info = paste(res$messages, collapse = "\n"))
  # Only what ran is stopped, and said so
  expect_identical(res$output, c(
    sprintf("Stopped %s (%s)", jobs[[1]], ids[[1]]),
    "Deleted (no-group):alice: their key works no more, and their sessions stay here as yours."
  ))
  expect_false(ravemanager:::process_alive(pids[[1]]))
  expect_true(ravemanager:::process_alive(pids[[2]]))
  expect_identical(ravemanager:::read_state_dcf(running)[["Status"]], "stopped")
  expect_identical(ravemanager:::remote_users_read(fx$paths)$User, bob)
  expect_null(ravemanager:::secret_get(ravemanager:::remote_user_key_service, alice, paths = fx$paths))
  table <- ravemanager:::jobs_read(fx$paths)
  expect_identical(table$Job, jobs)
  expect_identical(table$User, c("", "", bob))

  res <- fx$host("user", "delete", "alice")
  expect_identical(res$value, 1L)
  expect_identical(res$messages, "rave host user delete: There is no user (no-group):alice.")
})

test_that("group add, set, list and delete, refused while it has users or for (no-group)", {
  skip_if_not_installed("openssl")
  fx <- host_fixture()
  save_server(fx$paths)
  lab <- listed_profile(fx$paths, "lab")
  other <- listed_profile(fx$paths, "other")
  outside <- make_launcher_profile(fx$root, name = "outside.dcf")

  res <- fx$host("group", "add", paste0("--profile=", lab), "lab-a")
  expect_identical(res$value, 0L, info = paste(res$messages, collapse = "\n"))
  expect_identical(res$output, sprintf("Added group lab-a, whose sessions start with %s.", lab))
  refusals <- list(
    list(c("group", "add", paste0("--profile=", lab), "lab-a"),
         "rave host group add: Group lab-a exists already: change its profile with rave host group set."),
    list(c("group", "add", "lab-b"),
         "rave host group add: Give the group's profile with --profile=<profile file>."),
    list(c("group", "add", paste0("--profile=", outside), "lab-b"), sprintf(
      "rave host group add: %s is not one of the launcher's profiles: put it in %s first.", outside, fx$paths$profiles
    )),
    list(c("group", "add", paste0("--profile=", lab), "(no-group)"),
         "rave host group add: (no-group) is always there: change its profile with rave host group set."),
    list(c("group", "set", paste0("--profile=", lab), "lab-z"), "rave host group set: There is no group lab-z."),
    list(c("group", "delete", "(no-group)"), "rave host group delete: (no-group) cannot be deleted.")
  )
  for (refusal in refusals) {
    res <- do.call(fx$host, as.list(refusal[[1]]))
    expect_identical(res$value, 1L, info = refusal[[2]])
    expect_identical(res$messages, refusal[[2]])
  }
  res <- fx$host("group", "add", paste0("--profile=", lab), "la b")
  expect_identical(res$value, 1L)
  expect_match(res$messages, "is not a valid group name", fixed = TRUE)

  # set: another profile, and a row for (no-group)
  res <- fx$host("group", "set", paste0("--profile=", other), "lab-a")
  expect_identical(res$value, 0L)
  expect_identical(res$output, sprintf("Group lab-a now starts sessions with %s.", other))
  expect_identical(fx$host("group", "set", paste0("--profile=", lab), "(no-group)")$value, 0L)
  expect_identical(ravemanager:::remote_group_profile("lab-a", fx$paths), other)
  expect_identical(ravemanager:::remote_group_profile("(no-group)", fx$paths), lab)

  # list: (no-group) first, then each group, with its profile and its users
  ravemanager:::remote_user_add("lab-a", "alice", "10.0.0.5", fx$paths)
  res <- fx$host("group", "list")
  expect_identical(res$value, 0L)
  expect_identical(res$output, c(
    paste("(no-group)", lab, "0", sep = "\t"),
    paste("lab-a", other, "1", sep = "\t")
  ))

  # delete: not while it has users
  res <- fx$host("group", "delete", "lab-a")
  expect_identical(res$value, 1L)
  expect_identical(res$messages, "rave host group delete: lab-a has 1 user: delete them first.")
  expect_identical(fx$host("user", "delete", "--group=lab-a", "alice")$value, 0L)
  res <- fx$host("group", "delete", "lab-a")
  expect_identical(res$value, 0L)
  expect_identical(res$output, "Deleted group lab-a.")
  expect_identical(ravemanager:::remote_groups_read(fx$paths)$Group, "(no-group)")
  res <- fx$host("group", "delete", "lab-a")
  expect_identical(res$value, 1L)
  expect_identical(res$messages, "rave host group delete: There is no group lab-a.")
  # (no-group) without a row lists the default profile
  fx2 <- host_fixture()
  expect_identical(fx2$host("group", "list")$output, paste("(no-group)", "(default)", "0", sep = "\t"))
})

test_that("a result file gets Status and Message, and the key and the line after user add, which are not printed", {
  skip_if_not_installed("openssl")
  fx <- host_fixture()
  save_server(fx$paths, "10.0.0.5", "17283")
  file <- tempfile("result-", fileext = ".dcf")
  old <- Sys.getenv("RAVE_RESULT_FILE", unset = NA)
  on.exit(if (is.na(old)) Sys.unsetenv("RAVE_RESULT_FILE") else Sys.setenv(RAVE_RESULT_FILE = old), add = TRUE)
  Sys.setenv(RAVE_RESULT_FILE = file)
  res <- fx$host("user", "add", "alice")
  expect_identical(res$value, 0L)
  users <- ravemanager:::remote_users_read(fx$paths)
  # launcher.log gets what the command prints: no key there
  expect_identical(res$output, sprintf("Added (no-group):alice, bound to 10.0.0.5 (fingerprint %s).", users$Fingerprint))
  result <- ravemanager:::read_state_dcf(file)
  expect_identical(result[["Status"]], "ok")
  expect_identical(result[["Message"]], res$output)
  expect_identical(result[["User"]], "(no-group):alice")
  expect_identical(result[["Fingerprint"]], users$Fingerprint)
  expect_identical(
    ravemanager:::remote_fingerprint(ravemanager:::remote_parse_key(result[["Key"]])), users$Fingerprint
  )
  expect_identical(
    result[["Line"]], sprintf("rave remote --addr=10.0.0.5:17283 user add --key=%s alice", result[["Key"]])
  )

  # A refusal: Status error, and why
  res <- fx$host("user", "add", "--group=lab-z", "bob")
  expect_identical(res$value, 1L)
  result <- ravemanager:::read_state_dcf(file)
  expect_identical(result[["Status"]], "error")
  expect_match(result[["Message"]], "There is no group lab-z", fixed = TRUE)
  expect_false("Key" %in% names(result))
})

# ---- rave remote, without a server ----

# Saves user `name` of `group` of the RAVE server at `ip`:`port` in `paths`,
# as `rave remote ... user add` saves it after its handshake, with keys of
# its own; the user, "<group>:<name>"
save_connection <- function(paths, ip, port, group, name) {
  skip_if_not_installed("openssl")
  user <- ravemanager:::remote_user_id(group, name)
  user_key <- ravemanager:::remote_keygen()
  client_key <- ravemanager:::remote_keygen()
  ravemanager:::remote_connection_save(
    list(ip = ip, port = as.integer(port)), user,
    c(Profile = "lab (User)", ServerName = "server-mac",
      Fingerprint = ravemanager:::remote_fingerprint(user_key$public), Connected = "2026-12-16T10:00:00-05:00"),
    ravemanager:::remote_connection_secret(user_key$public, client_key$private),
    paths
  )
  user
}

# A port of 127.0.0.1 on which nothing listens (a connection there is
# refused); nothing here listens on any port
closed_port <- function() {
  for (i in 1:50) {
    port <- sample(20000:60000, 1)
    con <- suppressWarnings(tryCatch(
      socketConnection("127.0.0.1", port, open = "r+b", timeout = 1), error = function(e) NULL
    ))
    if (is.null(con)) {
      return(port)
    }
    close(con)
  }
  skip("no closed port on 127.0.0.1")
}

test_that("--addr takes an IP address, with a port from 1024 to 65535 or none", {
  parse <- ravemanager:::remote_parse_addr
  expect_identical(parse("10.0.0.5"), list(ip = "10.0.0.5", port = NA_integer_))
  expect_identical(parse("10.0.0.5:17283"), list(ip = "10.0.0.5", port = 17283L))
  expect_identical(parse("::1"), list(ip = "::1", port = NA_integer_))
  expect_identical(parse("[fe80::1]:17283"), list(ip = "fe80::1", port = 17283L))
  expect_identical(parse("[fe80::1]"), list(ip = "fe80::1", port = NA_integer_))
  for (bad in c("", "rave.local", "rave.local:17282", "10.0.0.5:80", "10.0.0.5:70000", "10.0.0.256",
                "10.0.0.5:", "10.0.0.5:12ab", "[fe80::1]:", "10.0.0")) {
    expect_error(parse(bad), "is not the address of a RAVE server: give its IP address", fixed = TRUE, info = bad)
  }
  expect_identical(ravemanager:::remote_where(list(ip = "10.0.0.5", port = 17283L)), "10.0.0.5:17283")
  expect_identical(ravemanager:::remote_where(list(ip = "fe80::1", port = 17283L)), "[fe80::1]:17283")
})

test_that("rave remote says what it needs: the usage, --addr, a key, --user and a user saved here", {
  skip_if_not_installed("openssl")
  fx <- host_fixture()
  res <- fx$remote("bogus", "list")
  expect_identical(res$value, 1L)
  usage <- paste(res$messages, collapse = "\n")
  for (line in c(
    "rave remote --addr=<ip>[:<port>] user add [--group=<group>] --key=<key> <name>",
    "rave remote [--addr=<ip>[:<port>]] user list",
    "rave remote --addr=<ip>[:<port>] user delete [--group=<group>] [--local] <name>",
    "rave remote --addr=<ip>[:<port>] job list [--group=<group>] --user=<name>",
    "rave remote --addr=<ip>[:<port>] job run [--group=<group>] --user=<name> [--port=<n>] [--no-wait] [<job>]",
    "rave remote --addr=<ip>[:<port>] job stop [--group=<group>] --user=<name> <job> | --type=rave_session --session_id=<session>"
  )) {
    expect_match(usage, line, fixed = TRUE)
  }
  expect_identical(fx$remote("--addr=127.0.0.1", "user", "add")$value, 1L)

  key <- ravemanager:::remote_key_text(ravemanager:::remote_keygen()$public)
  refusals <- list(
    list(c("user", "add", paste0("--key=", key), "alice"),
         "rave remote user add: Give the RAVE server's address with --addr=<ip>[:<port>]."),
    list(c("--addr=rave.local", "user", "add", paste0("--key=", key), "alice"),
         "rave remote user add: rave.local is not the address of a RAVE server"),
    list(c("--addr=127.0.0.1", "user", "add", "alice"),
         "rave remote user add: Give the key the server user gave with --key=<key>."),
    list(c("--addr=127.0.0.1", "user", "add", "--key=nonsense", "alice"),
         "rave remote user add: That is not a RAVE key"),
    list(c("--addr=127.0.0.1", "user", "add", paste0("--key=", key), "--group=lab a", "alice"),
         "rave remote user add: \"lab a\" is not a valid group name"),
    list(c("--addr=127.0.0.1", "job", "list"),
         "rave remote job list: Give the user with --user=<name> (and --group=<group> for a user of a group)."),
    list(c("--addr=127.0.0.1", "job", "list", "--group=lab-a", "--user=alice"),
         "rave remote job list: There is no user lab-a:alice of the RAVE server at 127.0.0.1 saved here"),
    list(c("--addr=127.0.0.1", "job", "stop", "--user=alice"),
         "Usage: rave remote"),
    list(c("--addr=127.0.0.1", "user", "delete", "alice"),
         "rave remote user delete: There is no user (no-group):alice of the RAVE server at 127.0.0.1 saved here")
  )
  save_connection(fx$paths, "127.0.0.1", 17282, "", "alice")
  for (refusal in refusals[-length(refusals)]) {
    res <- fx$remote(refusal[[1]])
    expect_identical(res$value, 1L, info = paste(refusal[[1]], collapse = " "))
    expect_match(paste(res$messages, collapse = "\n"), refusal[[2]], fixed = TRUE, info = paste(refusal[[1]], collapse = " "))
  }
  ravemanager:::remote_connection_forget("127.0.0.1", "(no-group):alice", fx$paths)
  res <- fx$remote(refusals[[length(refusals)]][[1]])
  expect_identical(res$value, 1L)
  expect_match(res$messages, refusals[[length(refusals)]][[2]], fixed = TRUE)
  # Nothing was saved by any of them
  expect_identical(nrow(ravemanager:::remote_connections_read(fx$paths)), 0L)
})

test_that("the users saved for RAVE servers keep their keys as secrets, and go with them", {
  skip_if_not_installed("openssl")
  fx <- host_fixture()
  user <- save_connection(fx$paths, "127.0.0.1", 17282, "lab-a", "alice")
  expect_identical(user, "lab-a:alice")
  saved <- ravemanager:::remote_connections_read(fx$paths)
  expect_identical(
    unlist(saved[1, ]),
    c(Address = "127.0.0.1", Port = "17282", Group = "lab-a", Name = "alice", Profile = "lab (User)",
      ServerName = "server-mac", Fingerprint = saved$Fingerprint, Connected = "2026-12-16T10:00:00-05:00")
  )
  account <- "127.0.0.1 lab-a:alice"
  secret <- ravemanager:::secret_get(ravemanager:::remote_client_key_service, account, paths = fx$paths)
  expect_match(secret, "^1;[A-Za-z0-9+/]+=*;[A-Za-z0-9+/]+=*$")
  expect_identical(ravemanager:::remote_client_key_service, "RAVE remote key")
  # The keys of a request of that user: K_user from the two keys kept
  found <- ravemanager:::remote_saved_user("127.0.0.1", user, paths = fx$paths)
  expect_identical(found$addr, list(ip = "127.0.0.1", port = 17282L))
  expect_identical(found$conn$user, user)
  expect_length(found$conn$key, 32L)
  # --addr's port wins over the saved one
  expect_identical(ravemanager:::remote_saved_user("127.0.0.1", user, 17290L, fx$paths)$addr$port, 17290L)
  expect_null(ravemanager:::remote_saved_user("127.0.0.1", "(no-group):alice", paths = fx$paths))

  # Saved again (a new key from the server user): one record, the new port
  save_connection(fx$paths, "127.0.0.1", 17283, "lab-a", "alice")
  saved <- ravemanager:::remote_connections_read(fx$paths)
  expect_identical(saved$Port, "17283")
  expect_false(identical(
    ravemanager:::secret_get(ravemanager:::remote_client_key_service, account, paths = fx$paths), secret
  ))
  # Forgotten with its keys
  expect_true(ravemanager:::remote_connection_forget("127.0.0.1", user, fx$paths))
  expect_identical(nrow(ravemanager:::remote_connections_read(fx$paths)), 0L)
  expect_null(ravemanager:::secret_get(ravemanager:::remote_client_key_service, account, paths = fx$paths))
  expect_false(ravemanager:::remote_connection_forget("127.0.0.1", user, fx$paths))
})

test_that("user list checks each saved user, and says why its server cannot be reached", {
  for (pkg in c("openssl", "curl", "jsonlite")) {
    skip_if_not_installed(pkg)
  }
  fx <- host_fixture()
  port <- closed_port()
  save_connection(fx$paths, "127.0.0.1", port, "lab-a", "alice")
  res <- fx$remote("user", "list")
  expect_identical(res$value, 0L, info = paste(res$messages, collapse = "\n"))
  expect_length(res$output, 1L)
  fields <- strsplit(res$output, "\t", fixed = TRUE)[[1]]
  expect_identical(
    fields[1:5], c(sprintf("127.0.0.1:%d", port), "lab-a:alice", "lab (User)", "server-mac", "2026-12-16T10:00:00-05:00")
  )
  expect_match(fields[[6]], sprintf("The RAVE server at 127.0.0.1:%d cannot be reached", port), fixed = TRUE)
  # Only the users of the server --addr names
  expect_length(fx$remote("--addr=10.0.0.5", "user", "list")$output, 0L)
  # A user whose keys are gone says so
  ravemanager:::secret_delete(ravemanager:::remote_client_key_service, "127.0.0.1 lab-a:alice", paths = fx$paths)
  res <- fx$remote("--addr=127.0.0.1", "user", "list")
  expect_match(res$output, "Its keys are not kept here any more: add the user again.", fixed = TRUE)
})

test_that("user delete with its server off changes nothing, unless --local forgets the user here", {
  for (pkg in c("openssl", "curl", "jsonlite")) {
    skip_if_not_installed(pkg)
  }
  fx <- host_fixture()
  port <- closed_port()
  user <- save_connection(fx$paths, "127.0.0.1", port, "lab-a", "alice")
  res <- fx$remote(sprintf("--addr=127.0.0.1:%d", port), "user", "delete", "--group=lab-a", "alice")
  expect_identical(res$value, 1L)
  expect_match(res$messages, sprintf("The RAVE server at 127.0.0.1:%d cannot be reached", port), fixed = TRUE)
  expect_match(res$messages, "Nothing changed here: to forget lab-a:alice here all the same, add --local.", fixed = TRUE)
  expect_identical(nrow(ravemanager:::remote_connections_read(fx$paths)), 1L)

  # The saved port is the one tried without a port in --addr
  res <- fx$remote("--addr=127.0.0.1", "user", "delete", "--group=lab-a", "--local", "alice")
  expect_identical(res$value, 0L, info = paste(res$messages, collapse = "\n"))
  expect_match(res$output, sprintf(
    "Forgot lab-a:alice of the RAVE server at 127.0.0.1:%d here. The server did not confirm (The RAVE server at 127.0.0.1:%d cannot be reached",
    port, port
  ), fixed = TRUE)
  expect_match(res$output, "ask its user to delete lab-a:alice there.", fixed = TRUE)
  expect_identical(nrow(ravemanager:::remote_connections_read(fx$paths)), 0L)
  expect_null(ravemanager:::secret_get(ravemanager:::remote_client_key_service, "127.0.0.1 lab-a:alice", paths = fx$paths))
})

test_that("user list --user checks that user only, and its state goes to the result file", {
  for (pkg in c("openssl", "curl", "jsonlite")) {
    skip_if_not_installed(pkg)
  }
  fx <- host_fixture()
  port <- closed_port()
  save_connection(fx$paths, "127.0.0.1", port, "lab-a", "alice")
  save_connection(fx$paths, "127.0.0.1", port, "", "bob")
  file <- tempfile("result-", fileext = ".dcf")
  old <- Sys.getenv("RAVE_RESULT_FILE", unset = NA)
  on.exit(if (is.na(old)) Sys.unsetenv("RAVE_RESULT_FILE") else Sys.setenv(RAVE_RESULT_FILE = old), add = TRUE)
  Sys.setenv(RAVE_RESULT_FILE = file)
  res <- fx$remote("--addr=127.0.0.1", "user", "list", "--group=lab-a", "--user=alice")
  expect_identical(res$value, 0L, info = paste(res$messages, collapse = "\n"))
  expect_length(res$output, 1L)
  expect_match(res$output, "^127.0.0.1:[0-9]+\tlab-a:alice\t")
  result <- ravemanager:::read_state_dcf(file)
  expect_identical(result[["User"]], "lab-a:alice")
  expect_match(result[["State"]], sprintf("The RAVE server at 127.0.0.1:%d cannot be reached", port), fixed = TRUE)
  # Without --user, every user of that server; no State
  res <- fx$remote("--addr=127.0.0.1", "user", "list")
  expect_length(res$output, 2L)
  expect_false("State" %in% names(ravemanager:::read_state_dcf(file)))
  # --user names one user saved here
  res <- fx$remote("--addr=127.0.0.1", "user", "list", "--user=carol")
  expect_identical(res$value, 1L)
  expect_match(res$messages, "There is no user (no-group):carol of the RAVE server at 127.0.0.1 saved here", fixed = TRUE)
})

test_that("the key of a user and the line to give them can be made again from what the server keeps", {
  skip_if_not_installed("openssl")
  fx <- host_fixture()
  save_server(fx$paths, "10.0.0.5", "17283")
  expect_identical(fx$host("group", "add", paste0("--profile=", listed_profile(fx$paths)), "lab-a")$value, 0L)
  res <- fx$host("user", "add", "--group=lab-a", "alice")
  key <- sub("^Key: ", "", grep("^Key: ", res$output, value = TRUE))
  expect_identical(ravemanager:::remote_user_key_text("lab-a:alice", fx$paths), key)
  expect_identical(
    ravemanager:::remote_user_line("10.0.0.5", "17283", "lab-a:alice", key), res$output[[length(res$output)]]
  )
  expect_identical(
    ravemanager:::remote_user_line("fe80::1", "17283", "(no-group):bob", key),
    sprintf("rave remote --addr=[fe80::1]:17283 user add --key=%s bob", key)
  )
  expect_null(ravemanager:::remote_user_key_text("lab-a:nobody", fx$paths))
})
