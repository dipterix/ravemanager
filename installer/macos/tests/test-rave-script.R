# Tests for the pkg's `rave` command, installer/macos/payload/bin/rave. Run
# from the repository root:
# env -u TEST_INSTALLATION Rscript -e 'testthat::test_file("installer/macos/tests/test-rave-script.R", stop_on_failure = TRUE)'
#
# helper-fake-root.R lays out each fake root and runs the script there with a
# scratch HOME and a dead proxy. Most tests run CRAN's Rscript; the ones about
# what the script passes to R, and about a successful update, use
# fake_rscript(), a stand-in that records its calls and installs nothing.

library(testthat)

message_admin <- function(command) {
  paste(
    "Changing RAVE's packages changes RAVE for every account on this Mac, so it",
    "needs an administrator. Ask an administrator to run:", command
  )
}
message_done <- paste(
  "Done. Every account on this Mac now uses the updated packages; RAVE sessions",
  "already open keep the old ones until restarted."
)
message_sudo <- function(command) {
  paste(
    "RAVE doesn't run under sudo: files it saves in your home folder would belong",
    "to another account, and your own RAVE could not change them. Run it without",
    "sudo:", command
  )
}

output_lines <- function(res) {
  strsplit(res$output, "\n", fixed = TRUE)[[1]]
}

count_matches <- function(text, pattern) {
  sum(gregexpr(pattern, text, fixed = TRUE)[[1]] > 0)
}

library_listing <- function(fx) {
  list.files(fx$lib, all.files = TRUE, no.. = TRUE)
}

# The library line every R process of the script starts with
libpaths_line <- function(fx) {
  sprintf('.libPaths(c("%s", .libPaths()))', normalizePath(fx$lib))
}

test_that("the fake library's ravemanager is this checkout's, built without what .Rbuildignore leaves out", {
  fx <- new_fake_root()
  manager <- file.path(fx$lib, "ravemanager")
  repo <- file.path(fake_root_state$installer, "..", "..")
  expect_identical(
    read.dcf(file.path(manager, "DESCRIPTION"), fields = "Version")[1, 1],
    read.dcf(file.path(repo, "DESCRIPTION"), fields = "Version")[1, 1]
  )
  # inst/packaged (in .Rbuildignore) would be copied into every fake root
  expect_false(file.exists(file.path(manager, "packaged")))
})

test_that("--version prints the build, then the launcher's version line", {
  fx <- new_fake_root()
  res <- run_rave(fx, "--version")
  expect_identical(res$status, 0L, info = res$output)
  expect_match(res$output, "RAVE installer build", fixed = TRUE)
  expect_match(res$output, "manager=v", fixed = TRUE)

  r_version <- paste(R.version$major, R.version$minor, sep = ".")
  expect_identical(
    output_lines(res)[[1]],
    sprintf("RAVE installer build %s (R %s)", fx$build_id, r_version)
  )
  # The launcher's line names the build's own ravemanager
  version <- read.dcf(file.path(fx$lib, "ravemanager", "DESCRIPTION"), fields = "Version")[1, 1]
  expect_match(res$output, sprintf("RAVE 2.0 (manager=v%s)", version), fixed = TRUE)
})

test_that("--help lists the commands, and needs no R", {
  fx <- new_fake_root()
  res <- run_rave(fx, "--help")
  expect_identical(res$status, 0L, info = res$output)
  for (command in c("start", "install", "update")) {
    expect_match(res$output, paste("rave", command), fixed = TRUE)
  }

  res <- run_rave(fx, "--help", env = c(RAVE_RSCRIPT = "/nonexistent"))
  expect_identical(res$status, 0L, info = res$output)
  expect_match(res$output, "rave start", fixed = TRUE)
})

