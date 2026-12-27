# `rave comment` (R/cli-comments.R): a comment's text and tags, its replies,
# its settings into a session's module, and a report of several. Every
# comment is a scratch one (make_test_comment(), helper-cli.R); nothing here
# reads or writes a real comments folder.

# Runs `rave comment <args>`: list(status, out, err)
run_comment <- function(..., profile = NULL) {
  args <- c("comment", ...)
  if (length(profile)) {
    args <- c(args, paste0("--profile=", profile))
  }
  err <- character()
  status <- NULL
  out <- utils::capture.output(
    err <- testthat::capture_messages(
      status <- ravemanager:::cli_command(args, "/apps rave", "/apps rave/r4.6/bin/rave",
                                          paths = ravemanager:::rave_paths(home = comment_home))
    ),
    type = "output"
  )
  list(status = status, out = out, err = paste(err, collapse = ""))
}
comment_home <- cli_test_home()

# A JSON file of `x`, for --input
input_file <- function(x) {
  file <- tempfile("comment-input-", tmpdir = comment_home, fileext = ".json")
  writeLines(as.character(asNamespace("jsonlite")$toJSON(x, auto_unbox = TRUE, null = "null")), file)
  paste0("--input=", file)
}

read_json <- function(file) {
  asNamespace("jsonlite")$fromJSON(file, simplifyVector = FALSE)
}

comment_root <- function() {
  root <- file.path(cli_test_home(), "comments folder")
  dir.create(root)
  root
}

skip_without_comment_store <- function() {
  skip_if_not_installed("jsonlite")
  skip_if_not_installed("shidashi")
  # shidashi's imports may warn while they load; that is not this test's
  skip_if(is.null(ravemanager:::comment_store_maker()), "this shidashi has no comment_store()")
}

test_that("comment_folder() takes only a comment's folder", {
  skip_if_not_installed("jsonlite")
  root <- comment_root()
  folder <- make_test_comment(root)
  expect_identical(ravemanager:::comment_folder(folder), true_path(folder))
  expect_identical(ravemanager:::comment_session_id(folder), "session-261222-103441-EST-S6BX")
  expect_error(ravemanager:::comment_folder(dirname(folder)), "is not a comment's folder.", fixed = TRUE)
  expect_error(ravemanager:::comment_folder(file.path(root, "nope")), "is not a comment's folder.", fixed = TRUE)
  # named as a comment, without its record
  bare <- file.path(root, "session-261222-103441-EST-S6BX", "comment-261222T113332-aaaa")
  dir.create(bare)
  expect_error(ravemanager:::comment_folder(bare), "is not a comment's folder.", fixed = TRUE)
  writeLines("not json", file.path(bare, "meta.json"))
  expect_error(ravemanager:::comment_meta(ravemanager:::comment_folder(bare)),
               "The record of comment-261222T113332-aaaa (meta.json) cannot be read.", fixed = TRUE)
  expect_identical(ravemanager:::comment_session_id(file.path(root, "elsewhere", "comment-261222T113332-aaaa")), "")
})

test_that("rave comment without a subcommand it knows, or with an option it does not, is refused", {
  skip_if_not_installed("jsonlite")
  folder <- make_test_comment(comment_root())
  expect_identical(suppressMessages(run_comment())$status, 1L)
  expect_identical(suppressMessages(run_comment("erase", folder))$status, 1L)
  for (command in c("edit", "reply")) {
    run <- run_comment(command, folder)
    expect_identical(run$status, 1L)
    expect_match(run$err, sprintf("rave comment %s needs --input=<json file>.", command), fixed = TRUE)
    run <- run_comment(command, folder, "--input=/nowhere/x.json")
    expect_match(run$err, sprintf("rave comment %s: no input file at /nowhere/x.json", command), fixed = TRUE)
    run <- run_comment(command, folder, input_file(list()), "--force")
    expect_match(run$err, sprintf("rave: unknown option --force for comment %s.", command), fixed = TRUE)
  }
  bad <- tempfile("comment-input-", tmpdir = comment_home, fileext = ".json")
  writeLines("[1, 2]", bad)
  run <- run_comment("reply", folder, paste0("--input=", bad))
  expect_match(run$err, "is not a JSON object.", fixed = TRUE)
  run <- run_comment("edit", file.path(dirname(folder), "nope"), input_file(list(comment = "x")))
  expect_identical(run$status, 1L)
  expect_match(run$err, "is not a comment's folder.", fixed = TRUE)
})

# ---- edit --------------------------------------------------------------------

