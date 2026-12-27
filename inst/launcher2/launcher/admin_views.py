"""Admin Tools, the owner's page (a superuser's): five cards.

1. RAVE Profile (profile_views.py): one profile's fields, checked and saved
   through `rave profile`.
2. Users: every account, with Edit (groups, default profile, permissions),
   Deactivate (or Activate) and Delete; Add user in the footer.
3. Groups: every group, with Edit (name, profile, switch, members, umasks),
   Disable (or Enable) and Delete; Add group in the footer.
4. Jobs: every job, as Apps shows them, with Stop, Show log and Delete
   (Apps' own actions; /state/?tables=admin draws it again); Stop all and
   Delete inactive in its header act on every person's jobs and sessions.
5. Launcher settings: settings.dcf, with Save and Restart; then HTTPS:
   the certificate's state, with Request (and Update address). Their dialog
   comes from GET /admin-tools/https/ ({html, dialog, valid}); its POST to
   /admin-tools/https/request/ or update-ip/ answers 202 {action, text}: an
   Action of kind "https" does the work (frontend.https_action()).

The dialogs of Users and Groups come from GET /admin-tools/user/<id>/ (or
add/), {title, html, submit}; their POST answers {text, users_html,
groups_html} when it saved, else {error, errors: {field: [texts]}}. The
owner's account and the person's own cannot be deactivated or deleted here.
Users and Groups link to the admin pages, which edit every table.
"""
from django.conf import settings
from django.contrib.auth import get_user_model
from django.contrib.auth.models import Group
from django.core.exceptions import PermissionDenied
from django.http import JsonResponse
from django.shortcuts import render
from django.template.loader import render_to_string
from django.urls import reverse
from django.views.decorators.http import require_GET, require_http_methods, require_POST

from . import tls
from .actions import get_runner, new_action
from .auth import visible_jobs
from .dcf import LauncherSettings
from .frontend import https_status
from .forms import (
    PASSWORD_HELP, GroupForm, SettingsForm, UserAddForm, UserEditForm, saved_text,
)
from .models import GroupSettings, Profile, UserSettings
from .permissions import Rights
from .profile_views import profile_context
from .remote_views import remote_rows, token_rows
from .system import https_supported, owner_username
from .views import (
    admin_job_rows, ended_targets, jobs_and_sessions, profile_cell, stop_targets, submit_all,
)

OWNER_ONLY = "Only the owner uses this card of Settings."
NOTHING_RUNS = "Nothing is running."
NOTHING_ENDED = "Nothing has ended."
NOT_SAVED = "Not saved."
SETTINGS_FAILED = "The settings were not saved: {error}"
NO_USER = "There is no user {pk}."
NO_GROUP = "There is no group {pk}."
YOURSELF = "You cannot deactivate or delete your own account."
THE_OWNER = "The owner's account is always active, and stays."
VALUE_TEXT = "The value must be 0 or 1."
NOT_AN_ADDRESS = "{address} is not one of this computer's network IPv4 addresses."
HTTPS_REQUESTING = ("Requesting a certificate for {name} from {broker}; this takes up to two "
                    "minutes.")
HTTPS_UPDATING = "Pointing {name} at {address}."
HTTPS_OFF = "HTTPS is not available on this system."


def _error(text: str, status: int = 400, errors=None) -> JsonResponse:
    data = {"error": text}
    if errors is not None:
        data["errors"] = errors
    return JsonResponse(data, status=status)


def _owner(request) -> bool:
    return bool(request.user.is_superuser)


def owner_json(view):
    """`view` for the owner; {error} with 403 for anyone else."""
    def wrapped(request, *args, **kwargs):
        if not _owner(request):
            return _error(OWNER_ONLY, 403)
        return view(request, *args, **kwargs)
    wrapped.__name__ = view.__name__
    wrapped.__doc__ = view.__doc__
    return wrapped


# ---- the tables -------------------------------------------------------------------

def protected(request, person) -> str:
    """Why `person` cannot be deactivated or deleted here; "" when they can."""
    if person.pk == request.user.pk:
        return YOURSELF
    if person.username == owner_username():
        return THE_OWNER
    return ""


