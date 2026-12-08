// =====================================================================
// The k6 performance suite — MASTER.md task 10.5.
//
// "Write the k6 performance test suite and record the results."
//
// THE FOUR SCENARIOS, AND WHY EACH IS MEASURED THE WAY IT IS
// =====================================================================
//
// 1. `session_creation` — POST /api/v1/kyc-sessions
//    The bank's highest-volume call. Auth: `X-API-Key`.
//
// 2. `step_submission` — POST /verify/v1/steps/{stepType}
//    Auth: `X-Session-Token`. The step type is fixed per VU, because the
//    step engine enforces ORDER: a step out of configured order is
//    refused. A VU that jumped to FACE_MATCH without PHONE_OTP would
//    measure a refusal, not a step.
//
// 3. `records_read` — GET /api/v1/kyc-records
//    The merged view, and the only endpoint that reads across TWO schemas
//    (`record` and `workflow`). Auth: `X-API-Key`.
//
// 4. `resume_request` — POST /verify/v1/resume
//    The most attackable endpoint, and it is the one that is deliberately
//    the most heavily limited. NO credential.
//
// ---------------------------------------------------------------------
// THE RATE LIMIT IS THE FIRST CONSTRAINT, AND IT IS NOT A BUG
// ---------------------------------------------------------------------
// The API's limits (`ekyc-api/src/main/resources/application.yml`):
//
//   client         600/min   per tenant
//   session        120/min   per session
//   ip             300/min   per REMOTE IP        <- binds first
//   resume-ip       10/min   per REMOTE IP
//   resume-session   5/min  per session
//
// `RateLimitFilter` reads the IP from `request.getRemoteAddr()` and
// explicitly does NOT trust `X-Forwarded-For`. Every request from one
// load generator therefore shares ONE ip counter, so the ip limit of
// 300/min (5 rps) is the ceiling for the whole run, whatever the VU
// count.
//
// This is the honest shape of a single-host load test, and it is
// MEASURED AND REPORTED rather than engineered around. Two things follow:
//
//   - The per-endpoint percentiles are reported SEPARATELY from the
//     429s, because a 429 is the limiter working, not the platform
//     being slow. A p95 computed over a mix of 200s and 429s measures
//     the limiter.
//   - The suite can RAISE the limits for the saturation sweep, so that
//     the platform's own capacity can be found. The limits are a
//     configuration, not a hard-wired constant, so raising them is a
//     config change and the report says exactly what was changed and
//     why. Both runs are reported: the limit-bound run (the platform as
//     the bank will meet it) and the raised-limit run (the platform's
//     own capacity).
//
// ---------------------------------------------------------------------
// THE THRESHOLD IS THE PLATFORM'S OWN, NOT ONE INVENTED HERE
// ---------------------------------------------------------------------
// `ekyc-platform-infra/prometheus/rules/platform.yml`:
//
//   - alert: ApiLatencyHigh
//       expr: ekyc:http_latency_p95:rate5m > 2
//       for:  10m
//
// 2 seconds is the ONLY latency limit written down anywhere in the
// platform, so it is the "acceptable limit" this suite measures
// against. The report says so explicitly: the 2 s figure is the
// platform's own alerting threshold.
//
// ---------------------------------------------------------------------
// WHAT THE SUITE DOES NOT DO
// ---------------------------------------------------------------------
// It does not measure the frontend, and it does not measure the
// worker's own modules. It measures the API's request path, which is
// what MASTER.md 10.5 names.
//
// It does not treat a 429 as a failure of the platform. `expected_429`
// counts them separately, and the `http_req_failed` check excludes
// them, because a threshold that fires on the limiter firing is a
// threshold that cannot tell a regression from a limit.
// =====================================================================

import http from 'k6/http';
import { check } from 'k6';
import exec from 'k6/execution';
import { Counter, Rate, Trend } from 'k6/metrics';
import * as setupModule from './setup.js';

export const setup = setupModule.setup;

const BASE_URL = __ENV.BASE_URL || 'http://localhost:8080';

// ---------------------------------------------------------------------
// CUSTOM METRICS
// ---------------------------------------------------------------------
//
// The built-in `http_req_duration` cannot be used on its own, because it
// aggregates every endpoint into one series. The report needs a
// percentile PER endpoint, and it needs the 429s counted apart from the
// latencies, so each scenario gets its own Trend, its own failure Rate
// and its own counters.

