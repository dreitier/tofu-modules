output "id" {
  value = hcloud_load_balancer.this.id
}

output "private_ip" {
  value       = hcloud_load_balancer_network.this.ip
  description = "Private IP of the load balancer – the endpoint for clients"
}
