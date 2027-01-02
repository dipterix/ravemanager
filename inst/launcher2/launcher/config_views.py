"""The Configuration page: for one profile, Add new subjects, Code snippets,
Templates, R packages and Python packages, all from `rave`. (The card
Launcher settings is Admin Tools', admin_views.py.)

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
profile set` in the request, as the card RAVE Profile saves. New job (Apps,
Background Jobs) posts to the same address with one of NEW_JOB_TYPES. Restart
(each row of Background Jobs, and of the card Jobs of Admin Tools) runs the
work of a failed job again through `rave job restart`, for whoever may start
that kind of job (restart_refusal()).

A job that changes packages (CHANGES_PACKAGES) is refused by `rave` while RAVE
runs, unless it is told to stop the running RAVEs first or to go on while
they run. So while sessions run, such a button (and Restart of such a job)
first gets a question (409), and the answer comes back as the field
`running`.
"""
import os
import re

from django.http import JsonResponse
from django.shortcuts import render
from django.template.loader import render_to_string
from django.views.decorators.http import require_GET, require_POST

from .actions import new_action, get_runner
from .auth import allowed_profile, visible_jobs
from .models import SESSION_BUSY, Profile, Session, UserSettings
from .net import normal_address
from .permissions import Rights
from .rave import RaveError, rave_command
from .system import can_replace_loaded_packages, python_sources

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
NOT_FAILED = "Only a job that failed can be restarted."
SESSION_JOB = "A RAVE session's job: RAVE Sessions starts its session again, New session a new one."
NO_RESTART = "The launcher does not know how to restart this job."
OTHER_PROFILE = ("This job changed another profile than the one your account configures, so it "
                 "cannot be restarted from your account.")
METHODS = ("sample", "archive", "openneuro")
# The actions whose job changes packages: `rave install` and `rave update`
# refuse while RAVE runs
CHANGES_PACKAGES = ("install_r", "install_python", "reinstall", "update_rave")
# What such a job does about the RAVE that runs: the field `running` of the
# request, and the option `rave job start` gets for it
RUNNING_OPTIONS = {"stop": "--stop-running", "ignore": "--ignore-running"}
RUNNING_CHOICE = "Choose what to do about the RAVE sessions that run: stop them, or go on."
# How Install Python packages installs (the field `via`): the prefix of the
# names for `rave install`; python_sources() says which this installation has
VIA = {"conda": "py-", "pip": "pip-"}
NO_CONDA = ("This RAVE installation has no conda. Install Python packages from PyPI "
            "with rave install pip-<name>.")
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
    """The Python packages card: the packages, and `sources`, how the card's
    form may install (python_sources(), the first chosen)."""
    listed = _packages(_object(rave, [*_profile_words(path), "package", "list", "--python",
                                      "--json"]))
    listed["sources"] = list(python_sources())
    return listed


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


# NOTE: OS-specific
def running_choices(system: str | None = None) -> list[str]:
    """What a job that changes packages may do about the RAVE sessions that
    run: stop them first, or go on while they run. Not the latter where a
    package that a running RAVE has loaded cannot be replaced
    (can_replace_loaded_packages(); `system`: an os.name to use instead;
    `rave` refuses --ignore-running there)."""
    if not can_replace_loaded_packages(system):
        return ["stop"]
    return ["stop", "ignore"]


def sessions_running_text(count: int) -> str:
    if count == 1:
        return "1 RAVE session is running."
    return f"{count} RAVE sessions are running."


def _template_job(source):
    name = _value(source, "name", "The template")
    if not name:
        raise Refused(NO_TEMPLATE)
    return ["--type=add_template", f"ants-{name}" if source.get("kind") == "ants" else name]


# NOTE: OS-specific
def _python_prefix(source) -> str:
    """The prefix of the names of Install Python packages: py- (conda) or
    pip- (PyPI), by the field `via`, among the ways this installation has
    (python_sources()); the first of them when `via` is empty or not a way.
    Refused (NO_CONDA) for conda where there is none (Linux)."""
    sources = python_sources()
    via = source.get("via", "") or sources[0]
    if via not in sources:
        if via in VIA:
            raise Refused(NO_CONDA)
        via = sources[0]
    return VIA[via]


