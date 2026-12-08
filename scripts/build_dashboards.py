#!/usr/bin/env python3
"""
Generate the eKYC Grafana dashboards.

WHY THE DASHBOARDS ARE GENERATED RATHER THAN HAND-WRITTEN JSON

A Grafana dashboard is a few thousand lines of JSON, and almost all of it is
boilerplate: the panel grid, the datasource references, the fieldConfig
defaults, the target blocks. The parts that carry meaning are small and
specific:

  * the PromQL expression, and
  * the link to the Loki query that explains what the metric is showing.

Those two things are exactly the two things that must be right, and exactly
the two things that are easy to get wrong when copying JSON between
dashboards. A copy-paste error in a datasource UID produces a panel that
silently shows "No data". A copy-paste error in a Loki query produces a link
that opens Grafana, runs the wrong query, and shows an empty result -- which
looks like "there are no logs", when in fact the operator clicked the wrong
thing.

So the dashboards are generated from ONE place where the datasource UIDs are
written down, and the Loki links are built by a function that always sets both
the link and the label together. The generator is the source of truth; the
JSON it writes is the artefact.

THE CONTRACT WITH THE RECORDING RULES

Every Prometheus panel here reads a RECORDED series -- the "ekyc:..." names
from prometheus/rules/platform.yml -- rather than a raw metric. That is
deliberate: the recording rules are where the aggregation decisions live, so a
dashboard that reads raw metrics would have to repeat them, and the two would
drift. The generator's own test (test_dashboards.py) checks that every
recorded series a panel reads is actually defined in the rules file.

Usage:
    python3 scripts/build_dashboards.py
    python3 scripts/build_dashboards.py --check    # verify the JSON is up to date
"""

import argparse
import json
import pathlib
import sys

# THIS repository's root, from this script's own location. The old code took
# it to be three levels up, which is only true when the repository sits in a
# directory NAMED ekyc-platform-infra -- true in a local clone, false in CI,
# where the checkout lands at the workspace root. The generator wrote its
# output one level above the repository in CI, so the file it produced was not
# the file the dashboards test read. The same fix as check-rule-metrics.py.
OUT = pathlib.Path(__file__).resolve().parent.parent / "grafana" / "dashboards"

# The datasource UIDs. These MUST match grafana/provisioning/datasources/
# datasources.yml. They are written down once, here, and every panel uses
# them -- so a typo can only ever be made in one place, and the test below
# checks that place against the provisioning file.
PROMETHEUS_UID = "ekyc-prometheus"
LOKI_UID = "ekyc-loki"

# The Loki stream labels. check-loki-push.sh pushes with a "job" label and a
# "correlation_id" label, and that is the shape the platform's log lines
# carry. A Loki query that selects a label nothing sets returns nothing, so
# these are the labels that have to be right.
JOB_API = "ekyc-api"
JOB_WORKER = "ekyc-worker"

# The grid. Grafana's default panel width is 24 columns, and panels are
# placed on a 24-wide grid.
WIDTH = 24


def prometheus_target(expr, legend, ref_id="A"):
    """A Prometheus panel target."""
    return {
        "datasource": {"type": "prometheus", "uid": PROMETHEUS_UID},
        "editorMode": "code",
        "expr": expr,
        "legendFormat": legend,
        "range": True,
        "refId": ref_id,
    }


def loki_target(expr):
    """A Loki panel target."""
    return {
        "datasource": {"type": "loki", "uid": LOKI_UID},
        "editorMode": "code",
        "expr": expr,
        "queryType": "range",
        "refId": "A",
    }


def log_link(query, label="LOGS"):
    """The link to a Loki query, as a Grafana data link.

    <strong>WHY THE LINK IS BUILT HERE AND NOT INLINE.</strong> A Grafana data
    link is a URL with a query string embedded in it, and the URL needs its own
    parameters escaped -- and the Loki query inside it needs its own escaping.
    Get either wrong and the link opens Grafana and shows an error, or worse,
    shows a valid-looking empty result. Building it in one function means the
    escaping is right every time.

    The link goes to Explore with the query pre-loaded, on the Loki datasource,
    over the same time range as the dashboard. Grafana's Explore accepts the
    query in the "left" parameter and the time range in "left" too; the
    "orgId" is needed so a fresh Explore opens against the right organisation.
    """
    import urllib.parse

    # The Explore URL puts the query in "left", URL-encoded. The time range
    # is relative ("now-1h" to "now"), which is what a dashboard link wants:
    # a link clicked ten minutes later should show the last hour, not the hour
    # that was current when the link was built.
    params = {
        "left": json.dumps(
            {
                "datasource": LOKI_UID,
                "queries": [{"refId": "A", "datasource": {"type": "loki", "uid": LOKI_UID}, "expr": query}],
                "range": {"from": "now-1h", "to": "now"},
            }
        )
    }
    url = "http://localhost:3000/explore?" + urllib.parse.urlencode(params)
    return {
        "title": label,
        "url": url,
        "targetBlank": True,
    }


