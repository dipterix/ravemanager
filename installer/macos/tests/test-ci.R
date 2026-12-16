# Tests for the CI of the RAVE installer for macOS: the scripts in
# installer/macos/ci/, the workflows .github/workflows/macos-installer.yaml
# and macos-installer-tests.yaml, the env blocks and action versions of every
# workflow, and that git ignores no file CI needs. Run from the repository
# root:
# env -u TEST_INSTALLATION Rscript -e 'testthat::test_file("installer/macos/tests/test-ci.R", stop_on_failure = TRUE)'
#
# Offline, and no test runs a CI script: those install the pkg, add an
# account and change the firewall, and run on GitHub's runners only. The tests
# read the scripts and the workflows, check their bash with bash -n, and run
# the functions of ci/lib.sh that only read text, in an environment that has
# only PATH, HOME and the variables a test gives (so GitHub's own variables
# never reach them, even when these tests run on a runner).

library(testthat)

ci_test_installer <- local({
  here <- tryCatch(testthat::test_path(), error = function(e) ".")
  candidates <- c(file.path(here, ".."), file.path("installer", "macos"), "..")
  found <- candidates[file.exists(file.path(candidates, "ci", "lib.sh")) &
                        file.exists(file.path(candidates, "tests", "test-ci.R"))]
  if (!length(found)) {
    stop("Cannot find installer/macos; run the tests from the repository root")
  }
  normalizePath(found[[1]])
})

ci_test_checkout <- normalizePath(file.path(ci_test_installer, "..", ".."))
ci_test_ci <- file.path(ci_test_installer, "ci")
ci_test_workflow <- file.path(ci_test_checkout, ".github", "workflows", "macos-installer.yaml")
ci_test_tests_workflow <- file.path(ci_test_checkout, ".github", "workflows",
                                    "macos-installer-tests.yaml")
ci_test_workflows <- list.files(file.path(ci_test_checkout, ".github", "workflows"),
                                pattern = "[.]ya?ml$", full.names = TRUE)
ci_test_stages <- c("r", "library", "assets", "pandoc", "python", "nodejs", "info", "check",
                    "app", "buildtools", "sign", "pkg", "notarize")
# The build job's secrets (the certificates), then job notarize's (the
# notary key)
ci_test_signing_secrets <- c("MACOS_DEVID_APP_P12", "MACOS_DEVID_INSTALLER_P12", "MACOS_P12_PASSWORD")
ci_test_notary_secrets <- c("NOTARY_KEY_P8", "NOTARY_KEY_ID", "NOTARY_ISSUER_ID")
ci_test_secrets <- c(ci_test_signing_secrets, ci_test_notary_secrets)
# The dead proxy's variables. GitHub takes env names case-insensitively, so an
# env block can hold one spelling of each: these, which the run block also
# exports in upper case.
ci_test_proxies <- c("http_proxy", "https_proxy", "all_proxy")

ci_test_or <- function(x, y) if (is.null(x)) y else x

# Runs bash code after sourcing ci/lib.sh, under set -euo pipefail as the CI
# scripts run, with only PATH, HOME and the given NAME=value variables.
# Returns the exit status and the output (stdout and stderr).
ci_test_bash <- function(code, env = character()) {
  script <- tempfile("ci-test-", fileext = ".sh")
  on.exit(unlink(script), add = TRUE)
  writeLines(c("set -euo pipefail", sprintf("source %s", shQuote(file.path(ci_test_ci, "lib.sh"))),
               code), script)
  output <- suppressWarnings(system2(
    "/usr/bin/env",
    c("-i", "PATH=/usr/bin:/bin:/usr/sbin:/sbin", shQuote(paste0("HOME=", tempdir())),
      if (length(env)) shQuote(env), "/bin/bash", shQuote(script)),
    stdout = TRUE, stderr = TRUE
  ))
  status <- attr(output, "status")
  list(status = if (is.null(status)) 0L else as.integer(status), output = output)
}

# A workflow, read with the yaml package. YAML 1.1 reads the key "on" as
# TRUE, so the triggers are under "on" or "TRUE". The yaml package reads a
# lone "." (docker-builder.yaml's `context: .`) as a number, NA, with a
# warning that says nothing about the workflow; that warning is dropped.
ci_test_read_workflow <- function(path) {
  workflow <- withCallingHandlers(yaml::read_yaml(path), warning = function(w) {
    if (grepl(". is not a real", conditionMessage(w), fixed = TRUE)) invokeRestart("muffleWarning")
  })
  workflow$triggers <- ci_test_or(workflow[["on"]], workflow[["TRUE"]])
  workflow
}

# The run blocks of a workflow: job, step name, step id and the bash
ci_test_runs <- function(workflow) {
  runs <- list()
  for (job in names(workflow$jobs)) {
    for (step in workflow$jobs[[job]]$steps) {
      if (!is.null(step$run)) {
        runs[[length(runs) + 1L]] <- list(job = job, name = ci_test_or(step$name, ""),
                                          id = ci_test_or(step$id, ""), run = step$run)
      }
    }
  }
  runs
}

# What is wrong in a workflow's run blocks: bash that bash -n refuses (each
# ${{ ... }} expression replaced by a word first), files under
# installer/macos that this checkout does not have (a path with * must match
# at least one file), and stages that build.sh does not have (in
# --stages <list> and stages=<list>)
ci_test_run_problems <- function(workflow) {
  problems <- character()
  for (step in ci_test_runs(workflow)) {
    where <- sprintf("job %s, step '%s'", step$job, step$name)
    bash <- tempfile("ci-run-", fileext = ".sh")
    writeLines(gsub("\\$\\{\\{[^}]*\\}\\}", "EXPRESSION", step$run), bash)
    output <- suppressWarnings(system2("/bin/bash", c("-n", shQuote(bash)), stdout = TRUE,
                                       stderr = TRUE))
    unlink(bash)
    if (!is.null(attr(output, "status"))) {
      problems <- c(problems, sprintf("%s: bash -n: %s", where, paste(output, collapse = " ")))
    }
    paths <- unique(regmatches(step$run, gregexpr("installer/macos/[A-Za-z0-9._/*-]+",
                                                  step$run))[[1]])
    for (path in paths) {
      if (!length(Sys.glob(file.path(ci_test_checkout, path)))) {
        problems <- c(problems, sprintf("%s: no such file: %s", where, path))
      }
    }
    lists <- regmatches(step$run, gregexpr("(--stages[ =]|stages=)[\"']?[a-z,]+",
                                           step$run))[[1]]
    for (stage_list in lists) {
      stages <- strsplit(sub("^(--stages[ =]|stages=)[\"']?", "", stage_list), ",")[[1]]
      unknown <- setdiff(stages[nzchar(stages)], ci_test_stages)
      if (length(unknown)) {
        problems <- c(problems, sprintf("%s: unknown stages: %s", where,
                                        paste(unknown, collapse = ", ")))
      }
    }
  }
  problems
}

# The env blocks of a workflow (its own, each job's, each step's), each with
# where it is
ci_test_envs <- function(workflow) {
  envs <- list(list(where = "the workflow", env = workflow$env))
  for (job in names(workflow$jobs)) {
    envs[[length(envs) + 1L]] <- list(where = sprintf("job %s", job), env = workflow$jobs[[job]]$env)
    for (step in workflow$jobs[[job]]$steps) {
      envs[[length(envs) + 1L]] <- list(
        where = sprintf("job %s, step '%s'", job, ci_test_or(step$name, ci_test_or(step$uses, ""))),
        env = step$env
      )
    }
  }
  envs
}

# The names an env block sets twice when case is ignored. GitHub compares env
# names so, and refuses the whole workflow when a block has two of them
# ("'HTTP_PROXY' is already defined"); the yaml package keeps both.
ci_test_env_clashes <- function(workflow) {
  clashes <- character()
  for (block in ci_test_envs(workflow)) {
    lower <- tolower(names(block$env))
    twice <- unique(lower[duplicated(lower)])
    if (length(twice)) {
      clashes <- c(clashes, sprintf("%s: %s", block$where, paste(twice, collapse = ", ")))
    }
  }
  clashes
}

# Every action and reusable workflow a workflow uses (a job's uses, and its
# steps')
ci_test_uses <- function(workflow) {
  uses <- character()
  for (job in workflow$jobs) {
    uses <- c(uses, job$uses, unlist(lapply(job$steps, function(step) step$uses)))
  }
  uses
}

# The names of the artifacts a job's steps upload or download (actions/
# upload-artifact, actions/download-artifact, whatever their version)
ci_test_artifacts <- function(job, kind = c("upload", "download")) {
  action <- sprintf("actions/%s-artifact@", match.arg(kind))
  steps <- Filter(function(step) startsWith(ci_test_or(step$uses, ""), action), job$steps)
  vapply(steps, function(step) ci_test_or(step$with$name, ""), "")
}

# The secrets a job names
ci_test_job_secrets <- function(job) {
  text <- yaml::as.yaml(job)
  unique(sub("secrets.", "", regmatches(text, gregexpr("secrets[.][A-Z0-9_]+", text))[[1]],
             fixed = TRUE))
}

# The files and folders under installer/ that git ignores in the checkout
# `dir`, except the build folder installer/macos/build/ and Finder's .DS_Store
# files. CI builds from a git checkout, which lacks every ignored file.
ci_test_ignored <- function(dir) {
  ignored <- system2("git", c("-C", shQuote(dir), "ls-files", "--others", "--ignored",
                              "--exclude-standard", "--directory", "--", "installer/"),
                     stdout = TRUE)
  ignored[!startsWith(ignored, "installer/macos/build/") & !grepl("(^|/)[.]DS_Store$", ignored)]
}

# A CI script's lines without comments and blank lines, trimmed, as one text
ci_test_code <- function(script) {
  lines <- trimws(readLines(file.path(ci_test_ci, script)))
  paste(lines[nzchar(lines) & !startsWith(lines, "#")], collapse = "\n")
}

# ravemanager:::session_id_pattern, read from this checkout's
# R/launcher-sessions.R (the installed ravemanager may be older)
ci_test_session_id_pattern <- function() {
  for (expr in parse(file.path(ci_test_checkout, "R", "launcher-sessions.R"), keep.source = FALSE)) {
    if (is.call(expr) && identical(expr[[1]], as.name("<-")) &&
        identical(expr[[2]], as.name("session_id_pattern"))) {
      return(eval(expr[[3]], baseenv()))
    }
  }
  stop("R/launcher-sessions.R has no session_id_pattern")
}

