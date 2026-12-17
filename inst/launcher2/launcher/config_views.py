"""The Configuration page: for one profile, Add new subjects, Code snippets,
Templates, R packages and Python packages, all from `rave`; and the card
Launcher settings (admin), the launcher's own settings.dcf, with Restart.

What a person sees and runs follows launcher.permissions: a card shows when
they may read its item, its buttons work when they may run it. The owner (a
superuser) chooses any listed profile; anyone else configures the profile
they start sessions with (allowed_profile()).

The page itself answers at once: each card's content comes from GET
/configuration/section/<name>/?path=<profile>, which runs that card's `rave`
lists, so the cards fill in side by side. The buttons start jobs through the
action runner, as Apps starts sessions: `rave --profile=<p> job start
--type=<type> ... --owner=<user> --client=<address> --json`; `rave job
start` checks the words with the old page's rules and messages, so the
launcher checks only what makes a word safe to pass. Make default is `rave
profile set` in the request, as the Profile page saves.
"""
import re

from django.conf import settings
from django.http import JsonResponse
from django.shortcuts import render
from django.template.loader import render_to_string
from django.views.decorators.http import require_GET, require_POST

from .actions import new_action, get_runner
from .auth import allowed_profile
from .dcf import LauncherSettings
from .forms import SAVED, SettingsForm
from .models import Profile, UserSettings
from .net import normal_address
from .permissions import Rights
from .rave import RaveError, rave_command

# The cards whose content comes from `rave`: the permission item each shows,
# and whether it is about the chosen profile
SECTIONS = {
    "subjects": ("config.subjects", True),
    "snippets": ("config.snippets", False),
    "templates": ("config.templates", True),
    "r": ("config.r_packages", True),
    "python": ("config.python_packages", True),
}

NOT_ALLOWED = "Your account may not do this here. Ask the owner if it should."
NO_SECTION = "There is no such card."
PROFILE_TEXT = "Choose a profile from the list."
NO_PROFILE = ("Your account has no profile to configure: ask the owner to add you to an "
              "enabled group.")
CONTROL = "{what} cannot hold a line break or another control character."
DASH = "{what} cannot start with '-'."
NO_NAMES = "Type the names of the packages to add."
NO_TEMPLATE = "Choose a template."
NOT_SAVED = "Not saved."
SETTINGS_FAILED = "The settings were not saved: {error}"
METHODS = ("sample", "archive", "openneuro")
VIA = {"conda": "py-", "pip": "pip-"}
INSTALL_NAME = re.compile(r"(r|py|pip)-\S+")
# a template's name starts with a letter: the other folders of the templates'
# folder (__MACOSX from an unzipped archive, .DS_Store) are not templates
TEMPLATE_NAME = re.compile(r"[A-Za-z]")

_CONTROL = re.compile(r"[\x00-\x1f\x7f]")


class Refused(Exception):
    """A request that cannot go on: its text is the answer, with `status`."""

    def __init__(self, text: str, status: int = 400):
        super().__init__(text)
        self.status = status


def _error(text: str, status: int = 400) -> JsonResponse:
    return JsonResponse({"error": text}, status=status)


def _keys(table: dict) -> dict:
    """Rights.table() for the templates: "config.r_packages" becomes
    config_r_packages (a template cannot look up a key with a dot)."""
    return {key.replace(".", "_"): value for key, value in table.items()}


# ---- the profile ----------------------------------------------------------------

def profile_choices(user) -> list[tuple[str, str]]:
    """(path, label) of the profiles `user` may configure: every listed one
    for a superuser, else their allowed profile (none without one)."""
    rows = list(Profile.objects.all())
    if user.is_superuser:
        return [(row.path, row.label or row.path) for row in rows]
    allowed = allowed_profile(user)
    if not allowed:
        return []
    label = next((row.label or row.path for row in rows if row.path == allowed), "")
    return [(allowed, label or f"{allowed} (not listed)")]


def _first_profile(user, choices: list) -> str:
    if not choices:
        return ""
    own = UserSettings.objects.filter(user=user).first()
    paths = [path for path, _ in choices]
    if own is not None and own.default_profile in paths:
        return own.default_profile
    return paths[0]


def _profile(request, source) -> str:
    """The profile `path` of the request when the user may configure it."""
    path = source.get("path", "")
    if path not in dict(profile_choices(request.user)):
        raise Refused(PROFILE_TEXT if request.user.is_superuser else NO_PROFILE)
    return path


def _value(source, name: str, what: str, dash: bool = True) -> str:
    value = source.get(name, "").strip()
    if _CONTROL.search(value):
        raise Refused(CONTROL.format(what=what))
    if dash and value.startswith("-"):
        raise Refused(DASH.format(what=what))
    return value


# ---- the page ---------------------------------------------------------------------

