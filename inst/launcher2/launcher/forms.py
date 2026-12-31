"""The forms of Admin Tools.

SettingsForm, the card Launcher settings: the fields of settings.dcf but
SecretKey, and the owner's default profile. UserAddForm, UserEditForm and
GroupForm, the dialogs of the cards Users and Groups: a person's groups,
default profile and permissions (launcher.permissions), a group's profile,
switch, members and umasks. A mode or umask field is octal text, empty for
the default (no row).
"""
from django import forms
from django.conf import settings
from django.contrib.auth import get_user_model
from django.contrib.auth.forms import UserCreationForm
from django.contrib.auth.models import Group

from .admin import OctalField, profile_choices
from .dcf import SESSION_LIMIT_ACTIONS, LauncherSettings
from .models import GroupPermission, GroupSettings, UserPermission, UserSettings
from .permissions import GROUP_UMASK, ITEMS, USER_MODE, mode_text
from .system import https_supported

SAVED = ("Saved. Host, Port, AllowedHosts, Threads, Debug, HTTPS: no, HttpsPort and "
         "HttpsPrefix take effect after a restart.")
# where the launcher serves no HTTPS
SAVED_HTTP = "Saved. Host, Port, AllowedHosts, Threads and Debug take effect after a restart."
SAME_PORTS = "HttpsPort must not be the same as Port."

HELP = {
    "Name": "The title of the pages.",
    "Host": ("Where the launcher listens: 127.0.0.1 for this computer only, 0.0.0.0 for other "
             "computers too."),
    "Port": "Empty: a free port, picked at the next start and kept here.",
    "AllowedHosts": ("More host names people reach the launcher at, separated by commas, or *. "
                     "127.0.0.1, localhost, this computer's addresses and its host name are always "
                     "allowed; this computer's addresses are read when the launcher starts, so "
                     "restart it after a network change."),
    "Threads": "How many requests the launcher answers at the same time, from 1 to 64.",
    "SessionMaxDays": ("RAVE sessions older than this many days are stopped at the sweep "
                       "(every 10 minutes); 0 for never."),
    "SessionLimit": ("How many RAVE sessions each person may have at a time; 0 for no limit. "
                     "It applies from the next start, without a restart."),
    "SessionLimitAction": ("What a start beyond SessionLimit does: stop-oldest starts the new "
                           "session, then stops that person's sessions with the earliest launch "
                           "time; refuse refuses the new session. It applies from the next "
                           "start, without a restart."),
    "LogKeepDays": ("The folders of jobs that ended more than this many days ago are deleted "
                    "at the sweep; 0 for never."),
    "OpenBrowser": "Open this page in the browser when the launcher starts.",
    "Debug": "Django's error pages with details. Keep it no unless you are fixing the launcher.",
    "HTTPS": ("Serve the launcher and RAVE sessions over HTTPS with a certificate from "
              "CertBroker (see HTTPS below). Off by default: some browsers with Secure DNS "
              "(such as Firefox) block private-network DNS names."),
    "HttpsPort": ("The port of HTTPS: 443 (omits the port from the URL; requires Host 0.0.0.0 "
                  "or :: on macOS) or 1024 to 65535; not Port."),
    "HttpsPrefix": ("Prefix before the 8-character instance ID in the HTTPS name (default: lab). "
                    "Use lowercase letters (a-z), digits (0-9) and hyphens (-); underscores are "
                    "not allowed in HTTPS certificates. After changing it, request a new "
                    "certificate and restart."),
    "CertBroker": ("Where certificates are requested (first launch checks "
                   "https://cert.rave.wiki/health with a 10 s timeout and falls back to "
                   "https://cert.dipterix.org). The private key never leaves this computer; "
                   "the name and this computer's address become public in DNS."),
}

# The fields that are a list to choose from, with their choices
CHOICES = {
    "OpenBrowser": ("yes", "no"),
    "Debug": ("yes", "no"),
    "HTTPS": ("yes", "no"),
    "SessionLimitAction": SESSION_LIMIT_ACTIONS,
}
# HTTPS's fields: they do nothing where the launcher serves no HTTPS
HTTPS_FIELDS = ("HTTPS", "HttpsPort", "HttpsPrefix", "CertBroker")


# NOTE: OS-specific
def setting_names() -> list[str]:
    """The fields of settings.dcf that the card shows and saves; the file's
    other fields stay as they are."""
    return [name for name in LauncherSettings.DEFAULTS
            if name not in HTTPS_FIELDS or https_supported()]


# NOTE: OS-specific
def saved_text() -> str:
    """What Save of the card says."""
    return SAVED if https_supported() else SAVED_HTTP


