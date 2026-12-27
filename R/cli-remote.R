# `rave remote`: client CLI for talking to remote RAVE launcher 2 hosts via
# `/api/v1/...` REST endpoints, backed by encrypted 0600 per-user DCF token
# files in `<launcher2_home>/tokens/` (matching inst/launcher2/launcher/tokens.py).
#
# Base R + jsonlite + openssl + curl. openssl is the program
# (openssl_program(), R/system-helpers.R), or the R package of that name where
# there is no such program, as on Windows; curl is a program (curl_program()).
# Internal.

remote_name_pattern <- "^[A-Za-z0-9][A-Za-z0-9_-]{0,63}$"

# Filesystem-safe stem matching launcher/tokens.py safe_username() byte-for-byte
remote_safe_username <- function(username) {
  text <- trimws(as.character(username %||% ""))
  if (!nzchar(text)) {
    stop("Username must not be empty.", call. = FALSE)
  }
  bytes <- charToRaw(enc2utf8(text))
  out <- character(length(bytes))
  for (i in seq_along(bytes)) {
    b <- as.integer(bytes[[i]])
    ch <- rawToChar(bytes[[i]])
    if (grepl("^[A-Za-z0-9.-]$", ch)) {
      out[[i]] <- ch
    } else if (identical(ch, "_")) {
      out[[i]] <- "__"
    } else {
      out[[i]] <- sprintf("_%02X", b)
    }
  }
  stem <- paste0(out, collapse = "")
  if (startsWith(stem, ".") || stem %in% c("", ".", "..")) {
    stem <- paste0("u_", stem)
  }
  stem
}

remote_tokens_dir <- function(home = launcher2_home()) {
  file.path(home, "tokens")
}

remote_hex_to_raw <- function(hex) {
  hex <- tolower(trimws(as.character(hex)))
  if (nchar(hex) %% 2L != 0L || !grepl("^[0-9a-f]*$", hex)) {
    stop("Invalid hexadecimal string.", call. = FALSE)
  }
  n <- nchar(hex) %/% 2L
  if (n == 0L) {
    return(raw(0))
  }
  idx <- seq.int(1L, nchar(hex), by = 2L)
  as.raw(strtoi(substring(hex, idx, idx + 1L), base = 16L))
}

remote_raw_to_hex <- function(x) {
  paste0(sprintf("%02x", as.integer(x)), collapse = "")
}

# The R package openssl
remote_openssl_package <- function() {
  tryCatch(asNamespace("openssl"), error = function(e) {
    stop("openssl is not available.", call. = FALSE)
  })
}

# SHA-256 of raw vector using openssl dgst -sha256 -binary (no secrets on CLI),
# or the R package openssl when there is no openssl program
remote_sha256_raw <- function(data_raw, openssl = openssl_program()) {
  if (!nzchar(openssl)) {
    return(as.raw(unclass(remote_openssl_package()$sha256(data_raw))))
  }
  in_file <- tempfile("rave-sha-in-")
  out_file <- tempfile("rave-sha-out-")
  on.exit(unlink(c(in_file, out_file)), add = TRUE)
  file.create(in_file, out_file)
  Sys.chmod(c(in_file, out_file), "0600", use_umask = FALSE)
  writeBin(data_raw, in_file)
  status <- suppressWarnings(system2(
    openssl, c("dgst", "-sha256", "-binary", "-out", out_file, in_file),
    stdout = FALSE, stderr = FALSE
  ))
  if (!identical(as.integer(status), 0L)) {
    stop("openssl dgst -sha256 failed.", call. = FALSE)
  }
  readBin(out_file, what = "raw", n = 64L)
}

# RFC 2104 HMAC-SHA256 in base R + remote_sha256_raw() (zero key bytes in CLI args)
remote_hmac_sha256_raw <- function(key_raw, msg_raw) {
  block_size <- 64L
  if (length(key_raw) > block_size) {
    key_raw <- remote_sha256_raw(key_raw)
  }
  if (length(key_raw) < block_size) {
    key_raw <- c(key_raw, raw(block_size - length(key_raw)))
  }
  ipad <- xor(key_raw, as.raw(rep(0x36L, block_size)))
  opad <- xor(key_raw, as.raw(rep(0x5cL, block_size)))
  inner <- remote_sha256_raw(c(ipad, msg_raw))
  remote_sha256_raw(c(opad, inner))
}

remote_constant_time_equal <- function(a, b) {
  ra <- charToRaw(enc2utf8(as.character(a)))
  rb <- charToRaw(enc2utf8(as.character(b)))
  if (length(ra) != length(rb)) {
    return(FALSE)
  }
  diff <- 0L
  for (i in seq_along(ra)) {
    diff <- bitwOr(diff, bitwXor(as.integer(ra[[i]]), as.integer(rb[[i]])))
  }
  diff == 0L
}

remote_ensure_tokens_dir <- function(home = launcher2_home()) {
  dir_path <- remote_tokens_dir(home)
  if (!dir.exists(dir_path)) {
    dir.create(dir_path, recursive = TRUE, showWarnings = FALSE, mode = "0700")
  }
  Sys.chmod(dir_path, "0700", use_umask = FALSE)
  dir_path
}

remote_write_0600 <- function(path, text) {
  dir_path <- dirname(path)
  if (!dir.exists(dir_path)) {
    dir.create(dir_path, recursive = TRUE, showWarnings = FALSE, mode = "0700")
  }
  tmp <- file.path(dir_path, sprintf(".%s.%d.%06d.tmp", basename(path), Sys.getpid(), sample.int(999999L, 1L)))
  ok <- FALSE
  on.exit(if (!ok && file.exists(tmp)) unlink(tmp), add = TRUE)
  file.create(tmp)
  Sys.chmod(tmp, "0600", use_umask = FALSE)
  con <- file(tmp, open = "wb")
  tryCatch({
    writeBin(charToRaw(enc2utf8(text)), con)
  }, finally = close(con))
  Sys.chmod(tmp, "0600", use_umask = FALSE)
  if (!replace_file(tmp, path)) {
    stop(sprintf("Could not replace %s.", path), call. = FALSE)
  }
  Sys.chmod(path, "0600", use_umask = FALSE)
  ok <- TRUE
  invisible(path)
}

remote_ensure_master_key <- function(home = launcher2_home()) {
  dir_path <- remote_ensure_tokens_dir(home)
  key_path <- file.path(dir_path, ".key")
  if (!file.exists(key_path)) {
    openssl <- openssl_program()
    raw_hex <- if (nzchar(openssl)) {
      trimws(paste(suppressWarnings(system2(
        openssl, c("rand", "-hex", "32"), stdout = TRUE, stderr = FALSE
      )), collapse = ""))
    } else {
      remote_raw_to_hex(remote_openssl_package()$rand_bytes(32L))
    }
    if (!grepl("^[0-9a-f]{64}$", tolower(raw_hex))) {
      stop("Could not generate token master key.", call. = FALSE)
    }
    remote_write_0600(key_path, paste0(tolower(raw_hex), "\n"))
  }
  key_hex <- tolower(trimws(paste(readLines(key_path, warn = FALSE), collapse = "")))
  if (!grepl("^[0-9a-f]{64}$", key_hex)) {
    stop("Token master key is malformed.", call. = FALSE)
  }
  key_hex
}

# A token is saved as `<format>:<base64>:<check>`, as launcher/tokens.py reads
# and writes it: encrypted, then authenticated with HMAC-SHA256 of
# "<format>:<user>:<server>:<base64>". The formats (remote_token_format() is
# the one that is written; both are read):
# - v1: AES-256-CBC with a PBKDF2 password, by the openssl program
#   (remote_aes_encrypt());
# - v2: a random nonce of 16 bytes, then the token XOR a key stream of
#   HMAC-SHA256 blocks (remote_key_stream()), which needs no program.

