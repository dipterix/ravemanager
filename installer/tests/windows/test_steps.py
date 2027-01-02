"""The steps of the Windows build and what they share (installer/windows/helpers.py, dlls.py), on
small stand-in folders. Not here, as they download: the steps r, library, assets, pandoc, nodejs
and python, conda.R, and Inno Setup in setup.py. Step app is in test_app.py. check.py tries the
finished build itself."""

import base64
import hashlib
import io
import json
import os
import subprocess
import sys
import time
import unittest
import urllib.error
import zipfile
from pathlib import Path
from unittest import mock

from fixtures import (INSTALLER, PYTHON, RSCRIPT, WRAPPER, ScratchTestCase, needs_r, needs_wrapper, postinstall,
                      small_python, stand_in_build, write)
import helpers
from dlls import imported, in_windows, missing_dlls
from postinstall import PATH_LIST, PLACEHOLDER

ENVIRONMENT = "envs/rave-rpymat-conda-env"
STATE = {"RVersion": "4.6.2", "RMinor": "4.6", "RavemanagerCommit": "abc-dirty", "PipelinesCommit": "def",
         "GistsCommit": "012", "PandocVersion": "3.7", "PythonVersion": "3.11.9", "MiniforgeVersion": "26.1-2",
         "NodeVersion": "26.1.0", "Templates": "N27", "SmallPythonVersion": "3.14.0", "WebView2Version": "1.0.1"}


