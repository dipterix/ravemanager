# NOTE: OS-specific
# Part of stage check of the RAVE .deb build (steps/check.py runs it through
# `rave run Rscript --vanilla`, so RAVE's profile sets rpymat's variables).
# Adapted from the planning test T3k (Decision 22): every module of
# validate_python()'s list, and matplotlib, PIL, requests and ssl, imported
# through rpymat in a RAVE-like session (curl, openssl and xml2 loaded, and a
# plot with text drawn, first). RAVE's library has no ragg, so the plot is
# drawn with svglite (systemfonts and textshaping) instead.
# Arguments: [<module to leave out> ...]; stage check leaves out ants on arm64,
# where the build has no antspyx. nipy and antspynet are optional, as for
# `rave configure python`: the build does not install them, so only an error
# other than "not installed" counts. Every failed import is printed with its
# module and error, and the script then ends with exit status 1.

left_out <- commandArgs(TRUE)
optional <- c("nipy", "antspynet")
modules <- c("numpy", "h5py", "mat73", "cython", "pandas", "scipy", "jupyterlab", "pynwb", "mne", "nibabel",
             "nipy", "ants", "antspynet", "matplotlib", "PIL", "requests", "ssl")
failed <- character()
short <- function(x) substr(gsub("\\s+", " ", paste(x, collapse = " ")), 1, 150)

Sys.setenv(RETICULATE_USE_MANAGED_VENV = "no")
cat("R_RPYMAT_CONDA_EXE:", Sys.getenv("R_RPYMAT_CONDA_EXE"), "\nR_RPYMAT_CONDA_PREFIX:",
    Sys.getenv("R_RPYMAT_CONDA_PREFIX"), "\n")
if (!nzchar(Sys.getenv("R_RPYMAT_CONDA_PREFIX"))) {
  failed <- c(failed, "R_RPYMAT_CONDA_PREFIX is not set: RAVE's profile was not applied")
}
for (p in c("curl", "openssl", "xml2", "svglite", "textshaping")) {
  suppressPackageStartupMessages(library(p, character.only = TRUE))
}
f <- tempfile(fileext = ".svg")
svglite::svglite(f)
plot(1:3, main = "text")
invisible(grDevices::dev.off())
invisible(rpymat::ensure_rpymat(verbose = FALSE))
for (m in modules) {
  if (m %in% left_out) {
    cat(sprintf("%-11s left out: this build does not have it\n", m))
    next
  }
  r <- tryCatch({
    mod <- reticulate::import(m)
    v <- tryCatch(reticulate::py_get_attr(mod, "__version__"), error = function(e) "?")
    paste("ok", reticulate::py_to_r(v))
  }, error = function(e) {
    message <- conditionMessage(e)
    if (m %in% optional && grepl("ModuleNotFoundError", message, fixed = TRUE)) {
      "not installed (optional, as for rave configure python)"
    } else {
      failed <<- c(failed, sprintf("%s: %s", m, short(message)))
      paste("FAILED:", message)
    }
  })
  cat(sprintf("%-11s %s\n", m, short(r)))
}
cat("Python used:", reticulate::py_config()$python, "\n")
if (length(failed)) {
  cat("FAILED (", length(failed), "):\n", paste0("  ", failed, "\n"), sep = "")
  quit(save = "no", status = 1L)
}
cat("modules passed\n")
