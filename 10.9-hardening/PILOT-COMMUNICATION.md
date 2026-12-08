# Task 10.9 — the pilot communication

**Owner:** Yamin · **Repo:** `ekyc-platform-infra` · **Date:** 08 Dec 2026

> *"what the pilot bank is told about the limitations. Be explicit: which providers are OSS
> and not production-grade, what the resume options are if SMS is not live, the documented
> performance limits, and what happens on a holiday or a provider outage."*
> — MASTER.md §10.9

---

## 0. What this document is

**This is the disclosure the pilot bank receives.** It is written to be **sent**, not to be
filed: the bank should not have to ask for any of this.

**It has one job:** to be honest enough that the bank can decide whether to proceed with
their eyes open. That means the limitations are stated **plainly**, in the bank's terms,
without hedging — and, importantly, **without pretending the platform is more capable than
it is.**

**Everything in this document is measured.** Where a number appears, it was read from the
running system or the source on 08 Dec 2026. Where a thing does not exist, this document
says so rather than omitting it.

**One important note on the status of this document.** 🔴 **It cannot be sent yet**, and
the reason is on the checklist: **there is no pilot bank**, and **several of the
limitations below are defects with fixes already proved but not yet merged** (see
`WORKER-HANDOFF.md`). **The document is final in content and pending in two respects:**
the bank's details must be filled in, and the items marked 🔴 **must be re-measured after
their fixes land**, because a disclosure that names a defect the platform has since fixed
is a disclosure that undersells the platform — which is its own kind of dishonesty.

---

## 1. The letter

---

**Subject: eKYC platform pilot — what to expect, and what to plan for**

Dear [bank],

Thank you for agreeing to run the pilot with us. This note sets out what the platform
does, what it does not yet do, and what we would need from you. **We would rather you
decide with full information than discover a limitation during the pilot.**

Everything below is our own measurement of the platform as it stands on 8 December 2026.
Where we say something is not working, we say so plainly, because you would find out
anyway and we would rather you did not have to.

---

### 1.1 — What the pilot is, and what it is not

The platform runs **your** customers' identity verification: your customer opens a link,
the platform captures their ID and a selfie, checks them against your criteria, and your
staff review the cases that need a decision. **Your staff make the decisions. The platform
collects the evidence and enforces the process.**

**This is a pilot, and it is a pilot with real limits.** Specifically:

- **The platform is not yet running in a production deployment.** It runs as a single
  environment with one tenant — you. Section 1.7 describes what that means for
  availability.
- **Some of the document-checking and identity-checking is done by open-source software**,
  not a commercial vendor. Section 1.2 says exactly which, and what that means for you.
- **Some integrations that you might expect are not switched on.** Section 1.4 says which.

**What we are asking of you:** your reviewers' time, your test customers, and your
technical contact. **What we are bringing:** the platform, the integration guide, the
operating procedure for your staff, and a named escalation path.

---

### 1.2 — Which providers are open-source and not production-grade

**This is the most important section in this letter.** The platform's *orchestration* — the
journey, the rules, the audit trail, the review workflow, the four-eyes control — is
built to production standard. **But some of the individual checks underneath it are
powered by open-source engines, and they behave differently from commercial vendors.**

| Capability | What runs it in the pilot | Production-grade? | What this means for you |
|---|---|---|---|
| **Document OCR** (reading the text off an ID) | **Tesseract** (open source) | ❌ **No.** Not commercial-grade | Accuracy is good on clean, well-lit photographs and **degrades on poor ones**. It will read Bengali and English documents, but **expect more manual correction than with a commercial vendor.** Documents that are crumpled, glare-covered, or photographed at an angle will need staff attention. |
| **Face match** (is this the person in the document?) | **Amazon Rekognition** (commercial) | ✅ **Yes** | — |
| **Liveness** (is this a live person, not a photo?) | **Amazon Rekognition** (commercial) | ✅ **Yes** | — |
| **Screening** (PEP / sanctions / adverse media) | **Open-source data** | ❌ **No.** Not commercial-grade | **Please read this one carefully.** The screening runs against open-source datasets. **These datasets are not a substitute for a commercial sanctions and PEP feed**, and the coverage is narrower. **A customer who appears on a current commercial sanctions list may not be caught by the pilot.** We would rather you knew that before your first case than after it. **If your compliance policy requires guaranteed sanctions screening, the pilot cannot satisfy it**, and we would say so at onboarding. |
| **Key management** (document encryption keys) | **Local key management** in the pilot | ⚠️ **Pilot-grade** | Keys are held on the platform's own disk rather than in a managed HSM or cloud KMS. **The AWS KMS provider is implemented and can be switched on.** For the pilot, we recommend it if your policy requires it — it is a configuration change, not a code change. |
| **Email** | **Not switched on** — see §1.4 | — | — |
| **SMS** | **SSL Wireless** (commercial) when live; **not live** at present — see §1.4 | ✅ **Yes**, when live | — |

