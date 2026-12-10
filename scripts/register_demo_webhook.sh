#!/usr/bin/env bash
#
# register_demo_webhook.sh — give the demo bank a webhook endpoint, so the bank's
# end of the journey is REAL rather than theoretical.
#
# WHY THIS IS A SCRIPT AND NOT PART OF THE SEEDER
# --------------------------------------------------
# The seeder writes directly to the database. This cannot, because a webhook
# endpoint's signing secret is stored ENCRYPTED with the platform's AES-256-GCM
# master key (client.webhook_endpoints.secret_ciphertext), and that key lives in
# the API's environment. A seeder that re-implemented AES-GCM in Python would be a
# SECOND implementation of the platform's cryptography — the exact thing that
# causes the two to drift and the ciphertext to become unreadable.
#
# So the endpoint is created through the API's own route, which encrypts it
# correctly because it is the thing that owns the key.
#
# WHY IT RUNS AFTER THE STACK IS UP
# ---------------------------------
# It needs a live API, and it needs a staff user to authenticate as. The seeder
# creates those users, so the order is: seed, then start the stack, then run this.
#
# WHY IT SUBSCRIBES TO case.* AND NOT session.*
# ----------------------------------------------
# The platform publishes session.submitted and workflow.verdict_final. The bank is
# told about case.submitted and case.decided. The worker's WebhookEventListener
# translates between the two vocabularies, and a tenant subscribes to the BANK's.
# Subscribing to the platform's names creates a perfectly valid endpoint that the
# worker will never match, and the bank is never told — with no error anywhere.
#
# THE URL
# -------
# https://webhook-receiver:8443/ekyc/events
#
#   - HTTPS, because the worker's HTTP client uses the JDK's trust store and would
#     reject a self-signed certificate on plain HTTP with a far more confusing error.
#   - The host is the compose SERVICE NAME, which is the DNS name inside the
#     compose network — and it is also the certificate's CN (see
#     dev/webhook-truststore/receiver-cert.pem).
#   - The port is the receiver's published port. The host-side port is NOT the one
#     to use: the worker reaches the receiver over the compose network.
#
# Usage:
#   ./register_demo_webhook.sh [api-base-url] [tenant-admin-email]
#
set -euo pipefail

API_BASE="${1:-http://localhost:8080}"
TENANT_ADMIN="${2:-admin@demobank.bd}"
PASSWORD="${EKYC_DEV_PASSWORD:-DemoPass!2026}"
RECEIVER_URL="${EKYC_DEV_WEBHOOK_URL:-https://webhook-receiver:8443/ekyc/events}"
EVENTS='["case.submitted","case.decided","case.corrected"]'

say() { printf '%s\n' "$*"; }

say "=== registering the demo webhook endpoint ==="
say "    API:      $API_BASE"
say "    tenant:   $TENANT_ADMIN"
say "    endpoint: $RECEIVER_URL"
say ""

# ---- 1. sign in ----
#
# The login body is the EMAIL AND THE PASSWORD. There is no clientId: the API
# resolves the tenant from the address, and refuses the sign-in if the address is
# live at more than one bank.
#
# The password is built with python3 rather than typed into the JSON by hand,
# because the '!' in it is a JSON escape — typing it by hand produces a 400
# request.malformed, which looks like a wrong password and is not one.
LOGIN_BODY=$(python3 -c 'import json,sys; print(json.dumps({"email": sys.argv[1], "password": sys.argv[2]}))' \
  "$TENANT_ADMIN" "$PASSWORD")

LOGIN_RESPONSE=$(curl -sS -X POST "$API_BASE/api/v1/auth/login" \
  -H 'Content-Type: application/json' -d "$LOGIN_BODY")

TOKEN=$(printf '%s' "$LOGIN_RESPONSE" | python3 -c '
import json, sys
try:
    body = json.load(sys.stdin)
except Exception:
    sys.exit(0)
data = body.get("data") or {}
print(data.get("accessToken") or body.get("accessToken") or "")
')

if [ -z "$TOKEN" ]; then
  say "ERROR: the sign-in failed. The response was:"
  printf '%s\n' "$LOGIN_RESPONSE"
  say ""
  say "  The staff password is the seeded one ('$PASSWORD'), and the address must be"
  say "  live at exactly ONE bank — the API refuses an address that exists at two."
  exit 1
fi

say "signed in."

# ---- 2. create the endpoint ----
#
# The signing secret is returned ONCE, in this response, and nowhere else. The
# database holds only its hash and its ciphertext. So this script prints it, and
# it is the only place it is available.
CREATE_BODY=$(python3 -c 'import json,sys; print(json.dumps({"url": sys.argv[1], "events": json.loads(sys.argv[2])}))' \
  "$RECEIVER_URL" "$EVENTS")

CREATE_RESPONSE=$(curl -sS -X POST "$API_BASE/dashboard/v1/client/webhooks" \
  -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' -d "$CREATE_BODY")

SECRET=$(printf '%s' "$CREATE_RESPONSE" | python3 -c '
import json, sys
try:
    body = json.load(sys.stdin)
except Exception:
    sys.exit(0)
data = body.get("data") or {}
print(data.get("signingSecret") or "")
')

ENDPOINT_ID=$(printf '%s' "$CREATE_RESPONSE" | python3 -c '
import json, sys
try:
    body = json.load(sys.stdin)
except Exception:
    sys.exit(0)
data = body.get("data") or {}
endpoint = data.get("endpoint") or {}
print(endpoint.get("id") or "")
')

if [ -z "$ENDPOINT_ID" ]; then
  say "ERROR: the endpoint was not created. The response was:"
  printf '%s\n' "$CREATE_RESPONSE"
  exit 1
fi

say "endpoint created: $ENDPOINT_ID"
say ""
say "  signing secret (shown ONCE — the database keeps only its hash and ciphertext):"
say "    $SECRET"
say ""
say "=== done ==="
say "The bank will now be told when a case is submitted or decided."
say "Run the journey to see it:  bash journey-live.sh"
say ""
say "NOTE: the worker's delivery runs on a +1 minute schedule, so the delivery row"
say "appears about a minute after the event is published."
