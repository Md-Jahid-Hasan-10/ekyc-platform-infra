# eKYC Platform

Multi-tenant e-KYC for Bangladeshi banks.

A bank signs up, gets a tenant, configures which KYC steps its customers must pass, and then
its customers complete KYC on their own phones — the bank never touches a paper form. The bank
receives the verdict automatically over a signed webhook and keeps a tamper-evident audit trail.
Onboarding the next bank is configuration, not a new deployment.

The customer journey runs in Bangla on the customer's own phone: phone OTP → document capture →
liveness → face match → questionnaire → branch selection. It is resumable if interrupted, by link
and by OTP, and two people sharing one handset each resume their own session.
## The numbers that are easy to confuse

| The thing | Count | What it actually is |
|---|---|---|
| GitHub repositories | **5** | `ekyc-api`, `ekyc-common-contracts`, `ekyc-worker`, `ekyc-web`, `ekyc-platform-infra` |
| Deployables | **3** | `ekyc-api` (jar), `ekyc-worker` (jar), `ekyc-web` (static bundle) |
| Business capabilities | **15** | API Gateway, Client Mgmt, Auth, Session, Workflow, Document, OCR, Face, NFC, Screening, Risk, Notification, Branch, Audit, Webhook |
| Database schemas | **14** | `auth, client, session, workflow`, `document, ocr, face, screening, risk, notification, webhook, audit, branch`, `shared` |

There is **no monorepo** — five independent repositories, each with its own remote and release
cycle. There are 15 capabilities but only **2 Java processes**: the capabilities are module
boundaries inside the two deployables, and each boundary is enforced three ways — one database
schema per capability, one RLS policy per schema, one Kafka topic per capability.

## The five repos

| Repo | Owner | Contains | The other person's access |
|---|---|---|---|
| [`ekyc-api`](../ekyc-api) | Jahid | Gateway, Auth, Client Mgmt, Session, Workflow | Yamin reads the OpenAPI spec. Never pushes. |
| [`ekyc-common-contracts`](../ekyc-common-contracts) | Jahid | Event envelope, API envelopes, all shared enums | Yamin consumes the published jar. Opens a PR to change a type. |
| [`ekyc-worker`](../ekyc-worker) | Yamin | Document, OCR, Face, Screening, Risk, Notification, Webhook, Audit, Branch | Jahid reads only. Never pushes. |
| [`ekyc-web`](../ekyc-web) | Yamin | The browser app (hosted flow + staff app) | Jahid reads only. Never pushes. |
| [`ekyc-platform-infra`](.) | **Both** | Compose, Kafka topics, Prometheus/Loki/Grafana | Both, but split the files |

### How they relate

```
                    ┌──────────────────────────────┐
                    │   ekyc-common-contracts      │
                    │   (library, published 0.1.0) │
                    └───────────────┬──────────────┘
                                    │ consumed by both
                    ┌───────────────┴──────────────┐
                    ▼                              ▼
            ┌───────────────┐              ┌───────────────┐
            │   ekyc-api    │   HTTP API   │  ekyc-worker  │
            │   (port 8080) │─────────────▶│  (no HTTP)    │
            └───────┬───────┘              └───────┬───────┘
                    │        both read/write        │
                    ▼                              ▼
            ┌───────────────────────────────────────────┐
            │  Postgres — 14 schemas, RLS per schema   │
            │  Kafka   — 18 topics + 18 .dlt            │
            └───────────────────────────────────────────┘
```

- **`ekyc-common-contracts` is published and consumed by both deployables.** It is the only place
  the `EventEnvelope`, the `ApiResponse` wrapper and the shared enums live. Neither side ever
  hand-writes a second copy. It is installed locally with `mvn install` — there is no artifact
  registry (decision D4).
- **The two deployables share exactly two things**: the `shared` database schema (the outbox) and
  the HTTP API. They do not share code.
- **`ekyc-web` talks only to `ekyc-api` over HTTP.** It never talks to the worker.

