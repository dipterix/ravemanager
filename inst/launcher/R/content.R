# What the Configuration page lists: the build library's packages, Python
# for RAVE's packages (its LOCK file), and the template brains and demo
# subjects RAVE offers. The lists of names come from the packages that
# download them (decision 1 of the launcher's design); each is a function of
# its own, so tests can give their own lists.
#
# A list that cannot be read is empty, and says why: the error is logged
# once (a WARN line in launcher.log, launcher_warn()) and the list carries
# the attribute "problem", the note its card shows (problem_note()).

# A list of names from a package: the object `object` of the package
# ctx$name_packages[[which]] (new_launcher_context()), through `read`. `what`
# names the list in the log and in the note.
package_names <- function(ctx, which, what, object, read = identity) {
  package <- ctx$name_packages[[which]]
  tryCatch(
    as.character(read(get(object, envir = asNamespace(package), inherits = FALSE))),
    error = function(e) {
      launcher_warn(ctx, sprintf("could not read the list of %s from %s", what, package), e,
                    key = paste0("names-", which))
      structure(character(), problem = sprintf(
        "Could not read the list of %s from %s: %s", what, package, conditionMessage(e)
      ))
    }
  )
}

# The threeBrain template brains RAVE can download (`rave template add
# <name>`)
threebrain_template_names <- function(ctx) {
  package_names(ctx, "threebrain", "template brains", "DEFAULT_TEMPLATES", names)
}

# The ANTs templates RAVE can download (`rave template add ants-<name>`)
ants_template_names <- function(ctx) {
  package_names(ctx, "ants", "ANTs templates", "BUILTIN_TEMPLATES")
}

# The ANTs templates this account has: the folders rpyANTs makes in
# R_user_dir("rpyANTs", "data")/templates
ants_installed_templates <- function() {
  folder <- file.path(tools::R_user_dir("rpyANTs", "data"), "templates")
  names <- list.files(folder)
  names[dir.exists(file.path(folder, names))]
}

# The demo subjects `rave subject install <name>` knows
demo_subject_names <- function(ctx) {
  package_names(ctx, "demo", "demo subjects", "template_subjects", names)
}

# The template brains installed with RAVE for the profile `path`
# (installed_template_subjects()); when the profile cannot be read, an empty
# list that says why
installed_brains <- function(ctx, path) {
  tryCatch(
    ravemanager:::installed_template_subjects(path),
    error = function(e) {
      launcher_warn(ctx, sprintf("could not list the template brains installed for %s", path), e,
                    key = "installed-brains")
      structure(character(), problem = sprintf(
        "Could not read which template brains are installed: %s", conditionMessage(e)
      ))
    }
  )
}

# The packages in `library` (those with a DESCRIPTION), as a data.frame of
# Package and Version. A version that cannot be read is "", the error is
# logged once, and the data.frame's attribute "problem" names the packages.
library_packages <- function(ctx, library) {
  folders <- list.files(library)
  folders <- folders[file.exists(file.path(library, folders, "DESCRIPTION"))]
  unread <- character()
  versions <- vapply(folders, function(folder) {
    version <- tryCatch(
      read.dcf(file.path(library, folder, "DESCRIPTION"), fields = "Version")[1, 1],
      error = function(e) {
        launcher_warn(ctx, sprintf("could not read the version of the R package %s", folder), e,
                      key = "library-versions")
        unread <<- c(unread, folder)
        NA_character_
      }
    )
    if (is.na(version)) "" else unname(version)
  }, "")
  packages <- data.frame(Package = folders, Version = unname(versions), stringsAsFactors = FALSE)
  if (length(unread)) {
    attr(packages, "problem") <- sprintf(
      "Could not read the version of %s: see launcher.log.", paste(unread, collapse = ", ")
    )
  }
  packages
}

# Python for RAVE's LOCK file, which the installer writes with it; whether it
# is there is how the launcher tells that Python for RAVE is installed
python_lock_path <- function(root) {
  file.path(root, "ExternBin", "conda", "LOCK")
}

python_installed <- function(root) {
  length(root) == 1 && !is.na(root) && file.exists(python_lock_path(root))
}

# Python for RAVE's packages as its LOCK file (DCF: Environment, Package,
# Version, Repository, License) lists them, a data.frame; NULL when Python
# for RAVE is not installed
python_lock <- function(root) {
  if (!python_installed(root)) {
    return(NULL)
  }
  records <- read.dcf(python_lock_path(root))
  records[is.na(records)] <- ""
  as.data.frame(records, stringsAsFactors = FALSE)
}

# The names typed in a field, split at spaces
split_names <- function(text) {
  names <- strsplit(input_text(text), "[[:space:]]+")[[1]]
  names[nzchar(names)]
}

# `rave install <prefix><name>...` as one line; "<name>" when none is typed
package_command <- function(prefix, names) {
  if (!length(names)) {
    return(sprintf("rave install %s<name>", prefix))
  }
  command_text(c("rave", "install", paste0(prefix, names)))
}

# A name `rave` gets as an argument: a letter or digit first (never an
# option), then letters, digits, `.`, `_` and `-`
plain_name <- function(x) {
  grepl("^[A-Za-z0-9][A-Za-z0-9._-]*$", x)
}
