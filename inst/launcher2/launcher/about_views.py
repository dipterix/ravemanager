"""The About page: two cards, as the old launcher had them.

About RAVE: the cover of the RAVE paper, RAVE's website, how to cite RAVE
(its two papers, page text) and the installed RAVE modules, each of which
opens a dialog with its details and citations. The modules come from
GET /about/modules/ (`rave module list --json`) and a module's dialog from
GET /about/module/<id>/ (`rave module show <id> --json`), so the page
answers at once.

Build information: the build (its id, R version and date), when it last
changed, by whom and how, and its folder, from the Fact `info` (`rave info
--json`, kept by the poller). For the owner also the logs folder (with Open
on this computer, POST /about/open-logs/) and how to uninstall RAVE.
"""
import os
import re
from datetime import datetime

from django.http import JsonResponse
from django.shortcuts import render
from django.template.loader import render_to_string
from django.views.decorators.http import require_GET, require_POST

from .auth import allowed_profile
from .models import Fact, Profile, UserSettings
from .rave import RaveError, rave_command
from .system import NO_FILE_BROWSER, open_folder, uninstall_hint

NO_BUILD = "The launcher has not read RAVE's build yet (rave info); it shows here once it has."
NO_MODULE = "There is no module {ident}."
ONLY_OWNER_HERE = "Open works only for the owner, on this computer."
NO_LOGS = "The logs folder is not known yet (rave info)."

# a module id is a folder name: a word `rave module show` takes
MODULE_ID = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]*")
# the parts of a citation that `rave module show` writes in R's text style
# (format(citation, style = "text")): a web address, a DOI, _italic_ and
# *bold* (a journal, a volume)
PIECE = re.compile(
    r"(?P<url>https?://[^\s<>\"]+)"
    r"|(?P<doi>doi:\s*10\.\d{4,9}/[^\s<>\"]+)"
    r"|(?<![\w*])_(?P<em>[^_\s][^_]*?)_(?![\w*])"
    r"|(?<![\w_])\*(?P<strong>[^*\s][^*]*?)\*(?![\w_])",
    re.I)
# R writes a DOI, then its address: "doi:10.x/y <https://doi.org/10.x/y>"
DOI_ADDRESS = re.compile(r"(doi:\s*(10\.\S+?))\s*<https?://(?:dx\.)?doi\.org/\2>", re.I)
TRAILING = ".,;:)]"
ADDRESS = re.compile(r"https?://[^\s<>\"]+", re.I)


def _text(value) -> str:
    return value if isinstance(value, str) else ""


def _texts(value) -> list[str]:
    return [item for item in value if isinstance(item, str)] if isinstance(value, list) else []


def _addresses(value) -> list[str]:
    """The web addresses in `value`: only those become links."""
    return [item for item in _texts(value) if ADDRESS.fullmatch(item)]


def changed_text(info: dict) -> str:
    """ "Last updated 15 Dec 2026 by someone" from UPDATED (as `rave info`
    gives it: an ISO time, and who); "" when it was never changed."""
    updated = _text(info.get("updated"))
    if not updated:
        return ""
    try:
        when = datetime.fromisoformat(updated)
        day = f"{when.day} {when:%b %Y}"
    except ValueError:
        day = updated
    who = _text(info.get("updated_by"))
    return f"Last updated {day}" + (f" by {who}" if who else "")


def linked(text: str) -> list[dict]:
    """`text` (a citation) cut into parts, each {text} with one of url (a web
    address, or https://doi.org/ for a DOI), em or strong set when it is one;
    the address R repeats after a DOI is left out."""
    text = DOI_ADDRESS.sub(r"\1", " ".join(text.split()))
    parts = []
    start = 0
    for found in PIECE.finditer(text):
        kind = found.lastgroup
        word = found.group(kind)
        end = found.end()
        if kind in ("url", "doi"):
            word = word.rstrip(TRAILING)
            end = found.start() + len(word)
        if found.start() > start:
            parts.append({"text": text[start:found.start()]})
        if kind == "doi":
            parts.append({"text": word, "url": "https://doi.org/" + word[4:].strip()})
        elif kind == "url":
            parts.append({"text": word, "url": word})
        else:
            parts.append({"text": word, kind: True})
        start = end
    if start < len(text):
        parts.append({"text": text[start:]})
    return parts


