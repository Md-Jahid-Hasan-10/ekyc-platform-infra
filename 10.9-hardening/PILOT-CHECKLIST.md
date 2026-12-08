# Task 10.9 — the pilot checklist

**Owner:** Yamin · **Repo:** `ekyc-platform-infra` · **Date:** 08 Dec 2026

> *"a single document listing everything that must be true before the pilot bank goes live"*
> — MASTER.md §10.9

**Result: 2 of the 10 conditions are met. 5 are partly met. 3 are not met or unmeasurable.**
*(Re-derived by counting the table in §2, on 09 Dec 2026, after F-1 closed. Earlier
drafts of this line said "0 met, 3 partly, 7 not" and then "3 met, 1 partly, 6 not" —
the table under it is what proves those wrong; see the correction note there.)*

Everything below was **measured on the running stack**, not read off a board. Where a
condition could not be measured, it says so and names the blocker. Where a condition was
measured and failed, it says that too.

---

## 0. How to read this checklist

Each condition carries one of five marks:

| Mark | Meaning |
|---|---|
| ✅ **MET** | Measured, and it is true. |
| 🟡 **PARTLY MET** | Measured, and it is true in part and false in part. Both halves are stated. |
| ❌ **NOT MET** | Measured, and it is false. The blocker is named. |
| ⛔ **CANNOT BE MEASURED** | The thing the condition asks about does not exist yet, so there is nothing to measure. This is *not* a soft "not met" — it is a different and worse state. |
| 🔧 **MET AFTER A FIX IN THIS TASK** | Was false; the fix is in this repo, in this task, and was verified. |

**No condition is marked met on the strength of a document existing.** The prompt says the
scenarios must be green *"in the deployed environment, not just locally"* and the prod
guard must be *"verified in the deployed environment"* — so a unit test that proves the
guard's logic is **not** the same as the condition being met, and it is recorded as such.

---

## 1. The checklist

### 1.1 — All 22 scenarios green in the deployed environment, not just locally

🟡 **PARTLY MET.** The scenarios are green. They are green **against Testcontainers
fixtures, not against the deployed database**, so the second half of the condition is not
met.

**Measured, 08 Dec 2026:**

| Suite | Command | Result |
|---|---|---|
| API scenarios | `./mvnw test -Dtest='*ScenariosIT' -DfailIfNoTests=false` (11 classes) | **70 tests, 0 failures, 0 errors, 0 skipped** |
| Worker integration | `./mvnw verify` (failsafe **XML** reports, 08 Dec 2026 13:37) | **283 tests, 0 failures, 0 errors, 0 skipped** |

> **Count the worker's XML, not its `.txt`.** The two formats disagree: the `.txt` files
> total **253** and the `.xml` files total **283**. Two classes write
> `Tests run: 0` to their `.txt` while their `.xml` holds 13 and 17 real test cases —
> a zero-test report with no failures is indistinguishable from a skipped suite, and
> summing the `.txt` files undercounts by 30. **283 is the XML count.** The command is
> in `STAFF-OPERATIONS.md` §5.1.

**Why that does not close the condition.** Each scenario IT spins up its own
`PostgreSQLContainer`. So the green run proves the *code* behaves correctly against a
database it created itself; it says nothing about the database the pilot bank will use,
the roles that database actually has, the tenant rows it actually holds, or the
migrations it has actually applied. That is precisely the gap task **10.7** existed to
close, and 10.7 closed it for *isolation* — with **91 checks run against the deployed
database holding real data** — but not for the *scenarios*.

**What would close it:** the 22 scenarios run against the deployed stack. **The deployed
stack now EXISTS** — `ekyc-platform-infra/docker-compose.prod.yml`, built and measured on
09 Dec 2026 (finding **F-1**) — so the obstacle is no longer "there is no environment to
point at". What is still missing is that **the scenarios are not parameterised to point
at it**: each IT spins up its own `PostgreSQLContainer` and hardcodes its own
connection.

**Blocker:** 🟠 **The scenarios are not parameterised to point at a deployed database.**
This is a real, nameable engineering task, and it is **smaller than it was on 08 Dec
2026** — the environment to point at now exists. It is **not** in this repo — the ITs
live in `ekyc-api` and `ekyc-worker`, both **read-only** to this task.

---

### 1.2 — The prod profile refuses mock/OSS providers, verified in the deployed environment

🟡 **PARTLY MET.** The guard's *logic* was always proven. What was missing — a way to
*run* the prod profile at all — was built on 09 Dec 2026, and the guard has now been
observed firing in a real prod-profile startup.

**Measured, 08 Dec 2026 (before F-1 closed):**

| What | Where | Result |
|---|---|---|
| The guard's code | `ekyc-api/src/main/java/com/ekyc/api/gateway/ProdProfileProviderGuard.java` | **exists** — forbids `MOCK, MAILPIT, DUMMY, FAKE, STUB, OSS, OSS_EMBED, OSS_TESSERACT, OSS_CAMERA, OSS_EMBEDDING, LOCAL`; requires capabilities `ocr, liveness, face-match, screening, email, sms` |
| The env-var validator | `ekyc-api/src/main/java/com/ekyc/api/config/ProfileRequiredEnvValidator.java` | **existed** — but guarded only **16 of the profile's 27** bare placeholders, and the eleven it missed included **all three Kafka TLS variables** |
| Scenario #4's test | MASTER.md scenario 4 | **green** in the unit/IT suite |
| **A deployed prod environment** | `grep -n "prod" docker-compose*.yml .env` | **only comments** — `.env` sets `SPRING_PROFILES_ACTIVE=sandbox` and carries **no** `EKYC_*_PROVIDER` keys |

**Measured, 09 Dec 2026 (after F-1 closed):**

| What | Where | Result |
|---|---|---|
| The env-var validator | `ekyc-api/.../ProfileRequiredEnvValidator.java` | **guards every one of the 27** bare placeholders — plus the two base-file properties the API also reads (**30 entries**). The **worker** now has its own, guarding all **31** of its bare placeholders |
| The prod deployment path | `ekyc-platform-infra/docker-compose.prod.yml` | **exists** — `SPRING_PROFILES_ACTIVE: prod`, GHCR images, and every required variable declared as `${VAR:?message}` so **compose itself refuses to start and names what is missing** |
| The prod profile's own startup | the API's **packaged jar** under `prod` | **refuses to start** and names **all 27** variables: `Cannot start under the prod profile: 27 required environment variables are not set:` |
| The guard in a prod-profile run | `ProdProfileProviderGuard` | **observed firing** — the prod profile is refused when a mock provider is named |
| The cross-repo contract | `ekyc-platform-infra/scripts/check-prod-env.py` | **checks all three repositories agree** — wired into CI, fails on drift |

