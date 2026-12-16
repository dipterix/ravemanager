# Tests for the launcher's RAVE server (inst/launcher/R/remote-server.R): its
# API on 127.0.0.1 and a random free port, served by this R, with the fixture
# of helper-launcher.R (a build with a stand-in `rave` and a scratch HOME).
# Requests go through curl's multi interface while this R pumps later's event
# loop, where httpuv answers; each is signed by a small client made of the
# package's crypto functions (R/remote-crypto.R). The last test starts a
# launcher in a vanilla R. Nothing listens on any address but 127.0.0.1.
# Run from the repository root:
# env -u TEST_INSTALLATION -u CI -u GITHUB_ACTIONS Rscript -e 'testthat::test_file("installer/macos/tests/test-launcher-remote.R")'

library(testthat)

# Skips the test without what the server needs besides the launcher's
# packages: openssl (keys and MACs), jsonlite (bodies), curl (requests) and
# withr (clean-up when a test ends)
skip_without_server_packages <- function() {
  skip_without_launcher_packages()
  for (pkg in c("openssl", "jsonlite", "curl", "withr")) {
    testthat::skip_if_not_installed(pkg)
  }
}

# A context of the fixture whose RAVE server listens on 127.0.0.1 and a random
# free port; the server stops when the calling test ends
server_context <- function(app, fx, env = parent.frame()) {
  ctx <- fixture_context(app, fx, env = env)
  expect_true(app$remote_server_start(ctx, "127.0.0.1", launcher_free_port()), info = ctx$remote$error)
  asNamespace("withr")$defer(app$remote_server_stop(ctx), envir = env)
  ctx
}

# Adds group `group` with `profile` to the server's groups.dcf
add_group <- function(ctx, group, profile) {
  ravemanager:::update_records(
    ravemanager:::remote_table_path(ctx$paths, "groups"), ravemanager:::remote_tables$groups,
    function(table) ravemanager:::add_record(table, list(Group = group, Profile = profile))
  )
}

# A client of user `user` ("<group>:<name>") of the server at `ip`, from the
# key the server user gave (`key_text`): a key pair of its own, and the keys
# both sides derive from it, `k_pair` for the handshake and `k_user` after
api_client <- function(user, key_text, ip = "127.0.0.1") {
  pair <- ravemanager:::remote_keygen()
  shared <- ravemanager:::remote_shared(pair$private, ravemanager:::remote_parse_key(key_text))
  public <- ravemanager:::remote_b64(pair$public)
  list(
    user = user, ip = ip, public = public,
    k_pair = ravemanager:::remote_pair_key(shared, ip, user, public),
    k_user = ravemanager:::remote_user_key(shared, ip, user)
  )
}

# An HTTP request to the server on `port` of 127.0.0.1, made while later's
# loop is pumped (httpuv answers there): list(status, body (text), content
# (bytes), mac (X-RAVE-MAC, or NULL), json (the body parsed; NULL when empty))
api_fetch <- function(port, method, path, query = "", body = NULL, auth = NULL, timeout = 30) {
  curl <- asNamespace("curl")
  later <- asNamespace("later")
  handle <- curl$new_handle()
  curl$handle_setopt(handle, customrequest = method, connecttimeout = 3, timeout = timeout)
  headers <- c(Expect = "")
  if (!is.null(auth)) {
    headers[["Authorization"]] <- auth
  }
  if (!is.null(body)) {
    curl$handle_setopt(handle, postfields = body)
    headers[["Content-Type"]] <- "application/json"
  }
  curl$handle_setheaders(handle, .list = as.list(headers))
  url <- sprintf("http://127.0.0.1:%d%s%s", as.integer(port), path, if (nzchar(query)) paste0("?", query) else "")
  pool <- curl$new_pool()
  result <- NULL
  curl$curl_fetch_multi(
    url, done = function(res) result <<- res, fail = function(why) result <<- list(failed = why),
    pool = pool, handle = handle
  )
  deadline <- Sys.time() + timeout + 5
  while (is.null(result) && Sys.time() < deadline) {
    curl$multi_run(timeout = 0.05, poll = TRUE, pool = pool)
    later$run_now(0.05)
  }
  if (is.null(result) || !is.null(result$failed)) {
    stop("no reply from the RAVE server: ", if (is.null(result)) "timed out" else result$failed)
  }
  fields <- curl$parse_headers_list(result$headers)
  text <- rawToChar(result$content)
  list(
    status = result$status_code, body = text, content = result$content, mac = fields[["x-rave-mac"]],
    json = if (nzchar(text)) asNamespace("jsonlite")$fromJSON(text, simplifyVector = FALSE)
  )
}

# A request of `client` to the server of `ctx`, signed as the API says:
# RAVE-HMAC-SHA256 with k_user, or with `pair` the handshake's RAVE-PAIR with
# k_pair. `time`, `nonce` and `key` change what is signed. The result of
# api_fetch() with the request's `nonce` and `auth` (its Authorization).
api_request <- function(ctx, client, method, path, body = NULL, query = "", time = Sys.time(),
                        nonce = ravemanager:::remote_nonce(), key = NULL, pair = FALSE) {
  text <- if (is.null(body) || is.character(body)) body else ravemanager:::remote_json(body)
  if (is.null(key)) {
    key <- if (pair) client$k_pair else client$k_user
  }
  stamp <- sprintf("%.0f", as.numeric(time))
  signed <- ravemanager:::remote_signed_text(method, path, query, ctx$remote$address, stamp, nonce, text)
  mac <- ravemanager:::remote_b64(ravemanager:::remote_hmac(key, signed))
  fields <- c(user = client$user, time = stamp, nonce = nonce, mac = mac)
  if (pair) {
    fields <- c(user = client$user, key = client$public, time = stamp, nonce = nonce, mac = mac)
  }
  auth <- ravemanager:::remote_auth_header(if (pair) "RAVE-PAIR" else "RAVE-HMAC-SHA256", fields)
  result <- api_fetch(ctx$remote$port, method, path, query, text, auth)
  result$nonce <- nonce
  result$auth <- auth
  result
}

# Whether reply `result` (api_request()) carries the MAC of `key`
api_verified <- function(result, key) {
  !is.null(result$mac) && ravemanager:::remote_mac_equal(
    result$mac, ravemanager:::remote_reply_mac(key, result$nonce, result$status, result$content)
  )
}

# Adds user `name` of `group` bound to the server's address and connects a
# client of it (the handshake); the client
connect_user <- function(ctx, group, name) {
  added <- ravemanager:::remote_user_add(group, name, ctx$remote$address, ctx$paths)
  client <- api_client(added$user, added$key_text, ctx$remote$address)
  reply <- api_request(ctx, client, "POST", "/api/v1/handshake", pair = TRUE)
  expect_identical(reply$status, 201L, info = reply$body)
  client
}

# A stopped session `id` in the fixture's session folder, with its job of
# `user` ("" for this Mac's user); the job's id
session_with_job <- function(ctx, fx, id, user = "") {
  dir.create(file.path(fx$session_root, id), recursive = TRUE, showWarnings = FALSE)
  ravemanager:::jobs_add(
    "rave_session", meta = id, user = user, address = if (nzchar(user)) "127.0.0.1" else "",
    client = if (nzchar(user)) "127.0.0.1" else "", paths = ctx$paths
  )
}

# Runs the supervisor and later's loop until `condition()` is TRUE; FALSE
# when `timeout` seconds pass first
pump_until <- function(app, ctx, condition, timeout = 120) {
  wait_until(function() {
    app$supervisor_tick(ctx$supervisor)
    asNamespace("later")$run_now(0.01)
    isTRUE(condition())
  }, timeout = timeout, interval = 0.1)
}

# The session the stand-in made for a new job (its folder ends in NEW1), once
# it runs; NA until then
running_new_session <- function(fx) {
  ids <- list.files(fx$session_root, pattern = "NEW1$")
  if (length(ids) == 1 && identical(unname(server_dcf(fx, ids)["Status"]), "running")) ids else NA_character_
}

# The `status` and error code of each reply in `replies`, as "<status> <code>"
status_codes <- function(replies) {
  vapply(replies, function(reply) {
    code <- if (is.list(reply$json$error)) reply$json$error$code else ""
    trimws(paste(reply$status, code))
  }, "")
}

# ---- handshake and signatures ----

test_that("a handshake for an added user succeeds once, and a second gets 409", {
  skip_without_server_packages()
  app <- launcher_app_env()
  fx <- new_launcher_fixture()
  ctx <- server_context(app, fx)
  added <- ravemanager:::remote_user_add("", "alice", "127.0.0.1", ctx$paths)
  client <- api_client(added$user, added$key_text)

  reply <- api_request(ctx, client, "POST", "/api/v1/handshake", pair = TRUE)
  expect_identical(reply$status, 201L, info = reply$body)
  expect_true(api_verified(reply, client$k_pair))
  expect_identical(reply$json$user$name, "alice")
  expect_identical(reply$json$user$group, "(no-group)")
  # "(no-group)" without a row starts with the default profile, named as the
  # launcher names it: no path
  expect_identical(
    reply$json$user$profile, app$launcher_profile_label(fx$profile, app$launcher_profile_choices(ctx))
  )
  expect_identical(reply$json$server$api, 1L)
  expect_identical(reply$json$server$build, fx$build_id)
  expect_identical(reply$json$server$name, Sys.info()[["nodename"]])
  expect_identical(reply$json$server$capabilities$jobs, list("rave_session"))
  users <- ravemanager:::remote_users_read(ctx$paths)
  expect_identical(users$ClientKey, client$public)
  expect_identical(users$Client, "127.0.0.1")
  expect_match(users$Connected, iso_pattern)

  # From now on the user's requests are signed with k_user
  me <- api_request(ctx, client, "GET", "/api/v1/me")
  expect_identical(me$status, 200L, info = me$body)
  expect_true(api_verified(me, client$k_user))
  expect_identical(me$json$user$name, "alice")

  # The copied key is used once: another client with it is refused, the first
  # one stays, and the other's keys sign nothing
  other <- api_client(added$user, added$key_text)
  again <- api_request(ctx, other, "POST", "/api/v1/handshake", pair = TRUE)
  expect_identical(status_codes(list(again)), "409 conflict")
  expect_true(api_verified(again, other$k_pair))
  expect_identical(ravemanager:::remote_users_read(ctx$paths)$ClientKey, client$public)
  expect_identical(status_codes(list(api_request(ctx, other, "GET", "/api/v1/me"))), "401 bad-mac")
})

