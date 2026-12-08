#!/usr/bin/env python3
"""
Cross-check the Prometheus recording rules against the metrics the platform
actually publishes.

WHY THIS SCRIPT EXISTS

A recording rule is a PromQL expression against a metric name. If nothing
publishes that name, the rule evaluates to an empty vector, and every dashboard
panel built on that rule shows "No data" -- forever, and silently.

That failure mode is invisible in a way that other failures are not. A panel
with a typo in its query and a panel whose metric does not exist look IDENTICAL
to whoever is on call. There is no error, no log line, no failed scrape. The
panel is simply, permanently empty.

The two repositories make this worse. The rules live in ekyc-platform-infra;
the code that publishes the metrics lives in ekyc-api and ekyc-worker. A rename
in the API compiles, passes every test in the API repository, and then silently
empties a panel in the infra repository. Neither CI pipeline sees the other.

So this script is the cross-repository contract check. It reads:

  * the metric names the recording rules read, from prometheus/rules/platform.yml
  * the metric names the two deployables publish, from the Micrometer meter
    names in the source, plus the JMX exporter's rules

and reports any metric a rule reads that nobody publishes.

IT IS DELIBERATELY A SEPARATE SCRIPT, NOT A TEST IN EITHER REPOSITORY

Because it has to see all three at once. A test in ekyc-api could assert the
API's own names, but it cannot see the infra repo's rules; a test in the infra
repo could assert the rules, but it cannot see the Java. Only something that
reads all three can catch the divergence.

HOW IT WORKS

The Micrometer meter name is dotted -- "ekyc.outbox.unpublished.rows" -- and the
Prometheus name is underscored -- "ekyc_outbox_unpublished_rows". Counters get
an additional "_total" suffix in Prometheus that the meter name does not have.
This script applies that transformation, because the rules are written against
the Prometheus form.

WHAT IT DELIBERATELY DOES NOT CHECK

It does not check that the LABEL names in a rule's "sum by (...)" match the
labels the meter carries. That is a real class of bug -- the rules file had
exactly one, grouping by a label the meter never sets -- but it is checked by
the recording rules' own contract tests in the two Java repositories, and
checking it here would need the full scrape output rather than the source.

Usage:
    python3 scripts/check-rule-metrics.py
    python3 scripts/check-rule-metrics.py --verbose

Exit code 0 if every metric a rule reads is published; 1 otherwise.
"""

import argparse
import pathlib
import re
import sys

# WHERE THIS REPOSITORY IS, AND WHERE ITS SIBLINGS ARE.
#
# This script has to see three repositories at once: the rules live here, and
# the code that publishes the metrics lives in ekyc-api and ekyc-worker.
#
# The three repositories are laid out differently in the two places this
# script runs, and that difference is what broke this pipeline for its entire
# life.
#
#   Locally:  <workspace>/ekyc-platform-infra/   <- this repo
#             <workspace>/ekyc-api/
#             <workspace>/ekyc-worker/
#
#   In CI:     <workspace>/                      <- this repo, at the ROOT
#             <workspace>/ekyc-api/
#             <workspace>/ekyc-worker/
#
# The old code assumed the local layout only. It took the workspace root to be
# three levels up from the script -- scripts/ -> ekyc-platform-infra/ ->
# workspace -- and then looked for THIS repo's files at
# <workspace>/ekyc-platform-infra/prometheus/rules/platform.yml.
#
# In CI that path does not exist. The script raised FileNotFoundError on the
# very first file it read and the job died in about thirteen seconds, before
# it had checked a single metric. The pipeline had never once actually run
# this check.
#
# The rule is now: THIS repo's root comes from this script's own location,
# which is the same in both layouts. The SIBLINGS are found by looking beside
# it and above it, because CI nests them one level deeper than a local clone
# does.
#
# A pipeline that fails before it checks anything is worse than no pipeline,
# because it looks like it is guarding something.

_HERE = pathlib.Path(__file__).resolve().parent.parent


