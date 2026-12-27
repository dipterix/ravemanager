"""The comments RAVE's modules save (shidashi's commenting): the index the
Comments page lists, and what the page reads of one comment.

A comment is a folder <root>/<session id>/comment-<yymmddTHHMMSS>-<4
characters> with meta.json (its record), screenshot.png, figures/, tables/
and, from a RAVE module, pipeline-settings.yaml; replies.json beside them is
`rave comment reply`'s, pipeline-settings.rds `rave comment settings`'s.
There are two roots (settings.COMMENT_DIRS): the folder the installer's
profile gives the launcher's sessions (source `launcher`), and vanilla
RAVE's own (source `vanilla`).

A RAVE session that was given no comment folder saves its comments in its
own folder, <session folder>/comments/<comment id> (shidashi's default),
which may be a temporary folder that a restart clears. Each scan first copies
those of the launcher's sessions into the `launcher` root
(copy_from_sessions()): a comment without a copy is copied whole, and one
whose record changed in the session since its last copy is copied over its
copy. The copy is the comment from then on: the table lists it, and
replies and edits go to it. Copies are never deleted.

After indexing, a scan saves the pipeline settings of each new `launcher`
comment whose session's folder is there (rds_settings(), `rave comment
settings`): when the module has a pipeline, what the pipeline gives
(pipeline-settings.rds, which Reproduce restores from), and the row keeps
the pipeline's name and version.

scan() walks both roots and keeps one Comment row per comment: it lists folders and
compares the modification times of meta.json and replies.json with the ones
the row holds, and opens only what is new or changed. A comment whose folder
is gone loses its row; when a whole root (or a session's folder) cannot be
listed, its rows stay, so that a drive that is not connected takes nobody's
archive marks away. A row's owner and group are those of its session among
the launcher's (Session), taken when the index first finds that session and
kept from then on; a vanilla comment is the owner's. Its profile, the one its
session ran with (Session.profile), is kept the same way, for Reproduce: a
row that has none gets it at any scan while its session names one (also a
row indexed before rows kept profiles). The indexer's thread
scans when the launcher starts and then every EVERY seconds; the page's
Update scans at once.

The table is drawn from the rows alone. detail() opens a comment's files, for
the panel of one comment. Besides the copies, the launcher never writes into
a comment's folder: `rave comment edit|reply|settings` does
(launcher/comment_views.py).
"""
import csv
import hashlib
import json
import logging
import os
import re
import shutil
import threading
import time
from datetime import datetime, timezone as utc_zone
from pathlib import Path

from django.conf import settings
from django.db import close_old_connections, transaction
from django.utils import timezone

from .auth import owner_user
from .models import Comment, CommentCopy, Fact, Session
from .rave import RaveError, rave_command
from .system import is_link, replace_file

EVERY = 60.0
# how long one `rave comment settings` (a session's new comments) may take
SETTINGS_TIMEOUT = 300
PREVIEW_CHARS = 300
REPORT_DAYS = 1
# what the panel shows of a table, an input's value and the saved settings
TABLE_ROWS = 20
TABLE_COLUMNS = 30
VALUE_CHARS = 300
NAME_CHARS = 160
SETTINGS_CHARS = 200000

# The names shidashi gives a comment's folder and `rave comment reply` a reply
COMMENT_ID = re.compile(r"comment-[0-9]{6}T[0-9]{6}-[a-z0-9]{4}")
REPLY_ID = re.compile(r"reply-[0-9]{6}T[0-9]{6}-[a-z0-9]{4}")
# A session's folder: a session id, or what another app named it; never a
# hidden folder, never more than a name
SESSION_NAME = re.compile(r"[A-Za-z0-9][A-Za-z0-9_.+-]{0,63}")
# `rave` takes a module's id as a folder's name (plain_name() in R)
MODULE_ID = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]*")
# The key a module stamps its comments with: shidashi's digest of the state
# key, which a subject module makes the subject code. NO_STATE_KEY is the
# digest of no state (digest::digest(list()), shidashi's
# default_comment_digest()): a comment made before a subject was loaded. A
# group module's comments carry "*".
SUBJECT_KEY = re.compile(r"[0-9a-f]{32}")
NO_STATE_KEY = "db41907f4f43686fe19edc3d7eb61082"
# The images the panel shows, by extension (an SVG can carry a script: it is
# in the export, not in the page)
IMAGE_TYPES = {".png": "image/png", ".jpg": "image/jpeg", ".jpeg": "image/jpeg",
               ".gif": "image/gif", ".webp": "image/webp"}

