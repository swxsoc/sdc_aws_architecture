.. _mcp-server:

MCP Server
==========
A mission can ask for its MCP server, the service that lets an LLM client query
the mission's time-series data. It runs as one container-image Lambda function
behind an API Gateway HTTP API. The image is built from the server's own
repository and carries the AWS Lambda Web Adapter, so the same server that runs
on-premises under Docker Compose runs in the function unchanged.

The function reads the time-series database as the read-only role and keeps
the bearer tokens and browser sessions it issues in a second database on the
same instance. Nothing is kept in the function's memory, so any number of
copies of it can answer.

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
- **Security group** for the function, which allows outbound traffic and
  admits nothing. The time-series database's security group admits this group
  on 5432. It is not the shared Lambda security group, so the function cannot
  reach the MetaTracker database.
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
  the VPC.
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

First deployment
----------------
Before you start, three things have to be in place:

- The change that adds the MCP server is on ``main`` of this repository. The
  architecture CodeBuild project always runs ``main``'s ``buildspec.yml``, and
  an older one rejects ``LAMBDA_PIPELINE=MCP``.
- ``deployment-infrastructure-terraform`` has been applied by hand from that
  commit; see :ref:`terraform-overview`. That apply creates the
  ``build_padre_sdc_aws_mcp_server`` project with its webhook and role, and
  gives the PADRE architecture role the API Gateway, ACM and Route 53
  permissions the server's front door needs. Without it a release tag starts
  no build.
- The server repository's ``master`` holds its ``buildspec.yml``, the
  Dockerfile with the Lambda Web Adapter, and an ``auth/bearer_tokens.sql``
  that creates ``nasa_mcp.browser_sessions``. Release tags have to be cut from
  such a commit.

Then:

1. Apply the ``prod-<mission>`` workspace with ``enable_mcp_server = true`` and
   ``enable_mcp_lambda = false``. Note the ``mcp_server_oauth_callback_url``
   output.

2. Register an OAuth app with the identity provider. For GitHub, create an
   OAuth app in the organization, with the output above as its callback URL,
   then store its credentials:

   .. code-block:: bash

      aws secretsmanager put-secret-value \
        --secret-id swxsoc/prod/padre/mcp/oauth \
        --secret-string '{"client_id":"<id>","client_secret":"<secret>"}'

3. Make sure the read-only database role exists; see
   :ref:`timeseries-database`.

4. Create the token store. From a machine whose address is in the operator
   prefix list, with a checkout of the server repository at the commit or tag
   that will be deployed:

   .. code-block:: bash

      scripts/create_mcp_token_store.sh padre ../NASA-MCP-Server

   The script reads the owner secret and the service secret, creates the
   ``padre_mcp`` database, closes it to every role but its own, and runs the
   server's ``auth/bearer_tokens.sql`` in it, which creates the
   ``token_manager`` role and its tables, and limits that role to 40
   connections. It is safe to run again, and running it again is how a changed
   password or a newer schema file reaches the database. Run it again before
   deploying a tag that changes ``auth/bearer_tokens.sql``: a function started
   against a store without the table it expects fails at startup. The script
   refuses a checkout whose schema file has no ``nasa_mcp.browser_sessions``.

5. Push a release tag on the server repository, once no other build of
   ``build_padre_sdc_aws_mcp_server`` is running (see
   :ref:`mcp-server-deploying`). CodeBuild builds the image,
   pushes it to the ECR repository as ``latest`` and as the tag, and starts
   the architecture project, which reports that the function is not enabled
   yet and deploys nothing.

6. Set ``enable_mcp_lambda = true`` in the mission's ``.tfvars`` file, merge
   that change to ``main``, and apply the workspace from ``main`` with that
   tag:

   .. code-block:: bash

      terraform apply -var-file=padre.tfvars -var mcp_image_tag=<tag> ...

   The plan reads the OAuth secret and fails if it is missing or lacks either
   key. The merge matters: a release-tag deployment always runs from the
   current ``main`` commit and reads the flag from its ``.tfvars`` file. Until
   the flag is true on ``main``, every tag build reports that the function is
   not enabled and deploys nothing, and a later apply from ``main`` would plan
   to remove the function.

