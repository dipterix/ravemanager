# Stage python of the RAVE installer build (installer/macos/build.sh runs it,
# with R_LIBS=roots/build/library).
#
# Makes roots/conda, the folder the pkg installs as
# /Applications/rave/ExternBin/conda: Miniforge's conda (the base) and RAVE's
# Python environment, envs/rave-rpymat-conda-env, made by the build library's
# ravemanager::configure_python() as for ravemanager::install() users
# (nothing of rave-ants).
#
# conda writes its folder's path into scripts and binaries, and a signed file
# can't change. So the stage works in a folder whose path is exactly as long
# as /Applications/rave/ExternBin/conda, /private/tmp/rave-conda-<10 random
# letters and digits> (same_length_stage()). At the end it puts the final
# path in place of that one in every file and link (rewrite_prefix()), and
# signs the programs and libraries it changed again, ad hoc (adhoc_resign()).
#
# 1. Before anything is made or downloaded: the pins MiniforgeVersion,
#    MiniforgeSHA256 and PythonVersion, and ravemanager, rpymat and jsonlite
#    (for the LOCK) in the build library.
# 2. If roots/conda already exists from an earlier run (the CI cache), its
#    pins match, its PythonInputsSHA256 fingerprint (pins, R/python.R,
#    steps/python.R, rpymat/IRkernel versions, final path) matches, and its
#    conda binary, env python, Jupyter R kernel and LOCK are present, keep
#    roots/conda completely untouched (no prefix rewrite, no ad-hoc resign,
#    so Developer ID signatures stay intact). Otherwise move roots/conda to a
#    stage folder when its Miniforge and Python minor are the pinned ones,
#    replacing the final path with the stage folder's path; else run
#    Miniforge3-<MiniforgeVersion>-MacOSX-arm64.sh from
#    github.com/conda-forge/miniforge, checked against MiniforgeSHA256.
# 3. In a new R, online: ravemanager::configure_python(python_ver =
#    PythonVersion), with R_RPYMAT_CONDA_EXE=<stage>/condabin/conda,
#    R_RPYMAT_CONDA_PREFIX=<stage>/envs/rave and a scratch HOME; it installs
#    what is missing. Then validate_python() must import everything but nipy
#    and antspynet (not in this installer), and Jupyter's R kernel is
#    registered inside the environment (rpymat::jupyter_register_R(sys_prefix
#    = TRUE); configure_python() registers it for the account only). Launcher
#    2's packages (django, waitress, whitenoise, psutil) come from
#    conda-forge, with numpy and scipy kept at their versions, and must
#    import.
# 4. The same again, offline (every proxy variable on a closed port): it must
#    succeed and change nothing outside pkgs/, which shows that the
#    environment is complete.
# 5. Every package comes from conda-forge or PyPI: none from Anaconda's own
#    channels, which configure_python()'s fallback (Miniconda) would use. And
#    none is proprietary, as Intel's MKL is.
# 6. conda clean --all, then pkgs/ (conda's package cache) is removed.
# 7. LOCK (write_python_lock()): a record per conda and pip package of the
#    base and the environment, with its version, source and license.
# 8. The final path in place of the stage folder's; then no file or link may
#    hold the stage folder's name, the build folder or the scratch HOME.
# The stage folder then becomes roots/conda; when the stage fails, it is
# removed. Records PythonVersion (x.y.z), MiniforgeVersion, MiniforgeSHA256
# and PythonInputsSHA256 in $BUILD/state/python.dcf.

source(Sys.getenv("RAVE_BUILD_HELPERS"))

