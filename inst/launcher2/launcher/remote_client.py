"""HTTP client and non-blocking status cache for talking to remote RAVE launchers.

Uses Python's standard library (urllib + ssl + ThreadPoolExecutor). Remote
credentials are decrypted from the caller's own encrypted 0600 DCF file in
`<DATA_DIR>/tokens/` (launcher/tokens.py) and never shared across users.
"""
import http.client
import ipaddress
import json
import logging
import socket
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
from concurrent.futures import ThreadPoolExecutor

from django.conf import settings

from .tokens import TokenError, UserRemoteStore

logger = logging.getLogger("launcher")

REMOTE_TIMEOUT = 5.0
POLL_TIMEOUT = 3.0
CACHE_TTL = 5.0
# the comments of a server (launcher/comment_api.py): reading a table or a
# comment; a change, for which the server runs `rave comment edit|reply`;
# Update, for which it may run `rave comment settings` (300 s at most);
# Reproduce, for which it runs `rave job start`; an export or a report
COMMENTS_TIMEOUT = 15.0
WRITE_TIMEOUT = 60.0
UPDATE_TIMEOUT = 330.0
REPRODUCE_TIMEOUT = 120.0
DOWNLOAD_TIMEOUT = 1800.0


class RemoteError(Exception):
    """A failed request to a remote RAVE launcher: `status` is the HTTP
    status of an error answer, `data` the JSON object it held ({} for
    none)."""

    def __init__(self, message: str, status: int | None = None, data: dict | None = None) -> None:
        super().__init__(message)
        self.message = message
        self.status = status
        self.data = data if isinstance(data, dict) else {}


def _is_loopback_or_link_local(hostname: str) -> bool:
    host = (hostname or "").strip().lower().rstrip(".")
    if host in ("localhost", "localhost.localdomain"):
        return True
    try:
        ip = ipaddress.ip_address(host.strip("[]"))
        return ip.is_loopback or ip.is_link_local or ip.is_unspecified
    except ValueError:
        pass
    try:
        infos = socket.getaddrinfo(host, None, type=socket.SOCK_STREAM)
    except OSError:
        return False
    for info in infos:
        try:
            ip = ipaddress.ip_address(info[4][0])
            if ip.is_loopback or ip.is_link_local or ip.is_unspecified:
                return True
        except ValueError:
            continue
    return False


def validate_remote_url(url: str, *, is_superuser: bool = False,
                        allow_insecure: bool = False, check_dns: bool = False) -> str:
    """Validate and normalize a remote launcher URL.

    Non-superusers are restricted to HTTPS and may not target loopback or
    link-local addresses (SSRF protection).
    """
    text = (url or "").strip().rstrip("/")
    if not text or any(ch.isspace() for ch in text):
        raise RemoteError("Remote URL must be a valid http:// or https:// address.")
    try:
        parts = urllib.parse.urlsplit(text)
    except ValueError as error:
        raise RemoteError(f"Invalid URL: {error}") from error
    scheme = (parts.scheme or "").lower()
    if scheme not in ("https", "http"):
        raise RemoteError("Remote URL must start with https:// (or http:// when allowed).")
    host = parts.hostname or ""
    if not host:
        raise RemoteError("Remote URL must include a host name or address.")
    if parts.username or parts.password or parts.query or parts.fragment:
        raise RemoteError("Remote URL must not include credentials, query, or fragment.")
    try:
        _ = parts.port
    except ValueError:
        raise RemoteError("Remote URL has an invalid port.")

    is_loopback = host.lower().rstrip(".") in ("localhost", "127.0.0.1", "::1")
    if not is_superuser:
        if is_loopback or (check_dns and _is_loopback_or_link_local(host)):
            raise RemoteError("Non-admin users cannot add loopback or link-local remote servers.")
        try:
            ip = ipaddress.ip_address(host.strip("[]"))
            if ip.is_loopback or ip.is_link_local or ip.is_unspecified:
                raise RemoteError("Non-admin users cannot add loopback or link-local remote servers.")
        except ValueError:
            pass

    if scheme == "http" and not (allow_insecure or (is_superuser and is_loopback)):
        raise RemoteError("HTTPS is required for remote servers (enable insecure HTTP only on trusted networks).")

    path = parts.path.rstrip("/")
    netloc = parts.netloc
    return f"{scheme}://{netloc}{path}"


