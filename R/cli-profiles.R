# Profiles as `rave` lists, edits and checks them. Base R only;
# everything is internal.

# The profile fields a person may change: the data folders and the template
# brain, and, in the account's own profiles, the library, pandoc and the conda
# environment of RAVE's Python (the caller decides which a profile shows). The other fields, the runtime folder and
# conda among them, are shown and not changed.
profile_editable_fields <- c(
  "paths/data", "paths/raw", "paths/bids", "threeBrain/template_subject",
  "paths/library", "paths/pandoc", "paths/conda_env"
)

# The folder of the application's profiles: the folder of the installer's
# profile (`<root>/profiles`, /Applications/rave/profiles), "" when
# `installer` names no file
application_profile_dir <- function(installer = Sys.getenv("RAVE_PKG_PROFILE")) {
  if (length(installer) == 1 && !is.na(installer) && nzchar(installer) &&
      file.exists(installer) && !dir.exists(installer)) {
    dirname(installer)
  } else {
    ""
  }
}

# Whether `path` is a DCF file that reads as a RAVE profile: one record whose
# fields are all named <section>/<key>. additions.dcf, next to the installer's
# profile, is not one.
is_profile_file <- function(path) {
  length(path) == 1 && !is.na(path) && file.exists(path) && !dir.exists(path) &&
    is_dcf_profile(path) &&
    tryCatch({
      suppressWarnings(read_profile(path))
      TRUE
    }, error = function(e) FALSE)
}

# The profiles to choose from, as a data.frame of name, path, kind, writable
# and label. Kind "application": the installer's profile, named "default"
# (when `installer` names a file), then the other profiles an administrator
# put in `application_dir` (/Applications/rave/profiles); kind "user": the
# account's own, in `personal_dir`. A profile there is a `*.dcf` file that
# reads as one (is_profile_file()), named by its file name; each kind is
# sorted by file name. The label is what a person sees: "<name>
# (Application)" or "<name> (User)", as the old launcher's menus showed it.
list_profiles <- function(installer = Sys.getenv("RAVE_PKG_PROFILE"),
                          personal_dir = rave_paths()$profiles,
                          application_dir = application_profile_dir(installer)) {
  name <- character()
  path <- character()
  kind <- character()
  has_installer <- nzchar(application_profile_dir(installer))
  if (has_installer) {
    name <- "default"
    path <- installer
    kind <- "application"
  }
  found <- function(dir) {
    if (length(dir) != 1 || is.na(dir) || !nzchar(dir) || !dir.exists(dir)) {
      return(character())
    }
    files <- sort(list.files(dir, pattern = "\\.dcf$", ignore.case = TRUE, full.names = TRUE))
    files[vapply(files, is_profile_file, NA)]
  }
  application <- found(application_dir)
  if (has_installer) {
    same <- normalizePath(application, mustWork = FALSE) == normalizePath(installer, mustWork = FALSE)
    application <- application[!same]
  }
  user <- found(personal_dir)
  name <- c(name, tools::file_path_sans_ext(basename(c(application, user))))
  path <- c(path, application, user)
  kind <- c(kind, rep("application", length(application)), rep("user", length(user)))
  where <- c(application = "Application", user = "User")
  data.frame(
    name = as.character(name), path = as.character(path), kind = as.character(kind),
    writable = unname(file.access(path, 2L) == 0L),
    label = sprintf("%s (%s)", name, unname(where[kind])),
    stringsAsFactors = FALSE
  )
}

# The label of the profile file `path` among `profiles` (list_profiles()),
# the same file under any spelling (a link, `./`), or, for a file not
# listed, "<its file name without .dcf> (not listed)"
profile_label <- function(path, profiles = list_profiles()) {
  same <- normalizePath(profiles$path, mustWork = FALSE) == normalizePath(path, mustWork = FALSE)
  if (any(same)) {
    return(profiles$label[which(same)[[1]]])
  }
  sprintf("%s (not listed)", sub("[.]dcf$", "", basename(path), ignore.case = TRUE))
}

