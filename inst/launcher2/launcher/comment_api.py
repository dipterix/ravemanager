"""Host REST API for comments (`/api/v1/comments/...`): what the Comments
page shows and does, for a remote launcher (its Comments page with this
server chosen) and for `rave remote ... comment`.

Every view takes only `Authorization: Bearer rave_token_...`
(api_token_required("remote") of launcher/api_views.py) and runs as the
account the token belongs to, under the page's own rules, whose code it
shares (launcher/comment_views.py): visible_comments() for what the account
sees, can_edit_comment() for edits, the same filters, selections, actions
and texts. Answers are JSON, except an image, an export and a report,
which are the files themselves.

A comment is named by its row number (`id`, what the list gives) or by its
name (comment-<yymmddTHHMMSS>-<4 characters>) when exactly one comment the
account sees has it. Times are ISO 8601 with their offset. A POST takes a
JSON object (or form fields): `ids` a list or a comma separated text, `tag`
a list.

  GET  comments/                 the table: from, to, tag (repeated), subject
                                 (a key) or subject_code, archived=1, page
  POST comments/update/          look for new and changed comments now
  POST comments/archive/         ids or all=1 with the filters; archive 1|0
  GET  comments/export/          the zip of the folders (ids or all=1)
  POST comments/report/          start a report (format html|zip), 202
  GET  comments/report/<id>/     how that report is doing
  GET  comments/report/<id>/file/  the report, once made (kept a day)
  GET  comments/<c>/             one comment, as its panel shows it
  GET  comments/<c>/file/<name>  an image of it (its screenshot, a figure)
  POST comments/<c>/edit/        {comment, tags}: its text and tags
  POST comments/<c>/reply/       {text, reply}: a reply, or a change of one
  POST comments/<c>/reproduce/   {profile}: a new session with its settings, 202 job;
                                 409 {error, choices} when a profile is to be chosen,
                                 409 {error} when the session limit refuses it
"""
from django.core.paginator import Paginator
from django.http import JsonResponse, QueryDict
from django.views.decorators.http import require_GET, require_POST

from . import comments, limits
from .actions import action_toast, start_words
from .api_views import _api_session_host, _body, _error, _serialize_rave_job, api_token_required
from .auth import can_edit_comment
from .comment_views import (
    FORMAT_TEXT, GONE, NO_COMMENT, PER_PAGE, REPORT_FORMATS, REPORT_GONE, Filters, Problem,
    _marked, _page_number, archive_comments, edit_comment, export_response, image_response,
    last_report_action, matching, menus, report_response, report_text, reply_comment,
    reproduce_check, reproduce_refused, reproduce_text, selection_for, start_report,
    update_text,
)
from .models import Action, CommentArchive, PendingSessionGroup
from .net import normal_address
from .poller import get_poller
from .rave import RaveError, rave_command
from .views import _https_base

TWO_NAMED = "Two comments are named {name}: name it by the number the list gives."
NO_REPORT = "There is no such report."


def _iso(moment) -> str:
    return moment.isoformat() if moment is not None else ""


def _text(value) -> str:
    """A JSON value as a form field: true/false as 1/0, null as ""."""
    if value is None:
        return ""
    if isinstance(value, bool):
        return "1" if value else "0"
    return str(value)


def _params(request) -> QueryDict:
    """The values of a request as the page's code reads them (get(),
    getlist()): the query of a GET; a POST's JSON object (`ids` given as a
    list becomes the comma separated text the page sends; any other list
    stays a list, as `tag`) or its form fields. ValueError when the JSON
    cannot be read."""
    if request.method == "GET":
        return request.GET
    content_type = (request.content_type or "").split(";", 1)[0].strip().lower()
    if content_type != "application/json":
        return request.POST
    params = QueryDict(mutable=True)
    for key, value in _body(request).items():
        if key == "ids" and isinstance(value, list):
            params[key] = ",".join(_text(item) for item in value)
        elif isinstance(value, list):
            params.setlist(key, [_text(item) for item in value])
        else:
            params[key] = _text(value)
    return params


def _comment(user, ident: str):
    """The comment `ident` names among those `user` sees, with
    `is_archived`; None when it names none. Problem when two comments have
    the name."""
    rows = _marked(user)
    if ident.isdigit() and len(ident) <= 18:
        return rows.filter(pk=int(ident)).first()
    if comments.COMMENT_ID.fullmatch(ident):
        found = list(rows.filter(comment_id=ident)[:2])
        if len(found) > 1:
            raise Problem(TWO_NAMED.format(name=ident), 409)
        return found[0] if found else None
    return None


def _archived(user, row) -> bool:
    marked = getattr(row, "is_archived", None)
    if marked is None:
        marked = CommentArchive.objects.filter(user=user, comment=row).exists()
    return bool(marked)


def row_data(row, archived: bool) -> dict:
    """What the table shows of a comment, with its names."""
    return {
        "id": row.pk,
        "comment_id": row.comment_id,
        "session": row.session_id,
        "author": row.author,
        "created": _iso(row.created_at),
        "tags": row.tag_list(),
        "subject": row.subject,
        "subject_key": row.subject_key,
        "module": row.module_label or row.module_id,
        "module_id": row.module_id,
        "preview": row.preview,
        "replies": row.replies,
        "archived": archived,
        "vanilla": row.source == "vanilla",
        "has_settings": bool(row.has_settings),
    }


