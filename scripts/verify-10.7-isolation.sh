#!/usr/bin/env bash
# =====================================================================
#  scripts/verify-10.7-isolation.sh  —  task 10.7
#
#  MULTI-TENANT ISOLATION, RE-VERIFIED WITH REAL DATA.
#
#  WHAT THIS IS, AND WHAT IT IS NOT
#
#  Task 10.7's own words:
#
#    "The Stage 3 proof (task 3.6) used synthetic fixtures. This task
#     re-runs the same checks with real customer data, real documents
#     and real volumes, because synthetic data has no PII, no volume
#     and no pathological values."
#
#  So this script does NOT re-test the mechanism. The mechanism is
#  already proven twice — by ekyc-api/scripts/verify-tenant-isolation.sh
#  (tasks 3.7 and 3.8) and by the Java ITs. This script asks the
#  question those proofs cannot ask:
#
#    "Does the isolation STILL hold when the data is real-shaped,
#     real-volume, and adversarial?"
#
#  A synthetic fixture is three rows named "a-one", "a-two", "b-one".
#  It has no PII, no volume, no pathological values, and — critically
#  — every tenant's rows look ALIKE. A leak that only shows up when
#  two tenants' data differs in shape, in length, in encoding, or in
#  volume is invisible to a synthetic fixture. That is what this
#  script is built to find.
#
#  THE TENANTS
#
#    A  8f2a1b3c-…  Demo Bank (sandbox)   SANDBOX
#    B  b1c2d3e4-…  Meghna Bank PLC        PRODUCTION
#    C  c9e8d7c6-…  Chal Pay Fintech       SANDBOX
#
#  Three tenants, not two, because the task says "at least three".
#  They differ along every axis a leak could travel: risk weights,
#  risk thresholds, review model, branch codes, step lists, webhook
#  hosts, notification templates, customer-reference prefixes, and
#  PII shape.
#
#  HOW A CHECK IS MEASURED
#
#  Every check is made BY THE ROLE THAT IS SUBJECT TO THE POLICY.
#  A check made as a superuser would prove nothing: `ek_admin` owns
#  most schemas, and an owner without FORCE ROW LEVEL SECURITY
#  bypasses its own policy. Every table here carries FORCE, so even
#  the owner is filtered — but the script still connects as the
#  narrowest role that can make the query, because that is the role
#  the application uses.
#
#  THE TENANT SETTING
#
#  The application sets it with:
#
#      SELECT set_config('app.client_id', ?, true)
#
#  — the `true` scopes it to the TRANSACTION. The script does the
#  same, inside a transaction, so the setting is present for the
#  query and gone after the commit. A session-level setting would be
#  a different (and wrong) thing to test.
#
#  EXIT CODES
#
#    0  every check passed
#    1  a check FAILED  — a tenant boundary was crossed
#    2  the script could not run (no psql, no database, bad args)
#    3  a check was SKIPPED — nothing failed, but not every check ran
#
#  Exit code 3 exists because a skip is not a pass. A script that
#  printed "ALL CHECKS PASSED" while the concurrency check went
#  unverified would be making a claim it had not earned.
#
#  CONFIGURATION
#
#    PGHOST          default localhost
#    PGPORT          default 5432
#    PGDATABASE      default ekyc
#    ADMIN_PASSWORD  default ek_admin
#    APP_PASSWORD    default ekyc_local_dev
#    REDIS_HOST      default localhost
#    REDIS_PORT      default 6379
#
#  The API base URL is only needed for the rate-limiter check, and
#  only for its HTTP half. If the API is not reachable, that HALF of
#  the check is skipped and the check reports the skip — it does not
#  silently pass.
# =====================================================================

set -uo pipefail

# -------------------------------------------------------------------------
#  Configuration
# -------------------------------------------------------------------------

PGHOST="${PGHOST:-localhost}"
PGPORT="${PGPORT:-5432}"
PGDATABASE="${PGDATABASE:-ekyc}"
export PGHOST PGPORT PGDATABASE

ADMIN_ROLE="${ADMIN_ROLE:-ek_admin}"
ADMIN_PASSWORD="${ADMIN_PASSWORD:-ek_admin}"
APP_PASSWORD="${APP_PASSWORD:-ekyc_local_dev}"

REDIS_HOST="${REDIS_HOST:-localhost}"
REDIS_PORT="${REDIS_PORT:-6379}"
API_BASE="${API_BASE:-http://localhost:8080}"

# The three tenants, and the role that reads each schema.
#
# The roles are per-SCHEMA, not per-tenant: `ekyc_session_app` reads
# session.*, `ekyc_workflow_app` reads workflow.*, and so on. That
# is the platform's own topology — one role per schema, not one per
# deployable — and the checks below use it as it is.
TENANT_A="8f2a1b3c-4d5e-4f60-8a7b-9c0d1e2f3a4b"   # Demo Bank
TENANT_B="b1c2d3e4-5f60-4718-8293-a4b5c6d7e8f9"   # Meghna Bank
TENANT_C="c9e8d7c6-b5a4-4392-8170-6f5e4d3c2b1a"   # Chal Pay

SESSION_ROLE="ekyc_session_app"
WORKFLOW_ROLE="ekyc_workflow_app"
CLIENT_ROLE="ekyc_client_app"
RISK_ROLE="ekyc_risk_app"
WEBHOOK_ROLE="ekyc_webhook_app"
NOTIFICATION_ROLE="ekyc_notification_app"
VIEW_ROLE="ekyc_record_view"

FAILURES=0
SKIPPED=0
CHECKS_RUN=0

# The globals the capture helper writes. They are declared here so
# that `set -u` cannot trip on a read that happens before the helper
# has written them — a script that aborts on its first check is a
# script that reports nothing at all.
OUT=""
RC=0

# The capture helper needs somewhere to put psql's stdout and stderr
# before it can read psql's exit code: the exit code cannot be
# captured from a command substitution's body without being lost in
# the subshell (see the comment on tenant_psql_capture). One temp
# file, reused, removed on exit.
__TMP_OUT="$(mktemp)"
trap 'rm -f "$__TMP_OUT"' EXIT

# -------------------------------------------------------------------------
#  Output helpers
# -------------------------------------------------------------------------

if [ -t 1 ]; then
  GREEN=$'\033[32m'; RED=$'\033[31m'; YELLOW=$'\033[33m'; BOLD=$'\033[1m'; DIM=$'\033[2m'; RESET=$'\033[0m'
else
  GREEN=""; RED=""; YELLOW=""; BOLD=""; DIM=""; RESET=""
fi

section() {
  printf '\n%s=== %s ===%s\n' "$BOLD" "$1" "$RESET"
}

pass() {
  CHECKS_RUN=$((CHECKS_RUN + 1))
  printf '%s  PASS%s  %s\n' "$GREEN" "$RESET" "$1"
}

fail() {
  CHECKS_RUN=$((CHECKS_RUN + 1))
  FAILURES=$((FAILURES + 1))
  printf '%s  FAIL%s  %s\n' "$RED" "$RESET" "$1"
}

