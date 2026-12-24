# A profile for a RAVE installed without the RAVE installer (a "vanilla"
# RAVE), and its template models.
#
# An account may have its own RAVE: R packages in its own R library, with
# pipelines, settings and snippets in R's own folders (tools::R_user_dir()).
# `rave profile vanilla`, and the RAVE installer when it ends, give such an
# account the profile `local.dcf` among its own profiles: the installer's
# profile with the library, R's three folders and the data folders changed to
# the vanilla RAVE's. The programs (conda, Node.js, pandoc) and the template
# models stay the installer's, so the template models the account has are
# copied into the folder every account shares, once.
#
# Everything here is internal and uses base R only.

# ---- What a plain R has ------------------------------------------------------

# What this R has for the account: its library paths and R's own three
# folders, a folder an applied profile gave R left out (account_r_dir())
this_r_facts <- function() {
  list(
    lib_paths = .libPaths(),
    data = account_r_dir("data"),
    config = account_r_dir("config"),
    cache = account_r_dir("cache")
  )
}

# What a plain R of this account has, as list(lib_paths, data, config,
# cache): its library paths, and the folders R keeps its own data, config
# and cache files in. A plain R is one started without the `rave` command and
# without a profile: `rscript` is run without ~/.Rprofile (--no-init-file),
# and without what `rave` or an applied profile put in its way: R_LIBS and
# R_LIBS_USER when they name the library of an applied profile
# (RAVE_LIB_PATH) or `bundle_library` (the installer's, which bin/rave puts
# in R_LIBS), and each R_USER_*_DIR a profile gave (profile_gave_r_dir()).
# What the account set itself, also in ~/.Renviron, stays. When that R
# cannot be asked, this R answers (this_r_facts()), with a warning.
plain_r_facts <- function(rscript = file.path(R.home("bin"), "Rscript"), timeout = 60,
                          bundle_library = "") {
  given <- c(Sys.getenv("RAVE_LIB_PATH"), bundle_library)
  given <- given[is.character(given) & !is.na(given) & nzchar(given)]
  unset <- character()
  for (variable in c("R_LIBS", "R_LIBS_USER")) {
    value <- Sys.getenv(variable)
    if (nzchar(value) && any(vapply(given, function(library) same_folder(library, value), NA))) {
      unset <- c(unset, variable)
    }
  }
  for (kind in names(r_dir_variables)) {
    if (profile_gave_r_dir(kind)) {
      unset <- c(unset, r_dir_variables[[kind]])
    }
  }
  code <- paste(
    "dirs <- vapply(c(\"data\", \"config\", \"cache\"), function(kind) {",
    "  dirname(dirname(tools::R_user_dir(\"ravemanager\", which = kind)))",
    "}, \"\")",
    "writeLines(c(\"RAVE_PLAIN_LIBS\", .libPaths(), \"RAVE_PLAIN_DIRS\", dirs, \"RAVE_PLAIN_END\"))",
    sep = "\n"
  )
  args <- c(
    if (length(unset)) as.vector(rbind("-u", unset)),
    shQuote(rscript), "--no-init-file", "-e", shQuote(code)
  )
  out <- tryCatch(
    suppressWarnings(system2("/usr/bin/env", args, stdout = TRUE, stderr = FALSE, timeout = timeout)),
    error = function(e) character()
  )
  at <- match(c("RAVE_PLAIN_LIBS", "RAVE_PLAIN_DIRS", "RAVE_PLAIN_END"), out)
  if (!anyNA(at) && at[[2]] > at[[1]] && at[[3]] == at[[2]] + 4L) {
    dirs <- out[at[[2]] + 1:3]
    if (all(nzchar(dirs))) {
      return(list(
        lib_paths = out[seq_len(at[[2]] - at[[1]] - 1L) + at[[1]]],
        data = dirs[[1]], config = dirs[[2]], cache = dirs[[3]]
      ))
    }
  }
  warning(sprintf(
    "A plain R could not be asked for its library and folders (%s); this R's are used instead.", rscript
  ), call. = FALSE)
  this_r_facts()
}

# ---- The vanilla RAVE's library and folders ----------------------------------

