# Task 10.9 — the pilot staff operations manual

**Owner:** Yamin · **Repo:** `ekyc-platform-infra` · **Date:** 08 Dec 2026

> *"the operating procedure for the pilot: the daily checks, the escalation path, how to
> read the dashboards, what to do when the DLT has messages, how to re-run the scenario
> suite."*
> — MASTER.md §10.9

---

## 0. Which document is this?

**There are two operating procedures, and they are for different people.**

| Document | For | Where |
|---|---|---|
| `ekyc-api/docs/pilot-operating-procedure.md` | **the bank's reviewers and their operations lead** — the reviewer's day, the four-eyes rule, branch separation, corrections | `ekyc-api` |
| **This document** | **the platform team** — the operators who run the platform and answer the bank's escalations | `ekyc-platform-infra` |

**This document does not replace the other one.** A reviewer working a case queue reads
*that*; an operator watching a dashboard reads *this*.

**And the honest caveat that belongs at the top.** This manual is written against the
platform **as measured on 08 Dec 2026**, and **three of the things it tells you to watch
are not currently observable** — the worker's metrics do not exist yet (finding F-2/F-3),
the audit chain is never verified (F-4), and the DLT cannot be written to (F-6). Each of
those is marked inline with 🔴 **and the manual says what to do instead**. A procedure
that points at empty panels is a procedure that cannot be followed, so this one names
each gap rather than hiding it.

---

## 1. The daily checks

### 1.1 — The operator's morning check

**Run at the start of every business day, before the bank starts work.**

| # | Check | How | If it fails |
|---|---|---|---|
| 1 | **Every container is up** | `docker compose ps` — every row must say `Up` | Restart it. Then check whether it restarted on its own and why (§7). |
| 2 | **The api is healthy** | `curl -s localhost:8080/actuator/health` → `{"status":"UP"}` | §7. If it hangs, it is the database or redis — **not** the api (§1.2). |
| 3 | **The database is healthy** | `docker exec ekyc-postgres pg_isready -U ek_admin -d ekyc` | §7. Postgres holds the audit chain; do not let it restart casually. |
| 4 | **Redis is reachable** | `docker exec ekyc-redis redis-cli ping` → `PONG` | **The rate limiter fails open with a bounded ceiling** (§4.3). The platform keeps serving; the alarm `ekyc.rate.limit.degraded` tells you the ceiling is in play. |
| 5 | **Kafka is up and the consumer group is advancing** | `docker exec ekyc-kafka /opt/kafka/bin/kafka-consumer-groups.sh --bootstrap-server localhost:9092 --describe --group <group>` | The lag alert fires (§5). |
| 6 | **Prometheus is scraping all three targets** | Grafana → *Status* → *Targets*, or `curl -s localhost:9090/api/v1/targets` | A target DOWN means a whole panel set is empty. §3.2. |
| 7 | **The DLT is empty** | Grafana → *ekyc-the-worker* → the DLT panel | 🔴 **The DLT panel is empty even when the DLT is not** — F-3. Use the manual check in §4.1 until F-3 is fixed. |
| 8 | **The outbox backlog is not growing** | Grafana → *ekyc-the-worker* → the outbox panel | 🔴 Same — see §4.1 for the manual substitute. |
| 9 | **The audit chain verifies** | 🔴 **Nothing verifies it** — F-4. Use the manual check in §4.2. | §4.2. |
| 10 | **No case has aged past the red threshold** | The bank's case-ageing report | The bank escalates to L2. You support the escalation, not the queue. |

### 1.2 — The one diagnostic worth knowing by heart

**The api's health check hangs when redis is down, and does not hang when the database is
down.** This is measured, not folklore.

**What was measured on 08 Dec 2026** (finding F-03, in 10.6's findings list):

| State | `/actuator/health` |
|---|---|
| Healthy | `UP` in **1.05 s** |
| **Redis unreachable** | **hung past 20 s**, then `503` with `{"status":"DOWN"}` |
| Before the F-03 fix | **60.02 s** |

**So: a health check that takes 18–60 seconds and then says `DOWN` is a redis problem,
not a database problem.** The fix gave the Lettuce client a **500 ms** command timeout
and a bounded connection pool. The end-to-end time went **60.02 s → 18 ms**.

**Why it matters to an operator.** A health check that takes a minute is a health check
that times out in your monitoring, so the monitoring reports "down" for a service that is
merely degraded — and the incident you open is the wrong one.

### 1.3 — The bank's daily checks are not yours

The bank's reviewers have their own daily checklist, and their operations lead has one
too — both in `ekyc-api/docs/pilot-operating-procedure.md` §11. **Do not duplicate
them.** The bank's operations lead checks the **case queue**; you check the **platform**.
The one line that bridges the two is in the bank's checklist:

> ☐ *"Confirm the webhook receiver is still healthy (deliveries arriving, signature
> rejections near zero)."*

**When the bank reports that the webhook receiver is unhealthy, the first question is
whether anything was ever delivered.** The platform's `webhook_deliveries` table is the
record of what the platform believes it sent. **If that table is empty, the platform
never sent anything** — which is a different incident from "the delivery failed", and it
is fixed differently.

