# Production-only resources depend on the workspace name, so this file runs
# separately under a prod-* workspace:
#   TF_WORKSPACE=prod-test terraform test -filter=production.tftest.hcl
mock_provider "aws" {
  # Mattermost credentials are intentionally derived from a data source. Make
  # mocked computed values available while planning so environment assertions
  # remain deterministic.
  override_during = plan

  mock_resource "aws_iam_role" {
    defaults = {
      arn = "arn:aws:iam::123456789012:role/mock-lambda-role"
    }
  }

  mock_resource "aws_iam_policy" {
    defaults = {
      arn = "arn:aws:iam::123456789012:policy/mock-lambda-policy"
    }
  }

  # The MCP server assertions read the image URI and the role policy, which
  # are built from these computed values.
  mock_resource "aws_ecr_repository" {
    defaults = {
      repository_url = "123456789012.dkr.ecr.us-east-1.amazonaws.com/mock-repository"
    }
  }

  mock_resource "aws_cloudwatch_log_group" {
    defaults = {
      arn = "arn:aws:logs:us-east-1:123456789012:log-group:mock-log-group"
    }
  }

  # The MCP server function carries its HTTP API's address in its environment,
  # and its invoke permission is scoped to the API's ARN.
  mock_resource "aws_apigatewayv2_api" {
    defaults = {
      api_endpoint  = "https://mockapi123.execute-api.us-east-1.amazonaws.com"
      execution_arn = "arn:aws:execute-api:us-east-1:123456789012:mockapi123"
    }
  }
}

run "plan_production_pipeline" {
  command = plan

  variables {
    deployment_region                    = "us-east-1"
    mission_name                         = "swxsoc_pipeline"
    instrument_names                     = ["reach"]
    include_craft_instrument             = false
    valid_data_levels                    = ["raw", "l0", "l1"]
    timestream_database_name             = "swxsoc_pipeline_sdc_aws_logs"
    timestream_s3_logs_table_name        = "swxsoc_pipeline_sdc_aws_s3_bucket_log_table"
    incoming_bucket_name                 = "swxsoc-pipeline-incoming"
    s3_server_access_logs_bucket_name    = "swxsoc-pipeline-s3-server-access-logs"
    sorting_function_private_ecr_name    = "swxsoc_pipeline_sdc_aws_sorting_lambda"
    artifacts_function_private_ecr_name  = "swxsoc_pipeline_sdc_aws_artifacts_lambda"
    processing_function_private_ecr_name = "swxsoc_pipeline_sdc_aws_processing_lambda"
    concating_function_private_ecr_name  = "swxsoc_pipeline_sdc_aws_concating_lambda"
    docker_base_public_ecr_name          = "swxsoc-pipeline-docker-lambda-base"
    needs_concating                      = true
    enable_grafana_secret                = false
    comms_platform                       = "mattermost"
    enable_mattermost                    = true
    enable_processing_lambda             = false
    enable_sorting_lambda                = true
    enable_artifacts_lambda              = false
    enable_concating_lambda              = false
    adopt_existing_lambda_log_groups     = false
    sf_image_tag                         = "test-immutable-sha"
  }

  override_data {
    target = data.aws_vpc.default
    values = {
      id = "vpc-123456"
    }
  }

  override_data {
    target = data.aws_caller_identity.current
    values = {
      account_id = "123456789012"
    }
  }

  override_data {
    target = data.aws_secretsmanager_secret.mattermost[0]
    values = {
      arn = "arn:aws:secretsmanager:us-east-1:123456789012:secret:swxsoc/prod/swxsoc-pipeline/communications/mattermost"
      id  = "swxsoc/prod/swxsoc-pipeline/communications/mattermost"
      tags = {
        Environment = "Production"
        ManagedBy   = "external"
        Mission     = "swxsoc_pipeline"
        Service     = "communications"
      }
    }
  }

  override_data {
    target          = data.aws_secretsmanager_secret_version.mattermost[0]
    override_during = plan
    values = {
      secret_string = "{\"channel_id\":\"channel-123\",\"token\":\"token-123\"}"
    }
  }

  assert {
    condition     = local.is_production
    error_message = "Run this file under a prod-* workspace: TF_WORKSPACE=prod-test terraform test -filter=production.tftest.hcl"
  }

  assert {
    condition = (
      contains(keys(resource.aws_s3_bucket_lifecycle_configuration.versioned_buckets), "access-logs") &&
      length(resource.aws_s3_bucket_lifecycle_configuration.versioned_buckets) == length(resource.aws_s3_bucket_versioning.sdc_buckets) + 1
    )
    error_message = "Production should manage lifecycle rules for every mission bucket plus the access-log bucket."
  }

  assert {
    condition = alltrue([
      length([
        for rule in resource.aws_s3_bucket_lifecycle_configuration.versioned_buckets["access-logs"].rule : rule
        if length(rule.noncurrent_version_expiration) > 0 && rule.noncurrent_version_expiration[0].noncurrent_days == 30
      ]) == 1,
      length([
        for rule in resource.aws_s3_bucket_lifecycle_configuration.versioned_buckets["access-logs"].rule : rule
        if length(rule.expiration) > 0 && rule.expiration[0].expired_object_delete_marker == true &&
        length(rule.abort_incomplete_multipart_upload) > 0 && rule.abort_incomplete_multipart_upload[0].days_after_initiation == 7
      ]) == 1,
    ])
    error_message = "The production access-log bucket should get the same noncurrent-version expiry and cleanup rules as the mission buckets."
  }

  assert {
    condition = (
      resource.aws_sns_topic.pipeline_alerts[0].name == "swxsoc-pipeline-pipeline-alerts" &&
      resource.aws_cloudwatch_composite_alarm.pipeline_unhealthy[0].alarm_name == "swxsoc-pipeline-pipeline-unhealthy" &&
      resource.aws_cloudwatch_dashboard.pipeline[0].dashboard_name == "swxsoc-pipeline-pipeline" &&
      resource.aws_lambda_function.pipeline_reconciliation[0].function_name == "swxsoc_pipeline_pipeline_reconciliation" &&
      resource.aws_lambda_function.pipeline_reconciliation[0].environment[0].variables["ENVIRONMENT"] == "prod" &&
      resource.aws_lambda_function.pipeline_reconciliation[0].environment[0].variables["INCOMING_BUCKET"] == "swxsoc-pipeline-incoming" &&
      resource.aws_lambda_function.pipeline_reconciliation[0].environment[0].variables["METRIC_NAMESPACE"] == "SWxSOC/Pipeline/prod-swxsoc-pipeline" &&
      keys(local.monitored_lambdas) == ["sorting"]
    )
    error_message = "Production health resources should carry the unprefixed mission names and the prod metric namespace."
  }

  assert {
    condition = (
      length(resource.aws_db_instance.timeseries) == 0 &&
      length(resource.aws_security_group.timeseries_db_sg) == 0 &&
      length(resource.aws_secretsmanager_secret.timeseries_admin) == 0 &&
      length(resource.aws_secretsmanager_secret.timeseries_readonly) == 0
    )
    error_message = "A mission gets no time-series database unless it turns the flag on."
  }

  assert {
    condition = (
      length(resource.aws_ecr_repository.mcp_server) == 0 &&
      length(resource.aws_security_group.mcp_server) == 0 &&
      length(resource.aws_secretsmanager_secret.mcp_server_service) == 0 &&
      length(resource.aws_secretsmanager_secret.mcp_server_oauth) == 0 &&
      length(resource.aws_apigatewayv2_api.mcp_server) == 0 &&
      length(resource.aws_apigatewayv2_stage.mcp_server) == 0 &&
      length(resource.aws_lambda_function.mcp_server) == 0 &&
      length(resource.aws_cloudwatch_log_group.mcp_server) == 0 &&
      output.mcp_server_url == null &&
      output.mcp_server_oauth_callback_url == null
    )
    error_message = "A mission gets no MCP server unless it turns the flag on."
  }

  assert {
    condition     = resource.aws_db_instance.rds_instance.engine_version == "17"
    error_message = "A new MetaTracker database should be created on Postgres 17 unless its mission sets another version."
  }
}