# Whether something is at each path: a file, a folder, or a link (also one
# whose target is gone)
path_there <- function(path) {
  target <- Sys.readlink(path)
  file.exists(path) | (!is.na(target) & nzchar(target))
}

# The library of the vanilla RAVE: the first of `lib_paths` (a plain R's
# library paths: the account's own library, other libraries, R's own) that
# has the rave package, the installer's `bundle_library` left out; "" when
# none has it
vanilla_library <- function(lib_paths, bundle_library = "") {
  if (!is.character(bundle_library) || length(bundle_library) != 1 || is.na(bundle_library)) {
    bundle_library <- ""
  }
  for (library in as.character(lib_paths)) {
    if (is.na(library) || !nzchar(library) || same_folder(library, bundle_library)) {
      next
    }
    if (file.exists(file.path(library, "rave", "DESCRIPTION"))) {
      return(library)
    }
  }
  ""
}

# The top-level `key: value` lines of a YAML file whose values are plain or
# quoted text, as a named character vector: what is needed of RAVE's settings
# file (ravepipeline writes one key per line), without the yaml package.
# Lists and nested keys are left out. character() for a file that is not
# there.
read_flat_settings <- function(path) {
  if (!file.exists(path) || dir.exists(path)) {
    return(character())
  }
  lines <- tryCatch(readLines(path, warn = FALSE), error = function(e) character())
  pattern <- "^([A-Za-z0-9_.-]+):[ \t]+(.*)$"
  lines <- lines[grepl(pattern, lines)]
  values <- vapply(trimws(sub(pattern, "\\2", lines)), function(value) {
    n <- nchar(value)
    if (n >= 2L && startsWith(value, "'") && endsWith(value, "'")) {
      return(gsub("''", "'", substring(value, 2L, n - 1L), fixed = TRUE))
    }
    if (n >= 2L && startsWith(value, "\"") && endsWith(value, "\"")) {
      return(gsub("\\\\([\"\\\\])", "\\1", substring(value, 2L, n - 1L)))
    }
    # A plain value ends where a comment starts
    sub("[ \t]+#.*$", "", value)
  }, "", USE.NAMES = FALSE)
  names(values) <- sub(pattern, "\\1", lines)
  values
}

# The data folders of the vanilla RAVE, as c(data =, raw =, bids =): what
# its settings file (`<config_dir>/R/raveio/settings.yaml`) names, a leading
# `~` being the account's home folder `home`. RAVE's own default,
# `<home>/rave_data/{data_dir,raw_dir,bids_dir}`, stands in for a folder the
# file does not name, one that is no full path, and one that is the folder
# of the installer's profile (`admin_dirs`, named alike): RAVE saves the
# folders of the profile it starts with into the settings file, so that one
# came from a start with the installer's profile.
vanilla_data_dirs <- function(config_dir, admin_dirs = character(), home = Sys.getenv("HOME")) {
  settings <- read_flat_settings(file.path(config_dir, "R", "raveio", "settings.yaml"))
  keys <- c(data = "data_dir", raw = "raw_data_dir", bids = "bids_data_dir")
  defaults <- c(data = "data_dir", raw = "raw_dir", bids = "bids_dir")
  vapply(names(keys), function(kind) {
    default <- file_path(home, "rave_data", defaults[[kind]])
    value <- if (keys[[kind]] %in% names(settings)) settings[[keys[[kind]]]] else ""
    if (value %in% c("", "~", "null", "Null", "NULL")) {
      return(default)
    }
    value <- expand_home(value, home)
    if (!startsWith(value, "/")) {
      return(default)
    }
    value <- sub("(.)/+$", "\\1", file_path(value))
    admin <- if (kind %in% names(admin_dirs)) admin_dirs[[kind]] else ""
    if (is.character(admin) && length(admin) == 1 && !is.na(admin) && same_folder(value, admin)) {
      return(default)
    }
    value
  }, "")
}

# ---- local.dcf ---------------------------------------------------------------

# The fields a vanilla profile has of its own; the others are the installer's
vanilla_changed_fields <- c(
  "paths/library", "paths/r_user_data", "paths/r_user_config", "paths/r_user_cache",
  "paths/data", "paths/raw", "paths/bids"
)