def _role(person) -> str:
    if person.username == owner_username():
        return "Owner"
    if person.is_superuser:
        return "Admin"
    return "Staff" if person.is_staff else ""


def user_rows(request) -> list[dict]:
    profiles = {row.path: row for row in Profile.objects.all()}
    defaults = dict(UserSettings.objects.values_list("user_id", "default_profile"))
    rows = []
    people = get_user_model().objects.order_by("username").prefetch_related("groups")
    for person in people:
        path = defaults.get(person.pk, "")
        rows.append({
            "pk": person.pk,
            "username": person.username,
            "name": person.get_full_name(),
            "groups": [group.name for group in person.groups.all()],
            "profile": profile_cell(path, profiles) if path else None,
            "role": _role(person),
            "active": person.is_active,
            "last_login": person.last_login,
            "protected": protected(request, person),
        })
    return rows


def group_rows() -> list[dict]:
    profiles = {row.path: row for row in Profile.objects.all()}
    own = {row.group_id: row for row in GroupSettings.objects.all()}
    rows = []
    for group in Group.objects.order_by("name").prefetch_related("user_set"):
        settings_row = own.get(group.pk)
        path = settings_row.profile if settings_row is not None else ""
        rows.append({
            "pk": group.pk,
            "name": group.name,
            "profile": profile_cell(path, profiles) if path else None,
            "enabled": settings_row.enabled if settings_row is not None else True,
            "members": sorted(person.username for person in group.user_set.all()),
        })
    return rows


def people_html(request) -> dict:
    """The tables of Users and Groups, to draw again after a change."""
    return {
        "users_html": render_to_string("launcher/_admin_users.html",
                                       {"user_rows": user_rows(request)}),
        "groups_html": render_to_string("launcher/_admin_groups.html",
                                        {"group_rows": group_rows()}),
    }


def _changed(request, text: str) -> JsonResponse:
    return JsonResponse({"text": text, **people_html(request)})


def _form_errors(form) -> JsonResponse:
    errors = {name: [str(text) for text in texts] for name, texts in form.errors.items()}
    return _error(NOT_SAVED, 400, errors)


# ---- the page ---------------------------------------------------------------------

@require_GET
def admin_tools_page(request):
    """Tools page: visible to every signed-in user.

    Every user manages their own Remote Servers and API Tokens; admin cards
    (RAVE Profile, Users, Groups, Jobs, Launcher settings & HTTPS) are built
    and shown only for superusers.
    """
    context = {
        "page": "tools",
        "remote_rows": remote_rows(request.user),
        "token_rows": token_rows(request.user),
    }
    if _owner(request):
        context.update(profile_context(request))
        context.update(
            user_rows=user_rows(request),
            group_rows=group_rows(),
            job_rows=admin_job_rows(list(visible_jobs(request.user)), request.user),
            form=SettingsForm(user=request.user),
            settings_path=LauncherSettings(settings.DATA_DIR).path,
            https=https_status() if https_supported() else None,
        )
    return render(request, "launcher/admin_tools.html", context)


# ---- Users ---------------------------------------------------------------------------

def _person(pk):
    return get_user_model().objects.filter(pk=pk).first()


def _rights_text(rights, item: str) -> str:
    if rights.run(item):
        return "sees, runs"
    return "sees" if rights.view(item) else "none"


def _dialog(title: str, template: str, context: dict, submit: str, url: str) -> JsonResponse:
    return JsonResponse({"title": title, "html": render_to_string(template, context),
                         "submit": submit, "url": url})


@require_http_methods(["GET", "POST"])
@owner_json
def user_add(request):
    """Add user: GET its dialog, POST the new account."""
    url = reverse("launcher:admin_user_add")
    if request.method == "GET":
        return _dialog("Add user", "launcher/_admin_user_form.html",
                       {"form": UserAddForm(), "adding": True, "password_help": PASSWORD_HELP},
                       "Add", url)
    form = UserAddForm(request.POST)
    if not form.is_valid():
        return _form_errors(form)
    person = form.save()
    return _changed(request, f"Added {person.username}.")


