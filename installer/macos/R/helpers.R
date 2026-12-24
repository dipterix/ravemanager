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

.build_fields <- c("BuildId", "Date", "RVersion", "RMinor", "FrameworkDir", "Arch",
                   "MinMacOS", "RavemanagerCommit", "PipelinesCommit",
                   "GistsCommit", "PandocVersion", "PythonVersion", "MiniforgeVersion",
                   "NodeVersion", "Templates")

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
write_installer_profile <- function(path, root = "/Applications/rave",
                                    runtime_root = "/tmp/tmp-rave-cache-{user_md5}") {
  vals <- c(
    "paths/share_root" = root,
    "paths/library" = paste0(root, "/current/library"),
    "paths/r_user_data" = paste0(root, "/UserPreferences/shared/data"),
    "paths/r_user_config" = paste0(root, "/UserPreferences/shared/users/{user}/config"),
    "paths/r_user_cache" = paste0(root, "/UserPreferences/shared/users/{user}/cache"),
    "paths/data" = paste0(root, "/data/data_dir"),
    "paths/raw" = paste0(root, "/data/raw_dir"),
    "paths/bids" = paste0(root, "/data/bids_dir"),
    "paths/runtime_root" = runtime_root,
    "paths/comments" = "~/Library/Application Support/RAVE/comments",
    "paths/pandoc" = paste0(root, "/ExternBin/pandoc"),
    "paths/conda" = paste0(root, "/ExternBin/conda"),
    "paths/bin" = paste0(root, "/bin"),
    "conda/env_prefix" = "rave",
    "threeBrain/template_subject" = "cvs_avg35_inMNI152",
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
  PandocVersion = "pandoc", PythonVersion = "python", MiniforgeVersion = "python",
  NodeVersion = "nodejs", CaddyVersion = "caddy", BuildtoolsRepo = "buildtools", BuildtoolsLibraries = "buildtools",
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

# ---- For stage check: Python, Node.js and their entitlements (gates f to h) ---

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
# isolated (python -I: no PYTHON* variables, no user site-packages) with the
# variables `env` (name = value; stage check gives the dead proxy): it imports
# `modules`, `pip check` finds every package's requirements, and Jupyter's R
# kernel is registered inside the environment. Returns the problems, one
# string each (none: character(0)).
python_env_problems <- function(conda_root, modules = python_check_modules, env = character()) {
  environment <- file.path(conda_root, "envs", "rave-rpymat-conda-env")
  python <- file.path(environment, "bin", "python")
  if (!file.exists(python)) {
    return(sprintf("No Python at %s: run stage python first.", python))
  }
  vars <- if (length(env)) paste0(names(env), "=", shQuote(env)) else character()
  run <- function(args) {
    out <- suppressWarnings(system2(python, args, stdout = TRUE, stderr = TRUE, env = vars))
    status <- attr(out, "status")
    list(out = as.character(out), status = if (is.null(status)) 0L else as.integer(status))
  }
  problems <- character()
  imports <- run(c("-I", "-c", shQuote(.python_import_code), shQuote(modules)))
  if (imports$status != 0L) {
    problems <- c(problems, paste(c("Python cannot import every module RAVE needs:", imports$out), collapse = "\n"))
  }
  pip <- run(c("-I", "-m", "pip", "check"))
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

# Gate (g): "" when `node --version` reports v<version>, else why not
node_version_problem <- function(node, version) {
  if (!file.exists(node)) {
    return(sprintf("No node at %s: run stage nodejs first.", node))
  }
  out <- suppressWarnings(system2(node, "--version", stdout = TRUE, stderr = TRUE))
  got <- if (length(out)) trimws(out[[1]]) else ""
  if (is.null(attr(out, "status")) && identical(got, paste0("v", version))) {
    return("")
  }
  sprintf("%s --version reports %s, but the pin is v%s.", node, if (nzchar(got)) got else "nothing", version)
}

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
  if (!file.rename(inner, target)) {
    stop(sprintf("Cannot move %s to %s", inner, target), call. = FALSE)
  }
  target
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
# (empty, as the postinstall makes it), ExternBin/pandoc,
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

# Every path under `root`, links not followed, except the inside of the
# folders in `skip` (the folders themselves stay) and Finder's .DS_Store
# files. A named character vector: the names are paths relative to the root
# ("." is the root itself); a value holds the path's mode and link target,
# plus size and modification time for a file. A folder's own size and time
# are left out: they change with its contents.
tree_snapshot <- function(root, skip = character()) {
  paths <- suppressWarnings(system2("/usr/bin/find", c("-P", shQuote(root)),
                                    stdout = TRUE, stderr = FALSE))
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
# LICENSE.md, CRAN's expanded R pkg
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
    RAVEMANAGER_LICENSE = html_escape(paste(readLines(file.path(checkout, "LICENSE.md"), warn = FALSE),
                                            collapse = "\n")),
    GFORTRAN_HTML = gfortran_license_html(gfortran),
    PYTHON_PACKAGE_ROWS = paste(python_license_rows_html(python_lock), collapse = "\n"),
    NODE_LICENSE = html_escape(paste(readLines(file.path(build_dir, "roots", "nodejs", "LICENSE"), warn = FALSE),
                                     collapse = "\n")),
    CADDY_LICENSE = html_escape(paste(readLines(file.path(build_dir, "roots", "caddy", "LICENSE"), warn = FALSE),
                                      collapse = "\n"))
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
  site <- Sys.glob(file.path(prefix, "lib", "python*", "site-packages"))
  infos <- as.character(unlist(lapply(site, list.files, pattern = "[.]dist-info$", full.names = TRUE)))
  for (info in sort(infos, method = "radix")) {
    installer <- file.path(info, "INSTALLER")
    by <- if (file.exists(installer)) trimws(readLines(installer, warn = FALSE)[1]) else ""
    if (identical(by, "conda") || !file.exists(file.path(info, "METADATA"))) {
      next
    }
    h <- .metadata_headers(file.path(info, "METADATA"))
    name <- h$values[h$keys == "Name"][1]
    version <- h$values[h$keys == "Version"][1]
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

# Every package in a conda root (Miniforge's base and each environment in
# envs/): a data frame with Environment ("base" or the environment's folder
# name), Package, Version, Repository ("conda-forge", "PyPI", or where else
# it came from) and License, base first, then by environment and package
python_lock <- function(conda_root) {
  rows <- .python_prefix_lock(conda_root, "base")
  envs <- list.dirs(file.path(conda_root, "envs"), full.names = TRUE, recursive = FALSE)
  for (env in envs[dir.exists(file.path(envs, "conda-meta"))]) {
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

# The LOCK records from somewhere other than conda-forge or PyPI, one line each
python_lock_problems <- function(lock) {
  bad <- lock[!lock$Repository %in% c("conda-forge", "PyPI"), , drop = FALSE]
  sprintf("%s: %s %s comes from %s", bad$Environment, bad$Package, bad$Version, bad$Repository)
}

# Writes python_lock(conda_root) to `path` as DCF, one record per package
write_python_lock <- function(conda_root, path) {
  lock <- python_lock(conda_root)
  .write_dcf(lock, path)
  invisible(lock)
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
# Mac (RemotePkgPlatform "source"; a binary names its platform), sorted. Their
# code may link this Mac's own tools, such as CRAN's gfortran in
# /opt/gfortran, which users' Macs lack.
library_source_builds <- function(lib) {
  db <- .library_descriptions(lib)
  if (is.null(db)) {
    return(character())
  }
  built <- db[, "RemotePkgPlatform"] %in% "source" & db[, "NeedsCompilation"] %in% "yes"
  sort(unname(db[built, "Package"]), method = "radix")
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
