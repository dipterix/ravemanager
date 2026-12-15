# The RAVE launcher, as `rave launcher [--port <n>] [--no-browser]` starts it
# (installer/macos/payload/bin/rave): R runs --vanilla on the build's library
# only, with rave-pkg-launcher:<BuildId> on its command line and the
# launcher's own profile applied, and sources this file. The options follow
# the word `launcher` in commandArgs(TRUE).
#
# ravemanager::start_launcher() does the work (reuses a launcher that runs
# already, or copies the app, picks the port, writes launcher.dcf and runs
# the app). Its status is this R's exit status: 0, or 75 to be restarted
# (after an install or update); 1 means the launcher failed.
local({
  fail <- function(text) {
    message("rave launcher: ", text)
    quit(save = "no", status = 1L)
  }

  port <- NULL
  browser <- TRUE
  for (arg in commandArgs(TRUE)[-1]) {
    if (identical(arg, "--no-browser")) {
      browser <- FALSE
    } else if (startsWith(arg, "--port=")) {
      value <- sub("^--port=", "", arg)
      port <- if (grepl("^[0-9]{1,5}$", value)) as.integer(value) else NA_integer_
      if (is.na(port) || port < 1024L || port > 65535L) {
        fail(sprintf("--port must be a number from 1024 to 65535, not %s.", value))
      }
    } else {
      fail(sprintf("unknown option %s.", arg))
    }
  }

  status <- tryCatch(
    ravemanager::start_launcher(port = port, launch_browser = browser),
    error = function(e) {
      message("rave launcher: ", conditionMessage(e))
      1L
    }
  )
  quit(save = "no", status = status)
})
