///////////////////////////////////////
// MCP server
///////////////////////////////////////

// An optional host that runs the mission's MCP server: one EC2 instance
// running the server's Docker Compose stack, behind an Application Load
// Balancer that terminates TLS. It reads the time-series database as the
// read-only role and is created only in production, like that database.
//
// Terraform owns the host, its network path and its secrets. The server
// itself is installed and updated by the deploy SSM document below, so a new
// server version never needs an apply. See docs/user-guide/mcp-server.rst.
locals {
  create_mcp_server = var.enable_mcp_server && local.is_production

  # The load balancer needs a name to serve and a certificate for it. Without
  # both, the host and its secrets are still created, so the certificate can
  # be requested after a first apply.
  create_mcp_server_load_balancer = (
    local.create_mcp_server &&
    trimspace(var.mcp_server_hostname) != "" &&
    trimspace(var.mcp_server_certificate_arn) != ""
  )
  create_mcp_server_dns_record = local.create_mcp_server_load_balancer && trimspace(var.mcp_server_route53_zone_id) != ""

  mcp_server_name              = "${local.environment_slug}-${local.mission_slug}-mcp-server"
  mcp_server_port              = 8000
  mcp_server_url               = "https://${trimspace(var.mcp_server_hostname)}"
  mcp_server_availability_zone = trimspace(var.mcp_server_availability_zone) != "" ? var.mcp_server_availability_zone : "${var.deployment_region}a"
  mcp_server_service_secret    = "${local.secret_path_root}/mcp/service"
  mcp_server_oauth_secret      = "${local.secret_path_root}/mcp/oauth"
  mcp_server_deploy_key_secret = "${local.secret_path_root}/mcp/deploy-key"
  mcp_server_deploy_document   = "${local.mcp_server_name}-deploy"
  mcp_server_health_check_path = "/mcp/auth/status"
  mcp_server_instance_secrets = local.create_mcp_server ? concat(
    aws_secretsmanager_secret.mcp_server_service[*].arn,
    aws_secretsmanager_secret.mcp_server_oauth[*].arn,
    aws_secretsmanager_secret.mcp_server_deploy_key[*].arn,
    aws_secretsmanager_secret.timeseries_readonly[*].arn,
  ) : []

  # Settings the deploy script reads. None of these is a secret: the script
  # fetches secrets on the host, by name.
  mcp_server_deploy_environment = {
    MCP_REGION               = var.deployment_region
    MCP_REPOSITORY_URL       = var.mcp_server_repository_url
    MCP_DEPLOY_KEY_SECRET    = local.mcp_server_deploy_key_secret
    MCP_SERVICE_SECRET       = local.mcp_server_service_secret
    MCP_OAUTH_SECRET         = local.mcp_server_oauth_secret
    MCP_DATABASE_SECRET      = local.timeseries_readonly_secret_name
    MCP_SERVER_URL           = local.mcp_server_url
    MCP_MISSION_NAME         = upper(var.mission_name)
    MCP_SERVER_NAME          = "${local.mission_slug}-mcp-server"
    MCP_ENABLED_TOOLS        = join(",", var.mcp_server_enabled_tools)
    MCP_OAUTH_PROVIDER_TYPE  = var.mcp_server_oauth_provider_type
    MCP_OAUTH_PROVIDER_URL   = var.mcp_server_oauth_provider_url
    MCP_OAUTH_ALLOWED_GROUPS = join(",", var.mcp_server_oauth_allowed_groups)
  }
}

///////////////////////////////////////
// Network
///////////////////////////////////////

// The account's default subnets: the load balancer spans all of them and the
// host sits in the one for mcp_server_availability_zone.
data "aws_subnets" "mcp_server" {
  count = local.create_mcp_server ? 1 : 0

  filter {
    name   = "vpc-id"
    values = [data.aws_vpc.default.id]
  }

  filter {
    name   = "default-for-az"
    values = ["true"]
  }
}

