# Task 10.7 — the measured results

**Run date:** 08 Dec 2026 · **Stack:** `docker compose --profile dev up -d` (10 containers)
**Command:** `scripts/verify-10.7-isolation.sh`
**Exit code:** `0`

**91 checks run, 0 failed, 0 skipped.**

The full output of the run follows, verbatim. Every line is the script's own — nothing
here is written by hand.

---

## The dataset the checks ran against

Measured from the database after the seed was applied:

| Tenant | Environment | Sessions | Applications | Audit rows | Webhook deliveries | Notifications | Risk weights | Risk thresholds | Webhook endpoints |
|---|---|---|---|---|---|---|---|---|---|
| Demo Bank (sandbox) | SANDBOX | 41 + real | 41 | 41 | 2 | 1 | 3 | 3 | 1 |
| Meghna Bank PLC | **PRODUCTION** | 41 | 42 | 41 | 2 | 1 | 3 | 3 | 2 |
| Chal Pay Fintech | SANDBOX | 43 | 43 | 43 | 1 | 2 | 3 | 3 | 1 |

Plus **15 pathological rows** and the tenant-A **trap row**. The seed is idempotent —
running it twice leaves these counts unchanged.

> 🔴 **COUNTS RE-MEASURED 08 Dec 2026, AND THE SESSION AND AUDIT FIGURES HAVE MOVED.**
> The table above is what the seed produced **when it was applied**. Re-measuring the
> live database afterwards gives **501 sessions** (413 / 45 / 43) and **128 audit rows**
> (44 / 41 / 43) against the **41 + real / 41 / 43** and **41 / 41 / 43** shown above.
> **Applications (41 / 42 / 43) and the 15 pathological rows are unchanged.**
>
> **Why they moved, and why it is not a defect:** the seed is idempotent and plants a
> fixed number of rows, **but the platform keeps writing sessions and audit rows of its
> own while the stack runs.** Tenant A's session count is literally **"41 + real"** —
> those extra rows are sessions the *platform* created, and their existence is the whole
> point of 10.7. **A live database's row counts are a moving target, and a count quoted
> without saying when it was measured goes stale while still reading as precise** (D157).
>
> **The audit figure must be read as the tenant role sees it, through
> `workflow.case_audit_view`.** The same count run as `ek_admin` reports **3 rows**,
> because the superuser bypasses the forced RLS and — for two of the three tenants — sees
> none of their rows at all. **128 is what the platform's own projection returns.**

> The "**+ real**" in tenant A's session count is the point of the exercise: those are
> sessions the **platform itself** created, not rows the fixture planted. The checks run
> against a database that holds both.

---

## The full run

