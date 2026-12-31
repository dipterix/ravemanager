# Tests of `rave service` on Linux, with this account's real systemd user
# manager: launcher 2 runs as the account's service rave-launcher.service. Its
# unit file is a copy of installer/linux/payload/systemd/rave-launcher.service
# that starts the `rave` of a fake installation (new_fake_root(), from
# cli/helper-fake-root.R) instead of the one in /opt/rave. The copy also sets
# HOME, PATH, TMPDIR and RAVE_RLIB as run_rave() sets them, so that the
# launcher and the `rave service` commands of the tests use the same scratch
# home, and R_TESTS: a file that makes every job runner only sleep, which is
# the stand-in for a RAVE session. The copy goes into the account's
# ~/.config/systemd/user, where systemd looks before it looks in the folder of
# the RAVE .deb.
#
# The tests run in order and share the service, so they are in one file that
# starts it once. At the end the service is disabled and stopped, the stand-in
# sessions are stopped, the copy is removed, and lingering is turned off again
# when it was off before.
#
# The tests are skipped unless the account's systemd user manager answers (it
# runs while the account is logged in, or when lingering is on, as
# installer/linux/docker.py and the linux job on GitHub turn it on), and when
# the account has a rave-launcher service of its own, which the tests would
# replace. The launcher needs a Python with django, waitress, whitenoise and
# psutil: RAVE_TEST_PYTHON, else RAVE's Python in /opt/rave.

# NOTE: OS-specific
skip_if_not(identical(Sys.info()[["sysname"]], "Linux"), "rave service is for Linux")
skip_if_not_installed("withr")

unit_name <- "rave-launcher.service"
account <- Sys.info()[["user"]]
# NOTE: OS-specific
runtime_folder <- Sys.getenv("XDG_RUNTIME_DIR")
if (!nzchar(runtime_folder)) {
  runtime_folder <- file.path("/run/user", system2("id", "-u", stdout = TRUE))
}
# What `systemctl --user` needs to reach the account's service manager
service_vars <- c(XDG_RUNTIME_DIR = runtime_folder)

# ---- helpers ----------------------------------------------------------------

# `systemctl --user` with `...`: what it printed, with its exit status as the
# attribute "status"
# NOTE: OS-specific
user_systemctl <- function(...) {
  out <- withr::with_envvar(service_vars, suppressWarnings(
    system2("systemctl", c("--user", ...), stdout = TRUE, stderr = TRUE)
  ))
  status <- attr(out, "status")
  structure(as.character(out), status = if (is.null(status)) 0L else as.integer(status))
}

# A property of the service, as `systemctl --user show` gives it
# NOTE: OS-specific
unit_property <- function(name) {
  out <- user_systemctl("show", unit_name, paste0("--property=", name), "--value")
  if (length(out)) out[[1]] else ""
}

# Whether lingering is on for the account
# NOTE: OS-specific
lingering <- function() {
  file.exists(file.path("/var/lib/systemd/linger", account))
}

# Whether `condition()` gives TRUE within `seconds`; it is asked once a second
wait_for <- function(condition, seconds) {
  deadline <- Sys.time() + seconds
  repeat {
    if (isTRUE(condition())) {
      return(TRUE)
    }
    if (Sys.time() > deadline) {
      return(FALSE)
    }
    Sys.sleep(1)
  }
}

# The ids of the processes whose command lines hold all of `...`, from /proc
# NOTE: OS-specific
processes_with <- function(...) {
  words <- c(...)
  pids <- suppressWarnings(as.integer(list.files("/proc", pattern = "^[0-9]+$")))
  holds <- vapply(pids, function(pid) {
    bytes <- tryCatch(suppressWarnings(readBin(file.path("/proc", pid, "cmdline"), "raw", 1e6)),
                      error = function(e) raw())
    bytes[bytes == as.raw(0L)] <- as.raw(32L)
    length(bytes) > 0L && all(vapply(words, grepl, NA, x = rawToChar(bytes), fixed = TRUE, useBytes = TRUE))
  }, NA)
  setdiff(pids[holds], Sys.getpid())
}

