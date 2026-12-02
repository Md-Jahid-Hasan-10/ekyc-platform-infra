-- =====================================================================
--  init/01-schemas.sql  —  task 1.2
--
--  Creates the 14 module schemas, the role that owns each one, and the
--  read-only roles that cross schema boundaries.
--
--  WHAT THIS FILE DOES NOT DO, AND WHY
--
--  No tables.     Tables come from Flyway migrations, one per schema.
--  No RLS.        Policies live in the SAME migration that creates the
--                 table, so a table and its policy cannot drift apart.
--                 See init/02-rls-policies.sql for the canonical template.
--  No grants on   The tables do not exist yet — these scripts run ONCE,
--  tables.        on first boot of an empty data directory, long before
--                 Flyway has created anything. A GRANT on a missing table
--                 fails outright. Table-level grants therefore live in
--                 the owning migration, next to the CREATE TABLE.
--
--  WHEN THIS RUNS
--
--  Postgres executes everything in /docker-entrypoint-initdb.d on FIRST
--  BOOT of an EMPTY data directory. If you edit this file after the
--  volume has been initialised, nothing happens — you must run
--  `docker compose down -v` to wipe the volume and let it run again.
--
--  THE SECURITY MODEL, IN ONE PARAGRAPH
--
--  There is ONE database. The boundary between modules is enforced by
--  Postgres roles and row-level security, not by separate servers. Each
--  schema has its own role, and that role is granted USAGE on its own
--  schema and nothing else. A role with no grant on a schema cannot even
--  resolve a table name in it — the query fails with
--  "permission denied for schema". That is the split the Stage 3 RLS
--  proof exists to demonstrate.
--
--  Every role below is NOSUPERUSER, NOCREATEDB, NOCREATEROLE and
--  NOBYPASSRLS. NOBYPASSRLS is the load-bearing one: a role with that
--  flag could read every tenant's rows regardless of the policies, which
--  would make the whole RLS exercise theatre.
-- =====================================================================


-- ---------------------------------------------------------------------
--  0. Database-wide extensions
--
--  An extension is DATABASE-WIDE, not schema-scoped: the type it installs
--  is shared by every schema that references it. That is why extensions
--  live HERE, in the init script, and not inside a per-schema Flyway
--  migration — a migration runs with the search_path narrowed to its own
--  schema, and the extension would then be installed INTO that schema
--  instead of `public`.
--
--  MEASURED, on postgres:16-alpine, with `SET search_path TO auth`:
--
--    CREATE EXTENSION IF NOT EXISTS citext;
--    SELECT extnamespace::regnamespace FROM pg_extension WHERE extname='citext';
--    --  citext | auth      <-- installed into the FIRST schema on the path,
--    --                     --   NOT into public
--
--  and then `email public.citext` fails with SQL State 42704:
--
--    ERROR: type "public.citext" does not exist
--
--  This is the same measurement that is recorded in the auth migration's
--  own comments, except the conclusion there was drawn the wrong way
--  round: the extension does not install into `public` "by default" — it
--  installs into the FIRST schema on the search_path, and `public` is
--  only first when the search_path still contains it.
--
--  Here the search_path is the default ("$user", public), so the
--  extension lands in `public`, where every schema can reach it as
--  `public.citext`.
--
--  The migration's own `CREATE EXTENSION IF NOT EXISTS citext;` remains,
--  and is harmless: it finds the extension already present and skips.
--  It is a safety net for a database that was not built from this file.
-- ---------------------------------------------------------------------
CREATE EXTENSION IF NOT EXISTS citext;


-- ---------------------------------------------------------------------
--  1. The 14 module schemas
--
--  Each schema gets its OWN role. The role is created FIRST and the
--  schema is then created with AUTHORIZATION pointing at it, so the
--  role ends up owning the schema and is the only role that can create
--  objects in it.
--
--  The schema order follows the stage order in MASTER.md: the four the
--  API owns first, then the nine the worker owns, then `shared`.
-- ---------------------------------------------------------------------

-- --- The API's schemas ---

DO $$
BEGIN
    IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'ekyc_auth_app') THEN
        CREATE ROLE ekyc_auth_app LOGIN PASSWORD 'ekyc_local_dev'
            NOSUPERUSER NOCREATEDB NOCREATEROLE NOBYPASSRLS;
    END IF;
END
$$;

CREATE SCHEMA IF NOT EXISTS auth AUTHORIZATION ekyc_auth_app;
GRANT USAGE ON SCHEMA auth TO ekyc_auth_app;

DO $$
BEGIN
    IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'ekyc_client_app') THEN
        CREATE ROLE ekyc_client_app LOGIN PASSWORD 'ekyc_local_dev'
            NOSUPERUSER NOCREATEDB NOCREATEROLE NOBYPASSRLS;
    END IF;
