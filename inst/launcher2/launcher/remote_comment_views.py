"""The Comments page with a remote server chosen in its Server menu: the
comments of a RAVE launcher the person saved under Tools > Remote Server,
read through that server's REST API (launcher/comment_api.py) with the
person's token for it (client_for_user_remote()). The server applies its
own rules to the token's account: the comments it sees there, and what it
may do with them.

Each view answers as its twin in launcher/comment_views.py does, drawn
from the server's JSON with the same templates, so the page's script only
changes the base of its addresses (/comments/remote/<server>/). An image,
an export and a report pass through as the server sends them: an image
only as one of the image types a comment has, an export or a report only
as a download. A report and a Reproduce wait for the server in an Action
(kinds remote_report and remote_reproduce, launcher/actions.py), whose
toast says when the report is ready, or where the new session runs.

A server that cannot be reached, that refuses the token, or whose
launcher has no comments API yet (404) gets a note in place of the table;
a filter the server refuses is an error, as on this Mac's comments.
"""
import email.message
import os
import re
from types import SimpleNamespace

from django.core.paginator import Paginator
from django.http import FileResponse, JsonResponse
from django.template.loader import render_to_string
from django.urls import reverse
from django.views.decorators.http import require_GET, require_POST

from . import comments
from .actions import get_runner, new_action
from .comment_views import (
    FORMAT_TEXT, PER_PAGE, REPORT_FORMATS, _back_with, _plural, render_detail, when_text,
)
from .remote_client import RemoteError, client_for_user_remote, get_remote_cache
from .views import _error

OLD_SERVER = ("{server} does not offer its comments yet: its RAVE launcher needs an "
              "update.")
NOT_A_COMMENT = "Its answer is not a comment."
NOT_A_REPORT = "Its answer is not a report."
NOT_AN_EXPORT = "Its answer is not a zip of comments."
NOT_AN_IMAGE = "Its answer is not an image."
NOT_A_JOB = "Its answer names no job."

# what the page's requests carry on to the server
FILTERS = ("from", "to", "tag", "subject", "subject_code", "archived")
SELECTION = FILTERS + ("ids", "all")
IMAGE_KINDS = frozenset(comments.IMAGE_TYPES.values())
# the files a server may send, with the name of one that has none
EXPORT_KINDS = {"application/zip": "rave-comments.zip"}
REPORT_KINDS = {"text/html": "rave-comments-report.html",
                "application/zip": "rave-comments-report.zip"}
# a job of the server: an id the toasts can keep (40 characters at most)
JOB_ID = re.compile(r"job-[A-Za-z0-9_.-]{1,36}")


# ---- values the server gave -------------------------------------------------------------

def _str(value) -> str:
    return value if isinstance(value, str) else ""


def _int(value) -> int:
    return value if isinstance(value, int) and not isinstance(value, bool) else 0


def _strings(value) -> list:
    return [item for item in value if isinstance(item, str)] if isinstance(value, list) else []


def _dicts(value) -> list:
    return [item for item in value if isinstance(item, dict)] if isinstance(value, list) else []


def _profile_choices(value) -> list:
    """The profiles a server offers to choose from ({name, label, default}
    each, as its launcher/auth.py profile_choices() gives them): the items
    with a name, as text, and a flag."""
    return [{"name": item["name"], "label": _str(item.get("label")) or item["name"],
             "default": item.get("default") is True}
            for item in _dicts(value) if _str(item.get("name"))]


def _cell(value) -> str:
    return "" if value is None else str(value)


def _when(value):
    """An ISO time the server gave, as an aware time; None when it is not one."""
    return comments.parse_time(value) if isinstance(value, str) and value else None


def _yes(value) -> bool:
    return value is True


# ---- talking to the server --------------------------------------------------------------

def _client(request, server: str):
    """The client of a server the person saved; RemoteError when there is
    none, or when its token cannot be read."""
    return client_for_user_remote(request.user, server)[1]


def _failed(server: str, error: RemoteError) -> JsonResponse:
    """The error answer of a request the server refused, or could not
    answer: its words, with its status when that is an error's."""
    status = error.status if error.status and error.status >= 400 else 502
    return _error(f"{server}: {error.message}", status)


def _wanted(params, names) -> list:
    """The (name, value) pairs of `params` that the server is to get."""
    return [(name, value) for name in names for value in params.getlist(name)]


# ---- the table --------------------------------------------------------------------------

