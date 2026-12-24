# `rave info` and the lists (R/cli-info.R). Readers are mocked or given
# scratch folders, so no test depends on what the owner has installed, and
# nothing here signals a process.

skip_on_os("windows")

# A fake ctx: a build folder with a library and BUILD/UPDATED, under a path
# with a space
info_ctx <- function(json = FALSE) {
  root <- file.path(cli_test_home(), "apps rave")
  build <- file.path(root, "r4.5")
  dir.create(file.path(build, "library"), recursive = TRUE)
  writeLines(c("BuildId: test-build-0000", "RVersion: 4.5.1", "Date: 2026-01-02"), file.path(build, "BUILD"))
  writeLines(c("Updated: 2026-12-01T10:00:00+00:00", "UpdatedBy: someone", "Change: update"),
             file.path(build, "UPDATED"))
  home <- file.path(cli_test_home(), "home with space")
  dir.create(home)
  list(
    root = root, script = file.path(build, "bin", "rave"), build = build,
    paths = ravemanager:::rave_paths(home = home), profile_given = "/p/profile.dcf",
    json = json, owner = "someone"
  )
}

# stdout lines and status of a handler
run_info <- function(handler, words, ctx, options = character()) {
  ctx$json <- ctx$json || identical(unname(options["json"]), "true")
  lines <- utils::capture.output(status <- handler(words, options, ctx))
  list(lines = lines, status = status)
}

parse_json <- function(lines) {
  asNamespace("jsonlite")$fromJSON(paste(lines, collapse = "\n"), simplifyVector = FALSE)
}

# A library with two fake packages, and a Python environment with a conda
# record and a pip dist-info
fake_library <- function() {
  lib <- file.path(cli_test_home(), "lib")
  for (pkg in c("beta", "alpha")) {
    dir.create(file.path(lib, pkg), recursive = TRUE)
    writeLines(c(paste("Package:", pkg), "Version: 1.2.3"), file.path(lib, pkg, "DESCRIPTION"))
  }
  dir.create(file.path(lib, "notapkg"))
  lib
}
fake_python <- function() {
  env <- file.path(cli_test_home(), "env")
  dir.create(file.path(env, "conda-meta"), recursive = TRUE)
  file.create(file.path(env, "conda-meta", c("numpy-1.26.4-py311_0.json", "scipy-1.11.0-py311_1.json")))
  dist <- file.path(env, "lib", "python3.11", "site-packages", "tqdm-4.66.1.dist-info")
  dir.create(dist, recursive = TRUE)
  writeLines("pip", file.path(dist, "INSTALLER"))
  env
}

test_that("library_packages() and python_packages() list names, versions and installers", {
  lib <- fake_library()
  packages <- ravemanager:::library_packages(lib)
  expect_identical(packages$Package, c("alpha", "beta"))
  expect_identical(packages$Version, c("1.2.3", "1.2.3"))
  expect_null(attr(packages, "problem"))
  # an unreadable version is "" and named in the problem
  writeLines("", file.path(lib, "beta", "DESCRIPTION"))
  packages <- ravemanager:::library_packages(lib)
  expect_identical(packages$Version, c("1.2.3", ""))
  expect_identical(attr(packages, "problem"), "Could not read the version of beta.")

  env <- fake_python()
  python <- ravemanager:::python_packages(env)
  expect_identical(python$Package, c("numpy", "scipy", "tqdm"))
  expect_identical(python$Version, c("1.26.4", "1.11.0", "4.66.1"))
  expect_identical(python$Installer, c("conda", "conda", "pip"))
  expect_null(ravemanager:::python_packages(""))
  expect_null(ravemanager:::python_packages(file.path(env, "nope")))
})

