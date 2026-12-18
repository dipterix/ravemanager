"""Per-user Remote Servers and API Tokens views for the Tools page.

Every endpoint here is strictly scoped to `request.user`: users manage ONLY
their own saved remote servers (stored encrypted in `<DATA_DIR>/tokens/<user>.dcf`)
and ONLY their own incoming API tokens (`ApiToken.objects.filter(user=request.user)`).
Nothing is shared across users.
"""
from django.conf import settings
from django.http import JsonResponse
from django.template.loader import render_to_string
from django.urls import reverse
from django.views.decorators.http import require_http_methods, require_POST

from .models import ApiToken
from .remote_client import RemoteClient, RemoteError, get_remote_cache, validate_remote_url
from .tokens import (
    TokenError,
    UserRemoteStore,
    generate_api_token,
    valid_remote_name,
)


def _error(text: str, status: int = 400, errors=None) -> JsonResponse:
    data = {"error": text}
    if errors is not None:
        data["errors"] = errors
    return JsonResponse(data, status=status)


def remote_rows(user) -> list[dict]:
    """Saved remote servers of `user` (never including decrypted tokens)."""
    if not getattr(user, "is_authenticated", False):
        return []
    try:
        return UserRemoteStore(settings.DATA_DIR, user.username).list_remotes()
    except TokenError:
        return []


def token_rows(user) -> list[dict]:
    """Incoming API tokens owned by `user`."""
    if not getattr(user, "is_authenticated", False):
        return []
    rows = []
    for tok in ApiToken.objects.filter(user=user):
        rows.append({
            "pk": tok.pk,
            "name": tok.name,
            "prefix": tok.prefix,
            "scopes": tok.scopes,
            "created": tok.created,
            "last_used": tok.last_used,
            "revoked": tok.revoked,
        })
    return rows


def _remotes_html(user) -> str:
    return render_to_string("launcher/_tools_remotes.html", {"remote_rows": remote_rows(user)})


def _tokens_html(user) -> str:
    return render_to_string("launcher/_tools_tokens.html", {"token_rows": token_rows(user)})


def _dialog(title: str, template: str, context: dict, submit: str, url: str) -> JsonResponse:
    return JsonResponse({
        "title": title,
        "html": render_to_string(template, context),
        "submit": submit,
        "url": url,
    })


# ---- Remote Servers (outgoing, encrypted 0600 DCF per user) ----------------

def _validate_and_save_remote(request, editing_name: str = ""):
    user = request.user
    name = editing_name or request.POST.get("name", "").strip()
    url_raw = request.POST.get("url", "").strip()
    remote_user = request.POST.get("remote_user", "").strip()
    token = request.POST.get("token", "").strip()
    insecure = request.POST.get("insecure", "") in ("1", "on", "true", "yes")
    verify = request.POST.get("verify", "") in ("1", "on", "true", "yes")

    errors: dict[str, list[str]] = {}
    if not valid_remote_name(name):
        errors["name"] = [
            "Start with a letter or digit; use only letters, digits, hyphens and underscores."
        ]
    store = UserRemoteStore(settings.DATA_DIR, user.username)
    existing = store.get_remote(name, include_token=False) if valid_remote_name(name) else None
    if not editing_name and existing is not None:
        errors["name"] = [f"A remote server named '{name}' already exists."]
    if editing_name and existing is None:
        return None, _error(f"No remote server '{editing_name}'.", 404)

    url = ""
    try:
        url = validate_remote_url(
            url_raw,
            is_superuser=bool(user.is_superuser),
            allow_insecure=insecure,
            check_dns=False,
        )
    except RemoteError as error:
        errors["url"] = [error.message]

    if not editing_name and not token:
        errors["token"] = ["Paste a personal API token from the remote server."]

    if errors:
        return None, _error("Not saved.", 400, errors)

    if verify:
        try:
            check_token = token
            if not check_token and editing_name:
                old = store.get_remote(editing_name, include_token=True)
                check_token = (old or {}).get("token", "")
            who = RemoteClient(url=url, token=check_token, remote_user=remote_user,
                               insecure=insecure).whoami()
            verified_user = str(who.get("user") or "").strip()
            if verified_user and not remote_user:
                remote_user = verified_user
        except (RemoteError, TokenError) as error:
            return None, _error(f"Could not verify remote server: {error}", 400, {"url": [str(error)]})

    try:
        saved = store.save_remote(
            name=name,
            url=url,
            remote_user=remote_user,
            token=token if token else None,
            insecure=insecure,
        )
    except TokenError as error:
        return None, _error(str(error), 400)

    get_remote_cache().invalidate(user.username, name)
    return saved, None


