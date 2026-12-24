# DCF profiles: reading, choosing, checking and merging them with base R only.
# Every file these tests write goes into a temporary folder.

# Writes one DCF record the way RAVE does, so that values read back unchanged
write_test_profile <- function(path, fields) {
  dir.create(dirname(path), showWarnings = FALSE, recursive = TRUE)
  record <- matrix(unname(fields), nrow = 1, dimnames = list(NULL, names(fields)))
  write.dcf(record, path, width = 10000, keep.white = names(fields))
  path
}

# Runs `code` with these environment variables set, then puts the old values back
with_envvars <- function(vars, code) {
  old <- Sys.getenv(names(vars), unset = NA, names = TRUE)
  on.exit({
    for (name in names(old)) {
      if (is.na(old[[name]])) {
        Sys.unsetenv(name)
      } else {
        do.call(Sys.setenv, as.list(old[name]))
      }
    }
  }, add = TRUE)
  do.call(Sys.setenv, as.list(vars))
  force(code)
}

test_r_minor <- function() {
  sprintf("%s.%s", R.version$major, strsplit(R.version$minor, ".", fixed = TRUE)[[1]][[1]])
}

# A folder laid out like /Applications/rave. Its library holds stand-ins for the
# packages a profile check looks for. It has no links, so it works on Windows.
new_test_root <- function(packages = c("ravemanager", "rave"), r_minor = test_r_minor()) {
  root <- file.path(tempfile("rave-profile-"), "apps rave")
  build <- file.path(root, paste0("r", test_r_minor()))
  dir.create(file.path(build, "library"), recursive = TRUE)
  for (pkg in packages) {
    dir.create(file.path(build, "library", pkg))
    writeLines(sprintf("Package: %s", pkg), file.path(build, "library", pkg, "DESCRIPTION"))
  }
  write_test_profile(file.path(build, "BUILD"), c(BuildId = "2026.12.0", RMinor = r_minor))
  list(root = root, build = build)
}

# The fields of the installer's profile (the design example) for a root. The
# runtime folder is inside the temporary root.
design_fields <- function(root, build = file.path(root, "current")) {
  c(
    "paths/share_root" = root,
    "paths/library" = file.path(build, "library"),
    "paths/data" = file.path(root, "data", "data_dir"),
    "paths/raw" = file.path(root, "data", "raw_dir"),
    "paths/bids" = file.path(root, "data", "bids_dir"),
    "paths/runtime_root" = file.path(root, "runtime-{user_md5}"),
    "paths/pandoc" = file.path(root, "ExternBin", "pandoc"),
    "threeBrain/ensure_templates" = "cvs_avg35_inMNI152, fsaverage, N27",
    "build/root" = build
  )
}

# The fields for Python, Node.js and the bin folder, as the installer's profile
# has them since phase 2: conda's folder, the conda environment's prefix, and
# the folder of links that goes first on PATH
python_fields <- function(root) {
  c(
    "paths/conda" = file.path(root, "ExternBin", "conda"),
    "paths/bin" = file.path(root, "bin"),
    "conda/env_prefix" = "rave"
  )
}

# A stand-in for the installer's conda, <root>/ExternBin/conda/condabin/conda.
# Nothing runs it. Returns its path.
fake_conda <- function(root) {
  program <- file.path(root, "ExternBin", "conda", "condabin", "conda")
  dir.create(dirname(program), recursive = TRUE, showWarnings = FALSE)
  writeLines(c("#!/bin/sh", "exit 1"), program)
  program
}

test_that("read_profile() reads the installer's DCF profile", {
  root <- file.path(tempfile("rave-profile-"), "apps rave")
  path <- write_test_profile(file.path(root, "profiles", "rave.dcf"), design_fields(root))

  config <- read_profile(path)

  expect_identical(names(config), c("paths", "threeBrain", "build"))
  expect_identical(config$paths$library, file.path(root, "current", "library"))
  expect_identical(config$build$root, file.path(root, "current"))
  expect_length(config$threeBrain$ensure_templates, 3)
  expect_identical(
    config$threeBrain$ensure_templates,
    c("cvs_avg35_inMNI152", "fsaverage", "N27")
  )
})

test_that("read_profile() turns true and false, in any case, into logical values", {
  path <- write_test_profile(tempfile(fileext = ".dcf"), c(
    "extra/on" = "TRUE", "extra/off" = "fAlSe", "extra/text" = "truly"
  ))
  expect_identical(read_profile(path)$extra, list(on = TRUE, off = FALSE, text = "truly"))
})

test_that("read_profile() names a field that has no section", {
  path <- write_test_profile(tempfile(fileext = ".dcf"), c(
    "paths/data" = "/rave/data", "library" = "/rave/library"
  ))
  expect_error(read_profile(path), "`library`", fixed = TRUE)
})

test_that("read_profile() skips lines starting with #, in every R", {
  # read.dcf() itself skips them only from R 4.6.0 on
  path <- write_test_profile(tempfile(fileext = ".dcf"), c(
    "paths/data" = "/rave/data", "paths/raw" = "/rave/raw"
  ))
  lines <- readLines(path)
  writeLines(c("# Edited by the lab", lines[[1]], "# paths/raw: /old/raw", lines[[2]]), path)

  expect_identical(
    read_profile(path),
    list(paths = list(data = "/rave/data", raw = "/rave/raw"))
  )
})

test_that("a long DCF path with spaces reads back unchanged", {
  value <- paste0("/Volumes/lab share/rave   data/", strrep("x", 104), "/sub folder/end")
  expect_identical(nchar(value), 150L)

  path <- write_test_profile(tempfile(fileext = ".dcf"), c("paths/data" = value))
  expect_identical(read_profile(path)$paths$data, value)
})

test_that("a YAML profile and a DCF profile with the same values give the same list", {
  skip_if_not_installed("yaml")
  folder <- tempfile("profiles-")
  dcf_path <- write_test_profile(file.path(folder, "lab.dcf"), c(
    "paths/share_root" = "/Volumes/lab share/rave",
    "paths/data" = "/Volumes/lab share/rave/data dir",
    "threeBrain/ensure_templates" = "cvs_avg35_inMNI152, fsaverage, N27",
    "extra/enabled" = "True"
  ))
  yaml_path <- file.path(folder, "lab.yaml")
  writeLines(c(
    "paths:",
    "  share_root: /Volumes/lab share/rave",
    "  data: /Volumes/lab share/rave/data dir",
    "threeBrain:",
    "  ensure_templates:",
    "  - cvs_avg35_inMNI152",
    "  - fsaverage",
    "  - N27",
    "extra:",
    "  enabled: true"
  ), yaml_path)

  expect_identical(read_profile(dcf_path), read_profile(yaml_path))
})

