"""The pages, and the JSON the pages fetch.

Apps lists the RAVE sessions and the other jobs a person may see (every row
for a superuser; for others, their own jobs plus their own RAVE sessions and
sessions assigned to an enabled group they belong to, where group members may
read and launch but not stop or delete another member's session); the card Jobs of Admin Tools lists
every job. Start, Stop and Delete (and Restart of a failed job,
config_views.restart_job()) become Action
rows that the runner's worker threads give to `rave` (launcher/actions.py),
so those requests answer 202 at once; only ids of rows a person may see
reach `rave`. /state/ is what the pages fetch every 3 s: it keeps the poller
fast, and gives the tables of the page that asks for them. Whether a request comes from this Mac is request.launcher_local, which
LocalOwnerMiddleware sets from REMOTE_ADDR alone; the Host header only builds
links (and the URLs in a remote person's toasts) and picks where a remote
person's session listens.
"""
import os
import re
from urllib.parse import quote, urlsplit

from django.conf import settings
from django.contrib import messages
from django.contrib.auth import authenticate
from django.contrib.auth import login as auth_login
from django.contrib.auth import logout as auth_logout
from django.contrib.auth.decorators import login_not_required
from django.db.models import Max
from django.http import HttpResponse, HttpResponseRedirect, JsonResponse
from django.http.request import split_domain_port
from django.shortcuts import render, resolve_url
from django.template.loader import render_to_string
from django.views.decorators.http import require_GET, require_POST

from . import lifecycle
from .actions import delete_words, get_runner, new_action, start_words, stop_words
from .auth import (
    allowed_profile,
    can_manage_session,
    default_group_for,
    resolve_session_group,
    session_owner_label,
    start_groups_for,
    visible_jobs,
    visible_sessions,
)
from .config_views import NO_PROFILE, job_profile, job_types, restart_check
from .context import statusbar
from .frontend import _is_navigation, get_frontend
from .logs import read_log
from .models import JOB_ACTIVE, JOB_STOPPABLE, SESSION_BUSY, Job, Profile, Toast, UserSettings
from .net import ipv4_addresses, local_addresses, normal_address
from .poller import get_poller
from .remote_client import RemoteError, client_for_user_remote, get_remote_cache
from .system import NO_FILE_BROWSER, open_folder, owner_username, python_sources

PORT_TEXT = "The port must be a number from 1024 to 65535, or empty (or 0) for a random free one."
HOST_TEXT = "Choose a host from the list."
PROFILE_TEXT = "Choose a profile from the list."
CANNOT_START = ("Your account cannot start RAVE sessions: ask the owner to add you to an "
                "enabled group.")
OWNER_ONLY = "Only the owner can stop or delete a session that no job owns."
SESSION_OWNER_ONLY = "Only the session's owner can stop or delete it."
ONLY_HERE = "Open folder works only on this computer."
OFFSET_TEXT = "The offset must be a whole number of bytes."
STARTING = "Starting a RAVE session..."
RESTARTING = "The launcher restarts; this page reconnects in a few seconds."
NOT_RECORDED = "Not recorded: made in Terminal, or by an older launcher"
NO_JOB_TYPES = "Your account may not start background jobs. Ask the owner if it should."
STOP_WHAT = "Name what to stop: sessions or jobs."
NOTHING_TO_STOP = {"sessions": "No RAVE session of yours is running.",
                   "jobs": "No background job of yours is running."}
NO_NAME = "Type the user name to switch to."
SWITCH_FAILED = ("The name or the password is wrong, or the account is not active. You are "
                 "still {name}.")

# an empty port (or 0) is a random free one
_PORT = re.compile(r"[0-9]{0,5}")
# a byte offset or a toast id; 18 digits at most, so int() never refuses it
_WHOLE = re.compile(r"[0-9]{1,18}")



# ---- helpers ---------------------------------------------------------------

def start_hosts() -> list[tuple[str, str]]:
    """The hosts the owner's start dialog offers, (value, label)."""
    hosts = [("127.0.0.1", "localhost (this computer only)"),
             ("0.0.0.0", "All network interfaces (0.0.0.0)")]
    return hosts + [(address, address) for address in ipv4_addresses()]


def request_host(request) -> str:
    """The Host header without its port (an IPv6 address keeps its
    brackets). It builds links and picks a remote person's host; it never
    decides whether a request comes from this Mac."""
    domain, _ = split_domain_port(request.get_host())
    return domain


def _local(request) -> bool:
    return bool(getattr(request, "launcher_local", False))


def remote_host(request) -> str:
    """Where a session of someone not on this Mac listens: the address of
    this Mac they reached the launcher at, else 0.0.0.0."""
    host = request_host(request)
    if host.startswith("[") and host.endswith("]"):
        host = host[1:-1]
    address = normal_address(host)
    return address if address in local_addresses() else "0.0.0.0"