# The control group of the process `pid` (with cgroup v2 the line that starts
# with 0::), "" for a process that has ended
# NOTE: OS-specific
process_cgroup <- function(pid) {
  lines <- tryCatch(readLines(file.path("/proc", pid, "cgroup"), warn = FALSE), error = function(e) character())
  v2 <- lines[startsWith(lines, "0::")]
  if (length(v2)) sub("^0::", "", v2[[1]]) else paste(lines, collapse = "\n")
}

# Stops the processes `pids`: SIGTERM, then SIGKILL for those that are left
# NOTE: OS-specific
stop_processes <- function(pids) {
  if (!length(pids)) {
    return(invisible())
  }
  tools::pskill(pids, tools::SIGTERM)
  Sys.sleep(2)
  left <- pids[file.exists(file.path("/proc", pids))]
  if (length(left)) {
    tools::pskill(left, tools::SIGKILL)
  }
  invisible()
}

# `value` as one word of a unit file: in double quotes, with \ and " escaped
# and % doubled, because systemd reads %x as a specifier
# NOTE: OS-specific
unit_word <- function(value) {
  value <- gsub("\\", "\\\\", value, fixed = TRUE)
  value <- gsub("\"", "\\\"", value, fixed = TRUE)
  paste0("\"", gsub("%", "%%", value, fixed = TRUE), "\"")
}

# Writes the unit file `source` as `copy`, changed for the fake installation
# `fx`: ExecStart runs the fake installation's `rave` instead of
# /opt/rave/current/bin/rave, and Environment lines set HOME, PATH, TMPDIR and
# RAVE_RLIB as run_rave() sets them, and R_TESTS to the file `startup`.
# Returns whether the unit file has the ExecStart line and the [Service] section
# to change.
# NOTE: OS-specific
write_unit_copy <- function(source, fx, copy, startup) {
  lines <- readLines(source)
  program <- "/opt/rave/current/bin/rave"
  start <- which(startsWith(lines, paste0("ExecStart=", program, " ")))
  service <- match("[Service]", lines)
  if (length(start) != 1L || is.na(service)) {
    return(FALSE)
  }
  # In ExecStart, systemd also reads $NAME as a variable
  fake <- gsub("$", "$$", unit_word(file.path(fx$root, "current", "bin", "rave")), fixed = TRUE)
  lines[[start]] <- paste0("ExecStart=", fake, substring(lines[[start]], nchar("ExecStart=") + nchar(program) + 1L))
  vars <- c(HOME = fx$home, PATH = paste(fake_root_path(fx), collapse = ":"), TMPDIR = fx$tmpdir,
            RAVE_RLIB = fx$rlib, R_TESTS = startup)
  lines <- append(lines, paste0("Environment=", vapply(paste0(names(vars), "=", vars), unit_word, "")),
                  after = service)
  dir.create(dirname(copy), recursive = TRUE, showWarnings = FALSE)
  writeLines(lines, copy)
  TRUE
}

# The launcher's address in what `rave service` printed, "" when there is none
launcher_address <- function(text) {
  found <- regmatches(text, regexpr("http://127[.]0[.]0[.]1:[0-9]+/", text))
  if (length(found)) found else ""
}

# Requests to the launcher, through launcher_http.py: launcher_get() gives the
# HTTP status of a GET (0 when nothing answers), launcher_post() the status and
# the text of the answer to a form with the fields `...`
http_script <- file.path(fake_root_state$installer, "..", "tests", "linux", "launcher_http.py")
launcher_http <- function(...) {
  suppressWarnings(system2(test_python(), c("-I", "-B", shQuote(http_script), shQuote(c(...))),
                           stdout = TRUE, stderr = TRUE))
}
launcher_get <- function(url) {
  suppressWarnings(as.integer(launcher_http("get", url)[1]))
}
launcher_post <- function(url, path, ...) {
  fields <- c(...)
  out <- launcher_http("post", url, path, if (length(fields)) paste0(names(fields), "=", fields))
  list(status = suppressWarnings(as.integer(out[1])), text = paste(out[-1], collapse = "\n"))
}

