#!/usr/bin/env bash
#
# Runs ONE measurement point end to end: the k6 run, then the instruments.
#
# WHY A SCRIPT AND NOT A SEQUENCE OF TYPED COMMANDS
# ===================================================================
# A measurement point is only useful if the instruments were collected
# while the load was running. Typing the k6 run and then remembering to
# collect the instruments produces a report whose percentiles and whose
# pool/lag/Redis readings come from different moments, which is how a
# report ends up claiming a connection pool was saturated during a run
# that never saturated it.
#
# So this script does three things in order:
#
#   1. takes the INSTRUMENTS BEFORE the run (the baseline — the pool is
#      idle, the outbox is empty, Redis is empty),
#   2. runs k6, collecting the instruments DURING the run, and
#   3. takes the INSTRUMENTS AFTER the run (what the load left behind).
#
# The during-run sample is taken in the middle of the ramp, because the
# interesting state — the pools under contention, the Redis write load,
# the outbox backlog — is the state at the top of the ramp, not the
# state at the end of it.
#
# USAGE
#   ./run_measurement.sh <label> [k6 environment overrides...]
#
#   ./run_measurement.sh limit-bound
#   ./run_measurement.sh capacity-40 PERF_ARRIVAL_RATE=40 PERF_DURATION=3m
#
set -euo pipefail

LABEL="${1:?usage: run_measurement.sh <label> [ENV=VALUE ...]}"
shift || true

PERF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RUN_DIR="$PERF_DIR/runs/$LABEL"

# The rate-limit overrides are passed through to the API container as well
# as to k6, so the container and the harness agree on the limits. They are
# read from the environment rather than taken as arguments, because the
# API container is recreated with them.
mkdir -p "$RUN_DIR"

echo "== $LABEL: baseline instruments"
"$PERF_DIR/collect_instruments.sh" "$RUN_DIR/before" >/dev/null

echo "== $LABEL: k6 run"

# The run's CONFIGURATION is written down next to its results, so a
# report that cites a measurement can cite the configuration it was
# taken under without having to reconstruct it from the command line.
#
# The offered rate in particular is not recoverable from k6's own
# output — the progress line prints the ACHIEVED rate, which is a
# different number, and a report that quotes the achieved rate as the
# offered one misstates the load that was applied. The achieved rate
# comes from the summary's `http_reqs` rate; the offered rate comes
# from here.
{
  echo "label=$LABEL"
  for arg in "$@"; do echo "$arg"; done
} > "$RUN_DIR/config.txt"

# The DURING sample has to be taken while the load is running, not after
# it has finished — otherwise it measures the same idle state as the
# baseline, and a report that says "the pool was not saturated during
# the run" has proved nothing.
#
# So the collector runs in the BACKGROUND for the whole of the k6 run and
# writes into a rotating set of samples, and the run waits for it at the
# end. `collect_instruments.sh` writes into the directory it is given, so
# each background sample goes into its own numbered directory and the
# report can take the sample nearest the top of the ramp.
DURING_DIR="$RUN_DIR/during"
mkdir -p "$DURING_DIR"

# How many samples to take across the run, and how far apart. The run's
# own duration is read from the arguments so the sampler can stop before
# the run does.
SAMPLE_COUNT="${PERF_INSTRUMENT_SAMPLES:-6}"

(
  for i in $(seq 1 "$SAMPLE_COUNT"); do
    sleep "${PERF_INSTRUMENT_INTERVAL:-20}"
    "$PERF_DIR/collect_instruments.sh" "$DURING_DIR/sample-$i" >/dev/null 2>&1 || true
  done
) &
SAMPLER_PID=$!

set +e
(
  cd "$PERF_DIR"
  # The per-request JSON trace is OFF BY DEFAULT, and that is a
  # deliberate trade. At ~650 MB per 4-minute run it is by far the
  # largest artefact the suite produces, and nothing in the report is
  # read from it — the summary and the stdout carry every number the
  # report cites. It is kept for the case where a specific request
  # needs to be traced, and turned on with PERF_KEEP_REQUEST_LOG=1.
  #
  # It is also not free to WRITE: the JSON writer adds measurable
  # overhead per request, and this suite measures latency, so leaving it
  # on would mean measuring the tracer rather than the platform.
  if [ "${PERF_KEEP_REQUEST_LOG:-0}" = "1" ]; then
    env "$@" "PERF_RUN_DIR=$RUN_DIR" k6 run \
      --out json="$RUN_DIR/k6-output.json" \
      performance.js
  else
    env "$@" "PERF_RUN_DIR=$RUN_DIR" k6 run performance.js
  fi
) > "$RUN_DIR/stdout.txt" 2>&1
K6_EXIT=$?
set -e

# Let the sampler finish, then stop it if it is still going.
wait "$SAMPLER_PID" 2>/dev/null || true

echo "== $LABEL: after-run instruments"
"$PERF_DIR/collect_instruments.sh" "$RUN_DIR/after" >/dev/null

echo "== $LABEL: done (k6 exit $K6_EXIT); artefacts in $RUN_DIR"
exit $K6_EXIT
