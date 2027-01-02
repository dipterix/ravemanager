# Build helpers that the RAVE installers for macOS (installer/macos), for
# Windows (installer/windows) and for Ubuntu (installer/linux, the .deb) share.
#
# This is a plain script of functions that the build steps source(), on macOS
# through installer/macos/R/helpers.R, which adds macOS's own. It is not part
# of the ravemanager package. Base R only (utils and tools), apart from the
# packages a step has in its library (pak, jsonlite); it never calls
# ravemanager.
#
# Where a system needs a way of its own, the helper checks for it
# (build_on_windows(), build_on_linux(), build_on_macos()); the steps never
# ask which system they run on.

build_on_windows <- function() {
  .Platform$OS.type == "windows"
}

# NOTE: OS-specific
# Whether this is Linux, which .Platform$OS.type does not tell from macOS
build_on_linux <- function() {
  identical(Sys.info()[["sysname"]], "Linux")
}

# NOTE: OS-specific
# Whether this is macOS: neither Windows nor Linux
build_on_macos <- function() {
  !build_on_windows() && !build_on_linux()
}

# NOTE: OS-specific
# The program that runs the steps, for messages
build_script <- function() {
  if (build_on_windows()) {
    "installer/windows/build.py"
  } else if (build_on_linux()) {
    "installer/linux/build.py"
  } else {
    "installer/macos/build.sh"
  }
}

# ---- The files that say what a build is -------------------------------------

# Write one DCF record (or several rows) so that read.dcf() returns the values
# unchanged: width is large and every field is in keep.white (spaces survive).
.write_dcf <- function(x, path) {
  x <- as.matrix(x)
  storage.mode(x) <- "character"
  # Binary, so that lines end with LF on Windows too
  con <- file(path, "wb")
  on.exit(close(con))
  write.dcf(x, file = con, width = 10000, keep.white = colnames(x))
  invisible(path)
}

# NOTE: OS-specific
# The fields of BUILD, in order. The framework folder of R and the oldest macOS
# are for macOS only; Linux has no Miniforge (its Python is
# python-build-standalone).
.build_fields <- c("BuildId", "Date", "RVersion", "RMinor", if (build_on_macos()) "FrameworkDir",
                   "Arch", if (build_on_macos()) "MinMacOS", "RavemanagerCommit",
                   "PipelinesCommit", "GistsCommit", "PandocVersion", "PythonVersion",
                   if (!build_on_linux()) "MiniforgeVersion", "NodeVersion", "Templates")

# Write the BUILD file: one DCF record with exactly the BUILD fields.
# `fields` is a named list or character vector.
write_build <- function(path, fields) {
  nms <- names(fields)
  if (is.null(nms)) stop("`fields` must be named.", call. = FALSE)
  missing <- setdiff(.build_fields, nms)
  unknown <- setdiff(nms, .build_fields)
  if (length(missing) || length(unknown)) {
    stop(sprintf("BUILD fields problem. Missing: %s. Unknown: %s.",
                 if (length(missing)) paste(missing, collapse = ", ") else "none",
                 if (length(unknown)) paste(unknown, collapse = ", ") else "none"),
         call. = FALSE)
  }
  vals <- vapply(.build_fields, function(n) {
    paste(as.character(unlist(fields[[n]])), collapse = ",")
  }, character(1))
  .write_dcf(matrix(vals, nrow = 1L, dimnames = list(NULL, .build_fields)), path)
}

.lock_fields <- c("Package", "Version", "Repository", "SHA256")

# Write the LOCK file: one DCF record per package (Package, Version,
# Repository, SHA256). `lock` is a data frame with those columns.
write_lock <- function(path, lock) {
  lock <- as.data.frame(lock, stringsAsFactors = FALSE)
  missing <- setdiff(.lock_fields, names(lock))
  if (length(missing)) {
    stop(sprintf("LOCK is missing columns: %s.", paste(missing, collapse = ", ")),
         call. = FALSE)
  }
  .write_dcf(as.matrix(lock[, .lock_fields, drop = FALSE]), path)
}

# Write the pkg's profile template (the sixteen fields of the design's
# rave.dcf, in order). `{user_md5}` and `{user}` stay literal tokens in the
# file, and so does the `~` of paths/comments: each account keeps its
# comments in a folder of its own, where launcher 2 looks for them
# (ravemanager's profile_comment_dir() expands it). paths/r_user_data,
# paths/r_user_config and paths/r_user_cache name the folders R keeps its
# packages' files in (R_USER_DATA_DIR, R_USER_CONFIG_DIR and
# R_USER_CACHE_DIR): the pipelines and modules in the folder every account
# shares, and each account's settings and snippets in a folder of its own,
# all under UserPreferences/shared, the part of the root every account can
# write to (use_profile() makes an account's folders at its first start).
# paths/conda, paths/bin and conda/env_prefix name the optional Python
# and Node.js items; their folders may be missing. threeBrain/template_subject
# is the template brain RAVE uses by default, one of pins.dcf's Templates.
# There is no threeBrain/ensure_templates: templates the build lacks (such as
# fsaverage and N27) are not looked for, since getting them needs the
# internet.
#
# `root` holds the programs. On Windows the files RAVE writes have a root of
# their own, `files`, and paths/bin names several folders, separated by ";".
# `conda_env`, when given, adds paths/conda_env after paths/conda: the folder
# of RAVE's Python environment itself, which sets rpymat's variables although
# there is no conda program (Linux, where the environment is
# python-build-standalone). `pandoc` is the folder of the pandoc program
# (/usr/bin on Linux, which uses Ubuntu's pandoc).
write_installer_profile <- function(path, root = "/Applications/rave",
                                    runtime_root = "/tmp/tmp-rave-cache-{user_md5}", files = root,
                                    comments = "~/Library/Application Support/RAVE/comments",
                                    bin = paste0(root, "/bin"), conda_env = NULL,
                                    pandoc = paste0(root, "/ExternBin/pandoc")) {
  vals <- c(
    "paths/share_root" = files,
    "paths/library" = paste0(root, "/current/library"),
    "paths/r_user_data" = paste0(files, "/UserPreferences/shared/data"),
    "paths/r_user_config" = paste0(files, "/UserPreferences/shared/users/{user}/config"),
    "paths/r_user_cache" = paste0(files, "/UserPreferences/shared/users/{user}/cache"),
    "paths/data" = paste0(files, "/data/data_dir"),
    "paths/raw" = paste0(files, "/data/raw_dir"),
    "paths/bids" = paste0(files, "/data/bids_dir"),
    "paths/runtime_root" = runtime_root,
    "paths/comments" = comments,
    "paths/pandoc" = pandoc,
    "paths/conda" = paste0(root, "/ExternBin/conda"),
    "paths/conda_env" = conda_env,
    "paths/bin" = paste(bin, collapse = ";"),
    "conda/env_prefix" = "rave",
    "threeBrain/template_subject" = "cvs_avg35_inMNI152",
    "build/root" = paste0(root, "/current")
  )
  .write_dcf(matrix(vals, nrow = 1L, dimnames = list(NULL, names(vals))), path)
}

# ---- The build --------------------------------------------------------------
#
# build.sh (macOS) and build.py (Windows, Linux) run every step in a clean
# environment and pass the build's facts as RAVE_BUILD_* variables
# (build_context() reads them). Stages pass facts to later stages through
# $BUILD/state/<stage>.dcf.

.build_dead_proxy <- "http://127.0.0.1:9"

.build_proxy_vars <- c("http_proxy", "https_proxy", "HTTP_PROXY", "HTTPS_PROXY",
                       "ALL_PROXY", "all_proxy")

# One line in the step's log, right away
build_say <- function(...) {
  cat(paste0(..., collapse = ""), "\n", sep = "")
  flush(stdout())
  invisible()
}