# The CI cache's folders and files, inside the build folder
# (installer/macos/README.md, "CI cache")
ci_test_cache_paths <- paste0("${{ runner.temp }}/rave-installer/", c(
  "cran/*.pkg", "downloads/pandoc-*.zip", "downloads/node-v*-darwin-arm64.tar.gz",
  "downloads/Miniforge3-*-MacOSX-arm64.sh", "downloads/templates", "downloads/macos-libs",
  "downloads/tools", "roots/build/library", "roots/conda", "state/python.dcf"
))

# ---- The checkout ----------------------------------------------------------------

test_that("git ignores nothing under installer/ but the build folder, so CI's checkout has every file", {
  # A .gitignore line `build/` once hid scripts/build/ as well: CI's pkg went
  # out without the build component's scripts (run 49161971127)
  skip_if(!nzchar(Sys.which("git")), "git is not installed")
  top <- suppressWarnings(system2("git", c("-C", shQuote(ci_test_checkout), "rev-parse", "--show-toplevel"),
                                  stdout = TRUE, stderr = FALSE))
  skip_if(!length(top) || !identical(normalizePath(top[[1]], mustWork = FALSE), ci_test_checkout),
          "not a git checkout")
  expect_identical(ci_test_ignored(ci_test_checkout), character())
})

# ---- The scripts -----------------------------------------------------------------

test_that("every CI script passes bash -n, and all but lib.sh first stop outside GitHub's runners", {
  scripts <- list.files(ci_test_ci, pattern = "[.]sh$", full.names = TRUE)
  expect_setequal(basename(scripts), c("lib.sh", "setup-signing.sh", "test-install.sh",
                                       "test-official-rave.sh", "test-other-r.sh",
                                       "test-replace.sh"))
  for (script in scripts) {
    output <- suppressWarnings(system2("/bin/bash", c("-n", shQuote(script)), stdout = TRUE,
                                       stderr = TRUE))
    expect_null(attr(output, "status"),
                label = sprintf("bash -n %s (%s)", basename(script), paste(output, collapse = " ")))
  }
  # Nothing runs before ci_require_runner: the first commands of each script
  first <- c("set -euo pipefail",
             'here=$(cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)',
             'source "$here/lib.sh"',
             "ci_require_runner")
  for (script in scripts[basename(scripts) != "lib.sh"]) {
    lines <- trimws(readLines(script))
    lines <- lines[nzchar(lines) & !startsWith(lines, "#")]
    expect_identical(utils::head(lines, 4L), first, label = basename(script))
  }
})

test_that("ci_require_runner lets the scripts go on only on GitHub's own runners", {
  refusals <- list(character(), "GITHUB_ACTIONS=true",
                   c("GITHUB_ACTIONS=true", "RUNNER_ENVIRONMENT=self-hosted"),
                   c("GITHUB_ACTIONS=false", "RUNNER_ENVIRONMENT=github-hosted"),
                   "RUNNER_ENVIRONMENT=github-hosted")
  for (env in refusals) {
    result <- ci_test_bash(c("ci_require_runner", "echo went on"), env)
    expect_identical(result$status, 1L, label = paste(c("status with", env), collapse = " "))
    expect_true(any(grepl("it runs only on GitHub's own runners", result$output, fixed = TRUE)))
    expect_false(any(grepl("went on", result$output, fixed = TRUE)))
  }
  result <- ci_test_bash(c("ci_require_runner", "echo went on"),
                         c("GITHUB_ACTIONS=true", "RUNNER_ENVIRONMENT=github-hosted"))
  expect_identical(result$status, 0L)
  expect_identical(result$output, "went on")
})

test_that("ci_identity_name finds the first valid identity of each kind in security find-identity -v", {
  identities <- c(
    '  1) 0123456789ABCDEF0123456789ABCDEF01234567 "Developer ID Application: Expired Lab (OLD0000000)" (CSSMERR_TP_CERT_EXPIRED)',
    '  2) 1111111111111111111111111111111111111111 "Apple Development: Jane Doe (Z9Y8X7W6V5)"',
    '  3) 2222222222222222222222222222222222222222 "Developer ID Application: Brain Lab (Penn) (ABCDE12345)"',
    '  4) 3333333333333333333333333333333333333333 "Developer ID Installer: Brain Lab (Penn) (ABCDE12345)"',
    '  5) 4444444444444444444444444444444444444444 "Developer ID Application: Other Team (FGHIJ67890)"',
    "     5 valid identities found"
  )
  name_of <- function(kind, lines) {
    text <- tempfile("identities-")
    on.exit(unlink(text), add = TRUE)
    writeLines(lines, text)
    result <- ci_test_bash(sprintf('ci_identity_name %s "$(cat %s)"', shQuote(kind), shQuote(text)))
    expect_identical(result$status, 0L)
    paste(result$output, collapse = "\n")
  }
  expect_identical(name_of("Developer ID Application", identities),
                   "Developer ID Application: Brain Lab (Penn) (ABCDE12345)")
  expect_identical(name_of("Developer ID Installer", identities),
                   "Developer ID Installer: Brain Lab (Penn) (ABCDE12345)")
  expect_identical(name_of("Developer ID Application", identities[c(1, 2, 6)]), "")
  expect_identical(name_of("Developer ID Installer", identities[c(1, 2, 3, 6)]), "")
})

test_that("ci_expect_refusal passes only a command that fails with the text, and ci_build_fact reads BUILD", {
  result <- ci_test_bash(
    r"(ci_expect_refusal "needs an administrator" /bin/sh -c 'echo "It needs an administrator"; exit 1')"
  )
  expect_identical(result$status, 0L)
  expect_true(any(grepl('ok: refused, with "needs an administrator"', result$output, fixed = TRUE)))

  result <- ci_test_bash(
    r"(ci_expect_refusal "needs an administrator" /bin/sh -c 'echo "It needs an administrator"; exit 0')"
  )
  expect_identical(result$status, 1L)
  expect_true(any(grepl("::error::Expected this to fail", result$output, fixed = TRUE)))

  result <- ci_test_bash(
    r"(ci_expect_refusal "needs an administrator" /bin/sh -c 'echo "Something else"; exit 1')"
  )
  expect_identical(result$status, 1L)
  expect_true(any(grepl('::error::Expected "needs an administrator"', result$output, fixed = TRUE)))

  build <- tempfile("BUILD-")
  on.exit(unlink(build), add = TRUE)
  writeLines(c("BuildId: 2026.12.0", "RVersion: 4.6.2", "RMinor: 4.6"), build)
  result <- ci_test_bash(sprintf("ci_build_fact RMinor %1$s; ci_build_fact BuildId %1$s; ci_build_fact Missing %1$s; echo end",
                                 shQuote(build)))
  expect_identical(result$output, c("4.6", "2026.12.0", "end"))
})

test_that("ci_untick writes choice changes that untick choices, as installer -applyChoiceChangesXML reads them", {
  skip_if_not_installed("jsonlite")
  xml <- tempfile("choices-", fileext = ".xml")
  on.exit(unlink(xml), add = TRUE)
  result <- ci_test_bash(sprintf("ci_untick %s org.rave-ieeg.rave.python org.rave-ieeg.rave.nodejs",
                                 shQuote(xml)))
  expect_identical(result$status, 0L)
  lint <- suppressWarnings(system2("/usr/bin/plutil", c("-lint", shQuote(xml)), stdout = TRUE, stderr = TRUE))
  expect_null(attr(lint, "status"), label = paste(lint, collapse = " "))
  json <- system2("/usr/bin/plutil", c("-convert", "json", "-o", "-", shQuote(xml)), stdout = TRUE)
  changes <- jsonlite::fromJSON(paste(json, collapse = ""), simplifyVector = FALSE)
  # man installer, CHOICE CHANGES FILE: an array of dictionaries; selected, 0
  expect_length(changes, 2L)
  expect_identical(vapply(changes, function(x) x$choiceIdentifier, ""),
                   c("org.rave-ieeg.rave.python", "org.rave-ieeg.rave.nodejs"))
  expect_identical(vapply(changes, function(x) x$choiceAttribute, ""), c("selected", "selected"))
  expect_identical(lapply(changes, function(x) x$attributeSetting), list(0L, 0L))
  expect_setequal(unique(unlist(lapply(changes, names))),
                  c("choiceIdentifier", "choiceAttribute", "attributeSetting"))
})

test_that("ci_tree_snapshot lists every file and link with its size and time, without pkgs/ and __pycache__", {
  dir <- tempfile("tree-")
  on.exit(unlink(dir, recursive = TRUE), add = TRUE)
  lib <- file.path(dir, "envs", "lib")
  dir.create(file.path(lib, "__pycache__"), recursive = TRUE)
  dir.create(file.path(dir, "pkgs", "cache"), recursive = TRUE)
  dir.create(file.path(dir, "empty folder"))
  writeLines("a", file.path(lib, "a.py"))
  file.symlink("a.py", file.path(lib, "b.py"))
  writeLines("pyc", file.path(lib, "__pycache__", "a.cpython-311.pyc"))
  writeLines("index", file.path(dir, "pkgs", "cache", "x.json"))
  snapshot <- function() {
    result <- ci_test_bash(sprintf("ci_tree_snapshot %s", shQuote(dir)))
    expect_identical(result$status, 0L)
    result$output
  }
  first <- snapshot()
  # "<size> <modification time> <path>", for a.py and the link b.py only
  expect_length(first, 2L)
  expect_match(first[[1]], sprintf("^2 [0-9]+ %s$", file.path(lib, "a.py")))
  expect_match(first[[2]], sprintf("^4 [0-9]+ %s$", file.path(lib, "b.py")))

  # What conda and Python write as caches changes nothing
  writeLines("pyc", file.path(lib, "__pycache__", "b.cpython-311.pyc"))
  writeLines("index", file.path(dir, "pkgs", "cache", "y.json"))
  expect_identical(snapshot(), first)
  # A new file, a changed time and a removed file do
  writeLines("c", file.path(lib, "c.py"))
  expect_length(snapshot(), 3L)
  unlink(file.path(lib, "c.py"))
  expect_identical(snapshot(), first)
  Sys.setFileTime(file.path(lib, "a.py"), Sys.time() + 3600)
  expect_false(identical(snapshot(), first))
  unlink(file.path(lib, "b.py"))
  expect_length(snapshot(), 1L)
})