# A mission that turns the flag on gets a second, hardened Postgres instance
# in production, reachable by the mission Lambdas and the operator prefix list.
run "plan_production_timeseries_database" {
  command = plan

  variables {
    deployment_region                    = "us-east-1"
    mission_name                         = "swxsoc_pipeline"
    instrument_names                     = ["reach"]
    include_craft_instrument             = false
    valid_data_levels                    = ["raw", "l0", "l1"]
    timestream_database_name             = "swxsoc_pipeline_sdc_aws_logs"
    timestream_s3_logs_table_name        = "swxsoc_pipeline_sdc_aws_s3_bucket_log_table"
    incoming_bucket_name                 = "swxsoc-pipeline-incoming"
    s3_server_access_logs_bucket_name    = "swxsoc-pipeline-s3-server-access-logs"
    sorting_function_private_ecr_name    = "swxsoc_pipeline_sdc_aws_sorting_lambda"
    artifacts_function_private_ecr_name  = "swxsoc_pipeline_sdc_aws_artifacts_lambda"
    processing_function_private_ecr_name = "swxsoc_pipeline_sdc_aws_processing_lambda"
    concating_function_private_ecr_name  = "swxsoc_pipeline_sdc_aws_concating_lambda"
    docker_base_public_ecr_name          = "swxsoc-pipeline-docker-lambda-base"
    needs_concating                      = true
    enable_grafana_secret                = false
    comms_platform                       = "mattermost"
    enable_mattermost                    = true
    enable_processing_lambda             = false
    enable_sorting_lambda                = true
    enable_artifacts_lambda              = false
    enable_concating_lambda              = false
    adopt_existing_lambda_log_groups     = false
    sf_image_tag                         = "test-immutable-sha"
    rds_operator_prefix_list_name        = "swxsoc-rds-operator-access"
    enable_timeseries_database           = true
    rds_public_environments              = ["prod"]
    rds_additional_security_group_ids    = ["sg-0123456789abcdef0"]
  }

  override_data {
    target = data.aws_vpc.default
    values = {
      id = "vpc-123456"
    }
  }

  override_data {
    target = data.aws_caller_identity.current
    values = {
      account_id = "123456789012"
    }
  }

  override_data {
    target = data.aws_secretsmanager_secret.mattermost[0]
    values = {
      arn = "arn:aws:secretsmanager:us-east-1:123456789012:secret:swxsoc/prod/swxsoc-pipeline/communications/mattermost"
      id  = "swxsoc/prod/swxsoc-pipeline/communications/mattermost"
      tags = {
        Environment = "Production"
        ManagedBy   = "external"
        Mission     = "swxsoc_pipeline"
        Service     = "communications"
      }
    }
  }

  override_data {
    target          = data.aws_secretsmanager_secret_version.mattermost[0]
    override_during = plan
    values = {
      secret_string = "{\"channel_id\":\"channel-123\",\"token\":\"token-123\"}"
    }
  }

  override_data {
    target = data.aws_ec2_managed_prefix_list.rds_operators[0]
    values = {
      id   = "pl-0123456789abcdef0"
      name = "swxsoc-rds-operator-access"
    }
  }

  assert {
    condition = (
      length(resource.aws_db_instance.timeseries) == 1 &&
      resource.aws_db_instance.timeseries[0].identifier == "prod-swxsoc-pipeline-timeseries-db" &&
      resource.aws_db_instance.timeseries[0].db_name == "swxsoc_pipeline_timeseries" &&
      resource.aws_db_instance.timeseries[0].engine_version == "17" &&
      resource.aws_db_instance.timeseries[0].instance_class == "db.t4g.small" &&
      resource.aws_db_instance.timeseries[0].storage_type == "gp3" &&
      resource.aws_db_instance.timeseries[0].allocated_storage == 50 &&
      resource.aws_db_instance.timeseries[0].max_allocated_storage == 200
    )
    error_message = "The time-series database should be a separate Postgres 17 instance with the default size."
  }

  assert {
    condition = (
      resource.aws_db_instance.timeseries[0].storage_encrypted == true &&
      resource.aws_db_instance.timeseries[0].backup_retention_period == 7 &&
      resource.aws_db_instance.timeseries[0].deletion_protection == true &&
      resource.aws_db_instance.timeseries[0].skip_final_snapshot == false &&
      resource.aws_db_instance.timeseries[0].final_snapshot_identifier == "prod-swxsoc-pipeline-timeseries-db-final"
    )
    error_message = "The time-series database should be encrypted, backed up daily, and protected from deletion with a final snapshot."
  }

  assert {
    condition     = resource.aws_db_instance.timeseries[0].iam_database_authentication_enabled == true
    error_message = "The time-series database should accept IAM database authentication."
  }

  assert {
    condition = (
      resource.aws_secretsmanager_secret.timeseries_admin[0].name == "swxsoc/prod/swxsoc-pipeline/timeseries/rds" &&
      resource.aws_secretsmanager_secret.timeseries_readonly[0].name == "swxsoc/prod/swxsoc-pipeline/timeseries/mcp-readonly"
    )
    error_message = "The owner and read-only secrets should sit under the mission-first timeseries path."
  }

  assert {
    condition = (
      length([
        for rule in resource.aws_security_group.timeseries_db_sg[0].ingress : rule
        if contains(coalesce(rule.prefix_list_ids, []), "pl-0123456789abcdef0") && rule.from_port == 5432 && rule.to_port == 5432
      ]) == 1 &&
      length([
        for rule in resource.aws_security_group.timeseries_db_sg[0].ingress : rule
        if length(coalesce(rule.cidr_blocks, [])) > 0
      ]) == 0
    )
    error_message = "The time-series database should admit the operator prefix list on 5432 and no CIDR blocks."
  }

  assert {
    condition     = resource.aws_db_instance.timeseries[0].publicly_accessible
    error_message = "A listed environment's time-series database should keep its public endpoint."
  }

  assert {
    condition = length([
      for rule in resource.aws_security_group.timeseries_db_sg[0].ingress : rule
      if rule.description == "Hosts in the VPC that operators connect through" && rule.from_port == 5432 && rule.to_port == 5432 && contains(coalesce(rule.security_groups, []), "sg-0123456789abcdef0")
    ]) == 1
    error_message = "The time-series database should admit the hosts that operators connect through on 5432."
  }

  assert {
    condition     = resource.aws_db_instance.rds_instance.db_name == "swxsoc_pipeline_db"
    error_message = "Turning on the time-series database must leave the MetaTracker database as it is."
  }
}

# enable_mcp_server alone creates what can exist before an image does: the
# repository, the secrets, the security group and the HTTP API, whose address
# is the OAuth callback. There is no function and nothing is routed to one.
run "plan_production_mcp_server_before_image" {
  command = plan

  variables {
    deployment_region                    = "us-east-1"
    mission_name                         = "swxsoc_pipeline"
    instrument_names                     = ["reach"]
    include_craft_instrument             = false
    valid_data_levels                    = ["raw", "l0", "l1"]
    timestream_database_name             = "swxsoc_pipeline_sdc_aws_logs"
    timestream_s3_logs_table_name        = "swxsoc_pipeline_sdc_aws_s3_bucket_log_table"
    incoming_bucket_name                 = "swxsoc-pipeline-incoming"
    s3_server_access_logs_bucket_name    = "swxsoc-pipeline-s3-server-access-logs"
    sorting_function_private_ecr_name    = "swxsoc_pipeline_sdc_aws_sorting_lambda"
    artifacts_function_private_ecr_name  = "swxsoc_pipeline_sdc_aws_artifacts_lambda"
    processing_function_private_ecr_name = "swxsoc_pipeline_sdc_aws_processing_lambda"
    concating_function_private_ecr_name  = "swxsoc_pipeline_sdc_aws_concating_lambda"
    docker_base_public_ecr_name          = "swxsoc-pipeline-docker-lambda-base"
    needs_concating                      = true
    enable_grafana_secret                = false
    comms_platform                       = "mattermost"
    enable_mattermost                    = true
    enable_processing_lambda             = false
    enable_sorting_lambda                = true
    enable_artifacts_lambda              = false
    enable_concating_lambda              = false
    adopt_existing_lambda_log_groups     = false
    sf_image_tag                         = "test-immutable-sha"
    rds_operator_prefix_list_name        = "swxsoc-rds-operator-access"
    enable_timeseries_database           = true
    enable_mcp_server                    = true
    mcp_server_oauth_allowed_groups      = ["example-org"]
  }

  override_data {
    target = data.aws_vpc.default
    values = {
      id = "vpc-123456"
    }
  }

  override_data {
    target = data.aws_caller_identity.current
    values = {
      account_id = "123456789012"
    }
  }

  override_data {
    target = data.aws_secretsmanager_secret.mattermost[0]
    values = {
      arn = "arn:aws:secretsmanager:us-east-1:123456789012:secret:swxsoc/prod/swxsoc-pipeline/communications/mattermost"
      id  = "swxsoc/prod/swxsoc-pipeline/communications/mattermost"
      tags = {
        Environment = "Production"
        ManagedBy   = "external"
        Mission     = "swxsoc_pipeline"
        Service     = "communications"
      }
    }
  }

  override_data {
    target          = data.aws_secretsmanager_secret_version.mattermost[0]
    override_during = plan
    values = {
      secret_string = "{\"channel_id\":\"channel-123\",\"token\":\"token-123\"}"
    }
  }

  override_data {
    target = data.aws_ec2_managed_prefix_list.rds_operators[0]
    values = {
      id   = "pl-0123456789abcdef0"
      name = "swxsoc-rds-operator-access"
    }
  }

  assert {
    condition = (
      length(resource.aws_ecr_repository.mcp_server) == 1 &&
      resource.aws_ecr_repository.mcp_server[0].name == "swxsoc_pipeline_sdc_aws_mcp_server" &&
      resource.aws_ecr_repository.mcp_server[0].image_tag_mutability == "MUTABLE" &&
      resource.aws_ecr_repository.mcp_server[0].tags["Service"] == "mcp" &&
      jsondecode(resource.aws_ecr_lifecycle_policy.mcp_server[0].policy).rules[0].selection.countNumber == 15
    )
    error_message = "The MCP server should get its own ECR repository, named for the mission, with the standard lifecycle policy."
  }

  assert {
    condition = (
      resource.aws_secretsmanager_secret.mcp_server_service[0].name == "swxsoc/prod/swxsoc-pipeline/mcp/service" &&
      resource.aws_secretsmanager_secret.mcp_server_oauth[0].name == "swxsoc/prod/swxsoc-pipeline/mcp/oauth" &&
      length(resource.aws_secretsmanager_secret_version.mcp_server_service) == 1 &&
      length(data.aws_secretsmanager_secret_version.mcp_server_oauth) == 0
    )
    error_message = "The MCP server secrets should sit under the mission-first mcp path, and the hand-set OAuth secret should not be read before the function is wanted."
  }

  assert {
    condition = (
      length(resource.aws_security_group.mcp_server) == 1 &&
      length(resource.aws_security_group.mcp_server[0].ingress) == 0 &&
      length(resource.aws_security_group.mcp_server[0].egress) == 2 &&
      toset([for rule in resource.aws_security_group.mcp_server[0].egress : rule.from_port]) == toset([443, 5432]) &&
      alltrue([
        for rule in resource.aws_security_group.mcp_server[0].egress :
        rule.protocol == "tcp" && rule.from_port == rule.to_port
      ])
    )
    error_message = "The function's security group should admit nothing and allow outbound HTTPS and Postgres only."
  }

  assert {
    condition = (
      resource.aws_apigatewayv2_api.mcp_server[0].name == "prod-swxsoc-pipeline-mcp-server" &&
      resource.aws_apigatewayv2_api.mcp_server[0].protocol_type == "HTTP" &&
      resource.aws_apigatewayv2_api.mcp_server[0].disable_execute_api_endpoint == false &&
      resource.aws_apigatewayv2_stage.mcp_server[0].name == "$default" &&
      resource.aws_apigatewayv2_stage.mcp_server[0].auto_deploy == true &&
      resource.aws_apigatewayv2_stage.mcp_server[0].default_route_settings[0].throttling_rate_limit == 10 &&
      resource.aws_apigatewayv2_stage.mcp_server[0].default_route_settings[0].throttling_burst_limit == 20 &&
      length(resource.aws_apigatewayv2_stage.mcp_server[0].access_log_settings) == 1 &&
      resource.aws_cloudwatch_log_group.mcp_server_api[0].name == "/aws/vendedlogs/apigateway/prod-swxsoc-pipeline-mcp-server" &&
      resource.aws_cloudwatch_log_group.mcp_server_api[0].retention_in_days == 90
    )
    error_message = "The HTTP API should exist with a throttled, access-logged $default stage before the function does."
  }

  assert {
    condition = (
      length(resource.aws_lambda_function.mcp_server) == 0 &&
      length(resource.aws_iam_role.mcp_server) == 0 &&
      length(resource.aws_cloudwatch_log_group.mcp_server) == 0 &&
      length(resource.aws_apigatewayv2_integration.mcp_server) == 0 &&
      length(resource.aws_apigatewayv2_route.mcp_server) == 0 &&
      length(resource.aws_lambda_permission.mcp_server_api) == 0 &&
      length(resource.aws_apigatewayv2_domain_name.mcp_server) == 0
    )
    error_message = "Without enable_mcp_lambda there should be no function, role, log group, integration, route or invoke permission."
  }

  assert {
    condition = (
      output.mcp_server_api_endpoint == "https://mockapi123.execute-api.us-east-1.amazonaws.com" &&
      output.mcp_server_url == "https://mockapi123.execute-api.us-east-1.amazonaws.com/mcp" &&
      output.mcp_server_oauth_callback_url == "https://mockapi123.execute-api.us-east-1.amazonaws.com/mcp/auth/callback" &&
      output.mcp_server_domain_target == null
    )
    error_message = "The outputs should give the API's own address as the client URL and the OAuth callback before any function exists."
  }
}

