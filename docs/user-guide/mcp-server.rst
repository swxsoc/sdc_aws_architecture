.. _mcp-server:

MCP Server
==========
A mission can ask for its MCP server, the service that lets an LLM client query
one of the mission's databases. It runs as one container-image Lambda function
behind an API Gateway HTTP API. The image is built from the server's own
repository and carries the AWS Lambda Web Adapter, so the same server that runs
on-premises under Docker Compose runs in the function unchanged.

Each mission has its own server repository. The server is the generic
``NASA-MCP-Server`` framework, and a mission runs its own fork of it, or a
repository compatible with it, in its own GitHub organization: that is where
the mission's tools, guidelines and releases live. No server repository is
shared between missions, unlike the Lambda repositories. PADRE's is
``PADRESat/NASA-MCP-Server``, and this page uses PADRE's names throughout;
see :ref:`mcp-server-another-mission` for what another mission changes.

The function reads one database as a read-only role: the time-series database,
unless ``mcp_server_data_source`` names another
(:ref:`mcp-server-data-source`). It keeps the bearer tokens and browser
sessions it issues in a second database on the time-series instance. Nothing
is kept in the function's memory, so any number of copies of it can answer.

Turning it on
-------------
Set these in the mission's ``.tfvars`` file:

.. code-block:: terraform

   enable_timeseries_database      = true
   enable_mcp_server               = true
   mcp_function_private_ecr_name   = "<mission>_sdc_aws_mcp_server"
   mcp_server_oauth_allowed_groups = ["<github-org>"]

   # Once an image exists and the OAuth secret is filled:
   enable_mcp_lambda = true

There are two flags because the function cannot be created before its image
exists, and the OAuth app cannot be registered before the server's address
exists. ``enable_mcp_server`` creates everything that needs neither.
``enable_mcp_lambda`` adds the function and routes the API to it, and needs
``mcp_image_tag``, an image tag other than ``latest``.

All of it is created in the mission's ``prod-*`` workspace only, and only
alongside the time-series database. A development workspace ignores both
flags, so there is no development copy.

.. _mcp-server-another-mission:

Turning it on for another mission
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~
PADRE is the first mission with an MCP server. Another mission needs four
things of its own, and then follows the same playbook with its own names in
place of ``padre`` and ``PADRESat``:

1. **Its own server repository.** A fork of ``NASA-MCP-Server`` in the
   mission's GitHub organization, or a repository compatible with it. To be
   compatible it must have, at its root, the ``buildspec.yml`` release flow
   (a git tag builds the image, pushes it to
   ``<mission>_sdc_aws_mcp_server`` and starts
   ``build_<mission>_sdc_aws_pipeline_architecture`` with
   ``LAMBDA_PIPELINE=MCP``), a ``Dockerfile`` that includes the Lambda Web
   Adapter, the server switches the function sets
   (``MCP_STATELESS_HTTP``, ``SESSION_BACKEND``, ``ACCEPT_PROVIDER_TOKENS``,
   ``TOKEN_TTL_DAYS_MAX``) and ``auth/bearer_tokens.sql`` with the
   ``nasa_mcp.browser_sessions`` table. A fork of ``PADRESat/NASA-MCP-Server``
   taken after its Lambda support was merged has all of these.
2. **An image project that points at that repository.** In
   ``deployment-infrastructure-terraform/codebuild.tf``, add an ``mcp_server``
   entry to the mission in ``local.missions`` with the repository's URL and
   default branch, and add ``build_<mission>_sdc_aws_mcp_server`` to
   ``local.new_service_roles`` and ``local.new_codebuild_projects``, as PADRE's
   is. The project uses the CodeConnection of the organization that owns the
   repository, so that organization's connection must be able to see it.
3. **The settings above in the mission's** ``.tfvars`` **file**, with the
   mission's time-series database enabled and its own GitHub organization in
   ``mcp_server_oauth_allowed_groups``.
4. **Its own GitHub OAuth app**, registered in the mission's organization
   against the mission's own callback URL.

Nothing is shared between two missions' servers: each has its own function,
API, secrets, token database, OAuth app and image repository.

What Terraform creates
----------------------
For ``prod-padre`` the names are as follows. With ``enable_mcp_server``:

- **ECR repository** ``padre_sdc_aws_mcp_server``, keeping the newest 15
  images.
- **HTTP API** ``prod-padre-mcp-server`` with a ``$default`` stage, so the
  server's paths are not prefixed. Requests are throttled
  (``mcp_server_throttling_rate_limit`` and
  ``mcp_server_throttling_burst_limit``) and logged to
  ``/aws/vendedlogs/apigateway/prod-padre-mcp-server``. Until the function
  exists the API has no routes and answers 404.
- **Security group** for the function, which admits nothing and allows
  outbound traffic on two ports only: 443, for the OAuth provider, and 5432,
  for the database. The time-series database's security group admits this
  group on 5432. It is not the shared Lambda security group, so the function
  cannot reach the production MetaTracker database. A development MetaTracker
  database admits it only while the server is pointed there
  (:ref:`mcp-server-data-source`).
- **Secret** ``swxsoc/prod/padre/mcp/service``: generated values for the
  ``token_manager`` database password and the session signing key.
- **Secret** ``swxsoc/prod/padre/mcp/oauth``: created empty. Holds the OAuth
  app's ``client_id`` and ``client_secret``.

With ``enable_mcp_lambda`` as well:

- **Function** ``padre_sdc_aws_mcp_server_function``: 1024 MB, a 30 second
  timeout, at most 10 copies running at once
  (``mcp_server_reserved_concurrency``), in the Lambda subnets
  (``lambda_vpc_subnet_ids``) under the security group above. The function
  needs ``enable_lambda_vpc``, because the database admits it only from inside
  the VPC. No copy is kept warm, so it costs nothing while nobody uses it.
- **IAM role** ``padre_mcp_server_role``, which may write the function's log
  and manage its network interfaces, and nothing else.
- **Log group** ``/aws/lambda/padre_sdc_aws_mcp_server_function``.
- **Routes** ``ANY /mcp`` and ``ANY /mcp/{proxy+}`` to the function. No other
  path is forwarded.

With ``mcp_server_hostname`` and ``mcp_server_certificate_arn``, a **custom
domain** mapped to the API, and with ``mcp_server_route53_zone_id`` its
**Route 53 alias record**.

The outputs ``mcp_server_url`` and ``mcp_server_oauth_callback_url`` give the
address MCP clients use and the callback to register. The image itself is
built by the ``build_padre_sdc_aws_mcp_server`` CodeBuild project, which the
deployment root creates.

Who can reach what
------------------
- **Clients to the API.** The HTTP API is on the public internet. Anyone can
  open a connection to it, from any address, over TLS 1.2 or later. Only
  ``/mcp`` and paths under it reach the function; every other path gets the
  API's own 404.
- **What answers without credentials.** Only the paths under ``/mcp/auth/``:
  ``login``, ``callback``, ``logout``, ``status`` and ``token``. ``status``
  says whether the caller's cookie is a live session, and ``token`` sends a
  browser without a session to the sign-in. Every other path under ``/mcp``
  needs a bearer token the server minted and answers 401 without one.
- **Clients that work.** Any MCP client that can send a fixed
  ``Authorization: Bearer`` header over streamable HTTP, such as Claude Code.
  A browser is needed once, to sign in and mint the token. A hosted connector
  that expects the MCP OAuth flow and cannot be given a header has no way to
  authenticate: the server issues tokens from its token page and does not
  implement that flow.
- **The API to the function.** API Gateway invokes the function through the
  Lambda service. The function's resource policy admits this API and nothing
  else, and nothing inside the VPC can connect to the function.
