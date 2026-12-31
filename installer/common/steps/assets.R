# Stage assets of the RAVE installer build, for macOS, Windows and Linux
# (build.sh or build.py runs it through their own steps/assets.R, with
# R_LIBS=roots/build/library and R_USER_DATA_DIR=roots/shared).
#
# Makes roots/shared, the folder the installer puts at
# UserPreferences/shared/data (macOS: in /Applications/rave, every account's R
# data folder; Windows: in %LOCALAPPDATA%\RAVE; Linux: the build makes it at
# /opt/rave/UserPreferences/shared/data itself, and roots/build is
# /opt/rave/r<x.y>), from scratch, plus roots/build/share/rave-gists.zip:
#   R/raveio/rave-pipelines, R/raveio/pipelines, R/raveio/shidashi_modules
#       rave-pipelines (PipelinesRepo in pins.dcf) at one commit, installed
#       with ravepipeline::pipeline_install_local(set_default = TRUE); the
#       stage fails first when a package the pipelines or their modules
#       declare is in neither the build's library nor R's own
#   R/threeBrain/<template>
#       the Templates of pins.dcf, unpacked by
#       threeBrain::download_template_subject() and loaded once with
#       threeBrain::merge_brain(), which makes what a first load would make:
#       surf/{lh,rh}.pial-outer-smoothed, when the zip lacks them. With
#       FreeSurfer's license (LICENSE.txt), which has to be in every copy
#   R/shidashi/bslib-bare
#       shidashi's app template (shidashi::template_root()), and whatever
#       else loading rave writes there
#   R/raveio/rave-gists-main
#       rave-gists (GistsRepo in pins.dcf) at one commit, unpacked; each
#       account's first start links its own snippet folder to it
#   roots/build/share/rave-gists.zip
#       the same archive, for an account's first start when the shared folder
#       is missing (seed_build_profile() unpacks it then)
# The commits are RAVE_PIPELINES_COMMIT and RAVE_GISTS_COMMIT when set, else
# the HEAD of each repository (git ls-remote). Archives come from
# codeload.github.com at that commit, templates from the release URLs threeBrain
# knows (DEFAULT_TEMPLATES); all downloads come first, then this R goes
# offline (dead proxy) for the rest. Records PipelinesCommit, GistsCommit and
# Templates in $BUILD/state/assets.dcf. Only R/threeBrain needs to be writable
# when RAVE runs; the check stage's smoke start runs with the rest read-only.

source(Sys.getenv("RAVE_BUILD_HELPERS"))

