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
  })
  default = {
    # Multilingual (German + English), 1024 dimensions, ~1.2 GB, fine on CPU
    model     = "bge-m3"
    dimension = 1024
  }
  description = "Ollama embedding model. Changing model or dimension means re-indexing everything."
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
