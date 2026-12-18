"""Tests of the certificate broker (checks.py, broker.py), offline.

Run in a virtual environment with requirements.txt, pytest and httpx:
    python -m pytest -q test_broker.py
Cloudflare and lego are replaced: nothing leaves this computer.
"""
import os
import secrets
import subprocess

import pytest
from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec, ed25519, rsa
from cryptography.x509.oid import NameOID

os.environ.setdefault("CLOUDFLARE_API_TOKEN", "test-token")
os.environ.setdefault("CLOUDFLARE_ZONE_ID", "test-zone")

import broker  # noqa: E402
import checks  # noqa: E402
from checks import Refused  # noqa: E402

SECRET = "ab" * 32
INSTALL_ID = checks.install_id_of(SECRET)
FQDN = f"{INSTALL_ID}.local.dipterix.org"
LAN_IP = "192.168.1.20"


def make_csr(names=(FQDN,), common_name=FQDN, key=None, ip=None):
    key = key or ec.generate_private_key(ec.SECP256R1())
    subject = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, common_name)]
                        if common_name else [])
    builder = x509.CertificateSigningRequestBuilder().subject_name(subject)
    general = [x509.DNSName(name) for name in names]
    if ip:
        import ipaddress
        general.append(x509.IPAddress(ipaddress.ip_address(ip)))
    if general:
        builder = builder.add_extension(x509.SubjectAlternativeName(general), critical=False)
    algorithm = None if isinstance(key, ed25519.Ed25519PrivateKey) else hashes.SHA256()
    csr = builder.sign(key, algorithm)
    return csr.public_bytes(serialization.Encoding.PEM).decode("ascii")


# ---- checks.py ------------------------------------------------------------------------

def test_the_install_id_and_legacy_id_follow_the_secret():
    short = checks.short_id_of(SECRET)
    assert checks.SHORT_ID_RE.fullmatch(short)
    assert INSTALL_ID == f"lab-{short}"
    checks.check_install(INSTALL_ID, SECRET)
    checks.check_install(f"my-lab-1-{short}", SECRET)
    checks.check_install(f"a-{short}", SECRET)
    checks.check_install(f"{'a' * 54}-{short}", SECRET)
    legacy = checks.legacy_install_id_of(SECRET)
    assert legacy == __import__("hashlib").sha256(SECRET.encode()).hexdigest()[:32]
    assert checks.LEGACY_INSTALL_ID_RE.fullmatch(legacy)
    checks.check_install(legacy, SECRET)


@pytest.mark.parametrize("install_id, secret, status", [
    ("short", SECRET, 400),
    (INSTALL_ID.upper(), SECRET, 400),
    (f"my_lab-{checks.short_id_of(SECRET)}", SECRET, 400),
    (f"-lab-{checks.short_id_of(SECRET)}", SECRET, 400),
    (f"lab--{checks.short_id_of(SECRET)}", SECRET, 400),
    (f"xn--lab-{checks.short_id_of(SECRET)}", SECRET, 400),
    (f"{'a' * 55}-{checks.short_id_of(SECRET)}", SECRET, 400),
    ("lab-hia0sd78", SECRET, 400),  # 0 and 8 are not valid base32
    ("lab-short", SECRET, 400),
    (INSTALL_ID, "", 403),
    (INSTALL_ID, "x" * 64, 403),
    (INSTALL_ID, "caf\u00e9", 403),
    (INSTALL_ID, "cd" * 32, 403),
    (checks.install_id_of("cd" * 32), SECRET, 403),
    (checks.legacy_install_id_of("cd" * 32), SECRET, 403),
])
def test_a_secret_that_does_not_give_the_id_is_refused(install_id, secret, status):
    with pytest.raises(Refused) as caught:
        checks.check_install(install_id, secret)
    assert caught.value.status == status


@pytest.mark.parametrize("address", ["127.0.0.1", "10.1.2.3", "172.16.0.1",
                                     "172.31.255.254", "192.168.0.9"])
def test_default_allowed_addresses_pass(address):
    checks.check_lan_ip(address)


