# The helpers in R/system-helpers.R: the macOS side of each, then the Windows
# side of all of them, with on_windows() mocked to TRUE. The helpers that
# moved there keep their tests where they were: copy_tree() in
# test-profile-vanilla.R, link_shared_dir() (link_folder()) in
# test-profile-pkg.R, the process helpers in test-cli-sessions.R.

test_that("rave_paths() puts RAVE's folders in the account's Library", {
  home <- cli_test_home()
  paths <- rave_paths(home)
  expect_identical(paths$logs, file_path(home, "Library", "Logs", "RAVE"))
  expect_identical(paths$jobs, file_path(home, "Library", "Logs", "RAVE", "Jobs"))
  expect_identical(paths$support, file_path(home, "Library", "Application Support", "RAVE"))
  expect_identical(paths$profiles, file_path(home, "Library", "Application Support", "RAVE", "profiles"))
})

test_that("profile_default_comments() is the comments folder that an installer's profile without one uses", {
  expect_identical(profile_default_comments(), "~/Library/Application Support/RAVE/comments")
  home <- cli_test_home()
  config <- list(paths = list(), build = list(root = file.path(home, "rave", "r4.5")))
  expect_identical(profile_comment_dir(config, home = home),
                   file_path(home, "Library", "Application Support", "RAVE", "comments"))
})

test_that("is_full_path() takes only a path that starts with /", {
  expect_identical(
    is_full_path(c("/", "/Users/a b/x", "a/b", "./a", "~", "~/a", "")),
    c(TRUE, TRUE, FALSE, FALSE, FALSE, FALSE, FALSE)
  )
  expect_identical(is_full_path(character()), logical())
})

test_that("conda_env_python() is the environment's bin/python", {
  expect_identical(conda_env_python("/x/envs/rave-rpymat-conda-env"), "/x/envs/rave-rpymat-conda-env/bin/python")
})

test_that("launcher2_default_rave() is RAVE_CLI, else the installer's; launcher2_default_caddy() the installer's, else PATH's", {
  old <- Sys.getenv("RAVE_CLI", unset = NA)
  on.exit(if (is.na(old)) Sys.unsetenv("RAVE_CLI") else Sys.setenv(RAVE_CLI = old), add = TRUE)
  Sys.setenv(RAVE_CLI = "/somewhere/bin/rave")
  expect_identical(launcher2_default_rave(), "/somewhere/bin/rave")
  Sys.unsetenv("RAVE_CLI")
  expect_identical(launcher2_default_rave(), "/Applications/rave/current/bin/rave")
  installer <- "/Applications/rave/ExternBin/caddy/caddy"
  expect_identical(launcher2_default_caddy(), if (file.exists(installer)) installer else unname(Sys.which("caddy")))
})

test_that("rscript_program() runs this R", {
  out <- system2(rscript_program(), c("--no-init-file", "-e", shQuote("cat(R.version.string)")), stdout = TRUE)
  expect_identical(out, R.version.string)
})

test_that("run_plain_r() runs R without the variables named, for that call only", {
  Sys.setenv(RAVE_TEST_PLAIN_GONE = "here", RAVE_TEST_PLAIN_KEPT = "kept")
  on.exit(Sys.unsetenv(c("RAVE_TEST_PLAIN_GONE", "RAVE_TEST_PLAIN_KEPT")), add = TRUE)
  code <- "cat(Sys.getenv('RAVE_TEST_PLAIN_GONE', 'unset'), Sys.getenv('RAVE_TEST_PLAIN_KEPT'))"
  out <- run_plain_r(rscript_program(), c("--no-init-file", "-e", code), unset = "RAVE_TEST_PLAIN_GONE")
  expect_identical(out, "unset kept")
  expect_identical(Sys.getenv("RAVE_TEST_PLAIN_GONE"), "here")
  expect_identical(run_plain_r(rscript_program(), c("--no-init-file", "-e", code)), "here kept")
  expect_length(run_plain_r(file.path(cli_test_home(), "no R here"), "--version"), 0L)
})

test_that("link_folder() links to a folder and replaces a link in one step; read_folder_link() reads it", {
  home <- cli_test_home()
  first <- file.path(home, "first")
  second <- file.path(home, "second")
  dir.create(first)
  dir.create(second)
  link <- file.path(home, "link")
  expect_identical(read_folder_link(first), "")
  expect_true(is.na(read_folder_link(file.path(home, "gone"))))
  link_folder(first, link)
  expect_identical(read_folder_link(link), first)
  link_folder(second, link)
  expect_identical(read_folder_link(link), second)
  expect_identical(sort(list.files(home, all.files = TRUE, no.. = TRUE)), c("first", "link", "second"))
  expect_error(link_folder(first, file.path(home, "no folder", "link")), "could not make a link in", fixed = TRUE)
})