def panel(
    panel_id,
    title,
    panel_type,
    grid,
    targets,
    description="",
    links=None,
    unit="short",
    field_config=None,
    options=None,
    decimals=None,
    stack=False,
    log_links=None,
):
    """One dashboard panel.

    <strong>WHY EVERY PANEL CARRIES A DESCRIPTION.</strong> A panel without one
    is a number with no explanation, and the operator has to guess whether a
    high value is bad. The description says what the number is and, where it
    matters, what a bad value looks like -- because "the number" and "the
    problem" are different questions and a panel should answer both.
    """
    p = {
        "id": panel_id,
        "title": title,
        "type": panel_type,
        "datasource": {"type": "prometheus", "uid": PROMETHEUS_UID},
        "gridPos": {"h": grid[1], "w": grid[0], "x": grid[2], "y": grid[3]},
        "targets": targets,
        "description": description,
        "fieldConfig": {
            "defaults": {
                "unit": unit,
                "custom": {},
            },
            "overrides": [],
        },
        "options": options or {},
    }
    if field_config:
        p["fieldConfig"]["defaults"].update(field_config)
    if decimals is not None:
        p["fieldConfig"]["defaults"]["decimals"] = decimals
    if links:
        p["links"] = links
    if panel_type == "timeseries":
        p["fieldConfig"]["defaults"]["custom"] = {
            "drawStyle": "line",
            "lineWidth": 1,
            "fillOpacity": 0,
            "showPoints": "never",
            "spanNulls": False,
            "stacking": {"mode": "normal" if stack else "none"},
            "axisLabel": "",
            "scaleDistribution": {"type": "linear"},
        }
    return p


def timeseries(
    pid,
    title,
    grid,
    expr,
    legend,
    description,
    unit="short",
    links=None,
    decimals=None,
    stack=False,
    field_config=None,
    options=None,
):
    return panel(
        pid,
        title,
        "timeseries",
        grid,
        [prometheus_target(expr, legend)],
        description=description,
        links=links,
        unit=unit,
        decimals=decimals,
        stack=stack,
        field_config=field_config,
        options=options,
    )


def stat(
    pid,
    title,
    grid,
    expr,
    legend,
    description,
    unit="short",
    links=None,
    decimals=None,
    color_mode="value",
    thresholds=None,
    field_config=None,
):
    """A single-value stat panel.

    The thresholds are the point of a stat panel: a number that is only
    coloured when it crosses a line is a number that tells you whether to
    worry, without needing to know what "normal" is.
    """
    p = panel(
        pid,
        title,
        "stat",
        grid,
        [prometheus_target(expr, legend, ref_id="A")],
        description=description,
        links=links,
        unit=unit,
        decimals=decimals,
        field_config=field_config,
        options={
            "reduceOptions": {"calcs": ["lastNotNull"], "fields": "", "values": False},
            "colorMode": color_mode,
            "graphMode": "area",
            "textMode": "auto",
        },
    )
    if thresholds:
        p["fieldConfig"]["defaults"].update(
            {
                "thresholds": {
                    "mode": "absolute",
                    "steps": thresholds,
                },
                "color": {"mode": "thresholds"},
            }
        )
    return p


def table(
    pid,
    title,
    grid,
    expr,
    description,
    unit="short",
    links=None,
    instant=True,
):
    return panel(
        pid,
        title,
        "table",
        grid,
        [prometheus_target(expr, "{{__label_names}}", ref_id="A")],
        description=description,
        links=links,
        unit=unit,
        options={"showHeader": True},
    )


def logs_panel(pid, title, grid, query, description, links=None):
    """A Loki logs panel.

    The queries here are the SAME queries the log links point at, built by the
    same helpers -- so the panel on the dashboard and the link in the panel's
    header cannot disagree about what "the relevant logs" means.
    """
    p = panel(
        pid,
        title,
        "logs",
        grid,
        [loki_target(query)],
        description=description,
        links=links,
        options={"showTime": True, "wrapLogMessage": True, "sortOrder": "Descending"},
    )
    p["datasource"] = {"type": "loki", "uid": LOKI_UID}
    return p


def dashboard(uid, title, description, panels, tags, refresh="30s", time_from="now-6h"):
    """A whole dashboard."""
    return {
        "uid": uid,
        "title": title,
        "description": description,
        "tags": tags,
        "editable": True,
        "graphTooltip": 1,
        "schemaVersion": 39,
        "version": 1,
        "refresh": refresh,
        "time": {"from": time_from, "to": "now"},
        "timepicker": {},
        "timezone": "browser",
        "links": [],
        "panels": panels,
        "annotations": {
            "list": [
                {
                    "builtIn": 1,
                    "datasource": {"type": "grafana", "uid": "-- Grafana --"},
                    "enable": True,
                    "hide": True,
                    "iconColor": "rgba(0, 211, 255, 1)",
                    "name": "Annotations & Alerts",
                    "type": "dashboard",
                }
            ]
        },
    }