test_that("comment edit changes the text and the tags through shidashi's store, and keeps the rest", {
  skip_without_comment_store()
  root <- comment_root()
  folder <- make_test_comment(root, tags = c("hot", "check"))
  other <- make_test_comment(root, id = "comment-261222T103943-7fcn", tags = "baseline")
  tags_file <- file.path(dirname(folder), "tags.json")
  writeLines('{"tags": ["hot", "check", "baseline", "unused"]}', tags_file)
  before <- read_json(file.path(folder, "meta.json"))

  text <- "Line one with \"quotes\"\n--and a leading dash, <b>&amp;</b>"
  run <- run_comment("edit", folder, input_file(list(comment = text, tags = list("hot", "  New Tag  ", "HOT"))))
  expect_identical(run[c("status", "out", "err")], list(status = 0L, out = paste("Saved", basename(folder)), err = ""))
  after <- read_json(file.path(folder, "meta.json"))
  expect_identical(after$comment, text)
  expect_identical(unlist(after$tags), c("hot", "New Tag"))
  expect_false(identical(after$updated_at, before$updated_at))
  same <- setdiff(names(before), c("comment", "tags", "updated_at"))
  expect_identical(after[same], before[same])
  # context.md is shidashi's again, and the session's tags keep the others
  context <- readLines(file.path(folder, "context.md"))
  expect_true(any(grepl("Line one with", context, fixed = TRUE)))
  expect_setequal(unlist(read_json(tags_file)$tags), c("hot", "check", "baseline", "unused", "New Tag"))
  expect_identical(unlist(read_json(file.path(other, "meta.json"))$tags), "baseline")
  # the picture and the settings are untouched
  expect_identical(readBin(file.path(folder, "screenshot.png"), "raw", 100L), tiny_png())
  expect_true(file.exists(file.path(folder, "pipeline-settings.yaml")))

  # only the tags, with --json; an empty list takes them all away
  run <- run_comment("edit", folder, input_file(list(tags = list())), "--json")
  expect_identical(run$status, 0L)
  json <- asNamespace("jsonlite")$fromJSON(run$out, simplifyVector = FALSE)
  expect_identical(names(json), c("id", "comment", "tags", "updated_at"))
  expect_identical(json[c("id", "comment", "tags")], list(id = basename(folder), comment = text, tags = list()))
  expect_identical(read_json(file.path(folder, "meta.json"))$comment, text)
  # only the text
  run <- run_comment("edit", folder, input_file(list(comment = "short")))
  expect_identical(run$status, 0L)
  after <- read_json(file.path(folder, "meta.json"))
  expect_identical(after$comment, "short")
  expect_length(after$tags, 0L)

  run <- run_comment("edit", folder, input_file(list(text = "x")))
  expect_identical(run$status, 1L)
  expect_match(run$err, "rave comment edit: the input has neither `comment` nor `tags`.", fixed = TRUE)
  run <- run_comment("edit", folder, input_file(list(comment = NULL)))
  expect_identical(run$status, 1L)
  expect_match(run$err, "rave comment edit: `comment` cannot be null.", fixed = TRUE)
  run <- run_comment("edit", folder, input_file(list(tags = NULL)))
  expect_identical(run$status, 1L)
  expect_match(run$err, "rave comment edit: `tags` cannot be null.", fixed = TRUE)
})

test_that("comment edit says to update RAVE when its shidashi cannot change comments", {
  skip_if_not_installed("jsonlite")
  folder <- make_test_comment(comment_root())
  before <- readLines(file.path(folder, "meta.json"))
  testthat::local_mocked_bindings(comment_store_maker = function() NULL)
  run <- run_comment("edit", folder, input_file(list(comment = "x")))
  expect_identical(run$status, 1L)
  expect_match(run$err, paste(
    "This RAVE cannot change comments: its shidashi package is too old.",
    "Update RAVE (rave update), then try again."
  ), fixed = TRUE)
  expect_identical(readLines(file.path(folder, "meta.json")), before)
})

# ---- reply -------------------------------------------------------------------

test_that("comment reply adds replies in order, and lets only its author change one", {
  skip_if_not_installed("jsonlite")
  folder <- make_test_comment(comment_root())
  meta <- readLines(file.path(folder, "meta.json"))
  replies_file <- file.path(folder, "replies.json")

  run <- run_comment("reply", folder, input_file(list(author = "bob", text = "  agreed,\nch15 too  ")))
  expect_identical(run$status, 0L)
  expect_match(run$out, "^Saved reply-[0-9]{6}T[0-9]{6}-[a-z0-9]{4}$")
  first <- read_json(replies_file)$replies
  expect_length(first, 1L)
  expect_identical(names(first[[1]]), c("id", "author", "created_at", "updated_at", "text"))
  expect_identical(first[[1]][c("author", "text")], list(author = "bob", text = "agreed,\nch15 too"))
  expect_identical(first[[1]]$created_at, first[[1]]$updated_at)
  expect_false(is.na(ravemanager:::parse_iso_time(first[[1]]$created_at)))
  expect_match(first[[1]]$id, ravemanager:::reply_id_pattern)

  run <- run_comment("reply", folder, input_file(list(author = "carol", text = "\"why?\" --not sure")), "--json")
  second <- asNamespace("jsonlite")$fromJSON(run$out, simplifyVector = FALSE)
  expect_identical(second[c("author", "text")], list(author = "carol", text = "\"why?\" --not sure"))
  saved <- read_json(replies_file)$replies
  expect_identical(vapply(saved, function(reply) reply$author, ""), c("bob", "carol"))
  expect_identical(saved[[2]], second)
  expect_false(identical(saved[[1]]$id, saved[[2]]$id))

  # bob changes his own; carol cannot change it
  Sys.sleep(1.1)
  run <- run_comment("reply", folder, input_file(list(author = "bob", text = "agreed", id = saved[[1]]$id)))
  expect_identical(run[c("status", "out")], list(status = 0L, out = paste("Saved", saved[[1]]$id)))
  changed <- read_json(replies_file)$replies
  expect_identical(changed[[1]][c("id", "author", "created_at", "text")],
                   c(saved[[1]][c("id", "author", "created_at")], list(text = "agreed")))
  expect_false(identical(changed[[1]]$updated_at, saved[[1]]$updated_at))
  expect_identical(changed[[2]], saved[[2]])
  run <- run_comment("reply", folder, input_file(list(author = "carol", text = "mine now", id = saved[[1]]$id)))
  expect_identical(run$status, 1L)
  expect_match(run$err, "Only bob can change this reply.", fixed = TRUE)
  run <- run_comment("reply", folder, input_file(list(author = "bob", text = "x", id = "reply-000000T000000-zzzz")))
  expect_match(run$err, sprintf("rave comment reply: %s has no reply reply-000000T000000-zzzz.", basename(folder)),
               fixed = TRUE)
  run <- run_comment("reply", folder, input_file(list(author = "bob", text = " \n ")))
  expect_match(run$err, "The reply is empty: type some text first.", fixed = TRUE)
  run <- run_comment("reply", folder, input_file(list(text = "x")))
  expect_match(run$err, "rave comment reply: the input does not say who writes (`author`).", fixed = TRUE)
  expect_identical(read_json(replies_file)$replies, changed)

  # the comment's record is not touched, and no lock or temporary file stays
  expect_identical(readLines(file.path(folder, "meta.json")), meta)
  expect_false(any(grepl("lock|tmp", list.files(folder, all.files = TRUE))))
  expect_identical(ravemanager:::comment_replies(folder), changed)
})

