#!/usr/bin/env python3
"""
Cross-check the production environment contract across all three repositories.

WHY THIS SCRIPT EXISTS

The production deployment is described in THREE places, in THREE repositories:

  1. the two applications' `application-prod.yml` files, which declare the
     variables they need as BARE placeholders -- `${EKYC_DB_URL}`, with no
     default, so a missing one is a startup failure;
  2. `docker-compose.prod.yml` in this repository, which passes those
     variables into the containers and refuses to start without them;
  3. `.env.example` in this repository, which is where an operator is told to
     set them.

Three descriptions of one contract, in three repositories, with no pipeline
that sees more than one of them. That is the shape of a gap that stays open.

THE GAP THIS SCRIPT WAS WRITTEN FOR

Measured on 09 Dec 2026:

  * the API's prod profile declares 27 bare placeholders;
  * the worker's prod profile declares 29;
  * the two together are 32 distinct variables;
  * the API's startup validator (ProfileRequiredEnvValidator) guarded only
    14 of the API's 27 -- and the worker's prod profile had NO validator at
    all, so its 29 were unguarded;
  * `.env.example` was missing FIVE of the 32.

The missing five were EKYC_WEB_BASE_URL, EKYC_AWS_SES_FROM_ADDRESS,
EKYC_SMS_API_TOKEN, EKYC_SMS_SENDER_ID and EKYC_WEBHOOK_SECRET. An operator
who filled `.env.example` in completely and deployed would have had compose
fail on five variables with no indication that this file was where to set
them -- and, before the validators were added, the worker itself would have
BOOTTED without them and failed later inside the provider client.

WHAT THIS SCRIPT CHECKS

  1. every bare placeholder in either prod profile is declared in
     `.env.example`;
  2. every variable `docker-compose.prod.yml` requires is a bare placeholder
     in the application that reads it -- so compose does not demand a
     variable no application uses, and does not omit one it does;
  3. every bare placeholder in either prod profile is guarded by that
     application's startup validator.

Check 3 is the one that cannot be checked by a test in either application
repository, because the validators are two different classes with two
different maps, and only something that reads all of them can tell whether
the pair covers the union.

IT IS DELIBERATELY A SEPARATE SCRIPT, NOT A TEST IN EITHER REPOSITORY

For the same reason `check-rule-metrics.py` is: it has to see all three
repositories at once. A test in ekyc-api cannot see the worker's profile; a
test in ekyc-worker cannot see the API's; a test in this repository cannot
see either validator's REQUIRED map. Only a script that reads all of them
can catch the divergence.

HOW IT FINDS THE REPOSITORIES

It looks for them in BOTH of the shapes that occur, and uses whichever it
finds. This is not defensive programming for its own sake -- the two shapes
are the two real ones, and guessing wrong between them is exactly the kind of
defect this script exists to catch.

  * BESIDE this repository -- `../ekyc-api`, `../ekyc-worker`. This is the
    shape on a developer machine, where all four repositories sit in one
    working directory.

  * INSIDE this repository -- `./ekyc-api`, `./ekyc-worker`. This is the
    shape CI uses, because `actions/checkout` with a `path:` puts the
    checkout under the workspace, and the workspace IS this repository's
    directory when the job checked out this repository first.

THE FIRST VERSION OF THIS SCRIPT ONLY LOOKED BESIDE -- and it FAILED IN CI on
its first run, with:

    MISSING FILE: /home/runner/work/ekyc-platform-infra/ekyc-api/src/main/resources/application-prod.yml

which is the sibling shape, one level too high. The failure was correct
behaviour (the script refused to run against a missing file) and the wrong
assumption. **A checker that only runs in one layout is a checker that runs
in the layout its author happened to have.**
"""

import os
import re
import sys

# A placeholder with NO default: ${NAME}. The prod profiles use this shape
# precisely so that a missing variable fails the startup instead of falling
# back to a development value.
BARE_PLACEHOLDER = re.compile(r"\$\{([A-Za-z_][A-Za-z0-9_]*)\}")