**🟢 F-5 IS CLOSED** (09 Dec 2026). The platform now delivers, and a bank holding the
tenant's own secret accepts the delivery — measured live, in both directions. **So an
empty `webhook_deliveries` table now means something has changed since the last
delivery** — the consumer is not running, or no event has been published — rather than
"the platform has never delivered anything".

---

## 2. The escalation path

### 2.1 — Who escalates to whom

**The bank's path** (from `pilot-operating-procedure.md` §6 — do not restate it here, it
is theirs):

| Level | Who | For what | Response |
|---|---|---|---|
| **L1** | the reviewer's team lead | a case that has aged past the red threshold; a refusal that looks wrong | same business day |
| **L2** | the bank's operations lead | a case that has waited 3 business days; a systemic issue | within 1 business day |
| **L3** | the platform team | anything the bank cannot resolve | via the bank's technical contact |

**Your path, internally:**

| Level | Who | For what |
|---|---|---|
| **P1** | the platform engineer on call | 🔴 **There is no named on-call person** — see §2.2. Until one exists, P1 is *whoever is closest to the terminal*. |
| **P2** | the platform lead | a P1 that has run more than 30 minutes without a diagnosis |
| **P3** | the product owner | a P1 that needs a **product** decision — accepting a risk, changing a limit, disabling a feature |

### 2.2 — 🔴 The on-call contact does not exist

**There is no on-call rota, no named responder, and no phone number.** This is measured:
`grep -rn -i "on-call\|oncall\|rota"` across the docs and source returns **only false
positives** — the word *"rotate"* inside API-key rotation and password rotation.

**There is also no Alertmanager.** `find -iname "*alertmanager*"` in
`ekyc-platform-infra` returns nothing, so Prometheus's rules fire into its default
`localhost:9093` target and **nowhere is routed**. The 11 alert rules all carry
`runbook:` annotations — good — but **no alert names a person**, so an alert that fires
at 03:00 during a holiday wakes nobody.

**What this means operationally, and it is not a small thing:** until a rota is written
and Alertmanager is configured, **the platform has no alerting.** The Grafana dashboards
are for a human who is already looking. The daily check in §1.1 is therefore **not
optional** — it is the platform's entire detection mechanism.

### 2.3 — What an escalation from the bank must carry

The bank's operating procedure already tells its staff what to send. **Your half is to
be able to act on it.** A request that carries the `requestId` is usually answerable in
one round trip; a request without it usually costs a round trip on its own.

**What you can do with each piece:**

| The bank sends | What it lets you do |
|---|---|
| **`applicationId`** (the case id) | Find the case, its status history and its decisions. |
| **`requestId`** | Find the exact request in Loki, across the api and the worker. **This is the single most useful field.** |
| **`error.code`** | Distinguish *"the platform refused"* from *"the platform broke"*. The codes are a closed vocabulary — `review.stale_write`, `review.four_eyes_violation`, `review.forbidden_role`, `review.illegal_transition`, `auth.password_change_required`. |
| **Expectation vs. outcome** | Tells you whether it is a data problem or a logic problem. |
| **Whether it reproduces** | Decides whether you are looking at a data issue or a code path. |

### 2.4 — 🔴 One escalation class you cannot currently answer

**These are the escalations the pilot will generate, and today you cannot close them.**

| The bank will say | The honest answer today |
|---|---|
| *"We never received your webhook."* | 🟢 **Now answerable.** The platform delivers — F-5 is closed, measured live in both directions. **Go to `webhook.webhook_deliveries` first** (§1.3). An empty table means nothing was ever sent; a `PENDING` row means it is in flight; a `FAILED` row carries the reason in `error`. **Then** check the bank's receiver. |
| *"Your audit trail shows a broken link."* | 🔴 **Nothing verifies the chain** — F-4 — so nothing would have reported a break. If the bank is reading the chain itself, the chain may be fine; the *platform* is not checking. Use §4.2. |

**Say this plainly.** A pilot bank that is told "we are looking into it" for an incident
whose cause is already known will escalate again tomorrow. The cause above is
**known, named, and on the pilot checklist.**

**🟢 THE WEBHOOK ESCALATION HAS A NEW FIRST STEP, AND IT IS NOT "ASK THE BANK".** The
platform's delivery table is authoritative for what the platform believes it sent. **Read
it before the bank does.** The three states are different incidents:

| What the table shows | What it means | What to do |
|---|---|---|
| **No row for the event** | The platform never attempted a delivery | Check the consumer is running, then check the endpoint exists and is `ACTIVE` |
| **`PENDING`** | The delivery is in flight, or awaiting its next retry | Check `next_attempt_at`; the retry schedule owns it |
| **`FAILED`** | Every attempt failed | The `error` column says why — a transport failure, a non-2xx, or an exhausted schedule |

---

## 3. Reading the dashboards

### 3.1 — What exists

**Eight Grafana dashboards** in `ekyc-platform-infra/grafana/dashboards/`:

| Dashboard | What it is for |
|---|---|
| `ekyc-platform-overview` | The top-level view — traffic, error rate, latency |
| `ekyc-infrastructure` | Postgres, Kafka, Redis, JVM |
| `ekyc-the-pilot` | The pilot-specific view — cases, funnel, outcomes |
| `ekyc-the-audit-chain` | The audit chain's health — 🔴 **empty until F-3 is fixed** |
| `ekyc-the-worker` | The worker's own metrics — DLT, outbox, consumer — 🔴 **empty until F-3 is fixed** |
| `ekyc-journey-funnel` | Where customers drop out of the journey |
| `ekyc-step-latency` | Per-step latency |
| `ekyc-tenant-activity` | Which tenant is using the platform, and how much |

### 3.2 — 🔴 Which panels are empty, and why

**After the infra fix in this task, all three Prometheus scrape targets report UP** — the
worker's target had been DOWN for the life of the stack, and it is now UP.

**But "UP" is not "has data".** With the JMX exporter attached, the worker serves
**44 metric families in total** — **36 JVM/process** (`jvm_memory_*`, `jvm_gc_*`,
`jvm_threads_*`, `process_*`) and **8 of the exporter's own** — with
`jmx_scrape_cached_beans = 0`. **On 08 Dec 2026 that was the whole story: the worker
exported no platform metrics at all.**

**As of 09 Dec 2026 the worker serves a SECOND endpoint — 9405 — with the platform's own
`ekyc_*` meters**, because the JMX route cannot carry them: Micrometer's JMX registry
folds a tagged meter's tags into the MBean **name**, and the exporter cannot turn text in
a name back into a **label** (F-2/F-3).

**So, concretely:**

| Panel family | Status | Why |
|---|---|---|
| `jvm_*`, `process_*` | ✅ **Has data** | The JMX exporter serves JVM MBeans. |
| `ekyc_*` (the worker's Micrometer gauges) | ✅ **Has data** | The worker serves its Micrometer **Prometheus** registry over HTTP on **9405** — the JMX route cannot carry them, because Micrometer's JMX registry folds a tagged meter's tags into the MBean **name** (F-2/F-3). |
| `ekyc_dlt_messages_total`, `ekyc_dlt_depth` | ✅ **Has data** | The worker now serves its Prometheus registry on **9405** — **1** and **17** series respectively (F-2/F-3; re-measured 09 Dec 2026). |
| `ekyc_audit_chain_verified` | ✅ **Has data** | **1 series**, and the gauge **starts at 0** now — and a job verifies it every five minutes (F-4). |
| The api's `http_server_requests_*` | ✅ **Has data** | **`_bucket` exists** — **138 bucket series** — so a percentile can be computed (F-7). |
| Postgres `pg_*` | ✅ **Has data** | Scraped directly. |

**The operational consequence, as of 09 Dec 2026:** the worker's own metrics now arrive,
the API's histogram buckets now exist, and **all eleven alerts can fire** (ten have
their metric present; `ApiErrorRateHigh` is dormant, waiting for a 5xx). **What is left
is that nobody is watching** — no rule names a paged person, no Alertmanager
configuration exists, and there is no on-call roster. **Until that is fixed, the
dashboards are still not the detection mechanism** — §1.1's manual checks are.

**On 08 Dec 2026 this paragraph said something much darker:** *"`ekyc-the-worker` and
`ekyc-the-audit-chain` are two dashboards that will show 'no data' … seven of the eleven
alert rules therefore cannot fire."* **That was measured, and it was true, and it is no
longer true** — the fixes merged and the count was re-measured rather than carried
forward.

### 3.3 — The 11 alert rules, and which can fire

**RE-MEASURED 09 DEC 2026**, after `ekyc-worker` PR #34 (`48ef401`) and `ekyc-api`
@ `59bcde4` were merged. The probe is unchanged — **query the metric each rule READS**,
not the thresholded comparison — and the result moved a great deal.

| Alert | Severity | Fires today? | Why |
|---|---|---|---|
| `KafkaConsumerLagHigh` | warning | ✅ **Yes** | `kafka_consumer_topic_records_lag` — **1 series**, `topic="audit_event"` (F-8) |
| `KafkaConsumerLagGrowing` | warning | ✅ **Yes** | the same metric — **1 series** |
| `OutboxBacklogGrowing` | critical | ✅ **Yes** | `ekyc_outbox_unpublished_rows` — **1 series** |
| `OutboxOldestEventStuck` | critical | ✅ **Yes** | `ekyc_outbox_oldest_unpublished_age_seconds` — **1 series** |
| `DeadLetterMessagePresent` | critical | ✅ **Yes** | `ekyc_dlt_messages_total` — **1 series**, `domain="audit.event"` |
| `AuditChainVerificationFailed` | critical | ✅ **Yes** | `ekyc_audit_chain_verified` — **1 series**, and the gauge **starts at 0** now (F-4) |
| `ApiErrorRateHigh` | warning | 🟡 **Dormant** | the rule matches `status=~"5.."`. **The metric exists and the rule is alive on `_count`** — the ratio's *denominator* returns **1 series**; only its *numerator* is empty, because no 5xx traffic has occurred. **One 5xx and it fires.** |
| `ApiLatencyHigh` | warning | ✅ **Yes** | `ekyc:http_latency_p95:rate5m` — **2 series**; the API now publishes **138 histogram bucket series** (F-7) |
| `PostgresConnectionPoolExhausted` | critical | ✅ **Yes** | `hikaricp_connections_pending` — live |
| `PostgresConnectionsNearLimit` | warning | ✅ **Yes** | `hikaricp_connections_*` — live |
| `JvmHeapPressure` | warning | ✅ **Yes** | the api's JVM — live |

