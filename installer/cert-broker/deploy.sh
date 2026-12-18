brew install --cask google-cloud-sdk
# export PATH=/opt/homebrew/share/google-cloud-sdk/bin:"$PATH"

# Login and set active project to rave-cert-broker
gcloud auth login
gcloud projects create rave-cert-broker --name="RAVE Cert Broker"
gcloud projects list
gcloud config set project rave-cert-broker

# Open the Google Cloud Billing Console and 
# link a billing account to rave-cert-broker 
# (required to enable Cloud Run, though usage stays within the $0 free tier).

SUFFIX="googleapis.com"
gcloud services enable "run.${SUFFIX}" "cloudbuild.${SUFFIX}" "artifactregistry.${SUFFIX}"

# Solve ERROR: (gcloud.run.deploy) PERMISSION_DENIED: Build failed because the default service account is missing required IAM permissions.
# 1. Get your project ID and project number
PROJECT_ID=$(gcloud config get-value project)
PROJECT_NUMBER=$(gcloud projects describe "$PROJECT_ID" --format="value(projectNumber)")
SA_EMAIL=$(gcloud iam service-accounts list --format="value(EMAIL)")

echo "Granting roles to: $SA_EMAIL"

gcloud projects add-iam-policy-binding "$PROJECT_ID" \
  --member="serviceAccount:${SA_EMAIL}" \
  --role="roles/run.builder"

gcloud projects add-iam-policy-binding "$PROJECT_ID" \
  --member="serviceAccount:${SA_EMAIL}" \
  --role="roles/storage.objectAdmin"

# Run once, before the first deploy with --set-secrets below: the broker's one ACME
# (Let's Encrypt) account key, in Secret Manager. Without it lego makes a new account at
# each request, and Let's Encrypt allows 10 new accounts per IP address per 3 hours.
# gcloud services enable "secretmanager.${SUFFIX}"
# openssl ecparam -name prime256v1 -genkey -noout |
#   gcloud secrets create rave-acme-account-key --data-file=-
# gcloud secrets add-iam-policy-binding rave-acme-account-key \
#   --member="serviceAccount:${PROJECT_NUMBER}-compute@developer.gserviceaccount.com" \
#   --role="roles/secretmanager.secretAccessor"

# Deploy!
# Token lives in .env.deploy (git-ignored, not uploaded to Cloud Build). Paste a new token there, never into this file.
source ./.env.deploy
: "${CLOUDFLARE_API_TOKEN:?missing: set CLOUDFLARE_API_TOKEN in .env.deploy}"
CLOUDFLARE_ZONE_ID="24b671d96b1e17961c2ea6339795567e"
gcloud run deploy rave-cert-broker \
  --source . \
  --region us-east1 \
  --platform managed \
  --allow-unauthenticated \
  --min-instances 0 \
  --max-instances 3 \
  --memory 256Mi \
  --timeout 120s \
  --set-env-vars "CLOUDFLARE_API_TOKEN=$CLOUDFLARE_API_TOKEN,CLOUDFLARE_ZONE_ID=$CLOUDFLARE_ZONE_ID,ACME_EMAIL=contacts@dipterix.org" \
  --set-secrets "ACME_ACCOUNT_KEY=rave-acme-account-key:latest"
# To test against Let's Encrypt's staging server (certificates no browser trusts, and no
# use of the production limits), add to --set-env-vars:
#   ACME_SERVER=https://acme-staging-v02.api.letsencrypt.org/directory

# DONE 2026-12-17 (domain mapping for cert.dipterix.org). Do NOT run again: deleting the mapping throws away its
# Google-managed certificate and HTTPS is down for 10-15 min while a new one is issued. Only needed if the domain changes.
# # Delete previous for remapping, run once
# gcloud beta run domain-mappings delete \
#   --domain "cert.dipterix.org" \
#   --region us-east1 \
#   --quiet

# gcloud beta run domain-mappings create \
#   --service rave-cert-broker \
#   --domain cert.dipterix.org \
#   --region us-east1


# NAME  RECORD TYPE  CONTENTS
# cert  CNAME        ghs.googlehosted.com.

SERVICE_URL=$(gcloud run services describe rave-cert-broker \
  --region us-east1 \
  --format="value(status.url)")

echo "Default URL: $SERVICE_URL"
curl "${SERVICE_URL}/health"
# Expected output: {"status":"ok"}

DESC=$(gcloud beta run domain-mappings describe \
  --domain "cert.dipterix.org" \
  --region us-east1 \
  --format="value(status.conditions)")
echo "$DESC"
Rscript -e "jsonlite::fromJSON(paste(strsplit(gsub(\"'\", '\"', \"[$DESC]\"), \";\")[[1]], collapse = ','))"

dig CNAME cert.dipterix.org @1.1.1.1 +short
# Expected output: ghs.googlehosted.com.


# sudo dscacheutil -flushcache; sudo killall -HUP mDNSResponder
curl "https://cert.dipterix.org/health"

BUILD_ID=$(gcloud builds list --region=us-east1 --limit=1 --format="value(id)")
echo $BUILD_ID
gcloud builds log --region=us-east1 "$BUILD_ID" | tail -n 30

# test!

SUB="cert"
DOMAIN="dipterix.org"
BROKER_URL="https://${SUB}.${DOMAIN}"
# A launcher proves its name with a secret: its id is the first 32 hex of SHA-256 of it
TEST_SECRET=$(openssl rand -hex 32)
TEST_ID=$(printf '%s' "$TEST_SECRET" | shasum -a 256 | cut -c 1-32)
TEST_FQDN="${TEST_ID}.local.${DOMAIN}"

openssl genrsa -out /tmp/test.key 2048 2>/dev/null
CSR_PEM=$(openssl req -new -key /tmp/test.key \
  -subj "/CN=${TEST_FQDN}" \
  -addext "subjectAltName=DNS:${TEST_FQDN}")

JSON_BODY=$(TEST_ID="$TEST_ID" TEST_SECRET="$TEST_SECRET" CSR_PEM="$CSR_PEM" python3 -c '
import json, os
print(json.dumps({
    "install_id": os.environ["TEST_ID"],
    "install_secret": os.environ["TEST_SECRET"],
    "lan_ip": "192.168.1.99",
    "csr_pem": os.environ["CSR_PEM"]
}))
')

curl -i -X POST "${BROKER_URL}/provision" \
  -H "Content-Type: application/json" \
  -d "$JSON_BODY"