# Whether the launcher at `url` shows its page within `seconds`
launcher_answers <- function(url, seconds = 60) {
  wait_for(function() identical(launcher_get(paste0(url, "apps/")), 200L), seconds)
}

# ---- set-up -----------------------------------------------------------------

# NOTE: OS-specific
manager <- user_systemctl("show-environment")
skip_if_not(attr(manager, "status") == 0L, "the systemd user manager of this account does not answer")

# The account's own unit files are in ~/.config/systemd/user of the home that
# the service manager has, which need not be HOME of this R
manager_vars <- stats::setNames(sub("^[^=]*=", "", manager), sub("=.*$", "", manager))
config_home <- unname(manager_vars["XDG_CONFIG_HOME"])
if (is.na(config_home) || !nzchar(config_home)) {
  manager_home <- unname(manager_vars["HOME"])
  config_home <- file.path(if (is.na(manager_home)) Sys.getenv("HOME") else manager_home, ".config")
}
unit_copy <- file.path(config_home, "systemd", "user", unit_name)
skip_if(
  file.exists(unit_copy) || !unit_property("ActiveState") %in% c("inactive", "") ||
    unit_property("UnitFileState") %in% c("enabled", "enabled-runtime", "linked", "linked-runtime"),
  "this account has a rave-launcher service of its own, which these tests would replace"
)

# NOTE: OS-specific
launcher_python <- Sys.getenv("RAVE_TEST_PYTHON")
if (!nzchar(launcher_python)) {
  launcher_python <- "/opt/rave/ExternBin/conda/envs/rave-rpymat-conda-env/bin/python"
}
# The folder of the launcher's Python (a virtual environment's folder for one
# of a virtual environment)
python_folder <- tryCatch(suppressWarnings(system2(
  launcher_python, c("-I", "-c", shQuote("import sys, django, waitress, whitenoise, psutil; print(sys.prefix)")),
  stdout = TRUE, stderr = FALSE
)), error = function(e) character())
skip_if_not(length(python_folder) == 1L && dir.exists(python_folder),
            "no Python with django, waitress, whitenoise and psutil (RAVE_TEST_PYTHON, or RAVE's in /opt/rave)")

fx <- new_fake_root(env = teardown_env())
lingering_before <- lingering()
# Registered after new_fake_root(), so it runs before the fake installation is
# removed
withr::defer({
  user_systemctl("disable", "--now", unit_name)
  stop_processes(processes_with(basename(fx$tmp)))
  user_systemctl("reset-failed", unit_name)
  unlink(unit_copy)
  user_systemctl("daemon-reload")
  if (!lingering_before && lingering()) {
    system2("loginctl", c("disable-linger", account), stdout = FALSE, stderr = FALSE)
  }
}, envir = teardown_env())

# The Python environment of the fake installation, which `rave launcher` runs
# the launcher with, is the folder of the launcher's Python
environment <- file.path(fx$root, "ExternBin", "conda", "envs", "rave-rpymat-conda-env")
unlink(environment, recursive = TRUE)
dir.create(dirname(environment), recursive = TRUE, showWarnings = FALSE)
file.symlink(python_folder, environment)
skip_if_not(file.exists(file.path(environment, "bin", "python")),
            "the launcher's Python is not bin/python of its folder (RAVE_TEST_PYTHON)")

