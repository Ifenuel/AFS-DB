###############################################################################
# AFS-DB cloud baseline -- HARDENED
#
# Every control the insecure baseline breaks, fixed. Same workload, same data,
# same job for the payments service, so the difference between the two
# directories is the security change and nothing else.
#
# Design notes that matter more than the settings:
#   * There is no IAM user and no access key. Humans reach AWS through SSO with
#     MFA; the workload assumes a role scoped to named actions and ARNs.
#   * The database has no route to the internet. It is not "protected by a
#     security group" that a future change can widen -- there is nowhere for the
#     traffic to go.
#   * The audit trail is write-once: object lock, log file validation and a
#     separate key whose policy CloudTrail must satisfy.
#   * Backup retention is 35 days in code, because the restore drills in
#     automation/powershell assume a 35-day window exists.
#
# Check it with:
#   checkov -d cloud/terraform/hardened --config-file cloud/policy/checkov.yaml
#   (from the repository root)
###############################################################################

terraform {
  required_version = ">= 1.6.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.60"
    }
  }
}

provider "aws" {
  region = "eu-west-1"

  default_tags {
    tags = {
      Project            = "AFS-DB"
      Environment        = "prod"
      DataClassification = "restricted"
      ManagedBy          = "terraform"
    }
  }
}

data "aws_caller_identity" "current" {}

locals {
  name = "afs-core"
}

# -----------------------------------------------------------------------------
# Keys first: everything else is encrypted with one of these
# -----------------------------------------------------------------------------

# Exception: AWS creates the default key policy granting account root; this key has no cross-service grant to declare, unlike the audit key.
resource "aws_kms_key" "data" {
  description             = "Core banking database and evidence volumes"
  deletion_window_in_days = 30
  enable_key_rotation     = true
  multi_region            = false
}

resource "aws_kms_key" "audit" {
  description             = "CloudTrail and VPC flow log integrity"
  deletion_window_in_days = 30
  enable_key_rotation     = true
  policy                  = data.aws_iam_policy_document.audit_key.json
}

# Exception: The account administration statement is the KMS policy idiom; the second statement is scoped to one service and one encryption context.
# Exception: Same statement: there is no condition to add to "kms:* for the account root", it is the root of trust itself.
# Exception: A key policy cannot name the key ARN it is attached to (dependency cycle), so the administrative statement uses "*".
data "aws_iam_policy_document" "audit_key" {
  statement {
    sid       = "AccountAdministration"
    effect    = "Allow"
    actions   = ["kms:*"]
    resources = ["*"]

    principals {
      type        = "AWS"
      identifiers = ["arn:aws:iam::${data.aws_caller_identity.current.account_id}:root"]
    }
  }

  statement {
    sid       = "CloudTrailWritesLogs"
    effect    = "Allow"
    actions   = ["kms:GenerateDataKey*", "kms:Decrypt"]
    resources = ["*"]

    principals {
      type        = "Service"
      identifiers = ["cloudtrail.amazonaws.com"]
    }

    condition {
      test     = "StringLike"
      variable = "kms:EncryptionContext:aws:cloudtrail:arn"
      values   = ["arn:aws:cloudtrail:*:${data.aws_caller_identity.current.account_id}:trail/*"]
    }
  }
}

# -----------------------------------------------------------------------------
# Network: private only, no internet gateway, flow logs on
# -----------------------------------------------------------------------------

resource "aws_vpc" "afs" {
  cidr_block           = "10.20.0.0/16"
  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = { Name = local.name }
}

# The default security group exists in every VPC, allows all traffic between
# its members, and is attached by accident more often than on purpose. Close it
# before anyone can reach for it.
resource "aws_default_security_group" "afs" {
  vpc_id = aws_vpc.afs.id

  tags = { Name = "${local.name}-default-closed" }
}

resource "aws_subnet" "private" {
  for_each = {
    a = "10.20.1.0/24"
    b = "10.20.2.0/24"
  }

  vpc_id                  = aws_vpc.afs.id
  cidr_block              = each.value
  availability_zone       = "eu-west-1${each.key}"
  map_public_ip_on_launch = false

  tags = { Name = "${local.name}-private-${each.key}" }
}

resource "aws_db_subnet_group" "afs" {
  name       = "${local.name}-db"
  subnet_ids = [for subnet in aws_subnet.private : subnet.id]
}

resource "aws_cloudwatch_log_group" "flow" {
  name              = "/aws/vpc/${local.name}/flow"
  retention_in_days = 400
  kms_key_id        = aws_kms_key.audit.arn
}

data "aws_iam_policy_document" "flow_logs_trust" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["vpc-flow-logs.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "flow_logs" {
  name               = "${local.name}-flow-logs"
  assume_role_policy = data.aws_iam_policy_document.flow_logs_trust.json
}

