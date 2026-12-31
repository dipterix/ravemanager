"""The poller: one thread that copies what `rave` reports into SQLite.

It runs `rave status --json` every FAST seconds while a page asked for the
state in the last PAGE_WINDOW seconds (touch()), else every SLOW seconds,
and writes only the rows that changed. A job's new status becomes a toast
only when two polls in a row agree on it: a poll during a job's handover can
read a wrong status once. Right after the first poll, and then every EVERY
seconds, it copies the profiles and `rave info`, runs `rave job sweep`,
deletes old toasts and old reports of Comments, and keeps HTTPS going
(frontend.upkeep()).

One thread runs every poll, so polls never overlap. A `rave` call that hangs
is never killed: polling pauses until it ends, and state() says since when.
"""
import json
import logging
import threading
import time
from datetime import datetime, timedelta

from django.conf import settings as django_settings
from django.contrib.auth import get_user_model
from django.db import close_old_connections, models, transaction
from django.utils import timezone

from .auth import owner_user
from .comments import sweep_reports
from .dcf import LauncherSettings
from .models import JOB_ACTIVE, Fact, Job, PendingSessionGroup, Profile, Session, Toast
from .rave import JOB_KEYS, PROFILE_KEYS, SESSION_KEYS, RaveCommand, RaveError, rave_command
from .system import https_supported

FAST = 3.0
SLOW = 30.0
PAGE_WINDOW = 10.0
EVERY = 600.0  # the sweep and the refresh
TOAST_DAYS = 1

STATUS_WORDS = ("status", "--json")
PROFILE_WORDS = ("profile", "list", "--json")
INFO_WORDS = ("info", "--json")
NOT_A_STATUS = ("rave status --json printed something without the lists of "
                "sessions and jobs.")
# The StoppedBy of the sessions that the session limit stopped
# (launcher/limits.py)
SESSION_LIMIT_BY = "session limit"

logger = logging.getLogger(__name__)


# ---- values as the rows keep them -----------------------------------------

def _text(value) -> str:
    """Text as a row keeps it: null is ""; a value that is not text is its
    JSON."""
    if value is None:
        return ""
    if isinstance(value, str):
        return value
    return json.dumps(value)


def _number(value):
    """A whole number as a row keeps it: None for null, and for anything
    that is not a whole number."""
    if isinstance(value, bool):
        return None
    if isinstance(value, int):
        return value
    if isinstance(value, float):
        return int(value) if value.is_integer() else None
    if isinstance(value, str):
        try:
            return int(value.strip())
        except ValueError:
            return None
    return None


def _flag(value) -> bool:
    """A yes or no as a row keeps it: JSON true (or the text true or yes)."""
    if isinstance(value, str):
        return value.strip().lower() in ("true", "yes")
    return value is True


def _converters(model, keys) -> dict:
    """For each key, the function that turns rave's value into the value of
    the model's field of that name."""
    found = {}
    for name in keys:
        field = model._meta.get_field(name)
        if isinstance(field, models.BooleanField):
            found[name] = _flag
        elif isinstance(field, models.IntegerField):
            found[name] = _number
        else:
            found[name] = _text
    return found


_JOB_FIELDS = _converters(Job, JOB_KEYS)
_SESSION_FIELDS = _converters(Session, SESSION_KEYS)
_PROFILE_FIELDS = _converters(Profile, PROFILE_KEYS)


def _created_at(text):
    """`created` as a time (datetime.fromisoformat()); None when that fails.

    rave writes an offset ("2026-12-16T15:00:00-05:00"); a time without one
    is taken in the launcher's time zone, as Django keeps only aware times.
    """
    try:
        value = datetime.fromisoformat(text)
    except (TypeError, ValueError):
        return None
    if timezone.is_naive(value):
        value = timezone.make_aware(value)
    return value


# ---- the copies of Job and Session ----------------------------------------

