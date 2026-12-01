#!/usr/bin/env bash
# End-to-end check: push a log line to Loki and query it back.
#
# Two things about Loki's push endpoint are easy to get wrong, and both of
# them fail SILENTLY -- the endpoint answers 204 and the line never appears
# in a query.
#
# 1. THE BODY SHAPE. The payload is an object with a "streams" ARRAY:
#
#       {"streams":[{"stream":{"job":"x"},"values":[["<ns>","line"]]}]}
#
#    The single-stream shorthand {"stream":...,"values":...} parses without
#    error but yields ZERO streams, so the distributor returns 204 having
#    written nothing. Loki never complains.
#
# 2. THE CONTENT ENCODING. Loki accepts an UNCOMPRESSED body with
#    Content-Type: application/json and no Content-Encoding header. It does
#    NOT accept "identity" -- that is rejected with "Content-Encoding
#    \"identity\" not supported". If you send a Snappy body you must ALSO
#    send a non-JSON Content-Type, because the JSON decoder does not
#    decompress first: Loki only decompresses Snappy on the protobuf path.
#
# The timestamps are nanoseconds since the epoch, as a string.
set -uo pipefail

NOW=$(date +%s)
NOW_NS="${NOW}000000000"
START_NS=$(( NOW - 300 ))000000000
END_NS=$(( NOW + 300 ))000000000
JOB="ekyc-smoke"

BODY=$(cat <<EOF
{"streams":[{"stream":{"job":"${JOB}","correlation_id":"smoke-test-001"},"values":[["${NOW_NS}","eKYC platform observability smoke test"]]}]}
EOF
)

echo "=== push ==="
curl -s -w "push-status: %{http_code}\n" \
  -X POST http://localhost:3100/loki/api/v1/push \
  -H "Content-Type: application/json" \
  --data-binary "$BODY"

sleep 3

echo
echo "=== query ==="
curl -s -G http://localhost:3100/loki/api/v1/query_range \
  --data-urlencode "query={job=\"${JOB}\"}" \
  --data-urlencode "start=${START_NS}" \
  --data-urlencode "end=${END_NS}" \
  --data-urlencode 'limit=5' -o /tmp/loki_query.json

python3 - <<'PY'
import json
import sys

with open('/tmp/loki_query.json') as fh:
    d = json.load(fh)

res = d.get('data', {}).get('result', [])
ing = d.get('data', {}).get('stats', {}).get('ingester', {})

print(f"streams returned: {len(res)}")
print(f"ingester batches: {ing.get('totalBatches')}  lines sent: {ing.get('totalLinesSent')}")

for s in res:
    print("labels:", s.get('stream'))
    for v in s.get('values', []):
        print("line:", v[1])

if not res:
    print("NO LINES RETURNED -- the push was silently discarded.")
    print("Check loki_ingester_wal_records_logged_total and the ring token count:")
    print("  curl -s localhost:3100/metrics | grep ring_member_tokens_owned")
    sys.exit(1)
PY