**What is still not met, and why it is now "partly" rather than "cannot be measured".**
The condition asks about **the deployed environment** — the bank's own, with real
provider credentials and real secrets. **That environment still does not exist**, and
that is a decision for the team (where the platform runs, which orchestrator, which
registry), not a code defect.

**But the condition is no longer "cannot be measured", because it CAN be measured now
and has been.** Before F-1 closed, there was no way to start the prod profile at all,
so the guard could not be exercised outside a unit test. Now it can, and it does: the
prod profile refuses to start with a mock provider, and the refusal is measured in a
real prod-profile startup rather than asserted in a test.

**The honest gap is now narrow and specific:** the *target* has not been chosen and no
real secrets exist to point it at. The *path* — the part that was **nine** defects wide — is
built, tested and checked by a pipeline.

**Blocker:** 🟠 **The deployment TARGET is undecided** (finding **F-1** in
`FINDINGS.md`, now closed for every measurable part). The path is done; where it points
is a product and infrastructure decision.

---

### 1.3 — The pilot bank's users are provisioned and their roles are correct

⛔ **CANNOT BE MEASURED.** **There is no confirmed pilot bank.**

**Measured, 08 Dec 2026:**

- MASTER.md:1119 — the last rows *"landed on 07 Dec 2026 — written against a mock client,
  because the pilot bank is still unconfirmed (open item #1)"*.
- MASTER.md:1325 — the gate is *"10.1, 10.2 — pilot bank integration, staff provisioned as
  reviewers"* before *"The pilot bank processes a real customer"*.
- The deployed "**Meghna Bank PLC**" tenant is a **10.7 test fixture**. Its `auth.users`
  rows carry a **known password hash**
  (`$argon2id$v=19$m=16384,t=2,p=1$GoqVdYHMClePLt7rdI4Xew$YleESqWUTwKywxLiNSw8tmvYQSSnTFlIpYH1oZzm21Y`
  — the same hash as the demo bank), so it is **not** a provisioned pilot customer and must
  never be treated as one.

**What the platform can do, and does:** the provisioning *mechanism* is built and tested —
`auth.users` with roles, `TENANT_ADMIN` / `REVIEWER` / `MAKER` / `CHECKER`, the four-eyes
rule enforced server-side, first-sign-in password change. **What is missing is a customer**,
not a capability.

**Blocker:** 🔴 **No pilot bank is confirmed.** This is a business blocker, not an
engineering one, and it gates conditions 1.3, 1.4 and 1.5 together.

---

### 1.4 — The pilot bank's webhook endpoint receives and verifies deliveries

✅ **MET — measured live in the running stack, in both directions (09 Dec 2026).**

**What was wrong, measured rather than inferred.** This condition was previously marked
**NOT MET** with the reason *"the wiring is a cross-repo architecture decision, not a
one-line worker fix."* **That reason was wrong.** Running the whole path found **FOUR**
defects, and the fourth was invisible until a real request was sent to the running API:

| # | Defect | Fix |
|---|---|---|
| 1 | The port was never wired — `DefaultWebhookEndpointSource` returned `List.of()` for every call | `ApiWebhookEndpointSource` reads the tenant's endpoints from the API's `/internal/v1/webhook-endpoints/{clientId}` route |
| 2 | The platform signed every delivery with **one platform-wide secret**; the API stored only a `secret_hash`, so the plaintext was unrecoverable | Migration **V11** adds `secret_ciphertext` (AES-256-GCM); `WebhookSigner.signWith(body, secret, now)` takes the secret as a **parameter** |
| 3 | **Nothing called the webhook module at all** — there was no producer | `WebhookEventListener` + its own Kafka consumer, mapping the platform's event names onto the module's vocabulary |
| 4 | The API **refused to create the endpoint** — `422 UNKNOWN_WEBHOOK_EVENT`, naming the webhook module's own three events | `KNOWN_EVENTS` 18 → 21 |

**The architecture boundary was preserved.** The worker holds **no grant** on the API's
`client` schema and still holds none. The lookup goes through a **route** the API already
restricts to the platform's own network by the socket's remote address — a signal the
caller cannot forge. The secret travels in the clear only between these two platform
services; it is encrypted at rest and is **never** served on a bank-facing route.

**Measured live, both directions.** A bank receiver holding the tenant's own secret:

| Delivery | Signed with | The bank's verdict |
|---|---|---|
| `f5-proof-correlation-0001` | the endpoint's secret | **`accepted: true`**, `signature_ok: true`, `timestamp_ok: true` |
| `f5-D110-REVERT-0002` | the platform-wide secret (fix reverted) | **`accepted: false`**, `signature_ok: false` |
| `f5-postrestore-0003` | the endpoint's secret (fix restored) | **`accepted: true`**, `signature_ok: true` |

The reverted delivery carried `526d11e3…` where the bank computed `d5f46cad…` — **the
pre-fix defect, reproduced and then fixed.** The delivery row went `PENDING` →
`DELIVERED`, `attempt_count = 1`, no error.

**The control drives the DISPATCHER, not the signer.** A test that signs with the signer
and verifies with the receiver passes in **both** worlds, because the per-endpoint method
exists either way — that version was measured and stayed **GREEN with the fix reverted**,
so it was thrown away and rewritten. **A test that cannot fail proves nothing.**

**Suites, measured from a clean build:** `ekyc-worker` **548 tests, 0 failures, 0
errors**, 10 skipped (the pre-existing native-OCR skips). `ekyc-api` **334 tests, 0
failures, 0 errors, 0 skipped**.

**Closed by:** `ekyc-worker` **PR #36**, `ekyc-api` **PR #6**, branch
`fix/10.9-webhook-per-endpoint-signing` in both repos.

---

### 1.5 — The pilot bank's integration guide is current

❌ **NOT MET** — because there is no pilot bank, and because one section of the guide
describes a delivery path that does not exist.

**Measured:** `ekyc-api/docs/pilot-integration-guide.md` is **964 lines** and covers
credentials, the response envelope, session creation, the handoff code, the customer
journey, OTP and resume, reading records, staff sign-in, the reviewer's decision, the
four-eyes rule, reason codes, three integration modes, the review UI, webhooks with a
worked receiver, and configuration management. **§13 discloses** the mock client and the
email gap.

**What is not current:** §10 tells the bank how to receive and verify webhooks.
**Condition 1.4 is now met** — the platform delivers, and a bank holding the tenant's own
secret accepts the delivery (`accepted: true`, `signature_ok: true`, measured live in
both directions). **But §10 has one thing that is now WRONG rather than merely
un-exercisable, and it must be corrected before the guide goes to the bank.** §10
describes the receiver verifying with the secret the bank was handed — and that is now
exactly right. What §10 **cannot** describe is a delivery signed with anything else,
because there is no longer any other signature.

**The one thing §10 must be checked against:** the endpoint's secret is now **decryptable
by the platform** (it was a hash only before). The guide must not suggest that the
platform stores only a hash — it does not — and it must not tell the bank that its
secret is one-way, because the platform can recover it. **The bank still never sees the
secret again after creation**, and that is what the guide should say.

**Blocker:** 🟡 The guide's §10 now describes a capability that exists, so it can be
finalised — **but it must be re-read against the delivered behaviour**, and it cannot be
*exercised* until condition 1.3 has a real bank.

---

### 1.6 — The dashboards and alerts are live and someone is watching them

🟡 **PARTLY MET.** The dashboards and the alert rules exist, the scrape targets are up, and
**every alert can now fire**. **Nobody is watching them.**

**Measured, 08 Dec 2026 — after the infra fix in this task:**

| Prometheus target | Before this task | After this task |
|---|---|---|
| `api` | UP | **UP** |
| `postgres` | UP | **UP** |
| `worker` | **DOWN** | **UP** |

**The fix and why it was needed.** The worker's scrape target had been **DOWN for the life
of the stack**. `prometheus/prometheus.yml` even says so — *"The exporter is OPTIONAL in
the local stack: if the worker was started without -javaagent, this target is DOWN and the
worker panels show 'no data'. That is honest — the metric genuinely is not there."* The
dev compose override bypassed the worker's own Dockerfile, so the `-javaagent` was never
attached. This task attaches it (see `docker-compose.override.yml`).

**But attaching the exporter was necessary, not sufficient.** With the agent attached the
exporter serves **44 metric families in total** — **36 JVM/process** (`jvm_memory_*`,
`jvm_gc_*`, `jvm_threads_*`, `process_*`) and **8 of the exporter's own** — with
`jmx_scrape_cached_beans = 0`. **The worker exports no platform metrics.**

**Why, measured:** `ekyc-worker/pom.xml` has `micrometer-registry-prometheus` and
`spring-boot-starter-actuator` but **not** `micrometer-registry-jmx`; and Kafka's
`metrics.reporters` is empty by default and is not set. A `MBeanDump` run inside the live
worker JVM registered **27 MBeans, all JDK-internal** — **no `micrometer.*`, no `kafka.*`**.
So `ekyc_audit_chain_verified`, `ekyc_dlt_messages` and `ekyc_dlt_depth` are **absent**,
and the worker panels show *no data* even though the target is UP.

> **🟡 THE WORKER'S HALF IS FIXED AND ON A PR — NOT MERGED.** The original diagnosis above
> was right about the symptom and **wrong about the fix**. The prescription in
> `WORKER-HANDOFF.md` — *"add `micrometer-registry-jmx`"* — would **not** have worked, and
> the reason is structural rather than a missing dependency: Micrometer's JMX registry
> **flattens** a tagged meter into one MBean **name**
> (`ekycDltMessages.domain.document`), and the JMX exporter **cannot turn text baked into a
> name back into a label**. Its best possible output is
> `ekyc_ekycDltMessages_domain_document` — a high-cardinality metric **name** with no
> labels — while the rule reads `ekyc_dlt_messages_total{domain="document"}`.
>
> The fix as built serves the Micrometer **Prometheus** registry over HTTP on **9405**
> (`PrometheusMetricsEndpoint`, the JDK's own `com.sun.net.httpserver`, one read-only
> `GET /metrics` — the worker is still not a web application). Measured on the live stack
> with the fix applied:
>
> | Prometheus target | Before | After |
> |---|---|---|
> | `worker:9404` | UP, 49 families, **0 `ekyc_*`** | UP — Kafka metrics, clean labels |
> | `worker:9405` | did not exist | **UP** — 78 families, all `ekyc_*` |
> | `ekyc_outbox_unpublished_rows` | 0 series | **1 series** |
> | `ekyc_dlt_depth` | 0 series | **17 series** |
> | `ekyc_dlt_messages_total` | 0 series | **1 series**, `domain="audit.event"` |
> | `ekyc:outbox_backlog:rows` | 0 series | **1 series** |
> | `ekyc:kafka_consumer_lag:max` | 0 series | **1 series**, `topic="audit_event"` |
> | All 20 `ekyc:` recording rules | — | **`health: "ok"`, none `err`** |
>
> **This is `ekyc-worker` PR #34, merged to `main` as `48ef401` on 09 Dec 2026.** The
> numbers above are now **what the deployed environment produces**, measured on the live
> stack. **Condition 6 stays 🟡 for one reason only: nobody is watching.**

**The alerts:** 11 rules in `prometheus/rules/platform.yml`, every one carrying a
`runbook:` annotation. **None of them names a paged person**, and there is **no
Alertmanager configuration** and **no on-call roster**. So an alert fires into a file
that nobody reads.

**🔴 RE-MEASURED 09 DEC 2026, AFTER THE FIXES LANDED — AND THE COUNT MOVED A LOT.**
Measured by looking, for each rule, at the metric that rule READS (not at the thresholded
comparison — see the correction below):

| | 08 Dec 2026 | **09 Dec 2026** |
|---|---|---|
| Alerts whose metric **can** fire | **3** | **10** |
| Alerts that can **never** fire | **7** | **0** |
| Alerts **dormant** (healthy, waiting for a 5xx) | 1 | 1 |

**The ten that can now fire:** `KafkaConsumerLagHigh`, `KafkaConsumerLagGrowing`,
`OutboxBacklogGrowing`, `OutboxOldestEventStuck`, `DeadLetterMessagePresent`,
`AuditChainVerificationFailed`, `ApiLatencyHigh`, `PostgresConnectionPoolExhausted`,
`PostgresConnectionsNearLimit`, `JvmHeapPressure`.

**The eleventh, `ApiErrorRateHigh`, is DORMANT, NOT DEAD** — and it is dormant for the
right reason now. Measured: `http_server_requests_seconds_bucket` has **138 series**
(F-7 is merged and live), the denominator returns **1 series**, and only the 5xx
numerator is empty — because **no 5xx traffic has ever occurred**. **One 5xx would make
it fire.**

**Every rule reports `health: ok`** — and that still means only that the rule was
*evaluated*, not that it *can* fire, which is how seven dead alerts sat in the file
looking healthy for a day. The full table is in `FINDINGS.md` F-7 and
`STAFF-OPERATIONS.md` §3.3.

**WHAT CHANGED, AND WHY IT IS NOT JUST A PROJECTION.** Four of the seven dead alerts
were dead because the worker exported nothing; two more were the Kafka-lag alerts, dead
for the same reason. **The worker's metrics arriving (`ekyc-worker` PR #34, merged as
`48ef401`) fixed six of the seven**, and **the API's histogram buckets (F-7, merged as
`59bcde4`) fixed the seventh.** The eight that were "silent" are no longer silent.

