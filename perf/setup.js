// =====================================================================
// k6 setup — the credentials every scenario runs on.
//
// WHY A SETUP STEP EXISTS AT ALL
// =====================================================================
// Three of the four endpoints MASTER.md 10.5 names need a live credential,
// and none of them can be minted by the scenario itself without measuring
// the wrong thing:
//
//   - `/api/v1/**` needs an API key (`X-API-Key`), which is created by a
//     STAFF route (`/dashboard/v1/client/api-keys`), so the suite cannot
//     mint one per iteration without logging in as a member of staff and
//     then measuring the login as part of the load.
//   - `/verify/v1/**` needs a session token (`X-Session-Token`), which comes
//     from exchanging the handoff code that session creation returns. If the
//     scenario created its own session first, the measured latency would be
//     the SUM of two operations, and the report's "session creation" number
//     would be a fiction.
//
// So the credentials are minted ONCE, here, and the scenarios measure only
// the operation they are named for.
//
// THE HEADERS ARE NOT INTERCHANGEABLE, AND THE REPO IS INCONSISTENT ABOUT IT
// =====================================================================
// `docs/pilot-integration-guide.md` and `ekyc-web/src/api/client.ts` both
// say `Authorization: Bearer <token>`. The code says otherwise, and the
// code is authoritative:
//
//   `ekyc-api/.../gateway/JwtAuthenticationFilter.java:108`
//       public static final String SESSION_TOKEN_HEADER = "X-Session-Token";
//
//   `ekyc-api/.../gateway/ApiKeyAuthenticationFilter.java`
//       X-API-Key  ->  TenantIdentity, applies to /api/v1/**
//       X-Session-Token -> TenantIdentity, applies to /verify/v1/**
//
// There is also NO tenant header. The tenant is derived from the
// credential: `TenantContextInterceptor` calls
// `set_config('app.client_id', <clientId>, true)` from the principal. A
// `X-Tenant-Id` header would be ignored.
//
// CONFIG VERSION — WHY IT IS PUBLISHED HERE
// =====================================================================
// `POST /api/v1/kyc-sessions` throws `NoPublishedConfigVersion` when the
// tenant has no published config version, so a freshly seeded tenant cannot
// create a session at all. The version is published here, once, with the
// minimum the API will accept:
//
//   - `PHONE_OTP` enabled, required, position 0  (a floor, not a choice)
//   - `BRANCH_DETAILS` enabled, required            (a floor, not a choice)
//   - `ID_VERIFICATION`, `LIVENESS`, `FACE_MATCH` enabled and required,
//     each depending on the previous one, so the step endpoint has a
//     legitimate ordered path to walk.
//
// The risk config needs `version >= 1`, a non-null factors list and a
// non-null thresholds list. The thresholds here are placeholders with the
// right SHAPE; the performance suite measures the platform's mechanics and
// not the bank's risk appetite, and the report says so.
//
// WHAT THIS RETURNS
// =====================================================================
//   {
//     tenants: [{ clientId, apiKey }],        // for /api/v1/**
//     sessions: [{ clientId, sessionToken }],  // for /verify/v1/**
//     phoneNumbers: [...]                      // distinct phones for the
//                                               // resume scenario
//   }
//
// The session tokens are minted against a pool of pre-created sessions so
// that the RESUME scenario is not bounded by session creation. The resume
// endpoint's own limiter is `resume-ip` at 10 requests/minute, and that
// bound is the honest one — it is measured, not engineered around.
// =====================================================================

import http from 'k6/http';
import { check, fail, sleep } from 'k6';

const BASE_URL = __ENV.BASE_URL || 'http://localhost:8080';