# The key of one server's token for one `use`: "enc" (v1's password, its hex
# digits), "stream" (v2) or "mac" (the check)
remote_derive_key <- function(master_key_hex, use, safe_user, remote_name) {
  remote_hmac_sha256_raw(
    remote_hex_to_raw(master_key_hex),
    charToRaw(enc2utf8(sprintf("%s:%s:%s", use, safe_user, remote_name)))
  )
}

# The check of a saved token
remote_token_check <- function(master_key_hex, format, safe_user, remote_name, body) {
  key <- remote_derive_key(master_key_hex, "mac", safe_user, remote_name)
  text <- sprintf("%s:%s:%s:%s", format, safe_user, remote_name, body)
  remote_raw_to_hex(remote_hmac_sha256_raw(key, charToRaw(enc2utf8(text))))
}

# The first `n` bytes of v2's key stream: the blocks HMAC-SHA256(key, nonce +
# <number of the block, from 0, as 4 bytes, the highest first>)
remote_key_stream <- function(key, nonce, n) {
  blocks <- lapply(seq_len(ceiling(n / 32)) - 1L, function(i) {
    remote_hmac_sha256_raw(key, c(nonce, writeBin(i, raw(), size = 4L, endian = "big")))
  })
  unlist(blocks)[seq_len(n)]
}

# The token `plaintext` of the server `remote_name` as it is saved. `nonce` is
# v2's; a test gives its own.
remote_encrypt_token <- function(master_key_hex, safe_user, remote_name, plaintext,
                                 format = remote_token_format(), nonce = NULL) {
  plaintext <- as.character(plaintext %||% "")
  if (!nzchar(plaintext)) {
    stop("Token must not be empty.", call. = FALSE)
  }
  if (identical(format, "v2")) {
    openssl <- remote_openssl_package()
    if (is.null(nonce)) {
      nonce <- as.raw(openssl$rand_bytes(16L))
    }
    token <- charToRaw(enc2utf8(plaintext))
    key <- remote_derive_key(master_key_hex, "stream", safe_user, remote_name)
    body <- openssl$base64_encode(c(nonce, xor(token, remote_key_stream(key, nonce, length(token)))))
  } else {
    key <- remote_derive_key(master_key_hex, "enc", safe_user, remote_name)
    body <- remote_aes_encrypt(remote_raw_to_hex(key), plaintext)
  }
  sprintf("%s:%s:%s", format, body, remote_token_check(master_key_hex, format, safe_user, remote_name, body))
}

# The token saved as `encoded` (remote_encrypt_token()); stops when it was
# changed, or saved for another user or server
remote_decrypt_token <- function(master_key_hex, safe_user, remote_name, encoded) {
  parts <- strsplit(trimws(as.character(encoded %||% "")), ":", fixed = TRUE)[[1]]
  if (length(parts) != 3L || !parts[[1]] %in% c("v1", "v2") || !nzchar(parts[[2]]) || !nzchar(parts[[3]])) {
    stop("Encrypted token format is invalid.", call. = FALSE)
  }
  format <- parts[[1]]
  body <- parts[[2]]
  expected <- remote_token_check(master_key_hex, format, safe_user, remote_name, body)
  if (!remote_constant_time_equal(tolower(parts[[3]]), expected)) {
    stop("Encrypted token integrity check failed.", call. = FALSE)
  }
  if (identical(format, "v1")) {
    key <- remote_derive_key(master_key_hex, "enc", safe_user, remote_name)
    return(remote_aes_decrypt(remote_raw_to_hex(key), body))
  }
  bytes <- remote_openssl_package()$base64_decode(body)
  if (length(bytes) <= 16L) {
    stop("Could not decrypt token.", call. = FALSE)
  }
  token <- bytes[-(1:16)]
  key <- remote_derive_key(master_key_hex, "stream", safe_user, remote_name)
  rawToChar(xor(token, remote_key_stream(key, bytes[1:16], length(token))))
}

# AES-256-CBC of `plaintext` with the password `password`, as one line of
# base64, by the openssl program. The password goes through an environment
# variable, never the command line.
remote_aes_encrypt <- function(password, plaintext) {
  openssl <- openssl_program()
  if (!nzchar(openssl)) {
    stop("openssl is not available.", call. = FALSE)
  }
  in_file <- tempfile("rave-tok-in-")
  out_file <- tempfile("rave-tok-out-")
  on.exit(unlink(c(in_file, out_file)), add = TRUE)
  file.create(in_file, out_file)
  Sys.chmod(c(in_file, out_file), "0600", use_umask = FALSE)
  writeBin(charToRaw(enc2utf8(plaintext)), in_file)

  old_pass <- Sys.getenv("RAVE_TOKEN_PASS", unset = NA_character_)
  on.exit({
    if (is.na(old_pass)) Sys.unsetenv("RAVE_TOKEN_PASS") else Sys.setenv(RAVE_TOKEN_PASS = old_pass)
  }, add = TRUE)
  Sys.setenv(RAVE_TOKEN_PASS = password)

  status <- suppressWarnings(system2(
    openssl,
    c("enc", "-aes-256-cbc", "-pbkdf2", "-iter", "10000", "-salt",
      "-pass", "env:RAVE_TOKEN_PASS", "-base64", "-A",
      "-in", in_file, "-out", out_file),
    stdout = FALSE, stderr = FALSE
  ))
  if (!identical(as.integer(status), 0L)) {
    stop("Could not encrypt token.", call. = FALSE)
  }
  trimws(paste(readLines(out_file, warn = FALSE), collapse = ""))
}

# What remote_aes_encrypt() made `base64` from
remote_aes_decrypt <- function(password, base64) {
  openssl <- openssl_program()
  if (!nzchar(openssl)) {
    stop("openssl is not available.", call. = FALSE)
  }
  in_file <- tempfile("rave-tok-in-")
  out_file <- tempfile("rave-tok-out-")
  on.exit(unlink(c(in_file, out_file)), add = TRUE)
  file.create(in_file, out_file)
  Sys.chmod(c(in_file, out_file), "0600", use_umask = FALSE)
  writeBin(charToRaw(base64), in_file)

  old_pass <- Sys.getenv("RAVE_TOKEN_PASS", unset = NA_character_)
  on.exit({
    if (is.na(old_pass)) Sys.unsetenv("RAVE_TOKEN_PASS") else Sys.setenv(RAVE_TOKEN_PASS = old_pass)
  }, add = TRUE)
  Sys.setenv(RAVE_TOKEN_PASS = password)

  status <- suppressWarnings(system2(
    openssl,
    c("enc", "-d", "-aes-256-cbc", "-pbkdf2", "-iter", "10000", "-salt",
      "-pass", "env:RAVE_TOKEN_PASS", "-base64", "-A",
      "-in", in_file, "-out", out_file),
    stdout = FALSE, stderr = FALSE
  ))
  if (!identical(as.integer(status), 0L)) {
    stop("Could not decrypt token.", call. = FALSE)
  }
  raw_bytes <- readBin(out_file, what = "raw", n = max(1L, file.info(out_file)$size))
  rawToChar(raw_bytes)
}

# ---- Per-user 0600 DCF store ------------------------------------------------

remote_dcf_read <- function(path) {
  if (!file.exists(path)) {
    return(character())
  }
  lines <- readLines(path, warn = FALSE, encoding = "UTF-8")
  fields <- character()
  current <- NA_character_
  for (line in lines) {
    line <- sub("\r$", "", line)
    if (!nzchar(trimws(line)) || startsWith(line, "#")) {
      next
    }
    if (startsWith(line, " ") || startsWith(line, "\t")) {
      if (!is.na(current)) {
        fields[[current]] <- paste0(fields[[current]], "\n", trimws(line))
      }
      next
    }
    pos <- regexpr(":", line, fixed = TRUE)
    if (pos < 2L) {
      current <- NA_character_
      next
    }
    name <- trimws(substr(line, 1L, pos - 1L))
    val <- trimws(substr(line, pos + 1L, nchar(line)))
    if (nzchar(name)) {
      current <- name
      fields[[name]] <- val
    }
  }
  fields
}