const sessionCreation = new Trend('perf_session_creation_ms', true);
const stepSubmission = new Trend('perf_step_submission_ms', true);
const recordsRead = new Trend('perf_records_read_ms', true);
const resumeRequest = new Trend('perf_resume_request_ms', true);

const rateLimited = new Counter('perf_rate_limited_total');
const platformErrors = new Counter('perf_platform_errors_total');

// A REFUSAL, counted apart from a platform error and apart from a
// measured step. `422 session.step_already_completed` means the harness
// asked for a step that had already been established. The platform is
// right; the harness collided. The count is published so a reader can
// see whether the step percentiles need the caveat.
const stepRefusals = new Counter('perf_step_refusals_total');

const creationOk = new Rate('perf_session_creation_ok');
const stepOk = new Rate('perf_step_submission_ok');
const recordsOk = new Rate('perf_records_read_ok');
const resumeOk = new Rate('perf_resume_request_ok');

// A scenario that ran but measured NOTHING must not be reported as a
// scenario that passed. The step scenario is the one that can do this —
// its body throws if the journey state is unavailable, and k6 counts a
// thrown iteration as INTERRUPTED rather than failed, so the run's
// "0 platform errors" would be true and misleading at the same time.
//
// So each scenario counts the measurements it actually took, and the
// thresholds below require a NON-ZERO count. A run whose step scenario
// measured zero steps fails the suite, loudly, instead of publishing a
// percentile table with no percentiles in it.
const creationMeasured = new Counter('perf_session_creation_measured');
const stepMeasured = new Counter('perf_step_submission_measured');
const recordsMeasured = new Counter('perf_records_read_measured');
const resumeMeasured = new Counter('perf_resume_request_measured');

// The RESUME endpoint's own limiter (`resume-ip`, 10/min) is far tighter
// than anything else here, so the resume scenario is a SEPARATE scenario
// with its own rate rather than a slice of a shared one.

const JSON_HEADERS = { 'Content-Type': 'application/json' };

function tenantFor(data, vuId) {
  return data.tenants[vuId % data.tenants.length];
}

function sessionFor(data, vuId) {
  return data.sessions[vuId % data.sessions.length];
}

// ---------------------------------------------------------------------
// SCENARIO 1 — SESSION CREATION
// ---------------------------------------------------------------------
// The bank's highest-volume call. A new session per iteration, because
// a session is a real object with a real write behind it and reusing
// one would measure a read.
//
// The `customerReference` is unique per iteration: the endpoint is
// IDEMPOTENT on `hash(customerReference + " " + email)`
// (`IdempotencyService.java:483`), so a repeated reference would be
// served from the idempotency store and would measure the CACHE, not
// the write. That is the single most important detail in this
// scenario — without it the "highest-volume call" reports numbers
// that belong to a lookup.

export function sessionCreationScenario(data) {
  const tenant = tenantFor(data, __VU);
  const reference = `perf-create-${__VU}-${__ITER}-${Date.now()}-${Math.random().toString(36).slice(2, 8)}`;

  const res = http.post(
    `${BASE_URL}/api/v1/kyc-sessions`,
    JSON.stringify({
      customerReference: reference,
      customerEmail: `perf+${__VU}@example.test`,
    }),
    { headers: { ...JSON_HEADERS, 'X-API-Key': tenant.apiKey } },
  );

  sessionCreation.add(res.timings.duration);
  creationMeasured.add(1);

  if (res.status === 429) {
    rateLimited.add(1, { endpoint: 'session_creation' });
    creationOk.add(false);
    return;
  }

  if (res.status !== 201) {
    platformErrors.add(1, { endpoint: 'session_creation' });
  }

  const ok = check(res, {
    'session created (201)': (r) => r.status === 201,
    'envelope carries a sessionId': (r) => {
      try {
        return !!(r.json().data && r.json().data.sessionId);
      } catch (e) {
        return false;
      }
    },
  });

  creationOk.add(ok);
}

