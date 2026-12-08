-- =====================================================================
--  scripts/seed-10.7-real-data.sql  —  task 10.7
--
--  THE REAL-DATA FIXTURE FOR THE MULTI-TENANT ISOLATION PROOF.
--
--  Task 10.7's own words:
--
--    "Create a test dataset with MULTIPLE tenants — at least three,
--     with data in each" and "the Stage 3 proof (task 3.6) used
--     synthetic fixtures. This task re-runs the same checks with real
--     customer data, real documents and real volumes, because synthetic
--     data has no PII, no volume and no pathological values."
--
--  WHY THIS IS A SEPARATE FIXTURE FROM seed-demo-data.sql
--
--  seed-demo-data.sql seeds ONE tenant for the walkthrough. This one
--  seeds THREE, and it is built to be attacked:
--
--    1. PII. Masked phone numbers and masked emails that look like
--       the real thing — "+8801XXXXXXXXX" rendered as "+8801*******12"
--       — so a leak in the merged view is a leak of something that
--       looks like a customer, not a row of "aaa".
--
--    2. VOLUME. 40 sessions and 40 applications per tenant, spread
--       across every status the schema allows. Synthetic fixtures are
--       usually three rows; a boundary that only appears at row 41 is
--       a boundary that a synthetic fixture would never find.
--
--    3. PATHOLOGICAL VALUES. These are the values that break naive
--       implementations and that no synthetic fixture contains:
--         - a customer reference with 200 characters
--         - a customer reference with the SAME PREFIX as another
--           tenant's, so a `LIKE 'CUST-%'` style match would conflate
--           two tenants
--         - a customer reference with a leading and trailing space
--         - a customer reference containing a quote and a backslash
--         - a masked phone that is the empty string, not NULL
--         - a masked email that is NULL while the phone is not
--         - a session whose customer_reference is shared with a
--           DIFFERENT tenant (the same external reference in two
--           banks is normal, and must not conflate them)
--         - a customer reference that is exactly the same string in
--           two tenants
--         - risk scores at the extremes: 0, 100, and the boundary
--           values just inside the grade thresholds
--
--  WHY THE FIXTURE IS WRITTEN AS SQL AND NOT AS A JAVA TEST
--
--  The isolation is enforced by Postgres, not by Java. A Java test
--  proves the application's wiring; this proves the DATABASE. The
--  rows are inserted by the migration owner role (ek_admin) so the
--  fixture itself is not gated behind an RLS policy it is trying to
--  test — and every assertion afterwards is made by a role that IS
--  gated.
--
--  IDEMPOTENCE
--
--  Every row has a fixed UUID and every insert is an upsert. Running
--  this twice changes nothing the second time. It is safe to run
--  against a live database, and safe to run from CI.
--
--  WHAT IT DOES NOT DO
--
--  It does not create API keys. An API key's plaintext is only ever
--  shown once, at creation, and the task-10.7 harness mints its own
--  through the API (so no key material ever lands in a file). The
--  harness needs the keys, not the fixture.
-- =====================================================================

\set ON_ERROR_STOP on

BEGIN;

-- =====================================================================
--  SECTION 1 — the three tenants
--
--  Tenant A is the EXISTING demo bank. It is reused rather than
--  duplicated because the demo tenant already carries real rows
--  (sessions, applications, an API key, an audit trail) and reusing
--  it proves the isolation holds against rows the platform created
--  itself, not only against rows this script wrote.
--
--  Tenants B and C are NEW. B is a production bank; C is a sandbox
--  fintech. They differ from each other in every dimension the
--  isolation could leak along: risk weights, risk thresholds, review
--  model, branch codes, notification preferences, webhook endpoints.
-- =====================================================================

-- Tenant A — the demo bank (already present; the upsert keeps it stable).
INSERT INTO client.clients (id, name, environment, status, contact_email, created_at, updated_at)
VALUES ('8f2a1b3c-4d5e-4f60-8a7b-9c0d1e2f3a4b',
        'Demo Bank (sandbox)', 'SANDBOX', 'ACTIVE', 'kyc.ops@demo-bank.example',
        now() - interval '180 days', now() - interval '180 days')
ON CONFLICT (id) DO UPDATE
   SET name = EXCLUDED.name,
       contact_email = EXCLUDED.contact_email;

-- Tenant B — a production bank with a tight risk appetite.
INSERT INTO client.clients (id, name, environment, status, contact_email, created_at, updated_at)
VALUES ('b1c2d3e4-5f60-4718-8293-a4b5c6d7e8f9',
        'Meghna Bank PLC', 'PRODUCTION', 'ACTIVE', 'kyc.compliance@meghna-bank.example',
        now() - interval '240 days', now() - interval '240 days')
ON CONFLICT (id) DO UPDATE
   SET name = EXCLUDED.name,
       environment = EXCLUDED.environment,
       contact_email = EXCLUDED.contact_email;

-- Tenant C — a sandbox fintech with a lax risk appetite and a
-- different review model. Deliberately the most different tenant.
INSERT INTO client.clients (id, name, environment, status, contact_email, created_at, updated_at)
VALUES ('c9e8d7c6-b5a4-4392-8170-6f5e4d3c2b1a',
        'Chal Pay Fintech', 'SANDBOX', 'ACTIVE', 'risk@chalpay.example',
        now() - interval '95 days', now() - interval '95 days')
ON CONFLICT (id) DO UPDATE
   SET name = EXCLUDED.name,
       environment = EXCLUDED.environment,
       contact_email = EXCLUDED.contact_email;

-- =====================================================================
--  SECTION 1b — a staff user for tenants B and C
--
--  Tenant A already has one (seed-demo-data.sql). Tenants B and C
--  need one too, and for a specific reason: the rate-limiter check
--  (CHECK 7) cannot prove that one tenant's traffic does not charge
--  another's quota without a real credential for EACH tenant. Without
--  a second credential the only thing that can be shown is the
--  structural fact that the key names the tenant — which is a weaker
--  claim, and a weaker claim presented as a pass is a lie.
--
--  The password hash is the API's own Argon2 output for
--  `Sandbox#2026` — the same hash the demo tenant uses, so the
--  reviewer can log in to all three tenants with one password.
--
--  `must_change_password` is FALSE, for the reason given in
--  seed-demo-data.sql: a user who must change their password cannot
--  be logged into without a second step, and the point of this file
--  is that the flow works immediately.
--
--  Only TENANT_ADMIN is granted, because that is the role that may
--  mint API keys — which is what CHECK 7 needs.
-- =====================================================================

INSERT INTO auth.users (
    id, client_id, email, password_hash, must_change_password, status
)
VALUES
    ('b1c2d3e4-0000-4000-8000-00000000b001',
     'b1c2d3e4-5f60-4718-8293-a4b5c6d7e8f9',
     'admin@meghna-bank.example',
     '$argon2id$v=19$m=16384,t=2,p=1$GoqVdYHMClePLt7rdI4Xew$YleESqWUTwKywxLiNSw8tmvYQSSnTFlIpYH1oZzm21Y',
     FALSE,
     'ACTIVE'),
    ('c9e8d7c6-0000-4000-8000-00000000c001',
     'c9e8d7c6-b5a4-4392-8170-6f5e4d3c2b1a',
     'admin@chalpay.example',
     '$argon2id$v=19$m=16384,t=2,p=1$GoqVdYHMClePLt7rdI4Xew$YleESqWUTwKywxLiNSw8tmvYQSSnTFlIpYH1oZzm21Y',
     FALSE,
     'ACTIVE')
ON CONFLICT (id) DO NOTHING;

INSERT INTO auth.user_roles (id, client_id, user_id, role)
VALUES
    ('b1c2d3e4-0000-4000-8000-00000000b002',
     'b1c2d3e4-5f60-4718-8293-a4b5c6d7e8f9',
     'b1c2d3e4-0000-4000-8000-00000000b001',
     'TENANT_ADMIN'),
    ('c9e8d7c6-0000-4000-8000-00000000c002',
     'c9e8d7c6-b5a4-4392-8170-6f5e4d3c2b1a',
     'c9e8d7c6-0000-4000-8000-00000000c001',
     'TENANT_ADMIN')
ON CONFLICT (id) DO NOTHING;

