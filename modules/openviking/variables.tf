variable "kube_config" {
  type        = string
  sensitive   = true
  description = "Kubeconfig of the cluster (output kube_config of the cluster unit)"
}

variable "namespace" {
  type    = string
  default = "openviking"
}

variable "image" {
  type        = string
  description = "OpenViking server image incl. tag (ghcr.io/volcengine/openviking)"
}

variable "hostname" {
  type        = string
  description = "Internal hostname of the Ingress (API, Studio, MCP), e.g. openviking.intern.<domain>"
}

variable "ingress_class" {
  type    = string
  default = "traefik-internal"
}

variable "cluster_issuer" {
  type        = string
  default     = null
  description = "cert-manager ClusterIssuer for the Ingress certificate; null = no tls section, TLS by the ingress controller's default certificate (wildcard)"
}

variable "storage_class_name" {
  type        = string
  default     = null
  description = "StorageClass of both PVCs; null = the cluster's default class. Can't be changed on an existing PVC (prevent_destroy)"
}

variable "storage_size" {
  type    = string
  default = "10Gi"
}

variable "secret_store_name" {
  type        = string
  default     = "openbao"
  description = "ClusterSecretStore (External Secrets) the root API key comes from"
}

variable "root_api_key_kv_name" {
  type        = string
  description = "KV path of the root API key in the secret store, e.g. k8s/prod/openviking (written by hand, without a trailing newline)"
}

variable "root_api_key_property" {
  type    = string
  default = "root_api_key"
}

variable "ollama_image" {
  type        = string
  description = "Ollama image incl. tag (embedding server, in-namespace, not exposed)"
}

variable "embedding" {
  type = object({
    model     = string
    dimension = number
    # num_ctx = num_batch of the model in tokens: Ollama embeds a text only as a whole (one physical batch) and its
    # embedding defaults (num_batch 2048, num_ctx 4k) reject longer chunks. 8192 = bge-m3's training context.
    # null = Ollama defaults.
    context_length = optional(number, 8192)
  })
  default = {
    # Multilingual (German + English), 1024 dimensions, ~1.2 GB, fine on CPU
    model     = "bge-m3"
    dimension = 1024
  }
  description = "Ollama embedding model. Changing model or dimension means re-indexing everything; context_length only needs a vectors-only re-index for chunks that failed before."
}

variable "ollama_storage_size" {
  type    = string
  default = "5Gi"
}

variable "ollama_rolling_update" {
  type        = bool
  default     = false
  description = "Update Ollama new-pod-first (no embedding gap) – only with storage both pods can mount at once (e.g. nfs-csi); false = Recreate (block volumes)"
}

variable "resources" {
  type = any
  default = {
    # Sized on hoellskitchen (bge-m3 on CPU, 2026-11)
    openviking = { requests = { cpu = "50m", memory = "512Mi" }, limits = { memory = "2Gi" } }
    ollama     = { requests = { cpu = "250m", memory = "2Gi" }, limits = { memory = "4Gi" } }
  }
  description = "Kubernetes resources {openviking = {requests, limits}, ollama = {…}}; every container needs requests + a memory limit (Kyverno require-requests-limits)"
}

variable "oauth_enabled" {
  type        = bool
  default     = false
  description = "Native OAuth 2.1 for MCP clients (Claude, ChatGPT, …): consent in the Studio with an existing user key. Needs HTTPS on the issuer (public_hostname, else hostname)"
}

variable "public_hostname" {
  type        = string
  default     = null
  description = "Public hostname for agents outside the VPN (only OAuth + MCP paths are routed, needs oauth_enabled); null = internal only. Becomes the OAuth issuer and OPENVIKING_PUBLIC_BASE_URL"
}

variable "public_ingress_class" {
  type    = string
  default = "traefik"
}

variable "public_cluster_issuer" {
  type        = string
  default     = "letsencrypt-prod"
  description = "cert-manager ClusterIssuer of the public Ingress (http-01)"
}

