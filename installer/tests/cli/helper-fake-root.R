# Helpers for the tests of the `rave` command (test-rave.R), which test-scripts.R
# of macos/ uses too: a temporary folder laid out like an installation
# (/Applications/rave, on Linux /opt/rave with the account's folders in ~/.local,
# or on Windows %LOCALAPPDATA%\\Programs\\RAVE with the account's folders), and a
# way to run the `rave` in it.
#
# The `rave` tested is the front in Python (installer/cli), which the
# installers of all three systems ship: on macOS and Linux as the pkg and the
# RAVE .deb install it (the launcher file installer/macos/payload/bin/rave, which
# runs it with <root>/ExternBin/conda/bin/python, here a link to the tests'
# Python), on Windows as rave-script.py. On macOS, RAVE_TEST_COMMAND=bash tests the
# soft-retired bash script, installer/macos/retired/rave, instead: by hand only,
# with no promise that it passes.
#
# testthat sources every helper-*.R in this folder before the tests of any file
# here, so this file only defines functions (and sources the builds' helpers.R
# and the common tests' helper-cli.R). Nothing is installed or written until a
# test calls new_fake_root().
#
# Everything a test makes lives under tempdir(): the fake root has a space in
# its path ("apps rave"), and every run of `rave` gets a scratch home folder,
# temporary folder and RAVE_RLIB, a proxy that reaches nothing, and no
# TEST_INSTALLATION. Nothing here reads or writes the account's real home,
# ~/rave_data, /Applications, /usr/local, /opt, R's own library or
# /tmp/tmp-rave-cache-*. The fake library links to the packages of this R's
# libraries, which only are read.
#
# The tests need Python 3 (RAVE_TEST_PYTHON, or on PATH): the stand-ins are
# written in it.

fake_root_state <- new.env(parent = emptyenv())

# The proxy of every run of `rave`, so that nothing is ever downloaded: a port
# where nothing listens. On Windows a try at such a port fails only after 2
# seconds, and pak makes dozens; a program that closes every connection at once
# stands in there, for as long as the tests run.
fake_root_dead_proxy <- function() {
  if (!test_on_windows()) {
    return("http://127.0.0.1:9")
  }
  if (is.null(fake_root_state$proxy)) {
    fake_root_state$proxy <- processx::process$new(test_python(), c("-c", paste(
      "import socket", "server = socket.create_server(('127.0.0.1', 0), backlog=128)",
      "print(server.getsockname()[1], flush=True)", "while True: server.accept()[0].close()", sep = "\n"
    )), stdout = "|", windows_hide_window = TRUE)
    fake_root_state$proxy$poll_io(20000)
    fake_root_state$port <- fake_root_state$proxy$read_output_lines()[[1]]
  }
  paste0("http://127.0.0.1:", fake_root_state$port)
}

# installer/macos, found from the tests folder (installer/tests/cli or
# installer/tests/macos, where testthat runs the tests) or from the repository
# root
fake_root_installer_dir <- function() {
  here <- tryCatch(testthat::test_path(), error = function(e) ".")
  candidates <- c(file.path(here, "..", "..", "macos"), file.path("installer", "macos"))
  for (candidate in candidates) {
    if (file.exists(file.path(candidate, "R", "helpers.R")) &&
        file.exists(file.path(candidate, "build.sh"))) {
      return(normalizePath(candidate))
    }
  }
  stop("Cannot find installer/macos; run the tests from the repository root or their own folder")
}

fake_root_state$installer <- fake_root_installer_dir()
# write_build() and write_installer_profile()
source(file.path(fake_root_state$installer, "..", "common", "R", "helpers.R"), local = FALSE)
# test_on_windows(), home_vars(), test_python(), true_path(), lock_folder(), ...
source(file.path(fake_root_state$installer, "..", "tests", "common", "helper-cli.R"), local = FALSE)

# Whether the tests run on Linux, which .Platform does not tell from macOS
fake_root_linux <- function() {
  identical(Sys.info()[["sysname"]], "Linux")
}

# Which `rave` the tests run: "python", or on macOS "bash" when
# RAVE_TEST_COMMAND is "bash"
tested_rave <- function() {
  if (!test_on_windows() && identical(Sys.getenv("RAVE_TEST_COMMAND"), "bash")) "bash" else "python"
}

# Skips a test of what only the bash script can show
skip_if_not_bash <- function(why) {
  testthat::skip_if_not(tested_rave() == "bash", why)
}

# The running R as "<major>.<minor>", for example "4.6"
fake_root_r_minor <- function() {
  minor <- strsplit(R.version$minor, ".", fixed = TRUE)[[1]][[1]]
  sprintf("%s.%s", R.version$major, minor)
}

# The first 8 hex characters of the MD5 of a user name, as ravemanager's
# user_md5() computes them (with base R only)
fake_root_user_md5 <- function(user) {
  path <- tempfile("rave-user-")
  on.exit(unlink(path), add = TRUE)
  writeBin(charToRaw(user), path)
  substr(unname(tools::md5sum(path)), 1, 8)
}

# A build id per fake root, so `pgrep -f rave-pkg-start:<BuildId>` only ever
# finds the processes of one test
fake_root_next_build_id <- function() {
  count <- if (is.null(fake_root_state$count)) 0L else fake_root_state$count
  fake_root_state$count <- count + 1L
  sprintf("2026.12.%d%02d", Sys.getpid(), fake_root_state$count)
}

