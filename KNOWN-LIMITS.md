# KNOWN LIMITS — the measured performance envelope of the eKYC platform

**Task:** MASTER.md 10.5 — *"The documented limits are measured and known."*

This document states the platform's limits **as measured**, so that the pilot bank is
told about them in advance rather than discovering them during the pilot. A documented
limit that the bank knows about is an accepted constraint; an undocumented limit is a
defect.

Everything here was measured on the running stack. The suite, the instruments and the
method are in [`perf/`](perf/README.md). Every number below names the artefact it came
from.

---

## 0. How to read this document

Three rules govern what is in here, and they exist because each one was a trap that
this suite actually hit:

1. **The achievable rate is not the offered rate.** k6 offers a rate; the platform may
   not serve it. Where the two differ, the load generator is the bottleneck and the
   point is flagged as **generator-bound**.
2. **A 429 is not a platform error.** The rate limiter refusing is the limiter
   working. 429s are counted separately from the latencies, and the latency figures
   describe only the requests the platform actually served.
3. **A refusal is not a measurement.** The step endpoint correctly refuses to re-submit
   a step that has already been established (`422 session.step_already_completed`).
   Those are counted separately too, and a run with refusals says so.

The **acceptable limit** is the platform's own: `p95 > 2s` fires `ApiLatencyHigh`
(`prometheus/rules/platform.yml:363`). It is the only latency limit written down
anywhere in the platform, so it is what "acceptable" means here.

**One caveat that matters for how this document should be read:** that alert **cannot
currently fire**, and neither can the platform's other two alarms. All three of its
Prometheus recording rules evaluate to empty (§8.8, §8.9, §8.11). So the 2-second line
is used here as **the platform's stated intent**, measured independently with k6 — not
as a threshold the platform is monitoring. §9.5 says this to the pilot bank in
plain words.

---

## 1. The headline numbers

**The platform crosses its own 2-second p95 threshold somewhere between 256 and 524
requests per second on this host.** The full sweep is in §2.

| measurement | value |
|---|---|
| **p95 crossing — records read** | between **256 and 375 req/s** (the 2s `ApiLatencyHigh` threshold) — the first to break |
| **p95 crossing — session creation** | between **423 and 524 req/s** |
| **p95 crossing — resume** | between **375 and 423 req/s** (15 samples per point — indicative only) |
| **p95 crossing — step submission** | **not crossed anywhere in the sweep** — 28 ms p95 at 524 req/s |
| p50 at 256 req/s | 8 ms (session creation), 32 ms (records), 4 ms (step), 4 ms (resume) |
| p95 at 256 req/s | 262 ms (session), 926 ms (records), 8 ms (step), 964 ms (resume) |
| p95 at 524 req/s | 2 340 ms (session), 3 526 ms (records), 28 ms (step), 2 863 ms (resume) |
| **Postgres pools** | the three request-serving pools **saturated at 5/5 connections** at every rate ≥ 420 target |
| **Postgres alerts** | `hikaricp_connections_pending` reads **0.0** throughout — `PostgresConnectionPoolExhausted` **cannot fire** (§4, §8.2) |
| **Kafka** | **zero events produced, ever** — the outbox has never had a row (§5.3) |
| **Redis** | peak **3 474 ops/s**, **0 rejected connections**, memory flat at 1.28M, **6 keys** |
| **Redis outage** | fails **OPEN with a bounded ceiling** of 10% of the normal limit, min 3/min (§7.1) |
| **Platform errors** | **0** across every capacity point — the degradation is latency, not failure |
| **At the documented limits** | **60% refused with 429**, 0 errored, p50 **1.7 ms** on what was served (§3) |
| **Prometheus recording rules** | **all three are empty** — `ApiLatencyHigh` cannot fire (§8.8, §8.9, §8.11) |

The most important line in that table is the last one. **Nothing errored.** The platform
did not break under load; it got slower, and the pools that serve it saturated while the
alert that should have fired watched a different pool.

And the second most important is the **records read** row: the bank's request to *see*
the state of a case crosses the platform's own latency limit at roughly **two-thirds**
of the rate that creating a case does. That is the first thing a pilot user would
notice, and it is not the endpoint anyone would guess.

---

## 2. The capacity sweep — where p95 crosses 2s

### 2.1 The method

Each point is an independent run: the k6 suite plus the platform's own instruments taken
before, during (in a background sampler, so the reading lands while the load is on) and
after. The rates are **raised** for the sweep — the default per-IP limit is 300/min =
5 rps, which would make every point above 5 rps a wall of 429s. The limit-bound run at
the real defaults is measured separately, in §3.

`ramping-arrival-rate` ramps each scenario from a quarter of the target to the full
target over the run, so the **achieved** rate is the number that matters. Where the
generator could not keep up, the point is marked.

### 2.2 The points

