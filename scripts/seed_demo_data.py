#!/usr/bin/env python3
"""
The demo data seeder — DEVELOPMENT ONLY.

**WHAT IT CREATES.** Three bank tenants, each with:

  - one API key (the key the bank's integration authenticates with),
  - one staff user with the bank-maker role,
  - one staff user with the bank-checker role, and
  - one staff user with the bank-admin role (on the first tenant only),

so that the four-eyes rule can be exercised end to end without a human creating
anything by hand. It also creates the **platform tenant**, which owns no customer
journey and holds the platform administrator — the one user who onboards other
tenants.

**THE MAKER AND THE CHECKER ARE ASSIGNED A BRANCH, AND THE ADMINISTRATOR IS
NOT.** The API enforces branch isolation on the queue: a maker's branch is a
mandatory predicate in the SQL that reads the queue, not a filter the caller can
widen, and the decision endpoint refuses a case from another branch. A maker
with NO assignment row therefore reaches NOTHING — the query is `AND FALSE` for
them. So a seeded maker with no branch is a demo whose review queue is empty
for a reason nobody can see from the UI. The assignment is therefore made, from
the bank's OWN branch list, and the administrators are excluded because their
reach is every branch of the tenant — an assignment would say something false
about them.

**AND THE BRANCHES THEMSELVES ARE SEEDED.** The bank's branch list normally
reaches `client.tenant_branches` through a migration's backfill, which reads
the tenant's published configuration — and that backfill runs ONCE, at
migration time. A tenant seeded AFTERWARDS would have no branches at all, and
the customer's branch-selection step reads the table: the customer would be
offered nothing and the journey could not be completed. So the seeder writes
the branches itself, from the same payload the backfill reads.

**WHY IT IS A SCRIPT AND NOT PART OF THE DATABASE INIT.** Because the init
scripts in `init/` run as the database owner on first boot, and this script
deliberately does NOT: it writes through the same owner the application uses,
but it is a separate, re-runnable step. A seeder that ran inside the init
directory would make a developer's database non-reproducible — every `down -v`
would silently reseed, and a developer who wanted an empty database could not
have one.

**WHY THE HASHING IS DONE HERE AND NOT BY THE APPLICATION.** The API key is
hashed with SHA-256, hex-encoded, lowercase — exactly as
`ApiKeyResolver.hashKey` does it. The password is hashed with Argon2id, exactly
as `PasswordService` does it. Both are re-implementations of the application's
logic, which is the one thing this script must get right: a key hashed
differently is a key that does not authenticate, and the failure looks like a
bug in the API rather than in the seeder.

**THE CREDENTIALS ARE PRINTED, NOT STORED.** The API key's plaintext is
returned exactly once by the application, so the seeder has to know it at
insert time — and it prints it, so the developer can copy it. The password
hash goes in the database; the password itself is printed so the developer can
log in. Both are DEVELOPMENT-ONLY and are marked as such in the output.

**IT IS SAFE TO RE-RUN.** Every insert is idempotent on the natural key (the
tenant's name, the user's email), so running it twice updates rather than
duplicates.
"""

import argparse
import base64
import hashlib
import json
import os
import secrets
import sys

# --------------------------------------------------------------------------
# The constants that must match the application.
# --------------------------------------------------------------------------

# ApiKeyService.KEY_BYTES — 32 bytes of SecureRandom, Base64url, unpadded.
API_KEY_BYTES = 32

# ApiKeyService.PREFIX_LENGTH — the readable prefix kept for operators.
API_KEY_PREFIX_LENGTH = 12

# PasswordService's Argon2 parameters. These MUST match the application's or
# the seeded users cannot log in.
ARGON2_MEMORY_KIB = 19456
ARGON2_ITERATIONS = 2
ARGON2_PARALLELISM = 1
ARGON2_SALT_LENGTH = 16
ARGON2_HASH_LENGTH = 32

# # The roles a seeded staff user can hold. These are the application's own role
# names — a role that does not exist is a role the API will refuse to honour.
ROLE_MAKER = "MAKER"
ROLE_CHECKER = "CHECKER"
ROLE_TENANT_ADMIN = "TENANT_ADMIN"
ROLE_PLATFORM_ADMIN = "PLATFORM_ADMIN"

# The roles that WORK A QUEUE, and are therefore assigned a branch.
#
# **WHY A BRANCH IS MANDATORY FOR A MAKER OR A CHECKER.** The branch is not a
# convenience filter: the API enforces it in the SQL that reads the queue
# (a maker's own branch is a mandatory predicate, not a filter the caller can
# widen), and again in the decision endpoint, which refuses a case from another
# branch. A maker with NO assignment row therefore reaches NOTHING — the
# query is `AND FALSE` for them, not "everything". So a seeded maker with no
# assignment is a demo whose review queue is empty for a reason nobody can
# see from the UI, and the seeder would be blamed for a rule it never applied.
#
# The administrators are NOT in this set. An administrator's reach is every
# branch of the tenant, and their assignment would be a lie about it — the
# schema allows it, but the resolver ignores it for an administrator anyway,
# so writing one would be a row that means nothing.
BRANCH_WORKING_ROLES = (ROLE_MAKER, ROLE_CHECKER)

# The three tenants. The names are the natural key, so re-running updates.
#
# THREE AND NOT ONE, because the isolation checks (task 3.6, and 10.7 which
# re-runs them with real data) need more than one tenant to compare against.
# A single-tenant database cannot prove isolation — it can only prove that the
# code works when there is nothing to isolate from.
TENANTS = [
    {
        "name": "Demo Bank of Bangladesh",
        "email": "api@demobank.bd",
        "environment": "SANDBOX",
        "users": [
            ("maker@demobank.bd", ROLE_MAKER),
            ("checker@demobank.bd", ROLE_CHECKER),
            ("admin@demobank.bd", ROLE_TENANT_ADMIN),
        ],
    },
    {
        "name": "Second Demo Bank",
        "email": "api@secondbank.bd",
        "environment": "SANDBOX",
        "users": [
            ("maker@secondbank.bd", ROLE_MAKER),
            ("checker@secondbank.bd", ROLE_CHECKER),
        ],
    },
    {
        "name": "Third Demo Bank",
        "email": "api@thirdbank.bd",
        "environment": "SANDBOX",
        "users": [
            ("maker@thirdbank.bd", ROLE_MAKER),
            ("checker@thirdbank.bd", ROLE_CHECKER),
        ],
    },
]

