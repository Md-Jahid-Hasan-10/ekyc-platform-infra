# The k6 performance suite — MASTER.md task 10.5

"The documented limits are measured and known."

This directory holds the suite, the instruments, and the way to run both.
The **results** are in [`../KNOWN-LIMITS.md`](../KNOWN-LIMITS.md).

---

## What is measured, and why those four endpoints

| Scenario | Endpoint | Credential | Why this one |
|---|---|---|---|
| `session_creation` | `POST /api/v1/kyc-sessions` | `X-API-Key` | The bank's highest-volume call |
| `step_submission` | `POST /verify/v1/steps/{stepType}` | `X-Session-Token` | The write path: step result + session progress, one transaction |
| `records_read` | `GET /api/v1/kyc-records` | `X-API-Key` | The merged view — the only endpoint that reads across two schemas |
| `resume_request` | `POST /verify/v1/resume` | none | The most attackable endpoint, and the one with the tightest limits |

---

## The three things to know before you run it

### 1. The rate limiter binds before the platform does

The platform's limits, from `ekyc-api/src/main/resources/application.yml`:

| Limit | Default | Scope |
|---|---|---|
| `client` | 600/min | per tenant |
| `session` | 120/min | per session |
| `ip` | 300/min | per **remote IP** |
| `resume-ip` | 10/min | per remote IP |
| `resume-session` | 5/min | per session |

`RateLimitFilter` reads the IP from `request.getRemoteAddr()` and does **not** trust `X-Forwarded-For`. Every request from one load generator therefore shares **one** `ip` counter, so on a single host the `ip` limit of 300/min (5 rps) is the ceiling for the whole run, whatever the VU count.

That is why there are two runs, and both are reported:

- the **limit-bound run** at the default limits — the platform as the bank actually meets it, where the 429s are the limiter working and are counted separately from the latencies;
- the **capacity sweep** with the limits raised — the platform's own capacity.

The limits are configuration, not constants (`EKYC_RATE_LIMIT_PER_IP` and friends), so raising them is a config change and the report says exactly what was changed.

### 2. The acceptable limit is the platform's own

`ekyc-platform-infra/prometheus/rules/platform.yml`:

```yaml
- alert: ApiLatencyHigh
  expr: ekyc:http_latency_p95:rate5m > 2
  for: 10m
```

Two seconds is the only latency limit written down anywhere in the platform, so it is what "the acceptable limit" means in the report.

### 3. The step endpoint is not repeatable, and the suite walks the journey

A step is a fact about a journey, and it happens once. The server refuses a repeat with `422 session.step_already_completed` — correctly.

So the scenario does not submit a fixed step type over and over. It asks the **server** what is next (`GET /verify/v1/session` → `StepEngine.SessionProgress.next`) and submits that. A session yields exactly 5 legitimate submissions, and the summary states the measured count against the budget so a run that measured refusals says so rather than publishing the number unqualified.

---

## Running it

```bash
# 1. Seed the tenants and mint the API keys (writes perf/tenants.json).
./seed_perf_tenants.sh

# 2. Bring the platform up.
cd .. && docker compose --profile dev up -d

# 3. One measurement point: the k6 run plus the instruments around it.
cd perf && ./run_measurement.sh my-point PERF_ARRIVAL_RATE=20 PERF_DURATION=2m

# 4. A sweep: a series of offered rates, each a full measurement point.
PERF_SWEEP_DURATION=2m ./run_sweep.sh capacity 20 40 60
```

`run_measurement.sh` takes the instruments **before** the run, **during** it (in the background, so the sample lands while the load is on) and **after** it, because a report whose percentiles and whose pool readings come from different moments is how a report ends up claiming a pool was saturated during a run that never saturated it.

---

## The environment variables

| Variable | Default | Meaning |
|---|---|---|
| `PERF_ARRIVAL_RATE` | `5` | Offered rate, in requests per **second** |
| `PERF_TIME_UNIT` | `1s` | k6's time unit for the arrival-rate executor |
| `PERF_DURATION` | `2m` | Length of each ramp stage |
| `PERF_SESSIONS_PER_TENANT` | `60` | Sessions pre-created per tenant by the setup |
| `PERF_MAX_VUS` | `60` | VU ceiling |
| `PERF_PREALLOCATED_VUS` | `20` | VUs pre-allocated |
| `PERF_RESUME_RATE` | `5` | Resume endpoint's rate, per **minute** |
| `PERF_RECORDS_PAGE_SIZE` | `20` | Page size for the merged view |
| `PERF_SETUP_TIMEOUT` | `10m` | k6's setup timeout |

The rate is expressed in requests per **second** while the limits are written per **minute**. That is deliberate: `ramping-arrival-rate` with `timeUnit: '1m'` and `target: 3` means three iterations per *minute* — 0.05 rps — which would take an hour to say anything. The report gives both units, because "5 rps" and "300/min" are the same rate and only one of them is the unit the platform's configuration uses.

---

## The instruments

`collect_instruments.sh` reads:

- **the API's own Prometheus endpoint** — the pool metrics and the platform's counters, from the same source Prometheus scrapes;
- **the Postgres server's view** — `max_connections`, connections by state, and connections **by role**, which is the only proxy available for the six per-schema pools Prometheus does not publish (see below);
- **the outbox backlog** — rows written but not yet published, straight from the database, because the Prometheus recording rule for it is only populated when the worker is running;
- **the Kafka consumer lag**, plus the **log end offsets** per topic partition, which are the producer-side numbers and move even when no consumer is reading;
- **Redis** — `INFO stats`, `INFO memory`, `DBSIZE`, and the `ekyc:ratelimit:*` counter cardinality, which is the rate limiter's real memory cost;
- **the API's health**, including the readiness breakdown, so a degraded run shows that the platform noticed a dependency going away.

### The pool observability gap

`/actuator/prometheus` publishes **exactly one** of the API's seven Hikari pools — `ekyc-api-pool`, the admin pool, which comes from `spring.datasource` and is therefore auto-instrumented by Micrometer.

The six pools that actually carry the request traffic — `ekyc-api-{auth,client,session,workflow,shared,record}-pool`, max 5 each — are hand-built `HikariDataSource` beans in `SchemaDataSourceConfig`, and Micrometer does not auto-instrument a pool it did not create.

So the platform's own alert:

```yaml
- alert: PostgresConnectionPoolExhausted
  expr: max(hikaricp_connections_pending{job="ekyc-api"}) > 0
```

**cannot see the pools that serve the requests.** It watches the admin pool. This is stated as a known limit in the report.

---

## The k6 traps this suite hit, so you do not have to

Four traps, all of the same shape: **the suite reported success while measuring nothing.**

1. **`exec.vu.state` does not exist on k6 v0.54.0** (added in v0.55.0). Reading `exec.vu.state.x` throws — and because the throw is *inside* the scenario body, k6 counts the iteration as **interrupted, not failed**. The run reported "0 platform errors" and 8112 completed iterations while the step scenario measured nothing. The suite keeps the cursor in a module-level `Map` keyed by `exec.vu.idInTest`.

2. **A thrown iteration is not a failed iteration.** k6's exit code was `0`. The suite's `_measured` counters now carry `count>0` thresholds, so a run that measured nothing fails loudly.

3. **A trend's `values` has no `count`.** In `handleSummary`, a trend exposes only `avg, min, med, p(90), p(95), p(99), max`; a counter exposes `count` and `rate`. So the suite counts its own measurements in counters and reads the counts from there.

4. **`http.request` is four-argument**: `http.request(method, url, body, params)`. Passing the params third sends the headers object as the **body** and sends no credential — a 401 that reads exactly like "the API key is wrong". And `http.get(url, params)` takes the headers as the **second** argument.

---

## Files

| File | What it is |
|---|---|
| `performance.js` | The suite: four scenarios, the custom metrics, the summary |
| `setup.js` | Mints the credential pool — sessions, session tokens, the config version |
| `seed_perf_tenants.sh` | Seeds the tenants and API keys, and writes `tenants.json` |
| `collect_instruments.sh` | Reads the platform's own instruments |
| `run_measurement.sh` | One measurement point: the run plus the instruments around it |
| `run_sweep.sh` | A series of offered rates, each a full measurement point |
| `run_limit_bound.sh` | The measurement at the **documented default limits** — recreates the API container at the defaults, because the capacity sweep runs with them raised |
| `run_degraded.sh` | The degraded cases: `redis`, `kafka`, `postgres`, or `all`. Each case breaks a dependency, measures, and then **restores it and shows the platform healthy again** |
| `summarise.sh` | Turns a run's artefacts into one block of named numbers, so a report cannot mix two runs |
| `redact_secrets.py` | Strips the live credentials out of a run's artefacts before they are committed |
| `tenants.json` | Live credentials. **Not committed.** `chmod 600`. Ignored by `.gitignore` |
| `runs/` | Measurement artefacts. **Committed**, redacted |

The report these produce is [`../KNOWN-LIMITS.md`](../KNOWN-LIMITS.md).

---

## The credentials in the artefacts

`tenants.json` is the credential file — three tenants' live API keys, minted by
`seed_perf_tenants.sh`. It is never committed, and `.gitignore` says so.

The run artefacts are a different case, and the difference is worth stating
plainly: **they are the evidence.** The report quotes p50/p95 numbers out of
them and points a reviewer at `runs/limit-bound/`, so a run that is not
committed is a claim that cannot be checked.

But k6 writes `setup_data` — the value `setup()` returned, which is the
credential pool — **verbatim** into every `perf-summary.json`. So a raw run
artefact carries three live API keys and a few hundred live session tokens.

So the artefacts are redacted before they are committed:

```bash
python3 perf/redact_secrets.py perf/runs perf/perf-summary.json
```

`apiKey` and `sessionToken` become `"<redacted>"`, at any depth. The
`clientId` and `sessionId` values are left alone: they are UUIDs that
identify a tenant and a session in a throwaway local seed, they carry no
authority on their own, and redacting them would make the artefacts useless
for the purpose they are kept for.

**The measurements are not touched.** `metrics` is left exactly as k6 wrote
it, because that is what the report is about.

The redaction is a deliberate step, not a property of the tooling — nothing
runs it automatically. If it is ever skipped, the `.gitignore` rule on
`tenants.json` is the backstop for the credential file itself, but it does
**not** cover `perf/runs/`. Run the script before committing a new run.