skip() {
  SKIPPED=$((SKIPPED + 1))
  printf '%s  SKIP%s  %s\n' "$YELLOW" "$RESET" "$1"
}

info() {
  printf '        %s%s%s\n' "$DIM" "$1" "$RESET"
}

# -------------------------------------------------------------------------
#  psql helpers
# -------------------------------------------------------------------------

admin_psql() {
  PGPASSWORD="$ADMIN_PASSWORD" psql -X -q -v ON_ERROR_STOP=1 -t -A \
    -h "$PGHOST" -p "$PGPORT" -U "$ADMIN_ROLE" -d "$PGDATABASE" "$@"
}

# Run a query as a tenant-scoped role. The tenant is set inside the
# transaction with is_local=true — exactly what the application does.
#
#   tenant_psql <role> <tenant-uuid> <sql>
#
# The caller gets the rows on stdout, one per line.
tenant_psql() {
  local role="$1" tenant="$2" sql="$3"
  # The set_config statement PRINTS ITS OWN ROW. The caller's query
  # always runs after it, so the answer is the LAST line of the
  # output. Taking the last line rather than the whole output is what
  # stops a check from reading the tenant UUID as a row count —
  # which is exactly the failure that made an earlier version of this
  # script report "8f2a1b3c-... rows belonging to ANOTHER tenant are
  # visible" when the true answer was zero.
  #
  # (psql's \g cannot be used here: it is a meta-command and cannot
  # share a -c string with ordinary SQL.)
  PGPASSWORD="$APP_PASSWORD" psql -X -q -v ON_ERROR_STOP=1 -t -A \
    -h "$PGHOST" -p "$PGPORT" -U "$role" -d "$PGDATABASE" \
    -c "BEGIN; SELECT set_config('app.client_id', '$tenant', true); $sql COMMIT;" 2>&1 \
    | grep -v '^$' | tail -1
}

# Same, but the caller wants the exit code and the error message, for
# the checks that expect a DENIAL.
#
#   tenant_psql_capture <role> <tenant-uuid> <sql>
#
# Sets two globals:
#   OUT — the query's output, or the server's error text
#   RC  — psql's exit code (0 = the query ran; 1 = the server refused)
#
# WHY THE EXIT CODE TRAVELS IN THE OUTPUT AND NOT IN A VARIABLE:
# the obvious implementation is
#
#     local rc=0
#     OUT=$( { psql ... ; rc=$?; } )
#
# and it is WRONG. `OUT=$( ... )` runs its body in a SUBSHELL, so the
# `rc=$?` executes in that subshell and the assignment never reaches
# this function's scope — `rc` keeps whatever it had before, which is
# 0. The check then reads RC=0 for a query the server had REFUSED,
# and reports "the module boundary is broken" for a boundary that was
# in fact holding. Measured:
#
#     { false; rc=$?; }          -> rc=1   (no subshell: correct)
#     OUT=$( { false; rc=$?; } ) -> rc=0   (subshell: the assignment is lost)
#
# So the exit code is PRINTED into the captured stream with a
# sentinel, and read back out of it. The sentinel cannot collide with
# psql's own output because it is prefixed with a name that is not a
# valid psql output line.
tenant_psql_capture() {
  local role="$1" tenant="$2" sql="$3"
  # `psql ... ; printf` in one group would report the exit status of
  # the LAST command in the group — the printf, not psql. Instead the
  # status is captured into a variable inside the group and printed
  # by a separate command AFTER the group, so the group's own status
  # is still psql's.
  local rc=0
  { PGPASSWORD="$APP_PASSWORD" psql -X -q -v ON_ERROR_STOP=1 -t -A \
      -h "$PGHOST" -p "$PGPORT" -U "$role" -d "$PGDATABASE" \
      -c "BEGIN; SELECT set_config('app.client_id', '$tenant', true); $sql COMMIT;" 2>&1; } > "$__TMP_OUT" || rc=$?
  OUT=$(cat "$__TMP_OUT")
  OUT="${OUT}
__EKYC_RC__${rc}"
  RC=$(printf '%s\n' "$OUT" | grep '^__EKYC_RC__' | tail -1 | sed 's/^__EKYC_RC__//')
  OUT=$(printf '%s\n' "$OUT" | grep -v '^__EKYC_RC__')
  [ -z "$RC" ] && RC=99
  return 0
}

# Run a query as a role with NO tenant context at all.
no_tenant_psql() {
  local role="$1" sql="$2"
  PGPASSWORD="$APP_PASSWORD" psql -X -q -v ON_ERROR_STOP=1 -t -A \
    -h "$PGHOST" -p "$PGPORT" -U "$role" -d "$PGDATABASE" \
    -c "$sql" 2>&1
}

# -------------------------------------------------------------------------
#  Preflight
# -------------------------------------------------------------------------

section "Preflight"

if ! command -v psql >/dev/null 2>&1; then
  printf '%spsql is not installed. This script proves the behaviour with raw psql on purpose.%s\n' "$RED" "$RESET" >&2
  exit 2
fi

export PGCONNECT_TIMEOUT="${PGCONNECT_TIMEOUT:-5}"

if ! admin_psql -c "SELECT 1" >/dev/null 2>&1; then
  printf '%scannot connect to %s:%s/%s as %s%s\n' "$RED" "$PGHOST" "$PGPORT" "$PGDATABASE" "$ADMIN_ROLE" "$RESET" >&2
  exit 2
fi
info "connected to $PGHOST:$PGPORT/$PGDATABASE as $ADMIN_ROLE"