def _url_port(url: str):
    try:
        return urlsplit(url).port
    except ValueError:
        return None


_LOOPBACK_HOSTS = frozenset({"", "127.0.0.1", "localhost", "0.0.0.0",
                               "::", "[::]", "::1", "[::1]"})


def _is_loopback_reachable(host: str) -> bool:
    return (host or "").strip().lower() in _LOOPBACK_HOSTS


def _https_base() -> str:
    """https://<name>[:<HttpsPort>] when Caddy runs and resolves here, else ""."""
    return get_frontend().https_url().rstrip("/")


def session_upstream(session) -> str:
    """Loopback dial address Caddy can reach for `session`, or "" when the
    session has no port or listens exclusively on a non-loopback address
    (macOS Local Network Privacy drops Caddy's outbound calls to LAN IPs)."""
    port = session.port or _url_port(session.url)
    if not port:
        return ""
    host = (session.host or "").strip().lower()
    if host in ("", "127.0.0.1", "localhost", "0.0.0.0"):
        return f"127.0.0.1:{port}"
    if host in ("::", "[::]", "::1", "[::1]"):
        return f"[::1]:{port}"
    return ""


def session_https_url(session, base: str = "") -> str:
    """https://<name>[:<HttpsPort>]/s/<id>/ when HTTPS is available and Caddy
    can reach `session` on loopback, else ""."""
    if not base or not session_upstream(session):
        return ""
    return f"{base}/s/{session.id}/"


def open_url(session, request) -> str:
    """Where a person opens `session`: its HTTPS proxy URL when HTTPS is
    available and the session is reachable on loopback; otherwise on this Mac
    its url (else http://127.0.0.1:<port>/), and elsewhere
    http://<request_host>:<port>/. "" when its port is not known."""
    https_url = session_https_url(session, _https_base())
    if https_url:
        return https_url
    if _local(request):
        if session.url:
            return session.url
        return f"http://127.0.0.1:{session.port}/" if session.port else ""
    port = session.port or _url_port(session.url)
    return f"http://{request_host(request)}:{port}/" if port else ""


# A URL of this Mac's loopback as rave writes it: http://127.0.0.1:<port>/
# for a session on 0.0.0.0, ::, 127.0.0.1 or localhost; http://[::1]:<port>/
# for one on ::1
_LOOPBACK_URL = re.compile(r"http://(?:127\.0\.0\.1|\[::1\]):([0-9]+)")
_LOOPBACK_URL_SLASH = re.compile(r"http://(?:127\.0\.0\.1|\[::1\]):[0-9]+/?")
# ("of this Mac": a job made before RAVE ran on Windows)
_LOCAL_HINT = re.compile(r" Other computers on the network can open it on port [0-9]+ of this "
                         r"(?:computer|Mac)\.")
_SESSION_ID = re.compile(r"\b(session-[A-Za-z0-9_+-]+)")


def remote_text(text: str, request, session_id: str = "", https_base: str = "") -> str:
    """`text` (a toast's) as the person of `request` reads it. When HTTPS is
    available and the toast names a session's loopback URL, rewrite it to the
    session's HTTPS proxy URL; otherwise, off this Mac rewrite each loopback
    URL to request_host() with its own port, and on this Mac keep `text`."""
    if https_base:
        sid = session_id
        if not sid:
            found = _SESSION_ID.search(text)
            sid = found.group(1) if found else ""
        if sid and _LOOPBACK_URL_SLASH.search(text):
            text = _LOOPBACK_URL_SLASH.sub(f"{https_base}/s/{sid}/", text)
            return _LOCAL_HINT.sub("", text)
    if _local(request):
        return text
    host = request_host(request)
    return _LOOPBACK_URL.sub(lambda found: f"http://{host}:{found.group(1)}", text)


def session_address(host: str, port) -> str:
    """Where a session listens, as its row shows it: "<host>:<port>" (an
    IPv6 host in brackets), "port <port>" without a host, "" without a
    port."""
    if port is None:
        return ""
    if not host:
        return f"port {port}"
    if ":" in host:
        host = f"[{host}]"
    return f"{host}:{port}"


def badge(status: str) -> str:
    """The badge class of a status."""
    if status in ("running", "done"):
        return "text-bg-success"
    if status in ("starting", "queued"):
        return "text-bg-info"
    if status == "failed":
        return "text-bg-danger"
    return "text-bg-secondary"