# With both flags and an image tag the mission gets the function, in the VPC
# under its own security group, and the API forwards /mcp and nothing else.
run "plan_production_mcp_server" {
  command = plan

  variables {
    deployment_region                    = "us-east-1"
    mission_name                         = "swxsoc_pipeline"
    instrument_names                     = ["reach"]
    include_craft_instrument             = false
    valid_data_levels                    = ["raw", "l0", "l1"]
    timestream_database_name             = "swxsoc_pipeline_sdc_aws_logs"
    timestream_s3_logs_table_name        = "swxsoc_pipeline_sdc_aws_s3_bucket_log_table"
    incoming_bucket_name                 = "swxsoc-pipeline-incoming"
    s3_server_access_logs_bucket_name    = "swxsoc-pipeline-s3-server-access-logs"
    sorting_function_private_ecr_name    = "swxsoc_pipeline_sdc_aws_sorting_lambda"
    artifacts_function_private_ecr_name  = "swxsoc_pipeline_sdc_aws_artifacts_lambda"
    processing_function_private_ecr_name = "swxsoc_pipeline_sdc_aws_processing_lambda"
    concating_function_private_ecr_name  = "swxsoc_pipeline_sdc_aws_concating_lambda"
    docker_base_public_ecr_name          = "swxsoc-pipeline-docker-lambda-base"
    needs_concating                      = true
    enable_grafana_secret                = false
    comms_platform                       = "mattermost"
    enable_mattermost                    = true
    enable_processing_lambda             = false
    enable_sorting_lambda                = true
    enable_artifacts_lambda              = false
    enable_concating_lambda              = false
    adopt_existing_lambda_log_groups     = false
    sf_image_tag                         = "test-immutable-sha"
    rds_operator_prefix_list_name        = "swxsoc-rds-operator-access"
    enable_timeseries_database           = true
    enable_mcp_server                    = true
    enable_mcp_lambda                    = true
    mcp_image_tag                        = "test-immutable-sha"
    mcp_server_oauth_allowed_groups      = ["example-org", "other-org"]
  }

  override_data {
    target = data.aws_vpc.default
    values = {
      id = "vpc-123456"
    }
  }

  override_data {
    target = data.aws_caller_identity.current
    values = {
      account_id = "123456789012"
    }
  }

  override_data {
    target = data.aws_secretsmanager_secret.mattermost[0]
    values = {
      arn = "arn:aws:secretsmanager:us-east-1:123456789012:secret:swxsoc/prod/swxsoc-pipeline/communications/mattermost"
      id  = "swxsoc/prod/swxsoc-pipeline/communications/mattermost"
      tags = {
        Environment = "Production"
        ManagedBy   = "external"
        Mission     = "swxsoc_pipeline"
        Service     = "communications"
      }
    }
  }

  override_data {
    target          = data.aws_secretsmanager_secret_version.mattermost[0]
    override_during = plan
    values = {
      secret_string = "{\"channel_id\":\"channel-123\",\"token\":\"token-123\"}"
    }
  }

  override_data {
    target = data.aws_ec2_managed_prefix_list.rds_operators[0]
    values = {
      id   = "pl-0123456789abcdef0"
      name = "swxsoc-rds-operator-access"
    }
  }

  override_data {
    target          = data.aws_secretsmanager_secret_version.mcp_server_oauth[0]
    override_during = plan
    values = {
      secret_string = "{\"client_id\":\"client-id-123\",\"client_secret\":\"client-secret-123\"}"
    }
  }

  assert {
    condition = (
      length(resource.aws_lambda_function.mcp_server) == 1 &&
      resource.aws_lambda_function.mcp_server[0].function_name == "swxsoc_pipeline_sdc_aws_mcp_server_function" &&
      resource.aws_lambda_function.mcp_server[0].package_type == "Image" &&
      resource.aws_lambda_function.mcp_server[0].image_uri == "123456789012.dkr.ecr.us-east-1.amazonaws.com/mock-repository:test-immutable-sha" &&
      resource.aws_lambda_function.mcp_server[0].memory_size == 1024 &&
      resource.aws_lambda_function.mcp_server[0].timeout == 30 &&
      resource.aws_lambda_function.mcp_server[0].reserved_concurrent_executions == 10 &&
      resource.aws_lambda_function.mcp_server[0].tags["Service"] == "mcp" &&
      resource.aws_iam_role.mcp_server[0].name == "swxsoc_pipeline_mcp_server_role"
    )
    error_message = "The MCP server should be one image Lambda named after its repository, with the default size, the longest timeout an HTTP API can use and a cap on how many copies run at once."
  }

  assert {
    condition = (
      resource.aws_cloudwatch_log_group.mcp_server[0].name == "/aws/lambda/swxsoc_pipeline_sdc_aws_mcp_server_function" &&
      resource.aws_cloudwatch_log_group.mcp_server[0].retention_in_days == 90 &&
      resource.aws_cloudwatch_log_group.mcp_server[0].tags["Service"] == "mcp"
    )
    error_message = "The function should get a retained, tagged log group."
  }

  assert {
    condition = (
      resource.aws_iam_role_policy.mcp_server[0].name == "mcp-server" &&
      strcontains(resource.aws_iam_role.mcp_server[0].assume_role_policy, "lambda.amazonaws.com")
    )
    error_message = "The function should run under its own Lambda role with one inline policy."
  }

  assert {
    condition = (
      resource.aws_lambda_function.mcp_server[0].environment[0].variables["AWS_LWA_PORT"] == "8000" &&
      resource.aws_lambda_function.mcp_server[0].environment[0].variables["AWS_LWA_READINESS_CHECK_PATH"] == "/mcp/auth/status" &&
      resource.aws_lambda_function.mcp_server[0].environment[0].variables["AWS_LWA_ASYNC_INIT"] == "true" &&
      resource.aws_lambda_function.mcp_server[0].environment[0].variables["SERVER_HOST"] == "0.0.0.0" &&
      resource.aws_lambda_function.mcp_server[0].environment[0].variables["SERVER_PORT"] == "8000" &&
      resource.aws_lambda_function.mcp_server[0].environment[0].variables["MCP_BASE_PATH"] == "/mcp" &&
      resource.aws_lambda_function.mcp_server[0].environment[0].variables["MCP_STATELESS_HTTP"] == "true" &&
      resource.aws_lambda_function.mcp_server[0].environment[0].variables["SESSION_BACKEND"] == "postgres" &&
      resource.aws_lambda_function.mcp_server[0].environment[0].variables["ACCEPT_PROVIDER_TOKENS"] == "false" &&
      resource.aws_lambda_function.mcp_server[0].environment[0].variables["TOKEN_TTL_DAYS_MAX"] == "90" &&
      resource.aws_lambda_function.mcp_server[0].environment[0].variables["FILE_SERVING_ENABLED"] == "false" &&
      resource.aws_lambda_function.mcp_server[0].environment[0].variables["MPLCONFIGDIR"] == "/tmp/matplotlib" &&
      resource.aws_lambda_function.mcp_server[0].environment[0].variables["MISSION_NAME"] == "SWXSOC_PIPELINE" &&
      resource.aws_lambda_function.mcp_server[0].environment[0].variables["MCP_SERVER_NAME"] == "swxsoc-pipeline-mcp-server" &&
      resource.aws_lambda_function.mcp_server[0].environment[0].variables["ENABLED_TOOLS"] == "execute_sql,make_plot,mission_assistant" &&
      resource.aws_lambda_function.mcp_server[0].environment[0].variables["QUERY_TIMEOUT"] == "15" &&
      resource.aws_lambda_function.mcp_server[0].environment[0].variables["DB_TIMEOUT"] == "10"
    )
    error_message = "The function environment should configure the Lambda Web Adapter, let a slow start finish inside the first request, and run the server stateless, with sessions in Postgres and the read-only role's own query timeout, which is under the API's."
  }

  assert {
    condition = (
      resource.aws_lambda_function.mcp_server[0].environment[0].variables["OAUTH_PROVIDER_TYPE"] == "github" &&
      resource.aws_lambda_function.mcp_server[0].environment[0].variables["OAUTH_PROVIDER_URL"] == "https://github.com/login/oauth" &&
      resource.aws_lambda_function.mcp_server[0].environment[0].variables["OAUTH_ALLOWED_GROUPS"] == "example-org,other-org" &&
      nonsensitive(resource.aws_lambda_function.mcp_server[0].environment[0].variables["OAUTH_CLIENT_ID"]) == "client-id-123" &&
      nonsensitive(resource.aws_lambda_function.mcp_server[0].environment[0].variables["OAUTH_CLIENT_SECRET"]) == "client-secret-123" &&
      resource.aws_lambda_function.mcp_server[0].environment[0].variables["SERVER_URL"] == "https://mockapi123.execute-api.us-east-1.amazonaws.com" &&
      resource.aws_lambda_function.mcp_server[0].environment[0].variables["OAUTH_REDIRECT_URI"] == "https://mockapi123.execute-api.us-east-1.amazonaws.com/mcp/auth/callback"
    )
    error_message = "Sign-in should use the hand-set OAuth client, GitHub's OAuth issuer and a literal callback on the API's own address."
  }

  assert {
    condition = (
      resource.aws_lambda_function.mcp_server[0].environment[0].variables["TOKEN_DB_NAME"] == "swxsoc_pipeline_mcp" &&
      resource.aws_lambda_function.mcp_server[0].environment[0].variables["TOKEN_DB_USER"] == "token_manager" &&
      resource.aws_lambda_function.mcp_server[0].environment[0].variables["DB_USER"] == "mcp_readonly" &&
      resource.aws_lambda_function.mcp_server[0].environment[0].variables["VALID_DATABASES"] == "swxsoc_pipeline_timeseries" &&
      resource.aws_lambda_function.mcp_server[0].environment[0].variables["DEFAULT_DATABASE"] == "swxsoc_pipeline_timeseries" &&
      alltrue([
        for key in ["TOKEN_DB_HOST", "TOKEN_DB_PORT", "TOKEN_DB_PASSWORD", "SESSION_SECRET_KEY", "DB_HOST", "DB_PORT", "DB_PASSWORD"] :
        contains(keys(resource.aws_lambda_function.mcp_server[0].environment[0].variables), key)
      ]) &&
      length(resource.aws_lambda_function.mcp_server[0].environment[0].variables) == 36
    )
    error_message = "The function should read the time-series database as mcp_readonly and keep its tokens in the mission's _mcp database as token_manager."
  }

  assert {
    condition = (
      length(resource.aws_lambda_function.mcp_server[0].vpc_config) == 1 &&
      tolist(resource.aws_lambda_function.mcp_server[0].vpc_config[0].subnet_ids) == tolist(["subnet-0972d4965ef8eb1e8", "subnet-0e24325c69b9a1f74"]) &&
      length(resource.aws_lambda_function.mcp_server[0].vpc_config[0].security_group_ids) == 1 &&
      length(resource.aws_security_group.mcp_server[0].ingress) == 0 &&
      strcontains(resource.aws_iam_role_policy.mcp_server[0].policy, "ec2:CreateNetworkInterface") &&
      !strcontains(resource.aws_iam_role_policy.mcp_server[0].policy, "secretsmanager:") &&
      !strcontains(resource.aws_iam_role_policy.mcp_server[0].policy, "kms:")
    )
    error_message = "The function should sit in the Lambda subnets under its one dedicated security group, and its role should manage network interfaces but read no secrets."
  }

  assert {
    condition = (
      length([
        for rule in resource.aws_security_group.timeseries_db_sg[0].ingress : rule
        if rule.description == "MCP server function" && rule.from_port == 5432 && rule.to_port == 5432
      ]) == 1 &&
      length([
        for rule in resource.aws_security_group.timeseries_db_sg[0].ingress : rule
        if length(coalesce(rule.cidr_blocks, [])) > 0
      ]) == 0
    )
    error_message = "The time-series database should admit the MCP server function by security group, and still no CIDR blocks."
  }

  assert {
    condition = (
      toset(keys(resource.aws_apigatewayv2_route.mcp_server)) == toset(["ANY /mcp", "ANY /mcp/{proxy+}"]) &&
      resource.aws_apigatewayv2_route.mcp_server["ANY /mcp"].route_key == "ANY /mcp" &&
      resource.aws_apigatewayv2_route.mcp_server["ANY /mcp/{proxy+}"].route_key == "ANY /mcp/{proxy+}" &&
      resource.aws_apigatewayv2_integration.mcp_server[0].integration_type == "AWS_PROXY" &&
      resource.aws_apigatewayv2_integration.mcp_server[0].payload_format_version == "2.0" &&
      resource.aws_apigatewayv2_integration.mcp_server[0].timeout_milliseconds == 30000 &&
      resource.aws_lambda_permission.mcp_server_api[0].principal == "apigateway.amazonaws.com" &&
      resource.aws_lambda_permission.mcp_server_api[0].action == "lambda:InvokeFunction" &&
      resource.aws_lambda_permission.mcp_server_api[0].source_arn == "arn:aws:execute-api:us-east-1:123456789012:mockapi123/*"
    )
    error_message = "The API should forward exactly /mcp and /mcp/{proxy+} to the function as a Lambda proxy integration with the longest timeout, and only this API may invoke it."
  }

  assert {
    condition = (
      resource.aws_apigatewayv2_api.mcp_server[0].disable_execute_api_endpoint == false &&
      length(resource.aws_apigatewayv2_domain_name.mcp_server) == 0 &&
      length(resource.aws_apigatewayv2_api_mapping.mcp_server) == 0 &&
      length(resource.aws_route53_record.mcp_server) == 0 &&
      output.mcp_server_url == "https://mockapi123.execute-api.us-east-1.amazonaws.com/mcp" &&
      output.mcp_server_domain_target == null
    )
    error_message = "Without a hostname and certificate there should be no custom domain and the API's own endpoint should answer."
  }
  assert {
    condition = (
      length(data.aws_secretsmanager_secret_version.mcp_server_dev_metatracker) == 0 &&
      length(resource.aws_secretsmanager_secret.metatracker_readonly) == 0
    )
    error_message = "With the default data source the function should read no development MetaTracker secret."
  }
}

