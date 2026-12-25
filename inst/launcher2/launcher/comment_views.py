"""The Comments page: the comments RAVE's modules saved, as a table, and what
a person does with them.

The table is drawn from the Comment rows alone (launcher/comments.py keeps
them); a comment's files are opened only for its panel, its images and an
export. Only rows of visible_comments() are shown or touched: a comment's id
that a person may not see is as good as none. The browser sends ids and
filter values, never a path; a comment's folder is built from its row
(comments.folder_of()), and a file of it is served only under a name its own
record lists.

Filters (the same names in every request): `from` and `to` (days, as
2026-12-22, in the launcher's time zone, both included), `tag` (repeated: a
comment must carry all of them), `subject` (a subject key) and `archived`
(1: also the comments this person archived). A value that cannot be read is
refused, never dropped: dropped, it would widen what a bulk action takes.

What acts on several comments takes them as `ids` (comma separated) or, with
`all=1`, as every comment that matches the filters, on all pages.

Changes go through `rave`: `rave comment edit|reply` writes a comment's
files (the text and the people's names travel in a JSON file, never on the
command line), `rave comment report` makes the report as an Action (kind
comment_report, its files in <data folder>/comment-reports/<action id>/),
and Reproduce is a start Action whose `rave job start` gets
--from-comment=<folder>. Archive marks are the launcher's own
(CommentArchive), a person's each.
"""
import json
import os
import tempfile
import zipfile
import shutil
from datetime import date, datetime, timedelta, timezone as utc_zone

from django.contrib import messages
from django.core.paginator import Paginator
from django.db.models import Exists, OuterRef, Value
from django.db.models.functions import StrIndex
from django.http import FileResponse, JsonResponse, QueryDict
from django.shortcuts import redirect, render
from django.template.loader import render_to_string
from django.urls import reverse
from django.utils import timezone
from django.views.decorators.http import require_GET, require_POST

from . import comments
from .actions import get_runner, new_action, start_words
from .auth import (
    allowed_profile,
    can_edit_comment,
    default_profile_for,
    resolve_session_group,
    visible_comments,
)
from .models import Action, CommentArchive
from .net import normal_address
from .rave import RaveError, rave_command
from .views import CANNOT_START, _error, _https_base, _local, remote_host

PER_PAGE = 25
REPORT_FORMATS = ("html", "zip")
REPORT_TITLE = "RAVE comments"
MAX_FILTER_TAGS = 50
MAX_IDS = 5000

NO_COMMENT = "There is no such comment."
GONE = "This comment's files are no longer there. Update the table."
NOTHING_TICKED = "Tick the comments first."
TOO_MANY_TAGS = f"Choose at most {MAX_FILTER_TAGS} tags."
TOO_MANY_IDS = "Too many comments ticked at once; use Select all instead."
DAY_TEXT = "A date must be a day, as 2026-12-22."
SUBJECT_TEXT = "Choose a subject from the list."
PAGE_TEXT = "The page must be a number."
EDIT_ONLY = ("Only the owner of the session this comment was made in, or the launcher's "
             "owner, can change it.")
EMPTY_COMMENT = "The comment is empty: type some text first."
EMPTY_REPLY = "The reply is empty: type some text first."
NO_REPLY = "There is no such reply."
NO_SETTINGS = "{ident} has no saved pipeline settings, so it cannot be reproduced."
NO_PROFILE = "No RAVE profile is listed yet, so no session can start."
FORMAT_TEXT = "A report is one HTML file (html), or a zip with its Markdown (zip)."
REPORT_GONE = "That report is no longer kept. Make it again."
# files of a comment's folder that an export leaves out: locks and
# unfinished writes of `rave`, and hidden files
SKIPPED_ENDINGS = (".lock", ".tmp")


class Refused(Exception):
    """A request value that cannot be read: `text` says which, for a 400."""

    def __init__(self, text: str):
        super().__init__(text)
        self.text = text


# ---- filters and the rows they give ---------------------------------------------

def _day(text: str):
    """The day of a filter ("" is none); Refused when it is not a day."""
    text = (text or "").strip()
    if not text:
        return None
    try:
        return datetime.strptime(text, "%Y-%m-%d").date()
    except ValueError:
        raise Refused(DAY_TEXT)


def _day_start(day):
    """The first moment of a day in the launcher's time zone; None when UTC
    (what the database keeps) has no such time: the first day there is, east
    of Greenwich, and the last one, west of it."""
    try:
        moment = timezone.make_aware(datetime(day.year, day.month, day.day))
        moment.astimezone(utc_zone.utc)
    except (OverflowError, ValueError):
        return None
    return moment