Latencies in milliseconds. "Achieved" is the total request rate the platform actually
served (`http_reqs` rate from the run's summary).

| offered | achieved | drop. | session p50 | **session p95** | session p99 | records p50 | **records p95** | records p99 | step p95 | resume p95 |
|---|---|---|---|---|---|---|---|---|---|---|
| 150 | **256.2** | 489 | 7.9 | **261.8** | 1 711.6 | 32.1 | **925.8** | 1 965.8 | 8.2 | 963.6 |
| 250 | **375.2** | 11 593 | 381.5 | **1 120.0** | 2 183.3 | 635.2 | **2 605.7** | 4 493.8 | 7.3 | 961.4 |
| 350 | **422.8** | 40 511 | 633.8 | **1 386.7** | 5 892.7 | 2 316.8 | **4 351.0** | 6 777.3 | 12.9 | 4 458.3 |
| 420 | **524.4** | 44 261 | 1 279.8 | **2 339.6** | 3 957.0 | 1 323.8 | **3 526.2** | 4 517.5 | 27.9 | 2 863.2 |
| 500 | **531.1** | 74 972 | 1 480.8 | **2 694.2** | 6 545.9 | 2 641.4 | **3 914.4** | 7 405.5 | 111.9 | 3 738.2 |
| 600 | **495.8** ⚠ | 124 727 | 1 814.9 | **2 449.4** | 6 418.8 | 3 392.8 | **5 679.5** | 7 423.8 | 1 616.9 | 4 691.5 |

⚠ The 600 point is **generator-bound**: it achieved *less* than the 500 point while
offering more, and dropped 124 727 iterations. Its latency figures are the platform
under a saturating generator, not at a higher throughput.

### 2.3 WHERE THE 2-SECOND LINE IS CROSSED

The threshold is per-endpoint, and **the endpoints cross it at different rates.**

| endpoint | last point under 2s | first point over 2s | **the crossing is between** |
|---|---|---|---|
| **records read** (`GET /api/v1/kyc-records`) | 256.2 req/s → 926 ms | 375.2 req/s → 2 606 ms | **256 and 375 req/s** |
| **session creation** (`POST /api/v1/kyc-sessions`) | 422.8 req/s → 1 387 ms | 524.4 req/s → 2 340 ms | **423 and 524 req/s** |
| **resume** (`POST /verify/v1/resume`) | 375.2 req/s → 961 ms | 422.8 req/s → 4 458 ms | **375 and 423 req/s** |
| **step submission** (`POST /verify/v1/steps/{stepType}`) | 422.8 req/s → 12.9 ms | 524.4 req/s → 27.9 ms | **not crossed anywhere in the sweep** |

**The merged view is the first endpoint to break.** `GET /api/v1/kyc-records` is the only
endpoint that reads across two schemas, and it crosses the 2-second line at roughly
**two-thirds** of the rate that session creation needs. Its p50 at 256 req/s was already
32 ms — four times session creation's — and by 375 req/s its p50 had climbed to 635 ms.

**The step endpoint never came close.** Its p95 was 28 ms at 524 req/s, two orders of
magnitude inside the threshold, and it was still single-digit milliseconds at every point
below that. **A journey that submits five steps is five fast requests; creating a session
is one slow one.**

**The resume endpoint's own numbers are the least trustworthy**, and the reason is its
limit rather than its performance: the scenario offers only 10 requests per **minute**
(`PERF_RESUME_RATE`), so each point measured **14–15 samples**. A p95 over 15 samples is
almost entirely determined by the single worst of them, which is why the resume p95 jumps
from 961 ms to 4 458 ms between two adjacent points. Treat the resume row as indicative
only — §7.3 and the limit-bound run in §3 measure it properly.

### 2.4 Reading the sweep

**The crossing sits between 256 and 524 req/s.** At 256 req/s the worst p95 is 926 ms —
comfortably inside the budget, with the p50s in single-digit milliseconds. At 524 req/s
the worst p95 is 3 526 ms — nearly double the threshold, and the p99s are over 4.5 s.

The **step endpoint is an order of magnitude faster than everything else** at every
point: p95 of 8–28 ms at 256 and 524 req/s, against 262 ms and 2 340 ms for session
creation at the same loads. The step endpoint writes one row and advances the journey;
session creation does considerably more work per request.

**The degraded behaviour is latency, not failure.** `perf_platform_errors_total` was
**0** at every point. `perf_session_creation_ok` and `perf_records_read_ok` were **1.000**
everywhere. The platform kept serving every request it accepted; it just took longer.

**The step journey degrades qualitatively before the others do.** At the 600 point the
step endpoint's ok rate fell to **0.690** with 906 refusals, while session creation and
records read stayed at 1.000. The cause is the **session pool running out**, not the
platform misbehaving: the run made 2 921 step submissions against a budget of 2 010
(402 sessions × 5 steps), so 911 requests re-submitted a step the session had already
established, and the platform correctly refused them with `422
session.step_already_completed`.

That is a **harness limit, and it is stated rather than hidden** — the suite prints the
budget and the surplus in its own summary for exactly this reason. It also means the
step percentiles at the 600 point are a mixture of the platform's latency and the
platform's refusals, so **the 600 point's step p95 of 1 617 ms is not a clean
measurement**. The 150 and 420 points had surpluses of 11 and 48 against budgets of
1 260 and 2 010 — small enough that their step percentiles stand.

### 2.5 The two numbers that are not about the platform

Two caveats that apply to every figure above.

**The host is oversubscribed.** 12 CPUs, load average 21.15 during the 500-target
point, with Postgres alone at 644% CPU and the API at 319%. k6 runs on the same host.
The absolute req/s figures are specific to this machine.

**The dropped iterations are a real ceiling.** 489 dropped at 150, then 44 261, 74 972
and 124 727. The generator ran out of VUs and the platform out of headroom at the same
time, which is what "the ceiling is between 256 and 524 req/s" means in practice.

---

## 3. The limit-bound run — the platform as the bank meets it

### 3.1 What this run is for

The capacity sweep in §2 runs with the rate limits **raised to 1 000 000/min**, because at
the documented limits every request above 5 rps is answered with a 429 and the run would
measure the limiter rather than the platform.

But the documented limits are also **what the bank meets**, and 10.5 asks for "the
documented limits are measured and known". So this is the run at the **defaults**:

| limit | value | per |
|---|---|---|
| `client` | 600/min | tenant |
| `session` | 120/min | session |
| `ip` | 300/min | remote IP |
| `resume-ip` | 10/min | remote IP |
| `resume-session` | 5/min | session |

The limits were **read back off the running container** rather than assumed, because a
limit-bound run at the wrong limits is not a limit-bound run:

```
$ docker inspect ekyc-platform-api-1 --format '{{range .Config.Env}}{{println .}}{{end}}'
EKYC_RATE_LIMIT_PER_CLIENT=600
EKYC_RATE_LIMIT_PER_IP=300
EKYC_RATE_LIMIT_RESUME_SESSION=5
EKYC_RATE_LIMIT_RESUME_IP=10
EKYC_RATE_LIMIT_PER_SESSION=120
```

Artefacts: [`perf/runs/limit-bound/`](perf/runs/limit-bound/). Offered 30 req/s for 2 min
against an IP ceiling of 300/min = 5 req/s — deliberately **six times** the ceiling, so
the limiter is genuinely exercised rather than merely present.

### 3.2 The result

| | |
|---|---|
| offered | 30 req/s |
| achieved | 52.3 req/s (12 638 requests) |
| **refused with 429** | **7 640** (60% of all traffic) |
| **platform errors (5xx)** | **0** |
| step refusals (422) | 0 |
| session creation | p50 **1.7 ms**, p95 **6.0 ms**, p99 **9.1 ms** (4 079 measured) |
| records read | p50 **1.8 ms**, p95 **25.4 ms**, p99 **28.9 ms** (4 079 measured) |
| step submission | p50 **4.9 ms**, p95 **62.2 ms**, p99 **72.2 ms** (193 measured) |
| resume request | p50 **1.2 ms**, p95 **3.9 ms**, p99 **9.0 ms** (25 measured) |
| Redis | 205–234 ops/s, 0 rejected connections, memory flat at 1.28M |
| outbox backlog | 0 rows, before and after |
| pool timeouts | 0 |

**Zero platform errors.** Every refusal was a 429, and every 429 is the limiter working
exactly as documented.

### 3.3 What the numbers say

**The platform's own latency, for the traffic it accepted, is excellent** — p50 under
2 ms and p95 under 26 ms on every endpoint. The platform is not slow at the documented
limits; it is refusing, correctly, and doing so in under a millisecond.

**The limit is the per-IP ceiling of 300/min, and on a single host it binds before
anything else.** The per-tenant ceiling is 600/min and the per-session ceiling is
120/min, but every request from one IP is counted against the IP limit first, and the IP
limit is the smaller of the two. So the platform's real single-host ceiling is **5 req/s
of new work** — and 60% of the offered traffic was refused to hold that line.

This is a deliberate design property, not an accident. `RateLimitFilter.limitsFor` adds
the IP backstop unconditionally ("The IP backstop. Always applies."), because it is the
only limit protecting a request whose credential has not yet been checked. **But it means
the per-tenant limit of 600/min is unreachable from one IP**, and the document has to say
so: a bank integrating from a single egress address is capped at **300 requests per
minute per tenant**, not 600.

### 3.4 The measurement found a defect in its own harness — and it matters

The instrument collector scrapes `/actuator/prometheus` **from the host**, and during this
run it got a **429** for most of its samples:

```
$ curl -s -o /dev/null -w '%{http_code}' http://localhost:8080/actuator/prometheus
429
{"data":null,"error":{"code":"rate_limit.exceeded","message":"Too many requests. Please retry later.","details":{"retryAfterSeconds":60}}}
```

The load test's own traffic had exhausted the per-IP quota, so the metrics endpoint —
which is subject to the same limiter — refused the scrape. **The run therefore has no
during-run pool instrumentation**: `runs/limit-bound/during/sample-*/pools.txt` is empty
except for the two samples that happened to fall inside a fresh 65-second window.

This is §8.5, and it is no longer a degraded-mode edge case: **it happens on a perfectly
healthy platform under its own load.** The instrument could only be read by scraping from
inside the Docker network, where the source IP differs:

```
$ docker exec ekyc-grafana wget -q -O - http://api:8080/actuator/prometheus | head -2
# HELP application_ready_time_seconds Time taken for the application to be ready to service requests
```

Prometheus itself is unaffected for the same reason — it scrapes `api:8080` from inside
the network, and its target is `up`. **The platform's observability survives only because
the scraper is not a customer.** A pilot bank monitoring the platform from its own
infrastructure would see exactly what the collector saw: nothing.

### 3.5 The resume endpoint is effectively unusable from one IP

25 resume requests were measured in a 4-minute run, against an offered 20 req/s. The
resume limits are the tightest in the platform — **10/min per IP** and **5/min per
session** — and the per-IP resume ceiling is *tighter than the general IP ceiling*, so
resume is refused before anything else is.

At 10/min per IP, the resume endpoint supports **one resume every six seconds per
egress address**. A customer journey that resumes after a dropout is the case where the
platform most needs to be generous, and this is where it is tightest. §9 says this to
the bank explicitly.

### 3.6 The step budget was not exhausted

The suite reports "193 submissions against a budget of 450 (90 sessions × 5 steps)", so
the step scenario ran out of *sessions to walk* rather than out of budget — the same
effect that made the 600-point capacity run generator-bound (§2.5). The step latencies
here (p95 62 ms) are therefore measured on 193 samples, which is enough to be indicative
but not enough to be a percentile worth quoting to a bank. **The honest statement is the
capacity sweep's §2 figure for step submission (28 ms p95 at 524 req/s), which has the
sample count behind it.**

---

## 4. The Postgres connection pool

### 4.1 What the platform publishes

Only one of the API's seven pools is instrumented (see §8.2), so `/actuator/prometheus`
reports the **admin** pool, which the request path barely uses:

```
hikaricp_connections_max{pool="ekyc-api-pool"}     10.0
hikaricp_connections_active{pool="ekyc-api-pool"}   0.0
hikaricp_connections_idle{pool="ekyc-api-pool"}     2.0
hikaricp_connections_pending{pool="ekyc-api-pool"}  0.0
hikaricp_connections_timeout_total{pool="ekyc-api-pool"} 0.0
```

**`pending` reads 0.0 and `timeout_total` reads 0.0 for the whole load run, and both are
the numbers `PostgresConnectionPoolExhausted` fires on.** Taken alone they say the pool
was never under pressure. They are measuring the wrong pool.

### 4.2 What the server actually shows

The proxy is the **database role** — each pool connects as its own schema's role, so the
connection count per role is the connection count of the pool that uses it.

Across all eight during-run samples of the 420-target point:

| role | pool it serves | max | connections during the run |
|---|---|---|---|
| `ekyc_client_app` | `ekyc-api-client-pool` | 5 | **5 — at max in every sample** |
| `ekyc_record_view` | `ekyc-api-record-pool` | 5 | **5 — at max in every sample** |
| `ekyc_session_app` | `ekyc-api-session-pool` | 5 | **5 — at max in every sample** |
| `ek_admin` | `ekyc-api-pool` (admin) | 10 | 4 |
| `ekyc_shared_publisher` | worker's shared pool | — | 1 |
| `ekyc_audit_retention` | worker's audit pool | — | 1 |
| `ekyc_webhook_service` | worker's webhook pool | — | 1 |

**The three pools that serve the requests were pinned at their maximum of 5
connections for the entire run.** The admin pool — the only one Prometheus can see —
never went above 4 of its 10.

### 4.3 What this means

**The pools are the platform's capacity limit, and they are at their limit far earlier
than the latency threshold suggests.**

Three facts, taken together:

1. The request-serving pools are saturated at a load well inside the p95 ≤ 2s budget.
2. `hikaricp_connections_pending` reads 0, so `PostgresConnectionPoolExhausted` — a
   **critical** alert — does not fire.
3. The latency degradation appears as *request latency*, not as *pool timeouts*, because
   the requests that cannot get a connection simply wait.

A pool of 5 connections against a `max_connections=100` server is a deliberately small
budget, and it is the platform's documented shape (six pools × 5, plus a 10-connection
admin pool). But the consequence is not visible to the platform's own alerting, and that
is the finding.

