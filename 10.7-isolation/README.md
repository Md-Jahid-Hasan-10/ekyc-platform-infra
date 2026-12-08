# Task 10.7 — Multi-tenant isolation, re-verified with real data

**Owner:** Yamin · **Repo:** `ekyc-platform-infra` · **Date:** 08 Dec 2026

> *"The Stage 3 proof (task 3.6) used synthetic fixtures. This task re-runs the same
> checks with real customer data, real documents and real volumes, because synthetic
> data has no PII, no volume and no pathological values."*
> — MASTER.md §10.7

**Result: 91 checks run, 0 failed, 0 skipped.**

Multi-tenant isolation holds against a database that contains real customer data, real
volume, adversarial values and three tenants with genuinely different configurations.

---

## 1. What is here

| File | What it is |
|---|---|
| `scripts/seed-10.7-real-data.sql` | The dataset. Three tenants, ~880 lines, idempotent. |
| `scripts/verify-10.7-isolation.sh` | The ten checks. ~950 lines, exit-coded. |
| `RESULTS.md` | Every check, every result, measured. |
| `HANDOFF.md` | What this does and does not prove, and what a reader should run. |

---

## 2. How to run it

### 2.1 The stack must be up

```bash
cd ~/Projects/eKYC/ekyc-platform-infra
docker compose --profile dev up -d
docker compose --profile dev ps          # every row must say Up
```

### 2.2 Load the dataset

```bash
cd ~/Projects/eKYC/ekyc-platform-infra
docker exec -i ekyc-postgres psql -U ek_admin -d ekyc \
  < scripts/seed-10.7-real-data.sql
```

The script is **idempotent** — running it twice leaves the row counts exactly as they
were. It prints what actually landed, measured from the database rather than asserted
by the script.

### 2.3 Run the checks

```bash
cd ~/Projects/eKYC/ekyc-platform-infra
./scripts/verify-10.7-isolation.sh
```

**Exit codes:**

| Code | Meaning |
|---|---|
| `0` | Every check that ran passed, and every check ran. |
| `1` | **A tenant boundary was crossed.** A regulatory finding, not a bug. |
| `2` | The checks could not run (stack down, database unreachable). |
| `3` | A check was skipped. **A skip is not a pass.** |

---

## 3. The three tenants

The point of a three-tenant dataset is that the tenants must be **genuinely
different** — otherwise "isolation holds" is a statement about a fixture that
happens to have nothing to tell.

| | A | B | C |
|---|---|---|---|
| **Name** | Demo Bank (sandbox) | Meghna Bank PLC | Chal Pay Fintech |
| **Client UUID** | `8f2a1b3c-4d5e-4f60-8a7b-9c0d1e2f3a4b` | `b1c2d3e4-5f60-4718-8293-a4b5c6d7e8f9` | `c9e8d7c6-b5a4-4392-8170-6f5e4d3c2b1a` |
| **Environment** | SANDBOX | **PRODUCTION** | SANDBOX |
| **Sessions** | 41 + real | 41 | 43 |
| **Risk appetite** | medium | **tight** | **lax** |
| **MEDIUM band starts at** | 30.00 | 20.00 | 50.00 |
| **SANCTIONS_HIT weight** | 0.6000 | 0.7500 | 0.3000 |
| **Branch codes** | `DHK-*` | `MBR-*` | `CHP-*` |

**Tenant A is the platform's own demo tenant.** The dataset does not replace its
configuration — its sessions point at the **existing published config version** that
`seed-demo-data.sql` created. A fixture that overwrites the platform's own
configuration would stop being a test of the platform and become a test of the
fixture.

**Tenants B and C carry staff users** (`admin@meghna-bank.example`,
`admin@chalpay.example`, both `Sandbox#2026`) so that the rate-limiter check can
drive real traffic as a real credential for each tenant. Without a second
credential the only claim available is the structural one — that the key names the
tenant — and a weaker claim presented as a pass is a lie.

---

## 4. The pathological rows

