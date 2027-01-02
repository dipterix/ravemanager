# Tests for what the builds of both installers share: the helpers in
# installer/common/R/helpers.R, and what the shared steps
# (installer/common/steps) do with them. Offline; everything is written under
# tempdir(). The tests of build.sh are in macos/, those of build.py in windows/.

library(testthat)

build_test_installers <- local({
  here <- tryCatch(testthat::test_path(), error = function(e) ".")
  candidates <- c(file.path(here, "..", ".."), "installer")
  found <- candidates[file.exists(file.path(candidates, "common", "R", "helpers.R"))]
  if (!length(found)) {
    stop("Cannot find installer/common; run the tests from the repository root")
  }
  normalizePath(found[[1]], winslash = "/")
})
# Into this file's own environment: the other tests of this R don't see them
source(file.path(build_test_installers, "common", "R", "helpers.R"), local = TRUE)

build_test_checkout <- dirname(build_test_installers)
build_test_rscript <- file.path(R.home("bin"), if (test_on_windows()) "Rscript.exe" else "Rscript")
build_test_dead_env <- stats::setNames(rep(.build_dead_proxy, length(.build_proxy_vars)), .build_proxy_vars)

# ---- The files that say what a build is ---------------------------------------

# NOTE: OS-specific
# The fields of BUILD on this system: FrameworkDir and MinMacOS on macOS only,
# MiniforgeVersion everywhere but Linux
build_test_on_macos <- !test_on_windows() && !test_on_linux()
build_test_fields <- c("BuildId", "Date", "RVersion", "RMinor", if (build_test_on_macos) "FrameworkDir",
                       "Arch", if (build_test_on_macos) "MinMacOS", "RavemanagerCommit", "PipelinesCommit",
                       "GistsCommit", "PandocVersion", "PythonVersion", if (!test_on_linux()) "MiniforgeVersion",
                       "NodeVersion", "Templates")

test_that("write_build", {
  f <- tempfile(fileext = ".dcf")
  on.exit(unlink(f))
  vals <- as.list(setNames(paste("v", seq_along(build_test_fields)), build_test_fields))
  vals$Templates <- "cvs_avg35_inMNI152,fsaverage,N27"
  vals$BuildId <- "2026.12.0"
  write_build(f, vals)
  x <- read.dcf(f)
  expect_equal(nrow(x), 1L)
  expect_equal(colnames(x), build_test_fields)
  expect_equal(unname(x[1, ]), unname(unlist(vals[build_test_fields])))
  # Lines end with LF on Windows too
  expect_false(as.raw(13) %in% readBin(f, "raw", file.size(f)))

  expect_error(write_build(f, vals[-1]), "BuildId")
  expect_error(write_build(f, c(vals, list(Bogus = "1"))), "Bogus")
})

test_that("write_lock", {
  f <- tempfile(fileext = ".dcf")
  on.exit(unlink(f))
  lock <- data.frame(Package = c("a", "b"), Version = c("1.0", "2.1"),
                     Repository = c("CRAN", "r-universe"),
                     SHA256 = c("aa", "bb"), stringsAsFactors = FALSE)
  write_lock(f, lock)
  x <- read.dcf(f)
  expect_equal(colnames(x), c("Package", "Version", "Repository", "SHA256"))
  expect_equal(x[, "Package"], c("a", "b"))
  expect_error(write_lock(f, lock[, -1]), "Package")
})

design_profile <- function(root, runtime_root = "/tmp/tmp-rave-cache-{user_md5}") {
  c("paths/share_root" = root,
    "paths/library" = paste0(root, "/current/library"),
    "paths/r_user_data" = paste0(root, "/UserPreferences/shared/data"),
    "paths/r_user_config" = paste0(root, "/UserPreferences/shared/users/{user}/config"),
    "paths/r_user_cache" = paste0(root, "/UserPreferences/shared/users/{user}/cache"),
    "paths/data" = paste0(root, "/data/data_dir"),
    "paths/raw" = paste0(root, "/data/raw_dir"),
    "paths/bids" = paste0(root, "/data/bids_dir"),
    "paths/runtime_root" = runtime_root,
    "paths/comments" = "~/Library/Application Support/RAVE/comments",
    "paths/pandoc" = paste0(root, "/ExternBin/pandoc"),
    "paths/conda" = paste0(root, "/ExternBin/conda"),
    "paths/bin" = paste0(root, "/bin"),
    "conda/env_prefix" = "rave",
    "threeBrain/template_subject" = "cvs_avg35_inMNI152",
    "build/root" = paste0(root, "/current"))
}

test_that("write_installer_profile", {
  f <- tempfile(fileext = ".dcf")
  on.exit(unlink(f))
  write_installer_profile(f)
  x <- read.dcf(f)
  expect_equal(nrow(x), 1L)
  expect_equal(x[1, ], design_profile("/Applications/rave"))

  root <- paste0("/Users/some one/My   Drive/", strrep("a", 120 - 30 - 5), "/rave")
  root <- paste0(root, strrep("b", 120 - nchar(root)))
  expect_equal(nchar(root), 120L)
  expect_true(grepl("   ", root, fixed = TRUE))
  write_installer_profile(f, root = root)
  x <- read.dcf(f)
  expect_equal(nrow(x), 1L)
  expect_equal(x[1, ], design_profile(root))

  write_installer_profile(f, root = root, runtime_root = "/scratch/rt {user}")
  x <- read.dcf(f)
  expect_equal(x[1, ], design_profile(root, "/scratch/rt {user}"))

  # Windows: the files have a root of their own, and paths/bin names more than
  # one folder
  write_installer_profile(f, root = "C:/Programs/RAVE", files = "C:/Local/RAVE", comments = "C:/Local/RAVE/comments",
                          bin = c("C:/Programs/RAVE/bin", "C:/Programs/RAVE/ExternBin/pandoc"))
  x <- read.dcf(f)[1, ]
  programs <- c("paths/library", "paths/pandoc", "paths/conda", "build/root")
  files <- c("paths/share_root", "paths/r_user_data", "paths/r_user_config", "paths/r_user_cache", "paths/data",
             "paths/raw", "paths/bids", "paths/comments")
  expect_true(all(startsWith(x[programs], "C:/Programs/RAVE/")))
  expect_true(all(startsWith(paste0(x[files], "/"), "C:/Local/RAVE/")))
  expect_equal(x[["paths/bin"]], "C:/Programs/RAVE/bin;C:/Programs/RAVE/ExternBin/pandoc")
})

# ---- State and package sets ---------------------------------------------------

