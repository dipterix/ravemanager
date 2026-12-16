# The signing core of the launcher's RAVE server and of `rave remote`: X25519
# key pairs and the text that carries a public key, HKDF (RFC 5869) on
# HMAC-SHA256, the text a request signs, and the MAC of a reply. Both sides
# derive their keys from X25519(client key, user key), so no private key and
# no copied key ever travels. openssl is reached through asNamespace():
# DESCRIPTION does not declare it, and RAVE's library always has it.
# Internal; inst/launcher/REMOTE-API.md describes the protocol.

# The DER that wraps a raw X25519 public key (SubjectPublicKeyInfo, OID
# 1.3.101.110): these 12 bytes, then the 32 bytes of the key
remote_x25519_prefix <- as.raw(c(0x30, 0x2a, 0x30, 0x05, 0x06, 0x03, 0x2b, 0x65, 0x6e, 0x03, 0x21, 0x00))

# How the text of a user key begins (the key the server user copies)
remote_key_prefix <- "rave-key-1:"

# `x` as bytes: bytes as they are, one string as its UTF-8 bytes, NULL as none
remote_bytes <- function(x) {
  if (is.null(x)) {
    return(raw())
  }
  if (is.raw(x)) {
    return(x)
  }
  x <- as.character(x)
  if (length(x) != 1 || is.na(x)) {
    stop("expected one string or bytes", call. = FALSE)
  }
  charToRaw(enc2utf8(x))
}

# HMAC-SHA256 of `data` with `key` (each bytes or one string), as 32 bytes
remote_hmac <- function(key, data) {
  openssl <- asNamespace("openssl")
  as.raw(unclass(openssl$sha256(remote_bytes(data), key = remote_bytes(key))))
}

# The hex SHA-256 of `body` (bytes, one string, or NULL for none)
remote_body_hash <- function(body) {
  openssl <- asNamespace("openssl")
  paste(as.character(openssl$sha256(remote_bytes(body))), collapse = "")
}

# HKDF with SHA-256 (RFC 5869): `length` bytes from the input key material
# `ikm`, with `salt` (no salt: 32 zero bytes) and `info`
remote_hkdf <- function(ikm, salt, info, length = 32L) {
  salt <- remote_bytes(salt)
  if (!length(salt)) {
    salt <- raw(32)
  }
  prk <- remote_hmac(salt, remote_bytes(ikm))
  info <- remote_bytes(info)
  out <- raw()
  block <- raw()
  i <- 0L
  while (length(out) < length) {
    i <- i + 1L
    block <- remote_hmac(prk, c(block, info, as.raw(i)))
    out <- c(out, block)
  }
  out[seq_len(length)]
}

# Bytes as base64 (no line breaks)
remote_b64 <- function(x) {
  openssl <- asNamespace("openssl")
  openssl$base64_encode(remote_bytes(x))
}

# The bytes of base64 text, or NULL when `text` is not one string of base64
remote_unb64 <- function(text) {
  if (!is.character(text) || length(text) != 1 || is.na(text) ||
      !grepl("^[A-Za-z0-9+/]*={0,2}$", text) || nchar(text) %% 4L != 0L) {
    return(NULL)
  }
  if (!nzchar(text)) {
    return(raw())
  }
  openssl <- asNamespace("openssl")
  tryCatch(as.raw(openssl$base64_decode(text)), error = function(e) NULL)
}

# A new X25519 key pair: list(private = the openssl key, public = its 32
# bytes)
remote_keygen <- function() {
  openssl <- asNamespace("openssl")
  key <- openssl$x25519_keygen()
  list(private = key, public = remote_public_raw(key))
}

# The 32 bytes of the public half of an X25519 key (a private key or a public
# one): the last 32 bytes of its DER
remote_public_raw <- function(key) {
  openssl <- asNamespace("openssl")
  public <- if (inherits(key, "pubkey")) key else key$pubkey
  der <- as.raw(openssl$write_der(public))
  der[(length(der) - 31L):length(der)]
}

# An X25519 public key, as openssl's, from its 32 bytes
remote_pubkey <- function(raw32) {
  if (!is.raw(raw32) || length(raw32) != 32L) {
    stop("an X25519 public key is 32 bytes", call. = FALSE)
  }
  openssl <- asNamespace("openssl")
  openssl$read_pubkey(c(remote_x25519_prefix, raw32), der = TRUE)
}

# A private key as text to save (base64 of its DER), and back
remote_private_text <- function(key) {
  openssl <- asNamespace("openssl")
  remote_b64(as.raw(openssl$write_der(key)))
}

remote_read_private <- function(text) {
  der <- remote_unb64(text)
  if (!length(der)) {
    stop("That is not a saved RAVE key.", call. = FALSE)
  }
  openssl <- asNamespace("openssl")
  openssl$read_key(der, der = TRUE)
}

# The text of a user key, the one the server user copies:
# rave-key-1:<base64 of its 32 bytes>
remote_key_text <- function(raw32) {
  paste0(remote_key_prefix, remote_b64(raw32))
}