test_that("a wrong key, a replay, a skewed clock, an unknown user, a body over 64 KB and an unknown path are refused", {
  skip_without_server_packages()
  app <- launcher_app_env()
  fx <- new_launcher_fixture()
  ctx <- server_context(app, fx)
  client <- connect_user(ctx, "", "alice")
  port <- ctx$remote$port

  wrong <- api_request(ctx, client, "GET", "/api/v1/me", key = as.raw(1:32))
  first <- api_request(ctx, client, "GET", "/api/v1/jobs")
  # The same request again, as it was sent
  replay <- api_fetch(port, "GET", "/api/v1/jobs", auth = first$auth)
  late <- api_request(ctx, client, "GET", "/api/v1/me", time = Sys.time() - 400)
  nobody <- api_request(ctx, modifyList(client, list(user = "(no-group):nobody")), "GET", "/api/v1/me")
  big <- api_request(ctx, client, "POST", "/api/v1/jobs", body = strrep("x", 65537))
  nothing <- api_request(ctx, client, "GET", "/api/v1/nothing")
  outside <- api_fetch(port, "GET", "/")
  bare <- api_fetch(port, "GET", "/api/v1/me")
  expect_identical(
    status_codes(list(wrong, first, replay, late, nobody, big, nothing, outside, bare)),
    c("401 bad-mac", "200", "401 replay", "401 clock", "401 unknown-user", "400 bad-request",
      "404 not-found", "404 not-found", "401 unauthorized")
  )
  # The clock's refusal gives the server's time, in UTC
  expect_match(late$json$error$server_time, "^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$")
  expect_match(late$json$error$message, late$json$error$server_time, fixed = TRUE)
  # An unknown user is unknown at this address
  expect_match(nobody$json$error$message, "(no-group):nobody at 127.0.0.1", fixed = TRUE)

  # A user bound to another address of the server (it moved, or a typo) is
  # not known here, even with the right key
  moved <- ravemanager:::remote_user_add("", "bob", "10.0.0.5", ctx$paths)
  bob <- api_client(moved$user, moved$key_text, "127.0.0.1")
  expect_identical(
    status_codes(list(api_request(ctx, bob, "POST", "/api/v1/handshake", pair = TRUE))), "401 unknown-user"
  )
  # Nothing was started
  expect_identical(stand_in_calls(fx), character())
})

test_that("the server forgets the nonces it took when it starts again, as REMOTE-API.md says", {
  skip_without_server_packages()
  app <- launcher_app_env()
  fx <- new_launcher_fixture()
  ctx <- server_context(app, fx)
  client <- connect_user(ctx, "", "alice")
  first <- api_request(ctx, client, "GET", "/api/v1/me")
  # Off, then On again at the same address (the port is not signed)
  app$remote_server_stop(ctx)
  expect_true(app$remote_server_start(ctx, "127.0.0.1", launcher_free_port()), info = ctx$remote$error)
  # The same request, signed less than 5 minutes ago, is taken once more,
  # then refused as before
  again <- api_fetch(ctx$remote$port, "GET", "/api/v1/me", auth = first$auth)
  third <- api_fetch(ctx$remote$port, "GET", "/api/v1/me", auth = first$auth)
  expect_identical(status_codes(list(first, again, third)), c("200", "200", "401 replay"))
  # The API's document says so, rather than that no request can be sent again
  doc <- gsub("\\s+", " ", paste(readLines(file.path(launcher_repo(), "inst", "launcher", "REMOTE-API.md")), collapse = " "))
  expect_match(doc, "It remembers the nonces in memory only", fixed = TRUE)
  expect_no_match(doc, "cannot forge or replay them", fixed = TRUE)
})

test_that("every reply to a known user is signed", {
  skip_without_server_packages()
  app <- launcher_app_env()
  fx <- new_launcher_fixture()
  ctx <- server_context(app, fx)
  client <- connect_user(ctx, "", "alice")
  first <- api_request(ctx, client, "GET", "/api/v1/jobs")
  replies <- list(
    me = api_request(ctx, client, "GET", "/api/v1/me"),
    jobs = first,
    # A request signed with another key is still answered with the user's
    wrong = api_request(ctx, client, "GET", "/api/v1/me", key = as.raw(1:32)),
    replay = api_request(ctx, client, "GET", "/api/v1/jobs", nonce = first$nonce),
    late = api_request(ctx, client, "GET", "/api/v1/me", time = Sys.time() + 400),
    big = api_request(ctx, client, "POST", "/api/v1/jobs", body = strrep("x", 65537)),
    nothing = api_request(ctx, client, "DELETE", "/api/v1/jobs"),
    other = api_request(ctx, client, "POST", "/api/v1/jobs/job-261216-000000-NONE/stop")
  )
  expect_identical(
    unname(status_codes(replies)),
    c("200", "200", "401 bad-mac", "401 replay", "401 clock", "400 bad-request", "404 not-found", "404 not-found")
  )
  for (name in names(replies)) {
    expect_true(api_verified(replies[[name]], client$k_user), info = name)
  }
  # A user the server does not know gets no MAC
  nobody <- api_request(ctx, modifyList(client, list(user = "(no-group):nobody")), "GET", "/api/v1/me")
  expect_null(nobody$mac)
})

# ---- jobs ----

test_that("GET /jobs shows a group's jobs to its members, only your own in (no-group), and never the server user's", {
  skip_without_server_packages()
  app <- launcher_app_env()
  fx <- new_launcher_fixture()
  ctx <- server_context(app, fx)
  add_group(ctx, "lab-a", fx$profile)
  alice <- connect_user(ctx, "lab-a", "alice")
  bob <- connect_user(ctx, "lab-a", "bob")
  carol <- connect_user(ctx, "", "carol")
  dave <- connect_user(ctx, "", "dave")
  ids <- sprintf("session-251213-1015%02d-EST-AA0%d", 1:5, 1:5)
  jobs <- c(
    session_with_job(ctx, fx, ids[[1]], "lab-a:alice"),
    session_with_job(ctx, fx, ids[[2]], "lab-a:bob"),
    session_with_job(ctx, fx, ids[[3]], "(no-group):carol"),
    session_with_job(ctx, fx, ids[[4]], "(no-group):dave"),
    session_with_job(ctx, fx, ids[[5]])
  )
  listed <- function(client) {
    reply <- api_request(ctx, client, "GET", "/api/v1/jobs")
    expect_identical(reply$status, 200L, info = reply$body)
    reply$json$jobs
  }
  seen <- listed(alice)
  expect_setequal(vapply(seen, function(job) job$id, ""), jobs[1:2])
  mine <- seen[[match(jobs[[1]], vapply(seen, function(job) job$id, ""))]]
  theirs <- seen[[match(jobs[[2]], vapply(seen, function(job) job$id, ""))]]
  expect_identical(mine$type, "rave_session")
  expect_identical(mine$meta, ids[[1]])
  expect_identical(mine$status, "stopped")
  # Times in the API are in UTC (the stores keep this Mac's offset)
  expect_match(mine$created, "^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$")
  expect_identical(mine$owner, list(user = "lab-a:alice", you = TRUE))
  expect_identical(theirs$owner, list(user = "lab-a:bob", you = FALSE))
  expect_null(mine$url)
  expect_setequal(vapply(listed(bob), function(job) job$id, ""), jobs[1:2])
  expect_identical(vapply(listed(carol), function(job) job$id, ""), jobs[[3]])
  expect_identical(vapply(listed(dave), function(job) job$id, ""), jobs[[4]])
})

test_that("POST /jobs starts a stand-in session on 127.0.0.1 with the group's profile and records its job", {
  skip_without_server_packages()
  app <- launcher_app_env()
  fx <- new_launcher_fixture()
  ctx <- server_context(app, fx)
  add_group(ctx, "lab-a", fx$profile)
  alice <- connect_user(ctx, "lab-a", "alice")

  reply <- api_request(ctx, alice, "POST", "/api/v1/jobs", body = list(type = "rave_session", port = NULL))
  expect_identical(reply$status, 202L, info = reply$body)
  expect_true(api_verified(reply, alice$k_user))
  job <- reply$json$job$id
  expect_match(job, "^job-[0-9]{6}-[0-9]{6}-[A-Z0-9]{4}$")
  expect_identical(reply$json$job$status, "starting")
  expect_true(reply$json$job$owner$you)
  expect_true(pump_until(app, ctx, function() !is.na(running_new_session(fx))),
              info = paste(stand_in_calls(fx), collapse = "\n"))
  id <- running_new_session(fx)
  calls <- stand_in_calls(fx)
  expect_identical(calls[[1]], paste0(fx$profile, "|session new"))
  expect_match(calls[[2]], sprintf("|start --session %s --host 127.0.0.1 --port", id), fixed = TRUE)
  record <- server_dcf(fx, id)
  expect_identical(record[["Host"]], "127.0.0.1")
  # One job, the user's, with its session
  jobs <- ravemanager:::jobs_read(ctx$paths)
  expect_identical(jobs$Job, job)
  expect_identical(jobs$Meta, id)
  expect_identical(jobs$User, "lab-a:alice")
  expect_identical(jobs$Address, "127.0.0.1")
  expect_identical(jobs$Client, "127.0.0.1")
  # It opens on the user's computer, not here
  expect_identical(ctx$test_record$opened, character())
  expect_identical(ctx$message$text, sprintf("lab-a:alice started %s (%s) at 127.0.0.1:%s.", job, id, record[["Port"]]))

  listing <- api_request(ctx, alice, "GET", "/api/v1/jobs")$json$jobs
  expect_length(listing, 1L)
  expect_identical(listing[[1]]$status, "running")
  expect_identical(listing[[1]]$meta, id)
  expect_identical(listing[[1]]$host, "127.0.0.1")
  expect_identical(listing[[1]]$port, as.integer(record[["Port"]]))
  expect_identical(listing[[1]]$url, sprintf("http://127.0.0.1:%s/", record[["Port"]]))

  # Another type, or a port that is not one, starts nothing
  expect_identical(
    status_codes(list(
      api_request(ctx, alice, "POST", "/api/v1/jobs", body = list(type = "jupyter")),
      api_request(ctx, alice, "POST", "/api/v1/jobs", body = list(type = "rave_session", port = 80L)),
      api_request(ctx, alice, "POST", "/api/v1/jobs", body = "{not json")
    )),
    c("400 bad-request", "400 bad-request", "400 bad-request")
  )
  expect_length(stand_in_calls(fx), 2L)
})

test_that("a member may open but not stop another member's job, and the owner stops and starts it again", {
  skip_without_server_packages()
  app <- launcher_app_env()
  fx <- new_launcher_fixture()
  ctx <- server_context(app, fx)
  add_group(ctx, "lab-a", fx$profile)
  alice <- connect_user(ctx, "lab-a", "alice")
  bob <- connect_user(ctx, "lab-a", "bob")
  carol <- connect_user(ctx, "", "carol")
  job <- api_request(ctx, alice, "POST", "/api/v1/jobs", body = list(type = "rave_session"))$json$job$id
  expect_true(pump_until(app, ctx, function() !is.na(running_new_session(fx))))
  id <- running_new_session(fx)

  # bob sees it with its address, to open it
  seen <- api_request(ctx, bob, "GET", "/api/v1/jobs")$json$jobs
  expect_identical(seen[[1]]$id, job)
  expect_identical(seen[[1]]$owner$you, FALSE)
  expect_match(seen[[1]]$url, "^http://127.0.0.1:[0-9]+/$")
  # Only alice stops or starts it; for carol, of no group, it is not there
  path <- sprintf("/api/v1/jobs/%s/stop", job)
  refused <- list(
    api_request(ctx, bob, "POST", path),
    api_request(ctx, bob, "POST", sprintf("/api/v1/jobs/%s/start", job)),
    api_request(ctx, carol, "POST", path)
  )
  expect_identical(status_codes(refused), c("403 forbidden", "403 forbidden", "404 not-found"))
  expect_true(api_verified(refused[[1]], bob$k_user))
  expect_false(any(grepl("|host job stop", stand_in_calls(fx), fixed = TRUE)))

  stop <- api_request(ctx, alice, "POST", path)
  expect_identical(stop$status, 202L, info = stop$body)
  expect_true(pump_until(app, ctx, function() identical(unname(server_dcf(fx, id)["Status"]), "stopped"), 60))
  expect_true(any(grepl(sprintf("|host job stop %s", job), stand_in_calls(fx), fixed = TRUE)))
  # Stopped already
  expect_identical(status_codes(list(api_request(ctx, alice, "POST", path))), "409 conflict")

  # Started again: the same job and session, on 127.0.0.1 again
  start <- api_request(ctx, alice, "POST", sprintf("/api/v1/jobs/%s/start", job), body = list(port = NULL))
  expect_identical(start$status, 202L, info = start$body)
  expect_true(pump_until(app, ctx, function() identical(unname(server_dcf(fx, id)["Status"]), "running")))
  starts <- grep(sprintf("|start --session %s --host 127.0.0.1 --port", id), stand_in_calls(fx), fixed = TRUE)
  expect_length(starts, 2L)
  jobs <- ravemanager:::jobs_read(ctx$paths)
  expect_identical(jobs$Job, job)
  expect_identical(jobs$User, "lab-a:alice")
  # Running: it cannot start twice
  expect_identical(
    status_codes(list(api_request(ctx, alice, "POST", sprintf("/api/v1/jobs/%s/start", job)))), "409 conflict"
  )
})

