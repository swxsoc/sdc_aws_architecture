#!/usr/bin/env bash
# Create or update the MCP server's token store on a mission's time-series
# database instance.
#
# The MCP server keeps its bearer tokens and browser sessions in a database
# of its own, <mission>_mcp, on the instance that holds the time-series data.
# Terraform creates the instance and stores the passwords. It does not connect
# to Postgres, so the database, its schema and the token_manager role are
# created here, from the schema file in the server's repository. Run this once
# after the first apply with enable_mcp_server, and again after anything that
# changes the token-store password or that schema file. Running it twice is
# safe.
#
# Usage:
#   scripts/create_mcp_token_store.sh <mission> <server checkout> [region]
#   scripts/create_mcp_token_store.sh padre ../NASA-MCP-Server
#
# The checkout must be at the commit or tag of the server that is deployed, so
# the database gets the schema that version expects.
#
# token_manager is limited to 40 connections, so that the function cannot use
# up the instance the time-series data shares. Each running copy of the
# function holds one, and the copies of the version before a deployment keep
# theirs for a few minutes, so keep the limit at several times the function's
# mcp_server_reserved_concurrency. MCP_TOKEN_DB_CONNECTION_LIMIT overrides it.
#
# Needs: aws, jq and psql, a checkout of the MCP server repository, and a
# network path to the database: your address in the operator prefix list or,
# for a private database, a forwarded port and PGHOSTADDR=127.0.0.1.
set -euo pipefail

usage="usage: $0 <mission> <server checkout> [region]"
mission="${1:?$usage}"
checkout="${2:?$usage}"
region="${3:-us-east-1}"
slug="${mission//_/-}"
root="swxsoc/prod/${slug}"
token_db="${mission}_mcp"
token_role="token_manager" # The role name is fixed by the schema file.
connection_limit="${MCP_TOKEN_DB_CONNECTION_LIMIT:-40}"
schema_file="${checkout%/}/auth/bearer_tokens.sql"

if [[ ! "$connection_limit" =~ ^[1-9][0-9]*$ ]]; then
  echo "MCP_TOKEN_DB_CONNECTION_LIMIT must be a whole number of at least 1, not '${connection_limit}'." >&2
  exit 1
fi

if [[ ! -f "$schema_file" ]]; then
  echo "No auth/bearer_tokens.sql in ${checkout}: pass a checkout of the MCP server repository." >&2
  exit 1
fi

# The function keeps its browser sessions in Postgres and stops at startup if
# their table is missing. A schema file without it is from a version of the
# server that cannot run in the function.
if ! grep -q 'browser_sessions' "$schema_file"; then
  echo "auth/bearer_tokens.sql in ${checkout} has no nasa_mcp.browser_sessions table: check out the server version that is deployed." >&2
  exit 1
fi

secret() {
  aws secretsmanager get-secret-value --region "$region" \
    --secret-id "$1" --query SecretString --output text
}

admin_json="$(secret "${root}/timeseries/rds")"
service_json="$(secret "${root}/mcp/service")"

host="$(jq -r .host <<<"$admin_json")"
port="$(jq -r .port <<<"$admin_json")"
dbname="$(jq -r .dbname <<<"$admin_json")"
admin_user="$(jq -r .username <<<"$admin_json")"

# Passwords travel in the environment, never on a command line.
export PGPASSWORD
PGPASSWORD="$(jq -r .password <<<"$admin_json")"
export TOKEN_DB_PASSWORD
TOKEN_DB_PASSWORD="$(jq -er .token_db_password <<<"$service_json")" || {
  echo "Secret ${root}/mcp/service has no token_db_password: apply Terraform with enable_mcp_server first." >&2
  exit 1
}

# The database is created from the owner's own database, because a database
# cannot be created from inside itself.
psql "host=${host} port=${port} dbname=${dbname} user=${admin_user} sslmode=require" \
  --set ON_ERROR_STOP=1 --quiet \
  --set token_db="$token_db" <<'SQL'
-- Create the database on the first run only.
SELECT format('CREATE DATABASE %I', :'token_db')
WHERE NOT EXISTS (SELECT FROM pg_database WHERE datname = :'token_db') \gexec

-- Every role may connect to a new database. Only the owner and the role
-- granted below should reach this one: the read-only role must not.
REVOKE CONNECT ON DATABASE :"token_db" FROM PUBLIC;
SQL

# The schema file expects the password in the psql variable TOKEN_DB_PASSWORD.
# It creates the role on the first run and resets its password on later ones,
# and needs no more than the owner has: CREATEROLE and ownership of the
# database.
psql "host=${host} port=${port} dbname=${token_db} user=${admin_user} sslmode=require" \
  --set ON_ERROR_STOP=1 --quiet \
  --set token_db="$token_db" --set role="$token_role" \
  --set connection_limit="$connection_limit" \
  --set schema_file="$schema_file" <<'SQL'
\set TOKEN_DB_PASSWORD `printenv TOKEN_DB_PASSWORD`

-- A second run finds everything in place; keep it from saying so line by line.
SET client_min_messages = warning;
\include :schema_file

-- The schema file grants the role its tables. It also has to get in.
GRANT CONNECT ON DATABASE :"token_db" TO :"role";

-- Bound what the function can take from the instance it shares.
ALTER ROLE :"role" CONNECTION LIMIT :connection_limit;
SQL

echo "Role ${token_role} and its schema are ready on ${token_db} at ${host}."