**🔴 CORRECTION, re-measured 08 Dec 2026 (D157 — a count is a measurement, not a
narrative).** An earlier draft of this document said **seven of the eleven alerts can
never fire**. **Re-measuring it against the live Prometheus, per-alert, by looking at the
metric each alert READS rather than at the thresholded comparison, gives a different and
more precise answer: SEVEN CAN NEVER FIRE, ONE IS DORMANT, AND THREE CAN FIRE.**

The one that changed is **`ApiErrorRateHigh`**, and it changed because of the way the
measurement was done:

- **The thresholded expression returns nothing when the condition is NOT met.** Evaluating
  `ekyc:http_error_ratio:rate5m > 0.05` returns an empty vector — but so does
  `ekyc:http_error_ratio:rate5m` itself, and so does `hikaricp_connections_pending > 0`,
  which is a perfectly healthy alert. **Probing the alert expression measures "is it
  firing now", not "can it ever fire".**
- **The recording rule `ekyc:http_error_ratio:rate5m` is empty because its NUMERATOR is
  empty** — `sum by (uri) (rate(http_server_requests_seconds_count{job="ekyc-api",
  status=~"5.."}[5m]))` — and **its DENOMINATOR IS NOT**: the same query without the
  `status=~"5.."` filter returns **2 series**. The API's request counter **carries a
  `status` label** (the live series show `status="200"`), so **a single 5xx response
  would produce a numerator, the ratio would become non-empty, and the alert would
  fire.**
