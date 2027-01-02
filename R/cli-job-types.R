# The types of job `rave job start` makes: for each, the check of its words
# and options, whether it waits its turn in the queue of changes, and whether
# stopping a running job of it needs --force. Internal; base R (the lists of
# templates through asNamespace()).

# The job types, in the order the spec names them. A function, so that the
# order the R files load in does not matter. Each entry is list(check, queue,
# force):
# - check(words, options, ctx) stops with the type's message, or returns
#   job_checked(): the `rave` words to run, the title, more fields for the
#   record and the profile (NULL: cli_profile_path(ctx)); rave_session's
#   check (session_job_check(), R/cli-job-session.R) adds `job`, the job to
#   start again, and `running`, the view of a session that already runs;
# - queue: the job waits until every live job of a queueing type made before
#   it has ended (job_queue_ahead()); every type but rave_session queues,
#   since each of the others changes the library, the Python environment,
#   the subjects or the snippets;
# - force: stopping a running job of the type needs --force (spec call 17),
#   since an install or update stopped halfway can leave a library broken.
job_types <- function() {
  list(
    rave_session = list(check = session_job_check, queue = FALSE, force = FALSE),
    install = list(check = job_check_install, queue = TRUE, force = TRUE),
    update = list(check = job_check_update, queue = TRUE, force = TRUE),
    add_template = list(check = job_check_add_template, queue = TRUE, force = FALSE),
    add_subject = list(check = job_check_add_subject, queue = TRUE, force = FALSE),
    update_snippets = list(
      check = job_check_no_words("update_snippets", c("snippets", "update"), "Update snippets"),
      queue = TRUE, force = FALSE
    ),
    use_shared_snippets = list(
      check = job_check_no_words("use_shared_snippets", c("snippets", "use-shared"), "Use the shared snippets"),
      queue = TRUE, force = FALSE
    )
  )
}

# What a check returns: the `rave` words the job runs, its title, more
# fields of its record (a named character vector, such as Method) and its
# profile (a path, or NULL for the one cli_profile_path() picks)
job_checked <- function(words, title, fields = character(), profile = NULL) {
  list(words = words, title = title, fields = fields, profile = profile)
}

# A name `rave` gets as an argument: a letter or digit first (never an
# option), then letters, digits, `.`, `_` and `-` (the old launcher's rule)
plain_name <- function(x) {
  grepl("^[A-Za-z0-9][A-Za-z0-9._-]*$", x)
}

# Checks `rave job start --type=<type> <words>`: the options the type takes
# (every type: type, owner, client, wait and json; rave_session adds host,
# port, session, open and from-comment; install and update add stop-running
# and ignore-running; add_subject adds method, and with --method=openneuro
# subjects and tag), then the type's own check. Returns what that check
# returns (job_checked()).
job_check <- function(type, words, options, ctx) {
  types <- job_types()
  if (!is.character(type) || length(type) != 1L || is.na(type) || !type %in% names(types)) {
    stop(sprintf("rave job start: --type must be one of %s.", paste(names(types), collapse = ", ")), call. = FALSE)
  }
  allowed <- c("type", "owner", "client", "wait", "json")
  if (identical(type, "rave_session")) {
    allowed <- c(allowed, "host", "port", "session", "open", "from-comment")
  }
  if (type %in% c("install", "update")) {
    allowed <- c(allowed, "stop-running", "ignore-running")
  }
  if (identical(type, "add_subject")) {
    allowed <- c(allowed, "method")
    if (identical(command_option(options, "method"), "openneuro")) {
      allowed <- c(allowed, "subjects", "tag")
    }
  }
  cli_allow(options, allowed, "job start")
  types[[type]]$check(as.character(words), options, ctx)
}

# NOTE: OS-specific
# What install and update do about a RAVE that runs, as words for `rave`
# (bin/rave's check_running()): "--stop-running" and "--ignore-running", each
# when its option is given; without them `rave` refuses while RAVE runs.
# Neither takes a value. --ignore-running is refused where a package that a
# running RAVE has loaded cannot be replaced (can_replace_loaded_packages(),
# Windows; `os` is a .Platform$OS.type to use instead), since the change
# would fail part way. `command` names the command in those messages.
job_running_words <- function(options, os = .Platform$OS.type, command = "job start") {
  words <- character()
  for (name in c("stop-running", "ignore-running")) {
    if (!name %in% names(options)) {
      next
    }
    if (!identical(options[[name]], "true")) {
      stop(sprintf("rave %s: --%s takes no value.", command, name), call. = FALSE)
    }
    words <- c(words, paste0("--", name))
  }
  if ("--ignore-running" %in% words && !can_replace_loaded_packages(os)) {
    stop(paste(
      sprintf("rave %s: --ignore-running is not available on Windows: a package that a running RAVE", command),
      "has loaded cannot be replaced there. Use --stop-running."
    ), call. = FALSE)
  }
  words
}