test_that("run through links, the script still finds its build", {
  fx <- new_fake_root()
  link_dir <- file.path(fx$tmp, "bin")
  dir.create(link_dir)
  link <- file.path(link_dir, "rave")
  file.symlink(file.path(fx$root, "current", "bin", "rave"), link)
  res <- run_rave(fx, "--version", command = link)
  expect_identical(res$status, 0L, info = res$output)
  expect_match(res$output, sprintf("RAVE installer build %s", fx$build_id), fixed = TRUE)
  expect_match(res$output, "manager=v", fixed = TRUE)

  # A relative link to that link
  hop_dir <- file.path(fx$tmp, "other bin")
  dir.create(hop_dir)
  hop <- file.path(hop_dir, "rave")
  file.symlink(file.path("..", "bin", "rave"), hop)
  res <- run_rave(fx, "--version", command = hop)
  expect_identical(res$status, 0L, info = res$output)
  expect_match(res$output, sprintf("RAVE installer build %s", fx$build_id), fixed = TRUE)
  expect_match(res$output, "manager=v", fixed = TRUE)
})

test_that("start stops when R's minor isn't the build's", {
  fx <- new_fake_root(r_minor = "9.9")
  res <- run_rave(fx, "start")
  expect_false(res$status == 0L)
  expect_match(res$output, "needs R 9.9", fixed = TRUE)
  expect_match(res$output, sprintf(
    "RAVE build %s needs R 9.9, but this Mac has R %s. Run the RAVE installer again; it installs R 9.9.",
    fx$build_id, fake_root_r_minor()
  ), fixed = TRUE)
})

test_that("start stops when the library lacks docopt", {
  fx <- new_fake_root(packages = c("ravemanager", "rave"))
  res <- run_rave(fx, "start")
  expect_false(res$status == 0L)
  expect_match(res$output, "is incomplete", fixed = TRUE)
  expect_match(
    res$output,
    sprintf("RAVE build %s is incomplete. Run the RAVE installer again.", fx$build_id),
    fixed = TRUE
  )
})

test_that("the script stops when R isn't there", {
  fx <- new_fake_root()
  res <- run_rave(fx, "start", env = c(RAVE_RSCRIPT = "/nonexistent"))
  expect_false(res$status == 0L)
  expect_match(res$output, "R is not installed", fixed = TRUE)
  expect_match(
    res$output,
    sprintf("R is not installed. Run the RAVE installer again; it installs R %s.", fx$r_minor),
    fixed = TRUE
  )
})

test_that("configure python says Python comes later", {
  fx <- new_fake_root()
  res <- run_rave(fx, c("configure", "python"))
  expect_false(res$status == 0L)
  expect_match(res$output, "isn't part of this RAVE installer", fixed = TRUE)
  expect_match(
    res$output,
    "Python isn't part of this RAVE installer yet; a later RAVE installer will add it.",
    fixed = TRUE
  )
})

test_that("an unknown command prints the usage", {
  fx <- new_fake_root()
  res <- run_rave(fx, "foo")
  expect_false(res$status == 0L)
  expect_match(res$output, "Usage:", fixed = TRUE)
  expect_match(res$output, "rave start", fixed = TRUE)
})

test_that("install and update need a writable library, and change nothing without one", {
  fx <- new_fake_root(writable = FALSE)
  before <- library_listing(fx)

  res <- run_rave(fx, "update")
  expect_false(res$status == 0L)
  expect_match(res$output, "needs an administrator", fixed = TRUE)
  expect_match(res$output, message_admin("rave update"), fixed = TRUE)

  res <- run_rave(fx, c("install", "r-praise"))
  expect_false(res$status == 0L)
  expect_match(res$output, "needs an administrator", fixed = TRUE)
  expect_match(res$output, message_admin("rave install r-praise"), fixed = TRUE)

  expect_identical(library_listing(fx), before)
  expect_identical(format(file.info(fx$lib)$mode), "555")
  # The profile was never applied
  expect_false(dir.exists(fx$runtime))
})

test_that("update refuses while a RAVE of this build runs", {
  fx <- new_fake_root()
  pid <- start_fake_rave(fx)
  before <- library_listing(fx)

  res <- run_rave(fx, "update")
  expect_false(res$status == 0L)
  expect_match(res$output, "RAVE is running", fixed = TRUE)
  expect_match(res$output, sprintf(
    "RAVE is running (process %d). Quit RAVE in every account, then run rave update again.", pid
  ), fixed = TRUE)
  expect_identical(library_listing(fx), before)
  expect_false(dir.exists(fx$runtime))
})

