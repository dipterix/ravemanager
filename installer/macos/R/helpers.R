# Build helpers for the RAVE macOS installer, and (below) the ones it shares
# with the Windows installer, from installer/common/R/helpers.R.
#
# This is a plain script of functions that the build steps source(); it is not
# part of the ravemanager package. Base R only (utils and tools); it never calls
# ravemanager.

# source() keeps the path of the file it reads in `ofile`; the last such frame
# is this file's
source(local({
  files <- unlist(lapply(sys.frames(), function(frame) frame$ofile))
  file.path(dirname(files[[length(files)]]), "..", "..", "common", "R", "helpers.R")
}), local = TRUE)

# Return the CRAN URL of the arm64 R installer for an R version string.
cran_r_pkg_url <- function(r_version, mirror = "https://cloud.r-project.org") {
  v <- numeric_version(r_version)
  folder <- if (v >= "4.6.0") {
    "sonoma-arm64"
  } else if (v >= "4.3.0") {
    "big-sur-arm64"
  } else {
    stop(sprintf("R %s has no arm64 build on CRAN that this script knows.",
                 r_version), call. = FALSE)
  }
  sprintf("%s/bin/macosx/%s/base/R-%s-arm64.pkg", sub("/+$", "", mirror),
          folder, r_version)
}

# The one Versions/<dir> in a listing of CRAN's R-fw payload ("4.6",
# "4.5-arm64"). Versions/Current is ignored. Errors on zero or several.
framework_dir_from_payload <- function(paths) {
  m <- regmatches(paths, regexpr("Versions/[^/]+", paths))
  dirs <- sub("^Versions/", "", m)
  dirs <- unique(dirs[dirs != "Current"])
  if (length(dirs) != 1L) {
    stop(sprintf("Expected exactly one Versions/<dir> in the payload, found %d: %s",
                 length(dirs), paste(dirs, collapse = ", ")), call. = FALSE)
  }
  dirs
}

# Where the python component installs conda: the path stage python writes
# into conda's files (rewrite_prefix()), and the folder conda's own links may
# name (stage check, gate a)
rave_conda_path <- "/Applications/rave/ExternBin/conda"

# Dependencies in `otool -L` text that are outside the link allowlist.
# otool_text may hold several blocks: a header line "<file>:" (not indented)
# followed by indented dependency lines "<path> (compatibility version ...)".
# Allowed: /usr/lib/, /System/Library/, R's own lib folder for framework_dir,
# @rpath/, @loader_path/, @executable_path/, the `extra` prefixes, and a
# file's own install name.
# Own install name rule: otool -L lists a dylib's own id first, so a dependency
# whose basename equals the inspected file's basename is treated as its own.
# Returns a data frame with columns file and dependency.
link_violations <- function(otool_text, framework_dir, extra = character()) {
  lines <- unlist(strsplit(paste(otool_text, collapse = "\n"), "\n", fixed = TRUE))
  lines <- sub("\r$", "", lines)
  lines <- lines[nzchar(trimws(lines))]
  r_lib <- sprintf("/Library/Frameworks/R.framework/Versions/%s/Resources/lib/",
                   framework_dir)
  prefixes <- c("/usr/lib/", "/System/Library/", r_lib, "@rpath/",
                "@loader_path/", "@executable_path/", extra)
  files <- character()
  deps <- character()
  current <- NA_character_
  for (ln in lines) {
    if (!grepl("^[ \t]", ln)) {
      # header: "<file>:" or "<file> (architecture arm64):"
      current <- sub(":$", "", ln)
      current <- sub(" \\(architecture [^)]*\\)$", "", current)
      next
    }
    if (is.na(current)) next
    dep <- sub("^[ \t]+", "", ln)
    dep <- sub(" \\(compatibility version .*$", "", dep)
    ok <- any(startsWith(dep, prefixes)) || basename(dep) == basename(current)
    if (!ok) {
      files <- c(files, current)
      deps <- c(deps, dep)
    }
  }
  data.frame(file = files, dependency = deps, stringsAsFactors = FALSE)
}

# ---- For the build steps (installer/macos/steps) ------------------------------
#
# Base R plus macOS's own tools, called by their full paths.

# The oldest macOS a CRAN R pkg installs on: os-version min in its
# Distribution, else the macOS of its CRAN folder (sonoma-arm64: 14.0,
# big-sur-arm64: 11.0)
r_pkg_min_macos <- function(distribution, r_version) {
  text <- paste(distribution, collapse = "\n")
  m <- regmatches(text, regexpr('<os-version[^>]*min="[^"]+"', text))
  if (length(m)) {
    return(sub('^.*min="([^"]+)"$', "\\1", m))
  }
  if (grepl("/sonoma-arm64/", cran_r_pkg_url(r_version), fixed = TRUE)) "14.0" else "11.0"
}

# Records stage r's facts in $BUILD/state/r.dcf, from the R-fw component's
# Bom listing (lsbom -s) and the pkg's Distribution text
record_r_pkg_facts <- function(build_dir, r_version, bom_paths, distribution, pkg, sha256,
                               signer) {
  base <- sub("/+$", "", build_dir)
  rel <- if (startsWith(pkg, paste0(base, "/"))) substring(pkg, nchar(base) + 2L) else pkg
  facts <- list(
    RVersion = r_version,
    RMinor = r_minor_of(r_version),
    FrameworkDir = framework_dir_from_payload(bom_paths),
    MinMacOS = r_pkg_min_macos(distribution, r_version),
    RPkg = rel,
    RPkgSHA256 = sha256,
    RPkgSigner = signer
  )
  build_state_write(build_dir, "r", facts)
  invisible(facts)
}

# The R running this is the one the packages are built for: arm64, and in the
# framework folder that CRAN's pkg installs
check_installed_r <- function(framework_dir) {
  if (!identical(R.version$arch, "aarch64")) {
    stop(sprintf("The R installed here is for %s; the RAVE installer is for Apple silicon (arm64) only.",
                 R.version$arch), call. = FALSE)
  }
  installed <- basename(dirname(normalizePath(R.home(), mustWork = TRUE)))
  if (!identical(installed, framework_dir)) {
    stop(sprintf(paste(
      "CRAN's R pkg installs R.framework/Versions/%s, but the R installed here is in",
      "Versions/%s: the packages would link a libR.dylib the pkg does not install."
    ), framework_dir, installed), call. = FALSE)
  }
  invisible(TRUE)
}

# TRUE when the file starts like a Mach-O file: thin (32 or 64 bit, either
# byte order) or universal. A Java class file starts with the universal magic
# too; its version (45 or more) tells it apart from an architecture count.
is_macho_file <- function(path) {
  con <- file(path, "rb")
  on.exit(close(con))
  b <- as.integer(readBin(con, "raw", n = 8L))
  if (length(b) < 8L) {
    return(FALSE)
  }
  big <- function(i) sum(b[i:(i + 3L)] * c(16777216, 65536, 256, 1))
  little <- function(i) sum(b[i:(i + 3L)] * c(1, 256, 65536, 16777216))
  magic <- big(1L)
  if (magic %in% c(0xFEEDFACE, 0xFEEDFACF, 0xCEFAEDFE, 0xCFFAEDFE)) {
    return(TRUE)
  }
  if (magic %in% c(0xCAFEBABE, 0xCAFEBABF)) {
    n <- big(5L)
    return(n >= 1 && n < 20)
  }
  if (magic %in% c(0xBEBAFECA, 0xBFBAFECA)) {
    n <- little(5L)
    return(n >= 1 && n < 20)
  }
  FALSE
}

# Every Mach-O file under `dirs`, found by its first bytes (not its name);
# links are skipped (what they point to inside `dirs` is checked there)
macho_files <- function(dirs) {
  dirs <- normalizePath(dirs, mustWork = TRUE)
  files <- unlist(lapply(dirs, list.files, recursive = TRUE, all.files = TRUE,
                         full.names = TRUE, no.. = TRUE), use.names = FALSE)
  if (!length(files)) {
    return(character())
  }
  files <- files[!nzchar(Sys.readlink(files))]
  info <- file.info(files, extra_cols = FALSE)
  files <- files[!is.na(info$size) & !info$isdir & info$size >= 8]
  keep <- vapply(files, is_macho_file, logical(1), USE.NAMES = FALSE)
  sort(unique(files[keep]), method = "radix")
}

# The Mach-O file type of each file: 1 an object file, 2 a program, 6 a
# library, 8 a bundle (for a universal file, its first architecture's), or NA
# for a file that isn't Mach-O. codesign can't sign object files, so they are
# skipped when files are signed.
macho_filetype <- function(paths) {
  thin <- function(b) {
    if (length(b) < 16L) {
      return(NA_integer_)
    }
    b <- as.integer(b)
    magic <- sum(b[1:4] * c(16777216, 65536, 256, 1))
    if (magic %in% c(0xFEEDFACE, 0xFEEDFACF)) {
      return(as.integer(sum(b[13:16] * c(16777216, 65536, 256, 1))))
    }
    if (magic %in% c(0xCEFAEDFE, 0xCFFAEDFE)) {
      return(as.integer(sum(b[13:16] * c(1, 256, 65536, 16777216))))
    }
    NA_integer_
  }
  one <- function(path) {
    con <- file(path, "rb")
    on.exit(close(con))
    b <- readBin(con, "raw", n = 32L)
    type <- thin(b)
    if (!is.na(type) || length(b) < 16L || !is_macho_file(path)) {
      return(type)
    }
    # A universal file: the first architecture's offset, in the byte order
    # and width of its header
    x <- as.integer(b)
    magic <- sum(x[1:4] * c(16777216, 65536, 256, 1))
    width <- if (magic %in% c(0xCAFEBABF, 0xBFBAFECA)) 8L else 4L
    if (length(x) < 16L + width) {
      return(NA_integer_)
    }
    w <- 256^((width - 1L):0L)
    if (magic %in% c(0xBEBAFECA, 0xBFBAFECA)) {
      w <- rev(w)
    }
    seek(con, sum(x[17:(16L + width)] * w))
    thin(readBin(con, "raw", n = 16L))
  }
  vapply(paths, one, NA_integer_, USE.NAMES = FALSE)
}

