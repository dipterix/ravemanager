# Helpers for test-rave-script.R: a temporary folder laid out like
# /Applications/rave, and a way to run the pkg's `rave` script in it.
#
# testthat sources every helper-*.R in this folder before the tests of any file
# here, test-helpers.R included, so this file only defines functions (and
# sources helpers.R). Nothing is installed or written until a test calls
# new_fake_root().
#
# Everything a test makes lives under tempdir(): the fake root has a space in
# its path ("apps rave"), and every run of the script gets a scratch HOME,
# TMPDIR and RAVE_RLIB, the dead proxy http://127.0.0.1:9, and no
# TEST_INSTALLATION. Nothing here reads or writes the real HOME, ~/rave_data,
# /Applications, /usr/local, /opt, R's own library or /tmp/tmp-rave-cache-*.

fake_root_state <- new.env(parent = emptyenv())

fake_root_dead_proxy <- "http://127.0.0.1:9"

# installer/macos, found from the tests folder (where testthat runs the tests)
# or from the repository root
fake_root_installer_dir <- function() {
  here <- tryCatch(testthat::test_path(), error = function(e) ".")
  candidates <- c(file.path(here, ".."), file.path("installer", "macos"), "..")
  for (candidate in candidates) {
    if (file.exists(file.path(candidate, "R", "helpers.R")) &&
        file.exists(file.path(candidate, "tests", "helper-fake-root.R"))) {
      return(normalizePath(candidate))
    }
  }
  stop("Cannot find installer/macos; run the tests from the repository root or installer/macos/tests")
}

fake_root_state$installer <- fake_root_installer_dir()
# write_build() and write_installer_profile()
source(file.path(fake_root_state$installer, "R", "helpers.R"), local = FALSE)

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
# find.package() finds it (the first library that has it). Skips when rave or
# docopt is missing, because then the script has nothing to start.
fake_root_sources <- function() {
  testthat::skip_if_not(
    identical(Sys.info()[["sysname"]], "Darwin"),
    "the pkg's rave command is for macOS"
  )
  for (pkg in c("rave", "docopt")) {
    if (!length(find.package(pkg, quiet = TRUE))) {
      testthat::skip(sprintf(
        "%s is not installed in this R, so the fake RAVE library cannot have it", pkg
      ))
    }
  }

  if (is.null(fake_root_state$ravemanager)) {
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
    fake_root_state$ravemanager <- file.path(lib, "ravemanager")
    fake_root_state$links <- links
  }
  list(ravemanager = fake_root_state$ravemanager, links = fake_root_state$links)
}

