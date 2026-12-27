# Tests for configure_python() (R/python.R), with stand-ins for what it calls of
# rpymat: nothing is downloaded or installed.

test_that("configure_python() asks conda for OpenBLAS on Windows, and for no Qt", {
  skip_if_not_installed("rpymat")
  asked <- list()
  first_try <- TRUE
  local_mocked_bindings(
    env_path = function(...) tempfile("no-environment-"),
    conda_bin = function(...) NA_character_,
    configure_conda = function(python_ver, packages = NULL, ...) {
      asked$first <<- c(asked$first, list(packages))
      if (first_try) {
        first_try <<- FALSE
        stop("no Miniforge")
      }
    },
    set_conda = function(...) NULL,
    miniconda_installer_url = function(...) NULL,
    conda_path = function(...) tempfile("no-conda-"),
    ensure_rpymat = function(...) NULL,
    list_pkgs = function(...) data.frame(package = character(), version = character()),
    add_packages = function(packages, ...) asked$later <<- c(asked$later, packages),
    jupyter_register_R = function(...) NULL,
    .package = "rpymat"
  )
  local_mocked_bindings(install_miniconda = function(...) NULL, .package = "reticulate")
  local_mocked_bindings(validate_python = function(...) character())
  timeout <- getOption("timeout")
  on.exit(options(timeout = timeout), add = TRUE)

  configure_python(verbose = FALSE)
  blas <- if (test_on_windows()) "libblas=*=*openblas"
  # With the conda it finds, then with a Miniconda of its own
  expect_identical(asked$first, list(blas, blas))
  expect_true(all(c("numpy", "scipy", "matplotlib-base", "jupyterlab", "mne", "antspyx") %in% asked$later))
  # conda's package matplotlib brings Qt on Windows
  expect_length(grep("^(matplotlib|qt|pyside|pyqt|mkl)[0-9.<>=]*$", asked$later, value = TRUE), 0)
})