test_that("resolve_profile_path() finds a profile by path or by name", {
  with_envvars(c(XDG_CONFIG_HOME = tempfile("config-home-")), {
    folder <- profile_root(check = TRUE)
    name <- "ravemanager-test-lab"
    dcf_path <- write_test_profile(
      file.path(folder, paste0(name, ".dcf")), c("paths/data" = "/rave/data")
    )

    # An existing path is returned as given
    expect_identical(resolve_profile_path(dcf_path), dcf_path)

    # A name finds the DCF file when it is the only one ...
    expect_identical(normalizePath(resolve_profile_path(name)), normalizePath(dcf_path))

    # ... and the YAML file when both are there
    yaml_path <- file.path(folder, paste0(name, ".yaml"))
    writeLines(c("paths:", "  data: /rave/data"), yaml_path)
    expect_identical(normalizePath(resolve_profile_path(name)), normalizePath(yaml_path))

    expect_identical(resolve_profile_path("ravemanager-test-missing"), NA_character_)
  })
})

test_that("user_md5() is the start of the MD5 of the user name", {
  expect_identical(user_md5("alice"), "6384e2b2")
})

test_that("expand_profile_paths() fills in {user} and {user_md5} in paths only", {
  config <- list(
    paths = list(
      runtime_root = "/scratch/tmp-rave-cache-{user_md5}",
      data = "/Users/{user}/rave data"
    ),
    threeBrain = list(ensure_templates = c("{user}", "N27"))
  )

  expanded <- expand_profile_paths(config, user = "alice")

  expect_identical(expanded$paths$runtime_root, "/scratch/tmp-rave-cache-6384e2b2")
  expect_identical(expanded$paths$data, "/Users/alice/rave data")
  expect_identical(expanded$threeBrain, config$threeBrain)
})

test_that("profile_problems() passes a valid profile and finds each problem", {
  read_root_profile <- function(fx) {
    read_profile(write_test_profile(
      file.path(fx$root, "profiles", "rave.dcf"), design_fields(fx$root, fx$build)
    ))
  }

  fx <- new_test_root()
  valid <- read_root_profile(fx)
  expect_identical(profile_problems(valid), character())
  # Data folders that do not exist are not a problem (decision 16)
  expect_false(dir.exists(valid$paths$data))

  no_runtime <- valid
  no_runtime$paths$runtime_root <- NULL
  problems <- profile_problems(no_runtime)
  expect_length(problems, 1)
  expect_match(problems, "config.paths.runtime_root", fixed = TRUE)

  no_rave <- new_test_root(packages = "ravemanager")
  expect_identical(
    profile_problems(read_root_profile(no_rave)),
    sprintf("paths/library %s has no rave package", file.path(no_rave$build, "library"))
  )

  no_build <- new_test_root()
  unlink(file.path(no_build$build, "BUILD"))
  expect_identical(
    profile_problems(read_root_profile(no_build)),
    sprintf("build/root %s has no BUILD file", no_build$build)
  )

  other_r <- new_test_root(r_minor = "9.9")
  problems <- profile_problems(read_root_profile(other_r))
  expect_length(problems, 1)
  expect_match(problems, "is for R 9.9", fixed = TRUE)

  # A BUILD file it cannot use is a problem, not an error
  no_minor <- new_test_root()
  write_test_profile(file.path(no_minor$build, "BUILD"), c(BuildId = "2026.12.0"))
  expect_identical(
    profile_problems(read_root_profile(no_minor)),
    sprintf("build/root %s has a BUILD file without RMinor", no_minor$build)
  )
})

test_that("validate_profile() stops with every problem, one per line", {
  config <- list(paths = list(share_root = tempdir()))
  problems <- profile_problems(config)
  expect_length(problems, 4)

  error <- expect_error(validate_profile(config))
  expect_identical(conditionMessage(error), paste(problems, collapse = "\n"))
})

test_that("check_profile() reports a missing or unreadable profile", {
  expect_identical(check_profile(file.path(tempfile("nothing-"), "rave.dcf")), "profile not found")

  two_records <- tempfile(fileext = ".dcf")
  writeLines(c("paths/data: /rave/a", "", "paths/data: /rave/b"), two_records)
  problems <- check_profile(two_records)
  expect_length(problems, 1)
  expect_match(problems, "profile cannot be read", fixed = TRUE)

  fx <- new_test_root()
  valid <- write_test_profile(
    file.path(fx$root, "profiles", "rave.dcf"), design_fields(fx$root, fx$build)
  )
  expect_identical(check_profile(valid), character())
})

test_that("check_profile() never installs yaml to read a YAML profile", {
  path <- tempfile(fileext = ".yaml")
  writeLines(c("paths:", "  data: /rave/data"), path)
  local_mocked_bindings(
    is_installed = function(pkg) { FALSE },
    add_r_package = function(...) { stop("add_r_package() was called") }
  )
  expect_identical(
    check_profile(path),
    "profile cannot be read: the yaml package is not installed"
  )
})

test_that("pkg_profile_path() uses RAVE_PROFILE_PATH only when it is valid", {
  fx <- new_test_root()
  default <- write_test_profile(
    file.path(fx$root, "profiles", "rave.dcf"), design_fields(fx$root, fx$build)
  )
  personal_fields <- design_fields(fx$root, fx$build)
  personal_fields[["paths/data"]] <- file.path(tempdir(), "my rave data")
  personal <- write_test_profile(file.path(tempfile("home-"), "rave.dcf"), personal_fields)

  expect_identical(pkg_profile_path(env = "", default = default), default)
  expect_identical(pkg_profile_path(env = personal, default = default), personal)

  typo <- file.path(fx$root, "profiles", "rvae.dcf")
  warned <- expect_warning(
    chosen <- pkg_profile_path(env = typo, default = default),
    paste("RAVE_PROFILE_PATH is invalid:", typo), fixed = TRUE
  )
  expect_match(conditionMessage(warned), "\n  - profile not found\n", fixed = TRUE)
  expect_match(
    conditionMessage(warned),
    paste("Using the RAVE installer's profile instead:", default), fixed = TRUE
  )
  expect_identical(chosen, default)
})

