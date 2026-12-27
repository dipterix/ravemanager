# Runs launcher.R with `args`, rave::start_rave() replaced by a function that
# prints what it is given. With `new_session`, ravedash::new_session() is
# replaced too: it prints `made: <session_id>`, or with FAKE_NEW_SESSION_FAILS
# set it stops as ravedash does for an id that a session has already.
run_launcher <- function(args, env = character(), new_session = FALSE) {
  skip_on_cran()
  skip_if_not_installed("docopt")
  skip_if_not_installed("rave")

  script <- system.file("shell/launcher.R", package = "ravemanager")
  code <- sprintf(
    paste(
      "assignInNamespace('start_rave', function(...) {",
      "  args <- list(...)",
      "  cat('host:', args$host, '\\n')",
      "  cat('session:', if (is.null(args$session)) '<none>' else args$session, '\\n')",
      "  cat('new:', format(args$new), '\\n'); invisible() }, ns = 'rave')",
      if (new_session) paste(
        "assignInNamespace('new_session', function(update = FALSE, app_root = NULL, session_id = NULL) {",
        "  if (nzchar(Sys.getenv('FAKE_NEW_SESSION_FAILS'))) stop('Session [', session_id, '] already exists')",
        "  cat('made:', session_id, '\\n'); invisible(list(session_id = session_id)) }, ns = 'ravedash')",
        sep = "\n"
      ),
      "source(%s)",
      sep = "\n"
    ),
    deparse(script)
  )
  output <- asNamespace("withr")$with_envvar(env, suppressWarnings(system2(
    ravemanager:::rscript_program(),
    args = c("--no-init-file", "-e", shQuote(code), args),
    stdout = TRUE, stderr = TRUE
  )))
  status <- attr(output, "status")
  list(output = paste(output, collapse = "\n"),
       status = if (is.null(status)) 0L else status)
}

test_that("docopt is installed with RAVE, because launcher.R needs it", {
  expect_true("docopt" %in% rave_suggests)
})

test_that("launcher binds to localhost by default", {
  res <- run_launcher("start")
  expect_identical(res$status, 0L)
  expect_match(res$output, "host: 127.0.0.1", fixed = TRUE)
})

test_that("RAVE_HOST changes the default host", {
  res <- run_launcher("start", env = c(RAVE_HOST = "0.0.0.0"))
  expect_identical(res$status, 0L)
  expect_match(res$output, "host: 0.0.0.0", fixed = TRUE)
})

test_that("--host wins over RAVE_HOST", {
  res <- run_launcher(c("start", "--host=10.0.0.5"), env = c(RAVE_HOST = "0.0.0.0"))
  expect_identical(res$status, 0L)
  expect_match(res$output, "host: 10.0.0.5", fixed = TRUE)
})

test_that("launcher rejects ports outside 1024-65535", {
  for (port in c("80", "70000", "abc")) {
    res <- run_launcher(c("start", paste0("--port=", port)))
    expect_false(res$status == 0L)
    expect_match(res$output, "Invalid port number", fixed = TRUE)
  }
})

test_that("--session passes the id and new = FALSE", {
  res <- run_launcher(c("start", "--session=session-261214-153102-EST-AB12"))
  expect_identical(res$status, 0L)
  expect_match(res$output, "session: session-261214-153102-EST-AB12", fixed = TRUE)
  expect_match(res$output, "new: FALSE", fixed = TRUE)

  # The option may also come with a space
  res <- run_launcher(c("start", "--session", "session-261214-153102-EST-AB12"))
  expect_identical(res$status, 0L)
  expect_match(res$output, "session: session-261214-153102-EST-AB12", fixed = TRUE)
  expect_match(res$output, "new: FALSE", fixed = TRUE)

  # Without it, no session is passed
  res <- run_launcher("start")
  expect_match(res$output, "session: <none>", fixed = TRUE)
})

test_that("--session rejects an invalid id", {
  for (id in c("session-1", "../x", "session-261214-153102-EST-ab12", "x")) {
    res <- run_launcher(c("start", paste0("--session=", id)))
    expect_false(res$status == 0L, info = id)
    expect_match(res$output, "Invalid session id", fixed = TRUE)
    expect_false(grepl("session:", res$output, fixed = TRUE))
  }
})

test_that("--new-session with --session makes the session with that id, then opens it", {
  skip_if_not_installed("ravedash")
  said <- function(res) {
    lines <- trimws(strsplit(res$output, "\n", fixed = TRUE)[[1]])
    lines[grepl("^(made|host|session|new):", lines)]
  }
  id <- "session-261214-153102-EST-AB12"
  res <- run_launcher(c("start", "--new-session", paste0("--session=", id)), new_session = TRUE)
  expect_identical(res$status, 0L)
  expect_identical(said(res), c(paste("made:", id), "host: 127.0.0.1", paste("session:", id), "new: FALSE"))

  # Without --session, --new-session is RAVE's own new session, as before
  res <- run_launcher(c("start", "--new-session"), new_session = TRUE)
  expect_identical(res$status, 0L)
  expect_identical(said(res), c("host: 127.0.0.1", "session: <none>", "new: TRUE"))

  # An id that is not one is refused before anything is made
  res <- run_launcher(c("start", "--new-session", "--session=../x"), new_session = TRUE)
  expect_false(res$status == 0L)
  expect_match(res$output, "Invalid session id", fixed = TRUE)
  expect_identical(said(res), character())

  # A session that cannot be made is not opened
  res <- run_launcher(c("start", "--new-session", paste0("--session=", id)),
                      env = c(FAKE_NEW_SESSION_FAILS = "yes"), new_session = TRUE)
  expect_false(res$status == 0L)
  expect_match(res$output, sprintf("Session [%s] already exists", id), fixed = TRUE)
  expect_identical(said(res), character())
})