# Every R sources the file that R_TESTS names when it starts (R's own hook for
# tests), also an R with --vanilla, as the launcher's own R is. A job runner
# then only sleeps: the stand-in session. R_PROFILE would not reach the R of
# `rave job start`: R empties it for --vanilla, and the launcher's R passes the
# empty value on.
stand_in_startup <- file.path(fx$tmp, "stand-in-session.R")
writeLines('options(ravemanager.job_runner_code = "Sys.sleep(900)")', stand_in_startup)
# `rave job start` starts no session for a profile whose R data folder has no
# RAVE pipelines; for the stand-in session an empty folder of them will do
dir.create(file.path(fx$files, "UserPreferences", "shared", "data", "R", "raveio", "rave-pipelines"),
           recursive = TRUE)

# The job runners of the stand-in sessions
stand_in_sessions <- function() {
  processes_with("job-runner", "Sys.sleep(900)", basename(fx$tmp))
}

service <- function(...) {
  run_rave(fx, c("service", ...), env = service_vars)
}

# What the tests found out, for the tests after them
state <- new.env(parent = emptyenv())
state$running <- FALSE
state$sessions <- integer()

# ---- the tests --------------------------------------------------------------

test_that("rave service enable turns lingering on, starts the launcher and prints its address", {
  source <- file.path(fake_root_state$installer, "..", "linux", "payload", "systemd", unit_name)
  written <- file.exists(source) && write_unit_copy(source, fx, unit_copy, stand_in_startup)
  expect_true(written, info = paste(
    source, "is missing, or has no [Service] or no ExecStart=/opt/rave/current/bin/rave"
  ))
  if (written) {
    res <- service("enable")
    expect_identical(res$status, 0L, info = res$output)
    state$url <- launcher_address(res$output)
    expect_true(nzchar(state$url), info = res$output)
    # Where lingering was on before (installer/linux/docker.py and the linux
    # job on GitHub turn it on, so that the user manager runs), it stays on
    expect_true(lingering())
    expect_identical(unit_property("UnitFileState"), "enabled")
    expect_identical(unit_property("ActiveState"), "active")
    state$running <- nzchar(state$url) && identical(unit_property("ActiveState"), "active")
  }
})

test_that("rave service status prints the address, and the launcher answers there", {
  skip_if_not(state$running, "the service did not start")
  res <- service("status")
  expect_identical(res$status, 0L, info = res$output)
  expect_true(grepl(state$url, res$output, fixed = TRUE), info = res$output)
  expect_true(launcher_answers(state$url))
})

test_that("a session that the launcher starts runs in a scope of its own, outside the service", {
  skip_if_not(state$running, "the service did not start")
  skip_if_not_installed("jsonlite")
  listed <- run_rave(fx, c("profile", "list", "--json"), split = TRUE)
  profiles <- tryCatch(asNamespace("jsonlite")$fromJSON(listed$stdout, simplifyVector = FALSE),
                       error = function(e) list())
  expect_true(length(profiles) > 0L, info = listed$output)
  skip_if_not(length(profiles) > 0L, "rave profile list gave no profile")

  # The launcher knows the profiles once its first look at RAVE has listed them;
  # until then it answers 400
  answer <- list(status = NA_integer_, text = "")
  wait_for(function() {
    answer <<- launcher_post(state$url, "apps/start/", profile = profiles[[1]]$path, host = "127.0.0.1", port = "")
    !identical(answer$status, 400L)
  }, 60)
  expect_identical(answer$status, 202L, info = answer$text)

  # The runner is in a scope once systemd-run has turned into it
  in_scopes <- function() {
    pids <- stand_in_sessions()
    length(pids) > 0L && all(endsWith(vapply(pids, process_cgroup, ""), ".scope"))
  }
  started <- wait_for(in_scopes, 120)
  expect_true(started, info = if (!started) paste(c(
    "No stand-in session runs in a scope. rave job list --json says:",
    run_rave(fx, c("job", "list", "--json"))$output
  ), collapse = "\n"))
  if (started) {
    state$sessions <- stand_in_sessions()
    groups <- vapply(state$sessions, process_cgroup, "")
    expect_false(any(grepl(unit_name, groups, fixed = TRUE)), info = paste(groups, collapse = "\n"))
  }
})

