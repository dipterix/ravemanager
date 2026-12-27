# Tests for the scripts the pkg runs or installs: the build component's
# scripts/build/preinstall and scripts/build/postinstall, the app component's
# scripts/app/preinstall, payload/uninstall.sh, and the app's helper
# app/rave-app.sh. Run from the repository root:
# env -u TEST_INSTALLATION Rscript -e 'testthat::test_file("installer/tests/macos/test-scripts.R", stop_on_failure = TRUE)'
#
# Every test works in a fake root from new_fake_root() (helper-fake-root.R),
# never as root, so the scripts skip their owner changes and pkgutil. RAVE_ROOT,
# RAVE_LINK_DIR, RAVE_RLIB and RAVE_APP point the scripts at the fake root and
# at temporary folders; $2, the install location, is the fake build folder.
# Nothing here reads or writes the real /Applications, /usr/local/bin or R's
# own library.

library(testthat)

scripts_path <- function(...) file.path(fake_root_state$installer, ...)

# A fake root as an install leaves it before the postinstall runs: the build's
# payload (r<x.y>, with the profile template profile.dcf), the shared data and
# ExternBin, and nothing that no payload holds (current, profiles/ and data/,
# which the postinstall makes, and bin/, the folder `rave run` puts on PATH).
# Next to it: the command link folder, R's library and the app's folder.
install_root <- function(env = parent.frame()) {
  fx <- new_fake_root(env = env)
  unlink(file.path(fx$root, "current"))
  unlink(file.path(fx$root, c("profiles", "data", "bin")), recursive = TRUE)
  write_installer_profile(file.path(fx$build, "profile.dcf"), root = fx$root,
                          runtime_root = file.path(fx$tmp, "runtime", "tmp-rave-cache-{user_md5}"))
  # The fake library links to the packages of this R's libraries. The scripts
  # only need ravemanager, so those links go, and one link to a scratch folder
  # outside the root takes their place: the tests check that the scripts never
  # follow it.
  for (entry in list.files(fx$lib, full.names = TRUE)) {
    if (nzchar(Sys.readlink(entry))) {
      unlink(entry)
    }
  }
  fx$outside <- file.path(fx$tmp, "outside")
  dir.create(fx$outside)
  writeLines("not RAVE's", file.path(fx$outside, "file.txt"))
  Sys.chmod(fx$outside, "0755", use_umask = FALSE)
  Sys.chmod(file.path(fx$outside, "file.txt"), "0644", use_umask = FALSE)
  file.symlink(fx$outside, file.path(fx$lib, "linked"))
  fx$link_dir <- file.path(fx$tmp, "usr local bin")
  dir.create(fx$link_dir)
  fx$app <- file.path(fx$tmp, "Applications", "RAVE.app")
  dir.create(dirname(fx$app))
  fx$data <- file.path(fx$root, "data", c("data_dir", "raw_dir", "bids_dir"))
  fx$template <- file.path(fx$build, "profile.dcf")
  fx
}

# Runs a script as Installer would (<script> <package> <install location>
# <target volume> <startup volume>), or with `args`, in a clean environment
run_script <- function(fx, script, args = c("/tmp/RAVE.pkg", fx$build, "/", "/"),
                       env = character()) {
  vars <- c(
    PATH = "/usr/bin:/bin:/usr/sbin:/sbin",
    HOME = fx$home,
    TMPDIR = fx$tmpdir,
    LANG = "en_US.UTF-8",
    RAVE_ROOT = fx$root,
    RAVE_LINK_DIR = fx$link_dir,
    RAVE_RLIB = fx$rlib,
    RAVE_APP = fx$app,
    RAVE_RSCRIPT = file.path(R.home("bin"), "Rscript"),
    # No account at the screen: the postinstall's last step, which looks for
    # the account's own RAVE, is skipped unless a test names an account
    RAVE_CONSOLE_USER = ""
  )
  vars[names(env)] <- env
  vars <- vars[!is.na(vars)]
  output <- suppressWarnings(system2(
    "/usr/bin/env",
    c("-i", shQuote(paste0(names(vars), "=", vars)), "/bin/bash", shQuote(script), shQuote(args)),
    stdout = TRUE, stderr = TRUE
  ))
  status <- attr(output, "status")
  list(status = if (is.null(status)) 0L else as.integer(status),
       output = paste(output, collapse = "\n"))
}

postinstall <- function(fx, ...) run_script(fx, scripts_path("scripts", "build", "postinstall"), ...)
preinstall <- function(fx, ...) run_script(fx, scripts_path("scripts", "build", "preinstall"), ...)
uninstall <- function(fx, args, ...) run_script(fx, scripts_path("payload", "uninstall.sh"), args = args, ...)

acl <- function(path) {
  paste(system2("/bin/ls", c("-led", shQuote(path)), stdout = TRUE), collapse = "\n")
}

md5 <- function(path) unname(tools::md5sum(path))

# A minimal app bundle with the given bundle id
fake_app <- function(path, id = "org.rave-ieeg.RAVE") {
  dir.create(file.path(path, "Contents", "Resources"), recursive = TRUE)
  writeLines(c(
    '<?xml version="1.0" encoding="UTF-8"?>',
    '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">',
    '<plist version="1.0"><dict>',
    sprintf("<key>CFBundleIdentifier</key><string>%s</string>", id),
    "</dict></plist>"
  ), file.path(path, "Contents", "Info.plist"))
  writeLines("old", file.path(path, "Contents", "Resources", "old-file.txt"))
  path
}

# The paths a run of uninstall.sh lists, from the indented lines under its
# first line that ends with "remove:" or "removes:"
listed_paths <- function(output) {
  lines <- strsplit(output, "\n", fixed = TRUE)[[1]]
  start <- grep("removes?:$", lines)[1]
  if (is.na(start)) {
    return(character())
  }
  rest <- lines[-seq_len(start)]
  end <- which(!startsWith(rest, "  "))[1]
  if (!is.na(end)) {
    rest <- rest[seq_len(end - 1L)]
  }
  sort(trimws(rest), method = "radix")
}

# ---- postinstall and preinstall -------------------------------------------------

test_that("on a fresh root, postinstall makes the data folders, the profile, current, the command link and R's copy of ravemanager", {
  fx <- install_root()
  res <- postinstall(fx)
  expect_identical(res$status, 0L, info = res$output)

  expect_true(all(dir.exists(fx$data)))
  profile <- file.path(fx$root, "profiles", "rave.dcf")
  expect_identical(md5(profile), md5(fx$template))
  expect_identical(Sys.readlink(file.path(fx$root, "current")), basename(fx$build))
  expect_identical(Sys.readlink(file.path(fx$link_dir, "rave")),
                   file.path(fx$root, "current", "bin", "rave"))
  copy <- file.path(fx$rlib, "ravemanager")
  expect_identical(read.dcf(file.path(copy, "DESCRIPTION"), fields = "Version"),
                   read.dcf(file.path(fx$lib, "ravemanager", "DESCRIPTION"), fields = "Version"))
  expect_identical(readLines(file.path(copy, "RAVE-INSTALLER")), fx$build_id)

  # Every account can change what another account makes in the data folders
  # and the templates folder; the rest has the admin group's entry
  made <- file.path(fx$data[[1]], "made by an account.txt")
  writeLines("x", made)
  expect_match(acl(made), "group:staff inherited allow", fixed = TRUE)
  three_brain <- file.path(fx$root, "UserPreferences", "shared", "data", "R", "threeBrain")
  expect_match(acl(three_brain), "group:staff allow", fixed = TRUE)
  for (path in c(fx$root, file.path(fx$root, "profiles"), fx$build, fx$lib,
                 file.path(fx$root, "UserPreferences"), file.path(fx$root, "ExternBin"))) {
    expect_match(acl(path), "group:admin allow", fixed = TRUE, info = path)
  }
  # Group-writable, so the admin group can change the shipped files
  expect_true(bitwAnd(as.integer(file.info(file.path(fx$build, "BUILD"))$mode), 16L) > 0L)
  # Links are never followed
  expect_identical(format(file.info(fx$outside)$mode), "755")
  expect_identical(format(file.info(file.path(fx$outside, "file.txt"))$mode), "644")
  expect_false(grepl("group:", acl(fx$outside), fixed = TRUE))
})

