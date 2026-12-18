# The helpers the commands of `rave` share (R/cli.R)

test_that("command_args() splits words from --name=value options, and a --name alone is \"true\"", {
  args <- ravemanager:::command_args(c(
    "job", "stop", "--type=rave_session", "--session_id=session-x", "--no-wait", "job-1"
  ))
  expect_identical(args$words, c("job", "stop", "job-1"))
  expect_identical(args$options, c(type = "rave_session", session_id = "session-x", "no-wait" = "true"))
  # A value may hold "=" and ":"
  expect_identical(
    ravemanager:::command_args("--key=rave-key-1:ab+/c=")$options,
    c(key = "rave-key-1:ab+/c=")
  )
  expect_identical(ravemanager:::command_args(character()), list(words = character(), options = character()))
})

test_that("command_option() gives the option's value, else the default", {
  options <- ravemanager:::command_args(c("--type=rave_session", "--all"))$options
  expect_identical(ravemanager:::command_option(options, "type"), "rave_session")
  expect_identical(ravemanager:::command_option(options, "all"), "true")
  expect_identical(ravemanager:::command_option(options, "profile"), "")
  expect_identical(ravemanager:::command_option(options, "profile", "none"), "none")
  expect_identical(ravemanager:::command_option(character(), "type", "x"), "x")
})

# A stand-in for bin/rave: prints `Usage: test` for --help
cli_test_script <- function() {
  script <- tempfile("rave-script-")
  writeLines(c("#!/bin/bash", 'echo "Usage: test"'), script)
  Sys.chmod(script, "0755")
  script
}

test_that("cli_command() answers an unknown topic, or a missing subcommand, with the script's usage and status 1", {
  skip_on_os("windows")
  script <- cli_test_script()
  on.exit(unlink(script))
  handlers <- list(job = function(words, options, ctx) {
    ravemanager:::cli_subcommand("cli_nothing_", words, options, ctx)
  })
  messages <- character()
  status <- withCallingHandlers(
    ravemanager:::cli_command("frobnicate", "root", script, handlers = handlers),
    message = function(m) {
      messages <<- c(messages, conditionMessage(m))
      invokeRestart("muffleMessage")
    }
  )
  expect_identical(status, 1L)
  expect_identical(messages, "Usage: test\n")
  # A topic's missing or unknown subcommand
  for (args in list("job", c("job", "frob"))) {
    messages <- character()
    status <- withCallingHandlers(
      ravemanager:::cli_command(args, "root", script, handlers = handlers),
      message = function(m) {
        messages <<- c(messages, conditionMessage(m))
        invokeRestart("muffleMessage")
      }
    )
    expect_identical(status, 1L)
    expect_identical(messages, "Usage: test\n")
  }
  # No topic at all
  expect_identical(suppressMessages(ravemanager:::cli_command(character(), "root", script, handlers = handlers)), 1L)
})

test_that("cli_command() takes --profile=<path> off the end and gives it to the handler", {
  # The build folder is the script's, as no RAVE_BUILD_DIR names another
  asNamespace("withr")$local_envvar(RAVE_BUILD_DIR = NA)
  seen <- NULL
  handlers <- list(job = function(words, options, ctx) {
    seen <<- list(words = words, options = options, ctx = ctx)
    0L
  })
  status <- ravemanager:::cli_command(
    c("job", "list", "--json", "--profile=/some where/p.dcf"), "/the root", "/the root/bin/rave",
    handlers = handlers, paths = list(jobs = "jobs")
  )
  expect_identical(status, 0L)
  expect_identical(seen$words, "list")
  expect_identical(seen$options, c(json = "true"))
  expect_identical(seen$ctx$profile_given, "/some where/p.dcf")
  expect_identical(ravemanager:::cli_profile_path(seen$ctx), "/some where/p.dcf")
  expect_true(seen$ctx$json)
  expect_identical(seen$ctx$root, "/the root")
  expect_identical(seen$ctx$script, "/the root/bin/rave")
  expect_identical(seen$ctx$build, "/the root")
  expect_identical(seen$ctx$paths, list(jobs = "jobs"))
  expect_identical(seen$ctx$owner, Sys.info()[["user"]])

  # Without --profile
  handlers$job <- function(words, options, ctx) {
    seen <<- ctx
    0L
  }
  ravemanager:::cli_command("job", "root", "script", handlers = handlers)
  expect_identical(seen$profile_given, "")
  expect_false(seen$json)
})

