// This file contains the configuration for the SDC AWS Pipeline

# AWS Deployment Region
# Region that the pipeline will be deployed to
deployment_region = "us-east-1"

# Mission Name
# This is the name of the mission that will be used to dynamically create the instrument buckets
mission_name = "impax"

# Resource Purpose
# This is used for the Purpose tag on mission resources
resource_purpose = "Imaging Microburst Precipitation with Atmospheric X-ray Emissions IMPAX mission"

# Instrument Names Used in the Mission.
# The names are used to dynamically create the instrument buckets
# craft stays listed first: the processing bucket notifications are indexed by
# list position, and this is the order already deployed.
instrument_names = ["craft", "iaxis", "ifire"]

# Valid Data Levels
# This is a list of the valid data levels for the mission
valid_data_levels = ["raw", "l0", "l1", "ql"]

# Timestream Database and Table Names for Logs
# The names of the timestream database and table that will be created to store logs
timestream_database_name      = "impax_sdc_aws_logs"
timestream_s3_logs_table_name = "impax_sdc_aws_s3_bucket_log_table"

# S3 Instrument Bucket Name
# The names of the buckets that will be created for the mission
incoming_bucket_name = "impax-swsoc-incoming"

# Concating Lambda Function Setup?
# This variable controls whether the concating lambda function and related resources will be created
needs_concating = true

# S3 Sorting Lambda ECR Repository Name
# The name of the ECR repository that will be created to store the sorting lambda image
sorting_function_private_ecr_name = "impax_sdc_aws_sorting_lambda"

# S3 Artifacts Lambda ECR Repository Name
# The name of the ECR repository that will be created to store the artifacts lambda image
artifacts_function_private_ecr_name = "impax_sdc_aws_artifacts_lambda"

# S3 Server Access Logs Bucket
# The name of the bucket that will be created to store the s3 server access logs
s3_server_access_logs_bucket_name = "impax-swsoc-s3-server-access-logs"

# Processing Lambda ECR Repository Name
# The name of the ECR repository that will be created to store the processing lambda image
processing_function_private_ecr_name = "impax_sdc_aws_processing_lambda"

# Concating Lambda ECR Repository Name
# The name of the ECR repository that will be created to store the concating lambda image
concating_function_private_ecr_name = "impax_sdc_aws_concating_lambda"

# Docker Base ECR Repository Name
# The Terraform workspace prefix creates dev-impax-swsoc-docker-lambda-base in dev.
docker_base_public_ecr_name = "impax-swsoc-docker-lambda-base"

## IAM Role for pushing to S3 Incoming Bucket
# The name of the IAM role from the other account that will be used to push to the incoming bucket
optional_s3_uploader_role_arn  = ""
optional_s3_uploader_role_arns = []

# Grafana Secret
enable_grafana_secret = false

# Adopt the existing iMPAX Mattermost runtime configuration. Credentials come
# from swxsoc/<environment>/impax/communications/mattermost.
comms_platform    = "mattermost"
enable_mattermost = true
mattermost_url    = "https://mm.sciencecloud.nasa.gov:443"

# Lambda creation flags
enable_processing_lambda = true
enable_sorting_lambda    = true
enable_artifacts_lambda  = true
enable_concating_lambda  = false

# Lambda VPC settings
lambda_vpc_subnet_ids = ["subnet-0972d4965ef8eb1e8", "subnet-0e24325c69b9a1f74"]

# RDS ingress allowlists. Operator addresses are not kept in this repository:
# they are entries of the customer-managed prefix list named below, edited with
# `aws ec2 modify-managed-prefix-list` and left untouched by Terraform.
rds_additional_security_group_ids = ["sg-002dbe7887ac759c5"] # Grafana EC2 webDMZ
rds_operator_prefix_list_name     = "swxsoc-rds-operator-access"

# Clients outside AWS connect to both environments' databases directly.
rds_public_environments = ["dev", "prod"]

# Postgres version a new database is created with. A live database ignores
# this setting: version upgrades are done outside Terraform.
rds_engine_version = "17"

# Mission images are available in the private ECR repositories. CodeBuild
# supplies immutable *_image_tag values. A manual apply must pass those tag
# variables explicitly; do not deploy the mutable `latest` defaults.
processing_image_uri_override = ""
sorting_image_uri_override    = ""
artifacts_image_uri_override  = ""
concating_image_uri_override  = "public.ecr.aws/lambda/python:3.12"
