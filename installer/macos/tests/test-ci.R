# Tests for the CI of the RAVE installer for macOS: the scripts in
# installer/macos/ci/ and the workflows .github/workflows/macos-installer.yaml
# and macos-installer-tests.yaml. Run from the repository root:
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
ci_test_stages <- c("r", "library", "assets", "pandoc", "info", "check", "app",
                    "buildtools", "sign", "pkg", "notarize")
ci_test_secrets <- c("MACOS_DEVID_APP_P12", "MACOS_DEVID_INSTALLER_P12", "MACOS_P12_PASSWORD",
                     "NOTARY_KEY_P8", "NOTARY_KEY_ID", "NOTARY_ISSUER_ID")
ci_test_proxies <- c("http_proxy", "https_proxy", "HTTP_PROXY", "HTTPS_PROXY",
                     "ALL_PROXY", "all_proxy")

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
# TRUE, so the triggers are under "on" or "TRUE".
ci_test_read_workflow <- function(path) {
  workflow <- yaml::read_yaml(path)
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

test_that("the installer workflow has its inputs, jobs, outputs and secrets, and runs only what exists", {
  skip_if_not_installed("yaml")
  expect_true(file.exists(ci_test_workflow))
  workflow <- ci_test_read_workflow(ci_test_workflow)
  text <- readLines(ci_test_workflow)
  all_text <- paste(text, collapse = "\n")

  # Started by hand, with five inputs
  expect_named(workflow$triggers, "workflow_dispatch")
  inputs <- workflow$triggers$workflow_dispatch$inputs
  expect_named(inputs, c("r_version", "build_id", "sign", "notarize", "release"))
  expect_identical(inputs$r_version$default, "release")
  expect_true(isTRUE(inputs$build_id$required))
  expect_identical(c(inputs$sign$default, inputs$notarize$default, inputs$release$default),
                   c(TRUE, TRUE, FALSE))
  for (name in c("sign", "notarize", "release")) {
    expect_identical(inputs[[name]]$type, "boolean")
  }

  # The jobs: a build, four tests on fresh runners, and the draft release,
  # the only job that may write to the repository
  expect_identical(workflow$permissions, list(contents = "read"))
  jobs <- workflow$jobs
  tests <- c("test-install", "test-other-r", "test-replace", "test-official-rave")
  expect_named(jobs, c("build", tests, "release"))
  for (job in c("build", tests)) {
    expect_identical(jobs[[job]][["runs-on"]], "macos-15", label = job)
  }
  for (job in tests) {
    expect_identical(jobs[[job]]$needs, "build", label = job)
    job_runs <- vapply(ci_test_runs(list(jobs = jobs[job])), function(step) step$run, "")
    expect_true(any(grepl(sprintf("installer/macos/ci/%s.sh", job), job_runs, fixed = TRUE)),
                label = sprintf("job %s runs ci/%s.sh", job, job))
  }
  build_runs <- vapply(ci_test_runs(list(jobs = jobs["build"])), function(step) step$run, "")
  expect_true(any(grepl("installer/macos/ci/setup-signing.sh", build_runs, fixed = TRUE)))
  expect_true(any(grepl("installer/macos/build.sh", build_runs, fixed = TRUE)))
  expect_setequal(unlist(jobs$release$needs), c("build", tests))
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

  # The secrets: the six that setup-signing.sh needs and the README lists
  secrets <- unique(sub("secrets.", "", regmatches(all_text, gregexpr("secrets[.][A-Z0-9_]+", all_text))[[1]],
                        fixed = TRUE))
  expect_setequal(secrets, ci_test_secrets)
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

test_that("the build job uploads the build's logs before build B+1 rewrites some of them, and B+1's when it fails", {
  skip_if_not_installed("yaml")
  steps <- ci_test_read_workflow(ci_test_workflow)$jobs$build$steps
  ids <- vapply(steps, function(step) ci_test_or(step$id, ""), "")
  uploads <- vapply(steps, function(step) {
    if (identical(step$uses, "actions/upload-artifact@v4")) ci_test_or(step$with$name, "") else ""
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

test_that("the tests workflow runs every installer test offline, without TEST_INSTALLATION", {
  skip_if_not_installed("yaml")
  expect_true(file.exists(ci_test_tests_workflow))
  workflow <- ci_test_read_workflow(ci_test_tests_workflow)

  expect_setequal(names(workflow$triggers), c("push", "pull_request", "workflow_dispatch"))
  for (event in c("push", "pull_request")) {
    expect_true(all(c("installer/**", "R/**", "inst/shell/**", "DESCRIPTION",
                      ".github/workflows/macos-installer*.yaml") %in% workflow$triggers[[event]]$paths),
                label = sprintf("the %s paths", event))
  }
  expect_identical(workflow$permissions, list(contents = "read"))
  expect_identical(ci_test_run_problems(workflow), character())

  # TEST_INSTALLATION is never set (with it, ravemanager's installs stop at
  # the first error, R/install.R): in no env block, and in no run block
  steps <- unlist(lapply(workflow$jobs, function(job) job$steps), recursive = FALSE)
  envs <- c(list(workflow$env), lapply(workflow$jobs, function(job) job$env),
            lapply(steps, function(step) step$env))
  expect_false(any(vapply(envs, function(env) "TEST_INSTALLATION" %in% names(env), logical(1))))
  runs <- vapply(Filter(function(step) !is.null(step$run), steps), function(step) step$run, "")
  expect_false(any(grepl("TEST_INSTALLATION", runs, fixed = TRUE)))

  # One step runs every test file, offline; an earlier one installs what
  # the tests need
  runs_tests <- Filter(function(step) !is.null(step$run) &&
                         grepl("installer/macos/tests/test-*.R", step$run, fixed = TRUE), steps)
  expect_length(runs_tests, 1L)
  for (proxy in ci_test_proxies) {
    expect_identical(runs_tests[[1]]$env[[proxy]], "http://127.0.0.1:9", label = proxy)
  }
  for (package in c("testthat", "withr", "httpuv", "yaml", "docopt", "rave")) {
    expect_match(paste(runs, collapse = "\n"), sprintf('"%s"', package), fixed = TRUE,
                 label = package)
  }
})