test_that("package list names the target, who may change it and its packages; --json", {
  skip_if_not_installed("jsonlite")
  ctx <- info_ctx()
  lib <- fake_library()
  env <- fake_python()
  testthat::local_mocked_bindings(
    cli_profile_path = function(ctx) "/p/profile.dcf",
    profile_targets = function(path) c(library = lib, python = env, data = "", conda_env = "")
  )
  out <- run_info(ravemanager:::cli_package_list, character(), ctx)
  expect_identical(out$status, 0L)
  expect_identical(out$lines[1:3], c(paste("Target:", lib), "Shared: no", "Locked:"))
  expect_identical(out$lines[4], "Package  Version")
  expect_identical(out$lines[5:6], c("alpha    1.2.3", "beta     1.2.3"))

  out <- run_info(ravemanager:::cli_package_list, character(), ctx, c(python = "true"))
  expect_true(any(out$lines == "tqdm     4.66.1   pip"))

  # the build's own library, which this account cannot write
  shared <- file.path(ctx$build, "library")
  Sys.chmod(shared, "0555")
  on.exit(Sys.chmod(shared, "0755"), add = TRUE)
  skip_if(file.access(shared, 2L) == 0L, "running as a user who can write anywhere")
  testthat::local_mocked_bindings(
    profile_targets = function(path) c(library = shared, python = "", data = "", conda_env = "")
  )
  out <- run_info(ravemanager:::cli_package_list, character(), ctx, c(json = "true"))
  parsed <- parse_json(out$lines)
  expect_true(parsed$shared)
  expect_true(parsed$locked)
  expect_identical(parsed$lock_reason, "Only an administrator can change what every account shares.")
  out <- run_info(ravemanager:::cli_package_list, character(), ctx, c(python = "true", json = "true"))
  parsed <- parse_json(out$lines)
  expect_identical(parsed$lock_reason, ravemanager:::no_pkg_python_message)
  expect_length(parsed$packages, 0L)
})

test_that("a package list of a folder this account cannot write says so", {
  ctx <- info_ctx()
  lib <- fake_library()
  Sys.chmod(lib, "0555")
  on.exit(Sys.chmod(lib, "0755"), add = TRUE)
  skip_if(file.access(lib, 2L) == 0L, "running as a user who can write anywhere")
  testthat::local_mocked_bindings(
    cli_profile_path = function(ctx) "/p/profile.dcf",
    profile_targets = function(path) c(library = lib, python = "", data = "", conda_env = "")
  )
  out <- run_info(ravemanager:::cli_package_list, character(), ctx)
  expect_identical(out$lines[3], sprintf("Locked: This account cannot write %s.", lib))
})

test_that("package missing lists what additions.dcf names and the library lacks", {
  skip_if_not_installed("jsonlite")
  ctx <- info_ctx()
  lib <- fake_library()
  dir.create(file.path(ctx$root, "profiles"))
  ravemanager:::record_additions(
    file.path(ctx$root, "profiles", "additions.dcf"),
    c("r-alpha", "r-gone", "py-numpy", "pip-requests"), "test-build-0000"
  )
  testthat::local_mocked_bindings(
    cli_profile_path = function(ctx) "/p/profile.dcf",
    profile_targets = function(path) c(library = lib, python = "", data = "", conda_env = "")
  )
  out <- run_info(ravemanager:::cli_package_missing, character(), ctx)
  expect_identical(out$status, 0L)
  expect_identical(out$lines, c(
    "Package       Note", "r-gone", "py-numpy      waits for Python", "pip-requests  waits for Python"
  ))
  out <- run_info(ravemanager:::cli_package_missing, character(), ctx, c(json = "true"))
  parsed <- parse_json(out$lines)
  expect_false(parsed$python)
  expect_identical(vapply(parsed$missing, function(x) x$package, ""), c("r-gone", "py-numpy", "pip-requests"))
  expect_identical(vapply(parsed$missing, function(x) x$waits_for_python, TRUE), c(FALSE, TRUE, TRUE))
})

