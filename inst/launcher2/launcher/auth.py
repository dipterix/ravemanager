"""Who a request is.

A request from this Mac (127.0.0.1, ::1, also as ::ffff:127.0.0.1, or one of
this Mac's addresses) is the owner: a superuser named after the macOS
account, unless its session signed in as someone else (Switch user, in the
status bar). Everyone else signs in through Django's login.
"""
import os

from django.contrib.auth import get_user_model
from django.contrib.auth.hashers import make_password
from django.contrib.auth.models import Group
from django.db.models import Q

from .models import Comment, GroupSettings, Job, Profile, Session, UserSettings
from .net import local_addresses, normal_address
from .system import owner_username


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


def _match_profile(path: str, all_rows: list[Profile]) -> Profile | None:
    """Find the Profile matching `path` by exact string or resolved realpath."""
    wanted = (path or "").strip()
    if not wanted:
        return None
    for row in all_rows:
        if row.path == wanted:
            return row
    real = os.path.realpath(wanted)
    for row in all_rows:
        if row.path and os.path.realpath(row.path) == real:
            return row
    return None


def launcher_default_profile(all_rows: list[Profile] | None = None) -> str | None:
    """The host's launcher-settings default profile path: the owner account's
    UserSettings.default_profile when set and listed, else the first listed
    Profile (or None when no Profile exists)."""
    rows = list(Profile.objects.all()) if all_rows is None else all_rows
    if not rows:
        return None
    own = UserSettings.objects.filter(user__username=owner_username()).first()
    if own is not None and own.default_profile:
        matched = _match_profile(own.default_profile, rows)
        if matched is not None:
            return matched.path
    return rows[0].path


def _enabled_user_groups(user) -> list[GroupSettings]:
    return list(
        GroupSettings.objects.filter(group__user=user, enabled=True).order_by("group__name")
    )


def default_profile_for(user) -> str | None:
    """The server-assigned default profile path for `user`, or None if `user`
    cannot start remote RAVE sessions.

    Non-superusers must belong to at least one enabled group. Precedence for
    both superusers and non-superusers:
      1. User's own default profile (UserSettings.default_profile)
      2. First enabled group's profile (ordered by group name)
      3. Launcher settings default (owner's default profile, else first Profile)
    """
    if not getattr(user, "is_authenticated", False) or not getattr(user, "is_active", True):
        return None
    all_rows = list(Profile.objects.all())
    if not all_rows:
        return None
    groups = _enabled_user_groups(user)
    if not user.is_superuser and not groups:
        return None
    own = UserSettings.objects.filter(user=user).first()
    if own is not None and own.default_profile:
        matched = _match_profile(own.default_profile, all_rows)
        if matched is not None:
            return matched.path
    for gs in groups:
        if gs.profile:
            matched = _match_profile(gs.profile, all_rows)
            if matched is not None:
                return matched.path
    return launcher_default_profile(all_rows)


def allowed_profiles(user) -> list[Profile]:
    """Ordered Profile rows assigned to `user` for remote RAVE sessions.

    Remote callers (including superusers) may ONLY use profiles explicitly
    assigned via their user default profile or their enabled groups; when
    neither is set, they fall back solely to the launcher settings default.
    """
    if not getattr(user, "is_authenticated", False) or not getattr(user, "is_active", True):
        return []
    all_rows = list(Profile.objects.all())
    if not all_rows:
        return []
    groups = _enabled_user_groups(user)
    if not user.is_superuser and not groups:
        return []
    ordered: list[Profile] = []
    seen_paths: set[str] = set()

    def add(row: Profile | None) -> None:
        if row is not None and row.path not in seen_paths:
            seen_paths.add(row.path)
            ordered.append(row)

    own = UserSettings.objects.filter(user=user).first()
    if own is not None and own.default_profile:
        add(_match_profile(own.default_profile, all_rows))
    for gs in groups:
        if gs.profile:
            add(_match_profile(gs.profile, all_rows))
    if not ordered:
        fallback = launcher_default_profile(all_rows)
        if fallback:
            add(_match_profile(fallback, all_rows))
    return ordered


def profile_choices(rows: list[Profile], default_path: str | None) -> list[dict]:
    """`rows` as a client sees them, in their order: `name`, `label` and
    `default` (whether the row's path is `default_path`) each, never a path.
    A name is the profile's slug, with its kind in front (<kind>/<slug>)
    when two rows share the slug."""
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


def public_profiles(user) -> list[dict]:
    """Safe list of profiles available to `user` for remote clients.

    Exposes only `name`, `label`, and `default`, never filesystem paths or
    internal profile details.
    """
    return profile_choices(allowed_profiles(user), default_profile_for(user))