test_that("the build state reads back what each stage wrote", {
  tmp <- build_test_scratch()
  dir.create(file.path(tmp, "state"))
  build_state_write(tmp, "r", list(RVersion = "4.6.2", FrameworkDir = "4.6"))
  build_state_write(tmp, "assets", list(PipelinesCommit = "abc", Templates = "a, b"))
  state <- build_state_read(tmp)
  expect_identical(state[["RVersion"]], "4.6.2")
  expect_identical(state[["Templates"]], "a, b")
  expect_identical(sort(names(state)), sort(c("RVersion", "FrameworkDir", "PipelinesCommit", "Templates")))
  expect_identical(build_state_need(state, c("RVersion", "PipelinesCommit")),
                   c(RVersion = "4.6.2", PipelinesCommit = "abc"))
  # NOTE: OS-specific
  # On Linux stage r records the version of Ubuntu's pandoc
  expect_error(build_state_need(state, c("PandocVersion", "GistsCommit")),
               sprintf("run stage %s first", if (test_on_linux()) "r" else "pandoc"), fixed = TRUE)
  expect_error(build_state_need(state, "GistsCommit"), "run stage assets first", fixed = TRUE)
  # A stage writes its file again from scratch
  build_state_write(tmp, "r", list(RVersion = "4.6.1"))
  expect_identical(build_state_read(tmp)[["RVersion"]], "4.6.1")
  expect_false("FrameworkDir" %in% names(build_state_read(tmp)))
})

test_that("the package sets come from R/aaa.R, without rave_devops", {
  sets <- rave_package_sets(file.path(build_test_checkout, "R", "aaa.R"))
  expect_identical(names(sets), c("rave_depends", "rave_packages", "rave_suggests"))
  expect_true("ravepipeline" %in% sets$rave_depends)
  expect_true("ravebuiltins" %in% sets$rave_packages)
  shipped <- shipped_packages(sets)
  expect_true(all(c("rave", "pak", "docopt", "threeBrain", "rutabaga") %in% shipped))
  expect_false(anyDuplicated(shipped) > 0)
  # Only in rave_devops
  expect_false(any(c("lintr", "devtools", "usethis") %in% shipped))
  expect_false("ravemanager" %in% shipped)
})

test_that("the pipelines' packages that no library has are listed, through every sub-pipeline and module", {
  tmp <- build_test_scratch()
  src <- file.path(tmp, "rave-pipelines-0123abc")
  dcf <- function(dir, file, fields) {
    dir.create(dir, recursive = TRUE, showWarnings = FALSE)
    write.dcf(as.data.frame(fields, check.names = FALSE), file.path(dir, file),
              width = 10000, keep.white = names(fields))
  }
  dcf(src, "RAVE-CONFIG", list(
    Package = "rave-pipelines", Type = "rave-pipeline-collection",
    Depends = "R (>= 4.1.0)",
    Imports = "\n    dipsaus (>= 0.2),\n    checkmate,\n    utils",
    SubPipelines = "\n    modules/a,\n    modules/b",
    InteractiveModules = "\n    modules/a,\n    modules/c,\n    modules/d"
  ))
  # A sub-pipeline that is itself a collection; its sub-pipelines are
  # relative to its own folder
  dcf(file.path(src, "modules", "a"), "DESCRIPTION", list(
    Package = "a", Type = "rave-pipeline-collection", Imports = "lme4, dipsaus",
    SubPipelines = "inner"
  ))
  dcf(file.path(src, "modules", "a", "inner"), "DESCRIPTION", list(
    Package = "inner", Type = "rave-pipeline-default", LinkingTo = "zoo"
  ))
  dcf(file.path(src, "modules", "b"), "DESCRIPTION", list(
    Package = "b", Type = "rave-pipeline-default", Depends = "R (>= 4.1), Rcpp (>= 1.0)"
  ))
  # A module only in InteractiveModules (its packages are needed when it opens)
  dcf(file.path(src, "modules", "c"), "DESCRIPTION", list(
    Package = "c", Type = "rave-pipeline-default", Imports = "DT"
  ))
  # modules/d has no configuration file: nothing to check
  dir.create(file.path(src, "modules", "d"), recursive = TRUE)

  lib <- file.path(tmp, "lib")
  r_lib <- file.path(tmp, "R library")
  for (pkg in c("dipsaus", "Rcpp")) dcf(file.path(lib, pkg), "DESCRIPTION", list(Package = pkg))
  dcf(file.path(r_lib, "utils"), "DESCRIPTION", list(Package = "utils"))
  # A folder without DESCRIPTION is not an installed package
  dir.create(file.path(lib, "checkmate"))

  missing <- pipeline_missing_packages(src, c(lib, r_lib))
  expect_setequal(missing, c("checkmate", "lme4", "zoo", "DT"))
  expect_false(anyDuplicated(missing) > 0)

  # Every package present: nothing is listed
  for (pkg in missing) dcf(file.path(lib, pkg), "DESCRIPTION", list(Package = pkg))
  expect_identical(pipeline_missing_packages(src, c(lib, r_lib)), character())

  # The top folder must have a RAVE-CONFIG or DESCRIPTION, as for ravepipeline
  expect_error(pipeline_missing_packages(file.path(src, "modules", "d"), lib),
               "has no RAVE-CONFIG or DESCRIPTION")
})

# ---- The library --------------------------------------------------------------

test_that("a package's SHA256 is the tree hash the README defines", {
  tmp <- build_test_scratch()
  pkg <- file.path(tmp, "a package")
  dir.create(file.path(pkg, "sub", "dir"), recursive = TRUE)
  writeLines("one", file.path(pkg, "a b.txt"))
  writeLines("two", file.path(pkg, "B.txt"))
  writeLines("three", file.path(pkg, ".hidden"))
  writeBin(as.raw(0:255), file.path(pkg, "sub", "dir", "z.bin"))
  writeLines("four", file.path(pkg, "sub", "a.txt"))

  if (test_on_windows()) {
    script <- file.path(tmp, "tree_hash.py")
    writeLines(c(
      "import hashlib, os, sys", "os.chdir(sys.argv[1])",
      "files = [os.path.join(d, f)[2:].replace(os.sep, '/') for d, _, names in os.walk('.') for f in names]",
      "lines = [hashlib.sha256(open(f, 'rb').read()).hexdigest() + '  ' + f for f in sorted(files, key=str.encode)]",
      "print(hashlib.sha256(''.join(line + '\\n' for line in lines).encode()).hexdigest())"
    ), script)
    expected <- system2(test_python(), c("-I", shQuote(script), shQuote(pkg)), stdout = TRUE)
  } else {
    file.symlink("a b.txt", file.path(pkg, "a link"))
    # The README's one-liner (links are not files: find -type f skips them)
    shell <- system2("/bin/bash", c("-c", shQuote(paste(
      "cd \"$0\" && /usr/bin/find . -type f | /usr/bin/sed 's|^\\./||' | LC_ALL=C /usr/bin/sort |",
      "/usr/bin/tr '\\n' '\\0' | /usr/bin/xargs -0 /usr/bin/shasum -a 256 | /usr/bin/shasum -a 256"
    )), shQuote(pkg)), stdout = TRUE)
    expected <- substr(shell[[1]], 1, 64)
  }
  expect_match(expected, "^[0-9a-f]{64}$")
  expect_identical(package_tree_sha256(pkg), expected)

  # Any change to a file changes it
  writeLines("five", file.path(pkg, "sub", "a.txt"))
  expect_false(identical(package_tree_sha256(pkg), expected))
})

