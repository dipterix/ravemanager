# Profiles in DCF files, and profiles made by the RAVE installer
#
# A DCF profile is one record of `<section>/<key>: value` fields read with
# `read.dcf()` once its `#` comment lines are dropped, so it can be read and
# checked with base R alone. A profile with `build/root` comes from the RAVE
# installer (a "pkg profile"): it never installs or downloads anything, and its
# runtime folder is private to each account. Everything here is internal:
# `use_profile()` and the installer's `rave` command use it.

# The running R as "<major>.<minor>", for example "4.6"
running_r_minor <- function() {
  minor <- strsplit(R.version$minor, ".", fixed = TRUE)[[1]][[1]]
  sprintf("%s.%s", R.version$major, minor)
}

is_dcf_profile <- function(path) {
  grepl("\\.dcf$", path, ignore.case = TRUE)
}

# The existing profile file for a name or a path, or NA. An existing path is
# returned as given. A name without `.yaml` or `.dcf` tries `.yaml` and then
# `.dcf`, each as a path and then in `profile_root()`.
resolve_profile_path <- function(profile_name) {
  if (!is.character(profile_name) || length(profile_name) != 1 ||
      is.na(profile_name) || !nzchar(profile_name)) {
    return(NA_character_)
  }
  is_file <- function(path) {
    file.exists(path) && !dir.exists(path)
  }
  if (is_file(profile_name)) {
    return(profile_name)
  }
  candidates <- profile_name
  if (!endsWith(profile_name, ".yaml") && !endsWith(profile_name, ".dcf")) {
    candidates <- paste0(profile_name, c(".yaml", ".dcf"))
  }
  for (candidate in candidates) {
    for (path in c(candidate, file_path(profile_root(), candidate))) {
      if (is_file(path)) {
        return(path)
      }
    }
  }
  NA_character_
}

# The fields of a DCF file that must hold exactly one record, as a named
# character vector. Lines starting with `#` are comments and are dropped
# first: `read.dcf()` skips them itself only from R 4.6.0 on, and an older
# `read.dcf()` stops at them.
read_dcf_record <- function(path) {
  lines <- read_record_lines(path)
  con <- textConnection(lines[!startsWith(lines, "#")])
  on.exit(close(con), add = TRUE)
  records <- read.dcf(con)
  if (nrow(records) != 1) {
    stop(sprintf("%s must hold one record, but it holds %d", path, nrow(records)),
         call. = FALSE)
  }
  fields <- as.vector(records)
  names(fields) <- colnames(records)
  fields
}

# DCF lines for one record, written so that a plain `read.dcf()` reads every
# value back unchanged (long values are not wrapped, spaces are kept)
dcf_lines <- function(fields) {
  path <- tempfile("rave-profile-", fileext = ".dcf")
  on.exit(unlink(path), add = TRUE)
  record <- matrix(unname(fields), nrow = 1, dimnames = list(NULL, names(fields)))
  write.dcf(record, path, width = 10000, keep.white = names(fields))
  readLines(path)
}

# A profile as a nested list. In a DCF file, the field `<section>/<key>`
# becomes `config[[section]][[key]]`, `true` and `false` (any case) become
# logical values, and `<section>/ensure_templates` is split on commas. Other
# files are read as YAML, which needs the yaml package; it is never installed
# here.
read_profile <- function(path) {
  if (!is_dcf_profile(path)) {
    if (!is_installed("yaml")) {
      stop("the yaml package is not installed", call. = FALSE)
    }
    yaml <- asNamespace("yaml")
    return(yaml$read_yaml(path))
  }

  fields <- read_dcf_record(path)
  config <- list()
  for (field in names(fields)) {
    section <- sub("/.*$", "", field)
    key <- sub("^[^/]*/", "", field)
    if (!grepl("/", field, fixed = TRUE) || !nzchar(section) || !nzchar(key)) {
      stop(sprintf(
        "Field `%s` in %s must be named <section>/<key>, for example paths/data",
        field, path
      ), call. = FALSE)
    }
    value <- fields[[field]]
    if (key == "ensure_templates") {
      value <- trimws(strsplit(value, ",", fixed = TRUE)[[1]])
      value <- value[nzchar(value)]
    } else if (tolower(value) %in% c("true", "false")) {
      value <- tolower(value) == "true"
    }
    if (!is.list(config[[section]])) {
      config[[section]] <- list()
    }
    config[[section]][[key]] <- value
  }
  config
}

# The first 8 hex characters of the MD5 of a user name. The same value comes
# from `md5 -q -s <name> | cut -c1-8` on macOS.
user_md5 <- function(user) {
  path <- tempfile("rave-user-")
  on.exit(unlink(path), add = TRUE)
  writeBin(charToRaw(user), path)
  substr(unname(tools::md5sum(path)), 1, 8)
}