class HelperTests(ScratchTestCase):
    def test_a_stages_facts_are_one_record_that_replaces_the_earlier_one(self):
        write(self.scratch / "state" / "r.dcf", "RVersion: 4.5.0\nOld: x\n")
        helpers.write_state(self.scratch, "r", RVersion="4.6.2", Signer="R: the project")
        helpers.write_state(self.scratch, "nodejs", NodeVersion="26.1.0")
        self.assertEqual(helpers.read_state(self.scratch),
                         {"RVersion": "4.6.2", "Signer": "R: the project", "NodeVersion": "26.1.0"})
        self.assertEqual(sorted(path.name for path in (self.scratch / "state").iterdir()), ["nodejs.dcf", "r.dcf"])
        with self.assertRaisesRegex(SystemExit, "is not one: +two lines"):
            helpers.read_dcf(write(self.scratch / "bad.dcf", "Name: a\n  two lines\n"))

    def test_a_download_is_whole_and_has_its_hash_or_the_step_ends(self):
        data = b"the file"
        pinned = hashlib.sha256(data).hexdigest()

        def server(length):
            answer = io.BytesIO(data)
            answer.headers = {"Content-Length": str(length)}
            return mock.patch.object(helpers, "fetch", return_value=answer)

        path = self.scratch / "downloads" / "a.zip"
        with server(len(data) + 1), self.assertRaisesRegex(SystemExit, "Download incomplete"):
            helpers.download("https://host/a.zip", path, pinned)
        self.assertFalse(path.exists())
        with server(len(data)) as fetch:
            self.assertEqual(helpers.download("https://host/a.zip", path, pinned), pinned)
            # What is there already is checked too, and not downloaded again
            path.write_bytes(b"another one")
            with self.assertRaisesRegex(SystemExit, "but the pin is"):
                helpers.download("https://host/a.zip", path, pinned)
        self.assertEqual(fetch.call_count, 1)
        # A file with another hash is moved aside, so that the next build downloads it again
        self.assertFalse(path.exists())
        self.assertEqual(path.with_name("a.zip.bad").read_bytes(), b"another one")

    def test_only_https_is_fetched_and_a_missing_page_is_not_asked_for_again(self):
        with self.assertRaisesRegex(SystemExit, "Only https downloads"):
            helpers.fetch("http://host/a.zip")
        for code, tries in ((404, 1), (503, 3)):
            error = urllib.error.HTTPError("https://host/a", code, "no", {}, None)
            with mock.patch("urllib.request.OpenerDirector.open", side_effect=error) as opened, \
                    mock.patch("time.sleep"), self.assertRaisesRegex(SystemExit, "Download failed"):
                helpers.fetch("https://host/a")
            self.assertEqual(opened.call_count, tries, code)

    def test_a_zip_with_long_paths_unpacks_and_a_folder_moves_over_another_one(self):
        name = "/".join(["top"] + ["f" * 60] * 5 + ["deep.txt"])
        with zipfile.ZipFile(self.scratch / "a.zip", "w") as archive:
            archive.writestr(name, "deep")
        work, target = self.scratch / "work", self.scratch / "target"
        write(target / "old.txt", "old")
        helpers.unzip(self.scratch / "a.zip", work)
        top = helpers.only_folder(work)
        helpers.move(top, target)
        self.assertEqual([path.name for path in target.iterdir()], ["f" * 60])
        with open(helpers.files_below(target)[0], encoding="utf-8") as file:
            self.assertEqual(file.read(), "deep")
        with self.assertRaisesRegex(SystemExit, "Expected one folder"):
            helpers.only_folder(work)

    def test_a_folder_is_found_in_a_file_however_it_is_written(self):
        folder = self.scratch / "Build"
        folder.mkdir()
        forms = helpers.written_forms(folder)
        for number, text in enumerate((str(folder), str(folder).upper(), str(folder).replace("\\", "/"),
                                       str(folder).replace("\\", "\\\\"), helpers.short_path(folder))):
            for encoding in ("utf-8", "utf-16-le"):
                file = self.scratch / f"{number}-{encoding}"
                file.write_bytes(b"\0\1\2x" + f"path={text}\\lib;".encode(encoding))
        write(self.scratch / "none", str(self.scratch) + "\\Buil")
        files = [path for path in sorted(self.scratch.iterdir()) if path.is_file()]
        self.assertEqual([path.name for path in helpers.mentioning(files, forms)], [path.name for path in files[:-1]])

    def test_a_command_is_tried_until_its_page_answers_and_ends_with_what_it_started(self):
        log = self.scratch / "log.txt"
        page = ("import http.server, sys\n"
                "class Page(http.server.BaseHTTPRequestHandler):\n"
                "    def do_GET(self):\n        self.send_response(int(sys.argv[1]))\n        self.end_headers()\n"
                "    def log_message(self, *words):\n        pass\n"
                "server = http.server.HTTPServer(('127.0.0.1', 0), Page)\n"
                "print(f'URL: http://127.0.0.1:{server.server_port}/', flush=True)\nserver.serve_forever()\n")
        server = write(self.scratch / "page.py", page)

        def tried(*words, **options):
            return helpers.try_page([PYTHON, "-B", *words], log, lambda said: said.partition("URL: ")[2].strip() or None, **options)

        seen = []
        problem, seconds = tried(server, "200", meanwhile=lambda: seen.append(helpers.answer(log.read_text()[5:].strip())))
        self.assertEqual((problem, seen), ("", [200]))
        self.assertLess(seconds, 60)
        self.assertEqual(tried(server, "500", seconds=3)[0][:24], "HTTP 500; gave up after ")
        self.assertRegex(tried("-c", "raise SystemExit(3)")[0], r"HTTP nothing; rave.exe ended after \d+ s \(exit status 3\)")
        # One that starts the page in a process of its own, which goes on
        left = f"import subprocess, sys\nsubprocess.Popen([sys.executable, '-B', {str(server)!r}, '200']).wait()\n"
        with mock.patch("time.sleep", side_effect=lambda seconds, sleep=time.sleep: sleep(seconds / 10)):
            problem = tried("-c", left)[0]
        self.assertIn("it still answers after rave.exe was killed", problem)
        address = log.read_text().partition("URL: ")[2].strip()
        self.stop_server(address)

    def stop_server(self, address):
        """Ends the process that listens at an address of this computer."""
        port = address.rstrip("/").rpartition(":")[2]
        lines = subprocess.run(["netstat", "-ano", "-p", "TCP"], stdout=subprocess.PIPE, encoding="oem").stdout.splitlines()
        (pid,) = {line.split()[-1] for line in lines if f"127.0.0.1:{port} " in line and "LISTENING" in line}
        subprocess.run(["taskkill", "/F", "/PID", pid], stdout=subprocess.DEVNULL, check=True)
        self.assertEqual(helpers.answer(address), 0)

    def test_a_snapshot_has_every_file_but_those_of_the_folders_left_out(self):
        for file in ("a.txt", "sub/b.txt", "pkgs/c.txt", "pkgs-2/d.txt"):
            write(self.scratch / file, "text")
        found = helpers.snapshot(self.scratch, skip=["pkgs"])
        self.assertEqual(sorted(os.path.relpath(file, self.scratch) for file in found),
                         ["a.txt", r"pkgs-2\d.txt", r"sub\b.txt"])
        write(self.scratch / "a.txt", "other text")
        self.assertNotEqual(helpers.snapshot(self.scratch, skip=["pkgs"]), found)

    @needs_wrapper
    def test_the_signer_is_who_signed_the_program(self):
        self.assertEqual(helpers.signer(WRAPPER), "Anaconda, Inc.")
        damaged = self.scratch / "damaged.exe"
        damaged.write_bytes(Path(WRAPPER).read_bytes()[:-2000] + bytes(2000))
        self.assertEqual(helpers.signer(damaged), "")
        self.assertEqual(helpers.signer(write(self.scratch / "a.exe", "text")), "")