test_that("DELETE /me stops the user's sessions and removes the user", {
  skip_without_server_packages()
  app <- launcher_app_env()
  fx <- new_launcher_fixture()
  ctx <- server_context(app, fx)
  add_group(ctx, "lab-a", fx$profile)
  alice <- connect_user(ctx, "lab-a", "alice")
  bob <- connect_user(ctx, "lab-a", "bob")
  job <- api_request(ctx, alice, "POST", "/api/v1/jobs", body = list(type = "rave_session"))$json$job$id
  expect_true(pump_until(app, ctx, function() !is.na(running_new_session(fx))))
  id <- running_new_session(fx)

  reply <- api_request(ctx, alice, "DELETE", "/api/v1/me")
  expect_identical(reply$status, 202L, info = reply$body)
  expect_true(api_verified(reply, alice$k_user))
  expect_identical(reply$json$removed, "lab-a:alice")
  expect_identical(reply$json$stopping, list(job))
  expect_true(pump_until(app, ctx, function() identical(unname(server_dcf(fx, id)["Status"]), "stopped"), 60))
  expect_true(any(grepl(sprintf("|host job stop %s", job), stand_in_calls(fx), fixed = TRUE)))
  expect_identical(ravemanager:::remote_users_read(ctx$paths)$User, "lab-a:bob")
  expect_null(ravemanager:::secret_get(ravemanager:::remote_user_key_service, "lab-a:alice", paths = ctx$paths))
  # The session stays on this Mac, the server user's now
  jobs <- ravemanager:::jobs_read(ctx$paths)
  expect_identical(jobs$Job, job)
  expect_identical(c(jobs$User, jobs$Address), c("", ""))
  expect_identical(status_codes(list(api_request(ctx, alice, "GET", "/api/v1/me"))), "401 unknown-user")
  expect_length(api_request(ctx, bob, "GET", "/api/v1/jobs")$json$jobs, 0L)
})

# ---- the server and the launcher ----

test_that("a user added by a command is known without a restart", {
  skip_without_server_packages()
  app <- launcher_app_env()
  fx <- new_launcher_fixture()
  ctx <- server_context(app, fx)
  # As `rave host user add` in Terminal adds it: another R, on this checkout's
  # ravemanager
  lib <- use_checkout_ravemanager()
  added <- asNamespace("processx")$run(
    file.path(R.home("bin"), "Rscript"),
    c("--vanilla", "-e", sprintf(
      "cat(ravemanager:::remote_user_add('', 'erin', '127.0.0.1', ravemanager:::launcher_paths(%s))$key_text)",
      deparse(fx$home)
    )),
    env = c("current", R_LIBS = paste(c(lib, .libPaths()), collapse = ":")), error_on_status = FALSE
  )
  expect_identical(added$status, 0L, info = added$stderr)
  client <- api_client("(no-group):erin", added$stdout)
  reply <- api_request(ctx, client, "POST", "/api/v1/handshake", pair = TRUE)
  expect_identical(reply$status, 201L, info = reply$body)
  expect_identical(api_request(ctx, client, "GET", "/api/v1/me")$json$user$name, "erin")
})

test_that("the server cannot listen on an address that is not this Mac's, and says why", {
  skip_without_server_packages()
  app <- launcher_app_env()
  fx <- new_launcher_fixture()
  ctx <- fixture_context(app, fx)
  ctx$addresses <- function() "127.0.0.1"
  expect_false(app$remote_server_start(ctx, "10.0.0.5", launcher_free_port()))
  expect_identical(ctx$remote$status, "error")
  expect_match(ctx$remote$error, "10.0.0.5 is not an address of this Mac", fixed = TRUE)
  expect_false(app$remote_server_start(ctx, "127.0.0.1", 80))
  expect_match(ctx$remote$error, "from 1024 to 65535", fixed = TRUE)
  expect_null(ctx$remote$server)
  # Off again: no error to show
  app$remote_server_stop(ctx)
  expect_identical(c(ctx$remote$status, ctx$remote$error), c("off", ""))
})

test_that("the listener goes when the launcher stops, and ServerEnabled brings it back", {
  skip_without_server_packages()
  fx <- new_fake_root()
  port <- launcher_free_port()
  api_port <- launcher_free_port()
  paths <- ravemanager:::launcher_paths(fx$home)
  settings <- ravemanager:::launcher_settings_defaults()
  settings[c("ServerEnabled", "ServerAddress", "ServerPort")] <- c("yes", "127.0.0.1", api_port)
  dir.create(dirname(paths$settings), recursive = TRUE, showWarnings = FALSE)
  ravemanager:::write_launcher_settings(settings, paths$settings)
  # The launcher's R goes on after the launcher stops, so the listener must
  # go with the launcher, not with the process
  launcher <- start_vanilla_r(fx, sprintf(paste(
    "status <- ravemanager::start_launcher(port = %d, launch_browser = FALSE)",
    "cat('status:', status, '\\n')", "Sys.sleep(60)", sep = "; "
  ), port), libs = fx$lib)
  expect_true(wait_for_launcher(fx, launcher, port), info = paste(vanilla_output(launcher), collapse = "\n"))
  expect_true(wait_until(function() ravemanager:::port_answers(api_port, timeout = 1), 30))
  expect_match(launcher_http_get(api_port, "/api/v1/me"), "^HTTP/1.[01] 401")

  tools::pskill(launcher$pid, tools::SIGINT)
  expect_true(wait_until(function() any(grepl("^status: 0", vanilla_output(launcher))), 30),
              info = paste(vanilla_output(launcher), collapse = "\n"))
  expect_true(launcher$process$is_alive())
  expect_false(ravemanager:::port_accepts(api_port))
  log <- readLines(file.path(fx$home, "Library", "Logs", "RAVE", "Launcher", "launcher.log"))
  expect_true(any(grepl(sprintf("RAVE server listens on 127.0.0.1:%d", api_port), log, fixed = TRUE)))
  expect_true(any(grepl(sprintf("RAVE server stopped listening on 127.0.0.1:%d", api_port), log, fixed = TRUE)))
})

# ---- jobs a start works on ----

test_that("a job a start works on is starting, also once its session is made", {
  skip_without_server_packages()
  app <- launcher_app_env()
  id <- "session-261216-101500-EST-AB12"
  job <- data.frame(
    Job = "job-261216-101500-AB12", Type = "rave_session", Meta = id, Created = "2026-12-16T10:15:00-05:00",
    User = "lab-a:alice", Address = "127.0.0.1", Client = "127.0.0.1", Error = "", stringsAsFactors = FALSE
  )
  # Made by `rave session new`, not started yet
  listed <- data.frame(id = id, status = "stopped", host = NA, port = NA, url = NA, stringsAsFactors = FALSE)
  caller <- list(User = "lab-a:alice", Group = "lab-a")
  expect_identical(app$remote_job_view(job, listed, caller, pending = job$Job)$status, "starting")
  expect_identical(app$remote_job_view(job, listed, caller)$status, "stopped")
})

test_that("the API gives the time a job was made in UTC, as ISO 8601 ending in Z", {
  skip_without_server_packages()
  app <- launcher_app_env()
  job <- data.frame(
    Job = "job-261214-153102-AB12", Type = "rave_session", Meta = "", Created = "2026-12-14T15:31:02-05:00",
    User = "lab-a:alice", Address = "127.0.0.1", Client = "127.0.0.1", Error = "", stringsAsFactors = FALSE
  )
  caller <- list(User = "lab-a:alice", Group = "lab-a")
  expect_identical(app$remote_job_view(job, NULL, caller)$created, "2026-12-14T20:31:02Z")
  # A time that cannot be read is null, not a guess
  job$Created <- "yesterday"
  expect_null(app$remote_job_view(job, NULL, caller)$created)
})

# ---- rave remote ----

# A scratch HOME for the client side: the account that runs `rave remote`
client_home <- function(env = parent.frame()) {
  home <- gsub("/+", "/", tempfile("client-home-"))
  dir.create(home)
  asNamespace("withr")$defer(unlink(home, recursive = TRUE), envir = env)
  home
}

# The launcher_paths() of the client account at `home`
client_paths <- function(home) {
  ravemanager:::launcher_paths(home)
}

# Runs `rave remote <args>` as bin/rave runs it: another R, on this
# checkout's ravemanager, with HOME at `home` (the client's account), while
# this R pumps later's loop, where the server answers, and with `ctx` the
# launcher's supervisor, which starts and stops sessions. list(status, out
# (the lines of standard output), err (standard error as one text))
remote_cli <- function(home, args, app = NULL, ctx = NULL, env = character(), timeout = 120) {
  lib <- use_checkout_ravemanager()
  proc <- asNamespace("processx")$process$new(
    file.path(R.home("bin"), "Rscript"),
    c("--vanilla", "-e", "quit(save = 'no', status = ravemanager:::remote_command(commandArgs(TRUE)))", args),
    env = c("current", HOME = home, R_LIBS = paste(c(lib, .libPaths()), collapse = ":"), RAVE_RESULT_FILE = "", env),
    stdout = "|", stderr = "|"
  )
  out <- character()
  err <- character()
  deadline <- Sys.time() + timeout
  while (proc$is_alive() && Sys.time() < deadline) {
    if (!is.null(ctx)) {
      app$supervisor_tick(ctx$supervisor)
    }
    asNamespace("later")$run_now(0.05)
    out <- c(out, proc$read_output_lines())
    err <- c(err, proc$read_error_lines())
  }
  if (proc$is_alive()) {
    proc$kill()
    stop("rave remote did not end in ", timeout, " s: ", paste(err, collapse = "\n"))
  }
  proc$wait()
  out <- c(out, proc$read_all_output_lines())
  err <- c(err, proc$read_all_error_lines())
  list(status = proc$get_exit_status(), out = out, err = paste(err, collapse = "\n"))
}

