# Stage library of the RAVE installer build, for macOS, Windows and Linux
# (build.sh or build.py runs it through their own steps/library.R, with
# R_LIBS=$BUILD/tools-lib).
#
# 1. pak, from CRAN (binary), into $BUILD/tools-lib, the build's own library;
#    on Linux from Posit Package Manager (install_build_pak()).
# 2. roots/build/library (on Linux /opt/rave/r<x.y>/library, its final path):
#    the one an earlier run left (the CI cache restores one), without its
#    packages built for another R minor; else a new one. pak installs into
#    it, from https://rave-ieeg.r-universe.dev then build_cran_mirror()
#    (https://cloud.r-project.org, binaries when there are; on Linux Posit
#    Package Manager's ready-made packages for the Ubuntu release), what
#    ravemanager::install() installs: rave_depends, rave, rave_packages and
#    rave_suggests of the checkout's R/aaa.R (not rave_devops), plus pak and
#    docopt, with their hard dependencies, as install() does (upgrade = FALSE,
#    dependencies = NA): the packages named get their newest versions, others
#    are upgraded only when a package needs a newer one. On macOS pak builds a
#    package named from source when its newest version has no binary yet (CRAN
#    builds them days after a release): one with compiled code links this Mac's
#    own tools then, which stage check refuses, and its newest binary replaces
#    it. On Windows pak gets binaries only, and sources just for a package that
#    has nothing else (install_into_library()). On Linux pak compiles what has
#    no ready-made package (RAVE's packages from r-universe), and it stays
#    (source_builds_to_replace()).
# 3. ravemanager from this checkout: R CMD build (no vignettes, no manual) in
#    $BUILD/tmp, then R CMD INSTALL of the tarball into the library. Then the
#    packages outside the hard-dependency closure of what ships are removed,
#    so a kept library ships the packages a new one would.
# 4. roots/build/LOCK (write_lock()): one record per package folder, with its
#    tree hash (package_tree_sha256()).
# Records RavemanagerCommit (the checkout's commit, -dirty when it has
# changes), RavemanagerVersion and Packages in $BUILD/state/library.dcf.

source(Sys.getenv("RAVE_BUILD_HELPERS"))