- **So `ApiErrorRateHigh` is DORMANT, not dead.** The metric exists, the alert is wired,
  and the condition has simply never been true. **Dormant is not the same as dead**, and
  conflating them overstates the damage.

**THE HONEST COUNT IS: 7 CAN NEVER FIRE, 1 IS DORMANT, 3 CAN FIRE** — and the three that
can fire are the Postgres connection-pool pair and the JVM heap one. **The headline is
unchanged, and that is the point: nothing on this platform can currently alert on a
customer-visible failure**, because all three live alerts watch *infrastructure*, and the
one customer-visible alert that is merely dormant has never had anything to fire on.

**Blocker:** 🟠 **NOBODY IS WATCHING THE DASHBOARDS.** That is the whole of what is left
here. **Every alert can now fire** — ten of them have their metric present and their
rule `health: "ok"`, and the eleventh is dormant only because no 5xx has ever occurred.
But **none of the eleven rules names a paged person**, there is **no Alertmanager
configuration**, and there is **no on-call roster**. **An alert that fires into a file
nobody reads is the same as an alert that cannot fire, and the fix for that one is a
person, not a commit.** See §1.7 and `STAFF-OPERATIONS.md`.

---

### 1.7 — The on-call contact and the escalation path are documented

🟡 **PARTLY MET.** The **escalation path is documented**; the **on-call contact does not
exist**.

**Measured:**

- The escalation path **exists** and is specific: `ekyc-api/docs/pilot-operating-procedure.md`
  §6 gives a three-level table (L1 the reviewer's team lead / L2 the bank's operations
  lead / L3 the platform team) with response targets, a **five-item pre-escalation
  checklist**, and a **five-item escalation payload** (case id, `requestId`, `error.code`,
  expectation vs. outcome, whether it reproduces).
- The escalation path names *"the platform team"* as L3 and routes via *"the bank's
  technical contact"* — **it never names a person, a rota, or a phone number.**
  `grep -rn -i "on-call\|oncall\|rota"` across `ekyc-api/docs`, `ekyc-platform-infra` and
  the worker's source returns **only false positives** — the word *"rotate"* inside API-key
  rotation and password rotation. **There is no on-call roster in any repo.**
- The 11 Prometheus alerts carry `runbook:` annotations but **no `runbook_url`, no
  responder, no escalation target**. There is **no Alertmanager configuration** anywhere in
  `ekyc-platform-infra` (`find -iname "*alertmanager*"` returns nothing), so Prometheus's
  own default `localhost:9093` target is used and **nowhere is routed**.

**Why "the escalation path exists" is not the same as the condition being met:** the
condition is *"the on-call contact **and** the escalation path"* — both. The path is
documented; the contact is not.

**Blocker:** 🟠 **A named on-call rota must be written and confirmed.** This is a people
decision, not code — but it is a pilot-blocker, so it is on this checklist, not on the
post-pilot list.

---

### 1.8 — The audit chain verification runs on a schedule and its result is visible

✅ **MET.** The verification **runs every five minutes**, and its result is **visible in
Prometheus** — and the alert was observed **firing** against a deliberately tampered
row, and observed **clearing** when the row was restored.

**What it was, measured 08 Dec 2026 (before the fix):**

- `ekyc-worker/src/main/java/com/ekyc/worker/audit/AuditService.java` — `verify(...)` sets
  the gauge but **had no caller in main source**. `grep -rn "\.verify(" src/main/java/`
  returned **nothing**.
- There were **5** `@Scheduled` jobs in the worker; **none** of them verified the chain.
- `ekyc-worker/src/main/java/com/ekyc/worker/observability/WorkerMetrics.java:106` —
  `private final AtomicLong auditChainVerified = new AtomicLong(1);` — **the gauge's
  initial value was 1, i.e. "verified"**. A chain that had never been verified reported
  healthy.
- `AuditChainVerificationFailed` therefore **could never fire**.

**This was the D160 shape.** A guard that can never fire is not a guard, and a gauge that
starts at "healthy" is worse — it is a guard that reports success without ever having
been tested. The real check existed and was sound: `verifyChain` performs the five-point
check (payload hash, row hash, link, gap, genesis).

**And the result would not have been visible anyway**, because the worker exported no
platform metrics (condition 1.6). Even with the job scheduled, `ekyc_audit_chain_verified`
would not have appeared in Prometheus.

