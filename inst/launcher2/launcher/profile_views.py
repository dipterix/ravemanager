"""The card RAVE Profile of Admin Tools: one profile's fields, checked and
saved through `rave profile`, a copy of it (Save As), and a new profile: a
copy of the default profile, or an imported profile file. Admin Tools
(admin_views.py) draws it with profile_context(); the card posts to
/profile/check/, save/, save-as/, new/ and import/.

Only the owner (a superuser) uses it: the profiles are this Mac account's
files, in /Applications/rave/profiles (Application) and in
~/Library/Application Support/RAVE/profiles (User). The launcher keeps no
profile of its own: every read and change is `rave profile show|check|set|
import --json`, run in the request, since the page waits for the answer and
there is nothing to poll. The Profile rows are `rave profile list`'s,
refreshed here (refresh_profiles()), so a profile saved here or put in a
folder by hand is listed at once.
"""
import os
import re
import tempfile
from urllib.parse import urlencode

from django.contrib import messages
from django.http import JsonResponse
from django.urls import reverse
from django.views.decorators.http import require_POST

from .models import Profile, UserSettings
from .poller import refresh_profiles
from .rave import RaveError, rave_command

# What a person may change in each kind of profile, in the page's order
# (ravemanager's profile_editable(); `rave` checks it again)
EDITABLE = {
    "application": ("paths/data", "paths/raw", "paths/bids", "threeBrain/template_subject"),
    "user": ("paths/data", "paths/raw", "paths/bids", "threeBrain/template_subject",
             "paths/library", "paths/r_user_data", "paths/r_user_config", "paths/r_user_cache",
             "paths/pandoc", "paths/conda_env"),
}
TEMPLATE_FIELD = "threeBrain/template_subject"
KIND_LABELS = {"application": "Application", "user": "User"}
# a changed field comes as field:<name>=<value>
FIELD_PREFIX = "field:"
FOLDERS = ("user", "application")
# a profile is a few hundred bytes
MAX_UPLOAD = 64 * 1024

OWNER_ONLY = "Only the owner edits this computer's RAVE profiles."
PROFILE_TEXT = "Choose a profile from the list."
FOLDER_TEXT = "Choose where to save it: user or application."
NOT_EDITABLE = "{field} cannot be changed in this profile."
CONTROL = "{what} cannot hold a line break or another control character."
NO_FILE = "Choose a profile file to import."
NO_NAME = "Type a name for the profile."
NO_DEFAULT = ("The default profile is not listed, so there is nothing to copy: start from a"
              " profile file.")
# what an empty box means, for a field `rave profile show` gives a default
EMPTY = "When empty: {default}"
TOO_BIG = "That file is too big for a RAVE profile."
NOT_LISTED = "No listed profile is at {path}, so this page shows {label}."
NOTHING = "Nothing changed, so nothing was saved."
NOT_SAVED = "Not saved."
CHECKED = "No problems found."
PROBLEMS = "Problems found:"
NO_PROFILES = "There is no profile to edit yet: import one with [new profile]."
SAVED_PROBLEMS = "This profile has problems as it is saved now:"

_CONTROL = re.compile(r"[\x00-\x1f\x7f]")


def _owner(request) -> bool:
    return bool(request.user.is_superuser)


def _error(text: str, status: int = 400) -> JsonResponse:
    return JsonResponse({"error": text}, status=status)


def page_url(path: str) -> str:
    """Admin Tools with the profile file `path` in its card RAVE Profile."""
    return reverse("launcher:admin_tools") + "?" + urlencode({"path": path})


def name_from_file(file_name: str) -> str:
    """The name a file's name suggests, as `rave profile import` makes it:
    the base name without ".dcf", with what a name cannot hold made "-",
    starting with a letter or a digit."""
    name = os.path.basename(file_name.replace("\\", "/")).strip()
    if name.lower().endswith(".dcf"):
        name = name[:-4]
    name = re.sub(r"[^A-Za-z0-9._-]+", "-", name)
    return re.sub(r"^[^A-Za-z0-9]+", "", name)


class Refused(Exception):
    """A request the page should not have sent: its text is the answer."""


def _row(request) -> Profile:
    row = Profile.objects.filter(path=request.POST.get("path", "")).first()
    if row is None:
        raise Refused(PROFILE_TEXT)
    return row


def _edits(request, row: Profile) -> list[str]:
    """The changed fields of the request as `rave` words, <field>=<value>,
    the values trimmed; Refused for a field the profile's kind keeps, or a
    value with a line break (a DCF value is one line)."""
    allowed = EDITABLE.get(row.kind, EDITABLE["application"])
    words = []
    for key in request.POST:
        if not key.startswith(FIELD_PREFIX):
            continue
        field = key[len(FIELD_PREFIX):]
        if field not in allowed:
            raise Refused(NOT_EDITABLE.format(field=field))
        value = request.POST.get(key, "").strip()
        if _CONTROL.search(value):
            raise Refused(CONTROL.format(what=field))
        words.append(f"{field}={value}")
    return words