test_that("rave_build_dir() is RAVE_BUILD_DIR when it is set and not empty, else the folder above the script's", {
  withr <- asNamespace("withr")
  build <- ravemanager:::rave_build_dir
  withr$local_envvar(RAVE_BUILD_DIR = NA)
  expect_identical(build("/the root/r4.6/bin/rave"), "/the root/r4.6")
  expect_identical(build("/the root/r4.6/bin/rave", env = "/other build"), "/other build")
  for (env in list("", NA_character_, character())) {
    expect_identical(build("/the root/r4.6/bin/rave", env = env), "/the root/r4.6")
  }
  # cli_command() gives the handlers that folder as ctx$build
  seen <- NULL
  handlers <- list(job = function(words, options, ctx) {
    seen <<- ctx$build
    0L
  })
  ravemanager:::cli_command("job", "/the root", "/the root/r4.6/bin/rave", handlers = handlers)
  expect_identical(seen, "/the root/r4.6")
  withr$local_envvar(RAVE_BUILD_DIR = "/checkout build")
  expect_identical(build("/the root/r4.6/bin/rave"), "/checkout build")
  ravemanager:::cli_command("job", "/the root", "/the root/r4.6/bin/rave", handlers = handlers)
  expect_identical(seen, "/checkout build")
  withr$local_envvar(RAVE_BUILD_DIR = "")
  ravemanager:::cli_command("job", "/the root", "/the root/r4.6/bin/rave", handlers = handlers)
  expect_identical(seen, "/the root/r4.6")
})

test_that("cli_command() turns an error into a message and status 1", {
  handlers <- list(job = function(words, options, ctx) stop("it broke"))
  messages <- character()
  status <- withCallingHandlers(
    ravemanager:::cli_command("job", "root", "script", handlers = handlers),
    message = function(m) {
      messages <<- c(messages, conditionMessage(m))
      invokeRestart("muffleMessage")
    }
  )
  expect_identical(status, 1L)
  expect_identical(messages, "it broke\n")
})

test_that("cli_handlers() finds cli_topic_<topic> functions of the namespace by topic", {
  handlers <- ravemanager:::cli_handlers()
  expect_type(handlers, "list")
  for (name in names(handlers)) {
    expect_true(is.function(handlers[[name]]))
    expect_identical(handlers[[name]], get(paste0("cli_topic_", name), asNamespace("ravemanager")))
  }
})

test_that("cli_subcommand() calls <prefix><word> with the rest of the words", {
  env <- environment()
  assign("cli_zz_one", function(words, options, ctx) paste(words, collapse = ","), envir = env)
  # cli_subcommand() looks the function up from its own namespace first, then
  # the calling frame
  result <- ravemanager:::cli_subcommand("cli_zz_", c("one", "a", "b"), character(), list(), env = env)
  expect_identical(result, "a,b")
})

test_that("cli_allow() refuses an option the command does not take", {
  expect_silent(ravemanager:::cli_allow(c(json = "true", profile = "x"), "json", "job list"))
  expect_error(
    ravemanager:::cli_allow(c(typo = "true"), "json", "job list"),
    "rave: unknown option --typo for job list.", fixed = TRUE
  )
})

test_that("cli_table() pads columns and leaves no trailing spaces", {
  rows <- list(c("a", "bb", ""), c("ccc", "d", "e"))
  expect_identical(
    ravemanager:::cli_table(rows, c("ID", "Status", "Port")),
    c("ID   Status  Port", "a    bb", "ccc  d       e")
  )
})

test_that("cli_table() prints an NA cell as empty, and gives each row exactly the columns' cells", {
  rows <- list(c("a", NA, "x"), c("bb", "c", "d", "extra"), "e", character())
  expect_silent(lines <- ravemanager:::cli_table(rows, c("ID", "Status", "Port")))
  expect_identical(lines, c(
    "ID  Status  Port",
    paste0("a", strrep(" ", 11), "x"),
    paste0("bb  c", strrep(" ", 7), "d"),
    "e",
    ""
  ))
})

test_that("cli_record() prints Name: value lines", {
  expect_identical(
    ravemanager:::cli_record(list(Name = "x", Empty = "", Port = 8788L)),
    c("Name: x", "Empty:", "Port: 8788")
  )
})

test_that("cli_json() writes scalars unboxed and NA or NULL as null", {
  skip_if_not_installed("jsonlite")
  expect_identical(
    as.character(ravemanager:::cli_json(list(a = "x", b = NA, c = NULL, d = 1.5, e = NA_character_))),
    '{"a":"x","b":null,"c":null,"d":1.5,"e":null}'
  )
})

test_that("cli_out() writes lines to standard output", {
  expect_identical(capture.output(ravemanager:::cli_out(c("a", "b"))), c("a", "b"))
})
