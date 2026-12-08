# Terraform: the same bank, twice

Two directories, one workload. `insecure/` is what a payments estate looks like
when nobody has looked at it. `hardened/` is the same estate after a review.
Same nine databases, same payments service, same evidence bucket — the
difference between them is the security change and nothing else, which is what
makes the pair useful evidence.

## Why two copies instead of a diff

A diff shows what changed. Two complete builds show what each state *is*, so a
reviewer can scan either one and judge it on its own. It also means the baseline
can be kept as a regression fixture: if a future tool stops flagging the
baseline, the tool is broken, not the estate.

## Running the scan (no cloud account needed)

From the repository root:

```bash
pip install checkov==3.4.14

checkov -d cloud/terraform/insecure --config-file cloud/policy/checkov.yaml -o cli
checkov -d cloud/terraform/hardened --config-file cloud/policy/checkov.yaml -o cli
```

Or both directions plus the house-rule assertion in one shot:

```bash
bash cloud/policy/run_policy_gate.sh
```

Nothing here needs AWS credentials. Checkov reads the HCL; it never talks to the
API. `terraform init` is not required for the scan, and applying either
directory would be a genuinely bad idea — `insecure/` creates a role anything
can assume.

## What the baseline gets wrong, and why each one matters

| Resource | Misconfiguration | Consequence |
|---|---|---|
| `aws_iam_role.payments_task` | trust policy `Principal: "*"` | anyone on the internet can assume the role |
| `aws_iam_role_policy` | `Action: "*"`, `Resource: "*"` | the role can do anything in the account |
| `aws_iam_user.ops_admin` | permanent access key + `AdministratorAccess` | a credential that outlives every incident response |
| `aws_security_group.db` | 1433, 3389, 22 from `0.0.0.0/0` | the core banking database is on the internet |
| `aws_db_instance` | `publicly_accessible`, unencrypted, `backup_retention_period = 0` | no encryption at rest and no point-in-time recovery |
| `aws_s3_bucket.evidence` | `public-read`, no versioning, no encryption | the audit evidence is world-readable and mutable |
| `aws_cloudtrail` | single-region, no log file validation | the audit trail can be edited without trace |
| `aws_kms_key` | rotation disabled, 7-day deletion window | a leaked key stays valid, and a mistake is unrecoverable |

## The two house rules

`cloud/policy/custom/` holds the checks this repository writes for itself:

- **CKV_AWS_9001** — no world-open rule on 1433, 3306, 5432, 27017, 9200, 22 or
  3389. Checkov's built-ins cover SSH and RDP; the database listener is the one
  that matters here.
- **CKV_AWS_9002** — every database keeps at least 35 days of backups. This is
  the policy half of the restore drills in `automation/powershell`: the drills
  assume a 35-day window, so a pull request that sets it to 0 silently breaks a
  documented capability.

Both live under `cloud/policy/custom/`, which must contain an `__init__.py`.
Without it checkov skips the whole directory at INFO level and reports a clean
run — which is why the gate script asserts that both IDs appear in the output.

## Limits

- Nothing is applied, so drift between this code and any real account is
  unknown. Drift detection is a paid control (`AWS Config`) and is listed as a
  gap rather than pretended away.
- Single region, single account. Cross-region replication and a second-account
  log archive are the two exceptions documented in
  `cloud/policy/checkov.yaml`.
- No modules and no remote state. A portfolio does not need a backend, and a
  backend in a public repo is a way to leak state.