test_that("postinstall makes all of UserPreferences/shared writable by every account", {
  fx <- install_root()
  shared <- file.path(fx$root, "UserPreferences", "shared")
  folders <- file.path(shared, "data", "R", c("raveio/rave-gists-main/nested", "raveio/pipelines",
                                                "shidashi/bslib-bare", "threeBrain/N27"))
  for (folder in folders) {
    dir.create(folder, recursive = TRUE)
  }
  file <- file.path(shared, "data", "R", "raveio", "rave-gists-main", "nested", "snippet.R")
  writeLines("# a snippet", file)
  # A link in it is never followed
  file.symlink(fx$outside, file.path(shared, "data", "R", "linked"))

  res <- postinstall(fx)
  expect_identical(res$status, 0L, info = res$output)
  expect_match(res$output, "UserPreferences/shared is writable by every account", fixed = TRUE)

  # `users` is made: each account's own settings and cache folders go in it
  # (paths/r_user_config and paths/r_user_cache of the installer's profile)
  for (path in c(shared, file.path(shared, "data"), file.path(shared, "data", "R"), folders,
                 file.path(shared, "users"))) {
    expect_match(acl(path), "group:staff allow", fixed = TRUE, info = path)
    expect_true(bitwAnd(as.integer(file.info(path)$mode), 16L) > 0L, info = path)
  }
  expect_true(bitwAnd(as.integer(file.info(file)$mode), 16L) > 0L)
  # What an account makes there stays changeable by the others
  made <- file.path(shared, "data", "R", "raveio", "rave-gists-main", "made by an account.R")
  writeLines("x", made)
  expect_match(acl(made), "group:staff inherited allow", fixed = TRUE)

  # The rest of UserPreferences stays admin-controlled
  for (path in c(file.path(fx$root, "UserPreferences"), file.path(fx$root, "ExternBin"), fx$build)) {
    expect_match(acl(path), "group:admin allow", fixed = TRUE, info = path)
    expect_false(grepl("group:staff", acl(path), fixed = TRUE), info = path)
  }
  expect_false(grepl("group:", acl(fx$outside), fixed = TRUE))
  expect_identical(format(file.info(fx$outside)$mode), "755")
})

# A RAVE installed without the installer, for the account whose home is the
# fake root's scratch HOME: rave and ravemanager in an R library of its own
# (given to R as R_LIBS_USER), and a template brain in R's own data folder.
# The template brain the installer's profile names is put in the shared
# folder, so the new profile has no problem. Returns the library.
own_rave <- function(fx) {
  own <- file.path(fx$tmp, "own library")
  for (pkg in c("rave", "ravemanager")) {
    dir.create(file.path(own, pkg), recursive = TRUE)
    writeLines(c(paste("Package:", pkg), "Version: 0.0.1"), file.path(own, pkg, "DESCRIPTION"))
  }
  brain <- file.path(fx$home, "Library", "Application Support", "org.R-project.R", "R", "threeBrain",
                     "templates", "bert", "mri")
  dir.create(brain, recursive = TRUE)
  writeLines("bert", file.path(brain, "T1.mgz"))
  dir.create(file.path(fx$root, "UserPreferences", "shared", "data", "R", "threeBrain",
                       "cvs_avg35_inMNI152", "mri"), recursive = TRUE)
  own
}

local_profile <- function(fx) {
  file.path(fx$home, "Library", "Application Support", "RAVE", "profiles", "local.dcf")
}

test_that("postinstall gives the account at the screen a local.dcf for its own RAVE, and copies its template models", {
  fx <- install_root()
  own <- own_rave(fx)
  res <- postinstall(fx, env = c(R_LIBS_USER = own, RAVE_CONSOLE_USER = Sys.info()[["user"]]))
  expect_identical(res$status, 0L, info = res$output)
  expect_match(res$output, paste("RAVE postinstall: Found RAVE in the R library", normalizePath(own)), fixed = TRUE)
  expect_match(res$output, "RAVE postinstall: Saved ", fixed = TRUE)
  expect_match(res$output, "RAVE postinstall:   template brain bert: copied", fixed = TRUE)
  expect_false(grepl("has problems", res$output, fixed = TRUE), info = res$output)

  expect_true(file.exists(local_profile(fx)))
  record <- read.dcf(local_profile(fx))
  expect_identical(unname(record[1, "paths/library"]), normalizePath(own))
  expect_identical(
    unname(record[1, "paths/r_user_data"]),
    normalizePath(file.path(fx$home, "Library", "Application Support", "org.R-project.R"))
  )
  # The rest is the installer's
  admin <- read.dcf(file.path(fx$root, "profiles", "rave.dcf"))
  for (field in c("paths/share_root", "paths/pandoc", "paths/conda", "paths/runtime_root", "build/root")) {
    expect_identical(unname(record[1, field]), unname(admin[1, field]), info = field)
  }
  shared <- file.path(fx$root, "UserPreferences", "shared", "data", "R", "threeBrain")
  expect_identical(readLines(file.path(shared, "bert", "mri", "T1.mgz")), "bert")
  # The account's own brain stays where it was
  expect_true(file.exists(file.path(fx$home, "Library", "Application Support", "org.R-project.R", "R",
                                    "threeBrain", "templates", "bert", "mri", "T1.mgz")))

  # Installing again keeps the profile, changed or not
  writeLines("paths/data: /my/own", local_profile(fx))
  res <- postinstall(fx, env = c(R_LIBS_USER = own, RAVE_CONSOLE_USER = Sys.info()[["user"]]))
  expect_identical(res$status, 0L, info = res$output)
  expect_match(res$output, "RAVE postinstall: Kept ", fixed = TRUE)
  expect_identical(readLines(local_profile(fx)), "paths/data: /my/own")
})

test_that("postinstall skips the account's own RAVE when no account is at the screen", {
  fx <- install_root()
  own <- own_rave(fx)
  for (account in c("", "root", "loginwindow", "_mbsetupuser")) {
    res <- postinstall(fx, env = c(R_LIBS_USER = own, RAVE_CONSOLE_USER = account))
    expect_identical(res$status, 0L, info = res$output)
    expect_match(res$output, "RAVE postinstall: No account is at the screen", fixed = TRUE, info = account)
    expect_false(grepl("Found RAVE in the R library", res$output, fixed = TRUE), info = account)
  }
  expect_false(file.exists(local_profile(fx)))
  expect_false(dir.exists(file.path(fx$root, "UserPreferences", "shared", "data", "R", "threeBrain", "bert")))
})

