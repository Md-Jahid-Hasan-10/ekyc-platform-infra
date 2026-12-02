-- ---------------------------------------------------------------------------
-- init/02-worker-roles.sql
--
-- THE WORKER'S OWN ROLES — the two that are NOT schema owners.
--
-- WHY THIS FILE EXISTS
--
-- init/01-schemas.sql (task 1.2) creates the 14 schema-owner roles, one per
-- schema, each with USAGE on only its own schema:
--
--   ekyc_auth_app  ekyc_client_app  ekyc_session_app  ekyc_workflow_app
--   ekyc_document_app  ekyc_ocr_app  ekyc_face_app  ekyc_screening_app
--   ekyc_risk_app  ekyc_notification_app  ekyc_webhook_app  ekyc_audit_app
--   ekyc_branch_app  ekyc_shared_app
--
-- The worker needs TWO MORE roles, and neither of them owns a schema:
--
--   ekyc_shared_publisher  SELECT, UPDATE on shared.outbox
--   ekyc_audit_consumer    SELECT, INSERT on audit.audit_events
--                           SELECT, INSERT on shared.consumer_dedup
--
-- They are separate from the schema-owner roles because they hold DIFFERENT
-- powers, and a role's powers are the module boundary in this system.
--
-- WHY THIS IS A SEPARATE FILE AND NOT PART OF 01-schemas.sql
--
-- Because 01-schemas.sql is task 1.2, which is Jahid's. This file touches
-- nothing of his: it does not create, alter or grant anything on any of the 14
-- schemas, and it does not define any of the 14 owner roles. It creates two
-- roles of the worker's own and grants them USAGE on the schemas they need.
-- If task 1.2 grows, this file does not have to change.
--
-- FILE ORDER MATTERS. Postgres runs /docker-entrypoint-initdb.d in lexical
-- filename order on first boot of an empty data directory. So:
--
--   01-schemas.sql        creates the schemas (Jahid's task 1.2)
--   02-worker-roles.sql   THIS file — grants USAGE on those schemas
--
-- This file therefore REQUIRES 01-schemas.sql to have run first. If the
-- schemas do not exist, the GRANT fails and Postgres refuses to initialise.
-- That is the correct failure: a loud one at boot, not a silent one later.
--
-- WHY NO TABLE GRANTS HERE
--
-- A GRANT on a table that does not exist yet FAILS. At the time this file
-- runs, no Flyway migration has run — the API's migrations (which create
-- shared.outbox and shared.consumer_dedup) and the worker's own migrations
-- (which create audit.audit_events) all run LATER, when the deployables
-- start. So the table-level grants live in the migrations, next to the table
-- they grant on, which is also where the policy lives.
--
-- That split is not a workaround, it is the reason the grants cannot drift
-- from the tables:
--
--   shared.outbox           UPDATE  -> ekyc-api   shared/V1__create_outbox.sql
--   shared.consumer_dedup   INSERT  -> ekyc-api   shared/V3__create_consumer_dedup.sql
--   audit.audit_events      INSERT  -> ekyc-worker audit/V1__create_audit_events.sql
--
-- The `shared` schema's DDL is Jahid's (decision D8, hand-off H4a). The
-- `audit` schema's DDL is the worker's (task 5.7). Each table is granted in
-- the migration that creates it, by whoever owns that schema.
--
-- THE ROLE NAMES ARE NOT OPTIONAL. The worker reads them from
-- application.yml (EKYC_DB_USER_SHARED_PUBLISHER, EKYC_DB_USER_AUDIT_CONSUMER).
-- If a name here and a name there disagree, the worker's pool cannot
-- authenticate, and the worker fails at startup with a password error — which
-- is at least loud.
--
-- EVERY ROLE IS NOSUPERUSER NOBYPASSRLS. A role that could bypass RLS would
-- defeat the entire tenant-isolation design, and the whole point of the
-- per-schema roles is that a grant says "you may touch this table" while the
-- policy says "you may touch only YOUR tenant's rows in it". Both are needed.
-- ---------------------------------------------------------------------------

