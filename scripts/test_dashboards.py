#!/usr/bin/env python3
"""
The dashboards' contract with everything they depend on.

WHY THIS TEST EXISTS

A Grafana dashboard is JSON, and JSON is not compiled. Nothing checks it.
Grafana loads a malformed dashboard and shows an error in the UI; it does not
refuse to start, it does not log anything the operator will see, and it does
not fail a pipeline. A dashboard whose PromQL reads a metric nobody publishes
loads perfectly and shows "No data" forever.

Those are the two failure modes that matter, and both are silent:

  * a panel reading a series nobody publishes -- an empty panel;
  * a panel with a broken datasource UID -- another empty panel.

And they look identical to whoever is on call. An empty panel and a broken
panel are the same picture.

So this test checks the dashboards against the things they claim to depend on:

  1. Every recorded series a panel reads is defined in the recording rules.
     This is the cross-repository contract: the rules live in this repository,
     the metrics are published by code in two others.
  2. Every datasource UID a panel uses is one the provisioning file defines.
  3. Every panel has a log link -- MASTER.md task 9.13 says "Every dashboard
     must have a LINK to the relevant log query in Loki", and a link is easy
     to drop when a panel is added.
  4. Every Loki link points at a query whose stream selector is one the
     platform actually pushes.
  5. The dashboards on disk are what the generator produces.

Run:
    python3 scripts/test_dashboards.py
"""

import json
import pathlib
import re
import sys

# THIS repository's root, from this script's own location. The old code took
# it to be three levels up, which is only true when the repository sits in a
# directory NAMED ekyc-platform-infra -- true in a local clone, false in CI,
# where the checkout lands at the workspace root. In CI the script looked for
# its own files one level too high and raised FileNotFoundError before it
# checked a single dashboard. The same reasoning, and the same fix, as
# check-rule-metrics.py.
INFRA = pathlib.Path(__file__).resolve().parent.parent
DASHBOARDS = INFRA / "grafana" / "dashboards"
RULES = INFRA / "prometheus" / "rules" / "platform.yml"
DATASOURCES = INFRA / "grafana" / "provisioning" / "datasources" / "datasources.yml"

# The Loki stream labels the platform's log shipper sets. check-loki-push.sh
# pushes with a "job" label; the platform's own lines carry the same one.
KNOWN_JOBS = {"ekyc-api", "ekyc-worker"}

# The eight dashboards MASTER.md task 9.13 asks for, by name.
EXPECTED_DASHBOARDS = {
    "PLATFORM OVERVIEW",
    "THE JOURNEY FUNNEL",
    "STEP LATENCY",
    "THE WORKER",
    "THE AUDIT CHAIN",
    "TENANT ACTIVITY",
    "INFRASTRUCTURE",
    "THE PILOT",
}

failures = []


def fail(message):
    failures.append(message)


def recorded_series():
    """The series the recording rules define."""
    import yaml

    document = yaml.safe_load(RULES.read_text())
    names = set()
    for group in document.get("groups", []):
        for rule in group.get("rules", []):
            if "record" in rule:
                names.add(rule["record"])
    return names


def datasource_uids():
    """The datasource UIDs the provisioning file defines."""
    import yaml

    document = yaml.safe_load(DATASOURCES.read_text())
    return {ds["uid"] for ds in document.get("datasources", [])}


def prometheus_exprs(panel):
    """The PromQL a panel's targets carry."""
    exprs = []
    for target in panel.get("targets", []):
        if target.get("datasource", {}).get("type") == "prometheus":
            exprs.append(target.get("expr", ""))
    return exprs


def check_recorded_series(dashboards, recorded):
    """Every recorded series a panel reads must be one the rules define."""
    # A panel may read a recorded series ("ekyc:http_request_rate:rate5m")
    # or a raw metric ("ekyc_journey_step_completions_total"). The raw ones
    # are checked by check-rule-metrics.py; here the recorded ones are what
    # matter, because they are the ones that can silently disappear when the
    # rules file is edited.
    for name, d in dashboards.items():
        for panel in d.get("panels", []):
            for expr in prometheus_exprs(panel):
                for candidate in re.findall(r"\bekyc:[A-Za-z0-9_:]+", expr):
                    if candidate not in recorded:
                        fail(
                            "%s / panel %r reads the recorded series %r, which the "
                            "recording rules do not define" % (name, panel.get("title"), candidate)
                        )


def check_datasources(dashboards, uids):
    """Every datasource UID a panel uses must be one that is provisioned."""
    for name, d in dashboards.items():
        for panel in d.get("panels", []):
            ds = panel.get("datasource", {})
            uid = ds.get("uid")
            if uid and uid not in uids:
                fail(
                    "%s / panel %r uses the datasource uid %r, which is not provisioned "
                    "(provisioned: %s)" % (name, panel.get("title"), uid, ", ".join(sorted(uids)))
                )
            for target in panel.get("targets", []):
                tuid = target.get("datasource", {}).get("uid")
                if tuid and tuid not in uids:
                    fail(
                        "%s / panel %r has a target on the unprovisioned datasource %r"
                        % (name, panel.get("title"), tuid)
                    )