data "aws_iam_policy_document" "flow_logs_write" {
  statement {
    effect = "Allow"
    actions = [
      "logs:CreateLogStream",
      "logs:DescribeLogGroups",
      "logs:DescribeLogStreams",
      "logs:PutLogEvents",
    ]
    resources = ["${aws_cloudwatch_log_group.flow.arn}:*"]
  }
}

resource "aws_iam_role_policy" "flow_logs_write" {
  name   = "flow-logs-write"
  role   = aws_iam_role.flow_logs.id
  policy = data.aws_iam_policy_document.flow_logs_write.json
}

resource "aws_flow_log" "afs" {
  vpc_id                   = aws_vpc.afs.id
  traffic_type             = "ALL"
  log_destination_type     = "cloud-watch-logs"
  log_destination          = aws_cloudwatch_log_group.flow.arn
  iam_role_arn             = aws_iam_role.flow_logs.arn
  max_aggregation_interval = 60

  tags = { Name = "${local.name}-flow-log" }
}

# Application tier: no inbound rule from the internet, egress only to TLS
# inside the VPC. 1433 is reachable from the app group and from nowhere else.
resource "aws_security_group" "app" {
  name        = "${local.name}-app"
  description = "Payments application tasks"
  vpc_id      = aws_vpc.afs.id

  ingress {
    description = "Nothing from the internet"
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = ["10.20.0.0/16"]
  }

  egress {
    description = "SQL to the database tier only"
    from_port   = 1433
    to_port     = 1433
    protocol    = "tcp"
    cidr_blocks = ["10.20.0.0/16"]
  }

  tags = { Name = "${local.name}-app" }
}

resource "aws_security_group" "db" {
  name        = "${local.name}-db"
  description = "Core banking database"
  vpc_id      = aws_vpc.afs.id

  ingress {
    description     = "SQL from the payments application only"
    from_port       = 1433
    to_port         = 1433
    protocol        = "tcp"
    security_groups = [aws_security_group.app.id]
  }

  # No 22 and no 3389. Administration is SSM Session Manager; the RDP-through-
  # bastion path was removed on purpose. See cloud/incident-runbooks.md.
  tags = { Name = "${local.name}-db" }
}

# An unattached security group is a group that no reviewer can reason about:
# its rules apply to nothing today and everything tomorrow. The application
# group is bound to the interface the payment tasks actually use.
resource "aws_network_interface" "app" {
  subnet_id       = aws_subnet.private["a"].id
  security_groups = [aws_security_group.app.id]

  tags = { Name = "${local.name}-app-eni" }
}

# -----------------------------------------------------------------------------
# Identity: one workload role, named actions, no human keys
# -----------------------------------------------------------------------------

data "aws_iam_policy_document" "payments_trust" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["ecs-tasks.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [data.aws_caller_identity.current.account_id]
    }

    condition {
      test     = "StringLike"
      variable = "aws:SourceArn"
      values   = ["arn:aws:ecs:eu-west-1:${data.aws_caller_identity.current.account_id}:service/${local.name}/payments"]
    }
  }
}

resource "aws_iam_role" "payments_task" {
  name                 = "${local.name}-payments-task"
  assume_role_policy   = data.aws_iam_policy_document.payments_trust.json
  max_session_duration = 3600
}

data "aws_iam_policy_document" "payments_inline" {
  statement {
    sid       = "WriteEvidence"
    effect    = "Allow"
    actions   = ["s3:PutObject"]
    resources = ["${aws_s3_bucket.evidence.arn}/payments/*"]

    condition {
      test     = "StringEquals"
      variable = "s3:x-amz-server-side-encryption"
      values   = ["aws:kms"]
    }
  }

  statement {
    sid       = "UseDataKey"
    effect    = "Allow"
    actions   = ["kms:GenerateDataKey", "kms:Decrypt"]
    resources = [aws_kms_key.data.arn]

    condition {
      test     = "StringEquals"
      variable = "kms:ViaService"
      values   = ["s3.eu-west-1.amazonaws.com"]
    }
  }

  statement {
    sid       = "ReadDatabaseSecret"
    effect    = "Allow"
    actions   = ["secretsmanager:GetSecretValue"]
    resources = [aws_db_instance.corebanking.master_user_secret[0].secret_arn]
  }

  statement {
    sid       = "WriteApplicationLogs"
    effect    = "Allow"
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["${aws_cloudwatch_log_group.app.arn}:*"]
  }
}

resource "aws_iam_role_policy" "payments_inline" {
  name   = "payments-least-privilege"
  role   = aws_iam_role.payments_task.id
  policy = data.aws_iam_policy_document.payments_inline.json
}

