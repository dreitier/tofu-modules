# OpenViking (context database for AI agents): one server pod, API + Web Studio (/studio) + MCP (/mcp) on
# port 1933, internal only (Ingress on the internal ingress class). TLS either by cert-manager (var.cluster_issuer)
# or by the ingress controller's default certificate (cluster_issuer = null, e.g. a wildcard *.intern.<domain>).
# Embeddings fully local: an Ollama pod in the same namespace (not exposed). VLM optional (var.vlm, e.g. Claude via
# LiteLLM): without one there are no L0/L1 summaries (abstracts/overviews) – a local LLM on CPU-only workers would be
# too slow. With one, document and session content goes to that provider.
# ov.conf is rendered by an ExternalSecret from OpenBao/Vault (root API key) – no secret in the state.
# Data (AGFS file store + local vector DB) on a PVC (prevent_destroy); the SQLite task queue on an emptyDir
# (SQLite on NFS is unreliable – pending indexing tasks are lost on a restart, the stored data is not).
# Optional (var.oauth_enabled): OpenViking's native OAuth 2.1 server for MCP clients (discovery, dynamic client
# registration, PKCE; consent in the Studio with the user's API key, opaque ovat_ tokens in {workspace}/oauth.db).
# Optional (var.public_hostname): a second Ingress on the public class with ONLY the OAuth and MCP paths, for
# agents running outside the VPN (claude.ai connectors, cloud agents); the issuer is then the public host.
# Optional (var.security_context): Pod Security "restricted" – non-root, seccomp RuntimeDefault, no capabilities;
# writable HOME on emptyDirs, Ollama's models under /ollama (existing PVC layout kept via OLLAMA_MODELS).
# Optional (var.backup): nightly logical backup by a CronJob → S3 via IRSA (PutObject only): var.backup.full = full
# dump of all accounts with the root key (>= v0.5.10), otherwise `ov backup` of one account (OVPack; rejected by
# OpenViking >= v0.5.9 for accounts with more than one user).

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

  # Pod security (var.security_context): non-root needs writable homes – the images use root-owned /app and /root
  psc         = var.security_context.enabled
  home_dir    = "/app/.openviking" # OpenViking's WORKDIR (relative paths), emptyDir when non-root
  ollama_home = local.psc ? "/ollama" : "/root/.ollama"

  # Public origin: OAuth issuer, WWW-Authenticate resource_metadata, MCP upload URLs
  public_base_url = "https://${coalesce(var.public_hostname, var.hostname)}"

  # Paths of the public Ingress: OAuth protocol (MCP SDK: /authorize, /token, /register, /revoke, well-known
  # metadata), Studio consent (SPA + /api/v1/auth/oauth/pending/<id>, /api/v1/auth/oauth-verify, the
  # cross-device fallback /oauth/authorize/page[/status]), MCP itself and the token-authorized MCP upload URL.
  # /health and /api/v1/fs/ls (read-only, needs a key): the Studio's first-use setup verifies the key with these two
  # calls and shows the consent page only after that (v0.5.10).
  # Everything else (REST API, admin API) answers 404 on the public host.
  public_paths = {
    "/.well-known"                  = "Prefix"
    "/authorize"                    = "Exact"
    "/token"                        = "Exact"
    "/register"                     = "Exact"
    "/revoke"                       = "Exact"
    "/oauth"                        = "Prefix"
    "/studio"                       = "Prefix"
    "/api/v1/auth/oauth"            = "Prefix"
    "/api/v1/auth/oauth-verify"     = "Exact"
    "/mcp"                          = "Prefix"
    "/api/v1/resources/temp_upload" = "Exact"
    "/health"                       = "Exact"
    "/api/v1/fs/ls"                 = "Exact"
  }

  # ov.conf (JSON) as an External Secrets template; {{ .x }} are filled from OpenBao/Vault. trim: a value written
  # with `bao kv put key=-` ends in a newline, which is an invalid control character inside a JSON string
  ov_conf = jsonencode(merge({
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
    }, var.oauth_enabled ? {
    oauth = { enabled = true, issuer = local.public_base_url }
    } : {}, var.vlm == null ? {} : {
    # L0/L1 summaries, memory extraction from sessions and – without a dedicated query_planner – the planning step of
    # `search` with session context. The key comes from the secret store like the root key (no secret in the state)
    # Optional fields only when set (null breaks fields with a default, e.g. max_concurrent)
    vlm = merge(
      {
        provider       = var.vlm.provider
        model          = var.vlm.model
        api_key        = "{{ .vlm_api_key | trim }}"
        max_concurrent = var.vlm.max_concurrent
      },
      var.vlm.api_base == null ? {} : { api_base = var.vlm.api_base },
      var.vlm.max_tokens == null ? {} : { max_tokens = var.vlm.max_tokens },
      var.vlm.timeout == null ? {} : { timeout = var.vlm.timeout },
    )
  }))

  config_secret_data = concat(
    [{ secretKey = "root_api_key", remoteRef = { key = var.root_api_key_kv_name, property = var.root_api_key_property } }],
    var.vlm == null ? [] : [{ secretKey = "vlm_api_key", remoteRef = { key = var.vlm.api_key_kv_name, property = var.vlm.api_key_property } }],
  )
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
      data = local.config_secret_data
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
            value = local.public_base_url
          }
          dynamic "env" {
            for_each = local.psc ? [local.home_dir] : []
            content {
              name  = "HOME"
              value = env.value
            }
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
            # Explicit: the provider sends runAsNonRoot=false for an unset container field, which overrides the pod's
            # true (Kyverno require-run-as-nonroot). null when off = unchanged
            run_as_non_root = local.psc ? true : null
            dynamic "capabilities" {
              for_each = local.psc ? [1] : []
              content {
                drop = ["ALL"]
              }
            }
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
          dynamic "volume_mount" {
            for_each = local.psc ? [1] : []
            content {
              name       = "home"
              mount_path = local.home_dir
            }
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
        dynamic "volume" {
          for_each = local.psc ? [1] : []
          content {
            name = "home"
            empty_dir {}
          }
        }
        # var.security_context: non-root (the images default to root), seccomp RuntimeDefault, fsGroup for the PVCs
        dynamic "security_context" {
          for_each = local.psc ? [1] : []
          content {
            run_as_non_root        = true
            run_as_user            = tostring(var.security_context.run_as_user)
            run_as_group           = tostring(var.security_context.run_as_group)
            fs_group               = tostring(var.security_context.fs_group)
            fs_group_change_policy = "OnRootMismatch" # chgrp existing (root-owned) files once, not on every start
            seccomp_profile {
              type = "RuntimeDefault"
            }
          }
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
    annotations = var.cluster_issuer == null ? {} : merge({ "cert-manager.io/cluster-issuer" = var.cluster_issuer }, local.private_key_annotations)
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
            # Context/batch size as model parameters under the SAME name: OpenViking checks the model name against
            # its vector collection, and Ollama's OpenAI endpoint (/v1/embeddings) passes no request options.
            # A pull restores the registry manifest, so this runs on every start.
            if [ -n "$EMBEDDING_CONTEXT_LENGTH" ]; then
              # `ollama create` sets the blobs' mtime (chtimes), which only the file owner may do: blobs pulled as root
              # before the switch to non-root are copied once (the copy is ours) and renamed over the original
              # (the directory is group-writable via fsGroup, so this needs no root)
              find "$${OLLAMA_MODELS:-$HOME/.ollama/models}/blobs" -type f ! -user "$(id -u)" \
                -exec sh -ec 'cp "$1" "$1.owned" && mv -f "$1.owned" "$1"' _ {} \;
              printf 'FROM %s\nPARAMETER num_ctx %s\nPARAMETER num_batch %s\n' \
                "$EMBEDDING_MODEL" "$EMBEDDING_CONTEXT_LENGTH" "$EMBEDDING_CONTEXT_LENGTH" > "$HOME/embedding.Modelfile"
              ollama create "$EMBEDDING_MODEL" -f "$HOME/embedding.Modelfile"
            fi
            wait $pid
          EOT
          ]
          env {
            name  = "EMBEDDING_MODEL"
            value = var.embedding.model
          }
          env {
            name  = "EMBEDDING_CONTEXT_LENGTH"
            value = var.embedding.context_length == null ? "" : tostring(var.embedding.context_length)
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
          # Non-root: HOME (key pair) and the models on the PVC under /ollama; the PVC's existing layout (models/ at
          # its root, from the old mount at /root/.ollama) is kept → no re-pull
          dynamic "env" {
            for_each = { for k, v in { HOME = local.ollama_home, OLLAMA_MODELS = "${local.ollama_home}/models" } : k => v if local.psc }
            content {
              name  = env.key
              value = env.value
            }
          }
          port {
            name           = "http"
            container_port = 11434
          }
          # Ready only once the model is pulled (OpenViking's /ready would fail otherwise) and carries its batch size
          readiness_probe {
            exec {
              command = ["/bin/sh", "-c", join(" ", [
                "ollama list | grep -q \"^$EMBEDDING_MODEL\" &&",
                "{ [ -z \"$EMBEDDING_CONTEXT_LENGTH\" ] ||",
                "ollama show \"$EMBEDDING_MODEL\" --parameters | grep -Eq \"^num_batch[[:space:]]+$EMBEDDING_CONTEXT_LENGTH([[:space:]]|$)\"; }",
              ])]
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
          dynamic "security_context" {
            for_each = local.psc ? [1] : []
            content {
              allow_privilege_escalation = false
              run_as_non_root            = true # see the server container
              capabilities {
                drop = ["ALL"]
              }
            }
          }
          volume_mount {
            name       = "models"
            mount_path = local.ollama_home
          }
        }
        volume {
          name = "models"
          persistent_volume_claim {
            claim_name = kubernetes_persistent_volume_claim_v1.ollama.metadata[0].name
          }
        }
        # var.security_context: non-root (the images default to root), seccomp RuntimeDefault, fsGroup for the PVCs
        dynamic "security_context" {
          for_each = local.psc ? [1] : []
          content {
            run_as_non_root        = true
            run_as_user            = tostring(var.security_context.run_as_user)
            run_as_group           = tostring(var.security_context.run_as_group)
            fs_group               = tostring(var.security_context.fs_group)
            fs_group_change_policy = "OnRootMismatch" # chgrp existing (root-owned) files once, not on every start
            seccomp_profile {
              type = "RuntimeDefault"
            }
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

# Public Ingress (optional): only the OAuth and MCP paths (local.public_paths), Let's Encrypt via http-01
resource "kubernetes_ingress_v1" "public" {
  count = var.public_hostname == null ? 0 : 1

  metadata {
    name        = "${local.name}-public"
    namespace   = kubernetes_namespace_v1.this.metadata[0].name
    annotations = merge({ "cert-manager.io/cluster-issuer" = var.public_cluster_issuer }, local.public_private_key_annotations)
  }
  spec {
    ingress_class_name = var.public_ingress_class
    tls {
      hosts       = [var.public_hostname]
      secret_name = "${local.name}-public-tls"
    }
    rule {
      host = var.public_hostname
      http {
        dynamic "path" {
          for_each = local.public_paths
          content {
            path      = path.key
            path_type = path.value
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

  lifecycle {
    precondition {
      condition     = var.oauth_enabled
      error_message = "public_hostname only routes the OAuth and MCP paths – set oauth_enabled = true."
    }
  }
}

# --- Backup ----------------------------------------------------------------------------------------------
# CronJob: the init container (OpenViking image, `ov` CLI) runs `ov backup` with the key of an ADMIN user of the
# account (ovcli.conf rendered by an ExternalSecret) into an emptyDir – one .ovpack file, or with
# var.backup.max_part_size a multi-part directory (newer versions reject single files above 256 MB; v0.5.x has
# no --max-part-size) – and tars the result into one object (same object name either way); the second container
# uploads it to S3 via IRSA (role with PutObject only, retention = the bucket's lifecycle rule). Not an atomic snapshot: content
# written during the backup may come from different moments. The archive holds plaintext content incl. users'
# privacy configs → encrypted, private bucket. Restore: docs of the consumer (`ov restore … --on-conflict`).
# var.backup.full: scripts/full_backup.py replaces `ov backup` – OpenViking >= v0.5.9 answers 403 on backups of
# accounts with more than one user. It submits the server-side full dump (all accounts incl. users, groups, ACLs,
# settings and vectors, no API keys; root key), waits for the task and streams the files into the tar. The server
# stages the dump in its /tmp and keeps it on the data PVC until the task expires (24 h).
locals {
  backup_enabled     = var.backup != null
  backup_config_name = "openviking-backup-cli"
  # One file (v0.5.x CLI) or a multi-part directory (--max-part-size, newer CLIs)
  backup_name   = try(var.backup.max_part_size, null) == null ? "openviking.ovpack" : "openviking"
  backup_target = "/work/${local.backup_name}"
  backup_flags = compact([
    try(var.backup.max_part_size, null) == null ? "" : "--max-part-size ${var.backup.max_part_size}",
    try(var.backup.include_vectors, false) ? "--include-vectors" : "",
  ])
  backup_full = try(var.backup.full, false)
  backup_cli_conf = local.backup_enabled ? jsonencode(merge(
    {
      url     = "http://${local.name}.${var.namespace}.svc.cluster.local:1933"
      timeout = 3600
    },
    # root_api_key is also what the CLI uses with --sudo
    { (local.backup_full ? "root_api_key" : "api_key") = "{{ .api_key | trim }}" },
  )) : ""
  backup_key_ref = local.backup_enabled ? {
    key      = local.backup_full ? var.root_api_key_kv_name : var.backup.api_key_kv_name
    property = local.backup_full ? var.root_api_key_property : var.backup.api_key_property
  } : null
  # sh for both variants, so that switching only changes the arguments
  backup_script = local.backup_full ? "exec python3 -u - <<'PY'\n${file("${path.module}/scripts/full_backup.py")}\nPY\n" : <<-EOT
    ov backup ${local.backup_target} ${join(" ", local.backup_flags)}
    tar -C /work -cf /backup/openviking.tar ${local.backup_name}
    rm -rf /work/${local.backup_name}
    ls -l /backup/openviking.tar
  EOT
}

resource "kubernetes_manifest" "backup_cli_config" {
  count = local.backup_enabled ? 1 : 0

  manifest = {
    apiVersion = "external-secrets.io/v1"
    kind       = "ExternalSecret"
    metadata   = { name = local.backup_config_name, namespace = kubernetes_namespace_v1.this.metadata[0].name }
    spec = {
      refreshInterval = "1h"
      secretStoreRef  = { name = var.secret_store_name, kind = "ClusterSecretStore" }
      target = {
        name           = local.backup_config_name
        creationPolicy = "Owner"
        template       = { data = { "ovcli.conf" = local.backup_cli_conf } }
      }
      data = [{ secretKey = "api_key", remoteRef = local.backup_key_ref }]
    }
  }
}

resource "kubernetes_service_account_v1" "backup" {
  count = local.backup_enabled ? 1 : 0

  metadata {
    name      = "${local.name}-backup"
    namespace = kubernetes_namespace_v1.this.metadata[0].name
  }
}

resource "kubernetes_cron_job_v1" "backup" {
  count = local.backup_enabled ? 1 : 0

  metadata {
    name      = "${local.name}-backup"
    namespace = kubernetes_namespace_v1.this.metadata[0].name
  }

  spec {
    schedule                      = var.backup.schedule
    concurrency_policy            = "Forbid"
    successful_jobs_history_limit = 3
    failed_jobs_history_limit     = 3

    job_template {
      metadata {}
      spec {
        backoff_limit = 2

        template {
          metadata {}
          spec {
            service_account_name = kubernetes_service_account_v1.backup[0].metadata[0].name
            restart_policy       = "Never"

            init_container {
              name    = "backup"
              image   = var.image
              command = ["sh", "-ec"]
              args    = [local.backup_script]
              # full_backup.py (var.backup.full)
              dynamic "env" {
                for_each = local.backup_full ? {
                  BACKUP_FILE          = "/backup/openviking.tar"
                  TASK_TIMEOUT_SECONDS = tostring(var.backup.task_timeout)
                } : {}
                content {
                  name  = env.key
                  value = env.value
                }
              }
              env {
                name  = "OPENVIKING_CLI_CONFIG_FILE"
                value = "/etc/openviking-cli/ovcli.conf"
              }
              # Without a saved language the CLI stops before every command ("needs a display language")
              env {
                name  = "OPENVIKING_LANG"
                value = "en"
              }
              # Writable HOME for the CLI (the image's /app is root-owned; matters when non-root)
              env {
                name  = "HOME"
                value = "/work"
              }
              volume_mount {
                name       = "cli-config"
                mount_path = "/etc/openviking-cli"
                read_only  = true
              }
              volume_mount {
                name       = "work"
                mount_path = "/work"
              }
              volume_mount {
                name       = "backup"
                mount_path = "/backup"
              }
              resources {
                requests = try(var.backup_resources.backup.requests, null)
                limits   = try(var.backup_resources.backup.limits, null)
              }
              security_context {
                allow_privilege_escalation = false
                run_as_non_root            = local.psc ? true : null # see the server container
                dynamic "capabilities" {
                  for_each = local.psc ? [1] : []
                  content {
                    drop = ["ALL"]
                  }
                }
              }
            }

            container {
              name    = "upload"
              image   = var.backup.aws_cli_image
              command = ["sh", "-ec"]
              args = [<<-EOT
                key="${var.backup.prefix}/openviking-$(date -u +%Y%m%dT%H%M%SZ).tar"
                aws s3 cp --no-progress /backup/openviking.tar "s3://${var.backup.bucket}/$key"
                echo "uploaded s3://${var.backup.bucket}/$key"
              EOT
              ]
              env {
                name  = "AWS_ROLE_ARN"
                value = var.backup.role_arn
              }
              env {
                name  = "AWS_WEB_IDENTITY_TOKEN_FILE"
                value = "/var/run/secrets/aws/token"
              }
              env {
                name  = "AWS_REGION"
                value = var.backup.aws_region
              }
              env {
                name  = "AWS_STS_REGIONAL_ENDPOINTS"
                value = "regional"
              }
              # Writable HOME for the AWS CLI cache (/root is not writable when non-root)
              env {
                name  = "HOME"
                value = "/tmp"
              }
              volume_mount {
                name       = "backup"
                mount_path = "/backup"
                read_only  = true
              }
              volume_mount {
                name       = "aws-token"
                mount_path = "/var/run/secrets/aws"
                read_only  = true
              }
              resources {
                requests = try(var.backup_resources.upload.requests, null)
                limits   = try(var.backup_resources.upload.limits, null)
              }
              security_context {
                allow_privilege_escalation = false
                run_as_non_root            = local.psc ? true : null # see the server container
                dynamic "capabilities" {
                  for_each = local.psc ? [1] : []
                  content {
                    drop = ["ALL"]
                  }
                }
              }
            }

            volume {
              name = "cli-config"
              secret {
                secret_name = local.backup_config_name
              }
            }
            volume {
              name = "work"
              empty_dir {}
            }
            volume {
              name = "backup"
              empty_dir {}
            }
            dynamic "security_context" {
              for_each = local.psc ? [1] : []
              content {
                run_as_non_root        = true
                run_as_user            = tostring(var.security_context.run_as_user)
                run_as_group           = tostring(var.security_context.run_as_group)
                fs_group               = tostring(var.security_context.fs_group)
                fs_group_change_policy = "OnRootMismatch"
                seccomp_profile {
                  type = "RuntimeDefault"
                }
              }
            }
            volume {
              name = "aws-token"
              projected {
                sources {
                  service_account_token {
                    audience           = "sts.amazonaws.com"
                    expiration_seconds = 3600
                    path               = "token"
                  }
                }
              }
            }
          }
        }
      }
    }
  }

  depends_on = [kubernetes_manifest.backup_cli_config]
}
