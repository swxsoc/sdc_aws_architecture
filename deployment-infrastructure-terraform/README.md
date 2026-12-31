# CodeBuild deployment infrastructure

This Terraform root owns the shared image-build, architecture-deployment, and
support CodeBuild fleet. It has a dedicated S3 backend key, uses native S3
lockfiles, and does not share state with either mission infrastructure root.

## Managed projects (57)

The live account had 33 CodeBuild projects; this root adopts every one of them
and adds one new base architecture project, the twelve GDC (gdc)
projects, the five demo mission projects, the demo smoke test, the PADRE
MCP server image project, and the three IMPAX and one REACH dependency
triggers, for 57 managed projects.

| Group | Projects | Count |
| --- | --- | --- |
| Mission base images | `build_<mission>_sdc_aws_base_docker_image` for demo, gdc, hermes, impax, padre, swxsoc_pipeline | 6 |
| Mission architecture | `build_<mission>_sdc_aws_pipeline_architecture` for the same six missions | 6 |
| Mission Lambda images | processing, sorting, and artifact projects for every mission, plus PADRE and GDC concating | 20 |
| MCP server image | `build_<mission>_sdc_aws_mcp_server` | 1 |
| Executor image | `build_aws_sdc_executor_lambda_function` | 1 |
| Alert image | `build_aws_sdc_alert_lambda_function` | 1 |
| Base architecture (new) | `build_swxsoc_sdc_aws_base_architecture` | 1 |
| Dependency rebuild triggers | `trigger_rebuild_gdc_{cape_eea,craft,mosaic,nemisis,spp,tps}`, `trigger_rebuild_hermes_{core,eea,merit,nemisis,spani}`, `trigger_rebuild_impax_{craft,iaxis,ifire}`, `trigger_rebuild_padre_{craft,meddea,sharp}`, `trigger_rebuild_swxsoc`, `trigger_rebuild_swxsoc_reach` | 19 |
| Reprocessing | `padre-reprocessing-requests` | 1 |
| Smoke test | `demo-smoke-test` | 1 |

`aws_codebuild_project.pipeline` holds the 36 image and architecture projects
and `aws_codebuild_project.support` holds the 21 support projects. Every
project gets an explicit `/aws/codebuild/<project>` log group with 90-day
retention and the uniform `Mission`, `Service`, `Environment=Shared`,
`Purpose`, `Project`, and `ManagedBy=terraform` tags.

### Service roles

The 33 live projects already run under 25 IAM roles (the dependency
triggers share one). This root adopts those roles under their existing names
and `/service-role/` path rather than creating replacements. On each adopted
role Terraform manages the trust policy, tags, and one inline policy named
`swxsoc-codebuild-managed` for what the projects under that role need: log
writes, the repository connection, and then what "Build permissions" below
describes. Whatever the role carried before (console-attached
`CodeBuildBasePolicy-*` policies, `AdministratorAccess` on two architecture
roles, hand-written inline policies) is left in place and untouched, so no
build loses a permission on the first apply. Retiring those legacy policies is
a separate change, one role at a time, once builds are verified on the managed
policy.

`build_swxsoc_sdc_aws_base_architecture`, the six `build_gdc_*` projects,
the five `build_demo_*` projects, and `build_padre_sdc_aws_mcp_server` get new
roles, because those projects are new. The `trigger_rebuild_gdc_*`,
`trigger_rebuild_impax_*`, and `trigger_rebuild_swxsoc_reach` triggers are
new as well, but share the existing trigger role like every other trigger.

### Build permissions

`build_permissions.tf` writes each role's managed policy from what its builds
do:

- an image build pushes only to the repositories its buildspec names, and may
  start only the projects its buildspec starts, with the variables it passes
  and without replacing the target's buildspec, source, image or role. A
  buildspec that passes a new variable needs it added to
  `local.downstream_builds` first, or the start is refused;
