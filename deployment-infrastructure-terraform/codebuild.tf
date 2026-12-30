locals {
  # Adding a mission is deliberately data-driven: add one entry with its base
  # image repository and enabled Lambda components. The standard project,
  # role, policy, webhook, and tags are generated below.
  missions = {
    # demo is the lightweight end-to-end test mission: it exercises the same
    # base-image, Lambda-image, and architecture projects as a real mission so
    # pipeline changes can be tried without touching a live mission. It has no
    # base image repository of its own: its base project builds the
    # swxsoc_pipeline base repository with MISSION_NAME=demo, the way every
    # mission's Lambda projects share the Lambda repositories.
    demo = {
      base_repository_url = "https://github.com/swxsoc/swxsoc_pipeline_sdc_aws_base_docker_image"
      lambda_components   = toset(["processing", "sorting", "artifacts"])
    }
    gdc = {
      base_repository_url = "https://github.com/Geospace-Dynamics-Constellation/sdc_aws_base_docker_image"
      lambda_components   = toset(["processing", "sorting", "artifacts", "concating"])
    }
    hermes = {
      base_repository_url = "https://github.com/HERMES-SOC/sdc_aws_base_docker_image.git"
      lambda_components   = toset(["processing", "sorting", "artifacts"])
    }
    impax = {
      base_repository_url = "https://github.com/iMPAXSat/sdc_aws_base_docker_image"
      lambda_components   = toset(["processing", "sorting", "artifacts"])
    }
    padre = {
      base_repository_url = "https://github.com/PADRESat/sdc_aws_base_docker_image.git"
      lambda_components   = toset(["processing", "sorting", "artifacts", "concating"])
      # The mission's MCP server: its own fork of NASA-MCP-Server, or a
      # repository compatible with it (the same buildspec.yml release flow
      # and Lambda Web Adapter image). A mission without this entry gets no
      # MCP image project. default_branch is the branch the repository
      # builds from.
      mcp_server = {
        repository_url = "https://github.com/PADRESat/NASA-MCP-Server"
        default_branch = "master"
      }
    }
    swxsoc_pipeline = {
      base_repository_url = "https://github.com/swxsoc/swxsoc_pipeline_sdc_aws_base_docker_image"
      lambda_components   = toset(["processing", "sorting", "artifacts"])
    }
  }

  # A development-only mission has a dev-<mission> workspace and no production
  # one, so none of its production ECR repositories exist. Its image projects
  # get no release-tag webhook filter (the Lambda repositories are shared, so
  # a live mission's release tag would otherwise start a production build for
  # it too), and a dependency trigger rebuilds its base image for DEVELOPMENT
  # even on a swxsoc release tag.
  development_only_missions = toset(["demo"])

  # Each CodeConnection is bound to one GitHub organization's app
  # installation, so a project's connection follows the organization that owns
  # its source repository, not the mission it builds for. Webhook creation and
  # commit status reporting fail when the two disagree. An organization with no
  # connection (iMPAXSat) keeps the account-level GitHub credential.
  shared_codeconnection_arn = try(data.aws_codestarconnections_connection.shared[0].arn, "")
  padre_codeconnection_arn  = try(data.aws_codestarconnections_connection.padre[0].arn, "")
  hermes_codeconnection_arn = try(data.aws_codestarconnections_connection.hermes[0].arn, "")
  gdc_codeconnection_arn    = try(data.aws_codestarconnections_connection.gdc[0].arn, "")

  github_org_connections = {
    "Geospace-Dynamics-Constellation" = local.gdc_codeconnection_arn
    "HERMES-SOC"                      = local.hermes_codeconnection_arn
    "PADRESat"                        = local.padre_codeconnection_arn
    "swxsoc"                          = local.shared_codeconnection_arn
  }

  lambda_components = {
    processing = {
      project_suffix = "processing_lambda"
      repository_url = "https://github.com/swxsoc/sdc_aws_processing_lambda"
    }
    sorting = {
      project_suffix = "sorting_lambda"
      repository_url = "https://github.com/swxsoc/sdc_aws_sorting_lambda"
    }
    artifacts = {
      # The live project name is intentionally singular even though the
      # repository and Terraform component are plural.
      project_suffix = "artifact_lambda"
      repository_url = "https://github.com/swxsoc/sdc_aws_artifacts_lambda"
    }
    concating = {
      project_suffix = "concating_lambda"
      repository_url = "https://github.com/swxsoc/sdc_aws_concating_lambda"
    }
  }

  # The MCP server image projects. Unlike the Lambda components above, which
  # every mission builds from one shared repository, each mission builds its
  # MCP server from a repository of its own, named in its local.missions
  # entry.
  mission_mcp_projects = {
    for mission_name, mission in local.missions :
    "build_${mission_name}_sdc_aws_mcp_server" => {
      name           = "build_${mission_name}_sdc_aws_mcp_server"
      mission        = mission_name
      service        = "mcp"
      kind           = "image"
      repository_url = mission.mcp_server.repository_url
      connection_arn = lookup(local.github_org_connections, split("/", mission.mcp_server.repository_url)[3], "")
    }
    if can(mission.mcp_server)
  }

  # Every source repository builds from main except an MCP server repository
  # whose mission names another branch.
  project_default_branches = {
    for mission_name, mission in local.missions :
    "build_${mission_name}_sdc_aws_mcp_server" => mission.mcp_server.default_branch
    if can(mission.mcp_server)
  }

  mission_lambda_projects = {
    for pair in flatten([
      for mission_name, mission in local.missions : [
        for component_name in mission.lambda_components : {
          name           = "build_${mission_name}_sdc_aws_${local.lambda_components[component_name].project_suffix}"
          mission        = mission_name
          service        = component_name
          kind           = "image"
          repository_url = local.lambda_components[component_name].repository_url
          connection_arn = lookup(local.github_org_connections, split("/", local.lambda_components[component_name].repository_url)[3], "")
        }
      ]
    ]) : pair.name => pair
  }

  mission_base_projects = {
    for mission_name, mission in local.missions :
    "build_${mission_name}_sdc_aws_base_docker_image" => {
      name           = "build_${mission_name}_sdc_aws_base_docker_image"
      mission        = mission_name
      service        = "container-base"
      kind           = "image"
      repository_url = mission.base_repository_url
      connection_arn = lookup(local.github_org_connections, split("/", mission.base_repository_url)[3], "")
    }
  }

  # Architecture projects clone this repository, which lives in the swxsoc
  # GitHub organization, so they use the shared SWxSOC connection regardless of
  # the mission.
  mission_architecture_projects = {
    for mission_name, mission in local.missions :
    "build_${mission_name}_sdc_aws_pipeline_architecture" => {
      name           = "build_${mission_name}_sdc_aws_pipeline_architecture"
      mission        = mission_name
      service        = "terraform-deployment"
      kind           = "architecture"
      repository_url = "https://github.com/swxsoc/sdc_aws_architecture"
      connection_arn = local.shared_codeconnection_arn
    }
  }

  executor_project = {
    build_aws_sdc_executor_lambda_function = {
      name           = "build_aws_sdc_executor_lambda_function"
      mission        = "swxsoc"
      service        = "executor"
      kind           = "image"
      repository_url = "https://github.com/swxsoc/sdc_aws_executor_lambda"
      connection_arn = local.shared_codeconnection_arn
    }
  }

  alert_project = {
    build_aws_sdc_alert_lambda_function = {
      name           = "build_aws_sdc_alert_lambda_function"
      mission        = "swxsoc"
      service        = "alert"
      kind           = "image"
      repository_url = "https://github.com/swxsoc/sdc_aws_alert_lambda"
      connection_arn = local.shared_codeconnection_arn
    }
  }

  base_architecture_project = {
    build_swxsoc_sdc_aws_base_architecture = {
      name           = "build_swxsoc_sdc_aws_base_architecture"
      mission        = "swxsoc"
      service        = "terraform-deployment"
      kind           = "base-architecture"
      repository_url = "https://github.com/swxsoc/sdc_aws_architecture"
      connection_arn = local.shared_codeconnection_arn
    }
  }

  codebuild_projects = merge(
    local.mission_base_projects,
    local.mission_architecture_projects,
    local.mission_lambda_projects,
    local.mission_mcp_projects,
    local.executor_project,
    local.alert_project,
    local.base_architecture_project,
  )

  image_projects = {
    for project_name, project in local.codebuild_projects :
    project_name => project if project.kind == "image"
  }

  architecture_projects = {
    for project_name, project in local.codebuild_projects :
    project_name => project if project.kind == "architecture"
  }

  # Every live project already has a service role. Adopt those roles by name
  # rather than creating replacements: the role is imported and tagged, a
  # managed least-privilege inline policy is added beside whatever the role
  # carries today, and the legacy attached and inline policies are left alone
  # so no build loses a permission on the first apply. Retiring the legacy
  # policies is a separate, later change. Only the brand-new base
  # architecture project gets a role of its own.
  existing_service_roles = {
    build_aws_sdc_alert_lambda_function                 = "codebuild-build_aws_sdc_alert_lambda_function-service-role"
    build_aws_sdc_executor_lambda_function              = "codebuild-build_aws_sdc_executor_lambda_function-service-role"
    build_hermes_sdc_aws_artifact_lambda                = "codebuild-build_hermes_sdc_aws_artifact_lambda-service-role"
    build_hermes_sdc_aws_base_docker_image              = "codebuild-build_hermes_sdc_aws_base_docker_image-service-role"
    build_hermes_sdc_aws_pipeline_architecture          = "build_hermes_sdc_aws_pipeline_architecture-service-role"
    build_hermes_sdc_aws_processing_lambda              = "codebuild-build_hermes_sdc_aws_processing_lambda-service-role"
    build_hermes_sdc_aws_sorting_lambda                 = "codebuild-build_hermes_sdc_aws_sorting_lambda-role"
    build_impax_sdc_aws_artifact_lambda                 = "codebuild-build_impax_sdc_aws_artifact_lambda-service-role"
    build_impax_sdc_aws_base_docker_image               = "codebuild-build_impax_sdc_aws_base_docker_image-sr"
    build_impax_sdc_aws_pipeline_architecture           = "codebuild-build_impax_sdc_aws_pipeline_architecture-service-role"
    build_impax_sdc_aws_processing_lambda               = "codebuild-build_impax_sdc_aws_processing_lambda-service-role"
    build_impax_sdc_aws_sorting_lambda                  = "codebuild-build_impax_sdc_aws_sorting_lambda-service-role"
    build_padre_sdc_aws_artifact_lambda                 = "codebuild-build_padre_sdc_aws_artifact_lambda-service-role"
    build_padre_sdc_aws_base_docker_image               = "padre-sdc-aws-base-docker-image"
    build_padre_sdc_aws_concating_lambda                = "codebuild-build_padre_sdc_aws_concating_lambda-service-role"
    build_padre_sdc_aws_pipeline_architecture           = "codebuild-build_padre_sdc_aws_pipeline_architecture-service-role"
    build_padre_sdc_aws_processing_lambda               = "codebuild-build_padre_sdc_aws_processing_lambda-service-role"
    build_padre_sdc_aws_sorting_lambda                  = "codebuild-build_padre_sdc_aws_sorting_lambda-service-role"
    build_swxsoc_pipeline_sdc_aws_artifact_lambda       = "codebuild-build_sdc_aws_artifact_lambda-service-role"
    build_swxsoc_pipeline_sdc_aws_base_docker_image     = "codebuild-build_swxsoc_pipeline_sdc_aws_base_docker_image-sr"
    build_swxsoc_pipeline_sdc_aws_pipeline_architecture = "codebuild-build_swxsoc_pipeline_sdc_aws_pipeline_architecture-sr"
    build_swxsoc_pipeline_sdc_aws_processing_lambda     = "codebuild-build_swxsoc_pipeline_sdc_aws_processing_lambda-sr"
    build_swxsoc_pipeline_sdc_aws_sorting_lambda        = "codebuild-build_swxsoc_pipeline_sdc_aws_sorting_lambda-sr"
    padre-reprocessing-requests                         = "codebuild-padre-reprocessing-pipeline-service-role"
    trigger_rebuild_gdc_cape_eea                        = "codebuild-trigger_rebuild-service-role"
    trigger_rebuild_gdc_craft                           = "codebuild-trigger_rebuild-service-role"
    trigger_rebuild_gdc_mosaic                          = "codebuild-trigger_rebuild-service-role"
    trigger_rebuild_gdc_nemisis                         = "codebuild-trigger_rebuild-service-role"
    trigger_rebuild_gdc_spp                             = "codebuild-trigger_rebuild-service-role"
    trigger_rebuild_gdc_tps                             = "codebuild-trigger_rebuild-service-role"
    trigger_rebuild_hermes_core                         = "codebuild-trigger_rebuild-service-role"
    trigger_rebuild_hermes_eea                          = "codebuild-trigger_rebuild-service-role"
    trigger_rebuild_hermes_merit                        = "codebuild-trigger_rebuild-service-role"
    trigger_rebuild_hermes_nemisis                      = "codebuild-trigger_rebuild-service-role"
    trigger_rebuild_hermes_spani                        = "codebuild-trigger_rebuild-service-role"
    trigger_rebuild_impax_iaxis                         = "codebuild-trigger_rebuild-service-role"
    trigger_rebuild_impax_ifire                         = "codebuild-trigger_rebuild-service-role"
    trigger_rebuild_impax_craft                         = "codebuild-trigger_rebuild-service-role"
    trigger_rebuild_padre_craft                         = "codebuild-trigger_rebuild-service-role"
    trigger_rebuild_padre_meddea                        = "codebuild-trigger_rebuild-service-role"
    trigger_rebuild_padre_sharp                         = "codebuild-trigger_rebuild-service-role"
    trigger_rebuild_swxsoc                              = "codebuild-trigger_rebuild-service-role"
    trigger_rebuild_swxsoc_reach                        = "codebuild-trigger_rebuild-service-role"
  }

  # GDC was the first mission created entirely by this root and demo is the
  # second, so every one of their projects gets a role of its own, named like
  # the base architecture role. So does a project added to a live mission
  # after its adoption, such as the PADRE MCP server.
  new_service_roles = {
    build_demo_sdc_aws_artifact_lambda       = "swxsoc-codebuild-demo-artifact-lambda"
    build_demo_sdc_aws_base_docker_image     = "swxsoc-codebuild-demo-base-docker-image"
    build_demo_sdc_aws_pipeline_architecture = "swxsoc-codebuild-demo-pipeline-architecture"
    build_demo_sdc_aws_processing_lambda     = "swxsoc-codebuild-demo-processing-lambda"
    build_demo_sdc_aws_sorting_lambda        = "swxsoc-codebuild-demo-sorting-lambda"
    demo-smoke-test                          = "swxsoc-codebuild-demo-smoke-test"
    build_gdc_sdc_aws_artifact_lambda        = "swxsoc-codebuild-gdc-artifact-lambda"
    build_gdc_sdc_aws_base_docker_image      = "swxsoc-codebuild-gdc-base-docker-image"
    build_gdc_sdc_aws_concating_lambda       = "swxsoc-codebuild-gdc-concating-lambda"
    build_gdc_sdc_aws_pipeline_architecture  = "swxsoc-codebuild-gdc-pipeline-architecture"
    build_gdc_sdc_aws_processing_lambda      = "swxsoc-codebuild-gdc-processing-lambda"
    build_gdc_sdc_aws_sorting_lambda         = "swxsoc-codebuild-gdc-sorting-lambda"
    build_padre_sdc_aws_mcp_server           = "swxsoc-codebuild-padre-mcp-server"
    build_swxsoc_sdc_aws_base_architecture   = "swxsoc-codebuild-swxsoc-base-architecture"
  }

  project_role_name = merge(local.existing_service_roles, local.new_service_roles)

  # One record per role, describing every project that runs under it, so the
  # managed policy grants the union of what those projects need.
  all_managed_projects = merge(
    {
      for project_name, project in local.codebuild_projects :
      project_name => merge(project, {
        purpose = contains(["architecture", "base-architecture"], project.kind) ? "Terraform deployment" : "Lambda image deployment"
        targets = []
      })
    },
    local.support_projects,
  )

  service_roles = {
    for role_name in distinct(values(local.project_role_name)) :
    role_name => {
      path            = contains(values(local.new_service_roles), role_name) ? "/" : "/service-role/"
      projects        = sort([for project_name, name in local.project_role_name : project_name if name == role_name])
      kinds           = distinct([for project_name, name in local.project_role_name : local.all_managed_projects[project_name].kind if name == role_name])
      connection_arns = distinct(compact([for project_name, name in local.project_role_name : local.all_managed_projects[project_name].connection_arn if name == role_name]))
      targets         = distinct(flatten([for project_name, name in local.project_role_name : local.all_managed_projects[project_name].targets if name == role_name]))
      missions        = distinct([for project_name, name in local.project_role_name : local.all_managed_projects[project_name].mission if name == role_name])
      services        = distinct([for project_name, name in local.project_role_name : local.all_managed_projects[project_name].service if name == role_name])
      purposes        = distinct([for project_name, name in local.project_role_name : local.all_managed_projects[project_name].purpose if name == role_name])
    }
  }

  # Projects declared here do not exist in the account yet, so the adoption
  # imports skip them and the first apply creates them. Pipeline and support
  # projects are both listed here. The demo projects stay listed even after
  # they exist: the list only decides what is imported, and nothing
  # pre-existing should ever be adopted under a demo name.
  new_codebuild_projects = toset([
    "build_demo_sdc_aws_artifact_lambda",
    "build_demo_sdc_aws_base_docker_image",
    "build_demo_sdc_aws_pipeline_architecture",
    "build_demo_sdc_aws_processing_lambda",
    "build_demo_sdc_aws_sorting_lambda",
    "build_gdc_sdc_aws_artifact_lambda",
    "build_gdc_sdc_aws_base_docker_image",
    "build_gdc_sdc_aws_concating_lambda",
    "build_gdc_sdc_aws_pipeline_architecture",
    "build_gdc_sdc_aws_processing_lambda",
    "build_gdc_sdc_aws_sorting_lambda",
    "build_padre_sdc_aws_mcp_server",
    "build_swxsoc_sdc_aws_base_architecture",
    "demo-smoke-test",
    "trigger_rebuild_gdc_cape_eea",
    "trigger_rebuild_gdc_craft",
    "trigger_rebuild_gdc_mosaic",
    "trigger_rebuild_gdc_nemisis",
    "trigger_rebuild_gdc_spp",
    "trigger_rebuild_gdc_tps",
    "trigger_rebuild_impax_craft",
    "trigger_rebuild_impax_iaxis",
    "trigger_rebuild_impax_ifire",
    "trigger_rebuild_swxsoc_reach",
  ])

  existing_image_webhooks = toset([
    "build_aws_sdc_executor_lambda_function",
    "build_hermes_sdc_aws_base_docker_image",
    "build_impax_sdc_aws_base_docker_image",
    "build_padre_sdc_aws_artifact_lambda",
    "build_padre_sdc_aws_base_docker_image",
    "build_padre_sdc_aws_concating_lambda",
    "build_padre_sdc_aws_processing_lambda",
    "build_padre_sdc_aws_sorting_lambda",
    "build_swxsoc_pipeline_sdc_aws_base_docker_image",
    "build_swxsoc_pipeline_sdc_aws_processing_lambda",
    "build_swxsoc_pipeline_sdc_aws_sorting_lambda",
  ])

  # The HERMES and PADRE architecture webhooks pointed at GitHub hooks on the
  # retired HERMES-SOC/sdc_aws_pipeline_architecture repository. The first
  # apply replaced them, so they are created here rather than imported.
  existing_architecture_webhooks = toset([
    "build_swxsoc_pipeline_sdc_aws_pipeline_architecture",
  ])

  dependency_trigger_projects = {
    trigger_rebuild_gdc_cape_eea = {
      mission        = "gdc"
      repository_url = "https://github.com/Geospace-Dynamics-Constellation/gdc_cape_eea"
      connection_arn = local.gdc_codeconnection_arn
      targets        = ["build_gdc_sdc_aws_base_docker_image"]
    }
    trigger_rebuild_gdc_craft = {
      mission        = "gdc"
      repository_url = "https://github.com/Geospace-Dynamics-Constellation/gdc_craft"
      connection_arn = local.gdc_codeconnection_arn
      targets        = ["build_gdc_sdc_aws_base_docker_image"]
    }
    trigger_rebuild_gdc_mosaic = {
      mission        = "gdc"
      repository_url = "https://github.com/Geospace-Dynamics-Constellation/gdc_mosaic"
      connection_arn = local.gdc_codeconnection_arn
      targets        = ["build_gdc_sdc_aws_base_docker_image"]
    }
    trigger_rebuild_gdc_nemisis = {
      mission        = "gdc"
      repository_url = "https://github.com/Geospace-Dynamics-Constellation/gdc_nemisis"
      connection_arn = local.gdc_codeconnection_arn
      targets        = ["build_gdc_sdc_aws_base_docker_image"]
    }
    trigger_rebuild_gdc_spp = {
      mission        = "gdc"
      repository_url = "https://github.com/Geospace-Dynamics-Constellation/gdc_spp"
      connection_arn = local.gdc_codeconnection_arn
      targets        = ["build_gdc_sdc_aws_base_docker_image"]
    }
    trigger_rebuild_gdc_tps = {
      mission        = "gdc"
      repository_url = "https://github.com/Geospace-Dynamics-Constellation/gdc_tps"
      connection_arn = local.gdc_codeconnection_arn
      targets        = ["build_gdc_sdc_aws_base_docker_image"]
    }
    trigger_rebuild_hermes_core = {
      mission        = "hermes"
      repository_url = "https://github.com/HERMES-SOC/hermes_core"
      connection_arn = local.hermes_codeconnection_arn
      targets        = ["build_hermes_sdc_aws_base_docker_image"]
    }
    trigger_rebuild_hermes_eea = {
      mission        = "hermes"
      repository_url = "https://github.com/HERMES-SOC/hermes_eea"
      connection_arn = local.hermes_codeconnection_arn
      targets        = ["build_hermes_sdc_aws_base_docker_image"]
    }
    trigger_rebuild_hermes_merit = {
      mission        = "hermes"
      repository_url = "https://github.com/HERMES-SOC/hermes_merit"
      connection_arn = local.hermes_codeconnection_arn
      targets        = ["build_hermes_sdc_aws_base_docker_image"]
    }
    trigger_rebuild_hermes_nemisis = {
      mission        = "hermes"
      repository_url = "https://github.com/HERMES-SOC/hermes_nemisis"
      connection_arn = local.hermes_codeconnection_arn
      targets        = ["build_hermes_sdc_aws_base_docker_image"]
    }
    trigger_rebuild_hermes_spani = {
      mission        = "hermes"
      repository_url = "https://github.com/HERMES-SOC/hermes_spani"
      connection_arn = local.hermes_codeconnection_arn
      targets        = ["build_hermes_sdc_aws_base_docker_image"]
    }
    # The iMPAXSat organization has no CodeConnection, so the IMPAX triggers
    # keep the account-level GitHub credential, like the IMPAX base image
    # project. The shared SWxSOC connection cannot reach iMPAXSat repositories.
    trigger_rebuild_impax_iaxis = {
      mission        = "impax"
      repository_url = "https://github.com/IMPAXSat/impax_iaxis"
      connection_arn = ""
      targets        = ["build_impax_sdc_aws_base_docker_image"]
    }
    trigger_rebuild_impax_ifire = {
      mission        = "impax"
      repository_url = "https://github.com/IMPAXSat/impax_ifire"
      connection_arn = ""
      targets        = ["build_impax_sdc_aws_base_docker_image"]
    }
    trigger_rebuild_impax_craft = {
      mission        = "impax"
      repository_url = "https://github.com/IMPAXSat/impax_craft"
      connection_arn = ""
      targets        = ["build_impax_sdc_aws_base_docker_image"]
    }
    trigger_rebuild_padre_craft = {
      mission        = "padre"
      repository_url = "https://github.com/PADRESat/padre_craft"
      connection_arn = local.padre_codeconnection_arn
      targets        = ["build_padre_sdc_aws_base_docker_image"]
    }
    trigger_rebuild_padre_meddea = {
      mission        = "padre"
      repository_url = "https://github.com/PADRESat/padre_meddea"
      connection_arn = local.padre_codeconnection_arn
      targets        = ["build_padre_sdc_aws_base_docker_image"]
    }
    trigger_rebuild_padre_sharp = {
      mission        = "padre"
      repository_url = "https://github.com/PADRESat/padre_sharp"
      connection_arn = local.padre_codeconnection_arn
      targets        = ["build_padre_sdc_aws_base_docker_image"]
    }
    trigger_rebuild_swxsoc = {
      mission        = "swxsoc"
      repository_url = "https://github.com/swxsoc/swxsoc"
      connection_arn = local.shared_codeconnection_arn
      targets = [
        "build_demo_sdc_aws_base_docker_image",
        "build_gdc_sdc_aws_base_docker_image",
        "build_hermes_sdc_aws_base_docker_image",
        "build_impax_sdc_aws_base_docker_image",
        "build_padre_sdc_aws_base_docker_image",
        "build_swxsoc_pipeline_sdc_aws_base_docker_image",
      ]
    }
    trigger_rebuild_swxsoc_reach = {
      mission        = "swxsoc"
      repository_url = "https://github.com/swxsoc/swxsoc_reach"
      connection_arn = local.shared_codeconnection_arn
      targets        = ["build_swxsoc_pipeline_sdc_aws_base_docker_image"]
    }
  }

  # A trigger retries StartBuild while its target image project is busy, and
  # that target can run for its full build timeout. The retry deadline covers
  # that timeout plus a margin, and the trigger's own timeout covers the
  # deadline, so CodeBuild never stops a trigger that is still waiting.
  pipeline_build_timeout_minutes            = 60
  dependency_trigger_start_deadline_minutes = local.pipeline_build_timeout_minutes + 15
  dependency_trigger_build_timeout_minutes  = local.dependency_trigger_start_deadline_minutes + 15

  dependency_trigger_buildspecs = {
    for project_name, project in local.dependency_trigger_projects :
    project_name => templatefile("${path.module}/buildspecs/dependency-trigger.yml.tftpl", {
      mission                = project.mission
      start_deadline_minutes = local.dependency_trigger_start_deadline_minutes
      targets = join("\n", [
        for target in project.targets :
        contains(local.development_only_missions, try(local.mission_base_projects[target].mission, ""))
        ? "start_target_build \"${target}\" DEVELOPMENT"
        : "start_target_build \"${target}\""
      ])
    })
  }

  support_projects = merge(
    {
      for project_name, project in local.dependency_trigger_projects :
      project_name => merge(project, {
        name                  = project_name
        service               = "dependency-rebuild"
        kind                  = "dependency-trigger"
        purpose               = "Dependency-triggered image rebuild"
        buildspec             = local.dependency_trigger_buildspecs[project_name]
        build_timeout         = local.dependency_trigger_build_timeout_minutes
        compute_type          = "BUILD_GENERAL1_SMALL"
        git_clone_depth       = 1
        environment_variables = {}
      })
    },
    {
      padre-reprocessing-requests = {
        name           = "padre-reprocessing-requests"
        mission        = "padre"
        service        = "reprocessing"
        kind           = "reprocessing"
        purpose        = "Mission reprocessing requests"
        repository_url = "https://github.com/PADRESat/sdc_aws_reprocessing_requests"
        connection_arn = local.padre_codeconnection_arn
        buildspec = templatefile("${path.module}/buildspecs/reprocessing.yml.tftpl", {
          mission = "padre"
        })
        build_timeout   = 60
        compute_type    = "BUILD_GENERAL1_SMALL"
        git_clone_depth = 5
        environment_variables = {
          SWXSOC_MISSION = "padre"
        }
        targets = []
      }
    },
    local.demo_smoke_test_support_projects,
  )

  existing_support_webhooks = toset([
    "padre-reprocessing-requests",
    "trigger_rebuild_padre_craft",
    "trigger_rebuild_padre_meddea",
    "trigger_rebuild_padre_sharp",
    "trigger_rebuild_swxsoc",
  ])

  codebuild_resource_metadata = merge(
    {
      for project_name, project in local.codebuild_projects :
      project_name => {
        mission = project.mission
        service = project.service
        purpose = contains(["architecture", "base-architecture"], project.kind) ? "Terraform deployment" : "Lambda image deployment"
      }
    },
    {
      for project_name, project in local.support_projects :
      project_name => {
        mission = project.mission
        service = project.service
        purpose = project.purpose
      }
    },
  )

  # These exact log groups already exist. The remaining managed project log
  # groups have never been created because their projects have not run yet.
  existing_codebuild_log_groups = toset([
    "build_aws_sdc_alert_lambda_function",
    "build_aws_sdc_executor_lambda_function",
    "build_hermes_sdc_aws_artifact_lambda",
    "build_hermes_sdc_aws_base_docker_image",
    "build_hermes_sdc_aws_pipeline_architecture",
    "build_hermes_sdc_aws_processing_lambda",
    "build_hermes_sdc_aws_sorting_lambda",
    "build_impax_sdc_aws_artifact_lambda",
    "build_impax_sdc_aws_base_docker_image",
    "build_impax_sdc_aws_pipeline_architecture",
    "build_impax_sdc_aws_processing_lambda",
    "build_impax_sdc_aws_sorting_lambda",
    "build_padre_sdc_aws_artifact_lambda",
    "build_padre_sdc_aws_base_docker_image",
    "build_padre_sdc_aws_concating_lambda",
    "build_padre_sdc_aws_pipeline_architecture",
    "build_padre_sdc_aws_processing_lambda",
    "build_padre_sdc_aws_sorting_lambda",
    "build_swxsoc_pipeline_sdc_aws_artifact_lambda",
    "build_swxsoc_pipeline_sdc_aws_base_docker_image",
    "build_swxsoc_pipeline_sdc_aws_pipeline_architecture",
    "build_swxsoc_pipeline_sdc_aws_processing_lambda",
    "build_swxsoc_pipeline_sdc_aws_sorting_lambda",
    "padre-reprocessing-requests",
    "trigger_rebuild_hermes_eea",
    "trigger_rebuild_padre_craft",
    "trigger_rebuild_padre_meddea",
    "trigger_rebuild_padre_sharp",
    "trigger_rebuild_swxsoc",
  ])
}

