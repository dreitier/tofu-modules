# kube-prometheus-stack: Prometheus (hcloud volume), Alertmanager (mail via platform/mail-relay), operator,
# kube-state-metrics, node-exporter, the chart's default alert rules and dashboards (picked up by Grafana's
# sidecar). Prometheus and Alertmanager on internal ingresses (prometheus./alertmanager.<internal domain>)
# WITHOUT login – decided 2026-11-16: every VPN user (vpn-access_SG) can reach them, read metrics and set
# silences. Protection would be ForwardAuth via oauth2-proxy (Keycloak, infrastruktur_SG).
# RKE2 binds controller-manager, scheduler and etcd to localhost → not scraped by the chart; etcd comes from
# Alloy on the node (manifests/alloy-etcd-metrics.alloy, job="etcd").

locals {
  # Static blackbox jobs, one per module; every series also gets cluster=<cluster_label>. Targets listed in
  # var.blackbox_namespaces form their own target group with the label namespace=<namespace> (inhibit_rules).
  blackbox_jobs = [
    for module, targets in var.blackbox_targets : {
      job_name        = "blackbox-${module}"
      metrics_path    = "/probe"
      scrape_interval = "60s"
      scrape_timeout  = "30s"
      params          = { module = [module] }
      static_configs = [
        for ns in distinct([for t in targets : lookup(var.blackbox_namespaces, t, "")]) : {
          targets = [for t in targets : t if lookup(var.blackbox_namespaces, t, "") == ns]
          labels  = { for k, v in { namespace = ns } : k => v if v != "" }
        }
      ]
      relabel_configs = [
        { source_labels = ["__address__"], target_label = "__param_target" },
        { source_labels = ["__param_target"], target_label = "instance" },
        { target_label = "__address__", replacement = "${local.blackbox_fullname}.${var.namespaces.monitoring}.svc:${local.blackbox_port}" },
        { target_label = "cluster", replacement = var.cluster_label },
      ]
    }
  ]

  alertmanager_config = {
    global = {
      resolve_timeout  = "5m"
      smtp_smarthost   = "${var.smtp_host}:25"
      smtp_from        = var.mail_from
      smtp_require_tls = false # in-cluster relay without TLS; it forwards with STARTTLS
      smtp_hello       = "alertmanager"
    }
    route = {
      group_by        = ["alertname", "namespace", "job"]
      group_wait      = "30s"
      group_interval  = "5m"
      repeat_interval = "12h"
      receiver        = "mail"
      routes = [
        # Watchdog (always firing) → external heartbeat: re-sent every minute; if it stops, the heartbeat
        # service raises the alarm (Prometheus/Alertmanager/cluster/egress dead)
        {
          receiver        = var.heartbeat == null ? "null" : "heartbeat"
          matchers        = ["alertname=\"Watchdog\""]
          group_wait      = "0s"
          group_interval  = "1m"
          repeat_interval = "1m"
        },
        { receiver = "null", matchers = ["alertname=\"InfoInhibitor\""] },
        { receiver = "null", matchers = ["severity=~\"info|none\""] },
      ]
    }
    receivers = concat([
      { name = "mail", email_configs = [{ to = var.mail_to, send_resolved = true }] },
      { name = "null" },
      ], var.heartbeat == null ? [] : [{
        name = "heartbeat"
        # Ping URL from a mounted Secret (alertmanagerSpec.secrets) – never in the Helm values
        webhook_configs = [{ url_file = "/etc/alertmanager/secrets/${local.heartbeat_secret}/ping_url", send_resolved = false }]
    }])
    inhibit_rules = [
      # The chart's defaults: critical silences warning/info of the same alert, InfoInhibitor silences info
      { source_matchers = ["severity=\"critical\""], target_matchers = ["severity=~\"warning|info\""], equal = ["namespace", "alertname"] },
      { source_matchers = ["severity=\"warning\""], target_matchers = ["severity=\"info\""], equal = ["namespace", "alertname"] },
      { source_matchers = ["alertname=\"InfoInhibitor\""], target_matchers = ["severity=\"info\""], equal = ["namespace"] },
      { source_matchers = ["alertname=\"BlackboxProbeFailed\""], target_matchers = ["alertname=\"CertificateExpiresSoon\""], equal = ["instance"] },
      # Application down (alert label inhibit=namespace, e.g. VerschreibomatDown, BackmonDown): the follow-up alerts
      # of its namespace – TargetDown, KubePodNotReady, KubeDeploymentReplicasMismatch, the app's own warnings – and
      # the blackbox probe of its ingress (namespace label via var.blackbox_namespaces) stay silent; one mail instead
      # of five (verschreibomat outage 2026-12-20). Other critical alerts of the namespace still go out.
      # namespace=~".+" on every source: Alertmanager treats a label missing on both sides as equal, so a source
      # without namespace would silence all warnings without namespace (hosts, nodes).
      { source_matchers = ["inhibit=\"namespace\"", "namespace=~\".+\""], target_matchers = ["severity=~\"warning|info\""], equal = ["namespace"] },
      { source_matchers = ["inhibit=\"namespace\"", "namespace=~\".+\""], target_matchers = ["alertname=\"BlackboxProbeFailed\""], equal = ["namespace"] },
      # Apps without an own down alert (e.g. fintier): the failed probe of their ingress is the root cause and
      # silences the warnings of the app's namespace – only for probes with a namespace (var.blackbox_namespaces;
      # app namespaces only, never a shared one like monitoring).
      { source_matchers = ["alertname=\"BlackboxProbeFailed\"", "namespace=~\".+\""], target_matchers = ["severity=~\"warning|info\""], equal = ["namespace"] },
      # Node/host reboot (kured, os_updates – rules/os-maintenance.yml): no warnings of that cluster meanwhile,
      # criticals still go out
      { source_matchers = ["alertname=\"MaintenanceReboot\""], target_matchers = ["severity=\"warning\""], equal = ["cluster"] },
    ]
  }

  kps_values = {
    fullnameOverride = local.kps_fullname

    crds = { enabled = true }

    # Separate Grafana release (grafana.tf); the chart still ships its dashboards as ConfigMaps
    grafana = {
      enabled                  = false
      forceDeployDashboards    = true
      defaultDashboardsEnabled = true
      # Show the cluster variable in the default dashboards: the Rancher cluster ships into this Prometheus
      # too (kubernetes/rancher/monitoring, cluster=rancher)
      sidecar = { dashboards = { multicluster = { global = { enabled = true }, etcd = { enabled = true } } } }
    }

    # metricRelabelings REPLACE the chart's list → its two default drops are repeated here (check on chart
    # majors: values.yaml kubeApiServer.serviceMonitor.metricRelabelings). Plus whole histograms that no default
    # rule or dashboard reads (var.kube_apiserver_drop_metrics) – every API server node exports them, with 3
    # control-plane nodes the job apiserver grew from 59k to 158k series (2026-12-11).
    kubeApiServer = {
      serviceMonitor = {
        metricRelabelings = concat(
          [
            {
              action       = "drop"
              sourceLabels = ["__name__", "le"]
              regex        = "(etcd_request|apiserver_request_slo|apiserver_request_sli|apiserver_request)_duration_seconds_bucket;(0\\.15|0\\.2|0\\.3|0\\.35|0\\.4|0\\.45|0\\.6|0\\.7|0\\.8|0\\.9|1\\.25|1\\.5|1\\.75|2|3|3\\.5|4|4\\.5|6|7|8|9|15|20|40|45|50)(\\.0)?"
            },
            {
              action       = "drop"
              sourceLabels = ["__name__", "le"]
              regex        = "apiserver_watch_events_dispatch_duration_seconds_bucket;(0\\.0005|0\\.005|0\\.025|0\\.05|0\\.25|0\\.5|2\\.5)"
            },
          ],
          length(var.kube_apiserver_drop_metrics) == 0 ? [] : [{
            action       = "drop"
            sourceLabels = ["__name__"]
            regex        = "(${join("|", var.kube_apiserver_drop_metrics)})"
          }],
        )
      }
    }

    kubeControllerManager = { enabled = false }
    kubeScheduler         = { enabled = false }
    kubeProxy             = { enabled = false }
    kubeEtcd              = { enabled = false } # Alloy (job="etcd")
    windowsMonitoring     = { enabled = false }

    defaultRules = {
      create = true
      rules = {
        kubeControllerManager  = false
        kubeSchedulerAlerting  = false
        kubeSchedulerRecording = false
        kubeProxy              = false
        windows                = false
      }
    }

    "kube-state-metrics" = { resources = var.resources.kube_state_metrics }
    "prometheus-node-exporter" = {
      resources = { requests = { cpu = "10m", memory = "32Mi" }, limits = { memory = "64Mi" } }
      # Also on the control-plane node (cp01)
      tolerations = [{ operator = "Exists" }]
      # instance = node name instead of <IP>:9100, as with Alloy on the Rancher VM/gateway and the host-textfile
      # metrics (os_*) – the Hosts and OS maintenance dashboards join on instance
      prometheus = {
        monitor = {
          relabelings = [{
            sourceLabels = ["__meta_kubernetes_pod_node_name"]
            targetLabel  = "instance"
            action       = "replace"
          }]
        }
      }
    }

    prometheusOperator = {
      resources = var.resources.prometheus_operator
      # config-reloader (+ init) in the Prometheus and Alertmanager pods
      prometheusConfigReloader = { resources = var.resources.prometheus_config_reloader }
    }

    # Own alert rules (manifests/rules/*.yml, Prometheus rule-file format) as PrometheusRules of this release –
    # not as kubernetes_manifest: that needs the CRD at plan time, which only this release installs
    additionalPrometheusRulesMap = {
      for f in fileset("${path.module}/manifests/rules", "*.yml") :
      "rules-${trimsuffix(f, ".yml")}" => yamldecode(file("${path.module}/manifests/rules/${f}"))
    }

    alertmanager = {
      config = local.alertmanager_config
      # TLS ends at the internal Traefik (wildcard default certificate) – no tls section
      ingress = { enabled = true, ingressClassName = var.ingress_class, hosts = [local.alertmanager_fqdn], paths = ["/"], pathType = "Prefix" }
      alertmanagerSpec = {
        externalUrl = "https://${local.alertmanager_fqdn}"
        resources   = var.resources.alertmanager
        secrets     = var.heartbeat == null ? [] : [local.heartbeat_secret]
        storage = {
          volumeClaimTemplate = { spec = { resources = { requests = { storage = var.alertmanager_pvc_size } } } }
        }
      }
    }

    prometheus = {
      ingress = { enabled = true, ingressClassName = var.ingress_class, hosts = [local.prometheus_fqdn], paths = ["/"], pathType = "Prefix" }
      prometheusSpec = {
        externalUrl    = "https://${local.prometheus_fqdn}"
        externalLabels = { cluster = var.cluster_label }
        # Store the cluster label on the series (ServiceMonitors, PodMonitors, Probes); static jobs: blackbox_jobs
        scrapeClasses = [{
          name        = "default"
          default     = true
          relabelings = [{ targetLabel = "cluster", replacement = var.cluster_label }]
        }]
        retention     = var.prometheus_retention
        retentionSize = var.prometheus_retention_size
        # Alloy writes the etcd metrics via remote write
        enableRemoteWriteReceiver = true
        # All ServiceMonitors/PodMonitors/Probes/rules of the cluster, not only the chart's own
        serviceMonitorSelectorNilUsesHelmValues = false
        podMonitorSelectorNilUsesHelmValues     = false
        probeSelectorNilUsesHelmValues          = false
        ruleSelectorNilUsesHelmValues           = false
        scrapeConfigSelectorNilUsesHelmValues   = false
        additionalScrapeConfigsSecret = {
          enabled = true
          name    = kubernetes_secret_v1.additional_scrape_configs.metadata[0].name
          key     = "prometheus-additional.yaml"
        }
        resources = var.resources.prometheus
        storageSpec = {
          volumeClaimTemplate = { spec = { resources = { requests = { storage = var.prometheus_pvc_size } } } }
        }
      }
    }
  }
}