def _install_names(text: str, prefix: str) -> list[str]:
    names = []
    for word in _names(text):
        if word.startswith("-"):
            raise Refused(DASH.format(what=word))
        names.append(word if word.startswith(prefix) else prefix + word)
    if not names:
        raise Refused(NO_NAMES)
    return names


def _other_prefix_notes(source) -> list[str]:
    """Notes about the names of Install Python packages that start with the prefix
    of the other way (py- with pip, pip- with conda). _install_names() adds the
    chosen prefix to them, so that the chosen installer looks for the whole name,
    which is right for real names such as py-spy; the note says so, in case the
    other way's package was meant."""
    prefix = _python_prefix(source)
    via = next(way for way, start in VIA.items() if start == prefix)
    notes = []
    for word in _names(_value(source, "names", "The names", False)):
        for other in VIA.values():
            if other != prefix and word.startswith(other) and len(word) > len(other):
                notes.append(f"Note: {via} looks for a package named {word}; without {other}, it looks for "
                             f"{word[len(other):]}.")
    return notes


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
                                          _python_prefix(source))]),
    "reinstall": ("config.r_packages", True, None),
    "update_rave": ("config.update_rave", True, lambda source: ["--type=update"]),
}


# The types New job offers (Apps, Background Jobs), in its menu's order: the
# actions of JOBS that take their words from the form (not Reinstall, which
# takes the missing packages of the R packages card)
NEW_JOB_TYPES = (
    ("install_r", "Install R packages"),
    ("install_python", "Install Python packages"),
    ("add_template", "Add a template brain"),
    ("add_subject", "Add a subject"),
    ("update_snippets", "Update the code snippets"),
    ("use_shared_snippets", "Use the shared code snippets"),
    ("update_rave", "Update RAVE"),
)


def job_types(user) -> list[dict]:
    """The types of NEW_JOB_TYPES that `user` may run: {action, label,
    profile (whether the job is about a profile)}."""
    rights = Rights(user)
    return [{"action": action, "label": label, "profile": JOBS[action][1]}
            for action, label in NEW_JOB_TYPES if rights.run(JOBS[action][0])]


def job_profile(user) -> tuple[list, str]:
    """The profiles New job offers `user` (profile_choices()) and the one it
    chooses first."""
    choices = profile_choices(user)
    return choices, _first_profile(user, choices)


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


def _running(request, changes_packages: bool) -> tuple[list[str], JsonResponse | None]:
    """What a job does about the RAVE sessions that run, as (words, None), or
    (words, the answer) when the request goes no further. A job that changes
    packages takes the option of the field `running` (RUNNING_OPTIONS; a
    value not among running_choices() is refused); without the field, while
    any session of any person runs or starts, the answer is the 409 that
    asks. Other jobs take no words."""
    if not changes_packages:
        return [], None
    choice = request.POST.get("running", "")
    if choice:
        if choice not in running_choices():
            return [], _error(RUNNING_CHOICE)
        return [RUNNING_OPTIONS[choice]], None
    count = Session.objects.filter(status__in=SESSION_BUSY).count()
    if count:
        return [], JsonResponse({"error": sessions_running_text(count), "running": count,
                                 "choices": running_choices()}, status=409)
    return [], None


@require_POST
def run(request):
    """A button of a card: the job its `action` names starts, for the profile
    `path` when it is about the profile. 202 {text} once it is handed to the
    action runner; its toast comes when `rave job start` has answered. The text
    is "Starting...", and for Install Python packages also a note about each
    name with the other way's prefix (_other_prefix_notes()).

    A job that changes packages (CHANGES_PACKAGES) takes the field `running`,
    one of running_choices(): `stop` stops the running RAVEs first, `ignore`
    goes on while they run (RUNNING_OPTIONS). Without it, while any session
    of any person is running or starting, nothing starts: 409 {error,
    running: <how many>, choices}, and the page asks which it is to be."""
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
    running, answer = _running(request, action in CHANGES_PACKAGES)
    if answer is not None:
        return answer
    words = [*words, *running]
    client = normal_address(request.META.get("REMOTE_ADDR", ""))
    words = [*_profile_words(path), "job", "start", *words, f"--owner={user.username}",
             f"--client={client}", "--json"]
    row = new_action(user, "job", action, words)
    get_runner().submit(row)
    text = "Starting..."
    if action == "install_python":
        text = " ".join([text, *_other_prefix_notes(request.POST)])
    return JsonResponse({"action": row.pk, "text": text}, status=202)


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