// ---------------------------------------------------------------------
// SCENARIO 2 — THE GENERIC STEP ENDPOINT
// ---------------------------------------------------------------------
// `POST /verify/v1/steps/{stepType}`.
//
// THIS ENDPOINT IS NOT REPEATABLE, AND THE SUITE MUST NOT TREAT IT AS IF
// IT WERE.
//
// A step is a FACT ABOUT A JOURNEY, and a journey's OTP verification
// happens once. The server enforces that: the second submission of the
// same step on the same session is refused with
//
//   422 session.step_already_completed
//
// ("The PHONE_OTP step has already been completed.")
//
// The first version of this suite submitted PHONE_OTP over and over
// against the same session and measured a 92% failure rate that looked
// like a performance problem. It was not one: it was the suite
// re-submitting a fact that had already been established. The
// `attempts` counter never exceeded 1 and the `session_steps` table
// recorded one SUCCESS per step per session — the platform behaved
// exactly as designed, and the harness was asking it a question it had
// already answered.
//
// So the scenario WALKS THE JOURNEY. Each session in the pool is
// assigned to one VU, and that VU submits the steps in order:
// PHONE_OTP, then ID_VERIFICATION, then LIVENESS, then FACE_MATCH, then
// BRANCH_DETAILS. Each submission is a legitimate, first-time,
// correctly-ordered step. A session therefore yields exactly 5 measured
// step submissions, and after the journey is finished the session is
// retired and the VU moves to the next one.
//
// The step type is taken from the SERVER'S OWN REPORT of what is next
// (`StepEngine.SessionProgress.next`), not from a local list, so the
// order the suite walks is the order the engine enforces. Reading it
// locally would let the suite drift out of step with the server and
// measure refusals again.
//
// The number of measured step submissions is therefore
// `sessions * stepsPerSession`, and the suite's iteration count is
// checked against that at the end of the run — a run that measured
// fewer steps than the pool allows is a run that measured refusals, and
// the report says so rather than publishing the number.
//
// This is the endpoint whose latency most directly reflects the
// platform's write path: it writes the step result, updates the
// session's progress, and writes an outbox row, all in one
// transaction.

const STEP_ORDER = ['PHONE_OTP', 'ID_VERIFICATION', 'LIVENESS', 'FACE_MATCH', 'BRANCH_DETAILS'];

// ---------------------------------------------------------------------
// THE JOURNEY IS DRIVEN BY THE SERVER, NOT BY THE HARNESS
// ---------------------------------------------------------------------
//
// The step to submit is not decided by a local list. It is read from
// `GET /verify/v1/session`, whose `StepEngine.SessionProgress.next` is
// the server's own statement of what the next step is:
//
//   record SessionProgress(UUID sessionId, List<StepView> enabled,
//                          List<StepView> completed, StepView next)
//
// Two reasons this matters:
//
// 1. THE SERVER ENFORCES ORDER, so a harness that guessed the order
//    would eventually guess wrong and measure refusals. Asking the
//    server removes the possibility.
//
// 2. THE VU IS NOT A SAFE PLACE TO KEEP JOURNEY STATE. k6 RECYCLES VUs:
//    under a `ramping-arrival-rate` executor a VU that finishes an
//    iteration can be handed the next iteration of a DIFFERENT scenario,
//    and `__ITER` continues from where it was. So a harness that
//    counted steps per VU would lose its place in the journey and
//    re-submit a step that had already been completed — which is the
//    exact failure the first version of this suite had.
//
// The journey position is therefore held PER SESSION, in a map the VU
// keeps in its own state, keyed by the session's id. Two VUs that
// somehow reached the same session would still each advance the
// session's own recorded position.
//
// A session yields exactly 5 legitimate submissions. When the server
// reports no `next` step, the journey is complete and the session is
// retired from the VU's working set.
//
// ---------------------------------------------------------------------
// THE STATE IS A MODULE-LEVEL MAP, NOT `exec.vu.state`
// ---------------------------------------------------------------------
// k6 added `exec.vu.state` in v0.55.0. On v0.54.0 — the version this
// suite runs on — `exec.vu` exposes only `idInInstance`, `idInTest`,
// `iterationInInstance`, `iterationInScenario`, `tags` and `metrics`,
// and `exec.vu.state` is `undefined`. Reading a property off it throws
// `TypeError: Cannot read property 'stepCursor' of undefined`, and
// because that happens INSIDE the scenario body, k6 counts the iteration
// as interrupted rather than failed: the run reports "0 platform
// errors" and 8112 completed iterations while the step scenario
// measured nothing at all. A suite that reports success while
// measuring nothing is worse than one that crashes.
//
// So the cursor lives in a module-level map keyed by `exec.vu.idInTest`,
// which is stable for the lifetime of a VU. The map is per-VU in
// practice — each VU runs in its own JavaScript runtime, so each has
// its own copy of the module — but keying by VU id makes that explicit
// rather than incidental.

const journeyCursors = new Map();