-- ---------------------------------------------------------------------------
-- ekyc_shared_publisher — the outbox's publisher side (worker task 5.3).
--
-- The shared schema has two writers with DIFFERENT powers:
--
--   ekyc_shared_app       INSERT, SELECT  -- the OutboxWriter (task 5.2)
--   ekyc_shared_publisher SELECT, UPDATE  -- the poller and publisher (5.3)
--
-- The publisher needs UPDATE because it stamps published_at, sets
-- locked_until, counts attempts and records last_error.
--
-- The writer must NOT have that power. A role that could UPDATE or DELETE
-- outbox rows could rewrite or erase the record of an event that was pending
-- — and a deleted outbox row is a deleted event, with no trace that it was
-- ever queued. The event would simply never be published, and nothing would
-- report it.
--
-- NO DELETE and NO DDL for either role. The publisher does not own the
-- schema, and it never deletes a row.
--
-- NOTE — a decision to reconcile with the API's owner.
--
-- The API's shared/V1__create_outbox.sql currently grants the UPDATE
-- privilege to ekyc_shared_owner, on the reasoning that "the publisher is
-- ekyc_shared_owner, not a third role". That premise does not hold:
-- MASTER.md task 5.3 puts the OutboxPoller and the OutboxPublisher in
-- ekyc-worker, and the API has no publisher at all. The worker is the
-- only deployable that publishes the outbox.
--
-- So the table-level grant that completes this role's powers,
--
--     GRANT SELECT, UPDATE ON shared.outbox TO ekyc_shared_publisher;
--
-- belongs in the API's shared/V1__create_outbox.sql — `shared`'s DDL is
-- the API's (decision D8, hand-off H4a). It is NOT here, because a GRANT
-- on a table that does not exist yet fails, and the table is created by
-- the API's migration, later, when the API starts.
--
-- Until that grant lands the worker's publisher pool gets
-- "permission denied for table outbox" and NO event is ever published.
-- That is a known, open hand-off — tracked as H4a — not a silent gap.
-- ---------------------------------------------------------------------------
DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'ekyc_shared_publisher') THEN
    CREATE ROLE ekyc_shared_publisher LOGIN PASSWORD 'ekyc_local_dev'
      NOSUPERUSER NOCREATEDB NOCREATEROLE NOBYPASSRLS;
  END IF;
END $$;

GRANT USAGE ON SCHEMA shared TO ekyc_shared_publisher;

-- ---------------------------------------------------------------------------
-- ekyc_audit_consumer — the audit consumer's role (worker task 5.8).
--
-- It is a SEPARATE role from ekyc_audit_app, and the reason is a pairing
-- requirement, not a preference.
--
-- The audit consumer writes to TWO schemas: `audit` (the audit rows) and
-- `shared` (the dedup table). Those two writes must COMMIT TOGETHER. If the
-- dedup row committed first and the audit write then failed, the event would
-- be marked as processed while its audit row did not exist. The retry would
-- arrive, the dedup service would report "already seen", and the audit row
-- would never be written. The event would be lost, and nothing would report
-- it.
--
-- One Postgres connection CAN span both schemas: a transaction is
-- per-connection, and schemas are separated by grants rather than by
-- connections. But one Spring transaction CANNOT span two DataSources —
-- each DataSourceTransactionManager commits and rolls back its own
-- connection independently. So the two writes must share ONE pool, and that
-- pool authenticates as ONE role holding rights on both schemas.
--
-- The rights are narrow:
--
--   ekyc_audit_app        audit only            SELECT, INSERT on audit_events
--   ekyc_shared_app      shared only           INSERT, SELECT on outbox + dedup
--   ekyc_audit_consumer  BOTH audit and shared SELECT, INSERT on both tables
--
-- NO UPDATE, NO DELETE, no DDL. The role owns neither schema. The audit
-- table stays append-only, so nobody who can reach it through this pool can
-- rewrite history — which is the entire point of the tamper-evidence design
-- (decision D20).
--
-- This role spans two schemas, and that IS an exception to the "one schema,
-- one role" invariant. It is deliberate and it is narrow: the two schemas it
-- spans are the two whose writes must be atomic with each other, and the
-- powers it holds on them are the minimum that pairing requires.
-- ---------------------------------------------------------------------------
DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'ekyc_audit_consumer') THEN
    CREATE ROLE ekyc_audit_consumer LOGIN PASSWORD 'ekyc_local_dev'
      NOSUPERUSER NOCREATEDB NOCREATEROLE NOBYPASSRLS;
  END IF;
END $$;

GRANT USAGE ON SCHEMA audit  TO ekyc_audit_consumer;
GRANT USAGE ON SCHEMA shared TO ekyc_audit_consumer;

-- ---------------------------------------------------------------------------
-- Verify. Do not report success without re-reading the database — a script
-- that says "created 2 roles" while the database has 1 is worse than one
-- that fails.
--
-- Every role must be NOSUPERUSER and NOBYPASSRLS. A role that could bypass
-- RLS would defeat the tenant isolation this whole design rests on.
-- ---------------------------------------------------------------------------
DO $$
DECLARE
  missing text;
BEGIN
  SELECT string_agg(expected.rolname, ', ')
    INTO missing
    FROM (VALUES ('ekyc_shared_publisher'), ('ekyc_audit_consumer')) AS expected(rolname)
   WHERE NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = expected.rolname);

  IF missing IS NOT NULL THEN
    RAISE EXCEPTION 'worker roles missing after init: %', missing;
  END IF;

  SELECT string_agg(rolname || ' (' || rolsuper || '/' || rolbypassrls || ')', ', ')
    INTO missing
    FROM pg_roles
   WHERE rolname IN ('ekyc_shared_publisher', 'ekyc_audit_consumer')
     AND (rolsuper OR rolbypassrls);

  IF missing IS NOT NULL THEN
    RAISE EXCEPTION 'worker roles must be NOSUPERUSER NOBYPASSRLS, but: %', missing;
  END IF;
END $$;

SELECT rolname,
       rolsuper AS superuser,
       rolbypassrls AS bypassrls,
       rolcanlogin AS can_login
  FROM pg_roles
 WHERE rolname IN ('ekyc_shared_publisher', 'ekyc_audit_consumer')
 ORDER BY rolname;