# `{user}` and `{user_md5}` in every `paths` value become the user name and
# `user_md5(user)`, so one profile file gives each account its own folders. On
# Windows a leading `~` becomes the account's home folder too (replace_r_home()
# says why). Other sections are left as they are.
expand_profile_paths <- function(config, user = Sys.info()[["user"]]) {
  if (!is.list(config) || !is.list(config$paths)) {
    return(config)
  }
  token <- user_md5(user)
  config$paths <- lapply(config$paths, function(value) {
    if (!is.character(value)) {
      return(value)
    }
    value <- gsub("{user_md5}", token, value, fixed = TRUE)
    replace_r_home(gsub("{user}", user, value, fixed = TRUE))
  })
  config
}

# NOTE: OS-specific
share_root_missing_message <- function(share_root) {
  if (get_os() != "linux") {
    return(paste(
      c(
        "Path `", share_root,
        "` is missing. Please create this folder first. ",
        "Make sure the folder has proper permissions. "
      ),
      collapse = ""
    ))
  }
  paste(
    c(
      "Path `", share_root,
      "` is missing. Please create this folder first. ",
      "Make sure the folder has proper permissions. ",
      "On Unix, you may achieve this via `chmod`, for example: \n\n",
      sprintf("  sudo mkdir %s\n", shQuote(share_root)),
      "  sudo groupadd raveusers\n",
      sprintf("  sudo chown root:raveusers %s\n", shQuote(share_root)),
      sprintf("  sudo chmod 2775 %s\n", shQuote(share_root)),
      "\nAlso remember to add users to user group `raveusers`\n",
      "  sudo usermod -aG raveusers alice      # add users to the group\n",
      "  sudo usermod -aG raveusers bob"
    ),
    collapse = ""
  )
}

# Every problem with a profile's fields, or an empty vector. Whether the data
# folders exist is not checked.
profile_problems <- function(config, r_minor = running_r_minor()) {
  section <- function(name) {
    value <- if (is.list(config)) config[[name]]
    if (is.list(value)) value else list()
  }
  path_problem <- function(path, name) {
    if (length(path) != 1) {
      return(sprintf("Configuration `%s` is invalid: length of the path must be one", name))
    }
    if (!is.character(path) || is.na(path) || !nzchar(path) || startsWith(path, ".")) {
      return(sprintf(
        "Configuration `%s` is invalid: the path must be a non-empty absolute path", name
      ))
    }
    character()
  }

  paths <- section("paths")
  problems <- path_problem(paths$share_root, "config.paths.share_root")
  if (!length(problems) && !dir.exists(paths$share_root)) {
    problems <- share_root_missing_message(paths$share_root)
  }
  for (key in c("runtime_root", "data", "raw", "bids")) {
    problems <- c(problems, path_problem(paths[[key]], paste0("config.paths.", key)))
  }

  library_path <- paths$library
  if (!is.null(library_path)) {
    problem <- path_problem(library_path, "config.paths.library")
    if (length(problem)) {
      problems <- c(problems, problem)
    } else if (!dir.exists(library_path)) {
      problems <- c(problems, sprintf("paths/library %s does not exist", library_path))
    } else {
      for (pkg in c("ravemanager", "rave")) {
        if (!file.exists(file.path(library_path, pkg, "DESCRIPTION"))) {
          problems <- c(problems, sprintf(
            "paths/library %s has no %s package", library_path, pkg
          ))
        }
      }
    }
  }

  # The conda environment of RAVE's Python, in any profile: one rpymat can
  # use (profile_conda()); it may be missing. Empty is the same as no field.
  conda_env <- paths$conda_env
  if (!is.null(conda_env) && !identical(conda_env, "")) {
    problem <- path_problem(conda_env, "config.paths.conda_env")
    if (length(problem)) {
      problems <- c(problems, problem)
    } else if (!identical(basename(dirname(conda_env)), "envs") ||
               !grepl("^(.+-)?rpymat-conda-env$", basename(conda_env))) {
      problems <- c(problems, sprintf(paste(
        "paths/conda_env %s is not an environment rpymat can use: it must be",
        "<conda>/envs/rpymat-conda-env or <conda>/envs/<name>-rpymat-conda-env"
      ), conda_env))
    }
  }

  # The comments folder and R's own folders (profile_r_dirs()), in any
  # profile: only the shape is checked (the folders are made when a session
  # starts). Empty is the same as no field.
  for (key in c("comments", sub("^paths/", "", r_dir_fields))) {
    folder <- paths[[key]]
    if (is.null(folder) || identical(folder, "")) {
      next
    }
    problem <- path_problem(folder, paste0("config.paths.", key))
    if (!length(problem) && !is_full_path(folder) && !is_home_path(folder)) {
      problem <- sprintf("paths/%s %s must start with %s or ~/", key, folder, full_path_start())
    }
    problems <- c(problems, problem)
  }

  build_root <- section("build")$root
  if (!is.null(build_root)) {
    # The installer's optional Python and Node.js: only the shape is checked,
    # since their folders may be missing. Other profiles keep their own conda
    # values, which may be empty.
    for (key in c("conda", "bin")) {
      if (!is.null(paths[[key]])) {
        problems <- c(problems, path_problem(paths[[key]], paste0("config.paths.", key)))
      }
    }
    env_prefix <- section("conda")$env_prefix
    if (!is.null(env_prefix) &&
        !(is.character(env_prefix) && length(env_prefix) == 1 &&
          isTRUE(grepl("^[A-Za-z0-9._-]+$", env_prefix)))) {
      problems <- c(problems, paste(
        "Configuration `config.conda.env_prefix` is invalid:",
        "use only letters, digits, `.`, `_` and `-`"
      ))
    }

    problem <- path_problem(build_root, "config.build.root")
    build_file <- file.path(build_root, "BUILD")
    if (length(problem)) {
      problems <- c(problems, problem)
    } else if (!file.exists(build_file)) {
      problems <- c(problems, sprintf("build/root %s has no BUILD file", build_root))
    } else {
      build <- tryCatch(read_dcf_record(build_file), error = function(e) e)
      build_minor <- ""
      if (is.character(build) && "RMinor" %in% names(build)) {
        build_minor <- trimws(build[["RMinor"]])
      }
      if (inherits(build, "error")) {
        problems <- c(problems, sprintf(
          "build/root %s has a BUILD file that cannot be read: %s",
          build_root, conditionMessage(build)
        ))
      } else if (!nzchar(build_minor)) {
        problems <- c(problems, sprintf("build/root %s has a BUILD file without RMinor", build_root))
      } else if (!identical(build_minor, r_minor)) {
        problems <- c(problems, sprintf(
          "this RAVE build is for R %s, but this is R %s", build_minor, r_minor
        ))
      }
    }
  }
  problems
}

