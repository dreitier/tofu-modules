# openviking

[OpenViking](https://github.com/volcengine/OpenViking) (context database for AI agents: memories, resources,
skills) with API, Web Studio (`/studio`) and MCP endpoint (`/mcp`) on one internal host. One server pod
(`Recreate` – one writer on the local vector DB), the bot gateway off; the upstream Helm chart isn't published and
takes the API keys as values (→ state), hence this module.

- **Embeddings fully local:** an Ollama pod in the same namespace (ClusterIP only), model `bge-m3` by default
  (multilingual, 1024 dimensions), pulled on start onto its own PVC and kept loaded. No VLM – L0/L1 summaries are
  built from the content directly. Changing model or dimension means re-indexing everything.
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

<!-- BEGIN_TF_DOCS -->
## Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| <a name="input_cluster_issuer"></a> [cluster\_issuer](#input\_cluster\_issuer) | cert-manager ClusterIssuer for the Ingress certificate; null = no tls section, TLS by the ingress controller's default certificate (wildcard) | `string` | `null` | no |
| <a name="input_embedding"></a> [embedding](#input\_embedding) | Ollama embedding model. Changing model or dimension means re-indexing everything. | <pre>object({<br/>    model     = string<br/>    dimension = number<br/>  })</pre> | <pre>{<br/>  "dimension": 1024,<br/>  "model": "bge-m3"<br/>}</pre> | no |
| <a name="input_hostname"></a> [hostname](#input\_hostname) | Internal hostname of the Ingress (API, Studio, MCP), e.g. openviking.intern.<domain> | `string` | n/a | yes |
| <a name="input_image"></a> [image](#input\_image) | OpenViking server image incl. tag (ghcr.io/volcengine/openviking) | `string` | n/a | yes |
| <a name="input_ingress_class"></a> [ingress\_class](#input\_ingress\_class) | n/a | `string` | `"traefik-internal"` | no |
| <a name="input_kube_config"></a> [kube\_config](#input\_kube\_config) | Kubeconfig of the cluster (output kube\_config of the cluster unit) | `string` | n/a | yes |
| <a name="input_namespace"></a> [namespace](#input\_namespace) | n/a | `string` | `"openviking"` | no |
| <a name="input_ollama_image"></a> [ollama\_image](#input\_ollama\_image) | Ollama image incl. tag (embedding server, in-namespace, not exposed) | `string` | n/a | yes |
| <a name="input_ollama_rolling_update"></a> [ollama\_rolling\_update](#input\_ollama\_rolling\_update) | Update Ollama new-pod-first (no embedding gap) – only with storage both pods can mount at once (e.g. nfs-csi); false = Recreate (block volumes) | `bool` | `false` | no |
| <a name="input_ollama_storage_size"></a> [ollama\_storage\_size](#input\_ollama\_storage\_size) | n/a | `string` | `"5Gi"` | no |
| <a name="input_resources"></a> [resources](#input\_resources) | Kubernetes resources {openviking = {requests, limits}, ollama = {…}}; every container needs requests + a memory limit (Kyverno require-requests-limits) | `any` | <pre>{<br/>  "ollama": {<br/>    "limits": {<br/>      "memory": "4Gi"<br/>    },<br/>    "requests": {<br/>      "cpu": "250m",<br/>      "memory": "2Gi"<br/>    }<br/>  },<br/>  "openviking": {<br/>    "limits": {<br/>      "memory": "2Gi"<br/>    },<br/>    "requests": {<br/>      "cpu": "50m",<br/>      "memory": "512Mi"<br/>    }<br/>  }<br/>}</pre> | no |
| <a name="input_root_api_key_kv_name"></a> [root\_api\_key\_kv\_name](#input\_root\_api\_key\_kv\_name) | KV path of the root API key in the secret store, e.g. k8s/prod/openviking (written by hand, without a trailing newline) | `string` | n/a | yes |
| <a name="input_root_api_key_property"></a> [root\_api\_key\_property](#input\_root\_api\_key\_property) | n/a | `string` | `"root_api_key"` | no |
| <a name="input_secret_store_name"></a> [secret\_store\_name](#input\_secret\_store\_name) | ClusterSecretStore (External Secrets) the root API key comes from | `string` | `"openbao"` | no |
| <a name="input_storage_class_name"></a> [storage\_class\_name](#input\_storage\_class\_name) | StorageClass of both PVCs; null = the cluster's default class. Can't be changed on an existing PVC (prevent\_destroy) | `string` | `null` | no |
| <a name="input_storage_size"></a> [storage\_size](#input\_storage\_size) | n/a | `string` | `"10Gi"` | no |

## Outputs

No outputs.
<!-- END_TF_DOCS -->
