# The signing core of the launcher's RAVE server (R/remote-crypto.R): X25519
# keys and their text, HKDF, the text a request signs, and the MAC of a reply.

skip_if_not_installed("openssl")

hex <- function(x) paste(as.character(x), collapse = "")

test_that("HKDF gives RFC 5869's test case 1", {
  okm <- ravemanager:::remote_hkdf(
    ikm = rep(as.raw(0x0b), 22), salt = as.raw(0:12), info = as.raw(0xf0:0xf9), length = 42L
  )
  expect_identical(
    hex(okm),
    "3cb25f25faacd57a90434f64d0362f2a2d2d0a90cf1a5a4c5db02d56ecc4c5bf34007208d5b887185865"
  )
})

test_that("HMAC-SHA256 gives RFC 4231's test case 2, for text and for bytes", {
  expected <- "5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843"
  expect_identical(hex(ravemanager:::remote_hmac("Jefe", "what do ya want for nothing?")), expected)
  expect_identical(
    hex(ravemanager:::remote_hmac(charToRaw("Jefe"), charToRaw("what do ya want for nothing?"))),
    expected
  )
  expect_type(ravemanager:::remote_hmac("k", "x"), "raw")
})

test_that("a key text goes round, and other text is refused", {
  k <- ravemanager:::remote_keygen()
  expect_length(k$public, 32L)
  text <- ravemanager:::remote_key_text(k$public)
  expect_match(text, "^rave-key-1:[A-Za-z0-9+/]{43}=$")
  expect_identical(ravemanager:::remote_parse_key(text), k$public)
  # Spaces and line breaks a mail or a chat added are ignored
  expect_identical(ravemanager:::remote_parse_key(paste0("  ", text, "\n")), k$public)
  bad <- c("", "rave-key-1:", sub("rave-key-1", "rave-key-2", text, fixed = TRUE),
           "rave-key-1:abc", substr(text, 1, 40), paste0(text, "AAAA"))
  for (x in bad) {
    expect_error(ravemanager:::remote_parse_key(x), "not a RAVE key", info = x)
  }
})

test_that("both sides derive the same keys, and another IP or user gives others", {
  server <- ravemanager:::remote_keygen()
  client <- ravemanager:::remote_keygen()
  z1 <- ravemanager:::remote_shared(client$private, server$public)
  z2 <- ravemanager:::remote_shared(server$private, client$public)
  expect_identical(z1, z2)
  expect_length(z1, 32L)
  k <- ravemanager:::remote_user_key(z1, "10.0.0.5", "lab-a:alice")
  expect_length(k, 32L)
  expect_identical(k, ravemanager:::remote_user_key(z2, "10.0.0.5", "lab-a:alice"))
  expect_false(identical(k, ravemanager:::remote_user_key(z1, "10.0.0.6", "lab-a:alice")))
  expect_false(identical(k, ravemanager:::remote_user_key(z1, "10.0.0.5", "lab-a:bob")))
  client_text <- ravemanager:::remote_b64(client$public)
  p <- ravemanager:::remote_pair_key(z1, "10.0.0.5", "lab-a:alice", client_text)
  expect_identical(p, ravemanager:::remote_pair_key(z2, "10.0.0.5", "lab-a:alice", client_text))
  expect_false(identical(p, k))
  # A third key pair cannot make either side's key
  other <- ravemanager:::remote_keygen()
  expect_false(identical(ravemanager:::remote_shared(other$private, server$public), z1))
})

test_that("a private key survives its text", {
  k <- ravemanager:::remote_keygen()
  text <- ravemanager:::remote_private_text(k$private)
  expect_type(text, "character")
  expect_length(text, 1L)
  back <- ravemanager:::remote_read_private(text)
  expect_identical(ravemanager:::remote_public_raw(back), k$public)
  expect_identical(ravemanager:::remote_public_raw(k$private), k$public)
  expect_identical(
    ravemanager:::remote_public_raw(ravemanager:::remote_pubkey(k$public)), k$public
  )
})

test_that("base64 goes round, and text that is not base64 is NULL", {
  x <- as.raw(c(0, 1, 254, 255, 128))
  expect_identical(ravemanager:::remote_unb64(ravemanager:::remote_b64(x)), x)
  expect_null(ravemanager:::remote_unb64("not base64!"))
  expect_null(ravemanager:::remote_unb64(NA_character_))
  expect_null(ravemanager:::remote_unb64(NULL))
})