- **The function to the database.** From the Lambda subnets to the
  time-series instance on 5432, admitted by security group. The function
  holds two database roles: ``mcp_readonly`` for the database it reads and
  ``token_manager`` for the token database. ``mcp_readonly`` cannot connect to
  the token database. With ``mcp_server_data_source = "dev-metatracker"`` the
  function also connects to the development MetaTracker instance on 5432,
  admitted the same way, and reads nothing on the time-series instance.
- **The function to GitHub.** Sign-in calls ``github.com`` and
  ``api.github.com`` on 443 through the account's NAT gateway. Nothing else
  leaves the VPC.

Restricting who can connect
~~~~~~~~~~~~~~~~~~~~~~~~~~~
Nothing here limits the API by source address, and an HTTP API offers no
direct way to: it has no resource policy and cannot carry a WAF web ACL. The
options, none of which this repository builds, are:

- A **Lambda authorizer** on the two routes that compares
  ``$context.identity.sourceIp`` with an allowlist. It stays inside an HTTP
  API and costs one more small invocation for each uncached request.
- A **REST API** in place of the HTTP API. A REST API takes a resource policy
  with ``aws:SourceIp`` conditions and a WAF web ACL. It costs more per
  request and is a different set of Terraform resources.
- **CloudFront with WAF** in front of the API. The API's own endpoint stays
  public unless an authorizer also checks a header only CloudFront sends, so
  this is the largest of the three.

An address allowlist also shuts out any MCP client that runs in a vendor's
cloud and not on the user's machine, because its requests arrive from the
vendor's addresses. Claude Code connects from the machine it runs on.

Deployment playbook
-------------------
The steps are in the order that works. Each one says who does it and where,
the command, what success looks like and what to do when it fails. Commands
assume ``us-east-1`` as the default region, and the two repositories checked
out side by side: this one (``sdc_aws_architecture``) and the mission's
server repository (for PADRE, ``NASA-MCP-Server`` in the ``PADRESat``
organization, whose default branch is ``master``). The playbook is written
with PADRE's names; another mission substitutes its own (see
:ref:`mcp-server-another-mission`).

Three people or roles are named:

- the **operator**, with AWS credentials for the account, Terraform 1.14.x,
  ``aws``, ``jq``, ``psql``, ``git`` and ``curl``, and an address in the
  operator prefix list (``swxsoc-rds-operator-access``);
- an **owner of the GitHub organization** (``PADRESat``), for the OAuth app;
- a **maintainer** of each repository, to merge pull requests and push a tag.

Nothing in this repository applies a Terraform root on a merge. The
architecture CodeBuild project's webhook validates pull requests only, so
every apply below is run by hand from a checkout of ``main``.

Step 0: Prerequisites and one-time checks
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~
Done by the operator. Everything here only reads, except the role script in
item 3, which is safe to run again.

1. **AWS login.**

   .. code-block:: bash

      aws sts get-caller-identity --query '[Account,Arn]' --output text

   Success: the SWxSOC account and your role. If it fails with an expired
   token, sign in again before anything else.

   Terraform does not read the session that ``aws login`` creates. If
   ``terraform init`` or a ``make tf-*`` target then fails with "No valid
   credential sources found", export the session into the shell first:

   .. code-block:: bash

      eval "$(aws configure export-credentials --format env)"

2. **The time-series database exists.**

   .. code-block:: bash

      aws rds describe-db-instances \
        --db-instance-identifier prod-padre-timeseries-db \
        --query 'DBInstances[0].[DBInstanceStatus,DBName]' --output text

   Success: ``available  padre_timeseries``. If the instance is not found,
   apply :ref:`timeseries-database` first; ``enable_mcp_server`` is refused
   without it.

3. **The read-only role's secret is present, and the role exists.**

   .. code-block:: bash

      aws secretsmanager describe-secret \
        --secret-id swxsoc/prod/padre/timeseries/mcp-readonly --query Name

   Success: the secret's name. The secret only stores the password; the role
   itself is created by a script, which is safe to run again when in doubt.
   From the root of this repository:

   .. code-block:: bash

      scripts/create_timeseries_readonly_role.sh padre

   Success: ``Role mcp_readonly is ready on padre_timeseries at <host>.`` A
   command that hangs and then times out means your address is not in the
   operator prefix list. That happens again whenever your address
   changes, so check before each session that connects to the database. Check both:

   .. code-block:: bash

      curl -s https://checkip.amazonaws.com
      aws ec2 get-managed-prefix-list-entries --prefix-list-id "$(
        aws ec2 describe-managed-prefix-lists \
          --filters Name=prefix-list-name,Values=swxsoc-rds-operator-access \
          --query 'PrefixLists[0].PrefixListId' --output text)" \
        --query 'Entries[].Cidr' --output text

4. **The Lambda subnets route to the internet through a NAT gateway.** The
   subnets are the default of ``lambda_vpc_subnet_ids`` in
   ``pipeline-infrastructure-terraform/variables.tf``. Put the two IDs in
   place of the placeholders:

   .. code-block:: bash

      aws ec2 describe-route-tables \
        --filters Name=association.subnet-id,Values=<subnet-1>,<subnet-2> \
        --query 'RouteTables[].{table:RouteTableId,subnets:Associations[].SubnetId,default:Routes[?DestinationCidrBlock==`0.0.0.0/0`]|[0]}'

   Success: every subnet appears under a table whose ``default`` route has a
   ``NatGatewayId`` that starts with ``nat-`` and ``State`` ``active``. A
   ``GatewayId`` that starts with ``igw-`` is not enough: a function has no
   public address, so it cannot use an internet gateway. A subnet missing
   from the output uses the VPC's main route table; list that one with
   ``--filters Name=vpc-id,Values=<vpc-id> Name=association.main,Values=true``.
   Then confirm the gateway is up:

   .. code-block:: bash

      aws ec2 describe-nat-gateways --nat-gateway-ids <nat-id> \
        --query 'NatGateways[].State' --output text

   Success: ``available``. Without the route, the server still answers
   queries but nobody can sign in, so nobody can mint a token. Fix the route
   before going on; Terraform does not manage it.

5. **The account has room for the reserved concurrency.**

   .. code-block:: bash

      aws lambda get-account-settings \
        --query 'AccountLimit.[ConcurrentExecutions,UnreservedConcurrentExecutions]' \
        --output text

   Success: the second number is at least 110. The function reserves 10
   (``mcp_server_reserved_concurrency``) and Lambda refuses a reservation that
   leaves the account fewer than 100 unreserved. If it is short, either ask
   for a higher "Concurrent executions" quota for Lambda in Service Quotas, or
   set a smaller ``mcp_server_reserved_concurrency`` in ``padre.tfvars``, or
   set it to ``-1``. ``-1`` reserves nothing and also removes the cap on how
   many copies run, so the throttling limits alone bound the cost.

6. **The PADRE CodeConnection can see the server repository.**

   .. code-block:: bash

      aws codeconnections list-connections \
        --query 'Connections[].[ConnectionName,ConnectionStatus,ProviderType]' \
        --output table

   Success: the PADRE connection is ``AVAILABLE``. An older AWS CLI calls
   the command ``aws codestar-connections list-connections``. Whether it covers this one
   repository is set on GitHub: in the ``PADRESat`` organization's settings,
   under GitHub Apps, the AWS connector's repository access must be all
   repositories or include ``NASA-MCP-Server``. If it does not, step 2 fails
   while creating the webhook.

