// Outputs we want to export to other terraform projects

output "mcp_server_url" {
  description = "URL MCP clients connect to, once the load balancer exists"
  value       = local.create_mcp_server_load_balancer ? "${local.mcp_server_url}/mcp" : null
}

output "mcp_server_instance_id" {
  description = "Instance ID of the MCP server host, for Session Manager and the deploy document"
  value       = one(aws_instance.mcp_server[*].id)
}

output "mcp_server_deploy_document" {
  description = "Name of the SSM document that installs or updates the MCP server"
  value       = one(aws_ssm_document.mcp_server_deploy[*].name)
}

output "mcp_server_load_balancer_dns_name" {
  description = "DNS name of the MCP server load balancer, for an alias record in a zone managed elsewhere"
  value       = one(aws_lb.mcp_server[*].dns_name)
}
