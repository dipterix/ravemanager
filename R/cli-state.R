# State files of the `rave` command and RAVE.app: where they live, how they
# are written, and the records that say what happened to a build.
#
# Everything here is internal and uses base R only. The files are DCF, like
# BUILD and the profile, so the bash `rave` command and RAVE.app read them
# alike.

# The folders `rave` uses, as a named list. `home` is the account's home
# folder; a test passes its own. `jobs` is the folder of job folders (one per
# job) under the logs; `profiles` is the account's own profiles, in
# Application Support, out of reach of log pruning.
rave_paths <- function(home = Sys.getenv("HOME")) {
  logs <- file_path(home, "Library", "Logs", "RAVE")
  support <- file_path(home, "Library", "Application Support", "RAVE")
  list(
    logs = logs,
    jobs = file_path(logs, "Jobs"),
    support = support,
    profiles = file_path(support, "profiles")
  )
}

# A time as ISO 8601 with a colon in the offset, for example
# "2026-12-14T15:31:02-05:00"
iso_time <- function(time = Sys.time()) {
  text <- format(time, "%Y-%m-%dT%H:%M:%S%z")
  sub("([+-][0-9]{2})([0-9]{2})$", "\\1:\\2", text)
}

# The instants that ISO 8601 times with an offset name, as POSIXct: what
# iso_time() writes ("2026-12-14T15:31:02-05:00"), an offset without its colon,
# or "Z" for UTC. NA for any other text, a date that does not exist included.
parse_iso_time <- function(text) {
  text <- as.character(text)
  pattern <- "^([0-9]{4}-[0-9]{2}-[0-9]{2})T([0-9]{2}:[0-9]{2}:[0-9]{2})(Z|[+-][0-9]{2}:?[0-9]{2})$"
  ok <- !is.na(text) & grepl(pattern, text)
  seconds <- rep(NA_real_, length(text))
  if (any(ok)) {
    clock <- sub(pattern, "\\1 \\2", text[ok])
    zone <- sub(pattern, "\\3", text[ok])
    # The clock as if in UTC, then the offset taken away
    utc <- as.numeric(as.POSIXct(clock, tz = "UTC", format = "%Y-%m-%d %H:%M:%S"))
    sign <- ifelse(startsWith(zone, "-"), -1, 1)
    digits <- gsub("[^0-9]", "", zone)
    offset <- ifelse(zone == "Z", 0, sign * (
      as.numeric(substr(digits, 1, 2)) * 3600 + as.numeric(substr(digits, 3, 4)) * 60
    ))
    seconds[ok] <- utc - offset
  }
  as.POSIXct(seconds, origin = "1970-01-01", tz = "")
}

# When a build last changed, as a POSIXct: `Updated` of its UPDATED, else the
# start of the day of `Date` in its BUILD (in this R's time zone), else NA.
# `record` is what read_build_record() gives.
build_last_change <- function(record) {
  field <- function(name) {
    value <- if (name %in% names(record)) record[[name]] else ""
    if (length(value) != 1 || is.na(value)) "" else as.character(value)
  }
  updated <- parse_iso_time(field("Updated"))
  if (!is.na(updated)) {
    return(updated)
  }
  date <- field("Date")
  day <- if (grepl("^[0-9]{4}-[0-9]{2}-[0-9]{2}", date)) {
    as.POSIXct(paste(substr(date, 1, 10), "00:00:00"), format = "%Y-%m-%d %H:%M:%S")
  } else {
    NA
  }
  as.POSIXct(as.numeric(day), origin = "1970-01-01", tz = "")
}

# Lines written to `path` through a temporary file in the same folder that is
# then renamed over it, so a reader never sees half a file. Makes the folder.
# `mode` (octal text, for example "664") is set on the file before the rename,
# whatever the umask is; NULL leaves the mode the umask gives.
write_lines_atomic <- function(path, lines, mode = NULL) {
  dir.create(dirname(path), recursive = TRUE, showWarnings = FALSE)
  temp <- file.path(dirname(path), sprintf(".%s.%d.tmp", basename(path), Sys.getpid()))
  on.exit(unlink(temp), add = TRUE)
  writeLines(lines, temp, useBytes = TRUE)
  if (!is.null(mode)) {
    Sys.chmod(temp, mode, use_umask = FALSE)
  }
  if (!file.rename(temp, path)) {
    stop(sprintf("cannot write %s", path), call. = FALSE)
  }
  invisible(path)
}

