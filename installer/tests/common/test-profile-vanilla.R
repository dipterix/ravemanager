# Tests for the profile of a RAVE installed without the RAVE installer (a
# "vanilla" RAVE): R/profile-vanilla.R. Every folder is under a scratch home
# (cli_test_home()); nothing here reads or writes the real home folder or
# /Applications/rave.
#
# macOS makes `local.dcf`, with the account's R library and R's own folders;
# Windows makes `user.dcf`, with its data folders only (`with_library`). Both
# are tested on every system.


# A made-up R package in a library: profile_problems() only looks for its
# DESCRIPTION
fake_package <- function(library, name) {
  dir.create(file.path(library, name), recursive = TRUE, showWarnings = FALSE)
  writeLines(c(paste("Package:", name), "Version: 0.0.1"), file.path(library, name, "DESCRIPTION"))
  invisible(file.path(library, name))
}

# A folder with one file in it
fake_folder <- function(path, file = "file.txt", text = basename(path)) {
  dir.create(path, recursive = TRUE, showWarnings = FALSE)
  writeLines(text, file.path(path, file))
  invisible(path)
}

# A template brain: a folder that holds `mri`
fake_brain <- function(folder, name) {
  fake_folder(file.path(folder, name, "mri"), "T1.mgz", name)
  invisible(file.path(folder, name))
}

plain <- function(path) gsub("/+", "/", path)

# An installation and an account, all under one scratch folder:
# - root: the installer's profile rave.dcf (make_test_profile()), with the
#   bundle's library (rave and ravemanager in it), the template brain N27 in
#   the shared folder, and a runtime folder that keeps its {user_md5} token
# - home: the account's home folder, with a vanilla RAVE: its R library
#   (rave and ravemanager), and R's own three folders
# - target, user_target: local.dcf and user.dcf among the account's profiles
# - facts: what a plain R of the account has (plain_r_facts())
vanilla_world <- function(ravemanager = TRUE, rave = TRUE) {
  base <- cli_test_home()
  root <- file.path(base, "apps rave", "root")
  dir.create(root, recursive = TRUE)
  bundle_library <- file.path(root, "library")
  fake_package(bundle_library, "rave")
  fake_package(bundle_library, "ravemanager")
  installer <- make_test_profile(root, "rave.dcf", extra = list(
    "paths/library" = bundle_library,
    "threeBrain/template_subject" = "N27"
  ))
  shared <- file.path(root, "share", "UserPreferences", "shared", "data")
  fake_brain(file.path(shared, "R", "threeBrain"), "N27")

  home <- file.path(base, "home with space")
  if (test_on_windows()) {
    local <- file.path(home, "AppData", "Local")
    roaming <- file.path(home, "AppData", "Roaming")
    library <- file.path(local, "R", "win-library", "4.6")
    own <- c(data = file.path(roaming, "R", "data"), config = file.path(roaming, "R", "config"),
             cache = file.path(local, "R", "cache"))
    profiles <- file.path(roaming, "RAVE", "profiles")
  } else {
    library <- file.path(home, "Library", "R", "arm64", "4.6", "library")
    # NOTE: OS-specific
    # R's own folders, as tools::R_user_dir() has them without R/<package>: the
    # XDG folders on Linux
    own <- if (test_on_linux()) {
      c(data = file.path(home, ".local", "share"), config = file.path(home, ".config"),
        cache = file.path(home, ".cache"))
    } else {
      c(
        data = file.path(home, "Library", "Application Support", "org.R-project.R"),
        config = file.path(home, "Library", "Preferences", "org.R-project.R"),
        cache = file.path(home, "Library", "Caches", "org.R-project.R")
      )
    }
    profiles <- if (test_on_linux()) {
      file.path(home, ".local", "share", "RAVE", "profiles")
    } else {
      file.path(home, "Library", "Application Support", "RAVE", "profiles")
    }
  }
  dir.create(library, recursive = TRUE)
  if (rave) fake_package(library, "rave")
  if (ravemanager) fake_package(library, "ravemanager")
  for (folder in own) dir.create(folder, recursive = TRUE)
  r_library <- file.path(base, "R own library")
  dir.create(r_library)
  list(
    base = base, root = root, installer = installer, bundle_library = bundle_library, shared = shared,
    home = home, library = library, own = own,
    target = file.path(profiles, "local.dcf"), user_target = file.path(profiles, "user.dcf"),
    facts = list(lib_paths = c(bundle_library, library, r_library), data = own[["data"]],
                 config = own[["config"]], cache = own[["cache"]])
  )
}

# The account's RAVE settings file, as ravepipeline writes it
write_settings <- function(world, lines) {
  folder <- file.path(world$own[["config"]], "R", "raveio")
  dir.create(folder, recursive = TRUE, showWarnings = FALSE)
  writeLines(lines, file.path(folder, "settings.yaml"))
}

data_fields <- c("paths/data", "paths/raw", "paths/bids")
changed_fields <- c("paths/library", "paths/r_user_data", "paths/r_user_config", "paths/r_user_cache", data_fields)

# RAVE's own data folders in the account's home, where its settings name none
default_data_dirs <- function(world) {
  c(data = plain(file.path(world$home, "rave_data", "data_dir")),
    raw = plain(file.path(world$home, "rave_data", "raw_dir")),
    bids = plain(file.path(world$home, "rave_data", "bids_dir")))
}

# A folder this account cannot write in, standing for a disk that is not
# there (skips for an account that can write it anyway, such as root)
locked_folder <- function(world, env = parent.frame()) {
  folder <- file.path(world$base, "locked")
  dir.create(folder)
  lock_folder(folder, env = env)
  plain(folder)
}

# Makes the world's home folder the account's, until the test that calls this
# ends. On Windows the registry names the account's Documents folder, which no
# test may read.
use_home <- function(world, env = parent.frame()) {
  asNamespace("withr")$local_envvar(home_vars(world$home), .local_envir = env)
  testthat::local_mocked_bindings(
    windows_documents = function(home) ravemanager:::file_path(world$home, "Documents"), .env = env
  )
}

# The YAEL templates RAVE offers by name
offered_ants <- c("mni_icbm152_nlin_asym_09a", "mni_icbm152_nlin_asym_09b", "fsaverage")

# make_vanilla_profile(), vanilla_setup() and vanilla_report() for `world`:
# local.dcf with the account's library, or user.dcf without
make_profile <- function(world, ..., installer = world$installer, with_library = TRUE) {
  target <- if (with_library) world$target else world$user_target
  ravemanager:::make_vanilla_profile(installer, target, world$facts, home = world$home,
                                     with_library = with_library, ...)
}
set_up <- function(world, ..., ants = offered_ants, with_library = TRUE) {
  target <- if (with_library) world$target else world$user_target
  ravemanager:::vanilla_setup(world$installer, home = world$home, facts = world$facts, target = target,
                              ants = ants, with_library = with_library, ...)
}
report <- function(result, with_library = TRUE) {
  ravemanager:::vanilla_report(result, with_library = with_library)
}

# ---- The vanilla library -----------------------------------------------------

