///////////////////////////////////////
// Time-series database
///////////////////////////////////////

// An optional second Postgres instance for a mission's time-series data, kept
// apart from the MetaTracker database the processing Lambdas write to. It is
// created only when the mission turns it on and only in production: there is
// no development copy.
locals {
  create_timeseries_database = var.enable_timeseries_database && local.is_production

  timeseries_database_name                = "${var.mission_name}_timeseries"
  timeseries_admin_username               = "timeseries_admin"
  timeseries_readonly_username            = "mcp_readonly"
  timeseries_admin_secret_name            = "${local.secret_path_root}/timeseries/rds"
  timeseries_readonly_secret_name         = "${local.secret_path_root}/timeseries/mcp-readonly"
  timeseries_final_snapshot_identifier    = "${local.environment_slug}-${local.mission_slug}-timeseries-db-final"
  timeseries_database_instance_identifier = "${local.environment_slug}-${local.mission_slug}-timeseries-db"
}

resource "random_password" "timeseries_admin" {
  count   = local.create_timeseries_database ? 1 : 0
  length  = 32
  special = false
}

// The password of the read-only role. Terraform only generates and stores it;
// scripts/create_timeseries_readonly_role.sh creates the role in the database.
resource "random_password" "timeseries_readonly" {
  count   = local.create_timeseries_database ? 1 : 0
  length  = 48
  special = false
}

resource "aws_security_group" "timeseries_db_sg" {
  count       = local.create_timeseries_database ? 1 : 0
  name_prefix = "${local.timeseries_database_instance_identifier}-"
  description = "Postgres access to the ${var.mission_name} time-series database"
  vpc_id      = data.aws_vpc.default.id

  ingress {
    description     = "Mission Lambdas"
    from_port       = 5432
    to_port         = 5432
    protocol        = "tcp"
    security_groups = [aws_security_group.lambda_sg.id]
  }

  # A separate rule, so that adding hosts never rewrites the Lambda rule above.
  dynamic "ingress" {
    for_each = length(var.rds_additional_security_group_ids) > 0 ? [1] : []
    content {
      description     = "Hosts in the VPC that operators connect through"
      from_port       = 5432
      to_port         = 5432
      protocol        = "tcp"
      security_groups = var.rds_additional_security_group_ids
    }
  }

  # Operators outside the VPC come in through the same operator prefix list
  # as the MetaTracker database. Its entries are kept outside this repository.
  dynamic "ingress" {
    for_each = data.aws_ec2_managed_prefix_list.rds_operators
    content {
      description     = "Operator access via the ${ingress.value.name} prefix list"
      from_port       = 5432
      to_port         = 5432
      protocol        = "tcp"
      prefix_list_ids = [ingress.value.id]
    }
  }

  # The mission's MCP server function, when it has one (mcp_server.tf), reads
  # the database from inside the VPC under its own security group.
  dynamic "ingress" {
    for_each = aws_security_group.mcp_server
    content {
      description     = "MCP server function"
      from_port       = 5432
      to_port         = 5432
      protocol        = "tcp"
      security_groups = [ingress.value.id]
    }
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = merge(local.standard_tags, {
    "Service" = "timeseries"
  })

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_db_instance" "timeseries" {
  count = local.create_timeseries_database ? 1 : 0

  identifier     = local.timeseries_database_instance_identifier
  engine         = "postgres"
  engine_version = var.timeseries_database_engine_version
  instance_class = var.timeseries_database_instance_class
  db_name        = local.timeseries_database_name

  allocated_storage     = var.timeseries_database_allocated_storage
  max_allocated_storage = var.timeseries_database_max_allocated_storage
  storage_type          = "gp3"
  storage_encrypted     = true

  username = local.timeseries_admin_username
  password = random_password.timeseries_admin[0].result

  # Lets a database role that has been granted rds_iam sign in with a
  # short-lived IAM token. Roles without that grant, which includes every role
  # this repository creates, keep signing in with their passwords.
  iam_database_authentication_enabled = true

  # Private unless a mission asks otherwise. Operators outside the VPC forward a
  # port through a host inside it; the security group above limits who connects.
  publicly_accessible    = local.rds_publicly_accessible
  multi_az               = false
  vpc_security_group_ids = [aws_security_group.timeseries_db_sg[0].id]

  backup_retention_period    = 7
  copy_tags_to_snapshot      = true
  auto_minor_version_upgrade = true

  deletion_protection       = true
  skip_final_snapshot       = false
  final_snapshot_identifier = local.timeseries_final_snapshot_identifier

  tags = merge(local.standard_tags, {
    "Service" = "timeseries"
  })
}

// Owner credentials, for the job that loads the data and for operators.
resource "aws_secretsmanager_secret" "timeseries_admin" {
  count                   = local.create_timeseries_database ? 1 : 0
  kms_key_id              = aws_kms_key.default.key_id
  name                    = local.timeseries_admin_secret_name
  description             = "Owner credentials for the ${var.mission_name} time-series database"
  recovery_window_in_days = 30

  tags = merge(local.standard_tags, {
    "Service" = "timeseries"
  })
}

resource "aws_secretsmanager_secret_version" "timeseries_admin" {
  count     = local.create_timeseries_database ? 1 : 0
  secret_id = aws_secretsmanager_secret.timeseries_admin[0].id
  secret_string = jsonencode({
    username = local.timeseries_admin_username
    password = random_password.timeseries_admin[0].result
    host     = aws_db_instance.timeseries[0].address
    port     = aws_db_instance.timeseries[0].port
    dbname   = aws_db_instance.timeseries[0].db_name
    engine   = "postgres"
  })
}

// Read-only credentials for the MCP server.
resource "aws_secretsmanager_secret" "timeseries_readonly" {
  count                   = local.create_timeseries_database ? 1 : 0
  kms_key_id              = aws_kms_key.default.key_id
  name                    = local.timeseries_readonly_secret_name
  description             = "Read-only credentials for the ${var.mission_name} time-series database"
  recovery_window_in_days = 30

  tags = merge(local.standard_tags, {
    "Service" = "timeseries"
  })
}

resource "aws_secretsmanager_secret_version" "timeseries_readonly" {
  count     = local.create_timeseries_database ? 1 : 0
  secret_id = aws_secretsmanager_secret.timeseries_readonly[0].id
  secret_string = jsonencode({
    username = local.timeseries_readonly_username
    password = random_password.timeseries_readonly[0].result
    host     = aws_db_instance.timeseries[0].address
    port     = aws_db_instance.timeseries[0].port
    dbname   = aws_db_instance.timeseries[0].db_name
    engine   = "postgres"
  })
}