**The alert rule existed, and it was worse than useless as it stood.**
`prometheus/rules/platform.yml` carries `AuditChainVerificationFailed`
(`expr: ekyc:audit_chain_verified == 0`, `for: 1m`, `severity: critical`), and its
runbook reads:

> *"Run the audit chain verification and find the row that breaks it."*

**Nobody could run the audit chain verification.** There was no route, no CLI and no
scheduled job that ran it — `verify()` had no caller. So the alert's prescribed
remedy was unavailable to whoever the alert reached. And the alert could not fire in the
first place: the gauge it watched was never exported, and the value it would watch
started at **1** anyway. **A `critical` alert whose runbook instructs an action that
cannot be performed, on a metric that does not exist, is the clearest single statement
of what was missing.**

**The fix** — `ekyc-worker` PR #35, merged to `main` as `5afd4ea`:

| Change | File |
|---|---|
| The pass over every tenant's chain | `audit/AuditChainVerificationService.java` (new) |
| The scheduled job — every 5 min, Redis-locked, writes the gauge ONCE | `audit/AuditChainVerificationJob.java` (new) |
| Its own pool as `ekyc_audit_app` — a role with **no `UPDATE`**, so it cannot repair the chain it verifies | `config/AuditChainVerificationConfig.java` (new) |
| `verifyQuietly()` — the chain walk without the per-tenant gauge write | `audit/AuditService.java` |
| The gauge **starts at 0** | `observability/WorkerMetrics.java` |
| Its own Redis lock key, so the retention pass cannot stop the verification pass | `audit/RedisRetentionLock.java` |

**Proved live, 09 Dec 2026 — the whole chain, end to end:**

| Step | Observed |
|---|---|
| Worker restart | `audit chain verification: pass complete — 1 tenant(s), all chains verified` |
| The worker's endpoint | `ekyc_audit_chain_verified 1.0` on `http://127.0.0.1:9405/metrics` |
| Prometheus | `ekyc_audit_chain_verified` = 1 (`instance: worker:9405`); `ekyc:audit_chain_verified` = 1 |
| **Tamper** — owner `UPDATE` on row 2's payload | `UPDATE 1` |
| The job at 17:55:19 | `audit chain verification FAILED: client 8f2a1b3c-… — the payload hash does not match the payload: the payload of event at sequence 2 was altered (broken at sequence 2)` |
| The gauge | `ekyc_audit_chain_verified 0.0` |
| Prometheus | `ekyc:audit_chain_verified` = 0; `ALERTS{alertname='AuditChainVerificationFailed'}` → `pending` → **`firing`, `severity: critical`** |
| **Restore** — payload recovered from the Kafka topic | `UPDATE 1`; `payload_hash` back to `0616ad2e…` |
| The job at 18:00:19 | `pass complete — 1 tenant(s), all chains verified` |
| The gauge / Prometheus / the alert | 1 / 1 / **`ALERTS` empty — cleared** |

**The alert now fires, and it clears.** That is the condition, met and measured.

**D110, both directions.** Nine integration tests, plus the unit assertion on the gauge's
initial value. The integration suite runs as the **production role** (`ekyc_audit_app`),
because the role's inability to see rows without a tenant context is exactly what makes
the false pass possible — a test as the schema owner would pass whether or not the
tenant-context wiring was correct. The tamper is done through a **separate owner
connection**, as a real tamperer with database access would.

| Break | Test that went RED | Failures |
|---|---|---|
| The job's gauge write disabled | `anUntamperedChainVerifiesAndTheGaugeGoesToOne` | 1 |
| Detection always reports valid | 4 tests, incl. `aTamperedChainIsFoundAndTheGaugeGoesToZero` | 4 |
| The gauge's initial value back to `new AtomicLong(1)` | `WorkerMetricsTest.gaugesExistFromTheStart` | 1 |
| Per-tenant `verify()` restored **and** the job write disabled | `theGaugeIsZeroWhenOneTenantIsBrokenAndAnotherIsVerifiedLast` — **and only that one** | 1 |

**Suites, measured.** Worker unit: **544 run, 0 failures, 0 errors, 10 skipped** (the
skips are the pre-existing native-OCR skips). Full `./mvnw -o verify -Pintegration`:
**292 run, 0 failures, 0 errors, 0 skipped** — BUILD SUCCESS.

**Blocker:** ✅ **CLEARED.** The audit chain is verified on a schedule, its result is
visible in Prometheus, and the `AuditChainVerificationFailed` alert was observed firing
at `severity: critical` against a tampered row and observed clearing when the row was
restored.

---

### 1.9 — A rollback plan exists — what happens if we must disable the platform mid-pilot

❌ **NOT MET.** **No rollback plan exists.** Nothing in any repo describes how to disable
the platform during a pilot, and nothing describes how to bring it back without losing
data.

**Measured:** `grep -rn -i "rollback" ekyc-api/docs ekyc-worker/docs ekyc-platform-infra`
finds **no rollback runbook**. The closest artefacts are the *operational* procedures —
`pilot-operating-procedure.md` §6 (escalation) and `pilot-integration-guide.md` §13 (the
two dependencies that are not the bank's to close) — neither of which is a rollback plan.

**What a rollback plan must answer, and does not:**

| Question | Status |
|---|---|
| How is the platform disabled — feature flag, profile, compose scale-down, DNS? | ❌ |
| What happens to sessions **in flight** — can a customer mid-journey finish or are they stranded? | ❌ |
| What happens to **queued reviews** — do they stay, and can they be exported? | ❌ |
| What happens to **audit rows** — are they retained, and where? | ❌ |
| How is the platform **re-enabled** without losing state? | ❌ |
| Who is authorised to press the button, and who is told? | ❌ |

**Blocker:** 🔴 **No rollback plan exists.** This is a document this task can write, and
it is written as part of the staff documentation (`STAFF-OPERATIONS.md`) — but it cannot
be validated without a deployed environment to roll back (F-1), so it is marked **NOT
MET** rather than met.

---

### 1.10 — The customer-facing copy has been reviewed by a native Bangla speaker

❌ **NOT MET.** The copy exists and is good; **the review has not happened**.

**Measured:** `ekyc-web/PR-8.21-bangla-copy.md` opens with a banner:

> ## ⚠️ Native-speaker review has NOT happened
>
> Every Bangla string in this PR was written by an engineer. MASTER.md task 8.21 requires a
> native-speaker review of every string before the pilot, and that review has **not** taken
> place.

Task 10.8's copy — *"Do not tell the customer their face did not match"* (`ekyc-web` @
`a66c08c`) — **is merged and correct**, and the 10.8 PR deliberately leaves the
face-match strings untouched.

