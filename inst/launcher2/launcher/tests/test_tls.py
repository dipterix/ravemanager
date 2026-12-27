"""Tests of launcher/tls.py: the identity, the key and request made by
/usr/bin/openssl, the broker client against a stand-in broker at 127.0.0.1
(tests/fake_broker.py), the swap of the pair, renewal timing and the
addresses. No test reaches a real broker or changes DNS."""
import base64
import hashlib
import os
import tempfile
import threading
import time
from pathlib import Path
from unittest import mock

from django.test import SimpleTestCase, override_settings

from launcher import tls
from launcher.tests.fake_broker import FakeBroker, TestCA, needs_https, openssl

DAY = 86400.0


@needs_https
class TlsCase(SimpleTestCase):
    @classmethod
    def setUpClass(cls):
        super().setUpClass()
        cls.ca = TestCA()

    @classmethod
    def tearDownClass(cls):
        cls.ca.close()
        super().tearDownClass()

    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.folder = Path(scratch.name) / "tls"
        self.broker = FakeBroker(self.ca).start()
        self.addCleanup(self.broker.stop)

    def identity(self):
        return tls.Identity.load(self.folder)

    def files(self):
        return sorted(os.listdir(self.folder))


class IdentityTests(TlsCase):
    def test_made_once_and_kept(self):
        first = self.identity()
        self.assertRegex(first.secret, r"^[0-9a-f]{64}$")
        digest = hashlib.sha256(first.secret.encode("ascii")).digest()
        short = base64.b32encode(digest).decode("ascii").lower()[:8]
        self.assertEqual(first.prefix, "lab")
        self.assertEqual(first.install_id, f"lab-{short}")
        self.assertRegex(first.install_id, r"^lab-[a-z2-7]{8}$")
        self.assertEqual(first.name, first.install_id + ".local.dipterix.org")
        self.assertEqual(first.address, "")
        self.assertIsNone(first.last_try)
        again = self.identity()
        self.assertEqual((again.secret, again.name), (first.secret, first.name))
        text = (self.folder / "identity.dcf").read_text()
        self.assertIn("Secret: " + first.secret, text)
        self.assertIn("Prefix: lab", text)
        self.assertIn("Name: " + first.name, text)

    def test_id_and_name_follow_the_secret_and_prefix(self):
        self.folder.mkdir(parents=True)
        secret = "ab" * 32
        (self.folder / "identity.dcf").write_text(
            "Secret: %s\nInstallId: forged\nName: cert.dipterix.org\nAddress: 10.0.0.2\n" % secret)
        identity = self.identity()
        self.assertEqual(identity.install_id, tls.install_id_of(secret))
        self.assertEqual(identity.name, tls.install_id_of(secret) + ".local.dipterix.org")
        self.assertEqual(identity.address, "10.0.0.2")
        renamed = tls.Identity.load(self.folder, prefix="neuro-1")
        self.assertEqual(renamed.prefix, "neuro-1")
        self.assertEqual(renamed.install_id, f"neuro-1-{tls.short_id_of(secret)}")
        self.assertEqual(renamed.name, f"neuro-1-{tls.short_id_of(secret)}.local.dipterix.org")
        # invalid prefix falls back to lab
        fallback = tls.Identity.load(self.folder, prefix="bad_prefix")
        self.assertEqual(fallback.prefix, "lab")

    def test_saved_base_domain_applies_only_to_primary_broker(self):
        identity = self.identity()
        identity.save(Broker=tls.PRIMARY_BROKER, BaseDomain="local.rave.wiki")
        primary = tls.Identity.load(self.folder, broker=tls.PRIMARY_BROKER)
        self.assertTrue(primary.name.endswith(".local.rave.wiki"))
        dipterix = tls.Identity.load(self.folder, broker=tls.DEFAULT_BROKER)
        self.assertTrue(dipterix.name.endswith(".local.dipterix.org"))
        custom = tls.Identity.load(self.folder, broker="https://cert.example.org")
        self.assertTrue(custom.name.endswith(".local.dipterix.org"))

    def test_a_broken_secret_makes_a_new_identity(self):
        self.folder.mkdir(parents=True)
        (self.folder / "identity.dcf").write_text("Secret: short\nAddress: 10.0.0.2\n")
        identity = self.identity()
        self.assertRegex(identity.secret, r"^[0-9a-f]{64}$")
        self.assertEqual(identity.address, "")

    def test_save_and_last_try(self):
        identity = self.identity()
        identity.save(LastError="it failed", LastTry=tls.stamp(1_000_000.0))
        again = self.identity()
        self.assertEqual(again.last_error, "it failed")
        self.assertEqual(again.last_try, 1_000_000.0)


