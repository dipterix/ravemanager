"""installer/windows/build.py: its options, and how it runs the stages (with stand-in steps, from
a folder that RAVE_BUILD_STEPS names); and the pins."""

import io
import json
import os
import re
import sys
import unittest
from unittest import mock

from fixtures import CHECKOUT, INSTALLER, RSCRIPT, ScratchTestCase, build, needs_r, write
from helpers import read_dcf, short_path

# A step that writes down what it got, as <build folder>/seen/<its stage>.json
SEES = """
import json, os, sys, tempfile
seen = {"environment": dict(os.environ), "folder": os.getcwd(), "input": sys.stdin.read(),
        "temporary": os.path.isdir(tempfile.gettempdir()), "flags": [sys.flags.isolated, sys.dont_write_bytecode]}
os.makedirs("seen", exist_ok=True)
with open(f"seen/{os.environ['RAVE_BUILD_STAGE']}.json", "w") as file:
    json.dump(seen, file)
with open("order.txt", "a") as file:
    print(os.environ["RAVE_BUILD_STAGE"], file=file)
print("said by", os.environ["RAVE_BUILD_STAGE"])
"""


class OptionTests(ScratchTestCase):
    def test_help_names_every_option_and_stage(self):
        for flag in ("--help", "-h"):
            done = self.run_build(flag)
            self.assertEqual((done.returncode, done.stderr), (0, ""))
            for option in ("--r-version", "--build-id", "--build-dir", "--stages", "--no-sign", "--quick", "--help"):
                self.assertIn(option, done.stdout)
            self.assertIn(", ".join(build.STAGES), done.stdout)

    def test_an_unknown_option_or_one_without_its_value_shows_the_usage(self):
        for options, said in ((["--nope"], "Unknown option: --nope"), (["--no-sign=yes"], "Unknown option: --no-sign=yes"),
                              (["--build-id"], "Option --build-id needs a value."),
                              (["--stages", "--no-sign"], "Option --stages needs a value.")):
            done = self.run_build(*options)
            self.assertFails(done, said, "Usage:")
            self.assertEqual(done.stdout, "")

    def test_a_build_id_is_year_month_and_number(self):
        for given in ("2026.13.0", "2026.1.0", "26.01.0", "2026.01", "2026.01.01", "latest", "2026.01.0-beta"):
            with self.assertRaises(SystemExit) as stop:
                build.Build(build.read_options(["--build-id", given]))
            self.assertIn("--build-id must be YYYY.MM.N", str(stop.exception))
        for given in ("2026.12.0", "2026.01.10", "0000.0.3"):
            made = build.Build(build.read_options([f"--build-id={given}", "--build-dir", str(self.scratch / "b")]))
            self.assertEqual(made.id, given)

    def test_stages_run_in_their_own_order_and_an_unknown_one_is_refused(self):
        self.assertEqual(build.chosen_stages(None), build.STAGES)
        self.assertEqual(build.chosen_stages("check, r,,info,r"), ["r", "info", "check"])
        self.assertFails(self.run_build("--stages", "r,pkg"), "Unknown stage: pkg. Valid stages: r, library, ")
        self.assertFails(self.run_build("--stages", ","), "--stages needs at least one stage.")

    def test_every_stage_has_a_step_and_every_step_a_stage(self):
        steps = {path.stem for path in (INSTALLER / "steps").iterdir() if path.suffix in (".R", ".py")}
        self.assertEqual(steps, set(build.STAGES))

    def test_a_stage_without_a_step_stops_before_anything_is_written(self):
        steps = self.scratch / "steps"
        write(steps / "r.py", "raise SystemExit('ran')")
        done = self.run_build("--build-dir", self.scratch / "b", "--stages", "r,info", RAVE_BUILD_STEPS=str(steps))
        self.assertFails(done, "Stage info is not built yet: no info.py or info.R in")
        self.assertFalse((self.scratch / "b").exists())

    def test_a_build_folder_that_programs_cannot_use_is_refused(self):
        far = self.scratch / ("x" * build.LONGEST_FOLDER)
        for folder, said in ((CHECKOUT / "installer" / "b", "must be outside the ravemanager checkout"),
                             (CHECKOUT, "must be outside the ravemanager checkout"),
                             (self.scratch / "a b", "may have only the letters A to Z"),
                             (self.scratch / "é", "may have only the letters A to Z"),
                             (far, f"characters, and may have {build.LONGEST_FOLDER}")):
            self.assertFails(self.run_build("--build-dir", folder), said)
            self.assertFalse(folder.exists() and folder != CHECKOUT)

    def test_the_r_version_is_the_pinned_one_or_a_full_one_or_crans(self):
        def version(*options, page=""):
            with mock.patch.object(build, "fetch", return_value=io.BytesIO(page.encode())) as fetch:
                made = build.Build(build.read_options(["--build-dir", str(self.scratch / "b"), *options]))
            return made.r_version, fetch.call_count

        self.assertEqual(version(), (read_dcf(INSTALLER / "pins.dcf")["RVersion"], 0))
        self.assertEqual(version("--r-version", "4.5.3"), ("4.5.3", 0))
        self.assertEqual(version("--r-version=release", page="Release: 4.6.7\nNickname: x\n"), ("4.6.7", 1))
        for options, said in ((["--r-version", "4.6"], "must be a full R version"),
                              (["--r-version", "release"], "Cannot read R's release version")):
            with self.assertRaises(SystemExit) as stop:
                version(*options)
            self.assertIn(said, str(stop.exception))


