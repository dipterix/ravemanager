#!/usr/bin/env Rscript

doc <- sprintf("RAVE command-line interface

Usage:
  rave start [--port=<n>] [--host=<addr>] [--no-browser] [--new-session] [--session=<id>]
  rave (-h | --help)
  rave --version

Options:
  -h --help       Show this screen.
  --version       Show version.
  --port=<n>      Port number (1024-65535) [default: 8788].
  --host=<addr>   Host address [default: %s].
  --no-browser    Do not launch browser [default: TRUE]
  --new-session   Start a brand new session [default: FALSE]
  --session=<id>  Open this session (session-<yymmdd>-<HHMMSS>-<zone>-<4 characters>);
                  it can't be used with --new-session.
", Sys.getenv("RAVE_HOST", unset = "127.0.0.1"))

version <- sprintf("RAVE 2.0 (manager=v%s)", as.character(packageVersion("ravemanager")))
# docopt gets the words themselves: without `args` it puts quotes around one with
# a space, which it does not remove again on Windows
opts <- docopt::docopt(doc, args = commandArgs(TRUE), version = version)

if (isTRUE(opts$start)) {
  port <- suppressWarnings(as.integer(opts$port))
  if (is.na(port) || port < 1024 || port > 65535) {
    stop("Invalid port number: port must be an integer between 1024-65535")
  }
  host <- opts$host
  launch_browser <- !isTRUE(opts$no_browser)
  session <- opts$session
  if (!is.null(session) && isTRUE(opts$new_session)) {
    stop("--session and --new-session can't be used together.")
  }
  if (!is.null(session) && !grepl(ravemanager:::session_id_pattern, session)) {
    stop(sprintf("Invalid session id: %s", session))
  }
  if (isTRUE(opts$new_session)) {
    new_session <- TRUE
  } else if (!is.null(session)) {
    new_session <- FALSE
  } else {
    new_session <- NA
  }
  start_args <- list(
    host = host,
    port = port,
    launch.browser = launch_browser,
    new = new_session,
    as_job = FALSE
  )
  if (!is.null(session)) {
    start_args$session <- session
  }
  # Who started the session (a job of `rave job start` gives its Owner):
  # the name shidashi gives the comments made in it, in place of the account
  # that runs R
  session_owner <- Sys.getenv("RAVE_SESSION_OWNER", unset = "")
  if (nzchar(session_owner)) {
    tryCatch(
      shidashi::template_settings$set(username = session_owner),
      error = function(e) {
        warning("Could not set the author of this session's comments: ", conditionMessage(e))
      }
    )
  }
  app <- do.call(rave::start_rave, start_args)
  print(app)
}