test_that("a failure while looking for the account's own RAVE does not fail the install", {
  fx <- install_root()
  own <- own_rave(fx)
  # An Rscript that fails for this step only
  rscript <- file.path(fx$tmp, "failing-rscript")
  writeLines(c(
    "#!/bin/bash",
    "case \"$*\" in *vanilla_setup*) echo 'R is broken' >&2; exit 7 ;; esac",
    sprintf("exec %s \"$@\"", shQuote(file.path(R.home("bin"), "Rscript")))
  ), rscript)
  Sys.chmod(rscript, "0755", use_umask = FALSE)
  res <- postinstall(fx, env = c(R_LIBS_USER = own, RAVE_CONSOLE_USER = Sys.info()[["user"]],
                                 RAVE_RSCRIPT = rscript))
  expect_identical(res$status, 0L, info = res$output)
  expect_match(res$output, "RAVE postinstall: R is broken", fixed = TRUE)
  expect_match(res$output, "could not be finished (R ended with status 7)", fixed = TRUE)
  expect_match(res$output, "rave profile vanilla", fixed = TRUE)
  expect_false(file.exists(local_profile(fx)))
  # The steps before it are done
  expect_identical(Sys.readlink(file.path(fx$root, "current")), basename(fx$build))
  expect_true(file.exists(file.path(fx$build, "UPDATED")))
})

test_that("the look for the account's own RAVE is stopped when it takes too long, and the install goes on", {
  fx <- install_root()
  own <- own_rave(fx)
  # An Rscript that hangs for this step only
  rscript <- file.path(fx$tmp, "hanging-rscript")
  writeLines(c(
    "#!/bin/bash",
    "case \"$*\" in *vanilla_setup*) echo started; exec /bin/sleep 300 ;; esac",
    sprintf("exec %s \"$@\"", shQuote(file.path(R.home("bin"), "Rscript")))
  ), rscript)
  Sys.chmod(rscript, "0755", use_umask = FALSE)
  started <- Sys.time()
  res <- postinstall(fx, env = c(R_LIBS_USER = own, RAVE_CONSOLE_USER = Sys.info()[["user"]],
                                 RAVE_RSCRIPT = rscript, RAVE_VANILLA_SECONDS = "3"))
  expect_lt(as.numeric(difftime(Sys.time(), started, units = "secs")), 60)
  expect_identical(res$status, 0L, info = res$output)
  expect_match(res$output, "RAVE postinstall: started", fixed = TRUE)
  expect_match(res$output, "took longer than 3 s and was stopped", fixed = TRUE)
  expect_false(file.exists(local_profile(fx)))
})

test_that("postinstall makes UserPreferences/shared even when the shared-data payload had no folder", {
  fx <- install_root()
  unlink(file.path(fx$root, "UserPreferences", "shared"), recursive = TRUE)
  res <- postinstall(fx)
  expect_identical(res$status, 0L, info = res$output)
  expect_match(acl(file.path(fx$root, "UserPreferences", "shared")), "group:staff allow", fixed = TRUE)
})

test_that("postinstall writes UPDATED, writable by admins, and goes on when that fails", {
  fx <- install_root()
  res <- postinstall(fx)
  expect_identical(res$status, 0L, info = res$output)
  updated <- file.path(fx$build, "UPDATED")
  expect_true(file.exists(updated))
  record <- read.dcf(updated)
  expect_identical(colnames(record), c("BuildId", "RVersion", "Updated", "UpdatedBy", "Change"))
  expect_identical(unname(record[1, "BuildId"]), fx$build_id)
  expect_identical(unname(record[1, "UpdatedBy"]), "root")
  expect_identical(unname(record[1, "Change"]), paste("RAVE installer", fx$build_id))
  expect_match(record[1, "Updated"], "^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}[-+][0-9]{2}:?[0-9]{2}$")
  expect_true(bitwAnd(as.integer(file.info(updated)$mode), 16L) > 0L)

  # An earlier record is replaced
  writeLines("old", updated)
  expect_identical(postinstall(fx)$status, 0L)
  expect_identical(unname(read.dcf(updated)[1, "BuildId"]), fx$build_id)

  # R that fails: logged, the install goes on
  failing <- file.path(fx$tmp, "failing-rscript")
  writeLines(c("#!/bin/bash", "echo 'R is broken' >&2", "exit 1"), failing)
  Sys.chmod(failing, "0755", use_umask = FALSE)
  unlink(updated)
  res <- postinstall(fx, env = c(RAVE_RSCRIPT = failing))
  expect_identical(res$status, 0L, info = res$output)
  expect_match(res$output, "Cannot write", fixed = TRUE)
  expect_false(file.exists(updated))
  expect_identical(Sys.readlink(file.path(fx$root, "current")), basename(fx$build))
})

test_that("postinstall keeps profiles/additions.dcf and leaves it writable by admins", {
  fx <- install_root()
  dir.create(file.path(fx$root, "profiles"))
  additions <- file.path(fx$root, "profiles", "additions.dcf")
  writeLines(c("Package: foo", "Added: 2026-12-01T10:00:00-05:00", "AddedBy: admin", "Build: x"), additions)
  Sys.chmod(additions, "0664", use_umask = FALSE)
  before <- md5(additions)
  expect_identical(postinstall(fx)$status, 0L)
  expect_identical(md5(additions), before)
  expect_true(bitwAnd(as.integer(file.info(additions)$mode), 16L) > 0L)
  # A second install too
  expect_identical(postinstall(fx)$status, 0L)
  expect_identical(md5(additions), before)
})

test_that("postinstall leaves existing data folders and their files as they are", {
  fx <- install_root()
  dir.create(fx$data[[1]], recursive = TRUE)
  Sys.chmod(fx$data[[1]], "0700", use_umask = FALSE)
  keep <- file.path(fx$data[[1]], "keep.txt")
  writeLines("subject data", keep)
  Sys.chmod(keep, "0600", use_umask = FALSE)
  before <- acl(fx$data[[1]])

  res <- postinstall(fx)
  expect_identical(res$status, 0L, info = res$output)
  expect_identical(readLines(keep), "subject data")
  expect_identical(format(file.info(keep)$mode), "600")
  expect_identical(format(file.info(fx$data[[1]])$mode), "700")
  expect_identical(acl(fx$data[[1]]), before)
  # The missing ones are made
  expect_true(all(dir.exists(fx$data[2:3])))
})

test_that("an edited rave.dcf keeps its values and gains only missing fields; a failed merge leaves it as it was", {
  fx <- install_root()
  dir.create(file.path(fx$root, "profiles"))
  profile <- file.path(fx$root, "profiles", "rave.dcf")
  template <- read.dcf(fx$template, keep.white = colnames(read.dcf(fx$template)))
  edited <- template[, setdiff(colnames(template), "paths/pandoc"), drop = FALSE]
  edited[1, "paths/data"] <- "/Volumes/lab/rave  data"
  write.dcf(edited, profile, width = 10000, keep.white = colnames(edited))
  original <- md5(profile)

  # A merge that fails: the file stays as it was, and the install goes on
  res <- postinstall(fx, env = c(RAVE_RSCRIPT = "/usr/bin/false"))
  expect_identical(res$status, 0L, info = res$output)
  expect_identical(md5(profile), original)

  res <- postinstall(fx)
  expect_identical(res$status, 0L, info = res$output)
  merged <- read.dcf(profile, keep.white = c("paths/data", "paths/pandoc"))
  expect_identical(unname(merged[1, "paths/data"]), "/Volumes/lab/rave  data")
  expect_identical(unname(merged[1, "paths/pandoc"]), unname(template[1, "paths/pandoc"]))
})

