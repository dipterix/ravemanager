test_that("remote_safe_username and encrypted token round-trip work with 0600 permissions", {
  skip_if_not_macos()
  home <- cli_test_home()
  old <- Sys.getenv("RAVE_LAUNCHER2_HOME", unset = NA_character_)
  on.exit({
    if (is.na(old)) Sys.unsetenv("RAVE_LAUNCHER2_HOME") else Sys.setenv(RAVE_LAUNCHER2_HOME = old)
  }, add = TRUE)
  Sys.setenv(RAVE_LAUNCHER2_HOME = home)

  expect_equal(remote_safe_username("alice"), "alice")
  expect_equal(remote_safe_username("user_1"), "user__1")
  expect_equal(remote_safe_username("../bad"), "u_.._2Fbad")

  secret <- "rave_token_test_secret_xyz123"
  saved <- remote_store_save("alice", "lab", "https://lab.example.org:8443/", "userA", secret)
  expect_equal(saved$url, "https://lab.example.org:8443")

  tdir <- file.path(home, "tokens")
  key_file <- file.path(tdir, ".key")
  dcf_file <- file.path(tdir, "alice.dcf")
  expect_true(file.exists(key_file))
  expect_true(file.exists(dcf_file))
  expect_equal(as.character(file.info(tdir)$mode), "700")
  expect_equal(as.character(file.info(key_file)$mode), "600")
  expect_equal(as.character(file.info(dcf_file)$mode), "600")

  raw_text <- paste(readLines(dcf_file, warn = FALSE), collapse = "\n")
  expect_false(grepl(secret, raw_text, fixed = TRUE))
  expect_true(grepl("Remote.lab.Token: v1:", raw_text, fixed = TRUE))

  got <- remote_store_get("alice", "lab", include_token = TRUE)
  expect_equal(got$token, secret)
  expect_equal(got$remote_user, "userA")

  # Tampered token fails integrity check
  master <- remote_ensure_master_key(home)
  enc <- remote_encrypt_token(master, remote_safe_username("alice"), "lab", secret)
  parts <- strsplit(enc, ":", fixed = TRUE)[[1]]
  bad <- paste(parts[[1]], parts[[2]], paste(rep("0", 64), collapse = ""), sep = ":")
  expect_error(remote_decrypt_token(master, remote_safe_username("alice"), "lab", bad), "integrity")
  expect_error(remote_decrypt_token(master, remote_safe_username("bob"), "lab", enc), "integrity")

  expect_true(remote_store_delete("alice", "lab"))
  expect_false(file.exists(dcf_file))
})

test_that("remote_validate_url enforces HTTPS for non-loopback hosts", {
  expect_equal(remote_validate_url("https://lab.example.org:8443/"), "https://lab.example.org:8443")
  expect_equal(remote_validate_url("http://127.0.0.1:17283/"), "http://127.0.0.1:17283")
  expect_error(remote_validate_url("http://lab.example.org:17283"), "plain HTTP")
  expect_equal(
    remote_validate_url("http://lab.example.org:17283", insecure = TRUE),
    "http://lab.example.org:17283"
  )
})
