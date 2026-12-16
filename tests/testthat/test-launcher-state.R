skip_on_os("windows")

test_that("launcher_paths() names the log and support folders", {
  paths <- ravemanager:::launcher_paths(home = "/h")
  expect_identical(paths$logs, "/h/Library/Logs/RAVE")
  expect_identical(paths$launcher, "/h/Library/Logs/RAVE/Launcher")
  # One log for the launcher, its commands included: no folder of command logs
  expect_identical(paths$launcher_log, "/h/Library/Logs/RAVE/Launcher/launcher.log")
  expect_false("commands" %in% names(paths))
  expect_identical(paths$support, "/h/Library/Application Support/RAVE")
  expect_identical(paths$app, "/h/Library/Application Support/RAVE/LauncherApp")
  expect_identical(paths$settings, "/h/Library/Application Support/RAVE/LauncherApp/user-settings.dcf")
  expect_identical(paths$profiles, "/h/Library/Application Support/RAVE/profiles")
})

test_that("iso_time() puts a colon in the offset", {
  expect_match(ravemanager:::iso_time(), "^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}[+-][0-9]{2}:[0-9]{2}$")
  time <- as.POSIXct("2026-12-14 15:31:02", tz = "America/New_York")
  expect_identical(ravemanager:::iso_time(time), "2026-12-14T15:31:02-05:00")
})

test_that("parse_iso_time() reads the instant an ISO 8601 time with an offset names", {
  parse <- ravemanager:::parse_iso_time
  time <- as.POSIXct("2026-12-14 15:31:02", tz = "America/New_York")
  seconds <- function(x) as.numeric(x)
  expect_s3_class(parse("2026-12-14T15:31:02-05:00"), "POSIXct")
  expect_identical(seconds(parse("2026-12-14T15:31:02-05:00")), seconds(time))
  # The same instant with other offsets, or without the colon
  expect_identical(seconds(parse("2026-12-14T20:31:02Z")), seconds(time))
  expect_identical(seconds(parse("2026-12-15T05:31:02+09:00")), seconds(time))
  expect_identical(seconds(parse("2026-12-14T15:31:02-0500")), seconds(time))
  expect_identical(seconds(parse("2026-12-15T02:16:02+05:45")), seconds(time))
  # What iso_time() writes, in any zone of this R
  old_tz <- Sys.getenv("TZ", unset = NA)
  on.exit(if (is.na(old_tz)) Sys.unsetenv("TZ") else Sys.setenv(TZ = old_tz), add = TRUE)
  Sys.setenv(TZ = "Asia/Tokyo")
  now <- as.POSIXct(round(as.numeric(Sys.time())), origin = "1970-01-01")
  expect_identical(seconds(parse(ravemanager:::iso_time(now))), seconds(now))
  # Several at once; what is not such a time is NA
  expect_identical(seconds(parse(c("2026-12-14T20:31:02Z", "soon"))), c(seconds(time), NA))
  for (text in list("", "soon", NA_character_, "2026-12-14", "2026-12-14T15:31:02",
                    "2026-02-30T10:00:00-05:00", "2026-12-14 15:31:02-05:00", "x2026-12-14T15:31:02-05:00")) {
    expect_true(is.na(parse(text)), info = text)
  }
  expect_length(parse(character()), 0L)
})