logger = logging.getLogger(__name__)


# ---- reading a comment's files ----------------------------------------------

def comment_dirs() -> dict:
    """{source: Path} of settings.COMMENT_DIRS."""
    return {source: Path(folder) for source, folder in settings.COMMENT_DIRS.items()}


def folder_of(row):
    """The folder of a Comment row: <root of its source>/<session id>/<comment
    id>, each name checked again and never following a link outside its
    root; None when one is not such a name."""
    root = comment_dirs().get(row.source)
    if (root is None or not SESSION_NAME.fullmatch(row.session_id or "")
            or not COMMENT_ID.fullmatch(row.comment_id or "")):
        return None
    session_dir = root / row.session_id
    folder = session_dir / row.comment_id
    try:
        if is_link(session_dir) or is_link(folder):
            return None
        if not folder.resolve().is_relative_to(root.resolve()):
            return None
    except OSError:
        return None
    return folder


def read_json(path):
    """The JSON object in a file; None when there is no file, or no object."""
    try:
        with open(path, encoding="utf-8-sig", errors="replace") as handle:
            value = json.load(handle)
    except (OSError, ValueError):
        return None
    return value if isinstance(value, dict) else None


def read_meta(folder):
    """The record of the comment in `folder` (meta.json); None when it cannot
    be read."""
    return read_json(Path(folder) / "meta.json")


def _string(value) -> str:
    return value if isinstance(value, str) else ""


def _strings(value) -> list:
    """The strings of a JSON list; a single string is a list of one (R
    writes a list of one that way)."""
    if isinstance(value, str):
        return [value]
    if isinstance(value, list):
        return [item for item in value if isinstance(item, str)]
    return []


def _dict(value) -> dict:
    return value if isinstance(value, dict) else {}


def read_replies(folder) -> list:
    """The replies to the comment in `folder` (replies.json), oldest first:
    [{id, author, created_at, updated_at, text}], each a string; [] when
    there are none or the file cannot be read."""
    data = read_json(Path(folder) / "replies.json")
    replies = data.get("replies") if data is not None else None
    if not isinstance(replies, list):
        return []
    return [{name: _string(reply.get(name))
             for name in ("id", "author", "created_at", "updated_at", "text")}
            for reply in replies if isinstance(reply, dict) and _string(reply.get("id"))]


def _stamp(path) -> int:
    """A file's modification time in ns; 0 when there is no file."""
    try:
        return os.stat(path).st_mtime_ns
    except OSError:
        return 0


def parse_time(text):
    """A time shidashi wrote ("2026-12-22T11:33:32-05:00") as an aware time;
    None when it is not one, or when UTC has no such time (the database
    keeps UTC). A time without an offset is the launcher's."""
    try:
        value = datetime.fromisoformat(text)
        if timezone.is_naive(value):
            value = timezone.make_aware(value)
        value.astimezone(utc_zone.utc)
    except (TypeError, ValueError, OverflowError):
        return None
    return value


def _id_time(ident: str):
    """The time in a comment's id, on this Mac's clock; None when it is not
    a time."""
    try:
        return timezone.make_aware(datetime.strptime(ident[8:21], "%y%m%dT%H%M%S"))
    except (ValueError, OverflowError):
        return None


def clean_tags(value) -> list:
    """Tags as the index keeps them: each on one line, without spaces around
    it, none empty, none twice."""
    tags = []
    for tag in _strings(value):
        tag = " ".join(tag.split())
        if tag and tag not in tags:
            tags.append(tag)
    return tags


def tags_text(tags) -> str:
    """Comment.tags_text: every tag between line breaks ("" without tags)."""
    return "\n" + "\n".join(tags) + "\n" if tags else ""


def subject_of(meta: dict) -> tuple:
    """(subject code, subject key) of a comment's record. The key is its
    `digest` when that is the digest of a state (not NO_STATE_KEY, not a
    group module's "*"); the code is `state_content` when that is a text (the
    subject code a subject module stamps with), else the subject code of the
    saved pipeline settings (a comment of a shidashi that did not write
    `state_content` yet). ("", "") for a comment that belongs to no
    subject."""
    key = _string(meta.get("digest"))
    if not SUBJECT_KEY.fullmatch(key) or key == NO_STATE_KEY:
        return "", ""
    subject = _string(meta.get("state_content")).strip()
    if not subject:
        subject = _string(_dict(meta.get("pipeline_settings")).get("subject_code")).strip()
    return " ".join(subject.split()), key


