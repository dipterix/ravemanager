"""Host REST API (`/api/v1/...`) authenticated by per-user Bearer tokens.

Every endpoint here is `@login_not_required` + `@csrf_exempt` and accepts
ONLY `Authorization: Bearer rave_token_...` (never browser cookies and never
LocalOwnerMiddleware). Each request runs strictly as `token.user`, enforcing
the same visibility and profile rules as the web UI.
"""
import ipaddress
import json
import re
import time
from datetime import timedelta
from functools import wraps
from urllib.parse import urlsplit

from django.conf import settings
from django.contrib.auth.decorators import login_not_required
from django.http import JsonResponse
from django.utils import timezone
from django.views.decorators.csrf import csrf_exempt
from django.views.decorators.http import require_GET, require_POST

from . import limits
from .actions import delete_words, start_words, stop_words
from .auth import (
    can_manage_session,
    default_group_for,
    default_profile_for,
    public_profiles,
    resolve_allowed_profile,
    resolve_session_group,
    session_owner_label,
    start_groups_for,
    visible_jobs,
    visible_sessions,
)
from .dcf import LauncherSettings
from .logs import tail_log
from .models import JOB_ACTIVE, JOB_STOPPABLE, SESSION_BUSY, ApiToken, Job, PendingSessionGroup, Profile
from .net import local_addresses, normal_address
from .poller import get_poller
from .rave import RaveError, rave_command
from .tokens import TOKEN_PREFIX, hash_api_token
from .views import (
    CANNOT_START,
    OWNER_ONLY,
    PORT_TEXT,
    SESSION_OWNER_ONLY,
    _https_base,
    profile_cell,
    request_host,
    session_https_url,
)

_PORT = re.compile(r"[0-9]{0,5}")
_JOB_ID = re.compile(r"^[A-Za-z0-9_.-]{1,64}$")
_LAST_USED_INTERVAL = timedelta(seconds=60)
_MAX_WAIT_SECONDS = 60.0
_WAIT_STEP_SECONDS = 0.5


def _error(text: str, status: int = 400) -> JsonResponse:
    return JsonResponse({"error": text}, status=status)


def _body(request) -> dict:
    """Parse JSON body when sent as application/json, else request.POST."""
    content_type = (request.content_type or "").split(";", 1)[0].strip().lower()
    if content_type == "application/json":
        if not request.body:
            return {}
        try:
            data = json.loads(request.body.decode("utf-8"))
        except (UnicodeDecodeError, ValueError):
            raise ValueError("Request body is not valid JSON.")
        if not isinstance(data, dict):
            raise ValueError("Request body must be a JSON object.")
        return data
    return {key: request.POST.get(key, "") for key in request.POST}


def _bearer_token(request) -> str:
    header = request.META.get("HTTP_AUTHORIZATION", "").strip()
    if not header:
        return ""
    scheme, _, token = header.partition(" ")
    if scheme.lower() != "bearer":
        return ""
    return token.strip()


def api_token_required(scope: str = "remote"):
    """Authenticate `request` exclusively via `Authorization: Bearer <token>`."""
    def decorator(view):
        @login_not_required
        @csrf_exempt
        @wraps(view)
        def wrapped(request, *args, **kwargs):
            raw = _bearer_token(request)
            if not raw or not raw.startswith(TOKEN_PREFIX):
                response = _error("Missing or invalid Bearer token.", 401)
                response["WWW-Authenticate"] = 'Bearer realm="rave-launcher"'
                return response
            digest = hash_api_token(raw)
            token = (ApiToken.objects.select_related("user")
                     .filter(token_hash=digest, revoked=False).first())
            if token is None:
                response = _error("Invalid or revoked token.", 401)
                response["WWW-Authenticate"] = 'Bearer realm="rave-launcher"'
                return response
            user = token.user
            if not user.is_active:
                return _error("This account is not active.", 403)
            if scope and not token.has_scope(scope):
                return _error(f"Token does not allow scope '{scope}'.", 403)
            expected = request.META.get("HTTP_X_RAVE_USER", "").strip()
            if expected and expected != user.username:
                return _error(
                    f"Token belongs to '{user.username}', not '{expected}'.", 403
                )
            now = timezone.now()
            if token.last_used is None or now - token.last_used >= _LAST_USED_INTERVAL:
                ApiToken.objects.filter(pk=token.pk).update(last_used=now)
                token.last_used = now
            request.user = user
            request.api_token = token
            return view(request, *args, **kwargs)
        return wrapped
    return decorator


