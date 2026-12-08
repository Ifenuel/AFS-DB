-- rule:        audit-trail-tampering
-- detects:     CloudTrail stopped, deleted, re-scoped or redirected
-- why:         Deleting the account's own log trail is the last step before an
--              attacker works undisturbed. AFS-DB's whole premise is evidence a
--              reviewer can trust, so a trail change is not a config change, it
--              is an integrity event. The hardened build also ships the trail
--              to a second destination (CloudWatch) precisely so that deleting
--              the S3 path does not remove the record.
-- mitre:       T1562.008 Impair Defenses: Disable Cloud Logs
-- tuning:      Infrastructure changes made by the terraform pipeline are
--              expected. Carry the pipeline role ARN in an allow-list and alert
--              on every other actor.
-- returns:     one row per trail mutation

SELECT
    eventid,
    eventtime,
    eventname,
    sourceipaddress,
    "useridentity.arn" AS actor,
    json_extract_scalar(requestparameters, '$.name')        AS trail_name,
    json_extract_scalar(requestparameters, '$.trailName')   AS trail_name_alt
FROM cloudtrail_logs
WHERE eventname IN (
        'StopLogging',
        'DeleteTrail',
        'UpdateTrail',
        'PutEventSelectors',
        'PutInsightSelectors'
      )
  AND errorcode IS NULL
ORDER BY eventtime DESC;
