# Profiles as `rave` lists, edits and checks them. Base R only;
# everything is internal.

# The profile fields a person may change: the data folders and the template
# brain, and, in the account's own profiles, the library, pandoc, the conda
# environment of RAVE's Python and R's own folders (the caller decides which
# a profile shows; profile_editable()). The other fields, the runtime folder
# and conda among them, are shown and not changed.
profile_editable_fields <- c(
  "paths/data", "paths/raw", "paths/bids", "threeBrain/template_subject",
  "paths/library", "paths/pandoc", "paths/conda_env",
  "paths/r_user_data", "paths/r_user_config", "paths/r_user_cache"
)

# Whether `installer` names a file: the installer's profile is there
installer_profile_there <- function(installer = Sys.getenv("RAVE_PKG_PROFILE")) {
  length(installer) == 1 && !is.na(installer) && nzchar(installer) &&
    file.exists(installer) && !dir.exists(installer)
}

# The folder of the application's profiles: the folder of the installer's
# profile (`<root>/profiles`, /Applications/rave/profiles); "" when `installer`
# names no file, or when it lies among the account's own profiles
# (`personal_dir`), as in a RAVE installed for one account. Such a RAVE has no
# other application profile: every other one there is the account's.
application_profile_dir <- function(installer = Sys.getenv("RAVE_PKG_PROFILE"),
                                    personal_dir = rave_paths()$profiles) {
  if (installer_profile_there(installer) && !same_folder(dirname(installer), personal_dir)) {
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
# sorted by file name. An installer's profile that lies in `personal_dir`
# itself (application_profile_dir()) is listed once, as the application's. The
# label is what a person sees: "<name> (Application)" or "<name> (User)", as
# the old launcher's menus showed it.
list_profiles <- function(installer = Sys.getenv("RAVE_PKG_PROFILE"),
                          personal_dir = rave_paths()$profiles,
                          application_dir = application_profile_dir(installer, personal_dir)) {
  name <- character()
  path <- character()
  kind <- character()
  has_installer <- installer_profile_there(installer)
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
  user <- found(personal_dir)
  if (has_installer) {
    application <- application[file_key(application) != file_key(installer)]
    if (same_folder(dirname(installer), personal_dir)) {
      user <- user[file_key(user) != file_key(installer)]
    }
  }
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
  same <- file_key(profiles$path) == file_key(path)
  if (any(same)) {
    return(profiles$label[which(same)[[1]]])
  }
  sprintf("%s (not listed)", sub("[.]dcf$", "", basename(path), ignore.case = TRUE))
}

# Copies the profile `source` to `target` with some fields changed. `fields`
# is a named character vector or list; only `profile_editable_fields` may be
# in it. Every other field of `source` is kept as it is (its comment lines
# are not). A `target` other than `source` is a new or replaced profile file,
# whose name must match `^[A-Za-z0-9][A-Za-z0-9._-]*\.dcf$`. Written
# atomically; a file that is replaced keeps its mode (an application
# profile's group may write it), and `mode`, when given, is a new file's.
save_profile_fields <- function(source, fields, target = source, mode = NULL) {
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
  if (!identical(file_key(target), file_key(source)) &&
      (!grepl("^[A-Za-z0-9][A-Za-z0-9._-]*\\.dcf$", basename(target)) || is_device_name(basename(target)))) {
    stop(sprintf(
      "`%s` is not a valid profile file name: use letters, digits, `.`, `_` and `-`, ending in .dcf",
      basename(target)
    ), call. = FALSE)
  }
  current <- read_dcf_record(source)
  current[names(fields)] <- as.character(fields)
  if (file.exists(target)) {
    mode <- file.mode(target)
  }
  write_state_dcf(target, current, mode = mode)
}

# Whether a folder exists and can be written to, or does not exist but can
# be made: the closest folder that exists can be written to, and no file is
# on the way (no folder can be made in the place of a file or inside one).
# Nothing is made.
folder_usable <- function(path) {
  while (!dir.exists(path)) {
    if (file.exists(path)) {
      return(FALSE)
    }
    parent <- dirname(path)
    if (identical(parent, path)) {
      return(FALSE)
    }
    path <- parent
  }
  file.access(path, 3L) == 0L
}

# The names of the template brains in `folder`: its folders that hold `mri`
# or `surf`, as a brain's folder does. What else is kept there is no brain:
# the archives, `__MACOSX` (left by unzipping), the MNI template data
# (`templates`) and the electrode prototypes (`prototypes`).
template_brain_names <- function(folder) {
  names <- list.files(folder)
  is_brain <- dir.exists(file.path(folder, names, "mri")) | dir.exists(file.path(folder, names, "surf"))
  sort(names[is_brain])
}

# The names of the template brains installed with RAVE: the brains
# (template_brain_names()) in
# `<share_root>/UserPreferences/shared/data/R/threeBrain`, the folder every
# account and every profile under the root shares
installed_template_subjects <- function(profile_path) {
  config <- expand_profile_paths(read_profile(profile_path), user = profile_user())
  share_root <- config$paths$share_root
  if (!is.character(share_root) || length(share_root) != 1 || !nzchar(share_root)) {
    return(character())
  }
  template_brain_names(file.path(share_root, "UserPreferences", "shared", "data", "R", "threeBrain"))
}

# The problems that would stop a session with this profile, as a character
# vector (empty when there are none): the profile's own problems, a data, raw,
# bids, runtime or comments (profile_comment_dir()) folder, or a folder for
# R's own files (profile_r_dirs()), that is missing and cannot be made or
# exists and cannot be written to, and a template subject that is not
# installed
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
  # The comments folder, when its field has no problem of its own
  if (!any(grepl("paths[./]comments", problems))) {
    folder <- profile_comment_dir(config)
    if (length(folder)) {
      if (dir.exists(folder)) {
        if (file.access(folder, 3L) != 0L) {
          problems <- c(problems, sprintf("paths/comments %s cannot be written to", folder))
        }
      } else if (!folder_usable(folder)) {
        problems <- c(problems, sprintf("paths/comments %s does not exist and cannot be created", folder))
      }
    }
  }
  # R's own folders, each when its field has no problem of its own
  r_dirs <- profile_r_dirs(config)
  for (kind in names(r_dirs)) {
    folder <- r_dirs[[kind]]
    field <- r_dir_fields[[kind]]
    if (!nzchar(folder) || any(grepl(sub("/", "[./]", field, fixed = TRUE), problems))) {
      next
    }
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
    problems <- c(problems, template_subject_problem(subject))
  }
  problems
}

# The problem of a profile whose template brain `subject` is not installed
template_subject_problem <- function(subject) {
  sprintf("threeBrain/template_subject %s is not an installed template brain", subject)
}

# ---- `rave profile` ----------------------------------------------------------

# The fields a profile of `kind` may change: "application" profiles (an
# administrator's, kept by hand) the data folders and the template brain; the
# account's own ("user") and an imported one ("import", or any other kind)
# all of profile_editable_fields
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
  "paths/r_user_data" = "Path to R's data folder (pipelines and modules)",
  "paths/r_user_config" = "Path to R's settings folder (RAVE settings and module registries)",
  "paths/r_user_cache" = "Path to R's cache folder (snippets)",
  "paths/conda" = "Path to conda",
  "paths/runtime_root" = "Path to runtime folder (sessions and cache)",
  "paths/comments" = "Path to comments folder",
  "paths/share_root" = "Path to shared root",
  "paths/bin" = "Path to RAVE's programs",
  "conda/env_prefix" = "Prefix of RAVE's Python environment",
  "threeBrain/ensure_templates" = "Template brains RAVE expects",
  "build/root" = "Path to RAVE build"
)

