# Tests for the build: installer/macos/build.sh (options, the stage runner,
# the hermetic environment and the R-minor guard), the info stage, and the
# helpers the steps use (installer/macos/R/helpers.R). Run from the repository
# root:
# env -u TEST_INSTALLATION Rscript -e 'testthat::test_file("installer/macos/tests/test-build.R", stop_on_failure = TRUE)'
#
# Everything here is offline. Every run of build.sh gets a clean environment,
# the dead proxy http://127.0.0.1:9, a scratch HOME and TMPDIR, and a build
# folder under tempdir() (in the stage-runner test, one whose path has a space
# and parentheses, like ~/Dropbox (Personal)). No test runs the r, library,
# assets or pandoc stages, or the smoke start: tests of the stage runner use
# stand-in steps from a folder named by RAVE_BUILD_STEPS, and the guard test
# uses a stand-in Rscript (RAVE_BUILD_RSCRIPT).

library(testthat)

build_test_installer <- local({
  here <- tryCatch(testthat::test_path(), error = function(e) ".")
  candidates <- c(file.path(here, ".."), file.path("installer", "macos"), "..")
  found <- candidates[file.exists(file.path(candidates, "R", "helpers.R")) &
                        file.exists(file.path(candidates, "tests", "test-build.R"))]
  if (!length(found)) {
    stop("Cannot find installer/macos; run the tests from the repository root")
  }
  normalizePath(found[[1]])
})
source(file.path(build_test_installer, "R", "helpers.R"), local = FALSE)

build_test_checkout <- normalizePath(file.path(build_test_installer, "..", ".."))
build_test_script <- file.path(build_test_installer, "build.sh")
build_test_cran_rscript <- "/Library/Frameworks/R.framework/Resources/bin/Rscript"
build_test_dead_proxy <- "http://127.0.0.1:9"
build_test_proxies <- c("http_proxy", "https_proxy", "HTTP_PROXY", "HTTPS_PROXY",
                        "ALL_PROXY", "all_proxy")
build_test_stages <- c("r", "library", "assets", "pandoc", "info", "check", "app",
                       "buildtools", "sign", "pkg", "notarize")
build_test_fields <- c("BuildId", "Date", "RVersion", "RMinor", "FrameworkDir", "Arch",
                       "MinMacOS", "RavemanagerCommit", "PipelinesCommit",
                       "GistsCommit", "PandocVersion", "Templates")
build_test_dead_env <- stats::setNames(
  rep(build_test_dead_proxy, length(build_test_proxies)), build_test_proxies
)

# A scratch folder with a HOME and a TMPDIR, removed when the calling test
# ends (made writable first: the smoke layout has read-only folders)
build_test_scratch <- function(env = parent.frame()) {
  tmp <- tempfile("rave-build-test-")
  dir.create(file.path(tmp, "home"), recursive = TRUE)
  dir.create(file.path(tmp, "tmp"))
  withr::defer({
    system2("/bin/chmod", c("-R", "u+w", shQuote(tmp)), stdout = FALSE, stderr = FALSE)
    unlink(tmp, recursive = TRUE)
  }, envir = env)
  normalizePath(tmp)
}

# Runs build.sh with `args` in a clean environment: only the variables below,
# plus `env` (an NA value removes a variable). stdout and stderr are kept
# apart.
run_build <- function(tmp, args = character(), env = character()) {
  user <- Sys.info()[["user"]]
  vars <- c(
    HOME = file.path(tmp, "home"),
    PATH = "/usr/bin:/bin:/usr/sbin:/sbin",
    TMPDIR = file.path(tmp, "tmp"),
    LANG = "en_US.UTF-8",
    USER = user,
    LOGNAME = user
  )
  vars[build_test_proxies] <- build_test_dead_proxy
  vars[names(env)] <- env
  vars <- vars[!is.na(vars)]
  out <- tempfile("stdout-", tmpdir = tmp)
  err <- tempfile("stderr-", tmpdir = tmp)
  status <- suppressWarnings(system2(
    "/usr/bin/env",
    c("-i", shQuote(paste0(names(vars), "=", vars)), "/bin/bash",
      shQuote(build_test_script), shQuote(args)),
    stdout = out, stderr = err, timeout = 900
  ))
  list(
    status = as.integer(status),
    stdout = readLines(out, warn = FALSE),
    stderr = readLines(err, warn = FALSE)
  )
}

# A stand-in for CRAN's Rscript: it records each call and prints `version`
fake_build_rscript <- function(tmp, version = "4.6.2") {
  calls <- file.path(tmp, "rscript calls.txt")
  path <- file.path(tmp, "fake Rscript")
  writeLines(c(
    "#!/bin/bash",
    sprintf("printf '%%s\\n' \"$*\" >> %s", shQuote(calls)),
    sprintf("echo %s", version)
  ), path)
  Sys.chmod(path, "0755", use_umask = FALSE)
  structure(path, calls = calls)
}

fake_build_rscript_calls <- function(rscript) {
  calls <- attr(rscript, "calls")
  if (file.exists(calls)) readLines(calls, warn = FALSE) else character()
}

# A folder of stand-in step scripts, for RAVE_BUILD_STEPS
fake_steps <- function(tmp, steps) {
  dir <- file.path(tmp, "stand-in steps")
  dir.create(dir, showWarnings = FALSE)
  for (file in names(steps)) {
    writeLines(steps[[file]], file.path(dir, file))
  }
  normalizePath(dir)
}

# The CRAN R's full version and minor, as build.sh probes them
build_test_installed_r <- function() {
  skip_if_not(file.exists(build_test_cran_rscript), "CRAN's R is not installed")
  out <- system2(
    build_test_cran_rscript,
    c("--vanilla", "-e", shQuote('cat(R.version$major, ".", R.version$minor, "\\n", sep = "")')),
    stdout = TRUE, env = paste0(names(build_test_dead_env), "=", build_test_dead_env)
  )
  version <- trimws(out[[length(out)]])
  list(version = version, minor = sub("^([0-9]+[.][0-9]+).*$", "\\1", version))
}

# A tiny package installed into `lib`, for the load check
build_test_package <- function(tmp, name, lib, imports = character(), fail_on_load = FALSE,
                               lib_paths = lib) {
  src <- file.path(tmp, "package sources", name)
  dir.create(file.path(src, "R"), recursive = TRUE)
  desc <- c(
    paste("Package:", name), "Version: 0.0.1", "Title: Stand-in Package for Tests",
    "Description: Used by the tests of the RAVE installer build.", "License: MIT",
    "Author: Test", "Maintainer: Test <test@example.com>"
  )
  if (length(imports)) {
    desc <- c(desc, paste("Imports:", paste(imports, collapse = ", ")))
  }
  writeLines(desc, file.path(src, "DESCRIPTION"))
  writeLines(c(sprintf("export(hello_%s)", name), sprintf("import(%s)", imports)),
             file.path(src, "NAMESPACE"))
  code <- sprintf("hello_%s <- function() 'hello'", name)
  if (fail_on_load) {
    code <- c(code, ".onLoad <- function(libname, pkgname) stop('this package cannot load')")
  }
  writeLines(code, file.path(src, "R", "code.R"))
  dir.create(lib, recursive = TRUE, showWarnings = FALSE)
  out <- suppressWarnings(system2(
    file.path(R.home("bin"), "R"),
    c("CMD", "INSTALL", "--no-docs", "--no-test-load", "-l", shQuote(lib), shQuote(src)),
    stdout = TRUE, stderr = TRUE,
    env = paste0("R_LIBS=", shQuote(paste(lib_paths, collapse = ":")))
  ))
  if (!file.exists(file.path(lib, name, "DESCRIPTION"))) {
    stop("R CMD INSTALL of ", name, " failed:\n", paste(out, collapse = "\n"))
  }
  invisible(file.path(lib, name))
}