def detail_data(user, row) -> dict | None:
    """What the panel shows of a comment (comments.detail(), read from its
    files; its text is `comment`, as an edit gives it), for `user`: whether
    they may edit it, whether they archived it, and for each reply whether
    it is theirs (`mine`). None when its files cannot be read."""
    detail = comments.detail(row)
    if detail is None:
        return None
    name = user.get_username()
    replies = [{"id": item["id"], "author": item["author"], "created_at": item["created_at"],
                "updated_at": item["updated_at"], "text": item["text"],
                "edited": bool(item["edited"]),
                "mine": bool(item["author"] and item["author"] == name)}
               for item in detail["replies"]]
    data = row_data(row, _archived(user, row))
    data.update({
        "updated": _iso(row.updated_at),
        "edited": bool(row.updated_at and row.created_at and row.updated_at > row.created_at),
        "module_label": row.module_label,
        "figures_count": row.figures,
        "tables_count": row.tables,
        "can_edit": can_edit_comment(user, row),
        "tags": detail["tags"],
        "comment": detail["text"],
        "project": detail["project"],
        "area": detail["area"],
        "selection": detail["selection"],
        "screenshot": detail["screenshot"],
        "figures": detail["figures"],
        "tables": detail["tables"],
        "inputs": detail["inputs"],
        "outputs": detail["outputs"],
        "settings": detail["settings"],
        "replies": replies,
    })
    return data


def _detail_answer(user, row, **more) -> JsonResponse:
    data = detail_data(user, row)
    if data is None:
        # gone since the last scan: its row goes too, when its folder did
        comments.index_one(row)
        return _error(GONE, 404)
    data.update(more)
    return JsonResponse(data)


def _problem(problem: Problem) -> JsonResponse:
    return _error(problem.text, problem.status)


# ---- the table -------------------------------------------------------------------------

def list_answer(user, filters: Filters, number: int) -> dict:
    """Page `number` (the last one when there are fewer) of the comments
    `user` sees that match `filters`, newest first, with what the filters
    offer and when the comments were last looked for."""
    paginator = Paginator(matching(user, filters), PER_PAGE)
    page = paginator.get_page(number)
    report = last_report_action(user)
    return {
        "comments": [row_data(row, bool(row.is_archived)) for row in page.object_list],
        "count": paginator.count,
        "page": page.number,
        "pages": paginator.num_pages,
        "per_page": PER_PAGE,
        "updated": _iso(comments.last_scan()),
        "last_report": report.pk if report is not None else None,
        **menus(user),
    }


@require_GET
@api_token_required("remote")
def comment_list(request):
    """The comments the account sees, a page of them: {comments, count,
    page, pages, per_page, updated, last_report, tags, subjects}."""
    try:
        filters, number = Filters(request.GET), _page_number(request.GET)
    except Problem as problem:
        return _problem(problem)
    return JsonResponse(list_answer(request.user, filters, number))


@require_POST
@api_token_required("remote")
def comment_update(request):
    """Look for new and changed comments now, as Update does: {text,
    updated, added, changed, removed}."""
    found = comments.scan(retry=True)
    return JsonResponse({"text": update_text(found), "updated": _iso(comments.last_scan()),
                         "added": found["added"], "changed": found["changed"],
                         "removed": found["removed"]})


# ---- one comment -----------------------------------------------------------------------

@require_GET
@api_token_required("remote")
def comment_detail(request, ident):
    """One comment as its panel shows it (detail_data())."""
    try:
        row = _comment(request.user, ident)
    except Problem as problem:
        return _problem(problem)
    if row is None:
        return _error(NO_COMMENT, 404)
    return _detail_answer(request.user, row)


@require_GET
@api_token_required("remote")
def comment_image(request, ident, name):
    """An image of a comment (its screenshot, a figure), under a name its
    record lists."""
    try:
        row = _comment(request.user, ident)
    except Problem as problem:
        return _problem(problem)
    return image_response(row, name)


@require_POST
@api_token_required("remote")
def comment_edit(request, ident):
    """Change a comment's text (`comment`) and tags (`tags`: a list, or a
    text with them separated by commas): its session's owner or the
    launcher's owner. The comment as comment_detail() gives it, with
    `text`."""
    try:
        data = _body(request)
        row = _comment(request.user, ident)
        row = edit_comment(request.user, row, data.get("comment"), data.get("tags"))
    except ValueError as error:
        return _error(str(error), 400)
    except Problem as problem:
        return _problem(problem)
    return _detail_answer(request.user, row, text="Saved the comment.")