def _find_sibling(name):
    """Find a sibling repository by name.

    Looks in the directory this repo is in, and then in its parent -- which
    covers the CI layout, where this repo sits at the workspace root and its
    siblings sit beneath it, and the local layout, where all three sit side
    by side.
    """
    for base in (_HERE, _HERE.parent):
        candidate = base / name
        if candidate.is_dir():
            return candidate
    return None


INFRA = _HERE

RULES = INFRA / "prometheus" / "rules" / "platform.yml"

_api = _find_sibling("ekyc-api")
_worker = _find_sibling("ekyc-worker")

if _api is None or _worker is None:
    print("could not find the sibling repositories", file=sys.stderr)
    print("expected ekyc-api and ekyc-worker beside", _HERE, file=sys.stderr)
    sys.exit(2)

API_METRICS = _api / "src" / "main" / "java" / "com" / "ekyc" / "api" / "observability" / "ApiMetrics.java"
WORKER_METRICS = _worker / "src" / "main" / "java" / "com" / "ekyc" / "worker" / "observability" / "WorkerMetrics.java"
JMX_EXPORTER = _worker / "observability" / "jmx-exporter.yml"

# Metrics that Prometheus and Micrometer publish themselves. The rules read
# these and no code in this repository declares them -- they come from Spring
# Boot's own instrumentation.
#
# They are listed here so their absence from the sources is not reported as a
# gap.
#
# 🔴 WHY THE LIST IS SPLIT, AND WHY THAT MATTERS.
#
# This list used to contain "http_server_requests_seconds_bucket", with the
# comment "Spring Boot publishes all of them, and they have been present in
# every Spring Boot version this platform targets". THAT WAS FALSE, AND IT WAS
# NEVER MEASURED.
#
# Spring Boot's HTTP server timer publishes a SUMMARY by default: a _count, a
# _sum and a _max. It publishes a _bucket series ONLY when a histogram is
# configured -- through management.metrics.distribution.percentiles-histogram,
# or through explicit buckets. The API configured neither, so the bucket series
# did not exist.
#
# The consequence was invisible and total: the recording rule
# ekyc:http_latency_p95:rate5m is
#     histogram_quantile(0.95, sum by (uri, le) (rate(http_server_requests_seconds_bucket{...}[5m])))
# and with no buckets, histogram_quantile has nothing to work with and returns
# an empty vector. The API's p95-latency alert could never fire. And this
# checker -- which runs in CI, on every push -- reported "Every metric the
# recording rules read is published", because the assumption was hardcoded
# HERE rather than checked.
#
# A checker that asserts a fact it has never verified is worse than no
# checker, because it is trusted (D176). So the assumption is now gone:
#
#   * The metrics that Spring Boot ALWAYS publishes are listed below, and
#     their presence is not in question.
#   * The metrics that Spring Boot publishes ONLY UNDER A CONFIGURATION are
#     NOT listed. They are checked against the live scrape output instead
#     (see scrape_output_metrics), and when there is no live output to check
#     against, they are reported as UNVERIFIABLE rather than as published.
#
# The honest state of the platform today: the API publishes no buckets, so
# the latency alert is dead. Fixing it is finding F-7 in 10.9-hardening/.
BUILT_IN_METRICS = {
    # Spring Boot's HTTP server instrumentation. A SUMMARY, always present.
    # _bucket is deliberately NOT here -- see the note above.
    "http_server_requests_seconds_count",
    "http_server_requests_seconds_sum",
    "http_server_requests_seconds_max",
    # Micrometer's JVM instrumentation.
    "jvm_memory_used_bytes",
    "jvm_memory_max_bytes",
    # HikariCP's connection pool instrumentation.
    "hikaricp_connections_pending",
    "hikaricp_connections_active",
    "hikaricp_connections_max",
    # Prometheus's own scrape metadata, which every target exposes.
    "up",
    "scrape_samples_scraped",
}