# What every fake library is made of, worked out once per test run:
# ravemanager built from this checkout and installed into a temporary library,
# and every other package of this R's libraries other than R's own, as
# find.package() finds it (the first library that has it). RAVE_TEST_RAVEMANAGER
# may name a ravemanager that was built this way before. Skips when rave or
# docopt is missing, because then `rave` has nothing to start.
fake_root_sources <- function() {
  # NOTE: OS-specific
  testthat::skip_if_not(
    test_on_windows() || Sys.info()[["sysname"]] %in% c("Darwin", "Linux"),
    "the rave command is for macOS, Linux and Windows"
  )
  for (pkg in c("rave", "docopt")) {
    if (!length(find.package(pkg, quiet = TRUE))) {
      testthat::skip(sprintf(
        "%s is not installed in this R, so the fake RAVE library cannot have it", pkg
      ))
    }
  }

  if (is.null(fake_root_state$ravemanager)) {
    built <- Sys.getenv("RAVE_TEST_RAVEMANAGER")
    built <- if (nzchar(built)) normalizePath(built, mustWork = TRUE) else build_ravemanager()
    links <- character()
    r_library <- normalizePath(.Library, mustWork = FALSE)
    for (from in setdiff(normalizePath(.libPaths(), mustWork = FALSE), r_library)) {
      for (pkg in list.files(from)) {
        # ravemanager comes from this checkout. praise is what the tests ask
        # `rave install` for: without a link to it, nothing could ever replace
        # a link into a real library.
        if (pkg %in% c(names(links), "ravemanager", "praise") ||
            !file.exists(file.path(from, pkg, "DESCRIPTION"))) {
          next
        }
        links[[pkg]] <- file.path(from, pkg)
      }
    }
    for (pkg in c("rave", "docopt")) {
      links[[pkg]] <- find.package(pkg)
    }
    fake_root_state$ravemanager <- built
    fake_root_state$links <- links
  }
  list(ravemanager = fake_root_state$ravemanager, links = fake_root_state$links)
}

# ravemanager built from this checkout and installed into a temporary library:
# the package's folder there
build_ravemanager <- function() {
  repo <- normalizePath(file.path(fake_root_state$installer, "..", ".."))
  description <- file.path(repo, "DESCRIPTION")
  if (!file.exists(description) ||
      !identical(unname(read.dcf(description, fields = "Package")[1, 1]), "ravemanager")) {
    stop("Cannot find the ravemanager sources at ", repo)
  }
  r_command <- file.path(R.home("bin"), "R")

  # Build first: R CMD INSTALL on the source folder ignores .Rbuildignore,
  # so the library would get everything it leaves out (inst/packaged can be
  # gigabytes), and every fake root copies the library's ravemanager.
  # R CMD build writes the tarball into its working folder.
  work <- tempfile("rave-script-build-")
  dir.create(work)
  output <- withr::with_dir(work, suppressWarnings(system2(
    r_command,
    c("CMD", "build", "--no-build-vignettes", "--no-manual", shQuote(repo)),
    stdout = TRUE, stderr = TRUE
  )))
  tarball <- list.files(work, pattern = "^ravemanager_.*[.]tar[.]gz$", full.names = TRUE)
  if (length(tarball) != 1L) {
    stop("R CMD build of ravemanager failed:\n", paste(output, collapse = "\n"))
  }

  lib <- tempfile("rave-script-ravemanager-")
  dir.create(lib)
  output <- suppressWarnings(system2(
    r_command,
    c("CMD", "INSTALL", "--no-docs", "-l", shQuote(lib), shQuote(tarball)),
    stdout = TRUE, stderr = TRUE
  ))
  if (!file.exists(file.path(lib, "ravemanager", "DESCRIPTION"))) {
    stop("R CMD INSTALL of ravemanager failed:\n", paste(output, collapse = "\n"))
  }
  file.path(lib, "ravemanager")
}

