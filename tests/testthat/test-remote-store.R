# The launcher's tables of many records (R/remote-store.R): DCF files written
# atomically under a lock folder, because the pages, the RAVE server and the
# commands in Terminal all write them; and the checks on user and group
# names. Every test uses a scratch home.

test_that("launcher_paths() names jobs.dcf and the remote folder under Application Support", {
  paths <- ravemanager:::launcher_paths(home = "/h")
  expect_identical(paths$jobs, "/h/Library/Application Support/RAVE/jobs.dcf")
  expect_identical(paths$remote, "/h/Library/Application Support/RAVE/remote")
  expect_identical(
    ravemanager:::remote_table_path(paths, "users"),
    "/h/Library/Application Support/RAVE/remote/users.dcf"
  )
  expect_identical(
    ravemanager:::remote_tables$users,
    c("User", "Group", "Name", "Address", "Fingerprint", "Created", "ClientKey", "Client", "Connected")
  )
  expect_identical(ravemanager:::remote_tables$groups, c("Group", "Profile"))
  expect_identical(
    ravemanager:::remote_tables$connections,
    c("Address", "Port", "Group", "Name", "Profile", "ServerName", "Fingerprint", "Connected")
  )
})

test_that("a missing table reads as its columns with no rows", {
  table <- ravemanager:::read_records(file.path(launcher_test_home(), "none.dcf"), c("A", "B"))
  expect_identical(names(table), c("A", "B"))
  expect_identical(nrow(table), 0L)
  expect_type(table$A, "character")
})

test_that("records go round, with values that hold colons, spaces and parentheses", {
  path <- file.path(launcher_test_home(), "remote", "users.dcf")
  table <- data.frame(
    User = c("(no-group):bob", "lab-a:alice"), Group = c("(no-group)", "lab-a"),
    Name = c("bob", "alice"), Address = c("10.0.0.5", "127.0.0.1"),
    Fingerprint = c("630d-cd29-66c4-3366", ""), Created = "2026-12-16T10:00:00-05:00",
    ClientKey = c("", "niJn6GbxrTSWo6lvzVuhrZcFgr4FCw3Vt+WJVcSSY3g="),
    Client = c("", "/Users/x/My Files/lab (1).dcf"), Connected = "",
    stringsAsFactors = FALSE
  )
  ravemanager:::write_records(path, table)
  expect_identical(ravemanager:::read_records(path, names(table)), table)
  # Two records, as a plain read.dcf() sees them
  expect_identical(nrow(read.dcf(path)), 2L)
  # A column the file lacks reads as ""; one the caller does not ask for is left out
  back <- ravemanager:::read_records(path, c("User", "Profile"))
  expect_identical(names(back), c("User", "Profile"))
  expect_identical(back$Profile, c("", ""))
  # No rows: a file that reads back with no rows
  ravemanager:::write_records(path, table[0, ])
  expect_identical(nrow(ravemanager:::read_records(path, names(table))), 0L)
})

test_that("update_records() reads, changes and writes the table under its lock, and gives it back", {
  path <- file.path(launcher_test_home(), "jobs.dcf")
  add <- function(job) {
    function(table) rbind(table, data.frame(Job = job, Type = "rave_session", stringsAsFactors = FALSE))
  }
  out <- ravemanager:::update_records(path, c("Job", "Type"), add("job-1"))
  expect_identical(out$Job, "job-1")
  out <- ravemanager:::update_records(path, c("Job", "Type"), add("job-2"))
  expect_identical(out$Job, c("job-1", "job-2"))
  expect_identical(ravemanager:::read_records(path, c("Job", "Type"))$Job, c("job-1", "job-2"))
  expect_false(dir.exists(paste0(path, ".lock")))
})

test_that("the lock is let go when the change fails, and the table is unchanged", {
  path <- file.path(launcher_test_home(), "jobs.dcf")
  ravemanager:::write_records(path, data.frame(Job = "job-1", stringsAsFactors = FALSE))
  expect_error(
    ravemanager:::update_records(path, "Job", function(table) stop("no change today")),
    "no change today"
  )
  expect_false(dir.exists(paste0(path, ".lock")))
  expect_identical(ravemanager:::read_records(path, "Job")$Job, "job-1")
})

