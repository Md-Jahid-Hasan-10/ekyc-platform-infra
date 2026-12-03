#!/usr/bin/env bash
# Every PromQL expression the dashboards use must be a query Prometheus
# ACCEPTS.
#
# WHY THIS EXISTS
#
# A panel whose PromQL does not parse shows "No data" -- exactly like a panel
# whose PromQL is correct but whose metric nobody publishes. The two are
# indistinguishable from the dashboard, and the second is the failure mode
# this whole repository exists to prevent.
#
# So the expressions are run against a real Prometheus. Run this against a
# Prometheus that is up:
#
#     docker compose up -d prometheus
#     ./scripts/check-prometheus-queries.sh
#
# It needs no metrics present: a query that PARSES returns 200 (with an empty
# vector, or a scalar), and a query that does not parse returns 400 with
# "parse error". The point is the status code, not the data.
#
# It is not part of CI, because CI has no Prometheus. The static guards in
# test_dashboards.py (recorded series) and check-rule-metrics.py (published
# metrics) cover the metric-naming class of this bug; this script covers the
# syntax class.

set -uo pipefail

PROM="${PROMETHEUS_URL:-http://localhost:9090}"
DASHBOARDS="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/grafana/dashboards"

if ! curl -sf -o /dev/null "$PROM/-/healthy"; then
  echo "Prometheus is not answering at $PROM -- start it with 'docker compose up -d prometheus'" >&2
  exit 2
fi

# Extract every PromQL expression from the dashboards' panel targets.
python3 - "$DASHBOARDS" <<'PY' > /tmp/prom-queries.tsv
import json, pathlib, sys

root = pathlib.Path(sys.argv[1])
for path in sorted(root.glob("*.json")):
    d = json.loads(path.read_text())
    for panel in d.get("panels", []):
        for target in panel.get("targets", []):
            if target.get("datasource", {}).get("type") == "prometheus":
                expr = target.get("expr", "").replace("\t", " ")
                print("%s\tpanel %r\t%s" % (path.stem, panel.get("title"), expr))
PY

total=0
failed=0
while IFS=$'\t' read -r dash where expr; do
  [ -z "$expr" ] && continue
  total=$((total + 1))
  code=$(curl -s -o /tmp/prom-resp.json -w "%{http_code}" -G \
    --data-urlencode "query=$expr" \
    "$PROM/api/v1/query")
  if [ "$code" = "200" ]; then
    echo "  ok    $dash / $where"
  else
    failed=$((failed + 1))
    echo "  FAIL  $dash / $where"
    echo "        expr: $expr"
    echo "        http: $code  $(head -c 200 /tmp/prom-resp.json)"
  fi
done < /tmp/prom-queries.tsv

echo
if [ "$failed" -gt 0 ]; then
  echo "PROMETHEUS REJECTED $failed of $total queries."
  exit 1
fi
echo "Prometheus accepted all $total queries."