# Where a fake installation in the folder `tmp`, with its root called `name`,
# has everything. On macOS one root has the programs and the files, as
# /Applications/rave does, and so on Linux, as /opt/rave does, with the
# account's own folders in the scratch home's ~/.local; on Windows the files are
# the account's, in the scratch home's %LOCALAPPDATA% and %APPDATA%. The fields:
# - root, build, lib, script (the `rave` to run): the programs
# - bin: the folders `rave run` puts first on PATH
# - files: the root of what RAVE writes (data/, UserPreferences/)
# - profile (the installer's), profiles (the folder of the account's own)
# - additions (additions.dcf), logs (with Jobs/ and Session-<id>/)
# - home, r_home (R's "~", where it reads .Rprofile), tmpdir, rlib, stub_bin
#   (first on PATH), runtime (the profile's runtime folder)
# - running: on Windows, the RAVEs the stand-in Rscript says run
# NOTE: OS-specific
fake_root_layout <- function(tmp, name, r_minor) {
  root <- file.path(tmp, name)
  home <- file.path(tmp, "scratch home")
  layout <- list(
    tmp = tmp,
    root = root,
    r_minor = r_minor,
    build_id = fake_root_next_build_id(),
    home = home,
    r_home = home,
    tmpdir = file.path(tmp, "tmp"),
    rlib = file.path(tmp, "r library"),
    stub_bin = file.path(tmp, "stub-bin"),
    runtime = file.path(tmp, "runtime", paste0("tmp-rave-cache-", fake_root_user_md5(Sys.info()[["user"]]))),
    running = file.path(tmp, "running RAVEs.txt")
  )
  if (test_on_windows()) {
    layout$build <- file.path(root, "current")
    layout$script <- file.path(root, "bin", "rave-script.py")
    layout$bin <- file.path(root, c("bin", "ExternBin/pandoc"))
    layout$files <- file.path(home, "AppData", "Local", "RAVE")
    layout$profiles <- file.path(home, "AppData", "Roaming", "RAVE", "profiles")
    layout$profile <- file.path(layout$profiles, "default.dcf")
    layout$additions <- file.path(layout$files, "additions.dcf")
    layout$logs <- file.path(layout$files, "Logs")
    layout$comments <- file.path(layout$files, "comments")
    layout$r_home <- file.path(home, "Documents")
  } else {
    layout$build <- file.path(root, paste0("r", r_minor))
    layout$script <- file.path(layout$build, "bin", "rave")
    layout$bin <- file.path(root, "bin")
    layout$files <- root
    layout$profile <- file.path(root, "profiles", "rave.dcf")
    layout$additions <- file.path(root, "profiles", "additions.dcf")
    if (fake_root_linux()) {
      layout$profiles <- file.path(home, ".local", "share", "RAVE", "profiles")
      layout$logs <- file.path(home, ".local", "state", "RAVE", "Logs")
      layout$comments <- "~/.local/share/RAVE/comments"
    } else {
      layout$profiles <- file.path(home, "Library", "Application Support", "RAVE", "profiles")
      layout$logs <- file.path(home, "Library", "Logs", "RAVE")
      layout$comments <- "~/Library/Application Support/RAVE/comments"
    }
  }
  layout$lib <- file.path(layout$build, "library")
  layout
}

# Puts the tested `rave` at fx$script, as an installation has it. The front is
# rave-script.py, beside fx$script, and the build's cli/rave_cli. On Windows
# fx$script is rave-script.py itself. On macOS it is the launcher file, which
# runs the front with <root>/ExternBin/conda/bin/python: a link to the tests'
# Python here.
install_fake_rave <- function(fx) {
  cli <- file.path(fake_root_state$installer, "..", "cli")
  if (tested_rave() == "bash") {
    file.copy(file.path(fake_root_state$installer, "retired", "rave"), fx$script)
    Sys.chmod(fx$script, "0755", use_umask = FALSE)
    return(invisible())
  }
  file.copy(file.path(cli, "rave-script.py"), file.path(dirname(fx$script), "rave-script.py"))
  front <- file.path(fx$build, "cli", "rave_cli")
  dir.create(front, recursive = TRUE)
  file.copy(list.files(file.path(cli, "rave_cli"), pattern = "[.]py$", full.names = TRUE), front)
  if (!test_on_windows()) {
    file.copy(file.path(fake_root_state$installer, "payload", "bin", "rave"), fx$script)
    Sys.chmod(fx$script, "0755", use_umask = FALSE)
    python <- file.path(fx$root, "ExternBin", "conda", "bin", "python")
    dir.create(dirname(python), recursive = TRUE)
    file.symlink(test_python(), python)
  }
}

# The checkout's own `rave`, as a developer runs it on another build
# (RAVE_BUILD_DIR): its path, and the name of the folder it takes for its build
# without that. The front's rave-script.py has no program beside it in a
# checkout, so run_rave() runs it with the tests' Python, and it takes the
# folder above its own for its build (on Windows that folder's current/).
checkout_rave <- function(fx) {
  if (tested_rave() == "bash") {
    return(list(script = file.path(fake_root_state$installer, "retired", "rave"), build = "macos"))
  }
  list(script = true_path(file.path(fake_root_state$installer, "..", "cli", "rave-script.py")),
       build = if (test_on_windows()) "current" else "installer")
}