data "aws_subnet" "mcp_server" {
  count = local.create_mcp_server ? 1 : 0

  vpc_id            = data.aws_vpc.default.id
  availability_zone = local.mcp_server_availability_zone
  default_for_az    = true
}

resource "aws_security_group" "mcp_server_load_balancer" {
  count       = local.create_mcp_server_load_balancer ? 1 : 0
  name_prefix = "${local.mcp_server_name}-lb-"
  description = "HTTPS to the ${var.mission_name} MCP server load balancer"
  vpc_id      = data.aws_vpc.default.id

  # Who may reach the server is a deliberate choice, so nothing is admitted
  # until mcp_server_ingress_cidr_blocks or the prefix lists name someone.
  dynamic "ingress" {
    for_each = length(var.mcp_server_ingress_cidr_blocks) > 0 ? [1] : []
    content {
      description = "HTTPS from the allowed address ranges"
      from_port   = 443
      to_port     = 443
      protocol    = "tcp"
      cidr_blocks = var.mcp_server_ingress_cidr_blocks
    }
  }

  dynamic "ingress" {
    for_each = toset(var.mcp_server_ingress_prefix_list_ids)
    content {
      description     = "HTTPS from prefix list ${ingress.value}"
      from_port       = 443
      to_port         = 443
      protocol        = "tcp"
      prefix_list_ids = [ingress.value]
    }
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = merge(local.standard_tags, {
    "Service" = "mcp"
  })

  lifecycle {
    create_before_destroy = true
  }
}

// The host takes traffic only from the load balancer. There is no SSH:
// operators use Systems Manager Session Manager.
resource "aws_security_group" "mcp_server" {
  count       = local.create_mcp_server ? 1 : 0
  name_prefix = "${local.mcp_server_name}-"
  description = "The ${var.mission_name} MCP server host"
  vpc_id      = data.aws_vpc.default.id

  dynamic "ingress" {
    for_each = aws_security_group.mcp_server_load_balancer
    content {
      description     = "MCP server port from the load balancer"
      from_port       = local.mcp_server_port
      to_port         = local.mcp_server_port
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
    "Service" = "mcp"
  })

  lifecycle {
    create_before_destroy = true
  }
}

///////////////////////////////////////
// Secrets
///////////////////////////////////////

// Passwords the server needs only for itself: its token-store Postgres
// container and its session signing key.
resource "random_password" "mcp_server_token_db" {
  count   = local.create_mcp_server ? 1 : 0
  length  = 48
  special = false
}

resource "random_password" "mcp_server_postgres" {
  count   = local.create_mcp_server ? 1 : 0
  length  = 48
  special = false
}

resource "random_password" "mcp_server_session" {
  count   = local.create_mcp_server ? 1 : 0
  length  = 64
  special = false
}

resource "aws_secretsmanager_secret" "mcp_server_service" {
  count                   = local.create_mcp_server ? 1 : 0
  kms_key_id              = aws_kms_key.default.key_id
  name                    = local.mcp_server_service_secret
  description             = "Generated passwords for the ${var.mission_name} MCP server"
  recovery_window_in_days = 30

  tags = merge(local.standard_tags, {
    "Service" = "mcp"
  })
}

resource "aws_secretsmanager_secret_version" "mcp_server_service" {
  count     = local.create_mcp_server ? 1 : 0
  secret_id = aws_secretsmanager_secret.mcp_server_service[0].id
  secret_string = jsonencode({
    token_db_password  = random_password.mcp_server_token_db[0].result
    postgres_password  = random_password.mcp_server_postgres[0].result
    session_secret_key = random_password.mcp_server_session[0].result
  })
}

// The next two secrets are created empty. Their values come from outside AWS
// (the OAuth app registration and the repository's deploy key), are set by
// hand with `aws secretsmanager put-secret-value`, and never enter Terraform
// state.
resource "aws_secretsmanager_secret" "mcp_server_oauth" {
  count                   = local.create_mcp_server ? 1 : 0
  kms_key_id              = aws_kms_key.default.key_id
  name                    = local.mcp_server_oauth_secret
  description             = "OAuth client_id and client_secret for the ${var.mission_name} MCP server (set by hand)"
  recovery_window_in_days = 30

  tags = merge(local.standard_tags, {
    "Service" = "mcp"
  })
}

resource "aws_secretsmanager_secret" "mcp_server_deploy_key" {
  count                   = local.create_mcp_server ? 1 : 0
  kms_key_id              = aws_kms_key.default.key_id
  name                    = local.mcp_server_deploy_key_secret
  description             = "Read-only deploy key for the ${var.mission_name} MCP server repository (set by hand)"
  recovery_window_in_days = 30

  tags = merge(local.standard_tags, {
    "Service" = "mcp"
  })
}

///////////////////////////////////////
// Host
///////////////////////////////////////

resource "aws_iam_role" "mcp_server" {
  count = local.create_mcp_server ? 1 : 0
  name  = local.mcp_server_name

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Action    = "sts:AssumeRole"
      Principal = { Service = "ec2.amazonaws.com" }
    }]
  })

  tags = merge(local.standard_tags, {
    "Service" = "mcp"
  })
}