@require_GET
def configuration_page(request):
    user = request.user
    rights = Rights(user)
    choices = profile_choices(user)
    wanted = request.GET.get("path", "")
    chosen = wanted if wanted in dict(choices) else _first_profile(user, choices)
    context = {
        "page": "configuration",
        "rights": _keys(rights.table()),
        "choices": choices,
        "chosen": chosen,
        "chosen_label": dict(choices).get(chosen, ""),
        "can_choose": user.is_superuser,
        "no_profile": NO_PROFILE,
        "not_allowed": NOT_ALLOWED,
    }
    if rights.view("launcher.settings"):
        context.update(form=SettingsForm(user=user),
                       settings_path=LauncherSettings(settings.DATA_DIR).path)
    return render(request, "launcher/configuration.html", context)


# ---- the cards' content -------------------------------------------------------------

def _profile_words(path: str) -> list[str]:
    return [f"--profile={path}"] if path else []


def _object(rave, words: list[str]) -> dict:
    """The JSON object `rave <words>` printed; RaveError otherwise."""
    answer = rave.json(words)
    if not isinstance(answer, dict):
        raise RaveError(f"rave {' '.join(words)} printed something that is not an object.", words)
    return answer


def _subjects(rave, path):
    answer = _object(rave, ["subject", "samples", "--json"])
    return {"samples": [str(name) for name in answer.get("samples") or []],
            "problem": str(answer.get("problem") or "")}


def _snippets(rave, path):
    return {"snippets": _object(rave, ["snippets", "status", "--json"])}


def _template_names(values) -> list[str]:
    names = [str(name) for name in values or []]
    return [name for name in names if TEMPLATE_NAME.match(name)]


def _template_rows(section: dict, default: str = None) -> list[dict]:
    offered = _template_names(section.get("offered"))
    installed = _template_names(section.get("installed"))
    names = offered + [name for name in installed if name not in offered]
    return [{"name": name, "installed": name in installed,
             "default": default is not None and name == default} for name in names]


def _templates(rave, path):
    answer = _object(rave, [*_profile_words(path), "template", "list", "--json"])
    brains = answer.get("threebrain") if isinstance(answer.get("threebrain"), dict) else {}
    ants = answer.get("ants") if isinstance(answer.get("ants"), dict) else {}
    return {
        "brains": _template_rows(brains, str(brains.get("default") or "")),
        "brains_problem": str(brains.get("problem") or ""),
        "ants": _template_rows(ants),
        "ants_problem": str(ants.get("problem") or ""),
    }


def _packages(answer: dict) -> dict:
    return {
        "target": str(answer.get("target") or ""),
        "shared": answer.get("shared") is True,
        "locked": answer.get("locked") is True,
        "lock_reason": str(answer.get("lock_reason") or ""),
        "packages": [item for item in answer.get("packages") or [] if isinstance(item, dict)],
        "problem": str(answer.get("problem") or ""),
    }


def _r(rave, path):
    listed = _packages(_object(rave, [*_profile_words(path), "package", "list", "--json"]))
    missing = _object(rave, [*_profile_words(path), "package", "missing", "--json"])
    rows = [item for item in missing.get("missing") or [] if isinstance(item, dict)]
    listed.update(
        reinstall=[str(item.get("package")) for item in rows if not item.get("waits_for_python")],
        waiting=[str(item.get("package")) for item in rows if item.get("waits_for_python")],
    )
    return listed


def _python(rave, path):
    return _packages(_object(rave, [*_profile_words(path), "package", "list", "--python", "--json"]))


READERS = {"subjects": _subjects, "snippets": _snippets, "templates": _templates,
           "r": _r, "python": _python}
# what the readers give that is said in a toast, not in the card
NOTE_KEYS = ("problem", "brains_problem", "ants_problem")


@require_GET
def section(request, name):
    """One card's content as {html}; {error} with `rave`'s message when its
    list cannot be read."""
    if name not in SECTIONS:
        return _error(NO_SECTION, 404)
    item, about_profile = SECTIONS[name]
    rights = Rights(request.user)
    if not rights.view(item):
        return _error(NOT_ALLOWED, 403)
    try:
        path = _profile(request, request.GET) if about_profile else ""
        data = READERS[name](rave_command(), path)
    except Refused as refused:
        return _error(str(refused), refused.status)
    except RaveError as error:
        return _error(f"The list could not be read: {error}", 502)
    # a list that could not be read: a toast says why (notes), the card
    # shows what there is
    notes = [data.pop(key) for key in NOTE_KEYS if key in data]
    data.update(rights=_keys(rights.table()), path=path, not_allowed=NOT_ALLOWED)
    return JsonResponse({"html": render_to_string(f"launcher/_config_{name}.html", data),
                         "notes": [text for text in notes if text]})


# ---- the buttons ------------------------------------------------------------------------

def _names(text: str) -> list[str]:
    return [word for word in re.split(r"[\s,]+", text) if word]


def _subject_job(source):
    method = source.get("method", "sample")
    if method not in METHODS:
        raise Refused("Choose a method: sample data or URL, OpenNeuro, or a subject archive.")
    if method == "openneuro":
        accession = _value(source, "accession", "The accession number")
        words = ["--type=add_subject", "--method=openneuro", accession]
        subjects = _value(source, "subjects", "Subjects")
        tag = _value(source, "tag", "The version")
        if subjects:
            words.append(f"--subjects={subjects}")
        if tag:
            words.append(f"--tag={tag}")
        return words
    return ["--type=add_subject", "--method=native", _value(source, "what", "The subject")]


