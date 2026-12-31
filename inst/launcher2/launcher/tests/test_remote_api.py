"""Tests of encrypted token storage (launcher/tokens.py), Host REST API
(launcher/api_views.py), and remote URL validation (launcher/remote_client.py)."""
import json
import os
import stat
import tempfile
from pathlib import Path
from unittest import mock

from django.contrib.auth import get_user_model
from django.contrib.auth.models import Group
from django.test import Client, TestCase, override_settings

from launcher import actions, tokens
from launcher.actions import ActionRunner, set_runner
from launcher.models import ApiToken, GroupSettings, Job, Profile, Session, UserSettings
from launcher.remote_client import RemoteCache, RemoteError, set_remote_cache, validate_remote_url
from launcher.system import openssl_program, token_format
from launcher.tokens import (
    TokenError,
    UserRemoteStore,
    decrypt_token,
    encrypt_token,
    ensure_master_key,
    generate_api_token,
    safe_username,
)

from .fakes import make_fake_rave
from .test_views import RecordingExecutor

# A token in format v2, made outside launcher/tokens.py from the description
# there: key 00..1f, nonce 00..0f, user alice, server lab
KNOWN_TOKEN = "rave_token_0123456789abcdefghijklmnopqrstuvwxyzABCDEFG"
KNOWN_V2 = ("v2:AAECAwQFBgcICQoLDA0ODw0jx/KJV8194T62WSTy9EcAVTynWSqKEwhQzt0ihk1AFmYzDgRzL9Ua34o2FUcG"
            "i9ZGm0tADw==:82a8f32d66db54150e3bc6656ca009b1eb25758dc89b9e917b482c13a70b294e")


