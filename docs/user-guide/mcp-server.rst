.. _mcp-server:

MCP Server
==========
A mission can ask for a host that runs its MCP server, the service that lets an
LLM client query the mission's time-series data. The host is one EC2 instance
running the server's own Docker Compose stack, the same stack that runs
on-premises, behind an Application Load Balancer that terminates TLS.

Terraform owns the host, its network path and its secrets. The server itself is
installed and updated by an SSM document, so shipping a new server version
never needs an apply.

Turning it on
-------------
Set these in the mission's ``.tfvars`` file:

.. code-block:: terraform

   enable_timeseries_database      = true
   enable_mcp_server               = true
   mcp_server_repository_url       = "git@github.com:<org>/<repo>.git"
   mcp_server_oauth_allowed_groups = ["<github-org>"]
   mcp_server_hostname             = "mcp.<mission>.swsoc.smce.nasa.gov"

The host is created in the mission's ``prod-*`` workspace only, and only
alongside the time-series database, which is the database it reads.

What Terraform creates
----------------------
For ``prod-padre`` the names are:

- **Instance** ``prod-padre-mcp-server``: Amazon Linux 2023 on a ``t4g.small``
  with a 30 GiB encrypted ``gp3`` volume, in a default subnet. It has a public
  address for outbound traffic only, and no SSH: use Session Manager. Instance
  metadata needs IMDSv2 with a hop limit of 1, so the server's containers
  cannot use the instance role.
- **Security group** for the host, which admits port 8000 from the load
  balancer and nothing else. The time-series database's security group admits
  this group on 5432, so the server reaches the database inside the VPC.
- **Secret** ``swxsoc/prod/padre/mcp/service``: generated passwords for the
  server's token-store database and its session signing key.
- **Secret** ``swxsoc/prod/padre/mcp/oauth``: created empty. Holds the OAuth
  app's ``client_id`` and ``client_secret``.
- **Secret** ``swxsoc/prod/padre/mcp/deploy-key``: created empty. Holds the
  private half of a read-only deploy key for the server repository.
- **IAM role** ``prod-padre-mcp-server``: Session Manager, and read access to
  those three secrets and ``swxsoc/prod/padre/timeseries/mcp-readonly``.
- **SSM document** ``prod-padre-mcp-server-deploy``: installs or updates the
  server.
- **Load balancer**, target group and HTTPS listener, once
  ``mcp_server_certificate_arn`` is set. The health check is
  ``/mcp/auth/status``.
- **Route 53 alias record**, only if ``mcp_server_route53_zone_id`` is set.

The two hand-set secrets never enter Terraform state.

First deployment
----------------
1. Apply the ``prod-<mission>`` workspace. This creates the host, the secrets
   and the deploy document, but no load balancer yet.

2. Register an OAuth app with the identity provider. For GitHub, create an
   OAuth app in the organization with the callback URL
   ``https://<hostname>/mcp/auth/callback``, then store its credentials:

   .. code-block:: bash

      aws secretsmanager put-secret-value \
        --secret-id swxsoc/prod/padre/mcp/oauth \
        --secret-string '{"client_id":"<id>","client_secret":"<secret>"}'

3. Create a deploy key, add the public half to the server repository as a
   read-only deploy key, and store the private half:

   .. code-block:: bash

      ssh-keygen -t ed25519 -N "" -C prod-padre-mcp-server -f mcp_deploy_key
      aws secretsmanager put-secret-value \
        --secret-id swxsoc/prod/padre/mcp/deploy-key \
        --secret-string file://mcp_deploy_key
      rm mcp_deploy_key mcp_deploy_key.pub

4. Make sure the read-only database role exists; see
   :ref:`timeseries-database`.

5. Deploy the server (see below) and check that the command succeeds.

6. Request an ACM certificate for the hostname and, once it is issued, set
   ``mcp_server_certificate_arn`` and ``mcp_server_ingress_cidr_blocks`` and
   apply again. Point the hostname at the load balancer: set
   ``mcp_server_route53_zone_id`` if the zone is in this account, otherwise
   create the record by hand from the ``mcp_server_load_balancer_dns_name``
   output.

7. Open ``https://<hostname>/mcp/auth/token`` in a browser, sign in, and mint a
   bearer token for your MCP client.

Deploying a server version
--------------------------
Run the deploy document against the host, naming a branch, tag or commit of the
server repository:

.. code-block:: bash

   aws ssm send-command \
     --document-name prod-padre-mcp-server-deploy \
     --targets Key=tag:Name,Values=prod-padre-mcp-server \
     --parameters ref=<commit> \
     --query Command.CommandId --output text

.. code-block:: bash

   aws ssm list-command-invocations --command-id <command-id> --details \
     --query 'CommandInvocations[].CommandPlugins[].[Status,Output]' --output text

The document checks out that version, writes the server's ``.env.core`` and
``.env.secrets`` from Secrets Manager, runs
``docker compose -f docker-compose.aws.yml up --detach --build`` and waits for
the server to answer. It is safe to run again, and running it again is how a
rotated secret or a changed setting reaches the server.

Who can reach it
----------------
The load balancer admits nobody until ``mcp_server_ingress_cidr_blocks`` or
``mcp_server_ingress_prefix_list_ids`` names someone. Listing ``0.0.0.0/0``
opens it to the internet, which leaves the server's OAuth login and the
``mcp_server_oauth_allowed_groups`` check as the only gate.

Things to know
--------------
- Bearer tokens people have minted live in a Postgres container on the host's
  volume. Replacing the instance loses them, and everyone mints a new token.
  For that reason a newer Amazon Linux image does not replace the host; patch
  it in place with ``dnf upgrade`` over Session Manager.
- Browser sessions are held in the server's memory, so there is one host and
  no autoscaling.
- ``mcp_server_enabled_tools`` sets the server's ``ENABLED_TOOLS``. Tools that
  read local files have nothing to read on this host.