test_that("install refuses while a RAVE of this build runs, and names the command as given", {
  fx <- new_fake_root()
  pid <- start_fake_rave(fx)
  before <- library_listing(fx)

  # pak upgrades the dependencies of what it installs, so install can replace
  # packages a running RAVE has loaded
  res <- run_rave(fx, c("install", "r-praise"))
  expect_false(res$status == 0L)
  expect_match(res$output, sprintf(
    "RAVE is running (process %d). Quit RAVE in every account, then run rave install r-praise again.", pid
  ), fixed = TRUE)

  res <- run_rave(fx, c("install", "r-praise", "r-foo"))
  expect_false(res$status == 0L)
  expect_match(res$output, sprintf(
    "RAVE is running (process %d). Quit RAVE in every account, then run rave install r-praise r-foo again.",
    pid
  ), fixed = TRUE)

  expect_identical(library_listing(fx), before)
  # The profile was never applied
  expect_false(dir.exists(fx$runtime))
})

test_that("start, install and update refuse under sudo, before anything else runs", {
  fx <- new_fake_root()
  # A stand-in Rscript records every call: none may happen
  rscript <- fake_rscript(fx)
  sudo <- c(SUDO_USER = "someone", RAVE_RSCRIPT = rscript)
  before <- library_listing(fx)

  for (args in list("update", c("install", "r-praise", "r-foo"), c("start", "--no-browser"))) {
    res <- run_rave(fx, args, env = sudo)
    expect_false(res$status == 0L)
    expect_match(res$output, message_sudo(paste(c("rave", args), collapse = " ")), fixed = TRUE)
  }
  expect_length(fake_rscript_calls(rscript), 0L)

  # The sudo check comes before the R checks
  res <- run_rave(fx, "update", env = c(SUDO_USER = "someone", RAVE_RSCRIPT = "/nonexistent"))
  expect_false(res$status == 0L)
  expect_match(res$output, message_sudo("rave update"), fixed = TRUE)
  expect_false(grepl("R is not installed", res$output, fixed = TRUE), info = res$output)

  expect_identical(library_listing(fx), before)
  # The profile was never applied
  expect_false(dir.exists(fx$runtime))
})

test_that("under sudo, --version and --help still run: they apply no profile", {
  fx <- new_fake_root()
  rscript <- fake_rscript(fx)
  sudo <- c(SUDO_USER = "someone", RAVE_RSCRIPT = rscript)

  res <- run_rave(fx, "--version", env = sudo)
  expect_identical(res$status, 0L, info = res$output)
  expect_match(res$output, "RAVE installer build", fixed = TRUE)
  res <- run_rave(fx, "--help", env = sudo)
  expect_identical(res$status, 0L, info = res$output)
  expect_match(res$output, "Usage:", fixed = TRUE)
})

test_that("install applies the profile, then fails offline for an administrator", {
  fx <- new_fake_root()
  res <- run_rave(fx, c("install", "r-praise"))
  expect_false(res$status == 0L)
  expect_false(grepl("needs an administrator", res$output, fixed = TRUE), info = res$output)
  expect_match(res$output, "Could not install the R packages.", fixed = TRUE)

  # The installer's profile was applied: its runtime folder exists
  expect_match(res$output, paste("Loaded profile from:", normalizePath(fx$profile)), fixed = TRUE)
  expect_true(dir.exists(fx$runtime))
  expect_false(file.exists(file.path(fx$lib, "praise")))
})