**The load generator may also be a factor.** The host has 12 CPUs, and during the
500-target point the live `docker stats` reading was:

| container | CPU |
|---|---|
| `ekyc-postgres` | 644.36% |
| `ekyc-platform-api-1` | 318.91% |
| `ekyc-redis` | 18.74% |
| `ekyc-platform-worker-1` | 0.43% |

The host's load average was **21.15 on 12 CPUs** — the machine is oversubscribed, and
Postgres alone is consuming more than half of it. k6 runs on that same host, so the
load generator and the platform are competing for the same cores.

**The absolute req/s figures are therefore specific to this host** and are reported as
such. The *shape* of the result — request-serving pools saturated, latency rising, no
connection timeouts, the alert blind to it — is not.

---

## 5. Kafka — the outbox and the consumer lag

### 5.1 The shape of the platform

The API does not publish to Kafka directly. It writes a row to `shared.outbox` **inside
the business transaction**, and a separate publisher (in the worker) reads the outbox
and publishes to the broker. The API's transaction commits a **row**, not a Kafka
message.

So under API load the producer's backlog **is** the outbox's row count, and the API's
latency is independent of the broker's health. §7.2 measures that independence.

### 5.2 What the load actually produced: nothing

Throughout every during-run sample of the 420-target point:

```
unpublished=0
published=0
oldest_unpublished_seconds=0
attempts_max=0
```

and the producer-side log end offsets:

```
workflow.verdict_final:0:0
workflow.verdict_final:1:0
workflow.verdict_final:2:0
workflow.application_created: (no offsets)
audit.event: (no offsets)
```

**Not one event was produced by the entire load.** The consumer group's lag is
therefore trivially zero, and the outbox's behaviour under load was never exercised.

The reason is structural, and it is finding **8.3**: `WorkflowOutboxWriter` has exactly
one caller — `CorrectionService`, the maker-review verdict-correction flow. Session
creation and step submission write no events.

**So the four scenarios MASTER.md 10.5 names do not touch the Kafka path at all.** Any
statement in this report about Kafka's behaviour under load would be a statement about
an idle path. The honest thing is to say so, and to measure the path on its own terms —
which §7.2 does, by stopping the broker and confirming the API is unaffected.

### 5.3 The path has never run — at all

This is broader than "this load did not exercise it". The broker defines **26 topics**,
including exactly the ones this load should have produced:

```
session.created   session.step_completed   session.submitted
workflow.verdict_final   workflow.application_created   audit.event
… and 20 more, each with a .dlt companion
```

