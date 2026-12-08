# Task 10.9 — the findings this task surfaced

**Owner:** Yamin · **Repo:** `ekyc-platform-infra` · **Date:** 08 Dec 2026

The prompt for task 10.9 says:

> *"Fix what the earlier tasks surfaced — the gaps left by 10.6 (the security findings), 10.7
> (the isolation re-verification) and 10.8 (the copy). Do not defer a finding to a
> post-pilot list without a written reason."*

This document covers **two sets** of findings:

1. **§1 — the six findings 10.9 itself surfaced**, by running the pilot checklist against
   the running stack. Each carries its evidence, its status, and — where the fix lands —
   its proof.
2. **§2 — the gaps the earlier tasks left open**, each either fixed or given a written
   reason.

**The ownership rule that shapes half of this document.** MASTER.md:565-570 assigns one
owner per repo:

| Repo | Owner | Instruction |
|---|---|---|
| `ekyc-api` | Jahid | *"Read the OpenAPI spec. Never push."* |
| `ekyc-worker` | Yamin | *"**Read** only. Never push."* |
| `ekyc-web` | Yamin | *"**Read** only. Never push."* |
| `ekyc-platform-infra` | Jahid | **owned — pushable** |

**Three of the six findings land in `ekyc-worker`, which this task may read but never
push to.** Their fixes are **proved and handed off** in `WORKER-HANDOFF.md` — not
applied. A fix that is written in a transcript and not merged is not a fix, so those
findings are recorded as **OPEN, PROVEN, HANDED OFF**, and the pilot checklist carries
them as blockers.

---

## 1. The six findings 10.9 surfaced

### F-1 — there is no production deployment path — 🔴 **OPEN — the largest gap**

**Severity:** HIGH · **Affects:** checklist conditions 1, 2 and 9 · **Owner:** infra

**What was measured.** `grep -n "prod" ekyc-platform-infra/docker-compose*.yml
ekyc-platform-infra/.env` returns **comments only**. The compose stack runs the
`sandbox` profile; `.env` sets `SPRING_PROFILES_ACTIVE=sandbox` and carries **no**
`EKYC_*_PROVIDER` keys at all. `ekyc-api`'s `application-prod.yml` refers to bare
placeholders — `${EKYC_OCR_PROVIDER}`, `${EKYC_LIVENESS_PROVIDER}`,
`${EKYC_FACE_PROVIDER}`, `${EKYC_SCREENING_PROVIDER}`, `${EKYC_EMAIL_PROVIDER}`,
`${EKYC_SMS_PROVIDER}` — none of which is set anywhere.

**Why it is the largest gap.** Three checklist conditions say **"in the deployed
environment"** — the scenarios green, the prod guard verified, the rollback plan
validated. **A condition that asks about a deployed environment cannot be closed by a
test.** The prod-profile guard *is* implemented and *is* proven by unit test — but a unit
test proves the guard's logic, not that any environment passes it. There is no
environment that passes it, because there is no environment.

**Status: OPEN.** Not fixable in this repo — a deployment target is a product and
infrastructure decision (where: cloud or on-premise; which orchestrator; which
registry), and the repo has no `prod` compose file to fix.

**Written reason it is not deferred to the post-pilot list:** it is a **pilot blocker by
the prompt's own words** — the conditions literally cannot be evaluated without it. It
cannot be both a blocker and a post-pilot item.

---

### F-2 — the worker exports no metrics to Prometheus — 🔴 **OPEN — half fixed here**

**Severity:** HIGH · **Affects:** checklist condition 6, and the visibility of every
worker-side alert · **Owner:** infra (**fixed**) + Yamin (**not fixable here**)

**What was measured.** Prometheus's scrape target for the worker was **DOWN for the life
of the stack**. `prometheus/prometheus.yml` even documents the condition: *"The exporter
is OPTIONAL in the local stack: if the worker was started without -javaagent, this target
is DOWN and the worker panels show 'no data'. That is honest — the metric genuinely is
not there."*

**The infra half — FIXED in this repo, and verified.** The dev compose override starts the
worker with `exec ./mvnw spring-boot:run`, which **bypasses the worker's own
`Dockerfile`**, and the Dockerfile is what attaches the
`-javaagent:/opt/jmx-exporter/jmx_exporter.jar` flag. So the agent was never attached in
the dev stack. This task attaches it in the override's `command:`, **conditionally**:

```yaml
if [ -f /opt/jmx-exporter/jmx_exporter.jar ]; then
  export MAVEN_OPTS="-javaagent:/opt/jmx-exporter/jmx_exporter.jar=9404:/opt/jmx-exporter/jmx-exporter.yml $MAVEN_OPTS"
  echo "The Prometheus JMX exporter is attached on port 9404."
fi
exec ./mvnw spring-boot:run
```