class DllTests(ScratchTestCase):
    def test_a_program_lacks_the_dlls_that_neither_its_folder_nor_windows_has(self):
        own = f"python3{sys.version_info.minor}.dll"
        self.assertIn(own, imported(PYTHON))
        self.assertEqual(imported(__file__), set())
        self.assertTrue(in_windows("kernel32.dll") and in_windows("api-ms-win-crt-runtime-l1-1-0.dll"))
        self.assertFalse(in_windows("vcruntime140.dll") or in_windows(own))

        (self.scratch / "bin").mkdir()
        program = self.scratch / "bin" / "python.exe"
        program.write_bytes(Path(PYTHON).read_bytes())
        write(self.scratch / "bin" / "read.me", "x")
        lacking, count = missing_dlls(self.scratch / "bin")
        self.assertEqual((list(lacking), count), ([str(program)], 1))
        self.assertIn(own, lacking[str(program)])
        self.assertEqual(missing_dlls(self.scratch / "bin", [Path(PYTHON).parent])[0], {})


class StepTestCase(ScratchTestCase):
    """Runs a step as build.py does, on the build folder self.dir with the facts STATE."""

    def setUp(self):
        super().setUp()
        self.dir = self.scratch / "b"
        self.build = stand_in_build(self.dir, **STATE)
        self.roots = self.dir / "roots"
        self.temporary = self.scratch / "tmp"
        self.temporary.mkdir()

    def run_step(self, step):
        self.build.rscript = RSCRIPT
        program = [RSCRIPT, "--vanilla"] if step.endswith(".R") else [sys.executable, "-I", "-B", "-X", "utf8"]
        return subprocess.run([*program, str(INSTALLER / "steps" / step)], cwd=self.dir, stdin=subprocess.DEVNULL,
                              env=self.build.clean_environment(step.partition(".")[0], str(self.temporary)),
                              stdout=subprocess.PIPE, stderr=subprocess.PIPE, encoding="utf-8", errors="replace")