# ---- Options ----------------------------------------------------------------

test_that("--help prints the usage with every option and stage, and runs no R", {
  tmp <- build_test_scratch()
  rscript <- fake_build_rscript(tmp)
  for (flag in c("--help", "-h")) {
    res <- run_build(tmp, flag, env = c(RAVE_BUILD_RSCRIPT = rscript))
    expect_identical(res$status, 0L, info = paste(res$stderr, collapse = "\n"))
    usage <- paste(res$stdout, collapse = "\n")
    for (option in c("--r-version", "--build-id", "--build-dir", "--stages", "--no-sign",
                     "--no-notarize", "--help")) {
      expect_match(usage, option, fixed = TRUE)
    }
    expect_match(usage, paste(build_test_stages, collapse = ", "), fixed = TRUE)
    expect_match(usage, "release", fixed = TRUE)
    expect_identical(res$stderr, character())
  }
  expect_length(fake_build_rscript_calls(rscript), 0L)
})

test_that("an unknown option, or an option without its value, prints the usage on stderr", {
  tmp <- build_test_scratch()
  rscript <- fake_build_rscript(tmp)
  res <- run_build(tmp, c("--bogus"), env = c(RAVE_BUILD_RSCRIPT = rscript))
  expect_identical(res$status, 1L)
  expect_identical(res$stdout, character())
  expect_identical(res$stderr[[1]], "Unknown option: --bogus")
  expect_true("Usage:" %in% res$stderr)

  res <- run_build(tmp, c("--stages", "info", "--build-id"), env = c(RAVE_BUILD_RSCRIPT = rscript))
  expect_identical(res$status, 1L)
  expect_identical(res$stderr[[1]], "Option --build-id needs a value.")
  expect_true("Usage:" %in% res$stderr)
  expect_length(fake_build_rscript_calls(rscript), 0L)
})

test_that("a build id that is not YYYY.MM.N is refused", {
  tmp <- build_test_scratch()
  rscript <- fake_build_rscript(tmp)
  for (id in c("2026.13.0", "26.12.0", "2026.12", "2026.12.x", "2026-12-0", "2026.12.0.1")) {
    res <- run_build(tmp, c("--build-id", id, "--build-dir", file.path(tmp, "b")),
                     env = c(RAVE_BUILD_RSCRIPT = rscript))
    expect_identical(res$status, 1L, info = id)
    expect_identical(
      res$stderr,
      sprintf("--build-id must be YYYY.MM.N, for example 2026.12.0 (got: %s).", id)
    )
  }
  # --opt=value works too
  res <- run_build(tmp, c("--build-id=2026.00.1", paste0("--build-dir=", file.path(tmp, "b"))),
                   env = c(RAVE_BUILD_RSCRIPT = rscript))
  expect_identical(res$stderr, "--build-id must be YYYY.MM.N, for example 2026.12.0 (got: 2026.00.1).")
  expect_false(dir.exists(file.path(tmp, "b")))
  expect_length(fake_build_rscript_calls(rscript), 0L)
})

test_that("an unknown stage is refused with the list of stages", {
  tmp <- build_test_scratch()
  rscript <- fake_build_rscript(tmp)
  res <- run_build(tmp, c("--stages", "r,foo", "--build-dir", file.path(tmp, "b")),
                   env = c(RAVE_BUILD_RSCRIPT = rscript))
  expect_identical(res$status, 1L)
  expect_identical(res$stderr, paste0(
    "Unknown stage: foo. Valid stages: ", paste(build_test_stages, collapse = ", "), "."
  ))
  res <- run_build(tmp, c("--stages", ",", "--build-dir", file.path(tmp, "b")),
                   env = c(RAVE_BUILD_RSCRIPT = rscript))
  expect_identical(res$status, 1L)
  expect_identical(res$stderr, "--stages needs at least one stage.")
  expect_false(dir.exists(file.path(tmp, "b")))
  expect_length(fake_build_rscript_calls(rscript), 0L)
})

# The check runs after the guard (with every stage by default, the guard must
# still answer first), so the version probe is the one R call
test_that("a stage whose step is not written yet fails before anything runs", {
  tmp <- build_test_scratch()
  rscript <- fake_build_rscript(tmp)
  steps <- fake_steps(tmp, list("r.sh" = c("#!/bin/bash", "exit 0"),
                                "info.R" = "invisible(NULL)"))
  b <- file.path(tmp, "b")
  res <- run_build(tmp, c("--stages", "pkg,info,r", "--build-dir", b),
                   env = c(RAVE_BUILD_RSCRIPT = rscript, RAVE_BUILD_STEPS = steps))
  expect_identical(res$status, 1L)
  expect_identical(res$stderr, sprintf("Stage pkg is not built yet: no pkg.sh or pkg.R in %s.", steps))
  expect_identical(res$stdout, character())
  expect_false(dir.exists(b))
  calls <- fake_build_rscript_calls(rscript)
  expect_length(calls, 1L)
  expect_match(calls, "^--vanilla -e ")

  # Both a .sh and a .R step for one stage
  writeLines("invisible(NULL)", file.path(steps, "r.R"))
  res <- run_build(tmp, c("--stages", "r", "--build-dir", b),
                   env = c(RAVE_BUILD_RSCRIPT = rscript, RAVE_BUILD_STEPS = steps))
  expect_identical(res$status, 1L)
  expect_identical(res$stderr, sprintf("Stage r has two steps, r.sh and r.R, in %s; keep one.", steps))
  expect_false(dir.exists(b))

  # The real steps folder: a stage of a later task
  real_steps <- file.path(build_test_installer, "steps")
  later <- c("app", "buildtools", "sign", "pkg", "notarize")
  missing <- later[!file.exists(file.path(real_steps, paste0(later, ".sh"))) &
                     !file.exists(file.path(real_steps, paste0(later, ".R")))]
  skip_if(length(missing) == 0L, "every stage has its step now")
  res <- run_build(tmp, c("--stages", missing[[1]], "--build-dir", b),
                   env = c(RAVE_BUILD_RSCRIPT = rscript))
  expect_identical(res$status, 1L)
  expect_identical(res$stderr, sprintf(
    "Stage %s is not built yet: no %s.sh or %s.R in %s.",
    missing[[1]], missing[[1]], missing[[1]], normalizePath(real_steps)
  ))
  expect_false(dir.exists(b))
  calls <- fake_build_rscript_calls(rscript)
  expect_true(all(grepl("^--vanilla -e ", calls)))

  # With every stage (the default), the first stage without its step
  res <- run_build(tmp, c("--build-dir", b), env = c(RAVE_BUILD_RSCRIPT = rscript))
  expect_identical(res$status, 1L)
  expect_identical(res$stderr, sprintf(
    "Stage %s is not built yet: no %s.sh or %s.R in %s.",
    missing[[1]], missing[[1]], missing[[1]], normalizePath(real_steps)
  ))
  expect_false(dir.exists(b))
})

test_that("a build folder inside the checkout is refused", {
  tmp <- build_test_scratch()
  rscript <- fake_build_rscript(tmp)
  for (inside in c(
    file.path(build_test_checkout, sprintf("rave-build-test-%d", Sys.getpid())),
    file.path(build_test_installer, "build", sprintf("b%d", Sys.getpid())),
    build_test_checkout
  )) {
    res <- run_build(tmp, c("--build-dir", inside), env = c(RAVE_BUILD_RSCRIPT = rscript))
    expect_identical(res$status, 1L)
    expect_identical(res$stderr, paste(
      "The build folder must be outside the ravemanager checkout, because R CMD build",
      "copies the checkout:", inside
    ))
  }
  expect_false(dir.exists(file.path(build_test_checkout, sprintf("rave-build-test-%d", Sys.getpid()))))
  expect_false(dir.exists(file.path(build_test_installer, "build", sprintf("b%d", Sys.getpid()))))
  expect_length(fake_build_rscript_calls(rscript), 0L)
})

