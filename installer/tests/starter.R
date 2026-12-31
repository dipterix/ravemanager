# Starts the tests of RAVE's installer and launchers. R CMD check never runs
# them: installer/ is in .Rbuildignore. From the repository root:
#
#   Rscript installer/tests/starter.R                 (npm test)
#   Rscript installer/tests/starter.R cli launcher    (npm run test:cli, ...)
#
# Without names it runs the parts of this system, in this order; with names of
# parts, only those:
# common: the tests in common/, in one R with this checkout's ravemanager
#   loaded (as testthat::test_local() does).
# cli: the tests of the `rave` command. cli/test-cli*.R the same way; then,
#   each in an R of its own, cli/test-rave.R for the front in Python, which
#   the installers of all three systems ship (before it, on macOS, for the
#   soft-retired bash script when RAVE_TEST_COMMAND is "bash"), and on macOS
#   cli/test-rave-cli.R, the `rave` of Homebrew.
# launcher: the tests in launcher/ the same way as common/, then launcher 2's
#   Django tests (inst/launcher2, in a scratch RAVE_LAUNCHER2_HOME) with the
#   Python named in RAVE_TEST_PYTHON, else RAVE's Python in /Applications/rave
#   (on Linux in /opt/rave); skipped when there is neither.
# macos (macOS only): the files in macos/, each in an R of its own.
# windows (Windows only): windows/, the tests of its build and setup program,
#   with the Python named in RAVE_TEST_PYTHON, else the one on PATH
#   (fixtures.py says what else some of them need).
# linux (Linux only): the files in linux/, each in an R of its own. Its tests
#   of `rave service` need a systemd user manager of the account, and
#   installer/linux/docker.py runs them in a container that has one.
#
# The R tests run offline (every download goes to the dead proxy
# http://127.0.0.1:9), with NOT_CRAN=true and without TEST_INSTALLATION, and
# with this checkout installed into a temporary library that comes first in
# R_LIBS and that RAVE_TEST_LIBRARY names, for the tests that start an R of
# their own. Every part runs to its end, then the starter names the tests that
# failed and ends with status 1 if any did. Programs that the tests of a part
# left running are ended and named. On GitHub each part that failed becomes an
# annotation of the run, which everyone can read; its log needs a sign-in.
# There a part may take 40 minutes at most: when a job ends at a limit of its
# own, nothing tells what took so long.

# NOTE: OS-specific
# The system: .Platform cannot tell Linux from macOS
on_macos <- identical(Sys.info()[["sysname"]], "Darwin")
on_windows <- .Platform$OS.type == "windows"
on_linux <- identical(Sys.info()[["sysname"]], "Linux")
# The parts, in the order they run
parts <- c("common", "cli", "launcher", "macos", "windows", "linux")
args <- commandArgs(trailingOnly = TRUE)
if (!all(args %in% parts)) {
  message("Usage: Rscript installer/tests/starter.R [", paste(parts, collapse = "|"), " ...]")
  quit(save = "no", status = 2)
}
# NOTE: OS-specific
# Without names: the parts of this system
if (!length(args)) {
  args <- c("common", "cli", "launcher", if (on_macos) "macos", if (on_windows) "windows", if (on_linux) "linux")
}
wanted <- function(part) part %in% args

# The repository root, two folders above this script. Rscript writes a space
# in the script's path as "~+~".
script <- grep("^--file=", commandArgs(trailingOnly = FALSE), value = TRUE)[[1]]
script <- gsub("~+~", " ", sub("^--file=", "", script), fixed = TRUE)
tests_dir <- normalizePath(dirname(script), mustWork = TRUE)
root <- normalizePath(file.path(tests_dir, "..", ".."), mustWork = TRUE)
setwd(root)

on_github <- identical(Sys.getenv("GITHUB_ACTIONS"), "true")
time_limit <- if (on_github) 40 * 60 else 0
rscript <- file.path(R.home("bin"), "Rscript")
dead_proxy <- "http://127.0.0.1:9"
proxy_vars <- c("http_proxy", "https_proxy", "all_proxy",
                "HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY")