test_that("the session outlives rave service restart", {
  skip_if_not(state$running, "the service did not start")
  before <- unit_property("MainPID")
  res <- service("restart")
  expect_identical(res$status, 0L, info = res$output)
  expect_true(grepl(state$url, res$output, fixed = TRUE), info = res$output)
  expect_false(unit_property("MainPID") %in% c(before, "0", ""))
  expect_identical(unit_property("ActiveState"), "active")
  expect_true(launcher_answers(state$url))
  if (length(state$sessions)) {
    expect_true(all(state$sessions %in% stand_in_sessions()))
  }
})

test_that("the session outlives rave service disable, which leaves lingering on", {
  skip_if_not(state$running, "the service did not start")
  res <- service("disable")
  expect_identical(res$status, 0L, info = res$output)
  expect_identical(unit_property("UnitFileState"), "disabled")
  expect_identical(unit_property("ActiveState"), "inactive")
  expect_true(lingering())
  if (length(state$sessions)) {
    expect_true(all(state$sessions %in% stand_in_sessions()))
  }
})

test_that("the restart in Admin Tools (exit status 75) gives a new run of the service", {
  skip_if_not(state$running, "the service did not start")
  res <- service("enable")
  expect_identical(res$status, 0L, info = res$output)
  expect_true(grepl(state$url, res$output, fixed = TRUE), info = res$output)
  expect_true(launcher_answers(state$url))
  before <- unit_property("MainPID")
  restarts <- as.integer(unit_property("NRestarts"))

  answer <- launcher_post(state$url, "admin-tools/restart/")
  expect_identical(answer$status, 202L, info = answer$text)
  restarted <- wait_for(function() {
    !unit_property("MainPID") %in% c(before, "0", "") && identical(unit_property("ActiveState"), "active")
  }, 60)
  expect_true(restarted)
  # systemd started it again by itself, for the exit status 75 (the unit's
  # RestartForceExitStatus), which counts as success (SuccessExitStatus)
  expect_identical(as.integer(unit_property("NRestarts")), restarts + 1L)
  expect_identical(unit_property("Result"), "success")
  expect_true(launcher_answers(state$url))
  if (length(state$sessions)) {
    expect_true(all(state$sessions %in% stand_in_sessions()))
  }
})

test_that("with R of another minor version the service fails, and rave service status shows why", {
  skip_if_not(state$running, "the service did not start")
  build_file <- file.path(fx$build, "BUILD")
  original <- readLines(build_file)
  withr::defer(writeLines(original, build_file))
  minor <- as.integer(strsplit(R.version$minor, ".", fixed = TRUE)[[1]][[1]])
  wanted <- sprintf("%s.%d", R.version$major, minor + 1L)
  writeLines(sub("^RMinor:.*$", paste("RMinor:", wanted), original), build_file)

  # Straight through systemd: rave service restart would check R first and
  # stop there. reset-failed clears systemd's count of recent starts.
  user_systemctl("reset-failed", unit_name)
  user_systemctl("restart", unit_name)
  expect_true(wait_for(function() identical(unit_property("ActiveState"), "failed"), 90))
  res <- service("status")
  expect_true(grepl(sprintf("needs R %s, but this computer has R %s", wanted, fake_root_r_minor()), res$output,
                    fixed = TRUE), info = res$output)
})

test_that("rave service enable starts a failed service again, and rave service disable stops it", {
  skip_if_not(state$running, "the service did not start")
  res <- service("enable")
  expect_identical(res$status, 0L, info = res$output)
  expect_identical(unit_property("ActiveState"), "active")

  res <- service("disable")
  expect_identical(res$status, 0L, info = res$output)
  expect_identical(unit_property("UnitFileState"), "disabled")
  expect_identical(unit_property("ActiveState"), "inactive")
  expect_identical(unit_property("MainPID"), "0")
  expect_identical(launcher_get(paste0(state$url, "apps/")), 0L)
})
