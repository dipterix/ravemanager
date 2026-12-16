# The RAVE server: a second listener in the launcher's R (httpuv), on one
# address of this Mac, serving the API that inst/launcher/REMOTE-API.md
# describes. The server user turns it on and off on the Remote Connection
# page (ServerEnabled, ServerAddress and ServerPort in user-settings.dcf); it
# listens again when the launcher starts again (remote_server_resume()), and
# goes when the launcher stops (run_launcher()), leaving the sessions it
# started running. Users (remote/users.dcf: `rave host user add`, or the
# page) sign each request with the key their handshake gave both sides
# (R/remote-crypto.R), and each reply to a user the server knows is signed
# with it. A user sees the jobs of the users of their group ("(no-group)":
# their own only), never this Mac's user's, and starts and stops their own.

# The server's state, ctx$remote: `server` (httpuv's; NULL when off),
# `address` and `port` (where it listens), `status` ("off", "on", or "error"
# when it could not listen, with why in `error`), `nonces` (the nonces of the
# last 600 s, as times named by nonce) and `serial` (goes up at each change,
# for the page). The client's side (R/remote-client.R) keeps there too its
# curl pool (`pool`), the users saved here (`saved`, read again when
# `saved_key` changes), what each user's last request gave (`views`), the
# requests under way (`busy`), the users to ask again at once (`due`) and the
# jobs to open in the browser once they run (`opening`).
new_remote_state <- function() {
  state <- new.env(parent = emptyenv())
  state$server <- NULL
  state$address <- ""
  state$port <- NA_integer_
  state$status <- "off"
  state$error <- ""
  state$nonces <- numeric()
  state$serial <- 0L
  state$pool <- NULL
  state$saved <- NULL
  state$saved_key <- NULL
  state$views <- list()
  state$busy <- list()
  state$due <- list()
  state$opening <- list()
  state
}

# A line in launcher.log; one that cannot be written is let go
remote_log <- function(ctx, text, level = "INFO") {
  tryCatch(
    ravemanager:::append_launcher_log(text, level = level, paths = ctx$paths),
    error = function(e) NULL
  )
  invisible()
}

# ---- on and off ----

# Starts the server on `address`, one of ctx$addresses(), and `port`, 1024 to
# 65535, after stopping the one that runs. TRUE when it listens; FALSE, with
# status "error" and why in ctx$remote$error, when it cannot. The settings
# are not changed: the page saves them.
remote_server_start <- function(ctx, address, port) {
  remote_server_stop(ctx)
  state <- ctx$remote
  problem <- remote_server_problem(ctx, address, port)
  if (is.null(problem)) {
    port <- as.integer(port)
    server <- tryCatch(
      asNamespace("httpuv")$startServer(address, port, list(call = function(req) remote_handle(ctx, req)), quiet = TRUE),
      error = function(e) e
    )
    if (inherits(server, "error")) {
      problem <- sprintf(
        "Could not listen on %s:%d (%s): another program may use that port.", address, port, conditionMessage(server)
      )
    }
  }
  state$serial <- state$serial + 1L
  if (!is.null(problem)) {
    state$status <- "error"
    state$error <- problem
    remote_log(ctx, sprintf("RAVE server: %s", problem), "WARN")
    return(FALSE)
  }
  state$server <- server
  state$address <- address
  state$port <- port
  state$status <- "on"
  state$error <- ""
  state$nonces <- numeric()
  remote_log(ctx, sprintf("RAVE server listens on %s:%d", address, port))
  TRUE
}

# Why the server cannot listen on `address` and `port`: an address that is
# not one of ctx$addresses(), or a port that is not a number from 1024 to
# 65535; NULL when it can try
remote_server_problem <- function(ctx, address, port) {
  value <- suppressWarnings(as.numeric(port))
  one <- is.character(address) && length(address) == 1 && !is.na(address) && nzchar(address)
  if (!one || !(address %in% ctx$addresses())) {
    return(sprintf("%s is not an address of this Mac.", if (one) address else "That"))
  }
  if (length(value) != 1 || is.na(value) || value != round(value) || value < 1024 || value > 65535) {
    return("The port must be a number from 1024 to 65535.")
  }
  NULL
}