# NOTE: OS-specific
# install: package names as `rave install` takes them, with bin/rave's
# messages, then the options about a RAVE that runs (job_running_words()). On
# Linux, whose RAVE Python has no conda, names start with r- or pip-, as the
# front's message says there (PACKAGE_PREFIXES in installer/cli), and a py-
# name stops here with the message that `rave install` gives for it later
job_check_install <- function(words, options, ctx) {
  if (on_linux()) {
    prefixes <- c("r-", "pip-")
    name_them <- "r-<name> or pip-<name>"
    start_with <- "Package names start with r- or pip-, as in r-%1$s or pip-%1$s."
  } else {
    prefixes <- c("r-", "py-", "pip-")
    name_them <- "r-<name>, py-<name> or pip-<name>"
    start_with <- "Package names start with r-, py- or pip-, as in r-%1$s, py-%1$s or pip-%1$s."
  }
  if (!length(words)) {
    stop(sprintf("rave job start --type=install: name the packages, as in %s.", name_them), call. = FALSE)
  }
  for (name in words) {
    if (!"py-" %in% prefixes && startsWith(name, "py-")) {
      stop(no_conda_python_message, call. = FALSE)
    }
    if (name %in% prefixes) {
      stop(sprintf("`%s` needs a package name after it.", name), call. = FALSE)
    }
    if (!any(startsWith(name, prefixes) & nchar(name) > nchar(prefixes))) {
      stop(sprintf(start_with, name), call. = FALSE)
    }
  }
  job_checked(c("install", words, job_running_words(options)), paste(c("Install", words), collapse = " "))
}

# update: no words; it runs `rave update`, with the options about a RAVE
# that runs (job_running_words())
job_check_update <- function(words, options, ctx) {
  if (length(words)) {
    stop("rave job start --type=update takes no arguments.", call. = FALSE)
  }
  job_checked(c("update", job_running_words(options)), "Update RAVE")
}

# The check of a type that takes no words: it runs `rave <words>`
job_check_no_words <- function(type, words, title) {
  force(type)
  force(words)
  force(title)
  function(given, options, ctx) {
    if (length(given)) {
      stop(sprintf("rave job start --type=%s takes no arguments.", type), call. = FALSE)
    }
    job_checked(words, title)
  }
}

# The names of a list in a package: what `read` makes of the object `object`
# of the package (through asNamespace()), as a character vector. A list that
# cannot be read gives no names, with the attribute "problem" that says why
# (the old launcher's text): a page shows it, and a check does not use the
# list.
package_names <- function(package, what, object, read = identity) {
  tryCatch(
    as.character(read(get(object, envir = asNamespace(package), inherits = FALSE))),
    error = function(e) {
      structure(character(), problem = sprintf(
        "Could not read the list of %s from %s: %s", what, package, conditionMessage(e)
      ))
    }
  )
}

# The templates RAVE offers, as `rave template add` takes them:
# list(threebrain = the template brains of threeBrain's DEFAULT_TEMPLATES,
# ants = the ANTs templates of rpyANTs' BUILTIN_TEMPLATES, which `rave` takes
# as ants-<name>)
offered_template_names <- function() {
  list(
    threebrain = package_names("threeBrain", "template brains", "DEFAULT_TEMPLATES", names),
    ants = package_names("rpyANTs", "ANTs templates", "BUILTIN_TEMPLATES")
  )
}