remote_dcf_format <- function(fields) {
  if (!length(fields)) {
    return("")
  }
  lines <- vapply(names(fields), function(name) {
    val <- as.character(fields[[name]])
    if (grepl("[\r\n]", val)) {
      stop(sprintf("%s must be one line.", name), call. = FALSE)
    }
    if (nzchar(val)) paste0(name, ": ", val) else paste0(name, ":")
  }, "")
  paste0(paste(lines, collapse = "\n"), "\n")
}

remote_store_path <- function(username, home = launcher2_home()) {
  file.path(remote_tokens_dir(home), paste0(remote_safe_username(username), ".dcf"))
}

remote_store_names <- function(fields) {
  keys <- names(fields)
  out <- character()
  for (k in keys) {
    if (!startsWith(k, "Remote.")) next
    parts <- strsplit(k, ".", fixed = TRUE)[[1]]
    if (length(parts) == 3L && grepl(remote_name_pattern, parts[[2]]) && !(parts[[2]] %in% out)) {
      out <- c(out, parts[[2]])
    }
  }
  out
}

remote_store_list <- function(username, home = launcher2_home()) {
  fields <- remote_dcf_read(remote_store_path(username, home))
  names <- remote_store_names(fields)
  lapply(names, function(name) {
    p <- paste0("Remote.", name, ".")
    getf <- function(k, default = "") if (k %in% names(fields)) unname(fields[[k]]) else default
    list(
      name = name,
      url = getf(paste0(p, "URL")),
      remote_user = getf(paste0(p, "RemoteUser")),
      insecure = identical(tolower(getf(paste0(p, "Insecure"), "no")), "yes"),
      has_token = nzchar(getf(paste0(p, "Token")))
    )
  })
}

remote_store_get <- function(username, name, include_token = FALSE, home = launcher2_home()) {
  if (!grepl(remote_name_pattern, name)) {
    return(NULL)
  }
  fields <- remote_dcf_read(remote_store_path(username, home))
  p <- paste0("Remote.", name, ".")
  if (!(paste0(p, "URL") %in% names(fields))) {
    return(NULL)
  }
  getf <- function(k, default = "") if (k %in% names(fields)) unname(fields[[k]]) else default
  row <- list(
    name = name,
    url = getf(paste0(p, "URL")),
    remote_user = getf(paste0(p, "RemoteUser")),
    insecure = identical(tolower(getf(paste0(p, "Insecure"), "no")), "yes"),
    has_token = nzchar(getf(paste0(p, "Token")))
  )
  if (isTRUE(include_token)) {
    enc <- getf(paste0(p, "Token"))
    row$token <- if (nzchar(enc)) {
      master <- remote_ensure_master_key(home)
      remote_decrypt_token(master, remote_safe_username(username), name, enc)
    } else {
      ""
    }
  }
  row
}

remote_store_save <- function(username, name, url, remote_user = "", token = NULL,
                              insecure = FALSE, home = launcher2_home()) {
  if (!grepl(remote_name_pattern, name)) {
    stop("Remote name must start with a letter or digit and hold only letters, digits, hyphens and underscores.",
         call. = FALSE)
  }
  url <- sub("/+$", "", trimws(as.character(url %||% "")))
  if (!nzchar(url)) {
    stop("Remote URL must not be empty.", call. = FALSE)
  }
  path <- remote_store_path(username, home)
  fields <- remote_dcf_read(path)
  if (!length(fields)) {
    fields <- c(Version = "1", User = username)
  }
  p <- paste0("Remote.", name, ".")
  existing_enc <- if (paste0(p, "Token") %in% names(fields)) unname(fields[[paste0(p, "Token")]]) else ""
  if (!is.null(token) && nzchar(token)) {
    master <- remote_ensure_master_key(home)
    enc <- remote_encrypt_token(master, remote_safe_username(username), name, token)
  } else if (nzchar(existing_enc)) {
    enc <- existing_enc
  } else {
    stop("Token is required.", call. = FALSE)
  }
  fields[[paste0(p, "URL")]] <- url
  fields[[paste0(p, "RemoteUser")]] <- trimws(as.character(remote_user %||% ""))
  fields[[paste0(p, "Insecure")]] <- if (isTRUE(insecure)) "yes" else "no"
  fields[[paste0(p, "Token")]] <- enc
  remote_ensure_tokens_dir(home)
  remote_write_0600(path, remote_dcf_format(fields))
  list(name = name, url = url, remote_user = trimws(as.character(remote_user %||% "")),
       insecure = isTRUE(insecure), has_token = TRUE)
}

remote_store_delete <- function(username, name, home = launcher2_home()) {
  if (!grepl(remote_name_pattern, name)) {
    return(FALSE)
  }
  path <- remote_store_path(username, home)
  if (!file.exists(path)) {
    return(FALSE)
  }
  fields <- remote_dcf_read(path)
  p <- paste0("Remote.", name, ".")
  drop <- startsWith(names(fields), p)
  if (!any(drop)) {
    return(FALSE)
  }
  fields <- fields[!drop]
  if (length(remote_store_names(fields))) {
    remote_write_0600(path, remote_dcf_format(fields))
  } else {
    unlink(path)
  }
  TRUE
}

# ---- HTTP client (via curl -K <0600 temp file>) -----------------------------

remote_validate_url <- function(url, insecure = FALSE) {
  url <- sub("/+$", "", trimws(as.character(url %||% "")))
  if (!grepl("^https?://[^[:space:]/]+", url, ignore.case = TRUE)) {
    stop("Remote URL must start with https:// (or http:// with --insecure-http).", call. = FALSE)
  }
  is_http <- grepl("^http://", url, ignore.case = TRUE)
  is_loopback <- grepl("^http://(127\\.0\\.0\\.1|localhost|\\[::1\\])(:|/|$)", url, ignore.case = TRUE)
  if (is_http && !isTRUE(insecure) && !is_loopback) {
    stop("Refusing to send token over plain HTTP to a non-local host; use https:// or pass --insecure-http.",
         call. = FALSE)
  }
  url
}

remote_curl_escape <- function(text) {
  text <- gsub("\\\\", "\\\\\\\\", text)
  gsub("\"", "\\\\\"", text)
}

# Runs curl for `method` `path` of the remote launcher of `target`, its token
# in a 0600 config file (never on the command line), the answer's body
# written to `out_file`; `body` (a list) goes as JSON. Gives the HTTP status
# (NA when curl gives none); stops when curl cannot reach the server.
remote_curl <- function(target, method, path, body, timeout, accept, out_file) {
  curl <- curl_program()
  if (!nzchar(curl)) {
    stop("curl is not available.", call. = FALSE)
  }
  url <- paste0(remote_validate_url(target$url, insecure = isTRUE(target$insecure)), path)
  cfg <- tempfile("rave-curl-cfg-")
  err_file <- tempfile("rave-curl-err-")
  body_file <- NULL
  on.exit(unlink(c(cfg, err_file, body_file)), add = TRUE)
  file.create(cfg, err_file)
  Sys.chmod(c(cfg, err_file), "0600", use_umask = FALSE)

  cfg_lines <- c(
    sprintf('url = "%s"', remote_curl_escape(url)),
    sprintf('request = "%s"', method),
    sprintf('header = "Accept: %s"', accept),
    sprintf('header = "Authorization: Bearer %s"', remote_curl_escape(target$token)),
    sprintf('max-time = "%s"', as.integer(max(5, ceiling(timeout))))
  )
  if (nzchar(target$remote_user %||% "")) {
    cfg_lines <- c(cfg_lines, sprintf('header = "X-Rave-User: %s"', remote_curl_escape(target$remote_user)))
  }
  if (!is.null(body)) {
    body_file <- tempfile("rave-curl-body-")
    file.create(body_file)
    Sys.chmod(body_file, "0600", use_umask = FALSE)
    json_body <- as.character(cli_json(body))
    writeBin(charToRaw(enc2utf8(json_body)), body_file)
    cfg_lines <- c(
      cfg_lines,
      'header = "Content-Type: application/json"',
      sprintf('data-binary = "@%s"', remote_curl_escape(body_file))
    )
  }
  writeLines(cfg_lines, cfg, useBytes = TRUE)

  code_out <- suppressWarnings(system2(
    curl,
    c("-sS", "-K", shQuote(cfg), "-o", shQuote(out_file), "-w", "%{http_code}"),
    stdout = TRUE, stderr = err_file
  ))
  status <- attr(code_out, "status")
  if (!is.null(status) && !identical(as.integer(status), 0L)) {
    err_txt <- trimws(paste(readLines(err_file, warn = FALSE), collapse = " "))
    stop(sprintf("Could not reach %s: %s", target$url, if (nzchar(err_txt)) err_txt else paste("curl status", status)),
         call. = FALSE)
  }
  suppressWarnings(as.integer(trimws(paste(code_out, collapse = ""))))
}

