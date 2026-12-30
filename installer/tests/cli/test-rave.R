# Tests for the `rave` command: the front in Python, installer/cli, which both
# installers ship (on macOS behind the launcher file
# installer/macos/payload/bin/rave). On macOS, RAVE_TEST_COMMAND=bash runs them
# against the soft-retired bash script, installer/macos/retired/rave, instead
# (helper-fake-root.R), by hand only. Run from the repository root:
# env -u TEST_INSTALLATION Rscript -e 'testthat::test_file("installer/tests/cli/test-rave.R", stop_on_failure = TRUE)'
#
# helper-fake-root.R lays out each fake root and runs `rave` there with a
# scratch home and a proxy that reaches nothing. Most tests run a real R (CRAN's on macOS); the
# ones about what `rave` passes to R, and about a successful update, use
# fake_rscript(), a stand-in that records its calls and installs nothing.

library(testthat)

# ---- what `rave` says, which differs in a few words on Windows: there the
# installation is this account's alone, and no RAVE runs while packages change

# When this account cannot write to the installer's library
message_admin <- function(fx, command) {
  if (test_on_windows()) {
    return(sprintf(
      "This account cannot write to RAVE's R library, %s. Run the RAVE installer again.", true_path(fx$lib)
    ))
  }
  paste(
    "Changing RAVE's packages changes RAVE for every account on this Mac, so it",
    "needs an administrator. Ask an administrator to run:", command
  )
}
message_done <- if (test_on_windows()) {
  "Done. RAVE now uses the updated packages."
} else {
  paste(
    "Done. Every account on this Mac now uses the updated packages; RAVE sessions",
    "already open keep the old ones until restarted."
  )
}
message_own_done <- if (test_on_windows()) {
  "Done. RAVE started with this profile now uses the updated packages."
} else {
  paste(
    "Done. RAVE started with this profile now uses the updated packages; RAVE",
    "sessions already open keep the old ones until restarted."
  )
}
message_sudo <- function(command) {
  paste(
    "RAVE doesn't run under sudo: files it saves in your home folder would belong",
    "to another account, and your own RAVE could not change them. Run it without",
    "sudo:", command
  )
}
message_no_python <- paste(
  "Python for RAVE isn't installed. Run the RAVE installer again and keep",
  '"Python for RAVE" ticked.'
)
# What install and update say while RAVE runs: `command` is the command as it
# was given, and `pids` the processes, in pgrep's order
message_running <- function(pids, command) {
  if (test_on_windows()) {
    return(sprintf(
      "RAVE is running (process %s). Add --stop-running to stop it first: rave %s --stop-running",
      paste(pids, collapse = ", "), command
    ))
  }
  sprintf(paste(
    "RAVE is running (process %s). Add --stop-running to stop it first, or --ignore-running to go on",
    "while it runs (open sessions keep the old packages until restarted): rave %s --stop-running"
  ), paste(pids, collapse = ", "), command)
}
message_not_stopped <- function(pids, command) {
  if (test_on_windows()) {
    return(sprintf(
      "Could not stop RAVE (process %s). Quit RAVE, then run again: rave %s", paste(pids, collapse = ", "), command
    ))
  }
  sprintf(paste(
    "Could not stop RAVE (process %s): it may run in another account. Quit RAVE there, or add",
    "--ignore-running: rave %s --ignore-running"
  ), paste(pids, collapse = ", "), command)
}
# The calls of the stand-in Rscript (fake_rscript()) that ask R to stop the
# running RAVEs, after its first `seen` calls
stop_calls <- function(rscript, seen = 0L) {
  calls <- fake_rscript_calls(rscript)
  calls <- calls[seq_along(calls) > seen]
  calls[vapply(calls, function(call) any(grepl("stop_build_sessions", call, fixed = TRUE)), NA)]
}

