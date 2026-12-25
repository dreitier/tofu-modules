# Further networks, each behind its own routing peer (var.routed_networks), e.g. a VPC with a jump host that runs the
# NetBird client. Every network has its own peer group: a member of routing-peers (main.tf) would become a router of
# the private network, and the policies to the gateway itself would apply to it.

locals {
  routed_network_resources = merge([for n, net in var.routed_networks : {
    for r, res in net.resources : "${n}/${r}" => merge(res, { network = n, name = "${n}-${r}" })
  }]...)
  routed_network_policies = merge([for n, net in var.routed_networks : {
    for p, policy in net.policies : "${n}/${p}" => merge(policy, { network = n, name = "${n}-${p}" })
  }]...)
}

resource "netbird_group" "routed_network_peers" {
  for_each = var.routed_networks
  name     = "routing-peers-${each.key}"
}

# One-off key for the routing peer, valid 24 h. New one: bump the network's setup_key_generation
resource "netbird_setup_key" "routed_network" {
  for_each = var.routed_networks

  name           = "${each.key}-${each.value.setup_key_generation}"
  type           = "one-off"
  usage_limit    = 1
  expiry_seconds = 86400
  auto_groups    = [netbird_group.routed_network_peers[each.key].id]
  ephemeral      = false
  revoked        = false
}

resource "netbird_network" "routed" {
  for_each = var.routed_networks

  name        = each.key
  description = each.value.description
}

resource "netbird_network_router" "routed" {
  for_each = var.routed_networks

  network_id  = netbird_network.routed[each.key].id
  peer_groups = [netbird_group.routed_network_peers[each.key].id]
  masquerade  = true
  metric      = 9999
  enabled     = true
}

resource "netbird_group" "routed_network_resource" {
  for_each = local.routed_network_resources
  name     = "res-${each.value.name}"
}

resource "netbird_network_resource" "routed" {
  for_each = local.routed_network_resources

  network_id  = netbird_network.routed[each.value.network].id
  name        = each.value.name
  description = each.value.description
  address     = each.value.address
  groups      = [netbird_group.routed_network_resource[each.key].id]
  enabled     = true
}

resource "netbird_policy" "routed" {
  for_each = local.routed_network_policies

  name    = each.value.name
  enabled = true

  rule {
    name          = each.value.name
    action        = "accept"
    bidirectional = false
    enabled       = true
    protocol      = each.value.protocol
    ports         = each.value.ports
    sources       = [for g in each.value.sources : data.netbird_group.jwt[g].id]
    # null = the routing peer itself (its own IPs are delivered locally, see main.tf)
    destinations = [each.value.resource == null ? netbird_group.routed_network_peers[each.value.network].id : netbird_group.routed_network_resource["${each.value.network}/${each.value.resource}"].id]
  }
}