def _session_public_url(session, request, https_base: str) -> str:
    """Browser-openable URL for a running session (HTTPS when active, else
    http://<request_host>:<port>/)."""
    if session.status != "running":
        return ""
    https_url = session_https_url(session, https_base)
    if https_url:
        return https_url
    port = session.port
    if not port and session.url:
        try:
            port = urlsplit(session.url).port
        except ValueError:
            port = None
    if not port:
        return ""
    return f"http://{request_host(request)}:{port}/"


def _job_public_url(job_dict: dict, request, https_base: str) -> str:
    """Rewrite a job JSON dict's URL for a remote browser."""
    if job_dict.get("status") != "running":
        return ""
    session_id = str(job_dict.get("session_id") or "")
    port = job_dict.get("port")
    url = str(job_dict.get("url") or "")
    if not port and url:
        try:
            port = urlsplit(url).port
        except ValueError:
            port = None
    if https_base and session_id and port:
        return f"{https_base}/s/{session_id}/"
    if port:
        return f"http://{request_host(request)}:{port}/"
    return url


def _serialize_session(session, jobs_by_id, profiles_by_path, request, https_base: str) -> dict:
    job = jobs_by_id.get(session.job) if session.job else None
    profile_info = profile_cell(session.profile, profiles_by_path)
    is_owner = can_manage_session(request.user, session)
    can_stop = bool(is_owner and (job is not None or request.user.is_superuser))
    return {
        "id": session.id,
        "job": job.job if job is not None else "",
        "job_label": session.job,
        "owner": session_owner_label(session),
        "group": session.group.name if session.group_id and session.group else "",
        "status": session.status,
        "running": session.status == "running",
        "starting": session.status == "starting",
        "busy": session.status in SESSION_BUSY,
        "profile": profile_info["text"],
        "url": _session_public_url(session, request, https_base),
        "created": session.created,
        "can_stop": can_stop,
        "can_delete": can_stop,
        "stop_reason": "" if can_stop else (OWNER_ONLY if is_owner else SESSION_OWNER_ONLY),
    }


def _serialize_job(job, request, https_base: str) -> dict:
    raw = {
        "job": job.job,
        "type": job.type,
        "title": job.title,
        "status": job.status,
        "owner": job.owner,
        "session_id": job.session_id,
        "port": job.port,
        "url": job.url,
        "created": job.created,
        "started": job.started,
        "finished": job.finished,
        "error": job.error,
        "message": job.message,
        "can_stop": job.status in JOB_STOPPABLE,
        "active": job.status in JOB_ACTIVE,
    }
    raw["url"] = _job_public_url(raw, request, https_base)
    return raw


def _serialize_rave_job(data: dict, request, https_base: str) -> dict:
    status = str(data.get("status") or "")
    out = {
        "job": str(data.get("job") or ""),
        "type": str(data.get("type") or ""),
        "title": str(data.get("title") or ""),
        "status": status,
        "owner": str(data.get("owner") or ""),
        "session_id": str(data.get("session_id") or ""),
        "url": _job_public_url(data, request, https_base),
        "created": str(data.get("created") or ""),
        "started": str(data.get("started") or ""),
        "finished": str(data.get("finished") or ""),
        "error": str(data.get("error") or ""),
        "message": str(data.get("message") or ""),
        "can_stop": status in JOB_STOPPABLE,
        "active": status in JOB_ACTIVE,
    }
    return out


# ---- Views -----------------------------------------------------------------

@require_GET
@api_token_required("remote")
def whoami(request):
    user = request.user
    https_base = _https_base()
    profiles = public_profiles(user)
    def_group = default_group_for(user)
    return JsonResponse({
        "user": user.username,
        "is_superuser": bool(user.is_superuser),
        "scopes": (request.api_token.scopes or "").split(),
        "host_name": LauncherSettings(settings.DATA_DIR).load().name,
        "https_active": bool(https_base),
        "https_url": f"{https_base}/" if https_base else "",
        "can_start": bool(default_profile_for(user) is not None),
        "profiles": profiles,
        "groups": [g.name for g in start_groups_for(user)],
        "default_group": def_group.name if def_group is not None else "",
    })


@require_GET
@api_token_required("remote")
def profiles_list(request):
    """List available profiles for this user (safe names/labels only; no paths)."""
    return JsonResponse({"profiles": public_profiles(request.user)})


