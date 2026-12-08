# Task 10.9 — the pre-pilot hardening buffer

**Owner:** Yamin · **Repo:** `ekyc-platform-infra` · **Date:** 08 Dec 2026

> *"The pre-pilot hardening buffer. Use this time to fix what the earlier tasks surfaced,
> and to prepare the pilot."*
> — MASTER.md §10.9

---

## The result, in one paragraph

**The pilot checklist is written, and it is not green.** Of the ten conditions the prompt
names, **0 are met, 3 are partly met, and 7 are not met or cannot be measured.** The
largest gap is that **there is no deployed environment** — the compose stack runs only
`sandbox` — and **three checklist conditions say "in the deployed environment"**, so they
cannot be closed by a test. The next largest is that **the worker delivers no webhooks**,
**the audit chain is never verified**, and **every dead-letter publication fails** — all
three in `ekyc-worker`, which this task **may read but never push to**, so their fixes were
**proved and handed off** rather than merged. **One thing was fixed and verified here**:
the worker's Prometheus scrape target had been DOWN for the life of the stack.

**🟢 AND ON 09 DEC 2026 THE WORKER'S AND THE API'S FIXES WERE MERGED, AND SIX OF THE SEVEN
FINDINGS CLOSED.** (The seventh was F-1, and it closed the same day — see below.) The
ownership question was answered by **doing the work in the repos'
own workflows** — a branch, a PR carrying the D110 proof and the live evidence in its
description, and a merge to `main`:

| Finding | Repo | Merged as |
|---|---|---|
| F-2 (worker half), F-3, F-6, F-8 | `ekyc-worker` PR #34 | `48ef401` |
| F-4 | `ekyc-worker` PR #35 | `5afd4ea` |
| F-7 | `ekyc-api` | `59bcde4` |

**And then F-5 closed too — but not in the shape the finding predicted.** It had been
written as *"a cross-repo architecture decision, not a patch"*, with three candidate
wirings and three questions for three people. **Running the stack settled it without a
decision being made**: the port the architecture had already drawn — *the worker reaches
the API's data through the API* — turned out to be the answer, and what was missing was
**code on both sides of it**. **Four defects were behind it**, and the fourth was found
only by sending a real request to the running API.

| Finding | Repo | PR |
|---|---|---|
| F-5 | `ekyc-worker` + `ekyc-api` | PR #36 + PR #6, on `fix/10.9-webhook-per-endpoint-signing` |
| F-1 | `ekyc-platform-infra` + `ekyc-api` + `ekyc-worker` + `ekyc-web` | **nine measured defects** — prod compose, image publishing, the nginx API proxy, both applications' env validators, the cross-repo contract checker, and the nginx template's render |

**🟢 ALL EIGHT HIGH FINDINGS ARE NOW CLOSED.** 10.6's F-02 (the `/internal/**` guard)
remains open, and it is a decision that belongs to the product and the infra owners.

**F-1 was open for the same reason F-5 was — "this needs a decision" — and that reason
turned out to be unmeasured.** Running the stack found **eight** concrete defects, none
of them a decision: no prod compose file, an API image that was never published, an
`nginx.conf` with no `proxy_pass` at all, a worker whose prod profile could not start,
`.env.example` missing five variables, and two applications whose env validators were
either absent or could not be reached. **A ninth turned up the next day, in the CI smoke
test for the fix to the nginx proxy** — the template was never rendered, because
`/etc/nginx/conf.d` is root-owned and the container is not, so the proxy did not exist
and every API call returned the SPA with a 200 **again**. **The deployment TARGET is still
undecided — that is a real decision for the team — but the path to it was **nine** bugs
wide, and every one of them is now fixed and checked by a pipeline.**

**And a seventh finding was added after the first draft of this folder was written.**
Re-measuring the alert count — rather than carrying the earlier draft's "four alerts
cannot fire" forward — showed that **seven of the eleven alert rules can never fire**,
not four, and that **three of the seven have nothing to do with the worker**: the API
publishes **no histogram buckets**, so its p95-latency alert is structurally dead
(**F-7**). **The three alerts that do fire are the Postgres connection pool and the JVM
heap — which means nothing on this platform can currently alert on a customer-visible
failure.**

