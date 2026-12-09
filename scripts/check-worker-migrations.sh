#!/bin/sh
# Checks that the WORKER's own migrations have been applied.
#
# WHY THIS SCRIPT EXISTS
#
# The worker owns nine schemas — document, ocr, face, screening, risk,
# notification, webhook, audit and branch — and its FlywayFactory builds one
# Flyway instance per schema. For a long time NOTHING called
# WorkerMigrationRunner.migrateAll(), so the worker started cleanly, connected
# to all nine schemas, and every scheduled job failed against a table that did
# not exist.
#
# The failure was invisible from the outside: the container was UP, the health
# endpoint said UP, and every Prometheus recording rule was EMPTY. MASTER.md
# calls this out exactly — "the API looks healthy, the worker looks healthy,
# the product silently loses events".
#
# Measured on 09 Dec 2026, on a stack brought up from scratch: all nine
# worker-owned schemas reported zero tables, and the two SECURITY DEFINER
# discovery functions the jobs call — audit.distinct_client_ids() and
# webhook.due_client_ids() — did not exist. The fix was an ApplicationRunner
# in the worker's FlywayFactory.
#
# WHY A SCRIPT AND NOT A TEST IN THE WORKER REPOSITORY
#
# Because the thing that fails is the STARTUP PATH — the ApplicationRunner
# firing against a live database. A unit test in the worker repository can
# assert that the bean exists and that migrateAll() applies migrations; it
# cannot assert that the container actually applied them on boot. Only
# something that looks at the running stack can.
#
# WHAT IT CHECKS
#
#   1. every worker-owned schema has at least one table
#   2. the two SECURITY DEFINER discovery functions exist — the scheduled jobs
#      call them, and a missing one is a job that fails on every tick
#   3. every worker-owned schema has a flyway_schema_history table, which is
#      what proves the migrations were applied THROUGH FLYWAY rather than by
#      hand
#
# It EXITS NON-ZERO when any check fails, so it can gate a CI job.
set -eu

# The admin role, not an application role: the app roles are deliberately
# restricted, and this script needs to READ the catalog.
PGUSER="${EKYC_DB_ADMIN_USER:-ek_admin}"
PGDATABASE="${EKYC_DB_ADMIN_DB:-ekyc}"
PSQL="docker exec -i ekyc-postgres psql -U ${PGUSER} -d ${PGDATABASE} -tAc"

# The schemas the WORKER owns. The `shared` schema is NOT here: the API owns
# its DDL (decision D8), and the worker only reads and writes rows in it.
WORKER_SCHEMAS="document ocr face screening risk notification webhook audit branch"

# The SECURITY DEFINER discovery functions. Each is owned by a NOLOGIN role
# with BYPASSRLS, because a job that lists tenants has to see every tenant
# under a default-deny RLS policy — see the "RLS tenant-discovery problem"
# note in the hand-off.
DISCOVERY_FUNCTIONS="audit.distinct_client_ids webhook.due_client_ids"

failures=0

echo "=== Tables per worker-owned schema ==="
for schema in ${WORKER_SCHEMAS}; do
  count=$(docker exec -i ekyc-postgres psql -U "${PGUSER}" -d "${PGDATABASE}" -tAc \
    "SELECT count(*) FROM information_schema.tables WHERE table_schema='${schema}' AND table_type='BASE TABLE';" \
    2>/dev/null || echo '?')

  if [ "${count}" = "0" ]; then
    printf "  %-14s %s  <-- EMPTY: the worker's migrations did not run\n" "${schema}" "${count}"
    failures=$((failures + 1))
  elif [ "${count}" = "?" ]; then
    printf "  %-14s ?   <-- could not be read\n" "${schema}"
    failures=$((failures + 1))
  else
    printf "  %-14s %s\n" "${schema}" "${count}"
  fi
done

echo
echo "=== The discovery functions the scheduled jobs call ==="
for function in ${DISCOVERY_FUNCTIONS}; do
  count=$(docker exec -i ekyc-postgres psql -U "${PGUSER}" -d "${PGDATABASE}" -tAc \
    "SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace WHERE n.nspname||'.'||p.proname = '${function}';" \
    2>/dev/null || echo '?')

  if [ "${count}" = "0" ]; then
    printf "  %-28s %s  <-- MISSING: every job that calls it fails on every tick\n" "${function}" "${count}"
    failures=$((failures + 1))
  else
    printf "  %-28s %s\n" "${function}" "${count}"
  fi
done

echo
echo "=== The Flyway history table — proof the migrations went through Flyway ==="
for schema in ${WORKER_SCHEMAS}; do
  count=$(docker exec -i ekyc-postgres psql -U "${PGUSER}" -d "${PGDATABASE}" -tAc \
    "SELECT count(*) FROM information_schema.tables WHERE table_schema='${schema}' AND table_name='flyway_schema_history';" \
    2>/dev/null || echo '?')

  if [ "${count}" = "0" ]; then
    printf "  %-14s MISSING  <-- no history: the schema was NOT migrated by Flyway\n" "${schema}"
    failures=$((failures + 1))
  else
    printf "  %-14s present\n" "${schema}"
  fi
done

echo
if [ "${failures}" -gt 0 ]; then
  echo "FAILED: ${failures} check(s) failed. The worker's migrations did not fully apply."
  exit 1
fi

echo "OK: every worker-owned schema is migrated, and the discovery functions exist."