```

=== Preflight ===
connected to localhost:5432/ekyc as ek_admin
the 10.7 fixture is loaded — 341 sessions across three tenants
all seven tenant-scoped roles can log in

=== CHECK 1 — tenant isolation on the raw tables (task 3.6) ===
- **PASS** — session.kyc_sessions as 8f2a1b3c-4d5e-4f60-8a7b-9c0d1e2f3a4b — no foreign tenant rows visible
- **PASS** — workflow.kyc_applications as 8f2a1b3c-4d5e-4f60-8a7b-9c0d1e2f3a4b — no foreign tenant rows visible
- **PASS** — client.clients as 8f2a1b3c-4d5e-4f60-8a7b-9c0d1e2f3a4b — no foreign tenant rows visible
- **PASS** — client.webhook_endpoints as 8f2a1b3c-4d5e-4f60-8a7b-9c0d1e2f3a4b — no foreign tenant rows visible
- **PASS** — risk.risk_weights as 8f2a1b3c-4d5e-4f60-8a7b-9c0d1e2f3a4b — no foreign tenant rows visible
- **PASS** — risk.risk_thresholds as 8f2a1b3c-4d5e-4f60-8a7b-9c0d1e2f3a4b — no foreign tenant rows visible
- **PASS** — webhook.webhook_deliveries as 8f2a1b3c-4d5e-4f60-8a7b-9c0d1e2f3a4b — no foreign tenant rows visible
- **PASS** — notification.notification_log as 8f2a1b3c-4d5e-4f60-8a7b-9c0d1e2f3a4b — no foreign tenant rows visible
- **PASS** — session.kyc_sessions as b1c2d3e4-5f60-4718-8293-a4b5c6d7e8f9 — no foreign tenant rows visible
- **PASS** — workflow.kyc_applications as b1c2d3e4-5f60-4718-8293-a4b5c6d7e8f9 — no foreign tenant rows visible
- **PASS** — client.clients as b1c2d3e4-5f60-4718-8293-a4b5c6d7e8f9 — no foreign tenant rows visible
- **PASS** — client.webhook_endpoints as b1c2d3e4-5f60-4718-8293-a4b5c6d7e8f9 — no foreign tenant rows visible
- **PASS** — risk.risk_weights as b1c2d3e4-5f60-4718-8293-a4b5c6d7e8f9 — no foreign tenant rows visible
- **PASS** — risk.risk_thresholds as b1c2d3e4-5f60-4718-8293-a4b5c6d7e8f9 — no foreign tenant rows visible
- **PASS** — webhook.webhook_deliveries as b1c2d3e4-5f60-4718-8293-a4b5c6d7e8f9 — no foreign tenant rows visible
- **PASS** — notification.notification_log as b1c2d3e4-5f60-4718-8293-a4b5c6d7e8f9 — no foreign tenant rows visible
- **PASS** — session.kyc_sessions as c9e8d7c6-b5a4-4392-8170-6f5e4d3c2b1a — no foreign tenant rows visible
- **PASS** — workflow.kyc_applications as c9e8d7c6-b5a4-4392-8170-6f5e4d3c2b1a — no foreign tenant rows visible
- **PASS** — client.clients as c9e8d7c6-b5a4-4392-8170-6f5e4d3c2b1a — no foreign tenant rows visible
- **PASS** — client.webhook_endpoints as c9e8d7c6-b5a4-4392-8170-6f5e4d3c2b1a — no foreign tenant rows visible
- **PASS** — risk.risk_weights as c9e8d7c6-b5a4-4392-8170-6f5e4d3c2b1a — no foreign tenant rows visible
- **PASS** — risk.risk_thresholds as c9e8d7c6-b5a4-4392-8170-6f5e4d3c2b1a — no foreign tenant rows visible
- **PASS** — webhook.webhook_deliveries as c9e8d7c6-b5a4-4392-8170-6f5e4d3c2b1a — no foreign tenant rows visible
- **PASS** — notification.notification_log as c9e8d7c6-b5a4-4392-8170-6f5e4d3c2b1a — no foreign tenant rows visible
- **PASS** — positive control — 8f2a1b3c-4d5e-4f60-8a7b-9c0d1e2f3a4b sees its own 253 sessions
- **PASS** — positive control — b1c2d3e4-5f60-4718-8293-a4b5c6d7e8f9 sees its own 45 sessions
- **PASS** — positive control — c9e8d7c6-b5a4-4392-8170-6f5e4d3c2b1a sees its own 43 sessions

=== CHECK 2 — cross-schema denial (task 3.8) ===
- **PASS** — ekyc_session_app is denied the whole document schema ("permission denied for schema")
- **PASS** — ekyc_workflow_app is denied the whole document schema ("permission denied for schema")
- **PASS** — ekyc_session_app is denied the whole audit schema ("permission denied for schema")
- **PASS** — ekyc_workflow_app is denied the whole ocr schema ("permission denied for schema")
- **PASS** — ekyc_client_app is denied the whole face schema ("permission denied for schema")

=== CHECK 3 — the merged view (task 9.8) ===
- **PASS** — workflow.kyc_record_view — 8f2a1b3c-4d5e-4f60-8a7b-9c0d1e2f3a4b sees no foreign tenant's records
- **PASS** — workflow.kyc_record_view — b1c2d3e4-5f60-4718-8293-a4b5c6d7e8f9 sees no foreign tenant's records
- **PASS** — workflow.kyc_record_view — c9e8d7c6-b5a4-4392-8170-6f5e4d3c2b1a sees no foreign tenant's records
- **PASS** — positive control — 8f2a1b3c-4d5e-4f60-8a7b-9c0d1e2f3a4b sees its own 253 records through the merged view
- **PASS** — positive control — b1c2d3e4-5f60-4718-8293-a4b5c6d7e8f9 sees its own 45 records through the merged view
- **PASS** — positive control — c9e8d7c6-b5a4-4392-8170-6f5e4d3c2b1a sees its own 43 records through the merged view
- **PASS** — merged view join integrity — 8f2a1b3c-4d5e-4f60-8a7b-9c0d1e2f3a4b's CROSSJOIN row carries 8f2a1b3c-4d5e-4f60-8a7b-9c0d1e2f3a4b's own application
- **PASS** — merged view join integrity — b1c2d3e4-5f60-4718-8293-a4b5c6d7e8f9's CROSSJOIN row carries b1c2d3e4-5f60-4718-8293-a4b5c6d7e8f9's own application
- **PASS** — shared customer_reference 'SHARED-REF-0001' — 8f2a1b3c-4d5e-4f60-8a7b-9c0d1e2f3a4b sees 1 copies (expected 1)
- **PASS** — shared customer_reference 'SHARED-REF-0001' — b1c2d3e4-5f60-4718-8293-a4b5c6d7e8f9 sees 1 copies (expected 1)
- **PASS** — shared customer_reference 'SHARED-REF-0001' — c9e8d7c6-b5a4-4392-8170-6f5e4d3c2b1a sees 0 copies (expected 0)

=== CHECK 4 — the audit read projection (task 5.13) ===
- **PASS** — workflow.case_audit_view — 8f2a1b3c-4d5e-4f60-8a7b-9c0d1e2f3a4b sees no foreign tenant's decision trail
- **PASS** — workflow.case_audit_view — b1c2d3e4-5f60-4718-8293-a4b5c6d7e8f9 sees no foreign tenant's decision trail
- **PASS** — workflow.case_audit_view — c9e8d7c6-b5a4-4392-8170-6f5e4d3c2b1a sees no foreign tenant's decision trail
- **PASS** — audit hash chain — 8f2a1b3c-4d5e-4f60-8a7b-9c0d1e2f3a4b's visible trail is contiguous (1 genesis, 0 broken links)
- **PASS** — audit hash chain — b1c2d3e4-5f60-4718-8293-a4b5c6d7e8f9's visible trail is contiguous (1 genesis, 0 broken links)
- **PASS** — audit hash chain — c9e8d7c6-b5a4-4392-8170-6f5e4d3c2b1a's visible trail is contiguous (1 genesis, 0 broken links)

=== CHECK 5 — the webhook payloads ===
- **PASS** — webhook payloads — 8f2a1b3c-4d5e-4f60-8a7b-9c0d1e2f3a4b sees no foreign tenant's customer reference
- **PASS** — webhook payloads — b1c2d3e4-5f60-4718-8293-a4b5c6d7e8f9 sees no foreign tenant's customer reference
- **PASS** — webhook payloads — c9e8d7c6-b5a4-4392-8170-6f5e4d3c2b1a sees no foreign tenant's customer reference
- **PASS** — trap control — 8f2a1b3c-4d5e-4f60-8a7b-9c0d1e2f3a4b can see its own __trap row (1), so payload scanning works
- **PASS** — trap control — b1c2d3e4-5f60-4718-8293-a4b5c6d7e8f9 can see its own __trap row (1), so payload scanning works
- **PASS** — trap value — tenant A's trap holds a foreign reference (MB-01-00000001)
- **PASS** — webhook routing — 8f2a1b3c-4d5e-4f60-8a7b-9c0d1e2f3a4b's deliveries all point at a known tenant endpoint
- **PASS** — webhook routing — b1c2d3e4-5f60-4718-8293-a4b5c6d7e8f9's deliveries all point at a known tenant endpoint
- **PASS** — webhook routing — c9e8d7c6-b5a4-4392-8170-6f5e4d3c2b1a's deliveries all point at a known tenant endpoint
- **PASS** — webhook endpoints — 8f2a1b3c-4d5e-4f60-8a7b-9c0d1e2f3a4b sees no other tenant's endpoint or secret
- **PASS** — webhook endpoints — b1c2d3e4-5f60-4718-8293-a4b5c6d7e8f9 sees no other tenant's endpoint or secret
- **PASS** — webhook endpoints — c9e8d7c6-b5a4-4392-8170-6f5e4d3c2b1a sees no other tenant's endpoint or secret

=== CHECK 6 — the notification templates ===
- **PASS** — notification preferences — 8f2a1b3c-4d5e-4f60-8a7b-9c0d1e2f3a4b sees no other tenant's templates
- **PASS** — notification preferences — b1c2d3e4-5f60-4718-8293-a4b5c6d7e8f9 sees no other tenant's templates
- **PASS** — notification preferences — c9e8d7c6-b5a4-4392-8170-6f5e4d3c2b1a sees no other tenant's templates
- **PASS** — notification log — 8f2a1b3c-4d5e-4f60-8a7b-9c0d1e2f3a4b sees no other tenant's customer notifications
- **PASS** — notification log — b1c2d3e4-5f60-4718-8293-a4b5c6d7e8f9 sees no other tenant's customer notifications
- **PASS** — notification log — c9e8d7c6-b5a4-4392-8170-6f5e4d3c2b1a sees no other tenant's customer notifications
- **PASS** — notification recipients — 8f2a1b3c-4d5e-4f60-8a7b-9c0d1e2f3a4b shares no recipient with another tenant
- **PASS** — notification recipients — b1c2d3e4-5f60-4718-8293-a4b5c6d7e8f9 shares no recipient with another tenant
- **PASS** — notification recipients — c9e8d7c6-b5a4-4392-8170-6f5e4d3c2b1a shares no recipient with another tenant

=== CHECK 7 — the rate limiter ===
redis-cli is not on the host; reading Redis through the container instead
- **PASS** — rate limiter — tenant A's traffic raised A's own counter by 40
- **PASS** — rate limiter — tenant A's traffic did NOT touch tenant B's counter (B moved by 0)
- **PASS** — rate limiter — the counter key carries the tenant id (ekyc:ratelimit:client:8f2a1b3c-4d5e-4f60-8a7b-9c0d1e2f3a4b:client vs ekyc:ratelimit:client:b1c2d3e4-5f60-4718-8293-a4b5c6d7e8f9:client)
- **PASS** — rate limiter — every per-client counter key names a known tenant

=== CHECK 8 — the risk module ===
- **PASS** — risk module — 8f2a1b3c-4d5e-4f60-8a7b-9c0d1e2f3a4b reads no other tenant's weights, thresholds or versions
- **PASS** — risk module — b1c2d3e4-5f60-4718-8293-a4b5c6d7e8f9 reads no other tenant's weights, thresholds or versions
- **PASS** — risk module — c9e8d7c6-b5a4-4392-8170-6f5e4d3c2b1a reads no other tenant's weights, thresholds or versions
- **PASS** — risk thresholds are genuinely per-tenant (A's MEDIUM starts at 30.00, B's at 20.00)
- **PASS** — risk thresholds — tenant C's MEDIUM band starts at 50.00, distinct from the others
- **PASS** — risk weights are genuinely per-tenant (SANCTIONS_HIT: A=0.6000 B=0.7500 C=0.3000)
- **PASS** — risk config version — 8f2a1b3c-4d5e-4f60-8a7b-9c0d1e2f3a4b has exactly one active version
- **PASS** — risk config version — b1c2d3e4-5f60-4718-8293-a4b5c6d7e8f9 has exactly one active version
- **PASS** — risk config version — c9e8d7c6-b5a4-4392-8170-6f5e4d3c2b1a has exactly one active version

=== CHECK 9 — cross-schema under a real concurrent load ===
running 12 concurrent readers x 40 iterations against the merged view
- **PASS** — concurrent load — no reader saw a foreign tenant's rows across 12 workers
- **PASS** — concurrent load control — the readers do see their own tenant's rows (293)

=== CHECK 10 — fail-closed, against real data ===
- **PASS** — ekyc_session_app — no tenant context -> 0 rows from session.kyc_sessions (fail-closed)
- **PASS** — ekyc_session_app — after a tenant transaction commits, the context is gone and the rows are too
- **PASS** — ekyc_workflow_app — no tenant context -> 0 rows from workflow.kyc_applications (fail-closed)
- **PASS** — ekyc_workflow_app — after a tenant transaction commits, the context is gone and the rows are too
- **PASS** — ekyc_record_view — no tenant context -> 0 rows from workflow.kyc_record_view (fail-closed)
- **PASS** — ekyc_record_view — after a tenant transaction commits, the context is gone and the rows are too
a fail-open bug in this database would expose 635 rows across the three tenants

=== Summary ===
91 checks run, 0 failed, 0 skipped

ALL CHECKS PASSED
Multi-tenant isolation holds with real customer data, real volume and
adversarial values in it.

```
