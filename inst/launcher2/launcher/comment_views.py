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
--from-comment=<folder> and the profile the comment's session ran with
(reproduce_check()); when that profile is not known, or is not one the
person may use, the person chooses one (an answer 409 with the choices)
unless only one is theirs. Archive marks are the launcher's own
(CommentArchive), a person's each.

What the page does to comments is in functions of a person (edit_comment(),
reply_comment(), archive_comments(), export_response(), start_report(),
report_response(), reproduce_check(), image_response()), which the REST
API (launcher/comment_api.py) calls too: a remote launcher or `rave remote`
gets the page's own rules. They raise Problem with the answer's text and
status; render_detail() draws the panel, also from what a remote server
gave (launcher/remote_comment_views.py).
"""
import json
import os
import tempfile
import zipfile
import shutil
from datetime import date, datetime, timedelta, timezone as utc_zone
from urllib.parse import urlencode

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
    _match_profile,
    allowed_profile,
    can_edit_comment,
    default_profile_for,
    profile_choices,
    reproduce_profiles,
    resolve_session_group,
    visible_comments,
)
from .models import Action, CommentArchive, Session
from .net import normal_address
from .rave import RaveError, rave_command
from .remote_views import remote_rows
from .system import is_link
from .views import CANNOT_START, _error, _https_base, _local, remote_host

PER_PAGE = 25
REPORT_FORMATS = ("html", "zip")
REPORT_TITLE = "RAVE comments"
MAX_FILTER_TAGS = 50
MAX_IDS = 5000
# the longest subject code a filter takes (`subject_code`)
MAX_SUBJECT_CODE = 200

NO_COMMENT = "There is no such comment."
NO_IMAGE = "This comment has no such image."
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
# a Reproduce whose profile the person chooses: the names of the choices end it
UNKNOWN_PROFILE = ("The profile {ident} was made with is not known. Choose the profile for "
                   "the new session: {names}.")
OTHER_PROFILE = ("{ident} was made with a profile you cannot start sessions with here (it is "
                 "not listed, or not one of yours). Choose the profile for the new session: "
                 "{names}.")
NOT_YOURS = "Profile '{wanted}' is not available for {user}."
FORMAT_TEXT = "A report is one HTML file (html), or a zip with its Markdown (zip)."
REPORT_GONE = "That report is no longer kept. Make it again."
# files of a comment's folder that an export leaves out: locks and
# unfinished writes of `rave`, and hidden files
SKIPPED_ENDINGS = (".lock", ".tmp")


class Problem(Exception):
    """What a request cannot have: `text` says why, `status` is the HTTP
    status of the answer."""

    def __init__(self, text: str, status: int = 400):
        super().__init__(text)
        self.text = text
        self.status = status


class ChooseProfile(Problem):
    """A Reproduce that needs its profile chosen (status 409): `choices` are
    the profiles the person may take, as profile_choices() gives them; the
    same request with one of their names as `profile` starts."""

    def __init__(self, text: str, choices: list):
        super().__init__(text, 409)
        self.choices = choices


class Refused(Problem):
    """A request value that cannot be read: `text` says which, for a 400."""

    def __init__(self, text: str):
        super().__init__(text, 400)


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
    `archived=1` shows archived comments, and empty tags are left out.
    `subject_code` (the subject code itself, not its key) is the REST API's:
    `rave remote` knows the codes, the page sends keys."""

    def __init__(self, params):
        self.start = _day(params.get("from", ""))
        self.end = _day(params.get("to", ""))
        self.tags = comments.clean_tags(params.getlist("tag"))
        if len(self.tags) > MAX_FILTER_TAGS:
            raise Refused(TOO_MANY_TAGS)
        self.subject = params.get("subject", "").strip()
        if self.subject and not comments.SUBJECT_KEY.fullmatch(self.subject):
            raise Refused(SUBJECT_TEXT)
        # as the index keeps a code: spaces made one
        self.subject_code = " ".join(params.get("subject_code", "").split())
        if len(self.subject_code) > MAX_SUBJECT_CODE:
            raise Refused(SUBJECT_TEXT)
        self.archived = params.get("archived", "") == "1"

    @property
    def none(self) -> bool:
        """Whether no filter is set (then the open page draws its table
        again by itself, every minute)."""
        return not (self.start or self.end or self.tags or self.subject or self.subject_code
                    or self.archived)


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
    if filters.subject_code:
        rows = rows.filter(subject=filters.subject_code)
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