# ---- The R-minor guard --------------------------------------------------------

test_that("a target of another R minor stops before any download", {
  tmp <- build_test_scratch()
  rscript <- fake_build_rscript(tmp, "4.6.2")
  x <- file.path(tmp, "x")
  res <- run_build(tmp, c("--r-version", "4.5.3", "--build-dir", x),
                   env = c(RAVE_BUILD_RSCRIPT = rscript))
  expect_false(res$status == 0L)
  expect_identical(res$stderr, "R 4.5 is not the R installed here (4.6); build it in CI.")
  expect_identical(res$stdout, character())
  # One R call, the version probe; nothing was downloaded and no stage ran
  calls <- fake_build_rscript_calls(rscript)
  expect_length(calls, 1L)
  expect_match(calls[[1]], "--vanilla", fixed = TRUE)
  files <- list.files(x, recursive = TRUE, all.files = TRUE, include.dirs = TRUE)
  expect_false(any(grepl("^(cran|downloads|logs)(/|$)", files)))
  expect_false(dir.exists(x))

  # A version that is not x.y.z is refused before the probe
  res <- run_build(tmp, c("--r-version", "4.6", "--build-dir", x),
                   env = c(RAVE_BUILD_RSCRIPT = rscript))
  expect_identical(res$status, 1L)
  expect_identical(res$stderr,
                   "--r-version must be a full R version such as 4.6.2, or release (got: 4.6).")
  expect_length(fake_build_rscript_calls(rscript), 1L)

  # No CRAN R at all
  res <- run_build(tmp, c("--build-dir", x),
                   env = c(RAVE_BUILD_RSCRIPT = file.path(tmp, "no such Rscript")))
  expect_identical(res$status, 1L)
  expect_identical(res$stderr, sprintf(
    "CRAN's R is not installed here (%s); install it, or build in CI.",
    file.path(tmp, "no such Rscript")
  ))
  expect_false(dir.exists(x))
})

# ---- The stage runner and the hermetic environment ---------------------------

test_that("stages run in their own order, each in the hermetic environment, with a log", {
  build_test_installed_r()
  tmp <- build_test_scratch()
  steps <- fake_steps(tmp, list(
    "r.sh" = c(
      "#!/bin/bash",
      'echo "r ran"',
      '/usr/bin/env | LC_ALL=C sort > "$RAVE_BUILD_DIR/r-env.txt"',
      'echo r >> "$RAVE_BUILD_DIR/order.txt"'
    ),
    "library.R" = c(
      'out <- Sys.getenv("RAVE_BUILD_DIR")',
      'cat("library ran\\n")',
      'writeLines(.libPaths(), file.path(out, "library-libpaths.txt"))',
      'writeLines(sort(names(Sys.getenv())), file.path(out, "library-env.txt"))',
      'writeLines(tempdir(), file.path(out, "library-tempdir.txt"))',
      'cat("library\\n", file = file.path(out, "order.txt"), append = TRUE)'
    ),
    "assets.R" = c(
      'out <- Sys.getenv("RAVE_BUILD_DIR")',
      'writeLines(c(.libPaths()[[1]], Sys.getenv("R_USER_DATA_DIR")), file.path(out, "assets-env.txt"))',
      'cat("assets\\n", file = file.path(out, "order.txt"), append = TRUE)'
    ),
    "info.R" = 'cat("info\\n", file = file.path(Sys.getenv("RAVE_BUILD_DIR"), "order.txt"), append = TRUE)',
    "check.sh" = c("#!/bin/bash", 'echo check >> "$RAVE_BUILD_DIR/order.txt"')
  ))
  # A build folder whose path has a space and parentheses, as in ~/Dropbox (Personal)
  b <- file.path(tmp, "my builds (personal)", "b")
  res <- run_build(
    tmp,
    c("--stages", "check,info, library,assets,r,info", "--build-dir", b, "--build-id", "2026.12.7",
      "--no-sign"),
    env = c(RAVE_BUILD_STEPS = steps, RAVE_TEST_LEAK = "1", RAVE_PIPELINES_COMMIT = "abc123")
  )
  expect_identical(res$status, 0L, info = paste(c(res$stdout, res$stderr), collapse = "\n"))
  b <- normalizePath(b)

  # Canonical order, each stage once
  expect_identical(readLines(file.path(b, "order.txt")), c("r", "library", "assets", "info", "check"))
  # One line per stage, in that order
  stage_lines <- grep("^[a-z]+ [.]{3} ", res$stdout, value = TRUE)
  expect_identical(sub(" .*$", "", stage_lines), c("r", "library", "assets", "info", "check"))
  expect_true(all(grepl("^[a-z]+ [.]{3} done [(][0-9]+ s[)]$", stage_lines)))
  # Each stage's output went to its log
  expect_true(any(grepl("r ran", readLines(file.path(b, "logs", "r.log")), fixed = TRUE)))
  expect_true(any(grepl("library ran", readLines(file.path(b, "logs", "library.log")), fixed = TRUE)))
  for (folder in c("logs", "state", "cran", "downloads", "tools-lib", "smoke", "out", "home",
                   "tmp", file.path("roots", c("build", "shared", "pandoc", "app", "buildtools")))) {
    expect_true(dir.exists(file.path(b, folder)), info = folder)
  }

  # The hermetic environment of a shell step
  env <- readLines(file.path(b, "r-env.txt"))
  has <- function(line) expect_true(line %in% env, info = line)
  has("PATH=/usr/bin:/bin:/usr/sbin:/sbin")
  has(paste0("HOME=", b, "/home"))
  # R's temporary folder: R refuses to start when its path has a space or a tab,
  # so not in the build folder but a new folder in the TMPDIR that build.sh was
  # given, removed when the build ends
  tmpdir <- sub("^TMPDIR=", "", grep("^TMPDIR=", env, value = TRUE))
  expect_length(tmpdir, 1L)
  expect_true(startsWith(tmpdir, paste0(file.path(tmp, "tmp"), "/rave-build.")), info = tmpdir)
  expect_false(grepl("[[:space:]]", tmpdir))
  expect_false(dir.exists(tmpdir))
  has("LANG=en_US.UTF-8")
  has("PKG_USE_BIOCONDUCTOR=false")
  has(paste0("R_PKG_CACHE_DIR=", b, "/cache"))
  has(paste0("RAVE_BUILD_DIR=", b))
  has("RAVE_BUILD_ID=2026.12.7")
  has("RAVE_BUILD_SIGN=false")
  has("RAVE_BUILD_NOTARIZE=true")
  has(paste0("RAVE_BUILD_INSTALLER=", build_test_installer))
  has(paste0("RAVE_BUILD_CHECKOUT=", build_test_checkout))
  has("RAVE_PIPELINES_COMMIT=abc123")
  for (proxy in build_test_proxies) {
    has(paste0(proxy, "=", build_test_dead_proxy))
  }
  no_library <- sub("^R_LIBS_USER=", "", grep("^R_LIBS_USER=", env, value = TRUE))
  expect_length(no_library, 1L)
  expect_false(file.exists(no_library))
  expect_true(paste0("R_LIBS_SITE=", no_library) %in% env)
  expect_false(any(startsWith(env, "RAVE_TEST_LEAK=")))
  expect_false(any(startsWith(env, "R_LIBS=")))

  # An R step: its R_LIBS, and nothing from the user's own libraries
  libpaths <- readLines(file.path(b, "library-libpaths.txt"))
  expect_identical(libpaths[[1]], file.path(b, "tools-lib"))
  expect_identical(libpaths[[length(libpaths)]], normalizePath(.Library))
  expect_length(libpaths, 2L)
  expect_true(startsWith(readLines(file.path(b, "library-tempdir.txt")), paste0(tmpdir, "/")))
  expect_false("RAVE_TEST_LEAK" %in% readLines(file.path(b, "library-env.txt")))
  expect_identical(
    readLines(file.path(b, "assets-env.txt")),
    c(file.path(b, "roots", "build", "library"), file.path(b, "roots", "shared"))
  )

  # --no-sign and --no-notarize are recorded for the later stages
  run <- read.dcf(file.path(b, "state", "run.dcf"))
  expect_identical(unname(run[1, c("Sign", "Notarize")]), c("false", "true"))
})