# A temporary root laid out like an installation (fake_root_layout()):
# - the build: BUILD, library/ (ravemanager copied from this checkout's
#   install, every other package linked), share/rave-gists.zip, and `rave`
#   (install_fake_rave()); on macOS it is r<x.y>, with a link `current` to it
# - UserPreferences/shared/data/R/threeBrain/, data/{data_dir,raw_dir,bids_dir}
#   and, but on Linux, ExternBin/pandoc/, all empty, and the bin folder(s) of
#   the profile
# - the installer's profile, from write_installer_profile(), with the runtime
#   folder <tmp>/runtime/tmp-rave-cache-{user_md5}, and on Linux paths/pandoc
#   /usr/bin (fake_root_pandoc_folder())
# On macOS and Linux ExternBin/conda/bin/python, the Python the launcher file
# runs, links to the tests' Python (install_fake_rave()). On Linux ExternBin/R
# links to the folder of this R, as /opt/rave/ExternBin/R links to /usr/lib/R,
# so the front finds its Rscript there. The Python of RAVE's environment,
# Node.js and the pandoc program are not there; fake_root_python(),
# fake_root_node() and fake_root_pandoc() add stand-ins. On Linux RAVE uses
# Ubuntu's node and pandoc in /usr/bin, which no stand-in replaces.
# Next to the root: a scratch home, temporary folder and RAVE_RLIB, and a
# `conda` that always fails (so use_profile() never looks for conda in /opt).
# `packages` says which of ravemanager, rave and docopt the library has. With
# `writable = FALSE` this account cannot write into the library. Everything is
# removed when the calling test ends.
new_fake_root <- function(r_minor = fake_root_r_minor(),
                          packages = c("ravemanager", "rave", "docopt"),
                          writable = TRUE, name = "apps rave",
                          env = parent.frame()) {
  sources <- fake_root_sources()
  fx <- fake_root_layout(temp_path("rave-script-"), name, r_minor)
  # Links are removed, never followed
  withr::defer(unlink(fx$tmp, recursive = TRUE), envir = env)

  folders <- c(
    dirname(fx$script), fx$lib, file.path(fx$build, "share"),
    file.path(fx$files, "UserPreferences", "shared", "data", "R", "threeBrain"),
    file.path(fx$files, "data", c("data_dir", "raw_dir", "bids_dir")),
    if (!fake_root_linux()) file.path(fx$root, "ExternBin", "pandoc"), fx$bin, dirname(fx$profile),
    fx$home, fx$r_home, fx$tmpdir, fx$rlib, fx$stub_bin
  )
  for (folder in folders) {
    dir.create(folder, recursive = TRUE, showWarnings = FALSE)
  }

  running_minor <- identical(r_minor, fake_root_r_minor())
  # NOTE: OS-specific
  # The BUILD fields of this system, as .build_fields of
  # installer/common/R/helpers.R has them: MiniforgeVersion everywhere but
  # Linux, FrameworkDir and MinMacOS on macOS only
  write_build(file.path(fx$build, "BUILD"), c(list(
    BuildId = fx$build_id,
    Date = format(Sys.Date()),
    RVersion = if (running_minor) {
      paste(R.version$major, R.version$minor, sep = ".")
    } else {
      paste0(r_minor, ".0")
    },
    RMinor = r_minor,
    Arch = if (test_on_windows()) "x64" else "arm64",
    RavemanagerCommit = "test",
    PipelinesCommit = "test",
    GistsCommit = "test",
    PandocVersion = "0",
    PythonVersion = "0",
    NodeVersion = "0",
    Templates = "cvs_avg35_inMNI152,fsaverage,N27"
  ), if (!test_on_linux()) list(MiniforgeVersion = "0"),
  if (!test_on_windows() && !test_on_linux()) list(FrameworkDir = r_minor, MinMacOS = "14.0")))
  install_fake_rave(fx)

  if ("ravemanager" %in% packages) {
    file.copy(sources$ravemanager, fx$lib, recursive = TRUE)
  }
  left_out <- setdiff(c("ravemanager", "rave", "docopt"), packages)
  links <- sources$links[!names(sources$links) %in% left_out]
  for (pkg in names(links)) {
    link_to_folder(links[[pkg]], file.path(fx$lib, pkg))
  }

  snippet <- file.path(fx$tmp, "snippet-test.R")
  writeLines("# A RAVE snippet for tests", snippet)
  zip_file(file.path(fx$build, "share", "rave-gists.zip"), snippet)

  if (!test_on_windows()) {
    file.symlink(basename(fx$build), file.path(fx$root, "current"))
  }
  # NOTE: OS-specific
  if (fake_root_linux()) {
    file.symlink(R.home(), file.path(fx$root, "ExternBin", "R"))
  }
  write_installer_profile(
    fx$profile, root = fx$root, files = fx$files, comments = fx$comments, bin = fx$bin,
    runtime_root = file.path(fx$tmp, "runtime", "tmp-rave-cache-{user_md5}"), pandoc = fake_root_pandoc_folder(fx)
  )
  failing_program(file.path(fx$stub_bin, "conda"))

  if (!writable) {
    lock_folder(fx$lib, env = env)
  }
  fx
}

# Makes `link` a link to `folder`: a symbolic link, on Windows a junction
link_to_folder <- function(folder, link) {
  if (test_on_windows()) Sys.junction(folder, link) else file.symlink(folder, link)
}

# Packs `file` into the archive `zip`, without its folder
zip_file <- function(zip, file) {
  if (test_on_windows()) {
    system2(test_python(), c("-B", "-m", "zipfile", "-c", shQuote(zip), shQuote(file)))
  } else {
    utils::zip(zip, file, flags = "-jq")
  }
}

# A program at `path` that does nothing and fails (Windows adds .bat)
failing_program <- function(path) {
  if (test_on_windows()) {
    writeLines("@exit /b 1", paste0(path, ".bat"))
  } else {
    writeLines(c("#!/bin/sh", "exit 1"), path)
    Sys.chmod(path, "0755", use_umask = FALSE)
  }
}

# A stand-in for a program whose `--version` prints `text`, at `path`. On
# Windows only a program will do, with .exe: a copy of the tests' Python, which
# prints "Python <its version>" whatever `text` says.
version_program <- function(path, text) {
  dir.create(dirname(path), recursive = TRUE, showWarnings = FALSE)
  if (test_on_windows()) {
    python <- test_python()
    libraries <- Sys.glob(file.path(dirname(python), c("python*.dll", "vcruntime*.dll")))
    file.copy(libraries, dirname(path))
    file.copy(python, paste0(path, ".exe"))
  } else {
    writeLines(c("#!/bin/sh", sprintf("echo '%s'", text)), path)
    Sys.chmod(path, "0755", use_umask = FALSE)
  }
}

