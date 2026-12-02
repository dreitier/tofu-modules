# kured (Kubernetes Reboot Daemon): reboots the cluster nodes after OS updates, one node at a time – cordon,
# drain (PodDisruptionBudgets apply), reboot, uncordon, within a nightly window and only while no other alert
# fires. The nodes install security updates themselves but never reboot (dreitier/basement: Ansible role
# os_updates, docs/os-maintenance.md); its hourly timer writes /run/reboot-required when
# `dnf needs-restarting -r` says so (Debian writes it itself) – kured's sentinel.
#
# The DaemonSet is privileged (nsenter into the host's PID 1 for the reboot) → namespace with PSA privileged.

resource "kubernetes_namespace_v1" "this" {
  metadata {
    name = var.namespace
    labels = {
      "pod-security.kubernetes.io/enforce" = "privileged"
      "pod-security.kubernetes.io/audit"   = "privileged"
      "pod-security.kubernetes.io/warn"    = "privileged"
    }
  }
}

resource "helm_release" "this" {
  name       = "kured"
  namespace  = kubernetes_namespace_v1.this.metadata[0].name
  repository = "https://kubereboot.github.io/charts"
  chart      = "kured"
  version    = var.chart_version

  values = [yamlencode({
    configuration = merge(
      {
        # Reboot window (all days), after the nodes' nightly update run
        startTime   = var.reboot_window.start
        endTime     = var.reboot_window.end
        timeZone    = var.reboot_window.time_zone
        period      = "10m"
        concurrency = 1
        # stuck drain (e.g. a PDB that never allows an eviction): give up, uncordon, retry in the next period
        drainTimeout          = "15m"
        forceReboot           = false
        drainGracePeriod      = "-1"
        lockReleaseDelay      = "5m"
        annotateNodes         = true
        logFormat             = "json"
        rebootSentinel        = "/var/run/reboot-required"
        preferNoScheduleTaint = "weave.works/kured-node-reboot"
      },
      # Don't reboot while alerts fire (except the ones that are expected around a reboot). A list comprehension
      # instead of a conditional: both branches of a conditional must have the same object type.
      [for url in [var.prometheus_url] : {
        prometheusUrl     = url
        alertFiringOnly   = true
        alertFilterRegexp = var.alert_filter_regexp
      } if url != null]...
    )

    # Control-plane/etcd nodes have to be rebooted as well
    tolerations = [
      { key = "node-role.kubernetes.io/control-plane", operator = "Exists", effect = "NoSchedule" },
      { key = "node-role.kubernetes.io/etcd", operator = "Exists", effect = "NoExecute" },
    ]

    resources = var.resources

    # kured_reboot_required{node} → alerts KuredRebootPending, MaintenanceReboot (modules/monitoring,
    # manifests/rules/os-maintenance.yml)
    service = { create = var.monitoring_enabled }
    metrics = { create = var.monitoring_enabled }
  })]
}