test_that("a failing stage stops the build and shows the end of its log", {
  build_test_installed_r()
  tmp <- build_test_scratch()
  steps <- fake_steps(tmp, list(
    "r.sh" = c("#!/bin/bash", 'for i in $(seq 1 30); do echo "line $i"; done', "exit 3"),
    "info.R" = 'cat("info\\n", file = file.path(Sys.getenv("RAVE_BUILD_DIR"), "order.txt"), append = TRUE)'
  ))
  b <- file.path(tmp, "b")
  res <- run_build(tmp, c("--stages", "r,info", "--build-dir", b, "--build-id", "2026.12.7"),
                   env = c(RAVE_BUILD_STEPS = steps))
  expect_identical(res$status, 1L)
  b <- normalizePath(b)
  expect_true(any(grepl("^r [.]{3} failed [(][0-9]+ s[)]$", res$stdout)), info = paste(res$stdout, collapse = "\n"))
  expect_true("  line 30" %in% res$stderr)
  expect_true("  line 11" %in% res$stderr)
  expect_false("  line 10" %in% res$stderr)
  expect_true(paste("Log:", file.path(b, "logs", "r.log")) %in% res$stderr)
  expect_false(file.exists(file.path(b, "order.txt")))
  expect_false(file.exists(file.path(b, "logs", "info.log")))
})

# ---- The info stage ---------------------------------------------------------------

build_test_info_state <- function(b, r) {
  build_state_write(b, "r", list(RVersion = r$version, RMinor = r$minor, FrameworkDir = r$minor,
                                 MinMacOS = "14.0", RPkg = "cran/R-test-arm64.pkg"))
  build_state_write(b, "library", list(RavemanagerCommit = paste0(strrep("a", 40), "-dirty")))
  build_state_write(b, "assets", list(PipelinesCommit = strrep("b", 40),
                                      GistsCommit = strrep("c", 40),
                                      Templates = "cvs_avg35_inMNI152,fsaverage,N27"))
  build_state_write(b, "pandoc", list(PandocVersion = "3.7.0.2"))
  manager <- file.path(b, "roots", "build", "library", "ravemanager")
  dir.create(manager, recursive = TRUE)
  version <- read.dcf(file.path(build_test_checkout, "DESCRIPTION"), fields = "Version")[1, 1]
  writeLines(c("Package: ravemanager", paste("Version:", version)), file.path(manager, "DESCRIPTION"))
}

test_that("the info stage writes BUILD, profile.dcf and bin/rave from the state", {
  r <- build_test_installed_r()
  tmp <- build_test_scratch()
  b <- file.path(tmp, "b")
  dir.create(file.path(b, "state"), recursive = TRUE)
  build_test_info_state(b, r)

  res <- run_build(tmp, c("--stages", "info", "--build-dir", b, "--build-id", "2026.12.5"))
  expect_identical(res$status, 0L, info = paste(c(res$stdout, res$stderr), collapse = "\n"))
  expect_true(any(grepl("^info [.]{3} done", res$stdout)))

  build <- read.dcf(file.path(b, "roots", "build", "BUILD"))
  expect_identical(nrow(build), 1L)
  expect_identical(colnames(build), build_test_fields)
  expect_identical(unname(build[1, ]), c(
    "2026.12.5", format(Sys.Date()), r$version, r$minor, r$minor, "arm64", "14.0",
    paste0(strrep("a", 40), "-dirty"), strrep("b", 40), strrep("c", 40), "3.7.0.2",
    "cvs_avg35_inMNI152,fsaverage,N27"
  ))

  expected <- tempfile(fileext = ".dcf", tmpdir = tmp)
  write_installer_profile(expected)
  expect_identical(
    unname(tools::md5sum(file.path(b, "roots", "build", "profile.dcf"))),
    unname(tools::md5sum(expected))
  )

  rave <- file.path(b, "roots", "build", "bin", "rave")
  expect_identical(
    unname(tools::md5sum(rave)),
    unname(tools::md5sum(file.path(build_test_installer, "payload", "bin", "rave")))
  )
  expect_identical(format(file.info(rave)$mode), "755")

  uninstall <- file.path(build_test_installer, "payload", "uninstall.sh")
  log <- readLines(file.path(b, "logs", "info.log"))
  if (file.exists(uninstall)) {
    expect_true(file.exists(file.path(b, "roots", "build", "uninstall.sh")))
  } else {
    expect_false(file.exists(file.path(b, "roots", "build", "uninstall.sh")))
    expect_true(any(grepl("uninstall.sh", log, fixed = TRUE)))
  }
})

test_that("the info stage names the stage to run when the state lacks a fact", {
  r <- build_test_installed_r()
  tmp <- build_test_scratch()
  b <- file.path(tmp, "b")
  dir.create(file.path(b, "state"), recursive = TRUE)
  build_test_info_state(b, r)
  unlink(file.path(b, "state", "pandoc.dcf"))

  res <- run_build(tmp, c("--stages", "info", "--build-dir", b, "--build-id", "2026.12.5"))
  expect_identical(res$status, 1L)
  expect_true(any(grepl("PandocVersion", res$stderr, fixed = TRUE)), info = paste(res$stderr, collapse = "\n"))
  expect_true(any(grepl("run stage pandoc first", res$stderr, fixed = TRUE)))
  expect_false(file.exists(file.path(b, "roots", "build", "BUILD")))

  # State from another R version
  build_state_write(b, "pandoc", list(PandocVersion = "3.7.0.2"))
  build_state_write(b, "r", list(RVersion = "9.9.1", RMinor = "9.9", FrameworkDir = "9.9",
                                 MinMacOS = "14.0", RPkg = "cran/R-9.9.1-arm64.pkg"))
  res <- run_build(tmp, c("--stages", "info", "--build-dir", b, "--build-id", "2026.12.5"))
  expect_identical(res$status, 1L)
  expect_true(any(grepl(sprintf("stage r recorded R 9.9.1, but this build is for R %s; run stage r again.",
                                r$version), res$stderr, fixed = TRUE)),
              info = paste(res$stderr, collapse = "\n"))
})

# ---- Helpers: state, pins and package sets -----------------------------------------

test_that("the build state reads back what each stage wrote", {
  tmp <- build_test_scratch()
  dir.create(file.path(tmp, "state"))
  build_state_write(tmp, "r", list(RVersion = "4.6.2", FrameworkDir = "4.6"))
  build_state_write(tmp, "assets", list(PipelinesCommit = "abc", Templates = "a, b"))
  state <- build_state_read(tmp)
  expect_identical(state[["RVersion"]], "4.6.2")
  expect_identical(state[["Templates"]], "a, b")
  expect_identical(sort(names(state)), sort(c("RVersion", "FrameworkDir", "PipelinesCommit", "Templates")))
  expect_identical(build_state_need(state, c("RVersion", "PipelinesCommit")),
                   c(RVersion = "4.6.2", PipelinesCommit = "abc"))
  expect_error(build_state_need(state, c("PandocVersion", "GistsCommit")),
               "run stage pandoc first", fixed = TRUE)
  expect_error(build_state_need(state, "GistsCommit"), "run stage assets first", fixed = TRUE)
  # A stage writes its file again from scratch
  build_state_write(tmp, "r", list(RVersion = "4.6.1"))
  expect_identical(build_state_read(tmp)[["RVersion"]], "4.6.1")
  expect_false("FrameworkDir" %in% names(build_state_read(tmp)))
})