test_that("LOCK has one record per package folder, with its repository and tree hash", {
  tmp <- build_test_scratch()
  lib <- file.path(tmp, "library")
  for (pkg in c("zeta", "Alpha", "mid")) {
    dir.create(file.path(lib, pkg), recursive = TRUE)
  }
  writeLines(c("Package: zeta", "Version: 1.0", "Repository: CRAN",
               "RemoteRepos: https://cloud.r-project.org"), file.path(lib, "zeta", "DESCRIPTION"))
  writeLines(c("Package: Alpha", "Version: 2.0", "Repository: https://rave-ieeg.r-universe.dev"),
             file.path(lib, "Alpha", "DESCRIPTION"))
  writeLines(c("Package: mid", "Version: 3.0"), file.path(lib, "mid", "DESCRIPTION"))
  dir.create(file.path(lib, "not a package"))
  writeLines("x", file.path(lib, ".DS_Store"))

  lock <- library_lock(lib)
  expect_identical(names(lock), c("Package", "Version", "Repository", "SHA256"))
  expect_identical(lock$Package, c("Alpha", "mid", "zeta"))
  expect_identical(lock$Version, c("2.0", "3.0", "1.0"))
  expect_identical(lock$Repository, c("https://rave-ieeg.r-universe.dev", "local",
                                      "https://cloud.r-project.org"))
  expect_identical(lock$SHA256[[3]], package_tree_sha256(file.path(lib, "zeta")))

  f <- file.path(tmp, "LOCK")
  write_lock(f, lock)
  expect_identical(unname(read.dcf(f)[, "Package"]), c("Alpha", "mid", "zeta"))

  dir.create(file.path(lib, "00LOCK-zeta"))
  expect_error(library_lock(lib), "00LOCK-zeta", fixed = TRUE)
})

test_that("the load check reports packages that fail, and namespaces from another library", {
  tmp <- build_test_scratch()
  lib <- file.path(tmp, "shipped library")
  other <- file.path(tmp, "other library")
  build_test_package(tmp, "ravebuildtestb", other)
  build_test_package(tmp, "ravebuildtesta", lib, imports = "ravebuildtestb",
                     lib_paths = c(lib, other))
  build_test_package(tmp, "ravebuildtestc", lib, fail_on_load = TRUE)

  res <- check_loads(lib, rscript = build_test_rscript, lib_paths = c(lib, other),
                     env = build_test_dead_env)
  expect_identical(res$packages, c("ravebuildtesta", "ravebuildtestc"))
  expect_identical(names(res$failed), "ravebuildtestc")
  expect_match(res$failed[["ravebuildtestc"]], "this package cannot load", fixed = TRUE)
  expect_identical(names(res$foreign), "ravebuildtestb")
  expect_identical(unname(res$foreign), true_path(file.path(other, "ravebuildtestb")))

  # The shipped library alone: the import is missing
  res <- check_loads(lib, rscript = build_test_rscript, env = build_test_dead_env)
  expect_identical(sort(names(res$failed)), c("ravebuildtesta", "ravebuildtestc"))
  expect_length(res$foreign, 0L)

  # What stage check makes of it
  ctx <- list(library = lib, rscript = build_test_rscript)
  expect_output(check <- check_library_loads(ctx, build_test_dead_env),
                "ravebuildtestc does not load: .*this package cannot load")
  expect_identical(check, list(ok = FALSE, line = "loaded: 0/2"))
  ctx$library <- other
  expect_output(check <- check_library_loads(ctx, build_test_dead_env), "Loading every package of")
  expect_identical(check, list(ok = TRUE, line = "loaded: 1/1"))
  # An empty library is no library that loads
  ctx$library <- file.path(tmp, "empty")
  dir.create(ctx$library)
  expect_output(check <- check_library_loads(ctx, build_test_dead_env))
  expect_identical(check, list(ok = FALSE, line = "loaded: 0/0"))
})

test_that("stage check compares ravemanager with the checkout, and pandoc with its pin", {
  tmp <- build_test_scratch()
  ctx <- list(library = file.path(tmp, "library"), checkout = file.path(tmp, "checkout"))
  dir.create(ctx$checkout)
  writeLines("Version: 1.0", file.path(ctx$checkout, "DESCRIPTION"))
  expect_identical(check_ravemanager(ctx), list(ok = FALSE, line = "ravemanager: missing (checkout 1.0)"))
  build_test_description(ctx$library, "ravemanager")
  expect_identical(check_ravemanager(ctx), list(ok = TRUE, line = "ravemanager: 1.0 (checkout 1.0)"))
  writeLines("Version: 1.0.1", file.path(ctx$checkout, "DESCRIPTION"))
  expect_identical(check_ravemanager(ctx), list(ok = FALSE, line = "ravemanager: 1.0 (checkout 1.0.1)"))

  pandoc <- echo_program("pandoc 3.7.0.2", "pandoc", dir = tmp)
  expect_identical(check_pandoc(pandoc, "3.7.0.2"), list(ok = TRUE, line = "pandoc: 3.7.0.2"))
  expect_identical(check_pandoc(pandoc, "3.8"),
                   list(ok = FALSE, line = "pandoc: failed (expected 3.8, got: pandoc 3.7.0.2)"))
  expect_identical(check_pandoc(file.path(tmp, "none"), "3.8"),
                   list(ok = FALSE, line = "pandoc: failed (expected 3.8, got: )"))
})

# ---- Python and Node.js -------------------------------------------------------