class OpensslTests(TlsCase):
    def test_key_and_request_carry_the_name(self):
        self.folder.mkdir(parents=True)
        key, csr = self.folder / "k.pem", self.folder / "r.pem"
        tls.make_key(key)
        tls.make_csr(key, "abc.local.dipterix.org", csr)
        text = openssl("req", "-in", str(csr), "-noout", "-text", "-verify")
        self.assertIn("DNS:abc.local.dipterix.org", text)
        self.assertRegex(text, r"CN ?= ?abc\.local\.dipterix\.org")
        self.assertIn("prime256v1", openssl("pkey", "-in", str(key), "-noout", "-text"))

    def test_read_certificate(self):
        self.ca.make_pair(self.folder, "abc.local.dipterix.org", days=90)
        before = time.time()
        certificate = tls.read_certificate(self.folder / "cert.pem")
        self.assertEqual(certificate.names, ("abc.local.dipterix.org",))
        self.assertLess(abs(certificate.not_before - before), 120)
        self.assertAlmostEqual(certificate.not_after - certificate.not_before, 90 * DAY, delta=5)

    def test_check_pair(self):
        name = "abc.local.dipterix.org"
        self.ca.make_pair(self.folder, name)
        certificate = tls.check_pair(self.folder, name)
        now = time.time()
        with self.assertRaisesMessage(tls.TlsError, "is for abc.local.dipterix.org, not for x.y"):
            tls.check_pair(self.folder, "x.y")
        with self.assertRaisesMessage(tls.TlsError, "expired on"):
            tls.check_pair(self.folder, name, certificate.not_after + 1)
        with self.assertRaisesMessage(tls.TlsError, "valid only from"):
            tls.check_pair(self.folder, name, certificate.not_before - DAY)
        tls.make_key(self.folder / "key.pem")
        with self.assertRaisesMessage(tls.TlsError, "does not match the key"):
            tls.check_pair(self.folder, name, now)
        (self.folder / "cert.pem").unlink()
        with self.assertRaisesMessage(tls.TlsError, "There is no certificate yet."):
            tls.check_pair(self.folder, name, now)

    def test_renewal_due_at_a_third_of_the_lifetime(self):
        certificate = tls.Certificate((), 0.0, 90 * DAY, "")
        self.assertFalse(certificate.renewal_due(59 * DAY))
        self.assertTrue(certificate.renewal_due(61 * DAY))
        short = tls.Certificate((), 0.0, 6 * DAY, "")
        self.assertFalse(short.renewal_due(3.9 * DAY))
        self.assertTrue(short.renewal_due(4.1 * DAY))