test_that("a stale lock is taken over, a fresh one waits", {
  path <- file.path(launcher_test_home(), "jobs.dcf")
  lock <- paste0(path, ".lock")
  dir.create(lock, recursive = TRUE)
  Sys.setFileTime(lock, Sys.time() - 120)
  out <- ravemanager:::update_records(path, "Job", function(table) {
    rbind(table, data.frame(Job = "job-1", stringsAsFactors = FALSE))
  })
  expect_identical(out$Job, "job-1")
  expect_false(dir.exists(lock))

  # Another program's fresh lock: wait, then give up and leave it there
  dir.create(lock)
  started <- Sys.time()
  expect_error(
    ravemanager:::with_records_lock(path, 1, wait = 0.3),
    "is locked by another program", fixed = TRUE
  )
  expect_gte(as.numeric(difftime(Sys.time(), started, units = "secs")), 0.3)
  expect_true(dir.exists(lock))
})

test_that("taking a lock this R already holds stops at once instead of waiting", {
  # The launcher serves its pages and the RAVE server in one R process: a
  # change nested in another change of the same table would lose one of them
  path <- file.path(launcher_test_home(), "jobs.dcf")
  started <- Sys.time()
  expect_error(
    ravemanager:::with_records_lock(path, ravemanager:::with_records_lock(path, 1)),
    "already holds the lock", fixed = TRUE
  )
  expect_lt(as.numeric(difftime(Sys.time(), started, units = "secs")), 5)
  expect_false(dir.exists(paste0(path, ".lock")))
  # Another table's lock can be taken inside
  other <- file.path(dirname(path), "users.dcf")
  expect_identical(ravemanager:::with_records_lock(path, ravemanager:::with_records_lock(other, 2)), 2)
})

test_that("two processes adding rows under the lock lose none", {
  skip_on_cran()
  load <- child_package_code()
  home <- launcher_test_home()
  path <- file.path(home, "rows.dcf")
  go <- file.path(home, "go")
  ready <- file.path(home, c("ready-1", "ready-2"))
  done <- file.path(home, c("done-1", "done-2"))
  for (i in 1:2) {
    code <- paste(load, sprintf(paste(
      "writeLines('ready', %s)",
      "while (!file.exists(%s)) Sys.sleep(0.01)",
      "for (j in 1:20) ns$update_records(%s, c('Writer', 'Row'), function(table) {",
      "  rbind(table, data.frame(Writer = '%d', Row = as.character(j), stringsAsFactors = FALSE))",
      "})",
      "writeLines('done', %s)",
      sep = "\n"
    ), deparse(ready[[i]]), deparse(go), deparse(path), i, deparse(done[[i]])), sep = "\n")
    system2(
      file.path(R.home("bin"), "Rscript"), c("--no-init-file", "-e", shQuote(code)),
      wait = FALSE, stdout = file.path(home, sprintf("child-%d.log", i)), stderr = file.path(home, sprintf("child-%d.log", i))
    )
  }
  wait_for <- function(files, seconds) {
    for (k in seq_len(seconds * 20)) {
      if (all(file.exists(files))) return(TRUE)
      Sys.sleep(0.05)
    }
    FALSE
  }
  expect_true(wait_for(ready, 120))
  writeLines("go", go)
  finished <- wait_for(done, 120)
  if (!finished) {
    cat(unlist(lapply(file.path(home, c("child-1.log", "child-2.log")), readLines, warn = FALSE)), sep = "\n")
  }
  expect_true(finished)
  table <- ravemanager:::read_records(path, c("Writer", "Row"))
  expect_identical(nrow(table), 40L)
  expect_setequal(paste(table$Writer, table$Row), c(paste("1", 1:20), paste("2", 1:20)))
  expect_false(dir.exists(paste0(path, ".lock")))
})

