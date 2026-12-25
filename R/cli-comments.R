# `rave comment`: what launcher 2 does with the comments that RAVE's modules
# save (shidashi's commenting): change the text and the tags of one, add or
# change a reply, save the settings of its module's pipeline beside it, load
# the settings one was made with into a session's module, and write a report
# of several.
#
# A comment is a folder comment-<yymmddTHHMMSS>-<4 characters> in the folder
# of its session (<comments>/<session id>/, as ravedash makes it), with
# meta.json (its record), context.md, screenshot.png, figures/ and tables/,
# and, from a RAVE module, pipeline-settings.yaml. The session's folder also
# holds tags.json. replies.json, in the comment's folder, is this file's own:
# {"replies": [{id, author, created_at, updated_at, text}]}, oldest first;
# so is pipeline-settings.rds (`rave comment settings`).
#
# What a person typed (texts, tags, the list of comments) comes in a JSON
# file, --input=<file>, never on the command line, so quotes, line breaks and
# a leading "--" need no care. Internal; jsonlite, shidashi, ravepipeline and
# rmarkdown through asNamespace().

# The names shidashi gives a comment's folder, and this file a reply
comment_id_pattern <- "^comment-[0-9]{6}T[0-9]{6}-[a-z0-9]{4}$"
reply_id_pattern <- "^reply-[0-9]{6}T[0-9]{6}-[a-z0-9]{4}$"
# shidashi's digest of the state key (subject code for subject modules; "*"
# for group modules; comment_no_state_key before a subject was loaded)
comment_subject_key_pattern <- "^[0-9a-f]{32}$"
comment_no_state_key <- "db41907f4f43686fe19edc3d7eb1082"

# `x` when it is one string, else ""
comment_string <- function(x) {
  if (is.character(x) && length(x) == 1L && !is.na(x)) x else ""
}

# The folder of a comment, normalized: `path` must be a folder named as a
# comment (comment_id_pattern) with a meta.json; stops otherwise
comment_folder <- function(path) {
  path <- as.character(path)
  meta_file <- if (length(path) == 1L && !is.na(path)) file.path(path, "meta.json") else ""
  if (length(path) != 1L || is.na(path) || !dir.exists(path) || !grepl(comment_id_pattern, basename(path)) ||
      !file.exists(meta_file) || dir.exists(meta_file)) {
    stop(sprintf("%s is not a comment's folder.", paste(path, collapse = " ")), call. = FALSE)
  }
  normalizePath(path)
}

# The record of the comment in `folder` (meta.json) as a nested list
comment_meta <- function(folder) {
  meta <- tryCatch(
    asNamespace("jsonlite")$fromJSON(file.path(folder, "meta.json"), simplifyVector = FALSE),
    error = function(e) NULL
  )
  if (!is.list(meta)) {
    stop(sprintf("The record of %s (meta.json) cannot be read.", basename(folder)), call. = FALSE)
  }
  meta
}

# The id of the module a comment was made in, "" when its record has none
comment_module_id <- function(meta) {
  module <- comment_string(meta$module_id)
  if (!nzchar(module) && is.list(meta$context)) {
    module <- comment_string(meta$context$module_id)
  }
  module
}

# The id of the session a comment was made in: the name of the folder its
# folder is in, "" when that is not a session's id
comment_session_id <- function(folder) {
  id <- basename(dirname(folder))
  if (grepl(session_id_pattern, id)) id else ""
}

# The file `rave comment settings` saves in a comment's folder: the settings
# of its module's pipeline as the pipeline reads them (get_settings()), an R
# list with their structure kept
comment_settings_rds <- "pipeline-settings.rds"

# Whether the comment in `folder` has the settings of its pipeline: the file
# `rave comment settings` saves, the file a RAVE module saves, or the copy in
# its record
comment_has_settings <- function(folder, meta = comment_meta(folder)) {
  file.exists(file.path(folder, comment_settings_rds)) ||
    file.exists(file.path(folder, "pipeline-settings.yaml")) ||
    (is.list(meta$pipeline_settings) && length(meta$pipeline_settings) > 0L)
}

# Whether `value` stands in settings.yaml for a value that a pipeline keeps in
# a file of its own in its data/ folder: ravepipeline's
# "${EXTDATA-SETTINGS|<name>|<format>}", or a text that starts with "$extdata"
# (the rule of restore_comment_pipeline() in rave-pipelines). Loaded as a
# setting, the text itself would be saved as that data.
comment_settings_placeholder <- function(value) {
  is.character(value) && length(value) == 1L && !is.na(value) &&
    (startsWith(value, "${EXTDATA-SETTINGS|") || startsWith(value, "$extdata"))
}

