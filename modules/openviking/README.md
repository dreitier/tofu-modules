# openviking

[OpenViking](https://github.com/volcengine/OpenViking) (context database for AI agents: memories, resources,
skills) with API, Web Studio (`/studio`) and MCP endpoint (`/mcp`) on one internal host. One server pod
(`Recreate` – one writer on the local vector DB), the bot gateway off; the upstream Helm chart isn't published and
takes the API keys as values (→ state), hence this module.

- **Embeddings fully local:** an Ollama pod in the same namespace (ClusterIP only), model `bge-m3` by default
  (multilingual, 1024 dimensions), pulled on start onto its own PVC and kept loaded. Changing model or dimension
  means re-indexing everything.
- **VLM optional** (`vlm`, default none): an LLM for the L0/L1 summaries (file abstracts, directory overviews),
  memory extraction from sessions and the planning step of `search` with session context – e.g. Claude Haiku via
  LiteLLM (`model = "anthropic/claude-haiku-4-5"`). The API key comes from the secret store like the root key.
  Without a VLM the summaries stay empty and retrieval works on the content vectors only. **With a VLM, document
  and session content goes to the provider** – only for instances without customer data. Existing content gets
  summaries only after a re-index (`ov reindex <uri> --mode semantic_and_vectors`) or re-adding it.
- **Config:** `ov.conf` is rendered by the ExternalSecret `openviking-config` from the secret store
  (`root_api_key_kv_name`, property `root_api_key`) – no secret in the state. Write the key without a trailing
  newline (`printf '%s' "$KEY" | bao kv put <path> root_api_key=-`); the template trims it anyway.
- **Storage:** PVC `openviking-data` (`prevent_destroy`) for the file store and the vector DB; the SQLite task
  queue on an emptyDir (pending indexing tasks are lost on a restart, stored data is not).
- **TLS:** `cluster_issuer = null` (default) leaves TLS to the ingress controller's default certificate (wildcard
  `*.intern.<domain>`); with an issuer the Ingress gets a cert-manager certificate.
- **Ollama updates:** `Recreate` by default (block volumes attach to one node); `ollama_rolling_update = true`
  only with storage both pods can mount at once (e.g. nfs-csi) – then there is no gap without embeddings.

The root key is for administration only (Studio, users/keys) – clients use user keys.

**Agents outside the VPN** (`oauth_enabled`, `public_hostname`): OpenViking's native OAuth 2.1 server (MCP
authorization spec: protected resource metadata, dynamic client registration, PKCE) lets clients such as claude.ai
connectors connect with a browser consent instead of a static key. The user confirms in the Studio with their own
user key; the client gets opaque `ovat_` access tokens (1 h) and refresh tokens (30 d), stored hashed in
`oauth.db` on the data PVC. The public Ingress routes only the OAuth, consent and MCP paths plus the two calls the
Studio's key check needs (`/health`, `/api/v1/fs/ls`) – the rest of the REST API and the admin API stay internal.
OAuth needs HTTPS on the issuer: with `public_hostname` that host is the issuer and `OPENVIKING_PUBLIC_BASE_URL`; API
keys keep working on both hosts.

**Backup, full dump** (`backup.full = true`, OpenViking >= v0.5.10): a CronJob requests the server-side full dump with
the root key, waits for it and uploads it as one tar (`openviking-full/full-dump.json` + one OVPack bundle per
account) to S3 via IRSA. Contains all accounts with content, users, groups, ACLs, settings and vectors, but no API keys.
Needed for accounts with more than one user: OpenViking >= v0.5.9 rejects `ov backup`/`ov restore` for them (HTTP 403).

- **Once per instance:** register the user `default` in the account `default`. In `api_key` mode the root key acts as
  that user, and v0.5.10 only accepts tasks of registered users – otherwise the job fails with HTTP 412 "Identity
  deletion is in progress". Create the account first if it doesn't exist (`POST /api/v1/admin/accounts` with
  `{"account_id": "default", "admin_user_id": "default"}`), else
  `POST /api/v1/admin/accounts/default/users` with `{"user_id": "default", "role": "user"}`. The returned key is not needed.
