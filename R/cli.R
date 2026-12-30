# The R side of the `rave` command that is not about sessions: the helpers
# the commands share. bin/rave runs R with --no-init-file. Internal; base R
# only.

# `args` as list(words, options): "--name=value" is the option `name` (the
# value may hold "="), "--name" alone is "true", and anything else is a
# word, in order
command_args <- function(args) {
  args <- as.character(args)
  is_option <- startsWith(args, "--") & nchar(args) > 2L
  given <- args[is_option]
  options <- character()
  if (length(given)) {
    options <- ifelse(grepl("=", given, fixed = TRUE), sub("^[^=]*=", "", given), "true")
    names(options) <- sub("=.*$", "", substring(given, 3L))
  }
  list(words = args[!is_option], options = options)
}

# The option `name` of `options` (command_args()), or `default`
command_option <- function(options, name, default = "") {
  if (name %in% names(options)) options[[name]] else default
}

# TRUE when the option `name` is given with an empty value, "--name=", as a
# script with an empty variable gives it (`--owner="$who"`)
command_option_empty <- function(options, name) {
  name %in% names(options) && !nzchar(options[[name]])
}

# ---- The entry point of the `rave` command (bin/rave runs it) -------------

# Every function of `env` named cli_topic_<topic>, as a list keyed by <topic>.
# Later tasks add a topic by defining its function.
cli_handlers <- function(env = asNamespace("ravemanager")) {
  names <- grep("^cli_topic_", ls(env, all.names = TRUE), value = TRUE)
  handlers <- lapply(names, function(name) get(name, envir = env, mode = "function"))
  names(handlers) <- sub("^cli_topic_", "", names)
  handlers
}

# How R runs the `rave` command `script`, as list(command, args): the program,
# and the arguments that come before the command's own. One written in Python
# (a .py file: installer/cli from a checkout, a test's stand-in) runs with the
# Python that `rave` names in RAVE_PYTHON; any other is a program itself.
rave_program <- function(script, python = Sys.getenv("RAVE_PYTHON")) {
  if (grepl("[.]py$", script, ignore.case = TRUE) && nzchar(python)) {
    return(list(command = python, args = script))
  }
  list(command = script, args = character())
}

# The usage, which only bin/rave holds: what `<script> --help` prints, on
# standard error. Returns 1L, the status of a command that was not understood.
cli_usage <- function(ctx) {
  rave <- rave_program(ctx$script)
  text <- tryCatch(
    suppressWarnings(system2(rave$command, c(shQuote(rave$args), "--help"), stdout = TRUE, stderr = FALSE)),
    error = function(e) character()
  )
  if (length(text)) message(paste(text, collapse = "\n"))
  1L
}

# `<prefix><words[1]>(words[-1], options, ctx)`; an unknown or missing
# subcommand gets the usage and 1L
cli_subcommand <- function(prefix, words, options, ctx, env = asNamespace("ravemanager")) {
  handler <- NULL
  if (length(words) && nzchar(words[[1]]) && grepl("^[A-Za-z0-9_]+$", words[[1]])) {
    handler <- get0(paste0(prefix, words[[1]]), envir = env, mode = "function", inherits = FALSE)
  }
  if (is.null(handler)) {
    return(cli_usage(ctx))
  }
  handler(words[-1], options, ctx)
}

# Every handler calls it first: an option outside `allowed` (profile is always
# allowed) stops the command
cli_allow <- function(options, allowed, command) {
  unknown <- setdiff(names(options), c(allowed, "profile"))
  if (length(unknown)) {
    stop(sprintf("rave: unknown option --%s for %s.", unknown[[1]], command), call. = FALSE)
  }
  invisible(TRUE)
}