test_that("the Python LOCK lists the conda and pip packages of the base and every environment, with source and license", {
  tmp <- build_test_scratch()
  root <- file.path(tmp, "conda")
  env <- file.path(root, "envs", "rave-rpymat-conda-env")
  forge <- "https://conda.anaconda.org/conda-forge/osx-arm64"
  # The base's records as the Miniforge installer writes them, and on one line
  build_test_conda_meta(root, "conda", "26.9.4", forge, indent = 4L)
  build_test_conda_meta(root, "python", "3.12.8", forge, "Python-2.0", indent = 0L)
  build_test_conda_meta(env, "python", "3.11.9", forge, "Python-2.0")
  build_test_conda_meta(env, "numpy", "2.3.1", "conda-forge")
  build_test_conda_meta(env, "tzdata", "2026a", "https://conda.anaconda.org/conda-forge/noarch", NA)
  build_test_conda_meta(env, "mkl", "2023.1.0", "https://repo.anaconda.com/pkgs/main/osx-arm64",
                        "LicenseRef-ProprietaryIntel")
  # conda's own dist-info: the package is listed once, from conda-meta
  build_test_dist_info(env, "numpy", "2.3.1", installer = "conda")
  build_test_dist_info(env, "mne", "1.10.0", headers = "License-Expression: BSD-3-Clause")
  build_test_dist_info(env, "antspyx", "0.6.1", headers = "License: Apache 2.0")
  build_test_dist_info(env, "mat73", "0.65", headers = c(
    "License: UNKNOWN", "Classifier: Programming Language :: Python :: 3",
    "Classifier: License :: OSI Approved :: MIT License"))
  build_test_dist_info(env, "localpkg", "0.1",
                       direct_url = '{"url": "file:///Users/someone/src/localpkg", "dir_info": {}}')

  lock <- python_lock(root)
  expect_identical(names(lock), c("Environment", "Package", "Version", "Repository", "License"))
  expect_identical(lock$Environment, c("base", "base", rep("rave-rpymat-conda-env", 8L)))
  expect_identical(lock$Package, c("conda", "python", "antspyx", "localpkg", "mat73", "mkl", "mne",
                                   "numpy", "python", "tzdata"))
  expect_identical(lock$Version, c("26.9.4", "3.12.8", "0.6.1", "0.1", "0.65", "2023.1.0", "1.10.0",
                                   "2.3.1", "3.11.9", "2026a"))
  expect_identical(lock$Repository, c(
    "conda-forge", "conda-forge", "PyPI", "file:///Users/someone/src/localpkg", "PyPI",
    "https://repo.anaconda.com/pkgs/main", "PyPI", "conda-forge", "conda-forge", "conda-forge"))
  expect_identical(lock$License, c(
    "BSD-3-Clause", "Python-2.0", "Apache 2.0", "unknown", "MIT License",
    "LicenseRef-ProprietaryIntel", "BSD-3-Clause", "BSD-3-Clause", "Python-2.0", "unknown"))

  # Only conda-forge and PyPI pass, and nothing proprietary but Microsoft's runtime DLLs
  expect_identical(python_lock_problems(lock), c(
    "rave-rpymat-conda-env: localpkg 0.1 comes from file:///Users/someone/src/localpkg",
    "rave-rpymat-conda-env: mkl 2023.1.0 comes from https://repo.anaconda.com/pkgs/main",
    "rave-rpymat-conda-env: mkl 2023.1.0 is proprietary (LicenseRef-ProprietaryIntel)"))
  forge <- data.frame(Environment = "base", Package = c("mkl", "vc14_runtime"), Version = "1", Repository = "conda-forge",
                      License = c("LicenseRef-IntelSimplifiedSoftwareOct2022", "LicenseRef-MicrosoftVisualCpp2015-2022Runtime"))
  expect_identical(python_lock_problems(forge),
                   "base: mkl 1 is proprietary (LicenseRef-IntelSimplifiedSoftwareOct2022)")
  expect_identical(python_lock_problems(lock[lock$Repository %in% c("conda-forge", "PyPI"), ]), character())

  path <- file.path(tmp, "LOCK")
  write_python_lock(root, path)
  written <- read.dcf(path)
  expect_identical(colnames(written), names(lock))
  expect_identical(unname(written[, "Package"]), lock$Package)
  expect_identical(unname(written[, "License"]), lock$License)
})

test_that("library_extras() names the packages outside the hard-dependency closure of what ships", {
  tmp <- build_test_scratch()
  lib <- file.path(tmp, "lib")
  build_test_description(lib, "keepme", Imports = "depA (>= 1.0),\n    methods", LinkingTo = "depL",
                         Suggests = "suggested")
  build_test_description(lib, "depA", Depends = "R (>= 4.1), depB")
  build_test_description(lib, "depB")
  build_test_description(lib, "depL")
  build_test_description(lib, "suggested")
  build_test_description(lib, "extra", Imports = "depA")
  dir.create(file.path(lib, "not-a-package"))
  expect_identical(library_extras(lib, "keepme"), c("extra", "suggested"))
  expect_identical(library_extras(lib, c("keepme", "extra", "suggested")), character())
  expect_identical(library_extras(lib, c("keepme", "not-installed")), c("extra", "suggested"))
})

test_that("library_stale() names the packages built for another R minor, or never built", {
  tmp <- build_test_scratch()
  lib <- file.path(tmp, "lib")
  build_test_description(lib, "current", Built = "R 4.6.2; aarch64-apple-darwin20; 2026-11-01 10:00:00 UTC; unix")
  build_test_description(lib, "current0", Built = "R 4.6.0; ; 2026-05-01 10:00:00 UTC; unix")
  build_test_description(lib, "older", Built = "R 4.5.3; aarch64-apple-darwin20; 2026-01-01 10:00:00 UTC; unix")
  build_test_description(lib, "unbuilt")
  expect_identical(library_stale(lib, "4.6"), c("older", "unbuilt"))
  expect_identical(library_stale(file.path(tmp, "no library"), "4.6"), character())
})

test_that("library_source_builds() names the packages with compiled code that pak built from source", {
  tmp <- build_test_scratch()
  lib <- file.path(tmp, "lib")
  build_test_description(lib, "zcompiled", NeedsCompilation = "yes", RemotePkgPlatform = "source")
  build_test_description(lib, "acompiled", NeedsCompilation = "yes", RemotePkgPlatform = "source")
  build_test_description(lib, "binary", NeedsCompilation = "yes",
                         RemotePkgPlatform = "aarch64-apple-darwin20")
  build_test_description(lib, "pureR", NeedsCompilation = "no", RemotePkgPlatform = "source")
  build_test_description(lib, "notpak", NeedsCompilation = "yes")
  build_test_description(lib, "nofield", RemotePkgPlatform = "source")
  expect_identical(library_source_builds(lib), c("acompiled", "zcompiled"))
  expect_identical(library_source_builds(file.path(tmp, "no library")), character())
})