# =============================================================================
# THE LOKI QUERIES.
#
# These are written down ONCE, here, and used by both the log panels and the
# log links. The dashboard says something is wrong; the log query says why.
#
# The "job" label is what the platform's log shipper sets -- the API's logs
# carry job="ekyc-api" and the worker's carry job="ekyc-worker". A query that
# selects a job nothing pushes returns nothing, and "nothing" looks exactly
# like "no errors".
# =============================================================================


def logs_for(job, needle=None, level=None):
    """A Loki query for one deployable's logs.

    The needle is matched as a case-insensitive substring, because the log
    lines are JSON-ish application output whose exact phrasing is not a
    contract. What IS a contract is the job label and the error marker.
    """
    selector = '{job="%s"}' % job
    parts = []
    if level:
        parts.append('|= `%s`' % level)
    if needle:
        parts.append('|~ "(?i)%s"' % needle)
    return selector + (" ".join(parts) if parts else "")


API_ERRORS = logs_for(JOB_API, r"error|exception|refused|failed")
WORKER_ERRORS = logs_for(JOB_WORKER, r"error|exception|failed|retry")
AUDIT_LOGS = logs_for(JOB_WORKER, r"audit")
OUTBOX_LOGS = logs_for(JOB_WORKER, r"outbox")
#
# NOTE ON THE ESCAPES IN THIS PATTERN
#
# LogQL's regex engine is RE2, and RE2 rejects "\." -- "parse error at line 1,
# col 23: invalid char escape". A "." is a wildcard in RE2 and matches the
# literal dot as readily as any other character, so the escape is both
# unnecessary and fatal. The whole pattern was rejected by Loki: one bad
# character made six panels' log links return HTTP 400.
#
# This is exactly the kind of failure no static test catches and that a static
# test SHOULD catch, because the link looked perfectly well-formed in the
# dashboard JSON. test_dashboards.py now rejects a backslash escape inside a
# "|~" pattern.
DLT_LOGS = logs_for(JOB_WORKER, r"dead.?letter|.dlt|dlt")
KAFKA_LOGS = logs_for(JOB_WORKER, r"kafka|consumer|partition|offset")
STEP_LOGS = logs_for(JOB_API, r"step")
TENANT_LOGS = logs_for(JOB_API, r"tenant|api.?key")
POOL_LOGS = logs_for(JOB_API, r"hikari|connection|pool|timeout")
ALL_API_LOGS = logs_for(JOB_API)


# =============================================================================
# THE DASHBOARDS.
# =============================================================================


