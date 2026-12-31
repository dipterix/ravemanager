# Shared fixtures for the `rave` command tests: nothing here touches the
# account's real RAVE folders (~/Library/Logs/RAVE and ~/Library/Application
# Support/RAVE on macOS, ~/.local/state/RAVE and ~/.local/share/RAVE on Linux,
# %LOCALAPPDATA%\RAVE and %APPDATA%\RAVE on Windows); every root is a
# temporary folder.

test_on_windows <- function() {
  identical(.Platform$OS.type, "windows")
}

# Whether the tests run on Linux, where RAVE's folders are the XDG ones
test_on_linux <- function() {
  identical(Sys.info()[["sysname"]], "Linux")
}

# Skips a test of what only Windows has
skip_if_not_windows <- function() {
  testthat::skip_if_not(test_on_windows(), "this is about Windows only")
}

# NOTE: OS-specific
# Skips a test that looks up, starts or stops processes on a system whose
# processes ravemanager's helpers do not know: they know macOS, Windows and
# Linux (R/system-helpers.R, "16. Processes")
skip_if_no_processes <- function() {
  testthat::skip_if_not(
    test_on_windows() || test_on_linux() || identical(Sys.info()[["sysname"]], "Darwin"),
    "the process helpers are for macOS, Windows and Linux"
  )
}

# Scratch homes are removed when the test R session ends
cli_test_homes <- new.env(parent = emptyenv())
reg.finalizer(cli_test_homes, function(e) {
  unlink(unlist(mget(ls(e), envir = e), use.names = FALSE), recursive = TRUE)
}, onexit = TRUE)

# tempfile(<pattern>), on Windows spelled as ravemanager spells paths: with
# "/", and with the temporary folder's long name (R's may be RUNNER~1)
temp_path <- function(pattern) {
  path <- tempfile(pattern)
  if (test_on_windows()) file.path(normalizePath(dirname(path), winslash = "/"), basename(path)) else path
}

cli_test_home <- function() {
  home <- temp_path("cli-home-")
  dir.create(home, recursive = TRUE)
  assign(basename(home), home, envir = cli_test_homes)
  home
}

# The environment variables that make `home` the account's home folder, for
# this R (withr's local_envvar()) or a child's `env`
home_vars <- function(home) {
  if (!test_on_windows()) {
    return(c(HOME = home))
  }
  home <- gsub("/", "\\", home, fixed = TRUE)
  c(USERPROFILE = home, LOCALAPPDATA = paste0(home, "\\AppData\\Local"), APPDATA = paste0(home, "\\AppData\\Roaming"))
}

# `code`, run by helpers that take this system for Windows, for macOS or for
# Linux. Only for helpers that put text together: the system itself stays what
# it is.
as_windows <- function(code) {
  testthat::with_mocked_bindings(code, on_windows = function(os = "windows") identical(os, "windows"),
                                 on_linux = function() FALSE, .package = "ravemanager")
}
as_macos <- function(code) {
  testthat::with_mocked_bindings(code, on_windows = function(os = "unix") identical(os, "windows"),
                                 on_linux = function() FALSE, .package = "ravemanager")
}
as_linux <- function(code) {
  testthat::with_mocked_bindings(code, on_windows = function(os = "unix") identical(os, "windows"),
                                 on_linux = function() TRUE, .package = "ravemanager")
}

# A Python that runs, which the stand-ins of `rave` need on Windows: the one
# RAVE_TEST_PYTHON names, else the one on PATH; without one the test is
# skipped. For one of a virtual environment, whose python.exe only starts
# another, it is that other: the pid of a stand-in is then its Python's.
test_python <- function() {
  python <- Sys.getenv("RAVE_TEST_PYTHON")
  if (!nzchar(python)) {
    python <- unname(Sys.which(if (test_on_windows()) "python" else "python3"))
  }
  if (is.null(test_pythons[[python]])) {
    code <- "import sys; print(getattr(sys, '_base_executable', None) or sys.executable)"
    found <- if (nzchar(python)) suppressWarnings(system2(python, c("-c", shQuote(code)), stdout = TRUE, stderr = FALSE))
    test_pythons[[python]] <- if (length(found) == 1L && file.exists(found)) normalizePath(found, winslash = "/") else ""
  }
  testthat::skip_if_not(nzchar(test_pythons[[python]]), "no Python (RAVE_TEST_PYTHON, or on PATH)")
  test_pythons[[python]]
}