# A placeholder WITH a default: ${NAME:default}. These are not required, so
# they are not part of the contract.
DEFAULTED_PLACEHOLDER = re.compile(r"\$\{[A-Za-z_][A-Za-z0-9_]*:")

# A declared variable in an .env file: NAME=value.
ENV_DECLARATION = re.compile(r"^([A-Z_][A-Z0-9_]*)\s*=", re.MULTILINE)

# A compose "required variable" interpolation: ${NAME:?message}. The message
# is a quoted string, so the pattern stops at the closing brace of the
# message rather than the end of the interpolation.
COMPOSE_REQUIRED = re.compile(r"\$\{([A-Za-z_][A-Za-z0-9_]*):\?")

# ANY placeholder, defaulted or not: ${NAME} and ${NAME:default}.
#
# This is a DIFFERENT question from "which are required". A variable with a
# default is still a variable the application reads, and compose may still
# legitimately require it — requiring it is how a production deploy is kept
# from silently inheriting a development default.
ANY_PLACEHOLDER = re.compile(r"\$\{([A-Za-z_][A-Za-z0-9_]*)")

# The AWS CREDENTIALS, which are NOT environment variables in the ordinary
# sense.
#
# The worker's base profile declares them as bare placeholders, but the
# production comment in that very file says: "THE AWS CREDENTIALS ARE NOT
# HERE, and that is deliberate. They come from the environment or the
# instance role, through the AWS SDK's own credential chain."
#
# So they are OPTIONAL in the deployment contract — the SDK falls back to
# the instance role — and requiring them in compose would break the
# instance-role deployment that the same file recommends.
AWS_CREDENTIAL_VARIABLES = {
    "EKYC_AWS_ACCESS_KEY_ID",
    "EKYC_AWS_SECRET_ACCESS_KEY",
    "EKYC_AWS_SESSION_TOKEN",
}

# The S3 endpoint override, which is for a MinIO-compatible endpoint and is
# genuinely optional: the production S3 endpoint is derived from the region.
S3_ENDPOINT_VARIABLE = "EKYC_S3_ENDPOINT"

HERE = os.path.dirname(os.path.abspath(__file__))
REPO_ROOT = os.path.dirname(HERE)
WORKSPACE = os.path.dirname(REPO_ROOT)

INFRA_DIR = REPO_ROOT


def _find_sibling(name):
    """Locate a sibling repository in whichever of the two real layouts it is.

    INSIDE this repository first, then BESIDE it. The CI layout is the
    inside one, so it is tried first -- and a stale sibling beside a fresh
    checkout inside would otherwise be read in preference to the code that
    was actually just committed.
    """
    inside = os.path.join(REPO_ROOT, name)
    if os.path.isdir(inside):
        return inside
    beside = os.path.join(WORKSPACE, name)
    if os.path.isdir(beside):
        return beside
    return None


API_DIR = _find_sibling("ekyc-api")
WORKER_DIR = _find_sibling("ekyc-worker")


def _profile(repository_dir, relative):
    """Build a path under a repository that may not have been found.

    When the repository was not found, the path is built against an empty
    base so that `os.path.exists` is False and `main()` reports the missing
    REPOSITORY with both layouts it looked in -- rather than the script
    dying here with a TypeError, which says nothing about what went wrong.
    """
    return os.path.join(repository_dir or "", relative)


API_PROD = _profile(API_DIR, "src/main/resources/application-prod.yml")
WORKER_PROD = _profile(WORKER_DIR, "src/main/resources/application-prod.yml")
API_BASE = _profile(API_DIR, "src/main/resources/application.yml")
WORKER_BASE = _profile(WORKER_DIR, "src/main/resources/application.yml")
ENV_EXAMPLE = os.path.join(INFRA_DIR, ".env.example")
PROD_COMPOSE = os.path.join(INFRA_DIR, "docker-compose.prod.yml")