def selection_for(user, params):
    """The comments a bulk action of `user` is about, newest first: with
    `all=1` every comment that matches the filters of `params`, else those
    of `ids`; always among the ones the person sees. Refused when there are
    none."""
    if params.get("all", "") == "1":
        rows = matching(user, Filters(params))
    else:
        ids = _ids(params.get("ids", ""))
        rows = _marked(user).filter(pk__in=ids) if ids else None
    if rows is None or not rows.exists():
        raise Refused(NOTHING_TICKED)
    return rows


def selection(request, params):
    """selection_for() of the person of `request`."""
    return selection_for(request.user, params)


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


def when_text(moment) -> str:
    """A time as "Last updated" shows it: the time of day today, else the
    day too; "" for None."""
    if moment is None:
        return ""
    local = timezone.localtime(moment)
    today = timezone.localdate() == local.date()
    return local.strftime("%H:%M:%S" if today else "%Y-%m-%d %H:%M:%S")


def updated_text() -> str:
    """When the index was last brought up to date, for "Last updated"; ""
    before the first scan."""
    return when_text(comments.last_scan())


def last_report_action(user):
    """The Action of the last report the person made, while it is kept (a
    day); None without one."""
    since = timezone.now() - timedelta(days=comments.REPORT_DAYS)
    action = (Action.objects.filter(user=user, kind="comment_report", status="done",
                                    created__gte=since).order_by("-pk").first())
    if action is None or not (comments.report_dir(action.pk) / "report.html").is_file():
        return None
    return action


def last_report(user) -> str:
    """Where the person downloads the last report they made, while it is
    kept (a day); "" without one."""
    action = last_report_action(user)
    if action is None:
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
    """The page, with the first page of the table and no filter set. Its
    Server menu offers this Mac and the remote servers the person saved
    (Tools, Remote Server); `server` (one of them) opens the page on that
    server's comments, which the page then reads
    (launcher/remote_comment_views.py)."""
    servers = [item["name"] for item in remote_rows(request.user)]
    server = request.GET.get("server", "").strip()
    if server not in servers:
        server = ""
    if server:
        context = {"rows": [], "count": 0, "per_page": PER_PAGE, "tags": [], "subjects": [],
                   "note": f"Reading the comments of {server}...", "updated": "",
                   "last_report": ""}
    else:
        context = table_context(request.user, Filters(QueryDict("")), 1)
        context.update(menus(request.user))
        context.update(updated=updated_text(), last_report=last_report(request.user))
    context.update(page="comments", servers=servers, server=server)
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


def update_text(found: dict) -> str:
    """What an Update says of a scan (comments.scan()'s summary)."""
    changes = [f"{found[key]} {word}" for key, word in (
        ("added", "new"), ("changed", "changed"), ("removed", "removed")) if found[key]]
    return ("Comments: " + ", ".join(changes) + "." if changes
            else "The comments are up to date.")


@require_POST
def update(request):
    """Update: bring the rows up to date with the comment folders now, then
    the table (as table()), with `text`: what changed."""
    try:
        filters, number = Filters(request.POST), _page_number(request.POST)
    except Refused as refused:
        return _error(refused.text, 400)
    found = comments.scan(retry=True)
    return _table_answer(request, filters, number, text=update_text(found))


# ---- one comment --------------------------------------------------------------------

def _visible(request, pk):
    return _marked(request.user).filter(pk=pk).first()


def render_detail(row, detail: dict, *, archived: bool, can_edit: bool, file_url,
                  server: str = "") -> str:
    """The panel of a comment (_comment_detail.html): `row` has the fields
    of a Comment row the panel shows, `detail` is what comments.detail()
    gives, each reply with `mine`. `file_url(name)` is where the panel loads
    an image of the comment from; `server` names the remote server the
    comment is on ("" for this Mac's)."""
    module = row.module_label or row.module_id or "Comment"
    return render_to_string("launcher/_comment_detail.html", {
        "row": row,
        "detail": detail,
        "title": f"{module} - {row.subject}" if row.subject else module,
        "edited": bool(row.updated_at and row.created_at and row.updated_at > row.created_at),
        "archived": archived,
        "can_edit": can_edit,
        "tags_text": ", ".join(detail["tags"]),
        "screenshot_url": file_url(detail["screenshot"]) if detail["screenshot"] else "",
        "figure_urls": [file_url(name) for name in detail["figures"]],
        "server": server,
    })