def profile_cell(path: str, profiles: dict) -> dict:
    """A profile as the pages show it: its label among `profiles` (the
    Profile rows by path), "<file name> (not listed)" for a file not among
    them, "unknown" (muted) when it was not recorded."""
    if not path:
        return {"text": "unknown", "title": NOT_RECORDED, "muted": True}
    row = profiles.get(path)
    if row is not None:
        return {"text": row.label or row.name or path, "title": path, "muted": False}
    name = os.path.basename(path)
    if name.lower().endswith(".dcf"):
        name = name[:-4]
    return {"text": f"{name} (not listed)", "title": path, "muted": False}


def _can_start(user) -> bool:
    return bool(user.is_superuser or allowed_profile(user) is not None)


def _error(text: str, status: int) -> JsonResponse:
    return JsonResponse({"error": text}, status=status)


# ---- the tables ------------------------------------------------------------

def _session_row(session, jobs, profiles, request, https_base: str = "") -> dict:
    job = jobs.get(session.job) if session.job else None
    status = session.status
    running = status == "running"
    https_url = session_https_url(session, https_base)
    https_note = ""
    if https_url:
        address = https_url
        url = https_url if running else ""
    elif https_base and status == "starting" and _is_loopback_reachable(session.host):
        address = f"{https_base}/s/{session.id}/"
        url = ""
    else:
        address = session_address(session.host, session.port)
        url = open_url(session, request) if running else ""
        if https_base and running and session.host and not _is_loopback_reachable(session.host):
            https_note = (f"Listening only on {session.host}: stop and restart this "
                          "session to serve it over HTTPS.")
    is_owner = can_manage_session(request.user, session)
    # a session that no job owns: `rave session stop|delete`, superuser only
    can_stop = bool(is_owner and (job is not None or request.user.is_superuser))
    stop_reason = "" if can_stop else (OWNER_ONLY if is_owner else SESSION_OWNER_ONLY)
    return {
        "id": session.id,
        "job_label": session.job,
        "job": job.job if job is not None else "",
        "owner": session_owner_label(session),
        "group": session.group.name if session.group_id and session.group else "",
        "status": status,
        "badge": badge(status),
        "running": running,
        "starting": status == "starting",
        "busy": status in SESSION_BUSY,
        "address": address,
        "url": url,
        "https_note": https_note,
        "profile": profile_cell(session.profile, profiles),
        "host": session.host,
        "port": "" if session.port is None else str(session.port),
        "can_stop": can_stop,
        "can_delete": can_stop,
        "stop_reason": stop_reason,
        "folder": bool(session.path),
        "remote": "",
    }


def _remote_session_row(snap: dict, sess: dict) -> dict:
    status = str(sess.get("status") or "stopped")
    running = bool(sess.get("running", status == "running"))
    starting = bool(sess.get("starting", status == "starting"))
    busy = bool(sess.get("busy", status in SESSION_BUSY))
    url = str(sess.get("url") or "")
    prof_text = str(sess.get("profile") or "")
    can_stop = bool(sess.get("can_stop", True))
    can_delete = bool(sess.get("can_delete", can_stop))
    stop_reason = str(sess.get("stop_reason") or ("" if can_stop else SESSION_OWNER_ONLY))
    return {
        "id": str(sess.get("id") or ""),
        "job_label": str(sess.get("job_label") or sess.get("job") or ""),
        "job": str(sess.get("job") or ""),
        "owner": str(sess.get("owner") or ""),
        "group": str(sess.get("group") or ""),
        "status": status,
        "badge": badge(status),
        "running": running,
        "starting": starting,
        "busy": busy,
        "address": url if running and url else (snap.get("url") or ""),
        "url": url if running else "",
        "https_note": "",
        "profile": {
            "text": prof_text or "unknown",
            "title": prof_text or "Remote profile",
            "muted": not bool(prof_text),
        },
        "host": "",
        "port": "",
        "can_stop": can_stop,
        "can_delete": can_delete,
        "stop_reason": stop_reason,
        "folder": False,
        "remote": snap["name"],
    }


def _job_row(job, restart) -> dict:
    """A row of _jobs.html; `restart` is restart_check() of the person who
    sees the table: Restart is enabled when it finds nothing against it, and
    its title says why not otherwise."""
    reason = restart(job)
    return {
        "job": job.job,
        "type": job.type,
        "title": job.title,
        "owner": job.owner,
        "created_at": job.created_at,
        "created": job.created,
        "status": job.status,
        "badge": badge(job.status),
        "error": job.error,
        "can_stop": job.status in JOB_STOPPABLE,
        "active": job.status in JOB_ACTIVE,
        "can_restart": not reason,
        "restart_reason": reason,
    }


