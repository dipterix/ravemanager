# Profiles made by the RAVE installer ("pkg profiles", after macOS's).
#
# The end-to-end tests apply a profile with use_profile() in a fresh Rscript.
# Its root is a temporary folder laid out like /Applications/rave, its library
# holds ravemanager from this checkout plus links to the packages this R can
# see, and it runs with a scratch home folder and a dead proxy. Nothing is
# installed or written outside temporary folders.

dead_proxy <- "http://127.0.0.1:9"

pkg_fixture <- new.env(parent = emptyenv())

pkg_r_minor <- function() {
  sprintf("%s.%s", R.version$major, strsplit(R.version$minor, ".", fixed = TRUE)[[1]][[1]])
}

write_pkg_fields <- function(path, fields) {
  dir.create(dirname(path), showWarnings = FALSE, recursive = TRUE)
  record <- matrix(unname(fields), nrow = 1, dimnames = list(NULL, names(fields)))
  write.dcf(record, path, width = 10000, keep.white = names(fields))
  path
}

# ravemanager from this checkout, in a temporary library next to links to
# every package in this R's other libraries. (Deleting a folder that has links
# in it never deletes what they link to, on Windows either.) It is a link too,
# to the copy installer/tests/starter.R has installed (RAVE_TEST_LIBRARY).
# Without one it is built and installed, once per run. It is built first, as
# for a release: installing the source folder would also copy what
# .Rbuildignore leaves out, such as inst/packaged.
fixture_library <- function() {
  skip_on_cran()
  for (pkg in c("ravepipeline", "ravecore", "rave", "cli")) {
    skip_if_not_installed(pkg)
  }
  repo <- normalizePath(test_path("..", "..", ".."), mustWork = FALSE)
  description <- file.path(repo, "DESCRIPTION")
  skip_if_not(
    file.exists(description) &&
      identical(unname(read.dcf(description, fields = "Package")[1, 1]), "ravemanager"),
    "the ravemanager sources are not here"
  )

  if (is.null(pkg_fixture$library)) {
    lib <- tempfile("rave-fixture-library-")
    dir.create(lib)
    installed <- file.path(Sys.getenv("RAVE_TEST_LIBRARY"), "ravemanager")
    if (file.exists(file.path(installed, "DESCRIPTION"))) {
      link_folder(normalizePath(installed), file.path(lib, "ravemanager"))
    } else {
      install_checkout(repo, lib)
    }
    r_library <- normalizePath(.Library, mustWork = FALSE)
    for (from in setdiff(normalizePath(.libPaths(), mustWork = FALSE), r_library)) {
      for (pkg in list.files(from)) {
        to <- file.path(lib, pkg)
        if (pkg == "ravemanager" || file.exists(to) ||
            !file.exists(file.path(from, pkg, "DESCRIPTION"))) {
          next
        }
        link_folder(file.path(from, pkg), to)
      }
    }
    pkg_fixture$library <- lib
  }
  pkg_fixture$library
}

# Builds the package in `repo` and installs it into the library `lib`
install_checkout <- function(repo, lib) {
  r <- file.path(R.home("bin"), "R")
  # R CMD build writes the tarball into the working folder
  build_dir <- tempfile("rave-fixture-build-")
  dir.create(build_dir)
  old_wd <- setwd(build_dir)
  on.exit(setwd(old_wd), add = TRUE)
  output <- suppressWarnings(system2(
    r, c("CMD", "build", "--no-build-vignettes", "--no-manual", shQuote(repo)),
    stdout = TRUE, stderr = TRUE
  ))
  tarball <- list.files(build_dir, pattern = "^ravemanager_.*[.]tar[.]gz$", full.names = TRUE)
  if (length(tarball) != 1) {
    stop("R CMD build failed:\n", paste(output, collapse = "\n"))
  }

  output <- suppressWarnings(system2(
    r, c("CMD", "INSTALL", "--no-docs", "-l", shQuote(lib), shQuote(tarball)),
    stdout = TRUE, stderr = TRUE
  ))
  if (!file.exists(file.path(lib, "ravemanager", "DESCRIPTION"))) {
    stop("R CMD INSTALL failed:\n", paste(output, collapse = "\n"))
  }
}

# A temporary root laid out like /Applications/rave, with the installer's
# profile in profiles/rave.dcf and a runtime folder inside the temporary folder.
# On Windows it is laid out as its installer does it for one account: the
# programs, the account's files (the root) and its profiles are three folders
# below the account's (scratch) home folder.
# With `build = FALSE` the profile has no build/root, so it is not a pkg profile.
# The profile names conda's folder and the bin folder, as the installer's does;
# `conda = TRUE` puts a stand-in conda and an empty environment there (nothing
# runs them), and `bin = TRUE` makes the bin folder.
new_pkg_root <- function(build = TRUE, conda = FALSE, bin = FALSE) {
  library_path <- fixture_library()
  minor <- pkg_r_minor()
  base <- temp_path("rave-pkg-")
  if (test_on_windows()) {
    home <- file.path(base, "my home")
    root <- file.path(home, "AppData", "Local", "RAVE")
    programs <- file.path(home, "AppData", "Local", "Programs", "RAVE")
    profile <- file.path(home, "AppData", "Roaming", "RAVE", "profiles", "default.dcf")
  } else {
    home <- file.path(base, "home")
    root <- file.path(base, "apps rave")
    programs <- root
    profile <- file.path(root, "profiles", "rave.dcf")
  }
  build_dir <- file.path(programs, paste0("r", minor))

  dir.create(file.path(build_dir, "share"), recursive = TRUE)
  link_folder(library_path, file.path(build_dir, "library"))
  write_pkg_fields(file.path(build_dir, "BUILD"), c(BuildId = "2026.12.0", RMinor = minor))
  snippet <- file.path(base, "snippet-test.R")
  writeLines("# A RAVE snippet for tests", snippet)
  skip_if_not(nzchar(Sys.which("zip")), "no zip program (on Windows, Rtools has one)")
  utils::zip(file.path(build_dir, "share", "rave-gists.zip"), snippet, flags = "-jq")
  # A relative link, as the installer makes it. On Windows a folder link holds
  # a full path (and the installer makes `current` a folder).
  link_folder(if (test_on_windows()) build_dir else basename(build_dir), file.path(programs, "current"))

  folders <- list(
    shared_data = file.path(root, "UserPreferences", "shared", "data"),
    pandoc = file.path(programs, "ExternBin", "pandoc"),
    # The subject folders, which the installer's postinstall makes
    data_dir = file.path(root, "data", "data_dir"),
    raw_dir = file.path(root, "data", "raw_dir"),
    bids_dir = file.path(root, "data", "bids_dir"),
    home = home,
    # TMPDIR for the child R, so its fallback runtime folder is in here too
    tmp = file.path(base, "tmp"),
    user_library = file.path(base, "user library"),
    marker = file.path(base, "marker config"),
    stub_bin = file.path(base, "stub-bin")
  )
  for (folder in folders) {
    dir.create(folder, recursive = TRUE, showWarnings = FALSE)
  }
  # A conda that always fails, so finding conda never looks elsewhere
  stub_conda <- file.path(folders$stub_bin, if (test_on_windows()) "conda.bat" else "conda")
  writeLines(if (test_on_windows()) "@exit /b 1" else c("#!/bin/sh", "exit 1"), stub_conda)
  Sys.chmod(stub_conda, "0755")

  conda_root <- file.path(programs, "ExternBin", "conda")
  conda_program <- conda_programs(conda_root)[[1]]
  if (conda) {
    dir.create(dirname(conda_program), recursive = TRUE)
    file.copy(stub_conda, conda_program)
    dir.create(file.path(conda_root, "envs", "rave-rpymat-conda-env"), recursive = TRUE)
  }
  bin_dir <- file.path(programs, "bin")
  if (bin) {
    dir.create(bin_dir)
  }

  fields <- c(
    "paths/share_root" = root,
    "paths/library" = file.path(programs, "current", "library"),
    "paths/data" = folders$data_dir,
    "paths/raw" = folders$raw_dir,
    "paths/bids" = folders$bids_dir,
    "paths/runtime_root" = file.path(base, "runtime-{user_md5}"),
    "paths/pandoc" = folders$pandoc,
    "paths/conda" = conda_root,
    "paths/bin" = bin_dir,
    "conda/env_prefix" = "rave",
    "threeBrain/ensure_templates" = "cvs_avg35_inMNI152",
    "threeBrain/template_subject" = "cvs_avg35_inMNI152"
  )
  if (build) {
    fields[["build/root"]] <- file.path(programs, "current")
  }
  write_pkg_fields(profile, fields)

  c(folders, list(
    base = base,
    root = root,
    programs = programs,
    profile = profile,
    fields = fields,
    conda = conda_root,
    conda_program = conda_program,
    stub_conda = stub_conda,
    # The account's comments folder, when the profile names none
    comments = file.path(rave_paths(folders$home)$support, "comments"),
    bin = bin_dir,
    # The template folders, under the shared data as the installer ships them
    three_brain = file.path(folders$shared_data, "R", "threeBrain"),
    # RAVE's settings file for the account (R_USER_CONFIG_DIR is the marker)
    settings_file = file.path(folders$marker, "R", "raveio", "settings.yaml"),
    # The child's PATH, as run_profile_child() sets it
    path = paste(c(
      path_entry(folders$stub_bin),
      if (test_on_windows()) {
        paste0(Sys.getenv("SystemRoot"), c("\\System32", ""))
      } else {
        c("/usr/bin", "/bin", "/usr/sbin", "/sbin")
      }
    ), collapse = .Platform$path.sep),
    runtime = file.path(base, paste0("runtime-", user_md5(Sys.info()[["user"]])))
  ))
}