# The settings a comment was made with, as a named list without the unnamed
# ones. pipeline-settings.rds when the comment has it: the pipeline's own
# values, those of its data/ folder included (stops when the file cannot be
# read). Else pipeline-settings.yaml, else the copy in its record, both
# without the placeholders of comment_settings_placeholder(). list() when
# there are none.
comment_pipeline_settings <- function(folder, meta = comment_meta(folder)) {
  rds <- file.path(folder, comment_settings_rds)
  if (file.exists(rds)) {
    settings <- tryCatch(readRDS(rds), error = function(e) NULL)
    if (!is.list(settings)) {
      stop(sprintf("The settings of %s (%s) cannot be read.", basename(folder), comment_settings_rds),
           call. = FALSE)
    }
    names <- names(settings)
    if (is.null(names)) {
      return(list())
    }
    # (`[` also drops the attributes pipeline_name and pipeline_version)
    return(settings[!is.na(names) & nzchar(names)])
  }
  settings <- NULL
  file <- file.path(folder, "pipeline-settings.yaml")
  if (file.exists(file)) {
    settings <- tryCatch(as.list(asNamespace("ravepipeline")$load_yaml(file)), error = function(e) NULL)
  }
  if (!is.list(settings) || !length(settings)) {
    # simplifyVector = TRUE turns JSON arrays of scalars into atomic vectors,
    # matching ravepipeline::load_yaml() on pipeline-settings.yaml
    simplified <- tryCatch(
      asNamespace("jsonlite")$fromJSON(
        file.path(folder, "meta.json"), simplifyVector = TRUE, simplifyDataFrame = FALSE, simplifyMatrix = FALSE
      ),
      error = function(e) NULL
    )
    fallback <- if (is.list(simplified) && is.list(simplified$pipeline_settings)) {
      simplified$pipeline_settings
    } else {
      meta$pipeline_settings
    }
    settings <- if (is.list(fallback)) fallback else list()
  }
  names <- names(settings)
  if (is.null(names)) {
    return(list())
  }
  settings <- settings[!is.na(names) & nzchar(names)]
  settings[!vapply(settings, comment_settings_placeholder, NA)]
}

# For `rave job start --type=rave_session --from-comment=<folder>`: list(folder,
# id, module) of a comment a new session can be made from. Stops when `path`
# is not a comment's folder, when its record names no module (or one that
# cannot be a folder's name), and when it has no saved settings.
comment_reproduce_check <- function(path) {
  folder <- comment_folder(path)
  id <- basename(folder)
  meta <- comment_meta(folder)
  module <- comment_module_id(meta)
  if (!nzchar(module) || !plain_name(module)) {
    stop(sprintf("%s does not say which module it was made in, so it cannot be reproduced.", id), call. = FALSE)
  }
  if (!comment_has_settings(folder, meta)) {
    stop(sprintf("%s has no saved pipeline settings, so it cannot be reproduced.", id), call. = FALSE)
  }
  list(folder = folder, id = id, module = module)
}

# What --input=<file> holds, as a list: the file must be there and be a JSON
# object
comment_input <- function(options, command) {
  file <- command_option(options, "input")
  if (!nzchar(file)) {
    stop(sprintf("rave comment %s needs --input=<json file>.", command), call. = FALSE)
  }
  if (!file.exists(file) || dir.exists(file)) {
    stop(sprintf("rave comment %s: no input file at %s", command, file), call. = FALSE)
  }
  input <- tryCatch(asNamespace("jsonlite")$fromJSON(file, simplifyVector = FALSE), error = function(e) NULL)
  if (!is.list(input) || (length(input) && is.null(names(input)))) {
    stop(sprintf("rave comment %s: %s is not a JSON object.", command, file), call. = FALSE)
  }
  input
}

# JSON as a file keeps it: indented, scalars unboxed
comment_json <- function(x) {
  as.character(asNamespace("jsonlite")$toJSON(x, auto_unbox = TRUE, null = "null", pretty = TRUE))
}

# A new id of `prefix` ("reply"): <prefix>-<yymmddTHHMMSS>-<4 of a-z0-9>, not
# one of `taken`
comment_new_id <- function(prefix, taken = character(), time = Sys.time()) {
  repeat {
    tail <- paste(sample(c(letters, 0:9), 4L, replace = TRUE), collapse = "")
    id <- sprintf("%s-%s-%s", prefix, format(time, "%y%m%dT%H%M%S"), tail)
    if (!id %in% taken) {
      return(id)
    }
  }
}

# `rave comment <subcommand> ...`: cli_comment_<subcommand>()
cli_topic_comment <- function(words, options, ctx) {
  cli_subcommand("cli_comment_", words, options, ctx)
}

# ---- `rave comment edit` -------------------------------------------------------

# shidashi's comment_store(), NULL when shidashi is not installed or has none
# yet (before 0.3.1.3)
comment_store_maker <- function() {
  shidashi <- tryCatch(asNamespace("shidashi"), error = function(e) NULL)
  if (!is.null(shidashi)) get0("comment_store", envir = shidashi, mode = "function", inherits = FALSE)
}

# shidashi's store of the session folder the comment in `folder` is in, with
# what is there read (the tags of the session's other comments, which a
# change of tags writes back). Stops when this RAVE's shidashi has no
# comment_store() yet.
comment_store_for <- function(folder) {
  make <- comment_store_maker()
  if (is.null(make)) {
    stop("This RAVE cannot change comments: its shidashi package is too old. Update RAVE (rave update), then try again.",
         call. = FALSE)
  }
  store <- make(dirname(folder))
  store$reload()
  store
}