test_that("ci_check_durations wants every install script's duration in the log, each under the limit", {
  log <- tempfile("install-log-")
  on.exit(unlink(log), add = TRUE)
  lines <- c(
    "2026-12-14 10:00:00-08 runner package_script_service[1]: ./preinstall: RAVE conda preinstall: took 2 s",
    "2026-12-14 10:00:09-08 runner installd[2]: PackageKit: Writing receipt for org.rave-ieeg.rave.python",
    "2026-12-14 10:01:00-08 runner package_script_service[1]: ./postinstall: RAVE postinstall: took 41 s",
    "2026-12-14 10:01:00-08 runner package_script_service[1]: ./postinstall: RAVE postinstall: Removed x"
  )
  check <- function(count, extra = character()) {
    writeLines(c(lines, extra), log)
    ci_test_bash(sprintf("ci_check_durations %s %d 300", shQuote(log), count))
  }
  ok <- check(2L)
  expect_identical(ok$status, 0L, label = paste(ok$output, collapse = "\n"))
  expect_true(all(c("RAVE conda preinstall: took 2 s", "RAVE postinstall: took 41 s") %in% ok$output))
  expect_true(any(grepl("ok: 2 install scripts, each under 300 s", ok$output, fixed = TRUE)))

  slow <- check(3L, "2026-12-14 10:07:00-08 runner package_script_service[1]: ./preinstall: RAVE preinstall: took 300 s")
  expect_identical(slow$status, 1L)
  expect_true(any(grepl("::error::.*RAVE preinstall: took 300 s", slow$output)))

  # A script that said nothing: one line too few
  short <- check(3L)
  expect_identical(short$status, 1L)
  expect_true(any(grepl("::error::Expected 3 ", short$output, fixed = TRUE)))
})

test_that("ci_install passes the choice changes to installer when it is given some", {
  lib <- ci_test_code("lib.sh")
  expect_match(lib, 'sudo /usr/sbin/installer -pkg "$1" -target / -applyChoiceChangesXML "$2"', fixed = TRUE)
})

# ---- What the install tests check -------------------------------------------------

test_that("test-install checks Python, Node.js, rave run and RAVE's bin folder, as the administrator and the standard account", {
  code <- ci_test_code("test-install.sh")
  # The same checks for both accounts: the standard account offline (pf), the
  # administrator with the dead proxy (its account keeps the runner's network)
  expect_match(code, "check_items as_admin", fixed = TRUE)
  expect_match(code, "check_items as_standard", fixed = TRUE)
  expect_match(code, 'sudo /usr/bin/su -l "$ACCOUNT" -c "$1"', fixed = TRUE)
  for (proxy in c(ci_test_proxies, toupper(ci_test_proxies))) {
    expect_match(code, sprintf("%s=http://127.0.0.1:9", proxy), fixed = TRUE, label = proxy)
  }
  for (text in c(
    "$RAVE_LINK configure python",
    "Python for RAVE works: Python $python_version in $ENVIRONMENT",
    "$RAVE_LINK run python -c 'import sys, ants, mne; print(sys.prefix)'",
    "$RAVE_LINK run jupyter --version",
    "$RAVE_LINK run jupyter kernelspec list",
    "$RAVE_LINK run node --version",
    "$RAVE_LINK run npx --version",
    # Inside bash's double quotes, as the script writes them
    r"[$RAVE_LINK run node -e 'process.stdout.write(\"x\")']",
    r"[$RAVE_LINK run Rscript -e 'cat(find.package(\"rave\"))']",
    "$RAVE_LINK run printenv PATH"
  )) {
    expect_match(code, text, fixed = TRUE, label = text)
  }
  # rave --version names the two items
  expect_match(code, "Python $python_version (RAVE's environment)", fixed = TRUE)
  expect_match(code, "Node.js $node_version", fixed = TRUE)
  # configure_python() as the administrator changes nothing in the shipped
  # environment: snapshots before and after
  expect_match(code, "$RAVE_LINK run Rscript -e 'ravemanager::configure_python()'", fixed = TRUE)
  expect_true(lengths(regmatches(code, gregexpr('ci_tree_snapshot "$CONDA"', code, fixed = TRUE))) == 2L)
  # RAVE's bin folder holds exactly these links, each resolving
  expect_match(code, 'BIN_LINKS="R Rscript conda dcm2niix jupyter node npm npx pandoc pip python python3 rave"',
               fixed = TRUE)
  expect_match(code, 'ci_bin_links "$BIN_LINKS"', fixed = TRUE)
  # rave goes into /usr/local/bin, and nothing else but R and Rscript, which
  # CRAN's R postflight (inside the pkg) links there on a runner without R
  expect_match(code, "usr_local_before=$(ci_list /usr/local/bin)", fixed = TRUE)
  expect_match(code, 'ci_only_added /usr/local/bin "$usr_local_before" rave "R Rscript"', fixed = TRUE)
  # The standard account's checks write nothing into ExternBin or bin: a stamp
  # just before them, and a find just after
  at <- function(text) {
    where <- regexpr(text, code, fixed = TRUE)[[1]]
    expect_gt(where, 0L, label = text)
    where
  }
  expect_match(code, 'sudo /usr/bin/find "$RAVE_ROOT/ExternBin" "$RAVE_ROOT/bin" -newer "$items_stamp"',
               fixed = TRUE)
  expect_lt(at('/usr/bin/touch "$items_stamp"'), at("check_items as_standard"))
  expect_lt(at("check_items as_standard"), at('-newer "$items_stamp"'))
  # Every RAVE install script in this install's log, each under 5 minutes
  expect_match(code, 'ci_check_durations "$this_install" 7 300', fixed = TRUE)
  # After the uninstall: no ExternBin, no bin folder
  expect_match(code, 'ci_check "ExternBin is gone" test ! -e "$RAVE_ROOT/ExternBin"', fixed = TRUE)
  expect_match(code, 'ci_check "bin/ is gone" test ! -e "$RAVE_ROOT/bin"', fixed = TRUE)
})

test_that("test-other-r installs without Python and Node.js, and RAVE works without them", {
  code <- ci_test_code("test-other-r.sh")
  expect_match(code, 'ci_untick "$choices" org.rave-ieeg.rave.python org.rave-ieeg.rave.nodejs', fixed = TRUE)
  expect_match(code, 'ci_install "$PKG" "$choices"', fixed = TRUE)
  expect_match(code, 'ci_check "no Python" test ! -e "$RAVE_ROOT/ExternBin/conda"', fixed = TRUE)
  expect_match(code, 'ci_check "no Node.js" test ! -e "$RAVE_ROOT/ExternBin/nodejs"', fixed = TRUE)
  expect_match(code, 'ci_bin_links "R Rscript pandoc rave"', fixed = TRUE)
  # rave run node finds the runner's own node, outside RAVE's root
  expect_match(code, '"$RAVE_LINK" run node -p process.execPath', fixed = TRUE)
  expect_match(code, "ci_expect_refusal \"Python for RAVE isn't installed\" \"$RAVE_LINK\" configure python",
               fixed = TRUE)
  expect_match(code, "ci_start 8799", fixed = TRUE)
  expect_match(code, "ci_wait_http 8799", fixed = TRUE)
})

test_that("test-replace adds files to the installed Python and Node.js, and the next build leaves none of them", {
  code <- ci_test_code("test-replace.sh")
  expect_match(code, "lib/python3.*/site-packages", fixed = TRUE)
  expect_match(code, 'sudo /usr/bin/touch "$site/added-by-test-replace.py"', fixed = TRUE)
  expect_match(code, 'sudo /usr/bin/touch "$RAVE_ROOT/ExternBin/nodejs/added-by-test-replace.txt"', fixed = TRUE)
  expect_match(code, 'ci_check "the file added to Python is gone" test ! -e "$site/added-by-test-replace.py"',
               fixed = TRUE)
  expect_match(code, 'test ! -e "$RAVE_ROOT/ExternBin/nodejs/added-by-test-replace.txt"', fixed = TRUE)
  expect_match(code, "-name '.replaced-*'", fixed = TRUE)
  # B+1's install is the heaviest (it moves the old Python and Node.js aside and
  # deletes them): each of its seven RAVE scripts, from its part of the install
  # log, took under 5 minutes
  at <- function(text) {
    where <- regexpr(text, code, fixed = TRUE)[[1]]
    expect_gt(where, 0L, label = text)
    where
  }
  expect_match(code, 'ci_check_durations "$replace_install" 7 300', fixed = TRUE)
  expect_lt(at('ci_install "$PKG_B"'), at("/usr/bin/wc -l /var/log/install.log"))
  expect_lt(at("/usr/bin/wc -l /var/log/install.log"), at('ci_install "$PKG_NEXT"'))
  expect_lt(at('ci_install "$PKG_NEXT"'), at('ci_check_durations "$replace_install" 7 300'))
})