7. **The first, abandoned design was never applied.** An earlier commit on
   the same branch put the server on an EC2 instance behind a load balancer.
   It was not meant to be applied, but check the state all the same:

   .. code-block:: bash

      cd pipeline-infrastructure-terraform
      terraform init -reconfigure -input=false
      terraform workspace select prod-padre
      terraform state list | grep -i mcp

   Success: no output. If it lists ``aws_instance.mcp_server[0]``,
   ``aws_lb.mcp_server[0]`` or ``aws_ssm_document.mcp_server_deploy[0]``, that
   design is live, and the next apply would destroy the instance, the load
   balancer with its listener and target group, the SSM document, the
   instance profile and the deploy-key secret, and replace the security group
   and the IAM role that share an address with the new design. Stop and
   review that plan with the team before applying anything.

Step 1: Merge the two pull requests
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~
Done by a maintainer of each repository, in this order:

1. The server repository's pull request, into ``master``.
2. This repository's pull request, into ``main``.

The server goes first so that, when step 2 creates the image project and its
webhook, ``master`` already holds the ``buildspec.yml`` the project runs, the
Dockerfile with the Lambda Web Adapter, and the ``auth/bearer_tokens.sql``
that creates ``nasa_mcp.browser_sessions``. Merging it starts nothing,
because no CodeBuild project watches that repository yet.

This repository has to be on ``main`` before step 2 for two reasons. The
applies below are run from ``main``. And an image build starts the
architecture project on ``main``, whose ``buildspec.yml`` must know
``LAMBDA_PIPELINE=MCP``; the one before this change rejects it.

Success: both pull requests show as merged, and ``padre.tfvars`` on ``main``
has ``enable_mcp_server = true`` and ``enable_mcp_lambda = false``.

Step 2: Apply the deployment root
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~
Done by the operator, from the root of this repository on an up-to-date
``main``. The deployment root has one state and the ``default`` workspace.

.. code-block:: bash

   git checkout main && git pull
   make tf-plan-deployment

Read the plan. It should add, and add nothing else:

- ``aws_codebuild_project.pipeline["build_padre_sdc_aws_mcp_server"]``;
- its role ``swxsoc-codebuild-padre-mcp-server`` and that role's inline
  policy;
- its log group ``/aws/codebuild/build_padre_sdc_aws_mcp_server``;
- ``aws_codebuild_webhook.image["build_padre_sdc_aws_mcp_server"]``.

It should also change in place the managed inline policy of the architecture
roles, which gain ``apigateway:*``, two ACM read actions and four Route 53
record actions. Anything destroyed or replaced, or any other change, is not
part of this work: stop and find out where it comes from. Then:

.. code-block:: bash

   make tf-apply-deployment

The target plans again and asks for ``yes``.

Success: ``Apply complete!``, and the project exists:

.. code-block:: bash

   aws codebuild batch-get-projects --names build_padre_sdc_aws_mcp_server \
     --query 'projects[0].[name,sourceVersion,source.location]' --output text

which prints the project name, ``master`` and the repository URL.

If the webhook fails to create with an error about the repository or the
connection, the PADRE CodeConnection cannot see the repository; fix its
repository access on GitHub (step 0) and apply again.

From now on a push to the server's ``master`` or a pull request against it
starts a build that only checks the image builds.

Step 3: Apply ``prod-padre`` with ``enable_mcp_server``
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~
Done by the operator, in ``pipeline-infrastructure-terraform`` on ``main``.

A hand apply of a production workspace has to name the image tag of every
Lambda that is already deployed, or the plan is refused. Read them from the
live functions so that the plan leaves those functions alone:

.. code-block:: bash

   cd pipeline-infrastructure-terraform
   terraform init -reconfigure -input=false
   terraform workspace select prod-padre

   deployed_tag() {
     aws lambda get-function --function-name "$1" \
       --query Code.ImageUri --output text | sed 's/.*://'
   }
   PF=$(deployed_tag padre_sdc_aws_processing_lambda_function)
   SF=$(deployed_tag padre_sdc_aws_sorting_lambda_function)
   AF=$(deployed_tag padre_sdc_aws_artifacts_lambda_function)
   CF=$(deployed_tag padre_sdc_aws_concating_lambda_function)
   echo "$PF $SF $AF $CF"

Success: four tags, none of them ``latest`` or empty. Then plan to a file,
read it, and apply that file:

.. code-block:: bash

   terraform plan -input=false -var-file=padre.tfvars \
     -var pf_image_tag="$PF" -var sf_image_tag="$SF" \
     -var af_image_tag="$AF" -var cf_image_tag="$CF" \
     -out=/tmp/prod-padre-mcp.tfplan
   terraform apply /tmp/prod-padre-mcp.tfplan

The plan should add 11 resources: the ECR repository and its lifecycle
policy, the function's security group, two generated passwords, the two
secrets and one secret version, the HTTP API, its stage and its access log
group. It should change one in place: the time-series database's security
group, which gains the rule that admits the function. Any other change is
drift in the workspace that was already pending; decide about it before
applying.

Success: ``Apply complete!``. Read the outputs:

.. code-block:: bash

   terraform output mcp_server_url
   terraform output mcp_server_oauth_callback_url
   terraform output mcp_server_ecr_repository_url

``mcp_server_url`` is ``https://<api-id>.execute-api.us-east-1.amazonaws.com/mcp``
and the callback is that address followed by ``/auth/callback``. The API has
no routes yet, so this is expected:

.. code-block:: bash

   curl -s -o /dev/null -w '%{http_code}\n' "$(terraform output -raw mcp_server_url)/auth/status"

Success: ``404``.

The same apply can be run by CodeBuild, without a plan to read first, by
starting ``build_padre_sdc_aws_pipeline_architecture`` on ``main`` with
``CDK_ENVIRONMENT=PRODUCTION``. It applies with the newest tag in each ECR
repository and approves its own plan, so prefer the hand apply for a change
that creates resources.

Step 4: Register the GitHub OAuth app and store its credentials
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~
Done by an owner of the ``PADRESat`` GitHub organization, then the operator.

1. On GitHub, open the organization's **Settings**, then **Developer
   settings**, **OAuth Apps**, **New OAuth App**. Creating the app under the
   organization, not under a personal account, means it does not leave with
   the person who made it.

   - **Application name**: for example ``PADRE MCP Server``. Users see it on
     the consent page.
   - **Homepage URL**: the ``mcp_server_url`` output followed by
     ``/auth/token``.
   - **Authorization callback URL**: the ``mcp_server_oauth_callback_url``
     output, exactly. GitHub refuses a sign-in whose callback differs.
   - Leave **Enable Device Flow** off.

2. Choose **Register application**, note the **Client ID**, then choose
   **Generate a new client secret** and copy it. GitHub shows it once.

3. Nothing is set on the app about scopes: the server asks for them at
   sign-in. It asks for ``read:user``, to read the user's login and name, and
   ``read:org``, so that GitHub lists the organizations the user belongs to,
   private memberships included. The server admits a user when one of those
   organization logins equals an entry of ``mcp_server_oauth_allowed_groups``.
   The comparison is exact and case sensitive: ``PADRESat``, not
   ``padresat``.

4. If the organization restricts third-party application access (**Settings**,
   **Third-party Access**, **OAuth app policy**), GitHub hides the
   organization from an app that has not been approved, and every member is
   then refused. An app the organization owns is normally approved from the
   start; check that it is listed as approved there. Each member is also
   offered the organization under **Organization access** on the consent
   page the first time they sign in.

