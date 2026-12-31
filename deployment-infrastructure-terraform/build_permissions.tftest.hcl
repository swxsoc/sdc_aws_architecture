mock_provider "aws" {}

override_data {
  target = data.aws_caller_identity.current
  values = {
    account_id = "123456789012"
  }
}

override_data {
  target = data.aws_partition.current
  values = {
    partition = "aws"
  }
}

override_data {
  target = data.aws_region.current
  values = {
    name = "us-east-1"
  }
}

override_data {
  target = data.aws_codestarconnections_connection.gdc[0]
  values = {
    arn = "arn:aws:codeconnections:us-east-1:123456789012:connection/00000000-0000-0000-0000-000000000000"
  }
}

override_data {
  target = data.aws_codestarconnections_connection.account[0]
  values = {
    arn = "arn:aws:codestar-connections:us-east-1:123456789012:connection/11111111-1111-1111-1111-111111111111"
  }
}

override_resource {
  target          = aws_iam_policy.codebuild_boundary
  override_during = plan
  values = {
    arn = "arn:aws:iam::123456789012:policy/boundary"
  }
}

variables {
  adopt_existing_codebuild_projects = false
}

run "image_builds_reach_only_their_own_targets" {
  command = plan

  # No role may start builds by wildcard, push to every repository, or manage
  # the registry.
  assert {
    condition = alltrue([
      for name, policy in resource.aws_iam_role_policy.codebuild :
      !strcontains(policy.policy, "project/build_*") &&
      alltrue([
        for statement in jsondecode(policy.policy).Statement :
        !contains(statement.Action, "codebuild:*") && (
          statement.Sid == "TerraformManagedServices" ||
          (!contains(statement.Action, "ecr:*") && !contains(statement.Action, "ecr-public:*"))
        )
      ])
    ])
    error_message = "Only the broad deployment grant may still carry ecr:* or ecr-public:*, and no role may start builds by wildcard."
  }

  assert {
    condition = (
      [for s in jsondecode(resource.aws_iam_role_policy.codebuild["codebuild-build_padre_sdc_aws_sorting_lambda-service-role"].policy).Statement : s.Resource if s.Sid == "StartDownstreamBuilds"][0]
      == ["arn:aws:codebuild:us-east-1:123456789012:project/build_padre_sdc_aws_pipeline_architecture"] &&
      sort([for s in jsondecode(resource.aws_iam_role_policy.codebuild["padre-sdc-aws-base-docker-image"].policy).Statement : s.Resource if s.Sid == "StartDownstreamBuilds"][0])
      == tolist([
        "arn:aws:codebuild:us-east-1:123456789012:project/build_padre_sdc_aws_artifact_lambda",
        "arn:aws:codebuild:us-east-1:123456789012:project/build_padre_sdc_aws_concating_lambda",
        "arn:aws:codebuild:us-east-1:123456789012:project/build_padre_sdc_aws_processing_lambda",
        "arn:aws:codebuild:us-east-1:123456789012:project/build_padre_sdc_aws_sorting_lambda",
      ]) &&
      [for s in jsondecode(resource.aws_iam_role_policy.codebuild["codebuild-build_aws_sdc_alert_lambda_function-service-role"].policy).Statement : s.Resource if s.Sid == "StartDownstreamBuilds"][0]
      == ["arn:aws:codebuild:us-east-1:123456789012:project/build_swxsoc_sdc_aws_base_architecture"] &&
      length([for s in jsondecode(resource.aws_iam_role_policy.codebuild["codebuild-trigger_rebuild-service-role"].policy).Statement : s.Resource if s.Sid == "StartDownstreamBuilds"][0]) == 6 &&
      alltrue([
        for name, policy in resource.aws_iam_role_policy.codebuild :
        length([for s in jsondecode(policy.policy).Statement : s if s.Sid == "StartDownstreamBuilds"]) == 0
        if strcontains(name, "pipeline_architecture") || strcontains(name, "pipeline-architecture") || strcontains(name, "base-architecture")
      ])
    )
    error_message = "Each image and trigger build may start exactly the projects its buildspec starts, and deployment builds start none."
  }

  assert {
    condition = (
      [for s in jsondecode(resource.aws_iam_role_policy.codebuild["codebuild-build_padre_sdc_aws_sorting_lambda-service-role"].policy).Statement : s.Condition if s.Sid == "StartDownstreamBuilds"][0].Null
      == {
        "codebuild:environment.image" = "true"
        "codebuild:serviceRole"       = "true"
        "codebuild:source.buildspec"  = "true"
        "codebuild:source.location"   = "true"
      } &&
      sort([for s in jsondecode(resource.aws_iam_role_policy.codebuild["codebuild-build_padre_sdc_aws_sorting_lambda-service-role"].policy).Statement : s.Condition if s.Sid == "StartDownstreamBuilds"][0]["ForAllValues:StringEquals"]["codebuild:environment.environmentVariables.name"])
      == tolist(["CDK_ENVIRONMENT", "LAMBDA_PIPELINE", "MISSION_NAME", "TAG"]) &&
      sort([for s in jsondecode(resource.aws_iam_role_policy.codebuild["padre-sdc-aws-base-docker-image"].policy).Statement : s.Condition if s.Sid == "StartDownstreamBuilds"][0]["ForAllValues:StringEquals"]["codebuild:environment.environmentVariables.name"])
      == tolist(["CDK_ENVIRONMENT", "PUBLIC_ECR_REPO"]) &&
      flatten([[for s in jsondecode(resource.aws_iam_role_policy.codebuild["codebuild-trigger_rebuild-service-role"].policy).Statement : s.Condition if s.Sid == "StartDownstreamBuilds"][0]["ForAllValues:StringEquals"]["codebuild:environment.environmentVariables.name"]])
      == ["CDK_ENVIRONMENT"]
    )
    error_message = "A downstream build may be started only with the variables the buildspec passes, and without replacing its buildspec, source, image or role."
  }

  assert {
    condition = (
      sort([for s in jsondecode(resource.aws_iam_role_policy.codebuild["codebuild-build_padre_sdc_aws_sorting_lambda-service-role"].policy).Statement : s.Resource if s.Sid == "PushImages"][0])
      == tolist([
        "arn:aws:ecr:us-east-1:123456789012:repository/dev-padre_sdc_aws_sorting_lambda",
        "arn:aws:ecr:us-east-1:123456789012:repository/padre_sdc_aws_sorting_lambda",
      ]) &&
      sort([for s in jsondecode(resource.aws_iam_role_policy.codebuild["codebuild-build_hermes_sdc_aws_artifact_lambda-service-role"].policy).Statement : s.Resource if s.Sid == "PushImages"][0])
      == tolist([
        "arn:aws:ecr:us-east-1:123456789012:repository/dev-sdc_aws_artifacts_lambda",
        "arn:aws:ecr:us-east-1:123456789012:repository/sdc_aws_artifacts_lambda",
      ]) &&
      flatten([[for s in jsondecode(resource.aws_iam_role_policy.codebuild["swxsoc-codebuild-demo-sorting-lambda"].policy).Statement : s.Resource if s.Sid == "PushImages"][0]])
      == ["arn:aws:ecr:us-east-1:123456789012:repository/dev-demo_sdc_aws_sorting_lambda"] &&
      sort([for s in jsondecode(resource.aws_iam_role_policy.codebuild["codebuild-build_swxsoc_pipeline_sdc_aws_base_docker_image-sr"].policy).Statement : s.Resource if s.Sid == "PushBaseImages"][0])
      == tolist([
        "arn:aws:ecr-public::123456789012:repository/dev-swxsoc-pipeline-docker-lambda-base",
        "arn:aws:ecr-public::123456789012:repository/swxsoc-pipeline-docker-lambda-base",
      ]) &&
      sort([for s in jsondecode(resource.aws_iam_role_policy.codebuild["codebuild-build_hermes_sdc_aws_base_docker_image-service-role"].policy).Statement : s.Resource if s.Sid == "PushBaseImages"][0])
      == tolist([
        "arn:aws:ecr-public::123456789012:repository/dev-swsoc-docker-lambda-base",
        "arn:aws:ecr-public::123456789012:repository/swsoc-docker-lambda-base",
      ]) &&
      length([for s in jsondecode(resource.aws_iam_role_policy.codebuild["padre-sdc-aws-base-docker-image"].policy).Statement : s if s.Sid == "PushImages"]) == 0
    )
    error_message = "Each image build may push only to the repositories its buildspec names."
  }

  # The impax base image project has no connection of its own.
  assert {
    condition     = strcontains(resource.aws_iam_role_policy.codebuild["codebuild-build_impax_sdc_aws_base_docker_image-sr"].policy, "connection/11111111-1111-1111-1111-111111111111")
    error_message = "A project that fetches its source with the account credential must be allowed to use that connection."
  }

  assert {
    condition = (
      sort([for s in jsondecode(resource.aws_iam_role_policy.codebuild["codebuild-padre-reprocessing-pipeline-service-role"].policy).Statement : s.Resource if s.Sid == "InvokeReprocessingLambda"][0])
      == tolist([
        "arn:aws:lambda:us-east-1:123456789012:function:dev-padre_sdc_aws_processing_lambda_function",
        "arn:aws:lambda:us-east-1:123456789012:function:padre_sdc_aws_processing_lambda_function",
      ]) &&
      [for s in jsondecode(resource.aws_iam_role_policy.codebuild["codebuild-padre-reprocessing-pipeline-service-role"].policy).Statement : s.Effect if s.Sid == "NoTerraformState"] == ["Deny"]
    )
    error_message = "Reprocessing requests may invoke only the PADRE processing functions and may not read Terraform state."
  }
}