# The folder a profile keeps comments in, each session's in a folder of its
# own (<folder>/<session id>, as ravedash makes it): `paths/comments`, a
# leading `~` being the account's home folder `home`; for a profile made by
# the RAVE installer (one with `build/root`) without the field,
# profile_default_comments() (R/system-helpers.R); NULL for any other
# profile, which leaves RAVE's own setting (ravepipeline's `comment_dir`) as
# it is. `config` is the profile as read_profile() gives it, its paths
# expanded. Nothing is made.
profile_comment_dir <- function(config, home = account_home()) {
  paths <- if (is.list(config) && is.list(config$paths)) config$paths else list()
  value <- paths$comments
  if (!is.character(value) || length(value) != 1 || is.na(value) || !nzchar(value)) {
    build_root <- if (is.list(config) && is.list(config$build)) config$build$root
    if (!is.character(build_root) || length(build_root) != 1 || is.na(build_root) || !nzchar(build_root)) {
      return(NULL)
    }
    value <- profile_default_comments(home)
  }
  if (is_home_path(value)) {
    if (!is.character(home) || length(home) != 1 || is.na(home) || !nzchar(home)) {
      return(NULL)
    }
    value <- paste0(home, substring(value, 2L))
  }
  file_path(value)
}

# The problems with a profile file, or an empty vector. It never installs
# anything. With `require_library = TRUE`, a profile without paths/library has
# a problem too: the installer's `rave` command needs it, while other profiles
# (YAML ones, for example) may leave it out.
check_profile <- function(profile_name, require_library = FALSE) {
  path <- resolve_profile_path(profile_name)
  if (is.na(path)) {
    return("profile not found")
  }
  config <- tryCatch(read_profile(path), error = function(e) e)
  if (inherits(config, "error")) {
    return(sprintf("profile cannot be read: %s", conditionMessage(config)))
  }
  problems <- profile_problems(expand_profile_paths(config))
  paths <- if (is.list(config) && is.list(config$paths)) config$paths else list()
  if (isTRUE(require_library) && is.null(paths[["library"]])) {
    problems <- c(
      problems,
      "paths/library is missing; a profile for the RAVE installer must name its library"
    )
  }
  problems
}

# The profile the installer's `rave` command uses: RAVE_PROFILE_PATH when it is
# set and has no problems, otherwise the installer's own profile. Both must
# name their library (paths/library). With `strict`, which the command's
# --profile option asks for (RAVE_PROFILE_STRICT=true), a RAVE_PROFILE_PATH
# with problems stops instead: the profile was named for this command.
pkg_profile_path <- function(env = Sys.getenv("RAVE_PROFILE_PATH"),
                             default = Sys.getenv("RAVE_PKG_PROFILE"),
                             strict = identical(Sys.getenv("RAVE_PROFILE_STRICT"), "true")) {
  if (length(env) == 1 && !is.na(env) && nzchar(env)) {
    problems <- check_profile(env, require_library = TRUE)
    if (!length(problems)) {
      return(resolve_profile_path(env))
    }
    if (isTRUE(strict)) {
      stop(paste(c(
        sprintf("The profile given with --profile has problems: %s", env),
        sprintf("  - %s", problems),
        "Fix it, or leave --profile out to use the RAVE installer's profile."
      ), collapse = "\n"), call. = FALSE)
    }
    warning(paste(c(
      sprintf("RAVE_PROFILE_PATH is invalid: %s", env),
      sprintf("  - %s", problems),
      sprintf("Using the RAVE installer's profile instead: %s", default)
    ), collapse = "\n"), call. = FALSE)
  }
  problems <- check_profile(default, require_library = TRUE)
  if (length(problems)) {
    stop(paste(c(
      sprintf("The RAVE installer's profile has problems: %s", default),
      sprintf("  - %s", problems),
      paste(
        "Ask an administrator to fix it.",
        "Deleting it and running the RAVE installer again makes a new one."
      )
    ), collapse = "\n"), call. = FALSE)
  }
  resolve_profile_path(default)
}

