"""Encrypted per-user remote server tokens and incoming API token hashing.

Outgoing tokens (used by this launcher or `rave remote` to talk to remote
RAVE launchers) are kept next to db.sqlite3 in `<DATA_DIR>/tokens/` (0700):
- `.key` (0600): 32 random bytes (64 hex chars), the local encryption key.
- `<safe_user>.dcf` (0600): one file per user; each remote's token is
  encrypted, then authenticated with HMAC-SHA256 (Encrypt-then-MAC), as
  `<format>:<base64>:<mac hex>`. system.token_format() names the format
  that is written; both are read:
  - v1: AES-256-CBC (PBKDF2 via the openssl program of
    system.openssl_program(), key passed via environment variable rather
    than command-line args).
  - v2: a random nonce of 16 bytes, then the token XOR a key stream of
    HMAC-SHA256 blocks (counter mode). It needs no other program.
  R/cli-remote.R reads and writes the same files.

Incoming API tokens (used by remote clients to authenticate to THIS
launcher) are never stored in plaintext: only their SHA-256 hex digest is
kept in SQLite (ApiToken).

Pure Python: no Django import at module level.
"""
import base64
import hashlib
import hmac
import os
import re
import secrets
import subprocess
from pathlib import Path

from .dcf import DcfFile
from .system import openssl_program, replace_file, token_format

TOKEN_PREFIX = "rave_token_"
REMOTE_NAME_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9_-]{0,63}$")
_SAFE_CHAR_RE = re.compile(r"^[A-Za-z0-9._-]$")
_MASTER_KEY_RE = re.compile(r"^[0-9a-f]{64}$")
_PBKDF2_ITER = "10000"
_NONCE_BYTES = 16


class TokenError(Exception):
    """A token store or encryption error."""


def tokens_dir(home) -> Path:
    """`<home>/tokens`, next to db.sqlite3."""
    return Path(home) / "tokens"


def ensure_tokens_dir(home) -> Path:
    """Create `<home>/tokens` with mode 0700 if missing."""
    folder = tokens_dir(home)
    folder.mkdir(parents=True, exist_ok=True, mode=0o700)
    try:
        os.chmod(folder, 0o700)
    except OSError:
        pass
    return folder


def safe_username(username: str) -> str:
    """Filesystem-safe, collision-free file stem for `username`.

    Matches R's remote_safe_username() in R/cli-remote.R byte-for-byte.
    """
    text = (username or "").strip()
    if not text:
        raise TokenError("Username must not be empty.")
    out = []
    for byte in text.encode("utf-8"):
        ch = chr(byte)
        if _SAFE_CHAR_RE.fullmatch(ch) and ch != "_":
            out.append(ch)
        elif ch == "_":
            out.append("__")
        else:
            out.append(f"_{byte:02X}")
    stem = "".join(out)
    if stem.startswith(".") or stem in ("", ".", ".."):
        stem = "u_" + stem
    return stem


def valid_remote_name(name: str) -> bool:
    return isinstance(name, str) and bool(REMOTE_NAME_RE.fullmatch(name))


def _write_0600(path: Path, text: str) -> None:
    """Write `text` atomically to `path` with mode 0600."""
    path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    tmp = path.with_name(f".{path.name}.{secrets.token_hex(8)}.tmp")
    fd = os.open(str(tmp), os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600)
    try:
        with os.fdopen(fd, "w", encoding="utf-8", newline="\n") as stream:
            stream.write(text)
            stream.flush()
            os.fsync(stream.fileno())
        os.chmod(tmp, 0o600)
        replace_file(tmp, path)
    except BaseException:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise


def ensure_master_key(home) -> str:
    """Return the 64-char hex master key in `<home>/tokens/.key` (0600),
    creating it atomically if missing."""
    folder = ensure_tokens_dir(home)
    key_path = folder / ".key"
    if not key_path.exists():
        raw = secrets.token_hex(32)
        try:
            fd = os.open(str(key_path), os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600)
        except FileExistsError:
            pass
        else:
            with os.fdopen(fd, "w", encoding="ascii", newline="\n") as stream:
                stream.write(raw + "\n")
                stream.flush()
                os.fsync(stream.fileno())
            try:
                os.chmod(key_path, 0o600)
            except OSError:
                pass
    try:
        key_hex = key_path.read_text(encoding="ascii").strip().lower()
    except OSError as error:
        raise TokenError(f"Could not read token master key: {error}") from error
    if not _MASTER_KEY_RE.fullmatch(key_hex):
        raise TokenError("Token master key is malformed.")
    return key_hex