test_that("a bad RAVE_PROFILE_PATH warns and falls back to the installer's profile", {
  fx <- new_fake_root()
  missing_profile <- file.path(fx$tmp, "no such profile.dcf")
  res <- run_rave(fx, c("install", "r-praise"), env = c(RAVE_PROFILE_PATH = missing_profile))
  expect_match(res$output, "RAVE_PROFILE_PATH is invalid", fixed = TRUE)
  expect_match(res$output, "Using the RAVE installer's profile instead", fixed = TRUE)
  expect_match(res$output, paste("RAVE_PROFILE_PATH is invalid:", missing_profile), fixed = TRUE)
  expect_match(res$output, "  - profile not found", fixed = TRUE)
  expect_match(res$output, paste("Loaded profile from:", normalizePath(fx$profile)), fixed = TRUE)
  expect_true(dir.exists(fx$runtime))
})

test_that("R processes read ~/.Rprofile, all but the R-minor probe", {
  fx <- new_fake_root()
  writeLines(c(
    'cat("USER RPROFILE RAN\\n")',
    'cat("RPROFILE ON STDERR\\n", file = stderr())'
  ), file.path(fx$home, ".Rprofile"))
  res <- run_rave(fx, "--version")
  expect_identical(res$status, 0L, info = res$output)
  expect_true("USER RPROFILE RAN" %in% output_lines(res), info = res$output)
  # Only the launcher read it: the probe runs with --vanilla
  expect_identical(count_matches(res$output, "RPROFILE ON STDERR"), 1L)
})

test_that("a package that ~/.Rprofile loaded from another library is reported", {
  fx <- new_fake_root()
  second <- fake_root_foreign_library(fx)
  writeLines(
    sprintf('invisible(loadNamespace("ravescriptforeign", lib.loc = %s))', deparse(second)),
    file.path(fx$home, ".Rprofile")
  )
  res <- run_rave(fx, c("install", "r-praise"))
  expect_match(res$output, "Loaded before RAVE's profile", fixed = TRUE)
  expect_match(res$output, sprintf("ravescriptforeign (%s)", normalizePath(second)), fixed = TRUE)
})

test_that("start becomes R, with the start marker and the launcher's arguments unchanged", {
  fx <- new_fake_root()
  record <- file.path(fx$tmp, "start record.rds")
  writeLines(sprintf(paste0(
    "saveRDS(list(pid = Sys.getpid(), args = commandArgs(TRUE), ",
    "ps = system(sprintf('ps -ww -o args= -p %%d', Sys.getpid()), intern = TRUE)), %s)"
  ), deparse(record)), file.path(fx$home, ".Rprofile"))

  args <- c("start", "--port=80", "--host=local host", "--no-browser")
  res <- run_rave(fx, args)
  # The launcher got the options: it turns down the port
  expect_false(res$status == 0L)
  expect_match(res$output, "Invalid port number", fixed = TRUE)
  expect_match(res$output, paste("Loaded profile from:", normalizePath(fx$profile)), fixed = TRUE)

  rec <- readRDS(record)
  # The script exec'ed R, so R has the script's process id
  expect_identical(rec$pid, res$pid)
  expect_identical(rec$args, args)
  # `pgrep -f rave-pkg-start:<BuildId>` matches R's command line
  expect_match(paste(rec$ps, collapse = "\n"), paste0("rave-pkg-start:", fx$build_id), fixed = TRUE)
})

test_that("start also writes the profile's warnings to RAVE_WARNING_FILE (for RAVE.app)", {
  fx <- new_fake_root()
  second <- fake_root_foreign_library(fx)
  writeLines(
    sprintf('invisible(loadNamespace("ravescriptforeign", lib.loc = %s))', deparse(second)),
    file.path(fx$home, ".Rprofile")
  )
  warnings_file <- file.path(fx$tmp, "rave warnings.txt")
  writeLines("from an earlier start", warnings_file)

  res <- run_rave(fx, c("start", "--port=80"), env = c(
    RAVE_PROFILE_PATH = file.path(fx$tmp, "missing.dcf"),
    RAVE_WARNING_FILE = warnings_file
  ))
  # The profile was applied; then the launcher turned the port down
  expect_false(res$status == 0L)
  expect_match(res$output, "Invalid port number", fixed = TRUE)
  # The warnings are still printed
  expect_match(res$output, "RAVE_PROFILE_PATH is invalid", fixed = TRUE)
  expect_match(res$output, "Loaded before RAVE's profile", fixed = TRUE)

  written <- readLines(warnings_file)
  expect_identical(written[[1]], "from an earlier start")
  written <- paste(written, collapse = "\n")
  expect_match(written, "RAVE_PROFILE_PATH is invalid", fixed = TRUE)
  expect_match(written, "Using the RAVE installer's profile instead", fixed = TRUE)
  expect_match(written, "Loaded before RAVE's profile", fixed = TRUE)
  # Errors are not warnings
  expect_false(grepl("Invalid port number", written, fixed = TRUE))
})

