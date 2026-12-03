# OpenViking (context database for AI agents): one server pod, API + Web Studio (/studio) + MCP (/mcp) on
# port 1933, internal only (Ingress on the internal ingress class). TLS either by cert-manager (var.cluster_issuer)
# or by the ingress controller's default certificate (cluster_issuer = null, e.g. a wildcard *.intern.<domain>).
# Fully local: embeddings from an Ollama pod in the same namespace (not exposed), no VLM (optional – L0/L1
# summaries are then built from the content directly; a local LLM on CPU-only workers would be too slow).
# ov.conf is rendered by an ExternalSecret from OpenBao/Vault (root API key) – no secret in the state.
# Data (AGFS file store + local vector DB) on a PVC (prevent_destroy); the SQLite task queue on an emptyDir
# (SQLite on NFS is unreliable – pending indexing tasks are lost on a restart, the stored data is not).

locals {
  name        = "openviking"
  labels      = { "app.kubernetes.io/name" = local.name }
  config_dir  = "/etc/openviking"
  data_dir    = "/data"
  queue_dir   = "/var/lib/openviking-queue"
  config_name = "openviking-config"

  ollama_name   = "ollama"
  ollama_labels = { "app.kubernetes.io/name" = local.ollama_name }
  ollama_url    = "http://${local.ollama_name}.${var.namespace}.svc.cluster.local:11434"

  # ov.conf (JSON) as an External Secrets template; {{ .x }} are filled from OpenBao/Vault. trim: a value written
  # with `bao kv put key=-` ends in a newline, which is an invalid control character inside a JSON string
  ov_conf = jsonencode({
    server = {
      host         = "0.0.0.0"
      port         = 1933
      root_api_key = "{{ .root_api_key | trim }}"
    }
    storage = {
      workspace = local.data_dir
      vectordb  = { name = "context", backend = "local" }
      agfs = {
        backend = "local"
        queuefs = { db_path = "${local.queue_dir}/queue.db" }
      }
    }
    embedding = {
      dense = {
        provider  = "ollama"
        api_base  = "${local.ollama_url}/v1"
        api_key   = "ollama" # placeholder, Ollama doesn't check it
        model     = var.embedding.model
        dimension = var.embedding.dimension
      }
    }
  })
}

resource "kubernetes_namespace_v1" "this" {
  metadata {
    name = var.namespace
  }
}

resource "kubernetes_manifest" "config" {
  manifest = {
    apiVersion = "external-secrets.io/v1"
    kind       = "ExternalSecret"
    metadata   = { name = local.config_name, namespace = kubernetes_namespace_v1.this.metadata[0].name }
    spec = {
      refreshInterval = "15m"
      secretStoreRef  = { name = var.secret_store_name, kind = "ClusterSecretStore" }
      target = {
        name           = local.config_name
        creationPolicy = "Owner"
        template       = { data = { "ov.conf" = local.ov_conf } }
      }
      data = [{ secretKey = "root_api_key", remoteRef = { key = var.root_api_key_kv_name, property = var.root_api_key_property } }]
    }
  }
}

resource "kubernetes_persistent_volume_claim_v1" "data" {
  metadata {
    name      = "${local.name}-data"
    namespace = kubernetes_namespace_v1.this.metadata[0].name
  }
  spec {
    access_modes       = ["ReadWriteOnce"]
    storage_class_name = var.storage_class_name
    resources {
      requests = { storage = var.storage_size }
    }
  }
  wait_until_bound = false

  lifecycle {
    prevent_destroy = true
  }
}

resource "kubernetes_deployment_v1" "this" {
  metadata {
    name      = local.name
    namespace = kubernetes_namespace_v1.this.metadata[0].name
    labels    = local.labels
  }
  spec {
    replicas = 1
    # One writer on the local vector DB – never two pods at once
    strategy {
      type = "Recreate"
    }
    selector {
      match_labels = local.labels
    }
    template {
      metadata {
        labels = local.labels
        # Roll on template changes (model, storage layout); key rotation in OpenBao/Vault needs a manual restart
        annotations = { "checksum/config" = sha256(local.ov_conf) }
      }
      spec {
        container {
          name  = local.name
          image = var.image

          port {
            name           = "http"
            container_port = 1933
          }
          env {
            name  = "OPENVIKING_CONFIG_FILE"
            value = "${local.config_dir}/ov.conf"
          }
          # No bundled bot gateway
          env {
            name  = "OPENVIKING_WITH_BOT"
            value = "0"
          }
          env {
            name  = "OPENVIKING_PUBLIC_BASE_URL"
            value = "https://${var.hostname}"
          }

          liveness_probe {
            http_get {
              path = "/health"
              port = "http"
            }
            initial_delay_seconds = 30
            period_seconds        = 30
          }
          # /ready also checks the embedding provider (Ollama) – not ready until the model is pulled
          readiness_probe {
            http_get {
              path = "/ready"
              port = "http"
            }
            # Short period: the pod is back in the Service (and the Ingress) as soon as it is ready; same 60 s tolerance
            initial_delay_seconds = 5
            period_seconds        = 5
            failure_threshold     = 12
          }

          resources {
            requests = try(var.resources.openviking.requests, null)
            limits   = try(var.resources.openviking.limits, null)
          }
          security_context {
            allow_privilege_escalation = false
          }

          volume_mount {
            name       = "config"
            mount_path = local.config_dir
            read_only  = true
          }
          volume_mount {
            name       = "data"
            mount_path = local.data_dir
          }
          volume_mount {
            name       = "queue"
            mount_path = local.queue_dir
          }
        }

        volume {
          name = "config"
          secret {
            secret_name = local.config_name
          }
        }
        volume {
          name = "data"
          persistent_volume_claim {
            claim_name = kubernetes_persistent_volume_claim_v1.data.metadata[0].name
          }
        }
        volume {
          name = "queue"
          empty_dir {}
        }
      }
    }
  }

  # Roll OpenViking only after the Ollama rollout is done: /ready (and indexing) needs the embedding provider, and
  # with both pods replaced in parallel OpenViking came up while Ollama was still loading the model.
  # Relies on wait_for_rollout of the Ollama deployment (readiness = model present).
  depends_on = [kubernetes_manifest.config, kubernetes_deployment_v1.ollama, kubernetes_service_v1.ollama]
}