@require_http_methods(["GET", "POST"])
def remote_add(request):
    url = reverse("launcher:remote_add")
    if request.method == "GET":
        return _dialog(
            "Add remote server",
            "launcher/_tools_remote_form.html",
            {"adding": True, "is_owner": bool(request.user.is_superuser), "remote": {}},
            "Add",
            url,
        )
    saved, err = _validate_and_save_remote(request)
    if err is not None:
        return err
    return JsonResponse({
        "text": f"Saved remote server {saved['name']}.",
        "remotes_html": _remotes_html(request.user),
    })


@require_http_methods(["GET", "POST"])
def remote_edit(request, name):
    if not valid_remote_name(name):
        return _error(f"No remote server '{name}'.", 404)
    store = UserRemoteStore(settings.DATA_DIR, request.user.username)
    current = store.get_remote(name, include_token=False)
    if current is None:
        return _error(f"No remote server '{name}'.", 404)
    url = reverse("launcher:remote_edit", args=[name])
    if request.method == "GET":
        return _dialog(
            f"Edit remote server {name}",
            "launcher/_tools_remote_form.html",
            {"adding": False, "is_owner": bool(request.user.is_superuser), "remote": current},
            "Save",
            url,
        )
    saved, err = _validate_and_save_remote(request, editing_name=name)
    if err is not None:
        return err
    return JsonResponse({
        "text": f"Saved remote server {saved['name']}.",
        "remotes_html": _remotes_html(request.user),
    })


@require_POST
def remote_test(request, name):
    if not valid_remote_name(name):
        return _error(f"No remote server '{name}'.", 404)
    store = UserRemoteStore(settings.DATA_DIR, request.user.username)
    try:
        entry = store.get_remote(name, include_token=True)
    except TokenError as error:
        return _error(str(error), 400)
    if entry is None:
        return _error(f"No remote server '{name}'.", 404)
    try:
        url = validate_remote_url(
            entry["url"],
            is_superuser=bool(request.user.is_superuser),
            allow_insecure=bool(entry.get("insecure")),
            check_dns=False,
        )
        who = RemoteClient(
            url=url,
            token=entry.get("token", ""),
            remote_user=entry.get("remote_user", ""),
            insecure=bool(entry.get("insecure")),
        ).whoami()
    except RemoteError as error:
        return _error(error.message, 400)
    remote_user = str(who.get("user") or entry.get("remote_user") or "")
    if remote_user and remote_user != entry.get("remote_user"):
        try:
            store.save_remote(
                name=name, url=entry["url"], remote_user=remote_user,
                token=None, insecure=bool(entry.get("insecure")),
            )
        except TokenError:
            pass
    get_remote_cache().invalidate(request.user.username, name)
    host_name = who.get("host_name") or entry["url"]
    profiles = who.get("profiles") or []
    return JsonResponse({
        "text": f"Connected to {host_name} as {remote_user} ({len(profiles)} profile{'s' if len(profiles) != 1 else ''}).",
        "remotes_html": _remotes_html(request.user),
    })


@require_POST
def remote_delete(request, name):
    if not valid_remote_name(name):
        return _error(f"No remote server '{name}'.", 404)
    store = UserRemoteStore(settings.DATA_DIR, request.user.username)
    if not store.delete_remote(name):
        return _error(f"No remote server '{name}'.", 404)
    get_remote_cache().drop_user_remote(request.user.username, name)
    return JsonResponse({
        "text": f"Removed remote server {name}.",
        "remotes_html": _remotes_html(request.user),
    })


# ---- Incoming API Tokens (per user, hashed in SQLite) ----------------------

@require_http_methods(["GET", "POST"])
def token_add(request):
    url = reverse("launcher:token_add")
    if request.method == "GET":
        return _dialog(
            "New API token",
            "launcher/_tools_token_form.html",
            {"username": request.user.username},
            "Create",
            url,
        )
    name = request.POST.get("name", "").strip()
    if not name or len(name) > 80:
        return _error("Not created.", 400, {"name": ["Type a name (1 to 80 characters)."]})
    raw, prefix, digest = generate_api_token()
    ApiToken.objects.create(
        user=request.user,
        name=name,
        prefix=prefix,
        token_hash=digest,
        scopes="remote",
    )
    return JsonResponse({
        "text": f"Created API token '{name}'. Copy it now — it will not be shown again.",
        "raw_token": raw,
        "token_name": name,
        "tokens_html": _tokens_html(request.user),
    })


@require_POST
def token_revoke(request, pk):
    tok = ApiToken.objects.filter(pk=pk, user=request.user).first()
    if tok is None:
        return _error(f"No token {pk}.", 404)
    label = tok.name
    if tok.revoked:
        tok.delete()
        text = f"Deleted token '{label}'."
    else:
        tok.revoked = True
        tok.save(update_fields=["revoked"])
        text = f"Revoked token '{label}'."
    return JsonResponse({
        "text": text,
        "tokens_html": _tokens_html(request.user),
    })