test_that("template list marks offered, installed and default", {
  skip_if_not_installed("jsonlite")
  ctx <- info_ctx()
  data <- file.path(cli_test_home(), "data")
  dir.create(file.path(data, "R", "rpyANTs", "templates", "MNI"), recursive = TRUE)
  testthat::local_mocked_bindings(
    cli_profile_path = function(ctx) "/p/profile.dcf",
    profile_targets = function(path) c(library = "", python = "", data = data, conda_env = ""),
    offered_template_names = function() list(threebrain = c("N27", "fsaverage"), ants = c("MNI", "OASIS")),
    installed_template_subjects = function(path) "N27",
    read_profile = function(path) list(threeBrain = list(template_subject = "N27"))
  )
  out <- run_info(ravemanager:::cli_template_list, character(), ctx)
  expect_identical(out$status, 0L)
  expect_identical(out$lines, c(
    "Name       Kind        Offered  Installed  Default",
    "N27        threeBrain  yes      yes        yes",
    "fsaverage  threeBrain  yes      no         no",
    "MNI        ANTs        yes      yes",
    "OASIS      ANTs        yes      no"
  ))
  out <- run_info(ravemanager:::cli_template_list, character(), ctx, c(json = "true"))
  parsed <- parse_json(out$lines)
  expect_identical(unlist(parsed$threebrain$offered), c("N27", "fsaverage"))
  expect_identical(unlist(parsed$threebrain$installed), "N27")
  expect_identical(parsed$threebrain$default, "N27")
  expect_identical(unlist(parsed$ants$installed), "MNI")
})

test_that("installed_modules() keeps modules.yaml's order and skips hidden ones", {
  skip_if_not_installed("yaml")
  dir <- file.path(cli_test_home(), "mods")
  for (id in c("a_mod", "b_mod", "c_mod", "d_mod", "no_entry")) {
    dir.create(file.path(dir, "modules", id), recursive = TRUE)
  }
  writeLines(c(
    "groups:", "  g1:", "    order: 1", "  g2:", "    order: 2",
    "modules:",
    "  a_mod: {label: Alpha, group: g2, order: 1}",
    "  b_mod: {label: Beta, group: g1, order: 2}",
    "  c_mod: {label: Gamma, hidden: true, order: 0}",
    "  d_mod: {label: Delta, group: g1, order: 1}",
    "  gone_mod: {label: Gone, order: 1}"
  ), file.path(dir, "modules.yaml"))
  modules <- ravemanager:::installed_modules(dir)
  expect_identical(modules$id, c("d_mod", "b_mod", "a_mod"))
  expect_identical(modules$label, c("Delta", "Beta", "Alpha"))
  # no modules.yaml: every folder, by id
  unlink(file.path(dir, "modules.yaml"))
  expect_identical(ravemanager:::installed_modules(dir)$id, c("a_mod", "b_mod", "c_mod", "d_mod", "no_entry"))
  expect_identical(nrow(ravemanager:::installed_modules(file.path(dir, "none"))), 0L)
})

test_that("mac_addresses() puts 127.0.0.1 first, once, and never 0.0.0.0", {
  expect_identical(
    ravemanager:::mac_addresses(function() c("0.0.0.0", "192.168.1.5", "127.0.0.1", "192.168.1.5", NA, "")),
    c("127.0.0.1", "192.168.1.5")
  )
  expect_identical(ravemanager:::mac_addresses(function() stop("no ifconfig")), "127.0.0.1")
})

test_that("build_sessions_everywhere() finds the processes of one build in every account", {
  table <- data.frame(
    pid = c(10L, 11L, 12L), uid = c(501L, 502L, 501L),
    command = c("R --args rave-pkg-start:test-build-0000 x", "R -e rave-pkg-start:test-build-0000",
                "R --args rave-pkg-start:other-build"),
    stringsAsFactors = FALSE
  )
  users <- c("10" = "alice", "11" = "bob")
  found <- ravemanager:::build_sessions_everywhere("test-build-0000", table, function(pid) users[[as.character(pid)]])
  expect_identical(found$pid, c(10L, 11L))
  expect_identical(found$user, c("alice", "bob"))
  for (none in list("", NA_character_, character())) {
    expect_identical(nrow(ravemanager:::build_sessions_everywhere(none, table)), 0L)
  }
  expect_identical(nrow(ravemanager:::build_sessions_everywhere("test-build-9999", table)), 0L)
})