# Vision/language model for L0/L1 summaries and memory extraction; null = none (summaries stay empty, retrieval works
# on the content vectors). Document and session content is sent to the provider – only for instances without
# customer data. The provider API key is written by hand to api_key_kv_name (without a trailing newline); a key
# rotation needs a restart of the openviking Deployment (the pod reads ov.conf at start).
variable "vlm" {
  type = object({
    provider         = optional(string, "litellm")
    model            = string # e.g. "anthropic/claude-haiku-4-5" (LiteLLM route)
    api_key_kv_name  = string
    api_key_property = optional(string, "api_key")
    api_base         = optional(string)
    max_concurrent   = optional(number, 4) # upstream default 32 – far above a small tier's rate limit
    max_tokens       = optional(number)
    timeout          = optional(number)
  })
  default = null
}

# Nightly logical backup to S3 via IRSA; null = no backup. full = true: full dump of all accounts with the root key
# (OpenViking >= v0.5.10, needed for accounts with more than one user; register the user "default" in the account
# "default" once, see README.md). full = false: `ov backup` of one single-user account with the ADMIN key that is
# written to api_key_kv_name by hand.
variable "backup" {
  type = object({
    bucket           = string
    role_arn         = string # IRSA role for the service account openviking-backup (s3:PutObject on the bucket)
    aws_cli_image    = string
    full             = optional(bool, false)  # all accounts incl. users, groups, ACLs, vectors; uses root_api_key_kv_name
    task_timeout     = optional(number, 3600) # full: seconds to wait for the server-side dump
    api_key_kv_name  = optional(string)       # required without full
    api_key_property = optional(string, "api_key")
    schedule         = optional(string, "30 2 * * *")
    prefix           = optional(string, "openviking")
    aws_region       = optional(string, "eu-central-1")
    include_vectors  = optional(bool, false) # dense vectors in the package: faster restore with the same embedding
    max_part_size    = optional(string)      # e.g. "256MB": multi-part package; needs a CLI that has --max-part-size (not v0.5.x)
  })
  default = null
  validation {
    condition     = var.backup == null || try(var.backup.full, false) || try(var.backup.api_key_kv_name, null) != null
    error_message = "backup.api_key_kv_name is required unless backup.full = true."
  }
}

variable "backup_resources" {
  type = any
  default = {
    backup = { requests = { cpu = "50m", memory = "256Mi" }, limits = { memory = "1Gi" } }
    upload = { requests = { cpu = "20m", memory = "128Mi" }, limits = { memory = "512Mi" } }
  }
  description = "Requests/limits of the backup job's containers {backup, upload}"
}

# Pod Security "restricted" (e.g. Kyverno require-run-as-nonroot, disallow-capabilities-strict,
# restrict-seccomp-strict). Off by default: the volumes must support fsGroup (block volumes do; check NFS first).
# Turning it on moves Ollama's PVC mount to /ollama (models stay where they are) and gives the existing PVC files
# the fsGroup once (OnRootMismatch).
variable "security_context" {
  type = object({
    enabled      = optional(bool, false)
    run_as_user  = optional(number, 10001)
    run_as_group = optional(number, 10001)
    fs_group     = optional(number, 10001)
  })
  default     = {}
  description = "Non-root pods (all containers incl. Ollama and the backup job), seccomp RuntimeDefault, all capabilities dropped"
}

variable "private_key" {
  type = object({
    algorithm = optional(string, "ECDSA")
    size      = optional(number)
  })
  default     = {}
  nullable    = false
  description = "Private key of the TLS certificate of the internal Ingress (cluster_issuer) issued by cert-manager (RSA, ECDSA or Ed25519; default size RSA 2048, ECDSA 384, none for Ed25519)"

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

variable "public_private_key" {
  type = object({
    algorithm = optional(string, "ECDSA")
    size      = optional(number)
  })
  default     = {}
  nullable    = false
  description = "Private key of the TLS certificate of the public Ingress (public_cluster_issuer), separate from private_key because an internal CA may not accept the same key type; default size RSA 2048, ECDSA 384, none for Ed25519"

  validation {
    condition     = contains(["RSA", "ECDSA", "Ed25519"], var.public_private_key.algorithm)
    error_message = "public_private_key.algorithm must be RSA, ECDSA or Ed25519."
  }

  validation {
    condition = contains(
      lookup({ RSA = [0, 2048, 3072, 4096, 8192], ECDSA = [0, 256, 384, 521] }, var.public_private_key.algorithm, [0]),
      coalesce(var.public_private_key.size, 0),
    )
    error_message = "public_private_key.size must be 2048, 3072, 4096 or 8192 for RSA, 256, 384 or 521 for ECDSA and unset for Ed25519."
  }
}