# Signs again, ad hoc, the programs, libraries and bundles among `files`
# (Mach-O types 2, 6 and 8: the code that runs; not object files, which
# codesign doesn't sign), keeping each file's mode and modification time.
# After rewrite_prefix() their signatures no longer match their bytes, and
# Apple silicon refuses to run such code. Returns the files it signed.
adhoc_resign <- function(files, codesign = "/usr/bin/codesign") {
  if (!length(files)) {
    return(character())
  }
  files <- files[macho_filetype(files) %in% c(2L, 6L, 8L)]
  if (!length(files)) {
    return(character())
  }
  info <- file.info(files, extra_cols = FALSE)
  # codesign writes into the file
  .chmod("u+w", files[bitwAnd(as.integer(info$mode), 128L) == 0L], recursive = FALSE)
  for (part in split(files, ceiling(seq_along(files) / 100))) {
    out <- suppressWarnings(system2(codesign, c("--force", "--sign", "-", shQuote(part)),
                                    stdout = TRUE, stderr = TRUE))
    if (!is.null(attr(out, "status"))) {
      stop(sprintf("codesign could not sign ad hoc:\n%s", paste(out, collapse = "\n")), call. = FALSE)
    }
  }
  Sys.chmod(files, as.octmode(info$mode), use_umask = FALSE)
  Sys.setFileTime(files, info$mtime)
  files
}

# `otool <flag>` output for the files, in batches
otool_text <- function(files, flag = "-L", otool = "/usr/bin/otool") {
  errors <- tempfile("otool-")
  on.exit(unlink(errors), add = TRUE)
  out <- character()
  for (part in split(files, ceiling(seq_along(files) / 100))) {
    res <- suppressWarnings(system2(otool, c(flag, shQuote(part)), stdout = TRUE, stderr = errors))
    if (!is.null(attr(res, "status"))) {
      stop(sprintf("otool %s failed:\n%s", flag,
                   paste(readLines(errors, warn = FALSE), collapse = "\n")), call. = FALSE)
    }
    out <- c(out, res)
  }
  out
}

otool_links <- function(files) {
  otool_text(files, "-L")
}

# Each file's own install name (LC_ID_DYLIB, `otool -D`), "" when it has none
# (a bundle or a program). A header is "<file>:" or "<file> (architecture
# <arch>):", for the files given; the line after it, if not a header, is the id.
otool_ids <- function(files) {
  ids <- stats::setNames(rep("", length(files)), files)
  if (!length(files)) {
    return(ids)
  }
  text <- otool_text(files, "-D")
  header_of <- function(line) {
    f <- sub(" [(]architecture [^)]*[)]:$", "", line)
    f <- sub(":$", "", f)
    if (endsWith(line, ":") && f %in% files) f else NA_character_
  }
  current <- NA_character_
  for (line in text) {
    h <- header_of(line)
    if (!is.na(h)) {
      current <- h
    } else if (!is.na(current) && nzchar(trimws(line)) && !nzchar(ids[[current]])) {
      ids[[current]] <- trimws(line)
    }
  }
  ids
}

# `otool -L` text without each file's own install name: otool -L lists a
# dylib's LC_ID_DYLIB first, which names the file itself, not a dependency
drop_own_ids <- function(otool_text, ids) {
  current <- NA_character_
  keep <- logical(length(otool_text))
  for (i in seq_along(otool_text)) {
    line <- otool_text[[i]]
    keep[[i]] <- TRUE
    if (!grepl("^[ \t]", line)) {
      current <- sub(" [(]architecture [^)]*[)]$", "", sub(":$", "", line))
      next
    }
    dep <- sub(" [(]compatibility version .*$", "", sub("^[ \t]+", "", line))
    if (!is.na(current) && current %in% names(ids) && nzchar(ids[[current]]) &&
        identical(dep, ids[[current]])) {
      keep[[i]] <- FALSE
    }
  }
  otool_text[keep]
}

# The link check: every Mach-O file under `dirs`, and the dependencies outside
# the allowlist (link_violations()) for R's framework folder `framework_dir`,
# with the `extra` prefixes allowed too.
# A file's own install name is read with otool -D, so a dylib whose id is not
# its file name (a renamed library) does not count as linking itself.
check_links <- function(dirs, framework_dir, extra = character()) {
  files <- macho_files(dirs)
  if (!length(files)) {
    return(list(files = files, violations = link_violations(character(), framework_dir)))
  }
  text <- drop_own_ids(otool_links(files), otool_ids(files))
  list(files = files, violations = link_violations(text, framework_dir, extra))
}

# ---- For stage check: the entitlements of Python and Node.js (gate h) ----------

# Gate (h): the programs (Mach-O type 2) under `dirs` whose signature lacks
# one of the entitlements `keys`: the keys each lacks, named by the program,
# with the number of programs looked at as attribute "programs". A static
# check, because a runner may not enforce what the entitlements allow.
entitlement_problems <- function(dirs, keys = c("com.apple.security.cs.allow-jit",
                                                "com.apple.security.cs.disable-library-validation"),
                                 codesign = "/usr/bin/codesign") {
  dirs <- dirs[dir.exists(dirs)]
  files <- if (length(dirs)) macho_files(dirs) else character()
  files <- files[macho_filetype(files) %in% 2L]
  lacking <- vapply(files, function(f) paste(setdiff(keys, code_entitlements(f, codesign)), collapse = ", "),
                    character(1))
  out <- lacking[nzchar(lacking)]
  attr(out, "programs") <- length(files)
  out
}

# ---- For stage check: RAVE.app (gate i) -----------------------------------------

# Gate (i): roots/app/RAVE.app (`app_root` is roots/app), which stage app
# builds. Its Info.plist must set NSAppTransportSecurity/NSAllowsLocalNetworking
# to true (App Transport Security: the app's window loads the launcher from
# http://127.0.0.1, without TLS), and `codesign --verify --strict` must pass.
# Returns the problems, one string each (none: character(0)). A static check:
# the app is not started.
app_problems <- function(app_root, plutil = "/usr/bin/plutil", codesign = "/usr/bin/codesign") {
  app <- file.path(app_root, "RAVE.app")
  plist <- file.path(app, "Contents", "Info.plist")
  if (!file.exists(plist)) {
    return(sprintf("No RAVE.app at %s: run stage app first.", app))
  }
  problems <- character()
  ats <- suppressWarnings(system2(
    plutil, c("-extract", "NSAppTransportSecurity.NSAllowsLocalNetworking", "raw", "-o", "-", shQuote(plist)),
    stdout = TRUE, stderr = TRUE
  ))
  if (!is.null(attr(ats, "status")) || !identical(trimws(paste(ats, collapse = "")), "true")) {
    problems <- c(problems, sprintf(
      "%s does not set NSAppTransportSecurity/NSAllowsLocalNetworking to true, which the app needs to load the launcher from http://127.0.0.1 in its window.",
      plist
    ))
  }
  verify <- suppressWarnings(system2(codesign, c("--verify", "--strict", shQuote(app)), stdout = TRUE, stderr = TRUE))
  if (!is.null(attr(verify, "status"))) {
    problems <- c(problems, paste(c(sprintf("codesign --verify --strict fails on %s:", app), verify), collapse = "\n"))
  }
  problems
}

# Copies a folder to `to` (which must not exist) as APFS clones, or as a
# plain copy where cloning is not possible
clone_tree <- function(from, to) {
  if (!dir.exists(from)) {
    stop(sprintf("Missing folder: %s", from), call. = FALSE)
  }
  status <- system2("/bin/cp", c("-cR", shQuote(from), shQuote(to)), stdout = FALSE, stderr = FALSE)
  if (!identical(as.integer(status), 0L)) {
    remove_tree(to)
    status <- system2("/bin/cp", c("-R", shQuote(from), shQuote(to)))
  }
  if (!identical(as.integer(status), 0L)) {
    stop(sprintf("Cannot copy %s to %s", from, to), call. = FALSE)
  }
  invisible(to)
}