// How many sessions to pre-create per tenant.
//
// The step scenario WALKS a session through the journey, and each session
// yields exactly 5 measured step submissions (one per step type), so the
// pool has to be big enough to keep the step scenario fed for the whole
// run. At 60 sessions per tenant and 5 steps each, that is 300 measured
// step submissions per tenant — 900 in total across three tenants.
//
// THE SETUP'S OWN CALLS ARE CHARGED TO THE SAME IP QUOTA AS THE LOAD RUN,
// and the limiter's `Retry-After` is a FLAT 60 SECONDS — it does not tell
// the caller how much of its quota is left. So a setup that crosses the
// 300/min ip limit does not lose a little time, it loses a FULL MINUTE per
// crossing. Creating 180 sessions (360 calls: one creation and one handoff
// exchange each) crosses it twice, and two crossings cost two minutes of
// sleeping.
//
// That is why the pool size is set from the RUN'S OWN BUDGET rather than
// from a comfortable default, and why the run's limits are raised through
// the environment (see the README in this directory). The setup and the
// load run must be measured against the SAME configuration — a setup that
// quietly ran against different limits than the load would be measuring a
// differently-configured platform from the one the report describes.
//
// The pool is sized so that the whole run's step demand is covered with
// headroom, and so that the setup's own call count stays inside ONE
// limiter window.
const SESSIONS_PER_TENANT = Number(__ENV.PERF_SESSIONS_PER_TENANT || 60);

// How many sessions to pre-create for the RECORD scenario. The merged view
// is read with an API key, not a session token, so it needs no session — but
// it needs ROWS to read, and rows only exist for sessions that were
// created. Those come from the session-creation scenario itself.
const NO_QUESTIONNAIRE = null;

// ---------------------------------------------------------------------
// RETRYING THROUGH THE RATE LIMITER
// ---------------------------------------------------------------------
// The setup step itself talks to the API, and every one of those calls
// is charged to the ip quota — the same 300/min that the load run will
// spend. Creating 200 sessions and publishing 3 config versions is more
// than 300 calls, so the setup WILL hit the limit.
//
// The right response is to WAIT, not to fail: the limiter's window is
// 60 seconds and its `Retry-After` header says exactly how long. So a
// 429 is honoured by sleeping for the advertised interval and trying
// again, up to a bounded number of attempts.
//
// This is also why the setup publishes the config version only ONCE per
// tenant rather than once per run: the version is already published and
// active, so publishing another one would be both wasteful and a
// needless call against the quota.
//
// The alternative — raising the limits for the setup — would mean the
// setup was measuring a differently-configured platform from the one
// the load run measures, which is the kind of drift that produces a
// report nobody can trust.

const MAX_429_RETRIES = 12;

// ---------------------------------------------------------------------
// THE SIGNATURE IS FOUR ARGUMENTS, AND GETTING IT WRONG IS SILENT
// ---------------------------------------------------------------------
// k6's `http.request` is `http.request(method, url, body, params)` — the
// BODY is the third argument and the params (which carry the headers)
// are the FOURTH.
//
// Passing the params in the third position does NOT throw. It sends the
// headers object as the REQUEST BODY and sends no credential at all, so
// every call comes back 401 `auth.invalid_credentials` — which reads
// exactly like "the API key is wrong" rather than "the call was
// malformed". The trap is worth naming because the failure looks like a
// credential problem and sends you looking in the wrong place.
//
// The 2-argument convenience forms have a DIFFERENT shape again:
// `http.get(url, params)` and `http.post(url, body, params)` — there the
// params ARE the second argument, and for `http.get` the headers are the
// params themselves. This helper uses the 4-argument form throughout so
// that every call site has exactly one shape.
function requestWithRetry(method, url, body, headers) {
  let attempt = 0;

  while (attempt <= MAX_429_RETRIES) {
    const res = http.request(method, url, body, { headers });

    if (res.status !== 429) {
      return res;
    }

    // Honour the limiter's own advice. `Retry-After` is in seconds.
    let waitSeconds = 5;
    const retryAfter = res.headers['Retry-After'];
    if (retryAfter) {
      const parsed = parseInt(retryAfter, 10);
      if (!Number.isNaN(parsed) && parsed > 0) {
        waitSeconds = parsed;
      }
    }

    attempt += 1;
    console.log(
      `setup: ${method} ${url} hit the rate limiter (429); waiting ${waitSeconds}s ` +
      `(attempt ${attempt}/${MAX_429_RETRIES})`,
    );
    sleep(waitSeconds * 1000);
  }

  return http.request(method, url, body, { headers });
}

