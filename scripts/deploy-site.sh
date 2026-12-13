#!/usr/bin/env bash
# Deploys ./site to Cloudflare as the Worker "ccd2004-site" on ccd2004.samsec-studio.com.
# Needs CLOUDFLARE_API_TOKEN (Workers Scripts: Edit, Workers Routes / custom domains on the zone).
set -euo pipefail
ACCOUNT_ID="${CF_ACCOUNT_ID:-745d7c4f1d69fd5afe3b259de147858b}"
ZONE_ID="${CF_ZONE_ID:-f6e5c4128c68c8d8cc4e78672c3218f1}"
SCRIPT="ccd2004-site"
HOSTNAME="ccd2004.samsec-studio.com"
API="https://api.cloudflare.com/client/v4"
AUTH="Authorization: Bearer ${CLOUDFLARE_API_TOKEN:?set CLOUDFLARE_API_TOKEN}"

cd "$(dirname "$0")/.."
python3 scripts/build_site_worker.py site dist/worker.js

echo "Uploading Worker $SCRIPT..."
curl -sS -X PUT "$API/accounts/$ACCOUNT_ID/workers/scripts/$SCRIPT" -H "$AUTH" \
  -F 'metadata={"main_module":"worker.js","compatibility_date":"2026-12-01"};type=application/json' \
  -F "worker.js=@dist/worker.js;type=application/javascript+module" \
  | python3 -c 'import json,sys; d=json.load(sys.stdin); print("upload ok" if d["success"] else d["errors"]); sys.exit(0 if d["success"] else 1)'

echo "Attaching custom domain $HOSTNAME..."
curl -sS -X PUT "$API/accounts/$ACCOUNT_ID/workers/domains" -H "$AUTH" -H "Content-Type: application/json" \
  --data "{\"environment\":\"production\",\"hostname\":\"$HOSTNAME\",\"service\":\"$SCRIPT\",\"zone_id\":\"$ZONE_ID\"}" \
  | python3 -c 'import json,sys; d=json.load(sys.stdin); print("domain ok" if d["success"] else d["errors"]); sys.exit(0 if d["success"] else 1)'

echo "Live at https://$HOSTNAME"