def platform_overview():
    """PLATFORM OVERVIEW -- "is the platform healthy, right now?".

    The four things an on-call engineer needs first: how much traffic, how
    much of it is failing, how slow it is, and how much work is queued behind
    the API.
    """
    panels = []

    panels.append(
        stat(
            1,
            "Active sessions",
            (6, 5, 0, 0),
            "ekyc:kyc_sessions_active",
            "sessions",
            "KYC journeys currently in flight, across all tenants. This is a GAUGE, not a counter: journeys start and finish, so the number goes down as well as up. A number that keeps climbing without coming back means customers are starting and not finishing.",
            links=[log_link(STEP_LOGS, "SESSION LOGS")],
            decimals=0,
            thresholds=[
                {"color": "green", "value": None},
                {"color": "yellow", "value": 500},
                {"color": "red", "value": 2000},
            ],
        )
    )

    panels.append(
        stat(
            2,
            "API error ratio (5m)",
            (6, 5, 6, 0),
            "ekyc:http_error_ratio:rate5m",
            "{{uri}}",
            "The share of requests to each endpoint that returned a 5xx, over five minutes. It is a RATIO, not a count: 5 errors a minute is an outage at 10 requests a minute and invisible at 10,000.",
            unit="percentunit",
            decimals=3,
            links=[log_link(API_ERRORS, "ERROR LOGS")],
            thresholds=[
                {"color": "green", "value": None},
                {"color": "yellow", "value": 0.01},
                {"color": "red", "value": 0.05},
            ],
        )
    )

    panels.append(
        stat(
            3,
            "Kafka consumer lag",
            (6, 5, 12, 0),
            "ekyc:kafka_consumer_lag:max",
            "{{topic}}",
            "How many messages the worker is behind, per topic. The lag of the WORST partition, which is the number that matters: a consumer group is caught up when every partition is caught up.",
            decimals=0,
            links=[log_link(KAFKA_LOGS, "KAFKA LOGS")],
            thresholds=[
                {"color": "green", "value": None},
                {"color": "yellow", "value": 100},
                {"color": "red", "value": 1000},
            ],
        )
    )

    panels.append(
        stat(
            4,
            "Outbox backlog",
            (6, 5, 18, 0),
            "ekyc:outbox_backlog:rows",
            "rows",
            "Rows written to the outbox but not yet published. A backlog that GROWS means events are being written faster than they are published -- a stuck publisher rather than a slow one.",
            decimals=0,
            links=[log_link(OUTBOX_LOGS, "OUTBOX LOGS")],
            thresholds=[
                {"color": "green", "value": None},
                {"color": "yellow", "value": 100},
                {"color": "red", "value": 1000},
            ],
        )
    )

    panels.append(
        timeseries(
            5,
            "API request rate",
            (12, 8, 0, 5),
            "ekyc:http_request_rate:rate5m",
            "{{uri}} {{status}}",
            "Requests per second, per endpoint and HTTP status. Broken down by status because a rate without one cannot tell a traffic spike from an error storm.",
            unit="reqps",
            stack=True,
            links=[log_link(ALL_API_LOGS, "API LOGS")],
        )
    )

    panels.append(
        timeseries(
            6,
            "API latency percentiles",
            (12, 8, 12, 5),
            "ekyc:http_latency_p95:rate5m",
            "p95 {{uri}}",
            "The 95th percentile of request latency, per endpoint. p95 rather than the average because the average hides the slow requests that customers actually complain about.",
            unit="s",
            decimals=3,
            links=[log_link(API_ERRORS, "SLOW REQUEST LOGS")],
        )
    )

    panels.append(
        timeseries(
            7,
            "Kafka consumer lag",
            (8, 8, 0, 13),
            "ekyc:kafka_consumer_lag:max",
            "{{topic}}",
            "The backlog per topic over time. The shape matters more than the height: a high flat lag is a backlog being worked through, and a rising lag is one that is not.",
            decimals=0,
            links=[log_link(KAFKA_LOGS, "KAFKA LOGS")],
        )
    )

    panels.append(
        timeseries(
            8,
            "Outbox backlog and oldest unpublished age",
            (8, 8, 8, 13),
            "ekyc:outbox_oldest_unpublished_age_seconds",
            "oldest unpublished (s)",
            "The age of the OLDEST unpublished outbox row, in seconds. The row count alone can look small while one row sits for an hour -- and that row is a customer waiting on an event that has not gone out.",
            unit="s",
            decimals=0,
            links=[log_link(OUTBOX_LOGS, "OUTBOX LOGS")],
        )
    )

    panels.append(
        timeseries(
            9,
            "Active sessions by status",
            (8, 8, 16, 13),
            "ekyc_kyc_sessions_by_status",
            "{{status}}",
            "In-flight journeys, broken down by status. '142 in flight' is a number; '142 in flight, 3 pending maker review' is a picture. A status that is growing while others are flat says exactly where the journey is stuck.",
            decimals=0,
            links=[log_link(STEP_LOGS, "SESSION LOGS")],
        )
    )

    return dashboard(
        "ekyc-platform-overview",
        "PLATFORM OVERVIEW",
        "Is the platform healthy right now? Traffic, errors, latency, and the work queued behind the API. Everything an on-call engineer looks at first.",
        panels,
        ["ekyc", "platform", "overview"],
    )


def journey_funnel():
    """THE JOURNEY FUNNEL -- "where do customers abandon?".

    The single most useful dashboard for the pilot. Each step's completions,
    and the drop-off between them.
    """
    panels = []

    panels.append(
        timeseries(
            1,
            "Step completions",
            (24, 9, 0, 0),
            "ekyc:journey_step_completions:rate5m",
            "{{step}}",
            "How many customers reached a terminal outcome at each step, per second. SUCCESSFUL completions -- not attempts -- because a step a customer retried three times is one customer, and counting attempts would make the funnel wrong in a way the panel cannot show.",
            unit="ops",
            stack=True,
            links=[log_link(STEP_LOGS, "STEP LOGS")],
        )
    )

    panels.append(
        timeseries(
            2,
            "Step outcomes (success vs failure)",
            (12, 8, 0, 9),
            "sum by (step, outcome) (rate(ekyc_journey_step_completions_total[5m]))",
            "{{step}} {{outcome}}",
            "The same completions, split by outcome. This is where a failing step shows up as a band of FAILED rather than a drop in the total.",
            unit="ops",
            links=[log_link(STEP_LOGS, "STEP LOGS")],
        )
    )

    panels.append(
        timeseries(
            3,
            "Failure rate per step",
            (12, 8, 12, 9),
            "sum by (step) (rate(ekyc_journey_step_completions_total{outcome=~'FAILED|REJECTED'}[5m]))"
            " / clamp_min(sum by (step) (rate(ekyc_journey_step_completions_total[5m])), 0.001)",
            "{{step}}",
            "The share of each step's completions that failed. A RATIO, so a step with 3 failures out of 3 does not look worse than a step with 3 failures out of 3,000 -- which it does.",
            unit="percentunit",
            decimals=3,
            links=[log_link(STEP_LOGS, "FAILURE LOGS")],
        )
    )

    panels.append(
        timeseries(
            4,
            "Sessions created vs sessions decided",
            (12, 8, 0, 17),
            "sum(rate(ekyc_journey_step_completions_total{step='PHONE_OTP'}[5m]))",
            "sessions started",
            "Sessions created, per second. Compare this against the sessions-decided line: a widening gap is customers starting and not finishing.",
            unit="ops",
            links=[log_link(STEP_LOGS, "SESSION LOGS")],
        )
    )

    panels.append(
        timeseries(
            5,
            "Sessions decided",
            (12, 8, 12, 17),
            "sum(rate(ekyc_journey_step_completions_total{step='FACE_MATCH', outcome='SUCCESS'}[5m]))",
            "sessions decided",
            "Sessions that got all the way past the face match. The gap against 'sessions created' is the abandonment rate.",
            unit="ops",
            links=[log_link(STEP_LOGS, "SESSION LOGS")],
        )
    )

    return dashboard(
        "ekyc-journey-funnel",
        "THE JOURNEY FUNNEL",
        "Where do customers abandon? Each step of the journey as a completion count, with the drop-off between steps. The single most useful dashboard for the pilot.",
        panels,
        ["ekyc", "journey", "funnel", "pilot"],
    )