test_that("given with --profile (strict), a profile with problems stops pkg_profile_path() instead of falling back", {
  fx <- new_test_root()
  default <- write_test_profile(
    file.path(fx$root, "profiles", "rave.dcf"), design_fields(fx$root, fx$build)
  )
  personal_fields <- design_fields(fx$root, fx$build)
  personal_fields[["paths/data"]] <- file.path(tempdir(), "my rave data")
  personal <- write_test_profile(file.path(tempfile("home-"), "rave.dcf"), personal_fields)
  expect_identical(pkg_profile_path(env = personal, default = default, strict = TRUE), personal)

  typo <- file.path(fx$root, "profiles", "rvae.dcf")
  error <- expect_error(
    pkg_profile_path(env = typo, default = default, strict = TRUE),
    paste("The profile given with --profile has problems:", typo), fixed = TRUE
  )
  expect_match(conditionMessage(error), "\n  - profile not found\n", fixed = TRUE)
  # The installer's profile is not used instead
  expect_false(grepl(default, conditionMessage(error), fixed = TRUE))

  # The rave command asks for it through RAVE_PROFILE_STRICT
  old <- Sys.getenv("RAVE_PROFILE_STRICT", unset = NA)
  on.exit(if (is.na(old)) Sys.unsetenv("RAVE_PROFILE_STRICT") else Sys.setenv(RAVE_PROFILE_STRICT = old),
          add = TRUE)
  Sys.setenv(RAVE_PROFILE_STRICT = "true")
  expect_error(pkg_profile_path(env = typo, default = default), "given with --profile", fixed = TRUE)
  Sys.unsetenv("RAVE_PROFILE_STRICT")
  expect_warning(
    expect_identical(pkg_profile_path(env = typo, default = default), default),
    "RAVE_PROFILE_PATH is invalid", fixed = TRUE
  )
})

test_that("pkg_profile_path() needs a profile that names its library", {
  fx <- new_test_root()
  fields <- design_fields(fx$root, fx$build)
  default <- write_test_profile(file.path(fx$root, "profiles", "rave.dcf"), fields)
  no_library <- write_test_profile(
    file.path(tempfile("home-"), "rave.dcf"), fields[names(fields) != "paths/library"]
  )
  missing <- "paths/library is missing; a profile for the RAVE installer must name its library"

  # Other profiles may leave it out (YAML profiles do)
  expect_identical(check_profile(no_library), character())

  warned <- expect_warning(
    chosen <- pkg_profile_path(env = no_library, default = default),
    paste("RAVE_PROFILE_PATH is invalid:", no_library), fixed = TRUE
  )
  expect_identical(conditionMessage(warned), paste(c(
    paste("RAVE_PROFILE_PATH is invalid:", no_library),
    paste("  -", missing),
    paste("Using the RAVE installer's profile instead:", default)
  ), collapse = "\n"))
  expect_identical(chosen, default)

  error <- expect_error(
    pkg_profile_path(env = "", default = no_library),
    paste("The RAVE installer's profile has problems:", no_library), fixed = TRUE
  )
  expect_match(conditionMessage(error), paste0("\n  - ", missing, "\n"), fixed = TRUE)
})

test_that("pkg_profile_path() stops when the installer's own profile has problems", {
  fx <- new_test_root(packages = "ravemanager")
  default <- write_test_profile(
    file.path(fx$root, "profiles", "rave.dcf"), design_fields(fx$root, fx$build)
  )

  error <- expect_error(
    pkg_profile_path(env = "", default = default),
    paste("The RAVE installer's profile has problems:", default), fixed = TRUE
  )
  expect_match(conditionMessage(error), "has no rave package", fixed = TRUE)
  expect_match(conditionMessage(error), "Ask an administrator to fix it.", fixed = TRUE)
})

test_that("merge_profile_fields() adds what the profile lacks and keeps its values", {
  fx <- new_test_root()
  template_fields <- design_fields(fx$root, fx$build)
  template <- write_test_profile(file.path(fx$build, "profile.dcf"), template_fields)

  target_fields <- template_fields[names(template_fields) != "paths/pandoc"]
  target_fields[["paths/data"]] <- "/Volumes/lab/rave  data"
  target <- write_test_profile(file.path(fx$root, "profiles", "rave.dcf"), target_fields)
  writeLines(c("# Edited by the lab", readLines(target)), target)

  added <- expect_invisible(merge_profile_fields(template, target))
  expect_identical(added, "paths/pandoc")

  # read_dcf_record() skips the comment line in every R (read.dcf() does so
  # only from R 4.6.0 on), and stops unless the file holds one record
  merged <- read_dcf_record(target)
  expect_identical(unname(merged[["paths/pandoc"]]), template_fields[["paths/pandoc"]])
  expect_identical(unname(merged[["paths/data"]]), "/Volumes/lab/rave  data")
  expect_identical(readLines(target)[[1]], "# Edited by the lab")

  # Nothing missing: the file is not written
  before <- tools::md5sum(target)
  expect_identical(merge_profile_fields(template, target), character())
  expect_identical(tools::md5sum(target), before)
})

test_that("pkg_profile_env() points rpymat at the conda that paths/conda names", {
  # Pkg profiles come only from the macOS installer. On Windows the paths
  # differ in separators, and on GitHub's Windows runner test-installation.R
  # has already started rpymat, whose env_path() then keeps the name of that
  # session's environment (RPYMAT~1) instead of rave-rpymat-conda-env
  skip_on_os("windows")
  fx <- new_test_root()
  program <- fake_conda(fx$root)
  conda_root <- file.path(fx$root, "ExternBin", "conda")
  fields <- c(design_fields(fx$root, fx$build), python_fields(fx$root))
  path <- write_test_profile(file.path(fx$root, "profiles", "rave.dcf"), fields)

  env <- pkg_profile_env(path)
  expect_identical(env[["R_RPYMAT_CONDA_EXE"]], program)
  expect_identical(env[["R_RPYMAT_CONDA_PREFIX"]], file.path(conda_root, "envs", "rave"))

  # paths/conda may also name conda's program, as it does in the profiles
  # make_profile() writes
  fields[["paths/conda"]] <- program
  by_program <- pkg_profile_env(write_test_profile(path, fields))
  conda_vars <- c("R_RPYMAT_CONDA_EXE", "R_RPYMAT_CONDA_PREFIX")
  expect_identical(by_program[conda_vars], env[conda_vars])

  # rpymat finds the environment the installer ships
  skip_if_not_installed("rpymat")
  environment <- file.path(conda_root, "envs", "rave-rpymat-conda-env")
  dir.create(environment, recursive = TRUE)
  found <- with_envvars(env[conda_vars], asNamespace("rpymat")$env_path())
  expect_identical(found, normalizePath(environment))
})