test_that("info gives the account, the build, its age, the paths, 127.0.0.1 first, and no 0.0.0.0", {
  skip_if_not_installed("jsonlite")
  ctx <- info_ctx(json = TRUE)
  env <- file.path(cli_test_home(), "pyenv")
  dir.create(file.path(env, "bin"), recursive = TRUE)
  writeLines(c("#!/bin/sh", "echo 'Python 3.11.9'"), file.path(env, "bin", "python"))
  Sys.chmod(file.path(env, "bin", "python"), "0755")
  testthat::local_mocked_bindings(
    cli_profile_path = function(ctx) "/p/profile.dcf",
    profile_targets = function(path) c(library = "", python = env, data = "", conda_env = ""),
    mac_addresses = function(...) c("127.0.0.1", "10.0.0.2"),
    process_command_table = function() data.frame(
      pid = 77L, uid = 501L, command = "R rave-pkg-start:test-build-0000", stringsAsFactors = FALSE
    ),
    ps_value = function(pid, field) "alice"
  )
  out <- run_info(ravemanager:::cli_topic_info, character(), ctx)
  expect_identical(out$status, 0L)
  parsed <- parse_json(out$lines)
  expect_identical(parsed$account, "someone")
  expect_identical(parsed$build, "test-build-0000")
  expect_identical(parsed$updated, "2026-12-01T10:00:00+00:00")
  expect_gt(parsed$age_days, 0)
  expect_identical(parsed$python, "Python 3.11.9")
  expect_identical(parsed$paths$root, ctx$root)
  expect_identical(parsed$paths$library, file.path(ctx$build, "library"))
  expect_identical(parsed$paths$uninstall, file.path(ctx$build, "uninstall.sh"))
  expect_identical(parsed$paths$profile, "/p/profile.dcf")
  expect_true(all(c("root", "build", "library", "profile", "logs", "jobs", "uninstall") %in% names(parsed$paths)))
  expect_identical(unlist(parsed$addresses), c("127.0.0.1", "10.0.0.2"))
  expect_false("0.0.0.0" %in% unlist(parsed$addresses))
  expect_identical(parsed$sessions[[1]]$pid, 77L)
  expect_identical(parsed$sessions[[1]]$user, "alice")
  expect_true(isTRUE(parsed$admin) || identical(parsed$admin, FALSE))

  ctx$json <- FALSE
  out <- run_info(ravemanager:::cli_topic_info, character(), ctx)
  expect_true("Account: someone" %in% out$lines)
  expect_true("Build: test-build-0000" %in% out$lines)
  expect_true("Addresses: 127.0.0.1 10.0.0.2" %in% out$lines)
  expect_true("Sessions: 77 (alice)" %in% out$lines)
})