**Ten fire. None can never fire. One is dormant.**

**🔴 AND THE HEADLINE CHANGED — AND IT CHANGED BECAUSE THE FIXES LANDED, NOT BECAUSE
SOMETHING WAS RE-WORDED.** On 08 Dec 2026 this table said *"three fire, seven can never
fire, one is dormant"*, and the consequence was that **nothing on this platform could
alert on a customer-visible failure**. On 09 Dec 2026, with the worker's metrics and the
API's histogram buckets merged, **every alert can fire** and the platform can alert on a
customer-visible failure.

**What remains is a person, not a commit:** none of the eleven rules names a paged
person, there is **no Alertmanager configuration**, and there is **no on-call roster**.
**An alert that fires into a file nobody reads is the same as an alert that cannot
fire.**

> **Correction to an earlier draft of this document, which said "five fire, four
> cannot".** The earlier claim was **not measured** — it was read off the expressions and
> assumed. **Querying every rule against the live Prometheus is what found the truth**,
> and the truth is worse: the two Kafka-lag alerts, the API's latency alert and the
> API's error-rate alert were all listed as firing, and **none of them can.** A count is
> a measurement, not a narrative (D157).

> 🔴 **SECOND CORRECTION, same day, and it is the more instructive one.** The draft above
> then said **"three fire, eight do not"**, listing **`ApiErrorRateHigh` among the eight
> that cannot fire. That was also wrong**, and it was wrong **because of how it was
> measured**: each alert's **thresholded expression** was evaluated
> (`ekyc:http_error_ratio:rate5m > 0.05`, `hikaricp_connections_pending > 0`, …).
> **That measures "is it firing right now", not "can it ever fire"** — and every alert
> whose condition is currently false returns an empty vector, *including the healthy
> ones*. Probed that way all eleven look dead, which is plainly wrong.
>
> **The correct probe looks at the metric the rule READS.** Measured that way:
>
> | Probe | Result |
> |---|---|
> | `ekyc:http_error_ratio:rate5m` | 0 series |
> | its **denominator** — `sum by (uri) (rate(http_server_requests_seconds_count{job="ekyc-api"}[5m]))` | **2 series** ✅ |
> | its **numerator** — the same with `status=~"5.."` | 0 series |
> | the label set on `http_server_requests_seconds_count{job="ekyc-api"}` | `uri`, `method`, **`status`**, `outcome`, `exception` — the live series carry `status="200"` |
> | `count by (__name__) ({job="ekyc-worker"})` | **50 distinct metric names; `ekyc_*` = 0** |
>
> **So `ApiErrorRateHigh` is DORMANT, not dead.** The metric is published, the rule is
> wired, and the condition has simply never been true — **one 5xx response would make it
> fire.** Reporting it as dead would have sent someone to fix a system that works.
>
> **The headline does not change: nothing on this platform can currently alert on a
> customer-visible failure** — because all three live alerts watch *infrastructure*, and
> the one customer-visible alert that is merely dormant has never had anything to fire
> on. **But the dormant one is not a defect, and the seven that can never fire are.**

**🔴 The trap that hid this: every rule reports `health: ok`.** Prometheus evaluates an
empty result *successfully* — "the expression matched nothing" is not an error. **A
rule's health says the rule was evaluated, not that it can fire.** Reading
`/api/v1/rules` and seeing `ok` eleven times is exactly how seven dead alerts can sit in
a file and look healthy.

**🔴 A dormant metric and a dead rule look identical from Prometheus.** Two of the
absent metrics — `ekyc_rate_limit_rejections_total` and
`ekyc_journey_step_completions_total` — are **dormant, not dead**: both have live
callers (`RateLimitFilter.java:267`, `StepEngine.java:209`) and will appear the moment
a rate limit is rejected or a step completes. **Dormant** means the producer exists;
**dead** means the series can never appear because no producer publishes it. **They need
opposite responses**, and the distinction is only visible by reading the source.

**Every rule carries a `runbook:` annotation** — a short, specific, useful one. That is
the best part of the alert file and it is worth preserving.

**One runbook is not actionable.** `AuditChainVerificationFailed` says *"Run the audit
chain verification and find the row that breaks it."* **Nobody can run it** — there is no
route, no CLI and no scheduled job (F-4). **A critical alert whose runbook instructs an
action that cannot be performed is worse than no alert**, because it teaches the operator
that the alert is a false alarm.

### 3.4 — Reading a panel

**The two mistakes worth naming, because both are invisible:**