# ---- Restart ------------------------------------------------------------------------------

# The action of JOBS that starts a job of each `rave` type, to know who may
# start it again; an install's actions come from its names (_restart_actions())
RESTART_ACTIONS = {
    "update": ("update_rave",),
    "add_template": ("add_template",),
    "add_subject": ("add_subject",),
    "update_snippets": ("update_snippets",),
    "use_shared_snippets": ("use_shared_snippets",),
}


def _restart_actions(job) -> tuple[str, ...]:
    """The actions of JOBS whose rights restarting `job` (a Job row) needs:
    for an install, install_r for its r- names and install_python for its
    py- and pip- names, read from its command (as _reinstall_words() rules);
    for the other types RESTART_ACTIONS'. () for a type the launcher does not
    start."""
    if job.type == "install":
        names = [word for word in job.command.split() if INSTALL_NAME.fullmatch(word)]
        actions = []
        if any(name.startswith("r-") for name in names):
            actions.append("install_r")
        if any(not name.startswith("r-") for name in names):
            actions.append("install_python")
        return tuple(actions)
    return RESTART_ACTIONS.get(job.type, ())


def _same_path(one: str, other: str) -> bool:
    return bool(one and other) and os.path.realpath(one) == os.path.realpath(other)


def restart_refusal(user, job, rights=None, allowed=None) -> str:
    """Why `user` may not restart `job`, a Job row they see; "" when they
    may. It must have failed and not be a session's job; they must have the
    right to run every action it needs (_restart_actions(); `rights`, their
    Rights), and unless they are the owner (a superuser), a job that is
    about a profile must have changed `allowed`, the profile they configure
    (allowed_profile())."""
    if job.status != "failed":
        return NOT_FAILED
    if job.type == "rave_session":
        return SESSION_JOB
    actions = _restart_actions(job)
    if not actions:
        return NO_RESTART
    if rights is None:
        rights = Rights(user)
    if not all(rights.run(JOBS[action][0]) for action in actions):
        return NOT_ALLOWED
    if user.is_superuser or not any(JOBS[action][1] for action in actions):
        return ""
    if allowed is None:
        allowed = allowed_profile(user) or ""
    if not allowed:
        return NO_PROFILE
    return "" if _same_path(job.profile, allowed) else OTHER_PROFILE


def restart_check(user):
    """restart_refusal() as a function of a Job row, for the rows of one
    table: `user`'s Rights and allowed profile are read once, at the first
    row that needs them."""
    known = {}

    def check(job) -> str:
        if job.status == "failed" and job.type != "rave_session" and not known:
            known["rights"] = Rights(user)
            known["allowed"] = "" if user.is_superuser else (allowed_profile(user) or "")
        return restart_refusal(user, job, known.get("rights"), known.get("allowed"))
    return check


# what restart_refusal() says about the person, not the job: 403
REFUSED_PERSON = (NOT_ALLOWED, NO_PROFILE, OTHER_PROFILE)


@require_POST
def restart_job(request):
    """Restart: the work of the failed job `job` runs again, as a new job of
    the person who asks, through `rave job restart <job>`. 202 {action, text}
    once it is handed to the action runner; its toast is New job's. Refused:
    a job the person does not see (404), and what restart_refusal() says
    (403 about the person, 400 about the job). A job that changes packages
    asks about the RAVE sessions that run, as run() does (409; the answer
    comes back as the field `running`)."""
    user = request.user
    ident = request.POST.get("job", "")
    job = visible_jobs(user).filter(pk=ident).first()
    if job is None:
        return _error(f"No job {ident}.", 404)
    reason = restart_check(user)(job)
    if reason:
        return _error(reason, 403 if reason in REFUSED_PERSON else 400)
    actions = _restart_actions(job)
    running, answer = _running(request, any(action in CHANGES_PACKAGES for action in actions))
    if answer is not None:
        return answer
    client = normal_address(request.META.get("REMOTE_ADDR", ""))
    words = ["job", "restart", job.job, f"--owner={user.username}", f"--client={client}",
             *running, "--json"]
    row = new_action(user, "job", job.job, words)
    get_runner().submit(row)
    return JsonResponse({"action": row.pk, "text": f"Restarting {job.job}..."}, status=202)