def tables(request, jobs: list, can_start: bool) -> dict:
    """What _sessions.html and _jobs.html show to `request.user`; `jobs`
    are their visible jobs. A session job shows in its session's row; one
    that ended with no session row (its `rave session new` failed, say)
    shows with the other jobs, where it can be deleted. One that is queued,
    starts or runs with no session row is left out: every New session has
    none for its first seconds, and would flash the Other jobs card."""
    by_id = {job.job: job for job in jobs}
    profiles = {row.path: row for row in Profile.objects.all()}
    sessions = list(visible_sessions(request.user))
    shown = {session.job for session in sessions if session.job}
    https_base = _https_base()
    session_rows = [_session_row(session, by_id, profiles, request, https_base=https_base)
                    for session in sessions]
    restart = restart_check(request.user)
    job_rows = [_job_row(job, restart) for job in jobs
                if job.type != "rave_session"
                or (job.job not in shown and job.status not in JOB_ACTIVE)]
    remote_snaps = get_remote_cache().snapshot(request.user)
    remote_notes = []
    for snap in remote_snaps:
        for sess in snap.get("sessions") or []:
            if isinstance(sess, dict) and sess.get("id"):
                session_rows.append(_remote_session_row(snap, sess))
        if snap.get("error"):
            remote_notes.append({"name": snap["name"], "text": snap["error"]})
        elif snap.get("loading"):
            remote_notes.append({"name": snap["name"], "text": "Connecting..."})
    return {
        "session_rows": session_rows,
        "has_remotes": bool(remote_snaps),
        "remote_notes": remote_notes,
        "job_rows": job_rows,
        # Hide inactive (RAVE Sessions, Background Jobs): when no row of a
        # table is active, hiding the inactive ones leaves a line in its place
        "sessions_all_inactive": bool(session_rows) and not any(row["busy"] for row in session_rows),
        "jobs_all_inactive": bool(job_rows) and not any(row["active"] for row in job_rows),
        "can_start": can_start,
        "cannot_start": CANNOT_START,
        # Open folder: a superuser on this Mac
        "owner_here": bool(request.user.is_superuser and _local(request)),
    }


def admin_job_rows(jobs: list, user) -> list[dict]:
    """The rows of the card Jobs (Admin Tools): every job, a session's job
    too, named by its session; Restart as `user` may use it."""
    restart = restart_check(user)
    rows = []
    for job in jobs:
        row = _job_row(job, restart)
        if job.type == "rave_session" and job.session_id:
            row["title"] = job.session_id
        rows.append(row)
    return rows


def log_entries(user, jobs: list) -> list[dict]:
    """The logs the terminal panel offers: `jobs` (the user's visible jobs,
    newest first), label "<job> <session id or title>", then the visible
    sessions no job owns, label "<session id>". `file` is the one the panel
    reads: a job's log once it has one, else its start_log."""
    entries = []
    for job in jobs:
        entries.append({
            "kind": "job", "id": job.job,
            "label": f"{job.job} {job.session_id or job.title}".rstrip(),
            "file": "start_log" if job.start_log and not job.log else "log",
        })
    owned = {job.job for job in jobs}
    for session in visible_sessions(user):
        if not (session.job and session.job in owned):
            entries.append({"kind": "session", "id": session.id, "label": session.id,
                            "file": "log"})
    for snap in get_remote_cache().snapshot(user):
        rname = snap["name"]
        for sess in snap.get("sessions") or []:
            if not isinstance(sess, dict) or not sess.get("id"):
                continue
            sid = str(sess["id"])
            jid = str(sess.get("job") or "")
            entries.append({
                "kind": "job" if jid else "session",
                "id": jid or sid,
                "remote": rname,
                "label": f"[{rname}] {sid}",
                "file": "log",
            })
    return entries


def _toasts(request) -> tuple[list[dict], int]:
    """(toasts, toast_after) of /state/: with `after` (an id), the toasts the
    user may see after it, their text as remote_text() gives it, with the
    job and the action each is about ("" and null when none); without one,
    none and the newest id."""
    user = request.user
    rows = Toast.objects.all() if user.is_superuser else Toast.objects.filter(user=user)
    newest = rows.aggregate(newest=Max("id"))["newest"] or 0
    text = request.GET.get("after", "")
    # an id newer than every toast (a new database) is no `after` either
    if not _WHOLE.fullmatch(text) or int(text) > newest:
        return [], newest
    after = int(text)
    pending = list(rows.filter(pk__gt=after).order_by("pk"))
    https_base = _https_base()
    sessions_by_job = {}
    if https_base and pending:
        job_ids = {toast.job for toast in pending if toast.job}
        if job_ids:
            sessions_by_job = dict(
                Job.objects.filter(job__in=job_ids).values_list("job", "session_id")
            )
    found = [{"id": toast.pk, "level": toast.level,
              "text": remote_text(toast.text, request,
                                  session_id=sessions_by_job.get(toast.job, "") or "",
                                  https_base=https_base),
              "job": toast.job, "action": toast.action_id}
             for toast in pending]
    return found, (found[-1]["id"] if found else after)


