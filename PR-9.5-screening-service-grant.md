# [9.5] The screening service's role — screening a customer, and recording what was found

The infra half of worker task 9.5. The worker PR is
[`ekyc-worker` `feat/9.5-screening-module`](https://github.com/Md-Jahid-Hasan-10/ekyc-worker/pull/new/feat/9.5-screening-module).

## What this adds

`ekyc_screening_service` — a role distinct from the `ekyc_screening_app` role that
already owns the screening schema:

| Role | May do |
|---|---|
| `ekyc_screening_app` | own the schema, administer its tables, read and write the screening rows |
| `ekyc_screening_service` | INSERT a screening request, INSERT a screening match, and READ them |

## Why a separate role exists

**Screening a customer and administering the screening tables are different powers.** A
role that could do both on its own initiative could record a screening **and rewrite the
record of it** — and a screening result is a regulatory statement about a **named
person**. A result that can be quietly altered is not a result.

The same reasoning produced the risk module's two roles, and the same narrowness
applies here: the service role holds **no UPDATE, no DELETE and no DDL**.

## Why it needs rights on TWO schemas

The screening path writes to `screening.screening_requests` **and** to
`audit.audit_events`, and those two writes must commit **TOGETHER**:

- A stored screening with no audit event is a decision nobody can see was made.
- For a **skipped** screening — the row that records that a customer's name was never
  sent to a screening provider — an un-audited skip is a skip **nobody can demonstrate
  happened**.

One Postgres connection can span both schemas: a transaction is per-connection, and
schemas are separated by grants rather than by connections. But one Spring transaction
**cannot** span two DataSources — each transaction manager commits its own connection
independently. So the two writes must share **one pool**, and that pool authenticates as
**one role** holding rights on both schemas.

## Where the table-level grants live

Not here. A `GRANT` on a table that does not exist yet **fails**, and this script runs
**before** Flyway creates the tables:

| Grant | Lives in |
|---|---|
| `SELECT, INSERT` on `screening.screening_requests` and `screening.screening_matches` | the worker's `screening/V1__create_screening_tables.sql` — the migration that OWNS the tables |
| `SELECT, INSERT` on `audit.audit_events` | the worker's `audit/V6__grant_screening_service_audit.sql` — the audit schema's OWN migration |

A grant on a table lives in the migration of the schema that **owns the table**. That is
the rule this file follows, and it is why the two roles above are split across two
migrations rather than being duplicated here.

## What the role may NOT do

- **No UPDATE and no DELETE** on either schema's tables. The screening rows stay
  append-only, and the audit trail stays append-only.
- **No rights on any other schema.** In particular, no rights on the API's `session`
  schema — the screening module asks whether an earlier step failed through a port
  rather than reading the session's step statuses itself.
- **No `BYPASSRLS`.** The screening tables carry Row Level Security with `FORCE`, so the
  service role sees only its own tenant's rows, and the tenant context must be set on
  the transaction's connection before any statement runs.