# The installer's profile at `installer`, as list(fields, config): its record
# as written, and the profile with its paths expanded for `user`. Stops when
# it is not there or is no profile.
vanilla_admin <- function(installer, user = profile_user()) {
  if (!is.character(installer) || length(installer) != 1 || is.na(installer) ||
      !is_profile_file(installer)) {
    stop(sprintf(
      "The RAVE installer's profile is not there or cannot be read: %s",
      if (is.character(installer) && length(installer) == 1 && !is.na(installer) && nzchar(installer)) {
        installer
      } else {
        "(RAVE_PKG_PROFILE is not set)"
      }
    ), call. = FALSE)
  }
  fields <- read_dcf_record(installer)
  fields[is.na(fields)] <- ""
  list(fields = fields, config = expand_profile_paths(read_profile(installer), user = user))
}

# The record of the vanilla profile: the installer's (`admin_fields`, as
# written, so its {user} tokens stay) with vanilla_changed_fields set to the
# vanilla RAVE's library, R's own folders (`facts`, plain_r_facts()) and its
# data folders (`data_dirs`, vanilla_data_dirs()). conda, pandoc, the runtime
# folder, build/root and the rest stay the installer's.
vanilla_profile_fields <- function(admin_fields, library, facts, data_dirs) {
  fields <- admin_fields
  changes <- c(
    library, facts$data, facts$config, facts$cache,
    data_dirs[["data"]], data_dirs[["raw"]], data_dirs[["bids"]]
  )
  fields[vanilla_changed_fields] <- changes
  fields
}

# The problems among `problems` that are about the profile's library: with
# one of them a vanilla profile is not written
library_problems <- function(problems) {
  problems[grepl("paths[./]library", problems)]
}

# The problems a profile with the record `fields` has
# (validate_profile_file(), on a temporary file). A template brain among
# `pending_brains`, the ones about to be copied into the shared folder, counts
# as installed.
vanilla_problems <- function(fields, user = profile_user(), pending_brains = character()) {
  temp <- tempfile("rave-vanilla-", fileext = ".dcf")
  on.exit(unlink(temp), add = TRUE)
  write_state_dcf(temp, fields)
  problems <- validate_profile_file(temp, user)
  subject <- if ("threeBrain/template_subject" %in% names(fields)) fields[["threeBrain/template_subject"]] else ""
  if (nzchar(subject) && subject %in% pending_brains) {
    problems <- setdiff(problems, template_subject_problem(subject))
  }
  problems
}

# Writes the vanilla profile to `target` (the account's `local.dcf`), from
# the installer's profile at `installer` and what a plain R has (`facts`,
# plain_r_facts()). Returns list(found, library, searched, path, saved, kept,
# problems, fields):
# - no library of `facts` has rave (vanilla_library()): found is FALSE, and
#   nothing is written; `searched` is the libraries looked at;
# - a file (or link) at `target` is kept as it is, unless `overwrite`;
# - a library without the ravemanager package, which every profile's library
#   needs, or any other problem with paths/library: `problems` says so, and
#   nothing is written;
# - else the file is written, also with other problems (a data folder on a
#   disk that is not there, for one): `problems` lists them, and the profile
#   pages show them until they are fixed.
# With `dry_run` nothing is written: saved is FALSE, and `fields` and
# `problems` are what a run would write and find.
make_vanilla_profile <- function(installer, target, facts, overwrite = FALSE, dry_run = FALSE,
                                 home = Sys.getenv("HOME"), user = profile_user(),
                                 pending_brains = character()) {
  admin <- vanilla_admin(installer, user)
  result <- list(
    found = FALSE, library = "", searched = as.character(facts$lib_paths), path = target,
    saved = FALSE, kept = FALSE, problems = character(), fields = character()
  )
  library <- vanilla_library(facts$lib_paths, admin$config$paths$library)
  if (!nzchar(library)) {
    return(result)
  }
  result$found <- TRUE
  result$library <- library

  admin_dirs <- vapply(c(data = "data", raw = "raw", bids = "bids"), function(key) {
    value <- admin$config$paths[[key]]
    if (is.character(value) && length(value) == 1 && !is.na(value)) value else ""
  }, "")
  result$fields <- vanilla_profile_fields(
    admin$fields, library, facts, vanilla_data_dirs(facts$config, admin_dirs, home)
  )
  if (path_there(target) && !isTRUE(overwrite)) {
    result$kept <- TRUE
    return(result)
  }
  result$problems <- vanilla_problems(result$fields, user, pending_brains)
  if (length(library_problems(result$problems))) {
    result$problems <- library_problems(result$problems)
    return(result)
  }
  if (!isTRUE(dry_run)) {
    write_state_dcf(target, result$fields)
    result$saved <- TRUE
  }
  result
}