# ---- pages -----------------------------------------------------------------

def _remote_server_options(user) -> list[dict]:
    """Safe remote server descriptors for the Apps start dialog."""
    out = []
    for snap in get_remote_cache().snapshot(user):
        out.append({
            "name": snap["name"],
            "url": snap.get("url", ""),
            "remote_user": snap.get("remote_user", ""),
            "profiles": snap.get("profiles") or [],
            "groups": snap.get("groups"),
            "default_group": str(snap.get("default_group") or ""),
            "can_start": bool(snap.get("can_start", True)),
            "https_active": bool(snap.get("https_active", False)),
            "ok": bool(snap.get("ok", False)),
        })
    return out


@require_GET
def apps(request):
    user = request.user
    jobs = list(visible_jobs(user))
    can_start_local = _can_start(user)
    remote_servers = _remote_server_options(user)
    context = tables(request, jobs, can_start_local)
    https_base = _https_base()
    def_group = default_group_for(user)
    context.update(
        https_active=bool(https_base),
        https_origin=https_base,
        can_start_local=can_start_local,
        can_start_any=bool(can_start_local or remote_servers),
        remote_servers=remote_servers,
        start_groups=[g.name for g in start_groups_for(user)],
        default_group=def_group.name if def_group is not None else "",
    )
    if user.is_superuser:
        own = UserSettings.objects.filter(user=user).first()
        context.update(profiles=list(Profile.objects.all()), hosts=start_hosts(),
                       default_profile=own.default_profile if own is not None else "")
    else:
        allowed = allowed_profile(user)
        profiles = {row.path: row for row in Profile.objects.all()}
        context.update(allowed_label=profile_cell(allowed, profiles)["text"] if allowed else "",
                       remote_host=remote_host(request))
    # New job: the types the person may run, the profiles it may change, and
    # how Install Python packages may install (the first chosen)
    types = job_types(user)
    choices, chosen = job_profile(user)
    context.update(job_types=types, job_profiles=choices, job_profile=chosen,
                   job_profile_label=dict(choices).get(chosen, ""), no_profile=NO_PROFILE,
                   no_job_types=NO_JOB_TYPES, python_sources=list(python_sources()))
    context["page"] = "apps"
    return render(request, "launcher/apps.html", context)


# ---- what the pages fetch ----------------------------------------------------

@require_GET
def state(request):
    get_poller().touch()
    user = request.user
    jobs = list(visible_jobs(user))
    toasts, after = _toasts(request)
    data = {"toast_after": after, "toasts": toasts, "statusbar": statusbar(user),
            "logs": log_entries(user, jobs)}
    wanted = request.GET.get("tables", "")
    if wanted == "1":
        context = tables(request, jobs, _can_start(user))
        data["sessions_html"] = render_to_string("launcher/_sessions.html", context)
        data["jobs_html"] = render_to_string("launcher/_jobs.html", context)
        data["remote_servers"] = _remote_server_options(user)
    elif wanted == "admin" and user.is_superuser:
        data["admin_jobs_html"] = render_to_string(
            "launcher/_admin_jobs.html", {"job_rows": admin_job_rows(jobs, user)})
    return JsonResponse(data)


@login_not_required
@require_GET
def session_auth(request, ident):
    """Internal forward-auth check called by Caddy for /s/<ident>/ requests.

    Returns 200 with X-Rave-Upstream when `ident` is a running session visible
    to the caller and reachable on loopback; otherwise redirects browser
    navigations to login (when anonymous) or returns 401/404. Only accepts
    HTTPS-forwarded requests (Caddy).
    """
    if not request.is_secure():
        return HttpResponse(status=404)
    if not request.user.is_authenticated:
        if _is_navigation(request):
            forwarded = request.META.get("HTTP_X_FORWARDED_URI", "")
            prefix = f"/s/{ident}/"
            nxt = forwarded if forwarded.startswith(prefix) and not forwarded.startswith("//") else prefix
            return HttpResponseRedirect(f"{resolve_url(settings.LOGIN_URL)}?next={quote(nxt)}")
        return HttpResponse(status=401)
    session = visible_sessions(request.user).filter(pk=ident, status="running").first()
    if session is None:
        return HttpResponse(status=404)
    upstream = session_upstream(session)
    if not upstream:
        return HttpResponse(status=404)
    response = HttpResponse(status=200)
    response["X-Rave-Upstream"] = upstream
    return response


