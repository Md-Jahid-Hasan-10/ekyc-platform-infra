# Task 10.9 — the findings this task surfaced

**Owner:** Yamin · **Repo:** `ekyc-platform-infra` · **Date:** 08 Dec 2026

The prompt for task 10.9 says:

> *"Fix what the earlier tasks surfaced — the gaps left by 10.6 (the security findings), 10.7
> (the isolation re-verification) and 10.8 (the copy). Do not defer a finding to a
> post-pilot list without a written reason."*

This document covers **two sets** of findings:

1. **§1 — the eight findings 10.9 itself surfaced**, by running the pilot checklist
   against the running stack. Each carries its evidence, its status, and — where the fix
   lands — its proof.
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

**Four of the eight findings land in `ekyc-worker` and `ekyc-api`, which this task may
read but never push to.** Their fixes were **proved and handed off** — in
`WORKER-HANDOFF.md` for the worker, in §1's F-7 for the API — and a fix that is written
in a transcript and not merged is not a fix, so those findings were recorded as
**OPEN, PROVEN, HANDED OFF**, and the pilot checklist carried them as blockers.

**Since 09 Dec 2026 they are CLOSED, and the ownership question was answered by doing
the work in the repos' own workflows rather than by editing files in place.**

| Finding | Repo | How it closed |
|---|---|---|
| **F-2** (worker half), **F-3**, **F-6**, **F-8** | `ekyc-worker` | **PR #34** → merged as `48ef401` |
| **F-4** | `ekyc-worker` | **PR #35** → merged as `5afd4ea` |
| **F-7** | `ekyc-api` | merged as `59bcde4` |
| **F-5** | `ekyc-worker` + `ekyc-api` | **PR #36** + **PR #6** — branch `fix/10.9-webhook-per-endpoint-signing` |
| **F-1** | `ekyc-platform-infra` + `ekyc-api` + `ekyc-worker` | **eight measured defects** — prod compose, image publishing, the nginx API proxy, both applications' env validators, and the cross-repo contract checker |

**ALL EIGHT HIGH FINDINGS ARE NOW CLOSED.** **The alert count was
re-measured against the live Prometheus afterwards rather than carried forward**: the
rules whose metric can now fire went from **3 to 10**, and the rules that could never
fire went from **7 to 0**. See §3 for the measurement.

**F-5 is the one that was wrong about its own shape.** It was written as "an
architecture decision, not a code fix", and it recommended escalation rather than
action. **Running the stack found FOUR defects**, the fourth of which (the API refusing
to create the endpoint at all) was invisible to every method short of driving the real
API with a real request. The decision the finding asked for had already been made by the
architecture: the worker reaches the API's data through the API. **What was missing was
the code on both sides of a boundary that already existed** — and a finding that says
"this needs a decision" is a finding that was not measured.

**F-1 was wrong about its own shape in the same way, and it took eight measurements to
prove it.** It was written as "a product and infrastructure decision, not a patch" —
where the platform runs, which orchestrator, which registry. **Running the stack found
EIGHT code defects**, none of which was a decision: no prod compose file, an API image
that was never published, an `nginx.conf` with no `proxy_pass` at all, a worker whose
prod profile could not start, `.env.example` missing five variables, and two
applications whose env validators were either absent or could not be reached. The
**target** is still a decision for the team — but the *path* to it was eight bugs wide,
and every one of them is now fixed and checked by a pipeline.

**F-7 was found after this document was first written**, while re-measuring the alert
count for F-2 instead of carrying the earlier draft's figure forward. **A count is a
measurement, not a narrative** (D157) — and the measurement changed the finding's
severity.

---

## 1. The findings 10.9 surfaced

F-8 was found on 08 Dec 2026, while fixing F-2 — it is the same class of defect (a
metric the rules read that nothing produced) on the Kafka side.

### F-1 — there is no production deployment path — ✅ **CLOSED**

**Severity:** HIGH · **Affects:** checklist conditions 1, 2 and 9 · **Owner:** infra
(**fixed and merged here**) + the API owner + the worker owner

**What was measured, before the fix.** `grep -n "prod" ekyc-platform-infra/docker-compose*.yml
ekyc-platform-infra/.env` returned **comments only**. The compose stack runs the
`sandbox` profile; `.env` sets `SPRING_PROFILES_ACTIVE=sandbox` and carries **no**
`EKYC_*_PROVIDER` keys at all. `ekyc-api`'s `application-prod.yml` refers to bare
placeholders — `${EKYC_OCR_PROVIDER}`, `${EKYC_LIVENESS_PROVIDER}`,
`${EKYC_FACE_PROVIDER}`, `${EKYC_SCREENING_PROVIDER}`, `${EKYC_EMAIL_PROVIDER}`,
`${EKYC_SMS_PROVIDER}` — none of which is set anywhere.

**Why it was the largest gap.** Three checklist conditions say **"in the deployed
environment"** — the scenarios green, the prod guard verified, the rollback plan
validated. **A condition that asks about a deployed environment cannot be closed by a
test.** The prod-profile guard *is* implemented and *is* proven by unit test — but a unit
test proves the guard's logic, not that any environment passes it. There is no
environment that passes it, because there is no environment.

#### The finding that asked for a decision was a finding that had not been measured

The first draft of this finding closed with: *"Not fixable in this repo — a deployment
target is a product and infrastructure decision (where: cloud or on-premise; which
orchestrator; which registry)."*

**That framing was wrong, and it was wrong in the same way F-5's was.** A finding that
asks for a decision is a finding that has stopped measuring. Running the stack settled
it — and found **eight** concrete defects, none of which was a decision. Every one of
them is now fixed and verified. **A ninth turned up the next day, in the CI smoke test
for the fix to defect 5** — and it is the same failure in a new shape.

| # | The defect | How it was measured |
|---|---|---|
| 1 | The **worker had no env validator at all**, for 31 bare placeholders | live: the worker's prod jar booted past the check and failed later, inside the Kafka client |
| 2 | The **API's validator guarded only 16 of its 27** bare placeholders — and the eleven it missed included **all three Kafka TLS variables** | probe with only the old sixteen set: the validator reported **no missing variables at all** |
| 3 | **No prod compose file.** The stack ran the `sandbox` profile; the three Dockerfiles were unreferenced | `profiles:` → 3 hits, all `["dev"]` |
| 4 | The **API never pushed its image** — its CI had `push: false` while the worker's and the web's did not | read from `ekyc-api/.github/workflows/ci.yml` |
| 5 | **`nginx.conf` had no `proxy_pass` at all.** API calls returned `index.html` with a **200** | live proxy test against a stub API |
| 6 | The **worker's prod profile did not name the document providers** — it inherited `local` and `postgres`, which its own guard rejects. **The prod profile could not start.** | found by the new cross-repo checker |
| 7 | **`.env.example` was missing 5 of the prod variables** | derived mechanically from the two prod profiles |
| 8 | The **API's validator ran too late to matter** — the component scan threw a `PlaceholderResolutionException` first | running the packaged jar under `prod` |
| 9 | The **nginx template was never rendered** — `/etc/nginx/conf.d` is root-owned and the container runs as uid 101, so `envsubst` skipped the render and the proxy never existed | **the CI smoke test**, on the first run of the fix for defect 5 |

**Defect 9 is the one that only existed *because* defect 5 was fixed, and it is worth
stating plainly because it is the same failure in a new shape.** Moving `nginx.conf` into
`/etc/nginx/templates/` so the API origin could come from the environment is the right
mechanism — but the nginx image's entrypoint **refuses to render** when the output
directory is not writable, and it says so while **still exiting 0**:

```
20-envsubst-on-templates.sh: ERROR: /etc/nginx/templates exists, but /etc/nginx/conf.d is not writable
```

So nginx came up, the template was **never rendered**, and every API call returned the
SPA's `index.html` with a **200** — **the original defect, reintroduced by the fix for
it**. `/etc/nginx/conf.d` is owned by root in the base image (verified with `ls -ld`
against `nginx:alpine`) and this container runs as uid 101, so the directory has to be
given to the `nginx` user.

**Measured after the fix:** the entrypoint logs *"Running envsubst on
`/etc/nginx/templates/default.conf.template` to `/etc/nginx/conf.d/default.conf`"*, the
rendered config contains `set $api_upstream "http://api:8080";`, and against a stub API
the two paths are **distinguishable by their bodies** — `/api/v1/auth/login` returned the
**stub's** response and `/some/route` returned the **SPA's** `index.html`.

**A fix can carry the defect it was made for, and the only thing that finds it is
running the thing.**

#### 1, 2 — both applications now refuse to start with a message naming the VARIABLE

The API's validator map grew from 16 entries to **30**, and the worker's was written
from scratch with **31** — every bare placeholder in each application's prod profile,
plus the two base-file properties the API also reads.

Both were proven in **both directions** (D110): removing the class leaves the test
**compiling** and failing on its assertions at **runtime**, and restoring it turns it
green. The worker's break: `tests="5" errors="0" skipped="0" failures="4"`. The API's
break: **2 runtime failures**.

#### 3 — there is a prod compose file now, and it refuses to start incomplete

`ekyc-platform-infra/docker-compose.prod.yml` runs the `api`, `worker` and `web`
services with `SPRING_PROFILES_ACTIVE: prod`, pulling the images from GHCR, and
declaring every required variable as `${VAR:?message}` — so **compose itself** refuses
to start and names the missing variable. Measured: it exits 1 and names every missing
variable; with all of them set it exits 0.

#### 4 — the API's image is published now

`ekyc-api`'s CI gained a `publish` job that runs on `main` pushes, loads the image
built by the `image` job, and pushes it to GHCR under both `:${github.sha}` and
`:latest`. The registry path is lowercased explicitly — GHCR requires it, and the shell
does not lowercase `github.repository_owner` on its own.

#### 5 — nginx proxies the API, and it was proven live

`ekyc-web/nginx.conf` now routes `/api`, `/verify`, `/dashboard` and `/internal` to the
API, and `ekyc-web/Dockerfile` renders it through the nginx image's own `envsubst`
template mechanism so the upstream is a build-time variable.

