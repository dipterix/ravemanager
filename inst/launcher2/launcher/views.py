"""The pages, and the JSON the pages fetch.

Apps lists the RAVE sessions and the other jobs a person may see (every row
for a superuser, their own for others). Start, Stop and Delete become Action
rows that the runner's worker threads give to `rave` (launcher/actions.py),
so those requests answer 202 at once; only ids of rows a person may see
reach `rave`. /state/ is what the pages fetch every 3 s: it keeps the poller
fast. Whether a request comes from this Mac is request.launcher_local, which
LocalOwnerMiddleware sets from REMOTE_ADDR alone; the Host header only builds
links (and the URLs in a remote person's toasts) and picks where a remote
person's session listens.
"""
import os
import re
import subprocess
from urllib.parse import urlsplit

from django.conf import settings
from django.contrib import messages
from django.core.exceptions import PermissionDenied
from django.db.models import Max
from django.http import JsonResponse
from django.http.request import split_domain_port
from django.shortcuts import redirect, render
from django.template.loader import render_to_string
from django.views.decorators.http import require_GET, require_http_methods, require_POST

from . import lifecycle
from .actions import delete_words, get_runner, new_action, start_words, stop_words
from .auth import allowed_profile, visible_jobs, visible_sessions
from .context import statusbar
from .dcf import LauncherSettings
from .forms import SAVED, SettingsForm
from .logs import read_log
from .models import OtherLauncher, Profile, Toast, UserSettings
from .net import ipv4_addresses, local_addresses, normal_address
from .poller import get_poller

PORT_TEXT = "The port must be a number from 1024 to 65535, or empty (or 0) for a random free one."
HOST_TEXT = "Choose a host from the list."
PROFILE_TEXT = "Choose a profile from the list."
CANNOT_START = ("Your account cannot start RAVE sessions: ask the owner to add you to an "
                "enabled group.")
OWNER_ONLY = "Only the owner can stop or delete a session that no job owns."
ONLY_HERE = "Open folder works only on this Mac."
OFFSET_TEXT = "The offset must be a whole number of bytes."
STARTING = "Starting a RAVE session..."
RESTARTING = "The launcher restarts; this page reconnects in a few seconds."
NOT_RECORDED = "Not recorded: made in Terminal, or by an older launcher"

# an empty port (or 0) is a random free one
_PORT = re.compile(r"[0-9]{0,5}")
# a byte offset or a toast id; 18 digits at most, so int() never refuses it
_WHOLE = re.compile(r"[0-9]{1,18}")

# a session that runs or starts is stopped, not started or deleted
SESSION_BUSY = ("running", "starting")
# a job in these is stopped before it can be deleted; Stop applies to the first three
JOB_ACTIVE = ("queued", "starting", "running", "stopping")
JOB_STOPPABLE = ("queued", "starting", "running")


# ---- helpers ---------------------------------------------------------------

