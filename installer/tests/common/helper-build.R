# Fixtures for the tests of the installers' build (test-build-helpers.R here,
# and macos/test-build.R). They use helper-cli.R's functions.

# A scratch folder with a HOME and a TMPDIR, removed when the calling test
# ends (made writable first: the smoke layout has read-only folders)
build_test_scratch <- function(env = parent.frame()) {
  tmp <- tempfile("rave-build-test-")
  dir.create(file.path(tmp, "home"), recursive = TRUE)
  dir.create(file.path(tmp, "tmp"))
  withr::defer({
    if (!test_on_windows()) {
      system2("/bin/chmod", c("-R", "u+w", shQuote(tmp)), stdout = FALSE, stderr = FALSE)
    }
    unlink(tmp, recursive = TRUE, force = TRUE)
  }, envir = env)
  true_path(tmp)
}

# A tiny package installed into `lib`, for the load check
build_test_package <- function(tmp, name, lib, imports = character(), fail_on_load = FALSE,
                               lib_paths = lib) {
  src <- file.path(tmp, "package sources", name)
  dir.create(file.path(src, "R"), recursive = TRUE)
  desc <- c(
    paste("Package:", name), "Version: 0.0.1", "Title: Stand-in Package for Tests",
    "Description: Used by the tests of the RAVE installer build.", "License: MIT",
    "Author: Test", "Maintainer: Test <test@example.com>"
  )
  if (length(imports)) {
    desc <- c(desc, paste("Imports:", paste(imports, collapse = ", ")))
  }
  writeLines(desc, file.path(src, "DESCRIPTION"))
  writeLines(c(sprintf("export(hello_%s)", name), sprintf("import(%s)", imports)),
             file.path(src, "NAMESPACE"))
  code <- sprintf("hello_%s <- function() 'hello'", name)
  if (fail_on_load) {
    code <- c(code, ".onLoad <- function(libname, pkgname) stop('this package cannot load')")
  }
  writeLines(code, file.path(src, "R", "code.R"))
  dir.create(lib, recursive = TRUE, showWarnings = FALSE)
  out <- withr::with_envvar(
    c(R_LIBS = paste(lib_paths, collapse = .Platform$path.sep)),
    suppressWarnings(system2(
      file.path(R.home("bin"), "R"),
      c("CMD", "INSTALL", "--no-docs", "--no-test-load", "-l", shQuote(lib), shQuote(src)),
      stdout = TRUE, stderr = TRUE
    ))
  )
  if (!file.exists(file.path(lib, name, "DESCRIPTION"))) {
    stop("R CMD INSTALL of ", name, " failed:\n", paste(out, collapse = "\n"))
  }
  invisible(file.path(lib, name))
}

# An installed package's DESCRIPTION, with these fields
build_test_description <- function(lib, name, ...) {
  dir.create(file.path(lib, name), recursive = TRUE, showWarnings = FALSE)
  fields <- t(c(Package = name, Version = "1.0", ...))
  write.dcf(fields, file.path(lib, name, "DESCRIPTION"), width = 10000, keep.white = colnames(fields))
}

# A conda-meta record as conda writes it (indent 2), with nested records (one
# with a "name" of its own); the Miniforge installer indents by 4, and indent 0
# gives the same record on one line
build_test_conda_meta <- function(prefix, name, version, channel, license = "BSD-3-Clause",
                                  indent = 2L) {
  dir.create(file.path(prefix, "conda-meta"), recursive = TRUE, showWarnings = FALSE)
  lines <- c(
    "{",
    '  "arch": null,',
    '  "build": "h0_0",',
    sprintf('  "channel": "%s",', channel),
    '  "depends": [',
    '    "python >=3.11"',
    "  ],",
    if (!is.na(license)) sprintf('  "license": "%s",', license),
    '  "link": {',
    '    "source": "/pkgs/x",',
    '    "type": 1',
    "  },",
    sprintf('  "name": "%s",', name),
    '  "paths_data": {',
    '    "paths": [',
    "      {",
    '        "_path": "lib/x",',
    '        "name": "not a package"',
    "      }",
    "    ],",
    '    "paths_version": 1',
    "  },",
    sprintf('  "url": "%s/%s-%s-h0_0.conda",', channel, name, version),
    sprintf('  "version": "%s"', version),
    "}"
  )
  depth <- nchar(sub("[^ ].*$", "", lines)) %/% 2L
  lines <- paste0(strrep(" ", depth * indent), trimws(lines, "left"))
  if (indent == 0L) {
    lines <- paste(lines, collapse = "")
  }
  writeLines(lines, file.path(prefix, "conda-meta", sprintf("%s-%s-h0_0.json", name, version)))
}

