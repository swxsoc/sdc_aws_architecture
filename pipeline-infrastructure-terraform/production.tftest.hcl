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
      length(resource.aws_instance.mcp_server) == 0 &&
      length(resource.aws_security_group.mcp_server) == 0 &&
      length(resource.aws_secretsmanager_secret.mcp_server_service) == 0 &&
      length(resource.aws_ssm_document.mcp_server_deploy) == 0 &&
      length(resource.aws_lb.mcp_server) == 0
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
    condition     = resource.aws_db_instance.rds_instance.db_name == "swxsoc_pipeline_db"
    error_message = "Turning on the time-series database must leave the MetaTracker database as it is."
  }
}

# A mission that turns on the MCP server gets one host, reachable only through
# its load balancer, that reads the time-series database from inside the VPC.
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
    mcp_server_repository_url            = "git@github.com:example-org/example-mcp-server.git"
    mcp_server_oauth_allowed_groups      = ["example-org"]
    mcp_server_hostname                  = "mcp.example.test"
    mcp_server_certificate_arn           = "arn:aws:acm:us-east-1:123456789012:certificate/00000000-0000-0000-0000-000000000000"
    mcp_server_ingress_cidr_blocks       = ["203.0.113.0/24"]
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
    target = data.aws_subnets.mcp_server[0]
    values = {
      ids = ["subnet-aaaa1111", "subnet-bbbb2222"]
    }
  }

  override_data {
    target = data.aws_subnet.mcp_server[0]
    values = {
      id = "subnet-aaaa1111"
    }
  }

  override_data {
    target = data.aws_ssm_parameter.mcp_server_ami[0]
    values = {
      insecure_value = "ami-0123456789abcdef0"
    }
  }

  assert {
    condition = (
      length(resource.aws_instance.mcp_server) == 1 &&
      resource.aws_instance.mcp_server[0].instance_type == "t4g.small" &&
      resource.aws_instance.mcp_server[0].ami == "ami-0123456789abcdef0" &&
      resource.aws_instance.mcp_server[0].subnet_id == "subnet-aaaa1111" &&
      resource.aws_instance.mcp_server[0].tags["Name"] == "prod-swxsoc-pipeline-mcp-server" &&
      resource.aws_instance.mcp_server[0].metadata_options[0].http_tokens == "required" &&
      resource.aws_instance.mcp_server[0].metadata_options[0].http_put_response_hop_limit == 1 &&
      resource.aws_instance.mcp_server[0].root_block_device[0].encrypted == true &&
      resource.aws_instance.mcp_server[0].root_block_device[0].volume_size == 30
    )
    error_message = "The MCP server host should be one small encrypted instance whose containers cannot reach the instance role."
  }

  assert {
    condition = (
      length(resource.aws_security_group.mcp_server[0].ingress) == 1 &&
      alltrue([
        for rule in resource.aws_security_group.mcp_server[0].ingress :
        rule.from_port == 8000 && rule.to_port == 8000 && length(coalesce(rule.cidr_blocks, [])) == 0
      ]) &&
      length(resource.aws_security_group.mcp_server_load_balancer[0].ingress) == 1 &&
      alltrue([
        for rule in resource.aws_security_group.mcp_server_load_balancer[0].ingress :
        rule.from_port == 443 && rule.to_port == 443 && tolist(rule.cidr_blocks) == tolist(["203.0.113.0/24"])
      ])
    )
    error_message = "The host should admit only its load balancer on 8000, and the load balancer only the configured ranges on 443."
  }

  assert {
    condition = (
      length([
        for rule in resource.aws_security_group.timeseries_db_sg[0].ingress : rule
        if rule.description == "MCP server host" && rule.from_port == 5432 && rule.to_port == 5432
      ]) == 1 &&
      length([
        for rule in resource.aws_security_group.timeseries_db_sg[0].ingress : rule
        if length(coalesce(rule.cidr_blocks, [])) > 0
      ]) == 0
    )
    error_message = "The time-series database should admit the MCP server host by security group, and still no CIDR blocks."
  }

  assert {
    condition = (
      resource.aws_secretsmanager_secret.mcp_server_service[0].name == "swxsoc/prod/swxsoc-pipeline/mcp/service" &&
      resource.aws_secretsmanager_secret.mcp_server_oauth[0].name == "swxsoc/prod/swxsoc-pipeline/mcp/oauth" &&
      resource.aws_secretsmanager_secret.mcp_server_deploy_key[0].name == "swxsoc/prod/swxsoc-pipeline/mcp/deploy-key"
    )
    error_message = "The MCP server secrets should sit under the mission-first mcp path."
  }

  assert {
    condition = (
      resource.aws_ssm_document.mcp_server_deploy[0].name == "prod-swxsoc-pipeline-mcp-server-deploy" &&
      alltrue([
        for line in [
          "#!/bin/bash",
          "export MCP_REF='{{ ref }}'",
          "export MCP_SERVER_URL='https://mcp.example.test'",
          "export MCP_DATABASE_SECRET='swxsoc/prod/swxsoc-pipeline/timeseries/mcp-readonly'",
          "export MCP_OAUTH_ALLOWED_GROUPS='example-org'",
          "export MCP_ENABLED_TOOLS='execute_sql,make_plot,mission_assistant'",
        ] : contains(jsondecode(resource.aws_ssm_document.mcp_server_deploy[0].content).mainSteps[0].inputs.runCommand, line)
      ]) &&
      jsondecode(resource.aws_ssm_document.mcp_server_deploy[0].content).mainSteps[0].inputs.runCommand[0] == "#!/bin/bash"
    )
    error_message = "The deploy document should hand the deploy script its settings by name and carry no secret values."
  }

  assert {
    condition = (
      resource.aws_lb.mcp_server[0].internal == false &&
      resource.aws_lb.mcp_server[0].idle_timeout == 300 &&
      resource.aws_lb_listener.mcp_server_https[0].port == 443 &&
      resource.aws_lb_listener.mcp_server_https[0].protocol == "HTTPS" &&
      resource.aws_lb_target_group.mcp_server[0].port == 8000 &&
      resource.aws_lb_target_group.mcp_server[0].health_check[0].path == "/mcp/auth/status" &&
      length(resource.aws_route53_record.mcp_server) == 0 &&
      output.mcp_server_url == "https://mcp.example.test/mcp"
    )
    error_message = "The load balancer should serve HTTPS, forward to port 8000, and leave DNS alone when no zone is given."
  }
}

