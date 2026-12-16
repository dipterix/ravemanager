# Tests for the launcher's one poll (inst/launcher/R/poll.R): the registry
# whose single loop in later's event loop runs the supervisor's round and
# what each page watches, once a second, and that no page keeps a timer of
# its own. How the pages use it is in test-launcher-app.R
# (shiny::testServer()). Run from the repository root:
# env -u TEST_INSTALLATION -u CI -u GITHUB_ACTIONS Rscript -e 'testthat::test_file("installer/macos/tests/test-launcher-poll.R", stop_on_failure = TRUE)'
#
# The registry's tests need later; the launcher's loop needs shiny, shidashi
# and processx too, and is skipped without them. CI runs each test file on
# its own, so the skip and loader helpers are those of test-launcher-app.R,
# repeated here: they load this checkout's ravemanager (the one
# helper-fake-root.R builds) and source the app's R/ files from inst/launcher.

library(testthat)

skip_without_launcher_packages <- function() {
  skip_if_not(identical(Sys.info()[["sysname"]], "Darwin"), "the launcher runs on macOS only")
  for (pkg in c("shiny", "shidashi", "processx", "httpuv", "later")) {
    # Loading shidashi can warn about its own imports (ellmer, S7); that is
    # this R's library, not the launcher
    suppressWarnings(requireNamespace(pkg, quietly = TRUE))
    skip_if_not_installed(pkg)
  }
  # The tests call ravemanager::: before any app environment exists, so this
  # checkout's ravemanager is loaded here, not left to the library's
  use_checkout_ravemanager()
}

launcher_repo <- function() {
  normalizePath(file.path(fake_root_state$installer, "..", ".."))
}

launcher_source <- function() {
  file.path(launcher_repo(), "inst", "launcher")
}

# This checkout's ravemanager in this R, from the library helper-fake-root.R
# builds, so the app's ravemanager::: calls reach the code under test
use_checkout_ravemanager <- function() {
  lib <- dirname(fake_root_sources()$ravemanager)
  loaded <- "ravemanager" %in% loadedNamespaces()
  if (loaded && !identical(
    normalizePath(getNamespaceInfo("ravemanager", "path")),
    normalizePath(file.path(lib, "ravemanager"))
  )) {
    unloadNamespace("ravemanager")
    loaded <- FALSE
  }
  if (!loaded) {
    loadNamespace("ravemanager", lib.loc = lib)
  }
  invisible(lib)
}

# The app's R/ files, sourced into an environment of their own as shidashi
# sources them into each page's environment
launcher_app_env <- function() {
  use_checkout_ravemanager()
  env <- new.env(parent = globalenv())
  for (file in sort(list.files(file.path(launcher_source(), "R"), pattern = "\\.R$", full.names = TRUE))) {
    sys.source(file, envir = env)
  }
  env
}

# R/poll.R alone, sourced the same way: the registry needs later only
poll_env <- function() {
  skip_if_not_installed("later")
  env <- new.env(parent = globalenv())
  sys.source(file.path(launcher_source(), "R", "poll.R"), envir = env)
  env
}

# Runs later's current loop for `seconds`, as shiny's does between requests
run_later_for <- function(seconds) {
  deadline <- Sys.time() + seconds
  repeat {
    later::run_now(timeoutSecs = 0.05)
    if (Sys.time() >= deadline) {
      break
    }
  }
  invisible()
}

# Where `pattern` is in the launcher's files (inst/launcher, but for
# shidashi's own www/shidashi): "<file>:<line>" once for each match
launcher_grep <- function(pattern, fixed = FALSE) {
  root <- launcher_source()
  files <- list.files(root, recursive = TRUE, all.files = TRUE)
  files <- files[!startsWith(files, "www/shidashi/")]
  found <- character()
  for (file in files) {
    lines <- suppressWarnings(readLines(file.path(root, file), warn = FALSE))
    matches <- regmatches(lines, gregexpr(pattern, lines, fixed = fixed, useBytes = TRUE))
    for (i in which(lengths(matches) > 0L)) {
      found <- c(found, rep(sprintf("%s:%d", file, i), length(matches[[i]])))
    }
  }
  found
}

# ---- the registry ----

