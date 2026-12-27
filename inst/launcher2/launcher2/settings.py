"""Django settings of launcher 2.

Everything an account changes is in <data folder>/settings.dcf (see
launcher/dcf.py), read here once per start; the data folder is
RAVE_LAUNCHER2_HOME, else launcher2 in the account's RAVE folder
(launcher/system.py support_dir(); macOS: ~/Library/Application Support/RAVE).
Nothing is ever written inside the R package.
"""
import os
import secrets
import sys
from pathlib import Path

from django.core.exceptions import ImproperlyConfigured

from launcher.dcf import LauncherSettings, asset_dirs, data_dir, default_data_dir
from launcher.net import host_names, local_addresses
from launcher.system import https_supported, local_time_zone, support_dir
from launcher.tls import Identity, tls_dir

_under_test = sys.argv[1:2] == ["test"]


def _same_folder(one, other) -> bool:
    # macOS volumes ignore case by default
    return os.path.realpath(one).casefold() == os.path.realpath(other).casefold()


DATA_DIR = data_dir()
if _under_test and (
    not os.environ.get("RAVE_LAUNCHER2_HOME", "").strip()
    or _same_folder(DATA_DIR, default_data_dir())
):
    raise ImproperlyConfigured(
        "Set RAVE_LAUNCHER2_HOME to a scratch folder before running the launcher's tests."
    )

LAUNCHER = LauncherSettings(DATA_DIR).load()

SECRET_KEY = LAUNCHER.secret_key or secrets.token_urlsafe(50)
DEBUG = LAUNCHER.debug
# Django compares the Host header's host part, which keeps the brackets of
# an IPv6 address: this Mac's IPv6 addresses are allowed in brackets
def _https_name() -> list[str]:
    """The launcher's name under local.dipterix.org (launcher/tls.py): its
    identity is made now when it is missing (no network), so the name is
    allowed before the first certificate arrives. Only this launcher's own
    name: another name under local.dipterix.org can be pointed at this Mac
    by whoever holds it. None where the launcher serves no HTTPS."""
    if not https_supported():
        return []
    try:
        return [Identity.load(tls_dir(DATA_DIR), prefix=LAUNCHER.https_prefix,
                              broker=LAUNCHER.cert_broker).name]
    except OSError:
        return []


ALLOWED_HOSTS = [
    "127.0.0.1",
    "localhost",
    "::1",
    "[::1]",
    *host_names(),
    *(f"[{address}]" if ":" in address else address for address in sorted(local_addresses())),
    *LAUNCHER.allowed_hosts,
    *_https_name(),
]

# the pkg's `rave` command (start_launcher2() sets it); never under test
RAVE_COMMAND = "" if _under_test else os.environ.get("RAVE_LAUNCHER2_RAVE", "")
# Caddy, which serves HTTPS (start_launcher2() sets it); never under test
CADDY_COMMAND = "" if _under_test else os.environ.get("RAVE_LAUNCHER2_CADDY", "")
# under test, launcher/tls.py takes only a certificate broker at 127.0.0.1
TLS_LOCAL_BROKER_ONLY = _under_test


def _comment_dirs() -> dict:
    """Where RAVE saves comments, by source (launcher/comments.py): `launcher`
    is the folder the installer's profile names (paths/comments), whose
    sessions the launcher knows; `vanilla` is ravepipeline's own comment_dir,
    where RAVE started outside the launcher saves. RAVE_LAUNCHER2_COMMENTS
    and RAVE_LAUNCHER2_VANILLA_COMMENTS replace them. Under test both are
    folders of the scratch data folder, whatever the environment says: the
    tests never read the account's comments."""
    if _under_test:
        return {"launcher": DATA_DIR / "test-comments" / "launcher",
                "vanilla": DATA_DIR / "test-comments" / "vanilla"}
    folders = {
        "launcher": (os.environ.get("RAVE_LAUNCHER2_COMMENTS", ""),
                     support_dir() / "comments"),
        "vanilla": (os.environ.get("RAVE_LAUNCHER2_VANILLA_COMMENTS", ""),
                    Path.home() / "rave_data" / "comment_dir"),
    }
    return {source: Path(value).expanduser() if value.strip() else default
            for source, (value, default) in folders.items()}