# The smoke root, $BUILD/smoke/rave, laid out like /Applications/rave:
# r<x.y> (a real folder: the rave command takes its root from its real path),
# current -> r<x.y>, UserPreferences/shared/data, UserPreferences/shared/users
# (empty, as the postinstall makes it), ExternBin/pandoc, ExternBin/conda (a
# link to `conda_root`, roots/conda: the rave command runs with its Python;
# smoke_snapshot() sees the link, not what is behind it),
# data/{data_dir,raw_dir,bids_dir} and profiles/rave.dcf (the runtime folder
# in $BUILD/smoke/runtime). Nothing in it is made read-only: RAVE copies
# files out of the shared data with file.copy(), which keeps permission bits,
# and then writes into its copies; in a real install those copies belong to
# the account and are writable. smoke_snapshot() finds run-time writes that a
# standard account could not make instead. HOME ("home dir", with a space) is
# next to the smoke root. TMPDIR is a new folder in R's own temporary folder,
# not next to it: R refuses to start when its temporary folder's path has a
# space or a tab, and the smoke folder is in the build folder, whose path may
# have one. Any earlier smoke folder is replaced.
smoke_layout <- function(smoke_dir, build_root, shared_root, pandoc_root, conda_root, r_minor) {
  remove_tree(smoke_dir)
  dir.create(smoke_dir, recursive = TRUE)
  smoke_dir <- normalizePath(smoke_dir)
  root <- file.path(smoke_dir, "rave")
  build <- file.path(root, paste0("r", r_minor))
  shared <- file.path(root, "UserPreferences", "shared", "data")
  dir.create(file.path(root, "UserPreferences", "shared"), recursive = TRUE)
  dir.create(file.path(root, "ExternBin"))
  dir.create(file.path(root, "profiles"))
  clone_tree(build_root, build)
  file.symlink(basename(build), file.path(root, "current"))
  clone_tree(shared_root, shared)
  clone_tree(pandoc_root, file.path(root, "ExternBin", "pandoc"))
  if (!file.symlink(normalizePath(conda_root, mustWork = TRUE), file.path(root, "ExternBin", "conda"))) {
    stop(sprintf("Cannot link %s into the smoke root", conda_root), call. = FALSE)
  }
  data_dirs <- file.path(root, "data", c("data_dir", "raw_dir", "bids_dir"))
  for (d in data_dirs) {
    dir.create(d, recursive = TRUE)
  }
  three_brain <- file.path(shared, "R", "threeBrain")
  dir.create(three_brain, recursive = TRUE, showWarnings = FALSE)
  # Where each account's own settings and cache folders go (the profile's
  # paths/r_user_config and paths/r_user_cache): the postinstall makes it
  users <- file.path(root, "UserPreferences", "shared", "users")
  dir.create(users)
  runtime <- file.path(smoke_dir, "runtime")
  home <- file.path(smoke_dir, "home dir")
  # R's own temporary folder has no space or tab: this R started
  tmp <- tempfile("smoke-tmp-")
  for (d in c(runtime, home, tmp)) {
    dir.create(d)
  }
  profile <- file.path(root, "profiles", "rave.dcf")
  write_installer_profile(profile, root = root,
                          runtime_root = file.path(runtime, "tmp-rave-cache-{user_md5}"))
  list(root = root, build = build, script = file.path(build, "bin", "rave"), profile = profile,
       shared = shared, three_brain = three_brain, users = users, data = data_dirs,
       runtime = runtime, home = home, tmp = tmp)
}

# The admin-controlled part of a smoke root (smoke_layout()), to compare
# before and after the smoke start: every path under the root, links not
# followed, except what every account may write in a real install (the inside
# of the subject data folders, of UserPreferences/shared/data/R/threeBrain,
# and of UserPreferences/shared/users, where the installer's profile keeps
# each account's own RAVE settings and cache: a start writes its settings
# file and its snippet link there) and Finder's .DS_Store files. See
# tree_snapshot().
smoke_snapshot <- function(layout) {
  tree_snapshot(layout$root, skip = c(layout$data, layout$three_brain, layout$users))
}

# The HTTP status code of a URL, straight (no proxy); "000" when nothing answers
http_status <- function(url, timeout = 5) {
  out <- suppressWarnings(system2("/usr/bin/curl", c(
    "--noproxy", shQuote("*"), "--silent", "--output", "/dev/null",
    "--write-out", shQuote("%{http_code}"), "--max-time", as.character(timeout), shQuote(url)
  ), stdout = TRUE, stderr = FALSE))
  out <- out[nzchar(out)]
  if (length(out)) out[[length(out)]] else "000"
}

process_alive <- function(pid) {
  isTRUE(suppressWarnings(tools::pskill(as.integer(pid), 0L)))
}

# A process's descendants, children first
process_descendants <- function(pid) {
  found <- integer()
  queue <- as.integer(pid)
  while (length(queue)) {
    kids <- suppressWarnings(as.integer(system2("/usr/bin/pgrep", c("-P", queue[[1]]),
                                                stdout = TRUE, stderr = FALSE)))
    queue <- queue[-1]
    kids <- setdiff(kids[!is.na(kids)], c(found, pid))
    found <- c(found, kids)
    queue <- c(queue, kids)
  }
  found
}

regex_escape <- function(x) {
  gsub("([][{}()+*^$|\\\\?.])", "\\\\\\1", x)
}

# Stops `pid`, its descendants, and every process whose command line holds
# `pattern` (taken literally), with their descendants: TERM, then KILL after
# `grace` seconds. Returns the process ids it found.
stop_process_tree <- function(pid, pattern = NULL, grace = 10) {
  pids <- c(as.integer(pid), process_descendants(pid))
  if (length(pattern) && nzchar(pattern)) {
    if (nchar(pattern) < 8L) {
      stop("The pattern must be specific: at least 8 characters.", call. = FALSE)
    }
    named <- suppressWarnings(as.integer(system2(
      "/usr/bin/pgrep", c("-f", shQuote(regex_escape(pattern))), stdout = TRUE, stderr = FALSE
    )))
    for (p in named[!is.na(named)]) {
      pids <- c(pids, p, process_descendants(p))
    }
  }
  pids <- unique(pids[!is.na(pids) & pids != Sys.getpid()])
  alive <- pids[vapply(pids, process_alive, logical(1))]
  if (length(alive)) {
    tools::pskill(alive, tools::SIGTERM)
    deadline <- Sys.time() + grace
    repeat {
      alive <- alive[vapply(alive, process_alive, logical(1))]
      if (!length(alive) || Sys.time() > deadline) break
      Sys.sleep(0.2)
    }
    if (length(alive)) {
      tools::pskill(alive, tools::SIGKILL)
    }
  }
  invisible(pids)
}

# The smoke start: runs `<smoke root>/r<x.y>/bin/rave start --no-browser
# --port <port>` in the background, as a fresh account would (clean
# environment, the smoke HOME and TMPDIR, dead proxies), with its output in
# `log`, and polls http://127.0.0.1:<port>/ until it answers 200, the process
# ends, or `timeout` seconds pass. The process, its children and anything
# with the smoke root in its command line are always stopped before this
# returns.
smoke_start <- function(layout, rscript, log, port = 8799L, timeout = 180,
                        user = Sys.info()[["user"]]) {
  port <- as.integer(port)
  url <- sprintf("http://127.0.0.1:%d/", port)
  if (!identical(http_status(url), "000")) {
    stop(sprintf("Something already answers on port %d; the smoke start needs it free.", port),
         call. = FALSE)
  }
  vars <- c(HOME = layout$home, PATH = "/usr/bin:/bin:/usr/sbin:/sbin", TMPDIR = layout$tmp,
            LANG = "en_US.UTF-8", USER = user, LOGNAME = user, RAVE_RSCRIPT = rscript)
  vars[.build_proxy_vars] <- .build_dead_proxy
  pid_file <- file.path(layout$tmp, "smoke.pid")
  unlink(pid_file)
  started <- Sys.time()
  seconds <- function() as.numeric(difftime(Sys.time(), started, units = "secs"))
  system2(
    "/bin/bash",
    c("-c", shQuote('echo "$$" > "$0"; exec "$@"'), shQuote(pid_file),
      "/usr/bin/env", "-i", shQuote(paste0(names(vars), "=", vars)),
      shQuote(layout$script), "start", "--no-browser", "--port", port),
    stdout = log, stderr = log, wait = FALSE
  )
  pid <- NA_integer_
  while (is.na(pid) && seconds() < 30) {
    Sys.sleep(0.1)
    if (file.exists(pid_file)) {
      pid <- suppressWarnings(as.integer(readLines(pid_file, warn = FALSE)[1]))
    }
  }
  on.exit(stop_process_tree(if (is.na(pid)) integer() else pid, pattern = layout$root),
          add = TRUE)
  if (is.na(pid)) {
    stop("The smoke start did not start.", call. = FALSE)
  }
  status <- "000"
  repeat {
    status <- http_status(url)
    if (identical(status, "200") || !process_alive(pid) || seconds() > timeout) break
    Sys.sleep(2)
  }
  list(ok = identical(status, "200"), status = status, seconds = round(seconds()),
       exited = !process_alive(pid), pid = pid, log = log)
}

# ---- For stage buildtools: mac.r-project.org's static libraries ---------------
#
# CRAN's R compiles packages against static libraries in /opt/R/arm64, which
# mac.r-project.org publishes as tarballs per repository (bin/REPOS lists
# them, such as darwin23/arm64; bin/<repository>/PACKAGES is the index).
# These helpers resolve, check and unpack them the way install.libs()
# (https://mac.R-project.org/bin/install.R) does, for the build's oldest
# macOS instead of the running one.