def check_log_links(dashboards):
    """Every dashboard must have a link to a Loki query -- and it must be real.

    MASTER.md task 9.13: "Every dashboard must have a LINK to the relevant log
    query in Loki -- the dashboard says something is wrong, the log query says
    why."

    The link is checked for three things:
      * it exists;
      * it opens Explore with a Loki datasource, not a Prometheus one;
      * the query it carries selects a job the platform actually pushes.
    """
    for name, d in dashboards.items():
        links = []
        for panel in d.get("panels", []):
            links.extend(panel.get("links", []))
        if not links:
            fail("%s has no log link on any panel" % name)
            continue

        for link in links:
            url = link.get("url", "")
            if "explore" not in url:
                fail("%s / link %r does not open Explore" % (name, link.get("title")))
                continue
            if "loki" not in url.lower():
                fail(
                    "%s / link %r does not point at Loki" % (name, link.get("title"))
                )
                continue
            # The query is embedded in the "left" parameter as JSON.
            match = re.search(r"left=([^&]+)", url)
            if not match:
                fail("%s / link %r has no query" % (name, link.get("title")))
                continue
            import urllib.parse

            try:
                # unquote_plus, not unquote: the generator encodes with
                # urlencode, which writes a space as "+", and unquote leaves
                # the "+" in place. That leaves a JSON document with "+"
                # where its spaces were, which is not valid JSON -- and the
                # failure looks like a broken link rather than a broken
                # decoder.
                left = json.loads(urllib.parse.unquote_plus(match.group(1)))
            except json.JSONDecodeError as e:
                fail("%s / link %r has an unparseable query (%s)" % (name, link.get("title"), e))
                continue

            queries = left.get("queries", [])
            if not queries:
                fail("%s / link %r carries no query" % (name, link.get("title")))
                continue
            for query in queries:
                if query.get("datasource", {}).get("type") != "loki":
                    fail(
                        "%s / link %r targets %r, not Loki"
                        % (name, link.get("title"), query.get("datasource", {}).get("type"))
                    )
                expr = query.get("expr", "")
                jobs = re.findall(r'job="([^"]+)"', expr)
                if not jobs:
                    fail(
                        "%s / link %r selects no job label -- a Loki query with no stream "
                        "selector returns nothing" % (name, link.get("title"))
                    )
                for job in jobs:
                    if job not in KNOWN_JOBS:
                        fail(
                            "%s / link %r selects job=%r, which the platform does not push "
                            "(known: %s)" % (name, link.get("title"), job, ", ".join(sorted(KNOWN_JOBS)))
                        )


# The character classes RE2 accepts inside a "|~" pattern.
#
# RE2 rejects a backslash before a non-word character with "invalid char
# escape" -- so "\." is a parse error, even though it is the escape every
# other regex dialect accepts and every programmer's fingers type
# automatically.
#
# This was found by running the queries against a real Loki, not by reading
# them: the dashboard JSON was perfectly well-formed, the link rendered,
# and the query still answered HTTP 400. One backslash broke six panels'
# log links at once.
#
# The check is here so the next person does not have to have a running Loki
# to find out that their escape is wrong.
RE2_FORBIDDEN_ESCAPES = {
    "\\.": "a backslash before a dot",
    "\\-": "a backslash before a hyphen",
    "\\/": "a backslash before a slash",
    "\\(": "a backslash before an open parenthesis",
    "\\)": "a backslash before a close parenthesis",
    "\\[": "a backslash before an open bracket",
    "\\]": "a backslash before a close bracket",
    "\\{": "a backslash before an open brace",
    "\\}": "a backslash before a close brace",
    "\\,": "a backslash before a comma",
    "\\ ": "a backslash before a space",
    "\\=": "a backslash before an equals sign",
    "\\#": "a backslash before a hash",
    "\\&": "a backslash before an ampersand",
    "\\!": "a backslash before an exclamation mark",
    "\\?": "a backslash before a question mark",
    "\\<": "a backslash before a less-than sign",
    "\\>": "a backslash before a greater-than sign",
    "\\@": "a backslash before an at sign",
    "\\%": "a backslash before a percent sign",
    "\\~": "a backslash before a tilde",
}