class RequestTests(TlsCase):
    def request(self, address="192.168.1.20", **kwargs):
        return tls.request_certificate(self.folder, self.broker.url, address, **kwargs)

    def test_success(self):
        certificate = self.request()
        identity = self.identity()
        self.assertEqual(certificate.names, (identity.name,))
        self.assertEqual(self.files(), ["cert.pem", "identity.dcf", "key.pem"])
        self.assertEqual(identity.address, "192.168.1.20")
        self.assertEqual(identity.last_error, "")
        self.assertIsNotNone(identity.last_try)
        tls.check_pair(self.folder, identity.name)
        [(path, payload)] = self.broker.requests
        self.assertEqual(path, "/provision")
        self.assertEqual(sorted(payload), ["csr_pem", "install_id", "install_secret", "lan_ip"])
        self.assertEqual(payload["install_id"], identity.install_id)
        self.assertEqual(payload["install_secret"], identity.secret)
        self.assertEqual(payload["lan_ip"], "192.168.1.20")
        self.assertIn("BEGIN CERTIFICATE REQUEST", payload["csr_pem"])
        # the private key never leaves this Mac
        key = (self.folder / "key.pem").read_text()
        self.assertNotIn("PRIVATE KEY", repr(payload))
        self.assertNotIn(key.splitlines()[1], repr(payload))

    def test_each_request_makes_a_new_key(self):
        self.request()
        first = (self.folder / "key.pem").read_text()
        self.request()
        self.assertNotEqual((self.folder / "key.pem").read_text(), first)

    def assert_failure_keeps_the_pair(self, text, address="192.168.1.20"):
        # after a request that worked
        cert = (self.folder / "cert.pem").read_text()
        key = (self.folder / "key.pem").read_text()
        with self.assertRaisesMessage(tls.TlsError, text):
            self.request(address)
        self.assertEqual((self.folder / "cert.pem").read_text(), cert)
        self.assertEqual((self.folder / "key.pem").read_text(), key)
        self.assertEqual(self.files(), ["cert.pem", "identity.dcf", "key.pem"])
        identity = self.identity()
        self.assertIn(text, identity.last_error)
        self.assertEqual(identity.address, "192.168.1.20")
        return identity

    def test_refusal(self):
        self.request()
        self.broker.reply = (403, {"detail": "Invalid install secret"})
        self.assert_failure_keeps_the_pair("The certificate broker refused (403): Invalid install secret")

    def test_rate_limit(self):
        self.request()
        self.broker.reply = (429, {"detail": "ACME error: urn:ietf:params:acme:error:rateLimited\n too many"})
        identity = self.assert_failure_keeps_the_pair("Let's Encrypt's rate limit stopped the request")
        self.assertNotIn("\n", identity.last_error)

    def test_validation_error_list(self):
        self.request()
        self.broker.reply = (422, {"detail": [{"loc": ["body", "install_secret"], "msg": "Field required"}]})
        self.assert_failure_keeps_the_pair("refused (422): Field required")

    def test_certificate_for_another_name(self):
        self.request()
        self.broker.name = "cert.dipterix.org"
        self.assert_failure_keeps_the_pair("is for cert.dipterix.org, not for")

    def test_certificate_for_another_key(self):
        self.request()
        self.broker.other_key = True
        self.assert_failure_keeps_the_pair("does not match the key")

    def test_answer_without_certificate(self):
        self.request()
        self.broker.reply = (200, {"fqdn": "x"})
        self.assert_failure_keeps_the_pair("answered without a certificate")

    def test_answer_for_another_name(self):
        self.request()
        self.broker.reply = (200, {"fqdn": "other.local.dipterix.org",
                                   "cert_pem": "-----BEGIN CERTIFICATE-----\n"})
        self.assert_failure_keeps_the_pair("answered for other.local.dipterix.org")

    def test_answer_not_json(self):
        self.request()
        self.broker.reply = (200, b"<html>")
        self.assert_failure_keeps_the_pair("not a JSON object")

    def test_timeout(self):
        self.request()
        self.broker.delay = 2.0
        # answered without signing: the test CA may be gone by then
        self.broker.reply = (500, {"detail": "too late"})
        with mock.patch.object(tls, "TIMEOUT", 0.3):
            self.assert_failure_keeps_the_pair("Could not reach the certificate broker")

    def test_nothing_listens(self):
        self.request()
        self.broker.stop()
        self.assert_failure_keeps_the_pair("Could not reach the certificate broker")

    def test_unusable_address_rejected_locally(self):
        self.request()
        count = len(self.broker.requests)
        for address in ("169.254.1.1", "0.0.0.0", "224.0.0.1", "240.0.0.1", "255.255.255.255",
                        "fe80::1", "", "192.168.1"):
            with self.subTest(address=address):
                with self.assertRaisesMessage(tls.TlsError, "is not a usable IPv4 address"):
                    self.request(address)
        self.assertEqual(len(self.broker.requests), count)

    def test_public_and_loopback_addresses_reach_broker(self):
        for address in ("203.0.113.10", "127.0.0.1"):
            with self.subTest(address=address):
                self.request(address)
                self.assertEqual(self.broker.requests[-1][1]["lan_ip"], address)

    def test_a_real_broker_is_refused_under_test(self):
        for broker in ("https://cert.dipterix.org", "https://localhost:1", "https://10.0.0.1"):
            with self.subTest(broker=broker):
                with self.assertRaisesMessage(tls.TlsError, "Under test, the certificate broker "
                                                            "must be at 127.0.0.1"):
                    tls.request_certificate(self.folder, broker, "192.168.1.20")
        self.assertFalse((self.folder / "key.pem").exists())

    @override_settings(TLS_LOCAL_BROKER_ONLY=False)
    def test_broker_url_must_be_https(self):
        self.assertEqual(tls.broker_url("https://cert.dipterix.org/", "/provision"),
                         "https://cert.dipterix.org/provision")
        self.assertEqual(tls.broker_url("http://127.0.0.1:8000", "/x"), "http://127.0.0.1:8000/x")
        for broker in ("http://cert.dipterix.org", "", "cert.dipterix.org", "https://",
                       "http://localhost:8000", "ftp://127.0.0.1"):
            with self.subTest(broker=broker):
                with self.assertRaisesMessage(tls.TlsError, "CertBroker must be an https address"):
                    tls.broker_url(broker, "/provision")

    def test_one_request_at_a_time(self):
        self.broker.delay = 0.5
        results = []

        def work():
            try:
                self.request()
                results.append("ok")
            except tls.TlsError as error:
                results.append(str(error))

        thread = threading.Thread(target=work)
        thread.start()
        while not self.broker.requests:
            time.sleep(0.01)
        with self.assertRaisesMessage(tls.TlsError, "runs already"):
            self.request()
        thread.join(10)
        self.assertEqual(results, ["ok"])

    def test_the_clock_sets_last_try(self):
        self.broker.reply = (500, {"detail": "ACME error: boom"})
        with self.assertRaises(tls.TlsError):
            self.request(clock=lambda: 2_000_000.0)
        identity = self.identity()
        self.assertEqual(identity.last_try, 2_000_000.0)
        self.assertEqual(identity.last_error, "The certificate broker refused (500): ACME error: boom")