# ---- The template models -----------------------------------------------------

# The folder a vanilla RAVE keeps its template brains in, as threeBrain
# picks it: `<home>/rave_data/others/three_brain` when that older folder is
# there, else `R/threeBrain/templates` in the account's own R data folder
# `own_data`
vanilla_brain_dir <- function(own_data, home = Sys.getenv("HOME")) {
  older <- file_path(home, "rave_data", "others", "three_brain")
  if (nzchar(home) && dir.exists(older)) {
    return(older)
  }
  file_path(own_data, "R", "threeBrain", "templates")
}

# Names that are no template model: hidden entries, what unzipping leaves
# (`__MACOSX`), and the sources a template was built from (`<name>_src`)
is_helper_name <- function(names) {
  startsWith(names, ".") | startsWith(names, "__") | endsWith(names, "_src")
}

# The template models the account has and the folder every account shares
# (`shared_data`, shared_data_dir()) lacks, as a data.frame of kind, name,
# from and to, one row per item to copy:
# - "template brain": the brains (template_brain_names()) in the account's
#   brain folder (vanilla_brain_dir()), to `R/threeBrain/<name>`
# - "MNI template data": the folders in `templates` of that folder, to
#   `R/threeBrain/templates/<name>`
# - "electrode prototype": the `.json` files in `prototypes` of that folder,
#   to `R/threeBrain/prototypes/<file>`
# - "YAEL template": the folders `R/rpyANTs/templates/<name>` of the
#   account's own R data folder `own_data` that RAVE offers by name (`ants`,
#   offered_template_names()$ants), to `R/rpyANTs/templates/<name>`
# What is in the shared folder under the same name is never listed, so
# nothing is replaced; archives, backups and helper folders
# (is_helper_name()) are left out. When the list of YAEL templates could not
# be read (`ants` has the attribute "problem"), none is listed and the
# result's attribute "note" says so. Nothing is listed when the account's R
# data folder is the shared one. Nothing is made.
vanilla_template_copies <- function(own_data, shared_data, home = Sys.getenv("HOME"),
                                    ants = offered_template_names()$ants) {
  copies <- data.frame(
    kind = character(), name = character(), from = character(), to = character(),
    stringsAsFactors = FALSE
  )
  if (same_folder(own_data, shared_data)) {
    return(copies)
  }
  add <- function(kind, names, from_dir, to_dir) {
    names <- names[!path_there(file.path(to_dir, names))]
    if (length(names)) {
      copies <<- rbind(copies, data.frame(
        kind = kind, name = names, from = file.path(from_dir, names), to = file.path(to_dir, names),
        stringsAsFactors = FALSE
      ))
    }
  }
  brains <- vanilla_brain_dir(own_data, home)
  shared_brains <- file.path(shared_data, "R", "threeBrain")

  names <- template_brain_names(brains)
  add("template brain", names[!is_helper_name(names)], brains, shared_brains)

  from <- file.path(brains, "templates")
  names <- sort(list.files(from))
  add("MNI template data", names[dir.exists(file.path(from, names)) & !is_helper_name(names)],
      from, file.path(shared_brains, "templates"))

  from <- file.path(brains, "prototypes")
  names <- sort(list.files(from, pattern = "[.]json$", ignore.case = TRUE))
  add("electrode prototype", names[!dir.exists(file.path(from, names)) & !is_helper_name(names)],
      from, file.path(shared_brains, "prototypes"))

  note <- NULL
  if (is.null(attr(ants, "problem"))) {
    from <- file.path(own_data, "R", "rpyANTs", "templates")
    names <- as.character(ants)
    add("YAEL template", names[dir.exists(file.path(from, names))],
        from, file.path(shared_data, "R", "rpyANTs", "templates"))
  } else {
    note <- sprintf("YAEL templates were left out: %s", attr(ants, "problem"))
  }
  rownames(copies) <- NULL
  attr(copies, "note") <- note
  copies
}

