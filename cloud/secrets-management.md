# Secrets and key management

The insecure baseline contains `password = "ApexBank!2026"` in
`cloud/terraform/insecure/main.tf`, and it is there on purpose. It is the single
most common cloud security failure in real repositories, it is one line, and it
survives review because it looks like a placeholder. Everything below exists to
show that it cannot be removed by discipline alone.

## The three ways a secret leaks

| Path | Example | Control |
|---|---|---|
| Committed to source | the baseline's password | pre-commit hook, CI scan, push protection |
| Stored in state | `terraform.tfstate` holds every value in plain text | managed secrets, encrypted remote state |
| Copied into a pipeline | a `DB_PASSWORD` repository secret read by a 2019 action | OIDC federation, no long-lived keys |

The first is the one people test for. The second bites harder, because the file
that holds it is usually in the same repository that the first scan is
protecting — or worse, in a bucket.

## What the hardened build does instead

**No password exists.** `manage_master_user_password = true` makes RDS generate,
store and rotate the master credential in Secrets Manager. Terraform never sees
it, state never holds it, and `aws_db_instance.corebanking.master_user_secret`
hands the application an ARN rather than a value:

```hcl
statement {
  sid       = "ReadDatabaseSecret"
  effect    = "Allow"
  actions   = ["secretsmanager:GetSecretValue"]
  resources = [aws_db_instance.corebanking.master_user_secret[0].secret_arn]
}
```

That single statement is the whole pattern: the workload can read one secret,
by ARN, and nothing else. Compare it with the baseline's `Action: "*"`,
`Resource: "*"`, which can read every secret in the account.

**Two keys, two jobs.** `aws_kms_key.data` protects the database and the evidence
volumes; `aws_kms_key.audit` protects CloudTrail, the flow logs and the SNS
topic. Splitting them matters when responding: disabling the data key during a
containment action must not also blind the audit trail. Both rotate yearly
(`enable_key_rotation = true`) and both have a 30-day deletion window, so a
mistaken `terraform destroy` is recoverable.

**Rotation is scheduled, not remembered.** Secrets Manager rotates the RDS
credential on the schedule the RDS-managed secret sets. For anything else, the
rule is: if the rotation is not automated, it is not done.

## Catching the leak before it lands

`.pre-commit-config.yaml` runs `detect-secrets` on staged files, with the
insecure baseline excluded by a visible rule rather than a disabled hook. CI
runs gitleaks in `.github/workflows/cloud-security.yml` on every push. GitHub's
secret scanning with push protection is already on for this repository
(verified: `secret_scanning: enabled`, `secret_scanning_push_protection:
enabled`), which means a live AWS key is rejected at `git push` rather than
after the fact.

Validity checks are currently **disabled** and non-provider patterns are
**disabled**. Both are worth turning on: validity checks tell you whether a
found key is still active, which is the difference between a scare and an
incident. That is a settings change in the repository, not a code change.

## What this does not solve

- **A secret in git history is compromised.** Rotating it is the fix; rewriting
  history is not, because clones exist. Assume every secret ever committed is
  public.
- **Runtime exfiltration.** A compromised container with `GetSecretValue` can
  read the secret it is entitled to. The mitigation is scope and short-lived
  credentials, not secrecy.
- **Human copying.** Secrets pasted into a chat window or a ticket are outside
  every control listed here. Use a secret manager with an audit log, so the read
  is at least recorded.