test_that("comment_replies() keeps named fields when optional keys are absent in replies.json", {
  skip_if_not_installed("jsonlite")
  folder <- make_test_comment(comment_root())
  replies_file <- file.path(folder, "replies.json")
  writeLines('{"replies": [{"id": "reply-261222T140200-abcd", "author": "bob", "text": "one"}]}', replies_file)
  parsed <- ravemanager:::comment_replies(folder)
  expect_length(parsed, 1L)
  expect_identical(names(parsed[[1]]), c("id", "author", "created_at", "updated_at", "text"))
  expect_identical(parsed[[1]][c("created_at", "updated_at")], list(created_at = "", updated_at = ""))
  run <- run_comment("reply", folder, input_file(list(author = "carol", text = "two")))
  expect_identical(run$status, 0L)
  saved <- read_json(replies_file)$replies
  expect_identical(names(saved[[1]]), c("id", "author", "created_at", "updated_at", "text"))
})

test_that("replies that cannot be read are not written over", {
  skip_if_not_installed("jsonlite")
  folder <- make_test_comment(comment_root())
  writeLines("{ broken", file.path(folder, "replies.json"))
  expect_identical(ravemanager:::comment_replies(folder), list())
  run <- run_comment("reply", folder, input_file(list(author = "bob", text = "hello")))
  expect_identical(run$status, 1L)
  expect_match(run$err, sprintf("The replies of %s (replies.json) cannot be read.", basename(folder)), fixed = TRUE)
  expect_identical(readLines(file.path(folder, "replies.json")), "{ broken")
  expect_false(dir.exists(file.path(folder, "replies.json.lock")))
})

# ---- apply -------------------------------------------------------------------

# A pipeline as comment_apply_settings() uses one: records what it is given
fake_pipeline <- function(path, name = "power_explorer") {
  seen <- new.env(parent = emptyenv())
  seen$settings <- NULL
  list(
    seen = seen,
    open = function(dir) {
      seen$opened <- dir
      list(pipeline_path = path, pipeline_name = name, set_settings = function(..., .list = NULL) {
        seen$settings <- .list
      })
    }
  )
}

