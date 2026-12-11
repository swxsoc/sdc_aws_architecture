# Installs or updates the MCP server on its host. Run as root by the
# <environment>-<mission>-mcp-server-deploy SSM document, which exports the
# MCP_* settings below before this script and is where the shebang comes from.
#
#   MCP_REGION              AWS region of the secrets
#   MCP_REPOSITORY_URL      SSH URL of the server repository
#   MCP_REF                 Branch, tag or commit to deploy
#   MCP_DEPLOY_KEY_SECRET   Secret holding the repository's read-only deploy key
#   MCP_SERVICE_SECRET      Secret holding the generated service passwords
#   MCP_OAUTH_SECRET        Secret holding the OAuth client_id and client_secret
#   MCP_DATABASE_SECRET     Secret holding the read-only database credentials
#   MCP_SERVER_URL          Public https URL of the server, without a path
#   MCP_MISSION_NAME, MCP_SERVER_NAME, MCP_ENABLED_TOOLS,
#   MCP_OAUTH_PROVIDER_TYPE, MCP_OAUTH_PROVIDER_URL, MCP_OAUTH_ALLOWED_GROUPS
set -euo pipefail
umask 077
export HOME=/root

root=/opt/mcp-server
app="$root/app"
key="$root/ssh/id_deploy"

secret() {
  aws secretsmanager get-secret-value --region "$MCP_REGION" --secret-id "$1" \
    --query SecretString --output text
}

field() {
  jq -er --arg key "$2" \
    'if has($key) then .[$key] | tostring else error("missing key " + $key) end' <<<"$1"
}

# Source: a pinned checkout of the server repository, read with a deploy key.
install -d -m 700 "$root/ssh"
printf '%s\n' "$(secret "$MCP_DEPLOY_KEY_SECRET")" >"$key"
chmod 600 "$key"
export GIT_SSH_COMMAND="ssh -i $key -o IdentitiesOnly=yes -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile=$root/ssh/known_hosts"

if [ ! -d "$app/.git" ]; then
  git clone --quiet "$MCP_REPOSITORY_URL" "$app"
fi
git -C "$app" remote set-url origin "$MCP_REPOSITORY_URL"
git -C "$app" fetch --quiet --prune --tags origin
commit="$(git -C "$app" rev-parse --verify --quiet "origin/$MCP_REF^{commit}" ||
  git -C "$app" rev-parse --verify "$MCP_REF^{commit}")"
git -C "$app" checkout --quiet --force --detach "$commit"
echo "Deploying $MCP_REF at $commit"

# Configuration: the server's own .env.core and .env.secrets, written from
# Secrets Manager on every deploy so a rotated secret needs only a redeploy.
service="$(secret "$MCP_SERVICE_SECRET")"
oauth="$(secret "$MCP_OAUTH_SECRET")"
database="$(secret "$MCP_DATABASE_SECRET")"

# Read every value before writing, so a missing key stops the deploy here.
database_host="$(field "$database" host)"
database_port="$(field "$database" port)"
database_user="$(field "$database" username)"
database_password="$(field "$database" password)"
database_name="$(field "$database" dbname)"
token_db_password="$(field "$service" token_db_password)"
postgres_password="$(field "$service" postgres_password)"
session_secret_key="$(field "$service" session_secret_key)"
oauth_client_id="$(field "$oauth" client_id)"
oauth_client_secret="$(field "$oauth" client_secret)"

cat >"$app/.env.core" <<EOF
DB_HOST=$database_host
DB_PORT=$database_port
DB_USER=$database_user
VALID_DATABASES=$database_name
DEFAULT_DATABASE=$database_name
DB_TIMEOUT=10
QUERY_TIMEOUT=30

TOKEN_DB_HOST=nasa-mcp-postgres
TOKEN_DB_PORT=5432
TOKEN_DB_USER=token_manager
TOKEN_DB_NAME=nasa_mcp_db

SERVER_HOST=0.0.0.0
SERVER_PORT=8000
SERVER_URL=$MCP_SERVER_URL
MCP_BASE_PATH=/mcp
MISSION_NAME=$MCP_MISSION_NAME
MCP_SERVER_NAME=$MCP_SERVER_NAME

OAUTH_PROVIDER_TYPE=$MCP_OAUTH_PROVIDER_TYPE
OAUTH_PROVIDER_URL=$MCP_OAUTH_PROVIDER_URL
OAUTH_CLIENT_ID=$oauth_client_id
OAUTH_REDIRECT_URI=$MCP_SERVER_URL/mcp/auth/callback
OAUTH_ALLOWED_GROUPS=$MCP_OAUTH_ALLOWED_GROUPS
FILE_SERVING_ENABLED=false
SESSION_TTL_SECONDS=86400
TOKEN_TTL_DAYS=30

ENABLED_TOOLS=$MCP_ENABLED_TOOLS
EOF

cat >"$app/.env.secrets" <<EOF
DB_PASSWORD=$database_password
TOKEN_DB_PASSWORD=$token_db_password
POSTGRES_PASSWORD=$postgres_password
SESSION_SECRET_KEY=$session_secret_key
OAUTH_CLIENT_SECRET=$oauth_client_secret
EOF

cd "$app"
bash scripts/merge_env.sh >/dev/null
chmod 600 .env .env.core .env.secrets

docker compose -f docker-compose.aws.yml up --detach --build --remove-orphans

# The auth status route answers without credentials once the server is up.
for attempt in $(seq 1 36); do
  if curl -fsS -o /dev/null http://127.0.0.1:8000/mcp/auth/status; then
    docker image prune --force >/dev/null
    echo "MCP server is up at $MCP_SERVER_URL/mcp ($commit)"
    exit 0
  fi
  sleep 5
done

echo "The MCP server did not answer on port 8000 within 3 minutes" >&2
docker compose -f docker-compose.aws.yml ps >&2
docker logs --tail 50 nasa-mcp-server >&2 || true
exit 1
