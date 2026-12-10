# hcloud-internal-lb

Hetzner Cloud load balancer on the private network only (no public interface): TCP services to the servers of a
label selector, over their private IPs. Built for the Kubernetes API of a cluster with several control plane
nodes – one fixed endpoint for kubectl and OpenTofu instead of a single node's IP. Servers that get matching labels
later become targets on their own. The health check is TCP (an HTTP check on `/readyz` would need anonymous access
to the API server). The load balancer keeps `prevent_destroy`: clients and the API server certificate (`tls-san`)
point at its private IP.

<!-- BEGIN_TF_DOCS -->
## Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| <a name="input_health_check"></a> [health\_check](#input\_health\_check) | TCP health check per service, seconds | <pre>object({<br/>    interval = optional(number, 10)<br/>    timeout  = optional(number, 5)<br/>    retries  = optional(number, 3)<br/>  })</pre> | `{}` | no |
| <a name="input_labels"></a> [labels](#input\_labels) | n/a | `map(string)` | `{}` | no |
| <a name="input_load_balancer_type"></a> [load\_balancer\_type](#input\_load\_balancer\_type) | n/a | `string` | `"lb11"` | no |
| <a name="input_location"></a> [location](#input\_location) | Hetzner location, e.g. fsn1 – the same as the targets' | `string` | n/a | yes |
| <a name="input_name"></a> [name](#input\_name) | n/a | `string` | n/a | yes |
| <a name="input_network_id"></a> [network\_id](#input\_network\_id) | n/a | `string` | n/a | yes |
| <a name="input_private_ip"></a> [private\_ip](#input\_private\_ip) | Fixed private IP of the load balancer in the network (clients and certificates point at it) | `string` | n/a | yes |
| <a name="input_services"></a> [services](#input\_services) | TCP services, e.g. { kube-api = { listen\_port = 6443, destination\_port = 6443 } } | <pre>map(object({<br/>    listen_port      = number<br/>    destination_port = number<br/>  }))</pre> | n/a | yes |
| <a name="input_sops_file"></a> [sops\_file](#input\_sops\_file) | SOPS-encrypted secrets file (config/sops-secrets.yaml) | `string` | n/a | yes |
| <a name="input_target_label_selector"></a> [target\_label\_selector](#input\_target\_label\_selector) | Servers that receive the traffic, Hetzner label selector, e.g. cluster=example,role=controlplane | `string` | n/a | yes |

## Outputs

| Name | Description |
| ---- | ----------- |
| <a name="output_id"></a> [id](#output\_id) | n/a |
| <a name="output_private_ip"></a> [private\_ip](#output\_private\_ip) | Private IP of the load balancer – the endpoint for clients |
<!-- END_TF_DOCS -->
