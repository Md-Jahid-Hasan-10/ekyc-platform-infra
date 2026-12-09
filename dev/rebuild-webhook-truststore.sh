#!/usr/bin/env bash
# Rebuilds the DEV webhook receiver's certificate and the JDK trust store that
# trusts it.
#
# WHY THIS EXISTS
# ---------------
# The webhook consumer's HTTP client is a plain `HttpClient` with the JDK's default
# trust store. A bank endpoint whose certificate is signed by a public CA works. A
# LOCAL receiver with a self-signed certificate does not — the delivery is rejected
# and recorded as a transport failure.
#
# So the certificate is imported into a COPY of the JDK's trust store, and that copy
# is mounted over the real one by the `worker` service in `docker-compose.override.yml`.
#
# This is deliberately NOT a trust-all. The worker still refuses every other
# untrusted certificate, and the production stack is untouched.
#
# WHAT IT CHANGES
# ---------------
#   dev/webhook-truststore/cacerts         — the JDK trust store with the receiver's CA
#   dev/webhook-truststore/receiver-cert.pem — the receiver's certificate
#   dev/webhook-truststore/receiver-key.pem  — the receiver's private key
#
# All three are dev artefacts and are gitignored.
#
# IT DOES NOT TOUCH THE RECEIVER'S DELIVERY RECORD, which lives in
# `dev/webhook-receiver/data/` — the evidence of what the bank was told. A
# rebuild must not destroy the record of the last run.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OUT="$HERE/webhook-truststore"

mkdir -p "$OUT"

echo "Generating the receiver's self-signed certificate..."
openssl req -x509 -newkey rsa:2048 \
  -keyout "$OUT/receiver-key.pem" \
  -out "$OUT/receiver-cert.pem" \
  -days 365 -nodes \
  -subj "/CN=webhook-receiver" 2>/dev/null

# The trust store is a COPY of the JDK's, with the receiver's certificate added.
# A copy rather than a modification: the JDK's file is owned by the image, and
# editing it in place would make the change unreproducible.
echo "Copying the JDK trust store..."
# The trust store's location differs between the Alpine container the worker
# runs in (`/opt/java/openjdk/...`) and a Debian/Ubuntu host (`/usr/lib/jvm/...`,
# which is usually a symlink into /etc/ssl/certs/java). So the candidates are
# tried in order and the first one that exists wins. `JDK_CACERTS` overrides
# them all.
JDK_CACERTS="${JDK_CACERTS:-}"
if [ -z "$JDK_CACERTS" ]; then
  for candidate in \
      /opt/java/openjdk/lib/security/cacerts \
      /usr/lib/jvm/java-21-openjdk-amd64/lib/security/cacerts \
      /usr/lib/jvm/default-java/lib/security/cacerts; do
    if [ -f "$candidate" ]; then
      JDK_CACERTS="$candidate"
      break
    fi
  done
fi
if [ -z "$JDK_CACERTS" ] || [ ! -f "$JDK_CACERTS" ]; then
  echo "The JDK trust store was not found at $JDK_CACERTS." >&2
  echo "Set JDK_CACERTS to point at it, or run this inside the worker image:" >&2
  echo '  docker run --rm -v "$PWD/dev/webhook-truststore:/out" \' >&2
  echo '    eclipse-temurin:21-jdk-alpine sh -c \' >&2
  echo '      "cp /opt/java/openjdk/lib/security/cacerts /out/cacerts && \' >&2
  echo '       keytool -importcert -noprompt -trustcacerts -alias webhook-receiver \' >&2
  echo '         -file /out/receiver-cert.pem -keystore /out/cacerts -storepass changeit"' >&2
  exit 1
fi
cp "$JDK_CACERTS" "$OUT/cacerts"

echo "Importing the receiver's certificate..."
keytool -importcert -noprompt -trustcacerts \
  -alias webhook-receiver \
  -file "$OUT/receiver-cert.pem" \
  -keystore "$OUT/cacerts" \
  -storepass changeit

echo
echo "Done. Restart the worker for the new trust store to take effect, and the"
echo "receiver for the new certificate:"
echo "  docker compose --profile dev up -d --force-recreate worker webhook-receiver"