**"No data" is not "zero".** A panel with no data means the metric was never exported.
**A panel showing `0` means the metric was exported and the value is zero.** These are
completely different situations and they need opposite responses: *no data* means the
instrument is broken, *zero* means the thing you are watching has not happened. **The
DLT panel currently says "no data" when the DLT may be full.**

**A `0` on the audit-chain gauge means nothing today.** The gauge's initial value is `1`
— "verified" — so a chain that has never been checked reports healthy. **Do not read
`ekyc_audit_chain_verified == 1` as good news until F-4 is fixed.**

---

## 4. The DLT, and the audit chain

### 4.1 — 🔴 What to do when the DLT has messages

**First, the honest fact: the DLT panel cannot show you anything today** (§3.2). So the
manual check is:

```bash
# 1. Are there dead-letter topics with content?
docker exec ekyc-kafka /opt/kafka/bin/kafka-topics.sh \
  --bootstrap-server localhost:9092 --list | grep '\.dlt$'
# 17 .dlt topics exist — that is the expected shape, not a finding.

# 2. For each one, read the last few messages.
docker exec ekyc-kafka /opt/kafka/bin/kafka-console-consumer.sh \
  --bootstrap-server localhost:9092 \
  --topic <domain>.dlt \
  --from-beginning --max-messages 5
```

**There are 17 `.dlt` topics** — one per domain. **An empty topic is healthy. A topic
with messages is a real event that was not processed.**

### 4.2 — 🔴 And what happens if you try to put something *into* the DLT

**This is finding F-6, and it is the most important thing in this section.**

**Every dead-letter publication fails.** `DltValueSerializer` builds its own
`JsonSerializer` and calls `.noTypeInfo()` on it, which sets `setterCalled = true`; the
worker's `application.yml` sets `spring.json.add.type.headers: false`, so the config key
**is present**; and Spring Kafka's `JsonSerializer.configure()` **asserts** in exactly
that state. **The assertion fires and the publication fails.**

**What that means in practice:** a message that has exhausted its retries **fails to be
written to the DLT**. The `for: 0m` on the `DeadLetterMessagePresent` alert means the
alert fires on the *first* dead letter — so a DLT message means *"something reached the
dead letter"*, and it is the platform's **last line of defence**.

**So, if you find DLT messages today:**

1. **Do not assume the payload is recoverable.** Check whether the message is intact.
2. **The event is likely still lost.** If the dead-letter write itself failed, the
   payload may never have been parked anywhere.
3. **This is a known, fixed-in-principle defect.** The fix is **one line** — construct
   the serializer without calling a setter. It is **proved** (D110: the unfixed build
   fails with the exact production error; the fixed build passes) and **handed off** in
   `WORKER-HANDOFF.md` §F-6.
4. **Until it is merged, the DLT is not a safety net.** Treat every DLT message as a
   **potential data loss**, and escalate it to P2 immediately — do not wait for the daily
   check.

**Why the event path is unaffected, if you go looking.** The same `.noTypeInfo()` appears
in the event publisher, but there it is applied to Spring Boot's **auto-configured**
`JsonSerializer`, whose `setterCalled` is `false`. Same idiom, different outcome.

### 4.3 — 🔴 How to check the audit chain by hand, today

**Nothing verifies the chain automatically** (F-4). `AuditService.verify()` has **no
caller in main source**, and the gauge starts at `1` — "verified".

**But the check itself is sound, and it works.** `verifyChain` performs the five-point
verification: **payload hash, row hash, link, gap, genesis**. And 10.7 ran it against
**125 real audit rows across three tenants** and asserted **1 genesis row and 0 broken
links**.

**So the manual check is.** The chain's columns are `client_id`, `sequence_number`,
`previous_hash` and `event_hash`.

**Two details that will trip up a hand-written query:**

- **The genesis row is `sequence_number = 1`, not "the row with a NULL
  `previous_hash`".** The genesis row's `previous_hash` is **64 zeros**, not NULL —
  measured: `sequence_number 1 | prev 000000000000 | prevlen 64`. A query that looks for
  `previous_hash IS NULL` finds **no genesis row at all** and reports `0`.
- **The link is checked with `lag()` over `sequence_number`,** not by comparing
  `previous_hash` to a stored predecessor.

**The authoritative queries — these are 10.7's, verbatim, and they have already been run
against this schema:**

```bash
# Run as the TENANT role, with app.client_id set. Not as the superuser.
PGPASSWORD=ekyc_local_dev psql -X -q -t -A -h localhost -p 5432 \
  -U ekyc_workflow_app -d ekyc -c \
"BEGIN; SELECT set_config('app.client_id','8f2a1b3c-4d5e-4f60-8a7b-9c0d1e2f3a4b',true);
   WITH visible AS (
     SELECT sequence_number, event_hash, previous_hash,
            lag(event_hash) OVER (ORDER BY sequence_number) AS prior_hash
       FROM workflow.case_audit_view
      WHERE correlation_id LIKE 'corr-audit-%')
   SELECT count(*) FROM visible
    WHERE sequence_number > 1 AND previous_hash IS DISTINCT FROM prior_hash;
 COMMIT;"
# EXPECTED: 0
```