test_that("stage assets puts unpacked snippets in the shared-data payload", {
  tmp <- build_test_scratch()
  src <- file.path(tmp, "src", "rave-gists-0123456789abcdef0123456789abcdef01234567")
  dir.create(file.path(src, "sub dir"), recursive = TRUE)
  writeLines("# one", file.path(src, "one.R"))
  writeLines("# two", file.path(src, "sub dir", "two.R"))
  zip <- file.path(tmp, "gists.zip")
  build_test_zip(zip, src)

  shared <- file.path(tmp, "shared")
  dir.create(file.path(shared, "R", "raveio"), recursive = TRUE)
  target <- install_shared_snippets(zip, shared, tmpdir = file.path(tmp, "work"))
  expect_identical(target, file.path(shared, "R", "raveio", "rave-gists-main"))
  expect_identical(readLines(file.path(target, "one.R")), "# one")
  expect_identical(readLines(file.path(target, "sub dir", "two.R")), "# two")
  expect_identical(sort(list.files(file.path(shared, "R", "raveio"))), "rave-gists-main")

  # A second call replaces what was there
  file.create(file.path(target, "stale.R"))
  install_shared_snippets(zip, shared, tmpdir = file.path(tmp, "work"))
  expect_false(file.exists(file.path(target, "stale.R")))
  expect_true(file.exists(file.path(target, "one.R")))

  # An archive without a folder is refused
  empty <- file.path(tmp, "empty.zip")
  writeLines("x", file.path(tmp, "loose.txt"))
  build_test_zip(empty, file.path(tmp, "loose.txt"))
  expect_error(install_shared_snippets(empty, shared, tmpdir = file.path(tmp, "work")), "one folder")

  # The stage calls it with the gists archive, and expects the folder
  assets <- readLines(file.path(build_test_installers, "common", "steps", "assets.R"))
  expect_true(any(grepl("install_shared_snippets(gists_zip, shared", assets, fixed = TRUE)))
  expect_true(any(grepl('"rave-gists-main"', assets, fixed = TRUE)))
})

test_that("template zips are named by their URL, so a new release downloads again", {
  url <- "https://github.com/dipterix/threeBrain-sample/releases/download/%s/N27_fs.zip"
  a <- template_zip_path("/b/downloads", "N27", sprintf(url, "1.0.0"))
  b <- template_zip_path("/b/downloads", "N27", sprintf(url, "1.0.1"))
  expect_false(identical(a, b))
  expect_identical(a, template_zip_path("/b/downloads", "N27", sprintf(url, "1.0.0")))
  expect_identical(dirname(a), "/b/downloads/templates")
  expect_match(basename(a), "^N27-[0-9a-f]{12}[.]zip$")
})

test_that("stage assets removes the template zips the pins no longer name, older releases included", {
  downloads <- file.path(build_test_scratch(), "downloads")
  dir.create(file.path(downloads, "templates"), recursive = TRUE)
  url <- "https://github.com/dipterix/threeBrain-sample/releases/download/%s/%s_fs.zip"
  keep <- template_zip_path(downloads, "cvs_avg35_inMNI152", sprintf(url, "1.0.1", "cvs_avg35_inMNI152"))
  stale <- c(
    template_zip_path(downloads, "cvs_avg35_inMNI152", sprintf(url, "1.0.0", "cvs_avg35_inMNI152")),
    template_zip_path(downloads, "N27", sprintf(url, "1.0.0", "N27")),
    template_zip_path(downloads, "fsaverage", sprintf(url, "1.0.0", "fsaverage"))
  )
  file.create(c(keep, stale))
  expect_setequal(remove_stale_template_zips(downloads, keep), stale)
  expect_identical(list.files(file.path(downloads, "templates"), full.names = TRUE), keep)
  expect_identical(remove_stale_template_zips(downloads, keep), character())
  expect_identical(remove_stale_template_zips(file.path(downloads, "none"), keep), character())

  # The stage calls it with the zips it just downloaded, before going offline
  assets <- readLines(file.path(build_test_installers, "common", "steps", "assets.R"))
  at <- function(pattern) grep(pattern, assets, fixed = TRUE)[1]
  expect_false(is.na(at("remove_stale_template_zips(ctx$downloads, zips)")))
  expect_lt(at("download_https(urls[[name]], zips[[name]])"), at("remove_stale_template_zips(ctx$downloads, zips)"))
  expect_lt(at("remove_stale_template_zips(ctx$downloads, zips)"), at("build_go_offline()"))
})

test_that("the completeness check names what a second configure_python() changed, outside pkgs/", {
  tmp <- build_test_scratch()
  root <- file.path(tmp, "conda")
  env <- file.path(root, "envs", "rave-rpymat-conda-env")
  dir.create(file.path(env, "bin"), recursive = TRUE)
  dir.create(file.path(root, "pkgs"))
  writeLines("x", file.path(env, "bin", "python"))
  # Stand-ins for configure_python(): one that installs nothing (conda may
  # touch its package cache), and one that writes into the environment
  quiet <- function() writeLines("cache", file.path(root, "pkgs", "urls.txt"))
  writer <- function() {
    writeLines("new", file.path(env, "added.txt"))
    writeLines("longer", file.path(env, "bin", "python"))
  }
  expect_identical(changes_made_by(root, quiet, skip = file.path(root, "pkgs")), character())
  expect_identical(changes_made_by(root, writer, skip = file.path(root, "pkgs")), c(
    "added: envs/rave-rpymat-conda-env/added.txt",
    "changed: envs/rave-rpymat-conda-env/bin/python"))
  expect_error(changes_made_by(root, function() stop("offline install failed")),
               "offline install failed", fixed = TRUE)
})

test_that("a template's placeholders are filled once, and one without a value is an error", {
  expect_identical(
    fill_template(c("a @X@ b @Y_2@", "@X@@X@", "no placeholder", "mail@example.com"),
                  list(X = "1", Y_2 = "@X@", EXTRA = "unused")),
    c("a 1 b @X@", "11", "no placeholder", "mail@example.com")
  )
  expect_identical(fill_template("@T@", list(T = c("a", "b"))), "a, b")
  expect_error(fill_template(c("@A@ @B@", "@C@ @A@"), list(B = "b")),
               "The template has placeholders without a value: @A@, @C@", fixed = TRUE)
  expect_identical(html_escape(c("a<b>&\"c'", "plain")), c("a&lt;b&gt;&amp;&quot;c&#39;", "plain"))
})