# What test_python() found, by the name it was asked for
test_pythons <- new.env(parent = emptyenv())

# This R's library paths, as R_LIBS has them
r_libs_text <- function() {
  paste(.libPaths(), collapse = .Platform$path.sep)
}

# The environment variables of a test whose `rave` and R are processes of
# their own: `home` is the account's home folder, R_LIBS gives them this R's
# libraries, which a scratch home hides, and on Windows RAVE_PYTHON names the
# Python that runs fake_rave() and other stand-ins (rave_program())
child_vars <- function(home) {
  c(home_vars(home), R_LIBS = r_libs_text(), if (test_on_windows()) c(RAVE_PYTHON = test_python()))
}

# normalizePath() with "/" on Windows too, as ravemanager writes paths
true_path <- function(path, ...) {
  normalizePath(path, winslash = "/", ...)
}

# `folder` as PATH has it: with "\" on Windows
path_entry <- function(folder) {
  if (test_on_windows()) gsub("/", "\\", folder, fixed = TRUE) else folder
}

# `path` as a full path of this system: "/x" is "C:/x" on Windows
full <- function(path) {
  if (test_on_windows()) paste0("C:", path) else path
}

# Skips a test of file and folder modes (0664): Windows keeps rights in other
# ways
skip_if_no_folder_modes <- function() {
  testthat::skip_if(test_on_windows(), "Windows has no folder modes")
}

# Expects the file's or folder's mode `mode` ("664"), where there are modes
expect_mode <- function(path, mode) {
  if (test_on_windows()) testthat::succeed() else testthat::expect_identical(format(file.mode(path)), mode)
}

# How a message names the start of a full path ("starting with /")
path_start <- function() {
  if (test_on_windows()) "a drive, as in C:/" else "/"
}

# Makes `folder` one that this account cannot write files into, until the test
# that calls this ends or calls the function this gives. Skips the test for an
# account that can write anywhere (root). It does not keep a folder from being
# made, renamed or removed in there: on Windows an administrator's program may
# do that whatever the rights say, as those that Git Bash starts on GitHub do.
# keep_folder() is for that, and a path in a file, which no account can make.
lock_folder <- function(folder, env = parent.frame()) {
  if (test_on_windows()) {
    # *S-1-1-0 is everyone, in every language. The second rule is for what is
    # in the folder: Windows removes a file that may be removed itself,
    # whatever its folder says.
    rights <- function(...) {
      system2("icacls", c(shQuote(gsub("/", "\\", folder, fixed = TRUE)), ...), stdout = FALSE, stderr = FALSE)
    }
    rights("/deny", "*S-1-1-0:(WD,AD,DC)", "*S-1-1-0:(OI)(CI)(NP)(IO)(DE)")
    unlock <- function() rights("/remove:d", "*S-1-1-0")
  } else {
    Sys.chmod(folder, "0555", use_umask = FALSE)
    unlock <- function() Sys.chmod(folder, "0755", use_umask = FALSE)
  }
  asNamespace("withr")$defer(unlock(), envir = env)
  testthat::skip_if(file.access(folder, 2L) == 0L, "running as a user who can write anywhere")
  invisible(unlock)
}

# Makes `folder` one that cannot be removed, until the test that calls this
# ends or calls the function this gives: on Windows a file in it stays open,
# elsewhere the folder it is in is locked
keep_folder <- function(folder, env = parent.frame()) {
  if (!test_on_windows()) {
    return(lock_folder(dirname(folder), env))
  }
  open <- file(file.path(folder, "in use"), "w")
  release <- function() {
    if (!is.null(open)) {
      close(open)
      open <<- NULL
    }
  }
  asNamespace("withr")$defer(release(), envir = env)
  invisible(release)
}