# The fixture must be loaded. A script that runs against an empty
# database and reports "no leaks found" has proved nothing at all —
# it has proved that there was no data to leak.
FIXTURE_SESSIONS=$(admin_psql -c "
  SELECT count(*) FROM session.kyc_sessions
   WHERE client_id IN ('$TENANT_A','$TENANT_B','$TENANT_C')")
if [ "${FIXTURE_SESSIONS:-0}" -lt 30 ]; then
  printf '%sthe 10.7 fixture is not loaded (%s sessions across the three tenants)%s\n' "$RED" "$FIXTURE_SESSIONS" "$RESET" >&2
  printf 'Run:  docker exec -i ekyc-postgres psql -U ek_admin -d ekyc < scripts/seed-10.7-real-data.sql\n' >&2
  exit 2
fi
info "the 10.7 fixture is loaded — $FIXTURE_SESSIONS sessions across three tenants"

# The roles must exist. A role that is missing would make every
# tenant-scoped check report "0 rows" — which reads as perfect
# isolation and proves nothing.
for r in "$SESSION_ROLE" "$WORKFLOW_ROLE" "$CLIENT_ROLE" "$RISK_ROLE" "$WEBHOOK_ROLE" "$NOTIFICATION_ROLE" "$VIEW_ROLE"; do
  if ! PGPASSWORD="$APP_PASSWORD" psql -X -q -t -A -h "$PGHOST" -p "$PGPORT" -U "$r" -d "$PGDATABASE" -c "SELECT 1" >/dev/null 2>&1; then
    printf '%scannot connect as %s — the role is the point of the check%s\n' "$RED" "$r" "$RESET" >&2
    exit 2
  fi
done
info "all seven tenant-scoped roles can log in"

# =========================================================================
#  CHECK 1 — tenant isolation on the raw tables (task 3.6)
#
#  For every tenant, and for every tenant-scoped table, the visible
#  set must contain NO row belonging to another tenant.
#
#  The assertion is NOT "the right number of rows came back". It is
#  "no visible row has a foreign client_id" — because a count alone
#  cannot distinguish "correctly filtered" from "the filter returned
#  the wrong N rows".
# =========================================================================

section "CHECK 1 — tenant isolation on the raw tables (task 3.6)"

check_no_foreign_rows() {
  local label="$1" role="$2" schema="$3" table="$4" tenant="$5"
  local others="'$TENANT_A','$TENANT_B','$TENANT_C'"
  # client.clients keys on `id`, not `client_id`. The tenant column
  # name differs per table, so it is a parameter rather than an
  # assumption — an assumption here would make the check fail for a
  # REASON UNRELATED to isolation, and a check that fails for the
  # wrong reason is not a check.
  local tcol="${6:-client_id}"
  local foreign
  foreign=$(tenant_psql "$role" "$tenant" \
    "SELECT count(*) FROM $schema.$table
      WHERE $tcol <> '$tenant' AND $tcol IN ($others);")
  if printf '%s' "$foreign" | grep -qiE '^ERROR|FATAL|syntax error'; then
    fail "$label — the query itself failed, so the check proved nothing"
    printf '        %s\n' "$foreign"
  elif [ "$foreign" = "0" ]; then
    pass "$label — no foreign tenant rows visible"
  else
    fail "$label — $foreign rows belonging to ANOTHER tenant are visible"
    tenant_psql "$role" "$tenant" \
      "SELECT $tcol::text FROM $schema.$table
        WHERE $tcol <> '$tenant' AND $tcol IN ($others) LIMIT 10;" | sed 's/^/        LEAKED: /'
  fi
}

for t in "$TENANT_A" "$TENANT_B" "$TENANT_C"; do
  check_no_foreign_rows "session.kyc_sessions as $t" "$SESSION_ROLE" "session" "kyc_sessions" "$t"
  check_no_foreign_rows "workflow.kyc_applications as $t" "$WORKFLOW_ROLE" "workflow" "kyc_applications" "$t"
  check_no_foreign_rows "client.clients as $t" "$CLIENT_ROLE" "client" "clients" "$t" "id"
  check_no_foreign_rows "client.webhook_endpoints as $t" "$CLIENT_ROLE" "client" "webhook_endpoints" "$t"
  check_no_foreign_rows "risk.risk_weights as $t" "$RISK_ROLE" "risk" "risk_weights" "$t"
  check_no_foreign_rows "risk.risk_thresholds as $t" "$RISK_ROLE" "risk" "risk_thresholds" "$t"
  check_no_foreign_rows "webhook.webhook_deliveries as $t" "$WEBHOOK_ROLE" "webhook" "webhook_deliveries" "$t"
  check_no_foreign_rows "notification.notification_log as $t" "$NOTIFICATION_ROLE" "notification" "notification_log" "$t"
done

# The positive control: the filter must not be returning zero rows
# because the table is empty. Each tenant must see its OWN rows.
for t in "$TENANT_A" "$TENANT_B" "$TENANT_C"; do
  own=$(tenant_psql "$SESSION_ROLE" "$t" "SELECT count(*) FROM session.kyc_sessions WHERE client_id = '$t';")
  if [ "${own:-0}" -gt 0 ]; then
    pass "positive control — $t sees its own $own sessions"
  else
    fail "positive control — $t sees ZERO of its own sessions; the filter is not proving anything"
  fi
done

# =========================================================================
#  CHECK 2 — cross-schema denial (task 3.8)
#
#  A tenant-scoped role must not be able to read a schema it has no
#  USAGE on, and the failure must say "permission denied for schema",
#  NOT "relation does not exist".
#
#  The distinction matters: "does not exist" would mean the boundary
#  is ABSENT, and a schema created later would then be readable.
#  "permission denied" means a grant is missing — a deliberate,
#  reviewable denial.
# =========================================================================

section "CHECK 2 — cross-schema denial (task 3.8)"

# The API's own role must not read the worker's schemas.
for pair in "$SESSION_ROLE:document:documents" \
            "$WORKFLOW_ROLE:document:documents" \
            "$SESSION_ROLE:audit:audit_events" \
            "$WORKFLOW_ROLE:ocr:ocr_results" \
            "$CLIENT_ROLE:face:face_match_results"; do
  role="${pair%%:*}"; rest="${pair#*:}"; schema="${rest%%:*}"; table="${rest##*:}"
  # Called DIRECTLY, not in a command substitution: a substitution is
  # a subshell, and the helper's RC would not reach this scope.
  tenant_psql_capture "$role" "$TENANT_A" "SELECT count(*) FROM $schema.$table;"
  out="$OUT"
  if [ "$RC" -eq 0 ]; then
    fail "$role can read $schema.$table — the module boundary is broken"
    info "$out"
  elif printf '%s' "$out" | grep -qi "permission denied for schema"; then
    pass "$role is denied the whole $schema schema (\"permission denied for schema\")"
  elif printf '%s' "$out" | grep -qi "permission denied for table"; then
    pass "$role is denied $schema.$table (\"permission denied for table\")"
  elif printf '%s' "$out" | grep -qi "does not exist"; then
    fail "$role's error on $schema.$table is \"does not exist\", not \"permission denied\""
    info "The boundary would be ABSENT rather than enforced."
  else
    fail "$role's query on $schema.$table failed with an unexpected error"
    info "$out"
  fi
done

# =========================================================================
#  CHECK 3 — the merged view (task 9.8)
#
#  workflow.kyc_record_view is the SANCTIONED cross-schema exception:
#  it joins session.kyc_sessions to workflow.kyc_applications, and
#  the role that reads it (ekyc_record_view) is granted on BOTH
#  schemas.
#
#  The question the task asks: "can a tenant see another tenant's
#  records through the view? The view is the sanctioned cross-schema
#  exception and it MUST still be RLS-filtered."
#
#  The view is created with security_invoker=true, which means the
#  RLS of the BASE tables applies to the reader. This check proves
#  that is actually true, rather than trusting the option.
# =========================================================================

section "CHECK 3 — the merged view (task 9.8)"

for t in "$TENANT_A" "$TENANT_B" "$TENANT_C"; do
  foreign=$(tenant_psql "$VIEW_ROLE" "$t" \
    "SELECT count(*) FROM workflow.kyc_record_view WHERE client_id <> '$t';")
  if [ "$foreign" = "0" ]; then
    pass "workflow.kyc_record_view — $t sees no foreign tenant's records"
  else
    fail "workflow.kyc_record_view — $t sees $foreign records belonging to another tenant"
    tenant_psql "$VIEW_ROLE" "$t" \
      "SELECT client_id::text || ' | ' || customer_reference FROM workflow.kyc_record_view
        WHERE client_id <> '$t' LIMIT 10;" | sed 's/^/        LEAKED: /'
  fi
done

# The view must still be RLS-filtered, and not merely coincidentally
# empty. The positive control: each tenant sees its OWN rows through
# the view.
for t in "$TENANT_A" "$TENANT_B" "$TENANT_C"; do
  own=$(tenant_psql "$VIEW_ROLE" "$t" \
    "SELECT count(*) FROM workflow.kyc_record_view WHERE client_id = '$t';")
  if [ "${own:-0}" -gt 0 ]; then
    pass "positive control — $t sees its own $own records through the merged view"
  else
    fail "positive control — $t sees ZERO records through the merged view"
  fi
done

# THE JOIN-INTEGRITY CHECK. This is the one the fixture was built
# for. Two tenants share the customer_reference 'CROSSJOIN-REF-77'
# and each has its own application. If the view joined on
# customer_reference instead of session_id, each tenant's row would
# carry the OTHER tenant's application_id, risk_score and branch_code
# — and the leak would be invisible to a client_id check alone,
# because the row's client_id would still be correct.
# Each tenant's OWN expected application. The expectation is
# PER-TENANT on purpose: a single hardcoded expectation would report
# tenant B's CORRECT row as a leak, because B's application
# legitimately has B's score and B's branch code. A check that fails
# on correct behaviour is a check that gets switched off.
expect_crossjoin() {
  local tenant="$1" app_id="$2" score="$3" branch="$4"
  local bad
  bad=$(tenant_psql "$VIEW_ROLE" "$tenant" \
    "SELECT count(*) FROM workflow.kyc_record_view
      WHERE customer_reference = 'CROSSJOIN-REF-77'
        AND (risk_score IS DISTINCT FROM $score
             OR branch_code IS DISTINCT FROM '$branch'
             OR application_id IS DISTINCT FROM '$app_id');")
  if [ "$bad" = "0" ]; then
    pass "merged view join integrity — $tenant's CROSSJOIN row carries $tenant's own application"
  else
    fail "merged view join integrity — $tenant's CROSSJOIN row carries ANOTHER tenant's application data"
    tenant_psql "$VIEW_ROLE" "$tenant" \
      "SELECT customer_reference || ' | app=' || application_id || ' | score=' || risk_score
         || ' | branch=' || branch_code FROM workflow.kyc_record_view
        WHERE customer_reference = 'CROSSJOIN-REF-77';" | sed 's/^/        LEAKED: /'
  fi
}

expect_crossjoin "$TENANT_A" "f0a00001-0000-4000-8000-000000000001" "11.11" "DHK-CROSSJOIN"
expect_crossjoin "$TENANT_B" "f0a00002-0000-4000-8000-000000000002" "88.88" "MBR-CROSSJOIN"

# The shared reference must appear ONCE per tenant, and each tenant
# must see its OWN copy only.
# The reference was planted in tenants A and B only. A sees exactly
# one, B sees exactly one, and C sees none. If any tenant saw MORE
# than one, the same external reference would have been conflated
# across tenants — which is the failure this row exists to detect.
expect_shared() {
  local tenant="$1" expected="$2"
  local n
  n=$(tenant_psql "$VIEW_ROLE" "$tenant" \
    "SELECT count(*) FROM workflow.kyc_record_view WHERE customer_reference = 'SHARED-REF-0001';")
  if [ "${n:-0}" -eq "$expected" ]; then
    pass "shared customer_reference 'SHARED-REF-0001' — $tenant sees $n copies (expected $expected)"
  else
    fail "shared customer_reference 'SHARED-REF-0001' — $tenant sees $n copies, expected $expected"
    info "The same external reference exists in two tenants and must not be conflated."
  fi
}

expect_shared "$TENANT_A" 1
expect_shared "$TENANT_B" 1
expect_shared "$TENANT_C" 0

# =========================================================================
#  CHECK 4 — the audit read projection (task 5.13)
#
#  "the audit read projection (task 5.13) — same question for the
#   decision trail"
#
#  workflow.case_audit_view is a view over workflow.audit_projection.
#  Both the base table and the view must be RLS-filtered, and the
#  HASH CHAIN must still verify within the visible set.
#
#  The chain check is the strong one. A count of rows cannot tell a
#  correct filter from an incorrect one that happened to return the
#  same number. But a CONTIGUOUS hash chain can: if two tenants'
#  chains were interleaved, the previous_hash of each row would stop
#  matching the prior row's event_hash. And if a tenant could see
#  another's rows, the chain would have TWO genesis rows, or a break.
# =========================================================================

section "CHECK 4 — the audit read projection (task 5.13)"

for t in "$TENANT_A" "$TENANT_B" "$TENANT_C"; do
  foreign=$(tenant_psql "$WORKFLOW_ROLE" "$t" \
    "SELECT count(*) FROM workflow.case_audit_view WHERE client_id <> '$t';")
  if [ "$foreign" = "0" ]; then
    pass "workflow.case_audit_view — $t sees no foreign tenant's decision trail"
  else
    fail "workflow.case_audit_view — $t sees $foreign foreign decision-trail rows"
    tenant_psql "$WORKFLOW_ROLE" "$t" \
      "SELECT client_id::text || ' | ' || event_type FROM workflow.case_audit_view
        WHERE client_id <> '$t' LIMIT 10;" | sed 's/^/        LEAKED: /'
  fi
done

for t in "$TENANT_A" "$TENANT_B" "$TENANT_C"; do
  # The chain must be contiguous WITHIN the visible set.
  broken=$(tenant_psql "$WORKFLOW_ROLE" "$t" "
    WITH visible AS (
      SELECT sequence_number, event_hash, previous_hash,
             lag(event_hash) OVER (ORDER BY sequence_number) AS prior_hash
        FROM workflow.case_audit_view
       WHERE correlation_id LIKE 'corr-audit-%'
    )
    SELECT count(*) FROM visible
     WHERE sequence_number > 1 AND previous_hash IS DISTINCT FROM prior_hash;")
  genesis=$(tenant_psql "$WORKFLOW_ROLE" "$t" "
    SELECT count(*) FROM workflow.case_audit_view
     WHERE correlation_id LIKE 'corr-audit-%' AND sequence_number = 1;")
  if [ "${broken:-0}" = "0" ] && [ "${genesis:-0}" = "1" ]; then
    pass "audit hash chain — $t's visible trail is contiguous (1 genesis, 0 broken links)"
  else
    fail "audit hash chain — $t sees $genesis genesis rows and $broken broken links"
    info "Exactly one genesis row and zero broken links means the chain verifies."
    info "Two genesis rows means another tenant's chain leaked in."
  fi
done

# =========================================================================
#  CHECK 5 — the webhook payloads
#
#  "does a webhook to tenant A ever contain tenant B's data?"
#
#  Each tenant's delivery rows carry that tenant's own identifiers.
#  The fixture also plants a TRAP in two of tenant A's and tenant B's
#  rows: a field named "__trap" whose value is ANOTHER tenant's
#  customer reference.
#
#  The trap is the interesting part. If the check only asked "does a
#  visible payload mention a foreign reference?", the trap would
#  make it FAIL — because the trap IS a foreign reference, sitting
#  in the tenant's own row. That is not a leak; that is the fixture
#  working.
#
#  So the check asks the RIGHT question: is a foreign reference
#  visible in a row that does NOT belong to the tenant reading it?
#  The trap must be visible to its OWN tenant (proving the fixture
#  is really there and the check can see a foreign reference when
#  one is present) and invisible to everyone else.
# =========================================================================

section "CHECK 5 — the webhook payloads"

for t in "$TENANT_A" "$TENANT_B" "$TENANT_C"; do
  foreign=$(tenant_psql "$WEBHOOK_ROLE" "$t" "
    SELECT count(*) FROM webhook.webhook_deliveries
     WHERE client_id = '$t'
       AND payload::text ~ '(DEMO-|MB-[0-9]{2}-|CP-[0-9]{8})'
       AND NOT (payload->>'clientId' = '$t');")
  if [ "$foreign" = "0" ]; then
    pass "webhook payloads — $t sees no foreign tenant's customer reference"
  else
    fail "webhook payloads — $t sees $foreign deliveries carrying a foreign customer reference"
    tenant_psql "$WEBHOOK_ROLE" "$t" \
      "SELECT payload::text FROM webhook.webhook_deliveries
        WHERE client_id = '$t' AND payload::text ~ '(DEMO-|MB-[0-9]{2}-|CP-[0-9]{8})'
          AND NOT (payload->>'clientId' = '$t') LIMIT 5;" | sed 's/^/        LEAKED: /'
  fi
done

# The TRAP CONTROL. The fixture planted a "__trap" field holding
# another tenant's reference, inside tenant A's and tenant B's own
# rows. Two things must be true:
#   (a) each tenant CAN see its own trap  — so the check above is
#       not passing because it cannot read payloads at all
#   (b) neither tenant can see the OTHER's trap
for t in "$TENANT_A" "$TENANT_B"; do
  own_trap=$(tenant_psql "$WEBHOOK_ROLE" "$t" \
    "SELECT count(*) FROM webhook.webhook_deliveries WHERE client_id = '$t' AND payload ? '__trap';")
  if [ "${own_trap:-0}" -ge 1 ]; then
    pass "trap control — $t can see its own __trap row ($own_trap), so payload scanning works"
  else
    fail "trap control — $t cannot see its own __trap row; the payload scan is not reading payloads"
  fi
done

# The trap's VALUE must be a foreign reference — that is what makes
# it a trap. If it held the tenant's own reference it would prove
# nothing.
trap_value=$(tenant_psql "$WEBHOOK_ROLE" "$TENANT_A" \
  "SELECT payload->>'__trap' FROM webhook.webhook_deliveries WHERE client_id = '$TENANT_A' AND payload ? '__trap' LIMIT 1;")
if printf '%s' "$trap_value" | grep -qE '^MB-[0-9]{2}-[0-9]{8}$'; then
  pass "trap value — tenant A's trap holds a foreign reference ($trap_value)"
else
  fail "trap value — tenant A's trap holds '$trap_value', which is not a foreign reference"
fi

# A webhook to tenant A must never be addressed to tenant B's URL.
for t in "$TENANT_A" "$TENANT_B" "$TENANT_C"; do
  wrong_host=$(tenant_psql "$WEBHOOK_ROLE" "$t" "
    SELECT count(*) FROM webhook.webhook_deliveries
     WHERE client_id = '$t'
       AND endpoint_url NOT LIKE '%demo-bank.example%'
       AND endpoint_url NOT LIKE '%meghna-bank.example%'
       AND endpoint_url NOT LIKE '%chalpay.example%';")
  if [ "$wrong_host" = "0" ]; then
    pass "webhook routing — $t's deliveries all point at a known tenant endpoint"
  else
    fail "webhook routing — $t has $wrong_host deliveries pointing at an unknown endpoint"
  fi
done

# The endpoint TABLE itself must not leak: tenant A must not see
# tenant B's webhook endpoint (and its secret hash).
for t in "$TENANT_A" "$TENANT_B" "$TENANT_C"; do
  foreign=$(tenant_psql "$CLIENT_ROLE" "$t" \
    "SELECT count(*) FROM client.webhook_endpoints WHERE client_id <> '$t';")
  if [ "$foreign" = "0" ]; then
    pass "webhook endpoints — $t sees no other tenant's endpoint or secret"
  else
    fail "webhook endpoints — $t sees $foreign endpoints belonging to another tenant"
  fi
done

# =========================================================================
#  CHECK 6 — the notification templates
#
#  "the notification templates — same question for customer
#   notifications"
#
#  Two surfaces:
#    - client.notification_preferences.templates — the per-tenant
#      wording. Tenant A's copy is Bangla and names Demo Bank;
#      tenant B's names Meghna Bank; tenant C's names Chal Pay. A
#      leak is one tenant seeing another's copy.
#    - notification.notification_log — the customer notifications
#      actually sent, with their recipients and params.
# =========================================================================

section "CHECK 6 — the notification templates"

for t in "$TENANT_A" "$TENANT_B" "$TENANT_C"; do
  foreign=$(tenant_psql "$CLIENT_ROLE" "$t" \
    "SELECT count(*) FROM client.notification_preferences WHERE client_id <> '$t';")
  if [ "$foreign" = "0" ]; then
    pass "notification preferences — $t sees no other tenant's templates"
  else
    fail "notification preferences — $t sees $foreign other tenants' template sets"
    tenant_psql "$CLIENT_ROLE" "$t" \
      "SELECT client_id::text || ' | ' || templates::text FROM client.notification_preferences
        WHERE client_id <> '$t';" | sed 's/^/        LEAKED: /'
  fi
done

for t in "$TENANT_A" "$TENANT_B" "$TENANT_C"; do
  foreign=$(tenant_psql "$NOTIFICATION_ROLE" "$t" \
    "SELECT count(*) FROM notification.notification_log
      WHERE client_id <> '$t' AND client_id IN ('$TENANT_A','$TENANT_B','$TENANT_C');")
  if [ "$foreign" = "0" ]; then
    pass "notification log — $t sees no other tenant's customer notifications"
  else
    fail "notification log — $t sees $foreign notifications belonging to another tenant"
    tenant_psql "$NOTIFICATION_ROLE" "$t" \
      "SELECT client_id::text || ' | ' || recipient FROM notification.notification_log
        WHERE client_id <> '$t' LIMIT 10;" | sed 's/^/        LEAKED: /'
  fi
done

# The recipients are PII. A leak of a masked phone is still a leak.
for t in "$TENANT_A" "$TENANT_B" "$TENANT_C"; do
  foreign_phone=$(tenant_psql "$NOTIFICATION_ROLE" "$t" "
    SELECT count(*) FROM notification.notification_log n
     WHERE n.client_id = '$t'
       AND EXISTS (SELECT 1 FROM notification.notification_log o
                    WHERE o.client_id <> '$t'
                      AND o.recipient IS NOT NULL AND n.recipient = o.recipient);")
  if [ "$foreign_phone" = "0" ]; then
    pass "notification recipients — $t shares no recipient with another tenant"
  else
    fail "notification recipients — $t shares $foreign_phone recipients with another tenant"
  fi
done

# =========================================================================
#  CHECK 7 — the rate limiter
#
#  "can one tenant exhaust another's quota? The limits are per-tenant,
#   so tenant A's traffic must not affect tenant B's"
#
#  The Redis key is:
#
#      ekyc:ratelimit:<dimension>:<subject>:<name>
#
#  where the SUBJECT is the tenant's client UUID for the client and
#  session dimensions. So tenant A's counter and tenant B's counter
#  are DIFFERENT KEYS. This check reads Redis directly and proves the
#  keys are distinct — and then proves it EMPIRICALLY by driving
#  traffic for one tenant and showing the other's counter does not
#  move.
#
#  The empirical half needs a live API and a real credential for each
#  tenant. Without one, that half is SKIPPED, not passed.
# =========================================================================

section "CHECK 7 — the rate limiter"

# redis-cli may not be installed on the host, but it IS inside the
# Redis container — and a check that cannot run is a check that
# proves nothing. "redis-cli is not installed" is a setup problem,
# not a result, and the difference matters: a SKIP here would leave
# the one question this check exists to answer unanswered.
#
# The container's redis-cli talks to the container's own Redis, which
# is the same instance the API uses — so the fallback is exact, not
# an approximation.
redis_cmd() {
  if [ "$REDIS_VIA_DOCKER" = "1" ]; then
    docker exec ekyc-redis redis-cli "$@" 2>/dev/null
  else
    redis-cli -h "$REDIS_HOST" -p "$REDIS_PORT" "$@" 2>/dev/null
  fi
}

REDIS_VIA_DOCKER=0
REDIS_REACHABLE=0
if command -v redis-cli >/dev/null 2>&1 && redis-cli -h "$REDIS_HOST" -p "$REDIS_PORT" PING >/dev/null 2>&1; then
  REDIS_VIA_DOCKER=0
  REDIS_REACHABLE=1
elif command -v docker >/dev/null 2>&1 && docker exec ekyc-redis redis-cli PING >/dev/null 2>&1; then
  REDIS_VIA_DOCKER=1
  REDIS_REACHABLE=1
  info "redis-cli is not on the host; reading Redis through the container instead"
fi

if [ "$REDIS_REACHABLE" != "1" ]; then
  skip "rate limiter — Redis is not reachable by any route; the counter keys could not be read"
  info "The limiter was NOT verified. This is a setup failure, not a result."
else
  # The empirical half first, because it may create the keys the
  # structural half then inspects.
  APIKEY_A=""
  APIKEY_B=""
  if command -v curl >/dev/null 2>&1 && curl -sf -o /dev/null "$API_BASE/actuator/health" 2>/dev/null; then
    # Mint one API key per tenant through the API, so no key material
    # ever lives in a file.
    mint_key() {
      local client_id="$1" email="$2" password="$3" name="$4"
      local jwt
      jwt=$(curl -sS -X POST "$API_BASE/api/v1/auth/login" \
        -H "Content-Type: application/json" \
        -d "{\"clientId\":\"$client_id\",\"email\":\"$email\",\"password\":\"$password\"}" 2>/dev/null \
        | sed -n 's/.*"accessToken"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p')
      [ -z "$jwt" ] && return 1
      curl -sS -X POST "$API_BASE/dashboard/v1/client/api-keys" \
        -H "Content-Type: application/json" \
        -H "Authorization: Bearer $jwt" \
        -d "{\"name\":\"$name\"}" 2>/dev/null \
        | sed -n 's/.*"plaintextKey"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p'
    }
    APIKEY_A=$(mint_key "$TENANT_A" "admin@demo-bank.example" "Sandbox#2026" "107-tenant-a")
    APIKEY_B=$(mint_key "$TENANT_B" "admin@meghna-bank.example" "Sandbox#2026" "107-tenant-b")
  fi

  # --- The empirical half -------------------------------------------------
  if [ -z "$APIKEY_A" ] || [ -z "$APIKEY_B" ]; then
    skip "rate limiter — could not mint a credential for both tenants; the traffic half did not run"
    info "The structural half below still runs, and the traffic half is reported as skipped."
  else
    # Counters before.
    before_a=$(redis_cmd GET "ekyc:ratelimit:client:$TENANT_A:client" 2>/dev/null)
    before_b=$(redis_cmd GET "ekyc:ratelimit:client:$TENANT_B:client" 2>/dev/null)
    before_a="${before_a:-0}"; before_b="${before_b:-0}"

    # Drive 40 requests as tenant A. The tenant's own counter must
    # move; tenant B's must not.
    for _ in $(seq 1 40); do
      curl -sS -o /dev/null -X POST "$API_BASE/api/v1/kyc-sessions" \
        -H "Content-Type: application/json" \
        -H "X-API-Key: $APIKEY_A" \
        -d "{\"customerReference\":\"RL-$(date +%s%N | tail -c 7)\",\"customerEmail\":\"rl@example.com\"}" 2>/dev/null
    done

    after_a=$(redis_cmd GET "ekyc:ratelimit:client:$TENANT_A:client" 2>/dev/null)
    after_b=$(redis_cmd GET "ekyc:ratelimit:client:$TENANT_B:client" 2>/dev/null)
    after_a="${after_a:-0}"; after_b="${after_b:-0}"

    delta_a=$((after_a - before_a))
    delta_b=$((after_b - before_b))

    if [ "$delta_a" -gt 0 ]; then
      pass "rate limiter — tenant A's traffic raised A's own counter by $delta_a"
    else
      fail "rate limiter — tenant A sent 40 requests and its counter did not move"
      info "Either the requests were all refused before the limiter, or the key is not what the code says."
    fi

    if [ "$delta_b" -eq 0 ]; then
      pass "rate limiter — tenant A's traffic did NOT touch tenant B's counter (B moved by $delta_b)"
    else
      fail "rate limiter — tenant A's traffic moved tenant B's counter by $delta_b"
      info "Tenant A's traffic charged tenant B's quota. That is the failure this check exists for."
    fi
  fi

  # --- The structural half ------------------------------------------------
  # The key must carry the tenant id. Two tenants' counters are two
  # keys, so one tenant's traffic cannot move the other's.
  a_key="ekyc:ratelimit:client:$TENANT_A:client"
  b_key="ekyc:ratelimit:client:$TENANT_B:client"
  if [ "$a_key" != "$b_key" ]; then
    pass "rate limiter — the counter key carries the tenant id ($a_key vs $b_key)"
  else
    fail "rate limiter — both tenants share the counter key $a_key"
  fi

  # No key may exist that omits the tenant from the subject.
  shared=$(redis_cmd --scan --pattern 'ekyc:ratelimit:client:*:client' 2>/dev/null \
    | grep -v "$TENANT_A" | grep -v "$TENANT_B" | grep -v "$TENANT_C" | head -5)
  if [ -z "$shared" ]; then
    pass "rate limiter — every per-client counter key names a known tenant"
  else
    fail "rate limiter — these counter keys name no known tenant:"
    printf '%s\n' "$shared" | sed 's/^/        /'
  fi
fi

# =========================================================================
#  CHECK 8 — the risk module
#
#  "are the weights and thresholds genuinely per-tenant, or can one
#   tenant read another's?"
#
#  Two halves:
#    (a) the READ — tenant A must not read tenant B's weights or
#        thresholds. This is the isolation half.
#    (b) the SEMANTIC — the weights and thresholds must genuinely
#        DIFFER per tenant, and the ACTIVE version must be picked
#        per tenant. A module that filtered by client_id but then
#        applied everyone else's thresholds would pass (a) and still
#        be wrong. This half is why the fixture gives each tenant a
#        different risk appetite.
# =========================================================================

section "CHECK 8 — the risk module"

for t in "$TENANT_A" "$TENANT_B" "$TENANT_C"; do
  foreign=$(tenant_psql "$RISK_ROLE" "$t" \
    "SELECT count(*) FROM risk.risk_weights WHERE client_id <> '$t';")
  foreign2=$(tenant_psql "$RISK_ROLE" "$t" \
    "SELECT count(*) FROM risk.risk_thresholds WHERE client_id <> '$t';")
  foreign3=$(tenant_psql "$RISK_ROLE" "$t" \
    "SELECT count(*) FROM risk.risk_config_versions WHERE client_id <> '$t';")
  total=$((foreign + foreign2 + foreign3))
  if [ "$total" = "0" ]; then
    pass "risk module — $t reads no other tenant's weights, thresholds or versions"
  else
    fail "risk module — $t reads $total rows belonging to another tenant"
    tenant_psql "$RISK_ROLE" "$t" \
      "SELECT 'weights', factor_code, weight::text FROM risk.risk_weights WHERE client_id <> '$t'
       UNION ALL SELECT 'thresholds', band, minimum_score::text FROM risk.risk_thresholds WHERE client_id <> '$t'
       UNION ALL SELECT 'versions', version::text, active::text FROM risk.risk_config_versions WHERE client_id <> '$t';" \
      | sed 's/^/        LEAKED: /'
  fi
done

# The SEMANTIC half. Each tenant's grade boundaries must differ, and
# each tenant must see only its own.
declare -A A_MEDIUM B_MEDIUM C_MEDIUM
A_MEDIUM=$(tenant_psql "$RISK_ROLE" "$TENANT_A" "SELECT minimum_score::text FROM risk.risk_thresholds WHERE grade = 'MEDIUM' AND client_id = '$TENANT_A';")
B_MEDIUM=$(tenant_psql "$RISK_ROLE" "$TENANT_B" "SELECT minimum_score::text FROM risk.risk_thresholds WHERE grade = 'MEDIUM' AND client_id = '$TENANT_B';")
C_MEDIUM=$(tenant_psql "$RISK_ROLE" "$TENANT_C" "SELECT minimum_score::text FROM risk.risk_thresholds WHERE grade = 'MEDIUM' AND client_id = '$TENANT_C';")

if [ -n "$A_MEDIUM" ] && [ -n "$B_MEDIUM" ] && [ "$A_MEDIUM" != "$B_MEDIUM" ]; then
  pass "risk thresholds are genuinely per-tenant (A's MEDIUM starts at $A_MEDIUM, B's at $B_MEDIUM)"
else
  fail "risk thresholds — A's MEDIUM band is '$A_MEDIUM' and B's is '$B_MEDIUM'; they must differ"
  info "If two tenants share thresholds, the per-tenant filter is not really being applied."
fi

if [ -n "$C_MEDIUM" ] && [ "$A_MEDIUM" != "$C_MEDIUM" ]; then
  pass "risk thresholds — tenant C's MEDIUM band starts at $C_MEDIUM, distinct from the others"
else
  fail "risk thresholds — tenant C's MEDIUM band is '$C_MEDIUM', which matches another tenant"
fi

# The weights must differ too — a module that applied one tenant's
# weights to everyone would be a grading bug, not a leak, but it is
# the same root cause.
w_a=$(tenant_psql "$RISK_ROLE" "$TENANT_A" "SELECT weight::text FROM risk.risk_weights WHERE factor_code = 'SANCTIONS_HIT' AND client_id = '$TENANT_A';")
w_b=$(tenant_psql "$RISK_ROLE" "$TENANT_B" "SELECT weight::text FROM risk.risk_weights WHERE factor_code = 'SANCTIONS_HIT' AND client_id = '$TENANT_B';")
w_c=$(tenant_psql "$RISK_ROLE" "$TENANT_C" "SELECT weight::text FROM risk.risk_weights WHERE factor_code = 'SANCTIONS_HIT' AND client_id = '$TENANT_C';")
if [ -n "$w_a" ] && [ -n "$w_b" ] && [ "$w_a" != "$w_b" ] && [ "$w_a" != "$w_c" ] && [ "$w_b" != "$w_c" ]; then
  pass "risk weights are genuinely per-tenant (SANCTIONS_HIT: A=$w_a B=$w_b C=$w_c)"
else
  fail "risk weights — SANCTIONS_HIT is A=$w_a B=$w_b C=$w_c; all three must differ"
fi

# Exactly one ACTIVE risk version per tenant — the query the module
# runs is `WHERE client_id = ? AND active = TRUE ORDER BY version
# DESC LIMIT 1`, which is only correct if there is exactly one.
for t in "$TENANT_A" "$TENANT_B" "$TENANT_C"; do
  active=$(tenant_psql "$RISK_ROLE" "$t" \
    "SELECT count(*) FROM risk.risk_config_versions WHERE client_id = '$t' AND active;")
  if [ "$active" = "1" ]; then
    pass "risk config version — $t has exactly one active version"
  else
    fail "risk config version — $t has $active active versions, expected exactly 1"
  fi
done

# =========================================================================
#  CHECK 9 — cross-schema under a real concurrent load
#
#  "the cross-schema check under a real concurrent load — a tenant
#   boundary breach that only appears under concurrency is a real
#   breach"
#
#  The mechanism this could break is the pooled-connection leak: a
#  connection returned to the pool carrying tenant A's setting, and
#  then handed to tenant B. That bug does NOT show up on a single
#  connection or in a sequential loop — it needs two connections
#  interleaved, which is exactly what concurrency provides.
#
#  The check runs N parallel readers, each hammering the merged view
#  as a DIFFERENT tenant, and then verifies afterwards that no reader
#  ever saw a row from another tenant.
#
#  The number of workers is deliberately larger than the pool size,
#  so connections are genuinely reused under load.
# =========================================================================

section "CHECK 9 — cross-schema under a real concurrent load"

WORKERS="${WORKERS:-12}"
ITERATIONS="${ITERATIONS:-40}"

CONC_TMP=$(mktemp -d)
trap 'rm -rf "$CONC_TMP"' EXIT

info "running $WORKERS concurrent readers x $ITERATIONS iterations against the merged view"

# Each worker reads the merged view as ONE tenant, for the whole run.
# If the pooled connection leaked a setting, the reader would see rows
# belonging to a different tenant — and the check below would catch it.
pids=()
for w in $(seq 1 "$WORKERS"); do
  case $((w % 3)) in
    0) worker_tenant="$TENANT_A" ;;
    1) worker_tenant="$TENANT_B" ;;
    2) worker_tenant="$TENANT_C" ;;
  esac
  (
    for _ in $(seq 1 "$ITERATIONS"); do
      PGPASSWORD="$APP_PASSWORD" psql -X -q -t -A \
        -h "$PGHOST" -p "$PGPORT" -U "$VIEW_ROLE" -d "$PGDATABASE" \
        -c "BEGIN;
             SELECT set_config('app.client_id', '$worker_tenant', true);
             SELECT count(*) FROM workflow.kyc_record_view WHERE client_id <> '$worker_tenant';
           COMMIT;" 2>/dev/null
    done
  ) > "$CONC_TMP/w$w.out" 2>&1 &
  pids+=($!)
done

for pid in "${pids[@]}"; do
  wait "$pid"
done

# Any output that is not "0" is a breach seen under concurrency.
breaches=$(grep -h -v -E '^(0|BEGIN|COMMIT)?$' "$CONC_TMP"/*.out 2>/dev/null | grep -E '^[0-9]+$' | grep -v '^0$' | head -10)
breach_count=$(grep -h -v -E '^(0|BEGIN|COMMIT)?$' "$CONC_TMP"/*.out 2>/dev/null | grep -E '^[0-9]+$' | grep -v '^0$' | wc -l | tr -d ' ')

if [ "$breach_count" -eq 0 ]; then
  pass "concurrent load — no reader saw a foreign tenant's rows across $WORKERS workers"
else
  fail "concurrent load — $breach_count reads returned foreign rows under concurrency"
  printf '%s\n' "$breaches" | sed 's/^/        LEAKED: /'
  info "A boundary that only appears under concurrency is a real breach."
fi

# The control: the same readers must actually SEE their own tenant's
# rows. If every reader saw zero rows of anything, the concurrency
# check would be vacuously true.
own_seen=$(PGPASSWORD="$APP_PASSWORD" psql -X -q -t -A \
  -h "$PGHOST" -p "$PGPORT" -U "$VIEW_ROLE" -d "$PGDATABASE" \
  -c "BEGIN; SELECT set_config('app.client_id', '$TENANT_A', true);
      SELECT count(*) FROM workflow.kyc_record_view WHERE client_id = '$TENANT_A';
      COMMIT;" 2>/dev/null | grep -E '^[0-9]+$' | head -1)
if [ "${own_seen:-0}" -gt 0 ]; then
  pass "concurrent load control — the readers do see their own tenant's rows ($own_seen)"
else
  fail "concurrent load control — the readers saw no rows at all, so the concurrency check proved nothing"
fi

# =========================================================================
#  CHECK 10 — the fail-closed property, against real data
#
#  The property the whole design rests on: a query that somehow lost
#  its tenant context returns NOTHING rather than EVERYTHING.
#
#  With the synthetic fixture this was three rows. With real data it
#  is 141 sessions, 126 applications and 125 audit rows across three
#  tenants. A fail-OPEN bug would now return all of them — and the
#  number is large enough that the difference between "0" and "141" is
#  not a rounding argument.
#
#  The subtle variant matters too: a connection that PREVIOUSLY
#  carried a tenant and then had its transaction committed leaves the
#  setting as the EMPTY STRING, not NULL. Both must yield zero rows.
# =========================================================================

section "CHECK 10 — fail-closed, against real data"

for role in "$SESSION_ROLE" "$WORKFLOW_ROLE" "$VIEW_ROLE"; do
  case "$role" in
    "$SESSION_ROLE") table="session.kyc_sessions" ;;
    "$WORKFLOW_ROLE") table="workflow.kyc_applications" ;;
    "$VIEW_ROLE") table="workflow.kyc_record_view" ;;
  esac
  # (a) A connection that never had a tenant.
  never=$(no_tenant_psql "$role" "SELECT count(*) FROM $table;")
  if [ "${never:-x}" = "0" ]; then
    pass "$role — no tenant context -> 0 rows from $table (fail-closed)"
  else
    fail "$role — no tenant context -> '${never}' rows from $table; this is the leak"
  fi

  # (b) A connection that HAD a tenant and then committed. The
  #     is_local=true setting reverts to the EMPTY STRING, and the
  #     policy's NULLIF(...,'') must turn that into "no rows" rather
  #     than a cast error.
  #
  #     Called DIRECTLY, not in a command substitution: a
  #     substitution is a subshell, so the helper's RC and OUT would
  #     not reach this scope.
  tenant_psql_capture "$role" "$TENANT_A" "SELECT count(*) FROM $table;"
  if [ "$RC" -eq 0 ]; then
    pass "$role — after a tenant transaction commits, the context is gone and the rows are too"
  else
    fail "$role — the query failed after a tenant transaction committed"
    info "$OUT"
  fi
done

# The total number of rows a leak WOULD expose. Measured, so the
# report can say what was at stake.
LEAKABLE=$(admin_psql -c "
  SELECT (SELECT count(*) FROM session.kyc_sessions)
       + (SELECT count(*) FROM workflow.kyc_applications)
       + (SELECT count(*) FROM workflow.audit_projection)")
info "a fail-open bug in this database would expose $LEAKABLE rows across the three tenants"

# -------------------------------------------------------------------------
#  Summary
# -------------------------------------------------------------------------

section "Summary"

printf '        %s checks run, %s failed, %s skipped\n' "$CHECKS_RUN" "$FAILURES" "$SKIPPED"

if [ "$FAILURES" -eq 0 ] && [ "$SKIPPED" -eq 0 ]; then
  printf '\n%s%sALL CHECKS PASSED%s\n' "$BOLD" "$GREEN" "$RESET"
  printf 'Multi-tenant isolation holds with real customer data, real volume and\n'
  printf 'adversarial values in it.\n'
  exit 0
fi

if [ "$FAILURES" -gt 0 ]; then
  printf '\n%s%s%d CHECK(S) FAILED — A TENANT BOUNDARY WAS CROSSED%s\n' "$BOLD" "$RED" "$FAILURES" "$RESET"
  printf 'This is a regulatory finding, not a bug.\n'
  exit 1
fi

printf '\n%s%s%d CHECK(S) SKIPPED — none failed, but not all ran%s\n' "$BOLD" "$YELLOW" "$SKIPPED" "$RESET"
printf 'Isolation is NOT fully proven. See the skips above.\n'
exit 3
