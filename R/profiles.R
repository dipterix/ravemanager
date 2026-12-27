# module load miniconda
# Sys.setenv("R_RPYMAT_CONDA_EXE" = Sys.which("conda"))

# Sys.setenv("R_RPYMAT_CONDA_PREFIX" = conda_env_path)
# ravemanager::configure_python()

normalize_path <- function(path, ...) {
  single_slashes(normalizePath(path = path, ...))
}

file_path <- function(...) {
  single_slashes(file.path(...))
}

default_config_home <- function() {
  p <- Sys.getenv("XDG_CONFIG_HOME")
  if (nzchar(p)) { return(p) }

  path <- switch(get_os(),
    "windows" = {
      file.path(Sys.getenv("APPDATA"), "R", "config")
    },
    "darwin" = {
      file.path("~", "Library", "Preferences", "org.R-project.R")
    },
    {
      file.path("~", ".config")
    }
  )
  normalize_path(path, mustWork = FALSE)
}

shared_profile <- function(python = "", share_root = NA) {

  if (is_installed("rpymat")) {
    conda_bin <- asNamespace("rpymat")$conda_bin()
  } else {
    conda_bin <- Sys.which("conda")
  }

  if (is_installed("rpymat")) {
    quarto_bin <- asNamespace("quarto")$quarto_path()
  } else {
    quarto_bin <- Sys.which("quarto")
  }

  if (is.na(share_root)) {
    share_root <- switch(
      get_os(),
      "darwin" = "/Users/Shared/RAVE",
      "windows" = {
        file_path(Sys.getenv("PUBLIC", "C:/Users/Public"), "RAVE")
      },
      {
        if (is_installed("ravepipeline")) {
          share_root <- dirname(asNamespace("ravepipeline")$raveio_getopt("data_dir"))
        } else {
          share_root <- "~/rave_data/"
        }
      }
    )
  }

  config <- list(
    paths = list(
      profile_root = profile_root(),
      share_root = file_path(share_root),
      runtime_root = file_path(share_root, "data", "cache_dir"),
      data = file_path(share_root, "data", "data_dir"),
      raw = file_path(share_root, "data", "raw_dir"),
      bids = file_path(share_root, "data", "bids_dir"),

      conda = file_path(conda_bin),
      quarto = file_path(quarto_bin)
    ),
    conda = list(
      python = python
    ),
    shidashi = list(
      chat_provider = NULL,
      chat_base_url = NULL
    ),
    threeBrain = list(
      ensure_templates = c(
        "cvs_avg35_inMNI152",
        "fsaverage",
        "N27"
      )
    ),
    rpyANTs = list(
      ensure_templates = c(
        "mni_icbm152_nlin_asym_09a",
        "mni_icbm152_nlin_asym_09b",
        "mni_icbm152_nlin_asym_09c"
      )
    )
  )

  return(config)
}

profile_root <- function(check = FALSE) {
  path <- file_path(default_config_home(), "R", "ravemanager", "profiles")
  if (check) {
    dir_create2(path)
    path <- normalize_path(path)
  }
  path
}

#' @name rave-profile
#' @title Make a profile allowing portable `RAVE` configurations
#' @param profile profile configurations
#' @param profile_name name of the profile; `use_profile` also accepts the
#' path to a profile file, and for a name without an extension it looks for
#' the `.yaml` file first, then the `.dcf` file
#' @param auto_install whether to automatically install RAVE with the
#' profile; default is `TRUE`
#'
#' @examples
#' \dontrun{
#'
#' # Make a template profile first. You may edit this profile
#' # to redirect paths to shared drive, SSD etc.
#' # Make sure you have the write permissions
#'
#' make_profile()
#'
#' # Test and install the profile
#' use_profile()
#'
#' # Edit in your .Rprofile via `usethis::edit_r_profile()`
#' # add this line
#' ravemanager::use_profile(auto_install = FALSE)
#'
#' }
#'
#' @export
make_profile <- function(profile = shared_profile(), profile_name = "default") {
  if (!endsWith(profile_name, ".yaml")) {
    profile_name <- sprintf("%s.yaml", profile_name)
  }
  profile_path <- file_path(profile_root(check = TRUE), profile_name)
  if (!is_installed("yaml")) {
    add_r_package("yaml")
  }

  yaml <- asNamespace("yaml")
  yaml$write_yaml(profile, profile_path)
  profile_path
}

