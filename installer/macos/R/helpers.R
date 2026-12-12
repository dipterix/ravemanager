# Build helpers for the RAVE macOS installer.
#
# This is a plain script of functions that the build steps source(); it is not
# part of the ravemanager package. Base R only (utils and tools); it never calls
# ravemanager.

# Write one DCF record (or several rows) so that read.dcf() returns the values
# unchanged: width is large and every field is in keep.white (spaces survive).
.write_dcf <- function(x, path) {
  x <- as.matrix(x)
  storage.mode(x) <- "character"
  write.dcf(x, file = path, width = 10000, keep.white = colnames(x))
  invisible(path)
}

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

# Dependencies in `otool -L` text that are outside the link allowlist.
# otool_text may hold several blocks: a header line "<file>:" (not indented)
# followed by indented dependency lines "<path> (compatibility version ...)".
# Allowed: /usr/lib/, /System/Library/, R's own lib folder for framework_dir,
# @rpath/, @loader_path/, @executable_path/, and a file's own install name.
# Own install name rule: otool -L lists a dylib's own id first, so a dependency
# whose basename equals the inspected file's basename is treated as its own.
# Returns a data frame with columns file and dependency.
link_violations <- function(otool_text, framework_dir) {
  lines <- unlist(strsplit(paste(otool_text, collapse = "\n"), "\n", fixed = TRUE))
  lines <- sub("\r$", "", lines)
  lines <- lines[nzchar(trimws(lines))]
  r_lib <- sprintf("/Library/Frameworks/R.framework/Versions/%s/Resources/lib/",
                   framework_dir)
  prefixes <- c("/usr/lib/", "/System/Library/", r_lib, "@rpath/",
                "@loader_path/", "@executable_path/")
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

.build_fields <- c("BuildId", "Date", "RVersion", "RMinor", "FrameworkDir", "Arch",
                   "MinMacOS", "RavemanagerCommit", "PipelinesCommit",
                   "GistsCommit", "PandocVersion", "Templates")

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

# Write the pkg's profile template (the nine fields of the design's rave.dcf,
# in order). `{user_md5}` and `{user}` stay literal tokens in the file.
write_installer_profile <- function(path, root = "/Applications/rave",
                                    runtime_root = "/tmp/tmp-rave-cache-{user_md5}") {
  vals <- c(
    "paths/share_root" = root,
    "paths/library" = paste0(root, "/current/library"),
    "paths/data" = paste0(root, "/data/data_dir"),
    "paths/raw" = paste0(root, "/data/raw_dir"),
    "paths/bids" = paste0(root, "/data/bids_dir"),
    "paths/runtime_root" = runtime_root,
    "paths/pandoc" = paste0(root, "/ExternBin/pandoc"),
    "threeBrain/ensure_templates" = "cvs_avg35_inMNI152, fsaverage, N27",
    "build/root" = paste0(root, "/current")
  )
  .write_dcf(matrix(vals, nrow = 1L, dimnames = list(NULL, names(vals))), path)
}

# ---- For the build steps (installer/macos/steps) ------------------------------
#
# build.sh runs every step in a hermetic environment and passes the build's
# facts as RAVE_BUILD_* variables (build_context() reads them). Stages pass
# facts to later stages through $BUILD/state/<stage>.dcf. Everything below is
# base R plus macOS's own tools, called by their full paths.

.build_dead_proxy <- "http://127.0.0.1:9"
.build_proxy_vars <- c("http_proxy", "https_proxy", "HTTP_PROXY", "HTTPS_PROXY",
                       "ALL_PROXY", "all_proxy")

# One line in the step's log, right away
build_say <- function(...) {
  cat(paste0(..., collapse = ""), "\n", sep = "")
  flush(stdout())
  invisible()
}

# The build's facts (from build.sh) and the folders of $BUILD
build_context <- function() {
  get <- function(name, required = TRUE) {
    value <- Sys.getenv(name, unset = "")
    if (required && !nzchar(value)) {
      stop(sprintf("%s is not set: run this step through installer/macos/build.sh.", name),
           call. = FALSE)
    }
    value
  }
  dir <- get("RAVE_BUILD_DIR")
  roots <- file.path(dir, "roots")
  list(
    dir = dir,
    id = get("RAVE_BUILD_ID"),
    r_version = get("RAVE_BUILD_R_VERSION"),
    r_minor = get("RAVE_BUILD_R_MINOR"),
    installer = get("RAVE_BUILD_INSTALLER"),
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
      app = file.path(roots, "app"),
      buildtools = file.path(roots, "buildtools")
    ),
    library = file.path(roots, "build", "library"),
    smoke = file.path(dir, "smoke"),
    out = file.path(dir, "out"),
    home = file.path(dir, "home"),
    tmp = file.path(dir, "tmp")
  )
}

