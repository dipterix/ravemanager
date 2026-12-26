# Stage conda of the RAVE installer build for Windows (build.py runs it, with
# R_LIBS=roots/build/library). steps/conda.py runs after it.
#
# Makes roots/conda, which the setup installs as ExternBin\conda: Miniforge's
# conda (the base) and RAVE's Python environment, envs/rave-rpymat-conda-env,
# made by the build library's ravemanager::configure_python() as for
# ravemanager::install() users (nothing of rave-ants). The launcher's packages
# are not in it: on Windows the small Python has them (steps/python.py).
#
# conda unpacks its packages into files whose paths take 190 characters after
# its folder, and Windows' programs stop at 259. So this works in a folder with
# a short path, `c` in the run's temporary one; conda.py finishes the work
# there, and moves it to roots/conda.
#
# 1. Before anything is made or downloaded: the pins MiniforgeVersion,
#    MiniforgeSHA256 and PythonVersion, and ravemanager, rpymat and jsonlite
#    (for the LOCK) in the build library.
# 2. An earlier run's roots/conda (the CI cache restores one) stays as it is
#    when nothing it comes from has changed (python_inputs_sha256()). Else a
#    new one: Miniforge3-<MiniforgeVersion>-Windows-x86_64.exe from
#    github.com/conda-forge/miniforge, checked against MiniforgeSHA256. It
#    runs silently, without registry keys, shortcuts and PATH.
# 3. In a new R, online: ravemanager::configure_python(python_ver =
#    PythonVersion), with R_RPYMAT_CONDA_EXE=<folder>/condabin/conda.bat,
#    R_RPYMAT_CONDA_PREFIX=<folder>/envs/rave and a scratch home. Then
#    validate_python() must import everything but nipy and antspynet (not in
#    this installer), and Jupyter's R kernel is registered inside the
#    environment (rpymat::jupyter_register_R(sys_prefix = TRUE);
#    configure_python() registers it for the account only).
# 4. The same again, offline (every proxy variable on a closed port): it must
#    succeed and change nothing outside pkgs/, which shows that the
#    environment is complete.
# 5. Every package comes from conda-forge or PyPI: none from Anaconda's own
#    channels, which configure_python()'s fallback (Miniconda) would use. And
#    none is proprietary, as Intel's MKL is.
# 6. conda clean --all, then pkgs/ (conda's package cache) is removed.
# 7. LOCK (write_python_lock()): a record per conda and pip package of the
#    base and the environment, with its version, source and license.
# Records PythonVersion (x.y.z), MiniforgeVersion, MiniforgeSHA256 and
# PythonInputsSHA256 in $BUILD/state/conda.dcf.

source(Sys.getenv("RAVE_BUILD_HELPERS"))

