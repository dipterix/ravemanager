#!/bin/bash
# Count the RAVE launchers that registered an HTTPS name with the broker.
#
# Lists the A records under local.dipterix.org (read only, Cloudflare API)
# and prints how many there are, and how many got a certificate in the last
# 90 days: the broker writes "rave-launcher cert:<date>" into a record's
# comment at each certificate, and a launcher renews well within 90 days,
# so those are the launchers still in use. Records the broker wrote before
# it set comments count as registered only.
#
# Run it here, by hand: bash count.sh. The token comes from .env.deploy
# (as for deploy.sh) and is never printed.
set -u
cd "$(dirname "$0")" || exit 1
# shellcheck disable=SC1091
source ./.env.deploy
: "${CLOUDFLARE_API_TOKEN:?missing: set CLOUDFLARE_API_TOKEN in .env.deploy}"
export CLOUDFLARE_API_TOKEN
export CLOUDFLARE_ZONE_ID="24b671d96b1e17961c2ea6339795567e"

python3 - <<'PYTHON'
import datetime
import json
import os
import re
import urllib.parse
import urllib.request

suffix = ".local.dipterix.org"
base = ("https://api.cloudflare.com/client/v4/zones/"
        + os.environ["CLOUDFLARE_ZONE_ID"] + "/dns_records")
headers = {"Authorization": "Bearer " + os.environ["CLOUDFLARE_API_TOKEN"]}
records = []
page = 1
while True:
    query = urllib.parse.urlencode({"type": "A", "per_page": 1000, "page": page})
    with urllib.request.urlopen(urllib.request.Request(base + "?" + query, headers=headers),
                                timeout=30) as answer:
        data = json.load(answer)
    records += [row for row in data.get("result", []) if row["name"].endswith(suffix)]
    info = data.get("result_info") or {}
    if page >= info.get("total_pages", 1):
        break
    page += 1

today = datetime.date.today()
recent = 0
for row in records:
    found = re.search(r"cert:(\d{4}-\d{2}-\d{2})", row.get("comment") or "")
    if found and (today - datetime.date.fromisoformat(found.group(1))).days <= 90:
        recent += 1
print(f"Registered names under {suffix[1:]}: {len(records)}")
print(f"With a certificate in the last 90 days: {recent}")
PYTHON