class RemoteClient:
    """Thin REST client for a remote RAVE launcher's `/api/v1/` endpoints."""

    def __init__(self, url: str, token: str, remote_user: str = "",
                 insecure: bool = False, timeout: float = REMOTE_TIMEOUT) -> None:
        self.url = url.rstrip("/")
        self.token = token
        self.remote_user = (remote_user or "").strip()
        self.insecure = bool(insecure)
        self.timeout = float(timeout)

    def _open(self, method: str, path: str, payload: dict | None = None,
              timeout: float | None = None, accept: str = "application/json"):
        """Send a request; the open response, which the caller reads and
        closes. RemoteError for an error answer (with the `error` of its
        JSON when it has one), or when the server cannot be reached."""
        full_url = f"{self.url}{path}"
        headers = {
            "Accept": accept,
            "Authorization": f"Bearer {self.token}",
            "User-Agent": "RAVE-Launcher2-Remote/1",
        }
        if self.remote_user:
            headers["X-Rave-User"] = self.remote_user
        body = None
        if payload is not None:
            body = json.dumps(payload).encode("utf-8")
            headers["Content-Type"] = "application/json"
        req = urllib.request.Request(full_url, data=body, headers=headers, method=method)
        try:
            return urllib.request.urlopen(req, timeout=timeout or self.timeout)
        except urllib.error.HTTPError as error:
            try:
                raw = error.read().decode("utf-8", errors="replace")
            except (OSError, http.client.HTTPException):
                raw = ""
            msg = ""
            parsed = None
            try:
                parsed = json.loads(raw)
                if isinstance(parsed, dict) and parsed.get("error"):
                    msg = str(parsed["error"])
            except ValueError:
                pass
            raise RemoteError(msg or f"Remote server returned HTTP {error.code}.", error.code,
                              parsed) from error
        except urllib.error.URLError as error:
            raise RemoteError(f"Could not reach remote server: {error.reason}") from error
        except (OSError, http.client.HTTPException) as error:
            raise RemoteError(f"Could not reach remote server: {error}") from error

    def _request(self, method: str, path: str, payload: dict | None = None,
                 timeout: float | None = None) -> dict:
        resp = self._open(method, path, payload, timeout)
        try:
            with resp:
                raw = resp.read().decode("utf-8", errors="replace")
                status_code = resp.status
        except (OSError, http.client.HTTPException) as error:
            raise RemoteError(f"Could not reach remote server: {error}") from error

        try:
            data = json.loads(raw) if raw else {}
        except ValueError as error:
            raise RemoteError(f"Remote server returned invalid JSON (HTTP {status_code}).", status_code) from error
        if not isinstance(data, dict):
            raise RemoteError("Remote server returned an unexpected response.", status_code)
        return data

    def whoami(self) -> dict:
        return self._request("GET", "/api/v1/whoami/")

    def profiles(self) -> dict:
        return self._request("GET", "/api/v1/profiles/")

    def status(self) -> dict:
        return self._request("GET", "/api/v1/status/")

    def start_session(self, *, profile: str = "", session: str = "", port: str = "",
                      group: str | None = None) -> dict:
        payload = {}
        if profile:
            payload["profile"] = profile
        if session:
            payload["session"] = session
        if port:
            payload["port"] = port
        if group is not None:
            payload["group"] = group
        return self._request("POST", "/api/v1/sessions/start/", payload)

    def stop_session(self, session_id: str) -> dict:
        return self._request("POST", f"/api/v1/sessions/{urllib.parse.quote(session_id, safe='')}/stop/", {})

    def delete_session(self, session_id: str) -> dict:
        return self._request("POST", f"/api/v1/sessions/{urllib.parse.quote(session_id, safe='')}/delete/", {})

    def job_show(self, job_id: str, timeout: float = 0.0) -> dict:
        qs = f"?timeout={timeout:g}" if timeout > 0 else ""
        http_timeout = max(self.timeout, timeout + 5.0)
        return self._request("GET", f"/api/v1/jobs/{urllib.parse.quote(job_id, safe='')}/{qs}",
                             timeout=http_timeout)

    def tail_log(self, kind: str, ident: str, file: str = "log", lines: int = 1000) -> dict:
        qs = urllib.parse.urlencode({"file": file, "lines": str(max(1, min(int(lines), 1000)))})
        return self._request(
            "GET",
            f"/api/v1/logs/{urllib.parse.quote(kind, safe='')}/{urllib.parse.quote(ident, safe='')}/?{qs}",
        )

    # ---- comments (the server's launcher/comment_api.py) ----
    # `params` are the values of the Comments page's requests (a QueryDict,
    # a dict or (name, value) pairs): the filters, `page`, `ids` or `all`.
    # A comment is its number on the server (`id` of the table).

    def comments(self, params=None) -> dict:
        """A page of the server's table of comments."""
        return self._request("GET", "/api/v1/comments/" + _query(params),
                             timeout=COMMENTS_TIMEOUT)

    def comments_update(self) -> dict:
        """The server looks for new and changed comments now."""
        return self._request("POST", "/api/v1/comments/update/", {}, timeout=UPDATE_TIMEOUT)

    def comment(self, ident) -> dict:
        return self._request("GET", f"/api/v1/comments/{_quoted(ident)}/",
                             timeout=COMMENTS_TIMEOUT)

    def comment_edit(self, ident, comment: str, tags) -> dict:
        return self._request("POST", f"/api/v1/comments/{_quoted(ident)}/edit/",
                             {"comment": comment, "tags": tags}, timeout=WRITE_TIMEOUT)

    def comment_reply(self, ident, text: str, reply: str = "") -> dict:
        payload = {"text": text}
        if reply:
            payload["reply"] = reply
        return self._request("POST", f"/api/v1/comments/{_quoted(ident)}/reply/", payload,
                             timeout=WRITE_TIMEOUT)

    def comment_reproduce(self, ident, profile: str = "") -> dict:
        payload = {"profile": profile} if profile else {}
        return self._request("POST", f"/api/v1/comments/{_quoted(ident)}/reproduce/", payload,
                             timeout=REPRODUCE_TIMEOUT)

    def comments_archive(self, params) -> dict:
        return self._request("POST", "/api/v1/comments/archive/", _payload(params),
                             timeout=WRITE_TIMEOUT)

    def comments_report(self, params) -> dict:
        return self._request("POST", "/api/v1/comments/report/", _payload(params),
                             timeout=WRITE_TIMEOUT)

    def comment_report_status(self, ident) -> dict:
        return self._request("GET", f"/api/v1/comments/report/{_quoted(ident)}/",
                             timeout=COMMENTS_TIMEOUT)

    # the files, as open responses that the caller reads and closes

    def comment_file(self, ident, name: str):
        """An image of a comment (its screenshot, a figure)."""
        return self._open("GET", f"/api/v1/comments/{_quoted(ident)}/file/"
                                 f"{urllib.parse.quote(name, safe='/')}",
                          timeout=COMMENTS_TIMEOUT, accept="*/*")

    def comments_export(self, params):
        """The zip of the comments' folders."""
        return self._open("GET", "/api/v1/comments/export/" + _query(params),
                          timeout=DOWNLOAD_TIMEOUT, accept="*/*")

    def comment_report_file(self, ident):
        return self._open("GET", f"/api/v1/comments/report/{_quoted(ident)}/file/",
                          timeout=DOWNLOAD_TIMEOUT, accept="*/*")