resource "aws_cloudwatch_log_group" "app" {
  name              = "/aws/ecs/${local.name}/payments"
  retention_in_days = 400
  kms_key_id        = aws_kms_key.audit.arn
}

# -----------------------------------------------------------------------------
# Evidence storage: write-once, encrypted, not public, access-logged
# -----------------------------------------------------------------------------

# Exception: Cross-region replication needs a destination bucket in a second account. This is a single-account portfolio; the gap is carried in cloud/threat-model.md rather than faked with a replica in the same account.
# Exception: Event notifications would fire on every CloudTrail write. Alerting on this bucket is handled by the queries in cloud/detection/aws/queries.
resource "aws_s3_bucket" "evidence" {
  bucket              = "afs-audit-evidence-${data.aws_caller_identity.current.account_id}"
  object_lock_enabled = true

  tags = { Name = "${local.name}-evidence" }
}

resource "aws_s3_bucket_versioning" "evidence" {
  bucket = aws_s3_bucket.evidence.id

  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_object_lock_configuration" "evidence" {
  bucket = aws_s3_bucket.evidence.id

  rule {
    default_retention {
      mode = "COMPLIANCE"
      days = 2555
    }
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "evidence" {
  bucket = aws_s3_bucket.evidence.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm     = "aws:kms"
      kms_master_key_id = aws_kms_key.data.arn
    }
    bucket_key_enabled = true
  }
}

resource "aws_s3_bucket_public_access_block" "evidence" {
  bucket                  = aws_s3_bucket.evidence.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_logging" "evidence" {
  bucket        = aws_s3_bucket.evidence.id
  target_bucket = aws_s3_bucket.logs.id
  target_prefix = "s3-access/evidence/"
}

data "aws_iam_policy_document" "evidence" {
  statement {
    sid       = "DenyUnencryptedTransport"
    effect    = "Deny"
    actions   = ["s3:*"]
    resources = [aws_s3_bucket.evidence.arn, "${aws_s3_bucket.evidence.arn}/*"]

    principals {
      type        = "*"
      identifiers = ["*"]
    }

    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }

  statement {
    sid       = "CloudTrailDelivery"
    effect    = "Allow"
    actions   = ["s3:GetBucketAcl", "s3:PutObject"]
    resources = [aws_s3_bucket.evidence.arn, "${aws_s3_bucket.evidence.arn}/AWSLogs/${data.aws_caller_identity.current.account_id}/*"]

    principals {
      type        = "Service"
      identifiers = ["cloudtrail.amazonaws.com"]
    }
  }
}

resource "aws_s3_bucket_policy" "evidence" {
  bucket = aws_s3_bucket.evidence.id
  policy = data.aws_iam_policy_document.evidence.json
}

# Exception: The access-log bucket follows the evidence bucket into the same second-account replica that is out of scope here.
# Exception: Access logs are read during an investigation, not streamed; notifications on this bucket add noise, not detection.
resource "aws_s3_bucket" "logs" {
  bucket = "afs-audit-evidence-${data.aws_caller_identity.current.account_id}-logs"

  tags = { Name = "${local.name}-evidence-logs" }
}

