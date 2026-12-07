-- =====================================================================
--  init/03-api-metrics-roles.sql
--
--  THE API'S METRICS-DISCOVERY ROLE — task 9.13b.
--
--  -------------------------------------------------------------------
--  AND THE API'S MIGRATIONS CREATE THESE ROLES TOO
--
--  The API owns a migration location, `db/migration/roles`, that creates
--  `ekyc_session_metrics` and `ekyc_session_sweeper` if they are missing
--  — and it runs that location BEFORE every other migration, because
--  two of the session migrations own SECURITY DEFINER functions to these
--  roles and refuse to run without them.
--
--  WHY THAT IS NOT REDUNDANT. This file runs ONCE, on the first boot of
--  an EMPTY data directory. A deployment whose database was created
--  BEFORE a role was added here will never run that part of this script
--  again — so the role never appears, and the migration fails with:
--
--    ERROR:  role "ekyc_session_sweeper" does not exist
--
--  Measured, not assumed: a database built from this file as it stood
--  before the sweeper was added has `ekyc_session_metrics` and not
--  `ekyc_session_sweeper`, and V20 applied to it verbatim fails exactly
--  that way. The deployment cannot be fixed by `docker compose down -v` —
--  that drops the database, and a real deployment's database holds the
--  bank's customers' sessions.
--
--  SO THE TWO MUST AGREE, AND THEY DO: the migration creates the roles
--  with the SAME attributes as below, and both this file's guard and the
--  migrations' own guards then assert the properties on whatever exists.
--  If they ever disagree, the guard refuses — which is the point of a
--  guard.
--
--  **THIS FILE IS STILL THE RIGHT PLACE FOR THE ROLES.** A database
--  should never need a migration to become correct: this script is what
--  the database is BUILT with, and the migration is what repairs a
--  database that was built before the role existed. The migration is the
--  safety net, not the mechanism.
--
--  -------------------------------------------------------------------
--  WHY THIS FILE EXISTS AND WHY IT IS SEPARATE FROM 02-worker-roles.sql
--
--  Task 9.13 asks for dashboards that answer operational questions, and
--  one of them is "how many KYC journeys are in flight right now?".
--
--  The answer is a COUNT over session.kyc_sessions, across every tenant.
--  And that count is exactly what the platform's RLS model refuses to
--  give away:
--
--    SELECT count(*) FROM session.kyc_sessions;
--
--  returns ZERO ROWS — not an error, zero rows — for the API's own
--  session role. The table carries a default-deny RLS policy over
--  client_id with FORCE ROW LEVEL SECURITY, and every role in the
--  platform is NOSUPERUSER NOBYPASSRLS. A statement with no tenant
--  context matches nothing.
--
--  That is the policy working. It is also the reason the dashboard
--  panel would otherwise be permanently empty — and an empty panel and
--  a broken panel look identical to whoever is on call.
--
--  The file is separate from the worker's roles because the roles are
--  different: those belong to the worker, this one belongs to the API.
--  The PATTERN is the same, and the pattern is described below.
--
--  -------------------------------------------------------------------
--  THE PATTERN — AND WHY IT IS THE SAME ONE THE WORKER USES
--
--  Task 5.10 needed "the tenants that have audit rows" and hit the same
--  wall. Its answer was ekyc_audit_discovery: a NOLOGIN role with
--  BYPASSRLS, owning a function that returns a list of uuids, with
--  NOLOGIN being the load-bearing part.
--
--  This role follows the same pattern, for the same reason, with one
--  difference in what it exposes:
--
--    ekyc_audit_discovery  returns DISTINCT client_ids — an IDENTIFIER.
--    ekyc_session_metrics returns COUNTS — a NUMBER.
--
--  The difference matters. An identifier is one step away from a row:
--  given a client_id, a reader can ask every other question about that
--  tenant's data. A count is not — it says how many, not which, and it
--  cannot be inverted into anything.
--
--  -------------------------------------------------------------------
--  WHY THE API'S OWN ROLE CANNOT SIMPLY BE GIVEN BYPASSRLS
--
--  Because ekyc_session_app is the role that READS and WRITES session
--  rows for every tenant's live journey. Giving it BYPASSRLS would let
--  the API read every tenant's customer journeys — names, phone
--  ciphertexts, session token hashes — with no tenant context at all.
--  A bug in a single query would become a cross-tenant data leak
--  instead of an empty result set.
--
--  The platform's rule is that a role with power beyond its own
--  tenant's data must not be able to CONNECT. This role cannot.
--
--  -------------------------------------------------------------------
--  THE FOUR NARROWNESSES, WHICH ARE WHAT MAKE THE EXCEPTION SAFE
--
--    1. NOLOGIN. It cannot be connected to AT ALL. Postgres refuses
--       with "role is not permitted to log in". Nothing in the
--       application, in a migration, or in a psql session can use it as
--       a credential. It exists only to OWN a function.
--    2. It holds SELECT on session.kyc_sessions and NOTHING ELSE — no
--       INSERT, no UPDATE, no DELETE, and no USAGE on any other
--       schema.
--    3. The function it owns takes NO parameters and returns only
--       counts. There is no way to ask it a question about a row's
--       contents, and no way to use it to reach a row.
--    4. The API's own migration FAILS if this role ever gains a
--       privilege beyond SELECT on this one table, so the exception
--       cannot silently widen.
--
--  Point 1 is what makes point 2 safe. The role can read the table, but
--  there is no way to BE the role except through the function.
--
--  If a second BYPASSRLS role ever appears, this stops being a single
--  narrow exception and the platform's invariant needs revisiting.
--  That is why the verification block below names this role explicitly.
-- =====================================================================

