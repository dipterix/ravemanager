"""The admin pages: people and groups with their launcher settings, other
launchers, and read-only views of what `rave` reports."""
from django import forms
from django.contrib import admin
from django.contrib.auth import get_user_model
from django.contrib.auth.admin import GroupAdmin, UserAdmin
from django.contrib.auth.models import Group

from .models import (
    Action,
    GroupSettings,
    Job,
    OtherLauncher,
    Profile,
    Session,
    Toast,
    UserSettings,
)


def profile_choices(current: str = "") -> list[tuple[str, str]]:
    """The Profile rows' paths labelled by their label, plus `current` when
    it is not one of them."""
    choices = [("", "---------")]
    paths = set()
    for profile in Profile.objects.order_by("position", "path"):
        choices.append((profile.path, profile.label or profile.path))
        paths.add(profile.path)
    if current and current not in paths:
        choices.append((current, f"{current} (not listed)"))
    return choices


class ProfileChoiceForm(forms.ModelForm):
    """A model form whose profile field is a choice among profile_choices()."""

    profile_field = "profile"

    def __init__(self, *args, **kwargs):
        super().__init__(*args, **kwargs)
        name = self.profile_field
        field = self.fields[name]
        current = getattr(self.instance, name, "") or ""
        self.fields[name] = forms.ChoiceField(
            choices=profile_choices(current),
            required=False,
            label=field.label,
            help_text=field.help_text,
        )


class GroupSettingsForm(ProfileChoiceForm):
    class Meta:
        model = GroupSettings
        fields = ["profile", "enabled"]

    def has_changed(self):
        # a group's settings are saved with the group even when left as they
        # are, so what the page shows (Enabled) is what is kept
        return self.instance._state.adding or super().has_changed()


class UserSettingsForm(ProfileChoiceForm):
    profile_field = "default_profile"

    class Meta:
        model = UserSettings
        fields = ["default_profile"]


class GroupSettingsInline(admin.StackedInline):
    model = GroupSettings
    form = GroupSettingsForm
    can_delete = False


class UserSettingsInline(admin.StackedInline):
    model = UserSettings
    form = UserSettingsForm
    can_delete = False


User = get_user_model()
admin.site.unregister(User)
admin.site.unregister(Group)


@admin.register(User)
class LauncherUserAdmin(UserAdmin):
    inlines = [UserSettingsInline]


@admin.register(Group)
class LauncherGroupAdmin(GroupAdmin):
    inlines = [GroupSettingsInline]


@admin.register(OtherLauncher)
class OtherLauncherAdmin(admin.ModelAdmin):
    list_display = ["name", "url", "note", "order"]


class ReadOnlyAdmin(admin.ModelAdmin):
    """Rows the launcher writes itself: seen, never added, changed or deleted."""

    def has_add_permission(self, request):
        return False

    def has_change_permission(self, request, obj=None):
        return False

    def has_delete_permission(self, request, obj=None):
        return False


@admin.register(Profile)
class ProfileAdmin(ReadOnlyAdmin):
    list_display = ["name", "kind", "label", "path", "writable", "position"]


@admin.register(Job)
class JobAdmin(ReadOnlyAdmin):
    list_display = ["job", "type", "title", "status", "owner", "user", "created"]
    list_filter = ["type", "status"]


@admin.register(Session)
class SessionAdmin(ReadOnlyAdmin):
    list_display = ["id", "status", "host", "port", "job", "user", "created"]
    list_filter = ["status"]


@admin.register(Toast)
class ToastAdmin(ReadOnlyAdmin):
    list_display = ["created", "user", "level", "text", "job"]


@admin.register(Action)
class ActionAdmin(ReadOnlyAdmin):
    list_display = ["created", "user", "kind", "target", "status", "finished"]