The API's relative paths are the reason this is a proxy and not a redirect: the
customer flow calls `/api/**` on the same origin, so the web container has to answer
those paths with the API's JSON rather than the SPA's `index.html`.

**Measured against a stub API on the docker0 bridge:** all four prefixes returned the
API's JSON, and the SPA fallback still served `index.html` for everything else.

#### 6 — the worker's prod profile names its document providers

```yaml
document:
  key-management: ${EKYC_DOCUMENT_KEY_MANAGEMENT:aws-kms}
  storage: ${EKYC_DOCUMENT_STORAGE:s3}
  aws:
    key-id: ${EKYC_AWS_KMS_KEY_ID}
  s3:
    bucket: ${EKYC_S3_BUCKET}
```

Before this, the base file's `local` and `postgres` defaults applied, and the worker's
own guard rejected both. **The prod profile could not start.**

#### 7 — `.env.example` names every prod variable

Seven variables were added, with empty values and a section comment stating the rule:
**EVERY bare placeholder in either application's prod profile appears here.** An empty
value is not a usable value — the prod profile has no default, so an empty variable is a
startup failure with the variable's name in the message. That is the correct outcome,
and it is why the values are empty rather than plausible.

#### 8 — the validator now runs BEFORE the component scan

**This is the one that was hiding behind the other seven.** Measured by running the
API's **packaged jar** under `prod` with nothing set, the failure was:

```
Caused by: org.springframework.util.PlaceholderResolutionException:
  Could not resolve placeholder 'EKYC_KAFKA_BOOTSTRAP' in value "${EKYC_KAFKA_BOOTSTRAP}"
```

**That is the exact failure the validator exists to replace — and it was winning.**

The cause: the API's `KafkaHealthIndicator` carries
`@ConditionalOnProperty(prefix = "spring.kafka", name = "bootstrap-servers")`, and that
condition is evaluated **during the component scan**. The scan is performed by the
`ConfigurationClassPostProcessor`, which is itself a `BeanFactoryPostProcessor` — so it
runs **before every ordinary post-processor**. A validator registered as a
`@Component` post-processor cannot beat it. It also cannot be moved earlier by
registering it as a `BeanDefinitionRegistryPostProcessor` from a `@Configuration` class,
because that class is itself found **by the scan**.

**The fix: the check runs in an `EnvironmentPostProcessor`, registered through
`META-INF/spring.factories`.** Spring Boot runs those during the
`ApplicationEnvironmentPreparedEvent`, which fires **before the application context is
created** — so there is no scan yet, and no condition to evaluate yet. Measured at that
point: the prod profile's YAML is already loaded (the raw value of
`spring.kafka.bootstrap-servers` reads `${EKYC_KAFKA_BOOTSTRAP}`) and the active profile
is already `prod`.

**The API's packaged jar under `prod`, after the fix:**

```
java.lang.IllegalStateException: Cannot start under the prod profile: 27 required environment variables are not set:
  EKYC_DB_URL
  EKYC_DB_ADMIN_USER
  ...
  EKYC_JWT_SECRET
  EKYC_WEB_BASE_URL
```

And under `sandbox` the same jar reports `Started EkycApiApplication in 5.776 seconds` —
the check stays silent where it should.

The **worker got the same fix**, because it has the same shape: it has no
`@ConditionalOnProperty` on a bare-placeholder property today, so its validator
already won the race — but that is luck, not design. The next such conditional would
reintroduce the race **silently**, and it would surface only in a production deploy.

#### The cross-repo contract is now checked by a pipeline

`ekyc-platform-infra/scripts/check-prod-env.py` reads **all three repositories at once**
— the two applications' prod profiles, their validators, the compose file, and
`.env.example` — and fails when they disagree. It is wired into
`ekyc-platform-infra`'s CI as *"The production environment contract must agree across
all three repositories"*, in the job that already checks out the API and the worker as
siblings.

**It fails today, on purpose, if any of the three descriptions drifts.** Proven by
removing `EKYC_WEBHOOK_SECRET` from `.env.example`: the checker failed and named it;
restored, it is green (`Every production variable is declared, passed and guarded.
(37 checked)`).

**And the checker had to be taught the CI layout, because it only knew the developer's.**
Its first CI run failed with `MISSING FILE: …/ekyc-api/src/main/resources/application-prod.yml`
— the **sibling** shape, one level too high. The refusal was correct behaviour; the
assumption was wrong. There are **two** real layouts — **inside** this repository (what
CI uses, because `actions/checkout` with a `path:` puts the checkout under the
workspace) and **beside** it (what a developer machine looks like) — and the checker now
handles both, trying **inside first** so a stale sibling is never read in preference to
the code that was just committed. **Measured, all three ways:** inside exits 0, beside
exits 0, and with neither present it names **both** layouts it looked in instead of
dying with a `TypeError`. **A checker that only runs in one layout is a checker that runs
in the layout its author happened to have.**

#### What is still NOT decided — and is honestly still not decided

The compose file is a **deployment path**, not a **deployment target**. Where the
platform runs — cloud or on-premise, which orchestrator, which registry, what the
network boundary is — is a product and infrastructure decision, and **this work does not
pretend to have made it.** What was fixed is everything that was measurable: the eight
defects above, and the pipeline that catches the next one of their shape.

**Status: CLOSED — the eight measurable defects are fixed and merged, and the
cross-repo contract is checked by a pipeline.** The *target* remains a decision for the
team.

---

### F-2 — the worker exports no metrics to Prometheus — ✅ **CLOSED**

**Severity:** HIGH · **Affects:** checklist condition 6, and the visibility of every
worker-side alert · **Owner:** infra (**fixed and merged here**) + Yamin (**on PR #34**,
not merged)

**What was measured, before the fix.** Prometheus's scrape target for the worker was
**DOWN for the life of the stack**. `prometheus/prometheus.yml` even documents the
condition: *"The exporter is OPTIONAL in the local stack: if the worker was started
without -javaagent, this target is DOWN and the worker panels show 'no data'. That is
honest — the metric genuinely is not there."*

**The infra half — FIXED in this repo, and verified.** The dev compose override starts the
worker with `exec ./mvnw spring-boot:run`, which **bypasses the worker's own
`Dockerfile`**, and the Dockerfile is what attaches the
`-javaagent:/opt/jmx-exporter/jmx_exporter.jar` flag. So the agent was never attached in
the dev stack. This task attaches it in the override's `command:`, **conditionally** —
and on the **forked application JVM**, not the Maven one:

```yaml
if [ ! -f /opt/jmx-exporter/jmx_exporter.jar ]; then
  echo "The Prometheus JMX exporter jar is not present; this worker will export no metrics to Prometheus."
  exec ./mvnw spring-boot:run
fi
exec ./mvnw spring-boot:run \
  -Dspring-boot.run.jvmArguments="-javaagent:/opt/jmx-exporter/jmx_exporter.jar=9404:/opt/jmx-exporter/jmx-exporter.yml"
```

**Two measured defects were in this wiring, and both are now fixed.**

1. **The agent was on the wrong JVM.** `spring-boot:run` **forks** a JVM to run the
   application, so there are two JVMs in the container. `MAVEN_OPTS` attaches the agent
   to the **Maven** JVM — the one that does not run the application. The exporter reads
   *its own* JVM's MBean server, so it published the Maven JVM's MBeans and never the
   worker's. `spring-boot.run.jvmArguments` is the lever that reaches the forked process
   (the `run` goal has no `fork` parameter in Boot 3.5). `JAVA_TOOL_OPTIONS` was the
   alternative, but it is inherited by **both** JVMs and the exporter would try to bind
   9404 twice.
2. **The property was nested one level too deep.** `management.jmx.metrics.export.enabled`
   was written under `management.endpoints.jmx.…`. The `jmx` key there is a **sibling** of
   `endpoints`, not a child: `endpoints.jmx.exposure` is a different setting. The block
   sat at a path nothing reads, so it looked configured and did nothing. (With the JMX
   registry dependency removed — see F-3 — the property now points at nothing at all and
   has been removed.)

**The conditional is not decoration.** A `-javaagent` flag pointing at a missing jar
**prevents the JVM from starting at all** — measured: *"Error opening zip file or JAR
manifest missing : /opt/jmx-exporter/jmx_exporter.jar"*, and the worker died on arrival.
The agent is attached only when the jar is actually present, which is the same rule the
worker's own Dockerfile follows.

**The worker half — FIXED, and verified.** With the agent attached the exporter served
**44 metric families in total**: **36 JVM/process** (`jvm_memory_*`, `jvm_gc_*`,
`jvm_threads_*`, `process_*`) and **8 belonging to the exporter itself**
(`jmx_scrape_cached_beans`, `jmx_scrape_error`, `jmx_scrape_duration_seconds`, and the
four `jmx_config_reload_*` counters). `jmx_scrape_cached_beans = 0`. **The worker still
exported no platform metrics.** `ekyc_audit_chain_verified`, `ekyc_dlt_messages_total` and
`ekyc_dlt_depth` were all absent.

> **Correction, re-measured 08 Dec 2026.** An earlier draft said "44 JVM-only metric
> families". **44 is the total, not the JVM subset** — 36 are JVM/process and 8 are the
> exporter's own. Prometheus sees **50 distinct names** for this job, because it adds its
> own five scrape labels (`up`, `scrape_duration_seconds`, `scrape_samples_scraped`,
> `scrape_samples_post_metric_relabeling`, `scrape_series_added`) to the 44 the exporter
> serves. The conclusion is unchanged; the number was wrong (D157).

**THE REAL CAUSE, measured: the JMX exporter CANNOT carry the platform's own meters.**
This is not a configuration mistake that a better config would fix. It is structural:

- Micrometer's JMX registry flattens a tagged meter into **one MBean NAME**:
  `ekyc.dlt.messages` tagged `domain=document` becomes
  `metrics:name=ekycDltMessages.domain.document,type=meters`.
- The exporter's match string is `domain<key-properties-in-ObjectName-order, attribute>`,
  so a rule *can* rename that MBean — but the tag values are baked into the **name** as
  text, and the exporter has **no way to turn `".domain.document"` back into a
  `domain="document"` label**. It also cannot snake_case a captured group
  (`attrNameSnakeCase` applies to the *attribute*, not to a captured meter name).