# Stops the server when it runs; the sessions it started go on
remote_server_stop <- function(ctx) {
  state <- ctx$remote
  server <- state$server
  state$server <- NULL
  if (!is.null(server)) {
    tryCatch(asNamespace("httpuv")$stopServer(server), error = function(e) {
      launcher_warn(ctx, "could not stop the RAVE server", e)
    })
    remote_log(ctx, sprintf("RAVE server stopped listening on %s:%d", state$address, state$port))
  }
  state$status <- "off"
  state$error <- ""
  state$serial <- state$serial + 1L
  invisible()
}

# At the launcher's start: the server listens again when it was on
# (ServerEnabled "yes", at ServerAddress and ServerPort). Why it cannot is
# logged, and shows on the Remote Connection page.
remote_server_resume <- function(ctx) {
  settings <- launcher_settings(ctx)
  if (!identical(unname(settings[["ServerEnabled"]]), "yes")) {
    return(invisible(FALSE))
  }
  invisible(remote_server_start(ctx, unname(settings[["ServerAddress"]]), unname(settings[["ServerPort"]])))
}

# ---- requests ----

# The reply to request `req` (httpuv's), as httpuv takes it (remote_reply()).
# A handler's error is logged and answered with 500, signed when the user is
# known.
remote_handle <- function(ctx, req) {
  signer <- new.env(parent = emptyenv())
  tryCatch(remote_route(ctx, req, signer), error = function(e) {
    launcher_warn(ctx, "the RAVE server could not answer a request", e)
    ravemanager:::remote_error(
      500L, "server-error", "The RAVE server could not answer this request: its launcher.log says why.",
      key = signer$key, nonce = signer$nonce
    )
  })
}

# The body of request `req`, as bytes
remote_request_body <- function(req) {
  input <- req$rook.input
  body <- if (is.null(input)) raw() else input$read()
  if (is.null(body)) raw() else body
}

# Which handler answers request `req`: the handshake, or, once the request is
# signed by a user the server knows (remote_authenticate()), GET and DELETE
# /me, GET and POST /jobs, and POST /jobs/<job>/start and /stop. `signer`
# keeps the user's key and the request's nonce, to sign the reply.
remote_route <- function(ctx, req, signer) {
  method <- toupper(as.character(req$REQUEST_METHOD))
  path <- as.character(req$PATH_INFO)
  prefix <- "/api/v1/"
  if (!startsWith(path, prefix)) {
    return(ravemanager:::remote_error(404L, "not-found", sprintf(
      "There is nothing at %s: the RAVE API is under %s.", path, prefix
    )))
  }
  body <- remote_request_body(req)
  route <- strsplit(substring(path, nchar(prefix) + 1L), "/", fixed = TRUE)[[1]]
  if (identical(route, "handshake") && method == "POST") {
    return(remote_handshake(ctx, req, body, signer))
  }
  auth <- remote_authenticate(ctx, req, body, signer)
  if (!is.null(auth$reply)) {
    return(auth$reply)
  }
  caller <- auth$user
  reply <- function(status, value) {
    ravemanager:::remote_reply(status, value, key = signer$key, nonce = signer$nonce)
  }
  refuse <- function(status, code, message, ...) {
    ravemanager:::remote_error(status, code, message, ..., key = signer$key, nonce = signer$nonce)
  }
  if (identical(route, "me") && method == "GET") {
    return(reply(200L, remote_me(ctx, caller)))
  }
  if (identical(route, "me") && method == "DELETE") {
    return(remote_delete_me(ctx, req, caller, reply))
  }
  if (identical(route, "jobs") && method == "GET") {
    return(reply(200L, list(jobs = remote_jobs_view(ctx, caller))))
  }
  if (identical(route, "jobs") && method == "POST") {
    return(remote_new_job(ctx, req, body, caller, reply, refuse))
  }
  if (length(route) == 3 && route[[1]] == "jobs" && route[[3]] %in% c("start", "stop") && method == "POST") {
    if (route[[3]] == "start") {
      return(remote_start_job(ctx, req, body, caller, route[[2]], reply, refuse))
    }
    return(remote_stop_job(ctx, caller, route[[2]], reply, refuse))
  }
  refuse(404L, "not-found", sprintf("This RAVE server has no %s %s.", method, path))
}