def module_of(meta: dict) -> str:
    """The id of the module a comment was made in ("" when its record names
    none)."""
    return _string(meta.get("module_id")) or _string(_dict(meta.get("context")).get("module_id"))


def can_reproduce(folder, meta: dict) -> bool:
    """Whether `rave job start --from-comment` takes the comment: its record
    names a module, and its pipeline settings were saved (by `rave comment
    settings` or by the module)."""
    module = module_of(meta)
    if not module or not MODULE_ID.fullmatch(module):
        return False
    folder = Path(folder)
    return ((folder / "pipeline-settings.rds").is_file()
            or (folder / "pipeline-settings.yaml").is_file()
            or bool(_dict(meta.get("pipeline_settings"))))


def row_values(folder, meta: dict, replies: list) -> dict:
    """What a Comment row holds of the comment in `folder`."""
    folder = Path(folder)
    module = module_of(meta)
    tags = clean_tags(meta.get("tags"))
    subject, key = subject_of(meta)
    created = (parse_time(meta.get("created_at")) or _id_time(folder.name)
               or datetime.fromtimestamp(_stamp(folder / "meta.json") / 1e9, tz=utc_zone.utc))
    return {
        "author": _string(meta.get("author")).strip() or "unknown",
        "created_at": created,
        "updated_at": parse_time(meta.get("updated_at")) or created,
        "tags": json.dumps(tags),
        "tags_text": tags_text(tags),
        "subject": subject,
        "subject_key": key,
        "module_id": module,
        "module_label": _string(_dict(meta.get("context")).get("module_label")) or module,
        "preview": " ".join(_string(meta.get("comment")).split())[:PREVIEW_CHARS],
        "figures": len(image_names(folder, meta)[1]),
        "tables": len(listed_files(folder, meta, "tables")),
        "replies": len(replies),
        "has_settings": can_reproduce(folder, meta),
    }


# ---- the index ----------------------------------------------------------------

_scan_lock = threading.Lock()


def _listing(root):
    """The comment folders under `root`: ({relpath: (session, comment id,
    folder)}, the names of the session folders that could not be listed);
    None when `root` itself cannot be listed. Links are never followed."""
    sessions = []
    try:
        with os.scandir(root) as it:
            for entry in it:
                if not SESSION_NAME.fullmatch(entry.name):
                    continue
                try:
                    if entry.is_dir(follow_symlinks=False) and not is_link(entry.path):
                        sessions.append(entry)
                except OSError:
                    continue
    except OSError:
        return None
    found, unread = {}, set()
    for session in sessions:
        try:
            with os.scandir(session.path) as it:
                entries = list(it)
        except OSError:
            unread.add(session.name)
            continue
        for entry in entries:
            if not COMMENT_ID.fullmatch(entry.name):
                continue
            try:
                if entry.is_dir(follow_symlinks=False) and not is_link(entry.path):
                    found[f"{session.name}/{entry.name}"] = (
                        session.name, entry.name, Path(entry.path))
            except OSError:
                continue
    return found, unread


def _session_profiles() -> dict:
    """{session id: profile path} of the launcher's sessions that name the
    profile they ran with."""
    return dict(Session.objects.exclude(profile="").values_list("id", "profile"))


def _owners(source: str) -> dict:
    """{session id: (user id, group id)} of the sessions whose comments have
    an owner. The launcher's comments: its sessions with a user. Vanilla
    ones: every session is the owner's (None stands for all of them)."""
    if source == "vanilla":
        return {None: (owner_user().pk, None)}
    return {ident: (user, group) for ident, user, group
            in Session.objects.values_list("id", "user_id", "group_id") if user is not None}