# --addr for the server of `ctx`
cli_addr <- function(ctx) {
  sprintf("--addr=127.0.0.1:%d", ctx$remote$port)
}

# Adds user `name` of `group` on the server of `ctx`, then at the client
# account `home` with `rave remote ... user add` and the key the server
# gave; what remote_user_add() gave
cli_add_user <- function(app, ctx, home, group, name) {
  added <- ravemanager:::remote_user_add(group, name, ctx$remote$address, ctx$paths)
  res <- remote_cli(home, c(
    cli_addr(ctx), "user", "add", if (nzchar(group)) paste0("--group=", group), paste0("--key=", added$key_text), name
  ), app, ctx)
  expect_identical(res$status, 0L, info = res$err)
  added
}

# A server on 127.0.0.1 and a free port that is not a RAVE server: it
# answers every request with `status` and the JSON text `body`, with
# X-RAVE-MAC `mac` when given. It stops when the calling test ends. Its port.
fake_api_server <- function(status, body, mac = NULL, env = parent.frame()) {
  port <- launcher_free_port()
  headers <- list(`Content-Type` = "application/json")
  if (!is.null(mac)) {
    headers[["X-RAVE-MAC"]] <- mac
  }
  httpuv <- asNamespace("httpuv")
  server <- httpuv$startServer("127.0.0.1", port, list(call = function(req) {
    list(status = as.integer(status), headers = headers, body = body)
  }), quiet = TRUE)
  asNamespace("withr")$defer(httpuv$stopServer(server), envir = env)
  port
}

# Saves user `name` of `group` of the server at 127.0.0.1:`port` at the
# client account `home`, with keys no server knows; the user
save_client_user <- function(home, port, group, name) {
  user <- ravemanager:::remote_user_id(group, name)
  user_key <- ravemanager:::remote_keygen()
  client_key <- ravemanager:::remote_keygen()
  ravemanager:::remote_connection_save(
    list(ip = "127.0.0.1", port = as.integer(port)), user,
    c(Profile = "lab (User)", ServerName = "server-mac",
      Fingerprint = ravemanager:::remote_fingerprint(user_key$public), Connected = ravemanager:::iso_time()),
    ravemanager:::remote_connection_secret(user_key$public, client_key$private),
    client_paths(home)
  )
  user
}

# The session of job `job` on the server of `ctx` (its Meta), and the
# Status of its server.dcf ("" until it has one)
job_session <- function(ctx, job) {
  jobs <- ravemanager:::jobs_read(ctx$paths)
  jobs$Meta[jobs$Job == job]
}

session_status_of <- function(fx, id) {
  if (!length(id) || !nzchar(id)) {
    return("")
  }
  status <- unname(server_dcf(fx, id)["Status"])
  if (length(status) == 1 && !is.na(status)) status else ""
}

test_that("rave remote user add saves the user and its key, and user list checks it", {
  skip_without_server_packages()
  app <- launcher_app_env()
  fx <- new_launcher_fixture()
  ctx <- server_context(app, fx)
  add_group(ctx, "lab-a", fx$profile)
  added <- ravemanager:::remote_user_add("lab-a", "alice", "127.0.0.1", ctx$paths)
  home <- client_home()
  result <- tempfile("result-", fileext = ".dcf")
  port <- ctx$remote$port
  node <- Sys.info()[["nodename"]]
  label <- app$launcher_profile_label(fx$profile, app$launcher_profile_choices(ctx))

  res <- remote_cli(home, c(cli_addr(ctx), "user", "add", "--group=lab-a", paste0("--key=", added$key_text), "alice"),
                    app, ctx, env = c(RAVE_RESULT_FILE = result))
  expect_identical(res$status, 0L, info = res$err)
  expect_identical(res$out, sprintf(
    "Added lab-a:alice of the RAVE server %s at 127.0.0.1:%d (fingerprint %s); its sessions start with the profile %s.",
    node, port, added$fingerprint, label
  ))
  saved <- ravemanager:::remote_connections_read(client_paths(home))
  expect_identical(nrow(saved), 1L)
  expect_identical(
    unlist(saved[1, c("Address", "Port", "Group", "Name", "Profile", "ServerName", "Fingerprint")]),
    c(Address = "127.0.0.1", Port = as.character(port), Group = "lab-a", Name = "alice", Profile = label,
      ServerName = node, Fingerprint = added$fingerprint)
  )
  expect_match(saved$Connected, iso_pattern)
  secret <- ravemanager:::secret_get("RAVE remote key", "127.0.0.1 lab-a:alice", paths = client_paths(home))
  expect_match(secret, "^1;[A-Za-z0-9+/]+=*;[A-Za-z0-9+/]+=*$")
  # The server keeps the client's key: the copied key is used up
  expect_true(nzchar(ravemanager:::remote_users_read(ctx$paths)$ClientKey))
  # What the launcher's page reads
  written <- ravemanager:::read_state_dcf(result)
  expect_identical(
    written[c("Status", "User", "Address", "Port", "Fingerprint", "Profile", "ServerName")],
    c(Status = "ok", User = "lab-a:alice", Address = "127.0.0.1", Port = as.character(port),
      Fingerprint = added$fingerprint, Profile = label, ServerName = node)
  )

  # Checked with GET /me, at the port saved
  res <- remote_cli(home, c("--addr=127.0.0.1", "user", "list"), app, ctx)
  expect_identical(res$status, 0L, info = res$err)
  expect_identical(res$out, paste(
    sprintf("127.0.0.1:%d", port), "lab-a:alice", label, node, saved$Connected, "ok", sep = "\t"
  ))

  # The key again: the server refuses (409), and what is saved stays
  res <- remote_cli(home, c(cli_addr(ctx), "user", "add", "--group=lab-a", paste0("--key=", added$key_text), "alice"),
                    app, ctx)
  expect_identical(res$status, 1L)
  expect_match(res$err, "rave remote user add: lab-a:alice has connected already: the key is used once.", fixed = TRUE)
  expect_identical(
    ravemanager:::secret_get("RAVE remote key", "127.0.0.1 lab-a:alice", paths = client_paths(home)), secret
  )
})

test_that("a success reply without a valid MAC is an error, and saves nothing", {
  skip_without_server_packages()
  home <- client_home()
  key <- ravemanager:::remote_key_text(ravemanager:::remote_keygen()$public)
  me <- '{"user":{"name":"bob","group":"(no-group)","profile":"lab"},"server":{"name":"other","api":1}}'
  for (mac in list(NULL, ravemanager:::remote_b64(as.raw(1:32)))) {
    port <- fake_api_server(201L, me, mac)
    res <- remote_cli(home, c(sprintf("--addr=127.0.0.1:%d", port), "user", "add", paste0("--key=", key), "bob"))
    expect_identical(res$status, 1L, info = res$err)
    expect_match(res$err, sprintf("The reply is not signed by the RAVE server at 127.0.0.1:%d", port), fixed = TRUE)
    expect_identical(nrow(ravemanager:::remote_connections_read(client_paths(home))), 0L)
    expect_null(ravemanager:::secret_get("RAVE remote key", "127.0.0.1 (no-group):bob", paths = client_paths(home)))
  }
})

test_that("an unverified refusal is shown, marked so, and changes nothing", {
  skip_without_server_packages()
  home <- client_home()
  why <- "There is no user (no-group):bob at 127.0.0.1 on this RAVE server."
  port <- fake_api_server(401L, sprintf('{"error":{"code":"unknown-user","message":"%s"}}', why))
  user <- save_client_user(home, port, "", "bob")
  addr <- sprintf("--addr=127.0.0.1:%d", port)
  marked <- sprintf("%s (unverified: the reply is not signed by the RAVE server at 127.0.0.1:%d)", why, port)
  for (args in list(c(addr, "user", "delete", "bob"), c(addr, "job", "list", "--user=bob"))) {
    res <- remote_cli(home, args)
    expect_identical(res$status, 1L, info = paste(args, collapse = " "))
    expect_match(res$err, marked, fixed = TRUE, info = paste(args, collapse = " "))
  }
  # bob stays: an unverified refusal is never acted on
  saved <- ravemanager:::remote_connections_read(client_paths(home))
  expect_identical(paste0(saved$Group, ":", saved$Name), user)
  res <- remote_cli(home, c(addr, "user", "list"))
  expect_identical(res$status, 0L, info = res$err)
  expect_match(res$out, marked, fixed = TRUE)
})

test_that("two users in two groups on one server: user list checks both, and job list shows each its group's jobs", {
  skip_without_server_packages()
  app <- launcher_app_env()
  fx <- new_launcher_fixture()
  ctx <- server_context(app, fx)
  add_group(ctx, "lab-a", fx$profile)
  add_group(ctx, "lab-b", fx$profile)
  home <- client_home()
  cli_add_user(app, ctx, home, "lab-a", "alice")
  cli_add_user(app, ctx, home, "lab-b", "alice")
  res <- remote_cli(home, c("user", "list"), app, ctx)
  expect_identical(res$status, 0L, info = res$err)
  lines <- strsplit(res$out, "\t", fixed = TRUE)
  expect_identical(vapply(lines, `[[`, "", 2L), c("lab-a:alice", "lab-b:alice"))
  expect_identical(vapply(lines, `[[`, "", 6L), c("ok", "ok"))

  res <- remote_cli(home, c(cli_addr(ctx), "job", "run", "--group=lab-b", "--user=alice", "--no-wait"), app, ctx)
  expect_identical(res$status, 0L, info = res$err)
  expect_length(res$out, 1L)
  job <- res$out[[1]]
  expect_match(job, "^job-[0-9]{6}-[0-9]{6}-[A-Z0-9]{4}$")
  expect_true(pump_until(app, ctx, function() identical(session_status_of(fx, job_session(ctx, job)), "running")))
  jobs <- ravemanager:::jobs_read(ctx$paths)
  expect_identical(jobs$User[jobs$Job == job], "lab-b:alice")
  id <- job_session(ctx, job)
  port <- unname(server_dcf(fx, id)["Port"])

  # lab-b:alice sees it; lab-a:alice does not
  res <- remote_cli(home, c(cli_addr(ctx), "job", "list", "--group=lab-b", "--user=alice"), app, ctx)
  expect_identical(res$status, 0L, info = res$err)
  expect_identical(res$out, paste(
    job, "rave_session", id, "lab-b:alice", sprintf("127.0.0.1:%s", port), "running",
    sprintf("http://127.0.0.1:%s/", port), sep = "\t"
  ))
  res <- remote_cli(home, c(cli_addr(ctx), "job", "list", "--group=lab-a", "--user=alice"), app, ctx)
  expect_identical(res$status, 0L, info = res$err)
  expect_identical(res$out, character())
})