test_that("vanilla_library() is the first library with rave, the bundle's aside", {
  world <- vanilla_world()
  other <- file.path(world$base, "other library")
  fake_package(other, "rave")
  empty <- file.path(world$base, "empty library")
  dir.create(empty)

  expect_identical(
    ravemanager:::vanilla_library(c(world$bundle_library, empty, world$library, other), world$bundle_library),
    world$library
  )
  expect_identical(ravemanager:::vanilla_library(c(other, world$library), world$bundle_library), other)
  # The bundle's library under another spelling (a link, as /Applications/rave/current is)
  link <- file.path(world$base, "current")
  ravemanager:::link_folder(world$root, link)
  expect_identical(
    ravemanager:::vanilla_library(c(file.path(link, "library"), world$library), world$bundle_library),
    world$library
  )
  # Without a bundle library every library counts
  expect_identical(ravemanager:::vanilla_library(c(world$bundle_library, world$library), ""), world$bundle_library)
  # None has rave
  expect_identical(ravemanager:::vanilla_library(c(world$bundle_library, empty), world$bundle_library), "")
  expect_identical(ravemanager:::vanilla_library(character(), world$bundle_library), "")
  expect_identical(ravemanager:::vanilla_library(file.path(world$base, "gone"), world$bundle_library), "")
})

# ---- The data folders --------------------------------------------------------

test_that("read_flat_settings() reads the top-level key: value lines of a settings file", {
  path <- tempfile("settings-", fileext = ".yaml")
  on.exit(unlink(path))
  writeLines(c(
    "data_dir: /Volumes/Lab Data/rave/data_dir",
    "raw_data_dir: '/Volumes/it''s/raw'",
    "bids_data_dir: \"/Volumes/a \\\"b\\\"/bids\"",
    "max_worker: 8",
    "drive_speed:",
    "- 50.0",
    "- 20.0",
    "nested:",
    "  data_dir: /not/this/one",
    "empty_value: ",
    "# data_dir: /a/comment"
  ), path)
  settings <- ravemanager:::read_flat_settings(path)
  expect_identical(settings[["data_dir"]], "/Volumes/Lab Data/rave/data_dir")
  expect_identical(settings[["raw_data_dir"]], "/Volumes/it's/raw")
  expect_identical(settings[["bids_data_dir"]], "/Volumes/a \"b\"/bids")
  expect_identical(settings[["max_worker"]], "8")
  expect_false("drive_speed" %in% names(settings))
  expect_false("nested" %in% names(settings))
  expect_identical(sum(names(settings) == "data_dir"), 1L)

  expect_identical(ravemanager:::read_flat_settings(tempfile("none-")), character())
  expect_identical(ravemanager:::read_flat_settings(tempdir()), character())
})

test_that("vanilla_data_dirs() takes the vanilla RAVE's folders from its settings file", {
  world <- vanilla_world()
  admin <- c(data = full("/admin/data"), raw = full("/admin/raw"), bids = full("/admin/bids"))
  defaults <- default_data_dirs(world)
  # No settings file: RAVE's own defaults in the account's home
  expect_identical(ravemanager:::vanilla_data_dirs(world$own[["config"]], admin, world$home), defaults)

  write_settings(world, c(
    paste("data_dir:", full("/Volumes/Lab Data/data_dir/")),
    "raw_data_dir: ~/my rave/raw_dir",
    "bids_data_dir: relative/bids"
  ))
  dirs <- ravemanager:::vanilla_data_dirs(world$own[["config"]], admin, world$home)
  expect_identical(names(dirs), c("data", "raw", "bids"))
  expect_identical(dirs[["data"]], full("/Volumes/Lab Data/data_dir"))
  expect_identical(dirs[["raw"]], plain(file.path(world$home, "my rave", "raw_dir")))
  # Not a full path: the default
  expect_identical(dirs[["bids"]], defaults[["bids"]])

  # A folder the settings file has from the installer's profile is not the
  # vanilla RAVE's: the default instead. Empty and null values too.
  write_settings(world, c(paste("data_dir:", full("/admin/data/")), "raw_data_dir: ~",
                          paste("bids_data_dir:", full("/mine/bids"))))
  dirs <- ravemanager:::vanilla_data_dirs(world$own[["config"]], admin, world$home)
  expect_identical(dirs[["data"]], defaults[["data"]])
  expect_identical(dirs[["raw"]], defaults[["raw"]])
  expect_identical(dirs[["bids"]], full("/mine/bids"))

  skip_if_not_windows()
  # As R writes them there, and a folder in Documents, R's other "~"
  dir.create(file.path(world$home, "Documents", "rave_data", "raw_dir"), recursive = TRUE)
  write_settings(world, c("data_dir: D:\\Lab Data\\data_dir\\", "raw_data_dir: ~/rave_data/raw_dir",
                          "bids_data_dir: \\\\server\\lab\\bids"))
  dirs <- ravemanager:::vanilla_data_dirs(world$own[["config"]], admin, world$home)
  expect_identical(dirs[["data"]], "D:/Lab Data/data_dir")
  expect_identical(dirs[["raw"]], plain(file.path(world$home, "Documents", "rave_data", "raw_dir")))
  expect_identical(dirs[["bids"]], "//server/lab/bids")
})

# ---- local.dcf ---------------------------------------------------------------

test_that("make_vanilla_profile() writes the admin's profile with the library, R's folders and the data folders changed", {
  world <- vanilla_world()
  locked <- locked_folder(world)
  write_settings(world, c(sprintf("data_dir: %s/data_dir/", locked), "raw_data_dir: ~/my rave/raw_dir"))
  dir.create(file.path(world$home, "my rave", "raw_dir"), recursive = TRUE)
  dir.create(file.path(world$home, "rave_data", "bids_dir"), recursive = TRUE)
  result <- make_profile(world)

  expect_true(result$found)
  expect_identical(result$library, world$library)
  expect_identical(result$path, world$target)
  expect_true(result$saved)
  expect_false(result$kept)
  expect_true(file.exists(world$target))

  admin <- ravemanager:::read_dcf_record(world$installer)
  written <- ravemanager:::read_dcf_record(world$target)
  expect_identical(written[["paths/library"]], world$library)
  expect_identical(written[["paths/r_user_data"]], world$own[["data"]])
  expect_identical(written[["paths/r_user_config"]], world$own[["config"]])
  expect_identical(written[["paths/r_user_cache"]], world$own[["cache"]])
  expect_identical(written[["paths/data"]], file.path(locked, "data_dir"))
  expect_identical(written[["paths/raw"]], plain(file.path(world$home, "my rave", "raw_dir")))
  expect_identical(written[["paths/bids"]], plain(file.path(world$home, "rave_data", "bids_dir")))
  # Everything else is the admin's, as written (the {user_md5} token included)
  rest <- setdiff(names(admin), changed_fields)
  expect_true(length(rest) > 3L)
  expect_identical(written[rest], admin[rest])
  expect_match(written[["paths/runtime_root"]], "{user_md5}", fixed = TRUE)
  expect_setequal(names(written), union(names(admin), changed_fields))
  expect_identical(result$fields, written)
  # A data folder that cannot be made (a disk that is not there) is a problem
  # that is reported; the file is written all the same
  expect_identical(result$problems, sprintf("paths/data %s/data_dir does not exist and cannot be created", locked))
})