**What this means for your acceptance criteria.** If your criteria are *"the platform
completes the journey and my staff can review and decide"*, the pilot meets them. **If
your criteria are *"the OCR is as accurate as our incumbent vendor"* or *"sanctions
screening is guaranteed complete"*, the pilot does not, and we would rather negotiate
that now than discover it at the end.**

**The OCR accuracy has been measured.** We ran an accuracy harness against sample
documents; the results are available on request and we will walk you through them before
the pilot starts. **What we will not do is quote you a number we have not measured.**

---

### 1.3 — The documented performance limits

**These are the PRD's targets (Non-Functional Requirements, §22). They are our targets,
and they are what the platform was built against.**

| Measure | Target | Note |
|---|---|---|
| **Session creation** | **< 500 ms** | The request that starts a customer's journey. |
| **Step endpoints** | **< 2 s** | **excluding provider time** — see below. |
| **Record queries** | **< 500 ms** | Reading your customers' KYC records. |
| **Concurrent verification sessions** | **50** | Sized for one pilot bank. |
| **Concurrent reviewers** | **20** | Sized for one pilot bank. |
| **Availability** | **99.5%** during pilot business hours | See §1.7 — this is a pilot target, not a production SLA. |
| **Customer journey expiry** | **24 hours** | A session that has not been completed expires after 24 hours. The customer must start again. |

**"Excluding provider time" is the honest caveat, and it matters.** A step that calls
Amazon Rekognition or Tesseract takes **as long as the provider takes**, plus our own
processing. **Tesseract running on a container is slower than a commercial OCR API**, and
on a large, complex document it can be noticeably slow. **If your customer experience
requires the page to respond within a fixed budget, we should test your actual documents
before the pilot rather than assume.**

**Two hard limits that are enforced, not aspirational.** Both are in the code, both are
tested, and both are enforced **in the database query**, so two concurrent requests cannot
both be admitted:

| Limit | Value | What happens at the limit |
|---|---|---|
| **OTP submissions** | **5 attempts** per code | The code is refused. The customer's session is locked against further OTP attempts. |
| **OTP resends** | **3 per hour** | Further resend requests are refused. |
| **OTP code lifetime** | **5 minutes** | The code expires. **A customer who does not enter it in time must ask for a new one** — and the resend budget above applies. |
| **OTP code length** | **6 digits** | — |
| **Customer session lifetime** | **24 hours** | A journey that is not completed expires. **This is the session, not the code** — the 24-hour window is how long the customer may *return*, and it is separate from the 5-minute code. |
| **Resume requests** | **10 per minute per IP**, **5 per minute per session** | Refused. |
| **General API traffic** | **600 per minute per tenant**, **120 per minute per session**, **300 per minute per IP** | `429` with a `Retry-After`. |

**These are security controls, not capacity limits.** The OTP limits exist so a customer
cannot brute-force a 6-digit code. **If you build your own customer interface, do not
"work around" them** — they will refuse a legitimate customer who mistypes a code twice,
which is exactly what they are designed to do.

---

### 1.4 — What is not switched on, and the resume options if SMS is not live

#### Email — not switched on

**The platform currently has no email provider wired up.** Two consequences for you:

1. **An invitation's token is handed over in person** rather than emailed. The pilot
   operator gives it to the person directly.
2. **Password-reset tokens are returned in the response body in the sandbox only.** In
   production that flag is off and the token is never disclosed. **If you are integrating
   against the sandbox and you see a `resetToken`, that is sandbox behaviour, not the
   production contract.**