# The answer in `file` as text ("" when there is none), and as JSON (NULL
# when it is not JSON)
remote_answer <- function(file) {
  raw_body <- if (file.exists(file) && file.info(file)$size > 0) {
    paste(readLines(file, warn = FALSE, encoding = "UTF-8"), collapse = "\n")
  } else {
    ""
  }
  parsed <- tryCatch(
    if (nzchar(raw_body)) asNamespace("jsonlite")$fromJSON(raw_body, simplifyVector = FALSE) else list(),
    error = function(e) NULL
  )
  list(text = raw_body, json = parsed)
}

# Stops with why the server refused: the `error` of its JSON answer, else
# its HTTP status
remote_refused <- function(parsed, http_code) {
  msg <- if (is.list(parsed) && !is.null(parsed$error)) as.character(parsed$error) else ""
  if (!nzchar(msg)) {
    msg <- sprintf("Remote server returned HTTP %s.", if (is.na(http_code)) "error" else http_code)
  }
  stop(msg, call. = FALSE)
}

remote_http <- function(target, method, path, body = NULL, timeout = 15) {
  out_file <- tempfile("rave-curl-out-")
  on.exit(unlink(out_file), add = TRUE)
  file.create(out_file)
  Sys.chmod(out_file, "0600", use_umask = FALSE)
  http_code <- remote_curl(target, method, path, body, timeout, "application/json", out_file)
  parsed <- remote_answer(out_file)$json
  if (is.na(http_code) || http_code < 200L || http_code >= 300L) {
    remote_refused(parsed, http_code)
  }
  if (is.null(parsed)) {
    stop(sprintf("Remote server returned invalid JSON (HTTP %d).", http_code), call. = FALSE)
  }
  parsed
}

# GETs the file at `path` of the remote launcher into `output`, written whole
# (through a temporary file beside it, renamed when complete); stops with the
# server's error when it refuses. Gives the number of bytes.
remote_download <- function(target, path, output, timeout = 1800) {
  if (dir.exists(output)) {
    stop(sprintf("%s is a folder: --output names the file to write.", output), call. = FALSE)
  }
  folder <- dirname(real_path(output))
  if (!dir.exists(folder)) {
    stop(sprintf("There is no folder %s to write %s in.", folder, basename(output)), call. = FALSE)
  }
  part <- tempfile(paste0(".", basename(output), "-"), tmpdir = folder)
  on.exit(unlink(part), add = TRUE)
  http_code <- remote_curl(target, "GET", path, NULL, timeout, "*/*", part)
  if (is.na(http_code) || http_code < 200L || http_code >= 300L) {
    remote_refused(remote_answer(part)$json, http_code)
  }
  if (!file.exists(part)) {
    file.create(part)
  }
  if (!replace_file(part, output)) {
    if (!file.copy(part, output, overwrite = TRUE)) {
      stop(sprintf("Could not write %s.", output), call. = FALSE)
    }
  }
  file.info(output)$size
}

# ---- Option & target resolution ---------------------------------------------

remote_read_token_option <- function(options, required = TRUE) {
  token <- command_option(options, "token")
  token_file <- command_option(options, "token-file")
  token_stdin <- identical(command_option(options, "token-stdin"), "true")
  if (nzchar(token_file)) {
    if (!file.exists(token_file)) {
      stop(sprintf("Token file not found: %s", token_file), call. = FALSE)
    }
    token <- trimws(paste(readLines(token_file, n = 1L, warn = FALSE), collapse = ""))
  } else if (token_stdin) {
    con <- file("stdin", open = "r")
    on.exit(close(con), add = TRUE)
    token <- trimws(paste(readLines(con, n = 1L, warn = FALSE), collapse = ""))
  } else if (!nzchar(token)) {
    token <- trimws(Sys.getenv("RAVE_REMOTE_TOKEN", unset = ""))
  }
  if (required && !nzchar(token)) {
    stop("Provide a token via --token-stdin, --token-file=<path>, RAVE_REMOTE_TOKEN, or --token=<value>.",
         call. = FALSE)
  }
  token
}

remote_store_user <- function(options, ctx) {
  u <- command_option(options, "store-user")
  if (nzchar(u)) u else ctx$owner
}

remote_resolve_target <- function(options, ctx) {
  remote_name <- command_option(options, "remote")
  addr <- command_option(options, "addr")
  user_opt <- command_option(options, "user")
  insecure <- identical(command_option(options, "insecure-http"), "true")
  if (nzchar(remote_name)) {
    entry <- remote_store_get(remote_store_user(options, ctx), remote_name, include_token = TRUE)
    if (is.null(entry)) {
      stop(sprintf("Unknown remote '%s'. Run `rave remote list` to see configured remotes.", remote_name),
           call. = FALSE)
    }
    if (nzchar(addr)) entry$url <- sub("/+$", "", addr)
    if (nzchar(user_opt)) entry$remote_user <- user_opt
    if (insecure) entry$insecure <- TRUE
    override_tok <- remote_read_token_option(options, required = FALSE)
    if (nzchar(override_tok)) entry$token <- override_tok
    if (!nzchar(entry$token %||% "")) {
      stop(sprintf("Remote '%s' has no saved token.", remote_name), call. = FALSE)
    }
    return(entry)
  }
  if (!nzchar(addr)) {
    stop("Specify a saved remote with --remote=<name> or a direct host with --addr=<url>.", call. = FALSE)
  }
  token <- remote_read_token_option(options, required = TRUE)
  list(
    name = "",
    url = remote_validate_url(addr, insecure = insecure),
    remote_user = user_opt,
    insecure = insecure,
    token = token
  )
}

# ---- Subcommands ------------------------------------------------------------

remote_target_opts <- c("remote", "addr", "user", "token", "token-file", "token-stdin",
                        "insecure-http", "store-user", "json")

cli_remote_add <- function(words, options, ctx) {
  cli_allow(options, c("addr", "user", "token", "token-file", "token-stdin",
                       "insecure-http", "no-verify", "store-user", "json"), "remote add")
  if (length(words) != 1L || !grepl(remote_name_pattern, words[[1]])) {
    stop("Usage: rave remote add <name> --addr=<url> [--user=<user>] [--token-stdin|--token-file=<path>]",
         call. = FALSE)
  }
  name <- words[[1]]
  insecure <- identical(command_option(options, "insecure-http"), "true")
  url <- remote_validate_url(command_option(options, "addr"), insecure = insecure)
  user_opt <- command_option(options, "user")
  token <- remote_read_token_option(options, required = TRUE)
  verified_user <- user_opt
  if (!identical(command_option(options, "no-verify"), "true")) {
    who <- remote_http(
      list(url = url, token = token, remote_user = user_opt, insecure = insecure),
      "GET", "/api/v1/whoami/"
    )
    verified_user <- as.character(who$user %||% user_opt)
  }
  saved <- remote_store_save(
    remote_store_user(options, ctx), name, url,
    remote_user = verified_user, token = token, insecure = insecure
  )
  if (ctx$json) {
    cli_out(cli_json(saved))
  } else {
    cli_out(sprintf("Saved remote %s (%s as %s).", saved$name, saved$url,
                    if (nzchar(saved$remote_user)) saved$remote_user else "unknown"))
  }
  0L
}

