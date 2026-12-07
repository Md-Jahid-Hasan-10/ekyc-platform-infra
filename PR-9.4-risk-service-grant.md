# [9.4] The risk service's role — evaluating a case and reading the OCR flag

The infra half of worker task 9.4. The worker PR is
[`ekyc-worker` `feat/9.4-risk-module`](https://github.com/Md-Jahid-Hasan-10/ekyc-worker/pull/new/feat/9.4-risk-module).

## What this adds

`ekyc_risk_service` — a **third** power, distinct from the `ekyc_risk_app` role that
already reads the factor catalogue:

| Role | May do |
|---|---|
| `ekyc_risk_app` | read the factor catalogue, the weights and the thresholds |
| `ekyc_risk_service` | additionally **evaluate** a case and **record a Maker's override** |

Evaluating a case and **overriding a human decision about it** are different powers. A
role that could do both on its own initiative could compute a score and then change it
without anybody having decided anything — and the override record exists precisely so
that a human decision is attributable, so a machine-written override stamped `MAKER`
would be a lie.

## Three schemas, and why

**`risk` and `audit`** — the evaluation path writes to `risk.risk_results` AND to
`audit.audit_events`, and those two writes must commit **TOGETHER**. A stored risk result
with no audit event is a decision nobody can see was made, and an audit event for a
result that does not exist is an event about nothing. Two DataSources would mean two
connections and two commits, because Spring binds a transaction's connection by
DataSource **instance**.

**`ocr`, READ-ONLY, one table only** — scenario #15 says a correction to a CRITICAL
field is a risk signal, and the fact of the correction lives in the OCR module's flag
table (`ocr.ocr_risk_flags`), because **only the OCR module knows which fields are
CRITICAL**. Re-deriving criticality inside the risk module would duplicate that rule, and
the two copies could disagree.

So the risk service gets `USAGE ON SCHEMA ocr` and, on ONE table, `SELECT`:

- it may **not** INSERT — only the OCR module raises the flag, because only the OCR
  module knows the criticality. A risk module that could raise its own flags could
  invent a HIGH RISK case out of nothing;
- it may **not** UPDATE or DELETE — the flag is append-only. The flag is the evidence
  that a critical field was corrected, and evidence that can be edited after the fact is
  not evidence. A risk module that could delete the signal it is supposed to be scoring
  could make any HIGH RISK case vanish;
- it may **not** read `ocr.ocr_results` — the risk module reads the FLAG, not the
  corrections.

## The table-level grants are NOT here

A GRANT on a table that does not exist yet FAILS, and this script runs **before** Flyway
creates the tables. So the table-level grants live in the worker's own migrations, in the
schema that **owns** the table:

| Grant | Lives in |
|---|---|
| `SELECT, INSERT` on `risk.risk_*` | `ekyc-worker` → `risk/V1__create_risk_tables.sql` |
| `SELECT, INSERT` on `audit.audit_events` | `ekyc-worker` → `audit/V5__grant_risk_service_audit.sql` |
| `SELECT` on `ocr.ocr_risk_flags` | `ekyc-worker` → `ocr/V3__grant_risk_service_ocr_flags.sql` |

The worker's own migrations carry the verification blocks that refuse the deployment if
the grant is ever widened — including the check that the risk service may **not** INSERT
a flag of its own.

## Note

This branch is cut from `feat/8.12-ocr-service-role-grant`, not from `main` — the
stacked-PR convention this repository already uses.

**The two PRs must land together**, or the risk service has no role to connect as.

🤖 Generated with [puku-cli](https://puku.sh)