test_that("add() registers a function and gives its id, remove() unregisters it, and size() counts them", {
  poll <- poll_env()$new_poll_registry()
  expect_identical(poll$size(), 0L)
  first <- poll$add(function() NULL)
  second <- poll$add(function() NULL, key = "second")
  expect_true(is.character(first) && length(first) == 1L && nzchar(first))
  expect_true(is.character(second) && length(second) == 1L && nzchar(second))
  expect_false(identical(first, second))
  expect_identical(poll$size(), 2L)
  poll$remove(first)
  expect_identical(poll$size(), 1L)
  # An id that is not registered (any more) is ignored
  poll$remove(first)
  poll$remove("no such id")
  expect_identical(poll$size(), 1L)
  # An id is never given twice, even after a removal
  third <- poll$add(function() NULL)
  expect_false(third %in% c(first, second))
  poll$remove(second)
  poll$remove(third)
  expect_identical(poll$size(), 0L)
  # Only a function can be registered
  expect_error(poll$add("not a function"))
  expect_identical(poll$size(), 0L)
})

test_that("run_once() calls each function once, in the order they were added", {
  poll <- poll_env()$new_poll_registry()
  seen <- character()
  for (name in c("first", "second", "third")) {
    local({
      called <- name
      poll$add(function() seen <<- c(seen, called))
    })
  }
  poll$run_once()
  expect_identical(seen, c("first", "second", "third"))
  poll$run_once()
  expect_identical(seen, rep(c("first", "second", "third"), 2))
})

test_that("an error calls on_error once, with the function's key, and the functions after it still run", {
  errors <- list()
  poll <- poll_env()$new_poll_registry(on_error = function(key, error) {
    errors[[length(errors) + 1L]] <<- list(key = key, message = conditionMessage(error))
  })
  seen <- character()
  poll$add(function() seen <<- c(seen, "before"))
  poll$add(function() stop("broken"), key = "the failing one")
  poll$add(function() seen <<- c(seen, "after"))
  # Without a key, its id names it
  unnamed <- poll$add(function() stop("no key"))
  poll$run_once()
  expect_identical(seen, c("before", "after"))
  expect_identical(errors, list(
    list(key = "the failing one", message = "broken"),
    list(key = unnamed, message = "no key")
  ))
  # An on_error that fails itself stops nothing either
  poll <- poll_env()$new_poll_registry(on_error = function(key, error) stop("on_error broken"))
  seen <- character()
  poll$add(function() stop("broken"))
  poll$add(function() seen <<- c(seen, "next"))
  expect_no_error(poll$run_once())
  expect_identical(seen, "next")
})

test_that("a function may remove itself, or one after it, while run_once() runs; one added then waits for the next round", {
  poll <- poll_env()$new_poll_registry()
  seen <- character()
  ids <- list()
  ids$self <- poll$add(function() {
    seen <<- c(seen, "self")
    poll$remove(ids$self)
  })
  ids$remover <- poll$add(function() {
    seen <<- c(seen, "remover")
    poll$remove(ids$later)
  })
  ids$later <- poll$add(function() seen <<- c(seen, "later"))
  ids$adder <- poll$add(function() {
    seen <<- c(seen, "adder")
    if (is.null(ids$added)) {
      ids$added <<- poll$add(function() seen <<- c(seen, "added"))
    }
  })
  poll$run_once()
  # The one removed earlier in the round is skipped; the one added runs from
  # the next round on
  expect_identical(seen, c("self", "remover", "adder"))
  expect_identical(poll$size(), 3L)
  seen <- character()
  poll$run_once()
  expect_identical(seen, c("remover", "adder", "added"))
})

test_that("start() twice gives one loop: a round every interval, the next scheduled after each round", {
  env <- poll_env()
  later::with_temp_loop({
    poll <- env$new_poll_registry(1)
    times <- numeric()
    poll$add(function() times <<- c(times, as.numeric(Sys.time())))
    started <- as.numeric(Sys.time())
    poll$start()
    poll$start()
    run_later_for(2.5)
    # One loop: a round a second, so two in 2.5 s; two loops would run twice
    # a second
    expect_gte(length(times), 1L)
    expect_lte(length(times), 2L)
    gaps <- diff(c(started, times))
    expect_true(all(gaps >= 0.95), info = paste(format(gaps), collapse = " "))
    poll$stop()
  })
})