run "only_demo_is_bounded_by_default" {
  command = plan

  assert {
    condition = sort(keys(resource.aws_iam_policy.codebuild_boundary)) == tolist([
      "swxsoc-codebuild-demo-artifact-lambda",
      "swxsoc-codebuild-demo-base-docker-image",
      "swxsoc-codebuild-demo-pipeline-architecture",
      "swxsoc-codebuild-demo-processing-lambda",
      "swxsoc-codebuild-demo-smoke-test",
      "swxsoc-codebuild-demo-sorting-lambda",
    ])
    error_message = "By default only the demo roles get a boundary."
  }

  assert {
    condition = alltrue([
      for name, role in resource.aws_iam_role.codebuild :
      contains(keys(resource.aws_iam_policy.codebuild_boundary), name)
      ? role.permissions_boundary == "arn:aws:iam::123456789012:policy/boundary" && resource.aws_iam_policy.codebuild_boundary[name].policy == resource.aws_iam_role_policy.codebuild[name].policy
      : role.permissions_boundary == null
    ])
    error_message = "A bounded role must carry a boundary equal to its managed policy, and the others none."
  }

  assert {
    condition = (
      !strcontains(resource.aws_iam_role_policy.codebuild["swxsoc-codebuild-demo-pipeline-architecture"].policy, "TerraformManagedServices") &&
      !strcontains(resource.aws_iam_role_policy.codebuild["swxsoc-codebuild-demo-pipeline-architecture"].policy, "iam:*") &&
      strcontains(resource.aws_iam_role_policy.codebuild["codebuild-build_padre_sdc_aws_pipeline_architecture-service-role"].policy, "TerraformManagedServices") &&
      !strcontains(resource.aws_iam_role_policy.codebuild["codebuild-build_padre_sdc_aws_pipeline_architecture-service-role"].policy, "DeployFunctions")
    )
    error_message = "Only a bounded mission's deployment project gets the deployment-only policy."
  }
}

