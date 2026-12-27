# The fake installation of the tests of the `rave` command, for test-scripts.R
source(if (file.exists("../cli/helper-fake-root.R")) "../cli/helper-fake-root.R" else "installer/tests/cli/helper-fake-root.R",
       local = TRUE)
# http_status() and the rest of macOS's own
source(file.path(fake_root_state$installer, "R", "helpers.R"), local = FALSE)