- **Space:** the server stages the dump in its `/tmp` and keeps it on the data PVC for 24 h.
- **Not an atomic snapshot:** the server doesn't stop writers. Changes to users or groups during the dump fail it (retry).
- **Restore** into an empty instance: register `default`/`default`, unpack, then
  `ov restore openviking-full --full --sudo` (`root_api_key` in ovcli.conf), check with `ov task status <id> --sudo`,
  regenerate the users' keys.

**Backup, one account** (`backup.full = false`): a CronJob runs OpenViking's logical backup (`ov backup`: resources, all users'
memories and sessions, agent space of the account) with the key of an ADMIN user of the account, tars the
package (one `.ovpack`, or multi-part with `max_part_size` on CLIs that support it – not v0.5.x; newer
versions reject single files above 256 MB) and uploads it to S3 via IRSA (`PutObject` only; retention = the bucket's lifecycle rule).
Not in the package: the account/user/key registry (users are re-registered with the same IDs and get new keys
after a restore) and – depending on the version – ACLs; vectors only with `include_vectors`, otherwise
recomputed on restore. Not an atomic snapshot. Restore into a clean instance: create the account with a restore
admin, then `ov restore <dir> --on-conflict overwrite`.

**Pod security** (`security_context.enabled`, off by default): every pod (server, Ollama, backup job) runs non-root
(UID/GID 10001 by default) with seccomp `RuntimeDefault`, all capabilities dropped and no privilege escalation –
Pod Security "restricted". The images default to root, so the module gives them writable homes: OpenViking's
`/app/.openviking` (WORKDIR) on an emptyDir, Ollama's PVC mounted at `/ollama` with `OLLAMA_MODELS=/ollama/models`
(the existing PVC layout is kept, no re-pull). `fsGroup` with `OnRootMismatch` hands existing root-owned PVC files
to the group once – the volumes must support fsGroup (block volumes do; check NFS before turning it on).

<!-- BEGIN_TF_DOCS -->
## Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| <a name="input_backup"></a> [backup](#input\_backup) | Nightly logical backup to S3 via IRSA; null = no backup. full = true: full dump of all accounts with the root key (OpenViking >= v0.5.10, needed for accounts with more than one user; register the user "default" in the account "default" once, see README.md). full = false: `ov backup` of one single-user account with the ADMIN key that is written to api\_key\_kv\_name by hand. | <pre>object({<br/>    bucket           = string<br/>    role_arn         = string # IRSA role for the service account openviking-backup (s3:PutObject on the bucket)<br/>    aws_cli_image    = string<br/>    full             = optional(bool, false)  # all accounts incl. users, groups, ACLs, vectors; uses root_api_key_kv_name<br/>    task_timeout     = optional(number, 3600) # full: seconds to wait for the server-side dump<br/>    api_key_kv_name  = optional(string)       # required without full<br/>    api_key_property = optional(string, "api_key")<br/>    schedule         = optional(string, "30 2 * * *")<br/>    prefix           = optional(string, "openviking")<br/>    aws_region       = optional(string, "eu-central-1")<br/>    include_vectors  = optional(bool, false) # dense vectors in the package: faster restore with the same embedding<br/>    max_part_size    = optional(string)      # e.g. "256MB": multi-part package; needs a CLI that has --max-part-size (not v0.5.x)<br/>  })</pre> | `null` | no |
| <a name="input_backup_resources"></a> [backup\_resources](#input\_backup\_resources) | Requests/limits of the backup job's containers {backup, upload} | `any` | <pre>{<br/>  "backup": {<br/>    "limits": {<br/>      "memory": "1Gi"<br/>    },<br/>    "requests": {<br/>      "cpu": "50m",<br/>      "memory": "256Mi"<br/>    }<br/>  },<br/>  "upload": {<br/>    "limits": {<br/>      "memory": "512Mi"<br/>    },<br/>    "requests": {<br/>      "cpu": "20m",<br/>      "memory": "128Mi"<br/>    }<br/>  }<br/>}</pre> | no |
| <a name="input_cluster_issuer"></a> [cluster\_issuer](#input\_cluster\_issuer) | cert-manager ClusterIssuer for the Ingress certificate; null = no tls section, TLS by the ingress controller's default certificate (wildcard) | `string` | `null` | no |
| <a name="input_embedding"></a> [embedding](#input\_embedding) | Ollama embedding model. Changing model or dimension means re-indexing everything; context\_length only needs a vectors-only re-index for chunks that failed before. | <pre>object({<br/>    model     = string<br/>    dimension = number<br/>    # num_ctx = num_batch of the model in tokens: Ollama embeds a text only as a whole (one physical batch) and its<br/>    # embedding defaults (num_batch 2048, num_ctx 4k) reject longer chunks. 8192 = bge-m3's training context.<br/>    # null = Ollama defaults.<br/>    context_length = optional(number, 8192)<br/>  })</pre> | <pre>{<br/>  "dimension": 1024,<br/>  "model": "bge-m3"<br/>}</pre> | no |
| <a name="input_hostname"></a> [hostname](#input\_hostname) | Internal hostname of the Ingress (API, Studio, MCP), e.g. openviking.intern.<domain> | `string` | n/a | yes |
| <a name="input_image"></a> [image](#input\_image) | OpenViking server image incl. tag (ghcr.io/volcengine/openviking) | `string` | n/a | yes |
| <a name="input_ingress_class"></a> [ingress\_class](#input\_ingress\_class) | n/a | `string` | `"traefik-internal"` | no |
| <a name="input_kube_config"></a> [kube\_config](#input\_kube\_config) | Kubeconfig of the cluster (output kube\_config of the cluster unit) | `string` | n/a | yes |
| <a name="input_namespace"></a> [namespace](#input\_namespace) | n/a | `string` | `"openviking"` | no |
| <a name="input_oauth_enabled"></a> [oauth\_enabled](#input\_oauth\_enabled) | Native OAuth 2.1 for MCP clients (Claude, ChatGPT, …): consent in the Studio with an existing user key. Needs HTTPS on the issuer (public\_hostname, else hostname) | `bool` | `false` | no |
| <a name="input_ollama_image"></a> [ollama\_image](#input\_ollama\_image) | Ollama image incl. tag (embedding server, in-namespace, not exposed) | `string` | n/a | yes |
| <a name="input_ollama_rolling_update"></a> [ollama\_rolling\_update](#input\_ollama\_rolling\_update) | Update Ollama new-pod-first (no embedding gap) – only with storage both pods can mount at once (e.g. nfs-csi); false = Recreate (block volumes) | `bool` | `false` | no |
| <a name="input_ollama_storage_size"></a> [ollama\_storage\_size](#input\_ollama\_storage\_size) | n/a | `string` | `"5Gi"` | no |
| <a name="input_private_key"></a> [private\_key](#input\_private\_key) | Private key of the TLS certificate of the internal Ingress (cluster\_issuer) issued by cert-manager (RSA, ECDSA or Ed25519; default size RSA 2048, ECDSA 384, none for Ed25519) | <pre>object({<br/>    algorithm = optional(string, "ECDSA")<br/>    size      = optional(number)<br/>  })</pre> | `{}` | no |
| <a name="input_public_cluster_issuer"></a> [public\_cluster\_issuer](#input\_public\_cluster\_issuer) | cert-manager ClusterIssuer of the public Ingress (http-01) | `string` | `"letsencrypt-prod"` | no |
| <a name="input_public_hostname"></a> [public\_hostname](#input\_public\_hostname) | Public hostname for agents outside the VPN (only OAuth + MCP paths are routed, needs oauth\_enabled); null = internal only. Becomes the OAuth issuer and OPENVIKING\_PUBLIC\_BASE\_URL | `string` | `null` | no |
| <a name="input_public_ingress_class"></a> [public\_ingress\_class](#input\_public\_ingress\_class) | n/a | `string` | `"traefik"` | no |
| <a name="input_public_private_key"></a> [public\_private\_key](#input\_public\_private\_key) | Private key of the TLS certificate of the public Ingress (public\_cluster\_issuer), separate from private\_key because an internal CA may not accept the same key type; default size RSA 2048, ECDSA 384, none for Ed25519 | <pre>object({<br/>    algorithm = optional(string, "ECDSA")<br/>    size      = optional(number)<br/>  })</pre> | `{}` | no |
| <a name="input_resources"></a> [resources](#input\_resources) | Kubernetes resources {openviking = {requests, limits}, ollama = {…}}; every container needs requests + a memory limit (Kyverno require-requests-limits) | `any` | <pre>{<br/>  "ollama": {<br/>    "limits": {<br/>      "memory": "4Gi"<br/>    },<br/>    "requests": {<br/>      "cpu": "250m",<br/>      "memory": "2Gi"<br/>    }<br/>  },<br/>  "openviking": {<br/>    "limits": {<br/>      "memory": "2Gi"<br/>    },<br/>    "requests": {<br/>      "cpu": "50m",<br/>      "memory": "512Mi"<br/>    }<br/>  }<br/>}</pre> | no |
| <a name="input_root_api_key_kv_name"></a> [root\_api\_key\_kv\_name](#input\_root\_api\_key\_kv\_name) | KV path of the root API key in the secret store, e.g. k8s/prod/openviking (written by hand, without a trailing newline) | `string` | n/a | yes |
| <a name="input_root_api_key_property"></a> [root\_api\_key\_property](#input\_root\_api\_key\_property) | n/a | `string` | `"root_api_key"` | no |
| <a name="input_secret_store_name"></a> [secret\_store\_name](#input\_secret\_store\_name) | ClusterSecretStore (External Secrets) the root API key comes from | `string` | `"openbao"` | no |
| <a name="input_security_context"></a> [security\_context](#input\_security\_context) | Non-root pods (all containers incl. Ollama and the backup job), seccomp RuntimeDefault, all capabilities dropped | <pre>object({<br/>    enabled      = optional(bool, false)<br/>    run_as_user  = optional(number, 10001)<br/>    run_as_group = optional(number, 10001)<br/>    fs_group     = optional(number, 10001)<br/>  })</pre> | `{}` | no |
| <a name="input_storage_class_name"></a> [storage\_class\_name](#input\_storage\_class\_name) | StorageClass of both PVCs; null = the cluster's default class. Can't be changed on an existing PVC (prevent\_destroy) | `string` | `null` | no |
| <a name="input_storage_size"></a> [storage\_size](#input\_storage\_size) | n/a | `string` | `"10Gi"` | no |
| <a name="input_vlm"></a> [vlm](#input\_vlm) | Vision/language model for L0/L1 summaries and memory extraction; null = none (summaries stay empty, retrieval works on the content vectors). Document and session content is sent to the provider – only for instances without customer data. The provider API key is written by hand to api\_key\_kv\_name (without a trailing newline); a key rotation needs a restart of the openviking Deployment (the pod reads ov.conf at start). | <pre>object({<br/>    provider         = optional(string, "litellm")<br/>    model            = string # e.g. "anthropic/claude-haiku-4-5" (LiteLLM route)<br/>    api_key_kv_name  = string<br/>    api_key_property = optional(string, "api_key")<br/>    api_base         = optional(string)<br/>    max_concurrent   = optional(number, 4) # upstream default 32 – far above a small tier's rate limit<br/>    max_tokens       = optional(number)<br/>    timeout          = optional(number)<br/>  })</pre> | `null` | no |

## Outputs

No outputs.
<!-- END_TF_DOCS -->
