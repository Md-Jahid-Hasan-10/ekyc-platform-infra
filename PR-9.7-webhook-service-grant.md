# [9.7] The webhook service's roles — delivering a verdict, and discovering whose verdict is due

The infra half of worker task 9.7. The worker PR is
[`ekyc-worker` `feat/9.7-webhook-module`](https://github.com/Md-Jahid-Hasan-10/ekyc-worker/pull/new/feat/9.7-webhook-module).
The API half is
[`ekyc-api` `feat/9.7-webhook-dead-letter-grant`](https://github.com/Md-Jahid-Hasan-10/ekyc-api/pull/new/feat/9.7-webhook-dead-letter-grant).

## What this adds

**TWO** roles, and they are different kinds of thing.

| Role | May do |
|---|---|
| `ekyc_webhook_service` | write a delivery, record its attempts, and **UPDATE** a delivery's progress — nothing more |
| `ekyc_webhook_discovery` | **nothing at all.** It exists to OWN a function. It is `NOLOGIN` |

```sql
CREATE ROLE ekyc_webhook_service LOGIN PASSWORD 'ekyc_local_dev'
  NOSUPERUSER NOCREATEDB NOCREATEROLE NOBYPASSRLS;

CREATE ROLE ekyc_webhook_discovery NOLOGIN BYPASSRLS;
```

## Why the service role needs UPDATE, when every other service role does not

This is the one service role in the worker that may UPDATE its own tables, and the reason
is the **retry schedule**.

A delivery's status, attempt count and next attempt time all **change** as the delivery
progresses: `PENDING` with three attempts so far, then `FAILED`. Those are UPDATEs. There
is no way to run a schedule that only ever appends — the attempt count would have to be
derived by counting rows, and the next attempt time would have nowhere to live.

The failure it prevents is specific. A delivery that could never be marked `DELIVERED`
would retry five times at a bank that had **already accepted the first** — and a bank that
receives the same verdict five times acts on it five times. A bank that acts on both sends
its customer two rejection notices for one decision.

**NO DELETE, ON EITHER TABLE.** A delivery is the platform's record of what it told the
bank, and an attempt is a record of what happened at a moment in time. A record that can be
quietly altered or removed is not a record, and the bank's evidence of what it was told
must not be erasable by the platform.

## Why it needs rights on `shared` — for the DEAD LETTER, and the reason is ATOMICITY

MASTER.md task 9.7: *"RETRY SCHEDULE: 1m, 5m, 30m, 2h, 12h — five attempts, then the
delivery is marked FAILED and the payload goes to the DLT"*.

The payload must **survive** the failure, and it must survive it **TOGETHER** with the
FAILED mark. A delivery marked FAILED whose payload was never parked is a payload that is
gone — the bank never received the verdict, the platform cannot replay it, and the FAILED
row is all that is left to say so.

So the dead letter is written to `shared.outbox` in the **same transaction** as the FAILED
update. One transaction, one connection, one commit — and a transaction's connection is
bound by DataSource **INSTANCE**, so the webhook service's pool must span **both** schemas.
This is the same deliberate exception as `ekyc_audit_consumer` and
`ekyc_notification_service`: a role spanning two schemas whose writes must commit
together.

The powers are the minimum the pairing requires — `INSERT` on the outbox and nothing else
on `shared`. **No UPDATE, no DELETE**: the worker does not own `shared`, and a role that
could update an outbox row could mark an event published without it ever having been
published.

## Why the discovery role is NOLOGIN — and that is the load-bearing part

Every webhook table has default-deny RLS with **FORCE**, and the policy is

```sql
client_id = NULLIF(current_setting('app.client_id', true), '')::uuid
```

So the retry job's *"which deliveries are due?"* query, run with no tenant context, returns
**ZERO ROWS — not an error, zero rows**. The job would report *"nothing is due"*, every
time, forever, and the deliveries would sit `PENDING` until a human noticed. **A silent
failure that looks exactly like a quiet system.**

The fix is the pattern the platform already uses for the audit retention job (task 5.10):
a dedicated role that is `NOLOGIN` and `BYPASSRLS`, owning a `SECURITY DEFINER` function
that returns **ONLY the distinct tenant ids**.

`NOLOGIN` means the role **cannot be connected to**. It holds `BYPASSRLS`, but that
privilege is usable only through the function it owns — **a capability, not an account**.
The job's own role still cannot read a single row; the function gives it a tenant **list**,
and the job then reads each tenant's due deliveries under that tenant's own context,
through the ordinary policy.

**BOTH ROLE PROPERTIES ARE ASSERTED, BECAUSE BOTH FAILURES ARE SILENT.** A role that lost
`NOLOGIN` is an account with `BYPASSRLS` — it can read every tenant's webhook payloads. A
role that lost `BYPASSRLS` makes the function return nothing, and every delivery sits
`PENDING` for ever. The migration's verification block checks both, and so does the
integration test — because the migration can only check the role it *creates*, and in a
deployment where the role already exists, it does not create it.

## Why NOT `BYPASSRLS` on the job's own role

The webhook service role delivers verdicts to banks. A role that could read every tenant's
webhook payloads would be a cross-tenant leak in the delivery path — and the payloads are
bank-verdict records, which are exactly the kind of thing two banks must never see of each
other.

## Why NOT a `SECURITY DEFINER` function owned by the schema owner

`FORCE ROW LEVEL SECURITY` applies to the **OWNER** too, so the function would be blocked
exactly like the caller. The function needs an owner that bypasses the policy and cannot
log in.

## Where the table-level grants live

Not here. A `GRANT` on a table that does not exist yet **fails**, and this script runs
**before** Flyway creates the tables:

| Grant | Lives in |
|---|---|
| `SELECT, INSERT, UPDATE` on `webhook.webhook_deliveries` and `webhook.delivery_attempts` | the worker's `webhook/V1__create_webhook_deliveries.sql` — the migration that OWNS the tables |
| `INSERT, SELECT` on `shared.outbox` | the API's `shared/V1__create_outbox.sql` — `shared`'s DDL is the API's (decision D8) |

Both carry a **verification block** that re-reads the database and fails the migration if
the grant is not what it should be.

## What this role may NOT touch — and why each exclusion is load-bearing

| Schema | Granted? | Why not |
|---|---|---|
| `client` | **no** | The bank's webhook endpoint configuration lives here, and it is read through a **port**, never through a table — the same seam the notification module uses for the customer's contact details. A grant would make it possible to read another deployable's schema, and to eventually WRITE a second copy of the endpoint list. |
| `notification` | **no** | **D25.** The bank and customer paths are INDEPENDENT. A role that could write to the notification tables could **suppress a customer's notice**. |
| `session`, `auth`, `workflow` | **no** | Not the worker's business. |

## The privilege table

| Privilege | Granted |
|---|---|
| `USAGE` on `webhook` | yes |
| `USAGE` on `shared` | yes |
| `SELECT, INSERT, UPDATE` on the two webhook tables | yes |
| `INSERT, SELECT` on `shared.outbox` | yes |
| `DELETE` on anything | **no** |
| `UPDATE` on `shared.outbox` | **no** |
| `USAGE` on `client`, `notification`, `session`, `auth` | **no** |

---

## The PR this PR unblocks

**@Md-Jahid-Hasan-10 — `feat/9.15-scenario-13-webhook`.** That PR is the acceptance test
for worker task 9.7, and **all five of its tests pass against the worker branch**:

```
WebhookScenarioIT.aTamperedBodyIsRejected                    PASS
WebhookScenarioIT.aReplayedDeliveryIsRejected                PASS
WebhookScenarioIT.everyAttemptIsRecorded                     PASS
WebhookScenarioIT.aFailedAttemptRecordsTheResponse           PASS
WebhookScenarioIT.theRetryScheduleIsExact                    PASS
```

The role in this PR is what the worker's service role connects as, and the `NOLOGIN`
`BYPASSRLS` discovery role is what makes the retry job's tenant discovery possible at all.