# Copies the folder or file `from` to `to`, which must not be there: under a
# temporary name next to `to` (`.<name>.copy-<pid>`), renamed when the copy is
# complete, so a copy that is stopped leaves nothing half-made at `to`.
# `cp -c` copies without taking space when both are on one disk (APFS
# clones); when that fails, a plain copy is made. A link at `from` is copied
# as what it links to. The copy is made readable and writable by the group,
# as the shared folder is, and the folders made for it too. `timeout`
# (seconds; 0 or Inf for none) stops a copy that takes longer. Returns ""
# when the copy is in place, else why it is not.
copy_tree <- function(from, to, timeout = 0, cp = "/bin/cp") {
  if (path_there(to)) {
    return(sprintf("%s is there already", to))
  }
  parent <- dirname(to)
  made <- character()
  folder <- parent
  while (!dir.exists(folder) && !identical(dirname(folder), folder)) {
    made <- c(folder, made)
    folder <- dirname(folder)
  }
  dir.create(parent, showWarnings = FALSE, recursive = TRUE)
  if (!dir.exists(parent)) {
    return(sprintf("the folder %s cannot be made", parent))
  }
  if (length(made)) {
    suppressWarnings(try(Sys.chmod(made, "0775", use_umask = FALSE), silent = TRUE))
  }

  limit <- if (is.finite(timeout) && timeout > 0) max(1, floor(timeout)) else 0
  started <- Sys.time()
  left <- function() {
    if (limit == 0) {
      return(0)
    }
    max(1, floor(limit - as.numeric(difftime(Sys.time(), started, units = "secs"))))
  }
  temp <- file.path(parent, sprintf(".%s.copy-%d", basename(to), Sys.getpid()))
  unlink(temp, recursive = TRUE)
  on.exit(unlink(temp, recursive = TRUE), add = TRUE)
  run <- function(flags) {
    status <- tryCatch(
      suppressWarnings(system2(
        cp, c(flags, shQuote(from), shQuote(temp)), stdout = FALSE, stderr = FALSE, timeout = left()
      )),
      error = function(e) 127L
    )
    as.integer(status)
  }
  too_long <- "the copy took too long and was stopped"
  status <- run("-RHc")
  if (identical(status, 124L)) {
    return(too_long)
  }
  if (!identical(status, 0L)) {
    unlink(temp, recursive = TRUE)
    status <- run("-RH")
    if (identical(status, 124L)) {
      return(too_long)
    }
  }
  if (!identical(status, 0L) || !path_there(temp)) {
    return(sprintf("%s could not be copied (cp ended with status %d)", from, status))
  }
  suppressWarnings(system2(
    "/bin/chmod", c("-R", "u+rwX,g+rwX,o+rX", shQuote(temp)), stdout = FALSE, stderr = FALSE
  ))
  if (path_there(to)) {
    return(sprintf("%s is there already", to))
  }
  if (!isTRUE(suppressWarnings(file.rename(temp, to)))) {
    return(sprintf("the copy could not be renamed to %s", to))
  }
  ""
}

# Removes what copies that were stopped left in the shared folder: entries
# named as copy_tree() names its temporary copies (`.<name>.copy-<pid>`) that
# are older than `older_than` seconds, in the folders copy_tree() copies to
remove_stale_copies <- function(shared_data, older_than = 3600, now = Sys.time()) {
  folders <- c(
    file.path(shared_data, "R", "threeBrain"),
    file.path(shared_data, "R", "threeBrain", c("templates", "prototypes")),
    file.path(shared_data, "R", "rpyANTs", "templates")
  )
  for (folder in folders) {
    entries <- list.files(folder, pattern = "^[.].+[.]copy-[0-9]+$", all.files = TRUE,
                          full.names = TRUE, no.. = TRUE)
    if (!length(entries)) {
      next
    }
    age <- as.numeric(difftime(now, file.info(entries, extra_cols = FALSE)$mtime, units = "secs"))
    unlink(entries[!is.na(age) & age > older_than], recursive = TRUE)
  }
  invisible()
}

