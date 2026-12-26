"""Tests of launcher2/settings.py.

The values settings.py gives for another data folder are read by running
the file again (`runpy`): the test runner has replaced some of Django's own
copies (the database NAME, for one).
"""
import os
import runpy
import subprocess
import sys
import tempfile
from pathlib import Path
from unittest import mock

from django.conf import settings
from django.core.exceptions import ImproperlyConfigured
from django.db import connection
from django.db.backends.sqlite3.base import DatabaseWrapper
from django.test import RequestFactory, SimpleTestCase, override_settings

from launcher import net
from launcher.dcf import DcfFile, default_data_dir
from launcher.system import https_supported
from launcher.tls import Identity, tls_dir

LAUNCHER2_DIR = Path(__file__).resolve().parents[2]
SETTINGS_FILE = LAUNCHER2_DIR / "launcher2" / "settings.py"
REFUSAL = "Set RAVE_LAUNCHER2_HOME to a scratch folder before running the launcher's tests."


def evaluate_settings(home, **environment):
    """The values settings.py gives with RAVE_LAUNCHER2_HOME set to `home`."""
    with mock.patch.dict(os.environ, {"RAVE_LAUNCHER2_HOME": str(home), **environment}):
        return runpy.run_path(str(SETTINGS_FILE))


class SettingsTests(SimpleTestCase):
    def test_the_tests_refuse_to_run_without_a_scratch_home(self):
        environment = {key: value for key, value in os.environ.items()
                       if key != "RAVE_LAUNCHER2_HOME"}
        result = subprocess.run(
            [sys.executable, "-B", "-E", "-s", "manage.py", "test", "launcher.tests.test_dcf"],
            cwd=LAUNCHER2_DIR,
            env=environment,
            stdin=subprocess.DEVNULL,
            capture_output=True,
            text=True,
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Set RAVE_LAUNCHER2_HOME to a scratch folder", result.stderr)
        # the same refusal for an empty value and for the account's own folder
        for home in ("", default_data_dir(), str(default_data_dir()) + "/"):
            with self.subTest(home=home):
                with self.assertRaisesMessage(ImproperlyConfigured, REFUSAL):
                    evaluate_settings(home)

    def test_the_database_uses_wal_immediate_and_a_timeout(self):
        options = {"timeout": 20, "transaction_mode": "IMMEDIATE",
                   "init_command": "PRAGMA journal_mode=WAL;"}
        self.assertEqual(settings.DATABASES["default"]["OPTIONS"], options)
        with tempfile.TemporaryDirectory() as tmp:
            home = Path(tmp) / "home with space"
            database = evaluate_settings(home)["DATABASES"]["default"]
            self.assertEqual(database["ENGINE"], "django.db.backends.sqlite3")
            self.assertEqual(Path(database["NAME"]), home / "db.sqlite3")
            self.assertEqual(database["OPTIONS"], options)
            # a connection made with these options uses them (settings.py
            # made the folder: the HTTPS identity is in it)
            home.mkdir(exist_ok=True)
            wrapper = DatabaseWrapper(
                {**connection.settings_dict, "NAME": str(home / "check.sqlite3"),
                 "OPTIONS": dict(options)},
                alias="wal_check",
            )
            try:
                with wrapper.cursor() as cursor:
                    cursor.execute("PRAGMA journal_mode")
                    journal = cursor.fetchone()[0]
                    cursor.execute("PRAGMA busy_timeout")
                    busy = cursor.fetchone()[0]
            finally:
                wrapper.close()
            self.assertEqual(journal, "wal")
            self.assertEqual(busy, 20000)
            self.assertEqual(wrapper.transaction_mode, "IMMEDIATE")

    def test_the_rave_command_is_empty_under_test(self):
        self.assertEqual(settings.RAVE_COMMAND, "")
        with tempfile.TemporaryDirectory() as home:
            rave = {"RAVE_LAUNCHER2_RAVE": "/Applications/rave/current/bin/rave"}
            self.assertEqual(evaluate_settings(home, **rave)["RAVE_COMMAND"], "")
            with mock.patch.object(sys, "argv", ["manage.py", "runlauncher"]):
                self.assertEqual(
                    evaluate_settings(home, **rave)["RAVE_COMMAND"],
                    "/Applications/rave/current/bin/rave",
                )

    def test_the_comment_folders_are_scratch_ones_under_test(self):
        # whatever the environment says, the tests never read the account's
        # comments: both folders are in the scratch data folder
        account = (default_data_dir().parent / "comments", Path.home() / "rave_data" / "comment_dir")
        self.assertEqual(sorted(settings.COMMENT_DIRS), ["launcher", "vanilla"])
        for folder in settings.COMMENT_DIRS.values():
            self.assertTrue(Path(folder).is_relative_to(settings.DATA_DIR))
            self.assertNotIn(Path(folder), account)
        with tempfile.TemporaryDirectory() as home:
            named = {"RAVE_LAUNCHER2_COMMENTS": "/somewhere/comments",
                     "RAVE_LAUNCHER2_VANILLA_COMMENTS": "~/elsewhere"}
            self.assertEqual(evaluate_settings(home, **named)["COMMENT_DIRS"], {
                "launcher": Path(home) / "test-comments" / "launcher",
                "vanilla": Path(home) / "test-comments" / "vanilla"})
            # the launcher itself: the folder the installer's profile names
            # and vanilla RAVE's, wherever its own data folder is; each can
            # be named
            with mock.patch.object(sys, "argv", ["manage.py", "runlauncher"]):
                plain = evaluate_settings(home, RAVE_LAUNCHER2_COMMENTS="",
                                          RAVE_LAUNCHER2_VANILLA_COMMENTS=" ")
                self.assertEqual(plain["COMMENT_DIRS"],
                                 {"launcher": account[0], "vanilla": account[1]})
                self.assertEqual(evaluate_settings(home, **named)["COMMENT_DIRS"], {
                    "launcher": Path("/somewhere/comments"),
                    "vanilla": Path.home() / "elsewhere"})

    def test_caddy_and_a_real_broker_are_off_under_test(self):
        self.assertEqual(settings.CADDY_COMMAND, "")
        self.assertIs(settings.TLS_LOCAL_BROKER_ONLY, True)
        with tempfile.TemporaryDirectory() as home:
            caddy = {"RAVE_LAUNCHER2_CADDY": "/Applications/rave/ExternBin/caddy/caddy"}
            values = evaluate_settings(home, **caddy)
            self.assertEqual((values["CADDY_COMMAND"], values["TLS_LOCAL_BROKER_ONLY"]),
                             ("", True))
            with mock.patch.object(sys, "argv", ["manage.py", "runlauncher"]):
                values = evaluate_settings(home, **caddy)
            self.assertEqual((values["CADDY_COMMAND"], values["TLS_LOCAL_BROKER_ONLY"]),
                             ("/Applications/rave/ExternBin/caddy/caddy", False))

    def test_the_cookie_names_carry_the_port(self):
        port = settings.LAUNCHER.port or 0
        self.assertEqual(settings.SESSION_COOKIE_NAME, f"rave_launcher2_{port}_session")
        self.assertEqual(settings.CSRF_COOKIE_NAME, f"rave_launcher2_{port}_csrf")
        with tempfile.TemporaryDirectory() as home:
            values = evaluate_settings(home)
            self.assertEqual(values["SESSION_COOKIE_NAME"], "rave_launcher2_0_session")
            self.assertEqual(values["CSRF_COOKIE_NAME"], "rave_launcher2_0_csrf")
            DcfFile(Path(home) / "settings.dcf").write({"Port": "18765"})
            values = evaluate_settings(home)
            self.assertEqual(values["SESSION_COOKIE_NAME"], "rave_launcher2_18765_session")
            self.assertEqual(values["CSRF_COOKIE_NAME"], "rave_launcher2_18765_csrf")

    def test_allowed_hosts_are_this_macs_and_the_settings_files(self):
        from launcher.net import host_names, local_addresses

        with tempfile.TemporaryDirectory() as home:
            DcfFile(Path(home) / "settings.dcf").write(
                {"AllowedHosts": "lab.example.org, 10.0.0.5", "Debug": "yes", "SecretKey": "k" * 60}
            )
            values = evaluate_settings(home)
            # the launcher's own HTTPS name, its identity made now (no
            # network), where it serves HTTPS
            self.assertEqual((Path(home) / "tls" / "identity.dcf").exists(), https_supported())
            name = Identity.load(tls_dir(home)).name
            own_name = [name] if https_supported() else []
            self.assertEqual(evaluate_settings(home)["ALLOWED_HOSTS"][-1:],
                             own_name or ["10.0.0.5"])
        self.assertEqual(
            values["ALLOWED_HOSTS"],
            ["127.0.0.1", "localhost", "::1", "[::1]", *host_names(),
             *(f"[{a}]" if ":" in a else a for a in sorted(local_addresses())),
             "lab.example.org", "10.0.0.5", *own_name],
        )
        # no other name under local.dipterix.org: whoever holds one can point
        # it at this Mac
        self.assertNotIn(".local.dipterix.org", values["ALLOWED_HOSTS"])
        self.assertRegex(name, r"^lab-[a-z2-7]{8}\.local\.dipterix\.org$")
        with tempfile.TemporaryDirectory() as home:
            DcfFile(Path(home) / "settings.dcf").write({"HttpsPrefix": "neuro-2",
                                                        "CertBroker": "https://cert.rave.wiki"})
            Identity.load(tls_dir(home)).save(Broker="https://cert.rave.wiki",
                                              BaseDomain="local.rave.wiki")
            rave_name = evaluate_settings(home)["ALLOWED_HOSTS"][-1]
        if https_supported():
            self.assertRegex(rave_name, r"^neuro-2-[a-z2-7]{8}\.local\.rave\.wiki$")
        self.assertIs(values["DEBUG"], True)
        self.assertEqual(values["SECRET_KEY"], "k" * 60)
        # without a SecretKey in the file, a random one
        self.assertGreaterEqual(len(settings.SECRET_KEY), 50)

    def test_this_macs_ipv6_addresses_are_allowed_hosts_in_brackets(self):
        # Django compares the Host header's host part, which keeps the
        # brackets of an IPv6 address
        addresses = frozenset({"127.0.0.1", "::1", "192.168.1.20", "fd00::5"})
        with tempfile.TemporaryDirectory() as home, \
                mock.patch.object(net, "local_addresses", return_value=addresses):
            hosts = evaluate_settings(home)["ALLOWED_HOSTS"]
        self.assertEqual(hosts[:4], ["127.0.0.1", "localhost", "::1", "[::1]"])
        self.assertIn("[fd00::5]", hosts)
        self.assertNotIn("fd00::5", hosts)
        self.assertIn("192.168.1.20", hosts)
        with override_settings(ALLOWED_HOSTS=hosts):
            for host in ("[fd00::5]:18765", "192.168.1.20:18765", "[::1]:18765"):
                with self.subTest(host=host):
                    request = RequestFactory().get("/", HTTP_HOST=host)
                    self.assertEqual(request.get_host(), host)

    def test_the_middleware_apps_and_static_files_are_the_launchers(self):
        self.assertEqual(settings.MIDDLEWARE, [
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
        ])
        self.assertEqual(settings.INSTALLED_APPS, [
            "django.contrib.admin",
            "django.contrib.auth",
            "django.contrib.contenttypes",
            "django.contrib.sessions",
            "django.contrib.messages",
            "django.contrib.staticfiles",
            "launcher.apps.LauncherConfig",
        ])
        self.assertEqual(settings.STATIC_URL, "/static/")
        self.assertIs(settings.WHITENOISE_USE_FINDERS, True)
        self.assertEqual(settings.LOGIN_URL, "login")
        self.assertIn("launcher.context.launcher",
                      settings.TEMPLATES[0]["OPTIONS"]["context_processors"])
        with tempfile.TemporaryDirectory() as tmp:
            bootstrap = Path(tmp) / "css precompiled" / "5"
            bootstrap.mkdir(parents=True)
            assets = f"bootstrap={bootstrap}\nfontawesome={Path(tmp) / 'missing'}"
            values = evaluate_settings(Path(tmp) / "home", RAVE_LAUNCHER2_ASSETS=assets)
        self.assertEqual(values["STATICFILES_DIRS"], [("bootstrap", str(bootstrap))])
