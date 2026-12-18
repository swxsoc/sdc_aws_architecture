///////////////////////////////////////
// MCP server
///////////////////////////////////////

// An optional MCP server for the mission: one container-image Lambda function
// behind an API Gateway HTTP API. The image is built from the server's own
// repository and carries the AWS Lambda Web Adapter, so the server runs in it
// unchanged. It reads one database as a read-only role: the time-series
// database unless mcp_server_data_source says otherwise. It keeps its bearer
// tokens and browser sessions in a second database on the time-series
// instance, and is created only in production, like that instance.
//
// Two flags follow the bootstrap order of the other image Lambdas:
// enable_mcp_server creates everything that can exist before an image does
// (the ECR repository, the secrets, the security group and the HTTP API, so
// the public URL is known), and enable_mcp_lambda adds the function and wires
// the API to it. See docs/user-guide/mcp-server.rst.
locals {
  create_mcp_server = var.enable_mcp_server && local.is_production
  create_mcp_lambda = local.create_mcp_server && var.enable_mcp_lambda

  # The custom domain needs a name to serve and a certificate for it. Without
  # both, the API answers on its own execute-api endpoint.
  create_mcp_server_domain = (
    local.create_mcp_server &&
    trimspace(var.mcp_server_hostname) != "" &&
    trimspace(var.mcp_server_certificate_arn) != ""
  )
  create_mcp_server_dns_record = local.create_mcp_server_domain && trimspace(var.mcp_server_route53_zone_id) != ""

  mcp_server_name           = "${local.environment_slug}-${local.mission_slug}-mcp-server"
  mcp_server_ecr_name       = trimspace(var.mcp_function_private_ecr_name) != "" ? var.mcp_function_private_ecr_name : "${var.mission_name}_sdc_aws_mcp_server"
  mcp_server_function_name  = "${local.environment_short_name}${local.mcp_server_ecr_name}_function"
  mcp_server_service_secret = "${local.secret_path_root}/mcp/service"
  mcp_server_oauth_secret   = "${local.secret_path_root}/mcp/oauth"
  mcp_server_token_database = "${var.mission_name}_mcp"
  mcp_server_base_path      = "/mcp"
  mcp_server_port           = 8000

  # The address people and MCP clients use: the custom domain once it exists,
  # the API's own endpoint until then. Both come from resources the function
  # does not feed, so the function can carry the address in its environment.
  mcp_server_url = (
    local.create_mcp_server_domain ? "https://${trimspace(var.mcp_server_hostname)}" :
    local.create_mcp_server ? aws_apigatewayv2_api.mcp_server[0].api_endpoint : null
  )
  mcp_server_oauth_callback_url = local.create_mcp_server ? "${local.mcp_server_url}${local.mcp_server_base_path}/auth/callback" : null

  # Only these paths are forwarded to the function. Anything else gets the
  # API's own 404 without starting it.
  mcp_server_route_keys = local.create_mcp_lambda ? toset([
    "ANY ${local.mcp_server_base_path}",
    "ANY ${local.mcp_server_base_path}/{proxy+}",
  ]) : toset([])

  mcp_server_oauth_credentials = local.create_mcp_lambda ? jsondecode(data.aws_secretsmanager_secret_version.mcp_server_oauth[0].secret_string) : { client_id = "", client_secret = "" }

  # Mission data: the one database the server's tools read, and the read-only
  # role they read it as. The time-series values are the ones its mcp-readonly
  # secret is built from; the development MetaTracker values come from the
  # secret the development workspace stores (metatracker_readonly.tf). Only
  # the password is kept out of plans. Without a function there is nothing to
  # configure, and neither database is looked at.
  mcp_server_dev_metatracker_json = one(data.aws_secretsmanager_secret_version.mcp_server_dev_metatracker[*].secret_string)
  mcp_server_database = (
    !local.create_mcp_lambda ? {
      host     = ""
      port     = ""
      name     = ""
      user     = ""
      password = ""
    } :
    local.mcp_server_reads_dev_metatracker ? {
      host     = nonsensitive(tostring(jsondecode(local.mcp_server_dev_metatracker_json).host))
      port     = nonsensitive(tostring(jsondecode(local.mcp_server_dev_metatracker_json).port))
      name     = nonsensitive(tostring(jsondecode(local.mcp_server_dev_metatracker_json).dbname))
      user     = nonsensitive(tostring(jsondecode(local.mcp_server_dev_metatracker_json).username))
      password = tostring(jsondecode(local.mcp_server_dev_metatracker_json).password)
    } :
    {
      host     = aws_db_instance.timeseries[0].address
      port     = tostring(aws_db_instance.timeseries[0].port)
      name     = aws_db_instance.timeseries[0].db_name
      user     = local.timeseries_readonly_username
      password = random_password.timeseries_readonly[0].result
    }
  )
}

