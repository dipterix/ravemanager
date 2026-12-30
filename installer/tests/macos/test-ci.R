# Tests for the CI of the RAVE installer for macOS: the scripts in
# installer/macos/ci/, and that git ignores no file CI needs. Run from the
# repository root:
# env -u TEST_INSTALLATION Rscript -e 'testthat::test_file("installer/tests/macos/test-ci.R", stop_on_failure = TRUE)'
#
# Offline, and no test runs a CI script: those install the pkg, add an
# account and change the firewall, and run on GitHub's runners only. The tests
# check the scripts' bash with bash -n, run the functions of ci/lib.sh that
# only read text, in an environment that has only PATH, HOME and the
# variables a test gives (so GitHub's own variables never reach them, even
# when these tests run on a runner), and compare the id patterns the scripts
# hold with ravemanager's. They do not check what the scripts, the workflows
# or the README say.

library(testthat)

ci_test_installer <- local({
  here <- tryCatch(testthat::test_path(), error = function(e) ".")
  candidates <- c(file.path(here, "..", "..", "macos"), file.path("installer", "macos"))
  found <- candidates[file.exists(file.path(candidates, "ci", "lib.sh")) &
                        file.exists(file.path(candidates, "build.sh"))]
  if (!length(found)) {
    stop("Cannot find installer/macos; run the tests from the repository root")
  }
  normalizePath(found[[1]])
})

ci_test_checkout <- normalizePath(file.path(ci_test_installer, "..", ".."))
ci_test_ci <- file.path(ci_test_installer, "ci")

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

# The files and folders under installer/ that git ignores in the checkout
# `dir`, except the build folder installer/macos/build/, Finder's .DS_Store
# files and what is in the cert broker's folder installer/cert-broker/ (its
# private files, such as allowed_ips.txt, must stay out of git, and the pkg
# build reads nothing there). CI builds from a git checkout, which lacks
# every ignored file.
ci_test_ignored <- function(dir) {
  ignored <- system2("git", c("-C", shQuote(dir), "ls-files", "--others", "--ignored",
                              "--exclude-standard", "--directory", "--", "installer/"),
                     stdout = TRUE)
  ignored[!startsWith(ignored, "installer/macos/build/") &
          !startsWith(ignored, "installer/cert-broker/") &
          !grepl("(^|/)[.]DS_Store$", ignored)]
}

# A CI script's lines without comments and blank lines, trimmed, as one text
ci_test_code <- function(script) {
  lines <- trimws(readLines(file.path(ci_test_ci, script)))
  paste(lines[nzchar(lines) & !startsWith(lines, "#")], collapse = "\n")
}

# ravemanager:::session_id_pattern, read from this checkout's
# R/cli-sessions.R (the installed ravemanager may be older)
ci_test_session_id_pattern <- function() {
  for (expr in parse(file.path(ci_test_checkout, "R", "cli-sessions.R"), keep.source = FALSE)) {
    if (is.call(expr) && identical(expr[[1]], as.name("<-")) &&
        identical(expr[[2]], as.name("session_id_pattern"))) {
      return(eval(expr[[3]], baseenv()))
    }
  }
  stop("R/cli-sessions.R has no session_id_pattern")
}

# ---- The checkout ----------------------------------------------------------------

test_that("git ignores nothing the pkg build needs under installer/, so CI's checkout has every file", {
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

# ---- The id patterns ------------------------------------------------------------

test_that("the job id pattern of test-install.sh is ravemanager's", {
  pattern <- NULL
  for (expr in parse(file.path(ci_test_checkout, "R", "cli-jobs.R"), keep.source = FALSE)) {
    if (is.call(expr) && identical(expr[[1]], as.name("<-")) && identical(expr[[2]], as.name("job_id_pattern"))) {
      pattern <- eval(expr[[3]], baseenv())
    }
  }
  expect_true(is.character(pattern) && length(pattern) == 1L)
  expect_match(ci_test_code("test-install.sh"), sprintf("/usr/bin/grep -Eq '%s'", pattern), fixed = TRUE)
  # grep -E reads the pattern as R does
  for (id in c("job-261216-143005-AB12", "job-261216-143005-ab12", "job-261216-143005-AB1",
               "job-2612-143005-AB12", "xjob-261216-143005-AB12")) {
    grep_status <- suppressWarnings(system2(
      "/usr/bin/grep", c("-Eq", shQuote(pattern)), input = id, stdout = FALSE, stderr = FALSE
    ))
    expect_identical(grep_status == 0L, grepl(pattern, id), info = id)
  }
})

test_that("the session id patterns of test-install.sh and the rave front are ravemanager's", {
  pattern <- ci_test_session_id_pattern()
  # A zone without letters gives a signed offset, such as -03
  expect_true(grepl(pattern, "session-261215-063751--03-AB12"))
  expect_match(ci_test_code("test-install.sh"), sprintf("/usr/bin/grep -Eq '%s'", pattern),
               fixed = TRUE)
  # The front (installer/cli) matches the whole word, so its pattern has no ^ and $
  front <- readLines(file.path(ci_test_installer, "..", "cli", "rave_cli", "sessions.py"))
  expect_true(sprintf('SESSION_ID = r"%s"', sub("^\\^(.*)\\$$", "\\1", pattern)) %in% front)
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
