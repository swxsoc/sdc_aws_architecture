// Variables for the Terraform deployment

variable "deployment_region" {
  type        = string
  description = "The AWS region to deploy to"
}

variable "timestream_database_name" {
  type        = string
  description = "The name of the Timestream database to create"
}

variable "timestream_s3_logs_table_name" {
  type        = string
  description = "The name of the Timestream table to create"
}

variable "incoming_bucket_name" {
  type        = string
  description = "The name of the S3 bucket to create for storing incoming files"
}

variable "instrument_names" {
  type        = list(string)
  description = "The list of instruments"
}

variable "mission_name" {
  type        = string
  description = "Mission identifier used for resource names and tags"

  validation {
    condition     = trimspace(var.mission_name) != ""
    error_message = "mission_name must not be empty."
  }
}

variable "service_name" {
  type        = string
  description = "Service tag applied to all mission pipeline resources"
  default     = "sdc-aws-pipeline"

  validation {
    condition     = trimspace(var.service_name) != ""
    error_message = "service_name must not be empty."
  }
}

variable "resource_purpose" {
  type        = string
  description = "Purpose tag applied to mission resources"
  default     = "SWSOC Pipeline"
}

variable "s3_server_access_logs_bucket_name" {
  type        = string
  description = "The name of the S3 bucket to create for storing access logs"
}

variable "s3_noncurrent_version_expiration_days" {
  type        = number
  description = "Days an overwritten or deleted object version is kept in a versioned mission bucket before S3 expires it"
  default     = 30

  validation {
    condition     = var.s3_noncurrent_version_expiration_days >= 1 && floor(var.s3_noncurrent_version_expiration_days) == var.s3_noncurrent_version_expiration_days
    error_message = "s3_noncurrent_version_expiration_days must be a whole number of days, at least 1."
  }
}

variable "sorting_function_private_ecr_name" {
  type        = string
  description = "Private ECR repository for the sorting function"
}

variable "processing_function_private_ecr_name" {
  type        = string
  description = "Private ECR repository for the processing function"
}

variable "concating_function_private_ecr_name" {
  type        = string
  description = "Private ECR repository for the concating function"
  default     = ""
}

variable "needs_concating" {
  description = "Whether to create the concating Lambda function and related resources"
  type        = bool
  default     = false
}

variable "artifacts_function_private_ecr_name" {
  type        = string
  description = "Private ECR repository for the artifacts function"
}

variable "docker_base_public_ecr_name" {
  type        = string
  description = "Public ECR repository for the docker base image"
}

variable "slack_token" {
  type        = string
  description = "Slack token for posting messages"
  default     = "slack_token"
  sensitive   = true
}

variable "slack_channel" {
  type        = string
  description = "Slack channel for posting messages"
  default     = "slack_channel"
  sensitive   = true
}

variable "enable_grafana_secret" {
  type        = bool
  description = "Whether to read Grafana credentials from Secrets Manager"
  default     = true
}

variable "grafana_secret_name" {
  type        = string
  description = "Optional Grafana secret name; defaults to swxsoc/<environment>/<mission>/processing/grafana"
  default     = ""
}

variable "enable_mattermost" {
  type        = bool
  description = "Whether to inject Mattermost configuration into Sorting and Artifacts"
  default     = false
}

variable "comms_platform" {
  type        = string
  description = "Explicit communications platform exposed to Sorting and Artifacts; empty preserves legacy platform auto-detection"
  default     = ""

  validation {
    condition     = contains(["", "slack", "mattermost"], lower(trimspace(var.comms_platform)))
    error_message = "comms_platform must be empty, slack, or mattermost."
  }
}

variable "mattermost_secret_name" {
  type        = string
  description = "Optional Mattermost secret name; defaults to swxsoc/<environment>/<mission>/communications/mattermost"
  default     = ""
}

variable "mattermost_url" {
  type        = string
  description = "Mattermost server URL"
  default     = "https://mm.sciencecloud.nasa.gov:443"

  validation {
    condition     = !var.enable_mattermost || startswith(var.mattermost_url, "https://")
    error_message = "mattermost_url must use HTTPS when Mattermost is enabled."
  }
}

variable "enable_processing_lambda" {
  type        = bool
  description = "Whether to create the processing Lambda and related resources"
  default     = true
}