def _detail_html(request, row) -> str | None:
    """The panel of `row` (_comment_detail.html); None when its files
    cannot be read."""
    detail = comments.detail(row)
    if detail is None:
        return None
    name = request.user.get_username()
    for reply in detail["replies"]:
        reply["mine"] = bool(reply["author"] and reply["author"] == name)
    return render_detail(
        row, detail,
        archived=CommentArchive.objects.filter(user=request.user, comment=row).exists(),
        can_edit=can_edit_comment(request.user, row),
        file_url=lambda image: reverse("launcher:comment_file", args=[row.pk, image]))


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


def image_response(row, name: str):
    """An image of `row` (its screenshot, a figure), under a name its record
    lists, as the answer; else the error answer (no such comment, no such
    image of it, a file that is gone)."""
    folder = comments.folder_of(row) if row is not None else None
    meta = comments.read_meta(folder) if folder is not None else None
    if meta is None:
        return _error(NO_COMMENT, 404)
    screenshot, figures = comments.image_names(folder, meta)
    if name not in ([screenshot] if screenshot else []) + figures:
        return _error(NO_IMAGE, 404)
    try:
        handle = open(folder / name, "rb")
    except OSError:
        return _error(GONE, 404)
    kind = comments.IMAGE_TYPES[os.path.splitext(name)[1].lower()]
    response = FileResponse(handle, content_type=kind)
    response["X-Content-Type-Options"] = "nosniff"
    response["Cache-Control"] = "private, max-age=300"
    return response


@require_GET
def comment_file(request, pk, name):
    """An image of a comment (its screenshot, a figure), under a name its
    record lists."""
    return image_response(_visible(request, pk), name)


def _rave_comment(command: str, folder, data: dict) -> dict:
    """`rave comment <command> <folder> --input=<file> --json`, the file
    holding `data` as JSON; what it printed. RaveError when it fails."""
    with tempfile.TemporaryDirectory(prefix="rave-comment-") as scratch:
        path = os.path.join(scratch, "input.json")
        with open(path, "w", encoding="utf-8") as handle:
            json.dump(data, handle)
        answer = rave_command().json(["comment", command, str(folder), f"--input={path}", "--json"])
    return answer if isinstance(answer, dict) else {}


def comment_folder(row):
    """The folder of a comment a person sees (`row`). Problem when there is
    no such comment (None), or when its folder is gone: then its row goes
    too, as the next scan would take it."""
    if row is None:
        raise Problem(NO_COMMENT, 404)
    folder = comments.folder_of(row)
    if folder is None or not folder.is_dir():
        comments.index_one(row)
        raise Problem(GONE, 404)
    return folder


def tag_list(value) -> list:
    """The tags an edit gives: a list of them (the REST API's), or one text
    with them separated by commas or line breaks (the page's form). None
    takes every tag away."""
    if isinstance(value, (list, tuple)):
        return comments.clean_tags([item for item in value if isinstance(item, str)])
    text = value if isinstance(value, str) else ""
    return comments.clean_tags(text.replace(",", "\n").split("\n"))


def _given_text(value) -> str:
    return value.replace("\r\n", "\n").strip() if isinstance(value, str) else ""


def edit_comment(user, row, text, tags):
    """Change the text and the tags (tag_list()) of the comment `row` as
    `user`, who must be its session's owner or the launcher's owner
    (can_edit_comment()). Gives the row read again; Problem otherwise."""
    folder = comment_folder(row)
    if not can_edit_comment(user, row):
        raise Problem(EDIT_ONLY, 403)
    text = _given_text(text)
    if not text:
        raise Problem(EMPTY_COMMENT, 400)
    try:
        _rave_comment("edit", folder, {"comment": text, "tags": tag_list(tags)})
    except RaveError as error:
        # rave may have written before it failed: the row says what is there
        comments.index_one(row)
        raise Problem(error.message, 502)
    row = comments.index_one(row)
    if row is None:
        raise Problem(GONE, 404)
    return row