test_that("a rave.dcf from before the installer shipped Python gains paths/conda, paths/bin and conda/env_prefix", {
  fx <- install_root()
  dir.create(file.path(fx$root, "profiles"))
  profile <- file.path(fx$root, "profiles", "rave.dcf")
  added <- c("paths/conda", "paths/bin", "conda/env_prefix")
  template <- read.dcf(fx$template, keep.white = colnames(read.dcf(fx$template)))
  old <- template[, setdiff(colnames(template), added), drop = FALSE]
  write.dcf(old, profile, width = 10000, keep.white = colnames(old))

  res <- postinstall(fx)
  expect_identical(res$status, 0L, info = res$output)
  merged <- read.dcf(profile, keep.white = colnames(template))
  expect_identical(colnames(merged), c(colnames(old), added))
  expect_identical(merged[1, added], c(
    "paths/conda" = file.path(fx$root, "ExternBin", "conda"),
    "paths/bin" = file.path(fx$root, "bin"),
    "conda/env_prefix" = "rave"
  ))
})

test_that("preinstall moves the old build aside, and postinstall removes it", {
  fx <- install_root()
  writeLines("from rave update", file.path(fx$lib, "extra.txt"))
  aside <- file.path(fx$root, paste0(".replaced-", basename(fx$build)))
  # A leftover from an earlier failed install goes first
  dir.create(file.path(aside, "leftover"), recursive = TRUE)

  res <- preinstall(fx)
  expect_identical(res$status, 0L, info = res$output)
  expect_false(file.exists(fx$build))
  expect_true(file.exists(file.path(aside, "library", "extra.txt")))
  expect_false(file.exists(file.path(aside, "leftover")))

  # The payload lands in an empty folder
  dir.create(fx$build)
  for (item in setdiff(list.files(aside, all.files = TRUE, no.. = TRUE), "library")) {
    file.copy(file.path(aside, item), fx$build, recursive = TRUE)
  }
  dir.create(fx$lib)
  file.copy(file.path(aside, "library", "ravemanager"), fx$lib, recursive = TRUE)
  res <- postinstall(fx)
  expect_identical(res$status, 0L, info = res$output)
  expect_false(file.exists(aside))
  expect_false(file.exists(file.path(fx$lib, "extra.txt")))
})

test_that("preinstall and postinstall refuse a build folder that is not r<x.y> in the root", {
  fx <- install_root()
  for (target in c(file.path(fx$tmp, "elsewhere", basename(fx$build)), file.path(fx$root, "library"))) {
    for (run in list(preinstall, postinstall)) {
      res <- run(fx, args = c("/tmp/RAVE.pkg", target, "/", "/"))
      expect_false(res$status == 0L)
      expect_match(res$output, target, fixed = TRUE)
    }
  }
  expect_true(dir.exists(fx$build))
})

test_that("postinstall removes builds of other R minors, and keeps data, profiles and folders without BUILD", {
  fx <- install_root()
  other <- file.path(fx$root, "r3.9")
  dir.create(file.path(other, "library"), recursive = TRUE)
  writeLines("BuildId: 2025.01.0", file.path(other, "BUILD"))
  no_build <- file.path(fx$root, "r3.8")
  dir.create(no_build)
  res <- postinstall(fx)
  expect_identical(res$status, 0L, info = res$output)
  expect_false(file.exists(other))
  expect_true(dir.exists(no_build))
  expect_true(all(dir.exists(fx$data)))
  expect_true(file.exists(file.path(fx$root, "profiles", "rave.dcf")))
  expect_true(dir.exists(fx$build))
})

test_that("the command link: a foreign file or link is left alone; a link into the root is replaced", {
  fx <- install_root()
  link <- file.path(fx$link_dir, "rave")
  writeLines("#!/bin/sh\necho foreign", link)
  res <- postinstall(fx)
  expect_identical(res$status, 0L, info = res$output)
  expect_identical(readLines(link), c("#!/bin/sh", "echo foreign"))
  expect_match(res$output, link, fixed = TRUE)

  unlink(link)
  file.symlink("/opt/homebrew/bin/rave", link)
  res <- postinstall(fx)
  expect_identical(Sys.readlink(link), "/opt/homebrew/bin/rave")

  unlink(link)
  file.symlink(file.path(fx$root, "r4.5", "bin", "rave"), link)
  res <- postinstall(fx)
  expect_identical(res$status, 0L, info = res$output)
  expect_identical(Sys.readlink(link), file.path(fx$root, "current", "bin", "rave"))
})

test_that("R's copy of ravemanager is replaced with the build's, marked, even without a marker", {
  fx <- install_root()
  copy <- file.path(fx$rlib, "ravemanager")
  dir.create(copy)
  writeLines(c("Package: ravemanager", "Version: 0.0.1"), file.path(copy, "DESCRIPTION"))
  writeLines("x", file.path(copy, "stale.txt"))
  res <- postinstall(fx)
  expect_identical(res$status, 0L, info = res$output)
  expect_identical(read.dcf(file.path(copy, "DESCRIPTION"), fields = "Version"),
                   read.dcf(file.path(fx$lib, "ravemanager", "DESCRIPTION"), fields = "Version"))
  expect_false(file.exists(file.path(copy, "stale.txt")))
  expect_identical(readLines(file.path(copy, "RAVE-INSTALLER")), fx$build_id)
  expect_length(list.files(fx$rlib, pattern = "^[.]ravemanager", all.files = TRUE), 0L)
})

test_that("the app's preinstall removes RAVE's old app, and stops at another app", {
  fx <- install_root()
  script <- scripts_path("scripts", "app", "preinstall")
  fake_app(fx$app)
  res <- run_script(fx, script, args = c("/tmp/RAVE.pkg", fx$app, "/", "/"))
  expect_identical(res$status, 0L, info = res$output)
  expect_false(file.exists(fx$app))

  # Another app of that name: the install stops rather than write into it
  fake_app(fx$app, id = "org.example.other")
  res <- run_script(fx, script, args = c("/tmp/RAVE.pkg", fx$app, "/", "/"))
  expect_false(res$status == 0L)
  expect_true(file.exists(file.path(fx$app, "Contents", "Resources", "old-file.txt")))
  expect_match(res$output, "org.example.other", fixed = TRUE)

  # Nothing there: nothing to do
  unlink(fx$app, recursive = TRUE)
  res <- run_script(fx, script, args = c("/tmp/RAVE.pkg", fx$app, "/", "/"))
  expect_identical(res$status, 0L, info = res$output)

  # Nothing that is not RAVE.app
  other <- file.path(fx$tmp, "Applications", "Other.app")
  fake_app(other)
  res <- run_script(fx, script, args = c("/tmp/RAVE.pkg", other, "/", "/"))
  expect_false(res$status == 0L)
  expect_true(dir.exists(other))
})

# ---- Python's, Node.js's and Caddy's components ----------------------------------

# Runs the preinstall or postinstall that Python's, Node.js's and Caddy's
# components share, for the install location `location`
externbin <- function(fx, script, location, ...) {
  run_script(fx, scripts_path("scripts", "externbin", script), args = c("/tmp/RAVE.pkg", location, "/", "/"), ...)
}

