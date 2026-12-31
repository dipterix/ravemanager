"""The session limit (the settings SessionLimit and SessionLimitAction): how
many RAVE sessions each person may have at a time, 0 for no limit.

A session counts for the owner of its job while the job runs or starts;
sessions started without a job (plain `rave start` in a terminal) do not
count. With refuse, a start at the limit is refused (LimitReached). With
stop-oldest, the new session starts first; then the person's sessions with
the earliest launch time are stopped until the person is back at the limit.
The new session and a session that is still starting are never stopped.
Both settings are read from settings.dcf at each start, so a change needs no
restart and stops nothing by itself.

Every start of a RAVE session goes through start_session(): the Actions of
Start (Apps) and Reproduce (Comments) in actions.run_action(), and the REST
API's session start and comment reproduce, which answer before make_room()
runs in the Action worker pool. One lock per owner keeps that person's
starts and stops in order, while other people's starts go on.
"""
import json
import logging
import threading

from .dcf import SESSION_LIMIT_ACTIONS
from .models import Job, Session
from .poller import SESSION_LIMIT_BY, _created_at, launcher_settings
from .rave import RaveError

logger = logging.getLogger("launcher")

STOP_OLDEST, REFUSE = SESSION_LIMIT_ACTIONS
# the statuses of a job whose session counts
COUNTED = ("running", "starting")

_locks = {}
_locks_guard = threading.Lock()


class LimitReached(Exception):
    """A start that the session limit refuses; str() says why."""


def owner_lock(name):
    """The threading.Lock of the starts and stops of owner `name`: one lock
    for each owner, because stops can take tens of seconds and must not hold
    up other people's starts."""
    with _locks_guard:
        lock = _locks.get(name)
        if lock is None:
            lock = _locks[name] = threading.Lock()
        return lock


def live_sessions(rave, name):
    """The jobs of the RAVE sessions of owner `name` that run or start, from
    `rave job list --type=rave_session --owner=<name> --json` (asked now, as
    the copy in the database can be 30 seconds old): each job's record with
    `launched`, its launch time (`started`, read by poller._created_at(), as
    its UTC offset changes at daylight saving time), None while it starts,
    and `created_at`, its creation time. RaveError when rave fails or prints
    no list."""
    words = ["job", "list", "--type=rave_session", f"--owner={name}", "--json"]
    found = rave.json(words)
    if not isinstance(found, list):
        raise RaveError("rave %s printed something that is not a list." % " ".join(words),
                        words)
    jobs = []
    for job in found:
        if not isinstance(job, dict) or job.get("status") not in COUNTED:
            continue
        running = job.get("status") == "running"
        jobs.append({**job,
                     "launched": _created_at(job.get("started")) if running else None,
                     "created_at": _created_at(job.get("created"))})
    return jobs


def limit_text(count, limit):
    """Why a start is refused when the owner has `count` sessions and the
    limit is `limit`."""
    if count <= limit:
        return (f"You have {count} RAVE session{'' if count == 1 else 's'}, the most that "
                "each person may have. Stop one, then start again.")
    return (f"You have {count} RAVE sessions, more than the {limit} that each person may "
            f"have. Stop {count - limit + 1} of them, then start again.")


def refuse_if_full(rave, settings, name):
    """With SessionLimitAction refuse and a SessionLimit above 0: raise
    LimitReached when owner `name` has that many sessions or more
    (live_sessions())."""
    limit = settings.session_limit
    if settings.session_limit_action != REFUSE or limit <= 0:
        return
    count = len(live_sessions(rave, name))
    if count >= limit:
        raise LimitReached(limit_text(count, limit))


def _age(job):
    """The order in which make_room() stops jobs: the earliest launch time
    first; ties by creation time (a job without one after), then job id."""
    return (job["launched"], job["created_at"] is None,
            job["created_at"] or job["launched"], str(job.get("job")))