test_that("a vanilla profile without problems says so, and passes the profile check", {
  world <- vanilla_world()
  result <- make_profile(world)
  expect_true(result$saved)
  expect_identical(result$problems, character())
  expect_identical(ravemanager:::validate_profile_file(world$target), character())
  # The profile applies: its variables are the vanilla RAVE's
  env <- ravemanager:::pkg_profile_env(world$target)
  expect_identical(plain(env[["R_USER_DATA_DIR"]]), plain(true_path(world$own[["data"]])))
  expect_identical(plain(env[["RAVE_LIB_PATH"]]), plain(true_path(world$library)))
})

test_that("make_vanilla_profile() finds no vanilla RAVE when only the bundle's library has rave", {
  world <- vanilla_world(rave = FALSE)
  result <- make_profile(world)
  expect_false(result$found)
  expect_identical(result$library, "")
  expect_false(result$saved)
  expect_false(result$kept)
  expect_identical(result$searched, world$facts$lib_paths)
  expect_false(file.exists(world$target))
  expect_false(dir.exists(dirname(world$target)))
})

test_that("a vanilla library without ravemanager is reported, and no file is made", {
  world <- vanilla_world(ravemanager = FALSE)
  result <- make_profile(world)
  expect_true(result$found)
  expect_identical(result$library, world$library)
  expect_false(result$saved)
  expect_false(result$kept)
  expect_identical(result$problems, sprintf("paths/library %s has no ravemanager package", world$library))
  expect_false(file.exists(world$target))
})

test_that("a local.dcf that is there is kept, unless overwrite", {
  world <- vanilla_world()
  dir.create(dirname(world$target), recursive = TRUE)
  writeLines(c("# mine", "paths/data: /my/own"), world$target)
  before <- readLines(world$target)

  result <- make_profile(world)
  expect_true(result$found)
  expect_true(result$kept)
  expect_false(result$saved)
  expect_identical(readLines(world$target), before)

  again <- make_profile(world, overwrite = TRUE)
  expect_true(again$saved)
  expect_false(again$kept)
  expect_identical(ravemanager:::read_dcf_record(world$target)[["paths/library"]], world$library)
  expect_identical(list.files(dirname(world$target), all.files = TRUE, no.. = TRUE), "local.dcf")
})

test_that("a dry run writes nothing and says what it would write", {
  world <- vanilla_world()
  result <- make_profile(world, dry_run = TRUE)
  expect_true(result$found)
  expect_false(result$saved)
  expect_false(result$kept)
  expect_identical(result$fields[["paths/library"]], world$library)
  expect_identical(result$problems, character())
  expect_false(dir.exists(dirname(world$target)))

  # With a file there, a dry run says it is kept
  dir.create(dirname(world$target), recursive = TRUE)
  writeLines("paths/data: /my/own", world$target)
  kept <- make_profile(world, dry_run = TRUE)
  expect_true(kept$kept)
  expect_identical(readLines(world$target), "paths/data: /my/own")
  # ... and with overwrite that it would be written, and it is not
  would <- make_profile(world, overwrite = TRUE, dry_run = TRUE)
  expect_false(would$kept)
  expect_false(would$saved)
  expect_identical(readLines(world$target), "paths/data: /my/own")
})

test_that("a template brain that is about to be copied is not a problem", {
  world <- vanilla_world()
  unlink(file.path(world$shared, "R", "threeBrain", "N27"), recursive = TRUE)
  missing <- make_profile(world, dry_run = TRUE)
  expect_identical(missing$problems, "threeBrain/template_subject N27 is not an installed template brain")
  pending <- make_profile(world, dry_run = TRUE, pending_brains = c("bert", "N27"))
  expect_identical(pending$problems, character())
})

test_that("make_vanilla_profile() stops when the installer's profile is not there", {
  world <- vanilla_world()
  expect_error(
    make_profile(world, installer = file.path(world$root, "gone.dcf")),
    "The RAVE installer's profile is not there or cannot be read", fixed = TRUE
  )
  expect_false(file.exists(world$target))
})

# ---- user.dcf ----------------------------------------------------------------

test_that("user.dcf is the installer's profile with the account's data folders, whatever its R library has", {
  world <- vanilla_world(rave = FALSE)
  raw <- plain(file.path(world$base, "lab disk", "raw_dir"))
  dir.create(raw, recursive = TRUE)
  write_settings(world, paste("raw_data_dir:", raw))
  result <- make_profile(world, with_library = FALSE)
  expect_true(result$found)
  expect_true(result$saved)
  expect_identical(result$library, "")
  expect_identical(result$path, world$user_target)
  expect_identical(result$problems, character())

  admin <- ravemanager:::read_dcf_record(world$installer)
  written <- ravemanager:::read_dcf_record(world$user_target)
  expect_identical(result$fields, written)
  expect_identical(names(written), names(admin))
  expect_identical(unname(written[data_fields]), unname(replace(default_data_dirs(world), "raw", raw)))
  # Its library, R's folders and the rest are the installer's, as written
  rest <- setdiff(names(admin), data_fields)
  expect_identical(written[rest], admin[rest])
  expect_identical(ravemanager:::validate_profile_file(world$user_target), character())
})

test_that("user.dcf is made when one of the data folders is there, and kept from then on", {
  world <- vanilla_world()
  none <- make_profile(world, with_library = FALSE)
  expect_false(none$found)
  expect_false(none$saved)
  expect_identical(none$searched, unname(default_data_dirs(world)))
  expect_false(dir.exists(dirname(world$user_target)))

  dir.create(file.path(world$home, "rave_data", "bids_dir"), recursive = TRUE)
  expect_true(make_profile(world, with_library = FALSE)$saved)
  before <- readLines(world$user_target)
  write_settings(world, paste("data_dir:", plain(file.path(world$base, "elsewhere"))))
  kept <- make_profile(world, with_library = FALSE)
  expect_true(kept$kept)
  expect_false(kept$saved)
  expect_identical(readLines(world$user_target), before)
  again <- make_profile(world, with_library = FALSE, overwrite = TRUE)
  expect_true(again$saved)
  expect_identical(ravemanager:::read_dcf_record(world$user_target)[["paths/data"]],
                   plain(file.path(world$base, "elsewhere")))
})

# ---- The template models -----------------------------------------------------