cli_remote_list <- function(words, options, ctx) {
  cli_allow(options, c("store-user", "json"), "remote list")
  rows <- remote_store_list(remote_store_user(options, ctx))
  if (ctx$json) {
    cli_out(cli_json(rows))
    return(0L)
  }
  if (!length(rows)) {
    cli_out("No remote servers configured.")
    return(0L)
  }
  table_rows <- lapply(rows, function(r) c(r$name, r$remote_user, r$url))
  cli_out(cli_table(table_rows, c("NAME", "USER", "URL")))
  0L
}

cli_remote_show <- function(words, options, ctx) {
  cli_allow(options, c("store-user", "json"), "remote show")
  if (length(words) != 1L) {
    stop("Usage: rave remote show <name>", call. = FALSE)
  }
  row <- remote_store_get(remote_store_user(options, ctx), words[[1]], include_token = FALSE)
  if (is.null(row)) {
    stop(sprintf("Unknown remote '%s'.", words[[1]]), call. = FALSE)
  }
  if (ctx$json) {
    cli_out(cli_json(row))
  } else {
    cli_out(cli_record(list(
      Name = row$name,
      URL = row$url,
      User = row$remote_user,
      InsecureHTTP = if (isTRUE(row$insecure)) "yes" else "no",
      Token = if (isTRUE(row$has_token)) "(encrypted)" else "(missing)"
    )))
  }
  0L
}

cli_remote_remove <- function(words, options, ctx) {
  cli_allow(options, c("store-user", "json"), "remote remove")
  if (length(words) != 1L) {
    stop("Usage: rave remote remove <name>", call. = FALSE)
  }
  ok <- remote_store_delete(remote_store_user(options, ctx), words[[1]])
  if (!ok) {
    stop(sprintf("Unknown remote '%s'.", words[[1]]), call. = FALSE)
  }
  if (ctx$json) {
    cli_out(cli_json(list(removed = words[[1]])))
  } else {
    cli_out(sprintf("Removed remote %s.", words[[1]]))
  }
  0L
}

cli_remote_test <- function(words, options, ctx) {
  cli_allow(options, remote_target_opts, "remote test")
  if (length(words) == 1L && !nzchar(command_option(options, "remote"))) {
    options[["remote"]] <- words[[1]]
  }
  target <- remote_resolve_target(options, ctx)
  who <- remote_http(target, "GET", "/api/v1/whoami/")
  if (ctx$json) {
    cli_out(cli_json(who))
  } else {
    cli_out(sprintf("Connected to %s (%s) as %s.", who$host_name %||% target$url, target$url, who$user %||% ""))
  }
  0L
}

cli_remote_whoami <- function(words, options, ctx) {
  cli_allow(options, remote_target_opts, "remote whoami")
  target <- remote_resolve_target(options, ctx)
  who <- remote_http(target, "GET", "/api/v1/whoami/")
  if (ctx$json) {
    cli_out(cli_json(who))
  } else {
    cli_out(cli_record(list(
      User = who$user %||% "",
      Host = who$host_name %||% "",
      HTTPS = if (isTRUE(who$https_active)) who$https_url %||% "yes" else "no",
      CanStart = if (isTRUE(who$can_start)) "yes" else "no"
    )))
  }
  0L
}

cli_remote_status <- function(words, options, ctx) {
  cli_allow(options, remote_target_opts, "remote status")
  target <- remote_resolve_target(options, ctx)
  st <- remote_http(target, "GET", "/api/v1/status/")
  if (ctx$json) {
    cli_out(cli_json(st))
    return(0L)
  }
  sessions <- st$sessions %||% list()
  if (!length(sessions)) {
    cli_out("No sessions.")
    return(0L)
  }
  rows <- lapply(sessions, function(s) {
    c(s$id %||% "", s$status %||% "", s$profile %||% "", s$url %||% "")
  })
  cli_out(cli_table(rows, c("SESSION", "STATUS", "PROFILE", "URL")))
  0L
}

cli_remote_profile <- function(words, options, ctx) {
  sub <- if (length(words)) words[[1]] else ""
  if (!identical(sub, "list")) {
    stop("Usage: rave remote --remote=<name> profile list [--json]", call. = FALSE)
  }
  cli_allow(options, remote_target_opts, "remote profile list")
  target <- remote_resolve_target(options, ctx)
  res <- remote_http(target, "GET", "/api/v1/profiles/")
  profiles <- res$profiles %||% list()
  if (ctx$json) {
    cli_out(cli_json(profiles))
    return(0L)
  }
  if (!length(profiles)) {
    cli_out("No profiles available.")
    return(0L)
  }
  rows <- lapply(profiles, function(p) {
    c(p$name %||% "", p$label %||% "", if (isTRUE(p$default)) "*" else "")
  })
  cli_out(cli_table(rows, c("NAME", "LABEL", "DEFAULT")))
  0L
}

cli_remote_session <- function(words, options, ctx) {
  sub <- if (length(words)) words[[1]] else ""
  rest <- if (length(words) > 1L) words[-1L] else character()
  if (identical(sub, "list")) {
    cli_allow(options, remote_target_opts, "remote session list")
    target <- remote_resolve_target(options, ctx)
    st <- remote_http(target, "GET", "/api/v1/status/")
    sessions <- st$sessions %||% list()
    if (ctx$json) {
      cli_out(cli_json(sessions))
      return(0L)
    }
    if (!length(sessions)) {
      cli_out("No sessions.")
      return(0L)
    }
    rows <- lapply(sessions, function(s) {
      c(s$id %||% "", s$status %||% "", s$profile %||% "", s$url %||% "")
    })
    cli_out(cli_table(rows, c("SESSION", "STATUS", "PROFILE", "URL")))
    return(0L)
  }
  if (identical(sub, "start")) {
    cli_allow(options, c(remote_target_opts, "profile", "session", "port", "group"), "remote session start")
    target <- remote_resolve_target(options, ctx)
    body <- list()
    prof <- command_option(options, "profile")
    if (!nzchar(prof)) prof <- ctx$profile_given %||% ""
    sess <- command_option(options, "session")
    port <- command_option(options, "port")
    if (nzchar(prof)) body$profile <- prof
    if (nzchar(sess)) body$session <- sess
    if (nzchar(port)) body$port <- port
    if ("group" %in% names(options)) body$group <- options[["group"]]
    res <- remote_http(target, "POST", "/api/v1/sessions/start/", body = body)
    if (ctx$json) {
      cli_out(cli_json(res))
    } else {
      cli_out(cli_record(list(
        Job = res$job %||% "",
        Status = res$status %||% "",
        Session = res$session_id %||% "",
        URL = res$url %||% ""
      )))
    }
    return(0L)
  }
  if (identical(sub, "stop")) {
    cli_allow(options, remote_target_opts, "remote session stop")
    if (length(rest) != 1L) stop("Usage: rave remote --remote=<name> session stop <session_id>", call. = FALSE)
    target <- remote_resolve_target(options, ctx)
    res <- remote_http(target, "POST", sprintf("/api/v1/sessions/%s/stop/", utils::URLencode(rest[[1]], reserved = TRUE)), body = list())
    cli_out(if (ctx$json) cli_json(res) else (res$text %||% sprintf("Stopped %s.", rest[[1]])))
    return(0L)
  }
  if (identical(sub, "delete")) {
    cli_allow(options, remote_target_opts, "remote session delete")
    if (length(rest) != 1L) stop("Usage: rave remote --remote=<name> session delete <session_id>", call. = FALSE)
    target <- remote_resolve_target(options, ctx)
    res <- remote_http(target, "POST", sprintf("/api/v1/sessions/%s/delete/", utils::URLencode(rest[[1]], reserved = TRUE)), body = list())
    cli_out(if (ctx$json) cli_json(res) else (res$text %||% sprintf("Deleted %s.", rest[[1]])))
    return(0L)
  }
  if (identical(sub, "log")) {
    cli_allow(options, c(remote_target_opts, "lines"), "remote session log")
    if (length(rest) != 1L) stop("Usage: rave remote --remote=<name> session log <session_id> [--lines=1000]", call. = FALSE)
    lines <- suppressWarnings(as.integer(command_option(options, "lines", "1000")))
    if (is.na(lines) || lines < 1L) lines <- 1000L
    lines <- min(lines, 1000L)
    target <- remote_resolve_target(options, ctx)
    res <- remote_http(target, "GET", sprintf("/api/v1/logs/session/%s/?lines=%d", utils::URLencode(rest[[1]], reserved = TRUE), lines))
    if (ctx$json) cli_out(cli_json(res)) else cat(res$text %||% "", sep = "")
    return(0L)
  }
  stop("Usage: rave remote --remote=<name> session list|start|stop|delete|log ...", call. = FALSE)
}