-- ---------------------------------------------------------------------------
-- `ekyc_session_sweeper` — the SECOND BYPASSRLS role, and the one that WRITES.
--
-- Task 9.15 needs the platform to mark expired sessions ABANDONED. That is a
-- cross-tenant WRITE, and the API's own session role cannot perform it: the
-- table carries FORCE ROW LEVEL SECURITY and `ekyc_session_app` is
-- NOBYPASSRLS, so an unscoped UPDATE matches ZERO ROWS and writes nothing,
-- silently. The sweep would report "swept 0 sessions" forever.
--
-- So it needs a role like the one above -- NOLOGIN, BYPASSRLS, reachable only
-- through a function it owns -- and it is a SEPARATE role rather than a wider
-- `ekyc_session_metrics`, for two reasons that are both load-bearing:
--
--   1. `ekyc_session_metrics` is documented as a READ-ONLY discovery role --
--      "COUNTS, not rows and not identifiers". Its whole safety argument is
--      that it can do nothing but count. Giving it UPDATE would change the
--      character of the role, and the argument would have to be rewritten.
--
--   2. The migration `V14__create_session_metrics_function.sql` asserts that
--      the metrics role "must own exactly one function". That is a migration
--      that has ALREADY BEEN APPLIED, and an applied migration's checksum
--      cannot change without Flyway refusing to run. So the assertion cannot
--      be edited -- the correction has to be forward-only, in a new migration
--      with a new role and a new guard.
--
-- `V20__create_abandonment_sweep_function.sql` therefore owns this role and
-- asserts its own guard: NOLOGIN, BYPASSRLS, exactly SELECT and UPDATE on
-- `session.kyc_sessions`, nothing anywhere else, and exactly one owned
-- function.
-- ---------------------------------------------------------------------------
DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'ekyc_session_sweeper') THEN
    CREATE ROLE ekyc_session_sweeper NOLOGIN
      NOSUPERUSER NOCREATEDB NOCREATEROLE BYPASSRLS;
  END IF;
END $$;

DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'ekyc_session_metrics') THEN
    CREATE ROLE ekyc_session_metrics NOLOGIN
      NOSUPERUSER NOCREATEDB NOCREATEROLE BYPASSRLS;
  END IF;
END $$;

-- USAGE on the session schema IS granted to it — it is REQUIRED, not a convenience.
--
-- A function's body executes with the privileges of its OWNER, and the body's
-- `session.kyc_sessions` reference has to be resolved against the `session`
-- schema by that owner. Without USAGE the function fails at runtime with
-- "permission denied for schema session" — for EVERY caller, including the
-- API's own session role, which does have USAGE itself.
--
-- This is the exact failure the audit discovery role hit, and the exact fix.
GRANT USAGE ON SCHEMA session TO ekyc_session_metrics;

