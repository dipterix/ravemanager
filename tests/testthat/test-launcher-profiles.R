skip_on_os("windows")

test_that("list_launcher_profiles() lists the application's profiles, the installer's first as default, then the account's own", {
  root <- tempfile("pkgroot-")
  personal <- tempfile("personal-")
  on.exit(unlink(c(root, personal), recursive = TRUE))
  installer <- make_launcher_profile(root, "rave.dcf")
  # An administrator's profile next to the installer's, and .dcf files there
  # that are not profiles: the packages added (additions.dcf) and a note
  lab <- make_launcher_profile(root, "lab.dcf")
  write.dcf(data.frame(Package = c("foo", "bar"), Added = "2026-12-01T09:00:00-05:00",
                       stringsAsFactors = FALSE), file.path(root, "additions.dcf"))
  writeLines("not a profile", file.path(root, "notes.dcf"))
  dir.create(personal)
  writeLines("paths/data: /x", file.path(personal, "mine.dcf"))
  writeLines("paths/data: /x", file.path(personal, "other.dcf"))
  writeLines("x", file.path(personal, "notes.txt"))
  writeLines("nosection: x", file.path(personal, "broken.dcf"))

  expect_identical(ravemanager:::launcher_application_dir(installer), root)
  profiles <- ravemanager:::list_launcher_profiles(installer, personal)
  expect_identical(names(profiles), c("name", "path", "kind", "writable"))
  expect_identical(profiles$name, c("default", "lab", "mine", "other"))
  expect_identical(profiles$kind, c("application", "application", "user", "user"))
  expect_identical(profiles$path, c(installer, lab, file.path(personal, c("mine.dcf", "other.dcf"))))
  expect_true(all(profiles$writable[3:4]))
  expect_type(profiles$writable, "logical")
  # The application's folder can be another
  elsewhere <- ravemanager:::list_launcher_profiles(installer, personal, application_dir = personal)
  expect_identical(elsewhere$name, c("default", "mine", "other", "mine", "other"))

  # no installer profile, no personal folder
  none <- ravemanager:::list_launcher_profiles("", tempfile("none-"))
  expect_identical(nrow(none), 0L)
  expect_identical(names(none), c("name", "path", "kind", "writable"))
  # an installer profile named by a path that is gone is not listed, and
  # its folder is no application folder
  gone <- file.path(root, "gone.dcf")
  expect_identical(ravemanager:::launcher_application_dir(gone), "")
  expect_identical(nrow(ravemanager:::list_launcher_profiles(gone, tempfile())), 0L)
  expect_identical(ravemanager:::launcher_application_dir(""), "")
})

test_that("is_launcher_profile() takes a .dcf file of one record of <section>/<key> fields", {
  root <- tempfile("pkgroot-")
  on.exit(unlink(root, recursive = TRUE))
  profile <- make_launcher_profile(root)
  expect_true(ravemanager:::is_launcher_profile(profile))
  write.dcf(data.frame(Package = c("foo", "bar"), stringsAsFactors = FALSE), file.path(root, "two.dcf"))
  writeLines("nosection: x", file.path(root, "flat.dcf"))
  writeLines("paths/data: /x", file.path(root, "profile.txt"))
  file.create(file.path(root, "empty.dcf"))
  for (path in c(file.path(root, c("two.dcf", "flat.dcf", "profile.txt", "empty.dcf", "missing.dcf")), root)) {
    expect_false(ravemanager:::is_launcher_profile(path), info = path)
  }
  expect_false(ravemanager:::is_launcher_profile(NA_character_))
  expect_false(ravemanager:::is_launcher_profile(character()))
})

test_that("save_profile_fields() changes only editable fields", {
  root <- tempfile("pkgroot-")
  on.exit(unlink(root, recursive = TRUE))
  source <- make_launcher_profile(root)
  before <- ravemanager:::read_state_dcf(source)
  target_dir <- tempfile("personal-")
  on.exit(unlink(target_dir, recursive = TRUE), add = TRUE)
  target <- file.path(target_dir, "alice.dcf")
  ravemanager:::save_profile_fields(
    source, c("paths/data" = "/Volumes/x/data", "threeBrain/template_subject" = "fsaverage"),
    target = target
  )
  after <- ravemanager:::read_state_dcf(target)
  expect_identical(after[["paths/data"]], "/Volumes/x/data")
  expect_identical(after[["threeBrain/template_subject"]], "fsaverage")
  untouched <- setdiff(names(before), "paths/data")
  expect_identical(after[untouched], before[untouched])
  # the source is unchanged
  expect_identical(ravemanager:::read_state_dcf(source), before)

  # in place
  ravemanager:::save_profile_fields(target, list("paths/raw" = "/Volumes/x/raw"))
  again <- ravemanager:::read_state_dcf(target)
  expect_identical(again[["paths/raw"]], "/Volumes/x/raw")
  expect_identical(again[["paths/data"]], "/Volumes/x/data")
  expect_identical(list.files(target_dir, all.files = TRUE, no.. = TRUE), "alice.dcf")
})