# User `user` ("<group>:<name>") bound to `ip`, as a list of their row of
# users.dcf; NULL when there is none
remote_known_user <- function(ctx, user, ip) {
  users <- ravemanager:::remote_users_read(ctx$paths)
  hit <- which(users$User == user & users$Address == ip)
  if (!length(hit) || !nzchar(ip)) {
    return(NULL)
  }
  as.list(users[hit[[1]], , drop = FALSE])
}

# The key of the requests of `user` (their row) at `ip`, from the client's
# public key `client` (base64) and the private half of the user's key (a
# secret): K_pair for a handshake (`pair`), else K_user. NULL when it cannot
# be made: no client key (no handshake yet), or no secret.
remote_request_key <- function(ctx, user, ip, client, pair = FALSE) {
  public <- ravemanager:::remote_unb64(client)
  if (length(public) != 32L) {
    return(NULL)
  }
  secret <- ravemanager:::secret_get(ravemanager:::remote_user_key_service, user$User, paths = ctx$paths)
  if (!is.character(secret) || length(secret) != 1 || !startsWith(secret, "1;")) {
    return(NULL)
  }
  tryCatch({
    shared <- ravemanager:::remote_shared(ravemanager:::remote_read_private(substring(secret, 3L)), public)
    if (pair) {
      ravemanager:::remote_pair_key(shared, ip, user$User, client)
    } else {
      ravemanager:::remote_user_key(shared, ip, user$User)
    }
  }, error = function(e) NULL)
}

# Checks request `req` with `body` as the API says, in this order: its
# Authorization header (scheme RAVE-HMAC-SHA256; with `pair`, the handshake's
# RAVE-PAIR, which brings the client's key), its body (at most 64 KB), its
# time (within 300 s of this Mac's clock), its nonce (not seen in the last
# 600 s), its user (bound to the address the server listens on, with their
# handshake done, or with `pair` the key it brings) and its MAC. As soon as
# the user and their key are known, `signer` has the key and the request's
# nonce, so that every reply to them is signed. Gives list(user = their row,
# fields = the header's fields), or list(reply = the refusal).
remote_authenticate <- function(ctx, req, body, signer, pair = FALSE) {
  scheme <- if (pair) "RAVE-PAIR" else "RAVE-HMAC-SHA256"
  need <- c("user", if (pair) "key", "time", "nonce", "mac")
  auth <- ravemanager:::remote_parse_auth(req$HTTP_AUTHORIZATION)
  if (is.null(auth) || !identical(auth$scheme, scheme) || !all(need %in% names(auth$fields))) {
    return(list(reply = ravemanager:::remote_error(401L, "unauthorized", sprintf(
      "This request is not signed: the RAVE API needs an Authorization header of the %s scheme.", scheme
    ))))
  }
  fields <- auth$fields
  ip <- ctx$remote$address
  user <- remote_known_user(ctx, fields[["user"]], ip)
  key <- NULL
  if (!is.null(user)) {
    key <- remote_request_key(ctx, user, ip, if (pair) fields[["key"]] else user$ClientKey, pair)
  }
  nonce <- fields[["nonce"]]
  if (!is.null(key)) {
    signer$key <- key
    signer$nonce <- nonce
  }
  refuse <- function(status, code, message, ...) {
    list(reply = ravemanager:::remote_error(status, code, message, ..., key = signer$key, nonce = signer$nonce))
  }
  if (length(body) > ravemanager:::remote_body_limit) {
    return(refuse(400L, "bad-request", "The body of a request to the RAVE API is at most 64 KB."))
  }
  now <- as.numeric(Sys.time())
  time <- suppressWarnings(as.numeric(fields[["time"]]))
  if (is.na(time) || abs(now - time) > ravemanager:::remote_clock_window) {
    server_time <- ravemanager:::remote_utc_time(now)
    return(refuse(401L, "clock", sprintf(
      "The clock of this computer is more than 5 minutes off the RAVE server's, whose time is %s. Set the clock right and try again.",
      server_time
    ), server_time = server_time))
  }
  seen <- ctx$remote$nonces
  seen <- seen[now - seen <= ravemanager:::remote_nonce_memory]
  ctx$remote$nonces <- seen
  if (!nzchar(nonce) || nonce %in% names(seen)) {
    return(refuse(401L, "replay", "This request was sent before: each request has a nonce of its own."))
  }
  if (is.null(key)) {
    why <- if (is.null(user)) {
      sprintf("There is no user %s at %s on this RAVE server.", fields[["user"]], ip)
    } else {
      sprintf("%s at %s has not connected yet: add it on the client with the key the server user gave.", user$User, ip)
    }
    return(refuse(401L, "unknown-user", why))
  }
  signed <- ravemanager:::remote_signed_text(
    req$REQUEST_METHOD, req$PATH_INFO, req$QUERY_STRING, ip, fields[["time"]], nonce, body
  )
  expected <- ravemanager:::remote_b64(ravemanager:::remote_hmac(key, signed))
  if (!ravemanager:::remote_mac_equal(fields[["mac"]], expected)) {
    return(refuse(401L, "bad-mac", paste(
      "The signature of this request is not right: the key this computer keeps for the user",
      "is not the one the RAVE server made."
    )))
  }
  ctx$remote$nonces[[nonce]] <- now
  list(user = user, fields = fields)
}

