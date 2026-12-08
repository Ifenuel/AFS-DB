# Threat model: payments and ledger, in the cloud

Scope: the payments service from the customer's request to the ledger commit in
CoreBanking, including the cloud control plane that can change how that path
works. Out of scope: the mobile app binary, the card network, and the human
branch staff.

Method: what can cross a boundary, and what does it cost. STRIDE is the
checklist, not the point — the point is that every threat below names a control
that exists in this repository, or says plainly that the control does not exist
yet.

---

## 1. Where the boundaries are

```
   Customer app                Payment service                  Data tier
 ┌───────────────┐        ┌──────────────────────┐        ┌──────────────────┐
 │  Unauthenticated │──▶│ Boundary A: internet  │        │ Boundary C: VPC  │
 │  internet      │        │ → API (WAF, TLS)     │        │ → DB (SG, subnet)│
 └───────────────┘        └──────────┬───────────┘        └────────┬─────────┘
                                     │                             │
                          ┌──────────▼───────────┐        ┌────────▼─────────┐
                          │ Boundary B: service  │        │ Boundary D:      │
                          │ → cloud control plane│        │ data → evidence  │
                          │ (IAM role, no keys)  │        │ (KMS, object lock)│
                          └──────────────────────┘        └──────────────────┘
```

A: the customer. B: the workload to AWS. C: the application to the database.
D: the database and the record of what happened to it.

Boundary D is the one this repository is really about. Every other security
programme assumes it holds; if the audit trail can be edited, none of the other
boundaries can be investigated afterwards.

---

## 2. STRIDE pass

| # | Threat | Boundary | How it happens here | Control in this repo | Residual |
|---|---|---|---|---|---|
| T1 | **Spoofing** — stolen console credentials | A/B | Credential stuffing; no MFA; long-lived access key | No IAM users, no access keys; SSO + MFA required; rule `08_console_login_failure_spike` | Medium: MFA push fatigue is not addressed |
| T2 | **Tampering** — policy widened to admin | B | Attacker in a role attaches `AdministratorAccess` | Least-privilege policy (four statements, named ARNs); rule `02_iam_policy_widened`; checkov gate on wildcards | Low |
| T3 | **Repudiation** — "the ledger wrote that, not me" | D | Shared SQL login; audit log editable | Procedure-scoped login, ledger writes attributed to caller (L-04); multi-region validated trail, object-lock evidence | Low |
| T4 | **Information disclosure** — evidence bucket public | D | `acl = public-read` (see `cloud/terraform/insecure`) | Public access block, TLS-only bucket policy, KMS; rule `05_public_storage_exposure` | Low |
| T5 | **Denial of service** — key destroyed, backups gone | D | `ScheduleKeyDeletion` with a short window, discovered too late | 30-day deletion window, 35-day backup retention, deletion protection; rule `07_key_destruction`; restore drills | Medium: single account, no replica |
| T6 | **Elevation of privilege** — DB reachable from the internet | C | Open 1433 on 0.0.0.0/0 | Private subnets, no internet gateway, SG-to-SG only; `CKV_AWS_9001`; rule `03_database_port_opened_to_world` | Low |

### Threats deliberately not modelled

- **Supply chain** (a poisoned base image). The scan exists
  (`cloud/vulnerability-management.md`) but provenance and signing do not.
  Naming the gap is more honest than a `cosign` line in a document nobody runs.
- **Insider with root**. Root can do anything. The only controls are
  organisational: hardware MFA, break-glass procedure, and the root-login rule
  that guarantees it is never quiet.
- **Physical and network-layer attacks.** Out of scope for a cloud control
  plane review.

---

## 3. Risk register

Scored 1–5 (likelihood × impact). This is the artefact an auditor asks for; a
threat model without one is a diagram.

| ID | Risk | L | I | Score | Treatment | Owner | Review |
|---|---|---|---|---|---|---|---|
| R-01 | Public evidence bucket leaks customer data | 2 | 5 | 10 | Public access block + bucket policy + detection `05` | Platform | 2027-03 |
| R-02 | Over-permissive role used to escalate | 3 | 4 | 12 | Least privilege + `CKV_AWS_9001`-class gate + detection `02` | Cloud | 2027-03 |
| R-03 | Database exposed to internet | 2 | 5 | 10 | Private subnets only + detection `03` | Cloud | 2027-03 |
| R-04 | Audit trail deleted after an incident | 2 | 5 | 10 | Object lock, validation, dual destination, detection `06` | Security | 2027-03 |
| R-05 | Key deletion destroys encrypted backups | 1 | 5 | 5 | 30-day window, deletion protection, detection `07` | Platform | 2027-06 |
| R-06 | Single-region loss (no replica, no cross-region) | 2 | 4 | 8 | **Accepted**; the exception in `cloud/policy/checkov.yaml` and here. Cost of a second account exceeds the lab's value | Owner | 2027-06 |
| R-07 | Detection rules rot silently | 3 | 3 | 9 | `cloud/detection/tests/test_detections.py` in CI on every push | Security | every PR |

R-06 and R-07 are the two entries worth reading. One is a risk accepted with a
reason; the other is a risk *removed* by making the rules executable. A register
where everything is "mitigated" is a register nobody wrote honestly.

---

## 4. How this connects to the database work

The STRIDE rows above land on artefacts that already existed:

- T3 is the audit-log and caller-attribution work in `P-04`.
- T5 is the backup and point-in-time restore drills in `automation/powershell`.
- T2 is the least-privilege login in `L-04`.

The cloud layer did not replace those controls; it added the plane above them
where the same objectives are enforced by API rather than by script. That is
what a cloud security engineer is paid to do: keep the objective, change the
mechanism, and prove the change with evidence.
