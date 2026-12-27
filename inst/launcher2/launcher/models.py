"""The launcher's tables.

Profile, Job and Session are copies of what `rave` reports: only the poller
creates, changes and deletes their rows. Text that `rave` reports is a
TextField (blank allowed; null becomes ""), numbers are IntegerField (null
allowed). The others are Django's own data.
"""
import json

from django.conf import settings
from django.contrib.auth.models import Group
from django.core.validators import MaxValueValidator
from django.db import models, transaction

# a session that runs or starts is stopped, not started or deleted
SESSION_BUSY = ("running", "starting")
# a job in these has not ended: it is stopped before it can be deleted, and
# the status bar counts it; Stop applies to the first three
JOB_ACTIVE = ("queued", "starting", "running", "stopping")
JOB_STOPPABLE = ("queued", "starting", "running")


class Profile(models.Model):
    """One profile of `rave profile list --json`; `position` is its index."""

    path = models.TextField(unique=True)
    name = models.TextField(blank=True)
    kind = models.TextField(blank=True)
    label = models.TextField(blank=True)
    writable = models.BooleanField(default=False)
    position = models.IntegerField(default=0)

    class Meta:
        ordering = ["position"]

    def __str__(self):
        return self.label or self.path


class Job(models.Model):
    """One job of `rave status --json` (its 25 keys), plus `user` (the
    Django user its owner label names, else the owner), `created_at`
    (`created` parsed) and `changed`."""

    job = models.CharField(max_length=40, primary_key=True)
    type = models.TextField(blank=True)
    title = models.TextField(blank=True)
    status = models.TextField(blank=True)
    owner = models.TextField(blank=True)
    client = models.TextField(blank=True)
    created = models.TextField(blank=True)
    started = models.TextField(blank=True)
    finished = models.TextField(blank=True)
    profile = models.TextField(blank=True)
    command = models.TextField(blank=True)
    method = models.TextField(blank=True)
    session_id = models.TextField(blank=True)
    session_path = models.TextField(blank=True)
    host = models.TextField(blank=True)
    port = models.IntegerField(null=True, blank=True)
    url = models.TextField(blank=True)
    log = models.TextField(blank=True)
    start_log = models.TextField(blank=True)
    pid = models.IntegerField(null=True, blank=True)
    exit_status = models.IntegerField(null=True, blank=True)
    error = models.TextField(blank=True)
    stopped_by = models.TextField(blank=True)
    message = models.TextField(blank=True)
    warnings = models.TextField(blank=True)
    user = models.ForeignKey(
        settings.AUTH_USER_MODEL, null=True, blank=True, on_delete=models.SET_NULL
    )
    created_at = models.DateTimeField(null=True, blank=True)
    changed = models.DateTimeField(auto_now=True)

    class Meta:
        ordering = ["-created_at", "-job"]

    def __str__(self):
        return self.job


class Session(models.Model):
    """One session of `rave status --json` (its 12 keys), plus
    `user` (its job's, else the owner), optional `group` (chosen at launch;
    None means private to its user and superusers), `created_at` and
    `changed`."""

    id = models.CharField(max_length=64, primary_key=True)
    created = models.TextField(blank=True)
    path = models.TextField(blank=True)
    status = models.TextField(blank=True)
    pid = models.IntegerField(null=True, blank=True)
    host = models.TextField(blank=True)
    port = models.IntegerField(null=True, blank=True)
    url = models.TextField(blank=True)
    root = models.TextField(blank=True)
    profile = models.TextField(blank=True)
    log = models.TextField(blank=True)
    job = models.CharField(max_length=40, blank=True)
    user = models.ForeignKey(
        settings.AUTH_USER_MODEL, null=True, blank=True, on_delete=models.SET_NULL
    )
    group = models.ForeignKey(
        Group, null=True, blank=True, on_delete=models.SET_NULL, related_name="+"
    )
    created_at = models.DateTimeField(null=True, blank=True)
    changed = models.DateTimeField(auto_now=True)

    class Meta:
        ordering = ["-created_at", "-id"]

    def __str__(self):
        return self.id