test_that("both installers show the GPL and FreeSurfer's license, and ship no template brain with other terms", {
  read <- function(...) paste(readLines(file.path(...), warn = FALSE), collapse = "\n")
  gpl <- read(common_license(build_test_checkout, "GPL-3.0"))
  expect_match(gpl, "GNU GENERAL PUBLIC LICENSE\n +Version 3, 29 June 2007")
  expect_match(gpl, "END OF TERMS AND CONDITIONS", fixed = TRUE)
  # FreeSurfer's license wants this sentence before it in every copy (part B, 1 b)
  freesurfer <- gsub("[[:space:]]+", " ", read(common_license(build_test_checkout, "FreeSurfer")))
  expect_match(freesurfer, paste(
    "All or portions of this licensed product (such portions are the \"Software\") have been obtained under license",
    "from The General Hospital Corporation \"MGH\" and are subject to the following terms and conditions:",
    "FreeSurfer Software License Agreement (\"Agreement\") Version 1.0 (February 2011)"
  ), fixed = TRUE)
  for (part in c("PART A. CONTRIBUTION AGREEMENT", "PART B. DOWNLOADING AGREEMENT", "PART C. MISCELLANEOUS")) {
    expect_match(freesurfer, part, fixed = TRUE)
  }

  for (system in c("macos", "windows")) {
    text <- read(build_test_installers, system, "resources", if (system == "macos") "license.html" else "license.txt")
    for (name in c("@GPL_LICENSE@", "@FREESURFER_LICENSE@", "@TEMPLATES@")) {
      expect_match(text, name, fixed = TRUE, info = system)
    }
    templates <- read.dcf(file.path(build_test_installers, system, "pins.dcf"), fields = "Templates")[[1]]
    expect_no_error(check_template_licenses(strsplit(templates, ", *")[[1]]))
  }
  expect_error(check_template_licenses(c("fsaverage", "N27")), "^N27: not a template brain of FreeSurfer[.]")
})

test_that("gate (f) checks the shipped Python offline: imports, pip check and Jupyter's R kernel", {
  tmp <- build_test_scratch()
  conda <- file.path(tmp, "conda")
  env <- build_test_fake_python(conda)
  modules <- c("numpy", "scipy.optimize", "mne")
  expect_identical(python_env_problems(conda, modules), character())

  p <- python_env_problems(conda, modules, env = c(RAVE_TEST_MISSING = "mne scipy.optimize"))
  expect_length(p, 1L)
  expect_match(p, "scipy.optimize: No module named scipy.optimize", fixed = TRUE)
  expect_match(p, "mne: No module named mne", fixed = TRUE)

  p <- python_env_problems(conda, modules,
                           env = c(RAVE_TEST_PIP = "mne 1.13.2 requires lazy-loader, which is not installed."))
  expect_length(p, 1L)
  expect_match(p, "pip check", fixed = TRUE)
  expect_match(p, "mne 1.13.2 requires lazy-loader, which is not installed.", fixed = TRUE)

  unlink(file.path(env, "share"), recursive = TRUE)
  p <- python_env_problems(conda, modules)
  expect_length(p, 1L)
  expect_match(p, file.path(env, "share", "jupyter", "kernels", "ir", "kernel.json"), fixed = TRUE)

  expect_match(python_env_problems(file.path(tmp, "none"), modules),
               if (test_on_windows()) "run stage conda first" else "run stage python first", fixed = TRUE)
})

test_that("stage check says what is wrong with the shipped Python, or that nothing is", {
  conda <- file.path(build_test_scratch(), "conda")
  build_test_fake_python(conda)
  expect_output(check <- check_python_env(conda, "3.11.9", env = character()), "== Python: ")
  expect_identical(check, list(ok = TRUE, line = paste(
    "python: 3.11.9,", length(python_check_modules), "modules import, pip check passes, R kernel registered"
  )))
  expect_output(check <- check_python_env(conda, "3.11.9", env = c(RAVE_TEST_MISSING = "mne")),
                "No module named mne")
  expect_identical(check, list(ok = FALSE, line = "python: 1 problems, see above"))
})

test_that("gate (g): node --version must report the pinned version", {
  tmp <- build_test_scratch()
  node <- echo_program("v26.15.0", "node", dir = tmp)
  expect_identical(node_version_problem(node, "26.15.0"), "")
  p <- node_version_problem(node, "24.11.1")
  expect_match(p, "v26.15.0", fixed = TRUE)
  expect_match(p, "v24.11.1", fixed = TRUE)
  # NOTE: OS-specific
  # On Linux node is Ubuntu's, which stage r installs
  expect_match(node_version_problem(file.path(tmp, "none"), "26.15.0"),
               if (test_on_linux()) "run stage r, which installs Ubuntu's package nodejs, first" else "run stage nodejs first",
               fixed = TRUE)
  expect_identical(check_node(node, "26.15.0"), list(ok = TRUE, line = "node: v26.15.0"))
  expect_identical(check_node(node, "24.11.1"), list(ok = FALSE, line = sprintf("node: failed (%s)", p)))
})

# ---- Linux (installer/linux, the .deb) ----------------------------------------

# NOTE: OS-specific
# installer/common/R/helpers.R as a build on `system` ("Linux" or "Darwin")
# sources it, here on any system: its build_on_*() see that system, also in
# what the file works out when it is sourced (.build_fields,
# .build_fact_stages)
build_test_helpers_on <- function(system) {
  env <- new.env(parent = globalenv())
  env$Sys.info <- function() {
    c(sysname = system, release = "", version = "", nodename = "test", machine = "", login = "", user = "",
      effective_user = "")
  }
  env$.Platform <- utils::modifyList(.Platform, list(OS.type = "unix", file.sep = "/"))
  source(file.path(build_test_installers, "common", "R", "helpers.R"), local = env)
  env
}

# NOTE: OS-specific
test_that("on Linux install_into_library() lets pak plan LinkingTo packages, never run sudo and run 4 jobs, for that call only", {
  # a build on Linux, then on macOS, whatever system runs this test: on the
  # Windows runner, faking only build_on_linux() also ran the Windows branch
  old <- options(pkg.include_linkingto = NULL, pkg.sysreqs = NULL, Ncpus = NULL)
  on.exit(options(old), add = TRUE)
  seen <- list()
  pak <- list(
    meta_list = function(pkg) data.frame(package = pkg),
    pkg_install = function(pkgs, ...) {
      seen[[length(seen) + 1L]] <<- list(getOption("pkg.include_linkingto"), getOption("pkg.sysreqs"),
                                         getOption("Ncpus"))
    }
  )
  build_test_helpers_on("Linux")$install_into_library("xml2", "/lib", pak = pak)
  expect_identical(seen, list(list(TRUE, FALSE, 4L)))
  expect_null(getOption("pkg.include_linkingto"))
  expect_null(getOption("pkg.sysreqs"))
  expect_null(getOption("Ncpus"))
  seen <- list()
  build_test_helpers_on("Darwin")$install_into_library("xml2", "/lib", pak = pak)
  expect_identical(seen, list(list(NULL, NULL, NULL)))
})