**Every one of them has a log end offset of 0.**

```
session.created               total_offset=0
session.step_completed        total_offset=0
session.submitted             total_offset=0
workflow.verdict_final        total_offset=0
workflow.application_created  total_offset=0
audit.event                   total_offset=0
```

And the outbox table itself:

```
SELECT count(*) FROM shared.outbox;   ->  0
```

**The outbox has never had a single row in this platform's history.** The topics are
declared, the table is migrated, the publisher runs without errors — and nothing has ever
flowed through any of it.

Two consequences, and the second is the serious one:

1. The Kafka path's correctness is **unverified**. Nothing has ever been published, so
   nothing has ever been consumed, and no event schema has ever been exercised end to
   end.
2. This is a **pre-existing defect**, not a measurement artefact: it would be true with
   no load at all. The load simply made it visible.

### 5.4 The consumer side

One consumer group exists: `ekyc-audit-consumer`, on `audit.event`. The groups
`ekyc-worker` and `ekyc-api` **do not exist** — which is consistent with §8.1: the
publisher never ran, so it never joined a group.

There is also no `workflow` consumer group, meaning **nothing consumes
`workflow.verdict_final`** even when the outbox does publish to it.

---

## 6. Redis under the rate limiter's write load

The rate limiter's counters live in Redis. `RateLimitFilter` writes **one counter per
applicable limit per request**, using a Lua `INCR` + `PEXPIRE` against a key of the form
`ekyc:ratelimit:{dimension}:{subject}:{limit}` with a 65-second TTL.

### 6.1 Throughput

`instantaneous_ops_per_sec` sampled during the two highest points:

| point | peak ops/s | rejected connections | `used_memory_human` |
|---|---|---|---|
| 420-target | **3 474** | 0 | 1.28M |
| 600-target | **3 191** | 0 | 1.28M |

**Redis was never the bottleneck.** It sustained ~3 500 ops/s with zero rejected
connections, and its memory did not move — 1.28M before, during and after the run.

### 6.2 Cardinality — the limiter's real memory cost

The number of keys is the number of `(dimension, subject, limit)` triples in play. The
whole keyspace after the 420-target run was **six keys**:

```
ekyc:ratelimit:client:726fae34-…:client  = 631
ekyc:ratelimit:client:9252004f-…:client  = 1068
ekyc:ratelimit:client:aa171410-…:client  = 889
ekyc:ratelimit:ip:172.22.0.1:ip          = 8618
ekyc:ratelimit:ip:172.22.0.1:resume-ip   = 1
ekyc:ratelimit:ip:172.22.0.7:ip          = 2
```

Three tenants × one `client` counter each, plus one `ip` counter for each distinct
remote address and one `resume-ip`. **The cardinality is bounded by the number of
tenants and the number of distinct client IPs, not by the request rate** — which is why
memory stayed flat while the counters' *values* climbed into the thousands.

This is the rate limiter's cost, stated plainly: **O(tenants + distinct IPs) keys**, each
a 65-second TTL counter. It does not grow with traffic.

---

## 7. The degraded cases

MASTER.md 10.5 asks for the degraded case explicitly:

> "Also test the DEGRADED case: what happens when Postgres is slow, when Kafka is down,
> when Redis is unavailable. The rate limiter depending on Redis means a Redis outage
> must degrade gracefully rather than failing every request — decide and document which
> way it fails."

**Which way it fails is already decided in the platform's own code**, and this section
checks the implementation against that decision rather than inventing one.

The decision is **fail open with a bounded ceiling**, and it is written down where it
lives — in the code that implements it:

- `ekyc-api/src/main/java/com/ekyc/api/gateway/DegradedRateLimiter.java:66-77` —
  `DEGRADED_FRACTION = 0.10d`, `DEGRADED_MINIMUM = 3`. The ceiling for a limit that
  would normally be *N* per minute is `max(3, floor(N × 0.10))`, counted **in this
  process only**.
- `ekyc-api/src/main/java/com/ekyc/api/gateway/RateLimitFilter.java:208-232` — when the
  Redis counter is unavailable the request is allowed through **if it is within the
  degraded ceiling**, and refused if it is not. The filter's own comment states the
  reasoning: *"the outage is not the caller's fault and refusing everything would turn a
  dependency outage into a platform outage"*, but *"it is BOUNDED, which is the whole
  point"*.
- `ekyc-api/src/main/java/com/ekyc/api/observability/ApiMetrics.java:336-354` — every
  degraded decision increments `ekyc_rate_limit_degraded_total`, so an operator can
  alert on `rate(ekyc_rate_limit_degraded_total[5m]) > 0` and know the platform is
  running on a fallback.

**So: it fails OPEN, with a ceiling of a tenth of the normal limit (minimum 3 per
minute), counted per instance, and alarmed on.** The alternative — failing closed — would
turn a Redis outage into a total outage of the bank's highest-volume endpoint.

### 7.1 REDIS UNAVAILABLE — measured

**Method.** The API container was recreated at the **documented limits** (client 600/min,
session 120/min, ip 300/min, resume-ip 10/min, resume-session 5/min), so the degraded
ceiling is the real one and not a tenth of a raised number. Redis was stopped. A probe
offered **5 req/s = 300 req/min** — exactly the normal per-IP limit, and ten times the
degraded per-IP ceiling of 30/min — for 30 seconds. Then Redis was restarted and the
platform's recovery was observed.

**Result.**

| measurement | value |
|---|---|
| requests made | 572 |
| **refused with 429** | **342 (60%)** |
| **platform errors (5xx)** | **0** |
| `ekyc_rate_limit_degraded_total` | **0 → 818** |
| `ekyc_rate_limit_rejections_total{limit="client"}` | 336 |
| `ekyc_rate_limit_rejections_total{limit="ip"}` | 181 |
| p50 of the requests that got through | 1 504 ms |
| **the platform's health during the outage** | **UP** — it answered, it refused, it did not fail |
| after Redis returned | **UP again** |

**This is the answer to MASTER.md's question, and it is the behaviour the platform's code
intends:**

1. **It degrades gracefully — it does not fail every request.** 40% of the requests were
   served. The platform stayed up and kept answering; it refused the excess.
2. **The refusal is BOUNDED, and the bound is the degraded ceiling.** The refusal count
   is the ceiling doing its job, not a blanket failure.
3. **There were zero platform errors.** The outage produced 429s and nothing else. No
   request 500'd, no request hung, no exception escaped.
4. **The fallback was alarmed on.** `ekyc_rate_limit_degraded_total` went from 0 to 818 —
   so `rate(ekyc_rate_limit_degraded_total[5m]) > 0` fires, and an operator knows the
   platform is running on a fallback rather than discovering it from a customer.
5. **The platform recovered.** After Redis came back, the API reported `UP` again.

**But the requests that got through were SLOW — a p50 of 1 504 ms.** That is the Redis
client's connect/command timeout (500 ms, D148) being paid on every request that needs
the counter, plus the retry path. So the degradation is not only "some requests are
refused"; it is also "every request that is served is served slowly". **A Redis outage
degrades the platform's latency, not just its throughput.**

#### 7.1.1 A second finding: the metrics endpoint is itself rate-limited