test_that("ci_bin_links wants exactly the named links in RAVE's bin folder, each resolving; ci_list lists a folder", {
  root <- tempfile("root-")
  bin <- file.path(root, "bin")
  dir.create(bin, recursive = TRUE)
  on.exit(unlink(root, recursive = TRUE), add = TRUE)
  target <- file.path(root, "target")
  writeLines("x", target)
  for (name in c("rave", "R", "pandoc")) {
    file.symlink(target, file.path(bin, name))
  }
  # lib.sh sets RAVE_ROOT; the test's root replaces it
  run <- function(code) ci_test_bash(sprintf("RAVE_ROOT=%s; %s", shQuote(root), code))
  ok <- run('ci_bin_links "rave pandoc R"')
  expect_identical(ok$status, 0L, label = paste(ok$output, collapse = "\n"))
  # One link too many, or one missing
  expect_identical(run('ci_bin_links "R rave"')$status, 1L)
  expect_identical(run('ci_bin_links "R node pandoc rave"')$status, 1L)
  expect_identical(run(sprintf("ci_list %s", shQuote(bin)))$output, c("R", "pandoc", "rave"))
  # A folder that is not there lists nothing, and a missing bin folder fails
  # with a message
  missing <- run(sprintf("ci_list %s", shQuote(file.path(root, "none"))))
  expect_identical(missing$status, 0L)
  expect_identical(missing$output, character())
  no_bin <- ci_test_bash(sprintf('RAVE_ROOT=%s; ci_bin_links "R rave"', shQuote(file.path(root, "none"))))
  expect_identical(no_bin$status, 1L)
  expect_true(any(grepl("::error::.*/none/bin should hold exactly: R rave", no_bin$output)))
  # A link that does not resolve, and a file that is not a link
  unlink(target)
  expect_identical(run('ci_bin_links "R pandoc rave"')$status, 1L)
  writeLines("x", target)
  unlink(file.path(bin, "pandoc"))
  writeLines("not a link", file.path(bin, "pandoc"))
  expect_identical(run('ci_bin_links "R pandoc rave"')$status, 1L)
})

test_that("ci_only_added wants the named entries added to a folder, and allows no others but the ones named", {
  # A folder that holds git before the install; the install adds `add`
  check <- function(add) {
    dir <- tempfile("usr-local-bin-")
    dir.create(dir)
    on.exit(unlink(dir, recursive = TRUE), add = TRUE)
    file.create(file.path(dir, "git"))
    ci_test_bash(c(
      sprintf("dir=%s", shQuote(dir)),
      'before=$(ci_list "$dir")',
      sprintf('/usr/bin/touch "$dir/%s"', add),
      'ci_only_added "$dir" "$before" rave "R Rscript"'
    ))
  }
  # rave alone (R was there before), or with R and Rscript (CRAN's postflight)
  for (add in list("rave", c("R", "Rscript", "rave"))) {
    ok <- check(add)
    expect_identical(ok$status, 0L, label = paste(ok$output, collapse = "\n"))
  }
  # rave missing, or nothing added at all
  no_rave <- check(c("R", "Rscript"))
  expect_identical(no_rave$status, 1L)
  expect_true(any(grepl("::error::.*did not add rave", no_rave$output)))
  expect_identical(check(character())$status, 1L)
  # A name outside the two lists, such as node
  node <- check(c("node", "rave"))
  expect_identical(node$status, 1L)
  expect_true(any(grepl("::error::.*added node", node$output)))
})

# ---- The workflows ---------------------------------------------------------------

test_that("the run-block check finds bad bash, missing files and unknown stages", {
  workflow <- list(jobs = list(build = list(steps = list(
    list(name = "fine", run = paste(
      "bash installer/macos/build.sh --stages r,pkg --build-id ${{ inputs.build_id }}",
      "for f in installer/macos/tests/test-*.R; do echo \"$f\"; done", sep = "\n")),
    list(name = "missing", run = "bash installer/macos/ci/no-such-script.sh"),
    list(name = "no match", run = "for f in installer/macos/ci/nothing-*.sh; do bash \"$f\"; done"),
    list(name = "syntax", run = "if [ ${{ inputs.sign }} = true ]; then\n  echo signed"),
    list(name = "stages", run = "stages=check,signs,pkg\nbash installer/macos/build.sh --stages \"$stages\"")
  ))))
  problems <- ci_test_run_problems(workflow)
  expect_length(problems, 4L)
  expect_match(problems[[1]], "step 'missing': no such file: installer/macos/ci/no-such-script.sh",
               fixed = TRUE)
  expect_match(problems[[2]], "step 'no match': no such file: installer/macos/ci/nothing-*.sh",
               fixed = TRUE)
  expect_match(problems[[3]], "step 'syntax': bash -n", fixed = TRUE)
  expect_match(problems[[4]], "step 'stages': unknown stages: signs", fixed = TRUE)
})

test_that("no env block of any workflow has a name twice when case is ignored, which GitHub refuses", {
  skip_if_not_installed("yaml")
  # The check itself, on a made-up workflow
  workflow <- list(env = list(A = "1"), jobs = list(tests = list(
    env = list(B = "1", b = "2"),
    steps = list(list(name = "offline", env = list(http_proxy = "x", HTTP_PROXY = "x", all_proxy = "x")),
                 list(uses = "actions/checkout@v7"))
  )))
  expect_identical(ci_test_env_clashes(workflow),
                   c("job tests: b", "job tests, step 'offline': http_proxy"))

  expect_true(length(ci_test_workflows) >= 2L)
  for (file in ci_test_workflows) {
    expect_identical(ci_test_env_clashes(ci_test_read_workflow(file)), character(), label = basename(file))
  }
})

test_that("every workflow uses the newest majors of GitHub's checkout, artifact and cache actions", {
  # Their older majors run on Node.js 20, which GitHub's runners warn is
  # deprecated. actions/cache has the sub-actions actions/cache/restore and
  # actions/cache/save, of the same version.
  skip_if_not_installed("yaml")
  newest <- c("actions/checkout" = "v7", "actions/upload-artifact" = "v7",
              "actions/download-artifact" = "v8", "actions/cache" = "v6")
  for (file in ci_test_workflows) {
    uses <- ci_test_uses(ci_test_read_workflow(file))
    for (action in names(newest)) {
      found <- unique(uses[startsWith(uses, paste0(action, "@")) | startsWith(uses, paste0(action, "/"))])
      expect_identical(unique(sub("^[^@]*@", "", found)), if (length(found)) newest[[action]] else character(),
                       label = sprintf("%s in %s", action, basename(file)))
    }
  }
})

test_that("the build job restores the newest cache of its R version unless rebuild is ticked, and saves one after a build", {
  skip_if_not_installed("yaml")
  steps <- ci_test_read_workflow(ci_test_workflow)$jobs$build$steps
  uses <- vapply(steps, function(step) ci_test_or(step$uses, ""), "")
  names <- vapply(steps, function(step) ci_test_or(step$name, ""), "")
  ids <- vapply(steps, function(step) ci_test_or(step$id, ""), "")
  restore <- which(uses == "actions/cache/restore@v6")
  save <- which(uses == "actions/cache/save@v6")
  build <- which(names == "Build")
  inputs <- which(ids == "inputs")
  expect_length(restore, 1L)
  expect_length(save, 1L)
  skip_if(length(restore) != 1L || length(save) != 1L || length(build) != 1L || length(inputs) != 1L)
  # After the step that reads the R version, before the build; saved after
  # the build, once its logs are uploaded, and only when it passed
  expect_true(inputs < restore && restore < build && build < save)
  expect_identical(steps[[restore]][["if"]], "${{ !inputs.rebuild }}")
  expect_null(steps[[save]][["if"]])
  # One cache per R version: a new entry per run (an entry cannot change),
  # and each run restores the newest of its R version
  key <- "macos-installer-${{ steps.inputs.outputs.r_version }}-${{ github.run_id }}"
  expect_identical(steps[[restore]]$with$key, key)
  expect_identical(steps[[restore]]$with[["restore-keys"]], "macos-installer-${{ steps.inputs.outputs.r_version }}-")
  expect_identical(steps[[save]]$with$key, key)
  # The same paths in both, which actions/cache needs to find the entry
  paths <- function(step) strsplit(trimws(step$with$path), "\n", fixed = TRUE)[[1]]
  expect_identical(paths(steps[[restore]]), ci_test_cache_paths)
  expect_identical(paths(steps[[save]]), ci_test_cache_paths)
  # The build folder is the one the cache's paths name
  run <- paste(vapply(Filter(function(step) !is.null(step$run), steps), function(step) step$run, ""),
               collapse = "\n")
  expect_match(run, 'echo "BUILD_DIR=$RUNNER_TEMP/rave-installer" >> "$GITHUB_ENV"', fixed = TRUE)
})