def _scan_source(source: str, root: Path, summary: dict) -> None:
    listing = _listing(root)
    if listing is None:
        summary["skipped"].append(source)
        return
    found, unread = listing
    existing = {row.relpath: row for row in Comment.objects.filter(source=source)}
    new, changed, missing_meta = [], [], set()
    for relpath, (session, ident, folder) in found.items():
        # the times first: a file that changes while it is read is read
        # again at the next scan
        stamps = (_stamp(folder / "meta.json"), _stamp(folder / "replies.json"))
        row = existing.get(relpath)
        if not stamps[0]:
            if row is not None:
                missing_meta.add(row.pk)
            continue
        if row is not None and (row.meta_stamp, row.replies_stamp) == stamps:
            continue
        meta = read_meta(folder)
        if meta is None:
            # being written, or broken: a row stays as it was
            continue
        try:
            values = row_values(folder, meta, read_replies(folder))
        except Exception:
            # one record nobody foresaw never stops the scan of the others:
            # its row stays as it was, and the next scan tries it again
            logger.warning("The comment %s (%s) cannot be indexed.", relpath, source,
                           exc_info=True)
            continue
        values.update(meta_stamp=stamps[0], replies_stamp=stamps[1])
        if row is None:
            new.append(Comment(source=source, relpath=relpath, session_id=session,
                               comment_id=ident, **values))
        else:
            changed.append((row, values))
    gone = [row.pk for relpath, row in existing.items()
            if (relpath not in found or row.pk in missing_meta)
            and row.session_id not in unread]
    gone_set = set(gone)
    orphans = [row for row in existing.values()
               if row.user_id is None and row.pk not in gone_set]
    # rows without a profile whose session names one now: they keep it
    profiles = _session_profiles()
    unfilled = [row for row in existing.values()
                if not row.profile and row.pk not in gone_set and row.session_id in profiles]
    if not (new or changed or gone or orphans or unfilled):
        return
    owners = _owners(source)
    orphan_ids = {row.pk for row in orphans}
    unfilled_ids = {row.pk for row in unfilled}
    with transaction.atomic():
        for row in [*new, *orphans]:
            owner = owners.get(row.session_id, owners.get(None))
            if owner is not None:
                row.user_id, row.group_id = owner
        for row in [*new, *unfilled]:
            row.profile = profiles.get(row.session_id, "")
        if new:
            Comment.objects.bulk_create(new)

        def kept(row) -> list:
            # what an orphan or an unfilled row took above
            fields = []
            if row.pk in orphan_ids and row.user_id is not None:
                fields.extend(("user", "group"))
            if row.pk in unfilled_ids:
                fields.append("profile")
            return fields

        for row, values in changed:
            for name, value in values.items():
                setattr(row, name, value)
            row.save(update_fields=[*values, "indexed", *kept(row)])
        saved = {row.pk for row, _ in changed}
        for row in {row.pk: row for row in [*orphans, *unfilled]}.values():
            fields = kept(row)
            if fields and row.pk not in saved:
                row.save(update_fields=fields)
        for start in range(0, len(gone), 500):
            Comment.objects.filter(pk__in=gone[start:start + 500]).delete()
    summary["added"] += len(new)
    summary["changed"] += len(changed)
    summary["removed"] += len(gone)


# ---- copies of the comments saved in the sessions' folders ----------------------

def session_folder(ident, path):
    """The folder of one of the launcher's sessions (a Session's id and
    path) as a Path: `path`, when `ident` is a session's name, `path` ends in
    it (`rave` keeps a session in <session root>/<id>) and it is a folder;
    None otherwise."""
    if not path or not SESSION_NAME.fullmatch(ident or ""):
        return None
    folder = Path(path)
    try:
        if folder.name != ident or not folder.is_dir():
            return None
    except OSError:
        return None
    return folder


def _listed_sessions(session_ids=None) -> dict:
    """{session id: folder} of the launcher's sessions whose folder is there
    (session_folder()); `session_ids` limits them to those."""
    rows = Session.objects.exclude(path="")
    if session_ids is not None:
        rows = rows.filter(id__in=list(session_ids))
    folders = {}
    for ident, path in rows.values_list("id", "path"):
        folder = session_folder(ident, path)
        if folder is not None:
            folders[ident] = folder
    return folders


def _session_comments(folder) -> dict:
    """{comment id: folder} of the comments shidashi saved in a session's
    folder, <session folder>/comments/<comment id>, each with its meta.json;
    {} when there are none. Links are never followed."""
    found = {}
    try:
        with os.scandir(Path(folder) / "comments") as it:
            entries = list(it)
    except OSError:
        return found
    for entry in entries:
        if not COMMENT_ID.fullmatch(entry.name):
            continue
        try:
            if (entry.is_dir(follow_symlinks=False) and not is_link(entry.path)
                    and os.path.isfile(os.path.join(entry.path, "meta.json"))):
                found[entry.name] = Path(entry.path)
        except OSError:
            continue
    return found


def _digest(path) -> str:
    """The sha256 of a file's bytes; "" when it cannot be read."""
    sha = hashlib.sha256()
    try:
        with open(path, "rb") as handle:
            for block in iter(lambda: handle.read(1 << 20), b""):
                sha.update(block)
    except OSError:
        return ""
    return sha.hexdigest()