@require_http_methods(["GET", "POST"])
@owner_json
def user_edit(request, pk):
    """Edit of a user: GET its dialog, POST their groups, default profile and
    permissions."""
    person = _person(pk)
    if person is None:
        return _error(NO_USER.format(pk=pk), 404)
    url = reverse("launcher:admin_user", args=[person.pk])
    if request.method == "GET":
        rights = Rights(person)
        form = UserEditForm(person=person)
        rows = [{"item": item, "field": field, "now": _rights_text(rights, item)}
                for item, field in form.table_fields()]
        return _dialog(f"Edit {person.username}", "launcher/_admin_user_form.html",
                       {"form": form, "person": person, "table": rows, "adding": False},
                       "Save", url)
    form = UserEditForm(request.POST, person=person)
    if not form.is_valid():
        return _form_errors(form)
    form.save()
    return _changed(request, f"Saved {person.username}.")


@require_POST
@owner_json
def user_active(request, pk):
    """Deactivate (value 0) or Activate (value 1): an inactive person cannot
    sign in, and a page they have open signs them out."""
    person = _person(pk)
    if person is None:
        return _error(NO_USER.format(pk=pk), 404)
    value = request.POST.get("value", "")
    if value not in ("0", "1"):
        return _error(VALUE_TEXT)
    reason = protected(request, person)
    if reason:
        return _error(reason, 403)
    person.is_active = value == "1"
    person.save(update_fields=["is_active"])
    text = (f"{person.username} is active again." if person.is_active
            else f"{person.username} is inactive: they cannot sign in.")
    return _changed(request, text)


@require_POST
@owner_json
def user_delete(request, pk):
    """Delete user: their account, settings, permissions, actions and
    toasts. Their jobs and sessions stay, listed under the owner."""
    person = _person(pk)
    if person is None:
        return _error(NO_USER.format(pk=pk), 404)
    reason = protected(request, person)
    if reason:
        return _error(reason, 403)
    name = person.username
    person.delete()
    return _changed(request, f"Deleted {name}.")


# ---- Groups --------------------------------------------------------------------------

def _group_table(form) -> list[dict]:
    return [{"item": item, "field": field} for item, field in form.table_fields()]


@require_http_methods(["GET", "POST"])
@owner_json
def group_add(request):
    """Add group: GET its dialog, POST the new group."""
    url = reverse("launcher:admin_group_add")
    if request.method == "GET":
        form = GroupForm()
        return _dialog("Add group", "launcher/_admin_group_form.html",
                       {"form": form, "table": _group_table(form)}, "Add", url)
    form = GroupForm(request.POST)
    if not form.is_valid():
        return _form_errors(form)
    group = form.save()
    return _changed(request, f"Added the group {group.name}.")


@require_http_methods(["GET", "POST"])
@owner_json
def group_edit(request, pk):
    """Edit of a group: GET its dialog, POST its name, profile, switch,
    members and umasks."""
    group = Group.objects.filter(pk=pk).first()
    if group is None:
        return _error(NO_GROUP.format(pk=pk), 404)
    url = reverse("launcher:admin_group", args=[group.pk])
    if request.method == "GET":
        form = GroupForm(instance=group)
        return _dialog(f"Edit the group {group.name}", "launcher/_admin_group_form.html",
                       {"form": form, "table": _group_table(form)}, "Save", url)
    form = GroupForm(request.POST, instance=group)
    if not form.is_valid():
        return _form_errors(form)
    form.save()
    return _changed(request, f"Saved the group {group.name}.")


@require_POST
@owner_json
def group_enabled(request, pk):
    """Disable (value 0) or Enable (value 1) a group: the members of a
    disabled group cannot start RAVE sessions with it."""
    group = Group.objects.filter(pk=pk).first()
    if group is None:
        return _error(NO_GROUP.format(pk=pk), 404)
    value = request.POST.get("value", "")
    if value not in ("0", "1"):
        return _error(VALUE_TEXT)
    GroupSettings.objects.update_or_create(group=group, defaults={"enabled": value == "1"})
    text = (f"The group {group.name} is enabled." if value == "1"
            else f"The group {group.name} is disabled: its members cannot start RAVE "
                 "sessions with it.")
    return _changed(request, text)


@require_POST
@owner_json
def group_delete(request, pk):
    """Delete group: the group, its settings and umasks; its members stay."""
    group = Group.objects.filter(pk=pk).first()
    if group is None:
        return _error(NO_GROUP.format(pk=pk), 404)
    name = group.name
    group.delete()
    return _changed(request, f"Deleted the group {name}.")