def reply_comment(user, row, text, ident=""):
    """Add a reply of `user` to the comment `row`, or with `ident` (a reply's
    id) change the text of that reply, which only its author may. Gives (the
    row read again, what to say); Problem otherwise."""
    folder = comment_folder(row)
    text = _given_text(text)
    if not text:
        raise Problem(EMPTY_REPLY, 400)
    author = user.get_username()
    data = {"author": author, "text": text}
    ident = ident.strip() if isinstance(ident, str) else ""
    if ident:
        if not comments.REPLY_ID.fullmatch(ident):
            raise Problem(NO_REPLY, 400)
        written = {item["id"]: item["author"] for item in comments.read_replies(folder)}
        if ident not in written:
            raise Problem(NO_REPLY, 404)
        if written[ident] != author:
            raise Problem(f"Only {written[ident]} can change this reply.", 403)
        data["id"] = ident
    try:
        _rave_comment("reply", folder, data)
    except RaveError as error:
        comments.index_one(row)
        raise Problem(error.message, 502)
    row = comments.index_one(row)
    if row is None:
        raise Problem(GONE, 404)
    return row, ("Saved the reply." if ident else "Added the reply.")


@require_POST
def edit(request, pk):
    """Change a comment's text (`comment`) and tags (`tags`, separated by
    commas or line breaks; none takes them all away): its session's owner
    or the launcher's owner (can_edit_comment()). {text, html, id}."""
    try:
        row = edit_comment(request.user, _visible(request, pk),
                           request.POST.get("comment", ""), request.POST.get("tags", ""))
    except Problem as problem:
        return _error(problem.text, problem.status)
    return _detail_answer(request, row, text="Saved the comment.")


@require_POST
def reply(request, pk):
    """Add a reply (`text`) to a comment a person sees, or, with `reply` (a
    reply's id), change the text of that reply, which only its author may.
    {text, html, id}."""
    try:
        row, text = reply_comment(request.user, _visible(request, pk),
                                  request.POST.get("text", ""), request.POST.get("reply", ""))
    except Problem as problem:
        return _error(problem.text, problem.status)
    return _detail_answer(request, row, text=text)


# ---- several comments ----------------------------------------------------------------

def archive_comments(user, rows, wanted: bool) -> tuple:
    """Archive (`wanted`) or unarchive the comments `rows` for `user` only.
    Gives (what to say, how many marks changed)."""
    ids = list(rows.values_list("pk", flat=True))
    if wanted:
        marked = set()
        for start in range(0, len(ids), 500):
            marked.update(
                CommentArchive.objects.filter(
                    user=user, comment_id__in=ids[start:start + 500]
                ).values_list("comment_id", flat=True)
            )
        new = [CommentArchive(user=user, comment_id=pk) for pk in ids if pk not in marked]
        CommentArchive.objects.bulk_create(new, batch_size=500, ignore_conflicts=True)
        count = len(new)
        return (f"Archived {_plural(count, 'comment')}." if count else "Archived already."), count
    count = 0
    for start in range(0, len(ids), 500):
        count += CommentArchive.objects.filter(
            user=user, comment_id__in=ids[start:start + 500]
        ).delete()[0]
    return (f"Unarchived {_plural(count, 'comment')}." if count else "Not archived."), count


@require_POST
def archive(request):
    """Archive (`archive=1`) or unarchive (`archive=0`) the comments of
    selection(), for this person only. {text, count}."""
    try:
        rows = selection(request, request.POST)
    except Refused as refused:
        return _error(refused.text, 400)
    text, count = archive_comments(request.user, rows, request.POST.get("archive", "1") != "0")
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
                            if not name.startswith(".") and not name.endswith(SKIPPED_ENDINGS)
                            and not is_link(os.path.join(where, name)))
        for name in sorted(names):
            path = os.path.join(where, name)
            if (name.startswith(".") or name.endswith(SKIPPED_ENDINGS)
                    or is_link(path) or not os.path.isfile(path)):
                continue
            inside = os.path.relpath(path, folder).replace(os.sep, "/")
            try:
                archive_file.write(path, f"{prefix}/{inside}")
            except OSError:
                continue
            added += 1
    return added