@pytest.mark.parametrize("address", ["8.8.8.8", "172.32.0.1", "127.0.0.2", "192.167.0.1",
                                     "192.168.999.1", "169.254.1.1", "fd00::1", "", "10.0.0.1/8"])
def test_other_addresses_are_refused(address):
    with pytest.raises(Refused) as caught:
        checks.check_lan_ip(address)
    assert caught.value.status == 400
    assert caught.value.detail == checks.NOT_ALLOWED


def test_load_allowed_networks_parses_ips_masks_and_comments(tmp_path):
    path = tmp_path / "allowed_ips.txt"
    path.write_text(
        "# single host and CIDR masks\n"
        "\n"
        "  203.0.113.10  # lab server\n"
        "198.51.100.7/24\n"
        "192.0.2.0/255.255.255.240\n",
        encoding="utf-8",
    )
    allowed = checks.load_allowed_networks(path)
    for address in ("203.0.113.10", "198.51.100.1", "198.51.100.254", "192.0.2.15"):
        checks.check_lan_ip(address, allowed=allowed)
    for address in ("203.0.113.11", "198.51.101.1", "192.0.2.16", "10.0.0.1"):
        with pytest.raises(Refused) as caught:
            checks.check_lan_ip(address, allowed=allowed)
        assert caught.value.status == 400


@pytest.mark.parametrize("bad_line", ["not-an-ip", "10.0.0.1/33", "2001:db8::/32", "10.x"])
def test_load_allowed_networks_rejects_invalid_entries(tmp_path, bad_line):
    path = tmp_path / "allowed_ips.txt"
    path.write_text(f"127.0.0.1\n{bad_line}\n", encoding="utf-8")
    with pytest.raises(ValueError, match=r":2:"):
        checks.load_allowed_networks(path)


def test_a_csr_for_the_installs_name_passes_with_ec_or_rsa_keys():
    checks.check_csr(make_csr(), FQDN)
    checks.check_csr(make_csr(common_name=None), FQDN)
    checks.check_csr(make_csr(key=ec.generate_private_key(ec.SECP384R1())), FQDN)
    checks.check_csr(make_csr(key=rsa.generate_private_key(65537, 2048)), FQDN)


@pytest.mark.parametrize("kwargs", [
    {"names": ("cert.dipterix.org",), "common_name": "cert.dipterix.org"},
    {"names": ("*.dipterix.org",), "common_name": "*.dipterix.org"},
    {"names": (f"*.{FQDN}",), "common_name": None},
    {"names": (FQDN, "www.dipterix.org")},
    {"names": (FQDN,), "common_name": "www.dipterix.org"},
    {"names": (FQDN.upper(),), "common_name": None},
    {"names": (), "common_name": FQDN},
    {"names": (FQDN,), "ip": "192.168.1.20"},
])
def test_a_csr_that_names_anything_else_is_refused(kwargs):
    with pytest.raises(Refused) as caught:
        checks.check_csr(make_csr(**kwargs), FQDN)
    assert caught.value.status == 400
    assert FQDN in caught.value.detail


@pytest.mark.parametrize("key", [
    rsa.generate_private_key(65537, 1024),
    ec.generate_private_key(ec.SECP521R1()),
    ed25519.Ed25519PrivateKey.generate(),
])
def test_a_key_lets_encrypt_does_not_take_is_refused(key):
    with pytest.raises(Refused) as caught:
        checks.check_csr(make_csr(key=key), FQDN)
    assert caught.value.status == 400


@pytest.mark.parametrize("pem", ["", "not a csr", "-----BEGIN CERTIFICATE REQUEST-----\nxx\n"
                                                  "-----END CERTIFICATE REQUEST-----\n",
                                 "caf\u00e9"])
def test_text_that_is_not_a_csr_is_refused(pem):
    with pytest.raises(Refused) as caught:
        checks.check_csr(pem, FQDN)
    assert caught.value.status == 400


# ---- broker.py ------------------------------------------------------------------------

