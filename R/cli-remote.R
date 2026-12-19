# `rave remote`: client CLI for talking to remote RAVE launcher 2 hosts via
# `/api/v1/...` REST endpoints, backed by encrypted 0600 per-user DCF token
# files in `<launcher2_home>/tokens/` (matching inst/launcher2/launcher/tokens.py).
#
# Base R + jsonlite + /usr/bin/openssl + /usr/bin/curl. Internal.

remote_name_pattern <- "^[A-Za-z0-9][A-Za-z0-9_-]{0,63}$"
remote_openssl_bin <- function() {
  if (file.exists("/usr/bin/openssl")) "/usr/bin/openssl" else unname(Sys.which("openssl"))
}
remote_curl_bin <- function() {
  if (file.exists("/usr/bin/curl")) "/usr/bin/curl" else unname(Sys.which("curl"))
}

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

# SHA-256 of raw vector using /usr/bin/openssl dgst -sha256 -binary (no secrets on CLI)
remote_sha256_raw <- function(data_raw) {
  openssl <- remote_openssl_bin()
  if (!nzchar(openssl)) {
    stop("openssl is not available.", call. = FALSE)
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
  if (!file.rename(tmp, path)) {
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
    openssl <- remote_openssl_bin()
    if (!nzchar(openssl)) {
      stop("openssl is not available.", call. = FALSE)
    }
    raw_hex <- trimws(paste(suppressWarnings(system2(
      openssl, c("rand", "-hex", "32"), stdout = TRUE, stderr = FALSE
    )), collapse = ""))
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

remote_derive_keys <- function(master_key_hex, safe_user, remote_name) {
  master_raw <- remote_hex_to_raw(master_key_hex)
  enc_pass <- remote_raw_to_hex(remote_hmac_sha256_raw(
    master_raw, charToRaw(enc2utf8(sprintf("enc:%s:%s", safe_user, remote_name)))
  ))
  mac_key <- remote_hmac_sha256_raw(
    master_raw, charToRaw(enc2utf8(sprintf("mac:%s:%s", safe_user, remote_name)))
  )
  list(enc_pass = enc_pass, mac_key = mac_key)
}

remote_encrypt_token <- function(master_key_hex, safe_user, remote_name, plaintext) {
  plaintext <- as.character(plaintext %||% "")
  if (!nzchar(plaintext)) {
    stop("Token must not be empty.", call. = FALSE)
  }
  openssl <- remote_openssl_bin()
  if (!nzchar(openssl)) {
    stop("openssl is not available.", call. = FALSE)
  }
  keys <- remote_derive_keys(master_key_hex, safe_user, remote_name)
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
  Sys.setenv(RAVE_TOKEN_PASS = keys$enc_pass)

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
  ct_b64 <- trimws(paste(readLines(out_file, warn = FALSE), collapse = ""))
  mac_input <- charToRaw(enc2utf8(sprintf("v1:%s:%s:%s", safe_user, remote_name, ct_b64)))
  mac_hex <- remote_raw_to_hex(remote_hmac_sha256_raw(keys$mac_key, mac_input))
  sprintf("v1:%s:%s", ct_b64, mac_hex)
}

remote_decrypt_token <- function(master_key_hex, safe_user, remote_name, encoded) {
  parts <- strsplit(trimws(as.character(encoded %||% "")), ":", fixed = TRUE)[[1]]
  if (length(parts) != 3L || !identical(parts[[1]], "v1") || !nzchar(parts[[2]]) || !nzchar(parts[[3]])) {
    stop("Encrypted token format is invalid.", call. = FALSE)
  }
  ct_b64 <- parts[[2]]
  got_mac <- tolower(parts[[3]])
  keys <- remote_derive_keys(master_key_hex, safe_user, remote_name)
  mac_input <- charToRaw(enc2utf8(sprintf("v1:%s:%s:%s", safe_user, remote_name, ct_b64)))
  expected_mac <- remote_raw_to_hex(remote_hmac_sha256_raw(keys$mac_key, mac_input))
  if (!remote_constant_time_equal(got_mac, expected_mac)) {
    stop("Encrypted token integrity check failed.", call. = FALSE)
  }
  openssl <- remote_openssl_bin()
  if (!nzchar(openssl)) {
    stop("openssl is not available.", call. = FALSE)
  }
  in_file <- tempfile("rave-tok-in-")
  out_file <- tempfile("rave-tok-out-")
  on.exit(unlink(c(in_file, out_file)), add = TRUE)
  file.create(in_file, out_file)
  Sys.chmod(c(in_file, out_file), "0600", use_umask = FALSE)
  writeBin(charToRaw(ct_b64), in_file)

  old_pass <- Sys.getenv("RAVE_TOKEN_PASS", unset = NA_character_)
  on.exit({
    if (is.na(old_pass)) Sys.unsetenv("RAVE_TOKEN_PASS") else Sys.setenv(RAVE_TOKEN_PASS = old_pass)
  }, add = TRUE)
  Sys.setenv(RAVE_TOKEN_PASS = keys$enc_pass)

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

# ---- HTTP client (via /usr/bin/curl -K <0600 temp file>) --------------------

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

remote_http <- function(target, method, path, body = NULL, timeout = 15) {
  curl <- remote_curl_bin()
  if (!nzchar(curl)) {
    stop("curl is not available.", call. = FALSE)
  }
  url <- paste0(remote_validate_url(target$url, insecure = isTRUE(target$insecure)), path)
  cfg <- tempfile("rave-curl-cfg-")
  out_file <- tempfile("rave-curl-out-")
  err_file <- tempfile("rave-curl-err-")
  body_file <- NULL
  on.exit(unlink(c(cfg, out_file, err_file, body_file)), add = TRUE)
  file.create(cfg, out_file, err_file)
  Sys.chmod(c(cfg, out_file, err_file), "0600", use_umask = FALSE)

  cfg_lines <- c(
    sprintf('url = "%s"', remote_curl_escape(url)),
    sprintf('request = "%s"', method),
    'header = "Accept: application/json"',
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
    c("-sS", "-K", cfg, "-o", out_file, "-w", "%{http_code}"),
    stdout = TRUE, stderr = err_file
  ))
  status <- attr(code_out, "status")
  if (!is.null(status) && !identical(as.integer(status), 0L)) {
    err_txt <- trimws(paste(readLines(err_file, warn = FALSE), collapse = " "))
    stop(sprintf("Could not reach %s: %s", target$url, if (nzchar(err_txt)) err_txt else paste("curl status", status)),
         call. = FALSE)
  }
  http_code <- suppressWarnings(as.integer(trimws(paste(code_out, collapse = ""))))
  raw_body <- if (file.exists(out_file) && file.info(out_file)$size > 0) {
    paste(readLines(out_file, warn = FALSE, encoding = "UTF-8"), collapse = "\n")
  } else {
    ""
  }
  parsed <- tryCatch(
    if (nzchar(raw_body)) asNamespace("jsonlite")$fromJSON(raw_body, simplifyVector = FALSE) else list(),
    error = function(e) NULL
  )
  if (is.na(http_code) || http_code < 200L || http_code >= 300L) {
    msg <- if (is.list(parsed) && !is.null(parsed$error)) as.character(parsed$error) else ""
    if (!nzchar(msg)) {
      msg <- sprintf("Remote server returned HTTP %s.", if (is.na(http_code)) "error" else http_code)
    }
    stop(msg, call. = FALSE)
  }
  if (is.null(parsed)) {
    stop(sprintf("Remote server returned invalid JSON (HTTP %d).", http_code), call. = FALSE)
  }
  parsed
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

cli_topic_remote <- function(words, options, ctx) {
  cli_subcommand("cli_remote_", words, options, ctx)
}