# The environment variables the installer's `rave` command gets from a
# profile, such as the one pkg_profile_path() picks: what `use_profile()` sets
# with the arguments `rave` passes (set_config_dir = FALSE and set_cache_dir =
# FALSE), as a named character vector where NA means unset. `rave run` gives
# them to the program it runs. It reads the profile and changes nothing.
pkg_profile_env <- function(path) {
  path <- normalize_path(path, mustWork = TRUE)
  user <- profile_user()
  config <- validate_profile(expand_profile_paths(read_profile(path), user = user))
  profile_env(
    config, profile_name = path, set_config_dir = FALSE, set_cache_dir = FALSE, user = user
  )
}

# For `rave run`: writes `env` (from pkg_profile_env()) to `con`, by default
# this process's standard output, as records that each end with a NUL byte:
# "NAME=value" sets a variable and a bare "NAME" unsets it. The last record is
# RAVE_RUN_END, so `rave run` can tell a complete list from one an error cut
# short. `con` may also be the path of a file, which is what `rave` gives on
# Windows: R there cannot write NUL bytes to its standard output.
write_env_records <- function(env, con = NULL) {
  if (is.null(con)) {
    con <- file("/dev/stdout", open = "wb", raw = TRUE)
    on.exit(close(con), add = TRUE)
  } else if (is.character(con)) {
    con <- file(con, open = "wb")
    on.exit(close(con), add = TRUE)
  }
  records <- ifelse(is.na(env), names(env), paste0(names(env), "=", env))
  for (record in c(records, "RAVE_RUN_END")) {
    writeBin(c(charToRaw(enc2utf8(record)), as.raw(0L)), con)
  }
  invisible(records)
}

# Packages validate_python() checks that configure_python() never installs
# (ANTsPyNet comes with rave-ants, later), so a complete environment lacks them
python_unshipped_packages <- c("nipy", "antspynet")

# The message for an account whose applied profile has no Python environment
no_pkg_python_message <- paste0(
  "Python for RAVE isn't installed. Run the RAVE installer again ",
  "and keep \"Python for RAVE\" ticked."
)

# The message when conda is asked to install into a Python environment that
# has no conda, as the RAVE installer's on Linux
no_conda_python_message <- paste(
  "This RAVE installation has no conda.",
  "Install Python packages from PyPI with rave install pip-<name>."
)

# Whether the Python environment folder `environment` is a conda environment:
# conda keeps its record in conda-meta. The RAVE installer's environment on
# Linux has none, since it has no conda; this works the same on every system.
is_conda_environment <- function(environment) {
  dir.exists(file.path(environment, "conda-meta"))
}

# Installs the Python packages `packages` into `environment` with the
# environment's own pip: `<environment>/bin/python -m pip install [-c
# <constraints>] <packages>`, with the Python that conda_env_python() names.
# This is for an environment without conda, since rpymat's add_packages()
# runs reticulate's conda_install(), which needs a conda program. `pins`
# (python_pins()) go into a constraints file (-c). Stops when pip fails.
pip_install_packages <- function(environment, packages, pins = character()) {
  args <- c("-m", "pip", "install")
  if (length(pins)) {
    constraints <- tempfile("rave-pip-constraints-", fileext = ".txt")
    on.exit(unlink(constraints), add = TRUE)
    writeLines(pins, constraints)
    args <- c(args, "-c", constraints)
  }
  status <- system2(conda_env_python(environment), shQuote(c(args, packages)))
  if (!identical(as.integer(status), 0L)) {
    stop(sprintf(
      "pip could not install %s into %s (it ended with status %s).",
      paste(packages, collapse = ", "), environment, status
    ), call. = FALSE)
  }
  invisible(packages)
}

# The folder of the Python environment the applied profile names (rpymat's
# `env_path()`, once the profile has set R_RPYMAT_CONDA_EXE), or "" when there
# is none or its folder is missing. It looks, and changes nothing.
pkg_python_environment <- function() {
  environment <- ""
  if (nzchar(Sys.getenv("R_RPYMAT_CONDA_EXE")) && is_installed("rpymat")) {
    environment <- asNamespace("rpymat")$env_path()
  }
  if (!nzchar(environment) || !dir.exists(environment)) {
    return("")
  }
  file_path(environment)
}