# `rave comment edit <folder> --input=<json file> [--json]`: changes the text
# of a comment (`comment`, a string) and its tags (`tags`, an array; an empty
# one takes them all away); what the input leaves out stays. shidashi's own
# store writes it: meta.json, context.md and the session's tags.json. Prints
# "Saved <id>", or with --json {id, comment, tags, updated_at}.
cli_comment_edit <- function(words, options, ctx) {
  cli_allow(options, c("input", "json"), "comment edit")
  if (length(words) != 1L) {
    return(cli_usage(ctx))
  }
  folder <- comment_folder(words[[1]])
  input <- comment_input(options, "edit")
  given <- intersect(c("comment", "tags"), names(input))
  if (!length(given)) {
    stop("rave comment edit: the input has neither `comment` nor `tags`.", call. = FALSE)
  }
  text <- NULL
  if ("comment" %in% given) {
    if (is.null(input$comment)) {
      stop("rave comment edit: `comment` cannot be null.", call. = FALSE)
    }
    text <- trimws(paste(as.character(unlist(input$comment)), collapse = "\n"))
  }
  tags <- NULL
  if ("tags" %in% given) {
    if (is.null(input$tags)) {
      stop("rave comment edit: `tags` cannot be null.", call. = FALSE)
    }
    tags <- as.character(unlist(input$tags))
  }
  with_file_lock(file.path(dirname(folder), "tags.json"), {
    store <- comment_store_for(folder)
    store$update(basename(folder), comment = text, tags = tags)
  })
  meta <- comment_meta(folder)
  if (ctx$json) {
    cli_out(cli_json(list(
      id = basename(folder), comment = comment_string(meta$comment),
      tags = as.list(as.character(unlist(meta$tags))), updated_at = comment_string(meta$updated_at)
    )))
  } else {
    cli_out(paste("Saved", basename(folder)))
  }
  0L
}

# ---- `rave comment reply` ------------------------------------------------------

# The replies to the comment in `folder` (replies.json), oldest first, each
# list(id, author, created_at, updated_at, text) of strings; list() when
# there are none. A file that cannot be read gives list() too, unless
# `strict`: then it stops, so that a change never writes over replies it
# could not read.
comment_replies <- function(folder, strict = FALSE) {
  path <- file.path(folder, "replies.json")
  if (!file.exists(path)) {
    return(list())
  }
  data <- tryCatch(asNamespace("jsonlite")$fromJSON(path, simplifyVector = FALSE), error = function(e) NULL)
  replies <- if (is.list(data)) data$replies
  if (!is.list(replies)) {
    if (strict) {
      stop(sprintf("The replies of %s (replies.json) cannot be read.", basename(folder)), call. = FALSE)
    }
    return(list())
  }
  fields <- c("id", "author", "created_at", "updated_at", "text")
  replies <- replies[vapply(replies, function(reply) is.list(reply) && nzchar(comment_string(reply$id)), NA)]
  lapply(replies, function(reply) {
    stats::setNames(lapply(fields, function(name) comment_string(reply[[name]])), fields)
  })
}

# `rave comment reply <folder> --input=<json file> [--json]`: adds a reply to
# a comment (`author`, who writes; `text`), or, with `id`, changes the text
# of that reply, which only its author may. replies.json is read and written
# under its lock (with_file_lock()), through a temporary file. Prints "Saved
# <reply id>", or with --json the reply.
cli_comment_reply <- function(words, options, ctx) {
  cli_allow(options, c("input", "json"), "comment reply")
  if (length(words) != 1L) {
    return(cli_usage(ctx))
  }
  folder <- comment_folder(words[[1]])
  input <- comment_input(options, "reply")
  text <- trimws(paste(as.character(unlist(input$text)), collapse = "\n"))
  if (!nzchar(text)) {
    stop("The reply is empty: type some text first.", call. = FALSE)
  }
  author <- trimws(comment_string(input$author))
  if (!nzchar(author)) {
    stop("rave comment reply: the input does not say who writes (`author`).", call. = FALSE)
  }
  id <- comment_string(input$id)
  path <- file.path(folder, "replies.json")
  reply <- with_file_lock(path, {
    replies <- comment_replies(folder, strict = TRUE)
    now <- iso_time()
    if (nzchar(id)) {
      at <- which(vapply(replies, function(reply) identical(reply$id, id), NA))
      if (!length(at)) {
        stop(sprintf("rave comment reply: %s has no reply %s.", basename(folder), id), call. = FALSE)
      }
      at <- at[[1L]]
      if (!identical(replies[[at]]$author, author)) {
        stop(sprintf("Only %s can change this reply.", replies[[at]]$author), call. = FALSE)
      }
      replies[[at]]$text <- text
      replies[[at]]$updated_at <- now
    } else {
      taken <- vapply(replies, function(reply) reply$id, "")
      at <- length(replies) + 1L
      replies[[at]] <- list(
        id = comment_new_id("reply", taken), author = author, created_at = now, updated_at = now, text = text
      )
    }
    write_lines_atomic(path, comment_json(list(replies = replies)))
    replies[[at]]
  })
  if (ctx$json) {
    cli_out(cli_json(reply))
  } else {
    cli_out(paste("Saved", reply$id))
  }
  0L
}

# ---- `rave comment apply` ------------------------------------------------------

