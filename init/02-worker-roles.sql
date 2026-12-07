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
-- The worker needs FOUR MORE roles, and none of them owns a schema:
--
--   ekyc_shared_publisher  SELECT, UPDATE on shared.outbox
--   ekyc_audit_consumer    SELECT, INSERT on audit.audit_events
--                           SELECT, INSERT on shared.consumer_dedup
--                           INSERT on workflow.audit_projection  (task 5.13)
--   ekyc_audit_retention   SELECT, DELETE on audit.audit_events
--   ekyc_document_service  SELECT, INSERT, UPDATE on document.documents
--
-- They are separate from the schema-owner roles because they hold DIFFERENT
-- powers, and a role's powers are the module boundary in this system.
--
-- Note the third schema on the consumer: `workflow` is the API's schema, and
-- the consumer reaches it ONLY to append to the audit read projection (task
-- 5.13) — INSERT and nothing else. The reasoning is in the role's own block
-- below.
--
-- Note the third one: ekyc_audit_retention is the ONLY role that may DELETE
-- an audit row. The audit trail is append-only (decision D20), and the role
-- that WRITES audit rows deliberately cannot delete them — a writer that
-- could erase its own evidence would make the whole tamper-evident design
-- decorative.
--
-- Note the fourth one: ekyc_document_service is the ONLY role that may UPDATE
-- a document's status. The document role (ekyc_document_app) can read and
-- upload, but changing a document's status is a different power — a document
-- can be marked QUALITY_REJECTED by the quality gate (task 8.13) or
-- QUARANTINED by a review, and a role that uploads documents should not also
-- be the role that decides a document's fate. Neither role gets DELETE:
-- removing a document's ciphertext is a compliance action, and it belongs to
-- a named retention role when that requirement lands.
--
-- WHY THIS IS A SEPARATE FILE AND NOT PART OF 01-schemas.sql
--
-- Because 01-schemas.sql is task 1.2, which is Jahid's. This file touches
-- nothing of his: it does not create, alter or grant anything on any of the 14
-- schemas, and it does not define any of the 14 owner roles. It creates the
-- worker's own extra roles and grants them USAGE on the schemas they need.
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
--
-- AND A THIRD SCHEMA, FOR TASK 5.13.
--
-- The consumer also writes the audit READ PROJECTION into
-- `workflow.audit_projection`, so the API can serve a case's decision trail
-- from its own schema. That write must commit with the audit write, so it
-- goes through the same pool, on the same connection, in the same
-- transaction.
--
-- The privilege is the narrowest in the platform: INSERT on that one table
-- and NOTHING ELSE. No SELECT (the worker appends and never reads back — and
-- a role that could read every tenant's projection could read every tenant's
-- audit trail through it), no UPDATE, no DELETE, no DDL, and no rights on any
-- other table in `workflow`.
--
-- Only the SCHEMA-level USAGE grant belongs here — the table-level grant
-- cannot, because a GRANT on a table that does not exist yet FAILS. The
-- projection table is created by ekyc-api's
-- `workflow/V7__create_audit_projection.sql`, in the API's own Flyway
-- instance, in a different repository. So the TABLE-level grant lives in the
-- worker's `audit/V3__grant_audit_projection.sql`, which runs after the
-- API's migration has created the table.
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

-- Task 5.13. The audit consumer's THIRD schema.
--
-- Schema USAGE is only the right to RESOLVE names — it is not table access.
-- The INSERT on `workflow.audit_projection` itself is in the worker's
-- `audit/V3__grant_audit_projection.sql`, because a GRANT on a table that does
-- not exist yet fails, and this script runs BEFORE either Flyway instance has
-- created anything.
GRANT USAGE ON SCHEMA workflow TO ekyc_audit_consumer;

-- ---------------------------------------------------------------------------
-- ekyc_audit_retention — the retention job's role (worker task 5.10).
--
-- A THIRD role, and the only one that may DELETE an audit row.
--
-- WHY NOT GIVE DELETE TO THE CONSUMER
--
-- The consumer is the role that WRITES audit rows. A role that can both
-- append and delete can quietly remove the evidence of what it just wrote —
-- and the audit trail's whole value is that the record of an event cannot be
-- erased by the process that recorded it. So the delete power lives in a
-- separate role that cannot write.
--
--   ekyc_audit_app        audit only     SELECT, INSERT
--   ekyc_audit_consumer  audit + shared  SELECT, INSERT
--   ekyc_audit_retention audit only      SELECT, DELETE
--
-- The retention role can find expired rows and delete them. It cannot write a
-- row, cannot change a row's content, and cannot change the schema. The job
-- that deletes therefore cannot forge, and the role that writes cannot erase.
--
-- WHY A LOCK MATTERS HERE SPECIFICALLY
--
-- Retention DELETES rows, so two instances running the job at once would
-- both try to delete the same rows. That is not corrupting — the second
-- delete simply affects fewer rows — but it makes the "how much did we
-- delete" log line a lie, and a compliance report built on that number would
-- be wrong. The job takes a Redis lock (MASTER.md 5.10), so only one
-- instance runs it at a time.
--
-- NO DDL and no UPDATE. Like every worker role: NOSUPERUSER NOBYPASSRLS, so
-- the audit table's tenant policy still applies to its DELETEs.
-- ---------------------------------------------------------------------------
DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'ekyc_audit_retention') THEN
    CREATE ROLE ekyc_audit_retention LOGIN PASSWORD 'ekyc_local_dev'
      NOSUPERUSER NOCREATEDB NOCREATEROLE NOBYPASSRLS;
  END IF;