def _no_links(folder, names) -> list:
    """shutil.copytree()'s ignore: the links among `names`."""
    return [name for name in names if is_link(os.path.join(folder, name))]


def _copy_new(source: Path, target: Path) -> None:
    """Copy a comment's folder whole to `target` (which is not there): into
    the hidden folder .tmp-<comment id> beside it first, renamed when
    complete, so that the index never lists half a copy."""
    temp = target.parent / (".tmp-" + target.name)
    if os.path.lexists(temp):
        # what a copy cut short left
        shutil.rmtree(temp)
    try:
        shutil.copytree(source, temp, ignore=_no_links)
        replace_file(temp, target)
    except BaseException:
        shutil.rmtree(temp, ignore_errors=True)
        raise


def _replace_file(source: Path, target: Path) -> None:
    """Put a copy of the file `source` in the place of `target`, whole:
    written beside it first, then renamed over it."""
    temp = target.parent / (".tmp-" + target.name)
    try:
        shutil.copy2(source, temp)
        replace_file(temp, target)
    except BaseException:
        try:
            os.unlink(temp)
        except OSError:
            pass
        raise


def _copy_over(source: Path, target: Path) -> None:
    """Copy every file of a comment's folder in a session over its copy
    `target`, meta.json last; the files only the copy has (replies.json,
    pipeline-settings.rds, a file the session no longer has) stay."""
    record = None
    for top, folders, files in os.walk(source):
        here = Path(top)
        folders[:] = [name for name in folders if not is_link(here / name)]
        there = target / here.relative_to(source)
        there.mkdir(exist_ok=True)
        for name in files:
            path = here / name
            if is_link(path):
                continue
            if here == source and name == "meta.json":
                record = path
                continue
            _replace_file(path, there / name)
    if record is not None:
        _replace_file(record, target / "meta.json")


def copy_from_sessions(session_ids=None) -> dict:
    """Copy the comments RAVE saved in the folders of the launcher's
    sessions (every Session whose folder is there; `session_ids` limits
    them) into the `launcher` root, at <root>/<session id>/<comment id>. A
    comment without a copy is copied whole. One whose record (meta.json)
    changed in the session since its last copy is copied over its copy:
    the sha256 of the record at the last copy is kept (CommentCopy), and
    compared with the record in the session, not with the copy, which an
    edit on the Comments page changes; when both changed, the session's
    wins. A copy is never deleted, not when its comment or its session goes
    either. Gives {"copied", "updated"}: numbers of comments."""
    summary = {"copied": 0, "updated": 0}
    root = comment_dirs().get("launcher")
    if root is None:
        return summary
    found = {}
    for ident, folder in _listed_sessions(session_ids).items():
        for comment_id, source in _session_comments(folder).items():
            found[f"{ident}/{comment_id}"] = source
    if not found:
        return summary
    try:
        # only the last folder: never a drive's mount point
        root.mkdir(exist_ok=True)
    except OSError as error:
        logger.warning("The comment folder %s cannot be made: %s", root, error)
        return summary
    records = dict(CommentCopy.objects.values_list("relpath", "digest"))
    for relpath, source in found.items():
        target = root / relpath
        # the record's digest before its files are copied: a record that
        # changes while it is copied is copied again at the next scan
        digest = _digest(source / "meta.json")
        if not digest:
            continue
        try:
            if not os.path.lexists(target):
                target.parent.mkdir(exist_ok=True)
                _copy_new(source, target)
                summary["copied"] += 1
            else:
                last = records.get(relpath)
                if last is None:
                    # no digest kept (a database made anew): the copy's own
                    last = _digest(target / "meta.json")
                if last == digest:
                    if relpath not in records:
                        CommentCopy.objects.create(relpath=relpath, digest=digest)
                    continue
                if is_link(target) or not target.is_dir():
                    continue
                _copy_over(source, target)
                summary["updated"] += 1
            CommentCopy.objects.update_or_create(relpath=relpath, defaults={"digest": digest})
        except OSError:
            logger.warning("The comment %s cannot be copied from %s.", relpath, source,
                           exc_info=True)
    return summary


# ---- the pipeline settings of a comment, saved beside it ------------------------

# the rows whose settings `rave comment settings` could not save since the
# launcher started: tried again only by a scan with retry
_settings_failed = set()