# Where the profile at `path` keeps what `rave install` and `rave update`
# change, and what RAVE downloads for it, as c(library = <its R library>,
# python = <its Python environment, "" when it has none or its folder is
# missing>, data = <its R data folder, R_USER_DATA_DIR, where RAVE keeps the
# pipelines and rpyANTs the ANTs templates>, conda_env = <the folder of the
# conda environment the profile names (profile_conda()), there or not; ""
# when it names none>, config = <R's config folder with the profile: RAVE's
# settings>, cache = <R's cache folder with it: the snippets>), with every
# link in the library and the environments resolved. The config and cache
# folders are the ones the profile names, else the account's own. The
# profile's variables are applied only while it looks, and put back after;
# no folder is made. A profile that cannot be used is an error
# (pkg_profile_env()).
profile_targets <- function(path) {
  path <- normalize_path(path, mustWork = TRUE)
  env <- pkg_profile_env(path)
  config <- expand_profile_paths(read_profile(path), user = profile_user())
  named <- profile_conda(config, path)$environment
  if (nzchar(named)) {
    named <- normalizePath(named, winslash = "/", mustWork = FALSE)
  }
  old <- Sys.getenv(names(env), unset = NA, names = TRUE)
  on.exit(apply_env(old), add = TRUE)
  apply_env(env)
  environment <- pkg_python_environment()
  if (nzchar(environment)) {
    environment <- normalizePath(environment, winslash = "/", mustWork = FALSE)
  }
  c(
    library = unname(env[["RAVE_LIB_PATH"]]), python = environment,
    data = unname(env[["R_USER_DATA_DIR"]]), conda_env = named,
    config = current_r_dir("config"), cache = current_r_dir("cache")
  )
}

# For the installer's `rave install` and `rave update`, in an R process of its
# own: where the profile pkg_profile_path() picks has them install
# (profile_targets()). It prints three lines to standard output:
# RAVE_TARGET_LIBRARY=<the profile's library>, RAVE_TARGET_PYTHON=<its Python
# environment, or nothing when it has none> and RAVE_TARGET_END; `rave` tells
# from them whether the targets are the ones every account shares. Warnings
# are left out, since the command's own R process gives them; a profile that
# cannot be used is an error. With `python = TRUE` (Python packages are to be
# installed), a profile without a Python environment says so and prints
# nothing. Returns the exit status for R: 0, or 3 for no Python, as `rave
# install` uses it. The `rave` command (installer/cli) calls it by name, as
# ravemanager:::pkg_install_targets(python = <TRUE or FALSE>): keep its name,
# its argument and what it prints stable (see R/cli-session-commands.R).
pkg_install_targets <- function(python = FALSE) {
  targets <- profile_targets(suppressWarnings(pkg_profile_path()))
  if (!nzchar(targets[["python"]]) && isTRUE(python)) {
    message(no_pkg_python_message)
    return(3L)
  }
  cat(
    sprintf("RAVE_TARGET_LIBRARY=%s\n", targets[["library"]]),
    sprintf("RAVE_TARGET_PYTHON=%s\n", targets[["python"]]),
    "RAVE_TARGET_END\n",
    sep = ""
  )
  0L
}

# An error `rave install` reports as it is, without a line that blames the
# package names or the internet (the Python environment is the problem)
python_problem <- function(message) {
  structure(class = c("rave_python_problem", "error", "condition"),
            list(message = message, call = NULL))
}

# The numpy and scipy versions already in a Python environment, as specs that
# `method` understands: "numpy=<v>" for conda, "numpy==<v>" for pip. Only
# installed names get a pin. Each method reads its own record: conda's is the
# file names in <environment>/conda-meta (numpy-<version>-<build>.json), pip's
# is `python -m pip list --format=freeze`. They can differ (pip may have put
# its own scipy over conda's), and a pin from the wrong one would make conda
# replace scipy, or pip downgrade it. Pinning keeps `rave install py-<name>`
# from changing the two packages every account shares. It stops (a
# `rave_python_problem`) when the record cannot be read, since no pins would
# let the installer replace them: an environment without its Python (conda
# would rebuild it online), without conda-meta (conda), or a `pip list` that
# fails (pip). No pins come back only when the record was read and lists
# neither package.
python_pins <- function(environment, method = c("conda", "pip")) {
  method <- match.arg(method)
  names <- c("numpy", "scipy")
  versions <- stats::setNames(rep(NA_character_, length(names)), names)
  cannot_read <- function(what) {
    python_problem(sprintf(
      "Python for RAVE's environment %s cannot be read (%s). Run the RAVE installer again.",
      environment, what
    ))
  }
  python <- conda_env_python(environment)
  if (!file.exists(python)) {
    stop(cannot_read(sprintf("there is no %s", substring(python, nchar(environment) + 2L))))
  }
  if (method == "conda") {
    meta <- file.path(environment, "conda-meta")
    if (!dir.exists(meta)) {
      stop(cannot_read("there is no conda-meta folder"))
    }
    files <- list.files(meta, pattern = "\\.json$")
    for (name in names) {
      pattern <- sprintf("^%s-([^-]+)-[^-]+\\.json$", name)
      found <- sub(pattern, "\\1", files[grepl(pattern, files)])
      if (length(found)) {
        versions[[name]] <- found[[length(found)]]
      }
    }
    operator <- "="
  } else {
    lines <- suppressWarnings(tryCatch(
      system2(python, c("-m", "pip", "list", "--format=freeze"), stdout = TRUE, stderr = FALSE),
      error = function(e) NULL
    ))
    if (is.null(lines) || !is.null(attr(lines, "status"))) {
      stop(cannot_read("`python -m pip list` failed"))
    }
    lines <- trimws(lines)
    for (name in names) {
      pattern <- sprintf("^%s==(.+)$", name)
      found <- sub(pattern, "\\1", lines[grepl(pattern, lines, ignore.case = TRUE)],
                   ignore.case = TRUE)
      if (length(found)) {
        versions[[name]] <- found[[1]]
      }
    }
    operator <- "=="
  }
  versions <- versions[!is.na(versions)]
  if (!length(versions)) {
    return(character())
  }
  paste0(names(versions), operator, versions)
}