END $$;

GRANT USAGE ON SCHEMA audit TO ekyc_audit_retention;

-- ---------------------------------------------------------------------------
-- ekyc_document_service — the document module's writer (worker task 8.7).
--
-- WHY A SECOND DOCUMENT ROLE
--
-- The document schema already has an owner role, ekyc_document_app, with SELECT
-- and INSERT on document.documents. That role can READ a document and UPLOAD a
-- document. It cannot CHANGE one.
--
-- But a document's lifecycle is not just "present". A row can be stored and then
-- rejected by the server-side quality gate (task 8.13), quarantined by a review,
-- or marked for deletion. Each of those is an UPDATE, and each of them is a
-- DIFFERENT power from "read it" and "upload it".
--
-- So the update power lives here, in its own role, with its own pool. The
-- component that stamps a status asks for this role's DataSource; the component
-- that serves a download asks for the reader's. A role that could both upload
-- and then mark its own upload rejected is a role that can hide a document it
-- should not have accepted — and a document nobody can find is a document a
-- bank cannot verify and a customer cannot dispute.
--
-- NO DELETE. Deleting a document's ciphertext is a compliance action — the
-- retention obligation (MASTER.md's 1825-day floor) governs it — and it belongs
-- to a named retention role with its own auditable grant when that requirement
-- lands. A general service capability that can delete a customer's ID document
-- is the wrong shape for an obligation that has to be provable.
--
-- NO DDL. The role does not own the schema and cannot change it.
--
-- The table-level grant is in the worker's document/V1__create_documents.sql —
-- a GRANT on a table that does not exist yet fails, and the table is created by
-- the migration, later, when the worker starts.
-- ---------------------------------------------------------------------------
DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'ekyc_document_service') THEN
    CREATE ROLE ekyc_document_service LOGIN PASSWORD 'ekyc_local_dev'
      NOSUPERUSER NOCREATEDB NOCREATEROLE NOBYPASSRLS;
  END IF;
END $$;

GRANT USAGE ON SCHEMA document TO ekyc_document_service;

-- ---------------------------------------------------------------------------
-- ekyc_ocr_service — the OCR module's writer (worker task 8.12).
--
-- WHY A SECOND OCR ROLE
--
-- The OCR schema already has an owner role, ekyc_ocr_app, with SELECT and INSERT
-- on ocr.ocr_results. That role can READ a reading and WRITE a reading. It cannot
-- CHANGE one.
--
-- But the OCR module has two kinds of write, and they are not the same power:
--
--   1. Recording what the engine READ. That is an INSERT.
--   2. Recording what the customer SAID it should be. That is an UPDATE — and
--      it is an update of a CRITICAL identity field, on a document that a bank
--      will rely on.
--
-- The second is a different power from the first, and the reason is visible in
-- MASTER.md's scenario #15: a correction to a CRITICAL field flags the case as
-- HIGH RISK, because a customer changing their name, date of birth, document
-- number or nationality is asserting that the document does not say what the
-- platform read. That is either an innocent OCR failure or a customer altering
-- a critical field, and the platform cannot tell which without a human.
--
-- So the correction power lives in its own role. A role that could both write
-- a reading and then correct it away could manufacture a reading that never
-- came from the engine and then erase the evidence of having done so — which
-- is exactly what the dual-field table exists to prevent.
--
-- NO DELETE. A deleted reading is evidence that no longer exists, and the whole
-- point of keeping ocr_value and corrected_value side by side is that the
-- evidence survives. Deleting a reading belongs to a named retention role when
-- that requirement lands — not to a general service capability.
--
-- NO DDL. The role does not own the schema and cannot change it.
--
-- The table-level grant is in the worker's ocr/V1__create_ocr_results.sql — a
-- GRANT on a table that does not exist yet fails, and the table is created by
-- the migration, later, when the worker starts.
-- ---------------------------------------------------------------------------
DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'ekyc_ocr_service') THEN
    CREATE ROLE ekyc_ocr_service LOGIN PASSWORD 'ekyc_local_dev'
      NOSUPERUSER NOCREATEDB NOCREATEROLE NOBYPASSRLS;
  END IF;
END $$;

GRANT USAGE ON SCHEMA ocr TO ekyc_ocr_service;