```bash
# Genesis: exactly one row at sequence 1.
PGPASSWORD=ekyc_local_dev psql -X -q -t -A -h localhost -p 5432 \
  -U ekyc_workflow_app -d ekyc -c \
"BEGIN; SELECT set_config('app.client_id','8f2a1b3c-4d5e-4f60-8a7b-9c0d1e2f3a4b',true);
   SELECT count(*) FROM workflow.case_audit_view
    WHERE correlation_id LIKE 'corr-audit-%' AND sequence_number = 1;
 COMMIT;"
# EXPECTED: 1
```

**Expected together: `broken_links` = 0 and `genesis_rows` = 1.**

> ### 🔴 Run these as the TENANT role, not as `ek_admin`
>
> **This is the single most important detail on this page, and it is measured.**
>
> The **same query**, run two ways against the same deployed database:
>
> | Run as | broken links | genesis rows |
> |---|---|---|
> | `ek_admin` (superuser) | **106** | **3** |
> | `ekyc_workflow_app` with `app.client_id` set | **0** | **1** |
>
> **The superuser sees every tenant's rows.** `ek_admin` is not subject to the forced
> row-level security, so the query reads the whole table — three tenants' chains
> interleaved — and reports 106 broken links and three genesis rows for what is actually
> **three healthy chains**.
>
> **A superuser-run chain check will always say the chain is broken, and it will be
> wrong.** If you take one thing from this manual, take this: **run the chain check as
> the tenant role.**
>
> It is also why 10.7's script has a `tenant_psql` helper rather than calling `psql`
> directly — and why its comment warns that the helper's `set_config` **prints its own
> row**, so the answer is the **last** line of the output, not the whole thing. Reading
> the whole output is the failure that once made a check report *"8f2a1b3c-... rows
> belonging to ANOTHER tenant are visible"* when the true answer was **zero**.

**Why "two genesis rows" is the failure mode worth knowing.** It means another tenant's
chain leaked into this one's visible trail — an isolation break, not a corruption. 10.7's
script says so in its own words, and that is why the genesis count is checked per tenant
rather than once across the whole table.

> **Use 10.7's script rather than these queries where you can.** These two checks are the
> *link* half of the verification. The full `verifyChain` also recomputes the **payload
> hash** and the **event hash** from the row's own contents — which is what catches a row
> whose *contents* were edited, as opposed to a row whose *link* was broken. The script
> (`scripts/verify-10.7-isolation.sh`, CHECK 4) runs the full thing, and it also runs as
> the correct tenant role rather than as the superuser — **which matters**, because a
> superuser bypasses the RLS that the check is partly about.
>
> **The queries above are written against 10.7's fixture data** (`correlation_id LIKE
> 'corr-audit-%'`). Against real pilot data, **drop the `correlation_id` filter** so the
> whole chain is checked.

### 4.4 — 🔴 When the audit chain is broken

**If `broken_links` is not zero:**

1. **Do not repair the rows.** An audit row that is edited is evidence of tampering, and
   repairing it destroys the evidence. **This is the alert's own instruction:** *"Do NOT
   ignore this… If it was tampering, escalate."*
2. **Escalate to P3 immediately** — the product owner — and to the bank's compliance
   contact. **A broken audit chain is not an operational incident; it is a reportable
   one**, and the decision about who is told is not the operator's to make alone.
3. **Preserve the evidence** — take a copy of the affected rows and the surrounding
   chain before anything else touches the database.
4. **Do not restart the worker** hoping it re-verifies. Nothing re-verifies (F-4).

---

## 5. How to re-run the scenario suite

### 5.1 — Where the scenarios live, and the honest caveat

**The 22 scenarios are split across two repos:**

| Suite | Where | How many | Command |
|---|---|---|---|
| API scenarios | `ekyc-api` — `*ScenariosIT` (11 classes) | **70 tests** | `./mvnw test -Dtest='*ScenariosIT' -DfailIfNoTests=false` |
| Worker integration | `ekyc-worker` — failsafe reports | **292 tests** | `./mvnw verify` |

**Measured on 08 Dec 2026, re-measured 09 Dec 2026: 70 API tests and 292 worker tests, 0 failures, 0 errors,
0 skipped.**

**🔴 Read the count from the XML, not the `.txt`.** The worker writes two report
formats, and they do not agree. On 08 Dec 2026 the **`.txt` files totalled 253** while
the **`.xml` files totalled 283** — a **30-test gap** *(re-measured 09 Dec 2026: the
`.xml` files now total **292**, because F-4's new integration class added nine cases;
the gap itself is unchanged.)* The gap is not two failing
classes; it is that `OcrCorrectionServiceIT.txt` and `RiskServiceIT.txt` both report
**`Tests run: 0`**, while their `.xml` counterparts report **13** and **17** with every
test case present. **A `.txt` that says "Tests run: 0" and shows no failures looks
exactly like a suite that was skipped**, and summing it undercounts by 30 (D157). Count
from the XML:

```bash
cd ~/Projects/eKYC/ekyc-worker
python3 - <<'PY'
import glob, xml.etree.ElementTree as ET
t = f = e = s = 0
for p in glob.glob('target/failsafe-reports/TEST-*.xml'):
    r = ET.parse(p).getroot()
    t += int(r.get('tests', 0)); f += int(r.get('failures', 0))
    e += int(r.get('errors', 0)); s += int(r.get('skipped', 0))