def rds_settings(session_ids=None, retry=False, rave=None) -> dict:
    """Save the pipeline settings of the `launcher` comments beside each
    (`rave comment settings`, pipeline-settings.rds), once: for the rows not
    checked yet whose session's folder is there (`session_ids` limits the
    sessions), one `rave` a session. A row keeps the pipeline's name and
    version (None when its module has no pipeline) and when it was checked.
    A row whose settings could not be saved is tried again only with
    `retry` (Update, stopping or deleting a session) or after the launcher
    restarts. Gives {"checked", "failed"}: numbers of comments."""
    summary = {"checked": 0, "failed": 0}
    folders = _listed_sessions(session_ids)
    if not folders:
        return summary
    groups = {}
    rows = (Comment.objects.filter(source="launcher", pipeline_checked__isnull=True,
                                   session_id__in=list(folders))
            .exclude(module_id="").order_by("pk"))
    for row in rows:
        if row.pk in _settings_failed and not retry:
            continue
        folder = folder_of(row)
        if folder is None or not folder.is_dir():
            continue
        groups.setdefault(row.session_id, []).append((row, folder))
    for ident, items in groups.items():
        words = ["comment", "settings", f"--session-path={folders[ident]}",
                 *[str(folder) for _, folder in items], "--json"]
        try:
            rave = rave or rave_command()
            answer = rave.json_result(words, timeout=SETTINGS_TIMEOUT)
        except RaveError as error:
            logger.warning("The pipeline settings of the comments of %s cannot be saved: %s",
                           ident, error)
            answer = {}
        results = {}
        listed = answer.get("comments")
        for item in listed if isinstance(listed, list) else []:
            if isinstance(item, dict) and isinstance(item.get("folder"), str):
                results[item["folder"]] = item
        now = timezone.now()
        for row, folder in items:
            item = results.get(str(folder))
            if item is None or item.get("error"):
                if item is not None:
                    logger.warning("The pipeline settings of %s cannot be saved: %s",
                                   row.relpath, item.get("error"))
                _settings_failed.add(row.pk)
                summary["failed"] += 1
                continue
            _settings_failed.discard(row.pk)
            values = {"pipeline_name": _string(item.get("pipeline"))[:160] or None,
                      "pipeline_version": _string(item.get("version"))[:40] or None,
                      "pipeline_checked": now}
            meta = read_meta(folder)
            if meta is not None:
                # the settings saved beside it may make it reproducible
                values["has_settings"] = can_reproduce(folder, meta)
            Comment.objects.filter(pk=row.pk).update(**values)
            summary["checked"] += 1
    return summary


def scan(retry=False, rave=None) -> dict:
    """Copy the comments in the sessions' folders (copy_from_sessions()),
    bring the Comment rows up to date with both roots, and save the
    pipeline settings of the new ones (rds_settings(); `retry` tries again
    those that failed, `rave` is the RaveCommand to run). Gives {"added",
    "changed", "removed": numbers of rows, "skipped": [the sources whose
    root could not be listed]}. One scan at a time. The time it ended is
    kept (last_scan())."""
    with _scan_lock:
        try:
            copy_from_sessions()
        except Exception:
            # the index of what is there goes on
            logger.exception("The comments in the sessions' folders cannot be copied.")
        summary = {"added": 0, "changed": 0, "removed": 0, "skipped": []}
        for source, root in comment_dirs().items():
            _scan_source(source, root, summary)
        try:
            rds_settings(retry=retry, rave=rave)
        except Exception:
            logger.exception("The pipeline settings of the comments cannot be saved.")
        Fact.write("comments", {"scanned": timezone.now().isoformat(),
                                "skipped": summary["skipped"]})
        return summary


def last_scan():
    """When the last scan ended; None before the first one."""
    return parse_time(Fact.read("comments").get("scanned"))


def index_one(row):
    """Read one comment's row again (after `rave comment edit|reply`). Gives
    the row; None when its folder or meta.json is gone while its root is
    there: then the row is deleted. A row whose folder cannot be reached, or
    whose record cannot be read or indexed, is given as it is."""
    with _scan_lock:
        folder = folder_of(row)
        if folder is None or not folder.is_dir() or not (folder / "meta.json").is_file():
            root = comment_dirs().get(row.source)
            if folder is None or (root is not None and root.is_dir()):
                Comment.objects.filter(pk=row.pk).delete()
                return None
            return row
        stamps = (_stamp(folder / "meta.json"), _stamp(folder / "replies.json"))
        meta = read_meta(folder)
        if meta is None:
            return row
        try:
            values = row_values(folder, meta, read_replies(folder))
        except Exception:
            logger.warning("The comment %s (%s) cannot be indexed.", row.relpath, row.source,
                           exc_info=True)
            return row
        values.update(meta_stamp=stamps[0], replies_stamp=stamps[1])
        with transaction.atomic():
            fresh = Comment.objects.filter(pk=row.pk).first()
            if fresh is None:
                return None
            for name, value in values.items():
                setattr(fresh, name, value)
            fresh.save(update_fields=[*values, "indexed"])
            return fresh