class GroupSettings(models.Model):
    """The profile a group's members start sessions with, and whether the
    group may start any."""

    group = models.OneToOneField(Group, primary_key=True, on_delete=models.CASCADE)
    profile = models.TextField(blank=True)
    enabled = models.BooleanField(default=True)

    class Meta:
        verbose_name = "launcher settings"
        verbose_name_plural = "launcher settings"

    def __str__(self):
        return str(self.group)


class UserSettings(models.Model):
    """A person's default profile."""

    user = models.OneToOneField(
        settings.AUTH_USER_MODEL, primary_key=True, on_delete=models.CASCADE
    )
    default_profile = models.TextField(blank=True)

    class Meta:
        verbose_name = "launcher settings"
        verbose_name_plural = "launcher settings"

    def __str__(self):
        return str(self.user)


class ItemPermission(models.Model):
    """An item's owner, group and mode (launcher.permissions). An item
    without a row has no owner, no group and its mode in ITEMS."""

    item = models.CharField(max_length=64, unique=True)
    owner = models.ForeignKey(
        settings.AUTH_USER_MODEL, null=True, blank=True, on_delete=models.SET_NULL,
        related_name="+")
    group = models.ForeignKey(
        Group, null=True, blank=True, on_delete=models.SET_NULL, related_name="+")
    mode = models.PositiveSmallIntegerField(default=0o755, validators=[MaxValueValidator(0o777)])

    class Meta:
        ordering = ["item"]
        verbose_name = "item permission"

    def __str__(self):
        return self.item


class UserPermission(models.Model):
    """What a person may have on an item (launcher.permissions); without a
    row, 0777."""

    user = models.ForeignKey(
        settings.AUTH_USER_MODEL, on_delete=models.CASCADE, related_name="launcher_permissions")
    item = models.CharField(max_length=64)
    mode = models.PositiveSmallIntegerField(default=0o777, validators=[MaxValueValidator(0o777)])

    class Meta:
        ordering = ["user", "item"]
        constraints = [models.UniqueConstraint(fields=["user", "item"], name="one_user_item")]
        verbose_name = "user permission"

    def __str__(self):
        return f"{self.user} {self.item}"


class GroupPermission(models.Model):
    """What a group takes away from its members on an item
    (launcher.permissions); without a row, 0022."""

    group = models.ForeignKey(Group, on_delete=models.CASCADE, related_name="launcher_umasks")
    item = models.CharField(max_length=64)
    umask = models.PositiveSmallIntegerField(default=0o022, validators=[MaxValueValidator(0o777)])

    class Meta:
        ordering = ["group", "item"]
        constraints = [models.UniqueConstraint(fields=["group", "item"], name="one_group_item")]
        verbose_name = "group umask"

    def __str__(self):
        return f"{self.group} {self.item}"


class Toast(models.Model):
    """A message the pages show as a toast, to `user` (superusers see all).

    `job` and `action` say what it is about: a page shows one toast per job
    (or per action, before its job is known), the newest in place of the
    others."""

    created = models.DateTimeField(auto_now_add=True)
    user = models.ForeignKey(
        settings.AUTH_USER_MODEL, null=True, blank=True, on_delete=models.CASCADE
    )
    level = models.CharField(max_length=10)
    text = models.TextField(blank=True)
    job = models.CharField(max_length=40, blank=True)
    action = models.ForeignKey(
        "Action", null=True, blank=True, on_delete=models.SET_NULL, related_name="+")

    def __str__(self):
        return self.text


class Action(models.Model):
    """One Start, Stop or Delete, from the request to its end. `words` is a
    JSON list: the words given to `rave`."""

    created = models.DateTimeField(auto_now_add=True)
    user = models.ForeignKey(settings.AUTH_USER_MODEL, on_delete=models.CASCADE)
    group = models.ForeignKey(
        Group, null=True, blank=True, on_delete=models.SET_NULL, related_name="+"
    )
    kind = models.CharField(max_length=20)
    target = models.CharField(max_length=64, blank=True)
    words = models.TextField(default="[]")
    status = models.CharField(max_length=10, default="queued")
    output = models.TextField(blank=True)
    finished = models.DateTimeField(null=True, blank=True)

    def __str__(self):
        return f"{self.kind} {self.target}".strip()


