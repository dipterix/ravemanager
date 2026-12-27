
test_that("rave_paths() names the logs, jobs, support and profiles folders", {
  paths <- as_macos(ravemanager:::rave_paths(home = "/h"))
  expect_identical(names(paths), c("logs", "jobs", "support", "profiles"))
  expect_identical(paths$logs, "/h/Library/Logs/RAVE")
  expect_identical(paths$jobs, "/h/Library/Logs/RAVE/Jobs")
  expect_identical(paths$support, "/h/Library/Application Support/RAVE")
  expect_identical(paths$profiles, "/h/Library/Application Support/RAVE/profiles")
  # On Windows the profiles are apart from the other files
  # (test-system-helpers.R has every way to name these folders)
  paths <- as_windows(ravemanager:::rave_paths(home = "/h"))
  expect_identical(names(paths), c("logs", "jobs", "support", "profiles"))
  expect_identical(paths$logs, "/h/AppData/Local/RAVE/Logs")
  expect_identical(paths$jobs, "/h/AppData/Local/RAVE/Logs/Jobs")
  expect_identical(paths$support, "/h/AppData/Local/RAVE")
  expect_identical(paths$profiles, "/h/AppData/Roaming/RAVE/profiles")
})

test_that("with_file_lock() gives the value of its expression and lets the lock go", {
  path <- file.path(cli_test_home(), "table.dcf")
  expect_identical(ravemanager:::with_file_lock(path, 3), 3)
  expect_false(dir.exists(paste0(path, ".lock")))
  # The lock goes when the expression fails, too
  expect_error(ravemanager:::with_file_lock(path, stop("boom")), "boom")
  expect_false(dir.exists(paste0(path, ".lock")))
})

test_that("a lock older than 60 s is taken over, a fresh one waits and then stops", {
  path <- file.path(cli_test_home(), "table.dcf")
  lock <- paste0(path, ".lock")
  dir.create(lock, recursive = TRUE)
  Sys.setFileTime(lock, Sys.time() - 120)
  expect_identical(ravemanager:::with_file_lock(path, "taken"), "taken")
  expect_false(dir.exists(lock))

  # Another program's fresh lock: wait, then give up and leave it there
  dir.create(lock)
  started <- Sys.time()
  expect_error(
    ravemanager:::with_file_lock(path, 1, wait = 0.3),
    paste0(path, " is locked by another program; try again in a moment."), fixed = TRUE
  )
  expect_gte(as.numeric(difftime(Sys.time(), started, units = "secs")), 0.3)
  expect_true(dir.exists(lock))
})

test_that("taking a lock this R already holds stops at once instead of waiting", {
  # A change nested in another change of the same file would lose one of them
  path <- file.path(cli_test_home(), "table.dcf")
  started <- Sys.time()
  expect_error(
    ravemanager:::with_file_lock(path, ravemanager:::with_file_lock(path, 1)),
    "already holds the lock", fixed = TRUE
  )
  expect_lt(as.numeric(difftime(Sys.time(), started, units = "secs")), 5)
  expect_false(dir.exists(paste0(path, ".lock")))
  # Another file's lock can be taken inside
  other <- file.path(dirname(path), "other.dcf")
  expect_identical(ravemanager:::with_file_lock(path, ravemanager:::with_file_lock(other, 2)), 2)
})

test_that("state_field() gives a field of a record, and \"\" when it is not there", {
  record <- c(Status = "running", Port = "8000")
  expect_identical(ravemanager:::state_field(record, "Port"), "8000")
  expect_identical(ravemanager:::state_field(record, "Pid"), "")
  expect_identical(ravemanager:::state_field(character(), "Pid"), "")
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
  site <- env_site_packages(environment)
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
  skip_if_no_folder_modes()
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