variable "processing_trigger_ignored_suffix" {
  type        = string
  description = "Object key suffix the processing Lambda is not invoked for, applied as an SNS filter on its subscription to each instrument topic. The default drops the .png quicklook products the Lambda uploads next to its inputs, which no instrument package processes. The artifacts Lambda and the instrument queue still receive every object. The match is case sensitive. An empty string removes the filter."
  default     = ".png"

  validation {
    condition     = var.processing_trigger_ignored_suffix == "" || can(regex("^\\.[A-Za-z0-9._-]+$", var.processing_trigger_ignored_suffix))
    error_message = "processing_trigger_ignored_suffix must be empty or a file extension such as .png."
  }
}

variable "processing_extra_environment" {
  type        = map(string)
  description = "Mission-specific environment variables added to the processing Lambda, such as writable cache paths an instrument package needs. Cannot override a variable Terraform already sets."
  default     = {}

  validation {
    condition = length(setintersection(keys(var.processing_extra_environment), [
      "LAMBDA_ENVIRONMENT",
      "SPACEPY",
      "SUNPY_CONFIGDIR",
      "SUNPY_DOWNLOADDIR",
      "ASTROPY_CACHE_DIR",
      "MPLCONFIGDIR",
      "RDS_SECRET_ARN",
      "RDS_HOST",
      "RDS_PORT",
      "RDS_DATABASE",
      "SWXSOC_MISSION",
      "SWXSOC_INCOMING_BUCKET",
      "GRAFANA_API_KEY",
    ])) == 0
    error_message = "processing_extra_environment cannot override a processing variable Terraform already manages."
  }
}

variable "enable_sorting_lambda" {
  type        = bool
  description = "Whether to create the sorting Lambda and related resources"
  default     = true
}

variable "enable_artifacts_lambda" {
  type        = bool
  description = "Whether to create the artifacts Lambda and related resources"
  default     = true
}

variable "enable_concating_lambda" {
  type        = bool
  description = "Whether to create the concating Lambda and related resources"
  default     = true
}

variable "lambda_log_retention_days" {
  type        = number
  description = "CloudWatch retention in days for managed mission Lambda log groups"
  default     = 90

  validation {
    condition     = contains([1, 3, 5, 7, 14, 30, 60, 90, 120, 150, 180, 365, 400, 545, 731, 1096, 1827, 2192, 2557, 2922, 3288, 3653], var.lambda_log_retention_days)
    error_message = "lambda_log_retention_days must be a CloudWatch Logs supported retention period."
  }
}

variable "include_craft_instrument" {
  type        = bool
  description = "Whether the mission gets the standard craft (spacecraft bus) instrument in addition to instrument_names. On by default; turn it off for a mission without a craft data stream. By convention a new mission lists craft first in instrument_names explicitly; the automatic append only exists so PADRE keeps its deployed [meddea, sharp, craft] order."
  default     = true
}

variable "adopt_existing_instruments" {
  type        = set(string)
  description = "Instruments from instrument_names whose resources were created outside Terraform under the standard names. Their bucket and SNS topic, and their SQS queue where one exists, are imported instead of created; Terraform then manages them like any other instrument. Remove an entry once every environment has been applied."
  default     = []

  validation {
    condition     = alltrue([for name in var.adopt_existing_instruments : contains(var.instrument_names, name) || (name == "craft" && var.include_craft_instrument)])
    error_message = "Every adopt_existing_instruments entry must be one of the mission's instruments (instrument_names, or craft when include_craft_instrument is true)."
  }
}

variable "adopt_existing_lambda_log_groups" {
  type        = bool
  description = "Whether declarative imports should adopt existing mission Lambda log groups; set false for a brand-new mission"
  default     = true
}

variable "pf_image_tag" {
  type        = string
  description = "Immutable Processing Function ECR image tag; required when no full image URI override is supplied"
  default     = ""

  validation {
    condition     = trimspace(var.pf_image_tag) == "" || lower(trimspace(var.pf_image_tag)) != "latest"
    error_message = "pf_image_tag must be immutable; the mutable latest tag is not allowed."
  }
}

variable "cf_image_tag" {
  type        = string
  description = "Immutable Concating Function ECR image tag; required when no full image URI override is supplied"
  default     = ""

  validation {
    condition     = trimspace(var.cf_image_tag) == "" || lower(trimspace(var.cf_image_tag)) != "latest"
    error_message = "cf_image_tag must be immutable; the mutable latest tag is not allowed."
  }
}