validate_profile <- function(config) {
  # The rules and messages are in `profile_problems()` (R/profile-pkg.R)
  problems <- profile_problems(config)
  if (length(problems)) {
    stop(paste(problems, collapse = "\n"), call. = FALSE)
  }
  config
}

# The account name a profile's `{user}` stands for, or "shared"
profile_user <- function() {
  user <- Sys.info()[["user"]]
  if (!length(user) || is.na(user) || !nzchar(user)) {
    user <- "shared"
  }
  user
}

# The folder of the conda environment rpymat uses for the value `prefix` of
# R_RPYMAT_CONDA_PREFIX: rpymat (0.1.9) reads it as `<folder>/<name>` and
# names the environment `<folder>/<name>-rpymat-conda-env`
rpymat_env_folder <- function(prefix) {
  file.path(dirname(prefix), paste0(basename(prefix), "-rpymat-conda-env"))
}

# The conda a profile gives RAVE's Python, as list(exe, prefix, environment):
# the values of rpymat's R_RPYMAT_CONDA_EXE and R_RPYMAT_CONDA_PREFIX (NA
# means unset), and the folder of the conda environment the profile names,
# whether it is there or not ("" when it names none). `config` and
# `profile_name` are as in profile_env(). It changes nothing.
#
# `paths/conda_env`, in any profile, names the environment itself,
# `<conda>/envs/<name>`, and its conda is the one it is in: the first of its
# places (conda_programs(): `<conda>/condabin/conda`, then `<conda>/bin/conda`)
# that is there, else the first.
# rpymat cannot take the environment's folder as it is: without
# R_RPYMAT_CONDA_PREFIX, rpymat::env_path() is `rpymat-conda-env` in the
# `envs` folder of R_RPYMAT_CONDA_EXE's conda, and with it,
# rpymat_env_folder(<prefix>). So `rpymat-conda-env` gets no prefix, and
# `<name>-rpymat-conda-env` the prefix `<conda>/envs/<name>`;
# profile_problems() refuses other names. Without `paths/conda_env`, a
# profile made by the RAVE installer (one with `build/root`) uses the conda
# that `paths/conda` names, either conda's folder or its program, with the
# environment `<conda>/envs/<env prefix>-rpymat-conda-env`; without that
# program, rpymat's variables are unset, so rpymat uses the account's own
# conda (the environment named is still the one the installer would have
# made). Other profiles take conda from `paths/conda` (the program), PATH or
# the usual places, with the environment under `share_root`. The
# environment's prefix comes from the profile's file name, except in an
# installer's profile that has `conda/env_prefix`.
profile_conda <- function(config, profile_name) {
  is_string <- function(x) {
    is.character(x) && length(x) == 1 && !is.na(x) && nzchar(x)
  }
  paths <- config$paths

  if (is_string(paths$conda_env)) {
    environment <- paths$conda_env
    exe <- conda_programs(dirname(dirname(environment)))
    exe <- c(exe[file.exists(exe)], exe)[[1]]
    prefix <- NA_character_
    if (!identical(basename(environment), "rpymat-conda-env")) {
      prefix <- file.path(dirname(environment), sub("-rpymat-conda-env$", "", basename(environment)))
    }
    return(list(exe = exe, prefix = prefix, environment = environment))
  }

  is_build_profile <- is.list(config$build) && length(config$build$root) > 0
  env_prefix <- if (is.list(config$conda)) config$conda$env_prefix
  if (!is_build_profile || !is_string(env_prefix)) {
    env_prefix <- gsub("-", "", gsub("\\.(yaml|dcf)$", "", tolower(basename(profile_name))))
  }

  if (is_build_profile) {
    conda <- list(exe = NA_character_, prefix = NA_character_, environment = "")
    # The paths stay as the profile writes them
    if (is_string(paths$conda)) {
      program <- paths$conda
      # A path that is not there is taken for conda's folder, unless it is in
      # a folder conda keeps its program in (`condabin`, or `bin` on macOS)
      program_folders <- basename(dirname(conda_programs("conda")))
      if (dir.exists(program) ||
          (!file.exists(program) && !(path_key(basename(dirname(program))) %in% path_key(program_folders)))) {
        program <- conda_programs(program)[[1]]
      }
      prefix <- file.path(dirname(dirname(program)), "envs", env_prefix)
      conda$environment <- rpymat_env_folder(prefix)
      if (file.exists(program) && !dir.exists(program)) {
        conda$exe <- program
        conda$prefix <- prefix
      }
    }
    return(conda)
  }

  exe <- paths$conda
  if (length(exe) != 1 || is.na(exe) || !nzchar(exe)) {
    exe <- Sys.which("conda")

    if (!nzchar(exe)) {
      exe <- "/opt/homebrew/anaconda3/bin/conda"
      if (!file.exists(exe)) {
        exe <- conda_programs(file.path(tools::R_user_dir("rpymat", which = "data"), "miniconda"))[[1]]
      }
    }
  }
  rave_root <- normalize_path(paths$share_root, mustWork = FALSE)
  r_data_path <- normalize_path(file_path(rave_root, "UserPreferences", "shared", "data"), mustWork = FALSE)
  prefix <- file.path(r_data_path, "r-rpymat", "miniconda", "envs", env_prefix)
  prefix <- normalize_path(prefix, winslash = "/", mustWork = FALSE)
  prefix <- gsub("[/]{0,}$", "", prefix)
  list(exe = exe, prefix = prefix, environment = rpymat_env_folder(prefix))
}

