# Hetzner Cloud load balancer on the private network only (no public interface): TCP services to servers
# selected by label, over their private IPs. Built for the Kubernetes API of a cluster with several control plane
# nodes (one fixed endpoint for kubectl/OpenTofu instead of a single node's IP); any internal TCP service works.
# New servers with matching labels become targets automatically. The health check is TCP – an HTTP check on
# /readyz would need anonymous access to the API server.

resource "hcloud_load_balancer" "this" {
  name               = var.name
  load_balancer_type = var.load_balancer_type
  location           = var.location
  labels             = var.labels

  algorithm {
    type = "round_robin"
  }

  lifecycle {
    # clients and certificates (tls-san) point at its fixed private IP
    prevent_destroy = true
  }
}

resource "hcloud_load_balancer_network" "this" {
  load_balancer_id        = hcloud_load_balancer.this.id
  network_id              = var.network_id
  ip                      = var.private_ip
  enable_public_interface = false
}

resource "hcloud_load_balancer_target" "this" {
  load_balancer_id = hcloud_load_balancer.this.id
  type             = "label_selector"
  label_selector   = var.target_label_selector
  use_private_ip   = true

  # private targets need the load balancer in the network first
  depends_on = [hcloud_load_balancer_network.this]
}

resource "hcloud_load_balancer_service" "this" {
  for_each = var.services

  load_balancer_id = hcloud_load_balancer.this.id
  protocol         = "tcp"
  listen_port      = each.value.listen_port
  destination_port = each.value.destination_port

  health_check {
    protocol = "tcp"
    port     = each.value.destination_port
    interval = var.health_check.interval
    timeout  = var.health_check.timeout
    retries  = var.health_check.retries
  }
}
