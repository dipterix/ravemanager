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

# Write the pkg's profile template (the twelve fields of the design's rave.dcf,
# in order). `{user_md5}` and `{user}` stay literal tokens in the file.
# paths/conda, paths/bin and conda/env_prefix name the optional Python and
# Node.js items; their folders may be missing.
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
    "paths/conda" = paste0(root, "/ExternBin/conda"),
    "paths/bin" = paste0(root, "/bin"),
    "conda/env_prefix" = "rave",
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
  PandocVersion = "pandoc", BuildtoolsRepo = "buildtools", BuildtoolsLibraries = "buildtools",
  Gfortran = "buildtools", GfortranFile = "buildtools", GfortranSigner = "buildtools"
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

# installer/macos/pins.dcf: one record; Templates and BuildtoolsLibraries are
# split on commas
read_pins <- function(path) {
  x <- read.dcf(path)
  if (nrow(x) != 1L) {
    stop(sprintf("%s must hold one record.", path), call. = FALSE)
  }
  need <- c("PandocVersion", "PipelinesRepo", "GistsRepo", "Templates", "BuildtoolsLibraries",
            "GfortranPkg")
  missing <- setdiff(need, colnames(x))
  if (length(missing)) {
    stop(sprintf("%s lacks %s.", path, paste(missing, collapse = ", ")), call. = FALSE)
  }
  pins <- as.list(x[1, ])
  for (name in c("Templates", "BuildtoolsLibraries")) {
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

# What stage sign signs, under a build's `roots`: every Mach-O file of the
# roots build, shared, pandoc and buildtools, and roots/app/RAVE.app as a
# bundle (last)
signing_targets <- function(roots) {
  dirs <- file.path(roots, c("build", "shared", "pandoc", "buildtools"))
  app <- file.path(roots, "app", "RAVE.app")
  c(macho_files(dirs[dir.exists(dirs)]), if (dir.exists(app)) normalizePath(app))
}

# The signing targets that are not signed as stage sign signs them for
# `identity` (signature_ready()), or whose signature `codesign --verify
# --strict` rejects
roots_needing_signature <- function(roots, identity, codesign = "/usr/bin/codesign") {
  targets <- signing_targets(roots)
  ready <- vapply(targets, function(path) {
    info <- suppressWarnings(system2(codesign, c("-dvvv", shQuote(path)), stdout = TRUE, stderr = TRUE))
    signature_ready(codesign_details(info), identity) &&
      identical(as.integer(system2(codesign, c("--verify", "--strict", shQuote(path)),
                                   stdout = FALSE, stderr = FALSE)), 0L)
  }, logical(1), USE.NAMES = FALSE)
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
#      batches and RAVE.app as a bundle, with codesign_sign_args()
#   4. checks every target again
# codesign signs with HOME set to `home`, the HOME of the account that runs
# build.sh (the steps' own HOME has no keychains, and codesign looks up the
# certificates between the identity and Apple's root in the keychains of
# HOME); "" leaves HOME as it is. A batch that fails is signed again, up to
# `tries` times in all (--force makes that safe): Apple's timestamp service
# can fail for a moment. Returns the targets, the ones it signed, and the
# folders it removed (full paths).
sign_roots <- function(roots, identity, keychain = "", codesign = "/usr/bin/codesign",
                       home = Sys.getenv("RAVE_BUILD_USER_HOME"), tries = 3L, retry_wait = build_retry_wait()) {
  file_roots <- file.path(roots, c("build", "shared", "pandoc", "buildtools"))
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
  needed <- roots_needing_signature(roots, identity, codesign)
  args <- codesign_sign_args(identity, keychain)
  where <- if (nzchar(keychain)) {
    sprintf(" (keychain %s; RAVE_SIGN_KEYCHAIN names the keychain that holds the identity)", keychain)
  } else {
    ""
  }
  app <- if (dir.exists(file.path(roots, "app", "RAVE.app"))) normalizePath(file.path(roots, "app", "RAVE.app")) else ""
  files <- needed[needed != app]
  batches <- c(split(files, ceiling(seq_along(files) / 50)), if (app %in% needed) list(app))
  env <- if (nzchar(home)) paste0("HOME=", shQuote(home)) else character()
  for (part in batches) {
    attempt <- 1L
    repeat {
      out <- suppressWarnings(system2(codesign, c(args, shQuote(part)), stdout = TRUE, stderr = TRUE, env = env))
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
  left <- roots_needing_signature(roots, identity, codesign)
  if (length(left)) {
    stop(sprintf("After signing, these are still not signed as they should be: %s",
                 paste(left, collapse = ", ")), call. = FALSE)
  }
  list(targets = signing_targets(roots), signed = needed, removed = removed)
}

# Seconds since 1970, as text: when stages sign and check ran
build_now <- function() {
  format(floor(as.numeric(Sys.time())), scientific = FALSE, trim = TRUE)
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

# One table row of the License screen per package
license_rows_html <- function(licenses) {
  e <- function(x) html_escape(as.character(x))
  sprintf("<tr><td>%s</td><td>%s</td><td>%s</td><td>%s</td></tr>",
          e(licenses$Package), e(licenses$Version), e(licenses$License), e(licenses$Repository))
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
# library, the checkout's LICENSE.md, CRAN's expanded R pkg (`cran_dir`) and
# gfortran's expanded pkg (`gfortran_dir`, NA when stage buildtools left it
# out). Returns cran_components(cran_dir), for the log.
write_pkg_documents <- function(build_dir, installer, checkout, build_id, cran_dir, gfortran_dir, out_dir) {
  facts <- build_state_need(build_state_read(build_dir), c(
    "RVersion", "RMinor", "MinMacOS", "PandocVersion", "PipelinesCommit", "GistsCommit", "Templates",
    "BuildtoolsRepo", "BuildtoolsLibraries", "Gfortran"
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
  libraries <- split(facts[["BuildtoolsLibraries"]])
  values <- list(
    BUILD_ID = build_id, R_VERSION = facts[["RVersion"]], R_MINOR = facts[["RMinor"]],
    MIN_MACOS = facts[["MinMacOS"]], TEMPLATES = split(facts[["Templates"]]),
    PANDOC_VERSION = facts[["PandocVersion"]], PACKAGE_COUNT = nrow(licenses),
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
  screens <- c(values[c("BUILD_ID", "R_VERSION", "R_MINOR", "TEMPLATES", "PANDOC_VERSION", "PACKAGE_COUNT")], list(
    RAVEMANAGER_VERSION = read.dcf(file.path(lib, "ravemanager", "DESCRIPTION"), fields = "Version")[1, 1],
    PIPELINES_COMMIT = facts[["PipelinesCommit"]], GISTS_COMMIT = facts[["GistsCommit"]],
    BUILDTOOLS_REPO = facts[["BuildtoolsRepo"]], BUILDTOOLS_LIBRARIES = libraries
  ))
  build_resources(file.path(installer, "resources"), file.path(out_dir, "resources"), screens, c(
    PACKAGE_ROWS = paste(license_rows_html(licenses), collapse = "\n"),
    RAVEMANAGER_LICENSE = html_escape(paste(readLines(file.path(checkout, "LICENSE.md"), warn = FALSE),
                                            collapse = "\n")),
    GFORTRAN_HTML = gfortran_license_html(gfortran)
  ))
  invisible(components)
}
