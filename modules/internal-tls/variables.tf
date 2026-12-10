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
    size      = optional(number)
  })
  default     = {}
  nullable    = false
  description = "Private key of the TLS certificate issued by cert-manager (RSA, ECDSA or Ed25519; default size RSA 2048, ECDSA 384, none for Ed25519)"

  validation {
    condition     = contains(["RSA", "ECDSA", "Ed25519"], var.private_key.algorithm)
    error_message = "private_key.algorithm must be RSA, ECDSA or Ed25519."
  }

  validation {
    condition = contains(
      lookup({ RSA = [0, 2048, 3072, 4096, 8192], ECDSA = [0, 256, 384, 521] }, var.private_key.algorithm, [0]),
      coalesce(var.private_key.size, 0),
    )
    error_message = "private_key.size must be 2048, 3072, 4096 or 8192 for RSA, 256, 384 or 521 for ECDSA and unset for Ed25519."
  }
}