test_that("job run starts a session and prints its job and URL, or with --no-wait only the job", {
  skip_without_server_packages()
  app <- launcher_app_env()
  fx <- new_launcher_fixture()
  ctx <- server_context(app, fx)
  add_group(ctx, "lab-a", fx$profile)
  home <- client_home()
  cli_add_user(app, ctx, home, "lab-a", "alice")
  result <- tempfile("result-", fileext = ".dcf")

  res <- remote_cli(home, c(cli_addr(ctx), "job", "run", "--group=lab-a", "--user=alice"), app, ctx,
                    env = c(RAVE_RESULT_FILE = result))
  expect_identical(res$status, 0L, info = res$err)
  job <- res$out[[1]]
  id <- job_session(ctx, job)
  expect_identical(session_status_of(fx, id), "running")
  port <- unname(server_dcf(fx, id)["Port"])
  expect_identical(res$out, c(job, sprintf("http://127.0.0.1:%s/", port)))
  written <- ravemanager:::read_state_dcf(result)
  expect_identical(written[c("Status", "Job", "URL")], c(Status = "ok", Job = job, URL = res$out[[2]]))
  # On 127.0.0.1, the address alice is bound to; nothing opens here
  expect_match(tail(stand_in_calls(fx), 1), sprintf("|start --session %s --host 127.0.0.1 --port", id), fixed = TRUE)
  expect_identical(ctx$test_record$opened, character())

  # --no-wait, on a port of its own: only the job, whose session starts after
  free <- launcher_free_port()
  res <- remote_cli(home, c(cli_addr(ctx), "job", "run", "--group=lab-a", "--user=alice", "--no-wait",
                            sprintf("--port=%d", free)), app, ctx)
  expect_identical(res$status, 0L, info = res$err)
  expect_length(res$out, 1L)
  second <- res$out[[1]]
  expect_false(identical(second, job))
  expect_true(pump_until(app, ctx, function() identical(session_status_of(fx, job_session(ctx, second)), "running")))
  expect_identical(unname(server_dcf(fx, job_session(ctx, second))["Port"]), as.character(free))

  # A port that is not one starts nothing
  res <- remote_cli(home, c(cli_addr(ctx), "job", "run", "--group=lab-a", "--user=alice", "--port=80"), app, ctx)
  expect_identical(res$status, 1L)
  expect_match(res$err, "--port takes a number from 1024 to 65535.", fixed = TRUE)
})

test_that("job run <job> starts that job's session again, and job stop stops it by id or by --type --session_id", {
  skip_without_server_packages()
  app <- launcher_app_env()
  fx <- new_launcher_fixture()
  ctx <- server_context(app, fx)
  add_group(ctx, "lab-a", fx$profile)
  home <- client_home()
  cli_add_user(app, ctx, home, "lab-a", "alice")
  who <- c("--group=lab-a", "--user=alice")
  res <- remote_cli(home, c(cli_addr(ctx), "job", "run", who), app, ctx)
  expect_identical(res$status, 0L, info = res$err)
  job <- res$out[[1]]
  id <- job_session(ctx, job)

  res <- remote_cli(home, c(cli_addr(ctx), "job", "stop", who, job), app, ctx)
  expect_identical(res$status, 0L, info = res$err)
  expect_identical(res$out, sprintf("%s is stopping.", job))
  expect_true(pump_until(app, ctx, function() identical(session_status_of(fx, id), "stopped"), 60))
  # Stopped already: the server says so
  res <- remote_cli(home, c(cli_addr(ctx), "job", "stop", who, job), app, ctx)
  expect_identical(res$status, 1L)
  expect_match(res$err, sprintf("rave remote job stop: %s is not running.", job), fixed = TRUE)

  # Started again: the same job and session
  res <- remote_cli(home, c(cli_addr(ctx), "job", "run", who, job), app, ctx)
  expect_identical(res$status, 0L, info = res$err)
  expect_identical(res$out[[1]], job)
  expect_match(res$out[[2]], "^http://127.0.0.1:[0-9]+/$")
  expect_identical(job_session(ctx, job), id)
  expect_length(grep(sprintf("|start --session %s --host 127.0.0.1 --port", id), stand_in_calls(fx), fixed = TRUE), 2L)

  # Stopped by its session
  res <- remote_cli(home, c(cli_addr(ctx), "job", "stop", who, "--type=rave_session", paste0("--session_id=", id)),
                    app, ctx)
  expect_identical(res$status, 0L, info = res$err)
  expect_identical(res$out, sprintf("%s is stopping.", job))
  expect_true(pump_until(app, ctx, function() identical(session_status_of(fx, id), "stopped"), 60))
  res <- remote_cli(home, c(cli_addr(ctx), "job", "stop", who, "--type=rave_session", "--session_id=session-x"),
                    app, ctx)
  expect_identical(res$status, 1L)
  expect_match(res$err, "lab-a:alice sees no job of session session-x on the RAVE server at 127.0.0.1:", fixed = TRUE)
})

test_that("user delete removes the user there and here; --local forgets one with the server off", {
  skip_without_server_packages()
  app <- launcher_app_env()
  fx <- new_launcher_fixture()
  ctx <- server_context(app, fx)
  add_group(ctx, "lab-a", fx$profile)
  home <- client_home()
  cli_add_user(app, ctx, home, "lab-a", "alice")
  cli_add_user(app, ctx, home, "", "bob")
  res <- remote_cli(home, c(cli_addr(ctx), "job", "run", "--group=lab-a", "--user=alice"), app, ctx)
  expect_identical(res$status, 0L, info = res$err)
  job <- res$out[[1]]
  id <- job_session(ctx, job)

  res <- remote_cli(home, c(cli_addr(ctx), "user", "delete", "--group=lab-a", "alice"), app, ctx)
  expect_identical(res$status, 0L, info = res$err)
  expect_identical(res$out, sprintf(
    "Deleted lab-a:alice on the RAVE server at 127.0.0.1:%d and here; it stops %s.", ctx$remote$port, job
  ))
  expect_true(pump_until(app, ctx, function() identical(session_status_of(fx, id), "stopped"), 60))
  expect_identical(ravemanager:::remote_users_read(ctx$paths)$User, "(no-group):bob")
  saved <- ravemanager:::remote_connections_read(client_paths(home))
  expect_identical(paste0(saved$Group, ":", saved$Name), "(no-group):bob")
  expect_null(ravemanager:::secret_get("RAVE remote key", "127.0.0.1 lab-a:alice", paths = client_paths(home)))

  # The server is off: bob stays, unless --local
  app$remote_server_stop(ctx)
  res <- remote_cli(home, c(cli_addr(ctx), "user", "delete", "bob"))
  expect_identical(res$status, 1L)
  expect_match(res$err, "cannot be reached", fixed = TRUE)
  expect_identical(nrow(ravemanager:::remote_connections_read(client_paths(home))), 1L)
  res <- remote_cli(home, c(cli_addr(ctx), "user", "delete", "--local", "bob"))
  expect_identical(res$status, 0L, info = res$err)
  expect_match(res$out, "Forgot (no-group):bob of the RAVE server at 127.0.0.1:", fixed = TRUE)
  expect_identical(nrow(ravemanager:::remote_connections_read(client_paths(home))), 0L)
  # On the server, bob is there until its user deletes him
  expect_identical(ravemanager:::remote_users_read(ctx$paths)$User, "(no-group):bob")
})

# ---- the Remote Connection page ----

# A context of the fixture for the Remote Connection page, on a Mac whose
# addresses are 127.0.0.1 and 192.0.2.10 (a documentation address, which no
# test listens on); a RAVE server a test turns on stops when the test ends
page_context <- function(app, fx, env = parent.frame(), build = fx$build) {
  ctx <- fixture_context(app, fx, env = env, build = build)
  ctx$addresses <- function() c("127.0.0.1", "192.0.2.10")
  asNamespace("withr")$defer(app$remote_server_stop(ctx), envir = env)
  ctx
}

# A click on one of the page's buttons, as launcher.js sends it
page_action <- function(session, action, id = "") {
  session$setInputs(action = list(action = action, id = id, nonce = as.numeric(Sys.time()) + runif(1)))
}

# Lets the commands the page ran end, then runs a round of the launcher's
# poll, where the page shows what they gave
finish_commands <- function(app, ctx, session) {
  expect_true(run_queue(app, ctx))
  poll_round(ctx, session)
}

# Whether the <select> or <input> with id `id` in `html` is disabled
field_disabled <- function(html, id) {
  tags <- regmatches(html, gregexpr("<(select|input)[^>]*>", html))[[1]]
  tag <- tags[grepl(sprintf(" id=\"%s\"", id), tags, fixed = TRUE)]
  if (length(tag) != 1) {
    stop(sprintf("%d fields with id %s", length(tag), id))
  }
  grepl("[[:space:]]disabled([[:space:]/>=]|$)", tag)
}

# The row of a table in `html` that has `text`
page_row <- function(html, text) {
  rows <- regmatches(html, gregexpr("(?s)<tr[^>]*>.*?</tr>", html, perl = TRUE))[[1]]
  rows[grepl(text, rows, fixed = TRUE)]
}

# The operations of a row, in order, each TRUE when it can be clicked and
# FALSE when it is faded
page_row_actions <- function(row) {
  buttons <- regmatches(row, gregexpr("<button[^>]*>", row))[[1]]
  action <- sub(".*data-launcher-action=\"([^\"]+)\".*", "\\1", buttons)
  setNames(!grepl("aria-disabled=\"true\"", buttons, fixed = TRUE), action)
}

# The options of the last update of the menu `id` the page sent
menu_update <- function(mock, id) {
  updates <- Filter(function(x) identical(x$id, id), mock$input_messages())
  if (length(updates)) updates[[length(updates)]]$message
}

test_that("On starts the RAVE server on the address and port chosen and locks them; Off stops it; both are saved", {
  skip_without_server_packages()
  app <- launcher_app_env()
  fx <- new_launcher_fixture()
  ctx <- page_context(app, fx)
  port <- launcher_free_port()
  mock <- recording_session()

  shiny::testServer(launcher_module_server(app, "remote"), session = mock$session, {
    poll_round(ctx, session)
    html <- output$server$html
    # Off: the address, one of this Mac's (the first that is not 127.0.0.1,
    # until one is saved), and the port (17282 until one is saved) can be
    # changed
    expect_match(html, ">Off<", fixed = TRUE)
    expect_match(html, "<option value=\"192.0.2.10\" selected>192.0.2.10</option>", fixed = TRUE)
    expect_match(html, "<option value=\"127.0.0.1\">127.0.0.1</option>", fixed = TRUE)
    expect_match(html, "value=\"17282\"", fixed = TRUE)
    expect_false(field_disabled(html, session$ns("server_address")))
    expect_false(field_disabled(html, session$ns("server_port")))
    expect_match(output$switch$html, "data-launcher-action=\"server-on\"", fixed = TRUE)
    expect_false(grepl(" checked", output$switch$html, fixed = TRUE))

    session$setInputs(server_address = "127.0.0.1", server_port = port)
    page_action(session, "server-on")
    expect_identical(ctx$remote$status, "on")
    expect_identical(ctx$remote$address, "127.0.0.1")
    expect_identical(ctx$remote$port, as.integer(port))
    expect_identical(unname(fixture_settings(fx)[c("ServerEnabled", "ServerAddress", "ServerPort")]),
                     c("yes", "127.0.0.1", as.character(port)))
    expect_match(last_toast(mock)$class, "text-bg-success", fixed = TRUE)
    expect_match(last_toast(mock)$body, sprintf("The RAVE server listens on 127.0.0.1:%d.", port), fixed = TRUE)
    poll_round(ctx, session)
    html <- output$server$html
    expect_match(html, sprintf("Listening on 127.0.0.1:%d", port), fixed = TRUE)
    expect_true(field_disabled(html, session$ns("server_address")))
    expect_true(field_disabled(html, session$ns("server_port")))
    expect_match(output$switch$html, "data-launcher-action=\"server-off\"", fixed = TRUE)
    expect_match(output$switch$html, " checked", fixed = TRUE)
    # The API answers there: a request that is not signed is refused
    expect_identical(api_fetch(port, "GET", "/api/v1/me")$status, 401L)

    page_action(session, "server-off")
    expect_identical(ctx$remote$status, "off")
    expect_identical(unname(fixture_settings(fx)[["ServerEnabled"]]), "no")
    expect_match(last_toast(mock)$body, "The RAVE server is off; the sessions it started go on.", fixed = TRUE)
    poll_round(ctx, session)
    html <- output$server$html
    expect_match(html, ">Off<", fixed = TRUE)
    # Where it listened stays chosen, and can be changed again
    expect_match(html, "<option value=\"127.0.0.1\" selected>127.0.0.1</option>", fixed = TRUE)
    expect_match(html, sprintf("value=\"%d\"", port), fixed = TRUE)
    expect_false(field_disabled(html, session$ns("server_address")))
    expect_false(field_disabled(html, session$ns("server_port")))
    expect_error(api_fetch(port, "GET", "/api/v1/me", timeout = 3), "no reply")
  })
})