# Which stage records each fact in $BUILD/state
.build_fact_stages <- c(
  RVersion = "r", RMinor = "r", FrameworkDir = "r", MinMacOS = "r", RPkg = "r",
  RPkgSHA256 = "r", RPkgSigner = "r", RavemanagerCommit = "library",
  PipelinesCommit = "assets", GistsCommit = "assets", Templates = "assets",
  PandocVersion = "pandoc"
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

# installer/macos/pins.dcf: one record; Templates is split on commas
read_pins <- function(path) {
  x <- read.dcf(path)
  if (nrow(x) != 1L) {
    stop(sprintf("%s must hold one record.", path), call. = FALSE)
  }
  need <- c("PandocVersion", "PipelinesRepo", "GistsRepo", "Templates")
  missing <- setdiff(need, colnames(x))
  if (length(missing)) {
    stop(sprintf("%s lacks %s.", path, paste(missing, collapse = ", ")), call. = FALSE)
  }
  pins <- as.list(x[1, ])
  templates <- trimws(strsplit(pins$Templates, ",", fixed = TRUE)[[1]])
  pins$Templates <- templates[nzchar(templates)]
  pins
}

# "4.6.2" -> "4.6"
r_minor_of <- function(version) {
  if (!grepl("^[0-9]+[.][0-9]+([.][0-9]+)?$", version)) {
    stop(sprintf("Not an R version: %s", version), call. = FALSE)
  }
  sub("^([0-9]+[.][0-9]+).*$", "\\1", version)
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

# SHA-256 of each file, with macOS's shasum (tools::sha256sum needs R 4.5)
file_sha256 <- function(paths) {
  out <- character()
  for (part in split(paths, ceiling(seq_along(paths) / 200))) {
    lines <- suppressWarnings(system2("/usr/bin/shasum", c("-a", "256", "--", shQuote(part)),
                                      stdout = TRUE, stderr = FALSE))
    if (!is.null(attr(lines, "status")) || length(lines) != length(part)) {
      stop(sprintf("shasum failed on %s", paste(part, collapse = ", ")), call. = FALSE)
    }
    out <- c(out, substr(sub("^\\\\", "", lines), 1L, 64L))
  }
  out
}

# A package folder's tree hash: the SHA-256 of the text made of one line
# "<sha256 of file>  <path relative to the folder>" per file (shasum's own
# output line), sorted by path in byte order, each line ending with a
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
  lines <- character()
  for (part in split(files, ceiling(seq_along(files) / 200))) {
    out <- suppressWarnings(system2("/usr/bin/shasum", c("-a", "256", "--", shQuote(part)),
                                    stdout = TRUE, stderr = FALSE))
    if (!is.null(attr(out, "status")) || length(out) != length(part)) {
      stop(sprintf("shasum failed in %s", dir), call. = FALSE)
    }
    lines <- c(lines, out)
  }
  text <- tempfile("tree-hash-")
  on.exit(unlink(text), add = TRUE)
  writeBin(charToRaw(paste0(paste(lines, collapse = "\n"), "\n")), text)
  file_sha256(text)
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
    repo <- if (!is.na(d[["RemoteRepos"]]) && nzchar(d[["RemoteRepos"]])) {
      d[["RemoteRepos"]]
    } else if (!is.na(d[["Repository"]]) && nzchar(d[["Repository"]])) {
      d[["Repository"]]
    } else {
      "local"
    }
    data.frame(Package = d[["Package"]], Version = d[["Version"]], Repository = repo,
               SHA256 = package_tree_sha256(file.path(lib, pkg)), stringsAsFactors = FALSE)
  })
  if (!length(rows)) {
    return(data.frame(Package = character(), Version = character(), Repository = character(),
                      SHA256 = character(), stringsAsFactors = FALSE))
  }
  do.call(rbind, rows)
}