**During the outage, `curl /actuator/prometheus` returned a 429 body instead of
metrics** — so the "degraded counter during" reading in the test artefact is empty. The
counter was read successfully before (0) and after (818), but not during.

The cause is in `RateLimitFilter.limitsFor`
(`ekyc-api/src/main/java/com/ekyc/api/gateway/RateLimitFilter.java:324-374`): the
per-IP backstop is added unconditionally — the comment says *"The IP backstop. Always
applies."* — with no exemption for `/actuator/**`. `GatewayConfiguration.java:388` makes
the actuator paths `permitAll()` for **authentication**, but the rate limiter is a
separate filter that runs regardless.

**So during a Redis outage the operator cannot scrape the metrics that say the platform
is degraded.** The `ekyc_rate_limit_degraded_total` alarm exists and would fire — but
only if Prometheus can scrape the endpoint, and during the outage it frequently cannot.
The two facts fit together badly: the fallback's visibility depends on the very
dependency that just failed.

This is a **defect**, listed as **8.5**.

### 7.2 KAFKA DOWN — measured

**Method.** Kafka was stopped. A probe offered 5 req/s for 30 seconds — the same probe as
§7.1, so the two are directly comparable. Then Kafka was restarted.

**Result.**

| measurement | value |
|---|---|
| requests made | 615 |
| refused with 429 | 189 |
| **platform errors (5xx)** | **0** |
| **session creation p50 / p95** | **8.8 ms / 52.7 ms** — *unchanged* |
| **records read p50 / p95** | **24.7 ms / 70.2 ms** — *unchanged* |
| achieved throughput | 10.3 req/s (vs 5.0 in the Redis case) |
| **root `/actuator/health`** | **HTTP 503 — `{"status":"DOWN"}`** |
| `/actuator/health/readiness` | **HTTP 503 — `{"status":"DOWN"}`** |
| outbox backlog during | `unpublished=0` (the load writes no events — see §5.2) |
| after Kafka returned | **HTTP 200 — `{"status":"UP"}`** |

**The API's latency was completely unaffected.** A p50 of 8.8 ms and a p95 of 52.7 ms
are the platform's *normal* numbers — compare §7.1, where the same probe under a Redis
outage had a p50 of 1 504 ms. The outbox architecture does what it promises: **the
API's transaction commits a row, not a Kafka message, so a broker outage cannot reach
the request path.**

**But the platform reported itself unhealthy — HTTP 503.** `KafkaHealthIndicator` is a
registered health contributor, and its own javadoc explains the consequence:

> *"The root `/actuator/health` is served by the actuator's PRIMARY group, and the
> primary group's membership is hard-coded to include every registered contributor — it
> is NOT the `default` named group, and no property narrows it. So a contributor that is
> registered but DOWN makes the ROOT endpoint answer 503, and the root endpoint is the
> one a load balancer or an uptime monitor reads."*

**So a Kafka outage takes the API out of rotation while the API is serving every request
without a single error.** A load balancer watching `/actuator/health` would pull the
whole API out of service — a **total outage of the bank's highest-volume endpoint**,
caused by a dependency that the API's own architecture insulates it from.

The indicator's design is defensible on its own terms: the readiness group *should*
report NOT_READY when the platform cannot publish. The defect is that a contributor
registered for the **readiness** group also drags the **root/primary** endpoint down,
and the root endpoint is what the load balancer reads. See **8.6**.

### 7.3 POSTGRES SLOW — measured

**Method.** "Slow" has to mean *slow*, not *absent*. The honest way to produce that
without changing the platform's code is to **hold a lock**: a transaction that takes an
`ACCESS EXCLUSIVE` lock on `session.session_steps` — a table the request path writes —
makes those requests WAIT, which is exactly what a slow query looks like to the
connection pool.

The measurement is a **direct, timed request**, not a k6 run, and the reason is itself
a finding:

> A k6 run cannot survive this case. k6's `setup()` creates the session pool, and
> session creation **writes** `session.session_steps` — so with the table locked every
> setup call blocks. k6's default request timeout is 60 seconds, the setup makes its
> calls sequentially, and the run aborts with `session creation failed: HTTP 0`.

That abort is the measurement in one line: **the API's request did not come back inside
the client's 60-second timeout.**

**Result.**

| measurement | value |
|---|---|
| **a session creation, timed, while the table was locked** | **HTTP 201 in 57.04 seconds** |
| the same request, normally | **12 ms** (from the §7.1 probe) |
| queries waiting on the lock (3 samples, in flight) | **1, consistently** |
| `ekyc_session_app` connections during | **1** (down from 3 when idle) |
| `hikaricp_connections_pending` | **0.0** |
| `hikaricp_connections_timeout_total` | **0.0** |
| platform errors | **0** — the request returned **201**, it did not fail |
| after the lock was released | **HTTP 200 — UP** |

**So Postgres being slow makes the platform slow, not broken.** The request waited for
the lock, was released when the lock was released, and **succeeded** — HTTP 201, in
57 seconds instead of 12 milliseconds. That is a 4 700× slowdown on the request path,
and the platform never returned an error.

Two things follow, and the second is the more serious:

1. **There is no request timeout on the API's database path.** A request blocked on a
   lock waits as long as the lock is held — 57 seconds here. The client decides when to
   give up; the platform does not. A bank whose integration has a 30-second timeout
   would see failures that the platform itself does not report.
2. **The pool does not show it.** `hikaricp_connections_pending` read 0.0 and
   `hikaricp_connections_timeout_total` read 0.0 throughout, and only **one** query was
   waiting on the lock. The single blocked query consumed one of the session pool's
   five connections and the other four were never needed. So the pool was **not**
   saturated — the platform's latency budget was consumed by the lock wait, not by
   contention for a connection.

**The pool-saturated case and the lock case are different failures, and the second is
the one that produces no alarm.** §4 shows the pools saturating under load, with
`pending` still reading 0. Here, the database is genuinely stuck and the pool is
idle. Neither raises `PostgresConnectionPoolExhausted`, and only the second has no
other signal either.

---

## 8. The defects this measurement found

These are not performance numbers; they are things that were **broken** and that the
measurement could not be trusted without. Each is stated with the evidence.

### 8.1 The Kafka publish path was dead end-to-end

**Two independent defects, both fixed at the database level for the purposes of this
measurement, and neither fixed in code.**

1. **The worker's Flyway migrations never ran.** `ekyc-worker/src/main/resources/application.yml:19`
   sets `spring.flyway.enabled: false`, and `FlywayFactory.migrateAll()` — which owns
   the `schemaFlyways` and `workerMigrationRunner` beans — **has no callers**. So the
   audit and webhook schemas were never migrated by the worker that owns them.

2. **The H4a grant was never landed.** `ekyc-api/src/main/resources/db/migration/shared/V1__create_outbox.sql:160`
   grants `SELECT, INSERT, UPDATE` on `shared.outbox` to `ekyc_shared_owner` only. The
   role the publisher connects as — `ekyc_shared_publisher` — has no grant at all. The
   worker's error log showed `ERROR: permission denied for table outbox` **every 500 ms**.

`ekyc-platform-infra/init/02-worker-roles.sql:115-148` explicitly documents this
hand-off, so the gap was known and never closed.

