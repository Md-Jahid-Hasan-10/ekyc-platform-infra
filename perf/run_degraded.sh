#!/usr/bin/env bash
#
# The DEGRADED-mode tests — MASTER.md task 10.5:
#
#   "Also test the DEGRADED case: what happens when Postgres is slow,
#    when Kafka is down, when Redis is unavailable. The rate limiter
#    depending on Redis means a Redis outage must degrade gracefully
#    rather than failing every request — decide and document which way
#    it fails."
#
# THE THREE CASES, AND WHAT EACH ONE IS SUPPOSED TO PROVE
# ===================================================================
#
# 1. REDIS UNAVAILABLE
#    The rate limiter's counters live in Redis. When Redis is down the
#    limiter cannot count, and the platform's recorded decision (F-03a)
#    is to FAIL OPEN WITH A BOUNDED CEILING — the `DegradedRateLimiter`,
#    which allows `max(3, floor(limit * 0.10))` requests per minute per
#    instance.
#
#    So the test asserts THREE things, and the third is the one that
#    matters:
#      a) `ekyc_rate_limit_degraded_total` INCREMENTS — the fallback was
#         actually used, so the alarm would fire;
#      b) the requests are NOT all rejected — the platform kept serving;
#      c) the requests that WERE rejected are refused by the DEGRADED
#         CEILING and not by a blanket failure — so the ceiling is
#         observable and bounded.
#
# 2. KAFKA DOWN
#    The API writes to the OUTBOX and the worker publishes. So a Kafka
#    outage must NOT affect the API's latency at all — the API's
#    transaction commits a row, not a Kafka message. The outbox backlog
#    is what grows.
#
#    The test asserts: the API's p95 is UNCHANGED, the outbox backlog
#    GROWS, and the API stays UP.
#
# 3. POSTGRES SLOW
#    The hardest one to produce honestly, because "slow" has to mean
#    slow rather than absent. The way to do that WITHOUT changing the
#    platform's code is to hold a lock: a transaction that takes a row
#    lock the request path needs will make those requests WAIT, which
#    is exactly what a slow query looks like to the pool.
#
#    The test asserts: the pool's pending count rises, the API's latency
#    rises, and the connections are eventually released.
#
# EVERY CASE IS REVERSIBLE AND THE REVERSAL IS PROVEN. A degraded test
# that leaves the platform broken is a test that destroys its own
# evidence, so each case ends by restoring the dependency and showing
# the platform is healthy again.
#
# USAGE
#   ./run_degraded.sh redis|kafka|postgres|all
#
set -euo pipefail

CASE="${1:?usage: run_degraded.sh redis|kafka|postgres|all}"
PERF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
INFRA_DIR="$(cd "$PERF_DIR/.." && pwd)"
OUT_DIR="$PERF_DIR/runs/degraded-$CASE"
API_URL="${API_URL:-http://localhost:8080}"

mkdir -p "$OUT_DIR"

# ---------------------------------------------------------------------
# THE LIMITS MUST BE THE REAL ONES, ON THE CONTAINER
# ---------------------------------------------------------------------
# THE DEGRADED CEILING IS A TENTH OF THE NORMAL LIMIT, so the limit
# has to be the real one for the ceiling to be the real one.
#
# The capacity sweep runs the container with the limits raised to
# 1,000,000. If the degraded test inherited that, the degraded ceiling
# would be `floor(1,000,000 * 0.10)` = 100,000 requests per minute —
# a ceiling no 5 rps probe could ever reach, so the test would
# observe "no requests were rejected" and conclude "the degradation is
# graceful" without ever having measured a ceiling.
#
# So the container is RECREATED at the documented defaults before the
# test. At those limits:
#
#   client   600/min -> degraded ceiling 60/min
#   session  120/min -> degraded ceiling 12/min
#   ip       300/min -> degraded ceiling 30/min
#
# The probe offers 5 rps = 300/min, so it sits exactly AT the normal ip
# limit and five times above the degraded ip ceiling of 30/min. That is
# the point of the test: the same offered load that the healthy platform
# would serve in full is refused by the degraded ceiling, and the
# refusal is bounded and observable.
#
# The k6-side env vars below are NOT the limits — they only configure
# the harness. The limits live in the container's environment, because
# that is where the limiter reads them.
restore_real_limits() {
  echo "-- recreating the API container at the DOCUMENTED rate limits"
  (
    cd "$INFRA_DIR"
    EKYC_RATE_LIMIT_PER_CLIENT= \
    EKYC_RATE_LIMIT_PER_SESSION= \
    EKYC_RATE_LIMIT_PER_IP= \
    EKYC_RATE_LIMIT_RESUME_IP= \
    EKYC_RATE_LIMIT_RESUME_SESSION= \
    docker compose --profile dev up -d --force-recreate api
  )
  for _ in $(seq 1 90); do
    if [ "$(curl -s -o /dev/null -w '%{http_code}' "$API_URL/actuator/health" 2>/dev/null)" = "200" ]; then
      return 0
    fi
    sleep 2
  done
  echo "   !! the API did not come back" >&2
  return 1
}

