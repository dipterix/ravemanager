"""The only module that runs the pkg's `rave` command.

No Django import at module level: manage.py and settings use it before
Django is set up.
"""
import json
import logging
import os
import subprocess
import sys

from .system import run_with_time_limit

JOB_KEYS = ("job", "type", "title", "status", "owner", "client", "created", "started",
            "finished", "profile", "command", "method", "session_id", "session_path", "host",
            "port", "url", "log", "start_log", "pid", "exit_status", "error", "stopped_by",
            "message", "warnings")
SESSION_KEYS = ("id", "created", "path", "status", "pid", "host", "port", "url", "root",
                "profile", "log", "job")
PROFILE_KEYS = ("name", "kind", "label", "path", "writable")

logger = logging.getLogger("launcher")


class RaveError(Exception):
    def __init__(self, message, words=None, status=None):
        super().__init__(message)
        self.message = message
        self.words = list(words) if words is not None else []
        self.status = status

    def __str__(self):
        return self.message


class RaveCommand:
    def __init__(self, path, cwd=None):
        self.path = path
        self.cwd = cwd

    def program(self):
        """The words that start `rave`: its path, after this Python when it is
        a Python script (the tests' stand-in, a checkout's front): Windows
        starts only programs (.exe)."""
        if self.path.lower().endswith(".py"):
            return [sys.executable, self.path]
        return [self.path]

    def environment(self):
        """os.environ without the profile variables (Django passes --profile
        when it means one) and without PYTHONDONTWRITEBYTECODE, which
        start_launcher2() sets for the launcher alone: in `rave` and the
        sessions it starts, Python would compile every module at each
        import."""
        env = dict(os.environ)
        env.pop("RAVE_PROFILE_PATH", None)
        env.pop("RAVE_PROFILE_STRICT", None)
        env.pop("PYTHONDONTWRITEBYTECODE", None)
        env.pop("RAVE_LAUNCHER2_RECORD", None)
        env.pop("RAVE_LAUNCHER2_OWNER_PID", None)
        env.pop("RAVE_LAUNCHER2_BUILD", None)
        # Drop processx's cleanup_tree marker so detached RAVE sessions and jobs
        # survive a launcher restart (only Python and Caddy stay in the tree).
        for key in list(env):
            if key.startswith("PROCESSX_"):
                env.pop(key, None)
        return env

    def _call(self, words, timeout=None):
        """The ended subprocess of `rave <words>`; RaveError when it cannot
        run, or when it is still running after `timeout` seconds (None: no
        limit); run_with_time_limit() stops what `rave` runs at the limit."""
        if not self.path:
            raise RaveError(
                "The launcher has no rave command: start it with "
                "ravemanager::start_launcher2().", words)
        if not (os.path.isfile(self.path) and os.access(self.path, os.X_OK)):
            raise RaveError("There is no rave command at %s." % self.path, words)
        cwd = self.cwd if self.cwd and os.path.isdir(self.cwd) else None
        try:
            return run_with_time_limit(
                [*self.program(), *words], timeout, stdin=subprocess.DEVNULL, capture_output=True,
                text=True, encoding="utf-8", errors="replace",
                env=self.environment(), cwd=cwd)
        except subprocess.TimeoutExpired:
            raise RaveError(
                "rave %s did not end within %s seconds." % (" ".join(words), timeout), words)
        except OSError as error:
            raise RaveError("Could not run %s: %s" % (self.path, error), words)

    @staticmethod
    def _failure(done, words):
        message = (done.stderr or "").strip()
        if not message:
            message = "rave %s ended with exit status %d." % (" ".join(words), done.returncode)
        return RaveError(message, words, done.returncode)

    def run(self, words):
        words = list(words)
        done = self._call(words)
        if done.returncode != 0:
            raise self._failure(done, words)
        if done.stderr:
            logger.debug("rave %s: %s", " ".join(words), done.stderr.strip())
        return done.stdout

    def json_result(self, words, timeout=None):
        """The JSON object `rave <words>` printed, whatever its exit status:
        `rave profile check|set|import --json` print their answer and end
        with status 1 when problems remain. RaveError when it printed no
        JSON object: then standard error says why (an R error, say), or when
        it ran past `timeout` seconds."""
        words = list(words)
        done = self._call(words, timeout=timeout)
        try:
            answer = json.loads(done.stdout)
        except ValueError:
            answer = None
        if isinstance(answer, dict):
            return answer
        if done.returncode != 0:
            raise self._failure(done, words)
        raise RaveError(
            "rave %s printed something that is not a JSON object." % " ".join(words), words)

    def json(self, words):
        text = self.run(words)
        try:
            return json.loads(text)
        except ValueError:
            raise RaveError(
                "rave %s printed something that is not JSON." % " ".join(words),
                list(words))


def rave_command():
    from django.conf import settings
    return RaveCommand(settings.RAVE_COMMAND, cwd=str(settings.DATA_DIR))