test_that("Python's, Node.js's and Caddy's preinstall moves the old folder aside, and their postinstall removes it", {
  fx <- install_root()
  for (name in c("conda", "nodejs", "caddy")) {
    item <- file.path(fx$root, "ExternBin", name)
    aside <- file.path(fx$root, "ExternBin", paste0(".replaced-", name))
    dir.create(file.path(item, "added by hand"), recursive = TRUE)
    # A leftover from an earlier failed install goes first
    dir.create(file.path(aside, "leftover"), recursive = TRUE)

    res <- externbin(fx, "preinstall", item)
    expect_identical(res$status, 0L, info = res$output)
    expect_false(file.exists(item))
    expect_true(dir.exists(file.path(aside, "added by hand")))
    expect_false(file.exists(file.path(aside, "leftover")))

    # The payload lands in an empty folder
    dir.create(file.path(item, "bin"), recursive = TRUE)
    res <- externbin(fx, "postinstall", item)
    expect_identical(res$status, 0L, info = res$output)
    expect_false(file.exists(aside))
    expect_true(dir.exists(file.path(item, "bin")))
    expect_false(file.exists(file.path(item, "added by hand")))

    # A first install: nothing to move or remove
    unlink(item, recursive = TRUE)
    expect_identical(externbin(fx, "preinstall", item)$status, 0L)
    expect_identical(externbin(fx, "postinstall", item)$status, 0L)
  }
  expect_true(dir.exists(file.path(fx$root, "ExternBin", "pandoc")))
})

test_that("Python's, Node.js's and Caddy's scripts refuse an install location other than ExternBin/conda, nodejs or caddy", {
  fx <- install_root()
  pandoc <- file.path(fx$root, "ExternBin", "pandoc", "pandoc")
  writeLines("pandoc", pandoc)
  for (target in c(file.path(fx$root, "ExternBin", "pandoc"), file.path(fx$tmp, "elsewhere", "ExternBin", "conda"),
                   file.path(fx$root, "conda"), file.path(fx$root, "caddy"), file.path(fx$root, "ExternBin"))) {
    for (script in c("preinstall", "postinstall")) {
      res <- externbin(fx, script, target)
      expect_false(res$status == 0L, info = paste(script, target))
      expect_match(res$output, target, fixed = TRUE, info = paste(script, target))
    }
  }
  expect_true(file.exists(pandoc))
})

test_that("every RAVE install script says how long it took, also when it fails", {
  fx <- install_root()
  fake_app(fx$app)
  item <- function(name) file.path(fx$root, "ExternBin", name)
  runs <- list(
    "build postinstall" = postinstall(fx),
    "app preinstall" = run_script(fx, scripts_path("scripts", "app", "preinstall"),
                                  args = c("/tmp/RAVE.pkg", fx$app, "/", "/")),
    "conda preinstall" = externbin(fx, "preinstall", item("conda")),
    "conda postinstall" = externbin(fx, "postinstall", item("conda")),
    "nodejs preinstall" = externbin(fx, "preinstall", item("nodejs")),
    "nodejs postinstall" = externbin(fx, "postinstall", item("nodejs")),
    "caddy preinstall" = externbin(fx, "preinstall", item("caddy")),
    "caddy postinstall" = externbin(fx, "postinstall", item("caddy")),
    "build preinstall" = preinstall(fx)
  )
  for (name in names(runs)) {
    expect_identical(runs[[name]]$status, 0L, info = paste(name, runs[[name]]$output))
    expect_match(runs[[name]]$output, "(^|\n)RAVE [^\n]*: took [0-9]+ s(\n|$)", info = name)
  }
  res <- externbin(fx, "preinstall", file.path(fx$root, "elsewhere"))
  expect_false(res$status == 0L)
  expect_match(res$output, ": took [0-9]+ s")
})

# ---- RAVE's bin folder -----------------------------------------------------------

test_that("postinstall makes bin/: links to what is installed, relative inside the root, and nothing else", {
  fx <- install_root()
  bin <- file.path(fx$root, "bin")
  rscript <- file.path(R.home("bin"), "Rscript")
  writeLines("pandoc", file.path(fx$root, "ExternBin", "pandoc", "pandoc"))
  # Node.js is installed, Python is not
  node <- fake_root_node(fx)
  modules <- file.path(fx$root, "ExternBin", "nodejs", "lib", "node_modules", "npm", "bin")
  dir.create(modules, recursive = TRUE)
  file.create(file.path(modules, c("npm-cli.js", "npx-cli.js")))
  file.symlink("../lib/node_modules/npm/bin/npm-cli.js", file.path(dirname(node), "npm"))
  file.symlink("../lib/node_modules/npm/bin/npx-cli.js", file.path(dirname(node), "npx"))

  res <- postinstall(fx)
  expect_identical(res$status, 0L, info = res$output)
  links <- function() sort(list.files(bin, all.files = TRUE, no.. = TRUE), method = "radix")
  expect_identical(links(), sort(c("R", "Rscript", "node", "npm", "npx", "pandoc", "rave"), method = "radix"))
  expect_identical(Sys.readlink(file.path(bin, "rave")), "../current/bin/rave")
  expect_identical(Sys.readlink(file.path(bin, "pandoc")), "../ExternBin/pandoc/pandoc")
  expect_identical(Sys.readlink(file.path(bin, "node")), "../ExternBin/nodejs/bin/node")
  expect_identical(Sys.readlink(file.path(bin, "npm")), "../ExternBin/nodejs/bin/npm")
  expect_identical(Sys.readlink(file.path(bin, "npx")), "../ExternBin/nodejs/bin/npx")
  expect_identical(Sys.readlink(file.path(bin, "Rscript")), rscript)
  expect_identical(Sys.readlink(file.path(bin, "R")), file.path(dirname(rscript), "R"))
  expect_true(all(file.exists(file.path(bin, links()))))
  expect_match(acl(bin), "group:admin allow", fixed = TRUE)

  # Python installed by a later install, and things in the folder that are
  # not RAVE's
  environment <- fake_root_python(fx)
  for (name in c("python3.11", "pip", "jupyter", "dcm2niix")) {
    writeLines("#!/bin/sh", file.path(environment, "bin", name))
  }
  unlink(file.path(environment, "bin", "python"))
  file.symlink("python3.11", file.path(environment, "bin", "python"))
  file.symlink("python3.11", file.path(environment, "bin", "python3"))
  writeLines("x", file.path(bin, "stray.txt"))
  dir.create(file.path(bin, "stray folder"))
  file.symlink("/usr/bin/true", file.path(bin, ".hidden"))
  res <- postinstall(fx)
  expect_identical(res$status, 0L, info = res$output)
  expected <- sort(c("R", "Rscript", "conda", "dcm2niix", "jupyter", "node", "npm", "npx", "pandoc", "pip",
                     "python", "python3", "rave"), method = "radix")
  expect_identical(links(), expected)
  expect_identical(Sys.readlink(file.path(bin, "conda")), "../ExternBin/conda/condabin/conda")
  for (name in c("python", "python3", "pip", "jupyter", "dcm2niix")) {
    expect_identical(Sys.readlink(file.path(bin, name)),
                     file.path("../ExternBin/conda/envs/rave-rpymat-conda-env/bin", name), info = name)
  }
  expect_true(all(file.exists(file.path(bin, links()))))

  # Again: the same
  before <- vapply(file.path(bin, expected), Sys.readlink, "")
  res <- postinstall(fx)
  expect_identical(res$status, 0L, info = res$output)
  expect_identical(links(), expected)
  expect_identical(vapply(file.path(bin, expected), Sys.readlink, ""), before)

  # Node.js gone (removed by hand): its links go at the next install
  unlink(file.path(fx$root, "ExternBin", "nodejs"), recursive = TRUE)
  res <- postinstall(fx)
  expect_identical(res$status, 0L, info = res$output)
  expect_identical(links(), setdiff(expected, c("node", "npm", "npx")))
})