5. The operator stores the two values. Typed this way, the secret does not
   reach the shell history or a command line:

   .. code-block:: bash

      printf 'Client ID: ';     read -r  OAUTH_ID
      printf 'Client secret: '; read -rs OAUTH_SECRET; echo
      SECRET_FILE=$(umask 077 && mktemp)
      jq -n --arg id "$OAUTH_ID" --arg secret "$OAUTH_SECRET" \
        '{client_id: $id, client_secret: $secret}' > "$SECRET_FILE"
      aws secretsmanager put-secret-value \
        --secret-id swxsoc/prod/padre/mcp/oauth \
        --secret-string "file://$SECRET_FILE"
      rm -f "$SECRET_FILE"; unset OAUTH_ID OAUTH_SECRET SECRET_FILE

   The value is the JSON object ``{"client_id": "...", "client_secret":
   "..."}``, with exactly those two keys.

   Success: the command prints a ``VersionId``, and this shows the two keys
   with the length of each value and not the values:

   .. code-block:: bash

      aws secretsmanager get-secret-value \
        --secret-id swxsoc/prod/padre/mcp/oauth \
        --query SecretString --output text | jq 'map_values(length)'

   If either key is missing or empty, the plan in step 7 stops with "The MCP
   server OAuth secret JSON must contain non-empty string keys named client_id
   and client_secret."

Step 5: Create the token store
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~
Done by the operator, from an address in the operator prefix list, with the
server repository checked out at the commit that will be released in step 6.

.. code-block:: bash

   git -C ../NASA-MCP-Server checkout master
   git -C ../NASA-MCP-Server pull
   scripts/create_mcp_token_store.sh padre ../NASA-MCP-Server

Run it from the root of this repository. The script reads the owner secret
and the service secret, creates the ``padre_mcp`` database, closes it to
every role but its own, and runs the server's ``auth/bearer_tokens.sql`` in
it, which creates the ``token_manager`` role and its tables, and limits that
role to 40 connections.

Success: ``Role token_manager and its schema are ready on padre_mcp at
<host>.``

If it fails:

- It hangs, then times out: your address is not in the operator prefix list
  (the check is in step 0).
- A ``ResourceNotFoundException`` for ``swxsoc/prod/padre/mcp/service``, or
  ``Secret swxsoc/prod/padre/mcp/service has no token_db_password``: step 3
  has not been applied.
- ``has no nasa_mcp.browser_sessions table``: the checkout is older than the
  server version that runs in a function.

It is safe to run again, and running it again is how a changed password or a
newer schema file reaches the database. Run it again before deploying a tag
that changes ``auth/bearer_tokens.sql``: a function started against a store
without the table it expects fails at startup.

Step 6: Build the first image
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~
Done by a maintainer of the server repository, then watched by the operator.

1. Make sure no build of the image project is running. The project runs one
   build at a time and CodeBuild drops a second one without a trace:

   .. code-block:: bash

      aws codebuild batch-get-builds --ids "$(
        aws codebuild list-builds-for-project \
          --project-name build_padre_sdc_aws_mcp_server \
          --query 'ids[0]' --output text)" \
        --query 'builds[0].[buildStatus,sourceVersion]' --output text

   Success: a status other than ``IN_PROGRESS``. An error about an invalid
   build ID means the project has never built, which is also fine.

2. Tag ``master`` and push the tag alone:

   .. code-block:: bash

      git checkout master && git pull
      git tag v1.0.0
      git push origin v1.0.0

   The tag becomes the image tag, so it must be 1 to 128 characters of
   letters, digits, ``_``, ``.`` and ``-``, must not start with ``.`` or
   ``-``, and must not be ``latest``. A tag with a ``/`` in it fails the
   build.

3. Watch the build:

   .. code-block:: bash

      aws logs tail /aws/codebuild/build_padre_sdc_aws_mcp_server --follow

   Success, in this order: a banner with ``Environment : PRODUCTION``,
   ``Building <registry>/padre_sdc_aws_mcp_server:v1.0.0 with
   ENABLED_TOOLS=execute_sql,make_plot,mission_assistant``, and ``Started
   build_padre_sdc_aws_pipeline_architecture:<id>``.

4. Confirm the image is in the repository:

   .. code-block:: bash

      aws ecr describe-images --repository-name padre_sdc_aws_mcp_server \
        --query 'imageDetails[].imageTags' --output text

   Success: ``latest`` and ``v1.0.0``.

5. The architecture build that the image build started ends cleanly without
   deploying. Its log
   (``aws logs tail /aws/codebuild/build_padre_sdc_aws_pipeline_architecture``)
   says ``The MCP server function is not enabled in prod-padre``. That is
   expected on the first tag: an image deployment plans the function alone
   and refuses to touch anything else, so it cannot create the function's
   role, log group and routes. Step 7 creates them.

If no build starts within a minute of the push, the tag was dropped or the
webhook did not fire. Start it by hand:

.. code-block:: bash

   aws codebuild start-build --project-name build_padre_sdc_aws_mcp_server \
     --source-version refs/tags/v1.0.0

Step 7: Create the function
~~~~~~~~~~~~~~~~~~~~~~~~~~~
Done by a maintainer of this repository, then the operator.

1. Open a pull request that sets ``enable_mcp_lambda = true`` in
   ``pipeline-infrastructure-terraform/padre.tfvars`` and merge it to
   ``main``. The merge matters: a release-tag deployment always runs from the
   current ``main`` commit and reads the flag from its ``.tfvars`` file. Until
   the flag is true on ``main``, every tag build reports that the function is
   not enabled and deploys nothing, and a later apply from ``main`` would plan
   to remove the function.

2. Apply from ``main`` with the tag from step 6. ``PF``, ``SF``, ``AF`` and
   ``CF`` are set as in step 3:

   .. code-block:: bash

      git checkout main && git pull
      cd pipeline-infrastructure-terraform
      terraform init -reconfigure -input=false
      terraform workspace select prod-padre
      terraform plan -input=false -var-file=padre.tfvars \
        -var pf_image_tag="$PF" -var sf_image_tag="$SF" \
        -var af_image_tag="$AF" -var cf_image_tag="$CF" \
        -var mcp_image_tag=v1.0.0 \
        -out=/tmp/prod-padre-mcp.tfplan
      terraform apply /tmp/prod-padre-mcp.tfplan

   The plan should add 8 resources: the function, its role and role policy,
   its log group, the API integration, the two routes and the permission
   that lets the API invoke the function.

   When CodeBuild runs a full apply of the workspace instead, it takes
   ``mcp_image_tag`` from the ECR repository: the most recently pushed tag
   other than ``latest``.

Success: ``Apply complete!``, the outputs are unchanged, and the function is
ready:

.. code-block:: bash

   aws lambda get-function --function-name padre_sdc_aws_mcp_server_function \
     --query 'Configuration.[State,LastUpdateStatus]' --output text

which prints ``Active  Successful``, a minute or two after the apply.

If it fails:

- The OAuth secret message from step 4: fill the secret and plan again.
- ``An immutable mcp_image_tag is required``: pass ``-var mcp_image_tag``.
- Lambda says the source image does not exist: the tag is not in the ECR
  repository; go back to step 6.
- Lambda says the reservation would take unreserved concurrency under its
  minimum: see the concurrency check in step 0.

Step 8: Smoke test
~~~~~~~~~~~~~~~~~~
Done by the operator.