class Filters:
    """The table's filters as a request gives them (`params`: request.GET
    or request.POST). Refused when a day or the subject cannot be read; only
    `archived=1` shows archived comments, and empty tags are left out."""

    def __init__(self, params):
        self.start = _day(params.get("from", ""))
        self.end = _day(params.get("to", ""))
        self.tags = comments.clean_tags(params.getlist("tag"))
        if len(self.tags) > MAX_FILTER_TAGS:
            raise Refused(TOO_MANY_TAGS)
        self.subject = params.get("subject", "").strip()
        if self.subject and not comments.SUBJECT_KEY.fullmatch(self.subject):
            raise Refused(SUBJECT_TEXT)
        self.archived = params.get("archived", "") == "1"

    @property
    def none(self) -> bool:
        """Whether no filter is set (then the open page draws its table
        again by itself, every minute)."""
        return not (self.start or self.end or self.tags or self.subject or self.archived)


def _marked(user):
    """visible_comments() with `is_archived`: whether `user` archived the
    comment."""
    mark = CommentArchive.objects.filter(user=user, comment=OuterRef("pk"))
    return visible_comments(user).annotate(is_archived=Exists(mark))


def matching(user, filters: Filters):
    """The comments `user` sees that match `filters`, newest first."""
    rows = _marked(user)
    if not filters.archived:
        rows = rows.filter(is_archived=False)
    # a bound that no time can reach bounds nothing: every comment is after
    # the start of the first day there is, and before the end of the last
    start = _day_start(filters.start) if filters.start is not None else None
    if start is not None:
        rows = rows.filter(created_at__gte=start)
    if filters.end is not None and filters.end < date.max:
        end = _day_start(filters.end + timedelta(days=1))
        if end is not None:
            rows = rows.filter(created_at__lt=end)
    # every tag: INSTR, which tells Hot from hot (LIKE would not)
    for index, tag in enumerate(filters.tags):
        name = f"tag_{index}"
        rows = rows.annotate(**{name: StrIndex("tags_text", Value(f"\n{tag}\n"))})
        rows = rows.filter(**{f"{name}__gt": 0})
    if filters.subject:
        rows = rows.filter(subject_key=filters.subject)
    return rows


def _ids(text: str) -> list:
    """The ids of `ids` (comma separated numbers); Refused otherwise."""
    found = []
    for piece in (text or "").split(","):
        piece = piece.strip()
        if not piece:
            continue
        if not piece.isdigit() or len(piece) > 18:
            raise Refused(NOTHING_TICKED)
        found.append(int(piece))
        if len(found) > MAX_IDS:
            raise Refused(TOO_MANY_IDS)
    return found


def selection(request, params):
    """The comments a bulk action is about, newest first: with `all=1` every
    comment that matches the request's filters, else those of `ids`; always
    among the ones the person sees. Refused when there are none."""
    if params.get("all", "") == "1":
        rows = matching(request.user, Filters(params))
    else:
        ids = _ids(params.get("ids", ""))
        rows = _marked(request.user).filter(pk__in=ids) if ids else None
    if rows is None or not rows.exists():
        raise Refused(NOTHING_TICKED)
    return rows


def menus(user) -> dict:
    """What the filters offer: the tags and the subjects of the comments the
    person sees. {"tags": [...], "subjects": [{"key", "label"}]}"""
    rows = visible_comments(user)
    tags = set()
    for text in (rows.exclude(tags_text="").order_by()
                 .values_list("tags", flat=True).distinct()):
        try:
            tags.update(tag for tag in json.loads(text) if isinstance(tag, str))
        except (ValueError, TypeError):
            continue
    labels = {}
    for key, subject in (rows.exclude(subject_key="").order_by()
                         .values_list("subject_key", "subject").distinct()):
        labels[key] = labels.get(key) or subject
    subjects = [{"key": key, "label": label or f"(no code, key {key[:8]})"}
                for key, label in labels.items()]
    return {"tags": sorted(tags, key=lambda tag: (tag.casefold(), tag)),
            "subjects": sorted(subjects, key=lambda item: (item["label"].casefold(), item["key"]))}


# ---- the table ---------------------------------------------------------------------