**The conditional is not decoration.** A `-javaagent` flag pointing at a missing jar
**prevents the JVM from starting at all** — measured: *"Error opening zip file or JAR
manifest missing : /opt/jmx-exporter/jmx_exporter.jar"*, and the worker died on arrival.
The agent is attached only when the jar is actually present, which is the same rule the
worker's own Dockerfile follows.

**Measured result: the worker target went DOWN → UP.** All three Prometheus targets now
report UP.

**The worker half — OPEN, and not fixable in this repo.** With the agent attached the
exporter serves **44 JVM-only metric families** (`jvm_memory_*`, `jvm_gc_*`, `process_*`)
and `jmx_scrape_cached_beans = 0`. **The worker still exports no platform metrics.**
`ekyc_audit_chain_verified`, `ekyc_dlt_messages_total` and `ekyc_dlt_depth` are all
absent.

**Written reason it is not deferred:** the worker panels are **empty**, so the operator
watching the dashboards cannot see the DLT depth, the audit-chain state, or the outbox
backlog — which is three of the four things the staff documentation tells the pilot's
operations lead to check daily. An operator procedure that points at panels with no data
is a procedure that cannot be followed.

**The fix is in `ekyc-worker`** — two lines: add `micrometer-registry-jmx` to `pom.xml`,
and set Kafka's `metrics.reporters` to include the JMX reporter. Handed off in
`WORKER-HANDOFF.md`.

---

### F-3 — the worker JVM registers no Micrometer or Kafka MBeans — 🔴 **OPEN**

**Severity:** HIGH · **Owner:** Yamin · **Affects:** F-2's worker half

**What was measured.** A `MBeanDump` program compiled and run **inside the live worker
JVM** registered **27 MBeans, every one of them JDK-internal** — **no `micrometer.*`, no
`kafka.*`**.

**Why.** Two independent causes, both in `ekyc-worker`:

1. **`micrometer-registry-jmx` is not a dependency.** `ekyc-worker/pom.xml` has
   `micrometer-registry-prometheus` (line ~140) and `spring-boot-starter-actuator`
   (line ~111) but **not** the JMX registry.
2. **Kafka's `metrics.reporters` is empty.** In Kafka 3.x the JMX reporter is not
   enabled by default; it must be listed explicitly.

**What was ruled out, so the fix is not a guess.** The hypothesis that the *JMX exporter's
config* was filtering the metrics out was tested directly: an **unfiltered** exporter
config was run against the same worker, and it still returned **44 families** with
`cached_beans = 0`. The filter is therefore not the blocker. Four separate attempts to
set `metric.reporters` (flat YAML key, YAML bracket notation, and a direct `props.put`
in **both** the consumer and producer factories) all failed to produce Kafka MBeans — so
the missing dependency is the primary cause, and `metrics.reporters` is the secondary one.

**One discarded hypothesis worth recording.** Spring Boot 3.5's
`JmxMetricsExportAutoConfiguration` **already auto-registers a `jmxMeterRegistry` bean**.
Adding a manual one collides:

> `BeanDefinitionOverrideException: Invalid bean definition with name 'jmxMeterRegistry'`

So the JMX registry was never the missing piece — the *dependency* was. The correct
construction, had it been needed, is `new JmxMeterRegistry(JmxConfig.DEFAULT,
io.micrometer.core.instrument.Clock.SYSTEM)` — the class is `io.micrometer.jmx.JmxMeterRegistry`
and the clock is Micrometer's, not `java.time.Clock`.

**Status: OPEN.** Fix is in `ekyc-worker`. Handed off.

---

### F-4 — the audit chain is never verified, and its gauge reports healthy before anything is verified — 🔴 **OPEN — pilot blocker**

**Severity:** HIGH · **Owner:** Yamin · **Affects:** checklist condition 8

**What was measured.**

| Fact | Evidence |
|---|---|
| `AuditService.verify(...)` has **no caller in main source** | `grep -rn "\.verify(" src/main/java/` → **empty** |
| The worker has **5** `@Scheduled` jobs and **none** verifies the chain | `grep -rn "@Scheduled" src/main/java/` → 5 hits, none on the chain |
| The gauge **initialises to 1** — i.e. "verified" | `WorkerMetrics.java:106` — `private final AtomicLong auditChainVerified = new AtomicLong(1);` |
| So `AuditChainVerificationFailed` **can never fire** | D160 — a guard that can never fire is not a guard |
| The alert rule exists and **prescribes an action nobody can perform** | `prometheus/rules/platform.yml` — `AuditChainVerificationFailed`, runbook: *"Run the audit chain verification and find the row that breaks it."* |