# NOTE: OS-specific
# The build's facts and the folders of $BUILD. macOS has no roots r, python and
# bin; Windows has no caddy, app and buildtools. Linux makes its roots at their
# final paths instead (.build_linux_layout()).
build_context <- function() {
  get <- function(name, required = TRUE) {
    value <- Sys.getenv(name, unset = "")
    if (required && !nzchar(value)) {
      stop(sprintf("%s is not set: run this step through %s.", name, build_script()),
           call. = FALSE)
    }
    value
  }
  dir <- get("RAVE_BUILD_DIR")
  roots <- file.path(dir, "roots")
  ctx <- list(
    dir = dir,
    id = get("RAVE_BUILD_ID"),
    r_version = get("RAVE_BUILD_R_VERSION"),
    r_minor = get("RAVE_BUILD_R_MINOR"),
    installer = get("RAVE_BUILD_INSTALLER"),
    pins = get("RAVE_BUILD_PINS"),
    checkout = get("RAVE_BUILD_CHECKOUT"),
    rscript = get("RAVE_BUILD_RSCRIPT"),
    sign = identical(get("RAVE_BUILD_SIGN", FALSE), "true"),
    notarize = identical(get("RAVE_BUILD_NOTARIZE", FALSE), "true"),
    logs = file.path(dir, "logs"),
    state = file.path(dir, "state"),
    cran = file.path(dir, "cran"),
    downloads = file.path(dir, "downloads"),
    cache = file.path(dir, "cache"),
    tools_lib = file.path(dir, "tools-lib"),
    roots = list(
      build = file.path(roots, "build"),
      shared = file.path(roots, "shared"),
      pandoc = file.path(roots, "pandoc"),
      conda = file.path(roots, "conda"),
      nodejs = file.path(roots, "nodejs"),
      caddy = file.path(roots, "caddy"),
      app = file.path(roots, "app"),
      buildtools = file.path(roots, "buildtools"),
      r = file.path(roots, "r"),
      python = file.path(roots, "python"),
      bin = file.path(roots, "bin")
    ),
    library = file.path(roots, "build", "library"),
    smoke = file.path(dir, "smoke"),
    out = file.path(dir, "out"),
    home = file.path(dir, "home"),
    tmp = file.path(dir, "tmp")
  )
  if (build_on_linux()) {
    ctx <- .build_linux_layout(ctx, get("RAVE_BUILD_ROOT"))
  }
  ctx
}

# NOTE: OS-specific
# build_context() on Linux, where the .deb ships the files from where the build
# makes them: each root at its final path under `root` (/opt/rave), in the
# layout of /Applications/rave on macOS. The build is r<x.y>, the shared data
# UserPreferences/shared/data, and conda (RAVE's Python) and the link to R (r)
# are in ExternBin. pandoc and Node.js are Ubuntu's programs in /usr/bin, so
# their roots, like caddy's and app's, keep their unused defaults. Adds `root`
# and `site_library`, the folder of the ravemanager copy that R started without
# `rave` finds. installer/linux/helpers.py, final_folders(), gives the Python
# steps the same.
.build_linux_layout <- function(ctx, root) {
  extern <- file.path(root, "ExternBin")
  ctx$root <- root
  ctx$roots$build <- file.path(root, paste0("r", ctx$r_minor))
  ctx$roots$shared <- file.path(root, "UserPreferences", "shared", "data")
  ctx$roots$conda <- file.path(extern, "conda")
  ctx$roots$r <- file.path(extern, "R")
  ctx$roots$bin <- file.path(root, "bin")
  ctx$library <- file.path(ctx$roots$build, "library")
  ctx$site_library <- file.path(root, "site-library")
  ctx
}

# NOTE: OS-specific
# Which stage records each fact in $BUILD/state. On Linux, stage r records the
# versions of Ubuntu's pandoc and nodejs, which RAVE uses there.
.build_fact_stages <- c(
  RVersion = "r", RMinor = "r", RavemanagerCommit = "library",
  PipelinesCommit = "assets", GistsCommit = "assets", Templates = "assets",
  if (build_on_linux()) c(PandocVersion = "r", NodeVersion = "r") else c(PandocVersion = "pandoc", NodeVersion = "nodejs"),
  if (build_on_windows()) {
    c(PythonVersion = "conda", MiniforgeVersion = "conda", SmallPythonVersion = "python")
  } else if (build_on_linux()) {
    c(Arch = "r", RPackage = "r", UbuntuVersion = "r", UbuntuCodename = "r", PythonVersion = "python",
      PythonLeftOut = "python")
  } else {
    c(FrameworkDir = "r", MinMacOS = "r", RPkg = "r", RPkgSHA256 = "r", RPkgSigner = "r",
      PythonVersion = "python", MiniforgeVersion = "python", CaddyVersion = "caddy",
      BuildtoolsRepo = "buildtools", BuildtoolsLibraries = "buildtools",
      Gfortran = "buildtools", GfortranFile = "buildtools", GfortranSigner = "buildtools")
  }
)

# Write $BUILD/state/<stage>.dcf: one record, replacing the stage's earlier
# facts. Vector values are joined with ",".
build_state_write <- function(build_dir, stage, fields) {
  if (is.null(names(fields)) || any(!nzchar(names(fields)))) {
    stop("`fields` must be named.", call. = FALSE)
  }
  values <- vapply(fields, function(v) paste(as.character(unlist(v)), collapse = ","), "")
  dir <- file.path(build_dir, "state")
  dir.create(dir, recursive = TRUE, showWarnings = FALSE)
  path <- file.path(dir, paste0(stage, ".dcf"))
  part <- paste0(path, ".part")
  .write_dcf(matrix(values, nrow = 1L, dimnames = list(NULL, names(fields))), part)
  if (!file.rename(part, path)) {
    stop(sprintf("Cannot write %s", path), call. = FALSE)
  }
  invisible(path)
}

# Every fact in $BUILD/state, as a named character vector
build_state_read <- function(build_dir) {
  files <- list.files(file.path(build_dir, "state"), pattern = "[.]dcf$", full.names = TRUE)
  out <- character()
  for (f in sort(files, method = "radix")) {
    x <- read.dcf(f)
    if (nrow(x) != 1L) {
      stop(sprintf("%s must hold one record.", f), call. = FALSE)
    }
    values <- x[1, ]
    values <- values[!is.na(values)]
    out[names(values)] <- unname(values)
  }
  out
}

# The facts a step needs; an error names the stage to run for each one missing
build_state_need <- function(state, fields) {
  missing <- setdiff(fields, names(state))
  if (length(missing)) {
    stages <- unname(.build_fact_stages[missing])
    stages[is.na(stages)] <- "(unknown)"
    stop(paste(sprintf("The build has no %s yet: run stage %s first.", missing, stages),
               collapse = "\n"), call. = FALSE)
  }
  state[fields]
}

# Seconds since 1970, as text: when stages sign and check ran
build_now <- function() {
  format(floor(as.numeric(Sys.time())), scientific = FALSE, trim = TRUE)
}

# NOTE: OS-specific
# The installer's pins.dcf: one record; Templates and (macOS)
# BuildtoolsLibraries are split on commas
read_pins <- function(path) {
  x <- read.dcf(path)
  if (nrow(x) != 1L) {
    stop(sprintf("%s must hold one record.", path), call. = FALSE)
  }
  need <- c("PandocVersion", "PipelinesRepo", "GistsRepo", "Templates",
            if (build_on_macos()) c("BuildtoolsLibraries", "GfortranPkg"))
  missing <- setdiff(need, colnames(x))
  if (length(missing)) {
    stop(sprintf("%s lacks %s.", path, paste(missing, collapse = ", ")), call. = FALSE)
  }
  pins <- as.list(x[1, ])
  for (name in intersect(c("Templates", "BuildtoolsLibraries"), names(pins))) {
    items <- trimws(strsplit(pins[[name]], ",", fixed = TRUE)[[1]])
    pins[[name]] <- items[nzchar(items)]
  }
  pins
}

# "4.6.2" -> "4.6"
r_minor_of <- function(version) {
  if (!grepl("^[0-9]+[.][0-9]+([.][0-9]+)?$", version)) {
    stop(sprintf("Not an R version: %s", version), call. = FALSE)
  }
  sub("^([0-9]+[.][0-9]+).*$", "\\1", version)
}

# ---- Programs, files and downloads ------------------------------------------

# NOTE: OS-specific
# A program of the system that the steps run. macOS and Linux: its own, by its
# full path (Linux: the Ubuntu packages of installer/linux/steps/
# ubuntu-packages.txt). Windows: its own curl and tar (Windows 10 and later
# have them), and the git on PATH.
build_program <- function(name) {
  path <- if (!build_on_windows()) {
    file.path("/usr/bin", name)
  } else if (name %in% c("curl", "tar")) {
    file.path(Sys.getenv("SystemRoot", "C:/Windows"), "System32", paste0(name, ".exe"))
  } else {
    unname(Sys.which(name))
  }
  if (!nzchar(path) || !file.exists(path)) {
    stop(sprintf("The build needs %s, and this computer has none%s.", name,
                 if (nzchar(path)) paste(" at", path) else " on PATH"), call. = FALSE)
  }
  path
}