test_that("save_profile_fields() takes the conda environment of RAVE's Python, not conda", {
  root <- tempfile("pkgroot-")
  on.exit(unlink(root, recursive = TRUE))
  source <- make_launcher_profile(root)
  before <- ravemanager:::read_state_dcf(source)
  expect_error(
    ravemanager:::save_profile_fields(source, c("paths/conda" = "/elsewhere/conda")),
    "Cannot change paths/conda:", fixed = TRUE
  )
  expect_identical(ravemanager:::read_state_dcf(source), before)
  environment <- "/Users/alice/Library/r-rpymat/miniconda/envs/rpymat-conda-env"
  ravemanager:::save_profile_fields(source, c("paths/conda_env" = environment))
  after <- ravemanager:::read_state_dcf(source)
  expect_identical(after[["paths/conda_env"]], environment)
  expect_identical(after[names(before)], before)
})

test_that("save_profile_fields() refuses build/root and the runtime folder", {
  root <- tempfile("pkgroot-")
  on.exit(unlink(root, recursive = TRUE))
  source <- make_launcher_profile(root)
  before <- ravemanager:::read_state_dcf(source)
  expect_error(
    ravemanager:::save_profile_fields(source, c("build/root" = "/elsewhere")),
    "build/root"
  )
  expect_error(
    ravemanager:::save_profile_fields(source, c("paths/runtime_root" = "/elsewhere")),
    "paths/runtime_root"
  )
  expect_error(
    ravemanager:::save_profile_fields(
      source, c("paths/data" = "/ok", "paths/share_root" = "/bad")
    ),
    "paths/share_root"
  )
  expect_identical(ravemanager:::read_state_dcf(source), before)
  expect_error(
    ravemanager:::save_profile_fields(source, c("paths/data" = "/ok"), target = file.path(tempdir(), ".hidden.dcf")),
    "name"
  )
})

test_that("validate_launcher_profile() names an unwritable data folder", {
  skip_on_cran()
  skip_if(identical(Sys.info()[["user"]], "root"), "root can write anywhere")
  root <- tempfile("pkgroot-")
  on.exit({
    Sys.chmod(file.path(root, "data"), "755")
    unlink(root, recursive = TRUE)
  })
  profile <- make_launcher_profile(root)
  dir.create(file.path(root, "data"))
  dir.create(file.path(root, "raw"))
  dir.create(file.path(root, "bids"))
  expect_identical(ravemanager:::validate_launcher_profile(profile, user = "alice"), character())
  Sys.chmod(file.path(root, "data"), "555")
  problems <- ravemanager:::validate_launcher_profile(profile, user = "alice")
  expect_length(problems, 1)
  expect_match(problems, "paths/data", fixed = TRUE)
  expect_match(problems, "written", fixed = TRUE)
  # nothing was made by checking: the runtime folder is still not there
  expect_false(dir.exists(file.path(root, "runtime")))
})

test_that("validate_launcher_profile() reports missing folders and an uninstalled template", {
  root <- tempfile("pkgroot-")
  on.exit(unlink(root, recursive = TRUE))
  profile <- make_launcher_profile(
    root, extra = list(
      "paths/data" = "/proc-does-not-exist/nope/data",
      "threeBrain/template_subject" = "N27"
    )
  )
  problems <- ravemanager:::validate_launcher_profile(profile, user = "alice")
  expect_match(paste(problems, collapse = "\n"), "paths/data", fixed = TRUE)
  expect_match(paste(problems, collapse = "\n"), "N27", fixed = TRUE)
  # folders that can be made are fine
  ok <- make_launcher_profile(tempfile("pkgroot2-"))
  on.exit(unlink(dirname(ok), recursive = TRUE), add = TRUE)
  expect_identical(ravemanager:::validate_launcher_profile(ok, user = "alice"), character())
})

test_that("installed_template_subjects() lists template folders", {
  root <- tempfile("pkgroot-")
  on.exit(unlink(root, recursive = TRUE))
  profile <- make_launcher_profile(root)
  expect_identical(ravemanager:::installed_template_subjects(profile), character())
  templates <- file.path(root, "share", "UserPreferences", "shared", "data", "R", "threeBrain")
  dir.create(file.path(templates, "N27"), recursive = TRUE)
  dir.create(file.path(templates, "fsaverage"))
  file.create(file.path(templates, "readme.txt"))
  expect_setequal(ravemanager:::installed_template_subjects(profile), c("fsaverage", "N27"))
})
