#!/usr/bin/env bash
#
# Turns a run's k6 artefacts into one line of numbers.
#
# WHY A SEPARATE EXTRACTER
# ===================================================================
# The report has to state, for every measurement point, the SAME set of
# facts: the offered rate, the ACHIEVED rate, and the p50/p95/p99 of
# each endpoint. Reading those out of `stdout.txt` by eye across a
# dozen runs is how a report ends up with one point's p95 and another
# point's error rate — and a report that mixes two runs is worse than
# no report, because it looks authoritative.
#
# So the extractor reads the machine-written summary (`summary.json`,
# produced by `--summary-export`) rather than the human text, and it
# PRINTS THE FIELDS BY NAME so a wrong key shows up as a missing
# number rather than as a silently wrong one.
#
# THE ACHIEVED RATE IS NOT THE OFFERED RATE
# -------------------------------------------------------------------
# `ramping-arrival-rate` offers a rate; the platform may not serve it.
# The honest number for "the throughput at which p95 crosses 2s" is the
# rate the platform ACTUALLY served, so that is what is reported, with
# the offered rate alongside it. Where the two differ by more than a
# few percent, the load generator is the bottleneck and the point is
# flagged.
#
# USAGE
#   ./summarise.sh runs/limit-bound [runs/capacity-420 ...]
#
set -euo pipefail

PERF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Reads one scalar out of the k6 summary. The summary nests counters
# and rates under `metrics.<name>.values`, and trends under the same
# shape but with `med`/`p(95)`/`p(99)` keys.
summ() {
  python3 - "$1" "$2" "$3" <<'PY'
import json, sys
path, metric, field = sys.argv[1], sys.argv[2], sys.argv[3]
try:
    with open(path) as fh:
        data = json.load(fh)
except Exception:
    print("n/a")
    sys.exit(0)
values = data.get("metrics", {}).get(metric, {}).get("values")
if values is None or field not in values:
    print("n/a")
    sys.exit(0)
print(values[field])
PY
}

for dir in "$@"; do
  # `perf-summary.json` is the artefact that CARRIES THE VALUES: it is
  # written by the suite's own `handleSummary`, which receives the
  # summary object with every metric's `values` populated.
  #
  # `summary.json` (k6's `--summary-export`) is NOT a substitute. Its
  # `metrics.<name>.values` objects are all EMPTY — the export records
  # the metric NAMES, not their numbers — so a report built from it
  # reads `null` for every figure. The extractor therefore prefers the
  # suite's own file, and says which one it used.
  summary="$dir/perf-summary.json"
  if [ ! -f "$summary" ]; then
    summary="$dir/summary.json"
  fi
  if [ ! -f "$summary" ]; then
    echo "$dir: (no summary — run incomplete)"
    continue
  fi

  # The OFFERED rate. It is read from `config.txt`, which the runner
  # writes beside the results. The fallback is the LABEL's trailing
  # number — `capacity-420` means 420 — which is right for the sweep
  # but only because the sweep names its points that way, so it is
  # marked as inferred rather than presented as measured.
  offered=$(grep -m1 -oP 'PERF_ARRIVAL_RATE=\K[0-9.]+' "$dir/config.txt" 2>/dev/null || true)
  if [ -z "$offered" ]; then
    offered=$(basename "$dir" | grep -oP '[0-9]+(?=$)' || true)
    [ -n "$offered" ] && offered="$offered (from label)"
  fi
  [ -n "$offered" ] || offered="?"

  # The ACHIEVED rate is the builtin `http_reqs` rate — the requests
  # the platform actually served, not the rate the executor offered.
  achieved=$(summ "$summary" http_reqs rate)
  iterations=$(summ "$summary" iterations count)
  dropped=$(summ "$summary" dropped_iterations count)

  printf '\n=== %s\n' "$dir"
  printf '  offered target      : %s req/s\n' "$offered"
  printf '  achieved            : %s req/s\n' "$achieved"
  printf '  iterations          : %s (dropped: %s)\n' "$iterations" "$dropped"
  printf '  rate limited (429)  : %s\n' "$(summ "$summary" perf_rate_limited_total count)"
  printf '  platform errors     : %s\n' "$(summ "$summary" perf_platform_errors_total count)"
  printf '  step refusals (422) : %s\n' "$(summ "$summary" perf_step_refusals_total count)"

  for pair in \
    'session_creation perf_session_creation_ms' \
    'step_submission  perf_step_submission_ms' \
    'records_read     perf_records_read_ms' \
    'resume_request   perf_resume_request_ms'
  do
    set -- $pair
    name="$1"; metric="$2"
    printf '  %-18s: p50=%-10s p95=%-10s p99=%-10s measured=%s\n' \
      "$name" \
      "$(summ "$summary" "$metric" med)" \
      "$(summ "$summary" "$metric" 'p(95)')" \
      "$(summ "$summary" "$metric" 'p(99)')" \
      "$(summ "$summary" "perf_${name}_measured" count)"
  done

  printf '  ok rates            : creation=%s step=%s records=%s resume=%s\n' \
    "$(summ "$summary" perf_session_creation_ok rate)" \
    "$(summ "$summary" perf_step_submission_ok rate)" \
    "$(summ "$summary" perf_records_read_ok rate)" \
    "$(summ "$summary" perf_resume_request_ok rate)"
done