test_that("comment_apply_settings() loads the saved settings into the session's module, and nothing else", {
  skip_if_not_installed("jsonlite")
  skip_if_not_installed("ravepipeline")
  root <- comment_root()
  folder <- ravemanager:::comment_folder(make_test_comment(root))
  # the file wins over the record; placeholders of data/ files ("$extdata",
  # ravepipeline's "${EXTDATA-SETTINGS|...}") and unnamed values stay out
  writeLines(c("project_name: demo", "subject_code: DemoSubject", "loaded_electrodes: 13-16,24",
               "epoch_table: $extdata/epoch.csv", "localization_list: ${EXTDATA-SETTINGS|localization_list|json}"),
             file.path(folder, "pipeline-settings.yaml"))
  session <- file.path(root, "session one")
  module_dir <- file.path(session, "modules", "power_explorer")
  dir.create(module_dir, recursive = TRUE)

  fake <- fake_pipeline(module_dir)
  loaded <- ravemanager:::comment_apply_settings(folder, session, open = fake$open)
  expect_identical(loaded[c("id", "module")], list(id = basename(folder), module = "power_explorer"))
  # (ravepipeline reads the file in no fixed order)
  expect_setequal(loaded$settings, c("project_name", "subject_code", "loaded_electrodes"))
  expect_identical(fake$seen$opened, module_dir)
  expect_identical(fake$seen$settings[sort(names(fake$seen$settings))],
                   list(loaded_electrodes = "13-16,24", project_name = "demo", subject_code = "DemoSubject"))

  # ravepipeline gave another pipeline than the session's module: nothing is set
  fake <- fake_pipeline(file.path(root, "installed", "power_explorer"))
  expect_error(
    ravemanager:::comment_apply_settings(folder, session, open = fake$open),
    sprintf("The module power_explorer of the session at %s could not be opened as a pipeline.", session),
    fixed = TRUE
  )
  expect_null(fake$seen$settings)
  # a comment of another pipeline
  fake <- fake_pipeline(module_dir, name = "notch_filter")
  expect_error(ravemanager:::comment_apply_settings(folder, session, open = fake$open),
               sprintf("%s belongs to the pipeline power_explorer, not notch_filter.", basename(folder)), fixed = TRUE)
  expect_null(fake$seen$settings)
  # a session without the module
  expect_error(ravemanager:::comment_apply_settings(folder, file.path(root, "session two"), open = fake$open),
               "has no module power_explorer.", fixed = TRUE)

  # without the file, the record's copy (JSON scalar arrays simplify to atomic vectors)
  unlink(file.path(folder, "pipeline-settings.yaml"))
  meta <- read_json(file.path(folder, "meta.json"))
  meta$pipeline_settings <- list(project_name = "demo", subject_code = "DemoSubject", electrodes = list(1L, 2L, 3L))
  writeLines(as.character(asNamespace("jsonlite")$toJSON(meta, auto_unbox = TRUE, null = "null", pretty = TRUE)),
             file.path(folder, "meta.json"))
  fake <- fake_pipeline(module_dir)
  ravemanager:::comment_apply_settings(folder, session, open = fake$open)
  expect_identical(fake$seen$settings, list(project_name = "demo", subject_code = "DemoSubject", electrodes = 1:3))
  # no settings at all, and a module that cannot be a folder's name
  bare <- ravemanager:::comment_folder(make_test_comment(root, id = "comment-261222T103500-7qju", settings = NULL))
  expect_error(ravemanager:::comment_apply_settings(bare, session, open = fake$open),
               "comment-261222T103500-7qju has no saved pipeline settings, so there is nothing to load.", fixed = TRUE)
  odd <- ravemanager:::comment_folder(make_test_comment(root, id = "comment-261222T103500-odd1", module = "../x"))
  expect_error(ravemanager:::comment_apply_settings(odd, session, open = fake$open),
               "comment-261222T103500-odd1 does not say which module it was made in.", fixed = TRUE)
})

test_that("comment apply writes the settings file of a real pipeline folder, and refuses a folder that is none", {
  skip_on_cran()
  skip_if_not_installed("jsonlite")
  skip_if_not_installed("ravepipeline")
  root <- comment_root()
  module <- "rmcommenttest"
  folder <- make_test_comment(root, module = module,
                              settings = list(project_name = "demo", subject_code = "DemoSubject"))
  session <- file.path(root, "session-261223-090000-EST-AB12")
  module_dir <- file.path(session, "modules", module)
  dir.create(module_dir, recursive = TRUE)
  settings_file <- file.path(module_dir, "settings.yaml")
  writeLines(c("project_name: other", "subject_code: Other", "kept: 1"), settings_file)

  # not a pipeline yet (no common.R, no make-main.R): refused, nothing written
  run <- run_comment("apply", paste0("--session-path=", session), folder)
  expect_identical(run$status, 1L)
  expect_identical(readLines(settings_file), c("project_name: other", "subject_code: Other", "kept: 1"))

  writeLines(c(sprintf("target_name <- '%s'", module), "target_script <- 'make-main.R'",
               "target_directory <- '_targets'"), file.path(module_dir, "common.R"))
  file.create(file.path(module_dir, "make-main.R"))
  run <- run_comment("apply", paste0("--session-path=", session), folder)
  expect_identical(run$err, "")
  expect_identical(run$status, 0L)
  expect_identical(run$out, sprintf("Loaded 2 settings of %s into %s of %s", basename(folder), module,
                                    basename(session)))
  saved <- asNamespace("ravepipeline")$load_yaml(settings_file)
  expect_identical(saved$project_name, "demo")
  expect_identical(saved$subject_code, "DemoSubject")
  expect_identical(as.numeric(saved$kept), 1)

  run <- run_comment("apply", folder)
  expect_match(run$err, "rave comment apply needs --session-path=<the session's folder>.", fixed = TRUE)
  run <- run_comment("apply", "--session-path=/nowhere/session", folder)
  expect_match(run$err, "rave comment apply: no session folder at /nowhere/session", fixed = TRUE)
})

# ---- settings ------------------------------------------------------------------

