#!/usr/bin/env bash
#
# Reads the platform's own instruments while the load test runs.
#
# WHAT THIS READS, AND WHY EACH ONE IS THE RIGHT INSTRUMENT
# ===================================================================
#
# POSTGRES CONNECTION POOL
#   The API has SEVEN Hikari pools, not one: an admin pool
#   (`ekyc-api-pool`, max 10) and six per-schema pools (max 5 each).
#   The pool that saturates is the one the endpoint actually uses, and
#   the platform's own alert aggregates with `max by (pool)` — a single
#   series would have hidden the `record` pool saturating while the
#   admin pool looked healthy.
#
#   `hikaricp_connections_pending` is THE saturation metric: it is the
#   number of threads WAITING for a connection. It is what the
#   `PostgresConnectionPoolExhausted` alert fires on (`> 0` for 5m).
#   `hikaricp_connections_timeout_total` counts the connections that
#   were never handed out at all.
#
# KAFKA CONSUMER LAG
#   The API does not consume from Kafka — it writes to the OUTBOX and the
#   worker publishes. So the lag that matters under API load is:
#
#     - the OUTBOX BACKLOG (rows written but not yet published), and
#     - the CONSUMER LAG of the worker's group on each topic.
#
#   The outbox backlog is read straight from the database, because the
#   Prometheus recording rule for it is only populated when the worker
#   is running.
#
# REDIS
#   There is NO Redis exporter in this stack, so the Redis numbers come
#   from `redis-cli INFO` inside the container. The rate limiter writes
#   one counter per applicable limit per request, and the counters'
#   cardinality is the number of (dimension, subject, limit) triples in
#   play — which is the thing the limiter's memory cost actually is.
#
# THE DEGRADED-MODE COUNTER
#   `ekyc_rate_limit_degraded_total` is the signal that the limiter
#   fell back to its bounded in-memory ceiling. It is registered
#   EAGERLY at construction so that the series EXISTS from startup with
#   a zero value — otherwise an alerting rule against it would evaluate
#   to "no data" rather than to "zero", and would not page.
#
set -euo pipefail

OUT_DIR="${1:?usage: collect_instruments.sh <output-directory>}"
API_URL="${API_URL:-http://localhost:8080}"
PROM_URL="${PROM_URL:-http://localhost:9090}"
POSTGRES_CONTAINER="${POSTGRES_CONTAINER:-ekyc-postgres}"
KAFKA_CONTAINER="${KAFKA_CONTAINER:-ekyc-kafka}"
REDIS_CONTAINER="${REDIS_CONTAINER:-ekyc-redis}"
PSQL_USER="${POSTGRES_USER:-ek_admin}"
PSQL_DB="${POSTGRES_DB:-ekyc}"

mkdir -p "$OUT_DIR"

# ---------------------------------------------------------------------
# THE API'S OWN METRICS
# ---------------------------------------------------------------------
# The API exposes `/actuator/prometheus`, so the pool metrics and the
# platform's own counters are read from there — the same source
# Prometheus scrapes, so the numbers in the report are the numbers the
# dashboards show.
curl -s "$API_URL/actuator/prometheus" > "$OUT_DIR/api-metrics.txt" || true

# ---------------------------------------------------------------------
# THE POOLS, ONE LINE PER POOL
# ---------------------------------------------------------------------
{
  echo "# hikaricp pool state"
  echo "# pool, connections_max, connections_active, connections_idle, connections_pending"
  #
  # The order is NORMALISED HERE, not sorted lexically: the metric names sort
  # alphabetically (`_active`, `_idle`, `_max`, `_pending`), which puts them in a
  # different order from the header above, and a report whose columns do not
  # match their header is worse than no report at all. So each metric is
  # emitted with its own column index and awk assembles the row by name.
  grep -E '^hikaricp_connections(_max|_active|_idle|_pending)\{' "$OUT_DIR/api-metrics.txt" \
    | sed -E 's/^hikaricp_connections_([a-z]+)\{pool="([^"]+)"\} ([0-9.]+)$/\2 \1 \3/' \
    | awk '
        { col[$1"|"$2] = $3 }
        { pools[$1] = 1 }
        END {
          order[1] = "max"; order[2] = "active"; order[3] = "idle"; order[4] = "pending"
          for (p in pools) {
            line = p
            for (i = 1; i <= 4; i++) {
              v = col[p"|" order[i]]
              if (v == "") v = "-"
              line = line " " v
            }
            print line
          }
        }' \
    | sort
  echo
  echo "# hikaricp timeouts (cumulative)"
  grep -E '^hikaricp_connections_timeout_total' "$OUT_DIR/api-metrics.txt" || echo "(none)"
  echo
  echo "# the platform's own counters"
  grep -E '^ekyc_(rate_limit_rejections_total|rate_limit_degraded_total|requests_total)' \
    "$OUT_DIR/api-metrics.txt" || echo "(none)"
} > "$OUT_DIR/pools.txt"