Real data has no volume and no weird values. Synthetic data has the opposite
problem: it is clean by construction. So the dataset plants rows that a hand-written
fixture never would:

| Reference | Why it is there |
|---|---|
| `CROSSJOIN-REF-77` | The same customer reference in **two tenants**. If the merged view joined on the reference instead of on the tenant, tenant A's row would carry tenant B's application. |
| `SHARED-REF-0001` | In tenants A and B, **not** in C. A reference that exists in two tenants and must be counted separately by each. |
| `MB-99-99999999` | A reference that looks like tenant B's but belongs to tenant A — a **lookalike**. The scan must not be fooled by a prefix. |
| `PADDED-REF-11` | Leading and trailing whitespace. |
| `QUOTE'REF"BACK\SLASH` | Quotes and a backslash — a payload-scanner injection attempt. |
| `গ্রাহক-বাংলা-০১` | Bengali script and Bengali digits. |
| 200 × `L` | A 200-character reference. |
| `NEWLINE\nREF` | A newline inside the value. |
| *(empty)* | A null reference. |
| `CP-NOPII` | No phone and no email at all. |
| `CP-EMPTYPHONE` | An empty phone, a present email. |
| `CP-NULLEMAIL` | A present phone, a null email. |
| `MB-00-00000020` | A reference with no hash — the case that would break a `hash(reference)` dedup. |

**The trap row** is the strongest of these. A webhook payload in tenant A holds the
literal string `MB-01-00000001` — **tenant B's** customer reference. The check is
two-sided, because a check that only asks "does any visible payload mention a
foreign reference?" would be satisfied by the trap itself:

- the payload scan must find **no** foreign reference in what tenant A can see;
- and it must find tenant A's **own** trap row — proving the scanner is actually
  reading payloads rather than returning a constant.

---

## 5. The ten checks

Each maps to a bullet in the task prompt.

| # | Check | The question it answers | Task |
|---|---|---|---|
| 1 | Tenant isolation on the raw tables | Can tenant A see tenant B's rows? | 3.6 |
| 2 | Cross-schema denial | Can the session module read the document module? | 3.8 |
| 3 | The merged view | Can a tenant see another tenant's records through the sanctioned cross-schema exception? | 9.8 |
| 4 | The audit read projection | Can a tenant read another tenant's decision trail? | 5.13 |
| 5 | Webhook payloads | Does a webhook to tenant A ever carry tenant B's data? | — |
| 6 | Notification templates | Same question for customer notifications. | — |
| 7 | The rate limiter | Can one tenant exhaust another's quota? | — |
| 8 | The risk module | Are the weights and thresholds genuinely per-tenant? | — |
| 9 | Cross-schema under concurrent load | Does a boundary break that only appears under concurrency? | — |
| 10 | Fail-closed | With no tenant context, does a role see zero rows or everything? | — |

### 5.1 The three forms of proof

Every check uses at least two forms, because one form proves too little:

- **The negative** — tenant A sees no foreign rows.
- **The positive control** — tenant A *does* see its own rows. Without this, a check
  that returned zero because the role was broken, the table was empty or the
  connection failed would pass. The positive control is what makes the negative
  mean something.
- **The structural check** — the object itself has the property. The counter key
  names the tenant; the two tenants' risk thresholds differ; the audit hash chain
  is contiguous.

### 5.2 The audit hash chain (CHECK 4)

The strong form of the audit check. Each tenant's audit rows form a hash chain:
every row's `event_hash` is derived from the previous row's, and the first row's
`previous_hash` is a genesis marker.

**The chain contiguity check proves more than "no foreign rows".** If two tenants'
chains were interleaved in the visible set, the chain would still contain each
tenant's rows but the links would not follow. Measured per tenant: **1 genesis row,
0 broken links.** A tenant that could see a foreign row would break its own chain —
so the chain is a *self-verifying* fingerprint of the visible set, not just a row
count.

### 5.3 The concurrency check (CHECK 9)

12 concurrent readers × 40 iterations against the merged view, each with a different
tenant's context. A boundary that only opens under concurrency — a connection
pool handing a tenant's context to the next borrower, a `set_config` leaking
across a reused connection — would show here and nowhere else.