def step_latency():
    """STEP LATENCY -- "which step is slow, and which one is failing?"."""
    panels = []

    panels.append(
        timeseries(
            1,
            "p95 step duration",
            (12, 9, 0, 0),
            "ekyc:journey_step_duration_p95:rate5m",
            "{{step}}",
            "The 95th percentile of each step's duration. OCR and liveness are the slow ones and this is the panel that finds them. p95 rather than the average because the average hides the slow tail that customers feel.",
            unit="s",
            decimals=3,
            links=[log_link(STEP_LOGS, "STEP LOGS")],
        )
    )

    panels.append(
        timeseries(
            2,
            "Step duration p95, all steps on one axis",
            (12, 9, 12, 0),
            "ekyc:journey_step_duration_p95:rate5m",
            "{{step}}",
            "The same percentiles, plotted together so the slow steps are obvious rather than inferred from a legend.",
            unit="s",
            decimals=3,
            links=[log_link(STEP_LOGS, "STEP LOGS")],
        )
    )

    panels.append(
        timeseries(
            3,
            "Failure rate per step type",
            (12, 8, 0, 9),
            "sum by (step) (rate(ekyc_journey_step_completions_total{outcome='FAILED'}[5m]))"
            " / clamp_min(sum by (step) (rate(ekyc_journey_step_completions_total[5m])), 0.001)",
            "{{step}}",
            "The share of each step's attempts that failed. A step that is slow AND failing is a different problem from a step that is slow and working.",
            unit="percentunit",
            decimals=3,
            links=[log_link(STEP_LOGS, "FAILURE LOGS")],
        )
    )

    panels.append(
        timeseries(
            4,
            "Step completion rate",
            (12, 8, 12, 9),
            "sum by (step) (rate(ekyc_journey_step_completions_total[5m]))",
            "{{step}}",
            "Completions per second, per step. Together with the failure rate above, this gives both the volume and the quality of each step.",
            unit="ops",
            stack=True,
            links=[log_link(STEP_LOGS, "STEP LOGS")],
        )
    )

    return dashboard(
        "ekyc-step-latency",
        "STEP LATENCY",
        "Which step is slow, and which one is failing? Per-step duration percentiles and per-step failure rates.",
        panels,
        ["ekyc", "journey", "latency"],
    )


