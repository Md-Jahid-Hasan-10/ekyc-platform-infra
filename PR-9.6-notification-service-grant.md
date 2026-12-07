# [9.6] The notification service's role — telling a customer, and recording that we did

The infra half of worker task 9.6. The worker PR is
[`ekyc-worker` `feat/9.6-notification-module`](https://github.com/Md-Jahid-Hasan-10/ekyc-worker/pull/new/feat/9.6-notification-module).

## What this adds

`ekyc_notification_service` — a role distinct from the `ekyc_notification_app` role that
already owns the notification schema:

| Role | May do |
|---|---|
| `ekyc_notification_app` | own the schema, administer its tables, read and write the notification rows |
| `ekyc_notification_service` | INSERT a notification log row, and READ the rows back — **nothing more** |

```sql
CREATE ROLE ekyc_notification_service LOGIN PASSWORD 'ekyc_local_dev'
  NOSUPERUSER NOCREATEDB NOCREATEROLE NOBYPASSRLS;

GRANT USAGE ON SCHEMA notification TO ekyc_notification_service;
GRANT USAGE ON SCHEMA audit         TO ekyc_notification_service;
```

## Why a separate role exists

**Notifying a customer and administering the notification tables are different powers.**

A notification log row is **the platform's record that it told a customer something**. A role
that could rewrite that row could make the bank's evidence of its own communication say
something else — and the bank's evidence is what the bank will produce to its regulator when
a customer says they were never told.

So the rows are **append-only**: `SELECT` and `INSERT`, never `UPDATE`, never `DELETE`, no
DDL. The same narrowness the risk and screening service roles have.

## Why it needs rights on TWO schemas

The notification path writes to `notification.notification_log` **and** to
`audit.audit_events`, and those two writes must commit **TOGETHER**:

- A notification with no audit event is a **message nobody can see was sent**.
- For a **skipped** row — the record that a customer's KYC decision was deliberately NOT
  delivered — an un-audited skip is a skip **nobody can demonstrate happened**.

One Postgres connection can span both schemas: a transaction is per-connection, and schemas
are separated by grants rather than by connections. But one Spring transaction **cannot**
span two DataSources — each transaction manager commits its own connection independently. So
the two writes must share **one pool**, and that pool authenticates as **one role** holding
rights on both schemas.

## Where the table-level grants live

Not here. A `GRANT` on a table that does not exist yet **fails**, and this script runs
**before** Flyway creates the tables:

| Grant | Lives in |
|---|---|
| `SELECT, INSERT` on `notification.notification_log` | the worker's `notification/V1__create_notification_log.sql` — the migration that OWNS the table |
| `SELECT, INSERT` on `audit.audit_events` | the worker's `audit/V7__grant_notification_service_audit.sql` — the audit schema's OWN migration |

Both migrations carry a **verification block** that re-reads the database and fails the
migration if the grant is not what it should be.

## What this role may NOT touch — and why each exclusion is load-bearing

| Schema | Granted? | Why not |
|---|---|---|
| `session` | **no** | The customer's contact details are read through a **port**, never through a table. The worker has no business reading another deployable's schema. |
| `client` | **no** | The bank's `notify_customer_on_decision` toggle and the channel selectors live here, and they are read through a **port** too. A grant would make it possible to read the toggle — and, worse, to eventually WRITE a second copy of it. |
| `webhook` | **no** | **D25.** The notification and webhook paths are INDEPENDENT: turning off customer notification must not silence the bank. A role that could write to the webhook tables could **suppress a bank's notification** — and a bank that never learns it must send its own message to its own customer never sends it. |

The worker asserts the last two **mechanically**, in `NotificationServiceIT`:

```java
assertThat(hasSchemaPrivilege("ekyc_notification_service", "session")).isFalse();
assertThat(hasSchemaPrivilege("ekyc_notification_service", "client")).isFalse();
assertThat(hasSchemaPrivilege("ekyc_notification_service", "webhook")).isFalse();
```

A role that could write to the webhook tables could suppress a delivery. A suppressed
delivery is a bank that never learns it must send its own message to its customer.

## Why `NOBYPASSRLS` and not a bypass

Every other platform role is `NOSUPERUSER NOBYPASSRLS`, and so is this one. The notification
log carries **RLS** enabled and forced, with the canonical `tenant_isolation` policy — so a
read with no tenant context returns **zero rows rather than an error**, which is the policy
working as designed and not a failure to log.

## The role is narrow on purpose

| Privilege | Granted |
|---|---|
| `USAGE` on `notification` | yes |
| `USAGE` on `audit` | yes |
| `SELECT, INSERT` on `notification.notification_log` | yes |
| `SELECT, INSERT` on `audit.audit_events` | yes |
| `UPDATE`, `DELETE` on either | **no** — the rows are append-only |
| `USAGE` on `session`, `client`, `webhook` | **no** |

---

## The PR this PR unblocks

**@Md-Jahid-Hasan-10 — `feat/9.15-scenario-12-notification`.** That PR is the acceptance
test for worker task 9.6. **I ran it against the worker branch and all six of its tests
pass.** The role in this PR is what the worker's service role connects as, and the
`USAGE`-only-on-two-schemas shape is what the worker's D25 boundary test asserts against.