test_that("pins.dcf holds the pins, one record and no comment lines", {
  pins_file <- file.path(build_test_installer, "pins.dcf")
  pins <- read_pins(pins_file)
  expect_identical(names(pins), c("PandocVersion", "PipelinesRepo", "GistsRepo", "Templates"))
  expect_identical(pins$PandocVersion, "3.7.0.2")
  expect_identical(pins$PipelinesRepo, "rave-ieeg/rave-pipelines")
  expect_identical(pins$GistsRepo, "rave-ieeg/rave-gists")
  expect_identical(pins$Templates, c("cvs_avg35_inMNI152", "fsaverage", "N27"))
  # read.dcf() skips '#' lines only from R 4.6.0; CI builds older R too
  expect_false(any(startsWith(readLines(pins_file), "#")))
})

test_that("the package sets come from R/aaa.R, without rave_devops", {
  sets <- rave_package_sets(file.path(build_test_checkout, "R", "aaa.R"))
  expect_identical(names(sets), c("rave_depends", "rave_packages", "rave_suggests"))
  expect_true("ravepipeline" %in% sets$rave_depends)
  expect_true("ravebuiltins" %in% sets$rave_packages)
  shipped <- shipped_packages(sets)
  expect_true(all(c("rave", "pak", "docopt", "threeBrain", "rutabaga") %in% shipped))
  expect_false(anyDuplicated(shipped) > 0)
  # Only in rave_devops
  expect_false(any(c("lintr", "devtools", "usethis") %in% shipped))
  expect_false("ravemanager" %in% shipped)
})

test_that("the pipelines' packages that no library has are listed, through every sub-pipeline and module", {
  tmp <- build_test_scratch()
  src <- file.path(tmp, "rave-pipelines-0123abc")
  dcf <- function(dir, file, fields) {
    dir.create(dir, recursive = TRUE, showWarnings = FALSE)
    write.dcf(as.data.frame(fields, check.names = FALSE), file.path(dir, file),
              width = 10000, keep.white = names(fields))
  }
  dcf(src, "RAVE-CONFIG", list(
    Package = "rave-pipelines", Type = "rave-pipeline-collection",
    Depends = "R (>= 4.1.0)",
    Imports = "\n    dipsaus (>= 0.2),\n    checkmate,\n    utils",
    SubPipelines = "\n    modules/a,\n    modules/b",
    InteractiveModules = "\n    modules/a,\n    modules/c,\n    modules/d"
  ))
  # A sub-pipeline that is itself a collection; its sub-pipelines are
  # relative to its own folder
  dcf(file.path(src, "modules", "a"), "DESCRIPTION", list(
    Package = "a", Type = "rave-pipeline-collection", Imports = "lme4, dipsaus",
    SubPipelines = "inner"
  ))
  dcf(file.path(src, "modules", "a", "inner"), "DESCRIPTION", list(
    Package = "inner", Type = "rave-pipeline-default", LinkingTo = "zoo"
  ))
  dcf(file.path(src, "modules", "b"), "DESCRIPTION", list(
    Package = "b", Type = "rave-pipeline-default", Depends = "R (>= 4.1), Rcpp (>= 1.0)"
  ))
  # A module only in InteractiveModules (its packages are needed when it opens)
  dcf(file.path(src, "modules", "c"), "DESCRIPTION", list(
    Package = "c", Type = "rave-pipeline-default", Imports = "DT"
  ))
  # modules/d has no configuration file: nothing to check
  dir.create(file.path(src, "modules", "d"), recursive = TRUE)

  lib <- file.path(tmp, "lib")
  r_lib <- file.path(tmp, "R library")
  for (pkg in c("dipsaus", "Rcpp")) dcf(file.path(lib, pkg), "DESCRIPTION", list(Package = pkg))
  dcf(file.path(r_lib, "utils"), "DESCRIPTION", list(Package = "utils"))
  # A folder without DESCRIPTION is not an installed package
  dir.create(file.path(lib, "checkmate"))

  missing <- pipeline_missing_packages(src, c(lib, r_lib))
  expect_setequal(missing, c("checkmate", "lme4", "zoo", "DT"))
  expect_false(anyDuplicated(missing) > 0)

  # Every package present: nothing is listed
  for (pkg in missing) dcf(file.path(lib, pkg), "DESCRIPTION", list(Package = pkg))
  expect_identical(pipeline_missing_packages(src, c(lib, r_lib)), character())

  # The top folder must have a RAVE-CONFIG or DESCRIPTION, as for ravepipeline
  expect_error(pipeline_missing_packages(file.path(src, "modules", "d"), lib),
               "has no RAVE-CONFIG or DESCRIPTION")
})

# ---- Helpers: the r stage's facts ----------------------------------------------------

test_that("the R pkg's facts: framework folder from the Bom, minimum macOS from the Distribution", {
  dist <- c('<?xml version="1.0" encoding="utf-8"?>',
            '<installer-gui-script minSpecVersion="2">',
            '  <allowed-os-versions>',
            '    <os-version min="14.0"/>',
            '  </allowed-os-versions>',
            '</installer-gui-script>')
  expect_identical(r_pkg_min_macos(dist, "4.6.2"), "14.0")
  expect_identical(r_pkg_min_macos(sub("14.0", "13.5", dist), "4.6.2"), "13.5")
  # Without os-version: the CRAN folder's macOS
  expect_identical(r_pkg_min_macos(dist[-4], "4.6.2"), "14.0")
  expect_identical(r_pkg_min_macos(dist[-4], "4.5.3"), "11.0")

  tmp <- build_test_scratch()
  dir.create(file.path(tmp, "state"))
  bom <- c(".", "./R.framework", "./R.framework/Versions", "./R.framework/Versions/4.6",
           "./R.framework/Versions/4.6/Resources/lib/libR.dylib", "./R.framework/Versions/Current")
  facts <- record_r_pkg_facts(tmp, "4.6.2", bom_paths = bom, distribution = dist,
                              pkg = file.path(tmp, "cran", "R-4.6.2-arm64.pkg"),
                              sha256 = strrep("d", 64),
                              signer = "Developer ID Installer: Someone (ABCDE12345)")
  state <- build_state_read(tmp)
  expect_identical(state[c("RVersion", "RMinor", "FrameworkDir", "MinMacOS")],
                   c(RVersion = "4.6.2", RMinor = "4.6", FrameworkDir = "4.6", MinMacOS = "14.0"))
  expect_identical(state[["RPkg"]], "cran/R-4.6.2-arm64.pkg")
  expect_identical(state[["RPkgSigner"]], "Developer ID Installer: Someone (ABCDE12345)")
  expect_identical(facts$FrameworkDir, "4.6")
})

# ---- Helpers: LOCK -----------------------------------------------------------------------

