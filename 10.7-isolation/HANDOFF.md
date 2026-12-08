# Task 10.7 — handoff

**For:** whoever picks this up next, and whoever reviews it.

---

## 1. What was delivered

| Artefact | Where |
|---|---|
| The dataset | `ekyc-platform-infra/scripts/seed-10.7-real-data.sql` |
| The ten checks | `ekyc-platform-infra/scripts/verify-10.7-isolation.sh` |
| This folder | `10.7-isolation/README.md`, `RESULTS.md`, `HANDOFF.md` |

**Result: 91 checks run, 0 failed, 0 skipped.** Full output in `RESULTS.md`.

---

## 2. The five defects the checks themselves had

Every one of these was a defect in the **verification script**, not in the platform.
They are listed because a check that reports a healthy boundary as broken is worse
than no check at all — it gets switched off — and because each one produced a
**false green** or a **false red** that a reader could have believed.

### 2.1 The exit code was captured in a subshell (five false REDS)

```bash
local rc=0
OUT=$( { psql ...; rc=$?; } )     # rc is ALWAYS 0
```

`OUT=$( ... )` runs its body in a **subshell**, so the `rc=$?` assignment never
reaches the caller's scope. Measured:

```
{ false; rc=$?; }            -> rc=1   (no subshell: correct)
OUT=$( { false; rc=$?; } )   -> rc=0   (subshell: the assignment is lost)
```

Every one of the five cross-schema denial checks therefore read `RC=0` for a query
the server had **refused**, and reported:

```
FAIL  ekyc_session_app can read document.documents — the module boundary is broken
      ERROR:  permission denied for schema document
```

The boundary was holding. The check was wrong.

**The fix:** the exit code travels **in the captured output**, behind a sentinel,
and is read back out:

```bash
{ psql ... ; } > "$__TMP_OUT" || rc=$?
OUT="$(cat "$__TMP_OUT")"
OUT="${OUT}
__EKYC_RC__${rc}"
RC=$(printf '%s\n' "$OUT" | grep '^__EKYC_RC__' | tail -1 | sed 's/^__EKYC_RC__//')
```

### 2.2 The merged-view assertion hardcoded one tenant's expectation (a false RED)

The CROSSJOIN check asserted tenant A's values (`11.11` / `DHK-CROSSJOIN` /
`f0a00001-…`) for **every** tenant. Tenant B legitimately has `88.88` /
`MBR-CROSSJOIN` / `f0a00002-…`, so a correct system produced a failure. The
expectation is now per-tenant.

### 2.3 The shared-reference check expected one copy everywhere (a false RED)

`SHARED-REF-0001` is planted in tenants A and B and **not** in C, because a
reference shared by all three would prove nothing about whether the count is
per-tenant. The check now takes the expected count as an argument: A=1, B=1, C=0.

### 2.4 The rate-limiter check skipped silently (a false GREEN)

`redis-cli` was not installed on the host, so the whole check was skipped — and a
**skip looks exactly like a pass** in a summary line. The preflight counted 87
checks; the check itself contributed nothing.

`redis-cli` **is** inside the Redis container, and the container's Redis is the
same instance the API uses, so the fallback is exact rather than an approximation.

### 2.5 The first fallback ran nothing at all (a false GREEN)

The Docker branch of the availability conditional was a `:` no-op, so the body of
the check never executed. The script printed the section header and **no result
lines** — and still reported "0 failed".

**The rule both of these expose: a check that ran zero assertions is not a check.**
The summary line cannot tell you which checks contributed; only the output can.

---

## 3. If you change the fixture, change the expectations with it

The dataset and the checks are coupled by design — the checks assert against
**specific values** that only exist in the fixture. If you add a tenant, extend:

- `scripts/seed-10.7-real-data.sql` — the tenant, its config version, its risk
  thresholds and weights, its sessions, its audit chain, its webhook endpoint;
- `scripts/verify-10.7-isolation.sh` — the `TENANT_*` constants, the role→table
  matrix in CHECK 1, and the per-tenant expectations in CHECK 3.

**The seed is idempotent** — it uses `ON CONFLICT DO NOTHING` and deterministic
ids derived from `md5`, and it deletes its own audit rows before re-inserting them.
Run it as many times as you like; the counts will not move.

---

## 4. Two things to be careful about

**Do not overwrite tenant A's published config version.** The dataset deliberately
leaves it alone and points tenant A's sessions at the **existing** version created
by `seed-demo-data.sql`. Replacing it would make the fixture a test of itself
rather than a test of the platform.

**Do not seed the API keys.** The script mints them through the API at check time,
using a staff JWT. A key's plaintext is only ever shown once, at creation — so a
key in a file is a key in every clone of the repository. The same reasoning applies
to the seeded staff passwords: they are the platform's own Argon2 hash of
`Sandbox#2026`, a sandbox credential, and the file says so.

---

## 5. What to do with a failure

The script exits **1** on a boundary crossing and **3** on a skip. A failure is
**a regulatory finding, not a bug** — the task prompt says so explicitly.

**Before believing a failure, check that the failure is not in the check.** Every
one of the five defects above produced a wrong answer. The pattern to look for:

- the error text says one thing and the verdict says another (`permission denied`
  next to `the module boundary is broken`) — the exit-code capture is broken;
- the failure names a tenant the assertion was written for — the expectation is
  hardcoded;
- the check printed no result lines — it did not run.

Then reproduce the check by hand:

```bash
PGPASSWORD=ekyc_local_dev psql -h localhost -U ekyc_session_app -d ekyc \
  -c "SELECT count(*) FROM document.documents;"
# ERROR:  permission denied for schema document
```

That is the boundary holding, independently of the script.

**To prove a mechanism is really enforced**, break it and watch a check go red
(D110) — for example, `ALTER TABLE document.documents DISABLE ROW LEVEL SECURITY`
and confirm CHECK 1 fails, then restore it.

---

## 6. Still open (not 10.7's to close)

| Item | Owner | Note |
|---|---|---|
| **10.5** — k6 performance | Yamin | The measured limits. 10.7 proves isolation; it measures no latency. |
| **10.9** — the pilot checklist and the post-pilot list | Yamin | The other three parts exist. |
| **8.18** — the field-review UI | Yamin | Unbuilt. |
| **F-02** — the `/internal/**` guard | **infra owner** | Not either developer's to close. |
| **Per-tenant rate-limit *values*** | — | The counters are per-tenant (CHECK 7 proves it); the *limits* are still global. |
| **Branch binding** | — | Deferred under D170. A branch-scoped reviewer sees all of their tenant's cases. |
| **Webhook delivery** | — | `DefaultWebhookEndpointSource` is a stub; the worker delivers nothing. CHECK 5 verifies the stored payloads. |