test_that("stop() ends the loop: the round already scheduled does nothing and schedules nothing", {
  env <- poll_env()
  later::with_temp_loop({
    poll <- env$new_poll_registry(0.2)
    runs <- 0L
    poll$add(function() runs <<- runs + 1L)
    poll$start()
    run_later_for(0.7)
    expect_gte(runs, 1L)
    poll$stop()
    stopped_at <- runs
    run_later_for(1)
    expect_identical(runs, stopped_at)
    expect_true(later::loop_empty())

    # A stop() and a start() before the scheduled round comes: still one
    # loop, the old round does nothing
    poll <- env$new_poll_registry(1)
    times <- numeric()
    poll$add(function() times <<- c(times, as.numeric(Sys.time())))
    started <- as.numeric(Sys.time())
    poll$start()
    poll$stop()
    poll$start()
    run_later_for(2.5)
    expect_gte(length(times), 1L)
    expect_lte(length(times), 2L)
    gaps <- diff(c(started, times))
    expect_true(all(gaps >= 0.95), info = paste(format(gaps), collapse = " "))

    # A function that stops the loop during a round: no round after it
    poll$stop()
    run_later_for(1.2)
    poll <- env$new_poll_registry(0.2)
    runs <- 0L
    poll$add(function() {
      runs <<- runs + 1L
      poll$stop()
    })
    poll$start()
    run_later_for(1)
    expect_identical(runs, 1L)
    expect_true(later::loop_empty())
  })
})

# ---- the launcher's loop ----

test_that("the launcher's loop runs the supervisor's round once a second, and ends once ctx$stopping is TRUE", {
  skip_without_launcher_packages()
  app <- launcher_app_env()
  home <- withr::local_tempdir("launcher-poll-")
  ctx <- app$new_launcher_context(build = NULL, home = home, installer_profile = file.path(home, "none.dcf"))
  expect_identical(ctx$poll$size(), 0L)
  ticks <- numeric()
  supervisors <- list()
  # The supervisor's round, as a recorder (an expectation in it would fail
  # inside the poll's tryCatch(), so what it got is checked after the loop)
  app$supervisor_tick <- function(sup = NULL) {
    ticks <<- c(ticks, as.numeric(Sys.time()))
    supervisors[[length(supervisors) + 1L]] <<- sup
    invisible(TRUE)
  }
  later::with_temp_loop({
    started <- as.numeric(Sys.time())
    app$launcher_start_ticking(ctx)
    expect_identical(ctx$poll$size(), 1L)
    run_later_for(2.5)
    # Once a second, no longer every half second
    expect_gte(length(ticks), 1L)
    expect_lte(length(ticks), 2L)
    gaps <- diff(c(started, ticks))
    expect_true(all(gaps >= 0.95), info = paste(format(gaps), collapse = " "))
    # Each round is the launcher's supervisor's
    expect_true(all(vapply(supervisors, identical, TRUE, ctx$supervisor)))

    # The launcher has ended: the next round ends the loop, without a
    # supervisor's round (a change that waits must not start now)
    ctx$stopping <- TRUE
    seen <- length(ticks)
    run_later_for(1.5)
    expect_identical(length(ticks), seen)
    expect_true(later::loop_empty())
  })
})

test_that("a function that fails in the launcher's poll is logged once for each distinct error, by its key", {
  skip_without_launcher_packages()
  app <- launcher_app_env()
  home <- withr::local_tempdir("launcher-poll-")
  ctx <- app$new_launcher_context(build = NULL, home = home, installer_profile = file.path(home, "none.dcf"))
  message <- "the first error"
  ctx$poll$add(function() stop(message), key = "probe")
  for (i in 1:3) {
    ctx$poll$run_once()
  }
  message <- "the second error"
  for (i in 1:2) {
    ctx$poll$run_once()
  }
  log <- file.path(home, "Library", "Logs", "RAVE", "Launcher", "launcher.log")
  warnings <- grep(" WARN  ", readLines(log), value = TRUE, fixed = TRUE)
  expect_identical(sum(grepl("the probe poll failed: the first error", warnings, fixed = TRUE)), 1L, info = warnings)
  expect_identical(sum(grepl("the probe poll failed: the second error", warnings, fixed = TRUE)), 1L, info = warnings)
  expect_length(warnings, 2L)
})

# ---- no other timer ----

test_that("no page keeps a timer of its own: inst/launcher has one later::later call, in R/poll.R", {
  timers <- launcher_grep("invalidateLater|reactivePoll|reactiveTimer")
  expect_identical(timers, character(), info = paste(timers, collapse = "\n"))
  calls <- launcher_grep("later::later", fixed = TRUE)
  expect_length(calls, 1L)
  expect_match(calls, "^R/poll[.]R:[0-9]+$")
})