test_that("pkg_profile_env() unsets rpymat's conda when the profile's conda isn't there", {
  fx <- new_test_root()
  fields <- c(design_fields(fx$root, fx$build), python_fields(fx$root))
  conda_vars <- c("R_RPYMAT_CONDA_EXE", "R_RPYMAT_CONDA_PREFIX")
  elsewhere <- c(
    R_RPYMAT_CONDA_EXE = "/elsewhere/condabin/conda",
    R_RPYMAT_CONDA_PREFIX = "/elsewhere/envs/lab"
  )

  # Python for RAVE isn't installed: values set before don't count
  path <- write_test_profile(file.path(fx$root, "profiles", "rave.dcf"), fields)
  env <- with_envvars(elsewhere, pkg_profile_env(path))
  expect_identical(env[conda_vars], c(R_RPYMAT_CONDA_EXE = NA_character_, R_RPYMAT_CONDA_PREFIX = NA_character_))

  # A profile made before the installer shipped Python has no paths/conda
  old <- write_test_profile(path, design_fields(fx$root, fx$build))
  env <- with_envvars(elsewhere, pkg_profile_env(old))
  expect_identical(env[conda_vars], c(R_RPYMAT_CONDA_EXE = NA_character_, R_RPYMAT_CONDA_PREFIX = NA_character_))
})

test_that("a personal copy keeps the profile's conda/env_prefix; without one the file name gives it", {
  # Pkg profiles come only from the macOS installer. On Windows the paths
  # differ in form only (separators)
  skip_on_os("windows")
  fx <- new_test_root()
  fake_conda(fx$root)
  fields <- c(design_fields(fx$root, fx$build), python_fields(fx$root))
  installer <- pkg_profile_env(
    write_test_profile(file.path(fx$root, "profiles", "rave.dcf"), fields)
  )
  lab <- pkg_profile_env(write_test_profile(file.path(tempfile("home-"), "lab.dcf"), fields))
  expect_identical(lab[["R_RPYMAT_CONDA_PREFIX"]], installer[["R_RPYMAT_CONDA_PREFIX"]])

  # As before the installer shipped Python: the file name without `-`
  no_prefix <- fields[names(fields) != "conda/env_prefix"]
  old_lab <- pkg_profile_env(write_test_profile(file.path(tempfile("home-"), "my-lab.dcf"), no_prefix))
  expect_identical(
    old_lab[["R_RPYMAT_CONDA_PREFIX"]],
    file.path(fx$root, "ExternBin", "conda", "envs", "mylab")
  )
})

test_that("pkg_profile_env() puts an existing paths/bin first on PATH, once, and sets what `rave` sets", {
  # Pkg profiles come only from the macOS installer. On Windows the paths
  # differ in form only: separators, and ";" between PATH entries where this
  # test joins them with ":"
  skip_on_os("windows")
  fx <- new_test_root()
  bin <- file.path(fx$root, "bin")
  dir.create(file.path(fx$root, "ExternBin", "pandoc"), recursive = TRUE)
  fields <- c(design_fields(fx$root, fx$build), python_fields(fx$root))
  path <- write_test_profile(file.path(fx$root, "profiles", "rave.dcf"), fields)

  # No bin folder: PATH is left alone
  env <- with_envvars(c(PATH = "/usr/bin:/bin"), pkg_profile_env(path))
  expect_false("PATH" %in% names(env))

  dir.create(bin)
  env <- with_envvars(c(PATH = paste("/usr/bin", bin, "/bin", sep = ":")), pkg_profile_env(path))
  expect_identical(env[["PATH"]], paste(bin, "/usr/bin", "/bin", sep = ":"))
  # Applied again, PATH stays the same
  again <- with_envvars(c(PATH = env[["PATH"]]), pkg_profile_env(path))
  expect_identical(again[["PATH"]], env[["PATH"]])

  # What `rave` passes to use_profile() leaves R's config and cache folders
  # alone, in a profile that names neither. RAVE_PROFILE_R_USER_DATA_DIR notes
  # that R's data folder is the profile's
  expect_setequal(names(env), c(
    "RAVE_LIB_PATH", "R_LIBS", "R_LIBS_USER", "R_USER_DATA_DIR", "RAVE_PROFILE_R_USER_DATA_DIR",
    "R_RPYMAT_CONDA_EXE", "R_RPYMAT_CONDA_PREFIX", "QUARTO_PATH", "RSTUDIO_PANDOC", "PATH", "TAR_ASK"
  ))
  library_path <- normalizePath(file.path(fx$build, "library"))
  expect_identical(unname(env[c("RAVE_LIB_PATH", "R_LIBS", "R_LIBS_USER")]), rep(library_path, 3))
  expect_identical(
    env[["R_USER_DATA_DIR"]],
    file.path(normalizePath(fx$root), "UserPreferences", "shared", "data")
  )
  expect_identical(
    env[["RSTUDIO_PANDOC"]],
    file.path(normalizePath(fx$root), "ExternBin", "pandoc")
  )
})

test_that("a pkg profile sets TAR_ASK to false, for now; a profile without build/root leaves it alone", {
  # Temporary, until ravepipeline sets it while reading its own stores:
  # targets 1.12.1 reads no target saved with tar_format() (RAVE saves most of
  # its targets so) in a non-interactive R, such as RAVE.app's sessions,
  # unless TAR_ASK is false
  fx <- new_test_root()
  fields <- design_fields(fx$root, fx$build)
  env <- pkg_profile_env(write_test_profile(file.path(fx$root, "profiles", "rave.dcf"), fields))
  expect_identical(unname(env["TAR_ASK"]), "false")

  # use_profile() may run from a person's .Rprofile, where TAR_ASK would
  # reach every targets project of theirs
  plain <- write_test_profile(
    file.path(fx$root, "profiles", "lab.dcf"), fields[names(fields) != "build/root"]
  )
  config <- expand_profile_paths(read_profile(plain), user = "alice")
  env <- profile_env(config, profile_name = plain, set_config_dir = FALSE,
                     set_cache_dir = FALSE, user = "alice")
  expect_false("TAR_ASK" %in% names(env))
})

test_that("profile_problems() checks the shape of a pkg profile's conda and bin fields only", {
  fx <- new_test_root()
  fields <- c(design_fields(fx$root, fx$build), python_fields(fx$root))
  config <- read_profile(write_test_profile(file.path(fx$root, "profiles", "rave.dcf"), fields))
  # Python and Node.js are optional, so their folders may be missing
  expect_false(dir.exists(config$paths$conda))
  expect_false(dir.exists(config$paths$bin))
  expect_identical(profile_problems(config), character())

  bad <- config
  bad$paths$conda <- "./ExternBin/conda"
  bad$paths$bin <- ""
  bad$conda$env_prefix <- "my lab/env"
  problems <- profile_problems(bad)
  expect_length(problems, 3)
  expect_match(problems[[1]], "`config.paths.conda`", fixed = TRUE)
  expect_match(problems[[2]], "`config.paths.bin`", fixed = TRUE)
  expect_identical(
    problems[[3]],
    "Configuration `config.conda.env_prefix` is invalid: use only letters, digits, `.`, `_` and `-`"
  )

  # Other profiles keep their own conda values, which may be empty
  bad$build <- NULL
  expect_identical(profile_problems(bad), character())
})