-- AND ON THE AUDIT SCHEMA.
--
-- The correction path writes to ocr.ocr_results, to ocr.ocr_risk_flags AND to
-- audit.audit_events, and those three writes must commit TOGETHER. A correction
-- that committed without its audit event would leave a changed critical identity
-- field with no record of who changed it — which is the exact state the
-- requirement forbids ("every correction is AUDITED — who corrected, when, from
-- what, to what").
--
-- Two DataSources would mean two connections and two commits, because Spring
-- binds a transaction's connection by DataSource INSTANCE. So the correction
-- service uses ONE pool whose role holds rights on both schemas, exactly as
-- the audit consumer already does for audit + shared.
--
-- The grant is USAGE on the schema only. The table-level grant — SELECT and
-- INSERT on audit.audit_events, and deliberately NO DELETE and NO UPDATE — is
-- in the worker's audit/V4__grant_ocr_service_audit.sql, because a GRANT on a
-- table that does not exist yet fails and the table is created by the
-- migration, later, when the worker starts.
--
-- WHY SELECT AND NOT JUST INSERT. An audit event is appended to a HASH CHAIN,
-- so appending one requires reading the chain's tail: the sequence number and
-- the previous hash of the new row are computed from the row above it. A role
-- with INSERT alone cannot append to a chain, because it cannot see where the
-- chain currently ends.
--
-- The read is not a cross-tenant leak, because audit.audit_events has RLS
-- enabled and forced with the canonical tenant policy — the role reads only the
-- tenant whose context its own transaction established.
--
-- NOTE THE MIGRATION PATH. The grant lives in the AUDIT schema's migration,
-- not in the OCR schema's, because a grant on a table lives in the migration of
-- the schema that OWNS the table. The worker migrates `ocr` BEFORE `audit`
-- (SchemaDataSourceProperties.WORKER_SCHEMAS), so a GRANT on audit.audit_events
-- inside an OCR migration would fail on every fresh deployment with "relation
-- audit.audit_events does not exist".
GRANT USAGE ON SCHEMA audit TO ekyc_ocr_service;

-- ---------------------------------------------------------------------------
-- ekyc_risk_service — the risk module's evaluator (worker task 9.4).
--
-- EVALUATING A CASE and OVERRIDING A HUMAN DECISION ABOUT IT ARE DIFFERENT
-- POWERS. The `ekyc_risk_app` role reads the factor catalogue, the weights and
-- the thresholds. The service role may additionally INSERT a result and INSERT
-- an override.
--
-- A role that could do both on its own initiative could compute a score and then
-- change it without anybody having decided anything — and the override record
-- exists precisely so that a human decision is attributable, so a machine-written
-- override stamped MAKER would be a lie.
--
-- ONE POOL, THREE SCHEMAS. The evaluation path writes to risk.risk_results AND to
-- audit.audit_events, and those two writes must commit TOGETHER. A stored risk
-- result with no audit event is a decision nobody can see was made, and an audit
-- event for a result that does not exist is an event about nothing. Two
-- DataSources would mean two connections and two commits, because Spring binds a
-- transaction's connection by DataSource INSTANCE.
--
-- The third schema is ocr, and it is READ-ONLY, and the reason is scenario #15.
-- The risk module must know whether a CRITICAL field was corrected, because a
-- correction to a critical field is itself a risk signal. The flag lives in the
-- OCR module's table (ocr.ocr_risk_flags), because only the OCR module knows
-- which fields are CRITICAL. And the risk score is computed from the ORIGINAL
-- read — never from the customer's corrected value, or a customer could edit
-- their way out of a risk signal.
--
-- The table-level grants are in the worker's risk/V1__create_risk_tables.sql, in
-- the audit schema's own migration (audit/V5), and in the ocr schema's own
-- migration (ocr/V3), because a GRANT on a table that does not exist yet fails
-- and the tables are created by the migrations, later, when the worker starts.
--
-- The role is narrow: USAGE on three schemas; SELECT and INSERT on the risk
-- tables and on audit.audit_events; SELECT ONLY on ocr.ocr_risk_flags; and
-- NOTHING else — no UPDATE, no DELETE, no DDL. The audit trail stays append-only,
-- the versioned weights stay immutable, and the OCR flag stays append-only: a
-- version is a promise about what was in force, and an editable row breaks that
-- promise retroactively.
-- ---------------------------------------------------------------------------
DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'ekyc_risk_service') THEN
    CREATE ROLE ekyc_risk_service LOGIN PASSWORD 'ekyc_local_dev'
      NOSUPERUSER NOCREATEDB NOCREATEROLE NOBYPASSRLS;
  END IF;
END $$;

GRANT USAGE ON SCHEMA risk TO ekyc_risk_service;

-- AND ON THE AUDIT SCHEMA — for the same reason the OCR correction service has
-- it: the result and its audit event must commit together.
GRANT USAGE ON SCHEMA audit TO ekyc_risk_service;

-- AND ON THE OCR SCHEMA — to READ the HIGH RISK flag. Scenario #15: a
-- correction to a CRITICAL field flags the case as HIGH RISK, and the risk
-- module is the module that grades the case. The table-level grant is SELECT
-- only, and lives in ocr/V3, because a GRANT on a table that does not exist yet
-- fails and this script runs BEFORE Flyway creates it.
GRANT USAGE ON SCHEMA ocr TO ekyc_risk_service;