def _table_row(item: dict) -> dict:
    """A row of _comments_table.html from a comment of the server's table."""
    return {
        "pk": item["id"],
        "author": _str(item.get("author")),
        "created": _when(item.get("created")),
        "tags": _strings(item.get("tags")),
        "subject": _str(item.get("subject")),
        "module": _str(item.get("module")),
        "preview": _str(item.get("preview")),
        "replies": _int(item.get("replies")),
        "archived": _yes(item.get("archived")),
        "vanilla": _yes(item.get("vanilla")),
        "session": _str(item.get("session")),
    }


def _table_answer(server: str, data: dict, params, **more) -> JsonResponse:
    """The table of the server's comments (its `comments/` answer), as
    comment_views.table() answers: {html, count, page, updated,
    last_report, tags, subjects}. The pages are numbered as the server
    numbers them."""
    items = [item for item in _dicts(data.get("comments")) if _int(item.get("id")) > 0]
    count = max(_int(data.get("count")), len(items))
    per_page = _int(data.get("per_page")) or PER_PAGE
    paginator = Paginator(range(count), per_page)
    page = paginator.get_page(_int(data.get("page")) or 1)
    context = {
        "rows": [_table_row(item) for item in items],
        "pager": page,
        "pages": list(paginator.get_elided_page_range(page.number, on_each_side=2, on_ends=1)),
        "ellipsis": Paginator.ELLIPSIS,
        "count": count,
        "per_page": per_page,
        "filtered": any(params.get(name, "") for name in FILTERS),
    }
    report = _int(data.get("last_report"))
    subjects = [{"key": item["key"], "label": _str(item.get("label")) or item["key"]}
                for item in _dicts(data.get("subjects")) if isinstance(item.get("key"), str)]
    return JsonResponse({
        "html": render_to_string("launcher/_comments_table.html", context),
        "count": count,
        "page": page.number,
        "updated": when_text(_when(data.get("updated"))),
        "last_report": (reverse("launcher:remote_comments_report_file", args=[server, report])
                        if report > 0 else ""),
        "tags": _strings(data.get("tags")),
        "subjects": subjects,
        **more,
    })


def _note_answer(note: str) -> JsonResponse:
    """The table's place with `note` in it, when the server's comments
    cannot be read."""
    context = {"rows": [], "note": note, "count": 0, "per_page": PER_PAGE}
    return JsonResponse({
        "html": render_to_string("launcher/_comments_table.html", context),
        "count": 0, "page": 1, "updated": "", "last_report": "", "tags": [], "subjects": [],
    })


def _read_table(request, server: str, params, update: bool = False) -> JsonResponse:
    """The server's table with the filters and the page of `params`;
    `update` makes the server look for new and changed comments first."""
    try:
        client = _client(request, server)
    except RemoteError as error:
        return _note_answer(f"{server}: {error.message}")
    more = {}
    try:
        if update:
            more["text"] = _str(client.comments_update().get("text"))
        data = client.comments(_wanted(params, FILTERS + ("page",)))
    except RemoteError as error:
        if error.status == 400:
            return _failed(server, error)
        if error.status == 404:
            return _note_answer(OLD_SERVER.format(server=server))
        return _note_answer(f"{server}: {error.message}")
    return _table_answer(server, data, params, **more)


@require_GET
def table(request, server):
    """The table of a server's comments: as comment_views.table()."""
    return _read_table(request, server, request.GET)


@require_POST
def update(request, server):
    """Update on a server: it looks for new and changed comments now, then
    the table, with `text`: what changed."""
    return _read_table(request, server, request.POST, update=True)


# ---- one comment ------------------------------------------------------------------------

def _detail_table(item: dict) -> dict:
    rows = item.get("rows") if isinstance(item.get("rows"), list) else []
    header = item.get("header") if isinstance(item.get("header"), list) else []
    return {"name": _str(item.get("name")), "header": [_cell(cell) for cell in header],
            "rows": [[_cell(cell) for cell in line] for line in rows if isinstance(line, list)],
            "more": _yes(item.get("more"))}