function configPayload() {
  return {
    version: 1,
    modules: [
      { stepType: 'PHONE_OTP', enabled: true, required: true, position: 0, dependsOn: [], failurePolicy: null },
      { stepType: 'ID_VERIFICATION', enabled: true, required: true, position: 1, dependsOn: ['PHONE_OTP'], failurePolicy: null },
      { stepType: 'LIVENESS', enabled: true, required: true, position: 2, dependsOn: ['ID_VERIFICATION'], failurePolicy: null },
      { stepType: 'FACE_MATCH', enabled: true, required: true, position: 3, dependsOn: ['LIVENESS'], failurePolicy: null },
      { stepType: 'BRANCH_DETAILS', enabled: true, required: true, position: 4, dependsOn: [], failurePolicy: null },
    ],
    risk: {
      version: 1,
      factors: [
        { name: 'ocr_confidence', source: 'AUTOMATIC', weight: 0.4 },
        { name: 'document_quality', source: 'AUTOMATIC', weight: 0.3 },
        { name: 'maker_assessment', source: 'MAKER_COMPLETED', weight: 0.3 },
      ],
      thresholds: [
        { band: 'LOW', grade: 'LOW', minimumScore: 0.0 },
        { band: 'MEDIUM', grade: 'MEDIUM', minimumScore: 0.4 },
        { band: 'HIGH', grade: 'HIGH', minimumScore: 0.7 },
      ],
    },
    questionnaire: NO_QUESTIONNAIRE,
  };
}

function publishConfigVersion(apiKey) {
  // PUBLISH ONLY IF THE TENANT DOES NOT ALREADY HAVE AN ACTIVE VERSION.
  //
  // `POST /api/v1/kyc-sessions` refuses with `NoPublishedConfigVersion`
  // when the tenant has no PUBLISHED version, so one is needed. But
  // publishing a fresh one on every run would spend two calls per tenant
  // against the ip quota for no benefit — the tenant already has an
  // active version from the previous run.
  //
  // `GET /api/v1/client/config-versions/active` is the cheap check: one
  // call, and an empty success (`data: null`) when there is none. That
  // empty success is a real shape in this API and not an error —
  // `ClientController` answers it with `ApiResponse.empty(requestId)`.
  const active = requestWithRetry(
    'GET',
    `${BASE_URL}/api/v1/client/config-versions/active`,
    null,
    { 'X-API-Key': apiKey },
  );

  if (active.status === 200) {
    let existing = null;
    try {
      existing = active.json().data;
    } catch (e) {
      existing = null;
    }
    if (existing && existing.id) {
      return existing.id;
    }
  }

  const create = requestWithRetry(
    'POST',
    `${BASE_URL}/api/v1/client/config-versions`,
    JSON.stringify({ payload: configPayload() }),
    { 'X-API-Key': apiKey, 'Content-Type': 'application/json' },
  );

  if (create.status !== 200 && create.status !== 201) {
    fail(`config version create failed: HTTP ${create.status} — ${create.body}`);
  }

  let versionId;
  try {
    const parsed = create.json();
    versionId = parsed.data && (parsed.data.id || parsed.data.versionId);
  } catch (e) {
    fail(`config version create returned non-JSON: ${create.body}`);
  }

  if (!versionId) {
    fail(`config version create returned no id: ${create.body}`);
  }

  const publish = requestWithRetry(
    'POST',
    `${BASE_URL}/api/v1/client/config-versions/${versionId}/publish`,
    null,
    { 'X-API-Key': apiKey },
  );

  if (publish.status !== 200 && publish.status !== 204) {
    fail(`config version publish failed: HTTP ${publish.status} — ${publish.body}`);
  }

  return versionId;
}

function createSession(apiKey, customerReference, email) {
  const res = requestWithRetry(
    'POST',
    `${BASE_URL}/api/v1/kyc-sessions`,
    JSON.stringify({ customerReference, customerEmail: email }),
    { 'X-API-Key': apiKey, 'Content-Type': 'application/json' },
  );

  if (res.status !== 201) {
    fail(`session creation failed: HTTP ${res.status} — ${res.body}`);
  }

  return res.json().data;
}

