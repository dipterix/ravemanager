skip_on_os("windows")

test_that("list_profiles() lists the application's profiles, the installer's first as default, then the account's own", {
  root <- tempfile("pkgroot-")
  personal <- tempfile("personal-")
  on.exit(unlink(c(root, personal), recursive = TRUE))
  installer <- make_test_profile(root, "rave.dcf")
  # An administrator's profile next to the installer's, and .dcf files there
  # that are not profiles: the packages added (additions.dcf) and a note
  lab <- make_test_profile(root, "lab.dcf")
  write.dcf(data.frame(Package = c("foo", "bar"), Added = "2026-12-01T09:00:00-05:00",
                       stringsAsFactors = FALSE), file.path(root, "additions.dcf"))
  writeLines("not a profile", file.path(root, "notes.dcf"))
  dir.create(personal)
  writeLines("paths/data: /x", file.path(personal, "mine.dcf"))
  writeLines("paths/data: /x", file.path(personal, "other.dcf"))
  writeLines("x", file.path(personal, "notes.txt"))
  writeLines("nosection: x", file.path(personal, "broken.dcf"))

  expect_identical(ravemanager:::application_profile_dir(installer), root)
  profiles <- ravemanager:::list_profiles(installer, personal)
  expect_identical(names(profiles), c("name", "path", "kind", "writable", "label"))
  expect_identical(profiles$name, c("default", "lab", "mine", "other"))
  expect_identical(profiles$kind, c("application", "application", "user", "user"))
  expect_identical(profiles$path, c(installer, lab, file.path(personal, c("mine.dcf", "other.dcf"))))
  expect_true(all(profiles$writable[3:4]))
  expect_type(profiles$writable, "logical")
  expect_identical(profiles$label, c("default (Application)", "lab (Application)", "mine (User)", "other (User)"))
  # The application's folder can be another
  elsewhere <- ravemanager:::list_profiles(installer, personal, application_dir = personal)
  expect_identical(elsewhere$name, c("default", "mine", "other", "mine", "other"))
  expect_identical(elsewhere$label, c("default (Application)", "mine (Application)", "other (Application)",
                                      "mine (User)", "other (User)"))

  # no installer profile, no personal folder
  none <- ravemanager:::list_profiles("", tempfile("none-"))
  expect_identical(nrow(none), 0L)
  expect_identical(names(none), c("name", "path", "kind", "writable", "label"))
  expect_identical(none$label, character())
  # an installer profile named by a path that is gone is not listed, and
  # its folder is no application folder
  gone <- file.path(root, "gone.dcf")
  expect_identical(ravemanager:::application_profile_dir(gone), "")
  expect_identical(nrow(ravemanager:::list_profiles(gone, tempfile())), 0L)
  expect_identical(ravemanager:::application_profile_dir(""), "")
})

test_that("profile_label() gives a listed profile's label, and a file not listed its name with (not listed)", {
  root <- file.path(tempfile("pkgroot-"), "apps rave")
  personal <- file.path(tempfile("personal-"), "home with space")
  on.exit(unlink(dirname(c(root, personal)), recursive = TRUE))
  installer <- make_test_profile(root, "rave.dcf")
  dir.create(personal, recursive = TRUE)
  writeLines("paths/data: /x", file.path(personal, "mine.dcf"))
  profiles <- ravemanager:::list_profiles(installer, personal)

  expect_identical(ravemanager:::profile_label(installer, profiles), "default (Application)")
  expect_identical(ravemanager:::profile_label(file.path(personal, "mine.dcf"), profiles), "mine (User)")
  # Another spelling of a listed file: through a link, or with ./ in it
  link <- file.path(dirname(personal), "link")
  file.symlink(personal, link)
  expect_identical(ravemanager:::profile_label(file.path(link, ".", "mine.dcf"), profiles), "mine (User)")
  # Not listed: its file name without .dcf (any case)
  expect_identical(ravemanager:::profile_label(file.path(root, "gone.dcf"), profiles), "gone (not listed)")
  expect_identical(ravemanager:::profile_label("/x/Lab Profile.DCF", profiles), "Lab Profile (not listed)")
  expect_identical(ravemanager:::profile_label("/x/lab.yaml", profiles[0, ]), "lab.yaml (not listed)")
  # By default the profiles of this account and of RAVE_PKG_PROFILE's folder
  asNamespace("withr")$local_envvar(RAVE_PKG_PROFILE = installer, HOME = dirname(personal))
  expect_identical(ravemanager:::profile_label(installer), "default (Application)")
})