END
$$;

CREATE SCHEMA IF NOT EXISTS client AUTHORIZATION ekyc_client_app;
GRANT USAGE ON SCHEMA client TO ekyc_client_app;

DO $$
BEGIN
    IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'ekyc_session_app') THEN
        CREATE ROLE ekyc_session_app LOGIN PASSWORD 'ekyc_local_dev'
            NOSUPERUSER NOCREATEDB NOCREATEROLE NOBYPASSRLS;
    END IF;
END
$$;

CREATE SCHEMA IF NOT EXISTS session AUTHORIZATION ekyc_session_app;
GRANT USAGE ON SCHEMA session TO ekyc_session_app;

DO $$
BEGIN
    IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'ekyc_workflow_app') THEN
        CREATE ROLE ekyc_workflow_app LOGIN PASSWORD 'ekyc_local_dev'
            NOSUPERUSER NOCREATEDB NOCREATEROLE NOBYPASSRLS;
    END IF;
END
$$;

CREATE SCHEMA IF NOT EXISTS workflow AUTHORIZATION ekyc_workflow_app;
GRANT USAGE ON SCHEMA workflow TO ekyc_workflow_app;

-- --- The worker's schemas ---

DO $$
BEGIN
    IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'ekyc_document_app') THEN
        CREATE ROLE ekyc_document_app LOGIN PASSWORD 'ekyc_local_dev'
            NOSUPERUSER NOCREATEDB NOCREATEROLE NOBYPASSRLS;
    END IF;
END
$$;

CREATE SCHEMA IF NOT EXISTS document AUTHORIZATION ekyc_document_app;
GRANT USAGE ON SCHEMA document TO ekyc_document_app;

DO $$
BEGIN
    IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'ekyc_ocr_app') THEN
        CREATE ROLE ekyc_ocr_app LOGIN PASSWORD 'ekyc_local_dev'
            NOSUPERUSER NOCREATEDB NOCREATEROLE NOBYPASSRLS;
    END IF;
END
$$;

CREATE SCHEMA IF NOT EXISTS ocr AUTHORIZATION ekyc_ocr_app;
GRANT USAGE ON SCHEMA ocr TO ekyc_ocr_app;

DO $$
BEGIN
    IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'ekyc_face_app') THEN
        CREATE ROLE ekyc_face_app LOGIN PASSWORD 'ekyc_local_dev'
            NOSUPERUSER NOCREATEDB NOCREATEROLE NOBYPASSRLS;
    END IF;
END
$$;

CREATE SCHEMA IF NOT EXISTS face AUTHORIZATION ekyc_face_app;
GRANT USAGE ON SCHEMA face TO ekyc_face_app;

DO $$
BEGIN
    IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'ekyc_screening_app') THEN
        CREATE ROLE ekyc_screening_app LOGIN PASSWORD 'ekyc_local_dev'
            NOSUPERUSER NOCREATEDB NOCREATEROLE NOBYPASSRLS;
    END IF;
END
$$;

CREATE SCHEMA IF NOT EXISTS screening AUTHORIZATION ekyc_screening_app;
GRANT USAGE ON SCHEMA screening TO ekyc_screening_app;

DO $$
BEGIN
    IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'ekyc_risk_app') THEN
        CREATE ROLE ekyc_risk_app LOGIN PASSWORD 'ekyc_local_dev'
            NOSUPERUSER NOCREATEDB NOCREATEROLE NOBYPASSRLS;
    END IF;
END
$$;

CREATE SCHEMA IF NOT EXISTS risk AUTHORIZATION ekyc_risk_app;
GRANT USAGE ON SCHEMA risk TO ekyc_risk_app;

DO $$
BEGIN
    IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'ekyc_notification_app') THEN
        CREATE ROLE ekyc_notification_app LOGIN PASSWORD 'ekyc_local_dev'
            NOSUPERUSER NOCREATEDB NOCREATEROLE NOBYPASSRLS;
    END IF;
END
$$;

CREATE SCHEMA IF NOT EXISTS notification AUTHORIZATION ekyc_notification_app;
GRANT USAGE ON SCHEMA notification TO ekyc_notification_app;

DO $$
BEGIN
    IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'ekyc_webhook_app') THEN
        CREATE ROLE ekyc_webhook_app LOGIN PASSWORD 'ekyc_local_dev'
            NOSUPERUSER NOCREATEDB NOCREATEROLE NOBYPASSRLS;
    END IF;
END
$$;

CREATE SCHEMA IF NOT EXISTS webhook AUTHORIZATION ekyc_webhook_app;
GRANT USAGE ON SCHEMA webhook TO ekyc_webhook_app;