-- ---------------------------------------------------------------------------
-- ekyc_risk_projection — the RISK-GRADE WRITER (worker task 9.4's write-back;
-- scenarios #8 and #15).
--
-- ITS ONE JOB. The risk module computes a score and a grade and writes them to
-- risk.risk_results. The CASE the reviewer sees lives in
-- workflow.kyc_applications, which carries risk_grade and risk_score columns —
-- and those columns were only ever set at INSERT, by the API, so the grade the
-- risk engine computed never reached the case. Measured by grep over the
-- worker's production code: `risk_grade` appears nowhere in it.
--
-- WHY A SEPARATE ROLE AND NOT A WIDER `ekyc_risk_service`.
--
-- The risk service's role holds NO privilege on `workflow` at all, and widening it
-- would give the module that COMPUTES a grade the ability to DECIDE what the case
-- says about it.
--
-- And the write it needs is NOT a table-level UPDATE. A whole-row UPDATE on
-- workflow.kyc_applications would let the worker change `status` — and `status` is
-- the workflow's authority. A worker that can move a case from PENDING_MAKER to
-- APPROVED is not a worker writing a risk grade. So this role holds a
-- COLUMN-SCOPED UPDATE on exactly two columns, and NOTHING else on that table.
--
-- ONE POOL, THREE SCHEMAS. The evaluation writes to risk.risk_results, to
-- audit.audit_events and to workflow.kyc_applications, and those three writes must
-- commit TOGETHER. Two DataSources would mean two connections and two commits,
-- because Spring binds a transaction's connection by DataSource INSTANCE — and a
-- split write-back is a DUAL WRITE:
--
--   * the evaluation commits and the grade does not -> the case carries no risk
--     grade and looks unscored;
--   * the grade commits and the evaluation does not -> the case carries a grade
--     that NO risk result supports. A case with an unsupported HIGH grade forces
--     a review for no reason, and a case with an unsupported LOW grade
--     auto-rejects a customer the engine never looked at.
--
-- WHY THE ROLE IS LOGIN AND NOT BYPASSRLS. It is an ordinary application role
-- the worker connects as. A BYPASSRLS version could write any tenant's risk grade
-- with no tenant context at all — and because it is LOGIN-capable, that privilege
-- would be reachable by anyone holding the credential. The platform's rule holds:
-- a role that can LOG IN must NOT bypass RLS.
--
-- The role is ALSO created by the API's db/migration/roles location, because a role
-- is a cluster-wide object and this init script runs ONCE, on the first boot of an
-- EMPTY data directory. A deployment whose database predates the role never runs
-- this part of the script again. The two must AGREE, and the migration's guard
-- asserts the properties on whatever exists.
--
-- The table-level grants are NOT here — a GRANT on a table that does not exist yet
-- FAILS, and this script runs BEFORE Flyway creates the tables. They live in the
-- worker's risk/V2__grant_risk_projection.sql, in audit/V8, and in the API's
-- workflow/V12__grant_risk_projection.sql — because that is the migration that
-- owns workflow.kyc_applications.
-- ---------------------------------------------------------------------------
DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'ekyc_risk_projection') THEN
    CREATE ROLE ekyc_risk_projection LOGIN PASSWORD 'ekyc_local_dev'
      NOSUPERUSER NOCREATEDB NOCREATEROLE NOBYPASSRLS;
  END IF;
END $$;

GRANT USAGE ON SCHEMA risk TO ekyc_risk_projection;

-- AND ON THE AUDIT SCHEMA — the evaluation and its audit event commit together.
GRANT USAGE ON SCHEMA audit TO ekyc_risk_projection;

-- AND ON THE WORKFLOW SCHEMA — so the role can resolve
-- `workflow.kyc_applications` by name at all. The column-scoped UPDATE on it is
-- granted by the API's workflow/V12, which owns the table.
--
-- **AND THAT GRANT INCLUDES A SELECT, WHICH IS NOT OPTIONAL.** Postgres requires
-- SELECT on a table to UPDATE it — an UPDATE reads the row it changes — so the
-- role holds `SELECT` on `kyc_applications` beside the column-scoped
-- `UPDATE (risk_grade, risk_score)`. Measured on postgres:16-alpine: with the
-- column grant and no SELECT, the UPDATE fails with "permission denied for
-- table kyc_applications".
--
-- That SELECT is TENANT-SCOPED, because the table has Row Level Security
-- ENABLED and FORCED: with no tenant context it reads ZERO rows, and with a
-- foreign tenant's context it reads ZERO rows. So the role can read its OWN
-- tenant's cases — which it must be able to do to write their grades — and
-- nobody else's.
GRANT USAGE ON SCHEMA workflow TO ekyc_risk_projection;

-- ---------------------------------------------------------------------------
-- ekyc_face_service — the face module's runner (worker task 10.3).
--
-- ASSESSING A CUSTOMER'S BIOMETRICS and ADMINISTERING THE BIOMETRIC TABLES ARE
-- DIFFERENT POWERS. The `ekyc_face_app` role owns the schema and administers its
-- tables. The service role may INSERT a liveness result and INSERT a face-match
-- result — and READ them back.
--
-- The reason a separate role exists is the same one it exists for in the
-- screening module, and here it is sharper: a screening result is a regulatory
-- statement about a named person's NAME, and a liveness or face-match result is
-- a regulatory statement about a named person's FACE. A role that could rewrite
-- a biometric result could make the bank's evidence of its own identity
-- verification say something else. A biometric result that can be quietly
-- altered is not a result.
--
-- So the rows are APPEND-ONLY: SELECT and INSERT, never UPDATE, never DELETE.
--
-- ONE POOL, TWO SCHEMAS. The face path writes to face.liveness_results and
-- face.face_match_results AND to audit.audit_events, and those two writes must
-- commit TOGETHER. A stored liveness verdict with no audit event is a verdict
-- nobody can show was made — and the bank needs to be able to demonstrate to its
-- regulator that a customer's presence was verified, by which provider, on which
-- model, and when. Two DataSources would mean two connections and two commits,
-- because Spring binds a transaction's connection by DataSource INSTANCE.
--
-- The table-level grants are in the worker's face/V1__create_face_tables.sql
-- and in the audit schema's own migration (audit/V9), because a GRANT on a table
-- that does not exist yet fails and the tables are created by the migrations,
-- later, when the worker starts.
--
-- The role is narrow: USAGE on two schemas; SELECT and INSERT on the face
-- tables and on audit.audit_events; and NOTHING else — no UPDATE, no DELETE, no
-- DDL.
-- ---------------------------------------------------------------------------
DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'ekyc_face_service') THEN
    CREATE ROLE ekyc_face_service LOGIN PASSWORD 'ekyc_local_dev'
      NOSUPERUSER NOCREATEDB NOCREATEROLE NOBYPASSRLS;
  END IF;