cli_remote_job <- function(words, options, ctx) {
  sub <- if (length(words)) words[[1]] else ""
  rest <- if (length(words) > 1L) words[-1L] else character()
  if (identical(sub, "list")) {
    cli_allow(options, remote_target_opts, "remote job list")
    target <- remote_resolve_target(options, ctx)
    res <- remote_http(target, "GET", "/api/v1/jobs/")
    jobs <- res$jobs %||% list()
    if (ctx$json) {
      cli_out(cli_json(jobs))
      return(0L)
    }
    if (!length(jobs)) {
      cli_out("No jobs.")
      return(0L)
    }
    rows <- lapply(jobs, function(j) c(j$job %||% "", j$type %||% "", j$status %||% "", j$session_id %||% ""))
    cli_out(cli_table(rows, c("JOB", "TYPE", "STATUS", "SESSION")))
    return(0L)
  }
  if (sub %in% c("show", "wait")) {
    cli_allow(options, c(remote_target_opts, "timeout"), paste("remote job", sub))
    if (length(rest) != 1L) {
      stop(sprintf("Usage: rave remote --remote=<name> job %s <job_id> [--timeout=<sec>]", sub), call. = FALSE)
    }
    default_timeout <- if (identical(sub, "wait")) "60" else "0"
    raw_t <- command_option(options, "timeout", default_timeout)
    timeout <- suppressWarnings(as.numeric(raw_t))
    if (is.na(timeout) || timeout < 0) {
      stop("--timeout must be a non-negative number of seconds.", call. = FALSE)
    }
    target <- remote_resolve_target(options, ctx)
    job_id <- utils::URLencode(rest[[1]], reserved = TRUE)
    deadline <- as.numeric(Sys.time()) + timeout
    res <- NULL
    repeat {
      remaining <- max(0, deadline - as.numeric(Sys.time()))
      chunk <- if (timeout > 0) min(remaining, 30) else 0
      path <- if (chunk > 0) sprintf("/api/v1/jobs/%s/?timeout=%g", job_id, chunk) else sprintf("/api/v1/jobs/%s/", job_id)
      res <- remote_http(target, "GET", path, timeout = max(15, chunk + 10))
      if (timeout <= 0 || !isTRUE(res$timed_out) || as.numeric(Sys.time()) >= deadline) {
        break
      }
    }
    if (ctx$json) {
      cli_out(cli_json(res))
    } else {
      cli_out(cli_record(list(
        Job = res$job %||% "",
        Status = res$status %||% "",
        Session = res$session_id %||% "",
        URL = res$url %||% "",
        Error = res$error %||% ""
      )))
    }
    return(if (isTRUE(res$timed_out)) 124L else 0L)
  }
  if (identical(sub, "stop")) {
    cli_allow(options, remote_target_opts, "remote job stop")
    if (length(rest) != 1L) stop("Usage: rave remote --remote=<name> job stop <job_id>", call. = FALSE)
    target <- remote_resolve_target(options, ctx)
    res <- remote_http(target, "POST", sprintf("/api/v1/jobs/%s/stop/", utils::URLencode(rest[[1]], reserved = TRUE)), body = list())
    cli_out(if (ctx$json) cli_json(res) else (res$text %||% sprintf("Stopped %s.", rest[[1]])))
    return(0L)
  }
  if (identical(sub, "delete")) {
    cli_allow(options, remote_target_opts, "remote job delete")
    if (length(rest) != 1L) stop("Usage: rave remote --remote=<name> job delete <job_id>", call. = FALSE)
    target <- remote_resolve_target(options, ctx)
    res <- remote_http(target, "POST", sprintf("/api/v1/jobs/%s/delete/", utils::URLencode(rest[[1]], reserved = TRUE)), body = list())
    cli_out(if (ctx$json) cli_json(res) else (res$text %||% sprintf("Deleted %s.", rest[[1]])))
    return(0L)
  }
  if (identical(sub, "log")) {
    cli_allow(options, c(remote_target_opts, "lines", "file"), "remote job log")
    if (length(rest) != 1L) stop("Usage: rave remote --remote=<name> job log <job_id> [--lines=1000]", call. = FALSE)
    lines <- suppressWarnings(as.integer(command_option(options, "lines", "1000")))
    if (is.na(lines) || lines < 1L) lines <- 1000L
    lines <- min(lines, 1000L)
    file_name <- command_option(options, "file", "log")
    target <- remote_resolve_target(options, ctx)
    res <- remote_http(target, "GET", sprintf(
      "/api/v1/logs/job/%s/?file=%s&lines=%d",
      utils::URLencode(rest[[1]], reserved = TRUE),
      utils::URLencode(file_name, reserved = TRUE),
      lines
    ))
    if (ctx$json) cli_out(cli_json(res)) else cat(res$text %||% "", sep = "")
    return(0L)
  }
  stop("Usage: rave remote --remote=<name> job list|show|wait|stop|delete|log ...", call. = FALSE)
}

# ---- `rave remote ... comment`: a remote launcher's comments ------------------
#
# What the server's Comments page shows and does, for the token's account, by
# the server's own rules (its REST API, launcher/comment_api.py). A comment is
# named by the number `comment list` prints or by its name (comment-...).

remote_comment_usage <- paste0(
  "Usage: rave remote --remote=<name> comment list|show|update|edit|reply|archive|",
  "unarchive|export|report|reproduce ..."
)
remote_comment_id_pattern <- "^comment-[0-9]{6}T[0-9]{6}-[a-z0-9]{4}$"
remote_comment_filter_opts <- c("from", "to", "tag", "subject", "archived")
# a report: how often it is asked for while the server makes it
remote_report_every <- 2

# The tests' own pause
remote_sleep <- function(seconds) {
  Sys.sleep(seconds)
}

# "?name=value&..." of `fields`, a named list whose values are texts (a vector
# repeats its name); "" without any
remote_query <- function(fields) {
  pairs <- unlist(lapply(names(fields), function(name) {
    vapply(as.character(fields[[name]]), function(value) {
      paste0(utils::URLencode(name, reserved = TRUE), "=", utils::URLencode(value, reserved = TRUE))
    }, "", USE.NAMES = FALSE)
  }))
  if (length(pairs)) paste0("?", paste(pairs, collapse = "&")) else ""
}

# The filters as the server takes them: from, to (days), tag (every --tag: a
# comment must carry all), subject_code (--subject), archived
remote_comment_filters <- function(options) {
  fields <- list()
  for (name in c("from", "to")) {
    value <- command_option(options, name)
    if (nzchar(value)) fields[[name]] <- value
  }
  tags <- unname(options[names(options) == "tag"])
  tags <- tags[nzchar(tags)]
  if (length(tags)) fields$tag <- tags
  subject <- command_option(options, "subject")
  if (nzchar(subject)) fields$subject_code <- subject
  if (identical(command_option(options, "archived"), "true")) fields$archived <- "1"
  fields
}