# What an empty field means in the profile at `path`, for the fields that
# have such a default, as a named character vector: the folders R uses for
# its own files when the profile names none. The data folder is the one
# every account shares under the profile's root (shared_data_dir()); the
# config and cache folders are the account's own (account_r_dir()). A
# profile that cannot be read has none.
profile_field_defaults <- function(path) {
  config <- tryCatch(
    expand_profile_paths(read_profile(path), user = profile_user()),
    error = function(e) NULL
  )
  defaults <- character()
  share_root <- if (is.list(config) && is.list(config$paths)) config$paths$share_root
  if (is.character(share_root) && length(share_root) == 1 && !is.na(share_root) && nzchar(share_root)) {
    defaults[["paths/r_user_data"]] <- shared_data_dir(share_root)
  }
  defaults[["paths/r_user_config"]] <- account_r_dir("config")
  defaults[["paths/r_user_cache"]] <- account_r_dir("cache")
  defaults
}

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
    if (is_path_text(what) || grepl("[.]dcf$", what, ignore.case = TRUE)) {
      stop(sprintf("rave profile: no profile file at %s", what), call. = FALSE)
    }
    stop(sprintf("rave profile: no profile named %s", what), call. = FALSE)
  }
  same <- which(file_key(profiles$path) == file_key(what))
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

# Where a change to the profile `entry` (find_profile()) is saved: in its own
# file, list(path =), for a listed profile of either kind (an application
# profile in the application's folder, the account's own in the account's
# folder) that this account can write; else list(problem =). A file that is
# not listed is not saved at all (import it instead).
profile_save_target <- function(entry) {
  if (!entry$kind %in% c("user", "application")) {
    return(list(problem = sprintf("%s is not a listed profile: import it instead.", entry$path)))
  }
  if (!isTRUE(entry$writable)) {
    return(list(problem = sprintf(
      "This account cannot write this profile, %s. Save a copy instead (Save As, or --as=<name>).",
      entry$path
    )))
  }
  list(path = entry$path)
}