# The compose-side ALIASES for the in-network addresses.
#
# `.env` holds the HOST-side addresses (`localhost:5432`) and those are
# correct for a process on the host and wrong for a process in a container,
# where `localhost` is the container itself. So the containers read their own
# variable names, and compose maps them:
#
#     EKYC_DB_URL         <- EKYC_CONTAINER_DB_URL
#     EKYC_KAFKA_BOOTSTRAP <- EKYC_CONTAINER_KAFKA_BOOTSTRAP
#     EKYC_REDIS_HOST     <- EKYC_CONTAINER_REDIS_HOST
#
# The alias names are NOT placeholders in either application's profile, so
# they are not part of the contract the applications declare — they are the
# compose side of it.
CONTAINER_ALIASES = {
    "EKYC_CONTAINER_DB_URL",
    "EKYC_CONTAINER_KAFKA_BOOTSTRAP",
    "EKYC_CONTAINER_REDIS_HOST",
}

# The alias MAPPING: which variable the compose file passes under an alias,
# and which alias it uses. The application's variable name is what the
# application reads; the alias is the compose-side name for the same value.
#
#     EKYC_DB_URL          <- EKYC_CONTAINER_DB_URL
#     EKYC_KAFKA_BOOTSTRAP <- EKYC_CONTAINER_KAFKA_BOOTSTRAP
#     EKYC_REDIS_HOST      <- EKYC_CONTAINER_REDIS_HOST
#
# So an application variable that is passed under an alias IS passed — the
# check has to know the mapping, or it reports a variable that is in fact
# reaching the container.
ALIAS_TARGETS = {
    "EKYC_DB_URL",
    "EKYC_KAFKA_BOOTSTRAP",
    "EKYC_REDIS_HOST",
}

# The two validators, and the map each one guards. The maps are read out of
# the source rather than imported, because these are different projects with
# different classpaths and the point is to check the SOURCE.
API_VALIDATOR = _profile(
    API_DIR, "src/main/java/com/ekyc/api/config/ProfileRequiredEnvValidator.java")
WORKER_VALIDATOR = _profile(
    WORKER_DIR, "src/main/java/com/ekyc/worker/config/ProfileRequiredEnvValidator.java")


def read(path):
    with open(path, encoding="utf-8") as handle:
        return handle.read()


def strip_comments(text):
    """Removes the YAML comment lines.

    A checker that reads comments counts the EXAMPLES in the documentation as
    if they were configuration. The prod compose file explains its own
    convention in a comment — `${VAR:?message}` — and a naive read of that
    file finds a variable named `VAR` that nothing reads.
    """
    lines = []
    for line in text.splitlines():
        stripped = line.lstrip()
        if stripped.startswith("#"):
            continue
        lines.append(line)
    return "\n".join(lines)


def bare_placeholders(path):
    """The distinct bare placeholders in a YAML file, in order of appearance.

    A placeholder WITH a default -- "${NAME:default}" -- is NOT a required
    variable, and the difference between "required" and "optional" is the
    whole point of this check. The bare pattern cannot tell the two apart on
    its own, because it stops at the first "}", so the defaulted ones are
    removed explicitly.
    """
    text = read(path)
    defaulted = set()
    for match in DEFAULTED_PLACEHOLDER.finditer(text):
        defaulted.add(match.group(0)[2:-1].split(":")[0])

    names = []
    for name in BARE_PLACEHOLDER.findall(text):
        if name not in names and name not in defaulted:
            names.append(name)
    return names


def any_placeholders(path):
    """Every placeholder in a YAML file, defaulted or not.

    A variable with a default is still a variable the application READS.
    Compose may legitimately require such a variable — requiring it is how a
    production deploy is kept from silently inheriting a development
    default, which is the reason `EKYC_DB_USER_AUTH` is required in the
    prod compose even though the base file gives it a default.
    """
    text = read(path)
    names = []
    for name in ANY_PLACEHOLDER.findall(text):
        if name not in names:
            names.append(name)
    return names


def guarded_variables(path):
    """The variable names a validator's REQUIRED map guards.

    Read out of the source's `requirements.put("<path>", "<VARIABLE>")` calls.
    That is the map's content, and reading it is more honest than importing
    the class: these are three separate projects with three separate
    classpaths, and this script is a source-level cross-check, not a runtime
    one.
    """
    if not os.path.exists(path):
        return None
    text = read(path)
    return set(re.findall(r'requirements\.put\("[^"]*",\s*"([A-Z_][A-Z0-9_]*)"\)', text))