# Copies the template models the account has and the shared folder lacks
# (vanilla_template_copies()) into the shared folder, each with `copy`
# (copy_tree()). Returns the list with a column `state`: "copied", "failed:
# <why>", or "skipped: out of time" for a copy that would start
# `start_within` seconds or later after the first; each copy is stopped
# `stop_at` seconds after the first started. Nothing is replaced, and nothing
# is removed from the account's folders. With `dry_run` nothing is copied or
# removed, and the state is "would copy". `clock` gives the time in seconds.
copy_vanilla_templates <- function(own_data, shared_data, dry_run = FALSE, start_within = Inf,
                                   stop_at = Inf, home = Sys.getenv("HOME"), ants = NULL,
                                   copy = copy_tree, clock = function() as.numeric(Sys.time())) {
  if (is.null(ants)) {
    ants <- offered_template_names()$ants
  }
  if (!isTRUE(dry_run)) {
    remove_stale_copies(shared_data)
  }
  copies <- vanilla_template_copies(own_data, shared_data, home, ants)
  note <- attr(copies, "note")
  state <- character(nrow(copies))
  started <- clock()
  for (i in seq_len(nrow(copies))) {
    if (isTRUE(dry_run)) {
      state[[i]] <- "would copy"
      next
    }
    elapsed <- clock() - started
    if (elapsed >= start_within) {
      state[[i]] <- "skipped: out of time"
      next
    }
    why <- tryCatch(
      copy(copies$from[[i]], copies$to[[i]], timeout = stop_at - elapsed),
      error = function(e) conditionMessage(e)
    )
    done <- is.character(why) && length(why) == 1 && !is.na(why) && !nzchar(why)
    state[[i]] <- if (done) "copied" else paste0("failed: ", paste(as.character(why), collapse = " "))
  }
  copies$state <- state
  attr(copies, "note") <- note
  copies
}

# ---- Both steps --------------------------------------------------------------

# For an account with a vanilla RAVE: writes its profile `local.dcf`
# (make_vanilla_profile()) and copies its template models into the folder
# every account shares under the installer's root (copy_vanilla_templates()).
# `installer` is the installer's profile; `facts` what a plain R of the
# account has (plain_r_facts(), asked when NULL). The profile comes first, so
# a copy that is stopped does not cost the account its profile; the template
# models are copied whenever a vanilla RAVE is found, also when a `local.dcf`
# that is there is kept. Returns list(found, library, searched, path, saved,
# kept, dry_run, problems, fields, shared_data, copies, notes): `problems`
# are the profile's once the template models are in place (in a dry run, the
# brains that would be copied count as installed), `copies` is what
# copy_vanilla_templates() gives, `notes` what else there is to say.
vanilla_setup <- function(installer, home = Sys.getenv("HOME"), facts = NULL,
                          target = file.path(rave_paths(home)$profiles, "local.dcf"),
                          overwrite = FALSE, dry_run = FALSE, start_within = Inf, stop_at = Inf,
                          ants = NULL, copy = copy_tree, clock = function() as.numeric(Sys.time())) {
  user <- profile_user()
  admin <- vanilla_admin(installer, user)
  if (is.null(facts)) {
    facts <- plain_r_facts(bundle_library = admin$config$paths$library)
  }
  shared_data <- shared_data_dir(admin$config$paths$share_root)
  result <- make_vanilla_profile(
    installer, target, facts, overwrite = overwrite, dry_run = dry_run, home = home, user = user
  )
  copies <- data.frame(
    kind = character(), name = character(), from = character(), to = character(),
    state = character(), stringsAsFactors = FALSE
  )
  if (result$found) {
    copies <- copy_vanilla_templates(
      facts$data, shared_data, dry_run = dry_run, start_within = start_within, stop_at = stop_at,
      home = home, ants = ants, copy = copy, clock = clock
    )
    if (!result$kept && !length(library_problems(result$problems))) {
      pending <- copies$name[copies$kind == "template brain" & copies$state == "would copy"]
      result$problems <- vanilla_problems(result$fields, user, pending)
    }
  }
  note <- attr(copies, "note")
  attr(copies, "note") <- NULL
  c(
    result[c("found", "library", "searched", "path", "saved", "kept")],
    list(
      dry_run = isTRUE(dry_run), problems = result$problems, fields = result$fields,
      shared_data = shared_data, copies = copies, notes = as.character(note)
    )
  )
}