@require_POST
@api_token_required("remote")
def comment_reply(request, ident):
    """Add a reply (`text`) of the account to a comment it sees, or with
    `reply` (a reply's id; `id` is taken too) change that reply, which only
    its author may. The comment as comment_detail() gives it, with
    `text`."""
    try:
        data = _body(request)
        row = _comment(request.user, ident)
        row, text = reply_comment(request.user, row, data.get("text"),
                                  data.get("reply") or data.get("id") or "")
    except ValueError as error:
        return _error(str(error), 400)
    except Problem as problem:
        return _problem(problem)
    return _detail_answer(request.user, row, text=text)


@require_POST
@api_token_required("remote")
def comment_reproduce(request, ident):
    """A new RAVE session of the account, started at once, whose module the
    comment was made in gets the comment's saved pipeline settings (`rave
    job start --from-comment`), with the page's rules for the profile and
    the group (reproduce_check()), the profiles being those the account may
    start remote sessions with; `profile` names the one chosen when the
    comment's own is not known or not the account's. It listens where a
    session the API starts does. 202 with the job, as
    /api/v1/sessions/start/ gives it, and `text`, `module`, `comment_id` and
    `profile` (the label of the profile); 409 {error, choices} when the
    profile is to be chosen, and 409 {error} when the session limit refuses
    the start (limits.start_session_json(), whose stops of older sessions
    run after the answer)."""
    user = request.user
    try:
        # `rave remote` before profiles sent an empty JSON list: no fields
        data = {} if request.body.strip() == b"[]" else _body(request)
        row = _comment(user, ident)
        folder, profile, label, group = reproduce_check(
            user, row, wanted=str(data.get("profile") or "").strip(), remote=True)
    except ValueError as error:
        return _error(str(error), 400)
    except Problem as problem:
        return reproduce_refused(problem)
    https_base = _https_base()
    words = start_words(profile=profile, host=_api_session_host(request, https_base), port="",
                        session="", owner=user.get_username(),
                        client=normal_address(request.META.get("REMOTE_ADDR", "")),
                        open_browser=False, from_comment=str(folder))
    try:
        payload = limits.start_session_json(rave_command(), words)
    except limits.LimitReached as error:
        # no `choices`: they would open the profile dialog
        return _error(str(error), 409)
    except RaveError as error:
        return _error(error.message, 502)
    if not isinstance(payload, dict) or not payload.get("job"):
        return _error("rave job start did not return a job record.", 502)
    if group is not None:
        PendingSessionGroup.assign(str(payload.get("job") or ""), group.pk,
                                   str(payload.get("session_id") or ""))
    get_poller().wake()
    result = _serialize_rave_job(payload, request, https_base)
    result.update(text=reproduce_text(row, label), module=row.module_id,
                  comment_id=row.comment_id, profile=label)
    return JsonResponse(result, status=202)


# ---- several comments ------------------------------------------------------------------

@require_POST
@api_token_required("remote")
def comment_archive(request):
    """Archive (`archive` 1) or unarchive (0) comments for the account only:
    `ids`, or `all`=1 with the filters. {text, count}."""
    try:
        params = _params(request)
        rows = selection_for(request.user, params)
    except ValueError as error:
        return _error(str(error), 400)
    except Problem as problem:
        return _problem(problem)
    text, count = archive_comments(request.user, rows, params.get("archive", "1") != "0")
    return JsonResponse({"text": text, "count": count})


@require_GET
@api_token_required("remote")
def comment_export(request):
    """The zip of the comments' folders: `ids`, or `all`=1 with the
    filters."""
    try:
        return export_response(selection_for(request.user, request.GET))
    except Problem as problem:
        return _problem(problem)


@require_POST
@api_token_required("remote")
def comment_report(request):
    """Start one report of comments (`ids`, or `all`=1 with the filters;
    `format` html or zip), made in the background one at a time. 202
    {action, status, count, text}: comment_report_status() says when it is
    ready."""
    try:
        params = _params(request)
    except ValueError as error:
        return _error(str(error), 400)
    kind = params.get("format", "html") or "html"
    if kind not in REPORT_FORMATS:
        return _error(FORMAT_TEXT, 400)
    try:
        action, count = start_report(request.user, selection_for(request.user, params), kind)
    except Problem as problem:
        return _problem(problem)
    return JsonResponse({"action": action.pk, "status": action.status, "count": count,
                         "format": kind, "text": report_text(count)}, status=202)


@require_GET
@api_token_required("remote")
def comment_report_status(request, pk):
    """How a report of the account is doing: {action, status (queued,
    running, done or failed), format, ready (its file can be had), text
    (once it ended: the toast's, or why it failed)}."""
    action = Action.objects.filter(pk=pk, kind="comment_report", user=request.user).first()
    if action is None:
        return _error(NO_REPORT, 404)
    ready = action.status == "done" and (comments.report_dir(pk) / "report.html").is_file()
    text = ""
    if action.status in ("done", "failed"):
        text = action_toast(action)[1] if ready or action.status == "failed" else REPORT_GONE
    return JsonResponse({"action": action.pk, "status": action.status, "format": action.target,
                         "ready": ready, "text": text})


@require_GET
@api_token_required("remote")
def comment_report_file(request, pk):
    """A report the account made, while it is kept (a day)."""
    response = report_response(request.user, pk)
    return response if response is not None else _error(REPORT_GONE, 404)

