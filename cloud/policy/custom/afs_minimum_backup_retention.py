"""CKV_AWS_9002 -- every database must keep at least 35 days of backups.

House rule. The 9001+ ID range is reserved for organisation-specific checks.

This is the policy half of the recovery work in this repository. The PowerShell
drills restore to a point in time and then compare row counts; that claim is
only true while the retention window exists. If someone sets
`backup_retention_period = 0` in a pull request, the drill silently stops being
able to do what the README says it does.

Making it a check turns a README promise into something CI enforces.

Runs under: checkov -d <dir> --external-checks-dir cloud/policy/custom
"""

from checkov.common.models.enums import CheckCategories, CheckResult
from checkov.terraform.checks.resource.base_resource_check import BaseResourceCheck

MINIMUM_RETENTION_DAYS = 35


class MinimumBackupRetention(BaseResourceCheck):
    def __init__(self):
        super().__init__(
            name=f"Ensure database backup retention is at least {MINIMUM_RETENTION_DAYS} days",
            id="CKV_AWS_9002",
            categories=[CheckCategories.BACKUP_AND_RECOVERY],
            supported_resources=["aws_db_instance", "aws_rds_cluster"],
        )

    def scan_resource_conf(self, conf):
        raw = conf.get("backup_retention_period")
        if isinstance(raw, list):
            raw = raw[0] if raw else None

        if raw is None:
            # The attribute is absent: RDS defaults to 1 day, which fails.
            return CheckResult.FAILED

        try:
            retention = int(raw)
        except (TypeError, ValueError):
            # Unresolved variable or interpolation: fail closed rather than
            # guess. A gate that passes when it cannot read the value is not a
            # gate.
            return CheckResult.FAILED

        if retention < MINIMUM_RETENTION_DAYS:
            return CheckResult.FAILED

        return CheckResult.PASSED


check = MinimumBackupRetention()