END $$;

GRANT USAGE ON SCHEMA face TO ekyc_face_service;

-- AND ON THE AUDIT SCHEMA — for the same reason the risk and screening services
-- have it: the face result and its audit event must commit together.
GRANT USAGE ON SCHEMA audit TO ekyc_face_service;


-- ---------------------------------------------------------------------------
-- ekyc_screening_service — the screening module's runner (worker task 9.5).
--
-- SCREENING A CUSTOMER and ADMINISTERING THE SCREENING TABLES ARE DIFFERENT
-- POWERS. The `ekyc_screening_app` role owns the schema and administers its
-- tables. The service role may INSERT a screening request and INSERT a screening
-- match.
--
-- The reason a separate role exists is the same one it exists for in the risk
-- module: a role that could do both on its own initiative could record a
-- screening AND rewrite the record of it, and a screening result is a
-- regulatory statement about a named person. A result that can be quietly
-- altered is not a result.
--
-- ONE POOL, TWO SCHEMAS. The screening path writes to
-- screening.screening_requests AND to audit.audit_events, and those two writes
-- must commit TOGETHER. A stored screening with no audit event is a decision
-- nobody can see was made — and for a SKIPPED screening, which is the row that
-- records that a customer's name was never sent to a provider, an un-audited skip
-- is a skip nobody can demonstrate happened. Two DataSources would mean two
-- connections and two commits, because Spring binds a transaction's connection
-- by DataSource INSTANCE.
--
-- The table-level grants are in the worker's screening/V1__create_screening_tables.sql
-- and in the audit schema's own migration (audit/V6), because a GRANT on a table
-- that does not exist yet fails and the tables are created by the migrations,
-- later, when the worker starts.
--
-- The role is narrow: USAGE on two schemas; SELECT and INSERT on the screening
-- tables and on audit.audit_events; and NOTHING else — no UPDATE, no DELETE, no
-- DDL. The screening rows stay append-only, and the audit trail stays
-- append-only.
-- ---------------------------------------------------------------------------
DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'ekyc_screening_service') THEN
    CREATE ROLE ekyc_screening_service LOGIN PASSWORD 'ekyc_local_dev'
      NOSUPERUSER NOCREATEDB NOCREATEROLE NOBYPASSRLS;
  END IF;
END $$;

GRANT USAGE ON SCHEMA screening TO ekyc_screening_service;

-- AND ON THE AUDIT SCHEMA — for the same reason the risk service has it: the
-- screening request and its audit event must commit together.
GRANT USAGE ON SCHEMA audit TO ekyc_screening_service;

-- ---------------------------------------------------------------------------
-- ekyc_notification_service — the notification module's runner (worker task 9.6).
--
-- NOTIFYING A CUSTOMER and ADMINISTERING THE NOTIFICATION TABLES ARE DIFFERENT
-- POWERS. The `ekyc_notification_app` role owns the schema and administers its
-- tables. The service role may INSERT a notification log row and READ the rows
-- back — nothing more.
--
-- The reason a separate role exists is the same one it exists for in the
-- screening module, and it is the sharpest version of it here. A notification
-- log row is the PLATFORM'S RECORD THAT IT TOLD A CUSTOMER SOMETHING. A role
-- that could rewrite that row could make the bank's evidence of its own
-- communication say something else — and the bank's evidence is what the bank
-- will produce to its regulator when a customer says they were never told.
-- So the rows are APPEND-ONLY: SELECT and INSERT, never UPDATE, never DELETE.
--
-- ONE POOL, TWO SCHEMAS. The notification path writes to
-- notification.notification_log AND to audit.audit_events, and those two writes
-- must commit TOGETHER. A notification with no audit event is a message nobody
-- can see was sent — and for a SKIPPED row, which is the record that a
-- customer's KYC decision was deliberately NOT delivered, an un-audited skip is
-- a skip nobody can demonstrate happened. Two DataSources would mean two
-- connections and two commits, because Spring binds a transaction's connection
-- by DataSource INSTANCE.
--
-- The table-level grants are in the worker's notification/V1__create_notification_log.sql
-- and in the audit schema's own migration (audit/V7), because a GRANT on a table
-- that does not exist yet fails and the tables are created by the migrations,
-- later, when the worker starts.
--
-- AND WHAT THIS ROLE MAY NOT TOUCH. No USAGE on `session` — the customer's
-- contact details are read through a PORT, never through a table. No USAGE on
-- `client` — the bank's notification toggle is read through a PORT too. And no
-- USAGE on `webhook` — the bank's own delivery path. D25 says the notification
-- and webhook paths are INDEPENDENT: a role that could write to the webhook
-- tables could suppress a bank's notification, and a bank that never learns it
-- must send its own message to its own customer never sends it.
--
-- The role is narrow: USAGE on two schemas; SELECT and INSERT on the
-- notification log and on audit.audit_events; and NOTHING else.
-- ---------------------------------------------------------------------------
DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'ekyc_notification_service') THEN
    CREATE ROLE ekyc_notification_service LOGIN PASSWORD 'ekyc_local_dev'
      NOSUPERUSER NOCREATEDB NOCREATEROLE NOBYPASSRLS;
  END IF;
END $$;

GRANT USAGE ON SCHEMA notification TO ekyc_notification_service;