def make_room(rave, settings, name, keep_job):
    """With SessionLimitAction stop-oldest and a SessionLimit above 0: stop
    the running sessions of owner `name` with the earliest launch time
    (_age()) until the owner has no more sessions than the limit, with one
    `rave job stop --by=session limit <job>...`. It never stops the job
    `keep_job` (the new session), a job that is still starting, or a job
    without a launch time. Gives the ids of the jobs it stopped."""
    limit = settings.session_limit
    if settings.session_limit_action != STOP_OLDEST or limit <= 0:
        return []
    jobs = live_sessions(rave, name)
    extra = len(jobs) - limit
    if extra <= 0:
        return []
    older = sorted((job for job in jobs
                    if job.get("job") and job.get("job") != keep_job
                    and job.get("status") == "running" and job["launched"] is not None),
                   key=_age)
    chosen = [str(job["job"]) for job in older[:extra]]
    if chosen:
        rave.run(["job", "stop", f"--by={SESSION_LIMIT_BY}", *chosen])
    return chosen


def _make_room_logged(rave, settings, name, keep_job):
    """make_room(), whose failure is logged and never raised: the new
    session has started by then."""
    try:
        stopped = make_room(rave, settings, name, keep_job)
    except RaveError as error:
        logger.warning("The session limit could not stop older sessions of %s: %s",
                       name, error.message)
        return []
    except Exception:
        logger.exception("The session limit failed for %s.", name)
        return []
    if stopped:
        logger.info("The session limit stopped %s of %s.", " ".join(stopped), name)
    return stopped


def _make_room_locked(rave, settings, name, keep_job):
    """_make_room_logged() under the owner's lock: the work that a start of
    the REST API leaves to the Action worker pool."""
    with owner_lock(name):
        return _make_room_logged(rave, settings, name, keep_job)


def _option(words, name):
    """The value of --<name>=<value> in `words`; "" without one."""
    prefix = f"--{name}="
    for word in words:
        if word.startswith(prefix):
            return word[len(prefix):]
    return ""


def start_owner(words):
    """The owner whose sessions a start (`rave job start` words) counts
    against: for a start again of a session that a job owns, that job's
    owner, as rave keeps it at a restart (the launcher's copy of the session
    and of its job); otherwise the --owner of the words."""
    session = _option(words, "session")
    if session:
        job = Session.objects.filter(pk=session).values_list("job", flat=True).first()
        if job:
            owner = Job.objects.filter(pk=job).values_list("owner", flat=True).first()
            if owner:
                return owner
    return _option(words, "owner")


def _job_id(output):
    """The id of the job whose record `rave job start --json` printed; ""
    without one."""
    try:
        record = json.loads(output)
    except ValueError:
        return ""
    return str(record.get("job") or "") if isinstance(record, dict) else ""


def start_session(rave, words, later=False):
    """Start a RAVE session with `words` (`rave job start
    --type=rave_session ... --json`) under the session limit; gives what
    rave printed. Under the owner's lock (start_owner()), with the settings
    read now: refuse_if_full(), the start, then make_room() with the new
    job's id. With `later` (the REST API, whose answer must not wait for
    stops), make_room() runs afterwards in the Action worker pool instead.
    LimitReached when the limit refuses the start; RaveError when rave
    fails. A start without an owner counts for no one."""
    words = list(words)
    owner = start_owner(words)
    if not owner:
        return rave.run(words)
    with owner_lock(owner):
        settings = launcher_settings()
        refuse_if_full(rave, settings, owner)
        output = rave.run(words)
        job = _job_id(output)
        if not later:
            _make_room_logged(rave, settings, owner, job)
    if later:
        from .actions import get_runner
        get_runner().submit_work(_make_room_locked, rave, settings, owner, job)
    return output


def start_session_json(rave, words):
    """start_session() for the REST API, with make_room() later: the JSON
    that rave printed; RaveError when it is not JSON (as
    RaveCommand.json())."""
    words = list(words)
    output = start_session(rave, words, later=True)
    try:
        return json.loads(output)
    except ValueError:
        raise RaveError("rave %s printed something that is not JSON." % " ".join(words), words)
