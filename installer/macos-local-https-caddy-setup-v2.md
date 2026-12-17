# Local HTTPS Architecture for RAVE on macOS (Django + Dynamic R Shiny + Caddy)

## Overview

To serve the local RAVE web application (`/Applications/RAVE.app` and `/Applications/rave/`) over HTTPS on macOS without browser warnings, while allowing any local user account on the Mac to host the app:

1. **Do not use an Apple Developer ID certificate** for TLS/HTTPS—it is strictly limited to Code Signing (`Extended Key Usage`), lacks `localhost` Subject Alternative Names (SANs), and bundling its private key inside an app exposes your signing identity.
2. **Generate a unique local Root CA and `localhost` leaf certificate** during `.pkg` installation using a `postinstall` script, store them system-wide in `/Library/Application Support/rave/certs` with `root:staff` permissions, and add the Root CA to the macOS System Keychain.
3. **Use Caddy as a single HTTPS reverse proxy** in front of both Django and dynamically spawned R Shiny jobs, managing `/job/{job_id}` path-to-port routing live via Caddy's Admin API.

---

## 1. Local SSL/TLS Setup via macOS `.pkg` `postinstall`

Because `.pkg` installers already prompt for administrator credentials, a `postinstall` script can generate a machine-specific Root CA, sign a `localhost` certificate, delete the CA private key, and trust the Root CA in the System Keychain without extra password prompts.

### Why `/Library/Application Support/rave/certs`?
* **System-Wide Access:** Unlike `~/Library/Application Support/` (per-user), `/Library/Application Support/` is shared across all user accounts on the Mac. Setting ownership to `root:staff` and mode `640` on `server.key` allows any logged-in user (all standard/admin macOS users belong to `staff`) to start Caddy with HTTPS.
* **Preserves Code Signatures:** Storing generated files outside `/Applications/RAVE.app` and `/Applications/rave/` keeps Apple Developer ID code signatures and notarization intact.
* **Survives App Updates:** Replacing or updating `/Applications/RAVE.app` or `/Applications/rave/` will not overwrite or delete the machine's trusted certificate pair.

### `postinstall` Script

```bash
#!/bin/bash

CERT_DIR="/Library/Application Support/rave/certs"
mkdir -p "$CERT_DIR"
chmod 755 "$CERT_DIR"

# 1. Generate a unique Local Root CA (valid for 10 years)
openssl req -x509 -new -nodes -newkey rsa:2048 \
  -keyout "$CERT_DIR/rootCA.key" \
  -sha256 -days 3650 \
  -out "$CERT_DIR/rootCA.pem" \
  -subj "/CN=RAVE Local Root CA"

# 2. Generate the server private key and Certificate Signing Request (CSR)
openssl req -new -nodes -newkey rsa:2048 \
  -keyout "$CERT_DIR/server.key" \
  -out "$CERT_DIR/server.csr" \
  -subj "/CN=localhost"

# 3. Create an OpenSSL extension config for Subject Alternative Names (SANs)
cat > "$CERT_DIR/v3.ext" << EOF
authorityKeyIdentifier=keyid,issuer
basicConstraints=CA:FALSE
keyUsage = digitalSignature, nonRepudiation, keyEncipherment, dataEncipherment
extendedKeyUsage = serverAuth
subjectAltName = @alt_names

[alt_names]
DNS.1 = localhost
IP.1 = 127.0.0.1
IP.2 = ::1
EOF

# 4. Sign the server certificate with the Local Root CA (max 825 days for Apple platforms)
openssl x509 -req -in "$CERT_DIR/server.csr" \
  -CA "$CERT_DIR/rootCA.pem" \
  -CAkey "$CERT_DIR/rootCA.key" \
  -CAcreateserial \
  -out "$CERT_DIR/server.crt" \
  -days 825 -sha256 \
  -extfile "$CERT_DIR/v3.ext"

# 5. Delete temporary files and the Root CA private key immediately
rm -f "$CERT_DIR/server.csr" "$CERT_DIR/v3.ext" "$CERT_DIR/rootCA.srl" "$CERT_DIR/rootCA.key"

# 6. Trust the Root CA system-wide in the macOS System Keychain
security add-trusted-cert -d -r trustRoot \
  -p ssl \
  -k /Library/Keychains/System.keychain \
  "$CERT_DIR/rootCA.pem"

# 7. Set permissions so any local user (member of 'staff') can host the server
chown -R root:staff "$CERT_DIR"
chmod 644 "$CERT_DIR/server.crt" "$CERT_DIR/rootCA.pem"
chmod 640 "$CERT_DIR/server.key"

exit 0
```

### Key SSL Security & Maintenance Notes
* **Delete `rootCA.key` immediately:** Prevents anything on the machine from using the trusted CA to sign certificates for external domains.
* **825-day validity cap:** macOS/iOS reject TLS leaf certificates valid for longer than 825 days. Check expiration on app launch and trigger renewal if close to expiring.
* **Firefox caveat:** Safari, Chrome, Edge, and Brave trust the macOS System Keychain automatically; Firefox requires `security.enterprise_roots.enabled = true`.
* **Uninstall cleanup:** Remove the CA on uninstall with:
  ```bash
  security remove-trusted-cert -d "/Library/Application Support/rave/certs/rootCA.pem"
  ```

