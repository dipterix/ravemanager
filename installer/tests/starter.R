# Starts the tests of RAVE's installer and launchers. R CMD check never runs
# them: installer/ is in .Rbuildignore. From the repository root:
#
#   Rscript installer/tests/starter.R installer    (npm run test:installer)
#   Rscript installer/tests/starter.R launcher     (npm run test:launcher)
#
# installer: the tests in common/ except the launcher ones, in one R with this
#   checkout's ravemanager loaded (as testthat::test_local() does). Then, each
#   file in an R of its own, cli/, the tests of the `rave` command, on macOS for
#   the bash script and again for the front in Python, which Windows has; and
#   macos/, on macOS only. On Windows then windows/, the tests of its build and
#   setup program, with the Python named in RAVE_TEST_PYTHON, else the one on
#   PATH (fixtures.py says what else some of them need).
# launcher: the launcher tests in common/ (test-launcher*.R) the same way,
#   then launcher 2's Django tests (inst/launcher2, in a scratch
#   RAVE_LAUNCHER2_HOME) with the Python named in RAVE_TEST_PYTHON, else
#   RAVE's Python in /Applications/rave; skipped when there is neither.
#
# The R tests run offline (every download goes to the dead proxy
# http://127.0.0.1:9), with NOT_CRAN=true and without TEST_INSTALLATION, and
# with this checkout installed into a temporary library that comes first in
# R_LIBS and that RAVE_TEST_LIBRARY names, for the tests that start an R of
# their own. Every part runs, then the starter names what failed and ends with
# status 1 if anything did.

args <- commandArgs(trailingOnly = TRUE)
target <- if (length(args)) args[[1]] else ""
if (!target %in% c("installer", "launcher")) {
  message("Usage: Rscript installer/tests/starter.R installer|launcher")
  quit(save = "no", status = 2)
}

# The repository root, two folders above this script. Rscript writes a space
# in the script's path as "~+~".
script <- grep("^--file=", commandArgs(trailingOnly = FALSE), value = TRUE)[[1]]
script <- gsub("~+~", " ", sub("^--file=", "", script), fixed = TRUE)
tests_dir <- normalizePath(dirname(script), mustWork = TRUE)
root <- normalizePath(file.path(tests_dir, "..", ".."), mustWork = TRUE)
setwd(root)

rscript <- file.path(R.home("bin"), "Rscript")
dead_proxy <- "http://127.0.0.1:9"
proxy_vars <- c("http_proxy", "https_proxy", "all_proxy",
                "HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY")
failed <- character()

say <- function(...) {
  cat("\n==>", ..., "\n")
  utils::flush.console()
}

# Runs `command args` with the variables in `set` set and those in `unset`
# unset, then puts this R's environment back. TRUE when it exits with 0.
run <- function(command, args, set = character(), unset = character()) {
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
  status <- suppressWarnings(system2(command, args))
  identical(as.integer(status), 0L)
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
  cat(readLines(install_log), sep = "\n")
  say("Failed: installing this checkout")
  quit(save = "no", status = 1)
}

r_libs <- paste(c(lib, Sys.getenv("R_LIBS")[nzchar(Sys.getenv("R_LIBS"))]), collapse = .Platform$path.sep)
r_set <- c(stats::setNames(rep(dead_proxy, length(proxy_vars)), proxy_vars),
           NOT_CRAN = "true", R_LIBS = r_libs, RAVE_TEST_LIBRARY = lib)
r_unset <- "TEST_INSTALLATION"

# ---- the tests in common/ ---------------------------------------------------
common_code <- paste(
  "args <- commandArgs(TRUE)",
  "pkgload::load_all(args[[1]], quiet = TRUE, helpers = FALSE)",
  "testthat::test_dir(args[[2]], filter = '^launcher', invert = args[[3]] == 'installer',",
  "  package = 'ravemanager', load_package = 'none', stop_on_failure = TRUE)",
  sep = "\n"
)
common_dir <- file.path(tests_dir, "common")
say(sprintf("common/ (%s)", if (target == "installer") "all but the launcher tests" else "the launcher tests"))
if (!run(rscript, c("-e", shQuote(common_code), shQuote(root), shQuote(common_dir), target),
         set = r_set, unset = r_unset)) {
  failed <- c(failed, "common/")
}

