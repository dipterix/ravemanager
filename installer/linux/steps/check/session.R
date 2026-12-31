# NOTE: OS-specific
# Part of stage check of the RAVE .deb build (steps/check.py runs it through
# `rave run Rscript --vanilla`, so RAVE's profile is applied as in a session).
# Adapted from the planning test T3h (Decision 22): a RAVE-like R session that
# loads R's packages, draws plots and uses HTTPS, with Python loaded in the
# same process through rpymat, in one of two orders:
#   r-first   R's side, then Python's, then R's again
#   py-first  Python's side, then R's
# Arguments: <order> [<Python module to leave out> ...]; stage check leaves out
# ants on arm64, where the build has no antspyx. RAVE's library has no ragg, so
# the text plot of T3h's ragg is drawn with svglite (systemfonts and
# textshaping) instead. Every failed import or call is printed with its module
# and error, and the script then ends with exit status 1.

args <- commandArgs(TRUE)
if (!length(args) || !args[[1]] %in% c("r-first", "py-first")) {
  stop("Usage: session.R r-first|py-first [<Python module to leave out> ...]", call. = FALSE)
}
order <- args[[1]]
left_out <- args[-1]
url <- "https://cloud.r-project.org/"
failed <- character()
short <- function(x) substr(gsub("\\s+", " ", paste(x, collapse = " ")), 1, 200)

# Runs `expr`; on an error keeps "<label> <what>: <error>" and returns NULL
attempt <- function(label, what, expr) {
  tryCatch(expr, error = function(e) {
    failed <<- c(failed, sprintf("[%s] %s: %s", label, what, short(conditionMessage(e))))
    NULL
  })
}

r_side <- function(label) {
  for (p in c("Rcpp", "stringi", "filearray", "ravetools", "curl", "openssl",
              "xml2", "png", "systemfonts", "textshaping", "svglite")) {
    attempt(label, paste("R package", p), suppressPackageStartupMessages(library(p, character.only = TRUE)))
  }
  f1 <- tempfile(fileext = ".png")
  f2 <- tempfile(fileext = ".svg")
  r1 <- attempt(label, "cairo plot", {
    grDevices::png(f1, type = "cairo")
    plot(1:10, main = "cairo text")
    grDevices::dev.off()
    if (!isTRUE(file.size(f1) > 0)) stop("the plot file is empty")
    "ok"
  })
  r2 <- attempt(label, "svglite plot", {
    svglite::svglite(f2)
    plot(1:10, main = "svglite text")
    grDevices::dev.off()
    if (!isTRUE(file.size(f2) > 0)) stop("the plot file is empty")
    "ok"
  })
  r3 <- attempt(label, "curl HTTPS", {
    status <- curl::curl_fetch_memory(url)$status_code
    if (status != 200) stop("HTTP status ", status)
    status
  })
  r4 <- attempt(label, "solve", {
    x <- crossprod(matrix(rnorm(400), 20))
    if (!isTRUE(all.equal(diag(20), unname(solve(x) %*% x)))) stop("solve(x) %*% x is not the identity")
    "TRUE"
  })
  cat(sprintf("[%s] R: cairo plot %s | svglite plot %s | curl HTTPS %s | solve %s\n", label,
              short(r1 %||% "FAILED"), short(r2 %||% "FAILED"), short(r3 %||% "FAILED"), short(r4 %||% "FAILED")))
}

`%||%` <- function(x, y) if (is.null(x)) y else x