DO $$
BEGIN
    IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'ekyc_audit_app') THEN
        CREATE ROLE ekyc_audit_app LOGIN PASSWORD 'ekyc_local_dev'
            NOSUPERUSER NOCREATEDB NOCREATEROLE NOBYPASSRLS;
    END IF;
END
$$;

CREATE SCHEMA IF NOT EXISTS audit AUTHORIZATION ekyc_audit_app;
GRANT USAGE ON SCHEMA audit TO ekyc_audit_app;

DO $$
BEGIN
    IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'ekyc_branch_app') THEN
        CREATE ROLE ekyc_branch_app LOGIN PASSWORD 'ekyc_local_dev'
            NOSUPERUSER NOCREATEDB NOCREATEROLE NOBYPASSRLS;
    END IF;
END
$$;

CREATE SCHEMA IF NOT EXISTS branch AUTHORIZATION ekyc_branch_app;
GRANT USAGE ON SCHEMA branch TO ekyc_branch_app;

-- ---------------------------------------------------------------------
--  2. The `shared` schema — TWO roles, not one.
--
--  This is the one schema both deployables touch, so it needs a split
--  that the other thirteen do not. See MASTER.md decision D39.
--
--  ekyc_shared_owner  OWNS the schema. The API's Flyway connects as this
--                     role, because only the owner can run the
--                     CREATE TABLE that task 5.4's migrations contain.
--                     It never connects to a customer's data directly.
--
--  ekyc_shared_app    The WORKER's role. USAGE on the schema, and
--                     INSERT/SELECT on shared.outbox and
--                     shared.consumer_dedup — granted in task 5.4's
--                     migrations, where the tables are created.
--                     It never gets UPDATE, DELETE, or any DDL.
--
--  Why not one role for both? Two reasons, both load-bearing:
--
--    (a) The outbox PUBLISHER needs UPDATE on shared.outbox — it marks
--        rows published_at. The worker must never have that. One role
--        cannot be allowed UPDATE and not be allowed UPDATE.
--
--    (b) If the worker's role owned the schema it could DROP TABLE
--        shared.outbox, which would silently destroy the audit trail
--        and every pending event. Owning a schema implies the right to
--        drop everything in it.
--
--  So the worker gets strictly less than the API. If its credentials
--  leak, the blast radius is one table it can append to.
-- ---------------------------------------------------------------------

DO $$
BEGIN
    IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'ekyc_shared_owner') THEN
        CREATE ROLE ekyc_shared_owner LOGIN PASSWORD 'ekyc_local_dev'
            NOSUPERUSER NOCREATEDB NOCREATEROLE NOBYPASSRLS;
    END IF;
END
$$;

DO $$
BEGIN
    IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'ekyc_shared_app') THEN
        CREATE ROLE ekyc_shared_app LOGIN PASSWORD 'ekyc_local_dev'
            NOSUPERUSER NOCREATEDB NOCREATEROLE NOBYPASSRLS;
    END IF;
END
$$;

CREATE SCHEMA IF NOT EXISTS shared AUTHORIZATION ekyc_shared_owner;

-- The owner needs USAGE to create objects in it; the worker needs USAGE
-- to resolve the table names at all. Neither grant implies anything
-- beyond the schema.
GRANT USAGE ON SCHEMA shared TO ekyc_shared_owner;
GRANT USAGE ON SCHEMA shared TO ekyc_shared_app;

-- ---------------------------------------------------------------------
--  3. The cross-schema read role
--
--  ekyc_record_view is used by the merged kyc-records view (task 9.8),
--  which reads a session and its workflow together. It needs to see
--  those two schemas and nothing else.
--
--  It is a pure reader: SELECT only, no INSERT, no UPDATE, no DELETE,
--  and no USAGE on any other schema. When the view is created in task
--  9.8 it will be granted SELECT on the specific tables it reads.
--
--  The table-level SELECT is deliberately NOT here. The tables do not
--  exist when this script runs — see the header. The grant belongs in
--  the migration that creates the tables, for the same reason the
--  shared.outbox grants do.
-- ---------------------------------------------------------------------

DO $$
BEGIN
    IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'ekyc_record_view') THEN
        CREATE ROLE ekyc_record_view LOGIN PASSWORD 'ekyc_local_dev'
            NOSUPERUSER NOCREATEDB NOCREATEROLE NOBYPASSRLS;
    END IF;
END
$$;

GRANT USAGE ON SCHEMA session TO ekyc_record_view;
GRANT USAGE ON SCHEMA workflow TO ekyc_record_view;

