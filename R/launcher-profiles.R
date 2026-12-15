# Profiles as the launcher lists, edits and checks them. Base R only;
# everything is internal.

# The profile fields a person may change from the launcher
launcher_editable_fields <- c(
  "paths/data", "paths/raw", "paths/bids", "paths/runtime_root",
  "threeBrain/template_subject"
)

# The profiles to choose from, as a data.frame of name, path, kind
# ("installer" or "personal") and writable: the installer's profile (when
# `installer` names a file) and the `*.dcf` files in `personal_dir`
list_launcher_profiles <- function(installer = Sys.getenv("RAVE_PKG_PROFILE"),
                                   personal_dir = launcher_paths()$profiles) {
  name <- character()
  path <- character()
  kind <- character()
  if (length(installer) == 1 && !is.na(installer) && nzchar(installer) &&
      file.exists(installer) && !dir.exists(installer)) {
    name <- tools::file_path_sans_ext(basename(installer))
    path <- installer
    kind <- "installer"
  }
  personal <- sort(list.files(personal_dir, pattern = "\\.dcf$", full.names = TRUE))
  personal <- personal[!dir.exists(personal)]
  name <- c(name, tools::file_path_sans_ext(basename(personal)))
  path <- c(path, personal)
  kind <- c(kind, rep("personal", length(personal)))
  data.frame(
    name = as.character(name), path = as.character(path), kind = as.character(kind),
    writable = unname(file.access(path, 2L) == 0L),
    stringsAsFactors = FALSE
  )
}

# Copies the profile `source` to `target` with some fields changed. `fields`
# is a named character vector or list; only `launcher_editable_fields` may be
# in it. Every other field of `source` is kept as it is (its comment lines
# are not). A `target` other than `source` is a personal profile and its file
# name must match `^[A-Za-z0-9][A-Za-z0-9._-]*\.dcf$`. Written atomically.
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