# Copies the profile `source` to `target` with some fields changed. `fields`
# is a named character vector or list; only `profile_editable_fields` may be
# in it. Every other field of `source` is kept as it is (its comment lines
# are not). A `target` other than `source` is a profile of the account's own
# and its file name must match `^[A-Za-z0-9][A-Za-z0-9._-]*\.dcf$`. Written
# atomically.
save_profile_fields <- function(source, fields, target = source) {
  fields <- unlist(fields)
  if (length(fields) && (is.null(names(fields)) || anyNA(names(fields)))) {
    stop("`fields` must be named", call. = FALSE)
  }
  other <- setdiff(names(fields), profile_editable_fields)
  if (length(other)) {
    stop(sprintf(
      "Cannot change %s: only %s can be edited",
      paste(other, collapse = ", "), paste(profile_editable_fields, collapse = ", ")
    ), call. = FALSE)
  }
  if (!identical(normalizePath(target, mustWork = FALSE), normalizePath(source, mustWork = FALSE)) &&
      !grepl("^[A-Za-z0-9][A-Za-z0-9._-]*\\.dcf$", basename(target))) {
    stop(sprintf(
      "`%s` is not a valid profile file name: use letters, digits, `.`, `_` and `-`, ending in .dcf",
      basename(target)
    ), call. = FALSE)
  }
  current <- read_dcf_record(source)
  current[names(fields)] <- as.character(fields)
  write_state_dcf(target, current)
}

# Whether a folder exists and can be written to, or does not exist but can
# be made (the closest folder that exists can be written to). Nothing is made.
folder_usable <- function(path) {
  while (!dir.exists(path)) {
    parent <- dirname(path)
    if (identical(parent, path)) {
      return(FALSE)
    }
    path <- parent
  }
  file.access(path, 3L) == 0L
}

# The names of the template brains installed with RAVE: the folders in
# `<share_root>/UserPreferences/shared/data/R/threeBrain`
installed_template_subjects <- function(profile_path) {
  config <- expand_profile_paths(read_profile(profile_path), user = profile_user())
  share_root <- config$paths$share_root
  if (!is.character(share_root) || length(share_root) != 1 || !nzchar(share_root)) {
    return(character())
  }
  folder <- file.path(share_root, "UserPreferences", "shared", "data", "R", "threeBrain")
  subjects <- list.files(folder)
  sort(subjects[dir.exists(file.path(folder, subjects))])
}

# The problems that would stop a session with this profile, as a character
# vector (empty when there are none): the profile's own problems, a data, raw,
# bids or runtime folder that is missing and cannot be made or exists and
# cannot be written to, and a template subject that is not installed
validate_profile_file <- function(path, user = profile_user()) {
  config <- tryCatch(
    expand_profile_paths(read_profile(path), user = user),
    error = function(e) e
  )
  if (inherits(config, "error")) {
    return(conditionMessage(config))
  }
  problems <- profile_problems(config)
  paths <- config$paths
  if (!is.list(paths)) {
    paths <- list()
  }
  for (key in c("data", "raw", "bids", "runtime_root")) {
    folder <- paths[[key]]
    if (!is.character(folder) || length(folder) != 1 || is.na(folder) || !nzchar(folder)) {
      next
    }
    field <- paste0("paths/", key)
    if (dir.exists(folder)) {
      if (file.access(folder, 3L) != 0L) {
        problems <- c(problems, sprintf("%s %s cannot be written to", field, folder))
      }
    } else if (!folder_usable(folder)) {
      problems <- c(problems, sprintf("%s %s does not exist and cannot be created", field, folder))
    }
  }
  subject <- config$threeBrain$template_subject
  if (is.character(subject) && length(subject) == 1 && !is.na(subject) && nzchar(subject) &&
      !(subject %in% installed_template_subjects(path))) {
    problems <- c(problems, sprintf(
      "threeBrain/template_subject %s is not an installed template brain", subject
    ))
  }
  problems
}

# ---- `rave profile` ----------------------------------------------------------

# The fields a profile of `kind` may change: "application" profiles (an
# administrator's, kept by hand) the data folders and the template brain; the
# account's own ("user") and an imported one ("import", or any other kind) all
# seven of profile_editable_fields
profile_editable <- function(kind) {
  if (identical(kind, "application")) {
    profile_editable_fields[1:4]
  } else {
    profile_editable_fields
  }
}

# What each field of a profile is (write_installer_profile() writes them all)
profile_field_descriptions <- c(
  "paths/data" = "Path to processing folder",
  "paths/raw" = "Path to raw input folder",
  "paths/bids" = "Path to BIDS root",
  "threeBrain/template_subject" = "Default template brain",
  "paths/library" = "Path to R library",
  "paths/pandoc" = "Path to pandoc",
  "paths/conda_env" = "Path to RAVE's conda environment",
  "paths/conda" = "Path to conda",
  "paths/runtime_root" = "Path to runtime folder (sessions and cache)",
  "paths/share_root" = "Path to shared root",
  "paths/bin" = "Path to RAVE's programs",
  "conda/env_prefix" = "Prefix of RAVE's Python environment",
  "threeBrain/ensure_templates" = "Template brains RAVE expects",
  "build/root" = "Path to RAVE build"
)

