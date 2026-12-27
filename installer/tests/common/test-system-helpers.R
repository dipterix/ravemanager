# The helpers in R/system-helpers.R. A helper that only puts text together is
# tested for both systems on each of them (as_macos(), as_windows() in
# helper-cli.R); one that works with files or processes, on the system it runs
# on. The helpers that moved there keep their tests where they were:
# copy_tree() in test-profile-vanilla.R, link_shared_dir() (link_folder()) in
# test-profile-pkg.R, the process helpers of macOS in test-cli-sessions.R.

withr <- asNamespace("withr")

# ---- Folders -------------------------------------------------------------------

test_that("rave_paths() puts RAVE's folders in the account's Library on macOS", {
  paths <- as_macos(rave_paths("/h/with space"))
  expect_identical(paths, list(
    logs = "/h/with space/Library/Logs/RAVE",
    jobs = "/h/with space/Library/Logs/RAVE/Jobs",
    support = "/h/with space/Library/Application Support/RAVE",
    profiles = "/h/with space/Library/Application Support/RAVE/profiles"
  ))
  withr$local_envvar(HOME = "/h/me")
  expect_identical(as_macos(account_home()), "/h/me")
  expect_identical(as_macos(rave_paths()), as_macos(rave_paths("/h/me")))
})

test_that("rave_paths() puts them in the account's local application data on Windows, the profiles in the roaming one", {
  withr$local_envvar(
    HOME = "D:\\elsewhere", USERPROFILE = "C:\\Users\\Al Ice", LOCALAPPDATA = "D:\\Local Data",
    APPDATA = "\\\\server\\users\\alice\\AppData\\Roaming"
  )
  expect_identical(as_windows(account_home()), "C:/Users/Al Ice")
  expect_identical(as_windows(rave_paths()), list(
    logs = "D:/Local Data/RAVE/Logs",
    jobs = "D:/Local Data/RAVE/Logs/Jobs",
    support = "D:/Local Data/RAVE",
    profiles = "//server/users/alice/AppData/Roaming/RAVE/profiles"
  ))
  expect_identical(as_windows(account_temp_dir()), "D:/Local Data/Temp")
  # Another home (a test's) never gets the account's folders
  other <- as_windows(rave_paths("C:/h"))
  expect_identical(other$support, "C:/h/AppData/Local/RAVE")
  expect_identical(other$profiles, "C:/h/AppData/Roaming/RAVE/profiles")
  # The variables are always set; without them the usual places are taken
  withr$local_envvar(LOCALAPPDATA = NA, APPDATA = "")
  expect_identical(as_windows(rave_paths()$support), "C:/Users/Al Ice/AppData/Local/RAVE")
  expect_identical(as_windows(rave_paths()$profiles), "C:/Users/Al Ice/AppData/Roaming/RAVE/profiles")
})

test_that("profile_default_comments() is the comments folder that an installer's profile without one uses", {
  config <- list(paths = list(), build = list(root = "/rave/r4.5"))
  expect_identical(as_macos(profile_default_comments()), "~/Library/Application Support/RAVE/comments")
  expect_identical(as_macos(profile_comment_dir(config, home = "/h")), "/h/Library/Application Support/RAVE/comments")
  withr$local_envvar(USERPROFILE = "C:\\Users\\alice", LOCALAPPDATA = "D:\\Local")
  expect_identical(as_windows(profile_default_comments()), "D:/Local/RAVE/comments")
  expect_identical(as_windows(profile_comment_dir(config)), "D:/Local/RAVE/comments")
  expect_identical(as_windows(profile_comment_dir(config, home = "C:/h")), "C:/h/AppData/Local/RAVE/comments")
})