# Metrics that a rule may read, but whose publication depends on a runtime
# configuration rather than on code. These are only believed if the LIVE
# scrape output shows them, OR if the deployable's own configuration says it
# publishes them.
#
# http_server_requests_seconds_bucket is here because it is the one the API's
# p95-latency rule reads, and it is the one that turned out not to be there.
CONFIGURATION_DEPENDENT_METRICS = {
    "http_server_requests_seconds_bucket": {
        # The API's own configuration must enable the histogram, or the bucket
        # series is never published.
        #
        # The head is the YAML nesting and the leaf is the whole dotted key,
        # because "http.server.requests" is ONE key -- splitting the property
        # path on "." would leave "requests" as the leaf and miss a correctly
        # configured platform.
        "config_head": ["management", "metrics", "distribution", "percentiles-histogram"],
        "config_leaf": "http.server.requests",
        # Which of the API's yml files to read.
        "config_file": "src/main/resources/application.yml",
        # Which repository holds it.
        "repo": "api",
    },
}

# The API's yml files, and which one carries the management configuration.
#
# The API has three: application.yml, application-sandbox.yml and
# application-prod.yml. The management block lives in application.yml, and the
# other two are profile overlays that do not remove it.
API_YML = _api / "src" / "main" / "resources" / "application.yml"


def config_publishes(metric_name):
    """Whether the deployable's own configuration says it publishes this metric.

    Returns True, False, or None when it cannot be determined.

    WHY THIS EXISTS ALONGSIDE THE LIVE CHECK.

    The live scrape output is the authority, and it is checked first. But CI
    does not run the API -- it needs Postgres, Kafka and a migration set up --
    so in CI the only thing available is the API's own configuration. That is
    still real evidence: the histogram is a configuration switch, and the
    switch is in a file the checker can read.

    It is not as strong as the live check. A configuration that says
    "percentiles-histogram: true" and a running platform that publishes
    buckets are different claims. So the live check is preferred, and this
    is the fallback -- never the other way round.
    """
    spec = CONFIGURATION_DEPENDENT_METRICS.get(metric_name)
    if spec is None:
        return None
    if not API_YML.exists():
        return None
    try:
        text = API_YML.read_text(encoding="utf-8")
    except OSError:
        return None

    # The Spring Boot property path, as it appears in YAML.
    #
    # management.metrics.distribution.percentiles-histogram.http.server.requests
    # becomes
    #   management:
    #     metrics:
    #       distribution:
    #         percentiles-histogram:
    #           http.server.requests: true
    #
    # The leaf key CONTAINS A DOT -- "http.server.requests" is one key, not
    # three. So the path cannot be split on "." naively: doing that would
    # leave "requests" as the leaf and miss a correctly configured platform.
    #
    # The path is therefore given as an explicit HEAD and LEAF rather than
    # derived by splitting. The head is the nesting, the leaf is the whole
    # dotted key.
    head = spec["config_head"]
    tail = spec["config_leaf"]

    import yaml

    try:
        document = yaml.safe_load(text) or {}
    except Exception:
        return None

    node = document
    for part in head:
        if not isinstance(node, dict):
            return None
        node = node.get(part)
        if node is None:
            return None
    if not isinstance(node, dict):
        return None

    value = node.get(tail)
    if value is None:
        return False

    if isinstance(value, bool):
        return value
    if isinstance(value, str):
        return value.strip().lower() == "true"
    return bool(value)

# Where the live scrape output can be read from, if it is running.
#
# The API serves its own metrics on this port, and it is the API's metrics
# that carry the buckets. The worker serves the JMX exporter's port, but the
# worker publishes nothing that a rule reads conditionally.
LIVE_METRICS_URLS = (
    "http://localhost:8080/actuator/prometheus",
    "http://localhost:9090/api/v1/label/__name__/values",
)