# The child R: any download or install prints a line the tests look for. A
# plain trace() of download.file covers `utils::download.file`, calls through
# the search path and packages loaded later. It applies the profile
# RAVE_TEST_TIMES times (default once). With RAVE_TEST_COMPARE=true it first
# saves what pkg_profile_env() gives for the profile, and afterwards the values
# of those variables.
child_script <- c(
  "args <- commandArgs(trailingOnly = TRUE)",
  "profile <- args[[1]]",
  "how <- args[[2]]",
  "runtime <- args[[3]]",
  "result_file <- args[[4]]",
  "options(warn = 1)",
  "path_before <- Sys.getenv('PATH')",
  "invisible(trace('download.file', tracer = quote(cat('DOWNLOAD ATTEMPTED\\n')),",
  "  print = FALSE))",
  "for (fn in c('add_r_package', 'install', 'configure_python')) {",
  "  invisible(trace(fn, tracer = quote(cat('INSTALL ATTEMPTED\\n')),",
  "    where = asNamespace('ravemanager'), print = FALSE))",
  "}",
  "expected <- NULL",
  "if (identical(Sys.getenv('RAVE_TEST_COMPARE'), 'true')) {",
  "  expected <- ravemanager:::pkg_profile_env(profile)",
  "}",
  "warned <- character()",
  "for (i in seq_len(as.integer(Sys.getenv('RAVE_TEST_TIMES', '1')))) {",
  "  applied <- withCallingHandlers(switch(",
  "    how,",
  "    pkg = ravemanager::use_profile(profile, auto_install = FALSE,",
  "      set_config_dir = FALSE, set_cache_dir = FALSE),",
  "    defaults = ravemanager::use_profile(profile, auto_install = FALSE),",
  "    auto_install = ravemanager::use_profile(profile)",
  "  ), warning = function(w) {",
  "    warned <<- c(warned, conditionMessage(w))",
  "  })",
  "}",
  "settings_file <- file.path(",
  "  asNamespace('ravepipeline')$ravepipeline_config_dir(), 'settings.yaml')",
  "saveRDS(list(",
  "  applied = applied,",
  "  warnings = warned,",
  "  settings = if (file.exists(settings_file)) asNamespace('yaml')$read_yaml(settings_file),",
  "  template_option = getOption('threeBrain.template_subject'),",
  "  template_dir = getOption('threeBrain.template_dir'),",
  "  libpaths = .libPaths(),",
  "  r_library = normalizePath(.Library, winslash = '/'),",
  "  path_before = path_before,",
  "  env = Sys.getenv(c('RAVE_LIB_PATH', 'R_LIBS', 'R_LIBS_USER', 'R_USER_DATA_DIR',",
  "    'R_USER_CONFIG_DIR', 'R_USER_CACHE_DIR', 'RSTUDIO_PANDOC', 'R_RPYMAT_CONDA_EXE',",
  "    'R_RPYMAT_CONDA_PREFIX', 'PATH', 'TAR_ASK'), unset = NA),",
  "  expected = expected,",
  "  applied_env = if (length(expected)) Sys.getenv(names(expected), unset = NA, names = TRUE),",
  "  env_path = if (requireNamespace('rpymat', quietly = TRUE)) asNamespace('rpymat')$env_path(),",
  "  runtime_exists = dir.exists(runtime),",
  "  comment_dir = asNamespace('ravepipeline')$raveio_getopt('comment_dir', default = NA),",
  "  snippet_dir = file.path(tools::R_user_dir('raveio', 'cache'), 'rave-gists-main')",
  "), result_file)"
)