---

## 2. Reverse Proxy Architecture with Caddy

Instead of configuring TLS separately in Python and R (`httpuv` does not terminate TLS natively), run **Caddy** as the single HTTPS entry point on `https://localhost:8443`:

* **Django** runs internally on plain HTTP (`127.0.0.1:8000`) via Uvicorn or Gunicorn.
* **R Shiny** job processes run internally on plain HTTP on dynamically allocated ports (`127.0.0.1:<port>`).
* **Caddy** terminates TLS using `/Library/Application Support/rave/certs/server.crt` and `server.key`, proxies WebSockets automatically, keeps both apps on the same origin (avoiding CORS issues), and updates dynamic `/job/{job_id}` routes live via its Admin API (`http://127.0.0.1:2019`) without dropping active sessions.

### Base Caddy JSON Configuration (`caddy.json`)

Start Caddy with `caddy run --config caddy.json`. Using JSON allows `@id` tags for programmatic route insertion and deletion.

```json
{
  "admin": {
    "listen": "127.0.0.1:2019"
  },
  "apps": {
    "tls": {
      "certificates": {
        "load_files": [
          {
            "certificate": "/Library/Application Support/rave/certs/server.crt",
            "key": "/Library/Application Support/rave/certs/server.key"
          }
        ]
      }
    },
    "http": {
      "servers": {
        "local_https": {
          "listen": ["127.0.0.1:8443"],
          "routes": [
            {
              "@id": "job_sessions",
              "match": [{"path": ["/job/*"]}],
              "handle": [
                {
                  "handler": "subroute",
                  "routes": []
                }
              ]
            },
            {
              "@id": "django_fallback",
              "handle": [
                {
                  "handler": "reverse_proxy",
                  "upstreams": [{"dial": "127.0.0.1:8000"}]
                }
              ]
            }
          ]
        }
      }
    }
  }
}
```

---

## 3. Dynamic `/job/{job_id}` Route Management from Django

When Django spawns or terminates an R Shiny process for a job, call Caddy's Admin API to map `/job/<job_id>/` to `127.0.0.1:<port>`.

```python
import requests

CADDY_ADMIN = "http://127.0.0.1:2019"

def register_job_route(job_id: str, port: int):
    """Add a dynamic /job/<job_id>/ -> 127.0.0.1:<port> route."""
    route = {
        "@id": f"job_{job_id}",
        "match": [{"path": [f"/job/{job_id}", f"/job/{job_id}/*"]}],
        "handle": [
            {
                "handler": "subroute",
                "routes": [
                    {
                        # Redirect /job/<id> to /job/<id>/ so Shiny relative assets load properly
                        "match": [{"path": [f"/job/{job_id}"]}],
                        "handle": [
                            {
                                "handler": "static_response",
                                "status_code": 308,
                                "headers": {"Location": [f"/job/{job_id}/"]}
                            }
                        ]
                    },
                    {
                        # Strip /job/<id> prefix and proxy HTTP + WebSockets to Shiny
                        "handle": [
                            {
                                "handler": "rewrite",
                                "strip_path_prefix": f"/job/{job_id}"
                            },
                            {
                                "handler": "reverse_proxy",
                                "upstreams": [{"dial": f"127.0.0.1:{port}"}]
                            }
                        ]
                    }
                ]
            }
        ]
    }

    resp = requests.post(
        f"{CADDY_ADMIN}/id/job_sessions/handle/0/routes",
        json=route,
        timeout=2
    )
    resp.raise_for_status()


def unregister_job_route(job_id: str):
    """Remove the route when the Shiny job terminates."""
    resp = requests.delete(
        f"{CADDY_ADMIN}/id/job_{job_id}",
        timeout=2
    )
    if resp.status_code not in (200, 404):
        resp.raise_for_status()
```

### Implementation Checklist for `RAVE.app`
* **Single-host launch check:** Since only one user hosts the app at a time on ports `8443` and `8000`, have `RAVE.app` check if port `8443` is already bound on launch. If another user on the Mac is currently hosting RAVE, show a clear notice or open the active `https://localhost:8443` URL rather than failing on a port collision.
* **Django URL separation:** Because Caddy intercepts all `/job/*` paths before falling back to Django, keep Django's own job management endpoints under a separate prefix (e.g., `/api/jobs/`).
* **Django settings:** Include `'localhost'` and `'127.0.0.1'` in `ALLOWED_HOSTS`, and `'https://localhost:8443'` in `CSRF_TRUSTED_ORIGINS`.
* **Trailing slash enforcement:** The `308` redirect ensures Shiny's relative paths (`./shared/shiny.js`, `./websocket/`) resolve properly under `/job/<job_id>/`.
* **Zero-downtime updates:** Adding or deleting routes under `/id/job_sessions/...` updates Caddy in memory without interrupting WebSocket connections on other active Shiny jobs.
* **Startup recovery:** If Caddy restarts independently of Django, re-register any currently active Shiny jobs from Django.