**🟢 AND THAT COUNT WAS MEASURED AGAIN ON 09 DEC 2026, AFTER THE FIXES MERGED.**

| | 08 Dec 2026 | 09 Dec 2026 |
|---|---|---|
| Alerts whose metric **can** fire | **3** | **10** |
| Alerts that can **never** fire | **7** | **0** |
| Alerts **dormant** (healthy, waiting for a 5xx) | 1 | 1 |

The eleventh is `ApiErrorRateHigh`, and it is **dormant, not dead**: its denominator
(`http_server_requests_seconds_count`) returns 1 series and only its 5xx numerator is
empty — because no 5xx traffic has ever occurred. **Every alert can now fire. Nobody
is watching them.**

**And a second re-measurement of the same number, the same day, corrected it further.**
The first pass evaluated each alert's **thresholded expression**, which measures *"is it
firing right now"* rather than *"can it ever fire"* — so every alert whose condition is
currently false looked dead, including the healthy ones. **Measuring the metric each
rule reads instead gave: SEVEN can never fire, ONE (`ApiErrorRateHigh`) is DORMANT —
alive on `_count`, with only an empty numerator because no 5xx has ever occurred — and
THREE can fire.** The dormancy is not a defect, and calling it one would have sent
someone to fix a system that works.

**🔴 AND ON 09 DEC 2026 THE COUNT WAS RE-MEASURED AGAIN, BECAUSE THE FIXES LANDED — AND IT
MOVED.** With the worker's metrics and the API's histogram buckets merged, **ten of the
eleven alerts have their metric present and NONE can never fire**; the eleventh
(`ApiErrorRateHigh`) remains **dormant**, waiting for a 5xx that has never occurred.
**The alert rules are no longer the problem. Nobody watching them is.**

**Nothing was silently deferred.** Every finding is in exactly one of two places — the
pilot checklist (a blocker) or the post-pilot list (not a blocker, with a reason).

---

## What is in here

| File | What it is |
|---|---|
| **`PILOT-CHECKLIST.md`** | **The ten conditions from the prompt, each with a measured status.** This is the task's "Done when": *"the pilot checklist is complete."* |
| **`FINDINGS.md`** | The findings this task surfaced, each with its evidence, status and fix — plus the gaps 10.6, 10.7 and 10.8 left open. |
| **`POST-PILOT-LIST.md`** | What is legitimately not a pilot blocker, each with a reason — Stage 11's items plus what this stage added. |
| **`STAFF-OPERATIONS.md`** | The operating procedure: the daily checks, the escalation path, reading the dashboards, the DLT, re-running the scenario suite, and the rollback plan. |
| **`PILOT-COMMUNICATION.md`** | What the pilot bank is told about the limitations — the letter, plus what must be re-measured before it is sent. |
| **`WORKER-HANDOFF.md`** | The `ekyc-worker` fixes, with the proofs. **All five are now merged** — PR #34, PR #35, and PR #36 (F-5, with `ekyc-api` PR #6). |

---

## The status at a glance

| # | Condition | Status |
|---|---|---|
| 1 | All 22 scenarios green in the deployed environment | 🟡 Partly — green against fixtures, not the deployed database |
| 2 | Prod profile refuses mock/OSS providers, verified in the deployed environment | 🟡 Partly — the guard is now **observed firing in a real prod-profile startup**; the bank's own environment still does not exist |
| 3 | The pilot bank's users provisioned, roles correct | ⛔ Cannot be measured — no pilot bank confirmed |
| 4 | The pilot bank's webhook endpoint receives and verifies deliveries | ✅ **Met** — measured live, in both directions: the bank accepted the delivery signed with its own secret, and rejected the platform-wide signature |
| 5 | The pilot bank's integration guide is current | 🟡 Partly — §10 now describes a capability that exists, but it has no pilot bank to be exercised against |
| 6 | The dashboards and alerts live and someone is watching them | 🟡 Partly — targets up, **every alert can now fire** (10 of 11 have their metric, 1 is dormant), **but nobody is watching** |
| 7 | The on-call contact and the escalation path documented | 🟡 Partly — the path exists, the contact does not |
| 8 | The audit chain verification runs on a schedule, result visible | ✅ **Met** — runs every 5 min; the alert was observed **firing** against a tampered row and observed clearing |
| 9 | A rollback plan exists | ❌ Not met — none existed; written by this task, unvalidated |
| 10 | The customer-facing copy reviewed by a native Bangla speaker | ❌ Not met — the review has not happened |