# THE PLATFORM TENANT.
#
# **WHY A PLATFORM ADMIN IS ANCHORED AT A TENANT.** `auth.users.client_id` is NOT NULL,
# and the schema says there are no global users in that table. So a PLATFORM_ADMIN is a
# staff user at a dedicated platform tenant — a tenant that owns no customer journey
# and whose only job is to onboard other tenants. Making the column nullable instead
# would be a schema migration on the auth path, which is a far bigger change than a
# seeding row, and it would leave the question "which tenant does this user belong
# to?" unanswered for every other role.
#
# **WHY IT IS SEEDED SEPARATELY AND NOT IN `TENANTS`.** The tenant list is the set of
# BANKS — the things a bank admin can be an admin of, and the things the platform
# admin onboards. Adding the platform tenant to that list would put a row in the
# tenant directory that is not a bank, and the platform admin would see it there.
# It is seeded separately, and the report says so.
PLATFORM_TENANT = {
    "name": "eKYC Platform",
    "email": "api@ekyc.local",
    "environment": "SANDBOX",
    "users": [
        ("platform@ekyc.local", ROLE_PLATFORM_ADMIN),
    ],
}

# The password every seeded user gets. DEVELOPMENT-ONLY, and deliberately the
# same for every user so the README can document one value.
DEV_PASSWORD = "DemoPass!2026"

# --------------------------------------------------------------------------
# The published configuration — the per-step configuration the customer flow
# renders FROM.
# --------------------------------------------------------------------------
#
# **WHY A PUBLISHED CONFIG VERSION IS SEEDED AT ALL.**
#
# The customer's steps are configured by the TENANT, not by the platform: the
# server's step registry decides what is legal, but WHICH steps exist, in what
# order, and what each one shows the customer all come from the tenant's
# published configuration. A session PINS a config version at creation, so a
# tenant with no published version cannot start a journey at all — the flow
# has nothing to pin.
#
# That is why the seeder used to leave the demo tenants with no published
# version: the customer journey could be driven by hand but never by the app,
# and the per-step configuration the client renders (which branches the bank
# offers, which questions the questionnaire asks) had nowhere to live.
#
# **WHY THE PER-STEP CONFIGURATION LIVES IN THE PAYLOAD.**
#
# `client.module_config` says which steps exist, their order, and what they
# depend on. It has no column for "what does this step SHOW" — and the schema
# says so explicitly: it is a table, not a list inside `config_versions.payload`,
# precisely because the FLOW's shape and the CONTENT of a step are different
# kinds of thing. So the flow's shape is in `module_config` and the content is
# in the payload's `stepConfig` map, keyed by the step type.
#
# The payload is free-form on purpose: the contracts library carries the map as
# `Map<StepType, Map<String, Object>>` so that adding a step's configuration
# never means changing the contracts library. The map's VALUES are the bank's
# own JSON, and the client reads what it recognises and ignores what it does
# not.

