# The replies of the launcher's RAVE server (inst/launcher/R/remote-server.R):
# JSON bodies (jsonlite, reached through asNamespace(): DESCRIPTION does not
# declare it, and RAVE's library always has it), in the form httpuv takes,
# signed for a user the server knows (remote_reply_mac()); and the requests
# of `rave remote` to a RAVE server (remote_request(), with curl, reached the
# same way). Internal; inst/launcher/REMOTE-API.md describes the protocol.

# What the server takes: a body of at most 64 KB, a time at most 300 s off
# its clock, and a nonce it has not seen in the last 600 s
remote_body_limit <- 65536
remote_clock_window <- 300
remote_nonce_memory <- 600

# `x` as JSON text in UTF-8: a vector of length one is a scalar, NULL and NA
# are null, and a list without names is an array
remote_json <- function(x) {
  jsonlite <- asNamespace("jsonlite")
  enc2utf8(as.character(jsonlite$toJSON(x, auto_unbox = TRUE, null = "null", na = "null", digits = NA)))
}

# A reply as httpuv takes it, list(status, headers, body): `body` as JSON
# bytes (remote_json()), with X-RAVE-MAC when the key of the request's user
# (`key`) and the request's nonce are known
remote_reply <- function(status, body, key = NULL, nonce = NULL) {
  bytes <- charToRaw(remote_json(body))
  headers <- list(`Content-Type` = "application/json; charset=utf-8", `Cache-Control` = "no-store")
  if (length(key) && is.character(nonce) && length(nonce) == 1 && !is.na(nonce) && nzchar(nonce)) {
    headers[["X-RAVE-MAC"]] <- remote_reply_mac(key, nonce, status, bytes)
  }
  list(status = as.integer(status), headers = headers, body = bytes)
}

# An error reply, {"error": {"code", "message", ...}}: `...` are more fields
# of the error, such as `items` (always an array) or `server_time`
remote_error <- function(status, code, message, ..., key = NULL, nonce = NULL) {
  more <- list(...)
  if (!is.null(more$items)) {
    more$items <- as.list(as.character(more$items))
  }
  remote_reply(status, list(error = c(list(code = code, message = message), more)), key = key, nonce = nonce)
}

# A time (seconds since 1970, or a POSIXct) as ISO 8601 in UTC
remote_utc_time <- function(time = Sys.time()) {
  format(as.POSIXct(as.numeric(time), origin = "1970-01-01", tz = "UTC"), "%Y-%m-%dT%H:%M:%SZ", tz = "UTC")
}

# ---- requests of `rave remote` ----

# The port a RAVE server listens on unless its user chose another
remote_default_port <- 17282L

# The address of a RAVE server as --addr gives it: "<ip>" or "<ip>:<port>",
# an IPv6 address in brackets when a port follows ("[<ip>]:<port>"). Gives
# list(ip, port), `port` NA when none is given. Users are bound to the
# server's IP, which both sides sign, so a name is not taken. Stops with what
# it takes otherwise.
remote_parse_addr <- function(text) {
  one <- is.character(text) && length(text) == 1 && !is.na(text) && nzchar(text)
  bad <- function() {
    stop(sprintf(
      "%s is not the address of a RAVE server: give its IP address, as <ip> or <ip>:<port>, with a port from 1024 to 65535.",
      if (one) text else "That"
    ), call. = FALSE)
  }
  if (!one) {
    bad()
  }
  ip <- text
  port <- NA_character_
  bracket <- regmatches(text, regexec("^\\[([^]]*)\\](:(.*))?$", text))[[1]]
  if (length(bracket)) {
    ip <- bracket[[2]]
    if (nzchar(bracket[[3]])) {
      port <- bracket[[4]]
    }
  } else if (nchar(gsub("[^:]", "", text)) == 1L) {
    ip <- sub(":.*$", "", text)
    port <- sub("^[^:]*:", "", text)
  }
  v4 <- grepl("^[0-9]{1,3}([.][0-9]{1,3}){3}$", ip) &&
    all(as.integer(strsplit(ip, ".", fixed = TRUE)[[1]]) <= 255L)
  v6 <- grepl(":", ip, fixed = TRUE) && grepl("^[0-9A-Fa-f:.]+$", ip)
  if (!v4 && !v6) {
    bad()
  }
  if (!is.na(port) && (!grepl("^[0-9]{4,5}$", port) || as.integer(port) < 1024L || as.integer(port) > 65535L)) {
    bad()
  }
  list(ip = ip, port = as.integer(port))
}

# A server's address as messages show it: "<ip>:<port>", "[<ip>]:<port>" for
# IPv6
remote_where <- function(addr) {
  sprintf(if (grepl(":", addr$ip, fixed = TRUE)) "[%s]:%d" else "%s:%d", addr$ip, as.integer(addr$port))
}

# Text a server sent, as one line to show: control characters are spaces.
# "" for anything but one string.
remote_text <- function(x) {
  if (is.character(x) && length(x) == 1 && !is.na(x)) gsub("[[:cntrl:]]", " ", x) else ""
}