def _quoted(part) -> str:
    return urllib.parse.quote(str(part), safe="")


def _pairs(params) -> list:
    """(name, value) pairs of a QueryDict, of a dict (a list repeats the
    name) or of pairs."""
    if params is None:
        return []
    if hasattr(params, "lists"):
        return [(key, value) for key, values in params.lists() for value in values]
    if isinstance(params, dict):
        return [(key, item) for key, value in params.items()
                for item in (value if isinstance(value, (list, tuple)) else [value])]
    return list(params)


def _query(params) -> str:
    pairs = _pairs(params)
    return "?" + urllib.parse.urlencode(pairs) if pairs else ""


def _payload(params) -> dict:
    """The JSON object of a POST: a name given more than once (`tag`) as a
    list."""
    data = {}
    for key, value in _pairs(params):
        if key in data:
            data[key] = (data[key] if isinstance(data[key], list) else [data[key]]) + [value]
        else:
            data[key] = value
    return data


def client_for_user_remote(user, remote_name: str, *, timeout: float = REMOTE_TIMEOUT) -> tuple[dict, RemoteClient]:
    """Load `remote_name` from `user`'s encrypted token file and build a RemoteClient."""
    store = UserRemoteStore(settings.DATA_DIR, user.username)
    try:
        entry = store.get_remote(remote_name, include_token=True)
    except TokenError as error:
        raise RemoteError(str(error)) from error
    if entry is None:
        raise RemoteError(f"No remote server '{remote_name}'.", 404)
    if not entry.get("token"):
        raise RemoteError(f"Remote server '{remote_name}' has no saved token.")
    url = validate_remote_url(
        entry["url"],
        is_superuser=bool(user.is_superuser),
        allow_insecure=bool(entry.get("insecure")),
        check_dns=False,
    )
    return entry, RemoteClient(
        url=url,
        token=entry["token"],
        remote_user=entry.get("remote_user", ""),
        insecure=bool(entry.get("insecure")),
        timeout=timeout,
    )