test_that("the installer workflow has its inputs, jobs, outputs and secrets, and runs only what exists", {
  skip_if_not_installed("yaml")
  expect_true(file.exists(ci_test_workflow))
  workflow <- ci_test_read_workflow(ci_test_workflow)
  text <- readLines(ci_test_workflow)
  all_text <- paste(text, collapse = "\n")

  # Started by hand, with six inputs
  expect_named(workflow$triggers, "workflow_dispatch")
  inputs <- workflow$triggers$workflow_dispatch$inputs
  expect_named(inputs, c("r_version", "build_id", "sign", "notarize", "release", "rebuild"))
  expect_identical(inputs$r_version$default, "release")
  expect_true(isTRUE(inputs$build_id$required))
  expect_identical(c(inputs$sign$default, inputs$notarize$default, inputs$release$default,
                     inputs$rebuild$default), c(TRUE, TRUE, FALSE, FALSE))
  for (name in c("sign", "notarize", "release", "rebuild")) {
    expect_identical(inputs[[name]]$type, "boolean")
  }

  # The jobs: a build; the unit tests and four install tests on fresh
  # runners; notarize, once all of them passed; and the draft release, the
  # only job that may write to the repository
  expect_identical(workflow$permissions, list(contents = "read"))
  jobs <- workflow$jobs
  tests <- c("test-install", "test-other-r", "test-replace", "test-official-rave")
  expect_named(jobs, c("build", "unit-tests", tests, "remove-pkg-next", "purge-cache", "notarize",
                       "release"))
  for (job in c("build", tests, "notarize")) {
    expect_identical(jobs[[job]][["runs-on"]], "macos-15", label = job)
  }
  job_runs <- function(job) vapply(ci_test_runs(list(jobs = jobs[job])), function(step) step$run, "")

  # Build B+1 (artifact pkg-next) is only for test-replace, the one job that
  # downloads it. Job remove-pkg-next deletes it once test-replace passed (the
  # default `if`, success()), so the run offers build B only; when
  # test-replace fails, it stays (3 days) to look into. That job alone may
  # change the run's artifacts (actions: write), and it runs nothing from the
  # checkout.
  for (job in names(jobs)) {
    expect_identical("pkg-next" %in% ci_test_artifacts(jobs[[job]], "download"),
                     identical(job, "test-replace"), label = sprintf("job %s downloads pkg-next", job))
  }
  remove <- jobs[["remove-pkg-next"]]
  expect_identical(remove$needs, "test-replace")
  expect_true(is.null(remove[["if"]]) || identical(remove[["if"]], "success()"))
  expect_identical(remove[["runs-on"]], "ubuntu-latest")
  expect_identical(remove$permissions, list(actions = "write"))
  for (job in setdiff(names(jobs), c("remove-pkg-next", "purge-cache"))) {
    expect_null(jobs[[job]]$permissions$actions, label = sprintf("job %s actions permission", job))
  }
  expect_false(any(vapply(remove$steps, function(step) !is.null(step$uses), logical(1))))
  remove_run <- paste(job_runs("remove-pkg-next"), collapse = "\n")
  expect_match(remove_run, "actions/runs/$GITHUB_RUN_ID/artifacts?name=pkg-next", fixed = TRUE)
  expect_match(remove_run, 'gh api -X DELETE "repos/$GITHUB_REPOSITORY/actions/artifacts/$id"', fixed = TRUE)
  for (job in tests) {
    expect_identical(jobs[[job]]$needs, "build", label = job)
    expect_true(any(grepl(sprintf("installer/macos/ci/%s.sh", job), job_runs(job), fixed = TRUE)),
                label = sprintf("job %s runs ci/%s.sh", job, job))
    # They install the signed pkg, before it is notarized
    expect_false(grepl("notariz", yaml::as.yaml(jobs[[job]]), ignore.case = TRUE), label = job)
    expect_identical(ci_test_artifacts(jobs[[job]], "download")[[1]], "pkg", label = job)
  }

  # The unit tests: the tests workflow, called with this run's id, for its
  # concurrency group; at once, beside the build
  expect_identical(jobs[["unit-tests"]]$uses, "./.github/workflows/macos-installer-tests.yaml")
  expect_identical(jobs[["unit-tests"]]$with, list(caller_run = "${{ github.run_id }}"))
  expect_null(jobs[["unit-tests"]]$needs)

  # The build signs, and never notarizes: its stage notarize runs with
  # --no-notarize, and job notarize runs it again once every test passed
  build_runs <- job_runs("build")
  expect_true(any(grepl("installer/macos/ci/setup-signing.sh sign", build_runs, fixed = TRUE)))
  build_step <- Filter(function(step) identical(step$name, "Build"), jobs$build$steps)
  expect_length(build_step, 1L)
  expect_match(build_step[[1]]$run, "installer/macos/build.sh", fixed = TRUE)
  expect_match(build_step[[1]]$run, "flags=(--no-notarize)", fixed = TRUE)
  expect_false(grepl("NOTARIZE", paste(c(names(jobs$build$env), build_runs), collapse = "\n"), fixed = TRUE))

  # Notarize: after the build, the unit tests and the four install tests,
  # only with sign and notarize; it runs stage notarize alone on the build's
  # records and pkg, and uploads the notarized pkg
  notarize <- jobs$notarize
  expect_setequal(unlist(notarize$needs), c("build", "unit-tests", tests))
  for (word in c("inputs.sign", "inputs.notarize")) {
    expect_match(notarize[["if"]], word, fixed = TRUE)
  }
  notarize_runs <- job_runs("notarize")
  expect_true(any(grepl("installer/macos/ci/setup-signing.sh notarize", notarize_runs, fixed = TRUE)))
  expect_true(any(grepl("installer/macos/build.sh", notarize_runs, fixed = TRUE) &
                    grepl("--stages notarize", notarize_runs, fixed = TRUE)))
  expect_setequal(ci_test_artifacts(notarize, "download"), c("pkg", "facts"))
  expect_true("pkg-notarized" %in% ci_test_artifacts(notarize, "upload"))

  # Release: the notarized pkg
  expect_setequal(unlist(jobs$release$needs), c("build", "notarize"))
  expect_setequal(ci_test_artifacts(jobs$release, "download"), c("pkg-notarized", "facts"))
  expect_identical(jobs$release$permissions, list(contents = "write"))
  for (word in c("inputs.release", "inputs.sign", "inputs.notarize")) {
    expect_match(jobs$release[["if"]], word, fixed = TRUE)
  }

  # Every run block is bash, and names files and stages that exist
  expect_identical(ci_test_run_problems(workflow), character())

  # Every needs.build.outputs.<name> is an output of the build job, and every
  # output comes from a step of the build job that writes it to GITHUB_OUTPUT
  used <- unique(sub("needs.build.outputs.", "",
                     regmatches(all_text, gregexpr("needs[.]build[.]outputs[.][a-z_]+", all_text))[[1]],
                     fixed = TRUE))
  expect_true(length(used) > 0L)
  expect_true(all(used %in% names(jobs$build$outputs)),
              label = paste("outputs used but not declared:", paste(setdiff(used, names(jobs$build$outputs)), collapse = ", ")))
  build_steps <- ci_test_runs(list(jobs = jobs["build"]))
  step_ids <- vapply(build_steps, function(step) step$id, "")
  references <- regmatches(all_text, gregexpr("steps[.][a-z_]+[.]outputs[.][a-z_]+", all_text))[[1]]
  expect_true(length(references) > 0L)
  for (reference in unique(references)) {
    parts <- strsplit(reference, ".", fixed = TRUE)[[1]]
    expect_true(parts[[2]] %in% step_ids, label = sprintf("%s names a step of the build job", reference))
    run <- if (parts[[2]] %in% step_ids) build_steps[[match(parts[[2]], step_ids)]]$run else ""
    expect_true(grepl(sprintf("%s=", parts[[4]]), run, fixed = TRUE) && grepl("GITHUB_OUTPUT", run, fixed = TRUE),
                label = sprintf("step %s writes %s to GITHUB_OUTPUT", parts[[2]], parts[[4]]))
  }

  # The secrets: the six that setup-signing.sh needs and the README lists;
  # the build gets the certificates only, and notarize the notary key only
  secrets <- unique(sub("secrets.", "", regmatches(all_text, gregexpr("secrets[.][A-Z0-9_]+", all_text))[[1]],
                        fixed = TRUE))
  expect_setequal(secrets, ci_test_secrets)
  expect_setequal(ci_test_job_secrets(jobs$build), ci_test_signing_secrets)
  expect_setequal(ci_test_job_secrets(jobs$notarize), ci_test_notary_secrets)
  for (job in setdiff(names(jobs), c("build", "notarize"))) {
    expect_identical(ci_test_job_secrets(jobs[[job]]), character(), label = job)
  }
  signing <- trimws(readLines(file.path(ci_test_ci, "setup-signing.sh")))
  needed <- unlist(lapply(strsplit(grep("^need [A-Z]", signing, value = TRUE), " +"), `[`, -1L))
  expect_setequal(needed, ci_test_secrets)
  readme <- readLines(file.path(ci_test_installer, "README.md"))
  for (secret in ci_test_secrets) {
    # The whole name: NOTARY_KEY_ID is also the end of RAVE_NOTARY_KEY_ID
    expect_true(any(grepl(sprintf("(^|[^A-Za-z0-9_])%s($|[^A-Za-z0-9_])", secret), readme)),
                label = sprintf("the README names %s", secret))
  }

  # What setup-signing.sh hands to build.sh through GITHUB_ENV, build.sh passes
  # on to its stages
  written <- sub("^printf '([A-Z_]+)=.*$", "\\1", grep("^printf '[A-Z_]+=%s", signing, value = TRUE))
  expect_setequal(written, c("RAVE_SIGN_APP", "RAVE_SIGN_INSTALLER", "RAVE_SIGN_KEYCHAIN",
                             "RAVE_NOTARY_KEY", "RAVE_NOTARY_KEY_ID", "RAVE_NOTARY_ISSUER"))
  build_sh <- readLines(file.path(ci_test_installer, "build.sh"))
  passthrough <- strsplit(sub('^PASSTHROUGH="(.*)"$', "\\1", grep("^PASSTHROUGH=", build_sh, value = TRUE)),
                          " +")[[1]]
  expect_true(all(written %in% passthrough),
              label = paste("not passed through:", paste(setdiff(written, passthrough), collapse = ", ")))
})

# Runs job purge-cache's one step with a stand-in gh, which logs each call and
# lists `entries` ("<id> <key>" lines) unless `list_fails`; a DELETE of an id
# in `refused` fails. Returns the status, the output and gh's calls.
ci_test_purge <- function(entries, list_fails = FALSE, refused = character()) {
  job <- ci_test_read_workflow(ci_test_workflow)$jobs[["purge-cache"]]
  tmp <- tempfile("purge-")
  dir.create(file.path(tmp, "bin"), recursive = TRUE)
  on.exit(unlink(tmp, recursive = TRUE), add = TRUE)
  writeLines(entries, file.path(tmp, "entries"))
  writeLines(c(
    "#!/bin/bash",
    'printf "%s\\n" "$*" >> "$GH_LOG"',
    'case " $* " in',
    '  *" DELETE "*)',
    '    for id in $GH_REFUSED; do',
    '      case "$*" in *"/actions/caches/$id") exit 1 ;; esac',
    '    done',
    '    exit 0 ;;',
    'esac',
    '[ "$GH_LIST_FAILS" = 1 ] && exit 1',
    'cat "$GH_ENTRIES"'
  ), file.path(tmp, "bin", "gh"))
  Sys.chmod(file.path(tmp, "bin", "gh"), "0755")
  script <- file.path(tmp, "step.sh")
  writeLines(job$steps[[1]]$run, script)
  env <- c(
    PATH = paste0(file.path(tmp, "bin"), ":/usr/bin:/bin"), HOME = tmp, GH_TOKEN = "token",
    GITHUB_REPOSITORY = "owner/repo", GITHUB_REF = "refs/heads/main",
    PREFIX = "macos-installer-4.6.2-", KEY = "macos-installer-4.6.2-300",
    GH_LOG = file.path(tmp, "gh.log"), GH_ENTRIES = file.path(tmp, "entries"),
    GH_LIST_FAILS = if (list_fails) "1" else "0", GH_REFUSED = paste(refused, collapse = " ")
  )
  output <- suppressWarnings(system2(
    "/usr/bin/env", c("-i", shQuote(paste0(names(env), "=", env)), "/bin/bash", shQuote(script)),
    stdout = TRUE, stderr = TRUE
  ))
  status <- attr(output, "status")
  log <- file.path(tmp, "gh.log")
  list(status = if (is.null(status)) 0L else as.integer(status), output = output,
       calls = if (file.exists(log)) readLines(log) else character())
}