# ---- R's own folders (tools::R_user_dir()) ------------------------------------
#
# R keeps each package's files in `<folder>/R/<package>`, in three folders:
# data (RAVE's pipelines and modules), config (RAVE's settings, saved
# preferences and module registries) and cache (the snippets). A profile may
# name each of them: the fields paths/r_user_data, paths/r_user_config and
# paths/r_user_cache.

# The variables that tell R where the three folders are
r_dir_variables <- c(data = "R_USER_DATA_DIR", config = "R_USER_CONFIG_DIR", cache = "R_USER_CACHE_DIR")

# The profile fields that name them
r_dir_fields <- c(data = "paths/r_user_data", config = "paths/r_user_config", cache = "paths/r_user_cache")

# The variable in which profile_env() notes the folder a profile gave R: with
# it, a folder a profile gave can be told from the account's own
r_dir_note <- function(kind) {
  paste0("RAVE_PROFILE_", r_dir_variables[[kind]])
}

# `value` with a leading `~` replaced by the account's home folder `home`;
# "" when it starts with `~` and there is no home folder
expand_home <- function(value, home = account_home()) {
  if (is_home_path(value)) {
    if (!is.character(home) || length(home) != 1 || is.na(home) || !nzchar(home)) {
      return("")
    }
    value <- paste0(home, substring(value, 2L))
  }
  value
}

# The folder every account shares for R's data under a profile's root:
# `<share_root>/UserPreferences/shared/data`. The template brains are always
# in it (in R/threeBrain), whatever R's data folder is.
shared_data_dir <- function(share_root) {
  rave_root <- normalize_path(share_root, mustWork = FALSE)
  normalize_path(file_path(rave_root, "UserPreferences", "shared", "data"), mustWork = FALSE)
}

# The folders a profile names for R's own files, as c(data =, config =,
# cache =): its fields paths/r_user_data, paths/r_user_config and
# paths/r_user_cache, a leading `~` being the account's home folder `home`.
# "" for a field that is missing or empty. `config` is the profile as
# read_profile() gives it, its paths expanded. Nothing is made.
profile_r_dirs <- function(config, home = account_home()) {
  paths <- if (is.list(config) && is.list(config$paths)) config$paths else list()
  vapply(r_dir_fields, function(field) {
    value <- paths[[sub("^paths/", "", field)]]
    if (!is.character(value) || length(value) != 1 || is.na(value) || !nzchar(value)) {
      return("")
    }
    value <- expand_home(value, home)
    if (nzchar(value)) file_path(value) else ""
  }, "")
}

# Whether the folder R now has for `kind` ("data", "config" or "cache") is
# one an applied profile gave it: the variable holds what profile_env() noted
profile_gave_r_dir <- function(kind) {
  noted <- Sys.getenv(r_dir_note(kind))
  nzchar(noted) && identical(Sys.getenv(r_dir_variables[[kind]]), noted)
}

# The folder R has now for one kind of its files ("data", "config" or
# "cache"): the one tools::R_user_dir() puts `R/<package>` in
current_r_dir <- function(kind) {
  dirname(dirname(tools::R_user_dir("ravemanager", which = kind)))
}