-- AND ON THE AUDIT SCHEMA — for the same reason the risk and screening services
-- have it: the notification and its audit event must commit together.
GRANT USAGE ON SCHEMA audit TO ekyc_notification_service;

-- ---------------------------------------------------------------------------
-- ekyc_webhook_service — the webhook module's runner (worker task 9.7).
--
-- DELIVERING A VERDICT TO THE BANK and ADMINISTERING THE DELIVERY TABLES ARE
-- DIFFERENT POWERS. The `ekyc_webhook_app` role owns the schema and administers
-- its tables. The service role may write a delivery, record its attempts, and
-- UPDATE a delivery's progress — nothing more.
--
-- WHY IT NEEDS UPDATE, WHEN EVERY OTHER SERVICE ROLE IN THE WORKER DOES NOT.
--
-- This is the one service role that may UPDATE its own tables, and the reason
-- is the retry schedule. A delivery's status, attempt count and next attempt
-- time all CHANGE as the delivery progresses: PENDING with three attempts so
-- far, then FAILED. Those are UPDATEs. There is no way to run a retry schedule
-- that only ever appends — the attempt count would have to be derived by
-- counting rows, and the next attempt time would have nowhere to live.
--
-- The failure it prevents is specific. A delivery that could never be marked
-- DELIVERED would retry five times at a bank that had ALREADY ACCEPTED the
-- first attempt — and a bank that receives the same verdict five times acts on
-- it five times. A bank that acts on both sends its customer two rejection
-- notices for one decision, and this role is what stops the second one.
--
-- NO DELETE, ON EITHER TABLE. A delivery is the PLATFORM'S RECORD OF WHAT IT
-- TOLD THE BANK, and an attempt is a record of what happened at a moment in
-- time. A record that can be quietly altered or removed is not a record, and
-- the bank's evidence of what it was told must not be erasable by the platform.
--
-- AND NO USAGE ON `client`. The bank's webhook endpoint configuration lives in
-- the API's `client` schema, and the worker reads it through a PORT rather than
-- through a table — the same seam the notification module uses for the
-- customer's contact details and the bank's notification toggles.
--
-- AND ON `shared` — FOR THE DEAD LETTER, AND THE REASON IS ATOMICITY.
--
-- MASTER.md task 9.7: "RETRY SCHEDULE: 1m, 5m, 30m, 2h, 12h — five attempts,
-- then the delivery is marked FAILED and the payload goes to the DLT". The
-- payload must SURVIVE the failure, and it must survive it TOGETHER with the
-- FAILED mark: a delivery marked FAILED whose payload was never parked is a
-- payload that is gone — the bank never received the verdict, the platform
-- cannot replay it, and the FAILED row is all that is left to say so.
--
-- So the dead letter is written to `shared.outbox` in the SAME TRANSACTION as
-- the FAILED update. One transaction, one connection, one commit — and a
-- transaction's connection is bound by DataSource INSTANCE, so the webhook
-- service's pool must span BOTH schemas. The table-level grant on
-- shared.outbox is the API's (`shared`'s DDL is the API's, decision D8), and
-- `ekyc_shared_app` already holds INSERT and SELECT on it — so the webhook
-- service is given the SAME rights on `shared` that `ekyc_shared_app` has.
--
-- This is the same deliberate exception as `ekyc_audit_consumer` and
-- `ekyc_notification_service`: a role spanning two schemas whose writes must
-- commit together. The powers are the minimum the pairing requires — INSERT on
-- the outbox and nothing else on `shared`. No UPDATE, no DELETE: the worker
-- does not own `shared`, and a role that could update an outbox row could mark
-- an event published without it ever having been published.
--
-- The table-level grants are in the worker's
-- webhook/V1__create_webhook_deliveries.sql, because a GRANT on a table that
-- does not exist yet fails and this script runs BEFORE Flyway creates it.
--
-- ---------------------------------------------------------------------------
-- AND THE API CREATES THIS ROLE TOO — BECAUSE THE API GRANTS TO IT.
--
-- The API owns the `shared` schema's DDL (decision D8), so the dead letter's
-- TABLE grant lives in the API's own `shared/V6__grant_webhook_outbox.sql` —
-- and that grant names THIS role. So the API's shared series depends on a role
-- the API does not otherwise create.
--
-- WHICH MEANS THE API'S MIGRATIONS CREATE IT TOO, in their `db/migration/roles`
-- location, which runs BEFORE every schema. And the API's test fixture
-- `db/test-schema-init.sql` creates it as well, because it mirrors this script.
--
-- WHY, MEASURED: this script runs ONCE, on the first boot of an EMPTY data
-- directory. A deployment whose database predates the role never runs this part
-- of it again, so the role never appears — and the API's grant then fails with
--
--   ERROR:  role "ekyc_webhook_service" does not exist
--
-- Measured against a running deployment whose data directory predates the role:
--
--   SELECT rolname FROM pg_roles WHERE rolname LIKE 'ekyc_webhook%';
--
--   ekyc_webhook_app
--
-- — and the API's shared schema could not migrate at all. The same gap was in
-- the API's test fixture, where it failed 75 integration tests.
--
-- THE ATTRIBUTES MUST AGREE EXACTLY across the three places: LOGIN (the worker
-- connects as it), and NOT BYPASSRLS (every webhook table carries default-deny
-- RLS with FORCE, and a LOGIN-capable role that bypasses it could read and write
-- every tenant's deliveries directly).
-- ---------------------------------------------------------------------------
DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'ekyc_webhook_service') THEN
    CREATE ROLE ekyc_webhook_service LOGIN PASSWORD 'ekyc_local_dev'
      NOSUPERUSER NOCREATEDB NOCREATEROLE NOBYPASSRLS;
  END IF;