# One row of `profiles` (list_profiles()) as a list of name, path, kind,
# writable and label. `what` is a profile's name, or a profile file: a name
# is tried first; a file that is not listed has kind "other". Stops when
# nothing fits, or when a name is shared by two profiles (the application's
# and the account's own).
find_profile <- function(what, profiles = list_profiles()) {
  row <- function(i) as.list(profiles[i, , drop = FALSE])
  hit <- which(profiles$name == what)
  if (length(hit) > 1L) {
    stop(sprintf(
      "rave profile: %s names two profiles, %s and %s. Give the file instead.",
      what, profiles$path[[hit[[1]]]], profiles$path[[hit[[2]]]]
    ), call. = FALSE)
  }
  if (length(hit)) {
    return(row(hit))
  }
  is_file <- file.exists(what) && !dir.exists(what)
  if (!is_file) {
    if (grepl("/", what, fixed = TRUE) || grepl("[.]dcf$", what, ignore.case = TRUE)) {
      stop(sprintf("rave profile: no profile file at %s", what), call. = FALSE)
    }
    stop(sprintf("rave profile: no profile named %s", what), call. = FALSE)
  }
  same <- which(normalizePath(profiles$path, mustWork = FALSE) == normalizePath(what, mustWork = FALSE))
  if (length(same)) {
    return(row(same[[1]]))
  }
  if (!is_profile_file(what)) {
    stop(sprintf("rave profile: %s is not a RAVE profile", what), call. = FALSE)
  }
  list(
    name = tools::file_path_sans_ext(basename(what)), path = what, kind = "other",
    writable = file.access(what, 2L) == 0L, label = profile_label(what, profiles)
  )
}

# The `<field>=<value>` words as a named character vector (split at the first
# "="); a field outside `editable` stops the command
parse_field_values <- function(words, editable) {
  values <- character()
  for (word in words) {
    if (!grepl("^[^=]+=", word)) {
      stop(sprintf("rave profile: `%s` is not <field>=<value>.", word), call. = FALSE)
    }
    field <- sub("=.*$", "", word)
    if (!field %in% editable) {
      stop(sprintf(
        "%s cannot be changed in this profile. These can: %s.", field, paste(editable, collapse = ", ")
      ), call. = FALSE)
    }
    values[[field]] <- sub("^[^=]*=", "", word)
  }
  values
}

# A name as typed: trimmed, without a ".dcf" at its end
profile_name <- function(x) {
  x <- if (is.character(x) && length(x) == 1 && !is.na(x)) trimws(x) else ""
  sub("[.]dcf$", "", x, ignore.case = TRUE)
}

# The name a file's name suggests: its name without ".dcf", with what a
# profile's name cannot have made "-", starting with a letter or a digit;
# "" when nothing is left
profile_name_from_file <- function(file) {
  name <- profile_name(basename(file))
  name <- gsub("[^A-Za-z0-9._-]+", "-", name)
  sub("^[^A-Za-z0-9]+", "", name)
}

# Why `name` cannot be the name of a new profile, or NULL when it can: it is
# empty, is not a file name (letters, digits, '.', '_' and '-', starting with
# a letter or a digit), or is taken: by a profile of `profiles`, of either
# kind, or by a file in `personal_dir`. Case does not count, as in macOS file
# names. An existing profile is changed by choosing it, never by importing
# another under its name.
profile_name_problem <- function(name, profiles = list_profiles(), personal_dir = rave_paths()$profiles) {
  if (!nzchar(name)) {
    return("Type a name for the profile.")
  }
  if (!grepl("^[A-Za-z0-9][A-Za-z0-9._-]*$", name)) {
    return(sprintf("%s: use letters, digits, '.', '_' or '-', starting with a letter or a digit.", name))
  }
  taken <- tolower(profiles$name) == tolower(name)
  if (any(taken)) {
    return(sprintf("%s exists already. Choose another name.", profiles$label[taken][[1]]))
  }
  file <- file.path(personal_dir, paste0(name, ".dcf"))
  if (file.exists(file)) {
    return(sprintf("%s exists already. Choose another name.", file))
  }
  NULL
}