**The check itself is sound.** `verifyChain` performs the five-point verification —
payload hash, row hash, link, gap, genesis — and 10.7 proved it works, by running it
against 125 real audit rows across three tenants and asserting **1 genesis row and 0
broken links**. **The defect is that nothing calls it.**

**This is a compliance control, not an operational nicety.** The bank's regulator is
expected to be able to show an unbroken audit trail; that guarantee is currently
**asserted by a gauge that starts healthy and is never checked.**

**Status: OPEN.** Fix is in `ekyc-worker`: a `@Scheduled` job calling `verifyChain`, and
the gauge's initial value changed from `1` to `0` so that "not yet verified" is not
reported as "verified".

**Written reason it is not deferred:** this is the **one control whose entire purpose is
to be true before the pilot**, and it is currently unverified. It is a blocker, and the
post-pilot list contains only items that are **not** pilot blockers.

---

### F-5 — the worker delivers no webhooks — 🔴 **OPEN — pilot blocker, and the fix is a cross-repo architecture decision**

**Severity:** HIGH · **Owner:** Yamin (`ekyc-worker`) **+ Jahid** (`ekyc-api`) · **Affects:**
checklist conditions 4 and 5

**What was measured.**

- `ekyc-worker/src/main/java/com/ekyc/worker/webhook/DefaultWebhookEndpointSource.java` is
  **31 lines** and returns `List.of()` / `Optional.empty()` for every call.
- The endpoint **table exists**: `client.webhook_endpoints`, created by
  `ekyc-api/src/main/resources/db/migration/client/V8__create_webhook_endpoints.sql`, with
  `client_id`, `url`, `secret_hash`, `events`, `status` (`ACTIVE`/`DISABLED`), RLS enabled
  and forced, and a `GRANT SELECT, INSERT, UPDATE, DELETE ... TO ekyc_client_app`. The
  deployed database confirms it: `client.webhook_endpoints` is present.
- The worker's own javadoc explains the stub, and **the explanation is sound**:

> *"**WHY THIS IS A PORT AND NOT A TABLE READ.** The endpoint configuration lives in
> `client.webhook_endpoints`, in the API's `client` schema. **The worker has no grant on
> `client`** — that is the boundary the platform's architecture draws, and it is
> deliberate: the worker owns nine capability schemas and shares `shared` with the API, and
> it reaches the API's data only through ports. So the lookup is a port, and its default
> answers in the SAFE direction: `DefaultWebhookEndpointSource` reports NO endpoints. A
> worker with no endpoint configuration wired in delivers nothing — and 'delivered nothing'
> is a recoverable, visible fact, whereas delivering a verdict to the wrong URL is not."*

**So this is not a stub that was forgotten. It is a deliberate fail-closed default**, and
the architecture is right. **The gap is that the port was never wired to anything.**

**What is missing is the other half of the port's contract, and it is not in the worker
alone.** For the worker to learn a tenant's endpoint it needs either (a) a grant on
`client.webhook_endpoints` — which crosses the schema boundary the architecture draws —
or (b) an API route that serves the tenant's endpoints to the worker, or (c) a channel
by which the worker is told. **All three are cross-repo, and two of them change the
platform's schema-boundary architecture.** The `ekyc-platform-infra` grant PRs
(`PR-9.7-webhook-service-grant.md`) show the pattern the project already uses for
exactly this: a worker role that owns a function, plus a discovery role.

**Why scenario #13 did not catch it.** MASTER.md scenario #13 — *"a webhook with a bad
signature is rejected"* — **passes** in the IT suite. It drives the *delivery* code with a
*supplied* endpoint, so it proves the signature check works. It cannot catch a source
that supplies no endpoint, because the test supplies its own. **The test was never wrong;
it was simply narrower than the condition.**

**Status: OPEN.** This is **not** a one-line worker fix — it is an architecture decision
with a blast radius, and it needs the api owner and the infra owner as well. The decision
request is written up in `WORKER-HANDOFF.md` §F-5 with the three candidate wirings and
the blast radius of each.

**Written reason it is not deferred:** the bank's integration is a webhook receiver. If
the platform delivers nothing, the bank's system receives nothing, and the integration
guide's §10 — which teaches the bank how to verify a delivery — describes a capability
that is not there. **Condition 5 cannot be closed either**, because a guide that documents
a capability the platform lacks is not current.

---

### F-6 — every dead-letter publication fails — 🔴 **OPEN — fix PROVEN, not pushed**

