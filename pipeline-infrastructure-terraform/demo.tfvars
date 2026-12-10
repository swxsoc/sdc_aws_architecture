// This file contains the configuration for the SDC AWS Pipeline

# demo is the lightweight end-to-end test mission. It exists to exercise the
# pipeline infrastructure with the real base-image, Lambda-image, and
# architecture builds, to give a baseline cost for one mission workspace, and
# to provide somewhere to develop features without touching a live mission.
# Keep it minimal: craft only, an unconfigured stock mission, no concating, no
# Grafana, and one external secret (Mattermost). Only the dev-demo workspace
# is intended to exist.

# AWS Deployment Region
# Region that the pipeline will be deployed to
deployment_region = "us-east-1"

# Mission Name
# This is the name of the mission that will be used to dynamically create the
# instrument buckets. It matches the demo mission in the swxsoc package's
# default configuration, which SWXSOC_MISSION=demo selects inside the Lambdas.
mission_name = "demo"

# Resource Purpose
# This is used for the Purpose tag on mission resources
resource_purpose = "SWxSOC demo mission pipeline test bed"

# Instrument Names Used in the Mission.
# demo is an example of a stock mission: craft, the generic spacecraft
# instrument a mission has by default, and nothing else. Its name must match
# the instrument name of the demo mission in the swxsoc package configuration.
# A science instrument would be appended after craft; the processing bucket
# notifications are indexed by list position, so craft stays first.
instrument_names = ["craft"]

# Valid Data Levels
# This is a list of the valid data levels for the mission
valid_data_levels = ["raw", "l0", "l1", "ql", "l2", "l3"]

# Timestream Database and Table Names for Logs
# The names of the timestream database and table that will be created to store logs
timestream_database_name      = "demo_sdc_aws_logs"
timestream_s3_logs_table_name = "demo_sdc_aws_s3_bucket_log_table"

# S3 Instrument Bucket Name
# The names of the buckets that will be created for the mission
incoming_bucket_name = "demo-swsoc-incoming"

# Concating Lambda Function Setup?
# The demo mission has no concating step. Turning this on adds the concating
# ECR repository and, with enable_concating_lambda, the Lambda.
needs_concating = false

# S3 Sorting Lambda ECR Repository Name
# The name of the ECR repository that will be created to store the sorting lambda image
sorting_function_private_ecr_name = "demo_sdc_aws_sorting_lambda"

# S3 Artifacts Lambda ECR Repository Name
# The name of the ECR repository that will be created to store the artifacts lambda image
artifacts_function_private_ecr_name = "demo_sdc_aws_artifacts_lambda"

# S3 Server Access Logs Bucket
# Only created in a prod-* workspace, which the demo mission does not use.
s3_server_access_logs_bucket_name = "demo-swsoc-s3-server-access-logs"

# Processing Lambda ECR Repository Name
# The name of the ECR repository that will be created to store the processing lambda image
processing_function_private_ecr_name = "demo_sdc_aws_processing_lambda"

# Concating Lambda ECR Repository Name
# Unused while needs_concating is false; kept so enabling concating is one flag.
concating_function_private_ecr_name = "demo_sdc_aws_concating_lambda"

# Docker Base ECR Repository Name
# The Terraform workspace prefix creates dev-demo-swsoc-docker-lambda-base in
# dev. This is the <mission>-swsoc-docker-lambda-base name the Lambda image
# buildspecs derive for any mission without a special case.
docker_base_public_ecr_name = "demo-swsoc-docker-lambda-base"

## IAM Role for pushing to S3 Incoming Bucket
# No external uploader; files are dropped into the incoming bucket by hand.
optional_s3_uploader_role_arn  = ""
optional_s3_uploader_role_arns = []

# Grafana Secret
# The demo mission has no Grafana instance, so the processing Lambda gets an
# empty GRAFANA_API_KEY and no secret is read.
enable_grafana_secret = false

# Notifications
# Mattermost notifications for Sorting and Artifacts, posted to the demo
# channel. The token and channel ID come from the external secret
# swxsoc/dev/demo/communications/mattermost, which must be created and tagged
# (Mission=demo, Service=communications, Environment=Development,
# ManagedBy=external) before the first dev-demo plan; it is the only external
# secret the demo mission reads.
comms_platform    = "mattermost"
enable_mattermost = true
mattermost_url    = "https://mm.sciencecloud.nasa.gov:443"

# Pipeline health alerts
# Post every pipeline alarm transition (ALARM and OK) to the same demo
# Mattermost channel through the alert notifier Lambda. The notifier reuses
# the secret above and sits outside the VPC, so it does not depend on any
# pipeline Lambda being enabled.
enable_pipeline_alerts_mattermost = true

# Lambda creation flags
# The first apply ran with every flag false, to create the buckets, topics,
# queues, ECR repositories, and database before any image existed. The
# build_demo_* CodeBuild projects have since pushed the sorting, processing,
# and artifacts images, so those three Lambdas are on. Apply with the
# immutable *_image_tag variables. To rebuild the mission from nothing, set
# the three flags back to false for the first apply. demo has no concating
# Lambda.
enable_processing_lambda = true
enable_sorting_lambda    = true
enable_artifacts_lambda  = true
enable_concating_lambda  = false

# Terraform creates demo's Lambda log groups along with the Lambdas, so there
# are none to adopt.
adopt_existing_lambda_log_groups = false

# Cost trims for a test mission: short log retention and quick expiry of
# overwritten object versions. The RDS instance (db.t4g.micro, 30 GB) is the
# only fixed cost of note and is already the smallest class the root creates.
lambda_log_retention_days             = 14
s3_noncurrent_version_expiration_days = 7

# Lambda VPC settings
lambda_vpc_subnet_ids = ["subnet-0972d4965ef8eb1e8", "subnet-0e24325c69b9a1f74"]

# RDS ingress allowlists
rds_additional_security_group_ids = ["sg-002dbe7887ac759c5"] # Grafana EC2 webDMZ
rds_ingress_cidr_blocks           = []

# Postgres version a new database is created with. A live database ignores
# this setting: version upgrades are done outside Terraform.
rds_engine_version = "17"

# Mission images come from the private ECR repositories. CodeBuild supplies
# immutable *_image_tag values. A manual apply must pass those tag variables
# explicitly; do not deploy the mutable `latest` defaults.
processing_image_uri_override = ""
sorting_image_uri_override    = ""
artifacts_image_uri_override  = ""
concating_image_uri_override  = ""