**A real commercial email provider is implemented** (Amazon SES) and can be switched on
with configuration. **We recommend switching it on before the pilot** — the invitation
flow is noticeably more usable with it, and it removes a manual step from your onboarding.

#### SMS — not live at present, and here is exactly what happens instead

**This is the important one, because SMS is how the customer proves they own the phone
number, and it is how they resume if they lose their session.**

**SMS is not live today.** A commercial provider (SSL Wireless) is implemented and
configured but not yet live. **So the pilot would run with the OTP delivered by a mock
provider, which means the customer never receives an SMS.**

**That is not acceptable for a real pilot, and we will not run it that way.** Here are
the options, in the order we recommend them:

**Option 1 — Switch SMS on before the pilot. (Recommended.)**
SSL Wireless is implemented; it needs credentials and a sender ID registered with the
provider. **This is the right answer** and it is a configuration change, not development.
Once live, the customer receives a 6-digit code by SMS, exactly as designed.

**Option 2 — Deliver the OTP by email instead.**
`POST /verify/v1/otp/email` and `POST /verify/v1/otp/email/verify` exist and work
today. **This requires the email provider to be live** (§1.4 above), and it has a
trade-off the bank should know about: **email is a weaker possession factor than SMS.** A
code sent by email can be read by whoever has access to that mailbox, whereas a code sent
by SMS goes to a phone. **For identity verification, we do not recommend email OTP over
SMS OTP**, and if you choose it we would want your compliance team to accept it.

**Option 3 — Run the pilot without OTP at all.**
**We do not recommend this.** Without OTP, the platform cannot verify that the person
completing the journey owns the phone number, and it cannot offer a secure resume.

**Option 4 — Deliver the OTP out of band.**
The platform operator reads the code from the mock provider's log and passes it to the
customer by phone. **This works technically, but it is a manual step per customer and it
does not scale past a handful of test customers.** It is a way to run a *demonstration*,
not a pilot.

**So: SMS is the answer, and it is a short piece of work. But the pilot cannot start
until it is live or until Option 2 is accepted by your compliance team.**

#### The resume options — what happens if a customer loses their session

A customer may close the browser, lose their network, or switch devices. **The platform
has three ways back in, and all three are built.** They differ in how much security they
buy.

| Option | Route | What the customer does | Security | Needs SMS? |
|---|---|---|---|---|
| **Resume by link** | `POST /verify/v1/resume/link` | Clicks a link we send them | The link is a **bearer token** — anyone holding it can resume. It is single-use and short-lived. | ❌ **No** |
| **Resume by code** | `POST /verify/v1/resume` + `POST /verify/v1/resume/verify` | Asks for a code, enters the code | **Strong.** Requires the code, which goes to the phone. | ✅ **Yes** |
| **Start over** | — | Begins a new journey | **Strongest** — the customer re-proves everything. | ❌ No |

**Two properties you should know about, because they matter for your own customer-facing
design:**

1. **The resume responses are identical for every phone number.** Every response is the
   same bytes, `202 Accepted`, no masked number, no "we found your session" flag. **This
   is deliberate** — a response that differs between a known and an unknown phone number
   is an **account-enumeration oracle**, and a list of your customers' phone numbers is
   worth stealing. **Please do not add such a flag in your own integration.** If your
   business logic needs to know whether a customer exists, ask us for a dedicated flow
   and we will design one that does not leak.

2. **The same applies to the OTP responses** — identical bytes for every address.

**If you are building your own customer interface (§8.3 of the integration guide), the
resume-by-code path is the one that depends on SMS.** The other two work without it.

---

### 1.5 — What happens on a holiday or a provider outage

#### A public holiday

**Nothing breaks, and nothing special happens — but the one thing that changes is how
long a case waits.**

- **The platform runs continuously.** There is no business-hours logic in the transaction
  path. **A customer can complete their journey on a public holiday.**
- **Your staff are not working**, so cases wait. **"One business day" means one working
  day in *your* timezone, excluding *your* public holidays.** We need your holiday
  calendar **before the pilot starts**, not during it, because the case-ageing thresholds
  and the escalation path are both measured in business days.