# R's own folder of one kind ("data", "config" or "cache") for this account:
# the folder R has when no profile is applied, as plain R has it. A folder an
# applied profile gave R (in this R, or in the shell of `rave run`) does not
# count: R is asked without it.
account_r_dir <- function(kind) {
  variable <- r_dir_variables[[kind]]
  if (profile_gave_r_dir(kind)) {
    given <- Sys.getenv(variable)
    Sys.unsetenv(variable)
    on.exit(do.call(Sys.setenv, stats::setNames(list(given), variable)), add = TRUE)
  }
  current_r_dir(kind)
}

# What the files `path` are known by: two paths of one file give the same text,
# whatever links they go through (on Windows also in any case of letters and
# with any slashes). The files need not exist.
file_key <- function(path) {
  path_key(real_path(path))
}

# Whether two paths name the same folder, links resolved; the folders need
# not exist. An empty path names no folder.
same_folder <- function(a, b) {
  if (!nzchar(a) || !nzchar(b)) {
    return(FALSE)
  }
  plain <- function(path) {
    path_key(sub("(.)/+$", "\\1", normalize_path(path, winslash = "/", mustWork = FALSE)))
  }
  identical(plain(a), plain(b))
}

# Makes the folders a profile names for R's own files (profile_r_dirs()) when
# they are missing. A folder that cannot be made or written to is not used:
# with a warning, the profile comes back without that field, so RAVE goes on
# as it does for an empty field. Returns the profile.
ensure_profile_r_dirs <- function(config, home = account_home()) {
  dirs <- profile_r_dirs(config, home)
  for (kind in names(dirs)) {
    folder <- dirs[[kind]]
    if (!nzchar(folder)) {
      next
    }
    if (!dir.exists(folder)) {
      dir.create(folder, showWarnings = FALSE, recursive = TRUE)
    }
    if (dir.exists(folder) && file.access(folder, 2L) == 0L) {
      next
    }
    warning(sprintf(
      "%s names %s for R's %s files, which cannot be %s. RAVE goes on as if the line were empty.",
      r_dir_fields[[kind]], folder, kind, if (dir.exists(folder)) "written to" else "created"
    ), call. = FALSE)
    config$paths[[sub("^paths/", "", r_dir_fields[[kind]])]] <- NULL
  }
  config
}