resource "aws_cloudwatch_log_group" "codebuild" {
  for_each = local.codebuild_resource_metadata

  name              = "/aws/codebuild/${each.key}"
  retention_in_days = var.codebuild_log_retention_days

  tags = {
    Environment = "Shared"
    ManagedBy   = "terraform"
    Mission     = each.value.mission
    Project     = each.value.mission
    Purpose     = each.value.purpose
    Service     = each.value.service
  }
}

resource "aws_iam_role" "codebuild" {
  for_each = local.service_roles

  name = each.key
  path = each.value.path
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Action = "sts:AssumeRole"
      Principal = {
        Service = "codebuild.amazonaws.com"
      }
    }]
  })

  tags = {
    Environment = "Shared"
    ManagedBy   = "terraform"
    Mission     = length(each.value.missions) == 1 ? each.value.missions[0] : "swxsoc"
    Project     = length(each.value.missions) == 1 ? each.value.missions[0] : "swxsoc"
    Purpose     = length(each.value.purposes) == 1 ? each.value.purposes[0] : "CodeBuild"
    Service     = length(each.value.services) == 1 ? each.value.services[0] : "shared"
  }

  lifecycle {
    # Adopted roles keep their console descriptions and any policies that were
    # attached or written inline before Terraform took over.
    ignore_changes = [description]
  }
}

