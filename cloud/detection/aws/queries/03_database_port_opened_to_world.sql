-- rule:        database-port-opened-to-world
-- detects:     a security group rule that allows 0.0.0.0/0 or ::/0 to reach
--              the SQL Server listener (1433) or an admin port
-- why:         This is the exact finding the insecure baseline in
--              cloud/terraform/insecure/main.tf creates, and the one
--              CKV_AWS_9001 blocks before it merges. The detection covers the
--              console and CLI path that CI cannot see -- someone widening a
--              rule by hand at 02:00 because an integration test was failing.
-- mitre:       T1562.004 Impair Defenses: Disable or Modify System Firewall
-- tuning:      The requestparameters shape differs between
--              AuthorizeSecurityGroupIngress (ipPermissions) and
--              ModifySecurityGroupRules. The LIKE is the portable half; the
--              json_extract is the precise half. Run both and reconcile.
-- returns:     one row per rule change that mentions a world-open CIDR

SELECT
    eventid,
    eventtime,
    eventname,
    sourceipaddress,
    "useridentity.arn" AS actor,
    json_extract_scalar(requestparameters, '$.groupId')                                AS security_group_id,
    json_extract_scalar(requestparameters, '$.ipPermissions.items[0].fromPort')        AS from_port,
    json_extract_scalar(requestparameters, '$.ipPermissions.items[0].toPort')          AS to_port,
    json_extract_scalar(requestparameters, '$.ipPermissions.items[0].ipRanges.items[0].cidrIp') AS cidr
FROM cloudtrail_logs
WHERE eventname IN (
        'AuthorizeSecurityGroupIngress',
        'ModifySecurityGroupRules',
        'AuthorizeSecurityGroupEgress',
        'RevokeSecurityGroupIngress'
      )
  AND errorcode IS NULL
  AND (
        json_extract_scalar(requestparameters, '$.ipPermissions.items[0].ipRanges.items[0].cidrIp') IN ('0.0.0.0/0', '::/0')
     OR json_extract_scalar(requestparameters, '$.ipPermissions.items[0].ipv6Ranges.items[0].cidrIpv6') IN ('0.0.0.0/0', '::/0')
     OR lower(requestparameters) LIKE '%0.0.0.0/0%'
     OR lower(requestparameters) LIKE '%::/0%'
      )
ORDER BY eventtime DESC;