# The environment variables `use_profile()` sets for a profile, as a named
# character vector; NA means the variable is unset. `config` is the profile
# with its paths expanded and checked; `profile_name` is the name or path
# `use_profile()` was given. It changes nothing and makes no folder.
#
# R's own folders (R_USER_DATA_DIR, R_USER_CONFIG_DIR and R_USER_CACHE_DIR)
# are the ones the profile names (profile_r_dirs()). Without paths/r_user_data,
# the data folder is the one every account shares under the profile's root
# (shared_data_dir()). Without paths/r_user_config or paths/r_user_cache, that
# folder is left as the account has it, unless `set_config_dir` or
# `set_cache_dir` asks for a folder of the account's under the root. Each
# folder a profile gives is also noted (r_dir_note()), unless the account has
# that folder anyway (account_r_dir()), and a profile that gives no config or
# cache folder gives back (unsets) one that another applied profile gave. So
# "left as the account has it" also holds in the shell of `rave run` and in
# an R that applied another profile before, and the account's own folders
# can still be told once a profile is applied. (What the account had set
# itself before another profile's folder replaced it is not put back.)
#
# rpymat's conda variables come from profile_conda(). A profile made by the
# RAVE installer (one with `build/root`) has its `paths/bin`, when the
# folder exists, first on PATH, once; other profiles leave PATH alone. It may
# name several folders, separated as in PATH: on Windows, where one folder of
# links to all of RAVE's programs cannot be made, it does.
profile_env <- function(config, profile_name, set_config_dir, set_cache_dir, user) {
  is_string <- function(x) {
    is.character(x) && length(x) == 1 && !is.na(x) && nzchar(x)
  }
  is_build_profile <- is.list(config$build) && length(config$build$root) > 0
  paths <- config$paths

  rave_root <- normalize_path(paths$share_root, mustWork = FALSE)
  named <- profile_r_dirs(config)
  # Data such as pipeline templates can be shared
  r_data_path <- shared_data_dir(paths$share_root)
  if (nzchar(named[["data"]])) {
    r_data_path <- normalize_path(named[["data"]], mustWork = FALSE)
  }

  conda <- profile_conda(config, profile_name)

  quarto_path <- paths$quarto
  if (length(quarto_path) != 1 || !file.exists(quarto_path)) {
    quarto_path <- Sys.which("quarto")
  } else {
    quarto_path <- normalizePath(quarto_path, winslash = "/")
  }

  # A profile with `paths/library` names the only RAVE library
  library_path <- paths$library
  if (length(library_path)) {
    rave_lib_path <- normalizePath(library_path, winslash = "/", mustWork = TRUE)
  } else {
    version <- sprintf("%s.%s", R.version$major, gsub("\\..*$", "", R.version$minor))
    lib_name <- sprintf("%s-%s-%s", get_os(), version, R.version$arch)
    rave_lib_path <- file.path(rave_root, "Library", lib_name, "R")
  }

  value <- function(x) {
    as.character(unname(x))
  }
  env <- c(
    RAVE_LIB_PATH = value(rave_lib_path),
    R_USER_DATA_DIR = value(r_data_path),
    R_RPYMAT_CONDA_EXE = value(conda$exe),
    R_RPYMAT_CONDA_PREFIX = value(conda$prefix),
    QUARTO_PATH = value(quarto_path)
  )
  # The folder is noted as the profile's, unless the account has it anyway
  note <- function(kind, folder) {
    if (same_folder(folder, account_r_dir(kind))) NA_character_ else folder
  }
  env[[r_dir_note("data")]] <- note("data", value(r_data_path))

  # R's config and cache folders: the profile's, else (when asked for) a
  # folder of the account's under the root, else as the account has them
  asked <- c(config = isTRUE(set_config_dir), cache = isTRUE(set_cache_dir))
  for (kind in names(asked)) {
    folder <- named[[kind]]
    if (!nzchar(folder) && asked[[kind]]) {
      folder <- file.path(rave_root, "UserPreferences", user, kind)
    }
    if (nzchar(folder)) {
      env[[r_dir_variables[[kind]]]] <- folder
      env[[r_dir_note(kind)]] <- note(kind, folder)
    } else if (profile_gave_r_dir(kind)) {
      # Another applied profile's folder is not the account's: given back
      env[[r_dir_variables[[kind]]]] <- NA_character_
      env[[r_dir_note(kind)]] <- NA_character_
    }
  }

  # Child R processes (and installs) use the same single library
  if (length(library_path)) {
    env[["R_LIBS"]] <- rave_lib_path
    env[["R_LIBS_USER"]] <- rave_lib_path
  }

  # rmarkdown and RAVE find pandoc through RSTUDIO_PANDOC
  if (is_string(paths$pandoc)) {
    env[["RSTUDIO_PANDOC"]] <- normalizePath(paths$pandoc, winslash = "/", mustWork = FALSE)
  }

  # RAVE's own programs come first, once, however often the profile is applied
  bin <- if (is_string(paths$bin)) strsplit(paths$bin, .Platform$path.sep, fixed = TRUE)[[1]]
  bin <- as.character(bin)
  bin <- search_path_entry(bin[dir.exists(bin)])
  if (is_build_profile && length(bin)) {
    path <- strsplit(Sys.getenv("PATH"), .Platform$path.sep, fixed = TRUE)[[1]]
    env[["PATH"]] <- paste(c(bin, path[!(path %in% bin)]), collapse = .Platform$path.sep)
  }

  # Temporary, until ravepipeline sets it while reading its own stores:
  # targets 1.12.1 reads no target saved with tar_format() (RAVE saves most of
  # its targets so) in a non-interactive R, such as RAVE.app's sessions, unless
  # TAR_ASK is false. ravepipeline's pipeline_read() turns that error into "not
  # found", so modules never see the data they loaded. Only for a pkg profile:
  # use_profile() may run from a person's .Rprofile, where TAR_ASK would reach
  # every targets project of theirs
  if (is_build_profile) {
    env[["TAR_ASK"]] <- "false"
  }
  env
}

# Sets the variables of `env` that have a value and unsets the ones that are NA
apply_env <- function(env) {
  unset <- is.na(env)
  if (any(!unset)) {
    do.call(Sys.setenv, as.list(env[!unset]))
  }
  if (any(unset)) {
    Sys.unsetenv(names(env)[unset])
  }
  invisible(env)
}

