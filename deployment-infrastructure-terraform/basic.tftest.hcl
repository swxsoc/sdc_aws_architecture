mock_provider "aws" {}

run "plan_deployment_projects" {
  command = plan

  variables {
    adopt_existing_codebuild_projects = false
  }

  override_data {
    target = data.aws_caller_identity.current
    values = {
      account_id = "123456789012"
    }
  }

  override_data {
    target = data.aws_codestarconnections_connection.shared[0]
    values = {
      arn = "arn:aws:codeconnections:us-east-1:123456789012:connection/11111111-1111-1111-1111-111111111111"
    }
  }

  override_data {
    target = data.aws_codestarconnections_connection.padre[0]
    values = {
      arn = "arn:aws:codeconnections:us-east-1:123456789012:connection/22222222-2222-2222-2222-222222222222"
    }
  }

  override_data {
    target = data.aws_codestarconnections_connection.hermes[0]
    values = {
      arn = "arn:aws:codestar-connections:us-east-1:123456789012:connection/33333333-3333-3333-3333-333333333333"
    }
  }

  override_data {
    target = data.aws_codestarconnections_connection.gdc[0]
    values = {
      arn = "arn:aws:codeconnections:us-east-1:123456789012:connection/00000000-0000-0000-0000-000000000000"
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

  assert {
    condition     = length(resource.aws_codebuild_project.pipeline) == 36 && length(resource.aws_codebuild_project.support) == 21
    error_message = "The complete live fleet, its base deployment project, the GDC mission, the demo mission, the demo smoke test, the PADRE MCP server, and the IMPAX and REACH triggers should produce 57 managed CodeBuild projects."
  }

  assert {
    condition = (
      resource.aws_codebuild_project.pipeline["build_padre_sdc_aws_mcp_server"].source[0].location == "https://github.com/PADRESat/NASA-MCP-Server" &&
      resource.aws_codebuild_project.pipeline["build_padre_sdc_aws_mcp_server"].source[0].auth[0].resource == data.aws_codestarconnections_connection.padre[0].arn &&
      resource.aws_codebuild_project.pipeline["build_padre_sdc_aws_mcp_server"].source[0].buildspec == "buildspec.yml" &&
      resource.aws_codebuild_project.pipeline["build_padre_sdc_aws_mcp_server"].environment[0].privileged_mode &&
      [for v in resource.aws_codebuild_project.pipeline["build_padre_sdc_aws_mcp_server"].environment[0].environment_variable : v.value if v.name == "MISSION_NAME"] == ["padre"] &&
      [for v in resource.aws_codebuild_project.pipeline["build_padre_sdc_aws_mcp_server"].environment[0].environment_variable : v.value if v.name == "MCP_ENABLED_TOOLS"] == ["execute_sql,make_plot,mission_assistant"] &&
      alltrue([
        for name, project in resource.aws_codebuild_project.pipeline :
        length(project.environment[0].environment_variable) == 1 if name != "build_padre_sdc_aws_mcp_server"
      ]) &&
      resource.aws_codebuild_project.pipeline["build_padre_sdc_aws_mcp_server"].tags["Mission"] == "padre" &&
      resource.aws_codebuild_project.pipeline["build_padre_sdc_aws_mcp_server"].tags["Service"] == "mcp" &&
      length([for name in keys(resource.aws_codebuild_project.pipeline) : name if endswith(name, "_sdc_aws_mcp_server")]) == 1
    )
    error_message = "Only PADRE gets an MCP server image project, a Docker-enabled build of its own repository on the PADRE connection, and only it carries the list of tools the image is built with."
  }

  assert {
    condition = (
      resource.aws_codebuild_project.pipeline["build_padre_sdc_aws_mcp_server"].source_version == "master" &&
      length(resource.aws_codebuild_webhook.image["build_padre_sdc_aws_mcp_server"].filter_group) == 3 &&
      sort(flatten([
        for group in resource.aws_codebuild_webhook.image["build_padre_sdc_aws_mcp_server"].filter_group : [
          for filter in group.filter : filter.pattern if contains(["HEAD_REF", "BASE_REF"], filter.type)
        ]
      ])) == tolist(["^refs/heads/master$", "^refs/heads/master$", "^refs/tags/.+"]) &&
      alltrue([
        for name, project in resource.aws_codebuild_project.pipeline :
        project.source_version == "main" if name != "build_padre_sdc_aws_mcp_server"
      ]) &&
      sort(flatten([
        for group in resource.aws_codebuild_webhook.image["build_padre_sdc_aws_sorting_lambda"].filter_group : [
          for filter in group.filter : filter.pattern if contains(["HEAD_REF", "BASE_REF"], filter.type)
        ]
      ])) == tolist(["^refs/heads/main$", "^refs/heads/main$", "^refs/tags/.+"])
    )
    error_message = "The MCP server repository's default branch is master, so its project must build master, pull requests against master, and release tags, while every other project stays on main."
  }

  assert {
    condition = (
      resource.aws_iam_role.codebuild["swxsoc-codebuild-padre-mcp-server"].path == "/" &&
      resource.aws_iam_role.codebuild["swxsoc-codebuild-padre-mcp-server"].tags["Mission"] == "padre" &&
      resource.aws_iam_role.codebuild["swxsoc-codebuild-padre-mcp-server"].tags["Service"] == "mcp" &&
      strcontains(resource.aws_iam_role_policy.codebuild["swxsoc-codebuild-padre-mcp-server"].policy, "ecr:*") &&
      strcontains(resource.aws_iam_role_policy.codebuild["swxsoc-codebuild-padre-mcp-server"].policy, "codebuild:StartBuild") &&
      strcontains(resource.aws_iam_role_policy.codebuild["swxsoc-codebuild-padre-mcp-server"].policy, "log-group:/aws/codebuild/build_padre_sdc_aws_mcp_server") &&
      !strcontains(resource.aws_iam_role_policy.codebuild["swxsoc-codebuild-padre-mcp-server"].policy, "apigateway:") &&
      resource.aws_cloudwatch_log_group.codebuild["build_padre_sdc_aws_mcp_server"].tags["Service"] == "mcp" &&
      !contains(keys(local.adopted_pipeline_projects), "build_padre_sdc_aws_mcp_server") &&
      !contains(local.existing_image_webhooks, "build_padre_sdc_aws_mcp_server") &&
      !contains(local.existing_codebuild_log_groups, "build_padre_sdc_aws_mcp_server")
    )
    error_message = "The MCP server project is new: it must get a role and log group of its own and be created, not imported."
  }

  assert {
    condition = alltrue(flatten([
      for role in ["codebuild-build_padre_sdc_aws_pipeline_architecture-service-role", "swxsoc-codebuild-swxsoc-base-architecture"] : [
        for action in ["apigateway:*", "acm:DescribeCertificate", "acm:ListCertificates", "route53:ChangeResourceRecordSets", "route53:GetChange", "route53:GetHostedZone", "route53:ListResourceRecordSets"] :
        strcontains(resource.aws_iam_role_policy.codebuild[role].policy, "\"${action}\"")
      ]
    ])) && !strcontains(resource.aws_iam_role_policy.codebuild["codebuild-build_padre_sdc_aws_pipeline_architecture-service-role"].policy, "route53:*") && !strcontains(resource.aws_iam_role_policy.codebuild["codebuild-build_padre_sdc_aws_pipeline_architecture-service-role"].policy, "acm:*")
    error_message = "Architecture roles must be able to manage an HTTP API and its optional custom domain and alias record, without full Route 53 or ACM access."
  }

  assert {
    condition = (
      resource.aws_codebuild_project.pipeline["build_demo_sdc_aws_base_docker_image"].source[0].location == "https://github.com/swxsoc/swxsoc_pipeline_sdc_aws_base_docker_image" &&
      resource.aws_codebuild_project.pipeline["build_demo_sdc_aws_base_docker_image"].source[0].location == resource.aws_codebuild_project.pipeline["build_swxsoc_pipeline_sdc_aws_base_docker_image"].source[0].location &&
      [for v in resource.aws_codebuild_project.pipeline["build_demo_sdc_aws_base_docker_image"].environment[0].environment_variable : v.value if v.name == "MISSION_NAME"] == ["demo"] &&
      resource.aws_codebuild_project.pipeline["build_demo_sdc_aws_base_docker_image"].source[0].auth[0].resource == data.aws_codestarconnections_connection.shared[0].arn &&
      resource.aws_codebuild_project.pipeline["build_demo_sdc_aws_base_docker_image"].environment[0].privileged_mode &&
      resource.aws_codebuild_project.pipeline["build_demo_sdc_aws_sorting_lambda"].tags["Mission"] == "demo" &&
      resource.aws_codebuild_project.pipeline["build_demo_sdc_aws_sorting_lambda"].tags["Service"] == "sorting" &&
      !resource.aws_codebuild_project.pipeline["build_demo_sdc_aws_pipeline_architecture"].environment[0].privileged_mode &&
      contains(keys(resource.aws_codebuild_project.pipeline), "build_demo_sdc_aws_processing_lambda") &&
      contains(keys(resource.aws_codebuild_project.pipeline), "build_demo_sdc_aws_artifact_lambda") &&
      !contains(keys(resource.aws_codebuild_project.pipeline), "build_demo_sdc_aws_concating_lambda")
    )
    error_message = "The demo mission must get base, architecture, processing, sorting, and artifact projects on the shared SWxSOC connection, with its base project building the shared swxsoc_pipeline base repository as demo, and no concating project."
  }

  assert {
    condition = (
      resource.aws_codebuild_project.pipeline["build_gdc_sdc_aws_concating_lambda"].environment[0].privileged_mode &&
      resource.aws_codebuild_project.pipeline["build_gdc_sdc_aws_concating_lambda"].tags["Mission"] == "gdc" &&
      resource.aws_codebuild_project.pipeline["build_gdc_sdc_aws_concating_lambda"].tags["Service"] == "concating" &&
      !resource.aws_codebuild_project.pipeline["build_gdc_sdc_aws_pipeline_architecture"].environment[0].privileged_mode &&
      resource.aws_codebuild_project.pipeline["build_gdc_sdc_aws_base_docker_image"].source[0].location == "https://github.com/Geospace-Dynamics-Constellation/sdc_aws_base_docker_image"
    )
    error_message = "GDC must get base, architecture, and all four Lambda image projects, including concating, from its mission entry."
  }

  assert {
    condition     = resource.aws_codebuild_project.pipeline["build_padre_sdc_aws_concating_lambda"].environment[0].privileged_mode
    error_message = "Lambda image builds must enable Docker privileged mode."
  }

  assert {
    condition     = !resource.aws_codebuild_project.pipeline["build_padre_sdc_aws_pipeline_architecture"].environment[0].privileged_mode
    error_message = "Architecture validation/deployment builds do not need Docker privileged mode."
  }

  assert {
    condition = (
      resource.aws_codebuild_project.pipeline["build_swxsoc_pipeline_sdc_aws_sorting_lambda"].source[0].buildspec == "buildspec.yml" &&
      resource.aws_codebuild_project.pipeline["build_swxsoc_pipeline_sdc_aws_sorting_lambda"].source[0].report_build_status
    )
    error_message = "Managed projects must consume the repository buildspec and report GitHub status."
  }

  assert {
    condition = (
      resource.aws_codebuild_project.support["trigger_rebuild_swxsoc"].build_timeout > local.dependency_trigger_start_deadline_minutes &&
      local.dependency_trigger_start_deadline_minutes > resource.aws_codebuild_project.pipeline["build_padre_sdc_aws_base_docker_image"].build_timeout &&
      strcontains(resource.aws_codebuild_project.support["trigger_rebuild_swxsoc"].source[0].buildspec, "+ ${local.dependency_trigger_start_deadline_minutes} * 60")
    )
    error_message = "A trigger must keep retrying past its target's build timeout and must outlive its own retry deadline."
  }

  assert {
    condition = (
      resource.aws_codebuild_project.pipeline["build_impax_sdc_aws_processing_lambda"].tags["Mission"] == "impax" &&
      resource.aws_codebuild_project.pipeline["build_impax_sdc_aws_processing_lambda"].tags["Service"] == "processing" &&
      resource.aws_codebuild_project.pipeline["build_impax_sdc_aws_processing_lambda"].tags["Environment"] == "Shared" &&
      resource.aws_codebuild_project.pipeline["build_impax_sdc_aws_processing_lambda"].tags["ManagedBy"] == "terraform"
    )
    error_message = "Every project must carry uniform mission, service, environment, and ownership tags."
  }

  assert {
    condition = (
      resource.aws_codebuild_project.pipeline["build_aws_sdc_alert_lambda_function"].environment[0].privileged_mode &&
      resource.aws_codebuild_project.pipeline["build_aws_sdc_alert_lambda_function"].tags["Service"] == "alert"
    )
    error_message = "The alert image build must be Docker-enabled and tagged as the alert service."
  }

  assert {
    condition = (
      resource.aws_codebuild_project.pipeline["build_hermes_sdc_aws_sorting_lambda"].source[0].auth[0].resource == data.aws_codestarconnections_connection.shared[0].arn &&
      resource.aws_codebuild_project.pipeline["build_impax_sdc_aws_processing_lambda"].source[0].auth[0].resource == data.aws_codestarconnections_connection.shared[0].arn &&
      resource.aws_codebuild_project.pipeline["build_impax_sdc_aws_pipeline_architecture"].source[0].auth[0].resource == data.aws_codestarconnections_connection.shared[0].arn &&
      resource.aws_codebuild_project.pipeline["build_hermes_sdc_aws_base_docker_image"].source[0].auth[0].resource == data.aws_codestarconnections_connection.hermes[0].arn &&
      resource.aws_codebuild_project.pipeline["build_padre_sdc_aws_base_docker_image"].source[0].auth[0].resource == data.aws_codestarconnections_connection.padre[0].arn &&
      resource.aws_codebuild_project.pipeline["build_gdc_sdc_aws_pipeline_architecture"].source[0].auth[0].resource == data.aws_codestarconnections_connection.shared[0].arn &&
      length(resource.aws_codebuild_project.pipeline["build_impax_sdc_aws_base_docker_image"].source[0].auth) == 0 &&
      alltrue([
        for name in ["trigger_rebuild_impax_craft", "trigger_rebuild_impax_iaxis", "trigger_rebuild_impax_ifire"] :
        length(resource.aws_codebuild_project.support[name].source[0].auth) == 0
      ]) &&
      resource.aws_codebuild_project.support["trigger_rebuild_swxsoc_reach"].source[0].auth[0].resource == data.aws_codestarconnections_connection.shared[0].arn &&
      resource.aws_codebuild_project.pipeline["build_gdc_sdc_aws_base_docker_image"].source[0].auth[0].resource == data.aws_codestarconnections_connection.gdc[0].arn &&
      resource.aws_codebuild_project.support["trigger_rebuild_gdc_craft"].source[0].auth[0].resource == data.aws_codestarconnections_connection.gdc[0].arn &&
      resource.aws_codebuild_project.support["trigger_rebuild_gdc_cape_eea"].source[0].auth[0].resource == data.aws_codestarconnections_connection.gdc[0].arn &&
      resource.aws_codebuild_project.support["trigger_rebuild_padre_craft"].source[0].auth[0].resource == data.aws_codestarconnections_connection.padre[0].arn
    )
    error_message = "Each project must use the CodeConnection of the GitHub organization that owns its repository, or no connection when that organization has none."
  }

  assert {
    condition = (
      data.aws_codestarconnections_connection.shared[0].name == "swxsoc-connection-gh-swxsoc" &&
      data.aws_codestarconnections_connection.padre[0].name == "swxsoc-connection-gh-padre" &&
      data.aws_codestarconnections_connection.hermes[0].name == "hermes-github" &&
      data.aws_codestarconnections_connection.gdc[0].name == "swxsoc-connection-gh-gdc"
    )
    error_message = "Each organization's CodeConnection must be looked up under its own name."
  }

  assert {
    condition = alltrue([
      for service in ["codeconnections", "codestar-connections"] :
      strcontains(resource.aws_iam_role_policy.codebuild["codebuild-trigger_rebuild-service-role"].policy, "arn:aws:${service}:us-east-1:123456789012:connection/33333333-3333-3333-3333-333333333333")
    ])
    error_message = "A role must be granted its connection under both service prefixes, including the HERMES one that uses the older codestar-connections prefix."
  }

  assert {
    condition = (
      length(resource.aws_cloudwatch_log_group.codebuild) == 57 &&
      resource.aws_cloudwatch_log_group.codebuild["trigger_rebuild_hermes_core"].retention_in_days == 90 &&
      resource.aws_cloudwatch_log_group.codebuild["trigger_rebuild_hermes_core"].tags["Mission"] == "hermes"
    )
    error_message = "Every CodeBuild project must have a retained, mission-tagged log group."
  }

  assert {
    condition = (
      resource.aws_codebuild_project.support["trigger_rebuild_swxsoc"].tags["Service"] == "dependency-rebuild" &&
      strcontains(resource.aws_codebuild_project.support["trigger_rebuild_swxsoc"].source[0].buildspec, "SWxSOC BUILD: DEPENDENCY REBUILD TRIGGER") &&
      strcontains(resource.aws_codebuild_project.support["trigger_rebuild_swxsoc"].source[0].buildspec, "build_impax_sdc_aws_base_docker_image") &&
      strcontains(resource.aws_codebuild_project.support["trigger_rebuild_swxsoc"].source[0].buildspec, "start_target_build \"build_gdc_sdc_aws_base_docker_image\"\n") &&
      strcontains(resource.aws_codebuild_project.support["trigger_rebuild_swxsoc"].source[0].buildspec, "start_target_build \"build_demo_sdc_aws_base_docker_image\" DEVELOPMENT\n") &&
      !strcontains(resource.aws_codebuild_project.support["trigger_rebuild_swxsoc"].source[0].buildspec, "start_target_build \"build_gdc_sdc_aws_base_docker_image\" DEVELOPMENT")
    )
    error_message = "The SWxSOC dependency trigger must be tagged, bannered, and fan out to every mission base image."
  }

  assert {
    condition = (
      length(local.adopted_pipeline_projects) == 23 &&
      length(local.adopted_support_projects) == 10 &&
      !contains(keys(local.adopted_pipeline_projects), "build_gdc_sdc_aws_base_docker_image") &&
      !contains(keys(local.adopted_pipeline_projects), "build_demo_sdc_aws_base_docker_image") &&
      !contains(keys(local.adopted_pipeline_projects), "build_demo_sdc_aws_pipeline_architecture") &&
      !contains(keys(local.adopted_pipeline_projects), "build_swxsoc_sdc_aws_base_architecture") &&
      !contains(keys(local.adopted_support_projects), "trigger_rebuild_gdc_cape_eea") &&
      !contains(keys(local.adopted_support_projects), "trigger_rebuild_gdc_craft") &&
      !contains(keys(local.adopted_support_projects), "trigger_rebuild_impax_craft") &&
      !contains(keys(local.adopted_support_projects), "trigger_rebuild_impax_iaxis") &&
      !contains(keys(local.adopted_support_projects), "trigger_rebuild_impax_ifire") &&
      !contains(keys(local.adopted_support_projects), "trigger_rebuild_swxsoc_reach") &&
      !contains(keys(local.adopted_support_projects), "demo-smoke-test") &&
      contains(keys(local.adopted_support_projects), "trigger_rebuild_padre_craft") &&
      contains(keys(local.adopted_pipeline_projects), "build_impax_sdc_aws_base_docker_image")
    )
    error_message = "With adoption enabled, the imports must cover exactly the 33 live projects and skip every new GDC and demo project, the GDC, IMPAX, and REACH triggers, the demo smoke test, the PADRE MCP server project, and the base architecture project."
  }

  assert {
    condition = alltrue([
      for instrument in ["cape_eea", "craft", "mosaic", "nemisis", "spp", "tps"] :
      resource.aws_codebuild_project.support["trigger_rebuild_gdc_${instrument}"].source[0].location == "https://github.com/Geospace-Dynamics-Constellation/gdc_${instrument}" &&
      resource.aws_codebuild_project.support["trigger_rebuild_gdc_${instrument}"].source[0].auth[0].resource == data.aws_codestarconnections_connection.gdc[0].arn &&
      !contains(keys(local.adopted_support_projects), "trigger_rebuild_gdc_${instrument}")
    ])
    error_message = "Every GDC instrument package in the processing image needs a new rebuild trigger on the GDC connection."
  }

  assert {
    condition = (
      resource.aws_codebuild_project.support["trigger_rebuild_gdc_cape_eea"].tags["Mission"] == "gdc" &&
      strcontains(resource.aws_codebuild_project.support["trigger_rebuild_gdc_cape_eea"].source[0].buildspec, "start_target_build \"build_gdc_sdc_aws_base_docker_image\"") &&
      !strcontains(resource.aws_codebuild_project.support["trigger_rebuild_gdc_cape_eea"].source[0].buildspec, "build_padre_sdc_aws_base_docker_image")
    )
    error_message = "Each GDC instrument trigger must rebuild only the GDC base image."
  }

  assert {
    condition = (
      alltrue([
        for name in ["trigger_rebuild_impax_craft", "trigger_rebuild_impax_iaxis", "trigger_rebuild_impax_ifire"] :
        resource.aws_codebuild_project.support[name].tags["Mission"] == "impax" &&
        strcontains(resource.aws_codebuild_project.support[name].source[0].buildspec, "start_target_build \"build_impax_sdc_aws_base_docker_image\"") &&
        !strcontains(resource.aws_codebuild_project.support[name].source[0].buildspec, "build_padre_sdc_aws_base_docker_image")
      ]) &&
      strcontains(resource.aws_codebuild_project.support["trigger_rebuild_swxsoc_reach"].source[0].buildspec, "start_target_build \"build_swxsoc_pipeline_sdc_aws_base_docker_image\"") &&
      !strcontains(resource.aws_codebuild_project.support["trigger_rebuild_swxsoc_reach"].source[0].buildspec, "build_impax_sdc_aws_base_docker_image")
    )
    error_message = "Each IMPAX instrument trigger must rebuild only the IMPAX base image, and the REACH trigger only the swxsoc_pipeline base image."
  }

  assert {
    condition = (
      length(resource.aws_codebuild_webhook.image["build_demo_sdc_aws_base_docker_image"].filter_group) == 2 &&
      length(resource.aws_codebuild_webhook.image["build_demo_sdc_aws_processing_lambda"].filter_group) == 2 &&
      !anytrue(flatten([
        for group in resource.aws_codebuild_webhook.image["build_demo_sdc_aws_processing_lambda"].filter_group : [
          for filter in group.filter : filter.type == "HEAD_REF" && filter.pattern == "^refs/tags/.+"
        ]
      ])) &&
      length(resource.aws_codebuild_webhook.image["build_gdc_sdc_aws_processing_lambda"].filter_group) == 3 &&
      anytrue(flatten([
        for group in resource.aws_codebuild_webhook.image["build_gdc_sdc_aws_processing_lambda"].filter_group : [
          for filter in group.filter : filter.type == "HEAD_REF" && filter.pattern == "^refs/tags/.+"
        ]
      ])) &&
      length(resource.aws_codebuild_webhook.image["build_aws_sdc_executor_lambda_function"].filter_group) == 3
    )
    error_message = "Demo image webhooks must build on main and pull requests only, while live mission and shared image webhooks keep the release-tag filter."
  }

  assert {
    condition = (
      length(resource.aws_iam_role.codebuild) == 39 &&
      resource.aws_iam_role.codebuild["swxsoc-codebuild-demo-sorting-lambda"].path == "/" &&
      resource.aws_iam_role.codebuild["swxsoc-codebuild-demo-sorting-lambda"].tags["Mission"] == "demo" &&
      resource.aws_iam_role.codebuild["swxsoc-codebuild-demo-sorting-lambda"].tags["Service"] == "sorting" &&
      resource.aws_iam_role.codebuild["codebuild-trigger_rebuild-service-role"].path == "/service-role/" &&
      resource.aws_iam_role.codebuild["swxsoc-codebuild-swxsoc-base-architecture"].path == "/" &&
      resource.aws_iam_role.codebuild["swxsoc-codebuild-gdc-processing-lambda"].path == "/" &&
      resource.aws_iam_role.codebuild["swxsoc-codebuild-gdc-processing-lambda"].tags["Mission"] == "gdc" &&
      resource.aws_iam_role.codebuild["swxsoc-codebuild-gdc-processing-lambda"].tags["Service"] == "processing" &&
      resource.aws_iam_role.codebuild["padre-sdc-aws-base-docker-image"].tags["Mission"] == "padre" &&
      resource.aws_iam_role.codebuild["codebuild-trigger_rebuild-service-role"].tags["Service"] == "dependency-rebuild" &&
      resource.aws_iam_role_policy.codebuild["codebuild-trigger_rebuild-service-role"].name == "swxsoc-codebuild-managed"
    )
    error_message = "The 25 live service roles must be adopted under their existing names and paths, with new roles for the base architecture project, each GDC and demo project, the demo smoke test, and the PADRE MCP server project."
  }

  assert {
    condition = alltrue([
      for target in ["build_demo_sdc_aws_base_docker_image", "build_gdc_sdc_aws_base_docker_image", "build_hermes_sdc_aws_base_docker_image", "build_impax_sdc_aws_base_docker_image", "build_padre_sdc_aws_base_docker_image", "build_swxsoc_pipeline_sdc_aws_base_docker_image"] :
      strcontains(resource.aws_iam_role_policy.codebuild["codebuild-trigger_rebuild-service-role"].policy, "project/${target}")
    ])
    error_message = "The shared trigger role's managed policy must cover every base image the nineteen triggers start."
  }

  assert {
    condition = (
      resource.aws_codebuild_project.support["demo-smoke-test"].tags["Mission"] == "demo" &&
      resource.aws_codebuild_project.support["demo-smoke-test"].tags["Service"] == "smoke-test" &&
      resource.aws_codebuild_project.support["demo-smoke-test"].source[0].location == "https://github.com/swxsoc/sdc_aws_architecture" &&
      resource.aws_codebuild_project.support["demo-smoke-test"].source[0].auth[0].resource == data.aws_codestarconnections_connection.shared[0].arn &&
      !resource.aws_codebuild_project.support["demo-smoke-test"].environment[0].privileged_mode &&
      strcontains(resource.aws_codebuild_project.support["demo-smoke-test"].source[0].buildspec, "SWxSOC BUILD: DEMO SMOKE TEST") &&
      strcontains(resource.aws_codebuild_project.support["demo-smoke-test"].source[0].buildspec, "scripts/demo_smoke_test.py") &&
      [for v in resource.aws_codebuild_project.support["demo-smoke-test"].environment[0].environment_variable : v.value if v.name == "SWXSOC_MISSION"] == ["demo"] &&
      [for v in resource.aws_codebuild_project.support["demo-smoke-test"].environment[0].environment_variable : v.value if v.name == "SMOKE_TEST_INSTRUMENT"] == ["craft"] &&
      resource.aws_cloudwatch_log_group.codebuild["demo-smoke-test"].tags["Service"] == "smoke-test"
    )
    error_message = "The demo smoke test must run this repository's script from the shared connection, tagged as the demo smoke-test service."
  }

  assert {
    condition = (
      resource.aws_cloudwatch_event_rule.demo_smoke_test.state == "ENABLED" &&
      resource.aws_cloudwatch_event_rule.demo_smoke_test.schedule_expression == "cron(0 13 ? * MON-FRI *)" &&
      resource.aws_cloudwatch_event_target.demo_smoke_test.rule == resource.aws_cloudwatch_event_rule.demo_smoke_test.name &&
      strcontains(resource.aws_iam_role.demo_smoke_test_schedule.assume_role_policy, "events.amazonaws.com")
    )
    error_message = "The smoke test schedule must exist, default to enabled on weekdays only, and start the project through the EventBridge role."
  }

  assert {
    condition = (
      resource.aws_iam_role.codebuild["swxsoc-codebuild-demo-smoke-test"].path == "/" &&
      resource.aws_iam_role.codebuild["swxsoc-codebuild-demo-smoke-test"].tags["Mission"] == "demo" &&
      strcontains(resource.aws_iam_role_policy.codebuild["swxsoc-codebuild-demo-smoke-test"].policy, "arn:aws:s3:::dev-demo-swsoc-incoming/*") &&
      strcontains(resource.aws_iam_role_policy.codebuild["swxsoc-codebuild-demo-smoke-test"].policy, "arn:aws:s3:::dev-demo-craft") &&
      strcontains(resource.aws_iam_role_policy.codebuild["swxsoc-codebuild-demo-smoke-test"].policy, "secret:swxsoc/dev/demo/*") &&
      strcontains(resource.aws_iam_role_policy.codebuild["swxsoc-codebuild-demo-smoke-test"].policy, "database/dev-demo_sdc_aws_logs/table/dev-demo_sdc_aws_s3_bucket_log_table") &&
      !strcontains(resource.aws_iam_role_policy.codebuild["swxsoc-codebuild-demo-smoke-test"].policy, "gdc") &&
      !strcontains(resource.aws_iam_role_policy.codebuild["swxsoc-codebuild-demo-smoke-test"].policy, "lambda:InvokeFunction") &&
      !strcontains(resource.aws_iam_role_policy.codebuild["swxsoc-codebuild-demo-smoke-test"].policy, "s3:*")
    )
    error_message = "The smoke test role must reach only the dev-demo buckets, secrets, and Timestream table."
  }
}

# An emptied connection name skips the lookup and leaves those projects on the
# account-level GitHub credential.
run "plan_without_codeconnections" {
  command = plan

  variables {
    adopt_existing_codebuild_projects = false
    shared_codeconnection_name        = ""
    padre_codeconnection_name         = ""
    hermes_codeconnection_name        = ""
    gdc_codeconnection_name           = ""
  }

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

  assert {
    condition = (
      length(data.aws_codestarconnections_connection.shared) == 0 &&
      length(data.aws_codestarconnections_connection.padre) == 0 &&
      length(data.aws_codestarconnections_connection.hermes) == 0 &&
      length(data.aws_codestarconnections_connection.gdc) == 0 &&
      alltrue([for project in resource.aws_codebuild_project.pipeline : length(project.source[0].auth) == 0]) &&
      alltrue([for project in resource.aws_codebuild_project.support : length(project.source[0].auth) == 0]) &&
      alltrue([for policy in resource.aws_iam_role_policy.codebuild : !strcontains(policy.policy, "RepositoryConnection")])
    )
    error_message = "With every connection name empty, nothing may be looked up, attached to a project, or granted to a role."
  }
}

# The schedule can still be switched off: a rebuild of dev-demo from nothing
# needs that until the workspace is bootstrapped, because every run fails at
# the processing stage before then.
run "plan_demo_smoke_test_schedule_off" {
  command = plan

  variables {
    adopt_existing_codebuild_projects = false
    enable_demo_smoke_test_schedule   = false
  }

  override_data {
    target = data.aws_caller_identity.current
    values = {
      account_id = "123456789012"
    }
  }

  override_data {
    target = data.aws_codestarconnections_connection.shared[0]
    values = {
      arn = "arn:aws:codeconnections:us-east-1:123456789012:connection/11111111-1111-1111-1111-111111111111"
    }
  }

  override_data {
    target = data.aws_codestarconnections_connection.padre[0]
    values = {
      arn = "arn:aws:codeconnections:us-east-1:123456789012:connection/22222222-2222-2222-2222-222222222222"
    }
  }

  override_data {
    target = data.aws_codestarconnections_connection.hermes[0]
    values = {
      arn = "arn:aws:codestar-connections:us-east-1:123456789012:connection/33333333-3333-3333-3333-333333333333"
    }
  }

  override_data {
    target = data.aws_codestarconnections_connection.gdc[0]
    values = {
      arn = "arn:aws:codeconnections:us-east-1:123456789012:connection/00000000-0000-0000-0000-000000000000"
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

  assert {
    condition = (
      resource.aws_cloudwatch_event_rule.demo_smoke_test.state == "DISABLED" &&
      resource.aws_cloudwatch_event_target.demo_smoke_test.rule == resource.aws_cloudwatch_event_rule.demo_smoke_test.name
    )
    error_message = "enable_demo_smoke_test_schedule = false must keep the smoke test rule and its target but leave the rule disabled."
  }
}

run "plan_pipeline_status_dashboard" {
  command = plan

  variables {
    adopt_existing_codebuild_projects = false
    pipeline_status_history_days      = 7
    pipeline_status_widget_height     = 30
    pipeline_status_contact           = "#swxsoc-ops on Mattermost"
    pipeline_status_contact_url       = "https://chat.example.org/team/channels/swxsoc-ops"
  }

  override_data {
    target = data.aws_caller_identity.current
    values = {
      account_id = "123456789012"
    }
  }

  override_data {
    target = data.aws_codestarconnections_connection.shared[0]
    values = {
      arn = "arn:aws:codeconnections:us-east-1:123456789012:connection/11111111-1111-1111-1111-111111111111"
    }
  }

  override_data {
    target = data.aws_codestarconnections_connection.padre[0]
    values = {
      arn = "arn:aws:codeconnections:us-east-1:123456789012:connection/22222222-2222-2222-2222-222222222222"
    }
  }

  override_data {
    target = data.aws_codestarconnections_connection.hermes[0]
    values = {
      arn = "arn:aws:codestar-connections:us-east-1:123456789012:connection/33333333-3333-3333-3333-333333333333"
    }
  }

  override_data {
    target = data.aws_codestarconnections_connection.gdc[0]
    values = {
      arn = "arn:aws:codeconnections:us-east-1:123456789012:connection/00000000-0000-0000-0000-000000000000"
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

  assert {
    condition = (
      resource.aws_lambda_function.pipeline_status_widget[0].function_name == "swxsoc-pipeline-status-widget" &&
      resource.aws_lambda_function.pipeline_status_widget[0].runtime == "python3.12" &&
      resource.aws_lambda_function.pipeline_status_widget[0].handler == "widget.handler" &&
      resource.aws_lambda_function.pipeline_status_widget[0].architectures == tolist(["arm64"]) &&
      resource.aws_lambda_function.pipeline_status_widget[0].timeout == 30 &&
      resource.aws_lambda_function.pipeline_status_widget[0].environment[0].variables["CONSOLE_REGION"] == "us-east-1" &&
      resource.aws_lambda_function.pipeline_status_widget[0].environment[0].variables["HISTORY_DAYS"] == "7" &&
      resource.aws_lambda_function.pipeline_status_widget[0].environment[0].variables["STATUS_CONTACT"] == "#swxsoc-ops on Mattermost" &&
      resource.aws_lambda_function.pipeline_status_widget[0].environment[0].variables["STATUS_CONTACT_URL"] == "https://chat.example.org/team/channels/swxsoc-ops" &&
      resource.aws_lambda_function.pipeline_status_widget[0].tags["Service"] == "pipeline-status"
    )
    error_message = "The status widget must be the arm64 Python 3.12 widget.handler function with the console region and history window in its environment."
  }

  assert {
    condition = (
      resource.aws_cloudwatch_log_group.pipeline_status_widget[0].name == "/aws/lambda/swxsoc-pipeline-status-widget" &&
      resource.aws_cloudwatch_log_group.pipeline_status_widget[0].retention_in_days == 14 &&
      resource.aws_iam_role.pipeline_status_widget[0].name == "swxsoc-pipeline-status-widget" &&
      resource.aws_iam_role_policy.pipeline_status_widget[0].name == "pipeline-status-widget" &&
      strcontains(resource.aws_iam_role.pipeline_status_widget[0].assume_role_policy, "lambda.amazonaws.com") &&
      tolist(local.status_widget_read_actions) == tolist(["cloudwatch:DescribeAlarms", "cloudwatch:DescribeAlarmHistory", "cloudwatch:GetMetricData"])
    )
    error_message = "The status widget must get its own retained log group and a Lambda role that may only describe alarms, read alarm history and read metric data."
  }

  assert {
    condition = (
      resource.aws_cloudwatch_dashboard.pipeline_status[0].dashboard_name == "swxsoc-pipeline-status" &&
      length(local.status_dashboard_widgets) == 3 &&
      local.status_dashboard_widgets[1].type == "custom" &&
      local.status_dashboard_widgets[1].properties.params.environment == "prod" &&
      local.status_dashboard_widgets[1].properties.updateOn.refresh &&
      local.status_dashboard_widgets[2].properties.params.environment == "dev" &&
      local.status_dashboard_widgets[2].y == 32 &&
      local.status_dashboard_widgets[2].height == 30
    )
    error_message = "The status dashboard must stack a header and one custom widget per environment, both refreshing with the dashboard."
  }

  assert {
    condition = (
      resource.aws_iam_policy.pipeline_status_viewer[0].name == "swxsoc-pipeline-status-viewer" &&
      local.status_dashboard_arn == "arn:aws:cloudwatch::123456789012:dashboard/swxsoc-pipeline-status" &&
      output.pipeline_status_dashboard_url == "https://us-east-1.console.aws.amazon.com/cloudwatch/home?region=us-east-1#dashboards:name=swxsoc-pipeline-status"
    )
    error_message = "The viewer policy must target the status dashboard and the output must point at it in the console."
  }
}

run "plan_pipeline_status_dashboard_disabled" {
  command = plan

  variables {
    adopt_existing_codebuild_projects = false
    enable_pipeline_status_dashboard  = false
  }

  override_data {
    target = data.aws_caller_identity.current
    values = {
      account_id = "123456789012"
    }
  }

  override_data {
    target = data.aws_codestarconnections_connection.shared[0]
    values = {
      arn = "arn:aws:codeconnections:us-east-1:123456789012:connection/11111111-1111-1111-1111-111111111111"
    }
  }

  override_data {
    target = data.aws_codestarconnections_connection.padre[0]
    values = {
      arn = "arn:aws:codeconnections:us-east-1:123456789012:connection/22222222-2222-2222-2222-222222222222"
    }
  }

  override_data {
    target = data.aws_codestarconnections_connection.hermes[0]
    values = {
      arn = "arn:aws:codestar-connections:us-east-1:123456789012:connection/33333333-3333-3333-3333-333333333333"
    }
  }

  override_data {
    target = data.aws_codestarconnections_connection.gdc[0]
    values = {
      arn = "arn:aws:codeconnections:us-east-1:123456789012:connection/00000000-0000-0000-0000-000000000000"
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

  assert {
    condition = (
      length(resource.aws_lambda_function.pipeline_status_widget) == 0 &&
      length(resource.aws_cloudwatch_dashboard.pipeline_status) == 0 &&
      length(resource.aws_iam_policy.pipeline_status_viewer) == 0 &&
      length(resource.aws_iam_role.pipeline_status_widget) == 0 &&
      output.pipeline_status_dashboard_url == null &&
      output.pipeline_status_viewer_policy_arn == null
    )
    error_message = "With the status dashboard switched off nothing of it may be created."
  }
}

run "reject_fractional_status_dashboard_sizes" {
  command = plan

  variables {
    adopt_existing_codebuild_projects = false
    pipeline_status_history_days      = 1.5
    pipeline_status_widget_height     = 24.5
    pipeline_status_contact_url       = "chat.example.org/team/channels/swxsoc-ops"
  }

  override_data {
    target = data.aws_caller_identity.current
    values = {
      account_id = "123456789012"
    }
  }

  override_data {
    target = data.aws_codestarconnections_connection.shared[0]
    values = {
      arn = "arn:aws:codeconnections:us-east-1:123456789012:connection/11111111-1111-1111-1111-111111111111"
    }
  }

  override_data {
    target = data.aws_codestarconnections_connection.padre[0]
    values = {
      arn = "arn:aws:codeconnections:us-east-1:123456789012:connection/22222222-2222-2222-2222-222222222222"
    }
  }

  override_data {
    target = data.aws_codestarconnections_connection.hermes[0]
    values = {
      arn = "arn:aws:codestar-connections:us-east-1:123456789012:connection/33333333-3333-3333-3333-333333333333"
    }
  }

  override_data {
    target = data.aws_codestarconnections_connection.gdc[0]
    values = {
      arn = "arn:aws:codeconnections:us-east-1:123456789012:connection/00000000-0000-0000-0000-000000000000"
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

  expect_failures = [
    var.pipeline_status_history_days,
    var.pipeline_status_widget_height,
    var.pipeline_status_contact_url,
  ]
}