# The 32 bytes of a user key's text; spaces and line breaks (a mail or a chat
# may add them) are ignored. Other text stops with what a key looks like.
remote_parse_key <- function(text) {
  bad <- function() {
    stop("That is not a RAVE key: it starts with rave-key-1: followed by 44 characters.", call. = FALSE)
  }
  if (!is.character(text) || length(text) != 1 || is.na(text)) {
    bad()
  }
  text <- gsub("[[:space:]]", "", text)
  if (!startsWith(text, remote_key_prefix)) {
    bad()
  }
  key <- remote_unb64(substring(text, nchar(remote_key_prefix) + 1L))
  if (length(key) != 32L) {
    bad()
  }
  key
}

# What both sides show of a key, to compare by eye: the first 16 hex digits
# of its SHA-256, in four groups of four
remote_fingerprint <- function(raw32) {
  hex <- remote_body_hash(raw32)
  paste(substring(hex, c(1L, 5L, 9L, 13L), c(4L, 8L, 12L, 16L)), collapse = "-")
}

# X25519 of a private key and a peer's public key (its 32 bytes): the 32
# bytes both sides of a pair compute alike
remote_shared <- function(private, peer_raw32) {
  openssl <- asNamespace("openssl")
  as.raw(openssl$ec_dh(private, remote_pubkey(peer_raw32)))
}

# The key a handshake is signed with, from the shared secret, the server's
# address, the user (<group>:<name>) and the client's public key as base64
remote_pair_key <- function(shared, ip, user, client_public) {
  remote_hkdf(shared, "rave-pair-1", paste(ip, user, client_public, sep = "\n"))
}

# The key every later request and reply of that user at that address is
# signed with
remote_user_key <- function(shared, ip, user) {
  remote_hkdf(shared, "rave-request-1", paste(ip, user, sep = "\n"))
}

# The text a request signs, one item per line: RAVE-API-1, the method (upper
# case), the path, the query (without a leading "?"; none is ""), the
# server's address, the time (seconds since 1970), the nonce and the hex
# SHA-256 of the body
remote_signed_text <- function(method, path, query, ip, time, nonce, body) {
  query <- if (length(query) != 1 || is.na(query)) "" else sub("^[?]", "", as.character(query))
  paste(c(
    "RAVE-API-1", toupper(as.character(method)), as.character(path), query, as.character(ip),
    sprintf("%.0f", as.numeric(time)), as.character(nonce), remote_body_hash(body)
  ), collapse = "\n")
}

# A new nonce: 16 random bytes as base64
remote_nonce <- function() {
  openssl <- asNamespace("openssl")
  remote_b64(openssl$rand_bytes(16))
}

# An Authorization header: `scheme`, then each field as name="value",
# separated by ", ". A value with a quote, a backslash or a line break would
# break the header, and stops.
remote_auth_header <- function(scheme, fields) {
  values <- as.character(fields)
  if (anyNA(values) || any(grepl("[\"\\\r\n]", values))) {
    stop("A value with quotes, backslashes or line breaks cannot be sent in a RAVE header.", call. = FALSE)
  }
  paste0(scheme, " ", paste0(names(fields), "=\"", values, "\"", collapse = ", "))
}

# An Authorization header as list(scheme, fields), the fields a named
# character vector in the header's order; NULL when it is not one of ours
# (no scheme, or no name="value" field)
remote_parse_auth <- function(text) {
  if (!is.character(text) || length(text) != 1 || is.na(text)) {
    return(NULL)
  }
  text <- trimws(text)
  scheme <- sub("[[:space:]].*$", "", text)
  rest <- if (grepl("[[:space:]]", text)) sub("^[^[:space:]]+[[:space:]]+", "", text) else ""
  pattern <- "([A-Za-z_]+)=\"([^\"]*)\""
  hits <- regmatches(rest, gregexpr(pattern, rest))[[1]]
  if (!nzchar(scheme) || !length(hits)) {
    return(NULL)
  }
  fields <- sub(pattern, "\\2", hits)
  names(fields) <- sub(pattern, "\\1", hits)
  list(scheme = scheme, fields = fields)
}

# The MAC of a reply (its X-RAVE-MAC header), as base64: HMAC of
# "RAVE-API-1-REPLY\n<nonce>\n<status>\n<hex SHA-256 of the body>", the
# nonce being the request's
remote_reply_mac <- function(key, nonce, status, body) {
  text <- paste(
    "RAVE-API-1-REPLY", as.character(nonce), sprintf("%d", as.integer(status)), remote_body_hash(body),
    sep = "\n"
  )
  remote_b64(remote_hmac(key, text))
}

# Whether two MACs (base64) are the same bytes. Every byte is compared, so
# the time it takes does not tell where they differ. Text that is not base64,
# or no MAC, is never equal.
remote_mac_equal <- function(a, b) {
  x <- remote_unb64(a)
  y <- remote_unb64(b)
  if (!length(x) || !length(y) || length(x) != length(y)) {
    return(FALSE)
  }
  sum(as.integer(xor(x, y))) == 0L
}