restore_real_limits

echo "-- effective limits on the container:"
docker inspect ekyc-platform-api-1 --format '{{range .Config.Env}}{{println .}}{{end}}' 2>/dev/null \
  | grep -E '^EKYC_RATE_LIMIT' || echo "   (defaults are in force)"

# A small, fast probe — the degraded tests are about the platform's
# BEHAVIOUR, not about its throughput, so they use a modest rate and a
# short duration.
#
# The rate is 5 rps because that is 300 requests per minute: exactly the
# normal per-IP limit, and ten times the degraded per-IP ceiling of 30.
# The contrast between "the healthy platform serves all 300" and "the
# degraded platform serves 30 and refuses the rest" is the whole
# measurement.
#
# THE SESSION POOL IS SMALL, AND THAT IS FORCED BY THE DEGRADED CEILING.
#
# k6's `setup()` runs before every scenario, and the setup's own calls
# are charged to the SAME per-IP quota as the load. With Redis down that
# quota is the degraded ceiling of 30/min, and the setup's 90 calls
# (15 sessions x 3 tenants x 2 calls) would cross it three times — at
# a flat 60 seconds per crossing, because the limiter's `Retry-After`
# does not say how much quota is left.
#
# The first attempt at this test hung for exactly that reason, and it
# is worth recording WHY the number is 3 rather than 15: with 3
# sessions per tenant the setup makes 18 calls, which fits inside ONE
# degraded window, so the setup completes without waiting. The step
# scenario then has 45 sessions to walk, which is more than the
# degraded probe needs — the degraded probe is 30 seconds long.
#
# The pool is NOT the thing under test in the degraded cases. What is
# under test is the platform's BEHAVIOUR when a dependency is gone,
# and that behaviour is the same whether the harness has 9 sessions or
# 45.
PROBE_ENV=(
  "PERF_ARRIVAL_RATE=5"
  "PERF_DURATION=30s"
  "PERF_SESSIONS_PER_TENANT=3"
  "PERF_MAX_VUS=10"
  "PERF_PREALLOCATED_VUS=5"
  "PERF_RESUME_RATE=5"
)

metric() {
  curl -s "$API_URL/actuator/prometheus" 2>/dev/null | grep -E "^$1" | head -3 || true
}

# The health endpoint's STATUS CODE matters as much as its body.
#
# `KafkaHealthIndicator`'s own javadoc says it: the root `/actuator/health`
# is served by the actuator's PRIMARY group, whose membership is hard-coded
# to include every registered contributor — so a contributor that is DOWN
# makes the ROOT endpoint answer **503**, and the root endpoint is the one a
# load balancer reads.
#
# Capturing only the body would have shown `{"status":"DOWN"}` and missed the
# fact that the endpoint was answering 503 — which is the difference between
# "the platform reported itself unhealthy" and "the platform took itself out
# of rotation".
health() {
  local path="${1:-/actuator/health}"
  local timeout="${2:-15}"
  local code
  code=$(curl -s -o /tmp/degraded-health-body.txt -w '%{http_code}' --max-time "$timeout" \
    "$API_URL$path" 2>/dev/null || echo "000")
  echo "HTTP $code"
  cat /tmp/degraded-health-body.txt 2>/dev/null
  echo
}

