# Task 10.9 — the post-pilot list

**Owner:** Yamin · **Repo:** `ekyc-platform-infra` · **Date:** 08 Dec 2026

> *"The things that are legitimately not pilot blockers, written down with a reason for
> each. Stage 11 already lists some; add what this stage surfaced. A written list is fine.
> Silent deferral is not."*
> — MASTER.md §10.9

---

## 0. What this list is, and what it is not

**This list is the complete record of what was deferred past the pilot.** Every item here
carries a reason, and every item here is **genuinely not a pilot blocker** — that is, the
pilot can run safely and honestly with the item still outstanding.

**The test applied to every item:** *if the pilot started today, would this item cause
the bank to lose money, lose data, lose compliance, or lose the ability to undo
something?* If yes, it is **not** on this list — it is on `PILOT-CHECKLIST.md` as a
blocker, or in `FINDINGS.md` as an open finding.

**By that test, none of the seven findings 10.9 surfaced are post-pilot items**, and one
of the earlier gaps — the per-tenant rate limits — is. That is stated plainly here so
nobody has to infer it from the absence of a row.

| Finding | On this list? | Where it went instead |
|---|---|---|
| F-1 no prod deployment path | ❌ | **Pilot blocker** — checklist condition 2 |
| F-2 worker exports no metrics | ❌ | **Pilot blocker** — checklist condition 6 |
| F-3 no Micrometer/Kafka MBeans | ❌ | The cause of F-2 — pilot blocker |
| F-4 audit chain never verified | ❌ | **Pilot blocker** — checklist condition 8 |
| F-5 no webhooks delivered | ❌ | **Pilot blocker** — checklist condition 4 — ✅ **CLOSED 09 Dec 2026** |
| F-6 every DLT publication fails | ❌ | **Pilot blocker** — F-6 sits under the DLT condition |
| F-7 API publishes no histogram buckets | ❌ | **Pilot blocker** — checklist condition 6; see §3 |
| **10.6 F-02** `/internal/**` guard | ❌ | HIGH — **not** deferred; see §3 |
| **the per-tenant rate-limit values** | ✅ | **Here**, with a reason |

---

## 1. Stage 11's items, carried forward

These come from MASTER.md's Stage 11 table. The task says *"Stage 11 already lists some;
add what this stage surfaced."* Each row below adds **the pilot-specific consequence**,
which is the part Stage 11 does not have — because Stage 11 was written before the pilot
was in view.

**Value-ordered, not time-ordered. Not scheduled.**

| Item | Pilot-specific consequence | Owner |
|---|---|---|
| **Tenant Admin console** | During the pilot, a tenant is configured **by hand, by the platform team, per request.** The pilot bank is one tenant, so this is a low-volume, high-friction task — but it is a task that lands in the bank's onboarding week, and it is the single largest gap against PRD v1.0 §16.2. | Jahid |
| **Maker/Checker dashboard** | The pilot ships the **static pilot page**, not the full dashboard. The page covers the decisions the pilot needs; it does not cover queue analytics, bulk operations or SLA tracking. If the bank's operations lead wants the ageing report, it comes from the API, not the UI. | Yamin |
| **Platform Admin console** | Tenant onboarding, provider config and regulatory-template publication are **all done by hand during the pilot**. With one tenant and a handful of providers, that is tolerable — but it means **every provider change during the pilot is a deploy**, which is a real operational cost. | Jahid |
| **Real screening provider (PEP + sanctions)** | **The pilot screens against OSS data, not a sanctioned list.** The screening module works and the risk grades are real; what is not real is the coverage. A pilot customer who is on a PEP or sanctions list may not be caught. **This must be disclosed to the bank in writing** — see `PILOT-COMMUNICATION.md`. | Yamin |
| **Commercial OCR vendor evaluation** | The interface already supports the swap, so a commercial vendor can be evaluated **during** the pilot without a code change. OSS accuracy is adequate for a pilot, not for production. | Yamin |
| **Questionnaire builder UI** | The **definitions and answers already work**; only the authoring UI is missing. During the pilot, questionnaires are authored by the platform team directly. | Yamin |
| **NID via Election Commission** | **Externally blocked** — the interface is ready, the upstream service is not available. The pilot uses NID verification by other means. | Jahid |
| **S3 / MinIO for documents** | Documents are stored as **BYTEA in PostgreSQL** during the pilot. This is fine at pilot volume and **must not be carried to production** — see §2. | Yamin |
| **Branch CSV/Excel import** | Manual entry and JSON import both work. The pilot's branch list is small. | Yamin |
| **Trusted-device resume** | Resume is OTP-only during the pilot. The OTP path is the security-relevant one and is fully built; trusted-device resume is a UX improvement on top of it. | Yamin |
| **OpenTelemetry + Tempo** | Only if per-hop latency becomes a question. Prometheus + Loki already give the team what the daily checks need. | Jahid |
| **Iframe as a distinct integration mode** | Already dual-mode capable — the integration guide documents hosted redirect and iframe. Only the "your own UI" mode needs the bank to build a client. | Jahid |
| **K8s migration** | Only when load or operations justify it. Compose is adequate for a single-tenant pilot. | Jahid |
| **NFC / mobile app** | Native mobile project — near-zero Year 1 revenue. | — |
| **E-signature, Proof-of-Address providers** | Build projects. | — |
| **SSO** | When a client demands it. The pilot's staff sign-in is username/password with a forced password change. | Jahid |
| **Availability, DR and RTO/RTO targets** | **Define once production hosting is decided.** A pilot does not need an availability SLA, but the bank will ask — so this needs a written answer, and the honest answer is "the pilot's target is the escalation path in the operating procedure". | Both |
| **Webhook redelivery endpoint** | Dropped from PRD v1.0 §14.3; restore it. The worker **retries** automatically on a schedule (1m, 5m, 30m, 2h, 12h — five attempts), so the bank is not left without a retry; what is missing is **a manual redelivery button**. During the pilot, a redelivery request goes to the platform team by hand. | Jahid |
| **Document download endpoint** | Needed for the bank to retrieve documents. During the pilot, document retrieval is a platform-team operation. | Jahid |
| **Document format whitelist** | Which MIME types are accepted. The pilot's documents are whatever the bank sends; the types are checked, but the accepted set is not published as a formal whitelist. | Jahid |
| **Legal hold** | Named in PRD v1.0 §22 item 10, absent from v2.0. Not applicable to a pilot of this size, and the pilot's data is retained per the retention policy already in place. | Jahid |