# ---- one comment, for its panel ---------------------------------------------

def listed_files(folder, meta: dict, key: str) -> list:
    """The files a comment's record lists under `key` (screenshot, figures,
    tables), as names relative to its folder: only plain ones (not absolute,
    no "..") that are files inside the folder."""
    folder = Path(folder)
    try:
        inside = folder.resolve()
    except OSError:
        return []
    names = []
    for name in _strings(_dict(meta.get("files")).get(key)):
        parts = name.split("/")
        if (not name or name.startswith("/") or "\\" in name
                or any(part in ("", ".", "..") for part in parts)):
            continue
        path = folder / name
        try:
            if path.is_file() and path.resolve().is_relative_to(inside):
                names.append(name)
        except OSError:
            continue
    return names


def image_names(folder, meta: dict) -> tuple:
    """(the screenshot's name or "", the figures' names): the images of a
    comment the panel shows (IMAGE_TYPES)."""
    def images(key):
        return [name for name in listed_files(folder, meta, key)
                if os.path.splitext(name)[1].lower() in IMAGE_TYPES]
    screenshot = images("screenshot")
    return (screenshot[0] if screenshot else ""), images("figures")


def cut(text: str, width: int) -> str:
    """`text` cut to `width` characters, "..." at its end when it was
    longer."""
    return text[:width - 3] + "..." if len(text) > width else text


def value_text(value) -> str:
    """The value of an input as a short text: scalars joined by ", ",
    anything nested as JSON; at most VALUE_CHARS characters."""
    def scalar(item):
        if item is None:
            return ""
        if isinstance(item, bool):
            return "true" if item else "false"
        return str(item)
    if isinstance(value, list) and not any(isinstance(item, (list, dict)) for item in value):
        text = ", ".join(scalar(item) for item in value)
    elif isinstance(value, (list, dict)):
        text = json.dumps(value, ensure_ascii=False)
    else:
        text = scalar(value)
    return cut(" ".join(text.split()), VALUE_CHARS)


def read_table(path):
    """The head of a CSV file: {"header": [...], "rows": [[...]], "more":
    whether rows follow}, at most TABLE_ROWS rows and TABLE_COLUMNS columns;
    None when it cannot be read or has no header."""
    try:
        with open(path, newline="", encoding="utf-8-sig", errors="replace") as handle:
            reader = csv.reader(handle)
            header = next(reader, None)
            if not header:
                return None
            rows, more = [], False
            for line in reader:
                if len(rows) >= TABLE_ROWS:
                    more = True
                    break
                rows.append(line[:TABLE_COLUMNS])
    except (OSError, csv.Error):
        return None
    return {"header": header[:TABLE_COLUMNS], "rows": rows, "more": more}


def settings_text(folder, meta: dict) -> str:
    """The pipeline settings a comment was made with, as text: the file a
    RAVE module saved (pipeline-settings.yaml), else the copy in the record
    as JSON; "" without either."""
    try:
        with open(Path(folder) / "pipeline-settings.yaml", encoding="utf-8-sig",
                  errors="replace") as handle:
            text = handle.read(SETTINGS_CHARS + 1)
    except OSError:
        text = ""
    if not text.strip():
        saved = _dict(meta.get("pipeline_settings"))
        text = json.dumps(saved, indent=2, ensure_ascii=False) if saved else ""
    if len(text) > SETTINGS_CHARS:
        text = text[:SETTINGS_CHARS] + "\n... (cut: the export has all of it)\n"
    return text


def _named(item: dict, id_field: str) -> str:
    return cut(_string(item.get("label")) or _string(item.get(id_field)), NAME_CHARS)


def output_state(item: dict) -> str:
    """The state of an output when its comment was made, worded as
    shidashi's own summary (context.md) words it: the record keeps the two
    flags, and no state of its own."""
    if item.get("has_error") is True:
        return "error"
    if item.get("recalculating") is True:
        return "recalculating"
    return "ready"