# The profile the sessions of a group's users start with
# (remote_group_profile(): the launcher's default one when the group has
# none)
remote_user_profile <- function(ctx, group) {
  ravemanager:::remote_group_profile(group, ctx$paths, default = launcher_default_profile(ctx))
}

# What GET /me and the handshake answer: the user (name, group, and the
# profile their sessions start with, named as the pages name it: no path)
# and the server (its name, the version of the API, its RAVE build and the
# job types it runs)
remote_me <- function(ctx, user) {
  profile <- remote_user_profile(ctx, user$Group)
  list(
    user = list(
      name = user$Name, group = user$Group,
      profile = launcher_profile_label(profile, launcher_profile_choices(ctx))
    ),
    server = list(
      name = unname(Sys.info()[["nodename"]]), api = 1L, build = unname(ctx$record[["BuildId"]]),
      capabilities = list(jobs = list("rave_session"))
    )
  )
}

# POST /handshake: the user's first request, signed with K_pair, brings the
# client's public key, which is kept (ClientKey, with Client and Connected).
# 201 with remote_me(); 409 when the user has connected already: the key the
# server user gave is used once.
remote_handshake <- function(ctx, req, body, signer) {
  auth <- remote_authenticate(ctx, req, body, signer, pair = TRUE)
  if (!is.null(auth$reply)) {
    return(auth$reply)
  }
  user <- auth$user
  client <- as.character(req$REMOTE_ADDR)
  done <- nzchar(user$ClientKey)
  if (!done) {
    ravemanager:::update_records(
      ravemanager:::remote_table_path(ctx$paths, "users"), ravemanager:::remote_tables$users,
      function(table) {
        hit <- which(table$User == user$User & table$Address == user$Address)
        if (!length(hit) || nzchar(table$ClientKey[[hit[[1]]]])) {
          done <<- TRUE
          return(table)
        }
        table$ClientKey[[hit[[1]]]] <- auth$fields[["key"]]
        table$Client[[hit[[1]]]] <- client
        table$Connected[[hit[[1]]]] <- ravemanager:::iso_time()
        table
      }
    )
  }
  if (done) {
    return(ravemanager:::remote_error(409L, "conflict", sprintf(
      "%s has connected already: the key is used once. For another computer, ask the server user to add another user.",
      user$User
    ), key = signer$key, nonce = signer$nonce))
  }
  remote_log(ctx, sprintf("RAVE server: %s connected from %s", user$User, client))
  ctx$remote$serial <- ctx$remote$serial + 1L
  ravemanager:::remote_reply(201L, remote_me(ctx, user), key = signer$key, nonce = signer$nonce)
}

# DELETE /me: the user goes, as `rave host user delete` removes them
# (remote_user_remove()): their jobs that run stop (remote_stop_jobs()),
# their key and record go, and their jobs become this Mac's user's. 202 with
# the jobs that stop.
remote_delete_me <- function(ctx, req, caller, reply) {
  stopping <- character()
  ravemanager:::remote_user_remove(caller$User, ctx$paths, stop_jobs = function(jobs) {
    stopping <<- remote_stop_jobs(ctx, jobs)
  })
  ctx$serial <- ctx$serial + 1L
  ctx$remote$serial <- ctx$remote$serial + 1L
  remote_log(ctx, sprintf(
    "RAVE server: %s (from %s) removed themselves%s", caller$User, req$REMOTE_ADDR,
    if (length(stopping)) paste0("; stopping ", paste(stopping, collapse = ", ")) else ""
  ))
  reply(202L, list(removed = caller$User, stopping = as.list(stopping)))
}