test_that("paths/conda_env, in any profile, has rpymat::env_path() give that folder", {
  # Pkg profiles come only from the macOS installer; on Windows the paths
  # differ in separators
  skip_on_os("windows")
  fx <- new_test_root()
  fake_conda(fx$root)
  conda_vars <- c("R_RPYMAT_CONDA_EXE", "R_RPYMAT_CONDA_PREFIX")
  # The account's own conda, as rpymat installs it
  own <- file.path(tempfile("own-"), "miniconda")
  program <- file.path(own, "condabin", "conda")
  dir.create(dirname(program), recursive = TRUE)
  writeLines(c("#!/bin/sh", "exit 1"), program)

  # rpymat's own environment, rpymat-conda-env, needs no prefix: rpymat
  # (0.1.9) would read <prefix> as <folder>/<name> and look in
  # <folder>/<name>-rpymat-conda-env. The field wins over paths/conda and
  # conda/env_prefix.
  default_env <- file.path(own, "envs", "rpymat-conda-env")
  fields <- c(design_fields(fx$root, fx$build), python_fields(fx$root), "paths/conda_env" = default_env)
  path <- write_test_profile(file.path(fx$root, "profiles", "rave.dcf"), fields)
  env <- pkg_profile_env(path)
  expect_identical(env[conda_vars], c(R_RPYMAT_CONDA_EXE = program, R_RPYMAT_CONDA_PREFIX = NA_character_))

  # <name>-rpymat-conda-env gets the prefix <conda>/envs/<name>
  lab_env <- file.path(own, "envs", "lab-rpymat-conda-env")
  fields[["paths/conda_env"]] <- lab_env
  lab <- pkg_profile_env(write_test_profile(path, fields))
  expect_identical(lab[conda_vars], c(R_RPYMAT_CONDA_EXE = program, R_RPYMAT_CONDA_PREFIX = file.path(own, "envs", "lab")))

  # A profile without build/root gets the same
  plain <- write_test_profile(
    file.path(fx$root, "profiles", "plain.dcf"), fields[names(fields) != "build/root"]
  )
  expect_identical(pkg_profile_env(plain)[conda_vars], lab[conda_vars])

  # A conda with bin/conda only: that program
  other <- file.path(tempfile("other-"), "conda")
  dir.create(file.path(other, "bin"), recursive = TRUE)
  writeLines(c("#!/bin/sh", "exit 1"), file.path(other, "bin", "conda"))
  fields[["paths/conda_env"]] <- file.path(other, "envs", "rpymat-conda-env")
  expect_identical(
    pkg_profile_env(write_test_profile(path, fields))[["R_RPYMAT_CONDA_EXE"]],
    file.path(other, "bin", "conda")
  )

  # rpymat looks for each environment where the profile names it
  skip_if_not_installed("rpymat")
  skip_if_not_installed("withr")
  for (environment in c(default_env, lab_env)) {
    dir.create(environment, recursive = TRUE)
  }
  # NA unsets a variable
  found <- asNamespace("withr")$with_envvar(env[conda_vars], asNamespace("rpymat")$env_path())
  expect_identical(found, normalizePath(default_env))
  found <- asNamespace("withr")$with_envvar(lab[conda_vars], asNamespace("rpymat")$env_path())
  expect_identical(found, normalizePath(lab_env))
})

test_that("profile_problems() takes paths/conda_env, in any profile, only as an environment rpymat can use", {
  fx <- new_test_root()
  fields <- design_fields(fx$root, fx$build)
  config <- read_profile(write_test_profile(file.path(fx$root, "profiles", "rave.dcf"), fields))
  # The folder may be missing; empty is the same as no field
  for (value in c("/opt/conda/envs/rpymat-conda-env", "/opt/conda/envs/lab-rpymat-conda-env", "")) {
    config$paths$conda_env <- value
    expect_identical(profile_problems(config), character(), info = value)
  }
  rule <- paste(
    "is not an environment rpymat can use: it must be",
    "<conda>/envs/rpymat-conda-env or <conda>/envs/<name>-rpymat-conda-env"
  )
  for (value in c("/opt/conda/envs/rave", "/opt/conda/rpymat-conda-env", "/opt/conda/envs/-rpymat-conda-env")) {
    config$paths$conda_env <- value
    expect_identical(profile_problems(config), paste("paths/conda_env", value, rule), info = value)
  }
  config$paths$conda_env <- "./envs/rpymat-conda-env"
  expect_identical(
    profile_problems(config),
    "Configuration `config.paths.conda_env` is invalid: the path must be a non-empty absolute path"
  )
  # Also without build/root
  config$build <- NULL
  config$paths$conda_env <- "/opt/conda/envs/rave"
  expect_identical(profile_problems(config), paste("paths/conda_env", "/opt/conda/envs/rave", rule))
})

test_that("ensure_runtime_dir() makes a missing folder with mode 0775, less the umask", {
  skip_on_os("windows")
  old_umask <- Sys.umask("002")
  on.exit(Sys.umask(old_umask), add = TRUE)
  path <- file.path(tempfile("runtime-"), "rave cache")
  fallback <- file.path(tempfile("fallback-"), "rave-runtime")

  expect_silent(used <- ensure_runtime_dir(path, fallback = fallback))
  expect_identical(used, path)
  expect_identical(format(file.info(path)$mode), "775")
  expect_false(dir.exists(fallback))
})

test_that("ensure_runtime_dir() uses an existing folder as it is, whoever can open it", {
  skip_on_os("windows")
  # The maintainer's call: the runtime folder needs no privacy checks
  path <- tempfile("runtime-")
  dir.create(path)
  Sys.chmod(path, "0775", use_umask = FALSE)
  fallback <- file.path(tempfile("fallback-"), "rave-runtime")

  expect_silent(used <- ensure_runtime_dir(path, fallback = fallback))
  expect_identical(used, path)
  expect_identical(format(file.info(path)$mode), "775")
  expect_false(dir.exists(fallback))
})

