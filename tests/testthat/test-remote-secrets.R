# The secret interface (R/remote-secrets.R): one set of functions for every
# OS. For now its only store is a plain file, remote/secrets.dcf, so nothing
# asks the macOS keychain. Every test uses a scratch home.

# Runs `code` with RAVE_SECRET_STORE set to `value`, then puts it back
with_secret_store <- function(value, code) {
  old <- Sys.getenv("RAVE_SECRET_STORE", unset = NA)
  on.exit({
    if (is.na(old)) Sys.unsetenv("RAVE_SECRET_STORE") else Sys.setenv(RAVE_SECRET_STORE = old)
  }, add = TRUE)
  Sys.setenv(RAVE_SECRET_STORE = value)
  code
}

test_that("a secret goes in, comes back, and goes", {
  paths <- ravemanager:::launcher_paths(launcher_test_home())
  get <- function(service, account) ravemanager:::secret_get(service, account, paths = paths)
  expect_null(get("RAVE host user key", "lab-a:alice"))

  ravemanager:::secret_set("RAVE host user key", "lab-a:alice", "1;abc+/=", paths = paths)
  expect_identical(get("RAVE host user key", "lab-a:alice"), "1;abc+/=")
  # Set again: replaced, not added
  ravemanager:::secret_set("RAVE host user key", "lab-a:alice", "1;new", paths = paths)
  expect_identical(get("RAVE host user key", "lab-a:alice"), "1;new")

  ravemanager:::secret_set("RAVE host user key", "(no-group):bob", "1;bob", paths = paths)
  ravemanager:::secret_set("RAVE remote key", "lab-a:alice", "1;other service", paths = paths)
  expect_true(ravemanager:::secret_delete("RAVE host user key", "lab-a:alice", paths = paths))
  expect_null(get("RAVE host user key", "lab-a:alice"))
  # Already gone
  expect_false(ravemanager:::secret_delete("RAVE host user key", "lab-a:alice", paths = paths))
  # Other accounts and other services are left alone
  expect_identical(get("RAVE host user key", "(no-group):bob"), "1;bob")
  expect_identical(get("RAVE remote key", "lab-a:alice"), "1;other service")
})

test_that("the file store keeps Service, Account and Value in remote/secrets.dcf", {
  paths <- ravemanager:::launcher_paths(launcher_test_home())
  ravemanager:::secret_set("RAVE remote key", "10.0.0.5 lab-a:alice", "1;a;b", paths = paths)
  file <- file.path(paths$remote, "secrets.dcf")
  expect_true(file.exists(file))
  records <- read.dcf(file)
  expect_identical(colnames(records), c("Service", "Account", "Value"))
  expect_identical(unname(records[1, ]), c("RAVE remote key", "10.0.0.5 lab-a:alice", "1;a;b"))
})

test_that("the secret store is the file unless RAVE_SECRET_STORE names another, which stops", {
  expect_identical(with_secret_store("", ravemanager:::secret_backend()), "file")
  expect_identical(with_secret_store("file", ravemanager:::secret_backend()), "file")
  expect_error(
    with_secret_store("keychain", ravemanager:::secret_backend()),
    "keychain is not a secret store this version knows", fixed = TRUE
  )
  paths <- ravemanager:::launcher_paths(launcher_test_home())
  expect_error(
    with_secret_store("keychain", ravemanager:::secret_set("s", "a", "v", paths = paths)),
    "keychain is not a secret store this version knows", fixed = TRUE
  )
  # Nothing was written
  expect_false(file.exists(file.path(paths$remote, "secrets.dcf")))
})