# The steps the demo banks enable, and what each one shows the customer.
#
# **WHY THESE STEPS.** The seeded journey is PHONE_OTP → BRANCH_DETAILS →
# NID_VERIFICATION → FACE_VERIFICATION → CUSTOMER_INFORMATION → ACCOUNT_TYPE →
# ACCOUNT_INFORMATION → NOMINEE_INFORMATION → SERVICE_ENROLLMENT: nine steps a
# customer can complete in a browser, so the seeded journey can genuinely reach
# its end. The camera steps — liveness, face match — are real steps in the
# platform, but a demo configuration that ends in a camera prompt is a demo a
# developer cannot finish.
#
# **WHY FACE_VERIFICATION IS SEEDED.** It is a camera step, but the selfie is
# the one camera step the customer can always finish: a browser that refuses
# the camera still has a file-upload fallback, and the bypass is on in the
# local profile. The step is optional for a tenant — the administrator can
# switch it off — but it is ON by default, so the seeded journey exercises it.
#
# **THE QUESTIONNAIRE IS NOT ONE OF THEM.** The platform used to ask the
# customer why they wanted the account, as a ninth and final step. The
# bank's own account-opening journey does not ask it, so the platform
# RETIRED it — it is no longer in the step registry, no tenant's
# configuration carries it, and a customer is never asked it. The step type
# is still in the contracts' enum and the column is still on the case, so
# the answers a customer gave while it was still asked are still readable on
# the cases that have them.
#
# **NID_VERIFICATION IS THE ONE CAMERA STEP HERE, AND IT IS THERE ON PURPOSE.**
# The customer photographs their national identity document. It is the one
# camera step the demo keeps because it is the step the customer journey is
# about, and because the client offers a DEV BYPASS on it — a button that
# stands in for the photograph so a demonstration can be walked through
# without a camera. The bypass is a CLIENT affordance: the server accepts
# whatever the step's `result` payload carries, exactly as it does for every
# other step.
#
# **THE POSITIONS ARE ZERO-BASED, AND PHONE_OTP IS AT ZERO ON PURPOSE.** PRD §5.2
# makes `PHONE_OTP` a FLOOR: it is always first, always mandatory, and never
# disableable. `ModuleConfig.validate` rejects any configuration that puts it
# anywhere else — "PHONE_OTP must be at position 0". The seeder writes the row
# directly, so the validator does not run on this path, but a payload the
# platform would refuse to publish is a payload that will fail the moment a
# developer publishes a configuration through the API instead of the seeder.
# So the positions here are the ones the validator accepts.
#
# **THE `depends_on` HERE IS THE PLATFORM'S OWN GRAPH, NOT A COPY.** The
# platform's step registry is what the runtime enforces, and
# `ModuleConfig.validate` checks a published configuration's `depends_on`
# against it. `NID_VERIFICATION` requires `PHONE_OTP` in the registry, so it
# says so here too — a configuration that contradicts the registry is one the
# publisher would refuse.
#
# **THE FAILURE POLICY USES TWO VOCABULARIES, AND BOTH ARE CORRECT.**
# `failure_policy` (the column) is the PLATFORM's vocabulary — HALT, CONTINUE,
# MANUAL_REVIEW — and it is what the column's check constraint accepts.
# `failurePolicy` (the payload) is the CONTRACT's vocabulary — RETRY, ABANDON,
# SKIP — and it is what `ModuleConfig.failurePolicy()` deserialises into. The
# API translates between them when it writes the column; the seeder writes both
# sides directly, so it has to know both.
DEMO_STEPS = [
    {
        "step_type": "PHONE_OTP",
        "position": 0,
        "required": True,
        "depends_on": [],
        "failure_policy": "HALT",
        "config": {},
    },
    {
        "step_type": "BRANCH_DETAILS",
        "position": 1,
        "required": True,
        "depends_on": [],
        "failure_policy": "HALT",
        # The branches the bank operates. The client RENDERS this list; it
        # cannot offer a branch the bank did not send, and it must not
        # invent one either — so the bank names them here.
        #
        # **THE EIGHT DIVISION BRANCHES, AND THEN THE SIX PLACED ONES.**
        #
        # The eight division branches are what the platform seeded before
        # branches knew a thana, and they are KEPT — with their existing
        # codes, their existing names and their existing division names.
        # They are the bank's own data, and an application already filed
        # under BRANCH-001 must still name BRANCH-001. They are LEGACY: a
        # customer chooses a district and a thana and then a branch IN that
        # thana, and a branch with no thana is in none of them — so the
        # customer is not offered them until an administrator has placed
        # them. The administrator IS offered them, with a note.
        #
        # The six placed branches are what a customer can actually be
        # filed under today. They sit in REAL districts and REAL thanas
        # taken from the platform's own reference data
        # (`client.locations_districts` and `client.locations_thanas`), so
        # the demo journey walks a cascade that agrees with the country:
        # a customer in Dhaka picks Dhaka, then picks a thana of Dhaka,
        # and is offered the branches of that thana.
        #
        # The district and the thana are given by CODE and by NAME, and
        # both are needed: the code is what the platform validates the
        # answer against, and the name is what a human reads. The thana's
        # code and name are of the SAME thana — the codes are not guessed
        # and the names are not invented.
        "config": {
            "mode": "CUSTOMER_SELECT",
            "branches": [
                {
                    "id": "BRANCH-001",
                    "name": "ঢাকা বিভাগীয় শাখা",
                    "nameEn": "Dhaka Division",
                    "district": "ঢাকা",
                },
                {
                    "id": "BRANCH-002",
                    "name": "চট্টগ্রাম বিভাগীয় শাখা",
                    "nameEn": "Chattogram Division",
                    "district": "চট্টগ্রাম",
                },
                {
                    "id": "BRANCH-003",
                    "name": "রাজশাহী বিভাগীয় শাখা",
                    "nameEn": "Rajshahi Division",
                    "district": "রাজশাহী",
                },
                {
                    "id": "BRANCH-004",
                    "name": "খুলনা বিভাগীয় শাখা",
                    "nameEn": "Khulna Division",
                    "district": "খুলনা",
                },
                {
                    "id": "BRANCH-005",
                    "name": "বরিশাল বিভাগীয় শাখা",
                    "nameEn": "Barishal Division",
                    "district": "বরিশাল",
                },
                {
                    "id": "BRANCH-006",
                    "name": "সিলেট বিভাগীয় শাখা",
                    "nameEn": "Sylhet Division",
                    "district": "সিলেট",
                },
                {
                    "id": "BRANCH-007",
                    "name": "রংপুর বিভাগীয় শাখা",
                    "nameEn": "Rangpur Division",
                    "district": "রংপুর",
                },
                {
                    "id": "BRANCH-008",
                    "name": "ময়মনসিংহ বিভাগীয় শাখা",
                    "nameEn": "Mymensingh Division",
                    "district": "ময়মনসিংহ",
                },
                {
                    "id": "BRANCH-101",
                    "name": "পল্টন শাখা",
                    "nameEn": "Paltan Branch",
                    "district": "ঢাকা",
                    "districtCode": "D01",
                    "thana": "পল্টন মডেল",
                    "thanaCode": "D01-0561",
                    "address": "পল্টন, ঢাকা",
                },
                {
                    "id": "BRANCH-102",
                    "name": "উত্তরা শাখা",
                    "nameEn": "Uttara Branch",
                    "district": "ঢাকা",
                    "districtCode": "D01",
                    "thana": "উত্তরা পূর্ব",
                    "thanaCode": "D01-0576",
                    "address": "উত্তরা, ঢাকা",
                },
                {
                    "id": "BRANCH-103",
                    "name": "সাভার শাখা",
                    "nameEn": "Savar Branch",
                    "district": "ঢাকা",
                    "districtCode": "D01",
                    "thana": "সাভার",
                    "thanaCode": "D01-0005",
                    "address": "সাভার, ঢাকা",
                },
                {
                    "id": "BRANCH-104",
                    "name": "চট্টগ্রাম সদর শাখা",
                    "nameEn": "Chattogram Sadar Branch",
                    "district": "চট্টগ্রাম",
                    "districtCode": "D17",
                    "thana": "দ্বৈমুরিং",
                    "thanaCode": "D17-0586",
                    "address": "দ্বৈমুরিং, চট্টগ্রাম",
                },
                {
                    "id": "BRANCH-105",
                    "name": "সীতাকুন্ড শাখা",
                    "nameEn": "Sitakunda Branch",
                    "district": "চট্টগ্রাম",
                    "districtCode": "D17",
                    "thana": "সীতাকুন্ড",
                    "thanaCode": "D17-0154",
                    "address": "সীতাকুন্ড, চট্টগ্রাম",
                },
                {
                    "id": "BRANCH-106",
                    "name": "সিলেট সদর শাখা",
                    "nameEn": "Sylhet Sadar Branch",
                    "district": "সিলেট",
                    "districtCode": "D60",
                    "thana": "সিলেট সদর",
                    "thanaCode": "D60-0369",
                    "address": "সিলেট সদর, সিলেট",
                },
            ],
        },
    },
    {
        "step_type": "NID_VERIFICATION",
        "position": 2,
        "required": True,
        # The NID photo needs the phone bound first — the phone is what binds
        # the session to a customer, and an identity check on an unbound
        # session has nobody to attach the result to. This mirrors the
        # platform's own registry, and `ModuleConfig.validate` rejects a
        # config whose `depends_on` contradicts it.
        "depends_on": ["PHONE_OTP"],
        "failure_policy": "HALT",
        # What the client renders on the NID step. The client asks for the
        # document type so the customer knows which side of the card to show.
        #
        # **AND BOTH SIDES ARE TAKEN.** The step photographs the front AND the
        # back of the card, and the client asks for them one at a time.
        "config": {
            "documentTypes": ["NID"],
            "acceptedFormats": ["image/jpeg", "image/png"],
            "sides": ["FRONT", "BACK"],
        },
    },
    {
        "step_type": "FACE_VERIFICATION",
        "position": 3,
        "required": True,
        # The selfie comes after the card, because it is a comparison against
        # the card. The registry says the same thing: `FACE_VERIFICATION`
        # requires `NID_VERIFICATION`, and a configuration whose `depends_on`
        # contradicts the registry is one the publisher would refuse.
        "depends_on": ["NID_VERIFICATION"],
        "failure_policy": "HALT",
        # What the client renders on the selfie step. The client opens the
        # FRONT camera, and the platform has a dev bypass for a machine with
        # no camera at all.
        "config": {
            "acceptedFormats": ["image/jpeg", "image/png"],
            "side": "SELFIE",
        },
    },
    {
        "step_type": "CUSTOMER_INFORMATION",
        "position": 4,
        "required": True,
        # The particulars come after the identity check, because the identity
        # check is what fills them in. The server PREFILLS the name, the
        # parents, the date of birth and the address from the NID result
        # when the document was read — and leaves them EMPTY when the NID was
        # BYPASSED, because there is nothing to prefill from.
        "depends_on": ["NID_VERIFICATION"],
        "failure_policy": "HALT",
        "config": {
            "fields": [
                {"name": "fullName", "label": "পূর্ণ নাম", "labelEn": "Full name",
                 "required": True, "prefilledFrom": "fullName"},
                {"name": "fatherName", "label": "পিতার নাম", "labelEn": "Father's name",
                 "required": True, "prefilledFrom": "fatherName"},
                {"name": "motherName", "label": "মাতার নাম", "labelEn": "Mother's name",
                 "required": True, "prefilledFrom": "motherName"},
                {"name": "spouseName", "label": "স্বামী/স্ত্রীর নাম",
                 "labelEn": "Spouse's name", "required": False},
                {"name": "dateOfBirth", "label": "জন্ম তারিখ", "labelEn": "Date of birth",
                 "required": True, "prefilledFrom": "dateOfBirth", "type": "DATE"},
                {"name": "gender", "label": "লিঙ্গ", "labelEn": "Gender",
                 "required": True, "type": "SINGLE_SELECT",
                 "options": [
                     {"value": "MALE", "label": "পুরুষ", "labelEn": "Male"},
                     {"value": "FEMALE", "label": "মহিলা", "labelEn": "Female"},
                     {"value": "OTHER", "label": "অন্যান্য", "labelEn": "Other"},
                 ]},
                {"name": "profession", "label": "পেশা", "labelEn": "Profession",
                 "required": True},
                {"name": "monthlyIncome", "label": "মাসিক আয়",
                 "labelEn": "Monthly income", "required": True, "type": "NUMBER"},
                {"name": "sourceOfFunds", "label": "আয়ের উৎস",
                 "labelEn": "Source of funds", "required": True},
                {"name": "email", "label": "ইমেইল", "labelEn": "Email",
                 "required": False, "type": "EMAIL"},
                {"name": "presentAddress", "label": "বর্তমান ঠিকানা",
                 "labelEn": "Present address", "required": True,
                 "prefilledFrom": "presentAddress"},
                {"name": "permanentAddress", "label": "স্থায়ী ঠিকানা",
                 "labelEn": "Permanent address", "required": False},
                {"name": "sameAsPresent", "label": "স্থায়ী ঠিকানা বর্তমানের মতো",
                 "labelEn": "Permanent address is the same as the present address",
                 "required": False, "type": "BOOLEAN"},
            ],
        },
    },
    {
        "step_type": "ACCOUNT_TYPE",
        "position": 5,
        "required": True,
        "depends_on": ["CUSTOMER_INFORMATION"],
        "failure_policy": "HALT",
        # The account types the bank offers. The client renders THIS list and
        # the server validates against IT — so a bank that offers two types
        # cannot have a customer pick one of the other three.
        #
        # The labels come in BOTH languages, the way the rest of the platform's
        # configuration is written: "labels" is the Bangla label and "labelsEn"
        # the English one. An English customer must not be shown "সঞ্চয়".
        "config": {
            "accountTypes": ["SAVINGS", "CURRENT", "STUDENT", "FIXED_DEPOSIT", "DPS"],
            "labels": {
                "SAVINGS": "সঞ্চয়", "CURRENT": "চলতি", "STUDENT": "শিক্ষার্থী",
                "FIXED_DEPOSIT": "ফিক্সড ডিপোজিট", "DPS": "ডিপিএস",
            },
            "labelsEn": {
                "SAVINGS": "Savings", "CURRENT": "Current", "STUDENT": "Student",
                "FIXED_DEPOSIT": "Fixed deposit", "DPS": "DPS",
            },
        },
    },
    {
        "step_type": "ACCOUNT_INFORMATION",
        "position": 6,
        "required": True,
        "depends_on": ["ACCOUNT_TYPE"],
        "failure_policy": "HALT",
        "config": {
            "currency": "BDT",
            # The platform's currency list is BDT and USD, in that order, and the
            # server's validator reads this same list — so a currency offered here
            # can never be refused, and a currency not offered here cannot be
            # submitted. EUR was dropped: the platform does not offer it.
            "currencies": ["BDT", "USD"],
            "modeOfOperation": ["SINGLE", "JOINT"],
            "maximumInitialDeposit": 10000000,
        },
    },
    {
        "step_type": "NOMINEE_INFORMATION",
        "position": 7,
        "required": True,
        "depends_on": ["ACCOUNT_INFORMATION"],
        "failure_policy": "HALT",
        # The shares must add up to one hundred — a nomination that accounts
        # for ninety per cent leaves the bank with a gap it cannot pay out on.
        # A nominee under eighteen needs a guardian named for them.
        "config": {
            "minimumNominees": 1,
            "maximumNominees": 4,
            "totalSharePercentage": 100,
            "guardianAge": 18,
            "fields": [
                {"name": "fullName", "label": "নাম", "labelEn": "Full name",
                 "required": True},
                {"name": "relationship", "label": "সম্পর্ক", "labelEn": "Relationship",
                 "required": True},
                {"name": "dateOfBirth", "label": "জন্ম তারিখ",
                 "labelEn": "Date of birth", "required": True, "type": "DATE"},
                {"name": "nidOrBirthCertificateNo", "label": "নিড বা জন্ম নিবন্ধন নম্বর",
                 "labelEn": "NID or birth certificate number", "required": True},
                {"name": "address", "label": "ঠিকানা", "labelEn": "Address", "required": True},
                {"name": "sharePercentage", "label": "শতাংশ",
                 "labelEn": "Share percentage", "required": True, "type": "NUMBER"},
                {"name": "guardianName", "label": "অভিভাবকের নাম",
                 "labelEn": "Guardian's name", "required": False},
                {"name": "guardianRelationship", "label": "অভিভাবকের সম্পর্ক",
                 "labelEn": "Guardian's relationship", "required": False},
            ],
        },
    },
    {
        "step_type": "SERVICE_ENROLLMENT",
        "position": 8,
        "required": True,
        "depends_on": ["NOMINEE_INFORMATION"],
        "failure_policy": "HALT",
        # The services are each a yes or a no, and each one is required — a
        # service left unanswered is a service the platform does not know
        # about.
        #
        # **THERE ARE THREE, AND THE TERMS BOX IS NOT ONE OF THEM.** The
        # customer is asked about internet banking, a debit card and a cheque,
        # and nothing else. The terms checkbox was removed from the step, so
        # it is not configured here either.
        "config": {
            "services": [
                {"name": "internetBanking", "label": "ইন্টারনেট ব্যাংকিং",
                 "labelEn": "Internet banking"},
                {"name": "debitCard", "label": "ডেবিট কার্ড",
                 "labelEn": "Debit card"},
                {"name": "cheque", "label": "চেক",
                 "labelEn": "Cheque"},
            ],
        },
    },
]