def _panel(server: str, data: dict) -> str | None:
    """The panel (render_detail()) of a comment as the server gave it
    (comment_api.detail_data()); None when its answer is not a comment."""
    pk = _int(data.get("id"))
    if pk <= 0:
        return None
    row = SimpleNamespace(
        pk=pk, author=_str(data.get("author")), created_at=_when(data.get("created")),
        updated_at=_when(data.get("updated")), module_label=_str(data.get("module_label")),
        module_id=_str(data.get("module_id")), subject=_str(data.get("subject")),
        figures=_int(data.get("figures_count")), tables=_int(data.get("tables_count")),
        session_id=_str(data.get("session")), comment_id=_str(data.get("comment_id")),
        source="vanilla" if _yes(data.get("vanilla")) else "launcher",
        has_settings=_yes(data.get("has_settings")))
    detail = {
        "text": _str(data.get("comment")),
        "tags": _strings(data.get("tags")),
        "project": _str(data.get("project")),
        "area": _str(data.get("area")),
        "selection": _str(data.get("selection")),
        "screenshot": _str(data.get("screenshot")),
        "figures": _strings(data.get("figures")),
        "tables": [_detail_table(item) for item in _dicts(data.get("tables"))],
        "inputs": [{"name": _str(item.get("name")), "value": _str(item.get("value"))}
                   for item in _dicts(data.get("inputs"))],
        "outputs": [{"name": _str(item.get("name")), "state": _str(item.get("state"))}
                    for item in _dicts(data.get("outputs"))],
        "settings": _str(data.get("settings")),
        "replies": [{"id": _str(item.get("id")), "author": _str(item.get("author")),
                     "created": _when(item.get("created_at")),
                     "created_at": _str(item.get("created_at")),
                     "edited": _yes(item.get("edited")), "mine": _yes(item.get("mine")),
                     "text": _str(item.get("text"))}
                    for item in _dicts(data.get("replies"))],
    }
    return render_detail(
        row, detail, archived=_yes(data.get("archived")), can_edit=_yes(data.get("can_edit")),
        file_url=lambda name: reverse("launcher:remote_comment_file", args=[server, pk, name]),
        server=server)


def _panel_answer(server: str, data: dict, **more) -> JsonResponse:
    html = _panel(server, data)
    if html is None:
        return _error(f"{server}: {NOT_A_COMMENT}", 502)
    return JsonResponse({"html": html, "id": _int(data.get("id")), **more})


@require_GET
def detail(request, server, pk):
    """The panel of one of a server's comments: {html, id}."""
    try:
        data = _client(request, server).comment(pk)
    except RemoteError as error:
        return _failed(server, error)
    return _panel_answer(server, data)


@require_POST
def edit(request, server, pk):
    """Change a comment's text and tags on the server, where its rules say
    who may. {text, html, id}."""
    try:
        data = _client(request, server).comment_edit(
            pk, request.POST.get("comment", ""), request.POST.get("tags", ""))
    except RemoteError as error:
        return _failed(server, error)
    return _panel_answer(server, data, text=_str(data.get("text")) or "Saved the comment.")


@require_POST
def reply(request, server, pk):
    """A reply on the server, of the token's account, or with `reply` a
    change of one of its replies. {text, html, id}."""
    try:
        data = _client(request, server).comment_reply(
            pk, request.POST.get("text", ""), request.POST.get("reply", ""))
    except RemoteError as error:
        return _failed(server, error)
    return _panel_answer(server, data, text=_str(data.get("text")) or "Added the reply.")


def _sent_name(answer, fallback: str) -> str:
    """The file name the server gave its file, made safe; else `fallback`."""
    message = email.message.Message()
    message["Content-Disposition"] = answer.headers.get("Content-Disposition", "") or ""
    name = os.path.basename(message.get_filename() or "")
    name = re.sub(r"[^A-Za-z0-9._-]+", "_", name).strip("._")
    return name or fallback


def _passed_on(answer, kinds, *, download: bool):
    """The file the server sent (`answer`, an open response), passed on as
    it comes, when its type is one of `kinds` (a download then gets the
    name the server gave it, else the name `kinds` has for its type); None
    otherwise, its response closed."""
    kind = (answer.headers.get("Content-Type", "") or "").split(";", 1)[0].strip().lower()
    if kind not in kinds:
        answer.close()
        return None
    if download:
        response = FileResponse(answer, content_type=kind, as_attachment=True,
                                filename=_sent_name(answer, kinds[kind]))
    else:
        response = FileResponse(answer, content_type=kind)
    length = answer.headers.get("Content-Length", "") or ""
    if length.isdigit():
        response["Content-Length"] = length
    response["X-Content-Type-Options"] = "nosniff"
    return response


