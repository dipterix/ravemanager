# Tests for installer/macos/R/helpers.R. Run from the repo root:
# Rscript -e 'testthat::test_file("installer/macos/tests/test-helpers.R", stop_on_failure = TRUE)'
library(testthat)

local({
  # find helpers.R relative to this file (works under test_file and Rscript)
  here <- tryCatch(testthat::test_path(), error = function(e) ".")
  cands <- c(
    file.path(here, "..", "R", "helpers.R"),
    file.path("installer", "macos", "R", "helpers.R"),
    file.path("..", "R", "helpers.R")
  )
  f <- cands[file.exists(cands)][1]
  if (is.na(f)) stop("Cannot find installer/macos/R/helpers.R")
  source(f, local = FALSE)
})

test_that("cran_r_pkg_url", {
  expect_equal(
    cran_r_pkg_url("4.6.2"),
    "https://cloud.r-project.org/bin/macosx/sonoma-arm64/base/R-4.6.2-arm64.pkg"
  )
  expect_equal(
    cran_r_pkg_url("4.5.3"),
    "https://cloud.r-project.org/bin/macosx/big-sur-arm64/base/R-4.5.3-arm64.pkg"
  )
  expect_equal(
    cran_r_pkg_url("4.3.0", mirror = "https://example.org"),
    "https://example.org/bin/macosx/big-sur-arm64/base/R-4.3.0-arm64.pkg"
  )
  expect_error(cran_r_pkg_url("4.2.3"),
               "R 4.2.3 has no arm64 build on CRAN that this script knows.",
               fixed = TRUE)
})

test_that("framework_dir_from_payload", {
  p46 <- c("./R.framework/Versions/4.6/Resources/bin/R",
           "./R.framework/Versions/4.6/Resources/lib/libR.dylib",
           "./R.framework/Versions/Current",
           "./R.framework/Versions/Current/Resources/bin/R")
  expect_equal(framework_dir_from_payload(p46), "4.6")
  p45 <- c("./R.framework/Versions/4.5-arm64/Resources/bin/R",
           "./R.framework/Versions/Current")
  expect_equal(framework_dir_from_payload(p45), "4.5-arm64")
  expect_error(framework_dir_from_payload(character()))
  expect_error(framework_dir_from_payload(c(p46, p45)))
})

fw <- "/Library/Frameworks/R.framework/Versions"
otool_text <- function(file, deps) {
  paste0(file, ":\n", paste0("\t", deps, " (compatibility version 1.0.0, current version 1.0.0)",
                            collapse = "\n"), "\n")
}

test_that("link_violations", {
  r46 <- paste0(fw, "/4.6/Resources/lib/libR.dylib")
  txt <- otool_text("/x/ravetools/libs/ravetools.so",
                    c(r46, "/opt/homebrew/opt/fftw/lib/libfftw3.3.dylib",
                      "/usr/lib/libSystem.B.dylib"))
  v <- link_violations(txt, "4.6")
  expect_equal(nrow(v), 1L)
  expect_equal(names(v), c("file", "dependency"))
  expect_equal(v$file, "/x/ravetools/libs/ravetools.so")
  expect_equal(v$dependency, "/opt/homebrew/opt/fftw/lib/libfftw3.3.dylib")

  txt <- otool_text("/x/hdf5r/libs/hdf5r.so", c(r46, "/usr/lib/libc++.1.dylib",
                    "/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation",
                    "@rpath/libfoo.dylib", "@loader_path/libbar.dylib",
                    "@executable_path/../lib/libbaz.dylib"))
  expect_equal(nrow(link_violations(txt, "4.6")), 0L)

  txt <- otool_text("/x/foo.so", "/usr/local/lib/libfoo.dylib")
  expect_equal(nrow(link_violations(txt, "4.6")), 1L)

  txt <- otool_text("/x/bar.so", paste0(fw, "/4.5-arm64/Resources/lib/libR.dylib"))
  expect_equal(nrow(link_violations(txt, "4.6")), 1L)

  # a file's own install name is allowed (basename equals file basename)
  txt <- otool_text("/x/lib/libown.dylib",
                    c("/somewhere/else/libown.dylib", "/usr/lib/libSystem.B.dylib"))
  expect_equal(nrow(link_violations(txt, "4.6")), 0L)

  # several blocks in one text; empty result keeps the columns
  txt <- paste0(otool_text("/a.so", "/opt/x/liba.dylib"),
                otool_text("/b.so", "/usr/lib/libz.1.dylib"),
                otool_text("/c.so", "/opt/y/libc.dylib"))
  v <- link_violations(txt, "4.6")
  expect_equal(v$file, c("/a.so", "/c.so"))
  v0 <- link_violations("", "4.6")
  expect_equal(nrow(v0), 0L)
  expect_equal(names(v0), c("file", "dependency"))
})

build_names <- c("BuildId", "Date", "RVersion", "RMinor", "FrameworkDir", "Arch",
                 "MinMacOS", "RavemanagerCommit", "PipelinesCommit", "GistsCommit",
                 "PandocVersion", "PythonVersion", "MiniforgeVersion", "NodeVersion", "Templates")

test_that("write_build", {
  f <- tempfile(fileext = ".dcf")
  on.exit(unlink(f))
  vals <- as.list(setNames(paste("v", seq_along(build_names)), build_names))
  vals$Templates <- "cvs_avg35_inMNI152,fsaverage,N27"
  vals$BuildId <- "2026.12.0"
  write_build(f, vals)
  x <- read.dcf(f)
  expect_equal(nrow(x), 1L)
  expect_equal(colnames(x), build_names)
  expect_equal(unname(x[1, ]), unname(unlist(vals[build_names])))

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
})