# A path as reticulate writes it into a pip command line: quoted only when it
# has a character outside letters, digits and `/._-`
quote_pip_path <- function(path) {
  if (grepl("[^[:alnum:]/._-]", path)) shQuote(path) else path
}

# rpymat's add_packages(), a seam for tests
rpymat_add_packages <- function(packages, ...) {
  asNamespace("rpymat")$add_packages(packages, ...)
}

# Installs Python packages into the applied profile's Python environment with
# `method` ("conda" or "pip"), as add_py_package() does, but never changes the
# numpy or scipy already there: conda gets their versions as extra specs, pip a
# constraints file (-c). A package that needs other versions fails to install,
# which is the intended outcome. Stops when the profile has no Python. In an
# environment without conda (the RAVE installer's on Linux), conda stops with
# a message, and pip is the environment's own (pip_install_packages()).
install_py_packages <- function(packages, method = c("conda", "pip")) {
  method <- match.arg(method)
  environment <- pkg_python_environment()
  if (!nzchar(environment)) {
    stop(python_problem(no_pkg_python_message))
  }
  if (!is_conda_environment(environment)) {
    if (method == "conda") {
      stop(python_problem(no_conda_python_message))
    }
    return(invisible(pip_install_packages(environment, packages, python_pins(environment, "pip"))))
  }
  pins <- python_pins(environment, method)
  if (method == "conda") {
    return(invisible(rpymat_add_packages(c(packages, pins))))
  }
  if (!length(pins)) {
    return(invisible(rpymat_add_packages(packages, pip = TRUE)))
  }
  constraints <- tempfile("rave-pip-constraints-", fileext = ".txt")
  on.exit(unlink(constraints), add = TRUE)
  writeLines(pins, constraints)
  invisible(rpymat_add_packages(
    packages, pip = TRUE, pip_options = c("-c", quote_pip_path(constraints))
  ))
}

# For `rave configure python`, once use_profile() has applied the RAVE
# installer's profile: checks the installer's Python offline with
# validate_python(), then says whether it works. Returns TRUE when it does.
# Without the installer's Python it says so and never calls validate_python(),
# which would try to make an environment online.
check_pkg_python <- function() {
  environment <- pkg_python_environment()
  if (!nzchar(environment)) {
    message(no_pkg_python_message)
    return(FALSE)
  }

  broken <- setdiff(validate_python(), python_unshipped_packages)
  if (length(broken)) {
    message(sprintf(
      "Python for RAVE is incomplete: %s cannot be imported. Run the RAVE installer again.",
      paste(broken, collapse = ", ")
    ))
    return(FALSE)
  }

  python <- conda_env_python(environment)
  version <- suppressWarnings(tryCatch(
    system2(python, "--version", stdout = TRUE, stderr = TRUE)[[1]],
    error = function(e) "Python"
  ))
  cat(sprintf("Python for RAVE works: %s in %s\n", version, environment))
  TRUE
}

# Adds the fields of `template` that `target` lacks to the end of `target`.
# Existing lines, values and comments are kept, and nothing is written when no
# field is missing. Returns the names of the fields added, invisibly.
merge_profile_fields <- function(template, target) {
  template_fields <- read_dcf_record(template)
  target_fields <- read_dcf_record(target)
  missing <- setdiff(names(template_fields), names(target_fields))
  if (!length(missing)) {
    return(invisible(character()))
  }

  original <- readBin(target, "raw", n = file.size(target))
  lines <- readLines(target, warn = FALSE)
  # A blank line would start a second record
  while (length(lines) && !nzchar(trimws(lines[[length(lines)]]))) {
    lines <- lines[-length(lines)]
  }
  writeLines(c(lines, dcf_lines(template_fields[missing])), target)

  merged <- tryCatch(read_dcf_record(target), error = function(e) NULL)
  if (!identical(merged[names(target_fields)], target_fields) ||
      !identical(merged[missing], template_fields[missing])) {
    writeBin(original, target)
    stop(sprintf(
      "Could not add %s to %s; the file is unchanged",
      paste(missing, collapse = ", "), target
    ), call. = FALSE)
  }
  invisible(missing)
}