# The build folder `rave` runs with: RAVE_BUILD_DIR when it is set and not
# empty, as bin/rave takes it (installer/macos/rave-debug.sh sets it, so that
# a checkout's script runs on another build), else the folder above the
# script's bin/, or the `current` in it when that is the build (it has a BUILD
# file and the folder has none), as on Windows, where rave.exe is in <root>/bin
rave_build_dir <- function(script, env = Sys.getenv("RAVE_BUILD_DIR")) {
  if (length(env) == 1L && !is.na(env) && nzchar(env)) {
    return(env)
  }
  above <- dirname(dirname(script))
  current <- file.path(above, "current")
  if (!file.exists(file.path(above, "BUILD")) && file.exists(file.path(current, "BUILD"))) current else above
}

# What the handlers know about the run
cli_context <- function(root, script, options, paths) {
  list(
    root = root,
    script = script,
    build = rave_build_dir(script),
    paths = paths,
    profile_given = command_option(options, "profile"),
    json = command_option(options, "json") == "true",
    owner = Sys.info()[["user"]]
  )
}

# The profile given with --profile, else the one pkg_profile_path() picks
cli_profile_path <- function(ctx) {
  if (nzchar(ctx$profile_given)) ctx$profile_given else pkg_profile_path()
}

# `args` is <topic> <words...>, with --profile=<path> last when the command was
# given --profile. Never stops: returns the exit status.
#
# Keep this contract stable, as for session_list_command() and
# session_stop_command() (R/cli-session-commands.R): an installed `rave`
# command calls ravemanager:::cli_command(args, root, script) by name, with
# positional arguments (CLI_CODE in installer/cli/rave_cli/sessions.py; CODE_CLI
# in the soft-retired bash script), for `rave job`,
# `rave status`, `rave info` and the other commands it hands to R, while
# `rave update` replaces ravemanager under that bin/rave. A renamed function,
# a reordered argument, or a change in what it prints and returns breaks
# those commands of every installed build after an update (and launcher 2,
# which runs them).
cli_command <- function(args, root, script, handlers = cli_handlers(), paths = rave_paths()) {
  tryCatch({
    parsed <- command_args(args)
    options <- parsed$options
    ctx <- cli_context(root, script, options, paths)
    options <- options[names(options) != "profile"]
    words <- parsed$words
    topic <- if (length(words)) words[[1]] else ""
    if (!nzchar(topic) || !topic %in% names(handlers)) {
      return(cli_usage(ctx))
    }
    status <- handlers[[topic]](words[-1], options, ctx)
    if (is.numeric(status) && length(status) == 1L && !is.na(status)) as.integer(status) else 0L
  }, error = function(e) {
    message(conditionMessage(e))
    1L
  })
}

# ---- Output ---------------------------------------------------------------

# Lines: each column as wide as its widest cell (header included), two spaces
# apart, no trailing spaces. `rows` is a list of character vectors; each row
# gets exactly one cell per column (a short row is filled with empty cells,
# the cells past the last column are left out), and NA is an empty cell.
cli_table <- function(rows, columns) {
  n <- length(columns)
  fit <- function(row) {
    row <- as.character(row)
    row[is.na(row)] <- ""
    row <- row[seq_len(min(length(row), n))]
    c(row, rep("", n - length(row)))
  }
  cells <- lapply(c(list(columns), rows), fit)
  widths <- vapply(seq_len(n), function(j) {
    max(nchar(vapply(cells, function(row) row[[j]], ""), type = "width"))
  }, 1L)
  vapply(cells, function(row) {
    padded <- paste0(row, strrep(" ", widths - nchar(row, type = "width")))
    sub(" +$", "", paste(padded, collapse = "  "))
  }, "")
}

# `Name: value` lines (`Name:` alone for an empty value)
cli_record <- function(fields) {
  values <- vapply(fields, function(x) paste(as.character(x), collapse = " "), "")
  sub(" +$", "", paste0(names(fields), ": ", values))
}

# One line of JSON; scalars are unboxed, NA and NULL are null
cli_json <- function(x) {
  asNamespace("jsonlite")$toJSON(x, auto_unbox = TRUE, null = "null", na = "null", digits = NA)
}

cli_out <- function(lines) {
  writeLines(as.character(lines), stdout())
  invisible(lines)
}