# Darwin's major version for a macOS version: 10.x -> x + 4, 11 to 15 -> 20 to
# 24, 26 -> 25. Other versions are an error, not a guess: this rule does not
# continue (macOS 27.0.1 reports Darwin 27.0.0).
.macos_darwin <- c("11" = 20L, "12" = 21L, "13" = 22L, "14" = 23L, "15" = 24L, "26" = 25L)
macos_darwin_major <- function(version) {
  vapply(version, function(v) {
    parts <- strsplit(v, ".", fixed = TRUE)[[1]]
    if (identical(parts[[1]], "10") && length(parts) >= 2L && grepl("^[0-9]+$", parts[[2]])) {
      return(as.integer(parts[[2]]) + 4L)
    }
    if (parts[[1]] %in% names(.macos_darwin)) {
      return(.macos_darwin[[parts[[1]]]])
    }
    stop(sprintf(paste("Unknown macOS version %s: add its Darwin version to macos_darwin_major()",
                       "in installer/macos/R/helpers.R."), v), call. = FALSE)
  }, integer(1), USE.NAMES = FALSE)
}

# The repository (a line of mac.r-project.org's bin/REPOS, such as
# darwin23/arm64) whose libraries run on `min_macos` and later: the newest
# darwin<N>/<arch> with N at most min_macos's Darwin version, the rule
# install.libs() applies to the running macOS
buildtools_repo <- function(repos_lines, min_macos, arch = "arm64") {
  lines <- trimws(repos_lines)
  lines <- lines[grepl("^darwin[0-9]+/[^/]+$", lines)]
  darwin <- as.integer(sub("^darwin([0-9]+)/.*$", "\\1", lines))
  ok <- sub("^[^/]+/", "", lines) == arch & darwin <= macos_darwin_major(min_macos)
  if (!any(ok)) {
    stop(sprintf("mac.r-project.org has no %s libraries for macOS %s or older; it has: %s",
                 arch, min_macos, paste(lines, collapse = ", ")), call. = FALSE)
  }
  lines[ok][which.max(darwin[ok])]
}

# The libraries `wanted` (names such as hdf5) and their BuiltWith closure in
# a PACKAGES index (`db`, from read.dcf()), resolved as install.libs() does:
# a name is the first record with that Package; BuiltWith lists
# <Package>-<Version> keys (split on spaces and commas), followed until
# nothing new comes; bundles (records with Bundle instead of Package) are
# followed but not installed, and a wanted name is never a bundle. Returns a
# data frame (Package, Version, Binary, SHA256) in install.libs()' order.
buildtools_resolve <- function(db, wanted) {
  field <- function(name) {
    if (name %in% colnames(db)) unname(db[, name]) else rep(NA_character_, nrow(db))
  }
  package <- field("Package")
  version <- field("Version")
  keys <- ifelse(is.na(package), field("Bundle"), paste(package, version, sep = "-"))
  built_with <- field("BuiltWith")
  none <- function(name, needed_by = NULL) {
    stop(sprintf("mac.r-project.org has no library named %s%s", name,
                 if (is.null(needed_by)) "" else sprintf(" (needed by %s)", needed_by)), call. = FALSE)
  }
  rows <- integer()
  for (name in unique(wanted)) {
    i <- which(!is.na(package) & package == name)
    if (!length(i)) none(name)
    rows <- union(rows, i[[1]])
  }
  k <- 1L
  while (k <= length(rows)) {
    deps <- built_with[[rows[[k]]]]
    if (!is.na(deps)) {
      for (dep in strsplit(trimws(deps), "[, ]+")[[1]]) {
        i <- which(!is.na(keys) & keys == dep)
        if (!length(i)) none(dep, keys[[rows[[k]]]])
        rows <- union(rows, i[[1]])
      }
    }
    k <- k + 1L
  }
  rows <- rows[!is.na(package[rows])]
  sha <- trimws(field("Binary-SHA256")[rows])
  bad <- is.na(sha) | !grepl("^[0-9a-f]{64}$", sha)
  if (any(bad)) {
    stop(sprintf("mac.r-project.org gives no Binary-SHA256 for %s", paste(keys[rows][bad], collapse = ", ")),
         call. = FALSE)
  }
  data.frame(Package = package[rows], Version = version[rows], Binary = field("Binary")[rows],
             SHA256 = sha, stringsAsFactors = FALSE)
}

# The entries of a tarball listing (tar -tf) that are neither `prefix`, a
# folder above it, nor inside it. An entry with a ".." part or a leading "/"
# never belongs.
tar_entries_outside <- function(entries, prefix) {
  e <- sub("/+$", "", sub("^[.]/", "", entries))
  parts <- strsplit(prefix, "/", fixed = TRUE)[[1]]
  above <- c("", ".", vapply(seq_along(parts), function(i) paste(parts[seq_len(i)], collapse = "/"), ""))
  ok <- e %in% above | startsWith(e, paste0(prefix, "/"))
  dotdot <- vapply(strsplit(e, "/", fixed = TRUE), function(p) any(p == ".."), logical(1))
  entries[!ok | dotdot | startsWith(entries, "/")]
}

# Unpacks library tarballs (each holding opt/R/arm64/...) into `root`, which
# then holds what goes into /opt/R/arm64. Every listing is checked first
# (tar_entries_outside()); only then is `root` made again from scratch. tar
# restores no owner, extended attributes, ACLs or file flags (bsdtar restores
# extended attributes by default, even for a user other than root), and
# AppleDouble files (._*) are dropped.
buildtools_unpack <- function(tarballs, root, prefix = "opt/R/arm64") {
  for (tarball in tarballs) {
    entries <- suppressWarnings(system2("/usr/bin/tar", c("-tf", shQuote(tarball)), stdout = TRUE, stderr = TRUE))
    if (!is.null(attr(entries, "status"))) {
      stop(sprintf("Cannot list %s:\n%s", tarball, paste(entries, collapse = "\n")), call. = FALSE)
    }
    outside <- tar_entries_outside(entries, prefix)
    if (length(outside)) {
      stop(sprintf("%s has entries outside %s: %s", basename(tarball), prefix,
                   paste(outside, collapse = ", ")), call. = FALSE)
    }
  }
  work <- paste0(root, ".unpack")
  remove_tree(work)
  dir.create(work, recursive = TRUE)
  on.exit(remove_tree(work), add = TRUE)
  for (tarball in tarballs) {
    status <- system2("/usr/bin/tar", c("-x", "--no-same-owner", "--no-xattrs", "--no-acls", "--no-fflags",
                                        "--no-mac-metadata", "-f", shQuote(tarball), "-C", shQuote(work)))
    if (!identical(as.integer(status), 0L)) {
      stop(sprintf("Cannot unpack %s", tarball), call. = FALSE)
    }
  }
  unlink(list.files(work, pattern = "^[.]_", recursive = TRUE, all.files = TRUE, full.names = TRUE))
  remove_tree(root)
  unpacked <- file.path(work, prefix)
  if (dir.exists(unpacked)) {
    if (!file.rename(unpacked, root)) {
      stop(sprintf("Cannot move %s to %s", unpacked, root), call. = FALSE)
    }
  } else {
    dir.create(root, recursive = TRUE)
  }
  invisible(root)
}

# Whether a pkg passes the checks stage r applies to CRAN's R pkg: signed with
# a Developer ID Installer certificate that Apple issued (pkgutil
# --check-signature), and accepted by Gatekeeper for installing (spctl
# --assess --type install), which is asked only when the signature passes.
# Returns ok, signer (NA when there is none), reason (why not ok) and log
# (what the tools printed).
pkg_signature_check <- function(pkg, pkgutil = "/usr/sbin/pkgutil", spctl = "/usr/sbin/spctl") {
  run <- function(cmd, args) {
    out <- suppressWarnings(system2(cmd, args, stdout = TRUE, stderr = TRUE))
    status <- attr(out, "status")
    list(out = as.character(out), status = if (is.null(status)) 0L else as.integer(status))
  }
  sig <- run(pkgutil, c("--check-signature", shQuote(pkg)))
  log <- c("== pkgutil --check-signature", sig$out)
  result <- function(ok, reason, signer = NA_character_) {
    list(ok = ok, signer = signer, reason = reason, log = log)
  }
  if (sig$status != 0L ||
      !any(grepl("Status: signed by a developer certificate issued by Apple", sig$out, fixed = TRUE))) {
    return(result(FALSE, sprintf("%s is not signed by a developer certificate issued by Apple.", basename(pkg))))
  }
  first <- grep("^[[:space:]]*1[.][[:space:]]*Developer ID Installer: ", sig$out, value = TRUE)
  if (!length(first)) {
    return(result(FALSE, sprintf("%s is not signed with a Developer ID Installer certificate.", basename(pkg))))
  }
  signer <- sub("^[[:space:]]*1[.][[:space:]]*", "", first[[1]])
  gatekeeper <- run(spctl, c("--assess", "--type", "install", "-vv", shQuote(pkg)))
  log <- c(log, "== spctl --assess --type install", gatekeeper$out)
  if (gatekeeper$status != 0L) {
    return(result(FALSE, sprintf("Gatekeeper does not accept %s for installing (spctl --assess --type install).",
                                 basename(pkg)), signer))
  }
  result(TRUE, "", signer)
}