test_that("info gives every fact of BUILD and UPDATED, and both profiles; launcher 2's keys keep their types", {
  skip_if_not_installed("jsonlite")
  ctx <- info_ctx(json = TRUE)
  writeLines(c("BuildId: test-build-0000", "RVersion: 4.5.1", "Date: 2026-01-02", "PandocVersion: 3.7.0.2",
               "PythonVersion: 3.11.9", "MiniforgeVersion: 26.9.4-1", "NodeVersion: 24.11.1"),
             file.path(ctx$build, "BUILD"))
  installer <- file.path(ctx$root, "profiles", "rave.dcf")
  asNamespace("withr")$local_envvar(RAVE_PKG_PROFILE = installer)
  testthat::local_mocked_bindings(
    cli_profile_path = function(ctx) "/p/profile.dcf",
    profile_targets = function(path) c(library = "", python = "", data = "", conda_env = ""),
    mac_addresses = function(...) "127.0.0.1",
    process_command_table = function() data.frame(pid = integer(), uid = integer(), command = character())
  )
  parsed <- parse_json(run_info(ravemanager:::cli_topic_info, character(), ctx)$lines)
  expect_identical(parsed[c("r_version", "date", "updated", "updated_by", "change")], list(
    r_version = "4.5.1", date = "2026-01-02", updated = "2026-12-01T10:00:00+00:00", updated_by = "someone",
    change = "update"
  ))
  expect_identical(parsed[c("python_version", "node_version", "pandoc_version", "miniforge_version")], list(
    python_version = "3.11.9", node_version = "24.11.1", pandoc_version = "3.7.0.2", miniforge_version = "26.9.4-1"
  ))
  # paths$profile is the profile in use; installer_profile the installer's
  expect_identical(parsed$paths$profile, "/p/profile.dcf")
  expect_identical(parsed$paths$installer_profile, installer)
  # The keys launcher 2 reads (inst/launcher2/launcher/context.py), with
  # their types; a Python that cannot be asked is ""
  expect_identical(parsed[c("account", "admin", "build", "python")],
                   list(account = "someone", admin = parsed$admin, build = "test-build-0000", python = ""))
  expect_true(is.logical(parsed$admin) && length(parsed$admin) == 1L)
  expect_true(is.integer(parsed$age_days) && parsed$age_days > 0L)

  ctx$json <- FALSE
  lines <- run_info(ravemanager:::cli_topic_info, character(), ctx)$lines
  for (line in c("RVersion: 4.5.1", "Date: 2026-01-02", "UpdatedBy: someone", "Change: update",
                 "PythonVersion: 3.11.9", "NodeVersion: 24.11.1", "PandocVersion: 3.7.0.2",
                 "MiniforgeVersion: 26.9.4-1", "Profile: /p/profile.dcf", paste("Installer_profile:", installer))) {
    expect_true(line %in% lines, info = line)
  }

  # A BUILD without them, and no installer's profile: "" as other unknown
  # values are, never null
  writeLines("BuildId: test-build-0000", file.path(ctx$build, "BUILD"))
  unlink(file.path(ctx$build, "UPDATED"))
  asNamespace("withr")$local_envvar(RAVE_PKG_PROFILE = NA)
  ctx$json <- TRUE
  parsed <- parse_json(run_info(ravemanager:::cli_topic_info, character(), ctx)$lines)
  for (key in c("r_version", "date", "updated", "updated_by", "change", "python_version", "node_version",
                "pandoc_version", "miniforge_version")) {
    expect_identical(parsed[[key]], "", info = key)
  }
  expect_identical(parsed$paths$installer_profile, "")
  ctx$json <- FALSE
  lines <- run_info(ravemanager:::cli_topic_info, character(), ctx)$lines
  expect_true(all(c("PythonVersion:", "NodeVersion:", "Installer_profile:") %in% lines))
})

test_that("a list that cannot be read says so and the command still ends 0", {
  skip_if_not_installed("jsonlite")
  ctx <- info_ctx()
  testthat::local_mocked_bindings(
    cli_profile_path = function(ctx) "/p/profile.dcf",
    profile_targets = function(path) c(library = "", python = "", data = "", conda_env = ""),
    sample_subject_names = function() structure(character(), problem = "Could not read the list of sample subjects from ravecore: boom"),
    offered_template_names = function() list(
      threebrain = structure(character(), problem = "Could not read the list of template brains from threeBrain: boom"),
      ants = character()
    ),
    installed_template_subjects = function(path) stop("bad profile"),
    read_profile = function(path) stop("bad profile")
  )
  out <- run_info(ravemanager:::cli_subject_samples, character(), ctx)
  expect_identical(out$status, 0L)
  expect_identical(out$lines, "Could not read the list of sample subjects from ravecore: boom")
  out <- run_info(ravemanager:::cli_subject_samples, character(), ctx, c(json = "true"))
  parsed <- parse_json(out$lines)
  expect_identical(out$status, 0L)
  expect_length(parsed$samples, 0L)
  expect_match(parsed$problem, "boom")

  out <- run_info(ravemanager:::cli_template_list, character(), ctx)
  expect_identical(out$status, 0L)
  expect_true("Could not read the list of template brains from threeBrain: boom" %in% out$lines)
  expect_true("Could not read which template brains are installed: bad profile" %in% out$lines)
  out <- run_info(ravemanager:::cli_template_list, character(), ctx, c(json = "true"))
  expect_match(parse_json(out$lines)$threebrain$problem, "threeBrain: boom")
})