# The account's own templates, as a vanilla RAVE keeps them
vanilla_templates <- function(world) {
  brains <- file.path(world$own[["data"]], "R", "threeBrain", "templates")
  fake_brain(brains, "N27")
  fake_brain(brains, "bert")
  fake_folder(file.path(brains, "my brain", "surf"), "lh.pial")
  fake_folder(file.path(brains, "__MACOSX", "N27", "mri"))
  fake_folder(file.path(brains, "not a brain"))
  writeLines("zip", file.path(brains, "N27_fs.zip"))
  writeLines("x", file.path(brains, "script.R"))
  fake_folder(file.path(brains, "templates", "mni_icbm152_nlin_asym_09b", "atlases"))
  fake_folder(file.path(brains, "templates", "mni_icbm152_nlin_asym_09a", "atlases"))
  fake_folder(file.path(brains, "templates", "__MACOSX"))
  fake_folder(file.path(brains, "templates", "something_src"))
  writeLines("zip", file.path(brains, "templates", "archive.zip"))
  prototypes <- file.path(brains, "prototypes")
  dir.create(prototypes)
  writeLines("{}", file.path(prototypes, "SPENCER-126.json"))
  writeLines("{}", file.path(prototypes, "Precision33x31.json"))
  writeLines("{}", file.path(prototypes, "SPENCER-126.json.261022_230821.bkup"))
  fake_folder(file.path(prototypes, "old"), "OLD.json", "{}")
  ants <- file.path(world$own[["data"]], "R", "rpyANTs", "templates")
  fake_folder(file.path(ants, "mni_icbm152_nlin_asym_09a"))
  fake_folder(file.path(ants, "mni_icbm152_nlin_asym_09b"))
  fake_folder(file.path(ants, "mni_icbm152_nlin_asym_09a_src"))
  fake_folder(file.path(ants, "__MACOSX"))
  fake_folder(file.path(ants, "not_offered"))
  writeLines("zip", file.path(ants, "mni.zip"))
  # What the bundle has already
  fake_folder(file.path(world$shared, "R", "threeBrain", "templates", "mni_icbm152_nlin_asym_09b"))
  dir.create(file.path(world$shared, "R", "threeBrain", "prototypes"))
  writeLines("{\"bundle\": true}", file.path(world$shared, "R", "threeBrain", "prototypes", "Precision33x31.json"))
  fake_folder(file.path(world$shared, "R", "rpyANTs", "templates", "mni_icbm152_nlin_asym_09b"))
  invisible(brains)
}

test_that("vanilla_brain_dir() is the older folder in rave_data when it is there", {
  world <- vanilla_world()
  expect_identical(
    plain(ravemanager:::vanilla_brain_dir(world$own[["data"]], world$home)),
    plain(file.path(world$own[["data"]], "R", "threeBrain", "templates"))
  )
  older <- file.path(world$home, "rave_data", "others", "three_brain")
  dir.create(older, recursive = TRUE)
  expect_identical(plain(ravemanager:::vanilla_brain_dir(world$own[["data"]], world$home)), plain(older))
})

test_that("vanilla_template_copies() lists what the account has and the bundle lacks", {
  world <- vanilla_world()
  brains <- vanilla_templates(world)
  copies <- ravemanager:::vanilla_template_copies(world$own[["data"]], world$shared, world$home, offered_ants)
  expect_identical(names(copies), c("kind", "name", "from", "to"))
  expect_identical(copies$kind, c(
    "template brain", "template brain", "MNI template data", "electrode prototype", "YAEL template"
  ))
  expect_identical(copies$name, c(
    "bert", "my brain", "mni_icbm152_nlin_asym_09a", "SPENCER-126.json", "mni_icbm152_nlin_asym_09a"
  ))
  expect_identical(plain(copies$from), plain(c(
    file.path(brains, "bert"), file.path(brains, "my brain"),
    file.path(brains, "templates", "mni_icbm152_nlin_asym_09a"),
    file.path(brains, "prototypes", "SPENCER-126.json"),
    file.path(world$own[["data"]], "R", "rpyANTs", "templates", "mni_icbm152_nlin_asym_09a")
  )))
  shared_brains <- file.path(world$shared, "R", "threeBrain")
  expect_identical(plain(copies$to), plain(c(
    file.path(shared_brains, "bert"), file.path(shared_brains, "my brain"),
    file.path(shared_brains, "templates", "mni_icbm152_nlin_asym_09a"),
    file.path(shared_brains, "prototypes", "SPENCER-126.json"),
    file.path(world$shared, "R", "rpyANTs", "templates", "mni_icbm152_nlin_asym_09a")
  )))
  expect_null(attr(copies, "note"))

  # A list of YAEL templates that cannot be read: none is copied, and it says so
  unreadable <- structure(character(), problem = "Could not read the list of ANTs templates from rpyANTs: boom")
  copies <- ravemanager:::vanilla_template_copies(world$own[["data"]], world$shared, world$home, unreadable)
  expect_false("YAEL template" %in% copies$kind)
  expect_identical(nrow(copies), 4L)
  expect_match(attr(copies, "note"), "Could not read the list of ANTs templates from rpyANTs: boom", fixed = TRUE)

  # An account without templates, and one whose R data folder is the bundle's
  empty <- vanilla_world()
  none <- ravemanager:::vanilla_template_copies(empty$own[["data"]], empty$shared, empty$home, offered_ants)
  expect_identical(nrow(none), 0L)
  expect_identical(names(none), c("kind", "name", "from", "to"))
  same <- ravemanager:::vanilla_template_copies(world$shared, world$shared, world$home, offered_ants)
  expect_identical(nrow(same), 0L)
})

test_that("the older template folder in rave_data is the one copied from", {
  world <- vanilla_world()
  vanilla_templates(world)
  older <- file.path(world$home, "rave_data", "others", "three_brain")
  fake_brain(older, "cvs_avg35_inMNI152")
  copies <- ravemanager:::vanilla_template_copies(world$own[["data"]], world$shared, world$home, offered_ants)
  expect_identical(copies$name, c("cvs_avg35_inMNI152", "mni_icbm152_nlin_asym_09a"))
  expect_identical(copies$kind, c("template brain", "YAEL template"))
})

test_that("copy_tree() copies a folder or a file under a temporary name, and replaces nothing", {
  world <- vanilla_world()
  from <- fake_brain(file.path(world$base, "from"), "bert")
  writeLines("pial", file.path(from, "lh.pial"))
  to <- file.path(world$base, "to", "deep", "bert")
  expect_identical(ravemanager:::copy_tree(from, to), "")
  expect_identical(readLines(file.path(to, "mri", "T1.mgz")), "bert")
  expect_identical(readLines(file.path(to, "lh.pial")), "pial")
  expect_identical(list.files(dirname(to), all.files = TRUE, no.. = TRUE), "bert")
  # The source is as it was
  expect_identical(readLines(file.path(from, "mri", "T1.mgz")), "bert")

  # There already: kept, with the reason
  writeLines("changed", file.path(to, "lh.pial"))
  expect_match(ravemanager:::copy_tree(from, to), "is there already", fixed = TRUE)
  expect_identical(readLines(file.path(to, "lh.pial")), "changed")
  expect_identical(list.files(dirname(to), all.files = TRUE, no.. = TRUE), "bert")

  # A file
  file <- file.path(world$base, "from", "one.json")
  writeLines("{}", file)
  expect_identical(ravemanager:::copy_tree(file, file.path(dirname(to), "one.json")), "")
  expect_identical(readLines(file.path(dirname(to), "one.json")), "{}")

  # A link to a folder is copied as the folder
  link <- file.path(world$base, "from", "linked")
  ravemanager:::link_folder(from, link)
  expect_identical(ravemanager:::copy_tree(link, file.path(dirname(to), "linked")), "")
  expect_identical(ravemanager:::read_folder_link(file.path(dirname(to), "linked")), "")
  expect_identical(readLines(file.path(dirname(to), "linked", "mri", "T1.mgz")), "bert")

  # Something that cannot be copied leaves nothing behind
  why <- ravemanager:::copy_tree(file.path(world$base, "from", "gone"), file.path(dirname(to), "gone"))
  expect_true(nzchar(why))
  expect_identical(sort(list.files(dirname(to), all.files = TRUE, no.. = TRUE)), c("bert", "linked", "one.json"))
})