test_that("each command's R code starts with RAVE's library, and arguments reach R as given", {
  fx <- new_fake_root()
  rscript <- fake_rscript(fx)
  env <- c(RAVE_RSCRIPT = rscript)
  lib <- normalizePath(fx$lib)
  new_calls <- function(seen) {
    calls <- fake_rscript_calls(rscript)
    calls[setdiff(seq_along(calls), seq_len(seen))]
  }
  code_lines <- function(call) {
    expect_identical(call[[1]], "-e")
    strsplit(call[[2]], "\n", fixed = TRUE)[[1]]
  }
  launcher <- sprintf('source("%s")', file.path(lib, "ravemanager", "shell", "launcher.R"))

  res <- run_rave(fx, c("install", "r-praise", "r-foo"), env = env)
  expect_identical(res$status, 0L, info = res$output)
  expect_match(res$output, message_done, fixed = TRUE)
  calls <- new_calls(0)
  expect_length(calls, 2)
  # The probe, then the install with the names as arguments
  expect_identical(calls[[1]][1:2], c("--vanilla", "-e"))
  lines <- code_lines(calls[[2]])
  expect_identical(lines[[1]], libpaths_line(fx))
  expect_true(any(grepl("ravemanager:::pkg_profile_path()", lines, fixed = TRUE)))
  expect_true(any(grepl("add_r_package(name, lib = ", lines, fixed = TRUE)))
  expect_identical(calls[[2]][-(1:2)], c("names", "praise", "foo"))

  res <- run_rave(fx, c("start", "--port=8799", "--no-browser"), env = env)
  expect_identical(res$status, 0L, info = res$output)
  calls <- new_calls(2)
  expect_length(calls, 2)
  lines <- code_lines(calls[[2]])
  expect_identical(lines[[1]], libpaths_line(fx))
  expect_true(paste("# rave-pkg-start:", fx$build_id, sep = "") %in% lines)
  expect_identical(lines[[length(lines)]], launcher)
  expect_identical(calls[[2]][-(1:2)], c("start", "--port=8799", "--no-browser"))

  res <- run_rave(fx, "--version", env = env)
  expect_identical(res$status, 0L, info = res$output)
  calls <- new_calls(4)
  expect_length(calls, 2)
  expect_identical(code_lines(calls[[2]]), c(libpaths_line(fx), launcher))
  expect_identical(calls[[2]][-(1:2)], "--version")

  # Only the probe skips ~/.Rprofile and ~/.Renviron
  for (call in fake_rscript_calls(rscript)) {
    probe <- any(grepl("R.version", call, fixed = TRUE))
    expect_identical("--vanilla" %in% call, probe)
    expect_false(any(c("--no-init-file", "--no-environ", "--no-site-file") %in% call))
  }
})

test_that("RAVE's library is written into the R code as an R string", {
  fx <- new_fake_root(name = 'apps "rave" \\ x')
  rscript <- fake_rscript(fx)
  res <- run_rave(fx, c("install", "r-praise"), env = c(RAVE_RSCRIPT = rscript))
  expect_identical(res$status, 0L, info = res$output)
  call <- fake_rscript_calls(rscript)[[2]]
  first <- parse(text = strsplit(call[[2]], "\n", fixed = TRUE)[[1]][[1]])[[1]]
  expect_identical(first[[2]][[2]], normalizePath(fx$lib))
})