test_that("job purge-cache keeps one build cache per R version: it removes the older entries once the build saved its own", {
  skip_if_not_installed("yaml")
  jobs <- ci_test_read_workflow(ci_test_workflow)$jobs
  purge <- jobs[["purge-cache"]]
  expect_false(is.null(purge))
  skip_if(is.null(purge))
  # After the build passed, which saved this run's entry; may change the
  # repository's caches (actions: write) and runs nothing from the checkout
  expect_identical(purge$needs, "build")
  expect_true(is.null(purge[["if"]]) || identical(purge[["if"]], "success()"))
  expect_identical(purge[["runs-on"]], "ubuntu-latest")
  expect_identical(purge$permissions, list(actions = "write"))
  expect_length(purge$steps, 1L)
  expect_null(purge$steps[[1]]$uses)
  # The keys of the build job's cache steps
  env <- purge$steps[[1]]$env
  expect_identical(env$GH_TOKEN, "${{ github.token }}")
  expect_identical(env$PREFIX, "macos-installer-${{ needs.build.outputs.r_version }}-")
  expect_identical(env$KEY, "macos-installer-${{ needs.build.outputs.r_version }}-${{ github.run_id }}")
  save <- Filter(function(step) identical(step$uses, "actions/cache/save@v6"), jobs$build$steps)
  expect_identical(sub("steps.inputs.outputs", "needs.build.outputs", save[[1]]$with$key, fixed = TRUE),
                   env$KEY)
  # The step reads only its own env: no expression in the bash itself
  expect_false(grepl("${{", purge$steps[[1]]$run, fixed = TRUE))

  entries <- c("101 macos-installer-4.6.2-100", "102 macos-installer-4.6.2-200",
               "103 macos-installer-4.6.2-300", "104 macos-installer-4.6.20-50", "105 other-key")
  deletes <- function(res) sub("^.*/actions/caches/", "", grep("DELETE", res$calls, value = TRUE))

  # Lists this branch's entries whose keys start with the prefix, and removes
  # all of them but this run's; a key outside the prefix is never removed
  res <- ci_test_purge(entries)
  expect_identical(res$status, 0L, info = paste(res$output, collapse = "\n"))
  expect_identical(deletes(res), c("101", "102"))
  list_call <- grep("DELETE", res$calls, value = TRUE, invert = TRUE)
  expect_length(list_call, 1L)
  expect_match(list_call, "repos/owner/repo/actions/caches", fixed = TRUE)
  expect_match(list_call, "key=macos-installer-4.6.2-", fixed = TRUE)
  expect_match(list_call, "ref=refs/heads/main", fixed = TRUE)
  expect_match(list_call, "--paginate", fixed = TRUE)
  expect_true(any(grepl("macos-installer-4.6.2-100 (101)", res$output, fixed = TRUE)))

  # Without this run's entry (not saved, or not listed yet), nothing goes
  res <- ci_test_purge(entries[c(1, 2)])
  expect_identical(res$status, 0L)
  expect_identical(deletes(res), character())
  expect_true(any(grepl("^::warning::.*macos-installer-4[.]6[.]2-300", res$output)))

  # A failure only warns: GitHub still drops the least recently used entries
  res <- ci_test_purge(entries, list_fails = TRUE)
  expect_identical(res$status, 0L)
  expect_identical(deletes(res), character())
  expect_true(any(grepl("^::warning::", res$output)))
  res <- ci_test_purge(entries, refused = "101")
  expect_identical(res$status, 0L)
  expect_identical(deletes(res), c("101", "102"))
  expect_true(any(grepl("^::warning::.*macos-installer-4[.]6[.]2-100 [(]101[)]", res$output)))
  expect_true(any(grepl("^Removed .*macos-installer-4[.]6[.]2-200 [(]102[)]", res$output)))
})

test_that("the build job uploads the build's logs before build B+1 rewrites some of them, and B+1's when it fails", {
  skip_if_not_installed("yaml")
  steps <- ci_test_read_workflow(ci_test_workflow)$jobs$build$steps
  ids <- vapply(steps, function(step) ci_test_or(step$id, ""), "")
  uploads <- vapply(steps, function(step) {
    if (identical(step$uses, "actions/upload-artifact@v7")) ci_test_or(step$with$name, "") else ""
  }, "")
  build <- match("Build", vapply(steps, function(step) ci_test_or(step$name, ""), ""))
  nxt <- match("next", ids)
  logs <- match("build-logs", uploads)
  next_logs <- match("build-logs-next", uploads)
  expect_false(anyNA(c(build, nxt, logs, next_logs)))
  skip_if(anyNA(c(build, nxt, logs, next_logs)))

  # B+1 (stages info, app and pkg) writes its own logs/info.log, app.log and
  # pkg.log over the build's
  expect_identical(logs, build + 1L)
  expect_identical(steps[[logs]][["if"]], "always()")
  expect_true(next_logs > nxt)
  expect_identical(steps[[next_logs]][["if"]], "failure() && steps.next.outcome == 'failure'")
  expect_identical(steps[[logs]]$with$path, "${{ runner.temp }}/rave-installer/logs/")
  expect_identical(steps[[next_logs]]$with$path, steps[[logs]]$with$path)
})

test_that("the tests workflow runs the installer's and ravemanager's tests offline, without TEST_INSTALLATION", {
  skip_if_not_installed("yaml")
  expect_true(file.exists(ci_test_tests_workflow))
  workflow <- ci_test_read_workflow(ci_test_tests_workflow)

  # On pushes and pull requests, by hand, and called by the installer
  # workflow (job unit-tests) with the caller's run id
  expect_setequal(names(workflow$triggers), c("push", "pull_request", "workflow_dispatch", "workflow_call"))
  for (event in c("push", "pull_request")) {
    expect_true(all(c("installer/**", "R/**", "inst/shell/**", "DESCRIPTION",
                      ".github/workflows/macos-installer*.yaml") %in% workflow$triggers[[event]]$paths),
                label = sprintf("the %s paths", event))
  }
  inputs <- workflow$triggers$workflow_call$inputs
  expect_named(inputs, "caller_run")
  expect_identical(inputs$caller_run$type, "string")
  expect_true(isTRUE(inputs$caller_run$required))
  # A push cancels the run of an earlier push; a called run has its caller's
  # run id in its group, so no push cancels it (its caller would then skip
  # notarizing)
  expect_identical(workflow$concurrency$group, "macos-installer-tests-${{ github.ref }}-${{ inputs.caller_run }}")
  expect_true(isTRUE(workflow$concurrency[["cancel-in-progress"]]))
  expect_identical(workflow$permissions, list(contents = "read"))
  expect_identical(ci_test_run_problems(workflow), character())

  # TEST_INSTALLATION is never set (with it, ravemanager's installs stop at
  # the first error, R/install.R): in no env block, and in no run block
  steps <- unlist(lapply(workflow$jobs, function(job) job$steps), recursive = FALSE)
  envs <- lapply(ci_test_envs(workflow), function(block) block$env)
  expect_false(any(vapply(envs, function(env) "TEST_INSTALLATION" %in% names(env), logical(1))))
  runs <- vapply(Filter(function(step) !is.null(step$run), steps), function(step) step$run, "")
  expect_false(any(grepl("TEST_INSTALLATION", runs, fixed = TRUE)))

  # One step runs every installer test file, and one ravemanager's tests
  # (the pkg ships this checkout's ravemanager), both offline: the env block
  # has the dead proxy under the lower-case names, and the step exports the
  # upper-case ones from them before R starts. An earlier step installs what
  # the tests need.
  runs_tests <- Filter(function(step) !is.null(step$run) &&
                         grepl("installer/macos/tests/test-*.R", step$run, fixed = TRUE), steps)
  runs_local <- Filter(function(step) !is.null(step$run) &&
                         grepl("testthat::test_local(stop_on_failure = TRUE)", step$run, fixed = TRUE), steps)
  expect_length(runs_tests, 1L)
  expect_length(runs_local, 1L)
  for (step in c(runs_tests, runs_local)) {
    expect_setequal(names(step$env), ci_test_proxies)
    for (proxy in ci_test_proxies) {
      expect_identical(step$env[[proxy]], "http://127.0.0.1:9", label = proxy)
      export <- sprintf('export %s="$%s"', toupper(proxy), proxy)
      at <- regexpr(export, step$run, fixed = TRUE)
      expect_true(at > 0L && at < regexpr("Rscript|R CMD", step$run),
                  label = sprintf("step '%s' runs `%s` before R", step$name, export))
    }
  }
  # As in R CMD check, the checkout's ravemanager is installed before its
  # tests run: some tests start R processes of their own (test-launcher.R
  # runs inst/shell/launcher.R, which calls packageVersion("ravemanager")),
  # and those find ravemanager only in a library
  if (length(runs_local) == 1L) {
    run <- runs_local[[1]]$run
    at <- regexpr("\nR CMD INSTALL .\n", run, fixed = TRUE)
    expect_true(at > 0L && at < regexpr("testthat::test_local", run, fixed = TRUE),
                label = "`R CMD INSTALL .` on a line of its own, before test_local()")
  }
  for (package in c("testthat", "withr", "httpuv", "yaml", "docopt", "rave")) {
    expect_match(paste(runs, collapse = "\n"), sprintf('"%s"', package), fixed = TRUE,
                 label = package)
  }
})

# ---- Phase 3: the launcher, sessions, the shared folder and the build record ----------

