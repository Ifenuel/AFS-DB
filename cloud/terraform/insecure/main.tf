###############################################################################
# AFS-DB cloud baseline -- DELIBERATELY INSECURE
#
# This is the "before" state. Every control below is wrong on purpose so that a
# scanner can enumerate the failures and a reviewer can see the difference
# against ../hardened.
#
# Never apply this to a real AWS account. It creates a role that anything can
# assume, a database reachable from the internet with a password in source
# control, and a bucket that serves the audit evidence to the public.
#
# Check it with:
#   checkov -d cloud/terraform/insecure --config-file cloud/policy/checkov.yaml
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
}

locals {
  name = "afs-core"
}

# -----------------------------------------------------------------------------
# Network: one public subnet, no flow logs, database directly reachable
# -----------------------------------------------------------------------------

resource "aws_vpc" "afs" {
  cidr_block           = "10.20.0.0/16"
  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = { Name = local.name }
}

resource "aws_subnet" "public" {
  vpc_id                  = aws_vpc.afs.id
  cidr_block              = "10.20.1.0/24"
  availability_zone       = "eu-west-1a"
  map_public_ip_on_launch = true

  tags = { Name = "${local.name}-public" }
}

resource "aws_internet_gateway" "afs" {
  vpc_id = aws_vpc.afs.id

  tags = { Name = local.name }
}

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.afs.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.afs.id
  }

  tags = { Name = "${local.name}-public" }
}

resource "aws_route_table_association" "public" {
  subnet_id      = aws_subnet.public.id
  route_table_id = aws_route_table.public.id
}

# Database security group published to the whole internet on three ports.
resource "aws_security_group" "db" {
  name        = "${local.name}-db"
  description = "Core banking database"
  vpc_id      = aws_vpc.afs.id

  ingress {
    description = "SSH from anywhere"
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  ingress {
    description = "RDP from anywhere"
    from_port   = 3389
    to_port     = 3389
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  ingress {
    description = "SQL Server from anywhere"
    from_port   = 1433
    to_port     = 1433
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = { Name = "${local.name}-db" }
}

# -----------------------------------------------------------------------------
# Identity: a task role anyone can assume, with full admin inside it
# -----------------------------------------------------------------------------

data "aws_iam_policy_document" "payments_trust" {
  statement {
    effect = "Allow"

    principals {
      type        = "*"
      identifiers = ["*"]
    }

    actions = ["sts:AssumeRole"]
  }
}

resource "aws_iam_role" "payments_task" {
  name               = "${local.name}-payments-task"
  assume_role_policy = data.aws_iam_policy_document.payments_trust.json

  tags = { Name = "${local.name}-payments-task" }
}

data "aws_iam_policy_document" "payments_inline" {
  statement {
    effect    = "Allow"
    actions   = ["*"]
    resources = ["*"]
  }
}

resource "aws_iam_role_policy" "payments_inline" {
  name   = "payments-inline"
  role   = aws_iam_role.payments_task.id
  policy = data.aws_iam_policy_document.payments_inline.json
}

# A human administrator with a permanent access key and full admin.
resource "aws_iam_user" "ops_admin" {
  name = "${local.name}-ops-admin"

  tags = { Name = "${local.name}-ops-admin" }
}

resource "aws_iam_access_key" "ops_admin" {
  user = aws_iam_user.ops_admin.name
}

resource "aws_iam_user_policy_attachment" "ops_admin" {
  user       = aws_iam_user.ops_admin.name
  policy_arn = "arn:aws:iam::aws:policy/AdministratorAccess"
}

# -----------------------------------------------------------------------------
# Storage: the audit evidence bucket is public and unencrypted
# -----------------------------------------------------------------------------

resource "aws_s3_bucket" "evidence" {
  bucket = "afs-audit-evidence"

  tags = { Name = "${local.name}-evidence" }
}

resource "aws_s3_bucket_acl" "evidence" {
  bucket = aws_s3_bucket.evidence.id
  acl    = "public-read"
}

# -----------------------------------------------------------------------------
# Database: publicly reachable, unencrypted, no backups, no deletion guard
# -----------------------------------------------------------------------------

resource "aws_db_subnet_group" "afs" {
  name       = "${local.name}-db"
  subnet_ids = [aws_subnet.public.id]

  tags = { Name = "${local.name}-db" }
}

resource "aws_db_instance" "corebanking" {
  identifier              = "${local.name}-corebanking"
  engine                  = "sqlserver-se"
  engine_version          = "15.00.4345.5.v1"
  instance_class          = "db.m5.large"
  allocated_storage       = 200
  username                = "afsadmin"
  password                = "ApexBank!2026"
  db_subnet_group_name    = aws_db_subnet_group.afs.name
  vpc_security_group_ids  = [aws_security_group.db.id]
  publicly_accessible     = true
  storage_encrypted       = false
  backup_retention_period = 0
  deletion_protection     = false
  multi_az                = false
  skip_final_snapshot     = true

  tags = { Name = "${local.name}-corebanking" }
}

# -----------------------------------------------------------------------------
# Logging and keys: audit trail that can be edited, keys that never rotate
# -----------------------------------------------------------------------------

resource "aws_kms_key" "db" {
  description             = "Core banking database key"
  deletion_window_in_days = 7
  enable_key_rotation     = false
}

resource "aws_cloudtrail" "audit" {
  name                       = "${local.name}-trail"
  s3_bucket_name             = aws_s3_bucket.evidence.id
  is_multi_region_trail      = false
  enable_log_file_validation = false
}

# -----------------------------------------------------------------------------
# A data volume for the reporting replica (unencrypted)
# -----------------------------------------------------------------------------

resource "aws_ebs_volume" "reporting" {
  availability_zone = "eu-west-1a"
  size              = 500
  encrypted         = false

  tags = { Name = "${local.name}-reporting" }
}
