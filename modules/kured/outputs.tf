output "namespace" {
  description = "Namespace of kured – pause reboots: kubectl -n <namespace> annotate ds kured weave.works/kured-node-lock='{\"nodeID\":\"manual\"}'"
  value       = kubernetes_namespace_v1.this.metadata[0].name
}