variable "sf_image_tag" {
  type        = string
  description = "Immutable Sorting Function ECR image tag; required when no full image URI override is supplied"
  default     = ""

  validation {
    condition     = trimspace(var.sf_image_tag) == "" || lower(trimspace(var.sf_image_tag)) != "latest"
    error_message = "sf_image_tag must be immutable; the mutable latest tag is not allowed."
  }
}

variable "af_image_tag" {
  type        = string
  description = "Immutable Artifacts Function ECR image tag; required when no full image URI override is supplied"
  default     = ""

  validation {
    condition     = trimspace(var.af_image_tag) == "" || lower(trimspace(var.af_image_tag)) != "latest"
    error_message = "af_image_tag must be immutable; the mutable latest tag is not allowed."
  }
}

variable "processing_image_uri_override" {
  type        = string
  description = "Optional full image URI to use for the processing Lambda (overrides repo/tag)"
  default     = ""
}

variable "sorting_image_uri_override" {
  type        = string
  description = "Optional full image URI to use for the sorting Lambda (overrides repo/tag)"
  default     = ""
}

variable "concating_image_uri_override" {
  type        = string
  description = "Optional full image URI to use for the concating Lambda (overrides repo/tag)"
  default     = ""
}

variable "artifacts_image_uri_override" {
  type        = string
  description = "Optional full image URI to use for the artifacts Lambda (overrides repo/tag)"
  default     = ""
}

variable "valid_data_levels" {
  type        = list(string)
  description = "The list of valid data levels"
}

variable "optional_s3_uploader_role_arn" {
  type    = string
  default = ""
}

variable "optional_s3_uploader_role_arns" {
  type        = list(string)
  description = "Optional IAM role ARNs allowed to upload to incoming bucket"
  default     = []
}

variable "enable_lambda_vpc" {
  type        = bool
  description = "Whether to attach Lambdas to a VPC"
  default     = true
}

variable "lambda_vpc_subnet_ids" {
  type        = list(string)
  description = "Subnet IDs for Lambda VPC config"
  default     = ["subnet-0972d4965ef8eb1e8", "subnet-0e24325c69b9a1f74"]
}

variable "rds_additional_security_group_ids" {
  type        = list(string)
  description = "Additional security groups allowed to access RDS"
  default     = ["sg-002dbe7887ac759c5"]
}

variable "rds_ingress_cidr_blocks" {
  type        = list(string)
  description = "Additional CIDR blocks allowed to access RDS"
  default     = []
}

variable "rds_public_environments" {
  type        = set(string)
  description = "Environments (\"dev\", \"prod\") whose RDS instances get a public endpoint, for clients outside AWS that connect directly. Instances elsewhere are private, and operators reach them by forwarding a port through a host in the VPC with Session Manager. Security group rules decide who may connect either way."
  default     = []

  validation {
    condition     = length(setsubtract(var.rds_public_environments, ["dev", "prod"])) == 0
    error_message = "rds_public_environments may only contain \"dev\" and \"prod\"."
  }
}

variable "rds_operator_prefix_list_name" {
  type        = string
  description = <<-EOT
    Name of a customer-managed prefix list whose entries may reach RDS. The
    list is created and edited outside Terraform (aws ec2 create/modify
    managed-prefix-list), so operator addresses never appear in this
    repository and a full apply cannot remove them. Empty disables the lookup.
  EOT
  default     = ""
}

variable "rds_engine_version" {
  type        = string
  description = "Postgres version a new MetaTracker RDS instance is created with. A major version alone, such as 17, takes the minor version RDS currently offers. An existing instance ignores this: upgrades are done outside Terraform."
  default     = "17"
}

// Time-series database: an optional second Postgres instance, production only.

variable "enable_timeseries_database" {
  type        = bool
  description = "Whether this mission gets a separate Postgres instance for time-series data, with its own security group, owner secret and read-only secret. It is created only in a prod-* workspace; a development workspace ignores the flag."
  default     = false
}

variable "timeseries_database_engine_version" {
  type        = string
  description = "Postgres version of the time-series database. A major version alone, such as 17, takes the minor version RDS currently offers and follows minor upgrades."
  default     = "17"
}

variable "timeseries_database_instance_class" {
  type        = string
  description = "Instance class of the time-series database."
  default     = "db.t4g.small"
}

