// This file contains the configuration for the SDC AWS Pipeline

# AWS Deployment Region
# Region that the pipeline will be deployed to
deployment_region = "us-east-1"

# Mission Name
# This is the name of the mission that will be used to dynamically create the instrument buckets
mission_name = "padre"

# Instrument Names Used in the Mission. 
# The names are used to dynamically create the instrument bucket
instrument_names = ["meddea", "sharp"]

# craft is added automatically (include_craft_instrument defaults to true).
# It was wired up by hand under the standard names before Terraform managed
# it, so import its existing resources on the first apply; Terraform then
# manages craft exactly like meddea and sharp. Remove this once dev and prod
# are applied.
adopt_existing_instruments = ["craft"]

# Valid Data Levels
# This is a list of the valid data levels for the mission
valid_data_levels = ["raw", "l0", "l1", "ql"]

# Timestream Database and Table Names for Logs
# The names of the timestream database and table that will be created to store logs
timestream_database_name      = "padre_sdc_aws_logs"
timestream_s3_logs_table_name = "padre_sdc_aws_s3_bucket_log_table"

# S3 Instrument Bucket Name
# The names of the buckets that will be created for the mission
incoming_bucket_name = "padre-swsoc-incoming"

# Concating Lambda Function Setup?
# This variable controls whether the concating lambda function and related resources will be created
needs_concating = true

# The concating Lambda is turned off: its container fails on every daily run.
# The ECR repository is kept. Set this to true to create the Lambda again.
enable_concating_lambda = false

# S3 Sorting Lambda ECR Repository Name
# The name of the ECR repository that will be created to store the sorting lambda image
sorting_function_private_ecr_name = "padre_sdc_aws_sorting_lambda"

# S3 Artifacts Lambda ECR Repository Name
# The name of the ECR repository that will be created to store the artifacts lambda image
artifacts_function_private_ecr_name = "padre_sdc_aws_artifacts_lambda"

# S3 Server Access Logs Bucket
# The name of the bucket that will be created to store the s3 server access logs
s3_server_access_logs_bucket_name = "padre-swsoc-s3-server-access-logs"

# Processing Lambda ECR Repository Name
# The name of the ECR repository that will be created to store the processing lambda image
processing_function_private_ecr_name = "padre_sdc_aws_processing_lambda"

# Concating Lambda ECR Repository Name
# The name of the ECR repository that will be created to store the concating lambda image
concating_function_private_ecr_name = "padre_sdc_aws_concating_lambda"

# Docker Base ECR Repository Name
# The name of the ECR repository that will be created to store the docker base image
docker_base_public_ecr_name = "padre-swsoc-docker-lambda-base"


## IAM Role for pushing to S3 Incoming Bucket
# The name of the IAM role from the other account that will be used to push to the incoming bucket
optional_s3_uploader_role_arn = "arn:aws:iam::815232357003:role/data-transfer-12321-padre"

# PADRE's live Sorting and Artifacts functions explicitly select Slack.
comms_platform = "slack"

# RDS ingress allowlists. Operator addresses are not kept in this repository:
# they are entries of the customer-managed prefix list named below, edited with
# `aws ec2 modify-managed-prefix-list` and left untouched by Terraform.
rds_additional_security_group_ids = ["sg-002dbe7887ac759c5"] # Grafana EC2 webDMZ
rds_operator_prefix_list_name     = "swxsoc-rds-operator-access"

# A separate Postgres instance for PADRE's time-series data, so it stays out
# of the MetaTracker database. Created in prod-padre only. The MCP server keeps
# its tokens on it and reads it as mcp_readonly when mcp_server_data_source is
# timeseries; see docs/user-guide/timeseries-database.rst.
enable_timeseries_database = true

# The PADRE MCP server: one Lambda function in prod-padre behind an API
# Gateway HTTP API. It keeps its tokens in the padre_mcp database on the
# time-series instance. See docs/user-guide/mcp-server.rst for the apply and
# deploy order.
enable_mcp_server               = true
mcp_function_private_ecr_name   = "padre_sdc_aws_mcp_server"
mcp_server_oauth_allowed_groups = ["PADRESat"] # GitHub organizations whose members may sign in

# On since the first image reached the ECR repository, the OAuth secret was
# filled and scripts/create_mcp_token_store.sh had run. A release build of the
# server deploys from main and reads this flag there, so setting it back to
# false stops deployments, and the next full apply of prod-padre then removes
# the function. A hand apply of prod-padre must pass -var mcp_image_tag=<tag>.
enable_mcp_lambda = true

# What the server's tools read. The time-series database has no tables until
# something loads it, so for now the server reads the development MetaTracker
# database, dev_padre_db, as a read-only role: dev-padre stores that role's
# credentials and admits the function, and prod-padre hands them to it. In
# order: apply dev-padre, run scripts/create_metatracker_readonly_role.sh
# padre, then apply the function in prod-padre. Set it back to "timeseries"
# once that database is loaded.
mcp_server_data_source = "dev-metatracker"

# Optional custom domain. Empty serves the API's own execute-api address. The
# likely name is mcp.padre.swsoc.smce.nasa.gov, which has not been confirmed;
# set both once the name is agreed and its ACM certificate is issued.
mcp_server_hostname        = ""
mcp_server_certificate_arn = ""

# Staged secret migration: keep the processing Lambda on the existing
# value-bearing Grafana secret until swxsoc/<env>/padre/processing/grafana
# exists. Remove this override after the mission-first copy is verified.
grafana_secret_name = "grafana-credentials"
