#!/usr/bin/env python3
"""
Redacts the live credentials out of a run's artefacts, so a measurement can be
committed as evidence without becoming a credential leak.

WHY THIS EXISTS
===============
k6's `handleSummary` receives the whole summary object, and `data.setup_data` is
the value the suite's `setup()` returned — which is the credential pool:
tenants with their API keys, sessions with their session tokens. k6 writes
`setup_data` into the summary VERBATIM, so every `perf-summary.json` this
suite produces carries three live API keys and a few hundred live session
tokens.

`perf/tenants.json` has the same problem and is handled differently: it is
ignored outright (it IS the credential file — the summary files merely
COPY it).

The summary files are different. They are the EVIDENCE. The report
(`../KNOWN-LIMITS.md`) quotes p50/p95 numbers out of them and points a
reviewer at `runs/limit-bound/`, so they are worth committing — but not with
the credentials in them.

WHAT IT REDACTS
===============
- `setup_data.tenants[].apiKey`
- `setup_data.sessions[].sessionToken`
- the same two fields anywhere else they appear in the JSON

Each secret is replaced with `"<redacted>"`. It is NOT replaced with a hash:
a hash of a 43-character API key is trivially brute-forceable against the
API's own `sha256` check, and a hash that still uniquely identifies the key
has no business in a public repository either.

The `clientId` and `sessionId` values are NOT redacted. They are UUIDs that
identify a tenant and a session within a throwaway local seed; they carry no
authority on their own, and redacting them would make the artefacts useless
for the purpose they are kept for.

WHAT IT DOES NOT DO
===================
It does not redact the MEASUREMENTS. `metrics` is left exactly as k6 wrote
it, because that is the thing the report is about. A redacted artefact that
also lost its numbers would be evidence of nothing.

USAGE
=====
    python3 redact_secrets.py perf/runs              # a whole tree
    python3 redact_secrets.py perf/runs/limit-bound  # one run
    python3 redact_secrets.py perf/perf-summary.json # one file

It is idempotent: redacting an already-redacted file is a no-op.
"""

import json
import os
import sys

REDACTED = "<redacted>"

# The fields that carry authority. Matched at ANY depth, because a future
# change to the suite could put the credential pool somewhere else in the
# summary, and a redactor that only knows one path is a redactor that
# silently stops working the day the shape changes.
SECRET_FIELDS = {"apikey", "sessiontoken"}


def redact(node):
    """Redacts the secret fields anywhere in a JSON structure, in place."""
    if isinstance(node, dict):
        for key, value in node.items():
            if key.lower() in SECRET_FIELDS:
                node[key] = REDACTED
            else:
                redact(value)
    elif isinstance(node, list):
        for item in node:
            redact(item)
    return node


def redact_file(path):
    """Redacts one JSON file. Returns True if it changed anything."""
    with open(path, "r", encoding="utf-8") as handle:
        original = handle.read()

    try:
        parsed = json.loads(original)
    except json.JSONDecodeError:
        # Not a JSON file. Not an error — the artefacts include plain text
        # (`pools.txt`, `config.txt`) and those are left alone.
        return False

    redacted = redact(parsed)
    serialised = json.dumps(redacted, indent=2, sort_keys=True) + "\n"

    if serialised == original:
        return False

    with open(path, "w", encoding="utf-8") as handle:
        handle.write(serialised)
    return True


def collect(target):
    """Yields the JSON files under a target path."""
    if os.path.isfile(target):
        yield target
        return

    for root, _dirs, files in os.walk(target):
        for name in files:
            if name.endswith(".json"):
                yield os.path.join(root, name)


def main(argv):
    if len(argv) < 2:
        print(__doc__.strip())
        print("\nUsage: redact_secrets.py <path> [<path> ...]")
        return 2

    changed = []
    for target in argv[1:]:
        if not os.path.exists(target):
            print(f"redact_secrets: no such path: {target}", file=sys.stderr)
            return 1

        for path in collect(target):
            if redact_file(path):
                changed.append(path)

    if not changed:
        print("redact_secrets: nothing to redact — every file was already clean.")
    else:
        print(f"redact_secrets: redacted {len(changed)} file(s):")
        for path in changed:
            print(f"  {path}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