test_that("on Linux BUILD has no FrameworkDir, MinMacOS or MiniforgeVersion, and stage r and python record the rest", {
  linux <- build_test_helpers_on("Linux")
  fields <- c("BuildId", "Date", "RVersion", "RMinor", "Arch", "RavemanagerCommit", "PipelinesCommit",
              "GistsCommit", "PandocVersion", "PythonVersion", "NodeVersion", "Templates")
  expect_identical(linux$.build_fields, fields)
  expect_identical(build_test_helpers_on("Darwin")$.build_fields[c(5L, 7L)], c("FrameworkDir", "MinMacOS"))
  f <- tempfile(fileext = ".dcf")
  on.exit(unlink(f))
  vals <- as.list(setNames(paste("v", seq_along(fields)), fields))
  linux$write_build(f, vals)
  expect_identical(colnames(read.dcf(f)), fields)
  expect_error(linux$write_build(f, c(vals, list(MiniforgeVersion = "1"))), "Unknown: MiniforgeVersion")
  expect_error(linux$build_state_need(c(RVersion = "4.6.2"), c("RVersion", "PythonLeftOut", "UbuntuCodename")),
               paste("The build has no PythonLeftOut yet: run stage python first.",
                     "The build has no UbuntuCodename yet: run stage r first.", sep = "\n"), fixed = TRUE)
  # pandoc and Node.js are Ubuntu's on Linux: stage r records their versions
  expect_error(linux$build_state_need(c(RVersion = "4.6.2"), c("PandocVersion", "NodeVersion")),
               paste("The build has no PandocVersion yet: run stage r first.",
                     "The build has no NodeVersion yet: run stage r first.", sep = "\n"), fixed = TRUE)
  expect_error(build_test_helpers_on("Darwin")$build_state_need(c(RVersion = "4.6.2"), c("PandocVersion", "NodeVersion")),
               paste("The build has no PandocVersion yet: run stage pandoc first.",
                     "The build has no NodeVersion yet: run stage nodejs first.", sep = "\n"), fixed = TRUE)
  tmp <- build_test_scratch()
  expect_match(linux$node_version_problem(file.path(tmp, "none"), "18.19.1"),
               "run stage r, which installs Ubuntu's package nodejs, first", fixed = TRUE)
  expect_match(build_test_helpers_on("Darwin")$node_version_problem(file.path(tmp, "none"), "26.15.0"),
               "run stage nodejs first", fixed = TRUE)
  expect_identical(linux$build_script(), "installer/linux/build.py")
  expect_identical(build_test_helpers_on("Darwin")$build_script(), "installer/macos/build.sh")
})

test_that("on Linux build_context() puts every root at its final path under RAVE_BUILD_ROOT", {
  linux <- build_test_helpers_on("Linux")
  withr::local_envvar(
    RAVE_BUILD_DIR = "/rave-build/2026.12.0", RAVE_BUILD_ID = "2026.12.0", RAVE_BUILD_R_VERSION = "4.6.2",
    RAVE_BUILD_R_MINOR = "4.6", RAVE_BUILD_INSTALLER = "/co/installer/linux", RAVE_BUILD_PINS = "/co/installer/linux/pins.dcf",
    RAVE_BUILD_CHECKOUT = "/co", RAVE_BUILD_RSCRIPT = "/opt/rave/ExternBin/R/bin/Rscript", RAVE_BUILD_ROOT = "/opt/rave"
  )
  ctx <- linux$build_context()
  expect_identical(ctx$root, "/opt/rave")
  # pandoc and Node.js are Ubuntu's programs in /usr/bin, so they have no root under /opt/rave
  expect_identical(ctx$roots[c("build", "shared", "conda", "r", "bin")], list(
    build = "/opt/rave/r4.6", shared = "/opt/rave/UserPreferences/shared/data", conda = "/opt/rave/ExternBin/conda",
    r = "/opt/rave/ExternBin/R", bin = "/opt/rave/bin"
  ))
  expect_identical(ctx$library, "/opt/rave/r4.6/library")
  expect_identical(ctx$site_library, "/opt/rave/site-library")
  # The build folder keeps what is not shipped
  expect_identical(ctx$tools_lib, "/rave-build/2026.12.0/tools-lib")
  withr::local_envvar(RAVE_BUILD_ROOT = NA)
  expect_error(linux$build_context(), "RAVE_BUILD_ROOT is not set: run this step through installer/linux/build.py.",
               fixed = TRUE)
})

test_that("on Linux read_pins() needs no macOS pins, and reads installer/linux/pins.dcf with its comments", {
  linux <- build_test_helpers_on("Linux")
  path <- file.path(build_test_installers, "linux", "pins.dcf")
  pins <- linux$read_pins(path)
  expect_true(length(pins$Templates) >= 1L && all(nzchar(pins$Templates)))
  for (arch in c("amd64", "arm64")) {
    expect_match(pins[[paste0("PythonSHA256-", arch)]], "^[0-9a-f]{64}$")
  }
  # The versions of Ubuntu's pandoc and Node.js, which stage r compares
  expect_match(pins$PandocVersion, "^[0-9]+([.][0-9]+)+$")
  expect_match(pins$NodeVersion, "^[0-9]+([.][0-9]+)+$")
  expect_error(build_test_helpers_on("Darwin")$read_pins(path), "BuildtoolsLibraries")
})

test_that("the Linux profile template names RAVE's Python environment with paths/conda_env, after paths/conda, and Ubuntu's pandoc", {
  f <- tempfile(fileext = ".dcf")
  on.exit(unlink(f))
  env <- "/opt/rave/ExternBin/conda/envs/rave-rpymat-conda-env"
  write_installer_profile(f, root = "/opt/rave", comments = "~/.local/share/RAVE/comments", conda_env = env,
                          pandoc = "/usr/bin")
  expected <- design_profile("/opt/rave")
  expected[["paths/comments"]] <- "~/.local/share/RAVE/comments"
  expected[["paths/pandoc"]] <- "/usr/bin"
  at <- seq_len(match("paths/conda", names(expected)))
  expect_identical(read.dcf(f)[1, ], c(expected[at], "paths/conda_env" = env, expected[-at]))
})