test_that("a package's SHA256 is the tree hash the README defines", {
  tmp <- build_test_scratch()
  pkg <- file.path(tmp, "a package")
  dir.create(file.path(pkg, "sub", "dir"), recursive = TRUE)
  writeLines("one", file.path(pkg, "a b.txt"))
  writeLines("two", file.path(pkg, "B.txt"))
  writeLines("three", file.path(pkg, ".hidden"))
  writeBin(as.raw(0:255), file.path(pkg, "sub", "dir", "z.bin"))
  writeLines("four", file.path(pkg, "sub", "a.txt"))
  file.symlink("a b.txt", file.path(pkg, "a link"))

  # The README's one-liner (links are not files: find -type f skips them)
  shell <- system2("/bin/bash", c("-c", shQuote(paste(
    "cd \"$0\" && /usr/bin/find . -type f | /usr/bin/sed 's|^\\./||' | LC_ALL=C /usr/bin/sort |",
    "/usr/bin/tr '\\n' '\\0' | /usr/bin/xargs -0 /usr/bin/shasum -a 256 | /usr/bin/shasum -a 256"
  )), shQuote(pkg)), stdout = TRUE)
  expected <- substr(shell[[1]], 1, 64)
  expect_match(expected, "^[0-9a-f]{64}$")
  expect_identical(package_tree_sha256(pkg), expected)

  # Any change to a file changes it
  writeLines("five", file.path(pkg, "sub", "a.txt"))
  expect_false(identical(package_tree_sha256(pkg), expected))
})

test_that("LOCK has one record per package folder, with its repository and tree hash", {
  tmp <- build_test_scratch()
  lib <- file.path(tmp, "library")
  for (pkg in c("zeta", "Alpha", "mid")) {
    dir.create(file.path(lib, pkg), recursive = TRUE)
  }
  writeLines(c("Package: zeta", "Version: 1.0", "Repository: CRAN",
               "RemoteRepos: https://cloud.r-project.org"), file.path(lib, "zeta", "DESCRIPTION"))
  writeLines(c("Package: Alpha", "Version: 2.0", "Repository: https://rave-ieeg.r-universe.dev"),
             file.path(lib, "Alpha", "DESCRIPTION"))
  writeLines(c("Package: mid", "Version: 3.0"), file.path(lib, "mid", "DESCRIPTION"))
  dir.create(file.path(lib, "not a package"))
  writeLines("x", file.path(lib, ".DS_Store"))

  lock <- library_lock(lib)
  expect_identical(names(lock), c("Package", "Version", "Repository", "SHA256"))
  expect_identical(lock$Package, c("Alpha", "mid", "zeta"))
  expect_identical(lock$Version, c("2.0", "3.0", "1.0"))
  expect_identical(lock$Repository, c("https://rave-ieeg.r-universe.dev", "local",
                                      "https://cloud.r-project.org"))
  expect_identical(lock$SHA256[[3]], package_tree_sha256(file.path(lib, "zeta")))

  f <- file.path(tmp, "LOCK")
  write_lock(f, lock)
  expect_identical(unname(read.dcf(f)[, "Package"]), c("Alpha", "mid", "zeta"))

  dir.create(file.path(lib, "00LOCK-zeta"))
  expect_error(library_lock(lib), "00LOCK-zeta", fixed = TRUE)
})

# ---- Helpers: the check stage -------------------------------------------------------------

test_that("the link check finds Mach-O files by content and flags a Homebrew link", {
  jsonlite <- find.package("jsonlite", quiet = TRUE)
  skip_if(!length(jsonlite), "jsonlite is not installed")
  so <- file.path(jsonlite[[1]], "libs", "jsonlite.so")
  skip_if_not(file.exists(so), "jsonlite has no compiled library")
  tmp <- build_test_scratch()

  good <- file.path(tmp, "good")
  dir.create(file.path(good, "libs"), recursive = TRUE)
  file.copy(so, file.path(good, "libs", "jsonlite.so"))
  otool <- system2("/usr/bin/otool", c("-L", shQuote(file.path(good, "libs", "jsonlite.so"))), stdout = TRUE)
  libr <- trimws(sub(" [(]compatibility.*$", "", grep("libR[.]dylib", otool, value = TRUE)))
  expect_length(libr, 1L)
  framework_dir <- sub("^.*/Versions/([^/]+)/Resources/lib/libR[.]dylib$", "\\1", libr)

  res <- check_links(good, framework_dir)
  expect_identical(res$files, file.path(normalizePath(good), "libs", "jsonlite.so"))
  expect_identical(nrow(res$violations), 0L)

  bad <- file.path(tmp, "bad")
  dir.create(bad)
  copy <- file.path(bad, "jsonlite.so")
  file.copy(so, copy)
  status <- system2("/usr/bin/install_name_tool",
                    c("-change", shQuote(libr), "/opt/homebrew/lib/libfake.dylib", shQuote(copy)),
                    stdout = FALSE, stderr = FALSE)
  expect_identical(status, 0L)
  res <- check_links(c(good, bad), framework_dir)
  expect_length(res$files, 2L)
  expect_identical(nrow(res$violations), 1L)
  expect_identical(res$violations$file, file.path(normalizePath(bad), "jsonlite.so"))
  expect_identical(res$violations$dependency, "/opt/homebrew/lib/libfake.dylib")
})

# ravepipeline ships a node addon (vscode/node_modules/@node-rs/crc32-darwin-arm64/
# crc32.darwin-arm64.node) whose own install name is a path on the machine that
# built it: its own name, not a dependency
test_that("a dylib's own install name is not a link, whatever its name", {
  jsonlite <- find.package("jsonlite", quiet = TRUE)
  skip_if(!length(jsonlite), "jsonlite is not installed")
  tmp <- build_test_scratch()
  dir <- file.path(tmp, "renamed")
  dir.create(dir)
  copy <- file.path(dir, "crc32.darwin-arm64.node")
  file.copy(file.path(jsonlite[[1]], "libs", "jsonlite.so"), copy)
  id <- "/Users/runner/work/node-rs/target/release/deps/libnode_rs_crc32.dylib"
  status <- system2("/usr/bin/install_name_tool", c("-id", id, shQuote(copy)),
                    stdout = FALSE, stderr = FALSE)
  expect_identical(status, 0L)
  file <- file.path(normalizePath(dir), "crc32.darwin-arm64.node")
  expect_identical(otool_ids(file), stats::setNames(id, file))
  otool <- otool_links(file)
  libr <- trimws(sub(" [(]compatibility.*$", "", grep("libR[.]dylib", otool, value = TRUE)))
  framework_dir <- sub("^.*/Versions/([^/]+)/Resources/lib/libR[.]dylib$", "\\1", libr)
  # The basename rule alone would flag it
  expect_identical(link_violations(otool, framework_dir)$dependency, id)
  res <- check_links(dir, framework_dir)
  expect_identical(res$files, file)
  expect_identical(nrow(res$violations), 0L)
})

test_that("the Mach-O finder reads magic bytes, not names", {
  jsonlite <- find.package("jsonlite", quiet = TRUE)
  skip_if(!length(jsonlite), "jsonlite is not installed")
  tmp <- build_test_scratch()
  dir <- file.path(tmp, "files")
  dir.create(file.path(dir, "sub"), recursive = TRUE)
  file.copy(file.path(jsonlite[[1]], "libs", "jsonlite.so"), file.path(dir, "sub", "no extension"))
  writeLines("not a library", file.path(dir, "fake.so"))
  writeLines("not a library either", file.path(dir, "libfake.dylib"))
  writeBin(as.raw(c(0xca, 0xfe)), file.path(dir, "short"))
  file.create(file.path(dir, "empty"))
  # A Java class file starts like a universal binary; its version tells them apart
  writeBin(as.raw(c(0xca, 0xfe, 0xba, 0xbe, 0x00, 0x00, 0x00, 0x34, 0x00)), file.path(dir, "Old.class"))
  writeBin(as.raw(c(0xca, 0xfe, 0xba, 0xbe, 0x00, 0x00, 0x00, 0x02, 0x00)), file.path(dir, "universal"))
  file.symlink(file.path(dir, "sub", "no extension"), file.path(dir, "a link"))

  found <- macho_files(dir)
  expect_identical(found, file.path(normalizePath(dir), c("sub/no extension", "universal")))
})