# The pipeline of `module_dir`, the folder of the module `module` in the
# session at `session_path`, opened by `open` (ravepipeline's
# pipeline_from_path()). ravepipeline opens the installed pipeline of the
# same name when the folder is not a pipeline, so the pipeline it gives must
# be that folder; stops otherwise.
comment_open_module <- function(module_dir, module, session_path, open) {
  pipeline <- open(module_dir)
  opened <- comment_string(as.character(pipeline$pipeline_path))
  if (!nzchar(opened) || !identical(normalizePath(opened, mustWork = FALSE), normalizePath(module_dir))) {
    stop(sprintf("The module %s of the session at %s could not be opened as a pipeline.", module, session_path),
         call. = FALSE)
  }
  pipeline
}

# Loads the settings the comment in `folder` was made with
# (comment_pipeline_settings(): pipeline-settings.rds when it has one) into
# the module of that comment in the session at `session_path`:
# <session_path>/modules/<module>, through the pipeline's own set_settings().
# `open` opens a pipeline folder (comment_open_module()); nothing is written
# when it gives another folder's pipeline. Returns list(id, module, settings
# = the names loaded).
comment_apply_settings <- function(folder, session_path,
                                   open = asNamespace("ravepipeline")$pipeline_from_path) {
  id <- basename(folder)
  meta <- comment_meta(folder)
  module <- comment_module_id(meta)
  if (!nzchar(module) || !plain_name(module)) {
    stop(sprintf("%s does not say which module it was made in.", id), call. = FALSE)
  }
  settings <- comment_pipeline_settings(folder, meta)
  if (!length(settings)) {
    stop(sprintf("%s has no saved pipeline settings, so there is nothing to load.", id), call. = FALSE)
  }
  module_dir <- file.path(session_path, "modules", module)
  if (!dir.exists(module_dir)) {
    stop(sprintf("The session at %s has no module %s.", session_path, module), call. = FALSE)
  }
  pipeline <- comment_open_module(module_dir, module, session_path, open)
  name <- comment_string(meta$pipeline_name)
  if (nzchar(name) && !identical(comment_string(pipeline$pipeline_name), name)) {
    stop(sprintf(
      "%s belongs to the pipeline %s, not %s.", id, name, comment_string(pipeline$pipeline_name)
    ), call. = FALSE)
  }
  pipeline$set_settings(.list = settings)
  list(id = id, module = module, settings = names(settings))
}

# `rave comment apply --session-path=<folder> <comment folder> [--json]`:
# comment_apply_settings(). Prints "Loaded <n> settings of <id> into <module>
# of <session folder's name>", or with --json {id, module, settings}.
cli_comment_apply <- function(words, options, ctx) {
  cli_allow(options, c("session-path", "json"), "comment apply")
  if (length(words) != 1L) {
    return(cli_usage(ctx))
  }
  folder <- comment_folder(words[[1]])
  session_path <- command_option(options, "session-path")
  if (!nzchar(session_path)) {
    stop("rave comment apply needs --session-path=<the session's folder>.", call. = FALSE)
  }
  if (!dir.exists(session_path)) {
    stop(sprintf("rave comment apply: no session folder at %s", session_path), call. = FALSE)
  }
  loaded <- comment_apply_settings(folder, session_path)
  if (ctx$json) {
    cli_out(cli_json(list(id = loaded$id, module = loaded$module, settings = as.list(loaded$settings))))
  } else {
    cli_out(sprintf(
      "Loaded %d settings of %s into %s of %s", length(loaded$settings), loaded$id, loaded$module,
      basename(session_path)
    ))
  }
  0L
}

# ---- `rave comment settings` ---------------------------------------------------

# The name of the pipeline in the module folder `module_dir` that the comment
# with the record `meta` was made with: its record's pipeline_name, else its
# module's id (the two are the same in RAVE's modules), when that folder has
# make-main.R and make-<name>.R. "" when it has not: a module without a
# pipeline (epoch_generator has make-main.R alone), whose settings.yaml is
# the module's only.
comment_module_pipeline <- function(module_dir, meta) {
  name <- comment_string(meta$pipeline_name)
  if (!nzchar(name)) {
    name <- comment_module_id(meta)
  }
  if (!nzchar(name) || !plain_name(name)) {
    return("")
  }
  if (all(file.exists(file.path(module_dir, c("make-main.R", sprintf("make-%s.R", name)))))) name else ""
}

