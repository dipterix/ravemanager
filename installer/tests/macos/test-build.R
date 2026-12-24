# Tests for the build: installer/macos/build.sh (options, the stage runner,
# the hermetic environment and the R-minor guard), the info stage, and the
# helpers the steps use (installer/macos/R/helpers.R). Run from the repository
# root:
# env -u TEST_INSTALLATION Rscript -e 'testthat::test_file("installer/tests/macos/test-build.R", stop_on_failure = TRUE)'
#
# Everything here is offline. Every run of build.sh gets a clean environment,
# the dead proxy http://127.0.0.1:9, a scratch HOME and TMPDIR, and a build
# folder under tempdir() (in the stage-runner test, one whose path has a space
# and parentheses, like ~/Dropbox (Personal)). No test runs the r, assets or
# pandoc stages, or the smoke start: tests of the stage runner use stand-in
# steps from a folder named by RAVE_BUILD_STEPS, and the guard test uses a
# stand-in Rscript (RAVE_BUILD_RSCRIPT). Stage library runs with a stand-in pak
# in tools-lib, stages nodejs and caddy with a stand-in Node.js or Caddy
# tarball already in downloads/ and their own pins file (RAVE_BUILD_PINS), and
# stage python only up to the checks it makes before it downloads anything.

library(testthat)

build_test_installer <- local({
  here <- tryCatch(testthat::test_path(), error = function(e) ".")
  candidates <- c(file.path(here, "..", "..", "macos"), file.path("installer", "macos"))
  found <- candidates[file.exists(file.path(candidates, "R", "helpers.R")) &
                        file.exists(file.path(candidates, "build.sh"))]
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
build_test_stages <- c("r", "library", "assets", "pandoc", "python", "nodejs", "caddy", "info", "check",
                       "app", "buildtools", "sign", "pkg", "notarize")
build_test_fields <- c("BuildId", "Date", "RVersion", "RMinor", "FrameworkDir", "Arch",
                       "MinMacOS", "RavemanagerCommit", "PipelinesCommit",
                       "GistsCommit", "PandocVersion", "PythonVersion", "MiniforgeVersion",
                       "NodeVersion", "Templates")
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

# Runs build.sh (or `script`, a copy of it) with `args` in a clean
# environment: only the variables below, plus `env` (an NA value removes a
# variable). stdout and stderr are kept apart.
run_build <- function(tmp, args = character(), env = character(), script = build_test_script) {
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
      shQuote(script), shQuote(args)),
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

  # The real steps folder has one step for every stage
  real_steps <- file.path(build_test_installer, "steps")
  for (stage in build_test_stages) {
    expect_identical(sum(file.exists(file.path(real_steps, paste0(stage, c(".sh", ".R"))))), 1L, info = stage)
  }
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
    "python.R" = c(
      'out <- Sys.getenv("RAVE_BUILD_DIR")',
      'writeLines(c(.libPaths()[[1]], Sys.getenv("RAVE_BUILD_PINS")), file.path(out, "python-env.txt"))',
      'cat("python\\n", file = file.path(out, "order.txt"), append = TRUE)'
    ),
    "nodejs.sh" = c("#!/bin/bash", 'echo nodejs >> "$RAVE_BUILD_DIR/order.txt"'),
    "caddy.sh" = c("#!/bin/bash", 'echo caddy >> "$RAVE_BUILD_DIR/order.txt"'),
    "info.R" = 'cat("info\\n", file = file.path(Sys.getenv("RAVE_BUILD_DIR"), "order.txt"), append = TRUE)',
    "check.sh" = c("#!/bin/bash", 'echo check >> "$RAVE_BUILD_DIR/order.txt"')
  ))
  # A build folder whose path has a space and parentheses, as in ~/Dropbox (Personal)
  b <- file.path(tmp, "my builds (personal)", "b")
  res <- run_build(
    tmp,
    c("--stages", "check,info, nodejs,library,caddy,assets,python,r,info", "--build-dir", b,
      "--build-id", "2026.12.7", "--no-sign"),
    env = c(RAVE_BUILD_STEPS = steps, RAVE_TEST_LEAK = "1", RAVE_PIPELINES_COMMIT = "abc123",
            RAVE_SIGN_APP = "Developer ID Application: Test (TEST)", RAVE_NOTARY_PROFILE = "rave notary",
            RAVE_BUILD_XCRUN = "/x/fake xcrun", RAVE_BUILD_PRODUCTBUILD = "/x/fake productbuild",
            RAVE_BUILD_RETRY_WAIT = "7")
  )
  expect_identical(res$status, 0L, info = paste(c(res$stdout, res$stderr), collapse = "\n"))
  b <- normalizePath(b)

  # Canonical order, each stage once
  order <- c("r", "library", "assets", "python", "nodejs", "caddy", "info", "check")
  expect_identical(readLines(file.path(b, "order.txt")), order)
  # One line per stage, in that order
  stage_lines <- grep("^[a-z]+ [.]{3} ", res$stdout, value = TRUE)
  expect_identical(sub(" .*$", "", stage_lines), order)
  expect_true(all(grepl("^[a-z]+ [.]{3} done [(][0-9]+ s[)]$", stage_lines)))
  # Each stage's output went to its log
  expect_true(any(grepl("r ran", readLines(file.path(b, "logs", "r.log")), fixed = TRUE)))
  expect_true(any(grepl("library ran", readLines(file.path(b, "logs", "library.log")), fixed = TRUE)))
  for (folder in c("logs", "state", "cran", "downloads", "tools-lib", "smoke", "out", "home",
                   "tmp", file.path("roots", c("build", "shared", "pandoc", "conda", "nodejs", "caddy", "app",
                                               "buildtools")))) {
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
  has(paste0("RAVE_BUILD_PINS=", file.path(build_test_installer, "pins.dcf")))
  has(paste0("RAVE_BUILD_CHECKOUT=", build_test_checkout))
  has("RAVE_PIPELINES_COMMIT=abc123")
  has("RAVE_SIGN_APP=Developer ID Application: Test (TEST)")
  has("RAVE_NOTARY_PROFILE=rave notary")
  has("RAVE_BUILD_XCRUN=/x/fake xcrun")
  has("RAVE_BUILD_PRODUCTBUILD=/x/fake productbuild")
  has("RAVE_BUILD_RETRY_WAIT=7")
  # Apple's tools find keychains through HOME, which the steps do not get:
  # the login keychain of the HOME that build.sh was given, and that HOME, for
  # the steps to run Apple's signing tools with
  has(paste0("RAVE_SIGN_KEYCHAIN=", file.path(tmp, "home", "Library", "Keychains", "login.keychain-db")))
  has(paste0("RAVE_BUILD_USER_HOME=", file.path(tmp, "home")))
  expect_false(any(startsWith(env, "RAVE_NOTARY_KEY=")))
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
  # Stage python runs configure_python() of the build's own library
  expect_identical(
    readLines(file.path(b, "python-env.txt")),
    c(file.path(b, "roots", "build", "library"), file.path(build_test_installer, "pins.dcf"))
  )

  # --no-sign and --no-notarize are recorded for the later stages
  run <- read.dcf(file.path(b, "state", "run.dcf"))
  expect_identical(unname(run[1, c("Sign", "Notarize")]), c("false", "true"))
})