class CondaTests(StepTestCase):
    """steps/conda.py: a finished conda folder becomes one that the setup can put anywhere."""

    def setUp(self):
        super().setUp()
        self.conda = self.temporary / "c"
        self.environment = self.conda / ENVIRONMENT
        for prefix in (self.conda, self.environment):
            small_python(prefix)
        write(self.conda / "Uninstall-Miniforge3.exe", "x")
        wrapper = self.conda / "Lib" / "site-packages" / "conda" / "shell" / "cli-64.exe"
        wrapper.parent.mkdir(parents=True)
        if WRAPPER:
            wrapper.write_bytes(Path(WRAPPER).read_bytes())
        self.site = self.environment / "Lib" / "site-packages"

    def compiled(self, source):
        """Compiles a module, as pip does. Returns the .pyc, which names the source."""
        subprocess.run([self.environment / "python.exe", "-m", "py_compile", source], check=True)
        return next((source.parent / "__pycache__").glob(source.stem + ".*.pyc"))

    @staticmethod
    def program_of_pip(path, python, code):
        """A program as pip makes one: a part that starts Python, the Python, and a zip with the code."""
        packed = io.BytesIO()
        with zipfile.ZipFile(packed, "w") as archive:
            archive.writestr("__main__.py", code)
        path.parent.mkdir(exist_ok=True)
        path.write_bytes(b"MZ" + bytes(100) + f"#!{python}\n".encode() + packed.getvalue())

    @needs_wrapper
    def test_no_file_names_the_build_and_the_setup_can_put_its_folder_in(self):
        python = self.environment / "python.exe"
        settings = {"etc/plain.txt": f"home={self.conda}\\Scripts\n", "etc/unix.txt": f"home={self.conda.as_posix()}/x\n",
                    f"{ENVIRONMENT}/conda-meta/a.json": json.dumps({"prefix": str(self.environment)}),
                    f"{ENVIRONMENT}/kernel.json": json.dumps({"argv": [(self.roots / "r").as_posix() + "/bin/R"]})}
        for file, text in settings.items():
            write(self.conda / file, text)
        write(self.conda / "etc" / "other.txt", "home=C:\\elsewhere\n")
        for name, code in (("code", "def where():\n    return __file__\n"), ("names", f"HOME = {str(self.conda)!r}\n")):
            self.compiled(write(self.site / "demo" / f"{name}.py", code))
        self.program_of_pip(self.environment / "Scripts" / "demo.exe", python,
                            "import sys\nfrom demo.code import where\nprint(where(), sys.argv[1:])\n")
        self.program_of_pip(self.environment / "Scripts" / "other.exe", "C:\\elsewhere\\python.exe", "pass")
        other = (self.environment / "Scripts" / "other.exe").read_bytes()
        record = write(self.site / "demo-1.0.dist-info" / "RECORD",
                       "demo/code.py,sha256=x,1\n../../Scripts/demo.exe,sha256=y,2\n")

        done = self.run_step("conda.py")
        self.assertEqual(done.returncode, 0, done.stderr + done.stdout)
        self.assertFalse(self.conda.exists())
        conda = self.roots / "conda"
        listed = (conda / PATH_LIST).read_text(encoding="utf-8").splitlines()
        self.assertEqual(listed, sorted([*settings, f"{ENVIRONMENT}/Lib/site-packages/demo/names.py",
                                         f"{ENVIRONMENT}/Scripts/demo-script.py"]))
        self.assertEqual(helpers.mentioning(helpers.files_below(conda), helpers.written_forms(self.scratch)), [])
        self.assertFalse((conda / "Uninstall-Miniforge3.exe").exists())
        self.assertEqual(json.loads((conda / ENVIRONMENT / "kernel.json").read_text())["argv"],
                         [PLACEHOLDER.replace("\\", "/") + "/ExternBin/R/bin/R"])
        # The setup makes the compiled files
        moved = conda / ENVIRONMENT
        self.assertEqual(list(conda.rglob("__pycache__")), [])
        # The program is conda's wrapper, and its package knows both of its files
        program = (moved / "Scripts" / "demo.exe").read_bytes()
        self.assertEqual(program, Path(WRAPPER).read_bytes())
        self.assertEqual((moved / "Scripts" / "other.exe").read_bytes(), other)
        digest = base64.urlsafe_b64encode(hashlib.sha256(program).digest()).decode().rstrip("=")
        self.assertEqual((moved / record.relative_to(self.environment)).read_text(),
                         f"demo/code.py,sha256=x,1\n../../Scripts/demo.exe,sha256={digest},{len(program)}\n"
                         "../../Scripts/demo-script.py,,\n")

        # What the setup does then, in a folder with a space: the program runs there
        root = self.scratch / "Programs dir" / "RAVE"
        write(root / "bin" / "rave-script.py", "x")
        (root / "ExternBin").mkdir()
        os.rename(conda, root / "ExternBin" / "conda")
        self.assertEqual(postinstall.complete_paths(root), len(listed))
        done = self.run_program([root / "ExternBin" / "conda" / ENVIRONMENT / "Scripts" / "demo.exe", "a b", 'c"d', "é"])
        self.assertEqual(done.stdout.strip(), rf"{root}\ExternBin\conda\{ENVIRONMENT}\Lib\site-packages\demo\code.py"
                         .replace("/", "\\") + " ['a b', 'c\"d', 'é']", done.stderr)

    @needs_wrapper
    def test_a_file_that_still_names_the_build_ends_the_step(self):
        (self.conda / "wide.bin").write_bytes(str(self.conda).encode("utf-16-le"))
        write(self.conda / "loud.txt", str(self.conda).upper())
        # A module without its source, which putting another path in would damage
        os.rename(self.compiled(write(self.site / "demo" / "code.py", "x = 1\n")), self.site / "alone.pyc")
        done = self.run_step("conda.py")
        self.assertEqual(done.returncode, 1)
        self.assertIn("3 files still name the build's folders:", done.stderr)
        for name in ("wide.bin", "loud.txt", "alone.pyc"):
            self.assertIn(name, done.stderr)
        self.assertFalse((self.roots / "conda" / PATH_LIST).exists())

    def test_nothing_happens_when_the_folder_of_an_earlier_run_was_kept(self):
        postinstall.remove_tree(self.conda)
        write(self.roots / "conda" / "kept.txt", "kept")
        done = self.run_step("conda.py")
        self.assertEqual((done.returncode, done.stdout, done.stderr), (0, "", ""))
        self.assertTrue((self.roots / "conda" / "kept.txt").is_file())