variable "timeseries_database_allocated_storage" {
  type        = number
  description = "Storage in GiB the time-series database is created with."
  default     = 50

  validation {
    condition     = var.timeseries_database_allocated_storage >= 20
    error_message = "timeseries_database_allocated_storage must be at least 20 GiB, the smallest gp3 volume RDS offers."
  }
}

variable "timeseries_database_max_allocated_storage" {
  type        = number
  description = "Ceiling in GiB for storage autoscaling on the time-series database, at least 10% above timeseries_database_allocated_storage. RDS grows the volume as it fills and never shrinks it."
  default     = 200

  validation {
    # Whole-number arithmetic: 10 * maximum >= 11 * allocated is the 10% rule
    # without the rounding a multiplication by 1.1 brings.
    condition     = var.timeseries_database_max_allocated_storage * 10 >= var.timeseries_database_allocated_storage * 11
    error_message = "timeseries_database_max_allocated_storage must be at least 10% above timeseries_database_allocated_storage, which RDS requires for storage autoscaling."
  }
}

// MCP server: an optional Lambda function behind an HTTP API, production only.

variable "enable_mcp_server" {
  type        = bool
  description = "Whether this mission gets what its MCP server needs before an image exists: the ECR repository, the secrets, the function's security group and the API Gateway HTTP API whose address is the OAuth callback. It is created only in a prod-* workspace and needs enable_timeseries_database, the database the server reads and keeps its tokens on."
  default     = false

  validation {
    condition     = !var.enable_mcp_server || var.enable_timeseries_database
    error_message = "enable_mcp_server needs enable_timeseries_database: the MCP server reads the time-series database and keeps its token store on the same instance."
  }
}

variable "enable_mcp_lambda" {
  type        = bool
  description = "Whether to create the MCP server Lambda function and route the HTTP API to it. Turn it on once an image is in the ECR repository and the OAuth secret is filled; it needs enable_mcp_server and mcp_image_tag. The function reaches the database through the Lambda VPC settings (enable_lambda_vpc, lambda_vpc_subnet_ids)."
  default     = false

  validation {
    condition     = !var.enable_mcp_lambda || var.enable_mcp_server
    error_message = "enable_mcp_lambda needs enable_mcp_server, which creates the repository, secrets and API the function uses."
  }
}

variable "mcp_image_tag" {
  type        = string
  description = "Immutable MCP server ECR image tag; required when enable_mcp_lambda is on in a prod-* workspace"
  default     = ""

  validation {
    condition     = trimspace(var.mcp_image_tag) == "" || lower(trimspace(var.mcp_image_tag)) != "latest"
    error_message = "mcp_image_tag must be immutable; the mutable latest tag is not allowed."
  }
}

variable "mcp_server_data_source" {
  type        = string
  description = "Which database the MCP server's tools read. timeseries is the mission's time-series database. dev-metatracker is the MetaTracker database of the mission's development workspace: that workspace then stores read-only credentials for it and admits the server function's security group, and the production workspace gives those credentials to the function. The server takes one database host, so this is a choice and not an addition."
  default     = "timeseries"

  validation {
    condition     = contains(["timeseries", "dev-metatracker"], var.mcp_server_data_source)
    error_message = "mcp_server_data_source must be timeseries or dev-metatracker."
  }
}

variable "mcp_function_private_ecr_name" {
  type        = string
  description = "Name of the ECR repository for the MCP server image; the function is named after it. Empty uses <mission_name>_sdc_aws_mcp_server, the name the server repository's build pushes to."
  default     = ""
}

variable "mcp_server_memory_size" {
  type        = number
  description = "Memory in MB of the MCP server function."
  default     = 1024
}

variable "mcp_server_timeout" {
  type        = number
  description = "Timeout in seconds of the MCP server function. An HTTP API waits at most 30 seconds for its integration, so a longer timeout could never be used."
  default     = 30

  validation {
    condition     = var.mcp_server_timeout >= 1 && var.mcp_server_timeout <= 30 && floor(var.mcp_server_timeout) == var.mcp_server_timeout
    error_message = "mcp_server_timeout must be a whole number of seconds from 1 to 30, the longest an HTTP API waits for its integration."
  }
}

variable "mcp_server_throttling_rate_limit" {
  type        = number
  description = "Requests per second the MCP server HTTP API admits across all routes before it answers 429."
  default     = 10
}