The database boundary is enforced by Postgres, not by application code: each capability owns a
schema, the other side's role gets no grant on it at all, and RLS policies keyed on
`current_setting('app.client_id')` mean a forgotten `WHERE` clause cannot leak across tenants.

## Running it locally

Prerequisites: Docker with the Compose plugin, and JDK 21 for the two Java deployables.

### 1. Bring the infrastructure up

```bash
cd ekyc-platform-infra
cp .env.example .env
docker compose up -d
```

That is the only command. It starts seven services:

| Service | URL | Notes |
|---|---|---|
| API | http://localhost:8080 | Only with `--profile dev` |
| Web | http://localhost:5173 | Only with `--profile dev` |
| Postgres | `localhost:5432` | `ek_admin` / `ek_admin`, database `ekyc` |
| Kafka | `localhost:9092` | |
| Redis | `localhost:6379` | |
| Mailpit UI | http://localhost:8025 | Captured outbound mail |
| Mailpit SMTP | `localhost:1025` | |
| Prometheus | http://localhost:9090 | |
| Loki | http://localhost:3100 | |
| Grafana | http://localhost:3000 | `admin` / `admin` |

Confirm everything came up with `docker compose ps`. A `kafka-init` container runs once, creates
all 36 Kafka topics and exits 0 — it is expected to show `Exited (0)`, which is success.

### 2. Run the deployables

Install the contracts jar first, then bring up the source-running services:

```bash
cd ekyc-common-contracts && ./mvnw clean install
cd ../ekyc-platform-infra && docker compose --profile dev up -d
```

There is no artifact registry (decision D4), so the jar has to be in the local `~/.m2`
repository for the API and worker to resolve it. The install is
`com.ekyc:ekyc-common-contracts:0.1.0-SNAPSHOT` until the Stage 2 release tags `0.1.0`.

### 3. Seed the demo data

**Not yet available.** The demo data seeder is a later task and does not exist in any of the five
repositories yet. Once it lands, this section will say which script runs it and list every
seeded user and password. Until then the database holds only what Flyway and `init/` create.

## Build order and gates

The 121 tasks run in 12 stages. Each stage has a gate; a stage is not done until its gate is
green.

| Stage | Name | Gate |
|---|---|---|
| 0 | Repositories and skeleton | All three Java repos package |
| 1 | Infrastructure | All containers healthy in 60s; Kafka topics created |
| 2 | `ekyc-common-contracts` | `0.1.0` resolves from a scratch project |
| 3 | **The RLS proof** | `TenantIsolationIT` green at API **and** database level |
| 4 | Gateway, auth, client | Login works; scenarios #2 and #4 green |
| 5 | Outbox, Kafka, audit | Correlated trace across three surfaces; no event loss |
| 6 | Frontend scaffold | `npm run build` green; app boots |
| 7 | CI | Every push builds, tests and images |
| 8 | **The journey** | A customer completes a KYC; resume works |
| 9 | **Review, risk, delivery** | **All 22 scenarios green** |
| 10 | Pilot hardening | Pilot bank processes a real customer |
| 11 | Post-pilot | Not scheduled — a separate product backlog |

Stages 0–4 are the serial spine: each unblocks the next, and the API side owns most of them.
Stage 5 onwards the two sides run in parallel and meet again at the Stage 9 scenario gate.

## Verifying the observability stack

```bash
./scripts/check-loki-push.sh    # push a log line and query it back
./scripts/check-grafana.sh      # both datasources provisioned and reachable
```

`check-loki-push.sh` fails loudly if the line does not come back out. It is worth running after
any change to `loki/loki-config.yml`, because the Loki write path fails *silently* when the ring
zone or the push body shape is wrong — the endpoint answers 204 and the line is simply not there.

Prometheus scrapes the API's `/actuator/prometheus`. It deliberately does **not** scrape the
worker: the worker has no servlet web stack and therefore no HTTP endpoint to scrape, and
listing it would leave a permanently-`DOWN` target that looks like a broken worker.

## Resetting

```bash
docker compose down -v
```

