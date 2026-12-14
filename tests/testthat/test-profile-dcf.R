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