@require_GET
@api_token_required("remote")
def status(request):
    user = request.user
    https_base = _https_base()
    jobs = list(visible_jobs(user))
    jobs_by_id = {job.job: job for job in jobs}
    profiles_by_path = {row.path: row for row in Profile.objects.all()}
    sessions = list(visible_sessions(user))
    def_group = default_group_for(user)
    return JsonResponse({
        "host_name": LauncherSettings(settings.DATA_DIR).load().name,
        "https_active": bool(https_base),
        "user": user.username,
        "can_start": bool(default_profile_for(user) is not None),
        "profiles": public_profiles(user),
        "groups": [g.name for g in start_groups_for(user)],
        "default_group": def_group.name if def_group is not None else "",
        "sessions": [
            _serialize_session(s, jobs_by_id, profiles_by_path, request, https_base)
            for s in sessions
        ],
        "jobs": [_serialize_job(j, request, https_base) for j in jobs],
    })


def _non_loopback_local_ip(candidate: str) -> str:
    """Return normalized IP if `candidate` is a non-loopback address of this
    Mac, else ""."""
    host = (candidate or "").strip()
    if host.startswith("[") and host.endswith("]"):
        host = host[1:-1]
    address = normal_address(host)
    if not address or address not in local_addresses():
        return ""
    try:
        ip = ipaddress.ip_address(address)
    except ValueError:
        return ""
    return "" if (ip.is_loopback or ip.is_unspecified) else address


def _api_session_host(request, https_base: str) -> str:
    """Host address a remotely launched RAVE session listens on.

    When HTTPS (Caddy) is active, keep loopback 127.0.0.1 so Caddy proxies
    `/s/<id>/` over HTTPS without hitting macOS Local Network Privacy drops.
    For HTTP-only requests, prefer the non-loopback local IP address Django
    was accessed at (never pinning a remote launch to 127.0.0.1), falling back
    to 0.0.0.0 when reached by hostname or loopback.
    """
    if https_base:
        return "127.0.0.1"
    for candidate in (request_host(request), request.META.get("SERVER_NAME", "")):
        found = _non_loopback_local_ip(candidate)
        if found:
            return found
    return "0.0.0.0"


@require_POST
@api_token_required("remote")
def session_start(request):
    """Non-blocking session start via `rave job start --type=rave_session --json`.

    Returns 202 with `{job, status, session_id, url}` immediately so the client
    can poll `/api/v1/jobs/<job_id>/` (with optional `?timeout=...`). The
    session limit applies (limits.start_session_json()): 409 `{error}` when it
    refuses the start; its stops of older sessions run after the answer.
    """
    user = request.user
    try:
        data = _body(request)
    except ValueError as error:
        return _error(str(error), 400)

    session_id = str(data.get("session") or "").strip()
    profile_wanted = str(data.get("profile") or "").strip()
    port = str(data.get("port") or "").strip()

    if port and (not _PORT.fullmatch(port) or (int(port) != 0 and not 1024 <= int(port) <= 65535)):
        return _error(PORT_TEXT, 400)

    if not user.is_superuser and default_profile_for(user) is None:
        return _error(CANNOT_START, 403)

    session_obj = None
    chosen_group = None
    if session_id:
        session_obj = visible_sessions(user).filter(pk=session_id).first()
        if session_obj is None:
            return _error(f"No session {session_id}.", 404)
        profile_path = ""
    else:
        if default_profile_for(user) is None:
            return _error(CANNOT_START, 403)
        profile_path = resolve_allowed_profile(user, profile_wanted)
        if profile_path is None:
            if profile_wanted:
                return _error(f"Profile '{profile_wanted}' is not available for {user.username}.", 403)
            return _error(CANNOT_START, 403)
        raw_group = data.get("group") if "group" in data else None
        if raw_group is not None:
            raw_group = str(raw_group)
        ok, chosen_group = resolve_session_group(user, raw_group)
        if not ok:
            return _error(
                f"Group '{(raw_group or '').strip()}' is not available for {user.username}.",
                403,
            )

    https_base = _https_base()
    host = _api_session_host(request, https_base)
    if port:
        port = str(int(port))
    elif session_id:
        port = "0"

    session_owner = (
        session_obj.user.username
        if (session_obj is not None and not user.is_superuser
            and session_obj.user_id and session_obj.user_id != user.pk)
        else user.username
    )
    words = start_words(
        profile=profile_path,
        host=host,
        port=port,
        session=session_id,
        owner=session_owner,
        client=normal_address(request.META.get("REMOTE_ADDR", "")),
        open_browser=False,
    )
    try:
        payload = limits.start_session_json(rave_command(), words)
    except limits.LimitReached as error:
        # no `choices`: they would open the Comments profile dialog
        return _error(str(error), 409)
    except RaveError as error:
        return _error(error.message, 502)
    if not isinstance(payload, dict) or not payload.get("job"):
        return _error("rave job start did not return a job record.", 502)

    if not session_id and chosen_group is not None:
        PendingSessionGroup.assign(
            str(payload.get("job") or ""),
            chosen_group.pk,
            str(payload.get("session_id") or ""),
        )

    get_poller().wake()
    result = _serialize_rave_job(payload, request, https_base)
    return JsonResponse(result, status=202)


