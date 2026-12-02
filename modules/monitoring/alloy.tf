# Grafana k8s-monitoring (Alloy): pod logs, node journal and Kubernetes events → Loki; etcd metrics (RKE2
# serves them on 127.0.0.1:2381 of the etcd node) and the hosts' textfile metrics (host_textfile_dir, OS updates)
# → Prometheus remote write. Node and Kubernetes metrics come
# from kube-prometheus-stack (node-exporter, kube-state-metrics, kubelet/cAdvisor).
locals {
  # GeoIP database (config/alloy/traefik-geoip.alloy): emptyDir filled by the init container, read-only in Alloy.
  # Second Helm values document (deep-merged); both branches are strings – a conditional must return the same type
  geoip_values_yaml = var.geoip_init == null ? "{}" : yamlencode({ collectors = { alloy-logs = {
    controller = {
      initContainers = [{
        name         = "geoip-db"
        image        = try(var.geoip_init.image, "")
        command      = ["sh", "-c", try(var.geoip_init.script, "")]
        volumeMounts = [{ name = "geoip", mountPath = "/geoip" }]
        resources = {
          requests = { cpu = "10m", memory = "32Mi" }
          limits   = { memory = "64Mi" }
        }
      }]
    }
  } } })

  # Extra volumes of alloy-logs: one list for both features (a second values document would replace the list)
  alloy_logs_mounts = concat(
    var.host_textfile_dir == null ? [] : [{ name = "host-textfile", mountPath = "/host/textfile", readOnly = true }],
    var.geoip_init == null ? [] : [{ name = "geoip", mountPath = "/geoip", readOnly = true }],
  )
  alloy_logs_volumes = concat(
    var.host_textfile_dir == null ? [] : [{ name = "host-textfile", hostPath = { path = var.host_textfile_dir, type = "DirectoryOrCreate" } }],
    var.geoip_init == null ? [] : [{ name = "geoip", emptyDir = { sizeLimit = "64Mi" } }],
  )
  host_textfile_alloy = var.host_textfile_dir == null ? "" : file("${path.module}/manifests/alloy-host-textfile.alloy")

  k8s_monitoring_values = {
    cluster = { name = var.cluster_label }

    # Names are referenced from extraConfig as prometheus.remote_write.prometheus / loki.write.loki
    destinations = {
      prometheus = { type = "prometheus", url = "${local.prometheus_url}/api/v1/write" }
      loki       = { type = "loki", url = "${local.loki_url}/loki/api/v1/push" }
    }

    collectors = {
      alloy-logs = {
        presets             = ["filesystem-log-reader", "daemonset"]
        includeDestinations = ["prometheus"]
        extraConfig         = join("\n", [file("${path.module}/manifests/alloy-etcd-metrics.alloy"), local.host_textfile_alloy])
        alloy = {
          extraEnv  = [{ name = "NODE_NAME", valueFrom = { fieldRef = { fieldPath = "spec.nodeName" } } }]
          resources = var.resources.alloy_logs
          mounts    = { extra = local.alloy_logs_mounts }
        }
        configReloader = { resources = var.resources.alloy_config_reloader }
        controller = {
          # Host network: reaches etcd on 127.0.0.1 of cp01
          hostNetwork = true
          dnsPolicy   = "ClusterFirstWithHostNet"
          tolerations = [{ operator = "Exists" }]
          volumes     = { extra = local.alloy_logs_volumes }
        }
      }
      alloy-singleton = {
        presets        = ["singleton"]
        alloy          = { resources = var.resources.alloy_singleton }
        configReloader = { resources = var.resources.alloy_config_reloader }
      }
    }

    clusterMetrics = { enabled = false }
    hostMetrics    = { enabled = false }

    clusterEvents = { enabled = true, collector = "alloy-singleton" }
    nodeLogs      = { enabled = true, collector = "alloy-logs" }
    podLogsViaLoki = {
      enabled                  = true
      collector                = "alloy-logs"
      extraLogProcessingStages = var.pod_log_processing_stages
    }

    telemetryServices = {
      "kube-state-metrics" = { deploy = false } # kube-prometheus-stack deploys it
      "node-exporter"      = { deploy = false }
    }

    selfReporting = { enabled = false }

    alloy-operator = { resources = var.resources.alloy_operator }
  }
}

resource "helm_release" "k8s_monitoring" {
  name       = "k8s-monitoring"
  namespace  = kubernetes_namespace_v1.this["alloy"].metadata[0].name
  repository = "oci://ghcr.io/grafana/helm-charts"
  chart      = "k8s-monitoring"
  version    = var.k8s_monitoring_version

  values = [yamlencode(local.k8s_monitoring_values), local.geoip_values_yaml]

  timeout         = 600
  cleanup_on_fail = true
  atomic          = true

  depends_on = [helm_release.kube_prometheus_stack, helm_release.loki]
}