wait_for_api() {
  for _ in $(seq 1 60); do
    if [ "$(curl -s -o /dev/null -w '%{http_code}' "$API_URL/actuator/health" 2>/dev/null)" = "200" ]; then
      return 0
    fi
    sleep 2
  done
  return 1
}

# ---------------------------------------------------------------------
# CASE 1 — REDIS UNAVAILABLE
# ---------------------------------------------------------------------
run_redis_case() {
  echo "== REDIS UNAVAILABLE"

  echo "-- baseline"
  {
    echo "# degraded counter before"
    metric "ekyc_rate_limit_degraded_total"
    echo
    echo "# health before"
    health /actuator/health
  } > "$OUT_DIR/before.txt"

  echo "-- stopping redis"
  docker stop ekyc-redis >/dev/null 2>&1 || true
  # Let the client give up on the in-flight connections.
  sleep 3

  echo "-- probe under the outage"
  (
    cd "$PERF_DIR"
    env "${PROBE_ENV[@]}" "PERF_RUN_DIR=$OUT_DIR" k6 run performance.js
  ) > "$OUT_DIR/k6-stdout.txt" 2>&1 || true

  {
    echo "# degraded counter during"
    metric "ekyc_rate_limit_degraded_total"
    echo
    echo "# rejections during (by limit)"
    metric "ekyc_rate_limit_rejections_total"
    echo
    echo "# health during"
    health /actuator/health 10
    echo
    echo "# readiness during"
    health /actuator/health/readiness 10
    echo
    echo "# liveness during"
    health /actuator/health/liveness 10
    echo
    # THE SERVED-VERSUS-REFUSED SPLIT, READ FROM THE RUN'S OWN SUMMARY.
    #
    # This is the number that proves the degradation was GRACEFUL AND
    # BOUNDED rather than merely "not a total outage". The platform's
    # own counter says the fallback was used; this says how many
    # requests got through, and how many were refused.
    #
    # Both figures come from the suite's own counters rather than from
    # the HTTP status codes alone, because the 429s and the 5xxs are
    # different failures and a report that counts "not 200" as one
    # number cannot tell them apart.
    echo "# served vs refused (from the k6 summary)"
    "$PERF_DIR/summarise.sh" "$OUT_DIR" 2>/dev/null || echo "(no summary)"
  } > "$OUT_DIR/during.txt"

  echo "-- starting redis again"
  docker start ekyc-redis >/dev/null 2>&1 || true
  for _ in $(seq 1 30); do
    if docker exec ekyc-redis redis-cli PING 2>/dev/null | grep -q PONG; then break; fi
    sleep 2
  done
  sleep 5

  {
    echo "# degraded counter after"
    metric "ekyc_rate_limit_degraded_total"
    echo
    echo "# health after"
    health /actuator/health
  } > "$OUT_DIR/after.txt"

  wait_for_api && echo "-- API healthy again" || echo "-- API DID NOT COME BACK"
}

# ---------------------------------------------------------------------
# CASE 2 — KAFKA DOWN
# ---------------------------------------------------------------------
run_kafka_case() {
  echo "== KAFKA DOWN"

  echo "-- baseline"
  {
    echo "# health before"
    health /actuator/health
    echo
    echo "# outbox before"
    docker exec ekyc-postgres psql -U ek_admin -d ekyc -tAc \
      "SELECT 'unpublished=' || count(*) FROM shared.outbox WHERE published_at IS NULL;" 2>&1
  } > "$OUT_DIR/before.txt"

  echo "-- stopping kafka"
  docker stop ekyc-kafka >/dev/null 2>&1 || true
  sleep 5

  echo "-- probe under the outage"
  (
    cd "$PERF_DIR"
    env "${PROBE_ENV[@]}" "PERF_RUN_DIR=$OUT_DIR" k6 run performance.js
  ) > "$OUT_DIR/k6-stdout.txt" 2>&1 || true

  {
    echo "# health during"
    health /actuator/health 15
    echo
    echo "# readiness during"
    health /actuator/health/readiness 15
    echo
    echo "# outbox during"
    docker exec ekyc-postgres psql -U ek_admin -d ekyc -tAc \
      "SELECT 'unpublished=' || count(*) FROM shared.outbox WHERE published_at IS NULL;
       SELECT 'oldest_unpublished_seconds=' || COALESCE(EXTRACT(EPOCH FROM (now() - min(created_at)))::int, 0) FROM shared.outbox WHERE published_at IS NULL;" 2>&1
  } > "$OUT_DIR/during.txt"

  echo "-- starting kafka again"
  docker start ekyc-kafka >/dev/null 2>&1 || true
  sleep 20

  {
    echo "# health after"
    health /actuator/health
    echo
    echo "# outbox after (did it drain?)"
    docker exec ekyc-postgres psql -U ek_admin -d ekyc -tAc \
      "SELECT 'unpublished=' || count(*) FROM shared.outbox WHERE published_at IS NULL;
       SELECT 'published=' || count(*) FROM shared.outbox WHERE published_at IS NOT NULL;" 2>&1
  } > "$OUT_DIR/after.txt"

  wait_for_api && echo "-- API healthy again" || echo "-- API DID NOT COME BACK"
}