test_that("names: letters, digits, dot, dash and underscore; (no-group) only as a group", {
  problem <- ravemanager:::remote_name_problem
  expect_null(problem("lab-a", "group"))
  expect_null(problem("alice.b_2", "user"))
  expect_null(problem(strrep("a", 64), "user"))
  expect_null(problem("(no-group)", "group"))
  expect_match(problem("(no-group)", "user"), "not a valid user name", fixed = TRUE)
  for (bad in list("a b", "a:b", "", "-x", ".x", strrep("a", 65), "caf\u00e9", NA_character_, c("a", "b"), NULL)) {
    expect_type(problem(bad, "user"), "character")
  }
  expect_match(problem("a b", "group"), "not a valid group name", fixed = TRUE)
})

test_that("a user is <group>:<name>, and splits back; no group means (no-group)", {
  expect_identical(ravemanager:::remote_user_id("lab-a", "alice"), "lab-a:alice")
  expect_identical(ravemanager:::remote_user_id(NULL, "bob"), "(no-group):bob")
  expect_identical(ravemanager:::remote_user_id("", "bob"), "(no-group):bob")
  expect_identical(ravemanager:::remote_split_user("lab-a:alice"), list(group = "lab-a", name = "alice"))
  expect_identical(ravemanager:::remote_split_user("(no-group):bob"), list(group = "(no-group)", name = "bob"))
  expect_identical(ravemanager:::remote_split_user("bob"), list(group = "(no-group)", name = "bob"))
})

# ---- users and groups of the RAVE server ----

# Adds group `group` with `profile` to groups.dcf of `paths`
add_test_group <- function(paths, group, profile) {
  ravemanager:::update_records(
    ravemanager:::remote_table_path(paths, "groups"), ravemanager:::remote_tables$groups,
    function(table) ravemanager:::add_record(table, list(Group = group, Profile = profile))
  )
}

test_that("remote_user_add() binds a user to an address, keeps the private half of its key and gives the public half", {
  skip_if_not_installed("openssl")
  paths <- ravemanager:::launcher_paths(launcher_test_home())
  added <- ravemanager:::remote_user_add("", "alice", "10.0.0.5", paths)
  expect_identical(added$user, "(no-group):alice")
  key <- ravemanager:::remote_parse_key(added$key_text)
  expect_identical(added$fingerprint, ravemanager:::remote_fingerprint(key))
  users <- ravemanager:::remote_users_read(paths)
  expect_identical(users$User, "(no-group):alice")
  expect_identical(users$Group, "(no-group)")
  expect_identical(users$Name, "alice")
  expect_identical(users$Address, "10.0.0.5")
  expect_identical(users$Fingerprint, added$fingerprint)
  expect_match(users$Created, "^[0-9]{4}-[0-9]{2}-[0-9]{2}T")
  # No client yet
  expect_identical(c(users$ClientKey, users$Client, users$Connected), c("", "", ""))
  # The private half is a secret, "1;<base64 of its DER>"
  secret <- ravemanager:::secret_get(ravemanager:::remote_user_key_service, "(no-group):alice", paths = paths)
  expect_match(secret, "^1;")
  private <- ravemanager:::remote_read_private(substring(secret, 3L))
  expect_identical(ravemanager:::remote_public_raw(private), key)
})

