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

# The roles a seeded staff user can hold. These are the application's own role
# names — a role that does not exist is a role the API will refuse to honour.
ROLE_MAKER = "MAKER"
ROLE_CHECKER = "CHECKER"
ROLE_TENANT_ADMIN = "TENANT_ADMIN"
ROLE_PLATFORM_ADMIN = "PLATFORM_ADMIN"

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
# **WHY THESE STEPS.** They are the steps a customer can complete in a browser
# without a camera, so the seeded journey can genuinely reach its end. The
# camera steps — document capture, liveness, face match — are real steps in the
# platform, but a demo configuration that ends in a camera prompt is a demo a
# developer cannot finish.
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
                    "name": "সিলেট বিভাগীয় শাখা",
                    "nameEn": "Sylhet Division",
                    "district": "সিলেট",
                },
            ],
        },
    },
    {
        "step_type": "QUESTIONNAIRE",
        "position": 2,
        "required": True,
        "depends_on": [],
        "failure_policy": "HALT",
        # The questions the customer answers. Each one names its own type, so
        # the client can render the right control without a second lookup.
        "config": {
            "questions": [
                {
                    "id": "purpose",
                    "type": "SINGLE_SELECT",
                    "label": "অ্যাকাউন্ট খোলার উদ্দেশ্য কী?",
                    "labelEn": "What is the purpose of the account?",
                    "required": True,
                    "options": [
                        {"value": "SAVINGS", "label": "সঞ্চয়", "labelEn": "Savings"},
                        {"value": "CURRENT", "label": "চলতি", "labelEn": "Current"},
                    ],
                },
                {
                    "id": "occupation",
                    "type": "TEXT",
                    "label": "পেশা কী?",
                    "labelEn": "What is your occupation?",
                    "required": True,
                },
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
        {"stepType": "QUESTIONNAIRE", "enabled": True, "required": True, "position": 2,
         "dependsOn": [], "failurePolicy": "RETRY"},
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
                users.append((email, role, password_hash))

            # ---- the published configuration ----
            #
            # ONLY FOR A BANK. The platform tenant owns no customer journey, so it
            # gets no configuration: a platform tenant with a published config
            # version would look, in the tenant directory, like a bank that could
            # start a journey — and it could not, because it has no branches and no
            # customer-facing modules.
            if not is_platform:
                config_version_id = self.publish_config_version(client_id)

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
        for email, role, _ in result["users"]:
            print("  staff user: {:<28} role: {}".format(email, role))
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
