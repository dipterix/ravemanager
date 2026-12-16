# Profiles as the Profile and Configuration pages change them: the fields a
# person edits, what each field is, the names of new (imported) profiles, and
# where Validate & Save writes. Every save goes into the account's profiles
# folder, ~/Library/Application Support/RAVE/profiles (profile_save_target()):
# a profile of the account's own is saved in place, changes to an
# application profile (one in the installer profile's folder, which an
# administrator keeps by hand) make the account's own copy of it under its
# name, and an imported profile is written there under the name it was
# given. The files are written by ravemanager:::save_profile_fields(), which
# keeps every other field as it is.

# The page's input id of each field that can be edited
# (ravemanager:::launcher_editable_fields); which ones a profile shows
# depends on its kind (profile_editable_ids())
profile_field_ids <- c(
  data = "paths/data", raw = "paths/raw", bids = "paths/bids",
  template_subject = "threeBrain/template_subject",
  library = "paths/library", pandoc = "paths/pandoc", conda_env = "paths/conda_env"
)

# The input ids of the fields a profile of kind `kind` ("application",
# "user" or "unsaved") lets the page edit: the data folders and the template
# brain; in the account's own and imported profiles, also the library,
# pandoc and the conda environment of RAVE's Python, which a profile from
# another Mac, or an account's own Python, may have elsewhere
profile_editable_ids <- function(kind) {
  ids <- c("data", "raw", "bids", "template_subject")
  if (isTRUE(kind %in% c("user", "unsaved"))) {
    ids <- c(ids, "library", "pandoc", "conda_env")
  }
  ids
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

# A field's label: its description and the field, as "Path to processing
# folder (`paths/data`)"; "Other setting" for a field not described. One
# piece of HTML: htmltools would put line breaks between text and a tag,
# which show as spaces inside the parentheses.
profile_field_label <- function(field) {
  description <- if (field %in% names(profile_field_descriptions)) {
    profile_field_descriptions[[field]]
  } else {
    "Other setting"
  }
  shiny::HTML(sprintf(
    "%s (<code>%s</code>)", htmltools::htmlEscape(description), htmltools::htmlEscape(field)
  ))
}

# A text input's value, trimmed; "" for anything else (NULL, NA, a list)
input_text <- function(x) {
  if (is.character(x) && length(x) == 1 && !is.na(x)) trimws(x) else ""
}

# Whether two paths name the same file
same_file <- function(a, b) {
  length(a) == 1 && length(b) == 1 && !is.na(a) && !is.na(b) && nzchar(a) && nzchar(b) &&
    identical(normalizePath(a, mustWork = FALSE), normalizePath(b, mustWork = FALSE))
}

# Whether `path` is the installer's profile, the one every account uses
# until it chooses another
profile_is_installer <- function(ctx, path) {
  same_file(path, ctx$installer_profile)
}

# The saved value of each editable field (named by input id), "" for a
# field the profile does not have
profile_saved_values <- function(fields) {
  vapply(profile_field_ids, function(field) {
    if (field %in% names(fields) && !is.na(fields[[field]])) fields[[field]] else ""
  }, "")
}

# The fields the page changed, as a character vector named by field: those
# of `ids` (the fields the page shows, profile_editable_ids()) whose value on
# the page (`values`, a list named by input id, NULL for a field the page has
# not sent) differs from the saved one in `fields`. A field the page does not
# show is never an edit, whatever value its input kept from another profile.
profile_edits <- function(fields, values, ids = names(profile_field_ids)) {
  saved <- profile_saved_values(fields)
  edits <- character()
  for (id in intersect(names(profile_field_ids), ids)) {
    if (is.null(values[[id]])) {
      next
    }
    value <- input_text(values[[id]])
    if (!identical(value, saved[[id]])) {
      edits[[profile_field_ids[[id]]]] <- value
    }
  }
  edits
}

# The entry of the profile at `path` among the profiles to choose from
# (launcher_profile_choices()), as a list of name, path, kind, writable and
# label; NULL when it is not one of them
profile_entry <- function(ctx, path) {
  choices <- launcher_profile_choices(ctx)
  hit <- which(vapply(choices$path, same_file, NA, b = path, USE.NAMES = FALSE))
  if (!length(hit)) {
    return(NULL)
  }
  as.list(choices[hit[[1]], , drop = FALSE])
}

# The file of the account's own profile named `name`
profile_user_file <- function(ctx, name) {
  file.path(ctx$paths$profiles, paste0(name, ".dcf"))
}

# A name as typed: trimmed, without a ".dcf" at its end
profile_name <- function(x) {
  sub("[.]dcf$", "", input_text(x), ignore.case = TRUE)
}

# The name a file's name suggests: its name without ".dcf", with what a
# profile's name cannot have made "-", starting with a letter or a digit;
# "" when nothing is left
profile_name_from_file <- function(file) {
  name <- profile_name(basename(input_text(file)))
  name <- gsub("[^A-Za-z0-9._-]+", "-", name)
  sub("^[^A-Za-z0-9]+", "", name)
}

# Why `name` cannot be the name of a new profile, or NULL when it can: it is
# empty, is not a file name (letters, digits, '.', '_' and '-', starting with
# a letter or a digit), or is taken: by a profile there is already, of either
# kind, by an imported one not saved yet (`unsaved`, their names), or by a
# file in the account's profiles folder. Case does not count, as in macOS
# file names. An existing profile is changed by choosing it, never by
# importing another under its name.
profile_name_problem <- function(ctx, name, unsaved = character()) {
  if (!nzchar(name)) {
    return("Type a name for the profile.")
  }
  if (!grepl("^[A-Za-z0-9][A-Za-z0-9._-]*$", name)) {
    return(sprintf("%s: use letters, digits, '.', '_' or '-', starting with a letter or a digit.", name))
  }
  choices <- launcher_profile_choices(ctx)
  taken <- tolower(choices$name) == tolower(name)
  if (any(taken)) {
    return(sprintf("%s exists already. Choose another name.", choices$label[taken][[1]]))
  }
  held <- tolower(unsaved) == tolower(name)
  if (any(held)) {
    return(sprintf("%s (Unsaved) exists already. Choose another name.", unsaved[held][[1]]))
  }
  file <- profile_user_file(ctx, name)
  if (file.exists(file)) {
    return(sprintf("%s exists already. Choose another name.", file))
  }
  NULL
}

# Where Validate & Save writes the profile at `path`: list(path =, copy =),
# with `copy` TRUE for the account's own copy of an application profile, or
# list(problem =) when it cannot. An imported profile not saved yet
# (`unsaved`, list(name, path)) goes into the account's profiles folder under
# its name, while that name is free; a profile of the account's own is saved
# in place, when this account can write it; an application profile is copied
# into the account's profiles folder under its own name ("default" for the
# installer's), unless the account has a profile of that name already.
profile_save_target <- function(ctx, path, unsaved = NULL) {
  if (!is.null(unsaved)) {
    problem <- profile_name_problem(ctx, unsaved$name)
    if (!is.null(problem)) {
      return(list(problem = problem))
    }
    return(list(path = profile_user_file(ctx, unsaved$name), copy = FALSE))
  }
  entry <- profile_entry(ctx, path)
  if (is.null(entry)) {
    return(list(problem = "This profile is not listed any more."))
  }
  if (identical(entry$kind, "user")) {
    if (!isTRUE(entry$writable)) {
      return(list(problem = "This account cannot write this profile."))
    }
    return(list(path = entry$path, copy = FALSE))
  }
  if (!grepl("^[A-Za-z0-9][A-Za-z0-9._-]*$", entry$name)) {
    return(list(problem = sprintf("%s cannot be copied under its name: import it instead.", entry$label)))
  }
  target <- profile_user_file(ctx, entry$name)
  if (file.exists(target)) {
    return(list(problem = sprintf("%s (User) exists: choose it to make changes.", entry$name)))
  }
  list(path = target, copy = TRUE)
}

# Writes `edits` into a copy of `source` at `target` (the same file for a
# profile saved in place) and logs it. Returns `target`. The default profile
# does not change here: the Profile page's Validate & Save makes what it
# saved the default (set_default_profile()).
profile_write <- function(ctx, source, edits, target = source) {
  ravemanager:::save_profile_fields(source, edits, target)
  ctx$serial <- ctx$serial + 1L
  tryCatch(
    ravemanager:::append_launcher_log(sprintf(
      "saved %s (%s)", target, if (length(edits)) paste(names(edits), collapse = ", ") else "no change"
    ), paths = ctx$paths),
    error = function(e) NULL
  )
  invisible(target)
}

# The problems validate_launcher_profile() finds in the profile at `path`
# with `edits` applied, in a temporary copy: nothing is saved
profile_check <- function(ctx, path, edits = character()) {
  if (!length(edits)) {
    return(ravemanager:::validate_launcher_profile(path, ctx$user))
  }
  temp <- tempfile("rave-profile-check-", fileext = ".dcf")
  on.exit(unlink(temp), add = TRUE)
  ravemanager:::save_profile_fields(path, edits, temp)
  ravemanager:::validate_launcher_profile(temp, ctx$user)
}
