# Tests of the Python helpers of the Linux build (installer/linux/helpers.py) that keep
# Ubuntu's R and unchecked files out of the .deb: apt_candidate(), cran_r_candidate() and
# r_minor_of(), with which stage r installs CRAN's R 4.6 and never Ubuntu's R 4.3;
# openpgp_fingerprint(), which checks CRAN's key; download(), which keeps only whole files
# that have their pinned SHA-256; and fetch(), which downloads only from https addresses. Each
# test runs linux-helpers/call.py with the tests' Python (test_python(), with -I -B), as a
# step of the build runs these functions, offline. The other files in linux-helpers/:
# - apt-cache-policy-cran.txt and apt-cache-policy-ubuntu.txt: what `apt-cache policy
#   r-base-core` printed in a container of the image of the install test
#   (installer/linux/docker/Dockerfile.install: Ubuntu 24.04 on arm64 with CRAN's
#   repository and apt's package lists, without R), started with --network none. For the
#   second, the container's /etc/apt/sources.list.d/cran.sources was removed first.
# - apt-cache-policy-installed.txt: what the same command printed in a container of the
#   image of the build (installer/linux/docker/Dockerfile.build: CRAN's R installed, and
#   no package lists) after `apt-get update`. Stage r sees this form, because it runs
#   prepare_ubuntu() again in that image: the line of the installed version starts with
#   "***", and its last source is "100 /var/lib/dpkg/status".
# - cran-key.asc: CRAN's key, a copy of /etc/apt/keyrings/cran.asc in the image of the
#   build, where stage r put it. gpg gives it the fingerprint
#   E298A3A825C0D65DFD57CBB651716619E084DAB9.
# download() takes the file from call.py's stand-in for helpers.fetch(), and fetch() asks
# call.py's stand-in for urllib's opener, so nothing is downloaded.

library(testthat)

linux_helpers_folder <- local({
  here <- tryCatch(testthat::test_path(), error = function(e) ".")
  candidates <- c(file.path(here, "linux-helpers"), file.path("installer", "tests", "common", "linux-helpers"))
  found <- candidates[file.exists(file.path(candidates, "call.py"))]
  if (!length(found)) {
    stop("Cannot find installer/tests/common/linux-helpers; run the tests from the repository root")
  }
  normalizePath(found[[1]])
})
linux_helpers_installer <- normalizePath(file.path(linux_helpers_folder, "..", "..", "..", "linux"))

# NOTE: OS-specific
# The tests' Python, for call.py. The Linux build runs on Linux, and its helpers are
# tested on macOS and Linux, not on Windows, where the stand-in apt-cache (a shell script)
# cannot run.
linux_helpers_python <- function() {
  skip_if(test_on_windows(), "the helpers of the Linux build are tested on macOS and Linux")
  test_python()
}

# Runs the function `name` of installer/linux/helpers.py with the arguments `...`, through
# call.py in `python`, with the environment variables `env` (name = value) added. Gives
# its exit status and the lines that it printed on standard output and standard error.
linux_helpers_call <- function(python, name, ..., env = character()) {
  res <- processx::run(
    python, c("-I", "-B", file.path(linux_helpers_folder, "call.py"), linux_helpers_installer, name, ...),
    env = c("current", env), error_on_status = FALSE, timeout = 120
  )
  lines <- function(text) strsplit(text, "\n", fixed = TRUE)[[1]]
  list(status = res$status, stdout = lines(res$stdout), stderr = lines(res$stderr))
}

# NOTE: OS-specific
# A folder of the test with a stand-in for apt-cache, a shell script: `apt-cache policy
# r-base-core` prints the recorded output `recorded` (a file in linux-helpers/), and any
# other call fails. Gives a PATH that has this folder first.
linux_helpers_apt_cache <- function(recorded, env = parent.frame()) {
  bin <- file.path(build_test_scratch(env), "bin")
  dir.create(bin)
  path <- file.path(bin, "apt-cache")
  writeLines(c(
    "#!/bin/sh",
    'if [ "$*" != "policy r-base-core" ]; then',
    '  echo "The stand-in apt-cache knows only: apt-cache policy r-base-core (asked: $*)" >&2',
    "  exit 100",
    "fi",
    paste("exec cat", shQuote(file.path(linux_helpers_folder, recorded)))
  ), path)
  Sys.chmod(path, "0755", use_umask = FALSE)
  paste(c(bin, Sys.getenv("PATH")), collapse = .Platform$path.sep)
}