def _text_option(request, name: str, what: str) -> str:
    value = request.POST.get(name, "").strip()
    if _CONTROL.search(value):
        raise Refused(CONTROL.format(what=what))
    return value


def _folder(request) -> str:
    folder = request.POST.get("to", "user")
    if folder not in FOLDERS:
        raise Refused(FOLDER_TEXT)
    return folder


def _problems(answer: dict) -> list[str]:
    problems = answer.get("problems")
    if not isinstance(problems, list):
        return []
    return [str(item) for item in problems]


def _refresh_quietly(request) -> None:
    try:
        refresh_profiles(rave_command())
    except RaveError as error:
        messages.warning(request, f"rave profile list failed: {error}")


def default_profile(profiles=None) -> Profile | None:
    """The default profile, the administrator's: the RAVE installer's
    profile, which `rave profile list` names "default" and lists first among
    the application's (an account's own profile may have that name too, and
    is not it). None when it is not listed. `profiles`: the rows in the
    list's order, the Profile table's when not given."""
    rows = Profile.objects.all() if profiles is None else profiles
    return next((row for row in rows if row.kind == "application" and row.name == "default"),
                None)


def _saved(request, answer: dict) -> JsonResponse:
    """The answer to a save, a copy or an import, from `rave`'s {path,
    saved, problems}. Saved: the profiles are listed again, the next page
    says where it went, and the page goes to it."""
    if answer.get("saved") is True:
        path = str(answer.get("path") or "")
        _refresh_quietly(request)
        messages.success(request, f"Saved {path}.")
        return JsonResponse({"saved": True, "path": path, "redirect": page_url(path)})
    return JsonResponse({"saved": False, "text": NOT_SAVED, "problems": _problems(answer)})


# ---- the page --------------------------------------------------------------

def _choices(value: str, templates: list) -> list[tuple[str, str]]:
    """The template brain menu: the installed ones, and the profile's value
    first when it is not one of them."""
    names = [str(name) for name in templates if isinstance(name, str)]
    choices = [(name, name) for name in names]
    if value not in names:
        label = f"{value} (not installed)" if value else "(none)"
        choices.insert(0, (value, label))
    return choices


def _fields(shown: dict) -> tuple[list[dict], list[dict]]:
    """(editable, read only) fields of `rave profile show --json`: the
    editable ones in the page's order (EDITABLE), the others as rave lists
    them. `empty` of an editable field is the line its box shows in grey
    while it is empty: what empty means, for a field with a `default` (R's
    own folders), else ""."""
    items = [item for item in shown.get("fields") or [] if isinstance(item, dict)]
    by_name = {str(item.get("field", "")): item for item in items}
    order = EDITABLE["user"]
    editable_names = [name for name in order if by_name.get(name, {}).get("editable") is True]
    editable_names += [str(item.get("field", "")) for item in items
                       if item.get("editable") is True and item.get("field") not in order]
    templates = shown.get("templates") if isinstance(shown.get("templates"), list) else []
    editable = []
    for name in editable_names:
        item = by_name[name]
        value = str(item.get("value") or "")
        default = str(item.get("default") or "")
        editable.append({
            "field": name, "value": value, "description": str(item.get("description") or ""),
            "choices": _choices(value, templates) if name == TEMPLATE_FIELD else None,
            "empty": EMPTY.format(default=default) if default else "",
        })
    readonly = [{"field": str(item.get("field", "")), "value": str(item.get("value") or ""),
                 "description": str(item.get("description") or "")}
                for item in items if item.get("editable") is not True]
    return editable, readonly


def _folders(shown: dict) -> dict:
    folders = shown.get("folders") if isinstance(shown.get("folders"), dict) else {}
    found = {}
    for name in FOLDERS:
        item = folders.get(name) if isinstance(folders.get(name), dict) else {}
        found[name] = {"path": str(item.get("path") or ""), "writable": item.get("writable") is True}
    return found


def _default_row(request, profiles: list) -> Profile:
    own = UserSettings.objects.filter(user=request.user).first()
    if own is not None:
        for row in profiles:
            if row.path == own.default_profile:
                return row
    return profiles[0]