resource "kubernetes_secret_v1" "additional_scrape_configs" {
  metadata {
    name      = "additional-scrape-configs"
    namespace = kubernetes_namespace_v1.this["monitoring"].metadata[0].name
  }
  data = {
    "prometheus-additional.yaml" = yamlencode(local.blackbox_jobs)
  }
}

resource "helm_release" "kube_prometheus_stack" {
  name       = "kube-prometheus-stack"
  namespace  = kubernetes_namespace_v1.this["monitoring"].metadata[0].name
  repository = "oci://ghcr.io/prometheus-community/charts"
  chart      = "kube-prometheus-stack"
  version    = var.kube_prometheus_stack_version

  values = [yamlencode(local.kps_values)]

  timeout         = 900
  cleanup_on_fail = true
  atomic          = true

  # Alertmanager mounts the heartbeat Secret – it must exist before the pod starts
  depends_on = [kubernetes_manifest.heartbeat]
}

resource "helm_release" "blackbox_exporter" {
  name       = "blackbox-exporter"
  namespace  = kubernetes_namespace_v1.this["monitoring"].metadata[0].name
  repository = "oci://ghcr.io/prometheus-community/charts"
  chart      = "prometheus-blackbox-exporter"
  version    = var.blackbox_exporter_version

  values = [yamlencode({
    fullnameOverride = local.blackbox_fullname
    service          = { port = local.blackbox_port }
    config           = { modules = yamldecode(file("${path.module}/manifests/blackbox-modules.yaml")) }
    resources        = var.resources.blackbox_exporter
  })]

  cleanup_on_fail = true
  atomic          = true
}