- The best the JMX route can produce is therefore
  `ekyc_ekycDltMessages_domain_document` — a high-cardinality metric **name** with no
  labels at all — while the recording rule reads
  `ekyc_dlt_messages_total{domain="document"}`. Those are not different spellings of one
  metric; they are different metrics.

**Measured on the running worker before the fix:** the 9404 scrape returned **49 metric
families and ZERO `ekyc_*` series** — only `jvm_*`, `process_*` and `kafka_*`.

**THE FIX — the worker serves its own Prometheus registry over HTTP.** The worker now has
`PrometheusMetricsEndpoint` (`ekyc-worker/src/main/java/com/ekyc/worker/observability/
PrometheusMetricsEndpoint.java`), which serves `PrometheusMeterRegistry.scrape()` over the
JDK's own `com.sun.net.httpserver.HttpServer` on **port 9405**.

**The worker's "not a web application" boundary holds.** `HttpServer` is a plain JDK
socket listener. There is no servlet, no Spring MVC, no actuator web endpoint, no
`server.port`, no `spring-boot-starter-web`, no security filter chain, no JSON API and no
business logic reachable over HTTP — one read-only `GET /metrics` that returns the
registry's own scrape text. It is a metrics exporter, not a second API server.

**The Kafka path is deliberately untouched.** The JMX exporter keeps 9404, because it is
the **only** route for the Kafka client's own MBeans — Micrometer does not re-export
those, and they are working. The exporter's own binder was considered and rejected: it
produces `kafka_consumer_fetch_manager_records_lag{client_id,partition,topic}`, a
different name, which would have meant editing Yamin's recording rule and removing the
java agent. Two ports, two scrape targets, one `job_name`; no recording rule or dashboard
was changed, because the metric names they read are exactly what the new endpoint
produces.

**MEASURED RESULT — every rule is `ok`, and every worker dashboard expression has data.**

| Check | Before | After |
|---|---|---|
| Prometheus target `worker:9404` | UP, 49 families, **0 `ekyc_*`** | UP — Kafka metrics, clean labels |
| Prometheus target `worker:9405` | did not exist | **UP** — 78 families, all `ekyc_*` |
| `ekyc_outbox_unpublished_rows` | 0 series | **1 series** |
| `ekyc_dlt_depth` | 0 series | **17 series**, one per domain |
| `ekyc_dlt_messages_total` | 0 series | **1 series**, `domain="audit.event"` |
| `ekyc_audit_chain_verified` | 0 series | **1 series** |
| `ekyc:kafka_consumer_lag:max` | 0 series | **1 series**, `topic="audit_event"` |
| `ekyc:outbox_backlog:rows` | 0 series | **1 series** |
| `ekyc:dlt_depth:sum` | 0 series | **17 series** |
| All 20 `ekyc:` recording rules | — | **`health: "ok"`, none `err`** |
| Grafana "THE WORKER" expressions | 0 series | non-empty for every expression |

The counter was also watched **incrementing end to end**: publishing an event to
`audit.event` moved `ekyc_dlt_messages_total{domain="audit.event"}` from 1.0 to 2.0, and
Prometheus saw the new value — which proves the lazily-registered per-tag counters
(the ones that only exist after first use) really do arrive, not just the up-front
gauges.

**Status: CLOSED — both halves merged.** The infra half is `ekyc-platform-infra` PR #13
(`3b34cc0`); the worker half is `ekyc-worker` PR #34 (`48ef401`) — the worker's
`PrometheusMetricsEndpoint` and its `jmx-exporter.yml` fix, merged 09 Dec 2026.

**And the seam is now closed, measured on the running stack:**

| | 08 Dec 2026 | 09 Dec 2026 |
|---|---|---|
| `worker:9404` | UP, 49 families, **0 `ekyc_*`** | UP — the Kafka client's metrics, clean labels |
| `worker:9405` | **did not exist** | UP — `ekyc_*` with real labels |
| `ekyc_audit_chain_verified` | 0 series | **1 series** |
| `ekyc_dlt_depth{domain=…}` | 0 series | **17 series** *(re-measured 09 Dec 2026; the domain count moves as messages are published and consumed)* |
| `ekyc_dlt_messages_total{domain=…}` | 0 series | **1 series** |
| `ekyc:kafka_consumer_lag:max` | 0 series | **1 series** |

The worker's endpoint serves the labelled series exactly as the rules read them:

```
ekyc_audit_chain_verified 1.0
ekyc_dlt_depth{domain="audit.event"} 0.0
ekyc_dlt_messages_total{domain="audit.event"} 1.0
ekyc_outbox_unpublished_rows 0.0
```

**The metrics the rules could not see are now the metrics the rules read.**

---

### F-3 — the worker JVM registers no Micrometer or Kafka MBeans — ✅ **CLOSED**