# A program that has the file `path` for itself for `seconds`, on Windows: no
# other one can open it, as at the moment another file takes its place. Back
# once it has.
hold_alone <- function(path, seconds) {
  code <- c(
    "import ctypes, sys, time",
    "create = ctypes.WinDLL('kernel32').CreateFileW",
    "create.restype = ctypes.c_void_p",
    "handle = create(sys.argv[1], 0x80000000, 0, None, 3, 0, None)",
    "print('no' if handle == ctypes.c_void_p(-1).value else 'held', flush=True)",
    "time.sleep(float(sys.argv[2]))"
  )
  process <- asNamespace("processx")$process$new(
    test_python(), c("-I", "-c", paste(code, collapse = "\n"), path, seconds), stdout = "|"
  )
  process$poll_io(30000)
  if (!identical(process$read_output_lines(), "held")) {
    stop("cannot hold ", path)
  }
  process
}

# A program that prints `text`, whatever its arguments: <dir>/<name>, or
# <dir>/<name>.cmd on Windows, which runs no file without an extension. Gives
# its path.
echo_program <- function(text, name, dir = tempdir()) {
  if (test_on_windows()) {
    path <- file.path(dir, paste0(name, ".cmd"))
    writeLines(c("@echo off", paste("echo", text)), path)
  } else {
    path <- file.path(dir, name)
    writeLines(c("#!/bin/sh", paste("echo", shQuote(text))), path)
    Sys.chmod(path, "0755", use_umask = FALSE)
  }
  path
}

# A stand-in for bin/rave that prints `Usage: test`, in a temporary file
usage_script <- function() {
  echo_program("Usage: test", basename(tempfile("rave-script-")))
}

# The site-packages folder of the conda environment in the folder `env`
env_site_packages <- function(env) {
  if (test_on_windows()) file.path(env, "Lib", "site-packages") else file.path(env, "lib", "python3.11", "site-packages")
}

# Kills a process, and its process group when it leads one (on Windows, the
# processes it started). Tests call
# `on.exit(kill_process_group(pid), add = TRUE)` for every child they start.
kill_process_group <- function(pid) {
  if (test_on_windows()) {
    system2("taskkill", c("/T", "/F", "/PID", pid), stdout = FALSE, stderr = FALSE)
    return(invisible())
  }
  system2("/bin/kill", c("-KILL", "--", paste0("-", pid)), stdout = FALSE, stderr = FALSE)
  system2("/bin/kill", c("-KILL", pid), stdout = FALSE, stderr = FALSE)
  invisible()
}

# Suspends the process `pid`: it does nothing more until it is killed.
# Windows suspends a process thread by thread, and ps gives up when one of
# them ends meanwhile, so it gets a few tries.
suspend_process <- function(pid) {
  if (!test_on_windows()) {
    return(invisible(system2("/bin/kill", c("-STOP", pid))))
  }
  ps <- asNamespace("ps")
  for (try in 1:40) {
    problem <- tryCatch({
      ps$ps_suspend(ps$ps_handle(as.integer(pid)))
      NULL
    }, error = identity)
    if (is.null(problem)) {
      return(invisible())
    }
    Sys.sleep(0.05)
  }
  stop(problem)
}

# A pkg profile (one with build/root) whose folders all live under `root`.
# Its R data folder, the one every account shares under its share_root, has
# RAVE's pipelines folder, as after an install: a session can start with it.
# `pipelines = FALSE` leaves that folder out.
make_test_profile <- function(root, name = "installer.dcf", extra = list(),
                                  runtime = file.path(root, "runtime", "{user_md5}"), pipelines = TRUE) {
  share_root <- file.path(root, "share")
  dir.create(share_root, recursive = TRUE, showWarnings = FALSE)
  if (pipelines) {
    dir.create(file.path(share_root, "UserPreferences", "shared", "data", "R", "raveio", "rave-pipelines"),
               recursive = TRUE, showWarnings = FALSE)
  }
  fields <- c(
    "build/root" = root,
    "paths/share_root" = share_root,
    "paths/runtime_root" = runtime,
    "paths/data" = file.path(root, "data"),
    "paths/raw" = file.path(root, "raw"),
    "paths/bids" = file.path(root, "bids")
  )
  for (key in names(extra)) {
    fields[[key]] <- extra[[key]]
  }
  # the build record `profile_problems()` looks for
  minor <- sprintf("%s.%s", R.version$major, strsplit(R.version$minor, ".", fixed = TRUE)[[1]][[1]])
  write.dcf(
    data.frame(BuildId = "2026.12.1", RVersion = paste(R.version$major, R.version$minor, sep = "."),
               RMinor = minor, stringsAsFactors = FALSE),
    file.path(root, "BUILD")
  )
  path <- file.path(root, name)
  record <- matrix(unname(fields), nrow = 1, dimnames = list(NULL, names(fields)))
  write.dcf(record, path, width = 10000, keep.white = names(fields))
  path
}