# add_template: names of templates RAVE offers. A name that starts with
# "ants-" is looked up, without that prefix, among the ANTs templates, any
# other among the template brains. A list that cannot be read is not used:
# `rave template add` then decides.
job_check_add_template <- function(words, options, ctx) {
  if (!length(words)) {
    stop("rave job start --type=add_template: name the templates.", call. = FALSE)
  }
  offered <- offered_template_names()
  for (name in words) {
    ants <- startsWith(name, "ants-")
    known <- if (ants) offered$ants else offered$threebrain
    if (!is.null(attr(known, "problem"))) {
      next
    }
    if (!(if (ants) substring(name, 6L) else name) %in% known) {
      stop(sprintf("%s is not a template RAVE offers.", name), call. = FALSE)
    }
  }
  job_checked(c("template", "add", words), paste(c("Add template", words), collapse = " "))
}

# add_subject: --method=native (`rave subject install`) or
# --method=openneuro (`rave subject openneuro`)
job_check_add_subject <- function(words, options, ctx) {
  method <- command_option(options, "method")
  if (identical(method, "native")) {
    return(job_check_native_subject(words))
  }
  if (identical(method, "openneuro")) {
    return(job_check_openneuro_subject(words, options))
  }
  stop("rave job start --type=add_subject needs --method=native or --method=openneuro.", call. = FALSE)
}

# One subject for `rave subject install`: a folder or a .zip file on this
# computer (a full path, or a word that starts with ~, passed on expanded), a
# URL, or a sample subject's name, one that `rave subject samples` lists
# (sample_subject_names()). A list that cannot be read (ravecore is missing)
# is not used: `rave subject install` then decides, as add_template leaves it
# to `rave template add`. The old page's texts, and add_template's for a
# name RAVE does not offer.
job_check_native_subject <- function(words) {
  if (length(words) > 1L) {
    stop("rave job start: --method=native takes one subject.", call. = FALSE)
  }
  what <- if (length(words)) words[[1]] else ""
  if (!nzchar(what)) {
    stop("Choose a sample subject, or paste a URL, first.", call. = FALSE)
  }
  if (is_full_path(what) || startsWith(what, "~")) {
    what <- expand_own_home(what)
    if (!dir.exists(what)) {
      if (!grepl("[.]zip$", what, ignore.case = TRUE)) {
        stop(sprintf("%s is not a .zip file.", what), call. = FALSE)
      }
      if (!file.exists(what)) {
        stop(sprintf("%s is not there.", what), call. = FALSE)
      }
    }
  } else if (!grepl("^https?://[^[:space:]]+$", what, ignore.case = TRUE)) {
    if (grepl("[.]zip$", what, ignore.case = TRUE)) {
      stop(sprintf("Type the full path of the archive, starting with %s: %s", full_path_start(), what),
           call. = FALSE)
    }
    if (!plain_name(what)) {
      stop(sprintf(
        "%s is neither a sample subject nor a URL that starts with http:// or https://.", what
      ), call. = FALSE)
    }
    samples <- sample_subject_names()
    if (is.null(attr(samples, "problem")) && !what %in% samples) {
      stop(sprintf("%s is not a sample subject RAVE offers.", what), call. = FALSE)
    }
  }
  job_checked(c("subject", "install", what), paste("Add subject", what), c(Method = "native"))
}

# One OpenNeuro data set for `rave subject openneuro`, with --subjects (split
# at commas, trimmed, empty parts dropped) and --tag. The old page's texts,
# and bin/rave's for more than one accession number.
job_check_openneuro_subject <- function(words, options) {
  if (length(words) > 1L) {
    stop("rave: subject openneuro takes one accession number.", call. = FALSE)
  }
  accession <- if (length(words)) words[[1]] else ""
  if (!plain_name(accession)) {
    stop("Type the OpenNeuro data set's accession number first, for example ds000001.", call. = FALSE)
  }
  subjects <- trimws(strsplit(command_option(options, "subjects"), ",", fixed = TRUE)[[1]])
  subjects <- subjects[nzchar(subjects)]
  tag <- command_option(options, "tag")
  if (!all(plain_name(subjects)) || (nzchar(tag) && !plain_name(tag))) {
    stop(paste(
      "Subjects (separated by commas) and the version may have only letters, digits,",
      "'.', '_' and '-'."
    ), call. = FALSE)
  }
  job_checked(
    c(
      "subject", "openneuro", accession,
      if (length(subjects)) c("--subjects", paste(subjects, collapse = ",")),
      if (nzchar(tag)) c("--tag", tag)
    ),
    sprintf("Add subject %s from OpenNeuro", accession),
    c(Method = "openneuro")
  )
}
