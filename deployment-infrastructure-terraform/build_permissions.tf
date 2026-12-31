# What each CodeBuild role may do, spelled out from what its builds do. The
# inline policy of every role is built here. For the missions in
# var.bounded_build_missions the same document is also the role's permissions
# boundary, which caps the role at this policy whatever else is attached to it.
locals {
  build_arn_prefix = "arn:${data.aws_partition.current.partition}"
  build_arn_scope  = "${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}"

  # The S3 backend of the base and pipeline roots.
  terraform_state_key        = "smce-swsoc.terraform.tfstate"
  terraform_state_bucket_arn = "${local.build_arn_prefix}:s3:::smce-swsoc-terraform"

  # The builds each project starts, as its buildspec does, and the variables
  # that buildspec passes to them.
  downstream_builds = merge(
    {
      for name, project in local.mission_base_projects : name => {
        projects  = sort([for lambda_name, lambda in local.mission_lambda_projects : lambda_name if lambda.mission == project.mission])
        variables = ["CDK_ENVIRONMENT", "PUBLIC_ECR_REPO"]
      }
    },
    {
      for name, project in merge(local.mission_lambda_projects, local.mission_mcp_projects) : name => {
        projects  = ["build_${project.mission}_sdc_aws_pipeline_architecture"]
        variables = ["CDK_ENVIRONMENT", "MISSION_NAME", "LAMBDA_PIPELINE", "TAG"]
      }
    },
    {
      for name, project in merge(local.executor_project, local.alert_project) : name => {
        projects  = ["build_swxsoc_sdc_aws_base_architecture"]
        variables = ["LAMBDA_PIPELINE", "TAG"]
      }
    },
    {
      for name, project in local.dependency_trigger_projects : name => {
        projects  = project.targets
        variables = ["CDK_ENVIRONMENT"]
      }
    },
  )

  # Repository names as the shared Lambda and base image buildspecs compose
  # them. HERMES predates the mission prefix, and a development-only mission has
  # no production repositories.
  mission_repository_prefixes = {
    for mission_name, mission in local.missions :
    mission_name => [for prefix in ["", "dev-"] : prefix if prefix == "dev-" || !contains(local.development_only_missions, mission_name)]
  }
  mission_name_infixes = {
    for mission_name, mission in local.missions :
    mission_name => mission_name == "hermes" ? "" : "${mission_name}_"
  }
  base_image_repository_overrides = {
    hermes          = "swsoc-docker-lambda-base"
    swxsoc_pipeline = "swxsoc-pipeline-docker-lambda-base"
  }

  private_push_repositories = merge(
    {
      for name, project in local.mission_lambda_projects : name => [
        for prefix in local.mission_repository_prefixes[project.mission] :
        "${prefix}${local.mission_name_infixes[project.mission]}sdc_aws_${project.service}_lambda"
      ]
    },
    { for name, project in local.mission_mcp_projects : name => ["${project.mission}_sdc_aws_mcp_server"] },
    { for name, project in merge(local.executor_project, local.alert_project) : name => ["swxsoc_sdc_aws_${project.service}_lambda"] },
  )

  public_push_repositories = {
    for name, project in local.mission_base_projects : name => [
      for prefix in local.mission_repository_prefixes[project.mission] :
      "${prefix}${lookup(local.base_image_repository_overrides, project.mission, "${replace(project.mission, "_", "-")}-swsoc-docker-lambda-base")}"
    ]
  }

  # Secrets a mission's Terraform reads that sit outside its swxsoc/<env>/
  # path.
  mission_shared_secrets = {
    hermes = ["grafana-credentials", "hermes-rds-credentials", "dev-hermes-rds-credentials"]
    padre  = ["grafana-credentials"]
  }

  # What each deployment project touches when an image build asks it for a
  # targeted apply: the functions it updates, the images and secrets the plan
  # reads, and the state it writes.
  deploy_scopes = merge(
    {
      for name, project in local.mission_architecture_projects : name => {
        functions = [
          for prefix in local.mission_repository_prefixes[project.mission] :
          "${prefix}${local.mission_name_infixes[project.mission]}sdc_aws_*"
        ]
        repositories = [
          for prefix in local.mission_repository_prefixes[project.mission] :
          "${prefix}${local.mission_name_infixes[project.mission]}sdc_aws_*"
        ]
        secrets = concat(
          [
            for prefix in local.mission_repository_prefixes[project.mission] :
            "swxsoc/${prefix == "" ? "prod" : "dev"}/${replace(project.mission, "_", "-")}/*"
          ],
          [for secret in lookup(local.mission_shared_secrets, project.mission, []) : "${secret}-??????"],
        )
        state_keys = [
          for prefix in local.mission_repository_prefixes[project.mission] :
          "env:/${prefix == "" ? "prod" : "dev"}-${project.mission}/${local.terraform_state_key}"
        ]
        parameters = []
        http_api   = can(local.missions[project.mission].mcp_server)
      }
    },
    {
      for name, project in local.base_architecture_project : name => {
        functions    = ["aws_sdc_executor_lambda_function", "aws_sdc_alert_lambda_function"]
        repositories = ["swxsoc_sdc_aws_executor_lambda", "swxsoc_sdc_aws_alert_lambda"]
        secrets      = []
        state_keys   = [local.terraform_state_key]
        parameters   = ["swxsoc/*/alert/*"]
        http_api     = false
      }
    },
  )

  deploy_statements = {
    for name, scope in local.deploy_scopes : name => concat(
      [
        {
          # What refreshing a Lambda function's dependencies reads. None of
          # these return secret values or objects.
          Sid    = "ReadForPlan"
          Effect = "Allow"
          Action = [
            "ec2:Describe*",
            "ec2:GetManagedPrefixListEntries",
            "ecr:DescribeImages",
            "ecr:DescribeRepositories",
            "ecr:GetLifecyclePolicy",
            "ecr:GetRepositoryPolicy",
            "ecr:ListTagsForResource",
            "iam:GetPolicy",
            "iam:GetPolicyVersion",
            "iam:GetRole",
            "iam:GetRolePolicy",
            "iam:ListAttachedRolePolicies",
            "iam:ListRolePolicies",
            "kms:DescribeKey",
            "kms:GetKeyPolicy",
            "kms:GetKeyRotationStatus",
            "kms:ListAliases",
            "kms:ListResourceTags",
            "logs:DescribeLogGroups",
            "logs:ListTagsForResource",
            "rds:DescribeDBInstances",
            "rds:ListTagsForResource",
            "secretsmanager:DescribeSecret",
            "secretsmanager:GetResourcePolicy",
            "ssm:DescribeParameters",
            "ssm:ListTagsForResource",
            "sts:GetCallerIdentity",
          ]
          Resource = ["*"]
        },
        {
          Sid    = "DeployFunctions"
          Effect = "Allow"
          Action = [
            "lambda:GetFunction",
            "lambda:GetFunctionCodeSigningConfig",
            "lambda:GetFunctionConfiguration",
            "lambda:GetPolicy",
            "lambda:ListTags",
            "lambda:ListVersionsByFunction",
            "lambda:PutFunctionConcurrency",
            "lambda:TagResource",
            "lambda:UntagResource",
            "lambda:UpdateFunctionCode",
            "lambda:UpdateFunctionConfiguration",
          ]
          Resource = [for function in scope.functions : "${local.build_arn_prefix}:lambda:${local.build_arn_scope}:function:${function}"]
        },
        {
          Sid      = "ReadDeployedImages"
          Effect   = "Allow"
          Action   = ["ecr:BatchGetImage", "ecr:GetDownloadUrlForLayer"]
          Resource = [for repository in scope.repositories : "${local.build_arn_prefix}:ecr:${local.build_arn_scope}:repository/${repository}"]
        },
        {
          Sid    = "DecryptThroughServices"
          Effect = "Allow"
          Action = ["kms:Decrypt"]
          Condition = {
            StringEquals = {
              "kms:ViaService" = [
                "lambda.${data.aws_region.current.name}.amazonaws.com",
                "secretsmanager.${data.aws_region.current.name}.amazonaws.com",
              ]
            }
          }
          Resource = ["*"]
        },
        {
          Sid      = "ListTerraformState"
          Effect   = "Allow"
          Action   = ["s3:ListBucket"]
          Resource = [local.terraform_state_bucket_arn]
        },
        {
          # terraform init reads the default workspace before the buildspec
          # selects the mission's own.
          Sid      = "ReadTerraformState"
          Effect   = "Allow"
          Action   = ["s3:GetObject"]
          Resource = [for key in distinct(concat([local.terraform_state_key], scope.state_keys)) : "${local.terraform_state_bucket_arn}/${key}"]
        },
        {
          Sid      = "WriteTerraformState"
          Effect   = "Allow"
          Action   = ["s3:PutObject"]
          Resource = [for key in scope.state_keys : "${local.terraform_state_bucket_arn}/${key}"]
        },
        {
          Sid      = "LockTerraformState"
          Effect   = "Allow"
          Action   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
          Resource = [for key in scope.state_keys : "${local.terraform_state_bucket_arn}/${key}.tflock"]
        },
      ],
      [
        for _ in(length(scope.secrets) > 0 ? [1] : []) : {
          Sid      = "ReadMissionSecrets"
          Effect   = "Allow"
          Action   = ["secretsmanager:GetSecretValue"]
          Resource = [for secret in scope.secrets : "${local.build_arn_prefix}:secretsmanager:${local.build_arn_scope}:secret:${secret}"]
        }
      ],
      [
        for _ in(length(scope.parameters) > 0 ? [1] : []) : {
          Sid      = "ReadMissionParameters"
          Effect   = "Allow"
          Action   = ["ssm:GetParameter"]
          Resource = [for parameter in scope.parameters : "${local.build_arn_prefix}:ssm:${local.build_arn_scope}:parameter/${parameter}"]
        }
      ],
      [
        for _ in(scope.http_api ? [1] : []) : {
          Sid      = "ReadHttpApi"
          Effect   = "Allow"
          Action   = ["apigateway:GET"]
          Resource = ["${local.build_arn_prefix}:apigateway:${data.aws_region.current.name}::/apis*"]
        }
      ],
    )
  }

  # A project with no connection of its own fetches its source with the
  # account-level GitHub credential, which is itself a CodeConnection.
  account_codeconnection_arn = try(data.aws_codestarconnections_connection.account[0].arn, "")

  build_roles = {
    for role_name, role in local.service_roles : role_name => merge(role, {
      # The roles shared between missions are listed under swxsoc.
      group = length(role.missions) == 1 ? role.missions[0] : "swxsoc"
      connections = distinct(concat(
        role.connection_arns,
        anytrue([for project in role.projects : local.all_managed_projects[project].connection_arn == ""]) ? compact([local.account_codeconnection_arn]) : [],
      ))
      starts = [
        for target in distinct(flatten([for project in role.projects : try(local.downstream_builds[project].projects, [])])) :
        "${local.build_arn_prefix}:codebuild:${local.build_arn_scope}:project/${target}"
      ]
      start_variables = distinct(flatten([for project in role.projects : try(local.downstream_builds[project].variables, [])]))
      private_repositories = [
        for repository in distinct(flatten([for project in role.projects : try(local.private_push_repositories[project], [])])) :
        "${local.build_arn_prefix}:ecr:${local.build_arn_scope}:repository/${repository}"
      ]
      public_repositories = [
        for repository in distinct(flatten([for project in role.projects : try(local.public_push_repositories[project], [])])) :
        "${local.build_arn_prefix}:ecr-public::${data.aws_caller_identity.current.account_id}:repository/${repository}"
      ]
      deploys = contains(role.kinds, "architecture") || contains(role.kinds, "base-architecture")
    })
  }

  build_role_policies = {
    for role_name, role in local.build_roles : role_name => jsonencode({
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
              for project_name in role.projects : [
                "${local.build_arn_prefix}:logs:${local.build_arn_scope}:log-group:/aws/codebuild/${project_name}",
                "${local.build_arn_prefix}:logs:${local.build_arn_scope}:log-group:/aws/codebuild/${project_name}:*",
              ]
            ])
          },
        ],
        [
          for _ in(length(role.connections) > 0 ? [1] : []) : {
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
              for connection_arn in role.connections : [
                replace(connection_arn, ":codestar-connections:", ":codeconnections:"),
                replace(connection_arn, ":codeconnections:", ":codestar-connections:"),
              ]
            ]))
          }
        ],
        [
          for _ in(contains(role.kinds, "image") ? [1] : []) : {
            # None of these actions can be limited to a repository.
            Sid    = "ContainerRegistryLogin"
            Effect = "Allow"
            Action = [
              "ecr:GetAuthorizationToken",
              "ecr-public:GetAuthorizationToken",
              "sts:GetServiceBearerToken",
            ]
            Resource = ["*"]
          }
        ],
        [
          for _ in(length(role.private_repositories) > 0 ? [1] : []) : {
            Sid    = "PushImages"
            Effect = "Allow"
            Action = [
              "ecr:BatchCheckLayerAvailability",
              "ecr:BatchGetImage",
              "ecr:CompleteLayerUpload",
              "ecr:DescribeImages",
              "ecr:DescribeRepositories",
              "ecr:GetDownloadUrlForLayer",
              "ecr:InitiateLayerUpload",
              "ecr:ListImages",
              "ecr:PutImage",
              "ecr:UploadLayerPart",
            ]
            Resource = role.private_repositories
          }
        ],
        [
          for _ in(length(role.public_repositories) > 0 ? [1] : []) : {
            Sid    = "PushBaseImages"
            Effect = "Allow"
            Action = [
              "ecr-public:BatchCheckLayerAvailability",
              "ecr-public:CompleteLayerUpload",
              "ecr-public:DescribeImages",
              "ecr-public:DescribeRepositories",
              "ecr-public:InitiateLayerUpload",
              "ecr-public:PutImage",
              "ecr-public:UploadLayerPart",
            ]
            Resource = role.public_repositories
          }
        ],
        [
          for _ in(length(role.starts) > 0 ? [1] : []) : {
            # A build may be started only as the buildspecs start it: the
            # target's own buildspec, source, image and role, with the listed
            # variables.
            Sid    = "StartDownstreamBuilds"
            Effect = "Allow"
            Action = ["codebuild:StartBuild"]
            Condition = {
              Null = {
                "codebuild:environment.image" = "true"
                "codebuild:serviceRole"       = "true"
                "codebuild:source.buildspec"  = "true"
                "codebuild:source.location"   = "true"
              }
              "ForAllValues:StringEquals" = {
                "codebuild:environment.environmentVariables.name" = role.start_variables
              }
            }
            Resource = role.starts
          }
        ],
        # Deployment roles outside var.bounded_build_missions keep the broad
        # grant until their mission is listed.
        [
          for _ in(role.deploys && !contains(var.bounded_build_missions, role.group) ? [1] : []) : {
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
          }
        ],
        [
          for statement in flatten([for project in role.projects : try(local.deploy_statements[project], [])]) :
          statement if contains(var.bounded_build_missions, role.group)
        ],
        [
          for _ in(contains(role.kinds, "smoke-test") ? [1] : []) : {
            Sid      = "SmokeTestListBuckets"
            Effect   = "Allow"
            Action   = ["s3:ListBucket"]
            Resource = [for bucket in local.demo_smoke_test_buckets : "${local.build_arn_prefix}:s3:::${bucket}"]
          }
        ],
        [
          for _ in(contains(role.kinds, "smoke-test") ? [1] : []) : {
            Sid      = "SmokeTestObjects"
            Effect   = "Allow"
            Action   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
            Resource = [for bucket in local.demo_smoke_test_buckets : "${local.build_arn_prefix}:s3:::${bucket}/*"]
          }
        ],
        [
          for _ in(contains(role.kinds, "smoke-test") ? [1] : []) : {
            Sid      = "SmokeTestSecrets"
            Effect   = "Allow"
            Action   = ["secretsmanager:GetSecretValue"]
            Resource = ["${local.build_arn_prefix}:secretsmanager:${local.build_arn_scope}:secret:${local.demo_smoke_test.secret_path_root}/*"]
          }
        ],
        [
          for _ in(contains(role.kinds, "smoke-test") ? [1] : []) : {
            Sid      = "SmokeTestTimestreamEndpoints"
            Effect   = "Allow"
            Action   = ["timestream:DescribeEndpoints", "timestream:SelectValues"]
            Resource = ["*"]
          }
        ],
        [
          for _ in(contains(role.kinds, "smoke-test") ? [1] : []) : {
            Sid      = "SmokeTestTimestreamQuery"
            Effect   = "Allow"
            Action   = ["timestream:Select", "timestream:DescribeTable"]
            Resource = ["${local.build_arn_prefix}:timestream:${local.build_arn_scope}:database/${local.demo_smoke_test.timestream_database}/table/${local.demo_smoke_test.timestream_table}"]
          }
        ],
        [
          for _ in(contains(role.kinds, "smoke-test") ? [1] : []) : {
            # The RDS secret is encrypted with the demo workspace's own KMS
            # key, which this root does not know; allow decryption only through
            # Secrets Manager.
            Sid    = "SmokeTestSecretKeys"
            Effect = "Allow"
            Action = ["kms:Decrypt"]
            Condition = {
              StringEquals = {
                "kms:ViaService" = "secretsmanager.${data.aws_region.current.name}.amazonaws.com"
              }
            }
            Resource = ["*"]
          }
        ],
        [
          for _ in(contains(role.kinds, "reprocessing") ? [1] : []) : {
            # The request script invokes the mission's processing function.
            Sid    = "InvokeReprocessingLambda"
            Effect = "Allow"
            Action = ["lambda:InvokeFunction"]
            Resource = flatten([
              for mission in role.missions : [
                for prefix in local.mission_repository_prefixes[mission] :
                "${local.build_arn_prefix}:lambda:${local.build_arn_scope}:function:${prefix}${local.mission_name_infixes[mission]}sdc_aws_processing_lambda_function"
              ]
            ])
          }
        ],
        [
          for _ in(contains(role.kinds, "reprocessing") ? [1] : []) : {
            Sid    = "ReadMissionObjects"
            Effect = "Allow"
            Action = [
              "s3:GetObject",
              "s3:ListBucket",
              "s3:ListBucketVersions",
              "s3:ListBucketMultipartUploads",
            ]
            Resource = ["*"]
          }
        ],
        [
          for _ in(contains(role.kinds, "reprocessing") ? [1] : []) : {
            # The read above covers every bucket. This build has no use for
            # Terraform state.
            Sid      = "NoTerraformState"
            Effect   = "Deny"
            Action   = ["s3:*"]
            Resource = [local.terraform_state_bucket_arn, "${local.terraform_state_bucket_arn}/*"]
          }
        ],
      )
    })
  }
}

resource "aws_iam_policy" "codebuild_boundary" {
  for_each = {
    for role_name, role in local.build_roles : role_name => role
    if contains(var.bounded_build_missions, role.group)
  }

  name        = "swxsoc-boundary-${each.key}"
  description = "Permissions boundary for the ${each.key} build role"
  policy      = local.build_role_policies[each.key]

  tags = {
    Environment = "Shared"
    ManagedBy   = "terraform"
    Mission     = each.value.group
    Project     = each.value.group
    Purpose     = "CodeBuild"
    Service     = "shared"
  }

  # A boundary must be taken off its role before the policy can be deleted.
  lifecycle {
    create_before_destroy = true
  }
}