# Starts `Rscript -e <marker comment> -e <code>` in a process group of its own
# (Windows has none) and returns its pid once `code` has written it to a file.
# The caller must kill it: `on.exit(kill_process_group(pid), add = TRUE)`.
spawn_marked_r <- function(code, marker = NULL) {
  pidfile <- tempfile("pid-")
  code <- paste0("writeLines(as.character(Sys.getpid()), ", deparse(pidfile), "); ", code)
  args <- c(if (length(marker)) c("-e", shQuote(paste("#", marker))), "-e", shQuote(code))
  if (test_on_windows()) {
    system2(ravemanager:::rscript_program(), args, wait = FALSE, stdout = FALSE, stderr = FALSE)
  } else {
    system2("/usr/bin/perl", c("-e", shQuote("setpgrp(0,0); exec @ARGV"), file.path(R.home("bin"), "Rscript"), args),
            wait = FALSE, stdout = FALSE, stderr = FALSE)
  }
  for (i in seq_len(300)) {
    if (file.exists(pidfile)) {
      pid <- suppressWarnings(as.integer(readLines(pidfile, warn = FALSE)))
      if (length(pid) == 1 && !is.na(pid)) {
        break
      }
    }
    Sys.sleep(0.1)
  }
  testthat::expect_true(file.exists(pidfile))
  pid <- as.integer(readLines(pidfile, warn = FALSE))
  pid
}

# A port nothing listens on: this R can listen on it, and nothing takes a
# connection at 127.0.0.1 there. The second check is needed on macOS, where
# serverSocket() (all addresses) also succeeds on a port that another
# program listens on at 127.0.0.1 only; connections to 127.0.0.1 then reach
# that program.
free_port <- function() {
  accepts <- function(port) {
    con <- tryCatch(
      suppressWarnings(socketConnection("127.0.0.1", port, open = "r+b", blocking = TRUE, timeout = 1)),
      error = function(e) NULL
    )
    if (is.null(con)) {
      return(FALSE)
    }
    close(con)
    TRUE
  }
  for (i in 1:50) {
    port <- sample(30000:60000, 1)
    ok <- tryCatch({
      srv <- serverSocket(port)
      close(srv)
      TRUE
    }, error = function(e) FALSE)
    if (ok && !accepts(port)) {
      return(port)
    }
  }
  stop("no free port")
}

# R code for a child that answers every request with `HTTP/1.0 200`, once it has
# read all of it (closed before that, Windows may drop the answer)
http_server_code <- function(port) {
  sprintf(paste0(
    "srv <- serverSocket(%d); repeat { con <- socketAccept(srv, blocking = TRUE, open = 'r+'); ",
    "try(while (any(nzchar(readLines(con, n = 1)))) NULL, silent = TRUE); ",
    "try({ writeLines(c('HTTP/1.0 200 OK', ''), con, sep = '\\r\\n'); flush(con) }, silent = TRUE); ",
    "close(con) }"
  ), port)
}