def scrape_output_metrics():
    """The metric names the RUNNING platform actually publishes, if it is running.

    Returns a set of names, or None if no live output could be read.

    WHY THIS EXISTS.

    The hardcoded assumption this replaces was wrong, and it hid a dead alert
    for the life of the platform. The only way to know whether a metric is
    really published is to look at what is really being published -- and the
    platform publishes its own metrics on an HTTP endpoint, which costs
    nothing to read.

    Two sources are tried, in order:

      1. The API's own /actuator/prometheus -- the authoritative answer for
         what the API publishes, and the one that carries http_server_requests.
      2. Prometheus's own label API -- the authoritative answer for what has
         been scraped, which includes the worker and the JMX exporter.

    If neither can be reached, None is returned, and the caller reports the
    configuration-dependent metrics as UNVERIFIABLE rather than assuming them
    to be published. "I could not check" and "it is fine" are different
    answers, and only one of them is honest.
    """
    import json
    import urllib.error
    import urllib.request

    names = set()

    # 1. The API's own metrics endpoint.
    try:
        with urllib.request.urlopen(LIVE_METRICS_URLS[0], timeout=5) as response:
            body = response.read().decode("utf-8", "replace")
        for line in body.splitlines():
            if not line or line.startswith("#"):
                continue
            head = line.split("{", 1)[0].split(" ", 1)[0]
            if head:
                names.add(head)
    except Exception:
        pass
    else:
        # The API answered. That is enough for the API's own metrics.
        return names

    # 2. Prometheus's own view of what it has scraped.
    try:
        with urllib.request.urlopen(LIVE_METRICS_URLS[1], timeout=5) as response:
            payload = json.loads(response.read().decode("utf-8", "replace"))
        for name in payload.get("data", []):
            names.add(name)
    except Exception:
        return None if not names else names

    return names or None

# PromQL's aggregation operators. These are FUNCTIONS, not metrics: "sum by
# (uri) (...)" aggregates a vector, and the word "sum" is never a metric name.
#
# They have to be excluded because they appear immediately before a label
# selector in the most common query shape there is:
#
#   sum by (uri) (rate(http_server_requests_seconds_count{job="ekyc-api"}[5m]))
#
# Here "http_server_requests_seconds_count" is the metric and "sum" is the
# operator -- but a naive "the identifier before the {" rule cannot tell them
# apart, because it sees "sum" and "http_server_requests_seconds_count" in the
# same expression.
AGGREGATION_KEYWORDS = {
    "sum",
    "min",
    "max",
    "avg",
    "group",
    "stddev",
    "stdvar",
    "topk",
    "bottomk",
    "count",
    "quantile",
}


def micrometer_names(text):
    """The meter names the source registers, dotted as Micrometer has them.

    Returns a set of (name, kind) pairs, where kind is "counter", "gauge" or
    "timer" -- because the Prometheus name depends on the KIND, not just the
    meter name. A counter is published as "name_total"; a timer is published as
    "name_seconds" with "_count", "_sum" and "_bucket" series underneath; a
    gauge is published as "name" and nothing else.

    Guessing the kind wrong here would make the check meaningless in BOTH
    directions: too permissive and it passes a rule that reads a series nobody
    publishes, too strict and it reports a gap that is not one.
    """
    kinds = {
        "Counter": "counter",
        "Gauge": "gauge",
        "Timer": "timer",
        "LongTaskTimer": "timer",
        "DistributionSummary": "summary",
    }
    found = set()
    for cls, kind in kinds.items():
        for m in re.finditer(
            r"\b" + cls + r"\s*\.\s*builder\s*\(\s*\"([^\"]+)\"", text
        ):
            found.add((m.group(1), kind))
    # registry.counter("x"), registry.gauge("x"), registry.summary("x")
    for m in re.finditer(
        r"\bregistry\s*\.\s*(counter|gauge|summary|timer)\s*\(\s*\"([^\"]+)\"", text
    ):
        kind = {"counter": "counter", "gauge": "gauge", "summary": "summary", "timer": "timer"}[m.group(1)]
        found.add((m.group(2), kind))
    return found


def prometheus_forms(meters):
    """The Prometheus names those meters appear under.

    A counter -> "name_total" (and the family name itself, which is what a
    recording rule that only wants the family sees).
    A gauge   -> "name".
    A timer   -> "name_seconds", plus the "_count", "_sum", "_max" and
                 "_bucket" series underneath it.
    A summary -> "name", plus "_count", "_sum", "_max" and "_bucket" -- but
                 NOT "_seconds", because a summary records a bare double and
                 has no unit to convert.
    """
    forms = set()
    for name, kind in meters:
        underscored = name.replace(".", "_")
        if kind == "counter":
            forms.add(underscored)
            forms.add(underscored + "_total")
        elif kind == "gauge":
            forms.add(underscored)
        elif kind == "timer":
            forms.add(underscored + "_seconds")
            forms.add(underscored + "_seconds_count")
            forms.add(underscored + "_seconds_sum")
            forms.add(underscored + "_seconds_max")
            forms.add(underscored + "_seconds_bucket")
        else:  # summary
            forms.add(underscored)
            forms.add(underscored + "_count")
            forms.add(underscored + "_sum")
            forms.add(underscored + "_max")
            forms.add(underscored + "_bucket")
    return forms