test_that("is_profile_file() takes a .dcf file of one record of <section>/<key> fields", {
  root <- tempfile("pkgroot-")
  on.exit(unlink(root, recursive = TRUE))
  profile <- make_test_profile(root)
  expect_true(ravemanager:::is_profile_file(profile))
  write.dcf(data.frame(Package = c("foo", "bar"), stringsAsFactors = FALSE), file.path(root, "two.dcf"))
  writeLines("nosection: x", file.path(root, "flat.dcf"))
  writeLines("paths/data: /x", file.path(root, "profile.txt"))
  file.create(file.path(root, "empty.dcf"))
  for (path in c(file.path(root, c("two.dcf", "flat.dcf", "profile.txt", "empty.dcf", "missing.dcf")), root)) {
    expect_false(ravemanager:::is_profile_file(path), info = path)
  }
  expect_false(ravemanager:::is_profile_file(NA_character_))
  expect_false(ravemanager:::is_profile_file(character()))
})

test_that("save_profile_fields() changes only editable fields", {
  root <- tempfile("pkgroot-")
  on.exit(unlink(root, recursive = TRUE))
  source <- make_test_profile(root)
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
  source <- make_test_profile(root)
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
  source <- make_test_profile(root)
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

test_that("validate_profile_file() names an unwritable data folder", {
  skip_on_cran()
  skip_if(identical(Sys.info()[["user"]], "root"), "root can write anywhere")
  root <- tempfile("pkgroot-")
  on.exit({
    Sys.chmod(file.path(root, "data"), "755")
    unlink(root, recursive = TRUE)
  })
  profile <- make_test_profile(root)
  dir.create(file.path(root, "data"))
  dir.create(file.path(root, "raw"))
  dir.create(file.path(root, "bids"))
  expect_identical(ravemanager:::validate_profile_file(profile, user = "alice"), character())
  Sys.chmod(file.path(root, "data"), "555")
  problems <- ravemanager:::validate_profile_file(profile, user = "alice")
  expect_length(problems, 1)
  expect_match(problems, "paths/data", fixed = TRUE)
  expect_match(problems, "written", fixed = TRUE)
  # nothing was made by checking: the runtime folder is still not there
  expect_false(dir.exists(file.path(root, "runtime")))
})

test_that("validate_profile_file() reports missing folders and an uninstalled template", {
  root <- tempfile("pkgroot-")
  on.exit(unlink(root, recursive = TRUE))
  profile <- make_test_profile(
    root, extra = list(
      "paths/data" = "/proc-does-not-exist/nope/data",
      "threeBrain/template_subject" = "N27"
    )
  )
  problems <- ravemanager:::validate_profile_file(profile, user = "alice")
  expect_match(paste(problems, collapse = "\n"), "paths/data", fixed = TRUE)
  expect_match(paste(problems, collapse = "\n"), "N27", fixed = TRUE)
  # folders that can be made are fine
  ok <- make_test_profile(tempfile("pkgroot2-"))
  on.exit(unlink(dirname(ok), recursive = TRUE), add = TRUE)
  expect_identical(ravemanager:::validate_profile_file(ok, user = "alice"), character())
})

test_that("installed_template_subjects() lists template folders", {
  root <- tempfile("pkgroot-")
  on.exit(unlink(root, recursive = TRUE))
  profile <- make_test_profile(root)
  expect_identical(ravemanager:::installed_template_subjects(profile), character())
  templates <- file.path(root, "share", "UserPreferences", "shared", "data", "R", "threeBrain")
  dir.create(file.path(templates, "N27"), recursive = TRUE)
  dir.create(file.path(templates, "fsaverage"))
  file.create(file.path(templates, "readme.txt"))
  expect_setequal(ravemanager:::installed_template_subjects(profile), c("fsaverage", "N27"))
})

# ---- `rave profile` ----------------------------------------------------------

# A scratch world: the installer's profile (RAVE_PKG_PROFILE) and lab.dcf in a
# scratch application folder, the account's profiles folder under a scratch
# HOME with a space, and nothing else
profile_world <- function(env = parent.frame()) {
  base <- file.path(cli_test_home(), "apps rave")
  root <- file.path(base, "root")
  installer <- make_test_profile(root, "rave.dcf")
  lab <- make_test_profile(root, "lab.dcf")
  home <- file.path(dirname(base), "home with space")
  dir.create(home)
  paths <- ravemanager:::rave_paths(home = home)
  dir.create(paths$profiles, recursive = TRUE)
  mine <- file.path(paths$profiles, "mine.dcf")
  ravemanager:::save_profile_fields(lab, c("paths/raw" = file.path(root, "raw-mine")), mine)
  asNamespace("withr")$local_envvar(RAVE_PKG_PROFILE = installer, HOME = home, .local_envir = env)
  list(root = root, installer = installer, lab = lab, paths = paths, mine = file.path(paths$profiles, "mine.dcf"))
}

# A folder this account cannot write to: a data folder with it is a problem
read_only_folder <- function(world, env = parent.frame()) {
  folder <- file.path(world$root, "read-only")
  dir.create(folder)
  Sys.chmod(folder, "0555")
  testthat::skip_if(file.access(folder, 2L) == 0L, "this account can write a read-only folder")
  asNamespace("withr")$defer(Sys.chmod(folder, "0755"), envir = env)
  folder
}

# The JSON a command printed, parsed (jsonlite only through asNamespace())
parse_json <- function(out, ...) {
  asNamespace("jsonlite")$fromJSON(paste(out, collapse = ""), ...)
}

# Runs `rave profile <args>`: list(status, out, err)
run_profile <- function(world, ...) {
  args <- c("profile", ...)
  err <- character()
  out <- character()
  status <- NULL
  out <- utils::capture.output(
    err <- testthat::capture_messages(
      status <- ravemanager:::cli_command(args, world$root, file.path(world$root, "bin", "rave"), paths = world$paths)
    ),
    type = "output"
  )
  list(status = status, out = out, err = paste(err, collapse = ""))
}

test_that("profile list shows the installer's as default, then the application's, then the account's, with labels", {
  skip_if_not_installed("jsonlite")
  world <- profile_world()
  run <- run_profile(world, "list")
  expect_identical(run$status, 0L)
  expect_match(run$out[[1]], "^NAME +KIND +WRITABLE +PATH$")
  expect_match(run$out[[2]], "^default +application +(yes|no) +")
  expect_identical(
    vapply(strsplit(run$out[-1], " +"), `[[`, "", 1),
    c("default", "lab", "mine")
  )
  expect_true(any(grepl(world$mine, run$out, fixed = TRUE)))
  json <- parse_json(run_profile(world, "list", "--json")$out)
  expect_identical(names(json), c("name", "kind", "label", "path", "writable"))
  expect_identical(json$label, c("default (Application)", "lab (Application)", "mine (User)"))
  expect_identical(json$path, c(world$installer, world$lab, world$mine))
  expect_type(json$writable, "logical")
  expect_identical(run_profile(world, "list", "extra")$status, 1L)
  expect_match(run_profile(world, "list", "--bad")$err, "unknown option --bad", fixed = TRUE)
})

test_that("find_profile() takes a name or a file, and refuses a name two profiles share", {
  world <- profile_world()
  profiles <- ravemanager:::list_profiles()
  expect_identical(ravemanager:::find_profile("lab", profiles)$path, world$lab)
  expect_identical(ravemanager:::find_profile("default", profiles)$kind, "application")
  expect_identical(ravemanager:::find_profile(world$mine, profiles)$label, "mine (User)")
  expect_identical(ravemanager:::find_profile(world$mine, profiles)$name, "mine")
  # a file that is not listed is kind "other"
  elsewhere <- make_test_profile(file.path(dirname(world$root), "elsewhere"), "x.dcf")
  found <- ravemanager:::find_profile(elsewhere, profiles)
  expect_identical(found$kind, "other")
  expect_identical(found$label, "x (not listed)")
  expect_error(ravemanager:::find_profile("nope", profiles), "rave profile: no profile named nope", fixed = TRUE)
  expect_error(
    ravemanager:::find_profile(file.path(world$root, "gone.dcf"), profiles),
    sprintf("rave profile: no profile file at %s", file.path(world$root, "gone.dcf")), fixed = TRUE
  )
  # the account has a profile named like an application's
  file.copy(world$lab, file.path(world$paths$profiles, "lab.dcf"))
  profiles <- ravemanager:::list_profiles()
  expect_error(
    ravemanager:::find_profile("lab", profiles),
    sprintf("rave profile: lab names two profiles, %s and %s. Give the file instead.",
            world$lab, file.path(world$paths$profiles, "lab.dcf")),
    fixed = TRUE
  )
  expect_identical(ravemanager:::find_profile(file.path(world$paths$profiles, "lab.dcf"), profiles)$kind, "user")
})

test_that("profile show marks the editable fields by kind and lists the problems", {
  skip_if_not_installed("jsonlite")
  world <- profile_world()
  app <- run_profile(world, "show", "lab")
  expect_identical(app$status, 0L)
  expect_identical(app$out[[1]], "lab (Application)")
  expect_identical(app$out[[2]], world$lab)
  expect_true(any(grepl("^paths/data: .* \\(can change\\)$", app$out)))
  expect_true("    Path to processing folder" %in% app$out)
  expect_false(any(grepl("^paths/library", app$out)) && any(grepl("^paths/library.*can change", app$out)))
  expect_false(any(grepl("^paths/runtime_root:.*can change", app$out)))
  expect_true(any(grepl("^paths/runtime_root: ", app$out)))
  user <- run_profile(world, "show", world$mine)
  expect_true(any(grepl("^paths/library:.*\\(can change\\)$", user$out)))
  expect_true("    Path to R library" %in% user$out)
  expect_true("Problems:" %in% user$out || "No problems." %in% user$out)

  json <- parse_json(run_profile(world, "show", "lab", "--json")$out, simplifyVector = FALSE)
  expect_identical(names(json), c("name", "kind", "label", "path", "writable", "fields", "problems"))
  fields <- json$fields
  expect_identical(names(fields[[1]]), c("field", "value", "description", "editable"))
  editable <- vapply(fields, function(x) x$editable, NA)
  names(editable) <- vapply(fields, function(x) x$field, "")
  expect_true(editable[["paths/data"]])
  expect_false(editable[["paths/runtime_root"]])
  expect_false(isTRUE(editable["paths/library"]))
  # problems: a data folder that cannot be made
  blocker <- read_only_folder(world)
  ravemanager:::save_profile_fields(world$mine, c("paths/data" = blocker))
  run <- run_profile(world, "show", "mine")
  expect_true("Problems:" %in% run$out)
  expect_true(any(grepl("paths/data .* cannot be written to", run$out)))
  json <- parse_json(run_profile(world, "show", "mine", "--json")$out, simplifyVector = FALSE)
  expect_match(json$problems[[1]], "cannot be written to")
})

test_that("profile check reports problems of the changes and saves nothing", {
  skip_if_not_installed("jsonlite")
  world <- profile_world()
  before <- ravemanager:::read_state_dcf(world$mine)
  good <- run_profile(world, "check", world$mine, paste0("paths/bids=", file.path(world$root, "b2")))
  expect_identical(good$status, 0L)
  expect_identical(good$out, "No problems.")
  json <- run_profile(world, "check", world$mine, "--json")
  expect_identical(paste(json$out, collapse = ""), sprintf('{"path":"%s","problems":[]}', world$mine))
  blocker <- read_only_folder(world)
  bad <- run_profile(world, "check", "mine", paste0("paths/data=", blocker))
  expect_identical(bad$status, 1L)
  expect_match(bad$out, "paths/data .* cannot be written to")
  badjson <- run_profile(world, "check", "mine", paste0("paths/data=", blocker), "--json")
  expect_identical(badjson$status, 1L)
  parsed <- parse_json(badjson$out, simplifyVector = FALSE)
  expect_identical(parsed$path, world$mine)
  expect_length(parsed$problems, 1L)
  # a field the kind may not change
  refused <- run_profile(world, "check", "lab", "paths/library=/x")
  expect_identical(refused$status, 1L)
  expect_match(refused$err, "paths/library cannot be changed in this profile. These can: paths/data, paths/raw, paths/bids, threeBrain/template_subject.", fixed = TRUE)
  expect_identical(ravemanager:::read_state_dcf(world$mine), before)
  expect_identical(list.files(world$paths$profiles), "mine.dcf")
})

test_that("profile set saves the account's own profile in place, and an application profile as the account's copy", {
  skip_if_not_installed("jsonlite")
  world <- profile_world()
  new_data <- file.path(world$root, "d2")
  run <- run_profile(world, "set", "mine", paste0("paths/data=", new_data))
  expect_identical(run$status, 0L)
  expect_identical(run$out, paste("Saved", world$mine))
  expect_identical(ravemanager:::read_state_dcf(world$mine)[["paths/data"]], new_data)
  expect_identical(ravemanager:::read_state_dcf(world$mine)[["paths/raw"]], file.path(world$root, "raw-mine"))
  # an application profile: the account's copy, under its name
  before <- ravemanager:::read_state_dcf(world$lab)
  copy <- file.path(world$paths$profiles, "lab.dcf")
  run <- run_profile(world, "set", "lab", paste0("paths/data=", new_data), "--json")
  expect_identical(run$status, 0L)
  expect_identical(paste(run$out, collapse = ""), sprintf('{"path":"%s","saved":true,"problems":[]}', copy))
  expect_identical(ravemanager:::read_state_dcf(copy)[["paths/data"]], new_data)
  expect_identical(ravemanager:::read_state_dcf(world$lab), before)
  # the installer's is "default"; --as names another copy
  as <- run_profile(world, "set", "default", paste0("paths/raw=", new_data), "--as=mine2")
  expect_identical(as$status, 0L)
  expect_identical(as$out, paste("Saved", file.path(world$paths$profiles, "mine2.dcf")))
  expect_identical(ravemanager:::read_state_dcf(file.path(world$paths$profiles, "mine2.dcf"))[["paths/raw"]], new_data)
  expect_false(file.exists(file.path(world$paths$profiles, "default.dcf")))
  # nothing to change
  nothing <- run_profile(world, "set", "mine")
  expect_identical(nothing$status, 0L)
  expect_match(nothing$err, "Nothing to save.", fixed = TRUE)
  nothing <- run_profile(world, "set", "mine", "--json")
  expect_identical(paste(nothing$out, collapse = ""), sprintf('{"path":"%s","saved":false,"problems":[]}', world$mine))
})

test_that("profile set refuses a field the kind may not change, a copy that exists, and a profile with problems", {
  skip_if_not_installed("jsonlite")
  world <- profile_world()
  before <- ravemanager:::read_state_dcf(world$mine)
  # a field the kind may not change, and a word that is not field=value
  refused <- run_profile(world, "set", "lab", "paths/pandoc=/x")
  expect_identical(refused$status, 1L)
  expect_match(refused$err, "paths/pandoc cannot be changed in this profile.", fixed = TRUE)
  expect_identical(run_profile(world, "set", "mine", "paths/data")$status, 1L)
  expect_identical(run_profile(world, "set", "mine", "paths/conda=/x")$status, 1L)
  # a copy that exists
  file.copy(world$lab, file.path(world$paths$profiles, "lab.dcf"))
  exists <- run_profile(world, "set", world$lab, "paths/data=/x")
  expect_identical(exists$status, 1L)
  expect_false(grepl("Saved", exists$err))
  expect_match(exists$err, "lab (User) exists: choose it to make changes.", fixed = TRUE)
  taken <- run_profile(world, "set", world$lab, "paths/data=/x", "--as=Mine")
  expect_identical(taken$status, 1L)
  expect_match(taken$err, "mine (User) exists already. Choose another name.", fixed = TRUE)
  expect_identical(run_profile(world, "set", world$lab, "paths/data=/x", "--as=a b")$status, 1L)
  # problems: nothing is written
  blocker <- read_only_folder(world)
  bad <- run_profile(world, "set", "mine", paste0("paths/data=", blocker))
  expect_identical(bad$status, 1L)
  expect_match(bad$err, "Not saved. Fix these problems first:", fixed = TRUE)
  expect_match(bad$err, "cannot be written to")
  expect_identical(ravemanager:::read_state_dcf(world$mine), before)
  json <- run_profile(world, "set", "mine", paste0("paths/data=", blocker), "--json")
  expect_identical(json$status, 1L)
  parsed <- parse_json(json$out, simplifyVector = FALSE)
  expect_identical(parsed$path, world$mine)
  expect_false(parsed$saved)
  expect_length(parsed$problems, 1L)
  expect_identical(ravemanager:::read_state_dcf(world$mine), before)
  # a file that is not listed is not saved in place
  elsewhere <- make_test_profile(file.path(dirname(world$root), "elsewhere"), "x.dcf")
  expect_identical(run_profile(world, "set", elsewhere, "paths/data=/x")$status, 1L)
  # a profile the account cannot write
  Sys.chmod(world$mine, "0444")
  skip_if(file.access(world$mine, 2L) == 0L, "this account can write a read-only file")
  locked <- run_profile(world, "set", "mine", "paths/raw=/x")
  expect_identical(locked$status, 1L)
  expect_match(locked$err, "This account cannot write this profile.", fixed = TRUE)
})

test_that("profile import takes the name from the file or --name, with the old name rules", {
  skip_if_not_installed("jsonlite")
  world <- profile_world()
  other <- make_test_profile(file.path(dirname(world$root), "other"), "Lab Copy 2.dcf")
  expect_identical(ravemanager:::profile_name_from_file("/x/Lab Copy 2.dcf"), "Lab-Copy-2")
  expect_identical(ravemanager:::profile_name_from_file("/x/_.hidden.DCF"), "hidden")
  expect_identical(ravemanager:::profile_name_from_file(""), "")
  profiles <- ravemanager:::list_profiles()
  personal <- world$paths$profiles
  expect_match(ravemanager:::profile_name_problem("", profiles, personal), "Type a name for the profile.", fixed = TRUE)
  expect_match(ravemanager:::profile_name_problem("a b", profiles, personal), "use letters, digits", fixed = TRUE)
  expect_identical(ravemanager:::profile_name_problem("LAB", profiles, personal), "lab (Application) exists already. Choose another name.")
  file.create(file.path(personal, "taken.txt"))
  file.create(file.path(personal, "x.dcf"))
  expect_match(ravemanager:::profile_name_problem("x", profiles, personal), "x.dcf exists already. Choose another name.", fixed = TRUE)
  expect_null(ravemanager:::profile_name_problem("fresh", profiles, personal))

  run <- run_profile(world, "import", other, paste0("paths/data=", file.path(world$root, "d3")))
  target <- file.path(personal, "Lab-Copy-2.dcf")
  expect_identical(run$status, 0L)
  expect_identical(run$out, paste("Saved", target))
  expect_identical(ravemanager:::read_state_dcf(target)[["paths/data"]], file.path(world$root, "d3"))
  expect_identical(ravemanager:::read_state_dcf(other)[["paths/data"]], file.path(dirname(world$root), "other", "data"))
  # a name taken, and --name
  again <- run_profile(world, "import", other)
  expect_identical(again$status, 1L)
  expect_match(again$err, "Lab-Copy-2 (User) exists already. Choose another name.", fixed = TRUE)
  lib <- file.path(world$root, "lib")
  dir.create(lib)
  named <- run_profile(world, "import", other, "--name=Fresh.dcf", paste0("paths/raw=", lib), "--json")
  expect_identical(named$status, 0L)
  expect_identical(paste(named$out, collapse = ""),
                   sprintf('{"path":"%s","saved":true,"problems":[]}', file.path(personal, "Fresh.dcf")))
  expect_identical(ravemanager:::read_state_dcf(file.path(personal, "Fresh.dcf"))[["paths/raw"]], lib)
  expect_identical(run_profile(world, "import", other, "--name=default")$status, 1L)
  # not a profile, a file that is gone, problems
  writeLines("x", file.path(world$root, "notes.txt"))
  expect_identical(run_profile(world, "import", file.path(world$root, "notes.txt"))$status, 1L)
  expect_match(run_profile(world, "import", file.path(world$root, "gone.dcf"))$err, "no profile file at", fixed = TRUE)
  blocker <- read_only_folder(world)
  bad <- run_profile(world, "import", other, "--name=bad", paste0("paths/data=", blocker))
  expect_identical(bad$status, 1L)
  expect_match(bad$err, "Not saved. Fix these problems first:", fixed = TRUE)
  expect_false(file.exists(file.path(personal, "bad.dcf")))
  badjson <- run_profile(world, "import", other, "--name=bad", paste0("paths/data=", blocker), "--json")
  expect_identical(badjson$status, 1L)
  expect_false(parse_json(badjson$out)$saved)
})