test_that("on Linux pak comes from Posit Package Manager for the Ubuntu release, with ravemanager's user agent (I7)", {
  linux <- build_test_helpers_on("Linux")
  mac <- build_test_helpers_on("Darwin")
  release <- file.path(build_test_scratch(), "os-release")
  writeLines(c('NAME="Ubuntu"', 'VERSION_ID="24.04"', "VERSION_CODENAME=noble"), release)
  expect_identical(linux$build_cran_mirror(release), "https://packagemanager.posit.co/cran/__linux__/noble/latest")
  writeLines('VERSION_CODENAME="resolute"', release)
  expect_identical(linux$build_cran_mirror(release), "https://packagemanager.posit.co/cran/__linux__/resolute/latest")
  writeLines("ID=ubuntu", release)
  expect_error(linux$build_cran_mirror(release), "names no VERSION_CODENAME")
  expect_identical(mac$build_cran_mirror(release), "https://cloud.r-project.org")
  expect_identical(linux$build_p3m_user_agent(), ravemanager:::p3m_user_agent())

  seen <- NULL
  install <- function(pkgs, ...) {
    seen <<- list(pkgs = pkgs, args = list(...), agent = getOption("HTTPUserAgent"))
  }
  agent <- getOption("HTTPUserAgent")
  linux$build_cran_mirror <- function(...) "https://p3m.example/noble"
  linux$install_build_pak("/lib", "/downloads", install = install)
  expect_identical(seen, list(pkgs = "pak", args = list(lib = "/lib", repos = c(CRAN = "https://p3m.example/noble"),
                                                         destdir = "/downloads"),
                              agent = linux$build_p3m_user_agent()))
  expect_identical(getOption("HTTPUserAgent"), agent)
  mac$install_build_pak("/lib", "/downloads", install = install)
  expect_identical(seen$args, list(lib = "/lib", repos = c(CRAN = "https://cloud.r-project.org"), type = "binary",
                                   destdir = "/downloads"))
  expect_identical(seen$agent, agent)
})

test_that("on Linux the packages that pak built from source stay, and the log names them", {
  lib <- file.path(build_test_scratch(), "lib")
  build_test_description(lib, "compiled", NeedsCompilation = "yes", RemotePkgPlatform = "source")
  build_test_description(lib, "binary", NeedsCompilation = "yes",
                         RemotePkgPlatform = "aarch64-unknown-linux-gnu-ubuntu-24.04")
  expect_output(kept <- build_test_helpers_on("Linux")$source_builds_to_replace(lib),
                "Built from source here, against Ubuntu's libraries: compiled", fixed = TRUE)
  expect_identical(kept, character())
  expect_identical(build_test_helpers_on("Darwin")$source_builds_to_replace(lib), "compiled")
})

# NOTE: OS-specific
test_that("on Linux stage library runs only in the R of stage r, through the link ExternBin/R", {
  skip_if(test_on_windows(), "the link to R is Linux's")
  linux <- build_test_helpers_on("Linux")
  tmp <- build_test_scratch()
  ctx <- list(dir = tmp, roots = list(r = file.path(tmp, "R")))
  file.symlink(R.home(), ctx$roots$r)
  linux$build_state_write(tmp, "r", list(RVersion = format(getRversion())))
  expect_true(linux$check_building_r(ctx))
  linux$build_state_write(tmp, "r", list(RVersion = "4.0.0"))
  expect_error(linux$check_building_r(ctx), sprintf("The build is for R 4.0.0 in %s (stage r), but R %s",
                                                     normalizePath(R.home()), getRversion()), fixed = TRUE)
  linux$build_state_write(tmp, "r", list(RVersion = format(getRversion())))
  ctx$roots$r <- file.path(tmp, "another R")
  dir.create(ctx$roots$r)
  expect_error(linux$check_building_r(ctx), "runs this step", fixed = TRUE)
})

# NOTE: OS-specific
test_that("on Linux the Python LOCK lists the environment without conda: pip's records only", {
  skip_if(test_on_windows(), "the environment is laid out as on Linux")
  root <- file.path(build_test_scratch(), "conda")
  env <- file.path(root, "envs", "rave-rpymat-conda-env")
  build_test_dist_info(env, "numpy", "2.3.5", headers = "License-Expression: BSD-3-Clause")
  build_test_dist_info(env, "django", "5.2.20", headers = "License-Expression: BSD-3-Clause")
  lock <- build_test_helpers_on("Linux")$python_lock(root)
  expect_identical(lock, data.frame(Environment = "rave-rpymat-conda-env", Package = c("django", "numpy"),
                                    Version = c("5.2.20", "2.3.5"), Repository = "PyPI", License = "BSD-3-Clause"))
  expect_identical(python_lock_problems(lock), character())
  # Elsewhere an environment without conda-meta is not conda's, and is left out
  expect_identical(nrow(build_test_helpers_on("Darwin")$python_lock(root)), 0L)
})

test_that("stage check of a build without antspyx leaves ants out of the Python check", {
  conda <- file.path(build_test_scratch(), "conda")
  build_test_fake_python(conda)
  modules <- setdiff(python_check_modules, "ants")
  expect_output(check <- check_python_env(conda, "3.11.18", env = c(RAVE_TEST_MISSING = "ants"), modules = modules),
                "== Python: ")
  expect_identical(check, list(ok = TRUE, line = paste(
    "python: 3.11.18,", length(modules), "modules import, pip check passes, R kernel registered"
  )))
  expect_output(check <- check_python_env(conda, "3.11.18", env = c(RAVE_TEST_MISSING = "ants")), "No module named ants")
  expect_false(check$ok)
})

test_that("on Linux the snippets reach the shared data folder by a copy when a rename cannot", {
  tmp <- build_test_scratch()
  from <- file.path(tmp, "from")
  dir.create(file.path(from, "sub", "deeper"), recursive = TRUE)
  writeLines("a", file.path(from, "a.R"))
  writeLines("h", file.path(from, ".hidden"))
  writeLines("d", file.path(from, "sub", "deeper", "d.R"))
  to <- file.path(tmp, "to")
  expect_true(.copy_folder(from, to))
  expect_setequal(list.files(to, recursive = TRUE, all.files = TRUE), c("a.R", ".hidden", "sub/deeper/d.R"))
  expect_identical(readLines(file.path(to, "sub", "deeper", "d.R")), "d")
  # `to` must not exist yet
  expect_false(.copy_folder(from, to))
})
