# Incident runbooks

Written to be read at 03:00 by someone who did not build the system. Each
runbook starts from a detection, ends with a written record, and says which
evidence to collect *before* changing anything, because the first thing a
responder does is usually the thing that destroys the timeline.

Common rule: **do not stop the trail, do not delete the role, do not rotate the
key** until you have captured the current state. Removing the attacker's access
also removes the evidence of what they did with it.

---

## RB-01 — Root console login

**Detect:** `01_root_console_login` returns a row.

**Assess (5 minutes)**
1. Was there a change request? Root is used for a small number of account
   operations; if the answer is not "yes, ticket ABC-123", treat as hostile.
2. Pull the source IP and user agent. Compare against the last 90 days.
3. Check `additionaldata.MFAUsed`. `No` makes this an active compromise.

**Contain**
- Rotate the root password and both root access keys from a known-clean device.
- Enable hardware MFA if it is not already on.
- Do **not** delete the trail or the evidence bucket.

**Eradicate / recover**
- Enumerate what root did for the session window: `02`, `04`, `05`, `06`, `07`
  against the same `sourceipaddress`.
- Revoke any access key created in the window; re-run the Terraform plan to
  confirm the account matches `cloud/terraform/hardened`.

**Close**
- Timeline in the incident ticket, one line per event id.
- If root was used legitimately: fix the process that made it necessary. A
  runbook that ends with "no action" is how the second incident starts.

---

## RB-02 — IAM policy widened

**Detect:** `02_iam_policy_widened` for an actor that is not the Terraform
pipeline role.

**Assess**
1. Which role, which policy, what does the new document allow? The CloudTrail
   `requestParameters` carries the policy document for `PutRolePolicy`.
2. Is the actor a human? Compare the ARN to the pipeline role.

**Contain**
- Revert the policy from the last known-good Terraform state
  (`terraform apply` of `cloud/terraform/hardened`), rather than editing by hand.
- Revoke sessions for the affected role: revert the policy, then
  `aws iam update-assume-role-policy` or the `RevokeSession` API.

**Investigate**
- What did the widened role *do*? Filter CloudTrail on the role ARN for the
  window between the widening and the revert.

**Close**
- If the widening came from a legitimate emergency change: turn it into code,
  with a review, before the next one.

---

## RB-03 — Database port opened to the world

**Detect:** `03_database_port_opened_to_world`, or `CKV_AWS_9001` failing in CI.

**Assess**
1. `sg-…` id, port, and the CIDR from the query output. A `::/0` on 3389 is a
   ransomware precursor, not a mistake.
2. Query VPC flow logs for accepted connections to 1433 from outside
   `10.20.0.0/16` in the last 24 hours. This is the question that decides the
   severity.

**Contain**
- Revoke the rule immediately — this is the one case where speed beats
  evidence, because the exposure is ongoing.
- Snapshot the instance before changing anything else if flow logs show
  accepted external connections.

**Eradicate**
- Rotate the database master password (RDS-managed secret rotation).
- Review SQL Server logins for new principals created in the window. The
  database side of this repository is the tool for that: `automation/powershell`
  and the `P-04` privileged-access scripts.

**Close**
- Confirm the Terraform plan is clean and the CI gate would have blocked the
  change. If it would not have, the gap is in the policy, not the person.

---

## RB-04 — Evidence bucket exposed or deleted from

**Detect:** `05_public_storage_exposure`, or an unexpected `s3:DeleteObject` on
the evidence prefix.

**Assess**
1. Was the ACL public, or the public access block removed first? The order
   tells you intent.
2. Object lock with COMPLIANCE mode means deletions should have failed. A
   successful delete means someone changed the retention — check
   `PutObjectLockConfiguration`.

**Contain**
- Restore the public access block and the bucket policy from Terraform.
- If data was readable: this is a notifiable breach question. Escalate to
  whoever owns that decision; it is not the responder's call.

**Recover**
- Rebuild the inventory from `tools/audit/build_inventory.py --refresh` and
  confirm the published figures still match the captured snapshot. The site's
  snapshot policy exists for exactly this drill.

---

## RB-05 — Key disabled or scheduled for deletion

**Detect:** `07_key_destruction`.

**Assess**
1. `pendingWindowInDays`. A 7-day window leaves almost no room; a 30-day window
   leaves plenty.
2. Is the key the one backing the database (`alias/afs-core-data`)?

**Contain**
- `aws kms cancel-key-deletion --key-id <id>` — this is reversible and safe to
  do first.
- `aws kms enable-key` if it was disabled.
- Only then investigate who did it.

**Recover**
- If the window has passed, the data is gone. Prove what survived by restoring
  from the most recent backup that is *not* under that key and comparing row
  counts with `automation/powershell` restore drills. That comparison is the
  only honest statement of loss.

**Close**
- Add the actor to the allow-list only if they had a documented reason. The
  default should be that no human schedules key deletion outside the runbook.

---

## What is missing from these runbooks

- No paging integration (PagerDuty/Opsgenie). The detection output is a query
  result; wiring it to a phone is an account-level decision.
- No legal-hold procedure. Breach notification timing depends on jurisdiction
  and is deliberately left to the owner.
- No tabletop exercise recorded. A runbook that has never been walked through is
  a document, not a capability — the next step is a two-hour tabletop using
  RB-03, which is the highest-impact scenario in this estate.
