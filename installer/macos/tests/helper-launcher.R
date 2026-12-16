# Helpers for test-launcher-app.R and test-launcher-poll.R: the launcher app
# (inst/launcher) in this R, on this checkout's ravemanager.
#
# testthat sources every helper-*.R in this folder before the tests of any file
# here, testthat::test_file() on one file included (as CI runs them), so this
# file only defines functions. They use helper-fake-root.R's fake_root_state
# and fake_root_sources() when they are called.

# Skips the test without macOS or a package the launcher needs; otherwise
# loads this checkout's ravemanager
skip_without_launcher_packages <- function() {
  testthat::skip_if_not(identical(Sys.info()[["sysname"]], "Darwin"), "the launcher runs on macOS only")
  for (pkg in c("shiny", "shidashi", "processx", "httpuv", "later")) {
    # Loading shidashi can warn about its own imports (ellmer, S7); that is
    # this R's library, not the launcher
    suppressWarnings(requireNamespace(pkg, quietly = TRUE))
    testthat::skip_if_not_installed(pkg)
  }
  # The tests call ravemanager::: before any app environment exists, so this
  # checkout's ravemanager is loaded here, not left to the library's
  use_checkout_ravemanager()
}

# The repository's root
launcher_repo <- function() {
  normalizePath(file.path(fake_root_state$installer, "..", ".."))
}

# The launcher app's folder, inst/launcher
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
# sources them into each page's environment. shidashi reads its views
# (shidashi::card() reads views/card.html) from the launcher's folder, as it
# does when the launcher runs (R/launcher-app.R); without that root it would
# make and read a template of its own in R_user_dir("shidashi", "data").
launcher_app_env <- function() {
  use_checkout_ravemanager()
  shidashi::template_settings$set(root_path = launcher_source())
  env <- new.env(parent = globalenv())
  for (file in sort(list.files(file.path(launcher_source(), "R"), pattern = "\\.R$", full.names = TRUE))) {
    sys.source(file, envir = env)
  }
  env
}