# What failed: for each part, by its name, the lines that name its tests
failed <- list()

say <- function(...) {
  cat("\n==>", ..., "\n")
  utils::flush.console()
}

# Runs `command` with the words `args`, with the variables in `set` set and
# those in `unset` unset, then puts this R's environment back. Its standard
# error can go to the file `errors`. Gives whether it ended with status 0
# (`passed`), whether time_limit stopped it (`stopped`), and the programs that
# its tests left running (`left`), which are ended: system2() would wait for
# them on Windows, without an end if one never ends.
run <- function(command, args, set = character(), unset = character(), errors = "") {
  names_all <- c(names(set), unset)
  old <- Sys.getenv(names_all, unset = NA, names = TRUE)
  on.exit({
    for (name in names_all) {
      if (is.na(old[[name]])) {
        Sys.unsetenv(name)
      } else {
        do.call(Sys.setenv, stats::setNames(list(old[[name]]), name))
      }
    }
  }, add = TRUE)
  if (length(set)) do.call(Sys.setenv, as.list(set))
  if (length(unset)) Sys.unsetenv(unset)
  mark <- ps::ps_mark_tree()
  on.exit(Sys.unsetenv(mark), add = TRUE)
  part <- processx::process$new(command, args, stdout = "", stderr = errors)
  part$wait(if (time_limit > 0) time_limit * 1000 else -1)
  stopped <- part$is_alive()
  running <- ps::ps_find_tree(mark)
  left <- vapply(running, function(program) {
    tryCatch(substr(gsub("[[:space:]]+", " ", paste(ps::ps_cmdline(program), collapse = " ")), 1L, 300L),
             error = function(e) "(one that has just ended)")
  }, "")
  if (length(running)) {
    say(if (stopped) "Stopped after the time limit, with these programs:" else "Ended the programs that ran on:")
    writeLines(left)
    for (program in running) try(ps::ps_kill(program), silent = TRUE)
  }
  list(passed = !stopped && identical(part$get_exit_status(), 0L), stopped = stopped, left = left)
}

# Keeps what the part `name` came to, a result of run(): `lines` name the tests
# that failed. On GitHub it says so at once, since a part after it may end the
# job; programs left running are a warning there when every test passed.
keep <- function(name, result, lines) {
  if (result$stopped) {
    lines <- c(sprintf("It took longer than %g minutes.", time_limit / 60), lines)
  }
  if (length(result$left)) {
    lines <- c(lines, "These programs ran on:", paste0("  ", result$left))
  }
  if (!result$passed) {
    failed[[name]] <<- lines
  }
  if (on_github && length(lines)) {
    annotate(if (result$passed) "warning" else "error", name, lines)
  }
}

# An annotation of the run on GitHub: in one line, of 4096 characters at most.
# When all is too much, the names, which have no space before them, and of the
# other lines the first that fit.
annotate <- function(kind, name, lines) {
  size <- nchar(lines) + 1L
  below <- startsWith(lines, " ")
  lines <- lines[!below | cumsum(size * below) <= 4000L - sum(size[!below])]
  text <- substr(paste(lines, collapse = "\n"), 1L, 4000L)
  cat("::", kind, " title=", name, "::", gsub("\n", "%0A", gsub("%", "%25", text, fixed = TRUE), fixed = TRUE), "\n", sep = "")
}

# ---- this checkout, in a temporary library ---------------------------------
lib <- tempfile("starter-lib-")
dir.create(lib)
install_log <- file.path(lib, "..", paste0(basename(lib), ".log"))
say("Installing this checkout into a temporary library")
status <- suppressWarnings(system2(
  file.path(R.home("bin"), "R"),
  c("CMD", "INSTALL", "--no-test-load", shQuote(paste0("--library=", lib)), shQuote(root)),
  stdout = install_log, stderr = install_log
))
if (!identical(as.integer(status), 0L)) {
  lines <- readLines(install_log)
  writeLines(lines)
  say("Failed: installing this checkout")
  if (on_github) annotate("error", "Installing this checkout", utils::tail(lines, 20L))
  quit(save = "no", status = 1)
}