# Saves the settings of the pipeline of the module that the comment in
# `folder` was made in, in the session at `session_path`, into `folder`: what
# the pipeline's get_settings() gives (the values it keeps in its data/
# folder included, where settings.yaml has only a placeholder) as
# pipeline-settings.rds, with the attributes pipeline_name and
# pipeline_version, through a temporary file; and the module's settings.yaml
# as pipeline-settings.yaml when the comment has none. A module without a
# pipeline (comment_module_pipeline()) gets nothing. `open` opens a pipeline
# folder (comment_open_module()). Returns list(id, module, pipeline,
# version), pipeline and version NA without a pipeline (version also when
# the pipeline's DESCRIPTION has none).
comment_save_settings <- function(folder, session_path,
                                  open = asNamespace("ravepipeline")$pipeline_from_path) {
  id <- basename(folder)
  meta <- comment_meta(folder)
  module <- comment_module_id(meta)
  if (!nzchar(module) || !plain_name(module)) {
    stop(sprintf("%s does not say which module it was made in.", id), call. = FALSE)
  }
  module_dir <- file.path(session_path, "modules", module)
  if (!dir.exists(module_dir)) {
    stop(sprintf("The session at %s has no module %s.", session_path, module), call. = FALSE)
  }
  saved <- list(id = id, module = module, pipeline = NA_character_, version = NA_character_)
  name <- comment_module_pipeline(module_dir, meta)
  if (!nzchar(name)) {
    return(saved)
  }
  pipeline <- comment_open_module(module_dir, module, session_path, open)
  settings <- pipeline$get_settings()
  if (!is.list(settings)) {
    stop(sprintf("The pipeline of the module %s of the session at %s gave no settings.", module, session_path),
         call. = FALSE)
  }
  version <- comment_string(as.character(pipeline$description$Version))
  attr(settings, "pipeline_name") <- name
  attr(settings, "pipeline_version") <- if (nzchar(version)) version else NA_character_
  temp <- tempfile(".pipeline-settings-", tmpdir = folder, fileext = ".rds")
  on.exit(unlink(temp), add = TRUE)
  saveRDS(settings, temp)
  if (!file.rename(temp, file.path(folder, comment_settings_rds))) {
    stop(sprintf("The settings of %s cannot be saved in its folder.", id), call. = FALSE)
  }
  yaml <- file.path(folder, "pipeline-settings.yaml")
  module_yaml <- file.path(module_dir, "settings.yaml")
  if (!file.exists(yaml) && file.exists(module_yaml)) {
    temp_yaml <- tempfile(".pipeline-settings-", tmpdir = folder, fileext = ".yaml")
    on.exit(unlink(temp_yaml), add = TRUE)
    if (file.copy(module_yaml, temp_yaml)) {
      file.rename(temp_yaml, yaml)
    }
  }
  saved$pipeline <- name
  if (nzchar(version)) {
    saved$version <- version
  }
  saved
}

# `rave comment settings --session-path=<folder> <comment folder>... [--json]`:
# comment_save_settings() for each comment, all made in that session. Prints
# a line a comment, or with --json {"comments": [{folder (as given), id,
# module, pipeline, version, error}]}, null where there is none. One comment
# that fails never stops the others; the status is then 1.
cli_comment_settings <- function(words, options, ctx) {
  cli_allow(options, c("session-path", "json"), "comment settings")
  if (!length(words)) {
    return(cli_usage(ctx))
  }
  session_path <- command_option(options, "session-path")
  if (!nzchar(session_path)) {
    stop("rave comment settings needs --session-path=<the session's folder>.", call. = FALSE)
  }
  if (!dir.exists(session_path)) {
    stop(sprintf("rave comment settings: no session folder at %s", session_path), call. = FALSE)
  }
  results <- lapply(words, function(path) {
    tryCatch(
      c(list(folder = path), comment_save_settings(comment_folder(path), session_path),
        list(error = NA_character_)),
      error = function(e) {
        list(folder = path, id = basename(path), module = NA_character_, pipeline = NA_character_,
             version = NA_character_, error = conditionMessage(e))
      }
    )
  })
  failed <- vapply(results, function(result) !is.na(result$error), NA)
  if (ctx$json) {
    cli_out(cli_json(list(comments = results)))
  } else {
    cli_out(vapply(results, function(result) {
      if (!is.na(result$error)) {
        sprintf("%s: %s", result$id, result$error)
      } else if (is.na(result$pipeline)) {
        sprintf("%s: its module %s has no pipeline, so there are no settings to save", result$id, result$module)
      } else {
        sprintf("%s: saved the settings of the pipeline %s %s", result$id, result$pipeline,
                if (is.na(result$version)) "(no version)" else result$version)
      }
    }, ""))
  }
  if (any(failed)) 1L else 0L
}

# ---- `rave comment report` -----------------------------------------------------

# `text` on one line, with every ASCII punctuation character behind a
# backslash: pandoc then reads each as itself, never as Markdown or HTML
comment_md_text <- function(text) {
  text <- gsub("[[:space:]]+", " ", trimws(comment_string(text)))
  gsub("([!-/:-@\\[-`{-~])", "\\\\\\1", text, perl = TRUE)
}

# `text` cut to `width` characters, "..." at its end when it was longer
comment_cut <- function(text, width) {
  text <- comment_string(text)
  if (nchar(text) > width) paste0(substr(text, 1L, width - 3L), "...") else text
}

# The state of an output when its comment was made, worded as shidashi's own
# summary (context.md) words it: "error", "recalculating" or "ready". The
# record keeps the two flags, and no state of its own.
comment_output_state <- function(item) {
  if (isTRUE(item$has_error)) {
    "error"
  } else if (isTRUE(item$recalculating)) {
    "recalculating"
  } else {
    "ready"
  }
}