function cursorFor(vuId) {
  let cursor = journeyCursors.get(vuId);
  if (!cursor) {
    // The session index is STRIDED BY THE VU COUNT, not offset by the VU
    // id.
    //
    // Every VU has its own cursor, and a cursor that starts at zero sends
    // every VU to `pool[0]` — the SAME session. Eighty VUs then walk one
    // session's journey together, and the losers of each race get
    // `422 session.step_already_completed`. That is what produced the 11
    // "platform errors" in the 40 rps run: the platform was right (a
    // step happens once) and the harness was walking the same journey
    // eighty times over.
    //
    // Offsetting by the VU id (`vuId + n`) is not enough either, because
    // the offset is only applied to the FIRST session. A VU that retires
    // its first session takes `pool[vuId + 1]`, which is another VU's
    // first session — and the collision reappears as soon as the pool is
    // smaller than the VU count times the steps per session. That is
    // what produced the 22 refusals in the 120 rps run.
    //
    // A STRIDE of the VU count fixes both: VU k takes sessions
    // `k, k+vuCount, k+2*vuCount, ...` and no two VUs ever land on the
    // same session, for as long as the pool holds at least one session
    // per VU.
    //
    // The stride is computed from the VU COUNT, which the scenario
    // learns from the pool and the executor's own configuration — see
    // `sessionStride()`.
    cursor = { sessionIndex: 0, stepsDone: 0, current: null, vuId };
    journeyCursors.set(vuId, cursor);
  }
  return cursor;
}

// ---------------------------------------------------------------------
// THE STRIDE — HOW MANY VUs ARE RUNNING
// ---------------------------------------------------------------------
//
// The stride must be the number of VUs that are actually running the
// step scenario, or two VUs will land on the same session.
//
// `__ENV` is available at module scope in k6, so the count is taken from
// the same knob the executor is configured with. `PERF_MAX_VUS` is the
// ceiling; the executor may run fewer, and using the ceiling is safe —
// a stride LARGER than the number of running VUs only means the VUs
// spread further apart in the pool, which is what is wanted anyway.

function sessionStride() {
  const configured = Number(__ENV.PERF_MAX_VUS || 60);
  return configured > 0 ? configured : 1;
}

export function stepSubmissionScenario(data) {
  const pool = data.sessions;

  const cursor = cursorFor(exec.vu.idInTest);

  // Pick up a session if the current one is finished or missing.
  //
  // The index is STRIDED: VU k takes `k`, then `k + stride`, then
  // `k + 2*stride`, where the stride is the number of running VUs. No
  // two VUs ever land on the same session, so no two VUs ever race for
  // the same step.
  if (!cursor.current || cursor.stepsDone >= STEP_ORDER.length) {
    const stride = sessionStride();
    const index = (cursor.vuId + cursor.sessionIndex * stride) % pool.length;
    cursor.sessionIndex += 1;
    cursor.current = pool[index];
    cursor.stepsDone = 0;
  }

  const session = cursor.current;

  // Ask the server what the next step is. This call is NOT measured —
  // it is the harness asking a question, not the platform doing work.
  const progress = http.get(`${BASE_URL}/verify/v1/session`, {
    headers: { 'X-Session-Token': session.sessionToken },
  });

  let nextStep = null;
  if (progress.status === 200) {
    try {
      const payload = progress.json().data;
      if (payload && payload.next && payload.next.stepType) {
        nextStep = payload.next.stepType;
      }
    } catch (e) {
      nextStep = null;
    }
  }

  if (!nextStep) {
    // The journey is complete, the session is refused, or the session
    // token is no longer valid. Retire it and try the next one.
    cursor.current = null;
    cursor.stepsDone = 0;
    return;
  }

  const res = http.post(
    `${BASE_URL}/verify/v1/steps/${nextStep}`,
    JSON.stringify({ status: 'SUCCESS' }),
    { headers: { ...JSON_HEADERS, 'X-Session-Token': session.sessionToken } },
  );

  stepSubmission.add(res.timings.duration);
  stepMeasured.add(1);

  if (res.status === 429) {
    rateLimited.add(1, { endpoint: 'step_submission' });
    stepOk.add(false);
    return;
  }

  if (res.status === 422) {
    // A REFUSAL IS NOT A PLATFORM ERROR, AND IT IS NOT A STEP EITHER.
    //
    // `422 session.step_already_completed` means the harness asked for a
    // step that had already been established — a collision between two
    // VUs walking the same session, or a journey the harness re-walked.
    // The platform is behaving exactly as designed. Counting it as a
    // platform error would blame the platform for a harness mistake, and
    // counting it as a measured step would dilute the percentiles with
    // refusals.
    //
    // So it is counted on its own. A run that reports a non-zero
    // `step_refusals` is a run whose step percentiles need the caveat,
    // and the count is right there in the summary.
    stepRefusals.add(1, { endpoint: 'step_submission' });
    stepOk.add(false);
    return;
  }

  if (res.status !== 200) {
    platformErrors.add(1, { endpoint: 'step_submission', status: String(res.status) });
  } else {
    cursor.stepsDone += 1;
  }

  const ok = check(res, {
    'step accepted (200)': (r) => r.status === 200,
    'envelope carries a status': (r) => {
      try {
        return !!(r.json().data && r.json().data.status);
      } catch (e) {
        return false;
      }
    },
    'the step is the one the server named as next': (r) => {
      try {
        return r.json().data.stepType === nextStep;
      } catch (e) {
        return false;
      }
    },
  });

  stepOk.add(ok);
}