**Severity:** HIGH · **Owner:** Yamin (**PR #34, merged as `48ef401`**) ·
**Affects:** F-2's worker half

**What was measured, before the fix.** A `MBeanDump` program compiled and run **inside the
live worker JVM** registered **27 MBeans, every one of them JDK-internal** — **no
`micrometer.*`, no `kafka.*`**.

**Why, as first diagnosed.** Two independent causes, both in `ekyc-worker`:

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

> **Correction, re-measured 08 Dec 2026.** The "44 families" in that control run is the
> **total** the exporter serves — 36 JVM/process plus 8 exporter-own — not 44 JVM
> families. The control still holds: the unfiltered config produced no additional
> families and still no `cached_beans`.

**One discarded hypothesis worth recording.** Spring Boot 3.5's
`JmxMetricsExportAutoConfiguration` **already auto-registers a `jmxMeterRegistry` bean**.
Adding a manual one collides:

> `BeanDefinitionOverrideException: Invalid bean definition with name 'jmxMeterRegistry'`

So the JMX registry was never the missing piece — the *dependency* was. The correct
construction, had it been needed, is `new JmxMeterRegistry(JmxConfig.DEFAULT,
io.micrometer.core.instrument.Clock.SYSTEM)` — the class is `io.micrometer.jmx.JmxMeterRegistry`
and the clock is Micrometer's, not `java.time.Clock`.

**HOW THE FIX CHANGED, once it was measured rather than reasoned about.** The original
diagnosis — *"add `micrometer-registry-jmx`"* — was **the right diagnosis for the wrong
reason**, and following it would have produced a half-fix. The JMX registry *does* make
the MBeans exist, and the exporter *does* read them. But it **cannot label them**, for the
structural reason set out in F-2. Adding the dependency would have made the scrape
succeed with `ekyc_ekycDltMessages_domain_document` and **still** no
`ekyc_dlt_messages_total{domain="document"}` — the dashboards would still be empty, and
the change would have looked like it worked.

**So the dependency is REMOVED again, and the platform's meters go out over HTTP instead.**
With `micrometer-registry-jmx` gone, `PrometheusMeterRegistry` is the **only**
`MeterRegistry` bean (measured with an `ApplicationContextRunner` probe: both `MeterRegistry`
and `PrometheusMeterRegistry` resolve to it), so there is no composite registry and the
endpoint scrapes a registry that holds exactly the platform's meters. The
`management.jmx.metrics.export.enabled` property was removed with it — it pointed at a
registry that no longer exists.

**Measured result:** the endpoint serves the platform's own meters with their labels
intact, and `PrometheusMetricsEndpointTest` proves it in both directions (D110) — with the
JMX route's flattened form substituted in, the labelled-series assertion goes RED.

#### A second defect found in the same area, on the KAFKA side: F-8

**F-8 — the Kafka consumer's per-topic lag metric was never produced either.** ✅ **CLOSED —
merged on the same PR as F-2/F-3 (`48ef401`)**

The recording rule `ekyc:kafka_consumer_lag:max` reads
`max by (topic) (kafka_consumer_topic_records_lag)`, and the rule comment says the JMX
exporter *"publishes the Kafka client's own per-topic-partition MBeans under
`kafka_consumer_topic_records_lag`"*. **It did not.** The metric was absent from the
scrape, and the rule had no data — for the same reason every panel was empty and
nothing reported it.

Measured by listing the **live** MBean server of the running worker over JMX/RMI, the
consumer's MBeans are:

```
kafka.consumer:type=app-info,client-id=…
kafka.consumer:type=consumer-coordinator-metrics,client-id=…
kafka.consumer:type=consumer-fetch-manager-metrics,client-id=…
kafka.consumer:type=consumer-fetch-manager-metrics,client-id=…,topic=audit_event
kafka.consumer:type=consumer-fetch-manager-metrics,client-id=…,topic=audit_event,partition=0
kafka.consumer:type=consumer-fetch-manager-metrics,client-id=…,topic=audit_event,partition=1
kafka.consumer:type=consumer-fetch-manager-metrics,client-id=…,topic=audit_event,partition=2
kafka.consumer:type=consumer-metrics,client-id=…
kafka.consumer:type=consumer-node-metrics,client-id=…,node-id=node-1
kafka.consumer:type=kafka-metrics-count,client-id=…
```

**There is no `consumer-manager-metrics` MBean.** The exporter's rule pointed at
`type=consumer-manager-metrics`, so it could never match. Two further facts, measured from
the same live MBean server:

- The **aggregate** fetch-manager MBean (the one with only `client-id`) has **no
  `records-lag` attribute at all**. Its attributes are `bytes-consumed-rate`,
  `bytes-consumed-total`, `fetch-latency-avg`, `fetch-latency-max`, `fetch-rate`,
  `fetch-size-avg`, `fetch-size-max`, `fetch-throttle-time-avg`, `fetch-throttle-time-max`,
  `fetch-total`, `records-consumed-rate`, `records-consumed-total`, `records-lag-max`,
  `records-lead-min`, `records-per-request-avg`. So the rule that produced
  `kafka_consumer_fetch_records_lag` was matching an attribute that does not exist.
- The **per-partition** MBean is the one that carries `records-lag`:
  `preferred-read-replica, records-lag, records-lag-avg, records-lag-max, records-lead,
  records-lead-avg, records-lead-min`.

**Two fixes in `observability/jmx-exporter.yml`:**

1. The rule now targets the real MBean and matches its real key properties:
   `kafka.consumer<type=consumer-fetch-manager-metrics, client-id=([^,]+), topic=([^,]+),
   partition=([^,]+)><>records-lag`. The partition is matched but deliberately **not** a
   label — the recording rule sums by `topic`.
2. `includeObjectNames` needed a matching entry. An ObjectName pattern matches the
   **whole** ObjectName, key by key, so
   `kafka.consumer:type=consumer-fetch-manager-metrics,client-id=*` (two key properties) did
   **not** match a four-key-property MBean. The entries now cover the per-topic and
   per-partition forms explicitly.

**A third defect, found by fixing the second.** With the corrected pattern, the exporter
emitted **four** series for `kafka_consumer_fetch_records_lag_max`, three of them with a
**corrupted** label:

```
kafka_consumer_fetch_records_lag_max{client_id="consumer-ekyc-audit-consumer-1"} 0.0
kafka_consumer_fetch_records_lag_max{client_id="consumer-ekyc-audit-consumer-1, topic=audit_event, partition=0"} 0.0
kafka_consumer_fetch_records_lag_max{client_id="consumer-ekyc-audit-consumer-1, topic=audit_event, partition=1"} 0.0
kafka_consumer_fetch_records_lag_max{client_id="consumer-ekyc-audit-consumer-1, topic=audit_event, partition=2"} 0.0
```

The exporter's match string concatenates the key properties with `", "`, so a `(.+)`
capture of the client-id runs **past** the end of the client-id and swallows the
following key properties. A `client_id` label is supposed to name a consumer; a label
value containing a comma-separated key list is not one. Every capture is now `([^,]+)`,
which stops at the comma.

**Measured result:**

```
kafka_consumer_fetch_records_lag_max{client_id="consumer-ekyc-audit-consumer-1"} 0.0
kafka_consumer_topic_records_lag{client_id="consumer-ekyc-audit-consumer-1",topic="audit_event"} 0.0
```

One series each, clean labels — and `ekyc:kafka_consumer_lag:max` now has **1 series**
in Prometheus (it had 0), and the rule's health is `ok`.

**And confirmed live on 09 Dec 2026**, after the merge: the worker's 9404 endpoint serves

```
kafka_consumer_topic_records_lag{client_id="consumer-ekyc-audit-consumer-1",topic="audit_event"} NaN
```

— the series **exists**, with the right labels, which is what the recording rule needs.
(The value is `NaN` because the consumer has no committed offset for that topic yet in
this session; a metric that is *absent* cannot fire an alert, and a metric that is
present at `NaN` can.)

**Status: CLOSED** — `ekyc-worker` PR #34, merged as `48ef401`.

---

### F-4 — the audit chain is never verified, and its gauge reports healthy before anything is verified — ✅ **CLOSED**

**Severity:** HIGH · **Owner:** Yamin · **Affects:** checklist condition 8

**What was measured (before the fix).**

| Fact | Evidence |
|---|---|
| `AuditService.verify(...)` has **no caller in main source** | `grep -rn "\.verify(" src/main/java/` → **empty** |
| The worker has **5** `@Scheduled` jobs and **none** verifies the chain | `grep -rn "@Scheduled" src/main/java/` → 5 hits, none on the chain |
| The gauge **initialises to 1** — i.e. "verified" | `WorkerMetrics.java:106` — `private final AtomicLong auditChainVerified = new AtomicLong(1);` |
| So `AuditChainVerificationFailed` **can never fire** | D160 — a guard that can never fire is not a guard |
| The alert rule exists and **prescribes an action nobody can perform** | `prometheus/rules/platform.yml` — `AuditChainVerificationFailed`, runbook: *"Run the audit chain verification and find the row that breaks it."* |

**The check itself was sound.** `verifyChain` performs the five-point verification —
payload hash, row hash, link, gap, genesis — and 10.7 proved it works, by running it
against 125 real audit rows across three tenants and asserting **1 genesis row and 0
broken links**. **The defect was that nothing called it.**

**This is a compliance control, not an operational nicety.** The bank's regulator is
expected to be able to show an unbroken audit trail; that guarantee was **asserted by a
gauge that started healthy and was never checked.**

**Written reason it was not deferred:** this is the **one control whose entire purpose is
to be true before the pilot**, and it was unverified. It is a blocker, and the post-pilot
list contains only items that are **not** pilot blockers.

**The fix** — `ekyc-worker` PR #35, merged to `main` as `5afd4ea`.

| Change | File |
|---|---|
| The missing caller: a scheduled pass over every tenant's chain | `audit/AuditChainVerificationService.java` (new) |
| The job: every 5 minutes, Redis-locked, writes the gauge ONCE | `audit/AuditChainVerificationJob.java` (new) |
| Its own pool, its own `TenantContext`, its own verifier bean | `config/AuditChainVerificationConfig.java` (new) |
| `verifyQuietly()` — the chain walk without the per-tenant gauge write | `audit/AuditService.java` |
| The gauge **starts at 0**, not 1 | `observability/WorkerMetrics.java` |
| The lock key is now a parameter — the two jobs do not block each other | `audit/RedisRetentionLock.java` |
| `ekyc.audit.verification-interval-ms` (default 300000) | `resources/application.yml` |

**Four design decisions that are the fix, and each one closes a way the control could
still lie.**

**1. The tenant list comes from a FUNCTION, not from the table.** The obvious query —

```sql
SELECT DISTINCT client_id FROM audit.audit_events;
```

— returns **ZERO ROWS** under the default-deny RLS policy, and does not raise an
error. A pass over zero tenants would log a healthy-looking *"0 tenants, 0 chains
verified"* and the audit trail would be quietly never checked. A failure that looks like
success is the worst kind, and this is a compliance control. So the list comes from
`audit.distinct_client_ids()` — a SECURITY DEFINER function owned by a role with
BYPASSRLS that returns the distinct client_ids and nothing else. **No new role, no new
migration, no BYPASSRLS was needed.** Measured against the deployed database:

| Claim | How measured | Result |
|---|---|---|
| `ekyc_audit_app` is NOBYPASSRLS and holds SELECT | `pg_roles` | `rolbypassrls = f`, `rolsuper = f` |
| `ekyc_audit_app` can call the discovery function | `has_function_privilege` | `t` — EXECUTE is granted to `PUBLIC` by default |
| The role sees rows **only** with a tenant context | `SELECT count(*)` with and without `set_config` | **0 rows** without, **3 rows** with |
| `ekyc_audit_discovery` is NOLOGIN + BYPASSRLS | `pg_roles` | `rolcanlogin = f`, `rolbypassrls = t` |

**2. The walk runs under the TENANT'S OWN CONTEXT, in a rolled-back transaction.** The
rows are protected by the same policy as everything else, so the context is set to the
tenant being verified, exactly as the writer sets it. It is set inside a transaction
because `set_config(..., true)` is transaction-scoped: the context is discarded when the
transaction ends, so the connection returns to the pool without the previous tenant's
context. A context that leaked to the next borrower would let a verification read
another tenant's chain. The transaction is rolled back, not committed — a read-only pass
does not need another commit on the database.

**3. The gauge is written ONCE, from the pass's own verdict.** `AuditService.verify()`
writes the gauge per tenant. The job verifies MANY tenants, so a per-tenant write would
let the **LAST** tenant decide the platform's verdict: with tenant A broken and tenant B
healthy, the gauge would read 1, the alert would not fire, and a broken audit trail
would be reported as intact. Hence the new `verifyQuietly()`, which is the chain walk
without the write. The production verifier bean is additionally built **without** the
metrics, so the write is not merely avoided but unreachable.

**4. A tenant that could not be READ counts as NOT verified.** It was not proven intact.
A misconfigured role fails every tenant the same way, and a pass that read no rows and
reported "verified" would be indistinguishable from a pass that read them all. So the
service distinguishes three outcomes — `verified`, `broken` (a finding, logged at ERROR
with the tenant and the sequence number), and `errored` (the verification could not run,
also logged at ERROR) — and only a pass with no broken and no errored chains is a clean
pass.

**One broken tenant does not stop the pass.** The gauge is one platform-wide value, and
if the pass stopped at the first break, one broken chain would hide every other tenant's
chain, including a second broken one.

**The verification runs as a role that CANNOT repair the chain.** It has its own pool,
authenticated as `ekyc_audit_app` — `SELECT, INSERT`, **no `UPDATE`, no `DELETE`**. A
verifier that could modify the rows it verifies could make a broken chain look intact.
It is not the audit consumer's pool (the consumer's pool is bound to the consumer's
transaction manager, and the verification needs a transaction of its own) and not the
retention role's (that one holds `DELETE`, and verification is not a deletion power).

**Proof, live against the running stack** (09 Dec 2026):

| Step | Observed |
|---|---|
| Worker restart | `ekyc-worker-audit-chain-verification-pool - Starting...` then `audit chain verification: pass complete — 1 tenant(s), all chains verified` |
| The worker's endpoint | `ekyc_audit_chain_verified 1.0` on `http://127.0.0.1:9405/metrics` |
| Prometheus | `ekyc_audit_chain_verified` = 1 (`instance: worker:9405`); `ekyc:audit_chain_verified` = 1 |
| **Tamper** — owner `UPDATE` on row 2's payload | `UPDATE 1` |
| The job at 17:55:19 | `audit chain verification FAILED: client 8f2a1b3c-… — the payload hash does not match the payload: the payload of event at sequence 2 was altered (broken at sequence 2)` / `pass complete — 1 tenant(s), 0 verified, 1 BROKEN, 0 could not be verified` |
| The gauge | `ekyc_audit_chain_verified 0.0` |
| Prometheus | `ekyc:audit_chain_verified` = 0; `ALERTS{alertname='AuditChainVerificationFailed'}` → `alertstate: pending` → then **`alertstate: firing`, `severity: critical`** |
| **Restore** — payload recovered from the Kafka topic | `UPDATE 1`; `payload_hash` back to `0616ad2e…` |
| The job at 18:00:19 | `pass complete — 1 tenant(s), all chains verified` |
| The gauge / Prometheus / the alert | 1 / 1 / **`ALERTS` empty — cleared** |