class TokenStoreTests(TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.home = Path(self.tmp.name)

    def test_permissions_and_encrypted_round_trip(self):
        store = UserRemoteStore(self.home, "alice")
        secret = "rave_token_super_secret_value_12345"
        store.save_remote("lab", "https://lab.example.org:8443/", "userA", secret, insecure=False)

        tdir = self.home / "tokens"
        key_file = tdir / ".key"
        dcf_file = tdir / "alice.dcf"
        if os.name == "posix":
            # Windows has no such modes: there the account's own folder keeps others out
            self.assertEqual(stat.S_IMODE(os.stat(tdir).st_mode), 0o700)
            self.assertEqual(stat.S_IMODE(os.stat(key_file).st_mode), 0o600)
            self.assertEqual(stat.S_IMODE(os.stat(dcf_file).st_mode), 0o600)
        self.assertEqual(len(key_file.read_text(encoding="ascii").strip()), 64)

        # Plaintext token must NEVER appear on disk
        raw_text = dcf_file.read_text(encoding="utf-8")
        self.assertNotIn(secret, raw_text)
        self.assertIn(f"Remote.lab.Token: {token_format()}:", raw_text)

        # Listing omits decrypted token; get_remote(include_token=True) decrypts
        listed = store.list_remotes()
        self.assertEqual(len(listed), 1)
        self.assertNotIn("token", listed[0])
        self.assertEqual(listed[0]["url"], "https://lab.example.org:8443")

        got = store.get_remote("lab", include_token=True)
        self.assertEqual(got["token"], secret)
        self.assertEqual(got["remote_user"], "userA")

        # Updating URL without new token preserves encrypted token
        store.save_remote("lab", "https://lab2.example.org:8443", "userA", token=None)
        got2 = store.get_remote("lab", include_token=True)
        self.assertEqual(got2["url"], "https://lab2.example.org:8443")
        self.assertEqual(got2["token"], secret)

    def test_tampering_and_cross_user_isolation(self):
        key = ensure_master_key(self.home)
        enc = encrypt_token(key, safe_username("alice"), "lab", "rave_token_abc")
        self.assertEqual(decrypt_token(key, safe_username("alice"), "lab", enc), "rave_token_abc")

        # Tampered MAC fails
        parts = enc.split(":")
        bad_mac = f"{parts[0]}:{parts[1]}:{'0' * 64}"
        with self.assertRaises(TokenError):
            decrypt_token(key, safe_username("alice"), "lab", bad_mac)

        # Ciphertext bound to user + remote name
        with self.assertRaises(TokenError):
            decrypt_token(key, safe_username("bob"), "lab", enc)
        with self.assertRaises(TokenError):
            decrypt_token(key, safe_username("alice"), "other", enc)

    def test_each_format_is_written_as_the_system_asks_and_both_are_read(self):
        key = ensure_master_key(self.home)
        for form in ("v1", "v2") if openssl_program() else ("v2",):
            with self.subTest(form):
                with mock.patch.object(tokens, "token_format", return_value=form):
                    first = encrypt_token(key, "alice", "lab", "rave_token_caf\u00e9")
                    second = encrypt_token(key, "alice", "lab", "rave_token_caf\u00e9")
                self.assertTrue(first.startswith(form + ":"))
                self.assertNotEqual(first, second)
                self.assertEqual(decrypt_token(key, "alice", "lab", first), "rave_token_caf\u00e9")
                # another format's name on it, or a changed letter: refused
                other = "v2" if form == "v1" else "v1"
                body = first.split(":")[1]
                changed = first.replace(body, ("A" if body[0] != "A" else "B") + body[1:])
                for bad in (other + first[2:], changed, "v3" + first[2:], first + ":x", ""):
                    with self.assertRaises(TokenError):
                        decrypt_token(key, "alice", "lab", bad)

    def test_a_known_v2_token_reads_as_r_reads_it(self):
        # the same value is in installer/tests/cli/test-cli-remote.R
        key = "000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f"
        with (mock.patch.object(tokens, "token_format", return_value="v2"),
              mock.patch("launcher.tokens.secrets.token_bytes",
                         return_value=bytes(range(16)))):
            made = encrypt_token(key, "alice", "lab", KNOWN_TOKEN)
        self.assertEqual(made, KNOWN_V2)
        self.assertEqual(decrypt_token(key, "alice", "lab", KNOWN_V2), KNOWN_TOKEN)

    def test_a_v1_token_without_the_openssl_program_says_what_to_do(self):
        key = ensure_master_key(self.home)
        body = "AAAA"
        encoded = f"v1:{body}:{tokens._token_mac(key, 'v1', 'alice', 'lab', body)}"
        with (mock.patch.object(tokens, "openssl_program", return_value=""),
              self.assertRaises(TokenError) as caught):
            decrypt_token(key, "alice", "lab", encoded)
        self.assertIn("save the server again with its token", str(caught.exception))

    def test_separate_users_use_separate_files(self):
        alice = UserRemoteStore(self.home, "alice")
        bob = UserRemoteStore(self.home, "bob")
        alice.save_remote("lab", "https://a.example.org", "alice", "rave_token_a")
        bob.save_remote("lab", "https://b.example.org", "bob", "rave_token_b")
        self.assertEqual(alice.get_remote("lab", include_token=True)["token"], "rave_token_a")
        self.assertEqual(bob.get_remote("lab", include_token=True)["token"], "rave_token_b")
        self.assertTrue(alice.delete_remote("lab"))
        self.assertFalse((self.home / "tokens" / "alice.dcf").exists())
        self.assertEqual(bob.get_remote("lab", include_token=True)["token"], "rave_token_b")


class HostRestApiTests(TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.fake = make_fake_rave(self.tmp.name)
        env = mock.patch.dict(os.environ, self.fake.env)
        env.start()
        self.addCleanup(env.stop)
        # what a start leaves to the Action worker pool (the session limit's
        # stops) is kept, not run: no thread calls the fake rave later
        self.addCleanup(set_runner, actions._runner)
        self.executor = RecordingExecutor()
        set_runner(ActionRunner(executor=self.executor, on_done=lambda action: None))

        User = get_user_model()
        self.alice = User.objects.create_user(username="alice", password="pw")
        self.bob = User.objects.create_user(username="bob", password="pw")
        self.admin = User.objects.create_superuser(username="boss", password="pw")

        self.p1 = Profile.objects.create(
            path="/Applications/rave/profiles/rave.dcf",
            name="rave",
            kind="installer",
            label="Default RAVE",
            writable=False,
            position=0,
        )
        self.p2 = Profile.objects.create(
            path="/Users/boss/rave/profiles/clinical.dcf",
            name="clinical",
            kind="user",
            label="Clinical Lab",
            writable=True,
            position=1,
        )
        self.p3 = Profile.objects.create(
            path="/Users/boss/rave/profiles/secret.dcf",
            name="secret",
            kind="user",
            label="Secret Profile",
            writable=True,
            position=2,
        )

        self.g1 = Group.objects.create(name="alpha")
        self.g2 = Group.objects.create(name="beta")
        GroupSettings.objects.create(group=self.g1, profile=self.p1.path, enabled=True)
        GroupSettings.objects.create(group=self.g2, profile=self.p2.path, enabled=True)
        self.alice.groups.add(self.g1, self.g2)
        self.bob.groups.add(self.g1)

        self.alice_raw, prefix, digest = generate_api_token()
        self.alice_token = ApiToken.objects.create(
            user=self.alice, name="laptop", prefix=prefix, token_hash=digest, scopes="remote"
        )
        self.bob_raw, b_prefix, b_digest = generate_api_token()
        self.bob_token = ApiToken.objects.create(
            user=self.bob, name="bob-laptop", prefix=b_prefix, token_hash=b_digest, scopes="remote"
        )
        self.admin_raw, a_prefix, a_digest = generate_api_token()
        self.admin_token = ApiToken.objects.create(
            user=self.admin, name="admin-laptop", prefix=a_prefix, token_hash=a_digest, scopes="remote"
        )

    def _auth(self, token, extra=None):
        headers = {"HTTP_AUTHORIZATION": f"Bearer {token}"}
        if extra:
            headers.update(extra)
        return headers

    def test_auth_rejects_missing_revoked_wrong_user_and_local_owner_fallback(self):
        # Even from 127.0.0.1 (where LocalOwnerMiddleware runs), Bearer token is required
        r = self.client.get("/api/v1/whoami/")
        self.assertEqual(r.status_code, 401)

        r = self.client.get("/api/v1/whoami/", **self._auth("not_a_token"))
        self.assertEqual(r.status_code, 401)

        # X-Rave-User mismatch fails with 403
        r = self.client.get("/api/v1/whoami/", **self._auth(self.alice_raw, {"HTTP_X_RAVE_USER": "bob"}))
        self.assertEqual(r.status_code, 403)

        # Revoked token fails with 401
        self.alice_token.revoked = True
        self.alice_token.save()
        r = self.client.get("/api/v1/whoami/", **self._auth(self.alice_raw))
        self.assertEqual(r.status_code, 401)

    def test_profiles_list_hides_paths_and_respects_user_groups(self):
        r = self.client.get("/api/v1/profiles/", **self._auth(self.alice_raw))
        self.assertEqual(r.status_code, 200)
        profiles = r.json()["profiles"]
        self.assertEqual([p["name"] for p in profiles], ["rave", "clinical"])
        self.assertEqual([p["default"] for p in profiles], [True, False])
        # Never expose filesystem paths or internal details
        for item in profiles:
            self.assertEqual(set(item.keys()), {"name", "label", "default"})
            self.assertNotIn("/Applications/", json.dumps(item))

        # Setting Alice's default profile changes which one is marked default
        UserSettings.objects.create(user=self.alice, default_profile=self.p2.path)
        r2 = self.client.get("/api/v1/profiles/", **self._auth(self.alice_raw))
        self.assertEqual([p["name"] for p in r2.json()["profiles"]], ["clinical", "rave"])
        self.assertEqual([p["default"] for p in r2.json()["profiles"]], [True, False])

    def test_session_start_non_blocking_and_profile_selection(self):
        with override_settings(RAVE_COMMAND=self.fake.path):
            # Default profile selected by server when omitted
            r = self.client.post(
                "/api/v1/sessions/start/",
                data=json.dumps({}),
                content_type="application/json",
                **self._auth(self.alice_raw),
            )
            self.assertEqual(r.status_code, 202)
            body = r.json()
            self.assertEqual(body["job"], "job-261216-170000-FFFF")
            self.assertEqual(body["status"], "starting")
            calls = self.fake.calls()
            self.assertIn(f"--profile={self.p1.path}", calls[-1])
            self.assertIn("--owner=alice", calls[-1])

            # Alice can select her second allowed profile by name
            r2 = self.client.post(
                "/api/v1/sessions/start/",
                data=json.dumps({"profile": "clinical"}),
                content_type="application/json",
                **self._auth(self.alice_raw),
            )
            self.assertEqual(r2.status_code, 202)
            self.assertIn(f"--profile={self.p2.path}", self.fake.calls()[-1])

            # Alice CANNOT select secret profile not in her groups
            r3 = self.client.post(
                "/api/v1/sessions/start/",
                data=json.dumps({"profile": "secret"}),
                content_type="application/json",
                **self._auth(self.alice_raw),
            )
            self.assertEqual(r3.status_code, 403)

    def test_remote_profile_enforcement_and_three_step_precedence(self):
        from launcher.auth import owner_user

        User = get_user_model()
        owner = owner_user()
        UserSettings.objects.create(user=owner, default_profile=self.p2.path)

        # 1. Superuser with modified default_profile (p2) cannot run unassigned builtin p1
        UserSettings.objects.create(user=self.admin, default_profile=self.p2.path)
        r_prof = self.client.get("/api/v1/profiles/", **self._auth(self.admin_raw))
        self.assertEqual(r_prof.status_code, 200)
        self.assertEqual(
            r_prof.json()["profiles"],
            [{"name": "clinical", "label": "Clinical Lab", "default": True}],
        )
        with override_settings(RAVE_COMMAND=self.fake.path):
            r_ok = self.client.post(
                "/api/v1/sessions/start/", data=json.dumps({}),
                content_type="application/json", **self._auth(self.admin_raw),
            )
            self.assertEqual(r_ok.status_code, 202)
            self.assertIn(f"--profile={self.p2.path}", self.fake.calls()[-1])

            r_deny = self.client.post(
                "/api/v1/sessions/start/", data=json.dumps({"profile": "rave"}),
                content_type="application/json", **self._auth(self.admin_raw),
            )
            self.assertEqual(r_deny.status_code, 403)

        # 2. Superuser without user default -> enabled group default -> launcher settings default
        UserSettings.objects.filter(user=self.admin).delete()
        r_launcher = self.client.get("/api/v1/profiles/", **self._auth(self.admin_raw))
        self.assertEqual([p["name"] for p in r_launcher.json()["profiles"]], ["clinical"])

        g3 = Group.objects.create(name="gamma")
        GroupSettings.objects.create(group=g3, profile=self.p3.path, enabled=True)
        self.admin.groups.add(g3)
        r_group = self.client.get("/api/v1/profiles/", **self._auth(self.admin_raw))
        self.assertEqual([p["name"] for p in r_group.json()["profiles"]], ["secret"])

        # 3. Non-superuser in enabled group with empty profile falls back to launcher default
        dave = User.objects.create_user(username="dave", password="pw")
        dave_raw, dp, dd = generate_api_token()
        ApiToken.objects.create(user=dave, name="d", prefix=dp, token_hash=dd, scopes="remote")
        # No enabled group -> cannot start / empty profiles
        self.assertEqual(self.client.get("/api/v1/profiles/", **self._auth(dave_raw)).json()["profiles"], [])
        g_empty = Group.objects.create(name="empty")
        GroupSettings.objects.create(group=g_empty, profile="", enabled=True)
        dave.groups.add(g_empty)
        self.assertEqual(
            [p["name"] for p in self.client.get("/api/v1/profiles/", **self._auth(dave_raw)).json()["profiles"]],
            ["clinical"],
        )

    def test_session_start_host_selection_for_https_and_http_only(self):
        with (
            override_settings(
                RAVE_COMMAND=self.fake.path,
                ALLOWED_HOSTS=["192.168.0.100", "127.0.0.1", "lab.local.dipterix.org", "testserver"],
            ),
            mock.patch("launcher.api_views.local_addresses", return_value=frozenset({"127.0.0.1", "::1", "192.168.0.100"})),
        ):
            # HTTP-only accessed at non-loopback local IP -> binds that IP
            r_ip = self.client.post(
                "/api/v1/sessions/start/", data=json.dumps({}),
                content_type="application/json", HTTP_HOST="192.168.0.100:53347",
                **self._auth(self.alice_raw),
            )
            self.assertEqual(r_ip.status_code, 202)
            self.assertIn("--host=192.168.0.100", self.fake.calls()[-1])

            # HTTP-only accessed at 127.0.0.1 -> binds 0.0.0.0 (never pinned to localhost)
            r_lo = self.client.post(
                "/api/v1/sessions/start/", data=json.dumps({}),
                content_type="application/json", HTTP_HOST="127.0.0.1:53347",
                **self._auth(self.alice_raw),
            )
            self.assertEqual(r_lo.status_code, 202)
            self.assertIn("--host=0.0.0.0", self.fake.calls()[-1])

            # HTTPS active -> stays on 127.0.0.1 for Caddy proxy
            with mock.patch("launcher.api_views._https_base", return_value="https://lab.local.dipterix.org"):
                r_tls = self.client.post(
                    "/api/v1/sessions/start/", data=json.dumps({}),
                    content_type="application/json", HTTP_HOST="lab.local.dipterix.org",
                    secure=True, **self._auth(self.alice_raw),
                )
                self.assertEqual(r_tls.status_code, 202)
                self.assertIn("--host=127.0.0.1", self.fake.calls()[-1])

    def test_job_show_and_cross_user_isolation(self):
        Job.objects.create(
            job="job-alice-1", type="rave_session", status="running",
            owner="alice", user=self.alice, session_id="session-a1", port=17283,
            url="http://127.0.0.1:17283/",
        )
        Job.objects.create(
            job="job-bob-1", type="rave_session", status="running",
            owner="bob", user=self.bob, session_id="session-b1", port=17284,
            url="http://127.0.0.1:17284/",
        )
        Session.objects.create(
            id="session-a1", status="running", host="127.0.0.1", port=17283,
            url="http://127.0.0.1:17283/", profile=self.p1.path, job="job-alice-1",
            user=self.alice, group=self.g2,
        )
        Session.objects.create(
            id="session-b1", status="running", host="127.0.0.1", port=17284,
            url="http://127.0.0.1:17284/", profile=self.p1.path, job="job-bob-1",
            user=self.bob, group=self.g1,
        )
        Session.objects.create(
            id="session-b-priv", status="running", host="127.0.0.1", port=17285,
            url="http://127.0.0.1:17285/", profile=self.p1.path,
            user=self.bob, group=None,
        )

        # Alice is in alpha & beta: sees her beta session and Bob's alpha session (not Bob's private)
        r = self.client.get("/api/v1/status/", **self._auth(self.alice_raw))
        self.assertEqual(r.status_code, 200)
        body = r.json()
        self.assertEqual(body["groups"], ["alpha", "beta"])
        self.assertEqual(body["default_group"], "alpha")
        by_id = {s["id"]: s for s in body["sessions"]}
        self.assertEqual(set(by_id), {"session-a1", "session-b1"})
        self.assertEqual(by_id["session-a1"]["profile"], "Default RAVE")
        self.assertEqual(by_id["session-a1"]["owner"], "beta:alice")
        self.assertTrue(by_id["session-a1"]["can_stop"])
        self.assertTrue(by_id["session-a1"]["can_delete"])
        self.assertEqual(by_id["session-b1"]["owner"], "alpha:bob")
        self.assertFalse(by_id["session-b1"]["can_stop"])
        self.assertFalse(by_id["session-b1"]["can_delete"])

        # Bob is only in alpha: cannot see Alice's beta session
        r_bob = self.client.get("/api/v1/status/", **self._auth(self.bob_raw))
        self.assertEqual({s["id"] for s in r_bob.json()["sessions"]},
                         {"session-b1", "session-b-priv"})

        # Alice can query her own job and Bob's shared rave_session job, not Bob's install job
        r_ok = self.client.get("/api/v1/jobs/job-alice-1/?timeout=1", **self._auth(self.alice_raw))
        self.assertEqual(r_ok.status_code, 200)
        self.assertEqual(r_ok.json()["status"], "running")
        self.assertFalse(r_ok.json()["timed_out"])

        self.assertEqual(
            self.client.get("/api/v1/jobs/job-bob-1/", **self._auth(self.alice_raw)).status_code,
            200,
        )
        Job.objects.create(job="job-bob-install", type="install", status="running",
                           owner="bob", user=self.bob)
        self.assertEqual(
            self.client.get("/api/v1/jobs/job-bob-install/", **self._auth(self.alice_raw)).status_code,
            404,
        )
        self.assertEqual(
            self.client.get("/api/v1/jobs/job-alice-1/", **self._auth(self.bob_raw)).status_code,
            404,
        )

        # Alice cannot stop or delete Bob's shared session, nor stop/delete his job
        self.assertEqual(
            self.client.post("/api/v1/sessions/session-b1/stop/", **self._auth(self.alice_raw)).status_code,
            403,
        )
        self.assertEqual(
            self.client.post("/api/v1/sessions/session-b1/delete/", **self._auth(self.alice_raw)).status_code,
            403,
        )
        self.assertEqual(
            self.client.post("/api/v1/jobs/job-bob-1/stop/", **self._auth(self.alice_raw)).status_code,
            404,
        )

        # API session start validates and records chosen group, and preserves owner on shared restart
        from launcher.models import PendingSessionGroup
        with override_settings(RAVE_COMMAND=self.fake.path):
            r_bad = self.client.post(
                "/api/v1/sessions/start/", data=json.dumps({"group": "beta"}),
                content_type="application/json", **self._auth(self.bob_raw),
            )
            self.assertEqual(r_bad.status_code, 403)
            r_beta = self.client.post(
                "/api/v1/sessions/start/", data=json.dumps({"group": "beta"}),
                content_type="application/json", **self._auth(self.alice_raw),
            )
            self.assertEqual(r_beta.status_code, 202)
            self.assertEqual(PendingSessionGroup.objects.get(job=r_beta.json()["job"]).group, self.g2)
            PendingSessionGroup.objects.all().delete()
            r_priv = self.client.post(
                "/api/v1/sessions/start/", data=json.dumps({"group": ""}),
                content_type="application/json", **self._auth(self.alice_raw),
            )
            self.assertEqual(r_priv.status_code, 202)
            self.assertFalse(PendingSessionGroup.objects.exists())
            r_restart = self.client.post(
                "/api/v1/sessions/start/", data=json.dumps({"session": "session-b1"}),
                content_type="application/json", **self._auth(self.alice_raw),
            )
            self.assertEqual(r_restart.status_code, 202)
            self.assertIn("--owner=bob", self.fake.calls()[-1])
            # Kicked-out user cannot even restart their own stopped session via API
            self.bob.groups.clear()
            r_kicked = self.client.post(
                "/api/v1/sessions/start/", data=json.dumps({"session": "session-b1"}),
                content_type="application/json", **self._auth(self.bob_raw),
            )
            self.assertEqual(r_kicked.status_code, 403)

    def test_log_tail_caps_at_1000_lines_and_hides_server_path(self):
        log_file = Path(self.tmp.name) / "big.log"
        log_file.write_text("".join(f"line-{i}\n" for i in range(1, 1501)), encoding="utf-8")
        Job.objects.create(
            job="job-log-1", type="rave_session", status="running",
            owner="alice", user=self.alice, log=str(log_file),
        )

        r = self.client.get("/api/v1/logs/job/job-log-1/?lines=5000", **self._auth(self.alice_raw))
        self.assertEqual(r.status_code, 200)
        data = r.json()
        self.assertEqual(data["lines"], 1000)
        self.assertTrue(data["truncated"])
        self.assertTrue(data["text"].startswith("line-501\n"))
        self.assertTrue(data["text"].endswith("line-1500\n"))
        self.assertNotIn("path", data)
        self.assertNotIn(str(log_file), json.dumps(data))


class RemoteUrlValidationTests(TestCase):
    def test_ssrf_and_https_rules(self):
        self.assertEqual(
            validate_remote_url("https://lab.local.dipterix.org:8443/"),
            "https://lab.local.dipterix.org:8443",
        )
        # Non-superuser cannot target loopback or plain HTTP
        with self.assertRaises(RemoteError):
            validate_remote_url("https://127.0.0.1:8443", is_superuser=False)
        with self.assertRaises(RemoteError):
            validate_remote_url("https://localhost:8443", is_superuser=False)
        with self.assertRaises(RemoteError):
            validate_remote_url("https://169.254.169.254", is_superuser=False)
        with self.assertRaises(RemoteError):
            validate_remote_url("http://lab.example.org:17283", is_superuser=False, allow_insecure=False)
        # Superuser can target loopback HTTP for local testing
        self.assertEqual(
            validate_remote_url("http://127.0.0.1:17283", is_superuser=True),
            "http://127.0.0.1:17283",
        )


class ToolsAndAppsRemoteUiTests(TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.home = Path(self.tmp.name)
        User = get_user_model()
        self.alice = User.objects.create_user(username="alice", password="pw")
        self.bob = User.objects.create_user(username="bob", password="pw")

    def _remote_client(self, user):
        client = Client(REMOTE_ADDR="192.0.2.50")
        client.force_login(user)
        return client

    def test_per_user_tokens_and_remotes_are_isolated_on_tools(self):
        with override_settings(DATA_DIR=self.home):
            alice_cli = self._remote_client(self.alice)
            bob_cli = self._remote_client(self.bob)

            # Alice creates an incoming API token
            r = alice_cli.post("/tools/tokens/add/", {"name": "alice-laptop"})
            self.assertEqual(r.status_code, 200)
            data = r.json()
            self.assertTrue(data["raw_token"].startswith("rave_token_"))
            self.assertIn("alice-laptop", data["tokens_html"])
            tok_id = ApiToken.objects.get(user=self.alice, name="alice-laptop").pk

            # Bob cannot see or revoke Alice's token
            self.assertNotIn("alice-laptop", bob_cli.get("/tools/").content.decode())
            self.assertEqual(bob_cli.post(f"/tools/tokens/{tok_id}/revoke/").status_code, 404)

            # Alice adds a remote server (without live network verify)
            r2 = alice_cli.post("/tools/remotes/add/", {
                "name": "lab1",
                "url": "https://lab1.local.dipterix.org:8443",
                "remote_user": "alice",
                "token": "rave_token_secret_remote_1",
            })
            self.assertEqual(r2.status_code, 200)
            self.assertIn("lab1", r2.json()["remotes_html"])

            # Non-admin Alice is blocked from loopback SSRF
            r_ssrf = alice_cli.post("/tools/remotes/add/", {
                "name": "loop",
                "url": "https://127.0.0.1:8443",
                "token": "rave_token_x",
            })
            self.assertEqual(r_ssrf.status_code, 400)

            # Bob cannot see, edit, test, or delete Alice's remote server
            self.assertNotIn("lab1", bob_cli.get("/tools/").content.decode())
            self.assertEqual(bob_cli.get("/tools/remotes/lab1/").status_code, 404)
            self.assertEqual(bob_cli.post("/tools/remotes/lab1/delete/").status_code, 404)

            # Token file on disk is 0600 and encrypted
            dcf = self.home / "tokens" / "alice.dcf"
            self.assertTrue(dcf.exists())
            self.assertNotIn("rave_token_secret_remote_1", dcf.read_text(encoding="utf-8"))

    def test_apps_mixes_remote_sessions_and_pulls_remote_log_on_demand(self):
        with override_settings(DATA_DIR=self.home):
            UserRemoteStore(self.home, "alice").save_remote(
                "lab1", "https://lab1.local.dipterix.org:8443", "alice", "rave_token_secret_1"
            )
            fake_payload = {
                "user": "alice",
                "https_active": True,
                "can_start": True,
                "profiles": [
                    {"name": "rave", "label": "Default RAVE", "default": True},
                    {"name": "clinical", "label": "Clinical Lab", "default": False},
                ],
                "groups": ["alpha", "beta"],
                "default_group": "alpha",
                "sessions": [{
                    "id": "session-261218-100000-EST-ABCD",
                    "job": "job-261218-100000-0001",
                    "job_label": "job-261218-100000-0001",
                    "owner": "alpha:alice",
                    "group": "alpha",
                    "status": "running",
                    "running": True,
                    "starting": False,
                    "busy": True,
                    "profile": "Clinical Lab",
                    "url": "https://lab1.local.dipterix.org:8443/s/session-261218-100000-EST-ABCD/",
                    "can_stop": True,
                }],
            }
            cache = RemoteCache(ttl=60.0, fetcher=lambda user, entry: fake_payload)
            set_remote_cache(cache)
            self.addCleanup(set_remote_cache, None)
            # Pre-populate synchronously so no background thread runs during assertions
            cache.snapshot(self.alice, sync=True)

            alice_cli = self._remote_client(self.alice)
            resp = alice_cli.get("/apps/")
            self.assertEqual(resp.status_code, 200)
            html = resp.content.decode()
            self.assertIn("session-261218-100000-EST-ABCD", html)
            self.assertIn("alpha:alice", html)
            self.assertIn("lab1", html)
            self.assertIn("https://lab1.local.dipterix.org:8443/s/session-261218-100000-EST-ABCD/", html)
            self.assertIn('id="launcher_start_server"', html)

            # /state/ includes remote session log entry
            st = alice_cli.get("/state/?tables=1").json()
            remote_logs = [e for e in st["logs"] if e.get("remote") == "lab1"]
            self.assertEqual(len(remote_logs), 1)
            self.assertEqual(remote_logs[0]["id"], "job-261218-100000-0001")

            # Remote start & log endpoints proxy cleanly through RemoteClient
            with mock.patch("launcher.remote_client.RemoteClient.start_session",
                            return_value={"job": "job-remote-9", "status": "starting"}) as m_start:
                r_start = alice_cli.post("/apps/start/", {"remote": "lab1", "profile": "clinical"})
                self.assertEqual(r_start.status_code, 202)
                self.assertEqual(r_start.json()["job"], "job-remote-9")
                m_start.assert_called_once_with(profile="clinical", session="", port="")
                m_start.reset_mock()
                r_start_g = alice_cli.post("/apps/start/", {"remote": "lab1", "profile": "clinical", "group": "beta"})
                self.assertEqual(r_start_g.status_code, 202)
                m_start.assert_called_once_with(profile="clinical", session="", port="", group="beta")

            with mock.patch("launcher.remote_client.RemoteClient.tail_log",
                            return_value={"text": "hello\nworld\n", "lines": 2, "truncated": False, "label": "job-1 (log)"}) as m_log:
                r_log = alice_cli.get("/logs/remote/lab1/job/job-261218-100000-0001/?lines=1000")
                self.assertEqual(r_log.status_code, 200)
                self.assertEqual(r_log.json()["text"], "hello\nworld\n")
                self.assertTrue(r_log.json()["reset"])
                m_log.assert_called_once_with("job", "job-261218-100000-0001", file="log", lines=1000)

            # Bob cannot fetch logs from Alice's remote server
            bob_cli = self._remote_client(self.bob)
            self.assertEqual(bob_cli.get("/logs/remote/lab1/job/job-261218-100000-0001/").status_code, 404)