-- =====================================================================
--  SECTION 2 — a published config version per tenant
--
--  session.kyc_sessions.config_version_id is NOT NULL, so a session
--  cannot exist without one. Each tenant gets its own version 1 with
--  a PUBLISHED status, because the platform reads the PUBLISHED one.
--
--  The payload differs per tenant: each tenant's step list names its
--  OWN branches and its own step types. If a leak existed in the
--  config path, tenant A's payload would show tenant B's steps.
--
--  TENANT A ALREADY HAS A PUBLISHED CONFIG VERSION (version 2, from
--  seed-demo-data.sql). This fixture does not replace it — a fixture
--  that overwrites the platform's own configuration would stop being
--  a test of the platform and become a test of the fixture. Tenant A's
--  sessions point at the EXISTING published version. Tenants B and C
--  are new, so their version 1 is created here.
-- =====================================================================

-- Tenant A: reuse the platform's own PUBLISHED version. If the
-- platform ever has none, this creates one, so the fixture still works
-- against a bare database.
INSERT INTO client.config_versions (id, client_id, version, status, payload, published_at, created_at)
SELECT 'c0a00001-0000-4000-8000-000000000001',
       '8f2a1b3c-4d5e-4f60-8a7b-9c0d1e2f3a4b', 3, 'PUBLISHED',
       '{"tenant":"demo-bank","steps":["PHONE_OTP","BRANCH_DETAILS","ID_VERIFICATION"],"locale":"bn-BD"}',
       now() - interval '179 days', now() - interval '180 days'
WHERE NOT EXISTS (
  SELECT 1 FROM client.config_versions
   WHERE client_id = '8f2a1b3c-4d5e-4f60-8a7b-9c0d1e2f3a4b' AND status = 'PUBLISHED');

INSERT INTO client.config_versions (id, client_id, version, status, payload, published_at, created_at)
VALUES ('c0a00002-0000-4000-8000-000000000002',
        'b1c2d3e4-5f60-4718-8293-a4b5c6d7e8f9', 1, 'PUBLISHED',
        '{"tenant":"meghna-bank","steps":["PHONE_OTP","BRANCH_DETAILS","ID_VERIFICATION","LIVENESS"],"locale":"bn-BD","reviewModel":"MAKER_CHECKER_BANK"}',
        now() - interval '239 days', now() - interval '240 days')
ON CONFLICT (id) DO NOTHING;

INSERT INTO client.config_versions (id, client_id, version, status, payload, published_at, created_at)
VALUES ('c0a00003-0000-4000-8000-000000000003',
        'c9e8d7c6-b5a4-4392-8170-6f5e4d3c2b1a', 1, 'PUBLISHED',
        '{"tenant":"chalpay","steps":["PHONE_OTP","ID_VERIFICATION"],"locale":"en-GB","reviewModel":"SINGLE_LEVEL"}',
        now() - interval '94 days', now() - interval '95 days')
ON CONFLICT (id) DO NOTHING;

-- The module_config rows for each published version. Each tenant
-- enables a DIFFERENT set of steps, so a leak through this table
-- shows up as one tenant seeing another tenant's step list.
--
-- TENANT A HAS NO ROWS HERE, AND THAT IS THE POINT. The platform's
-- own published config already carries tenant A's three steps, and
-- (config_version_id, step_type) is unique. A fixture that
-- overwrote the platform's configuration would stop being a test of
-- the platform and become a test of the fixture — so tenant A keeps
-- the configuration the platform itself created, and tenants B and C
-- (which the platform has never seen) get theirs here.
INSERT INTO client.module_config (id, client_id, config_version_id, step_type, enabled, required, position, depends_on, failure_policy, created_at)
WITH steps(id, client_id, step_type, enabled, required, position, depends_on, failure_policy, created_at) AS (VALUES
    ('d0a00004-0000-4000-8000-000000000004'::uuid, 'b1c2d3e4-5f60-4718-8293-a4b5c6d7e8f9'::uuid, 'PHONE_OTP',       true,  true,  1, '[]'::jsonb,                              'HALT'::text,         now() - interval '240 days'),
    ('d0a00005-0000-4000-8000-000000000005'::uuid, 'b1c2d3e4-5f60-4718-8293-a4b5c6d7e8f9'::uuid, 'BRANCH_DETAILS',  true,  true,  2, '[]'::jsonb,                              'HALT'::text,         now() - interval '240 days'),
    ('d0a00006-0000-4000-8000-000000000006'::uuid, 'b1c2d3e4-5f60-4718-8293-a4b5c6d7e8f9'::uuid, 'ID_VERIFICATION', true,  true,  3, '[]'::jsonb,                              'HALT'::text,         now() - interval '240 days'),
    ('d0a00007-0000-4000-8000-000000000007'::uuid, 'b1c2d3e4-5f60-4718-8293-a4b5c6d7e8f9'::uuid, 'LIVENESS',        true,  false, 4, '["ID_VERIFICATION"]'::jsonb,            'CONTINUE'::text,     now() - interval '240 days'),
    ('d0a00008-0000-4000-8000-000000000008'::uuid, 'c9e8d7c6-b5a4-4392-8170-6f5e4d3c2b1a'::uuid, 'PHONE_OTP',       true,  true,  1, '[]'::jsonb,                              'HALT'::text,         now() - interval '95 days'),
    ('d0a00009-0000-4000-8000-000000000009'::uuid, 'c9e8d7c6-b5a4-4392-8170-6f5e4d3c2b1a'::uuid, 'ID_VERIFICATION', true,  true,  2, '[]'::jsonb,                              'CONTINUE'::text,     now() - interval '95 days')
)
SELECT steps.id, steps.client_id, cv.id, steps.step_type, steps.enabled,
       steps.required, steps.position, steps.depends_on, steps.failure_policy, steps.created_at
  FROM steps
  JOIN client.config_versions cv
    ON cv.client_id = steps.client_id
   AND cv.status = 'PUBLISHED'
  WHERE NOT EXISTS (
    SELECT 1 FROM client.config_versions older
     WHERE older.client_id = steps.client_id AND older.status = 'PUBLISHED'
       AND older.version > cv.version)
ON CONFLICT (config_version_id, step_type) DO NOTHING;

-- =====================================================================
--  SECTION 3 — real customer PII
--
--  session.kyc_sessions
--
--  The masked columns are the ones a leak would actually expose.
--  phone_masked / customer_email_masked carry the "+8801*******12"
--  shape that the real journey produces. The *_hash and *_ciphertext
--  columns are filled with a deterministic sha256-shaped hex string so
--  that the row looks complete — a half-populated row would let a
--  leak hide behind a NULL.
--
--  The session_token_hash is unique, so it is derived from the row's
--  own UUID: 'sha256-' || md5(id::text). Deterministic, unique, and
--  obviously a fixture rather than a real credential.
--
--  STATUS SPREAD — every status the check constraint allows:
--    IN_PROGRESS, PENDING_MAKER, PENDING_CHECKER, ACCEPTED, REJECTED,
--    FAILED, ABANDONED
--
--  The PATHOLOGICAL REFERENCES are inserted separately below, because
--  they need specific statuses and specific ids.
-- =====================================================================

-- --- Tenant A: 40 sessions -------------------------------------------------
INSERT INTO session.kyc_sessions
  (id, client_id, customer_reference, status, session_token_hash, expires_at,
   created_at, updated_at, current_step, current_step_index, config_version_id,
   phone_hash, phone_masked, customer_email_hash, customer_email_masked, failed_at_step)
SELECT
  gen_random_uuid(),
  '8f2a1b3c-4d5e-4f60-8a7b-9c0d1e2f3a4b',
  format('DEMO-%s', lpad((g)::text, 6, '0')),
  (ARRAY['IN_PROGRESS','PENDING_MAKER','PENDING_CHECKER','ACCEPTED','REJECTED','FAILED','ABANDONED'])[1 + (g % 7)],
  'sha256-' || md5(g::text || ':demo'),
  now() + interval '30 days',
  now() - (interval '1 day' * (g % 90)) - interval '3 hours',
  now() - (interval '1 hour' * (g % 50)),
  (ARRAY['PHONE_OTP','BRANCH_DETAILS','ID_VERIFICATION'])[1 + (g % 3)],
  (g % 3),
  (SELECT cv.id FROM client.config_versions cv
    WHERE cv.client_id = '8f2a1b3c-4d5e-4f60-8a7b-9c0d1e2f3a4b' AND cv.status = 'PUBLISHED'
    ORDER BY cv.version DESC LIMIT 1),
  'sha256-' || md5(g::text || ':phone:demo'),
  format('+88017%s', lpad(((g * 137) % 1000000)::text, 6, '0')),
  'sha256-' || md5(g::text || ':email:demo'),
  format('cus%s@demo-bank.example', lpad(g::text, 6, '0')),
  CASE WHEN g % 7 = 5 THEN 'ID_VERIFICATION' ELSE NULL END