def _profile_words(user) -> list[str]:
    """--profile=<p> for the modules of the person's profile: the owner's
    default profile when it is listed, anyone else's allowed profile; none
    (the profile `rave` uses) otherwise."""
    if user.is_superuser:
        own = UserSettings.objects.filter(user=user).first()
        path = own.default_profile if own is not None else ""
        if path and not Profile.objects.filter(path=path).exists():
            path = ""
    else:
        path = allowed_profile(user) or ""
    return [f"--profile={path}"] if path else []


def _local(request) -> bool:
    return bool(getattr(request, "launcher_local", False))


def _error(text: str, status: int) -> JsonResponse:
    return JsonResponse({"error": text}, status=status)


@require_GET
def about_page(request):
    info = Fact.read("info")
    paths = info.get("paths") if isinstance(info.get("paths"), dict) else {}
    build_folder = _text(paths.get("build"))
    uninstall = _text(paths.get("uninstall"))
    context = {
        "page": "about",
        "build": {
            "id": _text(info.get("build")),
            "r_version": _text(info.get("r_version")),
            "date": _text(info.get("date")),
            "changed": changed_text(info),
            "change": _text(info.get("change")),
            "folder": build_folder,
        },
        "logs": _text(paths.get("logs")),
        "can_open_logs": request.user.is_superuser and _local(request),
        "uninstall": uninstall_hint(uninstall),
        "no_build": NO_BUILD,
    }
    return render(request, "launcher/about.html", context)


@require_GET
def modules(request):
    """The module buttons as {html, notes}; {error} when `rave module list`
    fails."""
    words = [*_profile_words(request.user), "module", "list", "--json"]
    try:
        answer = rave_command().json(words)
    except RaveError as error:
        return _error(f"The modules could not be read: {error}", 502)
    if not isinstance(answer, dict):
        return _error("The modules could not be read: rave module list printed something that"
                      " is not an object.", 502)
    rows = [row for row in answer.get("modules") or [] if isinstance(row, dict)]
    found = [{"id": _text(row.get("id")), "label": _text(row.get("label")) or _text(row.get("id"))}
             for row in rows if MODULE_ID.fullmatch(_text(row.get("id")))]
    notes = [_text(answer.get("problem"))]
    return JsonResponse({
        "html": render_to_string("launcher/_about_modules.html", {"modules": found}),
        "notes": [text for text in notes if text],
    })


@require_GET
def module(request, ident):
    """One module's dialog as {html}; {error} when it cannot be read."""
    if not MODULE_ID.fullmatch(ident):
        return _error(NO_MODULE.format(ident=ident), 404)
    words = [*_profile_words(request.user), "module", "show", ident, "--json"]
    try:
        answer = rave_command().json(words)
    except RaveError as error:
        return _error(str(error), 502)
    if not isinstance(answer, dict):
        return _error(f"rave module show {ident} printed something that is not an object.", 502)
    data = {
        "id": _text(answer.get("id")) or ident,
        "version": _text(answer.get("version")),
        "title": _text(answer.get("title")),
        "description": _text(answer.get("description")),
        "license": _text(answer.get("license")),
        "website": _addresses(answer.get("website")),
        "bug_reports": _addresses(answer.get("bug_reports")),
        "authors": _texts(answer.get("authors")),
        "citations": [linked(text) for text in _texts(answer.get("citations"))],
    }
    return JsonResponse({"html": render_to_string("launcher/_about_module.html", data)})


# NOTE: OS-specific
@require_POST
def open_logs(request):
    """Open of Logs: the logs folder in the system's file browser (made when it
    is missing), for the owner on this computer; not waited for (open_folder()).
    Where no file browser can open it (Linux without a desktop), the answer
    says where the folder is."""
    if not (request.user.is_superuser and _local(request)):
        return _error(ONLY_OWNER_HERE, 403)
    info = Fact.read("info")
    paths = info.get("paths") if isinstance(info.get("paths"), dict) else {}
    logs = _text(paths.get("logs"))
    if not logs:
        return _error(NO_LOGS, 404)
    try:
        os.makedirs(logs, exist_ok=True)
    except OSError as error:
        return _error(f"The logs folder cannot be made: {error}", 400)
    shown = open_folder(logs)
    if shown:
        return JsonResponse({"text": NO_FILE_BROWSER.format(what="The logs folder", path=shown)})
    return JsonResponse({"text": f"Opened {logs}."}, status=202)