# A dist-info folder as pip (or conda) leaves it in site-packages
build_test_dist_info <- function(prefix, name, version, installer = "pip", headers = character(),
                                 direct_url = NULL) {
  dir <- file.path(env_site_packages(prefix), sprintf("%s-%s.dist-info", name, version))
  dir.create(dir, recursive = TRUE, showWarnings = FALSE)
  writeLines(c("Metadata-Version: 2.4", paste("Name:", name), paste("Version:", version), headers, "",
               "License: not a header, part of the description"), file.path(dir, "METADATA"))
  writeLines(installer, file.path(dir, "INSTALLER"))
  if (!is.null(direct_url)) {
    writeLines(direct_url, file.path(dir, "direct_url.json"))
  }
}

# A stand-in for the environment's python. `-I -B -c <code> <module>...` prints
# "<module>: No module named <module>" for each module named in
# RAVE_TEST_MISSING, and fails if any is; `-I -B -m pip check` prints
# RAVE_TEST_PIP and fails when it is set. Anything else fails, so the gate
# must run python isolated (-I) and without writing .pyc files (-B). With
# `kernel`, Jupyter's R kernel is registered in the environment. Returns the
# environment's folder. On Windows, where python.exe can't be a script, see
# build_test_real_python().
build_test_fake_python <- function(conda_root, kernel = TRUE) {
  env <- file.path(conda_root, "envs", "rave-rpymat-conda-env")
  if (kernel) {
    k <- file.path(env, "share", "jupyter", "kernels", "ir", "kernel.json")
    dir.create(dirname(k), recursive = TRUE)
    writeLines('{"argv": ["R"], "language": "R"}', k)
  }
  if (test_on_windows()) {
    build_test_real_python(env)
    return(env)
  }
  python <- file.path(env, "bin", "python")
  dir.create(dirname(python), recursive = TRUE)
  writeLines(c(
    "#!/bin/bash",
    '[ "$1 $2" = "-I -B" ] || { echo "not -I -B" >&2; exit 2; }',
    "shift 2",
    'if [ "$1" = -c ]; then',
    "  shift 2",
    "  bad=0",
    '  for m in "$@"; do',
    '    case " ${RAVE_TEST_MISSING:-} " in',
    '      *" $m "*) echo "$m: No module named $m"; bad=1 ;;',
    "    esac",
    "  done",
    "  exit $bad",
    "fi",
    'if [ "$*" = "-m pip check" ]; then',
    '  if [ -n "${RAVE_TEST_PIP:-}" ]; then echo "$RAVE_TEST_PIP"; exit 1; fi',
    '  echo "No broken requirements found."',
    "  exit 0",
    "fi",
    "exit 2"
  ), python)
  Sys.chmod(python, "0755", use_umask = FALSE)
  env
}

# The same on Windows: <env>/python.exe is a copy of the tests' Python, which
# finds stand-ins for pip and for the modules that stage check imports before
# anything else (the ._pth file next to a python.exe lists where its modules are)
build_test_real_python <- function(env) {
  python <- test_python()
  modules <- file.path(env, "stand-ins")
  for (folder in c("scipy", "pip")) {
    dir.create(file.path(modules, folder), recursive = TRUE)
    file.create(file.path(modules, folder, "__init__.py"))
  }
  missing <- c("import os", 'if __name__ in os.environ.get("RAVE_TEST_MISSING", "").split():',
               '    raise ImportError("No module named " + __name__)')
  for (module in c("numpy.py", "scipy/optimize.py", "h5py.py", "nibabel.py", "mne.py", "pynwb.py", "ants.py")) {
    writeLines(missing, file.path(modules, module))
  }
  writeLines(c("import os, sys", 'problem = os.environ.get("RAVE_TEST_PIP")',
               'print(problem or "No broken requirements found.")', "sys.exit(1 if problem else 0)"),
             file.path(modules, "pip", "__main__.py"))
  code <- "import sys; print(*(p for p in sys.path if p), sep=chr(10))"
  library <- system2(python, c("-c", shQuote(code)), stdout = TRUE)
  dlls <- Sys.glob(file.path(dirname(python), c("python3*.dll", "vcruntime*.dll")))
  file.copy(c(python, dlls), env)
  own <- grep("^python3[0-9]+[.]dll$", basename(dlls), value = TRUE)
  writeLines(c(path_entry(modules), library), file.path(env, sub("[.]dll$", "._pth", own)))
}

# Packs the file or folder `path` into the new archive `zip`, by its own name
build_test_zip <- function(zip, path) {
  withr::with_dir(dirname(path), if (test_on_windows()) {
    system2(test_python(), c("-B", "-m", "zipfile", "-c", shQuote(zip), shQuote(basename(path))))
  } else {
    utils::zip(zip, basename(path), flags = "-rq")
  })
}
