# The helpers in R/system-helpers.R. A helper that only puts text together is
# tested for every system on each of them (as_macos(), as_windows() and
# as_linux() in helper-cli.R); one that works with files or processes, on the
# system it runs on. The helpers that moved there keep their tests where they were:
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

test_that("rave_paths() puts them in the account's XDG folders on Linux, whatever the XDG variables say", {
  withr$local_envvar(XDG_DATA_HOME = "/elsewhere/data", XDG_STATE_HOME = "/elsewhere/state")
  expect_identical(as_linux(rave_paths("/h/with space")), list(
    logs = "/h/with space/.local/state/RAVE/Logs",
    jobs = "/h/with space/.local/state/RAVE/Logs/Jobs",
    support = "/h/with space/.local/share/RAVE",
    profiles = "/h/with space/.local/share/RAVE/profiles"
  ))
  # The launcher's folders follow them
  withr$local_envvar(HOME = "/h/me", RAVE_LAUNCHER2_HOME = NA, RAVE_LAUNCHER2_COMMENTS = NA)
  expect_identical(as_linux(launcher2_home()), "/h/me/.local/share/RAVE/launcher2")
  expect_identical(as_linux(launcher2_comment_dirs("/h/me"))[["launcher"]], "/h/me/.local/share/RAVE/comments")
  # and so does the comments folder of an installer's profile without paths/comments
  config <- list(paths = list(), build = list(root = "/opt/rave/current"))
  expect_identical(as_linux(profile_default_comments()), "~/.local/share/RAVE/comments")
  expect_identical(as_linux(profile_comment_dir(config, home = "/h/me")), "/h/me/.local/share/RAVE/comments")
})

test_that("on Linux the account's temporary folder is a folder of its own in TMPDIR, else in /tmp", {
  # rave-<the first 8 characters of the MD5 of the account's name>: md5("alice") is
  # 6384e2b2184bcbf58eccf10ca7a6563c
  withr$local_envvar(TMPDIR = "/scratch/me")
  expect_identical(as_linux(account_temp_dir("alice")), "/scratch/me/rave-6384e2b2")
  withr$local_envvar(TMPDIR = NA)
  expect_identical(as_linux(account_temp_dir("alice")), "/tmp/rave-6384e2b2")
  expect_identical(as_linux(account_temp_dir()), file.path("/tmp", paste0("rave-", user_md5(Sys.info()[["user"]]))))
})