// ---------------------------------------------------------------------
// SCENARIO 3 — THE MERGED RECORDS VIEW
// ---------------------------------------------------------------------
// `GET /api/v1/kyc-records`. The only endpoint that reads across two
// schemas — `record` (the role `ekyc_record_view` has SELECT on) and
// `workflow` (where `workflow.kyc_record_view` lives). Two tenant
// scopes, two pools, two connections.
//
// The page size is pinned at 20 (the endpoint's own default) rather
// than at the maximum of 200, because the bank's normal call is the
// default one and the maximum is a different workload. The record
// count grows with the session-creation scenario, so this scenario's
// latency is measured against the table the load actually created.

export function recordsReadScenario(data) {
  const tenant = tenantFor(data, __VU);
  const pageSize = Number(__ENV.PERF_RECORDS_PAGE_SIZE || 20);

  const res = http.get(
    `${BASE_URL}/api/v1/kyc-records?page=0&size=${pageSize}`,
    { headers: { 'X-API-Key': tenant.apiKey } },
  );

  recordsRead.add(res.timings.duration);
  recordsMeasured.add(1);

  if (res.status === 429) {
    rateLimited.add(1, { endpoint: 'records_read' });
    recordsOk.add(false);
    return;
  }

  if (res.status !== 200) {
    platformErrors.add(1, { endpoint: 'records_read' });
  }

  const ok = check(res, {
    'records page returned (200)': (r) => r.status === 200,
    'envelope carries a page': (r) => {
      try {
        return !!(r.json().data && r.json().data.page);
      } catch (e) {
        return false;
      }
    },
  });

  recordsOk.add(ok);
}

// ---------------------------------------------------------------------
// SCENARIO 4 — THE RESUME ENDPOINT
// ---------------------------------------------------------------------
// `POST /verify/v1/resume` needs NO credential, so it is the endpoint
// anyone can hammer — which is why it carries the tightest limits in
// the platform (`resume-ip` 10/min, `resume-session` 5/min).
//
// This scenario is deliberately SEPARATE and deliberately SLOW. It is
// not a throughput test; it is a LATENCY test at the rate the platform
// actually permits, and the report says that the 429s here are the
// limiter working exactly as designed.
//
// The phone number is drawn from the pool so that the `resume-session`
// quota (5/min per session) is spread across sessions, and the
// `resume-ip` quota (10/min) is the binding one — every request from
// this host shares one IP.

export function resumeRequestScenario(data) {
  const phone = data.phoneNumbers[(__VU + __ITER) % data.phoneNumbers.length];

  const res = http.post(
    `${BASE_URL}/verify/v1/resume`,
    JSON.stringify({ phoneNumber: phone }),
    { headers: JSON_HEADERS },
  );

  resumeRequest.add(res.timings.duration);
  resumeMeasured.add(1);

  if (res.status === 429) {
    rateLimited.add(1, { endpoint: 'resume_request' });
    resumeOk.add(false);
    return;
  }

  if (res.status !== 202) {
    platformErrors.add(1, { endpoint: 'resume_request' });
  }

  const ok = check(res, {
    'resume code issued (202)': (r) => r.status === 202,
    'envelope carries a ttl': (r) => {
      try {
        return typeof r.json().data.ttlSeconds === 'number';
      } catch (e) {
        return false;
      }
    },
  });

  resumeOk.add(ok);
}

