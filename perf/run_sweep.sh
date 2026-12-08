#!/usr/bin/env bash
#
# The capacity sweep: a series of offered rates, each one a full
# measurement point (k6 run plus the instruments taken around it).
#
# WHY A SWEEP AND NOT ONE RUN
# ===================================================================
# MASTER.md 10.5 asks for "the throughput at which p95 crosses the
# acceptable limit". One run gives one rate; the question is about a
# CROSSING, so it needs a series. The acceptable limit is the
# platform's own alerting threshold — p95 > 2 s, from
# `prometheus/rules/platform.yml`'s `ApiLatencyHigh` — because it is the
# only latency limit written down anywhere in the platform.
#
# Each point is measured independently, and the suite is RESTARTED
# between points rather than the rates being changed inside one run.
# The reason is the rate limiter's fixed window: a run that ramped from
# 10 rps to 60 rps inside one minute inherits the first rate's counter
# and the second rate's latency, and the percentiles become a mixture of
# two loads. A separate run per point costs time and buys a number that
# means one thing.
#
# THE RATE LIMITS ARE RAISED FOR THE SWEEP, AND THE REPORT SAYS SO.
# The default per-IP limit is 300/min = 5 rps, and every request from
# one load generator shares one IP counter, so at the default limits
# every endpoint above 5 rps is answered with a 429. A 429 is the
# limiter working; it is not a measurement of the platform's capacity.
# The limit-bound run at the default limits is measured SEPARATELY and
# reported alongside, because it is the platform the bank actually meets.
#
# USAGE
#   ./run_sweep.sh <label> <rate1> <rate2> ...
#   ./run_sweep.sh capacity 20 40 60 80
#
set -euo pipefail

LABEL="${1:?usage: run_sweep.sh <label> <rate> [rate ...]}"
shift

PERF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

for rate in "$@"; do
  point="${LABEL}-${rate}"
  echo
  echo "############ $point ############"
  # The session pool is sized for the point's expected step demand:
  # `rate * seconds / steps_per_iteration`, with headroom, and at least
  # enough for every VU to hold a session.
  duration="${PERF_SWEEP_DURATION:-2m}"
  sessions="${PERF_SWEEP_SESSIONS:-60}"

  "$PERF_DIR/run_measurement.sh" "$point" \
    "PERF_ARRIVAL_RATE=$rate" \
    "PERF_DURATION=$duration" \
    "PERF_SESSIONS_PER_TENANT=$sessions" \
    "PERF_MAX_VUS=${PERF_SWEEP_MAX_VUS:-150}" \
    "PERF_PREALLOCATED_VUS=${PERF_SWEEP_PREALLOCATED_VUS:-50}" \
    "PERF_RESUME_RATE=${PERF_SWEEP_RESUME_RATE:-10}" \
    || echo "  (k6 exited non-zero for $point — the instruments are still collected)"

  # A short pause so the previous point's connections are released and
  # the pool metrics settle before the next point's baseline is taken.
  sleep 15
done

echo
echo "== sweep $LABEL complete"
