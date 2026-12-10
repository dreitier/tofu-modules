variable "sops_file" {
  type        = string
  description = "SOPS-encrypted secrets file (config/sops-secrets.yaml)"
}

variable "name" {
  type = string
}

variable "location" {
  type        = string
  description = "Hetzner location, e.g. fsn1 – the same as the targets'"
}

variable "load_balancer_type" {
  type    = string
  default = "lb11"
}

variable "network_id" {
  type = string
}

variable "private_ip" {
  type        = string
  description = "Fixed private IP of the load balancer in the network (clients and certificates point at it)"
}

variable "target_label_selector" {
  type        = string
  description = "Servers that receive the traffic, Hetzner label selector, e.g. cluster=example,role=controlplane"
}

variable "services" {
  type = map(object({
    listen_port      = number
    destination_port = number
  }))
  description = "TCP services, e.g. { kube-api = { listen_port = 6443, destination_port = 6443 } }"
}

variable "health_check" {
  type = object({
    interval = optional(number, 10)
    timeout  = optional(number, 5)
    retries  = optional(number, 3)
  })
  default     = {}
  description = "TCP health check per service, seconds"
}

variable "labels" {
  type    = map(string)
  default = {}
}
