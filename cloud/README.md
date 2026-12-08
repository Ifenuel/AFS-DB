# Cloud security layer

AFS-DB proves database security, recovery and evidence discipline. It does not
prove cloud security: identity policy, network boundaries, cloud audit trails,
key management, infrastructure-as-code gates, vulnerability management, threat
modelling or incident response.

This directory is the cloud plane above that estate. The databases still run the
same workloads and the same restore drills; what changes is that the account
holding them is now described in code, scanned on every push, and monitored for
the eight control-plane changes that would matter to a bank.

## What is here

| Area | Where it lives | The thing that makes it more than a document |
|---|---|---|
| Cloud identity | `cloud/terraform/{insecure,hardened}` | wildcard trust and `Action:"*"` versus one role, four statements, named ARNs |
| Network boundaries | same | 1433 open to the world versus private subnets with no internet gateway |
| Cloud audit logging | `cloud/detection/aws/queries/` | eight CloudTrail rules that execute, not a screenshot |
| Detection engineering | `cloud/detection/tests/` | every rule run against attack and benign fixtures |
| Keys and secrets | `cloud/secrets-management.md`, hardened build | the master password stops existing; RDS owns and rotates it |
| IaC policy gate | `cloud/policy/` | checkov plus two house rules written for this bank |
| Vulnerability management | `cloud/vulnerability-management.md`, CI | patch windows with clocks, not adjectives |
| Threat modelling | `cloud/threat-model.md` | STRIDE per boundary plus a scored risk register |
| Incident response | `cloud/incident-runbooks.md` | five runbooks written to be read at 03:00 |

`cloud/detection/azure/activity.kql` carries the same eight objectives in KQL,
because the estate is Microsoft-flavoured and the objective should survive a
change of cloud.

## The numbers

Copied from `evidence/cloud/`, which holds the redirected command output.
Nothing is typed by hand, and both commands exit non-zero on failure, so they
work as a gate rather than a report.

```
bash cloud/policy/run_policy_gate.sh
  hardened build   : Passed 193, Failed 0
  insecure baseline: Passed 39, Failed 42    (48 without the six documented exceptions)
  house rules      : CKV_AWS_9001 and CKV_AWS_9002 confirmed executed

python3 cloud/detection/tests/test_detections.py
  16/16 assertions passed
```

The baseline number is the useful one. A scan that finds nothing proves nothing;
this one fails forty-two ways on purpose, and the hardened build is what those
forty-two findings look like when they are fixed.

## Running it

From the repository root:

```bash
pip install checkov==3.4.14

bash cloud/policy/run_policy_gate.sh
python3 cloud/detection/tests/test_detections.py
```

No AWS account, no credentials, no `terraform apply`. The scans are static and
the detection tests run against fixtures in SQLite.

CI runs the same two commands plus `terraform fmt -check` in
`.github/workflows/cloud-security.yml`, alongside the existing
`Repository validation` workflow, which is untouched.

## Where to start

1. `cloud/threat-model.md` — the risk register, especially R-06 and R-07. One
   risk is accepted with a reason; one is removed by making the rules
   executable. That difference is the job.
2. `cloud/incident-runbooks.md` — RB-03, the database port one. It is the
   highest-impact scenario in this estate and the only one where speed beats
   evidence collection.
3. `cloud/policy/custom/` — two checks written for this bank. Checkov's defaults
   cover SSH and RDP; nobody's default covers *your* 1433.

## How it connects to the database work

The same control objectives, moved up one layer:

- Audit trail integrity (P-04) becomes a validated multi-region trail with
  object-lock storage and rule `06_audit_trail_tampering`.
- Backup and point-in-time recovery becomes `backup_retention_period = 35` in
  code, enforced by `CKV_AWS_9002`, plus key deletion that cannot be quiet.
- Least privilege (L-04) becomes a task role with named actions and ARNs, and a
  database credential that no human writes down.
- Listener lockdown becomes private subnets with no route to the internet at
  all, not a security group that a later change can widen.

## Limits

- **Nothing was applied.** There is no AWS account behind this. The Terraform
  has been scanned and formatted (`terraform fmt -check` clean) but not planned,
  so provider-level validation is unproven. That is the first thing to fix with
  an account.
- **No drift detection.** Knowing the account matches this code needs AWS Config
  or equivalent. Listed as a gap in `cloud/terraform/README.md`.
- **Single account, single region.** Cross-region replication and a
  second-account log archive are the two exceptions in
  `cloud/policy/checkov.yaml`, each with a written reason.
- **The Azure KQL was not executed.** There is no tenant here, so those eight
  rules are syntax-checked by eye and nothing more. Say that plainly if asked.
- **Detection is not wired to a phone.** The rules return rows; paging is an
  account-level decision.
- **One house rule is a false-positive risk.** `CKV_AWS_9001` fails closed on
  unresolved variables, which is correct for a gate and annoying for a
  developer. That trade-off is deliberate and worth being able to defend.

## Why the claim is checkable

A reviewer can run two commands, watch the baseline fail and the hardened build
pass, read the reason attached to each exception, delete a `WHERE` clause from a
detection rule and watch a named assertion go red. Nothing here asks to be taken
on trust, and the parts that are missing are listed as missing.

That is the same rule the database work already follows: a control is only real
when removing it breaks a test.