class SettingsForm(forms.Form):
    """settings.dcf's fields (setting_names(), named as in the file) and
    `default_profile`.

    The fields start with what the file holds (LauncherSettings.fields), so
    a value the launcher does not use shows, and Save names its problem (a
    list of CHOICES offers that value too). A field's errors are
    LauncherSettings.problems()'s texts.
    """

    def __init__(self, *args, user=None, **kwargs):
        self.user = user
        current = LauncherSettings(settings.DATA_DIR).load().fields
        own = UserSettings.objects.filter(user=user).first() if user is not None else None
        default_profile = own.default_profile if own is not None else ""
        kwargs.setdefault("initial", {**current, "default_profile": default_profile})
        super().__init__(*args, **kwargs)
        for name in setting_names():
            if name in CHOICES:
                text = current[name].lower()
                choices = [(choice, choice) for choice in CHOICES[name]]
                if text not in CHOICES[name]:
                    choices.append((current[name], current[name]))
                else:
                    self.initial[name] = text
                widget = forms.Select(choices=choices, attrs={"class": "form-select"})
            else:
                widget = forms.TextInput(attrs={"class": "form-control"})
            # required=False: an empty value gets problems()'s text, not Django's
            self.fields[name] = forms.CharField(
                label=name, required=False, help_text=HELP[name], widget=widget)
        if user is not None and user.is_superuser:
            self.fields["default_profile"] = forms.ChoiceField(
                label="Default profile", required=False, choices=profile_choices(default_profile),
                help_text=("New session, the card RAVE Profile and the Profile page choose this "
                           "profile first."),
                widget=forms.Select(attrs={"class": "form-select"}))

    def clean(self):
        cleaned = super().clean()
        checker = LauncherSettings(settings.DATA_DIR)
        for name in setting_names():
            # a value Django refused already (a null character) is not checked
            if name in cleaned:
                for text in checker.problems({name: cleaned[name]}):
                    self.add_error(name, text)
        port, https_port = cleaned.get("Port", "").strip(), cleaned.get("HttpsPort", "").strip()
        if port and port == https_port and "HttpsPort" not in self.errors:
            self.add_error("HttpsPort", SAME_PORTS)
        return cleaned

    def changes(self) -> dict[str, str]:
        """The values of settings.dcf's fields, as update() takes them."""
        return {name: self.cleaned_data[name] for name in setting_names()}

    def save(self) -> None:
        """Write settings.dcf of settings.DATA_DIR (read now) through
        LauncherSettings.update(), then the user's default profile.

        update() raises ValueError (its problems, one per line) or OSError,
        and then nothing is saved.
        """
        LauncherSettings(settings.DATA_DIR).update(self.changes())
        if "default_profile" in self.fields:
            UserSettings.objects.update_or_create(
                user=self.user, defaults={"default_profile": self.cleaned_data["default_profile"]})


# ---- Users and Groups (Admin Tools) -------------------------------------------------

GROUPS_HELP = ("A person starts RAVE sessions only while in an enabled group: with their "
               "default profile, else with the profile of their first enabled group.")
DEFAULT_PROFILE_HELP = "Their RAVE sessions start with this profile, not their group's."
MODES_HELP = ("What the person may have on each item, as three octal digits for the item's "
              "owner, group and other people: 4 see, 2 change, 1 run. Empty: {default}.")
ADMIN_MODES = "An admin may do everything: these apply only if they stop being one."
UMASKS_HELP = ("What the group takes away from its members on each item, as three octal "
               "digits: 4 see, 2 change, 1 run. Empty: {default}.")
PASSWORD_HELP = ("Type it twice: at least 8 characters, not all digits, not a common password "
                 "and not like the name.")
GROUP_PROFILE_HELP = "Its members start RAVE sessions with this profile."
ENABLED_HELP = "Members of a group that is not enabled cannot start RAVE sessions with it."
MEMBERS_HELP = "The people in this group."


class ModeField(OctalField):
    """Octal text as in 0755, or nothing for the default (None)."""

    def to_python(self, value):
        if value is None or not str(value).strip():
            return None
        return super().to_python(value)


def item_field_name(prefix: str, item: str) -> str:
    """The field of `item` in a table of modes: <prefix>_<item, its dots as _>."""
    return f"{prefix}_{item.replace('.', '_')}"


class ItemTable:
    """A mode (or umask) field per item of ITEMS, named item_field_name()."""

    table_prefix = "mode"
    table_default = USER_MODE

    def add_table(self, current: dict) -> None:
        for item, spec in ITEMS.items():
            name = item_field_name(self.table_prefix, item)
            self.fields[name] = ModeField(
                label=spec.label, required=False,
                widget=forms.TextInput(attrs={
                    "class": "form-control form-control-sm launcher-mode-input",
                    "placeholder": mode_text(self.table_default), "autocomplete": "off",
                    "spellcheck": "false", "inputmode": "numeric"}))
            if item in current:
                self.initial[name] = mode_text(current[item])

    def table_fields(self) -> list:
        """(item, bound field) of each item, in ITEMS' order."""
        return [(item, self[item_field_name(self.table_prefix, item)]) for item in ITEMS]

    def save_table(self, model, owner: dict, value_name: str) -> None:
        """One row of `model` per item with a value; none for an empty one."""
        for item in ITEMS:
            value = self.cleaned_data[item_field_name(self.table_prefix, item)]
            rows = model.objects.filter(item=item, **owner)
            if value is None:
                rows.delete()
            else:
                model.objects.update_or_create(item=item, **owner, defaults={value_name: value})


