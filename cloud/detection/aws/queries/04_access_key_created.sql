-- rule:        long-lived-access-key-created
-- detects:     creation of a permanent IAM access key
-- why:         The hardened build has no IAM users at all; humans use SSO with
--              MFA and workloads assume roles. Any CreateAccessKey event in
--              this account is therefore either a policy regression or an
--              attacker building a durable credential that survives a session
--              revocation. Both are worth waking someone for.
-- mitre:       T1098.001 Additional Cloud Credentials
-- tuning:      If a future integration genuinely needs a key, allow-list the
--              exact role and require a documented exception with an expiry
--              date, not a permanent silence.
-- returns:     one row per key created, with the key id that must be revoked

SELECT
    eventid,
    eventtime,
    sourceipaddress,
    "useridentity.arn"                                      AS actor,
    json_extract_scalar(requestparameters, '$.userName')    AS target_user,
    json_extract_scalar(responseelements, '$.accessKey.accessKeyId') AS new_access_key_id,
    json_extract_scalar(responseelements, '$.accessKey.status')      AS key_status
FROM cloudtrail_logs
WHERE eventname = 'CreateAccessKey'
  AND errorcode IS NULL
ORDER BY eventtime DESC;