# The managed policy sits beside the legacy policies on each adopted role. It
# grants exactly what the projects under that role need, so the legacy
# policies can be detached one role at a time once builds are verified.
resource "aws_iam_role_policy" "codebuild" {
  for_each = local.service_roles

  name = "swxsoc-codebuild-managed"
  role = aws_iam_role.codebuild[each.key].id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = concat(
      [
        {
          Sid    = "BuildLogs"
          Effect = "Allow"
          Action = [
            "logs:CreateLogGroup",
            "logs:CreateLogStream",
            "logs:PutLogEvents",
          ]
          Resource = flatten([
            for project_name in each.value.projects : [
              "arn:${data.aws_partition.current.partition}:logs:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:log-group:/aws/codebuild/${project_name}",
              "arn:${data.aws_partition.current.partition}:logs:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:log-group:/aws/codebuild/${project_name}:*",
            ]
          ])
        },
      ],
      length(each.value.connection_arns) > 0 ? [
        {
          # CodeBuild validates the service role at CreateProject with the
          # Get* actions, and the console grants both service prefixes.
          Sid    = "RepositoryConnection"
          Effect = "Allow"
          Action = [
            "codeconnections:GetConnection",
            "codeconnections:GetConnectionToken",
            "codeconnections:UseConnection",
            "codestar-connections:GetConnection",
            "codestar-connections:GetConnectionToken",
            "codestar-connections:UseConnection",
          ]
          Resource = distinct(flatten([
            for connection_arn in each.value.connection_arns : [
              replace(connection_arn, ":codestar-connections:", ":codeconnections:"),
              replace(connection_arn, ":codeconnections:", ":codestar-connections:"),
            ]
          ]))
        },
      ] : [],
      contains(each.value.kinds, "image") ? [
        {
          Sid    = "ContainerRegistry"
          Effect = "Allow"
          Action = [
            "ecr:*",
            "ecr-public:*",
            "sts:GetServiceBearerToken",
          ]
          Resource = ["*"]
        },
        {
          Sid      = "StartDownstreamBuilds"
          Effect   = "Allow"
          Action   = ["codebuild:StartBuild"]
          Resource = ["arn:${data.aws_partition.current.partition}:codebuild:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:project/build_*"]
        },
      ] : [],
      contains(each.value.kinds, "architecture") || contains(each.value.kinds, "base-architecture") ? [
        {
          Sid    = "TerraformManagedServices"
          Effect = "Allow"
          Action = [
            # apigateway covers the MCP server's HTTP API (apigatewayv2). The
            # acm and route53 actions are the ones its optional custom domain
            # and alias record need; certificates and zones are not managed.
            "acm:DescribeCertificate",
            "acm:ListCertificates",
            "apigateway:*",
            "application-autoscaling:*",
            "cloudwatch:*",
            "ec2:*",
            "ecr:*",
            "ecr-public:*",
            "events:*",
            "iam:*",
            "kms:*",
            "lambda:*",
            "logs:*",
            "rds:*",
            "route53:ChangeResourceRecordSets",
            "route53:GetChange",
            "route53:GetHostedZone",
            "route53:ListResourceRecordSets",
            "s3:*",
            "secretsmanager:*",
            "sns:*",
            "sqs:*",
            "ssm:*",
            "sts:GetCallerIdentity",
            "sts:GetServiceBearerToken",
            "tag:GetResources",
            "tag:GetTagKeys",
            "tag:GetTagValues",
            "timestream:*",
          ]
          Resource = ["*"]
        },
      ] : [],
      contains(each.value.kinds, "dependency-trigger") ? [
        {
          Sid      = "StartDeclaredBaseBuilds"
          Effect   = "Allow"
          Action   = ["codebuild:StartBuild"]
          Resource = [for target in each.value.targets : "arn:${data.aws_partition.current.partition}:codebuild:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:project/${target}"]
        },
      ] : [],
      contains(each.value.kinds, "smoke-test") ? [
        {
          Sid      = "SmokeTestListBuckets"
          Effect   = "Allow"
          Action   = ["s3:ListBucket"]
          Resource = [for bucket in local.demo_smoke_test_buckets : "arn:${data.aws_partition.current.partition}:s3:::${bucket}"]
        },
        {
          Sid      = "SmokeTestObjects"
          Effect   = "Allow"
          Action   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
          Resource = [for bucket in local.demo_smoke_test_buckets : "arn:${data.aws_partition.current.partition}:s3:::${bucket}/*"]
        },
        {
          Sid      = "SmokeTestSecrets"
          Effect   = "Allow"
          Action   = ["secretsmanager:GetSecretValue"]
          Resource = ["arn:${data.aws_partition.current.partition}:secretsmanager:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:secret:${local.demo_smoke_test.secret_path_root}/*"]
        },
        {
          Sid      = "SmokeTestTimestreamEndpoints"
          Effect   = "Allow"
          Action   = ["timestream:DescribeEndpoints", "timestream:SelectValues"]
          Resource = ["*"]
        },
        {
          Sid      = "SmokeTestTimestreamQuery"
          Effect   = "Allow"
          Action   = ["timestream:Select", "timestream:DescribeTable"]
          Resource = ["arn:${data.aws_partition.current.partition}:timestream:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:database/${local.demo_smoke_test.timestream_database}/table/${local.demo_smoke_test.timestream_table}"]
        },
      ] : [],
      # Kept apart from the statements above because its Condition gives it a
      # different object type, which a single conditional cannot unify.
      contains(each.value.kinds, "smoke-test") ? [
        {
          # The RDS secret is encrypted with the demo workspace's own KMS key,
          # which this root does not know; allow decryption only through
          # Secrets Manager.
          Sid      = "SmokeTestSecretKeys"
          Effect   = "Allow"
          Action   = ["kms:Decrypt"]
          Resource = ["*"]
          Condition = {
            StringEquals = {
              "kms:ViaService" = "secretsmanager.${data.aws_region.current.name}.amazonaws.com"
            }
          }
        },
      ] : [],
      contains(each.value.kinds, "reprocessing") ? [
        {
          Sid      = "InvokeReprocessingLambda"
          Effect   = "Allow"
          Action   = ["lambda:InvokeFunction"]
          Resource = ["arn:${data.aws_partition.current.partition}:lambda:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:function:*"]
        },
        {
          Sid    = "ReadMissionObjects"
          Effect = "Allow"
          Action = [
            "s3:GetObject",
            "s3:ListBucket",
            "s3:ListBucketVersions",
            "s3:ListBucketMultipartUploads",
          ]
          Resource = ["*"]
        },
      ] : [],
    )
  })
}