variable "mcp_server_throttling_burst_limit" {
  type        = number
  description = "Burst of requests the MCP server HTTP API admits across all routes before it answers 429."
  default     = 20
}

variable "mcp_server_reserved_concurrency" {
  type        = number
  description = "The most copies of the MCP server function that run at once (its reserved concurrency). Each copy holds one token_manager connection to the token store while it is warm, so this also caps those connections; keep it under the role's connection limit set by scripts/create_mcp_token_store.sh. Requests over the cap are throttled. Lambda refuses a reservation that would leave the account fewer than 100 unreserved executions; -1 reserves nothing and removes the cap."
  default     = 10

  validation {
    condition     = var.mcp_server_reserved_concurrency >= -1 && floor(var.mcp_server_reserved_concurrency) == var.mcp_server_reserved_concurrency
    error_message = "mcp_server_reserved_concurrency must be a whole number of at least -1, where -1 means unreserved."
  }
}

variable "mcp_server_token_ttl_days_max" {
  type        = number
  description = "Longest lifetime in days of a bearer token minted on the MCP server's token page. The page offers nothing longer and no token that never expires."
  default     = 90

  validation {
    condition     = var.mcp_server_token_ttl_days_max >= 1 && floor(var.mcp_server_token_ttl_days_max) == var.mcp_server_token_ttl_days_max
    error_message = "mcp_server_token_ttl_days_max must be a whole number of at least 1."
  }
}

variable "mcp_server_enabled_tools" {
  type        = list(string)
  description = "The server's ENABLED_TOOLS: the tool directories it loads. Only the dependencies of the tools the image was built with are installed, and a listed tool that is not in the image is skipped with a log line, so every entry must also be in the deployment root's mcp_image_enabled_tools. To add a tool, add it there, apply the deployment root and release a new image tag before adding it here."
  default     = ["execute_sql", "make_plot", "mission_assistant"]
}

variable "mcp_server_hostname" {
  type        = string
  description = "DNS name of an optional custom domain for the MCP server, without a scheme. Once this and mcp_server_certificate_arn are set, the server is served at https://<hostname>/mcp and the HTTP API's own endpoint stops answering."
  default     = ""
}

variable "mcp_server_certificate_arn" {
  type        = string
  description = "ARN of the issued ACM certificate for mcp_server_hostname, in the deployment region."
  default     = ""
}

variable "mcp_server_route53_zone_id" {
  type        = string
  description = "Route 53 hosted zone to create the alias record for mcp_server_hostname in. Empty creates no record, for a zone managed elsewhere."
  default     = ""
}

variable "mcp_server_oauth_provider_type" {
  type        = string
  description = "The server's OAUTH_PROVIDER_TYPE: github for a GitHub OAuth app, oidc for any OpenID Connect provider."
  default     = "github"

  validation {
    condition     = contains(["github", "oidc"], var.mcp_server_oauth_provider_type)
    error_message = "mcp_server_oauth_provider_type must be github or oidc."
  }
}

variable "mcp_server_oauth_provider_url" {
  type        = string
  description = "The server's OAUTH_PROVIDER_URL: the issuer whose /.well-known/openid-configuration names the authorization and token endpoints. The default is GitHub's; https://github.com alone serves no such document."
  default     = "https://github.com/login/oauth"
}

variable "mcp_server_oauth_allowed_groups" {
  type        = list(string)
  description = "The server's OAUTH_ALLOWED_GROUPS: a user must belong to one of these to sign in. For GitHub these are organization logins."
  default     = []
}

// Pipeline health: alarms, dashboard and reconciliation for every workspace.
// Everything these gate is additive; defaults create the monitoring but
// deliver nothing until a mission opts in to a destination.

variable "enable_pipeline_alarms" {
  type        = bool
  description = "Whether to create the pipeline alert topic, the per-stage CloudWatch alarms and log metric filters, the composite alarm and the dashboard for this workspace. Creates new resources only."
  default     = true
}

variable "enable_pipeline_reconciliation" {
  type        = bool
  description = "Whether to create the scheduled reconciliation Lambda that compares the mission buckets with MetaTracker and Timestream and publishes the SWxSOC/Pipeline/<env>-<mission> metrics, plus the alarms on those metrics when enable_pipeline_alarms is true."
  default     = true
}