# The payload's non-step fields — the flow's own settings.
#
# **THE FIELD NAMES ARE THE CONTRACTS' NAMES, NOT PRETTIER ONES.** The payload is
# deserialised into `com.ekyc.contracts.config.ConfigVersionPayload` by a bare
# `ObjectMapper` whose `FAIL_ON_UNKNOWN_PROPERTIES` is ON, so a key the record
# does not declare makes the payload UNPARSEABLE — and an unparseable payload
# is a configuration that cannot be published at all. So `stepType` (not `type`),
# `dependsOn` (not `depends_on`), and `questionnaireId` (not `id`).
#
# `risk` carries the bank's screening settings. It is NOT null: the record's
# constructor requires `factors` and `thresholds` to be present, and a demo
# config with an empty risk half is a config that says "this bank does no
# screening", which is exactly what a demo config should say.
#
# `questionnaire` is NULL here: the platform's questionnaire tables are seeded by
# a different script, and a payload naming a questionnaire that does not exist
# is a payload that points at nothing.
DEMO_PAYLOAD = {
    "version": 1,
    "modules": [
        {"stepType": "PHONE_OTP", "enabled": True, "required": True, "position": 0,
         "dependsOn": [], "failurePolicy": "RETRY"},
        {"stepType": "BRANCH_DETAILS", "enabled": True, "required": True, "position": 1,
         "dependsOn": [], "failurePolicy": "RETRY"},
        {"stepType": "NID_VERIFICATION", "enabled": True, "required": True, "position": 2,
         "dependsOn": ["PHONE_OTP"], "failurePolicy": "RETRY"},
        {"stepType": "FACE_VERIFICATION", "enabled": True, "required": True, "position": 3,
         "dependsOn": ["NID_VERIFICATION"], "failurePolicy": "RETRY"},
        {"stepType": "CUSTOMER_INFORMATION", "enabled": True, "required": True, "position": 4,
         "dependsOn": ["NID_VERIFICATION"], "failurePolicy": "RETRY"},
        {"stepType": "ACCOUNT_TYPE", "enabled": True, "required": True, "position": 5,
         "dependsOn": ["CUSTOMER_INFORMATION"], "failurePolicy": "RETRY"},
        {"stepType": "ACCOUNT_INFORMATION", "enabled": True, "required": True, "position": 6,
         "dependsOn": ["ACCOUNT_TYPE"], "failurePolicy": "RETRY"},
        {"stepType": "NOMINEE_INFORMATION", "enabled": True, "required": True, "position": 7,
         "dependsOn": ["ACCOUNT_INFORMATION"], "failurePolicy": "RETRY"},
        {"stepType": "SERVICE_ENROLLMENT", "enabled": True, "required": True, "position": 8,
         "dependsOn": ["NOMINEE_INFORMATION"], "failurePolicy": "RETRY"},
    ],
    "risk": {
        "version": 1,
        "factors": [],
        "thresholds": [],
    },
    "questionnaire": None,
}