test_that("on Linux a runtime folder that cannot be made falls back to one in the account's own temporary folder", {
  temp <- cli_test_home()
  withr$local_envvar(TMPDIR = temp)
  # A file where the runtime folder's parent should be
  blocker <- file.path(temp, "a file")
  file.create(blocker)
  wanted <- file.path(blocker, "runtime")
  fallback <- file.path(temp, paste0("rave-", user_md5(Sys.info()[["user"]])), "rave-runtime")
  expect_warning(got <- as_linux(ensure_runtime_dir(wanted)),
                 sprintf("RAVE's runtime folder %s cannot be created; using %s instead.", wanted, fallback), fixed = TRUE)
  expect_identical(got, fallback)
  # It is made with the account's folder that holds it
  expect_true(dir.exists(fallback))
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
  # may lie below the scratch user folder (part.R) by its variable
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

test_that("on Linux the launcher runs the .deb's rave and Caddy, and the uninstaller is apt's command", {
  withr$local_envvar(RAVE_CLI = NA)
  expect_identical(as_linux(launcher2_default_rave()), "/opt/rave/current/bin/rave")
  installer <- "/opt/rave/ExternBin/caddy/caddy"
  expect_identical(as_linux(launcher2_default_caddy()),
                   if (file.exists(installer)) installer else unname(Sys.which("caddy")))
  expect_identical(as_linux(uninstall_program("/opt/rave", "/opt/rave/current")), "sudo apt remove rave")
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

# A stand-in for systemd-run in a folder of its own: it prints `version` as
# `systemd-run --version` does, and writes a line to the file `asked` next to
# it each time it runs
fake_systemd_run <- function(version) {
  folder <- file.path(cli_test_home(), "bin")
  dir.create(folder)
  program <- file.path(folder, "systemd-run")
  writeLines(c(
    "#!/bin/sh",
    sprintf("printf 'asked\\n' >> '%s'", file.path(folder, "asked")),
    sprintf("printf 'systemd %d (%d.4-1ubuntu1)\\n+PAM +AUDIT +SELINUX\\n'", version, version)
  ), program)
  Sys.chmod(program, "0755", use_umask = FALSE)
  program
}

test_that("detached_command() starts a job runner in a systemd scope of its own only on Linux under the launcher's service", {
  skip_if(test_on_windows(), "systemd-run is for Linux")
  runner <- c("/r/bin/Rscript", "--no-init-file", "-e", "x <- '$HOME'", "job-runner")
  withr$local_envvar(RAVE_LAUNCHER_SERVICE = NA)
  expect_identical(as_linux(detached_command(runner[[1]], runner[-1])), runner)
  withr$local_envvar(RAVE_LAUNCHER_SERVICE = "systemd")
  expect_identical(as_macos(detached_command(runner[[1]], runner[-1])), runner)
  for (version in c(249L, 255L, 259L)) {
    program <- fake_systemd_run(version)
    withr$local_envvar(PATH = dirname(program))
    expect_identical(as_linux(detached_command(runner[[1]], runner[-1])), c(
      program, "--user", "--scope", "--quiet", "--collect",
      if (version >= 254L) "--expand-environment=no",
      "--", runner
    ))
    # The version is read once
    as_linux(detached_command(runner[[1]], runner[-1]))
    expect_identical(readLines(file.path(dirname(program), "asked")), "asked")
  }
  # Without systemd-run the words stay as they are
  withr$local_envvar(PATH = cli_test_home())
  expect_identical(as_linux(detached_command(runner[[1]], runner[-1])), runner)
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

test_that("openssl_program() runs on macOS and Linux; Windows has none, and saves tokens in the format that needs none", {
  expect_identical(as_windows(openssl_program()), "")
  expect_identical(as_windows(remote_token_format()), "v2")
  expect_identical(as_macos(remote_token_format()), "v1")
  # NOTE: OS-specific
  skip_if(test_on_windows(), "Windows has no openssl program")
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

# ---- Packages on Linux ---------------------------------------------------------

test_that("p3m_user_agent() is the user agent in the form that Posit Package Manager documents", {
  agent <- p3m_user_agent()
  expect_true(startsWith(agent, sprintf("R/%s R (", getRversion())))
  expect_match(agent, R.version$platform, fixed = TRUE)
  expect_true(endsWith(agent, ")"))
})

test_that("on Linux pak_install() lets pak plan LinkingTo packages and never run sudo, for that call only", {
  seen <- list()
  pak <- list(pkg_install = function(pkg, ...) {
    seen[[length(seen) + 1L]] <<- list(getOption("pkg.include_linkingto"), getOption("pkg.sysreqs"))
  })
  installs <- function(code) {
    seen <<- list()
    code
    seen
  }
  withr$local_options(pkg.include_linkingto = NULL, pkg.sysreqs = NULL)
  withr$local_envvar(RAVE_PKG_PROFILE = NA)
  expect_identical(installs(as_linux(pak_install("xml2", "/lib", upgrade = TRUE, pak = pak))), list(list(TRUE, FALSE)))
  expect_null(getOption("pkg.include_linkingto"))
  expect_null(getOption("pkg.sysreqs"))
  expect_identical(installs(as_macos(pak_install("xml2", "/lib", upgrade = TRUE, pak = pak))), list(list(NULL, NULL)))
  expect_identical(installs(as_windows(pak_install("xml2", "/lib", upgrade = TRUE, pak = pak))), list(list(NULL, NULL)))
  # A value that was set before is put back
  withr$local_options(pkg.sysreqs = TRUE)
  as_linux(pak_install("xml2", "/lib", upgrade = TRUE, pak = pak))
  expect_true(getOption("pkg.sysreqs"))
})

test_that("os_release() reads /etc/os-release, and get_mirror() takes Posit Package Manager's packages for any Ubuntu release", {
  folder <- cli_test_home()
  ubuntu <- file.path(folder, "ubuntu")
  writeLines(c(
    'PRETTY_NAME="Ubuntu Resolute Raccoon"', 'NAME="Ubuntu"', 'VERSION_ID="26.04"', "ID=ubuntu",
    "ID_LIKE=debian", "VERSION_CODENAME=resolute", "# a comment", ""
  ), ubuntu)
  release <- os_release(ubuntu)
  expect_identical(release[["ID"]], "ubuntu")
  expect_identical(release[["VERSION_CODENAME"]], "resolute")
  expect_identical(release[["NAME"]], "Ubuntu")
  expect_identical(os_release(file.path(folder, "none")), character())
  debian <- file.path(folder, "debian")
  writeLines(c('NAME="Debian GNU/Linux"', "ID=debian", "VERSION_CODENAME=trixie"), debian)

  read <- os_release
  file <- ubuntu
  local_mocked_bindings(get_os = function() "linux", os_release = function(path = "/etc/os-release") read(file))
  withr$local_options(ravemanager.os.release = NULL)
  p3m <- "https://packagemanager.posit.co/cran/__linux__/%s/latest"
  mirrors <- get_mirror()
  expect_identical(mirrors[["RSPM"]], sprintf(p3m, "resolute"))
  expect_identical(mirrors[["raveieeg"]], "https://rave-ieeg.r-universe.dev")
  expect_identical(mirrors[["CRAN"]], "https://cloud.r-project.org")
  # The codename of another system is no Ubuntu release
  file <- debian
  expect_false(any(grepl("trixie", get_mirror(), fixed = TRUE)))
  # The option takes any codename, before the file
  withr$local_options(ravemanager.os.release = "noble")
  expect_identical(get_mirror()[["RSPM"]], sprintf(p3m, "noble"))
})

test_that("on_debian_like() is true on Linux for Ubuntu, Debian and the systems built on them, where apt installs packages", {
  folder <- cli_test_home()
  release <- function(name, lines) {
    path <- file.path(folder, name)
    writeLines(lines, path)
    path
  }
  ubuntu <- release("ubuntu", c('NAME="Ubuntu"', "ID=ubuntu", "ID_LIKE=debian", "VERSION_CODENAME=noble"))
  debian <- release("debian", c('NAME="Debian GNU/Linux"', "ID=debian", "VERSION_CODENAME=trixie"))
  mint <- release("mint", c('NAME="Linux Mint"', "ID=linuxmint", 'ID_LIKE="ubuntu debian"'))
  fedora <- release("fedora", c('NAME="Fedora Linux"', "ID=fedora", 'VERSION_ID=43'))
  rocky <- release("rocky", c('NAME="Rocky Linux"', 'ID="rocky"', 'ID_LIKE="rhel centos fedora"'))
  for (path in c(ubuntu, debian, mint)) {
    expect_true(as_linux(on_debian_like(path)), label = basename(path))
  }
  for (path in c(fedora, rocky, file.path(folder, "none"))) {
    expect_false(as_linux(on_debian_like(path)), label = basename(path))
  }
  # Other systems are never Ubuntu, whatever the file says
  expect_false(as_macos(on_debian_like(ubuntu)))
  expect_false(as_windows(on_debian_like(ubuntu)))
})

# A stand-in for pak's functions about Ubuntu packages: the R packages need
# libfftw3-dev (ravetools), libxml2-dev (xml2, ravecore), pkg-config and
# libcurl4-openssl-dev, and tomledit and yaml12 need Rust. pkg-config is
# installed, libxml2-dev was removed (status "rc"), and another installed
# package provides libcurl4-openssl-dev, in the column `column`.
fake_sysreqs_pak <- function(column = "provides", rust = TRUE, fails = FALSE) {
  rustup <- "[ $(which cargo) ] || (curl https://sh.rustup.rs -sSf | sh -s -- -y)"
  list(
    pkg_sysreqs = function(pkg, ...) {
      if (fails) {
        stop("Could not resolve host:\n  cloud.r-project.org")
      }
      list(
        os = "linux", distribution = "ubuntu", version = "24.04",
        pre_install = c("apt-get -y update", if (rust) rustup),
        install_scripts = "apt-get -y install libfftw3-dev libxml2-dev pkg-config libcurl4-openssl-dev",
        post_install = character(),
        packages = data.frame(
          sysreq = c("fftw3", "libxml2", "pkgconfig", "libcurl", "rust"),
          packages = I(list("ravetools", c("xml2", "ravecore"), c("ravetools", "xml2"), "curl",
                            c("tomledit", "yaml12"))),
          pre_install = I(list(character(), character(), character(), character(), if (rust) rustup else character())),
          system_packages = I(list("libfftw3-dev", "libxml2-dev", "pkg-config", "libcurl4-openssl-dev", character())),
          post_install = I(list(character(), character(), character(), character(), character()))
        )
      )
    },
    sysreqs_list_system_packages = function() {
      table <- data.frame(
        status = c("ii", "ii", "rc", "ii"),
        package = c("pkg-config", "libcurl-alt-dev", "libxml2-dev", "zlib1g"),
        version = "1"
      )
      table[[column]] <- I(list(character(), "libcurl4-openssl-dev", character(), character()))
      table
    }
  )
}

test_that("pak_system_requirements() lists the Ubuntu packages that are missing, and for which R packages", {
  for (column in c("provides", "capabilities")) {
    found <- pak_system_requirements(c("ravetools", "xml2"), pak = fake_sysreqs_pak(column))
    expect_identical(found, list(
      missing = c("libfftw3-dev", "libxml2-dev"),
      command = "sudo apt-get install -y libfftw3-dev libxml2-dev",
      by_package = list(`libfftw3-dev` = "ravetools", `libxml2-dev` = c("ravecore", "xml2")),
      rust = TRUE, note = ""
    ))
  }
  expect_false(pak_system_requirements("xml2", pak = fake_sysreqs_pak(rust = FALSE))$rust)
  # Nothing missing: no command
  pak <- fake_sysreqs_pak()
  listed <- pak$sysreqs_list_system_packages()
  listed$status <- "ii"
  pak$sysreqs_list_system_packages <- function() rbind(listed, data.frame(
    status = "ii", package = "libfftw3-dev", version = "1", provides = I(list(character()))
  ))
  none <- pak_system_requirements("ravetools", pak = pak)
  expect_identical(none$missing, character())
  expect_identical(none$command, "")
  expect_length(none$by_package, 0L)
})

test_that("pak_system_requirements() gives an empty list and the reason when pak fails", {
  found <- pak_system_requirements("xml2", pak = fake_sysreqs_pak(fails = TRUE))
  expect_identical(found$missing, character())
  expect_identical(found$command, "")
  expect_false(found$rust)
  expect_identical(
    found$note,
    "RAVE could not check which Ubuntu packages the R packages need: Could not resolve host: cloud.r-project.org"
  )
})

test_that("cli_system_requirements() writes its answer as the last line of standard output, and pak's words to standard error", {
  skip_if_not_installed("jsonlite")
  json <- asNamespace("jsonlite")
  asked <- NULL
  # Ubuntu, whatever system runs the test: the answer is empty elsewhere
  local_mocked_bindings(
    os_release = function(path = "/etc/os-release") c(ID = "ubuntu", ID_LIKE = "debian"),
    update_rave_packages = function() c("ravetools", "xml2"),
    get_mirror = function(...) c(CRAN = "https://cran.example.org"),
    pak_system_requirements = function(packages, ...) {
      asked <<- list(packages = packages, repos = getOption("repos"))
      cat("pak prints this\n")
      list(missing = c("libfftw3-dev", "libxml2-dev"), command = "sudo apt-get install -y libfftw3-dev libxml2-dev",
           by_package = list(`libfftw3-dev` = "ravetools", `libxml2-dev` = c("ravecore", "xml2")), rust = TRUE, note = "")
    }
  )
  withr$local_options(repos = c(CRAN = "https://before.example.org"))
  err <- utils::capture.output(out <- utils::capture.output(status <- as_linux(cli_system_requirements())), type = "message")
  expect_identical(status, 0L)
  expect_length(out, 1L)
  answer <- json$fromJSON(out[[1]], simplifyVector = FALSE)
  expect_identical(answer, list(
    missing = list("libfftw3-dev", "libxml2-dev"),
    command = "sudo apt-get install -y libfftw3-dev libxml2-dev",
    by_package = list(`libfftw3-dev` = list("ravetools"), `libxml2-dev` = list("ravecore", "xml2")),
    rust = TRUE, note = ""
  ))
  expect_true("pak prints this" %in% err)
  # Without packages, those update_rave() installs, with its repositories, for that call only
  expect_identical(asked, list(packages = c("ravetools", "xml2"), repos = c(CRAN = "https://cran.example.org")))
  expect_identical(getOption("repos"), c(CRAN = "https://before.example.org"))
  utils::capture.output(as_linux(cli_system_requirements("rpymat")))
  expect_identical(asked$packages, "rpymat")

  # A failure is a note, and the command still succeeds
  local_mocked_bindings(get_mirror = function(...) stop("no network"))
  out <- utils::capture.output(status <- as_linux(cli_system_requirements("xml2")))
  expect_identical(status, 0L)
  answer <- json$fromJSON(out[[length(out)]], simplifyVector = FALSE)
  expect_identical(answer$missing, list())
  expect_identical(answer$note, "RAVE could not check which Ubuntu packages the R packages need: no network")

  # macOS, Windows and Linux other than Ubuntu and Debian have no Ubuntu
  # packages, and pak is not asked
  asked <- NULL
  empty <- '{"missing":[],"command":"","by_package":{},"rust":false,"note":""}'
  expect_identical(utils::capture.output(as_macos(cli_system_requirements("xml2"))), empty)
  expect_identical(utils::capture.output(as_windows(cli_system_requirements())), empty)
  local_mocked_bindings(os_release = function(path = "/etc/os-release") c(ID = "fedora"))
  expect_identical(utils::capture.output(as_linux(cli_system_requirements("xml2"))), empty)
  expect_null(asked)
})

test_that("R used directly on Ubuntu prints the missing Ubuntu packages and the command, and asks nothing", {
  found <- list(missing = c("libfftw3-dev", "libxml2-dev"), command = "sudo apt-get install -y libfftw3-dev libxml2-dev",
                by_package = list(`libfftw3-dev` = "ravetools", `libxml2-dev` = c("ravecore", "xml2")), rust = TRUE, note = "")
  asked <- NULL
  # Ubuntu, whatever system runs the test
  local_mocked_bindings(
    os_release = function(path = "/etc/os-release") c(ID = "ubuntu", ID_LIKE = "debian"),
    is_installed = function(pkg) TRUE,
    pak_system_requirements = function(packages, ...) {
      asked <<- list(packages = packages, repos = getOption("repos"))
      found
    }
  )
  withr$local_options(repos = c(CRAN = "https://before.example.org"))
  withr$local_envvar(RAVE_PKG_PROFILE = NA)
  said <- paste(capture_messages(as_linux(report_system_requirements(c("ravetools", "xml2"), c(CRAN = "/repo")))),
                collapse = "")
  expect_match(said, "  libfftw3-dev (for ravetools)\n", fixed = TRUE)
  expect_match(said, "  libxml2-dev (for ravecore, xml2)\n", fixed = TRUE)
  expect_match(said, "  sudo apt-get install -y libfftw3-dev libxml2-dev\n", fixed = TRUE)
  expect_match(said, "tomledit and yaml12 need the Rust compiler", fixed = TRUE)
  expect_identical(asked, list(packages = c("ravetools", "xml2"), repos = c(CRAN = "/repo")))
  expect_identical(getOption("repos"), c(CRAN = "https://before.example.org"))
  # Under the `rave` command, which checks by itself, and on other systems,
  # Linux other than Ubuntu and Debian included: nothing
  asked <- NULL
  expect_silent(as_macos(report_system_requirements("xml2", c(CRAN = "/repo"))))
  local_mocked_bindings(os_release = function(path = "/etc/os-release") c(ID = "fedora"))
  expect_silent(as_linux(report_system_requirements("xml2", c(CRAN = "/repo"))))
  expect_null(asked)
  local_mocked_bindings(os_release = function(path = "/etc/os-release") c(ID = "ubuntu", ID_LIKE = "debian"))
  withr$local_envvar(RAVE_PKG_PROFILE = "/opt/rave/profiles/default.dcf")
  expect_silent(as_linux(report_system_requirements("xml2", c(CRAN = "/repo"))))
  expect_null(asked)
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
  # NOTE: OS-specific
  skip_if(test_on_windows(), "Windows has no SIGTERM; the next test is Windows's")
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

test_that("on macOS and Linux port_owner() names this R when it listens on a port, with the system's own lsof", {
  skip_on_cran()
  # NOTE: OS-specific
  # The lsof that port_owner() runs: /usr/sbin/lsof on macOS; on Linux
  # /usr/bin/lsof (Ubuntu's), else the one on PATH
  skip_if(test_on_windows(), "Windows asks the package ps")
  lsof <- if (test_on_linux()) c("/usr/bin/lsof", unname(Sys.which("lsof"))) else "/usr/sbin/lsof"
  skip_if_not(any(nzchar(lsof) & file.exists(lsof)), "no lsof")
  port <- free_port()
  expect_null(port_owner(port))
  server <- serverSocket(port)
  on.exit(close(server), add = TRUE)
  expect_identical(port_owner(port)[["pid"]], as.character(Sys.getpid()))
})

test_that("on Linux port_owner() asks Ubuntu's lsof, else the one on PATH", {
  skip_if(test_on_windows(), "Windows asks the package ps")
  skip_if(file.exists("/usr/bin/lsof"), "Ubuntu's lsof is there, and it comes first")
  folder <- cli_test_home()
  writeLines(c("#!/bin/sh", 'if [ "$2" = "-iTCP:8080" ]; then printf "p4242\\ncfake-server\\n"; fi'),
             file.path(folder, "lsof"))
  Sys.chmod(file.path(folder, "lsof"), "0755", use_umask = FALSE)
  withr$local_envvar(PATH = folder)
  expect_identical(as_linux(port_owner(8080L)), c(pid = "4242", command = "fake-server"))
  expect_null(as_linux(port_owner(8081L)))
  withr$local_envvar(PATH = cli_test_home())
  expect_null(as_linux(port_owner(8080L)))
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

# ---- Python without conda ------------------------------------------------------

# A Python environment without conda, as the RAVE installer makes it on
# Linux: no conda-meta, and a stand-in for its Python that prints `pip` as
# `python -m pip list --format=freeze` does. For `python -m pip install` it
# writes its arguments to pip-args.txt, one per line, and the constraints file
# it was given to pip-constraints.txt; with `install_fails` it ends with
# status 1 there. Windows runs python.cmd in the place of python.exe.
pip_only_environment <- function(pip = c("numpy==1.26.4", "scipy==1.15.3"), install_fails = FALSE,
                                 env = parent.frame()) {
  environment <- file.path(cli_test_home(), "envs", "rave-rpymat-conda-env")
  dir.create(environment, recursive = TRUE)
  if (test_on_windows()) {
    testthat::local_mocked_bindings(conda_env_python = function(env) file.path(env, "python.cmd"),
                                    .package = "ravemanager", .env = env)
  }
  program <- conda_env_python(environment)
  args <- file.path(environment, "pip-args.txt")
  constraints <- file.path(environment, "pip-constraints.txt")
  if (test_on_windows()) {
    code <- c(
      "@echo off",
      'if "%~3"=="install" goto install',
      'if not "%*"=="-m pip list --format=freeze" exit /b 1',
      paste("echo", pip),
      "exit /b 0",
      ":install",
      if (install_fails) "exit /b 1",
      sprintf('(for %%%%a in (%%*) do @echo %%%%~a) > "%s"', args),
      sprintf('if "%%~4"=="-c" type "%%~5" > "%s"', constraints),
      "exit /b 0"
    )
  } else {
    code <- c(
      "#!/bin/sh",
      'if [ "$1 $2 $3" = "-m pip install" ]; then',
      if (install_fails) "  exit 1",
      sprintf("  printf '%%s\\n' \"$@\" > '%s'", args),
      sprintf("  if [ \"$4\" = \"-c\" ]; then cat \"$5\" > '%s'; fi", constraints),
      "  exit 0",
      "fi",
      'if [ "$1 $2 $3 $4" = "-m pip list --format=freeze" ]; then',
      sprintf("  printf '%%s\\n' %s", paste(shQuote(pip), collapse = " ")),
      "  exit 0",
      "fi",
      "exit 1"
    )
  }
  dir.create(dirname(program), showWarnings = FALSE)
  writeLines(code, program)
  Sys.chmod(program, "0755", use_umask = FALSE)
  list(environment = environment, args = args, constraints = constraints)
}

no_conda <- "This RAVE installation has no conda. Install Python packages from PyPI with rave install pip-<name>."

test_that("validate_python() says why a module cannot be imported: the first line of the error", {
  skip_if_not_installed("callr")
  skip_if_not_installed("rpymat")
  skip_if_not_installed("reticulate")
  # The check runs in this R, with a Python whose h5py does not load
  local_mocked_bindings(r = function(func, ...) func(), .package = "callr")
  local_mocked_bindings(custom_env_support = function() FALSE, CONDAENV_NAME = function() "rave-test-env",
                        ensure_rpymat = function(...) invisible(), .package = "rpymat")
  local_mocked_bindings(import = function(module, ...) {
    if (identical(module, "h5py")) {
      stop("ImportError: /x/libssl.so.3: version `OPENSSL_3.4.0' not found\nRun `reticulate::py_last_error()` for details.")
    }
    list(`__version__` = "1.0", core = list(`__version__` = "1.0"))
  }, .package = "reticulate")
  said <- capture_messages(missing <- validate_python())
  expect_identical(missing, "h5py")
  expect_true(any(grepl("h5py: N/A (ImportError: /x/libssl.so.3: version `OPENSSL_3.4.0' not found)", said, fixed = TRUE)))
  expect_false(any(grepl("py_last_error", said, fixed = TRUE)))
  # One line for each module, which names it once (not "  numpy:   numpy: 1.0")
  expect_true("  numpy: 1.0\n" %in% said)
  expect_false(any(grepl("numpy: .*numpy:", paste(said, collapse = ""))))
})

test_that("install_py_packages() in an environment without conda: conda stops, pip is the environment's own, with the pins", {
  fake <- pip_only_environment()
  local_mocked_bindings(pkg_python_environment = function() fake$environment,
                        rpymat_add_packages = function(...) stop("rpymat must not be called"))
  error <- expect_error(install_py_packages("fftw", method = "conda"), no_conda, fixed = TRUE)
  expect_s3_class(error, "rave_python_problem")
  expect_false(file.exists(fake$args))
  install_py_packages(c("threebrainpy", "mne"), method = "pip")
  args <- readLines(fake$args)
  expect_identical(args[-5], c("-m", "pip", "install", "-c", "threebrainpy", "mne"))
  expect_identical(readLines(fake$constraints), c("numpy==1.26.4", "scipy==1.15.3"))
  # Without numpy and scipy there is nothing to pin
  fake <- pip_only_environment(pip = "requests==2.32.0")
  install_py_packages("threebrainpy", method = "pip")
  expect_identical(readLines(fake$args), c("-m", "pip", "install", "threebrainpy"))
  # pip's failure is an ordinary error (the name or the internet)
  fake <- pip_only_environment(install_fails = TRUE)
  error <- expect_error(install_py_packages("nosuchpackage", method = "pip"), "pip could not install nosuchpackage", fixed = TRUE)
  expect_false(inherits(error, "rave_python_problem"))
})

test_that("add_py_package() in an environment without conda: conda stops, pip is the environment's own", {
  skip_if_not_installed("rpymat")
  fake <- pip_only_environment()
  local_mocked_bindings(env_path = function(...) fake$environment,
                        add_packages = function(...) stop("conda must not run"), .package = "rpymat")
  expect_error(add_py_package("fftw", method = "conda"), no_conda, fixed = TRUE)
  add_py_package("threebrainpy")
  expect_identical(readLines(fake$args)[-5], c("-m", "pip", "install", "-c", "threebrainpy"))
})

test_that("configure_python() only checks an environment without conda", {
  skip_if_not_installed("rpymat")
  fake <- pip_only_environment()
  checked <- 0L
  local_mocked_bindings(env_path = function(...) fake$environment,
                        configure_conda = function(...) stop("Miniforge must not be installed"),
                        add_packages = function(...) stop("conda must not run"), .package = "rpymat")
  local_mocked_bindings(validate_python = function(verbose = TRUE, ...) {
    checked <<- checked + 1L
    character()
  })
  expect_message(missing <- configure_python(), "comes from the RAVE installer and has no conda", fixed = TRUE)
  expect_identical(missing, character())
  expect_identical(checked, 1L)
  expect_false(file.exists(fake$args))
})

test_that("configure_antspynet() stops at once in an environment without conda", {
  skip_if_not_installed("rpymat")
  fake <- pip_only_environment()
  local_mocked_bindings(is_installed = function(pkg) TRUE)
  local_mocked_bindings(env_path = function(...) fake$environment, custom_env_support = function() FALSE,
                        .package = "rpymat")
  expect_error(configure_antspynet(), "configure_antspynet() needs conda, which this RAVE installation does not have.",
               fixed = TRUE)
  # A conda environment goes on (here to the end, since rpymat has no environments of its own)
  dir.create(file.path(fake$environment, "conda-meta"))
  expect_false(configure_antspynet())
})