# A text of several lines as the lines of a Markdown quote: each line escaped
# (comment_md_text()), a line break kept as one, an empty line as a new
# paragraph
comment_md_quote <- function(text) {
  lines <- strsplit(comment_string(text), "\r?\n")[[1]]
  lines <- vapply(lines, comment_md_text, "", USE.NAMES = FALSE)
  if (!length(lines)) {
    return(character())
  }
  more <- c(nzchar(lines[-1L]), FALSE)
  paste0("> ", lines, ifelse(nzchar(lines) & more, "\\", ""))
}

# A time shidashi wrote ("2026-12-22T11:33:32-05:00") as "2026-12-22 11:33:32
# (-05:00)"; any other text as it is
comment_time_text <- function(time) {
  time <- comment_string(time)
  pattern <- "^([0-9]{4}-[0-9]{2}-[0-9]{2})T([0-9]{2}:[0-9]{2}:[0-9]{2})(Z|[+-][0-9]{2}:?[0-9]{2})$"
  if (!grepl(pattern, time)) {
    return(time)
  }
  zone <- sub(pattern, "\\3", time)
  sprintf("%s %s (%s)", sub(pattern, "\\1", time), sub(pattern, "\\2", time), if (zone == "Z") "UTC" else zone)
}

# The value of an input as a short text: scalars joined by ", ", anything
# nested as JSON; at most 300 characters
comment_value_text <- function(value) {
  if (is.null(value)) {
    return("")
  }
  flat <- unlist(value)
  text <- if (is.list(value) && (length(flat) != length(value) || !is.null(names(value)))) {
    as.character(asNamespace("jsonlite")$toJSON(value, auto_unbox = TRUE, null = "null"))
  } else {
    paste(as.character(flat), collapse = ", ")
  }
  comment_cut(gsub("[[:space:]]+", " ", text), 300L)
}

# A Markdown table: `header` and the rows (character vectors as long as
# `header`), every cell escaped
comment_md_table <- function(header, rows) {
  line <- function(cells) paste0("| ", paste(vapply(cells, comment_md_text, ""), collapse = " | "), " |")
  c(line(header), paste0("|", paste(rep("---", length(header)), collapse = "|"), "|"), vapply(rows, line, ""))
}

# The subject code of a comment's record (matching launcher/comments.py's
# subject_of()): "" when the comment has no subject state (a group module's
# "*", or comment_no_state_key before a subject was loaded); else
# `state_content`, falling back to `pipeline_settings$subject_code`
comment_subject <- function(meta, saved = if (is.list(meta$pipeline_settings)) meta$pipeline_settings else list()) {
  key <- comment_string(meta$digest)
  if (!grepl(comment_subject_key_pattern, key) || identical(key, comment_no_state_key)) {
    return("")
  }
  subject <- trimws(comment_string(meta$state_content))
  if (!nzchar(subject)) {
    subject <- trimws(comment_string(saved$subject_code))
  }
  gsub("[[:space:]]+", " ", subject)
}

# The files a comment's record lists under `key` ("screenshot", "figures",
# "tables"), as paths relative to its folder: only plain ones (no "..", not
# absolute, no symlinks pointing outside `folder`) that are regular files inside
# `folder`
comment_listed_files <- function(folder, meta, key) {
  files <- if (is.list(meta$files)) as.character(unlist(meta$files[[key]])) else character()
  files <- files[!is.na(files) & nzchar(files) & !startsWith(files, "/") &
                   !grepl("\\", files, fixed = TRUE) & !grepl("(^|/)[.][.](/|$)", files)]
  if (!length(files)) {
    return(character())
  }
  inside <- tryCatch(normalizePath(folder, mustWork = TRUE), error = function(e) "")
  if (!nzchar(inside)) {
    return(character())
  }
  prefix <- paste0(sub("/+$", "", inside), "/")
  keep <- vapply(files, function(name) {
    path <- file.path(folder, name)
    if (!file.exists(path) || dir.exists(path)) {
      return(FALSE)
    }
    resolved <- tryCatch(normalizePath(path, mustWork = TRUE), error = function(e) "")
    nzchar(resolved) && startsWith(resolved, prefix)
  }, FALSE, USE.NAMES = FALSE)
  files[keep]
}