# system2() with the environment variables `env` (name = value) added. On
# Windows system2()'s own `env` works for R and make only, so there this R has
# the variables for as long as the program runs.
build_system2 <- function(command, args = character(), env = character(), ...) {
  if (!build_on_windows()) {
    vars <- if (length(env)) paste0(names(env), "=", shQuote(env)) else character()
    return(system2(command, args, env = vars, ...))
  }
  if (length(env)) {
    old <- Sys.getenv(names(env), unset = NA, names = TRUE)
    on.exit({
      Sys.unsetenv(names(old)[is.na(old)])
      if (!all(is.na(old))) {
        do.call(Sys.setenv, as.list(old[!is.na(old)]))
      }
    })
    do.call(Sys.setenv, as.list(env))
  }
  system2(command, args, ...)
}

# chmod (macOS), recursively by default
.chmod <- function(mode, paths, recursive = TRUE) {
  if (!length(paths)) {
    return(invisible(TRUE))
  }
  status <- system2("/bin/chmod", c(if (recursive) "-R", mode, shQuote(paths)),
                    stdout = FALSE, stderr = FALSE)
  if (!identical(as.integer(status), 0L)) {
    stop(sprintf("chmod %s failed on %s", mode, paste(paths, collapse = ", ")), call. = FALSE)
  }
  invisible(TRUE)
}

# Removes a folder, read-only parts included. On Windows a virus scanner may
# still read a file that was just written, so it tries for a few seconds there.
remove_tree <- function(path) {
  if (build_on_windows()) {
    for (wait in c(0, 0.5, 1, 2, 4)) {
      Sys.sleep(wait)
      unlink(path, recursive = TRUE, force = TRUE)
      if (!file.exists(path)) break
    }
  } else {
    if (dir.exists(path)) {
      .chmod("u+w", path)
    }
    unlink(path, recursive = TRUE)
  }
  if (file.exists(path)) {
    stop(sprintf("Cannot remove %s", path), call. = FALSE)
  }
  invisible(path)
}

# NOTE: OS-specific
# A line "<SHA-256>  <path>" for each file, as macOS's shasum prints it. On
# Windows and Linux R itself works them out (tools::sha256sum() came with R
# 4.5, which the Mac that builds need not have; Ubuntu has shasum only with its
# package perl).
.sha256_lines <- function(paths) {
  if (build_on_windows() || build_on_linux()) {
    sums <- tools::sha256sum(paths)
    if (anyNA(sums)) {
      stop(sprintf("Cannot read %s", paste(paths[is.na(sums)], collapse = ", ")), call. = FALSE)
    }
    return(sprintf("%s  %s", unname(sums), paths))
  }
  lines <- character()
  for (part in split(paths, ceiling(seq_along(paths) / 200))) {
    out <- suppressWarnings(system2("/usr/bin/shasum", c("-a", "256", "--", shQuote(part)),
                                    stdout = TRUE, stderr = FALSE))
    if (!is.null(attr(out, "status")) || length(out) != length(part)) {
      stop(sprintf("shasum failed on %s", paste(part, collapse = ", ")), call. = FALSE)
    }
    lines <- c(lines, out)
  }
  lines
}

# SHA-256 of each file
file_sha256 <- function(paths) {
  substr(sub("^\\\\", "", .sha256_lines(paths)), 1L, 64L)
}

# A package folder's tree hash: the SHA-256 of the text made of one line
# "<sha256 of file>  <path relative to the folder>" per file (.sha256_lines()),
# sorted by path in byte order, each line ending with a
# newline. Files are regular files at any depth, hidden ones included; links
# are not followed. installer/macos/README.md gives an equivalent one-liner.
package_tree_sha256 <- function(dir) {
  dir <- normalizePath(dir, mustWork = TRUE)
  files <- list.files(dir, recursive = TRUE, all.files = TRUE, no.. = TRUE)
  full <- file.path(dir, files)
  files <- files[!nzchar(Sys.readlink(full)) & !dir.exists(full)]
  files <- sort(files, method = "radix")
  old <- setwd(dir)
  on.exit(setwd(old), add = TRUE)
  lines <- .sha256_lines(files)
  text <- tempfile("tree-hash-")
  on.exit(unlink(text), add = TRUE)
  writeBin(charToRaw(paste0(paste(lines, collapse = "\n"), "\n")), text)
  file_sha256(text)
}

# Downloads an https URL with curl into `dest` (through `dest`.part, so a
# file at `dest` is always whole; one already there is used again), and logs
# its SHA-256. Returns the SHA-256.
download_https <- function(url, dest) {
  if (!startsWith(url, "https://")) {
    stop(sprintf("Only https downloads: %s", url), call. = FALSE)
  }
  dir.create(dirname(dest), recursive = TRUE, showWarnings = FALSE)
  if (file.exists(dest)) {
    build_say("Using the earlier download ", dest)
  } else {
    part <- paste0(dest, ".part")
    unlink(part)
    status <- system2(build_program("curl"), c(
      "--fail", "--location", "--retry", "3", "--proto", "=https", "--proto-redir", "=https",
      "--silent", "--show-error", "--output", shQuote(part), shQuote(url)
    ))
    if (!identical(as.integer(status), 0L) || !file.exists(part)) {
      unlink(part)
      stop(sprintf("Download failed (curl exit status %s): %s", status, url), call. = FALSE)
    }
    file.rename(part, dest)
  }
  sha <- file_sha256(dest)
  build_say("SHA-256 ", sha, "  ", basename(dest), "  from ", url)
  invisible(sha)
}

# From here on, this R process (and what it starts) reaches nothing: every
# proxy variable points at a closed port
build_go_offline <- function() {
  vars <- as.list(stats::setNames(rep(.build_dead_proxy, length(.build_proxy_vars)),
                                  .build_proxy_vars))
  do.call(Sys.setenv, vars)
  invisible()
}

# A file:// URL for a local file, for utils::download.file()'s default method,
# which takes the path as it is (it does not decode %20). On Windows a third
# slash comes before the drive letter: file:///C:/...
file_url <- function(path) {
  path <- normalizePath(path, winslash = "/", mustWork = TRUE)
  paste0(if (startsWith(path, "/")) "file://" else "file:///", path)
}

# Unpacks a .tar.gz into the folder `dir` (macOS and Windows both have bsdtar)
unpack_tar <- function(archive, dir) {
  status <- system2(build_program("tar"), c("-xzf", shQuote(archive), "-C", shQuote(dir)))
  if (!identical(as.integer(status), 0L)) {
    stop("Cannot unpack ", archive, call. = FALSE)
  }
  invisible(dir)
}

# What a folder takes, for the log: "295 MiB"
folder_size <- function(dir) {
  bytes <- if (build_on_windows()) {
    files <- list.files(dir, recursive = TRUE, all.files = TRUE, full.names = TRUE)
    sum(file.size(files), na.rm = TRUE)
  } else {
    kb <- suppressWarnings(system2("/usr/bin/du", c("-sk", shQuote(dir)), stdout = TRUE))
    as.numeric(sub("\\s.*$", "", kb[1L])) * 1024
  }
  sprintf("%.0f MiB", bytes / 1024^2)
}

# Every path under `root`, links not followed, except the inside of the
# folders in `skip` (the folders themselves stay) and Finder's .DS_Store
# files. A named character vector: the names are paths relative to the root
# ("." is the root itself); a value holds the path's mode and link target,
# plus size and modification time for a file. A folder's own size and time
# are left out: they change with its contents.
tree_snapshot <- function(root, skip = character()) {
  paths <- if (build_on_windows()) {
    c(root, list.files(root, recursive = TRUE, all.files = TRUE, full.names = TRUE,
                       include.dirs = TRUE, no.. = TRUE))
  } else {
    suppressWarnings(system2("/usr/bin/find", c("-P", shQuote(root)), stdout = TRUE, stderr = FALSE))
  }
  keep <- basename(paths) != ".DS_Store"
  for (open in paste0(skip[nzchar(skip)], "/")) {
    keep <- keep & !startsWith(paths, open)
  }
  paths <- paths[keep]
  info <- file.info(paths, extra_cols = FALSE)
  mode <- sprintf("%o", as.integer(info$mode))
  link <- Sys.readlink(paths)
  value <- ifelse(
    info$isdir %in% TRUE,
    sprintf("folder %s %s", mode, link),
    sprintf("file %s %.0f %.6f %s", mode, info$size, as.numeric(info$mtime), link)
  )
  stats::setNames(value, ifelse(paths == root, ".", substring(paths, nchar(root) + 2L)))
}