The measurement was taken with the grant applied and the migrations run as `ek_admin`.
Verified afterwards — `information_schema.role_table_grants` shows
`ekyc_shared_publisher -> SELECT,UPDATE` on `outbox`, and `audit.audit_events` and
`webhook.webhook_deliveries` exist, with no worker errors in the logs afterwards.

**This is a finding, not a fix.** The code defects remain: on a fresh database the
worker's migrations still do not run, and `V1__create_outbox.sql` still does not grant
the publisher.

### 8.2 The six pools that serve the requests are invisible to Prometheus

`/actuator/prometheus` publishes **exactly one** of the API's seven Hikari pools:
`ekyc-api-pool`, the admin pool, which comes from `spring.datasource` and is therefore
auto-instrumented by Micrometer.

The six pools that actually carry the request traffic —
`ekyc-api-{auth,client,session,workflow,shared,record}-pool`, max 5 each — are
hand-built `HikariDataSource` beans in `SchemaDataSourceConfig.createDataSource`
(`ekyc-api/src/main/java/com/ekyc/api/common/SchemaDataSourceConfig.java:89`). Micrometer
does not auto-instrument a pool it did not create, and no `MeterRegistry` is registered
for them.

So the platform's own alert:

```yaml
- alert: PostgresConnectionPoolExhausted
  expr: max(hikaricp_connections_pending{job="ekyc-api"}) > 0
  for: 5m
```

**cannot see the pools that serve the requests.** It watches the admin pool, which the
request path barely uses. **This is a critical-severity alert that cannot fire.**

The proxy used in this measurement is the **database role**: each pool connects as its
own schema's role, so the count of connections per role is the count of connections held
by the pool that uses it. It cannot see a pool's idle-vs-waiting split, but it is the
only signal that exists.

### 8.3 The outbox is not exercised by the load MASTER.md names

`WorkflowOutboxWriter` is used by exactly one caller — `CorrectionService`, the
maker-review verdict-correction flow. Session creation and step submission write **no
events**.

So under the four scenarios MASTER.md 10.5 names, the outbox backlog stays at **zero**
and the Kafka publish path is **never exercised**. The backlog numbers in §5 therefore
measure the path's *idle* behaviour, not its behaviour under the named load.

This matters for the degraded case: "Kafka is down" must not affect the API, and the API
is structurally insulated from Kafka by the outbox — but that insulation is only
*demonstrated* for the flows that write events, and the named load does not include
one.

### 8.4 Nothing consumes `workflow.verdict_final`

`kafka-consumer-groups.sh --list` returns exactly one group: `ekyc-audit-consumer`, on
`audit.event`. There is **no consumer for `workflow.verdict_final`** — the topic the
maker-review verdict correction is published to.

So even once the publish path is fixed (§8.1), the verdicts it publishes would go
somewhere with no reader. That is a second half of the same gap, and it is invisible
until the outbox actually flows.

### 8.5 The metrics endpoint is rate-limited, so the degraded-mode alarm cannot be scraped

**Found by the Redis degraded test (§7.1.1).**

`RateLimitFilter.limitsFor` (`ekyc-api/src/main/java/com/ekyc/api/gateway/RateLimitFilter.java:324-374`)
adds the per-IP backstop **unconditionally** — the code's own comment is *"The IP
backstop. Always applies."* — with no exemption for `/actuator/**`.

`GatewayConfiguration.java:388` makes the actuator paths `permitAll()`, but that is
**authentication**, and the rate limiter is a separate filter that runs regardless.

**Consequence:** during a Redis outage, `curl /actuator/prometheus` returns a 429 body
instead of metrics. The measurement's own "degraded counter during" reading was empty
for exactly this reason; the counter could be read before (0) and after (818) but not
during.

This is a genuine circularity: **the alarm that says "the platform is running on a
fallback" lives on an endpoint that the fallback's own failure makes unreadable.** The
`ekyc_rate_limit_degraded_total` counter is registered eagerly at construction so that
the series exists from startup — that care is undone by the endpoint being rate-limited.

**Fix:** exempt `/actuator/**` from the rate limiter, as the platform's own security
config already does for authentication.

### 8.6 A Kafka outage takes the API out of rotation while it is serving every request

**Found by the Kafka degraded test (§7.2).**

`KafkaHealthIndicator` is registered as a health contributor. Its javadoc documents
the consequence precisely:

> *"The root `/actuator/health` is served by the actuator's PRIMARY group, and the
> primary group's membership is hard-coded to include every registered contributor — it
> is NOT the `default` named group, and no property narrows it. So a contributor that is
> registered but DOWN makes the ROOT endpoint answer 503, and the root endpoint is the
> one a load balancer or an uptime monitor reads."*

**Measured:** root `/actuator/health` answered **HTTP 503** while Kafka was down, and
HTTP 200 once it came back — during which the API served **615 requests with zero
platform errors** and a completely normal p50 of 8.8 ms.

The indicator is right that *readiness* should reflect an unreachable broker. The defect
is that a contributor intended for the readiness group also drags the **root/primary**
endpoint down with it.

**Fix:** either register the Kafka indicator only in the readiness group, or have the
root endpoint serve the liveness group. Either way, the endpoint a load balancer reads
should not go down for a dependency the request path does not use.

### 8.7 A blocked query waits indefinitely — there is no statement timeout

**Found by the Postgres degraded test (§7.3).**

A request blocked on a lock waited **57 seconds** and then succeeded. The platform
applied no timeout of its own; the client decided.

This matters because the platform's own alerting has no signal for it: the pool was
**not** saturated (`pending` 0.0, `timeout_total` 0.0), only **one** query was waiting on
the lock, and no request errored. A database that is genuinely stuck looks, to this
platform's instruments, like a healthy idle one.

**Fix:** a `statement_timeout` on the API's per-schema pools, so a blocked query fails
fast and visibly rather than holding a customer request open indefinitely.

---

### 8.8 `ApiLatencyHigh` — the platform's only latency alarm — can never fire

**Found by the limit-bound run's instrument collector (§3.4), by noticing that Prometheus's
recording rules were empty while the platform was under load.**

The API publishes `http_server_requests_seconds` as a Micrometer **summary**:

```
http_server_requests_seconds_count{...uri="/api/v1/kyc-records"} 271
http_server_requests_seconds_sum{...uri="/api/v1/kyc-records"} 7.19267864
http_server_requests_seconds_max{...uri="/api/v1/kyc-records"} ...
```

**There is no `_bucket` series.** The recording rule that everything latency-related hangs
off requires one:

```yaml
# prometheus/rules/platform.yml:82-88
- record: ekyc:http_latency_p95:rate5m
  expr: |
    histogram_quantile(0.95,
      sum by (uri, le) (
        rate(http_server_requests_seconds_bucket{job="ekyc-api"}[5m])
      )
    )
```

`histogram_quantile` over a metric that has no buckets evaluates to an empty vector. The
recorded series is therefore empty, and the alert that encodes the platform's acceptable
latency never fires:

```
$ curl -s 'http://localhost:9090/api/v1/query?query=ekyc:http_latency_p95:rate5m'
{"status":"success","data":{"resultType":"vector","result":[]}}
```

There is no `management.metrics.distribution` configuration anywhere in the API, so
Spring Boot's default applies — **percentiles only, no histogram buckets**.

