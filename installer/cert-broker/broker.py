import datetime
import os
import subprocess
import tempfile
from urllib.parse import urlsplit

import requests
from fastapi import FastAPI, HTTPException
from pydantic import BaseModel

from checks import BASE_DOMAIN, Refused, check_csr, check_install, check_lan_ip, fqdn_of

app = FastAPI()

CF_TOKEN = os.environ["CLOUDFLARE_API_TOKEN"]
CF_ZONE_ID = os.environ["CLOUDFLARE_ZONE_ID"]
ADMIN_EMAIL = os.environ.get("ACME_EMAIL", "admin@dipterix.org")
# The broker's one ACME account (a PEM private key, from Secret Manager);
# empty: lego makes a new account at each request
ACME_ACCOUNT_KEY = os.environ.get("ACME_ACCOUNT_KEY", "")
# Empty: Let's Encrypt; set it to the staging directory to test
ACME_SERVER = os.environ.get("ACME_SERVER", "").strip()
LETS_ENCRYPT = "https://acme-v02.api.letsencrypt.org/directory"
# The comment of a DNS record the broker writes; count.sh counts them
COMMENT = "rave-launcher"


class UpdateIPRequest(BaseModel):
    install_id: str
    install_secret: str
    lan_ip: str


class ProvisionRequest(BaseModel):
    install_id: str
    install_secret: str
    lan_ip: str
    csr_pem: str


def validate_inputs(install_id: str, install_secret: str, lan_ip: str):
    try:
        check_install(install_id, install_secret)
        check_lan_ip(lan_ip)
    except Refused as refused:
        raise HTTPException(status_code=refused.status, detail=refused.detail) from None


def upsert_dns_a_record(fqdn: str, ip: str, comment: str = None):
    """The A record of `fqdn`, pointing at `ip`. `comment`: the record's new
    comment; None keeps the one it has (or COMMENT for a new record)."""
    headers = {
        "Authorization": f"Bearer {CF_TOKEN}",
        "Content-Type": "application/json",
    }
    api_host = "api." + "cloudflare.com"
    api_path = "/".join(["client", "v4", "zones", CF_ZONE_ID, "dns_records"])
    base_url = f"https://{api_host}/{api_path}"
    resp = requests.get(base_url, headers=headers, params={"name": fqdn, "type": "A"}, timeout=10)
    resp.raise_for_status()
    records = resp.json().get("result", [])

    if comment is None:
        comment = (records[0].get("comment") if records else None) or COMMENT
    payload = {
        "type": "A",
        "name": fqdn,
        "content": ip,
        "ttl": 60,
        "proxied": False,  # MUST be False (Grey Cloud) for intranet IPs
        "comment": comment,
    }

    if records:
        record = records[0]
        record_id = record["id"]
        if (record["content"] != ip or record["proxied"] is not False
                or record.get("comment") != comment):
            r = requests.put(f"{base_url}/{record_id}", headers=headers, json=payload, timeout=10)
            r.raise_for_status()
    else:
        r = requests.post(base_url, headers=headers, json=payload, timeout=10)
        r.raise_for_status()


def place_account_key(root: str) -> None:
    """Put the broker's ACME account key where lego looks for it
    (<root>/accounts/<server host>/<email>/keys/<email>.key), so lego signs
    in to that one account instead of making a new one at each request
    (Let's Encrypt allows 10 new accounts per IP address per 3 hours)."""
    if not ACME_ACCOUNT_KEY.strip():
        return
    host = urlsplit(ACME_SERVER or LETS_ENCRYPT).netloc.replace(":", "_")
    keys = os.path.join(root, "accounts", host, ADMIN_EMAIL, "keys")
    os.makedirs(keys, exist_ok=True)
    with open(os.path.join(keys, f"{ADMIN_EMAIL}.key"), "w") as f:
        f.write(ACME_ACCOUNT_KEY.strip() + "\n")


@app.get("/health")
def health():
    return {"status": "ok", "base_domain": BASE_DOMAIN}


@app.post("/update-ip")
def update_ip(req: UpdateIPRequest):
    validate_inputs(req.install_id, req.install_secret, req.lan_ip)
    fqdn = fqdn_of(req.install_id)
    upsert_dns_a_record(fqdn, req.lan_ip)
    return {"status": "ok", "fqdn": fqdn, "lan_ip": req.lan_ip}


@app.post("/provision")
def provision(req: ProvisionRequest):
    validate_inputs(req.install_id, req.install_secret, req.lan_ip)
    fqdn = fqdn_of(req.install_id)
    try:
        check_csr(req.csr_pem, fqdn)
    except Refused as refused:
        raise HTTPException(status_code=refused.status, detail=refused.detail) from None
    upsert_dns_a_record(fqdn, req.lan_ip,
                        comment=f"{COMMENT} cert:{datetime.date.today().isoformat()}")

    with tempfile.TemporaryDirectory() as tmpdir:
        csr_path = os.path.join(tmpdir, "request.csr")
        with open(csr_path, "w") as f:
            f.write(req.csr_pem)
        place_account_key(tmpdir)

        env = os.environ.copy()
        env["CLOUDFLARE_DNS_API_TOKEN"] = CF_TOKEN
        # lego v5 syntax: the old global flags are flags of the `run` command, so they
        # go AFTER it (v4 put them before). See the "CLI Guide" in lego's v4 to v5 migration docs.
        cmd = [
            "lego",
            "run",
            "--email", ADMIN_EMAIL,
            "--accept-tos",
            "--dns", "cloudflare",
            "--dns.resolvers", "1.1.1.1:53",
            "--csr", csr_path,
            "--path", tmpdir,
        ]
        if ACME_SERVER:
            cmd += ["--server", ACME_SERVER]
        result = subprocess.run(cmd, env=env, capture_output=True, text=True)
        if result.returncode != 0:
            # Let's Encrypt's rate limits (urn:ietf:params:acme:error:rateLimited)
            status = 429 if "rateLimited" in result.stderr else 500
            raise HTTPException(status_code=status, detail=f"ACME error: {result.stderr}")

        cert_file = os.path.join(tmpdir, "certificates", f"{fqdn}.crt")
        with open(cert_file, "r") as f:
            cert_pem = f.read()

    return {"fqdn": fqdn, "cert_pem": cert_pem}