test_that("the load check reports packages that fail, and namespaces from another library", {
  skip_if_not(file.exists(build_test_cran_rscript), "CRAN's R is not installed")
  tmp <- build_test_scratch()
  lib <- file.path(tmp, "shipped library")
  other <- file.path(tmp, "other library")
  build_test_package(tmp, "ravebuildtestb", other)
  build_test_package(tmp, "ravebuildtesta", lib, imports = "ravebuildtestb",
                     lib_paths = c(lib, other))
  build_test_package(tmp, "ravebuildtestc", lib, fail_on_load = TRUE)

  res <- check_loads(lib, rscript = build_test_cran_rscript, lib_paths = c(lib, other),
                     env = build_test_dead_env)
  expect_identical(res$packages, c("ravebuildtesta", "ravebuildtestc"))
  expect_identical(names(res$failed), "ravebuildtestc")
  expect_match(res$failed[["ravebuildtestc"]], "this package cannot load", fixed = TRUE)
  expect_identical(names(res$foreign), "ravebuildtestb")
  expect_identical(unname(res$foreign), file.path(normalizePath(other), "ravebuildtestb"))

  # The shipped library alone: the import is missing
  res <- check_loads(lib, rscript = build_test_cran_rscript, env = build_test_dead_env)
  expect_identical(sort(names(res$failed)), c("ravebuildtesta", "ravebuildtestc"))
  expect_length(res$foreign, 0L)
})

# Small stand-ins for roots/build, roots/shared and roots/pandoc
build_test_smoke_roots <- function(tmp) {
  roots <- file.path(tmp, "roots")
  dir.create(file.path(roots, "build", "bin"), recursive = TRUE)
  dir.create(file.path(roots, "build", "library", "rave"), recursive = TRUE)
  writeLines("#!/bin/bash", file.path(roots, "build", "bin", "rave"))
  writeLines("BuildId: 2026.12.0", file.path(roots, "build", "BUILD"))
  for (folder in c("R/threeBrain/N27/RAVE", "R/raveio/rave-pipelines/R", "R/shidashi/bslib-bare")) {
    dir.create(file.path(roots, "shared", folder), recursive = TRUE)
    writeLines("x", file.path(roots, "shared", folder, "file.txt"))
  }
  dir.create(file.path(roots, "pandoc"))
  writeLines("#!/bin/bash", file.path(roots, "pandoc", "pandoc"))
  roots
}

test_that("the smoke root is laid out like /Applications/rave, and RAVE's copies from it are the account's", {
  tmp <- build_test_scratch()
  roots <- build_test_smoke_roots(tmp)
  # $BUILD/smoke, in a build folder whose path has a space
  smoke <- file.path(tmp, "my builds (personal)", "smoke")

  for (round in 1:2) {
    lay <- smoke_layout(smoke, file.path(roots, "build"), file.path(roots, "shared"),
                        file.path(roots, "pandoc"), r_minor = "4.6")
    root <- file.path(normalizePath(smoke), "rave")
    expect_identical(lay$root, root)
    expect_identical(lay$script, file.path(root, "r4.6", "bin", "rave"))
    expect_identical(Sys.readlink(file.path(root, "r4.6")), "")
    expect_true(dir.exists(file.path(root, "r4.6", "library", "rave")))
    expect_identical(Sys.readlink(file.path(root, "current")), "r4.6")
    expect_true(file.exists(file.path(root, "ExternBin", "pandoc", "pandoc")))
    expect_true(file.exists(file.path(root, "UserPreferences", "shared", "data", "R", "threeBrain",
                                      "N27", "RAVE", "file.txt")))
    expect_match(lay$home, " ", fixed = TRUE)
    # The smoke start's TMPDIR has no space or tab, or its R would not start
    expect_false(grepl("[[:space:]]", lay$tmp))
    started <- suppressWarnings(system2(
      file.path(R.home("bin"), "Rscript"), c("--vanilla", "-e", shQuote("cat(tempdir())")),
      stdout = TRUE, stderr = TRUE, env = paste0("TMPDIR=", shQuote(lay$tmp))
    ))
    expect_null(attr(started, "status"), info = paste(started, collapse = "\n"))

    profile <- read.dcf(file.path(root, "profiles", "rave.dcf"))
    expected <- tempfile(tmpdir = tmp)
    write_installer_profile(expected, root = root,
                            runtime_root = file.path(lay$runtime, "tmp-rave-cache-{user_md5}"))
    expect_identical(profile, read.dcf(expected))
    expect_true(startsWith(lay$runtime, normalizePath(smoke)))

    # A new RAVE session copies the app template out of the shared data with
    # file.copy(), which keeps the permission bits, then writes into the copy
    # (R/zzz.R). In a real install that copy is the account's own and writable,
    # so it must be here too: the layout makes nothing read-only (the check
    # compares the admin-controlled parts before and after the start instead)
    copy <- file.path(tmp, paste0("session ", round))
    dir.create(copy)
    expect_true(file.copy(file.path(lay$shared, "R", "raveio", "rave-pipelines", "R"), copy,
                          recursive = TRUE))
    expect_identical(unname(file.access(file.path(copy, "R"), 2L)), 0L)
    expect_no_error(writeLines("x", file.path(copy, "R", "zzz.R")))
    expect_identical(unname(file.access(c(lay$home, lay$tmp, lay$runtime), 2L)), c(0L, 0L, 0L))
  }
  # The roots are clones' sources: they stay writable
  expect_identical(unname(file.access(file.path(roots, "shared", "R", "raveio"), 2L)), 0L)
  expect_identical(unname(file.access(file.path(roots, "build", "library"), 2L)), 0L)
})

test_that("the smoke check lists changes in the smoke root's admin-controlled parts, and only there", {
  tmp <- build_test_scratch()
  roots <- build_test_smoke_roots(tmp)
  lay <- smoke_layout(file.path(tmp, "my builds (personal)", "smoke"), file.path(roots, "build"),
                      file.path(roots, "shared"), file.path(roots, "pandoc"), r_minor = "4.6")
  before <- smoke_snapshot(lay)
  # Paths relative to the smoke root; "." is the root itself
  expect_true(all(c(".", "current", "r4.6/bin/rave", "profiles/rave.dcf", "data/data_dir",
                    "UserPreferences/shared/data/R/threeBrain",
                    "UserPreferences/shared/data/R/shidashi/bslib-bare/file.txt") %in% names(before)))
  expect_false(any(startsWith(names(before), "UserPreferences/shared/data/R/threeBrain/")))
  expect_identical(snapshot_changes(before, smoke_snapshot(lay)), character())

  # What any account may write at run time: subject data, the templates folder
  # (threeBrain's caches, a new template), Finder's .DS_Store files, and the
  # folders outside the root
  writeLines("x", file.path(lay$data[[1]], "subject.txt"))
  dir.create(file.path(lay$data[[2]], "sub", "deeper"), recursive = TRUE)
  writeLines("{}", file.path(lay$three_brain, "N27", "RAVE", "new.json"))
  dir.create(file.path(lay$three_brain, "fsaverage"))
  writeLines("x", file.path(lay$build, ".DS_Store"))
  for (d in c(lay$runtime, lay$home, lay$tmp)) {
    writeLines("x", file.path(d, "new.txt"))
  }
  after <- smoke_snapshot(lay)
  expect_identical(snapshot_changes(before, after), character())
  expect_false(any(grepl("subject|sub/deeper|N27|fsaverage|DS_Store", names(after))))

  # Changes to the admin-controlled parts: added, changed (size, time, mode,
  # link target) and removed
  writeLines("x", file.path(lay$build, "library", "rave", "new.txt"))
  cat("paths/extra: x\n", file = lay$profile, append = TRUE)
  Sys.setFileTime(file.path(lay$build, "BUILD"), Sys.time() - 3600)
  Sys.chmod(lay$script, "700")
  Sys.chmod(file.path(lay$root, "profiles"), "775", use_umask = FALSE)
  unlink(file.path(lay$root, "current"))
  file.symlink("r4.5", file.path(lay$root, "current"))
  unlink(file.path(lay$shared, "R", "shidashi", "bslib-bare", "file.txt"))
  dir.create(file.path(lay$root, "Library"))
  expect_identical(snapshot_changes(before, smoke_snapshot(lay)), c(
    "added: Library",
    "added: r4.6/library/rave/new.txt",
    "changed: current",
    "changed: profiles",
    "changed: profiles/rave.dcf",
    "changed: r4.6/BUILD",
    "changed: r4.6/bin/rave",
    "removed: UserPreferences/shared/data/R/shidashi/bslib-bare/file.txt"
  ))
})

