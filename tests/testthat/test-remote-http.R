# The RAVE server's replies (R/remote-http.R): JSON bodies, and the
# X-RAVE-MAC header that signs a reply to a user the server knows.

test_that("remote_json() writes scalars, null for NULL and NA, and arrays for lists without names", {
  skip_if_not_installed("jsonlite")
  expect_identical(
    ravemanager:::remote_json(list(a = 1L, b = "x", c = NULL, d = NA, e = list("rave_session"), f = list())),
    "{\"a\":1,\"b\":\"x\",\"c\":null,\"d\":null,\"e\":[\"rave_session\"],\"f\":[]}"
  )
  expect_identical(ravemanager:::remote_json(list(ok = TRUE)), "{\"ok\":true}")
})

test_that("a reply is its status and JSON bytes, signed with the user's key and the request's nonce", {
  skip_if_not_installed("jsonlite")
  skip_if_not_installed("openssl")
  key <- as.raw(1:32)
  reply <- ravemanager:::remote_reply(200L, list(ok = TRUE), key = key, nonce = "bm9uY2U=")
  expect_identical(reply$status, 200L)
  expect_identical(reply$body, charToRaw("{\"ok\":true}"))
  expect_identical(reply$headers[["Content-Type"]], "application/json; charset=utf-8")
  expect_identical(
    reply$headers[["X-RAVE-MAC"]], ravemanager:::remote_reply_mac(key, "bm9uY2U=", 200L, "{\"ok\":true}")
  )
  # No key (a user the server does not know): not signed
  expect_null(ravemanager:::remote_reply(401L, list(ok = FALSE), nonce = "bm9uY2U=")$headers[["X-RAVE-MAC"]])
})

test_that("an error reply has its code and message, with its items as an array and other fields", {
  skip_if_not_installed("jsonlite")
  jsonlite <- asNamespace("jsonlite")
  reply <- ravemanager:::remote_error(401L, "clock", "The clocks differ.", server_time = "2026-12-16T15:00:00Z")
  expect_identical(reply$status, 401L)
  expect_identical(
    rawToChar(reply$body),
    "{\"error\":{\"code\":\"clock\",\"message\":\"The clocks differ.\",\"server_time\":\"2026-12-16T15:00:00Z\"}}"
  )
  items <- ravemanager:::remote_error(409L, "conflict", "The profile has problems:", items = "no library")
  expect_identical(jsonlite$fromJSON(rawToChar(items$body), simplifyVector = FALSE)$error$items, list("no library"))
})

test_that("the server's time is ISO 8601 in UTC", {
  expect_identical(ravemanager:::remote_utc_time(0), "1970-01-01T00:00:00Z")
  expect_identical(ravemanager:::remote_utc_time(1797454800), "2026-12-16T21:00:00Z")
})
