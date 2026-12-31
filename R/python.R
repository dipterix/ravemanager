PYTHON_PACKAGES <- list(
  # "nibabel" = "nibabel==4.0.2",
  "ants" = "antspyx"
)

get_python_package_name <- function(lib) {
  unlist(lapply(unlist(lib), function(x) {
    re <- PYTHON_PACKAGES[[x]]
    if (is.null(re)) { re <- x }
    re
  }))
}

# NOTE: OS-specific
# What conda installs together with numpy, for the linear algebra of RAVE's
# Python: OpenBLAS, which works in one process with R's own library. conda-forge
# gives it by itself on macOS and Linux, and Intel's MKL on Windows.
conda_blas <- function() {
  if (on_windows()) "libblas=*=*openblas"
}


#' @name configure-python
#' @title Install & Configure 'python' environment for 'RAVE'
#' @description Installs 'python' environment for 'RAVE'
#' @param python_ver python version; default is automatically determined. If
#' a specific python version is needed, please specify explicitly, for example,
#' \code{python_ver='3.8'}
#' @param env_name 'conda' environment to use; set to \code{NA} to verify
#' the default environment
#' @param verbose whether to verbose messages
#' @param ask whether to ask before resetting the 'python' environment
#' @details Use \code{ravemanager::configure_python()} to install and configure
#' python environment using \code{miniconda}. The \code{conda} binary and
#' environment will be completely isolated. This means the installation will be
#' safe and it will not affect any existing configurations on the computer.
#'
#' In this isolated environment, the following packages will be installed:
#' \code{numpy}, \code{scipy}, \code{pandas}, \code{h5py}, \code{jupyterlab},
#' \code{pynwb}, \code{mat73}, \code{mne}. You can always
#' add more \code{conda} packages via \code{rpymat::add_packages(...)} or
#' \code{pip} packages via \code{rpymat::add_packages(..., pip = TRUE)}.
#'
#' To use the 'python' environment, please run \code{rpymat::ensure_rpymat()}
#' to activate in your current session. If you are running via
#' \code{'RStudio'}, open any 'python' script and use \code{'ctrl/cmd+enter'}
#' to run line-by-line. To switch from \code{R} to \code{python} mode,
#' using command \code{rpymat::repl_python()}
#'
#' A \code{jupyterlab} will be automatically installed during the
#' configuration. To launch the \code{jupyterlab}, use
#' \code{rpymat::jupyter_launch()}
#'
#' If you want to remove this \code{conda} environment, use R command
#' \code{rpymat::remove_conda()}. This procedure is absolutely safe and
#' will not affect your other installations.
#'
#' @examples
#'
#' \dontrun{
#'
#' # -------- Install & Configure python environment for RAVE --------
#' ravemanager::configure_python()
#'
#' # Add conda packages
#' rpymat::add_packages("numpy")
#'
#' # Add pip packages
#' rpymat::add_packages("nipy", pip = TRUE)
#'
#' # -------- Activate RAVE-python environment --------
#' rpymat::ensure_rpymat()
#'
#' # run script from a temporary file
#' f <- tempfile(fileext = ".py")
#' writeLines(c(
#'   "import numpy",
#'   "print(f'numpy installed: {numpy.__version__}')"
#' ), f)
#' rpymat::run_script(f)
#'
#' # run terminal command within the environment
#' rpymat::run_command("pip list")
#'
#' # run python interactively, remember to use `exit` to exit
#' # python mode
#' rpymat::repl_python()
#'
#'
#'
#' }
#'
#' @export
validate_python <- function(verbose = TRUE, env_name = NA) {
  callr <- asNamespace("callr")

  f <- function() {}
  body(f) <- bquote({

    verbose <- .(verbose)
    env_name <- .(env_name)

    verb <- function(expr) {
      if (verbose) {
        force( expr )
      }
    }
    verb(message("Initializing python environment: "))

    rpymat <- asNamespace("rpymat")
    support_custom_env <- tryCatch({ isTRUE(rpymat$custom_env_support()) }, error = { FALSE })

    if ( support_custom_env ) {
      cleaned_env_name <- rpymat$clean_env_name(env_name = env_name)
      verb({
        message("==== Environment Name: ", cleaned_env_name, " ================================")
      })
      rpymat$ensure_rpymat(verbose = verbose, env_name = cleaned_env_name)
    } else {
      env_name <- rpymat$CONDAENV_NAME()
      verb({
        message("==== Environment Name: ", env_name, " ================================")
      })
      rpymat$ensure_rpymat(verbose = verbose)
    }


    reticulate <- asNamespace("reticulate")

    # verb({
    #   message("Trying to get installed packages...")
    # })
    # tbl <- reticulate$py_list_packages(envname = rpymat$env_path())
    # pkgs <- tbl$package
    # pkgs <- pkgs[grepl("^[a-zA-Z0-9]", pkgs)]

    # verb({
    #   message("Installed packages: ", paste(pkgs, collapse = ", "), "\n")
    # })

    # Check environment
    verb({
      message("Trying to validate packages...")
    })

    package_missing <- NULL
    for (package in c("numpy", "h5py", "mat73", "cython", "pandas", "scipy", "jupyterlab", "pynwb", "mne", "nibabel", "nipy", "ants", "antspynet")) {
      tryCatch({
        verb({ message(sprintf("  %s: ", package), appendLF = FALSE) })
        module <- reticulate$import(package)
        switch(
          package,
          mat73 = {
            verb({ message("  ", package, ": ", module$core$`__version__`) })
          },
          scipy = {
            # `import scipy` loads no compiled code; these load its Fortran modules
            reticulate$import("scipy.optimize")
            reticulate$import("scipy.integrate")
            verb({ message("  ", package, ": ", module$`__version__`) })
          }, {
            verb({ message("  ", package, ": ", module$`__version__`) })
          }
        )

      }, error = function(e) {
        # The first line of the reason, such as a library that does not load
        reason <- trimws(strsplit(conditionMessage(e), "\n", fixed = TRUE)[[1]])
        reason <- reason[nzchar(reason)]
        verb({
          message("  ", package, ": N/A", if (length(reason)) sprintf(" (%s)", reason[[1]]))
        })
        package_missing <<- c(package_missing, package)
      })
    }

    verb({
      message("========================================================================")
    })
    package_missing
  })

  package_missing <- callr$r(
    func = f,
    show = TRUE,
    spinner = interactive()
  )

  return(invisible(package_missing))
}

