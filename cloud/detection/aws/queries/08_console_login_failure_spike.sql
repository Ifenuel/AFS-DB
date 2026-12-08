-- rule:        console-login-failure-spike
-- detects:     one source address failing console sign-in ten or more times
--              within a day
-- why:         Credential stuffing against cloud consoles is constant and
--              mostly uninteresting until it succeeds. Counting per source
--              address rather than per account separates a single person
--              mistyping a password from a script working through a list.
-- mitre:       T1110.004 Brute Force: Credential Stuffing
-- tuning:      Ten is low on purpose for a 20-person bank. Raise it, do not
--              remove it, and never suppress a source address permanently.
--              Run per day partition:
--                WHERE date_trunc('day', from_iso8601_timestamp(eventtime)) = DATE '2026-12-08'
-- returns:     one row per source address over the threshold

SELECT
    sourceipaddress,
    count(*)                                   AS failed_attempts,
    count(DISTINCT "useridentity.arn")         AS distinct_principals,
    min(eventtime)                             AS first_seen,
    max(eventtime)                             AS last_seen
FROM cloudtrail_logs
WHERE eventname = 'ConsoleLogin'
  AND json_extract_scalar(responseelements, '$.ConsoleLogin') = 'Failure'
GROUP BY sourceipaddress
HAVING count(*) >= 10
ORDER BY failed_attempts DESC;