class UpdateAddressTests(TlsCase):
    def test_update(self):
        tls.update_address(self.folder, self.broker.url, "10.1.2.3")
        identity = self.identity()
        self.assertEqual(identity.address, "10.1.2.3")
        [(path, payload)] = self.broker.requests
        self.assertEqual(path, "/update-ip")
        self.assertEqual(payload, {"install_id": identity.install_id,
                                   "install_secret": identity.secret, "lan_ip": "10.1.2.3"})

    def test_refused(self):
        tls.update_address(self.folder, self.broker.url, "10.1.2.3")
        self.broker.reply = (403, {"detail": "Invalid install secret"})
        with self.assertRaisesMessage(tls.TlsError, "refused (403)"):
            tls.update_address(self.folder, self.broker.url, "10.9.9.9")
        self.assertEqual(self.identity().address, "10.1.2.3")
        with self.assertRaisesMessage(tls.TlsError, "is not a usable IPv4 address"):
            tls.update_address(self.folder, self.broker.url, "169.254.1.1")


class RetryTests(TlsCase):
    def test_six_hours_after_a_failure(self):
        identity = self.identity()
        self.assertTrue(tls.may_retry(identity, 1000.0))
        identity.save(LastError="failed", LastTry=tls.stamp(1000.0))
        self.assertFalse(tls.may_retry(identity, 1000.0 + 3600))
        self.assertFalse(tls.may_retry(identity, 1000.0 + 6 * 3600 - 1))
        self.assertTrue(tls.may_retry(identity, 1000.0 + 6 * 3600))
        identity.save(LastError="")
        self.assertTrue(tls.may_retry(identity, 1000.0 + 60))


