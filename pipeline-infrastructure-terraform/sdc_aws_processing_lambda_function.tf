// Resources for Processing Lambda function, RDS DB for CDFTracker, triggers and the necessary IAM permissions


///////////////////////////////////////
// S3 Processing Lambda Function
///////////////////////////////////////

data "aws_secretsmanager_secret" "grafana" {
  count = var.enable_grafana_secret ? 1 : 0
  name  = local.grafana_secret_name
}

data "aws_secretsmanager_secret_version" "grafana_credentials" {
  count     = var.enable_grafana_secret ? 1 : 0
  secret_id = data.aws_secretsmanager_secret.grafana[0].id
}

locals {
  grafana_api_key          = var.enable_grafana_secret ? try(jsondecode(data.aws_secretsmanager_secret_version.grafana_credentials[0].secret_string)["grafana_api_key"], "") : ""
  processing_image_uri     = var.processing_image_uri_override != "" ? var.processing_image_uri_override : "${aws_ecr_repository.processing_function_private_ecr.repository_url}:${var.pf_image_tag}"
  enable_processing_lambda = var.enable_processing_lambda
}

resource "aws_lambda_function" "aws_sdc_processing_lambda_function" {
  count         = local.enable_processing_lambda ? 1 : 0
  function_name = "${local.environment_short_name}${var.processing_function_private_ecr_name}_function"
  role          = aws_iam_role.processing_lambda_exec.arn
  memory_size   = 8192
  timeout       = 900

  image_uri    = local.processing_image_uri
  package_type = "Image"

  environment {
    variables = merge(var.processing_extra_environment, {
      LAMBDA_ENVIRONMENT     = upper(local.environment_full_name)
      SPACEPY                = "/tmp"
      SUNPY_CONFIGDIR        = "/tmp"
      SUNPY_DOWNLOADDIR      = "/tmp"
      ASTROPY_CACHE_DIR      = "/tmp/astropy_cache"
      MPLCONFIGDIR           = "/tmp/matplotlib"
      RDS_SECRET_ARN         = aws_secretsmanager_secret.rds_secret.arn
      RDS_HOST               = aws_db_instance.rds_instance.address
      RDS_PORT               = tostring(aws_db_instance.rds_instance.port)
      RDS_DATABASE           = aws_db_instance.rds_instance.db_name
      SWXSOC_MISSION         = var.mission_name
      SWXSOC_INCOMING_BUCKET = var.incoming_bucket_name
      GRAFANA_API_KEY        = sensitive(local.grafana_api_key)
    })
  }
  ephemeral_storage {
    size = 2048
  }

  tracing_config {
    mode = "PassThrough"
  }


  dynamic "vpc_config" {
    for_each = var.enable_lambda_vpc ? [1] : []
    content {
      subnet_ids         = var.lambda_vpc_subnet_ids
      security_group_ids = [aws_security_group.lambda_sg.id]
    }
  }

  tags = merge(local.standard_tags, {
    "Service" = "processing"
  })

  lifecycle {
    precondition {
      condition = (
        trimspace(var.processing_image_uri_override) != "" ||
        trimspace(var.pf_image_tag) != ""
      )
      error_message = "An immutable pf_image_tag or processing_image_uri_override is required for the processing Lambda."
    }
  }

  depends_on = [
    aws_cloudwatch_log_group.processing,
    aws_secretsmanager_secret_version.secret,
  ]
}


///////////////////////////////////////
// RDS DB for CDFTracker
///////////////////////////////////////

// Generate a random password
resource "random_password" "password" {
  length  = 32
  special = false

  # Ignore changes to the special variable
  lifecycle {
    ignore_changes = [length, special]
  }
}

// KMS key used by Secrets Manager for RDS
resource "aws_kms_key" "default" {
  description             = "KMS key for RDS"
  deletion_window_in_days = 30
  is_enabled              = true
  enable_key_rotation     = true

  tags = merge(local.standard_tags, {
    "Service" = "processing"
  })
}

// Create a secret in Secrets Manager
resource "aws_secretsmanager_secret" "rds_secret" {
  kms_key_id              = aws_kms_key.default.key_id
  name                    = local.rds_secret_name
  description             = "RDS Credentials"
  recovery_window_in_days = 30

  tags = merge(local.standard_tags, {
    "Service" = "processing"
  })

  lifecycle {
    create_before_destroy = true
  }
}

// Store the secret in Secrets Manager
resource "aws_secretsmanager_secret_version" "secret" {
  secret_id = aws_secretsmanager_secret.rds_secret.id
  secret_string = jsonencode({
    username = "cdftracker_user"
    password = random_password.password.result
    host     = aws_db_instance.rds_instance.address
    port     = aws_db_instance.rds_instance.port
    dbname   = aws_db_instance.rds_instance.db_name
    engine   = "postgres"
  })
}