# ---- For stage sign, and the check stage pkg makes before it signs ---------------
#
# Apple notarizes a pkg only when every Mach-O file in it is signed with a
# Developer ID and a secure timestamp, programs with the hardened runtime.
# Stage sign signs every Mach-O file of the roots that is not signed so yet,
# and RAVE.app as a bundle; stage pkg checks the same before it signs the
# product. The identity "-" signs ad hoc, with the hardened runtime and no
# timestamp: for tests only, as Apple does not notarize ad hoc signatures.

# What `codesign -dvvv <path>` printed (stdout and stderr together), parsed:
# signed (it has a CodeDirectory line), flags (the CodeDirectory's flags,
# such as "adhoc", "linker-signed" and "runtime"), authority (the first
# Authority line, "" for none), timestamp (TRUE for a secure timestamp, a
# "Timestamp=" line; an unstamped signature has "Signed Time=" instead) and
# format
codesign_details <- function(text) {
  text <- as.character(text)
  first <- function(prefix) {
    hit <- text[startsWith(text, prefix)]
    if (length(hit)) substring(hit[[1]], nchar(prefix) + 1L) else ""
  }
  cd <- first("CodeDirectory ")
  flags <- character()
  if (nzchar(cd)) {
    m <- regmatches(cd, regexec("flags=0x[0-9a-fA-F]+[(]([^)]*)[)]", cd))[[1]]
    if (length(m) == 2L && nzchar(m[[2]])) {
      flags <- strsplit(m[[2]], ",", fixed = TRUE)[[1]]
    }
  }
  list(signed = nzchar(cd), flags = flags, authority = first("Authority="),
       timestamp = any(startsWith(text, "Timestamp=")), format = first("Format="))
}

# Whether codesign_details() describe code signed as stage sign signs it for
# `identity`: a Developer ID Application signature with a secure timestamp
# and the hardened runtime, which Apple notarizes (pandoc's own signature is
# one); with identity "-" (tests), also an ad hoc signature with the
# hardened runtime, but not the linker's
signature_ready <- function(details, identity) {
  if (!isTRUE(details$signed) || !("runtime" %in% details$flags)) {
    return(FALSE)
  }
  if (startsWith(details$authority, "Developer ID Application: ") && isTRUE(details$timestamp) &&
      !("adhoc" %in% details$flags)) {
    return(TRUE)
  }
  identical(identity, "-") && "adhoc" %in% details$flags && !("linker-signed" %in% details$flags)
}

# codesign's arguments to sign with `identity`: --force, the hardened
# runtime, and a secure timestamp (codesign asks timestamp.apple.com for it)
# with the keychain that holds the identity; ad hoc ("-"): no timestamp and
# no keychain
codesign_sign_args <- function(identity, keychain = "") {
  args <- c("--force", "--sign", shQuote(identity), "--options", "runtime")
  if (identical(identity, "-")) {
    return(c(args, "--timestamp=none"))
  }
  c(args, "--timestamp", if (nzchar(keychain)) c("--keychain", shQuote(keychain)))
}

.code_dirs <- function(dirs, pattern) {
  dirs <- dirs[dir.exists(dirs)]
  found <- as.character(unlist(lapply(dirs, list.dirs, recursive = TRUE, full.names = TRUE), use.names = FALSE))
  sort(found[grepl(pattern, basename(found), ignore.case = TRUE)], method = "radix")
}

# Bundles (folders macOS treats as one piece of code) under `dirs`
code_bundles <- function(dirs) {
  .code_dirs(dirs, "[.](app|framework|bundle|plugin|xpc|appex|kext)$")
}

# Debug-symbol folders (*.dSYM) under `dirs`. Their DWARF files are Mach-O
# files that codesign signs only as plain files, with the signature in
# extended attributes, which the pkg's payload leaves out.
debug_symbol_folders <- function(dirs) {
  .code_dirs(dirs, "[.]dSYM$")
}

# The roots whose Mach-O files stage sign signs one by one (RAVE.app, in
# roots/app, is signed as a bundle)
.signed_file_roots <- c("build", "shared", "pandoc", "buildtools", "conda", "nodejs", "caddy")

# The entitlements stage sign signs the programs (Mach-O type 2) of a root
# with, files in installer/macos/entitlements: conda's programs get
# conda.plist; Node.js's node gets node.plist, and keeps the Node.js
# project's own signature when that is ready and carries every entitlement of
# node.plist. Other roots' programs, and every library and bundle, get none.
.root_entitlements <- c(conda = "conda.plist", nodejs = "node.plist")

.default_entitlements_dir <- function() {
  file.path(Sys.getenv("RAVE_BUILD_INSTALLER"), "entitlements")
}

# What stage sign signs, under a build's `roots`: every Mach-O file of the
# roots build, shared, pandoc, buildtools, conda, nodejs and caddy except object
# files (codesign cannot sign them, and Apple does not ask for them to be
# signed), and roots/app/RAVE.app as a bundle (last)
signing_targets <- function(roots) {
  dirs <- file.path(roots, .signed_file_roots)
  files <- macho_files(dirs[dir.exists(dirs)])
  files <- files[!(macho_filetype(files) %in% 1L)]
  app <- file.path(roots, "app", "RAVE.app")
  c(files, if (dir.exists(app)) normalizePath(app))
}

# For each of `targets` (signing_targets() of `roots`), the entitlements file
# it is signed with (.root_entitlements, in `entitlements_dir`), "" for none
target_entitlements <- function(targets, roots, entitlements_dir) {
  out <- rep("", length(targets))
  is_file <- !dir.exists(targets)
  type <- rep(NA_integer_, length(targets))
  type[is_file] <- macho_filetype(targets[is_file])
  for (root in names(.root_entitlements)) {
    base <- paste0(normalizePath(file.path(roots, root), mustWork = FALSE), "/")
    out[type %in% 2L & startsWith(targets, base)] <- file.path(entitlements_dir, .root_entitlements[[root]])
  }
  out
}

# The keys set to <true/> in a property list's XML: an entitlements file, or
# what `codesign -d --entitlements - --xml` prints
entitlement_keys <- function(xml) {
  text <- gsub("(?s)<!--.*?-->", "", paste(xml, collapse = "\n"), perl = TRUE)
  hits <- regmatches(text, gregexpr("<key>[^<]*</key>\\s*<true\\s*/>", text, perl = TRUE))[[1]]
  sort(unique(sub("^<key>([^<]*)</key>[\\s\\S]*$", "\\1", hits, perl = TRUE)), method = "radix")
}

# The keys an entitlements file sets to true
.entitlements_file_keys <- function(path) {
  if (!file.exists(path)) {
    stop(sprintf("Cannot read the entitlements %s", path), call. = FALSE)
  }
  entitlement_keys(readLines(path, warn = FALSE))
}

# The entitlements set to true in the signature of `path`
code_entitlements <- function(path, codesign = "/usr/bin/codesign") {
  out <- suppressWarnings(system2(codesign, c("-d", "--entitlements", "-", "--xml", shQuote(path)),
                                  stdout = TRUE, stderr = FALSE))
  entitlement_keys(out)
}

# The signing targets that are not signed as stage sign signs them for
# `identity` (signature_ready()), whose signature `codesign --verify
# --strict` rejects, or that lack an entitlement their entitlements file
# (target_entitlements()) sets
roots_needing_signature <- function(roots, identity, codesign = "/usr/bin/codesign",
                                    entitlements_dir = .default_entitlements_dir()) {
  targets <- signing_targets(roots)
  wanted <- target_entitlements(targets, roots, entitlements_dir)
  keys <- lapply(stats::setNames(nm = unique(wanted[nzchar(wanted)])), .entitlements_file_keys)
  ready <- vapply(seq_along(targets), function(i) {
    path <- targets[[i]]
    info <- suppressWarnings(system2(codesign, c("-dvvv", shQuote(path)), stdout = TRUE, stderr = TRUE))
    signature_ready(codesign_details(info), identity) &&
      identical(as.integer(system2(codesign, c("--verify", "--strict", shQuote(path)),
                                   stdout = FALSE, stderr = FALSE)), 0L) &&
      (!nzchar(wanted[[i]]) || all(keys[[wanted[[i]]]] %in% code_entitlements(path, codesign)))
  }, logical(1))
  targets[!ready]
}

# Seconds to wait before trying a call to Apple's services again, times the
# tries so far: RAVE_BUILD_RETRY_WAIT (default 30; the tests set 0)
build_retry_wait <- function() {
  wait <- suppressWarnings(as.numeric(Sys.getenv("RAVE_BUILD_RETRY_WAIT", "30")))
  if (length(wait) != 1L || is.na(wait) || wait < 0) 30 else wait
}

