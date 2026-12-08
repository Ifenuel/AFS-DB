# Detection

Two halves, and both matter: CloudTrail is the record, and the queries are what
turn the record into something a person can act on. AFS-DB already has the
second half in the database world — an hourly health check that was deliberately
broken to prove it raises CRITICAL. This is the same discipline pointed at the
cloud control plane.

## Why these eight rules

They are the eight control-plane changes that would matter most to a bank
running this estate. Each one is a step in a known attack path, not a
hypothetical:

| Rule | Attack step it catches | MITRE |
|---|---|---|
| `01_root_console_login` | Use of the account root user | T1078.004 |
| `02_iam_policy_widened` | Persistence by attaching admin to a role | T1098 |
| `03_database_port_opened_to_world` | Exposing the database listener | T1562.004 |
| `04_access_key_created` | Durable credential that survives revocation | T1098.001 |
| `05_public_storage_exposure` | Making the evidence bucket world-readable | T1530 |
| `06_audit_trail_tampering` | Turning the log off before working | T1562.008 |
| `07_key_destruction` | Scheduling the key deletion that destroys backups | T1485 |
| `08_console_login_failure_spike` | Credential stuffing against the console | T1110.004 |

Notice that 03, 06 and 07 are the cloud versions of things this repository
already does on-premises: lock down the listener, protect the audit trail,
protect the backups. That continuity is the story to tell in an interview — the
control objective did not change, only the API did.

## Testing them without an AWS account

From the repository root:

```bash
python3 cloud/detection/tests/test_detections.py
```

The test file builds the CloudTrail table in SQLite, registers a
`json_extract_scalar` shim, and runs the exact SQL that ships against two
fixtures:

- **attack** — the events each rule exists to catch. Every rule must catch its
  own event.
- **benign** — a normal day at the bank: a pipeline applying Terraform, a human
  signing in with MFA, two mistyped passwords, an `AccessDenied` on a policy
  change. Every rule must return nothing.

That second assertion is the important one. A detection that fires on ordinary
work gets muted within a month, and a muted detection is worse than no
detection because it looks like coverage.

## Running against real data

1. The hardened trail writes to `s3://<evidence-bucket>/AWSLogs/<account>/`.
   Create an Athena table over that prefix with the standard CloudTrail SerDe.
2. Run a query file from `cloud/detection/aws/queries/` in the Athena editor.
3. Schedule the eight rules on a 15-minute EventBridge schedule and route
   findings to the same channel as the database health check. One queue, not
   two, or the second one gets ignored.

The SQL uses only `json_extract_scalar`, `lower`, `count`, `min`, `max` and
`GROUP BY … HAVING`, so it runs unchanged in Athena, Trino and SQLite.

## Azure parity

The bank's estate is Microsoft-flavoured; `cloud/detection/azure/activity.kql`
carries the same eight rules as KQL against `AzureActivity`, `SigninLogs` and
`AuditLogs` for a tenant where Defender and Sentinel are the destination. The
mapping is deliberate: one control objective, two clouds, so a reviewer can see
that the transferable skill is the objective and not the console.

## What this layer does not do

No automatic response. Every rule here pages a human, and that is a choice: an
automatic "revoke the role" action on rule 02 will eventually revoke the wrong
role during an incident at 03:00. The runbooks in
`cloud/incident-runbooks.md` are the manual response, written to be followed
under pressure.