# The paths that differ between two smoke_snapshot() results, one line each:
# "added: <path>", "changed: <path>" or "removed: <path>", sorted
snapshot_changes <- function(before, after) {
  both <- intersect(names(before), names(after))
  changes <- c(
    sprintf("added: %s", setdiff(names(after), names(before))),
    sprintf("changed: %s", both[before[both] != after[both]]),
    sprintf("removed: %s", setdiff(names(before), names(after)))
  )
  sort(changes, method = "radix")
}

# What `action()` changed under `root` (snapshot_changes() of tree_snapshot()
# before and after it), outside the folders in `skip`. An error in action()
# stops here.
changes_made_by <- function(root, action, skip = character()) {
  before <- tree_snapshot(root, skip)
  action()
  snapshot_changes(before, tree_snapshot(root, skip))
}

# ---- The library ------------------------------------------------------------

# NOTE: OS-specific
# Stops unless the R that runs the steps is the one the packages are for.
# macOS: the one CRAN's pkg installs, since the packages link
# R.framework/Versions/<FrameworkDir> (check_installed_r()). Linux: CRAN's R of
# the version that stage r recorded, in the folder that the link
# <root>/ExternBin/R names (/usr/lib/R). Windows: any R of the build's version
# for x64, since packages do not name the R they are for.
check_building_r <- function(ctx) {
  state <- build_state_read(ctx$dir)
  if (build_on_macos()) {
    facts <- build_state_need(state, "FrameworkDir")
    return(check_installed_r(facts[["FrameworkDir"]]))
  }
  if (build_on_linux()) {
    version <- build_state_need(state, "RVersion")[["RVersion"]]
    home <- normalizePath(R.home(), mustWork = FALSE)
    linked <- normalizePath(ctx$roots$r, mustWork = FALSE)
    if (getRversion() != version || !identical(home, linked)) {
      stop(sprintf("The build is for R %s in %s (stage r), but R %s in %s runs this step.", version, linked,
                   getRversion(), home), call. = FALSE)
    }
    return(invisible(TRUE))
  }
  version <- build_state_need(state, "RVersion")[["RVersion"]]
  if (getRversion() != version || !identical(R.version$arch, "x86_64")) {
    stop(sprintf("The build is for R %s (x86_64), but R %s (%s) in %s runs this step.", version,
                 getRversion(), R.version$arch, R.home()), call. = FALSE)
  }
  invisible(TRUE)
}

# The program for R CMD of the R that runs this
r_program <- function() {
  file.path(R.home("bin"), if (build_on_windows()) "R.exe" else "R")
}

# Installs `pkgs` and what they need into `lib` with pak, as
# ravemanager::install() does: the packages named get their newest versions,
# others are upgraded only when a package needs a newer one. On Windows only
# packages ready made for Windows ("*" is what an installed package without
# compiled code has for a platform); a package that is there as source only
# comes from source. On Linux, as in ravemanager's pak_install(), pak also
# plans the LinkingTo packages, which it needs when Posit Package Manager
# sends a source package in place of a ready-made one, and never runs sudo to
# install Ubuntu packages (pkg.sysreqs = FALSE); it installs with 4 parallel
# jobs (pak takes their number from the option Ncpus, else it uses every
# processor). All three for the time of this call.
install_into_library <- function(pkgs, lib, pak = asNamespace("pak")) {
  install <- function(pkgs) {
    if (length(pkgs)) {
      pak$pkg_install(pkgs, lib = lib, upgrade = FALSE, ask = FALSE, dependencies = NA)
    }
  }
  # NOTE: OS-specific
  if (build_on_linux()) {
    linux_options <- options(pkg.include_linkingto = TRUE, pkg.sysreqs = FALSE, Ncpus = 4L)
    on.exit(options(linux_options), add = TRUE)
  }
  if (!build_on_windows()) {
    return(install(pkgs))
  }
  old <- options(pkg.platforms = c(R.version$platform, "*"))
  on.exit(options(old), add = TRUE)
  ready_made <- pkgs %in% pak$meta_list(pkg = pkgs)$package
  install(pkgs[ready_made])
  options(old)
  install(pkgs[!ready_made])
}

# NOTE: OS-specific
# The CRAN repository that stage library installs from. macOS and Windows:
# CRAN's binaries at cloud.r-project.org. Linux: the ready-made packages of
# Posit Package Manager for this Ubuntu release (its codename from
# /etc/os-release, `os_release` in tests), the address that ravemanager's
# get_mirror() gives.
build_cran_mirror <- function(os_release = "/etc/os-release") {
  if (!build_on_linux()) {
    return("https://cloud.r-project.org")
  }
  lines <- if (file.exists(os_release)) readLines(os_release, warn = FALSE) else character()
  found <- grep("^VERSION_CODENAME=", trimws(lines), value = TRUE)
  codename <- gsub("^VERSION_CODENAME=|[\"']", "", found)
  if (length(codename) != 1L || !nzchar(codename)) {
    stop(sprintf("%s names no VERSION_CODENAME, which the address of Posit Package Manager needs.", os_release),
         call. = FALSE)
  }
  sprintf("https://packagemanager.posit.co/cran/__linux__/%s/latest", codename)
}

# The user agent of ravemanager's p3m_user_agent() (R/system-helpers.R), which
# these helpers do not load: with it, Posit Package Manager sends R's
# install.packages() its ready-made package instead of the source package
build_p3m_user_agent <- function() {
  sprintf("R/%s R (%s)", getRversion(), paste(getRversion(), R.version$platform, R.version$arch, R.version$os))
}

# NOTE: OS-specific
# Installs pak into `lib`, the build's own library, from build_cran_mirror(),
# with the file it downloads kept in `destdir`. macOS and Windows: CRAN's
# binary. Linux: Posit Package Manager's ready-made package, which R gets only
# with build_p3m_user_agent() (issue I7); R has no type "binary" there.
# `install` is install.packages(), another function in tests.
install_build_pak <- function(lib, destdir, install = utils::install.packages) {
  repos <- c(CRAN = build_cran_mirror())
  if (!build_on_linux()) {
    return(install("pak", lib = lib, repos = repos, type = "binary", destdir = destdir))
  }
  old <- options(HTTPUserAgent = build_p3m_user_agent())
  on.exit(options(old), add = TRUE)
  install("pak", lib = lib, repos = repos, destdir = destdir)
}

# NOTE: OS-specific
# The packages that pak built from source here and that their newest binaries
# replace (library_source_builds()). On Linux none: R has no binaries of its
# own there, and pak builds only what Posit Package Manager has no ready-made
# package of (RAVE's packages from r-universe), against the Ubuntu libraries
# that the .deb depends on; the log lists them.
source_builds_to_replace <- function(lib) {
  built <- library_source_builds(lib)
  if (!build_on_linux()) {
    return(built)
  }
  if (length(built)) {
    build_say("Built from source here, against Ubuntu's libraries: ", paste(built, collapse = ", "))
  }
  character()
}

# What to do about packages with compiled code that have no binary at all. On
# macOS they stay as built here, for stage check to judge (its links tell). On
# Windows the build stops: a DLL compiled here is one that Windows' Smart App
# Control does not know, and may block.
source_builds_left <- function(pkgs) {
  if (length(pkgs) && build_on_windows()) {
    stop("No binary of ", paste(pkgs, collapse = ", "), ", so this build cannot ship them.",
         call. = FALSE)
  }
  if (length(pkgs)) {
    build_say("No binary of ", paste(pkgs, collapse = ", "),
              ": they stay as built here, and stage check tells whether they can ship.")
  }
  invisible(pkgs)
}

# rave_depends, rave_packages and rave_suggests from the checkout's R/aaa.R,
# without running anything else in that file (rave_devops is not shipped)
rave_package_sets <- function(aaa_path,
                              sets = c("rave_depends", "rave_packages", "rave_suggests")) {
  env <- new.env(parent = baseenv())
  for (e in parse(aaa_path, keep.source = FALSE)) {
    if (is.call(e) && length(e) == 3L &&
        (identical(e[[1]], as.name("<-")) || identical(e[[1]], as.name("="))) &&
        is.name(e[[2]]) && as.character(e[[2]]) %in% sets) {
      eval(e, env)
    }
  }
  found <- vapply(sets, exists, logical(1), envir = env, inherits = FALSE)
  if (!all(found)) {
    stop(sprintf("%s does not define %s.", aaa_path, paste(sets[!found], collapse = ", ")),
         call. = FALSE)
  }
  out <- mget(sets, envir = env)
  for (nm in sets) {
    if (!is.character(out[[nm]])) {
      stop(sprintf("%s in %s is not a character vector.", nm, aaa_path), call. = FALSE)
    }
  }
  out
}