run "every_mission_bounded" {
  command = plan

  variables {
    bounded_build_missions = ["demo", "gdc", "hermes", "impax", "padre", "swxsoc", "swxsoc_pipeline"]
  }

  assert {
    condition = (
      length(resource.aws_iam_policy.codebuild_boundary) == length(resource.aws_iam_role.codebuild) &&
      # IAM's limit for a managed policy.
      alltrue([for name, boundary in resource.aws_iam_policy.codebuild_boundary : length(boundary.policy) <= 6144])
    )
    error_message = "Every role must be bounded by a policy within IAM's size limit."
  }

  # No bounded role may change IAM, pass a role, or assume one.
  assert {
    condition = alltrue(flatten([
      for name, boundary in resource.aws_iam_policy.codebuild_boundary : [
        for statement in jsondecode(boundary.policy).Statement : [
          for action in statement.Action :
          !startswith(action, "sts:Assume") && (!startswith(action, "iam:") || startswith(action, "iam:Get") || startswith(action, "iam:List"))
        ] if statement.Effect == "Allow"
      ]
    ]))
    error_message = "A bounded build role may only read IAM."
  }

  assert {
    condition = (
      sort([for s in jsondecode(resource.aws_iam_role_policy.codebuild["codebuild-build_padre_sdc_aws_pipeline_architecture-service-role"].policy).Statement : s.Resource if s.Sid == "DeployFunctions"][0])
      == tolist([
        "arn:aws:lambda:us-east-1:123456789012:function:dev-padre_sdc_aws_*",
        "arn:aws:lambda:us-east-1:123456789012:function:padre_sdc_aws_*",
      ]) &&
      sort([for s in jsondecode(resource.aws_iam_role_policy.codebuild["codebuild-build_padre_sdc_aws_pipeline_architecture-service-role"].policy).Statement : s.Resource if s.Sid == "ReadMissionSecrets"][0])
      == tolist([
        "arn:aws:secretsmanager:us-east-1:123456789012:secret:grafana-credentials-??????",
        "arn:aws:secretsmanager:us-east-1:123456789012:secret:swxsoc/dev/padre/*",
        "arn:aws:secretsmanager:us-east-1:123456789012:secret:swxsoc/prod/padre/*",
      ]) &&
      sort([for s in jsondecode(resource.aws_iam_role_policy.codebuild["codebuild-build_padre_sdc_aws_pipeline_architecture-service-role"].policy).Statement : s.Resource if s.Sid == "WriteTerraformState"][0])
      == tolist([
        "arn:aws:s3:::smce-swsoc-terraform/env:/dev-padre/smce-swsoc.terraform.tfstate",
        "arn:aws:s3:::smce-swsoc-terraform/env:/prod-padre/smce-swsoc.terraform.tfstate",
      ]) &&
      strcontains(resource.aws_iam_role_policy.codebuild["codebuild-build_padre_sdc_aws_pipeline_architecture-service-role"].policy, "ReadHttpApi") &&
      !strcontains(resource.aws_iam_role_policy.codebuild["codebuild-build_impax_sdc_aws_pipeline_architecture-service-role"].policy, "ReadHttpApi")
    )
    error_message = "A mission's deployment project must be limited to that mission's functions, secrets and state."
  }

  assert {
    condition = (
      sort([for s in jsondecode(resource.aws_iam_role_policy.codebuild["build_hermes_sdc_aws_pipeline_architecture-service-role"].policy).Statement : s.Resource if s.Sid == "DeployFunctions"][0])
      == tolist([
        "arn:aws:lambda:us-east-1:123456789012:function:dev-sdc_aws_*",
        "arn:aws:lambda:us-east-1:123456789012:function:sdc_aws_*",
      ]) &&
      strcontains(resource.aws_iam_role_policy.codebuild["codebuild-build_swxsoc_pipeline_sdc_aws_pipeline_architecture-sr"].policy, "secret:swxsoc/dev/swxsoc-pipeline/*") &&
      strcontains(resource.aws_iam_role_policy.codebuild["codebuild-build_swxsoc_pipeline_sdc_aws_pipeline_architecture-sr"].policy, "env:/dev-swxsoc_pipeline/") &&
      !strcontains(resource.aws_iam_role_policy.codebuild["swxsoc-codebuild-demo-pipeline-architecture"].policy, "prod")
    )
    error_message = "Function, secret and state names must follow each mission's own naming, and demo has no production."
  }

  assert {
    condition = (
      [for s in jsondecode(resource.aws_iam_role_policy.codebuild["swxsoc-codebuild-swxsoc-base-architecture"].policy).Statement : s.Resource if s.Sid == "WriteTerraformState"][0]
      == ["arn:aws:s3:::smce-swsoc-terraform/smce-swsoc.terraform.tfstate"] &&
      length([for s in jsondecode(resource.aws_iam_role_policy.codebuild["swxsoc-codebuild-swxsoc-base-architecture"].policy).Statement : s if s.Sid == "ReadMissionSecrets"]) == 0
    )
    error_message = "The base deployment project writes only the base state and reads no secret values."
  }
}

run "reject_an_unknown_bounded_mission" {
  command = plan

  variables {
    bounded_build_missions = ["padre", "hermes-soc"]
  }

  expect_failures = [var.bounded_build_missions]
}