print(f"tests={t} failures={f} errors={e} skipped={s}")
PY
# EXPECTED on 08 Dec 2026: tests=283 failures=0 errors=0 skipped=0
```

**Read this before you trust the result.** 🔴 **Each scenario IT spins up its own
`PostgreSQLContainer`.** So a green run proves the *code* behaves correctly against a
database it created itself. **It says nothing about the deployed database** — not about
the roles it actually has, not about the tenant rows it actually holds, not about the
migrations it has actually applied. **A green scenario suite is not evidence that the
deployed platform works**, and the pilot checklist's condition 1 says so explicitly
(*"all 22 scenarios green in the deployed environment, **not just locally**"*).

**What proves the deployed database works is 10.7's script** (§5.3), which runs against
the live database with real data.

### 5.2 — Running the API scenarios on the host

```bash
cd ~/Projects/eKYC/ekyc-api
./mvnw test -Dtest='*ScenariosIT' -DfailIfNoTests=false
```

**The `target/` permission trap — read this before you run it.**

The API container builds as **root** into `/app/target`. `/app` is the **host's** source
tree. So without the fix in this task, the container's build products land in the host's
`target/` **owned by root**, and a host-side `mvnw` run then fails with:

```
copying .../V7__grant_publisher_outbox.sql failed with
FileSystemException: ... Operation not permitted
```

**Measured on 08 Dec 2026: 469 root-owned files in `ekyc-api/target`, 460 in
`ekyc-worker/target`.** And `chown` **fails on this host** — there is no `CAP_CHOWN`.

**The fix is in this repo** (`docker-compose.override.yml`): named volumes `api-target`
and `worker-target` are mounted at `/app/target`, so the container's build products land
in the container's own volume and never touch the host's tree.

**Verified:** a file written to `/app/target` *inside* the container does **not** appear
on the host. If you hit the permission error anyway, the volume is not mounted — check
that the override file is in the compose invocation.

### 5.3 — Running the isolation checks against the deployed database

**This is the suite that proves something about the deployed environment.**

```bash
cd ~/Projects/eKYC/ekyc-platform-infra

# The stack must be up
docker compose --profile dev up -d
docker compose --profile dev ps          # every row must say Up

# Load the dataset (idempotent — running it twice changes nothing)
docker exec -i ekyc-postgres psql -U ek_admin -d ekyc \
  < scripts/seed-10.7-real-data.sql