- a trigger may start its declared base-image targets;
- a reprocessing build may invoke its mission's processing functions and read
  from S3, Terraform state excepted;
- an architecture build of a mission listed in `bounded_build_missions` may do
  what a targeted image deployment does: read what the plan refreshes, update
  that mission's functions, read its secrets and write its state. It cannot
  apply a whole root, so make other changes from a workstation. An architecture
  build of an unlisted mission keeps the Terraform service set.

For a listed mission the managed policy of every role is also its permissions
boundary, so a policy attached outside Terraform cannot add to it.
`bounded_build_missions` defaults to `["demo"]`; `swxsoc` covers the shared
trigger, executor, alert and base architecture roles. Add one mission at a
time, once the image builds and deployments of the previous one have succeeded,
and remove it from the list to roll back.

### Base architecture handoff

Every architecture project clones this repository from the swxsoc GitHub
organization, so all of them use the shared SWxSOC connection even when the
mission's image builds use a mission-specific connection. The iMPAX image
builds and dependency triggers keep the account-level OAuth credential because
the iMPAXSat organization has no CodeConnection. The GDC base image build and triggers use
the Geospace-Dynamics-Constellation connection, which is created in the console and looked up
by name (`gdc_codeconnection_name`, default `swxsoc-connection-gh-gdc`)
so its ARN is not stored in the repository.

`build_swxsoc_sdc_aws_base_architecture` is the only project that applies the
base root. The executor and alert image builds start it with
`LAMBDA_PIPELINE=EXECUTOR` or `LAMBDA_PIPELINE=ALERT` and the immutable `TAG`.
It has no webhook: pull-request validation of this repository already runs
through the mission architecture projects, and the base root must never be
applied from an unreviewed branch. Before this root is applied, the executor
and alert repositories still point at their previous handoff target, so merge
their buildspec pull requests only after this project exists.

### Support projects

The nineteen `trigger_rebuild_*` projects watch a dependency repository and start
the declared mission base-image builds. Their generated buildspec
(`buildspecs/dependency-trigger.yml.tftpl`) classifies the source and maps it
to an environment:

- a release tag rebuilds with `CDK_ENVIRONMENT=PRODUCTION`;
- a push to `main` rebuilds with `CDK_ENVIRONMENT=DEVELOPMENT`;
- a manual start honors an explicit `CDK_ENVIRONMENT` and rejects anything
  other than `DEVELOPMENT`/`PRODUCTION`;
- any other branch or pull request exits without starting downstream builds.

`trigger_rebuild_swxsoc` fans out to all six mission base images, the demo
base image included, so every swxsoc package release is exercised by the demo
pipeline alongside the live missions; each mission trigger only rebuilds its
own base image, and `trigger_rebuild_swxsoc_reach` only the swxsoc_pipeline
base image. A target whose mission is in `local.development_only_missions`
(demo) is always started with `CDK_ENVIRONMENT=DEVELOPMENT`, release tag or
not, because that mission has no production repositories. The role for each
trigger is scoped to `codebuild:StartBuild` on exactly its declared targets.

Support projects allow two concurrent builds, the image and architecture
projects only one. CodeBuild throttles a build that would exceed the limit
instead of queueing it, and a release pushes `main` and the release tag within
seconds of each other; both match the trigger's webhook filters, so a limit of
one drops the second. Image projects keep the limit of one on purpose: two
concurrent builds of the same component would race each other deploying to the
same Lambda function. That means the second trigger's `StartBuild` on an image
project is throttled too, so the trigger buildspec retries each throttled
`StartBuild` every 30 seconds and fails the trigger build if the target never
frees up. The retry deadline is the image projects' 60-minute build timeout
plus 15 minutes, and the trigger projects' own build timeout is 15 minutes
longer than that, so a trigger is never stopped while it is still waiting.
Any other `StartBuild` error, such as a denied call, fails immediately.