local({
  ctx <- build_context()
  final <- rave_conda_path
  env_name <- "rave-rpymat-conda-env"
  unshipped <- c("nipy", "antspynet")
  started <- proc.time()[["elapsed"]]
  took <- function() sprintf("(%.0f s so far)", proc.time()[["elapsed"]] - started)

  # 1. Before anything is made or downloaded
  pins <- read_pins(ctx$pins)
  forms <- c(MiniforgeVersion = "^[0-9]+([.][0-9]+)+-[0-9]+$", MiniforgeSHA256 = "^[0-9a-f]{64}$",
             PythonVersion = "^3[.][0-9]+$")
  missing <- setdiff(names(forms), names(pins))
  if (length(missing)) {
    stop(sprintf("%s lacks %s.", ctx$pins, paste(missing, collapse = ", ")), call. = FALSE)
  }
  examples <- c(MiniforgeVersion = "26.9.4-1", MiniforgeSHA256 = "64 lowercase hexadecimal digits",
                PythonVersion = "3.11")
  for (name in names(forms)) {
    if (!grepl(forms[[name]], pins[[name]])) {
      stop(sprintf("%s in %s must look like %s, not: %s", name, ctx$pins, examples[[name]],
                   pins[[name]]), call. = FALSE)
    }
  }
  for (pkg in c("ravemanager", "rpymat", "jsonlite")) {
    if (!file.exists(file.path(ctx$library, pkg, "DESCRIPTION"))) {
      stop(sprintf("%s has no %s: run stage library first.", ctx$library, pkg), call. = FALSE)
    }
  }
  if (!identical(normalizePath(.libPaths()[[1]]), normalizePath(ctx$library))) {
    stop("The first library must be ", ctx$library, " (R_LIBS); run this step through build.sh.",
         call. = FALSE)
  }

  root <- ctx$roots$conda
  conda_of <- function(dir) file.path(dir, "condabin", "conda")
  pkg_stamp <- function(pkg) {
    desc <- file.path(ctx$library, pkg, "DESCRIPTION")
    if (!file.exists(desc)) {
      return("")
    }
    d <- read.dcf(desc, fields = c("Version", "RemoteSha"))[1, ]
    ver <- if (is.na(d[["Version"]])) "" else d[["Version"]]
    sha <- if (is.na(d[["RemoteSha"]])) "" else d[["RemoteSha"]]
    if (nzchar(sha)) paste0(ver, "@", sha) else ver
  }
  inputs_sha <- python_inputs_sha256(
    pins = pins,
    python_r = file.path(ctx$checkout, "R", "python.R"),
    step_r = file.path(ctx$installer, "steps", "python.R"),
    rpymat_version = pkg_stamp("rpymat"),
    irkernel_version = pkg_stamp("IRkernel"),
    final = final
  )
  state <- build_state_read(ctx$dir)
  recorded <- function(field) unname(state[field])
  rec_python <- recorded("PythonVersion")
  reuse <- file.exists(conda_of(root)) &&
    identical(recorded("MiniforgeVersion"), pins$MiniforgeVersion) &&
    identical(recorded("MiniforgeSHA256"), pins$MiniforgeSHA256) &&
    !is.na(rec_python) &&
    identical(sub("^([0-9]+[.][0-9]+)[.].*$", "\\1", rec_python), pins$PythonVersion)
  env_root <- file.path(root, "envs", env_name)
  unchanged <- reuse &&
    identical(recorded("PythonInputsSHA256"), inputs_sha) &&
    grepl("^[0-9]+[.][0-9]+[.][0-9]+$", rec_python) &&
    file.exists(file.path(env_root, "bin", "python")) &&
    file.exists(file.path(env_root, "share", "jupyter", "kernels", "ir", "kernel.json")) &&
    file.exists(file.path(root, "LOCK"))
  if (unchanged) {
    build_say("== Keeping roots/conda unchanged: Miniforge ", pins$MiniforgeVersion,
              ", Python ", rec_python, " (inputs ", substr(inputs_sha, 1L, 12L),
              "); skipping rebuild and prefix rewrite so signatures stay intact.")
    build_state_write(ctx$dir, "python", list(
      PythonVersion = rec_python,
      MiniforgeVersion = pins$MiniforgeVersion,
      MiniforgeSHA256 = pins$MiniforgeSHA256,
      PythonInputsSHA256 = inputs_sha
    ))
    build_say(took())
    return(invisible())
  }
  move <- function(from, to) {
    if (!identical(as.integer(system2("/bin/mv", shQuote(c(from, to)))), 0L)) {
      stop(sprintf("Cannot move %s to %s", from, to), call. = FALSE)
    }
  }
  rmdir <- function(path) {
    if (!identical(as.integer(system2("/bin/rmdir", shQuote(path))), 0L)) {
      stop(sprintf("Cannot remove the folder %s", path), call. = FALSE)
    }
  }

  # The stage folder: removed unless it becomes roots/conda
  stage <- same_length_stage(final)
  done <- FALSE
  on.exit(if (!done) remove_tree(stage), add = TRUE)
  build_say("== The stage folder: ", stage)

  # Programs run with a scratch HOME, where conda, pip and R keep their caches
  # and settings, with rpymat pointed at the stage folder, and offline with
  # every proxy variable on a closed port
  home <- file.path(tempdir(), "python-home")
  dir.create(home)
  vars <- c(
    HOME = home,
    R_USER_DATA_DIR = file.path(home, "data"),
    R_USER_CONFIG_DIR = file.path(home, "config"),
    R_USER_CACHE_DIR = file.path(home, "cache"),
    RETICULATE_USE_MANAGED_VENV = "no",
    R_RPYMAT_CONDA_EXE = conda_of(stage),
    R_RPYMAT_CONDA_PREFIX = file.path(stage, "envs", "rave")
  )
  run <- function(command, args = character(), offline = FALSE) {
    v <- vars
    if (offline) {
      v[.build_proxy_vars] <- .build_dead_proxy
    }
    unset <- if (offline) c("-u", "no_proxy", "-u", "NO_PROXY")
    as.integer(system2("/usr/bin/env", c(unset, shQuote(c(paste0(names(v), "=", v), command, args)))))
  }

  # 2. The base
  if (reuse) {
    build_say("== Keeping the conda folder of an earlier run: Miniforge ", pins$MiniforgeVersion,
              ", Python ", recorded("PythonVersion"))
    rmdir(stage)
    move(root, stage)
    changed <- rewrite_prefix(stage, final, stage)
    signed <- adhoc_resign(changed)
    build_say("The stage folder's path in ", length(changed), " files and ",
              length(attr(changed, "links")), " links; ", length(signed),
              " programs and libraries signed again ad hoc")
  } else {
    remove_tree(root)
    asset <- sprintf("Miniforge3-%s-MacOSX-arm64.sh", pins$MiniforgeVersion)
    installer <- file.path(ctx$downloads, asset)
    sha <- download_https(sprintf("https://github.com/conda-forge/miniforge/releases/download/%s/%s",
                                  pins$MiniforgeVersion, asset), installer)
    if (!identical(sha, pins$MiniforgeSHA256)) {
      stop(sprintf("The SHA-256 of %s is %s, but the pin is %s.", asset, sha, pins$MiniforgeSHA256),
           call. = FALSE)
    }
    build_say("== Miniforge ", pins$MiniforgeVersion, " into ", stage)
    # The installer makes the folder itself
    rmdir(stage)
    status <- run("/bin/bash", c(installer, "-b", "-p", stage))
    if (!identical(status, 0L) || !file.exists(conda_of(stage))) {
      stop(sprintf("The Miniforge installer failed (exit status %s).", status), call. = FALSE)
    }
    Sys.chmod(stage, "755", use_umask = FALSE)
  }
  build_say(took())

  # 3. configure_python(), online; the kernel; the Python version
  script <- file.path(tempdir(), "configure-python.R")
  writeLines(c(
    "args <- commandArgs(trailingOnly = TRUE)",
    "ravemanager::configure_python(python_ver = args[[1]])",
    sprintf("broken <- setdiff(ravemanager::validate_python(verbose = FALSE), c(%s))",
            paste0("\"", unshipped, "\"", collapse = ", ")),
    "if (length(broken)) {",
    "  message('Python for RAVE cannot import: ', paste(broken, collapse = ', '))",
    "  quit(save = 'no', status = 1)",
    "}",
    # Launcher 2's packages (ravemanager::start_launcher2() checks them), from
    # conda-forge, online only; numpy and scipy stay at configure_python()'s
    # versions. The offline run checks that they import.
    "env <- rpymat::env_path()",
    "if (identical(args[[2]], 'register')) {",
    "  rpymat::add_packages(c('django', 'waitress', 'whitenoise', 'psutil',",
    "                         ravemanager:::python_pins(env, 'conda')))",
    "  rpymat::jupyter_register_R(sys_prefix = TRUE)",
    "}",
    "missing <- ravemanager:::launcher2_missing_modules(file.path(env, 'bin', 'python'))",
    "if (length(missing)) {",
    "  message('Python for RAVE cannot import these packages of launcher 2: ', paste(missing, collapse = ', '))",
    "  quit(save = 'no', status = 1)",
    "}"
  ), script)
  configure <- function(offline) {
    run(ctx$rscript, c("--vanilla", script, pins$PythonVersion, if (offline) "check" else "register"),
        offline = offline)
  }
  build_say("== ravemanager::configure_python(python_ver = \"", pins$PythonVersion, "\"), online")
  status <- configure(offline = FALSE)
  if (!identical(status, 0L)) {
    stop(sprintf("configure_python() failed (exit status %s).", status), call. = FALSE)
  }
  env <- file.path(stage, "envs", env_name)
  kernel <- file.path(env, "share", "jupyter", "kernels", "ir", "kernel.json")
  if (!file.exists(kernel)) {
    stop("Jupyter's R kernel is not in the environment: no ", kernel, call. = FALSE)
  }
  reported <- suppressWarnings(system2(file.path(env, "bin", "python"), "--version", stdout = TRUE,
                                       stderr = TRUE))
  python <- sub("^Python ([0-9]+[.][0-9]+[.][0-9]+)\\s*$", "\\1", reported[1L])
  if (!grepl("^[0-9]+[.][0-9]+[.][0-9]+$", python) ||
      !identical(sub("[.][0-9]+$", "", python), pins$PythonVersion)) {
    stop(sprintf("%s/bin/python reports %s, but the pin is %s.", env,
                 paste(reported, collapse = " "), pins$PythonVersion), call. = FALSE)
  }
  build_say("Python ", python, " in ", env, " ", took())

  # 4. Offline, nothing changes
  build_say("== The same again, offline: it must change nothing")
  changes <- changes_made_by(stage, function() {
    status <- configure(offline = TRUE)
    if (!identical(status, 0L)) {
      stop(sprintf("configure_python() failed offline (exit status %s): the environment is not complete.",
                   status), call. = FALSE)
    }
  }, skip = file.path(stage, "pkgs"))
  if (length(changes)) {
    shown <- utils::head(changes, 50L)
    if (length(changes) > 50L) {
      shown <- c(shown, sprintf("... and %d more", length(changes) - 50L))
    }
    stop(paste(c("configure_python() changed the environment offline, so it is not complete:", shown),
               collapse = "\n"), call. = FALSE)
  }
  build_say(took())

  # 5. Where the packages come from, and their licenses
  problems <- python_lock_problems(python_lock(stage))
  if (length(problems)) {
    stop(paste(c("Packages that the installer cannot ship:", problems), collapse = "\n"),
         call. = FALSE)
  }

  # 6. conda's package cache
  build_say("== conda clean --all, and pkgs/ removed")
  status <- run(conda_of(stage), c("clean", "--all", "--yes"), offline = TRUE)
  if (!identical(status, 0L)) {
    stop(sprintf("conda clean failed (exit status %s).", status), call. = FALSE)
  }
  remove_tree(file.path(stage, "pkgs"))

  # 7. LOCK
  lock <- write_python_lock(stage, file.path(stage, "LOCK"))
  build_say("== LOCK: ", nrow(lock), " packages")
  counts <- table(sprintf("%s, from %s", lock$Environment, lock$Repository))
  for (n in names(counts)) {
    build_say("  ", counts[[n]], " in ", n)
  }

  # 8. The final path
  build_say("== ", final, " in place of ", stage)
  changed <- rewrite_prefix(stage, stage, final)
  signed <- adhoc_resign(changed)
  build_say(length(changed), " files and ", length(attr(changed, "links")), " links changed; ",
            length(signed), " programs and libraries signed again ad hoc")
  # A path into the build folder goes on with "/": a short build folder's
  # path alone could match other text
  strings <- unique(c(basename(stage), paste0(unique(c(ctx$dir, normalizePath(ctx$dir))), "/"), home,
                      normalizePath(home)))
  left <- prefix_leftovers(stage, strings)
  if (length(left)) {
    stop(paste(c(sprintf("These still name %s, the build folder or the scratch HOME:", basename(stage)),
                 utils::head(left, 50L)), collapse = "\n"), call. = FALSE)
  }
  build_say(took())

  # The stage folder becomes roots/conda
  remove_tree(root)
  move(stage, root)
  done <- TRUE
  if (!file.exists(conda_of(root))) {
    stop("No ", conda_of(root), " after the move.", call. = FALSE)
  }
  size <- function(dir) {
    kb <- suppressWarnings(system2("/usr/bin/du", c("-sk", shQuote(dir)), stdout = TRUE))
    sprintf("%.0f MiB", as.numeric(sub("\\s.*$", "", kb[1L])) / 1024)
  }
  build_say("roots/conda: ", size(root), ", of which envs/", env_name, ": ",
            size(file.path(root, "envs", env_name)))
  build_state_write(ctx$dir, "python", list(
    PythonVersion = python,
    MiniforgeVersion = pins$MiniforgeVersion,
    MiniforgeSHA256 = pins$MiniforgeSHA256,
    PythonInputsSHA256 = inputs_sha
  ))
})