test_that("what an installation's accounts share, and the packages added, are beside the programs on macOS and with the account's files on Windows", {
  withr$local_envvar(USERPROFILE = "C:\\Users\\alice", LOCALAPPDATA = "D:\\Local")
  expect_identical(as_macos(shared_files_root("/Applications/rave/r4.6")), "/Applications/rave")
  expect_identical(as_macos(additions_file("/Applications/rave")), "/Applications/rave/profiles/additions.dcf")
  expect_identical(as_windows(shared_files_root("D:/Local/Programs/RAVE/current")), "D:/Local/RAVE")
  expect_identical(as_windows(additions_file("D:/Local/Programs/RAVE")), "D:/Local/RAVE/additions.dcf")
  expect_identical(as_windows(additions_file("D:/x", list(support = "E:/h/RAVE"))), "E:/h/RAVE/additions.dcf")
  expect_identical(as_windows(shared_snippet_dir("D:/Local/Programs/RAVE/current")),
                   "D:/Local/RAVE/UserPreferences/shared/data/R/raveio/rave-gists-main")
})

test_that("the data of a RAVE without the installer is in rave_data: the home folder's, or on Windows the one in Documents when it is there", {
  home <- cli_test_home()
  expect_identical(vanilla_rave_data(home), file_path(home, "rave_data"))
  # "~" becomes the home folder as it is spelled (R's temporary folder is
  # ".../T//Rtmp..." on macOS); the callers clean the slashes
  expect_identical(expand_vanilla_home("~/rave_data/raw_dir", home), paste0(home, "/rave_data/raw_dir"))
  dir.create(file.path(home, "Documents", "rave_data"), recursive = TRUE)
  in_documents <- file_path(home, "Documents", "rave_data")
  expect_identical(as_macos(vanilla_rave_data(home)), file_path(home, "rave_data"))
  expect_identical(as_windows(vanilla_rave_data(home)), in_documents)
  # A folder the settings name is looked for in both places
  expect_identical(as_windows(expand_vanilla_home("~/rave_data", home)), in_documents)
  if (test_on_windows()) {
    expect_identical(expand_vanilla_home("~\\rave_data", home), paste0(home, "/Documents\\rave_data"))
  }
  expect_identical(as_windows(expand_vanilla_home("~/elsewhere", home)), paste0(home, "/elsewhere"))
  expect_identical(as_windows(expand_vanilla_home("D:/data", home)), "D:/data")
})

test_that("windows_documents() is the folder the registry names", {
  skip_if_not_windows()
  # Read only: it names the folder of the account that runs the tests, which
  # may lie below the scratch user folder (setup-home.R) by its variable
  expect_true(is_full_path(windows_documents()))
  expect_false(grepl("%", windows_documents(), fixed = TRUE))
  expect_identical(windows_documents("C:/h"), "C:/h/Documents")
})

# ---- Paths ---------------------------------------------------------------------

test_that("is_full_path() takes a path that starts with / on macOS, with a drive or a network share on Windows", {
  paths <- c("/", "/Users/a b/x", "a/b", "./a", "~", "~/a", "", "C:/", "c:\\Users", "C:", "C:x", "//server/share",
             "\\\\server\\share", "//", "\\x")
  expect_identical(as_macos(is_full_path(paths)), startsWith(paths, "/"))
  expect_identical(
    paths[as_windows(is_full_path(paths))], c("C:/", "c:\\Users", "//server/share", "\\\\server\\share")
  )
  expect_identical(is_full_path(character()), logical())
  expect_identical(as_macos(full_path_start()), "/")
  expect_match(as_windows(full_path_start()), "C:/", fixed = TRUE)
})

test_that("a leading ~ is the account's home folder", {
  paths <- c("~", "~/a", "~\\a", "~alice/a", "a~", "/~/a", NA)
  expect_identical(as_macos(is_home_path(paths)), c(TRUE, TRUE, FALSE, FALSE, FALSE, FALSE, FALSE))
  expect_identical(as_windows(is_home_path(paths)), c(TRUE, TRUE, TRUE, FALSE, FALSE, FALSE, FALSE))
  withr$local_envvar(USERPROFILE = "C:\\Users\\alice")
  expect_identical(as_windows(expand_own_home(paths)),
                   c("C:/Users/alice", "C:/Users/alice/a", "C:/Users/alice\\a", "~alice/a", "a~", "/~/a", NA))
  # A profile keeps its ~ on macOS, where R reads it the same way
  expect_identical(as_macos(replace_r_home(paths)), paths)
  expect_identical(as_windows(replace_r_home("~/a")), "C:/Users/alice/a")
  expect_identical(as_windows(replace_r_home(TRUE)), TRUE)
  skip_if(test_on_windows(), "R's own ~ is elsewhere on Windows")
  expect_identical(expand_own_home("~/a"), path.expand("~/a"))
})