test_that("after update, a marked ravemanager in R's library is refreshed; an unmarked one isn't touched", {
  fx <- new_fake_root()
  rscript <- fake_rscript(fx)
  env <- c(RAVE_RSCRIPT = rscript)
  copy <- file.path(fx$rlib, "ravemanager")
  dir.create(copy)
  writeLines(c("Package: ravemanager", "Version: 0.0.1"), file.path(copy, "DESCRIPTION"))
  writeLines("2026.01.0", file.path(copy, "RAVE-INSTALLER"))
  writeLines("from an older build", file.path(copy, "old-file"))

  res <- run_rave(fx, "update", env = env)
  expect_identical(res$status, 0L, info = res$output)
  expect_match(res$output, message_done, fixed = TRUE)
  expect_identical(
    unname(tools::md5sum(file.path(copy, "DESCRIPTION"))),
    unname(tools::md5sum(file.path(fx$lib, "ravemanager", "DESCRIPTION")))
  )
  expect_identical(readLines(file.path(copy, "RAVE-INSTALLER")), fx$build_id)
  expect_false(file.exists(file.path(copy, "old-file")))
  expect_identical(list.files(fx$rlib, all.files = TRUE, no.. = TRUE), "ravemanager")

  # update's R code: ravemanager first, then update_rave() with the profile
  calls <- fake_rscript_calls(rscript)
  expect_length(calls, 3)
  manager <- strsplit(calls[[2]][[2]], "\n", fixed = TRUE)[[1]]
  expect_identical(manager[[1]], libpaths_line(fx))
  expect_true(any(grepl("available.packages", manager, fixed = TRUE)))
  update <- strsplit(calls[[3]][[2]], "\n", fixed = TRUE)[[1]]
  expect_identical(update[[1]], libpaths_line(fx))
  expect_true(any(grepl("ravemanager:::pkg_profile_path()", update, fixed = TRUE)))
  expect_true(any(grepl(
    sprintf('ravemanager::update_rave(lib_path = "%s", python = FALSE)', normalizePath(fx$lib)),
    update, fixed = TRUE
  )))

  # A copy without the marker isn't the installer's: it stays as it is
  unlink(copy, recursive = TRUE)
  dir.create(copy)
  writeLines(c("Package: ravemanager", "Version: 0.0.1"), file.path(copy, "DESCRIPTION"))
  res <- run_rave(fx, "update", env = env)
  expect_identical(res$status, 0L, info = res$output)
  expect_identical(readLines(file.path(copy, "DESCRIPTION")), c("Package: ravemanager", "Version: 0.0.1"))
  expect_identical(list.files(copy), "DESCRIPTION")
})

test_that("update fails offline before changing anything", {
  fx <- new_fake_root()
  # A guard: update_rave() must never run here (offline it would still look
  # through every library on .libPaths(), R's own included)
  writeLines(c(
    "setHook(packageEvent('ravemanager', 'onLoad'), function(...) {",
    "  ns <- asNamespace('ravemanager')",
    "  unlockBinding('update_rave', ns)",
    "  assign('update_rave', function(...) stop('TEST GUARD: update_rave() ran'), envir = ns)",
    "})"
  ), file.path(fx$home, ".Rprofile"))
  copy <- file.path(fx$rlib, "ravemanager")
  dir.create(copy)
  writeLines("2026.01.0", file.path(copy, "RAVE-INSTALLER"))
  before <- library_listing(fx)

  res <- run_rave(fx, "update")
  expect_false(res$status == 0L)
  expect_match(
    res$output,
    "RAVE did not finish updating. Check your internet connection and run rave update again.",
    fixed = TRUE
  )
  expect_false(grepl("TEST GUARD", res$output, fixed = TRUE), info = res$output)
  expect_false(grepl(message_done, res$output, fixed = TRUE))
  expect_identical(library_listing(fx), before)
  expect_identical(list.files(copy), "RAVE-INSTALLER")
  expect_identical(readLines(file.path(copy, "RAVE-INSTALLER")), "2026.01.0")
})