`padre-reprocessing-requests` runs `buildspecs/reprocessing.yml.tftpl`, which
prints the build banner and then processes newly added `requests/*.json` files
(excluding `requests/submit/`). Its role can invoke Lambda functions and read
mission S3 objects, and nothing else.

`demo-smoke-test` (`demo_smoke_test.tf`, `buildspecs/demo-smoke-test.yml.tftpl`)
is the demo mission's end-to-end check. It clones this repository and runs
`scripts/demo_smoke_test.py`, which uploads one synthetic
`demo_craft_l0_<time>_v0.0.1.csv` to `dev-demo-swsoc-incoming` and then waits,
bounded, for the sorted copy in `dev-demo-craft`, a higher-level output from
the processing Lambda, the Timestream record, and the Mattermost post, and
deletes what it created. Any missing stage fails the build. The MetaTracker
row check is skipped in CodeBuild (`SMOKE_TEST_ARGS=--skip-rds`) because the
RDS security group admits only the Lambda and Grafana security groups; run the
script by hand from an allowed host to include it. An EventBridge rule starts
the project at 13:00 UTC on weekdays (Monday to Friday, not at the weekend)
through its own `swxsoc-events-demo-smoke-test` role. The
rule is enabled (`enable_demo_smoke_test_schedule` defaults to `true`) now
that `dev-demo` is bootstrapped and the processing image includes
`demo_craft`. Apply with `enable_demo_smoke_test_schedule = false` while
rebuilding `dev-demo` from nothing, since every run fails at the processing
stage until then. The project's role can list, read, write, and delete objects in
the two dev-demo buckets, read the `swxsoc/dev/demo/*` secrets, and query
the dev-demo Timestream table, and nothing else.

No support template writes secret values to the log.

## First apply and import order

Everything is adopted through declarative `import` blocks in `imports.tf`
while `adopt_existing_codebuild_projects=true` (the default):

1. 33 existing projects (`pipeline` and `support`);
2. the 11 existing image webhooks, the swxsoc_pipeline architecture webhook,
   4 existing dependency-trigger webhooks, and the reprocessing webhook. The
   HERMES and PADRE architecture webhooks are created, not imported: their
   GitHub hooks were on the retired `HERMES-SOC/sdc_aws_pipeline_architecture`
   repository, so the first apply replaced them;
3. the 28 `/aws/codebuild/<project>` log groups that already exist. The
   remaining groups are created: the iMPAX architecture project, the new base
   architecture project, the four `trigger_rebuild_hermes_*` projects that
   have never run, the twelve GDC projects, the five demo projects, the demo
   smoke test, the PADRE MCP server image project, and the IMPAX and REACH
   triggers.

Imports also cover the 25 existing service roles. Creates in the same plan
are the new base architecture project and its role, the twelve GDC projects
and their six roles, the five demo projects and their five roles, the demo
smoke test and its role, the PADRE MCP server image project with its role and
image webhook, the IMPAX and REACH triggers, the managed inline policy on
every role, and the webhooks that do not exist yet. In-place updates switch
each project from its stale inline buildspec to `buildspec.yml` on `main`,
enable Docker privileged mode for image builds, tag the roles, and apply tags
and retention to projects and log groups. Projects keep the service role they
have today. A correct plan contains no
deletes and no replacements; do not apply one that does.

```bash
terraform init
terraform plan -out=codebuild.tfplan
terraform show codebuild.tfplan
terraform apply codebuild.tfplan
```

Do not apply this root until the associated base-image, Lambda-image, and
architecture buildspec pull requests are merged. Applying is a manual,
reviewed step; nothing in this repository or its CI applies this root
automatically.

After the first successful apply, leave
`adopt_existing_codebuild_projects=true`; Terraform records the imports in
state and future plans are ordinary drift checks.

## Add a mission

Add one entry to `local.missions` in `codebuild.tf` with:

- the mission key used by its Terraform workspaces and project names;
- the mission base-image repository URL;
- the enabled Lambda components.

Terraform generates the base-image, architecture, and component projects along
with one tagged log group per project and a managed policy on their roles.
Each project's CodeConnection comes from the GitHub organization that owns its
repository, through `local.github_org_connections`. If the mission's base-image
repository is in a new organization, add that organization and its connection
there; an organization with no entry uses the account-level GitHub credential.
Add each new project to `local.existing_service_roles` if it should adopt a
role that already exists, or to `local.new_service_roles` to create one. Add
each new project and trigger to `local.new_codebuild_projects` so the adoption
imports skip it; GDC is the worked example of a mission created entirely by
this root, and demo is the smallest one (no concating, no instrument
triggers). Add a `local.dependency_trigger_projects` entry for each dependency
repository that should rebuild the mission base image, with an empty
`connection_arn` when its organization has no CodeConnection, and add the base
image to the `trigger_rebuild_swxsoc` targets.

Image projects build on `main`, release tags, and pull requests. The repository
buildspec skips deployment for pull requests. The image projects of a
development-only mission (demo) have no release-tag filter group; see below.

### MCP server images

A mission's MCP server is built from a repository of its own: the mission's
fork of `NASA-MCP-Server`, or a repository compatible with it, in the
mission's GitHub organization. No MCP server repository is shared between
missions, unlike the Lambda repositories. A mission that has one names it in
an `mcp_server` entry of its `local.missions` entry (`repository_url` and
`default_branch`), which creates `build_<mission>_sdc_aws_mcp_server` on the
CodeConnection of the organization that owns the repository. The new project
must also be listed in `local.new_service_roles` and
`local.new_codebuild_projects`. A mission without the entry gets no MCP image
project.

PADRE is the only mission with one today: `build_padre_sdc_aws_mcp_server`
builds from `PADRESat/NASA-MCP-Server`. That repository's default branch is
`master`, so the project's source version and its push and pull-request
webhook filters use `master`, while every other project stays on `main`. Only a release tag deploys: the repository's buildspec pushes the
image and starts `build_padre_sdc_aws_pipeline_architecture` with
`CDK_ENVIRONMENT=PRODUCTION` and `LAMBDA_PIPELINE=MCP`. A push to `master` or a
pull request builds the image to validate it and stops there, because the
server has no development function. The project is new, so it has a role of
its own (`swxsoc-codebuild-padre-mcp-server`) and is created, not imported.

An MCP image project carries one environment variable more than the others:
`MCP_ENABLED_TOOLS`, the comma-joined `mcp_image_enabled_tools` variable. The
variable is one list for every mission's MCP image; split it by mission when a
second mission needs a different list. The
repository's buildspec installs only those tools' dependencies in the image,
so the list must contain every tool in the pipeline root's
`mcp_server_enabled_tools`, and a change needs a new release tag to reach an
image.

Like every image project it runs one build at a time, and here the `master`
build deploys nothing, so a release tag pushed while that build is running is
dropped for no gain. Wait for the `master` build before tagging; a missed tag
is rebuilt by starting the project with source version `refs/tags/<tag>`.

Until its mission is listed in `bounded_build_missions`, an architecture role's
managed policy carries what the MCP server's front door needs on top of the
Terraform service set: `apigateway:*` for its HTTP
API, and, for an optional custom domain, the ACM read calls and the Route 53
record calls. Certificates and hosted zones themselves are not managed here.

### The demo mission

