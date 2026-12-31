# NOTE: OS-specific
# Part of stage check of the RAVE .deb build, for amd64 only (a build for arm64
# has no antspyx). steps/check.py runs it through `rave run Rscript --vanilla`,
# so RAVE's profile sets rpymat's variables.
# Adapted from the planning test T3m (Decision 22), without its tryCatch and
# withCallingHandlers modes (the tryCatch mode shows issue I10): in a RAVE-like
# session (curl, openssl and xml2 loaded, and a plot with text drawn, first;
# svglite, because RAVE's library has no ragg), ravecore's activate_ants() is
# called as YAEL calls it, and then rpyANTs runs a SyN and an Affine
# registration of antspyx's sample images r16 and r64, and applies the forward
# and the inverse transforms. Every failed call is printed with its step and
# error, and the script then ends with exit status 1.

failed <- character()
short <- function(x) substr(gsub("\\s+", " ", paste(x, collapse = " ")), 1, 220)
attempt <- function(what, expr) {
  tryCatch(expr, error = function(e) {
    failed <<- c(failed, sprintf("%s: %s", what, short(conditionMessage(e))))
    cat(what, "FAILED:", conditionMessage(e), "\n")
    NULL
  })
}

Sys.setenv(RETICULATE_USE_MANAGED_VENV = "no")
cat("R_RPYMAT_CONDA_EXE:", Sys.getenv("R_RPYMAT_CONDA_EXE"), "\nR_RPYMAT_CONDA_PREFIX:",
    Sys.getenv("R_RPYMAT_CONDA_PREFIX"), "\n")
for (p in c("curl", "openssl", "xml2", "svglite")) {
  suppressPackageStartupMessages(library(p, character.only = TRUE))
}
f <- tempfile(fileext = ".svg")
svglite::svglite(f)
plot(1:3)
invisible(grDevices::dev.off())

ravecore:::activate_ants(verbose = FALSE)
cat("activate_ants returned\n")
ants <- attempt("rpyANTs::load_ants()", rpyANTs::load_ants())
if (!is.null(ants)) {
  cat("python:", reticulate::py_config()$python, "\n")
  fixed <- ants$image_read(ants$get_ants_data("r16"))
  moving <- ants$image_read(ants$get_ants_data("r64"))
  mi <- function(a, b) {
    round(reticulate::py_to_r(ants$image_similarity(a, b, metric_type = "MattesMutualInformation")), 3)
  }
  before <- mi(fixed, moving)
  cat("similarity before:", before, "(more negative is a better match)\n")
  for (type in c("SyN", "Affine")) {
    attempt(paste(type, "registration"), {
      t0 <- Sys.time()
      reg <- rpyANTs::ants_registration(fixed = fixed, moving = moving, type_of_transform = type,
                                        outprefix = file.path(tempdir(), paste0(type, "_")))
      fwd <- reticulate::py_to_r(reg$fwdtransforms)
      inv <- reticulate::py_to_r(reg$invtransforms)
      if (!length(fwd) || !length(inv)) stop("the registration gave no transforms")
      warped <- ants$apply_transforms(fixed = fixed, moving = moving, transformlist = reg$fwdtransforms)
      back <- ants$apply_transforms(fixed = moving, moving = fixed, transformlist = reg$invtransforms)
      after <- mi(fixed, warped)
      if (!(after < before)) stop(sprintf("the similarity did not improve (%s before, %s after)", before, after))
      cat(sprintf("%-6s %.1f s; forward: %s; inverse: %s; similarity after: %s; inverse applied: %s\n", type,
                  as.numeric(difftime(Sys.time(), t0, units = "secs")), paste(basename(unlist(fwd)), collapse = " "),
                  paste(basename(unlist(inv)), collapse = " "), after, paste(unlist(back$shape), collapse = "x")))
    })
  }
}
if (length(failed)) {
  cat("FAILED (", length(failed), "):\n", paste0("  ", failed, "\n"), sep = "")
  quit(save = "no", status = 1L)
}
cat("registration passed\n")