class ChangeConfirmer:
    """Confirms a job's new status when two polls in a row agree on it.

    `confirmed` holds the status of each job as it was last confirmed (or
    set by the baseline), `last` the statuses of the poll before.
    """

    def __init__(self) -> None:
        self.confirmed: dict[str, str] = {}
        self.last: dict[str, str] = {}

    def baseline(self, statuses: dict[str, str]) -> None:
        """Take these statuses as confirmed: nothing in them is a change."""
        self.confirmed = dict(statuses)
        self.last = dict(statuses)

    def observe(self, statuses: dict[str, str]) -> list[tuple[str, str]]:
        """The (job, new status) pairs this poll confirms.

        A status that differs from the confirmed one is confirmed when the
        poll before showed it too; a job first seen after the baseline is
        confirmed the same way. Jobs no longer listed are forgotten.
        """
        changes = [(job, status) for job, status in statuses.items()
                   if self.confirmed.get(job) != status and self.last.get(job) == status]
        confirmed = {job: status for job, status in self.confirmed.items() if job in statuses}
        confirmed.update(changes)
        self.confirmed = confirmed
        self.last = dict(statuses)
        return changes


def toast_text(job: Job, status: str) -> tuple[str, str] | None:
    """(level, text) of the toast for `job` going into `status`; None when
    that change shows none."""
    if job.type == "rave_session" and job.session_id:
        label = job.session_id
    else:
        label = job.title or job.job
    if status == "running":
        if job.type != "rave_session":
            return None
        if job.message:
            return ("success", job.message)
        if job.url:
            return ("success", f"{label} runs at {job.url}.")
        return ("success", f"{label} runs.")
    if status == "done":
        return ("success", f"{label} is done.")
    if status == "failed":
        if job.error:
            return ("danger", f"{label} failed: {job.error}")
        return ("danger", f"{label} failed.")
    if status == "stopped":
        if job.stopped_by == "age limit":
            return ("info", f"{label} was stopped by the age limit.")
        if job.stopped_by == SESSION_LIMIT_BY:
            return ("info", f"{label} was stopped by the session limit.")
        return ("info", f"{label} was stopped.")
    return None


def _differs(row, name: str, value) -> bool:
    if name == "user":
        return row.user_id != (value.pk if value is not None else None)
    return getattr(row, name) != value


def _copy(model, fields: dict, items: list, user_of) -> tuple[dict, int, int]:
    """Make the rows of `model` those of `items` (rave's objects).

    New rows are inserted, a row is saved only when a copied field, its
    `created_at` or its `user` (`user_of(values)`) differs, and rows not in
    `items` are deleted. Returns (the rows by key, rows written, rows
    deleted); every row given back holds the values of `items`.
    """
    key = model._meta.pk.name
    wanted = {}
    for item in items:
        if not isinstance(item, dict):
            continue
        values = {name: convert(item.get(name)) for name, convert in fields.items()}
        if not values[key]:
            continue
        values["created_at"] = _created_at(values["created"])
        values["user"] = user_of(values)
        wanted[values[key]] = values
    existing = {row.pk: row for row in model.objects.order_by()}
    rows, new, written = {}, [], 0
    for ident, values in wanted.items():
        row = existing.get(ident)
        if row is None:
            row = model(**values)
            new.append(row)
        else:
            changed = [name for name, value in values.items() if _differs(row, name, value)]
            for name, value in values.items():
                setattr(row, name, value)
            if changed:
                # `changed` (auto_now) moves only when it is listed
                row.save(update_fields=[*changed, "changed"])
                written += 1
        rows[ident] = row
    if new:
        model.objects.bulk_create(new)
        written += len(new)
    # only when there is something to delete: a delete that matches nothing
    # still runs its statement
    gone = [ident for ident in existing if ident not in wanted]
    deleted = model.objects.filter(pk__in=gone).delete()[0] if gone else 0
    return rows, written, deleted