-- USAGE on the session schema is granted to the sweeper for the same reason --
-- a SECURITY DEFINER function's body executes with its OWNER's privileges, so
-- the body has to be able to resolve `session.kyc_sessions` against the
-- `session` schema. Without it the function fails at runtime with
-- "permission denied for schema session" -- for EVERY caller.
GRANT USAGE ON SCHEMA session TO ekyc_session_sweeper;

-- ---------------------------------------------------------------------------
-- Verify. Do not report success without re-reading the database — a script
-- that says "created the role" while the database has no such role is worse
-- than one that fails.
-- ---------------------------------------------------------------------------
DO $$
DECLARE
  metrics_bypassrls boolean;
  metrics_superuser boolean;
  metrics_canlogin boolean;
  sweeper_bypassrls boolean;
  sweeper_superuser boolean;
  sweeper_canlogin boolean;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'ekyc_session_metrics') THEN
    RAISE EXCEPTION 'ekyc_session_metrics is missing after init';
  END IF;

  -- BYPASSRLS is the entire reason the role exists — it has to read past the
  -- default-deny RLS policy to count across tenants.
  SELECT rolbypassrls, rolsuper, rolcanlogin
    INTO metrics_bypassrls, metrics_superuser, metrics_canlogin
    FROM pg_roles
   WHERE rolname = 'ekyc_session_metrics';

  IF NOT metrics_bypassrls THEN
    RAISE EXCEPTION
      'ekyc_session_metrics MUST have BYPASSRLS — it exists solely to own the '
      'session-count function, which has to read past the default-deny RLS policy';
  END IF;

  -- A superuser would be far more power than the count needs, and would
  -- defeat the point of keeping the exception narrow.
  IF metrics_superuser THEN
    RAISE EXCEPTION
      'ekyc_session_metrics must NOT be a superuser — BYPASSRLS is the whole of the '
      'power it needs, and a superuser would defeat the point of a narrow exception';
  END IF;

  -- The NOLOGIN part is what makes the whole exception safe. The role holds
  -- SELECT on session.kyc_sessions because its function's body executes with
  -- the owner's privileges. That is only acceptable because there is no way
  -- to BE this role.
  IF metrics_canlogin THEN
    RAISE EXCEPTION
      'ekyc_session_metrics must be NOLOGIN — it exists only to own the '
      'session-count function. A LOGIN-capable BYPASSRLS role could read every '
      'tenant''s session rows directly, and the function''s narrowness would be a '
      'promise rather than a fact';
  END IF;

  -- -------------------------------------------------------------------
  -- The sweeper's own properties. Same three questions, asked of the
  -- second BYPASSRLS role, because it is a second way to reach session rows
  -- and its narrowness has to be a fact too.
  -- -------------------------------------------------------------------
  SELECT rolbypassrls, rolsuper, rolcanlogin
    INTO sweeper_bypassrls, sweeper_superuser, sweeper_canlogin
    FROM pg_roles
   WHERE rolname = 'ekyc_session_sweeper';

  IF NOT sweeper_bypassrls THEN
    RAISE EXCEPTION
      'ekyc_session_sweeper MUST have BYPASSRLS — it exists solely to own the '
      'abandonment-sweep function, which has to reach expired sessions across '
      'every tenant';
  END IF;

  IF sweeper_superuser THEN
    RAISE EXCEPTION
      'ekyc_session_sweeper must NOT be a superuser — BYPASSRLS on one table is '
      'the whole of the power it needs, and a superuser would defeat the point of '
      'a narrow exception';
  END IF;

  -- The NOLOGIN part. This role holds UPDATE, which is stronger than the
  -- metrics role's SELECT -- so the fact that it CANNOT BE CONNECTED TO is
  -- even more load-bearing here, not less.
  IF sweeper_canlogin THEN
    RAISE EXCEPTION
      'ekyc_session_sweeper must be NOLOGIN — it exists only to own the '
      'abandonment-sweep function. A LOGIN-capable BYPASSRLS role could mark any '
      'session in the platform ABANDONED, and the function''s narrowness would be '
      'a promise rather than a fact';
  END IF;
END $$;

SELECT rolname,
       rolsuper AS superuser,
       rolbypassrls AS bypassrls,
       rolcanlogin AS can_login
  FROM pg_roles
 WHERE rolname IN ('ekyc_session_metrics', 'ekyc_session_sweeper')
 ORDER BY rolname;