test_that("replace_file() renames a file over another, and a folder to a new name", {
  home <- cli_test_home()
  target <- file.path(home, "state.dcf")
  temp <- file.path(home, ".state.dcf.tmp")
  writeLines("Old: yes", target)
  writeLines("New: yes", temp)
  expect_true(replace_file(temp, target))
  expect_identical(readLines(target), "New: yes")
  expect_false(file.exists(temp))
  folder <- file.path(home, "folder")
  dir.create(folder)
  writeLines("x", file.path(folder, "file"))
  expect_true(replace_file(folder, file.path(home, "moved")))
  expect_identical(readLines(file.path(home, "moved", "file")), "x")
  expect_false(suppressWarnings(replace_file(file.path(home, "gone"), file.path(home, "elsewhere"))))
})

test_that("stop_launcher() stops a process with SIGTERM, and a process that has ended is no error", {
  skip_if_not_macos()
  processx <- asNamespace("processx")
  process <- processx$process$new("/bin/sleep", "30")
  on.exit(process$kill(), add = TRUE)
  stop_launcher(process)
  process$wait(5000)
  expect_false(process$is_alive())
  expect_identical(process$get_exit_status(), -15L)
  expect_no_error(stop_launcher(process))
})

test_that("openssl_program() runs", {
  skip_if_not_macos()
  out <- system2(openssl_program(), "version", stdout = TRUE)
  expect_match(out[[1]], "SSL", fixed = TRUE)
})

test_that("can_replace_loaded_packages() is TRUE except on Windows", {
  expect_true(can_replace_loaded_packages("unix"))
  expect_false(can_replace_loaded_packages("windows"))
})

test_that("on Windows each helper stops until its Windows side is written, except those with an answer", {
  testthat::local_mocked_bindings(on_windows = function(os = .Platform$OS.type) TRUE)
  old <- Sys.getenv("RAVE_CLI", unset = NA)
  on.exit(if (is.na(old)) Sys.unsetenv("RAVE_CLI") else Sys.setenv(RAVE_CLI = old), add = TRUE)
  Sys.unsetenv("RAVE_CLI")
  home <- cli_test_home()
  calls <- list(
    stop_launcher = function() stop_launcher(NULL),
    openssl_program = function() openssl_program(),
    rave_paths = function() rave_paths(home),
    profile_default_comments = function() profile_default_comments(),
    conda_env_python = function() conda_env_python(home),
    launcher2_default_rave = function() launcher2_default_rave(),
    is_full_path = function() is_full_path("/a"),
    ps_value = function() ps_value(Sys.getpid(), "pid"),
    ps_lines = function() ps_lines("pid"),
    process_table = function() process_table(),
    process_command_table = function() process_command_table(),
    port_owner = function() port_owner(1L),
    send_signal = function() send_signal(0, Sys.getpid()),
    rscript_program = function() rscript_program(),
    read_folder_link = function() read_folder_link(home),
    link_folder = function() link_folder(home, file.path(home, "link")),
    copy_tree = function() copy_tree(home, file.path(home, "copy")),
    run_plain_r = function() run_plain_r("Rscript", "--version"),
    replace_file = function() replace_file(file.path(home, "a"), file.path(home, "b"))
  )
  for (name in names(calls)) {
    expect_error(calls[[name]](), sprintf("not on Windows yet: %s()", name), fixed = TRUE)
  }
  expect_false(file.exists(file.path(home, "link")))
  expect_false(file.exists(file.path(home, "copy")))
  # The answers Windows has already: no Caddy (HTTPS is off there), no package
  # replaced while RAVE runs, and RAVE_CLI still names the rave command
  expect_identical(launcher2_default_caddy(), "")
  expect_false(can_replace_loaded_packages())
  expect_error(job_running_words(c("ignore-running" = "true")), "--ignore-running is not available on Windows",
               fixed = TRUE)
  Sys.setenv(RAVE_CLI = "C:/RAVE/rave.exe")
  expect_identical(launcher2_default_rave(), "C:/RAVE/rave.exe")
})