# Writes `<dir>/rave`, a bash stand-in for bin/rave (mode 755), and returns
# its path. On Windows it is `<dir>/rave.py`, made from cli/fake_rave.py,
# which must do the same with its words:
# - `--log <file>` first: appends `# command: rave <words>` (the words after
#   the file, as bin/rave's run_logged() writes them), runs itself without
#   --log with its output appended, then appends `# finished <time>, exit
#   status <n>, <s> s`; `start` instead execs itself with its output
#   appended, as bin/rave does;
# - `--profile=<p>` is dropped;
# - `session new`: prints a new id, session-<yymmdd>-<HHMMSS>-UTC-<4 of
#   A-Z0-9>, also into the file RAVE_SESSION_ID_FILE names, makes
#   $FAKE_RAVE_SESSION_ROOT/<id>/ when that variable is set, and exits
#   ${FAKE_RAVE_NEW_STATUS:-0};
# - `start --session <id> --host <h> --port <n> --no-browser`: execs
#   `Rscript --no-init-file -e "# rave-pkg-start:test" -e
#   "<http_server_code(n)>" --args start --session <id>`, an R that looks
#   like a RAVE session; with FAKE_RAVE_START=exit it exits 3, =silent runs
#   the marked R without listening (for 5 minutes, should its test not stop
#   it), =nomarker runs the server without the marker line. On Windows, which
#   has no exec, that R is its child. First, with --new-session (anywhere
#   after `start`), it exits ${FAKE_RAVE_NEW_STATUS} when that is set and not
#   0, and with FAKE_RAVE_SESSION_ROOT set, it prints `Session [<id>] already
#   exists` and exits 1 when $FAKE_RAVE_SESSION_ROOT/<id> is there, else
#   makes that folder; then it adds $FAKE_RAVE_WARN, when set, as a line to
#   the file RAVE_WARNING_FILE names, as bin/rave adds the warnings of `rave
#   start` there, and writes RAVE_SESSION_OWNER, as it got it, to the file
#   $FAKE_RAVE_ENV_FILE names, when set;
# - any other words: appends them to $FAKE_RAVE_TRACE when set, prints `ran
#   <words>`, sleeps ${FAKE_RAVE_SLEEP:-0} s and exits ${FAKE_RAVE_STATUS:-0}.
fake_rave <- function(dir) {
  rscript <- ravemanager:::rscript_program()
  server <- sub("serverSocket(0)", "serverSocket(@PORT@)", http_server_code(0L), fixed = TRUE)
  if (test_on_windows()) {
    path <- file.path(dir, "rave.py")
    code <- readLines(testthat::test_path("fake_rave.py"))
    code <- sub("@RSCRIPT@", rscript, code, fixed = TRUE)
    writeLines(sub("@SERVER@", server, code, fixed = TRUE), path)
    return(path)
  }
  path <- file.path(dir, "rave")
  writeLines(c(
    "#!/bin/bash",
    "# A stand-in for bin/rave, written by fake_rave() (installer/tests/common/helper-cli.R)",
    paste0("rscript=", shQuote(rscript)),
    paste0("server=", shQuote(server)),
    "marker='# rave-pkg-start:test'",
    "iso_now() {",
    "  local now",
    "  now=$(date +%Y-%m-%dT%H:%M:%S%z)",
    "  printf '%s:%s\\n' \"${now%??}\" \"${now: -2}\"",
    "}",
    "if [ \"${1:-}\" = --log ]; then",
    "  log=\"$2\"",
    "  shift 2",
    "  mkdir -p \"$(dirname \"$log\")\"",
    "  printf '# command: rave %s\\n' \"$*\" >>\"$log\"",
    "  for word in \"$@\"; do",
    "    case \"$word\" in",
    "      --profile=*) ;;",
    "      start) exec \"$0\" \"$@\" >>\"$log\" 2>&1 ;;",
    "      *) break ;;",
    "    esac",
    "  done",
    "  SECONDS=0",
    "  \"$0\" \"$@\" >>\"$log\" 2>&1",
    "  status=$?",
    "  [ -z \"$(tail -c 1 \"$log\")\" ] || printf '\\n' >>\"$log\"",
    "  printf '# finished %s, exit status %d, %d s\\n' \"$(iso_now)\" \"$status\" \"$SECONDS\" >>\"$log\"",
    "  exit \"$status\"",
    "fi",
    "words=()",
    "for word in \"$@\"; do",
    "  case \"$word\" in",
    "    --profile=*) ;;",
    "    *) words+=(\"$word\") ;;",
    "  esac",
    "done",
    "set -- ${words[@]+\"${words[@]}\"}",
    "if [ \"${1:-}\" = session ] && [ \"${2:-}\" = new ]; then",
    "  chars=ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789",
    "  id=\"session-$(date -u +%y%m%d-%H%M%S)-UTC-\"",
    "  for i in 1 2 3 4; do id=\"$id${chars:$((RANDOM % 36)):1}\"; done",
    "  echo \"$id\"",
    "  [ -z \"${RAVE_SESSION_ID_FILE:-}\" ] || echo \"$id\" >\"$RAVE_SESSION_ID_FILE\"",
    "  [ -z \"${FAKE_RAVE_SESSION_ROOT:-}\" ] || mkdir -p \"$FAKE_RAVE_SESSION_ROOT/$id\"",
    "  exit \"${FAKE_RAVE_NEW_STATUS:-0}\"",
    "fi",
    "if [ \"${1:-}\" = start ]; then",
    "  shift",
    "  session=\"\"",
    "  port=\"\"",
    "  new=\"\"",
    "  while [ $# -gt 0 ]; do",
    "    case \"$1\" in",
    "      --new-session) new=1 ;;",
    "      --session) session=\"${2:-}\"; shift ;;",
    "      --port) port=\"${2:-}\"; shift ;;",
    "      --host) shift ;;",
    "    esac",
    "    [ $# -eq 0 ] || shift",
    "  done",
    "  # --new-session makes the session's folder, as ravedash::new_session(session_id = ) does,",
    "  # and fails for a session that is there already",
    "  if [ -n \"$new\" ]; then",
    "    [ \"${FAKE_RAVE_NEW_STATUS:-0}\" = 0 ] || exit \"$FAKE_RAVE_NEW_STATUS\"",
    "    if [ -n \"${FAKE_RAVE_SESSION_ROOT:-}\" ]; then",
    "      [ ! -e \"$FAKE_RAVE_SESSION_ROOT/$session\" ] || { echo \"Session [$session] already exists\"; exit 1; }",
    "      mkdir -p \"$FAKE_RAVE_SESSION_ROOT/$session\"",
    "    fi",
    "  fi",
    "  if [ -n \"${FAKE_RAVE_WARN:-}\" ] && [ -n \"${RAVE_WARNING_FILE:-}\" ]; then",
    "    printf '%s\\n' \"$FAKE_RAVE_WARN\" >>\"$RAVE_WARNING_FILE\"",
    "  fi",
    "  [ -z \"${FAKE_RAVE_ENV_FILE:-}\" ] || printf '%s\\n' \"${RAVE_SESSION_OWNER-<unset>}\" >\"$FAKE_RAVE_ENV_FILE\"",
    "  case \"${FAKE_RAVE_START:-}\" in",
    "    exit) exit 3 ;;",
    "    silent) exec \"$rscript\" --no-init-file -e \"$marker\" -e 'Sys.sleep(300)' --args start --session \"$session\" ;;",
    "    nomarker) exec \"$rscript\" --no-init-file -e \"${server//@PORT@/$port}\" --args start --session \"$session\" ;;",
    "  esac",
    "  exec \"$rscript\" --no-init-file -e \"$marker\" -e \"${server//@PORT@/$port}\" --args start --session \"$session\"",
    "fi",
    "[ -z \"${FAKE_RAVE_TRACE:-}\" ] || echo \"$*\" >>\"$FAKE_RAVE_TRACE\"",
    "echo \"ran $*\"",
    "sleep \"${FAKE_RAVE_SLEEP:-0}\"",
    "exit \"${FAKE_RAVE_STATUS:-0}\""
  ), path)
  Sys.chmod(path, "755", use_umask = FALSE)
  path
}

