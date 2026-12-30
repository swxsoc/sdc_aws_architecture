# Validates the checked-in demo.tfvars itself, rather than a copy of its
# values, in the two states the dev-demo workspace passes through: the
# bootstrap apply with every Lambda off, and the steady state with all three
# Lambdas on, which is how the file is checked in. The variables come from the
# file on the command line, so this file must be run alone (a -var-file
# applies to every test file):
#
#   TF_WORKSPACE=dev-demo terraform test -filter=demo.tftest.hcl -var-file=demo.tfvars
#
# make tf-test-pipeline and CI run it that way. The pattern works for any
# mission's tfvars: only the override_data blocks below are demo-specific.
mock_provider "aws" {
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

# The checked-in tfvars with the three Lambda flags turned back off: the first
# apply of a mission rebuilt from nothing, before any image exists.
run "demo_tfvars_bootstrap" {
  command = plan

  variables {
    enable_processing_lambda = false
    enable_sorting_lambda    = false
    enable_artifacts_lambda  = false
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
      arn = "arn:aws:secretsmanager:us-east-1:123456789012:secret:swxsoc/dev/demo/communications/mattermost"
      id  = "swxsoc/dev/demo/communications/mattermost"
      tags = {
        Environment = "Development"
        ManagedBy   = "external"
        Mission     = "demo"
        Service     = "communications"
      }
    }
  }

  override_data {
    target          = data.aws_secretsmanager_secret_version.mattermost[0]
    override_during = plan
    values = {
      secret_string = "{\"channel_id\":\"demo-channel-123\",\"token\":\"demo-token-123\"}"
    }
  }

  assert {
    condition     = terraform.workspace == "dev-demo" && var.mission_name == "demo"
    error_message = "Run this file under TF_WORKSPACE=dev-demo with -var-file=demo.tfvars."
  }

  assert {
    condition = (
      length(resource.aws_lambda_function.aws_sdc_processing_lambda_function) == 0 &&
      length(resource.aws_lambda_function.sorting_lambda_function) == 0 &&
      length(resource.aws_lambda_function.aws_sdc_artifacts_lambda_function) == 0 &&
      length(resource.aws_lambda_function.aws_sdc_concating_lambda_function) == 0
    )
    error_message = "demo.tfvars with every enable_*_lambda flag false must plan the bootstrap state: no Lambda and no image tag needed."
  }

  assert {
    condition     = sort(keys(resource.aws_s3_bucket.sdc_buckets)) == sort(["demo-craft", "demo-swsoc-incoming"])
    error_message = "demo.tfvars must create exactly the incoming and craft buckets: demo is craft only."
  }

  # Names other repositories derive from the mission name, which demo.tfvars
  # must therefore spell exactly this way: the Lambda image buildspecs push to
  # <mission>_sdc_aws_<component>_lambda and pull the base image from
  # <mission>-swsoc-docker-lambda-base; swxsoc's Timestream logger writes to
  # <mission>_sdc_aws_logs / <mission>_sdc_aws_s3_bucket_log_table; and the
  # smoke test in the deployment root uploads to <mission>-swsoc-incoming.
  assert {
    condition = (
      var.processing_function_private_ecr_name == "${var.mission_name}_sdc_aws_processing_lambda" &&
      var.sorting_function_private_ecr_name == "${var.mission_name}_sdc_aws_sorting_lambda" &&
      var.artifacts_function_private_ecr_name == "${var.mission_name}_sdc_aws_artifacts_lambda" &&
      var.docker_base_public_ecr_name == "${var.mission_name}-swsoc-docker-lambda-base" &&
      var.timestream_database_name == "${var.mission_name}_sdc_aws_logs" &&
      var.timestream_s3_logs_table_name == "${var.mission_name}_sdc_aws_s3_bucket_log_table" &&
      var.incoming_bucket_name == "${var.mission_name}-swsoc-incoming"
    )
    error_message = "demo.tfvars must keep the names the Lambda buildspecs, the swxsoc package, and the demo smoke test derive from the mission name."
  }

  assert {
    condition = (
      var.needs_concating == false &&
      var.enable_grafana_secret == false &&
      var.enable_mattermost == true &&
      local.mattermost_secret_name == "swxsoc/dev/demo/communications/mattermost" &&
      length(data.aws_secretsmanager_secret.grafana) == 0
    )
    error_message = "demo stays minimal: no concating, no Grafana, and one external secret, the dev-demo Mattermost secret."
  }

  # Health alerts reach the demo Mattermost channel from the bootstrap apply
  # on: the notifier does not wait for any pipeline Lambda.
  assert {
    condition = (
      var.enable_pipeline_alerts_mattermost == true &&
      length(resource.aws_lambda_function.pipeline_alert_notifier) == 1 &&
      resource.aws_lambda_function.pipeline_alert_notifier[0].function_name == "dev-demo_pipeline_alert_notifier" &&
      resource.aws_lambda_function.pipeline_alert_notifier[0].environment[0].variables["MATTERMOST_CHANNEL_ID"] == "demo-channel-123" &&
      length(resource.aws_sns_topic_subscription.pipeline_alert_notifier) == 1 &&
      resource.aws_sns_topic_subscription.pipeline_alert_notifier[0].protocol == "lambda" &&
      length(resource.aws_lambda_permission.pipeline_alert_notifier_sns) == 1
    )
    error_message = "demo.tfvars must opt in to enable_pipeline_alerts_mattermost, which plans the alert notifier Lambda, subscribed to the pipeline alert topic, posting to the demo channel."
  }
}