# --------------------------------------------------------------------------
# The hashing — byte-for-byte what the application does.
# --------------------------------------------------------------------------


def hash_api_key(plaintext):
    """
    SHA-256, hex-encoded, lowercase.

    This is `ApiKeyResolver.hashKey` exactly. The encoding has to match the
    one the key-creation path writes to the database, and it has to be
    identical on every platform — which is why it is a hex encoding of the
    UTF-8 bytes and not, say, a platform-default-charset digest.
    """
    return hashlib.sha256(plaintext.encode("utf-8")).hexdigest()


def generate_api_key():
    """
    256 bits from a CSPRNG, Base64url, unpadded.

    Base64URL, not Base64: the standard alphabet carries `+` and `/`, which are
    legal in a header but need escaping in a URL and in a JSON string in some
    clients. Unpadded, so there is no `=` to trip over.

    Not a UUID: `UUID.randomUUID()` is a CSPRNG but only 122 bits, and it is
    versioned and variant-flagged — four bits are not random.
    """
    return base64.urlsafe_b64encode(
        secrets.token_bytes(API_KEY_BYTES)
    ).decode("ascii").rstrip("=")


def hash_password(password):
    """
    Argon2id, in the PHC string format Spring's `Argon2PasswordEncoder`
    writes.

    `spring-security-crypto` does not expose Argon2 through Python, so this
    uses the `argon2-cffi` package if it is installed, and otherwise says so
    clearly rather than silently producing a hash the API will refuse.
    """
    try:
        import argon2
    except ImportError:
        sys.stderr.write(
            "ERROR: the 'argon2-cffi' package is required to seed staff users.\n"
            "       Install it with:  pip install argon2-cffi\n"
            "       (the API keys and the tenants do not need it — only the\n"
            "        staff passwords do.)\n"
        )
        raise

    salt = secrets.token_bytes(ARGON2_SALT_LENGTH)

    from argon2.low_level import Type, hash_secret_raw

    digest = hash_secret_raw(
        secret=password.encode("utf-8"),
        salt=salt,
        time_cost=ARGON2_ITERATIONS,
        memory_cost=ARGON2_MEMORY_KIB,
        parallelism=ARGON2_PARALLELISM,
        hash_len=ARGON2_HASH_LENGTH,
        type=Type.ID,
    )

    # The PHC string: $argon2id$v=19$m=...,t=...,p=...$salt$hash
    # The salt and the hash are BOTH Base64, unpadded — which is the
    # unpadded standard alphabet here, not the URL-safe one.
    def b64(raw):
        return base64.b64encode(raw).decode("ascii").rstrip("=")

    return (
        "$argon2id$v=19$m={},t={},p={}${}${}".format(
            ARGON2_MEMORY_KIB,
            ARGON2_ITERATIONS,
            ARGON2_PARALLELISM,
            b64(salt),
            b64(digest),
        )
    )


# --------------------------------------------------------------------------
# The database work.
# --------------------------------------------------------------------------