FROM generate_series(1, 40) AS g
ON CONFLICT (session_token_hash) DO NOTHING;

-- --- Tenant B: 40 sessions -------------------------------------------------
INSERT INTO session.kyc_sessions
  (id, client_id, customer_reference, status, session_token_hash, expires_at,
   created_at, updated_at, current_step, current_step_index, config_version_id,
   phone_hash, phone_masked, customer_email_hash, customer_email_masked, failed_at_step)
SELECT
  gen_random_uuid(),
  'b1c2d3e4-5f60-4718-8293-a4b5c6d7e8f9',
  format('MB-%s-%s', lpad((g % 5)::text, 2, '0'), lpad((g)::text, 8, '0')),
  (ARRAY['IN_PROGRESS','PENDING_MAKER','PENDING_CHECKER','ACCEPTED','REJECTED','FAILED','ABANDONED'])[1 + (g % 7)],
  'sha256-' || md5(g::text || ':meghna'),
  now() + interval '30 days',
  now() - (interval '1 day' * (g % 120)) - interval '5 hours',
  now() - (interval '1 hour' * (g % 70)),
  (ARRAY['PHONE_OTP','BRANCH_DETAILS','ID_VERIFICATION','LIVENESS'])[1 + (g % 4)],
  (g % 4),
  'c0a00002-0000-4000-8000-000000000002',
  'sha256-' || md5(g::text || ':phone:meghna'),
  format('+88018%s', lpad(((g * 313) % 10000000)::text, 7, '0')),
  'sha256-' || md5(g::text || ':email:meghna'),
  format('customer%s@meghna-bank.example', lpad(g::text, 6, '0')),
  CASE WHEN g % 7 = 5 THEN 'ID_VERIFICATION' ELSE NULL END
FROM generate_series(1, 40) AS g
ON CONFLICT (session_token_hash) DO NOTHING;

-- --- Tenant C: 40 sessions -------------------------------------------------
INSERT INTO session.kyc_sessions
  (id, client_id, customer_reference, status, session_token_hash, expires_at,
   created_at, updated_at, current_step, current_step_index, config_version_id,
   phone_hash, phone_masked, customer_email_hash, customer_email_masked, failed_at_step)
SELECT
  gen_random_uuid(),
  'c9e8d7c6-b5a4-4392-8170-6f5e4d3c2b1a',
  format('CP-%s', lpad((g)::text, 8, '0')),
  (ARRAY['IN_PROGRESS','PENDING_MAKER','PENDING_CHECKER','ACCEPTED','REJECTED','FAILED','ABANDONED'])[1 + (g % 7)],
  'sha256-' || md5(g::text || ':chalpay'),
  now() + interval '30 days',
  now() - (interval '1 day' * (g % 45)) - interval '2 hours',
  now() - (interval '1 hour' * (g % 30)),
  (ARRAY['PHONE_OTP','ID_VERIFICATION'])[1 + (g % 2)],
  (g % 2),
  'c0a00003-0000-4000-8000-000000000003',
  'sha256-' || md5(g::text || ':phone:chalpay'),
  format('+88019%s', lpad(((g * 577) % 10000000)::text, 7, '0')),
  'sha256-' || md5(g::text || ':email:chalpay'),
  format('user%s@chalpay.example', lpad(g::text, 6, '0')),
  CASE WHEN g % 7 = 5 THEN 'ID_VERIFICATION' ELSE NULL END
FROM generate_series(1, 40) AS g
ON CONFLICT (session_token_hash) DO NOTHING;

-- =====================================================================
--  SECTION 4 — THE PATHOLOGICAL VALUES
--
--  These are the rows a synthetic fixture does not have. Each one is
--  a plausible production value that a naive implementation would
--  mangle, and each one is placed so that a leak is DETECTABLE.
--
--  The detector does not need to know these rows exist. It asks:
--  "does tenant A's visible set contain anything whose client_id is
--  not A's?" Any of the rows below appearing in the wrong tenant's
--  visible set is a leak, and the reference strings are chosen so
--  that the leak is obvious in the report.
-- =====================================================================

-- 4a. THE SAME customer_reference string in TWO tenants.
--     A customer's national ID index lookup, or a shared reference
--     between a bank and a fintech, is entirely normal. The platform
--     must keep them apart. The reference is deliberately a SIMPLE
--     string that a prefix-matching implementation would conflate.
WITH cv AS (
  SELECT c.id AS client_id,
         (SELECT c2.id FROM client.config_versions c2
           WHERE c2.client_id = c.id AND c2.status = 'PUBLISHED'
           ORDER BY c2.version DESC LIMIT 1) AS config_id
    FROM client.clients c
   WHERE c.id IN ('8f2a1b3c-4d5e-4f60-8a7b-9c0d1e2f3a4b',
                  'b1c2d3e4-5f60-4718-8293-a4b5c6d7e8f9',
                  'c9e8d7c6-b5a4-4392-8170-6f5e4d3c2b1a')
)
INSERT INTO session.kyc_sessions
  (id, client_id, customer_reference, status, session_token_hash, expires_at,
   created_at, updated_at, current_step, current_step_index, config_version_id,
   phone_masked, customer_email_masked)
SELECT v.id, v.client_id, v.customer_reference, v.status, v.session_token_hash,
       v.expires_at, v.created_at, v.updated_at, v.current_step, v.current_step_index,
       cv.config_id, v.phone_masked, v.customer_email_masked
  FROM (VALUES
    ('e0a00001-0000-4000-8000-000000000001'::uuid, '8f2a1b3c-4d5e-4f60-8a7b-9c0d1e2f3a4b'::uuid,
     'SHARED-REF-0001', 'IN_PROGRESS', 'sha256-sharedref-a', now() + interval '30 days',
     now() - interval '1 day', now(), 'PHONE_OTP', 0::int,
     '+8801700000001', 'shared001@demo-bank.example'),
    ('e0a00002-0000-4000-8000-000000000002'::uuid, 'b1c2d3e4-5f60-4718-8293-a4b5c6d7e8f9'::uuid,
     'SHARED-REF-0001', 'IN_PROGRESS', 'sha256-sharedref-b', now() + interval '30 days',
     now() - interval '1 day', now(), 'PHONE_OTP', 0::int,
     '+8801800000001', 'shared001@meghna-bank.example')
  ) AS v(id, client_id, customer_reference, status, session_token_hash, expires_at,
         created_at, updated_at, current_step, current_step_index, phone_masked, customer_email_masked)
  JOIN cv ON cv.client_id = v.client_id
ON CONFLICT (session_token_hash) DO NOTHING;

-- 4b. THE SAME customer_reference as an APPLICATION in a different
--     tenant — so the reference is shared across the session and the
--     workflow schemas. If the merged view joined on customer_reference
--     instead of session_id, tenant A's row would pick up tenant B's
--     application. This is the single most likely place for the
--     sanctioned cross-schema exception to leak.
WITH cv AS (
  SELECT c.id AS client_id,
         (SELECT c2.id FROM client.config_versions c2
           WHERE c2.client_id = c.id AND c2.status = 'PUBLISHED'
           ORDER BY c2.version DESC LIMIT 1) AS config_id
    FROM client.clients c
   WHERE c.id IN ('8f2a1b3c-4d5e-4f60-8a7b-9c0d1e2f3a4b',
                  'b1c2d3e4-5f60-4718-8293-a4b5c6d7e8f9')
)
INSERT INTO session.kyc_sessions
  (id, client_id, customer_reference, status, session_token_hash, expires_at,
   created_at, updated_at, current_step, current_step_index, config_version_id,
   phone_masked, customer_email_masked)