# What the library stage asks pak for: what ravemanager::install() installs,
# plus pak and docopt (ravemanager itself comes from the checkout)
shipped_packages <- function(sets) {
  unique(c(sets$rave_depends, "rave", sets$rave_packages, sets$rave_suggests, "pak",
           "docopt"))
}

# The checkout's commit, with "-dirty" when `git status --porcelain` lists
# anything. Read-only: --no-optional-locks keeps git from refreshing the index.
checkout_commit <- function(checkout, git = build_program("git")) {
  sha <- suppressWarnings(system2(git, c("-C", shQuote(checkout), "rev-parse", "HEAD"),
                                  stdout = TRUE, stderr = FALSE))
  if (!is.null(attr(sha, "status")) || length(sha) != 1L || !grepl("^[0-9a-f]{40}$", sha)) {
    stop(sprintf("Cannot read the commit of %s", checkout), call. = FALSE)
  }
  status <- suppressWarnings(system2(
    git, c("--no-optional-locks", "-C", shQuote(checkout), "status", "--porcelain"),
    stdout = TRUE, stderr = FALSE
  ))
  if (!is.null(attr(status, "status"))) {
    stop(sprintf("git status failed in %s", checkout), call. = FALSE)
  }
  if (any(nzchar(status))) paste0(sha, "-dirty") else sha
}

# Where an installed package came from, from its DESCRIPTION fields (a named
# vector with RemoteRepos and Repository): RemoteRepos, else Repository, else
# "local"
.description_repository <- function(d) {
  if (!is.na(d[["RemoteRepos"]]) && nzchar(d[["RemoteRepos"]])) {
    d[["RemoteRepos"]]
  } else if (!is.na(d[["Repository"]]) && nzchar(d[["Repository"]])) {
    d[["Repository"]]
  } else {
    "local"
  }
}

# The LOCK records for every package folder in `lib`, sorted by name.
# Repository: DESCRIPTION's RemoteRepos, else Repository, else "local".
library_lock <- function(lib) {
  entries <- sort(list.dirs(lib, full.names = FALSE, recursive = FALSE), method = "radix")
  unfinished <- grep("^00LOCK", entries, value = TRUE)
  if (length(unfinished)) {
    stop(sprintf("The library has unfinished installs: %s", paste(unfinished, collapse = ", ")),
         call. = FALSE)
  }
  pkgs <- entries[file.exists(file.path(lib, entries, "DESCRIPTION"))]
  rows <- lapply(pkgs, function(pkg) {
    d <- read.dcf(file.path(lib, pkg, "DESCRIPTION"),
                  fields = c("Package", "Version", "RemoteRepos", "Repository"))[1, ]
    data.frame(Package = d[["Package"]], Version = d[["Version"]],
               Repository = .description_repository(d),
               SHA256 = package_tree_sha256(file.path(lib, pkg)), stringsAsFactors = FALSE)
  })
  if (!length(rows)) {
    return(data.frame(Package = character(), Version = character(), Repository = character(),
                      SHA256 = character(), stringsAsFactors = FALSE))
  }
  do.call(rbind, rows)
}

# The DESCRIPTION fields of each package folder in `lib` (a matrix with a row
# per package, as tools::package_dependencies() takes), or NULL
.library_descriptions <- function(lib) {
  if (!dir.exists(lib)) {
    return(NULL)
  }
  entries <- list.dirs(lib, full.names = FALSE, recursive = FALSE)
  entries <- entries[file.exists(file.path(lib, entries, "DESCRIPTION"))]
  if (!length(entries)) {
    return(NULL)
  }
  fields <- c("Package", "Depends", "Imports", "LinkingTo", "Built", "NeedsCompilation",
              "RemotePkgPlatform")
  db <- do.call(rbind, lapply(entries, function(e) {
    read.dcf(file.path(lib, e, "DESCRIPTION"), fields = fields)[1, ]
  }))
  db[, "Package"] <- entries
  db
}

# The packages in `lib` that neither are in `keep` nor are a hard dependency
# (Depends, Imports, LinkingTo, all the way down) of one in `keep`, sorted
library_extras <- function(lib, keep) {
  db <- .library_descriptions(lib)
  if (is.null(db)) {
    return(character())
  }
  deps <- tools::package_dependencies(intersect(keep, db[, "Package"]), db = db,
                                      which = c("Depends", "Imports", "LinkingTo"), recursive = TRUE)
  sort(setdiff(db[, "Package"], c(keep, unlist(deps, use.names = FALSE))), method = "radix")
}

# The packages in `lib` built for an R minor other than `r_minor` (from their
# Built field), or without one, sorted: their compiled code may not work with
# this R
library_stale <- function(lib, r_minor) {
  db <- .library_descriptions(lib)
  if (is.null(db)) {
    return(character())
  }
  built <- db[, "Built"]
  ok <- !is.na(built) & grepl("^R [0-9]+[.][0-9]+[.]", built) &
    sub("^R ([0-9]+[.][0-9]+)[.].*$", "\\1", built) == r_minor
  sort(unname(db[!ok, "Package"]), method = "radix")
}

# The packages in `lib` with compiled code that pak built from source on this
# computer (RemotePkgPlatform "source"; a binary names its platform), sorted.
# Their code may link this Mac's own tools, such as CRAN's gfortran in
# /opt/gfortran, which users' Macs lack.
library_source_builds <- function(lib) {
  db <- .library_descriptions(lib)
  if (is.null(db)) {
    return(character())
  }
  built <- db[, "RemotePkgPlatform"] %in% "source" & db[, "NeedsCompilation"] %in% "yes"
  sort(unname(db[built, "Package"]), method = "radix")
}

# Every package folder in `lib` (one with a DESCRIPTION), sorted by name, with
# its Version, License and Repository (the rule LOCK uses)
package_licenses <- function(lib) {
  entries <- sort(list.dirs(lib, full.names = FALSE, recursive = FALSE), method = "radix")
  pkgs <- entries[file.exists(file.path(lib, entries, "DESCRIPTION"))]
  rows <- lapply(pkgs, function(pkg) {
    d <- read.dcf(file.path(lib, pkg, "DESCRIPTION"),
                  fields = c("Package", "Version", "License", "RemoteRepos", "Repository"))[1, ]
    data.frame(Package = if (is.na(d[["Package"]])) pkg else d[["Package"]], Version = d[["Version"]],
               License = if (is.na(d[["License"]])) "not stated" else d[["License"]],
               Repository = .description_repository(d), stringsAsFactors = FALSE)
  })
  if (!length(rows)) {
    return(data.frame(Package = character(), Version = character(), License = character(),
                      Repository = character(), stringsAsFactors = FALSE))
  }
  do.call(rbind, rows)
}

# The code of the load check's own R process: arguments are the library and
# the file to save the result to
.check_loads_code <- c(
  "args <- commandArgs(TRUE)",
  "full <- function(path) normalizePath(path, winslash = '/')",
  "lib <- full(args[[1]])",
  "r_library <- full(.Library)",
  "pkgs <- sort(list.dirs(lib, full.names = FALSE, recursive = FALSE), method = 'radix')",
  "pkgs <- pkgs[file.exists(file.path(lib, pkgs, 'DESCRIPTION'))]",
  "failed <- character()",
  "for (pkg in pkgs) {",
  "  msg <- tryCatch({",
  "    suppressPackageStartupMessages(loadNamespace(pkg))",
  "    ''",
  "  }, error = function(e) paste(conditionMessage(e), collapse = ' '))",
  "  if (nzchar(msg)) failed[[pkg]] <- msg",
  "}",
  "base_rec <- rownames(utils::installed.packages(r_library, priority = c('base', 'recommended'),",
  "                                               noCache = TRUE))",
  "foreign <- character()",
  "# base has no path in its namespace information; it is always R's own",
  "for (ns in setdiff(loadedNamespaces(), 'base')) {",
  "  path <- tryCatch(full(getNamespaceInfo(ns, 'path')), error = function(e) NA_character_)",
  "  from <- dirname(path)",
  "  ok <- !is.na(path) && (identical(from, lib) || (identical(from, r_library) && ns %in% base_rec))",
  "  if (!ok) foreign[[ns]] <- path",
  "}",
  "saveRDS(list(packages = pkgs, failed = failed, foreign = foreign), args[[2]])"
)