def main():
    problems = []

    if API_DIR is None or WORKER_DIR is None:
        missing = []
        if API_DIR is None:
            missing.append("ekyc-api")
        if WORKER_DIR is None:
            missing.append("ekyc-worker")
        print("MISSING REPOSITORY: %s" % ", ".join(missing))
        print("Looked for each of them in BOTH of the two real layouts:")
        print("  inside: %s" % os.path.join(REPO_ROOT, "<repository>"))
        print("  beside: %s" % os.path.join(WORKSPACE, "<repository>"))
        print("This script must run from the ekyc-platform-infra repository, with "
              "ekyc-api and ekyc-worker checked out inside it or beside it.")
        return 1

    for path in (API_PROD, WORKER_PROD, ENV_EXAMPLE, PROD_COMPOSE):
        if not os.path.exists(path):
            print("MISSING FILE: %s" % path)
            print("This script must run from the ekyc-platform-infra repository, with "
                  "ekyc-api and ekyc-worker checked out inside it or beside it.")
            return 1

    api_bare = bare_placeholders(API_PROD)
    worker_bare = bare_placeholders(WORKER_PROD)

    # The BASE profiles matter, because a prod profile INHERITS them. The
    # worker's prod profile, for instance, inherits five bare AWS KMS and S3
    # placeholders from its base file — and those are exactly the variables
    # the prod profile's own document-provider guard needs.
    api_base_bare = bare_placeholders(API_BASE)
    worker_base_bare = bare_placeholders(WORKER_BASE)

    # THE BARE SET — the variables with NO default anywhere. These are the
    # ones an application cannot start without, and the ones the startup
    # validator must guard.
    api_all = sorted(set(api_bare) | set(api_base_bare))
    worker_all = sorted(set(worker_bare) | set(worker_base_bare))
    all_bare = sorted(set(api_all) | set(worker_all))

    # EVERY VARIABLE THE APPLICATIONS READ, defaulted or not. A variable with
    # a default is still read, and compose may still require it — requiring it
    # is how a production deploy is kept from silently inheriting a
    # development default.
    api_read = set(any_placeholders(API_PROD)) | set(any_placeholders(API_BASE))
    worker_read = set(any_placeholders(WORKER_PROD)) | set(any_placeholders(WORKER_BASE))
    all_read = api_read | worker_read

    # The variables the AWS SDK's own credential chain supplies, and the S3
    # endpoint override, which are optional in the deployment contract.
    credential_optional = AWS_CREDENTIAL_VARIABLES | {S3_ENDPOINT_VARIABLE}

    declared = set(ENV_DECLARATION.findall(read(ENV_EXAMPLE)))
    compose_required = set(COMPOSE_REQUIRED.findall(strip_comments(read(PROD_COMPOSE))))

    # -----------------------------------------------------------------------
    #  CHECK 1 — every bare placeholder is declared in .env.example
    #
    #  The AWS CREDENTIALS and the S3 endpoint are exempt: they are read, but
    #  they are supplied by the SDK's credential chain or are genuinely
    #  optional, and a `.env.example` line for them would suggest the
    #  operator must set them.
    # -----------------------------------------------------------------------
    missing_from_env = [name for name in all_bare
                        if name not in declared and name not in credential_optional]
    if missing_from_env:
        problems.append(
            ("BARE PLACEHOLDERS THAT .env.example DOES NOT DECLARE", missing_from_env,
             "An operator who fills .env.example in completely will still fail to "
             "deploy. Add each of them, with an empty value — the prod profile "
             "has no default, so an empty variable is a startup failure that "
             "names the variable, which is the correct outcome."))

    # -----------------------------------------------------------------------
    #  CHECK 2 — compose requires only variables the applications read
    #
    #  Two directions. A variable compose demands that no application reads
    #  is dead weight in the deploy contract; a variable an application
    #  needs that compose does not pass is one the operator sets and the
    #  container never sees.
    #
    #  The compose-side ALIASES are exempt from the first direction: they
    #  are not placeholders in either profile, because they are the compose
    #  side of the mapping rather than something an application reads.
    # -----------------------------------------------------------------------
    compose_only = sorted(compose_required - all_read - CONTAINER_ALIASES)
    if compose_only:
        problems.append(
            ("VARIABLES docker-compose.prod.yml REQUIRES THAT NO APPLICATION READS",
             compose_only,
             "Each of these makes the deploy fail on a variable that has no effect. "
             "Remove it from the compose file, or add the placeholder to the "
             "application's prod profile if it was meant to be configurable."))

    # The application's own variable name is what the container reads, so it
    # is what compose must pass — the alias is the compose side of that.
    #
    # ONLY THE BARE PLACEHOLDERS. A variable with a DEFAULT is optional by
    # design: the application starts without it, using the default. Requiring
    # compose to pass every defaulted variable would be demanding the
    # deployment reproduce every default explicitly, which is a different
    # policy — and one that would make the compose file enormous for no gain.
    #
    # The bare ones are the ones that MATTER here: the application cannot
    # start without them, so a container that never receives one fails its
    # startup validator naming a variable the operator cannot influence.
    not_passed = sorted(set(all_bare) - compose_required - credential_optional
                         - ALIAS_TARGETS)
    if not_passed:
        problems.append(
            ("BARE PLACEHOLDERS THAT docker-compose.prod.yml DOES NOT PASS",
             not_passed,
             "These are read by an application's profile but never reach the "
             "container. The application will fail its own startup validator "
             "naming a variable the operator cannot influence from the compose "
             "file."))

    # -----------------------------------------------------------------------
    #  CHECK 3 — every bare placeholder is guarded by its own validator
    # -----------------------------------------------------------------------
    api_guarded = guarded_variables(API_VALIDATOR)
    worker_guarded = guarded_variables(WORKER_VALIDATOR)

    if api_guarded is None:
        problems.append(
            ("THE API'S STARTUP VALIDATOR IS MISSING", [API_VALIDATOR],
             "The prod profile's bare placeholders are unguarded without it."))
    else:
        unguarded = [name for name in api_all
                     if name not in api_guarded and name not in credential_optional]
        if unguarded:
            problems.append(
                ("THE API'S PLACEHOLDERS THAT ITS VALIDATOR DOES NOT GUARD",
                 unguarded,
                 "The API will boot with these unset, report itself healthy, and "
                 "fail later inside the client that wanted them."))

    if worker_guarded is None:
        problems.append(
            ("THE WORKER'S STARTUP VALIDATOR IS MISSING", [WORKER_VALIDATOR],
             "The worker's prod profile has no validator at all, which is how it "
             "booted with an unset truststore and failed at connect time."))
    else:
        unguarded = [name for name in worker_all
                     if name not in worker_guarded and name not in credential_optional]
        if unguarded:
            problems.append(
                ("THE WORKER'S PLACEHOLDERS THAT ITS VALIDATOR DOES NOT GUARD",
                 unguarded,
                 "The worker will boot with these unset, report itself healthy, and "
                 "fail later inside the client that wanted them."))

    # -----------------------------------------------------------------------
    #  THE REPORT
    # -----------------------------------------------------------------------
    print("The production environment contract, checked across all three repositories.")
    print("")
    print("  API prod bare placeholders:        %d" % len(api_bare))
    print("  Worker prod bare placeholders:     %d" % len(worker_bare))
    print("  Inherited from the base profiles:  %d" % len(all_bare))
    print("  Distinct across both applications: %d" % len(all_bare))
    print("  Declared in .env.example:          %d" % len(declared))
    print("  Required by docker-compose.prod:    %d" % len(compose_required))
    print("  Guarded by the API's validator:     %d" % (len(api_guarded or ())))
    print("  Guarded by the worker's validator:  %d" % (len(worker_guarded or ())))

    if problems:
        for heading, names, explanation in problems:
            print("")
            print("%s:" % heading)
            for name in names:
                print("  " + name)
            print("")
            print(explanation)
            print("")
        return 1

    print("")
    print("Every production variable is declared, passed and guarded. (%d checked)"
          % len(all_bare))
    return 0


if __name__ == "__main__":
    sys.exit(main())