class AddressTests(SimpleTestCase):
    def test_is_private(self):
        for address in ("10.0.0.1", "172.16.0.1", "172.31.255.254", "192.168.0.1", " 10.1.1.1 "):
            self.assertTrue(tls.is_private(address), address)
        for address in ("172.32.0.1", "8.8.8.8", "127.0.0.1", "169.254.0.1", "::1", "fd00::1",
                        "", None, "10.0.0"):
            self.assertFalse(tls.is_private(address), address)

    def test_is_network_address(self):
        for address in ("10.0.0.1", "172.16.0.1", "192.168.0.1", "203.0.113.10", "100.64.0.1",
                        " 172.32.0.1 "):
            self.assertTrue(tls.is_network_address(address), address)
        for address in ("127.0.0.1", "0.0.0.0", "169.254.0.1", "224.0.0.1", "240.0.0.1",
                        "255.255.255.255", "::1", "fd00::1", "", None, "10.0.0"):
            self.assertFalse(tls.is_network_address(address), address)
        self.assertTrue(tls.is_network_address("127.0.0.1", allow_loopback=True))
        self.assertFalse(tls.is_network_address("169.254.0.1", allow_loopback=True))

    def fake_route(self, text, status=0):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        path = Path(scratch.name) / "route"
        path.write_text("#!/bin/sh\ncat <<'END'\n%s\nEND\nexit %d\n" % (text, status))
        path.chmod(0o755)
        return mock.patch.object(tls, "ROUTE", str(path))

    def interfaces(self, mapping):
        import socket
        items = {name: [mock.Mock(family=socket.AF_INET if ":" not in a else socket.AF_INET6,
                                  address=a) for a in addresses]
                 for name, addresses in mapping.items()}
        return mock.patch("psutil.net_if_addrs", return_value=items)

    @needs_https
    def test_default_route_address(self):
        route = "   route to: default\ndestination: default\n  interface: en9\n      flags: <UP>"
        with self.fake_route(route), self.interfaces(
                {"en0": ["192.168.7.7"], "en9": ["fe80::1", "10.20.30.40"]}):
            self.assertEqual(tls.default_route_address(), "10.20.30.40")
        with self.fake_route(route), self.interfaces({"en9": ["203.0.113.4"]}):
            self.assertEqual(tls.default_route_address(), "203.0.113.4")
        with self.fake_route(route), self.interfaces({"en9": ["169.254.1.2"]}):
            self.assertIsNone(tls.default_route_address())
        with self.fake_route("route: writing to routing socket: not in table", 1), \
                self.interfaces({"en9": ["10.20.30.40"]}):
            self.assertIsNone(tls.default_route_address())
        with mock.patch.object(tls, "ROUTE", "/nonexistent/route"):
            self.assertIsNone(tls.default_route_address())

    def test_network_addresses_default_first(self):
        with mock.patch("launcher.net.ipv4_addresses",
                        return_value=["10.0.0.5", "169.254.3.3", "192.168.1.9", "203.0.113.4"]), \
                mock.patch.object(tls, "default_route_address", return_value="192.168.1.9"):
            self.assertEqual(tls.network_addresses(),
                             ["192.168.1.9", "10.0.0.5", "203.0.113.4"])
        with mock.patch("launcher.net.ipv4_addresses", return_value=["203.0.113.4"]), \
                mock.patch.object(tls, "default_route_address", return_value="203.0.113.4"):
            self.assertEqual(tls.network_addresses(), ["203.0.113.4"])
        with mock.patch("launcher.net.ipv4_addresses", return_value=["10.0.0.5"]), \
                mock.patch.object(tls, "default_route_address", return_value=None):
            self.assertEqual(tls.network_addresses(), ["10.0.0.5"])

    def test_resolves_to(self):
        answer = [(2, 1, 6, "", ("10.0.0.5", 0))]
        with mock.patch("socket.getaddrinfo", return_value=answer):
            self.assertTrue(tls.resolves_to("x.local.dipterix.org", "10.0.0.5"))
            self.assertFalse(tls.resolves_to("x.local.dipterix.org", "10.0.0.6"))
        with mock.patch("socket.getaddrinfo", side_effect=OSError("nodename nor servname")):
            self.assertFalse(tls.resolves_to("x.local.dipterix.org", "10.0.0.5"))

    def test_one_line(self):
        self.assertEqual(tls.one_line("a\n  b\tc "), "a b c")
        self.assertEqual(tls.one_line("x" * 10, limit=4), "xxxx...")