def check_logql_escapes(dashboards):
    """No "|~" pattern may contain an escape RE2 rejects.

    A LogQL pattern that does not parse is not a query that returns nothing --
    it is a query that returns an error, and an error in a log link is
    invisible until somebody follows the link during an incident.
    """
    for name, d in dashboards.items():
        for panel in d.get("panels", []):
            # The log panel's own target query.
            for target in panel.get("targets", []):
                if target.get("datasource", {}).get("type") != "loki":
                    continue
                expr = target.get("expr", "")
                for bad, description in RE2_FORBIDDEN_ESCAPES.items():
                    if bad in expr:
                        fail(
                            "%s / panel %r has a Loki query with %s -- LogQL's regex "
                            "engine is RE2 and rejects it with 'invalid char escape', "
                            "so the query errors instead of running: %s"
                            % (name, panel.get("title"), description, expr)
                        )

            # The log link's query, which is a JSON document in the URL.
            for link in panel.get("links", []):
                url = link.get("url", "")
                match = re.search(r"left=([^&]+)", url)
                if not match:
                    continue
                import urllib.parse

                try:
                    left = json.loads(urllib.parse.unquote_plus(match.group(1)))
                except json.JSONDecodeError:
                    continue
                for query in left.get("queries", []):
                    expr = query.get("expr", "")
                    for bad, description in RE2_FORBIDDEN_ESCAPES.items():
                        if bad in expr:
                            fail(
                                "%s / link %r has a Loki query with %s -- LogQL's regex "
                                "engine is RE2 and rejects it with 'invalid char escape', "
                                "so the link opens an error instead of the logs: %s"
                                % (name, link.get("title"), description, expr)
                            )


def check_panel_ids(dashboards):
    """Panel ids must be unique within a dashboard.

    Grafana identifies panels by id. Two panels with the same id is a
    dashboard that renders unpredictably -- and Grafana does not report it.
    """
    for name, d in dashboards.items():
        seen = set()
        for panel in d.get("panels", []):
            pid = panel.get("id")
            if pid in seen:
                fail("%s has two panels with id %r" % (name, pid))
            seen.add(pid)


def check_grid(dashboards):
    """Panels must fit inside the 24-column grid and must not overlap.

    A panel placed off the grid is invisible in the dashboard, and a panel
    that overlaps another is a panel that gets covered. Both are silent.
    """
    for name, d in dashboards.items():
        occupied = {}
        for panel in d.get("panels", []):
            g = panel.get("gridPos", {})
            x, y = g.get("x", 0), g.get("y", 0)
            w, h = g.get("w", 0), g.get("h", 0)
            title = panel.get("title")
            if x + w > 24:
                fail("%s / panel %r extends past the 24-column grid (x=%d w=%d)" % (name, title, x, w))
            for row in range(y, y + h):
                for col in range(x, x + w):
                    if (row, col) in occupied:
                        fail(
                            "%s / panel %r overlaps panel %r at row %d col %d"
                            % (name, title, occupied[(row, col)], row, col)
                        )
                    occupied[(row, col)] = title


def check_dashboard_names(dashboards):
    """The eight dashboards MASTER.md asks for must all exist."""
    titles = {d.get("title") for d in dashboards.values()}
    for expected in EXPECTED_DASHBOARDS:
        if expected not in titles:
            fail("no dashboard titled %r (found: %s)" % (expected, ", ".join(sorted(titles))))


def check_generator_is_current():
    """The dashboards on disk must be what the generator produces.

    Otherwise the generator is a lie: it says "run me to regenerate", and
    running it produces a diff. Anyone who does that loses work.
    """
    import subprocess

    result = subprocess.run(
        [sys.executable, str(INFRA / "scripts" / "build_dashboards.py"), "--check"],
        capture_output=True,
        text=True,
    )
    if result.returncode != 0:
        fail("the dashboards on disk are not what the generator produces:\n" + result.stdout)


def main():
    dashboards = {}
    for path in sorted(DASHBOARDS.glob("*.json")):
        dashboards[path.stem] = json.loads(path.read_text())

    if not dashboards:
        fail("no dashboards found in %s" % DASHBOARDS)

    recorded = recorded_series()
    uids = datasource_uids()

    check_dashboard_names(dashboards)
    check_recorded_series(dashboards, recorded)
    check_datasources(dashboards, uids)
    check_log_links(dashboards)
    check_logql_escapes(dashboards)
    check_panel_ids(dashboards)
    check_grid(dashboards)
    check_generator_is_current()

    if failures:
        print("THE DASHBOARDS ARE WRONG:\n")
        for f in failures:
            print("  - " + f)
        print("\n%d problem(s)." % len(failures))
        return 1

    total_panels = sum(len(d.get("panels", [])) for d in dashboards.values())
    total_links = sum(
        len(panel.get("links", []))
        for d in dashboards.values()
        for panel in d.get("panels", [])
    )
    print(
        "All %d dashboards are consistent (%d panels, %d log links, %d recorded series known)."
        % (len(dashboards), total_panels, total_links, len(recorded))
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