test_that("build_last_change() is Updated, else the start of the day of BUILD's Date, else NA", {
  last <- ravemanager:::build_last_change
  updated <- "2026-12-14T15:31:02-05:00"
  instant <- ravemanager:::parse_iso_time(updated)
  expect_identical(as.numeric(last(c(Updated = updated, Date = "2026-12-01"))), as.numeric(instant))
  # Without an Updated that can be read: the day the build was made, from its
  # start in this R's zone
  old_tz <- Sys.getenv("TZ", unset = NA)
  on.exit(if (is.na(old_tz)) Sys.unsetenv("TZ") else Sys.setenv(TZ = old_tz), add = TRUE)
  Sys.setenv(TZ = "Asia/Tokyo")
  midnight <- as.numeric(as.POSIXct("2026-12-01 00:00:00", tz = "Asia/Tokyo"))
  expect_identical(as.numeric(last(c(Updated = "", Date = "2026-12-01"))), midnight)
  expect_identical(as.numeric(last(c(Updated = "soon", Date = "2026-12-01"))), midnight)
  expect_identical(as.numeric(last(c(Date = "2026-12-01"))), midnight)
  # The record read_build_record() gives
  root <- tempfile("build-")
  dir.create(root)
  on.exit(unlink(root, recursive = TRUE), add = TRUE)
  writeLines(c("BuildId: 2026.12.1", "Date: 2026-12-01"), file.path(root, "BUILD"))
  expect_identical(as.numeric(last(ravemanager:::read_build_record(root))), midnight)
  writeLines(c("BuildId: 2026.12.1", paste("Updated:", updated)), file.path(root, "UPDATED"))
  expect_identical(as.numeric(last(ravemanager:::read_build_record(root))), as.numeric(instant))
  # Neither
  for (record in list(c(Updated = "", Date = ""), c(Updated = "soon", Date = "unknown"), character(),
                      c(Updated = NA_character_, Date = NA_character_))) {
    expect_true(is.na(last(record)), info = deparse(record))
    expect_s3_class(last(record), "POSIXct")
  }
})

test_that("write_state_dcf() then read_state_dcf() round-trips fields with spaces and colons", {
  path <- file.path(tempfile("state-"), "deep", "x.dcf")
  on.exit(unlink(dirname(dirname(path)), recursive = TRUE))
  fields <- c(Command = "rave install r-foo", URL = "http://127.0.0.1:8124/",
              Started = "2026-12-14T15:31:02-05:00", Empty = "")
  ravemanager:::write_state_dcf(path, fields)
  expect_identical(ravemanager:::read_state_dcf(path), fields)
  # replaced, not appended
  ravemanager:::write_state_dcf(path, c(A = "1"))
  expect_identical(ravemanager:::read_state_dcf(path), c(A = "1"))
  expect_identical(list.files(dirname(path), all.files = TRUE, no.. = TRUE), "x.dcf")
})

test_that("read_state_dcf() returns character() for a missing file", {
  expect_identical(ravemanager:::read_state_dcf(tempfile()), character())
  empty <- tempfile()
  file.create(empty)
  on.exit(unlink(empty))
  expect_identical(ravemanager:::read_state_dcf(empty), character())
})

test_that("read_launcher_settings() fills defaults and keeps unknown fields", {
  path <- tempfile(fileext = ".dcf")
  on.exit(unlink(path))
  defaults <- ravemanager:::launcher_settings_defaults()
  expect_identical(
    defaults,
    c(Profile = "", TerminalOpen = "no", WindowWidth = "1100", WindowHeight = "720",
      SessionMaxDays = "2", LogKeepDays = "30", ServerEnabled = "no", ServerAddress = "",
      ServerPort = "17282")
  )
  expect_identical(ravemanager:::read_launcher_settings(path), defaults)

  # PortMode and Port, which an earlier launcher kept, are kept as unknown
  ravemanager:::write_state_dcf(path, c(Profile = "alice.dcf", Future = "x y", PortMode = "fixed"))
  settings <- ravemanager:::read_launcher_settings(path)
  expect_identical(settings[["Profile"]], "alice.dcf")
  expect_identical(settings[["TerminalOpen"]], "no")
  expect_identical(settings[["Future"]], "x y")
  expect_identical(settings[["PortMode"]], "fixed")

  out <- tempfile(fileext = ".dcf")
  on.exit(unlink(out), add = TRUE)
  ravemanager:::write_launcher_settings(settings, out)
  expect_identical(ravemanager:::read_launcher_settings(out), settings)
})