# One DCF record from a named character vector, written atomically
write_state_dcf <- function(path, fields, mode = NULL) {
  fields <- vapply(fields, function(value) {
    value <- as.character(value)
    if (length(value) != 1 || is.na(value)) "" else value
  }, "")
  write_lines_atomic(path, dcf_lines(fields), mode = mode)
}

# The fields of a one-record DCF file as a named character vector;
# `character()` when the file is missing, empty or unreadable
read_state_dcf <- function(path) {
  if (!file.exists(path) || dir.exists(path)) {
    return(character())
  }
  fields <- tryCatch(read_dcf_record(path), error = function(e) character())
  fields[is.na(fields)] <- ""
  fields
}

# What a build is (BUILD) and what has happened to it since (UPDATED), as a
# named character vector; a field that is not there is ""
read_build_record <- function(build_root) {
  build <- read_state_dcf(file.path(build_root, "BUILD"))
  updated <- read_state_dcf(file.path(build_root, "UPDATED"))
  pick <- function(record, name) {
    if (name %in% names(record)) record[[name]] else ""
  }
  c(
    BuildId = pick(build, "BuildId"),
    RVersion = pick(build, "RVersion"),
    Date = pick(build, "Date"),
    Updated = pick(updated, "Updated"),
    UpdatedBy = pick(updated, "UpdatedBy"),
    Change = pick(updated, "Change")
  )
}

# Rewrites `<build_root>/UPDATED`: BuildId and RVersion come from BUILD, which
# must exist, then who changed the build, when, and how
write_updated_record <- function(build_root, change, user = profile_user(),
                                 time = Sys.time()) {
  build_file <- file.path(build_root, "BUILD")
  if (!file.exists(build_file)) {
    stop(sprintf("%s has no BUILD file", build_root), call. = FALSE)
  }
  record <- read_build_record(build_root)
  # Group writable: every administrator changes it (the postinstall's mode)
  write_state_dcf(file.path(build_root, "UPDATED"), mode = "664", fields = c(
    BuildId = record[["BuildId"]],
    RVersion = record[["RVersion"]],
    Updated = iso_time(time),
    UpdatedBy = user,
    Change = change
  ))
}

# The packages `rave install` added, as a data.frame of Package, Added,
# AddedBy and Build; no rows when the file is missing
read_additions <- function(path) {
  columns <- c("Package", "Added", "AddedBy", "Build")
  empty <- as.data.frame(
    matrix(character(), ncol = length(columns), dimnames = list(NULL, columns)),
    stringsAsFactors = FALSE
  )
  if (!file.exists(path)) {
    return(empty)
  }
  lines <- readLines(path, warn = FALSE)
  records <- tryCatch(
    read.dcf(textConnection(lines[!startsWith(lines, "#")])),
    error = function(e) NULL
  )
  if (is.null(records) || !nrow(records)) {
    return(empty)
  }
  out <- empty[seq_len(nrow(records)), , drop = FALSE]
  for (column in columns) {
    value <- if (column %in% colnames(records)) records[, column] else ""
    value[is.na(value)] <- ""
    out[[column]] <- unname(value)
  }
  rownames(out) <- NULL
  out
}