r_libs <- paste(c(lib, Sys.getenv("R_LIBS")[nzchar(Sys.getenv("R_LIBS"))]), collapse = .Platform$path.sep)
# testthat gives up after the file with the 10th failure, unless told not to.
# On Windows an R that processx starts takes a pipe for a terminal, and testthat
# then writes its status line over and over: where this R has no terminal, cli
# is told that there is none.
r_set <- c(stats::setNames(rep(dead_proxy, length(proxy_vars)), proxy_vars),
           NOT_CRAN = "true", R_LIBS = r_libs, RAVE_TEST_LIBRARY = lib, TESTTHAT_MAX_FAILS = "Inf",
           if (!isatty(stdout())) c(R_CLI_DYNAMIC = "false", R_CLI_NUM_COLORS = "1"))
r_unset <- "TEST_INSTALLATION"

# Runs the R tests that `args` name (part.R) in an R of their own, as the part
# `name`, with the variables in `set` set as well
run_r <- function(name, args, set = character()) {
  say(name)
  names_file <- tempfile("starter-failed-")
  result <- run(rscript, c("installer/tests/part.R", args), set = c(r_set, RAVE_TEST_FAILED = names_file, set),
                unset = r_unset)
  keep(name, result, if (!result$passed) {
    if (file.exists(names_file)) readLines(names_file, encoding = "UTF-8") else "It ended early."
  })
  unlink(names_file)
}

# Runs Python's unittest as the part `name`. It writes only to standard error,
# which on GitHub goes through a file, for the names of the tests that failed;
# with the `verbose` arguments it names each test when it starts.
run_unittest <- function(name, python, args, ..., verbose) {
  if (on_github) args <- c(args, verbose)
  errors <- if (on_github) tempfile("starter-errors-") else ""
  result <- run(python, args, ..., errors = errors)
  lines <- character()
  if (on_github) {
    # Python writes a letter that is not ASCII in the system's encoding
    lines <- iconv(readLines(errors, warn = FALSE), "UTF-8", "UTF-8", sub = "?")
    writeLines(lines)
    unlink(errors)
  }
  said <- character()
  if (!result$passed) {
    # "FAIL: <test>", a line of dashes, the traceback, and what went wrong on
    # the first line after it that no space starts
    said <- unlist(lapply(grep("^(FAIL|ERROR): ", lines), function(at) {
      below <- grep("^[^ -]", lines[-seq_len(at)], value = TRUE)
      c(lines[[at]], paste0("  ", substr(utils::head(setdiff(below, "Traceback (most recent call last):"), 1L), 1L, 300L)))
    }))
    if (!length(said)) {
      # It ended before it could say which: its last lines
      said <- if (!on_github) "See its output." else c(
        grep("[.]{3} (FAIL|ERROR)$", lines, value = TRUE), "It ended early.",
        paste0("  ", substr(utils::tail(lines[nzchar(lines)], 5L), 1L, 300L))
      )
    }
  }
  keep(name, result, said)
}

# Runs the test files of `folder` whose names match `pattern`, each in an R of
# its own, with the variables in `set` set as well; `note` says in the output
# what is special about this run
run_files <- function(folder, pattern = "^test-.*[.]R$", set = character(), note = "") {
  for (file in list.files(file.path(tests_dir, folder), pattern = pattern, full.names = TRUE)) {
    run_r(paste0(folder, "/", basename(file), note), file, set)
  }
}

# ---- common -----------------------------------------------------------------
if (wanted("common")) {
  run_r("common/", "common")
}

