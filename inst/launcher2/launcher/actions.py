"""Start, Stop and Delete (Apps), the jobs of Configuration and the reports
of Comments (kind "comment_report") as Action rows, run by worker threads
through `rave`; the HTTPS requests of Admin Tools (kind "https") through
frontend.https_action(); and the waits for a remote server's comments
(launcher/remote_comment_views.py): until its report is ready (kind
remote_report) or the session its Reproduce started runs (kind
remote_reproduce), through its REST API. A start (Start, Reproduce) runs
under the session limit (launcher/limits.py)."""
import json
import logging
import threading
import time
from concurrent.futures import ThreadPoolExecutor

from django.utils import timezone

from . import comments, limits
from .models import Action, PendingSessionGroup, Toast
from .rave import RaveError, rave_command
from .remote_client import RemoteError, client_for_user_remote
from .tls import TlsError

logger = logging.getLogger("launcher")

REMOTE_KINDS = ("remote_report", "remote_reproduce")
# how long a remote server's report is waited for, and how often it is asked
REPORT_WAIT = 2 * 3600.0
REPORT_EVERY = 5.0
# how long the session of a remote Reproduce is waited for, and how long one
# request waits on the server (its job view waits up to 60 s)
SESSION_WAIT = 600.0
SESSION_STEP = 30.0
# the answers a server gives again when asked again
FINAL_STATUSES = (400, 401, 403, 404)
# the clock and the pause of the waits (the tests' own)
_clock = time.monotonic
_sleep = time.sleep


def start_words(*, profile, host, port, session, owner, client, open_browser, from_comment=""):
    """The words of `rave job start --type=rave_session`. `from_comment` (a
    comment's folder, Comments' Reproduce) makes the new session load the
    pipeline settings that comment was made with."""
    words = [f"--profile={profile}"] if profile else []
    words += ["job", "start", "--type=rave_session", f"--owner={owner}",
              f"--client={client}", f"--host={host}"]
    if port:
        words.append(f"--port={port}")
    if session:
        words.append(f"--session={session}")
    if open_browser:
        words.append("--open")
    if from_comment:
        words.append(f"--from-comment={from_comment}")
    words.append("--json")
    return words


def stop_words(job="", session="", by=""):
    if job:
        return ["job", "stop", f"--by={by}", job] if by else ["job", "stop", job]
    return ["session", "stop", session]


def delete_words(job="", session=""):
    if job:
        return ["job", "delete", job]
    return ["session", "delete", session]


def new_action(user, kind, target, words, group=None):
    return Action.objects.create(
        user=user, kind=kind, target=target, words=json.dumps(list(words)),
        status="queued", group=group)


def _job_of(action) -> dict:
    """The job record `rave job start --json` printed; {} without one."""
    try:
        job = json.loads(action.output)
    except ValueError:
        return {}
    return job if isinstance(job, dict) else {}


def action_toast(action):
    """(level, text) of the toast for a finished action."""
    if action.status == "failed":
        return "danger", action.output
    if action.kind == "job":
        # a job of Configuration: it waits its turn, or has started
        job = _job_of(action)
        what = job.get("title") or "The job"
        ident = job.get("job") or "no id"
        if job.get("status") == "queued":
            return "info", "%s (%s) waits for the jobs before it." % (what, ident)
        return "info", "%s (%s) started. Its log is in Terminal." % (what, ident)
    if action.kind == "start":
        job = _job_of(action)
        if job.get("status") == "running":
            return "success", "%s runs at %s." % (job.get("session_id"), job.get("url"))
        return "info", "Starting %s (%s)." % (
            job.get("session_id") or "a new RAVE session", job.get("job"))
    if action.kind == "comment_report":
        # `rave comment report --json`: {html, markdown, comments}
        count = _job_of(action).get("comments")
        if isinstance(count, int) and not isinstance(count, bool):
            return "success", "The report of %d comment%s is ready." % (
                count, "" if count == 1 else "s")
        return "success", "The report is ready."
    if action.kind == "remote_report":
        server, _, _, count = _remote_words(action)
        count = int(count) if count.isdigit() else 0
        return "success", "The report of %d comment%s on %s is ready." % (
            count, "" if count == 1 else "s", server)
    if action.kind == "remote_reproduce":
        server, job_id = _remote_words(action)[:2]
        job = _job_of(action)
        session = job.get("session_id") or "The new session"
        if job.get("status") == "running":
            if job.get("url"):
                return "success", "%s runs on %s at %s." % (session, server, job.get("url"))
            return "success", "%s runs on %s." % (session, server)
        return "info", "%s on %s (%s) has not started yet: Apps shows it once it runs." % (
            session, server, job_id)
    lines = [line.strip() for line in action.output.splitlines() if line.strip()]
    if action.kind == "delete" and action.target == "all-inactive":
        # Delete inactive (Settings, the card Jobs): how many, not a line a job
        count = sum(line.startswith("Deleted ") for line in lines)
        return "success", "Deleted %d job%s." % (count, "" if count == 1 else "s")
    # Stop all: a line a job
    return "success", ("\n" if action.target.startswith("all-") else " ").join(lines)