system_pkgpath <- function(package, ..., alternative = TRUE) {
  libpath <- get_libpaths(first = TRUE)
  re <- system.file(package = package, lib.loc = libpath)
  if (re == "" && alternative) {
    re <- system.file(package = package)
  }
  return(re)
}


#' @rdname configure-python
#' @export
configure_antspynet <- function() {
  # Internal function to configure ANTsPyx, assuming Python is configured

  if (!is_installed("rpyANTs")) {
    stop("Please install RAVE first")
  }

  rpymat <- asNamespace("rpymat")
  # The RAVE installer's Python on Linux has no conda, which this function needs
  main_env_path <- rpymat$env_path()
  if (dir.exists(main_env_path) && !is_conda_environment(main_env_path)) {
    stop("configure_antspynet() needs conda, which this RAVE installation does not have.", call. = FALSE)
  }
  support_custom_env <- tryCatch({ isTRUE(rpymat$custom_env_support()) }, error = { FALSE })
  if (!support_custom_env) { return(invisible(FALSE)) }

  ants_env_path <- rpymat$env_path(env_name = "rave-ants")
  configured <- FALSE
  if (dir.exists(ants_env_path)) {
    configured <- TRUE
  }

  options("timeout" = 60 * 30)

  if (!configured) {
    # rpymat will reinstall conda... so not a good fit
    # rpymat$configure_conda(python_ver = "3.10", env_name = "rave-ants")
    reticulate <- asNamespace("reticulate")
    reticulate$conda_create(ants_env_path, python_version = "3.10")
  }

  ravepipeline <- asNamespace("ravepipeline")
  ants_cache_root <- file.path(
    tools::R_user_dir(package = "rpyANTs", which = "data"),
    "keras", "ANTsXNet")

  envvars <- list(
    RAVE_LIB_PATH = Sys.getenv("RAVE_LIB_PATH", unset = ""),
    R_RPYMAT_CONDA_PREFIX = Sys.getenv("R_RPYMAT_CONDA_EXE", unset = ""),
    R_RPYMAT_CONDA_EXE = Sys.getenv("R_RPYMAT_CONDA_EXE", unset = "")
  )
  envvars <- envvars[vapply(envvars, function(x) {
    x != ""
  }, FALSE)]

  job <- ravepipeline$start_job(
    name = "Checking conda",
    ensure_init = TRUE,
    fun = function() {
      # install antspynet
      rpymat <- asNamespace("rpymat")
      rpymat$ensure_rpymat(env_name = "rave-ants", verbose = FALSE)

      installed_pkgs_tbl <- rpymat$list_pkgs(env_name = "rave-ants")
      return(installed_pkgs_tbl)
    },
    envvars = envvars
  )
  installed_pkgs_tbl <- ravepipeline$resolve_job(job)

  # install necessary libraries
  pkgs <- c("pip")
  if (!all(pkgs %in% installed_pkgs_tbl$package)) {
    rpymat$add_packages(get_python_package_name(pkgs),
                        env_name = "rave-ants")
  }

  if (!"antspynet" %in% installed_pkgs_tbl$package) {
    configured <- FALSE
  } else {
    version <- installed_pkgs_tbl$version[installed_pkgs_tbl$package == "antspynet"][[1]]
    if (utils::compareVersion(as.character(version), "0.3.2") < 0) {
      configured <- FALSE
    }
  }

  if (!configured) {
    # NOTE: OS-specific
    if (identical(get_os(), "darwin")) {
      try({
        rpymat$add_packages(
          packages = c("numpy<2.4", "scipy<1.16"),
          env_name = "rave-ants"
        )
      })
    }
    rpymat$add_packages(packages = "antspynet==0.3.2",
                        env_name = "rave-ants",
                        pip = TRUE)
  }

  job <- ravepipeline$start_job(
    name = "Checking ANTs data",
    ensure_init = TRUE,
    fun = function(ants_cache_root) {
      # install antspynet
      rpymat <- asNamespace("rpymat")
      rpyANTs <- asNamespace("rpyANTs")
      rpymat$ensure_rpymat(env_name = "rave-ants")

      antspynet <- rpyANTs$load_antspynet()
      inspect <- rpymat$import("inspect", convert = TRUE)
      regexp <- "['\"]([a-zA-Z0-9]+)['\"][ ]{0,}:[ ]{0,}['\"](http[s]{0,1}://.*figshare\\.com/[^'\"]*)['\"]"

      sources <- inspect$getsource(antspynet$utilities$get_pretrained_network)
      sources <- strsplit(paste(sources, collapse = "\n"), "\n")[[1]]
      sources <- sources[grepl(regexp, sources, ignore.case = TRUE)]
      m <- gregexec(regexp, text = sources, ignore.case = TRUE)
      urls <- sapply(regmatches(sources, m), function(x) {
        c(x[[2]], x[[3]])
      })
      pretrained <- data.frame(
        fileid = urls[1, ],
        filename = sprintf("%s.h5", urls[1, ]),
        url = urls[2, ]
      )
      sel <- pretrained$fileid %in% c("brainExtractionRobustT1", "dktInner", "dktOuter", "dktOuterWithSpatialPriors", "sixTissueOctantBrainSegmentationWithPriors1")
      pretrained <- pretrained[sel, ]

      sources <- inspect$getsource(antspynet$utilities$get_antsxnet_data)
      sources <- strsplit(paste(sources, collapse = "\n"), "\n")[[1]]
      sources <- sources[grepl(regexp, sources, ignore.case = TRUE)]
      m <- gregexec(regexp, text = sources, ignore.case = TRUE)
      urls <- sapply(regmatches(sources, m), function(x) {
        c(x[[2]], x[[3]])
      })

      ext <- ifelse(
        urls[1, ] %in% c("magetCerebellumxTemplate0GenericAffine"),
        ".mat", ".nii.gz"
      )

      sample_data <- data.frame(
        fileid = urls[1, ],
        filename = sprintf("%s%s", urls[1, ], ext),
        url = urls[2, ]
      )

      sel <- sample_data$fileid %in% c("croppedMni152", "croppedMni152Priors", "priorDktLabels", "S_template3")
      sample_data <- sample_data[sel, ]

      missing_data <- rbind(pretrained, sample_data)
      sel <- !file.exists(file.path(ants_cache_root, missing_data$filename))
      missing_data <- missing_data[sel, ]

      return(missing_data)
    },
    fun_args = list(ants_cache_root = ants_cache_root),
    envvars = envvars
  )

  missing_data <- ravepipeline$resolve_job(job)

  if (length(missing_data)) {
    dir.create(ants_cache_root, showWarnings = FALSE, recursive = TRUE)
    for (ii in seq_len(nrow(missing_data))) {
      row <- missing_data[ii, ]
      cat("Getting ", sQuote(row$filename), "\n", sep = "")
      utils::download.file(row$url, destfile = file.path(ants_cache_root, row$filename))
    }
  }

  rpyANTs <- asNamespace("rpyANTs")
  rpyANTs$ensure_template("mni_icbm152_nlin_asym_09a")
  rpyANTs$ensure_template("mni_icbm152_nlin_asym_09b")

  message("Done configuring ANTsPyNet")

  return(invisible(configured))
}



