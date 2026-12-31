"""Tests of launcher/dcf.py: settings.dcf and the data folder.

Pure Python (unittest, no Django), so `python -m unittest
launcher.tests.test_dcf` runs them too. Every file is in a temporary
folder named "home with space".
"""
import os
import stat
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

from launcher import dcf, system
from launcher.dcf import (
    DcfFile,
    LauncherSettings,
    asset_dirs,
    data_dir,
    default_data_dir,
    prepare_data_dir,
)
from launcher.system import https_supported
from launcher.tests.fake_broker import needs_https


class DcfTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.folder = Path(tmp.name) / "home with space"
        self.folder.mkdir()
        self.path = self.folder / "settings.dcf"

    def test_dcf_round_trip_keeps_unknown_fields(self):
        fields = {
            "Name": "Caf\u00e9 lab launcher",
            "Colour": "blue",
            "URL": "http://127.0.0.1:18765/",
            "Folder": "/Users/someone/Dropbox (Personal)/a b",
            "Port": "",
        }
        DcfFile(self.path).write(fields)
        read = DcfFile(self.path).read()
        self.assertEqual(read, fields)
        self.assertEqual(list(read), list(fields))
        self.assertEqual(os.listdir(self.folder), ["settings.dcf"])
        self.assertEqual(DcfFile(self.folder / "missing.dcf").read(), {})
        # an ordinary file mode (what the umask gives), not a private 0600
        umask = os.umask(0)
        os.umask(umask)
        self.assertEqual(stat.S_IMODE(self.path.stat().st_mode), 0o666 & ~umask)

    def test_dcf_write_refuses_a_line_break_and_leaves_the_file(self):
        DcfFile(self.path).write({"Name": "Lab", "Port": "18765"})
        before = self.path.read_bytes()
        for value in ("two\nlines", "two\rlines", "ends\r\n"):
            with self.subTest(value=value):
                with self.assertRaises(ValueError) as caught:
                    DcfFile(self.path).write({"Port": "19000", "Name": value})
                self.assertEqual(str(caught.exception), "Name must be one line.")
                self.assertEqual(self.path.read_bytes(), before)
                self.assertEqual(os.listdir(self.folder), ["settings.dcf"])

    def test_dcf_reads_continuation_lines_and_skips_comments(self):
        self.path.write_text(
            "# settings of a launcher\n"
            "Name: RAVE\n"
            "  Launcher\n"
            "\n"
            "Note: first\n"
            "\tsecond\n"
            "#Port: 1\n"
            "   \n"
            "Host:   127.0.0.1  \n"
            "URL: http://127.0.0.1:18765/\n",
            encoding="utf-8",
        )
        self.assertEqual(
            DcfFile(self.path).read(),
            {
                "Name": "RAVE\nLauncher",
                "Note": "first\nsecond",
                "Host": "127.0.0.1",
                "URL": "http://127.0.0.1:18765/",
            },
        )
        self.path.write_bytes(b"Name: Lab\r\nHost: 0.0.0.0\r\n")
        self.assertEqual(DcfFile(self.path).read(), {"Name": "Lab", "Host": "0.0.0.0"})

    def test_settings_defaults(self):
        settings = LauncherSettings(self.folder).load()
        self.assertEqual(settings.path, self.path)
        self.assertEqual(settings.name, "RAVE Launcher")
        self.assertEqual(settings.host, "127.0.0.1")
        self.assertIsNone(settings.port)
        self.assertEqual(settings.allowed_hosts, [])
        self.assertEqual(settings.threads, 8)
        self.assertEqual(settings.session_max_days, 2)
        self.assertEqual(settings.session_limit, 4)
        self.assertEqual(settings.session_limit_action, "stop-oldest")
        self.assertEqual(settings.log_keep_days, 30)
        self.assertIs(settings.open_browser, True)
        self.assertIs(settings.debug, False)
        self.assertEqual(settings.https, "no")
        self.assertEqual(settings.https_port, 8443)
        self.assertEqual(settings.https_prefix, "lab")
        self.assertEqual(settings.cert_broker, "https://cert.dipterix.org")
        self.assertEqual(settings.secret_key, "")
        self.assertEqual(
            LauncherSettings.DEFAULTS,
            {
                "Name": "RAVE Launcher",
                "Host": "127.0.0.1",
                "Port": "",
                "AllowedHosts": "",
                "Threads": "8",
                "SessionMaxDays": "2",
                "SessionLimit": "4",
                "SessionLimitAction": "stop-oldest",
                "LogKeepDays": "30",
                "OpenBrowser": "yes",
                "Debug": "no",
                "HTTPS": "no",
                "HttpsPort": "8443",
                "HttpsPrefix": "lab",
                "CertBroker": "https://cert.dipterix.org",
            },
        )
        # load() reads and never writes
        self.assertFalse(self.path.exists())

    def test_load_overlays_the_file_and_falls_back_for_a_bad_value(self):
        DcfFile(self.path).write({
            "Name": "Lab",
            "Port": "18765",
            "AllowedHosts": "lab.example.org, 10.0.0.5",
            "Threads": "4",
            "OpenBrowser": "no",
            "Debug": "Yes",
            "SessionLimit": "2",
            "SessionLimitAction": "Refuse",
            "SecretKey": "k" * 60,
            "Colour": "blue",
        })
        settings = LauncherSettings(self.folder).load()
        self.assertEqual(settings.name, "Lab")
        self.assertEqual((settings.session_limit, settings.session_limit_action), (2, "refuse"))
        self.assertEqual(settings.port, 18765)
        self.assertEqual(settings.allowed_hosts, ["lab.example.org", "10.0.0.5"])
        self.assertEqual(settings.threads, 4)
        self.assertIs(settings.open_browser, False)
        self.assertIs(settings.debug, True)
        self.assertEqual(settings.secret_key, "k" * 60)
        self.assertEqual(settings.fields["Threads"], "4")
        self.assertNotIn("SecretKey", settings.fields)
        self.assertNotIn("Colour", settings.fields)
        # a value the Settings page would refuse: the default is used, and
        # `fields` keeps the file's text so the page can show it
        DcfFile(self.path).write({"Port": "80", "Threads": "0", "Host": "nowhere", "Debug": "maybe",
                                  "SessionLimit": "four", "SessionLimitAction": "never"})
        settings = LauncherSettings(self.folder).load()
        self.assertIsNone(settings.port)
        self.assertEqual(settings.threads, 8)
        self.assertEqual((settings.session_limit, settings.session_limit_action),
                         (4, "stop-oldest"))
        self.assertEqual(settings.host, "127.0.0.1")
        self.assertIs(settings.debug, False)
        self.assertEqual(settings.fields["Threads"], "0")

    def test_settings_problems_name_each_bad_value(self):
        settings = LauncherSettings(self.folder)
        cases = {
            "Name": ("", "Name must be one line of text, not empty."),
            "Host": ("localhost?", "Host must be an IP address, such as 127.0.0.1 or 0.0.0.0."),
            "Port": ("80", "Port must be empty, or a number from 1024 to 65535."),
            "AllowedHosts": (
                "a b",
                "AllowedHosts must be host names or addresses separated by commas, or *.",
            ),
            "Threads": ("0", "Threads must be a number from 1 to 64."),
            "SessionMaxDays": ("-1", "SessionMaxDays must be a whole number of days, 0 for never."),
            "SessionLimit": ("-1", "SessionLimit must be a whole number, 0 for no limit."),
            "SessionLimitAction": ("stop-newest",
                                   "SessionLimitAction must be stop-oldest or refuse."),
            "LogKeepDays": ("1.5", "LogKeepDays must be a whole number of days, 0 for never."),
            "OpenBrowser": ("maybe", "OpenBrowser must be yes or no."),
            "Debug": ("maybe", "Debug must be yes or no."),
            "HTTPS": ("on", "HTTPS must be yes or no (auto: request a certificate at the next "
                            "start)."),
            "HttpsPort": ("80", "HttpsPort must be 443 or a number from 1024 to 65535."),
            "HttpsPrefix": (
                "my_lab",
                "HttpsPrefix must be 1 to 54 lowercase letters (a-z), digits (0-9) and "
                "hyphens (-), starting and ending with a letter or digit (not starting "
                "with xn--); underscores (_) are not allowed in HTTPS certificates, "
                "use hyphens (-) instead.",
            ),
            "CertBroker": ("http://cert.dipterix.org",
                           "CertBroker must be an https address, such as https://cert.dipterix.org."),
            "Colour": ("blue", "Colour is not a launcher setting."),
            "SecretKey": ("s" * 60, "SecretKey cannot be changed here."),
        }
        for field, (value, text) in cases.items():
            with self.subTest(field=field):
                self.assertEqual(settings.problems({field: value}), [text])
        # all at once: one text per field, in the order of the changes
        self.assertEqual(
            settings.problems({field: value for field, (value, _) in cases.items()}),
            [text for _, text in cases.values()],
        )
        good = {
            "Name": "Lab launcher",
            "Host": "0.0.0.0",
            "Port": "",
            "AllowedHosts": "lab.example.org, 10.0.0.5, [::1], .example.com",
            "Threads": "64",
            "SessionMaxDays": "0",
            "SessionLimit": "0",
            "SessionLimitAction": "refuse",
            "LogKeepDays": "30",
            "OpenBrowser": "no",
            "Debug": "yes",
            "HTTPS": "No",
            "HttpsPort": "9443",
            "HttpsPrefix": "my-lab-1",
            "CertBroker": "https://cert.example.org/",
        }
        self.assertEqual(settings.problems(good), [])
        for field, value in (("Port", "1024"), ("Port", "65535"), ("Host", "::"),
                             ("AllowedHosts", "*"), ("Threads", "1"), ("HTTPS", "auto"),
                             ("HTTPS", "YES"), ("HttpsPort", "443"), ("HttpsPrefix", "a"),
                             ("HttpsPrefix", "a" * 54), ("CertBroker", "http://127.0.0.1:8000"),
                             ("SessionLimit", "12"), ("SessionLimitAction", "Stop-Oldest"),
                             ("CertBroker", "https://10.0.0.1:8443")):
            with self.subTest(field=field, value=value):
                self.assertEqual(settings.problems({field: value}), [])
        for field, value in (("Port", "65536"), ("Port", "1023"), ("Port", "abc"), ("Port", "0"),
                             ("Name", "two\nlines"), ("Threads", "65"), ("Host", ""),
                             ("HttpsPort", ""), ("HTTPS", ""), ("HttpsPrefix", ""),
                             ("HttpsPrefix", "Lab"), ("HttpsPrefix", "my_lab"),
                             ("HttpsPrefix", "-lab"), ("HttpsPrefix", "lab-"),
                             ("HttpsPrefix", "xn--lab"), ("HttpsPrefix", "a" * 55),
                             ("CertBroker", ""),
                             ("CertBroker", "http://localhost:8000"),
                             ("CertBroker", "https://a b"), ("CertBroker", "cert.dipterix.org")):
            with self.subTest(field=field, value=value):
                self.assertEqual(len(settings.problems({field: value})), 1)

    def test_update_keeps_the_fields_it_does_not_change(self):
        DcfFile(self.path).write(
            {"SecretKey": "k" * 60, "Port": "18765", "Colour": "blue", "Name": "Old"}
        )
        settings = LauncherSettings(self.folder).load()
        settings.update({"Name": "Lab", "Threads": "4"})
        self.assertEqual(
            DcfFile(self.path).read(),
            {"SecretKey": "k" * 60, "Port": "18765", "Colour": "blue", "Name": "Lab", "Threads": "4"},
        )
        self.assertEqual(settings.name, "Lab")
        self.assertEqual(settings.threads, 4)
        before = self.path.read_bytes()
        with self.assertRaises(ValueError) as caught:
            settings.update({"Name": "Fine", "Threads": "0", "SecretKey": "mine"})
        self.assertEqual(
            str(caught.exception),
            "Threads must be a number from 1 to 64.\nSecretKey cannot be changed here.",
        )
        self.assertEqual(self.path.read_bytes(), before)

    def test_prepare_data_dir_writes_the_secret_key_and_the_port_once(self):
        folder = self.folder / "RAVE" / "launcher2"
        with mock.patch.object(dcf, "free_port", return_value=18765) as free_port:
            first = prepare_data_dir(folder)
            second = prepare_data_dir(folder)
        self.assertTrue(folder.is_dir())
        free_port.assert_called_once_with("127.0.0.1")
        self.assertGreaterEqual(len(first.secret_key), 50)
        self.assertEqual(second.secret_key, first.secret_key)
        self.assertEqual((first.port, second.port), (18765, 18765))
        fields = DcfFile(folder / "settings.dcf").read()
        self.assertEqual(fields["Port"], "18765")
        self.assertEqual(fields["SecretKey"], first.secret_key)
        self.assertEqual(fields.get("CertBroker"),
                         "https://cert.dipterix.org" if https_supported() else None)

        # a Port already set stays; CertBroker is written when missing, where
        # the launcher serves HTTPS
        kept = self.folder / "kept"
        kept.mkdir()
        DcfFile(kept / "settings.dcf").write({"Port": "19000", "Name": "Lab"})
        with mock.patch.object(dcf, "free_port", return_value=18765) as free_port:
            settings = prepare_data_dir(kept)
        free_port.assert_not_called()
        self.assertEqual(settings.port, 19000)
        self.assertGreaterEqual(len(settings.secret_key), 50)
        self.assertEqual(
            list(DcfFile(kept / "settings.dcf").read()),
            ["Port", "Name", "SecretKey", *(["CertBroker"] if https_supported() else [])],
        )

        # an empty Port is missing; the port is free on the settings' Host,
        # else on 127.0.0.1 when Host is not this Mac's
        for host, effects, calls in (
            ("0.0.0.0", [18766], [mock.call("0.0.0.0")]),
            ("10.9.8.7", [OSError(49, "Can't assign requested address"), 18767],
             [mock.call("10.9.8.7"), mock.call()]),
        ):
            with self.subTest(host=host):
                empty = self.folder / f"empty {host}"
                empty.mkdir()
                DcfFile(empty / "settings.dcf").write({"Port": "", "Host": host})
                with mock.patch.object(dcf, "free_port", side_effect=effects) as free_port:
                    settings = prepare_data_dir(empty)
                self.assertEqual(free_port.call_args_list, calls)
                self.assertEqual(settings.port, effects[-1])

    def test_prepare_data_dir_asks_no_broker_on_linux(self):
        # no HTTPS on Linux (https_supported()): no CertBroker, and the first
        # start asks nothing of the network
        from launcher import tls

        folder = self.folder / "linux"
        with mock.patch.object(system, "_windows", return_value=False), \
                mock.patch.object(system, "_linux", return_value=True), \
                mock.patch.object(dcf, "free_port", return_value=18765), \
                mock.patch.object(tls, "choose_default_broker") as choose:
            settings = prepare_data_dir(folder)
            prepare_data_dir(folder)
        choose.assert_not_called()
        self.assertEqual(list(DcfFile(folder / "settings.dcf").read()), ["Port", "SecretKey"])
        self.assertEqual(settings.port, 18765)
        self.assertFalse((folder / "tls").exists())

    @needs_https
    def test_prepare_data_dir_picks_primary_broker_once_and_keeps_custom(self):
        from launcher import tls

        primary = self.folder / "primary"
        with mock.patch.object(dcf, "free_port", return_value=18765), \
                mock.patch.object(tls, "choose_default_broker",
                                  return_value=(tls.PRIMARY_BROKER, "local.rave.wiki")) as choose:
            loaded = prepare_data_dir(primary)
            prepare_data_dir(primary)
        choose.assert_called_once_with(timeout=10.0)
        self.assertEqual(loaded.cert_broker, tls.PRIMARY_BROKER)
        self.assertTrue(tls.load_identity(primary).name.endswith(".local.rave.wiki"))

        # custom cert server is left untouched and never probed
        custom = self.folder / "custom"
        custom.mkdir()
        DcfFile(custom / "settings.dcf").write({"Port": "18765", "SecretKey": "k" * 60,
                                                "CertBroker": "https://cert.myuni.edu"})
        with mock.patch.object(tls, "choose_default_broker") as choose:
            loaded = prepare_data_dir(custom)
        choose.assert_not_called()
        self.assertEqual(loaded.cert_broker, "https://cert.myuni.edu")

        # existing certificate keeps cert.dipterix.org without probing
        existing = self.folder / "existing"
        (existing / "tls").mkdir(parents=True)
        (existing / "tls" / "cert.pem").write_text("-----BEGIN CERTIFICATE-----\n")
        DcfFile(existing / "settings.dcf").write({"Port": "18765", "SecretKey": "k" * 60})
        with mock.patch.object(tls, "choose_default_broker") as choose:
            loaded = prepare_data_dir(existing)
        choose.assert_not_called()
        self.assertEqual(loaded.cert_broker, tls.DEFAULT_BROKER)

    def test_data_dir_follows_the_environment(self):
        if os.name == "nt":
            support = Path(os.environ["LOCALAPPDATA"])
        elif sys.platform.startswith("linux"):
            support = Path.home() / ".local" / "share"
        else:
            support = Path.home() / "Library" / "Application Support"
        default = support / "RAVE" / "launcher2"
        self.assertEqual(default_data_dir(), default)
        with mock.patch.object(system, "_windows", return_value=False), \
                mock.patch.object(system, "_linux", return_value=True):
            self.assertEqual(default_data_dir(),
                             Path.home() / ".local" / "share" / "RAVE" / "launcher2")
        with mock.patch.dict(os.environ, {"RAVE_LAUNCHER2_HOME": str(self.folder)}):
            self.assertEqual(data_dir(), self.folder)
        with mock.patch.dict(os.environ, {"RAVE_LAUNCHER2_HOME": "~/scratch launcher"}):
            self.assertEqual(data_dir(), Path.home() / "scratch launcher")
        for empty in ("", "  "):
            with mock.patch.dict(os.environ, {"RAVE_LAUNCHER2_HOME": empty}):
                self.assertEqual(data_dir(), default)
        with mock.patch.dict(os.environ):
            os.environ.pop("RAVE_LAUNCHER2_HOME", None)
            self.assertEqual(data_dir(), default)

    def test_asset_dirs_keeps_the_folders_that_exist_in_order(self):
        folders = {}
        for name in ("shidashi www", "bootstrap 5", "font awesome"):
            folders[name] = self.folder / name
            folders[name].mkdir()
        self.path.write_text("not a folder", encoding="utf-8")
        text = "\n".join([
            f"shidashi={folders['shidashi www']}",
            f"missing={self.folder / 'no such folder'}",
            f"bootstrap={folders['bootstrap 5']}",
            "a line without an equals sign",
            f"file={self.path}",
            f"={folders['bootstrap 5']}",
            f"fontawesome={folders['font awesome']}",
            "",
        ])
        self.assertEqual(
            asset_dirs(text),
            [
                ("shidashi", str(folders["shidashi www"])),
                ("bootstrap", str(folders["bootstrap 5"])),
                ("fontawesome", str(folders["font awesome"])),
            ],
        )
        self.assertEqual(asset_dirs(""), [])


if __name__ == "__main__":
    unittest.main()
