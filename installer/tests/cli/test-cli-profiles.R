
test_that("list_profiles() lists the application's profiles, the installer's first as default, then the account's own", {
  root <- temp_path("pkgroot-")
  personal <- temp_path("personal-")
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
  none <- ravemanager:::list_profiles("", temp_path("none-"))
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

test_that("an installer's profile among the account's own is listed once, and the other profiles there are the account's", {
  # A RAVE installed for one account: its profile, default.dcf, lies with the
  # account's profiles
  folder <- temp_path("personal-")
  on.exit(unlink(folder, recursive = TRUE))
  installer <- make_test_profile(folder, "default.dcf")
  user <- make_test_profile(folder, "user.dcf")
  expect_identical(ravemanager:::application_profile_dir(installer, folder), "")
  expect_identical(ravemanager:::application_profile_dir(installer, file.path(folder, ".")), "")
  profiles <- ravemanager:::list_profiles(installer, folder)
  expect_identical(profiles$label, c("default (Application)", "user (User)"))
  expect_identical(profiles$path, c(installer, user))

  # So there is no folder for more of the application's
  asNamespace("withr")$local_envvar(RAVE_PKG_PROFILE = installer)
  expect_identical(ravemanager:::profile_folders(folder), list(
    user = list(path = folder, writable = TRUE), application = list(path = "", writable = FALSE)
  ))
  target <- function(...) ravemanager:::profile_copy_target(..., profiles = profiles, personal_dir = folder)
  expect_identical(
    target("lab", to = "application")$problem,
    "This RAVE is installed for your account only, so every new profile is yours: leave out --to=application."
  )
  expect_identical(target("lab"), list(path = file.path(folder, "lab.dcf"), replaces = FALSE))
  # A copy cannot take the installer's name by mistake
  expect_identical(target("default")$problem,
                   "default (Application) exists already. Choose another name, or overwrite it.")
})

test_that("profile_label() gives a listed profile's label, and a file not listed its name with (not listed)", {
  root <- file.path(temp_path("pkgroot-"), "apps rave")
  personal <- file.path(temp_path("personal-"), "home with space")
  on.exit(unlink(dirname(c(root, personal)), recursive = TRUE))
  installer <- make_test_profile(root, "rave.dcf")
  dir.create(personal, recursive = TRUE)
  writeLines("paths/data: /x", file.path(personal, "mine.dcf"))
  profiles <- ravemanager:::list_profiles(installer, personal)

  expect_identical(ravemanager:::profile_label(installer, profiles), "default (Application)")
  expect_identical(ravemanager:::profile_label(file.path(personal, "mine.dcf"), profiles), "mine (User)")
  # Another spelling of a listed file: through a link, or with ./ in it
  link <- file.path(dirname(personal), "link")
  ravemanager:::link_folder(personal, link)
  expect_identical(ravemanager:::profile_label(file.path(link, ".", "mine.dcf"), profiles), "mine (User)")
  # Not listed: its file name without .dcf (any case)
  expect_identical(ravemanager:::profile_label(file.path(root, "gone.dcf"), profiles), "gone (not listed)")
  expect_identical(ravemanager:::profile_label("/x/Lab Profile.DCF", profiles), "Lab Profile (not listed)")
  expect_identical(ravemanager:::profile_label("/x/lab.yaml", profiles[0, ]), "lab.yaml (not listed)")
  # By default the profiles of this account and of RAVE_PKG_PROFILE's folder
  asNamespace("withr")$local_envvar(c(RAVE_PKG_PROFILE = installer, home_vars(dirname(personal))))
  expect_identical(ravemanager:::profile_label(installer), "default (Application)")
})

test_that("is_profile_file() takes a .dcf file of one record of <section>/<key> fields", {
  root <- temp_path("pkgroot-")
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
  root <- temp_path("pkgroot-")
  on.exit(unlink(root, recursive = TRUE))
  source <- make_test_profile(root)
  before <- ravemanager:::read_state_dcf(source)
  target_dir <- temp_path("personal-")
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
  root <- temp_path("pkgroot-")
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
  root <- temp_path("pkgroot-")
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
  root <- temp_path("pkgroot-")
  on.exit(unlink(root, recursive = TRUE))
  profile <- make_test_profile(root)
  dir.create(file.path(root, "data"))
  dir.create(file.path(root, "raw"))
  dir.create(file.path(root, "bids"))
  expect_identical(ravemanager:::validate_profile_file(profile, user = "alice"), character())
  lock_folder(file.path(root, "data"))
  problems <- ravemanager:::validate_profile_file(profile, user = "alice")
  expect_length(problems, 1)
  expect_match(problems, "paths/data", fixed = TRUE)
  expect_match(problems, "written", fixed = TRUE)
  # nothing was made by checking: the runtime folder is still not there
  expect_false(dir.exists(file.path(root, "runtime")))
})

test_that("validate_profile_file() reports missing folders and an uninstalled template", {
  root <- temp_path("pkgroot-")
  on.exit(unlink(root, recursive = TRUE))
  profile <- make_test_profile(
    root, extra = list(
      "paths/data" = file.path(root, "a-file", "nope", "data"),
      "threeBrain/template_subject" = "N27"
    )
  )
  # a folder inside a regular file: no account can make it, root or an
  # administrator included, on any system
  file.create(file.path(root, "a-file"))
  problems <- ravemanager:::validate_profile_file(profile, user = "alice")
  expect_true(any(grepl("^paths/data .* cannot be created$", problems)))
  expect_match(paste(problems, collapse = "\n"), "N27", fixed = TRUE)
  # folders that can be made are fine
  ok <- make_test_profile(temp_path("pkgroot2-"))
  on.exit(unlink(dirname(ok), recursive = TRUE), add = TRUE)
  expect_identical(ravemanager:::validate_profile_file(ok, user = "alice"), character())
})

test_that("installed_template_subjects() lists the template brains: the folders that hold mri or surf", {
  root <- temp_path("pkgroot-")
  on.exit(unlink(root, recursive = TRUE))
  profile <- make_test_profile(root)
  expect_identical(ravemanager:::installed_template_subjects(profile), character())
  templates <- file.path(root, "share", "UserPreferences", "shared", "data", "R", "threeBrain")
  dir.create(file.path(templates, "N27", "mri"), recursive = TRUE)
  dir.create(file.path(templates, "fsaverage", "surf"), recursive = TRUE)
  file.create(file.path(templates, "readme.txt"))
  # What is in that folder and is no brain: what unzipping leaves, the MNI
  # template data, the electrode prototypes, a download that was cut short
  file.create(file.path(templates, "fsaverage_fs.zip"))
  dir.create(file.path(templates, "__MACOSX", "fsaverage"), recursive = TRUE)
  dir.create(file.path(templates, "templates", "mni_icbm152_nlin_asym_09b"), recursive = TRUE)
  dir.create(file.path(templates, "prototypes"))
  dir.create(file.path(templates, "cvs_avg35_inMNI152"))
  file.create(file.path(templates, "cvs_avg35_inMNI152", "mri"))
  expect_setequal(ravemanager:::installed_template_subjects(profile), c("fsaverage", "N27"))
  expect_identical(ravemanager:::template_brain_names(templates), ravemanager:::installed_template_subjects(profile))
  expect_identical(ravemanager:::template_brain_names(file.path(root, "nowhere")), character())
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
  asNamespace("withr")$local_envvar(c(RAVE_PKG_PROFILE = installer, home_vars(home)), .local_envir = env)
  list(root = root, installer = installer, lab = lab, home = home, paths = paths,
       mine = file.path(paths$profiles, "mine.dcf"))
}

# A folder this account cannot write to: a data folder with it is a problem
read_only_folder <- function(world, env = parent.frame()) {
  folder <- file.path(world$root, "read-only")
  dir.create(folder)
  lock_folder(folder, env)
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
  expect_identical(names(json), c("name", "kind", "label", "path", "writable", "fields", "problems",
                                  "templates", "folders"))
  # the template brains installed with RAVE, and where a copy may go
  expect_identical(json$templates, list())
  expect_identical(json$folders$user, list(path = world$paths$profiles, writable = TRUE))
  expect_identical(json$folders$application, list(path = world$root, writable = TRUE))
  dir.create(file.path(world$root, "share", "UserPreferences", "shared", "data", "R", "threeBrain", "N27", "mri"),
             recursive = TRUE)
  file.create(file.path(world$root, "share", "UserPreferences", "shared", "data", "R", "threeBrain", "notes.txt"))
  dir.create(file.path(world$root, "share", "UserPreferences", "shared", "data", "R", "threeBrain", "__MACOSX"))
  json <- parse_json(run_profile(world, "show", "lab", "--json")$out, simplifyVector = FALSE)
  expect_identical(json$templates, list("N27"))
  fields <- json$fields
  expect_identical(names(fields[[1]]), c("field", "value", "description", "editable", "default"))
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

test_that("profile show lists the comments folder, which nobody can change", {
  skip_if_not_installed("jsonlite")
  world <- profile_world()
  shown <- function(what) {
    json <- parse_json(run_profile(world, "show", what, "--json")$out, simplifyVector = FALSE)
    fields <- json$fields
    names(fields) <- vapply(fields, function(x) x$field, "")
    list(field = fields[["paths/comments"]], problems = unlist(json$problems))
  }
  # an installer's profile made before the field: its default
  default <- ravemanager:::profile_default_comments()
  expect_identical(
    shown("lab")$field,
    list(field = "paths/comments", value = default, description = "Path to comments folder", editable = FALSE,
         default = "")
  )
  expect_identical(shown("lab")$problems, NULL)
  text <- run_profile(world, "show", world$mine)$out
  expect_true(paste("paths/comments:", default) %in% text)
  expect_false("    Path to comments folder" %in% text)
  # the field, as it is written
  record <- ravemanager:::read_state_dcf(world$lab)
  record[["paths/comments"]] <- "~/lab comments"
  ravemanager:::write_state_dcf(world$lab, record)
  expect_identical(shown("lab")$field$value, "~/lab comments")
  expect_identical(sum(startsWith(run_profile(world, "show", "lab")$out, "paths/comments:")), 1L)
  # it cannot be set, in any kind of profile
  for (what in c("lab", world$mine)) {
    refused <- run_profile(world, "set", what, "paths/comments=/elsewhere")
    expect_identical(refused$status, 1L)
    expect_match(refused$err, "paths/comments cannot be changed in this profile.", fixed = TRUE)
  }
  expect_identical(ravemanager:::read_state_dcf(world$lab)[["paths/comments"]], "~/lab comments")
  # a folder that cannot be made or written to is a problem, named once
  blocker <- read_only_folder(world)
  record[["paths/comments"]] <- file.path(blocker, "comments")
  ravemanager:::write_state_dcf(world$lab, record)
  # the folder is named with single slashes (R's temporary folder has "//")
  plain <- gsub("/+", "/", blocker)
  expect_identical(
    shown("lab")$problems,
    sprintf("paths/comments %s does not exist and cannot be created", file.path(plain, "comments"))
  )
  record[["paths/comments"]] <- blocker
  ravemanager:::write_state_dcf(world$lab, record)
  expect_identical(shown("lab")$problems, sprintf("paths/comments %s cannot be written to", plain))
  record[["paths/comments"]] <- "comments"
  ravemanager:::write_state_dcf(world$lab, record)
  expect_identical(shown("lab")$problems, sprintf("paths/comments comments must start with %s or ~/", path_start()))
})

test_that("the account's own profiles can change R's folders; show says what an empty one means", {
  skip_if_not_installed("jsonlite")
  world <- profile_world()
  asNamespace("withr")$local_envvar(
    R_USER_DATA_DIR = NA, R_USER_CACHE_DIR = NA, R_USER_CONFIG_DIR = file.path(world$root, "my own config"),
    RAVE_PROFILE_R_USER_DATA_DIR = NA, RAVE_PROFILE_R_USER_CONFIG_DIR = NA, RAVE_PROFILE_R_USER_CACHE_DIR = NA
  )
  r_fields <- c("paths/r_user_data", "paths/r_user_config", "paths/r_user_cache")
  expect_identical(ravemanager:::profile_editable("application"),
                   c("paths/data", "paths/raw", "paths/bids", "threeBrain/template_subject"))
  expect_identical(
    ravemanager:::profile_editable("user"),
    c("paths/data", "paths/raw", "paths/bids", "threeBrain/template_subject",
      "paths/library", "paths/pandoc", "paths/conda_env", r_fields)
  )
  shown <- function(what) {
    json <- parse_json(run_profile(world, "show", what, "--json")$out, simplifyVector = FALSE)
    fields <- json$fields
    names(fields) <- vapply(fields, function(x) x$field, "")
    fields
  }
  # What an empty field means: the data folder every account shares under
  # the profile's root, and R's own config and cache folders
  defaults <- c(
    file.path(normalizePath(file.path(world$root, "share"), winslash = "/"), "UserPreferences", "shared", "data"),
    file.path(world$root, "my own config"),
    ravemanager:::account_r_dir("cache")
  )
  mine <- shown(world$mine)
  expect_identical(
    mine[["paths/r_user_data"]],
    list(field = "paths/r_user_data", value = "", description = "Path to R's data folder (pipelines and modules)",
         editable = TRUE, default = defaults[[1]])
  )
  expect_identical(
    mine[["paths/r_user_config"]],
    list(field = "paths/r_user_config", value = "",
         description = "Path to R's settings folder (RAVE settings and module registries)",
         editable = TRUE, default = defaults[[2]])
  )
  expect_identical(
    mine[["paths/r_user_cache"]],
    list(field = "paths/r_user_cache", value = "", description = "Path to R's cache folder (snippets)",
         editable = TRUE, default = defaults[[3]])
  )
  expect_identical(mine[["paths/library"]]$default, "")
  text <- run_profile(world, "show", world$mine)$out
  at <- which(text == "paths/r_user_config:  (can change)")
  expect_length(at, 1L)
  expect_identical(
    text[at + 1:2],
    c("    Path to R's settings folder (RAVE settings and module registries)",
      paste("    When empty:", defaults[[2]]))
  )
  expect_identical(sum(startsWith(text, "    When empty: ")), 3L)

  # An application profile does not show them, unless it has the lines; it
  # cannot change them
  expect_false(any(r_fields %in% names(shown("lab"))))
  expect_false(any(grepl("When empty", run_profile(world, "show", "lab")$out, fixed = TRUE)))
  refused <- run_profile(world, "set", "lab", "paths/r_user_data=/x")
  expect_identical(refused$status, 1L)
  expect_match(
    refused$err,
    "paths/r_user_data cannot be changed in this profile. These can: paths/data, paths/raw, paths/bids, threeBrain/template_subject.",
    fixed = TRUE
  )
  record <- ravemanager:::read_state_dcf(world$lab)
  record[["paths/r_user_config"]] <- "/Applications/rave/UserPreferences/shared/users/{user}/config"
  ravemanager:::write_state_dcf(world$lab, record)
  lab <- shown("lab")[["paths/r_user_config"]]
  expect_identical(lab$value, "/Applications/rave/UserPreferences/shared/users/{user}/config")
  expect_false(lab$editable)

  # Saved in the account's own, `{user}` and `~` as typed; an empty value
  # goes back to what empty means
  folder <- file.path(world$root, "r folders", "{user}", "config")
  run <- run_profile(world, "set", "mine", paste0("paths/r_user_config=", folder), "paths/r_user_cache=~/my cache")
  expect_identical(run$status, 0L)
  saved <- ravemanager:::read_state_dcf(world$mine)
  expect_identical(saved[["paths/r_user_config"]], folder)
  expect_identical(saved[["paths/r_user_cache"]], "~/my cache")
  expect_identical(shown(world$mine)[["paths/r_user_config"]]$value, folder)
  # nothing is made by saving
  expect_false(dir.exists(file.path(world$root, "r folders")))
  run <- run_profile(world, "set", "mine", "paths/r_user_config=")
  expect_identical(run$status, 0L)
  expect_identical(shown(world$mine)[["paths/r_user_config"]]$value, "")
  expect_identical(ravemanager:::pkg_profile_env(world$mine)[["R_USER_CACHE_DIR"]],
                   gsub("/+", "/", file.path(world$home, "my cache")))

  # Problems: the shape, and a folder that cannot be made or written to
  bad <- run_profile(world, "check", "mine", "paths/r_user_data=here/there")
  expect_identical(bad$status, 1L)
  expect_identical(bad$out, sprintf("paths/r_user_data here/there must start with %s or ~/", path_start()))
  blocker <- read_only_folder(world)
  plain <- gsub("/+", "/", blocker)
  bad <- run_profile(world, "check", "mine", paste0("paths/r_user_cache=", file.path(blocker, "{user}", "cache")))
  expect_identical(
    bad$out,
    sprintf("paths/r_user_cache %s does not exist and cannot be created",
            file.path(plain, ravemanager:::profile_user(), "cache"))
  )
  bad <- run_profile(world, "check", "mine", paste0("paths/r_user_data=", blocker))
  expect_identical(bad$out, sprintf("paths/r_user_data %s cannot be written to", plain))
  refused <- run_profile(world, "set", "mine", paste0("paths/r_user_data=", blocker))
  expect_identical(refused$status, 1L)
  expect_match(refused$err, "Not saved. Fix these problems first:", fixed = TRUE)
})

test_that("a profile without build/root shows no comments folder", {
  skip_if_not_installed("jsonlite")
  world <- profile_world()
  record <- ravemanager:::read_state_dcf(world$mine)
  ravemanager:::write_state_dcf(world$mine, record[names(record) != "build/root"])
  json <- parse_json(run_profile(world, "show", world$mine, "--json")$out, simplifyVector = FALSE)
  expect_false("paths/comments" %in% vapply(json$fields, function(x) x$field, ""))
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

test_that("profile set saves either kind of profile in place, keeping the file's mode", {
  skip_if_not_installed("jsonlite")
  world <- profile_world()
  new_data <- file.path(world$root, "d2")
  run <- run_profile(world, "set", "mine", paste0("paths/data=", new_data))
  expect_identical(run$status, 0L)
  expect_identical(run$out, paste("Saved", world$mine))
  expect_identical(ravemanager:::read_state_dcf(world$mine)[["paths/data"]], new_data)
  expect_identical(ravemanager:::read_state_dcf(world$mine)[["paths/raw"]], file.path(world$root, "raw-mine"))
  # an application profile is saved in the application's folder, not copied
  Sys.chmod(world$lab, "0664", use_umask = FALSE)
  others <- ravemanager:::read_state_dcf(world$lab)
  run <- run_profile(world, "set", "lab", paste0("paths/data=", new_data), "--json")
  expect_identical(run$status, 0L)
  expect_identical(paste(run$out, collapse = ""), sprintf('{"path":"%s","saved":true,"problems":[]}', world$lab))
  saved <- ravemanager:::read_state_dcf(world$lab)
  expect_identical(saved[["paths/data"]], new_data)
  expect_identical(saved[setdiff(names(others), "paths/data")], others[setdiff(names(others), "paths/data")])
  expect_mode(world$lab, "664")
  expect_identical(list.files(world$paths$profiles), "mine.dcf")
  # the installer's, by its name "default"
  run <- run_profile(world, "set", "default", paste0("paths/raw=", new_data))
  expect_identical(run$out, paste("Saved", world$installer))
  expect_identical(ravemanager:::read_state_dcf(world$installer)[["paths/raw"]], new_data)
  # nothing to change
  nothing <- run_profile(world, "set", "mine")
  expect_identical(nothing$status, 0L)
  expect_match(nothing$err, "Nothing to save.", fixed = TRUE)
  nothing <- run_profile(world, "set", "mine", "--json")
  expect_identical(paste(nothing$out, collapse = ""), sprintf('{"path":"%s","saved":false,"problems":[]}', world$mine))
})

test_that("profile set --as saves a copy, among the account's own or with --to=application the application's", {
  skip_if_not_installed("jsonlite")
  world <- profile_world()
  new_data <- file.path(world$root, "d2")
  lab_before <- ravemanager:::read_state_dcf(world$lab)
  # an application profile's copy among the account's own, with the changes
  copy <- file.path(world$paths$profiles, "lab2.dcf")
  run <- run_profile(world, "set", "lab", paste0("paths/data=", new_data), "--as=lab2.dcf", "--json")
  expect_identical(run$status, 0L)
  expect_identical(paste(run$out, collapse = ""), sprintf('{"path":"%s","saved":true,"problems":[]}', copy))
  expect_identical(ravemanager:::read_state_dcf(copy)[["paths/data"]], new_data)
  expect_identical(ravemanager:::read_state_dcf(world$lab), lab_before)
  # a name an application profile has is free among the account's own
  run <- run_profile(world, "set", "lab", "--as=lab")
  expect_identical(run$out, paste("Saved", file.path(world$paths$profiles, "lab.dcf")))
  expect_identical(ravemanager:::read_state_dcf(file.path(world$paths$profiles, "lab.dcf")), lab_before)
  # the account's own profile among the application's, as the group may change them
  run <- run_profile(world, "set", "mine", "--as=shared", "--to=application")
  shared <- file.path(world$root, "shared.dcf")
  expect_identical(run$out, paste("Saved", shared))
  expect_identical(ravemanager:::read_state_dcf(shared), ravemanager:::read_state_dcf(world$mine))
  expect_mode(shared, "664")
  # a name taken in that folder (case ignored): refused without --overwrite
  taken <- run_profile(world, "set", "mine", "paths/data=/x", "--as=LAB2")
  expect_identical(taken$status, 1L)
  expect_match(taken$err, "lab2 (User) exists already. Choose another name, or overwrite it.", fixed = TRUE)
  over <- run_profile(world, "set", "mine", paste0("paths/raw=", new_data), "--as=LAB2", "--overwrite")
  expect_identical(over$status, 0L)
  expect_identical(over$out, paste("Saved", copy))
  expected <- ravemanager:::read_state_dcf(world$mine)
  expected[["paths/raw"]] <- new_data
  expect_identical(ravemanager:::read_state_dcf(copy), expected)
  # "default" among the application's is the installer's profile
  refused <- run_profile(world, "set", "mine", "--as=default", "--to=application")
  expect_match(refused$err, "default (Application) exists already.", fixed = TRUE)
  # (lab is a name of two profiles now: the file says which)
  run <- run_profile(world, "set", world$lab, paste0("paths/bids=", new_data), "--as=default", "--to=application",
                     "--overwrite")
  expect_identical(run$out, paste("Saved", world$installer))
  expect_identical(ravemanager:::read_state_dcf(world$installer)[["paths/bids"]], new_data)
})

test_that("profile set refuses a field the kind may not change, a copy it may not make, and a profile with problems", {
  skip_if_not_installed("jsonlite")
  world <- profile_world()
  before <- ravemanager:::read_state_dcf(world$mine)
  # a field the kind may not change, and a word that is not field=value
  refused <- run_profile(world, "set", "lab", "paths/pandoc=/x")
  expect_identical(refused$status, 1L)
  expect_match(refused$err, "paths/pandoc cannot be changed in this profile.", fixed = TRUE)
  expect_identical(run_profile(world, "set", "mine", "paths/data")$status, 1L)
  expect_identical(run_profile(world, "set", "mine", "paths/conda=/x")$status, 1L)
  # copies it may not make: a bad name, a folder that is not one, a file
  # that is not a profile (even with --overwrite), --to without --as
  expect_identical(run_profile(world, "set", world$lab, "paths/data=/x", "--as=a b")$status, 1L)
  expect_match(run_profile(world, "set", "mine", "--as=")$err, "Type a name for the profile.", fixed = TRUE)
  expect_match(run_profile(world, "set", "mine", "--as=x", "--to=elsewhere")$err,
               "--to must be user or application, not elsewhere.", fixed = TRUE)
  write.dcf(data.frame(Package = "foo", stringsAsFactors = FALSE), file.path(world$root, "additions.dcf"))
  notes <- run_profile(world, "set", "mine", "--as=additions", "--to=application", "--overwrite")
  expect_identical(notes$status, 1L)
  expect_match(notes$err, "additions.dcf is there and is not a RAVE profile. Choose another name.", fixed = TRUE)
  expect_identical(read.dcf(file.path(world$root, "additions.dcf"))[, "Package"], c(Package = "foo"))
  alone <- run_profile(world, "set", "mine", "--to=application")
  expect_identical(alone$status, 1L)
  expect_match(alone$err, "rave profile set: --to and --overwrite go with --as=<name>.", fixed = TRUE)
  expect_match(run_profile(world, "set", "mine", "--overwrite")$err, "go with --as", fixed = TRUE)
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
  copied <- run_profile(world, "set", "mine", paste0("paths/data=", blocker), "--as=fresh")
  expect_identical(copied$status, 1L)
  expect_false(file.exists(file.path(world$paths$profiles, "fresh.dcf")))
  # a file that is not listed is not saved in place
  elsewhere <- make_test_profile(file.path(dirname(world$root), "elsewhere"), "x.dcf")
  expect_identical(run_profile(world, "set", elsewhere, "paths/data=/x")$status, 1L)
  # profiles and folders the account cannot write
  Sys.chmod(world$lab, "0444")
  Sys.chmod(world$mine, "0444")
  asNamespace("withr")$defer(Sys.chmod(c(world$lab, world$mine), "0644"))
  skip_if(file.access(world$mine, 2L) == 0L, "this account can write a read-only file")
  locked <- run_profile(world, "set", "lab", "paths/raw=/x")
  expect_identical(locked$status, 1L)
  expect_match(locked$err, sprintf(
    "This account cannot write this profile, %s. Save a copy instead (Save As, or --as=<name>).", world$lab
  ), fixed = TRUE)
  expect_identical(run_profile(world, "set", "mine", "paths/raw=/x")$status, 1L)
  over <- run_profile(world, "set", "lab", "--as=mine", "--overwrite")
  expect_match(over$err, sprintf("This account cannot write mine (User), %s.", world$mine), fixed = TRUE)
  lock_folder(world$root)
  shut <- run_profile(world, "set", "lab", "--as=new", "--to=application")
  expect_match(shut$err, sprintf("This account cannot write to %s.", world$root), fixed = TRUE)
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
  target <- function(name, ...) ravemanager:::profile_copy_target(name, profiles = profiles, personal_dir = personal, ...)
  expect_identical(target("")$problem, "Type a name for the profile.")
  expect_match(target("a b")$problem, "use letters, digits", fixed = TRUE)
  expect_identical(target("MINE", offer = FALSE)$problem, "mine (User) exists already. Choose another name.")
  expect_identical(target("LAB", to = "application", offer = FALSE)$problem,
                   "lab (Application) exists already. Choose another name.")
  expect_identical(target("lab"), list(path = file.path(personal, "lab.dcf"), replaces = FALSE))
  expect_identical(target("Fresh.dcf", to = "application"), list(path = file.path(world$root, "Fresh.dcf"), replaces = FALSE))
  expect_identical(target("mine", overwrite = TRUE), list(path = world$mine, replaces = TRUE))
  file.create(file.path(personal, "taken.txt"))
  file.create(file.path(personal, "x.dcf"))
  expect_identical(target("x", overwrite = TRUE)$problem,
                   sprintf("%s is there and is not a RAVE profile. Choose another name.", file.path(personal, "x.dcf")))
  asNamespace("withr")$with_envvar(c(RAVE_PKG_PROFILE = file.path(world$root, "gone.dcf")), expect_identical(
    ravemanager:::profile_copy_target("y", "application", profiles = profiles, personal_dir = personal)$problem,
    "There is no folder of application profiles: the installer's profile is not there."
  ))
  # a folder of the account's own that is not there yet is made when written
  folders <- ravemanager:::profile_folders(file.path(personal, "not", "yet"), "")
  expect_identical(folders, list(user = list(path = file.path(personal, "not", "yet"), writable = TRUE),
                                 application = list(path = "", writable = FALSE)))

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
  # a name is taken only in the folder it goes to
  expect_identical(run_profile(world, "import", other, "--name=mine")$status, 1L)
  expect_match(run_profile(world, "import", other, "--name=mine")$err,
               "mine (User) exists already. Choose another name.", fixed = TRUE)
  expect_identical(run_profile(world, "import", other, "--name=default")$out,
                   paste("Saved", file.path(personal, "default.dcf")))
  expect_identical(run_profile(world, "import", other, "--name=default", "--to=application")$status, 1L)
  shared <- run_profile(world, "import", other, "--name=shared", "--to=application")
  expect_identical(shared$out, paste("Saved", file.path(world$root, "shared.dcf")))
  expect_mode(file.path(world$root, "shared.dcf"), "664")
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