def _table_row(row) -> dict:
    return {
        "pk": row.pk,
        "author": row.author,
        "created": row.created_at,
        "tags": row.tag_list(),
        "subject": row.subject,
        "module": row.module_label or row.module_id,
        "preview": row.preview,
        "replies": row.replies,
        "archived": bool(row.is_archived),
        "vanilla": row.source == "vanilla",
        "session": row.session_id,
    }


def _page_number(params) -> int:
    text = params.get("page", "").strip()
    if not text:
        return 1
    if not text.isdigit() or len(text) > 9:
        raise Refused(PAGE_TEXT)
    return max(1, int(text))


def table_context(user, filters: Filters, number: int) -> dict:
    """What _comments_table.html shows: page `number` (the last one when
    there are fewer) of the comments that match."""
    paginator = Paginator(matching(user, filters), PER_PAGE)
    page = paginator.get_page(number)
    return {
        "rows": [_table_row(row) for row in page.object_list],
        "pager": page,
        "pages": list(paginator.get_elided_page_range(page.number, on_each_side=2, on_ends=1)),
        "ellipsis": Paginator.ELLIPSIS,
        "count": paginator.count,
        "per_page": PER_PAGE,
        "filtered": not filters.none,
    }


def updated_text() -> str:
    """When the index was last brought up to date, for "Last updated"; ""
    before the first scan."""
    scanned = comments.last_scan()
    if scanned is None:
        return ""
    local = timezone.localtime(scanned)
    today = timezone.localdate() == local.date()
    return local.strftime("%H:%M:%S" if today else "%Y-%m-%d %H:%M:%S")


def last_report(user) -> str:
    """Where the person downloads the last report they made, while it is
    kept (a day); "" without one."""
    since = timezone.now() - timedelta(days=comments.REPORT_DAYS)
    action = (Action.objects.filter(user=user, kind="comment_report", status="done",
                                    created__gte=since).order_by("-pk").first())
    if action is None or not (comments.report_dir(action.pk) / "report.html").is_file():
        return ""
    return reverse("launcher:comments_report_file", args=[action.pk])


def _table_answer(request, filters: Filters, number: int, **more) -> JsonResponse:
    context = table_context(request.user, filters, number)
    data = {
        "html": render_to_string("launcher/_comments_table.html", context),
        "count": context["count"],
        "page": context["pager"].number,
        "updated": updated_text(),
        "last_report": last_report(request.user),
        **menus(request.user),
        **more,
    }
    return JsonResponse(data)


@require_GET
def comments_page(request):
    """The page, with the first page of the table and no filter set."""
    context = table_context(request.user, Filters(QueryDict("")), 1)
    context.update(menus(request.user))
    context.update(page="comments", updated=updated_text(),
                   last_report=last_report(request.user))
    return render(request, "launcher/comments.html", context)


@require_GET
def table(request):
    """The table again, from the rows as they are: {html, count, page,
    updated, last_report, tags, subjects}."""
    try:
        return _table_answer(request, Filters(request.GET), _page_number(request.GET))
    except Refused as refused:
        return _error(refused.text, 400)


def _plural(count: int, word: str) -> str:
    return f"{count} {word}" + ("" if count == 1 else "s")


@require_POST
def update(request):
    """Update: bring the rows up to date with the comment folders now, then
    the table (as table()), with `text`: what changed."""
    try:
        filters, number = Filters(request.POST), _page_number(request.POST)
    except Refused as refused:
        return _error(refused.text, 400)
    found = comments.scan(retry=True)
    changes = [f"{found[key]} {word}" for key, word in (
        ("added", "new"), ("changed", "changed"), ("removed", "removed")) if found[key]]
    text = ("Comments: " + ", ".join(changes) + "." if changes
            else "The comments are up to date.")
    return _table_answer(request, filters, number, text=text)


# ---- one comment --------------------------------------------------------------------

def _visible(request, pk):
    return _marked(request.user).filter(pk=pk).first()


def _detail_html(request, row) -> str | None:
    """The panel of `row` (_comment_detail.html); None when its files
    cannot be read."""
    detail = comments.detail(row)
    if detail is None:
        return None
    name = request.user.get_username()
    for reply in detail["replies"]:
        reply["mine"] = bool(reply["author"] and reply["author"] == name)
    module = row.module_label or row.module_id or "Comment"
    return render_to_string("launcher/_comment_detail.html", {
        "row": row,
        "detail": detail,
        "title": f"{module} - {row.subject}" if row.subject else module,
        "edited": bool(row.updated_at and row.created_at and row.updated_at > row.created_at),
        "archived": CommentArchive.objects.filter(user=request.user, comment=row).exists(),
        "can_edit": can_edit_comment(request.user, row),
        "tags_text": ", ".join(detail["tags"]),
    })