test_that("stopping the smoke start stops its process tree and anything with the smoke root in its command", {
  tmp <- build_test_scratch()
  marker <- file.path(tmp, "smoke", "rave")
  pid_file <- file.path(tmp, "pid")
  # A parent with two children, and a detached process that names the smoke root
  system2("/bin/bash", c("-c", shQuote('echo "$$" > "$0"; /bin/sleep 300 & /bin/sleep 300 & wait'),
                         shQuote(pid_file)), stdout = FALSE, stderr = FALSE, wait = FALSE)
  writeLines(c("#!/bin/bash", sprintf('exec -a "sleep %s" /bin/sleep 300', marker)),
             file.path(tmp, "detached.sh"))
  Sys.chmod(file.path(tmp, "detached.sh"), "0755", use_umask = FALSE)
  system2(file.path(tmp, "detached.sh"), stdout = FALSE, stderr = FALSE, wait = FALSE)

  deadline <- Sys.time() + 10
  while (!file.exists(pid_file) && Sys.time() < deadline) Sys.sleep(0.1)
  pid <- as.integer(readLines(pid_file)[[1]])
  children <- integer()
  while (length(children) < 2L && Sys.time() < deadline) {
    Sys.sleep(0.1)
    children <- suppressWarnings(as.integer(system2("/usr/bin/pgrep", c("-P", pid), stdout = TRUE)))
  }
  detached <- integer()
  while (!length(detached) && Sys.time() < deadline) {
    Sys.sleep(0.1)
    detached <- suppressWarnings(as.integer(system2(
      "/usr/bin/pgrep", c("-f", shQuote(gsub("([.])", "\\\\\\1", marker))), stdout = TRUE
    )))
  }
  expect_length(children, 2L)
  expect_length(detached, 1L)
  all_pids <- c(pid, children, detached)
  expect_true(all(vapply(all_pids, process_alive, logical(1))))

  stopped <- stop_process_tree(pid, pattern = marker)
  expect_true(all(all_pids %in% stopped))
  deadline <- Sys.time() + 15
  while (any(vapply(all_pids, process_alive, logical(1))) && Sys.time() < deadline) Sys.sleep(0.2)
  expect_false(any(vapply(all_pids, process_alive, logical(1))))
  # Nothing answers on a closed port
  expect_identical(http_status("http://127.0.0.1:9/"), "000")
})

# A stand-in for <smoke root>/r<x.y>/bin/rave: it records its environment,
# then serves HTTP 200 on 127.0.0.1 (httpuv) until it is stopped
fake_smoke_layout <- function(tmp, serve = TRUE) {
  httpuv <- find.package("httpuv", quiet = TRUE)
  skip_if(!length(httpuv), "httpuv is not installed")
  smoke <- file.path(tmp, "smoke")
  layout <- list(root = file.path(smoke, "rave"), home = file.path(smoke, "home dir"),
                 tmp = file.path(smoke, "tmp"))
  layout$script <- file.path(layout$root, "r4.6", "bin", "rave")
  for (d in c(dirname(layout$script), layout$home, layout$tmp)) {
    dir.create(d, recursive = TRUE, showWarnings = FALSE)
  }
  code <- paste(
    sprintf(".libPaths(c(%s, .libPaths()))", deparse(dirname(httpuv[[1]]))),
    "port <- as.integer(commandArgs(TRUE)[[4]])",
    "httpuv::startServer('127.0.0.1', port, list(call = function(req) list(status = 200L, headers = list('Content-Type' = 'text/plain'), body = 'ok')))",
    "repeat httpuv::service(1)",
    sep = "; "
  )
  writeLines(c(
    "#!/bin/bash",
    sprintf('/usr/bin/env > %s', shQuote(file.path(layout$tmp, "env.txt"))),
    if (serve) sprintf('exec "$RAVE_RSCRIPT" --vanilla -e %s "$@"', shQuote(code)) else "exit 3"
  ), layout$script)
  Sys.chmod(layout$script, "0755", use_umask = FALSE)
  layout
}

build_test_free_port <- function() {
  for (i in 1:50) {
    port <- sample(20000:60000, 1L)
    if (identical(http_status(sprintf("http://127.0.0.1:%d/", port), timeout = 2), "000")) {
      return(port)
    }
  }
  skip("No free port")
}

test_that("the smoke start polls until HTTP 200, then stops what it started", {
  skip_if_not(file.exists(build_test_cran_rscript), "CRAN's R is not installed")
  tmp <- build_test_scratch()
  layout <- fake_smoke_layout(tmp)
  port <- build_test_free_port()
  log <- file.path(tmp, "smoke.log")
  res <- smoke_start(layout, rscript = build_test_cran_rscript, log = log, port = port,
                     timeout = 60)
  expect_true(res$ok, info = paste(readLines(log, warn = FALSE), collapse = "\n"))
  expect_identical(res$status, "200")
  expect_false(res$exited)
  # Stopped on return
  deadline <- Sys.time() + 15
  while (process_alive(res$pid) && Sys.time() < deadline) Sys.sleep(0.2)
  expect_false(process_alive(res$pid))
  expect_identical(http_status(sprintf("http://127.0.0.1:%d/", port)), "000")

  # It ran as a fresh account would: the smoke HOME, a clean PATH, dead proxies
  env <- readLines(file.path(layout$tmp, "env.txt"))
  expect_true(paste0("HOME=", layout$home) %in% env)
  expect_true(paste0("TMPDIR=", layout$tmp) %in% env)
  expect_true("PATH=/usr/bin:/bin:/usr/sbin:/sbin" %in% env)
  expect_true(paste0("RAVE_RSCRIPT=", build_test_cran_rscript) %in% env)
  for (proxy in build_test_proxies) {
    expect_true(paste0(proxy, "=", build_test_dead_proxy) %in% env, info = proxy)
  }
  expect_false(any(grepl("^R_LIBS", env)))
})

test_that("the smoke start fails at once when rave start ends", {
  tmp <- build_test_scratch()
  layout <- fake_smoke_layout(tmp, serve = FALSE)
  port <- build_test_free_port()
  started <- Sys.time()
  res <- smoke_start(layout, rscript = build_test_cran_rscript, log = file.path(tmp, "smoke.log"),
                     port = port, timeout = 60)
  expect_false(res$ok)
  expect_true(res$exited)
  expect_identical(res$status, "000")
  expect_lt(as.numeric(difftime(Sys.time(), started, units = "secs")), 30)
})