COMMENT_DIRS = _comment_dirs()

INSTALLED_APPS = [
    "django.contrib.admin",
    "django.contrib.auth",
    "django.contrib.contenttypes",
    "django.contrib.sessions",
    "django.contrib.messages",
    "django.contrib.staticfiles",
    "launcher.apps.LauncherConfig",
]

MIDDLEWARE = [
    "django.middleware.security.SecurityMiddleware",
    "launcher.frontend.HttpsRedirectMiddleware",
    "whitenoise.middleware.WhiteNoiseMiddleware",
    "django.contrib.sessions.middleware.SessionMiddleware",
    "django.middleware.common.CommonMiddleware",
    "django.middleware.csrf.CsrfViewMiddleware",
    "django.contrib.auth.middleware.AuthenticationMiddleware",
    "launcher.auth.LocalOwnerMiddleware",
    "django.contrib.auth.middleware.LoginRequiredMiddleware",
    "django.contrib.messages.middleware.MessageMiddleware",
    "django.middleware.clickjacking.XFrameOptionsMiddleware",
]

ROOT_URLCONF = "launcher2.urls"

TEMPLATES = [
    {
        "BACKEND": "django.template.backends.django.DjangoTemplates",
        "DIRS": [],
        "APP_DIRS": True,
        "OPTIONS": {
            "context_processors": [
                "django.template.context_processors.debug",
                "django.template.context_processors.request",
                "django.contrib.auth.context_processors.auth",
                "django.contrib.messages.context_processors.messages",
                "launcher.context.launcher",
            ],
        },
    },
]

WSGI_APPLICATION = "launcher2.wsgi.application"

DATABASES = {
    "default": {
        "ENGINE": "django.db.backends.sqlite3",
        "NAME": DATA_DIR / "db.sqlite3",
        "OPTIONS": {
            "timeout": 20,
            "transaction_mode": "IMMEDIATE",
            "init_command": "PRAGMA journal_mode=WAL;",
        },
    }
}

AUTH_PASSWORD_VALIDATORS = [
    {"NAME": "django.contrib.auth.password_validation.UserAttributeSimilarityValidator"},
    {"NAME": "django.contrib.auth.password_validation.MinimumLengthValidator"},
    {"NAME": "django.contrib.auth.password_validation.CommonPasswordValidator"},
    {"NAME": "django.contrib.auth.password_validation.NumericPasswordValidator"},
]

if _under_test:
    # Django's own hash takes about half a second on purpose; the tests make
    # hundreds of people in scratch databases
    PASSWORD_HASHERS = ["django.contrib.auth.hashers.MD5PasswordHasher"]

LOGIN_URL = "login"
LOGIN_REDIRECT_URL = "/"
LOGOUT_REDIRECT_URL = "login"

# cookies are per host, not per port: RAVE sessions and other accounts'
# launchers share 127.0.0.1
SESSION_COOKIE_NAME = f"rave_launcher2_{LAUNCHER.port or 0}_session"
CSRF_COOKIE_NAME = f"rave_launcher2_{LAUNCHER.port or 0}_csrf"

LANGUAGE_CODE = "en-us"
TIME_ZONE = local_time_zone()
USE_I18N = True
USE_TZ = True

# Bootstrap, Font Awesome and shidashi's CSS come from the R library:
# RAVE_LAUNCHER2_ASSETS holds `name=folder` lines (start_launcher2() sets it)
STATIC_URL = "/static/"
STATICFILES_DIRS = asset_dirs(os.environ.get("RAVE_LAUNCHER2_ASSETS", ""))
WHITENOISE_USE_FINDERS = True

DEFAULT_AUTO_FIELD = "django.db.models.BigAutoField"

LOGGING = {
    "version": 1,
    "disable_existing_loggers": False,
    "formatters": {
        "plain": {"format": "%(asctime)s %(levelname)s %(name)s: %(message)s"},
    },
    "handlers": {
        "console": {"class": "logging.StreamHandler", "formatter": "plain"},
    },
    "loggers": {
        "launcher": {"handlers": ["console"], "level": "INFO"},
    },
}