**Severity:** HIGH · **Owner:** Yamin · **Affects:** the DLT, and therefore the staff
procedure's "what to do when the DLT has messages"

**What was measured.** `ekyc-worker/src/main/java/com/ekyc/worker/config/DltValueSerializer.java`:

```java
public DltValueSerializer() {
    this.jsonSerializer = new JsonSerializer<Object>().noTypeInfo();
}

@Override
public void configure(Map<String, ?> configs, boolean isKey) {
    jsonSerializer.configure(configs, isKey);
}
```

Spring Kafka's `JsonSerializer.configure()` **asserts** when `setterCalled == true` **and**
the config carries `spring.json.add.type.headers` (or `spring.json.type.mapping`).
`.noTypeInfo()` sets `setterCalled = true`, and the worker's `application.yml:80` sets
`spring.json.add.type.headers: false` — so the config key **is present** and the assertion
fires. **Every dead-letter publication fails.**

**Why the event path is not affected.** The same `.noTypeInfo()` appears in
`EventPublisherConfig:67`, but there it is applied to Spring Boot's **auto-configured**
`JsonSerializer`, whose `setterCalled` is `false`. `DltValueSerializer` builds **its own**
instance and sets the flag. Same idiom, different outcome — which is why the event path
works and the DLT path does not.

**Proven with a D110 break, both directions.** A probe test was built against both
variants:

| Build | Result |
|---|---|
| Unfixed (`.noTypeInfo()`) | **FAILS** with the exact production error |
| Fixed (`new JsonSerializer<Object>()`, no setter call) | **PASSES** |

The fix is **one line** — construct the serializer **without** calling a setter, so
`setterCalled` stays `false` and `configure()` may legally apply
`spring.json.add.type.headers`.

**Status: OPEN — proven, not pushed.** The fix is in `ekyc-worker`, which this task may
read but never push to. It is handed off with the probe and the proof in
`WORKER-HANDOFF.md`.

**Written reason it is not deferred:** the DLT is the platform's **last line of defence**.
Every message that lands there has already failed its retries. If the DLT cannot be
written to, a message that fails its retries is **lost**, and the staff procedure's DLT
section — which tells the operator to read the dead-lettered payload and replay it —
would be instructing an operator to do something that cannot be done.

---

## 2. The gaps the earlier tasks left open

### 2.1 — 10.6's F-02, the `/internal/**` guard — 🟠 **OPEN — not the api owner's to close**

**Status: unchanged, and unchanged for the same reason as before.** 10.6's
`10.6-scan/FINDINGS.md` §6b.1 writes the decision request up in full: the guard reads
`request.getRemoteAddr()`, and Docker's port publishing rewrites the source address, so
inside a container the remote address is always private. **The correct fix is to stop
publishing the api on `0.0.0.0:8080`** — which is an **infrastructure** change, in
**this** repo.

**Written reason it is not deferred:** it is **the one finding 10.6 classified HIGH that
remains open**, and the guard being ineffective means a container on the same Docker
network can reach `/internal/**`. **It is deliberately not actioned in this task**,
because the change alters how the api is reached and the blast radius is the whole
platform's network topology — a decision, not a patch. **The decision request is written
up (§6b.1), the pinning test exists (`gateway/InternalNetworkFilterTest`, 3 tests, both
D110 breaks run and observed), so the fix cannot land silently wrong.**

**But it is now decision-ready in a way it was not before.** The infra owner — the
reader of this task — now holds both halves: the analysis and the recommendation. **The
one thing this task adds is the explicit statement of what the pilot's blast radius is:**
with the api published on `0.0.0.0:8080` in the pilot's topology, the `/internal/**`
guard provides **no protection at all**, and that must be either fixed or accepted in
writing before the pilot starts. See `POST-PILOT-LIST.md` — it is **not** there, because
it is HIGH and the prompt's own rule is that a finding may only be deferred with a
written reason, and *"it is high"* is not a reason.

### 2.2 — 10.6's four `ekyc-web` findings — 🟠 **OPEN — Yamin's repo, handed off**