def reproduce_profiles(user, remote: bool = False) -> list[Profile]:
    """The listed profiles `user` may start a Reproduce of a comment with,
    in order (the Comments page, launcher/comment_views.py).

    Through the REST API (`remote`), those of a remote start
    (allowed_profiles()). On the pages: a superuser, every listed profile;
    anyone else, none without an enabled group, else their own default
    profile and the profiles of their enabled groups (by group name), as far
    as they are listed. Unlike allowed_profiles(), the launcher's default
    never stands in: a person with no default of their own whose groups name
    no profile cannot start sessions, as on Apps (allowed_profile()).
    """
    if remote:
        return allowed_profiles(user)
    if not getattr(user, "is_authenticated", False) or not getattr(user, "is_active", True):
        return []
    all_rows = list(Profile.objects.all())
    if user.is_superuser:
        return all_rows
    groups = _enabled_user_groups(user)
    if not groups:
        return []
    ordered: list[Profile] = []
    seen_paths: set[str] = set()

    def add(row: Profile | None) -> None:
        if row is not None and row.path not in seen_paths:
            seen_paths.add(row.path)
            ordered.append(row)

    own = UserSettings.objects.filter(user=user).first()
    if own is not None and own.default_profile:
        add(_match_profile(own.default_profile, all_rows))
    for gs in groups:
        if gs.profile:
            add(_match_profile(gs.profile, all_rows))
    return ordered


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


def start_groups_for(user) -> list[Group]:
    """Enabled Groups `user` may assign to a newly launched RAVE session,
    ordered by name. Superusers may pick any enabled group; other active users
    may pick only enabled groups they belong to."""
    if not getattr(user, "is_authenticated", False) or not getattr(user, "is_active", True):
        return []
    qs = Group.objects.filter(groupsettings__enabled=True)
    if not user.is_superuser:
        qs = qs.filter(user=user)
    return list(qs.order_by("name").distinct())


def default_group_for(user) -> Group | None:
    """Default Group for a newly launched session when `group` is omitted: the
    user's own first enabled group by name, else None (private)."""
    if not getattr(user, "is_authenticated", False) or not getattr(user, "is_active", True):
        return None
    return (
        Group.objects.filter(groupsettings__enabled=True, user=user)
        .order_by("name")
        .first()
    )


def resolve_session_group(user, group_name: str | None) -> tuple[bool, Group | None]:
    """Resolve a requested session group name (`None` = omitted -> default,
    `""` = explicit private / no group, non-empty = must be in
    `start_groups_for(user)`). Returns `(ok, group)`."""
    if group_name is None:
        return True, default_group_for(user)
    wanted = group_name.strip()
    if not wanted:
        return True, None
    for group in start_groups_for(user):
        if group.name == wanted:
            return True, group
    return False, None


def visible_sessions(user):
    """Every Session row for a superuser; else the user's own plus sessions
    assigned to an enabled group that `user` belongs to."""
    rows = Session.objects.select_related("user", "group")
    if not user.is_authenticated:
        return rows.none()
    if user.is_superuser:
        return rows
    group_ids = list(
        GroupSettings.objects.filter(group__user=user, enabled=True)
        .values_list("group_id", flat=True)
    )
    if not group_ids:
        return rows.filter(user=user)
    return rows.filter(Q(user=user) | Q(group_id__in=group_ids))


def can_manage_session(user, session) -> bool:
    """Whether `user` may stop or delete `session` (its owner or a superuser)."""
    if not getattr(user, "is_authenticated", False) or session is None:
        return False
    return bool(user.is_superuser or session.user_id == user.pk)


def _own_or_group(user) -> Q:
    """Rows of `user`, and rows of an enabled group that `user` belongs to."""
    group_ids = list(
        GroupSettings.objects.filter(group__user=user, enabled=True)
        .values_list("group_id", flat=True)
    )
    return Q(user=user) | Q(group_id__in=group_ids) if group_ids else Q(user=user)


def visible_comments(user):
    """The Comment rows `user` may see: the rule of visible_sessions(), by
    the owner and the group each comment took from its session.

    A superuser: every comment of the launcher's folder, also those of
    sessions the launcher never knew (they have no owner). Anyone else:
    those of their own sessions, plus those of sessions of an enabled group
    they belong to. The comments of vanilla RAVE (source `vanilla`) are the
    files of the macOS account that runs the launcher: only that account
    sees them, no other superuser."""
    rows = Comment.objects.select_related("user", "group")
    if not user.is_authenticated:
        return rows.none()
    if user.is_superuser:
        return rows if user.get_username() == owner_username() else rows.filter(source="launcher")
    return rows.filter(source="launcher").filter(_own_or_group(user))


def can_edit_comment(user, comment) -> bool:
    """Whether `user` may change the text and the tags of `comment`: the
    owner of the session it was made in, or the launcher's owner (the macOS
    account that runs it). Another superuser sees the comment and may not
    change it. (Anyone who sees a comment may reply to it.)"""
    if not getattr(user, "is_authenticated", False) or comment is None:
        return False
    if user.is_superuser and user.get_username() == owner_username():
        return True
    return comment.user_id is not None and comment.user_id == user.pk


def session_owner_label(session) -> str:
    """Format a session's owner as `<group>:<username>`, or `-:<username>`
    when the session has no group. Returns `""` when it has no linked user."""
    if session is None or session.user_id is None or session.user is None:
        return ""
    prefix = session.group.name if session.group_id and session.group else "-"
    return f"{prefix}:{session.user.username}"
