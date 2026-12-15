# Profiles as the Profile and Configuration pages change them: the five fields
# a person edits, Save (into the profile itself, when this account may write
# it), Save as (a personal profile) and the dialogs before them. The files are
# written by ravemanager:::save_profile_fields(), which keeps every other
# field as it is.

# The page's input id of each editable field
# (ravemanager:::launcher_editable_fields)
profile_field_ids <- c(
  data = "paths/data", raw = "paths/raw", bids = "paths/bids",
  runtime_root = "paths/runtime_root", template_subject = "threeBrain/template_subject"
)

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
# whose value on the page (`values`, a list named by input id, NULL for a
# field the page has not sent) differs from the saved one in `fields`
profile_edits <- function(fields, values) {
  saved <- profile_saved_values(fields)
  edits <- character()
  for (id in names(profile_field_ids)) {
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

# Why this account cannot Save into the profile at `path`, with the advice
# to use Save as, or NULL when it can: the installer's profile is for
# administrators only, and the file must be writable
profile_save_refusal <- function(ctx, path) {
  if (length(path) != 1 || is.na(path) || !nzchar(path) || !file.exists(path)) {
    return("There is no profile file to save into. Use Save as to make one.")
  }
  if (profile_is_installer(ctx, path) && !launcher_is_admin(ctx)) {
    return(paste(
      "Only an administrator can change the installer's profile, which every account uses.",
      "Use Save as to keep your changes in a profile of your own."
    ))
  }
  if (!isTRUE(file.access(path, 2L) == 0L)) {
    return(sprintf(
      "%s cannot be written from this account. Use Save as to keep your changes in a profile of your own.",
      path
    ))
  }
  NULL
}

# The file Save as writes for the name typed, <profiles>/<name>.dcf, as
# list(path =), or list(notice =) when the name is not a file name or a
# personal profile of that name is there already (other than `source`)
profile_save_as_target <- function(ctx, name, source) {
  name <- sub("[.]dcf$", "", input_text(name))
  if (!nzchar(name)) {
    return(list(notice = apps_notice("danger", "Type a name for the new profile first.")))
  }
  if (!grepl("^[A-Za-z0-9][A-Za-z0-9._-]*$", name)) {
    return(list(notice = apps_notice("danger", sprintf(
      "%s cannot be the name of a profile: use letters, digits, '.', '_' and '-', starting with a letter or a digit.",
      name
    ))))
  }
  target <- file.path(ctx$paths$profiles, paste0(name, ".dcf"))
  if (file.exists(target) && !same_file(target, source)) {
    return(list(notice = apps_notice("danger", sprintf(
      "There is a profile named %s already. Choose another name, or choose that profile and Save.",
      basename(target)
    ))))
  }
  list(path = target)
}

# Writes `edits` into a copy of `source` at `target` (the same file for
# Save), makes `target` the profile in use when it is another, and logs it.
# Returns `target`.
profile_write <- function(ctx, source, edits, target = source) {
  ravemanager:::save_profile_fields(source, edits, target)
  if (!same_file(target, launcher_profile_path(ctx))) {
    set_launcher_profile(ctx, target)
  } else {
    ctx$serial <- ctx$serial + 1L
  }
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

# The dialog before a change to the installer's profile: what changes, then
# Cancel and Save (the button `confirm_id`)
profile_confirm_dialog <- function(ns, path, edits, fields, confirm_id) {
  saved <- profile_saved_values(fields)
  ids <- stats::setNames(names(profile_field_ids), profile_field_ids)
  shown <- function(value) if (nzchar(value)) value else "(empty)"
  shiny::modalDialog(
    title = "This changes RAVE for every account",
    shiny::p(sprintf(
      "%s is the installer's profile: every account on this Mac that has not chosen a profile of its own uses it.",
      path
    )),
    shiny::tags$ul(lapply(names(edits), function(field) {
      shiny::tags$li(
        shiny::tags$code(field), ": ", shown(saved[[ids[[field]]]]), " -> ", shown(edits[[field]])
      )
    })),
    footer = shiny::tagList(
      shiny::modalButton("Cancel"),
      shiny::actionButton(ns(confirm_id), "Save for every account", class = "btn-danger")
    )
  )
}

# The dialog that asks for the name of a personal profile (Save as), with
# `text` first and `problem` (an earlier name refused) in red
profile_save_as_dialog <- function(ns, text, name_id, button_id, value = "", problem = NULL) {
  shiny::modalDialog(
    title = "Save as a profile of your own",
    shiny::p(text),
    if (length(problem)) shiny::div(class = "alert alert-danger py-2", role = "alert", problem),
    shiny::textInput(ns(name_id), "Name of the new profile", value = value, placeholder = "my-profile"),
    footer = shiny::tagList(
      shiny::modalButton("Cancel"),
      shiny::actionButton(ns(button_id), "Save as", class = "btn-primary")
    )
  )
}