# What `<program> --version` prints
version_of <- function(program) {
  if (test_on_windows()) program <- paste0(program, ".exe")
  system2(program, "--version", stdout = TRUE)
}

# A stand-in for the installer's Python: conda's program and the environment
# RAVE uses, whose `python --version` prints "Python <version>"
# (version_program()). Nothing runs the conda. Returns the environment's
# folder.
fake_root_python <- function(fx, version = "3.11.9") {
  conda <- file.path(fx$root, "ExternBin", "conda")
  environment <- file.path(conda, "envs", "rave-rpymat-conda-env")
  dir.create(file.path(conda, "condabin"), recursive = TRUE, showWarnings = FALSE)
  failing_program(file.path(conda, "condabin", "conda"))
  version_program(fake_python_program(environment), paste("Python", version))
  environment
}

# The Python of the environment in the folder `environment` (without .exe)
fake_python_program <- function(environment) {
  if (test_on_windows()) file.path(environment, "python") else file.path(environment, "bin", "python")
}

# NOTE: OS-specific
# The folder of the profile's pandoc (paths/pandoc): on Linux Ubuntu's, as
# installer/linux/steps/info.R writes it, elsewhere the installer's own
fake_root_pandoc_folder <- function(fx) {
  if (fake_root_linux()) "/usr/bin" else file.path(fx$root, "ExternBin", "pandoc")
}

# NOTE: OS-specific
# The Node.js that `rave --version` names on Linux: Ubuntu's, when it is
# installed; NULL when it is not. No stand-in replaces it (fake_root_node()).
fake_root_system_node <- function() {
  if (fake_root_linux() && file.exists("/usr/bin/node")) "/usr/bin/node"
}

# A stand-in for the installer's Node.js, whose `node --version` prints
# "v<version>" (version_program()). Returns the program (without .exe). Not
# for Linux, where RAVE uses Ubuntu's /usr/bin/node.
fake_root_node <- function(fx, version = "22.12.0") {
  node <- file.path(fx$root, "ExternBin", "nodejs", if (test_on_windows()) "node" else c("bin/node"))
  version_program(node, paste0("v", version))
  node
}

# A stand-in for the installer's pandoc, whose `pandoc --version` prints
# "pandoc <version>" and more lines, as pandoc does
fake_root_pandoc <- function(fx, version = "3.6.4") {
  pandoc <- file.path(fx$root, "ExternBin", "pandoc", "pandoc")
  dir.create(dirname(pandoc), recursive = TRUE, showWarnings = FALSE)
  writeLines(c("#!/bin/sh", sprintf("echo 'pandoc %s'", version), "echo 'Features: +server +lua'"), pandoc)
  Sys.chmod(pandoc, "0755", use_umask = FALSE)
  pandoc
}

# PATH in every run of `rave`, folder by folder: the stand-ins, then the
# system's programs
fake_root_path <- function(fx) {
  if (test_on_windows()) {
    windows <- Sys.getenv("SystemRoot")
    return(path_entry(c(fx$stub_bin, file.path(windows, "System32"), windows)))
  }
  c(fx$stub_bin, "/usr/bin", "/bin", "/usr/sbin", "/sbin")
}

# Runs fx$script (or `command`, for example a link to it) with `args`, in a
# clean environment: only the variables below, plus `env` (an NA value removes
# a variable). Returns the exit status, the output (stdout and stderr), and the
# process id `rave` started with: on macOS every step execs, so for `start` it
# is also R's. With `split = TRUE` it also returns stdout and stderr apart,
# byte for byte (but Windows' line ends read "\n"); `stdin` then names a file
# for its standard input. A run that takes more than `timeout` seconds is
# stopped, with status 124; without a `timeout` of its own that is an error,
# which names the programs that ran then (on Windows) and what it printed last.
# With `terminal` (not on Windows), `rave` runs in a terminal (in_terminal.py),
# and each element of `terminal` is typed, with Enter, when `rave` asks a
# question ending in [I/s/c]; once none is left, the terminal's input ends.
# What it printed then reads "\n" at the end of each line.
run_rave <- function(fx, args = character(), env = character(),
                     command = fx$script, timeout = 180, split = FALSE, stdin = "", terminal = NULL) {
  res <- run_rave_within(fx, args, env, command, timeout, split, stdin, terminal)
  if (missing(timeout) && res$status == 124L) {
    printed <- strsplit(res$output, "\n", fixed = TRUE)[[1]]
    stop(paste(c(
      sprintf("rave %s was stopped after %g seconds.", paste(args, collapse = " "), timeout),
      if (length(fake_root_state$stopped)) c("These programs ran below it:", fake_root_state$stopped),
      "It printed last:", utils::tail(printed[nzchar(printed)], 5L)
    ), collapse = "\n"), call. = FALSE)
  }
  res
}