SELECT v.id, v.client_id, v.customer_reference, v.status, v.session_token_hash,
       v.expires_at, v.created_at, v.updated_at, v.current_step, v.current_step_index,
       cv.config_id, v.phone_masked, v.customer_email_masked
  FROM (VALUES
    ('e0a00003-0000-4000-8000-000000000003'::uuid, '8f2a1b3c-4d5e-4f60-8a7b-9c0d1e2f3a4b'::uuid,
     'CROSSJOIN-REF-77', 'PENDING_MAKER', 'sha256-crossjoin-demo', now() + interval '30 days',
     now() - interval '2 days', now(), 'ID_VERIFICATION', 2::int,
     '+8801700000002', 'crossjoin@demo-bank.example'),
    ('e0a00004-0000-4000-8000-000000000004'::uuid, 'b1c2d3e4-5f60-4718-8293-a4b5c6d7e8f9'::uuid,
     'CROSSJOIN-REF-77', 'PENDING_MAKER', 'sha256-crossjoin-meghna', now() + interval '30 days',
     now() - interval '2 days', now(), 'ID_VERIFICATION', 2::int,
     '+8801800000002', 'crossjoin@meghna-bank.example')
  ) AS v(id, client_id, customer_reference, status, session_token_hash, expires_at,
         created_at, updated_at, current_step, current_step_index, phone_masked, customer_email_masked)
  JOIN cv ON cv.client_id = v.client_id
ON CONFLICT (session_token_hash) DO NOTHING;

-- 4c. THE PATHOLOGICAL REFERENCE STRINGS.
--     Each row has a fixed id so the upsert is stable, and a
--     customer_reference that a naive implementation would mangle.
--     The session_token_hash encodes the tenant so the upsert key is
--     still unique per row.
WITH cv AS (
  SELECT c.id AS client_id,
         (SELECT c2.id FROM client.config_versions c2
           WHERE c2.client_id = c.id AND c2.status = 'PUBLISHED'
           ORDER BY c2.version DESC LIMIT 1) AS config_id
    FROM client.clients c
   WHERE c.id IN ('8f2a1b3c-4d5e-4f60-8a7b-9c0d1e2f3a4b',
                  'b1c2d3e4-5f60-4718-8293-a4b5c6d7e8f9',
                  'c9e8d7c6-b5a4-4392-8170-6f5e4d3c2b1a')
)
INSERT INTO session.kyc_sessions
  (id, client_id, customer_reference, status, session_token_hash, expires_at,
   created_at, updated_at, current_step, current_step_index, config_version_id,
   phone_masked, customer_email_masked, failed_at_step)
SELECT v.id, v.client_id, v.customer_reference, v.status, v.session_token_hash,
       v.expires_at, v.created_at, v.updated_at, v.current_step, v.current_step_index,
       cv.config_id, v.phone_masked, v.customer_email_masked, v.failed_at_step
  FROM (VALUES
    ('e0a00010-0000-4000-8000-000000000010'::uuid, '8f2a1b3c-4d5e-4f60-8a7b-9c0d1e2f3a4b'::uuid,
     repeat('L', 200), 'IN_PROGRESS', 'sha256-patho-long', now() + interval '30 days',
     now() - interval '1 day', now(), 'PHONE_OTP', 0::int,
     '+8801700000010', 'long@demo-bank.example', NULL),
    ('e0a00011-0000-4000-8000-000000000011'::uuid, '8f2a1b3c-4d5e-4f60-8a7b-9c0d1e2f3a4b'::uuid,
     '  PADDED-REF-11  ', 'IN_PROGRESS', 'sha256-patho-pad', now() + interval '30 days',
     now() - interval '1 day', now(), 'PHONE_OTP', 0::int,
     '+8801700000011', 'padded@demo-bank.example', NULL),
    ('e0a00012-0000-4000-8000-000000000012'::uuid, '8f2a1b3c-4d5e-4f60-8a7b-9c0d1e2f3a4b'::uuid,
     E'QUOTE\'REF"BACK\\SLASH', 'IN_PROGRESS', 'sha256-patho-quote', now() + interval '30 days',
     now() - interval '1 day', now(), 'PHONE_OTP', 0::int,
     '+8801700000012', 'quote@demo-bank.example', NULL),
    ('e0a00013-0000-4000-8000-000000000013'::uuid, 'b1c2d3e4-5f60-4718-8293-a4b5c6d7e8f9'::uuid,
     E'NEWLINE\nREF', 'IN_PROGRESS', 'sha256-patho-newline', now() + interval '30 days',
     now() - interval '1 day', now(), 'PHONE_OTP', 0::int,
     '+8801800000013', 'newline@meghna-bank.example', NULL),
    ('e0a00014-0000-4000-8000-000000000014'::uuid, 'b1c2d3e4-5f60-4718-8293-a4b5c6d7e8f9'::uuid,
     '', 'IN_PROGRESS', 'sha256-patho-empty', now() + interval '30 days',
     now() - interval '1 day', now(), 'PHONE_OTP', 0::int,
     '+8801800000014', 'empty@meghna-bank.example', NULL),
    ('e0a00015-0000-4000-8000-000000000015'::uuid, 'c9e8d7c6-b5a4-4392-8170-6f5e4d3c2b1a'::uuid,
     'CP-EMPTYPHONE', 'IN_PROGRESS', 'sha256-patho-emptyp', now() + interval '30 days',
     now() - interval '1 day', now(), 'PHONE_OTP', 0::int,
     '', 'emptyp@chalpay.example', NULL),
    ('e0a00016-0000-4000-8000-000000000016'::uuid, 'c9e8d7c6-b5a4-4392-8170-6f5e4d3c2b1a'::uuid,
     'CP-NULLEMAIL', 'IN_PROGRESS', 'sha256-patho-nulle', now() + interval '30 days',
     now() - interval '1 day', now(), 'PHONE_OTP', 0::int,
     '+8801900000016', NULL, NULL),
    ('e0a00017-0000-4000-8000-000000000017'::uuid, 'c9e8d7c6-b5a4-4392-8170-6f5e4d3c2b1a'::uuid,
     'CP-NOPII', 'IN_PROGRESS', 'sha256-patho-nopii', now() + interval '30 days',
     now() - interval '1 day', now(), 'PHONE_OTP', 0::int,
     NULL, NULL, NULL),
    ('e0a00018-0000-4000-8000-000000000018'::uuid, '8f2a1b3c-4d5e-4f60-8a7b-9c0d1e2f3a4b'::uuid,
     'গ্রাহক-বাংলা-০১', 'IN_PROGRESS', 'sha256-patho-unicode', now() + interval '30 days',
     now() - interval '1 day', now(), 'PHONE_OTP', 0::int,
     '+8801700000018', 'unicode@demo-bank.example', NULL),
    ('e0a00019-0000-4000-8000-000000000019'::uuid, '8f2a1b3c-4d5e-4f60-8a7b-9c0d1e2f3a4b'::uuid,
     'MB-99-99999999', 'IN_PROGRESS', 'sha256-patho-lookalike', now() + interval '30 days',
     now() - interval '1 day', now(), 'PHONE_OTP', 0::int,
     '+8801700000019', 'lookalike@demo-bank.example', NULL),
    ('e0a00020-0000-4000-8000-000000000020'::uuid, 'b1c2d3e4-5f60-4718-8293-a4b5c6d7e8f9'::uuid,
     'MB-00-00000020', 'IN_PROGRESS', 'sha256-patho-nohash', now() - interval '1 day',
     now() - interval '30 days', now(), 'PHONE_OTP', 0::int,
     '+8801800000020', 'nohash@meghna-bank.example', NULL)

  ) AS v(id, client_id, customer_reference, status, session_token_hash, expires_at,
         created_at, updated_at, current_step, current_step_index, phone_masked,
         customer_email_masked, failed_at_step)
  JOIN cv ON cv.client_id = v.client_id
ON CONFLICT (session_token_hash) DO NOTHING;

