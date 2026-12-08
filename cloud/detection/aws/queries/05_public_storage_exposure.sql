-- rule:        public-storage-exposure
-- detects:     an S3 bucket made readable by the world, or the guard rails
--              that prevent it being removed
-- why:         The insecure baseline grants public-read on the audit bucket.
--              Public buckets are the most common cloud data-leak cause because
--              they are usually created by a legitimate "just share this one
--              file" request and forgotten. Deleting the public access block
--              first is what an attacker does before exfiltrating.
-- mitre:       T1530 Data from Cloud Storage
-- tuning:      Static-site buckets are the legitimate case. Allow-list them by
--              bucket name, not by suppressing the rule.
-- returns:     one row per ACL, policy or block change worth reading

SELECT
    eventid,
    eventtime,
    eventname,
    sourceipaddress,
    "useridentity.arn" AS actor,
    json_extract_scalar(requestparameters, '$.bucketName')          AS bucket_name,
    json_extract_scalar(requestparameters, '$.accessControlPolicy')  AS acl
FROM cloudtrail_logs
WHERE eventname IN (
        'PutBucketAcl',
        'PutBucketPolicy',
        'DeleteBucketPolicy',
        'PutPublicAccessBlock',
        'DeletePublicAccessBlock',
        'PutBucketWebsite'
      )
  AND errorcode IS NULL
  AND (
        lower(requestparameters) LIKE '%allusers%'
     OR lower(requestparameters) LIKE '%authenticatedusers%'
     OR eventname IN ('DeletePublicAccessBlock', 'PutBucketWebsite')
      )
ORDER BY eventtime DESC;