# The load check: in one fresh R (Rscript --vanilla, R_LIBS = `lib_paths`, no
# user or site library), loadNamespace() every package folder in `lib`; then
# every loaded namespace must come from `lib`, or be a base or recommended
# package from R's own library. `env` adds variables (name = value). Returns
# the packages, the failures (package = message) and the foreign namespaces
# (namespace = folder).
check_loads <- function(lib, rscript, lib_paths = lib, env = character(), timeout = 3600) {
  lib <- normalizePath(lib, mustWork = TRUE)
  work <- tempfile("check-loads-")
  dir.create(work)
  on.exit(unlink(work, recursive = TRUE), add = TRUE)
  script <- file.path(work, "check-loads.R")
  result <- file.path(work, "result.rds")
  writeLines(.check_loads_code, script)
  vars <- c(
    R_LIBS = paste(normalizePath(lib_paths, mustWork = TRUE), collapse = .Platform$path.sep),
    R_LIBS_USER = file.path(work, "no-such-library"),
    R_LIBS_SITE = file.path(work, "no-such-library"),
    env
  )
  out <- suppressWarnings(build_system2(
    rscript, c("--vanilla", shQuote(script), shQuote(lib), shQuote(result)), env = vars,
    stdout = TRUE, stderr = TRUE, timeout = timeout
  ))
  if (!file.exists(result)) {
    stop(sprintf("The load check did not finish:\n%s", paste(utils::tail(out, 40), collapse = "\n")),
         call. = FALSE)
  }
  res <- readRDS(result)
  res$output <- out
  res
}

# ---- Pipelines, snippets and templates --------------------------------------

# The packages that the pipelines in `src` (an unpacked rave-pipelines) need
# and none of `libs` holds: the Depends, Imports and LinkingTo of its
# RAVE-CONFIG (else DESCRIPTION), and of every SubPipelines and
# InteractiveModules entry that has one, entries of entries included (each
# relative to its own folder, as ravepipeline::pipeline_install_local() reads
# them). R itself is not a package. A package is present when a library has
# its folder with a DESCRIPTION. The build needs this because it installs the
# pipelines with RAVE_TESTING set, so ravepipeline installs none of them.
pipeline_missing_packages <- function(src, libs) {
  config_of <- function(dir) {
    files <- file.path(dir, c("RAVE-CONFIG", "DESCRIPTION"))
    files[file.exists(files)][1L]
  }
  field <- function(dcf, name, split) {
    if (!name %in% colnames(dcf) || is.na(dcf[1L, name])) {
      return(character())
    }
    values <- trimws(strsplit(dcf[1L, name], split)[[1L]])
    values[nzchar(values)]
  }
  if (is.na(config_of(src))) {
    stop(sprintf("%s has no RAVE-CONFIG or DESCRIPTION.", src), call. = FALSE)
  }
  needed <- character()
  seen <- character()
  walk <- function(dir) {
    dir <- normalizePath(dir, mustWork = FALSE)
    config <- config_of(dir)
    if (dir %in% seen || is.na(config)) {
      return(invisible())
    }
    seen <<- c(seen, dir)
    dcf <- read.dcf(config)
    for (name in c("Depends", "Imports", "LinkingTo")) {
      needed <<- c(needed, sub("[[:space:]]*[(].*$", "", field(dcf, name, ",")))
    }
    for (entry in c(field(dcf, "SubPipelines", "[,\n]+"),
                    field(dcf, "InteractiveModules", "[,\n]+"))) {
      walk(file.path(dir, entry))
    }
  }
  walk(src)
  needed <- setdiff(unique(needed), "R")
  present <- vapply(needed, function(pkg) {
    any(file.exists(file.path(libs, pkg, "DESCRIPTION")))
  }, logical(1L), USE.NAMES = FALSE)
  sort(needed[!present], method = "radix")
}

# Unpacks the rave-gists archive (GitHub's, with one folder in it) as
# <shared>/R/raveio/rave-gists-main, the snippet folder every account links to
# (seed_build_profile()). Replaces a folder that is there. Returns the folder.
install_shared_snippets <- function(zip, shared, tmpdir = tempfile("gists-")) {
  remove_tree(tmpdir)
  dir.create(tmpdir, recursive = TRUE)
  on.exit(remove_tree(tmpdir), add = TRUE)
  utils::unzip(zip, exdir = tmpdir)
  inner <- list.dirs(tmpdir, full.names = TRUE, recursive = FALSE)
  inner <- inner[!startsWith(basename(inner), ".") & basename(inner) != "__MACOSX"]
  if (length(inner) != 1L) {
    stop(sprintf("%s must hold one folder, but it holds %d.", zip, length(inner)), call. = FALSE)
  }
  target <- file.path(shared, "R", "raveio", "rave-gists-main")
  remove_tree(target)
  dir.create(dirname(target), recursive = TRUE, showWarnings = FALSE)
  # NOTE: OS-specific
  # On Linux `shared` is at its final path under /opt/rave, which may be on
  # another file system than `tmpdir` in the build folder; a folder that
  # cannot be renamed there is copied
  moved <- if (build_on_linux()) {
    suppressWarnings(file.rename(inner, target)) || .copy_folder(inner, target)
  } else {
    file.rename(inner, target)
  }
  if (!moved) {
    stop(sprintf("Cannot move %s to %s", inner, target), call. = FALSE)
  }
  target
}

# Copies the folder `from` as `to`, which must not exist: its files and
# folders, hidden ones too. TRUE when every one was copied.
.copy_folder <- function(from, to) {
  if (!dir.create(to, showWarnings = FALSE)) {
    return(FALSE)
  }
  entries <- list.files(from, all.files = TRUE, no.. = TRUE, full.names = TRUE)
  all(file.copy(entries, to, recursive = TRUE, copy.mode = TRUE, copy.date = TRUE))
}

# Where a template's zip is downloaded: named by its URL too, so a new
# release of the template downloads again instead of an earlier zip being used
template_zip_path <- function(downloads, name, url) {
  text <- tempfile("url-")
  on.exit(unlink(text), add = TRUE)
  writeBin(charToRaw(enc2utf8(url)), text)
  file.path(downloads, "templates",
            sprintf("%s-%s.zip", name, substr(unname(tools::md5sum(text)), 1L, 12L)))
}

# Removes the template zips in <downloads>/templates other than `keep` (the
# pins' templates at their current URLs): templates the pins no longer name,
# and older releases. A build folder reused through the CI cache would carry
# them along otherwise. Returns the paths removed.
remove_stale_template_zips <- function(downloads, keep) {
  folder <- file.path(downloads, "templates")
  stale <- file.path(folder, setdiff(list.files(folder, all.files = TRUE, no.. = TRUE),
                                     basename(keep)))
  unlink(stale, recursive = TRUE)
  stale
}

# ---- Python and Node.js -----------------------------------------------------

# The top-level string fields of a JSON file (a conda-meta record, or pip's
# direct_url.json): NA for a field that is missing or not a string. Parsed as
# JSON (jsonlite, which rpymat imports), since the layout varies: conda
# indents its records by 2, the Miniforge installer by 4.
.json_fields <- function(path, fields) {
  x <- tryCatch(jsonlite::read_json(path, simplifyVector = FALSE), error = function(e) {
    stop(sprintf("Cannot read %s: %s", path, conditionMessage(e)), call. = FALSE)
  })
  vapply(fields, function(field) {
    value <- if (is.list(x)) x[[field]] else NULL
    if (is.character(value) && length(value) == 1L) value else NA_character_
  }, NA_character_)
}

# Where a conda package came from: the channel's name on conda.anaconda.org
# ("conda-forge"), a bare channel name as it is, or else the channel's URL
# without its platform folder
.conda_repository <- function(channel, url) {
  x <- if (!is.na(channel) && nzchar(channel)) channel else url
  if (is.na(x) || !nzchar(x)) {
    return("unknown")
  }
  m <- regmatches(x, regexec("^https?://conda[.]anaconda[.]org/([^/]+)", x))[[1]]
  if (length(m) == 2L) {
    return(m[[2]])
  }
  if (!grepl("[/:]", x)) {
    return(x)
  }
  sub("/(noarch|osx-arm64|osx-64|linux-64|linux-aarch64|win-64)(/.*)?$", "", x)
}

# The headers of a dist-info METADATA file (up to the first empty line;
# lines that start with a space or a tab continue the header above them)
.metadata_headers <- function(path) {
  lines <- readLines(path, warn = FALSE, encoding = "UTF-8")
  end <- which(!nzchar(lines))
  if (length(end)) {
    lines <- lines[seq_len(end[[1]] - 1L)]
  }
  if (!length(lines)) {
    return(list(keys = character(), values = character()))
  }
  group <- cumsum(!grepl("^[ \t]", lines))
  heads <- vapply(split(lines, group), paste, "", collapse = "\n")
  list(keys = sub(":.*$", "", heads), values = sub("^[^:]*:[ \t]*", "", heads))
}