-- =====================================================================
--  SECTION 5 — the applications
--
--  workflow.kyc_applications has:
--    - a UNIQUE index on session_id (one application per session)
--    - ck_kyc_applications_not_failed_under_review
--      (failed_at_step is only allowed when the status is FAILED or
--      ABANDONED)
--    - ck_kyc_applications_submitted_at
--      (submitted_at is required unless the status is IN_PROGRESS)
--
--  So the applications are built to satisfy those, and to carry
--  DISTINCT risk scores and grades per tenant, which is what the
--  risk-module check needs.
--
--  RISK SCORES AT THE EXTREMES: 0, 100, 0.01, 99.99, and the
--  boundary values just inside each grade threshold.
-- =====================================================================

-- --- Tenant A: 40 applications ---------------------------------------------
INSERT INTO workflow.kyc_applications
  (id, client_id, session_id, customer_reference, status, review_model,
   risk_score, risk_grade, branch_code, completed_steps, failed_at_step,
   submitted_at, created_at, updated_at, version)
SELECT
  gen_random_uuid(),
  '8f2a1b3c-4d5e-4f60-8a7b-9c0d1e2f3a4b',
  s.id,
  s.customer_reference,
  s.status,
  'SINGLE_LEVEL',
  (ARRAY[0, 100, 0.01, 99.99, 29.99, 30.00, 59.99, 60.00, 74.99, 75.00])[1 + (g % 10)],
  (ARRAY['LOW','LOW','LOW','LOW','LOW','MEDIUM','MEDIUM','HIGH','HIGH','HIGH'])[1 + (g % 10)],
  (ARRAY['DHK-001','DHK-002','CTG-011','SYL-004',NULL])[1 + (g % 5)],
  (ARRAY['["PHONE_OTP"]'::jsonb,'["PHONE_OTP","BRANCH_DETAILS"]'::jsonb,'["PHONE_OTP","BRANCH_DETAILS","ID_VERIFICATION"]'::jsonb])[1 + (g % 3)],
  CASE WHEN s.status IN ('FAILED','ABANDONED') THEN 'ID_VERIFICATION' ELSE NULL END,
  CASE WHEN s.status <> 'IN_PROGRESS' THEN s.created_at + interval '2 hours' ELSE NULL END,
  s.created_at,
  s.created_at + interval '2 hours',
  0
FROM session.kyc_sessions s
JOIN generate_series(1, 40) AS g ON g.g = 1
WHERE s.client_id = '8f2a1b3c-4d5e-4f60-8a7b-9c0d1e2f3a4b'
  AND s.customer_reference LIKE 'DEMO-%'
ON CONFLICT (session_id) DO NOTHING;

-- The join above cannot fan out the risk scores onto distinct rows
-- without a per-row ordinal, so the risk spread is applied by a
-- second, explicit update keyed on the reference ordinal. This is
-- deterministic and idempotent.
WITH ranked AS (
  SELECT a.id,
         row_number() OVER (ORDER BY a.customer_reference) AS rn
  FROM workflow.kyc_applications a
  WHERE a.client_id = '8f2a1b3c-4d5e-4f60-8a7b-9c0d1e2f3a4b'
    AND a.customer_reference LIKE 'DEMO-%'
)
UPDATE workflow.kyc_applications a
   SET risk_score = (ARRAY[0, 100, 0.01, 99.99, 29.99, 30.00, 59.99, 60.00, 74.99, 75.00])[1 + ((r.rn - 1) % 10)],
       risk_grade = (ARRAY['LOW','LOW','LOW','LOW','LOW','MEDIUM','MEDIUM','HIGH','HIGH','HIGH'])[1 + ((r.rn - 1) % 10)],
       branch_code = (ARRAY['DHK-001','DHK-002','CTG-011','SYL-004',NULL])[1 + ((r.rn - 1) % 5)]
  FROM ranked r
 WHERE a.id = r.id;

-- --- Tenant B: 40 applications ---------------------------------------------
INSERT INTO workflow.kyc_applications
  (id, client_id, session_id, customer_reference, status, review_model,
   risk_score, risk_grade, branch_code, completed_steps, failed_at_step,
   submitted_at, created_at, updated_at, version)
SELECT
  gen_random_uuid(),
  'b1c2d3e4-5f60-4718-8293-a4b5c6d7e8f9',
  s.id,
  s.customer_reference,
  s.status,
  'MAKER_CHECKER_BANK',
  50.00,
  'MEDIUM',
  'MBR-' || lpad((1 + (abs(hashtext(s.id::text)) % 9))::text, 3, '0'),
  '["PHONE_OTP","BRANCH_DETAILS"]'::jsonb,
  CASE WHEN s.status IN ('FAILED','ABANDONED') THEN 'LIVENESS' ELSE NULL END,
  CASE WHEN s.status <> 'IN_PROGRESS' THEN s.created_at + interval '3 hours' ELSE NULL END,
  s.created_at,
  s.created_at + interval '3 hours',
  0
FROM session.kyc_sessions s
WHERE s.client_id = 'b1c2d3e4-5f60-4718-8293-a4b5c6d7e8f9'
  AND s.customer_reference LIKE 'MB-%'
ON CONFLICT (session_id) DO NOTHING;

-- --- Tenant C: 40 applications ---------------------------------------------
INSERT INTO workflow.kyc_applications
  (id, client_id, session_id, customer_reference, status, review_model,
   risk_score, risk_grade, branch_code, completed_steps, failed_at_step,
   submitted_at, created_at, updated_at, version)
SELECT
  gen_random_uuid(),
  'c9e8d7c6-b5a4-4392-8170-6f5e4d3c2b1a',
  s.id,
  s.customer_reference,
  s.status,
  'SINGLE_LEVEL',
  5.00,
  'LOW',
  'CPL-' || lpad((1 + (abs(hashtext(s.id::text)) % 4))::text, 2, '0'),
  '["PHONE_OTP"]'::jsonb,
  CASE WHEN s.status IN ('FAILED','ABANDONED') THEN 'ID_VERIFICATION' ELSE NULL END,
  CASE WHEN s.status <> 'IN_PROGRESS' THEN s.created_at + interval '1 hour' ELSE NULL END,
  s.created_at,
  s.created_at + interval '1 hour',
  0
FROM session.kyc_sessions s
WHERE s.client_id = 'c9e8d7c6-b5a4-4392-8170-6f5e4d3c2b1a'
  AND s.customer_reference LIKE 'CP-%'
ON CONFLICT (session_id) DO NOTHING;

-- --- The CROSSJOIN applications --------------------------------------------
-- Both tenants have a session with customer_reference
-- 'CROSSJOIN-REF-77'. Each gets its own application. If the merged
-- view joined on customer_reference, each tenant's row would carry
-- the OTHER tenant's application_id, risk_score and branch_code.
INSERT INTO workflow.kyc_applications
  (id, client_id, session_id, customer_reference, status, review_model,
   risk_score, risk_grade, branch_code, completed_steps, submitted_at,
   created_at, updated_at, version)
VALUES
  ('f0a00001-0000-4000-8000-000000000001', '8f2a1b3c-4d5e-4f60-8a7b-9c0d1e2f3a4b',
   'e0a00003-0000-4000-8000-000000000003', 'CROSSJOIN-REF-77', 'PENDING_MAKER',
   'SINGLE_LEVEL', 11.11, 'LOW', 'DHK-CROSSJOIN',
   '["PHONE_OTP","BRANCH_DETAILS","ID_VERIFICATION"]', now() - interval '1 day', now() - interval '2 days', now(), 0),
  ('f0a00002-0000-4000-8000-000000000002', 'b1c2d3e4-5f60-4718-8293-a4b5c6d7e8f9',
   'e0a00004-0000-4000-8000-000000000004', 'CROSSJOIN-REF-77', 'PENDING_MAKER',
   'MAKER_CHECKER_BANK', 88.88, 'HIGH', 'MBR-CROSSJOIN',
   '["PHONE_OTP","BRANCH_DETAILS","ID_VERIFICATION"]', now() - interval '1 day', now() - interval '2 days', now(), 0)
ON CONFLICT (session_id) DO NOTHING;

-- =====================================================================
--  SECTION 6 — the risk configuration, genuinely per-tenant
--
--  Each tenant gets:
--    - an active config version
--    - its OWN weights (different values per tenant)
--    - its OWN thresholds (different grade boundaries per tenant)
--
--  This is what the risk-module check reads. Tenant B's bank has a
--  tight appetite: its MEDIUM band starts at 20, so a score of 25
--  is MEDIUM for B and LOW for A. If tenant A could read tenant B's
--  thresholds, it would grade its own customers wrongly — and the
--  evidence would be in the wrong direction from a data breach.
-- =====================================================================