test_that("single_slashes() leaves one / for each run, but the two that start a network path on Windows", {
  paths <- c("/a//b\\c", "C:\\x\\\\y/", "\\\\server\\share//x", "//server/share", "a", NA)
  expect_identical(as_macos(single_slashes(paths)),
                   c("/a/b/c", "C:/x/y/", "/server/share/x", "/server/share", "a", NA))
  expect_identical(as_windows(single_slashes(paths)),
                   c("/a/b/c", "C:/x/y/", "//server/share/x", "//server/share", "a", NA))
  expect_identical(as_windows(file_path("\\\\server\\share\\", "/x")), "//server/share/x")
})

test_that("on Windows two spellings of a path are one, and a name kept for a device is none for a file", {
  expect_identical(as_windows(path_key(c("C:\\Users\\Alice", "c:/users/alice"))), rep("c:/users/alice", 2))
  expect_identical(as_macos(path_key("/Users/Alice")), "/Users/Alice")
  names <- c("nul", "CON.dcf", "com1.txt", "lpt9", "console", "com10", "a.con")
  expect_identical(vapply(names, function(name) as_windows(is_device_name(name)), NA, USE.NAMES = FALSE),
                   c(TRUE, TRUE, TRUE, TRUE, FALSE, FALSE, FALSE))
  expect_false(as_macos(is_device_name("nul")))
  expect_identical(as_windows(is_path_text(c("a/b", "a\\b", "ab"))), c(TRUE, TRUE, FALSE))
  expect_identical(as_macos(is_path_text(c("a/b", "a\\b", "ab"))), c(TRUE, FALSE, FALSE))
})

test_that("real_path() and file_key() resolve links and keep a path that is not there", {
  home <- cli_test_home()
  dir.create(file.path(home, "Some Folder"))
  link <- file.path(home, "link")
  link_folder(file.path(home, "Some Folder"), link)
  real <- normalizePath(file.path(home, "Some Folder"), winslash = "/")
  expect_identical(real_path(link), real)
  expect_identical(real_path(file.path(home, "gone")), file.path(home, "gone"))
  expect_error(real_path(file.path(home, "gone"), mustWork = TRUE))
  expect_identical(file_key(link), file_key(real))
  skip_if_not_windows()
  expect_identical(real_path(gsub("/", "\\", toupper(real), fixed = TRUE)), real)
  expect_identical(file_key(toupper(link)), file_key(real))
  expect_identical(real_path("//no-such-server/share\\x"), "//no-such-server/share/x")
})

# ---- Programs ------------------------------------------------------------------

test_that("conda's programs and environments are where each system has them", {
  env <- "/x/envs/rave-rpymat-conda-env"
  expect_identical(as_macos(conda_env_python(env)), paste0(env, "/bin/python"))
  expect_identical(as_windows(conda_env_python(env)), paste0(env, "/python.exe"))
  expect_identical(as_macos(python_folder(as_macos(conda_env_python(env)))), env)
  expect_identical(as_windows(python_folder(as_windows(conda_env_python(env)))), env)
  expect_identical(as_macos(site_packages_glob(env)), paste0(env, "/lib/python*/site-packages"))
  expect_identical(as_windows(site_packages_glob(env)), paste0(env, "/Lib/site-packages"))
  expect_identical(as_macos(conda_programs("/x")), c("/x/condabin/conda", "/x/bin/conda"))
  expect_identical(as_windows(conda_programs("/x")), c("/x/condabin/conda.bat", "/x/Scripts/conda.exe"))
})

test_that("launcher2_default_rave() is RAVE_CLI, else the installer's; launcher2_default_caddy() the installer's, else PATH's", {
  withr$local_envvar(RAVE_CLI = "/somewhere/bin/rave")
  expect_identical(as_macos(launcher2_default_rave()), "/somewhere/bin/rave")
  expect_identical(as_windows(launcher2_default_rave()), "/somewhere/bin/rave")
  withr$local_envvar(RAVE_CLI = NA)
  expect_identical(as_macos(launcher2_default_rave()), "/Applications/rave/current/bin/rave")
  installer <- "/Applications/rave/ExternBin/caddy/caddy"
  expect_identical(as_macos(launcher2_default_caddy()),
                   if (file.exists(installer)) installer else unname(Sys.which("caddy")))
  # HTTPS is off on Windows
  expect_identical(as_windows(launcher2_default_caddy()), "")
})