test_that("snippets status tells whether the shared snippets are offered", {
  skip_if_not_installed("jsonlite")
  ctx <- info_ctx()
  own <- file.path(cli_test_home(), "own")
  dir.create(own)
  dir.create(ravemanager:::shared_snippet_dir(ctx$build), recursive = TRUE)
  testthat::local_mocked_bindings(account_snippet_dir = function() own)
  parsed <- parse_json(run_info(ravemanager:::cli_snippets_status, character(), ctx, c(json = "true"))$lines)
  expect_true(parsed$offered)
  expect_false(parsed$link)
  unlink(own, recursive = TRUE)
  file.symlink(ravemanager:::shared_snippet_dir(ctx$build), own)
  parsed <- parse_json(run_info(ravemanager:::cli_snippets_status, character(), ctx, c(json = "true"))$lines)
  expect_true(parsed$link)
  expect_false(parsed$offered)
})

test_that("snippets status reads the snippet folder of the profile's R cache folder", {
  skip_if_not_installed("jsonlite")
  ctx <- info_ctx()
  cache <- file.path(cli_test_home(), "profile cache")
  own <- file.path(cache, "R", "raveio", "rave-gists-main")
  dir.create(own, recursive = TRUE)
  mine <- file.path(cli_test_home(), "mine")
  testthat::local_mocked_bindings(
    cli_profile_path = function(ctx) "/p/profile.dcf",
    profile_targets = function(path) {
      c(library = "", python = "", data = "", conda_env = "", config = "", cache = cache)
    },
    account_snippet_dir = function() mine
  )
  parsed <- parse_json(run_info(ravemanager:::cli_snippets_status, character(), ctx, c(json = "true"))$lines)
  expect_identical(parsed$own, own)
  expect_true(parsed$own_exists)
  expect_false(parsed$link)
  lines <- run_info(ravemanager:::cli_snippets_status, character(), ctx)$lines
  expect_true(any(grepl(own, lines, fixed = TRUE)))
  # a profile that cannot be read: this R's own snippet folder
  testthat::local_mocked_bindings(profile_targets = function(path) stop("bad profile"))
  parsed <- parse_json(run_info(ravemanager:::cli_snippets_status, character(), ctx, c(json = "true"))$lines)
  expect_identical(parsed$own, mine)
  expect_false(parsed$own_exists)
})

test_that("module list and show read modules, and show says when it cannot", {
  skip_if_not_installed("yaml")
  skip_if_not_installed("jsonlite")
  ctx <- info_ctx()
  data <- file.path(cli_test_home(), "mdata")
  dir <- file.path(data, "R", "raveio", "shidashi_modules")
  dir.create(file.path(dir, "modules", "power"), recursive = TRUE)
  writeLines(c("modules:", "  power: {label: Power Explorer}"), file.path(dir, "modules.yaml"))
  testthat::local_mocked_bindings(
    cli_profile_path = function(ctx) "/p/profile.dcf",
    profile_targets = function(path) c(library = "", python = "", data = data, conda_env = "")
  )
  out <- run_info(ravemanager:::cli_module_list, character(), ctx)
  expect_identical(out$lines, c("Id     Label", "power  Power Explorer"))
  # ravepipeline's reader is not used here: an id that is not a module id
  message <- utils::capture.output(
    status <- ravemanager:::cli_module_show("../x", character(), ctx), type = "message"
  )
  expect_identical(status, 1L)
  expect_match(message, "Could not read the description of ../x: ", fixed = TRUE)
})