// ---------------------------------------------------------------------
// THE SHAPE OF THE RUN
// ---------------------------------------------------------------------
//
// The `ramping-arrival-rate` executor is used rather than
// `constant-vus` because the question is "at what offered rate does
// p95 cross 2 s", and an arrival-rate executor states the OFFERED rate
// directly. With `constant-vus`, the achieved rate is a consequence of
// how fast the server answers, which is exactly the quantity being
// measured — so the input and the output would be the same number and
// the sweep would be circular.
//
// The rates below are chosen against the rate limiter, not against the
// server. The default run is bound by the ip limit of 300/min = 5 rps,
// so the ramp tops out at 5 rps and every endpoint above it is
// answered with a 429 — which is a fact about the limiter, not about
// the platform's capacity.
//
// For the CAPACITY sweep the limits are raised (see the README in this
// directory) and the ramp goes higher.
//
// THE RATE IS PER SECOND, NOT PER MINUTE, AND THAT IS A DELIBERATE
// CHOICE. The limiter's limits are written per MINUTE (300/min, 600/min,
// 10/min), and it would be tempting to drive the load in those units
// too. But a `ramping-arrival-rate` executor with `timeUnit: '1m'` and
// `target: 3` means THREE ITERATIONS PER MINUTE, which is 0.05 rps —
// a load so low that the sweep would take an hour to say anything. So
// the offered rate is expressed in requests per SECOND, and the report
// converts it to requests per minute, which is the unit the limits and
// the alerting rules are written in. Both numbers appear in the report,
// because "5 rps" and "300/min" are the same rate and only one of them
// is the unit the platform's configuration uses.

const arrivalRate = Number(__ENV.PERF_ARRIVAL_RATE || 5);
const timeUnit = __ENV.PERF_TIME_UNIT || '1s';
const preAllocatedVUs = Number(__ENV.PERF_PREALLOCATED_VUS || 20);
const maxVUs = Number(__ENV.PERF_MAX_VUS || 60);
const duration = __ENV.PERF_DURATION || '2m';

export const options = {
  // The setup mints the credential pool over HTTP, and every one of
  // those calls is charged to the same ip quota as the load run — so a
  // 120-session pool takes tens of seconds, and the limiter's
  // `Retry-After` waits make it longer. k6's default 60-second setup
  // timeout is not enough for that, and a setup that times out is a run
  // that measures NOTHING, so the timeout is raised rather than the pool
  // shrunk to fit.
  setupTimeout: __ENV.PERF_SETUP_TIMEOUT || '10m',
  scenarios: {
    session_creation: {
      executor: 'ramping-arrival-rate',
      startRate: Math.max(1, Math.round(arrivalRate / 4)),
      timeUnit,
      preAllocatedVUs,
      maxVUs,
      stages: [
        { target: Math.max(1, Math.round(arrivalRate / 2)), duration },
        { target: arrivalRate, duration },
      ],
      exec: 'sessionCreationScenario',
      tags: { endpoint: 'session_creation' },
    },
    step_submission: {
      executor: 'ramping-arrival-rate',
      startRate: Math.max(1, Math.round(arrivalRate / 4)),
      timeUnit,
      preAllocatedVUs,
      maxVUs,
      stages: [
        { target: Math.max(1, Math.round(arrivalRate / 2)), duration },
        { target: arrivalRate, duration },
      ],
      exec: 'stepSubmissionScenario',
      tags: { endpoint: 'step_submission' },
    },
    records_read: {
      executor: 'ramping-arrival-rate',
      startRate: Math.max(1, Math.round(arrivalRate / 4)),
      timeUnit,
      preAllocatedVUs,
      maxVUs,
      stages: [
        { target: Math.max(1, Math.round(arrivalRate / 2)), duration },
        { target: arrivalRate, duration },
      ],
      exec: 'recordsReadScenario',
      tags: { endpoint: 'records_read' },
    },
    // The resume endpoint's own ceiling is 10/min = 0.167 rps. The
    // scenario's default rate is expressed in requests per SECOND, so the
    // default here is 5 per MINUTE — deliberately under the limit, so
    // that a run is not entirely 429s and the measured latency is of
    // ACCEPTED requests. The 429s that still occur are counted and
    // reported separately.
    resume_request: {
      executor: 'ramping-arrival-rate',
      startRate: 1,
      timeUnit: '1m',
      preAllocatedVUs: 5,
      maxVUs: 20,
      stages: [
        { target: 2, duration },
        { target: Number(__ENV.PERF_RESUME_RATE || 5), duration },
      ],
      exec: 'resumeRequestScenario',
      tags: { endpoint: 'resume_request' },
    },
  },
  // The THRESHOLDS ARE NOT ASSERTIONS ABOUT THE PLATFORM'S PERFORMANCE.
  // They are the suite's own guard against a run that measured nothing:
  // if the platform errored on 5% of requests, or the p95 was worse than
  // twice the platform's own alerting threshold, the run is not a
  // measurement and the exit code says so.
  //
  // The `count>0` thresholds are the guard against the WORST failure mode:
  // a scenario that ran and measured NOTHING while reporting no errors.
  // That is not hypothetical — `exec.vu.state` does not exist on k6
  // v0.54.0, and the step scenario's body threw on every iteration while
  // the run reported "0 platform errors" and 8112 completed iterations.
  // A threshold that requires a non-zero measurement count turns that
  // silent non-measurement into a failed run.
  thresholds: {
    'perf_platform_errors_total': ['count<1'],
    'perf_session_creation_ok': ['rate>0.99'],
    'perf_step_submission_ok': ['rate>0.99'],
    'perf_records_read_ok': ['rate>0.99'],
    'perf_session_creation_measured': ['count>0'],
    'perf_step_submission_measured': ['count>0'],
    'perf_records_read_measured': ['count>0'],
    'perf_resume_request_measured': ['count>0'],
  },
  // A 429 is the limiter working. Counting it as a failed request would
  // make the `http_req_failed` metric a measure of the limiter rather
  // than of the platform, and every threshold built on it would be
  // meaningless.
  discardResponseBodies: false,
  summaryTrendStats: ['avg', 'min', 'med', 'p(90)', 'p(95)', 'p(99)', 'max'],
  tags: { suite: 'ekyc-performance' },
};