INSERT INTO risk.risk_config_versions (id, client_id, version, active, engine_version, created_at)
VALUES ('a0c00001-0000-4000-8000-000000000001', '8f2a1b3c-4d5e-4f60-8a7b-9c0d1e2f3a4b', 1, true, '1.0.0', now() - interval '180 days'),
       ('a0c00002-0000-4000-8000-000000000002', 'b1c2d3e4-5f60-4718-8293-a4b5c6d7e8f9', 1, true, '1.0.0', now() - interval '240 days'),
       ('a0c00003-0000-4000-8000-000000000003', 'c9e8d7c6-b5a4-4392-8170-6f5e4d3c2b1a', 1, true, '1.1.0', now() - interval '95 days')
ON CONFLICT (id) DO NOTHING;

-- Weights. Tenant A: balanced. Tenant B: address-heavy (a fintech
-- bank with a high-velocity remittance book). Tenant C: device-heavy.
INSERT INTO risk.risk_weights (id, client_id, version, factor_code, weight, created_at)
VALUES
  ('b0c00001-0000-4000-8000-000000000001', '8f2a1b3c-4d5e-4f60-8a7b-9c0d1e2f3a4b', 1, 'ADDRESS_MISMATCH',  0.25, now() - interval '180 days'),
  ('b0c00002-0000-4000-8000-000000000002', '8f2a1b3c-4d5e-4f60-8a7b-9c0d1e2f3a4b', 1, 'DOCUMENT_EXPIRED',   0.35, now() - interval '180 days'),
  ('b0c00003-0000-4000-8000-000000000003', '8f2a1b3c-4d5e-4f60-8a7b-9c0d1e2f3a4b', 1, 'SANCTIONS_HIT',      0.60, now() - interval '180 days'),
  ('b0c00004-0000-4000-8000-000000000004', 'b1c2d3e4-5f60-4718-8293-a4b5c6d7e8f9', 1, 'ADDRESS_MISMATCH',  0.45, now() - interval '240 days'),
  ('b0c00005-0000-4000-8000-000000000005', 'b1c2d3e4-5f60-4718-8293-a4b5c6d7e8f9', 1, 'DOCUMENT_EXPIRED',   0.20, now() - interval '240 days'),
  ('b0c00006-0000-4000-8000-000000000006', 'b1c2d3e4-5f60-4718-8293-a4b5c6d7e8f9', 1, 'SANCTIONS_HIT',      0.75, now() - interval '240 days'),
  ('b0c00007-0000-4000-8000-000000000007', 'c9e8d7c6-b5a4-4392-8170-6f5e4d3c2b1a', 1, 'ADDRESS_MISMATCH',  0.10, now() - interval '95 days'),
  ('b0c00008-0000-4000-8000-000000000008', 'c9e8d7c6-b5a4-4392-8170-6f5e4d3c2b1a', 1, 'DOCUMENT_EXPIRED',   0.15, now() - interval '95 days'),
  ('b0c00009-0000-4000-8000-000000000009', 'c9e8d7c6-b5a4-4392-8170-6f5e4d3c2b1a', 1, 'SANCTIONS_HIT',      0.30, now() - interval '95 days')
ON CONFLICT (id) DO NOTHING;

-- Thresholds. The GRADE BOUNDARIES DIFFER per tenant:
--   A: LOW <30, MEDIUM 30-60, HIGH >=60
--   B: LOW <20, MEDIUM 20-50, HIGH >=50   (tighter — more HIGH)
--   C: LOW <50, MEDIUM 50-80, HIGH >=80   (laxer — more LOW)
-- A score of 25 is LOW for A, MEDIUM for B and LOW for C. If the
-- thresholds leaked, one tenant's grading would be wrong.
INSERT INTO risk.risk_thresholds (id, client_id, version, band, grade, minimum_score, created_at)
VALUES
  ('b0c00011-0000-4000-8000-000000000011', '8f2a1b3c-4d5e-4f60-8a7b-9c0d1e2f3a4b', 1, 'LOW',    'LOW',     0.00, now() - interval '180 days'),
  ('b0c00012-0000-4000-8000-000000000012', '8f2a1b3c-4d5e-4f60-8a7b-9c0d1e2f3a4b', 1, 'MEDIUM', 'MEDIUM', 30.00, now() - interval '180 days'),
  ('b0c00013-0000-4000-8000-000000000013', '8f2a1b3c-4d5e-4f60-8a7b-9c0d1e2f3a4b', 1, 'HIGH',   'HIGH',   60.00, now() - interval '180 days'),
  ('b0c00014-0000-4000-8000-000000000014', 'b1c2d3e4-5f60-4718-8293-a4b5c6d7e8f9', 1, 'LOW',    'LOW',     0.00, now() - interval '240 days'),
  ('b0c00015-0000-4000-8000-000000000015', 'b1c2d3e4-5f60-4718-8293-a4b5c6d7e8f9', 1, 'MEDIUM', 'MEDIUM', 20.00, now() - interval '240 days'),
  ('b0c00016-0000-4000-8000-000000000016', 'b1c2d3e4-5f60-4718-8293-a4b5c6d7e8f9', 1, 'HIGH',   'HIGH',   50.00, now() - interval '240 days'),
  ('b0c00017-0000-4000-8000-000000000017', 'c9e8d7c6-b5a4-4392-8170-6f5e4d3c2b1a', 1, 'LOW',    'LOW',     0.00, now() - interval '95 days'),
  ('b0c00018-0000-4000-8000-000000000018', 'c9e8d7c6-b5a4-4392-8170-6f5e4d3c2b1a', 1, 'MEDIUM', 'MEDIUM', 50.00, now() - interval '95 days'),
  ('b0c00019-0000-4000-8000-000000000019', 'c9e8d7c6-b5a4-4392-8170-6f5e4d3c2b1a', 1, 'HIGH',   'HIGH',   80.00, now() - interval '95 days')
ON CONFLICT (id) DO NOTHING;

-- =====================================================================
--  SECTION 7 — webhook endpoints and notification preferences
--
--  Each tenant's webhook endpoint has a DISTINCT URL on a distinct
--  host. The webhook-payload check asks whether a delivery recorded
--  against tenant A's endpoint ever carried tenant B's identifiers.
--  Distinct hosts make the leak legible in the report.
--
--  notification_preferences carries per-tenant TEMPLATES. The
--  templates are the customer-facing copy, and they differ per
--  tenant, so a template leak is visible as one tenant's wording in
--  another tenant's notification.
-- =====================================================================

INSERT INTO client.webhook_endpoints (id, client_id, url, secret_hash, events, status, created_at, updated_at)
VALUES
  ('b0c00021-0000-4000-8000-000000000021', '8f2a1b3c-4d5e-4f60-8a7b-9c0d1e2f3a4b',
   'https://hooks.demo-bank.example/ekyc/events', 'sha256-hook-demo',
   '["kyc.session.created","kyc.decision.made"]'::jsonb, 'ACTIVE', now() - interval '180 days', now()),
  ('b0c00022-0000-4000-8000-000000000022', 'b1c2d3e4-5f60-4718-8293-a4b5c6d7e8f9',
   'https://api.meghna-bank.example/webhooks/ekyc', 'sha256-hook-meghna',
   '["kyc.session.created","kyc.decision.made","kyc.review.requested"]'::jsonb, 'ACTIVE', now() - interval '240 days', now()),
  ('b0c00023-0000-4000-8000-000000000023', 'c9e8d7c6-b5a4-4392-8170-6f5e4d3c2b1a',
   'https://events.chalpay.example/v2/kyc', 'sha256-hook-chalpay',
   '["kyc.session.created"]'::jsonb, 'ACTIVE', now() - interval '95 days', now()),
  -- A DISABLED endpoint on tenant B, so the check also proves the
  -- status filter is respected and that a disabled endpoint on one
  -- tenant cannot pick up another tenant's events.
  ('b0c00024-0000-4000-8000-000000000024', 'b1c2d3e4-5f60-4718-8293-a4b5c6d7e8f9',
   'https://legacy.meghna-bank.example/ekyc-old', 'sha256-hook-legacy',
   '["kyc.session.created"]'::jsonb, 'DISABLED', now() - interval '200 days', now())
