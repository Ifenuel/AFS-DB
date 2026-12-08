#!/usr/bin/env bash
#
# The policy gate, exactly as CI runs it, runnable on a laptop.
#
# It checks three things, and the third is the one that matters:
#   1. the hardened build passes
#   2. the insecure baseline FAILS (a gate that never fails is decoration)
#   3. the two house rules actually executed
#
# Point 3 exists because checkov silently ignores a custom-checks directory that
# has no __init__.py. Without this assertion the gate can report success while
# running none of the rules this repository wrote for itself.
#
# Usage: bash cloud/policy/run_policy_gate.sh
# Requires: checkov 3.4.x on PATH (pip install checkov==3.4.14)

export LC_ALL=C

set -euo pipefail

# Resolve the repository root from this file, so the script behaves the same
# from CI, from the repo root, and from cloud/policy/ itself.
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT"

CONFIG="cloud/policy/checkov.yaml"
HARDENED="cloud/terraform/hardened"
BASELINE="cloud/terraform/insecure"

for path in "$CONFIG" "$HARDENED" "$BASELINE"; do
  if [ ! -e "$path" ]; then
    echo "FAIL expected $path to exist under $ROOT" >&2
    exit 1
  fi
done

echo "== 1. hardened must pass =="
checkov -d "$HARDENED" --config-file "$CONFIG" --output cli

echo
echo "== 2. baseline must fail =="
set +e
baseline_output="$(checkov -d "$BASELINE" --config-file "$CONFIG" --output cli 2>&1)"
baseline_status=$?
set -e

if [ "$baseline_status" -eq 0 ]; then
  echo "FAIL the insecure baseline passed. Either the baseline was hardened by" >&2
  echo "     accident or the rules did not run. Both need a human." >&2
  exit 1
fi

printf '%s\n' "$baseline_output" | grep -E "^(Passed|Failed) checks" || true

echo
echo "== 3. house rules must have run =="
for rule in CKV_AWS_9001 CKV_AWS_9002; do
  if printf '%s\n' "$baseline_output" | grep -q "$rule"; then
    echo "ok   $rule executed"
  else
    echo "FAIL $rule never executed. Check cloud/policy/custom/__init__.py exists." >&2
    exit 1
  fi
done

echo
echo "policy gate passed: hardened clean, baseline caught, house rules live"