# ---- Jobs: Stop all and Delete inactive ---------------------------------------------

@require_POST
@owner_json
def jobs_stop_all(request):
    """Stop all (the card Jobs): every job of every person that is queued,
    starts or runs, and the job of each session that runs or starts, by one
    `rave job stop --by=<owner> <job>...`; each session that runs or starts
    and that no job owns by `rave session stop <id>` (stop_targets() "all").
    A running install or update is not stopped: `rave job stop` says why (it
    needs --force). 202 {action, text}; 200 {text} when nothing runs."""
    ids, orphans = stop_targets(request.user, "all")
    if not ids and not orphans:
        return JsonResponse({"text": NOTHING_RUNS})
    pk = submit_all(request.user, "stop", "all-running",
                    ["job", "stop", f"--by={request.user.username}"], ids, orphans)
    return JsonResponse({"action": pk, "text": f"Stopping {jobs_and_sessions(ids, orphans)}..."},
                        status=202)


@require_POST
@owner_json
def jobs_delete_inactive(request):
    """Delete inactive (the card Jobs): every job of every person that has
    ended (done, failed or stopped), by one `rave job delete <job>...`, which
    deletes a session job with its session's folder and log; each session
    that no job owns and that neither runs nor starts by `rave session delete
    <id>` (ended_targets()). `rave` refuses any that became active since. 202
    {action, text}; 200 {text} when nothing has ended."""
    ids, orphans = ended_targets(request.user)
    if not ids and not orphans:
        return JsonResponse({"text": NOTHING_ENDED})
    pk = submit_all(request.user, "delete", "all-inactive", ["job", "delete"], ids, orphans)
    return JsonResponse({"action": pk, "text": f"Deleting {jobs_and_sessions(ids, orphans)}..."},
                        status=202)


# ---- Launcher settings -------------------------------------------------------------

@require_POST
@owner_json
def settings_save(request):
    """Save of the card Launcher settings: {text} when saved; else {error,
    errors: {field: [texts]}} and nothing is written."""
    form = SettingsForm(request.POST, user=request.user)
    if form.is_valid():
        try:
            form.save()
        except (ValueError, OSError) as error:
            return _error(SETTINGS_FAILED.format(error=error), 400, {})
        return JsonResponse({"text": saved_text()})
    return _form_errors(form)


# ---- HTTPS (in the card Launcher settings) ------------------------------------------

@require_GET
@owner_json
def https_view(request):
    """HTTPS's part of the card (html), the body of its dialog (dialog), and
    whether there is a certificate that can be served (valid)."""
    if not https_supported():
        return _error(HTTPS_OFF, 404)
    status = https_status()
    return JsonResponse({
        "html": render_to_string("launcher/_https_status.html", {"https": status}),
        "dialog": render_to_string("launcher/_https_dialog.html", {"https": status}),
        "valid": status["valid_until"] is not None,
    })


def _https_action(request, verb: str, text: str) -> JsonResponse:
    address = request.POST.get("address", "").strip()
    if address not in tls.network_addresses():
        return _error(NOT_AN_ADDRESS.format(address=address or "No address"))
    action = new_action(request.user, "https", "https", [verb, address])
    get_runner().submit(action)
    return JsonResponse({"action": action.pk, "text": text}, status=202)


@require_POST
@owner_json
def https_request(request):
    """Request of the HTTPS dialog: a new key and certificate for the
    address (one of this computer's network IPv4 addresses)."""
    if not https_supported():
        return _error(HTTPS_OFF, 404)
    status = https_status()
    return _https_action(request, "request",
                         HTTPS_REQUESTING.format(name=status["name"], broker=status["broker"]))


@require_POST
@owner_json
def https_update_ip(request):
    """Update address of the HTTPS dialog: point the name at the address."""
    if not https_supported():
        return _error(HTTPS_OFF, 404)
    name = tls.load_identity(settings.DATA_DIR).name
    address = request.POST.get("address", "").strip()
    return _https_action(request, "update-ip", HTTPS_UPDATING.format(name=name, address=address))