test_that("settings_days() reads a number of days, 0 for never, and the default for anything else", {
  settings <- c(SessionMaxDays = "5", LogKeepDays = "0")
  expect_identical(ravemanager:::settings_days(settings, "SessionMaxDays"), 5)
  expect_identical(ravemanager:::settings_days(settings, "LogKeepDays"), 0)
  expect_identical(ravemanager:::settings_days(c(SessionMaxDays = "1.5"), "SessionMaxDays"), 1.5)
  for (bad in c("", "two", "-1", "NA", "Inf")) {
    expect_identical(ravemanager:::settings_days(c(SessionMaxDays = bad), "SessionMaxDays"), 2, info = bad)
    expect_identical(ravemanager:::settings_days(c(LogKeepDays = bad), "LogKeepDays"), 30, info = bad)
  }
  expect_identical(ravemanager:::settings_days(character(), "LogKeepDays"), 30)
})

write_fake_build <- function(root) {
  dir.create(root, recursive = TRUE, showWarnings = FALSE)
  write.dcf(
    data.frame(BuildId = "2026.12.1", Date = "2026-12-01", RVersion = "4.6.2",
               stringsAsFactors = FALSE),
    file.path(root, "BUILD")
  )
}

test_that("write_updated_record() copies BuildId and RVersion from BUILD", {
  root <- tempfile("build-")
  on.exit(unlink(root, recursive = TRUE))
  write_fake_build(root)
  time <- as.POSIXct("2026-12-14 15:31:02", tz = "America/New_York")
  ravemanager:::write_updated_record(root, "rave install r-foo", user = "alice", time = time)
  record <- ravemanager:::read_build_record(root)
  expect_identical(record[["BuildId"]], "2026.12.1")
  expect_identical(record[["RVersion"]], "4.6.2")
  expect_identical(record[["Date"]], "2026-12-01")
  expect_identical(record[["Updated"]], "2026-12-14T15:31:02-05:00")
  expect_identical(record[["UpdatedBy"]], "alice")
  expect_identical(record[["Change"]], "rave install r-foo")
})

test_that("read_build_record() leaves the update fields empty before any change", {
  root <- tempfile("build-")
  on.exit(unlink(root, recursive = TRUE))
  write_fake_build(root)
  record <- ravemanager:::read_build_record(root)
  expect_identical(
    names(record),
    c("BuildId", "RVersion", "Date", "Updated", "UpdatedBy", "Change")
  )
  expect_identical(record[["Change"]], "")
  expect_identical(record[["BuildId"]], "2026.12.1")
})

test_that("write_updated_record() fails without BUILD", {
  root <- tempfile("build-")
  dir.create(root)
  on.exit(unlink(root, recursive = TRUE))
  expect_error(ravemanager:::write_updated_record(root, "x"), "BUILD")
  expect_false(file.exists(file.path(root, "UPDATED")))
})

