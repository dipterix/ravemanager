"""The admin pages: people and groups with their launcher settings and
permissions, the items' permissions, and read-only views of what `rave`
reports."""
import re

from django import forms
from django.contrib import admin
from django.contrib.auth import get_user_model
from django.contrib.auth.admin import GroupAdmin, UserAdmin
from django.contrib.auth.models import Group

from .models import (
    Action,
    Comment,
    CommentArchive,
    GroupPermission,
    GroupSettings,
    ItemPermission,
    Job,
    Profile,
    Session,
    Toast,
    UserPermission,
    UserSettings,
)
from .permissions import ITEMS, mode_text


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


# ---- permissions (launcher.permissions) --------------------------------------

MODE_HELP = {
    "mode": "Octal, as in 0755: owner, group and other digits; r=4 see, w=2 change, x=1 run.",
    "umask": "Octal, as in 0022: the bits this group takes away from its members.",
}


def item_choices(current: str = "") -> list[tuple[str, str]]:
    choices = [(key, f"{key}: {item.label}") for key, item in ITEMS.items()]
    if current and current not in ITEMS:
        choices.append((current, f"{current} (not an item)"))
    return choices


class OctalField(forms.CharField):
    """A mode typed and shown as octal text (0755 or 755), kept as a number."""

    def prepare_value(self, value):
        if isinstance(value, int):
            return mode_text(value)
        return value

    def to_python(self, value):
        text = (super().to_python(value) or "").strip()
        if not re.fullmatch(r"0?[0-7]{3}", text):
            raise forms.ValidationError("Type three octal digits, as in 0755.")
        return int(text, 8)


class PermissionForm(forms.ModelForm):
    """The item as a choice among ITEMS, the mode (or umask) as octal text."""

    def __init__(self, *args, **kwargs):
        super().__init__(*args, **kwargs)
        current = getattr(self.instance, "item", "") or ""
        self.fields["item"] = forms.ChoiceField(choices=item_choices(current))
        for name, help_text in MODE_HELP.items():
            if name in self.fields:
                field = self.fields[name]
                self.fields[name] = OctalField(label=field.label, help_text=help_text,
                                               initial=field.initial)


class ItemPermissionForm(PermissionForm):
    class Meta:
        model = ItemPermission
        fields = ["item", "owner", "group", "mode"]


class UserPermissionForm(PermissionForm):
    class Meta:
        model = UserPermission
        fields = ["item", "mode"]


class GroupPermissionForm(PermissionForm):
    class Meta:
        model = GroupPermission
        fields = ["item", "umask"]


class UserPermissionInline(admin.TabularInline):
    model = UserPermission
    form = UserPermissionForm
    extra = 0


class GroupPermissionInline(admin.TabularInline):
    model = GroupPermission
    form = GroupPermissionForm
    extra = 0


@admin.register(ItemPermission)
class ItemPermissionAdmin(admin.ModelAdmin):
    form = ItemPermissionForm
    list_display = ["item", "owner", "group", "octal_mode"]

    @admin.display(description="mode", ordering="mode")
    def octal_mode(self, obj):
        return mode_text(obj.mode)


User = get_user_model()
admin.site.unregister(User)
admin.site.unregister(Group)


@admin.register(User)
class LauncherUserAdmin(UserAdmin):
    inlines = [UserSettingsInline, UserPermissionInline]


@admin.register(Group)
class LauncherGroupAdmin(GroupAdmin):
    inlines = [GroupSettingsInline, GroupPermissionInline]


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
    list_display = ["id", "status", "host", "port", "job", "user", "group", "created"]
    list_filter = ["status"]


@admin.register(Toast)
class ToastAdmin(ReadOnlyAdmin):
    list_display = ["created", "user", "level", "text", "job"]


@admin.register(Action)
class ActionAdmin(ReadOnlyAdmin):
    list_display = ["created", "user", "kind", "target", "status", "finished"]


@admin.register(Comment)
class CommentAdmin(ReadOnlyAdmin):
    list_display = ["created_at", "source", "session_id", "comment_id", "author", "user", "group",
                    "subject", "module_id"]
    list_filter = ["source"]


@admin.register(CommentArchive)
class CommentArchiveAdmin(ReadOnlyAdmin):
    list_display = ["created", "user", "comment"]