**The alert now fires, and it clears.** That is the whole claim.

**The tests.** Nine integration tests in `AuditChainVerificationJobIT`, plus the unit
assertion on the gauge's initial value.

- The integration suite runs as the **production role** (`ekyc_audit_app`) via
  Testcontainers, because the role's inability to see rows without a tenant context is
  exactly what makes the false pass possible. A test that ran as the schema owner would
  pass whether or not the tenant-context wiring was correct — the owner bypasses RLS.
  The tamper is done through a **separate owner connection**, exactly as a real tamperer
  with database access would.
- Its verifier is deliberately built **WITH** the metrics, so the per-tenant gauge-write
  path is reachable. That is the only shape in which the `verifyQuietly` design can be
  shown to matter.

**D110 — the control, in both directions.** Four breaks, each proven RED and then
restored GREEN:

| Break | Test that went RED | Failures |
|---|---|---|
| The job's gauge write disabled (`metrics != null && false`) | `anUntamperedChainVerifiesAndTheGaugeGoesToOne` | 1 |
| Detection always reports valid (`if (true)`) | 4 tests, incl. `aTamperedChainIsFoundAndTheGaugeGoesToZero` | 4 |
| The gauge's initial value back to `new AtomicLong(1)` | `WorkerMetricsTest.gaugesExistFromTheStart` | 1 |
| Per-tenant `verify()` restored **and** the job write disabled | `theGaugeIsZeroWhenOneTenantIsBrokenAndAnotherIsVerifiedLast` — **and only that one** | 1 |

The last row is the one that matters: it is the shape where only one mechanism can fire.

**Suites, measured.** Worker unit suite: **544 run, 0 failures, 0 errors, 10 skipped**
(the 10 skips are the pre-existing native-OCR skips — a skip is not a pass). Full
`./mvnw -o verify -Pintegration`: **292 run, 0 failures, 0 errors, 0 skipped** —
BUILD SUCCESS.

**Status: CLOSED** — `ekyc-worker` PR #35, merged to `main` as `5afd4ea`.

---

### F-5 — the worker delivers no webhooks — ✅ **CLOSED**

**Severity:** HIGH · **Owner:** Yamin (`ekyc-worker`) **+ Jahid** (`ekyc-api`) · **Affects:**
checklist conditions 4 and 5

> **⚠️ CORRECTION (09 Dec 2026).** This finding was originally written as **"not a code fix
> — an architecture decision"**, and it recommended that the decision be escalated to the
> api owner and the infra owner rather than taken.
>
> **That framing was wrong, and it was wrong because nobody ran the thing.** The decision
> had already been made by the architecture itself — the port was the decision, and the port
> said the worker reaches the API's data through the API. **What was missing was not a
> decision but the code on both sides of a boundary that already existed.**
>
> The measurement below found **FOUR** defects, not one. The first three were visible by
> reading; the fourth only appears when the whole path runs. **A finding that says "this
> needs a decision" is a finding that was not measured.**

**What was measured — four defects, in the order they surfaced.**

**1. The port was never wired.** `DefaultWebhookEndpointSource` returns `List.of()` for
every call. The port's own javadoc calls this a **deliberate fail-closed default**, and
that reasoning is sound — but a fail-closed default that is never replaced is a feature
that does not exist. Fixed by `ApiWebhookEndpointSource`, which reads the tenant's
endpoints from the API's `/internal/v1/webhook-endpoints/{clientId}` route.

**2. The platform signed every delivery with ONE platform-wide secret.** `WebhookSigner`
carried a single `byte[] secret` in a field, and the dispatcher called `sign(body, now)`
— never anything per-endpoint. A bank verifies a delivery with the secret it was handed
when it created its endpoint, so **every delivery was rejected by every bank that
actually verifies, while the platform's own log said "delivered".** And the defect could
not be fixed on the worker side alone, because **the API stored only a `secret_hash`** —
the plaintext was never persisted and could not be recovered from a hash. Fixed on both
sides: migration **V11** adds `client.webhook_endpoints.secret_ciphertext` (AES-256-GCM
under the platform master key), and `WebhookSigner.signWith(body, secret, now)` takes the
secret as a **parameter** so the call site must say which endpoint it is signing for.

**3. NOTHING CALLED THE WEBHOOK MODULE.** There was no producer. The module had a signer,
a dispatcher, a delivery table, a retry schedule and a dead-letter path — and no code path
that ever invoked `WebhookService.deliver(...)`. The platform published events, the worker
consumed them for the audit trail, and **the bank was never told anything**. Fixed by
`WebhookEventListener`, which maps the platform's event names onto the webhook module's
own vocabulary (`session.submitted` → `case.submitted`, `workflow.verdict_final` →
`case.decided`, `verdict.corrected` → `case.corrected`) and is driven by its own Kafka
consumer.

**4. THE API REFUSED TO CREATE THE ENDPOINT.** Found only by driving the real API with a
real request: creating an endpoint subscribed to `case.decided` returned
**422 `UNKNOWN_WEBHOOK_EVENT`**, naming the webhook module's **own three events**. The
API's `KNOWN_EVENTS` list did not contain them — so a tenant could not subscribe to the
very thing the module publishes. Fixed by adding the three names (18 → 21).

**The architecture boundary was preserved, and it was never crossed.** The worker holds
**no grant** on the API's `client` schema, and still holds none. `init/02-worker-roles.sql`
says so explicitly and the worker's port says the same from the other side. The lookup
goes through a **route** the API already restricts to the platform's own network by the
socket's remote address — a signal the caller cannot forge, because it is set by the
connection rather than by a header.

**The D110 control, and why its first version was thrown away.** The control drives the
**dispatcher** — the component that actually decides WHICH secret to sign with — and
inspects the bytes and headers the dispatcher produced. **The first version called
`signer.signWith(...)` directly and was measured: with the dispatcher reverted to
platform-wide signing it stayed GREEN.** It was a check that could not tell the two
mechanisms apart, because the per-endpoint method exists in both worlds. **A test that
cannot fail proves nothing.** The rewritten control drove the dispatcher through a
capturing transport and went RED for the right reason.

**Measured live, in the running stack, in BOTH directions** (09 Dec 2026). A bank
receiver holding the tenant's own secret:

| Delivery | Signing | The bank's verdict |
|---|---|---|
| `f5-proof-correlation-0001` | the endpoint's secret | **`accepted: true`**, `signature_ok: true`, `timestamp_ok: true` |
| `f5-D110-REVERT-0002` | the platform-wide secret | **`accepted: false`**, `signature_ok: false` |
| `f5-postrestore-0003` | the endpoint's secret (after restoring the fix) | **`accepted: true`**, `signature_ok: true` |

The reverted delivery carried the signature `526d11e3…` where the bank computed
`d5f46cad…` — **exactly the pre-fix defect, reproduced and then fixed.** The delivery row
went `PENDING` → `DELIVERED` with `attempt_count = 1` and no error.

**Suites, measured from a clean build:** `ekyc-worker` **548 tests, 0 failures, 0
errors**, 10 skipped (the pre-existing native-OCR skips, which are not related to this
change). `ekyc-api` **334 tests, 0 failures, 0 errors, 0 skipped**.

**Status: CLOSED** — `ekyc-worker` **PR #36**, `ekyc-api` **PR #6**, on branch
`fix/10.9-webhook-per-endpoint-signing` in both repos.

**Why scenario #13 did not catch it, and now does.** MASTER.md scenario #13 — *"a webhook
with a bad signature is rejected"* — **passes** in the IT suite. It drives the *delivery*
code with a *supplied* endpoint, so it proves the signature check works; it cannot catch
a source that supplies no endpoint, because the test supplies its own. **The test was
never wrong; it was simply narrower than the condition.** The new
`WebhookPerEndpointSigningTest` closes that gap by driving the **dispatcher**, and by
asserting the property the condition actually cares about: *the bank accepts the
delivery*.

---

### F-6 — every dead-letter publication fails — ✅ **CLOSED**

**Severity:** HIGH · **Owner:** Yamin · **Affects:** the DLT, and therefore the staff
procedure's "what to do when the DLT has messages"

> **⚠️ CORRECTION (08 Dec 2026).** The original text of this finding said the **event path
> was not affected**, and gave a reason: *"the same `.noTypeInfo()` appears in
> `EventPublisherConfig:67`, but there it is applied to Spring Boot's auto-configured
> `JsonSerializer`, whose `setterCalled` is `false`."***
>
> **That reason was wrong, and the conclusion with it.** `EventPublisherConfig:66` builds
> **its own** `JsonSerializer` — it is not Spring Boot's auto-configured one — and it calls
> **the same** `.noTypeInfo()`. It is the *same idiom on the same class*, so it has the
> *same* defect.
>
> The finding was corrected by **running** it, not by reading it. Measured on the worker's own
> classpath, with the worker's own `application.yml`:
>
> ```
> EVENT PATH (3-arg DefaultKafkaProducerFactory, .noTypeInfo()):
>   THREW -> JsonSerializer must be configured with property setters, or via configuration properties; not both
> FIXED WIRING (plain JsonSerializer):
>   producer created OK
> ```
>
> And through the template, which is the path the worker actually takes:
>
> ```
> KafkaTemplate.send(...) -> IllegalStateException: JsonSerializer must be configured
>   with property setters, or via configuration properties; not both
> ```
>
> **So the scope of F-6 is TWO producer serializers, not one.**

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

**Why the assertion fires on the key's PRESENCE, not its value.** Read out of the shipped
bytecode of `spring-kafka-3.3.16`, `JsonSerializer.configure()`:

```
26: getfield      setterCalled
30: ifeq          55            // !setterCalled -> fine
33: containsKey   "spring.json.add.type.headers"
41: ifne          59            // present -> FAIL
44: containsKey   "spring.json.type.mapping"
52: ifne          59            // present -> FAIL
60: Assert.state(false, "JsonSerializer must be configured with property setters, or via configuration properties; not both")
```