// Session Manager access and the deploy document both run through the SSM
// agent, which this managed policy permits.
resource "aws_iam_role_policy_attachment" "mcp_server_ssm" {
  count      = local.create_mcp_server ? 1 : 0
  role       = aws_iam_role.mcp_server[0].name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

// The host reads exactly its four secrets. The containers cannot use this
// role: the instance metadata hop limit below keeps them away from it.
resource "aws_iam_role_policy" "mcp_server_secrets" {
  count = local.create_mcp_server ? 1 : 0
  name  = "read-mcp-server-secrets"
  role  = aws_iam_role.mcp_server[0].id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = "secretsmanager:GetSecretValue"
        Resource = local.mcp_server_instance_secrets
      },
      {
        Effect   = "Allow"
        Action   = "kms:Decrypt"
        Resource = aws_kms_key.default.arn
      }
    ]
  })
}

resource "aws_iam_instance_profile" "mcp_server" {
  count = local.create_mcp_server ? 1 : 0
  name  = local.mcp_server_name
  role  = aws_iam_role.mcp_server[0].name

  tags = merge(local.standard_tags, {
    "Service" = "mcp"
  })
}

data "aws_ssm_parameter" "mcp_server_ami" {
  count = local.create_mcp_server ? 1 : 0
  name  = "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-${var.mcp_server_architecture}"
}

resource "aws_instance" "mcp_server" {
  count = local.create_mcp_server ? 1 : 0

  ami                         = data.aws_ssm_parameter.mcp_server_ami[0].insecure_value
  instance_type               = var.mcp_server_instance_type
  subnet_id                   = data.aws_subnet.mcp_server[0].id
  vpc_security_group_ids      = [aws_security_group.mcp_server[0].id]
  iam_instance_profile        = aws_iam_instance_profile.mcp_server[0].name
  associate_public_ip_address = true # Outbound only: the default VPC has no NAT gateway.

  user_data = file("${path.module}/mcp_server/user_data.sh")

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }

  root_block_device {
    volume_type = "gp3"
    volume_size = var.mcp_server_root_volume_size
    encrypted   = true

    tags = merge(local.standard_tags, {
      "Service" = "mcp"
      "Name"    = local.mcp_server_name
    })
  }

  tags = merge(local.standard_tags, {
    "Service" = "mcp"
    "Name"    = local.mcp_server_name
  })

  lifecycle {
    # A newer Amazon Linux image must not replace the host: its volume holds
    # the bearer tokens people have minted. Patch in place with `dnf upgrade`.
    ignore_changes = [ami]

    precondition {
      condition     = local.create_timeseries_database
      error_message = "enable_mcp_server needs enable_timeseries_database: the MCP server reads the time-series database."
    }

    precondition {
      condition     = trimspace(var.mcp_server_repository_url) != "" && length(var.mcp_server_oauth_allowed_groups) > 0
      error_message = "enable_mcp_server needs mcp_server_repository_url and at least one entry in mcp_server_oauth_allowed_groups."
    }
  }
}

