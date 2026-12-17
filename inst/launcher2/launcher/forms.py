"""The form of the card Launcher settings (Configuration): the fields of
settings.dcf but SecretKey, and, for a superuser, their default profile. A
person who is not a superuser never gets that field, even when the admin
pages let them change the settings: allowed_profile() starts their sessions
with their default profile."""
from django import forms
from django.conf import settings

from .admin import profile_choices
from .dcf import LauncherSettings
from .models import UserSettings

SAVED = "Saved. Host, Port, AllowedHosts, Threads and Debug take effect after a restart."

HELP = {
    "Name": "The title of the pages.",
    "Host": ("Where the launcher listens: 127.0.0.1 for this Mac only, 0.0.0.0 for other "
             "computers too."),
    "Port": "Empty: a free port, picked at the next start and kept here.",
    "AllowedHosts": ("More host names people reach the launcher at, separated by commas, or *. "
                     "127.0.0.1, localhost, this Mac's addresses and its host name are always "
                     "allowed; this Mac's addresses are read when the launcher starts, so "
                     "restart it after a network change."),
    "Threads": "How many requests the launcher answers at the same time, from 1 to 64.",
    "SessionMaxDays": ("RAVE sessions older than this many days are stopped at the sweep "
                       "(every 10 minutes); 0 for never."),
    "LogKeepDays": ("The folders of jobs that ended more than this many days ago are deleted "
                    "at the sweep; 0 for never."),
    "OpenBrowser": "Open this page in the browser when the launcher starts.",
    "Debug": "Django's error pages with details. Keep it no unless you are fixing the launcher.",
}

YES_NO = ("OpenBrowser", "Debug")


class SettingsForm(forms.Form):
    """settings.dcf's fields (named as in the file) and `default_profile`.

    The fields start with what the file holds (LauncherSettings.fields), so
    a value the launcher does not use shows, and Save names its problem. A
    field's errors are LauncherSettings.problems()'s texts.
    """

    def __init__(self, *args, user=None, **kwargs):
        self.user = user
        current = LauncherSettings(settings.DATA_DIR).load().fields
        own = UserSettings.objects.filter(user=user).first() if user is not None else None
        default_profile = own.default_profile if own is not None else ""
        kwargs.setdefault("initial", {**current, "default_profile": default_profile})
        super().__init__(*args, **kwargs)
        for name in LauncherSettings.DEFAULTS:
            if name in YES_NO:
                text = current[name].lower()
                choices = [("yes", "yes"), ("no", "no")]
                if text not in ("yes", "no"):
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
                help_text="New session, Profile and Configuration choose this profile first.",
                widget=forms.Select(attrs={"class": "form-select"}))

    def clean(self):
        cleaned = super().clean()
        checker = LauncherSettings(settings.DATA_DIR)
        for name in LauncherSettings.DEFAULTS:
            # a value Django refused already (a null character) is not checked
            if name in cleaned:
                for text in checker.problems({name: cleaned[name]}):
                    self.add_error(name, text)
        return cleaned

    def changes(self) -> dict[str, str]:
        """The values of settings.dcf's fields, as update() takes them."""
        return {name: self.cleaned_data[name] for name in LauncherSettings.DEFAULTS}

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