run_rave_within <- function(fx, args, env, command, timeout, split, stdin, terminal = NULL) {
  user <- Sys.info()[["user"]]
  vars <- c(
    home_vars(fx$home),
    PATH = paste(fake_root_path(fx), collapse = .Platform$path.sep),
    TMPDIR = fx$tmpdir,
    USER = user,
    LOGNAME = user,
    R_LIBS_USER = file.path(fx$tmp, "no user library"),
    R_LIBS_SITE = file.path(fx$tmp, "no site library"),
    RAVE_RLIB = fx$rlib,
    PYTHONDONTWRITEBYTECODE = "1"
  )
  if (test_on_windows()) {
    # What Windows' programs need, R's "~", and this R: the fake root has none
    system <- c("SystemRoot", "SystemDrive", "ComSpec", "PATHEXT", "NUMBER_OF_PROCESSORS", "PROCESSOR_ARCHITECTURE",
                "USERNAME", "USERDOMAIN", "COMPUTERNAME")
    vars <- c(
      vars[names(vars) != "TMPDIR"], Sys.getenv(system), TEMP = path_entry(fx$tmpdir), TMP = path_entry(fx$tmpdir),
      R_USER = path_entry(fx$r_home), RAVE_RSCRIPT = file.path(R.home("bin"), "Rscript.exe")
    )
  }
  proxies <- c("http_proxy", "https_proxy", "HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "all_proxy")
  vars[proxies] <- fake_root_dead_proxy()
  vars[names(env)] <- env
  vars <- vars[!is.na(vars)]
  if (test_on_windows()) {
    # Windows' names have no case
    vars <- vars[!duplicated(toupper(names(vars)), fromLast = TRUE)]
    return(run_rave_on_windows(fx, command, args, vars, timeout, split, stdin))
  }

  pid_file <- tempfile("pid-", tmpdir = fx$tmp)
  # A Python file (the checkout's rave-script.py) runs with the tests' Python
  words <- if (endsWith(tolower(command), ".py")) c(test_python(), command) else command
  in_terminal <- if (!is.null(terminal)) {
    c(test_python(), "-I", file.path(fake_root_state$installer, "..", "tests", "cli", "in_terminal.py"), terminal, "--")
  }
  bash_args <- c(
    "-c", shQuote('echo "$$" > "$0"; exec "$@"'), shQuote(pid_file), shQuote(in_terminal),
    "/usr/bin/env", "-i", shQuote(paste0(names(vars), "=", vars)),
    shQuote(words), shQuote(args)
  )
  read_pid <- function() {
    suppressWarnings(as.integer(readLines(pid_file, warn = FALSE)[1]))
  }

  if (split) {
    files <- tempfile(c("stdout-", "stderr-"), tmpdir = fx$tmp)
    status <- suppressWarnings(system2(
      "/bin/bash", bash_args, stdout = files[[1]], stderr = files[[2]],
      stdin = stdin, timeout = timeout
    ))
    out <- read_text(files[[1]])
    err <- read_text(files[[2]])
    return(list(
      status = as.integer(status),
      stdout = out,
      stderr = err,
      output = paste0(out, err),
      pid = read_pid()
    ))
  }

  output <- suppressWarnings(system2(
    "/bin/bash", bash_args, stdout = TRUE, stderr = TRUE, timeout = timeout
  ))
  status <- attr(output, "status")
  list(
    status = if (is.null(status)) 0L else as.integer(status),
    output = paste(output, collapse = "\n"),
    pid = read_pid()
  )
}

# run_rave_within() on Windows, where the tests' Python runs `command`
run_rave_on_windows <- function(fx, command, args, vars, timeout, split, stdin) {
  files <- file.path(fx$tmp, basename(tempfile(c("stdout-", "stderr-"))))
  process <- processx::process$new(
    test_python(), c(command, args), env = vars, stdin = if (nzchar(stdin)) stdin, stdout = files[[1]],
    stderr = if (split) files[[2]] else "2>&1", windows_hide_window = TRUE
  )
  process$wait(timeout * 1000)
  status <- if (process$is_alive()) 124L else process$get_exit_status()
  if (status == 124L) {
    fake_root_state$stopped <- programs_below(process$get_pid())
    kill_process_group(process$get_pid())
  }
  out <- read_text(files[[1]])
  err <- if (split) read_text(files[[2]]) else ""
  c(
    list(status = status, output = if (split) paste0(out, err) else sub("\n$", "", out), pid = process$get_pid()),
    if (split) list(stdout = out, stderr = err)
  )
}

# The command lines of the programs that the process `pid` started, and those
# started, on Windows; of a long one the two ends
programs_below <- function(pid) {
  tryCatch(vapply(ps::ps_children(ps::ps_handle(pid), recursive = TRUE), function(program) {
    line <- gsub("[[:space:]]+", " ", paste(ps::ps_cmdline(program), collapse = " "))
    size <- nchar(line)
    if (size > 200L) paste(substr(line, 1L, 60L), "...", substr(line, size - 130L, size)) else line
  }, ""), error = function(e) character())
}

# The text of a file, with "\n" for Windows' line ends
read_text <- function(path) {
  size <- if (file.exists(path)) file.size(path) else 0
  if (size == 0) {
    return("")
  }
  text <- readChar(path, size, useBytes = TRUE)
  Encoding(text) <- "UTF-8"
  if (test_on_windows()) gsub("\r\n", "\n", text, fixed = TRUE) else text
}

# The words that make `rave run` run `code` with the tests' Python, which gets
# `...` as its arguments
python_words <- function(code, ...) {
  c(test_python(), "-c", paste(code, collapse = "\n"), ...)
}

# The words of a program for `rave run` that prints the environment variables
# named, one per line ("<unset>" for one that is not set)
print_env_words <- function(...) {
  python_words(c(
    "import os, sys", "sys.stdout.reconfigure(encoding='utf-8', newline='\\n')",
    "for name in sys.argv[1:]: print(os.environ.get(name, '<unset>'))"
  ), ...)
}

# Whether a process runs (a zombie does not)
script_process_alive <- function(pid) {
  if (test_on_windows()) {
    return(pid %in% ps::ps_pids())
  }
  out <- suppressWarnings(system2("/bin/ps", c("-o", "stat=", "-p", pid), stdout = TRUE, stderr = FALSE))
  length(out) == 1 && nzchar(trimws(out)) && !startsWith(trimws(out), "Z")
}

# The command line of a process as one text, "" when there is none
script_process_line <- function(pid) {
  if (test_on_windows()) {
    return(tryCatch(paste(ps::ps_cmdline(ps::ps_handle(as.integer(pid))), collapse = " "), error = function(e) ""))
  }
  paste(suppressWarnings(system2(
    "/bin/ps", c("-ww", "-o", "args=", "-p", pid), stdout = TRUE, stderr = FALSE
  )), collapse = "\n")
}

# Waits until the command line of the process `pid` holds every one of `words`,
# and stops the process when the test in `env` ends, with the processes it
# started; only while it still runs that command. Returns `pid`.
keep_until_test_ends <- function(pid, words, env) {
  running <- function() {
    line <- script_process_line(pid)
    all(vapply(words, grepl, NA, x = line, fixed = TRUE))
  }
  withr::defer({
    if (running()) kill_process_group(pid)
  }, envir = env)
  deadline <- Sys.time() + 20
  while (!running() && Sys.time() < deadline) {
    Sys.sleep(0.1)
  }
  if (!running()) {
    stop("The stand-in RAVE process did not start")
  }
  pid
}

# Starts Rscript with `args` in a process group of its own (Windows has none)
start_own_rscript <- function(args) {
  if (test_on_windows()) {
    return(processx::process$new(file.path(R.home("bin"), "Rscript.exe"), args, cleanup = FALSE,
                                 windows_hide_window = TRUE)$get_pid())
  }
  as.integer(system(sprintf(
    "/usr/bin/perl -e %s %s %s >/dev/null 2>&1 </dev/null & echo $!",
    shQuote("setpgrp(0,0); exec @ARGV"), shQuote(file.path(R.home("bin"), "Rscript")), paste(shQuote(args), collapse = " ")
  ), intern = TRUE))
}

# NOTE: OS-specific
# A stand-in for a running RAVE: a process that sleeps, with
# rave-pkg-start:<BuildId> among its arguments. It is stopped when the calling
# test ends. `own_group` is for tests that stop it by process group (rave
# session stop).
start_fake_rave <- function(fx, env = parent.frame(), own_group = FALSE) {
  marker <- paste0("rave-pkg-start:", fx$build_id)
  if (test_on_windows()) {
    pid <- processx::process$new(test_python(), c("-c", "import time; time.sleep(300)", marker), cleanup = FALSE,
                                 windows_hide_window = TRUE)$get_pid()
    cat(pid, "here\n", file = fx$running, append = TRUE)
  } else {
    sleeper <- file.path(fx$tmp, "fake-rave.sh")
    writeLines(c("#!/bin/bash", sprintf('exec -a "sleep %s" /bin/sleep 300', marker)), sleeper)
    Sys.chmod(sleeper, "0755", use_umask = FALSE)
    # With `own_group`, the process leads a process group of its own (perl's
    # setpgrp, as in start_own_rscript()), so stopping its group can't reach
    # the test's own processes. Not `set -m`: without a terminal, dash
    # (Ubuntu's /bin/sh) turns on no job control.
    pid <- as.integer(system(
      sprintf(
        "%s%s >/dev/null 2>&1 </dev/null & echo $!",
        if (own_group) paste("/usr/bin/perl -e", shQuote("setpgrp(0,0); exec @ARGV"), "/bin/bash ") else "",
        shQuote(sleeper)
      ),
      intern = TRUE
    ))
  }
  keep_until_test_ends(pid, marker, env)
}

# As if RAVE process 99998 of this build ran in another account, until the test
# calls the function this gives: `rave` hears of it when it asks about every
# account's processes (without pgrep's -U)
start_fake_rave_elsewhere <- function(fx) {
  if (test_on_windows()) {
    cat("99998 elsewhere\n", file = fx$running)
    return(function() unlink(fx$running))
  }
  pgrep <- file.path(fx$stub_bin, "pgrep")
  writeLines(c(
    "#!/bin/sh",
    'case "$*" in',
    "  *-U*rave-pkg-start:*) exec /usr/bin/pgrep \"$@\" ;;",
    "  *rave-pkg-start:*) echo 99998; exit 0 ;;",
    "esac",
    'exec /usr/bin/pgrep "$@"'
  ), pgrep)
  Sys.chmod(pgrep, "0755", use_umask = FALSE)
  function() unlink(pgrep)
}

# A stand-in for a RAVE session that `rave start` of build `build_id` started
# under the installation root `root` (by default the fake root, with its links
# resolved, as `rave` has it): an R whose code begins with the two lines `rave
# start` writes, the build's library line and the marker line, then sleeps.
# R's front end shows the code on its command line with each space as ~+~. It
# leads a process group of its own, has no Session-* record (as when started
# from Terminal), and is stopped when the calling test ends.
start_fake_pkg_session <- function(fx, build_id, root = true_path(fx$root), env = parent.frame()) {
  marker <- paste0("rave-pkg-start:", build_id)
  code <- paste(
    sprintf(".libPaths(c(%s, .libPaths()))", deparse(file.path(root, basename(fx$build), "library"))),
    paste("#", marker),
    "Sys.sleep(300)",
    sep = "\n"
  )
  # The root as R's command line has it
  needle <- paste0("\"", gsub(" ", if (test_on_windows()) " " else "~+~", root, fixed = TRUE), "/")
  keep_until_test_ends(start_own_rscript(c("--vanilla", "-e", code)), c(marker, needle), env)
}

# A library outside RAVE's with one stand-in package, ravescriptforeign, for
# a ~/.Rprofile that loads a package before RAVE's profile is applied
fake_root_foreign_library <- function(fx) {
  source_dir <- file.path(fx$tmp, "ravescriptforeign")
  dir.create(file.path(source_dir, "R"), recursive = TRUE)
  writeLines(c(
    "Package: ravescriptforeign",
    "Version: 0.0.1",
    "Title: Stand-in Package for Tests",
    "Description: Loaded from a second library by the tests of the pkg's rave command.",
    "License: MIT",
    "Author: Test",
    "Maintainer: Test <test@example.com>"
  ), file.path(source_dir, "DESCRIPTION"))
  writeLines("export(hello)", file.path(source_dir, "NAMESPACE"))
  writeLines("hello <- function() { 'hello' }", file.path(source_dir, "R", "hello.R"))

  second <- file.path(fx$tmp, "second library")
  dir.create(second)
  output <- suppressWarnings(system2(
    file.path(R.home("bin"), "R"),
    c("CMD", "INSTALL", "--no-docs", "--no-test-load", "-l", shQuote(second), shQuote(source_dir)),
    stdout = TRUE, stderr = TRUE
  ))
  if (!dir.exists(file.path(second, "ravescriptforeign"))) {
    stop("R CMD INSTALL of the stand-in package failed:\n", paste(output, collapse = "\n"))
  }
  second
}

# A stand-in for Rscript, for RAVE_RSCRIPT: fake_rscript.py, which
# - records the arguments and the environment variables of each call
#   (fake_rscript_calls() and fake_rscript_envs() read them back);
# - prints the fake root's R minor for a call with --vanilla, as for the probe
#   of R's minor;
# - exits 1 for a call whose arguments contain the text in the environment
#   variable FAKE_RSCRIPT_FAIL, when it is set;
# - for the targets probe of install and update (a call of
#   pkg_install_targets()) prints the fake root's library and the installer's
#   Python environment, or the library in FAKE_RSCRIPT_LIBRARY and the
#   environment in FAKE_RSCRIPT_PYTHON when they are set (an empty
#   FAKE_RSCRIPT_PYTHON: no Python);
# - for the check of the Ubuntu packages that install and update make on Linux
#   (a call of cli_system_requirements()) prints the answer in
#   FAKE_RSCRIPT_SYSREQS, as R does, by default one with nothing missing (an
#   empty FAKE_RSCRIPT_SYSREQS: no answer), and the default once the file named
#   in FAKE_RSCRIPT_SYSREQS_DONE exists;
# - prints `output` for every other call, when it is given;
# - on Windows says which RAVEs run (a call of list_build_sessions()), those of
#   start_fake_rave() and start_fake_rave_elsewhere(), and does not record that:
#   on macOS pgrep says it.
# Returns its path.
fake_rscript <- function(fx, output = "") {
  calls <- file.path(fx$tmp, "rscript calls")
  envs <- file.path(fx$tmp, "rscript envs")
  dir.create(calls, showWarnings = FALSE)
  dir.create(envs, showWarnings = FALSE)
  path <- file.path(fx$tmp, "fake-rscript.py")
  code <- readLines(file.path(fake_root_state$installer, "..", "tests", "cli", "fake_rscript.py"))
  writeLines(c(paste0("#!", test_python()), code), path)
  Sys.chmod(path, "0755", use_umask = FALSE)
  writeLines(paste0(c("calls", "envs", "running", "r_minor", "library", "python", "output"), "=", c(
    calls, envs, fx$running, fx$r_minor, true_path(fx$lib),
    file.path(true_path(fx$root), "ExternBin", "conda", "envs", "rave-rpymat-conda-env"), output
  )), paste0(path, ".settings"), useBytes = TRUE)
  structure(path, calls = calls)
}

# For each call: its environment variables, by name
fake_rscript_envs <- function(rscript) {
  envs <- sub("calls$", "envs", attr(rscript, "calls"))
  lapply(sort(list.files(envs, full.names = TRUE)), function(f) {
    lines <- readLines(f, encoding = "UTF-8")
    stats::setNames(sub("^[^=]*=", "", lines), sub("=.*$", "", lines))
  })
}

# The variable `name` of `env`, an element of fake_rscript_envs()
env_value <- function(env, name) {
  if (name %in% names(env)) env[[name]] else "<unset>"
}

fake_rscript_calls <- function(rscript) {
  folders <- sort(list.files(attr(rscript, "calls"), full.names = TRUE))
  lapply(folders, function(folder) {
    files <- list.files(folder, full.names = TRUE)
    files <- files[order(as.integer(basename(files)))]
    vapply(files, function(f) {
      size <- file.size(f)
      if (size == 0) "" else readChar(f, size, useBytes = TRUE)
    }, "", USE.NAMES = FALSE)
  })
}