# The exit status of `rave profile vanilla` for a result of vanilla_setup():
# 0 when the account has its vanilla profile (written or kept), or a dry run
# says it would have; 1 when no vanilla RAVE was found or its library cannot
# be a profile's
vanilla_status <- function(result) {
  has <- isTRUE(result$saved) || isTRUE(result$kept) ||
    (isTRUE(result$dry_run) && !length(library_problems(result$problems)))
  if (isTRUE(result$found) && has) 0L else 1L
}

# What vanilla_setup() did, as lines for a person
vanilla_report <- function(result) {
  if (!isTRUE(result$found)) {
    return(c(
      "No RAVE installed without the RAVE installer was found for this account. R libraries looked at:",
      if (length(result$searched)) paste0("  ", result$searched) else "  (none)",
      "Nothing was written or copied."
    ))
  }
  lines <- paste("Found RAVE in the R library", result$library)
  changed <- function() {
    fields <- result$fields[intersect(vanilla_changed_fields, names(result$fields))]
    paste0("  ", names(fields), ": ", fields)
  }
  blocking <- library_problems(result$problems)
  if (isTRUE(result$kept)) {
    lines <- c(lines, sprintf(
      "Kept %s, which is there already. To write it anew: rave profile vanilla --overwrite", result$path
    ))
  } else if (length(blocking)) {
    lines <- c(lines, paste("Not saved:", result$path), paste0("  ", result$problems))
    if (any(grepl("has no ravemanager package", blocking, fixed = TRUE))) {
      lines <- c(lines, "Install the ravemanager package into that library, then run rave profile vanilla again.")
    }
  } else {
    lines <- c(lines, paste(if (isTRUE(result$saved)) "Saved" else "Would save", result$path), changed())
    if (length(result$problems)) {
      lines <- c(lines, "The profile has problems that stop a session until they are fixed:",
                 paste0("  ", result$problems))
    }
  }
  copies <- result$copies
  if (is.data.frame(copies) && nrow(copies)) {
    heading <- if (isTRUE(result$dry_run)) {
      "Template models that would be copied into %s:"
    } else {
      "Template models for %s:"
    }
    lines <- c(lines, sprintf(heading, result$shared_data),
               sprintf("  %s %s: %s", copies$kind, copies$name, copies$state))
  } else {
    lines <- c(lines, "No template models to copy: the RAVE installer's shared folder has all that this account has.")
  }
  c(lines, result$notes)
}

# `rave profile vanilla [--overwrite] [--dry-run] [--json]`: for an account
# that has a RAVE installed without the RAVE installer, writes the profile
# `local.dcf` among the account's own (a file that is there is kept, unless
# --overwrite) and copies the template models the account has into the
# folder every account shares (vanilla_setup()). --dry-run only says what it
# would write and copy. With --json: {found, library, searched, path, saved,
# kept, dry_run, problems, fields, shared_data, copies, notes}, `fields`
# being the profile's record and `copies` an array of {kind, name, from, to,
# state}. The exit status is vanilla_status().
cli_profile_vanilla <- function(words, options, ctx) {
  cli_allow(options, c("overwrite", "dry-run", "json"), "profile vanilla")
  if (length(words)) {
    return(cli_usage(ctx))
  }
  flag <- function(name) {
    tolower(command_option(options, name, "false")) %in% c("true", "yes", "1")
  }
  result <- vanilla_setup(
    Sys.getenv("RAVE_PKG_PROFILE"),
    target = file.path(ctx$paths$profiles, "local.dcf"),
    overwrite = flag("overwrite"), dry_run = flag("dry-run")
  )
  if (ctx$json) {
    copies <- result$copies
    shown <- result
    shown$searched <- as.list(result$searched)
    shown$problems <- as.list(result$problems)
    shown$notes <- as.list(result$notes)
    shown$fields <- if (length(result$fields)) as.list(result$fields) else structure(list(), names = character())
    shown$copies <- lapply(seq_len(nrow(copies)), function(i) as.list(copies[i, , drop = FALSE]))
    cli_out(cli_json(shown))
  } else {
    cli_out(vanilla_report(result))
  }
  vanilla_status(result)
}