def detail(row):
    """What the panel shows of one comment, read from its files; None when
    its folder or its record cannot be read."""
    folder = folder_of(row)
    meta = read_meta(folder) if folder is not None else None
    if meta is None:
        return None
    context = _dict(meta.get("context"))
    saved = _dict(meta.get("pipeline_settings"))
    elements = _dict(meta.get("shiny_elements"))
    screenshot, figures = image_names(folder, meta)
    tables = []
    for name in listed_files(folder, meta, "tables"):
        table = read_table(folder / name)
        if table is not None:
            tables.append({"name": os.path.basename(name), **table})
    inputs = [{"name": _named(item, "input_id"), "value": value_text(item.get("value"))}
              for item in elements.get("inputs") or [] if isinstance(item, dict)]
    outputs = [{"name": _named(item, "output_id"), "state": output_state(item)}
               for item in elements.get("outputs") or [] if isinstance(item, dict)]
    replies = read_replies(folder)
    for reply in replies:
        reply["created"] = parse_time(reply["created_at"])
        updated = parse_time(reply["updated_at"])
        reply["edited"] = bool(updated and reply["created"] and updated > reply["created"])
    return {
        "text": _string(meta.get("comment")),
        "tags": clean_tags(meta.get("tags")),
        "project": _string(saved.get("project_name")),
        "area": _string(context.get("card_title")),
        "selection": cut(" ".join(_string(meta.get("selection_preview")).split()), VALUE_CHARS),
        "screenshot": screenshot,
        "figures": figures,
        "tables": tables,
        "inputs": inputs,
        "outputs": outputs,
        "settings": settings_text(folder, meta),
        "replies": replies,
    }


# ---- reports ------------------------------------------------------------------

def reports_dir() -> Path:
    """Where the reports `rave comment report` writes are kept, a folder per
    Action: <data folder>/comment-reports/<action id>/."""
    return Path(settings.DATA_DIR) / "comment-reports"


def report_dir(action_id) -> Path:
    return reports_dir() / str(int(action_id))


def sweep_reports(days: float = REPORT_DAYS) -> int:
    """Delete the reports made more than `days` days ago; how many."""
    removed = 0
    cutoff = time.time() - days * 86400
    try:
        entries = list(os.scandir(reports_dir()))
    except OSError:
        return 0
    for entry in entries:
        try:
            old = (entry.name.isdigit() and entry.is_dir(follow_symlinks=False)
                   and entry.stat(follow_symlinks=False).st_mtime < cutoff)
        except OSError:
            continue
        if old:
            shutil.rmtree(entry.path, ignore_errors=True)
            removed += 1
    return removed


# ---- the indexer's thread -------------------------------------------------------

def _close_connections() -> None:
    try:
        close_old_connections()
    except Exception:
        logger.exception("The comment indexer could not close its database connections.")


class CommentIndexer:
    """The thread that scans when it starts and then every `every` seconds
    (start(), stop())."""

    def __init__(self, every: float = EVERY, work=None):
        self.every = every
        self.work = work or scan
        self._lock = threading.Lock()
        self._stopping = threading.Event()
        self._thread = None

    def run_forever(self) -> None:
        while not self._stopping.is_set():
            _close_connections()
            try:
                self.work()
            except Exception:
                # a database error, say: the next scan tries again
                logger.exception("The scan of the comment folders failed.")
            _close_connections()
            self._stopping.wait(self.every)

    def start(self) -> threading.Thread:
        """Run run_forever() in a daemon thread named "launcher-comments";
        an indexer whose thread runs already is left as it is."""
        with self._lock:
            if self._thread is not None and self._thread.is_alive():
                return self._thread
            self._stopping.clear()
            self._thread = threading.Thread(target=self.run_forever, name="launcher-comments",
                                            daemon=True)
            self._thread.start()
            return self._thread

    def stop(self, timeout: float = 5.0) -> bool:
        """End the loop after the scan that runs and wait up to `timeout`
        seconds for it. True when no indexer thread runs."""
        self._stopping.set()
        with self._lock:
            thread = self._thread
        if thread is None:
            return True
        if thread is not threading.current_thread():
            thread.join(timeout)
        return not thread.is_alive()


_indexer = None
_indexer_lock = threading.Lock()


def get_indexer() -> CommentIndexer:
    """The process's indexer, made on first use (not started)."""
    global _indexer
    with _indexer_lock:
        if _indexer is None:
            _indexer = CommentIndexer()
        return _indexer


def set_indexer(indexer) -> None:
    """Replace the process's indexer (tests); None makes a new one at the
    next get_indexer()."""
    global _indexer
    with _indexer_lock:
        _indexer = indexer