def _back_with(request, text: str, server: str = ""):
    """A download that cannot be given: back to the page (on the comments
    of `server`, a remote server), which shows why."""
    messages.error(request, text)
    if server:
        return redirect(reverse("launcher:comments") + "?" + urlencode({"server": server}))
    return redirect("launcher:comments")


def export_response(rows):
    """Export: a zip of the folders of the comments `rows`, as they are on
    disk: <session id>/<comment id>/... (vanilla RAVE's under vanilla/), as
    a download. Problem when no file of them is there."""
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
            raise Problem(GONE, 404)
        scratch.seek(0)
    except BaseException:
        scratch.close()
        raise
    return FileResponse(scratch, as_attachment=True, filename=_stamp_name("rave-comments", "zip"),
                        content_type="application/zip")


@require_GET
def export(request):
    """Export of the comments of selection() (export_response()). The
    browser opens this address, so what goes wrong sends it back to the
    page with a message."""
    try:
        return export_response(selection(request, request.GET))
    except Problem as problem:
        return _back_with(request, problem.text)


def report_text(count: int) -> str:
    """What the start of a report of `count` comments says."""
    return f"Making a report of {_plural(count, 'comment')}..."


def start_report(user, rows, kind: str) -> tuple:
    """Start one report of the comments `rows` (newest first) for `user`,
    made by `rave comment report` as an Action (kind comment_report, target
    `kind`: html, one file, or zip, with the Markdown it was made from); its
    toast says when it is ready, and report_response() gives it. Gives (the
    Action, how many comments); Problem when no folder of them is there, or
    when the report's folder cannot be made."""
    folders = []
    for row in rows.iterator():
        folder = comments.folder_of(row)
        if folder is not None and folder.is_dir():
            folders.append(str(folder))
    if not folders:
        raise Problem(GONE, 404)
    action = new_action(user, "comment_report", kind, [])
    output = comments.report_dir(action.pk)
    try:
        # what an older report of the same number left (the numbers start
        # again with a new database) is never part of this one
        if output.exists():
            shutil.rmtree(output)
        output.mkdir(parents=True)
        with open(output / "input.json", "w", encoding="utf-8") as handle:
            json.dump({"comments": folders, "title": REPORT_TITLE,
                       "by": user.get_username()}, handle)
    except OSError as error:
        action.delete()
        raise Problem(f"The report's folder cannot be made: {error}", 500)
    action.words = json.dumps(["comment", "report", f"--output={output}",
                               f"--input={output / 'input.json'}", "--json"])
    action.save(update_fields=["words"])
    get_runner().submit(action)
    return action, len(folders)


@require_POST
def report(request):
    """Report: one report of the comments of selection() (start_report()),
    202 {action, text, url}. `format`: html or zip."""
    kind = request.POST.get("format", "html")
    if kind not in REPORT_FORMATS:
        return _error(FORMAT_TEXT, 400)
    try:
        action, count = start_report(request.user, selection(request, request.POST), kind)
    except Problem as problem:
        return _error(problem.text, problem.status)
    return JsonResponse(
        {"action": action.pk, "text": report_text(count),
         "url": reverse("launcher:comments_report_file", args=[action.pk])}, status=202)


def report_response(user, pk):
    """The report the Action `pk` of `user` made, as a download: report.html,
    or for a zip report the HTML, its Markdown and the images; None when it
    is not kept (or not made yet, or not theirs)."""
    action = Action.objects.filter(pk=pk, kind="comment_report", user=user,
                                   status="done").first()
    folder = comments.report_dir(pk)
    html = folder / "report.html"
    if action is None or not html.is_file():
        return None
    if action.target != "zip":
        try:
            handle = open(html, "rb")
        except OSError:
            return None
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
        return None
    except Exception:
        scratch.close()
        raise
    return FileResponse(scratch, as_attachment=True, content_type="application/zip",
                        filename=_stamp_name("rave-comments-report", "zip", action.created))


@require_GET
def report_file(request, pk):
    """The report an Action made, for the person who asked for it
    (report_response()). The browser opens this address, so what goes wrong
    sends it back to the page."""
    response = report_response(request.user, pk)
    return response if response is not None else _back_with(request, REPORT_GONE)


# ---- reproduce -----------------------------------------------------------------------