test_that("comment_pipeline_settings() takes pipeline-settings.rds first, as it is", {
  skip_if_not_installed("jsonlite")
  skip_if_not_installed("ravepipeline")
  root <- comment_root()
  folder <- ravemanager:::comment_folder(make_test_comment(root, settings = NULL))
  expect_false(ravemanager:::comment_has_settings(folder))
  table <- data.frame(Electrode = 1:2, Label = c("A1", "A2"))
  saveRDS(structure(list(project_name = "demo", localization_list = table, 7),
                    pipeline_name = "power_explorer", pipeline_version = "1.0.0"),
          file.path(folder, "pipeline-settings.rds"))
  # the RDS alone counts, wins over the YAML, and keeps a data frame a data frame
  writeLines("project_name: other", file.path(folder, "pipeline-settings.yaml"))
  expect_true(ravemanager:::comment_has_settings(folder))
  expect_identical(ravemanager:::comment_pipeline_settings(folder),
                   list(project_name = "demo", localization_list = table))
  # an RDS that cannot be read is never replaced by the YAML
  writeLines("not an RDS file", file.path(folder, "pipeline-settings.rds"))
  expect_error(ravemanager:::comment_pipeline_settings(folder),
               sprintf("The settings of %s (pipeline-settings.rds) cannot be read.", basename(folder)), fixed = TRUE)
})

# A pipeline as comment_save_settings() uses one: gives `settings`
settings_pipeline <- function(path, settings, version = "0.0.7") {
  seen <- new.env(parent = emptyenv())
  seen$opened <- NULL
  list(
    seen = seen,
    open = function(dir) {
      seen$opened <- dir
      list(pipeline_path = path, pipeline_name = basename(path), description = list(Version = version),
           get_settings = function() settings)
    }
  )
}

test_that("comment_save_settings() saves what the pipeline gives, only for a module with a pipeline", {
  skip_if_not_installed("jsonlite")
  root <- comment_root()
  folder <- ravemanager:::comment_folder(make_test_comment(root))
  rds <- file.path(folder, "pipeline-settings.rds")
  session <- file.path(root, "session one")
  module_dir <- file.path(session, "modules", "power_explorer")
  dir.create(module_dir, recursive = TRUE)
  settings <- list(project_name = "demo", localization_list = list(list(Electrode = 1L, Label = "A1")))
  fake <- settings_pipeline(module_dir, settings)
  none <- list(id = basename(folder), module = "power_explorer", pipeline = NA_character_, version = NA_character_)

  # no make files, then make-main.R alone (as epoch_generator): no pipeline, nothing opened or saved
  expect_identical(ravemanager:::comment_save_settings(folder, session, open = fake$open), none)
  file.create(file.path(module_dir, "make-main.R"))
  expect_identical(ravemanager:::comment_save_settings(folder, session, open = fake$open), none)
  expect_null(fake$seen$opened)
  expect_false(file.exists(rds))

  # make-<pipeline name>.R too: get_settings() as it is, with the name and the version
  file.create(file.path(module_dir, "make-power_explorer.R"))
  saved <- ravemanager:::comment_save_settings(folder, session, open = fake$open)
  expect_identical(saved, list(id = basename(folder), module = "power_explorer", pipeline = "power_explorer",
                               version = "0.0.7"))
  expect_identical(fake$seen$opened, module_dir)
  expect_identical(readRDS(rds), structure(settings, pipeline_name = "power_explorer", pipeline_version = "0.0.7"))
  expect_identical(list.files(folder, pattern = "^[.]pipeline-settings-", all.files = TRUE), character())
  # the comment's own YAML stays as the module copied it
  expect_identical(readLines(file.path(folder, "pipeline-settings.yaml")),
                   c("project_name: demo", "subject_code: DemoSubject"))

  # the pipeline name is the record's, not the module's id
  other <- ravemanager:::comment_folder(make_test_comment(
    root, id = "comment-261222T113332-oth1", meta = list(pipeline_name = "other_pipeline")))
  expect_identical(ravemanager:::comment_save_settings(other, session, open = fake$open)$pipeline, NA_character_)
  file.create(file.path(module_dir, "make-other_pipeline.R"))
  expect_identical(ravemanager:::comment_save_settings(other, session, open = fake$open)$pipeline, "other_pipeline")

  # a comment without a settings file gets the module's; no version in DESCRIPTION
  bare <- ravemanager:::comment_folder(make_test_comment(root, id = "comment-261222T113332-bar1", settings = NULL))
  writeLines("project_name: demo", file.path(module_dir, "settings.yaml"))
  fake <- settings_pipeline(module_dir, settings, version = NULL)
  saved <- ravemanager:::comment_save_settings(bare, session, open = fake$open)
  expect_identical(saved$version, NA_character_)
  expect_identical(attr(readRDS(file.path(bare, "pipeline-settings.rds")), "pipeline_version"), NA_character_)
  expect_identical(readLines(file.path(bare, "pipeline-settings.yaml")), "project_name: demo")

  # ravepipeline gave another folder's pipeline; a session without the module
  unlink(rds)
  fake <- settings_pipeline(file.path(root, "installed", "power_explorer"), settings)
  expect_error(ravemanager:::comment_save_settings(folder, session, open = fake$open),
               "could not be opened as a pipeline.", fixed = TRUE)
  expect_false(file.exists(rds))
  expect_error(ravemanager:::comment_save_settings(folder, file.path(root, "session two"), open = fake$open),
               "has no module power_explorer.", fixed = TRUE)
})