def _derive_key(master_key_hex: str, use: str, safe_user: str, remote_name: str) -> bytes:
    """The key of one server's token for one `use`: "enc" (v1's password, its
    hex digits), "stream" (v2's key stream) or "mac" (the check of both)."""
    return hmac.new(bytes.fromhex(master_key_hex), f"{use}:{safe_user}:{remote_name}".encode("utf-8"),
                    hashlib.sha256).digest()


def _openssl_enc(password: str, data: bytes, *words) -> subprocess.CompletedProcess:
    """`openssl enc` (AES-256-CBC) of `data`: format v1."""
    program = openssl_program()
    if not program:
        raise TokenError("This token was saved in a format that needs the openssl program, "
                         "which is not used here: save the server again with its token.")
    env = dict(os.environ)
    env["RAVE_TOKEN_PASS"] = password
    try:
        return subprocess.run(
            [program, "enc", *words, "-aes-256-cbc", "-pbkdf2", "-iter", _PBKDF2_ITER,
             "-salt", "-pass", "env:RAVE_TOKEN_PASS", "-base64", "-A"],
            input=data,
            capture_output=True,
            env=env,
            check=False,
        )
    except OSError as error:
        raise TokenError(f"Could not run openssl: {error}") from error


def _key_stream(key: bytes, nonce: bytes, size: int) -> bytes:
    """`size` bytes of v2's key stream: HMAC-SHA256 of the nonce and the
    number of the block (4 bytes, the highest first), block after block."""
    blocks = [hmac.new(key, nonce + block.to_bytes(4, "big"), hashlib.sha256).digest()
              for block in range((size + 31) // 32)]
    return b"".join(blocks)[:size]


def _xor(data: bytes, stream: bytes) -> bytes:
    return bytes(one ^ other for one, other in zip(data, stream, strict=True))


def _token_mac(master_key_hex: str, form: str, safe_user: str, remote_name: str, body: str) -> str:
    """The check of an encrypted token: HMAC-SHA256 over its format, the user,
    the server and the encrypted text, in hex digits."""
    key = _derive_key(master_key_hex, "mac", safe_user, remote_name)
    return hmac.new(key, f"{form}:{safe_user}:{remote_name}:{body}".encode("utf-8"),
                    hashlib.sha256).hexdigest()


def encrypt_token(master_key_hex: str, safe_user: str, remote_name: str, plaintext: str) -> str:
    """Encrypt `plaintext`, then add the HMAC-SHA256 check (Encrypt-then-MAC),
    in the format system.token_format() names."""
    if not plaintext:
        raise TokenError("Token must not be empty.")
    data = plaintext.encode("utf-8")
    form = token_format()
    if form == "v1":
        enc_pass = _derive_key(master_key_hex, "enc", safe_user, remote_name).hex()
        done = _openssl_enc(enc_pass, data)
        if done.returncode != 0:
            err = done.stderr.decode("utf-8", "replace").strip()
            raise TokenError(f"Could not encrypt token: {err or done.returncode}")
        body = done.stdout.decode("ascii").strip()
    else:
        nonce = secrets.token_bytes(_NONCE_BYTES)
        key = _derive_key(master_key_hex, "stream", safe_user, remote_name)
        body = base64.b64encode(nonce + _xor(data, _key_stream(key, nonce, len(data)))).decode("ascii")
    return f"{form}:{body}:{_token_mac(master_key_hex, form, safe_user, remote_name, body)}"


def decrypt_token(master_key_hex: str, safe_user: str, remote_name: str, encoded: str) -> str:
    """Verify HMAC-SHA256 and decrypt a value produced by encrypt_token()."""
    parts = (encoded or "").strip().split(":")
    if len(parts) != 3 or parts[0] not in ("v1", "v2") or not parts[1] or not parts[2]:
        raise TokenError("Encrypted token format is invalid.")
    form, body, got_mac = parts
    expected_mac = _token_mac(master_key_hex, form, safe_user, remote_name, body)
    if not hmac.compare_digest(got_mac.lower(), expected_mac):
        raise TokenError("Encrypted token integrity check failed.")
    if form == "v1":
        enc_pass = _derive_key(master_key_hex, "enc", safe_user, remote_name).hex()
        done = _openssl_enc(enc_pass, body.encode("ascii"), "-d")
        if done.returncode != 0:
            raise TokenError("Could not decrypt token.")
        return done.stdout.decode("utf-8")
    raw = base64.b64decode(body)
    nonce, data = raw[:_NONCE_BYTES], raw[_NONCE_BYTES:]
    key = _derive_key(master_key_hex, "stream", safe_user, remote_name)
    return _xor(data, _key_stream(key, nonce, len(data))).decode("utf-8")


# ---- Per-user 0600 DCF store for outgoing remote servers -------------------

def _dcf_lines(fields: dict[str, str]) -> str:
    for name, value in fields.items():
        if "\n" in value or "\r" in value:
            raise TokenError(f"{name} must be one line.")
    return "".join(f"{name}: {value}\n" if value else f"{name}:\n" for name, value in fields.items())


class UserRemoteStore:
    """Per-user encrypted remote server registry in `<DATA_DIR>/tokens/<user>.dcf`."""

    def __init__(self, home, username: str) -> None:
        self.home = Path(home)
        self.username = (username or "").strip()
        self.safe_user = safe_username(self.username)
        self.path = tokens_dir(self.home) / f"{self.safe_user}.dcf"

    def _read_fields(self) -> dict[str, str]:
        return DcfFile(self.path).read()

    def _write_fields(self, fields: dict[str, str]) -> None:
        ensure_tokens_dir(self.home)
        _write_0600(self.path, _dcf_lines(fields))

    def _remote_names(self, fields: dict[str, str]) -> list[str]:
        names = []
        seen = set()
        for key in fields:
            if not key.startswith("Remote."):
                continue
            parts = key.split(".")
            if len(parts) == 3 and valid_remote_name(parts[1]) and parts[1] not in seen:
                seen.add(parts[1])
                names.append(parts[1])
        return names

    def list_remotes(self) -> list[dict]:
        """List saved remotes for this user without decrypting tokens."""
        fields = self._read_fields()
        rows = []
        for name in self._remote_names(fields):
            prefix = f"Remote.{name}."
            rows.append({
                "name": name,
                "url": fields.get(prefix + "URL", ""),
                "remote_user": fields.get(prefix + "RemoteUser", ""),
                "insecure": fields.get(prefix + "Insecure", "no").lower() == "yes",
                "has_token": bool(fields.get(prefix + "Token", "")),
            })
        return rows

    def get_remote(self, name: str, include_token: bool = False) -> dict | None:
        if not valid_remote_name(name):
            return None
        fields = self._read_fields()
        prefix = f"Remote.{name}."
        if (prefix + "URL") not in fields:
            return None
        row = {
            "name": name,
            "url": fields.get(prefix + "URL", ""),
            "remote_user": fields.get(prefix + "RemoteUser", ""),
            "insecure": fields.get(prefix + "Insecure", "no").lower() == "yes",
            "has_token": bool(fields.get(prefix + "Token", "")),
        }
        if include_token:
            encoded = fields.get(prefix + "Token", "")
            if not encoded:
                row["token"] = ""
            else:
                master = ensure_master_key(self.home)
                row["token"] = decrypt_token(master, self.safe_user, name, encoded)
        return row

    def save_remote(self, name: str, url: str, remote_user: str = "",
                    token: str | None = None, insecure: bool = False) -> dict:
        """Create or update a remote server entry; token is encrypted before writing."""
        if not valid_remote_name(name):
            raise TokenError("Remote name must start with a letter or digit and hold only "
                             "letters, digits, hyphens and underscores (up to 64 chars).")
        url = (url or "").strip().rstrip("/")
        if not url:
            raise TokenError("Remote URL must not be empty.")
        fields = self._read_fields()
        if not fields:
            fields["Version"] = "1"
            fields["User"] = self.username
        prefix = f"Remote.{name}."
        existing_enc = fields.get(prefix + "Token", "")
        if token is not None and token != "":
            master = ensure_master_key(self.home)
            enc = encrypt_token(master, self.safe_user, name, token)
        elif existing_enc:
            enc = existing_enc
        else:
            raise TokenError("Token is required.")
        fields[prefix + "URL"] = url
        fields[prefix + "RemoteUser"] = (remote_user or "").strip()
        fields[prefix + "Insecure"] = "yes" if insecure else "no"
        fields[prefix + "Token"] = enc
        self._write_fields(fields)
        return {
            "name": name,
            "url": url,
            "remote_user": (remote_user or "").strip(),
            "insecure": bool(insecure),
            "has_token": True,
        }

    def delete_remote(self, name: str) -> bool:
        if not valid_remote_name(name):
            return False
        fields = self._read_fields()
        prefix = f"Remote.{name}."
        removed = False
        for key in list(fields):
            if key.startswith(prefix):
                del fields[key]
                removed = True
        if not removed:
            return False
        if self._remote_names(fields):
            self._write_fields(fields)
        else:
            try:
                self.path.unlink(missing_ok=True)
            except OSError:
                self._write_fields(fields)
        return True


# ---- Incoming API token generation & hashing -------------------------------

def hash_api_token(raw_token: str) -> str:
    """SHA-256 hex digest of an incoming API token."""
    return hashlib.sha256((raw_token or "").encode("utf-8")).hexdigest()


def generate_api_token() -> tuple[str, str, str]:
    """Return (raw_token, display_prefix, token_hash)."""
    raw = TOKEN_PREFIX + secrets.token_urlsafe(32)
    return raw, raw[:19], hash_api_token(raw)