test_that("copy_launcher_app() replaces app files and keeps user-settings.dcf", {
  source <- tempfile("launcher-source-")
  target <- file.path(tempfile("launcher-support-"), "LauncherApp")
  on.exit(unlink(c(source, dirname(target)), recursive = TRUE), add = TRUE)
  dir.create(file.path(source, "www", "shidashi"), recursive = TRUE)
  dir.create(file.path(source, "modules", "apps"), recursive = TRUE)
  writeLines("new index", file.path(source, "index.html"))
  writeLines("new js", file.path(source, "www", "shidashi", "index.js"))
  writeLines("apps", file.path(source, "modules", "apps", "server.R"))
  # A shipped file the package installs read-only
  Sys.chmod(file.path(source, "index.html"), "0444", use_umask = FALSE)

  # A first copy into a folder that does not exist yet
  expect_identical(ravemanager:::copy_launcher_app(source, target), target)
  expect_identical(readLines(file.path(target, "index.html")), "new index")
  expect_true(file.exists(file.path(target, "modules", "apps", "server.R")))

  # What the previous copy and shidashi left behind goes; the settings stay
  writeLines("old", file.path(target, "stale.R"))
  dir.create(file.path(target, "www", "stream"), recursive = TRUE)
  writeLines("x", file.path(target, "www", "stream", "token_1.bin"))
  writeLines("ui", file.path(target, "ui.R"))
  settings <- c(Profile = "/x/lab.dcf", PortMode = "fixed", Port = "8790")
  ravemanager:::write_state_dcf(file.path(target, "user-settings.dcf"), settings)
  writeLines("newer index", file.path(source, "www", "shidashi", "index.js"))

  expect_identical(ravemanager:::copy_launcher_app(source, target), target)
  expect_identical(
    sort(list.files(target, recursive = TRUE, all.files = TRUE)),
    sort(c("index.html", "modules/apps/server.R", "www/shidashi/index.js", "user-settings.dcf"))
  )
  expect_identical(readLines(file.path(target, "www", "shidashi", "index.js")), "newer index")
  expect_identical(ravemanager:::read_state_dcf(file.path(target, "user-settings.dcf")), settings)
  # The copy can be replaced again: its files are the account's to change
  expect_identical(unname(file.access(file.path(target, "index.html"), 2L)), 0L)
  expect_identical(ravemanager:::copy_launcher_app(source, target), target)

  # A source that is not there changes nothing
  expect_error(ravemanager:::copy_launcher_app(tempfile("missing-"), target), "launcher app")
  expect_true(file.exists(file.path(target, "index.html")))
})

test_that("start_launcher() is exported and checks its port first", {
  expect_true("start_launcher" %in% getNamespaceExports("ravemanager"))
  # load_all() exports every function, so the NAMESPACE file must say it too
  namespace <- file.path(getNamespaceInfo("ravemanager", "path"), "NAMESPACE")
  expect_true("export(start_launcher)" %in% readLines(namespace))
  for (port in list(80, 70000, "x", c(8000, 8001))) {
    expect_error(ravemanager::start_launcher(port = port, launch_browser = FALSE), "1024 to 65535")
  }
})

test_that("start_launcher()'s manual says what an interrupt cancels, and that it needs no new dependency", {
  rd <- file.path(getNamespaceInfo("ravemanager", "path"), "man", "start_launcher.Rd")
  skip_if_not(file.exists(rd), "the manual page is not installed")
  text <- paste(readLines(rd), collapse = " ")
  expect_match(text, "never an install or an update", fixed = TRUE)
  expect_match(text, "through their namespaces", fixed = TRUE)
  expect_match(text, "for a developer's R", fixed = TRUE)
})

test_that("launcher_exit_status() asks to start the launcher again only for 75", {
  # 75 is "restart me": only RAVE.app restarts the launcher, so the console
  # says to start it again
  expect_message(
    status <- ravemanager:::launcher_exit_status(75L),
    "The RAVE launcher stopped to load the new packages.", fixed = TRUE
  )
  expect_identical(status, 75L)
  expect_message(ravemanager:::launcher_exit_status(75), "rave launcher", fixed = TRUE)
  # Anything else is a plain stop (an interrupt gives 0)
  for (value in list(0L, NULL, NA, "x", 1L)) {
    expect_no_message(status <- ravemanager:::launcher_exit_status(value))
    expect_identical(status, 0L)
  }
})