# A ~/.Rprofile that replaces ravemanager's validate_python() with a stand-in
# returning `missing`, so `rave configure python` needs no real Python
stand_in_validate_python <- function(fx, missing) {
  writeLines(c(
    "setHook(packageEvent('ravemanager', 'onLoad'), function(...) {",
    "  ns <- asNamespace('ravemanager')",
    "  unlockBinding('validate_python', ns)",
    sprintf(paste0(
      "  assign('validate_python', function(...) { message('STAND-IN validate_python'); ",
      "invisible(%s) }, envir = ns)"
    ), paste(deparse(missing), collapse = "")),
    "})"
  ), file.path(fx$r_home, ".Rprofile"))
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

# Whether the folder `path` is a link to another one
is_link <- function(path) {
  !identical(true_path(path), file.path(true_path(dirname(path)), basename(path)))
}

# The library line every R process of the script starts with
libpaths_line <- function(fx) {
  sprintf('.libPaths(c("%s", .libPaths()))', true_path(fx$lib))
}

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

test_that("--version names RAVE's Python and Node.js when they are installed", {
  fx <- new_fake_root()
  res <- run_rave(fx, "--version")
  expect_identical(res$status, 0L, info = res$output)
  expect_false(any(grepl("^(Python|Node[.]js) ", output_lines(res))), info = res$output)

  environment <- fake_root_python(fx, version = "3.11.9")
  node <- fake_root_node(fx, version = "22.12.0")
  res <- run_rave(fx, "--version")
  expect_identical(res$status, 0L, info = res$output)
  expect_identical(output_lines(res)[1:3], c(
    sprintf("RAVE installer build %s (R %s)", fx$build_id,
            paste(R.version$major, R.version$minor, sep = ".")),
    paste(version_of(fake_python_program(environment)), "(RAVE's environment)"),
    paste("Node.js", sub("^v", "", version_of(node)))
  ))
  expect_match(res$output, "manager=v", fixed = TRUE)
})

test_that("--help lists the commands, and needs no R", {
  fx <- new_fake_root()
  res <- run_rave(fx, "--help")
  expect_identical(res$status, 0L, info = res$output)
  for (command in c("start", "run", "install", "update", "configure python")) {
    expect_match(res$output, paste("rave", command), fixed = TRUE)
  }

  res <- run_rave(fx, "--help", env = c(RAVE_RSCRIPT = "/nonexistent"))
  expect_identical(res$status, 0L, info = res$output)
  expect_match(res$output, "rave start", fixed = TRUE)
})

test_that("run through links, the script still finds its build", {
  fx <- new_fake_root()
  if (test_on_windows()) {
    # A link to the installation's folder: Windows has no links to programs
    link_to_folder(fx$root, file.path(fx$tmp, "linked rave"))
    links <- file.path(fx$tmp, "linked rave", "bin", basename(fx$script))
  } else {
    link_dir <- file.path(fx$tmp, "bin")
    dir.create(link_dir)
    link <- file.path(link_dir, "rave")
    file.symlink(file.path(fx$root, "current", "bin", "rave"), link)
    # A relative link to that link
    hop_dir <- file.path(fx$tmp, "other bin")
    dir.create(hop_dir)
    hop <- file.path(hop_dir, "rave")
    file.symlink(file.path("..", "bin", "rave"), hop)
    links <- c(link, hop)
  }
  for (link in links) {
    res <- run_rave(fx, "--version", command = link)
    expect_identical(res$status, 0L, info = res$output)
    expect_match(res$output, sprintf("RAVE installer build %s", fx$build_id), fixed = TRUE)
    expect_match(res$output, "manager=v", fixed = TRUE)
  }
})

test_that("on macOS, without the installer's Python every command stops in the launcher file, before R", {
  skip_if(test_on_windows() || tested_rave() != "python", "macOS's launcher file runs the front")
  fx <- new_fake_root()
  rscript <- fake_rscript(fx)
  python <- file.path(fx$root, "ExternBin", "conda", "bin", "python")
  expect_true(file.remove(python))
  # The launcher file finds the root from its own path, links resolved
  missing <- file.path(true_path(fx$root), "ExternBin", "conda", "bin", "python")
  for (args in list("--version", "info")) {
    res <- run_rave(fx, args, env = c(RAVE_RSCRIPT = rscript))
    expect_identical(res$status, 1L, info = res$output)
    expect_identical(res$output, sprintf(
      "Python for RAVE isn't installed: %s is missing. Run the RAVE installer again.", missing
    ))
  }
  expect_length(fake_rscript_calls(rscript), 0L)
})

test_that("on macOS the front writes no compiled files into the build", {
  skip_if(test_on_windows() || tested_rave() != "python", "macOS's launcher file runs the front")
  fx <- new_fake_root()
  # -I makes Python ignore PYTHONDONTWRITEBYTECODE: the launcher file's -B is what
  # keeps the build as installed
  for (args in list("--version", c("job", "list"))) {
    res <- run_rave(fx, args, env = c(PYTHONDONTWRITEBYTECODE = NA))
    expect_identical(res$status, 0L, info = res$output)
  }
  for (folder in c(dirname(fx$script), file.path(fx$build, "cli"), file.path(fx$build, "cli", "rave_cli"))) {
    expect_false(dir.exists(file.path(folder, "__pycache__")), info = folder)
  }
})

test_that("RAVE_BUILD_DIR runs the checkout's script on another build, from any working folder", {
  fx <- new_fake_root()
  checkout <- checkout_rave(fx)
  elsewhere <- file.path(fx$tmp, "elsewhere")
  dir.create(elsewhere)

  # Without it, the checkout's script looks for its build in the checkout
  res <- withr::with_dir(elsewhere, run_rave(fx, "--version", command = checkout$script))
  expect_identical(res$status, 1L, info = res$output)
  expect_match(res$output, sprintf("RAVE build %s is incomplete", checkout$build), fixed = TRUE)

  # With it, the build's BUILD and library are the ones used (rave-debug.sh)
  res <- withr::with_dir(elsewhere, run_rave(
    fx, "--version", command = checkout$script, env = c(RAVE_BUILD_DIR = fx$build)
  ))
  expect_identical(res$status, 0L, info = res$output)
  expect_identical(
    output_lines(res)[[1]],
    sprintf("RAVE installer build %s (R %s)", fx$build_id,
            paste(R.version$major, R.version$minor, sep = "."))
  )
  version <- read.dcf(file.path(fx$lib, "ravemanager", "DESCRIPTION"), fields = "Version")[1, 1]
  expect_match(res$output, sprintf("RAVE 2.0 (manager=v%s)", version), fixed = TRUE)
})

test_that("RAVE_PKG_PROFILE, when set, replaces the installer's profile", {
  fx <- new_fake_root()
  # The same profile with another pandoc folder, which `rave run` passes on
  # as RSTUDIO_PANDOC
  other_pandoc <- file.path(fx$tmp, "other pandoc")
  dir.create(other_pandoc)
  other <- file.path(fx$tmp, "other profile.dcf")
  lines <- readLines(fx$profile)
  expect_identical(sum(startsWith(lines, "paths/pandoc: ")), 1L)
  lines[startsWith(lines, "paths/pandoc: ")] <- paste("paths/pandoc:", other_pandoc)
  writeLines(lines, other)

  show <- c("run", print_env_words("RAVE_PKG_PROFILE", "RSTUDIO_PANDOC"))
  res <- run_rave(fx, show, split = TRUE)
  expect_identical(res$status, 0L, info = res$output)
  expect_identical(strsplit(res$stdout, "\n", fixed = TRUE)[[1]], c(
    true_path(fx$profile),
    true_path(file.path(fx$root, "ExternBin", "pandoc"))
  ))

  res <- run_rave(fx, show, env = c(RAVE_PKG_PROFILE = other), split = TRUE)
  expect_identical(res$status, 0L, info = res$output)
  expect_identical(strsplit(res$stdout, "\n", fixed = TRUE)[[1]], c(other, true_path(other_pandoc)))
})

test_that("start stops when R's minor isn't the build's", {
  fx <- new_fake_root(r_minor = "9.9")
  res <- run_rave(fx, "start")
  expect_false(res$status == 0L)
  expect_match(res$output, "needs R 9.9", fixed = TRUE)
  expect_match(res$output, sprintf(
    "RAVE build %s needs R 9.9, but %s has R %s. Run the RAVE installer again; it installs R 9.9.",
    fx$build_id, if (test_on_windows()) "its folder" else "this Mac", fake_root_r_minor()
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

test_that("configure python checks RAVE's Python and names its version and folder", {
  fx <- new_fake_root()
  environment <- fake_root_python(fx, version = "3.11.9")
  # What a complete environment reports: configure_python() never installs
  # these two, but validate_python() checks them
  stand_in_validate_python(fx, c("nipy", "antspynet"))

  res <- run_rave(fx, c("configure", "python"))
  expect_identical(res$status, 0L, info = res$output)
  expect_match(res$output, "STAND-IN validate_python", fixed = TRUE)
  expect_match(res$output, paste("Loaded profile from:", true_path(fx$profile)), fixed = TRUE)
  expect_identical(
    output_lines(res)[[length(output_lines(res))]],
    sprintf("Python for RAVE works: %s in %s", version_of(fake_python_program(environment)), true_path(environment))
  )
})

test_that("configure python fails when a package RAVE's Python ships cannot be imported", {
  fx <- new_fake_root()
  fake_root_python(fx)
  stand_in_validate_python(fx, c("mne", "h5py", "nipy", "antspynet"))

  res <- run_rave(fx, c("configure", "python"))
  expect_identical(res$status, 1L, info = res$output)
  expect_match(
    res$output,
    "Python for RAVE is incomplete: mne, h5py cannot be imported. Run the RAVE installer again.",
    fixed = TRUE
  )
  expect_false(grepl("Python for RAVE works", res$output, fixed = TRUE))
})

test_that("configure python says Python isn't installed, and never looks further", {
  fx <- new_fake_root()
  # validate_python() would try to make an environment, online
  stand_in_validate_python(fx, character())

  res <- run_rave(fx, c("configure", "python"))
  expect_identical(res$status, 1L, info = res$output)
  expect_match(res$output, message_no_python, fixed = TRUE)
  expect_false(grepl("STAND-IN validate_python", res$output, fixed = TRUE))
})

# The R code (second argument) and the names (after the leading word) of the
# last command's own R process, which is the last call before a recording one
content_call <- function(rscript) {
  calls <- fake_rscript_calls(rscript)
  recording <- vapply(calls, function(call) any(grepl("write_updated_record", call, fixed = TRUE)), TRUE)
  calls <- calls[!recording]
  calls[[length(calls)]]
}

test_that("install py-<name> calls the conda installer, and pip-<name> the pip one", {
  fx <- new_fake_root()
  rscript <- fake_rscript(fx)
  env <- c(RAVE_RSCRIPT = rscript)
  res <- run_rave(fx, c("install", "py-fftw"), env = env)
  expect_identical(res$status, 0L, info = res$output)
  expect_match(res$output, message_done, fixed = TRUE)
  call <- content_call(rscript)
  expect_match(call[[2]], paste0("# rave-pkg-change:", fx$build_id), fixed = TRUE)
  expect_identical(call[-(1:2)], c("names", "py-fftw"))

  rscript <- fake_rscript(fx)
  res <- run_rave(fx, c("install", "pip-threebrainpy"), env = c(RAVE_RSCRIPT = rscript))
  expect_identical(res$status, 0L, info = res$output)
  call <- content_call(rscript)
  expect_identical(call[-(1:2)], c("names", "pip-threebrainpy"))
  # The names are recorded as given
  recording <- fake_rscript_calls(rscript)
  recording <- recording[[length(recording)]][[2]]
  expect_match(recording, 'c("pip-threebrainpy")', fixed = TRUE)
})

test_that("a mixed install runs one R process with the names as arguments", {
  fx <- new_fake_root()
  rscript <- fake_rscript(fx)
  res <- run_rave(fx, c("install", "r-a", "py-b", "pip-c", "r-d"), env = c(RAVE_RSCRIPT = rscript))
  expect_identical(res$status, 0L, info = res$output)
  calls <- fake_rscript_calls(rscript)
  # The R-minor probe, the targets probe, the install, and the recording
  expect_length(calls, 4L)
  expect_identical(calls[[3]][-(1:2)], c("names", "a", "py-b", "pip-c", "d"))
  expect_false(grepl("py-b", calls[[3]][[2]], fixed = TRUE))
  expect_match(calls[[4]][[2]], 'c("r-a", "py-b", "pip-c", "r-d")', fixed = TRUE)
})

test_that("install py- without Python for RAVE fails with the Python message only", {
  fx <- new_fake_root()
  before <- library_listing(fx)
  for (names in list("py-fftw", "pip-fftw", c("r-praise", "py-fftw"))) {
    res <- run_rave(fx, c("install", names))
    expect_identical(res$status, 1L, info = res$output)
    label <- paste(names, collapse = " ")
    expect_match(res$output, message_no_python, fixed = TRUE, info = label)
    # No second line that blames the names or the internet connection
    expect_false(grepl("failed|Could not|internet", res$output), info = label)
  }
  expect_false(file.exists(fx$additions))
  expect_false(file.exists(file.path(fx$build, "UPDATED")))
  expect_identical(library_listing(fx), before)
})

test_that("install py- and pip- need a package name, and other names name all three prefixes", {
  fx <- new_fake_root()
  rscript <- fake_rscript(fx)
  env <- c(RAVE_RSCRIPT = rscript)
  for (name in c("r-", "py-", "pip-")) {
    res <- run_rave(fx, c("install", name), env = env)
    expect_identical(res$status, 1L, info = res$output)
    expect_identical(res$output, sprintf("`%s` needs a package name after it.", name))
  }
  res <- run_rave(fx, c("install", "praise"), env = env)
  expect_identical(res$status, 1L, info = res$output)
  expect_match(res$output, "r-praise", fixed = TRUE)
  expect_match(res$output, "py-praise", fixed = TRUE)
  expect_match(res$output, "pip-praise", fixed = TRUE)
  expect_length(fake_rscript_calls(rscript), 0L)
})

test_that("install with Python names that fail says which command failed", {
  fx <- new_fake_root()
  rscript <- fake_rscript(fx)
  res <- run_rave(fx, c("install", "py-fftw"),
                  env = c(RAVE_RSCRIPT = rscript, FAKE_RSCRIPT_FAIL = "install_py_packages"))
  expect_identical(res$status, 1L, info = res$output)
  expect_identical(
    res$output,
    "rave install py-fftw failed. Check the package names and your internet connection."
  )
  expect_false(file.exists(file.path(fx$build, "UPDATED")))
})

test_that("install py- into the installer's Python needs an administrator", {
  fx <- new_fake_root(writable = FALSE)
  rscript <- fake_rscript(fx)
  res <- run_rave(fx, c("install", "py-fftw"), env = c(RAVE_RSCRIPT = rscript))
  expect_identical(res$status, 1L, info = res$output)
  expect_match(res$output, message_admin(fx, "rave install py-fftw"), fixed = TRUE)
  # The two probes, and no install
  expect_length(fake_rscript_calls(rscript), 2L)
})

# The R code of the call and its names
call_code <- function(call) call[[2]]

test_that("template add passes names as arguments, not code", {
  fx <- new_fake_root()
  rscript <- fake_rscript(fx)
  name <- "bert\"); system(\"touch x\"); (\""
  res <- run_rave(fx, c("template", "add", name, "fsaverage"), env = c(RAVE_RSCRIPT = rscript))
  expect_identical(res$status, 0L, info = res$output)
  call <- fake_rscript_calls(rscript)[[2]]
  expect_identical(call[-(1:2)], c("names", name, "fsaverage"))
  expect_false(grepl("touch x", call_code(call), fixed = TRUE))
  expect_match(call_code(call), "threeBrain::download_template_subject(", fixed = TRUE)
  # The profile is applied first, and nothing is recorded
  expect_match(call_code(call), "use_profile", fixed = TRUE)
  expect_false(grepl("rave-pkg-change", call_code(call), fixed = TRUE))
  expect_length(fake_rscript_calls(rscript), 2L)
  expect_false(file.exists(file.path(fx$build, "UPDATED")))
  expect_false(file.exists(fx$additions))
})

test_that("template add ants- uses rpyANTs", {
  fx <- new_fake_root()
  rscript <- fake_rscript(fx)
  res <- run_rave(fx, c("template", "add", "ants-ch2", "N27"), env = c(RAVE_RSCRIPT = rscript))
  expect_identical(res$status, 0L, info = res$output)
  call <- fake_rscript_calls(rscript)[[2]]
  expect_identical(call[-(1:2)], c("names", "ants-ch2", "N27"))
})

test_that("template needs a subcommand and names", {
  fx <- new_fake_root()
  rscript <- fake_rscript(fx)
  for (args in list("template", c("template", "add"))) {
    res <- run_rave(fx, args, env = c(RAVE_RSCRIPT = rscript))
    expect_identical(res$status, 1L, info = res$output)
    expect_match(res$output, "Usage:", fixed = TRUE)
  }
  expect_length(fake_rscript_calls(rscript), 0L)
})

test_that("snippets update forces the download", {
  fx <- new_fake_root()
  rscript <- fake_rscript(fx)
  res <- run_rave(fx, c("snippets", "update"), env = c(RAVE_RSCRIPT = rscript))
  expect_identical(res$status, 0L, info = res$output)
  call <- fake_rscript_calls(rscript)[[2]]
  expect_match(call_code(call), "ravepipeline::update_local_snippet(force = TRUE)", fixed = TRUE)
  expect_length(fake_rscript_calls(rscript), 2L)
})

test_that("subject install passes its argument", {
  fx <- new_fake_root()
  rscript <- fake_rscript(fx)
  where <- "https://example.com/a b/subject.zip"
  res <- run_rave(fx, c("subject", "install", where), env = c(RAVE_RSCRIPT = rscript))
  expect_identical(res$status, 0L, info = res$output)
  call <- fake_rscript_calls(rscript)[[2]]
  expect_match(call_code(call), "ravecore::install_subject(", fixed = TRUE)
  expect_match(call_code(call), "ask = FALSE", fixed = TRUE)
  expect_identical(call[-(1:2)], c("install", where))
  expect_false(grepl("example.com", call_code(call), fixed = TRUE))
})

test_that("subject openneuro passes subjects and tag", {
  fx <- new_fake_root()
  rscript <- fake_rscript(fx)
  env <- c(RAVE_RSCRIPT = rscript)
  res <- run_rave(fx, c("subject", "openneuro", "ds003688", "--subjects", "sub-01,sub-02", "--tag=v1"), env = env)
  expect_identical(res$status, 0L, info = res$output)
  call <- fake_rscript_calls(rscript)[[2]]
  expect_match(call_code(call), "ravecore::install_openneuro", fixed = TRUE)
  expect_match(call_code(call), "accession_number = ", fixed = TRUE)
  expect_match(call_code(call), "subject_codes", fixed = TRUE)
  expect_identical(call[-(1:2)], c("openneuro", "ds003688", "sub-01,sub-02", "v1"))

  # Options left out are left out of the call
  rscript <- fake_rscript(fx)
  res <- run_rave(fx, c("subject", "openneuro", "ds003688"), env = c(RAVE_RSCRIPT = rscript))
  expect_identical(res$status, 0L, info = res$output)
  call <- content_call(rscript)
  expect_identical(call[-(1:2)], c("openneuro", "ds003688", "", ""))

  for (args in list(c("subject", "openneuro"), c("subject", "openneuro", "ds1", "--bogus"),
                    c("subject", "openneuro", "ds1", "--subjects"), c("subject", "install"))) {
    res <- run_rave(fx, args, env = env)
    expect_identical(res$status, 1L, info = res$output)
  }
})

test_that("standard accounts may run template, snippets and subject commands", {
  fx <- new_fake_root(writable = FALSE)
  rscript <- fake_rscript(fx)
  env <- c(RAVE_RSCRIPT = rscript)
  for (args in list(c("template", "add", "N27"), c("snippets", "update"), c("snippets", "use-shared"),
                    c("subject", "install", "x.zip"), c("subject", "openneuro", "ds003688"))) {
    res <- run_rave(fx, args, env = env)
    expect_identical(res$status, 0L, info = paste(c(args, res$output), collapse = " "))
    expect_false(grepl("administrator", res$output, fixed = TRUE))
  }
})

test_that("template, snippets and subject commands refuse sudo", {
  fx <- new_fake_root()
  rscript <- fake_rscript(fx)
  for (command in c("update", "use-shared")) {
    res <- run_rave(fx, c("snippets", command), env = c(RAVE_RSCRIPT = rscript, SUDO_USER = "someone"))
    expect_identical(res$status, 1L, info = res$output)
    expect_match(res$output, message_sudo(paste("rave snippets", command)), fixed = TRUE)
  }
  expect_length(fake_rscript_calls(rscript), 0L)
})

test_that("snippets use-shared takes no arguments, and passes the build to R", {
  fx <- new_fake_root()
  rscript <- fake_rscript(fx)
  res <- run_rave(fx, c("snippets", "use-shared", "extra"), env = c(RAVE_RSCRIPT = rscript))
  expect_identical(res$status, 1L, info = res$output)
  expect_match(res$output, "Usage:", fixed = TRUE)
  expect_length(fake_rscript_calls(rscript), 0L)
  res <- run_rave(fx, c("snippets", "use-shared"), env = c(RAVE_RSCRIPT = rscript))
  expect_identical(res$status, 0L, info = res$output)
  # The build's root holds UserPreferences, as the profile's build/root's does
  code <- call_code(content_call(rscript))
  expect_match(code, "ravemanager:::use_shared_snippets(", fixed = TRUE)
  expect_match(code, true_path(fx$build), fixed = TRUE)
})

# ---- the content commands, with recorders for the functions they call -----------

# A ~/.Rprofile that replaces the functions the content commands call with
# recorders, so real R runs the script's code and nothing is installed or
# downloaded. Each call is appended to the file in RAVE_TEST_CALLS as one line
# (the function and the arguments as R writes them), and the library each
# add_r_package() call names to the file in RAVE_TEST_LIBS. With
# RAVE_TEST_PY_FAILS set, install_py_packages() stops after recording; with
# RAVE_TEST_PY_UNREADABLE set it stops with a `rave_python_problem`.
# pkg_python_environment() returns the installer's environment, a folder made
# here, so the Python check passes and the Python packages go to what every
# account shares. Returns the environment variables the script needs.
stand_in_content_functions <- function(fx) {
  calls <- file.path(fx$tmp, "recorded calls.txt")
  environment <- file.path(fx$root, "ExternBin", "conda", "envs", "rave-rpymat-conda-env")
  dir.create(environment, recursive = TRUE, showWarnings = FALSE)
  environment <- true_path(environment)
  writeLines(c(
    ".rec <- function(line) cat(line, '\\n', sep = '', file = Sys.getenv('RAVE_TEST_CALLS'), append = TRUE)",
    ".call_line <- function(name, args) paste0(name, sub('^list', '', paste(deparse(args), collapse = '')))",
    ".swap <- function(pkg, name, fun) {",
    "  setHook(packageEvent(pkg, 'onLoad'), function(...) {",
    "    ns <- asNamespace(pkg)",
    "    unlockBinding(name, ns)",
    "    assign(name, fun, envir = ns)",
    "  })",
    "}",
    sprintf(".swap('ravemanager', 'pkg_python_environment', function() %s)", deparse(environment)),
    ".swap('ravemanager', 'install_py_packages', function(packages, method) {",
    "  .rec(.call_line('install_py_packages', list(packages, method)))",
    "  if (nzchar(Sys.getenv('RAVE_TEST_PY_UNREADABLE'))) stop(ravemanager:::python_problem('STAND-IN environment cannot be read'))",
    "  if (nzchar(Sys.getenv('RAVE_TEST_PY_FAILS'))) stop('STAND-IN failure', call. = FALSE)",
    "})",
    ".swap('ravemanager', 'add_r_package', function(pkg, lib, ...) {",
    "  .rec(.call_line('add_r_package', list(pkg)))",
    "  cat(lib, '\\n', sep = '', file = Sys.getenv('RAVE_TEST_LIBS'), append = TRUE)",
    "})",
    ".swap('threeBrain', 'download_template_subject', function(...) .rec(.call_line('download_template_subject', list(...))))",
    ".swap('rpyANTs', 'ensure_template', function(...) .rec(.call_line('ensure_template', list(...))))",
    ".swap('ravepipeline', 'update_local_snippet', function(...) .rec(.call_line('update_local_snippet', list(...))))",
    ".swap('ravecore', 'install_subject', function(...) .rec(.call_line('install_subject', list(...))))",
    ".swap('ravecore', 'install_openneuro', function(...) .rec(.call_line('install_openneuro', list(...))))"
  ), file.path(fx$r_home, ".Rprofile"))
  c(RAVE_TEST_CALLS = calls, RAVE_TEST_LIBS = file.path(fx$tmp, "recorded libraries.txt"))
}

recorded_calls <- function(env) {
  path <- env[["RAVE_TEST_CALLS"]]
  if (file.exists(path)) readLines(path) else character()
}

recorded_libs <- function(env) {
  path <- env[["RAVE_TEST_LIBS"]]
  if (file.exists(path)) readLines(path) else character()
}

additions_of <- function(fx) {
  path <- fx$additions
  if (!file.exists(path)) return(character())
  unname(read.dcf(path)[, "Package"])
}

updated_change <- function(fx) {
  path <- file.path(fx$build, "UPDATED")
  if (!file.exists(path)) return(NA_character_)
  unname(read.dcf(path)[1, "Change"])
}

test_that("install sends r- names to the R installer, py- to conda and pip- to pip, in that order", {
  fx <- new_fake_root()
  env <- stand_in_content_functions(fx)
  res <- run_rave(fx, c("install", "r-a", "py-b", "pip-c", "r-d"), env = env)
  expect_identical(res$status, 0L, info = res$output)
  expect_identical(recorded_calls(env), c(
    'add_r_package("a")', 'add_r_package("d")',
    'install_py_packages("b", "conda")', 'install_py_packages("c", "pip")'
  ))
  expect_identical(sort(additions_of(fx)), c("pip-c", "py-b", "r-a", "r-d"))

  unlink(env[["RAVE_TEST_CALLS"]])
  res <- run_rave(fx, c("install", "pip-x", "py-y", "py-z"), env = env)
  expect_identical(res$status, 0L, info = res$output)
  expect_identical(recorded_calls(env), c(
    'install_py_packages(c("y", "z"), "conda")', 'install_py_packages("x", "pip")'
  ))
})

test_that("a mixed install whose Python step fails records the R packages it installed", {
  fx <- new_fake_root()
  env <- c(stand_in_content_functions(fx), RAVE_TEST_PY_FAILS = "1")
  res <- run_rave(fx, c("install", "r-a", "py-b"), env = env)
  expect_identical(res$status, 1L, info = res$output)
  expect_match(res$output,
    "rave install r-a py-b failed. Check the package names and your internet connection.", fixed = TRUE)
  expect_identical(additions_of(fx), "r-a")
  expect_identical(updated_change(fx), "rave install r-a")
  expect_false(grepl(message_done, res$output, fixed = TRUE))

  # An R-only command that stops part way records what it installed
  fx <- new_fake_root()
  rscript <- fake_rscript(fx)
  res <- run_rave(fx, c("install", "r-a", "r-b"), env = c(RAVE_RSCRIPT = rscript, FAKE_RSCRIPT_FAIL = "add_r_package"))
  expect_identical(res$status, 1L, info = res$output)
  expect_match(res$output, "Could not install the R packages.", fixed = TRUE)
  # The stand-in R wrote nothing, so nothing is recorded
  expect_identical(additions_of(fx), character())
  expect_identical(updated_change(fx), NA_character_)
})

test_that("a Python step that installs nothing records nothing", {
  fx <- new_fake_root()
  env <- c(stand_in_content_functions(fx), RAVE_TEST_PY_FAILS = "1")
  res <- run_rave(fx, c("install", "py-b"), env = env)
  expect_identical(res$status, 1L, info = res$output)
  expect_identical(additions_of(fx), character())
  expect_identical(updated_change(fx), NA_character_)
})

test_that("an environment that cannot be read stops install with its own message and records the R packages", {
  fx <- new_fake_root()
  env <- c(stand_in_content_functions(fx), RAVE_TEST_PY_UNREADABLE = "1")
  res <- run_rave(fx, c("install", "r-a", "pip-b"), env = env)
  expect_identical(res$status, 1L, info = res$output)
  expect_match(res$output, "STAND-IN environment cannot be read", fixed = TRUE)
  expect_false(grepl("internet|failed", res$output))
  expect_identical(additions_of(fx), "r-a")
  expect_identical(updated_change(fx), "rave install r-a")
})

test_that("template add sends a name to threeBrain and an ants- name to rpyANTs", {
  fx <- new_fake_root()
  env <- stand_in_content_functions(fx)
  res <- run_rave(fx, c("template", "add", "foo", "ants-bar"), env = env)
  expect_identical(res$status, 0L, info = res$output)
  expect_identical(recorded_calls(env), c('download_template_subject("foo")', 'ensure_template("bar")'))
})

test_that("snippets update forces the download, and subject install passes its argument", {
  fx <- new_fake_root()
  env <- stand_in_content_functions(fx)
  res <- run_rave(fx, c("snippets", "update"), env = env)
  expect_identical(res$status, 0L, info = res$output)
  res <- run_rave(fx, c("subject", "install", "https://example.com/a b.zip"), env = env)
  expect_identical(res$status, 0L, info = res$output)
  expect_identical(recorded_calls(env), c(
    "update_local_snippet(force = TRUE)",
    'install_subject("https://example.com/a b.zip", ask = FALSE)'
  ))
})

test_that("snippets use-shared links the profile's snippet folder to the shared one and keeps the account's own", {
  fx <- new_fake_root()
  shared <- file.path(fx$files, "UserPreferences", "shared", "data", "R", "raveio", "rave-gists-main")
  dir.create(shared, recursive = TRUE)
  writeLines("# shared", file.path(shared, "a.R"))
  # The account's snippet folder with the installer's profile: in the R cache
  # folder the profile names (paths/r_user_cache), under the root
  cache <- file.path(fx$files, "UserPreferences", "shared", "users", Sys.info()[["user"]], "cache", "R", "raveio")
  own <- file.path(cache, "rave-gists-main")
  dir.create(own, recursive = TRUE)
  writeLines("# mine", file.path(own, "mine.R"))
  kept <- function() list.files(cache, pattern = "^rave-gists-main[.]own-", full.names = TRUE)
  # R's own cache folder in the scratch home, which plain R uses too
  home_cache <- if (test_on_windows()) {
    file.path(fx$home, "AppData", "Local", "R", "cache")
  } else {
    file.path(fx$home, "Library", "Caches", "org.R-project.R")
  }

  # A folder of the account's own is kept under another name, which is said
  res <- run_rave(fx, c("snippets", "use-shared"))
  expect_identical(res$status, 0L, info = res$output)
  expect_identical(true_path(own), true_path(shared))
  expect_identical(readLines(file.path(own, "a.R")), "# shared")
  expect_length(kept(), 1L)
  expect_identical(readLines(file.path(kept(), "mine.R")), "# mine")
  expect_match(res$output, basename(kept()), fixed = TRUE)

  # Again: it says the folder is shared already, and changes nothing
  res <- run_rave(fx, c("snippets", "use-shared"))
  expect_identical(res$status, 0L, info = res$output)
  expect_match(res$output, "already", fixed = TRUE)
  expect_identical(true_path(own), true_path(shared))
  expect_length(kept(), 1L)
  # nothing was put in R's own cache folder of the account
  expect_false(dir.exists(file.path(home_cache, "R", "raveio")))

  # Without the shared folder: an error that names it, and the account's
  # folder stays as it is
  unlink(own)
  dir.create(own)
  unlink(shared, recursive = TRUE)
  res <- run_rave(fx, c("snippets", "use-shared"))
  expect_identical(res$status, 1L, info = res$output)
  expect_match(res$output, "shared snippet folder", fixed = TRUE)
  expect_match(res$output, "rave snippets use-shared failed", fixed = TRUE)
  expect_true(dir.exists(own))
  expect_false(is_link(own))
  expect_length(kept(), 1L)
})

test_that("subject openneuro passes the arguments given by name, and leaves the others out", {
  fx <- new_fake_root()
  env <- stand_in_content_functions(fx)
  res <- run_rave(fx, c("subject", "openneuro", "ds003688", "--subjects", "a,b", "--tag", "t"), env = env)
  expect_identical(res$status, 0L, info = res$output)
  res <- run_rave(fx, c("subject", "openneuro", "ds003688"), env = env)
  expect_identical(res$status, 0L, info = res$output)
  res <- run_rave(fx, c("subject", "openneuro", "ds1", "--tag=v2"), env = env)
  expect_identical(res$status, 0L, info = res$output)
  expect_identical(recorded_calls(env), c(
    'install_openneuro(accession_number = "ds003688", subject_codes = c("a", "b"), tag = "t")',
    'install_openneuro(accession_number = "ds003688")',
    'install_openneuro(accession_number = "ds1", tag = "v2")'
  ))
})

# ---- rave run -------------------------------------------------------------------

test_that("run puts RAVE's bin folder first on PATH, once, and leaves the rest of PATH as it was", {
  fx <- new_fake_root()
  bin <- path_entry(fx$bin)
  rest <- fake_root_path(fx)
  for (path in list(rest, c(rest[1:2], bin, rest[-(1:2)]))) {
    res <- run_rave(fx, c("run", print_env_words("PATH")),
                    env = c(PATH = paste(path, collapse = .Platform$path.sep)), split = TRUE)
    expect_identical(res$status, 0L, info = res$output)
    expect_identical(res$stdout, paste0(paste(c(bin, rest), collapse = .Platform$path.sep), "\n"))
  }
})

test_that("run passes stdin, stdout and the exit status through, and writes nothing of its own on stdout", {
  fx <- new_fake_root()
  # Only the program may write to stdout: an MCP server talks over it
  writeLines('cat("RPROFILE ON STDOUT\\n")', file.path(fx$r_home, ".Rprofile"))

  res <- run_rave(fx, c("run", python_words("import sys; sys.stdout.write('x')")), split = TRUE)
  expect_identical(res$status, 0L, info = res$output)
  expect_identical(res$stdout, "x")

  input <- file.path(fx$tmp, "input.txt")
  writeBin(charToRaw("line one\nline two"), input)
  copy <- python_words("import sys; sys.stdout.buffer.write(sys.stdin.buffer.read())")
  res <- run_rave(fx, c("run", copy), split = TRUE, stdin = input)
  expect_identical(res$status, 0L, info = res$output)
  expect_identical(res$stdout, "line one\nline two")

  res <- run_rave(fx, c("run", python_words("raise SystemExit(7)")), split = TRUE)
  expect_identical(res$status, 7L, info = res$output)
  expect_identical(res$stdout, "")
})

test_that("run gives the program rpymat's variables from the profile, and unsets them without RAVE's Python", {
  fx <- new_fake_root()
  elsewhere <- c(R_RPYMAT_CONDA_PREFIX = "/elsewhere/envs/lab")
  show <- c("run", print_env_words("R_RPYMAT_CONDA_PREFIX"))
  res <- run_rave(fx, show, env = elsewhere, split = TRUE)
  expect_identical(res$status, 0L, info = res$output)
  expect_identical(res$stdout, "<unset>\n")

  fake_root_python(fx)
  res <- run_rave(fx, show, env = elsewhere, split = TRUE)
  expect_identical(res$status, 0L, info = res$output)
  expect_identical(res$stdout, paste0(file.path(fx$root, "ExternBin", "conda", "envs", "rave"), "\n"))

  # The rest of what `rave start` gets from the profile
  res <- run_rave(fx, c("run", print_env_words("RSTUDIO_PANDOC")), split = TRUE)
  expect_identical(res$stdout, paste0(true_path(file.path(fx$root, "ExternBin", "pandoc")), "\n"))
})

test_that("run finds a program by its name on PATH: the profile's first", {
  fx <- new_fake_root()
  echo_program("the account's", "rave-test-program", fx$stub_bin)
  res <- run_rave(fx, c("run", "rave-test-program", "x"), split = TRUE)
  expect_identical(res$status, 0L, info = res$output)
  expect_identical(res$stdout, "the account's\n")
  echo_program("RAVE's", "rave-test-program", fx$bin[[1]])
  res <- run_rave(fx, c("run", "rave-test-program", "x"), split = TRUE)
  expect_identical(res$stdout, "RAVE's\n")

  # A program in the working folder is not on PATH
  here <- file.path(fx$tmp, "working folder")
  dir.create(here)
  echo_program("the working folder's", "rave-test-here", here)
  res <- withr::with_dir(here, run_rave(fx, c("run", "rave-test-here"), split = TRUE))
  expect_identical(res$status, 127L, info = res$output)
})

test_that("run reports a program it cannot find, or a missing program, on stderr", {
  fx <- new_fake_root()
  res <- run_rave(fx, c("run", "rave-test-no-such-program", "--flag"), split = TRUE)
  expect_identical(res$status, 127L, info = res$output)
  expect_identical(res$stdout, "")
  expect_identical(res$stderr, "rave run: rave-test-no-such-program: command not found\n")

  res <- run_rave(fx, "run", split = TRUE)
  expect_false(res$status == 0L)
  expect_identical(res$stdout, "")
  expect_match(res$stderr, "Usage:", fixed = TRUE)
  expect_match(res$stderr, "rave run <program>", fixed = TRUE)
})

test_that("a program that the system does not start is named, and stops only a command that needs it", {
  skip_if(tested_rave() == "bash", "bash runs any file as a script")
  fx <- new_fake_root()
  no_program <- function(path) {
    path <- if (test_on_windows()) paste0(path, ".exe") else path
    unlink(path)
    writeLines("not a program", path)
    Sys.chmod(path, "0755", use_umask = FALSE)
    path
  }
  node <- no_program(fake_root_node(fx))
  res <- run_rave(fx, "--version", split = TRUE)
  expect_identical(res$status, 0L, info = res$output)
  expect_match(res$stdout, "manager=v", fixed = TRUE)
  expect_no_match(res$stdout, "Node.js", fixed = TRUE)
  expect_match(res$stderr, paste0("^", gsub(".", "[.]", true_path(node), fixed = TRUE), ": [^\n]+\n$"))

  other <- no_program(file.path(fx$tmp, "other"))
  res <- run_rave(fx, c("run", other), split = TRUE)
  expect_identical(res$status, 126L, info = res$output)
  expect_identical(res$stdout, "")
  expect_match(res$stderr, paste0("rave run: ", other, ": "), fixed = TRUE)
  expect_length(output_lines(list(output = res$stderr)), 1L)

  res <- run_rave(fx, "start", env = c(RAVE_RSCRIPT = no_program(file.path(fx$tmp, "Rscript"))), split = TRUE)
  expect_identical(res$status, 1L, info = res$output)
  expect_match(res$stderr, "R could not run. Run the RAVE installer again", fixed = TRUE)
  expect_no_match(res$stderr, "Traceback", fixed = TRUE)
})

test_that("run stops on stderr, without running the program, when the profile has problems", {
  fx <- new_fake_root()
  unlink(fx$profile)
  marker <- file.path(fx$tmp, "the program ran")
  res <- run_rave(fx, c("run", python_words("import sys; open(sys.argv[1], 'w')", marker)), split = TRUE)
  expect_false(res$status == 0L)
  expect_identical(res$stdout, "")
  expect_match(res$stderr, "The RAVE installer's profile has problems", fixed = TRUE)
  expect_match(res$stderr, "rave run: RAVE's profile could not be applied.", fixed = TRUE)
  expect_false(file.exists(marker))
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
  expect_match(res$output, message_admin(fx, "rave update"), fixed = TRUE)

  res <- run_rave(fx, c("install", "r-praise"))
  expect_false(res$status == 0L)
  expect_match(res$output, message_admin(fx, "rave install r-praise"), fixed = TRUE)

  expect_identical(library_listing(fx), before)
  expect_mode(fx$lib, "555")
  # The profile was never applied
  expect_false(dir.exists(fx$runtime))
})

test_that("update refuses while a RAVE of this build runs, and names the two options", {
  fx <- new_fake_root()
  pid <- start_fake_rave(fx)
  before <- library_listing(fx)

  res <- run_rave(fx, "update")
  expect_identical(res$status, 1L, info = res$output)
  expect_match(res$output, message_running(pid, "update"), fixed = TRUE)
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
  expect_identical(res$status, 1L, info = res$output)
  expect_match(res$output, message_running(pid, "install r-praise"), fixed = TRUE)

  res <- run_rave(fx, c("install", "r-praise", "r-foo"))
  expect_identical(res$status, 1L, info = res$output)
  expect_match(res$output, message_running(pid, "install r-praise r-foo"), fixed = TRUE)

  expect_identical(library_listing(fx), before)
  # The profile was never applied
  expect_false(dir.exists(fx$runtime))
})

test_that("start, run, install, update and configure python refuse under sudo, before anything else runs", {
  fx <- new_fake_root()
  # A stand-in Rscript records every call: none may happen
  rscript <- fake_rscript(fx)
  sudo <- c(SUDO_USER = "someone", RAVE_RSCRIPT = rscript)
  before <- library_listing(fx)

  for (args in list("update", c("install", "r-praise", "r-foo"), c("start", "--no-browser"),
                    c("run", "printenv", "PATH"), c("configure", "python"))) {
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
  expect_match(res$output, paste("Loaded profile from:", true_path(fx$profile)), fixed = TRUE)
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
  expect_match(res$output, paste("Loaded profile from:", true_path(fx$profile)), fixed = TRUE)
  expect_true(dir.exists(fx$runtime))
})

# A copy of the fake root's profile in its temporary folder, with `fields`
# changed and the fields named in `drop` left out
personal_profile <- function(fx, fields = character(), drop = character(),
                             name = "my profile.dcf") {
  x <- read.dcf(fx$profile)
  for (field in names(fields)) {
    x[1, field] <- fields[[field]]
  }
  x <- x[, setdiff(colnames(x), drop), drop = FALSE]
  path <- file.path(fx$tmp, name)
  write.dcf(x, path, width = 10000L, keep.white = colnames(x))
  path
}

test_that("--profile names the profile for start, install, update and configure python, and R never sees the option", {
  fx <- new_fake_root()
  rscript <- fake_rscript(fx)
  personal <- personal_profile(fx)
  # --profile wins over RAVE_PROFILE_PATH
  env <- c(RAVE_RSCRIPT = rscript, RAVE_PROFILE_PATH = file.path(fx$tmp, "from the environment.dcf"))
  cases <- list(
    list(args = c("--profile", personal, "start", "--port=8799"), r_args = c("start", "--port=8799")),
    list(args = c("start", paste0("--profile=", personal), "--no-browser"), r_args = c("start", "--no-browser")),
    # As the launcher starts a session: the logged child gets the profile too
    list(args = c("--log", file.path(fx$tmp, "start.log"), "--profile", personal, "start", "--port=8799"),
         r_args = c("start", "--port=8799")),
    list(args = c("install", "r-praise", "--profile", personal), r_args = c("names", "praise")),
    list(args = c("update", "--profile", personal), r_args = character()),
    list(args = c("configure", "python", "--profile", personal), r_args = character()),
    list(args = c("--profile", personal, "configure", "python"), r_args = character())
  )
  seen <- 0L
  for (case in cases) {
    res <- run_rave(fx, case$args, env = env)
    label <- paste(case$args, collapse = " ")
    expect_identical(res$status, 0L, info = paste(label, res$output, sep = "\n"))
    calls <- fake_rscript_calls(rscript)
    envs <- fake_rscript_envs(rscript)
    new <- setdiff(seq_along(calls), seq_len(seen))
    seen <- length(calls)
    # A successful install or update ends with an R process that records the
    # change; it is not one of the command's own
    recording <- vapply(calls, function(call) any(grepl("write_updated_record", call, fixed = TRUE)), TRUE)
    new <- new[!recording[new]]
    # The probe, then the command's R processes
    expect_gte(length(new), 2L, label = label)
    if (length(new) < 2L) next
    # Every R process but the probe gets the profile, as --profile gives it
    for (i in new[-1]) {
      expect_identical(env_value(envs[[i]], "RAVE_PROFILE_PATH"), personal, label = label)
      expect_identical(env_value(envs[[i]], "RAVE_PROFILE_STRICT"), "true", label = label)
      expect_false(any(grepl("--profile", calls[[i]], fixed = TRUE)), label = label)
    }
    expect_identical(calls[[new[[length(new)]]]][-(1:2)], case$r_args, label = label)
  }

  # Without it, RAVE_PROFILE_PATH stays as it was, and not strict
  res <- run_rave(fx, c("configure", "python"), env = env)
  expect_identical(res$status, 0L, info = res$output)
  last <- fake_rscript_envs(rscript)[[length(fake_rscript_calls(rscript))]]
  expect_identical(env_value(last, "RAVE_PROFILE_PATH"), env[["RAVE_PROFILE_PATH"]])
  expect_identical(env_value(last, "RAVE_PROFILE_STRICT"), "<unset>")
})

test_that("--profile takes a path relative to the working folder, or under ~", {
  fx <- new_fake_root()
  rscript <- fake_rscript(fx)
  personal <- personal_profile(fx)
  in_home <- file.path(fx$home, "lab.dcf")
  file.copy(personal, in_home)
  old_wd <- setwd(fx$tmp)
  on.exit(setwd(old_wd), add = TRUE)

  last_profile <- function() {
    envs <- fake_rscript_envs(rscript)
    if (length(envs)) env_value(envs[[length(envs)]], "RAVE_PROFILE_PATH") else NA_character_
  }
  res <- run_rave(fx, c("update", "--profile", "my profile.dcf"), env = c(RAVE_RSCRIPT = rscript))
  expect_identical(res$status, 0L, info = res$output)
  expect_identical(last_profile(), file.path(true_path(fx$tmp), "my profile.dcf"))

  res <- run_rave(fx, c("update", "--profile=~/lab.dcf"), env = c(RAVE_RSCRIPT = rscript))
  expect_identical(res$status, 0L, info = res$output)
  expect_identical(last_profile(), in_home)
})

test_that("--profile without a file, or naming no file, stops before R runs", {
  fx <- new_fake_root()
  rscript <- fake_rscript(fx)
  env <- c(RAVE_RSCRIPT = rscript)
  for (args in list(c("start", "--profile"), c("start", "--profile="), c("--profile", "", "update"),
                    c("start", "--profile", "--no-browser"))) {
    res <- run_rave(fx, args, env = env, split = TRUE)
    label <- paste(args, collapse = " ")
    expect_identical(res$status, 1L, label = label)
    expect_identical(res$stdout, "", label = label)
    expect_identical(res$stderr, "rave: --profile needs a profile file after it.\n", label = label)
  }
  missing <- file.path(fx$tmp, "no such profile.dcf")
  res <- run_rave(fx, c("install", "r-praise", "--profile", missing), env = env, split = TRUE)
  expect_identical(res$status, 1L)
  expect_identical(res$stderr, sprintf("rave: no profile file at %s.\n", missing))
  res <- run_rave(fx, c("--profile", fx$tmp, "start"), env = env, split = TRUE)
  expect_identical(res$status, 1L)
  expect_identical(res$stderr, sprintf("rave: no profile file at %s.\n", fx$tmp))
  expect_length(fake_rscript_calls(rscript), 0L)
})

test_that("run takes --profile before the program; after it, the option is the program's", {
  fx <- new_fake_root()
  pandoc <- file.path(fx$tmp, "my pandoc")
  personal <- personal_profile(fx, c("paths/pandoc" = pandoc))

  res <- run_rave(fx, c("run", "--profile", personal, print_env_words("RSTUDIO_PANDOC", "RAVE_PROFILE_PATH")),
                  split = TRUE)
  expect_identical(res$status, 0L, info = res$output)
  expect_identical(res$stdout, paste0(pandoc, "\n", personal, "\n"))

  echo <- python_words("import sys; print(*sys.argv[1:])")
  res <- run_rave(fx, c("run", echo, "--profile", personal), split = TRUE)
  expect_identical(res$status, 0L, info = res$output)
  expect_identical(res$stdout, paste0("--profile ", personal, "\n"))
})

test_that("a profile given with --profile that has problems stops the command: no fallback to the installer's", {
  fx <- new_fake_root()
  broken <- personal_profile(fx, drop = "paths/library", name = "broken.dcf")
  marker <- file.path(fx$tmp, "the program ran")
  res <- run_rave(fx, c("run", "--profile", broken, python_words("import sys; open(sys.argv[1], 'w')", marker)),
                  split = TRUE)
  expect_false(res$status == 0L)
  expect_identical(res$stdout, "")
  expect_match(res$stderr, paste("The profile given with --profile has problems:", broken), fixed = TRUE)
  expect_match(res$stderr, "paths/library is missing", fixed = TRUE)
  expect_false(grepl("Using the RAVE installer's profile instead", res$stderr, fixed = TRUE))
  expect_match(res$stderr, "rave run: RAVE's profile could not be applied.", fixed = TRUE)
  expect_false(file.exists(marker))

  res <- run_rave(fx, c("configure", "python", "--profile", broken))
  expect_false(res$status == 0L)
  expect_match(res$output, "The profile given with --profile has problems", fixed = TRUE)
  expect_false(grepl("Loaded profile from", res$output, fixed = TRUE))
})

test_that("R processes read ~/.Rprofile, all but the R-minor probe", {
  fx <- new_fake_root()
  writeLines(c(
    'cat("USER RPROFILE RAN\\n")',
    'cat("RPROFILE ON STDERR\\n", file = stderr())'
  ), file.path(fx$r_home, ".Rprofile"))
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
    file.path(fx$r_home, ".Rprofile")
  )
  res <- run_rave(fx, c("install", "r-praise"))
  expect_match(res$output, "Loaded before RAVE's profile", fixed = TRUE)
  expect_match(res$output, sprintf("ravescriptforeign (%s)", true_path(second)), fixed = TRUE)
})

test_that("start becomes R, with the start marker and the launcher's arguments unchanged", {
  fx <- new_fake_root()
  record <- file.path(fx$tmp, "start record.rds")
  writeLines(sprintf(
    "saveRDS(list(pid = %s, args = commandArgs(TRUE), line = %s), %s)",
    # Windows has no exec: there R is a child of the script's process
    if (test_on_windows()) "ps::ps_ppid()" else "Sys.getpid()",
    if (test_on_windows()) "ps::ps_cmdline()" else "system(sprintf('ps -ww -o args= -p %d', Sys.getpid()), intern = TRUE)",
    deparse(record)
  ), file.path(fx$r_home, ".Rprofile"))

  args <- c("start", "--port=80", "--host=local host", "--no-browser")
  res <- run_rave(fx, args)
  # The launcher got the options: it turns down the port
  expect_false(res$status == 0L)
  expect_match(res$output, "Invalid port number", fixed = TRUE)
  expect_match(res$output, paste("Loaded profile from:", true_path(fx$profile)), fixed = TRUE)

  rec <- readRDS(record)
  # The script exec'ed R, so R has the script's process id
  expect_identical(rec$pid, res$pid)
  expect_identical(rec$args, args)
  # `pgrep -f rave-pkg-start:<BuildId>` matches R's command line
  expect_match(paste(rec$line, collapse = "\n"), paste0("rave-pkg-start:", fx$build_id), fixed = TRUE)
})

test_that("start also writes the profile's warnings to RAVE_WARNING_FILE (for RAVE.app)", {
  fx <- new_fake_root()
  second <- fake_root_foreign_library(fx)
  writeLines(
    sprintf('invisible(loadNamespace("ravescriptforeign", lib.loc = %s))', deparse(second)),
    file.path(fx$r_home, ".Rprofile")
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
  lib <- true_path(fx$lib)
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
  expect_length(calls, 4)
  # The R-minor probe, the targets probe, then the install with the names as
  # arguments, then the record
  expect_identical(calls[[1]][1:2], c("--vanilla", "-e"))
  expect_identical(code_lines(calls[[2]]), c(
    libpaths_line(fx),
    "quit(save = 'no', status = ravemanager:::pkg_install_targets(python = FALSE))"
  ))
  lines <- code_lines(calls[[3]])
  expect_identical(lines[[1]], libpaths_line(fx))
  expect_true(any(grepl("ravemanager:::pkg_profile_path()", lines, fixed = TRUE)))
  expect_true(any(grepl(sprintf('add_r_package(name, lib = "%s")', true_path(fx$lib)), lines, fixed = TRUE)))
  expect_identical(calls[[3]][-(1:2)], c("names", "praise", "foo"))

  res <- run_rave(fx, c("start", "--port=8799", "--no-browser"), env = env)
  expect_identical(res$status, 0L, info = res$output)
  calls <- new_calls(4)
  expect_length(calls, 2)
  lines <- code_lines(calls[[2]])
  expect_identical(lines[[1]], libpaths_line(fx))
  expect_true(paste("# rave-pkg-start:", fx$build_id, sep = "") %in% lines)
  expect_identical(lines[[length(lines)]], launcher)
  expect_identical(calls[[2]][-(1:2)], c("start", "--port=8799", "--no-browser"))

  res <- run_rave(fx, "--version", env = env)
  expect_identical(res$status, 0L, info = res$output)
  calls <- new_calls(6)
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
  # Windows allows no quote and no backslash in a name
  fx <- new_fake_root(name = if (test_on_windows()) "apps 'rave' %x% & (y)" else 'apps "rave" \\ x')
  rscript <- fake_rscript(fx)
  res <- run_rave(fx, c("install", "r-praise"), env = c(RAVE_RSCRIPT = rscript))
  expect_identical(res$status, 0L, info = res$output)
  call <- content_call(rscript)
  lines <- strsplit(call[[2]], "\n", fixed = TRUE)[[1]]
  first <- parse(text = lines[[1]])[[1]]
  expect_identical(first[[2]][[2]], true_path(fx$lib))
  # and so is the library the packages go to
  install <- parse(text = grep("add_r_package", lines, value = TRUE, fixed = TRUE))[[1]]
  expect_identical(install[["lib"]], true_path(fx$lib))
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

  # update's R code, after the two probes: ravemanager first, then
  # update_rave() with the profile
  calls <- fake_rscript_calls(rscript)
  # then one that records the change, and a last one for the snippets
  expect_length(calls, 6)
  expect_true(any(grepl("write_updated_record", calls[[5]], fixed = TRUE)))
  manager <- strsplit(calls[[3]][[2]], "\n", fixed = TRUE)[[1]]
  expect_identical(manager[[1]], libpaths_line(fx))
  expect_true(any(grepl("available.packages", manager, fixed = TRUE)))
  # On Windows only as a ready-made package: building one there needs Rtools
  into <- if (test_on_windows()) "lib = \"%s\", type = 'binary')" else "lib = \"%s\")"
  expect_true(any(grepl(sprintf(into, true_path(fx$lib)), manager, fixed = TRUE)))
  kind <- if (test_on_windows()) "type = 'binary'" else "type = 'source'"
  expect_match(grep("available.packages", manager, value = TRUE, fixed = TRUE), kind, fixed = TRUE)
  update <- strsplit(calls[[4]][[2]], "\n", fixed = TRUE)[[1]]
  expect_identical(update[[1]], libpaths_line(fx))
  expect_true(any(grepl("ravemanager:::pkg_profile_path()", update, fixed = TRUE)))
  expect_true(any(grepl(
    sprintf('ravemanager::update_rave(lib_path = "%s", python = FALSE)', true_path(fx$lib)),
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

test_that("update refreshes the profile's snippets last; a failure there is only a warning", {
  fx <- new_fake_root()
  rscript <- fake_rscript(fx)
  env <- c(RAVE_RSCRIPT = rscript)
  snippet_calls <- function(calls) {
    which(vapply(calls, function(call) any(grepl("update_local_snippet", call, fixed = TRUE)), TRUE))
  }
  res <- run_rave(fx, "update", env = env)
  expect_identical(res$status, 0L, info = res$output)
  expect_false(grepl("snippets could not be refreshed", res$output, fixed = TRUE))
  calls <- fake_rscript_calls(rscript)
  at <- snippet_calls(calls)
  # once, after update_rave() and the record of the change
  expect_identical(at, length(calls))
  code <- strsplit(calls[[at]][[2]], "\n", fixed = TRUE)[[1]]
  expect_identical(code[[1]], libpaths_line(fx))
  # with the profile applied, so they go to the profile's R cache folder
  expect_true(any(grepl("ravemanager::use_profile(", code, fixed = TRUE)))
  expect_identical(code[[length(code)]], "ravepipeline::update_local_snippet(force = TRUE)")
  # it changes no package
  expect_false(paste0("# rave-pkg-change:", fx$build_id) %in% code)

  # The step fails: the packages are updated all the same
  seen <- length(calls)
  res <- run_rave(fx, "update", env = c(env, FAKE_RSCRIPT_FAIL = "update_local_snippet"))
  expect_identical(res$status, 0L, info = res$output)
  expect_match(
    res$output,
    "RAVE is updated, but its snippets could not be refreshed. Run rave snippets update to try again.",
    fixed = TRUE
  )
  expect_match(res$output, message_done, fixed = TRUE)
  later <- fake_rscript_calls(rscript)[-seq_len(seen)]
  expect_length(snippet_calls(later), 1L)
  # the change is recorded before the snippets are tried
  recorded <- which(vapply(later, function(call) any(grepl("write_updated_record", call, fixed = TRUE)), TRUE))
  expect_identical(recorded, snippet_calls(later) - 1L)

  # An update that fails refreshes nothing
  seen <- length(fake_rscript_calls(rscript))
  res <- run_rave(fx, "update", env = c(env, FAKE_RSCRIPT_FAIL = "ravemanager::update_rave"))
  expect_false(res$status == 0L)
  expect_length(snippet_calls(fake_rscript_calls(rscript)[-seq_len(seen)]), 0L)

  # A profile's own library: its snippets too
  own <- file.path(fx$tmp, "my library")
  dir.create(own)
  seen <- length(fake_rscript_calls(rscript))
  res <- run_rave(fx, "update", env = c(env, FAKE_RSCRIPT_LIBRARY = true_path(own)))
  expect_identical(res$status, 0L, info = res$output)
  expect_identical(res$output, message_own_done)
  expect_length(snippet_calls(fake_rscript_calls(rscript)[-seq_len(seen)]), 1L)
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
  ), file.path(fx$r_home, ".Rprofile"))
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

# ---- rave launcher, --log, rave session, the change marker and the records ----

iso_pattern <- "[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}[+-][0-9]{2}:[0-9]{2}"

test_that("rave launcher rejects --profile, unknown options, --port, sudo and missing Python before running R", {
  fx <- new_fake_root()
  rscript <- fake_rscript(fx)
  # -h / --help prints usage with exit 0 and runs no R
  for (flag in c("-h", "--help")) {
    res <- run_rave(fx, c("launcher", flag), env = c(RAVE_RSCRIPT = rscript))
    expect_identical(res$status, 0L, info = flag)
    expect_match(res$output, "rave launcher [--no-browser]", fixed = TRUE, info = flag)
  }
  # --port (removed) and unknown flags fail with usage and exit 1, no R
  for (args in list(c("launcher", "--port", "1234"), c("launcher", "--port=1234"),
                    c("launcher", "--bogus"))) {
    res <- run_rave(fx, args, env = c(RAVE_RSCRIPT = rscript))
    expect_identical(res$status, 1L, info = paste(args, collapse = " "))
    expect_match(res$output, "Usage:", fixed = TRUE, info = paste(args, collapse = " "))
  }
  # --profile is refused
  personal <- file.path(fx$tmp, "custom.dcf")
  writeLines("paths/library: /tmp", personal)
  res <- run_rave(fx, c("--profile", personal, "launcher"), env = c(RAVE_RSCRIPT = rscript))
  expect_identical(res$status, 1L)
  expect_match(res$output, "rave launcher does not take --profile", fixed = TRUE)
  # sudo is refused before any R check
  res <- run_rave(fx, "launcher", env = c(RAVE_RSCRIPT = rscript, SUDO_USER = "someone"))
  expect_identical(res$status, 1L)
  expect_match(res$output, "doesn't run under sudo", fixed = TRUE)
  expect_length(fake_rscript_calls(rscript), 0)
  # Missing bundled Python fails with a clear message after the R-minor probe.
  # (On Windows the launcher runs with the Python that runs `rave` itself.)
  skip_if(test_on_windows(), "Windows' launcher needs no Python for RAVE")
  res <- run_rave(fx, "launcher", env = c(RAVE_RSCRIPT = rscript))
  expect_identical(res$status, 1L)
  expect_match(res$output, "Python for RAVE isn't installed", fixed = TRUE)
  expect_length(fake_rscript_calls(rscript), 1)
})

test_that("rave launcher pins the bundle paths, passes flags and strips redirecting env vars", {
  fx <- new_fake_root()
  environment <- fake_root_python(fx)
  # On Windows the launcher runs with RAVE's small Python, which runs `rave`
  python <- if (test_on_windows()) test_python() else fake_python_program(true_path(environment))
  rscript <- fake_rscript(fx)
  last_call <- function() {
    calls <- fake_rscript_calls(rscript)
    calls[[length(calls)]]
  }

  res <- run_rave(fx, c("launcher", "--no-browser", "--exit-on-restart"), env = c(
    RAVE_RSCRIPT = rscript,
    RAVE_CLI = "/other/rave",
    RAVE_PKG_PROFILE = "/other/profile.dcf",
    RAVE_PROFILE_PATH = "/other/user.dcf",
    RAVE_PROFILE_STRICT = "true",
    R_LIBS_USER = "/other/rlib",
    R_LIBS_SITE = "/other/rsite",
    DJANGO_SETTINGS_MODULE = "other.settings",
    R_RPYMAT_CONDA_EXE = "/other/conda",
    R_RPYMAT_CONDA_PREFIX = "/other/prefix",
    RETICULATE_PYTHON = "/other/python",
    RAVE_LAUNCHER2_RECORD = "/other/launcher.dcf",
    RAVE_LAUNCHER2_OWNER_PID = "99999",
    RAVE_LAUNCHER2_BUILD = "0.0.0"
  ))
  expect_identical(res$status, 0L, info = res$output)
  expect_length(fake_rscript_calls(rscript), 2L)
  args_text <- paste(last_call(), collapse = "\n")
  expect_match(args_text, "--vanilla", fixed = TRUE)
  expect_match(args_text, paste0("# rave-pkg-launcher:", fx$build_id), fixed = TRUE)
  expect_match(args_text, "ravemanager:::pkg_start_launcher(", fixed = TRUE)
  expect_match(args_text, "launch_browser = FALSE", fixed = TRUE)
  expect_match(args_text, "restart = FALSE", fixed = TRUE)
  expect_match(args_text, sprintf('python = "%s"', python), fixed = TRUE)
  expect_match(args_text, 'caddy = ""', fixed = TRUE)

  seen_env <- fake_rscript_envs(rscript)[[2]]
  expect_identical(env_value(seen_env, "RAVE_PKG_PROFILE"), true_path(fx$profile))
  for (var in c("RAVE_CLI", "RAVE_PROFILE_PATH", "RAVE_PROFILE_STRICT", "R_LIBS_USER",
                "R_LIBS_SITE", "DJANGO_SETTINGS_MODULE", "R_RPYMAT_CONDA_EXE",
                "R_RPYMAT_CONDA_PREFIX", "RETICULATE_PYTHON", "RAVE_LAUNCHER2_RECORD",
                "RAVE_LAUNCHER2_OWNER_PID", "RAVE_LAUNCHER2_BUILD")) {
    expect_identical(env_value(seen_env, var), "<unset>", info = var)
  }

  # With bundled Caddy present and no flags, launch_browser/restart are TRUE and Caddy is passed
  # (on Windows never: it has no HTTPS yet)
  caddy <- file.path(fx$root, "ExternBin", "caddy", "caddy")
  dir.create(dirname(caddy), recursive = TRUE)
  writeLines(c("#!/bin/bash", "exit 0"), caddy)
  Sys.chmod(caddy, "0755")
  res2 <- run_rave(fx, "launcher", env = c(RAVE_RSCRIPT = rscript))
  expect_identical(res2$status, 0L, info = res2$output)
  args_text2 <- paste(last_call(), collapse = "\n")
  expect_match(args_text2, "launch_browser = TRUE", fixed = TRUE)
  expect_match(args_text2, "restart = TRUE", fixed = TRUE)
  passed <- if (test_on_windows()) "" else file.path(true_path(fx$root), "ExternBin", "caddy", "caddy")
  expect_match(args_text2, sprintf('caddy = "%s"', passed), fixed = TRUE)
})

test_that("--log writes header, output and footer to a file whose path has spaces", {
  fx <- new_fake_root()
  log <- file.path(fx$tmp, "a b", "x.log")
  res <- run_rave(fx, c("--log", log, "--version"))
  expect_identical(res$status, 0L, info = res$output)
  # Everything went to the file
  expect_identical(res$output, "")
  lines <- readLines(log)
  expect_identical(lines[[1]], "# command: rave --version")
  expect_identical(lines[[2]], "# profile: installer")
  expect_identical(lines[[3]], paste0("# account: ", Sys.info()[["user"]]))
  expect_identical(lines[[4]], paste0("# build: ", fx$build_id))
  expect_match(lines[[5]], "^# pid: [0-9]+$")
  # The wrapper's own pid
  expect_identical(as.integer(sub("^# pid: ", "", lines[[5]])), res$pid)
  expect_match(lines[[6]], paste0("^# started: ", iso_pattern, "$"))
  expect_match(lines[[7]], paste0("RAVE installer build ", fx$build_id), fixed = TRUE)
  n <- length(lines)
  expect_match(lines[[n]], paste0("^# finished ", iso_pattern, ", exit status 0, [0-9]+ s$"))
  expect_true(n > 8)
})

test_that("--log keeps the command's exit status, and names a profile given with --profile", {
  fx <- new_fake_root()
  log <- file.path(fx$tmp, "run.log")
  res <- run_rave(fx, c("--log", log, "install"))
  expect_identical(res$status, 1L)
  lines <- readLines(log)
  expect_identical(lines[[1]], "# command: rave install")
  expect_match(lines[[length(lines)]], "^# finished .*, exit status 1, [0-9]+ s$")
  # The usage the command printed on standard error is in the file
  expect_true(any(grepl("^Usage:", lines)))

  log <- file.path(fx$tmp, "profile.log")
  res <- run_rave(fx, c("--log", log, "--profile", fx$profile, "--version"))
  expect_identical(res$status, 0L, info = res$output)
  lines <- readLines(log)
  expect_identical(lines[[1]], paste("# command: rave --profile", fx$profile, "--version"))
  expect_identical(lines[[2]], paste("# profile:", fx$profile))
})

test_that("--log appends to an existing file", {
  fx <- new_fake_root()
  log <- file.path(fx$tmp, "append.log")
  writeLines("an earlier line", log)
  for (i in 1:2) {
    res <- run_rave(fx, c("--log", log, "--version"))
    expect_identical(res$status, 0L, info = res$output)
  }
  lines <- readLines(log)
  expect_identical(lines[[1]], "an earlier line")
  expect_identical(sum(lines == "# command: rave --version"), 2L)
  expect_identical(sum(grepl("^# finished ", lines)), 2L)
})

test_that("--log needs a file, and start under --log is started as the logged process with no footer", {
  fx <- new_fake_root()
  res <- run_rave(fx, "--log")
  expect_identical(res$status, 1L)
  expect_match(res$output, "rave: --log needs a file after it.", fixed = TRUE)

  rscript <- fake_rscript(fx, output = "output of R")
  log <- file.path(fx$tmp, "start.log")
  res <- run_rave(fx, c("--log", log, "start", "--no-browser"), env = c(RAVE_RSCRIPT = rscript))
  expect_identical(res$status, 0L, info = res$output)
  expect_identical(res$output, "")
  lines <- readLines(log)
  expect_identical(lines[[1]], "# command: rave start --no-browser")
  expect_match(lines[[6]], "^# started: ")
  # R's output follows the header; the process is R's, so nothing can follow it
  expect_identical(lines[-(1:6)], "output of R")
  expect_identical(as.integer(sub("^# pid: ", "", lines[[5]])), res$pid)
  # R got the arguments without --log
  calls <- fake_rscript_calls(rscript)
  expect_identical(calls[[2]][-(1:2)], c("start", "--no-browser"))
})

test_that("rave session new prints a session id as its last line", {
  fx <- new_fake_root()
  id <- "session-261214-153102-EST-AB12"
  rscript <- fake_rscript(fx, output = id)
  res <- run_rave(fx, c("session", "new"), env = c(RAVE_RSCRIPT = rscript))
  expect_identical(res$status, 0L, info = res$output)
  expect_identical(tail(strsplit(res$output, "\n", fixed = TRUE)[[1]], 1), id)
  calls <- fake_rscript_calls(rscript)
  expect_length(calls, 2)
  lines <- strsplit(calls[[2]][[2]], "\n", fixed = TRUE)[[1]]
  expect_identical(lines[[1]], libpaths_line(fx))
  # The profile is applied: ravedash needs the session root it sets
  expect_true(any(grepl("ravemanager::use_profile", lines, fixed = TRUE)))
  expect_true(any(grepl("ravedash::new_session()", lines, fixed = TRUE)))
  expect_match(lines[[length(lines)]], "session_id", fixed = TRUE)

  res <- run_rave(fx, c("session", "new"), env = c(RAVE_RSCRIPT = rscript, SUDO_USER = "someone"))
  expect_identical(res$status, 1L)
  expect_match(res$output, message_sudo("rave session new"), fixed = TRUE)
})

test_that("rave session new also writes the id to the file RAVE_SESSION_ID_FILE names, and prints the same", {
  fx <- new_fake_root()
  id <- "session-261215-101011-TST-REAL"
  # A ~/.Rprofile that replaces ravedash::new_session(): real R runs the
  # script's code, and no session is made
  writeLines(c(
    "setHook(packageEvent('ravedash', 'onLoad'), function(...) {",
    "  ns <- asNamespace('ravedash')",
    "  unlockBinding('new_session', ns)",
    sprintf("  assign('new_session', function(...) list(session_id = '%s'), envir = ns)", id),
    "})"
  ), file.path(fx$r_home, ".Rprofile"))
  without <- run_rave(fx, c("session", "new"), split = TRUE)
  expect_identical(without$status, 0L, info = without$output)
  id_file <- file.path(fx$tmp, "the session id")
  with <- run_rave(fx, c("session", "new"), env = c(RAVE_SESSION_ID_FILE = id_file), split = TRUE)
  expect_identical(with$status, 0L, info = with$output)
  expect_identical(readLines(id_file), id)
  # Standard output does not change: the id is its last line
  expect_identical(with$stdout, without$stdout)
  lines <- strsplit(with$stdout, "\n", fixed = TRUE)[[1]]
  expect_identical(lines[[length(lines)]], id)
})

test_that("rave session stop rejects an invalid id", {
  fx <- new_fake_root()
  rscript <- fake_rscript(fx)
  env <- c(RAVE_RSCRIPT = rscript)
  for (bad in c("session-1", "../x", "session-261214-153102-EST-ab12", "x")) {
    res <- run_rave(fx, c("session", "stop", bad), env = env)
    expect_identical(res$status, 1L, info = bad)
    expect_match(res$output, sprintf("`%s` is not a session id", bad), fixed = TRUE)
  }
  res <- run_rave(fx, c("session", "stop"), env = env)
  expect_identical(res$status, 1L)
  expect_match(res$output, "Usage:", fixed = TRUE)
  # Nothing ran R but the probes
  for (call in fake_rscript_calls(rscript)) {
    expect_true("--vanilla" %in% call)
  }
})

# A session folder as the launcher leaves it: Session-<id>/server.dcf
write_fake_server_dcf <- function(fx, id, fields) {
  folder <- file.path(fx$logs, paste0("Session-", sub("^session-", "", id)))
  dir.create(folder, recursive = TRUE, showWarnings = FALSE)
  write.dcf(
    matrix(unname(fields), nrow = 1, dimnames = list(NULL, names(fields))),
    file.path(folder, "server.dcf")
  )
  file.path(folder, "server.dcf")
}

# A stand-in for a session that has a Session-<id>/server.dcf. Such a session
# is always started as `rave start --session <id>` (bin/rave's start_rave), so
# its R holds the marker in its code and the session id among its arguments,
# and rave session list and stop count a recorded pid only when its process
# holds both (session_status(), R/cli-sessions.R). Of build `build_id`, by
# default the fake root's. It leads a process group of its own, so stopping
# its group can't reach the test's own processes, and it is stopped with its
# group when the calling test ends.
start_fake_recorded_session <- function(fx, id, build_id = fx$build_id, env = parent.frame()) {
  marker <- paste0("rave-pkg-start:", build_id)
  code <- paste(paste("#", marker), "Sys.sleep(300)", sep = "\n")
  keep_until_test_ends(
    start_own_rscript(c("--vanilla", "-e", code, "start", "--session", id)), c(marker, paste("--session", id)), env
  )
}

test_that("rave session stop and --all stop this build's sessions and record it in server.dcf", {
  fx <- new_fake_root()
  id1 <- "session-261214-153102-EST-AB12"
  id2 <- "session-261214-153200-EST-CD34"
  id3 <- "session-261214-153300-EST-EF56"
  pid1 <- start_fake_recorded_session(fx, id1)
  pid2 <- start_fake_recorded_session(fx, id2)
  other <- write_fake_server_dcf(fx, id3, c(Status = "running", Pid = "1", Port = "8788"))
  dcf1 <- write_fake_server_dcf(fx, id1, c(Status = "running", Pid = pid1, Port = "8788"))
  dcf2 <- write_fake_server_dcf(fx, id2, c(Status = "running", Pid = pid2, Port = "8789"))

  res <- run_rave(fx, c("session", "stop", id1))
  expect_identical(res$status, 0L, info = res$output)
  expect_match(res$output, paste("Stopped", id1), fixed = TRUE)
  expect_false(script_process_alive(pid1))
  expect_true(script_process_alive(pid2))
  record <- read.dcf(dcf1)
  expect_identical(unname(record[1, "Status"]), "stopped")
  expect_match(unname(record[1, "Stopped"]), paste0("^", iso_pattern, "$"))
  expect_true("ExitStatus" %in% colnames(record))
  expect_identical(unname(record[1, "Port"]), "8788")
  expect_identical(unname(read.dcf(dcf2)[1, "Status"]), "running")

  # A session that is not running is told so, and its record is left alone
  res <- run_rave(fx, c("session", "stop", id1))
  expect_identical(res$status, 0L, info = res$output)
  expect_match(res$output, paste(id1, "is not running"), fixed = TRUE)

  # The pid of a session whose process is not this build's RAVE is never signalled
  res <- run_rave(fx, c("session", "stop", id3))
  expect_identical(res$status, 0L, info = res$output)
  expect_match(res$output, paste(id3, "is not running"), fixed = TRUE)

  res <- run_rave(fx, c("session", "stop", "--all"))
  expect_identical(res$status, 0L, info = res$output)
  expect_match(res$output, paste("Stopped", id2), fixed = TRUE)
  expect_false(script_process_alive(pid2))
  expect_identical(unname(read.dcf(dcf2)[1, "Status"]), "stopped")
  expect_identical(unname(read.dcf(other)[1, "Status"]), "running")

  res <- run_rave(fx, c("session", "stop", "--all"))
  expect_identical(res$status, 0L, info = res$output)
  expect_match(res$output, "No running sessions.", fixed = TRUE)

  res <- run_rave(fx, c("session", "stop", "session-261214-153999-EST-ZZ99"))
  expect_identical(res$status, 1L)
  expect_match(res$output, "no session", fixed = TRUE)
})

test_that("rave session list prints id, status and port of the profile's sessions", {
  fx <- new_fake_root()
  root <- file.path(fx$runtime, "sessions")
  id1 <- "session-261214-153102-EST-AB12"
  id2 <- "session-261214-153200-EST-CD34"
  dir.create(file.path(root, id1), recursive = TRUE)
  dir.create(file.path(root, id2), recursive = TRUE)
  pid <- start_fake_recorded_session(fx, id2)
  # A port nothing listens on: a listener there would make the second running
  port <- as.character(free_port())
  write_fake_server_dcf(fx, id1, c(Status = "running", Pid = "1", Port = "8788"))
  write_fake_server_dcf(fx, id2, c(Status = "running", Pid = pid, Port = port))

  res <- run_rave(fx, c("session", "list"), split = TRUE)
  expect_identical(res$status, 0L, info = res$output)
  # Newest first; the process of the second is alive, but nothing answers on
  # its port. The first's pid lacks the marker, so its port is never tried.
  expect_identical(strsplit(res$stdout, "\n", fixed = TRUE)[[1]], c(
    paste(id2, "starting", port, sep = "\t"),
    paste(id1, "stopped", "8788", sep = "\t")
  ))
  # Reading the sessions applies no profile: no runtime folder is made
  res <- run_rave(fx, c("session", "list", "--profile", file.path(fx$tmp, "nothing.dcf")))
  expect_identical(res$status, 1L)
  expect_match(res$output, "no profile file", fixed = TRUE)
})

test_that("rave session list and stop take an id whose zone is a signed offset such as -03", {
  fx <- new_fake_root()
  root <- file.path(fx$runtime, "sessions")
  # %Z gives "-03" in a zone without letters (America/Sao_Paulo)
  id <- "session-261215-063751--03-AB12"
  dir.create(file.path(root, id), recursive = TRUE)
  dcf <- write_fake_server_dcf(fx, id, c(Status = "running", Pid = "1", Port = "8788"))

  res <- run_rave(fx, c("session", "list"), split = TRUE)
  expect_identical(res$status, 0L, info = res$output)
  expect_identical(strsplit(res$stdout, "\n", fixed = TRUE)[[1]],
                   paste(id, "stopped", "8788", sep = "\t"))

  pid <- start_fake_recorded_session(fx, id)
  write_fake_server_dcf(fx, id, c(Status = "running", Pid = pid, Port = "8788"))
  res <- run_rave(fx, c("session", "stop", id))
  expect_identical(res$status, 0L, info = res$output)
  expect_match(res$output, paste("Stopped", id), fixed = TRUE)
  expect_identical(unname(read.dcf(dcf)[1, "Status"]), "stopped")
  expect_false(script_process_alive(pid))
})

test_that("rave session list and stop read no ~/.Rprofile, so one that prints or fails changes nothing", {
  fx <- new_fake_root()
  root <- file.path(fx$runtime, "sessions")
  id <- "session-261214-153102-EST-AB12"
  dir.create(file.path(root, id), recursive = TRUE)
  dcf <- write_fake_server_dcf(fx, id, c(Status = "running", Pid = "1", Port = "8788"))
  profiles <- c(prints = 'cat("RPROFILE ON STDOUT\\n")', fails = 'stop("RPROFILE FAILS")')
  for (kind in names(profiles)) {
    writeLines(profiles[[kind]], file.path(fx$r_home, ".Rprofile"))
    res <- run_rave(fx, c("session", "list"), split = TRUE)
    expect_identical(res$status, 0L, info = paste(kind, res$output))
    expect_identical(res$stdout, paste0(paste(id, "stopped", "8788", sep = "\t"), "\n"), info = kind)
    expect_false(grepl("RPROFILE", res$output, fixed = TRUE), info = kind)

    pid <- start_fake_recorded_session(fx, id)
    write_fake_server_dcf(fx, id, c(Status = "running", Pid = pid, Port = "8788"))
    res <- run_rave(fx, c("session", "stop", id), split = TRUE)
    expect_identical(res$status, 0L, info = paste(kind, res$output))
    expect_identical(res$stdout, paste0("Stopped ", id, "\n"), info = kind)
    expect_false(grepl("RPROFILE", res$output, fixed = TRUE), info = kind)
    expect_identical(unname(read.dcf(dcf)[1, "Status"]), "stopped", info = kind)
    write_fake_server_dcf(fx, id, c(Status = "running", Pid = "1", Port = "8788"))
  }
})

test_that("install and update code carry the change marker", {
  fx <- new_fake_root()
  rscript <- fake_rscript(fx)
  env <- c(RAVE_RSCRIPT = rscript)
  marker <- paste0("# rave-pkg-change:", fx$build_id)

  res <- run_rave(fx, c("install", "r-foo"), env = env)
  expect_identical(res$status, 0L, info = res$output)
  expect_true(marker %in% strsplit(content_call(rscript)[[2]], "\n", fixed = TRUE)[[1]])
  # The targets probe is no change
  calls <- fake_rscript_calls(rscript)
  expect_false(marker %in% strsplit(calls[[2]][[2]], "\n", fixed = TRUE)[[1]])

  res <- run_rave(fx, "update", env = env)
  expect_identical(res$status, 0L, info = res$output)
  calls <- fake_rscript_calls(rscript)
  # Both of update's R processes (ravemanager first, then update_rave())
  update_calls <- calls[vapply(calls, function(call) {
    any(grepl("available.packages|update_rave", call))
  }, TRUE)]
  expect_length(update_calls, 2)
  for (call in update_calls) {
    expect_true(marker %in% strsplit(call[[2]], "\n", fixed = TRUE)[[1]])
  }
})

test_that("install records UPDATED and additions after success", {
  fx <- new_fake_root()
  rscript <- fake_rscript(fx)
  env <- c(RAVE_RSCRIPT = rscript)
  res <- run_rave(fx, c("install", "r-foo", "r-bar"), env = env)
  expect_identical(res$status, 0L, info = res$output)
  expect_match(res$output, message_done, fixed = TRUE)

  calls <- fake_rscript_calls(rscript)
  expect_length(calls, 4)
  code <- calls[[4]][[2]]
  lines <- strsplit(code, "\n", fixed = TRUE)[[1]]
  expect_identical(lines[[1]], libpaths_line(fx))
  expect_true(any(grepl(sprintf(
    'ravemanager:::write_updated_record("%s", "rave install r-foo r-bar")', true_path(fx$build)
  ), lines, fixed = TRUE)))
  expect_true(any(grepl(sprintf(
    'ravemanager:::record_additions("%s", c("r-foo", "r-bar"), "%s")',
    file.path(true_path(dirname(fx$additions)), basename(fx$additions)), fx$build_id
  ), lines, fixed = TRUE)))

  # The code itself works: run it in R
  res <- withr::with_envvar(c(home_vars(fx$home), R_LIBS = fx$lib), system2(
    file.path(R.home("bin"), "Rscript"), c("-e", shQuote(code)), stdout = TRUE, stderr = TRUE
  ))
  expect_null(attr(res, "status"), info = paste(res, collapse = "\n"))
  updated <- read.dcf(file.path(fx$build, "UPDATED"))
  expect_identical(unname(updated[1, "BuildId"]), fx$build_id)
  expect_identical(unname(updated[1, "Change"]), "rave install r-foo r-bar")
  additions <- read.dcf(fx$additions)
  expect_identical(sort(additions[, "Package"]), c("r-bar", "r-foo"))
  expect_identical(unique(additions[, "Build"]), fx$build_id)

  # update records the change, and no additions (its last R process is for
  # the snippets; the one before records)
  res <- run_rave(fx, "update", env = env)
  expect_identical(res$status, 0L, info = res$output)
  calls <- fake_rscript_calls(rscript)
  code <- calls[[length(calls) - 1L]][[2]]
  expect_true(grepl('write_updated_record("', code, fixed = TRUE))
  expect_true(grepl('"rave update")', code, fixed = TRUE))
  expect_false(grepl("record_additions", code, fixed = TRUE))
})

test_that("a record that cannot be written is a warning, not a failure", {
  fx <- new_fake_root()
  rscript <- fake_rscript(fx)
  res <- run_rave(fx, c("install", "r-foo"), env = c(
    RAVE_RSCRIPT = rscript, FAKE_RSCRIPT_FAIL = "write_updated_record"
  ))
  expect_identical(res$status, 0L, info = res$output)
  expect_match(res$output, message_done, fixed = TRUE)
  expect_match(res$output, "could not be recorded", fixed = TRUE)
  expect_false(file.exists(file.path(fx$build, "UPDATED")))

  # Nothing is recorded when the install itself fails
  res <- run_rave(fx, c("install", "r-foo"), env = c(
    RAVE_RSCRIPT = rscript, FAKE_RSCRIPT_FAIL = "add_r_package"
  ))
  expect_identical(res$status, 1L)
  expect_false(grepl("could not be recorded", res$output, fixed = TRUE))
})

# ---- a profile's own library and Python environment ----------------------------

# A library of the account's own for a profile: links to the build library's
# packages, so it has ravemanager and rave, as a profile's library must
own_library <- function(fx, name = "my library") {
  own <- file.path(fx$tmp, name)
  dir.create(own)
  for (pkg in c("ravemanager", "rave", "docopt")) {
    link_to_folder(true_path(file.path(fx$lib, pkg)), file.path(own, pkg))
  }
  true_path(own)
}

test_that("install puts R packages into the profile's own library, for any account, and records nothing", {
  fx <- new_fake_root(writable = FALSE)
  env <- stand_in_content_functions(fx)
  own <- own_library(fx)
  personal <- personal_profile(fx, c("paths/library" = own))
  res <- run_rave(fx, c("install", "r-a", "r-b", "--profile", personal), env = env)
  expect_identical(res$status, 0L, info = res$output)
  expect_identical(recorded_calls(env), c('add_r_package("a")', 'add_r_package("b")'))
  expect_identical(recorded_libs(env), c(own, own))
  expect_match(res$output, message_own_done, fixed = TRUE)
  expect_false(grepl(message_done, res$output, fixed = TRUE))
  expect_false(grepl("needs an administrator", res$output, fixed = TRUE))
  expect_false(file.exists(file.path(fx$build, "UPDATED")))
  expect_identical(additions_of(fx), character())

  # The installer's profile still needs an administrator
  res <- run_rave(fx, c("install", "r-a"), env = env)
  expect_identical(res$status, 1L, info = res$output)
  expect_match(res$output, message_admin(fx, "rave install r-a"), fixed = TRUE)
})

test_that("install and update of a profile's own library write there, and restart, refresh and record nothing", {
  fx <- new_fake_root()
  rscript <- fake_rscript(fx)
  own <- file.path(fx$tmp, "my library")
  dir.create(own)
  own <- true_path(own)
  env <- c(RAVE_RSCRIPT = rscript, FAKE_RSCRIPT_LIBRARY = own)
  copy <- file.path(fx$rlib, "ravemanager")
  dir.create(copy)
  writeLines("2026.01.0", file.path(copy, "RAVE-INSTALLER"))

  res <- run_rave(fx, c("install", "r-foo"), env = env)
  expect_identical(res$status, 0L, info = res$output)
  expect_identical(res$output, message_own_done)
  code <- content_call(rscript)[[2]]
  expect_match(code, sprintf('add_r_package(name, lib = "%s")', own), fixed = TRUE)

  res <- run_rave(fx, "update", env = env)
  expect_identical(res$status, 0L, info = res$output)
  expect_identical(res$output, message_own_done)
  calls <- fake_rscript_calls(rscript)
  update <- calls[vapply(calls, function(call) any(grepl("available.packages|update_rave", call)), TRUE)]
  expect_length(update, 2L)
  expect_match(update[[1]][[2]], sprintf("repos = repo, lib = \"%s\"", own), fixed = TRUE)
  expect_match(update[[2]][[2]], sprintf('update_rave(lib_path = "%s", python = FALSE)', own), fixed = TRUE)

  # Nothing recorded, and R's copy of ravemanager stays as it was
  expect_false(any(vapply(calls, function(call) any(grepl("write_updated_record", call, fixed = TRUE)), TRUE)))
  expect_identical(list.files(copy), "RAVE-INSTALLER")
  expect_identical(readLines(file.path(copy, "RAVE-INSTALLER")), "2026.01.0")
})

test_that("a profile's own library or Python environment needs an account that can write to it", {
  fx <- new_fake_root(writable = FALSE)
  rscript <- fake_rscript(fx)
  own <- file.path(fx$tmp, "my library")
  python <- file.path(fx$tmp, "my python")
  dir.create(own)
  dir.create(python)
  own <- true_path(own)
  python <- true_path(python)
  env <- c(RAVE_RSCRIPT = rscript, FAKE_RSCRIPT_LIBRARY = own, FAKE_RSCRIPT_PYTHON = python)

  # Writable: no administrator needed, even for Python
  res <- run_rave(fx, c("install", "r-a", "py-b", "pip-c"), env = env)
  expect_identical(res$status, 0L, info = res$output)
  expect_identical(res$output, message_own_done)

  lock_folder(own)
  lock_folder(python)
  seen <- length(fake_rscript_calls(rscript))
  for (args in list(c("install", "r-foo"), "update")) {
    res <- run_rave(fx, args, env = env)
    label <- paste(args, collapse = " ")
    expect_identical(res$status, 1L, info = res$output)
    expect_match(res$output, sprintf(
      "This account cannot write to the profile's R library, %s. Use a profile whose R library is your own, or ask whoever owns it to run: rave %s",
      own, label
    ), fixed = TRUE, label = label)
    expect_false(grepl("needs an administrator", res$output, fixed = TRUE), label = label)
  }
  res <- run_rave(fx, c("install", "py-fftw"), env = env)
  expect_identical(res$status, 1L, info = res$output)
  expect_match(res$output, sprintf("This account cannot write to the profile's Python environment, %s.", python), fixed = TRUE)
  # Only the two probes of each command ran
  expect_length(fake_rscript_calls(rscript), seen + 6L)

  # R packages for the build's library need an administrator, whatever the
  # Python environment is
  res <- run_rave(fx, c("install", "r-a", "py-b"), env = c(RAVE_RSCRIPT = rscript, FAKE_RSCRIPT_PYTHON = python))
  expect_identical(res$status, 1L, info = res$output)
  expect_match(res$output, message_admin(fx, "rave install r-a py-b"), fixed = TRUE)
})

test_that("a profile's own library: only this account's RAVE refuses install and update", {
  fx <- new_fake_root()
  rscript <- fake_rscript(fx)
  own <- file.path(fx$tmp, "my library")
  dir.create(own)
  env <- c(RAVE_RSCRIPT = rscript, FAKE_RSCRIPT_LIBRARY = true_path(own))
  stop_elsewhere <- start_fake_rave_elsewhere(fx)

  res <- run_rave(fx, c("install", "r-foo"), env = env)
  expect_identical(res$status, 0L, info = res$output)
  res <- run_rave(fx, "update", env = env)
  expect_identical(res$status, 0L, info = res$output)
  # The build's library: every account's RAVE counts
  res <- run_rave(fx, c("install", "r-foo"), env = c(RAVE_RSCRIPT = rscript))
  expect_identical(res$status, 1L, info = res$output)
  expect_match(res$output, message_running(99998, "install r-foo"), fixed = TRUE)

  stop_elsewhere()
  pid <- start_fake_rave(fx)
  for (args in list(c("install", "r-foo"), "update")) {
    label <- paste(args, collapse = " ")
    res <- run_rave(fx, args, env = env)
    expect_identical(res$status, 1L, info = res$output)
    expect_match(res$output, message_running(pid, label), fixed = TRUE)
    # --stop-running asks R to stop this account's RAVEs only. The stand-in
    # Rscript stops nothing, so the RAVE still runs afterwards
    seen <- length(fake_rscript_calls(rscript))
    res <- run_rave(fx, c(args, "--stop-running"), env = env)
    expect_identical(res$status, 1L, info = res$output)
    expect_match(res$output, message_not_stopped(pid, paste(label, "--stop-running")), fixed = TRUE)
    asked <- stop_calls(rscript, seen)
    expect_length(asked, 1L)
    expect_true(any(grepl(
      sprintf('stop_build_sessions("%s", everyone = FALSE)', fx$build_id), asked[[1]], fixed = TRUE
    )), label = label)
    # --ignore-running goes on, which Windows never does
    if (test_on_windows()) next
    res <- run_rave(fx, c(args, "--ignore-running"), env = env)
    expect_identical(res$status, 0L, info = res$output)
    expect_identical(res$output, message_own_done, label = label)
  }
})

test_that("a profile given with --profile that has problems stops install and update before anything changes", {
  fx <- new_fake_root()
  broken <- personal_profile(fx, drop = "paths/library", name = "broken.dcf")
  before <- library_listing(fx)
  for (args in list(c("install", "r-praise"), "update")) {
    res <- run_rave(fx, c(args, "--profile", broken))
    label <- paste(args, collapse = " ")
    expect_identical(res$status, 1L, info = res$output)
    expect_match(res$output, paste("The profile given with --profile has problems:", broken), fixed = TRUE)
    expect_match(res$output, sprintf("rave %s: RAVE's profile could not be read.", args[[1]]), fixed = TRUE)
    expect_false(grepl("needs an administrator|Loaded profile from|internet", res$output), label = label)
  }
  expect_identical(library_listing(fx), before)
  expect_false(file.exists(file.path(fx$build, "UPDATED")))
})

test_that("rave session stop stops a live session known only from server-info.log, even when its port is closed", {
  fx <- new_fake_root()
  root <- file.path(fx$runtime, "sessions")
  ids <- c("session-261214-153102-EST-AB12", "session-261214-153200-EST-CD34")
  pids <- c(start_fake_rave(fx, own_group = TRUE), start_fake_rave(fx, own_group = TRUE))
  for (i in 1:2) {
    logs <- file.path(root, ids[[i]], "logs")
    dir.create(logs, recursive = TRUE)
    # a port nothing listens on, so the session does not answer
    writeLines(c(paste0("pid: ", pids[[i]]), "port: 9", "url: http://127.0.0.1:9"),
               file.path(logs, "server-info.log"))
  }

  res <- run_rave(fx, c("session", "stop", ids[[1]]))
  expect_identical(res$status, 0L, info = res$output)
  expect_match(res$output, paste("Stopped", ids[[1]]), fixed = TRUE)
  expect_false(grepl("is not running", res$output, fixed = TRUE))
  expect_false(script_process_alive(pids[[1]]))
  expect_true(script_process_alive(pids[[2]]))

  res <- run_rave(fx, c("session", "stop", "--all"))
  expect_identical(res$status, 0L, info = res$output)
  expect_match(res$output, paste("Stopped", ids[[2]]), fixed = TRUE)
  expect_false(script_process_alive(pids[[2]]))
})

# ---- install and update while RAVE runs: --stop-running, --ignore-running -------

test_that("--ignore-running: install and update go on while a RAVE of this build runs", {
  skip_if(test_on_windows(), "Windows refuses it")
  fx <- new_fake_root()
  rscript <- fake_rscript(fx)
  pid <- start_fake_rave(fx)
  for (args in list(c("update", "--ignore-running"), c("install", "r-praise", "--ignore-running"),
                    c("install", "--ignore-running", "r-praise", "r-foo"))) {
    label <- paste(args, collapse = " ")
    res <- run_rave(fx, args, env = c(RAVE_RSCRIPT = rscript))
    expect_identical(res$status, 0L, info = res$output, label = label)
    expect_match(res$output, message_done, fixed = TRUE, label = label)
    expect_false(grepl("RAVE is running", res$output, fixed = TRUE), label = label)
  }
  # Nothing was stopped, and R was not asked to
  expect_true(script_process_alive(pid))
  expect_length(stop_calls(rscript), 0L)
  # The option is no package: R never sees it, and the records name the
  # packages alone
  said <- unlist(fake_rscript_calls(rscript))
  expect_false(any(grepl("ignore-running", said, fixed = TRUE)))
  expect_true(any(grepl('"rave install r-praise r-foo")', said, fixed = TRUE)))
  expect_true(any(grepl('c("r-praise", "r-foo")', said, fixed = TRUE)))
  expect_true(any(grepl('"rave update")', said, fixed = TRUE)))
})

test_that("--stop-running stops the RAVEs of this build, then the command goes on", {
  fx <- new_fake_root()
  env <- stand_in_content_functions(fx)
  pids <- c(start_fake_rave(fx, own_group = TRUE), start_fake_rave(fx, own_group = TRUE))

  res <- run_rave(fx, c("install", "r-a", "--stop-running"), env = env)
  expect_identical(res$status, 0L, info = res$output)
  for (pid in pids) {
    expect_match(res$output, sprintf("Stopped RAVE (process %d)", pid), fixed = TRUE)
  }
  expect_match(res$output, message_done, fixed = TRUE)
  expect_false(any(vapply(pids, script_process_alive, NA)))
  expect_identical(recorded_calls(env), 'add_r_package("a")')
  expect_identical(updated_change(fx), "rave install r-a")
  expect_identical(additions_of(fx), "r-a")

  # With no RAVE running, the option changes nothing
  res <- run_rave(fx, c("install", "--stop-running", "r-b"), env = env)
  expect_identical(res$status, 0L, info = res$output)
  expect_false(grepl("Stopped RAVE", res$output, fixed = TRUE))
  expect_identical(recorded_calls(env), c('add_r_package("a")', 'add_r_package("b")'))
})

test_that("a RAVE that --stop-running cannot stop fails the command, unless --ignore-running is given too", {
  fx <- new_fake_root()
  # The stand-in Rscript stops nothing, as for a RAVE in another account
  rscript <- fake_rscript(fx)
  env <- c(RAVE_RSCRIPT = rscript)
  pid <- start_fake_rave(fx)

  for (args in list(c("update", "--stop-running"), c("install", "r-foo", "--stop-running"))) {
    label <- paste(args, collapse = " ")
    seen <- length(fake_rscript_calls(rscript))
    res <- run_rave(fx, args, env = env)
    expect_identical(res$status, 1L, info = res$output, label = label)
    expect_match(res$output, message_not_stopped(pid, label), fixed = TRUE, label = label)
    # R was asked once, for every account's RAVEs, in an R that reads no
    # ~/.Rprofile; then nothing more ran
    asked <- stop_calls(rscript, seen)
    expect_length(asked, 1L)
    expect_true("--no-init-file" %in% asked[[1]], label = label)
    expect_true(any(grepl(
      sprintf('stop_build_sessions("%s", everyone = TRUE)', fx$build_id), asked[[1]], fixed = TRUE
    )), label = label)
    expect_length(fake_rscript_calls(rscript), seen + 3L)
  }
  expect_true(script_process_alive(pid))
  expect_false(file.exists(file.path(fx$build, "UPDATED")))

  # Both options: what can be stopped is stopped, and the rest is ignored
  # (Windows refuses the second one)
  if (test_on_windows()) return(invisible())
  for (args in list(c("update", "--stop-running", "--ignore-running"),
                    c("install", "--ignore-running", "r-foo", "--stop-running"))) {
    label <- paste(args, collapse = " ")
    seen <- length(fake_rscript_calls(rscript))
    res <- run_rave(fx, args, env = env)
    expect_identical(res$status, 0L, info = res$output, label = label)
    expect_match(res$output, message_done, fixed = TRUE, label = label)
    expect_length(stop_calls(rscript, seen), 1L)
  }
})

test_that("--ignore-running is refused on Windows, and --stop-running is not", {
  if (!test_on_windows()) skip_if_not_bash("only bash asks uname which system it runs on")
  fx <- new_fake_root()
  rscript <- fake_rscript(fx)
  env <- c(RAVE_RSCRIPT = rscript)
  if (!test_on_windows()) {
    writeLines(c("#!/bin/sh", "echo MINGW64_NT-10.0-19045"), file.path(fx$stub_bin, "uname"))
    Sys.chmod(file.path(fx$stub_bin, "uname"), "0755", use_umask = FALSE)
  }
  refusal <- paste(
    "--ignore-running is not available on Windows: a package that a running RAVE has loaded cannot be",
    "replaced there. Use --stop-running."
  )

  # Refused whether or not a RAVE runs, before anything changes
  for (args in list(c("update", "--ignore-running"), c("install", "r-foo", "--ignore-running"),
                    c("update", "--stop-running", "--ignore-running"))) {
    label <- paste(args, collapse = " ")
    res <- run_rave(fx, args, env = env)
    expect_identical(res$status, 1L, info = res$output, label = label)
    expect_match(res$output, refusal, fixed = TRUE, label = label)
  }
  said <- unlist(fake_rscript_calls(rscript))
  expect_false(any(grepl("update_rave|add_r_package|stop_build_sessions", said)))
  res <- run_rave(fx, c("update", "--stop-running"), env = env)
  expect_identical(res$status, 0L, info = res$output)
  expect_match(res$output, message_done, fixed = TRUE)
})

test_that("update takes only --stop-running and --ignore-running, and the usage names them", {
  fx <- new_fake_root()
  rscript <- fake_rscript(fx)
  for (args in list(c("update", "now"), c("update", "--stop"), c("update", "--stop-running", "r-foo"))) {
    res <- run_rave(fx, args, env = c(RAVE_RSCRIPT = rscript))
    expect_identical(res$status, 1L, info = paste(args, collapse = " "))
    expect_match(res$output, "Usage:", fixed = TRUE, info = paste(args, collapse = " "))
  }
  # install without a package name: the options alone are not enough
  res <- run_rave(fx, c("install", "--stop-running"), env = c(RAVE_RSCRIPT = rscript))
  expect_identical(res$status, 1L, info = res$output)
  expect_match(res$output, "Usage:", fixed = TRUE)
  expect_length(fake_rscript_calls(rscript), 0L)

  res <- run_rave(fx, "--help")
  expect_identical(res$status, 0L)
  offered <- if (test_on_windows()) "[--stop-running]" else "[--stop-running] [--ignore-running]"
  expect_match(res$output, paste0("rave update|install ", offered, "\n"), fixed = TRUE)
})

# A build id other than the fake root's, for a session an older build started
script_other_build_id <- function() {
  sprintf("2026.11.%d77", Sys.getpid())
}

test_that("rave session stop --all also stops a session of another build of this root that has no record, and no other root's", {
  fx <- new_fake_root()
  # pkg_session_pids() knows the installation's sessions by `"<root>/` in the
  # library line `rave start` begins with (libpaths_line(), which the tests
  # above pin to the script's), as start_fake_pkg_session() writes it
  expect_true(startsWith(libpaths_line(fx), paste0('.libPaths(c("', true_path(fx$root), "/")))
  # As if an older build's `rave start` ran in Terminal: no Session-* record
  unrecorded <- start_fake_pkg_session(fx, script_other_build_id())
  # The same marker under another root is another installation's
  elsewhere <- start_fake_pkg_session(fx, script_other_build_id(), root = file.path(true_path(fx$tmp), "other rave"))

  res <- run_rave(fx, c("session", "stop", "--all"), split = TRUE)
  expect_identical(res$status, 0L, info = res$output)
  expect_identical(res$stdout, sprintf("Stopped RAVE (process %d)\n", unrecorded))
  expect_false(script_process_alive(unrecorded))
  expect_true(script_process_alive(elsewhere))

  res <- run_rave(fx, c("session", "stop", "--all"), split = TRUE)
  expect_identical(res$status, 0L, info = res$output)
  expect_identical(res$stdout, "No running sessions.\n")
  expect_true(script_process_alive(elsewhere))
})

test_that("rave session list and stop <id> take a session of another build as running", {
  fx <- new_fake_root()
  id <- "session-261214-153102-EST-AB12"
  dir.create(file.path(fx$runtime, "sessions", id), recursive = TRUE)
  pid <- start_fake_recorded_session(fx, id, script_other_build_id())
  # A port nothing listens on: the session is still starting
  port <- as.character(free_port())
  dcf <- write_fake_server_dcf(fx, id, c(Status = "running", Pid = pid, Port = port))

  res <- run_rave(fx, c("session", "list"), split = TRUE)
  expect_identical(res$status, 0L, info = res$output)
  expect_identical(res$stdout, paste0(paste(id, "starting", port, sep = "\t"), "\n"))

  res <- run_rave(fx, c("session", "stop", id), split = TRUE)
  expect_identical(res$status, 0L, info = res$output)
  expect_identical(res$stdout, paste0("Stopped ", id, "\n"))
  expect_false(script_process_alive(pid))
  record <- read.dcf(dcf)
  expect_identical(unname(record[1, "Status"]), "stopped")
  expect_match(unname(record[1, "Stopped"]), paste0("^", iso_pattern, "$"))
})

test_that("rave session list and stop give R no session marker, so their own R never looks like a session", {
  fx <- new_fake_root()
  rscript <- fake_rscript(fx)
  env <- c(RAVE_RSCRIPT = rscript)
  for (args in list(c("session", "list"), c("session", "stop", "--all"),
                    c("session", "stop", "session-261214-153102-EST-AB12"))) {
    res <- run_rave(fx, args, env = env)
    expect_identical(res$status, 0L, info = paste(c(args, res$output), collapse = " "))
  }
  calls <- Filter(function(call) !("--vanilla" %in% call), fake_rscript_calls(rscript))
  expect_length(calls, 3L)
  for (call in calls) {
    expect_false(any(grepl("rave-pkg-start", call, fixed = TRUE)), info = paste(call, collapse = " | "))
    expect_identical(call[[1]], "--no-init-file")
    # The code begins with the build's library line, which puts the root on
    # the command line
    expect_identical(strsplit(call[[3]], "\n", fixed = TRUE)[[1]][[1]], libpaths_line(fx))
  }
  expect_identical(calls[[1]][-(1:3)], "session-list")
  # stop: the id or --all, then the root with its links resolved
  expect_identical(calls[[2]][-(1:3)], c("session-stop", "--all", true_path(fx$root)))
  expect_identical(calls[[3]][-(1:3)], c("session-stop", "session-261214-153102-EST-AB12", true_path(fx$root)))
  # Nothing in the script's session commands names the session marker
  if (tested_rave() != "bash") return(invisible())
  script <- readLines(fx$script)
  first <- grep("^session_command\\(\\) \\{$", script)
  last <- first + grep("^\\}$", script[first:length(script)])[[1]] - 1L
  expect_length(first, 1L)
  expect_false(any(grepl("rave-pkg-start", script[first:last], fixed = TRUE)))
})

# ---- The new commands: bin/rave hands them to ravemanager:::cli_command() ----

# The R calls a command made besides the probe of R's minor: the arguments
# from the first one on
cli_calls <- function(rscript) {
  calls <- fake_rscript_calls(rscript)
  calls[!vapply(calls, function(call) "--vanilla" %in% call, TRUE)]
}

test_that("new commands run cli_command() with --no-init-file, the root and the script", {
  fx <- new_fake_root()
  rscript <- fake_rscript(fx)
  res <- run_rave(fx, c("job", "list", "--json"), env = c(RAVE_RSCRIPT = rscript))
  expect_identical(res$status, 0L, info = res$output)
  calls <- cli_calls(rscript)
  expect_length(calls, 1L)
  call <- calls[[1]]
  expect_identical(call[[1]], "--no-init-file")
  expect_identical(call[[2]], "-e")
  expect_match(call[[3]], "ravemanager:::cli_command(", fixed = TRUE)
  # The session marker never reaches R's command line
  expect_false(grepl("rave-pkg-start:", call[[3]], fixed = TRUE))
  expect_identical(
    call[-(1:3)],
    c("cli", true_path(fx$root), true_path(fx$script), "job", "list", "--json")
  )
})

test_that("--profile reaches cli_command() as --profile=<absolute path>, last", {
  fx <- new_fake_root()
  rscript <- fake_rscript(fx)
  personal <- personal_profile(fx)
  env <- c(RAVE_RSCRIPT = rscript)
  for (args in list(
    c("--profile", personal, "job", "list", "--json"),
    c("job", "list", paste0("--profile=", personal), "--json")
  )) {
    res <- run_rave(fx, args, env = env)
    expect_identical(res$status, 0L, info = res$output)
    call <- cli_calls(rscript)
    call <- call[[length(call)]]
    given <- call[-(1:6)]
    expect_identical(given[1:3], c("job", "list", "--json"))
    expect_length(given, 4L)
    # An absolute path, the file's (/var is a link to /private/var)
    expect_match(given[[4]], if (test_on_windows()) "^--profile=[A-Z]:/" else "^--profile=/")
    expect_identical(true_path(sub("^--profile=", "", given[[4]])), true_path(personal))
  }
})

test_that("a word bin/rave does not know goes to cli_command()", {
  fx <- new_fake_root()
  rscript <- fake_rscript(fx)
  env <- c(RAVE_RSCRIPT = rscript)
  for (args in list(c("frobnicate"), c("template", "frob"), c("session", "frob", "x"),
                    c("subject", "frob"), c("snippets", "frob"))) {
    res <- run_rave(fx, args, env = env)
    expect_identical(res$status, 0L, info = paste(args, collapse = " "))
    call <- cli_calls(rscript)
    call <- call[[length(call)]]
    expect_identical(call[-(1:6)], args)
  }
  # No word keeps today's usage and status 1, without R
  before <- length(fake_rscript_calls(rscript))
  for (args in list("template", "snippets", "subject", "session")) {
    res <- run_rave(fx, args, env = env)
    expect_identical(res$status, 1L, info = args)
    expect_match(res$output, "Usage:", fixed = TRUE)
  }
  expect_length(fake_rscript_calls(rscript), before)
})

test_that("rave host user list reaches cli_command()", {
  fx <- new_fake_root()
  rscript <- fake_rscript(fx)
  res <- run_rave(fx, c("host", "user", "list"), env = c(RAVE_RSCRIPT = rscript))
  expect_identical(res$status, 0L, info = res$output)
  call <- cli_calls(rscript)[[1]]
  expect_identical(call[-(1:3)], c("cli", true_path(fx$root), true_path(fx$script), "host", "user", "list"))
})

test_that("rave session list runs session_list_command(); with --all it goes to cli_command()", {
  fx <- new_fake_root()
  rscript <- fake_rscript(fx)
  env <- c(RAVE_RSCRIPT = rscript)
  res <- run_rave(fx, c("session", "list"), env = env)
  expect_identical(res$status, 0L, info = res$output)
  call <- cli_calls(rscript)[[1]]
  expect_match(call[[3]], "session_list_command()", fixed = TRUE)
  expect_identical(call[-(1:3)], "session-list")
  res <- run_rave(fx, c("session", "list", "--all"), env = env)
  expect_identical(res$status, 0L, info = res$output)
  call <- cli_calls(rscript)[[2]]
  expect_match(call[[3]], "ravemanager:::cli_command(", fixed = TRUE)
  expect_identical(call[-(1:6)], c("session", "list", "--all"))
})

test_that("rave job --help prints the usage and starts no R", {
  fx <- new_fake_root()
  rscript <- fake_rscript(fx)
  for (args in list(c("job", "--help"), c("job", "start", "-h"), c("profile", "list", "--help"))) {
    res <- run_rave(fx, args, env = c(RAVE_RSCRIPT = rscript))
    expect_identical(res$status, 0L, info = paste(args, collapse = " "))
    expect_match(res$output, "Usage:", fixed = TRUE)
  }
  expect_length(fake_rscript_calls(rscript), 0L)
})

test_that("rave profile vanilla --dry-run finds a RAVE in the account's own R library, and writes nothing", {
  skip_if(test_on_windows(), "Windows looks for the data folders of that RAVE")
  fx <- new_fake_root()
  # A RAVE installed without the installer: rave and ravemanager in the
  # account's own R library
  own <- file.path(fx$tmp, "own library")
  for (pkg in c("rave", "ravemanager")) {
    dir.create(file.path(own, pkg), recursive = TRUE)
    writeLines(c(paste("Package:", pkg), "Version: 0.0.1"), file.path(own, pkg, "DESCRIPTION"))
  }
  res <- run_rave(fx, c("profile", "vanilla", "--dry-run"), env = c(R_LIBS_USER = own))
  expect_identical(res$status, 0L, info = res$output)
  expect_match(res$output, paste("Found RAVE in the R library", true_path(own)), fixed = TRUE)
  target <- file.path(gsub("/+", "/", fx$home), "Library", "Application Support", "RAVE", "profiles", "local.dcf")
  expect_match(res$output, paste("Would save", target), fixed = TRUE)
  expect_match(res$output, paste0("  paths/library: ", true_path(own)), fixed = TRUE)
  # The installer's own library is not taken for the account's
  expect_false(grepl(paste("Found RAVE in the R library", true_path(fx$lib)), res$output, fixed = TRUE))
  expect_false(dir.exists(file.path(fx$home, "Library", "Application Support", "RAVE")))

  # Without a RAVE of the account's own in sight, the installer's library
  # alone is no vanilla RAVE... unless R's own library has one, which a test
  # cannot rule out: only the status and the words are checked
  res <- run_rave(fx, c("profile", "vanilla", "--dry-run"))
  expect_true(res$status %in% c(0L, 1L), info = res$output)
  expect_false(grepl(paste("Found RAVE in the R library", true_path(fx$lib)), res$output, fixed = TRUE))
})

test_that("rave profile vanilla --dry-run finds the data folders of the account's own RAVE on Windows, and writes nothing", {
  skip_if_not_windows()
  fx <- new_fake_root()
  # A RAVE installed without the installer, whose settings name its data folders
  folders <- file.path(true_path(fx$tmp), "own rave_data", c("data_dir", "raw_dir", "bids_dir"))
  settings <- file.path(fx$home, "AppData", "Roaming", "R", "config", "R", "raveio", "settings.yaml")
  dir.create(dirname(settings), recursive = TRUE)
  writeLines(paste0(c("data_dir", "raw_data_dir", "bids_data_dir"), ": ", folders), settings)

  # Folders that are not there are no data
  res <- run_rave(fx, c("profile", "vanilla", "--dry-run"))
  expect_identical(res$status, 1L, info = res$output)
  expect_identical(output_lines(res), c(
    "No data of a RAVE installed without the RAVE installer was found for this account. Folders looked at:",
    paste0("  ", folders), "Nothing was written or copied."
  ))

  for (folder in folders) dir.create(folder, recursive = TRUE)
  res <- run_rave(fx, c("profile", "vanilla", "--dry-run"))
  expect_identical(res$status, 0L, info = res$output)
  # The data folders only: R's library stays RAVE's own
  expect_identical(output_lines(res)[1:5], c(
    "Found the data of a RAVE installed without the RAVE installer",
    paste("Would save", file.path(true_path(fx$profiles), "user.dcf")),
    paste0("  paths/", c("data", "raw", "bids"), ": ", folders)
  ))
  expect_false(grepl("paths/library", res$output, fixed = TRUE))
  expect_identical(list.files(fx$profiles), "default.dcf")
})

# ---- rave job log, which starts no R ------------------------------------------

# A job's folder in fx's scratch home, <logs>/Jobs/<job>/, with a job.dcf of
# Job, Type and `fields`; returns the folder
rave_job_folder <- function(fx, job, fields = list()) {
  dir <- file.path(fx$logs, "Jobs", job)
  dir.create(dir, recursive = TRUE, showWarnings = FALSE)
  record <- as.data.frame(c(list(Job = job, Type = "install"), fields), check.names = FALSE,
                          stringsAsFactors = FALSE)
  write.dcf(record, file.path(dir, "job.dcf"), width = 10000)
  dir
}

test_that("rave job log prints the start log, then the log, without R", {
  fx <- new_fake_root()
  rscript <- fake_rscript(fx)
  env <- c(RAVE_RSCRIPT = rscript)
  job <- "job-261216-143005-AB12"
  dir <- file.path(fx$logs, "Jobs", job)
  start_log <- file.path(dir, "start.log")
  log <- file.path(dir, "output.log")
  rave_job_folder(fx, job, list(StartLog = start_log, Log = log))
  writeLines("Waiting for job-261216-143000-ZZ99 to end.", start_log)
  writeLines(c("# command: rave --profile=/p.dcf install r-foo", "ran install r-foo",
               "# finished 2026-12-16T14:30:07-05:00, exit status 0, 1 s"), log)
  both <- paste0(paste(c(readLines(start_log), readLines(log)), collapse = "\n"), "\n")
  res <- run_rave(fx, c("job", "log", job), env = env, split = TRUE)
  expect_identical(res[c("status", "stdout", "stderr")], list(status = 0L, stdout = both, stderr = ""))
  # The runner's own output (Jobs/<job>/runner.log) comes first when there is
  # any: a runner that failed before it could record why says it there
  runner_log <- file.path(dir, "runner.log")
  file.create(runner_log)
  res <- run_rave(fx, c("job", "log", job), env = env, split = TRUE)
  expect_identical(res[c("status", "stdout", "stderr")], list(status = 0L, stdout = both, stderr = ""))
  writeLines(c("Error in loadNamespace(x) : there is no package called 'processx'", "Execution halted"), runner_log)
  res <- run_rave(fx, c("job", "log", job), env = env, split = TRUE)
  expect_identical(res[c("status", "stdout", "stderr")], list(
    status = 0L, stdout = paste0(paste(c(readLines(runner_log), readLines(start_log), readLines(log)),
                                       collapse = "\n"), "\n"),
    stderr = ""
  ))
  unlink(runner_log)

  # A start log that is not there: the log alone
  unlink(start_log)
  res <- run_rave(fx, c("job", "log", job), env = env, split = TRUE)
  expect_identical(res[c("status", "stdout")],
                   list(status = 0L, stdout = paste0(paste(readLines(log), collapse = "\n"), "\n")))
  # A job whose command has not begun: its start log alone
  queued <- "job-261216-143006-CD34"
  queued_dir <- rave_job_folder(fx, queued, list(StartLog = file.path(fx$logs, "Jobs", queued, "start.log")))
  writeLines(paste("Waiting for", job, "to end."), file.path(queued_dir, "start.log"))
  res <- run_rave(fx, c("job", "log", queued), env = env, split = TRUE)
  expect_identical(res[c("status", "stdout")], list(status = 0L, stdout = paste0("Waiting for ", job, " to end.\n")))
  res <- run_rave(fx, c("job", "log", "--help"), env = env)
  expect_identical(res$status, 0L)
  expect_match(res$output, "Usage:", fixed = TRUE)
  expect_length(fake_rscript_calls(rscript), 0L)

  # Every other word of `rave job` goes to cli_command()
  res <- run_rave(fx, c("job", "show", job), env = env)
  expect_identical(res$status, 0L, info = res$output)
  calls <- cli_calls(rscript)
  expect_length(calls, 1L)
  expect_identical(calls[[1]][-(1:3)], c("cli", true_path(fx$root), true_path(fx$script), "job", "show", job))
})

test_that("rave job log waits while a job's record is being replaced on Windows", {
  skip_if_not_windows()
  fx <- new_fake_root()
  job <- "job-261216-143005-AB12"
  log <- file.path(fx$logs, "Jobs", job, "output.log")
  rave_job_folder(fx, job, list(Log = log))
  writeLines("ran install r-foo", log)
  process <- hold_alone(file.path(dirname(log), "job.dcf"), 0.8)
  on.exit(process$kill(), add = TRUE)
  res <- run_rave(fx, c("job", "log", job), env = c(RAVE_RSCRIPT = fake_rscript(fx)))
  expect_identical(res[c("status", "output")], list(status = 0L, output = "ran install r-foo"))
})

test_that("rave job log refuses a bad id and an unknown job", {
  fx <- new_fake_root()
  rscript <- fake_rscript(fx)
  env <- c(RAVE_RSCRIPT = rscript)
  job <- "job-261216-143005-AB12"
  for (case in list(
    list(c("job", "log", "nope"), "rave job log: `nope` is not a job id."),
    list(c("job", "log", "job-261216-143005-ab12"), "rave job log: `job-261216-143005-ab12` is not a job id."),
    list(c("job", "log", paste0("../", job)), sprintf("rave job log: `../%s` is not a job id.", job)),
    list(c("job", "log", job), paste("rave job log: no job", job)),
    list(c("job", "log", "--follow", job), paste("rave job log: no job", job)),
    list(c("job", "log", "--tail", job), "rave: unknown option --tail for job log.")
  )) {
    res <- run_rave(fx, case[[1]], env = env, split = TRUE)
    expect_identical(res[c("status", "stdout", "stderr")], list(status = 1L, stdout = "", stderr = paste0(case[[2]], "\n")),
                     info = paste(case[[1]], collapse = " "))
  }
  # A job whose command has not begun has no log to follow yet: its start log,
  # then why
  dir <- rave_job_folder(fx, job, list(StartLog = file.path(fx$logs, "Jobs", job, "start.log")))
  writeLines("Waiting for job-261216-143000-ZZ99 to end.", file.path(dir, "start.log"))
  res <- run_rave(fx, c("job", "log", job, "--follow"), env = env, split = TRUE)
  expect_identical(res[c("status", "stdout", "stderr")], list(
    status = 1L, stdout = "Waiting for job-261216-143000-ZZ99 to end.\n",
    stderr = paste0("rave job log: ", job, " has no log yet.\n")
  ))
  # No id, or two: the usage
  for (args in list(c("job", "log"), c("job", "log", job, job))) {
    res <- run_rave(fx, args, env = env, split = TRUE)
    expect_identical(res$status, 1L, info = paste(args, collapse = " "))
    expect_match(res$stderr, "Usage:", fixed = TRUE)
  }
  expect_length(fake_rscript_calls(rscript), 0L)
})

test_that("rave job log --follow prints the log and keeps following", {
  fx <- new_fake_root()
  rscript <- fake_rscript(fx)
  job <- "job-261216-143005-AB12"
  dir <- file.path(fx$logs, "Jobs", job)
  start_log <- file.path(dir, "start.log")
  log <- file.path(dir, "output.log")
  rave_job_folder(fx, job, list(StartLog = start_log, Log = log))
  writeLines("Waiting for job-261216-143000-ZZ99 to end.", start_log)
  writeLines(c("# command: rave --profile=/p.dcf install r-foo", "ran install r-foo"), log)
  writeLines("runner output", file.path(dir, "runner.log"))
  # A line the command adds while it is followed; the writer ends before the
  # test does (it marks its end in `done`)
  done <- file.path(fx$home, "writer-done")
  writer <- paste("import sys, time; time.sleep(1); open(sys.argv[1], 'a').write('still running\\n');",
                  "open(sys.argv[2], 'w')")
  system2(test_python(), c("-c", shQuote(writer), shQuote(log), shQuote(done)), wait = FALSE)
  res <- run_rave(fx, c("job", "log", job, "--follow"), env = c(RAVE_RSCRIPT = rscript), timeout = 6)
  deadline <- Sys.time() + 5
  while (!file.exists(done) && Sys.time() < deadline) {
    Sys.sleep(0.1)
  }
  expect_true(file.exists(done))
  # It follows until it is stopped, here by the timeout
  expect_identical(res$status, 124L)
  expect_identical(strsplit(res$output, "\n", fixed = TRUE)[[1]], c(
    "runner output", "Waiting for job-261216-143000-ZZ99 to end.", "# command: rave --profile=/p.dcf install r-foo",
    "ran install r-foo", "still running"
  ))
  expect_length(fake_rscript_calls(rscript), 0L)
  # The script's tail ended with it
  if (!test_on_windows()) {
    commands <- system2("/bin/ps", c("-axww", "-o", "command="), stdout = TRUE)
    expect_false(any(grepl(log, commands, fixed = TRUE)))
  }
})

test_that("rave job log --follow does not keep a job from being deleted, and ends then", {
  skip_if(tested_rave() == "bash", "the script's tail goes on")
  fx <- new_fake_root()
  job <- "job-261216-143005-AB12"
  dir <- file.path(fx$logs, "Jobs", job)
  log <- file.path(dir, "output.log")
  rave_job_folder(fx, job, list(Log = log))
  writeLines("ran install r-foo", log)
  # As `rave job delete` does it: tried again when Windows refuses
  delete <- c("import os, shutil, sys, time", "time.sleep(1.5)", "for _ in range(50):",
              "    shutil.rmtree(sys.argv[1], ignore_errors=True)", "    if not os.path.exists(sys.argv[1]): break",
              "    time.sleep(0.1)")
  processx::process$new(test_python(), python_words(delete, dir)[-1], cleanup = FALSE, windows_hide_window = TRUE)
  res <- run_rave(fx, c("job", "log", job, "--follow"), env = c(RAVE_RSCRIPT = fake_rscript(fx)), timeout = 20)
  expect_identical(res[c("status", "output")], list(status = 0L, output = "ran install r-foo"))
  expect_false(dir.exists(dir))
})

# ---- The front in Python: what only it needs -----------------------------------

# What the front's own code prints: `code` runs with its modules to import
front_says <- function(code) {
  front <- file.path(fake_root_state$installer, "..", "cli")
  code <- c("import sys", "sys.path.insert(0, sys.argv[1])", "sys.stdout.reconfigure(encoding='utf-8', newline='\\n')", code)
  file <- tempfile(fileext = ".py")
  on.exit(unlink(file))
  writeLines(code, file)
  system2(test_python(), c("-B", shQuote(file), shQuote(front)), stdout = TRUE)
}

test_that("the front's usage differs on Windows only in what Windows has not", {
  macos <- front_says(c("from rave_cli.messages import usage", "print(usage(windows=False), end='')"))
  # The soft-retired bash script is compared only when it is tested
  if (tested_rave() == "bash") {
    script <- readLines(file.path(fake_root_state$installer, "retired", "rave"))
    first <- grep("^usage\\(\\) \\{$", script)
    last <- first + grep("^EOF$", script[first:length(script)])[[1]] - 1L
    expect_identical(script[first + 1L], "  cat <<'EOF'")
    expect_identical(macos, script[(first + 2L):(last - 1L)])
  }

  windows <- front_says(c("from rave_cli.messages import usage", "print(usage(windows=True), end='')"))
  # A command's line begins after two spaces, and what it does follows after more
  commands <- function(lines) sub("  .*$", "", sub("^  ", "", grep("^  rave ", lines, value = TRUE)))
  expect_identical(setdiff(commands(macos), commands(windows)),
                   "rave update|install [--stop-running] [--ignore-running]")
  expect_identical(setdiff(commands(windows), commands(macos)), "rave update|install [--stop-running]")
  expect_false(any(grepl("Mac|every account|ignore-running|local.dcf", windows)))
  expect_lte(max(nchar(windows)), 80L)
})

test_that("the front knows a session's and a job's id as ravemanager does", {
  # From the checkout's code: session_id_pattern and job_id_pattern
  pattern <- function(file, name) {
    for (expr in parse(file.path(fake_root_state$installer, "..", "..", "R", file), keep.source = FALSE)) {
      if (is.call(expr) && identical(expr[[1]], as.name("<-")) && identical(expr[[2]], as.name(name))) {
        return(eval(expr[[3]], baseenv()))
      }
    }
  }
  session <- pattern("cli-sessions.R", "session_id_pattern")
  job <- pattern("cli-jobs.R", "job_id_pattern")
  expect_match(session, "^\\^session-")
  expect_match(job, "^\\^job-")
  # The soft-retired bash script is compared only when it is tested
  if (tested_rave() == "bash") {
    script <- readLines(file.path(fake_root_state$installer, "retired", "rave"))
    expect_true(sprintf("SESSION_ID_PATTERN='%s'", session) %in% script)
    expect_true(sprintf("JOB_ID_PATTERN='%s'", job) %in% script)
  }
  # The front matches the whole word, so its patterns need no ^ and $
  front <- front_says("from rave_cli.sessions import SESSION_ID, JOB_ID; print(SESSION_ID); print(JOB_ID)")
  expect_identical(paste0("^", front, "$"), c(session, job))
})

test_that("words reach R unchanged: other languages, quotes, and what a shell would take for its own", {
  fx <- new_fake_root()
  rscript <- fake_rscript(fx)
  words <- c("\u00e9t\u00e9 \u65e5\u672c", "say \"hi\"", "back\\slash\\", "a \\\"b\\\" c\\", "%PATH%", "$HOME", "x & y | z > w ^ v",
             "'single'", "", "two\nlines", "*", "end ")
  res <- run_rave(fx, c("comment", "edit", words), env = c(RAVE_RSCRIPT = rscript))
  expect_identical(res$status, 0L, info = res$output)
  given <- cli_calls(rscript)[[1]][-(1:6)]
  Encoding(given) <- "UTF-8"
  expect_identical(given, c("comment", "edit", words))
})

test_that("run gives a batch file (npm.cmd, conda.bat) its arguments unchanged on Windows", {
  skip_if_not_windows()
  fx <- new_fake_root()
  shown <- file.path(fx$tmp, "shown.txt")
  # As npm.cmd does: it passes all its arguments on to a program
  writeLines(c(
    "@echo off",
    sprintf("\"%s\" -c \"import sys; open(sys.argv[1], 'w', encoding='utf-8').write('|'.join(sys.argv[2:]))\" \"%s\" %%*",
            path_entry(test_python()), path_entry(shown)),
    "exit /b 5"
  ), file.path(fx$root, "bin", "show words.cmd"))
  words <- c("plain", "two words", "say \"hi\"", "100%", "%PATH%", "x&y", "a|b", "c>d", "e^f", "(g)", "!h!", "back\\", "caf\u00e9")
  # Its folder is one of the profile's, so its name is enough, without .cmd
  res <- run_rave(fx, c("run", "show words", words))
  expect_identical(res$status, 5L, info = res$output)
  expect_identical(strsplit(read_text(shown), "|", fixed = TRUE)[[1]], unlist(strsplit(words, "|", fixed = TRUE)))
})

# A stand-in for Rscript on Windows that starts a program and writes both
# process ids to `pids`. For `rave start` and `rave run` it then waits, as RAVE
# does; for `rave job start` it ends and leaves the program running.
rscript_that_starts <- function(fx, pids) {
  path <- file.path(fx$tmp, "starting-rscript.py")
  writeLines(c(
    "import os, subprocess, sys, time",
    "if '--vanilla' in sys.argv:",
    sprintf("    print('%s'); sys.exit()", fx$r_minor),
    "child = subprocess.Popen([sys.executable, '-c', 'import time; time.sleep(120)'],",
    "                         stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)",
    sprintf("with open(r'%s.new', 'w') as file: print(os.getpid(), child.pid, file=file)", pids),
    sprintf("os.replace(r'%s.new', r'%s')", pids, pids),
    "if 'job' not in sys.argv: time.sleep(120)"
  ), path)
  path
}

# Waits until `done()` is TRUE, for up to 20 seconds; returns whether it is
wait_until <- function(done) {
  deadline <- Sys.time() + 20
  while (!done() && Sys.time() < deadline) Sys.sleep(0.1)
  done()
}

test_that("killing `rave start` on Windows ends R and what R started; a job goes on after `rave job start`", {
  skip_if_not_windows()
  fx <- new_fake_root()
  pids <- file.path(fx$tmp, "pids.txt")
  rscript <- rscript_that_starts(fx, pids)
  started <- function() as.integer(strsplit(readLines(pids), " ")[[1]])
  withr::defer(if (file.exists(pids)) for (pid in started()) if (script_process_alive(pid)) tools::pskill(pid))

  # As Task Manager's End task does
  vars <- c(home_vars(fx$home), RAVE_RSCRIPT = rscript, SystemRoot = Sys.getenv("SystemRoot"))
  front <- processx::process$new(test_python(), c(fx$script, "start"), env = vars, windows_hide_window = TRUE)
  expect_true(wait_until(function() file.exists(pids)))
  both <- started()
  expect_true(all(vapply(both, script_process_alive, NA)))
  front$kill()
  expect_true(wait_until(function() !any(vapply(both, script_process_alive, NA))))

  unlink(pids)
  res <- run_rave(fx, c("job", "start", "update"), env = c(RAVE_RSCRIPT = rscript))
  expect_identical(res$status, 0L, info = res$output)
  both <- started()
  expect_true(script_process_alive(both[[2]]))
  expect_false(script_process_alive(both[[1]]))
})