# ---- cli: test-cli*.R in one R, then the `rave`s, one R each -----------------
if (wanted("cli")) {
  run_r("cli/ (test-cli*.R)", c("cli", "cli"))
  # NOTE: OS-specific
  # The soft-retired bash script only when asked for: no promise that it passes
  if (on_macos && identical(Sys.getenv("RAVE_TEST_COMMAND"), "bash")) {
    run_files("cli", "^test-rave[.]R$", c(RAVE_TEST_COMMAND = "bash"), " (the soft-retired bash script)")
  }
  if (on_macos || on_windows || on_linux) {
    run_files("cli", "^test-rave[.]R$", c(RAVE_TEST_COMMAND = "python"), " (the front in Python)")
  } else {
    say("Skipped cli/test-rave.R (neither macOS, Windows nor Linux)")
  }
  if (on_macos) {
    run_files("cli", "^test-rave-cli[.]R$")
  }
}

# ---- launcher: launcher/ in one R, then launcher 2's Django tests ------------
if (wanted("launcher")) {
  run_r("launcher/", "launcher")
  python <- Sys.getenv("RAVE_TEST_PYTHON")
  # NOTE: OS-specific
  # Else RAVE's Python, where the installer of this system puts it
  if (!nzchar(python)) {
    python <- if (on_linux) {
      "/opt/rave/ExternBin/conda/envs/rave-rpymat-conda-env/bin/python"
    } else {
      "/Applications/rave/ExternBin/conda/envs/rave-rpymat-conda-env/bin/python"
    }
  }
  if (file.exists(python)) {
    say(sprintf("launcher 2's Django tests (%s)", python))
    # The launcher's settings refuse to run its tests without a scratch
    # RAVE_LAUNCHER2_HOME; the other RAVE_LAUNCHER2_* values of the shell
    # stay out
    launcher_home <- tempfile("starter-launcher2-home-")
    dir.create(launcher_home)
    old_wd <- setwd(file.path(root, "inst", "launcher2"))
    run_unittest("launcher 2's Django tests", python, c("-B", "-E", "-s", "manage.py", "test", "launcher"),
                 set = c(RAVE_LAUNCHER2_HOME = launcher_home),
                 unset = c(proxy_vars, "RAVE_LAUNCHER2_ASSETS", "RAVE_LAUNCHER2_CADDY",
                           "RAVE_LAUNCHER2_COMMENTS", "RAVE_LAUNCHER2_RAVE",
                           "RAVE_LAUNCHER2_TIME_ZONE", "RAVE_LAUNCHER2_VANILLA_COMMENTS"),
                 verbose = c("--verbosity", "2"))
    setwd(old_wd)
    unlink(launcher_home, recursive = TRUE)
  } else {
    say(sprintf("Skipped launcher 2's Django tests: no Python at %s (set RAVE_TEST_PYTHON)", python))
  }
}

# ---- macos: the files in macos/, one R each ---------------------------------
# NOTE: OS-specific
if (wanted("macos")) {
  if (on_macos) {
    run_files("macos")
  } else {
    say("Skipped macos/ (not macOS)")
  }
}

# ---- windows: Python's unittest in windows/ --------------------------------
# NOTE: OS-specific
if (wanted("windows")) {
  python <- Sys.getenv("RAVE_TEST_PYTHON")
  if (!nzchar(python)) {
    python <- "python"
  }
  if (!on_windows) {
    say("Skipped windows/ (not Windows)")
  } else if (!nzchar(Sys.which(python))) {
    say("Skipped windows/ (no Python: set RAVE_TEST_PYTHON)")
  } else {
    say("windows/")
    run_unittest("windows/", python, c("-B", "-m", "unittest", "discover", "-b", "-s", "installer/tests/windows"),
                 set = c(r_set, RAVE_TEST_RSCRIPT = paste0(rscript, ".exe")), unset = r_unset, verbose = "-v")
  }
}

# ---- linux: the files in linux/, one R each ---------------------------------
# NOTE: OS-specific
if (wanted("linux")) {
  if (on_linux) {
    run_files("linux")
  } else {
    say("Skipped linux/ (not Linux)")
  }
}

unlink(c(lib, install_log), recursive = TRUE)

if (length(failed)) {
  say("Failed:", paste(names(failed), collapse = ", "))
  for (name in names(failed)) {
    cat("\n", name, "\n", paste0("  ", failed[[name]], "\n"), sep = "")
  }
  quit(save = "no", status = 1)
}
say("Every test passed.")