1. **The server is up.**

   .. code-block:: bash

      URL=$(terraform output -raw mcp_server_url)
      curl -s -w '\n%{http_code} in %{time_total}s\n' "$URL/auth/status"

   Success: ``{"authenticated":false}`` and ``200``. The first request after
   a deployment or a quiet period starts a copy of the function and takes
   longer; how much has not been measured on Lambda (the ``Init Duration``
   in the function log's ``REPORT`` line says). A ``503`` on that first request means the start took
   longer than the 30 seconds a request has; ask again.

2. **Nothing is served without a token.**

   .. code-block:: bash

      curl -s -w '\n%{http_code}\n' -X POST "$URL"

   Success: ``{"error":"No Bearer Token"}`` and ``401``.

3. **Sign in and mint a token.** Open ``<mcp_server_url>/auth/token`` in a
   browser. GitHub asks you to authorize the app; grant it the organization
   if the page offers that. You land on the token page, which lists your
   tokens. Create one, with a lifetime of at most 90 days, and copy it; the
   page shows a token once.

   "Access denied: your account is not in an allowed group" means GitHub did
   not report the organization for you; see the troubleshooting table. A
   page that waits about 5 seconds and then shows "Internal Server Error",
   while the status check in item 1 still answers ``200``, points at the NAT
   route (step 0). On a copy that was already warm the same fault can show
   one step later, as "Authentication failed" after GitHub's consent page.

4. **An MCP request works.** The token is read without being echoed:

   .. code-block:: bash

      printf 'Token: '; read -rs MCP_TOKEN; echo

      curl -s "$URL" \
        -H "Authorization: Bearer $MCP_TOKEN" \
        -H 'Content-Type: application/json' \
        -H 'Accept: application/json, text/event-stream' \
        -d '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"curl","version":"0"}}}'

   Success: a JSON result whose ``serverInfo.name`` is ``padre-mcp-server``
   and whose ``protocolVersion`` is ``2025-06-18``. The server keeps no MCP
   session, so the next request needs no session header:

   .. code-block:: bash

      curl -s "$URL" \
        -H "Authorization: Bearer $MCP_TOKEN" \
        -H 'Content-Type: application/json' \
        -H 'Accept: application/json, text/event-stream' \
        -H 'MCP-Protocol-Version: 2025-06-18' \
        -d '{"jsonrpc":"2.0","id":2,"method":"tools/list"}' \
        | jq -c '.result.tools | map(.name)'

   Success: ``["execute_sql","make_plot"]``. ``mission_assistant`` is a
   prompt, not a tool, so it is not in this list. To see a query reach the
   database as the read-only role:

   .. code-block:: bash

      curl -s "$URL" \
        -H "Authorization: Bearer $MCP_TOKEN" \
        -H 'Content-Type: application/json' \
        -H 'Accept: application/json, text/event-stream' \
        -H 'MCP-Protocol-Version: 2025-06-18' \
        -d '{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"execute_sql","arguments":{"query":"SELECT current_user, current_database()"}}}'

   Success: a result that names ``mcp_readonly`` and ``padre_timeseries``,
   with ``"isError":false``.

5. **Claude Code can use it.**

   .. code-block:: bash

      claude mcp add --transport http padre "$URL" \
        --header "Authorization: Bearer $MCP_TOKEN"
      claude mcp list

   Success: ``padre`` is listed as connected, and inside Claude Code ``/mcp``
   shows the server with its two tools. Ask it a question that needs a query.

6. **The logs are being written.**

   .. code-block:: bash

      aws logs tail /aws/lambda/padre_sdc_aws_mcp_server_function --since 15m
      aws logs tail /aws/vendedlogs/apigateway/prod-padre-mcp-server --since 15m

   The first is the server's own output: ``Loaded tool(s) from ...`` for each
   tool at startup, then one line for each request. The second has one JSON
   line for each request the API received, with its status and latency.

Step 9: Optional custom domain
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~
Without one the server answers on the API's own address,
``https://<api-id>.execute-api.<region>.amazonaws.com/mcp``. To serve it under
a name of the mission's own, done by the operator with whoever manages the
DNS zone:

1. Request an ACM certificate for the name in the deployment region, and
   read the record that proves control of the name:

   .. code-block:: bash

      aws acm request-certificate --domain-name <hostname> \
        --validation-method DNS --query CertificateArn --output text
      aws acm describe-certificate --certificate-arn <certificate-arn> \
        --query 'Certificate.DomainValidationOptions[0].ResourceRecord'

   Create that CNAME record in the zone, then wait:

   .. code-block:: bash

      aws acm wait certificate-validated --certificate-arn <certificate-arn>

   Success: the command returns, and the certificate's status is ``ISSUED``.

2. Find out whether the zone is in this account:

   .. code-block:: bash

      aws route53 list-hosted-zones --query 'HostedZones[].[Name,Id]' --output text

3. On ``main``, set the variables in ``padre.tfvars`` and apply as in
   step 7:

   .. code-block:: terraform

      mcp_server_hostname        = "<hostname>"
      mcp_server_certificate_arn = "<certificate-arn>"
      mcp_server_route53_zone_id = "<zone-id>" # only if the zone is in this account

   With the zone ID, Terraform creates the alias record. Without it, create a
   CNAME record for the name by hand, pointing at the
   ``mcp_server_domain_target`` output.

4. Change the OAuth app's **Authorization callback URL** on GitHub to the new
   ``mcp_server_oauth_callback_url`` output, and its homepage URL to match.

5. Point every MCP client at the new ``mcp_server_url``.

Success: ``curl -s https://<hostname>/mcp/auth/status`` prints
``{"authenticated":false}``, and a browser sign-in at
``https://<hostname>/mcp/auth/token`` reaches the token page.

What breaks, and when:

- From the apply in item 3, the API's own address is switched off and
  answers nothing. Clients still pointed at it fail until they are changed.
- Between that apply and item 4, the function already sends the new callback
  address, which GitHub does not know yet, so every sign-in ends on a GitHub
  error page about the redirect URI. Do items 3 and 4 one after the other.
- Tokens already minted keep working, at the new address.
- Browser sessions do not carry over, because a cookie belongs to the name
  that set it. Everyone signs in again the next time they open the token
  page.

.. _mcp-server-deploying:

Day two
-------

Releasing a server version
~~~~~~~~~~~~~~~~~~~~~~~~~~
Push a release tag on the server repository, as in step 6. The image build
starts the mission's architecture project with ``LAMBDA_PIPELINE=MCP``, which
plans the function alone with the new ``mcp_image_tag`` and applies it. Like
every image deployment it refuses to apply if anything else in that plan
would change, so a pending change to the function's role or security group
needs a reviewed full apply first.

The architecture build runs from ``main`` of this repository. If
``enable_mcp_lambda`` is false in the mission's ``.tfvars`` file there, the
build succeeds, says in its log that the function is not enabled, and deploys
nothing.

A push to the server repository's ``master`` branch, or a pull request, only
builds the image to check that it builds. Nothing is pushed or deployed.

``build_padre_sdc_aws_mcp_server`` runs one build at a time, and CodeBuild
drops a build that would be a second one; it does not queue it and shows no
failed build. A tag pushed while a ``master`` or pull-request build is running
is therefore never built. Wait for the ``master`` build to finish before
pushing the tag, and do not push the branch and the tag together. If a tag was
missed, start its build by hand:

.. code-block:: bash

   aws codebuild start-build --project-name build_padre_sdc_aws_mcp_server \
     --source-version refs/tags/<tag>

If the release changes ``auth/bearer_tokens.sql``, run
``scripts/create_mcp_token_store.sh`` from that tag's checkout before pushing
the tag (step 5).

Rolling back
~~~~~~~~~~~~
The ECR repository keeps the newest 15 images, so any of the last 15 tags can
be deployed again. Start the architecture project with the older tag:

.. code-block:: bash

   aws codebuild start-build \
     --project-name build_padre_sdc_aws_pipeline_architecture \
     --source-version main \
     --environment-variables-override \
       name=CDK_ENVIRONMENT,value=PRODUCTION,type=PLAINTEXT \
       name=MISSION_NAME,value=padre,type=PLAINTEXT \
       name=LAMBDA_PIPELINE,value=MCP,type=PLAINTEXT \
       name=TAG,value=<older-tag>,type=PLAINTEXT

or apply the workspace by hand with ``-var mcp_image_tag=<older-tag>``, as in
step 7. Confirm which image is running:

.. code-block:: bash

   aws lambda get-function --function-name padre_sdc_aws_mcp_server_function \
     --query Code.ImageUri --output text

A rollback does not stick by itself: a later full apply by CodeBuild deploys
the most recently pushed tag again. Release a fixed version, or push the good
commit under a new tag, to make it last.

Rotating secrets
~~~~~~~~~~~~~~~~
No rotation invalidates a minted bearer token. Each apply below is the hand
apply of step 7 with one more argument, and needs the current
``mcp_image_tag``.

- **OAuth client secret.** On GitHub, generate a second client secret for
  the app; the first keeps working. Store the new one as in step 4, then
  deliver it to the function with a full apply, or with the rollback command
  above and the tag that is already running. Then delete the old secret on
  GitHub. Nothing is invalidated. A changed secret that has not been
  delivered is picked up by the next image deployment.
- **Session signing key.** Apply with
  ``-replace='random_password.mcp_server_session[0]'``. Only a sign-in that
  is under way at that moment fails, and works on a second try. Browser
  sessions and tokens are looked up in the database and are not signed with
  this key.
- **Token-store password.** Apply with
  ``-replace='random_password.mcp_server_token_db[0]'``, then at once run
  ``scripts/create_mcp_token_store.sh padre ../NASA-MCP-Server``. The apply
  restarts the function with the new password, which the database does not
  know until the script has run, so every request fails between the two.
- **Read-only password.** Apply with
  ``-replace='random_password.timeseries_readonly[0]'``, then at once run
  ``scripts/create_timeseries_readonly_role.sh padre``. Between the two,
  queries fail with a password error; sign-in and the token page still work.

Removing a user's access
~~~~~~~~~~~~~~~~~~~~~~~~
Removing someone from the GitHub organization stops them signing in, but a
minted token is not checked against the organization again and works until it
expires. To end access at once, delete their rows in the token database, as
its owner, from an address in the operator prefix list:

.. code-block:: bash

   ADMIN=$(aws secretsmanager get-secret-value \
     --secret-id swxsoc/prod/padre/timeseries/rds \
     --query SecretString --output text)
   PGPASSWORD=$(jq -r .password <<<"$ADMIN") psql \
     "host=$(jq -r .host <<<"$ADMIN") port=$(jq -r .port <<<"$ADMIN") dbname=padre_mcp user=$(jq -r .username <<<"$ADMIN") sslmode=require" \
     -v login='<github-login>' <<'SQL'
   DELETE FROM nasa_mcp.bearer_tokens    WHERE user_info->>'username' = :'login';
   DELETE FROM nasa_mcp.browser_sessions WHERE user_info->>'username' = :'login';
   SQL

Success: two ``DELETE <n>`` lines. The user's next request gets a 401.

.. _mcp-server-data-source:

Changing the database the server reads
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~
``mcp_server_data_source`` in the mission's ``.tfvars`` file names the one
database the server's tools read. The server takes a single database host, so
this is a choice between sources and not a way to add one. The token store
stays on the time-series instance whichever is chosen.

.. list-table::
   :header-rows: 1
   :widths: 25 75

   * - Value
     - What the tools read
   * - ``timeseries``
     - The mission's time-series database, as ``mcp_readonly``
       (:ref:`timeseries-database`). This is the default.
   * - ``dev-metatracker``
     - The MetaTracker database of the mission's development workspace,
       ``dev_padre_db`` for PADRE, as a role of the same name that exists in
       that database only. It is development data: what the development
       pipeline has processed, not the mission's production record.

``dev-metatracker`` spans two workspaces, because the server exists in
production only:

- ``dev-padre`` gains the secret ``swxsoc/dev/padre/processing/mcp-readonly``,
  which holds the role's generated password and the database's address, and
  a rule in the MetaTracker database's security group that admits the server
  function's security group. That group belongs to ``prod-padre``, so
  ``dev-padre`` finds it by its tags: ``Service = mcp``, the mission, and
  ``Environment = Production``.
- ``prod-padre`` reads that secret while planning and sets the function's
  ``DB_HOST``, ``DB_PORT``, ``DB_USER``, ``DB_PASSWORD``, ``VALID_DATABASES``
  and ``DEFAULT_DATABASE`` from it. Nothing else in ``prod-padre`` changes.

The production MetaTracker database is not involved and still admits no MCP
server.

To switch to ``dev-metatracker``, in this order:

1. Set ``mcp_server_data_source = "dev-metatracker"`` in ``padre.tfvars`` and
   merge to ``main``. Merging applies nothing: the architecture build runs on
   pull requests only, to validate them.

2. Apply ``dev-padre`` from ``main``, giving each function the image tag it
   runs now:

   .. code-block:: bash

      git checkout main && git pull
      cd pipeline-infrastructure-terraform
      terraform init -reconfigure -input=false
      terraform workspace select dev-padre

      deployed_tag() {
        aws lambda get-function --function-name "$1" \
          --query Code.ImageUri --output text | sed 's/.*://'
      }
      terraform plan -input=false -var-file=padre.tfvars \
        -var pf_image_tag="$(deployed_tag dev-padre_sdc_aws_processing_lambda_function)" \
        -var sf_image_tag="$(deployed_tag dev-padre_sdc_aws_sorting_lambda_function)" \
        -var af_image_tag="$(deployed_tag dev-padre_sdc_aws_artifacts_lambda_function)" \
        -var cf_image_tag="$(deployed_tag dev-padre_sdc_aws_concating_lambda_function)" \
        -out=/tmp/dev-padre-mcp.tfplan
      terraform apply /tmp/dev-padre-mcp.tfplan

   For this change the plan adds three resources, the password, the secret
   and its value, and changes one in place: the MetaTracker database's
   security group, which gains the rule ``MCP server function`` and keeps
   the rules it has. Anything else in the plan was pending in that workspace
   before and has nothing to do with this.

   Success: ``Apply complete!``, and the rule names the function's security
   group. If the plan shows no new rule, ``prod-padre`` has no MCP server
   security group yet.

3. Create the role, from the repository root. This needs ``psql`` and an
   address in the operator prefix list, as in step 0:

   .. code-block:: bash

      cd ..
      scripts/create_metatracker_readonly_role.sh padre

   Success: ``Role mcp_readonly is ready on dev_padre_db at <host>.`` The
   role gets ``SELECT`` on every table in the ``public`` schema, now and
   later, read-only transactions, a 15 second statement timeout and at most
   5 connections, like the time-series role.

   A session can turn the read-only default off for itself, so what keeps
   the role from writing is that it holds no right to. A database created
   before PostgreSQL 15 lets every role create objects in its ``public``
   schema, and keeps doing so after an upgrade, so the script also runs
   ``REVOKE CREATE ON SCHEMA public FROM PUBLIC``. The schema's owner, which
   is the role the pipeline connects as, keeps that right; any other role
   that relied on it needs its own grant. The script ends with an error, and
   not with the line above, if the role could still create or change
   anything.

4. Apply the function in ``prod-padre`` from ``main``, with the plan from
   step 7 and the tag that is deployed now as ``mcp_image_tag``. For this
   change the plan changes the function in place and nothing else. A release
   of the server does the same thing, because it plans the function from
   ``main``.

5. Run the query of step 8, item 4.

   Success: a result that names ``mcp_readonly`` and ``dev_padre_db``.

Things to know:

- **The order matters.** Without the secret from 2, the plan in 4 fails
  because the secret cannot be found, and so does every release of the
  server, which deploys nothing. If 4 runs before 3, the function is pointed
  at a role that does not exist yet and every query fails to sign in until 3
  is run.
- **The function's security group cannot be deleted while the development
  rule names it.** AWS refuses to delete a security group that a rule in
  another group refers to, so an apply of ``prod-padre`` that removes or
  replaces the function's security group fails on that deletion with
  ``DependencyViolation``, after some minutes of retries. To remove the
  group, as when tearing the server down, apply ``dev-padre`` with the same
  change first; that removes the rule. To replace it, apply ``prod-padre``,
  which creates the new group, moves the function to it and then fails to
  delete the old one; from then on queries fail to connect. Apply
  ``dev-padre``, which finds both groups by their tags and admits both, so
  queries work again. Then revoke the old group's rule by hand and apply
  ``prod-padre`` again at once, which deletes the old group:

  .. code-block:: bash

     aws ec2 revoke-security-group-ingress \
       --group-id <the MetaTracker database's group> \
       --protocol tcp --port 5432 --source-group <the old group>

  A later apply of ``dev-padre`` finds only the new group. The secret and
  the role are not affected by any of this.
- **Rotating the password takes three steps.** Apply ``dev-padre`` with
  ``-replace='random_password.metatracker_readonly[0]'``, run the script
  again, then apply the function in ``prod-padre`` again: the function
  carries the password in its environment. Between the second and third
  step queries are refused.
- **Going back.** Set the variable to ``timeseries``, or remove it, and
  merge. Apply the function in ``prod-padre`` first, so it reads the
  time-series database again, and ``dev-padre`` second, which removes the
  secret and the rule. The role stays in the database. Remove it as the
  database owner with ``DROP OWNED BY mcp_readonly; DROP ROLE
  mcp_readonly;``. Secrets Manager keeps the removed secret for a 30 day
  recovery window, and its name cannot be used again during it, so applying
  ``dev-padre`` with ``dev-metatracker`` again inside that window fails.
  Delete the secret for good first; nothing in it is worth restoring,
  because the password is generated anew:

  .. code-block:: bash

     aws secretsmanager delete-secret --force-delete-without-recovery \
       --secret-id swxsoc/dev/padre/processing/mcp-readonly

  Then apply ``dev-padre`` and run the script again.

Adding a tool
~~~~~~~~~~~~~
The image holds the dependencies of the tools it was built with and no
others. In this order:

1. Add the tool to ``mcp_image_enabled_tools`` in
   ``deployment-infrastructure-terraform/variables.tf``, merge, and apply the
   deployment root (step 2). The list reaches the build as the
   ``MCP_ENABLED_TOOLS`` variable of ``build_padre_sdc_aws_mcp_server``. A
   variable added to that project in the console is removed by the next
   apply.
2. Release a new tag, so the image is rebuilt with the tool.
3. Only then add the tool to ``mcp_server_enabled_tools`` in ``padre.tfvars``,
   merge, and apply the workspace (step 7).

A tool the function lists and the image lacks is skipped with an ``Error
loading tool`` line in the function's log, and the server still starts. Tools
that read local files have nothing to read in a function. A tool that calls a
service on a port other than 443 or 5432 also needs a rule in the function's
security group.

Reading logs and metrics
~~~~~~~~~~~~~~~~~~~~~~~~
- ``/aws/lambda/padre_sdc_aws_mcp_server_function``: the server's output and
  Lambda's own ``REPORT`` lines, whose ``Init Duration`` is the cold-start
  time.
- ``/aws/vendedlogs/apigateway/prod-padre-mcp-server``: one JSON line for
  each request, with the caller's address, method, path, status, latency and
  any integration error. It holds no header and no query string, so no
  token, cookie or OAuth code.
- ``/aws/codebuild/build_padre_sdc_aws_mcp_server`` and
  ``/aws/codebuild/build_padre_sdc_aws_pipeline_architecture``: image builds
  and deployments.

All four are kept for 90 days. To see only failed requests:

.. code-block:: bash

   aws logs tail /aws/vendedlogs/apigateway/prod-padre-mcp-server \
     --since 1h | grep -E '"status":"(4|5)'

There is **no alarm** on the MCP server. The pipeline health alarms cover the
sorting, processing, artifacts and concating functions only. The metrics to
look at by hand are ``Errors``, ``Throttles``, ``Duration`` and
``ConcurrentExecutions`` of the function in the ``AWS/Lambda`` namespace, and
``4xx``, ``5xx``, ``Count`` and ``Latency`` of the API in ``AWS/ApiGateway``.

Tearing it down
~~~~~~~~~~~~~~~
Turn the flags off in the opposite order to the one that built it. Terraform
refuses ``enable_mcp_server = false`` while ``enable_mcp_lambda`` is true.

1. Set ``enable_mcp_lambda = false`` on ``main`` and apply. This removes the
   function, its role, its routes and its log group with everything in it.
   The API stays and answers 404.
2. Empty the ECR repository. Terraform does not delete a repository that
   still holds images:

   .. code-block:: bash

      aws ecr batch-delete-image --repository-name padre_sdc_aws_mcp_server \
        --image-ids "$(aws ecr list-images \
          --repository-name padre_sdc_aws_mcp_server \
          --query 'imageIds[*]' --output json)"

3. Set ``enable_mcp_server = false`` on ``main`` and apply. This removes the
   API, its access log, the custom domain and its record if there were any,
   the repository, the security group with the database's rule for it, and
   the two secrets. Removing the security group can take some tens of
   minutes while Lambda releases the function's network interfaces. If the
   server reads a development MetaTracker database, apply ``dev-padre`` with
   the same change first: the group cannot be deleted while that database's
   rule names it (:ref:`mcp-server-data-source`).
4. The two secrets are not gone at once: Secrets Manager keeps them for a
   30 day recovery window, and their names cannot be used again during it.
   To turn the server back on inside that window, first restore both with
   ``aws secretsmanager restore-secret`` and import them into the state, or
   delete them for good with ``aws secretsmanager delete-secret
   --force-delete-without-recovery``.
5. What Terraform never made is left to remove by hand: the ``padre_mcp``
   database and the ``token_manager`` role on the time-series instance, the
   GitHub OAuth app, the ACM certificate, and a DNS record that was created
   by hand. The image project stays until ``mcp`` is taken out of PADRE's
   entry in ``deployment-infrastructure-terraform/codebuild.tf``.

Troubleshooting
---------------
.. list-table::
   :header-rows: 1
   :widths: 24 38 38

   * - Symptom
     - Likely cause
     - Check
   * - ``503`` or ``502`` from the API on the first request after a quiet
       period, then success
     - A cold start that took longer than the 30 seconds a request has, or
       a copy that failed to start.
     - ``Init Duration`` and any traceback in the function's log. The
       ``integrationError`` field of the access log. Ask again; if it
       repeats, raise ``mcp_server_memory_size``, which also raises the CPU
       share.
   * - A ``5xx`` on every request, ``/mcp/auth/status`` included
     - The server cannot start: the token store is not initialised, or the
       function cannot reach it or log in to it.
     - The function's log for the startup error. Run step 5 again. Confirm
       the database's security group still has the "MCP server function"
       rule.
   * - Opening ``<mcp_server_url>/auth/token`` waits about 5 seconds, then
       shows "Internal Server Error" (a ``500`` from ``/mcp/auth/login``),
       while ``/mcp/auth/status`` still answers ``200``. On a copy that was
       already warm the failure can come one step later, as "Authentication
       failed" after GitHub's consent page.
     - The function cannot reach GitHub: the Lambda subnets have no route to
       a NAT gateway, or the gateway is down.
     - The route and gateway checks in step 0.
   * - GitHub shows an error about the redirect URI
     - The OAuth app's callback URL is not the
       ``mcp_server_oauth_callback_url`` output, usually after a custom
       domain was added.
     - Compare the app's callback URL with the output, character by
       character.
   * - "Access denied: your account is not in an allowed group"
     - GitHub did not list the organization for this user. The user did not
       grant the app access to the organization, the organization has not
       approved the app, the user is not a member, or
       ``mcp_server_oauth_allowed_groups`` spells the organization in a
       different case.
     - The organization's OAuth app policy. The user's **Settings**,
       **Applications**, **Authorized OAuth Apps**, the app, **Organization
       access**; or revoke the app there and sign in again. The value of
       ``mcp_server_oauth_allowed_groups``.
   * - ``401`` "Invalid or expired token" with a valid GitHub token
     - By design. ``ACCEPT_PROVIDER_TOKENS`` is ``false``, so only tokens
       minted on the token page are accepted.
     - Mint a token at ``<mcp_server_url>/auth/token``.
   * - ``401`` with a token that used to work
     - The token expired (90 days at most), or its rows were deleted.
     - The token page lists the user's live tokens.
   * - A tool is missing from ``tools/list``
     - It is not built into the image, or not in
       ``mcp_server_enabled_tools``.
     - ``Error loading tool`` in the function's log at startup. Follow
       "Adding a tool".
   * - A query fails after 15 seconds
     - The read-only role's statement timeout, which the server also sets.
     - Narrow the time range or add a ``LIMIT``. The limit is deliberate:
       it keeps a slow query under the 30 seconds a request has.
   * - "too many connections for role"
     - More than 5 queries at once as ``mcp_readonly``, or more than 40
       ``token_manager`` connections.
     - ``pg_stat_activity`` on the instance, as the owner. Copies of an
       earlier version hold their connections for a few minutes after a
       deployment.
   * - ``429`` from the API
     - More than ``mcp_server_throttling_rate_limit`` requests a second.
     - The access log, for which address is sending them.
   * - ``5xx`` or ``429`` under load, with ``Throttles`` above zero on the
       function
     - More requests at once than ``mcp_server_reserved_concurrency``.
     - The function's ``ConcurrentExecutions`` and ``Throttles`` metrics.
   * - A release tag built nothing
     - CodeBuild dropped the build because another build of the project was
       running.
     - ``aws codebuild list-builds-for-project``. Start the tag's build by
       hand, as in "Releasing a server version".
   * - The image was built but the architecture build says the function is
       not enabled
     - ``enable_mcp_lambda`` is false on ``main``.
     - ``padre.tfvars`` on ``main``. Step 7.
   * - The architecture build fails with "Image deployment plan contains
       changes outside aws_lambda_function.mcp_server[0]; refusing to apply"
     - Something else in the function's dependencies changed on ``main`` and
       has not been applied, such as its role or security group.
     - The addresses the build lists under that line. Run a reviewed full
       apply (step 7), then deploy the tag again.
   * - The architecture build fails with "Architecture source is not the
       current main commit"
     - ``main`` moved while the build was starting.
     - Deploy the tag again with the command under "Rolling back".

What it costs
-------------
Prices are us-east-1 list prices at the time of writing; check them before
relying on a figure.

**While nobody uses it**, almost nothing:

- two secrets at 0.40 USD a month each, 0.80;
- up to 15 images in ECR at 0.10 USD for each GB a month, which is under
  1 USD for images of a few hundred MB;
- stored logs at 0.03 USD for each GB a month, kept for 90 days.

No copy of the function is kept warm, an HTTP API and a function cost nothing
when they are not called, the function's network interfaces are free, and the
NAT gateway was there before and is shared.

**At the most**, with the default limits and a 30 day month of 2,592,000
seconds:

- Lambda duration: 10 copies × 1 GB × 2,592,000 s = 25,920,000 GB-seconds ×
  0.0000166667 USD = 432 USD;
- Lambda requests: 10 a second × 2,592,000 s = 25,920,000 requests ×
  0.20 USD a million = 5.18 USD;
- API requests: the same 25,920,000 × 1.00 USD a million = 25.92 USD;
- logs: about 0.7 KB for each request in the two log groups, 18 GB ×
  0.50 USD = about 9 USD.

That is about 470 USD a month if every copy ran every second of the month,
which the reserved concurrency and the throttling limits together make the
ceiling for compute. Two things sit outside it. Requests the API refuses
with 429 start nothing and are not billed as requests, but each is still a
line in the access log. And data sent to clients is billed at the usual
transfer rate, about 0.09 USD a GB, which matters only for a signed-in user
who fetches large results over and over.

Raising ``mcp_server_memory_size``, ``mcp_server_reserved_concurrency`` or
the throttling limits raises the ceiling in proportion.

.. _mcp-server-things-to-know:

Things to know
--------------
- The API is public by design. The server's OAuth sign-in, the
  ``mcp_server_oauth_allowed_groups`` check and the bearer tokens it issues are
  the gate. An HTTP API cannot carry a WAF web ACL; the throttling limits are
  the only protection in front of the function. See "Restricting who can
  connect".
- At most ``mcp_server_reserved_concurrency`` copies of the function run at
  once, 10 by default; a request beyond that is refused, not served by a new
  copy. Each copy holds one ``token_manager`` connection to the token store
  for as long as it stays warm, so the cap also bounds those connections on
  the instance the time-series data shares, and
  ``scripts/create_mcp_token_store.sh`` limits the role itself to 40. Keep
  that limit at several times the cap: the copies of the version before a
  deployment keep their connections for a few minutes. Lambda refuses the
  apply if the reservation would leave the account fewer than 100 unreserved
  executions; raise the account's limit, or set the variable to ``-1``, which
  reserves nothing and removes the cap.
- A request has 30 seconds. An HTTP API waits no longer for its integration,
  so the function's timeout cannot usefully exceed that, and the server's
  query timeout is set to 15 seconds, the read-only role's own limit, so that
  a slow query comes back as a tool error.
- A response is limited to 6 MB, the most a Lambda function can return. A
  query that selects more than that fails at the gateway.
- The function's secrets (the OAuth client, the session key and both database
  passwords) are environment variables, so they are in the function's
  configuration and in Terraform state, like the other Lambdas' credentials.
  Anyone who may read the function's configuration or the state bucket can
  read them. A changed OAuth secret reaches the function at the next apply or
  image deployment. The function has no permission to read Secrets Manager.
