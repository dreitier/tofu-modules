variable "kube_config" {
  type        = string
  sensitive   = true
  description = "Kubeconfig of the cluster (output kube_config of the cluster unit)"
}

variable "namespace" {
  type        = string
  default     = "traefik-internal"
  description = "Namespace of the internal Traefik"
}

variable "ingress_class" {
  type    = string
  default = "traefik-internal"
}

variable "internal_domain" {
  type = string
}

variable "issuer" {
  type    = string
  default = "letsencrypt-prod-dns"
}

variable "private_key" {
  type = object({
    algorithm = optional(string, "ECDSA")
    size      = optional(number, 384)
  })
  default     = {}
  nullable    = false
  description = "Private key of the TLS certificate issued by cert-manager (RSA, ECDSA or Ed25519; size is ignored for Ed25519)"

  validation {
    condition     = contains(["RSA", "ECDSA", "Ed25519"], var.private_key.algorithm)
    error_message = "private_key.algorithm must be RSA, ECDSA or Ed25519."
  }
}