test_that("on Windows RAVE is looked for in the account's programs, then where an account conda cannot take has it", {
  home <- cli_test_home()
  withr$local_envvar(RAVE_CLI = NA, USERPROFILE = home, LOCALAPPDATA = file.path(home, "local"),
                     ProgramData = file.path(home, "shared"))
  usual <- file_path(home, "local", "Programs", "RAVE")
  other <- file_path(home, "shared", paste0("RAVE-", user_md5(profile_user())))
  expect_identical(utils::tail(as_windows(rave_install_roots()), 2), c(usual, other))
  expect_identical(as_windows(launcher2_default_rave()), file.path(as_windows(rave_install_roots())[[1]], "bin", "rave.exe"))
  dir.create(file.path(other, "bin"), recursive = TRUE)
  file.create(file.path(other, "bin", "rave.exe"))
  expect_identical(as_windows(launcher2_default_rave()), file.path(other, "bin", "rave.exe"))
  dir.create(file.path(usual, "bin"), recursive = TRUE)
  file.create(file.path(usual, "bin", "rave.exe"))
  expect_identical(as_windows(launcher2_default_rave()), file.path(usual, "bin", "rave.exe"))
})

test_that("the uninstaller and a folder on PATH are named as each system has them", {
  expect_identical(as_macos(uninstall_program("/rave", "/rave/r4.6")), "/rave/r4.6/uninstall.sh")
  expect_identical(as_windows(uninstall_program("C:/RAVE", "C:/RAVE/current")), "C:/RAVE/unins000.exe")
  expect_identical(as_macos(search_path_entry("/a/b")), "/a/b")
  expect_identical(as_windows(search_path_entry(c("C:/a b/c", "D:\\x"))), c("C:\\a b\\c", "D:\\x"))
})

test_that("is_program() tells a program from another file", {
  home <- cli_test_home()
  expect_false(is_program(home))
  expect_false(is_program(file.path(home, "gone.exe")))
  text <- file.path(home, "notes.txt")
  writeLines("x", text)
  expect_false(is_program(text))
  expect_true(is_program(rscript_program()))
  script <- file.path(home, "rave.py")
  writeLines("print('hi')", script)
  # On Windows such a script is run with a Python
  expect_identical(is_program(script), test_on_windows())
})

test_that("rscript_program() runs this R, and is R itself on Windows", {
  out <- system2(rscript_program(), c("--no-init-file", "-e", shQuote("cat(R.version.string)")), stdout = TRUE)
  expect_identical(out, R.version.string)
  skip_if_not_windows()
  process <- asNamespace("processx")$process$new(
    rscript_program(), c("--no-init-file", "-e", "cat(Sys.getpid())"), stdout = "|"
  )
  process$wait(30000)
  expect_identical(process$read_all_output(), as.character(process$get_pid()))
})

test_that("run_plain_r() runs R without the variables named, for that call only", {
  withr$local_envvar(RAVE_TEST_PLAIN_GONE = "here", RAVE_TEST_PLAIN_KEPT = "kept")
  code <- "cat(Sys.getenv('RAVE_TEST_PLAIN_GONE', 'unset'), Sys.getenv('RAVE_TEST_PLAIN_KEPT'))"
  out <- run_plain_r(rscript_program(), c("--no-init-file", "-e", code), unset = "RAVE_TEST_PLAIN_GONE")
  expect_identical(out, "unset kept")
  expect_identical(Sys.getenv("RAVE_TEST_PLAIN_GONE"), "here")
  expect_identical(run_plain_r(rscript_program(), c("--no-init-file", "-e", code)), "here kept")
  expect_length(run_plain_r(file.path(cli_test_home(), "no R here"), "--version"), 0L)
})