# A comment as a path part: a number or a comment's name; stops otherwise
remote_comment_ident <- function(word) {
  if (!grepl("^[0-9]+$", word) && !grepl(remote_comment_id_pattern, word)) {
    stop(sprintf("rave remote comment: name a comment by its number (comment list) or its name (comment-...), not '%s'.",
                 word), call. = FALSE)
  }
  utils::URLencode(word, reserved = TRUE)
}

# What a command on several comments takes: the comments `words` names (the
# server's numbers; a name is looked up), or with --all every comment that
# matches the filters. A named list for the server.
remote_comment_selection <- function(target, words, options, command) {
  all <- identical(command_option(options, "all"), "true")
  filters <- remote_comment_filters(options)
  if (all == (length(words) > 0L) || (!all && length(filters))) {
    stop(sprintf("Usage: rave remote --remote=<name> comment %s <comment>... | --all [--from=<day>] [--to=<day>] [--tag=<tag>]... [--subject=<code>] [--archived]",
                 command), call. = FALSE)
  }
  if (all) {
    return(c(list(all = "1"), filters))
  }
  ids <- vapply(words, function(word) {
    ident <- remote_comment_ident(word)
    if (grepl("^[0-9]+$", word)) {
      return(word)
    }
    found <- remote_http(target, "GET", sprintf("/api/v1/comments/%s/", ident))
    as.character(found$id)
  }, "", USE.NAMES = FALSE)
  list(ids = paste(ids, collapse = ","))
}

# A selection as a JSON object: a name with several values as an array
remote_comment_body <- function(fields) {
  lapply(fields, function(value) if (length(value) > 1L) as.list(value) else value)
}

# An ISO time of the server as "YYYY-MM-DD HH:MM" on this computer's clock;
# the text itself when it cannot be read
remote_time_text <- function(text) {
  text <- as.character(text %||% "")
  if (!nzchar(text)) {
    return("")
  }
  plain <- sub("([+-][0-9]{2}):([0-9]{2})$", "\\1\\2", sub("Z$", "+0000", text))
  time <- as.POSIXct(plain, format = "%Y-%m-%dT%H:%M:%OS%z", tz = "UTC")
  if (is.na(time)) text else format(time, "%Y-%m-%d %H:%M", tz = "")
}

remote_cut <- function(text, width) {
  text <- gsub("[[:space:]]+", " ", trimws(as.character(text %||% "")))
  if (nchar(text) > width) paste0(substr(text, 1L, width - 3L), "...") else text
}

remote_tags_text <- function(tags) {
  paste(as.character(unlist(tags)), collapse = ", ")
}

# The input file of edit and reply (--input): a JSON object
remote_comment_input <- function(options, command) {
  file <- command_option(options, "input")
  if (!nzchar(file)) {
    stop(sprintf("rave remote comment %s needs --input=<json file>.", command), call. = FALSE)
  }
  if (!file.exists(file) || dir.exists(file)) {
    stop(sprintf("rave remote comment %s: no input file at %s", command, file), call. = FALSE)
  }
  input <- tryCatch(asNamespace("jsonlite")$fromJSON(file, simplifyVector = FALSE), error = function(e) NULL)
  if (!is.list(input) || (length(input) && is.null(names(input)))) {
    stop(sprintf("rave remote comment %s: %s is not a JSON object.", command, file), call. = FALSE)
  }
  input
}

remote_comment_output <- function(options, command) {
  output <- command_option(options, "output")
  if (!nzchar(output)) {
    stop(sprintf("rave remote comment %s needs --output=<file>.", command), call. = FALSE)
  }
  output
}

remote_comment_list <- function(target, words, options, ctx) {
  cli_allow(options, c(remote_target_opts, remote_comment_filter_opts, "page"), "remote comment list")
  if (length(words)) {
    stop("Usage: rave remote --remote=<name> comment list [--from=<day>] [--to=<day>] [--tag=<tag>]... [--subject=<code>] [--archived] [--page=<n>]",
         call. = FALSE)
  }
  fields <- remote_comment_filters(options)
  page <- command_option(options, "page")
  if (nzchar(page)) fields$page <- page
  res <- remote_http(target, "GET", paste0("/api/v1/comments/", remote_query(fields)))
  if (ctx$json) {
    cli_out(cli_json(res))
    return(0L)
  }
  rows <- res$comments %||% list()
  if (!length(rows)) {
    cli_out(if (length(remote_comment_filters(options))) "No comment matches these filters." else "No comments.")
    return(0L)
  }
  table_rows <- lapply(rows, function(row) {
    c(as.character(row$id %||% ""), remote_time_text(row$created), row$author %||% "",
      row$subject %||% "", row$module %||% "", remote_tags_text(row$tags),
      as.character(row$replies %||% 0L), paste0(if (isTRUE(row$archived)) "(archived) " else "",
                                                remote_cut(row$preview, 60L)))
  })
  cli_out(c(
    cli_table(table_rows, c("ID", "DATE", "AUTHOR", "SUBJECT", "MODULE", "TAGS", "REPLIES", "COMMENT")),
    sprintf("Page %s of %s, %s comment%s.", res$page %||% 1L, res$pages %||% 1L, res$count %||% 0L,
            if (identical(as.integer(res$count %||% 0L), 1L)) "" else "s")
  ))
  0L
}

remote_comment_show <- function(target, words, options, ctx) {
  cli_allow(options, remote_target_opts, "remote comment show")
  if (length(words) != 1L) {
    stop("Usage: rave remote --remote=<name> comment show <comment>", call. = FALSE)
  }
  res <- remote_http(target, "GET", sprintf("/api/v1/comments/%s/", remote_comment_ident(words[[1]])))
  if (ctx$json) {
    cli_out(cli_json(res))
    return(0L)
  }
  module <- as.character(res$module_label %||% "")
  fields <- list(
    Comment = sprintf("%s (%s)", res$id %||% "", res$comment_id %||% ""),
    Session = res$session %||% "",
    Author = res$author %||% "",
    Created = remote_time_text(res$created)
  )
  if (isTRUE(res$edited)) {
    fields$Changed <- remote_time_text(res$updated)
  }
  fields <- c(fields, list(
    Tags = remote_tags_text(res$tags),
    Subject = res$subject %||% "",
    Module = if (nzchar(module)) module else res$module %||% "",
    Archived = if (isTRUE(res$archived)) "yes" else "no",
    Settings = if (isTRUE(res$has_settings)) "saved (it can be reproduced)" else "none",
    Editable = if (isTRUE(res$can_edit)) "yes" else "no"
  ))
  replies <- vapply(res$replies %||% list(), function(reply) {
    sprintf("  %s, %s: %s", reply$author %||% "", remote_time_text(reply$created_at),
            gsub("\n", "\n    ", as.character(reply$text %||% ""), fixed = TRUE))
  }, "")
  cli_out(c(
    cli_record(fields), "", as.character(res$comment %||% ""), "",
    if (length(replies)) c("Replies:", replies) else "No replies."
  ))
  0L
}

remote_comment_update <- function(target, words, options, ctx) {
  cli_allow(options, remote_target_opts, "remote comment update")
  if (length(words)) {
    stop("Usage: rave remote --remote=<name> comment update", call. = FALSE)
  }
  res <- remote_http(target, "POST", "/api/v1/comments/update/", body = list(), timeout = 330)
  cli_out(if (ctx$json) cli_json(res) else (res$text %||% ""))
  0L
}