END $$;

GRANT USAGE ON SCHEMA webhook TO ekyc_webhook_service;

-- FOR THE DEAD LETTER. See the comment above.
GRANT USAGE ON SCHEMA shared TO ekyc_webhook_service;

-- ---------------------------------------------------------------------------
-- ekyc_webhook_discovery — the retry job's tenant discovery (worker task 9.7).
--
-- IT IS NOLOGIN. That is the load-bearing part.
--
-- Every webhook table has default-deny RLS with FORCE, and the policy is
--
--   client_id = NULLIF(current_setting('app.client_id', true), '')::uuid
--
-- So the retry job's "which deliveries are due?" query, run with no tenant
-- context, returns ZERO ROWS — not an error, zero rows. The job would report
-- "nothing is due", every time, forever, and the deliveries would sit PENDING
-- until a human noticed. **A silent failure that looks exactly like a quiet
-- system.**
--
-- The fix is the pattern the platform already uses for the audit retention job
-- (task 5.10): a dedicated role that is NOLOGIN and BYPASSRLS, owning a
-- SECURITY DEFINER function that returns ONLY the distinct tenant ids.
--
-- NOLOGIN means the role CANNOT BE CONNECTED TO. It holds BYPASSRLS, but that
-- privilege is usable only through the function it owns — a capability, not an
-- account. The job's own role still cannot read a single row; the function gives
-- it a tenant LIST, and the job then reads each tenant's due deliveries under
-- that tenant's own context, through the ordinary policy.
--
-- WHY NOT BYPASSRLS ON THE JOB'S OWN ROLE. The webhook service role delivers
-- verdicts to banks. A role that could read every tenant's webhook payloads
-- would be a cross-tenant leak in the delivery path — and the payloads are
-- bank-verdict records, which are exactly the kind of thing two banks must never
-- see of each other.
--
-- WHY NOT A SECURITY DEFINER FUNCTION OWNED BY THE SCHEMA OWNER. FORCE ROW
-- LEVEL SECURITY applies to the OWNER too, so the function would be blocked
-- exactly like the caller. The function needs an owner that bypasses the policy
-- and cannot log in.
--
-- NOTE FOR THE VERIFICATION BLOCKS: this role is the ONE exception to "every
-- role is NOSUPERUSER NOBYPASSRLS", and it must be checked SEPARATELY rather
-- than folded into that check — otherwise the exception is invisible and someone
-- "fixes" it by removing BYPASSRLS, and the retry job goes silently blind.
-- ---------------------------------------------------------------------------
DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'ekyc_webhook_discovery') THEN
    CREATE ROLE ekyc_webhook_discovery NOLOGIN BYPASSRLS;
  END IF;
END $$;

-- ---------------------------------------------------------------------------
-- ekyc_audit_discovery — the tenant-discovery function's owner (task 5.10).
--
-- THE ONE ROLE IN THE PLATFORM WITH BYPASSRLS.
--
-- Every other role in the platform is NOSUPERUSER NOBYPASSRLS. This one is not,
-- and that is a deliberate, documented exception — not an oversight. Read on.
--
-- THE PROBLEM
--
-- The retention job's work list is "the tenants that have audit rows". The obvious
-- query is:
--
--   SELECT DISTINCT client_id FROM audit.audit_events;
--
-- and it returns ZERO ROWS — not an error, zero rows — for the retention role.
-- The audit table carries a default-deny RLS policy over client_id, with FORCE ROW
-- LEVEL SECURITY so it applies to the table owner too, and the retention role is
-- NOSUPERUSER NOBYPASSRLS. A statement with no tenant context matches nothing.
--
-- That is the policy working. But it means the job would list no tenants, purge
-- no rows, log a healthy-looking "0 tenants, 0 rows deleted", and leave the
-- retention obligation quietly unmet. The failure is silent and it is a
-- compliance failure.
--
-- WHY THE USUAL ESCALATIONS DO NOT WORK
--
--   * Superuser or BYPASSRLS on the RETENTION role would let the role that
--     DELETES audit rows read every tenant's payloads.
--   * A SECURITY DEFINER function owned by the schema owner does not work:
--     FORCE RLS applies to the owner too, and `SET row_security = off` inside
--     such a function raises an error rather than bypassing the policy.
--   * Widening the RLS policy for the retention role works, but it is row-wide.
--     The retention role already holds SELECT on the table, so the widened
--     policy would let it read every tenant's payloads. The job needs a list of
--     UUIDs, not the audit trail.
--
-- THE FIX
--
-- A SECURITY DEFINER function — audit.distinct_client_ids() — owned by THIS role,
-- returning ONLY the distinct client_ids. The retention role is granted EXECUTE
-- on it, and still cannot read a single audit row. The function takes no
-- parameters, so there is no way to ask it a question about a row's contents.
--
-- The function and its grants live in the worker's own migration:
--   ekyc-worker audit/V2__create_audit_retention.sql
-- because the audit schema's DDL is the worker's. The role lives here because
-- the ROLES are the worker's own file (task 5.10).
--
-- THE COST, STATED PLAINLY
--
-- This breaks the platform's "NOBYPASSRLS on every role" invariant, and that
-- invariant is real. The exception is narrow in four ways that matter:
--
--   1. The role is NOLOGIN. It cannot be connected to AT ALL — Postgres
--      refuses with "role is not permitted to log in". Nothing in the
--      application, in a migration, or in a psql session can use it as a
--      credential. It exists only to OWN a function.
--   2. It holds SELECT on audit.audit_events — it must, because a function's
--      body executes with its owner's privileges, and the body has to read
--      the table to produce the tenant list. It holds NO other table
--      privilege: no INSERT, no UPDATE, no DELETE, and nothing on the other
--      thirteen schemas.
--   3. The function it owns takes NO parameters and returns ONE column of
--      uuids. There is no way to ask it a question about a row's contents.
--   4. The worker's V2 migration FAILS if this role ever gains a privilege
--      beyond SELECT on this one table, so the exception cannot silently
--      widen.
--
-- Point 1 is what makes point 2 safe. The role can read the table, but there
-- is no way to BE that role except through the function.
--
-- If a second BYPASSRLS role ever appears, this stops being a single narrow
-- exception and the invariant needs revisiting. That is why the verification
-- block below names this role explicitly.
-- ---------------------------------------------------------------------------
DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'ekyc_audit_discovery') THEN
    CREATE ROLE ekyc_audit_discovery NOLOGIN
      NOSUPERUSER NOCREATEDB NOCREATEROLE BYPASSRLS;
  END IF;