test_that("On that cannot listen says why, keeps what was chosen, and the server stays off", {
  skip_without_server_packages()
  app <- launcher_app_env()
  fx <- new_launcher_fixture()
  ctx <- page_context(app, fx)
  # Another program listens on the port
  port <- launcher_free_port()
  httpuv <- asNamespace("httpuv")
  other <- httpuv$startServer("127.0.0.1", port, list(call = function(req) {
    list(status = 200L, headers = list(), body = "")
  }), quiet = TRUE)
  asNamespace("withr")$defer(httpuv$stopServer(other))
  mock <- recording_session()

  shiny::testServer(launcher_module_server(app, "remote"), session = mock$session, {
    poll_round(ctx, session)
    session$setInputs(server_address = "127.0.0.1", server_port = port)
    page_action(session, "server-on")
    expect_identical(ctx$remote$status, "error")
    expect_match(last_toast(mock)$class, "text-bg-danger", fixed = TRUE)
    expect_match(last_toast(mock)$body, sprintf("Could not listen on 127.0.0.1:%d", port), fixed = TRUE)
    expect_identical(unname(fixture_settings(fx)[["ServerEnabled"]]), "no")
    poll_round(ctx, session)
    html <- output$server$html
    expect_match(html, sprintf("Could not listen on 127.0.0.1:%d", port), fixed = TRUE)
    expect_match(html, "<option value=\"127.0.0.1\" selected>127.0.0.1</option>", fixed = TRUE)
    expect_match(html, sprintf("value=\"%d\"", port), fixed = TRUE)
    expect_false(field_disabled(html, session$ns("server_port")))
    expect_match(output$switch$html, "data-launcher-action=\"server-on\"", fixed = TRUE)

    # A port out of range, or an address that is not this Mac's
    session$setInputs(server_port = 80)
    page_action(session, "server-on")
    expect_match(last_toast(mock)$body, "The port must be a number from 1024 to 65535.", fixed = TRUE)
    session$setInputs(server_address = "192.0.2.99", server_port = launcher_free_port())
    page_action(session, "server-on")
    expect_match(last_toast(mock)$body, "192.0.2.99 is not an address of this Mac.", fixed = TRUE)
    expect_identical(ctx$remote$status, "error")
    expect_identical(unname(fixture_settings(fx)[["ServerEnabled"]]), "no")
  })
})

test_that("Add user runs rave host user add, bound to the address chosen, and shows the key and the line to give, each with Copy", {
  skip_without_server_packages()
  app <- launcher_app_env()
  fx <- new_launcher_fixture()
  ctx <- page_context(app, fx)
  add_group(ctx, "lab-a", fx$profile)
  port <- launcher_free_port()
  line <- sprintf("rave remote --addr=127.0.0.1:%d user add --key=rave-key-1:S0VZ alice", port)
  mock <- recording_session()

  shiny::testServer(launcher_module_server(app, "remote"), session = mock$session, {
    poll_round(ctx, session)
    # The menu of groups: (no-group), then those of groups.dcf
    menu <- menu_update(mock, "user_group")$options
    expect_match(menu, "(?s)>\\(no-group\\)</option>.*>lab-a</option>", perl = TRUE)

    # The server is off: Add user saves the address and port chosen first,
    # because the user is bound to them, then runs the command
    session$setInputs(server_address = "127.0.0.1", server_port = port, user_group = "(no-group)", user_name = "alice")
    stage_result(fx, c(
      Status = "ok", Message = "Added (no-group):alice, bound to 127.0.0.1 (fingerprint AB:CD:EF).",
      User = "(no-group):alice", Address = "127.0.0.1", Port = as.character(port), Fingerprint = "AB:CD:EF",
      Key = "rave-key-1:S0VZ", Line = line
    ))
    session$setInputs(add_user = 1)
    expect_identical(unname(fixture_settings(fx)[c("ServerEnabled", "ServerAddress", "ServerPort")]),
                     c("no", "127.0.0.1", as.character(port)))
    finish_commands(app, ctx, session)
    expect_identical(stand_in_calls(fx), "|host user add alice")
    dialog <- last_modal(mock)
    expect_match(dialog, "Added (no-group):alice", fixed = TRUE)
    expect_match(dialog, ">rave-key-1:S0VZ<", fixed = TRUE)
    expect_match(dialog, sprintf(">%s<", line), fixed = TRUE)
    expect_match(dialog, "AB:CD:EF", fixed = TRUE)
    page_action(session, "copy", "key")
    page_action(session, "copy", "line")
    expect_identical(ctx$test_record$copied, c("rave-key-1:S0VZ", line))
    # The key is not written anywhere else
    expect_false(any(grepl("S0VZ", readLines(ctx$paths$launcher_log), fixed = TRUE)))

    # A user of a group; a refusal shows as the command gave it
    session$setInputs(user_group = "lab-a", user_name = "bob")
    stage_result(fx, c(Status = "error", Message = "rave host user add: lab-a:bob is there already."))
    session$setInputs(add_user = 2)
    finish_commands(app, ctx, session)
    expect_identical(stand_in_calls(fx)[[2]], "|host user add --group=lab-a bob")
    expect_match(last_toast(mock)$class, "text-bg-danger", fixed = TRUE)
    expect_match(last_toast(mock)$body, "lab-a:bob is there already.", fixed = TRUE)
    # Without a name nothing runs
    session$setInputs(user_name = " ", add_user = 3)
    expect_match(last_toast(mock)$body, "Type a name for the user first.", fixed = TRUE)
    expect_length(stand_in_calls(fx), 2L)
  })
})

test_that("Users lists each user; Key shows the key and the line again until they connect; Delete asks first, then runs rave host user delete", {
  skip_without_server_packages()
  app <- launcher_app_env()
  fx <- new_launcher_fixture()
  ctx <- page_context(app, fx)
  add_group(ctx, "lab-a", fx$profile)
  app$update_launcher_settings(ctx, ServerAddress = "127.0.0.1", ServerPort = "17300")
  carol <- ravemanager:::remote_user_add("", "carol", "127.0.0.1", ctx$paths)
  ravemanager:::remote_user_add("lab-a", "dave", "127.0.0.1", ctx$paths)
  # dave has connected from 192.0.2.20
  ravemanager:::update_records(
    ravemanager:::remote_table_path(ctx$paths, "users"), ravemanager:::remote_tables$users, function(table) {
      hit <- table$User == "lab-a:dave"
      table$ClientKey[hit] <- "client-key"
      table$Client[hit] <- "192.0.2.20"
      table$Connected[hit] <- ravemanager:::iso_time()
      table
    }
  )
  created <- substr(ravemanager:::remote_users_read(ctx$paths)$Created[[1]], 1, 10)
  mock <- recording_session()

  shiny::testServer(launcher_module_server(app, "remote"), session = mock$session, {
    poll_round(ctx, session)
    html <- output$users$html
    carol_row <- page_row(html, "(no-group):carol")
    expect_length(carol_row, 1L)
    expect_match(carol_row, "127.0.0.1", fixed = TRUE)
    expect_match(carol_row, "(not yet)", fixed = TRUE)
    expect_match(carol_row, created, fixed = TRUE)
    expect_identical(page_row_actions(carol_row), c("user-key" = TRUE, "user-delete" = TRUE))
    dave_row <- page_row(html, "lab-a:dave")
    expect_match(dave_row, "192.0.2.20", fixed = TRUE)
    # Once connected, the key is used: Key is faded
    expect_identical(page_row_actions(dave_row), c("user-key" = FALSE, "user-delete" = TRUE))

    page_action(session, "user-key", "(no-group):carol")
    dialog <- last_modal(mock)
    expect_match(dialog, sprintf(">%s<", carol$key_text), fixed = TRUE)
    line <- sprintf("rave remote --addr=127.0.0.1:17300 user add --key=%s carol", carol$key_text)
    expect_match(dialog, sprintf(">%s<", line), fixed = TRUE)
    page_action(session, "copy", "line")
    expect_identical(ctx$test_record$copied, line)

    # Delete asks first: no session of dave's runs
    page_action(session, "user-delete", "lab-a:dave")
    dialog <- last_modal(mock)
    expect_match(dialog, "Delete lab-a:dave?", fixed = TRUE)
    expect_match(dialog, "Their key stops working", fixed = TRUE)
    expect_false(grepl("running session", dialog, fixed = TRUE))
    expect_identical(stand_in_calls(fx), character())
    stage_result(fx, c(Status = "ok", Message = "Deleted lab-a:dave: their key works no more, and their sessions stay here as yours."))
    session$setInputs(user_delete_confirm = 1)
    expect_identical(last_modal(mock), "")
    finish_commands(app, ctx, session)
    expect_identical(stand_in_calls(fx), sprintf("%s|host user delete --group=lab-a dave", fx$profile))
    expect_match(last_toast(mock)$class, "text-bg-success", fixed = TRUE)
    expect_match(last_toast(mock)$body, "Deleted lab-a:dave", fixed = TRUE)
    page_action(session, "user-delete", "(no-group):carol")
    session$setInputs(user_delete_confirm = 2)
    finish_commands(app, ctx, session)
    expect_identical(stand_in_calls(fx)[[2]], sprintf("%s|host user delete carol", fx$profile))
  })
})