class BrokerProbeTests(TlsCase):
    def test_probe_broker_healthy_and_base_domain(self):
        self.assertEqual(tls.probe_broker(self.broker.url), (True, "local.dipterix.org"))
        self.broker.health_reply = (200, {"status": "ok", "base_domain": "local.rave.wiki"})
        self.assertEqual(tls.probe_broker(self.broker.url), (True, "local.rave.wiki"))
        self.broker.health_reply = (200, {"status": "ok"})
        self.assertEqual(tls.probe_broker(self.broker.url), (True, None))
        self.broker.health_reply = (200, {"status": "ok", "base_domain": "bad_domain"})
        self.assertEqual(tls.probe_broker(self.broker.url), (True, None))

    def test_probe_broker_refuses_unhealthy_and_non_local_under_test(self):
        for reply in ((500, {"status": "error"}), (200, {"status": "degraded"}),
                      (200, b"<html>ok</html>"), (404, {"detail": "nope"})):
            self.broker.health_reply = reply
            self.assertEqual(tls.probe_broker(self.broker.url), (False, None))
        # under test, real broker hostnames are skipped without network
        self.assertEqual(tls.probe_broker("https://cert.rave.wiki"), (False, None))
        self.assertEqual(tls.choose_default_broker(), (tls.DEFAULT_BROKER, None))

    def test_probe_broker_honors_wall_clock_timeout(self):
        self.broker.health_delay = 1.0
        started = time.monotonic()
        self.assertEqual(tls.probe_broker(self.broker.url, timeout=0.2), (False, None))
        self.assertLess(time.monotonic() - started, 0.8)

    def test_choose_default_broker_prefers_healthy_primary(self):
        self.broker.health_reply = (200, {"status": "ok", "base_domain": "local.rave.wiki"})
        self.assertEqual(
            tls.choose_default_broker(primary=self.broker.url, fallback=tls.DEFAULT_BROKER),
            (self.broker.url, "local.rave.wiki"),
        )
        self.broker.health_reply = (503, {"detail": "down"})
        self.assertEqual(
            tls.choose_default_broker(primary=self.broker.url, fallback=tls.DEFAULT_BROKER),
            (tls.DEFAULT_BROKER, None),
        )

    def test_request_certificate_discovers_primary_base_domain_only(self):
        rave_broker = FakeBroker(self.ca, base_domain="local.rave.wiki").start()
        self.addCleanup(rave_broker.stop)
        with mock.patch.object(tls, "PRIMARY_BROKER", rave_broker.url):
            cert = tls.request_certificate(self.folder, rave_broker.url, "192.168.1.20",
                                           prefix="beauchamp")
            identity = tls.Identity.load(self.folder, broker=rave_broker.url)
        self.assertRegex(identity.name, r"^beauchamp-[a-z2-7]{8}\.local\.rave\.wiki$")
        self.assertEqual(cert.names, (identity.name,))
        self.assertEqual(rave_broker.health_requests, 1)