test_that("the signed text has eight lines and drops the query's question mark", {
  text <- ravemanager:::remote_signed_text(
    "get", "/api/v1/jobs", "?a=1", "10.0.0.5", 1765900000, "bm9uY2U=", ""
  )
  expect_identical(strsplit(text, "\n", fixed = TRUE)[[1]], c(
    "RAVE-API-1", "GET", "/api/v1/jobs", "a=1", "10.0.0.5", "1765900000", "bm9uY2U=",
    "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
  ))
  # A body as text and as bytes sign alike; no body is an empty one
  expect_identical(
    ravemanager:::remote_signed_text("POST", "/x", "", "ip", 1, "n", "{}"),
    ravemanager:::remote_signed_text("POST", "/x", "", "ip", 1, "n", charToRaw("{}"))
  )
  expect_identical(
    ravemanager:::remote_signed_text("POST", "/x", NULL, "ip", 1, "n", NULL),
    ravemanager:::remote_signed_text("POST", "/x", "", "ip", 1, "n", raw())
  )
})

test_that("a change to method, path, query, ip, time, nonce or body changes the MAC", {
  key <- as.raw(1:32)
  args <- list(
    method = "POST", path = "/api/v1/jobs", query = "", ip = "10.0.0.5",
    time = 1765900000, nonce = "bm9uY2U=", body = "{\"type\":\"rave_session\"}"
  )
  mac <- function(a, k = key) ravemanager:::remote_hmac(k, do.call(ravemanager:::remote_signed_text, a))
  base <- mac(args)
  changes <- list(
    method = "GET", path = "/api/v1/me", query = "a=1", ip = "10.0.0.6",
    time = 1765900001, nonce = "bm9uY2U9", body = "{}"
  )
  for (name in names(changes)) {
    changed <- args
    changed[[name]] <- changes[[name]]
    expect_false(identical(mac(changed), base), info = name)
  }
  expect_false(identical(mac(args, rev(key)), base))
})

test_that("an Authorization header goes round, quotes included", {
  fields <- c(user = "(no-group):bob", time = "1765900000", nonce = "a+b/c=", mac = "x")
  header <- ravemanager:::remote_auth_header("RAVE-HMAC-SHA256", fields)
  expect_identical(
    header,
    "RAVE-HMAC-SHA256 user=\"(no-group):bob\", time=\"1765900000\", nonce=\"a+b/c=\", mac=\"x\""
  )
  parsed <- ravemanager:::remote_parse_auth(header)
  expect_identical(parsed$scheme, "RAVE-HMAC-SHA256")
  expect_identical(parsed$fields, fields)
  # Not ours: another scheme without fields, nothing at all
  expect_null(ravemanager:::remote_parse_auth("Basic abc"))
  expect_null(ravemanager:::remote_parse_auth(""))
  expect_null(ravemanager:::remote_parse_auth(NULL))
  # A value that would break the header is refused
  expect_error(ravemanager:::remote_auth_header("RAVE-PAIR", c(user = "a\"b")), "cannot be sent")
})

test_that("a reply MAC checks status, nonce and body", {
  key <- as.raw(1:32)
  mac <- ravemanager:::remote_reply_mac(key, "n", 200, "{}")
  same <- ravemanager:::remote_reply_mac(key, "n", 200L, charToRaw("{}"))
  expect_true(ravemanager:::remote_mac_equal(mac, same))
  expect_false(ravemanager:::remote_mac_equal(mac, ravemanager:::remote_reply_mac(key, "n", 201, "{}")))
  expect_false(ravemanager:::remote_mac_equal(mac, ravemanager:::remote_reply_mac(key, "m", 200, "{}")))
  expect_false(ravemanager:::remote_mac_equal(mac, ravemanager:::remote_reply_mac(key, "n", 200, "{ }")))
  expect_false(ravemanager:::remote_mac_equal(mac, "not base64!"))
  expect_false(ravemanager:::remote_mac_equal(mac, ""))
  expect_false(ravemanager:::remote_mac_equal(NULL, mac))
})

test_that("a fingerprint is four groups of four hex digits of the key's SHA-256", {
  # SHA-256 of the bytes 0 to 31 begins 630dcd2966c43366
  expect_identical(ravemanager:::remote_fingerprint(as.raw(0:31)), "630d-cd29-66c4-3366")
})

test_that("a nonce is 16 random bytes in base64, new each time", {
  a <- ravemanager:::remote_nonce()
  b <- ravemanager:::remote_nonce()
  expect_match(a, "^[A-Za-z0-9+/]{22}==$")
  expect_false(identical(a, b))
})