test_that("Groups lists (no-group) and each group with its profile and users; groups are added, changed and deleted", {
  skip_without_server_packages()
  app <- launcher_app_env()
  fx <- new_launcher_fixture()
  ctx <- page_context(app, fx)
  add_group(ctx, "lab-a", fx$profile)
  add_group(ctx, "lab-b", fx$profile)
  ravemanager:::remote_user_add("lab-a", "dave", "127.0.0.1", ctx$paths)
  mock <- recording_session()

  shiny::testServer(launcher_module_server(app, "remote"), session = mock$session, {
    poll_round(ctx, session)
    html <- output$groups$html
    # (no-group) first, with the default profile until it has its own; it is
    # always there
    rows <- regmatches(html, gregexpr("(?s)<tr[^>]*>.*?</tr>", html, perl = TRUE))[[1]]
    expect_match(rows[[2]], "(no-group)", fixed = TRUE)
    no_group <- page_row(html, "(no-group)")
    expect_match(no_group, "default (Application)", fixed = TRUE)
    expect_match(no_group, "0 users", fixed = TRUE)
    expect_identical(page_row_actions(no_group), c("group-profile" = TRUE, "group-delete" = FALSE))
    # A group with users cannot be deleted
    expect_match(page_row(html, "lab-a"), "1 user<", fixed = TRUE)
    expect_identical(page_row_actions(page_row(html, "lab-a")), c("group-profile" = TRUE, "group-delete" = FALSE))
    expect_identical(page_row_actions(page_row(html, "lab-b")), c("group-profile" = TRUE, "group-delete" = TRUE))
    # The menu of profiles to add a group with
    expect_match(menu_update(mock, "group_profile")$options,
                 sprintf("<option value=\"%s\" selected>default (Application)</option>", fx$profile), fixed = TRUE)

    session$setInputs(group_name = "lab-c", group_profile = fx$profile)
    stage_result(fx, c(Status = "ok", Message = sprintf("Added group lab-c, whose sessions start with %s.", fx$profile)))
    session$setInputs(add_group = 1)
    finish_commands(app, ctx, session)
    expect_identical(stand_in_calls(fx), sprintf("%s|host group add lab-c", fx$profile))
    expect_match(last_toast(mock)$class, "text-bg-success", fixed = TRUE)
    expect_match(last_toast(mock)$body, "Added group lab-c", fixed = TRUE)

    # Change profile asks for the profile, the group's own chosen
    page_action(session, "group-profile", "lab-a")
    dialog <- last_modal(mock)
    expect_match(dialog, "Profile of lab-a", fixed = TRUE)
    expect_match(dialog, sprintf("<option value=\"%s\" selected>default (Application)</option>", fx$profile),
                 fixed = TRUE)
    session$setInputs(group_new_profile = fx$profile, group_profile_confirm = 1)
    expect_identical(last_modal(mock), "")
    finish_commands(app, ctx, session)
    expect_identical(stand_in_calls(fx)[[2]], sprintf("%s|host group set lab-a", fx$profile))

    page_action(session, "group-delete", "lab-b")
    finish_commands(app, ctx, session)
    expect_identical(stand_in_calls(fx)[[3]], "|host group delete lab-b")

    # Without a name nothing runs
    session$setInputs(group_name = "", add_group = 2)
    expect_match(last_toast(mock)$body, "Type a name for the group first.", fixed = TRUE)
    expect_length(stand_in_calls(fx), 3L)
  })
})

test_that("Jobs lists remote users' sessions with Stop; Stop all and Delete user ask first, naming the sessions that run", {
  skip_without_server_packages()
  app <- launcher_app_env()
  fx <- new_launcher_fixture()
  ctx <- server_context(app, fx)
  add_group(ctx, "lab-a", fx$profile)
  alice <- connect_user(ctx, "lab-a", "alice")
  reply <- api_request(ctx, alice, "POST", "/api/v1/jobs", body = list(type = "rave_session"))
  job <- reply$json$job$id
  expect_true(pump_until(app, ctx, function() !is.na(running_new_session(fx))))
  id <- running_new_session(fx)
  port <- server_dcf(fx, id)[["Port"]]
  # A session of this Mac's user is not a remote user's
  dir.create(file.path(fx$session_root, "session-261201-090000-EST-OWN1"))
  mock <- recording_session()

  shiny::testServer(launcher_module_server(app, "remote"), session = mock$session, {
    poll_round(ctx, session)
    html <- output$jobs$html
    expect_false(grepl("OWN1", html, fixed = TRUE))
    row <- page_row(html, id)
    expect_length(row, 1L)
    for (text in c(job, "RAVE Session", "lab-a:alice", sprintf("127.0.0.1:%s", port), ">running<")) {
      expect_match(row, text, fixed = TRUE)
    }
    expect_identical(page_row_actions(row), c("job-stop" = TRUE))

    # Delete user names the session that stops
    page_action(session, "user-delete", "lab-a:alice")
    expect_match(last_modal(mock), "Their 1 running session on this Mac stops now.", fixed = TRUE)

    # Stop all asks first
    session$setInputs(stop_all = 1)
    dialog <- last_modal(mock)
    expect_match(dialog, "Stop all sessions of remote users?", fixed = TRUE)
    expect_match(dialog, "1 runs now", fixed = TRUE)
    expect_false(any(grepl("host job stop", stand_in_calls(fx), fixed = TRUE)))
    session$setInputs(stop_all_confirm = 1)
    expect_identical(last_modal(mock), "")
    expect_true(pump_until(app, ctx, function() {
      any(grepl(sprintf("%s|host job stop --all", fx$profile), stand_in_calls(fx), fixed = TRUE))
    }))

    # Stop of its row: rave host job stop <job>
    page_action(session, "job-stop", id)
    expect_true(pump_until(app, ctx, function() identical(unname(server_dcf(fx, id)["Status"]), "stopped"), 60))
    expect_true(any(grepl(sprintf("|host job stop %s", job), stand_in_calls(fx), fixed = TRUE)))
    expect_true(run_queue(app, ctx))
    poll_round(ctx, session)
    row <- page_row(output$jobs$html, id)
    expect_match(row, ">stopped<", fixed = TRUE)
    expect_identical(page_row_actions(row), c("job-stop" = FALSE))
  })
})

test_that("Add (client) runs rave remote ... user add with the address, port, group, name and key typed", {
  skip_without_server_packages()
  app <- launcher_app_env()
  fx <- new_launcher_fixture()
  ctx <- page_context(app, fx)
  mock <- recording_session()

  shiny::testServer(launcher_module_server(app, "remote"), session = mock$session, {
    poll_round(ctx, session)
    expect_match(output$connections$html, "No users on other RAVE servers yet.", fixed = TRUE)
    session$setInputs(client_address = "127.0.0.1", client_port = 17300, client_group = "lab-a",
                      client_name = "alice", client_key = "rave-key-1:S0VZ")
    stage_result(fx, c(
      Status = "ok", User = "lab-a:alice",
      Message = "Added lab-a:alice of the RAVE server server-mac at 127.0.0.1:17300 (fingerprint AB); its sessions start with the profile lab (User)."
    ))
    session$setInputs(add_connection = 1)
    finish_commands(app, ctx, session)
    expect_identical(stand_in_calls(fx), "|remote --addr=127.0.0.1:17300 user add --group=lab-a --key=rave-key-1:S0VZ alice")
    expect_match(last_toast(mock)$class, "text-bg-success", fixed = TRUE)
    expect_match(last_toast(mock)$body, "Added lab-a:alice of the RAVE server server-mac", fixed = TRUE)
    # The key, used once, is cleared
    expect_identical(menu_update(mock, "client_key")$value, "")

    # No group: none is passed
    session$setInputs(client_group = "", client_name = "bob", client_key = "rave-key-1:Qk9C", add_connection = 2)
    finish_commands(app, ctx, session)
    expect_identical(stand_in_calls(fx)[[2]], "|remote --addr=127.0.0.1:17300 user add --key=rave-key-1:Qk9C bob")

    # An address that is not one, no name or no key: nothing runs
    session$setInputs(client_address = "10.0.0", add_connection = 3)
    expect_match(last_toast(mock)$body, "is not the address of a RAVE server", fixed = TRUE)
    session$setInputs(client_address = "127.0.0.1", client_name = "", add_connection = 4)
    expect_match(last_toast(mock)$body, "Type the name of the user first.", fixed = TRUE)
    session$setInputs(client_name = "bob", client_key = "", add_connection = 5)
    expect_match(last_toast(mock)$body, "Paste the key from the RAVE server first.", fixed = TRUE)
    expect_length(stand_in_calls(fx), 2L)
  })
})

test_that("Delete (client) asks first, then runs rave remote ... user delete, with --local when ticked", {
  skip_without_server_packages()
  app <- launcher_app_env()
  fx <- new_launcher_fixture()
  ctx <- page_context(app, fx)
  save_client_user(fx$home, 17300, "lab-a", "alice")
  mock <- recording_session()

  shiny::testServer(launcher_module_server(app, "remote"), session = mock$session, {
    poll_round(ctx, session)
    row <- page_row(output$connections$html, "lab-a:alice")
    expect_length(row, 1L)
    for (text in c("127.0.0.1:17300", "lab (User)", "server-mac")) {
      expect_match(row, text, fixed = TRUE)
    }
    expect_identical(page_row_actions(row), c("connection-check" = TRUE, "connection-delete" = TRUE))

    page_action(session, "connection-delete", "127.0.0.1|lab-a:alice")
    dialog <- last_modal(mock)
    expect_match(dialog, "Delete lab-a:alice at 127.0.0.1:17300?", fixed = TRUE)
    expect_match(dialog, sprintf("id=\"%s\"", session$ns("connection_local")), fixed = TRUE)
    expect_identical(stand_in_calls(fx), character())
    session$setInputs(connection_delete_confirm = 1)
    expect_identical(last_modal(mock), "")
    finish_commands(app, ctx, session)
    expect_identical(stand_in_calls(fx), "|remote --addr=127.0.0.1:17300 user delete --group=lab-a alice")

    page_action(session, "connection-delete", "127.0.0.1|lab-a:alice")
    session$setInputs(connection_local = TRUE, connection_delete_confirm = 2)
    finish_commands(app, ctx, session)
    expect_identical(stand_in_calls(fx)[[2]], "|remote --addr=127.0.0.1:17300 user delete --group=lab-a --local alice")
  })
})