# A pip package's license from its METADATA headers: License-Expression, else
# a one-line License other than UNKNOWN, else its License classifiers, else
# "unknown"
.metadata_license <- function(h) {
  value <- function(key) h$values[h$keys == key]
  expression <- value("License-Expression")
  if (length(expression) && nzchar(expression[[1]])) {
    return(expression[[1]])
  }
  license <- value("License")
  if (length(license) && nzchar(license[[1]]) && !grepl("\n", license[[1]]) &&
      !identical(toupper(license[[1]]), "UNKNOWN") && nchar(license[[1]]) <= 100L) {
    return(license[[1]])
  }
  classifiers <- grep("^License :: ", value("Classifier"), value = TRUE)
  if (length(classifiers)) {
    return(paste(sub("^.* :: ", "", classifiers), collapse = ", "))
  }
  "unknown"
}

.python_name <- function(x) gsub("[-_.]+", "-", tolower(x))

# The packages of one conda prefix (the base, or an environment in envs/):
# conda's from conda-meta, and pip's (or any installer's but conda) from the
# dist-info folders in site-packages
.python_prefix_lock <- function(prefix, environment) {
  rows <- list()
  for (json in sort(list.files(file.path(prefix, "conda-meta"), pattern = "[.]json$",
                               full.names = TRUE), method = "radix")) {
    f <- .json_fields(json, c("name", "version", "channel", "url", "license"))
    if (is.na(f[["name"]]) || is.na(f[["version"]])) {
      stop(sprintf("Cannot read the package name and version in %s", json), call. = FALSE)
    }
    rows[[length(rows) + 1L]] <- c(
      Environment = environment, Package = f[["name"]], Version = f[["version"]],
      Repository = .conda_repository(f[["channel"]], f[["url"]]),
      License = if (is.na(f[["license"]]) || !nzchar(f[["license"]])) "unknown" else f[["license"]]
    )
  }
  conda_ids <- vapply(rows, function(r) paste(.python_name(r[["Package"]]), r[["Version"]]), "")
  site <- if (build_on_windows()) {
    file.path(prefix, "Lib", "site-packages")
  } else {
    Sys.glob(file.path(prefix, "lib", "python*", "site-packages"))
  }
  infos <- as.character(unlist(lapply(site, list.files, pattern = "[.]dist-info$", full.names = TRUE)))
  for (info in sort(infos, method = "radix")) {
    installer <- file.path(info, "INSTALLER")
    by <- if (file.exists(installer)) trimws(readLines(installer, warn = FALSE)[1]) else ""
    if (identical(by, "conda") || !file.exists(file.path(info, "METADATA"))) {
      next
    }
    h <- .metadata_headers(file.path(info, "METADATA"))
    # Without the names that the headers carry: c(Package = name) would name the
    # field "Package.2", and a lock whose first record is pip's (Linux, which
    # has no conda records) would lack the column Package
    name <- unname(h$values[h$keys == "Name"][1])
    version <- unname(h$values[h$keys == "Version"][1])
    if (is.na(name) || is.na(version)) {
      stop(sprintf("Cannot read the package name and version in %s", info), call. = FALSE)
    }
    if (paste(.python_name(name), version) %in% conda_ids) {
      next
    }
    repository <- "PyPI"
    direct <- file.path(info, "direct_url.json")
    if (file.exists(direct)) {
      url <- .json_fields(direct, "url")[["url"]]
      repository <- if (is.na(url) || !nzchar(url)) "a direct URL" else url
    }
    rows[[length(rows) + 1L]] <- c(Environment = environment, Package = name, Version = version,
                                   Repository = repository, License = .metadata_license(h))
  }
  rows
}

# NOTE: OS-specific
# Every package in a conda root (Miniforge's base and each environment in
# envs/): a data frame with Environment ("base" or the environment's folder
# name), Package, Version, Repository ("conda-forge", "PyPI", or where else
# it came from) and License, base first, then by environment and package. On
# Linux the root has no conda: its environment is python-build-standalone with
# packages from PyPI, which has no conda-meta folder, and its base has none.
python_lock <- function(conda_root) {
  rows <- .python_prefix_lock(conda_root, "base")
  envs <- list.dirs(file.path(conda_root, "envs"), full.names = TRUE, recursive = FALSE)
  for (env in envs[dir.exists(file.path(envs, "conda-meta")) | build_on_linux()]) {
    rows <- c(rows, .python_prefix_lock(env, basename(env)))
  }
  fields <- c("Environment", "Package", "Version", "Repository", "License")
  if (!length(rows)) {
    return(as.data.frame(stats::setNames(rep(list(character()), 5L), fields), stringsAsFactors = FALSE))
  }
  lock <- as.data.frame(do.call(rbind, rows), stringsAsFactors = FALSE)[, fields]
  lock <- lock[order(lock$Environment != "base", lock$Environment, lock$Package, method = "radix"), ]
  rownames(lock) <- NULL
  lock
}

# The LOCK records that an installer cannot ship, one line each: those from
# somewhere other than conda-forge or PyPI, and proprietary ones such as Intel's
# MKL, since the installers are released under the GPL. Microsoft's runtime
# DLLs pass: the GPL makes an exception for a system's own libraries.
python_lock_problems <- function(lock) {
  lines <- function(bad, form, field) {
    sprintf(form, lock$Environment[bad], lock$Package[bad], lock$Version[bad], lock[[field]][bad])
  }
  c(lines(!lock$Repository %in% c("conda-forge", "PyPI"), "%s: %s %s comes from %s", "Repository"),
    lines(grepl("propriet|LicenseRef-(Intel|NVIDIA)", lock$License, ignore.case = TRUE),
          "%s: %s %s is proprietary (%s)", "License"))
}

# Writes python_lock(conda_root) to `path` as DCF, one record per package
write_python_lock <- function(conda_root, path) {
  lock <- python_lock(conda_root)
  .write_dcf(lock, path)
  invisible(lock)
}

# SHA-256 of the inputs that determine roots/conda: pins, R/python.R,
# steps/python.R, rpymat and IRkernel versions, and the final install path.
# When a cached roots/conda matches this fingerprint and holds its key files,
# stage python keeps it untouched so its Developer ID signatures stay intact.
python_inputs_sha256 <- function(pins, python_r, step_r, rpymat_version,
                                 irkernel_version = "", final = rave_conda_path) {
  lines <- c(
    paste0("MiniforgeVersion=", pins[["MiniforgeVersion"]]),
    paste0("MiniforgeSHA256=", pins[["MiniforgeSHA256"]]),
    paste0("PythonVersion=", pins[["PythonVersion"]]),
    paste0("Final=", final),
    paste0("rpymat=", rpymat_version),
    paste0("IRkernel=", irkernel_version),
    paste0("R/python.R=", file_sha256(python_r)),
    paste0("steps/python.R=", file_sha256(step_r))
  )
  tf <- tempfile("python-inputs-")
  on.exit(unlink(tf), add = TRUE)
  writeBin(charToRaw(paste0(paste(lines, collapse = "\n"), "\n")), tf)
  file_sha256(tf)
}

# The Python of a conda environment
conda_python <- function(environment) {
  if (build_on_windows()) file.path(environment, "python.exe") else file.path(environment, "bin", "python")
}

# What activating a conda environment puts on Windows' PATH, where its programs
# look for their DLLs
conda_windows_path <- function(environment) {
  c(environment, file.path(environment, c("Scripts", "Library/bin")))
}

# The modules gate (f) imports with the shipped Python: those RAVE's modules
# use, ANTsPy (ants) included
python_check_modules <- c("numpy", "scipy.optimize", "h5py", "nibabel", "mne", "pynwb", "ants")

# Python code for gate (f): imports each module named in its arguments, prints
# "<module>: <error>" for each that fails, and fails if any did. Written
# without single quotes, so shQuote() keeps it as it is.
.python_import_code <- paste(
  "import importlib, sys",
  "bad = []",
  "for m in sys.argv[1:]:",
  "    try:",
  "        importlib.import_module(m)",
  "    except Exception as e:",
  "        bad.append(m + \": \" + str(e))",
  "print(chr(10).join(bad))",
  "sys.exit(1 if bad else 0)",
  sep = "\n"
)

