run_launcher <- function(args, env = character()) {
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

test_that("--session and --new-session conflict", {
  res <- run_launcher(c("start", "--new-session", "--session=session-261214-153102-EST-AB12"))
  expect_false(res$status == 0L)
  expect_match(res$output, "--session and --new-session can't be used together.", fixed = TRUE)
  expect_false(grepl("host:", res$output, fixed = TRUE))
})