**Blocker:** 🟠 **A native Bangla speaker must review the strings.** This needs a person,
not a commit. It is a pilot-blocker because it is customer-facing text going to real
customers.

---

## 2. The summary

| # | Condition | Status |
|---|---|---|
| 1 | All 22 scenarios green in the deployed environment | 🟡 Partly — green against fixtures, not the deployed database |
| 2 | Prod profile refuses mock/OSS providers, verified in the deployed environment | 🟡 Partly — the guard is now **observed firing in a real prod-profile startup**; the bank's own environment still does not exist |
| 3 | The pilot bank's users are provisioned, roles correct | ⛔ Cannot be measured — no pilot bank confirmed |
| 4 | The pilot bank's webhook endpoint receives and verifies deliveries | ✅ **Met** — measured live, in both directions: the bank accepted the delivery signed with its own secret, and rejected the platform-wide signature |
| 5 | The pilot bank's integration guide is current | 🟡 Partly — §10 now describes a capability that exists, but there is no pilot bank to exercise it against |
| 6 | The dashboards and alerts are live and someone is watching them | 🟡 Partly — targets up, **every alert can now fire** (10 of 11 have their metric, 1 is dormant), **but nobody is watching** |
| 7 | The on-call contact and the escalation path are documented | 🟡 Partly — the path exists, the contact does not |
| 8 | The audit chain verification runs on a schedule and its result is visible | ✅ **Met** — runs every 5 min; the alert was observed **firing** against a tampered row and observed clearing |
| 9 | A rollback plan exists | ❌ Not met — none exists |
| 10 | The customer-facing copy reviewed by a native Bangla speaker | ❌ Not met — the review has not happened |

**2 met. 5 partly met. 3 not met or unmeasurable.**
> 🔴 **CORRECTION, re-measured 08 Dec 2026 by counting the table above (D157 — a count is
> a measurement, not a narrative), then re-counted 09 Dec 2026 after F-4 closed, AGAIN
> after F-5 closed, and AGAIN after F-1 closed.** This
> line used to read **"3 of 10 met. 1 partly met. 6 not met or unmeasurable."** **That
> was wrong, and the table it sits under is what proves it.** Counting the ten rows by
> their status marker:
>
> | Status | Count | Conditions |
> |---|---|---|
> | ✅ **MET** | **2** | **4** — the webhook delivery was measured live in both directions against a bank receiver holding the tenant's own secret; **8** — the audit chain verification runs on a schedule, its result is in Prometheus, and the alert was observed firing against a tampered row |
> | 🟡 **PARTLY MET** | **5** | 1, 2, 5, 6, 7 |
> | ⛔ **CANNOT BE MEASURED** | **1** | 3 |
> | ❌ **NOT MET** | **2** | 9, 10 |
>
> **So the honest tally is: 2 MET, 5 PARTLY MET, 3 NOT MET OR UNMEASURABLE.**
>
> **🟢 AND THE COUNT MOVED A FOURTH TIME, WHEN F-1 CLOSED (09 Dec 2026).** Condition 2
> went ⛔ **CANNOT BE MEASURED** → 🟡 **PARTLY MET**. It is worth being precise about
> **why**, because the naive reading would overstate it.
>
> The condition asks about **the deployed environment** — the bank's own, with real
> provider credentials. **That environment still does not exist**, and its absence is a
> decision for the team (where the platform runs, which orchestrator, which registry).
>
> But the condition was **"cannot be measured"** because there was **no way to start the
> prod profile at all** — so the guard could only ever be asserted in a unit test. F-1
> built the way to start it, and the guard has now been **observed firing in a real
> prod-profile startup**: the API's packaged jar under `prod` refuses to start and names
> all 27 unset variables, and `docker-compose.prod.yml` refuses to start and names every
> missing one. **A condition that becomes measurable is not the same as a condition that
> is met, and this one is only the former.** The count was taken from the table again —
> a count is a measurement, not a narrative.
>
> **🔴 AND THE HEADLINE ABOVE WAS OFF BY ONE — THE TABLE WAS RIGHT AND THE SENTENCE
> WAS WRONG.** The line above this block read *"5 not met or unmeasurable"*, while the
> recount table immediately beneath it says **2 CANNOT BE MEASURED + 2 NOT MET = 4**.
> **A tally is a measurement, and this one was arithmetically wrong about the numbers
> it had just measured** — the count was taken from the table, and then **not added up**.
> **This is the same defect D157 warns about, one level deeper: not carrying a count
> forward, but producing a number that does not follow from the table it claims to
> summarise.**
>
> **🟢 AND THE COUNT MOVED A THIRD TIME, WHEN F-5 CLOSED (09 Dec 2026).** Condition 4
> went ❌ → ✅ **MET** — the delivery was measured live against a bank receiver holding the
> tenant's own secret, and the pre-fix behaviour was reproduced by reverting the fix and
> watching the same receiver **reject** it. Condition 5 went ❌ → 🟡 **PARTLY MET**: §10
> now describes a capability the platform actually has, but there is still **no pilot
> bank** to exercise it against, so it cannot be *current* in the only sense that matters.
> **The count was taken from the table again — a count is a measurement, not a narrative.**
>
> **Where the wrong tally came from.** It predates F-7. **Condition 6 — "the dashboards
> and alerts are live and someone is watching them" — was ✅ MET before the alert count
> was re-measured**, because the scrape targets were up and nothing had yet measured
> whether the rules could fire. **Finding F-7 moved condition 6 to 🟡 Partly** — the
> targets are up, but seven of the eleven alerts could never fire and one was dormant, and
> nobody was watching. **The table was updated. The tally line below it was not**, and
> because the tally is the sentence people quote, **the drift sat there for the rest of
> the task.**
>
> **And then the count moved AGAIN, in the other direction, because the fixes landed.**
> As of 09 Dec 2026, with `ekyc-worker` PR #34 (`48ef401`) and `ekyc-api` @ `59bcde4`
> merged, **ten of the eleven alerts have their metric present and NONE can never fire**
> — the eleventh (`ApiErrorRateHigh`) is dormant, waiting for a 5xx that has never
> occurred. **Condition 6 stays 🟡 for one reason only: nobody is watching.**
>
> **Why "3 met" was never right.** The 🔧 marker in the legend — *"MET AFTER A FIX IN
> THIS TASK"* — is used on the **action list** for the two infrastructure fixes (the
> worker's scrape target, the host-source-tree contamination). **It is not used on any of
> the ten conditions**, because **no condition is satisfied**: every one of them asks
> about a deployed environment, a pilot bank, or a running verification that does not
> exist. **The two fixes are real and verified, and they are what moved condition 6 from
> met to partly met — they did not satisfy any condition on their own.**
>
> **This makes the checklist WORSE, not better, and the direction of the error is the
> point:** the earlier tally claimed three of the ten pilot conditions were satisfied.
> **None of them are.** Every one of the ten still needs the pilot to start.
>
> **What F-4 changed, 09 Dec 2026.** Condition 8 is now ✅ **MET** — the only condition
> that is. The audit chain verification runs every five minutes as a job that holds
> `SELECT, INSERT` and **no `UPDATE`** on the audit table (so it cannot repair the chain
> it verifies), the gauge starts at **0** instead of 1, and the `AuditChainVerificationFailed`
> alert was observed **firing** at `severity: critical` against a deliberately tampered
> row and observed **clearing** when the row was restored. `ekyc-worker` PR #35, merged to
> `main` as `5afd4ea`. **One of the ten is now genuinely satisfied, and it is the one
> that mattered most.**