def apply_status(payload: dict, confirmer: ChangeConfirmer, baseline: bool = False) -> dict:
    """Copy `rave status --json`'s payload into Job and Session.

    A job's user is the User whose username is its owner label, else the
    owner; a session's is its job's, else the owner. With `baseline`, the
    confirmer takes the jobs' statuses as they are and no toast is made;
    otherwise each confirmed change that toast_text() names becomes a Toast
    for the job's user. The rows are written in one transaction, the toasts
    after it. Returns {"written": <rows inserted or changed>, "deleted":
    <rows deleted>, "toasts": [<Toast>]}.
    """
    with transaction.atomic():
        owner = owner_user()
        labels = {_text(item.get("owner")) for item in payload["jobs"] if isinstance(item, dict)}
        labels.discard("")
        named = {user.username: user
                 for user in get_user_model().objects.filter(username__in=labels)}
        jobs, jobs_written, jobs_deleted = _copy(
            Job, _JOB_FIELDS, payload["jobs"], lambda values: named.get(values["owner"], owner))
        sessions, sessions_written, sessions_deleted = _copy(
            Session, _SESSION_FIELDS, payload["sessions"],
            lambda values: jobs[values["job"]].user if values["job"] in jobs else owner)
        pending = dict(PendingSessionGroup.objects.values_list("job", "group_id"))
        if pending:
            applied = []
            for row in sessions.values():
                gid = pending.get(row.job) if row.job else None
                if gid is not None:
                    if row.group_id != gid:
                        row.group_id = gid
                        row.save(update_fields=["group", "changed"])
                        sessions_written += 1
                    applied.append(row.job)
            if applied:
                PendingSessionGroup.objects.filter(job__in=applied).delete()
            ended = [
                jid for jid in pending
                if jid not in applied and jid in jobs and jobs[jid].status not in JOB_ACTIVE
            ]
            if ended:
                PendingSessionGroup.objects.filter(job__in=ended).delete()
            cutoff = timezone.now() - timedelta(days=TOAST_DAYS)
            PendingSessionGroup.objects.filter(created__lt=cutoff).delete()
    statuses = {ident: row.status for ident, row in jobs.items()}
    toasts = []
    if baseline:
        confirmer.baseline(statuses)
    else:
        for ident, status in confirmer.observe(statuses):
            text = toast_text(jobs[ident], status)
            if text is not None:
                toasts.append(Toast(user=jobs[ident].user, level=text[0], text=text[1], job=ident))
        if toasts:
            with transaction.atomic():
                for toast in toasts:
                    toast.save()
    return {"written": jobs_written + sessions_written,
            "deleted": jobs_deleted + sessions_deleted,
            "toasts": toasts}


# ---- the sweep and the refresh ---------------------------------------------

def sweep(rave: RaveCommand, settings: LauncherSettings) -> list[str]:
    """`rave job sweep` with the settings' day limits: the lines it printed.

    No call, and [], when both limits are 0. Then (also when the sweep
    failed) the toasts older than TOAST_DAYS are deleted, and the reports of
    Comments older than a day (comments.sweep_reports()).
    """
    try:
        if not (settings.session_max_days or settings.log_keep_days):
            return []
        text = rave.run(["job", "sweep", f"--max-days={settings.session_max_days}",
                         f"--keep-days={settings.log_keep_days}"])
        return [line.rstrip() for line in text.splitlines() if line.strip()]
    finally:
        try:
            Toast.objects.filter(created__lt=timezone.now() - timedelta(days=TOAST_DAYS)).delete()
        finally:
            sweep_reports()


def refresh(rave: RaveCommand) -> None:
    """refresh_profiles(), then keep `rave info --json` as the Fact
    `info`."""
    refresh_profiles(rave)
    info = rave.json(list(INFO_WORDS))
    if not isinstance(info, dict):
        raise RaveError("rave info --json printed something that is not an object.",
                        list(INFO_WORDS))
    Fact.write("info", info)


def refresh_profiles(rave: RaveCommand) -> None:
    """Copy `rave profile list --json` into Profile (`position` is the
    index; only changed rows are saved; rows gone are deleted). The Profile
    page runs it too, so a profile it saved, or one put in a folder by hand,
    is listed at once."""
    profiles = rave.json(list(PROFILE_WORDS))
    if not isinstance(profiles, list):
        raise RaveError("rave profile list --json printed something that is not a list.",
                        list(PROFILE_WORDS))
    wanted = {}
    for position, item in enumerate(profiles):
        if not isinstance(item, dict):
            continue
        values = {name: convert(item.get(name)) for name, convert in _PROFILE_FIELDS.items()}
        if values["path"] and values["path"] not in wanted:
            values["position"] = position
            wanted[values["path"]] = values
    with transaction.atomic():
        existing = {row.path: row for row in Profile.objects.order_by()}
        new = []
        for path, values in wanted.items():
            row = existing.get(path)
            if row is None:
                new.append(Profile(**values))
                continue
            changed = [name for name, value in values.items() if getattr(row, name) != value]
            if changed:
                for name in changed:
                    setattr(row, name, values[name])
                row.save(update_fields=changed)
        if new:
            # the poller and the Profile page may copy a new profile at once:
            # a row the other one has just written is left as it is (the
            # same `rave profile list` gave both)
            Profile.objects.bulk_create(new, ignore_conflicts=True)
        gone = [path for path in existing if path not in wanted]
        if gone:
            Profile.objects.filter(path__in=gone).delete()


