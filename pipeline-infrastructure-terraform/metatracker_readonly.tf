///////////////////////////////////////
// MetaTracker read-only access for the MCP server
///////////////////////////////////////

// With mcp_server_data_source = "dev-metatracker" a mission's MCP server reads
// the MetaTracker database of the mission's development workspace, not its
// time-series database. The server runs in production only, so the two halves
// of that sit in two workspaces of this root:
//
// - the development workspace (this file) generates the password of a
//   read-only role, stores the role's credentials in a secret and admits the
//   server function's security group to the database;
// - the production workspace (mcp_server.tf) reads that secret by name and
//   gives its values to the function.
//
// Terraform does not connect to Postgres, so the role itself is created from
// the secret by scripts/create_metatracker_readonly_role.sh. The production
// MetaTracker database is not touched and still admits no MCP server.
locals {
  mcp_server_reads_dev_metatracker = var.mcp_server_data_source == "dev-metatracker"

  # The development half exists in the development workspace only.
  create_metatracker_readonly = var.enable_mcp_server && local.mcp_server_reads_dev_metatracker && !local.is_production

  metatracker_readonly_username = "mcp_readonly"

  # Spelled out, not built from secret_path_root, because both workspaces use
  # it: the production workspace reads what the development workspace wrote.
  dev_metatracker_readonly_secret_name = "swxsoc/dev/${local.mission_slug}/processing/mcp-readonly"

  # The server function's security group belongs to the production workspace,
  # so this workspace finds it by its tags. Until production has created it
  # there is none and no rule is added; the next apply here picks it up. AWS
  # will not delete that group while the rule made from this names it, so the
  # rule has to go, with an apply here, before production can remove the
  # group (docs/user-guide/mcp-server.rst).
  metatracker_mcp_security_group_ids = local.create_metatracker_readonly ? toset(data.aws_security_groups.mcp_server_function[0].ids) : toset([])
}

data "aws_security_groups" "mcp_server_function" {
  count = local.create_metatracker_readonly ? 1 : 0

  filter {
    name   = "vpc-id"
    values = [data.aws_vpc.default.id]
  }

  tags = {
    "Mission"     = var.mission_name
    "Service"     = "mcp"
    "Environment" = "Production"
  }
}

// The password of the read-only role. Terraform only generates and stores it.
resource "random_password" "metatracker_readonly" {
  count   = local.create_metatracker_readonly ? 1 : 0
  length  = 48
  special = false
}

// Read-only credentials for the MCP server, in the shape of the other
// database secrets.
resource "aws_secretsmanager_secret" "metatracker_readonly" {
  count                   = local.create_metatracker_readonly ? 1 : 0
  kms_key_id              = aws_kms_key.default.key_id
  name                    = local.dev_metatracker_readonly_secret_name
  description             = "Read-only credentials for the ${var.mission_name} development MetaTracker database, for the MCP server"
  recovery_window_in_days = 30

  tags = merge(local.standard_tags, {
    "Service" = "mcp"
  })
}

resource "aws_secretsmanager_secret_version" "metatracker_readonly" {
  count     = local.create_metatracker_readonly ? 1 : 0
  secret_id = aws_secretsmanager_secret.metatracker_readonly[0].id
  secret_string = jsonencode({
    username = local.metatracker_readonly_username
    password = random_password.metatracker_readonly[0].result
    host     = aws_db_instance.rds_instance.address
    port     = aws_db_instance.rds_instance.port
    dbname   = aws_db_instance.rds_instance.db_name
    engine   = "postgres"
  })
}