test_that("launcher_build() is the library's build, otherwise the installer profile's", {
  tmp <- tempfile("launcher-build-")
  on.exit(unlink(tmp, recursive = TRUE), add = TRUE)
  make_build <- function(name, rave = TRUE) {
    path <- file.path(tmp, name)
    dir.create(file.path(path, "bin"), recursive = TRUE)
    dir.create(file.path(path, "library", "ravemanager"), recursive = TRUE)
    if (rave) {
      writeLines("#!/bin/sh", file.path(path, "bin", "rave"))
    }
    path
  }
  library_build <- make_build("library build")
  profile_build <- make_build("profile build")
  not_a_build <- make_build("not a build", rave = FALSE)
  profile <- file.path(tmp, "rave.dcf")
  write_profile <- function(root) {
    write.dcf(matrix(root, dimnames = list(NULL, "build/root")), profile, width = 10000)
  }
  write_profile(profile_build)
  package_in <- function(build) file.path(build, "library", "ravemanager")

  # `rave launcher`: R loaded ravemanager from <build>/library
  expect_identical(ravemanager:::launcher_build(package_in(library_build), profile), library_build)
  # A library that is not a build's: the installer profile's build/root
  expect_identical(ravemanager:::launcher_build(package_in(not_a_build), profile), profile_build)
  # Neither: no build
  expect_null(ravemanager:::launcher_build(package_in(not_a_build), ""))
  expect_null(ravemanager:::launcher_build(package_in(not_a_build), file.path(tmp, "missing.dcf")))
  write_profile(not_a_build)
  expect_null(ravemanager:::launcher_build(package_in(not_a_build), profile))

  # The record of no build has every field, empty
  record <- ravemanager:::launcher_build_record(NULL)
  expect_identical(names(record), names(ravemanager:::read_build_record(library_build)))
  expect_true(all(record == ""))
})

test_that("launcher_installer_profile() is RAVE_PKG_PROFILE, otherwise the installer's", {
  root <- tempfile("launcher-root-")
  on.exit(unlink(root, recursive = TRUE), add = TRUE)
  dir.create(root)
  profile <- file.path(root, "profiles", "rave.dcf")
  # `rave` sets RAVE_PKG_PROFILE
  expect_identical(ravemanager:::launcher_installer_profile(env = "/x/rave.dcf", root = root), "/x/rave.dcf")
  # Otherwise the installer's <root>/profiles/rave.dcf, when it is there
  expect_identical(ravemanager:::launcher_installer_profile(env = "", root = root), "")
  dir.create(dirname(profile))
  writeLines("build/root: x", profile)
  expect_identical(ravemanager:::launcher_installer_profile(env = "", root = root), profile)
  expect_identical(ravemanager:::launcher_installer_profile(env = "/x/rave.dcf", root = root), "/x/rave.dcf")
  # The root is /Applications/rave unless RAVE_PKG_ROOT (for tests) says
  # otherwise; the real /Applications/rave is never read here
  expect_identical(formals(ravemanager:::launcher_installer_profile)$root,
                   quote(Sys.getenv("RAVE_PKG_ROOT", "/Applications/rave")))
  old <- Sys.getenv(c("RAVE_PKG_PROFILE", "RAVE_PKG_ROOT"), unset = NA)
  on.exit({
    for (name in names(old)) {
      if (is.na(old[[name]])) Sys.unsetenv(name) else do.call(Sys.setenv, as.list(old[name]))
    }
  }, add = TRUE)
  Sys.unsetenv("RAVE_PKG_PROFILE")
  Sys.setenv(RAVE_PKG_ROOT = root)
  expect_identical(ravemanager:::launcher_installer_profile(), profile)
  Sys.setenv(RAVE_PKG_ROOT = file.path(root, "empty"))
  expect_identical(ravemanager:::launcher_installer_profile(), "")
})

test_that("launcher_is_live() wants another process of the same build whose port answers", {
  skip_if_not_macos()
  expect_false(ravemanager:::launcher_is_live(character(), ""))
  # This process
  expect_false(ravemanager:::launcher_is_live(c(Pid = Sys.getpid(), Port = "1", Build = ""), ""))
  # Another build's launcher
  expect_false(ravemanager:::launcher_is_live(c(Pid = "1", Port = "1", Build = "b1"), "b2"))
  # A port that does not answer
  expect_false(ravemanager:::launcher_is_live(c(Pid = "1", Port = "1", Build = "b1"), "b1"))
})