# `edit <comment> --input=<file>`: `comment` (its text) and `tags` (an array;
# an empty one takes them all away), as for `rave comment edit`: what the
# input leaves out stays
remote_comment_edit <- function(target, words, options, ctx) {
  cli_allow(options, c(remote_target_opts, "input"), "remote comment edit")
  if (length(words) != 1L) {
    stop("Usage: rave remote --remote=<name> comment edit <comment> --input=<json file>", call. = FALSE)
  }
  ident <- remote_comment_ident(words[[1]])
  input <- remote_comment_input(options, "edit")
  given <- intersect(c("comment", "tags"), names(input))
  if (!length(given)) {
    stop("rave remote comment edit: the input has neither `comment` nor `tags`.", call. = FALSE)
  }
  if (length(given) < 2L) {
    now <- remote_http(target, "GET", sprintf("/api/v1/comments/%s/", ident))
    if (!"comment" %in% given) input$comment <- now$comment %||% ""
    if (!"tags" %in% given) input$tags <- now$tags %||% list()
  }
  body <- list(
    comment = paste(as.character(unlist(input$comment)), collapse = "\n"),
    tags = as.list(as.character(unlist(input$tags)))
  )
  res <- remote_http(target, "POST", sprintf("/api/v1/comments/%s/edit/", ident), body = body, timeout = 60)
  cli_out(if (ctx$json) cli_json(res) else (res$text %||% "Saved the comment."))
  0L
}

# `reply <comment> --input=<file>`: `text`, and `id` to change one of the
# account's replies; the author is the token's account on the server
remote_comment_reply <- function(target, words, options, ctx) {
  cli_allow(options, c(remote_target_opts, "input"), "remote comment reply")
  if (length(words) != 1L) {
    stop("Usage: rave remote --remote=<name> comment reply <comment> --input=<json file>", call. = FALSE)
  }
  ident <- remote_comment_ident(words[[1]])
  input <- remote_comment_input(options, "reply")
  body <- list(text = paste(as.character(unlist(input$text)), collapse = "\n"))
  reply_id <- as.character(unlist(input$id) %||% "")
  if (length(reply_id) == 1L && nzchar(reply_id)) {
    body$reply <- reply_id
  }
  res <- remote_http(target, "POST", sprintf("/api/v1/comments/%s/reply/", ident), body = body, timeout = 60)
  cli_out(if (ctx$json) cli_json(res) else (res$text %||% "Saved the reply."))
  0L
}

remote_comment_archive <- function(target, words, options, ctx, archive = TRUE) {
  command <- if (archive) "archive" else "unarchive"
  cli_allow(options, c(remote_target_opts, remote_comment_filter_opts, "all"), paste("remote comment", command))
  body <- remote_comment_body(remote_comment_selection(target, words, options, command))
  body$archive <- if (archive) "1" else "0"
  res <- remote_http(target, "POST", "/api/v1/comments/archive/", body = body, timeout = 60)
  cli_out(if (ctx$json) cli_json(res) else (res$text %||% ""))
  0L
}

remote_comment_export <- function(target, words, options, ctx) {
  cli_allow(options, c(remote_target_opts, remote_comment_filter_opts, "all", "output"), "remote comment export")
  output <- remote_comment_output(options, "export")
  fields <- remote_comment_selection(target, words, options, "export")
  bytes <- remote_download(target, paste0("/api/v1/comments/export/", remote_query(fields)), output)
  cli_out(if (ctx$json) cli_json(list(output = output, bytes = bytes)) else paste("Saved", output))
  0L
}

# `report ... --output=<file>`: the server makes the report in its queue;
# this waits for it (--timeout seconds, 1800 by default), then writes it
remote_comment_report <- function(target, words, options, ctx) {
  cli_allow(options, c(remote_target_opts, remote_comment_filter_opts, "all", "output", "format", "timeout"),
            "remote comment report")
  output <- remote_comment_output(options, "report")
  format <- command_option(options, "format", "html")
  if (!format %in% c("html", "zip")) {
    stop("--format is html (one HTML file) or zip (the HTML and its Markdown).", call. = FALSE)
  }
  timeout <- suppressWarnings(as.numeric(command_option(options, "timeout", "1800")))
  if (is.na(timeout) || timeout < 0) {
    stop("--timeout must be a non-negative number of seconds.", call. = FALSE)
  }
  body <- remote_comment_body(remote_comment_selection(target, words, options, "report"))
  body$format <- format
  started <- remote_http(target, "POST", "/api/v1/comments/report/", body = body, timeout = 60)
  action <- as.character(started$action %||% "")
  if (!grepl("^[0-9]+$", action)) {
    stop("The server did not start a report.", call. = FALSE)
  }
  deadline <- as.numeric(Sys.time()) + timeout
  repeat {
    state <- remote_http(target, "GET", sprintf("/api/v1/comments/report/%s/", action))
    if (isTRUE(state$ready)) {
      break
    }
    if ((state$status %||% "") %in% c("done", "failed")) {
      stop(state$text %||% "The report could not be made.", call. = FALSE)
    }
    if (as.numeric(Sys.time()) >= deadline) {
      message(sprintf("The report (%s on the server) is not ready after %g seconds.", action, timeout))
      return(124L)
    }
    remote_sleep(remote_report_every)
  }
  bytes <- remote_download(target, sprintf("/api/v1/comments/report/%s/file/", action), output)
  if (ctx$json) {
    cli_out(cli_json(list(action = as.integer(action), count = started$count %||% NA,
                          format = format, output = output, bytes = bytes)))
  } else {
    cli_out(sprintf("Saved %s (a report of %s comment%s).", output, started$count %||% "?",
                    if (identical(as.integer(started$count %||% 0L), 1L)) "" else "s"))
  }
  0L
}

# `reproduce <comment> [--profile=<name>]`: a new RAVE session of the
# token's account on the server with the comment's saved pipeline settings,
# and the profile the comment's session ran with when the server knows it
# and the account may use it; else --profile, one of the account's profiles
# (`rave remote profile list`), else the account's only one. When the
# account has several and none is given, the server refuses and its error
# names them. It starts in the background (`rave remote job wait <job>`
# waits for it)
remote_comment_reproduce <- function(target, words, options, ctx) {
  cli_allow(options, c(remote_target_opts, "profile"), "remote comment reproduce")
  if (length(words) != 1L) {
    stop("Usage: rave remote --remote=<name> comment reproduce <comment> [--profile=<name>]", call. = FALSE)
  }
  # a JSON object, also with no field ({}): the server reads its fields
  body <- structure(list(), names = character())
  profile <- command_option(options, "profile")
  if (!nzchar(profile)) profile <- ctx$profile_given %||% ""
  if (nzchar(profile)) body$profile <- profile
  res <- remote_http(target, "POST", sprintf("/api/v1/comments/%s/reproduce/", remote_comment_ident(words[[1]])),
                     body = body, timeout = 120)
  if (ctx$json) {
    cli_out(cli_json(res))
  } else {
    cli_out(c(res$text %||% "", cli_record(list(
      Job = res$job %||% "",
      Status = res$status %||% "",
      Session = res$session_id %||% "",
      URL = res$url %||% ""
    ))))
  }
  0L
}

cli_remote_comment <- function(words, options, ctx) {
  sub <- if (length(words)) words[[1]] else ""
  rest <- if (length(words) > 1L) words[-1L] else character()
  handler <- switch(
    sub,
    list = remote_comment_list,
    show = remote_comment_show,
    update = remote_comment_update,
    edit = remote_comment_edit,
    reply = remote_comment_reply,
    archive = remote_comment_archive,
    unarchive = function(...) remote_comment_archive(..., archive = FALSE),
    export = remote_comment_export,
    report = remote_comment_report,
    reproduce = remote_comment_reproduce,
    NULL
  )
  if (is.null(handler)) {
    stop(remote_comment_usage, call. = FALSE)
  }
  # the target is a promise: read once the handler has checked the options
  handler(remote_resolve_target(options, ctx), rest, options, ctx)
}

cli_topic_remote <- function(words, options, ctx) {
  cli_subcommand("cli_remote_", words, options, ctx)
}