test_that("on Linux copy_tree() copies with cp -RH at once, since GNU cp has no -c", {
  skip_if(test_on_windows(), "Windows copies without cp")
  world <- vanilla_world()
  from <- fake_brain(file.path(world$base, "from"), "bert")
  asked <- file.path(world$base, "asked")
  # A cp that writes its flags down, refuses -c as GNU cp does, and copies with /bin/cp
  cp <- file.path(world$base, "fake-cp")
  writeLines(c(
    "#!/bin/sh",
    sprintf("printf '%%s\\n' \"$1\" >> '%s'", asked),
    'if [ "$1" = "-RHc" ]; then exit 1; fi',
    'exec /bin/cp "$@"'
  ), cp)
  Sys.chmod(cp, "0755", use_umask = FALSE)
  to <- file.path(world$base, "to", "bert")
  expect_identical(as_linux(ravemanager:::copy_tree(from, to, cp = cp)), "")
  expect_identical(readLines(file.path(to, "mri", "T1.mgz")), "bert")
  expect_identical(readLines(asked), "-RH")
  # macOS tries the clone first, then the plain copy
  unlink(asked)
  expect_identical(as_macos(ravemanager:::copy_tree(from, file.path(world$base, "to", "bert2"), cp = cp)), "")
  expect_identical(readLines(asked), c("-RHc", "-RH"))
})

test_that("copy_tree() gives up when the time is over, and leaves nothing half-made", {
  world <- vanilla_world()
  from <- fake_brain(file.path(world$base, "from"), "bert")
  to <- file.path(world$base, "to", "bert")
  slow <- file.path(world$base, "slow-cp")
  if (test_on_windows()) {
    # No program copies there: the time is looked at before each file
    copy <- ravemanager:::windows_copy
    local_mocked_bindings(windows_copy = function(from, to, late) {
      copy(from, to, function() {
        Sys.sleep(1.1)
        late()
      })
    })
  } else {
    writeLines(c("#!/bin/sh", "mkdir -p \"$3\"", "sleep 30"), slow)
    Sys.chmod(slow, "0755")
  }
  started <- Sys.time()
  why <- ravemanager:::copy_tree(from, to, timeout = 1, cp = slow)
  expect_lt(as.numeric(difftime(Sys.time(), started, units = "secs")), 20)
  expect_match(why, "took too long", fixed = TRUE)
  expect_identical(list.files(dirname(to), all.files = TRUE, no.. = TRUE), character())
})

test_that("copy_vanilla_templates() copies each item once; a second run finds nothing to copy", {
  world <- vanilla_world()
  vanilla_templates(world)
  copies <- ravemanager:::copy_vanilla_templates(world$own[["data"]], world$shared, home = world$home,
                                                 ants = offered_ants)
  expect_identical(names(copies), c("kind", "name", "from", "to", "state"))
  expect_identical(copies$state, rep("copied", 5L))
  shared_brains <- file.path(world$shared, "R", "threeBrain")
  expect_identical(readLines(file.path(shared_brains, "bert", "mri", "T1.mgz")), "bert")
  expect_true(file.exists(file.path(shared_brains, "my brain", "surf", "lh.pial")))
  expect_true(dir.exists(file.path(shared_brains, "templates", "mni_icbm152_nlin_asym_09a", "atlases")))
  expect_true(file.exists(file.path(shared_brains, "prototypes", "SPENCER-126.json")))
  expect_true(dir.exists(file.path(world$shared, "R", "rpyANTs", "templates", "mni_icbm152_nlin_asym_09a")))
  # What the bundle had is as it was
  expect_identical(readLines(file.path(shared_brains, "prototypes", "Precision33x31.json")), "{\"bundle\": true}")
  expect_identical(readLines(file.path(shared_brains, "N27", "mri", "T1.mgz")), "N27")
  # Helper folders, archives and backups are not copied
  expect_setequal(list.files(shared_brains, all.files = TRUE, no.. = TRUE),
                  c("N27", "bert", "my brain", "templates", "prototypes"))
  expect_setequal(list.files(file.path(shared_brains, "templates"), all.files = TRUE, no.. = TRUE),
                  c("mni_icbm152_nlin_asym_09a", "mni_icbm152_nlin_asym_09b"))
  expect_setequal(list.files(file.path(shared_brains, "prototypes"), all.files = TRUE, no.. = TRUE),
                  c("Precision33x31.json", "SPENCER-126.json"))
  # Nothing is taken from the account's folders
  expect_true(file.exists(file.path(world$own[["data"]], "R", "threeBrain", "templates", "bert", "mri", "T1.mgz")))
  # The copied brain is one RAVE lists
  expect_true(all(c("bert", "my brain") %in% ravemanager:::installed_template_subjects(world$installer)))

  again <- ravemanager:::copy_vanilla_templates(world$own[["data"]], world$shared, home = world$home,
                                                ants = offered_ants)
  expect_identical(nrow(again), 0L)
  expect_identical(names(again), c("kind", "name", "from", "to", "state"))
})

test_that("a dry run of the copy lists the items and makes nothing", {
  world <- vanilla_world()
  vanilla_templates(world)
  before <- list.files(world$shared, recursive = TRUE, all.files = TRUE, include.dirs = TRUE)
  copies <- ravemanager:::copy_vanilla_templates(world$own[["data"]], world$shared, dry_run = TRUE,
                                                 home = world$home, ants = offered_ants,
                                                 copy = function(...) stop("a dry run must not copy"))
  expect_identical(copies$state, rep("would copy", 5L))
  expect_identical(list.files(world$shared, recursive = TRUE, all.files = TRUE, include.dirs = TRUE), before)
})

test_that("no new copy starts once the time to start is over, and each copy gets the time that is left", {
  world <- vanilla_world()
  vanilla_templates(world)
  now <- 1000
  calls <- list()
  copy <- function(from, to, timeout) {
    calls[[length(calls) + 1L]] <<- list(from = from, to = to, timeout = timeout)
    # Each copy takes 100 seconds
    now <<- now + 100
    ""
  }
  copies <- ravemanager:::copy_vanilla_templates(
    world$own[["data"]], world$shared, start_within = 240, stop_at = 290, home = world$home,
    ants = offered_ants, copy = copy, clock = function() now
  )
  expect_identical(copies$state, c("copied", "copied", "copied", "skipped: out of time", "skipped: out of time"))
  expect_identical(length(calls), 3L)
  expect_identical(vapply(calls, function(call) call$timeout, 0), c(290, 190, 90))
  expect_identical(plain(calls[[1]]$to), plain(file.path(world$shared, "R", "threeBrain", "bert")))
})