test_that("openssl_program() runs on macOS; Windows has none, and saves tokens in the format that needs none", {
  expect_identical(as_windows(openssl_program()), "")
  expect_identical(as_windows(remote_token_format()), "v2")
  expect_identical(as_macos(remote_token_format()), "v1")
  skip_if_not_macos()
  out <- system2(openssl_program(), "version", stdout = TRUE)
  expect_match(out[[1]], "SSL", fixed = TRUE)
})

test_that("curl_program() runs", {
  out <- system2(curl_program(), "--version", stdout = TRUE)
  expect_match(out[[1]], "^curl ")
})

test_that("own_addresses() gives this computer's addresses", {
  if (test_on_windows()) {
    withr$local_envvar(RAVE_PYTHON = test_python())
  } else {
    skip_if_not_installed("dipsaus")
  }
  found <- own_addresses()
  expect_true(length(found) > 0L)
  expect_match(found, "^[0-9]+([.][0-9]+){3}$")
})

test_that("only the installer's build on Windows updates with ready-made packages", {
  withr$local_envvar(RAVE_PKG_PROFILE = "/rave/profiles/default.dcf")
  expect_identical(as_macos(update_package_type()), "source")
  expect_identical(as_windows(update_package_type()), "binary")
  withr$local_envvar(RAVE_PKG_PROFILE = NA)
  expect_identical(as_windows(update_package_type()), "source")
})

test_that("pak_install() gets no sources in the installer's build on Windows, except for a package that is there only as source", {
  asked <- list()
  pak <- list(
    meta_update = function() asked[[length(asked) + 1L]] <<- list("looks for new versions", getOption("pkg.platforms", "all")),
    meta_list = function(pkg) data.frame(package = intersect(pkg, c("ready", "other"))),
    pkg_install = function(pkg, ...) {
      expect_identical(list(...), list(lib = "/lib", upgrade = TRUE, ask = FALSE, dependencies = NA))
      asked[[length(asked) + 1L]] <<- list(pkg, getOption("pkg.platforms", "all"))
    }
  )
  installs <- function(pkgs, ...) {
    asked <<- list()
    pak_install(pkgs, "/lib", upgrade = TRUE, pak = pak, ...)
    # The option is for this call only
    expect_null(getOption("pkg.platforms"))
    asked
  }
  withr$local_options(pkg.platforms = NULL)
  withr$local_envvar(RAVE_PKG_PROFILE = "/rave/profiles/default.dcf")
  ready_made <- c(R.version$platform, "*")
  expect_identical(as_windows(installs(c("ready", "other"))), list(list(c("ready", "other"), ready_made)))
  expect_identical(as_windows(installs("any::ready")), list(list("any::ready", ready_made)))
  expect_identical(as_windows(installs(c("ready", "source", "other"))),
                   list(list(c("ready", "other"), ready_made), list("source", "all")))
  expect_identical(as_windows(installs("someone/repository")), list(list("someone/repository", "all")))
  expect_identical(as_windows(installs("ready", newest = TRUE)),
                   list(list("looks for new versions", ready_made), list("ready", ready_made)))
  expect_identical(as_macos(installs(c("ready", "source"))), list(list(c("ready", "source"), "all")))
  # RAVE without the installer
  withr$local_envvar(RAVE_PKG_PROFILE = NA)
  expect_identical(as_windows(installs(c("ready", "source"))), list(list(c("ready", "source"), "all")))
})

test_that("can_replace_loaded_packages() is TRUE except on Windows", {
  expect_true(can_replace_loaded_packages("unix"))
  expect_false(can_replace_loaded_packages("windows"))
  expect_error(as_windows(job_running_words(c("ignore-running" = "true"), os = "windows")),
               "--ignore-running is not available on Windows", fixed = TRUE)
})

# ---- Files ---------------------------------------------------------------------