# With mcp_server_data_source = "dev-metatracker" the function reads the
# development MetaTracker database with the credentials the development
# workspace stored. Its token store stays where it was, production creates
# none of the development half, and the production MetaTracker database still
# admits no MCP server.
run "plan_production_mcp_server_reads_dev_metatracker" {
  command = plan

  variables {
    deployment_region                    = "us-east-1"
    mission_name                         = "swxsoc_pipeline"
    instrument_names                     = ["reach"]
    include_craft_instrument             = false
    valid_data_levels                    = ["raw", "l0", "l1"]
    timestream_database_name             = "swxsoc_pipeline_sdc_aws_logs"
    timestream_s3_logs_table_name        = "swxsoc_pipeline_sdc_aws_s3_bucket_log_table"
    incoming_bucket_name                 = "swxsoc-pipeline-incoming"
    s3_server_access_logs_bucket_name    = "swxsoc-pipeline-s3-server-access-logs"
    sorting_function_private_ecr_name    = "swxsoc_pipeline_sdc_aws_sorting_lambda"
    artifacts_function_private_ecr_name  = "swxsoc_pipeline_sdc_aws_artifacts_lambda"
    processing_function_private_ecr_name = "swxsoc_pipeline_sdc_aws_processing_lambda"
    concating_function_private_ecr_name  = "swxsoc_pipeline_sdc_aws_concating_lambda"
    docker_base_public_ecr_name          = "swxsoc-pipeline-docker-lambda-base"
    needs_concating                      = true
    enable_grafana_secret                = false
    comms_platform                       = "mattermost"
    enable_mattermost                    = true
    enable_processing_lambda             = false
    enable_sorting_lambda                = true
    enable_artifacts_lambda              = false
    enable_concating_lambda              = false
    adopt_existing_lambda_log_groups     = false
    sf_image_tag                         = "test-immutable-sha"
    rds_operator_prefix_list_name        = "swxsoc-rds-operator-access"
    enable_timeseries_database           = true
    enable_mcp_server                    = true
    enable_mcp_lambda                    = true
    mcp_image_tag                        = "test-immutable-sha"
    mcp_server_oauth_allowed_groups      = ["example-org", "other-org"]
    mcp_server_data_source               = "dev-metatracker"
  }

  override_data {
    target = data.aws_vpc.default
    values = {
      id = "vpc-123456"
    }
  }

  override_data {
    target = data.aws_caller_identity.current
    values = {
      account_id = "123456789012"
    }
  }

  override_data {
    target = data.aws_secretsmanager_secret.mattermost[0]
    values = {
      arn = "arn:aws:secretsmanager:us-east-1:123456789012:secret:swxsoc/prod/swxsoc-pipeline/communications/mattermost"
      id  = "swxsoc/prod/swxsoc-pipeline/communications/mattermost"
      tags = {
        Environment = "Production"
        ManagedBy   = "external"
        Mission     = "swxsoc_pipeline"
        Service     = "communications"
      }
    }
  }

  override_data {
    target          = data.aws_secretsmanager_secret_version.mattermost[0]
    override_during = plan
    values = {
      secret_string = "{\"channel_id\":\"channel-123\",\"token\":\"token-123\"}"
    }
  }

  override_data {
    target = data.aws_ec2_managed_prefix_list.rds_operators[0]
    values = {
      id   = "pl-0123456789abcdef0"
      name = "swxsoc-rds-operator-access"
    }
  }

  override_data {
    target          = data.aws_secretsmanager_secret_version.mcp_server_oauth[0]
    override_during = plan
    values = {
      secret_string = "{\"client_id\":\"client-id-123\",\"client_secret\":\"client-secret-123\"}"
    }
  }

  override_data {
    target          = data.aws_secretsmanager_secret_version.mcp_server_dev_metatracker[0]
    override_during = plan
    values = {
      secret_string = "{\"username\":\"mcp_readonly\",\"password\":\"readonly-password-123\",\"host\":\"dev-db.example.test\",\"port\":5432,\"dbname\":\"dev_swxsoc_pipeline_db\",\"engine\":\"postgres\"}"
    }
  }

  assert {
    condition = (
      resource.aws_lambda_function.mcp_server[0].environment[0].variables["DB_HOST"] == "dev-db.example.test" &&
      resource.aws_lambda_function.mcp_server[0].environment[0].variables["DB_PORT"] == "5432" &&
      resource.aws_lambda_function.mcp_server[0].environment[0].variables["DB_USER"] == "mcp_readonly" &&
      nonsensitive(resource.aws_lambda_function.mcp_server[0].environment[0].variables["DB_PASSWORD"]) == "readonly-password-123" &&
      resource.aws_lambda_function.mcp_server[0].environment[0].variables["VALID_DATABASES"] == "dev_swxsoc_pipeline_db" &&
      resource.aws_lambda_function.mcp_server[0].environment[0].variables["DEFAULT_DATABASE"] == "dev_swxsoc_pipeline_db"
    )
    error_message = "The function should read the development MetaTracker database with the host, port, database, role and password from the development workspace's secret."
  }

  assert {
    condition = (
      resource.aws_lambda_function.mcp_server[0].environment[0].variables["TOKEN_DB_NAME"] == "swxsoc_pipeline_mcp" &&
      resource.aws_lambda_function.mcp_server[0].environment[0].variables["TOKEN_DB_USER"] == "token_manager" &&
      resource.aws_lambda_function.mcp_server[0].environment[0].variables["QUERY_TIMEOUT"] == "15" &&
      length(resource.aws_lambda_function.mcp_server[0].environment[0].variables) == 36
    )
    error_message = "Changing what the tools read should leave the token store, the query timeout and the number of settings as they were."
  }

  assert {
    condition = (
      length(resource.random_password.metatracker_readonly) == 0 &&
      length(resource.aws_secretsmanager_secret.metatracker_readonly) == 0 &&
      length(resource.aws_secretsmanager_secret_version.metatracker_readonly) == 0 &&
      length(data.aws_security_groups.mcp_server_function) == 0 &&
      length([
        for rule in resource.aws_security_group.rds_sg.ingress : rule
        if rule.description == "MCP server function"
      ]) == 0 &&
      length([
        for rule in resource.aws_security_group.timeseries_db_sg[0].ingress : rule
        if rule.description == "MCP server function"
      ]) == 1
    )
    error_message = "Production should create none of the development half, should not admit the function to its own MetaTracker database, and should keep admitting it to the time-series instance for the token store."
  }
}