# Run the checks
./scripts/verify-10.7-isolation.sh
```

**Measured on 08 Dec 2026: 91 checks run, 0 failed, 0 skipped.**

**Exit codes:** `0` = all passed · `1` = at least one check failed · `2` = the script could
not run (preflight failed — stack down, or the database unreachable).

**A note on how to read a green run.** Every check in that script has a **positive
control** — a check that returned zero because the role was broken or the table was empty
would also pass, so the control is what makes the negative mean something. **A green run
of 10.7's script means the isolation holds.** It does **not** mean the 22 scenarios pass
against the deployed database, because they do not run there (§5.1).

### 5.4 — The bug that made five checks lie

**Worth knowing, because you will write checks of this shape.** 10.7's own script had
five defects, all found and fixed (D177). The worst one:

```bash
local rc=0
OUT=$( { psql ...; rc=$?; } )    # rc is ALWAYS 0 — the assignment happened in a subshell
```

**Capturing an exit code inside a command substitution silently loses it.** The
assignment happens in the subshell and never reaches the caller. Measured:

```
{ false; rc=$?; }            -> rc=1   (no subshell: correct)
OUT=$( { false; rc=$?; } )   -> rc=0   (subshell: the assignment never reached the caller)
```

**What it caused:** all five cross-schema denial checks reported *"the module boundary is
broken"* for boundaries that were **holding** — with the server's own
`permission denied for schema document` printed right beside the failure verdict.

**The rule that came out of it:** when a check and the platform disagree, **the first
suspect is the check.** And carry the exit code **in the captured output**, behind a
sentinel, so the output and the code cannot disagree.

**And the second rule:** a check that ran **zero assertions** is not a check. 10.7's
rate-limiter check skipped silently because `redis-cli` was not on the host, and the run
reported *"0 failed, 0 skipped"* while that check had asserted nothing. **A skip and an
empty pass look identical in a summary line.**

---

## 6. The rollback plan

🔴 **No rollback plan existed** — this section is written by this task, and it is
**unvalidated**, because there is no deployed environment to roll back (F-1).

**The prompt's condition:** *"a rollback plan exists — what happens if we must disable
the platform mid-pilot"*. **The plan has to answer six questions**, and they are answered
here in outline. **What is missing is a rehearsal** — an unvalidated plan is a plan that
will not work under pressure.

| Question | The answer |
|---|---|
| **How is the platform disabled?** | Stop the api and the worker, and leave Postgres up. **Do not stop Postgres** — it holds the audit chain, and a database that is restarted is a database whose state you now have to reason about. `docker compose stop api worker`. |
| **What happens to sessions in flight?** | A customer mid-journey is **stranded**: the hosted flow page stops loading, and the session stays open until its 24-hour expiry. **The session token is still valid once the api is back**, so the journey resumes if it is restored inside 24 hours. **Tell the bank's operations lead before the disable, not after** — a customer stuck on a loading page with no message is a support call. |
| **What happens to queued reviews?** | The **reviews are not in the api's memory** — they are rows in Postgres, with a status and a version. The queue survives the disable untouched. **A reviewer's unsaved draft does not survive** — but the draft is only in the browser, and the stale-write guard means a decision on a stale version is refused rather than applied. |
| **What happens to audit rows?** | **Nothing — they are in Postgres, and Postgres stays up.** The audit chain is append-only and the audit rows are the platform's record of what it did. **Do not delete them. Do not "clean up" a tenant's data as part of a rollback** — that is a separate decision with its own approval. |
| **How is it re-enabled?** | `docker compose start api worker` — the api waits for the migrations (the `SchemaReadyGate` latch), and the worker resumes its consumer groups from their committed offsets. **The worker replays the outbox**, so events queued while it was down are published. |
| **Who is authorised, and who is told?** | **P3 — the product owner** — authorises. The bank's **operations lead** and **technical contact** are told **before**, not after. The bank's *reviewers* need nothing: their queue is intact and their cases are intact. |

**The one thing that is NOT covered by this plan, and it is the important one:** 🔴 **the
events.** The worker's outbox holds unpublished events; it publishes them on restart.
**But a dead-lettered message is not replayed by a restart** — it needs a deliberate
replay (§4.1), and 🔴 **today the DLT write itself fails** (F-6). **So a rollback during
a period of DLT activity can lose events.** That is the sharpest edge in this plan.

**Before the pilot, this plan must be rehearsed once** — on a non-production stack, with
a session in flight and a case in the queue. **An unrehearsed rollback plan is a plan
with an unknown number of bugs in it.**

---

## 7. When something breaks: the first five minutes

**A triage order, so the first five minutes are not spent guessing.**

1. **Which layer?** `docker compose ps` — is a container down, or is everything up and
   the behaviour wrong? **A container that is Up but restarting is a different incident
   from a container that is down.**
2. **If the api is unhealthy,** check the timing (§1.2): **18–60 seconds and then DOWN
   = redis.** Then `docker exec ekyc-redis redis-cli ping`.
3. **If the worker is down,** its logs are where the cause is:
   `docker compose logs --tail 200 worker`.
4. **If the api is up and the behaviour is wrong,** find the request by `requestId` in
   Grafana → *Loki*. The api and the worker both log the correlation id, and the same id
   is in the `audit_events` row. **This is the fastest path to a diagnosis the platform
   has.**
5. **If the bank is asking about a webhook,** check `webhook.webhook_deliveries` **first**
   (§1.3) — an empty table means the platform never sent anything, and the investigation
   is not about the bank.

**And the two you cannot diagnose with a command:**

- 🔴 **"The chain is broken"** — §4.3 and §4.4. Do not repair rows. Escalate.
- 🔴 **"A message went missing"** — §4.2. The DLT is not yet a safety net.

---

## 8. What this manual does not cover

**Named, so that nothing here reads as a guarantee it is not.**

| Not covered | Why | Where |
|---|---|---|
| **The bank's reviewer workflow** | It is theirs | `ekyc-api/docs/pilot-operating-procedure.md` |
| **The bank's integration** | It is theirs | `ekyc-api/docs/pilot-integration-guide.md` |
| **A production topology** | There is none | checklist condition 2, F-1 |
| **An on-call rota** | It does not exist | §2.2 |
| **Alert routing** | There is no Alertmanager | §2.2 |
| **The worker's own metrics** | It exports none | §3.2, F-3 |
| **Automatic audit-chain verification** | Nothing calls it | §4.3, F-4 |
| **A working DLT** | Every write to it fails | §4.2, F-6 |
| **Webhook delivery** | 🟢 **Now delivered** — F-5 closed; §2.4 covers the remaining question of *why a particular delivery failed* | §2.4, F-5 |
| **A rehearsed rollback** | Never rehearsed | §6 |
| **Availability targets, DR, RTO/RPO** | Production hosting is undecided | `POST-PILOT-LIST.md` |

---

## 9. Related documents

| File | What it is |
|---|---|
| `PILOT-CHECKLIST.md` | The ten conditions, each measured. |
| `FINDINGS.md` | The seven findings, each with evidence, status and fix. |
| `POST-PILOT-LIST.md` | What is legitimately not a pilot blocker, each with a reason. |
| `STAFF-OPERATIONS.md` | **This document.** |
| `PILOT-COMMUNICATION.md` | What the bank is told. |
| `WORKER-HANDOFF.md` | The `ekyc-worker` fixes, with the proofs. |