# ---- installer: the files in cli/ and macos/, one R each -------------------
# Runs the test files of `folder`, with the variables in `set` set as well;
# `note` says in the output what is special about this run
run_files <- function(folder, set = character(), note = "") {
  for (file in list.files(file.path(tests_dir, folder), pattern = "^test-.*[.]R$", full.names = TRUE)) {
    part <- paste0(folder, "/", basename(file), note)
    say(part)
    if (!run(rscript, c("-e", shQuote("testthat::test_file(commandArgs(TRUE)[[1]], stop_on_failure = TRUE)"),
                        shQuote(file)),
             set = c(r_set, set), unset = r_unset)) {
      failed <<- c(failed, part)
    }
  }
}

if (target == "installer") {
  on_macos <- identical(Sys.info()[["sysname"]], "Darwin")
  if (on_macos) {
    run_files("cli", c(RAVE_TEST_COMMAND = "bash"), " (the bash script)")
  }
  if (on_macos || .Platform$OS.type == "windows") {
    run_files("cli", c(RAVE_TEST_COMMAND = "python"), " (the front in Python)")
  } else {
    say("Skipped cli/ (neither macOS nor Windows)")
  }
  if (on_macos) {
    run_files("macos")
  } else {
    say("Skipped macos/ (not macOS)")
  }
  python <- Sys.getenv("RAVE_TEST_PYTHON")
  if (!nzchar(python)) {
    python <- "python"
  }
  if (.Platform$OS.type != "windows") {
    say("Skipped windows/ (not Windows)")
  } else if (!nzchar(Sys.which(python))) {
    say("Skipped windows/ (no Python: set RAVE_TEST_PYTHON)")
  } else {
    say("windows/")
    if (!run(python, c("-B", "-m", "unittest", "discover", "-b", "-s", "installer/tests/windows"),
             set = c(r_set, RAVE_TEST_RSCRIPT = paste0(rscript, ".exe")), unset = r_unset)) {
      failed <- c(failed, "windows/")
    }
  }
}

# ---- launcher: launcher 2's Django tests -----------------------------------
if (target == "launcher") {
  python <- Sys.getenv("RAVE_TEST_PYTHON")
  if (!nzchar(python)) {
    python <- "/Applications/rave/ExternBin/conda/envs/rave-rpymat-conda-env/bin/python"
  }
  if (file.exists(python)) {
    say(sprintf("launcher 2's Django tests (%s)", python))
    # The launcher's settings refuse to run its tests without a scratch
    # RAVE_LAUNCHER2_HOME; the other RAVE_LAUNCHER2_* values of the shell
    # stay out
    launcher_home <- tempfile("starter-launcher2-home-")
    dir.create(launcher_home)
    old_wd <- setwd(file.path(root, "inst", "launcher2"))
    if (!run(python, c("-B", "-E", "-s", "manage.py", "test", "launcher"),
             set = c(RAVE_LAUNCHER2_HOME = launcher_home),
             unset = c(proxy_vars, "RAVE_LAUNCHER2_ASSETS", "RAVE_LAUNCHER2_CADDY",
                       "RAVE_LAUNCHER2_COMMENTS", "RAVE_LAUNCHER2_RAVE",
                       "RAVE_LAUNCHER2_TIME_ZONE", "RAVE_LAUNCHER2_VANILLA_COMMENTS"))) {
      failed <- c(failed, "launcher 2's Django tests")
    }
    setwd(old_wd)
    unlink(launcher_home, recursive = TRUE)
  } else {
    say(sprintf("Skipped launcher 2's Django tests: no Python at %s (set RAVE_TEST_PYTHON)", python))
  }
}

unlink(c(lib, install_log), recursive = TRUE)
if (length(failed)) {
  say("Failed:", paste(failed, collapse = ", "))
  quit(save = "no", status = 1)
}
say("Every test passed.")