resource "aws_codebuild_project" "pipeline" {
  for_each = local.codebuild_projects

  name                   = each.key
  description            = "${each.value.mission} ${each.value.service} build and deployment"
  service_role           = aws_iam_role.codebuild[local.project_role_name[each.key]].arn
  build_timeout          = local.pipeline_build_timeout_minutes
  queued_timeout         = 480
  source_version         = lookup(local.project_default_branches, each.key, "main")
  concurrent_build_limit = 1

  artifacts {
    type = "NO_ARTIFACTS"
  }

  cache {
    type = "NO_CACHE"
  }

  environment {
    compute_type                = each.value.kind == "image" ? "BUILD_GENERAL1_MEDIUM" : "BUILD_GENERAL1_SMALL"
    image                       = "aws/codebuild/standard:7.0"
    image_pull_credentials_type = "CODEBUILD"
    privileged_mode             = each.value.kind == "image"
    type                        = "LINUX_CONTAINER"

    environment_variable {
      name  = "MISSION_NAME"
      type  = "PLAINTEXT"
      value = each.value.mission
    }

    # The tools whose dependencies the MCP server image is built with. It is
    # set here, not in the console, because this block is managed: a variable
    # added by hand is removed by the next apply.
    dynamic "environment_variable" {
      for_each = each.value.service == "mcp" ? { MCP_ENABLED_TOOLS = join(",", var.mcp_image_enabled_tools) } : {}
      content {
        name  = environment_variable.key
        type  = "PLAINTEXT"
        value = environment_variable.value
      }
    }
  }

  logs_config {
    cloudwatch_logs {
      status      = "ENABLED"
      group_name  = aws_cloudwatch_log_group.codebuild[each.key].name
      stream_name = "build"
    }
  }

  source {
    type                = "GITHUB"
    location            = each.value.repository_url
    buildspec           = "buildspec.yml"
    git_clone_depth     = 1
    report_build_status = true

    dynamic "auth" {
      for_each = each.value.connection_arn == "" ? [] : [each.value.connection_arn]
      content {
        type     = "CODECONNECTIONS"
        resource = auth.value
      }
    }
  }

  tags = {
    Environment = "Shared"
    ManagedBy   = "terraform"
    Mission     = each.value.mission
    Project     = each.value.mission
    Purpose     = "Lambda image deployment"
    Service     = each.value.service
  }
}