- **The 24-hour session expiry runs regardless of holidays.** A customer who starts their
  journey on the last day of a long holiday may find it expired. **If your customer
  journey is time-sensitive, tell us and we will look at the expiry window.**

#### A provider outage

**This is the honest section. Different providers fail differently, and the platform
behaves differently in each case.**

| Provider | What happens when it is down | What the customer sees | What you see |
|---|---|---|---|
| **Amazon Rekognition** (face match, liveness) | The step **fails**. The platform does not guess a face result. | An error on that step. The customer can retry. | An error rate spike, visible on the dashboard, and the `ApiErrorRateHigh` alert fires. |
| **Tesseract** (OCR) | The step **fails**, for the same reason — the platform does not guess an OCR result. | An error on that step. | An error rate spike. |
| **SSL Wireless** (SMS) | The **code is not sent.** The customer is told the code could not be sent, and may retry. | "We could not send the code." | The delivery is recorded as **failed** in the notification log, with the provider's error. |
| **Amazon SES** (email, when live) | The email is **not sent**. | "We could not send the email." | As above. |
| **Redis** (the rate limiter) | 🔴 **This one degrades rather than fails** — see below. | Nothing. Requests keep working. | A degraded-rate-limit alarm. |
| **Postgres** | The platform **stops.** Every request depends on it. | An error. | The platform is down. |

**The principle behind the table, and it is the one we would ask you to rely on: the
platform never guesses.** A face match is never assumed, an OCR result is never
invented, a risk grade is never defaulted to "low" because the screening provider was
unreachable. **A failed check is a failed check.** It is always safer for your compliance
position that a case is delayed than that it is decided on a result nobody produced.

#### The Redis case, in detail, because it is the one that is not a simple failure

**If Redis is unavailable, the platform keeps serving.** This is a deliberate decision,
made in writing: **the platform fails open, with a bounded degraded ceiling and an
alarm.**

What that means concretely:

- **Requests are still counted** — but against an **in-memory** counter instead of the
  shared one.
- **The in-memory ceiling is a tenth of the normal limit** (with a floor of 3 requests,
  so a customer who mistypes a code once is not refused).
- **The fallback is alarmed on every degraded decision**, so the window in which the
  platform is running degraded is visible rather than silent.

**The reason the ceiling is a tenth is worth stating.** The fallback counter is
**per-process**, so with several replicas the effective ceiling is several times the
per-instance one. **A fallback looser than the limit it replaces would mean an outage
increases the attack surface** — so the fallback is deliberately stricter, not looser.

**The consequence for you:** during a Redis outage, **a customer may be refused earlier
than usual.** The limit they hit is a small fraction of the normal one, and it is not
shared across platform instances. **This will look like the platform being flaky during
an outage. It is not flakiness — it is a deliberate safety choice, and it is alarmed.**

**What we will do:** the platform team is notified by the alarm, and the recovery is to
restore Redis. **What we will not do:** silently raise the limit during an outage to
make the symptom go away.

#### What we cannot promise about outages

**We have no automatic failover for a provider, and no automatic retry of a failed
case.** If Tesseract is down for an hour, the cases that failed in that hour **stay
failed** — they do not queue up and resume on their own. **Your staff re-run them.**
That is a manual step, and we would rather you know about it in advance than discover it
on the morning a provider has a bad day.

---

### 1.6 — One thing we must tell you is not ready

**We would rather tell you now than have you find out.**

**1. Email and SMS are not live.** See §1.4. **This is the most likely thing to delay the
pilot**, and it is the thing we are actively working on.

**🟢 WEBHOOK DELIVERY — REMOVED FROM THIS LETTER (09 Dec 2026).** This letter used to say
*"the platform's webhook delivery is not switched on — poll the records API during the
pilot."* **That is no longer true and it would mislead you.** F-5 is closed: the platform
delivers, each delivery is signed with **your endpoint's own secret**, and a receiver
holding that secret accepts it — measured live, in both directions, with the fix reverted
and restored.

**What replaces it, and it is a smaller commitment.** Webhooks are live, so **you may use
them — and you may keep polling.** Two things to know before you rely on them:

- **The first attempt is scheduled, not immediate.** A delivery is created on the event
  and attempted on the retry schedule, which starts about a minute later. **A webhook that
  has not arrived within a minute or two is not lost** — it is in flight, and it will be
  retried. The records API is the immediate view; the webhook is the durable one.
- **If you subscribe to a webhook, still poll.** Not because the webhook is unreliable,
  but because **a webhook you did not receive and a verdict you did not act on are the
  same incident to a customer**, and only polling closes that gap. **We would rather you
  had both.**

**We would also like to tell you about the platform's audit trail**, because it is one of
the things we think is genuinely good. Every action the platform takes is recorded in an
**append-only hash chain** — each row's hash covers the previous row's hash, so an
altered row breaks the chain visibly rather than silently. **The chain can be verified on
demand**, and the verification checks the payload hash, the row hash, the link, gaps and
the genesis row. **We have verified it against real data across three tenants.**

**What we will add before the pilot:** the verification currently runs **on demand only**.
We are adding a **scheduled** verification with an **alarm on failure**, so that a broken
chain is detected without anyone asking for it. **We will tell you when that is live, and
we will show you the verification output.**

---

### 1.7 — Availability, honestly

**The pilot target is 99.5% during pilot business hours** (PRD §22). **What that target
is based on, and what it is not:**

- **There is no automatic failover.** The platform runs as a **single instance** of each
  service. If one goes down, it stays down until someone restarts it.
- **There is no high-availability deployment, and no RPO/RTO targets.** Those are **open
  pending the hosting decision** (PRD §22, §27). We are not going to quote you a recovery
  time we have not measured.
- **The escalation path is the mitigation, not the redundancy.** Your staff escalate to
  the platform team; the platform team restores the service. **This is a pilot operating
  model, not a production one**, and we would rather you understood that now.

**We would also want to be direct about the platform's current alerting.** The platform
has Prometheus rules and Grafana dashboards, and the alerts carry written runbooks. **But
during the pilot, detection is primarily the platform team's daily check rather than
paging.** We are wiring up proper alert routing and a named on-call rotation as part of
the pilot hardening, and **that is a commitment we are making to you**: before the pilot
starts, an alert that fires reaches a **named person**.

**And one more thing, because it is the same kind of promise.** On 08 Dec 2026 every one
of the eleven alert rules was checked against the live monitoring, and **seven of them
could not fire at all** — four because the worker exported none of its own metrics, and
the rest for reasons we wrote down and fixed. **As of 09 Dec 2026 that has changed: all
eleven can fire**, ten of them with their metric live and the eleventh — the API's
error-rate alert — merely dormant, waiting for a server error it has never had to
measure.

**But the honest position has not changed, and the reason is different.** The alert
*rules* are now alive; **nobody is watching them.** No rule names a paged person, there
is no alert routing configured, and there is no on-call rota. **During the pilot, a
customer-visible failure is still found by the daily check, not by an alert** — not
because the rules are silent, but because there is nobody on the other end of them.
**That is what we are committing to fix before the pilot starts, and we would rather tell
you this now than have you discover it at 2am in the first week.**

---

### 1.8 — What we need from you

| What | When | Why |
|---|---|---|
| **A named technical contact** | before the pilot | The escalation path routes through a person. |
| **A named operations lead** | before the pilot | They own the case-ageing watch and the L2 escalations. |
| **Your reviewer roster** — names, roles, branch | before the pilot | Staff are provisioned with correct roles. **The four-eyes rule needs at least two distinct reviewers per case**, and reviewers must be in **different branches** for the separation rule. |
| **Your business-day calendar and timezone** | before the pilot | Case-ageing thresholds are measured in your business days. |
| **A webhook receiver** (if you want webhooks) | before the pilot | **Webhook delivery is live** (F-5 closed, 09 Dec 2026). The guide has a worked receiver — §10. |
| **Your acceptance criteria**, in writing | before the pilot | So we can be honest about whether we meet them — §1.2 is the section most likely to need a conversation. |
| **Test customers** | the pilot's first week | Not real customers. |
| **Your compliance sign-off on the OTP channel** | before the pilot | §1.4 — SMS versus email. |

---

### 1.9 — What happens if something goes wrong

**The escalation path**, from the operating procedure:

| Level | Who | For what | Response |
|---|---|---|---|
| **L1** | your reviewer's team lead | a case that has aged past the red threshold; a refusal that looks wrong | same business day |
| **L2** | your operations lead | a case that has waited 3 business days; a systemic issue | within 1 business day |
| **L3** | the platform team | anything you cannot resolve — a platform error, a webhook that never arrived, a case in an unexpected state | via your technical contact |

**When you escalate, include the case id, the `requestId` from the response, and the
`error.code`.** A request with those three is usually answered in **one round trip**; a
request without them usually costs a round trip on its own. **Please quote the
`requestId`** — it is the single most useful thing you can send us.

**We will not silently work around a limitation during the pilot.** If something is broken
and we are working on it, we will tell you it is broken and what the workaround is.

---

### 1.10 — The summary, on one page

**What works today:**

- The customer journey, end to end, in Bangla and English.
- Your staff's review workflow, with the four-eyes rule enforced **by the platform**, not
  by discipline.
- Branch separation.
- The audit trail — an append-only hash chain, verifiable, proven against real data.
- The rate limits and the abuse controls, enforced in the database.
- Isolation between tenants, verified with real data across three tenants.
- Amazon Rekognition for face match and liveness.

**What does not work today, plainly:**

- **SMS is not live.** No customer can receive a code by phone yet. §1.4 has the options.
- **Email is not live.** §1.4.
- **Webhook delivery is not connected.** Poll the records API for now. §1.6.
- **OCR is Tesseract**, which is open-source and needs more manual correction than a
  commercial vendor. §1.2.
- **Screening is open-source data**, and is **not** a guarantee of sanctions coverage.
  §1.2.
- **There is no automatic failover**, and detection is primarily a daily check rather than
  paging. §1.7. **We are fixing the alerting before the pilot and we are committing to
  that.**
- **All eleven alert rules can now fire** — re-measured 09 Dec 2026 against the live
  monitoring, after the fixes landed; on 08 Dec 2026 seven of them could not fire at
  all. **But nobody is watching them**: no rule names a paged person, there is no alert
  routing, and there is no on-call rota. **During the pilot, a customer-visible failure
  is found by the daily check, not by an alert.** §1.7.
- **The API's error-rate alert is dormant** — wired and working, and it has never had a
  server error to fire on. §1.7.

**What we commit to before the pilot starts:**

1. SMS live, **or** email OTP accepted by your compliance team in writing.
2. The audit-chain verification running on a schedule, with an alarm on failure.
3. The worker's own metrics exported, so the DLT and the outbox are visible.
4. A **named** person that an alert reaches.
5. ~~The webhook delivery path connected — or a written confirmation that polling is
   acceptable to you for the pilot's duration.~~ ✅ **DONE — F-5 is closed** (09 Dec 2026).
   The delivery path is connected, each delivery is signed with **your endpoint's own
   secret**, and a receiver holding that secret accepts it (measured live, in both
   directions). **The commitment this item carried is made good**, and §1.6 now tells you
   to use webhooks **and keep polling** — because a webhook you did not receive and a
   verdict you did not act on are the same incident to a customer.
6. A rollback plan, **rehearsed once**, so that if we must disable the platform
   mid-pilot, we know exactly what happens to the cases in flight and to the audit trail.
7. **The alerts that watch customer-visible failures actually able to fire** — the
   worker's DLT, outbox and audit-chain rules, and the API's latency rule.

**If any of those seven is not met by the pilot's start date, we will tell you before you
start rather than during.**

---

Yours sincerely,

**[Name]**
**[Role]**, eKYC Platform

---

## 2. Internal notes — not part of the letter

**Do not send §2 to the bank.** It records what this document assumes and what has to be
re-checked before it goes out.

### 2.1 — What must be re-measured before sending