# Whether a folder belongs to this account, is not a link, and has mode 700
# The runtime folder to use. A missing folder is made with mode 0775 (less the
# umask). A folder that cannot be made or written to is not used: RAVE warns
# and uses `fallback`, which is made with its parent folders (on Linux the
# account's own folder in /tmp, account_temp_dir()). Nothing else is checked:
# who owns the folder, its mode, and whether it is a link are left alone (the
# maintainer's call).
ensure_runtime_dir <- function(path, fallback = file.path(account_temp_dir(), "rave-runtime")) {
  if (!dir.exists(path)) {
    dir.create(path, showWarnings = FALSE, recursive = TRUE, mode = "0775")
  }
  if (dir.exists(path) && file.access(path, 2L) == 0L) {
    return(path)
  }
  if (dir.exists(path)) {
    template <- "RAVE's runtime folder %s cannot be written to; using %s instead."
  } else {
    template <- "RAVE's runtime folder %s cannot be created; using %s instead."
  }
  warning(sprintf(template, path, fallback), call. = FALSE)
  if (!dir.exists(fallback)) {
    dir.create(fallback, showWarnings = FALSE, recursive = TRUE, mode = "0775")
  }
  fallback
}

# The shared snippet folder of a RAVE installer's build, among the files that
# every account using that RAVE shares and may write (shared_files_root()).
# `build_root` is the build's folder, or `<root>/current`, which links to it.
shared_snippet_dir <- function(build_root) {
  file.path(shared_files_root(build_root), "UserPreferences", "shared", "data", "R", "raveio", "rave-gists-main")
}

# The snippet folder of this R, where ravepipeline keeps the snippets: in R's
# cache folder as it is now, the applied profile's (paths/r_user_cache) or
# the account's own
account_snippet_dir <- function() {
  file.path(tools::R_user_dir("raveio", which = "cache"), "rave-gists-main")
}

# Makes `link` a link to the folder `target` (link_folder(), in
# R/system-helpers.R), making its parent folder when missing. A link already
# there is replaced in one step: when two first starts link at once, the
# second replaces the first's link. Anything else at `link`, a folder or a
# file, is never replaced: an error (and no temporary link is left). Returns
# `link`, invisibly.
link_shared_dir <- function(target, link) {
  existing <- read_folder_link(link)
  if (file.exists(link) && !(!is.na(existing) && nzchar(existing))) {
    stop(sprintf("%s is there and is not a link", link), call. = FALSE)
  }
  dir.create(dirname(link), showWarnings = FALSE, recursive = TRUE)
  link_folder(target, link)
}

# Per-account set-up for a RAVE installer's build, when this account has no
# snippets yet: link `snippet_dir` to the shared snippet folder (`shared_dir`,
# in the root next to the build, writable by every account), or, when there is
# none, unpack the archive the build ships. With `link = FALSE` no link is
# made, and the archive is unpacked: for a snippet folder in the account's
# own R cache folder, which plain R uses too. A folder or link that is there
# is kept. Returns the actions taken, invisibly.
seed_build_profile <- function(build_root, snippet_dir,
                               shared_dir = shared_snippet_dir(build_root),
                               install_snippet = function(path) {
                                 ravepipeline <- asNamespace("ravepipeline")
                                 ravepipeline$install_snippet(path)
                               },
                               link = TRUE) {
  actions <- character()
  snippets <- file.path(build_root, "share", "rave-gists.zip")
  # A link to a folder that is gone does not "exist", but is the account's
  target <- read_folder_link(snippet_dir)
  has_own <- dir.exists(snippet_dir) || (!is.na(target) && nzchar(target))
  if (has_own) {
    return(invisible(actions))
  }
  if (isTRUE(link) && dir.exists(shared_dir)) {
    tryCatch({
      link_shared_dir(shared_dir, snippet_dir)
      actions <- c(actions, sprintf("linked %s to %s", snippet_dir, shared_dir))
    }, error = function(e) {
      warning(sprintf(
        "RAVE's snippets could not be linked from %s to %s: %s", snippet_dir, shared_dir,
        conditionMessage(e)
      ), call. = FALSE)
    })
  } else if (file.exists(snippets)) {
    tryCatch({
      install_snippet(snippets)
      actions <- c(actions, sprintf("unpacked %s into %s", snippets, snippet_dir))
    }, error = function(e) {
      warning(sprintf(
        "RAVE's snippets could not be unpacked from %s: %s", snippets, conditionMessage(e)
      ), call. = FALSE)
    })
  }
  invisible(actions)
}