# Image repositories build on their default branch (main, unless
# local.project_default_branches says otherwise) and on release tags. Pull
# requests also run the guarded buildspec for a CodeBuild status, but the
# buildspec refuses deployment.
# A development-only mission's projects skip the release-tag filter: a tag
# would build for PRODUCTION, and the mission has no production repositories.
resource "aws_codebuild_webhook" "image" {
  for_each = local.image_projects

  project_name = aws_codebuild_project.pipeline[each.key].name
  build_type   = "BUILD"

  filter_group {
    filter {
      type    = "EVENT"
      pattern = "PUSH"
    }
    filter {
      type    = "HEAD_REF"
      pattern = "^refs/heads/${lookup(local.project_default_branches, each.key, "main")}$"
    }
  }

  dynamic "filter_group" {
    for_each = contains(local.development_only_missions, each.value.mission) ? [] : ["release-tags"]
    content {
      filter {
        type    = "EVENT"
        pattern = "PUSH"
      }
      filter {
        type    = "HEAD_REF"
        pattern = "^refs/tags/.+"
      }
    }
  }

  filter_group {
    filter {
      type    = "EVENT"
      pattern = "PULL_REQUEST_CREATED, PULL_REQUEST_UPDATED, PULL_REQUEST_REOPENED"
    }
    filter {
      type    = "BASE_REF"
      pattern = "^refs/heads/${lookup(local.project_default_branches, each.key, "main")}$"
    }
  }
}