function exchangeHandoffCode(handoffCode) {
  // `POST /api/v1/sessions/exchange` is on the API-key EXEMPT list, so it
  // needs no credential at all — just the handoff code.
  const res = requestWithRetry(
    'POST',
    `${BASE_URL}/api/v1/sessions/exchange`,
    JSON.stringify({ handoffCode }),
    { 'Content-Type': 'application/json' },
  );

  if (res.status !== 200) {
    fail(`handoff exchange failed: HTTP ${res.status} — ${res.body}`);
  }

  const parsed = res.json();
  return parsed.data ? parsed.data.sessionToken : null;
}

// `open()` is only available in the INIT stage — the global scope — and not
// inside `setup()`. So the tenant file is read here, at module load, and the
// parsed result is handed to `setup()` through the module scope.
const TENANT_FILE = JSON.parse(open(__ENV.TENANTS_FILE || './tenants.json'));

export function setup() {
  const tenantFile = TENANT_FILE;

  const tenants = [];
  const sessions = [];
  const phoneNumbers = [];

  // The pool must hold AT LEAST ONE SESSION PER VU, or the step
  // scenario cannot hand each VU its own session and two VUs will race
  // for the same step.
  //
  // The step scenario strides through the pool by the VU count, so a
  // pool smaller than the VU count means the stride wraps onto sessions
  // another VU already holds. The result is a scattering of `422
  // session.step_already_completed` — the platform correctly refusing a
  // step that had already been established — which dilutes the step
  // percentiles with refusals.
  //
  // So the pool is RAISED to the VU count if it is too small, rather
  // than letting the run produce a step percentile that is really a
  // mixture of the platform's latency and the platform's refusals.
  const vuCount = Number(__ENV.PERF_MAX_VUS || 60);
  const tenantCount = tenantFile.tenants.length;
  const minPerTenant = Math.ceil(vuCount / Math.max(1, tenantCount));
  const sessionsPerTenant = Math.max(SESSIONS_PER_TENANT, minPerTenant);

  if (sessionsPerTenant !== SESSIONS_PER_TENANT) {
    console.log(
      `setup: raising the session pool from ${SESSIONS_PER_TENANT} to ${sessionsPerTenant} ` +
      `per tenant, because ${vuCount} VUs need at least ${minPerTenant} sessions each ` +
      `to walk disjoint journeys`,
    );
  }

  for (let t = 0; t < tenantFile.tenants.length; t++) {
    const tenant = tenantFile.tenants[t];
    publishConfigVersion(tenant.apiKey);
    tenants.push({ clientId: tenant.clientId, apiKey: tenant.apiKey });

    for (let s = 0; s < sessionsPerTenant; s++) {
      const ref = `perf-${t}-${s}-${Date.now()}`;
      const created = createSession(tenant.apiKey, ref, `perf+${t}+${s}@example.test`);
      const token = exchangeHandoffCode(created.handoffCode);

      if (!token) {
        fail(`handoff exchange returned no session token for ${ref}`);
      }

      sessions.push({ clientId: tenant.clientId, sessionToken: token, sessionId: created.sessionId });

      // A distinct phone per session. The resume endpoint keys its
      // `resume-session` quota on the session, and `resume-ip` on the IP —
      // and every request from this host shares one IP. Distinct phones
      // keep the session-scoped quota from being the accidental subject of
      // the test.
      phoneNumbers.push(`+8801${String(700000000 + t * 1000 + s).slice(0, 9)}`);
    }
  }

  const healthy = check(null, {
    'tenants seeded': () => tenants.length > 0,
    'sessions minted': () => sessions.length > 0,
  });

  if (!healthy) {
    fail('setup did not produce usable credentials');
  }

  return { tenants, sessions, phoneNumbers };
}

// A helper the scenarios import: pick a credential for the current VU.
// Splitting the pools by VU index keeps one VU's traffic off one tenant's
// quota, which is what makes the per-tenant limit a measured number rather
// than an artefact of the harness.
export function pickTenant(tenants, vuId) {
  return tenants[vuId % tenants.length];
}

export function pickSession(sessions, vuId) {
  return sessions[vuId % sessions.length];
}