@require_GET
def comment_file(request, server, pk, name):
    """An image of one of a server's comments (its screenshot, a figure)."""
    try:
        answer = _client(request, server).comment_file(pk, name)
    except RemoteError as error:
        return _failed(server, error)
    response = _passed_on(answer, IMAGE_KINDS, download=False)
    if response is None:
        return _error(f"{server}: {NOT_AN_IMAGE}", 502)
    response["Cache-Control"] = "private, max-age=300"
    return response


# ---- several comments -------------------------------------------------------------------

@require_POST
def archive(request, server):
    """Archive (`archive=1`) or unarchive (0) comments on the server, for
    the token's account. {text, count}."""
    try:
        data = _client(request, server).comments_archive(
            _wanted(request.POST, SELECTION + ("archive",)))
    except RemoteError as error:
        return _failed(server, error)
    return JsonResponse({"text": _str(data.get("text")), "count": _int(data.get("count"))})


@require_GET
def export(request, server):
    """Export: the zip of the folders of the server's comments, as the
    server makes it. The browser opens this address, so what goes wrong
    sends it back to the page (on that server), with a message."""
    try:
        answer = _client(request, server).comments_export(_wanted(request.GET, SELECTION))
    except RemoteError as error:
        return _back_with(request, f"{server}: {error.message}", server)
    response = _passed_on(answer, EXPORT_KINDS, download=True)
    return response if response is not None else _back_with(
        request, f"{server}: {NOT_AN_EXPORT}", server)


@require_POST
def report(request, server):
    """Report: the server makes one report of its comments, in its own
    queue; an Action of kind remote_report waits for it, and its toast says
    when it is ready. 202 {action, text, url}: `url` downloads it."""
    kind = request.POST.get("format", "html")
    if kind not in REPORT_FORMATS:
        return _error(FORMAT_TEXT, 400)
    try:
        data = _client(request, server).comments_report(
            _wanted(request.POST, SELECTION) + [("format", kind)])
    except RemoteError as error:
        return _failed(server, error)
    made = _int(data.get("action"))
    if made <= 0:
        return _error(f"{server}: {NOT_A_REPORT}", 502)
    count = _int(data.get("count"))
    action = new_action(request.user, "remote_report", server,
                        [server, str(made), kind, str(count)])
    get_runner().submit(action)
    return JsonResponse({
        "action": action.pk,
        "text": f"Making a report of {_plural(count, 'comment')} on {server}...",
        "url": reverse("launcher:remote_comments_report_file", args=[server, made]),
    }, status=202)


@require_GET
def report_file(request, server, pk):
    """A report the server made for the token's account, while it keeps it
    (a day). The browser opens this address, so what goes wrong sends it
    back to the page (on that server)."""
    try:
        answer = _client(request, server).comment_report_file(pk)
    except RemoteError as error:
        return _back_with(request, f"{server}: {error.message}", server)
    response = _passed_on(answer, REPORT_KINDS, download=True)
    return response if response is not None else _back_with(
        request, f"{server}: {NOT_A_REPORT}", server)


# ---- reproduce --------------------------------------------------------------------------

@require_POST
def reproduce(request, server, pk):
    """Reproduce on the server: a new RAVE session there of the token's
    account, with its own rules for the profile and the group, whose module
    gets the comment's saved pipeline settings; `profile` (a name the server
    offered) goes on to it. An Action of kind remote_reproduce waits until
    it runs; its toast names the job and where the session runs. 202
    {action, text, module}; 409 {error, choices} when the server asks for
    the profile, with the choices it gave."""
    try:
        data = _client(request, server).comment_reproduce(
            pk, profile=request.POST.get("profile", "").strip())
    except RemoteError as error:
        choices = _profile_choices(error.data.get("choices")) if error.status == 409 else []
        if choices:
            return JsonResponse({"error": f"{server}: {error.message}", "choices": choices},
                                status=409)
        return _failed(server, error)
    job = _str(data.get("job"))
    if not JOB_ID.fullmatch(job):
        return _error(f"{server}: {NOT_A_JOB}", 502)
    comment = _str(data.get("comment_id"))
    profile = _str(data.get("profile"))
    # Apps lists the new session under the server
    get_remote_cache().invalidate(request.user.get_username(), server)
    action = new_action(request.user, "remote_reproduce", job, [server, job, comment])
    get_runner().submit(action)
    return JsonResponse({
        "action": action.pk,
        "text": f"Starting a RAVE session on {server} with the settings of "
                f"{comment or 'the comment'}" + (f" (profile: {profile})..." if profile else "..."),
        "module": _str(data.get("module")),
    }, status=202)