test_that("launcher_is_live() takes a busy launcher: its port takes connections, nothing replies", {
  skip_on_cran()
  skip_if_not_macos()
  port <- free_port()
  # A launcher whose R is busy: it holds its port and never reads it
  pid <- spawn_marked_r(sprintf("srv <- serverSocket(%d); Sys.sleep(120)", port),
                        marker = "rave-pkg-launcher:b1")
  on.exit(kill_process_group(pid), add = TRUE)
  for (i in 1:100) {
    if (!is.null(ravemanager:::port_owner(port))) break
    Sys.sleep(0.1)
  }
  expect_false(ravemanager:::port_answers(port, timeout = 1))
  record <- c(Pid = as.character(pid), Port = as.character(port), Build = "b1")
  started <- Sys.time()
  expect_true(ravemanager:::launcher_is_live(record, "b1"))
  expect_lt(as.numeric(difftime(Sys.time(), started, units = "secs")), 1)
  # Another build's record is never live
  expect_false(ravemanager:::launcher_is_live(c(record[c("Pid", "Port")], Build = "b2"), "b1"))
  # Without a build there is no marker to look for (a launcher started from
  # R): the pid owns the port
  expect_true(ravemanager:::launcher_is_live(c(record[c("Pid", "Port")], Build = ""), ""))
  # A pid that neither has the marker nor owns the port is not the launcher
  expect_false(ravemanager:::launcher_is_live(
    c(Pid = "1", Port = as.character(port), Build = "b1"), "b1"
  ))
  # A refused port: not live
  expect_false(ravemanager:::launcher_is_live(
    c(Pid = as.character(pid), Port = as.character(free_port()), Build = "b1"), "b1"
  ))
})

test_that("record_additions() replaces the record of a name added again", {
  path <- tempfile("additions-")
  on.exit(unlink(path))
  expect_identical(nrow(ravemanager:::read_additions(path)), 0L)
  ravemanager:::record_additions(path, "r-a", "b1", user = "alice")
  ravemanager:::record_additions(path, "r-b", "b1", user = "alice")
  ravemanager:::record_additions(path, "r-a", "b2", user = "bob")
  additions <- ravemanager:::read_additions(path)
  expect_identical(nrow(additions), 2L)
  expect_identical(names(additions), c("Package", "Added", "AddedBy", "Build"))
  expect_identical(additions$Build[additions$Package == "r-a"], "b2")
  expect_identical(additions$AddedBy[additions$Package == "r-a"], "bob")
  expect_identical(additions$Build[additions$Package == "r-b"], "b1")
  ravemanager:::record_additions(path, c("r-c", "r-d"), "b3", user = "bob")
  expect_identical(nrow(ravemanager:::read_additions(path)), 4L)
})

# A library and a Python environment with some packages, for
# missing_additions(): <tmp>/library/<name>/DESCRIPTION, and an environment
# with conda-meta records and pip's dist-info folders
fake_additions_world <- function(tmp) {
  library <- file.path(tmp, "library")
  for (name in c("present", "threeBrain", "limma")) {
    dir.create(file.path(library, name), recursive = TRUE)
    writeLines(c(paste("Package:", name), "Version: 1.0"), file.path(library, name, "DESCRIPTION"))
  }
  # A folder without DESCRIPTION is not an installed package
  dir.create(file.path(library, "broken"))
  environment <- file.path(tmp, "conda", "envs", "rave-rpymat-conda-env")
  meta <- file.path(environment, "conda-meta")
  dir.create(meta, recursive = TRUE)
  # numpy-base is another package than numpy
  file.create(file.path(meta, c("scikit-learn-1.3.0-py311h2.json", "numpy-base-1.26.4-py311h1.json",
                                "history")))
  site <- file.path(environment, "lib", "python3.11", "site-packages")
  dir.create(file.path(site, "some_package-2.0.dist-info"), recursive = TRUE)
  dir.create(file.path(site, "scikit_learn-1.3.0.dist-info"))
  dir.create(file.path(site, "absent"))
  list(library = library, environment = environment)
}