///////////////////////////////////////
// Image repository
///////////////////////////////////////

// Private ECR for the MCP server image. It exists before the function does,
// so the first image has somewhere to go.
resource "aws_ecr_repository" "mcp_server" {
  count                = local.create_mcp_server ? 1 : 0
  name                 = "${local.environment_short_name}${local.mcp_server_ecr_name}"
  image_tag_mutability = "MUTABLE"
  tags = merge(local.standard_tags, {
    "Service" = "mcp"
  })
}

resource "aws_ecr_lifecycle_policy" "mcp_server" {
  count      = local.create_mcp_server ? 1 : 0
  repository = aws_ecr_repository.mcp_server[0].name
  policy     = local.ecr_lifecycle_policy
}

///////////////////////////////////////
// Network
///////////////////////////////////////

// The function's own security group, so a database can admit the MCP server
// by itself: the time-series database does, and so does a development
// MetaTracker database the server is pointed at (metatracker_readonly.tf).
// The production MetaTracker database trusts the shared Lambda security
// group, which the function is not in. Nothing connects to the function
// inside the VPC: API Gateway invokes it through the Lambda service.
//
// Outbound, the function needs two things only: Postgres, for the database it
// reads and its token store, and HTTPS, for the OAuth provider. Name
// lookups go to the VPC's own resolver, which security groups do not filter,
// so they need no rule.
resource "aws_security_group" "mcp_server" {
  count       = local.create_mcp_server ? 1 : 0
  name_prefix = "${local.mcp_server_name}-"
  description = "The ${var.mission_name} MCP server function"
  vpc_id      = data.aws_vpc.default.id

  # Stated, not left out, so a rule added by hand is removed on the next apply.
  ingress = []

  egress {
    description = "HTTPS, for the OAuth provider"
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  egress {
    description = "Postgres, for the time-series database and the token store"
    from_port   = 5432
    to_port     = 5432
    protocol    = "tcp"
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

// Passwords the server needs only for itself: its role in the token-store
// database and its session signing key. Terraform only generates and stores
// the database password; scripts/create_mcp_token_store.sh creates the role.
resource "random_password" "mcp_server_token_db" {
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
    session_secret_key = random_password.mcp_server_session[0].result
  })
}

// Created empty. Its value comes from the OAuth app registration, which needs
// the callback URL this root outputs, and is set by hand with
// `aws secretsmanager put-secret-value` before enable_mcp_lambda is turned on.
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

// The function gets the OAuth client in its environment, so the hand-set
// value is read here once the function is wanted. The secret is looked up by
// name, not through the resource above, so the value is always read while
// planning and a secret that is missing or still empty fails the plan.
data "aws_secretsmanager_secret_version" "mcp_server_oauth" {
  count     = local.create_mcp_lambda ? 1 : 0
  secret_id = local.mcp_server_oauth_secret

  lifecycle {
    postcondition {
      condition = (
        try(length(trimspace(jsondecode(self.secret_string).client_id)) > 0, false) &&
        try(length(trimspace(jsondecode(self.secret_string).client_secret)) > 0, false)
      )
      error_message = "The MCP server OAuth secret JSON must contain non-empty string keys named client_id and client_secret."
    }
  }
}

// With mcp_server_data_source = "dev-metatracker", the read-only credentials
// the mission's development workspace stored (metatracker_readonly.tf). Like
// the OAuth secret they are looked up by name once the function is wanted, so
// a secret that is missing or incomplete fails the plan. Apply the
// development workspace first.
data "aws_secretsmanager_secret_version" "mcp_server_dev_metatracker" {
  count     = local.create_mcp_lambda && local.mcp_server_reads_dev_metatracker ? 1 : 0
  secret_id = local.dev_metatracker_readonly_secret_name

  lifecycle {
    postcondition {
      condition = alltrue([
        for key in ["host", "port", "dbname", "username", "password"] :
        try(length(trimspace(tostring(jsondecode(self.secret_string)[key]))) > 0, false)
      ])
      error_message = "The development MetaTracker read-only secret JSON must contain non-empty keys named host, port, dbname, username and password."
    }
  }
}

///////////////////////////////////////
// Function
///////////////////////////////////////

resource "aws_iam_role" "mcp_server" {
  count = local.create_mcp_lambda ? 1 : 0
  name  = "${local.environment_short_name}${var.mission_name}_mcp_server_role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Action    = "sts:AssumeRole"
      Principal = { Service = "lambda.amazonaws.com" }
    }]
  })

  tags = merge(local.standard_tags, {
    "Service" = "mcp"
  })
}

