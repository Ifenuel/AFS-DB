-- rule:        root-console-login
-- detects:     any successful console sign-in by the AWS account root user
-- why:         root has no permission boundary and no MFA policy you can
--              enforce from IAM. Every cloud incident review asks "was root
--              used, and from where" first. There is no legitimate daily use.
-- mitre:       T1078.004 Valid Accounts: Cloud Accounts
-- tuning:      None. Do not suppress this rule; fix the account instead.
-- returns:     one row per root sign-in
-- run:         Athena over the AFS CloudTrail table (see cloud/detection/README.md)

SELECT
    eventid,
    eventtime,
    sourceipaddress,
    useragent,
    json_extract_scalar(responseelements, '$.ConsoleLogin') AS outcome,
    json_extract_scalar(additionaldata, '$.MFAUsed')         AS mfa_used
FROM cloudtrail_logs
WHERE "useridentity.type" = 'Root'
  AND eventname = 'ConsoleLogin'
  AND json_extract_scalar(responseelements, '$.ConsoleLogin') = 'Success'
  AND errorcode IS NULL
ORDER BY eventtime DESC;
