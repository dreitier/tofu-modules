output "gateway_setup_key" {
  description = "One-off setup key of the routing peer (valid 24 h): terragrunt output -raw gateway_setup_key"
  value       = netbird_setup_key.gateway.key
  sensitive   = true
}

output "routed_network_setup_keys" {
  description = "One-off setup keys of the routing peers of var.routed_networks (valid 24 h): terragrunt output -json routed_network_setup_keys"
  value       = { for k, v in netbird_setup_key.routed_network : k => v.key }
  sensitive   = true
}