test_that("test-install checks the launcher and a launcher-started session, as the administrator and the standard account", {
  code <- ci_test_code("test-install.sh")
  lib <- ci_test_code("lib.sh")
  # The same checks for both accounts
  expect_match(code, "check_launcher as_admin", fixed = TRUE)
  expect_match(code, "check_launcher as_standard", fixed = TRUE)
  # lib.sh starts and stops a launcher as `rave launcher --no-browser`
  expect_match(lib, '"$RAVE_LINK" launcher --no-browser --port "$port"', fixed = TRUE)
  expect_match(lib, "ci_stop_launcher()", fixed = TRUE)
  expect_match(lib, "'rave-pkg-launcher:'", fixed = TRUE)
  for (text in c(
    # `rave launcher` answers, and runs on the build's library and R's own
    # with a broken ~/.Rprofile and a personal library present
    'ci_start_launcher "$port" "$log" "$account"',
    'ci_wait_http "$port" 120 "$log"',
    'ci_check "rave launcher prints its address ($as)"',
    'ci_check "the launcher runs on the build library and R\'s own library, whatever ~/.Rprofile and the personal library hold ($as)"',
    'stop(\\"broken ~/.Rprofile\\")',
    # a session the launcher starts: `rave session new`, then `rave --log ... start --session`
    'ci_check "rave session new gave a session id ($as)"',
    'ci_check "the launcher started the session: server.dcf says running ($as)"',
    'ci_check "the session has console.log, with the start command ($as)"',
    'ci_check "the session has warnings.txt ($as)"',
    'ci_check "rave session list shows the session running ($as)"',
    'ci_check "rave session stop leaves Status: stopped ($as)"',
    'ci_check "no process of the session is left ($as)"',
    "start --session $id --host 127.0.0.1 --port",
    "$RAVE_LINK session stop $id"
  )) {
    expect_match(code, text, fixed = TRUE, label = text)
  }
  # The launcher's own code starts the session (the supervisor, with the
  # session's RAVE_WARNING_FILE), through the app's R files
  expect_match(code, "apps_start_session", fixed = TRUE)
  expect_match(code, "supervisor_tick", fixed = TRUE)
  expect_match(code, 'system.file("launcher", package = "ravemanager")', fixed = TRUE)
  # The launcher stops before the .Rprofile goes, and the .Rprofile goes
  at <- function(text) {
    where <- regexpr(text, code, fixed = TRUE)[[1]]
    expect_gt(where, 0L, label = text)
    where
  }
  expect_lt(at('ci_start_launcher "$port" "$log" "$account"'), at('ci_check "the launcher runs on the build library'))
  expect_lt(at('ci_check "the launcher runs on the build library'), at('ci_stop_launcher "$account"'))
  expect_lt(at('ci_stop_launcher "$account"'), at('ci_check "rave session new gave a session id ($as)"'))
})

test_that("test-install checks the build record, the shared folder and the snippet links after the pkg install", {
  code <- ci_test_code("test-install.sh")
  for (text in c(
    # The shared folder: root, staff, group writable, the inherited staff entry
    'ci_check "UserPreferences/shared is root:staff, group writable, with the inherited staff entry" check_staff_folder "$SHARED"',
    'ci_check "a folder inside it is root:staff, group writable, with the inherited staff entry" check_staff_folder "$SHARED/data"',
    "group:staff allow .*file_inherit,directory_inherit",
    # UPDATED: root:admin, 664, the installer as the change
    'ci_check "UPDATED is root:admin with mode 664" test "$(/usr/bin/stat -f \'%Su:%Sg %Lp\' "$UPDATED")" = "root:admin 664"',
    'ci_check "UPDATED holds Change: RAVE installer $BUILD_ID" /usr/bin/grep -qx "Change: RAVE installer $BUILD_ID" "$UPDATED"',
    # Files a standard account adds under the shared folder, which the
    # administrator changes and deletes
    'ci_check "the standard account adds files under R/rpyANTs and R/raveio" as_standard',
    "$SHARED/data/R/rpyANTs",
    "$SHARED/data/R/raveio",
    'ci_check "the administrator changes the standard account\'s files" as_admin',
    'ci_check "the administrator deletes the standard account\'s files" as_admin',
    # Each account's snippet folder links to the shared one
    'ci_check "the snippet folder of the account links to the shared one ($as)"',
    "Library/Caches/org.R-project.R/R/raveio/rave-gists-main",
    "check_snippet_link as_admin",
    "check_snippet_link as_standard"
  )) {
    expect_match(code, text, fixed = TRUE, label = text)
  }
})

test_that("test-install changes RAVE as the administrator and records it, with Python pinned, and refuses the standard account", {
  code <- ci_test_code("test-install.sh")
  for (text in c(
    # The standard account's launcher runs while the administrator installs
    "ci_start_launcher 8796",
    'ci_check "rave install warns that RAVE.app is open in another account"',
    "RAVE.app is open in other accounts ($ACCOUNT)",
    # UPDATED after rave install r-<small>
    'ci_check "UPDATED changed after rave install r-$R_PACKAGE" test "$updated_after" != "$updated_before"',
    'ci_check "UPDATED says rave install r-$R_PACKAGE" /usr/bin/grep -qx "Change: rave install r-$R_PACKAGE" "$UPDATED"',
    'ci_check "UpdatedBy is the administrator" /usr/bin/grep -qx "UpdatedBy: $(/usr/bin/id -un)" "$UPDATED"',
    'ci_check "UPDATED is still group writable" test "$(/usr/bin/stat -f \'%Sp\' "$UPDATED" | /usr/bin/cut -c6)" = w',
    # The pinned Python install: small pure-Python packages, not in LOCK
    'PIP_PACKAGE=pyfiglet',
    'PY_PACKAGE=humanize',
    'ci_check "the pip and conda test packages are not in the LOCK" test -z "$in_lock"',
    '$RAVE_LINK install pip-$PIP_PACKAGE',
    '$RAVE_LINK install py-$PY_PACKAGE',
    'ci_check "rave install pip-$PIP_PACKAGE leaves numpy and scipy as they were" test "$(numpy_scipy)" = "$pins_before"',
    'ci_check "rave install py-$PY_PACKAGE leaves numpy and scipy as they were" test "$(numpy_scipy)" = "$pins_before"',
    "import numpy, scipy; print(numpy.__version__, scipy.__version__)",
    # The administrator's installs are refused to the standard account
    'ci_expect_refusal "needs an administrator" sudo /usr/bin/su -l "$ACCOUNT" -c "$RAVE_LINK install r-$R_PACKAGE"',
    'ci_expect_refusal "needs an administrator" sudo /usr/bin/su -l "$ACCOUNT" -c "$RAVE_LINK install py-$PY_PACKAGE"',
    'ci_expect_refusal "needs an administrator" sudo /usr/bin/su -l "$ACCOUNT" -c "$RAVE_LINK install pip-$PIP_PACKAGE"',
    'ci_expect_refusal "needs an administrator" sudo /usr/bin/su -l "$ACCOUNT" -c "$RAVE_LINK update"',
    'ci_expect_refusal "doesn\'t run under sudo" sudo "$RAVE_LINK" install "r-$R_PACKAGE"'
  )) {
    expect_match(code, text, fixed = TRUE, label = text)
  }
  # No install while a RAVE of this build runs: the sessions are stopped
  # before the first install
  at <- function(text) {
    where <- regexpr(text, code, fixed = TRUE)[[1]]
    expect_gt(where, 0L, label = text)
    where
  }
  expect_lt(at('ci_check "no process of the session is left ($as)"'),
            at('ci_check "UPDATED changed after rave install'))
})

test_that("the installer's Conclusion screen points to the RAVE window and to ~/Library/Logs/RAVE", {
  html <- readLines(file.path(ci_test_installer, "resources", "conclusion.html"))
  text <- paste(html, collapse = "\n")
  expect_false(grepl("rave.log", text, fixed = TRUE))
  expect_false(grepl("RAVE opens in your web browser when it is ready", text, fixed = TRUE))
  expect_match(text, "RAVE window", fixed = TRUE)
  expect_match(text, "~/Library/Logs/RAVE", fixed = TRUE)
  expect_match(text, "Launcher/", fixed = TRUE)
  expect_match(text, "Session-*/", fixed = TRUE)
  expect_false(any(grepl("[^\\x01-\\x7f]", html, perl = TRUE)))
  readme <- paste(readLines(file.path(ci_test_installer, "README.md")), collapse = "\n")
  expect_false(grepl("~/Library/Logs/RAVE/rave.log", readme, fixed = TRUE))
})

test_that("the README describes every command of the rave script and the start_launcher() function", {
  readme <- paste(readLines(file.path(ci_test_installer, "README.md")), collapse = "\n")
  for (text in c(
    "| `rave launcher [--port <n>] [--no-browser]` |", "| `rave session new` |", "| `rave session list` |",
    "| `rave session stop <id>` or `--all` |", "| `rave --log <file> <command> [args]` |",
    "| `rave template add <name>...` |", "| `rave snippets update` |", "| `rave snippets use-shared` |",
    "| `rave subject install ", "| `rave subject openneuro <accession>",
    "`py-<name>` (conda) and `pip-<name>` (pip)", "numpy and scipy never change",
    "### `ravemanager::start_launcher()`", "returns 0", "75", "asNamespace()",
    "never an install or an\nupdate", "RAVE_WARNING_FILE", "library paths: ...",
    # The commands of the RAVE server and of its users
    "| `rave host user add [--group=<group>] [--address=<ip>] <name>` |", "| `rave host user list` |",
    "| `rave host user delete [--group=<group>] <name>` |",
    "| `rave host group add --profile=<file> <group>` or `group set` |", "| `rave host group list` |",
    # --profile takes a file only (not a profile's name), as host_group_profile() checks
    "a file the launcher lists (in `/Applications/rave/profiles/` or `~/Library/Application Support/RAVE/profiles/`) that has no problems",
    "| `rave host group delete <group>` |", "| `rave host job list` |",
    "| `rave host job stop <job>...`, `--type=rave_session --session_id=<id>` or `--all` |",
    "| `rave remote --addr=<ip>[:<port>] user add [--group=<group>] --key=<key> <name>` |",
    "| `rave remote [--addr=<ip>[:<port>]] user list` |",
    "| `rave remote --addr=<ip>[:<port>] user delete [--group=<group>] [--local] <name>` |",
    "| `rave remote --addr=<ip>[:<port>] job list [--group=<group>] --user=<name>` |",
    "| `rave remote --addr=<ip>[:<port>] job run [--group=<group>] --user=<name> [--port=<n>] [--no-wait] [<job>]` |",
    "| `rave remote --addr=<ip>[:<port>] job stop [--group=<group>] --user=<name> <job>` or `--type=rave_session --session_id=<id>` |",
    "`sudo` check (`host` and `remote` too)"
  )) {
    expect_match(readme, text, fixed = TRUE, label = text)
  }
  # Order of checks, with the commands of phase 3 and the warning
  expect_match(readme, paste0(
    "`session stop`, `template add`, `snippets update`, `snippets use-shared` and `subject`, the\n",
    "`sudo` check"
  ), fixed = TRUE)
  expect_match(readme, "caffeinate", fixed = TRUE)
  expect_match(readme, "`start`, `launcher` and the `session` commands don't use `caffeinate`", fixed = TRUE)
})