# R code that makes `ns` this package's namespace in a child R: the source
# tree's code through pkgload when the tests run from a checkout
# (test_file(load_package = "source"), devtools::test()), else the installed
# package with this R's library paths (R CMD check)
child_package_code <- function() {
  path <- getNamespaceInfo(asNamespace("ravemanager"), "path")
  if (length(list.files(file.path(path, "R"), pattern = "[.][Rr]$"))) {
    testthat::skip_if_not_installed("pkgload")
    return(sprintf(
      "ns <- asNamespace('pkgload')$load_all(%s, quiet = TRUE, helpers = FALSE, attach_testthat = FALSE)$env",
      deparse(path)
    ))
  }
  sprintf(".libPaths(%s); ns <- asNamespace('ravemanager')", paste(deparse(.libPaths()), collapse = ""))
}

# A 1 x 1 PNG picture
tiny_png <- function() {
  asNamespace("jsonlite")$base64_dec(paste0(
    "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6",
    "kgAAAABJRU5ErkJggg=="
  ))
}

# A comment as shidashi and a RAVE module save it: `<root>/<session>/<id>/`
# with meta.json, context.md, screenshot.png, one figure, one table of 25
# rows and pipeline-settings.yaml (`settings`, also in the record; NULL for a
# comment of a module that saves none). `meta` changes or adds fields of the
# record. Returns the folder.
make_test_comment <- function(root, session = "session-261222-103441-EST-S6BX",
                              id = "comment-261222T113332-bksp", text = "This electrode (ch14) looks hot!",
                              tags = character(), module = "power_explorer", author = "alice",
                              settings = list(project_name = "demo", subject_code = "DemoSubject"),
                              meta = list()) {
  jsonlite <- asNamespace("jsonlite")
  folder <- file.path(root, session, id)
  dir.create(file.path(folder, "figures"), recursive = TRUE)
  dir.create(file.path(folder, "tables"))
  writeBin(tiny_png(), file.path(folder, "screenshot.png"))
  writeBin(tiny_png(), file.path(folder, "figures", "figure-01-power_explorer-brain_viewer.png"))
  utils::write.csv(
    data.frame(Electrode = 1:25, Label = paste0("ch|", 1:25), check.names = FALSE),
    file.path(folder, "tables", "table-01-electrodes.csv"), row.names = FALSE
  )
  record <- list(
    id = id, author = author, created_at = "2026-12-22T11:33:32-05:00", updated_at = "2026-12-22T11:33:32-05:00",
    module_id = module, session_token = "nd20mumsotzzvwhf", digest = "4272015ad3d2004fb103052eb168fcda",
    comment = text, tags = as.list(tags), developer_context = "- **Pipeline:** power_explorer",
    selection_preview = "Brain Viewers Results Viewer",
    context = list(module_id = module, module_label = "Power Explorer", session_token = "nd20mumsotzzvwhf",
                   url_search = paste0("?module=", module), theme = "light", card_title = "Brain Viewers"),
    anchor = list(mode = "element", css_selector = "div[data-title=\"Brain Viewers\"]"),
    shiny_elements = list(
      inputs = list(
        list(dom_id = "power_explorer-brain_viewers", input_id = "brain_viewers", relation = "contains",
             label = "Active tab of the 'Brain Viewers' card", value = "Results Viewer"),
        list(dom_id = "power_explorer-electrodes", input_id = "electrode_text", relation = "contains",
             label = "", value = list("13-16", "24"))
      ),
      outputs = list(
        list(dom_id = "power_explorer-brain_viewer", output_id = "brain_viewer", relation = "contains",
             label = "threeBrain::renderBrain({ <b>x</b> })", recalculating = FALSE, has_error = FALSE),
        list(dom_id = "power_explorer-over_time", output_id = "over_time", relation = "intersects",
             label = "", recalculating = FALSE, has_error = TRUE)
      )
    ),
    inputs = list(electrode_text = "13-16,24"), extra_root_inputs = list(), table_previews = list(),
    files = list(
      meta = "meta.json", screenshot = "screenshot.png",
      figures = list("figures/figure-01-power_explorer-brain_viewer.png"),
      tables = list("tables/table-01-electrodes.csv")
    )
  )
  if (length(settings)) {
    writeLines(sprintf("%s: %s", names(settings), vapply(settings, as.character, "")),
               file.path(folder, "pipeline-settings.yaml"))
    record$files$pipeline_settings <- "pipeline-settings.yaml"
    record$pipeline_name <- module
    record$pipeline_settings <- settings
  }
  for (name in names(meta)) {
    record[[name]] <- meta[[name]]
  }
  writeLines(as.character(jsonlite$toJSON(record, auto_unbox = TRUE, null = "null", pretty = TRUE)),
             file.path(folder, "meta.json"))
  writeLines(c("---", paste("id:", id), "---", "", "# Comment"), file.path(folder, "context.md"))
  folder
}