test_that("ensure_runtime_dir() uses the fallback when the folder cannot be written to", {
  skip_on_os("windows")
  path <- tempfile("runtime-")
  dir.create(path)
  Sys.chmod(path, "0555", use_umask = FALSE)
  on.exit(Sys.chmod(path, "0755", use_umask = FALSE), add = TRUE)
  skip_if(file.access(path, 2) == 0, "this account can write to a read-only folder")
  fallback <- file.path(tempfile("fallback-"), "rave-runtime")

  expect_warning(
    used <- ensure_runtime_dir(path, fallback = fallback),
    sprintf("RAVE's runtime folder %s cannot be written to; using %s instead.", path, fallback),
    fixed = TRUE
  )
  expect_identical(used, fallback)
  expect_true(dir.exists(fallback))
  # The folder is left as it was
  expect_identical(format(file.info(path)$mode), "555")
})

test_that("ensure_runtime_dir() uses the fallback when the folder cannot be created", {
  skip_on_os("windows")
  parent <- tempfile("read-only-")
  dir.create(parent)
  Sys.chmod(parent, "0555", use_umask = FALSE)
  on.exit(Sys.chmod(parent, "0755", use_umask = FALSE), add = TRUE)
  skip_if(
    dir.create(file.path(parent, "probe"), showWarnings = FALSE),
    "this account can write to a read-only folder"
  )
  path <- file.path(parent, "rave cache")
  fallback <- file.path(tempfile("fallback-"), "rave-runtime")

  expect_warning(
    used <- ensure_runtime_dir(path, fallback = fallback),
    sprintf("RAVE's runtime folder %s cannot be created; using %s instead.", path, fallback),
    fixed = TRUE
  )
  expect_identical(used, fallback)
  expect_true(dir.exists(fallback))
  expect_false(dir.exists(path))
})

# ---- R's own folders: paths/r_user_data, paths/r_user_config, paths/r_user_cache ----

test_that("profile_r_dirs() gives the folders a profile names for R's own files, `~` being the account's home", {
  home <- "/Users/some one"
  dirs <- function(paths) profile_r_dirs(list(paths = paths), home = home)
  none <- c(data = "", config = "", cache = "")
  expect_identical(dirs(list()), none)
  expect_identical(dirs(list(r_user_data = "", r_user_config = NA_character_, r_user_cache = TRUE)), none)
  expect_identical(
    dirs(list(r_user_data = "/a b//data", r_user_config = "~/R config", r_user_cache = "~")),
    c(data = "/a b/data", config = "/Users/some one/R config", cache = "/Users/some one")
  )
  # a `~` that is not the home folder stays; without a home, a `~` names nothing
  expect_identical(dirs(list(r_user_cache = "/a/~/b"))[["cache"]], "/a/~/b")
  expect_identical(profile_r_dirs(list(paths = list(r_user_cache = "~/c")), home = "")[["cache"]], "")
  expect_identical(profile_r_dirs(NULL, home = home), none)
  expect_identical(profile_r_dirs(list(paths = "not a list"), home = home), none)
})

test_that("a profile's paths/r_user_* fields give R its data, config and cache folders", {
  skip_on_os("windows")
  skip_if_not_installed("withr")
  fx <- new_test_root()
  home <- file.path(dirname(fx$root), "home dir")
  dir.create(home)
  asNamespace("withr")$local_envvar(
    HOME = home, R_USER_DATA_DIR = NA, R_USER_CONFIG_DIR = NA, R_USER_CACHE_DIR = NA,
    RAVE_PROFILE_R_USER_DATA_DIR = NA, RAVE_PROFILE_R_USER_CONFIG_DIR = NA,
    RAVE_PROFILE_R_USER_CACHE_DIR = NA
  )
  fields <- design_fields(fx$root, fx$build)
  shared <- file.path(normalizePath(fx$root), "UserPreferences", "shared", "data")
  profile <- file.path(fx$root, "profiles", "rave.dcf")

  # Without the fields: the data folder every account shares, and R's config
  # and cache folders are left alone. The profile notes the folder it gave
  env <- pkg_profile_env(write_test_profile(profile, fields))
  expect_identical(env[["R_USER_DATA_DIR"]], shared)
  expect_identical(env[["RAVE_PROFILE_R_USER_DATA_DIR"]], shared)
  expect_false(any(c("R_USER_CONFIG_DIR", "R_USER_CACHE_DIR", "RAVE_PROFILE_R_USER_CONFIG_DIR",
                     "RAVE_PROFILE_R_USER_CACHE_DIR") %in% names(env)))

  # With them: the folders they name, `{user}` and `~` filled in; nothing is made
  named <- c(
    fields,
    "paths/r_user_data" = file.path(fx$root, "my data"),
    "paths/r_user_config" = file.path(fx$root, "UserPreferences", "shared", "users", "{user}", "config"),
    "paths/r_user_cache" = "~/my cache"
  )
  env <- pkg_profile_env(write_test_profile(profile, named))
  # the folders are named with single slashes (R's temporary folder has "//")
  plain <- function(path) gsub("/+", "/", path)
  data_dir <- plain(file.path(fx$root, "my data"))
  config_dir <- plain(file.path(fx$root, "UserPreferences", "shared", "users", profile_user(), "config"))
  cache_dir <- plain(file.path(home, "my cache"))
  expect_identical(env[["R_USER_DATA_DIR"]], data_dir)
  expect_identical(env[["R_USER_CONFIG_DIR"]], config_dir)
  expect_identical(env[["R_USER_CACHE_DIR"]], cache_dir)
  expect_identical(
    unname(env[c("RAVE_PROFILE_R_USER_DATA_DIR", "RAVE_PROFILE_R_USER_CONFIG_DIR", "RAVE_PROFILE_R_USER_CACHE_DIR")]),
    c(data_dir, config_dir, cache_dir)
  )
  expect_false(dir.exists(config_dir))
  expect_false(dir.exists(file.path(fx$root, "my data")))

  # An empty field is the same as no field
  empty <- named
  empty[c("paths/r_user_data", "paths/r_user_config", "paths/r_user_cache")] <- ""
  env <- pkg_profile_env(write_test_profile(profile, empty))
  expect_identical(env[["R_USER_DATA_DIR"]], shared)
  expect_false("R_USER_CONFIG_DIR" %in% names(env))
  expect_false("R_USER_CACHE_DIR" %in% names(env))
})