# ---- jobs ----

# Whether each job of `jobs` (rows of jobs_read()) is one `caller` (a user's
# row) sees: a RAVE session of theirs, or of a user of their group unless
# that is "(no-group)"; never this Mac's user's
remote_visible <- function(jobs, caller) {
  groups <- vapply(jobs$User, function(user) ravemanager:::remote_split_user(user)$group, "", USE.NAMES = FALSE)
  group <- !identical(caller$Group, ravemanager:::remote_no_group) & groups == caller$Group
  jobs$Type == "rave_session" & nzchar(jobs$User) & (jobs$User == caller$User | group)
}

# Job `job` (one row of jobs_read()) as the API gives it: its id, type and
# metadata (its session's id; null until the session is made), its status
# (its session's in `listed`, apps_sessions(); "starting" while a start works
# on it (`pending`) and it does not run yet, also between `rave session new`
# and `rave start`; a job without its session and no start is "failed"), where
# its session listens and, while it runs, the URL that opens it, when it was
# made (in UTC, as the API gives times; null when its record's time cannot
# be read), whose it is (`you`: `caller`'s) and why its last start failed
remote_job_view <- function(job, listed, caller, pending = character()) {
  meta <- job$Meta[[1]]
  row <- if (nzchar(meta) && is.data.frame(listed)) listed[listed$id == meta, , drop = FALSE]
  found <- !is.null(row) && nrow(row) > 0
  status <- if (!nzchar(meta)) {
    if (job$Job[[1]] %in% pending) "starting" else "failed"
  } else if (found) {
    row$status[[1]]
  } else {
    "stopped"
  }
  if (job$Job[[1]] %in% pending && !identical(status, "running")) {
    status <- "starting"
  }
  known <- function(x) length(x) == 1 && !is.na(x) && nzchar(as.character(x))
  host <- if (found) row$host[[1]] else NA
  port <- if (found) row$port[[1]] else NA
  error <- job$Error[[1]]
  created <- ravemanager:::parse_iso_time(job$Created[[1]])
  list(
    id = job$Job[[1]], type = job$Type[[1]], meta = if (nzchar(meta)) meta,
    status = status,
    host = if (known(host)) as.character(host),
    port = if (known(port)) as.integer(port),
    url = if (identical(status, "running") && known(port)) session_link(row$url[[1]], port),
    created = if (!is.na(created)) ravemanager:::remote_utc_time(created),
    owner = list(user = job$User[[1]], you = identical(job$User[[1]], caller$User)),
    error = if (nzchar(error)) error
  )
}

# The jobs `caller` sees (remote_visible()), as remote_job_view() gives them
remote_jobs_view <- function(ctx, caller) {
  listed <- apps_sessions(ctx)
  jobs <- ravemanager:::jobs_read(ctx$paths)
  pending <- session_task_jobs(ctx$supervisor)
  lapply(which(remote_visible(jobs, caller)), function(i) {
    remote_job_view(jobs[i, , drop = FALSE], listed, caller, pending)
  })
}

# Job `job` (its id) now, as remote_job_view() gives it
remote_job_now <- function(ctx, job, caller) {
  jobs <- ravemanager:::jobs_read(ctx$paths)
  row <- jobs[jobs$Job == job, , drop = FALSE]
  if (!nrow(row)) {
    return(list(id = job, status = "stopped"))
  }
  listed <- if (nzchar(row$Meta[[1]])) apps_sessions(ctx)
  remote_job_view(row, listed, caller, session_task_jobs(ctx$supervisor))
}

# The JSON object of a request's body, as a list (no body is an empty
# object); NULL when the body is not one
remote_body_json <- function(body) {
  if (!length(body)) {
    return(list())
  }
  value <- tryCatch(asNamespace("jsonlite")$fromJSON(rawToChar(body), simplifyVector = FALSE), error = function(e) NULL)
  if (is.list(value) && (!length(value) || !is.null(names(value)))) value else NULL
}