**This destroys all data** — the Postgres database, the Kafka topics and every log line in Loki.
The next `docker compose up -d` starts from an empty database and re-runs the schema migrations
and the topic initialiser.

**THIS IS A DEVELOPMENT RECOVERY, NOT A PRODUCTION ONE.** A real deployment's database holds
the bank's customers' sessions, and `down -v` drops them. Anything that can be repaired without
dropping the database **must** be, and the roles are the worked example — see below.

## Troubleshooting

**Kafka never becomes a broker.** The container starts and then hangs on `TimeoutException`.
The KRaft environment block in `docker-compose.yml` is not optional — `apache/kafka:3.9.0` does
not self-configure. `KAFKA_PROCESS_ROLES`, `KAFKA_CONTROLLER_QUORUM_VOTERS` and the listener
block are all required, and the controller must be on port 29093, not 9093.

**The API cannot connect to Postgres.** The schemas do not exist yet. `init/` is mounted into
Postgres's `docker-entrypoint-initdb.d`, and those scripts run **once**, on the first boot of an
empty data directory. After changing them, `docker compose down -v` and `docker compose up -d`
to re-apply them — **on a development database only.**

**`role "<name>" does not exist` when the API starts.** This is the one-shot `init/` trap, and
it is the reason the API owns a `db/migration/roles` migration location.

`init/` runs ONCE, on the first boot of an EMPTY data directory. A deployment whose database was
created **before** a role was added here never runs that part of the script again — so the role
never appears, and the API's migration that grants to it fails with:

```
ERROR:  role "ekyc_webhook_service" does not exist
```

The API's `db/migration/roles` location creates the cluster-wide roles the migrations depend
on, and it runs **before every schema's migrations**, so a stale database repairs itself on the
next start. `docker compose down -v` also works, and it is **not** what a production deployment
should do — it drops the database.

The roles that location owns are `ekyc_session_metrics`, `ekyc_session_sweeper` and
`ekyc_webhook_service`, and they must agree with this directory's scripts **exactly**:

| Role | Created by | Attributes |
|---|---|---|
| `ekyc_session_metrics` | `init/03-api-metrics-roles.sql` | NOLOGIN, BYPASSRLS |
| `ekyc_session_sweeper` | `init/03-api-metrics-roles.sql` | NOLOGIN, BYPASSRLS |
| `ekyc_webhook_service` | `init/02-worker-roles.sql` | LOGIN, NOBYPASSRLS |

**A role that can LOG IN must NOT bypass RLS, and a role that bypasses RLS must NOT be able to
LOG IN.** The platform holds exactly one of each shape.

**Flyway checksum mismatch.** A migration was edited after it had already been applied, so the
checksum of the file on disk no longer matches the one in `flyway_schema_history` and Flyway
refuses to start.

**The correction is FORWARD-ONLY: restore the original file, and put the change in a NEW
migration.** Do not run `down -v` to fix this — it drops the database, and the applied SQL is
not re-run by a repair, so the change you wanted never happens. Editing an applied migration
breaks every deployment at once, and this repository has done it once already: the grant to
`ekyc_webhook_service` was added to `shared/V1__create_outbox.sql`, which task 5.4 had already
applied, and the deployed database then refused to start with

```
Migration checksum mismatch for migration version 1
-> Applied to database : 100324723
-> Resolved locally    : -1113809006
```

It was corrected by reverting V1 to its original bytes and adding
`shared/V6__grant_webhook_outbox.sql`.

## Repository layout

```
ekyc-platform-infra/
├── docker-compose.yml             core + observability services
├── docker-compose.override.yml    local dev: run the deployables from source
├── .env.example                   every environment variable, with defaults
├── init/                          Postgres init scripts (SQL only)
├── kafka/03-kafka-topics.sh       creates the 18 topics + 18 .dlt
├── prometheus/prometheus.yml      scrape config
├── loki/loki-config.yml           single-binary Loki
├── grafana/provisioning/          datasources + dashboard provider
├── grafana/dashboards/            empty — the dashboards are task 9.13
└── scripts/                       health and end-to-end checks
```