# Stage sign's work on a build's `roots`:
#   1. stops when a root other than app holds a bundle: its files would be
#      signed one by one, which leaves the bundle itself unsigned
#   2. removes the debug-symbol folders (debug_symbol_folders())
#   3. signs every target that needs it (roots_needing_signature()), files in
#      batches and RAVE.app as a bundle, with codesign_sign_args() and, for
#      programs under conda and nodejs, their entitlements
#      (target_entitlements(), files in `entitlements_dir`)
#   4. checks every target again
# codesign signs with HOME set to `home`, the HOME of the account that runs
# build.sh (the steps' own HOME has no keychains, and codesign looks up the
# certificates between the identity and Apple's root in the keychains of
# HOME); "" leaves HOME as it is. A batch that fails is signed again, up to
# `tries` times in all (--force makes that safe): Apple's timestamp service
# can fail for a moment. Returns the targets, the ones it signed, and the
# folders it removed (full paths).
sign_roots <- function(roots, identity, keychain = "", codesign = "/usr/bin/codesign",
                       home = Sys.getenv("RAVE_BUILD_USER_HOME"), tries = 3L, retry_wait = build_retry_wait(),
                       entitlements_dir = .default_entitlements_dir()) {
  file_roots <- file.path(roots, .signed_file_roots)
  bundles <- code_bundles(file_roots)
  if (length(bundles)) {
    stop(sprintf(paste(
      "Stage sign signs RAVE.app as a bundle, but no other bundle; these would be left unsigned:",
      "%s"), paste(bundles, collapse = ", ")), call. = FALSE)
  }
  removed <- debug_symbol_folders(file_roots)
  for (d in removed) {
    remove_tree(d)
  }
  needed <- roots_needing_signature(roots, identity, codesign, entitlements_dir)
  args <- codesign_sign_args(identity, keychain)
  where <- if (nzchar(keychain)) {
    sprintf(" (keychain %s; RAVE_SIGN_KEYCHAIN names the keychain that holds the identity)", keychain)
  } else {
    ""
  }
  app <- if (dir.exists(file.path(roots, "app", "RAVE.app"))) normalizePath(file.path(roots, "app", "RAVE.app")) else ""
  files <- needed[needed != app]
  wanted <- target_entitlements(files, roots, entitlements_dir)
  # Batches of up to 50 files that are signed with the same entitlements
  batches <- list()
  for (entitlements in unique(wanted)) {
    group <- files[wanted == entitlements]
    extra <- if (nzchar(entitlements)) c("--entitlements", shQuote(entitlements)) else character()
    for (part in split(group, ceiling(seq_along(group) / 50))) {
      batches[[length(batches) + 1L]] <- list(files = part, extra = extra)
    }
  }
  if (app %in% needed) {
    batches[[length(batches) + 1L]] <- list(files = app, extra = character())
  }
  env <- if (nzchar(home)) paste0("HOME=", shQuote(home)) else character()
  for (batch in batches) {
    attempt <- 1L
    repeat {
      out <- suppressWarnings(system2(codesign, c(args, batch$extra, shQuote(batch$files)), stdout = TRUE,
                                      stderr = TRUE, env = env))
      if (is.null(attr(out, "status"))) {
        break
      }
      if (attempt >= tries) {
        stop(sprintf("codesign could not sign with %s%s (tried %d times):\n%s", identity, where, tries,
                     paste(out, collapse = "\n")), call. = FALSE)
      }
      attempt <- attempt + 1L
      build_say(paste(out, collapse = "\n"))
      build_say(sprintf("codesign failed; trying again (%d of %d).", attempt, tries))
      Sys.sleep(retry_wait * (attempt - 1L))
    }
  }
  left <- roots_needing_signature(roots, identity, codesign, entitlements_dir)
  if (length(left)) {
    stop(sprintf("After signing, these are still not signed as they should be: %s",
                 paste(left, collapse = ", ")), call. = FALSE)
  }
  list(targets = signing_targets(roots), signed = needed, removed = removed)
}

# Why stage pkg must not sign the product yet ("" when it may): stage sign
# signed the roots, every target is still signed as it signs them, and stage
# check passed after it
pkg_signing_problem <- function(build_dir, codesign = "/usr/bin/codesign") {
  state <- build_state_read(build_dir)
  fact <- function(name) if (name %in% names(state)) state[[name]] else ""
  if (!identical(fact("Signed"), "true")) {
    return("The roots are not signed: run stage sign (without --no-sign), then stage check again.")
  }
  left <- roots_needing_signature(file.path(build_dir, "roots"), fact("SignIdentity"), codesign)
  if (length(left)) {
    first <- sub(paste0(normalizePath(build_dir), "/"), "", left[[1]], fixed = TRUE)
    return(sprintf(paste(
      "%d of the roots' Mach-O files and bundles are not signed as stage sign signs them, for example",
      "%s: run stage sign again, then stage check again."), length(left), first))
  }
  signed_at <- suppressWarnings(as.numeric(fact("SignedAt")))
  checked_at <- suppressWarnings(as.numeric(fact("CheckedAt")))
  if (is.na(signed_at) || is.na(checked_at) || checked_at < signed_at) {
    return("Stage check has not passed since stage sign: run stage check again.")
  }
  ""
}

# ---- For stage pkg: the Distribution and the Installer screens -----------------

.distribution_outline_re <- "(?s)<choices-outline\\b.*?</choices-outline>"
.distribution_choice_re <- "(?s)<choice\\b(?:[^>]*/>|[^>]*[^/]>.*?</choice>)"

# The top-level pkg-refs of a product's Distribution (those outside choices,
# in document order, each verbatim with its first line indented by 4 spaces)
# and the component file each names (#file), by pkg-ref id. Comments, the
# choices-outline and the choices are dropped first, so the outline may have
# any shape: a product made by productbuild --package (gfortran's) has a
# "default" line around its component's line.
distribution_pkg_refs <- function(text) {
  text <- gsub("(?s)<!--.*?-->", "", paste(text, collapse = "\n"), perl = TRUE)
  text <- gsub(.distribution_choice_re, "", sub(.distribution_outline_re, "", text, perl = TRUE), perl = TRUE)
  refs <- regmatches(text, gregexpr("(?s)<pkg-ref\\b(?:[^>]*/>|[^>]*[^/]>.*?</pkg-ref>)", text, perl = TRUE))[[1]]
  files <- character()
  for (r in refs) {
    m <- regmatches(r, regexec('^<pkg-ref\\b[^>]*\\bid="([^"]*)"[^>]*>\\s*#([^<]*?)\\s*</pkg-ref>$', r,
                               perl = TRUE))[[1]]
    if (length(m) == 3L) {
      files[[m[[2]]]] <- utils::URLdecode(m[[3]])
    }
  }
  list(pkg_refs = paste0("    ", refs), files = files)
}

# The parts of a product's Distribution that another Distribution can take
# over verbatim: the choices-outline lines; the choices (id, text, and the ids
# of the pkg-refs inside); and distribution_pkg_refs(). Comments are dropped
# first. Each part keeps its inner lines as they are, its first line indented
# to its level. Nested choices (outline lines with lines inside) are not
# handled, because the outline lines are copied one by one.
distribution_parts <- function(text) {
  text <- gsub("(?s)<!--.*?-->", "", paste(text, collapse = "\n"), perl = TRUE)
  outline <- regmatches(text, regexpr(.distribution_outline_re, text, perl = TRUE))
  if (length(outline) != 1L) {
    stop("The Distribution has no choices-outline.", call. = FALSE)
  }
  if (grepl("<line\\b[^>]*[^/]>", outline, perl = TRUE)) {
    stop("The Distribution has nested choices, which the build does not handle.", call. = FALSE)
  }
  lines <- regmatches(outline, gregexpr("<line\\b[^>]*/>", outline, perl = TRUE))[[1]]
  rest <- sub(.distribution_outline_re, "", text, perl = TRUE)
  id_of <- function(tag) sub('^.*\\bid="([^"]*)".*$', "\\1", tag)
  choices <- lapply(regmatches(rest, gregexpr(.distribution_choice_re, rest, perl = TRUE))[[1]], function(ct) {
    open <- regmatches(ct, regexpr("<choice\\b[^>]*>", ct, perl = TRUE))
    refs <- regmatches(ct, gregexpr("<pkg-ref\\b[^>]*>", ct, perl = TRUE))[[1]]
    list(id = id_of(open), text = paste0("    ", ct), refs = id_of(refs))
  })
  c(list(outline = paste0("        ", lines), choices = choices), distribution_pkg_refs(rest))
}

# Sets attributes in a choice's opening tag: one already there gets the new
# value, the others are added at the tag's end
set_choice_attributes <- function(text, attrs) {
  m <- regexpr("<choice\\b[^>]*>", text, perl = TRUE)
  if (m < 0L) {
    stop("Not a choice: ", text, call. = FALSE)
  }
  open <- regmatches(text, m)
  closing <- if (endsWith(open, "/>")) "/>" else ">"
  body <- sub("/?>$", "", open)
  for (name in names(attrs)) {
    pattern <- sprintf('\\s%s="[^"]*"', name)
    value <- sprintf(' %s="%s"', name, attrs[[name]])
    body <- if (grepl(pattern, body, perl = TRUE)) sub(pattern, value, body, perl = TRUE) else paste0(body, value)
  }
  regmatches(text, m) <- paste0(body, closing)
  text
}

