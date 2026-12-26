# Stage setup of the RAVE installer build for Windows (build.py runs it).
# steps/setup.py runs after it.
#
# Writes the two documents of the setup program into tmp/documents, from the
# facts the earlier stages recorded, the library's DESCRIPTION files and the
# LOCK files of the two Pythons:
#   license.txt   what the setup shows before it installs, and what it installs
#   readme.html   the Read Me, which the setup installs too
# Their templates are in installer/windows/resources.

source(Sys.getenv("RAVE_BUILD_HELPERS"))

local({
  ctx <- build_context()
  facts <- build_state_need(build_state_read(ctx$dir), c(
    "RVersion", "RMinor", "PipelinesCommit", "GistsCommit", "Templates", "PandocVersion", "PythonVersion",
    "MiniforgeVersion", "NodeVersion", "WebView2Version"
  ))
  packages <- package_licenses(ctx$library)
  lock <- function(root) as.data.frame(read.dcf(file.path(root, "LOCK")), stringsAsFactors = FALSE)
  python <- lock(ctx$roots$conda)
  # A line for each package
  lines <- function(d, where = "") {
    paste(sprintf("%s %s%s: %s (%s)", d$Package, d$Version, where, d$License, d$Repository), collapse = "\n")
  }
  text <- function(...) paste(readLines(file.path(...), warn = FALSE, encoding = "UTF-8"), collapse = "\n")

  values <- list(
    BUILD_ID = ctx$id, R_VERSION = facts[["RVersion"]], R_MINOR = facts[["RMinor"]],
    PIPELINES_COMMIT = facts[["PipelinesCommit"]], GISTS_COMMIT = facts[["GistsCommit"]],
    TEMPLATES = facts[["Templates"]], PANDOC_VERSION = facts[["PandocVersion"]],
    PYTHON_VERSION = facts[["PythonVersion"]], MINIFORGE_VERSION = facts[["MiniforgeVersion"]],
    NODE_VERSION = facts[["NodeVersion"]],
    RAVEMANAGER_VERSION = packages$Version[packages$Package == "ravemanager"],
    RAVEMANAGER_LICENSE = text(ctx$checkout, "LICENSE.md"),
    PACKAGE_COUNT = nrow(packages), PACKAGES = lines(packages),
    SMALL_PYTHON_PACKAGES = lines(lock(ctx$roots$python)),
    PYTHON_PACKAGE_COUNT = nrow(python), PYTHON_PACKAGES = lines(python, paste0(" in ", python$Environment)),
    NODE_LICENSE = text(ctx$roots$nodejs, "LICENSE"), WEBVIEW2_VERSION = facts[["WebView2Version"]],
    WEBVIEW2_LICENSE = text(ctx$roots$app, "ExternBin", "webview2", "LICENSE.txt"),
    FREESURFER_LICENSE = text(common_license(ctx$checkout, "FreeSurfer")),
    GPL_LICENSE = text(common_license(ctx$checkout, "GPL-3.0"))
  )
  documents <- file.path(ctx$tmp, "documents")
  remove_tree(documents)
  dir.create(documents, recursive = TRUE)
  for (name in c("license.txt", "readme.html")) {
    filled <- fill_template(readLines(file.path(ctx$installer, "resources", name), encoding = "UTF-8"),
                            if (name == "readme.html") lapply(values, html_escape) else values)
    # The setup reads a text file as UTF-8 when it begins with this mark
    if (name == "license.txt") {
      filled[[1]] <- paste0("\ufeff", filled[[1]])
    }
    path <- file(file.path(documents, name), open = "wb")
    writeLines(enc2utf8(filled), path, useBytes = TRUE)
    close(path)
  }
  build_state_write(ctx$dir, "documents", list(PackageCount = nrow(packages)))
  build_say("Wrote license.txt and readme.html in ", documents, ": ", nrow(packages), " R packages, ",
            nrow(python), " of Python")
})