#' @rdname rave-profile
#' @param set_config_dir whether to set the environment variable
#' `R_USER_CONFIG_DIR` to a folder for the current user under the profile's
#' `share_root`; default is `TRUE`. Set it to `FALSE` to keep the `R`
#' configuration folder as it is. A profile made by the `RAVE` installer (one
#' with a `build/root` field) ignores this argument. A profile that names
#' the folder itself (see 'Details') uses that folder, whatever this argument
#' is
#' @param set_cache_dir whether to set the environment variable
#' `R_USER_CACHE_DIR` to a folder for the current user under the profile's
#' `share_root`; default is `TRUE`. Set it to `FALSE` to keep the `R` cache
#' folder as it is. A profile made by the `RAVE` installer ignores this
#' argument. A profile that names the folder itself (see 'Details') uses that
#' folder, whatever this argument is
#' @details
#' A profile may name the folders in which `R` keeps the files of its
#' packages (see [tools::R_user_dir()]), with three fields under `paths`:
#' `r_user_data` (sets `R_USER_DATA_DIR`; `RAVE` keeps its pipelines and
#' modules there), `r_user_config` (sets `R_USER_CONFIG_DIR`; settings and
#' module registries) and `r_user_cache` (sets `R_USER_CACHE_DIR`; code
#' snippets). A value is a full path or starts with `~/`, which stands for the
#' home folder of the account (on `Windows` its user folder, not `Documents`);
#' `{user}` in it stands for the account name. A folder that is missing is
#' made; one that cannot be made or written to is not used, with a warning.
#' Without `r_user_data`, the data folder is `UserPreferences/shared/data`
#' under the profile's `share_root`. The template brains of the 3D viewer are
#' always in that shared folder, whatever the data folder is, so no profile
#' needs its own copy.
#' @returns `make_profile` returns the path of the profile file. `use_profile`
#' returns the path of the applied profile invisibly, or `NULL` when the
#' profile cannot be found or `RAVE` is not installed
#' @export
use_profile <- function(profile_name = "default", auto_install = TRUE,
                        set_config_dir = TRUE, set_cache_dir = TRUE) {
  profile_path <- resolve_profile_path(profile_name)
  if (is.na(profile_path)) {
    warning("Unable to find the profile: ", profile_name)
    return(invisible())
  }
  profile_path <- normalize_path(profile_path, mustWork = TRUE)

  # DCF profiles need base R only
  if (!is_dcf_profile(profile_path) && !is_installed("yaml")) {
    add_r_package("yaml")
  }

  whoami <- profile_user()

  config <- expand_profile_paths(read_profile(profile_path), user = whoami)

  validate_profile(config)

  # A profile made by the RAVE installer (it has `build/root`) never installs
  # or downloads anything, whatever `auto_install` says. Its config and cache
  # folders are the ones it names (paths/r_user_config, paths/r_user_cache),
  # and without those lines they stay where they are, whatever
  # `set_config_dir` and `set_cache_dir` say: a standard account cannot
  # create folders under the installer's admin-controlled root
  build_root <- if (is.list(config$build)) config$build$root
  is_build_profile <- length(build_root) > 0
  if (is_build_profile) {
    auto_install <- FALSE
    set_config_dir <- FALSE
    set_cache_dir <- FALSE
  }

  message("Loaded profile from: ", profile_path)
  message("Initializing profile...")

  old_opt <- options(timeout = 3600)
  on.exit(options(old_opt))

  dir_create2(config$paths$share_root)

  # The folders the profile names for R's own files are made here; one that
  # cannot be used is left out, with a warning
  config <- ensure_profile_r_dirs(config)

  # R's folders, the library, conda, quarto, pandoc and PATH: all in one place,
  # so that `rave run` (pkg_profile_env()) gets the same values
  profile_vars <- profile_env(
    config, profile_name = profile_name, set_config_dir = set_config_dir,
    set_cache_dir = set_cache_dir, user = whoami
  )
  apply_env(profile_vars)

  # A profile with `paths/library` names the only RAVE library
  library_path <- config$paths$library
  rave_lib_path <- profile_vars[["RAVE_LIB_PATH"]]

  # Copilot settings
  chat_provider <- config$shidashi$chat_provider
  if (length(chat_provider) == 1) {
    options("shidashi.chat_provider" = chat_provider)
  }

  chat_base_url <- config$shidashi$chat_base_url
  if (length(chat_base_url) == 1) {
    options("shidashi.chat_base_url" = chat_base_url)
  }

  if (length(library_path)) {
    # The only RAVE library; R's own library stays last
    .libPaths(rave_lib_path)
  } else {
    get_libpaths(check = TRUE)
  }

  # Check if RAVE is installed?
  if (!is_installed("ravepipeline")) {
    if (auto_install) {
      # RAVE is not installed
      add_r_package("raveio")
      # add_r_package("ravepipeline")
      # add_r_package("ravecore")
      install()
      if (length(config$conda$python) == 1 && nzchar(config$conda$python)) {
        tryCatch({
          configure_python(python_ver = config$conda$python)
        }, error = function(e) {
        })
      } else {
        tryCatch({
          configure_python()
        }, error = function(e) {
        })
      }

    } else {
      warning("RAVE is not installed. Please run `ravemanager::install()`")
      return()
    }
  }

  # Setup RAVE
  rave_root <- normalize_path(config$paths$share_root)
  rave_datadir <- real_path(config$paths$data)
  rave_rawdir <- real_path(config$paths$raw)
  # The session folder and RAVE's cache. A pkg profile's runtime folder is each
  # account's own (made when missing, another folder when it cannot be made or
  # written to): `sessions` and `cache` in it. Accounts may share another
  # profile's: `sessions/<user>` and `shared` in it
  session_root <- session_root_for_config(config, whoami, ensure = is_build_profile)
  rave_cache <- attr(session_root, "cache")
  session_root <- as.character(session_root)

  # set 3D viewer: before any RAVE setting is saved, since saving one checks
  # the account's template brain in this folder (and resets it to N27 when it
  # is not there). The template brains are in the folder every account shares
  # under the profile's root, whatever R's data folder is: they hardly ever
  # change, so no profile keeps (or downloads) its own
  rave_viewerdir <- file.path(shared_data_dir(config$paths$share_root), "R", "threeBrain")
  if (!dir.exists(rave_viewerdir)) { dir_create2(rave_viewerdir) }
  options("threeBrain.template_dir" = normalizePath(rave_viewerdir, winslash = "/"))

  # set cache & session dir
  ravepipeline <- asNamespace("ravepipeline")
  # Whether RAVE has no saved settings yet in R's config folder: the first
  # setting saved below makes the file
  new_settings <- !file.exists(file.path(ravepipeline$ravepipeline_config_dir(), "settings.yaml"))
  ravepipeline$raveio_setopt(key = "tensor_temp_path", value = rave_cache)
  ravepipeline$raveio_setopt(key = "ravedash_session_root", value = session_root)

  # set data & raw dir
  ravepipeline$raveio_setopt(key = "data_dir", value = rave_datadir)
  ravepipeline$raveio_setopt(key = "raw_data_dir", value = rave_rawdir)
  if (is_build_profile) {
    # The RAVE installer's profile sets the BIDS folder too
    ravepipeline$raveio_setopt(
      key = "bids_data_dir",
      value = real_path(config$paths$bids)
    )
  }

  # The comments folder (profile_comment_dir()): each session saves its
  # comments in <folder>/<session id>. Set for this R only, never saved in
  # the account's settings, so RAVE started without the profile keeps its own
  # folder. A ravepipeline that does not know the setting yet is left alone:
  # with no earlier value to put back, raveio_setopt(.save = FALSE) would
  # leave the folder among the settings that the next save writes
  comment_dir <- profile_comment_dir(config)
  if (length(comment_dir)) {
    known <- ravepipeline$raveio_getopt("comment_dir", default = NA, temp = FALSE)
    if (length(known) == 1 && !is.na(known)) {
      dir.create(comment_dir, recursive = TRUE, showWarnings = FALSE)
      if (dir.exists(comment_dir)) {
        ravepipeline$raveio_setopt(
          key = "comment_dir", value = real_path(comment_dir), .save = FALSE
        )
      } else {
        warning("Cannot make the comments folder ", comment_dir,
                ": comments are saved in RAVE's own folder instead.")
      }
    }
  }

  # parallel computing
  max_cores <- min(asNamespace("parallel")$detectCores(), 12)
  ravepipeline$raveio_setopt(key = "max_worker", value = max_cores)

  # The RAVE installer's build ships the snippets: link this account's snippet
  # folder to the shared ones, or unpack them. A link is never put in the
  # account's own R cache folder, which plain R (a RAVE installed without the
  # installer) uses too
  if (is_build_profile) {
    seed_build_profile(
      build_root = build_root,
      snippet_dir = ravepipeline$ravepipeline_cache_dir("rave-gists-main"),
      link = !same_folder(current_r_dir("cache"), account_r_dir("cache"))
    )
    # YAEL templates: rpyANTs only looks in R's data folder
    link_shared_ants(
      data_dir = current_r_dir("data"),
      shared_data = shared_data_dir(config$paths$share_root)
    )
  }

  if (auto_install) {
    for (subj in config$threeBrain$ensure_templates) {
      template_subjpath <- file.path(rave_viewerdir, subj)
      if (!dir.exists(template_subjpath)) {
        tryCatch({
          asNamespace("threeBrain")$download_template_subject(subject_code = subj, template_dir = rave_viewerdir)
        }, error = function(e) {})
      }
    }
  }

  # The profile's template brain (`threeBrain/template_subject`) becomes the
  # account's when RAVE had no saved settings yet (new settings say N27,
  # which nobody chose), or when the account's own is not installed. RAVE
  # would otherwise fall back to N27, which the RAVE installer does not ship
  template_subject <- config$threeBrain$template_subject
  if (is.character(template_subject) && length(template_subject) == 1 &&
      !is.na(template_subject) && nzchar(template_subject) &&
      dir.exists(file.path(rave_viewerdir, template_subject))) {
    current <- ravepipeline$raveio_getopt("threeBrain_template_subject", default = NA)
    if (new_settings ||
        !(is.character(current) && length(current) == 1 && !is.na(current) &&
          nzchar(current) && dir.exists(file.path(rave_viewerdir, current)))) {
      ravepipeline$raveio_setopt(key = "threeBrain_template_subject", value = template_subject)
    }
  }

  # YAEL templates
  if (auto_install) {
    for (subj in config$rpyANTs$ensure_templates) {
      template_path <- file.path(tools::R_user_dir(package = "rpyANTs", which = "data"), "templates", subj)
      if (!dir.exists(template_path)) {
        tryCatch({
          asNamespace("rpyANTs")$ensure_template(subj)
        }, error = function(e) {})
      }
    }
  }

  # Modules & pipelines
  if (auto_install) {
    template_path <- ravepipeline$ravepipeline_data_dir("rave-pipelines")
    if (!dir.exists(template_path)) {
      ravepipeline$ravepipeline_finalize_installation(async = FALSE)
    }
  }

  ## Initialize RAVE
  if (!is_installed("rpymat")) {
    if (is_build_profile) {
      warning("RAVE's library has no `rpymat` package, and a RAVE installer's ",
              "profile never installs packages. Python features are unavailable.")
    } else {
      add_r_package("rpymat")
    }
  }

  if (auto_install) {
    rpymat <- asNamespace("rpymat")
    if (!dir.exists(rpymat$env_path())) {
      if (length(config$conda$python) == 1 && nzchar(config$conda$python)) {
        tryCatch({
          configure_python(python_ver = config$conda$python)
        }, error = function(e) {
        })
      } else {
        tryCatch({
          configure_python()
        }, error = function(e) {
        })
      }
    }
    rpymat$ensure_rpymat(verbose = FALSE)
  }

  Sys.setenv(RAVE_INITIALIZED = "TRUE")


  cli <- asNamespace("cli")
  d <- cli$cli_div(theme = list(rule = list(
    color = "cyan",
    "line-type" = "double")))
  cli$cli_h1("{.pkg R} & {.pkg RAVE} paths")
  cli$cli_text("Library path: { .libPaths()[[1]] }")
  cli$cli_text("RAVE data directory root: { dirname(ravepipeline::raveio_getopt('raw_data_dir')) }")
  cli$cli_text("RAVE cache root: { ravecore::cache_root() }")
  cli$cli_h1("Functions to check/reset/update {.pkg RAVE}")
  cli$cli_li("  {.run ravemanager::version_info()}          - Check RAVE version")
  cli$cli_li("  {.run ravemanager::validate_python()}       - Check Python libraries")
  cli$cli_li("  {.run ravemanager::update_rave()}           - Update RAVE")
  cli$cli_li("  {.run ravemanager::configure_python()}      - Configure Python for RAVE")
  cli$cli_li("  {.run ravemanager::finalize_installation()} - Update templates & snippet code")
  cli$cli_li("  {.run ravecore::clear_cached_files()}       - Clear cache")
  cli$cli_h1("Quick start")
  cli$cli_li("{.run rave::start_rave(new=TRUE,as_job=FALSE)} - Start a new session")
  cli$cli_li("{.run rave::start_rave(as_job=FALSE)} - Start GUI (current console)")
  cli$cli_end(d)

  invisible(profile_path)
}