test_that("a command's result file becomes a toast, and without one its exit status does", {
  skip_without_server_packages()
  app <- launcher_app_env()
  fx <- new_launcher_fixture()
  ctx <- page_context(app, fx)
  save_client_user(fx$home, 17300, "lab-a", "alice")
  mock <- recording_session()
  check <- "|remote --addr=127.0.0.1:17300 user list --group=lab-a --user=alice"

  shiny::testServer(launcher_module_server(app, "remote"), session = mock$session, {
    poll_round(ctx, session)
    # Check: the user's state
    stage_result(fx, c(Status = "ok", Message = "...", User = "lab-a:alice", State = "ok"))
    page_action(session, "connection-check", "127.0.0.1|lab-a:alice")
    finish_commands(app, ctx, session)
    expect_identical(stand_in_calls(fx), check)
    expect_match(last_toast(mock)$class, "text-bg-success", fixed = TRUE)
    expect_match(last_toast(mock)$body, "lab-a:alice at 127.0.0.1:17300 answers.", fixed = TRUE)
    expect_match(page_row(output$connections$html, "lab-a:alice"), ">ok<", fixed = TRUE)
    unreachable <- "The RAVE server at 127.0.0.1:17300 cannot be reached: Failed to connect"
    stage_result(fx, c(Status = "ok", Message = "...", User = "lab-a:alice", State = unreachable))
    page_action(session, "connection-check", "127.0.0.1|lab-a:alice")
    finish_commands(app, ctx, session)
    expect_match(last_toast(mock)$class, "text-bg-warning", fixed = TRUE)
    expect_match(last_toast(mock)$body, unreachable, fixed = TRUE)
    expect_match(page_row(output$connections$html, "lab-a:alice"), unreachable, fixed = TRUE)
    # A refusal
    refused <- "rave remote user list: There is no user lab-a:alice of the RAVE server at 127.0.0.1 saved here."
    stage_result(fx, c(Status = "error", Message = refused))
    page_action(session, "connection-check", "127.0.0.1|lab-a:alice")
    finish_commands(app, ctx, session)
    expect_match(last_toast(mock)$class, "text-bg-danger", fixed = TRUE)
    expect_match(last_toast(mock)$body, refused, fixed = TRUE)
    # No result file (an older build's command): its exit status, 0
    page_action(session, "connection-check", "127.0.0.1|lab-a:alice")
    finish_commands(app, ctx, session)
    expect_length(stand_in_calls(fx), 4L)
    expect_match(last_toast(mock)$class, "text-bg-success", fixed = TRUE)
    expect_match(last_toast(mock)$body, "Done: the terminal panel shows its output.", fixed = TRUE)
  })

  # Without a build nothing runs, and the page says why
  ctx <- page_context(app, fx, build = NULL)
  mock <- recording_session()
  shiny::testServer(launcher_module_server(app, "remote"), session = mock$session, {
    poll_round(ctx, session)
    session$setInputs(group_name = "lab-c", group_profile = fx$profile, add_group = 1)
    poll_round(ctx, session)
    expect_match(last_toast(mock)$class, "text-bg-danger", fixed = TRUE)
    expect_match(last_toast(mock)$body, "rave command was not found.", fixed = TRUE)
  })
})

# ---- Apps: the users this account has on other RAVE servers ----

# Runs the supervisors of the server and of the client, and later's loop
# (where the server answers), then a round of the client's launcher poll,
# until `condition()` is TRUE; FALSE when `timeout` seconds pass first
pump_client <- function(app, server, client, session, condition, timeout = 60) {
  wait_until(function() {
    app$supervisor_tick(server$supervisor)
    app$supervisor_tick(client$supervisor)
    asNamespace("later")$run_now(0.05)
    poll_round(client, session)
    isTRUE(condition())
  }, timeout = timeout, interval = 0.1)
}

# The part of `html` from the card titled `title` to the next card's title
# ("" when there is no such card)
card_html <- function(html, title) {
  html <- paste(html, collapse = "\n")
  at <- regexpr(sprintf("<h5 class=\"card-title\">%s</h5>", title), html, fixed = TRUE)
  if (at < 0) {
    return("")
  }
  starts <- gregexpr("<h5 class=\"card-title\">", html, fixed = TRUE)[[1]]
  ends <- starts[starts > at]
  substr(html, at, if (length(ends)) ends[[1]] - 1L else nchar(html))
}

test_that("Apps has a card for each user saved here with the jobs that user sees; Stop and Start only on your own", {
  skip_without_server_packages()
  app <- launcher_app_env()
  fx <- new_launcher_fixture()
  host <- server_context(app, fx)
  add_group(host, "lab-a", fx$profile)
  client_fx <- new_launcher_fixture()
  cli_add_user(app, host, client_fx$home, "lab-a", "alice")
  cli_add_user(app, host, client_fx$home, "lab-a", "bob")
  res <- remote_cli(client_fx$home, c(cli_addr(host), "job", "run", "--group=lab-a", "--user=bob"), app, host)
  expect_identical(res$status, 0L, info = res$err)
  job <- res$out[[1]]
  id <- job_session(host, job)
  port <- unname(server_dcf(fx, id)["Port"])
  client <- fixture_context(app, client_fx)
  where <- sprintf("127.0.0.1:%d", host$remote$port)
  alice_card <- sprintf("RAVE Sessions on %s (lab-a:alice)", where)
  bob_card <- sprintf("RAVE Sessions on %s (lab-a:bob)", where)
  mock <- recording_session()

  shiny::testServer(launcher_module_server(app, "apps"), session = mock$session, {
    expect_true(pump_client(app, host, client, session, function() {
      html <- output$remote_cards$html
      grepl(job, card_html(html, alice_card), fixed = TRUE) && grepl(job, card_html(html, bob_card), fixed = TRUE)
    }))
    html <- output$remote_cards$html
    # The local card is still the first
    expect_match(output$sessions$html, "No sessions yet.", fixed = TRUE)
    # alice sees bob's job, and may open it but not stop it
    row <- page_row(card_html(html, alice_card), job)
    expect_length(row, 1L)
    for (text in c("RAVE Session", id, ">lab-a:bob<", sprintf("127.0.0.1:%s", port), ">running<")) {
      expect_match(row, text, fixed = TRUE)
    }
    expect_identical(page_row_actions(row), c("remote-stop" = FALSE, "remote-browse" = TRUE))
    row <- page_row(card_html(html, bob_card), job)
    expect_match(row, ">you<", fixed = TRUE)
    expect_identical(page_row_actions(row), c("remote-stop" = TRUE, "remote-browse" = TRUE))

    # Open in browser opens its address here
    page_action(session, "remote-browse", sprintf("127.0.0.1|lab-a:alice|%s", job))
    expect_identical(client$test_record$opened, sprintf("http://127.0.0.1:%s/", port))
    # Stop on bob's card runs rave remote ... job stop <job>
    stage_result(client_fx, c(Status = "ok", Message = sprintf("%s is stopping.", job)))
    page_action(session, "remote-stop", sprintf("127.0.0.1|lab-a:bob|%s", job))
    expect_true(run_queue(app, client))
    expect_identical(stand_in_calls(client_fx), sprintf("|remote --addr=%s job stop --group=lab-a --user=bob %s", where, job))
    poll_round(client, session)
    expect_match(last_toast(mock)$body, sprintf("%s is stopping.", job), fixed = TRUE)
    # On alice's card nothing runs
    page_action(session, "remote-stop", sprintf("127.0.0.1|lab-a:alice|%s", job))
    expect_match(last_toast(mock)$body, "Only lab-a:bob starts or stops it.", fixed = TRUE)
    expect_length(stand_in_calls(client_fx), 1L)
  })
})

test_that("New session on a user's card runs rave remote ... job run --no-wait, and the browser opens here once its job runs", {
  skip_without_server_packages()
  app <- launcher_app_env()
  fx <- new_launcher_fixture()
  host <- server_context(app, fx)
  add_group(host, "lab-a", fx$profile)
  client_fx <- new_launcher_fixture()
  cli_add_user(app, host, client_fx$home, "lab-a", "alice")
  client <- fixture_context(app, client_fx)
  profile <- ravemanager:::remote_connections_read(client$paths)$Profile
  where <- sprintf("127.0.0.1:%d", host$remote$port)
  card <- sprintf("RAVE Sessions on %s (lab-a:alice)", where)
  mock <- recording_session()

  shiny::testServer(launcher_module_server(app, "apps"), session = mock$session, {
    expect_true(pump_client(app, host, client, session, function() {
      grepl("No sessions on this server yet.", card_html(output$remote_cards$html, card), fixed = TRUE)
    }))
    page_action(session, "remote-new", "127.0.0.1|lab-a:alice")
    dialog <- last_modal(mock)
    expect_match(dialog, sprintf("Start RAVE on %s", where), fixed = TRUE)
    expect_match(dialog, sprintf(">%s<", profile), fixed = TRUE)
    expect_match(dialog, sprintf("id=\"%s\"", session$ns("remote_start_port")), fixed = TRUE)

    # The job New session starts there: a real one, started as the command
    # starts it (the stand-in here records the command, and gives its job)
    res <- remote_cli(client_fx$home, c(cli_addr(host), "job", "run", "--group=lab-a", "--user=alice", "--no-wait"),
                      app, host)
    expect_identical(res$status, 0L, info = res$err)
    job <- res$out[[1]]
    stage_result(client_fx, c(Status = "ok", Message = sprintf("%s is starting.", job), Job = job))
    session$setInputs(remote_start_confirm = 1)
    expect_identical(last_modal(mock), "")
    expect_true(run_queue(app, client))
    expect_identical(stand_in_calls(client_fx), sprintf("|remote --addr=%s job run --group=lab-a --user=alice --no-wait", where))
    # Once it runs there, its address opens here, once
    expect_true(pump_client(app, host, client, session, function() length(client$test_record$opened) > 0))
    port <- unname(server_dcf(fx, job_session(host, job))["Port"])
    expect_identical(client$test_record$opened, sprintf("http://127.0.0.1:%s/", port))
    for (i in 1:3) {
      poll_round(client, session)
    }
    expect_length(client$test_record$opened, 1L)

    # A port chosen goes as --port
    free <- launcher_free_port()
    page_action(session, "remote-new", "127.0.0.1|lab-a:alice")
    session$setInputs(remote_start_port = free, remote_start_confirm = 2)
    expect_true(run_queue(app, client))
    expect_identical(stand_in_calls(client_fx)[[2]], sprintf(
      "|remote --addr=%s job run --group=lab-a --user=alice --port=%d --no-wait", where, free
    ))
    # A port that is not one: the dialog stays, and nothing runs
    page_action(session, "remote-new", "127.0.0.1|lab-a:alice")
    session$setInputs(remote_start_port = 80, remote_start_confirm = 3)
    expect_match(last_toast(mock)$body, "The port must be a number from 1024 to 65535", fixed = TRUE)
    expect_match(last_modal(mock), sprintf("Start RAVE on %s", where), fixed = TRUE)
    expect_length(stand_in_calls(client_fx), 2L)
  })
})

test_that("a user whose server cannot be reached, or does not know them, shows on its card what to do", {
  skip_without_server_packages()
  app <- launcher_app_env()
  fx <- new_launcher_fixture()
  host <- server_context(app, fx)
  client_fx <- new_launcher_fixture()
  closed <- launcher_free_port()
  save_client_user(client_fx$home, closed, "lab-a", "alice")
  save_client_user(client_fx$home, host$remote$port, "lab-a", "zed")
  client <- fixture_context(app, client_fx)
  alice_card <- sprintf("RAVE Sessions on 127.0.0.1:%d (lab-a:alice)", closed)
  zed_card <- sprintf("RAVE Sessions on 127.0.0.1:%d (lab-a:zed)", host$remote$port)
  mock <- recording_session()

  shiny::testServer(launcher_module_server(app, "apps"), session = mock$session, {
    expect_true(pump_client(app, host, client, session, function() {
      html <- output$remote_cards$html
      grepl("Not reachable", card_html(html, alice_card), fixed = TRUE) &&
        grepl("Add the user again", card_html(html, zed_card), fixed = TRUE)
    }))
    html <- output$remote_cards$html
    expect_match(card_html(html, alice_card), sprintf(
      "Not reachable: The RAVE server at 127.0.0.1:%d cannot be reached", closed
    ), fixed = TRUE)
    expect_match(card_html(html, zed_card), "There is no user lab-a:zed at 127.0.0.1 on this RAVE server.", fixed = TRUE)
    # New session stays: the command says why it cannot start one
    expect_match(card_html(html, alice_card), "data-launcher-action=\"remote-new\"", fixed = TRUE)
  })
})