class StageTests(ScratchTestCase):
    def setUp(self):
        super().setUp()
        self.steps, self.dir = self.scratch / "steps", self.scratch / "b"

    def run_stages(self, stages, *options, **variables):
        return self.run_build("--build-dir", self.dir, "--build-id", "0000.0.7", "--stages", stages, *options,
                              RAVE_BUILD_STEPS=str(self.steps), **variables)

    def test_a_step_gets_a_clean_environment_and_its_output_is_in_the_log(self):
        for stage in ("r", "library", "info"):
            write(self.steps / f"{stage}.py", SEES)
        done = self.run_stages("info,library,r", "--no-sign", SECRET="s", R_LIBS="C:/mine", RAVE_PROFILE_PATH="C:/p.dcf",
                               RAVE_GISTS_COMMIT="abc", http_proxy="http://127.0.0.1:7")
        self.assertEqual((done.returncode, done.stderr), (0, ""))
        self.assertRegex(done.stdout, r"\nSign: false\nr ... done \(\d+ s\)\nlibrary ... done \(\d+ s\)\ninfo ... done")
        self.assertEqual((self.dir / "order.txt").read_text().split(), ["r", "library", "info"])
        self.assertRegex((self.dir / "logs" / "info.log").read_text(),
                         r"\A== Stage info of build 0000.0.7, started .*\n== Step: .*info.py\nsaid by info\n\Z")
        self.assertEqual(read_dcf(self.dir / "state" / "run.dcf"), {"Sign": "false"})

        seen = {stage: json.loads((self.dir / "seen" / f"{stage}.json").read_text()) for stage in ("r", "library", "info")}
        self.assertEqual((seen["r"]["folder"], seen["r"]["input"], seen["r"]["temporary"], seen["r"]["flags"]),
                         (str(self.dir), "", True, [1, True]))
        got = seen["r"]["environment"]
        plain = str(self.dir).replace("\\", "/")
        for name, value in {"RAVE_BUILD_DIR": plain, "RAVE_BUILD_ID": "0000.0.7", "RAVE_BUILD_SIGN": "false", "RAVE_BUILD_QUICK": "false",
                            "RAVE_BUILD_STAGE": "r", "RAVE_GISTS_COMMIT": "abc", "R_USER": f"{plain}/home",
                            "USERPROFILE": rf"{self.dir}\home", "LOCALAPPDATA": rf"{self.dir}\home\AppData\Local",
                            "PYTHONDONTWRITEBYTECODE": "1"}.items():
            self.assertEqual(got.get(name), value, name)
        self.assertEqual({name.upper(): value for name, value in got.items()}["HTTP_PROXY"], "http://127.0.0.1:7")
        self.assertTrue(got["RAVE_BUILD_HELPERS"].endswith("/installer/common/R/helpers.R"))
        # Nothing else of the account: no variable, no program on PATH but Windows' own and git
        for name in ("SECRET", "RAVE_PROFILE_PATH", "RAVE_BUILD_STEPS", "R_LIBS"):
            self.assertNotIn(name, got)
        windows = os.environ["SystemRoot"].lower()
        others = [folder for folder in got["PATH"].split(";") if not folder.lower().startswith(windows)]
        self.assertTrue(all(os.path.isfile(os.path.join(folder, "git.exe")) or
                            os.path.isfile(os.path.join(folder, "git.cmd")) for folder in others), others)
        # The stages of one run share a temporary folder, which goes at the end
        temporary = {found["environment"]["TEMP"] for found in seen.values()}
        self.assertEqual(len(temporary), 1)
        self.assertFalse(os.path.exists(temporary.pop()))
        # Only these stages get a library that R may take packages from
        self.assertEqual([seen[stage]["environment"].get("R_LIBS") for stage in ("library", "info")],
                         [f"{plain}/tools-lib", None])

    def test_the_steps_get_the_long_name_of_the_temporary_folder(self):
        # On GitHub's runner %TEMP% is C:\Users\RUNNER~1\..., and a program may write the long name
        folder = self.scratch / "a long name"
        folder.mkdir()
        short = short_path(folder)
        if short == str(folder):
            self.skipTest("this drive makes no short names")
        write(self.steps / "r.py", SEES)
        done = self.run_stages("r", TEMP=short, TMP=short, TMPDIR=short)
        self.assertEqual((done.returncode, done.stderr), (0, ""))
        got = json.loads((self.dir / "seen" / "r.json").read_text())["environment"]
        self.assertEqual({os.path.dirname(got[name]) for name in ("TEMP", "TMP", "TMPDIR")}, {str(folder)})

    def test_a_failing_step_ends_the_build_and_shows_the_end_of_its_log(self):
        write(self.steps / "r.py", "import sys\nfor n in range(40): print('line', n)\nsys.exit(3)")
        write(self.steps / "library.py", SEES)
        done = self.run_stages("r,library")
        self.assertFails(done, "Stage r failed (exit status 3). The end of its log:", "\n  line 39\n", "\n  line 20\n",
                         str(self.dir / "logs" / "r.log"))
        self.assertNotIn("line 19\n", done.stderr)
        self.assertRegex(done.stdout, r"r ... failed \(\d+ s\)")
        self.assertFalse((self.dir / "seen").exists())
        self.assertEqual(read_dcf(self.dir / "state" / "run.dcf"), {"Sign": "true"})

    @needs_r
    def test_an_r_step_runs_before_the_python_step_of_its_stage(self):
        write(self.steps / "info.R", "cat('from R', Sys.getenv('RAVE_BUILD_STAGE'), '\\n')")
        write(self.steps / "info.py", "print('from Python')")
        done = self.run_stages("info", RAVE_BUILD_RSCRIPT=RSCRIPT)
        self.assertEqual(done.returncode, 0, done.stderr)
        said = (self.dir / "logs" / "info.log").read_text()
        self.assertLess(said.index("from R info"), said.index("from Python"))

        # When it fails, the other one does not run
        write(self.steps / "info.R", "stop('no more')")
        done = self.run_stages("info", RAVE_BUILD_RSCRIPT=RSCRIPT)
        self.assertFails(done, "Stage info failed (exit status 1)", "no more")
        self.assertNotIn("from Python", (self.dir / "logs" / "info.log").read_text())

    def test_an_r_step_without_the_builds_r_names_the_stage_that_makes_it(self):
        write(self.steps / "info.R", "cat('ran')")
        self.assertFails(self.run_stages("info"), "Rscript.exe: run stage r first.")


