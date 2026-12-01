#!/usr/bin/env bash
# Inspect Loki's ingester/dis distributor metrics to find why lines are dropped.
set -uo pipefail

METRICS=$(curl -s http://localhost:3100/metrics)

echo "=== distributor received vs sent ==="
printf '%s\n' "$METRICS" | grep -E '^loki_distributor_(bytes_received_total|bytes_sent_total|lines_received_total)' | head -10

echo "=== distributor lines received ==="
printf '%s\n' "$METRICS" | grep -E 'loki_distributor_lines_received_total' | head -5

echo "=== distributor requests/entries ==="
printf '%s\n' "$METRICS" | grep -E 'loki_distributor_(request_duration_seconds_count|entries|created)' | head -5

echo "=== ingester streams / lines ==="
printf '%s\n' "$METRICS" | grep -E 'loki_ingester_(streams|lines_received|chunk)' | head -12

echo "=== ingester errors ==="
printf '%s\n' "$METRICS" | grep -iE 'loki_ingester.*(error|dropped|discard)' | head -10

echo "=== distributor errors ==="
printf '%s\n' "$METRICS" | grep -iE 'loki_distributor.*(error|failed|dropped)' | head -10

echo "=== any 'lines' counters at all ==="
printf '%s\n' "$METRICS" | grep -E '^loki_.*lines' | head -15