---

## 2. What this stage surfaced, added to Stage 11

### 2.1 — Per-tenant rate-limit values are not implemented — ✅ **post-pilot, with a reason**

**What was measured.** The rate limiter reads its values from a **global** `GatewayProperties`
— `per-client-requests-per-minute: 600` — and **no per-tenant value is implemented**.
`/dashboard/v1/**` is deliberately **not** counted against per-tenant quota.

**Why it is not a pilot blocker.** The pilot has **one tenant**. A per-tenant limit and a
global limit are **the same number** when there is one tenant — the distinction only
becomes observable when a second tenant exists. 10.7 already proved the limiter is
*per-tenant-scoped* in its key and counting: tenant A's 40 requests raised **A's own
counter by 40** and **B's counter by 0**. So the mechanism is tenant-aware; only the
**per-tenant configuration** is missing.

**The reason it is still worth writing down.** The day a second tenant is onboarded —
which is the day after the pilot, if the pilot succeeds — the platform will be enforcing
one tenant's configured limit against another. **That is the day this becomes urgent.** It
is on the list so the trigger is named.

### 2.2 — The audit chain is verified only on demand, never on a schedule — ✅ **post-pilot? NO — see the note**

**This is deliberately NOT on this list.** It is finding **F-4** and a **pilot blocker**
(checklist condition 8). It appears here only so that the reader can see it was
considered and rejected as a post-pilot item.

**Why it was rejected.** The audit chain is the **one control whose entire purpose is to
be true before real customer data exists**. During the pilot, real customer PII and real
verdicts enter the chain. A chain that is never verified is a chain whose integrity is
assumed, and the platform's own alert rule for it prescribes an action
(*"Run the audit chain verification"*) that **nobody can perform**, because nothing calls
`verify()`. The gauge starts at `1` — "verified" — so it reports healthy before anything
has been checked.

**The one thing that IS post-pilot:** the chain verification currently checks the five
points — payload hash, row hash, link, gap, genesis. Adding **per-tenant** verification
reports, so a breach can be attributed to one tenant rather than "the chain", is a
refinement of the control rather than the control itself. That is post-pilot.

### 2.3 — The webhook secret store — ✅ **the pilot half is DONE; the hardening is post-pilot**

**What was measured.** `client.webhook_endpoints` stored only a **`secret_hash`**, and the
migration's own header explained why the plaintext was not there: *"the hash here is NOT
the security boundary. The boundary is the ENCRYPTED secret in the secret store, which is
what the platform signs with."*