def jmx_names(text):
    """The metric names the JMX exporter's rules publish."""
    names = set()
    for m in re.finditer(r'^\s*name:\s*"?([A-Za-z_:][A-Za-z0-9_:]*)"?\s*$', text, re.MULTILINE):
        names.add(m.group(1))
    return names


def strip_yaml_comments(text):
    """The YAML with its comments removed.

    Kept for the JMX exporter file, which is NOT parsed as YAML rules but
    scanned for "name:" entries -- and whose comments are full of prose that
    looks like a metric name.

    A '#' inside a quoted string is not a comment, so the stripper tracks
    quotes rather than splitting on the first '#'.
    """
    out = []
    for line in text.splitlines():
        result = []
        quote = None
        for ch in line:
            if quote:
                result.append(ch)
                if ch == quote:
                    quote = None
                continue
            if ch in "\"'":
                quote = ch
                result.append(ch)
                continue
            if ch == "#":
                break
            result.append(ch)
        out.append("".join(result))
    return "\n".join(out)


def rule_expressions(text):
    """The "expr:" of every rule in the file, and the recorded series names.

    WHY THIS PARSES THE YAML RATHER THAN MATCHING IT WITH A REGEX.

    The rules file is heavily commented, and its comments and annotations
    contain prose that looks exactly like PromQL to a regex: "sum by (tenant)"
    is a function call, "{{ $labels.topic }}" is a label selector, and
    "Kafka consumer lag is high on {{ $labels.topic }}" is a sentence. An
    earlier version of this script read the file line by line and reported the
    English words "by", "for", "is", "on", "sum", "the" and "to" as metrics
    that nothing publishes -- which is what happens when a checker mistakes a
    sentence for an expression.

    Parsing the YAML fixes it at the root: the "expr" key is the expression
    and nothing else is. The comments are stripped by the parser itself, and
    the annotations are a different key.

    The one thing that still has to be filtered is Grafana's template syntax,
    which appears inside expressions as "$labels" -- not as a metric name, and
    the regexes below would otherwise pick up "labels" and "value".
    """
    import yaml

    document = yaml.safe_load(text)
    recorded = set()
    expressions = []

    for group in document.get("groups", []):
        for rule in group.get("rules", []):
            if "record" in rule:
                recorded.add(rule["record"])
                if "expr" in rule:
                    expressions.append(rule["expr"])
            elif "alert" in rule and "expr" in rule:
                expressions.append(rule["expr"])

    return recorded, expressions


def metrics_read_by_rules(text):
    """The raw metric names the rules read, excluding their own recorded series.

    The recorded series are stripped first, because a rule that reads another
    rule's output is reading a series this file defines -- not a metric that
    some code must publish.
    """
    recorded, expressions = rule_expressions(text)
    expression_text = "\n".join(e for e in expressions if e)

    read = set()
    # Metric names with a label selector: `ekyc_requests_total{tenant="x"}`
    #
    # The negative lookahead matters here. "sum by (uri) (...)" contains no
    # label selector, but "sum(rate(x{...}[5m]))" does -- and the thing before
    # the "{" there is a real metric. The lookahead drops the operator names
    # that only ever appear as "sum(", "max(" or "min(" with a selector
    # immediately after, which is an aggregation rather than a metric read.
    for m in re.finditer(r"([A-Za-z_:][A-Za-z0-9_:]*)\s*\{", expression_text):
        name = m.group(1)
        if name in AGGREGATION_KEYWORDS:
            continue
        read.add(name)

    # Bare metric names inside a function call: `max(ekyc_kyc_sessions_active)`
    #
    # The word after "by" or "without" is a LABEL name, not a metric:
    # "sum by (uri, status) (...)" aggregates, it does not read a metric called
    # "by".
    for m in re.finditer(
        r"\b(?:max|min|sum|rate|increase|delta|absent|histogram_quantile|clamp_min|clamp_max|avg|topk|bottomk)"
        r"\s*\(\s*(?!by\b|without\b)([A-Za-z_:][A-Za-z0-9_:]*)",
        expression_text,
    ):
        name = m.group(1)
        # The argument can itself be an aggregation: "clamp_min(sum by (uri)
        # (...), 0.001)" -- the "sum" there is the operator, not a metric.
        if name in AGGREGATION_KEYWORDS:
            continue
        read.add(name)

    # Grafana's template syntax is not PromQL. "$labels" and "$value" appear
    # inside expressions as "$labels.uri", and the bare-identifier regex would
    # otherwise read "labels" and "value" as metric names.
    read = {name for name in read if not name.startswith("$")}
    read.discard("labels")
    read.discard("value")

    return read - recorded