test_that("a copy that fails is reported, and the others go on", {
  world <- vanilla_world()
  vanilla_templates(world)
  copy <- function(from, to, timeout) {
    if (basename(to) == "my brain") "the disk is full" else ""
  }
  copies <- ravemanager:::copy_vanilla_templates(world$own[["data"]], world$shared, home = world$home,
                                                 ants = offered_ants, copy = copy)
  expect_identical(copies$state, c("copied", "failed: the disk is full", "copied", "copied", "copied"))
  # An error in a copy is a failure of that copy
  copy <- function(from, to, timeout) stop("boom")
  copies <- ravemanager:::copy_vanilla_templates(world$own[["data"]], world$shared, home = world$home,
                                                 ants = offered_ants, copy = copy)
  expect_identical(copies$state, rep("failed: boom", 5L))
})

test_that("half-made copies of an hour ago are removed, newer ones and other files are kept", {
  world <- vanilla_world()
  vanilla_templates(world)
  shared_brains <- file.path(world$shared, "R", "threeBrain")
  stale <- fake_folder(file.path(shared_brains, ".bert.copy-4242", "mri"))
  fresh <- fake_folder(file.path(shared_brains, ".cvs.copy-4243", "mri"))
  other <- fake_folder(file.path(shared_brains, ".hidden"))
  stale_file <- file.path(shared_brains, "prototypes", ".A.json.copy-77")
  writeLines("{", stale_file)
  old <- Sys.time() - 2 * 3600
  Sys.setFileTime(dirname(stale), old)
  Sys.setFileTime(stale_file, old)

  ravemanager:::copy_vanilla_templates(world$own[["data"]], world$shared, home = world$home, ants = offered_ants,
                                      copy = function(from, to, timeout) "")
  expect_false(dir.exists(dirname(stale)))
  expect_false(file.exists(stale_file))
  expect_true(dir.exists(dirname(fresh)))
  expect_true(dir.exists(other))

  # A dry run removes nothing
  stale <- fake_folder(file.path(shared_brains, ".bert.copy-4244", "mri"))
  Sys.setFileTime(dirname(stale), old)
  ravemanager:::copy_vanilla_templates(world$own[["data"]], world$shared, dry_run = TRUE, home = world$home,
                                      ants = offered_ants)
  expect_true(dir.exists(dirname(stale)))
})

# ---- What a plain R has ------------------------------------------------------

test_that("plain_r_facts() asks a plain R of the account, without the folders a profile gave", {
  skip_on_cran()
  world <- vanilla_world()
  given <- file.path(world$base, "profile data")
  dir.create(given)
  asNamespace("withr")$local_envvar(home_vars(world$home))
  asNamespace("withr")$local_envvar(
    # A profile is applied: its library and its R data folder
    RAVE_LIB_PATH = world$bundle_library, R_LIBS = world$bundle_library, R_LIBS_USER = world$bundle_library,
    R_USER_DATA_DIR = given, RAVE_PROFILE_R_USER_DATA_DIR = given,
    # The account's own setting, which no profile gave
    R_USER_CACHE_DIR = file.path(world$base, "my cache"), RAVE_PROFILE_R_USER_CACHE_DIR = NA,
    R_USER_CONFIG_DIR = NA, RAVE_PROFILE_R_USER_CONFIG_DIR = NA,
    # R's own folders follow these variables when they are set
    # (tools::R_user_dir()); the test expects R's defaults
    XDG_DATA_HOME = NA, XDG_CONFIG_HOME = NA, XDG_CACHE_HOME = NA
  )
  facts <- ravemanager:::plain_r_facts()
  expect_identical(names(facts), c("lib_paths", "data", "config", "cache"))
  # R gives its own folders with their links resolved
  expect_identical(true_path(facts$data), plain(true_path(world$own[["data"]])))
  expect_identical(true_path(facts$config), plain(true_path(world$own[["config"]])))
  expect_identical(plain(facts$cache), plain(file.path(world$base, "my cache")))
  expect_false(true_path(world$bundle_library) %in% true_path(facts$lib_paths, mustWork = FALSE))
  expect_true(true_path(.Library) %in% true_path(facts$lib_paths, mustWork = FALSE))

  # The bundle's library that bin/rave puts in R_LIBS is left out too
  asNamespace("withr")$local_envvar(RAVE_LIB_PATH = NA, R_LIBS_USER = world$library)
  facts <- ravemanager:::plain_r_facts(bundle_library = world$bundle_library)
  libraries <- true_path(facts$lib_paths, mustWork = FALSE)
  expect_false(true_path(world$bundle_library) %in% libraries)
  expect_true(true_path(world$library) %in% libraries)
})

test_that("plain_r_facts() falls back to this R, with a warning, when a plain R cannot be asked", {
  world <- vanilla_world()
  asNamespace("withr")$local_envvar(
    R_USER_DATA_DIR = NA, R_USER_CONFIG_DIR = NA, R_USER_CACHE_DIR = NA,
    RAVE_PROFILE_R_USER_DATA_DIR = NA, RAVE_PROFILE_R_USER_CONFIG_DIR = NA, RAVE_PROFILE_R_USER_CACHE_DIR = NA
  )
  expect_warning(
    facts <- ravemanager:::plain_r_facts(rscript = file.path(world$base, "no such Rscript")),
    "A plain R could not be asked", fixed = TRUE
  )
  expect_identical(names(facts), c("lib_paths", "data", "config", "cache"))
  expect_identical(facts$lib_paths, .libPaths())
  expect_identical(facts$data, ravemanager:::account_r_dir("data"))
  expect_identical(facts$config, ravemanager:::account_r_dir("config"))
  expect_identical(facts$cache, ravemanager:::account_r_dir("cache"))
})

# ---- Both steps --------------------------------------------------------------

test_that("vanilla_setup() writes the account's profile, local.dcf or on Windows user.dcf, and copies the template models", {
  world <- vanilla_world()
  vanilla_templates(world)
  dir.create(file.path(world$home, "rave_data", "data_dir"), recursive = TRUE)
  target <- if (test_on_windows()) world$user_target else world$target
  use_home(world)
  result <- ravemanager:::vanilla_setup(world$installer, facts = world$facts, ants = offered_ants)
  expect_true(result$found)
  expect_true(result$saved)
  expect_false(result$dry_run)
  expect_identical(plain(result$path), plain(target))
  expect_identical(result$problems, character())
  expect_identical(plain(result$shared_data), plain(true_path(world$shared)))
  expect_identical(result$copies$state, rep("copied", 5L))
  expect_true(file.exists(target))
  expect_true(dir.exists(file.path(world$shared, "R", "threeBrain", "bert", "mri")))

  # Again: the file is kept, and there is nothing left to copy
  again <- ravemanager:::vanilla_setup(world$installer, facts = world$facts, ants = offered_ants)
  expect_true(again$kept)
  expect_false(again$saved)
  expect_identical(nrow(again$copies), 0L)
})

test_that("vanilla_setup() copies the template models also when local.dcf is kept", {
  world <- vanilla_world()
  vanilla_templates(world)
  dir.create(dirname(world$target), recursive = TRUE)
  writeLines("paths/data: /my/own", world$target)
  result <- set_up(world)
  expect_true(result$kept)
  expect_identical(readLines(world$target), "paths/data: /my/own")
  expect_identical(result$copies$state, rep("copied", 5L))
})