**🟢 THE PILOT HALF IS DONE (09 Dec 2026).** **The secret store the migration referred to
now exists**: migration **V11** adds `client.webhook_endpoints.secret_ciphertext`, the
endpoint's secret encrypted at rest with AES-256-GCM under the platform master key. The
API decrypts it on the worker's internal route, and the worker signs with it. **Measured
live: the bank held the secret it was handed at endpoint creation, and accepted the
delivery** (`accepted: true`, `signature_ok: true`) — and rejected the platform-wide
signature when the fix was reverted. F-5 is closed; see `ekyc-worker` PR #36 and
`ekyc-api` PR #6.

**What is STILL post-pilot** is the *hardening* of the secret store — rotation on a
schedule, an audit of who read which secret, and moving the master key
(`EKYC_ENCRYPTION_MASTER_KEY`) into a separate keystore. The pilot has one tenant, a
handful of endpoints, and keys that are rotated by hand.

**One consequence to state plainly, because it is new:** the platform can now **recover**
an endpoint's signing secret, because it must be able to sign with it. **The bank still
never sees its secret again** after creation — but "we store it encrypted and can
decrypt it" is a different posture from "we store only a hash", and the guide and the
security review should say so. **The encryption is what protects it, so the master key's
custody is now a security property, not an operational detail.**

### 2.4 — The `client.webhook_endpoints` table is owned by the API and read by nobody in the worker — ✅ **RESOLVED — it was F-5, and it is closed**

Also **deliberately not on this list.** It was **F-5**, and a pilot blocker. It appears
here only so the reader sees it was considered.

**Why it was rejected.** The bank's system is a webhook receiver. If the platform
delivers nothing, the bank's integration does nothing, and the bank's staff see no
verdicts. The integration guide's §10 — a worked receiver in Node.js, with the signature
verification explained — describes a capability the platform does not yet have. A guide
that is more capable than the product is worse than no guide, because the bank will build
against it.

**🟢 AND NOW IT IS BUILT (09 Dec 2026).** The worker reads the tenant's endpoints through
the API's `/internal/v1/webhook-endpoints/**` route — **a route, not a grant.** The
worker still holds **no grant on the API's `client` schema**, and the route sits under
`/internal/**`, which the API already restricts by socket address. **The schema boundary
the architecture draws was preserved; only the code on both sides of it was missing.**

### 2.5 — The worker has no `micrometer-registry-jmx` and Kafka's `metrics.reporters` is empty — ✅ **post-pilot? NO — see the note**

Also **not on this list** — it is **F-3**, and it is the cause of **F-2**, which is a
pilot blocker (checklist condition 6).

**Why it was rejected.** The staff operating procedure tells the pilot's operations lead
to check three things daily that depend on worker metrics: the **DLT depth**, the
**outbox backlog**, and the **audit-chain state**. With the worker exporting nothing,
**all three checks are unperformable**. A daily checklist whose items cannot be checked
is not a daily checklist.

### 2.6 — There is no deployment path — ✅ **post-pilot? NO — see the note**

Also **not on this list** — it is **F-1**, and it is the largest pilot blocker.

**Why it was rejected.** Three checklist conditions say *"in the deployed environment"*,
and one says the rollback plan must exist and be usable. **There is no environment to
deploy to.** This is not a refinement of the pilot; it is the pilot's substrate.

---

## 3. The findings that were considered for this list and rejected

The prompt says: *"Do not defer a finding to a post-pilot list without a written reason."*
**The converse also holds — a finding that must not be a pilot blocker needs a written
reason for staying off the list.** These are the findings that were considered and
rejected, with the reason.