# The secret the development workspace stores has to be complete: a plan with
# one that lacks the password is refused.
run "reject_mcp_server_dev_metatracker_incomplete_secret" {
  command = plan

  variables {
    deployment_region                    = "us-east-1"
    mission_name                         = "swxsoc_pipeline"
    instrument_names                     = ["reach"]
    include_craft_instrument             = false
    valid_data_levels                    = ["raw", "l0", "l1"]
    timestream_database_name             = "swxsoc_pipeline_sdc_aws_logs"
    timestream_s3_logs_table_name        = "swxsoc_pipeline_sdc_aws_s3_bucket_log_table"
    incoming_bucket_name                 = "swxsoc-pipeline-incoming"
    s3_server_access_logs_bucket_name    = "swxsoc-pipeline-s3-server-access-logs"
    sorting_function_private_ecr_name    = "swxsoc_pipeline_sdc_aws_sorting_lambda"
    artifacts_function_private_ecr_name  = "swxsoc_pipeline_sdc_aws_artifacts_lambda"
    processing_function_private_ecr_name = "swxsoc_pipeline_sdc_aws_processing_lambda"
    concating_function_private_ecr_name  = "swxsoc_pipeline_sdc_aws_concating_lambda"
    docker_base_public_ecr_name          = "swxsoc-pipeline-docker-lambda-base"
    needs_concating                      = true
    enable_grafana_secret                = false
    comms_platform                       = "mattermost"
    enable_mattermost                    = true
    enable_processing_lambda             = false
    enable_sorting_lambda                = true
    enable_artifacts_lambda              = false
    enable_concating_lambda              = false
    adopt_existing_lambda_log_groups     = false
    sf_image_tag                         = "test-immutable-sha"
    rds_operator_prefix_list_name        = "swxsoc-rds-operator-access"
    enable_timeseries_database           = true
    enable_mcp_server                    = true
    enable_mcp_lambda                    = true
    mcp_image_tag                        = "test-immutable-sha"
    mcp_server_oauth_allowed_groups      = ["example-org", "other-org"]
    mcp_server_data_source               = "dev-metatracker"
  }

  override_data {
    target = data.aws_vpc.default
    values = {
      id = "vpc-123456"
    }
  }

  override_data {
    target = data.aws_caller_identity.current
    values = {
      account_id = "123456789012"
    }
  }

  override_data {
    target = data.aws_secretsmanager_secret.mattermost[0]
    values = {
      arn = "arn:aws:secretsmanager:us-east-1:123456789012:secret:swxsoc/prod/swxsoc-pipeline/communications/mattermost"
      id  = "swxsoc/prod/swxsoc-pipeline/communications/mattermost"
      tags = {
        Environment = "Production"
        ManagedBy   = "external"
        Mission     = "swxsoc_pipeline"
        Service     = "communications"
      }
    }
  }

  override_data {
    target          = data.aws_secretsmanager_secret_version.mattermost[0]
    override_during = plan
    values = {
      secret_string = "{\"channel_id\":\"channel-123\",\"token\":\"token-123\"}"
    }
  }

  override_data {
    target = data.aws_ec2_managed_prefix_list.rds_operators[0]
    values = {
      id   = "pl-0123456789abcdef0"
      name = "swxsoc-rds-operator-access"
    }
  }

  override_data {
    target          = data.aws_secretsmanager_secret_version.mcp_server_oauth[0]
    override_during = plan
    values = {
      secret_string = "{\"client_id\":\"client-id-123\",\"client_secret\":\"client-secret-123\"}"
    }
  }

  override_data {
    target          = data.aws_secretsmanager_secret_version.mcp_server_dev_metatracker[0]
    override_during = plan
    values = {
      secret_string = "{\"username\":\"mcp_readonly\",\"host\":\"dev-db.example.test\",\"port\":5432,\"dbname\":\"dev_swxsoc_pipeline_db\",\"engine\":\"postgres\"}"
    }
  }

  expect_failures = [
    data.aws_secretsmanager_secret_version.mcp_server_dev_metatracker,
  ]
}

# Only the two known sources are accepted.
run "reject_unknown_mcp_server_data_source" {
  command = plan

  variables {
    deployment_region                    = "us-east-1"
    mission_name                         = "swxsoc_pipeline"
    instrument_names                     = ["reach"]
    include_craft_instrument             = false
    valid_data_levels                    = ["raw", "l0", "l1"]
    timestream_database_name             = "swxsoc_pipeline_sdc_aws_logs"
    timestream_s3_logs_table_name        = "swxsoc_pipeline_sdc_aws_s3_bucket_log_table"
    incoming_bucket_name                 = "swxsoc-pipeline-incoming"
    s3_server_access_logs_bucket_name    = "swxsoc-pipeline-s3-server-access-logs"
    sorting_function_private_ecr_name    = "swxsoc_pipeline_sdc_aws_sorting_lambda"
    artifacts_function_private_ecr_name  = "swxsoc_pipeline_sdc_aws_artifacts_lambda"
    processing_function_private_ecr_name = "swxsoc_pipeline_sdc_aws_processing_lambda"
    concating_function_private_ecr_name  = "swxsoc_pipeline_sdc_aws_concating_lambda"
    docker_base_public_ecr_name          = "swxsoc-pipeline-docker-lambda-base"
    needs_concating                      = true
    enable_grafana_secret                = false
    comms_platform                       = "mattermost"
    enable_mattermost                    = true
    enable_processing_lambda             = false
    enable_sorting_lambda                = true
    enable_artifacts_lambda              = false
    enable_concating_lambda              = false
    adopt_existing_lambda_log_groups     = false
    sf_image_tag                         = "test-immutable-sha"
    rds_operator_prefix_list_name        = "swxsoc-rds-operator-access"
    enable_timeseries_database           = true
    enable_mcp_server                    = true
    enable_mcp_lambda                    = true
    mcp_image_tag                        = "test-immutable-sha"
    mcp_server_oauth_allowed_groups      = ["example-org", "other-org"]
    mcp_server_data_source               = "metatracker"
  }

  override_data {
    target = data.aws_vpc.default
    values = {
      id = "vpc-123456"
    }
  }

  override_data {
    target = data.aws_caller_identity.current
    values = {
      account_id = "123456789012"
    }
  }

  override_data {
    target = data.aws_secretsmanager_secret.mattermost[0]
    values = {
      arn = "arn:aws:secretsmanager:us-east-1:123456789012:secret:swxsoc/prod/swxsoc-pipeline/communications/mattermost"
      id  = "swxsoc/prod/swxsoc-pipeline/communications/mattermost"
      tags = {
        Environment = "Production"
        ManagedBy   = "external"
        Mission     = "swxsoc_pipeline"
        Service     = "communications"
      }
    }
  }

  override_data {
    target          = data.aws_secretsmanager_secret_version.mattermost[0]
    override_during = plan
    values = {
      secret_string = "{\"channel_id\":\"channel-123\",\"token\":\"token-123\"}"
    }
  }

  override_data {
    target = data.aws_ec2_managed_prefix_list.rds_operators[0]
    values = {
      id   = "pl-0123456789abcdef0"
      name = "swxsoc-rds-operator-access"
    }
  }

  override_data {
    target          = data.aws_secretsmanager_secret_version.mcp_server_oauth[0]
    override_during = plan
    values = {
      secret_string = "{\"client_id\":\"client-id-123\",\"client_secret\":\"client-secret-123\"}"
    }
  }

  expect_failures = [
    var.mcp_server_data_source,
  ]
}

