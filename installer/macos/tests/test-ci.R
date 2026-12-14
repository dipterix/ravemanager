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
ci_test_stages <- c("r", "library", "assets", "pandoc", "info", "check", "app",
                    "buildtools", "sign", "pkg", "notarize")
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

test_that("every workflow uses the newest majors of GitHub's checkout and artifact actions", {
  # Their older majors run on Node.js 20, which GitHub's runners warn is
  # deprecated
  skip_if_not_installed("yaml")
  newest <- c("actions/checkout" = "v7", "actions/upload-artifact" = "v7",
              "actions/download-artifact" = "v8")
  for (file in ci_test_workflows) {
    uses <- ci_test_uses(ci_test_read_workflow(file))
    for (action in names(newest)) {
      found <- unique(uses[startsWith(uses, paste0(action, "@"))])
      expect_identical(found, if (length(found)) paste0(action, "@", newest[[action]]) else character(),
                       label = sprintf("%s in %s", action, basename(file)))
    }
  }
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

  # The jobs: a build; the unit tests and four install tests on fresh
  # runners; notarize, once all of them passed; and the draft release, the
  # only job that may write to the repository
  expect_identical(workflow$permissions, list(contents = "read"))
  jobs <- workflow$jobs
  tests <- c("test-install", "test-other-r", "test-replace", "test-official-rave")
  expect_named(jobs, c("build", "unit-tests", tests, "remove-pkg-next", "notarize", "release"))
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
  for (job in setdiff(names(jobs), "remove-pkg-next")) {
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