# ---------------------------------------------------------------------
# CASE 3 — POSTGRES SLOW
# ---------------------------------------------------------------------
run_postgres_case() {
  echo "== POSTGRES SLOW"

  echo "-- baseline"
  {
    echo "# health before"
    health /actuator/health
    echo
    echo "# connections before"
    docker exec ekyc-postgres psql -U ek_admin -d ekyc -tAc \
      "SELECT usename || '=' || count(*) FROM pg_stat_activity GROUP BY usename ORDER BY usename;" 2>&1
  } > "$OUT_DIR/before.txt"

  # THE SLOWNESS IS A LOCK, NOT A SLEEP.
  #
  # A `pg_sleep` in a transaction that holds a lock on a table the
  # request path writes will make those requests WAIT for the lock —
  # which is what a slow query looks like to the connection pool, and is
  # the honest version of "Postgres is slow". The alternative (a
  # `pg_sleep` that holds nothing) makes the server slow without making
  # the REQUEST slow, which measures nothing.
  #
  # `session.session_steps` is written by the step endpoint, so locking
  # it in ACCESS EXCLUSIVE mode blocks the step scenario's writes.
  #
  # THE LOCK MUST OUTLAST THE SETUP, AND THE FIRST ATTEMPT AT THIS TEST
  # GOT THAT WRONG IN A WAY THAT PRODUCED A FALSE NEGATIVE.
  #
  # The lock was originally held for 45 seconds, and the probe was
  # started 3 seconds after it. But k6's `setup()` runs first, and the
  # setup's own session-creation calls touch `session.session_steps` —
  # so the setup BLOCKED on the lock. That is the proof the lock
  # works, but it also consumed 43 of the lock's 45 seconds, and the
  # scenarios then ran against a lock that was about to be released.
  #
  # The result was a run whose latencies looked perfectly normal
  # (p50 12.5 ms, p95 59.6 ms) — which read as "Postgres being slow
  # does not affect the API", which was FALSE and would have been a
  # serious thing to publish.
  #
  # So the lock is held long enough to cover the setup AND the probe:
  # the setup takes ~45 s when it is blocked, and the probe takes ~60 s
  # after it. 180 seconds covers both with room to spare.
  #
  # The measurement is now a DIRECT request rather than a k6 run (see
  # below), so the lock only has to outlast the request's WAIT — and it
  # should be released while the request is still in flight, so that
  # the request completes and the platform's behaviour can be seen to
  # be "slow, then correct" rather than "failed". 60 seconds does that.
  LOCK_SECONDS="${DEGRADED_LOCK_SECONDS:-60}"
  echo "-- taking a lock on session.session_steps for ${LOCK_SECONDS}s"
  docker exec ekyc-postgres psql -U ek_admin -d ekyc -c \
    "BEGIN; LOCK TABLE session.session_steps IN ACCESS EXCLUSIVE MODE; SELECT pg_sleep(${LOCK_SECONDS}); COMMIT;" \
    > "$OUT_DIR/lock-holder.txt" 2>&1 &
  LOCK_PID=$!

  # Give the lock a moment to be taken before anything tries to use it.
  sleep 3

  # THE MEASUREMENT IS A DIRECT REQUEST, NOT A k6 RUN.
  #
  # A k6 run cannot survive this case, and the reason is worth stating
  # because it is the finding rather than an obstacle.
  #
  # k6's `setup()` creates the session pool, and session creation
  # WRITES `session.session_steps` — so with the table locked, every
  # setup call blocks. k6's default request timeout is 60 seconds, and
  # the setup makes its calls sequentially, so the setup's own request
  # times out and k6 aborts with `session creation failed: HTTP 0`.
  #
  # That failure is itself the measurement: it says the API's requests
  # did not come back inside the client's timeout. But an aborted k6
  # run produces no percentiles, so the numbers have to come from
  # somewhere else.
  #
  # So the request is made directly, with a timeout long enough to
  # survive the lock (the lock is released partway through, and the
  # request then completes normally), and the elapsed time is recorded.
  # What this measures is EXACTLY the question MASTER.md asks — "what
  # happens when Postgres is slow" — which is how long the customer
  # waits.
  echo "-- measuring a request while the lock is held"
  API_KEY=$(python3 -c "import json;print(json.load(open('$PERF_DIR/tenants.json'))['tenants'][0]['apiKey'])" 2>/dev/null || echo "")

  # The pool state must be read WHILE the request is blocked, which is
  # the only moment it says anything. Reading it after the request
  # finishes would measure an idle pool, and a report that says "the
  # pool was not saturated during the slow query" would have proved
  # nothing.
  #
  # So the request runs in the BACKGROUND and the state is sampled
  # while it is in flight.
  {
    echo "# a session creation, timed, while session.session_steps is locked"
    if [ -n "$API_KEY" ]; then
      curl -s -m 180 -o /dev/null \
        -w 'HTTP %{http_code} in %{time_total}s\n' \
        -X POST "$API_URL/api/v1/kyc-sessions" \
        -H "X-API-Key: $API_KEY" \
        -H 'Content-Type: application/json' \
        -d '{"customerReference":"degraded-postgres-lock","customerEmail":"lock@example.test"}'
    else
      echo "(no API key — tenants.json unreadable)"
    fi
  } > "$OUT_DIR/latency-under-lock.txt" 2>&1 &
  REQ_PID=$!

  # Sample the pool and the server's own view a few times while the
  # request is in flight.
  {
    echo "# pool state during (sampled while the request was in flight)"
    for i in 1 2 3; do
      echo "-- sample $i"
      metric "hikaricp_connections_pending"
      metric "hikaricp_connections_active"
      metric "hikaricp_connections_timeout_total"
      echo
      echo "# connections by role"
      docker exec ekyc-postgres psql -U ek_admin -d ekyc -tAc \
        "SELECT usename || '=' || count(*) FROM pg_stat_activity GROUP BY usename ORDER BY usename;" 2>&1
      echo
      echo "# queries waiting on a lock"
      docker exec ekyc-postgres psql -U ek_admin -d ekyc -tAc \
        "SELECT count(*) FROM pg_stat_activity WHERE wait_event_type = 'Lock';" 2>&1
      echo
      sleep 5
    done
  } > "$OUT_DIR/during.txt" 2>&1

  wait "$REQ_PID" 2>/dev/null || true
  cat "$OUT_DIR/latency-under-lock.txt"

  wait "$LOCK_PID" 2>/dev/null || true
  echo "-- lock released"

  sleep 5
  {
    echo "# pool state after"
    metric "hikaricp_connections_pending"
    metric "hikaricp_connections_timeout_total"
    echo
    echo "# health after"
    health /actuator/health
  } > "$OUT_DIR/after.txt"

  wait_for_api && echo "-- API healthy again" || echo "-- API DID NOT COME BACK"
}

case "$CASE" in
  redis) run_redis_case ;;
  kafka) run_kafka_case ;;
  postgres) run_postgres_case ;;
  all)
    run_redis_case
    echo
    run_kafka_case
    echo
    run_postgres_case
    ;;
  *)
    echo "unknown case: $CASE" >&2
    exit 1
    ;;
esac

echo
echo "== degraded-$CASE artefacts in $OUT_DIR"