# A temporary root laid out like /Applications/rave:
#   <tmp>/apps rave/r<x.y>/BUILD, bin/rave (a copy of the script, mode 755),
#     library/ (ravemanager copied from this checkout's install, every other
#     package linked), share/rave-gists.zip
#   <tmp>/apps rave/current -> r<x.y>
#   <tmp>/apps rave/UserPreferences/shared/data/R/threeBrain/
#   <tmp>/apps rave/ExternBin/pandoc/
#   <tmp>/apps rave/bin/ (empty: the folder RAVE puts first on PATH)
#   <tmp>/apps rave/profiles/rave.dcf, from write_installer_profile(), with the
#     runtime folder <tmp>/runtime/tmp-rave-cache-{user_md5}
#   <build>/share/launcher/launcher.dcf, the launcher's own profile, from
#     write_installer_profile() as well (not the launcher's state file in
#     ~/Library/Logs/RAVE/Launcher); `launcher_profile = FALSE` leaves it out
# Python, Node.js and the pandoc program are not there; fake_root_python(),
# fake_root_node() and fake_root_pandoc() add stand-ins.
#   <tmp>/apps rave/data/{data_dir,raw_dir,bids_dir}
# and, next to the root, a scratch HOME, TMPDIR and RAVE_RLIB, and a `conda`
# that always fails (so use_profile() never looks for conda in /opt).
# `packages` says which of ravemanager, rave and docopt the library has. With
# `writable = FALSE` the library has mode 555. Everything is removed when the
# calling test ends.
new_fake_root <- function(r_minor = fake_root_r_minor(),
                          packages = c("ravemanager", "rave", "docopt"),
                          writable = TRUE, name = "apps rave",
                          launcher_profile = TRUE,
                          env = parent.frame()) {
  sources <- fake_root_sources()
  script_source <- file.path(fake_root_state$installer, "payload", "bin", "rave")
  if (!file.exists(script_source)) {
    stop("The pkg's rave script is missing: ", script_source)
  }

  tmp <- tempfile("rave-script-")
  root <- file.path(tmp, name)
  build <- file.path(root, paste0("r", r_minor))
  user <- Sys.info()[["user"]]
  fx <- list(
    tmp = tmp,
    root = root,
    build = build,
    lib = file.path(build, "library"),
    script = file.path(build, "bin", "rave"),
    profile = file.path(root, "profiles", "rave.dcf"),
    build_id = fake_root_next_build_id(),
    r_minor = r_minor,
    home = file.path(tmp, "scratch home"),
    tmpdir = file.path(tmp, "tmp"),
    rlib = file.path(tmp, "r library"),
    stub_bin = file.path(tmp, "stub-bin"),
    runtime = file.path(tmp, "runtime", paste0("tmp-rave-cache-", fake_root_user_md5(user)))
  )
  withr::defer({
    if (dir.exists(fx$lib)) {
      Sys.chmod(fx$lib, "0755", use_umask = FALSE)
    }
    # Links are removed, never followed
    unlink(tmp, recursive = TRUE)
  }, envir = env)

  folders <- c(
    file.path(build, c("bin", "library", "share")),
    file.path(root, "UserPreferences", "shared", "data", "R", "threeBrain"),
    file.path(root, "ExternBin", "pandoc"),
    file.path(root, "bin"),
    file.path(root, "data", c("data_dir", "raw_dir", "bids_dir")),
    file.path(root, "profiles"),
    fx$home, fx$tmpdir, fx$rlib, fx$stub_bin
  )
  for (folder in folders) {
    dir.create(folder, recursive = TRUE, showWarnings = FALSE)
  }

  running_minor <- identical(r_minor, fake_root_r_minor())
  write_build(file.path(build, "BUILD"), list(
    BuildId = fx$build_id,
    Date = format(Sys.Date()),
    RVersion = if (running_minor) {
      paste(R.version$major, R.version$minor, sep = ".")
    } else {
      paste0(r_minor, ".0")
    },
    RMinor = r_minor,
    FrameworkDir = r_minor,
    Arch = "arm64",
    MinMacOS = "14.0",
    RavemanagerCommit = "test",
    PipelinesCommit = "test",
    GistsCommit = "test",
    PandocVersion = "0",
    PythonVersion = "0",
    MiniforgeVersion = "0",
    NodeVersion = "0",
    Templates = "cvs_avg35_inMNI152,fsaverage,N27"
  ))

  file.copy(script_source, fx$script)
  Sys.chmod(fx$script, "0755", use_umask = FALSE)

  if ("ravemanager" %in% packages) {
    file.copy(sources$ravemanager, fx$lib, recursive = TRUE)
  }
  left_out <- setdiff(c("ravemanager", "rave", "docopt"), packages)
  links <- sources$links[!names(sources$links) %in% left_out]
  for (pkg in names(links)) {
    file.symlink(links[[pkg]], file.path(fx$lib, pkg))
  }

  snippet <- file.path(tmp, "snippet-test.R")
  writeLines("# A RAVE snippet for tests", snippet)
  utils::zip(file.path(build, "share", "rave-gists.zip"), snippet, flags = "-jq")

  file.symlink(basename(build), file.path(root, "current"))
  write_installer_profile(
    fx$profile, root = root,
    runtime_root = file.path(tmp, "runtime", "tmp-rave-cache-{user_md5}")
  )

  if (launcher_profile) {
    dir.create(file.path(build, "share", "launcher"), showWarnings = FALSE)
    write_installer_profile(
      file.path(build, "share", "launcher", "launcher.dcf"), root = root,
      runtime_root = file.path(tmp, "runtime", "tmp-rave-cache-{user_md5}")
    )
  }

  conda <- file.path(fx$stub_bin, "conda")
  writeLines(c("#!/bin/sh", "exit 1"), conda)
  Sys.chmod(conda, "0755", use_umask = FALSE)

  if (!writable) {
    Sys.chmod(fx$lib, "0555", use_umask = FALSE)
  }
  fx
}