class PendingSessionGroup(models.Model):
    """Group chosen when starting a new RAVE session, held by its `job` id
    until the poller copies the matching Session row and applies it."""

    job = models.CharField(max_length=40, primary_key=True)
    group = models.ForeignKey(Group, on_delete=models.CASCADE, related_name="+")
    created = models.DateTimeField(auto_now_add=True)

    @classmethod
    def assign(cls, job_id: str, group_id: int | None, session_id: str = "") -> None:
        """Apply `group_id` to any existing Session matching `session_id` or
        `job_id`, or store it until the poller creates that Session row."""
        if not group_id or (not job_id and not session_id):
            return
        with transaction.atomic():
            if job_id:
                cls.objects.update_or_create(job=job_id, defaults={"group_id": group_id})
            updated = 0
            if session_id:
                updated += Session.objects.filter(pk=session_id).update(group_id=group_id)
            if job_id:
                updated += Session.objects.filter(job=job_id).update(group_id=group_id)
            if updated and job_id:
                cls.objects.filter(job=job_id).delete()


class Comment(models.Model):
    """One comment a RAVE module saved (shidashi's commenting), as the
    Comments page lists it: a row of the index launcher/comments.py keeps,
    so the table needs none of the comment's files.

    `source` says which folder of settings.COMMENT_DIRS it is in (launcher or
    vanilla), `relpath` its folder below it: <session id>/<comment id>.
    `user` and `group` are those of its session when the index first found
    that session among the launcher's, and stay after the session is deleted;
    a comment whose session the launcher never knew has neither. `profile` is
    the path of the profile its session ran with (Session.profile), kept the
    same way, so that Reproduce starts with it after the session is gone; ""
    when the session named none, or the launcher never knew it. `tags` is a
    JSON list; `tags_text` holds the same tags, each between line breaks, so
    that "has all of these tags" is a question SQLite answers. `subject_key`
    is the key the module stamped the comment with (shidashi's digest of the
    subject code), `subject` that code. `meta_stamp` and `replies_stamp` are
    the modification times (ns) of meta.json and replies.json as last read.

    `pipeline_name` and `pipeline_version` are those of the pipeline of the
    comment's module, as `rave comment settings` found it in the session's
    module folder when it saved the pipeline's settings beside the comment
    (pipeline-settings.rds); None when the module has no pipeline, or when
    that was never read (`pipeline_checked` None: not yet, or the session was
    gone first). The Comments page does not show them."""

    source = models.CharField(max_length=10)
    relpath = models.CharField(max_length=160)
    session_id = models.CharField(max_length=64)
    comment_id = models.CharField(max_length=40)
    user = models.ForeignKey(
        settings.AUTH_USER_MODEL, null=True, blank=True, on_delete=models.SET_NULL,
        related_name="+")
    group = models.ForeignKey(
        Group, null=True, blank=True, on_delete=models.SET_NULL, related_name="+")
    profile = models.TextField(blank=True)
    author = models.TextField(blank=True)
    created_at = models.DateTimeField(null=True, blank=True)
    updated_at = models.DateTimeField(null=True, blank=True)
    tags = models.TextField(default="[]")
    tags_text = models.TextField(blank=True)
    subject = models.TextField(blank=True)
    subject_key = models.CharField(max_length=64, blank=True)
    module_id = models.TextField(blank=True)
    module_label = models.TextField(blank=True)
    preview = models.TextField(blank=True)
    figures = models.IntegerField(default=0)
    tables = models.IntegerField(default=0)
    replies = models.IntegerField(default=0)
    has_settings = models.BooleanField(default=False)
    meta_stamp = models.BigIntegerField(default=0)
    replies_stamp = models.BigIntegerField(default=0)
    pipeline_name = models.CharField(max_length=160, null=True, blank=True)
    pipeline_version = models.CharField(max_length=40, null=True, blank=True)
    pipeline_checked = models.DateTimeField(null=True, blank=True)
    indexed = models.DateTimeField(auto_now=True)

    class Meta:
        ordering = ["-created_at", "-comment_id", "-id"]
        constraints = [
            models.UniqueConstraint(fields=["source", "relpath"], name="one_comment_folder"),
        ]
        indexes = [
            models.Index(fields=["created_at"], name="comment_created"),
            models.Index(fields=["subject_key"], name="comment_subject"),
        ]

    def __str__(self):
        return self.relpath

    def tag_list(self) -> list[str]:
        """The tags, in the order the comment keeps them."""
        try:
            tags = json.loads(self.tags)
        except ValueError:
            return []
        return [tag for tag in tags if isinstance(tag, str)] if isinstance(tags, list) else []


