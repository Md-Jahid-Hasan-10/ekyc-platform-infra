#!/usr/bin/env bash
#
# kafka/03-kafka-topics.sh
#
# Creates every Kafka topic the platform uses, plus a dead-letter topic for
# each one.
#
# NAMING CONTRACT — do not "simplify" these names:
#
#   * A topic is `<domain>.<event>`. The domain is the schema that owns the
#     data; the event is what happened.
#   * A dead-letter topic is `<original-topic>.dlt` — i.e. it is derived from
#     the topic that failed, NOT one global DLT. The worker's
#     DeadLetterPublishingRecoverer (task 5.6) derives the target from the
#     failed record's own topic, so `document.uploaded` fails into
#     `document.uploaded.dlt`. One global DLT topic would break that and
#     destroy the per-domain diagnosis.
#
# This script is idempotent: it checks whether a topic exists before creating
# it, so it can be re-run safely against an existing broker. It exits non-zero
# if any topic fails to create.
#
# Run order matters (MASTER.md §7): this runs AFTER the Compose stack is up
# and AFTER Postgres has applied init/01-schemas.sql. It does not depend on
# the schemas, but the workers do depend on both.
#
# WHERE THIS SCRIPT LIVES
#
# It is deliberately NOT in init/. That directory is Postgres's
# docker-entrypoint-initdb.d mount, and Postgres runs every executable in it
# on first boot. A Kafka script there is run by Postgres, fails (the Kafka
# CLI is not in the Postgres image) and takes the whole database down with
# it. Kafka topics live under kafka/ and run in the kafka-init service.

set -euo pipefail

BOOTSTRAP_SERVER="${KAFKA_BOOTSTRAP_SERVERS:-kafka:9092}"
KAFKA_HOME="${KAFKA_HOME:-/opt/kafka}"
TOPICS_SH="${KAFKA_HOME}/bin/kafka-topics.sh"
PARTITIONS="${KAFKA_TOPIC_PARTITIONS:-3}"
REPLICATION_FACTOR="${KAFKA_TOPIC_REPLICATION_FACTOR:-1}"
MAX_WAIT_SECONDS="${KAFKA_WAIT_SECONDS:-120}"

# The full topic list. One entry per event, per MASTER.md task 1.4.
#
# `audit` carries the audit trail itself. `branch` emits no events today --
# the branch module is polled and server-populated -- so it has no topic of
# its own. `auth` and `client` are API-side schemas whose events are
# published by the API's outbox writer.
#
# There is NO `shared.*` topic, and that is deliberate. The `shared` schema
# holds the outbox and the consumer-dedup table -- it is the mechanism, not
# a domain. Every event published through it carries its OWN eventType, and
# that eventType names the topic it goes to (HLD 6.2/6.3: the outbox row's
# eventType is `<domain>.<event>`, and the publisher sends it to that topic).
# A `shared.event` topic would have no producer writing to it and no consumer
# reading from it, and it would add a name to the platform's public contract
# that nothing in MASTER.md, HLD.md or the task breakdown mentions. The spec
# for this task lists 17 topics; this script creates exactly those 17.
ALL_TOPICS=(
  # -- audit --
  "audit.event"
  # -- document --
  "document.uploaded"
  "document.quality_checked"
  # -- ocr --
  "ocr.completed"
  # -- face --
  "face.liveness_completed"
  "face.match_completed"
  # -- screening --
  "screening.completed"
  # -- risk --
  "risk.evaluated"
  # -- notification --
  "notification.sent"
  # -- webhook --
  "webhook.delivery_attempted"
  "webhook.delivery_failed"
  # -- session --
  "session.created"
  "session.step_completed"
  "session.submitted"
  "session.abandoned"
  # -- workflow --
  "workflow.application_created"
  "workflow.verdict_final"
)

log() { printf '[kafka-topics] %s\n' "$*" >&2; }
fail() { printf '[kafka-topics] ERROR: %s\n' "$*" >&2; exit 1; }

command -v "${TOPICS_SH}" >/dev/null 2>&1 || [ -x "${TOPICS_SH}" ] \
  || fail "kafka-topics.sh not found at ${TOPICS_SH}"

# ---------------------------------------------------------------------------
# Wait for the broker to accept requests.
#
# The Kafka container's healthcheck proves the broker is up, but this script
# may be run independently of compose, so it waits for the broker itself.
# The advertised listener must be reachable from HERE, not only from inside
# the compose network -- that is decision D21.
# ---------------------------------------------------------------------------
log "waiting for Kafka at ${BOOTSTRAP_SERVER} (max ${MAX_WAIT_SECONDS}s)"
deadline=$(( $(date +%s) + MAX_WAIT_SECONDS ))
until "${TOPICS_SH}" --bootstrap-server "${BOOTSTRAP_SERVER}" --list >/dev/null 2>&1; do
  if [ "$(date +%s)" -ge "${deadline}" ]; then
    fail "Kafka did not become ready at ${BOOTSTRAP_SERVER} within ${MAX_WAIT_SECONDS}s"
  fi
  sleep 3
done
log "Kafka is ready"

# Collect the topics that already exist, so the create step is idempotent.
existing="$("${TOPICS_SH}" --bootstrap-server "${BOOTSTRAP_SERVER}" --list 2>/dev/null || true)"

topic_exists() {
  printf '%s\n' "${existing}" | grep -qx "$1"
}

create_topic() {
  local topic="$1"
  local partitions="$2"
  local replication_factor="$3"

  if topic_exists "${topic}"; then
    log "skip   ${topic} (already exists)"
    return 0
  fi

  log "create ${topic} (partitions=${partitions}, rf=${replication_factor})"
  if ! "${TOPICS_SH}" \
        --bootstrap-server "${BOOTSTRAP_SERVER}" \
        --create \
        --topic "${topic}" \
        --partitions "${partitions}" \
        --replication-factor "${replication_factor}" \
        --if-not-exists >/dev/null 2>&1; then
    fail "failed to create topic ${topic}"
  fi
  created=$((created + 1))
}

created=0
failed=0

for topic in "${ALL_TOPICS[@]}"; do
  create_topic "${topic}" "${PARTITIONS}" "${REPLICATION_FACTOR}" || failed=$((failed + 1))
  # The dead-letter topic for this topic, with the same configuration.
  create_topic "${topic}.dlt" "${PARTITIONS}" "${REPLICATION_FACTOR}" || failed=$((failed + 1))
done

# ---------------------------------------------------------------------------
# Verify. Do not report success without re-reading the broker -- a script
# that says "created 40 topics" while the broker has 39 is worse than one
# that fails.
# ---------------------------------------------------------------------------
final_list="$("${TOPICS_SH}" --bootstrap-server "${BOOTSTRAP_SERVER}" --list 2>/dev/null || true)"
missing=0
for topic in "${ALL_TOPICS[@]}"; do
  for t in "${topic}" "${topic}.dlt"; do
    if ! printf '%s\n' "${final_list}" | grep -qx "${t}"; then
      log "MISSING ${t}"
      missing=$((missing + 1))
    fi
  done
done

expected=$(( ${#ALL_TOPICS[@]} * 2 ))
actual="$(printf '%s\n' "${final_list}" | grep -c . || true)"

if [ "${missing}" -ne 0 ]; then
  fail "${missing} expected topic(s) missing from the broker"
fi

log "done: ${expected} expected topics (${#ALL_TOPICS[@]} + ${#ALL_TOPICS[@]} dlt), ${created} created, ${actual} present on the broker"

if [ "${failed}" -ne 0 ]; then
  fail "${failed} topic creation(s) failed"
fi
