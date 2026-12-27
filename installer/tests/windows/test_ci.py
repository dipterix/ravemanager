"""The CI of the Windows installer: ci/test_install.py, ci/as_account.ps1 and the two workflows. None
of them runs here, as they install RAVE and change the account: these tests look at what they refuse,
and at what they share with the rest."""

import os
import re
import shutil
import sys
import unittest
from pathlib import Path

from fixtures import CHECKOUT, INSTALLER, ScratchTestCase

sys.path.insert(0, str(INSTALLER / "ci"))

import test_install  # noqa: E402

WORKFLOWS = CHECKOUT / ".github" / "workflows"


class CiTests(ScratchTestCase):
    def test_the_real_setup_is_tried_on_githubs_own_runners_only(self):
        script = INSTALLER / "ci" / "test_install.py"
        for variables in ({}, {"GITHUB_ACTIONS": "true", "RUNNER_ENVIRONMENT": "self-hosted"}):
            variables = {"GITHUB_ACTIONS": "", "RUNNER_ENVIRONMENT": "", **variables}
            done = self.run_program([sys.executable, "-B", script, "install", "RAVE.exe"], **variables)
            self.assertFails(done, "it runs on GitHub's own runners only")
            powershell = Path(os.environ["SystemRoot"], "System32", "WindowsPowerShell", "v1.0", "powershell.exe")
            done = self.run_program([powershell, "-NoProfile", "-ExecutionPolicy", "Bypass", "-File",
                                     INSTALLER / "ci" / "as_account.ps1", "RAVE.exe"], **variables)
            self.assertFails(done, "it runs on GitHub's own runners only")
        for words in ([], ["install"], ["replace", "a.exe"], ["install", "a.exe", "--nope"], ["other", "a.exe"]):
            self.assertFails(self.run_program([sys.executable, "-B", script, *words]), "python test_install.py install")

    def test_the_account_gets_every_file_of_the_test(self):
        script = (INSTALLER / "ci" / "as_account.ps1").read_text(encoding="utf-8")
        for file in re.findall(r'"\$here\\([^"$]+)"', script):
            shutil.copy(INSTALLER / "ci" / file, self.scratch)
        done = self.run_program([sys.executable, "-B", self.scratch / "test_install.py"])
        self.assertFails(done, "python test_install.py install")

    def test_an_account_has_its_own_variables(self):
        variables = test_install.own_environment()
        names = {name.upper(): value for name, value in variables.items()}
        self.assertTrue(Path(names["USERPROFILE"]).is_dir() and Path(names["LOCALAPPDATA"]).is_dir())
        self.assertIn(r"\system32", names["PATH"].lower())
        self.assertNotIn("PYTHONSAFEPATH", names)

    def test_the_ids_are_ravemanagers(self):
        for file, name, pattern in (("cli-jobs.R", "job_id_pattern", test_install.JOB_ID),
                                    ("cli-sessions.R", "session_id_pattern", test_install.SESSION_ID)):
            text = (CHECKOUT / "R" / file).read_text(encoding="utf-8")
            self.assertEqual(re.search(rf'^{name} <- "\^(.*)\$"$', text, re.MULTILINE)[1], pattern)

    def test_the_workflows_name_files_and_options_that_there_are(self):
        usage = self.run_build("--help").stdout
        for file in WORKFLOWS.glob("windows-installer*.yaml"):
            text = re.sub(r"(?m)^\s*#.*$", "", file.read_text(encoding="utf-8")).replace("\\", "/")
            for path in set(re.findall(r"(?<![\w-])installer/[\w./-]+\w", text)):
                self.assertTrue((CHECKOUT / path).exists(), f"{file.name}: {path}")
            for command in re.findall(r"installer/windows/build[.]py(.*(?:/\n.*)*)", text):
                for option in re.findall(r" (--[a-z-]+)", command):
                    self.assertIn(f"  {option} ", usage, file.name)

    def test_the_tests_workflow_runs_every_part(self):
        starter = (CHECKOUT / "installer" / "tests" / "starter.R").read_text(encoding="utf-8")
        folders = re.findall(r'"(\w+)"', re.search(r"(?m)^folders <- c\((.*)\)$", starter)[1])
        text = (WORKFLOWS / "windows-installer-tests.yaml").read_text(encoding="utf-8")
        parts = re.search(r"(?m)^\s+part: \[(.*)\]$", text)[1].split(", ")
        self.assertEqual(sorted(parts), sorted({*folders, "launcher"} - {"macos"}))

    def test_rscript_gets_no_code_of_several_lines(self):
        # R's bin/Rscript.exe, the one on the runner's PATH, crashes on it (R 4.6)
        for file in WORKFLOWS.glob("windows-installer*.yaml"):
            text = file.read_text(encoding="utf-8")
            for _, code in re.findall(r"(?s)Rscript[^\n]* -e (['\"])(.*?)\1", text):
                self.assertNotIn("\n", code, file.name)

    def test_the_build_cache_is_saved_as_it_is_restored(self):
        text = (WORKFLOWS / "windows-installer.yaml").read_text(encoding="utf-8")
        found = re.findall(r"uses: actions/cache/(restore|save)@\S+\n(?:.*\n)*?\s+path: \|\n((?:\s+\$\{\{ runner[.]temp.*\n)+)", text)
        self.assertEqual([kind for kind, _ in found], ["restore", "save"])
        self.assertEqual(found[0][1].split(), found[1][1].split())
        self.assertGreater(len(found[0][1].splitlines()), 5)


if __name__ == "__main__":
    sys.exit(unittest.main())