class CommentCopy(models.Model):
    """A comment RAVE saved in a session's own folder that the index copied
    into the launcher's comment folder (launcher/comments.py
    copy_from_sessions()): `relpath` is <session id>/<comment id>, `digest`
    the sha256 of the session's meta.json when it was last copied. Every
    change of a comment rewrites its meta.json, so a different one in the
    session is copied again, while a change made to the copy (an edit on the
    Comments page) is not taken for one."""

    relpath = models.CharField(max_length=160, unique=True)
    digest = models.CharField(max_length=64)
    copied = models.DateTimeField(auto_now=True)

    def __str__(self):
        return self.relpath


class CommentArchive(models.Model):
    """A comment a person archived: hidden from that person's table (unless
    Show archived is ticked), and from nobody else's."""

    user = models.ForeignKey(
        settings.AUTH_USER_MODEL, on_delete=models.CASCADE, related_name="+")
    comment = models.ForeignKey(Comment, on_delete=models.CASCADE, related_name="archives")
    created = models.DateTimeField(auto_now_add=True)

    class Meta:
        constraints = [
            models.UniqueConstraint(fields=["user", "comment"], name="one_archive_mark"),
        ]

    def __str__(self):
        return f"{self.user} {self.comment}"


class Fact(models.Model):
    """A JSON object kept by key; `info` holds `rave info --json`, `comments`
    when the index of comments was last refreshed."""

    key = models.CharField(max_length=40, primary_key=True)
    value = models.TextField(default="{}")
    updated = models.DateTimeField(auto_now=True)

    def __str__(self):
        return self.key

    @staticmethod
    def _text(value) -> str:
        return json.dumps(value, sort_keys=True)

    @classmethod
    def read(cls, key: str) -> dict:
        """The object kept under `key`; {} when there is none."""
        row = cls.objects.filter(key=key).first()
        if row is None:
            return {}
        try:
            value = json.loads(row.value)
        except ValueError:
            return {}
        return value if isinstance(value, dict) else {}

    @classmethod
    def write(cls, key: str, value: dict) -> bool:
        """Keep `value` under `key` when its JSON text differs from the one
        kept (keys sorted); True when it wrote."""
        text = cls._text(value)
        row = cls.objects.filter(key=key).first()
        if row is not None and row.value == text:
            return False
        if row is None:
            row = cls(key=key)
        row.value = text
        row.save()
        return True


class ApiToken(models.Model):
    """An incoming bearer token (`rave_token_*`) bound to one Django user.

    Only the SHA-256 hex digest is kept in SQLite; the raw token is shown
    once on creation. Scopes are space-separated (e.g. "remote", later "mcp").
    """

    user = models.ForeignKey(
        settings.AUTH_USER_MODEL, on_delete=models.CASCADE, related_name="api_tokens"
    )
    name = models.CharField(max_length=80)
    prefix = models.CharField(max_length=24)
    token_hash = models.CharField(max_length=64, unique=True)
    scopes = models.CharField(max_length=120, default="remote")
    created = models.DateTimeField(auto_now_add=True)
    last_used = models.DateTimeField(null=True, blank=True)
    revoked = models.BooleanField(default=False)

    class Meta:
        ordering = ["-created", "-id"]

    def __str__(self):
        return f"{self.user} {self.name} ({self.prefix})"

    def has_scope(self, scope: str) -> bool:
        return scope in (self.scopes or "").split()