local({
  ctx <- build_context()
  pins <- read_pins(ctx$pins)
  shared <- ctx$roots$shared
  if (!file.exists(file.path(ctx$library, "ravepipeline", "DESCRIPTION")) ||
      !identical(normalizePath(.libPaths()[[1]]), normalizePath(ctx$library))) {
    stop("The first library must be the build's, with ravepipeline: run stage library first.",
         call. = FALSE)
  }
  if (!identical(Sys.getenv("R_USER_DATA_DIR"), shared)) {
    stop("R_USER_DATA_DIR must be ", shared, "; run this step through ", build_script(), ".",
         call. = FALSE)
  }

  # The shared data folder, from scratch, before any RAVE package loads
  remove_tree(shared)
  three <- file.path(shared, "R", "threeBrain")
  dir.create(three, recursive = TRUE)
  options(threeBrain.template_dir = three)

  # ---- Downloads ----
  resolve_commit <- function(repo, var) {
    sha <- Sys.getenv(var)
    what <- var
    if (!nzchar(sha)) {
      what <- sprintf("The HEAD of %s", repo)
      url <- sprintf("https://github.com/%s", repo)
      out <- suppressWarnings(system2(build_program("git"), c("ls-remote", shQuote(url), "HEAD"),
                                      stdout = TRUE))
      if (!is.null(attr(out, "status"))) {
        stop("git ls-remote ", url, " HEAD failed.", call. = FALSE)
      }
      line <- grep("\tHEAD$", out, value = TRUE)
      sha <- if (length(line) == 1L) sub("\t.*$", "", line) else ""
    }
    if (!grepl("^[0-9a-f]{40}$", sha)) {
      stop(sprintf("%s must be a full 40-character commit (got: %s).", what, sha), call. = FALSE)
    }
    build_say(repo, ": ", sha, if (what == var) paste0(" (", var, ")") else " (HEAD)")
    sha
  }
  pipelines_commit <- resolve_commit(pins$PipelinesRepo, "RAVE_PIPELINES_COMMIT")
  gists_commit <- resolve_commit(pins$GistsRepo, "RAVE_GISTS_COMMIT")

  pipelines_tgz <- file.path(ctx$downloads, sprintf("rave-pipelines-%s.tar.gz", pipelines_commit))
  download_https(sprintf("https://codeload.github.com/%s/tar.gz/%s", pins$PipelinesRepo,
                         pipelines_commit), pipelines_tgz)
  gists_zip <- file.path(ctx$downloads, sprintf("rave-gists-%s.zip", gists_commit))
  download_https(sprintf("https://codeload.github.com/%s/zip/%s", pins$GistsRepo, gists_commit),
                 gists_zip)

  urls <- get("DEFAULT_TEMPLATES", envir = asNamespace("threeBrain"))
  check_template_licenses(pins$Templates)
  unknown <- setdiff(pins$Templates, names(urls))
  if (length(unknown)) {
    stop("threeBrain has no download URL for: ", paste(unknown, collapse = ", "), call. = FALSE)
  }
  zips <- character()
  for (name in pins$Templates) {
    zips[[name]] <- template_zip_path(ctx$downloads, name, urls[[name]])
    download_https(urls[[name]], zips[[name]])
  }
  # Zips of templates the pins no longer name, or of older releases
  for (stale in remove_stale_template_zips(ctx$downloads, zips)) {
    build_say("Removed ", stale)
  }

  # ---- Offline from here ----
  build_go_offline()

  # Pipelines and modules
  build_say("== rave-pipelines ", pipelines_commit)
  unpacked <- file.path(ctx$tmp, "rave-pipelines")
  remove_tree(unpacked)
  dir.create(unpacked, recursive = TRUE)
  unpack_tar(pipelines_tgz, unpacked)
  found <- list.dirs(unpacked, recursive = FALSE)
  if (length(found) != 1L) {
    stop(pipelines_tgz, " must hold one folder, but it holds ", length(found), ".", call. = FALSE)
  }
  # A short name: Windows' programs stop at paths over 259 characters
  src <- file.path(unpacked, "src")
  if (!file.rename(found, src)) {
    stop("Cannot rename ", found, call. = FALSE)
  }
  # RAVE_TESTING keeps ravepipeline from installing the pipelines' R
  # dependencies (into this library, from the internet), so the library, or R's
  # own for base and recommended packages, must hold them already: a module
  # whose package is missing would fail when an account opens it, offline
  missing <- pipeline_missing_packages(src, c(ctx$library, .Library))
  if (length(missing)) {
    stop("The pipelines need packages the library lacks: ", paste(missing, collapse = ", "),
         ". Add them to rave_suggests in R/aaa.R, then run stage library again.", call. = FALSE)
  }
  build_say("The pipelines' packages are all in the library or R's own library.")
  Sys.setenv(RAVE_TESTING = "TRUE")
  # file.copy() only warns about a file it could not copy
  withCallingHandlers(
    ravepipeline::pipeline_install_local(src, to = "default", set_default = TRUE),
    warning = function(w) {
      if (grepl("^problem (copying|creating)", conditionMessage(w))) {
        stop("Installing the pipelines: ", conditionMessage(w), call. = FALSE)
      }
    }
  )
  Sys.unsetenv("RAVE_TESTING")
  # pipeline_install_local() copies ".." too, the folder with src in it, so a
  # second copy of all pipelines is there as `src`
  remove_tree(file.path(shared, "R", "raveio", basename(src)))
  remove_tree(unpacked)

  # Templates, unpacked as threeBrain does, then loaded once
  for (name in pins$Templates) {
    build_say("== Template ", name)
    threeBrain::download_template_subject(subject_code = name, url = file_url(zips[[name]]),
                                          template_dir = three)
    unlink(file.path(three, paste0(name, "_fs.zip")))
    if (!dir.exists(file.path(three, name))) {
      stop(zips[[name]], " did not unpack into ", file.path(three, name), call. = FALSE)
    }
    if (!file.copy(common_license(ctx$checkout, "FreeSurfer"), file.path(three, name, "LICENSE.txt"))) {
      stop("Cannot put FreeSurfer's license into ", file.path(three, name), call. = FALSE)
    }
  }
  unlink(file.path(three, "__MACOSX"), recursive = TRUE)
  for (name in pins$Templates) {
    build_say("== Loading template ", name)
    threeBrain::merge_brain(template_subject = name, template_dir = three)
  }

  # What a first start writes into the shared data folder
  build_say("== shidashi's template, and loading rave")
  build_say("shidashi template: ", shidashi::template_root())
  loadNamespace("rave")

  # Snippets, for each account's first start
  build_say("== rave-gists ", gists_commit)
  listing <- utils::unzip(gists_zip, list = TRUE)
  if (!nrow(listing)) {
    stop(gists_zip, " is empty.", call. = FALSE)
  }
  share <- file.path(ctx$roots$build, "share")
  dir.create(share, recursive = TRUE, showWarnings = FALSE)
  if (!file.copy(gists_zip, file.path(share, "rave-gists.zip"), overwrite = TRUE)) {
    stop("Cannot copy ", gists_zip, " to ", share, call. = FALSE)
  }
  build_say(nrow(listing), " files in ", file.path(share, "rave-gists.zip"))
  snippets <- install_shared_snippets(gists_zip, shared, tmpdir = file.path(ctx$tmp, "rave-gists"))
  build_say("Unpacked the snippets into ", snippets)

  # What the shared folder must hold
  data <- file.path(shared, "R")
  expected <- c(
    file.path(data, "raveio", "rave-pipelines", "last_updated.txt"),
    file.path(data, "shidashi", "bslib-bare"),
    file.path(data, "raveio", "rave-gists-main"),
    # The template folders themselves: threeBrain::threeBrain() reads them
    # directly, and nothing writes the old RAVE/common.digest cache any more
    file.path(three, pins$Templates)
  )
  absent <- expected[!file.exists(expected)]
  if (length(absent)) {
    stop("The shared folder lacks:\n", paste0("  ", absent, collapse = "\n"), call. = FALSE)
  }
  if (!length(list.files(file.path(data, "raveio", "pipelines")))) {
    stop("No pipeline was installed into ", file.path(data, "raveio", "pipelines"), call. = FALSE)
  }

  build_say("== roots/shared: ", folder_size(shared))
  folders <- list.dirs(shared, full.names = FALSE, recursive = TRUE)
  depth <- lengths(regmatches(folders, gregexpr("/", folders, fixed = TRUE)))
  writeLines(paste0("  ", sort(folders[nzchar(folders) & depth <= 3L], method = "radix")))

  build_state_write(ctx$dir, "assets", list(
    PipelinesCommit = pipelines_commit,
    GistsCommit = gists_commit,
    Templates = paste(pins$Templates, collapse = ",")
  ))
})
