# Runs one part of the R tests, for starter.R, which sets its environment:
#
#   Rscript installer/tests/part.R <folder> [<start>]     the tests of installer/tests/<folder>
#                                                         (common, cli or launcher), or those
#                                                         whose file names start with
#                                                         test-<start>, with this checkout's
#                                                         ravemanager loaded
#   Rscript installer/tests/part.R <file>                 one file, of cli/, macos/ or linux/
#
# The tests of a folder get the helpers of common/ (its helper-*.R), and not those of their own
# folder, which are for the files run one by one: the tests of `rave` (cli/test-rave.R), of
# macOS, and of `rave service` on Linux (linux/test-service.R). On Windows they also get a
# scratch user folder (below).
#
# Ends with status 1 when a test failed, and then writes the ones that did into the file
# RAVE_TEST_FAILED names: for each its place and name, and below that what it says first. Until
# then that file names the test that runs, and those that failed so far, for the case that R does
# not get to the end.

tell <- function(lines) {
  writeLines(enc2utf8(lines), Sys.getenv("RAVE_TEST_FAILED"), useBytes = TRUE)
}
options(error = function() {
  tell(c("It ended early.", paste0("  ", strsplit(geterrmessage(), "\n", fixed = TRUE)[[1]])))
  quit(save = "no", status = 1)
})

is_failure <- function(result) inherits(result, c("expectation_failure", "expectation_error"))

# The first `n` lines of what a failure says
says <- function(failure, n) {
  lines <- strsplit(cli::ansi_strip(conditionMessage(failure)), "\n", fixed = TRUE)[[1]]
  paste0("  ", substr(utils::head(lines[nzchar(lines)], n), 1L, 200L))
}

NowReporter <- R6::R6Class("NowReporter", inherit = testthat::Reporter, public = list(
  file = "",
  failed = character(),
  start_file = function(name) self$file <- name,
  start_test = function(context, test) {
    tell(c("It did not get past this test.", paste0("  ", self$file, " ", test), self$failed))
  },
  add_result = function(context, test, result) {
    name <- paste("It failed before that:", self$file, test)
    if (is_failure(result) && !name %in% self$failed) {
      self$failed <- c(self$failed, name, says(result, 5L))
    }
  }
))
# testthat looks reporters up by their names
reporters <- c(testthat::default_reporter(), "now")

args <- commandArgs(trailingOnly = TRUE)
if (grepl("[.]R$", args[[1]])) {
  results <- testthat::test_file(args[[1]], stop_on_failure = FALSE, reporter = reporters)
} else {
  pkgload::load_all(".", quiet = TRUE, helpers = FALSE)
  env <- testthat::test_env("ravemanager")
  testthat::source_test_helpers("installer/tests/common", env)
  # On Windows, a scratch user folder for the whole test run. RAVE's folders and R's own are
  # there in %LOCALAPPDATA% and %APPDATA%, which a test that forgets to set them would otherwise
  # take from the account that runs the tests. (On macOS a test sets HOME, and the tests of
  # `rave` set it for all they run.)
  if (env$test_on_windows()) {
    do.call(Sys.setenv, as.list(env$home_vars(env$cli_test_home())))
  }
  results <- testthat::test_dir(
    file.path("installer/tests", args[[1]]), filter = if (length(args) > 1L) paste0("^", args[[2]]),
    env = env, load_helpers = FALSE, package = "ravemanager", load_package = "none",
    stop_on_failure = FALSE, reporter = reporters
  )
}

failed <- character()
for (test in results) {
  bad <- Filter(is_failure, test$results)
  if (length(bad)) {
    failed <- c(
      failed,
      paste0(paste(c(test$file, as.integer(bad[[1]]$srcref)[1]), collapse = ":"), " ",
             if (length(test$test) && !is.na(test$test)) test$test else "outside of a test",
             if (length(bad) > 1L) sprintf(" (%d times)", length(bad))),
      says(bad[[1]], 8L)
    )
  }
}
if (length(failed)) {
  tell(failed)
  quit(save = "no", status = 1)
}