# A pipeline folder ravepipeline opens: <session>/modules/<module>, its
# settings.yaml with a placeholder for the list it keeps in data/
make_test_pipeline <- function(session, module, electrodes, pipeline = TRUE) {
  module_dir <- file.path(session, "modules", module)
  dir.create(file.path(module_dir, "data"), recursive = TRUE)
  writeLines(c(sprintf("target_name <- '%s'", module), "target_script <- 'make-main.R'",
               "target_directory <- '_targets'"), file.path(module_dir, "common.R"))
  file.create(file.path(module_dir, "make-main.R"))
  if (pipeline) {
    file.create(file.path(module_dir, sprintf("make-%s.R", module)))
  }
  writeLines(c(paste("Package:", module), "Type: rave-pipeline", "Title: A test pipeline", "Version: 0.0.7"),
             file.path(module_dir, "DESCRIPTION"))
  writeLines(c("project_name: demo", "localization_list: ${EXTDATA-SETTINGS|localization_list|json}"),
             file.path(module_dir, "settings.yaml"))
  list_json <- asNamespace("jsonlite")$toJSON(
    data.frame(Electrode = electrodes, Label = paste0("A", electrodes)), dataframe = "rows")
  writeLines(as.character(list_json), file.path(module_dir, "data", "localization_list.json"))
  module_dir
}

test_that("comment settings saves a real pipeline's data/ values, and apply loads them, not the placeholder", {
  skip_on_cran()
  skip_if_not_installed("jsonlite")
  skip_if_not_installed("ravepipeline")
  root <- comment_root()
  module <- "rmcommenttest"
  folder <- make_test_comment(root, module = module, settings = list(project_name = "demo"))
  session <- file.path(root, "session-261223-090000-EST-AB12")
  make_test_pipeline(session, module, electrodes = 1:2)

  run <- run_comment("settings", paste0("--session-path=", session), folder, "--json")
  expect_identical(run$err, "")
  expect_identical(run$status, 0L)
  answer <- asNamespace("jsonlite")$fromJSON(paste(run$out, collapse = "\n"), simplifyVector = FALSE)
  expect_identical(answer$comments[[1]][c("folder", "module", "pipeline", "version")],
                   list(folder = folder, module = module, pipeline = module, version = "0.0.7"))
  expect_null(answer$comments[[1]]$error)
  saved <- readRDS(file.path(folder, "pipeline-settings.rds"))
  expect_identical(saved$project_name, "demo")
  # the list itself, read from data/localization_list.json, where settings.yaml has a placeholder
  expect_s3_class(saved$localization_list, "data.frame")
  expect_identical(saved$localization_list$Label, c("A1", "A2"))

  # a new session's module: its data/ file gets the comment's list, never the placeholder text
  other <- file.path(root, "session-261223-100000-EST-CD34")
  other_dir <- make_test_pipeline(other, module, electrodes = 9L)
  run <- run_comment("apply", paste0("--session-path=", other), folder)
  expect_identical(run$err, "")
  expect_identical(run$status, 0L)
  # (read as the module reads it: ravepipeline writes its own JSON form of the table)
  written <- asNamespace("ravepipeline")$pipeline_from_path(other_dir)$get_settings()
  expect_identical(written$localization_list$Label, c("A1", "A2"))
  expect_true(any(grepl("${EXTDATA-SETTINGS|localization_list|json}",
                        readLines(file.path(other_dir, "settings.yaml")), fixed = TRUE)))

  # a module without a pipeline gets no RDS; a folder that is no comment fails alone, status 1
  plain <- make_test_comment(root, id = "comment-261223T090100-pl1n", module = "rmnopipe",
                             settings = list(project_name = "demo"))
  make_test_pipeline(session, "rmnopipe", electrodes = 1L, pipeline = FALSE)
  run <- run_comment("settings", paste0("--session-path=", session), plain, file.path(root, "nothing"))
  expect_identical(run$status, 1L)
  expect_identical(run$out, c(
    sprintf("comment-261223T090100-pl1n: its module rmnopipe has no pipeline, so there are no settings to save"),
    sprintf("nothing: %s is not a comment's folder.", file.path(root, "nothing"))
  ))
  expect_false(file.exists(file.path(plain, "pipeline-settings.rds")))

  run <- run_comment("settings", folder)
  expect_match(run$err, "rave comment settings needs --session-path=<the session's folder>.", fixed = TRUE)
})

# ---- report ------------------------------------------------------------------