def start_hosts() -> list[tuple[str, str]]:
    """The hosts the owner's start dialog offers, (value, label)."""
    hosts = [("127.0.0.1", "localhost (this Mac only)"),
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


def open_url(session, request) -> str:
    """Where a person opens `session`: on this Mac its url, else
    http://127.0.0.1:<port>/; elsewhere http://<request_host>:<port>/. ""
    when its port is not known."""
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


def remote_text(text: str, request) -> str:
    """`text` (a toast's) as the person of `request` reads it. Not on this
    Mac, each URL of this Mac's loopback uses the address they reached the
    launcher at (request_host(), as open_url() does), with its own port; on
    this Mac, `text` as it is."""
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

def _session_row(session, jobs, profiles, request) -> dict:
    job = jobs.get(session.job) if session.job else None
    status = session.status
    running = status == "running"
    return {
        "id": session.id,
        "job_label": session.job,
        "job": job.job if job is not None else "",
        "status": status,
        "badge": badge(status),
        "running": running,
        "starting": status == "starting",
        "busy": status in SESSION_BUSY,
        "address": session_address(session.host, session.port),
        "url": open_url(session, request) if running else "",
        "profile": profile_cell(session.profile, profiles),
        "host": session.host,
        "port": "" if session.port is None else str(session.port),
        # a session that no job owns: `rave session stop|delete`, owner only
        "can_stop": job is not None or request.user.is_superuser,
        "folder": bool(session.path),
    }


def _job_row(job) -> dict:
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
    return {
        "session_rows": [_session_row(session, by_id, profiles, request)
                         for session in sessions],
        "job_rows": [_job_row(job) for job in jobs
                     if job.type != "rave_session"
                     or (job.job not in shown and job.status not in JOB_ACTIVE)],
        "can_start": can_start,
        "cannot_start": CANNOT_START,
        # Open folder: a superuser on this Mac
        "owner_here": bool(request.user.is_superuser and _local(request)),
    }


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
    return entries


def _toasts(request) -> tuple[list[dict], int]:
    """(toasts, toast_after) of /state/: with `after` (an id), the toasts the
    user may see after it, their text as remote_text() gives it; without
    one, none and the newest id."""
    user = request.user
    rows = Toast.objects.all() if user.is_superuser else Toast.objects.filter(user=user)
    newest = rows.aggregate(newest=Max("id"))["newest"] or 0
    text = request.GET.get("after", "")
    # an id newer than every toast (a new database) is no `after` either
    if not _WHOLE.fullmatch(text) or int(text) > newest:
        return [], newest
    after = int(text)
    found = [{"id": toast.pk, "level": toast.level, "text": remote_text(toast.text, request)}
             for toast in rows.filter(pk__gt=after).order_by("pk")]
    return found, (found[-1]["id"] if found else after)


# ---- pages -----------------------------------------------------------------

@require_GET
def apps(request):
    user = request.user
    jobs = list(visible_jobs(user))
    context = tables(request, jobs, _can_start(user))
    if user.is_superuser:
        own = UserSettings.objects.filter(user=user).first()
        context.update(profiles=list(Profile.objects.all()), hosts=start_hosts(),
                       default_profile=own.default_profile if own is not None else "")
    else:
        allowed = allowed_profile(user)
        profiles = {row.path: row for row in Profile.objects.all()}
        context.update(allowed_label=profile_cell(allowed, profiles)["text"] if allowed else "",
                       remote_host=remote_host(request))
    context["page"] = "apps"
    return render(request, "launcher/apps.html", context)


@require_GET
def launchers(request):
    return render(request, "launcher/launchers.html",
                  {"page": "launchers", "launchers": list(OtherLauncher.objects.all())})


@require_http_methods(["GET", "POST"])
def settings_page(request):
    if not request.user.is_superuser:
        raise PermissionDenied("Only the owner changes the launcher's settings.")
    if request.method == "POST":
        form = SettingsForm(request.POST, user=request.user)
        if form.is_valid():
            try:
                form.save()
            except (ValueError, OSError) as error:
                for line in str(error).splitlines() or [type(error).__name__]:
                    form.add_error(None, line)
            else:
                messages.success(request, SAVED)
                return redirect("launcher:settings")
    else:
        form = SettingsForm(user=request.user)
    return render(request, "launcher/settings.html", {
        "page": "settings", "form": form,
        "settings_path": LauncherSettings(settings.DATA_DIR).path,
    })


# ---- what the pages fetch ----------------------------------------------------

@require_GET
def state(request):
    get_poller().touch()
    user = request.user
    jobs = list(visible_jobs(user))
    toasts, after = _toasts(request)
    data = {"toast_after": after, "toasts": toasts, "statusbar": statusbar(user),
            "logs": log_entries(user, jobs)}
    if request.GET.get("tables") == "1":
        context = tables(request, jobs, _can_start(user))
        data["sessions_html"] = render_to_string("launcher/_sessions.html", context)
        data["jobs_html"] = render_to_string("launcher/_jobs.html", context)
    return JsonResponse(data)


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
    path = getattr(row, name)
    if not path:
        return JsonResponse({"text": "", "offset": 0, "reset": False, "path": ""})
    text, offset, reset = read_log(path, int(offset))
    return JsonResponse({"text": text, "offset": offset, "reset": reset, "path": path})


# ---- actions -----------------------------------------------------------------

@require_POST
def start(request):
    """New session (`profile`, `host`, `port`) or a start again (`session`,
    `host`, `port`). A superuser chooses the profile and the host; others
    start with allowed_profile() at remote_host()."""
    user = request.user
    profile = ""
    if not user.is_superuser:
        profile = allowed_profile(user)
        if profile is None:
            return _error(CANNOT_START, 403)
    port = request.POST.get("port", "")
    if not _PORT.fullmatch(port) or (port and int(port) != 0
                                     and not 1024 <= int(port) <= 65535):
        return _error(PORT_TEXT, 400)
    if user.is_superuser:
        host = request.POST.get("host", "")
        if host not in dict(start_hosts()):
            return _error(HOST_TEXT, 400)
    else:
        host = remote_host(request)
    session = request.POST.get("session", "")
    if session:
        if not visible_sessions(user).filter(pk=session).exists():
            return _error(f"No session {session}.", 404)
        # rave starts it with its own profile
        profile = ""
    elif user.is_superuser:
        profile = request.POST.get("profile", "")
        if not Profile.objects.filter(path=profile).exists():
            return _error(PROFILE_TEXT, 400)
    if port:
        port = str(int(port))
    elif session:
        # the dialog's empty port is a random one: without --port, rave
        # would start the session again on the port of its last start
        port = "0"
    words = start_words(profile=profile, host=host, port=port, session=session,
                        owner=user.username,
                        client=normal_address(request.META.get("REMOTE_ADDR", "")),
                        open_browser=_local(request))
    action = new_action(user, "start", session, words)
    get_runner().submit(action)
    return JsonResponse({"action": action.pk, "text": STARTING}, status=202)


def _stop_or_delete(request, kind: str) -> JsonResponse:
    """Stop or Delete of `job`, or of `session`: a session with a job is
    its job's; one that no job owns is the owner's only."""
    user = request.user
    job_id = request.POST.get("job", "")
    session_id = request.POST.get("session", "")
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


@require_POST
def delete(request):
    return _stop_or_delete(request, "delete")


@require_POST
def reveal(request):
    """Open folder: the session's folder in Finder, for a superuser on this
    Mac. `open` runs on its own; it is not waited for."""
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
    subprocess.Popen(["/usr/bin/open", session.path], stdin=subprocess.DEVNULL,
                     stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    return JsonResponse({"text": f"Opened {session.path}."}, status=202)


@require_POST
def restart(request):
    """Restart: the launcher exits with status 75, and start_launcher2()
    runs it again."""
    if not request.user.is_superuser:
        return _error("Only the owner can restart the launcher.", 403)
    lifecycle.request_exit(75)
    return JsonResponse({"text": RESTARTING}, status=202)