class PinTests(unittest.TestCase):
    def test_the_pins_are_one_record_without_comments(self):
        text = (INSTALLER / "pins.dcf").read_text(encoding="utf-8")
        self.assertNotIn("#", text)
        pins = read_dcf(INSTALLER / "pins.dcf")
        self.assertEqual(text.count(":"), len(pins))
        for name in [name for name in pins if name.endswith("SHA256")]:
            self.assertRegex(pins[name], r"\A[0-9a-f]{64}\Z", name)
        # Every download has a version and a SHA-256
        self.assertEqual({name[:-6] for name in pins if name.endswith("SHA256")},
                         {"R", "Pandoc", "Node", "SmallPython", "Miniforge", "WebView2", "InnoSetup"})
        for name in ("R", "Pandoc", "Node", "SmallPython", "Miniforge", "WebView2", "InnoSetup"):
            self.assertIn(name + "Version", pins)

    def test_what_a_mac_gets_too_has_the_version_that_macos_pins(self):
        pins, macos = (read_dcf(CHECKOUT / "installer" / system / "pins.dcf") for system in ("windows", "macos"))
        shared = [name for name in pins if name in macos and not name.endswith("SHA256")]
        self.assertEqual(shared, ["PandocVersion", "NodeVersion", "PythonVersion", "MiniforgeVersion", "PipelinesRepo",
                                  "GistsRepo", "Templates"])
        for name in shared:
            self.assertEqual(pins[name], macos[name], name)

    def test_the_small_pythons_packages_are_pinned_each_with_its_hash(self):
        lines = [line for line in (INSTALLER / "requirements.txt").read_text(encoding="utf-8").splitlines()
                 if not line.startswith("#")]
        names = [re.fullmatch(r"([a-z0-9-]+)==[0-9.]+ --hash=sha256:[0-9a-f]{64}", line)[1] for line in lines]
        self.assertEqual(names, sorted(set(names)))
        # What the launcher needs (inst/launcher2)
        self.assertLessEqual({"django", "waitress", "whitenoise", "psutil", "tzdata"}, set(names))


if __name__ == "__main__":
    sys.exit(unittest.main())