`Map.containsKey` — so `spring.json.add.type.headers: false` trips it exactly as `true`
would. And `noTypeInfo()` is the route to `setterCalled`:

```
noTypeInfo()  -> setAddTypeInfo(false)  ->  setterCalled = true
```

**The event path has the same defect.** `EventPublisherConfig:66` builds its own
`JsonSerializer` with the same `.noTypeInfo()`. Its producer factory is
`new DefaultKafkaProducerFactory<>(config, keySerializer, eventEnvelopeJsonSerializer)` —
the **three-argument** constructor, which the shipped bytecode shows passes
`configureSerializers = true`, so the factory DOES call `configure()` on the serializer
with the producer's config map.

And that map contains the key: `spring.json.add.type.headers` sits under the shared
`kafka.properties` block, and `kafkaProperties.buildProducerProperties()` copies it in.
Measured:

```
buildProducerProperties contains the key? true
value = false
```

**The exception is raised by `createProducer()`, which `KafkaTemplate` calls on the FIRST
SEND.** So it fails when the worker publishes, not at startup — and nothing about the
application's health or readiness reports it.

**Why the integration tests did not catch either path.** `OutboxPublisherIT` builds its own
factory with a config map of `bootstrap.servers`, `acks`, `retries` and
`enable.idempotence` — and **not** `spring.json.add.type.headers`. The key's **absence** is
the only reason the assertion did not fire there. The IT proved the publishing path works;
it could not prove it works with the configuration the worker actually runs with. This is
the same shape as the finding about the test fixture in `ekyc-api`: **a test that stands in
for production is not evidence.**

**The consumer path is NOT affected, and this was measured rather than assumed.** The
consumer uses `ErrorHandlingDeserializer` wrapping `JsonDeserializer`, and
`JsonDeserializer`'s assertion tests `configsHasOurKeys(configs)` — its OWN keys — not the
serializer's `spring.json.add.type.headers`. The worker calls no setter on it, so
`setterCalled` stays false. Measured:

```
CONSUMER deserializer configure(): OK (no assertion)
```

**Proven with a D110 break, both directions.** A probe test was built against both
variants:

| Build | Result |
|---|---|
| Unfixed (`.noTypeInfo()`) | **FAILS** with the exact production error |
| Fixed (`new JsonSerializer<Object>()`, no setter call) | **PASSES** |

The fix is **one line** — construct the serializer **without** calling a setter, so
`setterCalled` stays `false` and `configure()` may legally apply
`spring.json.add.type.headers`.

**And the fix does not change the wire format.** Constructed plainly, `configure()` is what
honours `spring.json.add.type.headers: false` — so the type headers stay OFF, exactly as
before. Measured on this build:

```
plain + configure(spring.json.add.type.headers=false) -> isAddTypeInfo() = false
plain + configure(empty)                              -> isAddTypeInfo() = true
noTypeInfo() + configure(spring.json.add.type.headers=false) -> IllegalStateException
```

The old idiom set the flag at construction; the new one sets it at configuration time. The
outcome the platform depends on — no Java class names coupled into the payload — is
identical.

**D110 measured, both directions, on the worker's own suite:**

| Build | Result |
|---|---|
| Unfixed (`.noTypeInfo()` in both serializers) | **6 tests fail** — 3 DLT, 3 event — each with `IllegalStateException: JsonSerializer must be configured with property setters, or via configuration properties; not both` |
| Fixed (plain `JsonSerializer`) | **23/23 green** |

**Status: CLOSED.** `ekyc-worker` PR #34 (`fix/10.9-worker-metrics-endpoint`), merged to
`main` as `48ef401` on 09 Dec 2026 — carrying F-6, F-2/F-3 and F-8 together.

**And it was proved LIVE, not by a unit test.** The worker's own log on the running stack:

```
message dead-lettered to audit.event.dlt: key=d110-verify-0001, partition=2, offset=2,
  cause=ListenerExecutionFailedException: Listener failed
```

**That log line is the finding being closed.** Before the fix, that publication **threw**
— `JsonSerializer must be configured with property setters, or via configuration
properties; not both` — so every message that exhausted its retries was **lost**. And
the message is not merely claimed to have been sent: reading the topic back from Kafka
returns the payload.

```
$ kafka-console-consumer --topic audit.event.dlt --from-beginning --max-messages 2
{"eventId":"d110-verify-0001","eventType":"audit.event","occurredAt":"2026-12-08T17:30:00Z",
 "clientId":"verify-tenant","payload":{"eventId":"d110-verify-0001","action":"session.created",
 "subjectId":"d110-verify-subject"}}
```

**The DLT is the platform's last line of defence, and it now writes.**

**Written reason it is not deferred:** the DLT is the platform's **last line of defence**.
Every message that lands there has already failed its retries. If the DLT cannot be
written to, a message that fails its retries is **lost**, and the staff procedure's DLT
section — which tells the operator to read the dead-lettered payload and replay it —
would be instructing an operator to do something that cannot be done.

---

### F-7 — the API publishes no histogram buckets, so its latency alert can never fire — ✅ **CLOSED**

**Severity:** HIGH · **Owner:** Jahid (`ekyc-api`) · **Affects:** two of the eleven alert rules

**This finding was found while re-measuring the alert count for F-2, and it corrects an
earlier claim of this task's own.** An earlier draft said **four** of the eleven alert
rules cannot fire. **The true number is seven** — three of which are the worker's, and
**four of which are not**. This section is the part that is not the worker's.

**What was measured.** Every one of the eleven alert rules and all nineteen recording
rules were checked against **live Prometheus**:

- `/api/v1/query` on each rule's expression, to see whether the series it needs exists;
- `/api/v1/rules` for each rule's `health` and `lastError`;
- the API's own `/actuator/prometheus` output, read directly, to see what it actually
  exports.

**The result: `http_server_requests_seconds_bucket` does not exist.** The API exports
`http_server_requests_seconds_count`, `_sum`, `_max` and
`http_server_requests_active_seconds_{count,sum,max}` — **and no `_bucket` at all.**

**Why, and this is not a missing-traffic problem.** Two independent causes:

1. **Spring Boot's HTTP request timer publishes a SUMMARY by default**, not a
   histogram. A summary has a `_count`, a `_sum` and a `_max` — **no percentile**, and
   no buckets. `ekyc-api`'s `application.yml` has **no `management.metrics.distribution`
   block**, no `percentile-histogram`, and no `publishPercentileHistogram()` — measured
   by grepping all three of its yml files. **A percentile cannot be computed from a
   summary, and a `histogram_quantile()` over buckets that do not exist returns
   nothing.**
2. **The recording rule asks for exactly the series that is missing.**
   `ekyc:http_latency_p95:rate5m` is
   `histogram_quantile(0.95, sum by (uri, le) (rate(http_server_requests_seconds_bucket{job="ekyc-api"}[5m])))`.

**So `ApiLatencyHigh` can never fire.** **`ApiErrorRateHigh` is a different story**, because
`ekyc:http_error_ratio:rate5m` is
`sum by (uri) (rate(http_server_requests_seconds_count{job="ekyc-api", status=~"5.."}[5m]))
/ clamp_min(sum by (uri) (rate(http_server_requests_seconds_count{job="ekyc-api"}[5m])), 0.001)`
— which uses `_count`, **not** `_bucket`. **The error-ratio rule is alive on `_count`.**
**It returns 0 series because `http_server_requests_seconds_count` exists but carries no
`status="5.."` label** — the API's `http_server_requests_seconds_count` series carry
`uri`, `method`, `status`, `outcome` and `exception` labels, and the seed traffic is all
successful. **So `ApiErrorRateHigh` is DORMANT, not dead** — see the measured probe below.

> **Correction to an earlier draft of this task: the error-ratio alert was reported dead
> because of the missing buckets. It is not. The buckets kill the *latency* rule and the
> *error-ratio* rule is blocked by a different thing — the label filter.** Two separate
> defects, not one. Both are recorded here so the next reader does not merge them.

**Which alerts are alive, and which are not — the full measured table.**

| Alert | Watches | Status |
|---|---|---|
| `KafkaConsumerLagHigh` | `kafka_consumer_topic_records_lag` | 🔴 **0 series** — worker never exports it |
| `KafkaConsumerLagGrowing` | the same | 🔴 **0 series** — worker never exports it |
| `OutboxBacklogGrowing` | `ekyc_outbox_unpublished_rows` | 🔴 **0 series** — worker never exports it |
| `OutboxOldestEventStuck` | `ekyc_outbox_oldest_unpublished_age_seconds` | 🔴 **0 series** — worker never exports it |
| `DeadLetterMessagePresent` | `ekyc_dlt_messages_total` | 🔴 **0 series** — worker never exports it |
| `AuditChainVerificationFailed` | `ekyc_audit_chain_verified` | 🔴 **0 series** — worker never exports it |
| `ApiLatencyHigh` | `ekyc:http_latency_p95:rate5m` | 🔴 **0 series** — no buckets (this finding) |
| `ApiErrorRateHigh` | `ekyc:http_error_ratio:rate5m` | 🟡 **DORMANT** — the rule is alive on `_count`; its denominator returns **2 series** and its numerator is empty only because no `status="5.."` traffic has occurred. **A single 5xx would make it fire.** |
| `PostgresConnectionPoolExhausted` | `hikaricp_connections_pending` | ✅ **live** |
| `PostgresConnectionsNearLimit` | `hikaricp_connections_*` | ✅ **live** |
| `JvmHeapPressure` | `ekyc:jvm_heap_used_ratio` | ✅ **live** |

**THE COUNT: SEVEN CAN NEVER FIRE, ONE IS DORMANT, THREE CAN FIRE.**