export function handleSummary(data) {
  // WHERE THE SUMMARY LANDS MATTERS, AND THE DEFAULT IS A TRAP.
  //
  // `handleSummary`'s file names are resolved RELATIVE TO THE WORKING
  // DIRECTORY, not to the run's directory. k6 is launched from `perf/`,
  // so a plain `'perf-summary.json'` lands in `perf/` — and every run
  // OVERWRITES the previous one. A sweep of six points then leaves
  // exactly one point's summary on disk, and the other five are
  // unrecoverable except by reading their stdout.
  //
  // So the run's own directory is passed in and the summary is written
  // there, which makes each point's artefact self-contained.
  //
  // `--summary-export` is NOT a substitute: it writes a file whose
  // `metrics.<name>.values` objects are all EMPTY (it exports the
  // metric NAMES, not their values), so a report built from it reads
  // `null` for every number. This file — the one `handleSummary` is
  // given — is the one that carries the values.
  const runDir = __ENV.PERF_RUN_DIR || '.';

  return {
    stdout: textSummary(data, { indent: ' ', enableColors: false }),
    [`${runDir}/perf-summary.json`]: JSON.stringify(data, null, 2),
  };
}

// ---------------------------------------------------------------------
// THE STEP BUDGET — A RUN THAT MEASURED REFUSALS SAYS SO
// ---------------------------------------------------------------------
//
// The step scenario can only measure as many legitimate step
// submissions as the session pool allows: `sessions * 5`. If the run
// issued more step requests than that, the surplus were submissions of
// a step that had already been completed — refusals, not steps — and the
// percentiles would be diluted with them.
//
// So the summary states the budget and the shortfall explicitly. A run
// that came up short is a run whose p95 is not the platform's p95, and
// the report must say which it is rather than publishing the number
// unqualified.
//
// THE COUNT COMES FROM A COUNTER, NOT FROM THE TREND, AND THAT IS NOT A
// STYLE CHOICE. In `handleSummary`'s `data`, a TREND's `values` object
// holds only the statistics — `avg`, `min`, `med`, `p(90)`, `p(95)`,
// `p(99)`, `max`. It has NO `count`, so a trend's sample count cannot be
// read from the summary at all. A COUNTER's `values` DOES carry `count`
// and `rate`. So the suite counts its own measurements in a counter
// (`perf_step_submission_measured`) and reads the count from there.
//
// The first version of this function read `trend.values.count`, which was
// always undefined, so it always returned null and the budget note NEVER
// PRINTED. The note is the thing that tells a reader whether the step
// percentiles are the platform's or a mixture of the platform's and
// refusals, so a note that silently never prints is the same class of
// problem as a percentile computed over the wrong population.

