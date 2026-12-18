import os
import re
import subprocess
import tempfile
import requests
from fastapi import FastAPI, HTTPException
from pydantic import BaseModel

app = FastAPI()

CF_TOKEN = os.environ["CLOUDFLARE_API_TOKEN"]
CF_ZONE_ID = os.environ["CLOUDFLARE_ZONE_ID"]
ADMIN_EMAIL = os.environ.get("ACME_EMAIL", "admin@dipterix.org")
BASE_DOMAIN = "local.dipterix.org"

INSTALL_ID_RE = re.compile(r"^[a-z0-9]{12,32}$")
PRIVATE_IP_RE = re.compile(
    r"^(10\.\d{1,3}\.\d{1,3}\.\d{1,3}|"
    r"172\.(1[6-9]|2\d|3[01])\.\d{1,3}\.\d{1,3}|"
    r"192\.168\.\d{1,3}\.\d{1,3})$"
)

class UpdateIPRequest(BaseModel):
    install_id: str
    lan_ip: str

class ProvisionRequest(BaseModel):
    install_id: str
    lan_ip: str
    csr_pem: str

def validate_inputs(install_id: str, lan_ip: str):
    if not INSTALL_ID_RE.match(install_id):
        raise HTTPException(status_code=400, detail="Invalid install_id format")
    if not PRIVATE_IP_RE.match(lan_ip):
        raise HTTPException(status_code=400, detail="Only private RFC1918 intranet IPs allowed")

def upsert_dns_a_record(fqdn: str, ip: str):
    headers = {
        "Authorization": f"Bearer {CF_TOKEN}",
        "Content-Type": "application/json",
    }
    api_host = "api." + "cloudflare.com"
    api_path = "/".join(["client", "v4", "zones", CF_ZONE_ID, "dns_records"])
    # base_url = f"https://cloudflare.com{CF_ZONE_ID}/dns_records"
    base_url = f"https://{api_host}/{api_path}"
    resp = requests.get(base_url, headers=headers, params={"name": fqdn, "type": "A"}, timeout=10)
    resp.raise_for_status()
    records = resp.json().get("result", [])

    payload = {
        "type": "A",
        "name": fqdn,
        "content": ip,
        "ttl": 60,
        "proxied": False,  # MUST be False (Grey Cloud) for intranet IPs
    }

    if records:
        record_id = records[0]["id"]
        if records[0]["content"] != ip or records[0]["proxied"] is not False:
            r = requests.put(f"{base_url}/{record_id}", headers=headers, json=payload, timeout=10)
            r.raise_for_status()
    else:
        r = requests.post(base_url, headers=headers, json=payload, timeout=10)
        r.raise_for_status()

@app.get("/health")
def health():
    return {"status": "ok"}

@app.post("/update-ip")
def update_ip(req: UpdateIPRequest):
    validate_inputs(req.install_id, req.lan_ip)
    fqdn = f"{req.install_id}.{BASE_DOMAIN}"
    upsert_dns_a_record(fqdn, req.lan_ip)
    return {"status": "ok", "fqdn": fqdn, "lan_ip": req.lan_ip}

@app.post("/provision")
def provision(req: ProvisionRequest):
    validate_inputs(req.install_id, req.lan_ip)
    fqdn = f"{req.install_id}.{BASE_DOMAIN}"
    upsert_dns_a_record(fqdn, req.lan_ip)

    with tempfile.TemporaryDirectory() as tmpdir:
        csr_path = os.path.join(tmpdir, "request.csr")
        with open(csr_path, "w") as f:
            f.write(req.csr_pem)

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
        result = subprocess.run(cmd, env=env, capture_output=True, text=True)
        if result.returncode != 0:
            raise HTTPException(status_code=500, detail=f"ACME error: {result.stderr}")

        cert_file = os.path.join(tmpdir, "certificates", f"{fqdn}.crt")
        with open(cert_file, "r") as f:
            cert_pem = f.read()

    return {"fqdn": fqdn, "cert_pem": cert_pem}
