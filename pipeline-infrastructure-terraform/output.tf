// Outputs we want to export to other terraform projects

output "mcp_server_url" {
  description = "URL MCP clients connect to"
  value       = local.create_mcp_server ? "${local.mcp_server_url}${local.mcp_server_base_path}" : null
}

output "mcp_server_oauth_callback_url" {
  description = "Callback URL to register on the MCP server's OAuth app"
  value       = local.mcp_server_oauth_callback_url
}

output "mcp_server_api_endpoint" {
  description = "The MCP server HTTP API's own endpoint, which stops answering once a custom domain is configured"
  value       = one(aws_apigatewayv2_api.mcp_server[*].api_endpoint)
}

output "mcp_server_ecr_repository_url" {
  description = "ECR repository the MCP server image is pushed to"
  value       = one(aws_ecr_repository.mcp_server[*].repository_url)
}

output "mcp_server_domain_target" {
  description = "Regional domain name of the MCP server's custom domain, for a DNS record in a zone managed elsewhere"
  value       = one(aws_apigatewayv2_domain_name.mcp_server[*].domain_name_configuration[0].target_domain_name)
}