# The checkout's commit, with "-dirty" when `git status --porcelain` lists
# anything. Read-only: --no-optional-locks keeps git from refreshing the index.
checkout_commit <- function(checkout, git = "/usr/bin/git") {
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
    status <- system2("/usr/bin/curl", c(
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
# which takes the path as it is (it does not decode %20)
file_url <- function(path) {
  paste0("file://", normalizePath(path, mustWork = TRUE))
}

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
# the allowlist (link_violations()) for R's framework folder `framework_dir`.
# A file's own install name is read with otool -D, so a dylib whose id is not
# its file name (a renamed library) does not count as linking itself.
check_links <- function(dirs, framework_dir) {
  files <- macho_files(dirs)
  if (!length(files)) {
    return(list(files = files, violations = link_violations(character(), framework_dir)))
  }
  text <- drop_own_ids(otool_links(files), otool_ids(files))
  list(files = files, violations = link_violations(text, framework_dir))
}

# The code of the load check's own R process: arguments are the library and
# the file to save the result to
.check_loads_code <- c(
  "args <- commandArgs(TRUE)",
  "lib <- normalizePath(args[[1]])",
  "r_library <- normalizePath(.Library)",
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
  "  path <- tryCatch(normalizePath(getNamespaceInfo(ns, 'path')), error = function(e) NA_character_)",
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
    R_LIBS = paste(normalizePath(lib_paths, mustWork = TRUE), collapse = ":"),
    R_LIBS_USER = file.path(work, "no-such-library"),
    R_LIBS_SITE = file.path(work, "no-such-library"),
    env
  )
  out <- suppressWarnings(system2(
    rscript, c("--vanilla", shQuote(script), shQuote(lib), shQuote(result)),
    stdout = TRUE, stderr = TRUE, timeout = timeout,
    env = paste0(names(vars), "=", shQuote(vars))
  ))
  if (!file.exists(result)) {
    stop(sprintf("The load check did not finish:\n%s", paste(utils::tail(out, 40), collapse = "\n")),
         call. = FALSE)
  }
  res <- readRDS(result)
  res$output <- out
  res
}

# chmod, recursively by default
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

# Removes a folder, read-only parts included
remove_tree <- function(path) {
  if (dir.exists(path)) {
    .chmod("u+w", path)
  }
  unlink(path, recursive = TRUE)
  if (file.exists(path)) {
    stop(sprintf("Cannot remove %s", path), call. = FALSE)
  }
  invisible(path)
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
# current -> r<x.y>, UserPreferences/shared/data, ExternBin/pandoc,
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
smoke_layout <- function(smoke_dir, build_root, shared_root, pandoc_root, r_minor) {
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
  data_dirs <- file.path(root, "data", c("data_dir", "raw_dir", "bids_dir"))
  for (d in data_dirs) {
    dir.create(d, recursive = TRUE)
  }
  three_brain <- file.path(shared, "R", "threeBrain")
  dir.create(three_brain, recursive = TRUE, showWarnings = FALSE)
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
       shared = shared, three_brain = three_brain, data = data_dirs, runtime = runtime,
       home = home, tmp = tmp)
}

# The admin-controlled part of a smoke root (smoke_layout()), to compare
# before and after the smoke start: every path under the root, links not
# followed, except what every account may write in a real install (the inside
# of the subject data folders and of UserPreferences/shared/data/R/threeBrain)
# and Finder's .DS_Store files. A named character vector: the names are paths
# relative to the root ("." is the root itself); a value holds the path's
# mode and link target, plus size and modification time for a file. A
# folder's own size and time are left out: they change with its contents.
smoke_snapshot <- function(layout) {
  root <- layout$root
  paths <- suppressWarnings(system2("/usr/bin/find", c("-P", shQuote(root)),
                                    stdout = TRUE, stderr = FALSE))
  keep <- basename(paths) != ".DS_Store"
  for (open in paste0(c(layout$data, layout$three_brain), "/")) {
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