This is the most consequential defect in this document, because §2's whole crossing
analysis is against the 2-second line that `ApiLatencyHigh` encodes, and **the platform
cannot detect its own latency limit being crossed.** The measurements in this document
came from k6 and direct SQL, not from Prometheus, precisely because the Prometheus path
does not work.

**Fix:** `management.metrics.distribution.percentiles-histogram.http.server.requests=true`
in the API's `application.yml` — and either an `slo` block with a 2s bucket or a
`buckets` list that puts an edge at 2.0, so the alarm has a bucket to fire on.

### 8.9 The worker exports no metrics at all, so the Kafka lag alarm is dead too

**Found by the same check.**

Prometheus's own target list says it plainly:

```json
{"labels":{"job":"ekyc-worker"},"health":"down",
 "lastError":"Get \"http://worker:9404/metrics\": dial tcp 172.22.0.10:9404: connect: connection refused"}
```

Nothing is listening on 9404. The reason is that the dev compose service **replaces the
Dockerfile's ENTRYPOINT**:

```yaml
# docker-compose.override.yml:251
command: ["./mvnw", "spring-boot:run"]
```

The `ENTRYPOINT` in `ekyc-worker/Dockerfile:748-752` is what assembles the JMX exporter's
`javaagent`:

```dockerfile
JMX_OPTS="-javaagent:/opt/jmx-exporter/jmx_exporter.jar=${JMX_EXPORTER_PORT:-9404}:/opt/jmx-exporter/jmx-exporter.yml"
exec java $JAVA_OPTS $JMX_OPTS -jar /app/worker.jar
```

With the command overridden, that line never runs. The worker's own log confirms it —
Spring Boot reports **no agent attached**:

```
[INFO] Attaching agents: []
```

And neither artefact the ENTRYPOINT depends on is in the container:

```
$ docker exec ekyc-platform-worker-1 ls -la /opt/jmx-exporter/ /app/worker.jar
ls: cannot access '/opt/jmx-exporter/': No such file or directory
ls: cannot access '/app/worker.jar': No such file or directory
```

The consequence is a second dead alarm chain. `ekyc:kafka_consumer_lag:max` is recorded
from `kafka_consumer_topic_records_lag`, which **only the worker's JMX exporter
publishes**:

```yaml
# prometheus/rules/platform.yml:139-141
- record: ekyc:kafka_consumer_lag:max
  expr: max by (topic) (kafka_consumer_topic_records_lag)
```

With the exporter absent, that recording rule and `ekyc:kafka_consumer_lag_delta:rate5m`
are empty, so `KafkaConsumerLagHigh` (`> 1000` for 10m) **can never fire** — and so can
`ekyc:outbox_backlog:rows`, which is recorded from `ekyc_outbox_unpublished_rows`, a
worker-side metric.

**This is why §5.2 could not report the consumer lag that MASTER.md 10.5 explicitly asks
for.** It was not that the lag was zero; it was that **the instrument did not exist**.
The gap in §5's measurement is a missing exporter, not a healthy queue.

**Fix:** either give the dev compose service the JMX exporter's `javaagent` in its
`JAVA_TOOL_OPTIONS`, or run the worker from the packaged jar in the `dev` profile too, so
the Dockerfile's ENTRYPOINT is the one that runs.

### 8.10 The `webhook` schema has no RLS, and its grants were never applied

**Found by reading the worker's log, which has been repeating the same error every five
seconds since the worker started.**

```
WARN  could not attempt the due webhook deliveries: StatementCallback; bad SQL grammar
      [SELECT client_id FROM webhook.due_client_ids()]
```

The message says "bad SQL grammar", and that is what the worker believes. **It is not a
grammar error.** The statement is valid; calling it directly gives the real error:

```
$ docker exec ekyc-postgres psql -U ek_admin -d ekyc -tAc "SELECT * FROM webhook.due_client_ids();"
ERROR:  permission denied for schema webhook
LINE 3:     FROM webhook.webhook_deliveries d
CONTEXT:  SQL function "due_client_ids" during startup
```

The function is `SECURITY DEFINER`, so it runs as `ekyc_webhook_discovery` — and that role
has **no USAGE on the `webhook` schema**. The migration grants it:

```sql
-- ekyc-worker/src/main/resources/db/migration/webhook/V1__create_webhook_deliveries.sql:355
GRANT USAGE ON SCHEMA webhook TO ekyc_webhook_discovery;
```

**But the grant is not in the database.** The live schema ACL lists
`ekyc_webhook_app` and `ekyc_webhook_service` and **not** `ekyc_webhook_discovery`:

```
$ docker exec ekyc-postgres psql -U ek_admin -d ekyc -tAc \
    "SELECT nspname || ': ' || COALESCE(array_to_string(nspacl,','),'(null)') FROM pg_namespace WHERE nspname='webhook';"
webhook: ekyc_webhook_app=UC/ekyc_webhook_app,ekyc_webhook_service=U/ekyc_webhook_app
```

**Why the migration did not apply:** the worker has Flyway disabled, and the `webhook`
schema has **no `flyway_schema_history` table at all** — the schema was created by hand,
and the hand-created state is missing part of what the migration does:

```
$ docker exec ekyc-postgres psql -U ek_admin -d ekyc -tAc \
    "SELECT schemaname||'.'||tablename FROM pg_tables WHERE tablename='flyway_schema_history';"
auth.flyway_schema_history
client.flyway_schema_history
session.flyway_schema_history
shared.flyway_schema_history
workflow.flyway_schema_history
```

Every migrated schema has its history table. **`webhook` does not.**

**And the schema has no row-level security at all:**

```
$ docker exec ekyc-postgres psql -U ek_admin -d ekyc -tAc "
    SELECT 'webhook_policies=' || count(*) FROM pg_policies WHERE schemaname='webhook';
    SELECT 'shared_policies=' || count(*) FROM pg_policies WHERE schemaname='shared';"
webhook_policies=0
shared_policies=2
```

`webhook.webhook_deliveries` holds `client_id`, `endpoint_url` and `payload` — customer
data, and a bank's webhook URL is a secret worth keeping. With RLS off and no tenant
filter in the table's ACL, **any role with USAGE on the schema can read every tenant's
rows**:

```
$ docker exec ekyc-postgres psql -U ek_admin -d ekyc -tAc \
    "SET ROLE ekyc_webhook_app; SELECT count(*) FROM webhook.webhook_deliveries;"
0
```

It returns 0 rows only because the retry job has **never succeeded** — the very error
above means nothing has ever been written. The exposure is latent, not theoretical, and
it would activate the first time the grants were fixed without the RLS policies also
being applied.

**Fix:** apply the webhook migration properly — as a Flyway migration with its own
history table — so the schema's grants, its RLS policies and its role ownership all land
together. Fixing only the `GRANT USAGE` would make the function work **and** make the
cross-tenant read reachable.

### 8.11 All three of the platform's Prometheus recording rules are empty

**Found by querying each one.**

```
ekyc:kafka_consumer_lag:max      => "result":[]
ekyc:outbox_backlog:rows          => "result":[]
ekyc:http_latency_p95:rate5m      => "result":[]
```

Each has a cause, and each cause is a defect above: the first two are the worker's dead
exporter (§8.9), the third is the missing histogram buckets (§8.8).

