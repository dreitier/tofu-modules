variable "kube_config" {
  type        = string
  sensitive   = true
  description = "Kubeconfig of the cluster (output kube_config of the cluster unit)"
}

variable "chart_version" {
  type        = string
  description = "Version of the kured chart (https://kubereboot.github.io/charts)"
}

variable "namespace" {
  type    = string
  default = "kured"
}

variable "reboot_window" {
  type = object({
    start     = string
    end       = string
    time_zone = string
  })
  default = {
    start     = "03:30"
    end       = "05:30"
    time_zone = "Europe/Berlin"
  }
  description = "Time of day in which kured may drain and reboot nodes"
}

variable "prometheus_url" {
  type        = string
  default     = null
  description = "Prometheus that kured asks for firing alerts before a reboot; null = no alert check"
}

variable "alert_filter_regexp" {
  type = string
  # Besides the expected ones: alerts that stay until someone cleans up and say nothing about the cluster's health
  # (a failed CronJob run kept every reboot away, 2026-11-28), and the ones a reboot itself causes
  default     = "^(Watchdog|InfoInhibitor|KuredRebootPending|HostRebootRequired|HostSecurityUpdatesNotInstalled|HostUpdateRunMissing|HostUptimeLong|MaintenanceReboot|KubeJobFailed|KubeJobCompletion|PodRestarting|ContainerMemoryRequestOverProvisioned)$"
  description = "Alerts that don't block a reboot"
}

variable "monitoring_enabled" {
  type        = bool
  default     = true
  description = "Metrics Service + ServiceMonitor – needs the Prometheus Operator CRDs (monitoring.coreos.com)"
}

variable "resources" {
  type        = any
  description = "Kubernetes resources (requests/limits) of the kured container"
  default = {
    requests = { cpu = "10m", memory = "32Mi" }
    limits   = { memory = "96Mi" }
  }
}
