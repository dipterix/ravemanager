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
})