def _toast_job(action):
    if action.kind in ("start", "job"):
        return str(_job_of(action).get("job") or "")
    if action.kind == "remote_report":
        # its target is a server's name
        return ""
    return action.target if action.target.startswith("job-") else ""


def _remote_words(action) -> list:
    """The words of a remote Action, as texts: [server, the server's report
    or job, ...]."""
    try:
        words = json.loads(action.words)
    except ValueError:
        words = []
    words = [str(word) for word in words] if isinstance(words, list) else []
    return words + [""] * (4 - len(words))


def _wait_report(client, report_id: str) -> str:
    """Wait until the server's report `report_id` is ready: the text of its
    status. RemoteError when it failed, is gone, or is not ready after
    REPORT_WAIT seconds; a server that does not answer is asked again."""
    deadline = _clock() + REPORT_WAIT
    while True:
        try:
            data = client.comment_report_status(report_id)
        except RemoteError as error:
            if error.status in FINAL_STATUSES or _clock() >= deadline:
                raise
            data = {}
        status = str(data.get("status") or "")
        text = str(data.get("text") or "")
        if status == "done" and data.get("ready") is True:
            return text
        if status in ("done", "failed"):
            raise RemoteError(text or "The report could not be made.")
        if _clock() >= deadline:
            raise RemoteError("The report is not ready after %d hours." % (REPORT_WAIT // 3600))
        _sleep(REPORT_EVERY)


def _wait_session(client, job_id: str) -> dict:
    """Wait until the server's job `job_id` (a new RAVE session) runs: its
    record, as the server's job view gives it; the record as it is when it
    still starts after SESSION_WAIT seconds. RemoteError when the job ended
    before it ran."""
    deadline = _clock() + SESSION_WAIT
    while True:
        wait = max(0.0, min(SESSION_STEP, deadline - _clock()))
        try:
            data = client.job_show(job_id, timeout=wait)
        except RemoteError as error:
            if error.status in FINAL_STATUSES or _clock() >= deadline:
                raise
            _sleep(REPORT_EVERY)
            continue
        status = str(data.get("status") or "")
        if status == "running":
            return data
        if status in ("done", "failed", "stopped"):
            why = str(data.get("error") or data.get("message") or "")
            raise RemoteError("The session did not start (%s)%s" % (
                status, ": " + why if why else "."))
        if _clock() >= deadline:
            return data
        _sleep(1.0)


def _run_remote(action) -> str:
    """The output of a remote Action: the text of the server's report, or
    the record of the job of its new session (JSON)."""
    server, ident = _remote_words(action)[:2]
    _, client = client_for_user_remote(action.user, server)
    if action.kind == "remote_report":
        return _wait_report(client, ident)
    return json.dumps(_wait_session(client, ident))


def _unexpected(action, error):
    logger.error("Action %s failed unexpectedly", action.pk, exc_info=error)
    action.status = "failed"
    action.output = "The launcher could not run this action: %s: %s" % (
        type(error).__name__, error)


def _keep_comments(rave):
    """Copy the comments saved in the sessions' folders and save their
    pipeline settings (comments.scan(), trying again what failed): before
    Delete takes a session's folder away, and after Stop, as the folder of
    a stopped session may be a temporary one that a restart clears. Never
    fails the action."""
    try:
        comments.scan(retry=True, rave=rave)
    except Exception:
        logger.exception("The comments of the sessions could not be copied.")


def run_action(action_id, rave=None):
    """Run one Action; whatever happens, it ends "done" or "failed" with
    `finished` set. Delete and Stop keep the sessions' comments first and
    afterwards (_keep_comments()). A start runs under the session limit
    (limits.start_session()), which may refuse it."""
    action = Action.objects.get(pk=action_id)
    action.status = "running"
    action.save(update_fields=["status"])
    try:
        if action.kind == "https":
            from .frontend import https_action
            action.output = https_action(json.loads(action.words))
        elif action.kind in REMOTE_KINDS:
            action.output = _run_remote(action)
        else:
            rave = rave or rave_command()
            if action.kind == "delete":
                _keep_comments(rave)
            try:
                if action.kind == "start":
                    action.output = limits.start_session(rave, json.loads(action.words))
                else:
                    action.output = rave.run(json.loads(action.words))
            finally:
                if action.kind == "stop":
                    _keep_comments(rave)
        action.status = "done"
    except limits.LimitReached as error:
        action.output = str(error)
        action.status = "failed"
    except RaveError as error:
        action.output = error.message
        action.status = "failed"
    except TlsError as error:
        action.output = str(error)
        action.status = "failed"
    except RemoteError as error:
        action.output = "%s: %s" % (_remote_words(action)[0], error.message)
        action.status = "failed"
    except Exception as error:
        _unexpected(action, error)
    action.finished = timezone.now()
    action.save(update_fields=["status", "output", "finished"])
    if (action.kind == "start" and action.status == "done"
            and action.group_id is not None and not action.target):
        try:
            info = _job_of(action)
            PendingSessionGroup.assign(
                str(info.get("job") or ""),
                action.group_id,
                str(info.get("session_id") or ""),
            )
        except Exception:
            logger.exception("Could not assign group for start action %s", action.pk)
    try:
        level, text = action_toast(action)
        job = _toast_job(action)
    except Exception as error:
        _unexpected(action, error)
        action.save(update_fields=["status", "output"])
        level, text, job = "danger", action.output, ""
    try:
        Toast.objects.create(user=action.user, level=level, text=text, job=job, action=action)
    except Exception:
        logger.exception("Could not make the toast of action %s", action.pk)
    return action


def _wake_poller(action):
    from . import poller
    poller.get_poller().wake()


class ActionRunner:
    """Runs Actions off the request: four workers, one more for the reports
    of comments, which run one at a time, and four for the waits for remote
    servers. A report waits for R, rmarkdown and pandoc over any number of
    comments, and a wait for a remote server's report may last hours: they
    must never hold the workers that start, stop and delete sessions. A
    runner given one `executor` only (the tests') keeps everything in it."""

    def __init__(self, executor=None, on_done=None, close_connections=True,
                 report_executor=None, remote_executor=None):
        if report_executor is None:
            report_executor = executor or ThreadPoolExecutor(
                max_workers=1, thread_name_prefix="launcher-report")
        if remote_executor is None:
            remote_executor = executor or ThreadPoolExecutor(
                max_workers=4, thread_name_prefix="launcher-remote-wait")
        self.executor = executor or ThreadPoolExecutor(
            max_workers=4, thread_name_prefix="launcher-action")
        self.report_executor = report_executor
        self.remote_executor = remote_executor
        self.on_done = on_done or _wake_poller
        self.close_connections = close_connections

    def submit(self, action):
        if action.kind == "comment_report":
            executor = self.report_executor
        elif action.kind in REMOTE_KINDS:
            executor = self.remote_executor
        else:
            executor = self.executor
        return executor.submit(self._work, action.pk)

    def _work(self, action_id):
        try:
            action = run_action(action_id)
            self.on_done(action)
        except Exception:
            # a database error in Action.objects.get() or a save, say: the
            # Future that keeps it is never read, so it is logged here
            logger.exception("The worker of action %s failed.", action_id)
        finally:
            if self.close_connections:
                from django.db import connections
                connections.close_all()

    def submit_work(self, work, *args):
        """Run `work(*args)`, which is no Action, in the workers that start,
        stop and delete sessions: the stops of the session limit after a
        start of the REST API (limits.start_session())."""
        return self.executor.submit(self._run_work, work, args)

    def _run_work(self, work, args):
        try:
            work(*args)
        except Exception:
            # as in _work(): no one reads the Future
            logger.exception("The work %s of the launcher failed.",
                             getattr(work, "__name__", work))
        finally:
            if self.close_connections:
                from django.db import connections
                connections.close_all()


_runner = None
_lock = threading.Lock()


def get_runner():
    global _runner
    with _lock:
        if _runner is None:
            _runner = ActionRunner()
        return _runner


def set_runner(runner):
    global _runner
    with _lock:
        _runner = runner