# ---------------------------------------------------------------------
# THE OUTBOX BACKLOG
# ---------------------------------------------------------------------
# The outbox is the API's Kafka producer path: the API writes a row in
# the business transaction and the WORKER publishes it. So under API
# load, the outbox's row count IS the producer's backlog.
{
  echo "# shared.outbox backlog"
  docker exec "$POSTGRES_CONTAINER" psql -U "$PSQL_USER" -d "$PSQL_DB" -tAc \
    "SELECT 'unpublished=' || count(*) FROM shared.outbox WHERE published_at IS NULL;
     SELECT 'published=' || count(*) FROM shared.outbox WHERE published_at IS NOT NULL;
     SELECT 'oldest_unpublished_seconds=' || COALESCE(EXTRACT(EPOCH FROM (now() - min(created_at)))::int, 0) FROM shared.outbox WHERE published_at IS NULL;
     SELECT 'attempts_max=' || COALESCE(max(attempts), 0) FROM shared.outbox;"
} > "$OUT_DIR/outbox.txt" 2>&1 || true

# ---------------------------------------------------------------------
# THE CONSUMER LAG
# ---------------------------------------------------------------------
# `kafka-consumer-groups.sh --describe` gives the LAG column per topic.
# The worker's group is `ekyc-audit-consumer` — NOT `ekyc-worker`,
# because the audit consumer declares its own group id
# (`AuditConsumerConfig.CONSUMER_GROUP_ID`).
#
# The command must be run INSIDE the broker container and pointed at
# `localhost:9092`, because the broker advertises the host listener and
# `kafka:9092` from inside the network would resolve to the broker
# itself.
{
  echo "# consumer groups"
  docker exec "$KAFKA_CONTAINER" /opt/kafka/bin/kafka-consumer-groups.sh \
    --bootstrap-server localhost:9092 --list 2>&1 || echo "(no groups)"
  echo
  echo "# consumer lag by topic"
  for group in ekyc-audit-consumer ekyc-worker ekyc-api; do
    echo "-- group: $group"
    docker exec "$KAFKA_CONTAINER" /opt/kafka/bin/kafka-consumer-groups.sh \
      --bootstrap-server localhost:9092 --describe --group "$group" 2>&1 \
      | awk 'NR<=2 || /TOPIC/ || $6 ~ /^[0-9]+$/ {print}' || true
  done
  echo
  # The LOG-END-OFFSET is the PRODUCER side, and it is the number that
  # actually moves under API load: it counts the messages written to the
  # topic, whether or not any consumer has read them. The consumer group's
  # CURRENT-OFFSET only moves if a consumer is running and healthy, so on a
  # platform whose worker is down the lag column would read zero and hide
  # the fact that events are piling up. The end offset does not hide that.
  echo "# log end offsets (producer side, per topic partition)"
  for topic in workflow.verdict_final workflow.application_created audit.event; do
    echo "-- topic: $topic"
    docker exec "$KAFKA_CONTAINER" /opt/kafka/bin/kafka-get-offsets.sh \
      --bootstrap-server localhost:9092 --topic "$topic" 2>&1 \
      | grep -E ':[0-9]+$' || echo "(no offsets)"
  done
} > "$OUT_DIR/kafka-lag.txt" 2>&1 || true

# ---------------------------------------------------------------------
# REDIS
# ---------------------------------------------------------------------
# The rate limiter's write load is one EVALSHA per applicable limit per
# request, and the counters' cardinality is the number of
# (dimension, subject, limit) triples in play. `DBSIZE` and the
# `ekyc:ratelimit:*` scan give both.
{
  echo "# redis stats"
  docker exec "$REDIS_CONTAINER" redis-cli INFO stats 2>&1 \
    | grep -E 'instantaneous_ops_per_sec|total_commands_processed|rejected_connections|expired_keys' || true
  echo
  echo "# redis memory"
  docker exec "$REDIS_CONTAINER" redis-cli INFO memory 2>&1 \
    | grep -E 'used_memory_human|used_memory_peak_human' || true
  echo
  echo "# redis keyspace"
  docker exec "$REDIS_CONTAINER" redis-cli DBSIZE 2>&1 || true
  echo
  echo "# rate limit counters (dimension:subject:limit = count)"
  docker exec "$REDIS_CONTAINER" redis-cli --scan --pattern 'ekyc:ratelimit:*' 2>/dev/null \
    | while read -r key; do
        [ -n "$key" ] || continue
        value="$(docker exec "$REDIS_CONTAINER" redis-cli GET "$key" 2>/dev/null)"
        echo "$key = $value"
      done || true
  echo
  echo "# rate limit counter COUNT"
  docker exec "$REDIS_CONTAINER" redis-cli --scan --pattern 'ekyc:ratelimit:*' 2>/dev/null \
    | wc -l || true
  echo
  echo "# api key cache entries"
  docker exec "$REDIS_CONTAINER" redis-cli --scan --pattern 'ekyc:apikey:*' 2>/dev/null | wc -l || true
} > "$OUT_DIR/redis.txt" 2>&1 || true