@require_GET
def log(request, kind, ident):
    """A piece of a log rave named: the `file` field (log, or a job's
    start_log) of a row the user may see, from byte `offset` on. Never a
    path from the request."""
    if kind == "job":
        row = visible_jobs(request.user).filter(pk=ident).first()
        files = ("log", "start_log")
    elif kind == "session":
        row = visible_sessions(request.user).filter(pk=ident).first()
        files = ("log",)
    else:
        row = None
    if row is None:
        return _error(f"No {kind} {ident}.", 404)
    name = request.GET.get("file", "log")
    if name not in files:
        return _error("The file must be log or start_log." if kind == "job"
                      else "A session has only its log.", 400)
    offset = request.GET.get("offset", "0")
    if not _WHOLE.fullmatch(offset):
        return _error(OFFSET_TEXT, 400)
    path = getattr(row, name) or ""
    if not path and kind == "session" and row.job:
        path = Job.objects.filter(pk=row.job).values_list("log", flat=True).first() or ""
    if not path:
        return JsonResponse({"text": "", "offset": 0, "reset": False, "path": ""})
    text, offset, reset = read_log(path, int(offset))
    return JsonResponse({"text": text, "offset": offset, "reset": reset, "path": path})


@require_GET
def remote_log(request, remote, kind, ident):
    """Pull the most recent 1000 lines of a remote session/job log on demand
    (called only while the Terminal drawer is open)."""
    if kind not in ("job", "session"):
        return _error(f"No {kind} {ident}.", 404)
    file_name = request.GET.get("file", "log").strip() or "log"
    if file_name not in ("log", "start_log"):
        return _error("The file must be log or start_log.", 400)
    raw_lines = request.GET.get("lines", "1000").strip()
    try:
        lines = max(1, min(int(raw_lines) if raw_lines else 1000, 1000))
    except ValueError:
        lines = 1000
    try:
        _, client = client_for_user_remote(request.user, remote)
        data = client.tail_log(kind, ident, file=file_name, lines=lines)
    except RemoteError as error:
        return _error(error.message, error.status or 502)
    label = data.get("label") or f"{ident} ({file_name})"
    return JsonResponse({
        "text": data.get("text", ""),
        "lines": data.get("lines", 0),
        "truncated": bool(data.get("truncated", False)),
        "reset": True,
        "path": f"[{remote}] {label}",
    })


# ---- actions -----------------------------------------------------------------

@require_POST
def start(request):
    """New session (`profile`, `host`, `port`) or a start again (`session`,
    `host`, `port`), locally or on a configured `remote` server."""
    user = request.user
    remote_name = request.POST.get("remote", "").strip()
    port = request.POST.get("port", "")
    if not _PORT.fullmatch(port) or (port and int(port) != 0
                                     and not 1024 <= int(port) <= 65535):
        return _error(PORT_TEXT, 400)
    session = request.POST.get("session", "")

    if remote_name:
        remote_profile = request.POST.get("profile", "").strip()
        remote_kwargs = {}
        if not session and "group" in request.POST:
            remote_kwargs["group"] = request.POST.get("group", "")
        try:
            _, client = client_for_user_remote(user, remote_name)
            res = client.start_session(
                profile="" if session else remote_profile,
                session=session,
                port=str(int(port)) if port else "",
                **remote_kwargs,
            )
        except RemoteError as error:
            return _error(error.message, error.status or 502)
        get_remote_cache().invalidate(user.username, remote_name)
        job_id = str(res.get("job") or "")
        text = (f"Starting session on {remote_name} ({job_id})..." if job_id
                else f"Starting session on {remote_name}...")
        return JsonResponse({"text": text, "job": job_id, "remote": remote_name}, status=202)

    profile = ""
    if not user.is_superuser:
        profile = allowed_profile(user)
        if profile is None:
            return _error(CANNOT_START, 403)
    https_active = bool(_https_base())
    if https_active:
        host = "127.0.0.1"
    elif user.is_superuser:
        host = request.POST.get("host", "")
        if host not in dict(start_hosts()):
            return _error(HOST_TEXT, 400)
    else:
        host = remote_host(request)
    session_obj = None
    chosen_group = None
    if session:
        session_obj = visible_sessions(user).filter(pk=session).first()
        if session_obj is None:
            return _error(f"No session {session}.", 404)
        # rave starts it with its own profile
        profile = ""
    else:
        if user.is_superuser:
            profile = request.POST.get("profile", "")
            if not Profile.objects.filter(path=profile).exists():
                return _error(PROFILE_TEXT, 400)
        raw_group = request.POST.get("group") if "group" in request.POST else None
        ok, chosen_group = resolve_session_group(user, raw_group)
        if not ok:
            return _error(
                f"Group '{(raw_group or '').strip()}' is not available for {user.username}.",
                403,
            )
    if port:
        port = str(int(port))
    elif session:
        # the dialog's empty port is a random one: without --port, rave
        # would start the session again on the port of its last start
        port = "0"
    session_owner = (
        session_obj.user.username
        if (session_obj is not None and not user.is_superuser
            and session_obj.user_id and session_obj.user_id != user.pk)
        else user.username
    )
    words = start_words(profile=profile, host=host, port=port, session=session,
                        owner=session_owner,
                        client=normal_address(request.META.get("REMOTE_ADDR", "")),
                        open_browser=_local(request) and not https_active)
    action = new_action(user, "start", session, words, group=chosen_group)
    get_runner().submit(action)
    return JsonResponse({"action": action.pk, "text": STARTING}, status=202)