test_that("link_folder() links to a folder and replaces a link; read_folder_link() reads it", {
  home <- cli_test_home()
  first <- file.path(home, "first")
  second <- file.path(home, "second")
  dir.create(first)
  dir.create(second)
  writeLines("kept", file.path(first, "file"))
  link <- file.path(home, "link")
  expect_identical(read_folder_link(first), "")
  expect_true(is.na(read_folder_link(file.path(home, "gone"))))
  link_folder(first, link)
  expect_identical(read_folder_link(link), first)
  expect_identical(readLines(file.path(link, "file")), "kept")
  link_folder(second, link)
  expect_identical(read_folder_link(link), second)
  expect_identical(sort(list.files(home, all.files = TRUE, no.. = TRUE)), c("first", "link", "second"))
  expect_identical(readLines(file.path(first, "file")), "kept")
  expect_error(link_folder(first, file.path(home, "no folder", "link")), "could not make a link in", fixed = TRUE)
  # A link to a folder that is gone is still a link, and is replaced
  unlink(second, recursive = TRUE)
  target <- read_folder_link(link)
  expect_true(!is.na(target) && nzchar(target))
  link_folder(first, link)
  expect_identical(read_folder_link(link), first)
  # Removing a link never removes what it links to
  unlink(link, recursive = TRUE)
  expect_identical(readLines(file.path(first, "file")), "kept")
})

