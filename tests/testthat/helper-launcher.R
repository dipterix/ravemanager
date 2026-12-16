# Shared fixtures for the launcher helper tests: nothing here touches the real
# ~/Library/Logs/RAVE or ~/Library/Application Support/RAVE; every root is a
# temporary folder.

# Skips a test that needs macOS's /bin/ps, /bin/kill, /usr/sbin/lsof or
# process groups: the launcher helpers are macOS-only
skip_if_not_macos <- function() {
  testthat::skip_if_not(identical(Sys.info()[["sysname"]], "Darwin"), "the launcher runs on macOS only")
}

# Scratch homes are removed when the test R session ends
launcher_test_homes <- new.env(parent = emptyenv())
reg.finalizer(launcher_test_homes, function(e) {
  unlink(unlist(mget(ls(e), envir = e), use.names = FALSE), recursive = TRUE)
}, onexit = TRUE)

launcher_test_home <- function() {
  home <- tempfile("launcher-home-")
  dir.create(home, recursive = TRUE)
  assign(basename(home), home, envir = launcher_test_homes)
  home
}

# Kills a process, and its process group when it leads one. Tests call
# `on.exit(kill_process_group(pid), add = TRUE)` for every child they start.
kill_process_group <- function(pid) {
  system2("/bin/kill", c("-KILL", "--", paste0("-", pid)), stdout = FALSE, stderr = FALSE)
  system2("/bin/kill", c("-KILL", pid), stdout = FALSE, stderr = FALSE)
  invisible()
}

# A pkg profile (one with build/root) whose folders all live under `root`
make_launcher_profile <- function(root, name = "installer.dcf", extra = list(),
                                  runtime = file.path(root, "runtime", "{user_md5}")) {
  share_root <- file.path(root, "share")
  dir.create(share_root, recursive = TRUE, showWarnings = FALSE)
  fields <- c(
    "build/root" = root,
    "paths/share_root" = share_root,
    "paths/runtime_root" = runtime,
    "paths/data" = file.path(root, "data"),
    "paths/raw" = file.path(root, "raw"),
    "paths/bids" = file.path(root, "bids")
  )
  for (key in names(extra)) {
    fields[[key]] <- extra[[key]]
  }
  # the build record `profile_problems()` looks for
  minor <- sprintf("%s.%s", R.version$major, strsplit(R.version$minor, ".", fixed = TRUE)[[1]][[1]])
  write.dcf(
    data.frame(BuildId = "2026.12.1", RVersion = paste(R.version$major, R.version$minor, sep = "."),
               RMinor = minor, stringsAsFactors = FALSE),
    file.path(root, "BUILD")
  )
  path <- file.path(root, name)
  record <- matrix(unname(fields), nrow = 1, dimnames = list(NULL, names(fields)))
  write.dcf(record, path, width = 10000, keep.white = names(fields))
  path
}

# Starts `Rscript -e <marker comment> -e <code>` in a process group of its own
# and returns its pid once `code` has written it to a file. The caller must
# kill it: `on.exit(kill_process_group(pid), add = TRUE)`.
spawn_marked_r <- function(code, marker = NULL) {
  pidfile <- tempfile("pid-")
  code <- paste0("writeLines(as.character(Sys.getpid()), ", deparse(pidfile), "); ", code)
  args <- c("-e", shQuote("setpgrp(0,0); exec @ARGV"),
            file.path(R.home("bin"), "Rscript"))
  if (length(marker)) {
    args <- c(args, "-e", shQuote(paste("#", marker)))
  }
  args <- c(args, "-e", shQuote(code))
  system2("/usr/bin/perl", args, wait = FALSE, stdout = FALSE, stderr = FALSE)
  for (i in seq_len(300)) {
    if (file.exists(pidfile)) {
      pid <- suppressWarnings(as.integer(readLines(pidfile, warn = FALSE)))
      if (length(pid) == 1 && !is.na(pid)) {
        break
      }
    }
    Sys.sleep(0.1)
  }
  testthat::expect_true(file.exists(pidfile))
  pid <- as.integer(readLines(pidfile, warn = FALSE))
  pid
}

# A port nothing listens on
free_port <- function() {
  for (i in 1:50) {
    port <- sample(30000:60000, 1)
    ok <- tryCatch({
      srv <- serverSocket(port)
      close(srv)
      TRUE
    }, error = function(e) FALSE)
    if (ok) {
      return(port)
    }
  }
  stop("no free port")
}

# R code for a child that answers every request with `HTTP/1.0 200`
http_server_code <- function(port) {
  sprintf(paste0(
    "srv <- serverSocket(%d); repeat { con <- socketAccept(srv, blocking = TRUE, open = 'r+'); ",
    "try(readLines(con, n = 1), silent = TRUE); ",
    "try({ writeLines(c('HTTP/1.0 200 OK', ''), con, sep = '\\r\\n'); flush(con) }, silent = TRUE); ",
    "close(con) }"
  ), port)
}

# R code that makes `ns` this package's namespace in a child R: the source
# tree's code through pkgload when the tests run from a checkout
# (test_file(load_package = "source"), devtools::test()), else the installed
# package with this R's library paths (R CMD check)
child_package_code <- function() {
  path <- getNamespaceInfo(asNamespace("ravemanager"), "path")
  if (length(list.files(file.path(path, "R"), pattern = "[.][Rr]$"))) {
    testthat::skip_if_not_installed("pkgload")
    return(sprintf(
      "ns <- asNamespace('pkgload')$load_all(%s, quiet = TRUE, helpers = FALSE, attach_testthat = FALSE)$env",
      deparse(path)
    ))
  }
  sprintf(".libPaths(%s); ns <- asNamespace('ravemanager')", paste(deparse(.libPaths()), collapse = ""))
}