# The port a request asks for: list(port), NULL for a random free one (null,
# none or 0), or list(problem) when it is not a whole number from 1024 to
# 65535
remote_body_port <- function(value) {
  if (is.null(value) || (length(value) == 1 && is.na(value))) {
    return(list(port = NULL))
  }
  if (!is.numeric(value) || length(value) != 1 || value != round(value) ||
      (value != 0 && (value < 1024 || value > 65535))) {
    return(list(problem = "The port must be a whole number from 1024 to 65535, or null for a random free one."))
  }
  list(port = if (value == 0) NULL else as.integer(value))
}

# Job `job` of a request of `caller` that changes it: list(job = its row, as
# a list) when it is theirs; else list(reply =): 404 when they do not see it
# (remote_visible()), 403 when it is another user's of their group
remote_caller_job <- function(ctx, caller, job, refuse) {
  jobs <- ravemanager:::jobs_read(ctx$paths)
  hit <- which(jobs$Job == job)
  if (!length(hit) || !remote_visible(jobs[hit[[1]], , drop = FALSE], caller)) {
    return(list(reply = refuse(404L, "not-found", sprintf(
      "There is no job %s for %s on this RAVE server.", job, caller$User
    ))))
  }
  row <- as.list(jobs[hit[[1]], , drop = FALSE])
  if (!identical(row$User, caller$User)) {
    return(list(reply = refuse(403L, "forbidden", sprintf(
      "%s is a job of %s: only they start and stop it.", job, row$User
    ))))
  }
  list(job = row)
}

# The parts of a start both POST /jobs and POST /jobs/<job>/start check, in
# this order: the body (a JSON object, with a port that is one), RAVE (503
# without), `profile` for session `session` (apps_profile_problem(); NULL for
# a new one) and the port on `host` (choose_session_port()). list(port) or
# list(reply = the refusal).
remote_start_checks <- function(ctx, body, profile, session, host, refuse) {
  args <- remote_body_json(body)
  if (is.null(args)) {
    return(list(reply = refuse(400L, "bad-request", "The body of this request is not a JSON object.")))
  }
  type <- if (is.null(args$type)) "rave_session" else args$type
  if (!identical(type, "rave_session")) {
    return(list(reply = refuse(400L, "bad-request", sprintf(
      "%s is not a job type this RAVE server runs: it runs rave_session.",
      if (is.character(type) && length(type) == 1) type else "That"
    ))))
  }
  port <- remote_body_port(args$port)
  if (!is.null(port$problem)) {
    return(list(reply = refuse(400L, "bad-request", port$problem)))
  }
  if (!rave_found(ctx$rave)) {
    return(list(reply = refuse(503L, "unavailable", rave_not_found_text)))
  }
  problem <- apps_profile_problem(ctx, profile, session)
  if (!is.null(problem)) {
    return(list(reply = refuse(409L, "conflict", problem$text, items = problem$items)))
  }
  chosen <- choose_session_port(port$port, host)
  if (!is.null(chosen$notice)) {
    return(list(reply = refuse(409L, "conflict", chosen$notice$text)))
  }
  list(port = chosen$port)
}

# POST /jobs: a new RAVE session for `caller`, with their group's profile
# (remote_user_profile()), listening on their address only: their job is
# made, and starts it (start_session_task() with `remote`). 202 with the job.
remote_new_job <- function(ctx, req, body, caller, reply, refuse) {
  profile <- remote_user_profile(ctx, caller$Group)
  host <- caller$Address
  checked <- remote_start_checks(ctx, body, profile, NULL, host, refuse)
  if (!is.null(checked$reply)) {
    return(checked$reply)
  }
  client <- as.character(req$REMOTE_ADDR)
  job <- ravemanager:::jobs_add(
    "rave_session", user = caller$User, address = host, client = client, paths = ctx$paths
  )
  start_session_task(ctx, NULL, checked$port, profile, host, remote = list(
    job = job, user = caller$User, address = host, client = client, by = caller$User
  ))
  supervisor_tick(ctx$supervisor)
  ctx$serial <- ctx$serial + 1L
  remote_log(ctx, sprintf(
    "RAVE server: %s (from %s) started %s, a new session on %s:%d", caller$User, client, job, host, checked$port
  ))
  reply(202L, list(job = remote_job_now(ctx, job, caller)))
}