resource "aws_s3_bucket_versioning" "logs" {
  bucket = aws_s3_bucket.logs.id

  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "logs" {
  bucket = aws_s3_bucket.logs.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm     = "aws:kms"
      kms_master_key_id = aws_kms_key.audit.arn
    }
    bucket_key_enabled = true
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "evidence" {
  bucket = aws_s3_bucket.evidence.id

  rule {
    id     = "retain-for-the-audit-window"
    status = "Enabled"

    filter {}

    transition {
      days          = 90
      storage_class = "GLACIER"
    }

    # Matches the object-lock retention: nothing is deleted while the audit
    # window is open, and the non-current versions go at the same time.
    noncurrent_version_expiration {
      noncurrent_days = 2555
    }

    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "logs" {
  bucket = aws_s3_bucket.logs.id

  rule {
    id     = "expire-access-logs-after-retention"
    status = "Enabled"

    filter {}

    expiration {
      days = 400
    }

    noncurrent_version_expiration {
      noncurrent_days = 30
    }

    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
  }
}

resource "aws_s3_bucket_public_access_block" "logs" {
  bucket                  = aws_s3_bucket.logs.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# -----------------------------------------------------------------------------
# Database: private, encrypted, 35 days of backups, deletion guarded
# -----------------------------------------------------------------------------

resource "aws_cloudwatch_log_group" "rds" {
  name              = "/aws/rds/${local.name}/corebanking"
  retention_in_days = 400
  kms_key_id        = aws_kms_key.audit.arn
}

data "aws_iam_policy_document" "rds_monitoring_trust" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["monitoring.rds.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "rds_monitoring" {
  name               = "${local.name}-rds-monitoring"
  assume_role_policy = data.aws_iam_policy_document.rds_monitoring_trust.json
}

resource "aws_iam_role_policy_attachment" "rds_monitoring" {
  role       = aws_iam_role.rds_monitoring.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonRDSEnhancedMonitoringRole"
}

resource "aws_db_instance" "corebanking" {
  identifier             = "${local.name}-corebanking"
  engine                 = "sqlserver-se"
  engine_version         = "15.00.4345.5.v1"
  instance_class         = "db.m5.large"
  allocated_storage      = 200
  storage_type           = "gp3"
  db_subnet_group_name   = aws_db_subnet_group.afs.name
  vpc_security_group_ids = [aws_security_group.db.id]

  # No master password in code and none in state: RDS owns the rotation.
  username                      = "afsadmin"
  manage_master_user_password   = true
  master_user_secret_kms_key_id = aws_kms_key.data.arn

  # No public endpoint, ever. Access is from inside the VPC only.
  publicly_accessible = false

  storage_encrypted = true
  kms_key_id        = aws_kms_key.data.arn

  # 35 days, because the restore drills in automation/powershell restore from
  # a point inside that window and the audit evidence claims they can.
  backup_retention_period    = 35
  backup_window              = "01:00-02:00"
  maintenance_window         = "sun:03:00-sun:04:00"
  copy_tags_to_snapshot      = true
  deletion_protection        = true
  delete_automated_backups   = false
  multi_az                   = true
  auto_minor_version_upgrade = true

  iam_database_authentication_enabled = true

  performance_insights_enabled          = true
  performance_insights_kms_key_id       = aws_kms_key.data.arn
  performance_insights_retention_period = 465

  monitoring_interval = 30
  monitoring_role_arn = aws_iam_role.rds_monitoring.arn

  enabled_cloudwatch_logs_exports = ["error", "agent"]

  # Final snapshot required; name derived so a restore is never anonymous.
  skip_final_snapshot       = false
  final_snapshot_identifier = "${local.name}-corebanking-final"
}

# -----------------------------------------------------------------------------
# Audit trail: multi-region, validated, encrypted, shipped to CloudWatch
# -----------------------------------------------------------------------------

resource "aws_sns_topic" "trail" {
  name              = "${local.name}-cloudtrail-alerts"
  kms_master_key_id = aws_kms_key.audit.arn

  tags = { Name = "${local.name}-cloudtrail-alerts" }
}

resource "aws_cloudwatch_log_group" "trail" {
  name              = "/aws/cloudtrail/${local.name}"
  retention_in_days = 400
  kms_key_id        = aws_kms_key.audit.arn
}

data "aws_iam_policy_document" "trail_cloudwatch_trust" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["cloudtrail.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "trail_cloudwatch" {
  name               = "${local.name}-cloudtrail-cloudwatch"
  assume_role_policy = data.aws_iam_policy_document.trail_cloudwatch_trust.json
}

data "aws_iam_policy_document" "trail_cloudwatch_write" {
  statement {
    effect    = "Allow"
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["${aws_cloudwatch_log_group.trail.arn}:*"]
  }
}

resource "aws_iam_role_policy" "trail_cloudwatch_write" {
  name   = "cloudtrail-cloudwatch-write"
  role   = aws_iam_role.trail_cloudwatch.id
  policy = data.aws_iam_policy_document.trail_cloudwatch_write.json
}

resource "aws_cloudtrail" "audit" {
  name                          = "${local.name}-trail"
  s3_bucket_name                = aws_s3_bucket.evidence.id
  s3_key_prefix                 = "AWSLogs"
  is_multi_region_trail         = true
  include_global_service_events = true
  enable_log_file_validation    = true
  kms_key_id                    = aws_kms_key.audit.arn

  cloud_watch_logs_group_arn = "${aws_cloudwatch_log_group.trail.arn}:*"
  cloud_watch_logs_role_arn  = aws_iam_role.trail_cloudwatch.arn
  sns_topic_name             = aws_sns_topic.trail.name

  event_selector {
    read_write_type           = "All"
    include_management_events = true

    data_resource {
      type   = "AWS::S3::Object"
      values = ["${aws_s3_bucket.evidence.arn}/"]
    }
  }

  depends_on = [aws_s3_bucket_policy.evidence]
}

# -----------------------------------------------------------------------------
# Reporting volume
# -----------------------------------------------------------------------------

resource "aws_ebs_volume" "reporting" {
  availability_zone = "eu-west-1a"
  size              = 500
  encrypted         = true
  kms_key_id        = aws_kms_key.data.arn

  tags = { Name = "${local.name}-reporting" }
}
