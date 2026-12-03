#!/usr/bin/env bash
# Every Loki query the dashboards use must be a query Loki ACCEPTS.
#
# WHY THIS EXISTS
#
# A Loki query that does not parse is not a query that returns nothing -- it
# is a query that returns HTTP 400, and the panel shows an error nobody sees
# until an incident. The dashboard JSON is perfectly well-formed when this
# happens, so no JSON check catches it.
#
# It happened here: one backslash in the DLT pattern --
#   |~ "(?i)dead.?letter|\.dlt|dlt"
# -- made LogQL's RE2 engine answer "invalid char escape" and broke six
# panels' log links at once.
#
# So the queries are run against a real Loki. Run this against a Loki that
# is up:
#
#     docker compose up -d loki
#     ./scripts/check-loki-queries.sh
#
# It needs no data in Loki: a query that PARSES returns 200 with an empty
# result set, and a query that does not parse returns 400. The point is the
# status code, not the rows.
#
# It is not part of CI, because CI has no Loki. The static guard in
# test_dashboards.py (check_logql_escapes) covers the escape class of this
# bug; this script covers everything else.

set -uo pipefail

LOKI="${LOKI_URL:-http://localhost:3100}"
DASHBOARDS="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/grafana/dashboards"

if ! curl -sf -o /dev/null "$LOKI/loki/api/v1/query?query=%7Bjob%3D%22x%22%7D"; then
  echo "Loki is not answering at $LOKI -- start it with 'docker compose up -d loki'" >&2
  exit 2
fi

# Extract every Loki query from the dashboards: the log panels' targets and
# the log links' embedded Explore documents.
python3 - "$DASHBOARDS" <<'PY' > /tmp/loki-queries.tsv
import json, pathlib, sys, urllib.parse

root = pathlib.Path(sys.argv[1])
seen = []
for path in sorted(root.glob("*.json")):
    d = json.loads(path.read_text())
    for panel in d.get("panels", []):
        for target in panel.get("targets", []):
            if target.get("datasource", {}).get("type") == "loki":
                seen.append((path.stem, "panel %r" % panel.get("title"), target.get("expr", "")))
        for link in panel.get("links", []):
            url = link.get("url", "")
            i = url.find("left=")
            if i < 0:
                continue
            raw = url[i + 5:].split("&")[0]
            try:
                left = json.loads(urllib.parse.unquote_plus(raw))
            except Exception:
                continue
            for q in left.get("queries", []):
                if q.get("datasource", {}).get("type") == "loki":
                    seen.append((path.stem, "link %r" % link.get("title"), q.get("expr", "")))

for dash, where, expr in seen:
    print("%s\t%s\t%s" % (dash, where, expr.replace("\t", " ")))
PY

total=0
failed=0
while IFS=$'\t' read -r dash where expr; do
  [ -z "$expr" ] && continue
  total=$((total + 1))
  code=$(curl -s -o /tmp/loki-resp.json -w "%{http_code}" -G \
    --data-urlencode "query=$expr" \
    "$LOKI/loki/api/v1/query_range")
  if [ "$code" = "200" ]; then
    echo "  ok    $dash / $where"
  else
    failed=$((failed + 1))
    echo "  FAIL  $dash / $where"
    echo "        expr: $expr"
    echo "        http: $code  $(head -c 200 /tmp/loki-resp.json)"
  fi
done < /tmp/loki-queries.tsv

echo
if [ "$failed" -gt 0 ]; then
  echo "LOKI REJECTED $failed of $total queries."
  exit 1
fi
echo "Loki accepted all $total queries."
