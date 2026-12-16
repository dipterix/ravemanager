# What the Configuration page lists for the profile chosen there: the
# packages of its library and of its Python environment, the template brains
# and ANTs templates it has, and the template brains, ANTs templates and
# sample subjects RAVE offers. The lists of names come from the packages that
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

# The ANTs templates a profile has: the folders rpyANTs makes in
# R_user_dir("rpyANTs", "data")/templates, where R's data folder is the
# profile's, `data` (profile_targets())
ants_installed_templates <- function(data) {
  folder <- file.path(data, "R", "rpyANTs", "templates")
  names <- list.files(folder)
  names[dir.exists(file.path(folder, names))]
}

# The sample subjects `rave subject install <name>` knows
demo_subject_names <- function(ctx) {
  package_names(ctx, "demo", "sample subjects", "template_subjects", names)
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

# The packages in the Python environment `environment`, as a data.frame of
# Package, Version and Installer, sorted by name: conda's records
# (conda-meta/<name>-<version>-<build>.json, Installer "conda"), then the
# packages another installer put in site-packages (a <name>-<version>.dist-info
# folder whose INSTALLER file names one other than conda, such as pip). These
# are the records missing_additions() reads too. NULL when there is no
# environment.
python_packages <- function(environment) {
  if (length(environment) != 1 || is.na(environment) || !nzchar(environment) || !dir.exists(environment)) {
    return(NULL)
  }
  conda <- list.files(file.path(environment, "conda-meta"), pattern = "^.+-[^-]+-[^-]+[.]json$")
  dist <- Sys.glob(file.path(environment, "lib", "python*", "site-packages", "*-*.dist-info"))
  installer <- vapply(dist, function(folder) {
    file <- file.path(folder, "INSTALLER")
    line <- if (file.exists(file)) suppressWarnings(readLines(file, n = 1L, warn = FALSE)) else character()
    if (length(line)) tolower(trimws(line[[1]])) else ""
  }, "", USE.NAMES = FALSE)
  other <- nzchar(installer) & installer != "conda"
  dist <- sub("[.]dist-info$", "", basename(dist[other]))
  packages <- data.frame(
    Package = c(sub("-[^-]+-[^-]+[.]json$", "", conda), sub("-.*$", "", dist)),
    Version = c(sub("^.*-([^-]+)-[^-]+[.]json$", "\\1", conda), sub("^[^-]*-", "", dist)),
    Installer = c(rep("conda", length(conda)), installer[other]),
    stringsAsFactors = FALSE
  )
  packages <- packages[order(tolower(packages$Package), packages$Installer), , drop = FALSE]
  rownames(packages) <- NULL
  packages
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