resource "kubernetes_service_v1" "this" {
  metadata {
    name      = local.name
    namespace = kubernetes_namespace_v1.this.metadata[0].name
    labels    = local.labels
  }
  spec {
    selector = local.labels
    port {
      name        = "http"
      port        = 1933
      target_port = "http"
    }
  }
}

resource "kubernetes_ingress_v1" "this" {
  metadata {
    name      = local.name
    namespace = kubernetes_namespace_v1.this.metadata[0].name
    # No issuer: TLS ends at the ingress controller with its default certificate, the Ingress has no tls section
    annotations = var.cluster_issuer == null ? {} : { "cert-manager.io/cluster-issuer" = var.cluster_issuer }
  }
  spec {
    ingress_class_name = var.ingress_class
    dynamic "tls" {
      for_each = var.cluster_issuer == null ? [] : [1]
      content {
        hosts       = [var.hostname]
        secret_name = "${local.name}-tls"
      }
    }
    rule {
      host = var.hostname
      http {
        path {
          path      = "/"
          path_type = "Prefix"
          backend {
            service {
              name = kubernetes_service_v1.this.metadata[0].name
              port {
                name = "http"
              }
            }
          }
        }
      }
    }
  }
}

# --- Ollama (embedding server) -----------------------------------------------------------------------------

resource "kubernetes_persistent_volume_claim_v1" "ollama" {
  metadata {
    name      = "${local.ollama_name}-models"
    namespace = kubernetes_namespace_v1.this.metadata[0].name
  }
  spec {
    access_modes       = ["ReadWriteOnce"]
    storage_class_name = var.storage_class_name
    resources {
      requests = { storage = var.ollama_storage_size }
    }
  }
  wait_until_bound = false
}

resource "kubernetes_deployment_v1" "ollama" {
  metadata {
    name      = local.ollama_name
    namespace = kubernetes_namespace_v1.this.metadata[0].name
    labels    = local.ollama_labels
  }
  # Explicit (provider default): OpenViking depends on this deployment and must wait until Ollama is ready
  wait_for_rollout = true
  spec {
    replicas = 1
    # RollingUpdate (var.ollama_rolling_update), new pod first: Ollama is stateless apart from the model cache, so
    # the old pod keeps serving embeddings until the new one has the model – OpenViking never loses its provider
    # during an Ollama update. Only for storage without an attach step (e.g. nfs-csi), where both pods can mount the
    # RWO PVC (also across nodes); block volumes (hcloud-volumes) attach to one node only → Recreate.
    # The pull of an already cached model is a no-op, blobs are content-addressed.
    strategy {
      type = var.ollama_rolling_update ? "RollingUpdate" : "Recreate"
      dynamic "rolling_update" {
        for_each = var.ollama_rolling_update ? [1] : []
        content {
          max_surge       = "1"
          max_unavailable = "0"
        }
      }
    }
    selector {
      match_labels = local.ollama_labels
    }
    template {
      metadata {
        labels = local.ollama_labels
      }
      spec {
        container {
          name  = local.ollama_name
          image = var.ollama_image
          # Serve and make sure the embedding model is present (pull is a no-op once it is on the PVC)
          command = ["/bin/sh", "-ec"]
          args = [<<-EOT
            ollama serve &
            pid=$!
            until ollama list >/dev/null 2>&1; do sleep 1; done
            ollama pull "$EMBEDDING_MODEL"
            wait $pid
          EOT
          ]
          env {
            name  = "EMBEDDING_MODEL"
            value = var.embedding.model
          }
          env {
            name  = "OLLAMA_HOST"
            value = "0.0.0.0:11434"
          }
          # Keep the embedding model loaded (no cold start per request)
          env {
            name  = "OLLAMA_KEEP_ALIVE"
            value = "-1"
          }
          port {
            name           = "http"
            container_port = 11434
          }
          # Ready only once the model is pulled (OpenViking's /ready would fail otherwise)
          readiness_probe {
            exec {
              command = ["/bin/sh", "-c", "ollama list | grep -q \"^$EMBEDDING_MODEL\""]
            }
            initial_delay_seconds = 10
            period_seconds        = 15
          }
          liveness_probe {
            http_get {
              path = "/"
              port = "http"
            }
            initial_delay_seconds = 30
            period_seconds        = 30
          }
          resources {
            requests = try(var.resources.ollama.requests, null)
            limits   = try(var.resources.ollama.limits, null)
          }
          volume_mount {
            name       = "models"
            mount_path = "/root/.ollama"
          }
        }
        volume {
          name = "models"
          persistent_volume_claim {
            claim_name = kubernetes_persistent_volume_claim_v1.ollama.metadata[0].name
          }
        }
      }
    }
  }
}

resource "kubernetes_service_v1" "ollama" {
  metadata {
    name      = local.ollama_name
    namespace = kubernetes_namespace_v1.this.metadata[0].name
    labels    = local.ollama_labels
  }
  spec {
    selector = local.ollama_labels
    port {
      name        = "http"
      port        = 11434
      target_port = "http"
    }
  }
}