@require_POST
@api_token_required("remote")
def session_stop(request, ident):
    user = request.user
    session = visible_sessions(user).filter(pk=ident).first()
    if session is None:
        return _error(f"No session {ident}.", 404)
    if not can_manage_session(user, session):
        return _error(SESSION_OWNER_ONLY, 403)
    job = visible_jobs(user).filter(pk=session.job).first() if session.job else None
    if job is None and not user.is_superuser:
        return _error(OWNER_ONLY, 403)
    words = (stop_words(job=job.job, by=user.username) if job is not None
             else stop_words(session=session.id))
    try:
        text = rave_command().run(words).strip()
    except RaveError as error:
        return _error(error.message, 502)
    get_poller().wake()
    return JsonResponse({
        "session": session.id,
        "job": job.job if job is not None else "",
        "status": "stopped",
        "text": text or f"Stopped {session.id}.",
    })


@require_POST
@api_token_required("remote")
def session_delete(request, ident):
    user = request.user
    session = visible_sessions(user).filter(pk=ident).first()
    if session is None:
        return _error(f"No session {ident}.", 404)
    if not can_manage_session(user, session):
        return _error(SESSION_OWNER_ONLY, 403)
    if session.status in SESSION_BUSY:
        return _error(f"Session {ident} is still running; stop it first.", 409)
    job = visible_jobs(user).filter(pk=session.job).first() if session.job else None
    if job is None and not user.is_superuser:
        return _error(OWNER_ONLY, 403)
    words = delete_words(job=job.job) if job is not None else delete_words(session=session.id)
    try:
        text = rave_command().run(words).strip()
    except RaveError as error:
        return _error(error.message, 502)
    get_poller().wake()
    return JsonResponse({
        "session": session.id,
        "deleted": True,
        "text": text or f"Deleted {session.id}.",
    })


def _is_settled_job(job_data: dict) -> bool:
    status = str(job_data.get("status") or "")
    if status in ("done", "failed", "stopped"):
        return True
    if job_data.get("type") == "rave_session" and status == "running":
        return True
    return False


def _is_visible_session_job(user, ident: str, session_id: str = "") -> bool:
    if session_id and visible_sessions(user).filter(pk=session_id).exists():
        return True
    if ident and visible_sessions(user).filter(job=ident).exists():
        return True
    return False


def _read_job_live(user, ident: str) -> dict | None:
    """Read a job visible to `user` from SQLite or directly from `rave job show`.

    Also allows read-only polling of `rave_session` jobs belonging to a group
    member's visible session (so launching a shared session can wait on its job).
    """
    row = visible_jobs(user).filter(pk=ident).first()
    if row is None and getattr(user, "is_authenticated", False) and not user.is_superuser:
        candidate = Job.objects.filter(pk=ident, type="rave_session").first()
        if candidate is not None and _is_visible_session_job(user, ident, candidate.session_id):
            row = candidate
    try:
        live = rave_command().json(["job", "show", ident, "--json"])
    except RaveError:
        live = None
    if isinstance(live, dict) and live.get("job"):
        owner = str(live.get("owner") or "")
        is_session = str(live.get("type") or "") == "rave_session"
        live_sid = str(live.get("session_id") or "")
        if (user.is_superuser or owner == user.username or row is not None
                or (is_session and _is_visible_session_job(user, ident, live_sid))):
            return live
        return None
    if row is not None:
        return {
            "job": row.job,
            "type": row.type,
            "title": row.title,
            "status": row.status,
            "owner": row.owner,
            "session_id": row.session_id,
            "port": row.port,
            "url": row.url,
            "created": row.created,
            "started": row.started,
            "finished": row.finished,
            "error": row.error,
            "message": row.message,
        }
    return None


