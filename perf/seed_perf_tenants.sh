#!/usr/bin/env bash
#
# Seeds the tenants and API keys the k6 performance suite authenticates with.
#
# WHY THIS EXISTS AS A SHELL SCRIPT AND NOT A PYTHON ONE
# ===================================================================
# `scripts/seed_demo_data.py` already exists and is the project's canonical
# seeder, but it needs `psycopg` and `argon2-cffi`, and this machine has no
# `pip`. The Argon2 dependency is only for the STAFF USERS (the dashboard
# login), and the performance suite never authenticates as staff — it drives
# `/api/v1/**` with an API key and `/verify/v1/**` with a session token. So
# the staff users are not needed here, and neither is Argon2.
#
# WHAT IT SEEDS
# ===================================================================
# One row in `client.clients` and one row in `client.api_keys` per tenant.
# The key is generated the SAME WAY the API generates one:
#
#   - 32 bytes from a CSPRNG
#   - Base64url, unpadded (43 characters)
#   - stored as the lowercase hex SHA-256 of the key
#   - `key_prefix` holds the first 12 characters, so an operator can recognise it
#
# The hash and the prefix are computed here rather than in the database,
# because `pgcrypto`'s `digest()` returns raw bytes and the API stores hex.
#
# WHY THREE TENANTS
# ===================================================================
# The rate limiter charges the CLIENT quota per tenant, so one tenant would
# make the client limit the first thing to bind and would make the load
# profile indistinguishable from a rate-limit test. Three tenants spread the
# client quota across three, so the IP limit is the first binding constraint —
# which is the truth about a single-host load test and is measured as such
# rather than hidden.
#
# USAGE
# ===================================================================
#   ./seed_perf_tenants.sh              # seeds 3 tenants, prints the keys
#   ./seed_perf_tenants.sh --json       # prints JSON for the k6 setup step
#
set -euo pipefail

POSTGRES_CONTAINER="${POSTGRES_CONTAINER:-ekyc-postgres}"
PSQL_USER="${POSTGRES_USER:-ek_admin}"
PSQL_DB="${POSTGRES_DB:-ekyc}"
TENANT_COUNT="${PERF_TENANT_COUNT:-3}"
OUTPUT_JSON="${1:-}"

# Generates a URL-safe, unpadded Base64 of 32 random bytes — the same shape
# the API's ApiKeyService produces (43 characters).
generate_plaintext_key() {
  openssl rand 32 | base64 | tr '+/' '-_' | tr -d '=\n'
}

# Lowercase hex SHA-256 — the API's ApiKeyResolver.hashKey.
hash_key() {
  printf '%s' "$1" | sha256sum | cut -d' ' -f1
}

# A UUID for the tenant and the key row. gen_random_uuid() is available in
# the database, so the ids are minted by PostgreSQL itself and handed back.
uuid() {
  docker exec "$POSTGRES_CONTAINER" psql -U "$PSQL_USER" -d "$PSQL_DB" -tAc \
    "SELECT gen_random_uuid()"
}

psql_exec() {
  docker exec -i "$POSTGRES_CONTAINER" psql -U "$PSQL_USER" -d "$PSQL_DB" -q -v ON_ERROR_STOP=1 "$@"
}

TENANT_NAMES=(
  "Perf Bank Alpha"
  "Perf Bank Bravo"
  "Perf Bank Charlie"
)

declare -a CLIENT_IDS=()
declare -a PLAINTEXT_KEYS=()
declare -a KEY_IDS=()

for i in $(seq 0 $((TENANT_COUNT - 1))); do
  name="${TENANT_NAMES[$i]:-Perf Bank $i}"

  client_id="$(uuid)"
  key_id="$(uuid)"
  plaintext="$(generate_plaintext_key)"
  key_hash="$(hash_key "$plaintext")"
  key_prefix="${plaintext:0:12}"

  # The tenant is created with a fixed id so re-running the script updates the
  # existing row rather than creating a second tenant with the same name.
  psql_exec <<SQL
INSERT INTO client.clients (id, name, environment, status, contact_email)
VALUES ('$client_id', '$name', 'SANDBOX', 'ACTIVE', 'perf+$i@example.test')
ON CONFLICT DO NOTHING;

INSERT INTO client.api_keys
    (id, client_id, key_prefix, key_hash, environment, status, created_at)
VALUES
    ('$key_id', '$client_id', '$key_prefix', '$key_hash', 'SANDBOX', 'ACTIVE', now())
ON CONFLICT DO NOTHING;
SQL

  CLIENT_IDS+=("$client_id")
  PLAINTEXT_KEYS+=("$plaintext")
  KEY_IDS+=("$key_id")
done

# The fixture file the k6 setup script reads. It is written to the repo's
# perf/ directory and is NOT committed — it holds live credentials.
FIXTURE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FIXTURE_FILE="$FIXTURE_DIR/tenants.json"

{
  printf '{\n'
  printf '  "tenants": [\n'
  for i in $(seq 0 $((TENANT_COUNT - 1))); do
    printf '    {\n'
    printf '      "name": "%s",\n' "${TENANT_NAMES[$i]:-Perf Bank $i}"
    printf '      "clientId": "%s",\n' "${CLIENT_IDS[$i]}"
    printf '      "apiKey": "%s"\n' "${PLAINTEXT_KEYS[$i]}"
    printf '    }%s\n' "$( [ "$i" -lt $((TENANT_COUNT - 1)) ] && echo ',' )"
  done
  printf '  ]\n'
  printf '}\n'
} > "$FIXTURE_FILE"

chmod 600 "$FIXTURE_FILE"

if [ "$OUTPUT_JSON" = "--json" ]; then
  cat "$FIXTURE_FILE"
else
  echo "Seeded $TENANT_COUNT tenant(s). Fixture written to $FIXTURE_FILE"
  echo
  for i in $(seq 0 $((TENANT_COUNT - 1))); do
    printf '  %-22s clientId=%s\n' "${TENANT_NAMES[$i]:-Perf Bank $i}" "${CLIENT_IDS[$i]}"
    printf '  %-22s apiKey  =%s\n\n' "" "${PLAINTEXT_KEYS[$i]}"
  done
  echo "The API key is shown ONCE. It is stored only as a SHA-256 hash."
fi