---

## 6. What was found

**No tenant boundary was crossed.** Every check passed on the first run *after the
checks themselves were corrected* — and the corrections were all defects in the
checks, not in the platform. They are recorded because a verification script that
reports a boundary as broken when it is holding is worse than no script: it gets
switched off.

| Defect in the script | How it was found | What it taught |
|---|---|---|
| The exit code was captured inside a command substitution, so it always read `0`. Every denial check reported **"the module boundary is broken"** for boundaries that were holding. | The error text said `permission denied for schema document` while the check said FAIL. | `OUT=$( ... )` is a **subshell** — a variable assigned inside it never reaches the caller. Measured: `{ false; rc=$?; }` → `rc=1`; `OUT=$( { false; rc=$?; } )` → `rc=0`. The exit code now travels **in the captured output**, behind a sentinel. |
| The merged-view assertion hardcoded tenant A's expected values, so tenant B's **correct** CROSSJOIN row was reported as carrying a foreign application. | Ran it, saw a correct system produce a failure. | A check that fails on correct behaviour is a check that gets switched off. The expectation is now **per-tenant**. |
| The shared-reference check expected 1 copy for every tenant, but the reference was only planted in A and B. | Same. | Same. |
| `redis-cli` was not installed on the host, so the whole rate-limiter check **skipped** — silently, having asserted nothing. | The summary said "0 failed" and CHECK 7 had printed no result lines. | **A check that ran zero assertions is not a check.** `redis-cli` exists inside the Redis container, so the script now reads through it. |
| The first attempt at that fallback printed the section header and **no results** — the Docker branch of the conditional was a `:` no-op, so the body never ran. | The run reported 87 checks with CHECK 7 contributing none. | Same rule, one layer down. A branch that runs nothing must not be silent. |

The last two are the ones worth carrying forward: **a skip and an empty pass look
identical in a summary line**, and only reading the script's own output — not its
exit code — told the truth.

---

## 7. What this does and does not prove

**It proves**, against a live database with real rows in it:

- no role can read another tenant's rows on any of the eight tenant tables;
- the module boundaries are **denied**, not merely unenforced — the error is
  `permission denied for schema`, and the check distinguishes that from
  `does not exist` (a boundary that is *absent* rather than *enforced*);
- the sanctioned cross-schema exceptions — the merged view, the audit projection —
  are still RLS-filtered;
- the audit trails are contiguous and unhijacked;
- webhook payloads carry no foreign reference, and the scan can actually detect one;
- notification preferences, logs and recipients do not cross;
- one tenant's traffic does not charge another's quota, measured in Redis;
- the risk configuration is genuinely per-tenant;
- the boundaries hold under concurrent load;
- the platform **fails closed**: a connection with no tenant context reads zero rows,
  and so does a connection whose tenant transaction has committed.

**It does not prove:**

- anything about the **rate limiter's per-tenant quota values** — `/dashboard/v1/**`
  is deliberately not counted, and the per-tenant *limits* are not implemented
  (only the global `GatewayProperties`). The check proves the counters are
  separate; it does not prove a quota exists to exhaust.
- anything about **branches** — branch binding is deferred (D170), and a
  branch-scoped reviewer sees all of their tenant's cases. The tenant boundary is
  unaffected; this is a staffing fact, not a leak, and 10.7 does not change it.
- anything about **webhook delivery** — `DefaultWebhookEndpointSource` is a stub, so
  the worker delivers no webhooks today. CHECK 5 verifies the **stored payloads**,
  which is what the task asks.
- anything about the **worker's** schemas in production — CHECK 2 verifies the
  denials that exist today.

---

## 8. Related

- **D177** — the decision-log entry for this task.
- **Task 3.6 / 3.7 / 3.8** — the synthetic-fixture isolation proofs this re-runs.
- **Task 9.8 / 5.13** — the merged view and the audit projection.
- **D170** — branch binding, deferred and named.
- **D88** — an applied migration is immutable; corrections are forward-only.