test_that("the Markdown of a report escapes what people typed and shows every part of a comment", {
  skip_if_not_installed("jsonlite")
  expect_identical(ravemanager:::comment_md_text("a *b* <c> [d](e) #1 | x_y `z` $1 \\ ~"),
                   "a \\*b\\* \\<c\\> \\[d\\]\\(e\\) \\#1 \\| x\\_y \\`z\\` \\$1 \\\\ \\~")
  expect_identical(ravemanager:::comment_md_text("  two\n lines\t"), "two lines")
  expect_identical(ravemanager:::comment_md_quote("one\ntwo\n\n# three"),
                   c("> one\\", "> two", "> ", "> \\# three"))
  expect_identical(ravemanager:::comment_md_quote(""), character())
  expect_identical(ravemanager:::comment_time_text("2026-12-22T11:33:32-05:00"), "2026-12-22 11:33:32 (-05:00)")
  expect_identical(ravemanager:::comment_time_text("2026-12-22T11:33:32Z"), "2026-12-22 11:33:32 (UTC)")
  expect_identical(ravemanager:::comment_time_text("yesterday"), "yesterday")
  expect_identical(ravemanager:::comment_value_text(list("13-16", "24")), "13-16, 24")
  expect_identical(ravemanager:::comment_value_text(NULL), "")
  expect_identical(ravemanager:::comment_value_text(list(a = 1, b = list("x"))), "{\"a\":1,\"b\":[\"x\"]}")
  expect_identical(nchar(ravemanager:::comment_value_text(strrep("x", 400))), 300L)

  root <- comment_root()
  folder <- ravemanager:::comment_folder(make_test_comment(
    root, text = "Hot <script>alert(1)</script>\n**not bold**", tags = c("hot", "a|b")
  ))
  run_comment("reply", folder, input_file(list(author = "bob", text = "agreed, see [this](http://x)")))
  output <- file.path(root, "report out")
  dir.create(output)
  lines <- ravemanager:::comment_report_section(folder, 3L, output)
  expect_identical(lines[[1]], "# 3\\. Power Explorer \\- DemoSubject")
  expect_true("**alice**, 2026\\-12\\-22 11\\:33\\:32 \\(\\-05\\:00\\)" %in% lines)
  expect_true("- Tags: hot\\, a\\|b" %in% lines)
  expect_true("- Project: demo" %in% lines)
  expect_true("- Session: session\\-261222\\-103441\\-EST\\-S6BX" %in% lines)
  expect_true("- Area: Brain Viewers" %in% lines)
  expect_true("> Hot \\<script\\>alert\\(1\\)\\<\\/script\\>\\" %in% lines)
  expect_true("> \\*\\*not bold\\*\\*" %in% lines)
  expect_true("## Replies" %in% lines)
  expect_true("> agreed\\, see \\[this\\]\\(http\\:\\/\\/x\\)" %in% lines)
  # the pictures are copied under the report's own names
  files <- file.path("report_images", paste0("003-", basename(folder)))
  expect_true(sprintf("![Screenshot](%s/screenshot.png)", files) %in% lines)
  expect_true(sprintf("![Figure 1](%s/figure-01.png)", files) %in% lines)
  expect_setequal(list.files(file.path(output, files)), c("screenshot.png", "figure-01.png"))
  # the table: its first 20 rows, cells escaped
  expect_true("| Electrode | Label |" %in% lines)
  expect_true("| 20 | ch\\|20 |" %in% lines)
  expect_false("| 21 | ch\\|21 |" %in% lines)
  expect_true("The first 20 of 25 rows." %in% lines)
  # inputs (a label, else the id), outputs, and the settings file as it is
  expect_true("| Active tab of the \\'Brain Viewers\\' card | Results Viewer |" %in% lines)
  expect_true("| electrode\\_text | 13\\-16\\, 24 |" %in% lines)
  # an output's state is shidashi's: ready, recalculating or error, never
  # where the output sat (its `relation`)
  expect_true("| threeBrain\\:\\:renderBrain\\(\\{ \\<b\\>x\\<\\/b\\> \\}\\) | ready |" %in% lines)
  expect_true("| over\\_time | error |" %in% lines)
  expect_identical(ravemanager:::comment_output_state(list(relation = "contains")), "ready")
  expect_identical(ravemanager:::comment_output_state(list(recalculating = TRUE)), "recalculating")
  expect_identical(ravemanager:::comment_output_state(list(recalculating = TRUE, has_error = TRUE)), "error")
  expect_identical(ravemanager:::comment_output_state(list(has_error = "yes")), "ready")
  at <- which(lines == "## Pipeline settings")
  expect_identical(lines[at + 2:5], c("~~~~yaml", "project_name: demo", "subject_code: DemoSubject", "~~~~"))

  # a file the record lists outside the comment's folder, a link to a file or a
  # folder outside it, or an SVG is not copied (Windows' accounts can only make
  # links to folders)
  odd <- ravemanager:::comment_folder(make_test_comment(
    root, id = "comment-261222T103500-odd2", settings = NULL, author = "",
    meta = list(files = list(
      screenshot = "../../secret.png",
      figures = list("/etc/hosts", file.path(root, "secret.png"), "figures/gone.png", "figures/link.png",
                     "figures/linked/secret.png", "figures/script.svg")
    ))
  ))
  writeBin(tiny_png(), file.path(root, "secret.png"))
  if (!test_on_windows()) {
    file.symlink(file.path(root, "secret.png"), file.path(odd, "figures", "link.png"))
  }
  ravemanager:::link_folder(root, file.path(odd, "figures", "linked"))
  expect_true(file.exists(file.path(odd, "figures", "linked", "secret.png")))
  writeLines("<svg><script>alert(1)</script></svg>", file.path(odd, "figures", "script.svg"))
  lines <- ravemanager:::comment_report_section(odd, 1L, output)
  expect_false(any(grepl("![", lines, fixed = TRUE)))
  expect_false(dir.exists(file.path(output, "report_images", paste0("001-", basename(odd)))))
  expect_false("## Pipeline settings" %in% lines)
  expect_identical(lines[[1]], "# 1\\. Power Explorer")
  expect_true(any(startsWith(lines, "**unknown**, ")))

  # subject comes from state_content (not group "*" or NO_STATE_KEY), and
  # meta$pipeline_settings is shown as JSON when pipeline-settings.yaml is absent
  state_only <- ravemanager:::comment_folder(make_test_comment(
    root, id = "comment-261222T103500-st01", settings = NULL,
    meta = list(state_content = "Sub01")
  ))
  expect_identical(ravemanager:::comment_report_section(state_only, 1L, output)[[1]],
                   "# 1\\. Power Explorer \\- Sub01")
  group_comment <- ravemanager:::comment_folder(make_test_comment(
    root, id = "comment-261222T103500-gr01",
    meta = list(digest = "*", state_content = NULL)
  ))
  unlink(file.path(group_comment, "pipeline-settings.yaml"))
  group_lines <- ravemanager:::comment_report_section(group_comment, 1L, output)
  expect_identical(group_lines[[1]], "# 1\\. Power Explorer")
  expect_true("~~~~json" %in% group_lines)
})