# The product's Distribution (lines): `template` (Distribution.xml.in) filled
# with `values` (plain text, escaped here) and with the outline lines,
# choices and pkg-refs of CRAN's Distribution (`cran`). The choice holding a
# component file in `required` cannot be unticked; one holding a file in
# `unticked` starts unticked; CRAN's other choices stay as CRAN made them.
# `extra`, distribution_pkg_refs() of another product (gfortran's), puts that
# product's components in the libraries' choice, ticked with it, and its
# pkg-refs at the end. Component file names must be unique.
build_distribution <- function(template, cran, values, required = character(), unticked = character(),
                               extra = NULL) {
  parts <- distribution_parts(cran)
  choice_files <- lapply(parts$choices, function(ch) unname(parts$files[intersect(ch$refs, names(parts$files))]))
  for (file in c(required, unticked)) {
    if (!any(vapply(choice_files, function(x) file %in% x, logical(1)))) {
      stop(sprintf("CRAN's Distribution has no choice for %s", file), call. = FALSE)
    }
  }
  choices <- vapply(seq_along(parts$choices), function(i) {
    text <- parts$choices[[i]]$text
    if (any(choice_files[[i]] %in% required)) {
      text <- set_choice_attributes(text, c(start_selected = "true", selected = "true",
                                            start_enabled = "false", enabled = "false"))
    } else if (any(choice_files[[i]] %in% unticked)) {
      text <- set_choice_attributes(text, c(start_selected = "false"))
    }
    text
  }, character(1))
  fragments <- list(
    CRAN_LINES = paste(parts$outline, collapse = "\n"),
    CRAN_CHOICES = paste(choices, collapse = "\n"),
    CRAN_PKG_REFS = paste(parts$pkg_refs, collapse = "\n"),
    BUILDTOOLS_EXTRA_REFS = if (is.null(extra)) "" else {
      paste(sprintf('        <pkg-ref id="%s"/>', names(extra$files)), collapse = "\n")
    },
    BUILDTOOLS_EXTRA_PKG_REFS = if (is.null(extra)) "" else paste(extra$pkg_refs, collapse = "\n")
  )
  both <- intersect(names(values), names(fragments))
  if (length(both)) {
    stop(sprintf("Given as a value and as a fragment: %s", paste(both, collapse = ", ")), call. = FALSE)
  }
  escaped <- lapply(values, function(v) html_escape(paste(as.character(unlist(v)), collapse = ", ")))
  text <- paste(fill_template(template, c(escaped, fragments)), collapse = "\n")
  files <- sub("^>#(.*)</pkg-ref>$", "\\1", regmatches(text, gregexpr(">#[^<]+</pkg-ref>", text))[[1]])
  clash <- unique(files[duplicated(files)])
  if (length(clash)) {
    stop(sprintf("Two components are named %s", paste(clash, collapse = ", ")), call. = FALSE)
  }
  strsplit(text, "\n", fixed = TRUE)[[1]]
}

# CRAN's components in its expanded R pkg (`dir`, from pkgutil --expand): for
# each <file>.pkg folder, its identifier and install location (PackageInfo),
# whether its payload writes under /opt (the install location plus each Bom
# path), and whether it is the R framework (an identifier ending in .R.fw.pkg,
# as stage r finds it). Exactly one must be the framework.
cran_components <- function(dir) {
  files <- sort(list.files(dir, pattern = "[.]pkg$"), method = "radix")
  files <- files[dir.exists(file.path(dir, files))]
  rows <- lapply(files, function(file) {
    info <- paste(readLines(file.path(dir, file, "PackageInfo"), warn = FALSE), collapse = "\n")
    tag <- regmatches(info, regexpr("<pkg-info\\b[^>]*>", info, perl = TRUE))
    attr_of <- function(name) {
      m <- regmatches(tag, regexec(sprintf('\\s%s="([^"]*)"', name), tag, perl = TRUE))[[1]]
      if (length(m) == 2L) m[[2]] else NA_character_
    }
    paths <- system2("/usr/bin/lsbom", c("-s", shQuote(file.path(dir, file, "Bom"))), stdout = TRUE)
    location <- sub("/+$", "", attr_of("install-location"))
    full <- paste0(location, sub("^[.]", "", paths))
    identifier <- attr_of("identifier")
    data.frame(file = file, identifier = identifier, location = attr_of("install-location"),
               opt = any(full == "/opt" | startsWith(full, "/opt/")),
               framework = grepl("[.]R[.]fw[.]pkg$", identifier), stringsAsFactors = FALSE)
  })
  out <- do.call(rbind, rows)
  n <- if (is.null(out)) 0L else sum(out$framework)
  if (n != 1L) {
    stop(sprintf("Expected one R framework component in %s, found %d", dir, n), call. = FALSE)
  }
  out
}

# One table row of the License screen per package
license_rows_html <- function(licenses) {
  e <- function(x) html_escape(as.character(x))
  sprintf("<tr><td>%s</td><td>%s</td><td>%s</td><td>%s</td></tr>",
          e(licenses$Package), e(licenses$Version), e(licenses$License), e(licenses$Repository))
}

# One table row of the License screen per record of the Python LOCK
# (python_lock()): environment, package, version, license, repository
python_license_rows_html <- function(lock) {
  e <- function(x) html_escape(as.character(x))
  sprintf("<tr><td>%s</td><td>%s</td><td>%s</td><td>%s</td><td>%s</td></tr>",
          e(lock$Environment), e(lock$Package), e(lock$Version), e(lock$License), e(lock$Repository))
}

# The description of the "Libraries for compiling" choice; `gfortran` is the
# name of gfortran's pkg, or NA when it is left out
buildtools_description <- function(libraries, gfortran) {
  fortran <- if (is.na(gfortran)) {
    "GNU Fortran is not included."
  } else {
    sprintf("GNU Fortran, from mac.r-project.org's %s, in /opt/gfortran.", gfortran)
  }
  paste(sprintf("Static libraries for compiling R packages from source, from mac.r-project.org, in /opt/R/arm64: %s.",
                paste(libraries, collapse = ", ")),
        fortran, "Compiling also needs Apple's Command Line Tools (xcode-select --install).")
}

# The License screen's part on GNU Fortran (HTML); `pkg` as above
gfortran_license_html <- function(pkg) {
  if (is.na(pkg)) {
    return(paste("<p>GNU Fortran is not part of this installer. Compiling R packages with Fortran code",
                 "needs it: see <code>https://mac.r-project.org/tools/</code>.</p>"))
  }
  source <- if (grepl("^gfortran-[0-9]+[.]", pkg)) {
    sprintf("https://github.com/R-macos/gcc-%s-branch", sub("^gfortran-([0-9]+)[.].*$", "\\1", pkg))
  } else {
    "https://github.com/R-macos"
  }
  paste0(
    "<h2>GNU Fortran (optional, with the libraries for compiling)</h2>\n",
    sprintf(paste("<p>mac.r-project.org's GNU Fortran installer, <code>%s</code>, unchanged. GNU Fortran is",
                  "under the GNU General Public License, version 3 or later; its runtime libraries are under",
                  "the same license with the GCC Runtime Library Exception. Source: <code>%s</code>.</p>"),
            html_escape(pkg), source)
  )
}

# Fills the Installer screens (welcome, readme, license and conclusion .html
# in `template_dir`) into `out_dir`: `values` are plain text (escaped here),
# `fragments` are HTML (put in as they are). Returns the paths written.
build_resources <- function(template_dir, out_dir, values, fragments = character()) {
  both <- intersect(names(values), names(fragments))
  if (length(both)) {
    stop(sprintf("Given as a value and as a fragment: %s", paste(both, collapse = ", ")), call. = FALSE)
  }
  escaped <- lapply(values, function(v) html_escape(paste(as.character(unlist(v)), collapse = ", ")))
  all <- c(escaped, as.list(fragments))
  dir.create(out_dir, recursive = TRUE, showWarnings = FALSE)
  files <- c("welcome.html", "readme.html", "license.html", "conclusion.html")
  paths <- file.path(out_dir, files)
  for (i in seq_along(files)) {
    text <- fill_template(readLines(file.path(template_dir, files[[i]]), warn = FALSE), all)
    writeLines(text, paths[[i]])
  }
  invisible(paths)
}