# Gate (f): RAVE's Python environment in `conda_root` (roots/conda), run
# isolated (python -I: no PYTHON* variables, no user site-packages; -B: it
# writes no .pyc files) with the variables `env` (name = value; stage check
# gives the dead proxy), and on Windows with the PATH that RAVE's profile gives
# it: it imports `modules`, `pip check` finds every package's requirements, and
# Jupyter's R kernel is registered inside the environment. Returns the
# problems, one string each (none: character(0)).
python_env_problems <- function(conda_root, modules = python_check_modules, env = character()) {
  environment <- file.path(conda_root, "envs", "rave-rpymat-conda-env")
  python <- conda_python(environment)
  if (!file.exists(python)) {
    return(sprintf("No Python at %s: run stage %s first.", python, .build_fact_stages[["PythonVersion"]]))
  }
  if (build_on_windows()) {
    env <- c(env, PATH = paste(c(conda_windows_path(environment), Sys.getenv("PATH")), collapse = ";"))
  }
  run <- function(args) {
    out <- suppressWarnings(build_system2(python, args, env = env, stdout = TRUE, stderr = TRUE))
    status <- attr(out, "status")
    list(out = as.character(out), status = if (is.null(status)) 0L else as.integer(status))
  }
  problems <- character()
  imports <- run(c("-I", "-B", "-c", shQuote(.python_import_code), shQuote(modules)))
  if (imports$status != 0L) {
    problems <- c(problems, paste(c("Python cannot import every module RAVE needs:", imports$out), collapse = "\n"))
  }
  pip <- run(c("-I", "-B", "-m", "pip", "check"))
  if (pip$status != 0L) {
    problems <- c(problems, paste(c("pip check found packages that lack what they need:", pip$out), collapse = "\n"))
  }
  kernel <- file.path(environment, "share", "jupyter", "kernels", "ir", "kernel.json")
  if (!file.exists(kernel)) {
    problems <- c(problems, sprintf("Jupyter's R kernel is not registered in the environment: %s is missing.",
                                    kernel))
  }
  problems
}

# NOTE: OS-specific
# Gate (g): "" when `node --version` reports v<version>, else why not. On Linux
# node is Ubuntu's, from the package nodejs that stage r installs.
node_version_problem <- function(node, version) {
  if (!file.exists(node)) {
    return(sprintf("No node at %s: run stage %s first.", node,
                   if (build_on_linux()) "r, which installs Ubuntu's package nodejs," else "nodejs"))
  }
  out <- suppressWarnings(system2(node, "--version", stdout = TRUE, stderr = TRUE))
  got <- if (length(out)) trimws(out[[1]]) else ""
  if (is.null(attr(out, "status")) && identical(got, paste0("v", version))) {
    return("")
  }
  sprintf("%s --version reports %s, but the pin is v%s.", node, if (nzchar(got)) got else "nothing", version)
}

# ---- Texts made from a template --------------------------------------------

# Escapes text for HTML and for XML attribute values and element text
html_escape <- function(x) {
  x <- gsub("&", "&amp;", x, fixed = TRUE)
  x <- gsub("<", "&lt;", x, fixed = TRUE)
  x <- gsub(">", "&gt;", x, fixed = TRUE)
  x <- gsub("\"", "&quot;", x, fixed = TRUE)
  gsub("'", "&#39;", x, fixed = TRUE)
}

# Fills a template's placeholders, @NAME@ (NAME of capitals, digits and _),
# in one pass: a value holding a placeholder is not filled again. `values` is
# a named list or vector; a value with several elements is joined with ", ".
# Values go in as they are (escape them first). A placeholder without a value
# is an error; values no placeholder uses are allowed.
fill_template <- function(text, values) {
  nms <- names(values)
  values <- vapply(values, function(v) paste(as.character(unlist(v)), collapse = ", "), character(1))
  names(values) <- nms
  m <- gregexpr("@[A-Z][A-Z0-9_]*@", text)
  found <- regmatches(text, m)
  keys <- unique(gsub("@", "", unlist(found), fixed = TRUE))
  missing <- setdiff(keys, names(values))
  if (length(missing)) {
    stop(sprintf("The template has placeholders without a value: %s",
                 paste0("@", missing, "@", collapse = ", ")), call. = FALSE)
  }
  regmatches(text, m) <- lapply(found, function(x) unname(values[gsub("@", "", x, fixed = TRUE)]))
  text
}

# A license that both installers show in full, in installer/common/licenses:
# "GPL-3.0", for each installer as a whole, or "FreeSurfer", for the template
# brains. FreeSurfer's asks for the sentence before it, and to be in every copy.
common_license <- function(checkout, name) {
  file.path(checkout, "installer", "common", "licenses", paste0(name, ".txt"))
}

# Stops unless the template brains are FreeSurfer's: threeBrain knows others
# too, whose terms the installers do not show
check_template_licenses <- function(templates) {
  other <- setdiff(templates, c("bert", "cvs_avg35", "cvs_avg35_inMNI152", "fsaverage", "fsaverage_sym"))
  if (length(other)) {
    stop(sprintf(paste("%s: not a template brain of FreeSurfer. Add its license to installer/common/licenses",
                       "and to both installers' license texts first."), paste(other, collapse = ", ")),
         call. = FALSE)
  }
}

# ---- Stage check ------------------------------------------------------------
#
# The checks that both installers make. Each logs what it finds, and gives
# whether the build passed (`ok`) and its line of the stage's summary (`line`).

# Every package of the library loads, in one fresh R that has no other library;
# afterwards every loaded namespace comes from that library, or is a base or
# recommended package from R's own library
check_library_loads <- function(ctx, env) {
  build_say("== Loading every package of ", ctx$library)
  loads <- check_loads(ctx$library, rscript = ctx$rscript, env = env)
  for (pkg in names(loads$failed)) {
    build_say("  ", pkg, " does not load: ", loads$failed[[pkg]])
  }
  for (ns in names(loads$foreign)) {
    build_say("  ", ns, " was loaded from outside the library: ", loads$foreign[[ns]])
  }
  total <- length(loads$packages)
  list(ok = total > 0L && !length(loads$failed) && !length(loads$foreign),
       line = sprintf("loaded: %d/%d", total - length(loads$failed), total))
}

# The library's ravemanager has the checkout's version
check_ravemanager <- function(ctx) {
  manager <- file.path(ctx$library, "ravemanager", "DESCRIPTION")
  shipped <- if (file.exists(manager)) read.dcf(manager, fields = "Version")[1, 1] else "missing"
  checkout <- read.dcf(file.path(ctx$checkout, "DESCRIPTION"), fields = "Version")[1, 1]
  list(ok = identical(shipped, checkout),
       line = sprintf("ravemanager: %s (checkout %s)", shipped, checkout))
}

# The program `pandoc` runs and is the pinned version
check_pandoc <- function(pandoc, version) {
  reported <- if (file.exists(pandoc)) {
    suppressWarnings(system2(pandoc, "--version", stdout = TRUE, stderr = TRUE))
  } else {
    character()
  }
  # "pandoc 3.7.0.2", on Windows "pandoc.exe 3.7.0.2"
  first <- if (length(reported)) strsplit(reported[[1]], " ", fixed = TRUE)[[1]] else character()
  found <- if (length(first) >= 2L && is.null(attr(reported, "status"))) first[[2]] else ""
  if (identical(found, version)) {
    return(list(ok = TRUE, line = sprintf("pandoc: %s", version)))
  }
  list(ok = FALSE, line = sprintf("pandoc: failed (expected %s, got: %s)", version,
                                  paste(utils::head(reported, 1L), collapse = "")))
}

# RAVE's Python environment has no python_env_problems(); it imports
# `modules` (a Linux build for arm64 has no ANTsPy, ants)
check_python_env <- function(conda_root, version, env, modules = python_check_modules) {
  build_say("== Python: ", file.path(conda_root, "envs", "rave-rpymat-conda-env"))
  problems <- python_env_problems(conda_root, modules = modules, env = env)
  for (problem in problems) {
    build_say(problem)
  }
  list(ok = !length(problems), line = if (length(problems)) {
    sprintf("python: %d problems, see above", length(problems))
  } else {
    sprintf("python: %s, %d modules import, pip check passes, R kernel registered", version,
            length(modules))
  })
}

# The program `node` runs and is the pinned version
check_node <- function(node, version) {
  problem <- node_version_problem(node, version)
  list(ok = !nzchar(problem),
       line = if (nzchar(problem)) sprintf("node: failed (%s)", problem) else sprintf("node: v%s", version))
}