# POST /jobs/<job>/start: the session of `caller`'s job starts again on the
# address it was started at, with the profile it was started with (a job
# whose first start failed before its session was made gets a new session).
# 202 with the job; 409 while it runs or starts, or when its address is not
# this Mac's any more.
remote_start_job <- function(ctx, req, body, caller, job, reply, refuse) {
  found <- remote_caller_job(ctx, caller, job, refuse)
  if (!is.null(found$reply)) {
    return(found$reply)
  }
  row <- found$job
  if (job %in% session_task_jobs(ctx$supervisor)) {
    return(refuse(409L, "conflict", sprintf("%s is starting.", job)))
  }
  host <- row$Address
  if (!(host %in% ctx$addresses())) {
    return(refuse(409L, "conflict", sprintf(
      "%s is not an address of the RAVE server any more, and the session of %s listens there only.", host, job
    )))
  }
  id <- if (nzchar(row$Meta)) row$Meta
  session <- NULL
  if (!is.null(id)) {
    session <- apps_session_row(ctx, id)
    if (is.null(session)) {
      return(refuse(409L, "conflict", sprintf("The session of %s is not on the RAVE server any more.", job)))
    }
    status <- as.character(apps_session_status(ctx, session))
    if (status %in% c("running", "starting")) {
      return(refuse(409L, "conflict", sprintf("%s is %s.", job, status)))
    }
  }
  profile <- if (!is.null(session) && !is.na(session$profile)) session$profile else remote_user_profile(ctx, caller$Group)
  checked <- remote_start_checks(ctx, body, profile, session, host, refuse)
  if (!is.null(checked$reply)) {
    return(checked$reply)
  }
  client <- as.character(req$REMOTE_ADDR)
  ravemanager:::jobs_update(job, c(Client = client), ctx$paths)
  start_session_task(ctx, id, checked$port, profile, host, remote = list(
    job = job, user = caller$User, address = host, client = client, by = caller$User
  ))
  supervisor_tick(ctx$supervisor)
  ctx$serial <- ctx$serial + 1L
  remote_log(ctx, sprintf(
    "RAVE server: %s (from %s) started %s again on %s:%d", caller$User, client, job, host, checked$port
  ))
  reply(202L, list(job = remote_job_now(ctx, job, caller)))
}

# POST /jobs/<job>/stop: `caller`'s job stops (remote_stop_jobs()). 202; 409
# when it does not run.
remote_stop_job <- function(ctx, caller, job, reply, refuse) {
  found <- remote_caller_job(ctx, caller, job, refuse)
  if (!is.null(found$reply)) {
    return(found$reply)
  }
  if (!length(remote_stop_jobs(ctx, job))) {
    return(refuse(409L, "conflict", sprintf("%s is not running.", job)))
  }
  remote_log(ctx, sprintf("RAVE server: %s stops %s", caller$User, job))
  reply(202L, list(job = list(id = job, status = "stopping")))
}

# Stops the jobs among `jobs` (ids) that run or start, as Stop on Apps does
# (apps_stop_session(): `rave host job stop`); a start of a new session not
# made yet is cancelled (session_task_cancel(), which drops its job). Gives
# the ids of the jobs it stops.
remote_stop_jobs <- function(ctx, jobs) {
  stopping <- character()
  for (task in ctx$supervisor$tasks) {
    if (identical(task$type, "session-start") && length(task$job_id) == 1 && isTRUE(task$job_id %in% jobs)) {
      if (length(task$id)) {
        apps_stop_session(ctx, task$id)
      } else {
        session_task_cancel(ctx, task)
      }
      stopping <- c(stopping, task$job_id)
    }
  }
  listed <- apps_sessions(ctx)
  busy <- !is.na(listed$job) & listed$job %in% setdiff(jobs, stopping) &
    listed$status %in% c("running", "starting")
  for (id in listed$id[busy]) {
    apps_stop_session(ctx, id)
  }
  unique(c(stopping, listed$job[busy]))
}
