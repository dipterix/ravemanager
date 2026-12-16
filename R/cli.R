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

# ---- The entry point of the `rave` command (bin/rave runs it) -------------

# Every function of `env` named cli_topic_<topic>, as a list keyed by <topic>.
# Later tasks add a topic by defining its function.
cli_handlers <- function(env = asNamespace("ravemanager")) {
  names <- grep("^cli_topic_", ls(env, all.names = TRUE), value = TRUE)
  handlers <- lapply(names, function(name) get(name, envir = env, mode = "function"))
  names(handlers) <- sub("^cli_topic_", "", names)
  handlers
}

# The usage, which only bin/rave holds: what `<script> --help` prints, on
# standard error. Returns 1L, the status of a command that was not understood.
cli_usage <- function(ctx) {
  text <- tryCatch(
    suppressWarnings(system2(ctx$script, "--help", stdout = TRUE, stderr = FALSE)),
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

# What the handlers know about the run
cli_context <- function(root, script, options, paths) {
  list(
    root = root,
    script = script,
    build = dirname(dirname(script)),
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
# apart, no trailing spaces. `rows` is a list of character vectors.
cli_table <- function(rows, columns) {
  cells <- c(list(columns), lapply(rows, as.character))
  widths <- vapply(seq_along(columns), function(j) {
    max(nchar(vapply(cells, function(row) if (j <= length(row)) row[[j]] else "", ""), type = "width"))
  }, 1L)
  vapply(cells, function(row) {
    row <- c(row, rep("", length(columns) - length(row)))
    padded <- paste0(row, strrep(" ", pmax(0L, widths - nchar(row, type = "width"))))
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