@pytest.fixture
def client(monkeypatch, tmp_path):
    from fastapi.testclient import TestClient

    calls = {"dns": [], "lego": []}

    def fake_dns(fqdn, ip, comment=None):
        calls["dns"].append((fqdn, ip, comment))

    def fake_run(cmd, env, capture_output, text):
        calls["lego"].append(cmd)
        root = cmd[cmd.index("--path") + 1]
        calls["account_files"] = sorted(
            os.path.relpath(os.path.join(folder, name), root)
            for folder, _, names in os.walk(os.path.join(root, "accounts")) for name in names)
        outcome = calls.get("lego_outcome", (0, ""))
        if outcome[0] == 0:
            os.makedirs(os.path.join(root, "certificates"))
            csr_file = cmd[cmd.index("--csr") + 1]
            csr = x509.load_pem_x509_csr(open(csr_file, "rb").read())
            cn = csr.subject.get_attributes_for_oid(NameOID.COMMON_NAME)[0].value
            with open(os.path.join(root, "certificates", f"{cn}.crt"), "w") as f:
                f.write("CERTIFICATE PEM\n")
        return subprocess.CompletedProcess(cmd, outcome[0], "", outcome[1])

    monkeypatch.setattr(broker, "upsert_dns_a_record", fake_dns)
    monkeypatch.setattr(broker.subprocess, "run", fake_run)
    test_client = TestClient(broker.app)
    test_client.calls = calls
    return test_client


def provision_body(**changes):
    body = {"install_id": INSTALL_ID, "install_secret": SECRET, "lan_ip": LAN_IP,
            "csr_pem": make_csr()}
    body.update(changes)
    return body


def test_health_reports_base_domain(client):
    response = client.get("/health")
    assert response.status_code == 200
    assert response.json() == {"status": "ok", "base_domain": checks.BASE_DOMAIN}


def test_provision_checks_then_writes_the_name_and_returns_the_certificate(client):
    response = client.post("/provision", json=provision_body())
    assert response.status_code == 200
    assert response.json() == {"fqdn": FQDN, "cert_pem": "CERTIFICATE PEM\n"}
    (fqdn, ip, comment), = client.calls["dns"]
    assert (fqdn, ip) == (FQDN, LAN_IP)
    assert comment.startswith("rave-launcher cert:20")
    cmd, = client.calls["lego"]
    assert cmd[:2] == ["lego", "run"]
    assert "--server" not in cmd


@pytest.mark.parametrize("changes, status", [
    ({"install_secret": "cd" * 32}, 403),
    ({"install_secret": ""}, 403),
    ({"lan_ip": "8.8.8.8"}, 400),
    ({"csr_pem": make_csr(names=("cert.dipterix.org",), common_name=None)}, 400),
])
def test_a_refused_provision_touches_neither_dns_nor_lego(client, changes, status):
    response = client.post("/provision", json=provision_body(**changes))
    assert response.status_code == status
    assert client.calls["dns"] == []
    assert client.calls["lego"] == []


def test_a_missing_secret_is_refused_by_the_model(client):
    body = provision_body()
    del body["install_secret"]
    assert client.post("/provision", json=body).status_code == 422
    assert client.calls["dns"] == []


def test_lets_encrypts_rate_limit_is_429_other_failures_500(client):
    client.calls["lego_outcome"] = (1, "urn:ietf:params:acme:error:rateLimited: too many")
    response = client.post("/provision", json=provision_body())
    assert response.status_code == 429
    assert "rateLimited" in response.json()["detail"]
    client.calls["lego_outcome"] = (1, "something else")
    assert client.post("/provision", json=provision_body()).status_code == 500


def test_the_account_key_and_the_staging_server_reach_lego(client, monkeypatch):
    monkeypatch.setattr(broker, "ACME_ACCOUNT_KEY", "-----BEGIN EC PRIVATE KEY-----\nk\n"
                                                    "-----END EC PRIVATE KEY-----\n")
    monkeypatch.setattr(broker, "ACME_SERVER",
                        "https://acme-staging-v02.api.letsencrypt.org/directory")
    assert client.post("/provision", json=provision_body()).status_code == 200
    cmd = client.calls["lego"][-1]
    assert cmd[cmd.index("--server") + 1] == "https://acme-staging-v02.api.letsencrypt.org/directory"
    email = broker.ADMIN_EMAIL
    assert client.calls["account_files"] == [
        os.path.join("accounts", "acme-staging-v02.api.letsencrypt.org", email, "keys",
                     f"{email}.key")]