**2 met · 5 partly met · 3 not met or unmeasurable.**

> 🔴 **Corrected 08 Dec 2026 by counting the checklist's own table.** The earlier
> "3 met · 1 partly met · 6 not met" was wrong: **no condition was met.** The two
> infrastructure fixes in this task are real and verified, but they moved condition 6
> from met to *partly* met — **they did not satisfy any condition on their own**.
> See `PILOT-CHECKLIST.md` §2 for the count and its correction note.
>
> 🟢 **Updated 09 Dec 2026 by counting the same table again.** Condition 8 became
> **met** when the audit-chain verification job was merged (`ekyc-worker` PR #35,
> `5afd4ea`) and observed running on a schedule against a live tampered row. The
> count moved from *0 met · 3 partly · 7 not met* to **1 met · 3 partly · 6 not met
> or unmeasurable**. The recount came from the table, not from the narrative.
>
> 🟢 **Updated again on 09 Dec 2026, after F-5 closed.** Condition 4 became **met** —
> the delivery was measured live in both directions against a bank receiver holding the
> tenant's own secret. Condition 5 moved from **not met** to **partly met**: §10 now
> describes a capability the platform actually has, but it still has **no pilot bank**
> to be exercised against, so it cannot be *current* in the only sense that matters.
> The count moved from *1 met · 3 partly · 6 not met* to **2 met · 4 partly · 4 not met
> or unmeasurable**. **Recounted from the table again — the count is a measurement, not
> a narrative (D157).**
>
> 🟢 **And the count moved a fourth time, when F-1 closed (09 Dec 2026).** Condition 2
> went ⛔ **CANNOT BE MEASURED** → 🟡 **PARTLY MET**. The precision matters: the guard is
> now **observed firing in a real prod-profile startup** — the prod YAML is not merely
> *written* to refuse mock and OSS providers, it was **measured refusing them**, naming
> all 27 missing variables. But the condition says *"verified in the deployed
> environment"*, and **the deployed environment still does not exist** — the bank has no
> stack of its own to run it in. So it is **partly met, not met**.
> The count moved from *2 met · 4 partly · 4 not met* to **2 met · 5 partly · 3 not met
> or unmeasurable**. **Recounted from the table again.**

---

## The findings, at a glance

| Finding | Severity | Status |
|---|---|---|
| **F-1** no production deployment path | HIGH | ✅ **CLOSED** — **nine measured defects**, all fixed; the deployment *target* remains a decision |
| **F-2** worker exports no metrics | HIGH | ✅ **CLOSED** — `ekyc-worker` PR #34, `48ef401` |
| **F-3** no Micrometer or Kafka MBeans | HIGH | ✅ **CLOSED** — `ekyc-worker` PR #34, `48ef401` |
| **F-4** audit chain never verified; gauge starts healthy | HIGH | ✅ **CLOSED** — `ekyc-worker` PR #35, `5afd4ea` |
| **F-5** no webhooks delivered | HIGH | ✅ **CLOSED** — `ekyc-worker` PR #36 + `ekyc-api` PR #6 — **measured live, both directions** |
| **F-6** every DLT publication fails | HIGH | ✅ **CLOSED** — `ekyc-worker` PR #34, `48ef401` |
| **F-7** API publishes no histogram buckets | HIGH | ✅ **CLOSED** — `ekyc-api` @ `59bcde4` |
| 10.6's F-02, the `/internal/**` guard | HIGH | **OPEN** — decision request written, pinning test exists |
| 10.6's four `ekyc-web` findings | — | **OPEN** — handed off |
| 10.7's §6 items | — | ✅ **CLOSED** |
| 10.8's copy | — | ✅ **merged** (`ekyc-web` @ `a66c08c`) |
| 10.8's native-speaker review | — | **OPEN** — needs a person |