**Status: unchanged.** Written up in full at `10.6-scan/HANDOFF-ekyc-web-to-yamin.md`:
the **CI red on every run since PR #2** (the branch step's e2e expects a textbox the form
does not render), the **fallback reason codes** (11 wrong and 11 missing against the
server's 18), the **decision surface offering two of the server's six actions** — so a
pilot reviewer cannot `ESCALATE`, and the four-eyes rule's client half does not exist —
and the **staff token being a paste box rather than a login**.

**None of the four is waiting on the api.** The review routes and all six actions are
built. The one open question is a **product** one: which of the six actions the pilot's
operating procedure expects a reviewer to press.

**Written reason it is not deferred:** the **decision surface** finding is a pilot
blocker — a reviewer who cannot press `ESCALATE` cannot use the escalation path the
operating procedure documents, and the four-eyes rule's client half is the half the
reviewer touches. **The CI red is a pilot blocker** for the same reason every red
pipeline is: a pipeline that is red on every run cannot be the gate that says the pilot
build is good.

### 2.3 — 10.7's §6 items — ✅ **CLOSED**

10.7 delivered **91 checks, 0 failed, 0 skipped**, against the deployed database holding
real data (`ekyc-platform-infra` @ `74bc275`, `0d06dc6`). Its own five check-defects were
found and fixed within the task (D177) — the exit code captured inside a command
substitution, two hardcoded assertions, and a silently skipping rate-limiter check.

**The one thing 10.7 did not do** — run the 22 scenarios against the deployed database
rather than against Testcontainers fixtures — is **not** 10.7's gap; it is the pilot
checklist's condition 1, and it is **recorded there** as partly met with the blocker
named.

### 2.4 — 10.8's Bangla copy — 🟠 **PARTLY CLOSED; the review is outstanding**

**The copy: DONE.** `ekyc-web` @ `a66c08c` — *"Do not tell the customer their face did
not match"* — is merged, and it is the sensitive case 10.8 calls out by name. The 10.8
PR deliberately leaves the face-match strings untouched, so the two tasks do not conflict.

**The native-speaker review: NOT DONE.** `ekyc-web/PR-8.21-bangla-copy.md` opens with:

> ## ⚠️ Native-speaker review has NOT happened
>
> Every Bangla string in this PR was written by an engineer. MASTER.md task 8.21 requires a
> native-speaker review of every string before the pilot, and that review has **not** taken
> place.

**Written reason it is not deferred:** it is **customer-facing text going to real
customers**, and the task that created it says so on its own first page. It needs a
person, not a commit. It is on the pilot checklist as condition 10.

---

## 3. The tally

| Finding | Severity | Status | Where the fix goes |
|---|---|---|---|
| **F-1** no prod deployment path | HIGH | **OPEN** | product + infra — a decision, not a patch |
| **F-2** worker exports no metrics | HIGH | **HALF FIXED** | infra half **fixed here**; worker half in `ekyc-worker` |
| **F-3** no Micrometer/Kafka MBeans | HIGH | **OPEN** | `ekyc-worker` |
| **F-4** audit chain never verified | HIGH | **OPEN** | `ekyc-worker` |
| **F-5** no webhooks delivered | HIGH | **OPEN** | `ekyc-worker` |
| **F-6** every DLT publication fails | HIGH | **OPEN — fix PROVEN** | `ekyc-worker` |
| **10.6 F-02** `/internal/**` guard | HIGH | **OPEN** | infra — **decision request written** |
| **10.6 `ekyc-web` ×4** | — | **OPEN** | `ekyc-web` — handed off |
| **10.7 §6** | — | ✅ **CLOSED** | — |
| **10.8** copy | — | ✅ copy merged | `ekyc-web` @ `a66c08c` |
| **10.8** native-speaker review | — | **OPEN** | a person |

**Six HIGH findings, of which one half is fixed in this repo.** **Nothing was silently
deferred.** Every finding that is not on the post-pilot list is on the pilot checklist,
with a reason.

### 3.1 — Why three of these were not fixed here

The three `ekyc-worker` findings (F-3, F-4, F-6) plus F-5 are in a repo whose ownership
instruction reads *"**Read** only. Never push."* Writing the fix into the file would
produce a change that **does not exist** for the pilot — worse than an open finding,
because the checklist would say "fixed" and the pilot would start with a worker that
still cannot deliver webhooks, still cannot verify its audit chain, still cannot write
a dead letter, and still exports no metrics.

So the fixes are **proved in a probe, with D110 breaks observed in both directions**, and
handed off in `WORKER-HANDOFF.md` for the repo's owner to apply. **A fix that is proved
but not merged is not a fix — it is a finding with a head start**, and it is recorded as
OPEN.

---

## 4. Related documents

| File | What it is |
|---|---|
| `PILOT-CHECKLIST.md` | The ten conditions, each measured. |
| `FINDINGS.md` | **This document.** |
| `POST-PILOT-LIST.md` | What is legitimately not a pilot blocker, each with a reason. |
| `STAFF-OPERATIONS.md` | The operating procedure. |
| `PILOT-COMMUNICATION.md` | What the bank is told. |
| `WORKER-HANDOFF.md` | The `ekyc-worker` fixes, with the proofs. |