// The function calls no AWS API of its own: its settings and secrets arrive
// as environment variables. It only writes its log and, in a VPC, manages its
// network interfaces.
resource "aws_iam_role_policy" "mcp_server" {
  count = local.create_mcp_lambda ? 1 : 0
  name  = "mcp-server"
  role  = aws_iam_role.mcp_server[0].id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = concat(
      [
        {
          Sid      = "WriteOwnLog"
          Effect   = "Allow"
          Action   = ["logs:CreateLogStream", "logs:PutLogEvents"]
          Resource = "${aws_cloudwatch_log_group.mcp_server[0].arn}:*"
        },
      ],
      var.enable_lambda_vpc ? [
        {
          Sid    = "ManageVpcInterfaces"
          Effect = "Allow"
          Action = [
            "ec2:CreateNetworkInterface",
            "ec2:DescribeNetworkInterfaces",
            "ec2:DescribeSubnets",
            "ec2:DeleteNetworkInterface",
            "ec2:AssignPrivateIpAddresses",
            "ec2:UnassignPrivateIpAddresses",
          ]
          Resource = "*"
        },
      ] : [],
    )
  })
}

resource "aws_lambda_function" "mcp_server" {
  count         = local.create_mcp_lambda ? 1 : 0
  function_name = local.mcp_server_function_name
  description   = "The ${var.mission_name} MCP server, served through API Gateway"
  role          = aws_iam_role.mcp_server[0].arn
  memory_size   = var.mcp_server_memory_size
  timeout       = var.mcp_server_timeout

  # Every running copy holds a token-store connection for as long as it stays
  # warm, and the API is public, so the number of copies is capped. Requests
  # over the cap are throttled by Lambda and start nothing.
  reserved_concurrent_executions = var.mcp_server_reserved_concurrency

  image_uri    = "${aws_ecr_repository.mcp_server[0].repository_url}:${var.mcp_image_tag}"
  package_type = "Image"

  environment {
    variables = {
      # Lambda Web Adapter: where the server listens and how to tell it is up.
      AWS_LWA_PORT                 = tostring(local.mcp_server_port)
      AWS_LWA_READINESS_CHECK_PATH = "${local.mcp_server_base_path}/auth/status"
      # Lambda gives a new copy 10 seconds to start and starts it over if it
      # takes longer. The server can take longer on a cold start, so the
      # adapter reports the copy started just before that limit and goes on
      # waiting for the server inside the first request, which has the
      # function's timeout to finish in.
      AWS_LWA_ASYNC_INIT = "true"

      SERVER_HOST     = "0.0.0.0"
      SERVER_PORT     = tostring(local.mcp_server_port)
      SERVER_URL      = local.mcp_server_url
      MCP_BASE_PATH   = local.mcp_server_base_path
      MISSION_NAME    = upper(var.mission_name)
      MCP_SERVER_NAME = "${local.mission_slug}-mcp-server"
      ENABLED_TOOLS   = join(",", var.mcp_server_enabled_tools)

      # No request can count on reaching the execution environment that served
      # the one before it, so nothing is kept in the server's memory.
      MCP_STATELESS_HTTP   = "true"
      SESSION_BACKEND      = "postgres"
      FILE_SERVING_ENABLED = "false"
      MPLCONFIGDIR         = "/tmp/matplotlib"

      OAUTH_PROVIDER_TYPE  = var.mcp_server_oauth_provider_type
      OAUTH_PROVIDER_URL   = var.mcp_server_oauth_provider_url
      OAUTH_CLIENT_ID      = sensitive(local.mcp_server_oauth_credentials.client_id)
      OAUTH_CLIENT_SECRET  = sensitive(local.mcp_server_oauth_credentials.client_secret)
      OAUTH_REDIRECT_URI   = local.mcp_server_oauth_callback_url
      OAUTH_ALLOWED_GROUPS = join(",", var.mcp_server_oauth_allowed_groups)
      SESSION_SECRET_KEY   = random_password.mcp_server_session[0].result

      # Only tokens minted on the server's token page are accepted. A bearer
      # token the server did not issue is refused without a call to the OAuth
      # provider, and a minted token cannot outlive the cap.
      ACCEPT_PROVIDER_TOKENS = "false"
      TOKEN_TTL_DAYS_MAX     = tostring(var.mcp_server_token_ttl_days_max)

      # Token store: a second database on the time-series instance.
      TOKEN_DB_HOST     = aws_db_instance.timeseries[0].address
      TOKEN_DB_PORT     = tostring(aws_db_instance.timeseries[0].port)
      TOKEN_DB_NAME     = local.mcp_server_token_database
      TOKEN_DB_USER     = "token_manager"
      TOKEN_DB_PASSWORD = random_password.mcp_server_token_db[0].result

      # Mission data: the database mcp_server_data_source names, as its
      # read-only role (local.mcp_server_database).
      DB_HOST          = local.mcp_server_database.host
      DB_PORT          = local.mcp_server_database.port
      DB_USER          = local.mcp_server_database.user
      DB_PASSWORD      = local.mcp_server_database.password
      VALID_DATABASES  = local.mcp_server_database.name
      DEFAULT_DATABASE = local.mcp_server_database.name
      DB_TIMEOUT       = "10"
      # The statement timeout of the mcp_readonly role, which both
      # scripts/create_timeseries_readonly_role.sh and
      # scripts/create_metatracker_readonly_role.sh set. The server sets its
      # own on every connection, which would override the role's, so they are
      # kept equal. It is under the 30 seconds an HTTP API waits, so a slow
      # query comes back as a tool error and not as a gateway timeout.
      QUERY_TIMEOUT = "15"
    }
  }

  dynamic "vpc_config" {
    for_each = var.enable_lambda_vpc ? [1] : []
    content {
      subnet_ids         = var.lambda_vpc_subnet_ids
      security_group_ids = [aws_security_group.mcp_server[0].id]
    }
  }

  tags = merge(local.standard_tags, {
    "Service" = "mcp"
  })

  lifecycle {
    precondition {
      condition     = trimspace(var.mcp_image_tag) != ""
      error_message = "An immutable mcp_image_tag is required for the MCP server Lambda."
    }

    precondition {
      condition     = length(var.mcp_server_oauth_allowed_groups) > 0
      error_message = "enable_mcp_lambda needs at least one entry in mcp_server_oauth_allowed_groups: with none, the server refuses every sign-in."
    }

    precondition {
      condition     = var.enable_lambda_vpc
      error_message = "enable_mcp_lambda needs enable_lambda_vpc: the time-series database only admits the function's security group from inside the VPC."
    }
  }

  depends_on = [
    aws_cloudwatch_log_group.mcp_server,
    aws_iam_role_policy.mcp_server,
  ]
}