# The Markdown of one comment of a report, as lines: the heading "<number>.
# <module> - <subject>", who wrote it and when, its tags, project, session
# and id, its text as a quote, the replies, the screenshot and the figures
# (copied to <output>/report_images/<number>-<id>/, which the lines name), the
# tables (the first 20 rows and 30 columns of each), the inputs and outputs of
# the commented area and the saved settings of the pipeline.
comment_report_section <- function(folder, number, output) {
  id <- basename(folder)
  meta <- comment_meta(folder)
  context <- if (is.list(meta$context)) meta$context else list()
  saved <- if (is.list(meta$pipeline_settings)) meta$pipeline_settings else list()
  module <- comment_string(context$module_label)
  if (!nzchar(module)) {
    module <- comment_module_id(meta)
  }
  subject <- comment_subject(meta, saved)
  heading <- paste(c(if (nzchar(module)) module else "Comment", if (nzchar(subject)) subject), collapse = " - ")
  author <- trimws(comment_string(meta$author))
  if (!nzchar(author)) {
    author <- "unknown"
  }
  tags <- as.character(unlist(meta$tags))
  facts <- c(
    Tags = paste(tags, collapse = ", "), Project = comment_string(saved$project_name),
    Subject = subject, Session = comment_session_id(folder), Comment = id,
    Area = comment_string(context$card_title)
  )
  facts <- facts[nzchar(facts)]
  lines <- c(
    sprintf("# %d\\. %s", number, comment_md_text(heading)), "",
    sprintf("**%s**, %s", comment_md_text(author),
            comment_md_text(comment_time_text(meta$created_at))), "",
    paste0("- ", names(facts), ": ", vapply(facts, comment_md_text, "")), "",
    comment_md_quote(meta$comment), ""
  )

  replies <- comment_replies(folder)
  if (length(replies)) {
    lines <- c(lines, "## Replies", "")
    for (reply in replies) {
      reply_author <- trimws(comment_string(reply$author))
      if (!nzchar(reply_author)) {
        reply_author <- "unknown"
      }
      lines <- c(
        lines,
        sprintf("**%s**, %s", comment_md_text(reply_author), comment_md_text(comment_time_text(reply$created_at))),
        "", comment_md_quote(reply$text), ""
      )
    }
  }

  # Images: copied under names of this file's own making (no SVG, which can
  # carry scripts: matching launcher/comments.py's IMAGE_TYPES)
  files_dir <- file.path("report_images", sprintf("%03d-%s", number, id))
  image <- function(file, name, label) {
    extension <- tolower(tools::file_ext(file))
    if (!extension %in% c("png", "jpg", "jpeg", "gif", "webp")) {
      return(character())
    }
    target <- file.path(files_dir, paste0(name, ".", extension))
    dir.create(file.path(output, files_dir), recursive = TRUE, showWarnings = FALSE)
    if (!file.copy(file.path(folder, file), file.path(output, target), overwrite = TRUE)) {
      return(character())
    }
    c(sprintf("![%s](%s)", label, target), "")
  }
  screenshot <- comment_listed_files(folder, meta, "screenshot")
  if (length(screenshot)) {
    shown <- image(screenshot[[1L]], "screenshot", "Screenshot")
    if (length(shown)) {
      lines <- c(lines, "## Screenshot", "", shown)
    }
  }
  figures <- comment_listed_files(folder, meta, "figures")
  shown <- unlist(lapply(seq_along(figures), function(i) {
    image(figures[[i]], sprintf("figure-%02d", i), sprintf("Figure %d", i))
  }))
  if (length(shown)) {
    lines <- c(lines, "## Figures", "", shown)
  }

  tables <- comment_listed_files(folder, meta, "tables")
  shown <- unlist(lapply(seq_along(tables), function(i) {
    table_path <- file.path(folder, tables[[i]])
    large <- isTRUE(file.size(table_path) > 5 * 1024 * 1024)
    data <- tryCatch(
      utils::read.csv(table_path, check.names = FALSE, colClasses = "character",
                      na.strings = character(), encoding = "UTF-8",
                      nrows = if (large) 21L else -1L),
      error = function(e) NULL
    )
    if (is.null(data) || !ncol(data)) {
      return(character())
    }
    names(data)[[1L]] <- sub("^\ufeff", "", names(data)[[1L]])
    if (ncol(data) > 30L) {
      data <- data[, seq_len(30L), drop = FALSE]
    }
    first <- utils::head(data, 20L)
    rows <- lapply(seq_len(nrow(first)), function(j) vapply(first[j, , drop = TRUE], as.character, ""))
    more_note <- if (nrow(data) > 20L) {
      c(if (large) "The first 20 rows." else sprintf("The first 20 of %d rows.", nrow(data)), "")
    }
    c(
      sprintf("Table %d: %s", i, comment_md_text(basename(tables[[i]]))), "",
      comment_md_table(names(data), rows), "",
      more_note
    )
  }))
  if (length(shown)) {
    lines <- c(lines, "## Tables", "", shown)
  }

  elements <- if (is.list(meta$shiny_elements)) meta$shiny_elements else list()
  named <- function(item, id_field) {
    label <- comment_string(item$label)
    comment_cut(if (nzchar(label)) label else comment_string(item[[id_field]]), 160L)
  }
  inputs <- Filter(is.list, as.list(elements$inputs))
  if (length(inputs)) {
    rows <- lapply(inputs, function(item) c(named(item, "input_id"), comment_value_text(item$value)))
    lines <- c(lines, "## Key inputs", "", comment_md_table(c("Input", "Value"), rows), "")
  }
  outputs <- Filter(is.list, as.list(elements$outputs))
  if (length(outputs)) {
    rows <- lapply(outputs, function(item) c(named(item, "output_id"), comment_output_state(item)))
    lines <- c(lines, "## Key outputs", "", comment_md_table(c("Output", "State"), rows), "")
  }

  settings_file <- file.path(folder, "pipeline-settings.yaml")
  settings_lang <- "yaml"
  text <- character()
  if (file.exists(settings_file) && !dir.exists(settings_file)) {
    text <- tryCatch(readLines(settings_file, warn = FALSE, encoding = "UTF-8"), error = function(e) character())
  }
  if (!length(text) && length(saved)) {
    settings_lang <- "json"
    text <- strsplit(comment_json(saved), "\r?\n")[[1]]
  }
  if (length(text)) {
    joined <- paste(text, collapse = "\n")
    if (nchar(joined) > 200000L) {
      joined <- paste0(substr(joined, 1L, 200000L), "\n... (cut: the export has all of it)")
      text <- strsplit(joined, "\n", fixed = TRUE)[[1]]
    }
    # A fence longer than any run of "~" in the text
    runs <- regmatches(text, gregexpr("~+", text))
    fence <- strrep("~", max(3L, nchar(unlist(runs))) + 1L)
    lines <- c(lines, "## Pipeline settings", "", paste0(fence, settings_lang), text, fence, "")
  }
  lines
}