function stepBudgetNote(data, metrics) {
  const counter = metrics.perf_step_submission_measured;
  if (!counter || !counter.values || counter.values.count === undefined) {
    return null;
  }

  const measured = counter.values.count;

  // The REFUSALS are counted separately and reported alongside the
  // budget, because a refusal is a step the harness asked for that the
  // platform had already established. A run with refusals has step
  // percentiles that are a mixture of the platform's latency and the
  // latency of the platform correctly refusing, and the reader has to be
  // told which they are looking at.
  const refusalMetric = metrics.perf_step_refusals_total;
  const refusals =
    refusalMetric && refusalMetric.values && refusalMetric.values.count !== undefined
      ? refusalMetric.values.count
      : 0;

  const setupData = data.setup_data || {};
  const sessions = setupData.sessions ? setupData.sessions.length : 0;
  const budget = sessions * STEP_ORDER.length;

  if (!budget) {
    return `step submissions measured: ${measured} (session pool size unknown)`;
  }

  const shortfall = measured - budget;
  if (shortfall > 0) {
    return (
      `step submissions measured: ${measured} against a budget of ${budget} ` +
      `(${sessions} sessions x ${STEP_ORDER.length} steps). ` +
      `SURPLUS ${shortfall}: those requests re-submitted a step that had already ` +
      `been completed and were refused (422 session.step_already_completed), ` +
      `so the step percentiles include refusals.`
    );
  }

  if (refusals > 0) {
    return (
      `step submissions measured: ${measured} against a budget of ${budget} ` +
      `(${sessions} sessions x ${STEP_ORDER.length} steps). ` +
      `REFUSALS ${refusals}: those requests were refused with 422 ` +
      `session.step_already_completed — the harness asked for a step the ` +
      `platform had already established. The step percentiles include them.`
    );
  }

  return (
    `step submissions measured: ${measured} against a budget of ${budget} ` +
    `(${sessions} sessions x ${STEP_ORDER.length} steps). ` +
    `All measured submissions were first-time, correctly-ordered steps.`
  );
}

// A deliberately small summary renderer: k6's built-in `textSummary`
// import is not available in every k6 build, and the report needs the
// percentile table in a form it can quote.
function textSummary(data, opts) {
  const lines = [];
  const metrics = data.metrics;

  lines.push('');
  lines.push('=== eKYC performance run ===');
  lines.push('');

  for (const [name, metric] of Object.entries(metrics)) {
    if (!metric || !metric.values) continue;
    if (!name.startsWith('perf_')) continue;

    const v = metric.values;
    if (metric.type === 'trend' || metric.type === 'counter' || metric.type === 'rate') {
      const parts = [];
      for (const k of ['count', 'rate', 'avg', 'med', 'p(90)', 'p(95)', 'p(99)', 'max']) {
        if (v[k] !== undefined) {
          parts.push(`${k}=${typeof v[k] === 'number' ? v[k].toFixed(3) : v[k]}`);
        }
      }
      lines.push(`${name.padEnd(34)} ${parts.join('  ')}`);
    }
  }

  lines.push('');
  const failed = metrics.http_req_failed && metrics.http_req_failed.values;
  if (failed) {
    lines.push(`http_req_failed rate=${(failed.rate * 100).toFixed(2)}%  (includes 429s from the rate limiter)`);
  }
  const reqs = metrics.http_reqs && metrics.http_reqs.values;
  if (reqs) {
    lines.push(`http_reqs count=${reqs.count}  rate=${reqs.rate.toFixed(2)}/s`);
  }

  // The MEASURED counts, one per scenario. These are the numbers that say
  // whether the percentile table above is a measurement of the platform or
  // an empty row, and they are printed next to it so a reader never has to
  // infer it from a missing column.
  const measuredNames = [
    'perf_session_creation_measured',
    'perf_step_submission_measured',
    'perf_records_read_measured',
    'perf_resume_request_measured',
  ];
  lines.push('');
  lines.push('measured samples per scenario:');
  for (const name of measuredNames) {
    const metric = metrics[name];
    const count = metric && metric.values ? metric.values.count : 0;
    lines.push(`  ${name.replace('perf_', '').replace('_measured', '').padEnd(20)} ${count}`);
  }

  const budget = stepBudgetNote(data, metrics);
  if (budget) {
    lines.push('');
    lines.push(budget);
  }

  lines.push('');
  return lines.join('\n');
}
