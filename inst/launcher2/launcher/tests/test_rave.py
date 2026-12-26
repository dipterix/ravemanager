"""Tests of launcher.rave with the fake rave (no Django)."""
import os
import sys
import tempfile
import unittest
from unittest import mock

from launcher import rave as rave_module
from launcher.rave import (
    JOB_KEYS, PROFILE_KEYS, SESSION_KEYS, RaveCommand, RaveError,
)
from launcher.tests.fakes import canned, make_fake_rave


class RaveCommandTests(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory(prefix="home with space ")
        self.addCleanup(self._tmp.cleanup)
        self.tmp = self._tmp.name
        self.fake = make_fake_rave(self.tmp)
        patcher = mock.patch.dict(os.environ, self.fake.env)
        patcher.start()
        self.addCleanup(patcher.stop)
        self.rave = RaveCommand(self.fake.path, cwd=self.tmp)

    def test_run_returns_standard_output_and_passes_the_words(self):
        text = self.rave.run(["status", "--json"])
        with open(os.path.join(self.fake.dir, "status.out"), encoding="utf-8") as f:
            self.assertEqual(text, f.read())
        self.assertEqual(self.fake.calls(), [["status", "--json"]])

    def test_a_python_script_is_run_by_this_python_and_a_program_as_it_is(self):
        self.assertEqual(RaveCommand("/a b/rave.py").program(), [sys.executable, "/a b/rave.py"])
        for path in ("/Applications/rave/current/bin/rave", "C:\\RAVE\\bin\\rave.exe"):
            self.assertEqual(RaveCommand(path).program(), [path])

    def test_words_with_spaces_reach_rave_as_one_argument(self):
        words = ["--profile=/a b/c d.dcf", "job", "start"]
        self.fake.set("job-start", out="{}")
        self.rave.run(words)
        self.assertEqual(self.fake.calls()[0], words)

    def test_json_parses_and_refuses_what_is_not_json(self):
        self.assertEqual(self.rave.json(["status", "--json"]), canned("status"))
        self.fake.set("status", out="not json at all")
        with self.assertRaises(RaveError) as caught:
            self.rave.json(["status", "--json"])
        self.assertEqual(
            str(caught.exception),
            "rave status --json printed something that is not JSON.")
        self.assertEqual(caught.exception.words, ["status", "--json"])

    def test_a_failure_carries_rave_s_message_and_status(self):
        self.fake.set("job-stop", err="rave job stop: no job job-261216-000000-ZZZZ\n",
                      status=1)
        with self.assertRaises(RaveError) as caught:
            self.rave.run(["job", "stop", "job-261216-000000-ZZZZ"])
        self.assertEqual(str(caught.exception),
                         "rave job stop: no job job-261216-000000-ZZZZ")
        self.assertEqual(caught.exception.message, str(caught.exception))
        self.assertEqual(caught.exception.status, 1)

    def test_a_failure_without_a_message_names_the_exit_status(self):
        self.fake.set("job-stop", status=3)
        with self.assertRaises(RaveError) as caught:
            self.rave.run(["job", "stop", "job-261216-000000-ZZZZ"])
        self.assertEqual(
            str(caught.exception),
            "rave job stop job-261216-000000-ZZZZ ended with exit status 3.")
        self.assertEqual(caught.exception.status, 3)

    def test_json_result_answers_whatever_the_exit_status(self):
        # problems: `rave profile check --json` answers and ends with status 1
        self.fake.set("profile-check", out='{"path": "/p.dcf", "problems": ["x"]}\n',
                      err="", status=1)
        self.assertEqual(self.rave.json_result(["profile", "check", "/p.dcf", "--json"]),
                         {"path": "/p.dcf", "problems": ["x"]})
        self.fake.set("profile-check", out='{"path": "/p.dcf", "problems": []}', status=0)
        self.assertEqual(self.rave.json_result(["profile", "check", "/p.dcf", "--json"]),
                         {"path": "/p.dcf", "problems": []})

    def test_a_rave_that_runs_past_its_time_is_stopped(self):
        slow = os.path.join(self.tmp, "slow rave.py")
        with open(slow, "w", encoding="utf-8") as handle:
            handle.write("import time\ntime.sleep(30)\n")
        os.chmod(slow, 0o755)
        with self.assertRaises(RaveError) as caught:
            RaveCommand(slow).json_result(["comment", "settings", "--json"], timeout=0.5)
        self.assertEqual(str(caught.exception),
                         "rave comment settings --json did not end within 0.5 seconds.")

    def test_json_result_without_an_object_is_rave_s_message_or_says_so(self):
        # an R error: nothing on standard output, the message on standard error
        self.fake.set("profile-set", out="", err="rave profile: no profile named x\n", status=1)
        with self.assertRaises(RaveError) as caught:
            self.rave.json_result(["profile", "set", "x", "--json"])
        self.assertEqual(str(caught.exception), "rave profile: no profile named x")
        self.assertEqual(caught.exception.status, 1)
        # status 0, but an array or text in place of the object
        for out in ("[]", "Saved /p.dcf"):
            self.fake.set("profile-set", out=out, err="", status=0)
            with self.assertRaises(RaveError) as caught:
                self.rave.json_result(["profile", "set", "x", "--json"])
            self.assertEqual(str(caught.exception),
                             "rave profile set x --json printed something that is not a JSON"
                             " object.")

    def test_standard_error_of_a_success_is_not_a_failure(self):
        self.fake.set("status", err="Registered S3 methods overwritten by 'raveio'",
                      status=0)
        text = self.rave.run(["status", "--json"])
        self.assertEqual(text, self.fake.out_text("status"))

    def test_output_is_read_as_utf8(self):
        self.fake.set("status", out=b'["caf\xc3\xa9"]')
        self.assertEqual(self.rave.json(["status", "--json"]), ["caf\u00e9"])

    def test_a_missing_command_is_an_error(self):
        with self.assertRaises(RaveError) as caught:
            RaveCommand("").run(["status"])
        self.assertEqual(
            str(caught.exception),
            "The launcher has no rave command: start it with "
            "ravemanager::start_launcher2().")
        with self.assertRaises(RaveError) as caught:
            RaveCommand("/nonexistent/rave").run(["status"])
        self.assertEqual(str(caught.exception),
                         "There is no rave command at /nonexistent/rave.")

    def test_the_child_environment_drops_the_profile_variables(self):
        extra = {"RAVE_PROFILE_PATH": "/x", "RAVE_PROFILE_STRICT": "1",
                 "RAVE_PKG_PROFILE": "/y"}
        with mock.patch.dict(os.environ, extra):
            env = self.rave.environment()
        self.assertNotIn("RAVE_PROFILE_PATH", env)
        self.assertNotIn("RAVE_PROFILE_STRICT", env)
        self.assertEqual(env["RAVE_PKG_PROFILE"], "/y")

    def test_the_child_environment_drops_the_launchers_no_bytecode_variable(self):
        # start_launcher2() sets it for the launcher; rave and the sessions it
        # starts would compile every Python module at each import
        with mock.patch.dict(os.environ, {"PYTHONDONTWRITEBYTECODE": "1",
                                          "RAVE_RSCRIPT": "/z"}):
            env = self.rave.environment()
        # (not assertNotIn: its failure would print the whole environment)
        self.assertIsNone(env.get("PYTHONDONTWRITEBYTECODE"))
        self.assertEqual(env["RAVE_RSCRIPT"], "/z")

    def test_the_child_environment_drops_processx_and_record_variables(self):
        extra = {
            "PROCESSX_PS12345_67890": "YES",
            "PROCESSX_RM_PATH": "/bin/rm",
            "RAVE_LAUNCHER2_RECORD": "/tmp/launcher.dcf",
            "RAVE_LAUNCHER2_OWNER_PID": "123",
            "RAVE_LAUNCHER2_BUILD": "2026.12.3",
        }
        with mock.patch.dict(os.environ, extra):
            env = self.rave.environment()
        for key in extra:
            self.assertIsNone(env.get(key), key)


class CannedOutputTests(unittest.TestCase):
    def test_the_canned_outputs_have_the_phase0_keys_in_order(self):
        status = canned("status")
        for job in status["jobs"] + [canned("job-start")]:
            self.assertEqual(tuple(job), JOB_KEYS)
        for session in status["sessions"]:
            self.assertEqual(tuple(session), SESSION_KEYS)
        for profile in canned("profile-list"):
            self.assertEqual(tuple(profile), PROFILE_KEYS)
        # `rave profile show --json` (cli_profile_show())
        shown = canned("profile-show")
        self.assertEqual(tuple(shown),
                         PROFILE_KEYS + ("fields", "problems", "templates", "folders"))
        for field in shown["fields"]:
            self.assertEqual(tuple(field),
                             ("field", "value", "description", "editable", "default"))
        self.assertEqual(tuple(shown["folders"]), ("user", "application"))
        self.assertEqual(
            tuple(shown["folders"]["user"]), ("path", "writable"))
        self.assertEqual(
            [s["id"] for s in status["sessions"]],
            ["session-261216-150000-EST-AAAA", "session-261216-140000-EST-BBBB",
             "session-261216-130000-EST-CCCC"])
        self.assertEqual([s["status"] for s in status["sessions"]],
                         ["running", "stopped", "stopped"])
        self.assertEqual(
            [j["job"] for j in status["jobs"]],
            ["job-261216-160000-DDDD", "job-261216-150000-AAAA",
             "job-261216-140000-BBBB", "job-261216-120000-EEEE"])
        self.assertEqual([j["status"] for j in status["jobs"]],
                         ["running", "running", "stopped", "failed"])
        self.assertEqual(canned("job-start")["job"], "job-261216-170000-FFFF")
        self.assertEqual(canned("info")["account"], "someone")


class ModuleTests(unittest.TestCase):
    def test_rave_command_is_defined(self):
        self.assertTrue(callable(rave_module.rave_command))


if __name__ == "__main__":
    unittest.main()
