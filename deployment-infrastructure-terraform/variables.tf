variable "deployment_region" {
  type        = string
  description = "AWS region containing the private ECR repositories, CodeBuild projects, and Lambda functions"
  default     = "us-east-1"
}

variable "adopt_existing_codebuild_projects" {
  type        = bool
  description = "Whether declarative import blocks should adopt the existing CodeBuild projects and webhooks"
  default     = true
}

variable "shared_codeconnection_arn" {
  type        = string
  description = "CodeConnection used for SWxSOC repositories"
  default     = "arn:aws:codeconnections:us-east-1:351967858401:connection/c1e46862-71d8-44de-bcbb-2c2fe83b4b94"
}

variable "padre_codeconnection_arn" {
  type        = string
  description = "CodeConnection used for PADRE repositories"
  default     = "arn:aws:codeconnections:us-east-1:351967858401:connection/903691fc-989f-4405-b420-2e2393aa1e43"
}

variable "hermes_codeconnection_arn" {
  type        = string
  description = "CodeConnection used for HERMES repositories"
  default     = "arn:aws:codestar-connections:us-east-1:351967858401:connection/4296e8d0-c3c9-4470-9d58-b955889ce226"
}

variable "gdc_codeconnection_name" {
  type        = string
  description = "Name of the existing CodeConnection for the Geospace-Dynamics-Constellation GitHub organization; empty falls back to the account-level GitHub credential"
  default     = "swxsoc-connection-gh-gdc"
}

variable "mcp_image_enabled_tools" {
  type        = list(string)
  description = "The tools a mission's MCP server image is built with: the build installs only these tools' dependencies. It reaches the build as the MCP_ENABLED_TOOLS variable of each build_<mission>_sdc_aws_mcp_server project (one list for every mission that has one). It must contain every tool in the pipeline root's mcp_server_enabled_tools, and a change takes effect in the next image built, so release a new tag after applying it."
  default     = ["execute_sql", "make_plot", "mission_assistant"]

  validation {
    condition     = length(var.mcp_image_enabled_tools) > 0 && alltrue([for tool in var.mcp_image_enabled_tools : can(regex("^[A-Za-z0-9_]+$", tool))])
    error_message = "mcp_image_enabled_tools must name at least one tool directory, using letters, digits and underscores only."
  }
}

variable "codebuild_log_retention_days" {
  type        = number
  description = "CloudWatch retention in days for every managed CodeBuild log group"
  default     = 90

  validation {
    condition     = contains([1, 3, 5, 7, 14, 30, 60, 90, 120, 150, 180, 365, 400, 545, 731, 1096, 1827, 2192, 2557, 2922, 3288, 3653], var.codebuild_log_retention_days)
    error_message = "codebuild_log_retention_days must be a CloudWatch Logs supported retention period."
  }
}

variable "enable_demo_smoke_test_schedule" {
  type        = bool
  description = "Whether the demo-smoke-test project runs on demo_smoke_test_schedule. On now that the dev-demo workspace is bootstrapped and the processing image includes demo_craft. Set false while rebuilding dev-demo from nothing, because every run fails at the processing stage until then; the project can always be started by hand."
  default     = true
}

variable "demo_smoke_test_schedule" {
  type        = string
  description = "EventBridge schedule expression for the demo mission smoke test. The default runs it at 13:00 UTC on weekdays (Monday to Friday) and skips the weekend."
  default     = "cron(0 13 ? * MON-FRI *)"

  validation {
    condition     = can(regex("^(cron|rate)\\(.+\\)$", var.demo_smoke_test_schedule))
    error_message = "demo_smoke_test_schedule must be an EventBridge cron(...) or rate(...) expression."
  }
}

variable "enable_pipeline_status_dashboard" {
  type        = bool
  description = "Whether to create the account-wide swxsoc-pipeline-status dashboard and the Lambda-rendered status widget behind it. Additive only; the widget reads the <env><mission>-pipeline-* alarms the pipeline root creates."
  default     = true
}

variable "pipeline_status_history_days" {
  type        = number
  description = "How many days of alarm history the status widget lists as recent events"
  default     = 14

  validation {
    condition     = var.pipeline_status_history_days >= 1 && var.pipeline_status_history_days <= 30 && floor(var.pipeline_status_history_days) == var.pipeline_status_history_days
    error_message = "pipeline_status_history_days must be a whole number between 1 and 30; CloudWatch keeps alarm history for 30 days."
  }
}

variable "pipeline_status_widget_height" {
  type        = number
  description = "Height in dashboard grid rows of each environment's status widget; the widget scrolls when its content is taller"
  default     = 24

  validation {
    condition     = var.pipeline_status_widget_height >= 6 && var.pipeline_status_widget_height <= 1000 && floor(var.pipeline_status_widget_height) == var.pipeline_status_widget_height
    error_message = "pipeline_status_widget_height must be a whole number of dashboard rows between 6 and 1000; CloudWatch dashboard positions and sizes are integers."
  }
}

variable "pipeline_status_log_retention_days" {
  type        = number
  description = "CloudWatch retention in days for the status widget Lambda log group"
  default     = 14

  validation {
    condition     = contains([1, 3, 5, 7, 14, 30, 60, 90, 120, 150, 180, 365, 400, 545, 731, 1096, 1827, 2192, 2557, 2922, 3288, 3653], var.pipeline_status_log_retention_days)
    error_message = "pipeline_status_log_retention_days must be a CloudWatch Logs supported retention period."
  }
}

variable "pipeline_status_contact" {
  type        = string
  description = "Who to contact about the pipeline, shown as a \"Contact: ...\" line at the foot of the status dashboard (for example a Mattermost channel name or an email address). Empty hides the line unless pipeline_status_contact_url is set. Not set in the repository; pass it at apply time."
  default     = ""
}

variable "pipeline_status_contact_url" {
  type        = string
  description = "https URL the contact line links to (for example the Mattermost channel). Shown as the link text when pipeline_status_contact is empty. Not set in the repository; pass it at apply time."
  default     = ""

  validation {
    condition     = var.pipeline_status_contact_url == "" || startswith(var.pipeline_status_contact_url, "https://")
    error_message = "pipeline_status_contact_url must be empty or start with https://."
  }
}

variable "bounded_build_missions" {
  type        = set(string)
  description = "Missions whose build roles are capped by a permissions boundary, and whose deployment project can do no more than a targeted image deployment. \"swxsoc\" covers the shared roles: the executor, alert, base architecture and dependency trigger builds. Add a mission once its builds have run cleanly. A full Terraform apply does not run in a listed mission's deployment project."
  default     = ["demo"]

  validation {
    condition = alltrue([
      for mission in var.bounded_build_missions :
      contains(["demo", "gdc", "hermes", "impax", "padre", "swxsoc", "swxsoc_pipeline"], mission)
    ])
    error_message = "bounded_build_missions may only name demo, gdc, hermes, impax, padre, swxsoc or swxsoc_pipeline."
  }
}

variable "account_codeconnection_name" {
  type        = string
  description = "Name of the CodeConnection that is CodeBuild's account-level GitHub credential. Projects without a connection of their own fetch their source with it, so their roles may use it. Empty grants none."
  default     = "hermes-github"
}
