# On Windows, a scratch user folder for the whole test run. RAVE's folders and
# R's own are there in %LOCALAPPDATA% and %APPDATA%, which a test that forgets
# to set them would otherwise take from the account that runs the tests.
# (On macOS a test sets HOME, and the tests of `rave` set it for all they run.)
if (test_on_windows()) {
  asNamespace("withr")$local_envvar(home_vars(cli_test_home()), .local_envir = testthat::teardown_env())
}