# A hostname and its certificate put the server on a custom domain: only that
# name answers, and the server's own URLs use it.
run "plan_production_mcp_server_custom_domain" {
  command = plan

  variables {
    deployment_region                    = "us-east-1"
    mission_name                         = "swxsoc_pipeline"
    instrument_names                     = ["reach"]
    include_craft_instrument             = false
    valid_data_levels                    = ["raw", "l0", "l1"]
    timestream_database_name             = "swxsoc_pipeline_sdc_aws_logs"
    timestream_s3_logs_table_name        = "swxsoc_pipeline_sdc_aws_s3_bucket_log_table"
    incoming_bucket_name                 = "swxsoc-pipeline-incoming"
    s3_server_access_logs_bucket_name    = "swxsoc-pipeline-s3-server-access-logs"
    sorting_function_private_ecr_name    = "swxsoc_pipeline_sdc_aws_sorting_lambda"
    artifacts_function_private_ecr_name  = "swxsoc_pipeline_sdc_aws_artifacts_lambda"
    processing_function_private_ecr_name = "swxsoc_pipeline_sdc_aws_processing_lambda"
    concating_function_private_ecr_name  = "swxsoc_pipeline_sdc_aws_concating_lambda"
    docker_base_public_ecr_name          = "swxsoc-pipeline-docker-lambda-base"
    needs_concating                      = true
    enable_grafana_secret                = false
    comms_platform                       = "mattermost"
    enable_mattermost                    = true
    enable_processing_lambda             = false
    enable_sorting_lambda                = true
    enable_artifacts_lambda              = false
    enable_concating_lambda              = false
    adopt_existing_lambda_log_groups     = false
    sf_image_tag                         = "test-immutable-sha"
    rds_operator_prefix_list_name        = "swxsoc-rds-operator-access"
    enable_timeseries_database           = true
    enable_mcp_server                    = true
    enable_mcp_lambda                    = true
    mcp_image_tag                        = "test-immutable-sha"
    mcp_server_oauth_allowed_groups      = ["example-org"]
    mcp_server_hostname                  = "mcp.example.test"
    mcp_server_certificate_arn           = "arn:aws:acm:us-east-1:123456789012:certificate/00000000-0000-0000-0000-000000000000"
  }

  override_data {
    target = data.aws_vpc.default
    values = {
      id = "vpc-123456"
    }
  }

  override_data {
    target = data.aws_caller_identity.current
    values = {
      account_id = "123456789012"
    }
  }

  override_data {
    target = data.aws_secretsmanager_secret.mattermost[0]
    values = {
      arn = "arn:aws:secretsmanager:us-east-1:123456789012:secret:swxsoc/prod/swxsoc-pipeline/communications/mattermost"
      id  = "swxsoc/prod/swxsoc-pipeline/communications/mattermost"
      tags = {
        Environment = "Production"
        ManagedBy   = "external"
        Mission     = "swxsoc_pipeline"
        Service     = "communications"
      }
    }
  }

  override_data {
    target          = data.aws_secretsmanager_secret_version.mattermost[0]
    override_during = plan
    values = {
      secret_string = "{\"channel_id\":\"channel-123\",\"token\":\"token-123\"}"
    }
  }

  override_data {
    target = data.aws_ec2_managed_prefix_list.rds_operators[0]
    values = {
      id   = "pl-0123456789abcdef0"
      name = "swxsoc-rds-operator-access"
    }
  }

  override_data {
    target          = data.aws_secretsmanager_secret_version.mcp_server_oauth[0]
    override_during = plan
    values = {
      secret_string = "{\"client_id\":\"client-id-123\",\"client_secret\":\"client-secret-123\"}"
    }
  }

  assert {
    condition = (
      length(resource.aws_apigatewayv2_domain_name.mcp_server) == 1 &&
      resource.aws_apigatewayv2_domain_name.mcp_server[0].domain_name == "mcp.example.test" &&
      resource.aws_apigatewayv2_domain_name.mcp_server[0].domain_name_configuration[0].endpoint_type == "REGIONAL" &&
      resource.aws_apigatewayv2_domain_name.mcp_server[0].domain_name_configuration[0].security_policy == "TLS_1_2" &&
      resource.aws_apigatewayv2_domain_name.mcp_server[0].domain_name_configuration[0].certificate_arn == "arn:aws:acm:us-east-1:123456789012:certificate/00000000-0000-0000-0000-000000000000" &&
      length(resource.aws_apigatewayv2_api_mapping.mcp_server) == 1 &&
      resource.aws_apigatewayv2_api.mcp_server[0].disable_execute_api_endpoint == true &&
      length(resource.aws_route53_record.mcp_server) == 0
    )
    error_message = "A hostname and certificate should create a regional TLS 1.2 custom domain mapped to the API, switch off the execute-api endpoint, and leave DNS alone when no zone is given."
  }

  assert {
    condition = (
      resource.aws_lambda_function.mcp_server[0].environment[0].variables["SERVER_URL"] == "https://mcp.example.test" &&
      resource.aws_lambda_function.mcp_server[0].environment[0].variables["OAUTH_REDIRECT_URI"] == "https://mcp.example.test/mcp/auth/callback" &&
      output.mcp_server_url == "https://mcp.example.test/mcp" &&
      output.mcp_server_oauth_callback_url == "https://mcp.example.test/mcp/auth/callback"
    )
    error_message = "With a custom domain the server URL, the OAuth callback and the outputs should all use the hostname."
  }
}

# The function cannot be created before an image tag names what to run.
run "reject_mcp_lambda_without_image_tag" {
  command = plan

  variables {
    deployment_region                    = "us-east-1"
    mission_name                         = "swxsoc_pipeline"
    instrument_names                     = ["reach"]
    include_craft_instrument             = false
    valid_data_levels                    = ["raw", "l0", "l1"]
    timestream_database_name             = "swxsoc_pipeline_sdc_aws_logs"
    timestream_s3_logs_table_name        = "swxsoc_pipeline_sdc_aws_s3_bucket_log_table"
    incoming_bucket_name                 = "swxsoc-pipeline-incoming"
    s3_server_access_logs_bucket_name    = "swxsoc-pipeline-s3-server-access-logs"
    sorting_function_private_ecr_name    = "swxsoc_pipeline_sdc_aws_sorting_lambda"
    artifacts_function_private_ecr_name  = "swxsoc_pipeline_sdc_aws_artifacts_lambda"
    processing_function_private_ecr_name = "swxsoc_pipeline_sdc_aws_processing_lambda"
    concating_function_private_ecr_name  = "swxsoc_pipeline_sdc_aws_concating_lambda"
    docker_base_public_ecr_name          = "swxsoc-pipeline-docker-lambda-base"
    needs_concating                      = true
    enable_grafana_secret                = false
    comms_platform                       = "mattermost"
    enable_mattermost                    = true
    enable_processing_lambda             = false
    enable_sorting_lambda                = true
    enable_artifacts_lambda              = false
    enable_concating_lambda              = false
    adopt_existing_lambda_log_groups     = false
    sf_image_tag                         = "test-immutable-sha"
    rds_operator_prefix_list_name        = "swxsoc-rds-operator-access"
    enable_timeseries_database           = true
    enable_mcp_server                    = true
    enable_mcp_lambda                    = true
    mcp_server_oauth_allowed_groups      = ["example-org"]
  }

  override_data {
    target = data.aws_vpc.default
    values = {
      id = "vpc-123456"
    }
  }

  override_data {
    target = data.aws_caller_identity.current
    values = {
      account_id = "123456789012"
    }
  }

  override_data {
    target = data.aws_secretsmanager_secret.mattermost[0]
    values = {
      arn = "arn:aws:secretsmanager:us-east-1:123456789012:secret:swxsoc/prod/swxsoc-pipeline/communications/mattermost"
      id  = "swxsoc/prod/swxsoc-pipeline/communications/mattermost"
      tags = {
        Environment = "Production"
        ManagedBy   = "external"
        Mission     = "swxsoc_pipeline"
        Service     = "communications"
      }
    }
  }

  override_data {
    target          = data.aws_secretsmanager_secret_version.mattermost[0]
    override_during = plan
    values = {
      secret_string = "{\"channel_id\":\"channel-123\",\"token\":\"token-123\"}"
    }
  }

  override_data {
    target = data.aws_ec2_managed_prefix_list.rds_operators[0]
    values = {
      id   = "pl-0123456789abcdef0"
      name = "swxsoc-rds-operator-access"
    }
  }

  override_data {
    target          = data.aws_secretsmanager_secret_version.mcp_server_oauth[0]
    override_during = plan
    values = {
      secret_string = "{\"client_id\":\"client-id-123\",\"client_secret\":\"client-secret-123\"}"
    }
  }

  expect_failures = [
    aws_lambda_function.mcp_server,
  ]
}