///////////////////////////////////////
// HTTP API
///////////////////////////////////////

// The public front door. It is created with enable_mcp_server, before the
// function, so its address can be registered as the OAuth callback. Until the
// function exists it has no routes and answers every request with 404.
resource "aws_apigatewayv2_api" "mcp_server" {
  count         = local.create_mcp_server ? 1 : 0
  name          = local.mcp_server_name
  description   = "The ${var.mission_name} MCP server"
  protocol_type = "HTTP"

  # With a custom domain, only that name answers.
  disable_execute_api_endpoint = local.create_mcp_server_domain

  tags = merge(local.standard_tags, {
    "Service" = "mcp"
  })
}

// Named under /aws/vendedlogs/ so that API Gateway's log delivery needs no
// entry in the account's size-limited CloudWatch Logs resource policy.
resource "aws_cloudwatch_log_group" "mcp_server_api" {
  count             = local.create_mcp_server ? 1 : 0
  name              = "/aws/vendedlogs/apigateway/${local.mcp_server_name}"
  retention_in_days = var.lambda_log_retention_days

  tags = merge(local.standard_tags, {
    "Service" = "mcp"
  })
}

// The server's redirects and cookies assume the public path equals its own,
// so the API is served from the $default stage, which adds no path prefix.
resource "aws_apigatewayv2_stage" "mcp_server" {
  count       = local.create_mcp_server ? 1 : 0
  api_id      = aws_apigatewayv2_api.mcp_server[0].id
  name        = "$default"
  auto_deploy = true

  access_log_settings {
    destination_arn = aws_cloudwatch_log_group.mcp_server_api[0].arn
    format = jsonencode({
      requestId        = "$context.requestId"
      requestTime      = "$context.requestTime"
      sourceIp         = "$context.identity.sourceIp"
      httpMethod       = "$context.httpMethod"
      path             = "$context.path"
      routeKey         = "$context.routeKey"
      status           = "$context.status"
      responseLength   = "$context.responseLength"
      responseLatency  = "$context.responseLatency"
      integrationError = "$context.integrationErrorMessage"
    })
  }

  default_route_settings {
    throttling_rate_limit  = var.mcp_server_throttling_rate_limit
    throttling_burst_limit = var.mcp_server_throttling_burst_limit
  }

  tags = merge(local.standard_tags, {
    "Service" = "mcp"
  })
}

