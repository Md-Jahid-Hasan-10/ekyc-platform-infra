#!/usr/bin/env bash
# Verify Grafana's datasources are provisioned and that each one actually works.
set -uo pipefail

echo "=== provisioned datasources ==="
curl -s http://localhost:3000/api/datasources -o /tmp/ds.json
python3 - <<'PY'
import json
d = json.load(open('/tmp/ds.json'))
for ds in d:
    print(f"name={ds['name']} type={ds['type']} url={ds['url']} isDefault={ds['isDefault']} uid={ds['uid']}")
print(f"total={len(d)}")
PY

echo
echo "=== Prometheus datasource health (proves it can actually reach Prometheus) ==="
curl -s "http://localhost:3000/api/datasources/uid/ekyc-prometheus/health" -o /tmp/prom_health.json
python3 - <<'PY'
import json
try:
    d = json.load(open('/tmp/prom_health.json'))
    print(f"status={d.get('status')} message={d.get('message')}")
except Exception as e:
    print('could not parse:', e, open('/tmp/prom_health.json').read()[:300])
PY

echo
echo "=== Loki datasource health ==="
curl -s "http://localhost:3000/api/datasources/uid/ekyc-loki/health" -o /tmp/loki_health.json
python3 - <<'PY'
import json
try:
    d = json.load(open('/tmp/loki_health.json'))
    print(f"status={d.get('status')} message={d.get('message')}")
except Exception as e:
    print('could not parse:', e, open('/tmp/loki_health.json').read()[:300])
PY

echo
echo "=== Prometheus config loaded correctly (targets) ==="
curl -s http://localhost:9090/api/v1/targets -o /tmp/targets.json
python3 - <<'PY'
import json
d = json.load(open('/tmp/targets.json'))
for t in d.get('data', {}).get('activeTargets', []):
    print(f"job={t['labels'].get('job')} url={t['scrapeUrl']} health={t['health']}")
PY

echo
echo "=== Loki ready? ==="
curl -s -o /dev/null -w "loki-ready: %{http_code}\n" http://localhost:3100/ready
curl -s -o /dev/null -w "loki-config-valid: %{http_code}\n" http://localhost:3100/config