`demo` is the lightweight end-to-end test mission. Its five projects
(`build_demo_sdc_aws_base_docker_image`, `build_demo_sdc_aws_pipeline_architecture`,
and the processing, sorting, and artifact image projects) are generated from
the same `local.missions` entry as any other mission, so a change to the
shared buildspecs, the Lambda repositories, or this root can be tried on demo
before it reaches a live mission. Demo has no base image repository of its
own: `build_demo_sdc_aws_base_docker_image` builds
`swxsoc/swxsoc_pipeline_sdc_aws_base_docker_image` with `MISSION_NAME=demo`,
sharing that repository the way every mission's Lambda projects share the
Lambda repositories, and publishes the result to demo's own
`dev-demo-swsoc-docker-lambda-base` public ECR. Three companion changes outside
this repository are needed before the demo images can build: that base
repository's buildspec must derive the image name and the Lambda projects it
starts from `MISSION_NAME` (defaulting to `swxsoc_pipeline`, as the Lambda
buildspecs already do); `swxsoc/sdc_aws_processing_lambda` needs a
`lambda_function/demo-requirements.txt`, which its buildspec selects for
`MISSION_NAME=demo` and refuses to build without (sorting and artifacts use
one shared `requirements.txt`; merged on 2026-11-09); and the swxsoc package's
`demo` mission entry must list `craft` with `instrument_package: demo_craft`
and a `csv` file extension, since the Lambda images install swxsoc from
`main` at build time. The base buildspec change must be merged
before this root is applied with the demo projects in it: until then
`build_demo_sdc_aws_base_docker_image` ignores `MISSION_NAME`, publishes to
the live `dev-swxsoc-pipeline-docker-lambda-base` repository, and starts the
`build_swxsoc_pipeline_*` Lambda builds, and its webhook would do so on the
next push to that repository's `main`.

Demo has a `dev-demo` workspace and no `prod-demo`, so `demo` is listed in
`local.development_only_missions`. A release tag anywhere would otherwise
start production demo builds against ECR repositories that do not exist: the
Lambda repositories are shared, so a live mission's release tag reaches every
mission's Lambda project, and a swxsoc release tag makes
`trigger_rebuild_swxsoc` request `PRODUCTION`. For a development-only mission
the image webhooks therefore carry only the `main` and pull-request filter
groups, and the dependency trigger starts its base image for `DEVELOPMENT`.
Architecture projects accept pull-request validation webhooks only; image
projects invoke them explicitly with the mission, environment, component, and
immutable image tag.

The `demo-smoke-test` support project (see "Support projects") is what turns
demo from configuration into evidence: because `trigger_rebuild_swxsoc`
rebuilds and redeploys the demo images on every swxsoc release, a scheduled
smoke run exercises each release through sorting, processing, and artifacts
before a live mission's release tag does.

## Pipeline status dashboard

`status_dashboard.tf` adds the account-wide `swxsoc-pipeline-status`
dashboard when `enable_pipeline_status_dashboard = true`. This root hosts it
because it is the only root without per-environment workspaces, and one
dashboard covers both environments: a Production widget above a Development
widget, each a CloudWatch custom widget rendered by the
`swxsoc-pipeline-status-widget` Lambda in `lambda/status_widget`.

The widget derives the status from the `<env><mission-slug>-pipeline-*`
alarms, and adds one "Last 24 h: N files arrived · N checked · N missing
records · N failed processing" line per mission from the reconciliation run's
`SWxSOC/Pipeline/<env>-<mission-slug>` metrics (one `GetMetricData` call per
environment; the page renders without the line when they are absent). The
Lambda's role may only `cloudwatch:DescribeAlarms`,
`cloudwatch:DescribeAlarmHistory` and `cloudwatch:GetMetricData`, none of
which is resource-scoped. Because a custom widget is invoked with the
viewer's own credentials, the root also creates the
`swxsoc-pipeline-status-viewer` IAM policy (`cloudwatch:GetDashboard` on the
dashboard plus `lambda:InvokeFunction` on the widget); attach it to the
console role or group that should see the page. The outputs
`pipeline_status_dashboard_url` and `pipeline_status_viewer_policy_arn` give
the link and the policy ARN. Unit tests: `make lambda-test` from the
repository root; sample pages: `python lambda/status_widget/preview.py <dir>`.