# The time-series database admits the function by security group, which only
# a function inside the VPC has.
run "reject_mcp_lambda_without_lambda_vpc" {
  command = plan

  variables {
    deployment_region                    = "us-east-1"
    mission_name                         = "swxsoc_pipeline"
    instrument_names                     = ["reach"]
    include_craft_instrument             = false
    valid_data_levels                    = ["raw", "l0", "l1"]
    timestream_database_name             = "swxsoc_pipeline_sdc_aws_logs"
    timestream_s3_logs_table_name        = "swxsoc_pipeline_sdc_aws_s3_bucket_log_table"
    incoming_bucket_name                 = "swxsoc-pipeline-incoming"
    s3_server_access_logs_bucket_name    = "swxsoc-pipeline-s3-server-access-logs"
    sorting_function_private_ecr_name    = "swxsoc_pipeline_sdc_aws_sorting_lambda"
    artifacts_function_private_ecr_name  = "swxsoc_pipeline_sdc_aws_artifacts_lambda"
    processing_function_private_ecr_name = "swxsoc_pipeline_sdc_aws_processing_lambda"
    concating_function_private_ecr_name  = "swxsoc_pipeline_sdc_aws_concating_lambda"
    docker_base_public_ecr_name          = "swxsoc-pipeline-docker-lambda-base"
    needs_concating                      = true
    enable_grafana_secret                = false
    comms_platform                       = "mattermost"
    enable_mattermost                    = true
    enable_processing_lambda             = false
    enable_sorting_lambda                = true
    enable_artifacts_lambda              = false
    enable_concating_lambda              = false
    adopt_existing_lambda_log_groups     = false
    sf_image_tag                         = "test-immutable-sha"
    rds_operator_prefix_list_name        = "swxsoc-rds-operator-access"
    enable_timeseries_database           = true
    enable_mcp_server                    = true
    enable_mcp_lambda                    = true
    mcp_image_tag                        = "test-immutable-sha"
    mcp_server_oauth_allowed_groups      = ["example-org"]
    enable_lambda_vpc                    = false
  }

  override_data {
    target = data.aws_vpc.default
    values = {
      id = "vpc-123456"
    }
  }

  override_data {
    target = data.aws_caller_identity.current
    values = {
      account_id = "123456789012"
    }
  }

  override_data {
    target = data.aws_secretsmanager_secret.mattermost[0]
    values = {
      arn = "arn:aws:secretsmanager:us-east-1:123456789012:secret:swxsoc/prod/swxsoc-pipeline/communications/mattermost"
      id  = "swxsoc/prod/swxsoc-pipeline/communications/mattermost"
      tags = {
        Environment = "Production"
        ManagedBy   = "external"
        Mission     = "swxsoc_pipeline"
        Service     = "communications"
      }
    }
  }

  override_data {
    target          = data.aws_secretsmanager_secret_version.mattermost[0]
    override_during = plan
    values = {
      secret_string = "{\"channel_id\":\"channel-123\",\"token\":\"token-123\"}"
    }
  }

  override_data {
    target = data.aws_ec2_managed_prefix_list.rds_operators[0]
    values = {
      id   = "pl-0123456789abcdef0"
      name = "swxsoc-rds-operator-access"
    }
  }

  override_data {
    target          = data.aws_secretsmanager_secret_version.mcp_server_oauth[0]
    override_during = plan
    values = {
      secret_string = "{\"client_id\":\"client-id-123\",\"client_secret\":\"client-secret-123\"}"
    }
  }

  expect_failures = [
    aws_lambda_function.mcp_server,
  ]
}

# The server reads the time-series database and keeps its tokens on the same
# instance, so it cannot be turned on alone.
run "reject_mcp_server_without_timeseries_database" {
  command = plan

  variables {
    deployment_region                    = "us-east-1"
    mission_name                         = "swxsoc_pipeline"
    instrument_names                     = ["reach"]
    include_craft_instrument             = false
    valid_data_levels                    = ["raw", "l0", "l1"]
    timestream_database_name             = "swxsoc_pipeline_sdc_aws_logs"
    timestream_s3_logs_table_name        = "swxsoc_pipeline_sdc_aws_s3_bucket_log_table"
    incoming_bucket_name                 = "swxsoc-pipeline-incoming"
    s3_server_access_logs_bucket_name    = "swxsoc-pipeline-s3-server-access-logs"
    sorting_function_private_ecr_name    = "swxsoc_pipeline_sdc_aws_sorting_lambda"
    artifacts_function_private_ecr_name  = "swxsoc_pipeline_sdc_aws_artifacts_lambda"
    processing_function_private_ecr_name = "swxsoc_pipeline_sdc_aws_processing_lambda"
    concating_function_private_ecr_name  = "swxsoc_pipeline_sdc_aws_concating_lambda"
    docker_base_public_ecr_name          = "swxsoc-pipeline-docker-lambda-base"
    needs_concating                      = true
    enable_grafana_secret                = false
    comms_platform                       = "mattermost"
    enable_mattermost                    = true
    enable_processing_lambda             = false
    enable_sorting_lambda                = true
    enable_artifacts_lambda              = false
    enable_concating_lambda              = false
    adopt_existing_lambda_log_groups     = false
    sf_image_tag                         = "test-immutable-sha"
    rds_operator_prefix_list_name        = "swxsoc-rds-operator-access"
    enable_timeseries_database           = false
    enable_mcp_server                    = true
    mcp_server_oauth_allowed_groups      = ["example-org"]
  }

  override_data {
    target = data.aws_vpc.default
    values = {
      id = "vpc-123456"
    }
  }

  override_data {
    target = data.aws_caller_identity.current
    values = {
      account_id = "123456789012"
    }
  }

  override_data {
    target = data.aws_secretsmanager_secret.mattermost[0]
    values = {
      arn = "arn:aws:secretsmanager:us-east-1:123456789012:secret:swxsoc/prod/swxsoc-pipeline/communications/mattermost"
      id  = "swxsoc/prod/swxsoc-pipeline/communications/mattermost"
      tags = {
        Environment = "Production"
        ManagedBy   = "external"
        Mission     = "swxsoc_pipeline"
        Service     = "communications"
      }
    }
  }

  override_data {
    target          = data.aws_secretsmanager_secret_version.mattermost[0]
    override_during = plan
    values = {
      secret_string = "{\"channel_id\":\"channel-123\",\"token\":\"token-123\"}"
    }
  }

  override_data {
    target = data.aws_ec2_managed_prefix_list.rds_operators[0]
    values = {
      id   = "pl-0123456789abcdef0"
      name = "swxsoc-rds-operator-access"
    }
  }

  expect_failures = [
    var.enable_mcp_server,
  ]
}

# enable_mcp_server creates the repository, secrets and API the function uses.
run "reject_mcp_lambda_without_mcp_server" {
  command = plan

  variables {
    deployment_region                    = "us-east-1"
    mission_name                         = "swxsoc_pipeline"
    instrument_names                     = ["reach"]
    include_craft_instrument             = false
    valid_data_levels                    = ["raw", "l0", "l1"]
    timestream_database_name             = "swxsoc_pipeline_sdc_aws_logs"
    timestream_s3_logs_table_name        = "swxsoc_pipeline_sdc_aws_s3_bucket_log_table"
    incoming_bucket_name                 = "swxsoc-pipeline-incoming"
    s3_server_access_logs_bucket_name    = "swxsoc-pipeline-s3-server-access-logs"
    sorting_function_private_ecr_name    = "swxsoc_pipeline_sdc_aws_sorting_lambda"
    artifacts_function_private_ecr_name  = "swxsoc_pipeline_sdc_aws_artifacts_lambda"
    processing_function_private_ecr_name = "swxsoc_pipeline_sdc_aws_processing_lambda"
    concating_function_private_ecr_name  = "swxsoc_pipeline_sdc_aws_concating_lambda"
    docker_base_public_ecr_name          = "swxsoc-pipeline-docker-lambda-base"
    needs_concating                      = true
    enable_grafana_secret                = false
    comms_platform                       = "mattermost"
    enable_mattermost                    = true
    enable_processing_lambda             = false
    enable_sorting_lambda                = true
    enable_artifacts_lambda              = false
    enable_concating_lambda              = false
    adopt_existing_lambda_log_groups     = false
    sf_image_tag                         = "test-immutable-sha"
    rds_operator_prefix_list_name        = "swxsoc-rds-operator-access"
    enable_timeseries_database           = true
    enable_mcp_server                    = false
    enable_mcp_lambda                    = true
    mcp_image_tag                        = "test-immutable-sha"
    mcp_server_oauth_allowed_groups      = ["example-org"]
  }

  override_data {
    target = data.aws_vpc.default
    values = {
      id = "vpc-123456"
    }
  }

  override_data {
    target = data.aws_caller_identity.current
    values = {
      account_id = "123456789012"
    }
  }

  override_data {
    target = data.aws_secretsmanager_secret.mattermost[0]
    values = {
      arn = "arn:aws:secretsmanager:us-east-1:123456789012:secret:swxsoc/prod/swxsoc-pipeline/communications/mattermost"
      id  = "swxsoc/prod/swxsoc-pipeline/communications/mattermost"
      tags = {
        Environment = "Production"
        ManagedBy   = "external"
        Mission     = "swxsoc_pipeline"
        Service     = "communications"
      }
    }
  }

  override_data {
    target          = data.aws_secretsmanager_secret_version.mattermost[0]
    override_during = plan
    values = {
      secret_string = "{\"channel_id\":\"channel-123\",\"token\":\"token-123\"}"
    }
  }

  override_data {
    target = data.aws_ec2_managed_prefix_list.rds_operators[0]
    values = {
      id   = "pl-0123456789abcdef0"
      name = "swxsoc-rds-operator-access"
    }
  }

  expect_failures = [
    var.enable_mcp_lambda,
  ]
}