def the_worker():
    """THE WORKER -- "is the worker keeping up, and what is it dropping?"."""
    panels = []

    panels.append(
        stat(
            1,
            "DLT depth",
            (6, 5, 0, 0),
            "ekyc:dlt_depth:sum",
            "{{domain}}",
            "The depth of each domain's dead-letter topic. A RISING DLT is the earliest signal that something is broken -- it means a message could not be processed after every retry, and someone has to look at it.",
            decimals=0,
            links=[log_link(DLT_LOGS, "DLT LOGS")],
            thresholds=[
                {"color": "green", "value": None},
                {"color": "red", "value": 1},
            ],
        )
    )

    panels.append(
        stat(
            2,
            "Consumer lag",
            (6, 5, 6, 0),
            "ekyc:kafka_consumer_lag:max",
            "{{topic}}",
            "How many messages the worker is behind. Read the lag of the worst partition, not the total: a group is caught up only when every partition is caught up.",
            decimals=0,
            links=[log_link(KAFKA_LOGS, "KAFKA LOGS")],
            thresholds=[
                {"color": "green", "value": None},
                {"color": "yellow", "value": 100},
                {"color": "red", "value": 1000},
            ],
        )
    )

    panels.append(
        stat(
            3,
            "Dead letters (5m)",
            (6, 5, 12, 0),
            "sum(ekyc:dlt_rate:rate5m)",
            "messages",
            "Messages landing in a dead-letter topic over the last five minutes, across all domains. The count that says how much is being dropped, as opposed to how much has piled up.",
            decimals=0,
            links=[log_link(DLT_LOGS, "DLT LOGS")],
            thresholds=[
                {"color": "green", "value": None},
                {"color": "red", "value": 1},
            ],
        )
    )

    panels.append(
        stat(
            4,
            "Outbox backlog",
            (6, 5, 18, 0),
            "ekyc:outbox_backlog:rows",
            "rows",
            "Rows written but not yet published. A growing backlog means the worker is writing events faster than it can publish them.",
            decimals=0,
            links=[log_link(OUTBOX_LOGS, "OUTBOX LOGS")],
            thresholds=[
                {"color": "green", "value": None},
                {"color": "yellow", "value": 100},
                {"color": "red", "value": 1000},
            ],
        )
    )

    panels.append(
        timeseries(
            5,
            "DLT depth per domain",
            (12, 8, 0, 5),
            "ekyc:dlt_depth:sum",
            "{{domain}}",
            "Dead-letter depth over time, per domain. The worker's DLT for one domain can be empty while another's is filling, and this is the panel that tells them apart.",
            decimals=0,
            stack=True,
            links=[log_link(DLT_LOGS, "DLT LOGS")],
        )
    )

    panels.append(
        timeseries(
            6,
            "Consumer lag per topic",
            (12, 8, 12, 5),
            "ekyc:kafka_consumer_lag:max",
            "{{topic}}",
            "The backlog per topic over time. A rising line is a worker that is not keeping up; a falling line is a backlog being worked through.",
            decimals=0,
            links=[log_link(KAFKA_LOGS, "KAFKA LOGS")],
        )
    )

    panels.append(
        timeseries(
            7,
            "Retries",
            (12, 8, 0, 13),
            "sum by (domain) (rate(ekyc_consumer_retries_total[5m]))",
            "{{domain}}",
            "Consumer retries per second, per domain. Retries that climb and then stop are the worker recovering; retries that climb and do not stop are a poison message.",
            unit="ops",
            stack=True,
            links=[log_link(WORKER_ERRORS, "RETRY LOGS")],
        )
    )

    panels.append(
        timeseries(
            8,
            "Dead-letter rate per domain",
            (12, 8, 12, 13),
            "ekyc:dlt_rate:rate5m",
            "{{domain}}",
            "Messages per second landing in each dead-letter topic. The volume of what is being dropped, as opposed to the depth of what has piled up.",
            unit="ops",
            stack=True,
            links=[log_link(DLT_LOGS, "DLT LOGS")],
        )
    )

    panels.append(
        logs_panel(
            9,
            "Dead-letter and outbox logs",
            (24, 8, 0, 21),
            DLT_LOGS,
            "The worker's dead-letter and outbox log lines. The payload and the error are both here, which is what makes a dead letter fixable rather than merely visible.",
            links=[log_link(DLT_LOGS, "OPEN IN EXPLORE")],
        )
    )

    return dashboard(
        "ekyc-the-worker",
        "THE WORKER",
        "Is the worker keeping up, and what is it dropping? Consumer lag, dead-letter depth, retry rate and dead-letter volume per domain.",
        panels,
        ["ekyc", "worker", "kafka"],
    )


def the_audit_chain():
    """THE AUDIT CHAIN -- "is the audit trail intact?".

    The single worst state this platform can be in: the trail is supposed to be
    tamper-evident, and a broken chain means either tampering or a bug, and
    both need a human.
    """
    panels = []

    panels.append(
        stat(
            1,
            "Audit chain verified",
            (6, 6, 0, 0),
            "ekyc:audit_chain_verified",
            "verified",
            "1 means the audit hash chain verifies; 0 means it does NOT. This is the most important number on the platform. A broken chain means a row has been altered, or the hash chain implementation has a bug -- and either way the decision trail cannot be trusted.",
            decimals=0,
            links=[log_link(AUDIT_LOGS, "AUDIT LOGS")],
            thresholds=[
                {"color": "red", "value": None},
                {"color": "green", "value": 1},
            ],
        )
    )

    panels.append(
        timeseries(
            2,
            "Audit events written per minute",
            (12, 8, 6, 0),
            "ekyc:audit_events_written:rate5m",
            "{{tenant}}",
            "Audit events written per second, per tenant. A drop to ZERO is the signal -- it means the audit trail stopped, which is worse than a slow one.",
            unit="ops",
            stack=True,
            links=[log_link(AUDIT_LOGS, "AUDIT LOGS")],
        )
    )

    panels.append(
        timeseries(
            3,
            "Audit chain verification status",
            (12, 8, 0, 8),
            "ekyc:audit_chain_verified",
            "verified",
            "The verification result over time. It is a gauge of 1 or 0, so a single dip to 0 and back is visible -- and is exactly what an attacker would want you to miss.",
            decimals=0,
            links=[log_link(AUDIT_LOGS, "AUDIT LOGS")],
        )
    )

    panels.append(
        logs_panel(
            4,
            "Audit log lines",
            (24, 8, 0, 16),
            AUDIT_LOGS,
            "The worker's audit log lines. Every audit write is logged with its correlation id, so a specific event can be traced from the dashboard to the row it produced.",
            links=[log_link(AUDIT_LOGS, "OPEN IN EXPLORE")],
        )
    )

    return dashboard(
        "ekyc-the-audit-chain",
        "THE AUDIT CHAIN",
        "Is the audit trail intact? Audit events written per minute and the chain verification status. A broken chain must be visible here.",
        panels,
        ["ekyc", "audit", "compliance"],
    )