test_that("r_minor_of() gives R's minor version from a Debian version of R", {
  python <- linux_helpers_python()
  for (case in list(c("4.6.2-3.2404.0", "4.6"), c("4.3.3-2build2", "4.3"))) {
    res <- linux_helpers_call(python, "r_minor_of", case[[1]])
    expect_identical(res[c("status", "stdout")], list(status = 0L, stdout = case[[2]]),
                     info = paste(res$stderr, collapse = "\n"), label = case[[1]])
  }
})

test_that("openpgp_fingerprint() gives a saved copy of CRAN's key the fingerprint that gpg gives it", {
  python <- linux_helpers_python()
  res <- linux_helpers_call(python, "openpgp_fingerprint", file.path(linux_helpers_folder, "cran-key.asc"))
  expect_identical(res[c("status", "stdout")], list(status = 0L, stdout = "E298A3A825C0D65DFD57CBB651716619E084DAB9"),
                   info = paste(res$stderr, collapse = "\n"))
})

test_that("apt_candidate() and cran_r_candidate() take CRAN's R 4.6, and refuse Ubuntu's R 4.3", {
  python <- linux_helpers_python()
  # With CRAN's repository, apt would install CRAN's newest R
  path <- linux_helpers_apt_cache("apt-cache-policy-cran.txt")
  cran <- "https://cloud.r-project.org/bin/linux/ubuntu noble-cran40/ Packages"
  res <- linux_helpers_call(python, "apt_candidate", "r-base-core", env = c(PATH = path))
  expect_identical(res[c("status", "stdout")], list(status = 0L, stdout = c("4.6.2-3.2404.0", cran)),
                   info = paste(res$stderr, collapse = "\n"))
  res <- linux_helpers_call(python, "cran_r_candidate", env = c(PATH = path))
  expect_identical(res[c("status", "stdout")], list(status = 0L, stdout = "4.6.2-3.2404.0"),
                   info = paste(res$stderr, collapse = "\n"))

  # With CRAN's R installed, as in the image of the build, the installed version is the
  # candidate, and dpkg's record of it is one more source
  path <- linux_helpers_apt_cache("apt-cache-policy-installed.txt")
  res <- linux_helpers_call(python, "apt_candidate", "r-base-core", env = c(PATH = path))
  expect_identical(res[c("status", "stdout")],
                   list(status = 0L, stdout = c("4.6.2-3.2404.0", cran, "/var/lib/dpkg/status")),
                   info = paste(res$stderr, collapse = "\n"))
  res <- linux_helpers_call(python, "cran_r_candidate", env = c(PATH = path))
  expect_identical(res[c("status", "stdout")], list(status = 0L, stdout = "4.6.2-3.2404.0"),
                   info = paste(res$stderr, collapse = "\n"))

  # Without it, apt offers only Ubuntu's own R, and cran_r_candidate() ends the step
  path <- linux_helpers_apt_cache("apt-cache-policy-ubuntu.txt")
  ubuntu <- "http://ports.ubuntu.com/ubuntu-ports noble/universe arm64 Packages"
  res <- linux_helpers_call(python, "apt_candidate", "r-base-core", env = c(PATH = path))
  expect_identical(res[c("status", "stdout")], list(status = 0L, stdout = c("4.3.3-2build2", ubuntu)),
                   info = paste(res$stderr, collapse = "\n"))
  res <- linux_helpers_call(python, "cran_r_candidate", env = c(PATH = path))
  expect_identical(res[c("status", "stdout")], list(status = 1L, stdout = character()))
  expect_match(paste(res$stderr, collapse = "\n"),
               sprintf("apt would install r-base-core 4.3.3-2build2, which is not CRAN's (from: %s).", ubuntu),
               fixed = TRUE)
})