test_that("vanilla_setup() does nothing for an account without a vanilla RAVE", {
  world <- vanilla_world(rave = FALSE)
  vanilla_templates(world)
  before <- list.files(world$shared, recursive = TRUE, all.files = TRUE, include.dirs = TRUE)
  result <- set_up(world, copy = function(...) stop("nothing to copy"))
  expect_false(result$found)
  expect_false(result$saved)
  expect_identical(nrow(result$copies), 0L)
  expect_identical(names(result$copies), c("kind", "name", "from", "to", "state"))
  expect_false(file.exists(world$target))
  expect_identical(list.files(world$shared, recursive = TRUE, all.files = TRUE, include.dirs = TRUE), before)
})

test_that("a dry run of vanilla_setup() changes nothing, and a brain it would copy is not a problem", {
  world <- vanilla_world()
  brains <- vanilla_templates(world)
  # The admin's template brain is not in the bundle, but the account has it
  unlink(file.path(world$shared, "R", "threeBrain", "N27"), recursive = TRUE)
  before <- list.files(world$base, recursive = TRUE, all.files = TRUE, include.dirs = TRUE)
  result <- set_up(world, dry_run = TRUE, copy = function(...) stop("a dry run must not copy"))
  expect_true(result$found)
  expect_true(result$dry_run)
  expect_false(result$saved)
  expect_false(result$kept)
  expect_identical(result$problems, character())
  expect_true("N27" %in% result$copies$name)
  expect_true(all(result$copies$state == "would copy"))
  expect_identical(list.files(world$base, recursive = TRUE, all.files = TRUE, include.dirs = TRUE), before)
})

test_that("the problems of a saved profile are the ones it has once the template models are copied", {
  world <- vanilla_world()
  vanilla_templates(world)
  unlink(file.path(world$shared, "R", "threeBrain", "N27"), recursive = TRUE)
  result <- set_up(world)
  expect_true(result$saved)
  expect_true("N27" %in% result$copies$name)
  expect_identical(result$problems, character())

  # A brain that could not be copied stays a problem
  other <- vanilla_world()
  vanilla_templates(other)
  unlink(file.path(other$shared, "R", "threeBrain", "N27"), recursive = TRUE)
  result <- set_up(other, copy = function(from, to, timeout) "the disk is full")
  expect_true(result$saved)
  expect_identical(result$problems, "threeBrain/template_subject N27 is not an installed template brain")
})

# ---- What is said ------------------------------------------------------------

test_that("vanilla_report() says what was found, written and copied", {
  world <- vanilla_world()
  vanilla_templates(world)
  dry <- set_up(world, dry_run = TRUE)
  lines <- report(dry)
  expect_identical(lines[[1]], paste("Found RAVE in the R library", world$library))
  expect_identical(lines[[2]], paste("Would save", world$target))
  expect_true(paste0("  paths/library: ", world$library) %in% lines)
  expect_true(paste0("  paths/r_user_data: ", world$own[["data"]]) %in% lines)
  expect_true(paste0("  paths/r_user_config: ", world$own[["config"]]) %in% lines)
  expect_true(paste0("  paths/r_user_cache: ", world$own[["cache"]]) %in% lines)
  expect_true(paste0("  paths/data: ", plain(file.path(world$home, "rave_data", "data_dir"))) %in% lines)
  # Only the changed lines are listed
  expect_false(any(grepl("paths/runtime_root", lines, fixed = TRUE)))
  expect_true(paste0("Template models that would be copied into ", dry$shared_data, ":") %in% lines)
  expect_true("  template brain bert: would copy" %in% lines)
  expect_true("  MNI template data mni_icbm152_nlin_asym_09a: would copy" %in% lines)
  expect_true("  electrode prototype SPENCER-126.json: would copy" %in% lines)
  expect_true("  YAEL template mni_icbm152_nlin_asym_09a: would copy" %in% lines)

  done <- set_up(world)
  lines <- report(done)
  expect_identical(lines[[2]], paste("Saved", world$target))
  expect_true(paste0("Template models for ", done$shared_data, ":") %in% lines)
  expect_true("  template brain bert: copied" %in% lines)
  expect_false(any(grepl("problems", lines, fixed = TRUE)))

  kept <- set_up(world)
  lines <- report(kept)
  expect_identical(lines[[2]], sprintf(
    "Kept %s, which is there already. To write it anew: rave profile vanilla --overwrite", world$target
  ))
  expect_false(any(grepl("paths/library", lines, fixed = TRUE)))
  expect_true("No template models to copy: the RAVE installer's shared folder has all that this account has." %in% lines)
})

test_that("vanilla_report() says when there is no vanilla RAVE, and when the library lacks ravemanager", {
  none <- vanilla_world(rave = FALSE)
  result <- set_up(none)
  lines <- report(result)
  expect_identical(lines[[1]], "No RAVE installed without the RAVE installer was found for this account. R libraries looked at:")
  expect_identical(lines[2:4], paste0("  ", none$facts$lib_paths))
  expect_identical(lines[[5]], "Nothing was written or copied.")
  expect_identical(length(lines), 5L)

  blocked <- vanilla_world(ravemanager = FALSE)
  result <- set_up(blocked, copy = function(from, to, timeout) "")
  lines <- report(result)
  expect_identical(lines[[1]], paste("Found RAVE in the R library", blocked$library))
  expect_identical(lines[[2]], paste("Not saved:", blocked$target))
  expect_identical(lines[[3]], sprintf("  paths/library %s has no ravemanager package", blocked$library))
  expect_identical(lines[[4]], "Install the ravemanager package into that library, then run rave profile vanilla again.")
})

test_that("vanilla_report() lists the problems of a saved profile, failed copies and a note", {
  world <- vanilla_world()
  vanilla_templates(world)
  locked <- locked_folder(world)
  write_settings(world, sprintf("data_dir: %s/data_dir", locked))
  unreadable <- structure(character(), problem = "Could not read the list of ANTs templates from rpyANTs: boom")
  result <- set_up(
    world, ants = unreadable,
    copy = function(from, to, timeout) if (basename(to) == "bert") "the disk is full" else ""
  )
  lines <- report(result)
  expect_identical(lines[[2]], paste("Saved", world$target))
  at <- match("The profile has problems that stop a session until they are fixed:", lines)
  expect_false(is.na(at))
  expect_identical(lines[[at + 1L]], sprintf("  paths/data %s/data_dir does not exist and cannot be created", locked))
  expect_true("  template brain bert: failed: the disk is full" %in% lines)
  expect_true("  template brain my brain: copied" %in% lines)
  expect_true(any(grepl("YAEL templates were left out: Could not read the list of ANTs templates", lines, fixed = TRUE)))
})

test_that("vanilla_report() names the data folders for user.dcf", {
  world <- vanilla_world()
  vanilla_templates(world)
  dirs <- default_data_dirs(world)
  lines <- report(set_up(world, with_library = FALSE), with_library = FALSE)
  expect_identical(lines, c(
    "No data of a RAVE installed without the RAVE installer was found for this account. Folders looked at:",
    paste0("  ", unname(dirs)), "Nothing was written or copied."
  ))
  dir.create(dirs[["data"]], recursive = TRUE)
  lines <- report(set_up(world, with_library = FALSE), with_library = FALSE)
  expect_identical(lines[1:5], c(
    "Found the data of a RAVE installed without the RAVE installer", paste("Saved", world$user_target),
    paste0("  ", data_fields, ": ", unname(dirs))
  ))
  expect_true("  template brain bert: copied" %in% lines)
})