def _stop_or_delete(request, kind: str) -> JsonResponse:
    """Stop or Delete of `job`, or of `session`, locally or on a `remote` server."""
    user = request.user
    remote_name = request.POST.get("remote", "").strip()
    job_id = request.POST.get("job", "")
    session_id = request.POST.get("session", "")
    if remote_name:
        if not session_id:
            return _error("Name a remote session.", 400)
        try:
            _, client = client_for_user_remote(user, remote_name)
            res = (client.stop_session(session_id) if kind == "stop"
                   else client.delete_session(session_id))
        except RemoteError as error:
            return _error(error.message, error.status or 502)
        get_remote_cache().invalidate(user.username, remote_name)
        default_text = (f"Stopped {session_id} on {remote_name}." if kind == "stop"
                        else f"Deleted {session_id} on {remote_name}.")
        return JsonResponse({"text": res.get("text") or default_text, "remote": remote_name})
    session = None
    if job_id:
        job = visible_jobs(user).filter(pk=job_id).first()
        if job is None:
            return _error(f"No job {job_id}.", 404)
        shown = job_id
    elif session_id:
        session = visible_sessions(user).filter(pk=session_id).first()
        if session is None:
            return _error(f"No session {session_id}.", 404)
        if not can_manage_session(user, session):
            return _error(SESSION_OWNER_ONLY, 403)
        job = visible_jobs(user).filter(pk=session.job).first() if session.job else None
        if job is None and not user.is_superuser:
            return _error(OWNER_ONLY, 403)
        shown = session_id
    else:
        return _error("Name a job or a session.", 400)
    if kind == "stop":
        words = (stop_words(job=job.job, by=user.username) if job is not None
                 else stop_words(session=session.id))
        text = f"Stopping {shown}..."
    else:
        words = delete_words(job=job.job) if job is not None else delete_words(session=session.id)
        text = f"Deleting {shown}..."
    action = new_action(user, kind, job.job if job is not None else session.id, words)
    get_runner().submit(action)
    return JsonResponse({"action": action.pk, "text": text}, status=202)


@require_POST
def stop(request):
    return _stop_or_delete(request, "stop")


def _plural(count: int, word: str) -> str:
    return f"{count} {word}" + ("" if count == 1 else "s")


def stop_targets(user, what: str) -> tuple[list, list]:
    """What Stop all stops of the rows `user` sees: (job ids, ids of the
    sessions that no job owns). `what` is sessions (RAVE Sessions: the
    session jobs that are queued, start or run, and the job of each session
    that runs or starts), jobs (Background Jobs: the other jobs that are
    queued, start or run) or all (the card Jobs of Settings: both). Only a
    superuser stops a session that no job owns."""
    jobs = list(visible_jobs(user))
    if what == "sessions":
        ids = [job.job for job in jobs
               if job.type == "rave_session" and job.status in JOB_STOPPABLE]
    elif what == "jobs":
        ids = [job.job for job in jobs
               if job.type != "rave_session" and job.status in JOB_STOPPABLE]
    else:
        ids = [job.job for job in jobs if job.status in JOB_STOPPABLE]
    orphans = []
    if what != "jobs":
        known = {job.job for job in jobs}
        for session in visible_sessions(user).filter(status__in=SESSION_BUSY):
            if not can_manage_session(user, session):
                continue
            if session.job and session.job in known:
                if session.job not in ids:
                    ids.append(session.job)
            elif user.is_superuser:
                orphans.append(session.id)
    return ids, orphans


def ended_targets(user) -> tuple[list, list]:
    """What Delete inactive (the card Jobs of Settings) deletes of the rows
    `user` sees: (ids of the jobs that ended, a session job too: not queued,
    starting, running or stopping, and not the job of a session that runs or
    starts; ids of the sessions that no job owns and that neither run nor
    start, a superuser's alone)."""
    jobs = list(visible_jobs(user))
    sessions = list(visible_sessions(user))
    busy = {session.job for session in sessions if session.job and session.status in SESSION_BUSY}
    ids = [job.job for job in jobs if job.status not in JOB_ACTIVE and job.job not in busy]
    known = {job.job for job in jobs}
    orphans = [session.id for session in sessions
               if user.is_superuser and session.status not in SESSION_BUSY
               and not (session.job and session.job in known)]
    return ids, orphans