test_that("download() ends the step when the file that it downloaded does not have its pinned SHA-256, and keeps it as <name>.bad", {
  python <- linux_helpers_python()
  tmp <- build_test_scratch()
  sent <- file.path(tmp, "sent", "a.tar.gz")
  dir.create(dirname(sent))
  writeBin(charToRaw("abc"), sent)
  # The SHA-256 of "abc" (a test value of FIPS 180-2), and a pin that differs from it only
  # in the last digit
  right <- "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
  wrong <- "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ae"
  # What download() logs: call.py gives it the file as if https://host/a.tar.gz sent it
  logged <- sprintf("SHA-256 %s  a.tar.gz  from https://host/a.tar.gz", right)

  # With its pin, the file is downloaded whole, and nothing else stays
  first <- file.path(tmp, "first", "a.tar.gz")
  res <- linux_helpers_call(python, "download", sent, first, right)
  expect_identical(res$status, 0L, info = paste(res$stderr, collapse = "\n"))
  expect_identical(res$stdout, c(logged, right))
  expect_identical(readBin(first, "raw", 100L), charToRaw("abc"))
  expect_identical(list.files(dirname(first), all.files = TRUE, no.. = TRUE), "a.tar.gz")

  # With another pin, the same file is downloaded, and the step ends and says why.
  # The file is renamed to a.tar.gz.bad, so that it is not used again
  second <- file.path(tmp, "second", "a.tar.gz")
  bad <- paste0(second, ".bad")
  res <- linux_helpers_call(python, "download", sent, second, wrong)
  expect_identical(res$status, 1L)
  expect_identical(res$stdout, logged)
  expect_match(paste(res$stderr, collapse = "\n"),
               sprintf("The SHA-256 of a.tar.gz is %s, but the pin is %s. The file is now %s, so that the next build downloads it again.",
                       right, wrong, bad), fixed = TRUE)
  expect_false(any(grepl("Traceback", res$stderr, fixed = TRUE)))
  expect_identical(list.files(dirname(second), all.files = TRUE, no.. = TRUE), "a.tar.gz.bad")
  expect_identical(readBin(bad, "raw", 100L), charToRaw("abc"))

  # The next build downloads the file again, instead of using the one that did not match
  writeBin(charToRaw("abd"), sent)
  res <- linux_helpers_call(python, "download", sent, second, wrong)
  expect_identical(res$status, 1L)
  expect_length(res$stdout, 1L)
  expect_match(res$stdout, "^SHA-256 [0-9a-f]{64}  a[.]tar[.]gz  from https://host/a[.]tar[.]gz$")
  expect_identical(readBin(bad, "raw", 100L), charToRaw("abd"))
})

test_that("download() ends the step when fewer bytes came than the server announced, and keeps no file at the path", {
  python <- linux_helpers_python()
  tmp <- build_test_scratch()
  sent <- file.path(tmp, "sent", "a.tar.gz")
  dir.create(dirname(sent))
  writeBin(charToRaw("abc"), sent)
  right <- "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
  logged <- sprintf("SHA-256 %s  a.tar.gz  from https://host/a.tar.gz", right)

  # The server announces 4 bytes and sends the 3 of the file
  path <- file.path(tmp, "short", "a.tar.gz")
  res <- linux_helpers_call(python, "download", sent, path, right, "4")
  expect_identical(res$status, 1L)
  expect_match(paste(res$stderr, collapse = "\n"),
               "Download incomplete (3 of 4 bytes): https://host/a.tar.gz", fixed = TRUE)
  expect_false(any(grepl("Traceback", res$stderr, fixed = TRUE)))
  expect_false(file.exists(path))

  # The next build downloads the file again, instead of using what came the first time
  res <- linux_helpers_call(python, "download", sent, path, right)
  expect_identical(res$status, 0L, info = paste(res$stderr, collapse = "\n"))
  expect_identical(res$stdout, c(logged, right))
  expect_identical(readBin(path, "raw", 100L), charToRaw("abc"))
})

test_that("fetch() downloads only from https addresses, and asks again only when the server fails", {
  python <- linux_helpers_python()
  url <- "https://host/a.tar.gz"

  # What the server sent, after one request
  res <- linux_helpers_call(python, "fetch", url)
  expect_identical(res$status, 0L, info = paste(res$stderr, collapse = "\n"))
  expect_identical(res$stdout, c("the file", "asked 1"))

  # An address that is not https ends the step before anything is asked
  res <- linux_helpers_call(python, "fetch", "http://host/a.tar.gz")
  expect_identical(res$status, 1L)
  expect_identical(res$stdout, "asked 0")
  expect_match(paste(res$stderr, collapse = "\n"), "Only https downloads: http://host/a.tar.gz", fixed = TRUE)

  # An address that does not exist (404) ends the step after one request, and a server
  # that fails (503) after three
  for (case in list(c("404", "asked 1"), c("503", "asked 3"))) {
    res <- linux_helpers_call(python, "fetch", url, case[[1]])
    expect_identical(res$status, 1L, info = case[[1]])
    expect_identical(res$stdout, case[[2]], info = case[[1]])
    expect_match(paste(res$stderr, collapse = "\n"),
                 sprintf("Download failed (HTTP Error %s: stand-in): %s", case[[1]], url),
                 fixed = TRUE, info = case[[1]])
    expect_false(any(grepl("Traceback", res$stderr, fixed = TRUE)), info = case[[1]])
  }
})