# ---- rave profile vanilla ----------------------------------------------------

# cli_command() for `rave profile vanilla ...` in a vanilla world: the
# installer's profile and the home folder are the world's, and a plain R
# answers with the world's facts. `with_library`: as on macOS, else as on
# Windows
run_vanilla <- function(world, ..., with_library = TRUE, env = parent.frame()) {
  use_home(world, env = env)
  asNamespace("withr")$local_envvar(RAVE_PKG_PROFILE = world$installer, .local_envir = env)
  testthat::local_mocked_bindings(
    plain_r_facts = function(...) world$facts,
    offered_template_names = function() list(threebrain = character(), ants = offered_ants),
    vanilla_takes_library = function() with_library,
    vanilla_profile_file = function() if (with_library) "local.dcf" else "user.dcf",
    .env = env
  )
  args <- c("profile", "vanilla", ...)
  err <- character()
  status <- NULL
  out <- utils::capture.output(
    err <- testthat::capture_messages(
      status <- ravemanager:::cli_command(args, world$root, file.path(world$root, "bin", "rave"),
                                          paths = ravemanager:::rave_paths(home = world$home))
    ),
    type = "output"
  )
  list(status = status, out = out, err = paste(err, collapse = ""))
}

test_that("rave profile vanilla writes local.dcf, copies the template models and says so", {
  world <- vanilla_world()
  vanilla_templates(world)
  res <- run_vanilla(world)
  expect_identical(res$status, 0L, info = res$err)
  expect_identical(res$out[[1]], paste("Found RAVE in the R library", world$library))
  expect_identical(res$out[[2]], paste("Saved", plain(world$target)))
  expect_true("  template brain bert: copied" %in% res$out)
  expect_true(file.exists(world$target))
  # The new profile is one of the account's own
  profiles <- ravemanager:::list_profiles(world$installer, dirname(world$target))
  expect_true("local (User)" %in% profiles$label)

  # Again: kept
  res <- run_vanilla(world)
  expect_identical(res$status, 0L)
  expect_match(res$out[[2]], "^Kept ")
})

test_that("on Windows rave profile vanilla writes user.dcf", {
  world <- vanilla_world(rave = FALSE)
  vanilla_templates(world)
  res <- run_vanilla(world, with_library = FALSE)
  expect_identical(res$status, 1L)
  expect_match(res$out[[1]], "^No data of a RAVE installed without the RAVE installer was found")
  dir.create(file.path(world$home, "rave_data", "raw_dir"), recursive = TRUE)
  res <- run_vanilla(world, with_library = FALSE)
  expect_identical(res$status, 0L, info = res$err)
  expect_identical(res$out[[1]], "Found the data of a RAVE installed without the RAVE installer")
  expect_identical(res$out[[2]], paste("Saved", plain(world$user_target)))
  expect_true("  template brain bert: copied" %in% res$out)
  profiles <- ravemanager:::list_profiles(world$installer, dirname(world$user_target))
  expect_true("user (User)" %in% profiles$label)
  expect_false("local (User)" %in% profiles$label)
})

test_that("rave profile vanilla --dry-run --json lists what it would do, and does nothing", {
  skip_if_not_installed("jsonlite")
  world <- vanilla_world()
  vanilla_templates(world)
  before <- list.files(world$base, recursive = TRUE, all.files = TRUE, include.dirs = TRUE)
  res <- run_vanilla(world, "--dry-run", "--json")
  expect_identical(res$status, 0L, info = res$err)
  parsed <- asNamespace("jsonlite")$fromJSON(paste(res$out, collapse = ""), simplifyVector = FALSE)
  expect_setequal(names(parsed), c("found", "library", "searched", "path", "saved", "kept", "dry_run",
                                   "problems", "fields", "shared_data", "copies", "notes"))
  expect_true(parsed$found)
  expect_true(parsed$dry_run)
  expect_false(parsed$saved)
  expect_false(parsed$kept)
  expect_identical(parsed$library, world$library)
  expect_identical(plain(parsed$path), plain(world$target))
  expect_identical(parsed$problems, list())
  expect_identical(parsed$fields[["paths/library"]], world$library)
  expect_identical(parsed$fields[["paths/r_user_cache"]], world$own[["cache"]])
  expect_identical(length(parsed$copies), 5L)
  expect_identical(parsed$copies[[1]]$kind, "template brain")
  expect_identical(parsed$copies[[1]]$name, "bert")
  expect_identical(parsed$copies[[1]]$state, "would copy")
  expect_setequal(names(parsed$copies[[1]]), c("kind", "name", "from", "to", "state"))
  expect_identical(list.files(world$base, recursive = TRUE, all.files = TRUE, include.dirs = TRUE), before)
})

test_that("rave profile vanilla --overwrite replaces local.dcf", {
  world <- vanilla_world()
  dir.create(dirname(world$target), recursive = TRUE)
  writeLines("paths/data: /my/own", world$target)
  res <- run_vanilla(world)
  expect_identical(res$status, 0L)
  expect_identical(readLines(world$target), "paths/data: /my/own")
  res <- run_vanilla(world, "--overwrite")
  expect_identical(res$status, 0L, info = res$err)
  expect_identical(res$out[[2]], paste("Saved", plain(world$target)))
  expect_identical(ravemanager:::read_dcf_record(world$target)[["paths/library"]], world$library)
})

test_that("rave profile vanilla ends with status 1 when there is no vanilla RAVE, or its library lacks ravemanager", {
  skip_if_not_installed("jsonlite")
  none <- vanilla_world(rave = FALSE)
  res <- run_vanilla(none)
  expect_identical(res$status, 1L)
  expect_match(res$out[[1]], "^No RAVE installed without the RAVE installer was found")
  json <- run_vanilla(none, "--json")
  expect_identical(json$status, 1L)
  parsed <- asNamespace("jsonlite")$fromJSON(paste(json$out, collapse = ""), simplifyVector = FALSE)
  expect_false(parsed$found)
  expect_identical(parsed$copies, list())
  expect_identical(length(parsed$fields), 0L)
  expect_identical(unlist(parsed$searched), none$facts$lib_paths)

  blocked <- vanilla_world(ravemanager = FALSE)
  res <- run_vanilla(blocked)
  expect_identical(res$status, 1L)
  expect_identical(res$out[[2]], paste("Not saved:", plain(blocked$target)))
  expect_false(file.exists(blocked$target))
})

test_that("rave profile vanilla takes no words and no other options, and needs the installer's profile", {
  world <- vanilla_world()
  res <- run_vanilla(world, "--force")
  expect_identical(res$status, 1L)
  expect_match(res$err, "rave: unknown option --force for profile vanilla.", fixed = TRUE)
  expect_false(file.exists(world$target))

  res <- run_vanilla(world, "extra")
  expect_identical(res$status, 1L)
  expect_false(file.exists(world$target))

  world$installer <- file.path(world$root, "gone.dcf")
  res <- run_vanilla(world)
  expect_identical(res$status, 1L)
  expect_match(res$err, "The RAVE installer's profile is not there or cannot be read", fixed = TRUE)
})