# The tfvars as checked in, with the three Lambdas on: the state the mission
# reached after bootstrap. Only the image tags are supplied, as an apply
# supplies them. Exercises the full notification fan-out.
run "demo_tfvars_all_lambdas" {
  command = plan

  variables {
    pf_image_tag = "test-immutable-sha"
    sf_image_tag = "test-immutable-sha"
    af_image_tag = "test-immutable-sha"
  }

  assert {
    condition = (
      var.enable_processing_lambda == true &&
      var.enable_sorting_lambda == true &&
      var.enable_artifacts_lambda == true &&
      var.enable_concating_lambda == false &&
      var.adopt_existing_lambda_log_groups == false
    )
    error_message = "demo.tfvars as checked in must turn on the sorting, processing, and artifacts Lambdas, leave concating off, and adopt no log groups."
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
      arn = "arn:aws:secretsmanager:us-east-1:123456789012:secret:swxsoc/dev/demo/communications/mattermost"
      id  = "swxsoc/dev/demo/communications/mattermost"
      tags = {
        Environment = "Development"
        ManagedBy   = "external"
        Mission     = "demo"
        Service     = "communications"
      }
    }
  }

  override_data {
    target          = data.aws_secretsmanager_secret_version.mattermost[0]
    override_during = plan
    values = {
      secret_string = "{\"channel_id\":\"demo-channel-123\",\"token\":\"demo-token-123\"}"
    }
  }

  # Incoming bucket -> sorting Lambda
  assert {
    condition = (
      length(resource.aws_s3_bucket_notification.bucket_notification) == 1 &&
      length(resource.aws_s3_bucket_notification.bucket_notification[0].lambda_function) == 1
    )
    error_message = "The incoming bucket must notify the sorting Lambda."
  }

  # Instrument buckets -> one SNS topic per instrument, one notification per
  # data level -> processing and artifacts Lambdas
  assert {
    condition = (
      length(resource.aws_s3_bucket_notification.pf_bucket_notification) == 1 &&
      alltrue([for n in resource.aws_s3_bucket_notification.pf_bucket_notification : length(n.topic) == length(var.valid_data_levels)]) &&
      keys(resource.aws_sns_topic_subscription.pf_sns_topic_subscription) == ["demo-craft"] &&
      keys(resource.aws_sns_topic_subscription.af_sns_topic_subscription) == ["demo-craft"]
    )
    error_message = "The craft bucket, the only instrument bucket, must fan out every data level to the processing and artifacts Lambdas."
  }

  # S3 rejects overlapping prefixes for the same event type, so each level is
  # matched as a folder (l1/), not as a bare name that also matches l1c.
  assert {
    condition = alltrue([
      for n in resource.aws_s3_bucket_notification.pf_bucket_notification :
      [for t in n.topic : t.filter_prefix] == [for level in var.valid_data_levels : "${level}/"]
    ])
    error_message = "Each data level's notification prefix must end in a slash so that levels such as l1 and l1c do not overlap."
  }

  assert {
    condition = (
      resource.aws_lambda_function.aws_sdc_processing_lambda_function[0].environment[0].variables["SWXSOC_MISSION"] == "demo" &&
      resource.aws_lambda_function.aws_sdc_processing_lambda_function[0].environment[0].variables["SWXSOC_INCOMING_BUCKET"] == "demo-swsoc-incoming" &&
      resource.aws_lambda_function.aws_sdc_processing_lambda_function[0].environment[0].variables["GRAFANA_API_KEY"] == "" &&
      resource.aws_lambda_function.aws_sdc_artifacts_lambda_function[0].environment[0].variables["MATTERMOST_CHANNEL_ID"] == "demo-channel-123" &&
      resource.aws_lambda_function.sorting_lambda_function[0].environment[0].variables["COMMS_PLATFORM"] == "mattermost"
    )
    error_message = "All three demo Lambdas must select the demo mission; artifacts and sorting must post to Mattermost."
  }

  assert {
    condition = alltrue([
      for g in [resource.aws_cloudwatch_log_group.processing[0], resource.aws_cloudwatch_log_group.sorting[0], resource.aws_cloudwatch_log_group.artifacts[0]] :
      g.retention_in_days == var.lambda_log_retention_days && g.tags["Mission"] == "demo"
    ])
    error_message = "Every demo Lambda log group keeps the tfvars retention."
  }
}
