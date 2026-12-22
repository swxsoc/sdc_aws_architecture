#!/usr/bin/env bash
# Create or update the MCP server's read-only role on a mission's development
# MetaTracker database.
#
# With mcp_server_data_source = "dev-metatracker", Terraform stores two
# secrets in the mission's development workspace: the database owner's
# credentials, which the pipeline already uses, and the read-only role's
# credentials. It does not connect to Postgres, so the role itself is created
# here. Run this once after the development workspace has been applied with
# that setting, and again after anything that changes the read-only password.
# Running it twice is safe.
#
# The role's settings match scripts/create_timeseries_readonly_role.sh, and
# its statement timeout matches the QUERY_TIMEOUT the server function is given
# (mcp_server.tf). Change them together.
#
# Usage:
#   scripts/create_metatracker_readonly_role.sh <mission> [region]
#   scripts/create_metatracker_readonly_role.sh padre
#
# Needs: aws, jq and psql, and a network path to the database (your address
# must be in the operator prefix list).
set -euo pipefail

mission="${1:?usage: $0 <mission> [region]}"
region="${2:-us-east-1}"
slug="${mission//_/-}"
root="swxsoc/dev/${slug}/processing"

secret() {
  aws secretsmanager get-secret-value --region "$region" \
    --secret-id "$1" --query SecretString --output text
}

admin_json="$(secret "${root}/rds")"
readonly_json="$(secret "${root}/mcp-readonly")"

host="$(jq -r .host <<<"$admin_json")"
port="$(jq -r .port <<<"$admin_json")"
dbname="$(jq -r .dbname <<<"$admin_json")"
admin_user="$(jq -r .username <<<"$admin_json")"
readonly_user="$(jq -r .username <<<"$readonly_json")"

# The read-only secret is written from the same instance. If the two disagree,
# the development workspace has not been applied since the database changed.
if [[ "$(jq -r .host <<<"$readonly_json")" != "$host" || "$(jq -r .dbname <<<"$readonly_json")" != "$dbname" ]]; then
  echo "The read-only secret names a different database than ${root}/rds; apply the development workspace first." >&2
  exit 1
fi

# Passwords travel in the environment, never on a command line.
export PGPASSWORD
PGPASSWORD="$(jq -r .password <<<"$admin_json")"
export READONLY_PASSWORD
READONLY_PASSWORD="$(jq -r .password <<<"$readonly_json")"

psql "host=${host} port=${port} dbname=${dbname} user=${admin_user} sslmode=require" \
  --set ON_ERROR_STOP=1 --quiet \
  --set role="$readonly_user" --set dbname="$dbname" <<'SQL'
\set pw `printenv READONLY_PASSWORD`

-- Create the role on the first run only.
SELECT format('CREATE ROLE %I LOGIN', :'role')
WHERE NOT EXISTS (SELECT FROM pg_roles WHERE rolname = :'role') \gexec

ALTER ROLE :"role" WITH LOGIN PASSWORD :'pw' CONNECTION LIMIT 5;

-- Read access to everything in the public schema, now and later. The default
-- privileges cover tables created by the role running this script, which is
-- the owner the pipeline connects as, so tables MetaTracker adds are covered.
GRANT CONNECT ON DATABASE :"dbname" TO :"role";
GRANT USAGE ON SCHEMA public TO :"role";
GRANT SELECT ON ALL TABLES IN SCHEMA public TO :"role";
ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT SELECT ON TABLES TO :"role";

-- A database created before PostgreSQL 15 lets every role create objects in
-- its public schema, and a version upgrade keeps that. A session can turn the
-- read-only default below off for itself, so privileges are what keep this
-- role from writing: take that right from PUBLIC. The schema's owner keeps
-- it; any other role that relied on it needs its own GRANT CREATE.
REVOKE CREATE ON SCHEMA public FROM PUBLIC;

-- Queries are written by a model: keep sessions read-only and short.
ALTER ROLE :"role" SET default_transaction_read_only = on;
ALTER ROLE :"role" SET statement_timeout = '15s';

-- Stop here, before reporting success, if the role could still write. Views
-- and foreign tables count, because a write through one changes real rows.
-- So do rights on single columns, and on sequences, whose values the tables'
-- keys come from. The CASE keeps each function to the kind it accepts.
SELECT has_schema_privilege(:'role', 'public', 'CREATE')
       OR has_database_privilege(:'role', :'dbname', 'CREATE')
       OR EXISTS (
         SELECT FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
         WHERE n.nspname = 'public'
           AND CASE
                 WHEN c.relkind IN ('r', 'p', 'v', 'f') THEN
                   has_table_privilege(:'role', c.oid, 'INSERT, UPDATE, DELETE, TRUNCATE')
                   OR has_any_column_privilege(:'role', c.oid, 'INSERT, UPDATE')
                 WHEN c.relkind = 'S' THEN
                   has_sequence_privilege(:'role', c.oid, 'USAGE, UPDATE')
                 ELSE false
               END
       ) AS can_write \gset
\if :can_write
  DO $$ BEGIN RAISE EXCEPTION 'the read-only role can still create or change objects in this database'; END $$;
\endif
SQL

echo "Role ${readonly_user} is ready on ${dbname} at ${host}."