test_that("a profile that names no config or cache folder gives back the one another profile gave", {
  skip_on_os("windows")
  skip_if_not_installed("withr")
  fx <- new_test_root()
  path <- write_test_profile(file.path(fx$root, "profiles", "rave.dcf"), design_fields(fx$root, fx$build))
  # As in a `rave run` shell of a profile that named both folders
  asNamespace("withr")$local_envvar(
    R_USER_CONFIG_DIR = "/profile/config", RAVE_PROFILE_R_USER_CONFIG_DIR = "/profile/config",
    R_USER_CACHE_DIR = "/profile/cache", RAVE_PROFILE_R_USER_CACHE_DIR = "/profile/cache"
  )
  env <- pkg_profile_env(path)
  expect_true(all(c("R_USER_CONFIG_DIR", "R_USER_CACHE_DIR", "RAVE_PROFILE_R_USER_CONFIG_DIR",
                    "RAVE_PROFILE_R_USER_CACHE_DIR") %in% names(env)))
  expect_true(all(is.na(env[c("R_USER_CONFIG_DIR", "R_USER_CACHE_DIR", "RAVE_PROFILE_R_USER_CONFIG_DIR",
                              "RAVE_PROFILE_R_USER_CACHE_DIR")])))

  # A folder the account set itself since (in ~/.Renviron, say) is its own: left alone
  asNamespace("withr")$local_envvar(R_USER_CONFIG_DIR = "/my own/config", R_USER_CACHE_DIR = "/my own/cache")
  env <- pkg_profile_env(path)
  expect_false("R_USER_CONFIG_DIR" %in% names(env))
  expect_false("R_USER_CACHE_DIR" %in% names(env))
})

test_that("without build/root, set_config_dir and set_cache_dir still give each account a folder, unless the profile names one", {
  skip_on_os("windows")
  skip_if_not_installed("withr")
  asNamespace("withr")$local_envvar(
    R_USER_CONFIG_DIR = NA, R_USER_CACHE_DIR = NA,
    RAVE_PROFILE_R_USER_CONFIG_DIR = NA, RAVE_PROFILE_R_USER_CACHE_DIR = NA
  )
  fx <- new_test_root()
  fields <- design_fields(fx$root, fx$build)
  fields <- fields[names(fields) != "build/root"]
  root <- normalizePath(fx$root)
  env_of <- function(fields) {
    config <- expand_profile_paths(read_profile(write_test_profile(file.path(fx$root, "lab.dcf"), fields)), user = "alice")
    profile_env(config, profile_name = "lab.dcf", set_config_dir = TRUE, set_cache_dir = TRUE, user = "alice")
  }
  env <- env_of(fields)
  expect_identical(env[["R_USER_CONFIG_DIR"]], file.path(root, "UserPreferences", "alice", "config"))
  expect_identical(env[["R_USER_CACHE_DIR"]], file.path(root, "UserPreferences", "alice", "cache"))
  env <- env_of(c(fields, "paths/r_user_config" = "/lab/{user}/config"))
  expect_identical(env[["R_USER_CONFIG_DIR"]], "/lab/alice/config")
  expect_identical(env[["R_USER_CACHE_DIR"]], file.path(root, "UserPreferences", "alice", "cache"))
})

test_that("account_r_dir() is R's own folder, never one an applied profile gave", {
  skip_on_os("windows")
  skip_if_not_installed("withr")
  asNamespace("withr")$local_envvar(
    XDG_CACHE_HOME = NA, R_USER_CACHE_DIR = "/my own/cache", RAVE_PROFILE_R_USER_CACHE_DIR = NA
  )
  expect_identical(account_r_dir("cache"), "/my own/cache")
  # another profile's note does not make the account's folder a profile's
  asNamespace("withr")$local_envvar(RAVE_PROFILE_R_USER_CACHE_DIR = "/profile/cache")
  expect_identical(account_r_dir("cache"), "/my own/cache")

  asNamespace("withr")$local_envvar(R_USER_CACHE_DIR = "/profile/cache")
  own <- account_r_dir("cache")
  asNamespace("withr")$local_envvar(R_USER_CACHE_DIR = NA)
  expect_identical(own, dirname(dirname(tools::R_user_dir("ravemanager", "cache"))))
  expect_false(identical(own, "/profile/cache"))
  # the variable is as it was
  asNamespace("withr")$local_envvar(R_USER_CACHE_DIR = "/profile/cache")
  account_r_dir("cache")
  expect_identical(Sys.getenv("R_USER_CACHE_DIR"), "/profile/cache")
})

test_that("profile_problems() checks the shape of the paths/r_user_* fields when they are there", {
  root <- tempfile("rave-r-dirs-")
  dir.create(root)
  on.exit(unlink(root, recursive = TRUE), add = TRUE)
  for (key in c("r_user_data", "r_user_config", "r_user_cache")) {
    problems <- function(value) {
      paths <- list(share_root = root, runtime_root = "/r", data = "/d", raw = "/w", bids = "/b")
      paths[[key]] <- value
      profile_problems(list(paths = paths))
    }
    field <- paste0("paths/", key)
    expect_identical(problems(NULL), character())
    expect_identical(problems(""), character())
    expect_identical(problems("~/Library/Caches/org.R-project.R"), character())
    expect_identical(problems("/Applications/rave/UserPreferences/shared/users/{user}/config"), character())
    expect_identical(problems("here/there"), sprintf("%s here/there must start with / or ~/", field))
    expect_identical(problems("~other/x"), sprintf("%s ~other/x must start with / or ~/", field))
    expect_match(problems("./x"), paste0("config.paths.", key), fixed = TRUE)
    expect_match(problems(TRUE), paste0("config.paths.", key), fixed = TRUE)
  }
})

test_that("a folder a profile names that the account has anyway is not noted as the profile's", {
  skip_on_os("windows")
  skip_if_not_installed("withr")
  fx <- new_test_root()
  fields <- design_fields(fx$root, fx$build)
  profile <- file.path(fx$root, "profiles", "rave.dcf")
  own <- file.path(normalizePath(fx$root), "own cache")
  dir.create(own)
  # The account's own cache folder (set in ~/.Renviron, say), which the
  # profile names too, written another way
  asNamespace("withr")$local_envvar(
    R_USER_CACHE_DIR = paste0(own, "/"), RAVE_PROFILE_R_USER_CACHE_DIR = "/another/profile"
  )
  env <- pkg_profile_env(write_test_profile(profile, c(fields, "paths/r_user_cache" = own)))
  expect_identical(env[["R_USER_CACHE_DIR"]], own)
  expect_true("RAVE_PROFILE_R_USER_CACHE_DIR" %in% names(env))
  expect_true(is.na(env[["RAVE_PROFILE_R_USER_CACHE_DIR"]]))
  # so the account's own folder is still known once the profile is applied
  asNamespace("withr")$local_envvar(R_USER_CACHE_DIR = own, RAVE_PROFILE_R_USER_CACHE_DIR = NA)
  expect_identical(account_r_dir("cache"), own)
  expect_identical(current_r_dir("cache"), own)

  # A folder that is not the account's is noted
  other <- file.path(normalizePath(fx$root), "other cache")
  env <- pkg_profile_env(write_test_profile(profile, c(fields, "paths/r_user_cache" = other)))
  expect_identical(env[["RAVE_PROFILE_R_USER_CACHE_DIR"]], other)
})

