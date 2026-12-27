# Skips a test of saved tokens where ravemanager cannot encrypt one: with
# neither the openssl program, which Windows has not, nor the R package
skip_if_no_openssl <- function() {
  if (!nzchar(ravemanager:::openssl_program())) {
    skip_if_not_installed("openssl")
  }
}

test_that("remote_safe_username and encrypted token round-trip work with 0600 permissions", {
  skip_if_no_openssl()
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
  expect_mode(tdir, "700")
  expect_mode(key_file, "600")
  expect_mode(dcf_file, "600")

  raw_text <- paste(readLines(dcf_file, warn = FALSE), collapse = "\n")
  expect_false(grepl(secret, raw_text, fixed = TRUE))
  expect_true(grepl(sprintf("Remote.lab.Token: %s:", remote_token_format()), raw_text, fixed = TRUE))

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

test_that("the token format of Windows (v2) is the one launcher/tokens.py reads and writes", {
  skip_if_not_installed("openssl")
  expect_identical(as_windows(remote_token_format()), "v2")
  expect_identical(as_macos(remote_token_format()), "v1")
  master <- paste(sprintf("%02x", 0:31), collapse = "")
  token <- "rave_token_0123456789abcdefghijklmnopqrstuvwxyzABCDEFG"
  # The same value is in inst/launcher2/launcher/tests/test_remote_api.py
  known <- paste0(
    "v2:AAECAwQFBgcICQoLDA0ODw0jx/KJV8194T62WSTy9EcAVTynWSqKEwhQzt0ihk1AFmYzDgRzL9Ua34o2FUcGi9ZGm0tADw==:",
    "82a8f32d66db54150e3bc6656ca009b1eb25758dc89b9e917b482c13a70b294e"
  )
  expect_identical(remote_encrypt_token(master, "alice", "lab", token, format = "v2", nonce = as.raw(0:15)), known)
  expect_identical(remote_decrypt_token(master, "alice", "lab", known), token)
  # Each has a nonce of its own, so the same token never looks the same
  made <- vapply(1:2, function(i) remote_encrypt_token(master, "alice", "lab", token, format = "v2"), "")
  expect_false(made[[1]] == made[[2]])
  expect_identical(remote_decrypt_token(master, "alice", "lab", made[[1]]), token)
  # One that was changed, or is another user's or server's, is refused
  expect_error(remote_decrypt_token(master, "alice", "lab", sub("AAEC", "BAEC", known, fixed = TRUE)), "integrity")
  expect_error(remote_decrypt_token(master, "alice", "lab", sub("v2", "v1", known, fixed = TRUE)), "integrity")
  expect_error(remote_decrypt_token(master, "bob", "lab", known), "integrity")
  expect_error(remote_decrypt_token(master, "alice", "lab2", known), "integrity")
  expect_error(remote_decrypt_token(master, "alice", "lab", sub("v2", "v3", known, fixed = TRUE)), "format is invalid")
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

# ---- Requests through curl ---------------------------------------------------

# Starts an R that answers at a free port of this computer as a remote
# launcher does, until the calling test ends, and returns its target (as
# remote_resolve_target() gives one). It adds a line for each request to the
# file `asked`: its method, path, token, user and body.
remote_test_server <- function(asked, env = parent.frame()) {
  skip_on_cran()
  skip_if_not_installed("httpuv")
  skip_if_not_installed("jsonlite")
  skip_if_not(nzchar(ravemanager:::curl_program()), "no curl")
  serve <- function(port, asked) {
    json <- function(status, body) {
      list(status = status, headers = list("Content-Type" = "application/json"), body = body)
    }
    asNamespace("httpuv")$runServer("127.0.0.1", port, list(call = function(req) {
      body <- rawToChar(req$rook.input$read())
      path <- paste0(req$PATH_INFO, req$QUERY_STRING)
      line <- c(req$REQUEST_METHOD, path, req$HTTP_AUTHORIZATION, req$HTTP_X_RAVE_USER, body)
      cat(paste(line, collapse = " | "), "\n", sep = "", file = asked, append = TRUE)
      switch(
        req$PATH_INFO,
        "/api/v1/whoami/" = json(200L, "{\"user\": \"alice\", \"host_name\": \"lab computer\"}"),
        "/api/v1/echo/" = json(200L, body),
        "/api/v1/refused/" = json(403L, "{\"error\": \"Not yours.\"}"),
        "/api/v1/file/" = list(status = 200L, headers = list("Content-Type" = "application/zip"), body = as.raw(0:255)),
        list(status = 500L, headers = list("Content-Type" = "text/plain"), body = "broken")
      )
    }))
  }
  code <- tempfile("server-", fileext = ".R")
  writeLines(c("serve <-", deparse(serve)), code)
  port <- free_port()
  # The tests run with a proxy that does not answer, which this address passes
  asNamespace("withr")$local_envvar(no_proxy = "127.0.0.1", .local_envir = env)
  pid <- spawn_marked_r(sprintf("source(%s); serve(%d, %s)", deparse(code), port, deparse(asked)))
  asNamespace("withr")$defer(kill_process_group(pid), envir = env)
  for (i in 1:100) {
    if (ravemanager:::port_accepts(port)) break
    Sys.sleep(0.1)
  }
  list(name = "lab", url = sprintf("http://127.0.0.1:%d", port), remote_user = "alice", insecure = FALSE,
       token = "a \"token\" \\ x")
}

test_that("remote_http() and remote_download() ask a server through curl and give its answer, its file or its refusal", {
  base <- cli_test_home()
  asked <- file.path(base, "asked.txt")
  target <- remote_test_server(asked)
  expect_identical(remote_http(target, "GET", "/api/v1/whoami/"), list(user = "alice", host_name = "lab computer"))
  text <- "caf\u00e9 \"quoted\" \\ and\nanother line"
  expect_identical(remote_http(target, "POST", "/api/v1/echo/?a=1&b=2", body = list(text = text))$text, text)
  expect_identical(sub(" [|] [{].*$", "", readLines(asked, encoding = "UTF-8")), paste0(
    c("GET | /api/v1/whoami/", "POST | /api/v1/echo/?a=1&b=2"), " | Bearer ", target$token, " | alice", c(" | ", "")
  ))
  expect_error(remote_http(target, "GET", "/api/v1/refused/"), "^Not yours[.]$")
  expect_error(remote_http(target, "GET", "/api/v1/broken/"), "^Remote server returned HTTP 500[.]$")

  output <- file.path(base, "folder with space", "comments.zip")
  dir.create(dirname(output))
  expect_equal(remote_download(target, "/api/v1/file/", output), 256)
  expect_identical(readBin(output, "raw", 1000), as.raw(0:255))
  expect_error(remote_download(target, "/api/v1/refused/", output), "^Not yours[.]$")
  expect_identical(list.files(dirname(output), all.files = TRUE, no.. = TRUE), "comments.zip")

  target$url <- sprintf("http://127.0.0.1:%d", free_port())
  expect_error(remote_http(target, "GET", "/api/v1/whoami/", timeout = 5), "^Could not reach http://127[.]0[.]0[.]1:")
})

test_that("a request goes through a temporary folder whose name has a letter that is not ASCII, or a space", {
  skip_if_not_installed("processx")
  skip_if_not(l10n_info()[["UTF-8"]], "this R's locale has no such letter")
  base <- cli_test_home()
  target <- remote_test_server(file.path(base, "asked.txt"))
  code <- file.path(base, "ask.R")
  writeLines(c(
    child_package_code(),
    "stopifnot(startsWith(normalizePath(tempdir()), normalizePath(Sys.getenv('TMPDIR'))))",
    sprintf("target <- %s", paste(deparse(target), collapse = "\n")),
    "cat(ns$remote_http(target, 'POST', '/api/v1/echo/', body = list(text = 'it works'))$text)"
  ), code)
  # Elsewhere R does not start with a space in TMPDIR
  for (name in c("Jos\u00e9", if (test_on_windows()) "temporary folder")) {
    folder <- file.path(base, name)
    dir.create(folder)
    child <- asNamespace("processx")$run(
      ravemanager:::rscript_program(), c("--no-init-file", code), error_on_status = FALSE, timeout = 120,
      env = c("current", R_LIBS = r_libs_text(), TMPDIR = folder, TMP = folder, TEMP = folder)
    )
    expect_identical(child$stdout, "it works", info = paste(name, child$stderr))
  }
})

test_that("rave remote add checks the token with the server and saves it; list, show, test and remove work with it", {
  skip_if_no_openssl()
  base <- cli_test_home()
  asked <- file.path(base, "asked.txt")
  target <- remote_test_server(asked)
  asNamespace("withr")$local_envvar(RAVE_LAUNCHER2_HOME = file.path(base, "launcher2"), RAVE_REMOTE_TOKEN = NA)
  remote <- function(...) {
    out <- utils::capture.output(
      status <- ravemanager:::cli_command(c("remote", ...), "/apps rave", "/apps rave/r4.6/bin/rave")
    )
    list(status = status, out = out)
  }
  token_file <- file.path(base, "token file")
  writeLines(target$token, token_file)
  expect_identical(
    remote("add", "lab", paste0("--addr=", target$url, "/"), paste0("--token-file=", token_file)),
    list(status = 0L, out = sprintf("Saved remote lab (%s as alice).", target$url))
  )
  expect_match(readLines(asked), paste("Bearer", target$token), fixed = TRUE)
  listed <- remote("list")
  expect_identical(listed$status, 0L)
  expect_match(listed$out[[2]], sprintf("^lab +alice +%s$", target$url))
  expect_true("Token: (encrypted)" %in% remote("show", "lab")$out)
  expect_identical(remote("test", "lab"),
                   list(status = 0L, out = sprintf("Connected to lab computer (%s) as alice.", target$url)))
  expect_match(readLines(asked)[[2]], paste("Bearer", target$token), fixed = TRUE)
  expect_identical(remote("remove", "lab"), list(status = 0L, out = "Removed remote lab."))
  expect_identical(remote("list"), list(status = 0L, out = "No remote servers configured."))
})

# ---- `rave remote ... comment` (R/cli-remote.R) ------------------------------
# The server is a stand-in: remote_http() and remote_download() answer from
# `answers` (path -> answer, or a function of the request) and keep what they
# were asked in `asked`; nothing goes to a network.

remote_comment_fixture <- function(answers) {
  asked <- new.env(parent = emptyenv())
  asked$calls <- list()
  answer_of <- function(method, path, body, timeout) {
    asked$calls[[length(asked$calls) + 1L]] <- list(method = method, path = path, body = body, timeout = timeout)
    found <- answers[[paste(method, sub("\\?.*$", "", path))]]
    if (is.function(found)) found(path, body) else found
  }
  testthat::local_mocked_bindings(
    remote_resolve_target = function(options, ctx) {
      list(name = "lab", url = "https://lab.example.org", remote_user = "", insecure = FALSE, token = "t")
    },
    remote_http = function(target, method, path, body = NULL, timeout = 15) {
      answer <- answer_of(method, path, body, timeout)
      if (is.null(answer)) stop(sprintf("no answer for %s %s", method, path), call. = FALSE)
      if (is.character(answer)) stop(answer, call. = FALSE)
      answer
    },
    remote_download = function(target, path, output, timeout = 1800) {
      answer_of("DOWNLOAD", path, NULL, timeout)
      writeLines("file", output)
      5
    },
    remote_sleep = function(seconds) {
      asked$slept <- c(asked$slept, seconds)
    },
    .env = parent.frame()
  )
  asked
}

# Runs `rave remote --remote=lab comment <args>`: list(status, out, err)
run_remote_comment <- function(...) {
  err <- character()
  status <- NULL
  out <- utils::capture.output(
    err <- testthat::capture_messages(
      status <- ravemanager:::cli_command(c("remote", "--remote=lab", "comment", ...), "/apps rave",
                                          "/apps rave/r4.6/bin/rave")
    ),
    type = "output"
  )
  list(status = status, out = out, err = paste(err, collapse = ""))
}

remote_comment_row <- list(
  id = 12L, comment_id = "comment-261222T113332-bksp", session = "session-261222-103441-EST-S6BX",
  author = "alice", created = "2026-12-22T16:33:32+00:00", tags = list("hot", "check"),
  subject = "DemoSubject", module = "Power Explorer", preview = "This electrode (ch14) looks hot!",
  replies = 1L, archived = FALSE
)

test_that("comment list passes the filters on and prints the server's table", {
  asked <- remote_comment_fixture(list(
    "GET /api/v1/comments/" = list(comments = list(remote_comment_row), count = 26L, page = 2L, pages = 2L)
  ))
  got <- run_remote_comment("list", "--from=2026-12-01", "--tag=hot", "--tag=check",
                            "--subject=Demo Subject", "--archived", "--page=2")
  expect_equal(got$status, 0L, info = got$err)
  expect_equal(asked$calls[[1]]$path,
               "/api/v1/comments/?from=2026-12-01&tag=hot&tag=check&subject_code=Demo%20Subject&archived=1&page=2")
  expect_match(got$out[[1]], "^ID +DATE +AUTHOR +SUBJECT +MODULE +TAGS +REPLIES +COMMENT$")
  expect_match(got$out[[2]], "^12 +2026-12-2[23] [0-9:]{5} +alice +DemoSubject +Power Explorer +hot, check +1 +This electrode")
  expect_equal(got$out[[3]], "Page 2 of 2, 26 comments.")

  got <- run_remote_comment("list", "--json")
  expect_equal(asked$calls[[2]]$path, "/api/v1/comments/")
  expect_equal(asked$calls[[2]]$method, "GET")
  expect_equal(asNamespace("jsonlite")$fromJSON(got$out, simplifyVector = FALSE)$count, 26L)

  expect_equal(run_remote_comment("list", "--colour")$status, 1L)
  expect_equal(run_remote_comment("frobnicate")$status, 1L)
})

test_that("comment show names a comment by its number or its name", {
  detail <- utils::modifyList(remote_comment_row, list(
    comment = "This electrode (ch14) looks hot!", module_label = "Power Explorer", can_edit = TRUE,
    has_settings = TRUE, edited = FALSE,
    replies = list(list(id = "reply-261223T100000-abcd", author = "carol",
                        created_at = "2026-12-23T10:00:00-05:00", text = "Agreed"))
  ))
  asked <- remote_comment_fixture(list("GET /api/v1/comments/comment-261222T113332-bksp/" = detail,
                                       "GET /api/v1/comments/12/" = detail))
  got <- run_remote_comment("show", "comment-261222T113332-bksp")
  expect_equal(got$status, 0L, info = got$err)
  expect_true("Comment: 12 (comment-261222T113332-bksp)" %in% got$out)
  expect_true("Editable: yes" %in% got$out)
  expect_true("Settings: saved (it can be reproduced)" %in% got$out)
  expect_true("This electrode (ch14) looks hot!" %in% got$out)
  expect_true(any(grepl("^  carol, 2026-12-2[34] [0-9:]{5}: Agreed$", got$out)))
  expect_equal(run_remote_comment("show", "12")$status, 0L)
  bad <- run_remote_comment("show", "../12")
  expect_equal(bad$status, 1L)
  expect_match(bad$err, "name a comment by its number")
  expect_length(asked$calls, 2L)
})

test_that("comment edit keeps what the input leaves out, and reply sends the text", {
  asked <- remote_comment_fixture(list(
    "GET /api/v1/comments/12/" = list(id = 12L, comment = "Old text", tags = list("hot")),
    "POST /api/v1/comments/12/edit/" = list(id = 12L, text = "Saved the comment."),
    "POST /api/v1/comments/12/reply/" = list(id = 12L, text = "Saved the reply.")
  ))
  input <- tempfile(fileext = ".json")
  writeLines('{"tags": ["cold", "checked"]}', input)
  got <- run_remote_comment("edit", "12", paste0("--input=", input))
  expect_equal(got$status, 0L, info = got$err)
  expect_equal(got$out, "Saved the comment.")
  expect_equal(asked$calls[[2]]$body, list(comment = "Old text", tags = list("cold", "checked")))
  expect_equal(asked$calls[[2]]$timeout, 60)

  writeLines('{"text": "Edited", "id": "reply-261223T100000-abcd"}', input)
  got <- run_remote_comment("reply", "12", paste0("--input=", input))
  expect_equal(got$out, "Saved the reply.")
  expect_equal(asked$calls[[3]]$body, list(text = "Edited", reply = "reply-261223T100000-abcd"))
  expect_match(run_remote_comment("reply", "12")$err, "needs --input")
})

test_that("archive, unarchive and export take comments or --all with the filters", {
  asked <- remote_comment_fixture(list(
    "GET /api/v1/comments/comment-261222T113332-bksp/" = list(id = 13L),
    "POST /api/v1/comments/archive/" = function(path, body) list(text = "Archived 2 comments.", count = 2L)
  ))
  got <- run_remote_comment("archive", "12", "comment-261222T113332-bksp")
  expect_equal(got$status, 0L, info = got$err)
  expect_equal(got$out, "Archived 2 comments.")
  expect_equal(asked$calls[[2]]$body, list(ids = "12,13", archive = "1"))

  run_remote_comment("unarchive", "--all", "--tag=hot", "--tag=check", "--archived")
  expect_equal(asked$calls[[3]]$body,
               list(all = "1", tag = list("hot", "check"), archived = "1", archive = "0"))
  expect_equal(run_remote_comment("archive", "12", "--all")$status, 1L)
  expect_equal(run_remote_comment("archive")$status, 1L)
  expect_equal(run_remote_comment("archive", "12", "--tag=hot")$status, 1L)

  output <- tempfile(fileext = ".zip")
  got <- run_remote_comment("export", "12", paste0("--output=", output))
  expect_equal(got$status, 0L, info = got$err)
  expect_equal(got$out, paste("Saved", output))
  expect_equal(asked$calls[[4]]$method, "DOWNLOAD")
  expect_equal(asked$calls[[4]]$path, "/api/v1/comments/export/?ids=12")
  expect_match(run_remote_comment("export", "12")$err, "needs --output")
})

test_that("comment report waits for the server's report, then writes it", {
  states <- list(list(status = "running", ready = FALSE), list(status = "done", ready = TRUE))
  asked <- remote_comment_fixture(list(
    "POST /api/v1/comments/report/" = list(action = 5L, count = 2L, status = "queued"),
    "GET /api/v1/comments/report/5/" = function(path, body) {
      state <- states[[1]]
      if (length(states) > 1L) states[[1]] <<- NULL
      state
    }
  ))
  output <- tempfile(fileext = ".html")
  got <- run_remote_comment("report", "12", "13", paste0("--output=", output))
  expect_equal(got$status, 0L, info = got$err)
  expect_equal(got$out, sprintf("Saved %s (a report of 2 comments).", output))
  expect_equal(asked$calls[[1]]$body, list(ids = "12,13", format = "html"))
  expect_equal(asked$calls[[4]]$path, "/api/v1/comments/report/5/file/")
  expect_equal(asked$slept, 2)

  # not ready in time: status 124, as `rave remote job wait`
  states <- list(list(status = "running", ready = FALSE))
  got <- run_remote_comment("report", "--all", "--format=zip", "--timeout=0", paste0("--output=", output))
  expect_equal(got$status, 124L)
  expect_match(got$err, "not ready after 0 seconds")
  states <- list(list(status = "failed", ready = FALSE, text = "pandoc is missing"))
  got <- run_remote_comment("report", "12", paste0("--output=", output))
  expect_equal(got$status, 1L)
  expect_match(got$err, "pandoc is missing")
  expect_match(run_remote_comment("report", "12", "--format=pdf", paste0("--output=", output))$err, "--format")
})

test_that("comment update and reproduce ask the server", {
  asked <- remote_comment_fixture(list(
    "POST /api/v1/comments/update/" = list(text = "Comments: 1 new."),
    "POST /api/v1/comments/12/reproduce/" = list(
      job = "job-261225-090000-ABCD", status = "starting", session_id = "", url = "",
      text = "Starting a RAVE session with the settings of comment-261222T113332-bksp...")
  ))
  got <- run_remote_comment("update")
  expect_equal(got$out, "Comments: 1 new.")
  expect_equal(asked$calls[[1]]$timeout, 330)
  got <- run_remote_comment("reproduce", "12")
  expect_equal(got$status, 0L, info = got$err)
  expect_equal(got$out[[1]], "Starting a RAVE session with the settings of comment-261222T113332-bksp...")
  expect_true("Job: job-261225-090000-ABCD" %in% got$out)
  expect_equal(asked$calls[[2]]$timeout, 120)
  # no profile given: a JSON object with no field, which the server reads
  expect_equal(as.character(ravemanager:::cli_json(asked$calls[[2]]$body)), "{}")
})

test_that("comment reproduce sends --profile, and shows the server's choices without it", {
  started <- list(job = "job-261225-090000-ABCD", status = "starting", session_id = "", url = "",
                  text = "Starting a RAVE session with the settings of comment-261222T113332-bksp (profile: lab)...")
  asked <- remote_comment_fixture(list(
    "POST /api/v1/comments/12/reproduce/" = function(path, body) {
      if (is.null(body$profile)) {
        return(paste("The profile comment-261222T113332-bksp was made with is not known.",
                     "Choose the profile for the new session: default, lab."))
      }
      started
    }
  ))
  got <- run_remote_comment("reproduce", "12")
  expect_equal(got$status, 1L)
  expect_match(got$err, "Choose the profile for the new session: default, lab.", fixed = TRUE)
  got <- run_remote_comment("reproduce", "12", "--profile=lab")
  expect_equal(got$status, 0L, info = got$err)
  expect_equal(asked$calls[[2]]$body, list(profile = "lab"))
  expect_equal(got$out[[1]], started$text)
  expect_true("Job: job-261225-090000-ABCD" %in% got$out)
})
