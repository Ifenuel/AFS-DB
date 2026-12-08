"""CKV_AWS_9001 -- the database port must never be open to the internet.

House rule. Checkov reserves the 9001+ range for checks an organisation writes
for itself, which is why the ID is not AFS_CKV_001: checkov silently drops
custom IDs that do not look like CKV_*.

Checkov's built-in SSH and RDP rules cover 22 and 3389. This bank has a third
door: 1433, the SQL Server listener the whole platform depends on. That rule is
ours, because the risk is ours -- a wide-open 1433 is how a core banking
database ends up on a ransomware broker's list.

Runs under: checkov -d <dir> --external-checks-dir cloud/policy/custom
"""

from checkov.common.models.enums import CheckCategories, CheckResult
from checkov.terraform.checks.resource.base_resource_check import BaseResourceCheck

# Ports that must never accept traffic from 0.0.0.0/0 or ::/0.
ADMIN_PORTS = {22, 3389, 1433, 3306, 5432, 27017, 9200}


class NoWorldOpenDatabasePort(BaseResourceCheck):
    def __init__(self):
        super().__init__(
            name="Ensure database and administration ports are not open to the internet",
            id="CKV_AWS_9001",
            categories=[CheckCategories.NETWORKING],
            supported_resources=["aws_security_group"],
        )

    def scan_resource_conf(self, conf):
        rules = conf.get("ingress")
        if not rules:
            return CheckResult.PASSED

        # Checkov hands back every ingress block as a list of dicts, each value
        # itself a list, because Terraform attributes are repeatable.
        for rule in rules:
            if not isinstance(rule, dict):
                continue

            worlds = []
            for key in ("cidr_blocks", "ipv6_cidr_blocks"):
                values = rule.get(key) or []
                if isinstance(values, list):
                    for value in values:
                        if isinstance(value, list):
                            worlds.extend(value)
                        elif isinstance(value, str):
                            worlds.append(value)

            if not any(str(cidr) in ("0.0.0.0/0", "::/0") for cidr in worlds):
                continue

            from_port = _first(rule.get("from_port"))
            to_port = _first(rule.get("to_port"))
            if from_port is None or to_port is None:
                continue

            try:
                low, high = int(from_port), int(to_port)
            except (TypeError, ValueError):
                continue

            if low == 0 and high == 0:
                # protocol -1 "all traffic" is caught by Checkov's own rules.
                continue

            if any(low <= port <= high for port in ADMIN_PORTS):
                return CheckResult.FAILED

        return CheckResult.PASSED


def _first(value):
    if isinstance(value, list):
        return value[0] if value else None
    return value


check = NoWorldOpenDatabasePort()