def _template_job(source):
    name = _value(source, "name", "The template")
    if not name:
        raise Refused(NO_TEMPLATE)
    return ["--type=add_template", f"ants-{name}" if source.get("kind") == "ants" else name]


def _install_names(text: str, prefix: str) -> list[str]:
    names = []
    for word in _names(text):
        if word.startswith("-"):
            raise Refused(DASH.format(what=word))
        names.append(word if word.startswith(prefix) else prefix + word)
    if not names:
        raise Refused(NO_NAMES)
    return names


# action: (permission item, whether it is about the profile, its words)
JOBS = {
    "add_subject": ("config.subjects", True, _subject_job),
    "add_template": ("config.templates", True, _template_job),
    "update_snippets": ("config.snippets", False, lambda source: ["--type=update_snippets"]),
    "use_shared_snippets": ("config.snippets", False,
                            lambda source: ["--type=use_shared_snippets"]),
    "install_r": ("config.r_packages", True, lambda source: [
        "--type=install", *_install_names(_value(source, "names", "The names", False), "r-")]),
    "install_python": ("config.python_packages", True, lambda source: [
        "--type=install", *_install_names(_value(source, "names", "The names", False),
                                          VIA.get(source.get("via", "conda"), "py-"))]),
    "reinstall": ("config.r_packages", True, None),
    "update_rave": ("config.update_rave", True, lambda source: ["--type=update"]),
}


def _reinstall_words(request, rights) -> list[str]:
    names = [name.strip() for name in request.POST.getlist("name")]
    if not names:
        raise Refused(NO_NAMES)
    for name in names:
        if not INSTALL_NAME.fullmatch(name) or _CONTROL.search(name):
            raise Refused(f"{name} is not a package to install again.")
    if any(not name.startswith("r-") for name in names) and not rights.run("config.python_packages"):
        raise Refused(NOT_ALLOWED, 403)
    return ["--type=install", *names]


@require_POST
def run(request):
    """A button of a card: the job its `action` names starts, for the profile
    `path` when it is about the profile. 202 {text} once it is handed to the
    action runner; its toast comes when `rave job start` has answered."""
    user = request.user
    action = request.POST.get("action", "")
    if action not in JOBS:
        return _error("There is no such action.")
    item, about_profile, words_of = JOBS[action]
    rights = Rights(user)
    if not rights.run(item):
        return _error(NOT_ALLOWED, 403)
    try:
        path = _profile(request, request.POST) if about_profile else ""
        words = _reinstall_words(request, rights) if words_of is None else words_of(request.POST)
    except Refused as refused:
        return _error(str(refused), refused.status)
    client = normal_address(request.META.get("REMOTE_ADDR", ""))
    words = [*_profile_words(path), "job", "start", *words, f"--owner={user.username}",
             f"--client={client}", "--json"]
    row = new_action(user, "job", action, words)
    get_runner().submit(row)
    return JsonResponse({"action": row.pk, "text": "Starting..."}, status=202)


@require_POST
def make_default(request):
    """Make default: the template brain `name` becomes the profile's
    threeBrain/template_subject, through `rave profile set`."""
    rights = Rights(request.user)
    if not rights.run("config.template_default"):
        return _error(NOT_ALLOWED, 403)
    try:
        path = _profile(request, request.POST)
        name = _value(request.POST, "name", "The template")
        if not name:
            raise Refused(NO_TEMPLATE)
        answer = rave_command().json_result(
            ["profile", "set", path, f"threeBrain/template_subject={name}", "--json"])
    except Refused as refused:
        return _error(str(refused), refused.status)
    except RaveError as error:
        return _error(str(error))
    if answer.get("saved") is True:
        label = dict(profile_choices(request.user)).get(path, path)
        return JsonResponse({"saved": True,
                             "text": f"{name} is the default template brain of {label} now."})
    problems = [str(text) for text in answer.get("problems") or []]
    return JsonResponse({"saved": False, "text": NOT_SAVED, "problems": problems})


# ---- Launcher settings (admin) ----------------------------------------------------------

@require_POST
def settings_save(request):
    """Save of the card Launcher settings: {text} when saved; else {error,
    errors: {field: [texts]}} and nothing is written."""
    if not Rights(request.user).run("launcher.settings"):
        return _error(NOT_ALLOWED, 403)
    form = SettingsForm(request.POST, user=request.user)
    if form.is_valid():
        try:
            form.save()
        except (ValueError, OSError) as error:
            return JsonResponse({"error": SETTINGS_FAILED.format(error=error), "errors": {}},
                                status=400)
        return JsonResponse({"text": SAVED})
    errors = {name: [str(text) for text in texts] for name, texts in form.errors.items()}
    return JsonResponse({"error": NOT_SAVED, "errors": errors}, status=400)