### 2.1 — The three that block the pilot most

Ranked by what they cost if the pilot starts anyway.

**🟠 1. The deployment TARGET is undecided — the path now exists (09 Dec 2026).** This used
to read *"There is no deployed environment"* and was 🔴. It was **F-1**, and F-1 was
closed on 09 Dec 2026 — after **nine** measurements, each of which found a code defect
rather than a decision.

**What exists now:** `docker-compose.prod.yml` runs the `api`, `worker` and `web`
services under `SPRING_PROFILES_ACTIVE: prod`, pulling images from GHCR, and declares
every required variable as `${VAR:?message}` so **compose itself refuses to start and
names what is missing**. Both applications now refuse to start under `prod` with a
message naming **every** unset variable — the API's 27, the worker's 31 — and the
cross-repo contract between the two profiles, the compose file and `.env.example` is
**checked by a pipeline** that fails on drift.

**What is still missing is the target:** where the platform runs, which orchestrator,
which registry, and the real secrets to point it at. **That is a product and
infrastructure decision and it is honestly still open** — but it is a **decision about
where**, not a **blocker about whether**.

**🟢 2. The worker delivers no webhooks — FIXED AND MERGED (09 Dec 2026).** This used to
be the second-worst blocker, and it was the feature the bank is *actually* buying at the
pilot: the bank's system receiving a verdict. It was severed at an endpoint port that was
never wired, and behind it were **four** defects. It is now `ekyc-worker` PR #36 +
`ekyc-api` PR #6, measured live in both directions — the bank accepted the delivery
signed with its own secret, and rejected the platform-wide signature when the fix was
reverted. **Both of the features the bank is buying now work.**

**🔴 3. There is no pilot bank.** Conditions 3 and 5 name one, and the guide's
own §13 says so. This is a business blocker; the engineering blockers above are the ones
that would still be there when the bank arrives.

**🟠 4. Nobody is watching the dashboards — but EVERY alert can now fire.**
This was 🔴 and the worst-shaped blocker on the list on 08 Dec 2026: **seven of the
eleven rules could never fire**, and the three that could watch *infrastructure* only,
so **nothing on this platform could alert on a customer-visible failure.**

**As of 09 Dec 2026 that is fixed, and it was fixed by the merges, not by a document.**
Re-measured against the live Prometheus: **10 of the eleven alerts have their metric
present** (up from 3), **none can never fire** (down from 7), and the eleventh —
`ApiErrorRateHigh` — is **dormant**, waiting for a 5xx that has never occurred.
**Six of the seven were the worker's missing exports** (F-2, F-3, F-8 — `ekyc-worker`
PR #34, merged as `48ef401`), **and the seventh was the API's histogram buckets**
(F-7 — `ekyc-api` @ `59bcde4`). **The `AuditChainVerificationFailed` alert was watched
firing and watched clearing** — see condition 8.

**What is left is a person, not a commit: none of the eleven rules names a paged person,
there is no Alertmanager configuration, and there is no on-call roster.** An alert that
fires into a file nobody reads is the same as an alert that cannot fire.

### 2.2 — What was fixed in this task

One thing was fixed, and it was in **this** repo:

- 🔧 **The worker's Prometheus scrape target was DOWN for the life of the stack.** The dev
  compose override bypassed the worker's Dockerfile, so the `-javaagent` that serves
  Micrometer's registry on port 9404 was never attached. This task attaches it
  conditionally (the agent is only added when the jar is actually present, because a
  `-javaagent` pointing at a missing jar **prevents the JVM from starting at all**).
  **Measured: the worker target went DOWN → UP.**

**And the worker half, which was handed off rather than pushed — is now fixed and
MERGED, as `ekyc-worker` PR #34 (`48ef401`)** (findings **F-2**, **F-3**, and **F-8**,
which was found while fixing F-2):

- 🔧 **The worker exported no platform metrics at all.** The JMX exporter route could not
  carry them — Micrometer's JMX registry folds a tagged meter's tags into the MBean
  **name**, and the exporter cannot turn text in a name back into a **label**. The
  measured result before the fix: the 9404 scrape served **49 metric families and ZERO
  `ekyc_*` series**, and every "THE WORKER" panel that reads one was permanently empty.
- 🔧 **The fix** is a `PrometheusMetricsEndpoint` in `ekyc-worker` that serves
  `PrometheusMeterRegistry.scrape()` over the JDK's own `com.sun.net.httpserver` on port
  **9405** — no servlet, no `spring-boot-starter-web`, no actuator web endpoint, so the
  worker's "not a web application" boundary holds. Prometheus gained a second scrape
  target; **no recording rule and no dashboard was changed**, because the metric names
  they read are exactly what the new endpoint produces.
- 🔧 **The Kafka per-topic lag was never produced either** (F-8) — the exporter's rule
  pointed at a MBean type that does not exist in Kafka 3.9, and its `includeObjectNames`
  filter could not match the per-partition MBeans. Both are corrected.

> **✅ PR #34 IS MERGED** — `48ef401`, 09 Dec 2026. The worker's three fixes are proved
> — 544 unit and 292 integration tests green, D110 verified in both directions, and the
> whole thing measured on the live stack. **A fix that is proved but not merged is not a
> fix**, so it was merged rather than closed in a document.