class InfoTests(StepTestCase):
    @needs_r
    def test_the_build_gets_its_record_and_the_profiles_template(self):
        write(self.roots / "build" / "library" / "ravemanager" / "DESCRIPTION", "Package: ravemanager\nVersion: 1\n")
        write(self.roots / "python" / "Lib" / "site-packages" / "django-6.1.dist-info" / "METADATA",
              "Metadata-Version: 2.4\nName: Django\nVersion: 6.1\nLicense-Expression: BSD-3-Clause\n")
        write(self.roots / "python" / "Lib" / "site-packages" / "django-6.1.dist-info" / "INSTALLER", "pip\n")
        done = self.run_step("info.R")
        self.assertEqual(done.returncode, 0, done.stderr)
        record = helpers.read_dcf(self.roots / "build" / "BUILD")
        self.assertEqual((record["BuildId"], record["Arch"], record["RVersion"], record["Templates"]),
                         ("2026.12.0", "x64", "4.6.2", "N27"))
        profile = helpers.read_dcf(self.roots / "build" / "profile.dcf")
        self.assertEqual((profile["build/root"], profile["paths/data"], profile["paths/runtime_root"]),
                         ("{root}/current", "{files}/data/data_dir", "{temp}/tmp-rave-cache-{user_md5}"))
        folders = profile["paths/bin"].split(";")
        self.assertEqual(folders[0], "{root}/bin")
        for folder in ("", "/Scripts", "/Library/bin"):
            self.assertIn("{root}/ExternBin/conda/" + ENVIRONMENT + folder, folders)
        lock = (self.roots / "python" / "LOCK").read_text()
        self.assertIn("Package: python\nVersion: 3.14.0\n", lock)
        self.assertIn("Package: Django\nVersion: 6.1\nRepository: PyPI\nLicense: BSD-3-Clause\n", lock)

        # A stage that has not run
        os.unlink(self.dir / "state" / "stand-in.dcf")
        self.assertEqual(self.run_step("info.R").returncode, 1)

    @needs_wrapper
    def test_the_command_is_condas_signed_wrapper_with_the_front_beside_the_build(self):
        done = self.run_step("info.py")
        self.assertEqual(done.returncode, 1)
        self.assertIn("cli-64.exe: run stage conda first.", done.stderr)
        small_python(self.roots / "python")
        shell = self.roots / "conda" / "Lib" / "site-packages" / "conda" / "shell"
        shell.mkdir(parents=True)
        (shell / "cli-64.exe").write_bytes(Path(WRAPPER).read_bytes())
        done = self.run_step("info.py")
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertEqual((self.roots / "bin" / "rave.exe").read_bytes(), Path(WRAPPER).read_bytes())
        self.assertEqual((self.roots / "bin" / "rave-script.py").read_text(encoding="utf-8").splitlines()[0],
                         rf"#!{PLACEHOLDER}\ExternBin\python\python.exe")
        self.assertEqual(helpers.read_dcf(self.dir / "state" / "info.dcf"), {"RaveSigner": "Anaconda, Inc."})
        front = self.roots / "build" / "cli" / "rave_cli"
        sources = {path.name for path in (INSTALLER.parent / "cli" / "rave_cli").glob("*.py")}
        self.assertEqual({path.name for path in front.iterdir()}, sources)

        # The setup puts the folder in, and `rave` runs from there
        root = self.scratch / "Programs dir" / "RAVE"
        for source, target in (("bin", "bin"), ("build", "current"), ("python", "ExternBin/python")):
            (root / target).parent.mkdir(parents=True, exist_ok=True)
            os.rename(self.roots / source, root / target)
        write(root / "current" / "BUILD", "BuildId: 2026.12.0\nRMinor: 4.6\n")
        postinstall.complete_paths(root)
        done = self.run_program([root / "bin" / "rave.exe", "--help"])
        self.assertEqual((done.returncode, done.stderr), (0, ""))
        self.assertIn("rave start", done.stdout)
        self.assertIn("R is not installed.", self.run_program([root / "bin" / "rave.exe", "start"]).stderr)

        # Another program in its place is not taken
        (shell / "cli-64.exe").write_bytes(b"MZ")
        small_python(self.roots / "python")
        self.assertIn("should have Anaconda's signature, but is signed by: nobody", self.run_step("info.py").stderr)