def test_update_ip_needs_the_secret(client):
    body = {"install_id": INSTALL_ID, "install_secret": SECRET, "lan_ip": "10.0.0.7"}
    response = client.post("/update-ip", json=body)
    assert response.status_code == 200
    assert response.json() == {"status": "ok", "fqdn": FQDN, "lan_ip": "10.0.0.7"}
    assert client.calls["dns"] == [(FQDN, "10.0.0.7", None)]
    body["install_secret"] = secrets.token_hex(32)
    assert client.post("/update-ip", json=body).status_code == 403
    assert len(client.calls["dns"]) == 1


def test_provision_and_update_accept_whitelisted_public_ip(client, monkeypatch, tmp_path):
    path = tmp_path / "allowed_ips.txt"
    path.write_text("203.0.113.0/24\n", encoding="utf-8")
    monkeypatch.setattr(checks, "ALLOWED_NETWORKS", checks.load_allowed_networks(path))
    assert client.post("/provision", json=provision_body(lan_ip="203.0.113.42")).status_code == 200
    assert client.calls["dns"][-1][:2] == (FQDN, "203.0.113.42")
    body = {"install_id": INSTALL_ID, "install_secret": SECRET, "lan_ip": "203.0.113.99"}
    assert client.post("/update-ip", json=body).status_code == 200
    assert client.post("/provision", json=provision_body(lan_ip="198.51.100.1")).status_code == 400


def test_provision_accepts_legacy_32_hex_id_and_custom_prefix(client):
    for ident in (checks.legacy_install_id_of(SECRET), checks.install_id_of(SECRET, "neuro-2")):
        fqdn = checks.fqdn_of(ident)
        response = client.post(
            "/provision",
            json=provision_body(install_id=ident, csr_pem=make_csr(names=(fqdn,), common_name=fqdn)),
        )
        assert response.status_code == 200
        assert response.json()["fqdn"] == fqdn


def test_upsert_keeps_or_sets_the_comment(monkeypatch):
    sent = []

    class Answer:
        def __init__(self, data):
            self.data = data

        def raise_for_status(self):
            pass

        def json(self):
            return self.data

    existing = [{"id": "r1", "content": "192.168.1.20", "proxied": False,
                 "comment": "rave-launcher cert:2026-12-01"}]
    monkeypatch.setattr(broker.requests, "get",
                        lambda url, **kw: Answer({"result": existing}))
    monkeypatch.setattr(broker.requests, "put",
                        lambda url, **kw: sent.append(("put", kw["json"])) or Answer({}))
    monkeypatch.setattr(broker.requests, "post",
                        lambda url, **kw: sent.append(("post", kw["json"])) or Answer({}))
    # the same address and no new comment: nothing written
    broker.upsert_dns_a_record(FQDN, "192.168.1.20")
    assert sent == []
    # a new address keeps the comment
    broker.upsert_dns_a_record(FQDN, "192.168.1.21")
    assert sent[-1] == ("put", {"type": "A", "name": FQDN, "content": "192.168.1.21", "ttl": 60,
                                "proxied": False, "comment": "rave-launcher cert:2026-12-01"})
    # a new certificate sets it
    broker.upsert_dns_a_record(FQDN, "192.168.1.20", comment="rave-launcher cert:2026-12-17")
    assert sent[-1][1]["comment"] == "rave-launcher cert:2026-12-17"
    # a new record
    existing.clear()
    broker.upsert_dns_a_record(FQDN, "192.168.1.20")
    assert sent[-1] == ("post", {"type": "A", "name": FQDN, "content": "192.168.1.20",
                                 "ttl": 60, "proxied": False, "comment": "rave-launcher"})