local({
  ctx <- build_context()
  unshipped <- c("nipy", "antspynet")
  started <- proc.time()[["elapsed"]]
  took <- function() sprintf("(%.0f s so far)", proc.time()[["elapsed"]] - started)

  # 1. Before anything is made or downloaded
  pins <- read_pins(ctx$pins)
  forms <- c(MiniforgeVersion = "^[0-9]+([.][0-9]+)+-[0-9]+$", MiniforgeSHA256 = "^[0-9a-f]{64}$",
             PythonVersion = "^3[.][0-9]+$")
  for (name in names(forms)) {
    if (is.null(pins[[name]]) || !grepl(forms[[name]], pins[[name]])) {
      stop(sprintf("%s in %s must match %s, not: %s", name, ctx$pins, forms[[name]],
                   paste(pins[[name]], collapse = "")), call. = FALSE)
    }
  }
  for (pkg in c("ravemanager", "rpymat", "jsonlite")) {
    if (!file.exists(file.path(ctx$library, pkg, "DESCRIPTION"))) {
      stop(sprintf("%s has no %s: run stage library first.", ctx$library, pkg), call. = FALSE)
    }
  }
  if (!identical(normalizePath(.libPaths()[[1]]), normalizePath(ctx$library))) {
    stop("The first library must be ", ctx$library, " (R_LIBS); run this step through ",
         build_script(), ".", call. = FALSE)
  }

  root <- file.path(normalizePath(Sys.getenv("TEMP"), winslash = "/"), "c")
  if (nchar(root) > 259L - 190L || !grepl("^[A-Za-z]:[A-Za-z0-9/_.~-]+$", root)) {
    stop("conda needs a folder with a short path of plain letters and digits, not ", root,
         ": set TEMP and TMP to one.", call. = FALSE)
  }
  conda <- file.path(root, "condabin", "conda.bat")
  env <- file.path(root, "envs", "rave-rpymat-conda-env")
  kernel <- file.path(env, "share", "jupyter", "kernels", "ir", "kernel.json")

  # 2. An earlier run's folder, or a new one
  stamp <- function(pkg) {
    desc <- file.path(ctx$library, pkg, "DESCRIPTION")
    if (!file.exists(desc)) {
      return("")
    }
    d <- read.dcf(desc, fields = c("Version", "RemoteSha"))[1, ]
    paste(d[!is.na(d)], collapse = "@")
  }
  inputs <- python_inputs_sha256(
    pins = pins,
    python_r = file.path(ctx$checkout, "R", "python.R"),
    step_r = file.path(ctx$installer, "steps", c("conda.R", "conda.py")),
    rpymat_version = stamp("rpymat"),
    irkernel_version = stamp("IRkernel"),
    final = ""
  )
  state <- build_state_read(ctx$dir)
  # conda.py writes the list of files last
  if (identical(unname(state["PythonInputsSHA256"]), inputs) &&
      file.exists(file.path(ctx$roots$conda, "files-with-paths.txt"))) {
    build_say("== Keeping roots/conda as it is: Miniforge ", pins$MiniforgeVersion, ", Python ",
              state[["PythonVersion"]], " (inputs ", substr(inputs, 1L, 12L), ")")
    return(invisible())
  }
  unlink(file.path(ctx$state, "conda.dcf"))
  remove_tree(ctx$roots$conda)

  # Programs run with a scratch home, where conda, pip and R keep their caches
  # and settings, and with rpymat pointed at the folder; offline with every
  # proxy variable on a closed port. conda packages with a Start-menu shortcut
  # must not make one.
  home <- file.path(tempdir(), "conda-home")
  roaming <- file.path(home, "AppData", "Roaming")
  local_data <- file.path(home, "AppData", "Local")
  for (folder in c(roaming, local_data)) {
    dir.create(folder, recursive = TRUE)
  }
  vars <- c(
    USERPROFILE = normalizePath(home), HOME = normalizePath(home), R_USER = normalizePath(home),
    APPDATA = normalizePath(roaming), LOCALAPPDATA = normalizePath(local_data),
    R_USER_DATA_DIR = file.path(home, "data"),
    R_USER_CONFIG_DIR = file.path(home, "config"),
    R_USER_CACHE_DIR = file.path(home, "cache"),
    CONDA_SHORTCUTS = "false",
    RETICULATE_USE_MANAGED_VENV = "no",
    R_RPYMAT_CONDA_EXE = conda,
    R_RPYMAT_CONDA_PREFIX = file.path(root, "envs", "rave")
  )
  run <- function(command, args, offline = FALSE) {
    if (offline) {
      vars[.build_proxy_vars] <- .build_dead_proxy
      vars[c("no_proxy", "NO_PROXY")] <- ""
    }
    as.integer(build_system2(command, args, env = vars))
  }

  asset <- sprintf("Miniforge3-%s-Windows-x86_64.exe", pins$MiniforgeVersion)
  installer <- file.path(ctx$downloads, asset)
  sha <- download_https(sprintf("https://github.com/conda-forge/miniforge/releases/download/%s/%s",
                                pins$MiniforgeVersion, asset), installer)
  if (!identical(sha, pins$MiniforgeSHA256)) {
    stop(sprintf("The SHA-256 of %s is %s, but the pin is %s.", asset, sha, pins$MiniforgeSHA256),
         call. = FALSE)
  }
  build_say("== Miniforge ", pins$MiniforgeVersion, " into ", root)
  # /D is the last word and has no quotes, as the installer wants it
  status <- run(installer, c("/S", "/InstallationType=JustMe", "/NoRegistry=1", "/RegisterPython=0",
                             "/AddToPath=0", "/NoShortcuts=1", paste0("/D=", normalizePath(root, mustWork = FALSE))))
  if (!identical(status, 0L) || !file.exists(conda)) {
    stop(sprintf("Miniforge's installer failed (exit status %s).", status), call. = FALSE)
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
    "if (identical(args[[2]], 'register')) {",
    "  rpymat::jupyter_register_R(sys_prefix = TRUE)",
    "}"
  ), script)
  configure <- function(offline) {
    status <- run(ctx$rscript, c("--vanilla", shQuote(script), pins$PythonVersion,
                                 if (offline) "check" else "register"), offline = offline)
    if (!identical(status, 0L)) {
      stop(sprintf("configure_python() failed%s (exit status %s).",
                   if (offline) " offline, so the environment is not complete" else "", status),
           call. = FALSE)
    }
  }
  build_say("== ravemanager::configure_python(python_ver = \"", pins$PythonVersion, "\"), online")
  configure(offline = FALSE)
  if (!file.exists(kernel)) {
    stop("Jupyter's R kernel is not in the environment: no ", kernel, call. = FALSE)
  }
  reported <- suppressWarnings(system2(conda_python(env), "--version", stdout = TRUE, stderr = TRUE))
  python <- sub("^Python ([0-9]+[.][0-9]+[.][0-9]+)\\s*$", "\\1", reported[1L])
  if (!identical(r_minor_of(python), pins$PythonVersion)) {
    stop(sprintf("%s reports Python %s, but the pin is %s.", conda_python(env), python,
                 pins$PythonVersion), call. = FALSE)
  }
  build_say("Python ", python, " in ", env, " ", took())

  # 4. Offline, nothing changes
  build_say("== The same again, offline: it must change nothing")
  changes <- changes_made_by(root, function() configure(offline = TRUE), skip = file.path(root, "pkgs"))
  if (length(changes)) {
    more <- length(changes) - 50L
    stop(paste(c("configure_python() changed the environment offline, so it is not complete:",
                 utils::head(changes, 50L), if (more > 0L) sprintf("... and %d more", more)),
               collapse = "\n"), call. = FALSE)
  }
  build_say(took())

  # 5. Where the packages come from, and their licenses
  problems <- python_lock_problems(python_lock(root))
  if (length(problems)) {
    stop(paste(c("Packages that the installer cannot ship:", problems), collapse = "\n"),
         call. = FALSE)
  }

  # 6. conda's package cache
  build_say("== conda clean --all, and pkgs/ removed")
  status <- run(conda, c("clean", "--all", "--yes"), offline = TRUE)
  if (!identical(status, 0L)) {
    stop(sprintf("conda clean failed (exit status %s).", status), call. = FALSE)
  }
  remove_tree(file.path(root, "pkgs"))

  # 7. LOCK
  lock <- write_python_lock(root, file.path(root, "LOCK"))
  build_say("== LOCK: ", nrow(lock), " packages")
  counts <- table(sprintf("%s, from %s", lock$Environment, lock$Repository))
  for (n in names(counts)) {
    build_say("  ", counts[[n]], " in ", n)
  }
  build_say(took())
  build_state_write(ctx$dir, "conda", list(
    PythonVersion = python,
    MiniforgeVersion = pins$MiniforgeVersion,
    MiniforgeSHA256 = pins$MiniforgeSHA256,
    PythonInputsSHA256 = inputs
  ))
})