# Architecture projects are invoked by image builds. Their webhooks validate
# pull requests only, preventing a merge from applying unrelated infrastructure.
resource "aws_codebuild_webhook" "architecture" {
  for_each = local.architecture_projects

  project_name = aws_codebuild_project.pipeline[each.key].name
  build_type   = "BUILD"

  filter_group {
    filter {
      type    = "EVENT"
      pattern = "PULL_REQUEST_CREATED, PULL_REQUEST_UPDATED, PULL_REQUEST_REOPENED"
    }
    filter {
      type    = "BASE_REF"
      pattern = "^refs/heads/main$"
    }
  }
}

resource "aws_codebuild_project" "support" {
  for_each = local.support_projects

  name                   = each.key
  description            = "${each.value.mission} ${each.value.service}"
  service_role           = aws_iam_role.codebuild[local.project_role_name[each.key]].arn
  build_timeout          = each.value.build_timeout
  queued_timeout         = 480
  source_version         = "main"
  concurrent_build_limit = 2

  artifacts {
    type = "NO_ARTIFACTS"
  }

  cache {
    type = "NO_CACHE"
  }

  environment {
    compute_type                = each.value.compute_type
    image                       = "aws/codebuild/standard:7.0"
    image_pull_credentials_type = "CODEBUILD"
    privileged_mode             = false
    type                        = "LINUX_CONTAINER"

    dynamic "environment_variable" {
      for_each = each.value.environment_variables
      content {
        name  = environment_variable.key
        type  = "PLAINTEXT"
        value = environment_variable.value
      }
    }
  }

  logs_config {
    cloudwatch_logs {
      status      = "ENABLED"
      group_name  = aws_cloudwatch_log_group.codebuild[each.key].name
      stream_name = "build"
    }
  }

  source {
    type                = "GITHUB"
    location            = each.value.repository_url
    buildspec           = each.value.buildspec
    git_clone_depth     = each.value.git_clone_depth
    report_build_status = true

    dynamic "auth" {
      for_each = each.value.connection_arn == "" ? [] : [each.value.connection_arn]
      content {
        type     = "CODECONNECTIONS"
        resource = auth.value
      }
    }
  }

  tags = {
    Environment = "Shared"
    ManagedBy   = "terraform"
    Mission     = each.value.mission
    Project     = each.value.mission
    Purpose     = each.value.purpose
    Service     = each.value.service
  }
}

resource "aws_codebuild_webhook" "dependency_trigger" {
  for_each = local.dependency_trigger_projects

  project_name = aws_codebuild_project.support[each.key].name
  build_type   = "BUILD"

  filter_group {
    filter {
      type    = "EVENT"
      pattern = "PUSH"
    }
    filter {
      type    = "HEAD_REF"
      pattern = "^refs/heads/main$"
    }
  }

  filter_group {
    filter {
      type    = "EVENT"
      pattern = "PUSH"
    }
    filter {
      type    = "HEAD_REF"
      pattern = "^refs/tags/.+"
    }
  }
}

resource "aws_codebuild_webhook" "reprocessing" {
  project_name = aws_codebuild_project.support["padre-reprocessing-requests"].name
  build_type   = "BUILD"

  filter_group {
    filter {
      type    = "EVENT"
      pattern = "PUSH"
    }
    filter {
      type    = "HEAD_REF"
      pattern = "^refs/heads/main$"
    }
  }
}
