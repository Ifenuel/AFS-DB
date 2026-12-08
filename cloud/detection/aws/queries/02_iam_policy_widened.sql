-- rule:        iam-policy-widened
-- detects:     creation, attachment or rewrite of an IAM policy, role or user
-- why:         This is the persistence step in almost every cloud breach:
--              an attacker who lands in a role attaches AdministratorAccess
--              and stops needing the original entry point. AFS-DB's
--              least-privilege work (L-04) is only durable if widening the
--              policy is loud.
-- mitre:       T1098 Account Manipulation, T1078.004
-- tuning:      Expected noise from terraform apply. Correlate with
--              useridentity.arn: a pipeline role widening a policy at 03:00 is
--              a change; a human widening it at 03:00 is an incident.
-- returns:     one row per policy mutation

SELECT
    eventid,
    eventtime,
    eventname,
    sourceipaddress,
    "useridentity.arn"                       AS actor,
    json_extract_scalar(requestparameters, '$.policyName')   AS policy_name,
    json_extract_scalar(requestparameters, '$.roleName')     AS role_name,
    json_extract_scalar(requestparameters, '$.userName')     AS user_name,
    json_extract_scalar(requestparameters, '$.policyArn')    AS policy_arn
FROM cloudtrail_logs
WHERE eventname IN (
        'PutUserPolicy', 'PutRolePolicy', 'PutGroupPolicy',
        'AttachUserPolicy', 'AttachRolePolicy', 'AttachGroupPolicy',
        'CreatePolicy', 'CreatePolicyVersion', 'SetDefaultPolicyVersion',
        'UpdateAssumeRolePolicy'
      )
  AND errorcode IS NULL
ORDER BY eventtime DESC;