# A stand-in for the installer's Python: conda's program and the environment
# RAVE uses, whose `python --version` prints "Python <version>". Nothing runs
# the conda. Returns the environment's folder.
fake_root_python <- function(fx, version = "3.11.9") {
  conda <- file.path(fx$root, "ExternBin", "conda")
  environment <- file.path(conda, "envs", "rave-rpymat-conda-env")
  dir.create(file.path(conda, "condabin"), recursive = TRUE, showWarnings = FALSE)
  dir.create(file.path(environment, "bin"), recursive = TRUE, showWarnings = FALSE)
  programs <- c(file.path(conda, "condabin", "conda"), file.path(environment, "bin", "python"))
  writeLines(c("#!/bin/sh", "exit 1"), programs[[1]])
  writeLines(c("#!/bin/sh", sprintf("echo 'Python %s'", version)), programs[[2]])
  Sys.chmod(programs, "0755", use_umask = FALSE)
  environment
}

# A stand-in for the installer's Node.js, whose `node --version` prints
# "v<version>"
fake_root_node <- function(fx, version = "22.12.0") {
  node <- file.path(fx$root, "ExternBin", "nodejs", "bin", "node")
  dir.create(dirname(node), recursive = TRUE, showWarnings = FALSE)
  writeLines(c("#!/bin/sh", sprintf("echo 'v%s'", version)), node)
  Sys.chmod(node, "0755", use_umask = FALSE)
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

# Runs the script (or `command`, for example a link to it) with `args`, in a
# clean environment: only the variables below, plus `env` (an NA value removes
# a variable). Returns the exit status, the output (stdout and stderr), and the
# process id the script started with: every step of the script execs, so for
# `start` it is also R's. With `split = TRUE` it also returns stdout and
# stderr apart, byte for byte; `stdin` then names a file for the script's
# standard input.
run_rave <- function(fx, args = character(), env = character(),
                     command = fx$script, timeout = 600, split = FALSE, stdin = "") {
  user <- Sys.info()[["user"]]
  vars <- c(
    HOME = fx$home,
    PATH = paste(c(fx$stub_bin, "/usr/bin", "/bin", "/usr/sbin", "/sbin"), collapse = ":"),
    TMPDIR = fx$tmpdir,
    USER = user,
    LOGNAME = user,
    R_LIBS_USER = file.path(fx$tmp, "no user library"),
    R_LIBS_SITE = file.path(fx$tmp, "no site library"),
    RAVE_RLIB = fx$rlib
  )
  proxies <- c("http_proxy", "https_proxy", "HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "all_proxy")
  vars[proxies] <- fake_root_dead_proxy
  vars[names(env)] <- env
  vars <- vars[!is.na(vars)]

  pid_file <- tempfile("pid-", tmpdir = fx$tmp)
  bash_args <- c(
    "-c", shQuote('echo "$$" > "$0"; exec "$@"'), shQuote(pid_file),
    "/usr/bin/env", "-i", shQuote(paste0(names(vars), "=", vars)),
    shQuote(command), shQuote(args)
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
    read_all <- function(path) {
      size <- if (file.exists(path)) file.size(path) else 0
      if (size == 0) "" else readChar(path, size, useBytes = TRUE)
    }
    out <- read_all(files[[1]])
    err <- read_all(files[[2]])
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

# A stand-in for a running RAVE: a sleep process with
# rave-pkg-start:<BuildId> among its arguments. It is stopped when the calling
# test ends, and only while it still runs that command. `own_group` is for
# tests that stop it by process group (rave session stop).
start_fake_rave <- function(fx, env = parent.frame(), own_group = FALSE) {
  marker <- paste0("rave-pkg-start:", fx$build_id)
  sleeper <- file.path(fx$tmp, "fake-rave.sh")
  writeLines(c("#!/bin/bash", sprintf('exec -a "sleep %s" /bin/sleep 300', marker)), sleeper)
  Sys.chmod(sleeper, "0755", use_umask = FALSE)
  # With `own_group`, the process leads a process group of its own (job
  # control), so stopping its group can't reach the test's own processes
  pid <- as.integer(system(
    sprintf(
      "%s%s >/dev/null 2>&1 </dev/null & echo $!",
      if (own_group) "set -m; " else "", shQuote(sleeper)
    ),
    intern = TRUE
  ))
  running <- function() {
    args <- suppressWarnings(system2(
      "/bin/ps", c("-ww", "-o", "args=", "-p", pid), stdout = TRUE, stderr = FALSE
    ))
    any(grepl(marker, args, fixed = TRUE))
  }
  withr::defer({
    if (running()) {
      tools::pskill(pid)
    }
  }, envir = env)
  deadline <- Sys.time() + 10
  while (!running() && Sys.time() < deadline) {
    Sys.sleep(0.1)
  }
  if (!running()) {
    stop("The stand-in RAVE process did not start")
  }
  pid
}

# A stand-in for a RAVE session that `rave start` of build `build_id` started
# under the installation root `root` (by default the fake root, with its links
# resolved, as bin/rave's ROOT_DIR is): an R whose code begins with the two
# lines `rave start` writes, the build's library line and the marker line,
# then sleeps. R's front end shows the code on its command line with each
# space as ~+~. It leads a process group of its own, has no Session-* record
# (as when started from Terminal), and is stopped when the calling test ends.
start_fake_pkg_session <- function(fx, build_id, root = normalizePath(fx$root), env = parent.frame()) {
  marker <- paste0("rave-pkg-start:", build_id)
  code <- paste(
    sprintf(".libPaths(c(%s, .libPaths()))", deparse(file.path(root, paste0("r", fx$r_minor), "library"))),
    paste("#", marker),
    "Sys.sleep(300)",
    sep = "\n"
  )
  pid <- as.integer(system(sprintf(
    "/usr/bin/perl -e %s %s --vanilla -e %s >/dev/null 2>&1 </dev/null & echo $!",
    shQuote("setpgrp(0,0); exec @ARGV"), shQuote(file.path(R.home("bin"), "Rscript")), shQuote(code)
  ), intern = TRUE))
  needle <- paste0("\"", gsub(" ", "~+~", root, fixed = TRUE), "/")
  running <- function() {
    args <- paste(suppressWarnings(system2(
      "/bin/ps", c("-ww", "-o", "args=", "-p", pid), stdout = TRUE, stderr = FALSE
    )), collapse = "\n")
    grepl(marker, args, fixed = TRUE) && grepl(needle, args, fixed = TRUE)
  }
  withr::defer({
    if (running()) {
      system2("/bin/kill", c("-KILL", "--", paste0("-", pid)), stdout = FALSE, stderr = FALSE)
    }
  }, envir = env)
  deadline <- Sys.time() + 20
  while (!running() && Sys.time() < deadline) {
    Sys.sleep(0.1)
  }
  if (!running()) {
    stop("The stand-in RAVE session did not start")
  }
  pid
}

# A port that nothing listens on: it can be bound, and a connection to it on
# 127.0.0.1 is refused. Nothing holds it once this returns, so a session
# recorded on it never counts as running. test-rave-script.R and
# test-launcher-app.R use it.
launcher_free_port <- function() {
  for (i in 1:50) {
    port <- sample(30000:60000, 1)
    ok <- tryCatch({
      close(serverSocket(port))
      TRUE
    }, error = function(e) FALSE)
    # serverSocket() binds every address with SO_REUSEADDR, which a listener
    # on 127.0.0.1 alone does not stop
    refused <- ok && tryCatch({
      close(socketConnection("127.0.0.1", port, open = "r+b", blocking = TRUE, timeout = 1))
      FALSE
    }, error = function(e) TRUE, warning = function(w) TRUE)
    if (refused) {
      return(port)
    }
  }
  stop("no free port")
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

# A stand-in for Rscript, for RAVE_RSCRIPT: it records the arguments of each
# call (one folder per call, one file per argument) and the profile variables
# it got, prints the fake root's R minor for the R-minor probe (a call with
# --vanilla), and otherwise succeeds without doing anything. A call whose
# arguments contain the text in the environment variable FAKE_RSCRIPT_FAIL
# (when set) exits 1 after it is recorded. The targets probe of install and
# update (a call of pkg_install_targets()) prints the fake root's library and
# the installer's Python environment, which every account shares, or the
# library in FAKE_RSCRIPT_LIBRARY and the environment in FAKE_RSCRIPT_PYTHON
# when they are set (an empty FAKE_RSCRIPT_PYTHON: no Python). `output` is
# printed to standard output by every other call.
# fake_rscript_calls() and fake_rscript_envs() read them back.
fake_rscript <- function(fx, output = NULL) {
  calls <- file.path(fx$tmp, "rscript calls")
  envs <- file.path(fx$tmp, "rscript envs")
  dir.create(calls, showWarnings = FALSE)
  dir.create(envs, showWarnings = FALSE)
  path <- file.path(fx$tmp, "fake-rscript")
  writeLines(c(
    "#!/bin/bash",
    sprintf("calls=%s", shQuote(calls)),
    sprintf("envs=%s", shQuote(envs)),
    'call="$calls/$(printf "%03d" "$(ls "$calls" | wc -l)")"',
    'mkdir "$call"',
    'printf "%s\\n%s\\n" "${RAVE_PROFILE_PATH-<unset>}" "${RAVE_PROFILE_STRICT-<unset>}" > "$envs/${call##*/}"',
    "i=0",
    'for arg in "$@"; do',
    '  printf "%s" "$arg" > "$call/$i"',
    "  i=$((i + 1))",
    "done",
    'for arg in "$@"; do',
    sprintf('  if [ "$arg" = --vanilla ]; then echo %s; exit 0; fi', fx$r_minor),
    "done",
    'if [ -n "${FAKE_RSCRIPT_FAIL:-}" ]; then',
    '  case "$*" in *"$FAKE_RSCRIPT_FAIL"*) exit 1 ;; esac',
    "fi",
    sprintf("default_library=%s", shQuote(normalizePath(fx$lib))),
    sprintf("default_python=%s", shQuote(file.path(
      normalizePath(fx$root), "ExternBin", "conda", "envs", "rave-rpymat-conda-env"
    ))),
    'case "$*" in',
    "  *pkg_install_targets*)",
    paste0(
      "    printf 'RAVE_TARGET_LIBRARY=%s\\nRAVE_TARGET_PYTHON=%s\\nRAVE_TARGET_END\\n' ",
      '"${FAKE_RSCRIPT_LIBRARY-$default_library}" "${FAKE_RSCRIPT_PYTHON-$default_python}"'
    ),
    "    exit 0",
    "    ;;",
    "esac",
    if (!is.null(output)) sprintf("printf '%%s\\n' %s", shQuote(output)),
    "exit 0"
  ), path)
  Sys.chmod(path, "0755", use_umask = FALSE)
  structure(path, calls = calls)
}

# For each call: RAVE_PROFILE_PATH and RAVE_PROFILE_STRICT, "<unset>" when unset
fake_rscript_envs <- function(rscript) {
  envs <- sub("calls$", "envs", attr(rscript, "calls"))
  lapply(sort(list.files(envs, full.names = TRUE)), function(f) {
    stats::setNames(readLines(f), c("RAVE_PROFILE_PATH", "RAVE_PROFILE_STRICT"))
  })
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
