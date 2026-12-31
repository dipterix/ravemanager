test_that("install() returns TRUE when the installation finishes", {
  local_mocked_bindings(install_internal = function(...) invisible())
  expect_true(install(allow_cache = TRUE))
})

test_that("install() returns FALSE when the installation fails", {
  local_mocked_bindings(install_internal = function(...) stop("boom"))
  expect_false(suppressMessages(install(allow_cache = TRUE)))
})

test_that("the last step of an update takes the newest sources, or ready-made packages from pak in the installer's build on Windows", {
  withr <- asNamespace("withr")
  withr$local_envvar(RAVE_PKG_PROFILE = "/rave/profiles/default.dcf", R_USER_CACHE_DIR = NA)
  withr$local_options(ravemanager.nightly = NULL)
  asked <- list()
  nothing <- function(...) NULL
  local_mocked_bindings(
    assert_r_version = nothing, try_setup_pak = nothing, clear_uninstalled = nothing,
    installer_unload_packages = nothing, set_timestamp = nothing,
    get_mirror = function(...) "/repo", get_libpaths = function(...) "/lib", is_installed = function(...) TRUE,
    install_packages = function(pkgs, type, use_pak = TRUE, newest = FALSE, ...) {
      asked[[length(asked) + 1L]] <<- list(type = type, use_pak = use_pak, newest = newest)
    }
  )
  steps <- function(code) {
    asked <<- list()
    suppressMessages(code)
    asked
  }
  first <- list(type = "binary", use_pak = TRUE, newest = FALSE)
  expect_identical(steps(as_macos(install_internal(finalize = FALSE))),
                   list(first, list(type = "source", use_pak = FALSE, newest = TRUE)))
  expect_identical(steps(as_windows(install_internal(finalize = FALSE))),
                   list(first, list(type = "binary", use_pak = TRUE, newest = TRUE)))
})

test_that("install_packages() asks pak for the packages that need an update, for the newest version only with `newest`", {
  skip_if_not_installed("pak")
  withr <- asNamespace("withr")
  withr$local_envvar(R_USER_CONFIG_DIR = file.path(cli_test_home(), "config"))
  withr$local_options(repos = getOption("repos"))
  asked <- list()
  local_mocked_bindings(
    package_needs_update = function(pkg, ...) !identical(pkg, "current"),
    pak_install = function(pkgs, ...) asked <<- list(pkgs = pkgs, ...),
    report_system_requirements = function(...) invisible()
  )
  installs <- function(...) {
    suppressMessages(install_packages(c("old", "current", "gone"), lib = "/lib", repos = c(R = "/repo"), force = FALSE, ...))
    asked
  }
  expect_identical(installs(type = "binary"),
                   list(pkgs = c("any::old", "any::gone"), lib = "/lib", upgrade = FALSE, newest = FALSE))
  expect_identical(installs(type = "binary", newest = TRUE),
                   list(pkgs = c("old", "gone"), lib = "/lib", upgrade = FALSE, newest = TRUE))
})

test_that("on Linux install_packages() asks Posit Package Manager for ready-made packages, and first says which Ubuntu packages are missing", {
  skip_if_not_installed("pak")
  withr <- asNamespace("withr")
  withr$local_envvar(R_USER_CONFIG_DIR = file.path(cli_test_home(), "config"))
  withr$local_options(repos = getOption("repos"), HTTPUserAgent = "before")
  agents <- character()
  reports <- list()
  local_mocked_bindings(
    pak_install = function(pkgs, ...) agents <<- c(agents, getOption("HTTPUserAgent")),
    report_system_requirements = function(packages, repos) reports[[length(reports) + 1L]] <<- list(packages, repos)
  )
  local_mocked_bindings(repo_get = function(...) data.frame(name = character(), url = character()), .package = "pak")
  suppressMessages(as_linux(install_packages("xml2", lib = "/lib", repos = c(R = "/repo"))))
  expect_identical(agents, p3m_user_agent())
  expect_identical(getOption("HTTPUserAgent"), "before")
  expect_identical(reports, list(list("xml2", c(R = "/repo"))))
  # install_internal() says it once for all the packages of an update
  suppressMessages(as_linux(install_packages("xml2", lib = "/lib", repos = c(R = "/repo"), check_system = FALSE)))
  expect_length(reports, 1L)
  # Other systems keep R's own user agent
  agents <- character()
  suppressMessages(as_macos(install_packages("xml2", lib = "/lib", repos = c(R = "/repo"))))
  expect_identical(agents, "before")
})

test_that("on Linux add_r_package() asks Posit Package Manager for ready-made packages, for that call only", {
  skip_if_not_installed("pak")
  withr <- asNamespace("withr")
  withr$local_options(repos = getOption("repos"), HTTPUserAgent = "before")
  agents <- character()
  local_mocked_bindings(pak_install = function(pkg, ...) agents <<- c(agents, getOption("HTTPUserAgent")))
  local_mocked_bindings(repo_get = function(...) data.frame(name = character(), url = character()), .package = "pak")
  as_linux(add_r_package("xml2", lib = "/lib", repos = c(R = "/repo")))
  as_macos(add_r_package("xml2", lib = "/lib", repos = c(R = "/repo")))
  expect_identical(agents, c(p3m_user_agent(), "before"))
  expect_identical(getOption("HTTPUserAgent"), "before")
})

test_that("R used directly on Linux says once per update which Ubuntu packages are missing", {
  withr <- asNamespace("withr")
  withr$local_envvar(RAVE_PKG_PROFILE = NA, R_USER_CACHE_DIR = NA)
  withr$local_options(ravemanager.nightly = NULL)
  reports <- list()
  checks <- logical()
  nothing <- function(...) NULL
  local_mocked_bindings(
    assert_r_version = nothing, try_setup_pak = nothing, clear_uninstalled = nothing,
    installer_unload_packages = nothing, set_timestamp = nothing,
    get_mirror = function(...) "/repo", get_libpaths = function(...) "/lib", is_installed = function(...) TRUE,
    install_packages = function(pkgs, ..., check_system = TRUE) checks <<- c(checks, check_system),
    report_system_requirements = function(packages, repos) reports[[length(reports) + 1L]] <<- list(packages, repos)
  )
  suppressMessages(as_linux(install_internal(finalize = FALSE)))
  expect_identical(reports, list(list(update_rave_packages(), "/repo")))
  expect_true(length(checks) > 0L)
  expect_false(any(checks))
})

test_that("add_shortcuts() on macOS points to `rave start` and touches nothing", {
  touched <- character()
  stub <- function(name) {
    function(...) {
      touched <<- c(touched, name)
      invisible(FALSE)
    }
  }
  f <- add_shortcuts
  environment(f) <- list2env(list(
    get_os = function() { "darwin" },
    dir.create = stub("dir.create"),
    dir.exists = function(...) { FALSE },
    file.copy = stub("file.copy"),
    unlink = stub("unlink"),
    Sys.chmod = stub("Sys.chmod"),
    system = stub("system")
  ), parent = environment(add_shortcuts))

  expect_message(f(), "rave start")
  expect_length(touched, 0)
})

test_that("rave-upgrade.R installs ravemanager from the RAVE repository", {
  script <- system.file("shell/rave-upgrade.R", package = "ravemanager")
  install_call <- parse(script)[[1]]

  # Evaluating the old code changed this option, so put it back
  saved_repos <- getOption("repos")
  repos <- eval(install_call$repos, envir = baseenv())
  options(repos = saved_repos)

  expect_type(repos, "character")
  expect_true("https://rave-ieeg.r-universe.dev" %in% repos)
})