def _detail_answer(request, row, **more) -> JsonResponse:
    html = _detail_html(request, row)
    if html is None:
        # gone since the last scan: its row goes too, when its folder did
        comments.index_one(row)
        return _error(GONE, 404)
    return JsonResponse({"html": html, "id": row.pk, **more})


@require_GET
def detail(request, pk):
    """The panel of one comment: {html, id}."""
    row = _visible(request, pk)
    if row is None:
        return _error(NO_COMMENT, 404)
    return _detail_answer(request, row)


@require_GET
def comment_file(request, pk, name):
    """An image of a comment (its screenshot, a figure), under a name its
    record lists."""
    row = _visible(request, pk)
    folder = comments.folder_of(row) if row is not None else None
    meta = comments.read_meta(folder) if folder is not None else None
    if meta is None:
        return _error(NO_COMMENT, 404)
    screenshot, figures = comments.image_names(folder, meta)
    if name not in ([screenshot] if screenshot else []) + figures:
        return _error("This comment has no such image.", 404)
    try:
        handle = open(folder / name, "rb")
    except OSError:
        return _error(GONE, 404)
    kind = comments.IMAGE_TYPES[os.path.splitext(name)[1].lower()]
    response = FileResponse(handle, content_type=kind)
    response["X-Content-Type-Options"] = "nosniff"
    response["Cache-Control"] = "private, max-age=300"
    return response


def _rave_comment(command: str, folder, data: dict) -> dict:
    """`rave comment <command> <folder> --input=<file> --json`, the file
    holding `data` as JSON; what it printed. RaveError when it fails."""
    with tempfile.TemporaryDirectory(prefix="rave-comment-") as scratch:
        path = os.path.join(scratch, "input.json")
        with open(path, "w", encoding="utf-8") as handle:
            json.dump(data, handle)
        answer = rave_command().json(["comment", command, str(folder), f"--input={path}", "--json"])
    return answer if isinstance(answer, dict) else {}


def _folder_or_error(row):
    """(folder, None), or (None, the answer that says why not)."""
    if row is None:
        return None, _error(NO_COMMENT, 404)
    folder = comments.folder_of(row)
    if folder is None or not folder.is_dir():
        comments.index_one(row)
        return None, _error(GONE, 404)
    return folder, None


@require_POST
def edit(request, pk):
    """Change a comment's text (`comment`) and tags (`tags`, separated by
    commas or line breaks; none takes them all away): its session's owner
    or the launcher's owner (can_edit_comment()). {text, html, id}."""
    row = _visible(request, pk)
    folder, refused = _folder_or_error(row)
    if refused is not None:
        return refused
    if not can_edit_comment(request.user, row):
        return _error(EDIT_ONLY, 403)
    text = request.POST.get("comment", "").replace("\r\n", "\n").strip()
    if not text:
        return _error(EMPTY_COMMENT, 400)
    tags = comments.clean_tags(request.POST.get("tags", "").replace(",", "\n").split("\n"))
    try:
        _rave_comment("edit", folder, {"comment": text, "tags": tags})
    except RaveError as error:
        # rave may have written before it failed: the row says what is there
        comments.index_one(row)
        return _error(error.message, 502)
    row = comments.index_one(row)
    if row is None:
        return _error(GONE, 404)
    return _detail_answer(request, row, text="Saved the comment.")


@require_POST
def reply(request, pk):
    """Add a reply (`text`) to a comment a person sees, or, with `reply` (a
    reply's id), change the text of that reply, which only its author may.
    {text, html, id}."""
    row = _visible(request, pk)
    folder, refused = _folder_or_error(row)
    if refused is not None:
        return refused
    text = request.POST.get("text", "").replace("\r\n", "\n").strip()
    if not text:
        return _error(EMPTY_REPLY, 400)
    author = request.user.get_username()
    data = {"author": author, "text": text}
    ident = request.POST.get("reply", "").strip()
    if ident:
        if not comments.REPLY_ID.fullmatch(ident):
            return _error(NO_REPLY, 400)
        written = {item["id"]: item["author"] for item in comments.read_replies(folder)}
        if ident not in written:
            return _error(NO_REPLY, 404)
        if written[ident] != author:
            return _error(f"Only {written[ident]} can change this reply.", 403)
        data["id"] = ident
    try:
        _rave_comment("reply", folder, data)
    except RaveError as error:
        comments.index_one(row)
        return _error(error.message, 502)
    row = comments.index_one(row)
    if row is None:
        return _error(GONE, 404)
    return _detail_answer(request, row,
                          text="Saved the reply." if ident else "Added the reply.")