python_tests <- c(
  ssl_https = "import ssl, urllib.request\nr = '%s, status %s' % (ssl.OPENSSL_VERSION, urllib.request.urlopen('https://cloud.r-project.org/', timeout=30).status)",
  hashlib = "import hashlib\nr = hashlib.sha256(b'x').hexdigest()[:8]",
  sqlite3 = "import sqlite3\nr = sqlite3.connect(':memory:').execute('select sqlite_version()').fetchone()[0]",
  numpy = "import numpy as np\na = np.random.rand(50, 50)\nu, s, vt = np.linalg.svd(a)\nassert np.allclose(u @ np.diag(s) @ vt, a), 'svd does not give a back'\nr = '%s, svd True' % np.__version__",
  scipy = "import numpy as np, scipy, scipy.linalg, scipy.signal, scipy.ndimage, scipy.optimize\nd = round(float(scipy.linalg.det(np.eye(3) * 2)), 1)\nassert d == 8.0, 'det is %s' % d\nr = '%s, det %s' % (scipy.__version__, d)",
  h5py = "import h5py, tempfile, numpy as np\np = tempfile.mktemp(suffix='.h5')\nf = h5py.File(p, 'w'); f['x'] = np.arange(5); f.close()\nr = '%s, read %s' % (h5py.__version__, h5py.File(p, 'r')['x'][()].sum())",
  pandas = "import pandas as pd\nr = '%s, sum %s' % (pd.__version__, pd.DataFrame({'a': [1, 2]}).a.sum())",
  matplotlib = "import matplotlib\nmatplotlib.use('Agg')\nimport matplotlib.pyplot as plt, tempfile, os\nfig, ax = plt.subplots(); ax.set_title('text'); ax.plot([1, 2])\np = tempfile.mktemp(suffix='.png'); fig.savefig(p)\nassert os.path.getsize(p) > 1000, 'the plot file is too small'\nr = '%s, savefig True' % matplotlib.__version__",
  pillow = "import PIL\nfrom PIL import Image, ImageDraw\nim = Image.new('RGB', (40, 20)); ImageDraw.Draw(im).text((1, 1), 'ab')\nr = PIL.__version__",
  ants = "import sys, ants\nimg = ants.image_read(ants.get_ants_data('r16'))\nr = '%s, shape %s, ssl imported: %s' % (ants.__version__, img.shape, 'ssl' in sys.modules)",
  requests = "import requests\ns = requests.get('https://cloud.r-project.org/', timeout=30).status_code\nassert s == 200, 'HTTP status %s' % s\nr = '%s, status %s' % (requests.__version__, s)"
)

py_side <- function(label) {
  if (is.null(attempt(label, "rpymat::ensure_rpymat()", rpymat::ensure_rpymat(verbose = FALSE)))) {
    return(invisible())
  }
  for (n in names(python_tests)) {
    if (n %in% left_out) {
      cat(sprintf("[%s] python %-10s left out: this build does not have it\n", label, n))
      next
    }
    r <- attempt(label, paste("python", n), {
      rpymat::run_pystring(python_tests[[n]])
      as.character(reticulate::py_to_r(reticulate::py_eval("r")))
    })
    cat(sprintf("[%s] python %-10s %s\n", label, n, short(r %||% "FAILED")))
  }
}

Sys.setenv(RETICULATE_USE_MANAGED_VENV = "no")
cat("R_RPYMAT_CONDA_EXE:", Sys.getenv("R_RPYMAT_CONDA_EXE"), "\nR_RPYMAT_CONDA_PREFIX:",
    Sys.getenv("R_RPYMAT_CONDA_PREFIX"), "\n")
if (!nzchar(Sys.getenv("R_RPYMAT_CONDA_PREFIX"))) {
  failed <- c(failed, "R_RPYMAT_CONDA_PREFIX is not set: RAVE's profile was not applied")
}
if (order == "r-first") {
  r_side("R first")
  py_side("Python second")
  r_side("R again")
} else {
  py_side("Python first")
  r_side("R second")
}
attempt("end", "reticulate::py_config()", {
  cfg <- reticulate::py_config()
  cat("Python used:", cfg$python, "| version", cfg$version_string, "| libpython", cfg$libpython, "\n")
})
mapped <- unique(basename(sub(".* ", "", grep(
  "libssl|libcrypto|libharfbuzz|libfreetype|libpython|libtiff|libjpeg|libopenblas|libblas",
  readLines("/proc/self/maps"), value = TRUE))))
cat("Mapped libraries:", mapped, "\n")
if (length(failed)) {
  cat("FAILED (", length(failed), "):\n", paste0("  ", failed, "\n"), sep = "")
  quit(save = "no", status = 1L)
}
cat("session", order, "passed\n")