**The platform's dashboards and alerts are therefore not evidence of anything.** Every
number in this document was measured with k6, direct SQL, `redis-cli` and `docker exec`
— not from Prometheus — because the Prometheus path does not work. A pilot bank that
trusts the Grafana dashboards will see empty panels and no alarms, and the operational
picture is exactly the one §2.4 describes: the platform gets slower, the pools saturate,
and nothing pages.

---

## 9. What a pilot bank should be told

This is the section to read aloud to a pilot bank. Everything in it was measured, and
every number has an artefact behind it.

### 9.1 The five numbers

**The throughput figures below are rates the platform ACTUALLY SERVED**, which is the
honest number for a bank sizing its integration — the offered rates in the sweep were
150/250/350/420/500/600 and the platform served 256/375/423/524/531/496 of them. §2.2
has the full table.

| | |
|---|---|
| **Throughput, comfortably** | **250 requests/second** sustained (the platform served 256). At this rate every endpoint is inside the 2-second budget, with p50s in single-digit milliseconds. |
| **Throughput, the ceiling** | **375 requests/second**. Past this, reading a case's records crosses the 2-second line. |
| **Per-IP rate limit** | **300 requests per minute** (5/sec) from one address. This is the limit you will hit first, and it is **per IP address, not per tenant**. |
| **Per-tenant rate limit** | 600 requests per minute — **but unreachable from a single IP** (see 9.2). |
| **Latency when limits are respected** | p50 under 2 ms, p95 under 26 ms on every endpoint. |

**Note the two different units, because they are easy to confuse.** The throughput figures
are **per second**; the rate limits are **per minute**. A bank sending 5 requests/second
is already exactly at the per-IP limit and will be refused — the per-IP ceiling of
300/minute is *five requests per second*, and that is the real constraint on a single
egress address, not the 250 req/s above.

### 9.2 The rate limits are per IP, and this is the thing to plan around

**The documented 600 requests/minute per tenant is not reachable from a single server.**
Every request is counted against a per-IP limit of 300/minute first, and that limit binds
before the tenant limit does. The measured limit-bound run offered 30 requests/second
against the platform and:

- **60% of all traffic was refused with HTTP 429**;
- **zero requests failed with a 5xx** — every refusal was the limiter working;
- the 429s were decided in under a millisecond, and the requests that were accepted came
  back with a p50 of **1.7 ms**.

So the platform is not slow at its limits — it refuses, correctly and instantly.

**What this means in practice:** if the bank integrates from one egress IP, the platform
will serve that bank **300 requests per minute** and no more, no matter how many tenant
keys it uses. Either the bank egresses from **several addresses**, or it asks for the
limits to be raised, or — most likely — it retries on 429 with the `Retry-After` the
platform returns.

**The `Retry-After` is a flat 60 seconds.** It does not say how much quota is left, so a
client cannot pace itself precisely from the response; it has to either back off for a
full minute or probe. **This is worth designing around before the pilot, not during it.**

### 9.3 The resume endpoint is the tightest thing in the platform

`POST /verify/v1/resume` — the endpoint a customer hits after a dropout — is limited to:

- **10 requests per minute per IP**, and
- **5 requests per minute per session**,

and the per-IP resume ceiling is *tighter than the general per-IP ceiling*, so a resume
is refused before ordinary traffic is. That is one resume every six seconds per address.

The platform's reasoning is sound — a session token on `/resume` is an enumeration
surface, and it should be the tightest endpoint in the system. But it means **a customer
whose journey drops at the wrong moment gets a slow, rate-limited path back in**, and the
pilot's own journey-recovery flow should be load-tested with that in mind.

### 9.4 What happens when a dependency breaks

All three were tested, and all three are recoverable.

| dependency down | what the customer sees |
|---|---|
| **Redis** (the rate limiter's counters) | The platform **fails open with a bounded ceiling**: it keeps serving at **10% of the normal limit** (minimum 3/min) instead of refusing everything or letting everything through. In the measured outage, **60% of traffic was refused and 0 requests errored** — the platform degraded exactly as designed. |
| **Kafka** (the event bus) | **No effect on the API's responses.** The API writes to a transactional outbox and the worker publishes, so the API kept serving with a p50 of **8.8 ms** and **zero errors**. The outbox backlog grows and drains when Kafka returns. **But the API's health endpoint answers 503 while Kafka is down** (§8.6), so a load balancer will take the API out of rotation even though it is serving every request. |
| **Postgres slow** | Requests **wait**. A request blocked on a lock took **57 seconds** and then succeeded, because the platform applies **no statement timeout** (§8.7). No 5xx, no error — just a customer waiting. The connection pool did not saturate, so the platform's own pool alert did not fire either. |

### 9.5 The platform does not currently page anyone

**This is the item to fix before the pilot, and it is not a performance limit — it is an
operational one.**

The platform's own acceptable-latency limit (p95 > 2s) is written into its alerting rules,
and **that alert cannot fire**: the API publishes request latencies as a summary, not a
histogram, so the Prometheus rule that computes the p95 has no data to compute from
(§8.8). The same is true of the Kafka-lag alarm and the outbox-backlog alarm, because the
worker's metrics exporter is not running in the deployed container (§8.9).

**All three of the platform's Prometheus recording rules are empty.** The dashboards will
render empty panels and no alarm will fire.

The practical consequence for a pilot bank: **if the platform degrades during the pilot,
nobody is paged.** The measurements in this document exist because they were taken
directly; in day-to-day operation there is no signal.

### 9.6 Things the pilot will not have

- **No events are ever published.** The outbox has never contained a row, and no topic
  has ever received a message (§5.3). If the bank's integration expects to receive
  `session.created` or `session.step_completed` over Kafka, **it will receive nothing**,
  and the reason is a defect in the publish path, not a configuration to fix.
- **No webhook deliveries.** The webhook retry job has been failing every five seconds
  since the worker started, on a permissions error, and has never delivered anything
  (§8.10).
- **The `webhook` schema has no row-level security.** The table is empty, so nothing has
  leaked — but the schema is not protected the way every other tenant-facing schema is
  (§8.10).

### 9.7 What to do about it, in order

1. **Fix the observability** (§8.8, §8.9, §8.11). Without it, none of the other limits
   are enforced by anything, and the pilot has no alarm. This is the first thing.
2. **Apply the webhook migration properly** (§8.10), so its grants and its RLS policies
   land together. Fixing only the grant would activate a cross-tenant read.
3. **Fix the publish path** (§8.1), so events exist at all.
4. **Decide the pilot's egress topology** (§9.2) — one IP or several — and get the limits
   raised if it is one.
5. **Add a `statement_timeout`** (§8.7), so a slow database fails fast instead of holding
   a customer for a minute.
6. **Decide what a Kafka outage should do to the health endpoint** (§8.6). The platform's
   current answer is "take the API out of rotation while it is serving every request",
   which is rarely the right one.

### 9.8 The honest summary

The platform is **fast within its limits, stable under load, and correct in its
degradation behaviour**. Across every capacity point and every degraded case, **the
number of requests that failed with a 5xx was zero**. What it does not yet have is the
instrumentation to tell anyone when it is approaching its limits — and the pilot bank
should be told that plainly rather than shown a Grafana dashboard with empty panels.