test_that("comment report writes the Markdown, the pictures and one HTML file", {
  skip_on_cran()
  skip_if_not_installed("jsonlite")
  skip_if_not_installed("rmarkdown")
  skip_if_not(asNamespace("rmarkdown")$pandoc_available(), "pandoc is not here")
  root <- comment_root()
  one <- make_test_comment(root, text = "Hot <script>alert(1)</script>")
  two <- make_test_comment(root, id = "comment-261222T103500-7qju", module = "project_overview",
                           text = "test", settings = NULL,
                           meta = list(context = list(module_label = "Project Overview")))
  output <- file.path(root, "report out")
  run <- run_comment("report", paste0("--output=", output),
                     input_file(list(title = "My \"report\" <i>x</i>", by = "alice", comments = list(one, two))),
                     "--json")
  expect_identical(run$err, "")
  expect_identical(run$status, 0L)
  json <- asNamespace("jsonlite")$fromJSON(run$out, simplifyVector = FALSE)
  expect_identical(json, list(html = file.path(true_path(output), "report.html"),
                              markdown = file.path(true_path(output), "report.md"), comments = 2L))
  markdown <- readLines(json$markdown)
  expect_identical(markdown[[1]], "---")
  expect_identical(markdown[[2]], "title: \"My \\\\\\\"report\\\\\\\" \\\\<i\\\\>x\\\\<\\\\/i\\\\>\"")
  expect_match(markdown[[3]], "^subtitle: \"2 comments\\\\\\\\, .* made by alice\"$")
  expect_true("# 1\\. Power Explorer \\- DemoSubject" %in% markdown)
  expect_true("# 2\\. Project Overview" %in% markdown)
  # the pictures the Markdown names are still there once the HTML is made
  # (rmarkdown removes a folder named <output name>_files when it is done,
  # so theirs is report_images)
  pictures <- regmatches(markdown, regexpr("report_images/[^)]+\\.png", markdown))
  expect_true(length(pictures) >= 2L)
  expect_true(all(file.exists(file.path(output, pictures))))
  html <- paste(readLines(json$html, warn = FALSE), collapse = "\n")
  # one file: the pictures are inside it, and nothing a browser would fetch
  expect_true(grepl("data:image/png;base64,", html, fixed = TRUE))
  expect_false(grepl("report_images/", html, fixed = TRUE))
  expect_false(grepl("mathjax", html, ignore.case = TRUE))
  # what people typed is text, never markup
  expect_false(grepl("<script>alert(1)</script>", html, fixed = TRUE))
  expect_true(grepl("&lt;script&gt;alert(1)&lt;/script&gt;", html, fixed = TRUE))
  expect_true(grepl("My &quot;report&quot; &lt;i&gt;x&lt;/i&gt;|My \"report\" &lt;i&gt;x&lt;/i&gt;", html))
  expect_true(grepl("Project Overview", html, fixed = TRUE))

  # the plain output is the HTML file's path, and stale report_images are cleared
  run <- run_comment("report", paste0("--output=", output), input_file(list(comments = list(two))))
  expect_identical(run[c("status", "out")], list(status = 0L, out = json$html))
  expect_false(any(grepl("Power Explorer", readLines(json$markdown), fixed = TRUE)))
  expect_false(dir.exists(file.path(output, "report_images", paste0("001-", basename(one)))))

  run <- run_comment("report", input_file(list(comments = list(one))))
  expect_match(run$err, "rave comment report needs --output=<folder>.", fixed = TRUE)
  run <- run_comment("report", paste0("--output=", output), input_file(list(comments = list())))
  expect_match(run$err, "rave comment report: the input names no comments.", fixed = TRUE)
  run <- run_comment("report", paste0("--output=", output), input_file(list(comments = list(dirname(one)))))
  expect_match(run$err, "is not a comment's folder.", fixed = TRUE)
})