- The function's role may write its own log and manage its network
  interfaces, and nothing else. Its security group lets it open connections
  on 443 and 5432 only. Name lookups need no rule: they go to the VPC's
  resolver, which security groups do not filter.
- The function's log holds what the server prints. That includes one line
  for each request with its path and query string, so the single-use code
  and state of a sign-in callback appear there. A code is spent by the time
  the line is written and is no use without the client secret. No token,
  cookie or password is printed.
- Sign-in calls GitHub (github.com and api.github.com) from inside the VPC.
  That relies on the Lambda subnets (``lambda_vpc_subnet_ids``) routing
  outbound traffic through the account's NAT gateway, which Terraform does not
  manage. If that route goes away, queries with a valid minted token still
  work, and sign-in stops so no new token can be minted.
- Only tokens minted on the token page are accepted
  (``ACCEPT_PROVIDER_TOKENS=false``): any other bearer token gets a 401
  without a call to GitHub. A minted token lasts at most
  ``mcp_server_token_ttl_days_max`` days (90 by default).
- A minted token is not checked against the organization again. See
  "Removing a user's access".
- ``mcp_readonly`` is limited to 5 connections, and each copy of the function
  that is running a query holds one. More than 5 queries at once fail with a
  connection error, well inside the default throttling limits.
- The first request after a quiet period waits while Lambda starts a copy of
  the function. Lambda allows a copy 10 seconds to start and starts it over
  if it takes longer, so the function sets ``AWS_LWA_ASYNC_INIT``: the Lambda
  Web Adapter reports the copy started just before that limit and goes on
  waiting for the server inside the first request. A start that takes longer
  than the request's 30 seconds still fails that one request.
- ``mcp_server_enabled_tools`` sets the server's ``ENABLED_TOOLS``, and
  ``mcp_image_enabled_tools`` in ``deployment-infrastructure-terraform`` sets
  what the image is built with. Every tool in the first must be in the
  second. See "Adding a tool".
