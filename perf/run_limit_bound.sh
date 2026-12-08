#!/usr/bin/env bash
#
# The LIMIT-BOUND run: the platform as the bank actually meets it.
#
# WHY THIS IS A SEPARATE SCRIPT AND NOT A FLAG
# ===================================================================
# The capacity sweep runs with the rate limits RAISED, because at the
# default limits every request above 5 rps is answered with a 429 and
# the run measures the limiter rather than the platform.
#
# But the default limits are also what the bank meets, and 10.5 asks
# for "the documented limits are measured and known" — and the
# documented limits ARE the defaults:
#
#   client       600/min   per tenant
#   session      120/min   per session
#   ip           300/min   per remote IP
#   resume-ip     10/min   per remote IP
#   resume-session 5/min   per session
#
# So the limit-bound run needs the API container running at the
# DEFAULTS, and the defaults are only true defaults if the container
# was started without the `EKYC_RATE_LIMIT_*` overrides. That means
# RECREATING the container, not setting an env var on a running one —
# which is why this is a script and not an argument to
# `run_measurement.sh`.
#
# THE SHAPE OF THE RESULT, AND WHY IT IS STILL A MEASUREMENT
# -------------------------------------------------------------------
# At the default limits, the `ip` limit of 300/min (5 rps) is shared by
# every request from this host, so the run is expected to be
# dominated by 429s. That is NOT a failure and NOT a platform problem:
# it is the limiter working, and it is the platform the bank sees.
#
# So the run reports BOTH numbers, separately:
#
#   - the 429 COUNT (how hard the limiter pushed back), and
#   - the p50/p95/p99 OF THE REQUESTS THAT GOT THROUGH (what the
#     platform's own latency was for the traffic it actually served).
#
# Mixing them would be a fiction: a p95 that includes the 429s would
# measure the limiter's decision time, not the platform's service time.
# The suite's own counters (`perf_rate_limited_total`,
# `perf_session_creation_measured`, ...) separate them, and this
# script's job is to make sure the run is actually at the defaults.
#
# USAGE
#   ./run_limit_bound.sh [ENV=VALUE ...]
#
set -euo pipefail

PERF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
INFRA_DIR="$(cd "$PERF_DIR/.." && pwd)"
API_URL="${API_URL:-http://localhost:8080}"

# The API's ACTUAL limits, read back from the running container, so the
# report can state what the platform was really configured with rather
# than what the script intended to configure it with.
show_effective_limits() {
  docker inspect ekyc-platform-api-1 --format '{{range .Config.Env}}{{println .}}{{end}}' 2>/dev/null \
    | grep -E '^EKYC_RATE_LIMIT' || echo "(no EKYC_RATE_LIMIT_* overrides — the defaults are in force)"
}

echo "== restoring the container to the DEFAULT rate limits"
(
  cd "$INFRA_DIR"
  EKYC_RATE_LIMIT_PER_CLIENT= \
  EKYC_RATE_LIMIT_PER_SESSION= \
  EKYC_RATE_LIMIT_PER_IP= \
  EKYC_RATE_LIMIT_RESUME_IP= \
  EKYC_RATE_LIMIT_RESUME_SESSION= \
  docker compose --profile dev up -d --force-recreate api
)

echo "-- waiting for the API"
for _ in $(seq 1 90); do
  if [ "$(curl -s -o /dev/null -w '%{http_code}' "$API_URL/actuator/health" 2>/dev/null)" = "200" ]; then
    break
  fi
  sleep 2
done

echo "-- effective limits on the container:"
show_effective_limits

echo
echo "== the limit-bound measurement"
# The offered rate is deliberately ABOVE the ip limit's 5 rps, so that
# the limiter is actually exercised rather than merely present. The
# suite's own counters separate the 429s from the served requests.
"$PERF_DIR/run_measurement.sh" limit-bound \
  "PERF_ARRIVAL_RATE=${PERF_LIMIT_BOUND_RATE:-30}" \
  "PERF_DURATION=${PERF_LIMIT_BOUND_DURATION:-2m}" \
  "PERF_SESSIONS_PER_TENANT=${PERF_LIMIT_BOUND_SESSIONS:-30}" \
  "PERF_MAX_VUS=${PERF_LIMIT_BOUND_MAX_VUS:-60}" \
  "PERF_PREALLOCATED_VUS=${PERF_LIMIT_BOUND_PREALLOCATED_VUS:-20}" \
  "PERF_RESUME_RATE=${PERF_LIMIT_BOUND_RESUME_RATE:-20}" \
  || echo "  (k6 exited non-zero — the instruments are still collected)"

echo
echo "== limit-bound artefacts in $PERF_DIR/runs/limit-bound"