# The folders a new profile goes to: "user", the account's own
# (`personal_dir`), and "application", the folder of the application's
# profiles (`application_dir`, "" when there is none: application_profile_dir());
# each as list(path =, writable =), writable when this account can write a new
# file there or make the folder
profile_folders <- function(personal_dir = rave_paths()$profiles,
                            application_dir = application_profile_dir(personal_dir = personal_dir)) {
  folder <- function(dir) {
    known <- length(dir) == 1 && !is.na(dir) && nzchar(dir)
    list(path = if (known) dir else "", writable = known && isTRUE(folder_usable(dir)))
  }
  list(user = folder(personal_dir), application = folder(application_dir))
}

# Where a copy of a profile named `name` is written in the folder `to`
# ("user" or "application", profile_folders()): list(path =, replaces =), or
# list(problem =) when it cannot be. The name follows the old rules (letters,
# digits, '.', '_' and '-', starting with a letter or a digit; a ".dcf" at its
# end is dropped). Only that folder counts, so a name may be both an
# application profile's and one of the account's own (their labels differ).
# A profile there with the name, case ignored (the installer's is "default"),
# or a file <name>.dcf there is the one it would replace: it is replaced only
# with `overwrite`, only when it is a listed profile, never another file
# (additions.dcf), and only when this account can write it. `offer`: whether
# the refusal of a name taken says that it can be overwritten.
profile_copy_target <- function(name, to = "user", overwrite = FALSE, profiles = list_profiles(),
                                personal_dir = rave_paths()$profiles,
                                application_dir = application_profile_dir(personal_dir = personal_dir),
                                offer = TRUE) {
  name <- profile_name(name)
  if (!nzchar(name)) {
    return(list(problem = "Type a name for the profile."))
  }
  if (!grepl("^[A-Za-z0-9][A-Za-z0-9._-]*$", name)) {
    return(list(problem = sprintf(
      "%s: use letters, digits, '.', '_' or '-', starting with a letter or a digit.", name
    )))
  }
  if (is_device_name(name)) {
    return(list(problem = sprintf("%s: Windows keeps this name for itself. Choose another one.", name)))
  }
  if (!identical(to, "user") && !identical(to, "application")) {
    return(list(problem = sprintf("--to must be user or application, not %s.", to)))
  }
  dir <- profile_folders(personal_dir, application_dir)[[to]]
  if (!nzchar(dir$path)) {
    return(list(problem = if (installer_profile_there()) {
      "This RAVE is installed for your account only, so every new profile is yours: leave out --to=application."
    } else {
      "There is no folder of application profiles: the installer's profile is not there."
    }))
  }
  listed <- profiles[profiles$kind == to, , drop = FALSE]
  hit <- which(tolower(listed$name) == tolower(name))
  existing <- if (length(hit)) listed$path[[hit[[1]]]] else ""
  if (!nzchar(existing) && dir.exists(dir$path)) {
    files <- list.files(dir$path, full.names = TRUE)
    same <- files[tolower(basename(files)) == tolower(paste0(name, ".dcf"))]
    if (length(same)) {
      existing <- same[[1]]
    }
  }
  if (nzchar(existing)) {
    known <- file_key(profiles$path) == file_key(existing)
    if (!any(known)) {
      return(list(problem = sprintf("%s is there and is not a RAVE profile. Choose another name.", existing)))
    }
    label <- profiles$label[which(known)[[1]]]
    if (!isTRUE(overwrite)) {
      return(list(problem = sprintf(
        "%s exists already. Choose another name%s.", label, if (offer) ", or overwrite it" else ""
      )))
    }
    if (file.access(existing, 2L) != 0L) {
      return(list(problem = sprintf("This account cannot write %s, %s.", label, existing)))
    }
    return(list(path = existing, replaces = TRUE))
  }
  if (!dir$writable) {
    return(list(problem = sprintf("This account cannot write to %s.", dir$path)))
  }
  list(path = file.path(dir$path, paste0(name, ".dcf")), replaces = FALSE)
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
# next lines, indented by four spaces, its description and, for a field with
# a default (profile_field_defaults()), "When empty: <what empty means>"),
# then the problems. An installer's profile without paths/comments shows that
# field with its default (profile_default_comments()). In the JSON each field
# is {field, value, description, editable, default}, `default` being "" for
# a field without one; it also has `templates`, the template brains
# installed with RAVE (what threeBrain/template_subject may name), and
# `folders`, where a copy of the profile may go (profile_folders())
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
  # A profile made by the RAVE installer before paths/comments was a field
  # keeps its comments in the default folder (profile_comment_dir()): shown,
  # never editable
  if ("build/root" %in% names(record) && nzchar(record[["build/root"]]) &&
      (!"paths/comments" %in% names(fields) || !nzchar(fields[["paths/comments"]]))) {
    fields[["paths/comments"]] <- profile_default_comments()
  }
  described <- function(field) {
    if (field %in% names(profile_field_descriptions)) profile_field_descriptions[[field]] else ""
  }
  defaults <- profile_field_defaults(entry$path)
  default_of <- function(field) {
    if (field %in% names(defaults)) defaults[[field]] else ""
  }
  problems <- validate_profile_file(entry$path)
  if (ctx$json) {
    shown <- lapply(names(fields), function(field) {
      list(field = field, value = fields[[field]], description = described(field),
           editable = field %in% editable, default = default_of(field))
    })
    templates <- tryCatch(installed_template_subjects(entry$path), error = function(e) character())
    result <- c(cli_profile_json(entry), list(
      fields = shown, problems = as.list(problems), templates = as.list(templates),
      folders = profile_folders(ctx$paths$profiles)
    ))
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
      if (nzchar(default_of(field))) {
        lines <- c(lines, paste0("    When empty: ", default_of(field)))
      }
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

# The mode of a new profile file in the folder `to`: the application's
# profiles are written so that the administrators' group can change them too,
# as the installer's is; the account's own get the usual mode
profile_new_file_mode <- function(to) {
  if (identical(to, "application")) "0664" else NULL
}

# `rave profile set <profile> <field>=<value> ... [--json]`: saves the changes
# in the profile's own file (an application profile's too), when this account
# can write it. `--as=<name>` saves a copy with the changes instead (Save
# As), even with no changes: a new profile <name> among the account's own,
# or with `--to=application` among the application's; `--overwrite` lets it
# replace a profile of that name there (profile_copy_target()). Nothing is
# written when the changes leave problems.
cli_profile_set <- function(words, options, ctx) {
  cli_allow(options, c("as", "to", "overwrite", "json"), "profile set")
  if (length(words) < 1L) {
    return(cli_usage(ctx))
  }
  profiles <- cli_profile_entries(ctx)
  entry <- find_profile(words[[1]], profiles)
  edits <- parse_field_values(words[-1], profile_editable(entry$kind))
  copy <- "as" %in% names(options)
  if (!copy && any(c("to", "overwrite") %in% names(options))) {
    stop("rave profile set: --to and --overwrite go with --as=<name>.", call. = FALSE)
  }
  mode <- NULL
  if (copy) {
    to <- command_option(options, "to", "user")
    overwrite <- tolower(command_option(options, "overwrite", "false")) %in% c("true", "yes", "1")
    target <- profile_copy_target(command_option(options, "as"), to, overwrite, profiles, ctx$paths$profiles)
    mode <- profile_new_file_mode(to)
  } else {
    if (!length(edits)) {
      if (!ctx$json) message("Nothing to save.")
      return(cli_profile_result(ctx, entry$path, FALSE))
    }
    target <- profile_save_target(entry)
  }
  if (!is.null(target$problem)) {
    return(cli_profile_result(ctx, entry$path, FALSE, target$problem))
  }
  problems <- profile_check_edits(entry$path, edits)
  if (length(problems)) {
    return(cli_profile_result(ctx, entry$path, FALSE, problems, "Not saved. Fix these problems first:"))
  }
  save_profile_fields(entry$path, edits, target$path, mode = mode)
  cli_profile_result(ctx, target$path, TRUE)
}

# `rave profile import <file> [--name=<name>] [--to=user|application]
# [<field>=<value> ...] [--json]`: saves a profile file, with the changes, as
# a new profile <name> (the file's name by default) among the account's own,
# or with `--to=application` among the application's; nothing is written
# when the name is taken there (profile_copy_target()) or the changes leave
# problems
cli_profile_import <- function(words, options, ctx) {
  cli_allow(options, c("name", "to", "json"), "profile import")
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
  to <- command_option(options, "to", "user")
  target <- profile_copy_target(name, to, FALSE, cli_profile_entries(ctx), ctx$paths$profiles, offer = FALSE)
  if (!is.null(target$problem)) {
    return(cli_profile_result(ctx, file, FALSE, target$problem))
  }
  problems <- profile_check_edits(file, edits)
  if (length(problems)) {
    return(cli_profile_result(ctx, file, FALSE, problems, "Not saved. Fix these problems first:"))
  }
  save_profile_fields(file, edits, target$path, mode = profile_new_file_mode(to))
  cli_profile_result(ctx, target$path, TRUE)
}