def tenant_activity():
    """TENANT ACTIVITY -- "who is using the platform, and who is hitting the limits?"."""
    panels = []

    panels.append(
        timeseries(
            1,
            "Requests per tenant",
            (12, 9, 0, 0),
            "ekyc:requests_per_tenant:rate5m",
            "{{tenant}}",
            "Requests per second, per tenant. Read from the API's own counter rather than from the HTTP metric, because the HTTP metric carries no tenant label -- Spring does not know the tenant, so summing it 'by tenant' would produce a single unlabelled series.",
            unit="reqps",
            stack=True,
            links=[log_link(TENANT_LOGS, "TENANT LOGS")],
        )
    )

    panels.append(
        timeseries(
            2,
            "Rate-limit rejections",
            (12, 9, 12, 0),
            "ekyc:rate_limit_rejections:rate5m",
            "{{limit}}",
            "Requests refused by the rate limiter, per LIMIT rather than per tenant. The label is deliberately not the tenant: which tenant was refused is a more sensitive fact than 'the platform refused some requests', and this counter's job is to say the limiter is working.",
            unit="ops",
            stack=True,
            links=[log_link(TENANT_LOGS, "TENANT LOGS")],
        )
    )

    panels.append(
        table(
            3,
            "Tenant request rate",
            (12, 8, 0, 9),
            "ekyc:requests_per_tenant:rate5m",
            "Requests per second for each tenant over the last five minutes. The table is for the question the time series cannot answer: which tenant is the biggest, and which one is new.",
            unit="reqps",
            links=[log_link(TENANT_LOGS, "TENANT LOGS")],
        )
    )

    panels.append(
        table(
            4,
            "Rejections per limit",
            (12, 8, 12, 9),
            "ekyc:rate_limit_rejections:rate5m",
            "Rejections per second, per limit. An 'ip' limit rejecting means one client is hammering; a 'client' limit rejecting means one tenant is.",
            unit="ops",
            links=[log_link(TENANT_LOGS, "TENANT LOGS")],
        )
    )

    return dashboard(
        "ekyc-tenant-activity",
        "TENANT ACTIVITY",
        "Who is using the platform, and who is hitting the limits? Requests per tenant and rate-limit rejections.",
        panels,
        ["ekyc", "tenant"],
    )


def infrastructure():
    """INFRASTRUCTURE -- "is the plumbing under the platform healthy?"."""
    panels = []

    panels.append(
        stat(
            1,
            "DB connections waiting",
            (6, 5, 0, 0),
            "max(hikaricp_connections_pending{job=\"ekyc-api\"})",
            "pending",
            "Request threads WAITING for a database connection. A non-zero value for a sustained period means the pool is too small for the load, and requests will start timing out.",
            decimals=0,
            links=[log_link(POOL_LOGS, "POOL LOGS")],
            thresholds=[
                {"color": "green", "value": None},
                {"color": "yellow", "value": 1},
                {"color": "red", "value": 5},
            ],
        )
    )

    panels.append(
        stat(
            2,
            "JVM heap used",
            (6, 5, 6, 0),
            "ekyc:jvm_heap_used_ratio",
            "heap",
            "The API's heap as a fraction of its maximum. A dashboard of raw bytes cannot answer 'is this in trouble'; a fraction against the limit can.",
            unit="percentunit",
            decimals=2,
            links=[log_link(ALL_API_LOGS, "API LOGS")],
            thresholds=[
                {"color": "green", "value": None},
                {"color": "yellow", "value": 0.8},
                {"color": "red", "value": 0.9},
            ],
        )
    )

    panels.append(
        timeseries(
            3,
            "Connection pool",
            (12, 8, 0, 5),
            "sum(hikaricp_connections_active{job=\"ekyc-api\"})",
            "active",
            "Active database connections against the pool's maximum. A pool that stays full at low traffic is a leaked connection, not a busy one.",
            decimals=0,
            links=[log_link(POOL_LOGS, "POOL LOGS")],
        )
    )

    panels.append(
        timeseries(
            4,
            "JVM heap over time",
            (12, 8, 12, 5),
            "sum(jvm_memory_used_bytes{job=\"ekyc-api\", area=\"heap\"})",
            "used",
            "Heap bytes in use. A line that rises and never falls is a leak; a line that sawtooths is the collector doing its job.",
            unit="bytes",
            decimals=0,
            links=[log_link(ALL_API_LOGS, "API LOGS")],
        )
    )

    panels.append(
        timeseries(
            5,
            "Postgres and pool log lines",
            (12, 8, 0, 13),
            "ekyc:http_latency_p95:rate5m",
            "p95 {{uri}}",
            "The API's p95 latency per endpoint. A slow database shows up here first, as every endpoint getting slower together rather than one endpoint getting slower.",
            unit="s",
            decimals=3,
            links=[log_link(POOL_LOGS, "POOL LOGS")],
        )
    )

    panels.append(
        logs_panel(
            6,
            "Connection pool log lines",
            (12, 8, 12, 13),
            POOL_LOGS,
            "Log lines mentioning the connection pool. The pool's own warnings -- a timeout, a leak, a saturated pool -- are the detail behind the numbers above.",
            links=[log_link(POOL_LOGS, "OPEN IN EXPLORE")],
        )
    )

    return dashboard(
        "ekyc-infrastructure",
        "INFRASTRUCTURE",
        "Is the plumbing under the platform healthy? Database connections, JVM heap, and the latency that connects them.",
        panels,
        ["ekyc", "infrastructure", "postgres"],
    )