@require_GET
@api_token_required("remote")
def jobs_list(request):
    https_base = _https_base()
    jobs = list(visible_jobs(request.user))
    return JsonResponse({"jobs": [_serialize_job(j, request, https_base) for j in jobs]})


@require_GET
@api_token_required("remote")
def job_show(request, ident):
    """Query a job's status; optional `?timeout=<seconds>` waits (up to 60 s)
    until the job reaches running (for rave_session) or done/failed/stopped."""
    if not _JOB_ID.fullmatch(ident):
        return _error(f"Invalid job id '{ident}'.", 400)
    raw_timeout = request.GET.get("timeout", "0").strip()
    try:
        timeout = float(raw_timeout) if raw_timeout else 0.0
    except ValueError:
        return _error("timeout must be a non-negative number of seconds.", 400)
    if timeout < 0:
        return _error("timeout must be a non-negative number of seconds.", 400)
    timeout = min(timeout, _MAX_WAIT_SECONDS)

    https_base = _https_base()
    deadline = time.monotonic() + timeout
    while True:
        data = _read_job_live(request.user, ident)
        if data is None:
            return _error(f"No job {ident}.", 404)
        if timeout <= 0 or _is_settled_job(data) or time.monotonic() >= deadline:
            result = _serialize_rave_job(data, request, https_base)
            result["timed_out"] = bool(timeout > 0 and not _is_settled_job(data))
            return JsonResponse(result)
        time.sleep(min(_WAIT_STEP_SECONDS, max(0.05, deadline - time.monotonic())))


@require_POST
@api_token_required("remote")
def job_stop(request, ident):
    job = visible_jobs(request.user).filter(pk=ident).first()
    if job is None:
        return _error(f"No job {ident}.", 404)
    try:
        text = rave_command().run(stop_words(job=job.job, by=request.user.username)).strip()
    except RaveError as error:
        return _error(error.message, 502)
    get_poller().wake()
    return JsonResponse({"job": job.job, "status": "stopped", "text": text or f"Stopped {job.job}."})


@require_POST
@api_token_required("remote")
def job_delete(request, ident):
    job = visible_jobs(request.user).filter(pk=ident).first()
    if job is None:
        return _error(f"No job {ident}.", 404)
    if job.status in JOB_ACTIVE:
        return _error(f"Job {ident} is still active; stop it first.", 409)
    try:
        text = rave_command().run(delete_words(job=job.job)).strip()
    except RaveError as error:
        return _error(error.message, 502)
    get_poller().wake()
    return JsonResponse({"job": job.job, "deleted": True, "text": text or f"Deleted {job.job}."})


@require_GET
@api_token_required("remote")
def log_tail(request, kind, ident):
    """Return the most recent N lines (default/cap 1000) of a visible job or
    session log without exposing host filesystem paths to remote clients."""
    if kind == "job":
        row = visible_jobs(request.user).filter(pk=ident).first()
        files = ("log", "start_log")
    elif kind == "session":
        row = visible_sessions(request.user).filter(pk=ident).first()
        files = ("log",)
    else:
        row = None
        files = ()
    if row is None:
        return _error(f"No {kind} {ident}.", 404)
    name = request.GET.get("file", "log").strip() or "log"
    if name not in files:
        return _error(
            "The file must be log or start_log." if kind == "job" else "A session has only its log.",
            400,
        )
    raw_lines = request.GET.get("lines", "1000").strip()
    try:
        max_lines = int(raw_lines) if raw_lines else 1000
    except ValueError:
        return _error("lines must be a positive integer.", 400)
    max_lines = max(1, min(max_lines, 1000))
    path = getattr(row, name, "") or ""
    if not path and kind == "session" and getattr(row, "job", ""):
        path = Job.objects.filter(pk=row.job).values_list("log", flat=True).first() or ""
    if not path:
        return JsonResponse({"text": "", "lines": 0, "truncated": False, "label": f"{ident} ({name})"})
    text, count, truncated = tail_log(path, max_lines=max_lines)
    return JsonResponse({
        "text": text,
        "lines": count,
        "truncated": truncated,
        "label": f"{ident} ({name})",
    })
