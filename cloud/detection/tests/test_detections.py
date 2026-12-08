#!/usr/bin/env python3
"""Behavioural tests for the CloudTrail detection rules.

The rules in cloud/detection/aws/queries are written in Athena's dialect and run
against the standard CloudTrail table. Testing them properly would mean an AWS
account, a trail with weeks of history and money.

Instead this harness gives SQLite the same table shape and registers a
`json_extract_scalar` shim, so the exact SQL that ships is the SQL that runs
here. Two fixtures per rule:

    attack  -- the events the rule exists to catch. It must catch all of them.
    benign  -- a normal day at the bank. It must return nothing.

A rule that catches nothing fails the first assertion. A rule that fires on
ordinary activity fails the second, which is the failure that gets detections
switched off in real life.

Run:  python3 cloud/detection/tests/test_detections.py
Exit: 0 all assertions passed, 1 otherwise.

This is the artefact the README means by "a test that fails when the control is
removed": delete a WHERE clause, or widen a threshold, and a named assertion
goes red.
"""

from __future__ import annotations

import json
import re
import sqlite3
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
QUERY_DIR = HERE.parent / "aws" / "queries"
FIXTURES = HERE / "fixtures" / "cloudtrail_sample.json"

COLUMNS = [
    "eventid",
    "eventtime",
    "eventname",
    "awsregion",
    "sourceipaddress",
    "useragent",
    "errorcode",
    "requestparameters",
    "responseelements",
    "additionaldata",
    "useridentity.type",
    "useridentity.arn",
]

# What each rule must return. A key set means "these event ids"; a rule that
# aggregates (the brute-force counter) keys on its first column instead.
EXPECTED = {
    "01_root_console_login.sql": {"attack": {"e01"}, "benign": set()},
    "02_iam_policy_widened.sql": {"attack": {"e03"}, "benign": set()},
    "03_database_port_opened_to_world.sql": {"attack": {"e04"}, "benign": set()},
    "04_access_key_created.sql": {"attack": {"e06"}, "benign": set()},
    "05_public_storage_exposure.sql": {"attack": {"e07"}, "benign": set()},
    "06_audit_trail_tampering.sql": {"attack": {"e09"}, "benign": set()},
    "07_key_destruction.sql": {"attack": {"e11"}, "benign": set()},
    # Ten failures from one address crosses the threshold; two do not.
    "08_console_login_failure_spike.sql": {
        "attack": {"203.0.113.9"},
        "benign": set(),
    },
}


def _resolve(document: str, path: str):
    """Minimal stand-in for Athena's json_extract_scalar."""
    if document is None:
        return None
    try:
        node = json.loads(document)
    except (TypeError, ValueError):
        return None

    for part in path.lstrip("$").lstrip(".").split("."):
        match = re.match(r"^([^\[\]]+)((?:\[\d+\])*)$", part)
        if not match:
            return None
        key, indexes = match.group(1), match.group(2)

        if not isinstance(node, dict) or key not in node:
            return None
        node = node[key]

        for index in re.findall(r"\[(\d+)\]", indexes):
            if not isinstance(node, list) or int(index) >= len(node):
                return None
            node = node[int(index)]

    if isinstance(node, (dict, list)):
        return json.dumps(node)
    if isinstance(node, bool):
        return "true" if node else "false"
    return None if node is None else str(node)


def _connect(events: list[dict]) -> sqlite3.Connection:
    conn = sqlite3.connect(":memory:")
    conn.row_factory = sqlite3.Row
    conn.create_function("json_extract_scalar", 2, _resolve, deterministic=True)

    columns = ", ".join(f'"{name}" TEXT' for name in COLUMNS)
    conn.execute(f"CREATE TABLE cloudtrail_logs ({columns})")

    placeholders = ", ".join("?" for _ in COLUMNS)
    names = ", ".join(f'"{name}"' for name in COLUMNS)
    for event in events:
        conn.execute(
            f"INSERT INTO cloudtrail_logs ({names}) VALUES ({placeholders})",
            [event.get(name) for name in COLUMNS],
        )

    conn.commit()
    return conn


def _key(row: sqlite3.Row) -> str:
    if "eventid" in row.keys():
        return str(row["eventid"])
    return str(row[0])


def _run(conn: sqlite3.Connection, sql: str) -> set[str]:
    try:
        rows = conn.execute(sql).fetchall()
    except sqlite3.Error as error:
        raise AssertionError(f"query did not execute: {error}") from error
    return {_key(row) for row in rows}


def main() -> int:
    fixtures = json.loads(FIXTURES.read_text())
    attack_conn = _connect(fixtures["attack"])
    benign_conn = _connect(fixtures["benign"])

    query_files = sorted(QUERY_DIR.glob("*.sql"))
    if not query_files:
        print("FAIL no query files found in", QUERY_DIR)
        return 1

    failures = 0
    checked = 0

    for path in query_files:
        name = path.name
        spec = EXPECTED.get(name)
        if spec is None:
            print(f"FAIL {name} has no expectation in this test file")
            failures += 1
            continue

        sql = path.read_text()

        for fixture_name, conn in (("attack", attack_conn), ("benign", benign_conn)):
            checked += 1
            expected = spec[fixture_name]
            try:
                actual = _run(conn, sql)
            except AssertionError as error:
                print(f"FAIL {name} [{fixture_name}] {error}")
                failures += 1
                continue

            if actual == expected:
                detail = "no rows, as expected" if not expected else ", ".join(sorted(actual))
                print(f"ok   {name} [{fixture_name}] {detail}")
            else:
                failures += 1
                missing = expected - actual
                extra = actual - expected
                print(
                    f"FAIL {name} [{fixture_name}] "
                    f"missing={sorted(missing) or 'none'} unexpected={sorted(extra) or 'none'}"
                )

    print()
    print(f"{checked - failures}/{checked} assertions passed")
    return 0 if failures == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