///////////////////////////////////////
// Deploy
///////////////////////////////////////

// Installs or updates the server on the host:
//   aws ssm send-command --document-name <name> --targets Key=tag:Name,Values=<host name> --parameters ref=<commit>
resource "aws_ssm_document" "mcp_server_deploy" {
  count           = local.create_mcp_server ? 1 : 0
  name            = local.mcp_server_deploy_document
  document_type   = "Command"
  document_format = "JSON"
  target_type     = "/AWS::EC2::Instance"

  content = jsonencode({
    schemaVersion = "2.2"
    description   = "Deploy a version of the ${var.mission_name} MCP server to its host"
    parameters = {
      ref = {
        type           = "String"
        description    = "Branch, tag or commit of the server repository to deploy"
        default        = var.mcp_server_default_ref
        allowedPattern = "^[A-Za-z0-9._/-]{1,100}$"
      }
    }
    mainSteps = [{
      action = "aws:runShellScript"
      name   = "deploy"
      inputs = {
        timeoutSeconds = "1800"
        runCommand = concat(
          ["#!/bin/bash"],
          [for name, value in local.mcp_server_deploy_environment : "export ${name}='${replace(value, "'", "'\\''")}'"],
          ["export MCP_REF='{{ ref }}'"],
          split("\n", file("${path.module}/mcp_server/deploy.sh")),
        )
      }
    }]
  })

  tags = merge(local.standard_tags, {
    "Service" = "mcp"
  })
}

///////////////////////////////////////
// Load balancer
///////////////////////////////////////

resource "aws_lb" "mcp_server" {
  count = local.create_mcp_server_load_balancer ? 1 : 0

  name               = local.mcp_server_name
  load_balancer_type = "application"
  internal           = false
  security_groups    = [aws_security_group.mcp_server_load_balancer[0].id]
  subnets            = data.aws_subnets.mcp_server[0].ids

  # A tool call holds its request open until the tool answers.
  idle_timeout               = 300
  drop_invalid_header_fields = true

  tags = merge(local.standard_tags, {
    "Service" = "mcp"
  })
}

resource "aws_lb_target_group" "mcp_server" {
  count = local.create_mcp_server_load_balancer ? 1 : 0

  name     = local.mcp_server_name
  port     = local.mcp_server_port
  protocol = "HTTP"
  vpc_id   = data.aws_vpc.default.id

  health_check {
    path                = local.mcp_server_health_check_path
    matcher             = "200"
    interval            = 30
    healthy_threshold   = 2
    unhealthy_threshold = 3
  }

  tags = merge(local.standard_tags, {
    "Service" = "mcp"
  })
}

resource "aws_lb_target_group_attachment" "mcp_server" {
  count = local.create_mcp_server_load_balancer ? 1 : 0

  target_group_arn = aws_lb_target_group.mcp_server[0].arn
  target_id        = aws_instance.mcp_server[0].id
  port             = local.mcp_server_port
}

resource "aws_lb_listener" "mcp_server_https" {
  count = local.create_mcp_server_load_balancer ? 1 : 0

  load_balancer_arn = aws_lb.mcp_server[0].arn
  port              = 443
  protocol          = "HTTPS"
  ssl_policy        = "ELBSecurityPolicy-TLS13-1-2-2021-06"
  certificate_arn   = var.mcp_server_certificate_arn

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.mcp_server[0].arn
  }

  tags = merge(local.standard_tags, {
    "Service" = "mcp"
  })
}

// Only when the hosted zone is in this account. Otherwise point the name at
// the mcp_server_load_balancer_dns_name output by hand.
resource "aws_route53_record" "mcp_server" {
  count = local.create_mcp_server_dns_record ? 1 : 0

  zone_id = var.mcp_server_route53_zone_id
  name    = trimspace(var.mcp_server_hostname)
  type    = "A"

  alias {
    name                   = aws_lb.mcp_server[0].dns_name
    zone_id                = aws_lb.mcp_server[0].zone_id
    evaluate_target_health = false
  }
}