def comment_profile(row) -> str:
    """The path of the profile the session of the comment `row` ran with:
    the one its row kept (comments.py), else its session's (Session); ""
    when neither names one."""
    if row.profile:
        return row.profile
    found = Session.objects.filter(pk=row.session_id).values_list("profile", flat=True).first()
    return found or ""


def reproduce_check(user, row, wanted: str = "", remote: bool = False) -> tuple:
    """What a Reproduce of the comment `row` by `user` starts from: (its
    folder, the profile's path, the profile's label, the group).

    The profiles the person may use are reproduce_profiles() (`remote`: a
    request of the REST API). The profile is the one the comment's session
    ran with (comment_profile()) when it is one of them; else the one named
    `wanted` (a name or label of profile_choices()); else the only one.
    Several and none named: ChooseProfile, whose choices mark the person's
    default (on the pages, for someone who is not a superuser, the profile
    Apps starts them with). The group is the group of the comment's session
    when the person belongs to it (and it is enabled), else None. Problem
    when the comment has no saved pipeline settings, when the person may not
    start sessions, or when `wanted` is not one of theirs."""
    folder = comment_folder(row)
    if not row.has_settings:
        raise Problem(NO_SETTINGS.format(ident=row.comment_id), 400)
    rows = reproduce_profiles(user, remote)
    if not rows:
        raise Problem(NO_PROFILE if user.is_superuser else CANNOT_START, 403)
    default = (default_profile_for(user) if user.is_superuser or remote
               else allowed_profile(user))
    choices = profile_choices(rows, default)
    recorded = comment_profile(row)
    chosen = _match_profile(recorded, rows) if recorded else None
    if chosen is None and wanted:
        named = [found for found, item in zip(rows, choices)
                 if wanted in (item["name"], item["label"])]
        if not named:
            raise Problem(NOT_YOURS.format(wanted=wanted, user=user.get_username()), 403)
        chosen = named[0]
    if chosen is None and len(rows) == 1:
        chosen = rows[0]
    if chosen is None:
        text = OTHER_PROFILE if recorded else UNKNOWN_PROFILE
        names = ", ".join(item["name"] for item in choices)
        raise ChooseProfile(text.format(ident=row.comment_id, names=names), choices)
    label = choices[rows.index(chosen)]["label"]
    group = None
    if row.group_id is not None and user.groups.filter(pk=row.group_id).exists():
        ok, group = resolve_session_group(user, row.group.name)
        if not ok:
            group = None
    return folder, chosen.path, label, group


def reproduce_text(row, label: str) -> str:
    """What the start of a Reproduce of `row` with the profile labelled
    `label` says."""
    return f"Starting a RAVE session with the settings of {row.comment_id} (profile: {label})..."


def reproduce_refused(problem: Problem) -> JsonResponse:
    """The answer to a Reproduce that cannot start: its text, and for
    ChooseProfile the choices."""
    if isinstance(problem, ChooseProfile):
        return JsonResponse({"error": problem.text, "choices": problem.choices}, status=409)
    return _error(problem.text, problem.status)


@require_POST
def reproduce(request, pk):
    """Reproduce: a new RAVE session of the person, started at once, whose
    module the comment was made in gets the comment's saved pipeline
    settings (`rave job start --from-comment=<folder>`), with the profile
    and the group of reproduce_check() (the field `profile`: the name the
    person chose); its host is 127.0.0.1 with HTTPS or from this Mac, else
    the address of this Mac the person reached the launcher at. 202 {action,
    text, module}; 409 {error, choices} when the person is to choose the
    profile."""
    user = request.user
    row = _visible(request, pk)
    try:
        folder, profile, label, group = reproduce_check(
            user, row, wanted=request.POST.get("profile", "").strip())
    except Problem as problem:
        return reproduce_refused(problem)
    https_active = bool(_https_base())
    host = "127.0.0.1" if https_active or _local(request) else remote_host(request)
    words = start_words(profile=profile, host=host, port="", session="",
                        owner=user.get_username(),
                        client=normal_address(request.META.get("REMOTE_ADDR", "")),
                        open_browser=_local(request) and not https_active,
                        from_comment=str(folder))
    action = new_action(user, "start", "", words, group=group)
    get_runner().submit(action)
    return JsonResponse({"action": action.pk, "text": reproduce_text(row, label),
                         "module": row.module_id}, status=202)
