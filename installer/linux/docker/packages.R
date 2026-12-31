# Installs the R packages that RAVE's installer tests (installer/tests) load, into R's
# first library: for the test image of installer/linux/docker.py (Dockerfile), and for
# the linux job of .github/workflows/installer-tests.yaml. Run as root on Ubuntu:
#
#   Rscript installer/linux/docker/packages.R
#
# The packages come from Posit Package Manager (P3M), ready-made for this Ubuntu release,
# and RAVE's own packages from r-universe, which has newer versions of the RAVE packages
# that are on CRAN too, as ravemanager::install() gives them to RAVE's users. pak installs
# them, each in its newest version (upgrade = TRUE): otherwise pak takes an older package
# that is ready-made over a newer one that it would have to build. pak itself comes from
# P3M through install.packages(), with the user agent that P3M documents, because P3M
# sends R's own installer a source package otherwise. pak never installs Ubuntu packages
# here (pkg.sysreqs), includes the packages that hold C++ headers only
# (pkg.include_linkingto), and does not ask Bioconductor.

# The packages of installer/tests/starter.R and part.R, those that the tests load or skip
# without, and rave with its dependencies, which the fake RAVE library of the tests of
# the `rave` command links to (installer/tests/cli/helper-fake-root.R)
packages <- c(
  "testthat", "withr", "R6", "cli", "processx", "ps", "pkgload", "jsonlite", "yaml",
  "httpuv", "later", "openssl", "docopt", "rmarkdown", "pak", "rpymat", "rave"
)

release <- readLines("/etc/os-release")
codename <- sub("^VERSION_CODENAME=", "", grep("^VERSION_CODENAME=", release, value = TRUE))
if (length(codename) != 1L || !nzchar(codename)) {
  stop("/etc/os-release names no VERSION_CODENAME.")
}
p3m <- sprintf("https://packagemanager.posit.co/cran/__linux__/%s/latest", codename)

if (!nzchar(system.file(package = "pak"))) {
  options(HTTPUserAgent = sprintf("R/%s R (%s)", getRversion(), paste(
    getRversion(), R.version$platform, R.version$arch, R.version$os
  )))
  utils::install.packages("pak", repos = p3m)
}

options(
  repos = c(raveieeg = "https://rave-ieeg.r-universe.dev", CRAN = p3m),
  pkg.sysreqs = FALSE,
  pkg.include_linkingto = TRUE,
  pkg.use_bioconductor = FALSE
)
started <- Sys.time()
installed <- pak::pkg_install(packages, upgrade = TRUE, ask = FALSE)
compiled <- installed$package[installed$platform == "source" & !installed$lib_status %in% "current"]
cat(sprintf(
  "\npak installed %d packages in %.0f seconds; from source: %s\n",
  nrow(installed), as.numeric(difftime(Sys.time(), started, units = "secs")),
  if (length(compiled)) paste(sort(compiled), collapse = ", ") else "none"
))

# Each package must load
failed <- character()
for (package in packages) {
  loaded <- tryCatch({
    suppressPackageStartupMessages(loadNamespace(package))
    TRUE
  }, error = function(e) {
    message(package, ": ", conditionMessage(e))
    FALSE
  })
  if (!loaded) {
    failed <- c(failed, package)
  }
}
if (length(failed)) {
  stop("These packages do not load: ", paste(failed, collapse = ", "))
}
cat("Every package loads.\n")