test_that("missing_additions() lists the recorded additions a library or environment lacks", {
  tmp <- tempfile("additions-")
  on.exit(unlink(tmp, recursive = TRUE), add = TRUE)
  world <- fake_additions_world(tmp)
  path <- file.path(tmp, "profiles", "additions.dcf")
  dir.create(dirname(path))
  recorded <- c(
    "r-present", "r-gone", "r-dipterix/threeBrain@main", "r-user/missingpkg#12",
    "r-user/present@feature/other", "r-bioc::limma", "r-foo?x", "r-broken",
    "py-scikit-learn>=1.0", "py-numpy==1.26", "py-Absent", "py-conda-forge::scikit-learn",
    "pip-Some.Package==2.0", "pip-scikit_learn", "pip-absent-pkg[extra]"
  )
  ravemanager:::record_additions(path, recorded, "2026.12.0", user = "alice")

  missing <- ravemanager:::missing_additions(path, world$library, world$environment)
  expect_identical(names(missing), c("Package", "kind", "name"))
  # As recorded, in the file's order
  expect_identical(missing$Package, c(
    "r-gone", "r-user/missingpkg#12", "r-foo?x", "r-broken", "py-numpy==1.26", "py-Absent",
    "pip-absent-pkg[extra]"
  ))
  expect_identical(missing$kind, c("r", "r", "r", "r", "py", "py", "pip"))
  expect_identical(missing$name, c("gone", "missingpkg", "foo", "broken", "numpy", "absent", "absent-pkg"))
  expect_true(attr(missing, "python"))

  # Without Python for RAVE every Python addition is missing; R ones are the same
  none <- ravemanager:::missing_additions(path, world$library, "")
  expect_false(attr(none, "python"))
  expect_identical(none$Package[none$kind == "r"], missing$Package[missing$kind == "r"])
  expect_identical(none$Package[none$kind != "r"], grep("^(py|pip)-", recorded, value = TRUE))
  # An environment folder that is gone counts as none
  gone <- ravemanager:::missing_additions(path, world$library, file.path(tmp, "no-env"))
  expect_false(attr(gone, "python"))
  expect_identical(gone$Package, none$Package)

  # No record, or nothing missing: no rows
  empty <- ravemanager:::missing_additions(file.path(tmp, "none.dcf"), world$library, world$environment)
  expect_identical(nrow(empty), 0L)
  expect_identical(names(empty), c("Package", "kind", "name"))
  ravemanager:::write_lines_atomic(path, c("Package: r-present", "", "Package: pip-some-package"))
  expect_identical(nrow(ravemanager:::missing_additions(path, world$library, world$environment)), 0L)
})

test_that("missing_additions() takes the Python environment from the applied profile by default", {
  expect_identical(formals(ravemanager:::missing_additions)$environment,
                   quote(pkg_python_environment()))
})

test_that("write_updated_record() leaves UPDATED group writable (664), new or replaced, under umask 022", {
  skip_if_not_installed("withr")
  old <- Sys.umask("022")
  asNamespace("withr")$defer(Sys.umask(old))
  build <- tempfile("build-")
  dir.create(build)
  asNamespace("withr")$defer(unlink(build, recursive = TRUE))
  writeLines(c("BuildId: 2026.12.1", "RVersion: 4.6.2"), file.path(build, "BUILD"))
  updated <- file.path(build, "UPDATED")
  mode <- function() format(file.mode(updated))
  ravemanager:::write_updated_record(build, "first", user = "alice")
  expect_identical(mode(), "664")
  # A replaced file, whatever its mode was
  Sys.chmod(updated, "600", use_umask = FALSE)
  ravemanager:::write_updated_record(build, "second", user = "bob")
  expect_identical(mode(), "664")
  expect_identical(unname(ravemanager:::read_state_dcf(updated)[["Change"]]), "second")
  # Other atomic writes keep their mode
  other <- file.path(build, "other.dcf")
  ravemanager:::write_state_dcf(other, c(A = "1"))
  expect_identical(format(file.mode(other)), "644")
})