#' @rdname configure-python
#' @export
configure_python <- function(python_ver = "3.11", verbose = TRUE) {

  if (!is_installed("rpymat")) {
    install_packages("rpymat")
  }
  rpymat <- asNamespace("rpymat")

  # An environment without conda comes from the RAVE installer (on Linux),
  # with every package of the list below: it is only checked, and Miniforge is
  # never installed there
  env_path <- rpymat$env_path()
  if (dir.exists(env_path) && !is_conda_environment(env_path)) {
    if ( verbose ) {
      message(sprintf(
        "The Python environment %s comes from the RAVE installer and has no conda, so configure_python() only checks it.",
        env_path
      ))
    }
    return(invisible(validate_python(verbose = verbose)))
  }

  # Install conda and create a conda environment
  # current_env <- Sys.getenv("R_RPYMAT_CONDA_PREFIX", unset = "")
  # conda_exe <- Sys.getenv("R_RPYMAT_CONDA_EXE", unset = "")
  if (!dir.exists(rpymat$env_path())) {
    conda_bin <- rpymat$conda_bin()
    standalone <- TRUE
    if (length(conda_bin) == 1 && !is.na(conda_bin) && file.exists(conda_bin)) {
      standalone <- FALSE
    }

    # # fix issue on intel max
    # if( python_ver %in% c("3.9", "auto") &&
    #     identical(get_os(), "darwin") &&
    #     isTRUE(startsWith(R.version$arch, "x86")) ) {
    #   python_ver <- "3.10"
    # }

    # Increase timeout to 30min
    options("timeout" = 60 * 30)
    tryCatch({
      rpymat$configure_conda(python_ver = python_ver, packages = conda_blas(), force = TRUE, standalone = standalone)
    }, error = function(e) {
      rpymat$set_conda(temporary = TRUE)
      rpymat$miniconda_installer_url()
      reticulate <- asNamespace("reticulate")
      reticulate$install_miniconda(path = rpymat$conda_path(),
                                   update = TRUE, force = TRUE)
      rpymat$configure_conda(python_ver = python_ver, packages = conda_blas(), force = TRUE)
    })
  }

  rpymat$ensure_rpymat(verbose = verbose)

  reticulate <- asNamespace("reticulate")
  installed_pkgs_tbl <- rpymat$list_pkgs()

  # install necessary libraries
  pkgs <- c("pip", "h5py", "mat73", "numpy", "scipy", "pandas", "cython", "pkg-config", "fftw", "cmake", "dcm2niix")
  if (!all(pkgs %in% installed_pkgs_tbl$package)) {
    rpymat$add_packages(get_python_package_name(pkgs))
  }

  # install jupyter lab to the conda environment; matplotlib-base is matplotlib
  # without Qt, whose windows RAVE does not use
  pkgs <- c("notebook", "jupyterlab")
  if (!all(pkgs %in% installed_pkgs_tbl$package)) {
    try({
      rpymat$add_packages(packages = get_python_package_name(c("notebook", "numpy", "h5py", "matplotlib-base", "pandas", "jupyterlab")))
      rpymat$jupyter_register_R()
    })
  }

  # install pip-only packages if conda fails
  pkgs <- c("mne", "pynwb", "nibabel")
  pkgs <- pkgs[!pkgs %in% installed_pkgs_tbl$package]
  if (length(pkgs)) {
    for (pkg in get_python_package_name(pkgs)) {
      if ( pkg %in% pkgs ) {
        try({
          rpymat$add_packages(packages = pkg, pip = TRUE)
        })
        installed_pkgs_tbl <- rpymat$list_pkgs()
        pkgs <- pkgs[!pkgs %in% installed_pkgs_tbl$package]
      }
    }
  }

  # Make sure antspy is installed
  # pkgs <- c("antspynet", "antspyx")
  pkgs <- c("antspyx")
  pkgs <- pkgs[!pkgs %in% installed_pkgs_tbl$package]
  if (length(pkgs)) {
    # antspyx pins numpy<2.4 & scipy<1.16. Left to pip, they get replaced by PyPI
    # wheels: PyPI scipy<1.16 for macOS arm64 fails to load on macOS 27, and on
    # Windows conda no longer knows of the numpy and scipy its packages need.
    # Get the pinned versions from conda-forge first so pip keeps them.
    # NOTE: OS-specific
    if (get_os() %in% c("darwin", "windows")) {
      try({
        rpymat$add_packages(packages = c("numpy<2.4", "scipy<1.16"))
      })
    }
    for (pkg in get_python_package_name(pkgs)) {
      if ( pkg %in% pkgs ) {
        try({
          rpymat$add_packages(packages = pkg, pip = TRUE)
        })
        installed_pkgs_tbl <- rpymat$list_pkgs()
        pkgs <- pkgs[!pkgs %in% installed_pkgs_tbl$package]
      }
    }
  }


  # ants_configured <- configure_antspynet()

  # Initialize
  if ( verbose ) {
    cat("\n\n\n")
    cat("\014")
    message("\014")
  }

  validate_python(verbose = verbose)
  # if( ants_configured ) {
  #   validate_python(verbose = verbose, env_name = "rave-ants")
  # }

  if ( verbose ) {
    message("Done configuring Python for RAVE.")
  }

  set_timestamp("ravemanager_install_python", Sys.time())


}


#' @rdname configure-python
#' @export
remove_conda <- function(ask = TRUE) {
  rpymat <- asNamespace("rpymat")
  if (interactive()) {
    rpymat$remove_conda(ask = ask)
    return(invisible())
  }
  env_name <- NA
  ask <- FALSE
  if (rpymat$conda_is_user_defined()) {
    envpath <- rpymat$env_path(env_name = env_name)
    if (!dir.exists(envpath)) {
      return(invisible())
    }
    system2(
      rpymat$conda_bin(),
      args = c(sprintf("remove --prefix %s --all --yes", shQuote(envpath)))
    )
  } else {
    root <- normalizePath(rpymat$install_root(), mustWork = FALSE)
    if (!dir.exists(root)) {
      return(invisible())
    }
    unlink(root, recursive = TRUE, force = TRUE)
  }
  return(invisible())
}

#' @rdname configure-python
#' @export
ensure_rpymat <- function(env_name = NA) {
  rpymat <- asNamespace("rpymat")
  support_custom_env <- tryCatch({ isTRUE(rpymat$custom_env_support()) }, error = { FALSE })
  if ( support_custom_env ) {
    rpymat$ensure_rpymat(env_name = env_name)
  } else {
    rpymat$ensure_rpymat()
  }

}