def _groups_field() -> forms.Field:
    return forms.ModelMultipleChoiceField(
        queryset=Group.objects.order_by("name"), required=False, label="Groups",
        help_text=GROUPS_HELP,
        widget=forms.CheckboxSelectMultiple(attrs={"class": "form-check-input"}))


def _profile_field(current: str, label: str, help_text: str) -> forms.Field:
    return forms.ChoiceField(
        label=label, required=False, choices=profile_choices(current), help_text=help_text,
        widget=forms.Select(attrs={"class": "form-select"}))


def _save_default_profile(user, path: str) -> None:
    """The person's default profile; their row goes when it is empty."""
    if path:
        UserSettings.objects.update_or_create(user=user, defaults={"default_profile": path})
    else:
        UserSettings.objects.filter(user=user).delete()


class UserAddForm(UserCreationForm):
    """Add user: a name, a password typed twice (Django's password rules),
    groups and a default profile. Not an admin: the admin pages make one."""

    def __init__(self, *args, **kwargs):
        kwargs.setdefault("auto_id", "launcher_admin_%s")
        super().__init__(*args, **kwargs)
        for name in ("username", "password1", "password2"):
            self.fields[name].widget.attrs.update(
                {"class": "form-control", "autocomplete": "off" if name == "username"
                 else "new-password", "spellcheck": "false"})
        self.fields["groups"] = _groups_field()
        self.fields["default_profile"] = _profile_field("", "Default profile",
                                                        DEFAULT_PROFILE_HELP)

    def save(self, commit=True):
        user = super().save(commit=True)
        user.groups.set(self.cleaned_data["groups"])
        _save_default_profile(user, self.cleaned_data["default_profile"])
        return user


class UserEditForm(ItemTable, forms.Form):
    """Edit of a user: their groups, default profile and permissions."""

    def __init__(self, *args, person, **kwargs):
        self.person = person
        own = UserSettings.objects.filter(user=person).first()
        current = own.default_profile if own is not None else ""
        kwargs.setdefault("auto_id", "launcher_admin_%s")
        kwargs.setdefault("initial", {"groups": list(person.groups.all()),
                                      "default_profile": current})
        super().__init__(*args, **kwargs)
        self.fields["groups"] = _groups_field()
        self.fields["default_profile"] = _profile_field(current, "Default profile",
                                                        DEFAULT_PROFILE_HELP)
        self.add_table({row.item: row.mode for row in UserPermission.objects.filter(user=person)})

    def table_help(self) -> str:
        text = MODES_HELP.format(default=mode_text(USER_MODE))
        return f"{text} {ADMIN_MODES}" if self.person.is_superuser else text

    def save(self) -> None:
        self.person.groups.set(self.cleaned_data["groups"])
        _save_default_profile(self.person, self.cleaned_data["default_profile"])
        self.save_table(UserPermission, {"user": self.person}, "mode")


class GroupForm(ItemTable, forms.ModelForm):
    """Add group, and edit of a group: its name, profile, switch, members and
    umasks."""

    table_prefix = "umask"
    table_default = GROUP_UMASK

    class Meta:
        model = Group
        fields = ["name"]

    def __init__(self, *args, **kwargs):
        kwargs.setdefault("auto_id", "launcher_admin_%s")
        super().__init__(*args, **kwargs)
        group = self.instance
        known = group.pk is not None
        own = GroupSettings.objects.filter(group=group).first() if known else None
        current = own.profile if own is not None else ""
        self.fields["name"].widget.attrs.update(
            {"class": "form-control", "autocomplete": "off", "spellcheck": "false"})
        self.fields["profile"] = _profile_field(current, "Profile", GROUP_PROFILE_HELP)
        self.fields["enabled"] = forms.BooleanField(
            label="Enabled", required=False, help_text=ENABLED_HELP,
            widget=forms.CheckboxInput(attrs={"class": "form-check-input"}))
        self.fields["members"] = forms.ModelMultipleChoiceField(
            queryset=get_user_model().objects.order_by("username"), required=False,
            label="Members", help_text=MEMBERS_HELP,
            widget=forms.CheckboxSelectMultiple(attrs={"class": "form-check-input"}))
        self.initial.setdefault("profile", current)
        self.initial.setdefault("enabled", own.enabled if own is not None else True)
        self.initial.setdefault("members", list(group.user_set.all()) if known else [])
        self.add_table({row.item: row.umask for row in GroupPermission.objects.filter(group=group)}
                       if known else {})

    def table_help(self) -> str:
        return UMASKS_HELP.format(default=mode_text(GROUP_UMASK))

    def save(self, commit=True):
        group = super().save(commit=True)
        GroupSettings.objects.update_or_create(
            group=group, defaults={"profile": self.cleaned_data["profile"],
                                   "enabled": self.cleaned_data["enabled"]})
        group.user_set.set(self.cleaned_data["members"])
        self.save_table(GroupPermission, {"group": group}, "umask")
        return group