class SetupStepTests(StepTestCase):
    def test_the_setup_is_made_only_from_what_stage_check_tried(self):
        self.assertIn("Stage check has not passed", self.run_step("setup.py").stderr)
        checked = write(self.dir / "state" / "check.dcf", "CheckedAt: 1\n")
        os.utime(checked, (1, 1))
        self.assertIn("Stage stand-in ran after stage check: run stage check again.", self.run_step("setup.py").stderr)
        # One for tests goes on, to the pins
        self.build.quick = True
        self.build.pins = write(self.scratch / "pins.dcf", "Nothing: x\n")
        self.assertIn("lacks InnoSetupVersion", self.run_step("setup.py").stderr)

    @needs_r
    def test_the_documents_name_what_ships(self):
        for package, text in {"ravemanager": "Version: 1.2\nLicense: MIT + file LICENSE\nRepository: RAVE\n",
                              "demo": "Version: 3.4\nLicense: GPL (>= 2)\nRepository: CRAN\n"}.items():
            write(self.roots / "build" / "library" / package / "DESCRIPTION", f"Package: {package}\n{text}")
        for place, package in (("python", "Django"), ("conda", "numpy")):
            write(self.roots / place / "LOCK",
                  f"Environment: {place}\nPackage: {package}\nVersion: 6\nRepository: PyPI\nLicense: BSD <3>\n")
        write(self.roots / "nodejs" / "LICENSE", "Node.js is © its authors & others\n")
        write(self.roots / "app" / "ExternBin" / "webview2" / "LICENSE.txt", "Copyright (C) Microsoft\n")
        done = self.run_step("setup.R")
        self.assertEqual(done.returncode, 0, done.stderr)
        documents = self.dir / "tmp" / "documents"
        text = (documents / "license.txt").read_text(encoding="utf-8")
        self.assertTrue(text.startswith("\ufeff"))
        for line in ("demo 3.4: GPL (>= 2) (CRAN)", "Django 6: BSD <3> (PyPI)", "numpy 6 in conda: BSD <3> (PyPI)",
                     "Node.js is © its authors & others", "Copyright (C) Microsoft"):
            self.assertIn(f"\n{line}\n", text)
        # The whole is under the GPL, the template brain under FreeSurfer's license: both in full
        self.assertTrue(text.startswith("\ufeffRAVE 2026.12.0 for Windows is free software. As a whole it is released "
                                        "under the GNU General Public License, version 3"))
        for name in ("GPL-3.0", "FreeSurfer"):
            license = INSTALLER.parent / "common" / "licenses" / f"{name}.txt"
            self.assertIn(license.read_text(encoding="utf-8").rstrip("\n"), text)
        page = (documents / "readme.html").read_text(encoding="utf-8")
        self.assertIn("RAVE-2026.12.0-R4.6-x64.exe /VERYSILENT", page)
        for made in (text, page):
            self.assertNotRegex(made, "@[A-Z_]+@")
        self.assertEqual(helpers.read_dcf(self.dir / "state" / "documents.dcf"), {"PackageCount": "2"})


if __name__ == "__main__":
    sys.exit(unittest.main())