# The packages `rave install` added (the records in `path`, read_additions())
# that are missing now, as a data.frame of Package (as recorded), kind ("r",
# "py" or "pip") and name (the name looked for), in the file's order. The
# `rave package missing` lists them, so they can be installed again after a
# new build replaced the library and the Python environment.
# - r-<ref>: the part of the reference before any `@`, `#` or `?`, then after
#   its last `/`, then after a `<type>::` prefix such as `bioc::`; missing
#   when <library>/<name>/DESCRIPTION is not there.
# - py-<spec> (conda): the spec before any of `=<>!~[ `, after a
#   `<channel>::` prefix, in lower case; missing when
#   <environment>/conda-meta has no <name>-<version>-<build>.json.
# - pip-<spec>: the same name; missing when no
#   <environment>/lib/python*/site-packages/<name>-*.dist-info is there, the
#   names compared in lower case with each run of `-`, `_` and `.` made `_`.
# Without the environment ("" or a folder that is gone) every Python package
# is missing. The attribute `python` says whether the environment is there.
missing_additions <- function(path, library, environment = pkg_python_environment()) {
  python <- length(environment) == 1 && !is.na(environment) && nzchar(environment) &&
    dir.exists(environment)
  additions <- read_additions(path)$Package
  kind <- ifelse(startsWith(additions, "r-"), "r",
                 ifelse(startsWith(additions, "py-"), "py",
                        ifelse(startsWith(additions, "pip-"), "pip", "")))
  additions <- additions[nzchar(kind)]
  kind <- kind[nzchar(kind)]
  spec <- sub("^(r|py|pip)-", "", additions)

  name <- character(length(spec))
  is_r <- kind == "r"
  ref <- sub("[@#?].*$", "", spec[is_r])
  name[is_r] <- sub("^[A-Za-z]+::", "", sub("^.*/", "", ref))
  name[!is_r] <- sub("[=<>!~[ ].*$", "", sub("^[^=<>!~[ ]*::", "", spec[!is_r]))
  name[kind == "py"] <- tolower(name[kind == "py"])

  missing <- rep(TRUE, length(name))
  missing[is_r] <- !nzchar(name[is_r]) |
    !file.exists(file.path(library, name[is_r], "DESCRIPTION"))
  if (python) {
    conda <- list.files(file.path(environment, "conda-meta"), pattern = "[.]json$")
    for (i in which(kind == "py" & nzchar(name))) {
      prefix <- paste0(name[[i]], "-")
      rest <- substring(conda[startsWith(conda, prefix)], nchar(prefix) + 1L)
      missing[[i]] <- !any(grepl("^[^-]+-[^-]+[.]json$", rest))
    }
    normal <- function(x) gsub("[-_.]+", "_", tolower(x))
    dist_info <- basename(Sys.glob(file.path(environment, "lib", "python*", "site-packages", "*.dist-info")))
    pip_names <- normal(sub("-.*$", "", sub("[.]dist-info$", "", dist_info)))
    is_pip <- kind == "pip"
    missing[is_pip] <- !nzchar(name[is_pip]) | !(normal(name[is_pip]) %in% pip_names)
  }

  out <- data.frame(
    Package = additions[missing], kind = kind[missing], name = name[missing],
    stringsAsFactors = FALSE
  )
  rownames(out) <- NULL
  attr(out, "python") <- python
  out
}

# Adds one record per package name to `path`; a name that is already there has
# its record replaced
record_additions <- function(path, names, build_id, user = profile_user(),
                             time = Sys.time()) {
  names <- unique(as.character(names))
  kept <- read_additions(path)
  kept <- kept[!(kept$Package %in% names), , drop = FALSE]
  added <- data.frame(
    Package = names, Added = iso_time(time), AddedBy = user, Build = build_id,
    stringsAsFactors = FALSE
  )
  all <- rbind(kept, added)
  lines <- character()
  for (i in seq_len(nrow(all))) {
    if (length(lines)) {
      lines <- c(lines, "")
    }
    lines <- c(lines, dcf_lines(unlist(all[i, ], use.names = TRUE)))
  }
  write_lines_atomic(path, lines)
}

# A field of a record read_state_dcf() gave, "" when it is not there
state_field <- function(values, name) {
  if (name %in% names(values)) values[[name]] else ""
}

# The locks this R holds now, by lock folder
file_locks_held <- new.env(parent = emptyenv())

# Evaluates `expr` while holding the lock of the file at `path`: the folder
# `<path>.lock`. Waits for another program's lock in steps of 0.05 s, and
# stops after `wait` seconds with "<path> is locked by another program". A
# lock older than 60 s belongs to a program that ended while holding it, and
# is taken over. Taking a lock this R holds already stops at once: a change
# nested in another change of the same file would lose one of them.
with_file_lock <- function(path, expr, wait = 10) {
  lock <- paste0(path, ".lock")
  if (isTRUE(file_locks_held[[lock]])) {
    stop(sprintf(
      "This program already holds the lock of %s: a change of a table cannot be made inside another change of it.",
      path
    ), call. = FALSE)
  }
  dir.create(dirname(path), recursive = TRUE, showWarnings = FALSE)
  deadline <- Sys.time() + wait
  repeat {
    if (dir.create(lock, showWarnings = FALSE)) {
      break
    }
    age <- as.numeric(difftime(Sys.time(), file.mtime(lock), units = "secs"))
    if (!is.na(age) && age > 60) {
      unlink(lock, recursive = TRUE)
      if (dir.create(lock, showWarnings = FALSE)) {
        break
      }
    }
    if (Sys.time() >= deadline) {
      stop(sprintf("%s is locked by another program; try again in a moment.", path), call. = FALSE)
    }
    Sys.sleep(0.05)
  }
  file_locks_held[[lock]] <- TRUE
  on.exit({
    rm(list = lock, envir = file_locks_held)
    unlink(lock, recursive = TRUE)
  }, add = TRUE)
  expr
}