| Item | Why | When |
|---|---|---|
| 🔴 **The SMS status** | §1.4 describes SMS as not live. If it has gone live, §1.4 changes substantially. | Before sending |
| ✅ **The webhook delivery status** | §1.6 no longer says delivery is not connected — **F-5 is closed** (09 Dec 2026), and the item was rewritten rather than merely removed. **Re-read §1.6 as it now stands**; it makes a smaller commitment (use webhooks *and* keep polling) and it is the right one. | Before sending |
| ✅ **The audit-chain schedule** | §1.6 promises a scheduled verification. **F-4 is closed** — `ekyc-worker` PR #35, merged as `5afd4ea`; the alert was observed firing against a tampered row and observed clearing. **This promise has been made good on.** | Before sending |
| ✅ **The worker's metrics** | §1.10 promises the DLT and outbox are visible. **F-3 is closed** — `ekyc-worker` PR #34, merged as `48ef401`; measured live, `ekyc_dlt_depth` has **17 series**. | Before sending |
| 🔴 **The alert count** | §1.7 says **all eleven rules can now fire**, and commits to naming a person who watches them. **Re-run the query; the number is a measurement, not a promise.** | Before sending |
| 🔴 **The named on-call person** | §1.7 commits to it. **A commitment in a letter to a customer is not a promise to keep — it is a promise already made.** | Before sending |
| **The OCR accuracy numbers** | §1.2 says "available on request". If a specific number is quoted, it must come from `OcrAccuracyHarness` and be measured. | If quoted |
| **The holiday calendar** | §1.5 — needs the bank's, which is why it is in §1.8's table. | With the bank's details |

### 2.2 — What this letter deliberately does not say

**It does not say the platform is "production-ready".** It does not claim an SLA it
cannot meet, an OCR accuracy it has not measured, or a screening coverage it cannot
guarantee.

**It does not mention any of the platform's internal findings by number** (F-1 … F-7). The
bank does not need our internal identifiers, and naming them turns a disclosure into a
defence. **What the bank needs is the fact and its consequence**, which is what §1.2
through §1.7 give.

**It does not hide anything behind a caveat.** Every limitation appears as a plain
statement with a consequence, not as a footnote. That is deliberate: a limitation the
bank discovers during the pilot costs more trust than the limitation itself.

**It does not promise anything about the post-pilot roadmap**, because the post-pilot
list is a set of separate products and not a schedule (`POST-PILOT-LIST.md`).

### 2.3 — The honesty check on this letter

**Every claim in §1.2, §1.3 and §1.4 maps to a measured fact:**

| Claim in the letter | Measured from |
|---|---|
| Tesseract / Rekognition / SSL Wireless / SES / local key management | The provider implementations' `NAME` constants, read on 08 Dec 2026 |
| Latency and throughput targets | PRD §22, lines 1077–1078 |
| OTP: 5 attempts, 3 resends, 1h resend window, 5m code TTL, 6 digits | `ekyc-api/src/main/resources/application.yml:503-505` |
| Rate limits: 600 / 120 / 300 / 10 / 5 | `ekyc-api/src/main/resources/application.yml:380-387` |
| The three resume routes | `ekyc-api/docs/pilot-integration-guide.md` §4 |
| Identical bytes for OTP and resume responses | The same, and MASTER.md scenarios 7 and 22 |
| The email gap and the mock client | `ekyc-api/docs/pilot-integration-guide.md` §13 |
| The Redis fail-open decision with a bounded ceiling | 10.6's `FINDINGS.md` §6b.2 — the product owner's decision of 08 Dec 2026 |
| The audit chain's five checks | 10.7's `RESULTS.md`, 91 checks, 0 failed, 0 skipped |
| "the platform never guesses" | The provider exception paths — a failed provider call fails the step |
| No automatic failover; RPO/RTO open | PRD §22, §27 |

**One claim in the letter is a commitment rather than a measurement** — §1.10's six
commitments. **They are all things the platform team intends to do, and none of them may
be sent to a bank before they are true.** See §2.1.

---

## 3. Related documents

| File | What it is |
|---|---|
| `PILOT-CHECKLIST.md` | The ten conditions, each measured. |
| `FINDINGS.md` | The seven findings, each with evidence, status and fix. |
| `POST-PILOT-LIST.md` | What is legitimately not a pilot blocker, each with a reason. |
| `STAFF-OPERATIONS.md` | The operating procedure. |
| `PILOT-COMMUNICATION.md` | **This document.** |
| `WORKER-HANDOFF.md` | The `ekyc-worker` fixes, with the proofs. |