# Runs use_profile() on the root's profile (or `profile`) in a fresh Rscript.
# `how` is "pkg" (what the installer's `rave` passes), "defaults" (only
# auto_install = FALSE) or "auto_install" (every argument at its default).
# `env` adds environment variables, set last.
run_profile_child <- function(fx, how, env = character(), profile = fx$profile) {
  script <- file.path(fx$base, "child.R")
  writeLines(child_script, script)
  result_file <- tempfile(sprintf("result-%s-", how), tmpdir = fx$base, fileext = ".rds")
  unset <- c(
    "R_USER_CACHE_DIR", "R_USER_DATA_DIR", "RAVE_LIB_PATH", "RSTUDIO_PANDOC",
    "XDG_CONFIG_HOME", "XDG_CACHE_HOME", "XDG_DATA_HOME", "R_PROFILE_USER",
    "R_ENVIRON_USER", "RAVE_PROFILE_PATH", "RAVE_PKG_PROFILE", "R_RPYMAT_CONDA_EXE",
    "R_RPYMAT_CONDA_PREFIX", "RAVE_INITIALIZED", "TEST_INSTALLATION",
    "no_proxy", "NO_PROXY", "TAR_ASK"
  )
  proxies <- c("http_proxy", "https_proxy", "HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "all_proxy")
  set <- c(
    home_vars(fx$home), R_LIBS = file.path(fx$programs, "current", "library"), R_LIBS_USER = fx$user_library,
    R_LIBS_SITE = file.path(fx$base, "no site library"), R_USER_CONFIG_DIR = fx$marker, TMPDIR = fx$tmp,
    PATH = fx$path, stats::setNames(rep(dead_proxy, length(proxies)), proxies), env
  )
  args <- c("--vanilla", script, profile, how, fx$runtime, result_file)
  if (test_on_windows()) {
    # Windows has no `env`: the child gets the variables this R has meanwhile
    skip_if_not_installed("withr")
    output <- asNamespace("withr")$with_envvar(
      c(stats::setNames(rep(NA_character_, length(unset)), unset), set),
      suppressWarnings(system2(rscript_program(), shQuote(args), stdout = TRUE, stderr = TRUE))
    )
  } else {
    args <- c(as.vector(rbind("-u", unset)), paste0(names(set), "=", set), file.path(R.home("bin"), "Rscript"), args)
    output <- suppressWarnings(system2("/usr/bin/env", shQuote(args), stdout = TRUE, stderr = TRUE))
  }
  status <- attr(output, "status")
  list(
    output = paste(output, collapse = "\n"),
    status = if (is.null(status)) 0L else status,
    result = if (file.exists(result_file)) readRDS(result_file)
  )
}

expect_nothing_fetched <- function(res) {
  expect_identical(res$status, 0L, info = res$output)
  expect_false(grepl("DOWNLOAD ATTEMPTED", res$output, fixed = TRUE), info = res$output)
  expect_false(grepl("INSTALL ATTEMPTED", res$output, fixed = TRUE), info = res$output)
  expect_false(grepl("127.0.0.1", res$output, fixed = TRUE), info = res$output)
}

# The child's variables are the ones pkg_profile_env() gives. Windows takes a
# variable set to "" for one that is not set.
expect_env_applied <- function(result) {
  expected <- result$expected
  if (test_on_windows()) {
    expected[!is.na(expected) & !nzchar(expected)] <- NA_character_
  }
  expect_identical(result$applied_env, expected)
}

# The child's PATH is what its R started with (on Windows R adds Rtools'
# folders to what it is given) with the profile's bin folder first, once
expect_path_with_bin <- function(result, fx) {
  expect_true(endsWith(result$path_before, fx$path))
  expect_identical(result$env[["PATH"]], paste(path_entry(fx$bin), result$path_before, sep = .Platform$path.sep))
}

# Makes `link` a link to the folder `gone`, which then goes
link_to_gone_folder <- function(gone, link) {
  dir.create(gone)
  link_folder(gone, link)
  unlink(gone, recursive = TRUE)
}

test_that("seed_build_profile() unpacks the snippets only when the user has none", {
  base <- temp_path("build-")
  asNamespace("withr")$local_envvar(home_vars(base))
  build <- file.path(base, "r4.6")
  dir.create(file.path(build, "share"), recursive = TRUE)
  zip_path <- file.path(build, "share", "rave-gists.zip")
  writeLines("not read by the stub", zip_path)
  snippet_dir <- file.path(tempfile("cache-"), "rave-gists-main")

  calls <- character()
  stub <- function(path) {
    calls <<- c(calls, path)
    dir.create(snippet_dir, recursive = TRUE)
  }

  actions <- seed_build_profile(build, snippet_dir, install_snippet = stub)
  expect_identical(calls, zip_path)
  expect_length(actions, 1)

  expect_identical(seed_build_profile(build, snippet_dir, install_snippet = stub), character())
  expect_identical(calls, zip_path)
})

test_that("seed_build_profile() links the snippet folder to the shared one", {
  skip_on_cran()
  base <- temp_path("root-")
  asNamespace("withr")$local_envvar(home_vars(base))
  build <- file.path(base, "r4.6")
  dir.create(file.path(build, "share"), recursive = TRUE)
  writeLines("not read by the stub", file.path(build, "share", "rave-gists.zip"))
  shared <- shared_snippet_dir(build)
  dir.create(shared, recursive = TRUE)
  writeLines("# shared", file.path(shared, "a.R"))
  snippet_dir <- file.path(tempfile("cache-"), "R", "raveio", "rave-gists-main")

  calls <- 0L
  stub <- function(path) calls <<- calls + 1L
  actions <- seed_build_profile(build, snippet_dir, install_snippet = stub)
  expect_identical(calls, 0L)
  expect_length(actions, 1)
  expect_identical(true_path(read_folder_link(snippet_dir)), true_path(shared))
  expect_identical(readLines(file.path(snippet_dir, "a.R")), "# shared")

  # Seen again, the link stays
  expect_identical(seed_build_profile(build, snippet_dir, install_snippet = stub), character())
  expect_identical(true_path(read_folder_link(snippet_dir)), true_path(shared))
  expect_identical(calls, 0L)

  # Without the shared folder, the build's archive is unpacked as before
  unlink(snippet_dir)
  unlink(shared, recursive = TRUE)
  actions <- seed_build_profile(build, snippet_dir, install_snippet = stub)
  expect_identical(calls, 1L)
  expect_length(actions, 1)
})

test_that("seed_build_profile() keeps an account's own snippet folder", {
  skip_on_cran()
  base <- temp_path("root-")
  asNamespace("withr")$local_envvar(home_vars(base))
  build <- file.path(base, "r4.6")
  dir.create(file.path(build, "share"), recursive = TRUE)
  writeLines("zip", file.path(build, "share", "rave-gists.zip"))
  shared <- shared_snippet_dir(build)
  dir.create(shared, recursive = TRUE)
  stub <- function(path) stop("must not unpack")

  # An own folder
  own <- file.path(tempfile("cache-"), "rave-gists-main")
  dir.create(own, recursive = TRUE)
  writeLines("# mine", file.path(own, "mine.R"))
  expect_identical(seed_build_profile(build, own, install_snippet = stub), character())
  expect_false(nzchar(read_folder_link(own)))
  expect_identical(readLines(file.path(own, "mine.R")), "# mine")

  # An own link, to a folder elsewhere
  elsewhere <- tempfile("elsewhere-")
  dir.create(elsewhere)
  link <- file.path(tempfile("cache-"), "rave-gists-main")
  dir.create(dirname(link))
  link_folder(elsewhere, link)
  expect_identical(seed_build_profile(build, link, install_snippet = stub), character())
  expect_identical(true_path(read_folder_link(link)), true_path(elsewhere))
})

test_that("link_shared_dir() replaces a link another process made meanwhile, and leaves no temporary link", {
  skip_on_cran()
  shared <- tempfile("shared-")
  dir.create(shared)
  parent <- tempfile("cache-")
  link <- file.path(parent, "rave-gists-main")
  # The folder it goes in is made
  link_shared_dir(shared, link)
  expect_identical(true_path(read_folder_link(link)), true_path(shared))
  # Two accounts' first starts at once: the second finds the first's link,
  # and replaces it, rather than putting a link inside the shared folder
  # (file.symlink() onto a link to a folder makes the link in that folder)
  link_shared_dir(shared, link)
  expect_identical(true_path(read_folder_link(link)), true_path(shared))
  expect_identical(list.files(parent, all.files = TRUE, no.. = TRUE), "rave-gists-main")
  expect_identical(list.files(shared, all.files = TRUE, no.. = TRUE), character())
  # A folder or a file is never replaced
  own <- file.path(parent, "own")
  dir.create(own)
  expect_error(link_shared_dir(shared, own))
  expect_true(dir.exists(own))
  expect_false(nzchar(read_folder_link(own)))
  file <- file.path(parent, "file")
  writeLines("# mine", file)
  expect_error(link_shared_dir(shared, file))
  expect_identical(readLines(file), "# mine")
  expect_false(nzchar(read_folder_link(file)))
  expect_identical(sort(list.files(parent, all.files = TRUE, no.. = TRUE)), c("file", "own", "rave-gists-main"))
  # A link to a folder that is gone is replaced
  unlink(link)
  link_to_gone_folder(file.path(parent, "gone"), link)
  link_shared_dir(shared, link)
  expect_identical(true_path(read_folder_link(link)), true_path(shared))
})

test_that("use_shared_snippets() links the account's snippet folder to the shared one and keeps its own", {
  skip_on_cran()
  base <- temp_path("root-")
  asNamespace("withr")$local_envvar(home_vars(base))
  build <- file.path(base, "r4.6")
  dir.create(build, recursive = TRUE)
  shared <- shared_snippet_dir(build)
  dir.create(shared, recursive = TRUE)
  writeLines("# shared", file.path(shared, "a.R"))
  if (!test_on_windows()) {
    expect_identical(shared, file.path(base, "UserPreferences", "shared", "data", "R", "raveio", "rave-gists-main"))
  }
  cache <- tempfile("cache-")
  snippet_dir <- file.path(cache, "rave-gists-main")
  kept <- function() list.files(cache, pattern = "^rave-gists-main[.]own-", full.names = TRUE)

  # A folder of the account's own is kept under another name
  dir.create(snippet_dir, recursive = TRUE)
  writeLines("# mine", file.path(snippet_dir, "mine.R"))
  expect_message(result <- use_shared_snippets(build, snippet_dir), "rave-gists-main.own-", fixed = TRUE)
  expect_identical(true_path(read_folder_link(snippet_dir)), true_path(shared))
  expect_identical(readLines(file.path(snippet_dir, "a.R")), "# shared")
  expect_length(kept(), 1L)
  expect_match(basename(kept()), "^rave-gists-main[.]own-[0-9]{8}-[0-9]{6}$")
  expect_false(nzchar(read_folder_link(kept())))
  expect_identical(readLines(file.path(kept(), "mine.R")), "# mine")
  expect_identical(true_path(unname(result[["kept"]])), true_path(kept()))
  expect_identical(unname(result[["action"]]), "linked")
  expect_identical(sort(list.files(cache, all.files = TRUE, no.. = TRUE)),
                   sort(c("rave-gists-main", basename(kept()))))

  # A link to the shared folder: said so, nothing changes
  expect_message(result <- use_shared_snippets(build, snippet_dir), "already", fixed = TRUE)
  expect_identical(unname(result[["action"]]), "already")
  expect_length(kept(), 1L)

  # A link to a folder that is gone is replaced, and so is a missing folder
  unlink(snippet_dir)
  link_to_gone_folder(file.path(base, "gone"), snippet_dir)
  expect_message(use_shared_snippets(build, snippet_dir), "now links to", fixed = TRUE)
  expect_identical(true_path(read_folder_link(snippet_dir)), true_path(shared))
  unlink(snippet_dir)
  expect_message(use_shared_snippets(build, snippet_dir), "now links to", fixed = TRUE)
  expect_identical(true_path(read_folder_link(snippet_dir)), true_path(shared))
  expect_length(kept(), 1L)

  # Without the shared folder: an error, and the account's folder stays
  other <- file.path(tempfile("cache-"), "rave-gists-main")
  dir.create(other, recursive = TRUE)
  unlink(shared, recursive = TRUE)
  expect_error(use_shared_snippets(build, other), "shared snippet folder", fixed = TRUE)
  expect_true(dir.exists(other))
  expect_false(nzchar(read_folder_link(other)))
  expect_length(list.files(dirname(other)), 1L)
})

test_that("a pkg profile applies offline and leaves R's config and cache folders alone", {
  fx <- new_pkg_root()
  res <- run_profile_child(fx, "pkg")
  expect_nothing_fetched(res)
  out <- res$result
  library_path <- true_path(file.path(fx$programs, "current", "library"))
  root <- true_path(fx$root)

  expect_identical(out$applied, true_path(fx$profile))
  expect_identical(out$libpaths[[1]], library_path)
  expect_identical(out$libpaths[-1], out$r_library)
  expect_identical(
    unname(out$env[c("RAVE_LIB_PATH", "R_LIBS", "R_LIBS_USER")]),
    rep(library_path, 3)
  )
  expect_identical(
    out$env[["R_USER_DATA_DIR"]],
    file.path(root, "UserPreferences", "shared", "data")
  )
  expect_identical(out$env[["R_USER_CONFIG_DIR"]], fx$marker)
  expect_true(is.na(out$env[["R_USER_CACHE_DIR"]]))
  expect_identical(out$env[["RSTUDIO_PANDOC"]], true_path(fx$pandoc))
  expect_true(out$runtime_exists)
  expect_false(dir.exists(file.path(fx$root, "Library")))

  # RAVE's saved settings name the profile's subject folders, BIDS included
  expect_identical(true_path(out$settings$data_dir), true_path(fx$data_dir))
  expect_identical(true_path(out$settings$raw_data_dir), true_path(fx$raw_dir))
  expect_identical(true_path(out$settings$bids_data_dir), true_path(fx$bids_dir))
  # The runtime folder is the account's own: RAVE's cache and sessions are
  # right in it, with no folder named after the account
  runtime <- true_path(fx$runtime)
  expect_identical(out$settings$tensor_temp_path, file.path(runtime, "cache"))
  expect_identical(out$settings$ravedash_session_root, file.path(runtime, "sessions"))

  # The snippets were unpacked into R's default cache in the scratch HOME
  expect_true(startsWith(true_path(out$snippet_dir), true_path(fx$home)))
  expect_true(file.exists(file.path(out$snippet_dir, "snippet-test.R")))

  # Comments go to the account's RAVE folder, which is made; for this R only:
  # the saved settings keep ravepipeline's own folder
  comments <- fx$comments
  skip_if_not(
    utils::packageVersion("ravepipeline") >= "0.2.0.18",
    "this ravepipeline has no comment_dir setting"
  )
  expect_true(dir.exists(comments))
  expect_identical(true_path(out$comment_dir), true_path(comments))
  expect_false(identical(out$settings$comment_dir, true_path(comments)))
  expect_false(grepl("comments", paste(out$warnings, collapse = " "), fixed = TRUE))
})

test_that("a pkg profile's paths/comments names the comments folder, `~` being the account's home", {
  skip_if_not_installed("ravepipeline")
  skip_if_not(
    utils::packageVersion("ravepipeline") >= "0.2.0.18",
    "this ravepipeline has no comment_dir setting"
  )
  fx <- new_pkg_root()
  fields <- fx$fields
  fields[["paths/comments"]] <- "~/my notes/comments"
  write_pkg_fields(fx$profile, fields)
  res <- run_profile_child(fx, "pkg", env = c(RAVE_TEST_TIMES = "2"))
  expect_nothing_fetched(res)
  comments <- file.path(fx$home, "my notes", "comments")
  expect_true(dir.exists(comments))
  expect_identical(true_path(res$result$comment_dir), true_path(comments))
  expect_false(identical(res$result$settings$comment_dir, true_path(comments)))
  expect_false(dir.exists(fx$comments))
})

test_that("a profile without build/root works as before and leaves RAVE's BIDS folder alone", {
  fx <- new_pkg_root(build = FALSE)
  res <- run_profile_child(fx, "defaults")
  expect_nothing_fetched(res)
  user <- Sys.info()[["user"]]
  root <- true_path(fx$root)

  # By default use_profile() still moves R's config and cache folders
  expect_identical(
    res$result$env[["R_USER_CONFIG_DIR"]],
    file.path(root, "UserPreferences", user, "config")
  )
  expect_identical(
    res$result$env[["R_USER_CACHE_DIR"]],
    file.path(root, "UserPreferences", user, "cache")
  )

  # It saves the data folder, but not the BIDS folder: ravepipeline saves every
  # setting, so bids_data_dir is in the file, with ravepipeline's own value
  settings <- res$result$settings
  expect_identical(true_path(settings$data_dir), true_path(fx$data_dir))
  expect_type(settings$bids_data_dir, "character")
  expect_false(identical(settings$bids_data_dir, true_path(fx$bids_dir)))

  # Accounts may share its runtime folder: the cache is `shared` and each
  # account's sessions have a folder
  runtime <- file.path(true_path(fx$base), basename(fx$runtime))
  expect_identical(settings$tensor_temp_path, file.path(runtime, "shared"))
  expect_identical(settings$ravedash_session_root, file.path(runtime, "sessions", user))
  # TAR_ASK is a pkg profile's only, for now
  expect_true(is.na(res$result$env[["TAR_ASK"]]))
  # Without paths/comments, RAVE's own comments folder stays
  expect_false(dir.exists(fx$comments))
  expect_false(startsWith(gsub("\\", "/", res$result$comment_dir, fixed = TRUE), dirname(fx$comments)))
})

test_that("with every argument at its default, a pkg profile installs nothing and keeps R's folders", {
  fx <- new_pkg_root()
  res <- run_profile_child(fx, "auto_install")
  expect_nothing_fetched(res)
  expect_identical(res$result$applied, true_path(fx$profile))
  expect_false(dir.exists(file.path(fx$root, "Library")))

  # A pkg profile never moves R's config and cache folders, whatever
  # set_config_dir and set_cache_dir say: a standard account cannot create
  # folders under the admin-controlled /Applications/rave
  expect_identical(res$result$env[["R_USER_CONFIG_DIR"]], fx$marker)
  expect_true(is.na(res$result$env[["R_USER_CACHE_DIR"]]))
  expect_false(dir.exists(file.path(fx$root, "UserPreferences", Sys.info()[["user"]])))
})

test_that("a pkg profile sets exactly what pkg_profile_env() gives, the shipped Python and bin included", {
  fx <- new_pkg_root(conda = TRUE, bin = TRUE)
  res <- run_profile_child(fx, "pkg", env = c(RAVE_TEST_COMPARE = "true"))
  expect_nothing_fetched(res)
  out <- res$result

  expect_env_applied(out)
  # Temporary, until ravepipeline sets it while reading its own stores: RAVE's
  # targets are read in a non-interactive R only with TAR_ASK=false
  expect_identical(out$env[["TAR_ASK"]], "false")
  expect_identical(out$env[["R_RPYMAT_CONDA_EXE"]], fx$conda_program)
  expect_identical(out$env[["R_RPYMAT_CONDA_PREFIX"]], file.path(fx$conda, "envs", "rave"))
  expect_path_with_bin(out, fx)
  # rpymat uses the environment the installer ships
  skip_if_not_installed("rpymat")
  expect_identical(true_path(out$env_path), true_path(file.path(fx$conda, "envs", "rave-rpymat-conda-env")))
})

test_that("write_env_records() writes the variables, each ended by a NUL byte, and then the end, into a file or a connection", {
  env <- c(SPACE = "one two", EMPTY = "", UNSET = NA, LETTER = "caf\u00e9", LINES = "first\nsecond")
  file <- file.path(cli_test_home(), "records")
  ravemanager:::write_env_records(env, file)
  bytes <- readBin(file, "raw", 1000)
  ends <- which(bytes == as.raw(0))
  expect_identical(ends[[length(ends)]], length(bytes))
  records <- mapply(function(from, to) rawToChar(bytes[from:to]), c(1L, ends[-length(ends)] + 1L), ends - 1L)
  Encoding(records) <- "UTF-8"
  expect_identical(records, c("SPACE=one two", "EMPTY=", "UNSET", "LETTER=caf\u00e9", "LINES=first\nsecond", "RAVE_RUN_END"))

  con <- rawConnection(raw(), open = "wb")
  on.exit(close(con), add = TRUE)
  ravemanager:::write_env_records(env, con)
  expect_identical(rawConnectionValue(con), bytes)
})

test_that("without the shipped conda, a pkg profile unsets rpymat's conda, even values set before", {
  fx <- new_pkg_root()
  res <- run_profile_child(fx, "pkg", env = c(
    RAVE_TEST_COMPARE = "true",
    R_RPYMAT_CONDA_EXE = "/elsewhere/condabin/conda",
    R_RPYMAT_CONDA_PREFIX = "/elsewhere/envs/lab"
  ))
  expect_nothing_fetched(res)
  out <- res$result

  expect_env_applied(out)
  expect_true(is.na(out$env[["R_RPYMAT_CONDA_EXE"]]))
  expect_true(is.na(out$env[["R_RPYMAT_CONDA_PREFIX"]]))
  # No bin folder: PATH is as it was
  expect_identical(out$env[["PATH"]], out$path_before)
})

test_that("applied twice, a pkg profile has its bin folder on PATH once, first", {
  fx <- new_pkg_root(bin = TRUE)
  res <- run_profile_child(fx, "pkg", env = c(RAVE_TEST_TIMES = "2"))
  expect_nothing_fetched(res)
  expect_path_with_bin(res$result, fx)
})

# Template folders as stage assets ships them; RAVE only checks the folder
make_template_folders <- function(fx, names) {
  for (name in names) {
    dir.create(file.path(fx$three_brain, name), recursive = TRUE)
  }
}

test_that("a pkg profile makes its template brain the account's when the account has none installed", {
  fx <- new_pkg_root()
  make_template_folders(fx, "cvs_avg35_inMNI152")
  res <- run_profile_child(fx, "pkg")
  expect_nothing_fetched(res)
  # RAVE's own fallback would be N27, which the installer does not ship
  expect_identical(res$result$settings$threeBrain_template_subject, "cvs_avg35_inMNI152")
  expect_identical(res$result$template_option, "cvs_avg35_inMNI152")
})

test_that("a pkg profile keeps the account's own template brain when it is installed, at every start", {
  skip_if_not_installed("yaml")
  fx <- new_pkg_root()
  make_template_folders(fx, c("cvs_avg35_inMNI152", "fsaverage"))
  dir.create(dirname(fx$settings_file), recursive = TRUE)
  asNamespace("yaml")$write_yaml(list(threeBrain_template_subject = "fsaverage"), fx$settings_file)
  res <- run_profile_child(fx, "pkg", env = c(RAVE_TEST_TIMES = "2"))
  expect_nothing_fetched(res)
  expect_identical(res$result$settings$threeBrain_template_subject, "fsaverage")
  expect_identical(res$result$template_option, "fsaverage")

  # An account's template brain that is not installed gives way to the profile's
  asNamespace("yaml")$write_yaml(list(threeBrain_template_subject = "N27"), fx$settings_file)
  res <- run_profile_child(fx, "pkg")
  expect_nothing_fetched(res)
  expect_identical(res$result$settings$threeBrain_template_subject, "cvs_avg35_inMNI152")
})

# ---- R's own folders: paths/r_user_data, paths/r_user_config, paths/r_user_cache ----

# Whether a path is a link (read_folder_link() is NA for a missing path)
is_link <- function(path) {
  target <- read_folder_link(path)
  !is.na(target) && nzchar(target)
}

# What a build shares with every account, next to the template brains: the
# snippets and a YAEL template
make_shared_content <- function(fx) {
  snippets <- file.path(fx$shared_data, "R", "raveio", "rave-gists-main")
  dir.create(snippets, recursive = TRUE)
  writeLines("# shared", file.path(snippets, "shared-snippet.R"))
  ants <- file.path(fx$shared_data, "R", "rpyANTs")
  dir.create(file.path(ants, "templates", "mni_x"), recursive = TRUE)
  list(snippets = snippets, ants = ants)
}

test_that("a pkg profile that names R's folders uses them: settings, snippets and YAEL templates follow, template brains stay shared", {
  fx <- new_pkg_root()
  user <- Sys.info()[["user"]]
  # the folders are named with single slashes (R's temporary folder has "//")
  plain <- function(path) gsub("/+", "/", path)
  own_data <- file.path(fx$base, "own data")
  config_dir <- file.path(fx$root, "UserPreferences", "shared", "users", user, "config")
  cache_dir <- file.path(fx$root, "UserPreferences", "shared", "users", user, "cache")
  fields <- fx$fields
  fields[["paths/r_user_data"]] <- own_data
  fields[["paths/r_user_config"]] <- file.path(fx$root, "UserPreferences", "shared", "users", "{user}", "config")
  fields[["paths/r_user_cache"]] <- file.path(fx$root, "UserPreferences", "shared", "users", "{user}", "cache")
  write_pkg_fields(fx$profile, fields)
  shared <- make_shared_content(fx)
  make_template_folders(fx, c("cvs_avg35_inMNI152", "N27"))

  res <- run_profile_child(fx, "pkg", env = c(RAVE_TEST_TIMES = "2"))
  expect_nothing_fetched(res)
  out <- res$result
  expect_identical(out$warnings, character())

  # The folders are made, and R uses them
  expect_true(all(dir.exists(c(own_data, config_dir, cache_dir))))
  expect_identical(out$env[["R_USER_DATA_DIR"]], true_path(own_data))
  expect_identical(out$env[["R_USER_CONFIG_DIR"]], plain(config_dir))
  expect_identical(out$env[["R_USER_CACHE_DIR"]], plain(cache_dir))

  # RAVE's settings are in the profile's config folder, not in the account's
  expect_true(file.exists(file.path(config_dir, "R", "raveio", "settings.yaml")))
  expect_false(file.exists(fx$settings_file))
  expect_identical(true_path(out$settings$data_dir), true_path(fx$data_dir))

  # The snippets: a link, in the profile's cache folder, to the shared ones
  expect_identical(out$snippet_dir, file.path(plain(cache_dir), "R", "raveio", "rave-gists-main"))
  expect_identical(true_path(read_folder_link(out$snippet_dir)), true_path(shared$snippets))
  expect_true(file.exists(file.path(out$snippet_dir, "shared-snippet.R")))

  # The settings folder was new, so the profile's template brain is the
  # account's, though RAVE's own first choice (N27) is installed; and it
  # stays at the next start
  expect_identical(out$settings$threeBrain_template_subject, "cvs_avg35_inMNI152")

  # The template brains are the ones every account shares, whatever R's data
  # folder is
  expect_identical(out$template_dir, true_path(fx$three_brain))

  # YAEL templates: rpyANTs looks in R's data folder, which links to the
  # shared one
  link <- file.path(own_data, "R", "rpyANTs")
  expect_identical(true_path(read_folder_link(link)), true_path(shared$ants))
  expect_true(dir.exists(file.path(link, "templates", "mni_x")))
})

test_that("with a settings folder that is not new, a pkg profile keeps the account's installed template brain", {
  skip_if_not_installed("yaml")
  fx <- new_pkg_root()
  config_dir <- file.path(fx$base, "my config")
  fields <- fx$fields
  fields[["paths/r_user_config"]] <- config_dir
  write_pkg_fields(fx$profile, fields)
  make_template_folders(fx, c("cvs_avg35_inMNI152", "N27"))
  dir.create(file.path(config_dir, "R", "raveio"), recursive = TRUE)
  asNamespace("yaml")$write_yaml(
    list(threeBrain_template_subject = "N27"), file.path(config_dir, "R", "raveio", "settings.yaml")
  )
  res <- run_profile_child(fx, "pkg")
  expect_nothing_fetched(res)
  expect_identical(res$result$settings$threeBrain_template_subject, "N27")
})

test_that("a pkg profile that names no cache folder never links the snippets in the account's own R cache folder", {
  fx <- new_pkg_root()
  shared <- make_shared_content(fx)
  res <- run_profile_child(fx, "pkg")
  expect_nothing_fetched(res)
  out <- res$result
  expect_identical(out$warnings, character())
  # R's cache folder is the account's own, in the scratch HOME: the build's
  # snippets are unpacked there, as a folder of the account's
  expect_true(startsWith(true_path(out$snippet_dir), true_path(fx$home)))
  expect_false(is_link(out$snippet_dir))
  expect_true(file.exists(file.path(out$snippet_dir, "snippet-test.R")))
  expect_false(file.exists(file.path(out$snippet_dir, "shared-snippet.R")))
  # R's data folder is the shared one: nothing links to itself
  expect_false(is_link(shared$ants))
  expect_identical(list.files(shared$ants), "templates")
})

test_that("a pkg profile that names the account's own R folders puts no link in them", {
  skip_if_no_processes()
  fx <- new_pkg_root()
  shared <- make_shared_content(fx)
  make_template_folders(fx, "cvs_avg35_inMNI152")
  # NOTE: OS-specific
  # Where plain R keeps its files for the account (the scratch home folder):
  # tools::R_user_dir(), which on Linux follows XDG (run_profile_child()
  # unsets the XDG variables); the config folder is the one this test's R has
  own <- if (test_on_windows()) {
    c(data = "AppData/Roaming/R/data", cache = "AppData/Local/R/cache")
  } else if (test_on_linux()) {
    c(data = ".local/share", cache = ".cache")
  } else {
    c(data = "Library/Application Support/org.R-project.R", cache = "Library/Caches/org.R-project.R")
  }
  own_data <- file.path(fx$home, own[["data"]])
  own_cache <- file.path(fx$home, own[["cache"]])
  fields <- fx$fields
  fields[["paths/r_user_data"]] <- own_data
  fields[["paths/r_user_config"]] <- fx$marker
  fields[["paths/r_user_cache"]] <- paste0("~/", own[["cache"]])
  write_pkg_fields(fx$profile, fields)

  res <- run_profile_child(fx, "pkg")
  expect_nothing_fetched(res)
  out <- res$result
  expect_identical(out$warnings, character())
  expect_identical(out$env[["R_USER_DATA_DIR"]], true_path(own_data))
  expect_true(file.exists(fx$settings_file))
  # no link to the shared snippets, and none to the shared YAEL templates
  snippets <- file.path(own_cache, "R", "raveio", "rave-gists-main")
  expect_false(is_link(snippets))
  expect_true(file.exists(file.path(snippets, "snippet-test.R")))
  expect_false(file.exists(file.path(own_data, "R", "rpyANTs")))
  expect_false(is_link(file.path(own_data, "R", "rpyANTs")))
  # the template brains are still the shared ones
  expect_identical(out$template_dir, true_path(fx$three_brain))
  expect_identical(out$settings$threeBrain_template_subject, "cvs_avg35_inMNI152")
})

test_that("a pkg profile keeps a YAEL folder that R's data folder has", {
  fx <- new_pkg_root()
  shared <- make_shared_content(fx)
  own_data <- file.path(fx$base, "own data")
  dir.create(file.path(own_data, "R", "rpyANTs", "templates", "mine"), recursive = TRUE)
  fields <- fx$fields
  fields[["paths/r_user_data"]] <- own_data
  write_pkg_fields(fx$profile, fields)
  res <- run_profile_child(fx, "pkg")
  expect_nothing_fetched(res)
  expect_identical(res$result$warnings, character())
  expect_false(is_link(file.path(own_data, "R", "rpyANTs")))
  expect_identical(list.files(file.path(own_data, "R", "rpyANTs", "templates")), "mine")
})

test_that("a folder for R's files that cannot be made is not used, with a warning", {
  fx <- new_pkg_root()
  blocked <- file.path(fx$base, "a file")
  file.create(blocked)
  fields <- fx$fields
  fields[["paths/r_user_config"]] <- file.path(blocked, "config")
  write_pkg_fields(fx$profile, fields)
  res <- run_profile_child(fx, "pkg")
  expect_nothing_fetched(res)
  out <- res$result
  expect_match(paste(out$warnings, collapse = "\n"), "paths/r_user_config", fixed = TRUE)
  expect_match(paste(out$warnings, collapse = "\n"), "cannot be created", fixed = TRUE)
  # R keeps the config folder it had: the settings are saved there
  expect_identical(out$env[["R_USER_CONFIG_DIR"]], fx$marker)
  expect_true(file.exists(fx$settings_file))
  expect_false(dir.exists(file.path(blocked, "config")))
})

test_that("a YAML profile keeps today's conda values and PATH, whatever conda and bin fields it has", {
  skip_if_not_installed("yaml")
  fx <- new_pkg_root(build = FALSE, conda = TRUE, bin = TRUE)
  fields <- as.list(fx$fields)
  config <- list(
    paths = list(
      share_root = fields[["paths/share_root"]],
      library = fields[["paths/library"]],
      data = fields[["paths/data"]],
      raw = fields[["paths/raw"]],
      bids = fields[["paths/bids"]],
      runtime_root = fields[["paths/runtime_root"]],
      conda = fx$stub_conda,
      bin = fx$bin
    ),
    conda = list(env_prefix = "rave")
  )
  # The file name gives the environment's prefix: "labprofile"
  profile <- file.path(fx$base, "lab-profile.yaml")
  asNamespace("yaml")$write_yaml(config, profile)

  res <- run_profile_child(fx, "defaults", profile = profile)
  expect_nothing_fetched(res)
  out <- res$result
  expect_identical(out$applied, true_path(profile))
  expect_identical(out$env[["R_RPYMAT_CONDA_EXE"]], fx$stub_conda)
  expect_identical(
    out$env[["R_RPYMAT_CONDA_PREFIX"]],
    file.path(true_path(fx$shared_data), "r-rpymat", "miniconda", "envs", "labprofile")
  )
  expect_identical(out$env[["PATH"]], out$path_before)
})

test_that("foreign_namespaces() lists a package loaded from another library", {
  skip_on_cran()
  base <- tempfile("foreign-")
  source_dir <- file.path(base, "rmforeigntest")
  dir.create(file.path(source_dir, "R"), recursive = TRUE)
  writeLines(c(
    "Package: rmforeigntest",
    "Version: 0.0.1",
    "Title: Stand-in Package for Tests",
    "Description: Loaded by the tests of ravemanager from a second library.",
    "License: MIT",
    "Author: Test",
    "Maintainer: Test <test@example.com>"
  ), file.path(source_dir, "DESCRIPTION"))
  writeLines("export(hello)", file.path(source_dir, "NAMESPACE"))
  writeLines("hello <- function() { 'hello' }", file.path(source_dir, "R", "hello.R"))

  second <- file.path(base, "second library")
  dir.create(second)
  output <- suppressWarnings(system2(
    file.path(R.home("bin"), "R"),
    c("CMD", "INSTALL", "--no-docs", "--no-test-load", "-l", shQuote(second), shQuote(source_dir)),
    stdout = TRUE, stderr = TRUE
  ))
  expect_true(dir.exists(file.path(second, "rmforeigntest")), info = paste(output, collapse = "\n"))

  loadNamespace("rmforeigntest", lib.loc = second)
  on.exit(unloadNamespace("rmforeigntest"), add = TRUE)

  rave_library <- file.path(base, "rave library")
  dir.create(rave_library)
  found <- foreign_namespaces(rave_library)
  expect_identical(found[["rmforeigntest"]], true_path(second))
  expect_false("stats" %in% names(found))
  expect_false("rmforeigntest" %in% names(foreign_namespaces(second)))

  # A library that links to the package counts as the package's library
  linked <- file.path(base, "linked library")
  dir.create(linked)
  link_folder(file.path(second, "rmforeigntest"), file.path(linked, "rmforeigntest"))
  expect_false("rmforeigntest" %in% names(foreign_namespaces(linked)))

  warned <- expect_warning(
    warn_foreign_namespaces(rave_library),
    "Loaded before RAVE's profile, from outside RAVE's library (a line in ~/.Rprofile?): ",
    fixed = TRUE
  )
  expect_match(
    conditionMessage(warned),
    sprintf("rmforeigntest (%s)", true_path(second)), fixed = TRUE
  )
})

test_that("warn_foreign_namespaces() is quiet when every package is RAVE's", {
  local_mocked_bindings(foreign_namespaces = function(lib) { character() })
  expect_no_warning(warn_foreign_namespaces(tempdir()))
})

# ---- Python packages added with `rave install py-<name>` -----------------------

# A stand-in Python environment: conda's record (conda-meta/*.json) lists
# `conda` packages, and a script in the place of its Python prints `pip` as
# the freeze lines of `python -m pip list --format=freeze`. Nothing real runs.
# Windows runs no script named python.exe, so conda_env_python() gives
# python.cmd there until `env` ends. withr deletes it all when `env` ends, so
# a test that calls this is skipped without withr.
stand_in_python_environment <- function(conda = character(), pip = character(),
                                        pip_fails = FALSE, python = TRUE, conda_meta = TRUE,
                                        env = parent.frame()) {
  skip_if_not_installed("withr")
  environment <- file.path(temp_path("python-env-"), "envs", "rave-rpymat-conda-env")
  dir.create(environment, recursive = TRUE)
  if (test_on_windows()) {
    testthat::local_mocked_bindings(conda_env_python = function(env) file.path(env, "python.cmd"),
                                    .package = "ravemanager", .env = env)
  }
  program <- conda_env_python(environment)
  if (conda_meta) {
    dir.create(file.path(environment, "conda-meta"))
  }
  for (file in conda) {
    writeLines("{}", file.path(environment, "conda-meta", file))
  }
  if (!python) {
    asNamespace("withr")$defer(unlink(dirname(dirname(environment)), recursive = TRUE), envir = env)
    return(environment)
  }
  if (test_on_windows()) {
    code <- c(
      "@echo off",
      if (pip_fails) "exit /b 1",
      'if not "%*"=="-m pip list --format=freeze" exit /b 1',
      paste("echo", pip)[seq_along(pip)],
      "exit /b 0"
    )
  } else {
    code <- c(
      "#!/bin/sh",
      if (pip_fails) "exit 1",
      'if [ "$1 $2 $3 $4" = "-m pip list --format=freeze" ]; then',
      sprintf("  printf '%%s\\n' %s", paste(shQuote(pip), collapse = " ")),
      "  exit 0",
      "fi",
      "exit 1"
    )
  }
  dir.create(dirname(program), showWarnings = FALSE)
  writeLines(code, program)
  Sys.chmod(program, "0755", use_umask = FALSE)
  asNamespace("withr")$defer(unlink(dirname(dirname(environment)), recursive = TRUE), envir = env)
  environment
}

test_that("python_pins() takes the conda pins from conda's record", {
  environment <- stand_in_python_environment(
    conda = c("numpy-1.26.4-py311h_0.json", "numpy-base-9.9.9-py311_0.json",
              "scipy-1.15.2-py311_1.json", "python-3.11.9-h_0.json"),
    pip = c("numpy==2.0.0", "scipy==1.15.3")
  )
  expect_identical(python_pins(environment, "conda"), c("numpy=1.26.4", "scipy=1.15.2"))
})

test_that("python_pins() takes the pip pins from pip's freeze output", {
  environment <- stand_in_python_environment(
    conda = c("numpy-1.26.4-py311h_0.json", "scipy-1.15.2-py311_1.json"),
    pip = c("Numpy==2.0.0", "requests==2.32.0", "scipy==1.15.3", "numpy-stl==3.1.0")
  )
  expect_identical(python_pins(environment, "pip"), c("numpy==2.0.0", "scipy==1.15.3"))
})

test_that("python_pins() gives each method its own scipy version when the sources differ", {
  environment <- stand_in_python_environment(
    conda = c("numpy-1.26.4-py311h_0.json", "scipy-1.15.2-py311_1.json"),
    pip = c("numpy==1.26.4", "scipy==1.15.3")
  )
  expect_identical(python_pins(environment, "conda")[[2]], "scipy=1.15.2")
  expect_identical(python_pins(environment, "pip")[[2]], "scipy==1.15.3")
})

test_that("python_pins() pins only what is installed", {
  environment <- stand_in_python_environment(
    conda = "scipy-1.15.2-py311_1.json", pip = "requests==2.32.0"
  )
  expect_identical(python_pins(environment, "conda"), "scipy=1.15.2")
  expect_identical(python_pins(environment, "pip"), character())

  environment <- stand_in_python_environment()
  expect_identical(python_pins(environment, "conda"), character())
  expect_identical(python_pins(environment, "pip"), character())
})

test_that("python_pins() stops when the environment's record cannot be read", {
  # No pins would let pip or conda replace numpy and scipy: it fails closed
  missing <- file.path(tempdir(), "no such environment")
  for (method in c("conda", "pip")) {
    expect_error(python_pins(missing, method), "cannot be read", fixed = TRUE)
    environment <- stand_in_python_environment(python = FALSE)
    expect_error(python_pins(environment, method), if (test_on_windows()) "there is no python.cmd" else "bin/python",
                 fixed = TRUE)
    expect_error(python_pins(environment, method), environment, fixed = TRUE)
  }
  environment <- stand_in_python_environment(conda_meta = FALSE)
  expect_error(python_pins(environment, "conda"), "conda-meta", fixed = TRUE)
  environment <- stand_in_python_environment(conda = "numpy-1.26.4-py311h_0.json", pip_fails = TRUE)
  expect_error(python_pins(environment, "pip"), "pip list", fixed = TRUE)
  # A read that lists neither package is no problem
  expect_identical(python_pins(stand_in_python_environment(), "conda"), character())
  expect_identical(python_pins(stand_in_python_environment(), "pip"), character())
})

test_that("install_py_packages() calls nothing when the pins cannot be read", {
  environment <- stand_in_python_environment(pip_fails = TRUE)
  called <- FALSE
  local_mocked_bindings(
    pkg_python_environment = function() environment,
    rpymat_add_packages = function(packages, ...) { called <<- TRUE }
  )
  error <- expect_error(install_py_packages("fftw", method = "pip"), "pip list")
  expect_s3_class(error, "rave_python_problem")
  expect_false(called)
})

test_that("install_py_packages() adds the conda pins to the one conda install", {
  environment <- stand_in_python_environment(
    conda = c("numpy-1.26.4-py311h_0.json", "scipy-1.15.2-py311_1.json")
  )
  seen <- list()
  local_mocked_bindings(
    pkg_python_environment = function() environment,
    rpymat_add_packages = function(packages, ...) {
      seen <<- c(seen, list(list(packages = packages, args = list(...))))
    }
  )
  install_py_packages(c("fftw", "mne"), method = "conda")
  expect_length(seen, 1L)
  expect_identical(seen[[1]]$packages, c("fftw", "mne", "numpy=1.26.4", "scipy=1.15.2"))
  expect_length(seen[[1]]$args, 0L)
})

test_that("install_py_packages() gives pip a constraints file with the pip pins", {
  environment <- stand_in_python_environment(
    pip = c("numpy==1.26.4", "scipy==1.15.3")
  )
  seen <- list()
  contents <- NULL
  local_mocked_bindings(
    pkg_python_environment = function() environment,
    rpymat_add_packages = function(packages, ...) {
      args <- list(...)
      # The path is quoted when a character in it needs that, as on Windows
      contents <<- readLines(gsub("^['\"]|['\"]$", "", args$pip_options[[2]]))
      seen <<- c(seen, list(list(packages = packages, args = args)))
    }
  )
  install_py_packages("threebrainpy", method = "pip")
  expect_length(seen, 1L)
  expect_identical(seen[[1]]$packages, "threebrainpy")
  expect_true(seen[[1]]$args$pip)
  expect_identical(seen[[1]]$args$pip_options[[1]], "-c")
  expect_identical(contents, c("numpy==1.26.4", "scipy==1.15.3"))
})

test_that("install_py_packages() quotes a constraints path the way reticulate quotes its own", {
  expect_identical(quote_pip_path("/tmp/a/constraints.txt"), "/tmp/a/constraints.txt")
  expect_identical(quote_pip_path("/tmp/a b/c.txt"), shQuote("/tmp/a b/c.txt"))
})

test_that("install_py_packages() adds no pins when nothing is installed, and stops without Python", {
  environment <- stand_in_python_environment()
  seen <- list()
  local_mocked_bindings(
    pkg_python_environment = function() environment,
    rpymat_add_packages = function(packages, ...) {
      seen <<- c(seen, list(list(packages = packages, args = list(...))))
    }
  )
  install_py_packages("fftw", method = "conda")
  install_py_packages("fftw", method = "pip")
  expect_identical(seen[[1]]$packages, "fftw")
  expect_identical(seen[[2]]$packages, "fftw")
  expect_null(seen[[2]]$args$pip_options)

  local_mocked_bindings(pkg_python_environment = function() "")
  expect_error(install_py_packages("fftw", method = "pip"), "Python for RAVE isn't installed", fixed = TRUE)
})

test_that("pkg_install_targets() prints the profile's library and Python, and puts the variables back", {
  skip_if_not_installed("rpymat")
  skip_if_not_installed("withr")
  fx <- new_pkg_root(conda = TRUE)
  asNamespace("withr")$local_envvar(
    RAVE_PKG_PROFILE = fx$profile, RAVE_PROFILE_PATH = NA, RAVE_PROFILE_STRICT = NA,
    R_RPYMAT_CONDA_EXE = "/before/condabin/conda", RAVE_LIB_PATH = NA
  )
  out <- capture.output(status <- pkg_install_targets())
  expect_identical(status, 0L)
  expect_identical(out, c(
    paste0("RAVE_TARGET_LIBRARY=", true_path(file.path(fx$programs, "current", "library"))),
    paste0("RAVE_TARGET_PYTHON=", true_path(file.path(fx$conda, "envs", "rave-rpymat-conda-env"))),
    "RAVE_TARGET_END"
  ))
  expect_identical(Sys.getenv("R_RPYMAT_CONDA_EXE"), "/before/condabin/conda")
  expect_identical(Sys.getenv("RAVE_LIB_PATH", unset = NA), NA_character_)

  # A profile named by RAVE_PROFILE_PATH, with a library of its own (a
  # profile's library must have ravemanager and rave)
  own <- file.path(fx$base, "my library")
  for (pkg in c("ravemanager", "rave")) {
    dir.create(file.path(own, pkg), recursive = TRUE)
    write_pkg_fields(file.path(own, pkg, "DESCRIPTION"), c(Package = pkg, Version = "0.0.1"))
  }
  fields <- fx$fields
  fields[["paths/library"]] <- own
  personal <- write_pkg_fields(file.path(fx$base, "personal.dcf"), fields)
  asNamespace("withr")$local_envvar(RAVE_PROFILE_PATH = personal, RAVE_PROFILE_STRICT = "true")
  out <- capture.output(status <- pkg_install_targets(python = TRUE))
  expect_identical(status, 0L)
  expect_identical(out[[1]], paste0("RAVE_TARGET_LIBRARY=", true_path(own)))

  # A profile given with --profile that has problems is an error
  unlink(own, recursive = TRUE)
  expect_error(capture.output(pkg_install_targets()), "has problems", fixed = TRUE)
})

test_that("profile_targets() gives a profile's library, Python environment and R data folder, and puts the variables back", {
  skip_if_not_installed("rpymat")
  skip_if_not_installed("withr")
  fx <- new_pkg_root(conda = TRUE)
  asNamespace("withr")$local_envvar(R_RPYMAT_CONDA_EXE = "/before/condabin/conda", R_USER_DATA_DIR = NA, RAVE_LIB_PATH = NA)
  targets <- profile_targets(fx$profile)
  expect_identical(names(targets), c("library", "python", "data", "conda_env", "config", "cache"))
  expect_identical(targets[["library"]], true_path(file.path(fx$programs, "current", "library")))
  expect_identical(targets[["python"]], true_path(file.path(fx$conda, "envs", "rave-rpymat-conda-env")))
  expect_identical(targets[["data"]], true_path(fx$shared_data))
  # The environment the profile names is that one
  expect_identical(targets[["conda_env"]], targets[["python"]])
  expect_identical(Sys.getenv("R_RPYMAT_CONDA_EXE"), "/before/condabin/conda")
  expect_identical(Sys.getenv("R_USER_DATA_DIR", unset = NA), NA_character_)
  expect_identical(Sys.getenv("RAVE_LIB_PATH", unset = NA), NA_character_)

  # No Python environment is "", while the profile still names where it
  # would be; a profile that cannot be used is an error
  unlink(file.path(fx$conda, "envs"), recursive = TRUE)
  targets <- profile_targets(fx$profile)
  expect_identical(targets[["python"]], "")
  expect_identical(
    targets[["conda_env"]],
    true_path(file.path(fx$conda, "envs", "rave-rpymat-conda-env"), mustWork = FALSE)
  )
  # Without the installer's conda (Python for RAVE unticked), too
  unlink(fx$conda, recursive = TRUE)
  targets <- profile_targets(fx$profile)
  expect_identical(targets[["python"]], "")
  expect_identical(
    targets[["conda_env"]],
    true_path(file.path(fx$conda, "envs", "rave-rpymat-conda-env"), mustWork = FALSE)
  )
  unlink(file.path(fx$programs, "current", "library"))
  expect_error(profile_targets(fx$profile))
})

test_that("profile_targets() gives R's config and cache folders as the profile has them", {
  skip_if_not_installed("withr")
  fx <- new_pkg_root()
  own_config <- file.path(fx$base, "my own config")
  asNamespace("withr")$local_envvar(
    R_USER_DATA_DIR = NA, R_USER_CONFIG_DIR = own_config, R_USER_CACHE_DIR = NA,
    RAVE_PROFILE_R_USER_DATA_DIR = NA, RAVE_PROFILE_R_USER_CONFIG_DIR = NA, RAVE_PROFILE_R_USER_CACHE_DIR = NA
  )
  own_cache <- current_r_dir("cache")
  # Without the fields: the account's own
  targets <- profile_targets(fx$profile)
  expect_identical(targets[["config"]], own_config)
  expect_identical(targets[["cache"]], own_cache)

  # With them: the folders the profile names, and its data folder
  plain <- function(path) gsub("/+", "/", path)
  fields <- fx$fields
  fields[["paths/r_user_data"]] <- file.path(fx$base, "own data")
  fields[["paths/r_user_config"]] <- file.path(fx$base, "users", "{user}", "config")
  fields[["paths/r_user_cache"]] <- file.path(fx$base, "users", "{user}", "cache")
  write_pkg_fields(fx$profile, fields)
  targets <- profile_targets(fx$profile)
  expect_identical(targets[["data"]], plain(file.path(fx$base, "own data")))
  expect_identical(targets[["config"]], plain(file.path(fx$base, "users", profile_user(), "config")))
  expect_identical(targets[["cache"]], plain(file.path(fx$base, "users", profile_user(), "cache")))
  # nothing is made, and the variables are as they were
  expect_false(dir.exists(file.path(fx$base, "users")))
  expect_identical(Sys.getenv("R_USER_CONFIG_DIR"), own_config)
  expect_identical(Sys.getenv("R_USER_CACHE_DIR", unset = NA), NA_character_)
  expect_identical(Sys.getenv("RAVE_PROFILE_R_USER_CACHE_DIR", unset = NA), NA_character_)
})

test_that("profile_targets() gives the environment paths/conda_env names, there or not", {
  skip_if_not_installed("rpymat")
  fx <- new_pkg_root(conda = TRUE)
  # The account's own conda and its environment, not there yet
  environment <- file.path(fx$base, "own conda", "envs", "rpymat-conda-env")
  fields <- fx$fields
  fields[["paths/conda_env"]] <- environment
  profile <- write_pkg_fields(file.path(fx$base, "own.dcf"), fields)
  targets <- profile_targets(profile)
  expect_identical(targets[["python"]], "")
  expect_identical(targets[["conda_env"]], true_path(environment, mustWork = FALSE))

  # There, it is the profile's Python environment, not the installer's
  dir.create(environment, recursive = TRUE)
  targets <- profile_targets(profile)
  expect_identical(targets[["python"]], true_path(environment))
  expect_identical(targets[["conda_env"]], true_path(environment))
})

test_that("pkg_install_targets() prints no Python without one, and stops for Python packages", {
  skip_if_not_installed("withr")
  fx <- new_pkg_root()
  asNamespace("withr")$local_envvar(RAVE_PKG_PROFILE = fx$profile, RAVE_PROFILE_PATH = NA, RAVE_PROFILE_STRICT = NA)
  out <- capture.output(status <- pkg_install_targets())
  expect_identical(status, 0L)
  expect_identical(out[-1], c("RAVE_TARGET_PYTHON=", "RAVE_TARGET_END"))

  expect_message(
    out <- capture.output(status <- pkg_install_targets(python = TRUE)),
    "Python for RAVE isn't installed", fixed = TRUE
  )
  expect_identical(status, 3L)
  expect_identical(out, character())
})

test_that("profile_comment_dir() gives the field, the installer's default, or nothing", {
  home <- "/Users/some one"
  dir <- function(config) ravemanager:::profile_comment_dir(config, home = home)
  build <- list(root = "/Applications/rave/current")
  default <- if (test_on_windows()) {
    "/Users/some one/AppData/Local/RAVE/comments"
  } else if (test_on_linux()) {
    "/Users/some one/.local/share/RAVE/comments"
  } else {
    "/Users/some one/Library/Application Support/RAVE/comments"
  }
  # the default is `comments` in the account's RAVE folder
  expect_identical(default, file.path(ravemanager:::rave_paths(home)$support, "comments"))
  expect_identical(dir(list(paths = list(), build = build)), default)
  expect_identical(dir(list(paths = list(comments = ""), build = build)), default)
  expect_identical(dir(list(paths = list(comments = NA_character_), build = build)), default)
  expect_identical(dir(list(paths = list(comments = "~/c d"), build = build)), "/Users/some one/c d")
  expect_identical(dir(list(paths = list(comments = "~"), build = build)), "/Users/some one")
  expect_identical(dir(list(paths = list(comments = "/Volumes/x/comments"))), "/Volumes/x/comments")
  # a `~` that is not the home folder stays
  expect_identical(dir(list(paths = list(comments = "/a/~/b"))), "/a/~/b")
  # another profile without the field keeps RAVE's own folder
  expect_null(dir(list(paths = list(data = "/d"))))
  expect_null(dir(list(paths = list(), build = list(root = ""))))
  expect_null(dir(list(paths = list(), build = list(root = NA_character_))))
  expect_null(ravemanager:::profile_comment_dir(list(paths = list(comments = "~/c")), home = ""))
  expect_null(dir(list()))
  expect_null(dir(NULL))
})

test_that("profile_problems() checks the shape of paths/comments when it is there", {
  fx_root <- tempfile("rave-comments-")
  dir.create(fx_root)
  on.exit(unlink(fx_root, recursive = TRUE), add = TRUE)
  config <- function(comments) {
    paths <- list(share_root = fx_root, runtime_root = "/r", data = "/d", raw = "/w", bids = "/b")
    paths$comments <- comments
    list(paths = paths)
  }
  problems <- function(comments) ravemanager:::profile_problems(config(comments))
  expect_identical(problems(NULL), character())
  expect_identical(problems(""), character())
  expect_identical(problems("~/Library/Application Support/RAVE/comments"), character())
  expect_identical(problems(full("/Volumes/x/comments")), character())
  expect_match(problems("./comments"), "config.paths.comments", fixed = TRUE)
  for (relative in c("comments", "~other/comments")) {
    expect_identical(problems(relative),
                     sprintf("paths/comments %s must start with %s or ~/", relative, path_start()))
  }
  expect_match(problems(TRUE), "config.paths.comments", fixed = TRUE)
})