test_that("a run that signs and makes the pkg runs stage check after stage sign, and only there", {
  build_test_installed_r()
  tmp <- build_test_scratch()
  record <- function(stage) c("#!/bin/bash", sprintf('echo %s >> "$RAVE_BUILD_DIR/order.txt"', stage))
  stages <- c("info", "check", "app", "sign", "pkg", "notarize")
  steps <- fake_steps(tmp, stats::setNames(lapply(stages, record), paste0(stages, ".sh")))
  run_stages <- function(stages, ...) {
    b <- tempfile("b-", tmpdir = tmp)
    res <- run_build(tmp, c("--stages", stages, "--build-dir", b, "--build-id", "2026.12.7", ...),
                     env = c(RAVE_BUILD_STEPS = steps))
    expect_identical(res$status, 0L, info = paste(c(res$stdout, res$stderr), collapse = "\n"))
    list(order = readLines(file.path(b, "order.txt")), stdout = res$stdout)
  }
  moved <- "Stage check runs after stage sign, on the signed roots."

  # Signing: stage pkg signs only roots that stage check passed once signed
  res <- run_stages("info,check,app,sign,pkg,notarize")
  expect_identical(res$order, c("info", "app", "sign", "check", "pkg", "notarize"))
  expect_identical(sub(" .*$", "", grep("^[a-z]+ [.]{3} ", res$stdout, value = TRUE)), res$order)
  expect_true(moved %in% res$stdout, info = paste(res$stdout, collapse = "\n"))
  # also when the list does not name it
  expect_identical(run_stages("sign,pkg,notarize")$order, c("sign", "check", "pkg", "notarize"))

  # Otherwise the stages keep their order: with --no-sign, without pkg, without sign
  res <- run_stages("info,check,app,sign,pkg,notarize", "--no-sign")
  expect_identical(res$order, c("info", "check", "app", "sign", "pkg", "notarize"))
  expect_false(moved %in% res$stdout)
  expect_identical(run_stages("check,app,sign")$order, c("check", "app", "sign"))
  expect_identical(run_stages("check,pkg")$order, c("check", "pkg"))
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
  build_state_write(b, "python", list(PythonVersion = "3.11.9", MiniforgeVersion = "26.9.4-1",
                                      MiniforgeSHA256 = strrep("d", 64)))
  build_state_write(b, "nodejs", list(NodeVersion = "24.11.1", NodeSHA256 = strrep("e", 64)))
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
    "3.11.9", "26.9.4-1", "24.11.1", "cvs_avg35_inMNI152,fsaverage,N27"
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

test_that("stage info writes no launcher profile", {
  r <- build_test_installed_r()
  tmp <- build_test_scratch()
  b <- file.path(tmp, "b")
  dir.create(file.path(b, "state"), recursive = TRUE)
  build_test_info_state(b, r)

  res <- run_build(tmp, c("--stages", "info", "--build-dir", b, "--build-id", "2026.12.5"))
  expect_identical(res$status, 0L, info = paste(c(res$stdout, res$stderr), collapse = "\n"))

  expect_false(file.exists(file.path(b, "roots", "build", "share", "launcher")))
  log <- readLines(file.path(b, "logs", "info.log"))
  expect_false(any(grepl("launcher", log, fixed = TRUE)))
})

test_that("stage assets puts unpacked snippets in the shared-data payload", {
  tmp <- build_test_scratch()
  src <- file.path(tmp, "src", "rave-gists-0123456789abcdef0123456789abcdef01234567")
  dir.create(file.path(src, "sub dir"), recursive = TRUE)
  writeLines("# one", file.path(src, "one.R"))
  writeLines("# two", file.path(src, "sub dir", "two.R"))
  zip <- file.path(tmp, "gists.zip")
  old <- setwd(file.path(tmp, "src"))
  on.exit(setwd(old), add = TRUE)
  utils::zip(zip, basename(src), flags = "-rq")
  setwd(old)

  shared <- file.path(tmp, "shared")
  dir.create(file.path(shared, "R", "raveio"), recursive = TRUE)
  target <- install_shared_snippets(zip, shared, tmpdir = file.path(tmp, "work"))
  expect_identical(target, file.path(shared, "R", "raveio", "rave-gists-main"))
  expect_identical(readLines(file.path(target, "one.R")), "# one")
  expect_identical(readLines(file.path(target, "sub dir", "two.R")), "# two")
  expect_identical(sort(list.files(file.path(shared, "R", "raveio"))), "rave-gists-main")

  # A second call replaces what was there
  file.create(file.path(target, "stale.R"))
  install_shared_snippets(zip, shared, tmpdir = file.path(tmp, "work"))
  expect_false(file.exists(file.path(target, "stale.R")))
  expect_true(file.exists(file.path(target, "one.R")))

  # An archive without a folder is refused
  empty <- file.path(tmp, "empty.zip")
  writeLines("x", file.path(tmp, "loose.txt"))
  utils::zip(empty, file.path(tmp, "loose.txt"), flags = "-jq")
  expect_error(install_shared_snippets(empty, shared, tmpdir = file.path(tmp, "work")), "one folder")

  # The stage calls it with the gists archive, and expects the folder
  assets <- readLines(file.path(build_test_installer, "steps", "assets.R"))
  expect_true(any(grepl("install_shared_snippets(gists_zip, shared", assets, fixed = TRUE)))
  expect_true(any(grepl('"rave-gists-main"', assets, fixed = TRUE)))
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

  # The Python and Node.js facts
  build_state_write(b, "pandoc", list(PandocVersion = "3.7.0.2"))
  for (stage in c("python", "nodejs")) {
    moved <- file.path(b, "state", paste0(stage, ".dcf"))
    file.rename(moved, paste0(moved, ".away"))
    res <- run_build(tmp, c("--stages", "info", "--build-dir", b, "--build-id", "2026.12.5"))
    expect_identical(res$status, 1L)
    expect_true(any(grepl(sprintf("run stage %s first", stage), res$stderr, fixed = TRUE)),
                info = paste(res$stderr, collapse = "\n"))
    file.rename(paste0(moved, ".away"), moved)
  }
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
  expect_identical(names(pins), c("PandocVersion", "PythonVersion", "MiniforgeVersion", "MiniforgeSHA256",
                                  "NodeVersion", "NodeSHA256", "CaddyVersion", "CaddySHA256", "PipelinesRepo",
                                  "GistsRepo", "Templates", "BuildtoolsLibraries", "GfortranPkg"))
  expect_identical(pins$PandocVersion, "3.7.0.2")
  expect_identical(pins$PythonVersion, "3.11")
  # Miniforge's, Node.js's and Caddy's own published SHA-256 (the release's
  # .sha256 file and GitHub's asset digest; nodejs.org's SHASUMS256.txt;
  # GitHub's asset digest of caddy_<v>_mac_arm64.tar.gz)
  expect_identical(pins$MiniforgeVersion, "26.9.4-2")
  expect_identical(pins$MiniforgeSHA256, "fb567612b76f4ef46de326f04425dbe381b6afc6a66c545f5043255a5ef34258")
  expect_identical(pins$NodeVersion, "26.15.0")
  expect_identical(pins$NodeSHA256, "6de622de10ad1bd66a25d6d5d9cef09aafc9b9985a79e83dfa0d52f0c93be406")
  expect_identical(pins$CaddyVersion, "2.11.9")
  expect_identical(pins$CaddySHA256, "d075afc620376679a77b453399bf7ada264cab3280b2833e4ed1372abc0c1c13")
  expect_identical(pins$PipelinesRepo, "rave-ieeg/rave-pipelines")
  expect_identical(pins$GistsRepo, "rave-ieeg/rave-gists")
  # One template brain, RAVE's default for pkg profiles; fsaverage and N27
  # (431M unpacked) are left out to save space
  expect_identical(pins$Templates, "cvs_avg35_inMNI152")
  # The installer's profile names a template brain the pkg ships
  profile <- tempfile(fileext = ".dcf")
  on.exit(unlink(profile), add = TRUE)
  write_installer_profile(profile)
  expect_true(read.dcf(profile)[1, "threeBrain/template_subject"] %in% pins$Templates)
  expect_identical(pins$BuildtoolsLibraries, c("hdf5", "fftw", "pkgconfig"))
  expect_identical(pins$GfortranPkg, "gfortran-14.2-universal.pkg")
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
    # The folder of the accounts' own settings and cache folders (the
    # profile's paths/r_user_config and paths/r_user_cache), which the
    # postinstall makes in a real install
    expect_identical(lay$users, file.path(root, "UserPreferences", "shared", "users"))
    expect_true(dir.exists(lay$users))
    expect_length(list.files(lay$users, all.files = TRUE, no.. = TRUE), 0L)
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
                    "UserPreferences/shared/data/R/threeBrain", "UserPreferences/shared/users",
                    "UserPreferences/shared/data/R/shidashi/bslib-bare/file.txt") %in% names(before)))
  expect_false(any(startsWith(names(before), "UserPreferences/shared/data/R/threeBrain/")))
  expect_identical(snapshot_changes(before, smoke_snapshot(lay)), character())

  # What any account may write at run time: subject data, the templates folder
  # (threeBrain's caches, a new template), the account's own settings and
  # cache folders, which the installer's profile names inside the root
  # (RAVE's settings file, the link to the shared snippets), Finder's
  # .DS_Store files, and the folders outside the root
  writeLines("x", file.path(lay$data[[1]], "subject.txt"))
  dir.create(file.path(lay$data[[2]], "sub", "deeper"), recursive = TRUE)
  writeLines("{}", file.path(lay$three_brain, "N27", "RAVE", "new.json"))
  dir.create(file.path(lay$three_brain, "fsaverage"))
  own <- file.path(lay$users, "someone")
  dir.create(file.path(own, "config", "R", "raveio"), recursive = TRUE)
  writeLines("data_dir: x", file.path(own, "config", "R", "raveio", "settings.yaml"))
  dir.create(file.path(own, "cache", "R", "raveio"), recursive = TRUE)
  file.symlink(file.path(lay$shared, "R", "raveio"), file.path(own, "cache", "R", "raveio", "rave-gists-main"))
  writeLines("x", file.path(lay$build, ".DS_Store"))
  for (d in c(lay$runtime, lay$home, lay$tmp)) {
    writeLines("x", file.path(d, "new.txt"))
  }
  after <- smoke_snapshot(lay)
  expect_identical(snapshot_changes(before, after), character())
  expect_false(any(grepl("subject|sub/deeper|N27|fsaverage|DS_Store|someone|settings.yaml", names(after))))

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

# ---- Helpers: the buildtools stage ----------------------------------------------------

build_test_repos <- c("darwin17/x86_64", "darwin20/arm64", "darwin20/x86_64", "darwin23/arm64")

# Records as in mac.r-project.org's bin/darwin20/arm64/PACKAGES (read
# 2026-12-12; Binary-SHA256 of fftw on a continuation line, as there), plus an
# older fftw listed after the newer one
build_test_packages_db <- function() {
  text <- c(
    "Bundle: r-base-dev", "Depends: xz, jpeg", "BuiltWith: xz-5.8.3 jpeg-9f",
    "BuiltFor: darwin.20-arm64", "",
    "BuiltFor: darwin.20-arm64", "Package: fftw", "Version: 3.3.10",
    "Binary: fftw-3.3.10-darwin.20-arm64.tar.xz", "Binary-SHA256:",
    "        806da213748af1a48967d9d9a61bde7efe0ecf421ef5e5a3b2fdbdba73acebb7", "",
    "Package: fftw", "Version: 3.3.9", "Binary: fftw-3.3.9-darwin.20-arm64.tar.xz",
    paste0("Binary-SHA256: ", strrep("1", 64)), "",
    "Depends: szip, jpeg", "BuiltWith: szip-2.1.1 jpeg-9f", "BuiltFor: darwin.20-arm64",
    "Package: hdf5", "Version: 1.14.5", "Binary: hdf5-1.14.5-darwin.20-arm64.tar.xz",
    "Binary-SHA256: 207f240efeed9ae0dc34d4c85dcae28ddda27bee7f67da36c90e470e3d2e17a1", "",
    "Package: jpeg", "Version: 9f", "Binary: jpeg-9f-darwin.20-arm64.tar.xz",
    "Binary-SHA256: 92b689b4736f4b97fd26e3fa3053f2379f48d5515d6fc1e32759f95d391de502", "",
    "Depends: sys-stubs", "BuiltWith: sys-stubs-1.0", "Package: pkgconfig", "Version: 0.29.2",
    "Binary: pkgconfig-0.29.2-darwin.20-arm64.tar.xz",
    "Binary-SHA256: 6d11fe055a803fe341bb01ccaa6140c4519b7e9dbe928624f98d471778140c33", "",
    "Package: sys-stubs", "Version: 1.0", "Binary: sys-stubs-1.0-darwin.20-arm64.tar.xz",
    "Binary-SHA256: 78ed207a8df5625c4d82086cce11b12fbf682e841f9cde9d9c0af8c626177e97", "",
    "Package: szip", "Version: 2.1.1", "Binary: szip-2.1.1-darwin.20-arm64.tar.xz",
    "Binary-SHA256: 111f909de58daae18967a68c2b3b5299155fbec024fb62b5bbb6b80fc9c826ff"
  )
  con <- textConnection(text)
  on.exit(close(con))
  read.dcf(con)
}

test_that("the libraries' repository is the newest one for the build's oldest macOS, as install.libs() picks", {
  expect_identical(macos_darwin_major(c("10.13", "11.0", "13.6.1", "14.0", "15.4", "26.0")),
                   c(17L, 20L, 22L, 23L, 24L, 25L))
  expect_error(macos_darwin_major("16.0"), "Unknown macOS version 16.0", fixed = TRUE)
  expect_error(macos_darwin_major("27.0"), "Unknown macOS version 27.0", fixed = TRUE)
  expect_identical(buildtools_repo(build_test_repos, "14.0"), "darwin23/arm64")
  expect_identical(buildtools_repo(build_test_repos, "13.6"), "darwin20/arm64")
  expect_identical(buildtools_repo(build_test_repos, "11.0"), "darwin20/arm64")
  expect_identical(buildtools_repo(build_test_repos, "26.0"), "darwin23/arm64")
  expect_identical(buildtools_repo(c(build_test_repos, ""), "10.13", arch = "x86_64"), "darwin17/x86_64")
  expect_error(buildtools_repo(build_test_repos, "10.13"),
               "mac.r-project.org has no arm64 libraries for macOS 10.13 or older; it has: darwin17/x86_64, darwin20/arm64, darwin20/x86_64, darwin23/arm64",
               fixed = TRUE)
})

test_that("the libraries come with their BuiltWith closure, as install.libs() resolves them, without bundles", {
  db <- build_test_packages_db()
  libs <- buildtools_resolve(db, c("hdf5", "fftw", "pkgconfig"))
  expect_identical(names(libs), c("Package", "Version", "Binary", "SHA256"))
  expect_identical(libs$Package, c("hdf5", "fftw", "pkgconfig", "szip", "jpeg", "sys-stubs"))
  expect_identical(libs$Version, c("1.14.5", "3.3.10", "0.29.2", "2.1.1", "9f", "1.0"))
  expect_identical(libs$Binary[[2]], "fftw-3.3.10-darwin.20-arm64.tar.xz")
  expect_identical(libs$SHA256[[2]], "806da213748af1a48967d9d9a61bde7efe0ecf421ef5e5a3b2fdbdba73acebb7")
  # A name given twice is resolved once
  expect_identical(buildtools_resolve(db, c("szip", "hdf5", "szip"))$Package, c("szip", "hdf5", "jpeg"))
  expect_error(buildtools_resolve(db, c("hdf5", "nosuch")), "mac.r-project.org has no library named nosuch",
               fixed = TRUE)
  expect_error(buildtools_resolve(db, "r-base-dev"), "mac.r-project.org has no library named r-base-dev",
               fixed = TRUE)
  # A BuiltWith entry that the index lacks
  db2 <- db
  db2[which(db2[, "Package"] == "hdf5"), "BuiltWith"] <- "szip-2.1.1 zlib-1.3"
  expect_error(buildtools_resolve(db2, "hdf5"),
               "mac.r-project.org has no library named zlib-1.3 (needed by hdf5-1.14.5)", fixed = TRUE)
  # A library without its SHA-256
  db3 <- db
  db3[which(db3[, "Package"] == "jpeg"), "Binary-SHA256"] <- NA
  expect_error(buildtools_resolve(db3, "hdf5"), "mac.r-project.org gives no Binary-SHA256 for jpeg-9f",
               fixed = TRUE)
})

test_that("a tarball entry belongs to the libraries only under the prefix, without .. or a leading /", {
  expect_identical(tar_entries_outside(c("opt/", "opt/R/", "opt/R/arm64/", "opt/R/arm64",
                                         "./opt/R/arm64/lib/a.a", "opt/R/arm64/include/a b.h"),
                                       "opt/R/arm64"), character())
  bad <- c("opt/R/arm64/../../etc/x", "/opt/R/arm64/lib/a.a", "opt/R/arm64x/a", "usr/", "opt/R/x86_64/")
  expect_identical(tar_entries_outside(c("opt/R/arm64/lib/b.a", bad), "opt/R/arm64"), bad)
})

# A tarball like mac.r-project.org's (xz) of `files` (path = content) made in
# a new folder; `modes` sets file modes, and `xattr` names a file that gets an
# extended attribute (bsdtar stores it in the tarball)
build_test_tarball <- function(dir, name, files, modes = character(), xattr = NULL) {
  src <- file.path(dir, paste(name, "src"))
  for (p in names(files)) {
    dir.create(dirname(file.path(src, p)), recursive = TRUE, showWarnings = FALSE)
    writeLines(files[[p]], file.path(src, p))
  }
  for (p in names(modes)) Sys.chmod(file.path(src, p), modes[[p]], use_umask = FALSE)
  if (!is.null(xattr)) {
    system2("/usr/bin/xattr", c("-w", "com.rave.test", "yes", shQuote(file.path(src, xattr))))
  }
  tarball <- file.path(dir, paste0(name, ".tar.xz"))
  top <- unique(sub("/.*$", "", names(files)))
  status <- system2("/usr/bin/tar", c("-cJf", shQuote(tarball), "-C", shQuote(src), shQuote(top)))
  stopifnot(identical(as.integer(status), 0L))
  tarball
}

test_that("unpacking puts each library's opt/R/arm64 into the root without extended attributes, after checking every listing", {
  tmp <- build_test_scratch()
  t1 <- build_test_tarball(tmp, "one", c("opt/R/arm64/lib/libone.a" = "one", "opt/R/arm64/include/one.h" = "h"),
                           xattr = "opt/R/arm64/lib/libone.a")
  t2 <- build_test_tarball(tmp, "two", c("opt/R/arm64/lib/libtwo.a" = "two",
                                         "opt/R/arm64/bin/two-config" = "#!/bin/sh"),
                           modes = c("opt/R/arm64/bin/two-config" = "0755"))
  root <- file.path(tmp, "roots", "buildtools")
  dir.create(root, recursive = TRUE)
  writeLines("old", file.path(root, "stale.txt"))
  buildtools_unpack(c(t1, t2), root)
  expect_identical(sort(list.files(root, recursive = TRUE, all.files = TRUE)),
                   c("bin/two-config", "include/one.h", "lib/libone.a", "lib/libtwo.a"))
  expect_identical(readLines(file.path(root, "lib", "libone.a")), "one")
  expect_identical(format(file.info(file.path(root, "bin", "two-config"))$mode), "755")
  status <- suppressWarnings(system2("/usr/bin/xattr", c("-p", "com.rave.test", shQuote(file.path(root, "lib", "libone.a"))),
                                     stdout = FALSE, stderr = FALSE))
  expect_false(identical(as.integer(status), 0L))

  # A tarball with anything outside opt/R/arm64: an error, and the root stays
  bad <- build_test_tarball(tmp, "bad", c("opt/R/arm64/lib/libbad.a" = "x", "usr/local/lib/libbad.a" = "x"))
  err <- tryCatch(buildtools_unpack(c(t1, bad), root), error = conditionMessage)
  expect_match(err, "bad.tar.xz has entries outside opt/R/arm64: usr/", fixed = TRUE)
  expect_match(err, "usr/local/lib/libbad.a", fixed = TRUE)
  expect_identical(sort(list.files(root, recursive = TRUE)),
                   c("bin/two-config", "include/one.h", "lib/libone.a", "lib/libtwo.a"))
})

test_that("a pkg without a Developer ID Installer signature is not accepted, and Gatekeeper is not asked", {
  tmp <- build_test_scratch()
  root <- file.path(tmp, "root")
  dir.create(root)
  writeLines("x", file.path(root, "x"))
  pkg <- file.path(tmp, "unsigned.pkg")
  status <- system2("/usr/bin/pkgbuild", c("--root", shQuote(root), "--identifier", "org.example.unsigned",
                                           "--version", "1", "--install-location", "/tmp/rave-test-unsigned",
                                           shQuote(pkg)), stdout = FALSE, stderr = FALSE)
  expect_identical(as.integer(status), 0L)
  res <- pkg_signature_check(pkg, spctl = "/nonexistent/spctl")
  expect_false(res$ok)
  expect_identical(res$signer, NA_character_)
  expect_match(res$reason, "is not signed by a developer certificate issued by Apple", fixed = TRUE)
  expect_true(any(grepl("no signature", res$log, fixed = TRUE)))
})

# ---- Helpers: the Distribution and the Installer screens ----------------------------------

# CRAN's R 4.6.2 arm64 Distribution (2026-12-12), descriptions shortened
build_test_cran_distribution <- c(
  '<?xml version="1.0" encoding="utf-8" standalone="yes"?>',
  '<installer-gui-script minSpecVersion="1">',
  '    <title>R 4.6.2 for macOS (ARM64)</title>',
  '    <options customize="allow" require-scripts="false" hostArchitectures="arm64"/>',
  '    <choices-outline>',
  '        <line choice="org.R-project.arm64.R.fw.pkg"/>',
  '        <line choice="org.R-project.arm64.R.GUI.pkg"/>',
  '        <line choice="org.r-project.arm64.tcltk.x11"/>',
  '        <line choice="org.r-project.arm64.texinfo"/>',
  '    </choices-outline>',
  '    <choice id="org.R-project.arm64.R.fw.pkg" visible="true" title="R 4.6.2 Framework" tooltip="R 4.6.2 Framework" description="R framework version 4.6.2 (64-bit ARM Macs only) for macOS 14 (Sonoma) or higher.">',
  '        <pkg-ref id="org.R-project.arm64.R.fw.pkg"/>',
  '    </choice>',
  '    <pkg-ref id="org.R-project.arm64.R.fw.pkg" version="4.6.2" onConclusion="none" packageIdentifier="org.R-project.R.fw.pkg" installKBytes="157212" updateKBytes="0">#R-fw.pkg</pkg-ref>',
  '    <choice id="org.R-project.arm64.R.GUI.pkg" visible="true" title="R GUI 1.84" tooltip="R for Mac OS X GUI 1.84 Application" description="This is the Mac GUI application for R.">',
  '        <pkg-ref id="org.R-project.arm64.R.GUI.pkg"/>',
  '    </choice>',
  '    <pkg-ref id="org.R-project.arm64.R.GUI.pkg" version="1.84" onConclusion="none" packageIdentifier="org.R-project.R.GUI.pkg" installKBytes="5285" updateKBytes="0">#R-app.pkg</pkg-ref>',
  '    <choice title="Tcl/Tk 8.6.13" id="org.r-project.arm64.tcltk.x11" tooltip="Tcl/Tk 8.6.13 (X11)" description="Needed for the tcltk R package.">',
  '        <pkg-ref id="org.r-project.arm64.tcltk.x11"/>',
  '    </choice>',
  '    <pkg-ref id="org.r-project.arm64.tcltk.x11" version="8.6.13" onConclusion="none" packageIdentifier="org.r-project.arm64.tcltk" installKBytes="15708" updateKBytes="0">#tcltk.pkg</pkg-ref>',
  '    <choice title="Texinfo 7.3" id="org.r-project.arm64.texinfo" tooltip="Texinfo 7.3" description="Needed for building documentation.">',
  '        <pkg-ref id="org.r-project.arm64.texinfo"/>',
  '    </choice>',
  '    <pkg-ref id="org.r-project.arm64.texinfo" version="7.3" onConclusion="none" installKBytes="9992" updateKBytes="0">#texinfo.pkg</pkg-ref>',
  '    <welcome file="welcome.rtf" uti="public.rtf"/>',
  '    <license file="license.rtf" uti="public.rtf"/>',
  '    <background file="background.tiff" mime-type="image/tiff" scaling="proportional"/>',
  '    <!-- <background-darkAqua file="background.tiff" mime-type="image/tiff" scaling="proportional"/> -->',
  '    <pkg-ref id="org.R-project.arm64.R.fw.pkg">',
  '        <bundle-version>',
  '            <bundle CFBundleVersion="4.6.2" id="org.r-project.R-framework" path="R.framework"/>',
  '        </bundle-version>',
  '    </pkg-ref>',
  '    <pkg-ref id="org.r-project.arm64.tcltk.x11">',
  '        <bundle-version/>',
  '    </pkg-ref>',
  '</installer-gui-script>'
)
build_test_cran_ids <- c("org.R-project.arm64.R.fw.pkg", "org.R-project.arm64.R.GUI.pkg",
                         "org.r-project.arm64.tcltk.x11", "org.r-project.arm64.texinfo")

test_that("CRAN's Distribution gives its outline lines, choices and pkg-refs, each verbatim", {
  parts <- distribution_parts(build_test_cran_distribution)
  expect_identical(parts$outline, sprintf('        <line choice="%s"/>', build_test_cran_ids))
  expect_identical(vapply(parts$choices, `[[`, "", "id"), build_test_cran_ids)
  expect_identical(parts$choices[[3]]$refs, "org.r-project.arm64.tcltk.x11")
  expect_identical(parts$choices[[1]]$text, paste(build_test_cran_distribution[11:13], collapse = "\n"))
  expect_identical(parts$files, stats::setNames(c("R-fw.pkg", "R-app.pkg", "tcltk.pkg", "texinfo.pkg"),
                                                build_test_cran_ids))
  expect_length(parts$pkg_refs, 6L)
  expect_identical(parts$pkg_refs[[1]], build_test_cran_distribution[[14]])
  expect_identical(parts$pkg_refs[[5]], paste(build_test_cran_distribution[31:35], collapse = "\n"))
  expect_identical(parts$pkg_refs[[6]], paste(build_test_cran_distribution[36:38], collapse = "\n"))

  # Attributes are set in the opening tag, replaced when there
  text <- parts$choices[[3]]$text
  ticked_off <- set_choice_attributes(text, c(start_selected = "false"))
  expect_identical(ticked_off, sub('description="Needed for the tcltk R package.">',
                                   'description="Needed for the tcltk R package." start_selected="false">',
                                   text, fixed = TRUE))
  expect_identical(set_choice_attributes(ticked_off, c(start_selected = "true")),
                   sub('start_selected="false"', 'start_selected="true"', ticked_off, fixed = TRUE))

  # Nested choices are not handled
  nested <- sub('<line choice="org.r-project.arm64.texinfo"/>',
                '<line choice="org.r-project.arm64.texinfo"><line choice="x"/></line>',
                build_test_cran_distribution, fixed = TRUE)
  expect_error(distribution_parts(nested), "nested choices", fixed = TRUE)
})

test_that("a template's placeholders are filled once, and one without a value is an error", {
  expect_identical(
    fill_template(c("a @X@ b @Y_2@", "@X@@X@", "no placeholder", "mail@example.com"),
                  list(X = "1", Y_2 = "@X@", EXTRA = "unused")),
    c("a 1 b @X@", "11", "no placeholder", "mail@example.com")
  )
  expect_identical(fill_template("@T@", list(T = c("a", "b"))), "a, b")
  expect_error(fill_template(c("@A@ @B@", "@C@ @A@"), list(B = "b")),
               "The template has placeholders without a value: @A@, @C@", fixed = TRUE)
  expect_identical(html_escape(c("a<b>&\"c'", "plain")), c("a&lt;b&gt;&amp;&quot;c&#39;", "plain"))
})

build_test_distribution_values <- list(
  BUILD_ID = "2026.12.5", R_VERSION = "4.6.2", R_MINOR = "4.6", MIN_MACOS = "14.0",
  TEMPLATES = "cvs_avg35_inMNI152, fsaverage, N27", PANDOC_VERSION = "3.7.0.2", PACKAGE_COUNT = 225L,
  PYTHON_VERSION = "3.11.18", NODE_VERSION = "26.15.0", CADDY_VERSION = "2.11.9",
  BUILDTOOLS_DESCRIPTION = "Static libraries (hdf5 & fftw) <for compiling>"
)

build_test_build_distribution <- function(extra = NULL, required = "R-fw.pkg") {
  build_distribution(readLines(file.path(build_test_installer, "Distribution.xml.in")),
                     build_test_cran_distribution, build_test_distribution_values,
                     required = required, unticked = c("tcltk.pkg", "texinfo.pkg"), extra = extra)
}

build_test_xmllint <- function(lines) {
  f <- tempfile(fileext = ".xml")
  on.exit(unlink(f))
  writeLines(lines, f)
  suppressWarnings(system2("/usr/bin/xmllint", c("--noout", shQuote(f)), stdout = TRUE, stderr = TRUE))
}

# The opening tag of a choice in a Distribution's text
build_test_choice_tag <- function(text, id) {
  regmatches(text, regexpr(sprintf('<choice [^>]*id="%s"[^>]*>', id), text))
}

test_that("the Distribution has CRAN's choices first, the framework required, /opt ones unticked, and RAVE's after", {
  dist <- build_test_build_distribution()
  expect_identical(build_test_xmllint(dist), character())
  text <- paste(dist, collapse = "\n")
  expect_false(grepl("@[A-Z][A-Z0-9_]*@", text))
  lines <- regmatches(text, gregexpr('<line choice="[^"]*"', text))[[1]]
  expect_identical(sub('^<line choice="([^"]*)"$', "\\1", lines), c(
    build_test_cran_ids, "org.rave-ieeg.rave.shared-data", "org.rave-ieeg.rave.pandoc",
    "org.rave-ieeg.rave.python", "org.rave-ieeg.rave.nodejs", "org.rave-ieeg.rave.caddy",
    "org.rave-ieeg.rave.r4.6", "org.rave-ieeg.rave.app", "org.rave-ieeg.rave.buildtools"
  ))
  # Python, Node.js and Caddy: optional, and ticked
  python <- build_test_choice_tag(text, "org.rave-ieeg.rave.python")
  node <- build_test_choice_tag(text, "org.rave-ieeg.rave.nodejs")
  caddy <- build_test_choice_tag(text, "org.rave-ieeg.rave.caddy")
  for (tag in c(python, node, caddy)) {
    expect_match(tag, 'start_selected="true"', fixed = TRUE)
    expect_false(grepl("enabled=", tag, fixed = TRUE), info = tag)
  }
  expect_match(python, 'title="Python for RAVE (Python 3.11.18)"', fixed = TRUE)
  expect_match(python, "/Applications/rave/ExternBin/conda", fixed = TRUE)
  expect_match(python, "rave run python", fixed = TRUE)
  expect_match(node, 'title="Node.js 26.15.0"', fixed = TRUE)
  expect_match(node, "/Applications/rave/ExternBin/nodejs", fixed = TRUE)
  expect_match(node, "rave run node", fixed = TRUE)
  expect_match(caddy, 'title="Caddy 2.11.9"', fixed = TRUE)
  expect_match(caddy, "/Applications/rave/ExternBin/caddy", fixed = TRUE)
  expect_match(caddy, "cert.dipterix.org", fixed = TRUE)
  expect_match(build_test_choice_tag(text, "org.R-project.arm64.R.fw.pkg"),
               'start_selected="true" selected="true" start_enabled="false" enabled="false">', fixed = TRUE)
  expect_match(build_test_choice_tag(text, "org.r-project.arm64.tcltk.x11"), 'start_selected="false"', fixed = TRUE)
  expect_match(build_test_choice_tag(text, "org.r-project.arm64.texinfo"), 'start_selected="false"', fixed = TRUE)
  expect_false(grepl("selected|enabled", build_test_choice_tag(text, "org.R-project.arm64.R.GUI.pkg")))
  expect_match(build_test_choice_tag(text, "org.rave-ieeg.rave.buildtools"), 'start_selected="false"', fixed = TRUE)
  for (id in c("org.rave-ieeg.rave.shared-data", "org.rave-ieeg.rave.pandoc", "org.rave-ieeg.rave.r4.6",
               "org.rave-ieeg.rave.app")) {
    expect_match(build_test_choice_tag(text, id), 'selected="true" start_enabled="false" enabled="false"',
                 fixed = TRUE, info = id)
  }
  refs <- regmatches(text, gregexpr(">#[^<]+</pkg-ref>", text))[[1]]
  expect_identical(refs, sprintf(">#%s</pkg-ref>", c(
    "R-fw.pkg", "R-app.pkg", "tcltk.pkg", "texinfo.pkg", "rave-shared-data.pkg", "rave-pandoc.pkg",
    "rave-python.pkg", "rave-nodejs.pkg", "rave-caddy.pkg", "rave-r4.6.pkg", "rave-app.pkg",
    "rave-buildtools.pkg"
  )))
  expect_match(text, 'hostArchitectures="arm64"', fixed = TRUE)
  expect_match(text, "<title>RAVE 2026.12.5 (R 4.6.2)</title>", fixed = TRUE)
  expect_match(text, 'description="Static libraries (hdf5 &amp; fftw) &lt;for compiling&gt;"', fixed = TRUE)
  expect_match(text, 'description="RAVE\'s 225 R packages', fixed = TRUE)
  expect_false(grepl("welcome.rtf|license.rtf|background", text))
  expect_match(text, '<bundle CFBundleVersion="4.6.2" id="org.r-project.R-framework" path="R.framework"/>',
               fixed = TRUE)

  expect_error(build_test_build_distribution(required = "nosuch.pkg"),
               "CRAN's Distribution has no choice for nosuch.pkg", fixed = TRUE)
})

test_that("gfortran's components join the libraries' choice, and a clash of component names is an error", {
  # The shape of mac.r-project.org's gfortran-14.2-universal.pkg, which is
  # what productbuild --package writes: a "default" line around the
  # component's own line, and a pkg-ref outside the choices that only holds
  # <bundle-version/>
  gfortran <- c(
    '<?xml version="1.0" encoding="utf-8" standalone="yes"?>',
    '<installer-gui-script minSpecVersion="2">',
    '    <pkg-ref id="org.r-project.universal.gfortran">',
    '        <bundle-version/>',
    '    </pkg-ref>',
    '    <options customize="never" require-scripts="false" hostArchitectures="x86_64,arm64"/>',
    '    <volume-check>',
    '        <allowed-os-versions>',
    '            <os-version min="11.0.0"/>',
    '        </allowed-os-versions>',
    '    </volume-check>',
    '    <choices-outline>',
    '        <line choice="default">',
    '            <line choice="org.r-project.universal.gfortran"/>',
    '        </line>',
    '    </choices-outline>',
    '    <choice id="default"/>',
    '    <choice id="org.r-project.universal.gfortran" visible="false">',
    '        <pkg-ref id="org.r-project.universal.gfortran"/>',
    '    </choice>',
    '    <welcome file="welcome.rtf" uti="public.rtf"/>',
    paste0('    <pkg-ref id="org.r-project.universal.gfortran" version="14.2.0.2" onConclusion="none" ',
           'installKBytes="867138" updateKBytes="0">#gfortran.pkg</pkg-ref>'),
    '</installer-gui-script>'
  )
  refs <- distribution_pkg_refs(gfortran)
  expect_identical(refs$files, c("org.r-project.universal.gfortran" = "gfortran.pkg"))
  expect_identical(refs$pkg_refs, c(
    '    <pkg-ref id="org.r-project.universal.gfortran">\n        <bundle-version/>\n    </pkg-ref>',
    paste0('    <pkg-ref id="org.r-project.universal.gfortran" version="14.2.0.2" onConclusion="none" ',
           'installKBytes="867138" updateKBytes="0">#gfortran.pkg</pkg-ref>')
  ))
  # CRAN's outline is still read strictly
  expect_error(distribution_parts(gfortran), "nested choices", fixed = TRUE)

  dist <- build_test_build_distribution(extra = refs)
  expect_identical(build_test_xmllint(dist), character())
  text <- paste(dist, collapse = "\n")
  choice <- regmatches(text, regexpr('(?s)<choice id="org.rave-ieeg.rave.buildtools".*?</choice>', text, perl = TRUE))
  expect_match(choice, '<pkg-ref id="org.r-project.universal.gfortran"/>', fixed = TRUE)
  expect_match(text, '>#gfortran.pkg</pkg-ref>\n</installer-gui-script>', fixed = TRUE)
  expect_false(grepl('choice id="default"', text, fixed = TRUE))
  expect_false(grepl('<line choice="org.r-project.universal.gfortran"', text, fixed = TRUE))
  expect_false(grepl("x86_64|volume-check|welcome.rtf", text))

  clash <- sub("#gfortran.pkg", "#R-fw.pkg", gfortran, fixed = TRUE)
  expect_error(build_test_build_distribution(extra = distribution_pkg_refs(clash)),
               "Two components are named R-fw.pkg", fixed = TRUE)
})

# Runs the Distribution's installation check with JavaScript for Automation,
# with stand-ins for Installer's `system` and `my`. arm64 NA: an Intel Mac (no
# such sysctl); r_version NA: no R. Returns ok, type, title and message.
build_test_installation_check <- function(dist, arm64 = 1, macos = "26.2", r_version = "4.6.2") {
  text <- paste(dist, collapse = "\n")
  script <- sub("(?s)^.*<script><!\\[CDATA\\[(.*?)\\]\\]></script>.*$", "\\1", text, perl = TRUE)
  plist <- if (is.na(r_version)) "null" else sprintf("{CFBundleVersion: '%s'}", r_version)
  js <- c(
    "var my = {result: {}};",
    "function compareVersions(a, b) {",
    "  var x = String(a).split('.'), y = String(b).split('.');",
    "  for (var i = 0; i < Math.max(x.length, y.length); i++) {",
    "    var p = Number(x[i] || 0), q = Number(y[i] || 0);",
    "    if (p != q) return p < q ? -1 : 1;",
    "  }",
    "  return 0;",
    "}",
    sprintf("var system = {sysctl: function(name) { return name == 'hw.optional.arm64' ? %s : undefined; },",
            if (is.na(arm64)) "undefined" else arm64),
    sprintf("  version: {ProductVersion: '%s'}, compareVersions: compareVersions,", macos),
    sprintf("  files: {plistAtPath: function(path) { return path == '/Library/Frameworks/R.framework/Resources/Info.plist' ? %s : null; }}};",
            plist),
    script,
    "var ok = rave_installation_check();",
    "[String(ok), my.result.type || '', my.result.title || '', my.result.message || ''].join('\\n');"
  )
  f <- tempfile(fileext = ".js")
  on.exit(unlink(f))
  writeLines(js, f)
  out <- system2("/usr/bin/osascript", c("-l", "JavaScript", shQuote(f)), stdout = TRUE, stderr = TRUE)
  stopifnot(length(out) == 4L)
  list(ok = out[[1]], type = out[[2]], title = out[[3]], message = out[[4]])
}

test_that("the installation check stops on Intel and old macOS, and only warns about another R minor", {
  skip_if_not(file.exists("/usr/bin/osascript"))
  dist <- build_test_build_distribution()
  expect_identical(build_test_installation_check(dist), list(ok = "true", type = "", title = "", message = ""))
  expect_identical(build_test_installation_check(dist, macos = "14.0")$ok, "true")
  expect_identical(build_test_installation_check(dist, r_version = "4.6.0")$ok, "true")
  expect_identical(build_test_installation_check(dist, r_version = NA)$ok, "true")
  expect_identical(build_test_installation_check(dist, arm64 = NA), list(
    ok = "false", type = "Fatal", title = "This Mac does not have Apple silicon",
    message = "RAVE 2026.12.5 is for Macs with Apple silicon (M1 or later)."
  ))
  expect_identical(build_test_installation_check(dist, macos = "13.6.1"), list(
    ok = "false", type = "Fatal", title = "This Mac needs a newer macOS",
    message = "RAVE 2026.12.5 installs R 4.6.2, which needs macOS 14.0 or later."
  ))
  expect_identical(build_test_installation_check(dist, r_version = "4.5.1"), list(
    ok = "false", type = "Warning", title = "This Mac uses R 4.5",
    message = "This Mac uses R 4.5. Installing RAVE makes R 4.6 the Mac's R; packages installed for R 4.5 must be installed again for R 4.6."
  ))
})

test_that("CRAN's components that write under /opt are found from their Bom and install location", {
  tmp <- build_test_scratch()
  cran <- file.path(tmp, "cran")
  component <- function(file, id, location, path) {
    root <- file.path(tmp, "roots", file)
    dir.create(dirname(file.path(root, path)), recursive = TRUE)
    writeLines("x", file.path(root, path))
    dir.create(file.path(cran, file), recursive = TRUE)
    stopifnot(system2("/usr/bin/mkbom", c(shQuote(root), shQuote(file.path(cran, file, "Bom")))) == 0L)
    writeLines(c('<?xml version="1.0" encoding="utf-8"?>',
                 sprintf('<pkg-info format-version="2" identifier="%s" version="1" install-location="%s" auth="root">',
                         id, location), "</pkg-info>"),
               file.path(cran, file, "PackageInfo"))
  }
  component("R-fw.pkg", "org.R-project.R.fw.pkg", "/Library/Frameworks", "R.framework/Versions/4.6/Resources/README")
  component("R-app.pkg", "org.R-project.R.GUI.pkg", "/Applications", "R.app/Contents/README")
  component("tcltk.pkg", "org.r-project.arm64.tcltk", "/", "opt/R/arm64/lib/libtcl8.6.a")
  component("other.pkg", "org.example.other", "/opt/R/arm64", "lib/libother.a")
  comps <- cran_components(cran)
  expect_identical(comps$file, c("R-app.pkg", "R-fw.pkg", "other.pkg", "tcltk.pkg"))
  expect_identical(comps$identifier, c("org.R-project.R.GUI.pkg", "org.R-project.R.fw.pkg", "org.example.other",
                                       "org.r-project.arm64.tcltk"))
  expect_identical(comps$opt, c(FALSE, FALSE, TRUE, TRUE))
  expect_identical(comps$framework, c(FALSE, TRUE, FALSE, FALSE))
  unlink(file.path(cran, "R-fw.pkg"), recursive = TRUE)
  expect_error(cran_components(cran), "Expected one R framework component", fixed = TRUE)
})

test_that("the package table lists every package folder with its license, escaped", {
  tmp <- build_test_scratch()
  lib <- file.path(tmp, "library")
  desc <- function(pkg, fields) {
    dir.create(file.path(lib, pkg), recursive = TRUE)
    writeLines(c(paste("Package:", pkg), fields), file.path(lib, pkg, "DESCRIPTION"))
  }
  desc("zeta", c("Version: 1.0", "License: GPL (>= 2)", "Repository: CRAN"))
  desc("Alpha", c("Version: 0.2", "License: MIT + file LICENSE",
                  "RemoteRepos: https://rave-ieeg.r-universe.dev", "Repository: https://rave-ieeg.r-universe.dev"))
  desc("ravemanager", c("Version: 1.0.75", "License: MIT + file LICENSE"))
  dir.create(file.path(lib, "_cache"))
  lic <- package_licenses(lib)
  expect_identical(names(lic), c("Package", "Version", "License", "Repository"))
  expect_identical(lic$Package, c("Alpha", "ravemanager", "zeta"))
  expect_identical(lic$License, c("MIT + file LICENSE", "MIT + file LICENSE", "GPL (>= 2)"))
  expect_identical(lic$Repository, c("https://rave-ieeg.r-universe.dev", "local", "CRAN"))
  expect_identical(license_rows_html(lic)[[3]],
                   "<tr><td>zeta</td><td>1.0</td><td>GPL (&gt;= 2)</td><td>CRAN</td></tr>")
})

test_that("the libraries' choice and license say what they install, and whether gfortran is included", {
  expect_identical(
    buildtools_description("hdf5-1.14.5, fftw-3.3.10", NA),
    paste("Static libraries for compiling R packages from source, from mac.r-project.org, in /opt/R/arm64:",
          "hdf5-1.14.5, fftw-3.3.10. GNU Fortran is not included. Compiling also needs Apple's Command Line",
          "Tools (xcode-select --install).")
  )
  expect_match(buildtools_description("hdf5-1.14.5", "gfortran-14.2-universal.pkg"),
               "in /opt/R/arm64: hdf5-1.14.5. GNU Fortran, from mac.r-project.org's gfortran-14.2-universal.pkg, in /opt/gfortran.",
               fixed = TRUE)
  expect_match(gfortran_license_html(NA), "GNU Fortran is not part of this installer", fixed = TRUE)
  kept <- gfortran_license_html("gfortran-14.2-universal.pkg")
  expect_match(kept, "<code>gfortran-14.2-universal.pkg</code>", fixed = TRUE)
  expect_match(kept, "https://github.com/R-macos/gcc-14-branch", fixed = TRUE)
  expect_match(kept, "GCC Runtime Library Exception", fixed = TRUE)
})

test_that("the screens are filled from the build's facts: plain values escaped, fragments as they are", {
  tmp <- build_test_scratch()
  out <- file.path(tmp, "resources")
  templates <- file.path(build_test_installer, "resources")
  values <- list(
    BUILD_ID = "2026.12.5", R_VERSION = "4.6.2", R_MINOR = "4.6", PACKAGE_COUNT = 225L,
    TEMPLATES = "cvs_avg35_inMNI152, fsaverage, N27", PANDOC_VERSION = "3.7.0.2", RAVEMANAGER_VERSION = "1.0.75",
    PIPELINES_COMMIT = strrep("b", 40), GISTS_COMMIT = strrep("c", 40), BUILDTOOLS_REPO = "darwin23/arm64",
    BUILDTOOLS_LIBRARIES = "hdf5-1.14.5 <&>", PYTHON_VERSION = "3.11.18", MINIFORGE_VERSION = "26.9.4-2",
    PYTHON_PACKAGE_COUNT = 357L, NODE_VERSION = "26.15.0", CADDY_VERSION = "2.11.9"
  )
  fragments <- c(PACKAGE_ROWS = "<tr><td>x</td></tr>", RAVEMANAGER_LICENSE = "MIT &amp; more",
                 GFORTRAN_HTML = gfortran_license_html(NA), PYTHON_PACKAGE_ROWS = "<tr><td>numpy</td></tr>",
                 NODE_LICENSE = "Node.js is licensed &lt;MIT&gt;", CADDY_LICENSE = "Apache License &lt;2.0&gt;")
  paths <- build_resources(templates, out, values, fragments)
  expect_identical(basename(paths), c("welcome.html", "readme.html", "license.html", "conclusion.html"))
  for (p in paths) {
    expect_false(any(grepl("@[A-Z][A-Z0-9_]*@", readLines(p))), info = p)
  }
  read <- function(name) paste(readLines(file.path(out, name)), collapse = "\n")
  expect_match(read("welcome.html"), "<h1>RAVE 2026.12.5 for R 4.6.2</h1>", fixed = TRUE)
  expect_match(read("welcome.html"), "RAVE's 225 R packages", fixed = TRUE)
  expect_match(read("readme.html"), "sudo /Applications/rave/r4.6/uninstall.sh", fixed = TRUE)
  expect_match(read("license.html"), "<tr><td>x</td></tr>", fixed = TRUE)
  expect_match(read("license.html"), "hdf5-1.14.5 &lt;&amp;&gt;", fixed = TRUE)
  expect_match(read("license.html"), "<pre>MIT &amp; more</pre>", fixed = TRUE)
  expect_match(read("license.html"), "https://mac.r-project.org/bin/darwin23/arm64", fixed = TRUE)
  expect_match(read("conclusion.html"), "<h1>RAVE 2026.12.5 is installed</h1>", fixed = TRUE)
  # Python, Node.js and Caddy: optional items on the Welcome screen; where
  # they are, `rave run` and how to remove them on the Read Me; their
  # licenses. Caddy's first-start request to cert.dipterix.org is named on
  # the Welcome screen and explained on the Read Me
  expect_match(read("welcome.html"), "Python 3.11.18", fixed = TRUE)
  expect_match(read("welcome.html"), "Node.js 26.15.0", fixed = TRUE)
  expect_match(read("welcome.html"), "Caddy 2.11.9", fixed = TRUE)
  expect_match(read("welcome.html"), "cert.dipterix.org", fixed = TRUE)
  expect_match(read("welcome.html"), "optional", fixed = TRUE)
  for (text in c("/Applications/rave/ExternBin/conda", "/Applications/rave/ExternBin/nodejs",
                 "/Applications/rave/ExternBin/caddy", "/Applications/rave/bin", "rave run python", "rave run node",
                 "sudo rm -rf /Applications/rave/ExternBin/conda", "sudo rm -rf /Applications/rave/ExternBin/nodejs",
                 "sudo rm -rf /Applications/rave/ExternBin/caddy", "https://cert.dipterix.org",
                 "<code>HTTPS: no</code>")) {
    expect_match(read("readme.html"), text, fixed = TRUE, info = text)
  }
  license <- read("license.html")
  for (text in c("Miniforge 26.9.4-2", "BSD-3-Clause", "Python Software Foundation License", "357 packages",
                 "<tr><td>numpy</td></tr>", "<pre>Node.js is licensed &lt;MIT&gt;</pre>", "Node.js 26.15.0",
                 "https://github.com/conda-forge", "https://pypi.org", "https://nodejs.org/dist/v26.15.0/",
                 "Caddy 2.11.9", "<pre>Apache License &lt;2.0&gt;</pre>",
                 "https://github.com/caddyserver/caddy/releases/tag/v2.11.9")) {
    expect_match(license, text, fixed = TRUE, info = text)
  }

  expect_error(build_resources(templates, out, values[-1], fragments), "@BUILD_ID@", fixed = TRUE)
  expect_error(build_resources(templates, out, values, c(fragments, BUILD_ID = "x")),
               "Given as a value and as a fragment: BUILD_ID", fixed = TRUE)
})

# ---- The app and pkg stages -------------------------------------------------------------

build_test_plist_value <- function(plist, key) {
  suppressWarnings(system2("/usr/bin/plutil", c("-extract", key, "raw", "-o", "-", shQuote(plist)),
                           stdout = TRUE, stderr = TRUE))
}

# Skips a test that builds RAVE.app where Swift cannot be compiled: stage app
# needs swiftc, from Xcode or the Command Line Tools. xcrun runs only once
# xcode-select names a developer folder (without one, xcrun offers to install
# the tools in a dialog).
build_test_swiftc <- function() {
  dev <- suppressWarnings(system2("/usr/bin/xcode-select", "-p", stdout = FALSE, stderr = FALSE))
  if (!identical(as.integer(dev), 0L)) {
    skip("no developer tools (xcode-select -p) to compile RAVE.app")
  }
  found <- suppressWarnings(system2("/usr/bin/xcrun", c("--find", "swiftc"), stdout = FALSE, stderr = FALSE))
  if (!identical(as.integer(found), 0L)) {
    skip("no swiftc (xcrun --find swiftc) to compile RAVE.app")
  }
}

# RAVE.app as stage app builds it (build 2026.12.5, MinMacOS 14.0), built once
# for the tests that only read it or copy it: list(status, log, app). Its
# build folder is removed when this file's tests end. The app is never run.
build_test_built_app <- local({
  built <- NULL
  function() {
    build_test_swiftc()
    r <- build_test_installed_r()
    if (is.null(built)) {
      tmp <- build_test_scratch(env = testthat::teardown_env())
      b <- file.path(tmp, "b")
      dir.create(file.path(b, "state"), recursive = TRUE)
      build_state_write(b, "r", list(RVersion = r$version, RMinor = r$minor, FrameworkDir = r$minor,
                                     MinMacOS = "14.0", RPkg = "cran/R-test-arm64.pkg"))
      res <- run_build(tmp, c("--stages", "app", "--build-dir", b, "--build-id", "2026.12.5"))
      log <- file.path(b, "logs", "app.log")
      built <<- list(status = res$status,
                     log = c(res$stderr, if (file.exists(log)) readLines(log, warn = FALSE)),
                     app = file.path(b, "roots", "app", "RAVE.app"))
    }
    built
  }
})

# Signs a copy of RAVE.app ad hoc again, after a test changed it
build_test_resign_app <- function(app) {
  status <- system2("/usr/bin/codesign", c("--force", "--sign", "-", shQuote(app)), stdout = FALSE, stderr = FALSE)
  stopifnot(identical(as.integer(status), 0L))
  invisible(app)
}

build_test_plutil <- function(...) {
  status <- system2("/usr/bin/plutil", shQuote(c(...)), stdout = FALSE, stderr = FALSE)
  stopifnot(identical(as.integer(status), 0L))
  invisible(TRUE)
}

test_that("stage app compiles RAVE.swift with swiftc", {
  built <- build_test_built_app()
  expect_identical(built$status, 0L, info = paste(built$log, collapse = "\n"))
  exe <- file.path(built$app, "Contents", "MacOS", "RAVE")
  expect_true(file.exists(exe))
  expect_identical(unname(file.access(exe, 1L)), 0L)
  expect_identical(build_test_plist_value(file.path(built$app, "Contents", "Info.plist"), "CFBundleExecutable"),
                   "RAVE")
  expect_match(system2("/usr/bin/file", c("-b", shQuote(exe)), stdout = TRUE),
               "Mach-O 64-bit executable arm64", fixed = TRUE)
  # A Swift program (it links the Swift runtime), for the build's oldest macOS
  links <- system2("/usr/bin/otool", c("-L", shQuote(exe)), stdout = TRUE)
  expect_true(any(grepl("/libswiftCore.dylib", links, fixed = TRUE)), info = paste(links, collapse = "\n"))
  load_commands <- trimws(system2("/usr/bin/otool", c("-l", shQuote(exe)), stdout = TRUE))
  expect_true("minos 14.0" %in% load_commands)
  # No AppleScript is left: no compiled script, no source
  expect_false(file.exists(file.path(built$app, "Contents", "Resources", "Scripts")))
  expect_false(file.exists(file.path(build_test_installer, "app", "RAVE.applescript")))
  expect_true(any(grepl("swiftc", built$log, fixed = TRUE)), info = paste(built$log, collapse = "\n"))
})

test_that("stage app sets NSAllowsLocalNetworking", {
  built <- build_test_built_app()
  expect_identical(built$status, 0L, info = paste(built$log, collapse = "\n"))
  plist <- file.path(built$app, "Contents", "Info.plist")
  expect_identical(build_test_plist_value(plist, "NSAppTransportSecurity.NSAllowsLocalNetworking"), "true")
  ats <- system2("/usr/bin/plutil", c("-extract", "NSAppTransportSecurity", "xml1", "-o", "-", shQuote(plist)),
                 stdout = TRUE)
  expect_true(any(grepl("<true/>", ats, fixed = TRUE)), info = paste(ats, collapse = "\n"))
  # Only the local network: no other exception of App Transport Security
  keys <- system2("/usr/bin/plutil", c("-extract", "NSAppTransportSecurity", "json", "-o", "-", shQuote(plist)),
                  stdout = TRUE)
  expect_identical(keys, "{\"NSAllowsLocalNetworking\":true}")
})

test_that("stage app keeps rave-app.sh as the fallback", {
  built <- build_test_built_app()
  expect_identical(built$status, 0L, info = paste(built$log, collapse = "\n"))
  helper <- file.path(built$app, "Contents", "Resources", "rave-app.sh")
  expect_identical(unname(tools::md5sum(helper)),
                   unname(tools::md5sum(file.path(build_test_installer, "app", "rave-app.sh"))))
  expect_identical(format(file.info(helper)$mode), "755")
  # The app offers it when the launcher ends: the alert's button is in the
  # program (the app is never run here)
  exe <- file.path(built$app, "Contents", "MacOS", "RAVE")
  bytes <- readBin(exe, "raw", file.info(exe)$size)
  expect_true(length(grepRaw("Start RAVE without the launcher", bytes, fixed = TRUE)) > 0L)
})

test_that("gate (i): RAVE.app must set NSAllowsLocalNetworking, and codesign must verify it", {
  built <- build_test_built_app()
  expect_identical(built$status, 0L, info = paste(built$log, collapse = "\n"))
  tmp <- build_test_scratch()
  root <- file.path(tmp, "roots", "app")
  dir.create(root, recursive = TRUE)
  expect_identical(app_problems(root),
                   sprintf("No RAVE.app at %s: run stage app first.", file.path(root, "RAVE.app")))
  app <- file.path(root, "RAVE.app")
  stopifnot(identical(as.integer(system2("/bin/cp", c("-R", shQuote(built$app), shQuote(app)))), 0L))
  plist <- file.path(app, "Contents", "Info.plist")
  expect_identical(app_problems(root), character())

  # Set to false, or not there: one problem, which names the key
  build_test_plutil("-replace", "NSAppTransportSecurity.NSAllowsLocalNetworking", "-bool", "NO", plist)
  build_test_resign_app(app)
  problems <- app_problems(root)
  expect_length(problems, 1L)
  expect_match(problems, "NSAllowsLocalNetworking", fixed = TRUE)
  build_test_plutil("-remove", "NSAppTransportSecurity", plist)
  build_test_resign_app(app)
  problems <- app_problems(root)
  expect_length(problems, 1L)
  expect_match(problems, "NSAllowsLocalNetworking", fixed = TRUE)

  # Info.plist changed after signing: the signature no longer verifies
  build_test_plutil("-insert", "NSAppTransportSecurity", "-json", "{\"NSAllowsLocalNetworking\":true}", plist)
  problems <- app_problems(root)
  expect_length(problems, 1L)
  expect_match(problems, sprintf("codesign --verify --strict fails on %s", app), fixed = TRUE)
  build_test_resign_app(app)
  expect_identical(app_problems(root), character())
})

test_that("stage check fails an app without NSAllowsLocalNetworking", {
  built <- build_test_built_app()
  expect_identical(built$status, 0L, info = paste(built$log, collapse = "\n"))
  r <- build_test_installed_r()
  tmp <- build_test_scratch()
  b <- file.path(tmp, "b")
  dir.create(file.path(b, "state"), recursive = TRUE)
  # A build that has the facts stage check needs, but no library, pandoc,
  # Python or Node.js: gates (b), (d), (f) and (g) fail whatever the app
  build_test_info_state(b, r)
  build_state_write(b, "sign", list(Signed = "true", SignIdentity = "-"))
  roots <- file.path(b, "roots")
  for (dir in file.path(roots, c("pandoc", "nodejs", "conda", "app"))) {
    dir.create(dir, recursive = TRUE, showWarnings = FALSE)
  }
  writeLines("BuildId: 2026.12.5", file.path(roots, "build", "BUILD"))
  app <- file.path(roots, "app", "RAVE.app")
  stopifnot(identical(as.integer(system2("/bin/cp", c("-R", shQuote(built$app), shQuote(app)))), 0L))
  plist <- file.path(app, "Contents", "Info.plist")
  check <- function() {
    res <- run_build(tmp, c("--stages", "check", "--build-dir", b, "--build-id", "2026.12.5"))
    list(status = res$status, log = readLines(file.path(b, "logs", "check.log"), warn = FALSE))
  }

  # Without the key (signed again, so that only the key is wrong)
  build_test_plutil("-remove", "NSAppTransportSecurity.NSAllowsLocalNetworking", plist)
  build_test_resign_app(app)
  res <- check()
  expect_identical(res$status, 1L)
  expect_true("app: 1 problems, see above" %in% res$log, info = paste(res$log, collapse = "\n"))
  expect_true(any(grepl(sprintf("%s does not set NSAppTransportSecurity/NSAllowsLocalNetworking to true", plist),
                        res$log, fixed = TRUE)), info = paste(res$log, collapse = "\n"))
  expect_false(file.exists(file.path(b, "state", "check.dcf")))

  # With the key, gate (i) passes
  build_test_plutil("-insert", "NSAppTransportSecurity.NSAllowsLocalNetworking", "-bool", "YES", plist)
  build_test_resign_app(app)
  res <- check()
  expect_true("app: NSAllowsLocalNetworking set, signature verified" %in% res$log,
              info = paste(res$log, collapse = "\n"))

  # Roots that are not signed: stage check runs before stage app then, and
  # the gate is skipped
  build_test_plutil("-remove", "NSAppTransportSecurity", plist)
  build_state_write(b, "sign", list(Signed = "false"))
  res <- check()
  expect_true("app: skipped, the roots are not signed" %in% res$log, info = paste(res$log, collapse = "\n"))
  expect_false(any(grepl("NSAllowsLocalNetworking to true", res$log, fixed = TRUE)))
})

# ---- RAVE.app's launcher logic (Launcher.swift), headless ----

# The processes whose command line has `harness` (the driver's harness
# folder). build_test_scratch() gives the folder with its links resolved
# (/private/var/...), but a program that Foundation's Process starts shows it
# without /private (/var/..., as NSString's standardizingPath has it), so the
# leading /private is left out of the pattern: what remains is in both forms.
build_test_harness_pids <- function(harness) {
  harness <- sub("^/private/", "/", harness)
  pattern <- gsub("([][{}()+*^$|\\\\?.])", "\\\\\\1", harness)
  pids <- suppressWarnings(system2("/usr/bin/pgrep", c("-f", shQuote(pattern)), stdout = TRUE, stderr = FALSE))
  pids <- suppressWarnings(as.integer(pids))
  pids[!is.na(pids)]
}

# Kills each process of build_test_harness_pids(harness) with its process
# group (the launchers RAVE.app's logic starts lead a group of their own, with
# the `sleep` they run), then once more for what a dying loop started
build_test_kill_harness <- function(harness) {
  for (round in 1:2) {
    for (pid in build_test_harness_pids(harness)) {
      system2("/bin/kill", c("-KILL", "--", paste0("-", pid)), stdout = FALSE, stderr = FALSE)
      system2("/bin/kill", c("-KILL", pid), stdout = FALSE, stderr = FALSE)
    }
    Sys.sleep(0.2)
  }
}

# Compiles installer/tests/macos/swift/launcher-driver.swift with RAVE.app's
# Launcher.swift (stage app's swiftc flags: arm64, macOS 14.0, -O) in `tmp`
# (a build_test_scratch() folder), sets up its harness there (the stand-in
# rave as build 2099.01.1's bin/rave, behind a `current` link) and runs it
# with only HOME (tmp/home), TMPDIR, PATH and HARNESS_DIR set. Returns
# list(compile, compile_status, output, status, harness). Every process the
# driver starts has the harness folder on its command line: whatever a
# failed run leaves is killed when the calling test ends.
build_test_run_launcher_driver <- function(tmp, env = parent.frame()) {
  swift <- file.path(build_test_checkout, "installer", "tests", "macos", "swift")
  harness <- file.path(tmp, "harness")
  build <- file.path(harness, "root", "r9.9")
  dir.create(file.path(build, "bin"), recursive = TRUE)
  stopifnot(file.copy(file.path(swift, "stand-in-rave.sh"), file.path(build, "bin", "rave")))
  Sys.chmod(file.path(build, "bin", "rave"), "0755", use_umask = FALSE)
  writeLines(c("BuildId: 2099.01.1", "RMinor: 9.9"), file.path(build, "BUILD"))
  stopifnot(file.symlink("r9.9", file.path(harness, "root", "current")))
  withr::defer(build_test_kill_harness(harness), envir = env)

  exe <- file.path(tmp, "launcher-driver")
  compile <- suppressWarnings(system2("/usr/bin/xcrun", c(
    "--sdk", "macosx", "swiftc", "-O", "-swift-version", "5", "-parse-as-library",
    "-target", "arm64-apple-macos14.0", "-o", shQuote(exe),
    shQuote(file.path(build_test_installer, "app", "Launcher.swift")),
    shQuote(file.path(swift, "launcher-driver.swift"))
  ), stdout = TRUE, stderr = TRUE))
  compile_status <- as.integer(attr(compile, "status") %||% 0L)
  if (!identical(compile_status, 0L)) {
    return(list(compile = compile, compile_status = compile_status, output = character(),
                status = NA_integer_, harness = harness))
  }
  vars <- c(HOME = file.path(tmp, "home"), TMPDIR = file.path(tmp, "tmp"),
            PATH = "/usr/bin:/bin:/usr/sbin:/sbin", HARNESS_DIR = harness)
  output <- suppressWarnings(system2(
    "/usr/bin/env", c("-i", shQuote(paste0(names(vars), "=", vars)), shQuote(exe)),
    stdout = TRUE, stderr = TRUE, timeout = 300
  ))
  list(compile = compile, compile_status = compile_status, output = output,
       status = as.integer(attr(output, "status") %||% 0L), harness = harness)
}

test_that("the driver's cleanup finds a process that shows the harness as /var/..., and ends it with its group", {
  tmp <- build_test_scratch()
  harness <- file.path(tmp, "harness")
  dir.create(harness)
  expect_match(harness, "^/private/")
  shown <- sub("^/private/", "/", harness)
  # A loop that leads a process group of its own (bash job control), with
  # the harness as Foundation's Process shows it, as a leaked launcher does
  pid <- suppressWarnings(as.integer(system2("/bin/bash", c(
    "-c", shQuote("set -m; /bin/bash -c 'while :; do sleep 0.1; done' loop \"$0\" >/dev/null 2>&1 & echo $!"),
    shQuote(shown)
  ), stdout = TRUE)))
  withr::defer({
    system2("/bin/kill", c("-KILL", "--", paste0("-", pid)), stdout = FALSE, stderr = FALSE)
    system2("/bin/kill", c("-KILL", pid), stdout = FALSE, stderr = FALSE)
  })
  expect_true(isTRUE(pid > 1L))
  command <- system2("/bin/ps", c("-ww", "-o", "command=", "-p", pid), stdout = TRUE)
  expect_true(grepl(shown, command, fixed = TRUE) && !grepl(harness, command, fixed = TRUE))
  expect_identical(build_test_harness_pids(harness), pid)
  build_test_kill_harness(harness)
  expect_identical(build_test_harness_pids(harness), integer())
  expect_identical(suppressWarnings(system2("/bin/kill", c("-0", pid), stdout = FALSE, stderr = FALSE)), 1L)
})

test_that("Launcher.swift, RAVE.app's launcher logic, passes its headless driver", {
  build_test_swiftc()
  tmp <- build_test_scratch()
  run <- build_test_run_launcher_driver(tmp)
  expect_identical(run$compile_status, 0L, info = paste(run$compile, collapse = "\n"))
  shown <- paste(run$output, collapse = "\n")
  expect_identical(grep("^FAIL ", run$output, value = TRUE), character(), info = shown)
  expect_identical(run$status, 0L, info = shown)
  summary <- grep("^[0-9]+ checks, [0-9]+ failures$", run$output, value = TRUE)
  expect_length(summary, 1L)
  expect_match(summary, "^[1-9][0-9]* checks, 0 failures$", info = shown)
  # It leaves nothing running
  deadline <- Sys.time() + 5
  while (length(build_test_harness_pids(run$harness)) && Sys.time() < deadline) {
    Sys.sleep(0.2)
  }
  expect_identical(build_test_harness_pids(run$harness), integer())
})

test_that("the app stage builds RAVE.app with our keys and helper, signed ad hoc, and replaces an earlier one", {
  build_test_swiftc()
  r <- build_test_installed_r()
  tmp <- build_test_scratch()
  b <- file.path(tmp, "b")
  dir.create(file.path(b, "state"), recursive = TRUE)
  build_state_write(b, "r", list(RVersion = r$version, RMinor = r$minor, FrameworkDir = r$minor,
                                 MinMacOS = "14.0", RPkg = "cran/R-test-arm64.pkg"))
  stale <- file.path(b, "roots", "app", "RAVE.app", "Contents", "stale.txt")
  dir.create(dirname(stale), recursive = TRUE)
  writeLines("from an earlier build", stale)

  res <- run_build(tmp, c("--stages", "app", "--build-dir", b, "--build-id", "2026.12.5"))
  log <- readLines(file.path(b, "logs", "app.log"))
  expect_identical(res$status, 0L, info = paste(c(res$stderr, log), collapse = "\n"))
  app <- file.path(b, "roots", "app", "RAVE.app")
  plist <- file.path(app, "Contents", "Info.plist")
  expected <- c(CFBundleIdentifier = "org.rave-ieeg.RAVE", CFBundleName = "RAVE", CFBundleDisplayName = "RAVE",
                CFBundleShortVersionString = "2026.12.5", CFBundleVersion = "2026.12.5",
                LSMinimumSystemVersion = "14.0", CFBundleExecutable = "RAVE", CFBundlePackageType = "APPL",
                NSPrincipalClass = "NSApplication", NSHighResolutionCapable = "true")
  for (key in names(expected)) {
    expect_identical(build_test_plist_value(plist, key), expected[[key]], info = key)
  }
  helper <- file.path(app, "Contents", "Resources", "rave-app.sh")
  expect_identical(unname(tools::md5sum(helper)),
                   unname(tools::md5sum(file.path(build_test_installer, "app", "rave-app.sh"))))
  expect_identical(format(file.info(helper)$mode), "755")
  expect_true(file.exists(file.path(app, "Contents", "MacOS", "RAVE")))
  # RAVE's logo is the icon, named by CFBundleIconFile; no CFBundleIconName
  # (which would pick an icon in Assets.car) and no other icon file
  icon <- file.path(app, "Contents", "Resources", "RAVE.icns")
  expect_identical(unname(tools::md5sum(icon)),
                   unname(tools::md5sum(file.path(build_test_checkout, "installer", "rave-logo.icns"))))
  expect_identical(build_test_plist_value(plist, "CFBundleIconFile"), "RAVE")
  expect_false(is.null(attr(build_test_plist_value(plist, "CFBundleIconName"), "status")))
  expect_false(file.exists(file.path(app, "Contents", "Resources", "Assets.car")))
  expect_false(file.exists(file.path(app, "Contents", "Resources", "applet.icns")))
  expect_false(file.exists(stale))
  expect_identical(list.files(file.path(b, "roots", "app"), all.files = TRUE, no.. = TRUE), "RAVE.app")
  status <- system2("/usr/bin/codesign", c("--verify", "--strict", shQuote(app)), stdout = FALSE, stderr = FALSE)
  expect_identical(as.integer(status), 0L)
})

# A stand-in for CRAN's R pkg, laid out like the real one: four components
# (the framework with a postflight script; Tcl/Tk and Texinfo under
# /opt/R/arm64) and a Distribution in CRAN's shape. Not signed.
build_test_fake_cran_pkg <- function(tmp, dest, r_minor) {
  work <- file.path(tmp, "fake cran")
  packages <- file.path(work, "packages")
  dir.create(packages, recursive = TRUE)
  component <- function(file, id, location, path, postflight = FALSE) {
    root <- file.path(work, "roots", file)
    dir.create(dirname(file.path(root, path)), recursive = TRUE)
    writeLines(file, file.path(root, path))
    args <- c("--root", shQuote(root), "--identifier", id, "--version", "1", "--install-location", location)
    if (postflight) {
      scripts <- file.path(work, "scripts", file)
      dir.create(scripts, recursive = TRUE)
      writeLines(c("#!/bin/sh", "exit 0"), file.path(scripts, "postflight"))
      Sys.chmod(file.path(scripts, "postflight"), "0755", use_umask = FALSE)
      args <- c(args, "--scripts", shQuote(scripts))
    }
    status <- system2("/usr/bin/pkgbuild", c(args, shQuote(file.path(packages, file))), stdout = FALSE, stderr = FALSE)
    stopifnot(identical(as.integer(status), 0L))
  }
  component("R-fw.pkg", "org.R-project.R.fw.pkg", "/Library/Frameworks",
            sprintf("R.framework/Versions/%s/Resources/README", r_minor), postflight = TRUE)
  component("R-app.pkg", "org.R-project.R.GUI.pkg", "/Applications", "R.app/Contents/README")
  component("tcltk.pkg", "org.r-project.arm64.tcltk", "/", "opt/R/arm64/lib/libtcl8.6.a")
  component("texinfo.pkg", "org.r-project.arm64.texinfo", "/", "opt/R/arm64/bin/makeinfo")
  dist <- file.path(work, "Distribution")
  writeLines(grep("welcome.rtf|license.rtf|background", build_test_cran_distribution, value = TRUE, invert = TRUE),
             dist)
  dir.create(dirname(dest), recursive = TRUE, showWarnings = FALSE)
  status <- system2("/usr/bin/productbuild", c("--distribution", shQuote(dist), "--package-path", shQuote(packages),
                                               shQuote(dest)), stdout = FALSE, stderr = FALSE)
  stopifnot(identical(as.integer(status), 0L))
  dest
}

# A stand-in for mac.r-project.org's gfortran pkg: one component under
# /opt/gfortran, wrapped by productbuild --package, which writes the
# Distribution in the shape the real one has (a "default" line around the
# component's line). Not signed.
build_test_fake_gfortran_pkg <- function(tmp, dest) {
  work <- file.path(tmp, "fake gfortran")
  root <- file.path(work, "root")
  dir.create(file.path(root, "opt", "gfortran", "bin"), recursive = TRUE)
  writeLines("gfortran", file.path(root, "opt", "gfortran", "bin", "gfortran"))
  component <- file.path(work, "gfortran.pkg")
  status <- system2("/usr/bin/pkgbuild", c("--root", shQuote(root), "--identifier", "org.r-project.universal.gfortran",
                                           "--version", "14.2.0.2", "--install-location", "/", shQuote(component)),
                    stdout = FALSE, stderr = FALSE)
  stopifnot(identical(as.integer(status), 0L))
  dir.create(dirname(dest), recursive = TRUE, showWarnings = FALSE)
  status <- system2("/usr/bin/productbuild", c("--package", shQuote(component), shQuote(dest)),
                    stdout = FALSE, stderr = FALSE)
  stopifnot(identical(as.integer(status), 0L))
  dest
}

# A build folder ready for the pkg stage of build 2026.12.5: the state the
# earlier stages record, small roots (each with a file that carries an
# extended attribute, and a .DS_Store in the shared root), and a stand-in
# for CRAN's R pkg. With `gfortran`, stage buildtools kept a stand-in for
# gfortran's pkg.
build_test_pkg_build <- function(tmp, b, r, gfortran = FALSE) {
  dir.create(file.path(b, "state"), recursive = TRUE)
  build_test_info_state(b, r)
  build_state_write(b, "r", list(RVersion = r$version, RMinor = r$minor, FrameworkDir = r$minor,
                                 MinMacOS = "14.0", RPkg = "cran/R-test-arm64.pkg"))
  gfortran_facts <- if (gfortran) {
    build_test_fake_gfortran_pkg(tmp, file.path(b, "downloads", "tools", "gfortran-14.2-universal.pkg"))
    list(Gfortran = "gfortran-14.2-universal.pkg", GfortranFile = "downloads/tools/gfortran-14.2-universal.pkg",
         GfortranSigner = "Developer ID Installer: Test (TEST)")
  } else {
    list(Gfortran = "none", GfortranFile = "none", GfortranSigner = "none")
  }
  build_state_write(b, "buildtools", c(list(BuildtoolsRepo = "darwin23/arm64",
                                            BuildtoolsLibraries = c("hdf5-1.14.5", "szip-2.1.1")), gfortran_facts))
  build_state_write(b, "python", list(PythonVersion = "3.11.18", MiniforgeVersion = "26.9.4-2",
                                      MiniforgeSHA256 = strrep("a", 64)))
  build_state_write(b, "nodejs", list(NodeVersion = "26.15.0", NodeSHA256 = strrep("b", 64),
                                      NodeSigner = "Developer ID Application: Node.js Foundation (HX7739G8FX)"))
  build_state_write(b, "caddy", list(CaddyVersion = "2.11.9", CaddySHA256 = strrep("c", 64),
                                     CaddySigner = "Developer ID Application: Matthew Holt (9W2VGMYB65)"))
  roots <- file.path(b, "roots")
  # Stages python, nodejs and caddy: conda with RAVE's environment and its
  # LOCK, Node.js with its LICENSE, and Caddy with its LICENSE
  conda <- file.path(roots, "conda")
  environment <- file.path(conda, "envs", "rave-rpymat-conda-env")
  for (f in c(file.path(conda, "condabin", "conda"), file.path(environment, "bin", "python3.11"),
              file.path(roots, "nodejs", "bin", "node"), file.path(roots, "caddy", "caddy"))) {
    dir.create(dirname(f), recursive = TRUE, showWarnings = FALSE)
    writeLines(c("#!/bin/sh", "exit 0"), f)
    Sys.chmod(f, "0755", use_umask = FALSE)
  }
  file.symlink("python3.11", file.path(environment, "bin", "python"))
  .write_dcf(data.frame(Environment = c("base", "rave-rpymat-conda-env"), Package = c("conda", "numpy"),
                        Version = c("26.9.4", "2.3.5"), Repository = c("conda-forge", "PyPI"),
                        License = c("BSD-3-Clause", "BSD-3-Clause & <0BSD>"), stringsAsFactors = FALSE),
             file.path(conda, "LOCK"))
  writeLines(c("Node.js is licensed for use as follows:", "<MIT & more>"), file.path(roots, "nodejs", "LICENSE"))
  writeLines(c("Apache License", "Version 2.0 <January 2004>"), file.path(roots, "caddy", "LICENSE"))
  build <- file.path(roots, "build")
  state <- build_state_read(b)
  write_build(file.path(build, "BUILD"), list(
    BuildId = "2026.12.5", Date = "2026-12-12", RVersion = r$version, RMinor = r$minor, FrameworkDir = r$minor,
    Arch = "arm64", MinMacOS = "14.0", RavemanagerCommit = state[["RavemanagerCommit"]],
    PipelinesCommit = state[["PipelinesCommit"]], GistsCommit = state[["GistsCommit"]],
    PandocVersion = state[["PandocVersion"]], PythonVersion = "3.11.9", MiniforgeVersion = "26.9.4-1",
    NodeVersion = "24.11.1", Templates = state[["Templates"]]
  ))
  write_installer_profile(file.path(build, "profile.dcf"))
  dir.create(file.path(build, "bin"))
  file.copy(file.path(build_test_installer, "payload", "bin", "rave"), file.path(build, "bin", "rave"))
  file.copy(file.path(build_test_installer, "payload", "uninstall.sh"), file.path(build, "uninstall.sh"))
  Sys.chmod(file.path(build, c("bin/rave", "uninstall.sh")), "0755", use_umask = FALSE)
  dir.create(file.path(build, "library", "praise"), recursive = TRUE)
  writeLines(c("Package: praise", "Version: 1.0.0", "License: MIT + file LICENSE", "Repository: CRAN"),
             file.path(build, "library", "praise", "DESCRIPTION"))
  dir.create(file.path(build, "library", "_cache"))
  dir.create(file.path(build, "share"))
  writeLines("zip", file.path(build, "share", "rave-gists.zip"))
  files <- c(file.path(roots, "shared", "R", "threeBrain", "N27", "surf", "lh.pial"),
             file.path(roots, "shared", "R", "raveio", "rave-pipelines", "settings.yaml"),
             file.path(roots, "pandoc", "pandoc"),
             file.path(roots, "app", "RAVE.app", "Contents", "Info.plist"),
             file.path(roots, "app", "RAVE.app", "Contents", "Resources", "rave-app.sh"),
             file.path(roots, "buildtools", "lib", "libhdf5.a"),
             file.path(roots, "buildtools", "include", "hdf5.h"))
  for (f in files) {
    dir.create(dirname(f), recursive = TRUE, showWarnings = FALSE)
    writeLines(basename(f), f)
  }
  Sys.chmod(file.path(roots, "pandoc", "pandoc"), "0755", use_umask = FALSE)
  writeLines("finder", file.path(roots, "shared", "R", ".DS_Store"))
  for (f in c(file.path(build, "BUILD"), files)) {
    system2("/usr/bin/xattr", c("-w", "com.rave.test", "yes", shQuote(f)))
  }
  build_test_fake_cran_pkg(tmp, file.path(b, "cran", "R-test-arm64.pkg"), r$minor)
}

build_test_lsbom <- function(bom, format = NULL) {
  system2("/usr/bin/lsbom", c(if (is.null(format)) "-s" else c("-p", format), shQuote(bom)), stdout = TRUE)
}

test_that("the pkg stage wraps the roots and CRAN's components into one unsigned product, laid out as designed", {
  r <- build_test_installed_r()
  tmp <- build_test_scratch()
  b <- file.path(tmp, "b")
  build_test_pkg_build(tmp, b, r)
  minor <- r$minor

  res <- run_build(tmp, c("--stages", "pkg", "--build-dir", b, "--build-id", "2026.12.5", "--no-sign"))
  log <- readLines(file.path(b, "logs", "pkg.log"))
  expect_identical(res$status, 0L, info = paste(c(res$stderr, log), collapse = "\n"))
  name <- sprintf("RAVE-2026.12.5-R%s-arm64.pkg", minor)
  product <- file.path(b, "out", name)
  expect_identical(list.files(file.path(b, "out"), all.files = TRUE, no.. = TRUE), name)
  state <- build_state_read(b)
  expect_identical(state[["Pkg"]], file.path("out", name))
  expect_identical(state[["PkgSigned"]], "false")
  expect_identical(state[["PkgSHA256"]], file_sha256(product))
  expect_identical(state[["PkgBytes"]], format(file.size(product), scientific = FALSE))
  signature <- suppressWarnings(system2("/usr/sbin/pkgutil", c("--check-signature", shQuote(product)),
                                        stdout = TRUE, stderr = TRUE))
  expect_true(any(grepl("no signature", signature, fixed = TRUE)), info = paste(signature, collapse = "\n"))
  # The work folder went with the stage's temporary folder
  expect_identical(list.files(file.path(tmp, "tmp"), pattern = "^rave-build"), character())

  x <- file.path(tmp, "expanded")
  expect_identical(system2("/usr/sbin/pkgutil", c("--expand", shQuote(product), shQuote(x))), 0L)
  ours <- c("rave-shared-data.pkg", "rave-pandoc.pkg", "rave-python.pkg", "rave-nodejs.pkg", "rave-caddy.pkg",
            sprintf("rave-r%s.pkg", minor), "rave-app.pkg", "rave-buildtools.pkg")
  expect_setequal(list.files(x, pattern = "[.]pkg$"), c(ours, "R-fw.pkg", "R-app.pkg", "tcltk.pkg", "texinfo.pkg"))

  # RAVE's components: ids, version, locations; owned by root:admin; no
  # AppleDouble entries or .DS_Store; the Payload holds what the Bom lists
  expected <- list(
    c("org.rave-ieeg.rave.shared-data", "/Applications/rave/UserPreferences/shared/data", "true"),
    c("org.rave-ieeg.rave.pandoc", "/Applications/rave/ExternBin/pandoc", "true"),
    c("org.rave-ieeg.rave.python", "/Applications/rave/ExternBin/conda", "true"),
    c("org.rave-ieeg.rave.nodejs", "/Applications/rave/ExternBin/nodejs", "true"),
    c("org.rave-ieeg.rave.caddy", "/Applications/rave/ExternBin/caddy", "true"),
    c(paste0("org.rave-ieeg.rave.r", minor), paste0("/Applications/rave/r", minor), "true"),
    c("org.rave-ieeg.rave.app", "/Applications/RAVE.app", "true"),
    c("org.rave-ieeg.rave.buildtools", "/opt/R/arm64", "false")
  )
  names(expected) <- ours
  attr_of <- function(tag, a) sub(sprintf('^.* %s="([^"]*)".*$', a), "\\1", tag)
  paths <- list()
  for (file in ours) {
    info <- paste(readLines(file.path(x, file, "PackageInfo")), collapse = "\n")
    tag <- regmatches(info, regexpr("<pkg-info[^>]*>", info))
    got <- c(attr_of(tag, "identifier"), attr_of(tag, "install-location"), attr_of(tag, "overwrite-permissions"))
    expect_identical(got, expected[[file]], info = file)
    expect_identical(attr_of(tag, "version"), "2026.12.5", info = file)
    expect_identical(attr_of(tag, "auth"), "root", info = file)
    expect_identical(attr_of(tag, "relocatable"), "false", info = file)
    bom <- build_test_lsbom(file.path(x, file, "Bom"), "fug")
    p <- sub("\t.*$", "", bom)
    paths[[file]] <- p
    expect_true(all(endsWith(bom, "\t0\t80")), info = file)
    expect_false(any(grepl("(^|/)[.]_|(^|/)[.]DS_Store$", p)), info = file)
    expect_match(info, sprintf('numberOfFiles="%d"', length(bom)), fixed = TRUE, info = file)
    payload <- system(sprintf("/usr/bin/gzip -dc < %s | /usr/bin/cpio -it 2>/dev/null",
                              shQuote(file.path(x, file, "Payload"))), intern = TRUE)
    expect_setequal(payload, p)
  }
  build_file <- sprintf("rave-r%s.pkg", minor)
  expect_true(all(c("./BUILD", "./profile.dcf", "./bin/rave", "./uninstall.sh", "./share/rave-gists.zip",
                    "./library/ravemanager/DESCRIPTION", "./library/praise/DESCRIPTION") %in% paths[[build_file]]))
  expect_true("./R/threeBrain/N27/surf/lh.pial" %in% paths[["rave-shared-data.pkg"]])
  expect_true("./pandoc" %in% paths[["rave-pandoc.pkg"]])
  expect_true(all(c("./Contents/Info.plist", "./Contents/Resources/rave-app.sh") %in% paths[["rave-app.pkg"]]))
  expect_true("./lib/libhdf5.a" %in% paths[["rave-buildtools.pkg"]])
  expect_true(all(c("./LOCK", "./condabin/conda", "./envs/rave-rpymat-conda-env/bin/python3.11",
                    "./envs/rave-rpymat-conda-env/bin/python") %in% paths[["rave-python.pkg"]]))
  expect_true(all(c("./bin/node", "./LICENSE") %in% paths[["rave-nodejs.pkg"]]))
  expect_true(all(c("./caddy", "./LICENSE") %in% paths[["rave-caddy.pkg"]]))

  # Scripts: the build's preinstall and postinstall, the app's preinstall,
  # and Python's, Node.js's and Caddy's preinstall and postinstall, as they
  # are in installer/macos/scripts
  for (s in c("preinstall", "postinstall")) {
    expect_identical(unname(tools::md5sum(file.path(x, build_file, "Scripts", s))),
                     unname(tools::md5sum(file.path(build_test_installer, "scripts", "build", s))), info = s)
    for (file in c("rave-python.pkg", "rave-nodejs.pkg", "rave-caddy.pkg")) {
      expect_identical(unname(tools::md5sum(file.path(x, file, "Scripts", s))),
                       unname(tools::md5sum(file.path(build_test_installer, "scripts", "externbin", s))),
                       info = paste(file, s))
    }
  }
  for (file in c("rave-python.pkg", "rave-nodejs.pkg", "rave-caddy.pkg")) {
    expect_identical(sort(list.files(file.path(x, file, "Scripts"), all.files = TRUE, no.. = TRUE)),
                     c("postinstall", "preinstall"), info = file)
    info <- paste(readLines(file.path(x, file, "PackageInfo")), collapse = "\n")
    expect_match(info, '<preinstall file="./preinstall"/>', fixed = TRUE, info = file)
    expect_match(info, '<postinstall file="./postinstall"/>', fixed = TRUE, info = file)
  }
  expect_identical(sort(list.files(file.path(x, build_file, "Scripts"), all.files = TRUE, no.. = TRUE)),
                   c("postinstall", "preinstall"))
  build_info <- paste(readLines(file.path(x, build_file, "PackageInfo")), collapse = "\n")
  expect_match(build_info, '<preinstall file="./preinstall"/>', fixed = TRUE)
  expect_match(build_info, '<postinstall file="./postinstall"/>', fixed = TRUE)
  expect_identical(list.files(file.path(x, "rave-app.pkg", "Scripts"), all.files = TRUE, no.. = TRUE), "preinstall")
  expect_identical(unname(tools::md5sum(file.path(x, "rave-app.pkg", "Scripts", "preinstall"))),
                   unname(tools::md5sum(file.path(build_test_installer, "scripts", "app", "preinstall"))))
  for (file in c("rave-shared-data.pkg", "rave-pandoc.pkg", "rave-buildtools.pkg")) {
    expect_false(file.exists(file.path(x, file, "Scripts")), info = file)
    expect_false(grepl("<scripts>", paste(readLines(file.path(x, file, "PackageInfo")), collapse = ""),
                       fixed = TRUE), info = file)
  }

  # CRAN's components, unchanged
  cx <- file.path(tmp, "cran expanded")
  system2("/usr/sbin/pkgutil", c("--expand", shQuote(file.path(b, "cran", "R-test-arm64.pkg")), shQuote(cx)))
  for (file in c("R-fw.pkg", "R-app.pkg", "tcltk.pkg", "texinfo.pkg")) {
    expect_identical(unname(tools::md5sum(file.path(x, file, c("Bom", "PackageInfo", "Payload")))),
                     unname(tools::md5sum(file.path(cx, file, c("Bom", "PackageInfo", "Payload")))), info = file)
  }
  expect_identical(unname(tools::md5sum(file.path(x, "R-fw.pkg", "Scripts", "postflight"))),
                   unname(tools::md5sum(file.path(cx, "R-fw.pkg", "Scripts", "postflight"))))

  # The Distribution and the screens
  dist <- paste(readLines(file.path(x, "Distribution"), warn = FALSE), collapse = "\n")
  lines <- regmatches(dist, gregexpr('<line choice="[^"]*"', dist))[[1]]
  expect_identical(sub('^<line choice="([^"]*)"$', "\\1", lines), c(
    build_test_cran_ids, "org.rave-ieeg.rave.shared-data", "org.rave-ieeg.rave.pandoc",
    "org.rave-ieeg.rave.python", "org.rave-ieeg.rave.nodejs", "org.rave-ieeg.rave.caddy",
    paste0("org.rave-ieeg.rave.r", minor), "org.rave-ieeg.rave.app", "org.rave-ieeg.rave.buildtools"
  ))
  expect_match(build_test_choice_tag(dist, "org.rave-ieeg.rave.python"), 'title="Python for RAVE (Python 3.11.18)"',
               fixed = TRUE)
  expect_match(build_test_choice_tag(dist, "org.rave-ieeg.rave.nodejs"), 'title="Node.js 26.15.0"', fixed = TRUE)
  expect_match(build_test_choice_tag(dist, "org.rave-ieeg.rave.caddy"), 'title="Caddy 2.11.9"', fixed = TRUE)
  expect_match(build_test_choice_tag(dist, "org.R-project.arm64.R.fw.pkg"), 'enabled="false"', fixed = TRUE)
  expect_match(build_test_choice_tag(dist, "org.r-project.arm64.tcltk.x11"), 'start_selected="false"', fixed = TRUE)
  expect_match(build_test_choice_tag(dist, "org.r-project.arm64.texinfo"), 'start_selected="false"', fixed = TRUE)
  expect_false(grepl("selected", build_test_choice_tag(dist, "org.R-project.arm64.R.GUI.pkg")))
  expect_match(build_test_choice_tag(dist, "org.rave-ieeg.rave.buildtools"), 'start_selected="false"', fixed = TRUE)
  expect_match(dist, 'hostArchitectures="arm64"', fixed = TRUE)
  expect_match(dist, sprintf("<title>RAVE 2026.12.5 (R %s)</title>", r$version), fixed = TRUE)
  expect_setequal(list.files(file.path(x, "Resources")),
                  c("welcome.html", "readme.html", "license.html", "conclusion.html"))
  license <- paste(readLines(file.path(x, "Resources", "license.html")), collapse = "\n")
  expect_match(license, "<tr><td>praise</td><td>1.0.0</td><td>MIT + file LICENSE</td><td>CRAN</td></tr>", fixed = TRUE)
  expect_match(license, "Copyright (c) 2022 Beauchamp Lab", fixed = TRUE)
  expect_match(license, "hdf5-1.14.5, szip-2.1.1", fixed = TRUE)
  expect_match(license, "GNU Fortran is not part of this installer", fixed = TRUE)
  # Python's LOCK, one row per package, escaped; Node.js's and Caddy's
  # LICENSE files
  expect_match(license, paste0("<tr><td>base</td><td>conda</td><td>26.9.4</td><td>BSD-3-Clause</td>",
                               "<td>conda-forge</td></tr>"), fixed = TRUE)
  expect_match(license, paste0("<tr><td>rave-rpymat-conda-env</td><td>numpy</td><td>2.3.5</td>",
                               "<td>BSD-3-Clause &amp; &lt;0BSD&gt;</td><td>PyPI</td></tr>"), fixed = TRUE)
  expect_match(license, "Node.js is licensed for use as follows:\n&lt;MIT &amp; more&gt;", fixed = TRUE)
  expect_match(license, "Apache License\nVersion 2.0 &lt;January 2004&gt;", fixed = TRUE)
  expect_match(license, "Miniforge 26.9.4-2", fixed = TRUE)
  welcome <- paste(readLines(file.path(x, "Resources", "welcome.html")), collapse = "\n")
  expect_match(welcome, "RAVE's 2 R packages", fixed = TRUE)
  expect_match(welcome, "Python 3.11.18", fixed = TRUE)
  expect_match(welcome, "Node.js 26.15.0", fixed = TRUE)
  expect_match(welcome, "Caddy 2.11.9", fixed = TRUE)
  expect_false(grepl("@[A-Z][A-Z0-9_]*@", paste(c(dist, license, welcome), collapse = "\n")))
})

test_that("the pkg stage puts gfortran's component, unchanged, in the libraries' choice", {
  r <- build_test_installed_r()
  tmp <- build_test_scratch()
  b <- file.path(tmp, "b")
  build_test_pkg_build(tmp, b, r, gfortran = TRUE)

  res <- run_build(tmp, c("--stages", "pkg", "--build-dir", b, "--build-id", "2026.12.5", "--no-sign"))
  log <- readLines(file.path(b, "logs", "pkg.log"))
  expect_identical(res$status, 0L, info = paste(c(res$stderr, log), collapse = "\n"))
  product <- file.path(b, "out", sprintf("RAVE-2026.12.5-R%s-arm64.pkg", r$minor))
  x <- file.path(tmp, "expanded")
  expect_identical(system2("/usr/sbin/pkgutil", c("--expand", shQuote(product), shQuote(x))), 0L)
  gx <- file.path(tmp, "gfortran expanded")
  system2("/usr/sbin/pkgutil", c("--expand", shQuote(file.path(b, "downloads", "tools", "gfortran-14.2-universal.pkg")),
                                 shQuote(gx)))
  expect_identical(unname(tools::md5sum(file.path(x, "gfortran.pkg", c("Bom", "PackageInfo", "Payload")))),
                   unname(tools::md5sum(file.path(gx, "gfortran.pkg", c("Bom", "PackageInfo", "Payload")))))

  dist <- paste(readLines(file.path(x, "Distribution"), warn = FALSE), collapse = "\n")
  lines <- regmatches(dist, gregexpr('<line choice="[^"]*"', dist))[[1]]
  expect_identical(sub('^<line choice="([^"]*)"$', "\\1", lines), c(
    build_test_cran_ids, "org.rave-ieeg.rave.shared-data", "org.rave-ieeg.rave.pandoc",
    "org.rave-ieeg.rave.python", "org.rave-ieeg.rave.nodejs", "org.rave-ieeg.rave.caddy",
    paste0("org.rave-ieeg.rave.r", r$minor), "org.rave-ieeg.rave.app", "org.rave-ieeg.rave.buildtools"
  ))
  choice <- regmatches(dist, regexpr('(?s)<choice id="org.rave-ieeg.rave.buildtools".*?</choice>', dist, perl = TRUE))
  expect_match(choice, '<pkg-ref id="org.r-project.universal.gfortran"/>', fixed = TRUE)
  expect_match(choice, 'start_selected="false"', fixed = TRUE)
  expect_match(choice, "GNU Fortran, from mac.r-project.org", fixed = TRUE)
  # productbuild fills in each pkg-ref's version and size, and adds pkg-refs
  # of its own at the end
  expect_match(dist, '<pkg-ref id="org.r-project.universal.gfortran" version="14.2.0.2"[^>]*>#gfortran.pkg</pkg-ref>')
  expect_false(grepl('choice id="default"', dist, fixed = TRUE))
  license <- paste(readLines(file.path(x, "Resources", "license.html")), collapse = "\n")
  expect_match(license, "<code>gfortran-14.2-universal.pkg</code>, unchanged", fixed = TRUE)
  expect_false(grepl("GNU Fortran is not part of this installer", license, fixed = TRUE))
})

test_that("the pkg stage refuses roots from another build id or an older payload, and signing without an identity", {
  r <- build_test_installed_r()
  tmp <- build_test_scratch()
  b <- file.path(tmp, "b")
  build_test_pkg_build(tmp, b, r)
  ends_with <- function(res) paste(res$stderr, collapse = "\n")

  res <- run_build(tmp, c("--stages", "pkg", "--build-dir", b, "--build-id", "2026.12.6", "--no-sign"))
  expect_identical(res$status, 1L)
  expect_match(ends_with(res), "roots/build/BUILD is build 2026.12.5, but this run is build 2026.12.6: run stage info again.",
               fixed = TRUE)

  res <- run_build(tmp, c("--stages", "pkg", "--build-dir", b, "--build-id", "2026.12.5"))
  expect_identical(res$status, 1L)
  expect_match(ends_with(res), "Set RAVE_SIGN_INSTALLER to the Developer ID Installer identity, or build with --no-sign.",
               fixed = TRUE)

  # Python, Node.js and Caddy ship in every pkg (optional to install, not to
  # build)
  for (item in list(c("conda/condabin/conda", "roots/conda has no conda: run stage python first."),
                    c("conda/LOCK", "roots/conda has no LOCK: run stage python first."),
                    c("nodejs/bin/node", "roots/nodejs has no node: run stage nodejs first."),
                    c("caddy/caddy", "roots/caddy has no caddy: run stage caddy first."))) {
    path <- file.path(b, "roots", item[[1]])
    expect_true(file.rename(path, paste0(path, ".away")))
    res <- run_build(tmp, c("--stages", "pkg", "--build-dir", b, "--build-id", "2026.12.5", "--no-sign"))
    expect_identical(res$status, 1L, info = item[[1]])
    expect_match(ends_with(res), item[[2]], fixed = TRUE, info = item[[1]])
    expect_true(file.rename(paste0(path, ".away"), path))
  }

  cat("# changed\n", file = file.path(b, "roots", "build", "bin", "rave"), append = TRUE)
  res <- run_build(tmp, c("--stages", "pkg", "--build-dir", b, "--build-id", "2026.12.5", "--no-sign"))
  expect_identical(res$status, 1L)
  expect_match(ends_with(res), "roots/build/bin/rave differs from installer/macos/payload/bin/rave: run stage info again.",
               fixed = TRUE)
  expect_identical(list.files(file.path(b, "out")), character())
})

test_that("the pkg stage stops when an install script of a component is missing, and names it", {
  # CI builds from a git checkout. One lacked scripts/build/ (a .gitignore
  # line hid it), and its pkg went out without the build component's
  # scripts: every install of it was broken (run 49161971127).
  r <- build_test_installed_r()
  tmp <- build_test_scratch()
  b <- file.path(tmp, "b")
  build_test_pkg_build(tmp, b, r)
  # A copy of installer/macos, in a checkout of its own (with the LICENSE.md
  # the License screen shows), outside the build folder
  dir.create(file.path(tmp, "checkout", "installer"), recursive = TRUE)
  expect_true(file.copy(build_test_installer, file.path(tmp, "checkout", "installer"), recursive = TRUE))
  expect_true(file.copy(file.path(build_test_checkout, "LICENSE.md"), file.path(tmp, "checkout")))
  copy <- file.path(tmp, "checkout", "installer", basename(build_test_installer))
  expect_true(file.exists(file.path(copy, "build.sh")))

  components <- c("build/postinstall" = sprintf("rave-r%s.pkg", r$minor),
                  "build/preinstall" = sprintf("rave-r%s.pkg", r$minor),
                  "app/preinstall" = "rave-app.pkg",
                  "externbin/preinstall" = "rave-python.pkg",
                  "externbin/postinstall" = "rave-python.pkg")
  for (script in names(components)) {
    path <- file.path(copy, "scripts", script)
    expect_true(file.rename(path, paste0(path, ".away")))
    res <- run_build(tmp, c("--stages", "pkg", "--build-dir", b, "--build-id", "2026.12.5", "--no-sign"),
                     script = file.path(copy, "build.sh"))
    expect_identical(res$status, 1L, info = script)
    expect_match(paste(res$stderr, collapse = "\n"),
                 sprintf("Cannot make %s: %s is missing.", components[[script]], path), fixed = TRUE,
                 info = script)
    expect_identical(list.files(file.path(b, "out")), character(), info = script)
    expect_true(file.rename(paste0(path, ".away"), path))
  }
})

# ---- The sign and notarize stages -------------------------------------------------------
#
# Offline: stage sign signs ad hoc (RAVE_SIGN_APP=-, with the hardened runtime
# and no timestamp), and stage notarize talks to stand-ins for xcrun and spctl
# (RAVE_BUILD_XCRUN, RAVE_BUILD_SPCTL). Nothing asks Apple for a timestamp or a
# notarization.

build_test_codesign_text <- local({
  developer_id <- c(
    "Executable=/x/pandoc", "Identifier=pandoc", "Format=Mach-O thin (arm64)",
    "CodeDirectory v=20500 size=1461042 flags=0x10000(runtime) hashes=45652+2 location=embedded",
    "Signature size=8981", "Authority=Developer ID Application: Jane Doe (ABCDE12345)",
    "Authority=Developer ID Certification Authority", "Authority=Apple Root CA",
    "Timestamp=May 29, 2025 at 3:07:50 AM", "TeamIdentifier=ABCDE12345"
  )
  list(
    linker = c(
      "Executable=/x/tool", "Identifier=tool", "Format=Mach-O thin (arm64)",
      "CodeDirectory v=20400 size=253 flags=0x20002(adhoc,linker-signed) hashes=5+0 location=embedded",
      "Signature=adhoc", "Info.plist=not bound", "TeamIdentifier=not set", "Sealed Resources=none",
      "Internal requirements=none"
    ),
    adhoc_runtime = c(
      "Executable=/x/tool", "Identifier=tool-5555", "Format=Mach-O thin (arm64)",
      "CodeDirectory v=20500 size=271 flags=0x10002(adhoc,runtime) hashes=2+2 location=embedded",
      "Signature=adhoc", "TeamIdentifier=not set", "Runtime Version=27.0.0"
    ),
    developer_id = developer_id,
    unstamped = sub("^Timestamp=", "Signed Time=", developer_id),
    no_runtime = sub("flags=0x10000[(]runtime[)]", "flags=0x0(none)", developer_id),
    apple_development = sub("Developer ID Application: ", "Apple Development: ", developer_id, fixed = TRUE),
    unsigned = "/x/plain: code object is not signed at all"
  )
})

test_that("codesign's details tell a signature that Apple notarizes from the linker's", {
  d <- lapply(build_test_codesign_text, codesign_details)
  expect_true(d$linker$signed)
  expect_identical(d$linker$flags, c("adhoc", "linker-signed"))
  expect_identical(d$linker$authority, "")
  expect_false(d$linker$timestamp)
  expect_identical(d$developer_id$flags, "runtime")
  expect_identical(d$developer_id$authority, "Developer ID Application: Jane Doe (ABCDE12345)")
  expect_true(d$developer_id$timestamp)
  expect_identical(d$developer_id$format, "Mach-O thin (arm64)")
  expect_false(d$unstamped$timestamp)
  expect_identical(d$no_runtime$flags, "none")
  expect_false(d$unsigned$signed)
  expect_identical(d$unsigned$flags, character())

  id <- "Developer ID Application: Jane Doe (ABCDE12345)"
  expect_true(signature_ready(d$developer_id, id))
  for (name in c("linker", "adhoc_runtime", "unstamped", "no_runtime", "apple_development", "unsigned")) {
    expect_false(signature_ready(d[[name]], id), info = name)
  }
  # Ad hoc (tests): our own ad hoc signature, or one Apple would notarize
  expect_true(signature_ready(d$adhoc_runtime, "-"))
  expect_true(signature_ready(d$developer_id, "-"))
  for (name in c("linker", "unstamped", "no_runtime", "apple_development", "unsigned")) {
    expect_false(signature_ready(d[[name]], "-"), info = name)
  }
})

test_that("codesign signs with a timestamp and the identity's keychain, or ad hoc without either", {
  expect_identical(codesign_sign_args("-", keychain = "/k/login.keychain-db"),
                   c("--force", "--sign", "'-'", "--options", "runtime", "--timestamp=none"))
  id <- "Developer ID Application: Jane Doe (ABCDE12345)"
  expect_identical(codesign_sign_args(id, "/k/my keys.keychain-db"),
                   c("--force", "--sign", shQuote(id), "--options", "runtime", "--timestamp",
                     "--keychain", shQuote("/k/my keys.keychain-db")))
  expect_identical(codesign_sign_args(id), c("--force", "--sign", shQuote(id), "--options", "runtime", "--timestamp"))
})

test_that("bundles and debug-symbol folders are found by their names, in any case", {
  tmp <- build_test_scratch()
  for (d in c("a/libs/x.so.dSYM/Contents/Resources/DWARF", "a/libs/Y.SO.DSYM", "b/Foo.app/Contents/MacOS",
              "b/lib/Bar.framework", "b/plain.dir")) {
    dir.create(file.path(tmp, d), recursive = TRUE)
  }
  dirs <- file.path(tmp, c("a", "b", "missing"))
  expect_identical(debug_symbol_folders(dirs), file.path(tmp, c("a/libs/Y.SO.DSYM", "a/libs/x.so.dSYM")))
  expect_identical(code_bundles(dirs), file.path(tmp, c("b/Foo.app", "b/lib/Bar.framework")))
  expect_identical(code_bundles(file.path(tmp, "missing")), character())
})

# Compiles a tiny program, library, bundle (as a Python extension module is)
# or object file with cc (the linker signs all but object files ad hoc), from
# `source` when given; skips the test when this Mac has no developer tools
# (asking for /usr/bin/cc would then offer to install them)
build_test_cc <- function(dest, kind = c("program", "library", "object", "bundle"), source = NULL) {
  kind <- match.arg(kind)
  dev <- suppressWarnings(system2("/usr/bin/xcode-select", "-p", stdout = FALSE, stderr = FALSE))
  if (!identical(as.integer(dev), 0L)) {
    skip("no developer tools (xcode-select -p) to compile test programs")
  }
  dir.create(dirname(dest), recursive = TRUE, showWarnings = FALSE)
  src <- tempfile("cc-", tmpdir = dirname(dest), fileext = ".c")
  if (is.null(source)) {
    source <- if (kind == "program") "int main(void) { return 0; }" else "int rave_test_f(void) { return 1; }"
  }
  writeLines(source, src)
  flag <- switch(kind, library = "-dynamiclib", object = "-c", bundle = "-bundle")
  status <- suppressWarnings(system2("/usr/bin/cc", c(flag, "-o", shQuote(dest), shQuote(src)),
                                     stdout = FALSE, stderr = FALSE))
  unlink(src)
  if (!identical(as.integer(status), 0L) || !file.exists(dest)) {
    skip("cc cannot compile test programs here")
  }
  dest
}

build_test_codesign_details <- function(path) {
  codesign_details(suppressWarnings(system2("/usr/bin/codesign", c("-dvvv", shQuote(path)),
                                            stdout = TRUE, stderr = TRUE)))
}

build_test_codesign_verify <- function(path) {
  identical(as.integer(system2("/usr/bin/codesign", c("--verify", "--strict", shQuote(path)),
                               stdout = FALSE, stderr = FALSE)), 0L)
}

# A build folder for stages app and sign: the library holds a package with a
# library, a program and a debug-symbol folder, and LOCK lists it; buildtools
# holds a program; pandoc a program already signed ad hoc with the hardened
# runtime, as stage sign signs for identity "-"
build_test_sign_build <- function(b, r) {
  dir.create(file.path(b, "state"), recursive = TRUE)
  build_state_write(b, "r", list(RVersion = r$version, RMinor = r$minor, FrameworkDir = r$minor,
                                 MinMacOS = "14.0", RPkg = "cran/R-test-arm64.pkg"))
  roots <- file.path(b, "roots")
  lib <- file.path(roots, "build", "library")
  pkg <- file.path(lib, "rtestpkg")
  dwarf <- file.path(pkg, "libs", "rtestpkg.so.dSYM", "Contents", "Resources", "DWARF")
  dir.create(dwarf, recursive = TRUE)
  dir.create(file.path(pkg, "bin"))
  writeLines(c("Package: rtestpkg", "Version: 1.0.0", "Repository: CRAN"), file.path(pkg, "DESCRIPTION"))
  build_test_cc(file.path(pkg, "libs", "rtestpkg.so"), "library")
  file.copy(file.path(pkg, "libs", "rtestpkg.so"), file.path(dwarf, "rtestpkg.so"))
  build_test_cc(file.path(pkg, "bin", "helper"), "program")
  write_lock(file.path(roots, "build", "LOCK"), library_lock(lib))
  dir.create(file.path(roots, "buildtools", "bin"), recursive = TRUE)
  build_test_cc(file.path(roots, "buildtools", "bin", "h5ls"), "program")
  dir.create(file.path(roots, "pandoc"))
  build_test_cc(file.path(roots, "pandoc", "pandoc"), "program")
  status <- system2("/usr/bin/codesign", c("--force", "--sign", "-", "--options", "runtime", "--timestamp=none",
                                           shQuote(file.path(roots, "pandoc", "pandoc"))), stdout = FALSE, stderr = FALSE)
  stopifnot(identical(as.integer(status), 0L))
  dir.create(file.path(roots, "shared", "R"), recursive = TRUE)
  writeLines("shared", file.path(roots, "shared", "R", "note.txt"))
  list(lib = lib, pkg = pkg, dsym = dirname(dirname(dirname(dwarf))),
       so = file.path(pkg, "libs", "rtestpkg.so"), helper = file.path(pkg, "bin", "helper"),
       h5ls = file.path(roots, "buildtools", "bin", "h5ls"), pandoc = file.path(roots, "pandoc", "pandoc"),
       app = file.path(roots, "app", "RAVE.app"))
}

build_test_signed_by_stage <- function(path) {
  d <- build_test_codesign_details(path)
  all(c("adhoc", "runtime") %in% d$flags) && !("linker-signed" %in% d$flags) && build_test_codesign_verify(path)
}

test_that("the sign stage signs every Mach-O file and RAVE.app, drops debug symbols, and rewrites LOCK", {
  # Stage app compiles RAVE.app
  build_test_swiftc()
  r <- build_test_installed_r()
  tmp <- build_test_scratch()
  b <- file.path(tmp, "b")
  f <- build_test_sign_build(b, r)
  lock_before <- read.dcf(file.path(b, "roots", "build", "LOCK"))
  pandoc_md5 <- unname(tools::md5sum(f$pandoc))

  res <- run_build(tmp, c("--stages", "app,sign", "--build-dir", b, "--build-id", "2026.12.5"),
                   env = c(RAVE_SIGN_APP = "-"))
  log <- readLines(file.path(b, "logs", "sign.log"))
  expect_identical(res$status, 0L, info = paste(c(res$stderr, log), collapse = "\n"))
  expect_false(dir.exists(f$dsym))
  for (path in c(f$so, f$helper, f$h5ls, f$app)) {
    expect_true(build_test_signed_by_stage(path), info = path)
  }
  expect_identical(unname(tools::md5sum(f$pandoc)), pandoc_md5)
  # LOCK has the signed package folder's tree hash
  lock <- read.dcf(file.path(b, "roots", "build", "LOCK"))
  expect_identical(unname(lock[1, c("Package", "Version", "Repository")]), c("rtestpkg", "1.0.0", "CRAN"))
  expect_identical(unname(lock[1, "SHA256"]), package_tree_sha256(f$pkg))
  expect_false(identical(lock[1, "SHA256"], lock_before[1, "SHA256"]))
  state <- read.dcf(file.path(b, "state", "sign.dcf"))
  expect_identical(unname(state[1, c("Signed", "SignIdentity", "SignedFiles", "KeptFiles", "RemovedDebugFolders")]),
                   c("true", "-", "4", "1", "1"))
  signed_at <- as.numeric(state[1, "SignedAt"])
  expect_true(abs(signed_at - as.numeric(Sys.time())) < 600)
  expect_true(any(grepl("rtestpkg.so.dSYM", log, fixed = TRUE)))
  expect_true(any(grepl("roots/buildtools/bin/h5ls", log, fixed = TRUE)))

  # Again: nothing is left to sign
  md5 <- tools::md5sum(c(f$so, f$helper, f$h5ls))
  res <- run_build(tmp, c("--stages", "sign", "--build-dir", b, "--build-id", "2026.12.5"),
                   env = c(RAVE_SIGN_APP = "-"))
  expect_identical(res$status, 0L, info = paste(res$stderr, collapse = "\n"))
  expect_identical(tools::md5sum(c(f$so, f$helper, f$h5ls)), md5)
  state <- read.dcf(file.path(b, "state", "sign.dcf"))
  expect_identical(unname(state[1, c("SignedFiles", "KeptFiles", "RemovedDebugFolders")]), c("0", "5", "0"))
})

test_that("the sign stage records --no-sign, needs an identity, and refuses a bundle outside the app", {
  r <- build_test_installed_r()
  tmp <- build_test_scratch()
  b <- file.path(tmp, "b")
  f <- build_test_sign_build(b, r)
  md5 <- tools::md5sum(c(f$so, f$helper, f$h5ls))
  stderr_of <- function(res) paste(res$stderr, collapse = "\n")

  res <- run_build(tmp, c("--stages", "sign", "--build-dir", b, "--build-id", "2026.12.5", "--no-sign"),
                   env = c(RAVE_SIGN_APP = "-"))
  expect_identical(res$status, 0L, info = stderr_of(res))
  expect_identical(unname(read.dcf(file.path(b, "state", "sign.dcf"))[1, "Signed"]), "false")
  expect_true(any(grepl("Not signing: the build runs with --no-sign.", readLines(file.path(b, "logs", "sign.log")),
                        fixed = TRUE)))
  expect_identical(tools::md5sum(c(f$so, f$helper, f$h5ls)), md5)
  expect_true(dir.exists(f$dsym))

  res <- run_build(tmp, c("--stages", "sign", "--build-dir", b, "--build-id", "2026.12.5"))
  expect_identical(res$status, 1L)
  expect_match(stderr_of(res), "Set RAVE_SIGN_APP to the Developer ID Application identity, or build with --no-sign.",
               fixed = TRUE)
  expect_false(file.exists(file.path(b, "state", "sign.dcf")))
  expect_identical(tools::md5sum(c(f$so, f$helper, f$h5ls)), md5)

  dir.create(file.path(f$pkg, "Tool.app", "Contents"), recursive = TRUE)
  res <- run_build(tmp, c("--stages", "sign", "--build-dir", b, "--build-id", "2026.12.5"),
                   env = c(RAVE_SIGN_APP = "-"))
  expect_identical(res$status, 1L)
  expect_match(stderr_of(res), "Stage sign signs RAVE.app as a bundle, but no other bundle", fixed = TRUE)
  expect_match(stderr_of(res), "rtestpkg/Tool.app", fixed = TRUE)
  expect_identical(tools::md5sum(c(f$so, f$helper, f$h5ls)), md5)
  expect_true(dir.exists(f$dsym))
})

# A stand-in for codesign: it records HOME and the arguments of each signing
# call (--force), fails the first `failures` of them as an unreachable
# timestamp service would, and hands every other call to codesign
build_test_fake_codesign <- function(tmp, failures = 0L) {
  dir <- tempfile("codesign-", tmpdir = tmp)
  dir.create(dir)
  homes <- file.path(dir, "homes.txt")
  calls <- file.path(dir, "calls.txt")
  path <- file.path(dir, "fake codesign")
  writeLines(c(
    "#!/bin/bash",
    'case " $* " in',
    '  *" --force "*)',
    sprintf("    printf '%%s\\n' \"$*\" >> %s", shQuote(calls)),
    sprintf("    printf '%%s\\n' \"$HOME\" >> %s", shQuote(homes)),
    sprintf("    if [ \"$(/usr/bin/wc -l < %s)\" -le %d ]; then", shQuote(homes), failures),
    "      echo 'fake codesign: The timestamp service is not available.' >&2",
    "      exit 1",
    "    fi",
    "    ;;",
    "esac",
    'exec /usr/bin/codesign "$@"'
  ), path)
  Sys.chmod(path, "0755", use_umask = FALSE)
  structure(path, homes = homes, calls = calls)
}

test_that("stage sign runs codesign with the account's own HOME, and tries a failed batch up to 3 times", {
  r <- build_test_installed_r()
  tmp <- build_test_scratch()
  b <- file.path(tmp, "b")
  f <- build_test_sign_build(b, r)
  roots <- file.path(b, "roots")
  homes_of <- function(codesign) readLines(attr(codesign, "homes"))
  md5 <- tools::md5sum(c(f$so, f$helper, f$h5ls))

  # codesign fails every time: three tries, then the error. Without the
  # account's HOME, codesign gets this process's HOME.
  always <- build_test_fake_codesign(tmp, failures = 99L)
  out <- capture.output(expect_error(
    sign_roots(roots, "-", codesign = always, home = "", retry_wait = 0),
    "codesign could not sign with - (tried 3 times):\nfake codesign: The timestamp service is not available.",
    fixed = TRUE
  ))
  expect_identical(homes_of(always), rep(Sys.getenv("HOME"), 3L))
  expect_identical(sum(grepl("codesign failed; trying again", out, fixed = TRUE)), 2L)
  expect_identical(tools::md5sum(c(f$so, f$helper, f$h5ls)), md5)

  # It fails once: the batch is signed at the second try, with the account's HOME
  home <- file.path(tmp, "the account's home")
  once <- build_test_fake_codesign(tmp, failures = 1L)
  out <- capture.output(res <- sign_roots(roots, "-", codesign = once, home = home, retry_wait = 0))
  expect_identical(homes_of(once), rep(home, 2L))
  expect_identical(sum(grepl("codesign failed; trying again (2 of 3)", out, fixed = TRUE)), 1L)
  for (path in c(f$so, f$helper, f$h5ls)) {
    expect_true(build_test_signed_by_stage(path), info = path)
  }
  expect_length(res$signed, 3L)
})

# A stand-in for productbuild (RAVE_BUILD_PRODUCTBUILD): it records its
# arguments and HOME, fails its first `failures` calls, and then writes the
# product (its last argument)
build_test_fake_productbuild <- function(tmp, failures = 0L) {
  dir <- tempfile("productbuild-", tmpdir = tmp)
  dir.create(dir)
  calls <- file.path(dir, "calls.txt")
  homes <- file.path(dir, "homes.txt")
  path <- file.path(dir, "fake productbuild")
  writeLines(c(
    "#!/bin/bash",
    sprintf("printf '%%s\\n' \"$*\" >> %s", shQuote(calls)),
    sprintf("printf '%%s\\n' \"$HOME\" >> %s", shQuote(homes)),
    sprintf("if [ \"$(/usr/bin/wc -l < %s)\" -le %d ]; then", shQuote(calls), failures),
    "  echo 'productbuild: error: The timestamp service is not available.' >&2",
    "  exit 1",
    "fi",
    'for last in "$@"; do :; done',
    "printf 'a product\\n' > \"$last\""
  ), path)
  Sys.chmod(path, "0755", use_umask = FALSE)
  structure(path, calls = calls, homes = homes)
}

build_test_productbuild_calls <- function(productbuild, what = c("calls", "homes")) {
  file <- attr(productbuild, match.arg(what))
  if (file.exists(file)) readLines(file, warn = FALSE) else character()
}

test_that("the pkg stage signs the product only after stage sign, and after stage check passed since", {
  # Stage app compiles RAVE.app
  build_test_swiftc()
  r <- build_test_installed_r()
  tmp <- build_test_scratch()
  b <- file.path(tmp, "b")
  build_test_pkg_build(tmp, b, r)
  tool <- build_test_cc(file.path(b, "roots", "buildtools", "bin", "tool"), "program")
  sign_env <- c(RAVE_SIGN_INSTALLER = "Developer ID Installer: Nobody (TEST)", RAVE_SIGN_APP = "-",
                RAVE_BUILD_RETRY_WAIT = "0")
  pkg <- function() run_build(tmp, c("--stages", "pkg", "--build-dir", b, "--build-id", "2026.12.5"), env = sign_env)
  stderr_of <- function(res) paste(res$stderr, collapse = "\n")

  res <- pkg()
  expect_identical(res$status, 1L)
  expect_match(stderr_of(res), "The roots are not signed: run stage sign (without --no-sign), then stage check again.",
               fixed = TRUE)

  res <- run_build(tmp, c("--stages", "app,sign", "--build-dir", b, "--build-id", "2026.12.5"), env = sign_env)
  expect_identical(res$status, 0L, info = stderr_of(res))
  res <- pkg()
  expect_identical(res$status, 1L)
  expect_match(stderr_of(res), "Stage check has not passed since stage sign: run stage check again.", fixed = TRUE)

  signed_at <- as.numeric(read.dcf(file.path(b, "state", "sign.dcf"))[1, "SignedAt"])
  build_state_write(b, "check", list(CheckedAt = format(signed_at - 5, scientific = FALSE)))
  res <- pkg()
  expect_identical(res$status, 1L)
  expect_match(stderr_of(res), "Stage check has not passed since stage sign: run stage check again.", fixed = TRUE)

  # Past the checks, productbuild cannot find the made-up identity
  build_state_write(b, "check", list(CheckedAt = format(signed_at + 5, scientific = FALSE)))
  res <- pkg()
  expect_identical(res$status, 1L)
  expect_match(stderr_of(res), "productbuild failed.", fixed = TRUE)
  expect_false(grepl("stage sign", stderr_of(res), fixed = TRUE))
  expect_identical(list.files(file.path(b, "out")), character())

  # Signing, productbuild runs with the HOME build.sh was given (Apple's tools
  # find the account's keychains through it), and a failure is tried again,
  # up to 3 times
  keychain <- file.path(tmp, "home", "Library", "Keychains", "login.keychain-db")
  signing <- paste0(" --sign Developer ID Installer: Nobody (TEST) --timestamp --keychain ", keychain, " ")
  once <- build_test_fake_productbuild(tmp, failures = 1L)
  res <- run_build(tmp, c("--stages", "pkg", "--build-dir", b, "--build-id", "2026.12.5"),
                   env = c(sign_env, RAVE_BUILD_PRODUCTBUILD = once))
  expect_identical(res$status, 0L, info = stderr_of(res))
  calls <- build_test_productbuild_calls(once)
  expect_length(calls, 2L)
  expect_true(all(grepl(signing, calls, fixed = TRUE)), info = paste(calls, collapse = "\n"))
  expect_identical(build_test_productbuild_calls(once, "homes"), rep(file.path(tmp, "home"), 2L))
  expect_true(any(grepl("productbuild failed; trying again (2 of 3).", readLines(file.path(b, "logs", "pkg.log")),
                        fixed = TRUE)))
  expect_identical(readLines(file.path(b, "out", sprintf("RAVE-2026.12.5-R%s-arm64.pkg", r$minor))), "a product")
  expect_identical(unname(read.dcf(file.path(b, "state", "pkg.dcf"))[1, "PkgSigned"]), "true")

  always <- build_test_fake_productbuild(tmp, failures = 99L)
  res <- run_build(tmp, c("--stages", "pkg", "--build-dir", b, "--build-id", "2026.12.5"),
                   env = c(sign_env, RAVE_BUILD_PRODUCTBUILD = always))
  expect_identical(res$status, 1L)
  expect_match(stderr_of(res), "productbuild failed.", fixed = TRUE)
  expect_length(build_test_productbuild_calls(always), 3L)

  # Unsigned: one try, with the steps' own HOME
  unsigned <- build_test_fake_productbuild(tmp, failures = 99L)
  res <- run_build(tmp, c("--stages", "pkg", "--build-dir", b, "--build-id", "2026.12.5", "--no-sign"),
                   env = c(sign_env, RAVE_BUILD_PRODUCTBUILD = unsigned))
  expect_identical(res$status, 1L)
  expect_match(stderr_of(res), "productbuild failed.", fixed = TRUE)
  calls <- build_test_productbuild_calls(unsigned)
  expect_length(calls, 1L)
  expect_false(grepl(" --sign ", calls, fixed = TRUE))
  expect_identical(build_test_productbuild_calls(unsigned, "homes"), file.path(b, "home"))

  # A file replaced after signing (built again: the linker's signature only)
  unlink(tool)
  build_test_cc(tool, "program")
  res <- pkg()
  expect_identical(res$status, 1L)
  expect_match(stderr_of(res), paste(
    "1 of the roots' Mach-O files and bundles are not signed as stage sign signs them, for example",
    "roots/buildtools/bin/tool: run stage sign again, then stage check again."), fixed = TRUE)
})

# A build folder for stage notarize: the pkg stage's record of a signed pkg
# (with `pkg_signed`), and the sign stage's of `identity`
build_test_notarize_build <- function(b, pkg_signed = TRUE, identity = "Developer ID Application: Test (TEST)") {
  dir.create(file.path(b, "out"), recursive = TRUE)
  dir.create(file.path(b, "state"))
  pkg <- file.path(b, "out", "RAVE-2026.12.5-R4.6-arm64.pkg")
  writeLines("a signed product", pkg)
  build_state_write(b, "sign", list(Signed = "true", SignIdentity = identity, SignedAt = "1"))
  build_state_write(b, "pkg", list(Pkg = "out/RAVE-2026.12.5-R4.6-arm64.pkg", PkgSHA256 = "x",
                                   PkgBytes = "17", PkgSigned = if (pkg_signed) "true" else "false"))
  pkg
}

# A stand-in for xcrun's notarytool and stapler: it records its arguments and
# HOME, answers `status` for every submission, and staples by appending a
# line to the pkg, except that its first `staple_failures` staples fail as
# they do before Apple's ticket is ready
build_test_fake_xcrun <- function(tmp, status = "Accepted", staple_failures = 0L,
                                  submit_empty = FALSE, info_events = character()) {
  calls <- file.path(tmp, "xcrun calls.txt")
  homes <- file.path(tmp, "xcrun homes.txt")
  staples <- file.path(tmp, "xcrun staples.txt")
  infos <- file.path(tmp, "xcrun infos.txt")
  path <- file.path(tmp, "fake xcrun")
  info_cases <- if (length(info_events)) {
    vapply(seq_along(info_events), function(i) {
      ev <- info_events[[i]]
      if (identical(ev, "error")) {
        sprintf("      %d) echo 'Error: HTTPError(NSURLErrorDomain Code=-1009)' >&2; exit 1 ;;", i)
      } else if (identical(ev, "empty")) {
        sprintf("      %d) ;;", i)
      } else {
        sprintf(paste0("      %d) printf '{\"id\":\"11111111-2222-3333-4444-555555555555\",",
                       "\"status\":\"%s\"}\\n' ;;"), i, ev)
      }
    }, character(1L))
  } else {
    character()
  }
  submit_line <- if (submit_empty) {
    "  'notarytool submit') echo 'Error: HTTPError(NSURLErrorDomain Code=-1009)' >&2; exit 1 ;;"
  } else {
    paste0("  'notarytool submit') echo 'Conducting pre-submission checks...' >&2; ",
           "printf '{\"id\":\"11111111-2222-3333-4444-555555555555\",",
           "\"message\":\"Successfully uploaded file\"}\\n' ;;")
  }
  writeLines(c(
    "#!/bin/bash",
    sprintf("printf '%%s\\n' \"$*\" >> %s", shQuote(calls)),
    sprintf("printf '%%s\\n' \"$HOME\" >> %s", shQuote(homes)),
    'for last in "$@"; do :; done',
    'case "$1 $2" in',
    submit_line,
    "  'notarytool info')",
    sprintf("    echo info >> %s", shQuote(infos)),
    sprintf("    n=$(/usr/bin/wc -l < %s | /usr/bin/tr -d ' ')", shQuote(infos)),
    '    case "$n" in',
    info_cases,
    sprintf(paste0("      *) printf '{\"id\":\"11111111-2222-3333-4444-555555555555\",",
                   "\"message\":\"Processing complete\",\"status\":\"%s\"}\\n' ;;"), status),
    "    esac ;;",
    sprintf("  'notarytool log') printf '{\"status\":\"%s\",\"issues\":null}\\n' > \"$last\" ;;", status),
    "  'stapler staple')",
    sprintf("    echo staple >> %s", shQuote(staples)),
    sprintf("    if [ \"$(/usr/bin/wc -l < %s)\" -le %d ]; then", shQuote(staples), staple_failures),
    "      echo 'CloudKit query for the ticket failed: Record not found'",
    "      echo 'The staple and validate action failed! Error 65.'",
    "      exit 65",
    "    fi",
    "    printf 'ticket\\n' >> \"$3\"; echo 'The staple and validate action worked!' ;;",
    "  'stapler validate') echo 'The validate action worked!' ;;",
    '  *) echo "unexpected: $*" >&2; exit 64 ;;',
    "esac"
  ), path)
  Sys.chmod(path, "0755", use_umask = FALSE)
  structure(path, calls = calls, homes = homes)
}

build_test_fake_spctl <- function(tmp, accept = TRUE) {
  path <- file.path(tmp, if (accept) "fake spctl" else "fake spctl rejecting")
  writeLines(c(
    "#!/bin/bash",
    'for last in "$@"; do :; done',
    if (accept) {
      c('echo "$last: accepted" >&2', 'echo "source=Notarized Developer ID" >&2',
        'echo "origin=Developer ID Installer: Test (TEST)" >&2')
    } else {
      c('echo "$last: rejected" >&2', 'echo "source=Unnotarized Developer ID" >&2', "exit 3")
    }
  ), path)
  Sys.chmod(path, "0755", use_umask = FALSE)
  path
}

build_test_xcrun_calls <- function(xcrun, what = c("calls", "homes")) {
  calls <- attr(xcrun, match.arg(what))
  if (file.exists(calls)) readLines(calls, warn = FALSE) else character()
}

test_that("the notarize stage sends the signed pkg, staples Apple's ticket and records the stapled pkg", {
  build_test_installed_r()
  tmp <- build_test_scratch()
  b <- file.path(tmp, "b")
  pkg <- build_test_notarize_build(b)
  xcrun <- build_test_fake_xcrun(tmp)
  keychain <- file.path(tmp, "home", "Library", "Keychains", "login.keychain-db")
  res <- run_build(tmp, c("--stages", "notarize", "--build-dir", b, "--build-id", "2026.12.5"),
                   env = c(RAVE_BUILD_XCRUN = xcrun, RAVE_BUILD_SPCTL = build_test_fake_spctl(tmp),
                           RAVE_NOTARY_PROFILE = "rave notary"))
  log <- readLines(file.path(b, "logs", "notarize.log"))
  expect_identical(res$status, 0L, info = paste(c(res$stderr, log), collapse = "\n"))
  b <- normalizePath(b)
  pkg <- file.path(b, "out", "RAVE-2026.12.5-R4.6-arm64.pkg")
  id <- "11111111-2222-3333-4444-555555555555"
  calls <- build_test_xcrun_calls(xcrun)
  expect_identical(calls[[1]], paste("notarytool submit", pkg, "--keychain-profile rave notary --keychain", keychain,
                                     "--output-format json"))
  expect_identical(calls[[2]], paste("notarytool info", id, "--keychain-profile rave notary --keychain", keychain,
                                     "--output-format json"))
  expect_identical(calls[[3]], paste("notarytool log", id, "--keychain-profile rave notary --keychain", keychain,
                                     file.path(b, "logs", paste0("notary-", id, ".json"))))
  expect_identical(calls[4:5], paste("stapler", c("staple", "validate"), pkg))
  expect_length(calls, 5L)
  # with the HOME build.sh was given, where Apple's tools find the account's
  # keychains, not the steps' own
  expect_identical(build_test_xcrun_calls(xcrun, "homes"), rep(file.path(tmp, "home"), 5L))
  expect_identical(readLines(pkg), c("a signed product", "ticket"))
  expect_true(file.exists(file.path(b, "logs", paste0("notary-", id, ".json"))))
  state <- read.dcf(file.path(b, "state", "notarize.dcf"))
  sha <- system2("/usr/bin/shasum", c("-a", "256", shQuote(pkg)), stdout = TRUE)
  expect_identical(unname(state[1, c("Notarized", "NotaryId", "StapledSHA256", "StapledBytes")]),
                   c("true", id, substr(sha, 1, 64), as.character(file.size(pkg))))
  expect_true(any(grepl("source=Notarized Developer ID", log, fixed = TRUE)))

  # An App Store Connect API key instead of a profile
  build_test_notarize_build(file.path(tmp, "b2"))
  xcrun2 <- build_test_fake_xcrun(file.path(tmp, "home"))
  res <- run_build(tmp, c("--stages", "notarize", "--build-dir", file.path(tmp, "b2"), "--build-id", "2026.12.5"),
                   env = c(RAVE_BUILD_XCRUN = xcrun2, RAVE_BUILD_SPCTL = build_test_fake_spctl(tmp),
                           RAVE_NOTARY_KEY = "/keys/AuthKey_ABC.p8", RAVE_NOTARY_KEY_ID = "ABC",
                           RAVE_NOTARY_ISSUER = "issuer-uuid"))
  expect_identical(res$status, 0L, info = paste(res$stderr, collapse = "\n"))
  calls <- build_test_xcrun_calls(xcrun2)
  expect_match(calls[[1]], " --key /keys/AuthKey_ABC.p8 --key-id ABC --issuer issuer-uuid --output-format json", fixed = TRUE)
  expect_false(grepl("--keychain", calls[[1]], fixed = TRUE))
})

test_that("stage notarize, run alone on the records of a build made with --no-notarize, notarizes its pkg", {
  # CI's job notarize: the build job ran every stage with --no-notarize; its
  # state/*.dcf and pkg go into a new build folder, and build.sh runs stage
  # notarize alone there
  build_test_installed_r()
  tmp <- build_test_scratch()
  b <- file.path(tmp, "b")
  pkg <- build_test_notarize_build(b)
  build_state_write(b, "notarize", list(Notarized = "false"))
  writeLines(c("Sign: true", "Notarize: false"), file.path(b, "state", "run.dcf"))
  xcrun <- build_test_fake_xcrun(tmp)
  res <- run_build(tmp, c("--stages", "notarize", "--build-dir", b, "--build-id", "2026.12.5"),
                   env = c(RAVE_BUILD_XCRUN = xcrun, RAVE_BUILD_SPCTL = build_test_fake_spctl(tmp),
                           RAVE_NOTARY_KEY = "/keys/AuthKey_ABC.p8", RAVE_NOTARY_KEY_ID = "ABC",
                           RAVE_NOTARY_ISSUER = "issuer-uuid"))
  log <- readLines(file.path(b, "logs", "notarize.log"))
  expect_identical(res$status, 0L, info = paste(c(res$stderr, log), collapse = "\n"))
  expect_identical(sub(" .*$", "", sub("^(notarytool|stapler) ", "", build_test_xcrun_calls(xcrun))),
                   c("submit", "info", "log", "staple", "validate"))
  expect_identical(readLines(pkg), c("a signed product", "ticket"))
  expect_identical(unname(read.dcf(file.path(b, "state", "notarize.dcf"))[1, c("Notarized", "NotaryId")]),
                   c("true", "11111111-2222-3333-4444-555555555555"))
  expect_identical(unname(read.dcf(file.path(b, "state", "run.dcf"))[1, c("Sign", "Notarize")]), c("true", "true"))
})

test_that("the notarize stage stops on Apple's or Gatekeeper's no, and skips or refuses what it cannot send", {
  build_test_installed_r()
  tmp <- build_test_scratch()
  stderr_of <- function(res) paste(res$stderr, collapse = "\n")
  notarize <- function(b, xcrun, args = character(), env = c(RAVE_NOTARY_PROFILE = "p"),
                       spctl = build_test_fake_spctl(tmp)) {
    run_build(tmp, c("--stages", "notarize", "--build-dir", b, "--build-id", "2026.12.5", args),
              env = c(RAVE_BUILD_XCRUN = xcrun, RAVE_BUILD_SPCTL = spctl, env))
  }

  # Apple answers Invalid: the log is kept, nothing is stapled or recorded
  b <- file.path(tmp, "invalid")
  build_test_notarize_build(b)
  xcrun <- build_test_fake_xcrun(file.path(tmp, "home"), status = "Invalid")
  res <- notarize(b, xcrun)
  expect_identical(res$status, 1L)
  expect_match(stderr_of(res), "Apple's notary service answered Invalid for submission 11111111-2222-3333-4444-555555555555",
               fixed = TRUE)
  expect_identical(sub(" .*$", "", sub("^notarytool ", "", build_test_xcrun_calls(xcrun))), c("submit", "info", "log"))
  expect_false(file.exists(file.path(b, "state", "notarize.dcf")))

  # Gatekeeper rejects the stapled pkg
  b <- file.path(tmp, "rejected")
  build_test_notarize_build(b)
  res <- notarize(b, build_test_fake_xcrun(file.path(tmp, "tmp")), spctl = build_test_fake_spctl(tmp, accept = FALSE))
  expect_identical(res$status, 1L)
  expect_match(stderr_of(res), "Gatekeeper does not accept", fixed = TRUE)
  expect_false(file.exists(file.path(b, "state", "notarize.dcf")))

  # --no-notarize, and --no-sign: skipped, and recorded
  dir.create(file.path(tmp, "none"))
  xcrun <- build_test_fake_xcrun(file.path(tmp, "none"))
  for (flag in c("--no-notarize", "--no-sign")) {
    b <- file.path(tmp, paste0("skip", flag))
    build_test_notarize_build(b)
    res <- notarize(b, xcrun, args = flag)
    expect_identical(res$status, 0L, info = stderr_of(res))
    expect_identical(unname(read.dcf(file.path(b, "state", "notarize.dcf"))[1, "Notarized"]), "false")
    expect_true(any(grepl(paste0("Not notarizing: the build runs with ", flag, "."),
                          readLines(file.path(b, "logs", "notarize.log")), fixed = TRUE)), info = flag)
  }
  expect_identical(build_test_xcrun_calls(xcrun), character())

  # Refused before anything is sent
  b <- file.path(tmp, "unsigned")
  build_test_notarize_build(b, pkg_signed = FALSE)
  res <- notarize(b, xcrun)
  expect_identical(res$status, 1L)
  expect_match(stderr_of(res), paste(
    "The pkg was built with --no-sign: run stage pkg again without --no-sign, or build with --no-notarize."), fixed = TRUE)
  b <- file.path(tmp, "adhoc")
  build_test_notarize_build(b, identity = "-")
  res <- notarize(b, xcrun)
  expect_identical(res$status, 1L)
  expect_match(stderr_of(res), paste(
    "Stage sign signed the roots ad hoc (RAVE_SIGN_APP=-), which Apple does not notarize: run stage sign",
    "with a Developer ID Application identity, then stages check and pkg again."), fixed = TRUE)
  b <- file.path(tmp, "nocredentials")
  build_test_notarize_build(b)
  res <- notarize(b, xcrun, env = character())
  expect_identical(res$status, 1L)
  expect_match(stderr_of(res), paste(
    "Set RAVE_NOTARY_PROFILE to a notarytool profile (xcrun notarytool store-credentials), or",
    "RAVE_NOTARY_KEY, RAVE_NOTARY_KEY_ID and RAVE_NOTARY_ISSUER to an App Store Connect API key,",
    "or build with --no-notarize."), fixed = TRUE)
  b <- file.path(tmp, "nopkg")
  dir.create(file.path(b, "state"), recursive = TRUE)
  res <- notarize(b, xcrun)
  expect_identical(res$status, 1L)
  expect_match(stderr_of(res), "The build has no pkg yet: run stage pkg first.", fixed = TRUE)
  expect_identical(build_test_xcrun_calls(xcrun), character())
})

test_that("the notarize stage tries stapler staple up to 5 times, as Apple's ticket can come late", {
  build_test_installed_r()
  tmp <- build_test_scratch()
  stderr_of <- function(res) paste(res$stderr, collapse = "\n")
  notarize <- function(b, xcrun) {
    run_build(tmp, c("--stages", "notarize", "--build-dir", b, "--build-id", "2026.12.5"),
              env = c(RAVE_BUILD_XCRUN = xcrun, RAVE_BUILD_SPCTL = build_test_fake_spctl(tmp),
                      RAVE_NOTARY_PROFILE = "p", RAVE_BUILD_RETRY_WAIT = "0"))
  }
  verbs <- function(xcrun) sub("^[a-z]+ ([a-z]+) .*$", "\\1", build_test_xcrun_calls(xcrun))

  # The ticket is not there for the first two tries
  b <- file.path(tmp, "late")
  pkg <- build_test_notarize_build(b)
  dir.create(file.path(tmp, "late xcrun"))
  xcrun <- build_test_fake_xcrun(file.path(tmp, "late xcrun"), staple_failures = 2L)
  res <- notarize(b, xcrun)
  log <- readLines(file.path(b, "logs", "notarize.log"))
  expect_identical(res$status, 0L, info = paste(c(res$stderr, log), collapse = "\n"))
  expect_identical(verbs(xcrun), c("submit", "info", "log", "staple", "staple", "staple", "validate"))
  expect_identical(sum(grepl("stapler staple failed; trying again", log, fixed = TRUE)), 2L)
  expect_true(any(grepl("trying again (3 of 5)", log, fixed = TRUE)))
  expect_identical(readLines(pkg), c("a signed product", "ticket"))
  expect_identical(unname(read.dcf(file.path(b, "state", "notarize.dcf"))[1, "Notarized"]), "true")

  # It never comes: the stage stops after the fifth try, and says what Apple accepted
  b <- file.path(tmp, "never")
  pkg <- build_test_notarize_build(b)
  dir.create(file.path(tmp, "never xcrun"))
  xcrun <- build_test_fake_xcrun(file.path(tmp, "never xcrun"), staple_failures = 99L)
  res <- notarize(b, xcrun)
  expect_identical(res$status, 1L)
  expect_match(stderr_of(res), paste0(
    "stapler staple failed 5 times on ", file.path(b, "out", "RAVE-2026.12.5-R4.6-arm64.pkg"),
    ", although Apple accepted submission 11111111-2222-3333-4444-555555555555; Apple's ticket may not be",
    " ready yet: run stage notarize again later."), fixed = TRUE)
  expect_identical(verbs(xcrun), c("submit", "info", "log", rep("staple", 5L)))
  expect_identical(readLines(pkg), "a signed product")
  expect_false(file.exists(file.path(b, "state", "notarize.dcf")))
})

test_that("the notarize stage tolerates transient poll failures and ignores plutil stdout on empty JSON", {
  build_test_installed_r()
  tmp <- build_test_scratch()
  stderr_of <- function(res) paste(res$stderr, collapse = "\n")
  notarize <- function(b, xcrun) {
    run_build(tmp, c("--stages", "notarize", "--build-dir", b, "--build-id", "2026.12.5"),
              env = c(RAVE_BUILD_XCRUN = xcrun, RAVE_BUILD_SPCTL = build_test_fake_spctl(tmp),
                      RAVE_NOTARY_PROFILE = "p", RAVE_BUILD_RETRY_WAIT = "0"))
  }
  verbs <- function(xcrun) sub("^[a-z]+ ([a-z]+) .*$", "\\1", build_test_xcrun_calls(xcrun))

  # Empty submit.json on failure must not pass plutil's stdout error as a submission id
  b <- file.path(tmp, "empty")
  build_test_notarize_build(b)
  dir.create(file.path(tmp, "empty xcrun"))
  xcrun <- build_test_fake_xcrun(file.path(tmp, "empty xcrun"), submit_empty = TRUE)
  res <- notarize(b, xcrun)
  expect_identical(res$status, 1L)
  expect_match(stderr_of(res), "notarytool submit gave no submission id (exit status 1)", fixed = TRUE)
  expect_false(grepl("Property List error", stderr_of(res), fixed = TRUE))
  expect_identical(verbs(xcrun), "submit")

  # Transient network drop and empty JSON during polling recover once Apple answers Accepted
  b <- file.path(tmp, "flaky")
  build_test_notarize_build(b)
  dir.create(file.path(tmp, "flaky xcrun"))
  xcrun <- build_test_fake_xcrun(file.path(tmp, "flaky xcrun"),
                                 info_events = c("In Progress", "error", "empty", "In Progress"))
  res <- notarize(b, xcrun)
  log <- readLines(file.path(b, "logs", "notarize.log"))
  expect_identical(res$status, 0L, info = paste(c(res$stderr, log), collapse = "\n"))
  expect_identical(verbs(xcrun), c("submit", rep("info", 5L), "log", "staple", "validate"))
  expect_true(any(grepl("Submission id: 11111111-2222-3333-4444-555555555555", log, fixed = TRUE)))
  expect_true(any(grepl("notarytool info failed for submission", log, fixed = TRUE)))

  # 10 consecutive poll errors stop cleanly and name the submission id to check later
  b <- file.path(tmp, "offline")
  build_test_notarize_build(b)
  dir.create(file.path(tmp, "offline xcrun"))
  xcrun <- build_test_fake_xcrun(file.path(tmp, "offline xcrun"), info_events = rep("error", 12L))
  res <- notarize(b, xcrun)
  expect_identical(res$status, 1L)
  expect_match(stderr_of(res), "notarytool info failed 10 times in a row for submission 11111111-2222-3333-4444-555555555555",
               fixed = TRUE)
  expect_identical(verbs(xcrun), c("submit", rep("info", 10L)))
})

# ---- Stages python and nodejs, and the CI cache --------------------------------------------

build_test_conda_final <- "/Applications/rave/ExternBin/conda"

# A file with exactly these bytes, mode and modification time
build_test_bytes <- function(path, bytes, mode = "644",
                             mtime = as.POSIXct("2020-01-02 03:04:05", tz = "UTC")) {
  dir.create(dirname(path), recursive = TRUE, showWarnings = FALSE)
  writeBin(bytes, path)
  Sys.chmod(path, mode, use_umask = FALSE)
  Sys.setFileTime(path, mtime)
  invisible(path)
}

build_test_read_bytes <- function(path) readBin(path, "raw", file.info(path)$size)

# A copy of pins.dcf with the fields of `set` (replacing their lines, if any)
# and without the fields named in `drop`
build_test_pins <- function(tmp, set = character(), drop = character()) {
  lines <- readLines(file.path(build_test_installer, "pins.dcf"))
  lines <- lines[!sub(":.*$", "", lines) %in% c(names(set), drop)]
  path <- tempfile("pins-", tmpdir = tmp, fileext = ".dcf")
  writeLines(c(lines, sprintf("%s: %s", names(set), set)), path)
  path
}

# An installed package's DESCRIPTION, with these fields
build_test_description <- function(lib, name, ...) {
  dir.create(file.path(lib, name), recursive = TRUE, showWarnings = FALSE)
  .write_dcf(t(c(Package = name, Version = "1.0", ...)), file.path(lib, name, "DESCRIPTION"))
}

test_that("the conda stage folder is new, empty, mode 755, and exactly as long as the final path", {
  tmp <- build_test_scratch()
  parent <- file.path(tmp, "parent")
  dir.create(parent)
  final <- paste0("/", strrep("f", nchar(parent, type = "bytes") + 30L))
  first <- same_length_stage(final, parent = parent)
  second <- same_length_stage(final, parent = parent)
  for (stage in c(first, second)) {
    expect_identical(nchar(stage, type = "bytes"), nchar(final, type = "bytes"))
    expect_identical(dirname(stage), parent)
    expect_match(basename(stage), "^rave-conda-[A-Za-z0-9]+$")
    expect_true(dir.exists(stage))
    expect_length(list.files(stage, all.files = TRUE, no.. = TRUE), 0L)
    expect_identical(format(file.info(stage)$mode), "755")
  }
  expect_false(identical(first, second))

  # For the installer's path: 10 random characters under /private/tmp (nothing is made there)
  expect_identical(nchar(build_test_conda_final), 34L)
  expect_identical(eval(formals(same_length_stage)$parent), "/private/tmp")
  expect_identical(nchar(build_test_conda_final) - nchar("/private/tmp/rave-conda-"), 10L)

  expect_error(same_length_stage(final, parent = file.path(tmp, "no such parent")),
               "Cannot create the stage folder", fixed = TRUE)
  expect_error(same_length_stage("/too/short", parent = parent), "too short", fixed = TRUE)
})

test_that("rewrite_prefix() replaces the stage path byte for byte in files and links, keeping modes and times", {
  tmp <- build_test_scratch()
  root <- file.path(tmp, "conda")
  env <- file.path(root, "envs", "e")
  from <- "/private/tmp/rave-conda-AbCdEfGhIj"
  to <- build_test_conda_final
  expect_identical(nchar(from), nchar(to))
  bytes <- function(...) charToRaw(paste0(...))
  # Each file's bytes with the path `p` in them
  content <- function(p) list(
    # a script that starts with the environment's python
    script = bytes("#!", p, "/envs/e/bin/python3.11\nimport sys\n"),
    # a library with the path in NUL-padded strings, twice
    binary = c(as.raw(c(0xcf, 0xfa, 0xed, 0xfe, 0x0c, 0, 0, 1)), bytes(p, "/envs/e/lib"),
               as.raw(rep(0, 16)), bytes(p), as.raw(c(0, 0, 7))),
    # compiled Python: the path as a length-prefixed string
    pyc = c(as.raw(c(0xa7, 0x0d, 0x0d, 0x0a, 0x29)), bytes(p, "/envs/e/lib/python3.11/os.py"),
            as.raw(0x7a)),
    # a read-only file
    readonly = bytes("# cmd: ", p, "/bin/conda create\n"),
    # no path, and a path that only looks like it
    other = bytes("BSD-3-Clause\n"),
    near = bytes("/private/tmp/rave-conda-AbCdEfGhIJ\n")
  )
  paths <- c(
    script = file.path(env, "bin", "jupyter"),
    binary = file.path(env, "lib", "libpython3.11.dylib"),
    pyc = file.path(env, "lib", "python3.11", "__pycache__", "os.cpython-311.pyc"),
    readonly = file.path(root, "conda-meta", "history"),
    other = file.path(root, "LICENSE.txt"),
    near = file.path(root, "near.txt")
  )
  modes <- c(script = "755", binary = "755", pyc = "644", readonly = "444", other = "644", near = "644")
  old <- content(from)
  for (name in names(paths)) {
    build_test_bytes(paths[[name]], old[[name]], modes[[name]])
  }
  file.symlink(paste0(from, "/envs/e/bin/python3.11"), file.path(env, "bin", "python"))
  file.symlink("python3.11", file.path(env, "bin", "python3"))
  before <- file.info(paths, extra_cols = FALSE)

  changed <- rewrite_prefix(root, from, to)

  root_n <- normalizePath(root)
  under <- function(p) file.path(root_n, substring(p, nchar(root) + 2L))
  expect_identical(as.character(changed),
                   sort(under(paths[c("script", "binary", "pyc", "readonly")]), method = "radix"))
  expect_identical(attr(changed, "links"), under(file.path(env, "bin", "python")))
  new <- content(to)
  for (name in names(paths)) {
    expected <- if (name %in% c("other", "near")) old[[name]] else new[[name]]
    expect_identical(build_test_read_bytes(paths[[name]]), expected, info = name)
  }
  after <- file.info(paths, extra_cols = FALSE)
  expect_identical(format(after$mode), format(before$mode))
  expect_identical(format(after$mtime, "%Y-%m-%d %H:%M:%OS3"), format(before$mtime, "%Y-%m-%d %H:%M:%OS3"))
  expect_identical(Sys.readlink(file.path(env, "bin", "python")), paste0(to, "/envs/e/bin/python3.11"))
  expect_identical(Sys.readlink(file.path(env, "bin", "python3")), "python3.11")

  # Again: nothing left to change; and the two paths must have the same length
  expect_length(rewrite_prefix(root, from, to), 0L)
  expect_error(rewrite_prefix(root, to, "/short"), "same length", fixed = TRUE)
})

test_that("prefix_leftovers() names each file and link that still holds one of the strings", {
  tmp <- build_test_scratch()
  root <- file.path(tmp, "conda")
  build_test_bytes(file.path(root, "ok.txt"), charToRaw(paste0(build_test_conda_final, "/bin\n")))
  build_test_bytes(file.path(root, "lib", "missed.so"),
                   c(as.raw(0:3), charToRaw("/private/tmp/rave-conda-AbCdEfGhIj/lib"), as.raw(0)))
  build_test_bytes(file.path(root, "etc", "home.cfg"), charToRaw(paste0("cache = ", tmp, "/home/.cache\n")))
  file.symlink(file.path(tmp, "b", "tmp", "x"), file.path(root, "bad link"))
  file.symlink("ok.txt", file.path(root, "good link"))
  expect_identical(
    prefix_leftovers(root, c("rave-conda-AbCdEfGhIj", file.path(tmp, "home"), file.path(tmp, "b"))),
    c("bad link", "etc/home.cfg", "lib/missed.so")
  )
  expect_identical(prefix_leftovers(root, "nothing like this"), character())
})

# A conda-meta record as conda writes it: 2-space indent, sorted keys, nested
# records deeper (one with a "name" of its own)
# A conda-meta record as conda writes it (indent 2); the Miniforge installer
# indents by 4, and indent 0 gives the same record on one line
build_test_conda_meta <- function(prefix, name, version, channel, license = "BSD-3-Clause",
                                  indent = 2L) {
  dir.create(file.path(prefix, "conda-meta"), recursive = TRUE, showWarnings = FALSE)
  lines <- c(
    "{",
    '  "arch": null,',
    '  "build": "h0_0",',
    sprintf('  "channel": "%s",', channel),
    '  "depends": [',
    '    "python >=3.11"',
    "  ],",
    if (!is.na(license)) sprintf('  "license": "%s",', license),
    '  "link": {',
    '    "source": "/pkgs/x",',
    '    "type": 1',
    "  },",
    sprintf('  "name": "%s",', name),
    '  "paths_data": {',
    '    "paths": [',
    "      {",
    '        "_path": "lib/x",',
    '        "name": "not a package"',
    "      }",
    "    ],",
    '    "paths_version": 1',
    "  },",
    sprintf('  "url": "%s/%s-%s-h0_0.conda",', channel, name, version),
    sprintf('  "version": "%s"', version),
    "}"
  )
  depth <- nchar(sub("[^ ].*$", "", lines)) %/% 2L
  lines <- paste0(strrep(" ", depth * indent), trimws(lines, "left"))
  if (indent == 0L) {
    lines <- paste(lines, collapse = "")
  }
  writeLines(lines, file.path(prefix, "conda-meta", sprintf("%s-%s-h0_0.json", name, version)))
}

# A dist-info folder as pip (or conda) leaves it in site-packages
build_test_dist_info <- function(prefix, name, version, installer = "pip", headers = character(),
                                 direct_url = NULL) {
  dir <- file.path(prefix, "lib", "python3.11", "site-packages", sprintf("%s-%s.dist-info", name, version))
  dir.create(dir, recursive = TRUE, showWarnings = FALSE)
  writeLines(c("Metadata-Version: 2.4", paste("Name:", name), paste("Version:", version), headers, "",
               "License: not a header, part of the description"), file.path(dir, "METADATA"))
  writeLines(installer, file.path(dir, "INSTALLER"))
  if (!is.null(direct_url)) {
    writeLines(direct_url, file.path(dir, "direct_url.json"))
  }
}

test_that("the Python LOCK lists the conda and pip packages of the base and every environment, with source and license", {
  tmp <- build_test_scratch()
  root <- file.path(tmp, "conda")
  env <- file.path(root, "envs", "rave-rpymat-conda-env")
  forge <- "https://conda.anaconda.org/conda-forge/osx-arm64"
  # The base's records as the Miniforge installer writes them, and on one line
  build_test_conda_meta(root, "conda", "26.9.4", forge, indent = 4L)
  build_test_conda_meta(root, "python", "3.12.8", forge, "Python-2.0", indent = 0L)
  build_test_conda_meta(env, "python", "3.11.9", forge, "Python-2.0")
  build_test_conda_meta(env, "numpy", "2.3.1", "conda-forge")
  build_test_conda_meta(env, "tzdata", "2026a", "https://conda.anaconda.org/conda-forge/noarch", NA)
  build_test_conda_meta(env, "mkl", "2023.1.0", "https://repo.anaconda.com/pkgs/main/osx-arm64",
                        "LicenseRef-ProprietaryIntel")
  # conda's own dist-info: the package is listed once, from conda-meta
  build_test_dist_info(env, "numpy", "2.3.1", installer = "conda")
  build_test_dist_info(env, "mne", "1.10.0", headers = "License-Expression: BSD-3-Clause")
  build_test_dist_info(env, "antspyx", "0.6.1", headers = "License: Apache 2.0")
  build_test_dist_info(env, "mat73", "0.65", headers = c(
    "License: UNKNOWN", "Classifier: Programming Language :: Python :: 3",
    "Classifier: License :: OSI Approved :: MIT License"))
  build_test_dist_info(env, "localpkg", "0.1",
                       direct_url = '{"url": "file:///Users/someone/src/localpkg", "dir_info": {}}')

  lock <- python_lock(root)
  expect_identical(names(lock), c("Environment", "Package", "Version", "Repository", "License"))
  expect_identical(lock$Environment, c("base", "base", rep("rave-rpymat-conda-env", 8L)))
  expect_identical(lock$Package, c("conda", "python", "antspyx", "localpkg", "mat73", "mkl", "mne",
                                   "numpy", "python", "tzdata"))
  expect_identical(lock$Version, c("26.9.4", "3.12.8", "0.6.1", "0.1", "0.65", "2023.1.0", "1.10.0",
                                   "2.3.1", "3.11.9", "2026a"))
  expect_identical(lock$Repository, c(
    "conda-forge", "conda-forge", "PyPI", "file:///Users/someone/src/localpkg", "PyPI",
    "https://repo.anaconda.com/pkgs/main", "PyPI", "conda-forge", "conda-forge", "conda-forge"))
  expect_identical(lock$License, c(
    "BSD-3-Clause", "Python-2.0", "Apache 2.0", "unknown", "MIT License",
    "LicenseRef-ProprietaryIntel", "BSD-3-Clause", "BSD-3-Clause", "Python-2.0", "unknown"))

  # Only conda-forge and PyPI pass
  expect_identical(python_lock_problems(lock), c(
    "rave-rpymat-conda-env: localpkg 0.1 comes from file:///Users/someone/src/localpkg",
    "rave-rpymat-conda-env: mkl 2023.1.0 comes from https://repo.anaconda.com/pkgs/main"))
  expect_identical(python_lock_problems(lock[lock$Repository %in% c("conda-forge", "PyPI"), ]), character())

  path <- file.path(tmp, "LOCK")
  write_python_lock(root, path)
  written <- read.dcf(path)
  expect_identical(colnames(written), names(lock))
  expect_identical(unname(written[, "Package"]), lock$Package)
  expect_identical(unname(written[, "License"]), lock$License)
})

test_that("library_extras() names the packages outside the hard-dependency closure of what ships", {
  tmp <- build_test_scratch()
  lib <- file.path(tmp, "lib")
  build_test_description(lib, "keepme", Imports = "depA (>= 1.0),\n    methods", LinkingTo = "depL",
                         Suggests = "suggested")
  build_test_description(lib, "depA", Depends = "R (>= 4.1), depB")
  build_test_description(lib, "depB")
  build_test_description(lib, "depL")
  build_test_description(lib, "suggested")
  build_test_description(lib, "extra", Imports = "depA")
  dir.create(file.path(lib, "not-a-package"))
  expect_identical(library_extras(lib, "keepme"), c("extra", "suggested"))
  expect_identical(library_extras(lib, c("keepme", "extra", "suggested")), character())
  expect_identical(library_extras(lib, c("keepme", "not-installed")), c("extra", "suggested"))
})

test_that("library_stale() names the packages built for another R minor, or never built", {
  tmp <- build_test_scratch()
  lib <- file.path(tmp, "lib")
  build_test_description(lib, "current", Built = "R 4.6.2; aarch64-apple-darwin20; 2026-11-01 10:00:00 UTC; unix")
  build_test_description(lib, "current0", Built = "R 4.6.0; ; 2026-05-01 10:00:00 UTC; unix")
  build_test_description(lib, "older", Built = "R 4.5.3; aarch64-apple-darwin20; 2026-01-01 10:00:00 UTC; unix")
  build_test_description(lib, "unbuilt")
  expect_identical(library_stale(lib, "4.6"), c("older", "unbuilt"))
  expect_identical(library_stale(file.path(tmp, "no library"), "4.6"), character())
})

test_that("library_source_builds() names the packages with compiled code that pak built from source", {
  tmp <- build_test_scratch()
  lib <- file.path(tmp, "lib")
  build_test_description(lib, "zcompiled", NeedsCompilation = "yes", RemotePkgPlatform = "source")
  build_test_description(lib, "acompiled", NeedsCompilation = "yes", RemotePkgPlatform = "source")
  build_test_description(lib, "binary", NeedsCompilation = "yes",
                         RemotePkgPlatform = "aarch64-apple-darwin20")
  build_test_description(lib, "pureR", NeedsCompilation = "no", RemotePkgPlatform = "source")
  build_test_description(lib, "notpak", NeedsCompilation = "yes")
  build_test_description(lib, "nofield", RemotePkgPlatform = "source")
  expect_identical(library_source_builds(lib), c("acompiled", "zcompiled"))
  expect_identical(library_source_builds(file.path(tmp, "no library")), character())
})

test_that("template zips are named by their URL, so a new release downloads again", {
  url <- "https://github.com/dipterix/threeBrain-sample/releases/download/%s/N27_fs.zip"
  a <- template_zip_path("/b/downloads", "N27", sprintf(url, "1.0.0"))
  b <- template_zip_path("/b/downloads", "N27", sprintf(url, "1.0.1"))
  expect_false(identical(a, b))
  expect_identical(a, template_zip_path("/b/downloads", "N27", sprintf(url, "1.0.0")))
  expect_identical(dirname(a), "/b/downloads/templates")
  expect_match(basename(a), "^N27-[0-9a-f]{12}[.]zip$")
})

test_that("stage assets removes the template zips the pins no longer name, older releases included", {
  downloads <- file.path(build_test_scratch(), "downloads")
  dir.create(file.path(downloads, "templates"), recursive = TRUE)
  url <- "https://github.com/dipterix/threeBrain-sample/releases/download/%s/%s_fs.zip"
  keep <- template_zip_path(downloads, "cvs_avg35_inMNI152", sprintf(url, "1.0.1", "cvs_avg35_inMNI152"))
  stale <- c(
    template_zip_path(downloads, "cvs_avg35_inMNI152", sprintf(url, "1.0.0", "cvs_avg35_inMNI152")),
    template_zip_path(downloads, "N27", sprintf(url, "1.0.0", "N27")),
    template_zip_path(downloads, "fsaverage", sprintf(url, "1.0.0", "fsaverage"))
  )
  file.create(c(keep, stale))
  expect_setequal(remove_stale_template_zips(downloads, keep), stale)
  expect_identical(list.files(file.path(downloads, "templates"), full.names = TRUE), keep)
  expect_identical(remove_stale_template_zips(downloads, keep), character())
  expect_identical(remove_stale_template_zips(file.path(downloads, "none"), keep), character())

  # The stage calls it with the zips it just downloaded, before going offline
  assets <- readLines(file.path(build_test_installer, "steps", "assets.R"))
  at <- function(pattern) grep(pattern, assets, fixed = TRUE)[1]
  expect_false(is.na(at("remove_stale_template_zips(ctx$downloads, zips)")))
  expect_lt(at("download_https(urls[[name]], zips[[name]])"), at("remove_stale_template_zips(ctx$downloads, zips)"))
  expect_lt(at("remove_stale_template_zips(ctx$downloads, zips)"), at("build_go_offline()"))
})

test_that("the completeness check names what a second configure_python() changed, outside pkgs/", {
  tmp <- build_test_scratch()
  root <- file.path(tmp, "conda")
  env <- file.path(root, "envs", "rave-rpymat-conda-env")
  dir.create(file.path(env, "bin"), recursive = TRUE)
  dir.create(file.path(root, "pkgs"))
  writeLines("x", file.path(env, "bin", "python"))
  # Stand-ins for configure_python(): one that installs nothing (conda may
  # touch its package cache), and one that writes into the environment
  quiet <- function() writeLines("cache", file.path(root, "pkgs", "urls.txt"))
  writer <- function() {
    writeLines("new", file.path(env, "added.txt"))
    writeLines("longer", file.path(env, "bin", "python"))
  }
  expect_identical(changes_made_by(root, quiet, skip = file.path(root, "pkgs")), character())
  expect_identical(changes_made_by(root, writer, skip = file.path(root, "pkgs")), c(
    "added: envs/rave-rpymat-conda-env/added.txt",
    "changed: envs/rave-rpymat-conda-env/bin/python"))
  expect_error(changes_made_by(root, function() stop("offline install failed")),
               "offline install failed", fixed = TRUE)
})

test_that("stage python keeps a cached roots/conda untouched when its input fingerprint matches", {
  build_test_installed_r()
  tmp <- build_test_scratch()
  pins_vec <- c(MiniforgeVersion = "26.9.4-2", MiniforgeSHA256 = strrep("a", 64), PythonVersion = "3.11")
  pins_file <- build_test_pins(tmp, pins_vec)
  py_r <- file.path(build_test_checkout, "R", "python.R")
  step_r <- file.path(build_test_installer, "steps", "python.R")
  sha <- python_inputs_sha256(pins_vec, py_r, step_r, "0.2.0@abc123", "1.3.2")
  expect_match(sha, "^[0-9a-f]{64}$")
  # Changing any tracked input changes the fingerprint
  expect_false(identical(sha, python_inputs_sha256(pins_vec, py_r, step_r, "0.2.1@abc123", "1.3.2")))
  expect_false(identical(sha, python_inputs_sha256(pins_vec, py_r, step_r, "0.2.0@def456", "1.3.2")))
  expect_false(identical(sha, python_inputs_sha256(pins_vec, py_r, step_r, "0.2.0@abc123", "1.3.3")))
  alt_pins <- pins_vec
  alt_pins[["PythonVersion"]] <- "3.12"
  expect_false(identical(sha, python_inputs_sha256(alt_pins, py_r, step_r, "0.2.0@abc123", "1.3.2")))
  alt_file <- file.path(tmp, "alt.R")
  writeLines("# changed", alt_file)
  expect_false(identical(sha, python_inputs_sha256(pins_vec, alt_file, step_r, "0.2.0@abc123", "1.3.2")))

  b <- file.path(tmp, "b")
  lib <- file.path(b, "roots", "build", "library")
  build_test_description(lib, "ravemanager", Version = "1.0.0")
  build_test_description(lib, "rpymat", Version = "0.2.0", RemoteSha = "abc123")
  build_test_description(lib, "jsonlite", Version = "2.0.0")
  build_test_description(lib, "IRkernel", Version = "1.3.2")
  conda <- file.path(b, "roots", "conda")
  env <- file.path(conda, "envs", "rave-rpymat-conda-env")
  marker <- build_test_bytes(file.path(env, "bin", "python"),
                             charToRaw(paste0("#!", build_test_conda_final, "/bin/sh\n")), mode = "755")
  build_test_bytes(file.path(conda, "condabin", "conda"), charToRaw("#!/bin/sh\n"), mode = "755")
  build_test_bytes(file.path(env, "share", "jupyter", "kernels", "ir", "kernel.json"), charToRaw("{}"))
  build_test_bytes(file.path(conda, "LOCK"), charToRaw("Package: python\n"))
  dir.create(file.path(b, "state"), recursive = TRUE)
  build_state_write(b, "python", list(
    PythonVersion = "3.11.18",
    MiniforgeVersion = pins_vec[["MiniforgeVersion"]],
    MiniforgeSHA256 = pins_vec[["MiniforgeSHA256"]],
    PythonInputsSHA256 = sha
  ))
  before_bytes <- build_test_read_bytes(marker)
  before_ino <- system2("/usr/bin/stat", c("-f", "%i", shQuote(marker)), stdout = TRUE)

  res <- run_build(tmp, c("--stages", "python", "--build-dir", b, "--build-id", "2026.12.5", "--no-sign"),
                   env = c(RAVE_BUILD_PINS = pins_file))
  log <- readLines(file.path(b, "logs", "python.log"))
  expect_identical(res$status, 0L, info = paste(c(res$stderr, log), collapse = "\n"))
  expect_true(any(grepl("Keeping roots/conda unchanged", log, fixed = TRUE)))
  expect_identical(build_test_read_bytes(marker), before_bytes)
  expect_identical(system2("/usr/bin/stat", c("-f", "%i", shQuote(marker)), stdout = TRUE), before_ino)
  st <- read.dcf(file.path(b, "state", "python.dcf"))
  expect_identical(unname(st[1, c("PythonVersion", "PythonInputsSHA256")]), c("3.11.18", sha))

  # Missing LOCK or stale fingerprint does not fast-skip (attempts rewrite + configure_python and fails offline)
  build_state_write(b, "python", list(
    PythonVersion = "3.11.18",
    MiniforgeVersion = pins_vec[["MiniforgeVersion"]],
    MiniforgeSHA256 = pins_vec[["MiniforgeSHA256"]],
    PythonInputsSHA256 = strrep("0", 64)
  ))
  res2 <- run_build(tmp, c("--stages", "python", "--build-dir", b, "--build-id", "2026.12.5", "--no-sign"),
                    env = c(RAVE_BUILD_PINS = pins_file))
  expect_identical(res2$status, 1L)
  log2 <- readLines(file.path(b, "logs", "python.log"))
  expect_false(any(grepl("Keeping roots/conda unchanged", log2, fixed = TRUE)))
  expect_true(any(grepl("Keeping the conda folder of an earlier run", log2, fixed = TRUE)))
})

# A stand-in Node.js release tarball: node-v<version>-darwin-arm64/ with a
# bin/node that prints v<reported>, npm's link, and the license
build_test_node_tarball <- function(dir, version, reported = version) {
  top <- sprintf("node-v%s-darwin-arm64", version)
  src <- tempfile("node-src-", tmpdir = dir)
  bin <- file.path(src, top, "bin")
  npm <- file.path(src, top, "lib", "node_modules", "npm", "bin")
  dir.create(bin, recursive = TRUE)
  dir.create(npm, recursive = TRUE)
  writeLines(c("#!/bin/sh", sprintf("echo v%s", reported)), file.path(bin, "node"))
  writeLines(c("#!/usr/bin/env node", "console.log('npm')"), file.path(npm, "npm-cli.js"))
  Sys.chmod(c(file.path(bin, "node"), file.path(npm, "npm-cli.js")), "0755", use_umask = FALSE)
  file.symlink("../lib/node_modules/npm/bin/npm-cli.js", file.path(bin, "npm"))
  writeLines("Node.js is licensed for use as follows: MIT", file.path(src, top, "LICENSE"))
  out <- file.path(dir, paste0(top, ".tar.gz"))
  status <- system2("/usr/bin/env", c("COPYFILE_DISABLE=1", "/usr/bin/tar", "-czf", shQuote(out),
                                      "-C", shQuote(src), shQuote(top)))
  stopifnot(identical(as.integer(status), 0L))
  out
}

test_that("stage nodejs unpacks the pinned Node.js release, checked by its SHA-256 and its version", {
  build_test_installed_r()
  tmp <- build_test_scratch()
  version <- "22.99.1"
  stage <- function(b, tarball, sha) {
    dir.create(file.path(b, "downloads"), recursive = TRUE, showWarnings = FALSE)
    file.copy(tarball, file.path(b, "downloads", basename(tarball)), overwrite = TRUE)
    pins <- build_test_pins(tmp, c(NodeVersion = version, NodeSHA256 = sha))
    run_build(tmp, c("--stages", "nodejs", "--build-dir", b, "--build-id", "2026.12.5", "--no-sign"),
              env = c(RAVE_BUILD_PINS = pins))
  }
  dir.create(file.path(tmp, "good"))
  good <- build_test_node_tarball(file.path(tmp, "good"), version)
  sha <- file_sha256(good)

  b <- file.path(tmp, "b-good")
  res <- stage(b, good, sha)
  expect_identical(res$status, 0L, info = paste(c(res$stdout, res$stderr), collapse = "\n"))
  root <- file.path(b, "roots", "nodejs")
  expect_identical(system2(file.path(root, "bin", "node"), "--version", stdout = TRUE),
                   paste0("v", version))
  expect_identical(Sys.readlink(file.path(root, "bin", "npm")), "../lib/node_modules/npm/bin/npm-cli.js")
  expect_identical(sort(list.files(root), method = "radix"), c("LICENSE", "bin", "lib"))
  state <- read.dcf(file.path(b, "state", "nodejs.dcf"))
  expect_identical(unname(state[1, c("NodeVersion", "NodeSHA256")]), c(version, sha))

  # Not the pinned tarball: refused before anything is unpacked
  b <- file.path(tmp, "b-sha")
  res <- stage(b, good, strrep("0", 64))
  expect_identical(res$status, 1L)
  expect_true(any(grepl(sprintf("The SHA-256 of %s is %s, but the pin is %s.", basename(good), sha,
                                strrep("0", 64)), res$stderr, fixed = TRUE)),
              info = paste(res$stderr, collapse = "\n"))
  expect_false(file.exists(file.path(b, "roots", "nodejs", "bin", "node")))
  expect_false(file.exists(file.path(b, "state", "nodejs.dcf")))

  # A Node.js that reports another version
  dir.create(file.path(tmp, "other"))
  other <- build_test_node_tarball(file.path(tmp, "other"), version, reported = "22.99.2")
  b <- file.path(tmp, "b-version")
  res <- stage(b, other, file_sha256(other))
  expect_identical(res$status, 1L)
  expect_true(any(grepl(sprintf("bin/node reports v22.99.2, but the pin is %s.", version), res$stderr,
                        fixed = TRUE)), info = paste(res$stderr, collapse = "\n"))
  expect_false(file.exists(file.path(b, "roots", "nodejs", "bin", "node")))
  expect_false(file.exists(file.path(b, "state", "nodejs.dcf")))
})

# A stand-in Caddy release tarball, laid out as caddy_<version>_mac_arm64.tar.gz
# is: caddy, LICENSE and README.md at its top, with a caddy whose `version`
# prints v<reported> and a hash, as Caddy's does
build_test_caddy_tarball <- function(dir, version, reported = version, license = TRUE) {
  src <- tempfile("caddy-src-", tmpdir = dir)
  dir.create(src)
  writeLines(c("#!/bin/sh", sprintf("echo 'v%s h1:abcdef='", reported)), file.path(src, "caddy"))
  Sys.chmod(file.path(src, "caddy"), "0755", use_umask = FALSE)
  if (license) writeLines("Apache License, Version 2.0", file.path(src, "LICENSE"))
  writeLines("Caddy", file.path(src, "README.md"))
  out <- file.path(dir, sprintf("caddy_%s_mac_arm64.tar.gz", version))
  status <- system2("/usr/bin/env", c("COPYFILE_DISABLE=1", "/usr/bin/tar", "-czf", shQuote(out),
                                      "-C", shQuote(src), "."))
  stopifnot(identical(as.integer(status), 0L))
  out
}

# Stage caddy runs `codesign -dvv` on the stand-in caddy, as stage nodejs
# does on its node
test_that("stage caddy unpacks the pinned Caddy release, checked by its SHA-256 and its version", {
  build_test_installed_r()
  tmp <- build_test_scratch()
  version <- "2.99.1"
  stage <- function(b, tarball, sha) {
    dir.create(file.path(b, "downloads"), recursive = TRUE, showWarnings = FALSE)
    file.copy(tarball, file.path(b, "downloads", basename(tarball)), overwrite = TRUE)
    pins <- build_test_pins(tmp, c(CaddyVersion = version, CaddySHA256 = sha))
    run_build(tmp, c("--stages", "caddy", "--build-dir", b, "--build-id", "2026.12.5", "--no-sign"),
              env = c(RAVE_BUILD_PINS = pins))
  }
  dir.create(file.path(tmp, "good"))
  good <- build_test_caddy_tarball(file.path(tmp, "good"), version)
  sha <- file_sha256(good)

  b <- file.path(tmp, "b-good")
  res <- stage(b, good, sha)
  expect_identical(res$status, 0L, info = paste(c(res$stdout, res$stderr), collapse = "\n"))
  root <- file.path(b, "roots", "caddy")
  expect_identical(system2(file.path(root, "caddy"), "version", stdout = TRUE), sprintf("v%s h1:abcdef=", version))
  expect_identical(sort(list.files(root), method = "radix"), c("LICENSE", "README.md", "caddy"))
  state <- read.dcf(file.path(b, "state", "caddy.dcf"))
  expect_identical(unname(state[1, c("CaddyVersion", "CaddySHA256", "CaddySigner")]), c(version, sha, "none"))

  # Not the pinned tarball: refused before anything is unpacked
  b <- file.path(tmp, "b-sha")
  res <- stage(b, good, strrep("0", 64))
  expect_identical(res$status, 1L)
  expect_true(any(grepl(sprintf("The SHA-256 of %s is %s, but the pin is %s.", basename(good), sha,
                                strrep("0", 64)), res$stderr, fixed = TRUE)),
              info = paste(res$stderr, collapse = "\n"))
  expect_false(file.exists(file.path(b, "roots", "caddy", "caddy")))
  expect_false(file.exists(file.path(b, "state", "caddy.dcf")))

  # A Caddy that reports another version, and a release without its LICENSE
  dir.create(file.path(tmp, "other"))
  other <- build_test_caddy_tarball(file.path(tmp, "other"), version, reported = "2.99.2")
  b <- file.path(tmp, "b-version")
  res <- stage(b, other, file_sha256(other))
  expect_identical(res$status, 1L)
  expect_true(any(grepl(sprintf("caddy reports v2.99.2 h1:abcdef=, but the pin is %s.", version), res$stderr,
                        fixed = TRUE)), info = paste(res$stderr, collapse = "\n"))
  expect_false(file.exists(file.path(b, "roots", "caddy", "caddy")))
  expect_false(file.exists(file.path(b, "state", "caddy.dcf")))
  dir.create(file.path(tmp, "unlicensed"))
  unlicensed <- build_test_caddy_tarball(file.path(tmp, "unlicensed"), version, license = FALSE)
  b <- file.path(tmp, "b-license")
  res <- stage(b, unlicensed, file_sha256(unlicensed))
  expect_identical(res$status, 1L)
  expect_true(any(grepl(sprintf("%s has no LICENSE.", basename(unlicensed)), res$stderr, fixed = TRUE)),
              info = paste(res$stderr, collapse = "\n"))
  expect_false(file.exists(file.path(b, "state", "caddy.dcf")))
})

test_that("stage python stops before it downloads anything when a pin or the build library is missing", {
  build_test_installed_r()
  tmp <- build_test_scratch()
  b <- file.path(tmp, "b")
  dir.create(file.path(b, "state"), recursive = TRUE)
  stage <- function(pins) {
    run_build(tmp, c("--stages", "python", "--build-dir", b, "--build-id", "2026.12.5", "--no-sign"),
              env = c(RAVE_BUILD_PINS = pins))
  }
  res <- stage(build_test_pins(tmp, drop = c("MiniforgeVersion", "MiniforgeSHA256", "PythonVersion")))
  expect_identical(res$status, 1L)
  expect_true(any(grepl("lacks MiniforgeVersion, MiniforgeSHA256, PythonVersion.", res$stderr,
                        fixed = TRUE)), info = paste(res$stderr, collapse = "\n"))

  res <- stage(build_test_pins(tmp, c(MiniforgeVersion = "26.9.4-1", MiniforgeSHA256 = strrep("a", 64),
                                      PythonVersion = "3.11")))
  expect_identical(res$status, 1L)
  expect_true(any(grepl("run stage library first", res$stderr, fixed = TRUE)),
              info = paste(res$stderr, collapse = "\n"))
  expect_length(list.files(file.path(b, "downloads"), recursive = TRUE, all.files = TRUE), 0L)
  expect_length(list.files(file.path(b, "roots", "conda"), all.files = TRUE, no.. = TRUE), 0L)
})

# A stand-in pak in `lib`: pkg_install() records its arguments in
# $RAVE_BUILD_DIR/pak-calls.rds and makes a package folder for each name that
# has none
build_test_fake_pak <- function(tmp, lib) {
  src <- file.path(tmp, "pak source")
  dir.create(file.path(src, "R"), recursive = TRUE)
  writeLines(c("Package: pak", "Version: 0.0.1", "Title: Stand-in for pak",
               "Description: Records its calls, for the tests of the RAVE installer build.",
               "License: MIT", "Author: Test", "Maintainer: Test <test@example.com>"),
             file.path(src, "DESCRIPTION"))
  writeLines("export(pkg_install)", file.path(src, "NAMESPACE"))
  writeLines(c(
    "pkg_install <- function(pkg, lib = .libPaths()[[1L]], upgrade = FALSE, ask = interactive(),",
    "                        dependencies = NA) {",
    "  record <- file.path(Sys.getenv('RAVE_BUILD_DIR'), 'pak-calls.rds')",
    "  calls <- if (file.exists(record)) readRDS(record) else list()",
    "  calls[[length(calls) + 1L]] <- list(pkg = pkg, lib = lib, upgrade = upgrade, ask = ask,",
    "                                      dependencies = dependencies)",
    "  saveRDS(calls, record)",
    "  built <- sprintf('R %s.%s; ; 2026-12-01 00:00:00 UTC; unix', R.version$major, R.version$minor)",
    "  for (name in pkg[!dir.exists(file.path(lib, pkg))]) {",
    "    dir.create(file.path(lib, name), recursive = TRUE)",
    "    writeLines(c(paste('Package:', name), 'Version: 1.0', 'Repository: stand-in',",
    "                 paste('Built:', built)), file.path(lib, name, 'DESCRIPTION'))",
    "  }",
    "  invisible()",
    "}"
  ), file.path(src, "R", "pak.R"))
  dir.create(lib, recursive = TRUE, showWarnings = FALSE)
  out <- suppressWarnings(system2(file.path(R.home("bin"), "R"),
                                  c("CMD", "INSTALL", "--no-docs", "-l", shQuote(lib), shQuote(src)),
                                  stdout = TRUE, stderr = TRUE))
  if (!file.exists(file.path(lib, "pak", "DESCRIPTION"))) {
    stop("R CMD INSTALL of the stand-in pak failed:\n", paste(out, collapse = "\n"))
  }
  invisible(file.path(lib, "pak"))
}

test_that("stage library keeps a library it finds, updates it as install() does, and removes what does not ship", {
  r <- build_test_installed_r()
  tmp <- build_test_scratch()
  b <- file.path(tmp, "b")
  dir.create(file.path(b, "state"), recursive = TRUE)
  build_state_write(b, "r", list(RVersion = r$version, RMinor = r$minor, FrameworkDir = r$minor,
                                 MinMacOS = "14.0", RPkg = "cran/R-test-arm64.pkg"))
  build_test_fake_pak(tmp, file.path(b, "tools-lib"))
  # The library of an earlier run: a package that ships, one that no longer
  # does, and one built for another R minor
  lib <- file.path(b, "roots", "build", "library")
  built <- sprintf("R %s; aarch64-apple-darwin20; 2026-11-01 10:00:00 UTC; unix", r$version)
  build_test_description(lib, "dipsaus", Repository = "rave", Built = built)
  writeLines("from an earlier run", file.path(lib, "dipsaus", "kept.txt"))
  build_test_description(lib, "oldextra", Repository = "CRAN", Built = built)
  build_test_description(lib, "threeBrain", Repository = "rave",
                         Built = "R 3.6.3; x86_64-apple-darwin15.6.0; 2020-01-01 10:00:00 UTC; unix")
  writeLines("built for another R", file.path(lib, "threeBrain", "stale.txt"))

  res <- run_build(tmp, c("--stages", "library", "--build-dir", b, "--build-id", "2026.12.5", "--no-sign"))
  log <- readLines(file.path(b, "logs", "library.log"))
  expect_identical(res$status, 0L, info = paste(c(res$stderr, log), collapse = "\n"))

  # The call ravemanager::install() makes
  calls <- readRDS(file.path(b, "pak-calls.rds"))
  expect_length(calls, 1L)
  sets <- rave_package_sets(file.path(build_test_checkout, "R", "aaa.R"))
  expect_identical(calls[[1]]$pkg, shipped_packages(sets))
  expect_identical(calls[[1]]$lib, file.path(normalizePath(b), "roots", "build", "library"))
  expect_false(calls[[1]]$upgrade)
  expect_false(calls[[1]]$ask)
  expect_identical(calls[[1]]$dependencies, NA)

  # Kept, removed, and installed again
  expect_true(file.exists(file.path(lib, "dipsaus", "kept.txt")))
  expect_false(dir.exists(file.path(lib, "oldextra")))
  expect_true(dir.exists(file.path(lib, "threeBrain")))
  expect_false(file.exists(file.path(lib, "threeBrain", "stale.txt")))
  expect_true(any(grepl("Keeping the library of an earlier run", log, fixed = TRUE)))
  expect_true(any(grepl("built for another R: threeBrain", log, fixed = TRUE)))
  expect_true(any(grepl("outside what ships: oldextra", log, fixed = TRUE)))

  # ravemanager from the checkout, and the LOCK
  version <- read.dcf(file.path(build_test_checkout, "DESCRIPTION"), fields = "Version")[1, 1]
  expect_identical(read.dcf(file.path(lib, "ravemanager", "DESCRIPTION"), fields = "Version")[1, 1],
                   version)
  lock <- read.dcf(file.path(b, "roots", "build", "LOCK"))
  expect_false("oldextra" %in% lock[, "Package"])
  expect_true(all(c("dipsaus", "threeBrain", "ravemanager") %in% lock[, "Package"]))
})

test_that("macho_filetype() reads the type of a Mach-O file, thin or universal, so object files can be told apart", {
  tmp <- build_test_scratch()
  # A 64-bit little-endian Mach-O header: magic, cputype (arm64), cpusubtype, filetype
  thin <- function(type) {
    c(as.raw(c(0xcf, 0xfa, 0xed, 0xfe)), as.raw(c(0x0c, 0, 0, 0x01)), as.raw(c(0, 0, 0, 0)),
      as.raw(c(type, 0, 0, 0)), as.raw(rep(0, 16)))
  }
  # A universal file: big-endian fat header, one arm64 slice at offset 4096
  fat <- c(as.raw(c(0xca, 0xfe, 0xba, 0xbe)), as.raw(c(0, 0, 0, 1)),
           as.raw(c(0x01, 0, 0, 0x0c)), as.raw(c(0, 0, 0, 0)), as.raw(c(0, 0, 0x10, 0)),
           as.raw(c(0, 0, 0, 0x40)), as.raw(c(0, 0, 0, 0x0e)))
  fat <- c(fat, as.raw(rep(0, 4096L - length(fat))), thin(6))
  files <- c(object = "python.o", program = "python", library = "libz.dylib", bundle = "_core.so",
             universal = "universal.dylib", text = "text.txt")
  build_test_bytes(file.path(tmp, files[["object"]]), thin(1))
  build_test_bytes(file.path(tmp, files[["program"]]), thin(2))
  build_test_bytes(file.path(tmp, files[["library"]]), thin(6))
  build_test_bytes(file.path(tmp, files[["bundle"]]), thin(8))
  build_test_bytes(file.path(tmp, files[["universal"]]), fat)
  build_test_bytes(file.path(tmp, files[["text"]]), charToRaw("not a Mach-O file at all\n"))
  expect_identical(macho_filetype(file.path(tmp, files)), c(1L, 2L, 6L, 8L, 6L, NA))
})

test_that("adhoc_resign() signs again the Mach-O files rewrite_prefix() changed, except object files", {
  tmp <- build_test_scratch()
  from <- "/private/tmp/rave-conda-AbCdEfGhIj"
  to <- build_test_conda_final
  dir <- file.path(tmp, "conda")
  # A program and an object file that hold the path, and a script
  src <- sprintf('#include <stdio.h>\nint main(void) { puts("%s/bin"); return 0; }', from)
  program <- build_test_cc(file.path(dir, "bin", "tool"), "program", source = src)
  object <- build_test_cc(file.path(dir, "lib", "tool.o"), "object", source = src)
  script <- file.path(dir, "bin", "script")
  writeLines(c(paste0("#!", from, "/bin/python3.11"), "print(1)"), script)
  files <- c(program, object, script)
  Sys.chmod(files, c("555", "644", "755"), use_umask = FALSE)
  when <- as.POSIXct("2020-01-02 03:04:05", tz = "UTC")
  Sys.setFileTime(files, when)
  expect_identical(macho_filetype(c(program, object)), c(2L, 1L))

  changed <- rewrite_prefix(dir, from, to)
  expect_identical(as.vector(changed), sort(files, method = "radix"))
  # The program's bytes no longer match its signature, so macOS would not run it
  expect_false(build_test_codesign_verify(program))

  expect_identical(adhoc_resign(changed), program)
  expect_true(build_test_codesign_verify(program))
  expect_identical(system2(program, stdout = TRUE), paste0(to, "/bin"))
  # Nothing else signed; modes and times as they were
  expect_identical(macho_filetype(object), 1L)
  info <- file.info(files, extra_cols = FALSE)
  expect_identical(format(info$mode), c("555", "644", "755"))
  expect_equal(as.numeric(info$mtime), rep(as.numeric(when), 3L))
  expect_identical(adhoc_resign(character()), character())
})

# ---- Signing conda and Node.js, and check gates (f) to (h) ----------------------------

build_test_conda_entitlements <- c(
  "com.apple.security.cs.allow-dyld-environment-variables", "com.apple.security.cs.allow-jit",
  "com.apple.security.cs.allow-unsigned-executable-memory", "com.apple.security.cs.disable-library-validation"
)

# The keys set to true in a property list file, read by plutil (not by the
# build's own parser)
build_test_plist_keys <- function(path) {
  json <- system2("/usr/bin/plutil", c("-convert", "json", "-o", "-", shQuote(path)), stdout = TRUE)
  x <- jsonlite::fromJSON(paste(json, collapse = ""))
  sort(names(x)[vapply(x, isTRUE, logical(1))], method = "radix")
}

# The entitlements set to true in a file's signature (codesign -d), or none
build_test_entitlements <- function(path) {
  xml <- suppressWarnings(system2("/usr/bin/codesign", c("-d", "--entitlements", "-", "--xml", shQuote(path)),
                                  stdout = TRUE, stderr = FALSE))
  if (!any(nzchar(xml))) {
    return(character())
  }
  f <- tempfile(fileext = ".plist")
  on.exit(unlink(f))
  writeLines(xml, f)
  build_test_plist_keys(f)
}

# roots/conda and roots/nodejs for stage sign: the base's and the
# environment's python (programs), a library, a Python extension module (a
# bundle) and an object file; Node.js's node, signed ad hoc with the hardened
# runtime and Node.js's own entitlements, as stage sign signs for identity
# "-", so it is kept. Full paths.
build_test_sign_conda <- function(b) {
  roots <- file.path(b, "roots")
  env <- file.path(roots, "conda", "envs", "rave-rpymat-conda-env")
  out <- list(
    base_python = build_test_cc(file.path(roots, "conda", "bin", "python3.14"), "program"),
    python = build_test_cc(file.path(env, "bin", "python3.11"), "program"),
    lib = build_test_cc(file.path(env, "lib", "libpython3.11.dylib"), "library"),
    ext = build_test_cc(file.path(env, "lib", "python3.11", "site-packages", "numpy", "_core.so"), "bundle"),
    object = build_test_cc(file.path(roots, "conda", "lib", "python3.14", "config", "python.o"), "object"),
    node = build_test_cc(file.path(roots, "nodejs", "bin", "node"), "program")
  )
  plist <- tempfile("node-", fileext = ".plist")
  writeLines(c(
    '<?xml version="1.0" encoding="UTF-8"?>',
    '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">',
    '<plist version="1.0"><dict>',
    sprintf("<key>%s</key><true/>", c(build_test_conda_entitlements,
                                      "com.apple.security.cs.disable-executable-page-protection",
                                      "com.apple.security.get-task-allow")),
    "</dict></plist>"
  ), plist)
  status <- system2("/usr/bin/codesign", c("--force", "--sign", "-", "--options", "runtime", "--timestamp=none",
                                           "--entitlements", shQuote(plist), shQuote(out$node)),
                    stdout = FALSE, stderr = FALSE)
  unlink(plist)
  stopifnot(identical(as.integer(status), 0L))
  lapply(out, normalizePath)
}

test_that("stage sign signs conda's programs with conda.plist, keeps a node signed as Node.js signs it, and skips object files", {
  r <- build_test_installed_r()
  tmp <- build_test_scratch()
  b <- file.path(tmp, "b")
  f <- build_test_sign_build(b, r)
  g <- build_test_sign_conda(b)
  kept <- tools::md5sum(c(g$node, g$object))

  res <- run_build(tmp, c("--stages", "sign", "--build-dir", b, "--build-id", "2026.12.5"),
                   env = c(RAVE_SIGN_APP = "-"))
  log <- readLines(file.path(b, "logs", "sign.log"))
  expect_identical(res$status, 0L, info = paste(c(res$stderr, log), collapse = "\n"))
  for (path in c(g$base_python, g$python, g$lib, g$ext)) {
    expect_true(build_test_signed_by_stage(path), info = path)
  }
  conda_plist <- file.path(build_test_installer, "entitlements", "conda.plist")
  expect_identical(build_test_plist_keys(conda_plist), build_test_conda_entitlements)
  expect_identical(build_test_entitlements(g$base_python), build_test_conda_entitlements)
  expect_identical(build_test_entitlements(g$python), build_test_conda_entitlements)
  # Libraries, bundles and other roots' programs get none
  for (path in c(g$lib, g$ext, f$helper, f$h5ls)) {
    expect_identical(build_test_entitlements(path), character(), info = path)
  }
  # Node.js's own signature is kept; an object file is not signed, nor listed
  expect_identical(tools::md5sum(c(g$node, g$object)), kept)
  expect_false(any(grepl("python.o", log, fixed = TRUE)))
  # Signed: the build's library and helper, h5ls and conda's four files (this
  # run makes no RAVE.app); kept: pandoc and node
  state <- read.dcf(file.path(b, "state", "sign.dcf"))
  expect_identical(unname(state[1, c("SignedFiles", "KeptFiles")]), c("7", "2"))
  start <- grep("Signed: 7 of 9", log, fixed = TRUE)
  expect_length(start, 1L)
  relative <- function(paths) sub(paste0(normalizePath(b), "/"), "", paths, fixed = TRUE)
  expect_identical(sort(trimws(log[start + seq_len(7L)]), method = "radix"),
                   sort(relative(normalizePath(c(f$so, f$helper, f$h5ls, g$base_python, g$python, g$lib,
                                                 g$ext))), method = "radix"))
})

test_that("codesign gets conda.plist for conda's programs only, and node.plist for a node not signed as Node.js signs it", {
  r <- build_test_installed_r()
  tmp <- build_test_scratch()
  b <- file.path(tmp, "b")
  build_test_sign_build(b, r)
  g <- build_test_sign_conda(b)
  # Signed by the linker only: not ready, so stage sign signs it, with node.plist
  unlink(g$node)
  build_test_cc(g$node, "program")
  ents <- file.path(build_test_installer, "entitlements")
  roots <- file.path(b, "roots")
  codesign <- build_test_fake_codesign(tmp)

  res <- sign_roots(roots, "-", codesign = codesign, home = "", retry_wait = 0, entitlements_dir = ents)
  calls <- readLines(attr(codesign, "calls"))
  call_of <- function(path) {
    hit <- calls[grepl(path, calls, fixed = TRUE)]
    expect_length(hit, 1L)
    paste(hit, collapse = "\n")
  }
  conda_arg <- paste("--entitlements", file.path(ents, "conda.plist"))
  expect_true(grepl(conda_arg, call_of(g$python), fixed = TRUE))
  expect_true(grepl(conda_arg, call_of(g$base_python), fixed = TRUE))
  expect_true(grepl(paste("--entitlements", file.path(ents, "node.plist")), call_of(g$node), fixed = TRUE))
  for (path in c(g$lib, g$ext)) {
    expect_false(grepl("--entitlements", call_of(path), fixed = TRUE), info = path)
  }
  expect_false(any(grepl(g$object, calls, fixed = TRUE)))
  expect_false(g$object %in% res$targets)
  node_keys <- build_test_plist_keys(file.path(ents, "node.plist"))
  expect_true(all(c("com.apple.security.cs.allow-jit", "com.apple.security.cs.disable-library-validation") %in%
                    node_keys))
  expect_false("com.apple.security.get-task-allow" %in% node_keys)
  expect_identical(build_test_entitlements(g$node), node_keys)

  # A program under conda signed again without its entitlements is not
  # ready: stage sign would sign it again
  system2("/usr/bin/codesign", c("--force", "--sign", "-", "--options", "runtime", "--timestamp=none",
                                 shQuote(g$python)), stdout = FALSE, stderr = FALSE)
  expect_identical(roots_needing_signature(roots, "-", entitlements_dir = ents), g$python)

  # A bundle under conda stops the stage, as one under the build does
  dir.create(file.path(roots, "conda", "lib", "Tk.framework"))
  expect_error(sign_roots(roots, "-", home = "", retry_wait = 0, entitlements_dir = ents),
               "conda/lib/Tk.framework", fixed = TRUE)
})

test_that("gate (h) names the programs under conda and nodejs without the JIT and library-validation entitlements", {
  tmp <- build_test_scratch()
  roots <- file.path(tmp, "roots")
  ents <- file.path(build_test_installer, "entitlements")
  good <- build_test_cc(file.path(roots, "conda", "bin", "good"), "program")
  bare <- build_test_cc(file.path(roots, "conda", "bin", "bare"), "program")
  lib <- build_test_cc(file.path(roots, "conda", "lib", "libx.dylib"), "library")
  node <- build_test_cc(file.path(roots, "nodejs", "bin", "node"), "program")
  sign <- function(path, plist = NULL) {
    status <- system2("/usr/bin/codesign", c("--force", "--sign", "-", "--options", "runtime", "--timestamp=none",
                                             if (!is.null(plist)) c("--entitlements", shQuote(plist)), shQuote(path)),
                      stdout = FALSE, stderr = FALSE)
    stopifnot(identical(as.integer(status), 0L))
  }
  sign(good, file.path(ents, "conda.plist"))
  sign(node, file.path(ents, "node.plist"))
  sign(bare)
  sign(lib)
  dirs <- file.path(roots, c("conda", "nodejs"))

  problems <- entitlement_problems(dirs)
  expect_identical(names(problems), normalizePath(bare))
  expect_match(problems[[1]], "com.apple.security.cs.allow-jit", fixed = TRUE)
  expect_match(problems[[1]], "com.apple.security.cs.disable-library-validation", fixed = TRUE)
  sign(bare, file.path(ents, "conda.plist"))
  expect_length(entitlement_problems(dirs), 0L)
  # node without them
  sign(node)
  expect_identical(names(entitlement_problems(dirs)), normalizePath(node))
})

# A stand-in for the environment's python. `-I -c <code> <module>...` prints
# "<module>: No module named <module>" for each module named in
# RAVE_TEST_MISSING, and fails if any is; `-I -m pip check` prints
# RAVE_TEST_PIP and fails when it is set. Anything else fails, so the gate
# must run python isolated (-I). With `kernel`, Jupyter's R kernel is
# registered in the environment. Returns the environment's folder.
build_test_fake_python <- function(conda_root, kernel = TRUE) {
  env <- file.path(conda_root, "envs", "rave-rpymat-conda-env")
  python <- file.path(env, "bin", "python")
  dir.create(dirname(python), recursive = TRUE)
  writeLines(c(
    "#!/bin/bash",
    '[ "$1" = -I ] || { echo "not isolated" >&2; exit 2; }',
    'if [ "$2" = -c ]; then',
    "  shift 3",
    "  bad=0",
    '  for m in "$@"; do',
    '    case " ${RAVE_TEST_MISSING:-} " in',
    '      *" $m "*) echo "$m: No module named $m"; bad=1 ;;',
    "    esac",
    "  done",
    "  exit $bad",
    "fi",
    'if [ "$2" = -m ] && [ "$3" = pip ] && [ "$4" = check ]; then',
    '  if [ -n "${RAVE_TEST_PIP:-}" ]; then echo "$RAVE_TEST_PIP"; exit 1; fi',
    '  echo "No broken requirements found."',
    "  exit 0",
    "fi",
    "exit 2"
  ), python)
  Sys.chmod(python, "0755", use_umask = FALSE)
  if (kernel) {
    k <- file.path(env, "share", "jupyter", "kernels", "ir", "kernel.json")
    dir.create(dirname(k), recursive = TRUE)
    writeLines('{"argv": ["R"], "language": "R"}', k)
  }
  env
}

test_that("gate (f) checks the shipped Python offline: imports, pip check and Jupyter's R kernel", {
  tmp <- build_test_scratch()
  conda <- file.path(tmp, "conda")
  env <- build_test_fake_python(conda)
  modules <- c("numpy", "scipy.optimize", "mne")
  expect_identical(python_env_problems(conda, modules), character())

  p <- python_env_problems(conda, modules, env = c(RAVE_TEST_MISSING = "mne scipy.optimize"))
  expect_length(p, 1L)
  expect_match(p, "scipy.optimize: No module named scipy.optimize", fixed = TRUE)
  expect_match(p, "mne: No module named mne", fixed = TRUE)

  p <- python_env_problems(conda, modules,
                           env = c(RAVE_TEST_PIP = "mne 1.13.2 requires lazy-loader, which is not installed."))
  expect_length(p, 1L)
  expect_match(p, "pip check", fixed = TRUE)
  expect_match(p, "mne 1.13.2 requires lazy-loader, which is not installed.", fixed = TRUE)

  unlink(file.path(env, "share"), recursive = TRUE)
  p <- python_env_problems(conda, modules)
  expect_length(p, 1L)
  expect_match(p, file.path(env, "share", "jupyter", "kernels", "ir", "kernel.json"), fixed = TRUE)

  expect_match(python_env_problems(file.path(tmp, "none"), modules), "run stage python first", fixed = TRUE)
})

test_that("gate (g): node --version must report the pinned version", {
  tmp <- build_test_scratch()
  node <- file.path(tmp, "nodejs", "bin", "node")
  dir.create(dirname(node), recursive = TRUE)
  writeLines(c("#!/bin/sh", "echo v26.15.0"), node)
  Sys.chmod(node, "0755", use_umask = FALSE)
  expect_identical(node_version_problem(node, "26.15.0"), "")
  p <- node_version_problem(node, "24.11.1")
  expect_match(p, "v26.15.0", fixed = TRUE)
  expect_match(p, "v24.11.1", fixed = TRUE)
  expect_match(node_version_problem(file.path(tmp, "none"), "26.15.0"), "run stage nodejs first", fixed = TRUE)
})

test_that("the link check takes extra allowed prefixes: conda's links into its own final folder", {
  text <- c(
    "/x/conda/lib/libncurses.6.dylib:",
    "\t/Applications/rave/ExternBin/conda/lib/libtinfo.6.dylib (compatibility version 6.0.0, current version 6.0.0)",
    "\t/usr/lib/libSystem.B.dylib (compatibility version 1.0.0, current version 1351.0.0)"
  )
  expect_identical(link_violations(text, "4.6")$dependency, "/Applications/rave/ExternBin/conda/lib/libtinfo.6.dylib")
  expect_identical(nrow(link_violations(text, "4.6", extra = paste0(rave_conda_path, "/"))), 0L)
  expect_identical(rave_conda_path, "/Applications/rave/ExternBin/conda")
})