| Finding | Why it is not on this list |
|---|---|
| **10.6 F-02** — the `/internal/**` guard | **It is HIGH, and the prompt's rule is that a HIGH finding may only be deferred with a written reason.** *"It is high"* is not a reason; but neither is *"the api is behind a firewall"*, because the guard's own javadoc premise — that the remote address cannot be forged — **does not hold under Docker**, which is the deployed topology. The finding is not deferred; it is **open, decision-ready, and carried on the pilot checklist's action list**, with the analysis, the recommendation and a pinning test already in place (10.6's `FINDINGS.md` §6b.1). **The blast radius is now stated explicitly:** with the api published on `0.0.0.0:8080` in the pilot's topology, the `/internal/**` guard provides **no protection**, and that must be either fixed or **accepted in writing by the product owner** before the pilot starts. |
| **10.6's four `ekyc-web` findings** | Two of them are pilot blockers — a reviewer who cannot press `ESCALATE` cannot use the escalation path the operating procedure documents, and the four-eyes rule's client half is the half the reviewer touches; and a **CI pipeline red on every run** cannot be the gate that certifies the pilot build. They are **not** deferred; they are handed off in full at `10.6-scan/HANDOFF-ekyc-web-to-yamin.md` with the one open **product** question named: which of the server's six actions the pilot procedure expects a reviewer to press. |
| **10.8's native-speaker Bangla review** | Customer-facing text going to real customers, and the PR that carries it opens with *"⚠️ Native-speaker review has NOT happened"*. It needs a **person**, not a commit. Not deferred — it is checklist condition 10. |
| **F-04** — the audit chain is never verified | See §2.2. **✅ CLOSED 09 Dec 2026** — `ekyc-worker` PR #35, merged as `5afd4ea`; the alert was observed firing against a tampered row and observed clearing. |
| **F-05** — the worker delivers no webhooks | See §2.4. **Still open** — a cross-repo architecture decision, not a patch. |
| **F-06** — every DLT publication fails | The DLT is the platform's last line of defence. If a message that has exhausted its retries cannot be written to the DLT, it is **lost**, and the staff procedure's DLT section would instruct an operator to read a payload that was never written. The fix is **one line** and is **proved** (D110, both directions). **✅ CLOSED 09 Dec 2026** — `ekyc-worker` PR #34, merged as `48ef401`; confirmed live: the worker's log reads *"message dead-lettered to audit.event.dlt: key=d110-verify-0001"*, and the payload reads back out of the Kafka topic. |
| **F-07** — the API publishes no histogram buckets, so its p95-latency alert can never fire | **It is a one-block configuration change and it disables the platform's only latency alarm.** The API's `http_server_requests` timer publishes a *summary* (`_count`, `_sum`, `_max`) and **no `_bucket`**, so `histogram_quantile(0.95, ...)` over buckets that do not exist returns nothing. **The fix is `management.metrics.distribution.percentiles-histogram.http.server.requests: true`** — and it belongs in `ekyc-api`, which this task may read but never push to, so it was **handed off in `FINDINGS.md` F-7 with the exact YAML**. **It was not deferred, because an alert that cannot fire is worse than no alert: it teaches the operator the platform is quiet.** It was carried on the pilot checklist's action list, as item 7. **Found on 08 Dec 2026 while re-measuring the alert count — it was not in the first draft of this list, and the earlier draft's "four alerts cannot fire" was wrong.** **✅ CLOSED 09 Dec 2026** — `ekyc-api` @ `59bcde4`; measured live: **138 bucket series**, and `ekyc:http_latency_p95:rate5m` returns **2 series**, so `ApiLatencyHigh` can fire. |
| **F-01 / F-02 / F-03** | See §2.5 and §2.6. **F-02 and F-03 ✅ CLOSED 09 Dec 2026** — `ekyc-worker` PR #34, merged as `48ef401`. **F-01 is still open** — it is a decision, not a patch. |

---

## 4. The rule for when an item comes off this list

**An item on this list is not scheduled, and that is not the same as never.** The
triggers below are written down so that "we will get to it" is not the whole plan.

| Item | Trigger to move it up |
|---|---|
| Per-tenant rate-limit values (§2.1) | **A second tenant is onboarded.** The day the pilot succeeds, this becomes urgent. |
| Real screening provider | A customer whose status depends on a PEP or sanctions hit. |
| Commercial OCR | The pilot's OSS accuracy proves insufficient for the bank's acceptance criteria. |
| S3 / MinIO for documents | **Any move beyond a pilot** — BYTEA does not go to production. |
| Availability / DR / RTO | Production hosting is decided. |
| Document download endpoint | The bank asks to retrieve documents itself rather than through the platform team. |
| Webhook redelivery endpoint | A delivery fails all five retries and the bank asks for a manual replay. |
| Tenant / Platform Admin consoles | A second tenant is onboarded, or the pilot's onboarding takes more than a working day. |
| Legal hold | A regulatory request arrives that needs it. |
| SSO | The bank requires it as a procurement condition. |

**Anything not on this list and not on the pilot checklist is a bug in this task's
bookkeeping.** Every finding is in exactly one of the two documents.

---

## 5. Related documents

| File | What it is |
|---|---|
| `PILOT-CHECKLIST.md` | The ten conditions, each measured. |
| `FINDINGS.md` | The seven findings, each with evidence, status and fix. |
| `POST-PILOT-LIST.md` | **This document.** |
| `STAFF-OPERATIONS.md` | The operating procedure. |
| `PILOT-COMMUNICATION.md` | What the bank is told. |
| `WORKER-HANDOFF.md` | The `ekyc-worker` fixes, with the proofs. |