# The deployed image must be named by a tag that never moves.
run "reject_mcp_latest_image_tag" {
  command = plan

  variables {
    deployment_region                    = "us-east-1"
    mission_name                         = "swxsoc_pipeline"
    instrument_names                     = ["reach"]
    include_craft_instrument             = false
    valid_data_levels                    = ["raw", "l0", "l1"]
    timestream_database_name             = "swxsoc_pipeline_sdc_aws_logs"
    timestream_s3_logs_table_name        = "swxsoc_pipeline_sdc_aws_s3_bucket_log_table"
    incoming_bucket_name                 = "swxsoc-pipeline-incoming"
    s3_server_access_logs_bucket_name    = "swxsoc-pipeline-s3-server-access-logs"
    sorting_function_private_ecr_name    = "swxsoc_pipeline_sdc_aws_sorting_lambda"
    artifacts_function_private_ecr_name  = "swxsoc_pipeline_sdc_aws_artifacts_lambda"
    processing_function_private_ecr_name = "swxsoc_pipeline_sdc_aws_processing_lambda"
    concating_function_private_ecr_name  = "swxsoc_pipeline_sdc_aws_concating_lambda"
    docker_base_public_ecr_name          = "swxsoc-pipeline-docker-lambda-base"
    needs_concating                      = true
    enable_grafana_secret                = false
    comms_platform                       = "mattermost"
    enable_mattermost                    = true
    enable_processing_lambda             = false
    enable_sorting_lambda                = true
    enable_artifacts_lambda              = false
    enable_concating_lambda              = false
    adopt_existing_lambda_log_groups     = false
    sf_image_tag                         = "test-immutable-sha"
    rds_operator_prefix_list_name        = "swxsoc-rds-operator-access"
    enable_timeseries_database           = true
    enable_mcp_server                    = true
    enable_mcp_lambda                    = true
    mcp_image_tag                        = "latest"
    mcp_server_oauth_allowed_groups      = ["example-org"]
  }

  override_data {
    target = data.aws_vpc.default
    values = {
      id = "vpc-123456"
    }
  }

  override_data {
    target = data.aws_caller_identity.current
    values = {
      account_id = "123456789012"
    }
  }

  override_data {
    target = data.aws_secretsmanager_secret.mattermost[0]
    values = {
      arn = "arn:aws:secretsmanager:us-east-1:123456789012:secret:swxsoc/prod/swxsoc-pipeline/communications/mattermost"
      id  = "swxsoc/prod/swxsoc-pipeline/communications/mattermost"
      tags = {
        Environment = "Production"
        ManagedBy   = "external"
        Mission     = "swxsoc_pipeline"
        Service     = "communications"
      }
    }
  }

  override_data {
    target          = data.aws_secretsmanager_secret_version.mattermost[0]
    override_during = plan
    values = {
      secret_string = "{\"channel_id\":\"channel-123\",\"token\":\"token-123\"}"
    }
  }

  override_data {
    target = data.aws_ec2_managed_prefix_list.rds_operators[0]
    values = {
      id   = "pl-0123456789abcdef0"
      name = "swxsoc-rds-operator-access"
    }
  }

  override_data {
    target          = data.aws_secretsmanager_secret_version.mcp_server_oauth[0]
    override_during = plan
    values = {
      secret_string = "{\"client_id\":\"client-id-123\",\"client_secret\":\"client-secret-123\"}"
    }
  }

  expect_failures = [
    var.mcp_image_tag,
  ]
}

run "reject_fractional_retention" {
  command = plan

  variables {
    deployment_region                     = "us-east-1"
    mission_name                          = "swxsoc_pipeline"
    instrument_names                      = ["reach"]
    include_craft_instrument              = false
    valid_data_levels                     = ["raw", "l0", "l1"]
    timestream_database_name              = "swxsoc_pipeline_sdc_aws_logs"
    timestream_s3_logs_table_name         = "swxsoc_pipeline_sdc_aws_s3_bucket_log_table"
    incoming_bucket_name                  = "swxsoc-pipeline-incoming"
    s3_server_access_logs_bucket_name     = "swxsoc-pipeline-s3-server-access-logs"
    sorting_function_private_ecr_name     = "swxsoc_pipeline_sdc_aws_sorting_lambda"
    artifacts_function_private_ecr_name   = "swxsoc_pipeline_sdc_aws_artifacts_lambda"
    processing_function_private_ecr_name  = "swxsoc_pipeline_sdc_aws_processing_lambda"
    concating_function_private_ecr_name   = "swxsoc_pipeline_sdc_aws_concating_lambda"
    docker_base_public_ecr_name           = "swxsoc-pipeline-docker-lambda-base"
    needs_concating                       = true
    enable_grafana_secret                 = false
    comms_platform                        = "mattermost"
    enable_mattermost                     = true
    enable_processing_lambda              = false
    enable_sorting_lambda                 = true
    enable_artifacts_lambda               = false
    enable_concating_lambda               = false
    adopt_existing_lambda_log_groups      = false
    sf_image_tag                          = "test-immutable-sha"
    s3_noncurrent_version_expiration_days = 1.5
  }

  override_data {
    target = data.aws_vpc.default
    values = {
      id = "vpc-123456"
    }
  }

  override_data {
    target = data.aws_caller_identity.current
    values = {
      account_id = "123456789012"
    }
  }

  override_data {
    target = data.aws_secretsmanager_secret.mattermost[0]
    values = {
      arn = "arn:aws:secretsmanager:us-east-1:123456789012:secret:swxsoc/prod/swxsoc-pipeline/communications/mattermost"
      id  = "swxsoc/prod/swxsoc-pipeline/communications/mattermost"
      tags = {
        Environment = "Production"
        ManagedBy   = "external"
        Mission     = "swxsoc_pipeline"
        Service     = "communications"
      }
    }
  }

  override_data {
    target          = data.aws_secretsmanager_secret_version.mattermost[0]
    override_during = plan
    values = {
      secret_string = "{\"channel_id\":\"channel-123\",\"token\":\"token-123\"}"
    }
  }

  expect_failures = [
    var.s3_noncurrent_version_expiration_days,
  ]
}

# RDS refuses an autoscaling ceiling less than 10% above the allocated storage,
# so 54 GiB over 50 GiB has to fail here and not at apply.
run "reject_timeseries_storage_ceiling_under_ten_percent" {
  command = plan

  variables {
    deployment_region                         = "us-east-1"
    mission_name                              = "swxsoc_pipeline"
    instrument_names                          = ["reach"]
    include_craft_instrument                  = false
    valid_data_levels                         = ["raw", "l0", "l1"]
    timestream_database_name                  = "swxsoc_pipeline_sdc_aws_logs"
    timestream_s3_logs_table_name             = "swxsoc_pipeline_sdc_aws_s3_bucket_log_table"
    incoming_bucket_name                      = "swxsoc-pipeline-incoming"
    s3_server_access_logs_bucket_name         = "swxsoc-pipeline-s3-server-access-logs"
    sorting_function_private_ecr_name         = "swxsoc_pipeline_sdc_aws_sorting_lambda"
    artifacts_function_private_ecr_name       = "swxsoc_pipeline_sdc_aws_artifacts_lambda"
    processing_function_private_ecr_name      = "swxsoc_pipeline_sdc_aws_processing_lambda"
    concating_function_private_ecr_name       = "swxsoc_pipeline_sdc_aws_concating_lambda"
    docker_base_public_ecr_name               = "swxsoc-pipeline-docker-lambda-base"
    needs_concating                           = true
    enable_grafana_secret                     = false
    comms_platform                            = "mattermost"
    enable_mattermost                         = true
    enable_processing_lambda                  = false
    enable_sorting_lambda                     = true
    enable_artifacts_lambda                   = false
    enable_concating_lambda                   = false
    adopt_existing_lambda_log_groups          = false
    sf_image_tag                              = "test-immutable-sha"
    enable_timeseries_database                = true
    timeseries_database_allocated_storage     = 50
    timeseries_database_max_allocated_storage = 54
  }

  override_data {
    target = data.aws_vpc.default
    values = {
      id = "vpc-123456"
    }
  }

  override_data {
    target = data.aws_caller_identity.current
    values = {
      account_id = "123456789012"
    }
  }

  override_data {
    target = data.aws_secretsmanager_secret.mattermost[0]
    values = {
      arn = "arn:aws:secretsmanager:us-east-1:123456789012:secret:swxsoc/prod/swxsoc-pipeline/communications/mattermost"
      id  = "swxsoc/prod/swxsoc-pipeline/communications/mattermost"
      tags = {
        Environment = "Production"
        ManagedBy   = "external"
        Mission     = "swxsoc_pipeline"
        Service     = "communications"
      }
    }
  }

  override_data {
    target          = data.aws_secretsmanager_secret_version.mattermost[0]
    override_during = plan
    values = {
      secret_string = "{\"channel_id\":\"channel-123\",\"token\":\"token-123\"}"
    }
  }

  expect_failures = [
    var.timeseries_database_max_allocated_storage,
  ]
}