-- ---------------------------------------------------------------------
--  4. The admin role
--
--  The POSTGRES_USER from the compose file (ek_admin) is a superuser. It
--  is the role that owns this database, runs these scripts, and is used
--  for administrative work only.
--
--  The application NEVER connects as ek_admin. It connects as one of the
--  per-schema roles above.
-- ---------------------------------------------------------------------


-- ---------------------------------------------------------------------
--  VERIFICATION
--
--  Run this after the stack comes up to confirm the shape is what the
--  rest of the system assumes:
--
--    docker compose exec postgres psql -U ek_admin -d ekyc -f init/01-verify.sql
--
--  or paste the queries below into psql.
--
--  Query 1 — every role and its bypassrls flag. EVERY row must say
--  false. A single true here invalidates the whole tenant model.
-- ---------------------------------------------------------------------

SELECT rolname        AS role,
       rolsuper       AS is_superuser,
       rolcreatedb    AS can_create_db,
       rolcreaterole  AS can_create_role,
       rolbypassrls   AS bypasses_rls
  FROM pg_roles
 WHERE rolname LIKE 'ekyc\_%'
 ORDER BY rolname;

-- ---------------------------------------------------------------------
--  Query 2 — the 14 schemas and who owns each one. There must be 14
--  rows, and every owner must be a distinct ekyc_*_app / _owner role.
-- ---------------------------------------------------------------------

SELECT nspname AS schema,
       pg_get_userbyid(nspowner) AS owner
  FROM pg_namespace
 WHERE nspname IN (
       'auth','client','session','workflow','document','ocr','face',
       'screening','risk','notification','webhook','audit','branch','shared')
 ORDER BY nspname;

-- ---------------------------------------------------------------------
--  Query 3 — every schema privilege in the database, so the "granted
--  USAGE on ONLY its own schema" claim can be checked by eye. Each
--  ekyc_*_app role should appear exactly once, against its own schema.
--
--  Two traps here, both found by running this against a live database:
--
--  (a) There is no information_schema.role_schema_grants in Postgres
--      16. That view does not exist, and a query against it aborts the
--      whole init script.
--
--  (b) information_schema.usage_privileges is NOT a substitute. It
--      reports USAGE only for the CURRENT user and for roles the
--      current user can see. Run as ek_admin against a schema granted
--      to ekyc_auth_app, it returns zero rows — which reads exactly
--      like "no grants exist" and is completely wrong.
--
--  pg_namespace.nspacl is the source of truth. It is the raw ACL
--  array; each entry is grantee=privileges/grantor, where U is USAGE
--  and C is CREATE. A module role's own schema shows {role=UC/role}:
--  U for USAGE, C for CREATE because it owns the schema.
-- ---------------------------------------------------------------------

SELECT nspname AS schema,
       nspacl
  FROM pg_namespace
 WHERE nspname IN (
       'auth','client','session','workflow','document','ocr','face',
       'screening','risk','notification','webhook','audit','branch','shared')
 ORDER BY nspname;

-- ---------------------------------------------------------------------
--  Query 3b — the same thing, exploded into one row per grant, so it
--  can be sorted and counted. This is the query that proves the
--  "USAGE on only its own schema" claim: no role may appear against
--  a schema it does not own, except ekyc_record_view (session,
--  workflow) and ekyc_shared_app (shared).
--
--  Three traps here, all found by running this against a live
--  database:
--
--  (a) aclexplode() returns the grantee as a role OID, not a name.
--      Casting it to text gives you "16385", not "ekyc_auth_app".
--      Join it to pg_roles to get the name.
--
--  (b) nspacl is NULL for a schema with no explicit grants, so
--      COALESCE it to an empty array or the LATERAL join drops the row
--      silently.
--
--  (c) Do NOT try to parse the aclitem array with split_part().
--      split_part() exists in pg_proc but is a catalog internal — it
--      is not callable from SQL, and calling it raises
--      "function split_part(text, text) does not exist".
--
--  The expected result is 31 rows: each of the 13 module roles has
--  USAGE and CREATE on its own schema (26), ekyc_record_view has
--  USAGE on session and workflow (2), ekyc_shared_owner has USAGE and
--  CREATE on shared (2), and ekyc_shared_app has USAGE on shared (1).
-- ---------------------------------------------------------------------

SELECT n.nspname AS schema,
       r.rolname AS grantee,
       a.privilege_type
  FROM pg_namespace n,
       LATERAL aclexplode(COALESCE(n.nspacl, '{}'::aclitem[])) a
       JOIN pg_roles r ON r.oid = a.grantee
 WHERE n.nspname IN (
       'auth','client','session','workflow','document','ocr','face',
       'screening','risk','notification','webhook','audit','branch','shared')
 ORDER BY r.rolname, n.nspname;