test_that("only the build postinstall's rave link goes into /usr/local/bin", {
  fx <- install_root()
  fake_root_node(fx)
  fake_root_python(fx)
  item <- function(name) file.path(fx$root, "ExternBin", name)
  for (res in list(externbin(fx, "preinstall", item("conda")), externbin(fx, "preinstall", item("nodejs")))) {
    expect_identical(res$status, 0L, info = res$output)
  }
  fake_root_node(fx)
  fake_root_python(fx)
  for (res in list(externbin(fx, "postinstall", item("conda")), externbin(fx, "postinstall", item("nodejs")),
                   postinstall(fx))) {
    expect_identical(res$status, 0L, info = res$output)
  }
  expect_identical(list.files(fx$link_dir, all.files = TRUE, no.. = TRUE), "rave")
  for (script in c("externbin/preinstall", "externbin/postinstall", "app/preinstall", "build/preinstall")) {
    expect_false(any(grepl("/usr/local/bin", readLines(scripts_path("scripts", script)), fixed = TRUE)),
                 info = script)
  }
})

# ---- uninstall.sh ---------------------------------------------------------------

test_that("uninstall --dry-run lists what it would remove, and removes nothing", {
  fx <- install_root()
  expect_identical(postinstall(fx)$status, 0L)
  fake_app(fx$app)
  before <- list.files(fx$tmp, recursive = TRUE, all.files = TRUE, include.dirs = TRUE)

  res <- uninstall(fx, "--dry-run")
  expect_identical(res$status, 0L, info = res$output)
  expect_identical(listed_paths(res$output), sort(c(
    fx$build, file.path(fx$root, c("bin", "current", "UserPreferences", "ExternBin")),
    fx$app, file.path(fx$link_dir, "rave"), file.path(fx$rlib, "ravemanager")
  ), method = "radix"))
  expect_identical(list.files(fx$tmp, recursive = TRUE, all.files = TRUE, include.dirs = TRUE),
                   before)

  # R's copy without the marker, another app and a foreign command are not RAVE's
  unlink(file.path(fx$rlib, "ravemanager", "RAVE-INSTALLER"))
  unlink(fx$app, recursive = TRUE)
  fake_app(fx$app, id = "org.example.other")
  unlink(file.path(fx$link_dir, "rave"))
  file.symlink("/opt/homebrew/bin/rave", file.path(fx$link_dir, "rave"))
  res <- uninstall(fx, "--dry-run")
  expect_identical(listed_paths(res$output), sort(c(
    fx$build, file.path(fx$root, c("bin", "current", "UserPreferences", "ExternBin"))
  ), method = "radix"))
})

test_that("uninstall says that the accounts' RAVE settings inside UserPreferences are removed too", {
  fx <- install_root()
  expect_identical(postinstall(fx)$status, 0L)
  users <- file.path(fx$root, "UserPreferences", "shared", "users")
  said <- sprintf(
    "It removes each account's RAVE settings and cache for the installer's profile too: they are in %s.", users
  )
  # No account has started RAVE yet: nothing to say
  res <- uninstall(fx, "--dry-run")
  expect_identical(res$status, 0L, info = res$output)
  expect_false(grepl("RAVE settings and cache", res$output, fixed = TRUE))

  dir.create(file.path(users, "alice", "config", "R", "raveio"), recursive = TRUE)
  writeLines("data_dir: /somewhere", file.path(users, "alice", "config", "R", "raveio", "settings.yaml"))
  res <- uninstall(fx, "--dry-run")
  expect_identical(res$status, 0L, info = res$output)
  lines <- strsplit(res$output, "\n", fixed = TRUE)[[1]]
  expect_true(said %in% lines, info = res$output)
  # Said before the question, after the list, which it does not join
  expect_lt(match(said, lines), grep("^Nothing was removed", lines)[[1]])
  expect_true(file.path(fx$root, "UserPreferences") %in% listed_paths(res$output))
  expect_false(any(grepl("users$", listed_paths(res$output))))
  # What stays is each account's own, in its home folder
  expect_match(res$output, "in its home folder", fixed = TRUE)
})

test_that("uninstall forgets the receipts of every RAVE component, Python's, Node.js's and Caddy's too", {
  fx <- install_root()
  expect_identical(postinstall(fx)$status, 0L)
  # A stand-in for pkgutil: --pkgs=<regex> lists the receipts below that match
  pkgutil <- file.path(fx$tmp, "fake pkgutil")
  writeLines(c(
    "#!/bin/bash",
    'case "$1" in',
    "  --pkgs=*)",
    "    printf '%s\\n' org.rave-ieeg.rave.r4.6 org.rave-ieeg.rave.python org.rave-ieeg.rave.nodejs \\",
    "      org.rave-ieeg.rave.caddy \\",
    '      org.R-project.arm64.R.fw.pkg | /usr/bin/grep -E "^(${1#--pkgs=})$"',
    "    ;;",
    "  *) exit 1 ;;",
    "esac"
  ), pkgutil)
  Sys.chmod(pkgutil, "0755", use_umask = FALSE)

  res <- uninstall(fx, "--dry-run", env = c(RAVE_PKGUTIL = pkgutil))
  expect_identical(res$status, 0L, info = res$output)
  lines <- strsplit(res$output, "\n", fixed = TRUE)[[1]]
  start <- grep("receipts:$", lines)
  expect_length(start, 1L)
  receipts <- trimws(lines[start + seq_len(4L)])
  expect_identical(receipts, c("org.rave-ieeg.rave.r4.6", "org.rave-ieeg.rave.python", "org.rave-ieeg.rave.nodejs",
                               "org.rave-ieeg.rave.caddy"))
  expect_false(grepl("org.R-project", res$output, fixed = TRUE))
})

test_that("uninstall --yes removes what it lists, and keeps data and profiles", {
  fx <- install_root()
  expect_identical(postinstall(fx)$status, 0L)
  fake_app(fx$app)
  writeLines("subject", file.path(fx$data[[1]], "subject.txt"))
  writeLines("other", file.path(fx$root, "notes.txt"))

  res <- uninstall(fx, "--yes")
  expect_identical(res$status, 0L, info = res$output)
  expect_identical(sort(list.files(fx$root, all.files = TRUE, no.. = TRUE)), c("data", "profiles"))
  expect_identical(readLines(file.path(fx$data[[1]], "subject.txt")), "subject")
  expect_true(file.exists(file.path(fx$root, "profiles", "rave.dcf")))
  expect_false(file.exists(fx$app))
  # A dangling link would be listed too
  expect_length(list.files(fx$link_dir, all.files = TRUE, no.. = TRUE), 0L)
  expect_false(file.exists(file.path(fx$rlib, "ravemanager")))
})

test_that("uninstall asks first, and an answer other than yes removes nothing", {
  fx <- install_root()
  expect_identical(postinstall(fx)$status, 0L)
  vars <- c(PATH = "/usr/bin:/bin", HOME = fx$home, RAVE_ROOT = fx$root,
            RAVE_LINK_DIR = fx$link_dir, RAVE_RLIB = fx$rlib, RAVE_APP = fx$app)
  output <- suppressWarnings(system2(
    "/usr/bin/env", c("-i", shQuote(paste0(names(vars), "=", vars)), "/bin/bash",
                      shQuote(scripts_path("payload", "uninstall.sh"))),
    input = "n", stdout = TRUE, stderr = TRUE
  ))
  expect_false(is.null(attr(output, "status")))
  expect_true(dir.exists(fx$build))
  expect_match(paste(output, collapse = "\n"), "Nothing was removed", fixed = TRUE)
})

test_that("uninstall without sudo or --dry-run says how to run it", {
  fx <- install_root()
  res <- uninstall(fx, "--yes", env = c(RAVE_ROOT = NA))
  expect_false(res$status == 0L)
  expect_match(res$output, "sudo", fixed = TRUE)
})

