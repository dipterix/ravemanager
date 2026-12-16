# Profiles as the launcher lists, edits and checks them. Base R only;
# everything is internal.

# The profile fields a person may change from the launcher: the data
# folders and the template brain, and, in the account's own profiles, the
# library, pandoc and the conda environment of RAVE's Python (the launcher
# decides which a profile shows). The other fields, the runtime folder and
# conda among them, are shown and not changed.
launcher_editable_fields <- c(
  "paths/data", "paths/raw", "paths/bids", "threeBrain/template_subject",
  "paths/library", "paths/pandoc", "paths/conda_env"
)

# The folder of the application's profiles: the folder of the installer's
# profile (`<root>/profiles`, /Applications/rave/profiles), "" when
# `installer` names no file
launcher_application_dir <- function(installer = Sys.getenv("RAVE_PKG_PROFILE")) {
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
is_launcher_profile <- function(path) {
  length(path) == 1 && !is.na(path) && file.exists(path) && !dir.exists(path) &&
    is_dcf_profile(path) &&
    tryCatch({
      suppressWarnings(read_profile(path))
      TRUE
    }, error = function(e) FALSE)
}

# The profiles to choose from, as a data.frame of name, path, kind and
# writable. Kind "application": the installer's profile, named "default"
# (when `installer` names a file), then the other profiles an administrator
# put in `application_dir` (/Applications/rave/profiles); kind "user": the
# account's own, in `personal_dir`. A profile there is a `*.dcf` file that
# reads as one (is_launcher_profile()), named by its file name; each kind is
# sorted by file name.
list_launcher_profiles <- function(installer = Sys.getenv("RAVE_PKG_PROFILE"),
                                   personal_dir = launcher_paths()$profiles,
                                   application_dir = launcher_application_dir(installer)) {
  name <- character()
  path <- character()
  kind <- character()
  has_installer <- nzchar(launcher_application_dir(installer))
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
    files[vapply(files, is_launcher_profile, NA)]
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
  data.frame(
    name = as.character(name), path = as.character(path), kind = as.character(kind),
    writable = unname(file.access(path, 2L) == 0L),
    stringsAsFactors = FALSE
  )
}

# Copies the profile `source` to `target` with some fields changed. `fields`
# is a named character vector or list; only `launcher_editable_fields` may be
# in it. Every other field of `source` is kept as it is (its comment lines
# are not). A `target` other than `source` is a profile of the account's own
# and its file name must match `^[A-Za-z0-9][A-Za-z0-9._-]*\.dcf$`. Written
# atomically.
save_profile_fields <- function(source, fields, target = source) {
  fields <- unlist(fields)
  if (length(fields) && (is.null(names(fields)) || anyNA(names(fields)))) {
    stop("`fields` must be named", call. = FALSE)
  }
  other <- setdiff(names(fields), launcher_editable_fields)
  if (length(other)) {
    stop(sprintf(
      "Cannot change %s: only %s can be edited",
      paste(other, collapse = ", "), paste(launcher_editable_fields, collapse = ", ")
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
validate_launcher_profile <- function(path, user = profile_user()) {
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