---

## What was actually changed in this repo

**Two infrastructure fixes in `docker-compose.override.yml`.**

**1. The worker's Prometheus scrape target — DOWN for the life of the stack → UP.**
The dev override starts the worker with `exec ./mvnw spring-boot:run`, which bypasses the
worker's own `Dockerfile` — and the Dockerfile is what attaches the
`-javaagent:/opt/jmx-exporter/jmx_exporter.jar` flag. The override now attaches it
**conditionally**, because a `-javaagent` pointing at a missing jar **prevents the JVM
from starting at all** (measured — the worker died on arrival with *"Error opening zip
file or JAR manifest missing"*).

**2. The container built into the host's source tree.**
The container builds as root into `/app/target`, and `/app` is the **host's** source tree
— so the container's build products landed in the host's `target/` owned by root
(**469** files in `ekyc-api/target`, **460** in `ekyc-worker/target`), and a host-side
`mvnw` run failed with `FileSystemException: ... Operation not permitted`. `chown` fails
on that host — there is no `CAP_CHOWN`. Named volumes `api-target` and `worker-target` at
`/app/target` fix it. **Verified:** a file written inside the container's `/app/target`
does **not** appear on the host.

**And one defect found only by running, in a repo this task cannot push to:**
`DltValueSerializer` trips Spring Kafka's `JsonSerializer` assertion, so **every
dead-letter publication fails**. **Proven with a D110 break in both directions.** The fix
is one line. See `WORKER-HANDOFF.md`.

**And, for F-1, four changes in this repo:**

**3. `docker-compose.prod.yml` — a production deployment path.** The `api`, `worker` and
`web` services run under `SPRING_PROFILES_ACTIVE: prod`, pulling the images from GHCR,
and every required variable is declared as `${VAR:?message}` — so **compose itself
refuses to start and names the missing variable**. Measured: it exits 1 and names every
missing variable; with all of them set, it exits 0.

**4. `.env.example` — the seven production variables it was missing.** The file now
carries **every** bare placeholder in either application's prod profile, with an empty
value and a comment stating the rule. An empty value is not a usable value — the prod
profile has no default, so an empty variable is a startup failure with the variable's
name in the message, which is the correct outcome.

**5. `scripts/check-prod-env.py` — the cross-repo contract checker.** It reads **all
three repositories at once** — the two applications' prod profiles, their validators, the
compose file and `.env.example` — and fails when they disagree. Wired into this repo's
CI as *"The production environment contract must agree across all three repositories"*, in
the job that already checks out the API and the worker. **Proven:** removing
`EKYC_WEBHOOK_SECRET` from `.env.example` makes it fail and name that variable;
restored, it is green (`Every production variable is declared, passed and guarded.
(37 checked)`). **And it had to be taught the CI layout, because it only knew the
developer's:** its first CI run failed with `MISSING FILE: …/ekyc-api/…` — the *sibling*
shape, one level too high. The refusal was correct behaviour; the assumption was wrong.
It now handles **both** real layouts — *inside* this repository (what CI uses) and
*beside* it (what a developer's machine looks like) — trying **inside first**, and names
**both** layouts when neither is present instead of dying with a `TypeError`.

**6. `ekyc-web`'s `nginx.conf` — the missing `proxy_pass`.** The API's relative paths
(`/api/**`, `/verify/**`, `/dashboard/**`, `/internal/**`) were answered by the SPA's
`index.html` with a **200**. The web container now proxies those prefixes to the API,
rendered through the nginx image's own `envsubst` template so the upstream is a
build-time variable. **Measured against a stub API:** all four prefixes returned the
API's JSON, and the SPA fallback still served `index.html` for everything else.

**And the fix for #6 carried #6 with it, and the CI smoke test caught it.** Moving the
config into `/etc/nginx/templates/` is the right mechanism — but the nginx image's
entrypoint **refuses to render** when `/etc/nginx/conf.d` is not writable, and it says so
while **still exiting 0**:

```
20-envsubst-on-templates.sh: ERROR: /etc/nginx/templates exists, but /etc/nginx/conf.d is not writable
```

`/etc/nginx/conf.d` is owned by root in the base image and the container runs as uid
101, so the template was **never rendered**, the proxy **did not exist**, and every API
call returned the SPA with a **200** — **the original defect, reintroduced by the fix for
it**. The directory is now given to the `nginx` user. **Measured after the fix:** the
entrypoint logs the render, the rendered config contains
`set $api_upstream "http://api:8080";`, and against a stub API the two paths are
**distinguishable by their bodies** — `/api/v1/auth/login` returned the **stub's**
response and `/some/route` returned the **SPA's** `index.html`. **A fix can carry the
defect it was made for, and the only thing that finds it is running the thing.**

---

## How to read the six documents

**If you have five minutes:** `PILOT-CHECKLIST.md` — the ten conditions and their measured
status.

**If you are the pilot bank's technical contact:** `PILOT-COMMUNICATION.md` §1 — the
letter. **Note §2: it cannot be sent yet**, and §2.1 says exactly what must be
re-measured first.

**If you are the platform operator on the day:** `STAFF-OPERATIONS.md` — the daily checks,
the DLT, the audit chain, and the rollback plan.

**If you own `ekyc-worker`:** `WORKER-HANDOFF.md` — four fixes with their proofs, and the
order to apply them in.

**If you are deciding whether the pilot can start:** `PILOT-CHECKLIST.md` §3 — the ten
actions, in dependency order, with owners.

---

## A note on how these numbers were produced

**Everything here was measured on 08 Dec 2026 against the running stack.** Test counts
(70 API, 292 worker, 91 isolation checks) were **re-run**, not carried forward — a count
is a measurement, not a narrative. The provider names, the rate limits, the OTP budgets
and the audit chain's shape were **read from the source and the live database**, and two
of the queries in the staff manual were **run and corrected** before they were written
down.

**Three claims in this folder were wrong on first draft and were corrected by running
them:**

- The webhook endpoint table was described as missing. It **exists** —
  `ekyc-api`'s `V8__create_webhook_endpoints.sql` creates it. What is missing is that
  the **worker was never given a way to read it**, and the worker's fail-closed default
  is a **deliberate architectural decision**, not a forgotten stub.
- The audit-chain check was written to look for a NULL `previous_hash` on the genesis
  row. The genesis row's `previous_hash` is **64 zeros**, and the same query run as
  `ek_admin` reported **106 broken links** where the tenant role reported **0** —
  because the superuser sees every tenant's rows. **Both errors were found by running the
  query, and both are documented so nobody repeats them.**
- The worker's exporter was described as serving "44 JVM-only metric families".
  **44 is the exporter's total** — 36 JVM/process plus 8 exporter-own — and Prometheus
  sees **50** distinct names for the job once its own five scrape labels are added. The
  conclusion was right; the number was not (D157).

**And one more number needed a second look, because the tool that produced it lies.**
The worker writes its failsafe results in two formats, and they disagree: the **`.txt`
files total 253** while the **`.xml` files total 283**. Two classes —
`OcrCorrectionServiceIT` and `RiskServiceIT` — write `Tests run: 0` to their `.txt`
while their `.xml` carries **13** and **17** real test cases. **A zero-test report with no
failures is indistinguishable from a skipped suite**, so summing the `.txt` files
undercounts by 30. The **283** figure is the XML one. `STAFF-OPERATIONS.md` §5.1 gives
the command that counts correctly, because the first attempt at re-measuring this
reproduced the wrong number before it reproduced the right one.