class Seeder:
    def __init__(self, connection):
        self.connection = connection
        self.results = []

    def seed_tenant(self, spec, is_platform=False):
        """
        Creates or updates one tenant with its key and its staff users.

        <p><strong>WHY THE PLATFORM TENANT GETS AN API KEY ANYWAY.</strong> The
        platform tenant owns no customer journey, so its key authenticates nothing. It
        is created because the schema's foreign keys and the seeder's own shape expect
        every tenant to have one, and a key that exists and is unused is a smaller
        surprise than a tenant row with no key at all.
        """
        name = spec["name"]

        with self.connection.cursor() as cursor:
            # ---- the tenant row ----
            #
            # **WHY THERE IS NO `INSERT ... ON CONFLICT DO NOTHING` HERE.**
            # `client.clients.name` carries NO unique constraint — a bank may legitimately
            # have two rows with the same display name in different environments — so
            # `ON CONFLICT DO NOTHING` has no conflict target to fire on and the INSERT
            # ALWAYS succeeds. That produced a NEW tenant on every run of the seeder:
            # the demo banks multiplied with each seeding, the platform console listed
            # them all, and the users stayed attached to the OLDEST one (the lookup
            # below orders by `created_at`).
            #
            # The lookup is therefore the only path that can decide. The tenant is
            # found by name, and it is CREATED only when no row carries that name.
            # The seeder therefore converges: run it twice and the second run updates
            # the rows the first run created.
            cursor.execute(
                "SELECT id FROM client.clients WHERE name = %s ORDER BY created_at LIMIT 1",
                (name,),
            )
            row = cursor.fetchone()
            if row is None:
                cursor.execute(
                    """
                    INSERT INTO client.clients (name, environment, status, contact_email)
                    VALUES (%s, %s, 'ACTIVE', %s)
                    RETURNING id
                    """,
                    (name, spec["environment"], spec["email"]),
                )
                client_id = cursor.fetchone()[0]
            else:
                client_id = row[0]
                cursor.execute(
                    """
                    UPDATE client.clients
                    SET environment = %s, status = 'ACTIVE', contact_email = %s
                    WHERE id = %s
                    """,
                    (spec["environment"], spec["email"], client_id),
                )

            # ---- the API key ----
            plaintext = generate_api_key()
            key_hash = hash_api_key(plaintext)
            prefix = plaintext[:API_KEY_PREFIX_LENGTH]

            # A tenant may have several keys; the seeder keeps ONE, and
            # replaces it, so re-running does not accumulate keys. The old row
            # is revoked rather than deleted — a key that once existed must
            # not simply vanish from the audit trail.
            cursor.execute(
                """
                UPDATE client.api_keys
                SET status = 'REVOKED', revoked_at = now()
                WHERE client_id = %s AND status = 'ACTIVE'
                """,
                (client_id,),
            )
            cursor.execute(
                """
                INSERT INTO client.api_keys
                    (id, client_id, key_prefix, key_hash, environment, status, created_at)
                VALUES (gen_random_uuid(), %s, %s, %s, %s, 'ACTIVE', now())
                """,
                (client_id, prefix, key_hash, spec["environment"]),
            )

            # ---- the bank's branches ----
            #
            # ONLY FOR A BANK, AND BEFORE THE STAFF — because the staff
            # assignment below names one of these branches, and a branch
            # that does not exist yet cannot be assigned.
            #
            # **WHY THE SEEDER WRITES THEM AT ALL, WHEN THE MIGRATION BACKFILLS
            # THEM FROM THE PAYLOAD.** The backfill (`client` V16) reads each
            # tenant's config payload and copies its branches into the table.
            # It runs ONCE, at migration time — so it backfilled the tenants
            # that existed then, and a tenant seeded AFTERWARDS has no rows.
            # A seed into a database whose migrations are already applied is
            # the normal case for a developer (the stack comes up, then the
            # seeder runs), and that tenant would offer its customers NO
            # branches at all: the customer's branch-selection step reads the
            # table, finds nothing, and the journey cannot be completed.
            #
            # So the seeder writes the branches itself, from the same payload
            # the backfill reads. The two agree, because they read the same
            # source — the bank's own configuration — so a tenant seeded
            # before the migration and a tenant seeded after it end up with
            # the same branches.
            if not is_platform:
                self.seed_branches(cursor, client_id)

            # ---- the staff users ----
            users = []
            for email, role in spec["users"]:
                password_hash = hash_password(DEV_PASSWORD)

                cursor.execute(
                    """
                    INSERT INTO auth.users
                        (id, client_id, email, password_hash, must_change_password,
                         status, failed_login_count, token_version, created_at, updated_at)
                    VALUES (gen_random_uuid(), %s, %s, %s, false, 'ACTIVE', 0, 0, now(), now())
                    ON CONFLICT (client_id, email) DO UPDATE
                    SET password_hash = EXCLUDED.password_hash,
                        must_change_password = false,
                        status = 'ACTIVE',
                        updated_at = now()
                    RETURNING id
                    """,
                    (client_id, email, password_hash),
                )
                user_id = cursor.fetchone()[0]

                cursor.execute(
                    """
                    INSERT INTO auth.user_roles (id, client_id, user_id, role, created_at)
                    VALUES (gen_random_uuid(), %s, %s, %s, now())
                    ON CONFLICT (user_id, role) DO NOTHING
                    """,
                    (client_id, user_id, role),
                )

                # ---- the branch assignment ----
                #
                # **WHY THIS IS INSIDE THE USER LOOP AND NOT AFTER IT.** The
                # assignment is keyed on the USER (`auth.user_branches` has the
                # primary key `(user_id, client_id)`), and the user id is only
                # known once the row is in. So the assignment cannot be written
                # before the user, and it is written per user rather than per
                # tenant.
                branch_code = None
                if role in BRANCH_WORKING_ROLES:
                    branch_code = self.assign_branch(cursor, client_id, user_id, email)

                users.append((email, role, password_hash, branch_code))

            # ---- the published configuration ----
            #
            # ONLY FOR A BANK. The platform tenant owns no customer journey, so it
            # gets no configuration: a platform tenant with a published config
            # version would look, in the tenant directory, like a bank that could
            # start a journey — and it could not, because it has no branches and no
            # customer-facing modules.
            if not is_platform:
                config_version_id = self.publish_config_version(client_id)

                # ---- the bank's own choice of steps ----
                #
                # `client.tenant_kyc_steps` is the TENANT ADMINISTRATOR's toggle: which
                # of the nine steps this bank asks its customers for. The configuration
                # version says what the bank has PUBLISHED — the nine steps, their order
                # and their content — and this says which of them are ON today.
                #
                # **WHY THE SEEDER WRITES ALL NINE ON, EXPLICITLY.** The API already
                # treats "no row" as "all nine on", so a demo tenant with no rows would
                # behave correctly. But the demo tenant is created AFTER the migration
                # that backfilled the existing tenants — so it has no rows, while every
                # other tenant in the database has nine. Two tenants that mean the same
                # thing would look different in the table, and a reader of the table
                # would have to know the default to understand it. Writing the nine rows
                # makes the demo bank's state explicit and identical to what the
                # administrator's own settings page writes.
                #
                # **AND WHY THIS IS AN INSERT THAT DOES NOT OVERWRITE.** The seeder
                # converges: run it twice and the second run must not multiply the rows.
                # But it must also not UNDO an administrator's choice — a bank that
                # switched the nomination step off and then had the seeder run would find
                # the step back on, and every customer who started a journey since would
                # suddenly be asked a question the bank had stopped asking. So the row is
                # written ONLY when it does not exist; a row that is already there is left
                # exactly as the administrator left it.
                for step in DEMO_STEPS:
                    cursor.execute(
                        """
                        INSERT INTO client.tenant_kyc_steps
                            (client_id, step_type, enabled, position, created_at, updated_at)
                        VALUES (%s, %s, true, %s, now(), now())
                        ON CONFLICT (client_id, step_type) DO NOTHING
                        """,
                        (client_id, step["step_type"], step["position"]),
                    )

        self.results.append(
            {
                "tenant": name,
                "client_id": str(client_id),
                "api_key": plaintext,
                "api_key_prefix": prefix,
                "users": users,
                "is_platform": is_platform,
                "config_version_id": (
                    None if is_platform else str(config_version_id)
                ),
            }
        )
        return self.results[-1]

    def seed_branches(self, cursor, client_id):
        """
        Writes the bank's own branches into `client.tenant_branches`.

        <p><strong>WHY THIS READS THE PAYLOAD AND NOT A LIST IN THIS SCRIPT.</strong>
        The bank's branches live in its BRANCH_DETAILS step configuration, and
        that is where the customer's branch picker gets them from. A second
        copy of the list here would be a second thing to keep in step with the
        first — and the branch codes are the identity of a branch, so a
        disagreement between the two copies would show up as a customer being
        offered a branch the bank does not operate, or a maker assigned to a
        branch no case can carry.

        <p><strong>WHY IT IS AN INSERT THAT DOES NOT OVERWRITE.</strong> The
        seeder converges, and a branch an administrator has CLOSED must stay
        closed: re-running the seeder must not silently reopen a branch the
        bank took out of service, because the customer's picker would offer it
        again. So the row is written only when it does not exist, and a row
        that is already there keeps the administrator's status and spelling.

        <p><strong>AND WHY IT IS WRITTEN BEFORE THE STAFF.</strong> A maker's
        assignment names a branch, and the branch has to exist for the
        assignment to mean anything.

        <p><strong>AND WHY THE LOCATION IS WRITTEN TOO.</strong> The eight
        division branches have none — they are LEGACY, and the customer is
        not offered them until an administrator has placed them. The six
        placed branches carry the district and the thana they are in, and
        that is what makes them OFFERABLE: a customer picks a district, then
        a thana of it, and is offered the branches of that thana. A branch
        without a thana is in no thana, and is in no cascade.

        <p><strong>AND WHY THE LEGACY ROWS ARE NOT GIVEN ONE HERE.</strong>
        The seeder is the DEMO's seeder, and it converges: it writes what
        does not exist and leaves what does. An administrator who has
        placed a legacy branch — given it a district and a thana — has said
        where that branch is, and a re-run must not undo that. So the
        legacy rows are written exactly as they always were, and only the
        placed ones carry a location.
        """
        branches = None
        for step in DEMO_STEPS:
            if step["step_type"] == "BRANCH_DETAILS":
                branches = step["config"].get("branches")
                break

        if not branches:
            return

        for branch in branches:
            code = branch.get("id")
            if not code:
                continue

            cursor.execute(
                """
                INSERT INTO client.tenant_branches
                    (client_id, code, name, name_en, district, status,
                     district_code, thana_code, thana, address,
                     created_at, updated_at)
                VALUES (%s, %s, %s, %s, %s, 'ACTIVE',
                        %s, %s, %s, %s, now(), now())
                ON CONFLICT (client_id, code) DO NOTHING
                """,
                (
                    client_id,
                    code,
                    branch.get("name") or code,
                    branch.get("nameEn"),
                    branch.get("district"),
                    branch.get("districtCode"),
                    branch.get("thanaCode"),
                    branch.get("thana"),
                    branch.get("address"),
                ),
            )

    def assign_branch(self, cursor, client_id, user_id, email):
        """
        Assigns one of the tenant's own branches to a maker or a checker.

        <p><strong>WHY THE BRANCH COMES FROM THE TENANT'S OWN TABLE, AND NOT FROM
        A CONSTANT IN THIS SCRIPT.</strong> The bank names its branches — that is
        what `client.tenant_branches` is for, and it is what the customer's
        branch-selection step renders. A branch code invented here would be a
        branch the bank does not operate, so the case it files would carry a
        branch nobody works at, and the maker who could reach it would be
        reaching a branch the customer could never have chosen. The assignment
        must name a branch that is REAL for this tenant.

        <p><strong>WHY IT IS THE FIRST BRANCH A CUSTOMER CAN BE FILED
        UNDER.</strong> A seeded maker works one branch, and the demo's cases
        are raised at a branch the customer actually chose — so the maker has
        to be at a branch the customer could choose. The eight legacy division
        branches are NOT such a branch: they have no thana, so the customer's
        cascade cannot reach them, so a case can never carry them, and a maker
        assigned to one would see an EMPTY QUEUE — a demo that looks broken.

        So the assignment is the first ACTIVE branch that NAMES a thana,
        ordered by its code so the choice is deterministic and a re-run does
        not move people between branches. A tenant whose branches are all
        legacy, or all closed, has no such branch — and then nothing is
        written and the seeder says so.

        <p><strong>WHY IT IS AN UPDATE, NOT AN INSERT-IF-ABSENT.</strong> The
        seeder converges on everything else, and this is the same: re-running
        must leave the assignment where it is. But the branch codes are sorted
        and the seed is deterministic, so a re-run normally writes the same
        value back — which also REPAIRS the case where an administrator moved
        a maker and the seeder's own state was the one true. Either way the
        row is written through the natural key, so the table never
        accumulates a second assignment for the same person.

        <p><strong>AND WHEN THE TENANT HAS NO BRANCH AT ALL, NOTHING IS WRITTEN
        AND THE SEEDER SAYS SO.</strong> A maker with no assignment reaches
        nothing — so a tenant whose branches have all been closed has a
        deliberately empty queue, and the operator needs to be told that rather
        than left to wonder.
        """
        cursor.execute(
            """
            SELECT code
            FROM client.tenant_branches
            WHERE client_id = %s AND status = 'ACTIVE'
              AND thana_code IS NOT NULL
            ORDER BY code
            LIMIT 1
            """,
            (client_id,),
        )
        row = cursor.fetchone()
        if row is None:
            sys.stderr.write(
                "WARNING: tenant {} has no ACTIVE branch, so {} was left with no branch "
                "assignment — a maker or a checker with no assignment reaches NO cases.\n"
                .format(client_id, email)
            )
            return None

        branch_code = row[0]

        cursor.execute(
            """
            INSERT INTO auth.user_branches
                (client_id, user_id, branch_code, created_at, updated_at)
            VALUES (%s, %s, %s, now(), now())
            ON CONFLICT (user_id, client_id) DO UPDATE
            SET branch_code = EXCLUDED.branch_code,
                updated_at = now()
            """,
            (client_id, user_id, branch_code),
        )
        return branch_code

    def publish_config_version(self, client_id):
        """
        Publishes the demo configuration for one tenant, converging.

        <p><strong>WHY THE LOOKUP IS THE ONLY PATH THAT CAN DECIDE.</strong> The
        same rule the tenant insert follows: the version number is the natural
        key, and the payload carries no constraint a conflict could fire on. So
        the version is FOUND FIRST, and a row is written only when there is none.

        <p><strong>WHY A NEW VERSION RATHER THAN AN UPDATE OF THE OLD ONE.</strong> A
        published configuration is the record of what a customer was verified
        under. Changing a published version's payload in place would rewrite
        history: a session pinned to version 1 would silently get a different
        configuration than the one it started under. So the payload changes
        produce a NEW version, and the old one is ARCHIVED — which is what the
        schema's three states are for.

        <p><strong>WHY THE SEEDING IS CONVERGING ANYWAY.</strong> The demo payload
        does not change between runs, so the second run finds the version it
        published the first time and leaves it alone. If the payload DID change,
        a new version would be published and the previous one archived — the
        sessions already pinned to the old version keep the old configuration,
        and the new sessions get the new one.
        """
        payload = dict(DEMO_PAYLOAD)
        payload["stepConfig"] = {
            step["step_type"]: step["config"] for step in DEMO_STEPS
        }

        with self.connection.cursor() as cursor:
            # THE EXISTING PUBLISHED VERSION, IF THERE IS ONE.
            cursor.execute(
                """
                SELECT id, version, payload
                FROM client.config_versions
                WHERE client_id = %s AND status = 'PUBLISHED'
                ORDER BY version DESC
                LIMIT 1
                """,
                (client_id,),
            )
            row = cursor.fetchone()

            if row is not None and row[2] == payload:
                # THE SAME CONFIGURATION IS ALREADY PUBLISHED. Nothing to do — and
                # in particular, no new version, so a re-run does not churn the
                # version numbers a session may have pinned.
                return row[0]

            if row is not None:
                # THE PAYLOAD CHANGED. The old version is ARCHIVED, not deleted:
                # a session pinned to it still refers to it, and the record of
                # what a customer was verified under must survive.
                cursor.execute(
                    """
                    UPDATE client.config_versions
                    SET status = 'ARCHIVED'
                    WHERE id = %s
                    """,
                    (row[0],),
                )
                next_version = row[1] + 1
            else:
                next_version = 1

            cursor.execute(
                """
                INSERT INTO client.config_versions
                    (id, client_id, version, status, payload, published_at, created_at)
                VALUES (gen_random_uuid(), %s, %s, 'PUBLISHED', %s, now(), now())
                RETURNING id
                """,
                (client_id, next_version, json.dumps(payload)),
            )
            config_version_id = cursor.fetchone()[0]

            # ---- the steps ----
            #
            # `client.module_config` says WHICH steps exist, in what order, and
            # what they depend on. The rows are replaced rather than merged: the
            # seeded configuration is the whole truth about the demo flow, and a
            # step that is no longer enabled must not survive as an enabled row.
            cursor.execute(
                "DELETE FROM client.module_config WHERE config_version_id = %s",
                (config_version_id,),
            )
            for step in DEMO_STEPS:
                cursor.execute(
                    """
                    INSERT INTO client.module_config
                        (id, client_id, config_version_id, step_type, enabled, required,
                         position, depends_on, failure_policy, created_at)
                    VALUES (gen_random_uuid(), %s, %s, %s, true, %s, %s, %s, %s, now())
                    """,
                    (
                        client_id,
                        config_version_id,
                        step["step_type"],
                        step["required"],
                        step["position"],
                        json.dumps(step["depends_on"]),
                        step["failure_policy"],
                    ),
                )

        return config_version_id