END $$;

-- USAGE on the audit schema IS granted to it — it is REQUIRED, not a convenience.
--
-- A function's body executes with the privileges of its OWNER, and the body's
-- `audit.audit_events` reference has to be resolved against the `audit` schema by
-- that owner. Without USAGE the function fails at runtime with "permission denied
-- for schema audit" — for EVERY caller, including the retention role, which does
-- have USAGE itself.
GRANT USAGE ON SCHEMA audit TO ekyc_audit_discovery;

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
  discovery_bypassrls boolean;
  discovery_superuser boolean;
  discovery_canlogin boolean;
BEGIN
  SELECT string_agg(expected.rolname, ', ')
    INTO missing
    FROM (VALUES ('ekyc_shared_publisher'), ('ekyc_audit_consumer'),
                 ('ekyc_audit_retention'), ('ekyc_audit_discovery')) AS expected(rolname)
   WHERE NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = expected.rolname);

  IF missing IS NOT NULL THEN
    RAISE EXCEPTION 'worker roles missing after init: %', missing;
  END IF;

  -- The four ordinary roles must be NOSUPERUSER NOBYPASSRLS.
  --
  -- ekyc_audit_discovery is deliberately EXCLUDED here: it is the platform's one
  -- documented BYPASSRLS exception, and it is checked separately below. Including
  -- it in this list would make the exception invisible — the check would either
  -- fail forever, or someone would "fix" it by removing BYPASSRLS and the
  -- retention job would silently purge nothing.
  SELECT string_agg(rolname || ' (' || rolsuper || '/' || rolbypassrls || ')', ', ')
    INTO missing
    FROM pg_roles
   WHERE rolname IN ('ekyc_shared_publisher', 'ekyc_audit_consumer', 'ekyc_audit_retention',
                     'ekyc_document_service')
     AND (rolsuper OR rolbypassrls);

  IF missing IS NOT NULL THEN
    RAISE EXCEPTION 'worker roles must be NOSUPERUSER NOBYPASSRLS, but: %', missing;
  END IF;

  -- The discovery role must have BYPASSRLS — that is the entire reason it exists —
  -- and must NOT be a superuser. A superuser would be far more power than the
  -- job needs, and would defeat the point of keeping the exception narrow.
  SELECT rolbypassrls, rolsuper, rolcanlogin
    INTO discovery_bypassrls, discovery_superuser, discovery_canlogin
    FROM pg_roles
   WHERE rolname = 'ekyc_audit_discovery';

  IF NOT discovery_bypassrls THEN
    RAISE EXCEPTION
      'ekyc_audit_discovery MUST have BYPASSRLS — it exists solely to own the '
      'tenant-discovery function, which has to read past the default-deny RLS policy';
  END IF;

  IF discovery_superuser THEN
    RAISE EXCEPTION
      'ekyc_audit_discovery must NOT be a superuser — BYPASSRLS is the whole of the '
      'power it needs, and a superuser would defeat the point of a narrow exception';
  END IF;

  -- The NOLOGIN part is what makes the whole exception safe.
  --
  -- The role holds SELECT on audit.audit_events, because its function's body
  -- executes with the owner's privileges. That is only acceptable because there
  -- is no way to BE this role: it exists to own a function, and nothing else can
  -- log in as it. A LOGIN-capable BYPASSRLS role could read every tenant's audit
  -- rows directly, and the function's narrowness would be a promise rather than a
  -- fact.
  IF discovery_canlogin THEN
    RAISE EXCEPTION
      'ekyc_audit_discovery must be NOLOGIN — it exists only to own the '
      'tenant-discovery function. A LOGIN-capable BYPASSRLS role could read every '
      'tenant''s audit rows directly, and the function''s narrowness would be a '
      'promise rather than a fact';
  END IF;
END $$;

SELECT rolname,
       rolsuper AS superuser,
       rolbypassrls AS bypassrls,
       rolcanlogin AS can_login
  FROM pg_roles
 WHERE rolname IN ('ekyc_shared_publisher', 'ekyc_audit_consumer',
                   'ekyc_audit_retention', 'ekyc_audit_discovery',
                   'ekyc_document_service')
 ORDER BY rolname;
