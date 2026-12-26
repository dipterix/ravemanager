"""Values every page's template gets, and the status bar's values (the same
for a page's first render and for /state/). The status bar starts with the
person signed in (Switch user); /state/ never draws that entry again."""
import functools
import math
import time

from django.conf import settings
from django.contrib.messages import get_messages
from django.utils.functional import SimpleLazyObject

from .auth import visible_jobs, visible_sessions
from .dcf import LauncherSettings
from .models import JOB_ACTIVE, Fact
from .frontend import get_frontend
from .poller import get_poller
from .system import owner_username

# a `rave status` that has run longer than this is named in the status bar
HUNG_SECONDS = 30
# between the errors of the status bar's one line
ERROR_SEPARATOR = " | "


def age_color(days) -> str:
    """The age dot of a build `days` old: "green" under 91 days, "yellow"
    from 91, "red" from 182; "" when `days` is not a number."""
    if isinstance(days, bool) or not isinstance(days, (int, float)) or not math.isfinite(days):
        return ""
    if days >= 182:
        return "red"
    if days >= 91:
        return "yellow"
    return "green"


def _text(value) -> str:
    return value if isinstance(value, str) else ""


def statusbar(user) -> dict:
    """The status bar of `user`.

    items: "RAVE <build>", "R <version>" and the Python version, from Fact
    `info` (each left out when its fact is missing); age: age_color() of
    age_days; sessions_running: the user's visible sessions that run;
    jobs_active: their visible background jobs (of other types than
    rave_session) that have not ended (JOB_ACTIVE: queued, starting,
    running, stopping); error: "rave status has run for <n> s" when the poll
    that runs started more than HUNG_SECONDS ago, else the poller's last
    error, then the error of the last refresh (`rave profile list`, `rave
    info`) and of the last sweep (`rave job sweep`), each until its next
    call works; then the HTTPS errors: the poller's HTTPS chore's, and why
    Caddy failed to start or stopped; joined by ERROR_SEPARATOR ("" when
    none).
    """
    info = Fact.read("info")
    items = []
    build = _text(info.get("build"))
    if build:
        items.append(f"RAVE {build}")
    r_version = _text(info.get("r_version"))
    if r_version:
        items.append(f"R {r_version}")
    python = _text(info.get("python"))
    if python:
        items.append(python)
    if user is not None:
        sessions_running = visible_sessions(user).filter(status="running").count()
        jobs_active = (visible_jobs(user).exclude(type="rave_session")
                       .filter(status__in=JOB_ACTIVE).count())
    else:
        sessions_running = jobs_active = 0
    state = get_poller().state()
    error = state.get("error") or ""
    since = state.get("running_since")
    if since is not None and time.time() - since > HUNG_SECONDS:
        error = f"rave status has run for {int(time.time() - since)} s"
    errors = [error, state.get("refresh_error") or "", state.get("sweep_error") or "",
              state.get("https_error") or "", get_frontend().state()["error"]]
    return {
        "items": items,
        "age": age_color(info.get("age_days")),
        "sessions_running": sessions_running,
        "jobs_active": jobs_active,
        "error": ERROR_SEPARATOR.join(text for text in errors if text),
    }


def user_entry(user) -> dict:
    """The status bar's first entry, Switch user: the name of the person
    signed in; for the owner (the macOS account that runs the launcher), its
    role, "admin" or "standard", as Fact `info` says the account is; and the
    owner's name (the Switch user dialog says that on this Mac the owner
    needs no password)."""
    name = user.get_username() if getattr(user, "is_authenticated", False) else ""
    role = ""
    if name and name == owner_username():
        admin = Fact.read("info").get("admin")
        role = "admin" if admin is True else "standard" if admin is False else ""
    return {"name": name, "role": role, "owner": owner_username()}


# Django's message levels as the toasts' levels
TOAST_LEVELS = {"debug": "info", "info": "info", "success": "success", "warning": "warning",
                "error": "danger"}


def page_messages(request) -> list[dict]:
    """The request's messages as [{level, text}]: the page shows them as
    toasts (launcher.js), never in its content. Reading them marks them
    shown."""
    return [{"level": TOAST_LEVELS.get(message.level_tag, "info"), "text": str(message)}
            for message in get_messages(request)]


def launcher(request) -> dict:
    """The launcher's name (settings.dcf's Name, read now, so a saved Name
    shows at once), whether the request comes from this Mac, whether it is
    the owner's (a superuser), the status bar (statusbar(), worked out only
    when a template uses it, so a page shows it before its first fetch of
    /state/) and its Switch user entry (user_entry()), and the messages for the toasts (page_messages(), read only
    when a template uses them: the sign-in page does not, and leaves them
    for the next page)."""
    user = getattr(request, "user", None)
    return {
        "launcher_name": LauncherSettings(settings.DATA_DIR).load().name,
        "launcher_local": getattr(request, "launcher_local", False),
        "is_owner": bool(getattr(user, "is_superuser", False)),
        "statusbar": SimpleLazyObject(lambda: statusbar(user)),
        "user_entry": SimpleLazyObject(lambda: user_entry(user)),
        "launcher_messages": functools.partial(page_messages, request),
    }