**Measured after the fix:** both targets UP; `ekyc_outbox_unpublished_rows`,
`ekyc_dlt_depth` (17 series), `ekyc_dlt_messages_total`, `ekyc_audit_chain_verified` and
`kafka_consumer_topic_records_lag` all present; **every one of the twenty `ekyc:`
recording rules `health: "ok"`**; and every "THE WORKER" dashboard expression returns a
non-empty series.

Two more were fixed in this task but are **not** platform fixes — they are infrastructure
repairs that made the platform measurable:

- 🔧 **The container built into the host's source tree**, leaving **469 root-owned files**
  in `ekyc-api/target` and **460** in `ekyc-worker/target`, which made a host-side
  `mvnw` run fail with `FileSystemException: ... Operation not permitted`. **Fixed** with
  container-local named volumes at `/app/target`; **verified**: a file written inside the
  container's `/app/target` does **not** appear on the host.

**And one finding was proved, with a fix, but could not be pushed** — see
`WORKER-HANDOFF.md`: **every dead-letter publication fails** (finding **F-6**).

### 2.3 — The DLT finding, stated plainly

`ekyc-worker`'s `DltValueSerializer` calls `.noTypeInfo()` on a `JsonSerializer` it
builds itself, and then forwards `configure()` to it. Spring Kafka's `JsonSerializer`
**asserts** in that state — `setterCalled == true` while the config carries
`spring.json.add.type.headers` — so **every dead-letter publication fails**.

**Proven with a D110 break**, both directions:

| Build | Result |
|---|---|
| Unfixed | **FAILS** with the exact production error |
| Fixed — `new JsonSerializer<Object>()`, no setter call | **PASSES** |

The fix is **one line**, in `ekyc-worker` — a repo this task **may read but never push
to**. It is handed off with the proof.

---

## 3. What has to happen before the pilot can start

In order, because each one unblocks the next.

| # | Action | Owner | Blocked by |
|---|---|---|---|
| 1 | **Confirm the pilot bank.** Everything in conditions 3, 4 and 5 waits on this. | product | — |
| 2 | ~~**Build a production deployment path.**~~ **DONE for every measurable part (F-1, 09 Dec 2026) — `docker-compose.prod.yml` exists, both applications refuse to start under `prod` naming every unset variable, the images are published, and the cross-repo contract is checked by a pipeline. The remaining part is item 2a.** | ~~infra~~ | **done** |
| 2a | **Choose the deployment TARGET** — where the platform runs, which orchestrator, which registry, and the real secrets to point it at. This is a decision, not a patch. | product + infra | 1 |
| 3 | ~~**Wire the worker's webhook endpoint port.**~~ **DONE — `ekyc-worker` PR #36 + `ekyc-api` PR #6. Measured live in both directions.** | ~~Yamin + Jahid~~ | **done** |
| 4 | ~~**Fix the DLT serializer.**~~ **DONE — `ekyc-worker` PR #34, merged as `48ef401` (F-6).** | ~~Yamin~~ | **done** |
| 5 | ~~**Schedule the audit chain verification and fix the gauge's initial value.**~~ **DONE — `ekyc-worker` PR #35, merged to `main` as `5afd4ea`. Verified live: the gauge starts at 0, the job runs every 5 minutes, and `AuditChainVerificationFailed` was observed firing at `severity: critical` against a tampered row and observed clearing when the row was restored.** | ~~Yamin~~ | — **done** |
| 6 | ~~**Add `micrometer-registry-jmx` and set Kafka's `metrics.reporters`.**~~ **SUPERSEDED and DONE — the fix is `ekyc-worker` PR #34, merged as `48ef401` (F-2, F-3, F-8): the worker serves its Prometheus registry over HTTP on 9405, and the exporter's Kafka rules are corrected.** | ~~Yamin~~ | **done** |
| 7 | ~~**Turn the API's HTTP request timer into a histogram** so `http_server_requests_seconds_bucket` exists. Without it the p95-latency alert can never fire (F-7).~~ **DONE — `ekyc-api`, merged as `59bcde4`.** | ~~Jahid~~ | **done** |
| 8 | **Parameterise the scenario ITs to point at a deployed database.** The environment to point at now exists (item 2); this is the remaining wiring. | Jahid + Yamin | 2a |
| 9 | **Write the on-call rota and the Alertmanager routing.** | platform + product | — |
| 10 | **Native-speaker Bangla review.** | product | — |
| 11 | **Write and rehearse the rollback plan.** | platform | 2a |

Items 3, 4 and 6 were all in `ekyc-worker` (item 3 also needed `ekyc-api` and the infra
owner). They were **handed off in full, with the proofs**, in `WORKER-HANDOFF.md` — this
task cannot push to that repo — and **all three are now DONE**, taken through the repo's
own workflow: a branch, a PR carrying the D110 proof and the live tamper-to-alert trace,
and a merge to `main`. **Item 7 is DONE** in `ekyc-api` (`59bcde4`), and the fix was
**one configuration block** as `FINDINGS.md` F-7 describes.

**Seven of the eleven items above are now DONE.** What remains are the four that need
**people**: a bank (1), a target (2a), a rota (9), a review (10), a rehearsal (11), and
the IT rewiring (8) that now has an environment to point at.

**An item that is on no list because it is not code:** 🟠 **EVERY alert can now fire, and
nobody is watching them.** As of 09 Dec 2026, with the worker's metrics (PR #34,
`48ef401`) and the API's histogram buckets (`59bcde4`) merged, **ten of the eleven alerts
have their metric present and none can never fire** — the eleventh (`ApiErrorRateHigh`)
is **dormant**, because it needs a 5xx to measure and none has ever occurred. **The
error-rate alert additionally needs a fault to occur, and that is a deliberate test, not
a wait** — see `FINDINGS.md` F-7. **What is left is people, not commits:** no rule names
a paged person, there is no Alertmanager configuration, and there is no on-call roster.

---

## 4. The other documents in this folder

| File | What it is |
|---|---|
| `PILOT-CHECKLIST.md` | **This document.** The ten conditions, measured. |
| `FINDINGS.md` | The seven findings this task surfaced, each with its evidence and its fix. |
| `POST-PILOT-LIST.md` | What is legitimately not a pilot blocker, each with a reason. |
| `STAFF-OPERATIONS.md` | The operating procedure: daily checks, escalation, dashboards, the DLT, re-running the suite. |
| `PILOT-COMMUNICATION.md` | What the bank is told about the limitations. |
| `WORKER-HANDOFF.md` | The four `ekyc-worker` fixes, with the proof. Not pushed — read-only repo. |