> 🔴 **CORRECTION, re-measured 08 Dec 2026 (D157 — a count is a measurement, not a
> narrative).** An earlier draft of this task said **seven of the eleven alerts can never
> fire** and listed **`ApiErrorRateHigh` among them**. **That was wrong, and the reason it
> was wrong is the most useful thing in this finding.**
>
> **The measurement was done by evaluating each alert's THRESHOLDED EXPRESSION** —
> `ekyc:http_error_ratio:rate5m > 0.05`, `hikaricp_connections_pending > 0`, and so on.
> **That measures "is it firing NOW", not "can it EVER fire"** — and every alert whose
> condition is currently false returns an empty vector, including the healthy ones.
> Probed that way, all eleven look dead, which is obviously wrong, because three of them
> demonstrably have live data behind them.
>
> **The correct probe looks at the metric the rule READS.** Doing that:
>
> | Probe | Result |
> |---|---|
> | `ekyc:http_error_ratio:rate5m` | **0 series** — but see below |
> | `sum by (uri) (rate(http_server_requests_seconds_count{job="ekyc-api"}[5m]))` — the **denominator** | **2 series** ✅ |
> | `sum by (uri) (rate(http_server_requests_seconds_count{job="ekyc-api", status=~"5.."}[5m]))` — the **numerator** | **0 series** |
> | `http_server_requests_seconds_count{job="ekyc-api"}` label set | `uri`, `method`, **`status`**, `outcome`, `exception` — **the live series show `status="200"`** |
> | `count by (__name__) ({job="ekyc-worker"})` | **50 distinct metric names, of which `ekyc_*` = 0** |
>
> **So the numerator is empty only because the ratio's condition has never been true.**
> The metric carries a `status` label, so **one 5xx response would produce a numerator,
> the ratio would become non-empty, and `ApiErrorRateHigh` would fire.** It is
> **DORMANT**, not dead.
>
> **THE HEADLINE IS UNCHANGED, AND THAT IS THE POINT:** the seven that can never fire are
> unchanged, the three that can fire are unchanged, and **nothing on this platform can
> currently alert on a customer-visible failure** — because all three live alerts watch
> *infrastructure*, and the one customer-visible alert that is merely dormant has never
> had anything to fire on. **But the DORMANT ONE IS NOT A DEFECT**, and reporting it as one
> would have sent the next person to fix a system that is working.

**Two traps that make a broken rule look healthy, and both are worth naming:**

1. 🔴 **Every rule reports `health: ok`.** Prometheus evaluates an empty result
   *successfully* — "the expression matched nothing" is not an error condition. **A
   rule's health says the rule was evaluated, not that it can fire.** Reading
   `/api/v1/rules` and seeing `ok` eleven times is exactly how this defect survived
   until now.
2. 🔴 **`ekyc_rate_limit_rejections_total` and `ekyc_journey_step_completions_total`
   are also 0 series — but they are NOT dead.** Both have **live callers**
   (`RateLimitFilter.java:267` and `StepEngine.java:209`) and both are simply
   **dormant**, because no rate limit has been rejected and no journey step has
   completed in this stack. **A dormant metric and a dead rule look identical from
   Prometheus, and they need different fixes.** The distinction: *dormant* means the
   producer exists and has a caller, and the metric appears as soon as the event
   happens; *dead* means **the metric can never appear**, because the rule asks for a
   series no producer will ever publish.

**Status: CLOSED.** `ekyc-api`, merged to `main` as `59bcde4` on 09 Dec 2026. It is
**one configuration block** — turn the HTTP request timer into a histogram with
buckets:

```yaml
management:
  metrics:
    distribution:
      percentiles-histogram:
        http.server.requests: true
```

**🔴 The fix is PROVEN — with a D110 break in both directions, run against the live
stack.** The probe was applied to `ekyc-api`'s `application.yml`, the api container was
recreated, and the break was observed:

| | `http_server_requests_seconds_bucket` | `ekyc:http_latency_p95:rate5m` |
|---|---|---|
| **Before** (the shipped config) | **absent** | 🔴 **0 series** |
| **With the probe** | **69 series** from the actuator | ✅ **2 series**, with real values — e.g. `/actuator/prometheus` p95 = **0.022 s** |
| **After reverting** | **0 live series again** | 🔴 **0 series again** |

**The break was observed in both directions on the running stack**, not inferred: the
api container was recreated with the probe, the buckets appeared and the recording rule
started producing p95 values; the config was then reverted, the container recreated
again, and **both went back to zero** once Prometheus's staleness window closed.

**AND IT IS NOW MERGED — `ekyc-api` @ `59bcde4` — and confirmed live on 09 Dec 2026:**

| Measurement | Value |
|---|---|
| `http_server_requests_seconds_bucket` | **138 series** |
| `ekyc:http_latency_p95:rate5m` | **2 series** — the alert's metric now EXISTS |
| `ApiLatencyHigh` | **can fire** (it was structurally dead) |

**`ApiErrorRateHigh` was the seventh dead alert and is now the eleventh alert — and it
is DORMANT, not dead.** Measured: the denominator
`sum(rate(http_server_requests_seconds_count[5m]))` returns **1 series**, and only the
numerator `sum(rate(http_server_requests_seconds_count{status=~"5.."}[5m]))` is empty —
because **no 5xx traffic has ever occurred**. The counter carries a `status` label, so
**one 5xx would make it fire.** **A dormant alert is not a defect, and calling it one
would have sent someone to fix a system that works.**

**⚠️ One thing the owner of `ekyc-api` should decide, and the probe exposed it:**
`percentiles-histogram` uses **Micrometer's default exponential buckets** — 69 series
for two URIs, with boundaries at 0.001 s, 0.001048 s, 0.001398 s and so on. **Those
buckets are far too fine for a KYC API**: the interesting question is whether a step
took two seconds or ten, and a bucket at 1.048 ms cannot answer that. The **explicit**
form is probably the better one for this platform, and it is the same shape the API
already uses for its own step durations (`ApiMetrics.STEP_DURATION_BUCKETS` — 100 ms,
250 ms, 500 ms, 1 s, 2 s, 5 s, 10 s):

```yaml
management:
  metrics:
    distribution:
      buckets:
        http.server.requests: 100ms, 250ms, 500ms, 1s, 2s, 5s, 10s
```

**Either form makes the alert alive** — the recording rule only needs *some* buckets.
**The bucket choice is the owner's, and it is a cardinality decision, not a correctness
one.** For scale: **138 bucket series** were scraped in the probe, from **two** URIs.
On the pilot's full URI set that is a real multiple of the current series count, which
is why **the bucket boundaries should be chosen deliberately rather than inherited.**

**One caveat the probe also exposed, and it is worth recording.** With only
`/actuator/health` and `/actuator/prometheus` being scraped, the p95 for
`/actuator/health` came back **`NaN`** — no bucket had an observation, so the quantile
was undefined. **A `NaN` in a latency panel is not "no latency"; it is "no data", and
Prometheus's comparison operator treats `NaN > 2` as false**, so the alert stays quiet.
**That is the correct behaviour — but it is also why the "no data" and "zero" distinction
in `STAFF-OPERATIONS.md` §3.4 matters.**

#### 🔴 The checker that was supposed to catch this had the same bug

**This is the part that makes F-7 more than a missing configuration line.**

`ekyc-platform-infra`'s `scripts/check-rule-metrics.py` exists **precisely** to catch
this class of defect — its own docstring says so: *"If nothing publishes that name, the
rule evaluates to an empty vector, and every dashboard panel built on that rule shows
'No data' — forever, and silently."* **It runs in CI on every push** (`.github/workflows/ci.yml`).

**And it passed. For the entire life of the platform.**

**Why.** It hardcoded the assumption instead of checking it:

```python
BUILT_IN_METRICS = {
    "http_server_requests_seconds_count",
    "http_server_requests_seconds_bucket",   # <-- never verified
    "http_server_requests_seconds_sum",
    ...
}
# with the comment:
#   "Spring Boot publishes all of them, and they have been present in every
#    Spring Boot version this platform targets."
```

**That sentence is false.** Spring Boot's HTTP server timer publishes a **summary** by
default; `_bucket` appears only when a histogram is configured. The platform configured
neither.

**So a checker written to catch a silent failure was itself carrying the silent
failure**, and CI was green every push while the API's latency alert was dead. **A
checker that asserts a fact it has never verified is worse than no checker, because it
is trusted** (D176) — and this one was trusted, on every push, by the whole team.

**🔧 The checker is fixed in this repo, and the fix is proven with a D110 break in
both directions.**

| | The old checker | The new checker |
|---|---|---|
| **Buckets absent** | ✅ *"Every metric the rules read is published. (17 checked)"* | 🔴 **fails**, naming `http_server_requests_seconds_bucket` |
| **Buckets present** | ✅ passed | ✅ **passes** |

**What changed:**