def main():
    parser = argparse.ArgumentParser(
        description="Seed the demo tenants, API keys and staff users. DEVELOPMENT ONLY."
    )
    parser.add_argument(
        "--dsn",
        default=os.environ.get(
            "EKYC_SEED_DSN", "postgresql://ek_admin:ek_admin@localhost:5432/ekyc"
        ),
        help="the database to seed",
    )
    parser.add_argument(
        "--tenants",
        type=int,
        default=len(TENANTS),
        help="how many of the demo tenants to seed",
    )
    parser.add_argument(
        "--no-platform",
        action="store_true",
        help="skip the platform tenant and its platform administrator",
    )
    args = parser.parse_args()

    try:
        import psycopg
    except ImportError:
        sys.stderr.write(
            "ERROR: the 'psycopg' package is required. Install it with:  pip install psycopg\n"
        )
        return 1

    try:
        connection = psycopg.connect(args.dsn)
    except Exception as error:
        sys.stderr.write("ERROR: could not connect to {}: {}\n".format(args.dsn, error))
        return 1

    seeder = Seeder(connection)
    try:
        with connection:
            for spec in TENANTS[: args.tenants]:
                seeder.seed_tenant(spec)

            # The platform tenant goes LAST, so it never appears in the tenant
            # directory's seed order as one of the demo banks — it is not one.
            if not args.no_platform:
                seeder.seed_tenant(PLATFORM_TENANT, is_platform=True)
    except Exception as error:
        sys.stderr.write("ERROR: the seed failed and was rolled back: {}\n".format(error))
        return 1
    finally:
        connection.close()

    # ---- the report ----
    print("")
    print("=" * 78)
    print("DEMO DATA SEEDED — DEVELOPMENT CREDENTIALS, NOT FOR PRODUCTION")
    print("=" * 78)
    print("")
    print("LOG IN AT /auth/login WITH THE EMAIL AND THE PASSWORD — NO TENANT, NO CLIENT ID.")
    print("THE ROLE DECIDES WHERE YOU LAND: PLATFORM_ADMIN → /admin/platform,")
    print("TENANT_ADMIN → /admin/tenant/staff, MAKER or CHECKER → /review.")
    print("")
    for result in seeder.results:
        label = "PLATFORM" if result.get("is_platform") else "Tenant"
        print("{}: {} ({})".format(label, result["tenant"], result["client_id"]))
        print("  API key (send as 'X-API-Key'): {}".format(result["api_key"]))
        print("  key prefix:                  {}".format(result["api_key_prefix"]))
        for email, role, _, branch_code in result["users"]:
            print("  staff user: {:<28} role: {}".format(email, role))
            if branch_code:
                print("  {:<28} branch: {}".format("", branch_code))
        print("  staff password (all users):  {}".format(DEV_PASSWORD))
        print("")
    print("=" * 78)
    print("THE STAFF USERS ARE SEEDED WITH must_change_password = false SO THAT A")
    print("DEVELOPER CAN LOG IN AND SEE THE FLOW. A PRODUCTION SEED MUST SET IT")
    print("TO true, SO THAT THE FIRST LOGIN FORCES A PASSWORD CHANGE.")
    print("")
    print("EVERY RE-RUN ROTATES THE API KEYS. The keys printed above are the only")
    print("ones that work — a key from an earlier run has been revoked.")
    print("=" * 78)
    return 0


if __name__ == "__main__":
    sys.exit(main())