# ---- The app's helper -----------------------------------------------------------

scripts_free_port <- function() {
  for (i in 1:50) {
    port <- sample(20000:60000, 1L)
    if (identical(http_status(sprintf("http://127.0.0.1:%d/", port), timeout = 2), "000") &&
        identical(http_status(sprintf("http://127.0.0.1:%d/", port + 1L), timeout = 2), "000")) {
      return(port)
    }
  }
  skip("No free port")
}

# A stand-in for /Applications/rave/current/bin/rave. `serve`: R with httpuv
# answers HTTP 200 on the port of `start --no-browser --port <n>`, after
# `delay` seconds; otherwise it prints "boom" and fails. `warning`: written to
# RAVE_WARNING_FILE first. It records its arguments and environment.
stand_in_rave <- function(dir, serve = TRUE, delay = 0, warning = NULL) {
  httpuv <- find.package("httpuv", quiet = TRUE)
  skip_if(!length(httpuv), "httpuv is not installed")
  dir.create(dir, recursive = TRUE, showWarnings = FALSE)
  path <- file.path(dir, "rave")
  code <- paste(
    "# rave-pkg-start:apptest",
    sprintf(".libPaths(c(%s, .libPaths()))", deparse(dirname(httpuv[[1]]))),
    sprintf("Sys.sleep(%s)", delay),
    "port <- as.integer(commandArgs(TRUE)[[4]])",
    "httpuv::startServer('127.0.0.1', port, list(call = function(req) list(status = 200L, headers = list('Content-Type' = 'text/plain'), body = 'ok')))",
    "repeat httpuv::service(1)",
    sep = "\n"
  )
  writeLines(c(
    "#!/bin/bash",
    sprintf('printf "%%s\\n" "$@" > %s', shQuote(file.path(dir, "args.txt"))),
    sprintf('/usr/bin/env > %s', shQuote(file.path(dir, "env.txt"))),
    if (!is.null(warning)) sprintf('printf "%%s\\n" %s >> "$RAVE_WARNING_FILE"', shQuote(warning)),
    if (serve) {
      sprintf('exec %s --vanilla -e %s "$@"', shQuote(file.path(R.home("bin"), "Rscript")),
              shQuote(code))
    } else {
      c("echo boom", "exit 3")
    }
  ), path)
  Sys.chmod(path, "0755", use_umask = FALSE)
  path
}