resource "aws_apigatewayv2_integration" "mcp_server" {
  count                  = local.create_mcp_lambda ? 1 : 0
  api_id                 = aws_apigatewayv2_api.mcp_server[0].id
  description            = "The ${var.mission_name} MCP server function"
  integration_type       = "AWS_PROXY"
  integration_method     = "POST"
  integration_uri        = aws_lambda_function.mcp_server[0].invoke_arn
  payload_format_version = "2.0"
  timeout_milliseconds   = 30000 # The longest an HTTP API waits for its integration.
}

resource "aws_apigatewayv2_route" "mcp_server" {
  for_each  = local.mcp_server_route_keys
  api_id    = aws_apigatewayv2_api.mcp_server[0].id
  route_key = each.key
  target    = "integrations/${aws_apigatewayv2_integration.mcp_server[0].id}"
}

resource "aws_lambda_permission" "mcp_server_api" {
  count         = local.create_mcp_lambda ? 1 : 0
  statement_id  = "AllowExecutionFromApiGateway"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.mcp_server[0].function_name
  principal     = "apigateway.amazonaws.com"
  source_arn    = "${aws_apigatewayv2_api.mcp_server[0].execution_arn}/*"
}

///////////////////////////////////////
// Custom domain
///////////////////////////////////////

resource "aws_apigatewayv2_domain_name" "mcp_server" {
  count       = local.create_mcp_server_domain ? 1 : 0
  domain_name = trimspace(var.mcp_server_hostname)

  domain_name_configuration {
    certificate_arn = var.mcp_server_certificate_arn
    endpoint_type   = "REGIONAL"
    security_policy = "TLS_1_2"
  }

  tags = merge(local.standard_tags, {
    "Service" = "mcp"
  })
}

resource "aws_apigatewayv2_api_mapping" "mcp_server" {
  count       = local.create_mcp_server_domain ? 1 : 0
  api_id      = aws_apigatewayv2_api.mcp_server[0].id
  domain_name = aws_apigatewayv2_domain_name.mcp_server[0].id
  stage       = aws_apigatewayv2_stage.mcp_server[0].id
}

// Only when the hosted zone is in this account. Otherwise point the name at
// the mcp_server_domain_target output by hand.
resource "aws_route53_record" "mcp_server" {
  count = local.create_mcp_server_dns_record ? 1 : 0

  zone_id = var.mcp_server_route53_zone_id
  name    = aws_apigatewayv2_domain_name.mcp_server[0].domain_name
  type    = "A"

  alias {
    name                   = aws_apigatewayv2_domain_name.mcp_server[0].domain_name_configuration[0].target_domain_name
    zone_id                = aws_apigatewayv2_domain_name.mcp_server[0].domain_name_configuration[0].hosted_zone_id
    evaluate_target_health = false
  }
}