# provider "postgresql" {
#   host            = aws_db_instance.rds_instance.address
#   port            = aws_db_instance.rds_instance.port
#   database        = aws_db_instance.rds_instance.db_name
#   username        = "cdftracker_user"
#   password        = random_password.password.result
#   sslmode         = "require"
#   connect_timeout = 15
# }

# resource "postgresql_database" "mission_db" {
#   name = local.is_production ? "${var.mission_name}_database" : "dev_${var.mission_name}_database"
# }

# Operator access to RDS is granted through a customer-managed prefix list
# that is maintained outside Terraform. Terraform only references the list by
# name; its entries (and their descriptions) live in the AWS account.
data "aws_ec2_managed_prefix_list" "rds_operators" {
  count = var.rds_operator_prefix_list_name == "" ? 0 : 1
  name  = var.rds_operator_prefix_list_name
}

resource "aws_security_group" "rds_sg" {
  vpc_id = data.aws_vpc.default.id

  ingress {
    from_port       = 5432
    to_port         = 5432
    protocol        = "tcp"
    security_groups = concat([aws_security_group.lambda_sg.id], var.rds_additional_security_group_ids)
  }


  dynamic "ingress" {
    for_each = length(var.rds_ingress_cidr_blocks) > 0 ? [1] : []
    content {
      from_port   = 5432
      to_port     = 5432
      protocol    = "tcp"
      cidr_blocks = var.rds_ingress_cidr_blocks
    }
  }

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

  # The mission's MCP server function, when the server reads this workspace's
  # MetaTracker database (metatracker_readonly.tf). Development only.
  dynamic "ingress" {
    for_each = local.metatracker_mcp_security_group_ids
    content {
      description     = "MCP server function"
      from_port       = 5432
      to_port         = 5432
      protocol        = "tcp"
      security_groups = [ingress.value]
    }
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

locals {
  # Also used by the time-series instance.
  rds_publicly_accessible = contains(var.rds_public_environments, local.environment_slug)
}

// Create the RDS instance
resource "aws_db_instance" "rds_instance" {
  identifier        = "${local.environment_slug}-${local.mission_slug}-cdftracker-db"
  allocated_storage = 30
  storage_type      = "gp2"
  engine            = "postgres"
  engine_version    = var.rds_engine_version
  instance_class    = "db.t4g.micro"
  db_name           = local.is_production ? "${var.mission_name}_db" : "dev_${var.mission_name}_db"

  username = "cdftracker_user"
  password = random_password.password.result

  # No parameter group is named here, so each instance uses the default group
  # of whatever major version it is running. A pinned default.postgres14 would
  # be refused by an instance that has been upgraded.
  skip_final_snapshot = true

  multi_az                   = false
  publicly_accessible        = local.rds_publicly_accessible
  storage_encrypted          = false
  auto_minor_version_upgrade = true

  # Days of automated backups, which also allow point-in-time recovery.
  backup_retention_period = 7

  deletion_protection = true

  vpc_security_group_ids = [aws_security_group.rds_sg.id]

  tags = merge(local.standard_tags, {
    "Service" = "processing"
  })

  # Every live mission database was created with a generated terraform-<ts>
  # identifier. Renaming one changes its endpoint, but the plan does not model
  # the address change, so the RDS secret would be written with the old,
  # dead hostname. Keep existing identifiers; new missions still get the
  # deterministic name above.
  lifecycle {
    ignore_changes = [
      engine_version, # Upgrades are done outside Terraform; the variable only sets a new instance's version
      instance_class, # Ignore changes to the instance class
      identifier,     # Keep each live database's generated identifier
    ]
  }
}


///////////////////////////////////////
// Processing Lambda Triggers
///////////////////////////////////////

# Create Lambda permissions for each prefix
resource "aws_lambda_permission" "pf_allow_instrument_buckets" {
  for_each      = local.enable_processing_lambda ? toset(local.instrument_bucket_names) : toset([]) # Convert to a set to ensure unique permissions
  statement_id  = "PF${local.environment_full_name}${upper(var.mission_name)}AllowExecutionFromS3Bucket-${each.key}"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.aws_sdc_processing_lambda_function[0].function_name
  principal     = "s3.amazonaws.com"
  source_arn    = aws_s3_bucket.sdc_buckets[each.value].arn
}

# Create Lambda permissions to be invoked by topic
resource "aws_lambda_permission" "pf_allow_sns_topic" {
  for_each      = local.enable_processing_lambda ? toset(local.instrument_bucket_names) : toset([]) # Convert to a set to ensure unique permissions
  statement_id  = "PF${local.environment_full_name}${upper(var.mission_name)}AllowExecutionFromSNSTopic-${each.key}"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.aws_sdc_processing_lambda_function[0].function_name
  principal     = "sns.amazonaws.com"
  source_arn    = aws_sns_topic.sns_topics[each.key].arn
}

// Create S3 bucket notification to trigger the Lambda function when a file is processed
resource "aws_s3_bucket_notification" "pf_bucket_notification" {
  count = local.enable_processing_lambda ? length(local.instrument_bucket_names) : 0

  bucket = aws_s3_bucket.sdc_buckets[local.instrument_bucket_names[count.index]].id

  # The trailing slash keeps one level from being a prefix of another (l1 and
  # l1c): S3 rejects overlapping prefixes for the same event type. Objects are
  # stored under <level>/, the same prefix the reconciliation Lambda checks.
  dynamic "topic" {
    for_each = local.data_levels
    content {
      topic_arn     = aws_sns_topic.sns_topics[local.instrument_bucket_names[count.index]].arn
      events        = ["s3:ObjectCreated:*"]
      filter_prefix = "${topic.value}/"
    }
  }

  # Add a dependency on the necessary IAM permissions
  depends_on = [aws_lambda_permission.pf_allow_instrument_buckets]
}

locals {
  # The processing Lambda uploads its products next to its inputs, so every
  # product is announced on the same topic and comes straight back to it. An
  # image product (the .png quicklooks) is not an input any instrument package
  # accepts: each one cost an invocation and left a failed status row. The
  # filter reads the S3 event in the message body and passes every record
  # whose key does not end in the ignored suffix. Only this subscription is
  # filtered; the artifacts Lambda and the instrument queue still see every
  # object. A message without Records (the s3:TestEvent S3 sends when a
  # notification is configured) does not match and is dropped as well.
  processing_trigger_filter = var.processing_trigger_ignored_suffix == "" ? null : jsonencode({
    Records = {
      s3 = {
        object = {
          key = [{ "anything-but" = { suffix = var.processing_trigger_ignored_suffix } }]
        }
      }
    }
  })
}

// Invoke Processing Lambda from SNS
resource "aws_sns_topic_subscription" "pf_sns_topic_subscription" {
  for_each = local.enable_processing_lambda ? toset(local.instrument_bucket_names) : toset([]) # Convert to a set to ensure unique permissions

  topic_arn = aws_sns_topic.sns_topics[each.key].arn
  protocol  = "lambda"
  endpoint  = aws_lambda_function.aws_sdc_processing_lambda_function[0].arn

  filter_policy       = local.processing_trigger_filter
  filter_policy_scope = local.processing_trigger_filter == null ? null : "MessageBody"

  depends_on = [aws_lambda_permission.pf_allow_sns_topic]
}



///////////////////////////////////////
// Processing Lambda IAM Permissions
///////////////////////////////////////

// Create an IAM role for the Lambda function
resource "aws_iam_role" "processing_lambda_exec" {
  name = "${local.environment_short_name}${var.mission_name}_processing_lambda_exec_role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17",
    Statement = [
      {
        Action = "sts:AssumeRole",
        Effect = "Allow",
        Principal = {
          Service = "lambda.amazonaws.com"
        }
      }
    ]
  })
}