test_that("the README describes the launcher, quitting RAVE.app, the shared snippets and the commands that skip ~/.Rprofile", {
  readme <- paste(readLines(file.path(ci_test_installer, "README.md")), collapse = "\n")
  for (text in c(
    # The launcher: its pages, the account's copy, the status bar and what
    # is kept of the logs
    "### The launcher", "Apps:", "Profile:", "Configuration:", "About:", "read only, with Copy and Show in Finder",
    "`~/Library/Application Support/RAVE/LauncherApp/`", "`user-settings.dcf`",
    "a\ngreen circle under 91 days, a yellow one from 91 days, a red one from 182 days",
    # How the pages follow what changes: the launcher's one poll, a round once
    # a second
    "The pages follow what changes through the launcher's one poll (`inst/launcher/R/poll.R`),\na round once a second:",
    "nothing changed sends a page nothing, so the page's busy bar stays still.",
    # The launcher's one log: what it holds, its rotation, what goes, the
    # terminal panel and its badge
    "launcher.log     the launcher's one log: its events, one line each with the level, what",
    "launcher.log.1   launcher.log as it was when it was last rotated, past 10 MB (the terminal",
    "launcher runs writes into the launcher's one log, `~/Library/Logs/RAVE/Launcher/launcher.log`",
    "`launcher.log` (Launcher), then `launcher.log.1` (Launcher (previous)) once a rotation",
    "The badge on the Terminal button counts the sessions running and the commands",
    "running; on hover it says how many sessions and commands run and how many commands wait.",
    "`launcher.log`: `Launcher/commands/`, `Launcher/console.log` and `console.log.1`",
    "- `Launcher/launcher.log` is copied to `launcher.log.1` (replacing an older one), then",
    "emptied in place, when it is past 10 MB: by the launcher when it starts, and before it",
    "starts a command or a session while none of its own commands runs (a session writes its",
    "launcher, and when it shuts down, once no install or update runs (before it stops the",
    "launcher's line about its end stay in one file, which can pass 10 MB while commands",
    "run. The rotation waits only for the launcher's own commands, and RAVE.app's at a shut",
    "command that another launcher started (a `rave launcher` run from Terminal, or one that",
    "was stopped or crashed while the command ran), or of a download or other command that",
    "Neither file is deleted.",
    "too, the app takes only a loopback address (`127.0.0.1`, `localhost` or `::1`).",
    "`~/Library/Logs/RAVE/Launcher/launcher.log`, where the app adds its own lines, which",
    "`launcher.log` gets a line for each session", "an alert shows the end of `launcher.log`",
    "When `RAVE_SESSION_ID_FILE` names a file, it also writes the id to that file",
    # Quitting: the Dock menu asks only with the window open
    "With the window open, closing it or quitting (Cmd+Q, or Quit in the Dock menu) while",
    "In the background (the window closed), Quit in the Dock menu stops every session and the\n  launcher without asking.",
    "the app stops the account's\n  sessions of any build itself",
    # Snippets
    "\"Use the shared snippets\"", "`rave-gists-main.own-<YYYYMMDD-HHMMSS>`",
    "the zip is\n  the fallback", "normally a link to the shared one",
    "Delete that link",
    # Sessions: what a stop takes, its group rule and the busy session
    "every process group one of them leads, with the processes in it",
    "A group that none of them leads (a shell's, a terminal's, RAVE.app's) is never signalled",
    "even when R is too busy to answer HTTP",
    # ~/.Rprofile
    "`session list` and `session stop`, which run with `--no-init-file`",
    "`session list` and `session stop`, which run with `--no-init-file` (so do `host` and `remote`)",
    # Jobs, the age limit, the RAVE server and its users
    "Remote Connection:", "### Jobs, the RAVE server and remote use",
    "`~/Library/Application Support/RAVE/jobs.dcf`", "`SessionMaxDays`", "`LogKeepDays`",
    "`ServerEnabled`, `ServerAddress` and `ServerPort`", "`inst/launcher/REMOTE-API.md`",
    "`RAVE Sessions on <ip>:<port> (<group>:<name>)`", "Not reachable:",
    "Groups are not a security boundary", "A RAVE session has no login",
    "Requests and replies are signed, not encrypted", "counts from a session's start, not its last use",
    "R's error is in `launcher.log`, which the launcher's terminal"
  )) {
    expect_match(readme, text, fixed = TRUE, label = text)
  }
  # No more command logs of their own, nor RAVE.app's console.log
  for (text in c("among the newest 200", "`console.log.1` by RAVE.app", "Launcher console",
                 "one log per install, update or download", "the command's log",
                 # launcher.log is no longer rotated as a line is added
                 "by the launcher before it adds a line", "as it was before it last passed 10 MB",
                 # nor said to wait for every command; RAVE.app passes no port
                 "only where no command's output is under way", "before it starts a launcher or shuts down",
                 "when it passes `--port` to `rave launcher`")) {
    expect_false(grepl(text, readme, fixed = TRUE), label = text)
  }
  # The old wording, which said Quit in the Dock menu never asks
  expect_false(grepl("and so does quitting\n  from the Dock menu", readme, fixed = TRUE))
})

# ---- Fix round 1 -------------------------------------------------------------------

test_that("the session driver's output lines have no trailing space, so the script's id parsing works", {
  raw <- readLines(file.path(ci_test_ci, "test-install.sh"))
  start <- grep("<<'RCODE'", raw, fixed = TRUE)
  end <- which(raw == "RCODE")
  expect_length(start, 1L)
  expect_length(end, 1L)
  driver <- raw[(start + 1L):(end - 1L)]
  # The driver reports the id of the task it started, not the newest folder
  expect_true(any(grepl("task$id", driver, fixed = TRUE)))
  expect_false(any(grepl("ids[[1]]", driver, fixed = TRUE)))
  # The lines it prints, run with stand-ins for what they read
  prints <- driver[grepl("^cat\\(", driver)]
  expect_length(prints, 3L)
  id <- "session-261215-101010-EST-AB12"
  out <- evalq({
    notice <- list(type = "info", text = "Making a new session.")
    task <- list(id = id)
    ctx <- list(message = list(type = "success", text = "runs."))
    utils::capture.output(for (line in prints) eval(parse(text = line)))
  }, list(prints = prints, id = id))
  expect_false(any(grepl("[[:space:]]$", out)))
  session <- sub("^session: ", "", grep("^session: ", out, value = TRUE))
  expect_identical(session, id)
  # The regex of is_session_id() in the script
  code <- paste(raw, collapse = "\n")
  expect_match(code, "'^session-[0-9]{6}-[0-9]{6}-[+-]?[^-]+-[A-Z0-9]{4}$'", fixed = TRUE)
  expect_true(grepl(ci_test_session_id_pattern(), session))
})

test_that("the session id patterns of test-install.sh and bin/rave are ravemanager's", {
  pattern <- ci_test_session_id_pattern()
  # A zone without letters gives a signed offset, such as -03
  expect_true(grepl(pattern, "session-261215-063751--03-AB12"))
  expect_match(ci_test_code("test-install.sh"), sprintf("/usr/bin/grep -Eq '%s'", pattern),
               fixed = TRUE)
  rave <- readLines(file.path(ci_test_installer, "payload", "bin", "rave"))
  expect_true(sprintf("SESSION_ID_PATTERN='%s'", pattern) %in% rave)
  # grep -E and bash 3.2's =~ read the pattern as R does
  ids <- c("session-261215-063751--03-AB12", "session-261215-063751-+0545-AB12",
           "session-261215-063751-EST-AB12", "session-261215-063751--AB12",
           "session-261215-063751---03-AB12", "session-261215-063751-EST-ab12")
  for (id in ids) {
    grep_status <- suppressWarnings(system2(
      "/usr/bin/grep", c("-Eq", shQuote(pattern)), input = id, stdout = FALSE, stderr = FALSE
    ))
    bash_status <- suppressWarnings(system2(
      "/bin/bash", c("-c", shQuote('[[ "$1" =~ $2 ]]'), "match", shQuote(id), shQuote(pattern)),
      stdout = FALSE, stderr = FALSE
    ))
    expect_identical(grep_status == 0L, grepl(pattern, id), info = id)
    expect_identical(bash_status == 0L, grepl(pattern, id), info = id)
  }
})

test_that("test-install checks the launcher's record, and the header of rave session new in launcher.log", {
  code <- ci_test_code("test-install.sh")
  for (text in c(
    'ci_check "launcher.dcf holds the launcher\'s Pid and the port it answers on ($as)"',
    "Library/Logs/RAVE/Launcher/launcher.dcf",
    "Port: $port",
    'ci_check "launcher.log holds the header of rave session new ($as)"',
    "/usr/bin/grep -Eq '^# command: rave (.* )?session new\\$' \\\"\\$HOME/Library/Logs/RAVE/Launcher/launcher.log\\\""
  )) {
    expect_match(code, text, fixed = TRUE, label = text)
  }
  # The supervisor's commands have no logs of their own any more
  for (text in c("Launcher/commands", "session-new*.log", "command_log_path")) {
    expect_false(grepl(text, code, fixed = TRUE), label = text)
  }
})

test_that("the installer's Read Me screen points to the RAVE window and to ~/Library/Logs/RAVE", {
  text <- paste(readLines(file.path(ci_test_installer, "resources", "readme.html")), collapse = "\n")
  expect_false(grepl("rave.log", text, fixed = TRUE))
  expect_false(grepl("opens it in your web browser", text, fixed = TRUE))
  expect_match(text, "RAVE window", fixed = TRUE)
  expect_match(text, "~/Library/Logs/RAVE", fixed = TRUE)
  expect_match(text, "Session-*/", fixed = TRUE)
  expect_false(any(grepl("[^\\x01-\\x7f]", text, perl = TRUE)))
})