# The Markdown of a report of the comments in `folders`, as lines, with the
# images copied under `output` (comment_report_section()). The title goes in
# the YAML header as a JSON string, which YAML reads as it is.
comment_report_markdown <- function(folders, output, title = "RAVE comments", by = "") {
  made <- sprintf("%d comment%s, %s", length(folders), if (length(folders) == 1L) "" else "s",
                  format(Sys.time(), "%Y-%m-%d %H:%M"))
  if (nzchar(by)) {
    made <- paste0(made, ", made by ", by)
  }
  quoted <- function(text) {
    as.character(asNamespace("jsonlite")$toJSON(comment_md_text(text), auto_unbox = TRUE))
  }
  lines <- c("---", paste("title:", quoted(title)), paste("subtitle:", quoted(made)), "---", "")
  for (i in seq_along(folders)) {
    lines <- c(lines, comment_report_section(folders[[i]], i, output))
  }
  lines
}

# Makes RSTUDIO_PANDOC the pandoc of the profile `rave` runs with
# (paths/pandoc), when it has one that is there: rmarkdown looks there first
comment_report_pandoc <- function(ctx) {
  folder <- tryCatch(suppressWarnings({
    config <- expand_profile_paths(read_profile(cli_profile_path(ctx)), user = profile_user())
    comment_string(config$paths$pandoc)
  }), error = function(e) "")
  if (nzchar(folder) && dir.exists(folder)) {
    Sys.setenv(RSTUDIO_PANDOC = normalizePath(folder))
  }
  invisible(folder)
}

# `rave comment report --output=<folder> --input=<json file> [--json]`: one
# report of several comments. The input names them (`comments`, an array of
# comment folders, in the report's order), and may give a `title` and who
# asked (`by`). Writes <folder>/report.md, the images it shows in
# <folder>/report_images/ (never report_files/: rmarkdown removes the folder
# <output name>_files once the HTML is made), and <folder>/report.html: one file that needs no
# other (rmarkdown, with the profile's pandoc; no MathJax, which a browser
# would fetch, and no `\(...\)` formulas, which rmarkdown would otherwise
# read into the escaped brackets of comment_md_text()). Prints the path of report.html, or with --json {html,
# markdown, comments}. Without rmarkdown or pandoc the Markdown stays and the
# command fails.
cli_comment_report <- function(words, options, ctx) {
  cli_allow(options, c("input", "output", "json"), "comment report")
  if (length(words)) {
    return(cli_usage(ctx))
  }
  input <- comment_input(options, "report")
  output <- command_option(options, "output")
  if (!nzchar(output)) {
    stop("rave comment report needs --output=<folder>.", call. = FALSE)
  }
  folders <- as.character(unlist(input$comments))
  if (!length(folders)) {
    stop("rave comment report: the input names no comments.", call. = FALSE)
  }
  folders <- vapply(folders, comment_folder, "", USE.NAMES = FALSE)
  title <- comment_string(input$title)
  if (!nzchar(title)) {
    title <- "RAVE comments"
  }
  dir.create(output, recursive = TRUE, showWarnings = FALSE)
  output <- normalizePath(output)
  unlink(file.path(output, "report_images"), recursive = TRUE)
  markdown <- file.path(output, "report.md")
  write_lines_atomic(markdown, enc2utf8(comment_report_markdown(folders, output, title, comment_string(input$by))))

  rmarkdown <- tryCatch(asNamespace("rmarkdown"), error = function(e) NULL)
  if (is.null(rmarkdown)) {
    stop(sprintf("The rmarkdown package is not installed, so the report is only Markdown: %s", markdown),
         call. = FALSE)
  }
  comment_report_pandoc(ctx)
  if (!isTRUE(rmarkdown$pandoc_available())) {
    stop(sprintf("pandoc was not found, so the report is only Markdown: %s", markdown), call. = FALSE)
  }
  html <- file.path(output, "report.html")
  unlink(html)
  rmarkdown$render(
    markdown,
    output_format = rmarkdown$html_document(
      self_contained = TRUE, toc = TRUE, toc_depth = 1, mathjax = NULL,
      md_extensions = "-tex_math_single_backslash"
    ),
    output_file = "report.html", output_dir = output, quiet = TRUE, envir = new.env(parent = globalenv())
  )
  if (!file.exists(html)) {
    stop(sprintf("The report could not be made into HTML; its Markdown is at %s", markdown), call. = FALSE)
  }
  if (ctx$json) {
    cli_out(cli_json(list(html = html, markdown = markdown, comments = length(folders))))
  } else {
    cli_out(html)
  }
  0L
}
