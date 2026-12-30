.. _timeseries-database:

Time-series Database
====================
A mission can ask for a second Postgres instance that holds its time-series
data, separate from the MetaTracker database the processing Lambdas write to.
It exists so that readers of time-series data, such as the MCP server, never
connect to the production MetaTracker database. A mission can point its MCP
server at its development MetaTracker database instead; see
:ref:`mcp-server-data-source`.

Turning it on
-------------
Set the flag in the mission's ``.tfvars`` file:

.. code-block:: terraform

   enable_timeseries_database = true

The database is created in the mission's ``prod-*`` workspace only. A
development workspace ignores the flag, so there is no development copy.

What Terraform creates
----------------------
For ``prod-padre`` the names are:

- **Instance** ``prod-padre-timeseries-db``: Postgres 17, ``db.t4g.small``,
  50 GiB of ``gp3`` storage that autoscales to 200 GiB. Storage is encrypted,
  automated backups are kept for 7 days, and deletion protection and a final
  snapshot are on. IAM database authentication is on, so a role that has been
  granted ``rds_iam`` can sign in with a short-lived token; the roles created
  here are not granted it and sign in with their passwords.
- **Database** ``padre_timeseries``, owned by ``timeseries_admin``.
- **Security group** that admits port 5432 from the mission Lambdas and from
  the operator prefix list named by ``rds_operator_prefix_list_name``. The
  instance has a public endpoint because operators are outside the VPC; the
  security group is what limits who can reach it. A mission with
  ``enable_mcp_server`` also admits the security group of its MCP server
  function, which reads the database from inside the VPC; see
  :ref:`mcp-server`.
- **Secret** ``swxsoc/prod/padre/timeseries/rds``: the owner's credentials.
- **Secret** ``swxsoc/prod/padre/timeseries/mcp-readonly``: the read-only
  role's credentials, for the MCP server.

The size is set by ``timeseries_database_instance_class``,
``timeseries_database_allocated_storage`` and
``timeseries_database_max_allocated_storage``.

Creating the read-only role
---------------------------
Terraform does not connect to Postgres, so it stores the read-only password
but does not create the role. After the first apply, run this once from a
machine whose address is in the operator prefix list:

.. code-block:: bash

   scripts/create_timeseries_readonly_role.sh padre

The script reads both secrets and creates ``mcp_readonly`` with ``SELECT`` on
every table in the ``public`` schema, now and later, a read-only session
default, a 15 second statement timeout and a limit of 5 connections. It is safe
to run again.

A session can turn the read-only default off for itself, so what keeps the role
from writing is that it holds no right to. The script therefore also takes from
``PUBLIC`` the right to create objects in the ``public`` schema, which changes
nothing in a database created on PostgreSQL 15 or later, and ends with an error
if the role could still create or change anything.

The grant on later tables covers tables created by ``timeseries_admin``.
Whatever loads data into this database must create its tables as that user,
or the read-only role will not see them.

A mission with an MCP server keeps a second database on this instance,
``padre_mcp`` for ``prod-padre``, for the server's tokens and sessions. It is
created by ``scripts/create_mcp_token_store.sh`` and the read-only role cannot
connect to it; see :ref:`mcp-server`.