variable "pipeline_alert_emails" {
  type        = list(string)
  description = "Email addresses subscribed to the pipeline alert topic. Each must confirm the subscription SNS sends it. Empty subscribes nobody."
  default     = []

  validation {
    condition     = alltrue([for address in var.pipeline_alert_emails : can(regex("^[^@\\s]+@[^@\\s]+\\.[^@\\s]+$", address))])
    error_message = "Every pipeline_alert_emails entry must be an email address."
  }
}

variable "enable_pipeline_alerts_mattermost" {
  type        = bool
  description = "Whether to post pipeline alarm transitions to the mission's Mattermost channel through a notifier Lambda that reuses the mission's Mattermost secret. Requires enable_mattermost."
  default     = false

  validation {
    condition     = !var.enable_pipeline_alerts_mattermost || var.enable_mattermost
    error_message = "enable_pipeline_alerts_mattermost needs enable_mattermost, which supplies the Mattermost secret the notifier posts with."
  }
}

variable "pipeline_reconciliation_interval_minutes" {
  type        = number
  description = "Minutes between reconciliation runs; also the period of the alarms on the reconciliation metrics. The window must cover this interval plus the grace period."
  default     = 60

  validation {
    condition     = var.pipeline_reconciliation_interval_minutes >= 5 && var.pipeline_reconciliation_interval_minutes <= 1440 && floor(var.pipeline_reconciliation_interval_minutes) == var.pipeline_reconciliation_interval_minutes
    error_message = "pipeline_reconciliation_interval_minutes must be a whole number of minutes between 5 and 1440."
  }

  # On this variable because the grace validation already reads the window;
  # a window validation that read the grace back would be a dependency cycle.
  validation {
    condition     = var.pipeline_reconciliation_interval_minutes + var.pipeline_reconciliation_grace_minutes <= var.pipeline_reconciliation_window_hours * 60
    error_message = "pipeline_reconciliation_interval_minutes plus pipeline_reconciliation_grace_minutes must fit inside pipeline_reconciliation_window_hours, so every object is inside the window on at least one run after its grace period."
  }
}

variable "pipeline_reconciliation_window_hours" {
  type        = number
  description = "How far back each reconciliation run looks at object creation times. Timestream keeps 30 days, so the window must not exceed 720 hours. It must cover the run interval plus the grace period, or an object that is too fresh for one run is already outside the window at the next and is never judged."
  default     = 24

  validation {
    condition     = var.pipeline_reconciliation_window_hours >= 1 && var.pipeline_reconciliation_window_hours <= 720
    error_message = "pipeline_reconciliation_window_hours must be between 1 and 720."
  }
}

variable "pipeline_reconciliation_grace_minutes" {
  type        = number
  description = "Objects newer than this are assumed to still be moving through the chain and are not judged yet."
  default     = 60

  validation {
    condition     = var.pipeline_reconciliation_grace_minutes >= 1 && var.pipeline_reconciliation_grace_minutes * 60 < var.pipeline_reconciliation_window_hours * 3600
    error_message = "pipeline_reconciliation_grace_minutes must be at least 1 and shorter than the window."
  }
}

variable "pipeline_reconciliation_ignore_key_regex" {
  type        = string
  description = "Incoming-bucket keys matching this regular expression are never counted as unsorted (directory markers and the static index files by default). Empty ignores nothing."
  default     = "(^|/)(index\\.html|list\\.js)$|/$"
}

variable "pipeline_lambda_duration_alarm_fraction" {
  type        = number
  description = "A Lambda stage alarms when its maximum duration reaches this fraction of its timeout."
  default     = 0.9

  validation {
    condition     = var.pipeline_lambda_duration_alarm_fraction > 0 && var.pipeline_lambda_duration_alarm_fraction <= 1
    error_message = "pipeline_lambda_duration_alarm_fraction must be greater than 0 and at most 1."
  }
}

variable "pipeline_sqs_oldest_message_age_threshold_seconds" {
  type        = number
  description = "An instrument queue alarms when its oldest message is older than this, meaning the external consumer has stopped. Must stay below the queue's four-day retention."
  default     = 21600

  validation {
    condition     = var.pipeline_sqs_oldest_message_age_threshold_seconds >= 60 && var.pipeline_sqs_oldest_message_age_threshold_seconds < 345600
    error_message = "pipeline_sqs_oldest_message_age_threshold_seconds must be between 60 and the four-day queue retention."
  }
}