# ---- several comments ----------------------------------------------------------------

@require_POST
def archive(request):
    """Archive (`archive=1`) or unarchive (`archive=0`) the comments of
    selection(), for this person only. {text, count}."""
    try:
        rows = selection(request, request.POST)
    except Refused as refused:
        return _error(refused.text, 400)
    wanted = request.POST.get("archive", "1") != "0"
    ids = list(rows.values_list("pk", flat=True))
    if wanted:
        marked = set()
        for start in range(0, len(ids), 500):
            marked.update(
                CommentArchive.objects.filter(
                    user=request.user, comment_id__in=ids[start:start + 500]
                ).values_list("comment_id", flat=True)
            )
        new = [CommentArchive(user=request.user, comment_id=pk) for pk in ids if pk not in marked]
        CommentArchive.objects.bulk_create(new, batch_size=500, ignore_conflicts=True)
        count = len(new)
        text = f"Archived {_plural(count, 'comment')}." if count else "Archived already."
    else:
        count = 0
        for start in range(0, len(ids), 500):
            count += CommentArchive.objects.filter(
                user=request.user, comment_id__in=ids[start:start + 500]
            ).delete()[0]
        text = f"Unarchived {_plural(count, 'comment')}." if count else "Not archived."
    return JsonResponse({"text": text, "count": count})


def _stamp_name(prefix: str, suffix: str, moment=None) -> str:
    moment = timezone.localtime(moment) if moment is not None else timezone.localtime()
    return f"{prefix}-{moment.strftime('%Y%m%d-%H%M%S')}.{suffix}"


def _zip_folder(archive_file, folder, prefix: str) -> int:
    """Add the files of `folder` to an open zip under `prefix`; how many.
    Left out: hidden files and folders, links, and SKIPPED_ENDINGS."""
    added = 0
    for where, folders, names in os.walk(folder):
        folders[:] = sorted(name for name in folders
                            if not name.startswith(".") and not name.endswith(SKIPPED_ENDINGS))
        for name in sorted(names):
            path = os.path.join(where, name)
            if (name.startswith(".") or name.endswith(SKIPPED_ENDINGS)
                    or os.path.islink(path) or not os.path.isfile(path)):
                continue
            inside = os.path.relpath(path, folder).replace(os.sep, "/")
            try:
                archive_file.write(path, f"{prefix}/{inside}")
            except OSError:
                continue
            added += 1
    return added


def _back_with(request, text: str):
    """A download that cannot be given: back to the page, which shows why."""
    messages.error(request, text)
    return redirect("launcher:comments")


@require_GET
def export(request):
    """Export: a zip of the folders of the comments of selection(), as they
    are on disk: <session id>/<comment id>/... (vanilla RAVE's under
    vanilla/). The browser opens this address, so what goes wrong sends it
    back to the page with a message."""
    try:
        rows = selection(request, request.GET)
    except Refused as refused:
        return _back_with(request, refused.text)
    scratch = tempfile.TemporaryFile()
    added = 0
    try:
        with zipfile.ZipFile(scratch, "w", zipfile.ZIP_DEFLATED) as archive_file:
            for row in rows.iterator():
                folder = comments.folder_of(row)
                if folder is None or not folder.is_dir():
                    continue
                prefix = f"{row.session_id}/{row.comment_id}"
                if row.source == "vanilla":
                    prefix = f"vanilla/{prefix}"
                added += _zip_folder(archive_file, folder, prefix)
        if not added:
            scratch.close()
            return _back_with(request, GONE)
        scratch.seek(0)
    except Exception:
        scratch.close()
        raise
    return FileResponse(scratch, as_attachment=True, filename=_stamp_name("rave-comments", "zip"),
                        content_type="application/zip")