class RemoteCache:
    """Non-blocking per-user cache of remote server session snapshots.

    Never stalls local polling: stale entries kick off a background refresh
    with a short timeout and return the most recent snapshot immediately.
    """

    def __init__(self, ttl: float = CACHE_TTL, fetcher=None) -> None:
        self.ttl = ttl
        self.fetcher = fetcher  # optional override for tests: (user, entry) -> dict
        self._lock = threading.Lock()
        self._entries: dict[tuple[str, str], dict] = {}
        self._inflight: set[tuple[str, str]] = set()
        self._pool = ThreadPoolExecutor(max_workers=4, thread_name_prefix="launcher-remote")

    def invalidate(self, username: str, remote_name: str | None = None) -> None:
        with self._lock:
            for key in list(self._entries):
                if key[0] == username and (remote_name is None or key[1] == remote_name):
                    self._entries[key]["updated"] = 0.0

    def drop_user_remote(self, username: str, remote_name: str) -> None:
        with self._lock:
            self._entries.pop((username, remote_name), None)

    def snapshot(self, user, *, sync: bool = False) -> list[dict]:
        """Return cached status snapshots for every remote configured by `user`.

        Schedules background refreshes for stale entries (or runs synchronously
        when `sync=True`, useful in tests).
        """
        if not getattr(user, "is_authenticated", False):
            return []
        try:
            remotes = UserRemoteStore(settings.DATA_DIR, user.username).list_remotes()
        except TokenError:
            return []
        now = time.monotonic()
        results = []
        valid_names = {r["name"] for r in remotes}
        with self._lock:
            for key in list(self._entries):
                if key[0] == user.username and key[1] not in valid_names:
                    del self._entries[key]

        for entry in remotes:
            key = (user.username, entry["name"])
            with self._lock:
                cached = self._entries.get(key)
                stale = cached is None or (now - cached["updated"]) >= self.ttl
                busy = key in self._inflight
                if stale and not busy:
                    self._inflight.add(key)
                    should_fetch = True
                else:
                    should_fetch = False
            if should_fetch:
                if sync:
                    self._refresh(user, entry)
                else:
                    self._pool.submit(self._refresh, user, entry)
            with self._lock:
                snap = self._entries.get(key)
            if snap is None:
                results.append({
                    "name": entry["name"],
                    "url": entry["url"],
                    "remote_user": entry["remote_user"],
                    "ok": False,
                    "loading": True,
                    "error": "",
                    "sessions": [],
                    "profiles": [],
                    "groups": None,
                    "default_group": "",
                    "can_start": True,
                    "https_active": entry["url"].startswith("https://"),
                })
            else:
                results.append(dict(snap))
        return results

    def _refresh(self, user, entry: dict) -> None:
        key = (user.username, entry["name"])
        try:
            if self.fetcher is not None:
                data = self.fetcher(user, entry)
            else:
                _, client = client_for_user_remote(user, entry["name"], timeout=POLL_TIMEOUT)
                data = client.status()
            snap = {
                "name": entry["name"],
                "url": entry["url"],
                "remote_user": entry["remote_user"] or str(data.get("user") or ""),
                "ok": True,
                "loading": False,
                "error": "",
                "sessions": data.get("sessions") if isinstance(data.get("sessions"), list) else [],
                "profiles": data.get("profiles") if isinstance(data.get("profiles"), list) else [],
                "groups": [str(g) for g in data["groups"]] if isinstance(data.get("groups"), list) else None,
                "default_group": str(data.get("default_group") or ""),
                "can_start": bool(data.get("can_start", True)),
                "https_active": bool(data.get("https_active", False)),
                "updated": time.monotonic(),
            }
        except RemoteError as error:
            with self._lock:
                prev = self._entries.get(key)
            snap = {
                "name": entry["name"],
                "url": entry["url"],
                "remote_user": entry["remote_user"],
                "ok": False,
                "loading": False,
                "error": error.message,
                "sessions": prev["sessions"] if prev and prev.get("sessions") else [],
                "profiles": prev["profiles"] if prev and prev.get("profiles") else [],
                "groups": prev.get("groups") if prev else None,
                "default_group": prev.get("default_group", "") if prev else "",
                "can_start": prev["can_start"] if prev else False,
                "https_active": prev["https_active"] if prev else entry["url"].startswith("https://"),
                "updated": time.monotonic(),
            }
        except Exception as error:
            logger.debug("Remote refresh for %s/%s failed: %s", user.username, entry["name"], error)
            snap = {
                "name": entry["name"],
                "url": entry["url"],
                "remote_user": entry["remote_user"],
                "ok": False,
                "loading": False,
                "error": "Could not reach remote server.",
                "sessions": [],
                "profiles": [],
                "groups": None,
                "default_group": "",
                "can_start": False,
                "https_active": entry["url"].startswith("https://"),
                "updated": time.monotonic(),
            }
        finally:
            with self._lock:
                self._inflight.discard(key)
        with self._lock:
            self._entries[key] = snap


_remote_cache = None
_remote_cache_lock = threading.Lock()


def get_remote_cache() -> RemoteCache:
    global _remote_cache
    with _remote_cache_lock:
        if _remote_cache is None:
            _remote_cache = RemoteCache()
        return _remote_cache


def set_remote_cache(cache) -> None:
    global _remote_cache
    with _remote_cache_lock:
        _remote_cache = cache