def _failure(caught: Exception, what: str) -> str:
    """The text of a failed refresh or sweep: "rave <command> failed:
    <message>" for a RaveError, else "<what> failed: <type>: <text>"."""
    if isinstance(caught, RaveError) and caught.words:
        command = " ".join(word for word in caught.words if not word.startswith("-"))
        return f"rave {command} failed: {caught}"
    return f"{what} failed: {type(caught).__name__}: {caught}"


def _close_connections() -> None:
    try:
        close_old_connections()
    except Exception:
        logger.exception("The poller could not close its database connections.")


# ---- the poller ------------------------------------------------------------

def launcher_settings() -> LauncherSettings:
    """settings.dcf of the data folder (settings.DATA_DIR, read now)."""
    return LauncherSettings(django_settings.DATA_DIR).load()


class Poller:
    """The thread that polls `rave status --json` (start(), stop()).

    `rave_factory()` gives the RaveCommand of each call, `clock()` the
    seconds touch() and interval() count, `settings_factory()` the
    LauncherSettings of each sweep, and `upkeep()` does the HTTPS chore
    (frontend.upkeep() when None).
    """

    def __init__(self, rave_factory=rave_command, clock=time.monotonic,
                 settings_factory=launcher_settings, upkeep=None):
        self.rave_factory = rave_factory
        self.clock = clock
        self.settings_factory = settings_factory
        self.upkeep = upkeep
        self.confirmer = ChangeConfirmer()
        self._lock = threading.Lock()
        self._wake = threading.Event()
        self._stopping = threading.Event()
        self._thread = None
        self._touched = None
        self._baselined = False
        self._state = {
            "ok": False,
            "error": "",
            "finished": None,
            "running_since": None,
            "sweep_lines": [],
            "refresh_error": "",
            "sweep_error": "",
            "https_error": "",
        }

    # -- pace

    def _fast(self, now: float) -> bool:
        return self._touched is not None and now - self._touched <= PAGE_WINDOW

    def touch(self) -> None:
        """A page asked for the state: poll every FAST seconds for the next
        PAGE_WINDOW seconds. A poller that was slow polls now."""
        now = self.clock()
        with self._lock:
            was_fast = self._fast(now)
            self._touched = now
        if not was_fast:
            self.wake()

    def interval(self) -> float:
        """FAST when a page asked for the state within PAGE_WINDOW seconds,
        else SLOW."""
        now = self.clock()
        with self._lock:
            return FAST if self._fast(now) else SLOW

    def wake(self) -> None:
        """Poll now; during a poll, poll once more after it."""
        self._wake.set()

    # -- the work of a round

    def poll_once(self) -> bool:
        """`rave status --json`, then apply_status(), the first success with
        baseline=True. When rave fails, or its payload lacks either list,
        the tables stay as they are and this gives False."""
        with self._lock:
            self._state["running_since"] = time.time()
        error, failure = "", None
        try:
            payload = self.rave_factory().json(list(STATUS_WORDS))
            if not (isinstance(payload, dict) and isinstance(payload.get("sessions"), list)
                    and isinstance(payload.get("jobs"), list)):
                raise RaveError(NOT_A_STATUS, list(STATUS_WORDS))
            apply_status(payload, self.confirmer, baseline=not self._baselined)
            self._baselined = True
        except RaveError as caught:
            error = f"rave status failed: {caught}"
        except Exception as caught:
            # a database error, say: the next poll tries again
            error, failure = f"rave status failed: {type(caught).__name__}: {caught}", caught
        with self._lock:
            before = self._state["error"]
            self._state.update(ok=not error, error=error, finished=time.time(),
                               running_since=None)
        # logged when it changes, not at every poll of a lasting failure
        if error and error != before:
            logger.warning("%s", error, exc_info=failure)
        elif before and not error:
            logger.info("rave status works again.")
        return not error

    def refresh_once(self) -> bool:
        """refresh(); an error is logged and kept as state()["refresh_error"]."""
        try:
            refresh(self.rave_factory())
        except Exception as caught:
            return self._failed("refresh_error", caught, "The refresh")
        with self._lock:
            self._state["refresh_error"] = ""
        return True

    def sweep_once(self) -> bool:
        """sweep(); its lines are state()["sweep_lines"], an error is logged
        and kept as state()["sweep_error"]."""
        try:
            lines = sweep(self.rave_factory(), self.settings_factory())
        except Exception as caught:
            return self._failed("sweep_error", caught, "The sweep")
        with self._lock:
            self._state.update(sweep_lines=lines, sweep_error="")
        for line in lines:
            logger.info("rave job sweep: %s", line)
        return True

    # NOTE: OS-specific
    def https_once(self) -> bool:
        """The HTTPS chore; what it reports, or its error, is kept as
        state()["https_error"]. None where the launcher serves no HTTPS."""
        if not https_supported():
            return True
        try:
            if self.upkeep is None:
                from .frontend import upkeep
                text = upkeep()
            else:
                text = self.upkeep()
        except Exception as caught:
            return self._failed("https_error", caught, "The HTTPS upkeep")
        with self._lock:
            self._state["https_error"] = text or ""
        if text:
            logger.warning("%s", text)
        return not text

    def _failed(self, key: str, caught: Exception, what: str) -> bool:
        message = _failure(caught, what)
        logger.warning("%s", message, exc_info=None if isinstance(caught, RaveError) else caught)
        with self._lock:
            self._state[key] = message
        return False

    def state(self) -> dict:
        """ok (the last poll worked), error ("" or "rave status failed:
        <message>"), finished (time.time() at the end of the last poll, or
        None), running_since (time.time() at the start of the poll that
        runs, else None), sweep_lines (of the last sweep), refresh_error,
        sweep_error and https_error ("" or what failed)."""
        with self._lock:
            state = dict(self._state)
        state["sweep_lines"] = list(state["sweep_lines"])
        return state

    # -- the thread

    def _guarded(self, work) -> None:
        try:
            work()
        except Exception:
            logger.exception("The poller's %s failed.", work.__name__)

    def run_forever(self) -> None:
        """Poll until stop(): each round polls, runs refresh_once(),
        sweep_once() and https_once() after the first poll and then every
        EVERY seconds, and
        waits max(0, interval() - <the poll's time>) for a wake. The wake
        event is cleared just before each poll, so a wake during a poll
        gives one more poll after it."""
        chores_due = None
        while not self._stopping.is_set():
            _close_connections()
            self._wake.clear()
            began = self.clock()
            self._guarded(self.poll_once)
            took = self.clock() - began
            if not self._stopping.is_set():
                now = self.clock()
                if chores_due is None or now >= chores_due:
                    chores_due = now + EVERY
                    self._guarded(self.refresh_once)
                    self._guarded(self.sweep_once)
                    self._guarded(self.https_once)
            _close_connections()
            if self._stopping.is_set():
                break
            self._wake.wait(max(0.0, self.interval() - took))

    def start(self) -> threading.Thread:
        """Run run_forever() in a daemon thread named "launcher-poller"; a
        poller whose thread runs already is left as it is. Gives the
        thread."""
        with self._lock:
            if self._thread is not None and self._thread.is_alive():
                return self._thread
            self._stopping.clear()
            self._thread = threading.Thread(target=self.run_forever, name="launcher-poller",
                                            daemon=True)
            self._thread.start()
            return self._thread

    def stop(self, timeout: float = 5.0) -> bool:
        """End the loop after the poll that runs (never killed) and wait up
        to `timeout` seconds for it. True when no poller thread runs."""
        self._stopping.set()
        self._wake.set()
        with self._lock:
            thread = self._thread
        if thread is None:
            return True
        if thread is not threading.current_thread():
            thread.join(timeout)
        return not thread.is_alive()


_poller = None
_poller_lock = threading.Lock()


def get_poller() -> Poller:
    """The process's poller, made on first use (not started)."""
    global _poller
    with _poller_lock:
        if _poller is None:
            _poller = Poller()
        return _poller


def set_poller(poller) -> None:
    """Replace the process's poller (tests); None makes a new one at the
    next get_poller()."""
    global _poller
    with _poller_lock:
        _poller = poller
