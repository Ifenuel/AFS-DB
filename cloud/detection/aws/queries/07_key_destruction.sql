-- rule:        key-disabled-or-destroyed
-- detects:     a KMS key disabled, scheduled for deletion, or given a policy
--              that lets anyone use it
-- why:         A scheduled key deletion is the quietest destructive act in AWS:
--              it succeeds 7 to 30 days later, long after the incident channel
--              has gone quiet, and it takes every encrypted backup with it,
--              including the ones the restore drills depend on. This is the
--              cloud form of the ransomware question AFS-DB already asks about
--              backups.
-- mitre:       T1485 Data Destruction, T1565.001 Stored Data Manipulation
-- tuning:      None for ScheduleKeyDeletion. Rotation events are expected and
--              are excluded by name.
-- returns:     one row per key with the deletion window

SELECT
    eventid,
    eventtime,
    eventname,
    sourceipaddress,
    "useridentity.arn" AS actor,
    json_extract_scalar(requestparameters, '$.keyId')                    AS key_id,
    json_extract_scalar(requestparameters, '$.pendingWindowInDays')      AS pending_window_days,
    json_extract_scalar(requestparameters, '$.policy')                   AS new_policy
FROM cloudtrail_logs
WHERE eventname IN (
        'DisableKey',
        'ScheduleKeyDeletion',
        'CancelKeyDeletion',
        'PutKeyPolicy'
      )
  AND errorcode IS NULL
  AND eventname NOT IN ('RotateKey', 'EnableKeyRotation')
ORDER BY eventtime DESC;
