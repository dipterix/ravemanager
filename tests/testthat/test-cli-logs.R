skip_on_os("windows")

test_that("prune_session_logs() leaves the log folders of the sessions in keep", {
  paths <- ravemanager:::rave_paths(home = cli_test_home())
  now <- Sys.time()
  ids <- c("session-261101-100000-EST-AAAA", "session-261101-100001-EST-BBBB")
  folders <- file.path(paths$logs, paste0("Session-", sub("^session-", "", ids)))
  for (folder in folders) {
    dir.create(folder, recursive = TRUE)
    writeLines("x", file.path(folder, "server.dcf"))
    Sys.setFileTime(file.path(folder, "server.dcf"), now - 40 * 86400)
  }
  deleted <- ravemanager:::prune_session_logs(paths = paths, now = now, keep = ids[[1]])
  expect_identical(deleted, folders[[2]])
  expect_true(dir.exists(folders[[1]]))
  expect_false(dir.exists(folders[[2]]))
  expect_identical(
    names(formals(ravemanager:::prune_session_logs)),
    c("paths", "now", "days", "session_running", "keep")
  )
})

test_that("prune_session_logs() has no rule for command logs: only Session-* folders go", {
  paths <- ravemanager:::rave_paths(home = cli_test_home())
  now <- Sys.time()
  # Old and many files outside the Session-* folders, such as the command logs
  # of an earlier build: pruning leaves them
  commands <- file.path(paths$logs, "Launcher", "commands")
  dir.create(commands, recursive = TRUE)
  logs <- file.path(commands, sprintf("20261101-1000%02d-install-r-foo.log", 0:59))
  for (path in logs) {
    writeLines("# command: rave install r-foo", path)
    Sys.setFileTime(path, now - 40 * 86400)
  }
  expect_identical(ravemanager:::prune_session_logs(paths = paths, now = now), character())
  expect_true(all(file.exists(logs)))
  })

test_that("prune_session_logs() keeps old folders of running sessions, and never files that are not session folders", {
  paths <- ravemanager:::rave_paths(home = cli_test_home())
  now <- Sys.time()
  other <- file.path(paths$logs, "Launcher")
  dir.create(other, recursive = TRUE)
  for (name in c("launcher.log", "launcher.log.1", "launcher.dcf")) {
    file.create(file.path(other, name))
    Sys.setFileTime(file.path(other, name), now - 90 * 86400)
  }
  make_session <- function(suffix, age_days) {
    dir <- file.path(paths$logs, paste0("Session-", suffix))
    dir.create(dir, recursive = TRUE)
    file.create(file.path(dir, "server.dcf"))
    Sys.setFileTime(file.path(dir, "server.dcf"), now - age_days * 86400)
    dir
  }
  running <- make_session("261101-100000-EST-AAAA", 40)
  gone <- make_session("261101-100000-EST-BBBB", 40)
  fresh <- make_session("261213-100000-EST-CCCC", 1)
  asked <- character()
  deleted <- ravemanager:::prune_session_logs(
    paths = paths, now = now,
    session_running = function(id) {
      asked <<- c(asked, id)
      id == "session-261101-100000-EST-AAAA"
    }
  )
  expect_true(dir.exists(running))
  expect_false(dir.exists(gone))
  expect_true(dir.exists(fresh))
  expect_true("session-261101-100000-EST-AAAA" %in% asked)
  expect_true("session-261101-100000-EST-BBBB" %in% asked)
  expect_true(gone %in% deleted)
  expect_identical(deleted, gone)
  expect_true(all(file.exists(file.path(other, c("launcher.log", "launcher.log.1", "launcher.dcf")))))
})