# Writes the product's Distribution (out_dir/Distribution) and screens
# (out_dir/resources) for build `build_id`, from the build's state and
# library, the Python LOCK (roots/conda/LOCK), Node.js's LICENSE
# (roots/nodejs/LICENSE), Caddy's (roots/caddy/LICENSE), the checkout's
# LICENSE.md and common_license()s, CRAN's expanded R pkg
# (`cran_dir`) and gfortran's expanded pkg (`gfortran_dir`, NA when stage
# buildtools left it out). Returns cran_components(cran_dir), for the log.
write_pkg_documents <- function(build_dir, installer, checkout, build_id, cran_dir, gfortran_dir, out_dir) {
  facts <- build_state_need(build_state_read(build_dir), c(
    "RVersion", "RMinor", "MinMacOS", "PandocVersion", "PipelinesCommit", "GistsCommit", "Templates",
    "BuildtoolsRepo", "BuildtoolsLibraries", "Gfortran", "PythonVersion", "MiniforgeVersion", "NodeVersion",
    "CaddyVersion"
  ))
  split <- function(x) {
    items <- trimws(strsplit(x, ",", fixed = TRUE)[[1]])
    items[nzchar(items)]
  }
  gfortran <- if (identical(facts[["Gfortran"]], "none")) NA_character_ else facts[["Gfortran"]]
  if (is.na(gfortran) != is.na(gfortran_dir)) {
    stop("Stage buildtools recorded gfortran as ", facts[["Gfortran"]], ", but its pkg was ",
         if (is.na(gfortran_dir)) "not given." else "given.", call. = FALSE)
  }
  lib <- file.path(build_dir, "roots", "build", "library")
  licenses <- package_licenses(lib)
  python_lock <- as.data.frame(read.dcf(file.path(build_dir, "roots", "conda", "LOCK")), stringsAsFactors = FALSE)
  libraries <- split(facts[["BuildtoolsLibraries"]])
  text <- function(...) html_escape(paste(readLines(file.path(...), warn = FALSE), collapse = "\n"))
  values <- list(
    BUILD_ID = build_id, R_VERSION = facts[["RVersion"]], R_MINOR = facts[["RMinor"]],
    MIN_MACOS = facts[["MinMacOS"]], TEMPLATES = split(facts[["Templates"]]),
    PANDOC_VERSION = facts[["PandocVersion"]], PACKAGE_COUNT = nrow(licenses),
    PYTHON_VERSION = facts[["PythonVersion"]], NODE_VERSION = facts[["NodeVersion"]],
    CADDY_VERSION = facts[["CaddyVersion"]],
    BUILDTOOLS_DESCRIPTION = buildtools_description(libraries, gfortran)
  )
  components <- cran_components(cran_dir)
  extra <- if (is.na(gfortran_dir)) {
    NULL
  } else {
    distribution_pkg_refs(readLines(file.path(gfortran_dir, "Distribution"), warn = FALSE))
  }
  distribution <- build_distribution(
    readLines(file.path(installer, "Distribution.xml.in"), warn = FALSE),
    readLines(file.path(cran_dir, "Distribution"), warn = FALSE), values,
    required = components$file[components$framework], unticked = components$file[components$opt],
    extra = extra
  )
  dir.create(out_dir, recursive = TRUE, showWarnings = FALSE)
  writeLines(distribution, file.path(out_dir, "Distribution"))
  screens <- c(values[c("BUILD_ID", "R_VERSION", "R_MINOR", "TEMPLATES", "PANDOC_VERSION", "PACKAGE_COUNT",
                        "PYTHON_VERSION", "NODE_VERSION", "CADDY_VERSION")], list(
    RAVEMANAGER_VERSION = read.dcf(file.path(lib, "ravemanager", "DESCRIPTION"), fields = "Version")[1, 1],
    PIPELINES_COMMIT = facts[["PipelinesCommit"]], GISTS_COMMIT = facts[["GistsCommit"]],
    BUILDTOOLS_REPO = facts[["BuildtoolsRepo"]], BUILDTOOLS_LIBRARIES = libraries,
    MINIFORGE_VERSION = facts[["MiniforgeVersion"]], PYTHON_PACKAGE_COUNT = nrow(python_lock)
  ))
  build_resources(file.path(installer, "resources"), file.path(out_dir, "resources"), screens, c(
    PACKAGE_ROWS = paste(license_rows_html(licenses), collapse = "\n"),
    RAVEMANAGER_LICENSE = text(checkout, "LICENSE.md"),
    GFORTRAN_HTML = gfortran_license_html(gfortran),
    PYTHON_PACKAGE_ROWS = paste(python_license_rows_html(python_lock), collapse = "\n"),
    NODE_LICENSE = text(build_dir, "roots", "nodejs", "LICENSE"),
    CADDY_LICENSE = text(build_dir, "roots", "caddy", "LICENSE"),
    FREESURFER_LICENSE = text(common_license(checkout, "FreeSurfer")),
    GPL_LICENSE = text(common_license(checkout, "GPL-3.0"))
  ))
  invisible(components)
}

# ---- Stages python and nodejs, and the CI cache -------------------------------------

# A new, empty folder (mode 755) in `parent` whose path has exactly as many
# bytes as `final`: <parent>/<prefix><random letters and digits>, at least 6 of
# them. Stage python installs conda there, then replaces the folder's path
# with `final` in every file (rewrite_prefix()), which keeps every file's
# length.
same_length_stage <- function(final, parent = "/private/tmp", prefix = "rave-conda-") {
  base <- paste0(sub("/+$", "", parent), "/", prefix)
  n <- nchar(final, type = "bytes") - nchar(base, type = "bytes")
  if (n < 6L) {
    stop(sprintf("%s is too short for a stage folder in %s: %d more characters are needed.",
                 final, parent, 6L - n), call. = FALSE)
  }
  chars <- c(letters, LETTERS, 0:9)
  for (try in seq_len(10L)) {
    stage <- paste0(base, paste(sample(chars, n, replace = TRUE), collapse = ""))
    if (!file.exists(stage) && dir.create(stage, showWarnings = FALSE)) {
      Sys.chmod(stage, "755", use_umask = FALSE)
      return(stage)
    }
  }
  stop(sprintf("Cannot create the stage folder %s<%d random characters>.", base, n), call. = FALSE)
}

# The regular files under `dir` (links not followed) whose bytes hold any of
# `strings`, found with grep: paths that start with `dir`
.files_holding <- function(dir, strings) {
  out <- tempfile("grep-")
  on.exit(unlink(out), add = TRUE)
  found <- character()
  for (s in strings) {
    status <- system2("/usr/bin/grep", c("-r", "-l", "-F", "-a", "--null", "-e", shQuote(s), "--",
                                         shQuote(dir)), stdout = out, stderr = FALSE)
    if (identical(as.integer(status), 1L)) {
      next
    }
    if (!identical(as.integer(status), 0L)) {
      stop(sprintf("grep failed (exit status %s) on %s", status, dir), call. = FALSE)
    }
    bytes <- readBin(out, "raw", file.info(out)$size)
    ends <- which(bytes == as.raw(0L))
    starts <- c(1L, utils::head(ends, -1L) + 1L)
    found <- c(found, vapply(seq_along(ends), function(i) {
      rawToChar(bytes[starts[[i]]:(ends[[i]] - 1L)])
    }, ""))
  }
  sort(unique(found), method = "radix")
}

# The links under `dir`, links not followed: paths that start with `dir`
.links_under <- function(dir) {
  out <- tempfile("find-")
  on.exit(unlink(out), add = TRUE)
  status <- system2("/usr/bin/find", c("-P", shQuote(dir), "-type", "l", "-print0"),
                    stdout = out, stderr = FALSE)
  if (!identical(as.integer(status), 0L)) {
    stop(sprintf("find failed on %s", dir), call. = FALSE)
  }
  bytes <- readBin(out, "raw", file.info(out)$size)
  ends <- which(bytes == as.raw(0L))
  starts <- c(1L, utils::head(ends, -1L) + 1L)
  vapply(seq_along(ends), function(i) rawToChar(bytes[starts[[i]]:(ends[[i]] - 1L)]), "")
}

# Replaces the path `from` with `to` (as many bytes) in every regular file and
# every link target under `dir`, byte for byte, so binaries keep their layout.
# A changed file is written to a new file next to it, with the old one's mode
# and modification time, which then takes its place: a new inode, because
# macOS may keep the code signature of a changed executable's old inode. Links
# are made again with the new target. Returns the changed files (paths under
# normalizePath(dir), sorted), with the changed links as attribute "links".
rewrite_prefix <- function(dir, from, to) {
  from_raw <- charToRaw(enc2utf8(from))
  to_raw <- charToRaw(enc2utf8(to))
  if (length(from_raw) != length(to_raw)) {
    stop(sprintf("rewrite_prefix() needs two paths of the same length: %s (%d bytes), %s (%d bytes).",
                 from, length(from_raw), to, length(to_raw)), call. = FALSE)
  }
  dir <- normalizePath(dir, mustWork = TRUE)
  n <- length(from_raw)
  changed <- character()
  for (path in .files_holding(dir, from)) {
    info <- file.info(path, extra_cols = FALSE)
    bytes <- readBin(path, "raw", info$size)
    at <- grepRaw(from_raw, bytes, fixed = TRUE, all = TRUE)
    if (!length(at)) {
      next
    }
    for (i in at) {
      bytes[i:(i + n - 1L)] <- to_raw
    }
    part <- tempfile(".rewrite-", tmpdir = dirname(path))
    writeBin(bytes, part)
    Sys.chmod(part, as.octmode(info$mode), use_umask = FALSE)
    Sys.setFileTime(part, info$mtime)
    if (!file.rename(part, path)) {
      unlink(part)
      stop(sprintf("Cannot replace %s", path), call. = FALSE)
    }
    changed <- c(changed, path)
  }
  links <- character()
  for (link in .links_under(dir)) {
    target <- Sys.readlink(link)
    if (grepl(from, target, fixed = TRUE)) {
      unlink(link)
      if (!file.symlink(gsub(from, to, target, fixed = TRUE), link)) {
        stop(sprintf("Cannot make the link %s again", link), call. = FALSE)
      }
      links <- c(links, link)
    }
  }
  structure(sort(changed, method = "radix"), links = sort(links, method = "radix"))
}

# The files and links under `dir` (links not followed) that still hold any of
# `strings`: in a file's bytes, or in a link's target. Paths relative to
# `dir`, sorted.
prefix_leftovers <- function(dir, strings) {
  dir <- normalizePath(dir, mustWork = TRUE)
  files <- .files_holding(dir, strings)
  links <- .links_under(dir)
  targets <- Sys.readlink(links)
  hit <- vapply(targets, function(t) any(vapply(strings, grepl, NA, x = t, fixed = TRUE)), NA)
  found <- c(files, links[hit])
  sort(unique(substring(found, nchar(dir) + 2L)), method = "radix")
}
