# Cloud security evidence

Every figure quoted in `cloud/README.md` comes from a file in this directory,
and every file here is a redirected command output. Nothing was typed by hand.
That is the same rule the repository applies to `site/data/inventory.json` and
to the timestamped `.txt` artefacts under `evidence/`: a number a reviewer
cannot reproduce is a claim, not evidence.

## policy-gate.txt

```
bash cloud/policy/run_policy_gate.sh > evidence/cloud/policy-gate.txt 2>&1
```

Produced with checkov 3.4.14 and `cloud/policy/checkov.yaml`, on a Linux host
with no AWS credentials. Three results in one file:

1. `cloud/terraform/hardened` — 193 passed, 0 failed.
2. `cloud/terraform/insecure` — 39 passed, 42 failed. The same baseline fails 48
   checks without the six repository-wide exceptions in
   `cloud/policy/checkov.yaml`; the difference is the exception list, not a
   change to the code.
3. Both house rules (`CKV_AWS_9001`, `CKV_AWS_9002`) confirmed to have executed.
   That third check exists because checkov skips a custom-checks directory with
   no `__init__.py` and still reports success.

## detection-tests.txt

```
python3 cloud/detection/tests/test_detections.py > evidence/cloud/detection-tests.txt 2>&1
```

16 assertions: eight rules against an attack fixture (each must catch its own
event) and against a benign fixture (each must return nothing). The SQL under
test is the same file that ships in `cloud/detection/aws/queries/`, executed
against SQLite with a `json_extract_scalar` shim — not a paraphrase of it.

## Reproducing

```bash
pip install checkov==3.4.14
bash cloud/policy/run_policy_gate.sh
python3 cloud/detection/tests/test_detections.py
```

Both commands exit non-zero on failure, so they are usable as a gate rather than
as a report. If they produce different numbers on a different checkov version,
the numbers in the README need updating — which is the point of keeping them in
files instead of prose.
