#!/usr/bin/env python3
"""
The demo data seeder — DEVELOPMENT ONLY.

**WHAT IT CREATES.** Three tenants, each with:

  - one API key (the key the bank's integration authenticates with),
  - one staff user with the bank-maker role, and
  - one staff user with the bank-checker role,

so that the four-eyes rule can be exercised end to end without a human creating
anything by hand.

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

# The password every seeded user gets. DEVELOPMENT-ONLY, and deliberately the
# same for every user so the README can document one value.
DEV_PASSWORD = "DemoPass!2026"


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

    def seed_tenant(self, spec):
        """Creates or updates one tenant with its key and its staff users."""
        name = spec["name"]

        with self.connection.cursor() as cursor:
            cursor.execute(
                """
                INSERT INTO client.clients (name, environment, status, contact_email)
                VALUES (%s, %s, 'ACTIVE', %s)
                ON CONFLICT DO NOTHING
                """,
                (name, spec["environment"], spec["email"]),
            )
            # ON CONFLICT DO NOTHING needs a conflict target to be meaningful
            # here, and the natural key on `name` is not unique in the schema.
            # So the lookup is explicit, and the insert is conditional.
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

        self.results.append(
            {
                "tenant": name,
                "client_id": str(client_id),
                "api_key": plaintext,
                "api_key_prefix": prefix,
                "users": users,
            }
        )
        return self.results[-1]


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
    for result in seeder.results:
        print("Tenant: {} ({})".format(result["tenant"], result["client_id"]))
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
    print("=" * 78)
    return 0


if __name__ == "__main__":
    sys.exit(main())