test_that("ensure_profile_r_dirs() makes the folders a profile names, and drops one it cannot use, with a warning", {
  skip_on_os("windows")
  base <- tempfile("rave-r-dirs-")
  dir.create(base)
  on.exit(unlink(base, recursive = TRUE), add = TRUE)
  home <- file.path(base, "home")
  config <- list(paths = list(
    share_root = base, r_user_data = file.path(base, "a", "data"), r_user_cache = "~/c"
  ))
  expect_silent(out <- ensure_profile_r_dirs(config, home = home))
  expect_identical(out, config)
  expect_true(dir.exists(file.path(base, "a", "data")))
  expect_true(dir.exists(file.path(home, "c")))
  # nothing is made for a profile that names no folder
  expect_silent(expect_identical(ensure_profile_r_dirs(list(paths = list(share_root = base))),
                                 list(paths = list(share_root = base))))

  # A file is where the folder would be: it cannot be made
  writeLines("x", file.path(base, "a file"))
  config$paths$r_user_config <- file.path(base, "a file", "config")
  expect_warning(
    out <- ensure_profile_r_dirs(config, home = home),
    "paths/r_user_config names .* for R's config files, which cannot be created"
  )
  expect_null(out$paths$r_user_config)
  expect_identical(out$paths$r_user_data, config$paths$r_user_data)
  expect_identical(out$paths$r_user_cache, "~/c")
})

test_that("same_folder() tells whether two paths name one folder", {
  skip_on_os("windows")
  base <- tempfile("rave-same-")
  dir.create(file.path(base, "a"), recursive = TRUE)
  on.exit(unlink(base, recursive = TRUE), add = TRUE)
  file.symlink(file.path(base, "a"), file.path(base, "link"))
  expect_true(same_folder(file.path(base, "a"), file.path(base, "a/")))
  expect_true(same_folder(file.path(base, "a"), file.path(base, "link")))
  expect_false(same_folder(file.path(base, "a"), file.path(base, "b")))
  expect_true(same_folder(file.path(base, "missing"), file.path(base, "missing")))
  expect_false(same_folder(file.path(base, "a"), ""))
})

test_that("link_shared_ants() links a profile's own data folder to the shared YAEL templates, and nothing else", {
  skip_on_os("windows")
  base <- normalizePath(tempfile("rave-ants-"), mustWork = FALSE)
  dir.create(base)
  base <- normalizePath(base)
  on.exit(unlink(base, recursive = TRUE), add = TRUE)
  shared <- file.path(base, "shared")
  own <- file.path(base, "own")
  data_dir <- file.path(base, "profile data")
  for (folder in c(shared, own, data_dir)) {
    dir.create(folder)
  }
  linked <- function(folder) {
    target <- Sys.readlink(file.path(folder, "R", "rpyANTs"))
    !is.na(target) && nzchar(target)
  }
  # The shared folder has no YAEL templates yet: no link (and no warning)
  expect_silent(expect_false(link_shared_ants(data_dir, shared, own_data = own)))
  expect_false(linked(data_dir))

  dir.create(file.path(shared, "R", "rpyANTs", "templates"), recursive = TRUE)
  # The shared folder itself, and the account's own R data folder: no link
  expect_false(link_shared_ants(shared, shared, own_data = own))
  expect_false(linked(shared))
  expect_false(link_shared_ants(own, shared, own_data = own))
  expect_false(file.exists(file.path(own, "R")))

  expect_true(link_shared_ants(data_dir, shared, own_data = own))
  expect_identical(normalizePath(file.path(data_dir, "R", "rpyANTs")), file.path(shared, "R", "rpyANTs"))
  # at the next start the link is kept
  expect_false(link_shared_ants(data_dir, shared, own_data = own))
  expect_true(linked(data_dir))

  # A link to a folder that is gone is the profile's: kept
  other <- file.path(base, "other data")
  dir.create(file.path(other, "R"), recursive = TRUE)
  file.symlink(file.path(base, "gone"), file.path(other, "R", "rpyANTs"))
  expect_false(link_shared_ants(other, shared, own_data = own))
  expect_identical(Sys.readlink(file.path(other, "R", "rpyANTs")), file.path(base, "gone"))

  # A link that cannot be made is a warning, not an error
  blocked <- file.path(base, "blocked")
  dir.create(file.path(blocked, "R"), recursive = TRUE)
  Sys.chmod(file.path(blocked, "R"), "0555")
  on.exit(Sys.chmod(file.path(blocked, "R"), "0755"), add = TRUE, after = FALSE)
  skip_if(file.access(file.path(blocked, "R"), 2L) == 0L, "this account can write to a read-only folder")
  expect_warning(made <- link_shared_ants(blocked, shared, own_data = own), "YAEL's templates could not be linked")
  expect_false(made)
})

test_that("seed_build_profile(link = FALSE) unpacks the build's snippets though a shared folder is there", {
  skip_on_os("windows")
  base <- tempfile("rave-seed-")
  build <- file.path(base, "r4.6")
  dir.create(file.path(build, "share"), recursive = TRUE)
  on.exit(unlink(base, recursive = TRUE), add = TRUE)
  writeLines("zip", file.path(build, "share", "rave-gists.zip"))
  shared <- shared_snippet_dir(build)
  dir.create(shared, recursive = TRUE)
  snippet_dir <- file.path(base, "cache", "R", "raveio", "rave-gists-main")
  unpacked <- character()
  stub <- function(path) {
    unpacked <<- c(unpacked, path)
    dir.create(snippet_dir, recursive = TRUE)
  }
  actions <- seed_build_profile(build, snippet_dir, install_snippet = stub, link = FALSE)
  expect_match(actions, "^unpacked ")
  expect_identical(unpacked, file.path(build, "share", "rave-gists.zip"))
  expect_identical(Sys.readlink(snippet_dir), "")
  # what the account has is kept at the next start
  expect_identical(seed_build_profile(build, snippet_dir, install_snippet = stub, link = FALSE), character())
  expect_length(unpacked, 1L)
})