# Where a change to the profile `entry` (find_profile()) is saved:
# list(path =, copy =), with `copy` TRUE for the account's own copy of an
# application profile, or list(problem =) when it cannot be. A profile of the
# account's own is saved in place, when this account can write it; an
# application profile is copied into `personal_dir` under its own name
# ("default" for the installer's) or, with `as`, under that name, unless the
# account has a profile of the name already; a file that is not listed is not
# saved at all (import it instead).
profile_save_target <- function(entry, profiles = list_profiles(), personal_dir = rave_paths()$profiles,
                                as = "") {
  if (identical(entry$kind, "user")) {
    if (!isTRUE(entry$writable)) {
      return(list(problem = "This account cannot write this profile."))
    }
    return(list(path = entry$path, copy = FALSE))
  }
  if (!identical(entry$kind, "application")) {
    return(list(problem = sprintf("%s is not a listed profile: import it instead.", entry$path)))
  }
  if (nzchar(as)) {
    problem <- profile_name_problem(profile_name(as), profiles, personal_dir)
    if (!is.null(problem)) {
      return(list(problem = problem))
    }
    return(list(path = file.path(personal_dir, paste0(profile_name(as), ".dcf")), copy = TRUE))
  }
  if (!grepl("^[A-Za-z0-9][A-Za-z0-9._-]*$", entry$name)) {
    return(list(problem = sprintf("%s cannot be copied under its name: import it instead.", entry$label)))
  }
  target <- file.path(personal_dir, paste0(entry$name, ".dcf"))
  if (file.exists(target)) {
    return(list(problem = sprintf("%s (User) exists: choose it to make changes.", entry$name)))
  }
  list(path = target, copy = TRUE)
}

# The problems validate_profile_file() finds in the profile at `path` with
# `edits` applied, in a temporary copy: nothing is saved
profile_check_edits <- function(path, edits = character(), user = profile_user()) {
  if (!length(edits)) {
    return(validate_profile_file(path, user))
  }
  temp <- tempfile("rave-profile-check-", fileext = ".dcf")
  on.exit(unlink(temp), add = TRUE)
  save_profile_fields(path, edits, temp)
  validate_profile_file(temp, user)
}

# `rave profile <subcommand> ...`: cli_profile_<subcommand>()
cli_topic_profile <- function(words, options, ctx) {
  cli_subcommand("cli_profile_", words, options, ctx)
}

cli_profile_entries <- function(ctx) {
  list_profiles(personal_dir = ctx$paths$profiles)
}

cli_profile_json <- function(entry) {
  list(
    name = entry$name, kind = entry$kind, label = entry$label, path = entry$path,
    writable = isTRUE(entry$writable)
  )
}

# `rave profile list [--json]`: NAME KIND WRITABLE PATH; with --json an array
# of {name, kind, label, path, writable}
cli_profile_list <- function(words, options, ctx) {
  cli_allow(options, "json", "profile list")
  if (length(words)) {
    return(cli_usage(ctx))
  }
  profiles <- cli_profile_entries(ctx)
  if (ctx$json) {
    cli_out(cli_json(lapply(seq_len(nrow(profiles)), function(i) {
      cli_profile_json(as.list(profiles[i, , drop = FALSE]))
    })))
    return(0L)
  }
  rows <- lapply(seq_len(nrow(profiles)), function(i) {
    c(profiles$name[[i]], profiles$kind[[i]], if (profiles$writable[[i]]) "yes" else "no", profiles$path[[i]])
  })
  cli_out(cli_table(rows, c("NAME", "KIND", "WRITABLE", "PATH")))
  0L
}

# `rave profile show <profile> [--json]`: the label, the path, each field as
# `<field>: <value>` (an editable one followed by "(can change)" and, on the
# next line, its description indented by four spaces), then the problems
cli_profile_show <- function(words, options, ctx) {
  cli_allow(options, "json", "profile show")
  if (length(words) != 1L) {
    return(cli_usage(ctx))
  }
  entry <- find_profile(words[[1]], cli_profile_entries(ctx))
  record <- read_dcf_record(entry$path)
  record[is.na(record)] <- ""
  editable <- profile_editable(entry$kind)
  fields <- c(record, stats::setNames(rep("", length(setdiff(editable, names(record)))), setdiff(editable, names(record))))
  described <- function(field) {
    if (field %in% names(profile_field_descriptions)) profile_field_descriptions[[field]] else ""
  }
  problems <- validate_profile_file(entry$path)
  if (ctx$json) {
    shown <- lapply(names(fields), function(field) {
      list(field = field, value = fields[[field]], description = described(field), editable = field %in% editable)
    })
    result <- c(cli_profile_json(entry), list(fields = shown, problems = as.list(problems)))
    cli_out(cli_json(result))
    return(0L)
  }
  lines <- c(entry$label, entry$path)
  for (field in names(fields)) {
    can <- field %in% editable
    line <- sub(" +$", "", paste0(field, ": ", fields[[field]], if (can) " (can change)" else ""))
    lines <- c(lines, line)
    if (can) {
      lines <- c(lines, paste0("    ", described(field)))
    }
  }
  lines <- c(lines, if (length(problems)) c("Problems:", problems) else "No problems.")
  cli_out(lines)
  0L
}