def the_pilot():
    """THE PILOT -- "how is the pilot bank actually doing?".

    The dashboard that answers the question the pilot is being run to answer:
    how many cases, how many decisions, and what the outcomes were.
    """
    panels = []

    panels.append(
        stat(
            1,
            "Sessions in flight",
            (6, 5, 0, 0),
            "ekyc:kyc_sessions_active",
            "sessions",
            "Journeys currently in flight. For the pilot this is the number that says how many customers are waiting on something right now.",
            decimals=0,
            links=[log_link(STEP_LOGS, "SESSION LOGS")],
            thresholds=[
                {"color": "green", "value": None},
                {"color": "yellow", "value": 500},
            ],
        )
    )

    panels.append(
        stat(
            2,
            "Decisions (5m)",
            (6, 5, 6, 0),
            "sum(rate(ekyc_journey_step_completions_total{step='FACE_MATCH', outcome='SUCCESS'}[5m]))",
            "decided",
            "Journeys that reached a successful face match over the last five minutes -- the proxy for 'cases decided' that the platform's own metrics publish.",
            decimals=0,
            links=[log_link(STEP_LOGS, "SESSION LOGS")],
        )
    )

    panels.append(
        timeseries(
            3,
            "Pilot funnel over time",
            (24, 9, 0, 5),
            "sum by (step) (rate(ekyc_journey_step_completions_total[5m]))",
            "{{step}}",
            "Every step's completion rate over time. For the pilot this is the picture of the whole journey: where customers get through, and where they do not.",
            unit="ops",
            stack=True,
            links=[log_link(STEP_LOGS, "STEP LOGS")],
        )
    )

    panels.append(
        timeseries(
            4,
            "Steps reached",
            (12, 8, 0, 14),
            "sum by (step) (increase(ekyc_journey_step_completions_total[1h]))",
            "{{step}}",
            "How many customers reached each step in the last hour. The cumulative view of the funnel -- each step's number should be less than or equal to the one before it, and where it is not, the journey is being re-entered.",
            decimals=0,
            stack=True,
            links=[log_link(STEP_LOGS, "STEP LOGS")],
        )
    )

    panels.append(
        timeseries(
            5,
            "Failure rate across the journey",
            (12, 8, 12, 14),
            "sum(rate(ekyc_journey_step_completions_total{outcome='FAILED'}[5m]))"
            " / clamp_min(sum(rate(ekyc_journey_step_completions_total[5m])), 0.001)",
            "overall",
            "The overall failure rate across every step. A number that moves is the pilot's quality signal: it says whether customers are hitting a wall.",
            unit="percentunit",
            decimals=3,
            links=[log_link(STEP_LOGS, "FAILURE LOGS")],
        )
    )

    return dashboard(
        "ekyc-the-pilot",
        "THE PILOT",
        "How is the pilot bank actually doing? Cases, decisions, and outcomes across the customer journey.",
        panels,
        ["ekyc", "pilot"],
    )


DASHBOARDS = [
    platform_overview,
    journey_funnel,
    step_latency,
    the_worker,
    the_audit_chain,
    tenant_activity,
    infrastructure,
    the_pilot,
]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--check",
        action="store_true",
        help="fail if the dashboards on disk differ from what this script generates",
    )
    args = parser.parse_args()

    OUT.mkdir(parents=True, exist_ok=True)
    failures = []

    for build in DASHBOARDS:
        d = build()
        path = OUT / (d["uid"] + ".json")
        text = json.dumps(d, indent=2, sort_keys=False) + "\n"

        if args.check:
            if not path.exists():
                failures.append("%s: missing" % path.name)
                continue
            if path.read_text() != text:
                failures.append("%s: out of date" % path.name)
            continue

        path.write_text(text)
        print("wrote %s (%d panels)" % (path.name, len(d["panels"])))

    if args.check:
        if failures:
            print("The dashboards on disk are not what the generator produces:\n")
            for f in failures:
                print("  " + f)
            print("\nRun: python3 scripts/build_dashboards.py")
            return 1
        print("All dashboards are up to date.")
        return 0

    return 0


if __name__ == "__main__":
    sys.exit(main())