7. Open ``<mcp_server_url>/auth/token`` in a browser, sign in, and mint a
   bearer token for your MCP client. A sign-in that hangs points at the Lambda
   subnets' route to the NAT gateway; see :ref:`mcp-server-things-to-know`.

.. _mcp-server-deploying:

Deploying a server version
--------------------------
Push a release tag on the server repository. The image build starts the
mission's architecture project with ``LAMBDA_PIPELINE=MCP``, which plans the
function alone with the new ``mcp_image_tag`` and applies it. Like every image
deployment it refuses to apply if anything else in that plan would change, so
a pending change to the function's role or security group needs a reviewed
full apply first.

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

To deploy by hand an image that is already in the ECR repository, apply the
workspace with ``-var mcp_image_tag=<tag>``.

Custom domain
-------------
Without one the server answers on the API's own address,
``https://<api-id>.execute-api.<region>.amazonaws.com/mcp``. To serve it under
a name of the mission's own:

1. Request an ACM certificate for the name in the deployment region and wait
   for it to be issued.

2. Set ``mcp_server_hostname`` and ``mcp_server_certificate_arn`` and apply.
   Point the name at the API: set ``mcp_server_route53_zone_id`` if the zone is
   in this account, otherwise create the record by hand from the
   ``mcp_server_domain_target`` output.

3. Change the OAuth app's callback URL to the new
   ``mcp_server_oauth_callback_url`` output.

From then on only the custom name answers: the API's own address is switched
off, and clients have to be pointed at the new ``mcp_server_url``. Tokens
already minted keep working.

.. _mcp-server-things-to-know:

Things to know
--------------
- The API is public by design. The server's OAuth sign-in, the
  ``mcp_server_oauth_allowed_groups`` check and the bearer tokens it issues are
  the gate. An HTTP API cannot carry a WAF web ACL; the throttling limits are
  the only protection in front of the function.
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
  A changed OAuth secret reaches the function at the next apply or image
  deployment. The function has no permission to read Secrets Manager.
- Sign-in calls GitHub (github.com and api.github.com) from inside the VPC.
  That relies on the Lambda subnets (``lambda_vpc_subnet_ids``) routing
  outbound traffic through the account's NAT gateway, which Terraform does not
  manage. If that route goes away, queries with a valid minted token still
  work, and sign-in stops so no new token can be minted.
- Only tokens minted on the token page are accepted
  (``ACCEPT_PROVIDER_TOKENS=false``): any other bearer token gets a 401
  without a call to GitHub. A minted token lasts at most
  ``mcp_server_token_ttl_days_max`` days (90 by default).
- A minted token is not checked against the organization again. Removing
  someone from the organization stops them signing in, but their tokens work
  until they expire. To end access at once, delete their rows from
  ``nasa_mcp.bearer_tokens`` and ``nasa_mcp.browser_sessions`` in the token
  database, as the server repository's README describes under "Removing a
  user's access".
- ``mcp_readonly`` is limited to 5 connections, and each copy of the function
  that is running a query holds one. More than 5 queries at once fail with a
  connection error, well inside the default throttling limits.
- The first request after a quiet period waits several seconds while Lambda
  starts a copy of the function.
- ``mcp_server_enabled_tools`` sets the server's ``ENABLED_TOOLS``. The image
  holds the dependencies of the tools it was built with and no others, and
  that list is ``mcp_image_enabled_tools`` in
  ``deployment-infrastructure-terraform``, which reaches the build as the
  ``MCP_ENABLED_TOOLS`` variable of ``build_padre_sdc_aws_mcp_server``. A
  variable added to that project in the console is removed by the next apply.
  A tool the function lists and the image lacks is skipped with an
  ``Error loading tool`` line in the function's log, and the server still
  starts. To add a tool: add it to ``mcp_image_enabled_tools``, apply the
  deployment root, release a new tag so the image is rebuilt, and only then
  add it to ``mcp_server_enabled_tools`` and apply the workspace. Tools that
  read local files have nothing to read in a function.