test_that("on Windows a folder's short name is not a link", {
  skip_if_not_windows()
  short <- utils::shortPathName(file.path(R.home(), "library", "translations"))
  skip_if_not(grepl("~", basename(short)), "this disk has no short names")
  expect_identical(read_folder_link(short), "")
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

test_that("on Windows replace_file() and remove_folder() wait for a program that has the file open", {
  skip_if_not_windows()
  home <- cli_test_home()
  target <- file.path(home, "folder", "state.dcf")
  dir.create(dirname(target))
  temp <- file.path(home, "state.tmp")
  # An R that has the file open for `seconds`, and says when it has
  hold <- function(seconds) {
    writeLines("Old: yes", target)
    code <- sprintf("con <- file(%s, open = 'rb'); cat('open'); flush(stdout()); Sys.sleep(%s)", deparse(target), seconds)
    process <- asNamespace("processx")$process$new(rscript_program(), c("--no-init-file", "-e", code), stdout = "|")
    process$poll_io(30000)
    process
  }
  process <- hold(1)
  on.exit(process$kill(), add = TRUE)
  writeLines("New: yes", temp)
  expect_true(replace_file(temp, target, within = 20))
  expect_identical(readLines(target), "New: yes")
  process$wait(10000)

  process <- hold(60)
  writeLines("New: yes", temp)
  expect_warning(renamed <- replace_file(temp, target, within = 0.2))
  expect_false(renamed)
  expect_identical(readLines(target), "Old: yes")
  expect_false(remove_folder(dirname(target), within = 0.2))
  process$kill()
  expect_true(remove_folder(dirname(target), within = 20))
  expect_false(dir.exists(dirname(target)))
})

test_that("on Windows a record is read again while another file takes its place", {
  skip_if_not_windows()
  home <- cli_test_home()
  path <- file.path(home, "job.dcf")
  write_state_dcf(path, c(Job = "job-1", Type = "update"))
  process <- hold_alone(path, 1)
  on.exit(process$kill(), add = TRUE)
  expect_warning(expect_error(readLines(path)), "Permission denied")
  expect_identical(read_record_lines(path, within = 20), c("Job: job-1", "Type: update"))
  process$wait(10000)

  # Not without an end, and at once when there is no such file
  process <- hold_alone(path, 60)
  expect_warning(expect_error(read_record_lines(path, within = 0.2)), "Permission denied")
  process$kill()
  started <- Sys.time()
  expect_warning(expect_error(read_record_lines(file.path(home, "gone"), within = 20)), "No such file")
  expect_lt(as.numeric(difftime(Sys.time(), started, units = "secs")), 10)

  # The records of jobs and sessions and additions.dcf are read this way
  testthat::local_mocked_bindings(read_record_lines = function(path) c("Package: r-foo", "Build: b1"))
  expect_identical(read_state_dcf(path), c(Package = "r-foo", Build = "b1"))
  expect_identical(read_additions(path)$Package, "r-foo")
})

test_that("remove_folder() removes a folder with what is in it, never what a link in it links to", {
  home <- cli_test_home()
  kept <- file.path(home, "kept")
  folder <- file.path(home, "folder")
  dir.create(kept)
  dir.create(folder)
  writeLines("x", file.path(kept, "file"))
  link_folder(kept, file.path(folder, "link"))
  expect_true(remove_folder(folder))
  expect_false(dir.exists(folder))
  expect_identical(list.files(kept), "file")
  expect_true(remove_folder(folder))
})

# ---- Processes -----------------------------------------------------------------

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

test_that("on Windows stop_launcher() ends a process's standard input, which the launcher is told to stop at", {
  expect_identical(as_macos(stop_launcher_env()), character())
  expect_identical(as_windows(stop_launcher_env()), c(RAVE_LAUNCHER2_STOP_ON_EOF = "yes"))
  skip_if_not_windows()
  process <- asNamespace("processx")$process$new(
    rscript_program(), c("--no-init-file", "-e", "cat('up'); flush(stdout()); x <- readLines(file('stdin')); quit(status = 7)"),
    stdin = "|", stdout = "|"
  )
  on.exit(process$kill(), add = TRUE)
  process$poll_io(30000)
  expect_true(process$is_alive())
  stop_launcher(process)
  process$wait(10000)
  expect_identical(process$get_exit_status(), 7L)
  expect_no_error(stop_launcher(process))
})

test_that("on Windows ps_value() reads a process, and gives NA for one that has ended", {
  skip_if_not_windows()
  process <- asNamespace("processx")$process$new(
    rscript_program(), c("--no-init-file", "-e", "# mark: a \"quoted\" word", "-e", "Sys.sleep(60)", "last word")
  )
  on.exit(process$kill(), add = TRUE)
  pid <- process$get_pid()
  expect_identical(ps_value(pid, "stat"), "R")
  expect_match(ps_value(pid, "command"), "-e # mark: a \"quoted\" word -e Sys.sleep(60) last word", fixed = TRUE)
  expect_identical(ps_value(pid, "uid"), ps_value(Sys.getpid(), "uid"))
  expect_identical(ps_value(pid, "user"), Sys.info()[["user"]])
  expect_match(ps_value(pid, "lstart"), "^[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2}[.][0-9]{6}$")
  expect_identical(ps_value(pid, "lstart"), ps_value(pid, "lstart"))
  expect_true(etime_seconds(ps_value(pid, "etime")) < 60)
  expect_true(is.na(ps_value(pid, "pgid")))
  expect_true(process_alive(pid))
  # `process` still holds the ended one, whose pid no other program gets
  process$kill()
  process$wait(5000)
  for (field in c("stat", "command", "lstart", "etime", "uid", "user")) {
    expect_true(is.na(ps_value(pid, field)), label = field)
  }
  for (pid in list(0L, -1L, NA, "x", integer(), 4000000L)) {
    expect_true(is.na(ps_value(pid, "stat")))
  }
})

test_that("on Windows the tables of processes hold this R and its children, with their parents", {
  skip_if_not_windows()
  process <- asNamespace("processx")$process$new(rscript_program(), c("--no-init-file", "-e", "Sys.sleep(60)"))
  on.exit(process$kill(), add = TRUE)
  pid <- process$get_pid()
  table <- process_table()
  expect_named(table, c("pid", "ppid", "pgid", "uid", "start"))
  expect_true(all(c(pid, Sys.getpid()) %in% table$pid))
  row <- table[table$pid == pid, ]
  expect_identical(row$ppid, Sys.getpid())
  expect_identical(row$start, ps_value(pid, "lstart"))
  expect_identical(row$uid, 1L)
  expect_true(all(is.na(table$pgid)))
  # A parent is an older process of the table
  parents <- table[match(table$ppid[table$ppid != 0L], table$pid), ]
  expect_false(anyNA(parents$pid))
  commands <- process_command_table()
  expect_named(commands, c("pid", "uid", "command"))
  expect_identical(commands$command[commands$pid == pid], ps_value(pid, "command"))
})

test_that("on Windows port_owner() names the program that listens on a port, and send_signal() ends one", {
  skip_if_not_windows()
  port <- free_port()
  expect_null(port_owner(port))
  expect_null(port_owner(NA))
  process <- asNamespace("processx")$process$new(
    rscript_program(), c("--no-init-file", "-e", paste0("srv <- serverSocket(", port, "); cat('up'); flush(stdout()); Sys.sleep(60)")),
    stdout = "|"
  )
  on.exit(process$kill(), add = TRUE)
  process$poll_io(30000)
  owner <- port_owner(port)
  expect_identical(owner[["pid"]], as.character(process$get_pid()))
  expect_match(owner[["command"]], "^Rscript|^Rterm")
  send_signal("TERM", process$get_pid())
  process$wait(5000)
  expect_false(process$is_alive())
  expect_no_error(send_signal("KILL", c(process$get_pid(), -5L, NA)))
})

test_that("a port that nothing listens on is known at once", {
  skip_on_cran()
  port <- free_port()
  # macOS needs no look
  expect_identical(port_is_closed(port), test_on_windows())
  started <- Sys.time()
  expect_false(port_answers(port, timeout = 2))
  expect_lt(as.numeric(difftime(Sys.time(), started, units = "secs")), 2)
  server <- serverSocket(port)
  on.exit(close(server))
  expect_false(port_is_closed(port))
  # Nothing is known without netstat
  withr$local_envvar(SystemRoot = cli_test_home())
  expect_false(as_windows(port_is_closed(free_port())))
})

test_that("on Windows a session's process is the one with the marker below `rave start`", {
  skip_if_not_windows()
  marker <- sprintf("test-marker:%d", sample.int(1e8, 1))
  child <- sprintf("system2(%s, c('-e', shQuote('# %s'), '-e', shQuote('Sys.sleep(60)')))", deparse(rscript_program()), marker)
  process <- asNamespace("processx")$process$new(rscript_program(), c("--no-init-file", "-e", child), cleanup_tree = TRUE)
  on.exit(process$kill_tree(), add = TRUE)
  # The parent's own command line holds the marker too, in the code it runs
  pid <- process$get_pid()
  deadline <- Sys.time() + 30
  repeat {
    session <- session_process_pid(pid, marker)
    if ((!is.na(session) && session != pid) || Sys.time() > deadline) break
    Sys.sleep(0.1)
  }
  expect_false(identical(session, pid))
  expect_match(ps_value(session, "command"), paste("-e #", marker), fixed = TRUE)
  table <- process_table()
  expect_identical(table$ppid[match(session, table$pid)], pid)
  expect_true(is.na(session_process_pid(pid, "no such marker")))
  # Itself when nothing below it has the marker; and never another's
  expect_identical(session_process_pid(session, marker), session)
  expect_true(is.na(session_process_pid(Sys.getpid(), "no such marker")))
})

test_that("windows_etime() writes a time as ps does, and windows_start_text() the same time everywhere", {
  now <- as.POSIXct("2026-12-26 12:00:00", tz = "UTC")
  ago <- function(seconds) windows_etime(now - seconds, now)
  expect_identical(vapply(c(0, 59, 61, 3600, 86399, 90061, -5), ago, ""),
                   c("00:00", "00:59", "01:01", "01:00:00", "23:59:59", "1-01:01:01", "00:00"))
  expect_identical(etime_seconds(ago(90061)), 90061)
  withr$local_timezone("America/New_York")
  expect_identical(windows_start_text(now + 0.25), "2026-12-26 12:00:00.250000")
})

test_that("code on a command line is as each system shows it", {
  expect_identical(as_macos(code_on_command_line("a b")), "a~+~b")
  expect_identical(as_windows(code_on_command_line("a b")), "a b")
})

test_that("keep_output_private() lets an R print on, and a program that runs on after it not hold its output", {
  code <- paste(
    child_package_code(),
    "ns$keep_output_private()",
    "p <- asNamespace('processx')$process$new(ns$rscript_program(), c('--no-init-file', '-e', 'Sys.sleep(20)'), cleanup = FALSE)",
    "cat('child', p$get_pid(), '\\n')", sep = "; "
  )
  took <- system.time(
    out <- system2(rscript_program(), c("--no-init-file", "-e", shQuote(code)), stdout = TRUE, stderr = FALSE)
  )[["elapsed"]]
  line <- grep("^child [0-9]+", out, value = TRUE)
  expect_length(line, 1L)
  pid <- as.integer(sub("^child ([0-9]+).*$", "\\1", line))
  on.exit(send_signal("KILL", pid), add = TRUE)
  expect_true(process_alive(pid))
  expect_true(took < 19)
})
