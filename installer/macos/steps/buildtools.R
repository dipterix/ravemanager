# Stage buildtools of the RAVE installer build (installer/macos/build.sh runs it).
#
# Fills roots/buildtools, the payload of the optional "Libraries for
# compiling" component (installed into /opt/R/arm64), and decides whether
# gfortran's pkg joins it:
#   - mac.r-project.org's bin/REPOS gives the repository for the build's
#     oldest macOS (MinMacOS, recorded by stage r; buildtools_repo()), and its
#     PACKAGES index the libraries pins.dcf names (BuildtoolsLibraries) with
#     their BuiltWith closure (buildtools_resolve()). Both indexes are
#     downloaded again at every run.
#   - Each library's tarball is checked against the index's Binary-SHA256
#     (a tarball already downloaded is used again when it matches) and
#     unpacked (buildtools_unpack()).
#   - gfortran's pkg (pins.dcf GfortranPkg, from mac.r-project.org/tools) is
#     kept only when it passes the checks stage r applies to CRAN's R pkg
#     (pkg_signature_check()); otherwise it is left out, and the choice and
#     the License screen say so.
# Records in $BUILD/state/buildtools.dcf: BuildtoolsRepo, BuildtoolsLibraries
# (<name>-<version>), Gfortran (the pkg's name, or none), GfortranFile (its
# path in the build folder, or none) and GfortranSigner (or none).
# Network: mac.r-project.org.

source(Sys.getenv("RAVE_BUILD_HELPERS"))

local({
  ctx <- build_context()
  min_macos <- build_state_need(build_state_read(ctx$dir), "MinMacOS")[[1]]
  pins <- read_pins(file.path(ctx$installer, "pins.dcf"))
  base <- "https://mac.r-project.org"
  downloads <- file.path(ctx$downloads, "macos-libs")
  dir.create(downloads, recursive = TRUE, showWarnings = FALSE)

  # The indexes, fresh at every run
  repos_file <- file.path(downloads, "REPOS")
  unlink(repos_file)
  download_https(paste0(base, "/bin/REPOS"), repos_file)
  repo <- buildtools_repo(readLines(repos_file, warn = FALSE), min_macos)
  build_say("Repository: ", repo, " (for macOS ", min_macos, " and later)")
  repo_dir <- file.path(downloads, sub("/", "-", repo, fixed = TRUE))
  index <- file.path(repo_dir, "PACKAGES")
  unlink(index)
  download_https(sprintf("%s/bin/%s/PACKAGES", base, repo), index)
  libs <- buildtools_resolve(read.dcf(index), pins$BuildtoolsLibraries)
  lib_names <- paste0(libs$Package, "-", libs$Version)
  build_say("Libraries: ", paste(lib_names, collapse = ", "))

  # The tarballs, each checked against the index
  tarballs <- file.path(repo_dir, libs$Binary)
  for (i in seq_len(nrow(libs))) {
    url <- sprintf("%s/bin/%s/%s", base, repo, libs$Binary[[i]])
    sha <- download_https(url, tarballs[[i]])
    if (!identical(sha, libs$SHA256[[i]])) {
      build_say("The earlier download of ", libs$Binary[[i]], " does not match the index; downloading it again")
      unlink(tarballs[[i]])
      sha <- download_https(url, tarballs[[i]])
    }
    if (!identical(sha, libs$SHA256[[i]])) {
      unlink(tarballs[[i]])
      stop(sprintf("%s has SHA-256 %s, but mac.r-project.org's index gives %s.",
                   libs$Binary[[i]], sha, libs$SHA256[[i]]), call. = FALSE)
    }
  }
  buildtools_unpack(tarballs, ctx$roots$buildtools)
  files <- list.files(ctx$roots$buildtools, recursive = TRUE, all.files = TRUE)
  build_say("Unpacked ", length(files), " files into ", ctx$roots$buildtools, ": ",
            paste(sort(unique(sub("/.*$", "", files))), collapse = ", "))

  # gfortran, when it passes stage r's checks
  gfortran_rel <- file.path("downloads", "tools", pins$GfortranPkg)
  gfortran_pkg <- file.path(ctx$dir, gfortran_rel)
  download_https(paste0(base, "/tools/", pins$GfortranPkg), gfortran_pkg)
  check <- pkg_signature_check(gfortran_pkg)
  for (line in check$log) build_say(line)
  gfortran <- if (check$ok) {
    build_say("gfortran: ", pins$GfortranPkg, ", signed by ", check$signer, "; it joins the libraries' choice.")
    list(Gfortran = pins$GfortranPkg, GfortranFile = gfortran_rel, GfortranSigner = check$signer)
  } else {
    build_say("gfortran is left out: ", check$reason)
    list(Gfortran = "none", GfortranFile = "none", GfortranSigner = "none")
  }

  build_state_write(ctx$dir, "buildtools", c(list(BuildtoolsRepo = repo, BuildtoolsLibraries = lib_names),
                                             gfortran))
})