local({
  ctx <- build_context()
  check_building_r(ctx)
  if (!identical(normalizePath(.libPaths()[[1]]), normalizePath(ctx$tools_lib))) {
    stop("The first library must be ", ctx$tools_lib, " (R_LIBS); run this step through ",
         build_script(), ".", call. = FALSE)
  }
  cran <- build_cran_mirror()

  # 1. pak for the build
  if (!requireNamespace("pak", lib.loc = ctx$tools_lib, quietly = TRUE)) {
    build_say("== pak from CRAN into ", ctx$tools_lib)
    destdir <- file.path(ctx$downloads, "pak")
    dir.create(destdir, recursive = TRUE, showWarnings = FALSE)
    install_build_pak(ctx$tools_lib, destdir)
    for (f in list.files(destdir, full.names = TRUE)) {
      build_say("SHA-256 ", file_sha256(f), "  ", basename(f))
    }
  }
  build_say("pak ", format(utils::packageVersion("pak", lib.loc = ctx$tools_lib)), " in ",
            ctx$tools_lib)

  # 2. The library: an earlier run's, without what was built for another R,
  # or a new one
  sets <- rave_package_sets(file.path(ctx$checkout, "R", "aaa.R"))
  pkgs <- shipped_packages(sets)
  found <- list.dirs(ctx$library, full.names = FALSE, recursive = FALSE)
  found <- found[file.exists(file.path(ctx$library, found, "DESCRIPTION"))]
  if (length(found)) {
    build_say("== Keeping the library of an earlier run: ", length(found), " packages in ",
              ctx$library)
    stale <- library_stale(ctx$library, ctx$r_minor)
    for (name in stale) {
      remove_tree(file.path(ctx$library, name))
    }
    if (length(stale)) {
      build_say("Removed, built for another R: ", paste(stale, collapse = ", "))
    }
  } else {
    remove_tree(ctx$library)
    dir.create(ctx$library, recursive = TRUE)
  }
  build_say("== ", length(pkgs), " packages and their dependencies into ", ctx$library)
  build_say(paste(pkgs, collapse = ", "))
  options(repos = c(rave = "https://rave-ieeg.r-universe.dev", CRAN = cran))
  install_into_library(pkgs, ctx$library)
  # pak gives the packages named their newest versions, on macOS from source
  # when there is no binary of it yet. Compiled here, a package links this
  # Mac's own tools (CRAN's gfortran in /opt/gfortran, say), which users' Macs
  # lack: its newest binary, one version older, replaces it. Not on Linux
  # (source_builds_to_replace()).
  built <- source_builds_to_replace(ctx$library)
  if (length(built)) {
    build_say("== Built from source here, replaced by their newest binaries: ",
              paste(built, collapse = ", "))
    destdir <- file.path(ctx$tmp, "binaries")
    remove_tree(destdir)
    dir.create(destdir, recursive = TRUE)
    utils::install.packages(built, lib = ctx$library, type = "binary", dependencies = FALSE,
                            destdir = destdir)
    for (f in list.files(destdir, full.names = TRUE)) {
      build_say("SHA-256 ", file_sha256(f), "  ", basename(f))
    }
    source_builds_left(library_source_builds(ctx$library))
  }
  # pak's locks
  remove_tree(file.path(ctx$library, "_cache"))

  # 3. ravemanager from this checkout
  build_say("== ravemanager from ", ctx$checkout)
  work <- file.path(ctx$tmp, "ravemanager-build")
  remove_tree(work)
  dir.create(work, recursive = TRUE)
  old <- setwd(work)
  status <- system2(r_program(), c("CMD", "build", "--no-build-vignettes", "--no-manual",
                                   shQuote(ctx$checkout)))
  setwd(old)
  version <- read.dcf(file.path(ctx$checkout, "DESCRIPTION"), fields = "Version")[1, 1]
  tarball <- file.path(work, sprintf("ravemanager_%s.tar.gz", version))
  if (!identical(as.integer(status), 0L) || !file.exists(tarball)) {
    stop("R CMD build of ", ctx$checkout, " failed; expected ", tarball, call. = FALSE)
  }
  build_say("SHA-256 ", file_sha256(tarball), "  ", basename(tarball))
  status <- system2(r_program(), c("CMD", "INSTALL", "-l", shQuote(ctx$library), shQuote(tarball)))
  installed <- file.path(ctx$library, "ravemanager", "DESCRIPTION")
  if (!identical(as.integer(status), 0L) || !file.exists(installed) ||
      !identical(read.dcf(installed, fields = "Version")[1, 1], version)) {
    stop("R CMD INSTALL of ", tarball, " failed.", call. = FALSE)
  }
  commit <- checkout_commit(ctx$checkout)
  build_say("ravemanager ", version, " from commit ", commit)

  # What an earlier run's library holds that no longer ships
  extras <- library_extras(ctx$library, c(pkgs, "ravemanager"))
  for (name in extras) {
    remove_tree(file.path(ctx$library, name))
  }
  if (length(extras)) {
    build_say("Removed, outside what ships: ", paste(extras, collapse = ", "))
  }

  # Every package asked for is there
  present <- list.dirs(ctx$library, full.names = FALSE, recursive = FALSE)
  missing <- setdiff(c(pkgs, "ravemanager"), present)
  if (length(missing)) {
    stop("The library lacks: ", paste(missing, collapse = ", "), call. = FALSE)
  }

  # 4. LOCK
  lock <- library_lock(ctx$library)
  write_lock(file.path(ctx$roots$build, "LOCK"), lock)
  build_say("== LOCK: ", nrow(lock), " packages")
  repos <- table(lock$Repository)
  for (repo in names(repos)) {
    build_say("  ", repos[[repo]], " from ", repo)
  }

  build_state_write(ctx$dir, "library", list(
    RavemanagerCommit = commit,
    RavemanagerVersion = version,
    Packages = nrow(lock)
  ))
})