# A request of user `conn` to the RAVE server at `addr` (list(ip, port)),
# signed as the API says: RAVE-HMAC-SHA256 with `conn$key` (K_user), or with
# `pair` the handshake's RAVE-PAIR, `conn$key` being K_pair and
# `conn$public` the client's public key as base64. `body` is a list, sent as
# JSON, or NULL for none. Gives list(status (NA without a reply), body (the
# reply's JSON as a list, or NULL), verified (the reply carries the MAC of
# `conn$key`), error (NULL for a verified success with a JSON body, else
# why, as the commands show it: a refusal the client cannot check is marked
# "unverified"), code (the refusal's code, "unreachable" without a reply,
# or "")). Only a verified reply may change anything here. The commands
# wait for it; the launcher's Apps page sends the same request
# (remote_request_prepare()) through curl's multi interface, and reads its
# reply with remote_request_result() or remote_request_failed().
remote_request <- function(method, addr, path, body = NULL, conn, timeout = 10, pair = FALSE) {
  request <- remote_request_prepare(method, addr, path, body, conn, timeout, pair)
  reply <- tryCatch(
    asNamespace("curl")$curl_fetch_memory(request$url, handle = request$handle),
    error = function(e) e
  )
  if (inherits(reply, "error")) {
    return(remote_request_failed(request, conditionMessage(reply)))
  }
  remote_request_result(request, reply)
}

# The request remote_request() sends, ready for curl: list(url, handle (with
# its method, timeouts, headers and body), where (the server's "ip:port"),
# user, key (to check the reply's MAC) and nonce)
remote_request_prepare <- function(method, addr, path, body = NULL, conn, timeout = 10, pair = FALSE) {
  curl <- asNamespace("curl")
  where <- remote_where(addr)
  text <- if (!is.null(body)) remote_json(body)
  time <- sprintf("%.0f", as.numeric(Sys.time()))
  nonce <- remote_nonce()
  signed <- remote_signed_text(method, path, "", addr$ip, time, nonce, text)
  fields <- c(
    user = conn$user, if (pair) c(key = conn$public), time = time, nonce = nonce,
    mac = remote_b64(remote_hmac(conn$key, signed))
  )
  headers <- list(Expect = "", Authorization = remote_auth_header(if (pair) "RAVE-PAIR" else "RAVE-HMAC-SHA256", fields))
  handle <- curl$new_handle()
  curl$handle_setopt(handle, customrequest = method, connecttimeout = min(3, timeout), timeout = timeout)
  if (!is.null(text)) {
    curl$handle_setopt(handle, postfields = text)
    headers[["Content-Type"]] <- "application/json"
  }
  curl$handle_setheaders(handle, .list = headers)
  list(url = paste0("http://", where, path), handle = handle, where = where, user = conn$user, key = conn$key,
       nonce = nonce)
}

# What remote_request() gives when no reply came for `request`
# (remote_request_prepare()); `why` is curl's message
remote_request_failed <- function(request, why) {
  list(
    status = NA_integer_, body = NULL, verified = FALSE,
    error = sprintf("The RAVE server at %s cannot be reached: %s", request$where, remote_text(why)),
    code = "unreachable"
  )
}

# What remote_request() gives for the reply `reply` (curl's: status_code,
# headers and content) to `request` (remote_request_prepare())
remote_request_result <- function(request, reply) {
  curl <- asNamespace("curl")
  jsonlite <- asNamespace("jsonlite")
  where <- request$where
  out <- list(status = as.integer(reply$status_code), body = NULL, verified = FALSE, error = NULL, code = "")
  mac <- curl$parse_headers_list(reply$headers)[["x-rave-mac"]]
  out$verified <- !is.null(mac) &&
    remote_mac_equal(mac, remote_reply_mac(request$key, request$nonce, out$status, reply$content))
  out$body <- tryCatch({
    json <- rawToChar(reply$content)
    Encoding(json) <- "UTF-8"
    value <- jsonlite$fromJSON(json, simplifyVector = FALSE)
    if (is.list(value)) value
  }, error = function(e) NULL)
  unsigned <- sprintf("the reply is not signed by the RAVE server at %s", where)
  if (out$status >= 200L && out$status < 300L) {
    if (!out$verified) {
      out$error <- sprintf(
        "The reply is not signed by the RAVE server at %s: it is not that server, or the key kept here for %s is not one it knows.",
        where, request$user
      )
    } else if (is.null(out$body)) {
      out$error <- sprintf("The reply of the RAVE server at %s is not one of its API.", where)
    }
    return(out)
  }
  refusal <- if (is.list(out$body$error)) out$body$error else list()
  why <- remote_text(refusal$message)
  if (!nzchar(why)) {
    why <- sprintf("The RAVE server at %s answered %d.", where, out$status)
  }
  out$code <- remote_text(refusal$code)
  out$error <- if (out$verified) why else sprintf("%s (unverified: %s)", why, unsigned)
  out
}