# Without a hostname and certificate the host and its secrets are still
# created, so the certificate can be requested between two applies.
run "plan_production_mcp_server_before_certificate" {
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
    mcp_server_repository_url            = "git@github.com:example-org/example-mcp-server.git"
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
    target = data.aws_subnets.mcp_server[0]
    values = {
      ids = ["subnet-aaaa1111", "subnet-bbbb2222"]
    }
  }

  override_data {
    target = data.aws_subnet.mcp_server[0]
    values = {
      id = "subnet-aaaa1111"
    }
  }

  override_data {
    target = data.aws_ssm_parameter.mcp_server_ami[0]
    values = {
      insecure_value = "ami-0123456789abcdef0"
    }
  }

  assert {
    condition = (
      length(resource.aws_instance.mcp_server) == 1 &&
      length(resource.aws_ssm_document.mcp_server_deploy) == 1 &&
      length(resource.aws_lb.mcp_server) == 0 &&
      length(resource.aws_security_group.mcp_server_load_balancer) == 0 &&
      output.mcp_server_url == null
    )
    error_message = "Before a certificate exists there should be a host and its deploy document but no load balancer."
  }
}

# The server reads the time-series database, so it cannot be turned on alone.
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
    mcp_server_repository_url            = "git@github.com:example-org/example-mcp-server.git"
    mcp_server_oauth_allowed_groups      = ["example-org"]
    mcp_server_hostname                  = "mcp.example.test"
    mcp_server_certificate_arn           = "arn:aws:acm:us-east-1:123456789012:certificate/00000000-0000-0000-0000-000000000000"
    mcp_server_ingress_cidr_blocks       = ["203.0.113.0/24"]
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
    target = data.aws_subnets.mcp_server[0]
    values = {
      ids = ["subnet-aaaa1111", "subnet-bbbb2222"]
    }
  }

  override_data {
    target = data.aws_subnet.mcp_server[0]
    values = {
      id = "subnet-aaaa1111"
    }
  }

  override_data {
    target = data.aws_ssm_parameter.mcp_server_ami[0]
    values = {
      insecure_value = "ami-0123456789abcdef0"
    }
  }

  expect_failures = [
    aws_instance.mcp_server,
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