def submit_all(user, kind: str, target: str, words: list, ids: list, orphans: list) -> int:
    """Stop all and Delete inactive: one Action `kind` ("stop" or "delete"),
    target `target`, of `words` and then the job ids `ids`, and one of each
    session id of `orphans` (`rave session stop|delete <id>`), given to the
    runner. Returns the pk of the first; `ids` or `orphans` is not empty."""
    actions = []
    if ids:
        actions.append(new_action(user, kind, target, [*words, *ids]))
    one = stop_words if kind == "stop" else delete_words
    actions += [new_action(user, kind, ident, one(session=ident)) for ident in orphans]
    for action in actions:
        get_runner().submit(action)
    return actions[0].pk


def jobs_and_sessions(ids: list, orphans: list) -> str:
    """"2 jobs and 1 session", "2 jobs" or "1 session": `ids` are jobs, and
    `orphans` sessions that no job owns."""
    parts = [_plural(len(ids), "job")] if ids else []
    if orphans:
        parts.append(_plural(len(orphans), "session"))
    return " and ".join(parts)


@require_POST
def stop_all(request):
    """Stop all of a card of Apps: `what` is sessions (RAVE Sessions) or jobs
    (Background Jobs), of those the person sees (stop_targets()). Every job is
    stopped by one `rave job stop --by=<user> <job>...`; a session that no job
    owns (the owner's only) by `rave session stop <id>`. A running install or
    update is not stopped: `rave job stop` says why (it needs --force). 202
    {action, text}; 200 {text} when nothing runs."""
    user = request.user
    what = request.POST.get("what", "")
    if what not in NOTHING_TO_STOP:
        return _error(STOP_WHAT, 400)
    ids, orphans = stop_targets(user, what)
    if not ids and not orphans:
        return JsonResponse({"text": NOTHING_TO_STOP[what]})
    pk = submit_all(user, "stop", f"all-{what}", ["job", "stop", f"--by={user.username}"],
                    ids, orphans)
    word = "session" if what == "sessions" else "job"
    text = f"Stopping {_plural(len(ids) + len(orphans), word)}..."
    return JsonResponse({"action": pk, "text": text}, status=202)


@require_POST
def delete(request):
    return _stop_or_delete(request, "delete")


# NOTE: OS-specific
@require_POST
def reveal(request):
    """Open folder: the session's folder in the system's file browser, for a
    superuser on this computer; not waited for (open_folder()). Where no
    file browser can open it (Linux without a desktop), the answer says
    where the folder is."""
    if not (request.user.is_superuser and _local(request)):
        return _error(ONLY_HERE, 403)
    ident = request.POST.get("session", "")
    session = visible_sessions(request.user).filter(pk=ident).first()
    if session is None:
        return _error(f"No session {ident}.", 404)
    if not session.path:
        return _error(f"The folder of {ident} is not known.", 404)
    if not os.path.isdir(session.path):
        return _error(f"The folder of {ident} is not there: {session.path}", 404)
    shown = open_folder(session.path)
    if shown:
        return JsonResponse({"text": NO_FILE_BROWSER.format(what=f"The folder of {ident}",
                                                            path=shown)})
    return JsonResponse({"text": f"Opened {session.path}."}, status=202)


@require_POST
def switch_user(request):
    """Switch user (the status bar's first entry): sign in as `username`
    with `password`; when that fails, the person stays who they are. On this
    Mac the owner needs no password: the session signs out, and this Mac's
    requests are the owner's. {text}; the page loads again."""
    current = request.user.get_username()
    username = request.POST.get("username", "").strip()
    if not username:
        return _error(NO_NAME, 400)
    if username == current:
        return JsonResponse({"text": f"You are {current} already."})
    if _local(request) and username == owner_username():
        auth_logout(request)
    else:
        person = authenticate(request, username=username,
                              password=request.POST.get("password", ""))
        if person is None:
            return _error(SWITCH_FAILED.format(name=current), 400)
        auth_login(request, person)
    text = f"Switched to {username}."
    messages.success(request, text)
    return JsonResponse({"text": text})


@require_POST
def restart(request):
    """Restart (the card Launcher settings of Admin Tools, the owner's): the
    launcher exits with status 75, and start_launcher2() runs it again."""
    if not request.user.is_superuser:
        return _error("Only the owner restarts the launcher.", 403)
    lifecycle.request_exit(75)
    return JsonResponse({"text": RESTARTING}, status=202)