# YAEL's templates for a profile with its own R data folder. rpyANTs keeps
# them in `<R's data folder>/R/rpyANTs` and has no setting for another
# folder, so when the profile's data folder `data_dir` has no `R/rpyANTs`,
# it gets a link to the one every account shares (in `shared_data`), and the
# templates are not downloaded again. Nothing is done when the data folder
# is the shared one, when it is the account's own R data folder `own_data`
# (a RAVE installed without the installer keeps its templates there), when
# `R/rpyANTs` is there (a folder, a file or a link), or when the shared
# folder has none. A link that cannot be made is a warning. Returns whether
# a link was made, invisibly.
link_shared_ants <- function(data_dir, shared_data, own_data = account_r_dir("data")) {
  if (same_folder(data_dir, shared_data) || same_folder(data_dir, own_data)) {
    return(invisible(FALSE))
  }
  link <- file.path(data_dir, "R", "rpyANTs")
  target <- file.path(shared_data, "R", "rpyANTs")
  existing <- read_folder_link(link)
  if (file.exists(link) || (!is.na(existing) && nzchar(existing)) || !dir.exists(target)) {
    return(invisible(FALSE))
  }
  made <- tryCatch({
    link_shared_dir(target, link)
    TRUE
  }, error = function(e) {
    warning(sprintf(
      "YAEL's templates could not be linked from %s to %s: %s", link, target, conditionMessage(e)
    ), call. = FALSE)
    FALSE
  })
  invisible(made)
}

# Makes this account's snippet folder a link to the shared one, the folder
# seed_build_profile() links a first start to (`rave snippets use-shared`).
# What the account has there of its own (a folder, a file, or a link to another
# folder) is kept, renamed
# rave-gists-main.own-<YYYYMMDD-HHMMSS> in the same folder, and never
# deleted. A missing folder, or a link to a folder that is gone, is replaced
# by the link; a link to the shared folder is left as it is. Stops, changing
# nothing, when the shared folder is not there. Says what it did, and returns
# c(action, kept) invisibly: `action` is "already" or "linked", `kept` the
# path of what was kept (NA when nothing was).
use_shared_snippets <- function(build_root, snippet_dir = account_snippet_dir(),
                                shared_dir = shared_snippet_dir(build_root)) {
  if (!dir.exists(shared_dir)) {
    stop(sprintf(paste(
      "The shared snippet folder %s is not there, so your snippet folder %s is left as it is.",
      "Running the RAVE installer again puts the shared folder back."
    ), shared_dir, snippet_dir), call. = FALSE)
  }
  is_link <- function(path) {
    target <- read_folder_link(path)
    !is.na(target) && nzchar(target)
  }
  there <- file.exists(snippet_dir) && !is_dead_link(snippet_dir)
  if (there &&
      identical(file_key(snippet_dir), file_key(shared_dir))) {
    message(sprintf(
      "Your snippet folder %s already links to the shared snippet folder %s.", snippet_dir, shared_dir
    ))
    return(invisible(c(action = "already", kept = NA_character_)))
  }

  kept <- NA_character_
  if (there) {
    name <- sprintf("%s.own-%s", basename(snippet_dir), format(Sys.time(), "%Y%m%d-%H%M%S"))
    kept <- file.path(dirname(snippet_dir), name)
    n <- 1L
    while (file.exists(kept) || is_link(kept)) {
      n <- n + 1L
      kept <- file.path(dirname(snippet_dir), sprintf("%s-%d", name, n))
    }
    if (!isTRUE(suppressWarnings(replace_file(snippet_dir, kept)))) {
      stop(sprintf(
        "Your snippet folder %s could not be renamed to %s, so it is left as it is.", snippet_dir, kept
      ), call. = FALSE)
    }
  }
  tryCatch(
    link_shared_dir(shared_dir, snippet_dir),
    error = function(e) {
      # What was kept goes back
      if (!is.na(kept)) {
        replace_file(kept, snippet_dir)
      }
      stop(sprintf(
        "Your snippet folder %s could not be linked to the shared snippet folder %s: %s",
        snippet_dir, shared_dir, conditionMessage(e)
      ), call. = FALSE)
    }
  )
  message(sprintf(
    "Your snippet folder %s now links to the shared snippet folder %s.%s", snippet_dir, shared_dir,
    if (is.na(kept)) "" else sprintf(" Your own snippets are kept in %s.", kept)
  ))
  invisible(c(action = "linked", kept = kept))
}

# Loaded namespaces whose folder is in neither `lib` nor R's own library, as
# package = library. A package folder that `lib` links to counts as in `lib`.
foreign_namespaces <- function(lib) {
  libraries <- c(lib, .Library)
  found <- character()
  for (pkg in sort(loadedNamespaces())) {
    path <- tryCatch(getNamespaceInfo(pkg, "path"), error = function(e) "")
    if (length(path) != 1 || !nzchar(path)) {
      next
    }
    path <- real_path(path)
    if (!path_key(path) %in% file_key(file.path(libraries, pkg))) {
      found[[pkg]] <- dirname(path)
    }
  }
  found
}

warn_foreign_namespaces <- function(lib) {
  found <- foreign_namespaces(lib)
  if (length(found)) {
    warning(paste0(
      "Loaded before RAVE's profile, from outside RAVE's library (a line in ~/.Rprofile?): ",
      paste(sprintf("%s (%s)", names(found), found), collapse = ", ")
    ), call. = FALSE)
  }
  invisible(found)
}