# ---------------------------------------------------------------------
# THE API'S HEALTH — INCLUDING THE READINESS BREAKDOWN
# ---------------------------------------------------------------------
# The readiness group includes `db`, `kafka` and `redis`, so this is how
# the DEGRADED runs show that the platform noticed a dependency going
# away. A readiness that says DOWN while the liveness says UP is the
# signature of a dependency failure rather than a platform failure.
{
  echo "# liveness"
  curl -s "$API_URL/actuator/health/liveness" 2>&1 || true
  echo
  echo "# readiness"
  curl -s "$API_URL/actuator/health/readiness" 2>&1 || true
  echo
  echo "# overall"
  curl -s "$API_URL/actuator/health" 2>&1 || true
  echo
} > "$OUT_DIR/health.txt" 2>&1 || true

# ---------------------------------------------------------------------
# THE POSTGRES SERVER'S OWN VIEW
# ---------------------------------------------------------------------
# `max_connections` is the other half of the pool budget: the API alone
# can hold up to 40 connections (10 admin + 6x5 schema), and the worker
# holds more, so the server's own limit is part of the known limits.
{
  echo "# postgres server settings"
  docker exec "$POSTGRES_CONTAINER" psql -U "$PSQL_USER" -d "$PSQL_DB" -tAc \
    "SELECT 'max_connections=' || setting FROM pg_settings WHERE name='max_connections';
     SELECT 'superuser_reserved_connections=' || setting FROM pg_settings WHERE name='superuser_reserved_connections';" \
    2>&1 || true
  echo
  echo "# connection counts by state"
  docker exec "$POSTGRES_CONTAINER" psql -U "$PSQL_USER" -d "$PSQL_DB" -tAc \
    "SELECT state || '=' || count(*) FROM pg_stat_activity GROUP BY state;" 2>&1 || true
  echo
  echo "# connections by database"
  docker exec "$POSTGRES_CONTAINER" psql -U "$PSQL_USER" -d "$PSQL_DB" -tAc \
    "SELECT datname || '=' || count(*) FROM pg_stat_activity GROUP BY datname;" 2>&1 || true
  echo
  # THE PER-SCHEMA POOLS, SEEN FROM THE SERVER SIDE.
  #
  # This is the ONLY way to see the six pools that actually carry the
  # request traffic. Prometheus publishes exactly ONE of the API's seven
  # Hikari pools — `ekyc-api-pool`, the admin pool, which comes from
  # `spring.datasource` and is therefore auto-instrumented. The six
  # per-schema pools (`ekyc-api-{auth,client,session,workflow,shared,record}-pool`,
  # max 5 each) are hand-built `HikariDataSource` beans, and Micrometer
  # does not auto-instrument a pool it did not create.
  #
  # So the platform's own `PostgresConnectionPoolExhausted` alert —
  # `max(hikaricp_connections_pending{job="ekyc-api"}) > 0` — CANNOT SEE
  # THE POOLS THAT SERVE THE REQUESTS. It watches the admin pool, which
  # the request path barely uses. That is a real observability gap and
  # the report states it.
  #
  # The proxy here is the DATABASE ROLE: each pool connects as its own
  # schema's role, so the count of connections per role is the count of
  # connections held by the pool that uses it. It is a proxy, not the
  # pool's own accounting — it cannot see a pool's idle-vs-waiting
  # split — but it is the only signal that exists, and it is the one
  # that answers "is the pool for the schema under load saturated".
  echo "# connections by role (the proxy for the per-schema pools)"
  docker exec "$POSTGRES_CONTAINER" psql -U "$PSQL_USER" -d "$PSQL_DB" -tAc \
    "SELECT usename || '=' || count(*) FROM pg_stat_activity GROUP BY usename ORDER BY usename;" 2>&1 || true
  echo
  echo "# active (not idle) connections by role"
  docker exec "$POSTGRES_CONTAINER" psql -U "$PSQL_USER" -d "$PSQL_DB" -tAc \
    "SELECT usename || '=' || count(*) FROM pg_stat_activity WHERE state='active' GROUP BY usename ORDER BY usename;" 2>&1 || true
  echo
  echo "# slow queries (pg_stat_statements if available)"
  docker exec "$POSTGRES_CONTAINER" psql -U "$PSQL_USER" -d "$PSQL_DB" -tAc \
    "SELECT count(*) FROM pg_stat_activity WHERE state='active' AND query NOT LIKE '%pg_stat_activity%';" 2>&1 || true
} > "$OUT_DIR/postgres.txt" 2>&1 || true

echo "Instruments collected into $OUT_DIR"