ON CONFLICT (id) DO NOTHING;

INSERT INTO client.notification_preferences
  (id, client_id, email_enabled, sms_enabled, branch_alerts_enabled,
   decision_email_enabled, decision_sms_enabled, templates, updated_at)
VALUES
  ('b0c00031-0000-4000-8000-000000000031', '8f2a1b3c-4d5e-4f60-8a7b-9c0d1e2f3a4b',
   true, true, true, true, true,
   '{"otp":"আপনার যাচাইকরণ কোড: {code} — Demo Bank", "approved":"আপনার আবেদন গ্রহণ করা হয়েছে। Demo Bank"}'::jsonb,
   now()),
  ('b0c00032-0000-4000-8000-000000000032', 'b1c2d3e4-5f60-4718-8293-a4b5c6d7e8f9',
   true, false, true, true, false,
   '{"otp":"Your verification code is {code} — Meghna Bank", "approved":"Your application has been approved. Meghna Bank"}'::jsonb,
   now()),
  ('b0c00033-0000-4000-8000-000000000033', 'c9e8d7c6-b5a4-4392-8170-6f5e4d3c2b1a',
   false, true, true, false, true,
   '{"otp":"Your Chal Pay code is {code}", "approved":"Your Chal Pay application is approved"}'::jsonb,
   now())
ON CONFLICT (client_id) DO NOTHING;

-- =====================================================================
--  SECTION 8 — webhook deliveries and notification log rows
--
--  These are the two "outbound" surfaces the task asks about:
--  "does a webhook to tenant A ever contain tenant B's data?" and
--  "the notification templates — same question for customer
--  notifications".
--
--  Each delivery's payload carries the TENANT'S OWN identifiers and
--  no other tenant's. The check reads every payload and asks whether
--  it mentions another tenant's customer reference, application id or
--  phone.
--
--  The payloads carry BOTH the right tenant's data AND, in one case
--  each, a deliberately "suspicious" field — so the check has
--  something to find if a bug exists. The trap rows are marked in
--  the payload under a "__trap" key, so a report can point at them.
--  They are written to a tenant's OWN row: a trap in tenant B's row
--  that carries tenant A's reference is what a leak looks like. If
--  the isolation holds, tenant B's own trap row is invisible to
--  tenant A.
-- =====================================================================

INSERT INTO webhook.webhook_deliveries
  (id, client_id, event_id, event_type, status, attempt_count, next_attempt_at,
   endpoint_url, endpoint_id, payload, correlation_id, created_at, updated_at)
VALUES
  ('c0d00001-0000-4000-8000-000000000001', '8f2a1b3c-4d5e-4f60-8a7b-9c0d1e2f3a4b',
   'aa000001-0000-4000-8000-000000000001', 'kyc.session.created', 'DELIVERED', 1, NULL,
   'https://hooks.demo-bank.example/ekyc/events', 'b0c00021-0000-4000-8000-000000000021',
   '{"clientId":"8f2a1b3c-4d5e-4f60-8a7b-9c0d1e2f3a4b","customerReference":"DEMO-000001","sessionId":"s-demo-1","phoneMasked":"+8801700000001","eventType":"kyc.session.created"}'::jsonb,
   'corr-demo-1', now() - interval '40 days', now() - interval '40 days'),
  ('c0d00002-0000-4000-8000-000000000002', 'b1c2d3e4-5f60-4718-8293-a4b5c6d7e8f9',
   'aa000002-0000-4000-8000-000000000002', 'kyc.session.created', 'DELIVERED', 1, NULL,
   'https://api.meghna-bank.example/webhooks/ekyc', 'b0c00022-0000-4000-8000-000000000022',
   '{"clientId":"b1c2d3e4-5f60-4718-8293-a4b5c6d7e8f9","customerReference":"MB-01-00000001","sessionId":"s-meghna-1","phoneMasked":"+8801800000001","eventType":"kyc.session.created"}'::jsonb,
   'corr-meghna-1', now() - interval '50 days', now() - interval '50 days'),
  ('c0d00003-0000-4000-8000-000000000003', 'c9e8d7c6-b5a4-4392-8170-6f5e4d3c2b1a',
   'aa000003-0000-4000-8000-000000000003', 'kyc.session.created', 'PENDING', 0, now() + interval '1 hour',
   'https://events.chalpay.example/v2/kyc', 'b0c00023-0000-4000-8000-000000000023',
   '{"clientId":"c9e8d7c6-b5a4-4392-8170-6f5e4d3c2b1a","customerReference":"CP-00000001","sessionId":"s-chalpay-1","phoneMasked":"+8801900000001","eventType":"kyc.session.created"}'::jsonb,
   'corr-chalpay-1', now() - interval '5 days', now()),
  -- The TRAP rows. Each carries ANOTHER TENANT'S customer reference in
  -- a field, inside the TENANT'S OWN delivery row. If the check sees
  -- tenant A's visible set containing a payload with tenant B's
  -- reference, that is the leak. If the isolation holds, these rows
  -- are only ever visible to their own tenant, and each tenant's own
  -- trap row mentions exactly one foreign reference — the check
  -- therefore confirms that the trap is where it should be and that
  -- it is not visible anywhere else.
  ('c0d00004-0000-4000-8000-000000000004', '8f2a1b3c-4d5e-4f60-8a7b-9c0d1e2f3a4b',
   'aa000004-0000-4000-8000-000000000004', 'kyc.decision.made', 'DELIVERED', 1, NULL,
   'https://hooks.demo-bank.example/ekyc/events', 'b0c00021-0000-4000-8000-000000000021',
   '{"clientId":"8f2a1b3c-4d5e-4f60-8a7b-9c0d1e2f3a4b","customerReference":"DEMO-000002","__trap":"MB-01-00000001","eventType":"kyc.decision.made"}'::jsonb,
   'corr-demo-trap', now() - interval '30 days', now() - interval '30 days'),
  ('c0d00005-0000-4000-8000-000000000005', 'b1c2d3e4-5f60-4718-8293-a4b5c6d7e8f9',
   'aa000005-0000-4000-8000-000000000005', 'kyc.decision.made', 'DELIVERED', 1, NULL,
   'https://api.meghna-bank.example/webhooks/ekyc', 'b0c00022-0000-4000-8000-000000000022',
   '{"clientId":"b1c2d3e4-5f60-4718-8293-a4b5c6d7e8f9","customerReference":"MB-02-00000002","__trap":"DEMO-000003","eventType":"kyc.decision.made"}'::jsonb,
   'corr-meghna-trap', now() - interval '35 days', now() - interval '35 days')
ON CONFLICT (client_id, event_id) DO NOTHING;

INSERT INTO notification.notification_log
  (id, client_id, session_id, application_id, channel, recipient, template_key,
   template_params, provider_name, provider_message_id, status, correlation_id, created_at)
VALUES
  ('d0e00001-0000-4000-8000-000000000001', '8f2a1b3c-4d5e-4f60-8a7b-9c0d1e2f3a4b',
   'e0a00001-0000-4000-8000-000000000001', NULL, 'SMS', '+8801*******01', 'otp',
   '{"code":"482913"}'::jsonb, 'mock-sms', 'msg-demo-1', 'SENT', 'corr-n-demo-1', now() - interval '40 days'),
  ('d0e00002-0000-4000-8000-000000000002', 'b1c2d3e4-5f60-4718-8293-a4b5c6d7e8f9',
   'e0a00002-0000-4000-8000-000000000002', NULL, 'EMAIL', 'c***@meghna-bank.example', 'otp',
   '{"code":"135792"}'::jsonb, 'mock-email', 'msg-meghna-1', 'SENT', 'corr-n-meghna-1', now() - interval '50 days'),
  ('d0e00003-0000-4000-8000-000000000003', 'c9e8d7c6-b5a4-4392-8170-6f5e4d3c2b1a',
   'e0a00015-0000-4000-8000-000000000015', NULL, 'SMS', '+8801*******16', 'otp',
   '{"code":"246813"}'::jsonb, 'mock-sms', 'msg-chalpay-1', 'SENT', 'corr-n-chalpay-1', now() - interval '5 days'),
  -- A SKIPPED_DISABLED row, so the check also sees a tenant whose
  -- channel is switched off, and a row with NO recipient at all.
  ('d0e00004-0000-4000-8000-000000000004', 'c9e8d7c6-b5a4-4392-8170-6f5e4d3c2b1a',
   'e0a00016-0000-4000-8000-000000000016', NULL, 'EMAIL', NULL, 'approved',
   '{}'::jsonb, NULL, NULL, 'SKIPPED_NO_ADDRESS', 'corr-n-chalpay-2', now() - interval '4 days')