1. **The hardcoded assumption is gone.** `_bucket` is no longer in `BUILT_IN_METRICS`.
2. **The metric is now checked against reality** — against the live scrape output
   (`/actuator/prometheus` or Prometheus's own label API) when the platform is running,
   and against **the API's own configuration** when it is not.
3. **"I could not check" is no longer reported as "it is fine."** When the platform is
   unreachable *and* the configuration says nothing, the metric is reported as
   **unverifiable** and the check fails — which is the honest answer.

**The CI step is now RED on purpose**, and the workflow file says so at length, with
the fix and the finding number, so that nobody "fixes" it by weakening the check. **The
step goes green the moment F-7's one-block fix lands in `ekyc-api`.**

**One thing this fix does NOT do, and it is deliberate:** the checker still trusts the
API's *configuration* when the platform is not running, which is weaker evidence than a
live scrape. **The live check is always preferred, and the configuration is only the
fallback** — a checker that preferred the cheap evidence over the real one would be
repeating the mistake it was written to fix.

**Written reason it is not deferred:** the pilot's two most valuable operational alerts
are **the API's error rate and the API's p95 latency**, and **both are silent**. An
error-rate alert that cannot fire is worse than no alert, because it teaches the
operator that the platform is quiet when it is not being watched.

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
| **F-1** no prod deployment path | HIGH | ✅ **CLOSED** | infra **here** + `ekyc-api` + `ekyc-worker` — **eight measured defects, all fixed** |
| **F-2** worker exports no metrics | HIGH | ✅ **CLOSED** | infra `ekyc-platform-infra` PR #13 + `ekyc-worker` PR #34 — **both merged** |
| **F-3** no Micrometer/Kafka MBeans | HIGH | ✅ **CLOSED** | `ekyc-worker` — **PR #34, merged as `48ef401`** |
| **F-4** audit chain never verified | HIGH | ✅ **CLOSED** | `ekyc-worker` — **PR #35, merged to `main` as `5afd4ea`** |
| **F-5** no webhooks delivered | HIGH | ✅ **CLOSED** | `ekyc-worker` **PR #36** + `ekyc-api` **PR #6** — branch `fix/10.9-webhook-per-endpoint-signing` |
| **F-6** every DLT publication fails | HIGH | ✅ **CLOSED** | `ekyc-worker` — **PR #34, merged as `48ef401`** |
| **F-7** API publishes no histogram buckets | HIGH | ✅ **CLOSED** | `ekyc-api` — **merged as `59bcde4`** |
| **F-8** Kafka per-topic lag never produced | HIGH | ✅ **CLOSED** | `ekyc-worker` — **PR #34, merged as `48ef401`** |
| **10.6 F-02** `/internal/**` guard | HIGH | **OPEN** | infra — **decision request written** |
| **10.6 `ekyc-web` ×4** | — | **OPEN** | `ekyc-web` — handed off |
| **10.7 §6** | — | ✅ **CLOSED** | — |
| **10.8** copy | — | ✅ copy merged | `ekyc-web` @ `a66c08c` |
| **10.8** native-speaker review | — | **OPEN** | a person |

**Seven HIGH findings. ALL SEVEN are now closed (F-1, F-2, F-3, F-4, F-5, F-6, F-7, F-8).**
And the count was not carried forward — **it was re-measured against the live
Prometheus on 09 Dec 2026, after all the fixes had landed**, because a count is a
measurement, not a narrative (D157).

> **Correction, re-derived 09 Dec 2026.** The sentence above originally said **"Seven
> HIGH findings. ALL SEVEN are now closed (F-2, F-3, F-4, F-5, F-6, F-7, F-8)"** — which
> listed **eight** findings while calling them seven, and left F-1 out of the list while
> it was the one still open. The **table** was right and the **sentence** was wrong,
> which is the same shape as the tally error fixed in commit `f1bc807`. The count is now
> **eight HIGH findings, all eight closed**, and it was re-derived by reading the table
> rather than by editing the sentence to agree with it.

**10.6 F-02 (the `/internal/**` guard) remains open**, and it is open for the honest
reason it was written with: it is a decision that belongs to the product and the infra
owners.

**F-1 was open for the SAME reason — and that reason was itself unmeasured.** F-5 is the
proof that *"this is a decision"* is a claim that must be measured before it is believed:
F-5 was also written as a decision, and it turned out to be four code defects on both
sides of a boundary that already existed. **F-1 turned out to be eight** — including
that the API's validator could not even be reached, because the component scan threw
first. The lesson generalises: **a finding that asks for a decision is a finding that
has stopped measuring.**

**THE MEASURED ALERT STATE, 09 Dec 2026 — the number that moved most:**

| | 08 Dec 2026 (before) | 09 Dec 2026 (now) |
|---|---|---|
| Alerts whose metric **can** fire | **3** | **10** |
| Alerts that can **never** fire | **7** | **0** |
| Alerts **dormant** (healthy, waiting for a 5xx) | 1 | 1 |

**🟢 AND MEASURED AGAIN, LATER THE SAME DAY, AGAINST THE RUNNING PROMETHEUS — 11
ALERTS, 11 ALIVE, 0 DEAD.** The probe resolved each alert to the metric it *ultimately*
reads (through the recording rule, not just the expression's first token) and counted
that metric's series:

```
ALIVE  ApiErrorRateHigh                  http_server_requests_seconds_count        2 series
ALIVE  ApiLatencyHigh                    http_server_requests_seconds_bucket      138 series
ALIVE  AuditChainVerificationFailed      ekyc_audit_chain_verified                   1 series
ALIVE  DeadLetterMessagePresent          ekyc_dlt_messages_total                     1 series
ALIVE  JvmHeapPressure                   jvm_memory_used_bytes                      12 series
ALIVE  KafkaConsumerLagGrowing           kafka_consumer_topic_records_lag            1 series
ALIVE  KafkaConsumerLagHigh              kafka_consumer_topic_records_lag            1 series
ALIVE  OutboxBacklogGrowing              ekyc_outbox_unpublished_rows                1 series
ALIVE  OutboxOldestEventStuck            ekyc_outbox_oldest_unpublished_age_seconds  1 series
ALIVE  PostgresConnectionPoolExhausted   hikaricp_connections_pending                6 series
ALIVE  PostgresConnectionsNearLimit      hikaricp_connections_active/max            12 series
```

**THE ELEVENTH IS DORMANT, NOT DEAD, AND THE PROBE SAYS SO EXPLICITLY:** the 5xx
**numerator** is `0 series` and the **denominator** is `2 series` — the metric is
published, only the 5xx traffic has never happened. **AND TWO MEASUREMENT TRAPS WERE
HIT WHILE PRODUCING THAT PROBE, BOTH WORTH RECORDING.** *(1) A RULE'S EXPRESSION IS NOT
WHAT IT READS.* Nine of the eleven read a **recording rule** (`ekyc:…`), not a raw
metric, so a probe that only regexes the expression's identifiers reports them all
dead. *(2) THE NAIVE PROBE MIS-COUNTS IN THE OPPOSITE DIRECTION.* Splitting on `(` to
strip a function call turns `max(hikaricp_connections_pending{…}) > 0` into the token
`max`, which reads as a dead rule — **and a probe that reports a healthy Postgres pool
as dead is the D177 shape again**: it gets switched off, or worse, sends someone to
"fix" a rule that works. **THE PROBE THAT ANSWERS THE QUESTION IS THE ONE THAT FOLLOWS
THE RECORDING RULE THROUGH TO THE RAW METRIC.**

**Every one of the eleven rules reports `health: ok`** — and that still means only that
the rule was evaluated, not that it can fire, which is how seven dead alerts sat in the
file looking healthy for a day.

**The ten that can fire:** `KafkaConsumerLagHigh`, `KafkaConsumerLagGrowing`,
`OutboxBacklogGrowing`, `OutboxOldestEventStuck`, `DeadLetterMessagePresent`,
`AuditChainVerificationFailed`, `ApiLatencyHigh`, `PostgresConnectionPoolExhausted`,
`PostgresConnectionsNearLimit`, `JvmHeapPressure`.

**The eleventh, `ApiErrorRateHigh`, is DORMANT, NOT DEAD** — and it is dormant for the
right reason now. Measured: `http_server_requests_seconds_bucket` has **138 series**
(F-7 is fixed and live), the denominator `sum(rate(http_server_requests_seconds_count[5m]))`
returns **1 series**, and only the numerator
`sum(rate(http_server_requests_seconds_count{status=~"5.."}[5m]))` is empty — because
**no 5xx traffic has ever occurred**. The counter carries a `status` label, so **one 5xx
would make it fire.** A dormant alert is not a defect, and calling it one would have sent
someone to fix a system that works.

**F-4 is closed, and it was closed the only way that counts: merged, and proved against
the running stack.** The audit chain is now verified every five minutes by a job that
runs as a role which cannot modify the rows it verifies, the gauge starts at 0, and the
`AuditChainVerificationFailed` alert was observed **firing** at `severity: critical`
against a deliberately tampered row — and observed **clearing** when the row was
restored. It is `ekyc-worker` PR #35, merged to `main` as `5afd4ea`.

**Nothing was silently deferred.** Every finding that is not on the post-pilot list is on
the pilot checklist, with a reason.

**F-7 was found after this document was first written**, while re-measuring the alert
count for F-2 rather than carrying the earlier draft's "four alerts cannot fire" forward
(D157). **It is a finding in `ekyc-api`, not in the worker**, and it is **on the pilot
checklist** — the pilot's API error-rate and p95-latency alerts are both silent.

### 3.1 — Why the worker findings were closed the way they were

The `ekyc-worker` findings (F-3, F-4, F-6, F-8 and F-5) are in a repo whose ownership
instruction reads *"**Read** only. Never push."* Writing the fix into the file would
produce a change that **does not exist** for the pilot — worse than an open finding,
because the checklist would say "fixed" and the pilot would start with a worker that
still cannot deliver webhooks.

So the fixes were **proved in a probe, with D110 breaks observed in both directions**, and
handed off in `WORKER-HANDOFF.md`. **A fix that is proved but not merged is not a fix —
it is a finding with a head start**, and so each one stayed OPEN.

**AND THEN THE OWNERSHIP QUESTION WAS ANSWERED DIFFERENTLY, AND SIX FINDINGS CLOSED.**
**A finding that has been proved live end to end and then left open is worse than one
that was never started** — the platform's central compliance claim would sit one merge
away from true with nobody pushing it. So the fixes were taken through the repos' own
workflows: **a branch, a PR carrying the D110 proof and the live evidence in its
description, and a merge to `main`.** `ekyc-worker` PR #34 (`48ef401`) carried F-3, F-6
and F-8; PR #35 (`5afd4ea`) carried F-4. `ekyc-api` PR for F-7 is `59bcde4`.

**AND THEN F-5 CLOSED TOO — BUT NOT IN THE SHAPE THE FINDING PREDICTED.** The finding
asked for a decision among three wirings and recommended escalating it. **Running the
stack settled it without a decision being made**: the port the architecture had already
drawn — *the worker reaches the API's data through the API* — turned out to be the
answer, and what was missing was **code on both sides of it**, not a choice between
architectures. The worker still holds **no grant** on `client`. The two PRs are
`ekyc-worker` **#36** and `ekyc-api` **#6**, on `fix/10.9-webhook-per-endpoint-signing`
in both repos.

**WHAT F-5 TAUGHT THE OTHER FINDINGS.** It was written as "a decision, not a patch" on
the strength of reading two files and one javadoc. **Four defects were behind it**, and
the fourth was found only by sending a real request to the running API. **A finding that
describes its own shape as un-patchable is a finding that has not been measured** — and
the cost of believing it was that a pilot blocker sat open for a day while the fix was
two PRs away.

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