# Runs the helper's `command`, its output and errors together. `detached`: as
# RAVE.app runs it, with standard input from /dev/null and no terminal (a
# child of perl, which is no group leader, starts a session of its own, which
# has none, and becomes the helper; perl waits and ends with its status).
run_helper <- function(home, rave, port, command, detached = FALSE) {
  vars <- c(HOME = home, PATH = "/usr/bin:/bin:/usr/sbin:/sbin", RAVE_APP_RAVE = rave,
            RAVE_APP_PORT = port)
  vars[c("http_proxy", "https_proxy", "HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "all_proxy")] <-
    fake_root_dead_proxy()
  program <- "/usr/bin/env"
  args <- c("-i", shQuote(paste0(names(vars), "=", vars)), "/bin/bash",
            shQuote(scripts_path("app", "rave-app.sh")), command)
  if (detached) {
    detach <- paste(
      'my $p = fork(); die "fork: $!" unless defined $p;',
      "if ($p) { waitpid($p, 0); exit($? >> 8) }",
      'POSIX::setsid() or die "setsid: $!"; exec @ARGV or die "exec: $!"'
    )
    args <- c("-MPOSIX", "-e", shQuote(detach), program, args)
    program <- "/usr/bin/perl"
  }
  output <- suppressWarnings(system2(
    program, args, stdout = TRUE, stderr = TRUE, stdin = if (detached) "/dev/null" else "",
    timeout = 60
  ))
  status <- attr(output, "status")
  list(status = if (is.null(status)) 0L else as.integer(status),
       output = paste(output, collapse = "\n"))
}

# Calls `wait` until it stops answering "still starting" (status 2)
wait_ready <- function(home, rave, port, seconds = 60) {
  deadline <- Sys.time() + seconds
  repeat {
    res <- run_helper(home, rave, port, "wait")
    if (res$status != 2L || Sys.time() > deadline) {
      return(res)
    }
    Sys.sleep(0.5)
  }
}

test_that("the app's helper starts RAVE on the first free port, reports when it answers, and stops it", {
  tmp <- withr::local_tempdir("rave app ")
  home <- file.path(tmp, "home one")
  dir.create(home)
  rave <- stand_in_rave(file.path(tmp, "bin"), delay = 2)
  port <- scripts_free_port()
  url <- sprintf("http://127.0.0.1:%d/", port)
  withr::defer(run_helper(home, rave, port, "stop"))

  res <- run_helper(home, rave, port, "open")
  expect_identical(res$status, 0L, info = res$output)
  expect_identical(res$output, paste("started", url))
  res <- wait_ready(home, rave, port)
  expect_identical(res$status, 0L, info = res$output)
  expect_identical(res$output, paste("ready", url))
  expect_identical(readLines(file.path(tmp, "bin", "args.txt")),
                   c("start", "--no-browser", "--port", as.character(port)))
  logs <- file.path(home, "Library", "Logs", "RAVE")
  expect_true(paste0("RAVE_WARNING_FILE=", file.path(logs, "rave-warnings.txt")) %in%
                readLines(file.path(tmp, "bin", "env.txt")))
  expect_true(file.exists(file.path(logs, "rave.log")))

  # Running: url answers, and a second open starts nothing new
  expect_identical(run_helper(home, rave, port, "url")$output, url)
  res <- run_helper(home, rave, port, "open")
  expect_identical(res$output, paste("running", url))
  expect_identical(run_helper(home, rave, port, "warnings")$output, "")

  # Another account's RAVE takes the next free port
  home2 <- file.path(tmp, "home two")
  dir.create(home2)
  withr::defer(run_helper(home2, rave, port, "stop"))
  res <- run_helper(home2, rave, port, "open")
  expect_identical(res$output, sprintf("started http://127.0.0.1:%d/", port + 1L))
  expect_identical(wait_ready(home2, rave, port)$status, 0L)

  pid <- as.integer(readLines(file.path(logs, "rave.pid")))
  res <- run_helper(home, rave, port, "stop")
  expect_identical(res$status, 0L, info = res$output)
  expect_false(process_alive(pid))
  expect_false(run_helper(home, rave, port, "url")$status == 0L)
  expect_identical(http_status(url), "000")
  expect_identical(http_status(sprintf("http://127.0.0.1:%d/", port + 1L)), "200")
})

test_that("a start that fails is reported with the end of its log and the log's path", {
  tmp <- withr::local_tempdir("rave app ")
  rave <- stand_in_rave(file.path(tmp, "bin"), serve = FALSE)
  port <- scripts_free_port()
  expect_identical(run_helper(tmp, rave, port, "open")$status, 0L)
  res <- wait_ready(tmp, rave, port)
  expect_identical(res$status, 1L, info = res$output)
  expect_match(res$output, "boom", fixed = TRUE)
  expect_match(res$output, file.path(tmp, "Library", "Logs", "RAVE", "rave.log"), fixed = TRUE)
})

test_that("the start's warnings are shown once, and a new start forgets them", {
  tmp <- withr::local_tempdir("rave app ")
  port <- scripts_free_port()
  withr::defer(run_helper(tmp, file.path(tmp, "bin", "rave"), port, "stop"))
  rave <- stand_in_rave(file.path(tmp, "bin"), warning = "RAVE_PROFILE_PATH is invalid: /x.dcf")
  expect_identical(run_helper(tmp, rave, port, "open")$status, 0L)
  expect_identical(wait_ready(tmp, rave, port)$status, 0L)
  expect_identical(run_helper(tmp, rave, port, "warnings")$output,
                   "RAVE_PROFILE_PATH is invalid: /x.dcf")

  expect_identical(run_helper(tmp, rave, port, "stop")$status, 0L)
  rave <- stand_in_rave(file.path(tmp, "bin"))
  expect_identical(run_helper(tmp, rave, port, "open")$status, 0L)
  expect_identical(wait_ready(tmp, rave, port)$status, 0L)
  expect_identical(run_helper(tmp, rave, port, "warnings")$output, "")
})

# The pid a stand-in wrote to `<dir>/<name>.pid`, once it is there (NA after
# 5 s)
stand_in_pid <- function(dir, name) {
  path <- file.path(dir, paste0(name, ".pid"))
  for (i in 1:50) {
    pid <- if (file.exists(path)) suppressWarnings(as.integer(readLines(path, warn = FALSE))) else integer()
    if (length(pid) == 1 && !is.na(pid)) {
      return(pid)
    }
    Sys.sleep(0.1)
  }
  NA_integer_
}

# One column of `ps` for a process, as text ("" when it does not run), or as
# a number
ps_text <- function(pid, field) {
  if (is.na(pid)) {
    return("")
  }
  out <- suppressWarnings(system2("/bin/ps", c("-o", paste0(field, "="), "-p", pid),
                                  stdout = TRUE, stderr = FALSE))
  if (length(out)) trimws(out[[1]]) else ""
}
ps_number <- function(pid, field) {
  suppressWarnings(as.integer(ps_text(pid, field)))
}

# What ends the stand-ins `pids` when a test is done: a function that sends
# KILL to each one while it is still the process it is now (the same start
# time), so a pid that another program has taken over is left alone. Make it
# while they run.
stand_in_killer <- function(pids) {
  started <- vapply(pids, ps_text, "", field = "lstart")
  function() {
    for (i in seq_along(pids)) {
      if (nzchar(started[[i]]) && identical(ps_text(pids[[i]], "lstart"), started[[i]])) {
        system2("/bin/kill", c("-KILL", pids[[i]]), stdout = FALSE, stderr = FALSE)
      }
    }
  }
}

test_that("the app's helper's stop also reaches the group a listed process leads, and its orphans", {
  tmp <- withr::local_tempdir("rave app ")
  home <- file.path(tmp, "home")
  dir.create(home)
  port <- scripts_free_port()
  # A stand-in RAVE that starts a job with job control (set -m), which leads
  # a group of its own (as a callr job), and leaves an orphan in it: a sleep
  # whose parent, a subshell, has ended. It stays as itself (its command
  # line names it), and each pid goes to a file.
  rave <- file.path(tmp, "bin", "rave")
  dir.create(dirname(rave))
  writeLines(c(
    "#!/bin/bash",
    sprintf("dir=%s", shQuote(tmp)),
    "set -m",
    '/bin/bash -c \'( /bin/sleep 60 & echo $! > "$1/orphan.pid" ); exec /bin/sleep 60\' job "$dir" &',
    'echo $! > "$dir/job.pid"',
    "set +m",
    "while :; do sleep 0.2; done"
  ), rave)
  Sys.chmod(rave, "0755", use_umask = FALSE)

  expect_identical(run_helper(home, rave, port, "open")$status, 0L)
  pid <- as.integer(readLines(file.path(home, "Library", "Logs", "RAVE", "rave.pid")))
  job <- stand_in_pid(tmp, "job")
  orphan <- stand_in_pid(tmp, "orphan")
  withr::defer(stand_in_killer(c(job, orphan, pid))())
  for (i in 1:50) {
    if (identical(ps_number(orphan, "ppid"), 1L)) break
    Sys.sleep(0.1)
  }
  expect_identical(ps_number(job, "pgid"), job)
  expect_identical(ps_number(job, "ppid"), pid)
  expect_identical(c(ps_number(orphan, "pgid"), ps_number(orphan, "ppid")), c(job, 1L))

  res <- run_helper(home, rave, port, "stop")
  expect_identical(res$status, 0L, info = res$output)
  for (i in 1:30) {
    if (!any(vapply(c(pid, job, orphan), process_alive, NA))) break
    Sys.sleep(0.1)
  }
  expect_false(process_alive(pid))
  expect_false(process_alive(job))
  # The orphan has no parent among the listed processes: only its group
  # reaches it
  expect_false(process_alive(orphan))
})

test_that("the app's helper starts RAVE as the leader of a process group, so a stop takes the workers it leaves there", {
  tmp <- withr::local_tempdir("rave app ")
  home <- file.path(tmp, "home")
  dir.create(home)
  port <- scripts_free_port()
  logs <- file.path(home, "Library", "Logs", "RAVE")
  # A stand-in RAVE that leaves a worker in its own process group, with
  # launchd as its parent, as R's parallel (PSOCK) workers are: a sleep whose
  # parent, a subshell, has ended. Then it runs until it is stopped.
  rave <- file.path(tmp, "bin", "rave")
  dir.create(dirname(rave))
  writeLines(c(
    "#!/bin/bash",
    sprintf("dir=%s", shQuote(tmp)),
    '( /bin/sleep 60 & echo $! > "$dir/worker.pid" )',
    "while :; do sleep 0.2; done"
  ), rave)
  Sys.chmod(rave, "0755", use_umask = FALSE)
  # Job control prints nothing where RAVE.app reads or the session writes
  # (a job number, "Done", "no job control in this shell")
  job_messages <- function(text) {
    grep("\\[[0-9]+\\]|Done|job control", text, value = TRUE)
  }

  # As RAVE.app runs the helper: no terminal, standard input from /dev/null
  res <- run_helper(home, rave, port, "open", detached = TRUE)
  expect_identical(res$status, 0L, info = res$output)
  expect_identical(res$output, sprintf("started http://127.0.0.1:%d/", port))
  pid <- as.integer(readLines(file.path(logs, "rave.pid")))
  worker <- stand_in_pid(tmp, "worker")
  withr::defer(stand_in_killer(c(worker, pid))())
  for (i in 1:50) {
    if (identical(ps_number(worker, "ppid"), 1L)) break
    Sys.sleep(0.1)
  }
  # The pid the helper records leads its process group, and the worker is in
  # that group, without a parent
  expect_identical(ps_number(pid, "pgid"), pid)
  expect_identical(c(ps_number(worker, "pgid"), ps_number(worker, "ppid")), c(pid, 1L))

  res <- run_helper(home, rave, port, "stop", detached = TRUE)
  expect_identical(res$status, 0L, info = res$output)
  expect_identical(res$output, "")
  for (i in 1:30) {
    if (!any(vapply(c(pid, worker), process_alive, NA))) break
    Sys.sleep(0.1)
  }
  expect_false(process_alive(pid))
  # No parent of the worker is listed: only the group RAVE leads reaches it
  expect_false(process_alive(worker))
  log <- readLines(file.path(logs, "rave.log"), warn = FALSE)
  expect_identical(job_messages(log), character(), info = paste(log, collapse = "\n"))
})

test_that("the app's helper says when RAVE is not installed", {
  tmp <- withr::local_tempdir("rave app ")
  res <- run_helper(tmp, file.path(tmp, "no such rave"), scripts_free_port(), "open")
  expect_false(res$status == 0L)
  expect_match(res$output, "Run the RAVE installer again", fixed = TRUE)
})