test_that("remote_user_add() refuses a group that does not exist, a user that exists, a bad name and no address", {
  skip_if_not_installed("openssl")
  paths <- ravemanager:::launcher_paths(launcher_test_home())
  expect_error(ravemanager:::remote_user_add("lab-a", "alice", "10.0.0.5", paths), "There is no group lab-a")
  add_test_group(paths, "lab-a", "/profiles/lab.dcf")
  added <- ravemanager:::remote_user_add("lab-a", "alice", "10.0.0.5", paths)
  expect_identical(added$user, "lab-a:alice")
  secret <- ravemanager:::secret_get(ravemanager:::remote_user_key_service, "lab-a:alice", paths = paths)
  expect_error(ravemanager:::remote_user_add("lab-a", "alice", "10.0.0.5", paths), "lab-a:alice exists already")
  expect_error(ravemanager:::remote_user_add("lab-a", "al ice", "10.0.0.5", paths), "is not a valid user name")
  expect_error(ravemanager:::remote_user_add("la b", "bob", "10.0.0.5", paths), "is not a valid group name")
  expect_error(ravemanager:::remote_user_add("", "bob", "", paths), "no address")
  # What was refused kept nothing, and the user that exists keeps its key
  expect_identical(ravemanager:::remote_users_read(paths)$User, "lab-a:alice")
  expect_identical(
    ravemanager:::secret_get(ravemanager:::remote_user_key_service, "lab-a:alice", paths = paths), secret
  )
  secrets <- ravemanager:::read_records(ravemanager:::secret_file_path(paths), ravemanager:::secret_file_columns)
  expect_identical(secrets$Account, "lab-a:alice")
})

test_that("remote_user_remove() stops the user's jobs first, then their key and record go, and their jobs are this Mac's user's", {
  skip_if_not_installed("openssl")
  paths <- ravemanager:::launcher_paths(launcher_test_home())
  alice <- ravemanager:::remote_user_add("", "alice", "10.0.0.5", paths)$user
  bob <- ravemanager:::remote_user_add("", "bob", "10.0.0.5", paths)$user
  theirs <- ravemanager:::jobs_add(
    "rave_session", meta = "session-251216-100000-EST-AA01", user = alice, address = "10.0.0.5",
    client = "10.0.0.9", paths = paths
  )
  ravemanager:::jobs_add("rave_session", meta = "session-251216-100000-EST-AA02", user = bob,
                         address = "10.0.0.5", client = "10.0.0.8", paths = paths)
  ravemanager:::jobs_add("rave_session", meta = "session-251216-100000-EST-AA03", paths = paths)
  seen <- NULL
  removed <- ravemanager:::remote_user_remove(alice, paths, stop_jobs = function(jobs) {
    # The user is still there while their jobs stop
    expect_identical(ravemanager:::remote_users_read(paths)$User, c(alice, bob))
    seen <<- jobs
  })
  expect_true(removed)
  expect_identical(seen, theirs)
  expect_identical(ravemanager:::remote_users_read(paths)$User, bob)
  expect_null(ravemanager:::secret_get(ravemanager:::remote_user_key_service, alice, paths = paths))
  expect_false(is.null(ravemanager:::secret_get(ravemanager:::remote_user_key_service, bob, paths = paths)))
  jobs <- ravemanager:::jobs_read(paths)
  expect_identical(jobs$User, c("", bob, ""))
  expect_identical(jobs$Address, c("", "10.0.0.5", ""))
  # Where the request came from stays on record
  expect_identical(jobs$Client, c("10.0.0.9", "10.0.0.8", ""))
  # Gone already
  expect_false(ravemanager:::remote_user_remove(alice, paths, stop_jobs = function(jobs) stop("not called")))
})

test_that("a group's profile is its row's, else the default given", {
  paths <- ravemanager:::launcher_paths(launcher_test_home())
  expect_identical(ravemanager:::remote_group_profile("(no-group)", paths, default = "/d.dcf"), "/d.dcf")
  add_test_group(paths, "lab-a", "/p/lab.dcf")
  add_test_group(paths, "(no-group)", "/p/none.dcf")
  expect_identical(ravemanager:::remote_group_profile("lab-a", paths, default = "/d.dcf"), "/p/lab.dcf")
  expect_identical(ravemanager:::remote_group_profile("(no-group)", paths, default = "/d.dcf"), "/p/none.dcf")
  expect_identical(ravemanager:::remote_group_profile("lab-b", paths, default = "/d.dcf"), "/d.dcf")
  expect_identical(ravemanager:::remote_groups_read(paths)$Group, c("lab-a", "(no-group)"))
})
