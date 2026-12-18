"""Who a request is.

A request from this Mac (127.0.0.1, ::1, also as ::ffff:127.0.0.1, or one of
this Mac's addresses) is the owner: a superuser named after the macOS
account, unless its session signed in as someone else (Switch user, in the
status bar). Everyone else signs in through Django's login.
"""
import os
import pwd

from django.contrib.auth import get_user_model
from django.contrib.auth.hashers import make_password

from .models import GroupSettings, Job, Profile, Session, UserSettings
from .net import local_addresses, normal_address


def owner_username() -> str:
    """The name of the macOS account that runs the launcher."""
    return pwd.getpwuid(os.getuid()).pw_name


# the flags the owner always has: unticked in the admin, they are set again
OWNER_FLAGS = ("is_superuser", "is_staff", "is_active")


def owner_user():
    """The owner's User: made on first use as a superuser and staff, with an
    unusable password. An existing one whose OWNER_FLAGS were unticked (in
    the admin) gets them back in one save; otherwise it is given as it is,
    with no write."""
    user, _ = get_user_model().objects.get_or_create(
        username=owner_username(),
        defaults={"is_superuser": True, "is_staff": True, "password": make_password(None)},
    )
    unticked = [flag for flag in OWNER_FLAGS if not getattr(user, flag)]
    if unticked:
        for flag in unticked:
            setattr(user, flag, True)
        user.save(update_fields=unticked)
    return user


def is_local(request) -> bool:
    """Whether the request comes from this Mac."""
    return normal_address(request.META.get("REMOTE_ADDR", "")) in local_addresses()


def switched(request) -> bool:
    """Whether the session of a request signed in as someone other than the
    owner (an inactive account's session signs in as nobody)."""
    person = getattr(request, "user", None)
    return bool(person is not None and person.is_authenticated
                and person.get_username() != owner_username())


class LocalOwnerMiddleware:
    """After AuthenticationMiddleware: a request from this Mac is the owner
    (no session cookie needed), unless its session switched to another
    person (switched()). Every request gets `launcher_local`."""

    def __init__(self, get_response):
        self.get_response = get_response

    def __call__(self, request):
        request.launcher_local = is_local(request)
        if request.launcher_local and not switched(request):
            user = owner_user()
            request.user = user

            async def auser():
                return user

            request.auser = auser
        return self.get_response(request)


def allowed_profile(user) -> str | None:
    """The profile a person who is not a superuser starts sessions with.

    None without an enabled group (a group whose GroupSettings say enabled);
    else the person's default profile when set; else the profile of their
    first enabled group by name, None when it is empty. Superusers choose
    any profile: the pages do not ask this for them.
    """
    groups = GroupSettings.objects.filter(group__user=user, enabled=True)
    first = groups.order_by("group__name").first()
    if first is None:
        return None
    own = UserSettings.objects.filter(user=user).first()
    if own is not None and own.default_profile:
        return own.default_profile
    return first.profile or None


def _profile_slug(profile: Profile) -> str:
    """Safe display/lookup identifier for a Profile without exposing its path."""
    if profile.name:
        return profile.name
    base = os.path.basename(profile.path or "")
    if base.lower().endswith(".dcf"):
        base = base[:-4]
    return base or f"profile-{profile.pk}"


def allowed_profiles(user) -> list[Profile]:
    """Ordered Profile rows `user` is allowed to start RAVE sessions with.

    Superusers may use every listed Profile. Other active users must belong to
    at least one enabled group and may use their default profile (when set and
    listed) plus the profiles of their enabled groups.
    """
    if not getattr(user, "is_authenticated", False) or not getattr(user, "is_active", True):
        return []
    all_rows = list(Profile.objects.all())
    if user.is_superuser:
        return all_rows
    groups = list(GroupSettings.objects.filter(group__user=user, enabled=True).order_by("group__name"))
    if not groups:
        return []
    by_path = {row.path: row for row in all_rows}
    ordered_paths: list[str] = []
    own = UserSettings.objects.filter(user=user).first()
    if own is not None and own.default_profile and own.default_profile in by_path:
        ordered_paths.append(own.default_profile)
    for gs in groups:
        if gs.profile and gs.profile in by_path and gs.profile not in ordered_paths:
            ordered_paths.append(gs.profile)
    return [by_path[p] for p in ordered_paths]


def default_profile_for(user) -> str | None:
    """The server-selected default profile path for `user`, or None if `user`
    cannot start RAVE sessions."""
    if not getattr(user, "is_authenticated", False) or not getattr(user, "is_active", True):
        return None
    if user.is_superuser:
        own = UserSettings.objects.filter(user=user).first()
        if own is not None and own.default_profile:
            if Profile.objects.filter(path=own.default_profile).exists():
                return own.default_profile
        first = Profile.objects.first()
        return first.path if first is not None else None
    return allowed_profile(user)


def public_profiles(user) -> list[dict]:
    """Safe list of profiles available to `user` for remote clients.

    Exposes only `name`, `label`, and `default`—never filesystem paths or
    internal profile details.
    """
    rows = allowed_profiles(user)
    default_path = default_profile_for(user)
    slugs = [_profile_slug(row) for row in rows]
    counts: dict[str, int] = {}
    for slug in slugs:
        counts[slug] = counts.get(slug, 0) + 1
    out = []
    for row, slug in zip(rows, slugs):
        name = f"{row.kind}/{slug}" if counts[slug] > 1 and row.kind else slug
        out.append({
            "name": name,
            "label": row.label or slug,
            "default": bool(default_path and row.path == default_path),
        })
    return out


def resolve_allowed_profile(user, wanted: str = "") -> str | None:
    """Resolve a remote client's profile choice (`name` or `label`, or empty
    for the server default) to its server-side path among `user`'s allowed
    profiles. Returns None if `user` cannot start sessions or `wanted` is not
    allowed."""
    wanted = (wanted or "").strip()
    if not wanted:
        return default_profile_for(user)
    rows = allowed_profiles(user)
    public = public_profiles(user)
    for row, item in zip(rows, public):
        if wanted in (item["name"], item["label"]):
            return row.path
    return None


def visible_jobs(user):
    """Every Job row for a superuser; else the user's own."""
    rows = Job.objects.all()
    if not user.is_authenticated:
        return rows.none()
    return rows if user.is_superuser else rows.filter(user=user)


def visible_sessions(user):
    """Every Session row for a superuser; else the user's own."""
    rows = Session.objects.all()
    if not user.is_authenticated:
        return rows.none()
    return rows if user.is_superuser else rows.filter(user=user)