def profile_context(request) -> dict:
    """What the card RAVE Profile shows: the profile `path` of the request,
    else the owner's default profile, else the first; its problems, and
    what `rave` could not do, are the page's messages. `default_profile` is
    what [new profile] copies (default_profile()). For the owner only: the
    caller checks."""
    rave = rave_command()
    _refresh_quietly(request)
    profiles = list(Profile.objects.all())
    context = {"profiles": profiles, "profile": None,
               "default_profile": default_profile(profiles)}
    if not profiles:
        messages.info(request, NO_PROFILES)
        return context
    wanted = request.GET.get("path", "")
    row = next((item for item in profiles if item.path == wanted), None)
    if row is None:
        row = _default_row(request, profiles)
        if wanted:
            messages.warning(request, NOT_LISTED.format(path=wanted, label=row.label or row.path))
    try:
        shown = rave.json(["profile", "show", row.path, "--json"])
        if not isinstance(shown, dict):
            raise RaveError("rave profile show --json printed something that is not an object.")
    except RaveError as error:
        # the menu still works: another profile, or [new profile]
        messages.error(request, str(error))
        context.update(chosen=row.path)
        return context
    editable, readonly = _fields(shown)
    kind = str(shown.get("kind") or row.kind)
    problems = _problems(shown)
    if problems:
        messages.warning(request, "\n".join([SAVED_PROBLEMS, *problems]))
    context.update(
        chosen=row.path,
        profile={"path": row.path, "name": str(shown.get("name") or row.name),
                 "kind": kind, "kind_label": KIND_LABELS.get(kind, kind),
                 "writable": shown.get("writable") is True},
        editable_fields=editable, readonly_fields=readonly, folders=_folders(shown),
    )
    return context


# ---- what the page posts -----------------------------------------------------

def _answer(request, work) -> JsonResponse:
    """work() for the owner; a Refused or a RaveError becomes {error}."""
    if not _owner(request):
        return _error(OWNER_ONLY, 403)
    try:
        return work()
    except Refused as refused:
        return _error(str(refused))
    except RaveError as error:
        return _error(str(error))


@require_POST
def profile_check(request):
    """Validate: the problems the profile has with the changes, saving
    nothing."""
    def work():
        row = _row(request)
        answer = rave_command().json_result(
            ["profile", "check", row.path, *_edits(request, row), "--json"])
        problems = _problems(answer)
        return JsonResponse({"problems": problems, "text": PROBLEMS if problems else CHECKED})
    return _answer(request, work)


@require_POST
def profile_save(request):
    """Validate & Save: the changes, in the profile's own file. With no
    change nothing is written, and the profile is checked as it is."""
    def work():
        row = _row(request)
        edits = _edits(request, row)
        rave = rave_command()
        if not edits:
            answer = rave.json_result(["profile", "check", row.path, "--json"])
            return JsonResponse({"saved": False, "text": NOTHING, "problems": _problems(answer)})
        return _saved(request, rave.json_result(["profile", "set", row.path, *edits, "--json"]))
    return _answer(request, work)


@require_POST
def profile_save_as(request):
    """Save As: a copy with the changes, named `name`, in the folder `to`
    (user or application); `overwrite` replaces a profile of that name
    there."""
    def work():
        row = _row(request)
        edits = _edits(request, row)
        name = _text_option(request, "name", "The name")
        folder = _folder(request)
        words = ["profile", "set", row.path, *edits, f"--as={name}", f"--to={folder}"]
        if request.POST.get("overwrite", "") in ("1", "true", "on"):
            words.append("--overwrite")
        return _saved(request, rave_command().json_result([*words, "--json"]))
    return _answer(request, work)


@require_POST
def profile_new(request):
    """[new profile] from the default profile: a copy of the default profile
    (default_profile()) named `name` in the folder `to`, made with the
    command Save As uses. The profile the page shows, and what is typed on
    it, is not part of it."""
    def work():
        name = _text_option(request, "name", "The name")
        if not name:
            raise Refused(NO_NAME)
        folder = _folder(request)
        row = default_profile()
        if row is None:
            raise Refused(NO_DEFAULT)
        return _saved(request, rave_command().json_result(
            ["profile", "set", row.path, f"--as={name}", f"--to={folder}", "--json"]))
    return _answer(request, work)


@require_POST
def profile_import(request):
    """[new profile] from a profile file: the uploaded file `file`, as a new
    profile `name` (the file's name when empty) in the folder `to`. The
    upload is written to a temporary file for `rave` and deleted afterwards;
    `rave`'s messages name the upload, not that file."""
    def work():
        upload = request.FILES.get("file")
        if upload is None:
            raise Refused(NO_FILE)
        if upload.size > MAX_UPLOAD:
            raise Refused(TOO_BIG)
        name = _text_option(request, "name", "The name") or name_from_file(upload.name or "")
        folder = _folder(request)
        handle, temp = tempfile.mkstemp(prefix="rave-import-", suffix=".dcf")
        try:
            with os.fdopen(handle, "wb") as out:
                for chunk in upload.chunks():
                    out.write(chunk)
            try:
                answer = rave_command().json_result(
                    ["profile", "import", temp, f"--name={name}", f"--to={folder}", "--json"])
            except RaveError as error:
                raise RaveError(str(error).replace(temp, upload.name or "the file"))
        finally:
            os.unlink(temp)
        answer["problems"] = [text.replace(temp, upload.name or "the file")
                              for text in _problems(answer)]
        return _saved(request, answer)
    return _answer(request, work)