@require_POST
def report(request):
    """Report: one report of the comments of selection(), newest first, made
    by `rave comment report` as an Action (202 {action, text}); its toast
    says when it is ready, and report_file() gives it. `format`: html (one
    file) or zip (with the Markdown it was made from)."""
    kind = request.POST.get("format", "html")
    if kind not in REPORT_FORMATS:
        return _error(FORMAT_TEXT, 400)
    try:
        rows = selection(request, request.POST)
    except Refused as refused:
        return _error(refused.text, 400)
    folders = []
    for row in rows.iterator():
        folder = comments.folder_of(row)
        if folder is not None and folder.is_dir():
            folders.append(str(folder))
    if not folders:
        return _error(GONE, 404)
    action = new_action(request.user, "comment_report", kind, [])
    output = comments.report_dir(action.pk)
    try:
        # what an older report of the same number left (the numbers start
        # again with a new database) is never part of this one
        if output.exists():
            shutil.rmtree(output)
        output.mkdir(parents=True)
        with open(output / "input.json", "w", encoding="utf-8") as handle:
            json.dump({"comments": folders, "title": REPORT_TITLE,
                       "by": request.user.get_username()}, handle)
    except OSError as error:
        action.delete()
        return _error(f"The report's folder cannot be made: {error}", 500)
    action.words = json.dumps(["comment", "report", f"--output={output}",
                               f"--input={output / 'input.json'}", "--json"])
    action.save(update_fields=["words"])
    get_runner().submit(action)
    return JsonResponse(
        {"action": action.pk, "text": f"Making a report of {_plural(len(folders), 'comment')}...",
         "url": reverse("launcher:comments_report_file", args=[action.pk])}, status=202)


@require_GET
def report_file(request, pk):
    """The report an Action made, for the person who asked for it: report.html,
    or for a zip report the HTML, its Markdown and the images. The browser
    opens this address, so what goes wrong sends it back to the page."""
    action = Action.objects.filter(pk=pk, kind="comment_report", user=request.user,
                                   status="done").first()
    folder = comments.report_dir(pk)
    html = folder / "report.html"
    if action is None or not html.is_file():
        return _back_with(request, REPORT_GONE)
    if action.target != "zip":
        try:
            handle = open(html, "rb")
        except OSError:
            return _back_with(request, REPORT_GONE)
        response = FileResponse(
            handle, as_attachment=True, content_type="text/html",
            filename=_stamp_name("rave-comments-report", "html", action.created))
        response["X-Content-Type-Options"] = "nosniff"
        return response
    scratch = tempfile.TemporaryFile()
    try:
        with zipfile.ZipFile(scratch, "w", zipfile.ZIP_DEFLATED) as archive_file:
            archive_file.write(html, "report.html")
            if (folder / "report.md").is_file():
                archive_file.write(folder / "report.md", "report.md")
            if (folder / "report_images").is_dir():
                _zip_folder(archive_file, folder / "report_images", "report_images")
        scratch.seek(0)
    except OSError:
        scratch.close()
        return _back_with(request, REPORT_GONE)
    except Exception:
        scratch.close()
        raise
    return FileResponse(scratch, as_attachment=True, content_type="application/zip",
                        filename=_stamp_name("rave-comments-report", "zip", action.created))


# ---- reproduce -----------------------------------------------------------------------

@require_POST
def reproduce(request, pk):
    """Reproduce: a new RAVE session of the person, started at once, whose
    module the comment was made in gets the comment's saved pipeline
    settings (`rave job start --from-comment=<folder>`). Its profile is the
    person's default one; its group is the group of the comment's session
    when the person belongs to it (and it is enabled), else none; its host
    is 127.0.0.1 with HTTPS or from this Mac, else the address of this Mac
    the person reached the launcher at. 202 {action, text}."""
    user = request.user
    row = _visible(request, pk)
    folder, refused = _folder_or_error(row)
    if refused is not None:
        return refused
    if not row.has_settings:
        return _error(NO_SETTINGS.format(ident=row.comment_id), 400)
    if user.is_superuser:
        profile = default_profile_for(user)
        if profile is None:
            return _error(NO_PROFILE, 403)
    else:
        profile = allowed_profile(user)
        if profile is None:
            return _error(CANNOT_START, 403)
    group = None
    if row.group_id is not None and user.groups.filter(pk=row.group_id).exists():
        ok, group = resolve_session_group(user, row.group.name)
        if not ok:
            group = None
    https_active = bool(_https_base())
    host = "127.0.0.1" if https_active or _local(request) else remote_host(request)
    words = start_words(profile=profile, host=host, port="", session="",
                        owner=user.get_username(),
                        client=normal_address(request.META.get("REMOTE_ADDR", "")),
                        open_browser=_local(request) and not https_active,
                        from_comment=str(folder))
    action = new_action(user, "start", "", words, group=group)
    get_runner().submit(action)
    text = f"Starting a RAVE session with the settings of {row.comment_id}..."
    return JsonResponse({"action": action.pk, "text": text, "module": row.module_id},
                        status=202)