resource "aws_iam_policy" "pf_lambda_self_invoke_policy" {
  count = local.enable_processing_lambda ? 1 : 0
  name  = "${local.environment_short_name}${var.mission_name}_self_invoke"

  policy = jsonencode({
    Version = "2012-10-17",
    Statement = [
      {
        Action   = "lambda:InvokeFunction",
        Effect   = "Allow",
        Resource = aws_lambda_function.aws_sdc_processing_lambda_function[0].arn
      }
    ]
  })
}


// Attach needed policies to the role
resource "aws_iam_role_policy_attachment" "pf_s3_bucket_policy_attachment" {
  role       = aws_iam_role.processing_lambda_exec.name
  policy_arn = aws_iam_policy.s3_bucket_access_policy.arn
}


resource "aws_iam_role_policy_attachment" "pf_logs_policy_attachment" {
  role       = aws_iam_role.processing_lambda_exec.name
  policy_arn = aws_iam_policy.logs_access_policy.arn
}

resource "aws_iam_role_policy_attachment" "pf_secrets_manager_policy_attachment" {
  role       = aws_iam_role.processing_lambda_exec.name
  policy_arn = aws_iam_policy.lambda_secrets_manager_policy.arn
}

resource "aws_iam_role_policy_attachment" "pf_timestream_policy_attachment" {
  role       = aws_iam_role.processing_lambda_exec.name
  policy_arn = aws_iam_policy.timestream_policy.arn
}


resource "aws_iam_role_policy_attachment" "pf_lambda_kms_policy_attachment" {
  role       = aws_iam_role.processing_lambda_exec.name
  policy_arn = aws_iam_policy.lambda_kms_policy.arn
}

resource "aws_iam_role_policy_attachment" "pf_vpc_policy_attachment" {
  role       = aws_iam_role.processing_lambda_exec.name
  policy_arn = aws_iam_policy.lambda_vpc_access_policy.arn
}

resource "aws_iam_role_policy_attachment" "pf_self_invoke_policy_attachment" {
  count      = local.enable_processing_lambda ? 1 : 0
  role       = aws_iam_role.processing_lambda_exec.name
  policy_arn = aws_iam_policy.pf_lambda_self_invoke_policy[0].arn
}