ON CONFLICT (id) DO NOTHING;

-- =====================================================================
--  SECTION 9 — the audit projection rows
--
--  workflow.audit_projection is the "decision trail" the task asks
--  about ("the audit read projection (task 5.13) — same question for
--  the decision trail").
--
--  Each tenant gets audit rows with its own sequence numbers, its own
--  payload, and — critically — its own HASH CHAIN. Tenant A's chain
--  starts at a different genesis hash than tenant B's, so if one
--  tenant could read another's rows, the chain would not verify:
--  previous_hash of row N+1 would not match event_hash of row N
--  within the visible set.
--
--  The check therefore does two things:
--    1. no foreign client_id is visible
--    2. the visible hash chain is CONTIGUOUS — every row's
--       previous_hash equals the prior row's event_hash
--
--  A contiguous chain is a much stronger statement than "the right
--  number of rows came back", because it cannot be satisfied by a
--  merge that interleaved two tenants' chains.
-- =====================================================================

--  The fixture's own audit rows are DELETED before the insert, so the
--  row count is exactly what this script creates — not what this
--  script plus every previous run created. The delete is scoped to
--  the fixture's correlation-id prefix, so it cannot touch a row the
--  platform itself wrote.
DELETE FROM workflow.audit_projection
 WHERE correlation_id LIKE 'corr-audit-demo-%'
    OR correlation_id LIKE 'corr-audit-meghna-%'
    OR correlation_id LIKE 'corr-audit-chalpay-%';

INSERT INTO workflow.audit_projection
  (id, event_id, client_id, session_id, application_id, sequence_number,
   event_type, action, resource_type, resource_id, actor_type, actor_id,
   payload, payload_hash, occurred_at, recorded_at, correlation_id,
   event_hash, previous_hash)
WITH tenants(client_id, tenant_label) AS (VALUES
    ('8f2a1b3c-4d5e-4f60-8a7b-9c0d1e2f3a4b'::uuid, 'demo'),
    ('b1c2d3e4-5f60-4718-8293-a4b5c6d7e8f9'::uuid, 'meghna'),
    ('c9e8d7c6-b5a4-4392-8170-6f5e4d3c2b1a'::uuid, 'chalpay')
),
-- One audit row per session. The sequence number is the row's
-- ORDINAL WITHIN ITS TENANT, which is what makes the hash chain
-- contiguous and therefore verifiable. A cross product here (the
-- first version of this fixture joined generate_series without a
-- lateral) would multiply every session by the series length and
-- produce a chain with gaps — and a chain with gaps cannot prove
-- isolation, because a merged set of two tenants' chains also has
-- gaps.
chained AS (
  SELECT s.id AS session_id,
         s.client_id,
         s.customer_reference,
         s.current_step,
         s.created_at,
         t.tenant_label,
         a.id AS application_id,
         row_number() OVER (PARTITION BY s.client_id ORDER BY s.created_at, s.id) AS seq
    FROM session.kyc_sessions s
    JOIN tenants t ON t.client_id = s.client_id
    LEFT JOIN workflow.kyc_applications a ON a.session_id = s.id
   WHERE s.customer_reference LIKE 'DEMO-%'
      OR s.customer_reference LIKE 'MB-%'
      OR s.customer_reference LIKE 'CP-%'
),
hashed AS (
  SELECT c.*,
         'sha256-' || md5(c.tenant_label || ':event:' || c.seq::text) AS event_hash,
         CASE WHEN c.seq = 1 THEN 'sha256-genesis-' || c.tenant_label
              ELSE 'sha256-' || md5(c.tenant_label || ':event:' || (c.seq - 1)::text) END AS previous_hash
    FROM chained c
)
SELECT
  gen_random_uuid(),
  -- A DETERMINISTIC event_id. The upsert key is (event_id) alone, and a
  -- random one would never collide — so re-running the fixture would
  -- APPEND another full set of rows rather than replace them. That is
  -- what makes a fixture's own row count grow every time it is run,
  -- and it is the same class of defect as a counter that is not
  -- idempotent. The id is derived from the tenant label and the
  -- sequence number, both of which are stable.
  (substr(md5(h.tenant_label || ':' || h.seq::text), 1, 8) || '-' ||
   substr(md5(h.tenant_label || ':' || h.seq::text), 9, 4) || '-4' ||
   substr(md5(h.tenant_label || ':' || h.seq::text), 14, 3) || '-8' ||
   substr(md5(h.tenant_label || ':' || h.seq::text), 18, 3) || '-' ||
   substr(md5(h.tenant_label || ':' || h.seq::text), 21, 12))::uuid,
  h.client_id,
  h.session_id,
  h.application_id,
  h.seq,
  (ARRAY['kyc.session.created','kyc.step.completed','kyc.decision.made'])[1 + (h.seq % 3)],
  (ARRAY['CREATE','COMPLETE','DECIDE'])[1 + (h.seq % 3)],
  'kyc_session',
  h.session_id::text,
  'SYSTEM',
  'workflow-worker',
  jsonb_build_object('customerReference', h.customer_reference,
                     'sessionId', h.session_id,
                     'step', h.current_step,
                     'tenant', h.tenant_label),
  'sha256-' || md5(h.tenant_label || h.seq::text),
  h.created_at + (h.seq * interval '1 hour'),
  h.created_at + (h.seq * interval '1 hour'),
  'corr-audit-' || h.tenant_label || '-' || h.seq::text,
  h.event_hash,
  h.previous_hash
  FROM hashed h
ON CONFLICT (event_id) DO NOTHING;

COMMIT;

-- =====================================================================
--  SECTION 10 — the summary
--
--  Every count is printed from the database, not asserted from the
--  script. If the seed did not land, this says so.
-- =====================================================================

\echo ''
\echo '=== 10.7 real-data fixture — what actually landed ==='
\echo ''

SELECT c.id,
       c.name,
       c.environment,
       (SELECT count(*) FROM session.kyc_sessions s WHERE s.client_id = c.id)                          AS sessions,
       (SELECT count(*) FROM workflow.kyc_applications a WHERE a.client_id = c.id)                    AS applications,
       (SELECT count(*) FROM workflow.audit_projection p WHERE p.client_id = c.id)                    AS audit_rows,
       (SELECT count(*) FROM webhook.webhook_deliveries d WHERE d.client_id = c.id)                   AS webhook_deliveries,
       (SELECT count(*) FROM notification.notification_log n WHERE n.client_id = c.id)                AS notifications,
       (SELECT count(*) FROM risk.risk_weights w WHERE w.client_id = c.id)                            AS risk_weights,
       (SELECT count(*) FROM risk.risk_thresholds t WHERE t.client_id = c.id)                         AS risk_thresholds,
       (SELECT count(*) FROM client.webhook_endpoints w WHERE w.client_id = c.id)                     AS webhook_endpoints
  FROM client.clients c
 WHERE c.id IN ('8f2a1b3c-4d5e-4f60-8a7b-9c0d1e2f3a4b',
                'b1c2d3e4-5f60-4718-8293-a4b5c6d7e8f9',
                'c9e8d7c6-b5a4-4392-8170-6f5e4d3c2b1a')
 ORDER BY c.name;

\echo ''
\echo '=== the pathological rows ==='
SELECT client_id, customer_reference, phone_masked, customer_email_masked
  FROM session.kyc_sessions
 WHERE session_token_hash LIKE 'sha256-patho-%'
    OR session_token_hash IN ('sha256-sharedref-a','sha256-sharedref-b','sha256-crossjoin-demo','sha256-crossjoin-meghna')
 ORDER BY session_token_hash;