def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--verbose", action="store_true", help="print every metric and where it comes from")
    parser.add_argument(
        "--no-live",
        action="store_true",
        help="skip the live scrape check and trust the source scan only",
    )
    args = parser.parse_args()

    rules_text = RULES.read_text()
    api_text = API_METRICS.read_text()
    worker_text = WORKER_METRICS.read_text()
    jmx_text = JMX_EXPORTER.read_text()

    published = set()
    published |= prometheus_forms(micrometer_names(api_text))
    published |= prometheus_forms(micrometer_names(worker_text))
    published |= jmx_names(strip_yaml_comments(jmx_text))
    published |= BUILT_IN_METRICS

    read = metrics_read_by_rules(rules_text)

    # The metrics whose publication depends on a runtime configuration.
    #
    # These are BELIEVED ONLY IF THE LIVE SCRAPE OUTPUT SHOWS THEM. If the
    # platform is not running, they are reported as unverifiable rather than
    # assumed -- because assuming them is what hid F-7.
    conditional = sorted(read & set(CONFIGURATION_DEPENDENT_METRICS))
    live = None if args.no_live else scrape_output_metrics()

    unverified = []
    if live is not None:
        published |= live
        # A metric the live output shows IS published, whatever the source scan
        # thought. The live platform is the authority.
    else:
        # No live platform. Fall back to the deployable's own configuration,
        # which is real evidence even though it is not the live thing.
        for name in conditional:
            configured = config_publishes(name)
            if configured is True:
                published.add(name)
            elif configured is None:
                unverified.append(name)

    if args.verbose:
        print("--- published ---")
        for name in sorted(published):
            print("  " + name)
        if live is not None:
            print("--- published by the RUNNING platform (live) ---")
            for name in sorted(live):
                print("  " + name)
        print("--- read by the rules ---")
        for name in sorted(read):
            print("  " + name)

    missing = sorted(read - published)
    if missing:
        print("METRICS THE RULES READ THAT NOTHING PUBLISHES:\n")
        for name in missing:
            print("  " + name)
        print(
            "\nEach of these makes a dashboard panel permanently empty. Either publish\n"
            "the metric, or fix the rule to read the name that IS published."
        )
        return 1

    if unverified:
        print("METRICS THAT DEPEND ON A RUNTIME CONFIGURATION, WHICH COULD NOT BE CHECKED:\n")
        for name in unverified:
            print("  " + name)
        print(
            "\nThese are only published when the platform is configured to publish them,\n"
            "and the platform was not reachable, so this check cannot tell. Start the\n"
            "stack and re-run, or configure the platform to publish them.\n"
            "\nThe one that bit us: http_server_requests_seconds_bucket exists only when\n"
            "the API's HTTP timer is configured as a HISTOGRAM. Without it the API's\n"
            "p95-latency alert can never fire, and this script used to assume it was\n"
            "there and pass."
        )
        return 1

    print("Every metric the recording rules read is published. (%d checked)" % len(read))
    return 0


if __name__ == "__main__":
    sys.exit(main())