# `rave profile check <profile> [<field>=<value> ...] [--json]`: the problems
# the profile has with the changes applied (nothing is saved); exit status 1
# when there are any
cli_profile_check <- function(words, options, ctx) {
  cli_allow(options, "json", "profile check")
  if (length(words) < 1L) {
    return(cli_usage(ctx))
  }
  entry <- find_profile(words[[1]], cli_profile_entries(ctx))
  edits <- parse_field_values(words[-1], profile_editable(entry$kind))
  problems <- profile_check_edits(entry$path, edits)
  if (ctx$json) {
    cli_out(cli_json(list(path = entry$path, problems = as.list(problems))))
  } else {
    cli_out(if (length(problems)) problems else "No problems.")
  }
  if (length(problems)) 1L else 0L
}

# What set and import print when they end: with --json {path, saved,
# problems}, else "Saved <path>" on standard output, or `text` and the
# problems on standard error
cli_profile_result <- function(ctx, path, saved, problems = character(), text = NULL) {
  if (ctx$json) {
    cli_out(cli_json(list(path = path, saved = saved, problems = as.list(problems))))
  } else if (saved) {
    cli_out(paste("Saved", path))
  } else if (!is.null(text) || length(problems)) {
    message(paste(c(text, problems), collapse = "\n"))
  }
  if (saved || (!length(problems))) 0L else 1L
}

# `rave profile set <profile> <field>=<value> ... [--as=<name>] [--json]`:
# saves the changes: in place in the account's own profile, in the account's
# own copy of an application profile (named like it, or --as); nothing is
# written when the changes leave problems
cli_profile_set <- function(words, options, ctx) {
  cli_allow(options, c("as", "json"), "profile set")
  if (length(words) < 1L) {
    return(cli_usage(ctx))
  }
  profiles <- cli_profile_entries(ctx)
  entry <- find_profile(words[[1]], profiles)
  edits <- parse_field_values(words[-1], profile_editable(entry$kind))
  if (!length(edits)) {
    if (!ctx$json) message("Nothing to save.")
    return(cli_profile_result(ctx, entry$path, FALSE))
  }
  target <- profile_save_target(entry, profiles, ctx$paths$profiles, command_option(options, "as"))
  if (!is.null(target$problem)) {
    return(cli_profile_result(ctx, entry$path, FALSE, target$problem))
  }
  problems <- profile_check_edits(entry$path, edits)
  if (length(problems)) {
    return(cli_profile_result(ctx, entry$path, FALSE, problems, "Not saved. Fix these problems first:"))
  }
  save_profile_fields(entry$path, edits, target$path)
  cli_profile_result(ctx, target$path, TRUE)
}

# `rave profile import <file> [--name=<name>] [<field>=<value> ...]
# [--json]`: saves a profile file, with the changes, as the account's own
# profile <name> (the file's name by default); nothing is written when the
# name is taken or the changes leave problems
cli_profile_import <- function(words, options, ctx) {
  cli_allow(options, c("name", "json"), "profile import")
  if (length(words) < 1L) {
    return(cli_usage(ctx))
  }
  file <- words[[1]]
  if (!file.exists(file) || dir.exists(file)) {
    stop(sprintf("rave profile: no profile file at %s", file), call. = FALSE)
  }
  if (!is_profile_file(file)) {
    stop(sprintf("rave profile: %s is not a RAVE profile", file), call. = FALSE)
  }
  edits <- parse_field_values(words[-1], profile_editable("import"))
  given <- command_option(options, "name")
  name <- if (nzchar(given)) profile_name(given) else profile_name_from_file(file)
  problem <- profile_name_problem(name, cli_profile_entries(ctx), ctx$paths$profiles)
  if (!is.null(problem)) {
    return(cli_profile_result(ctx, file, FALSE, problem))
  }
  problems <- profile_check_edits(file, edits)
  if (length(problems)) {
    return(cli_profile_result(ctx, file, FALSE, problems, "Not saved. Fix these problems first:"))
  }
  target <- file.path(ctx$paths$profiles, paste0(name, ".dcf"))
  save_profile_fields(file, edits, target)
  cli_profile_result(ctx, target, TRUE)
}
