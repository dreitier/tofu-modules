# kured

[kured](https://kured.dev) (Kubernetes Reboot Daemon) reboots the cluster nodes after OS updates, one node at a
time: cordon, drain (PodDisruptionBudgets apply, 15 min timeout), reboot, uncordon – only inside a nightly window
and only while no alert outside `alert_filter_regexp` fires in Prometheus. The nodes install security updates
themselves and never reboot; the sentinel `/run/reboot-required` comes from the Ansible role `os_updates`
(dreitier/basement, `docs/os-maintenance.md`). Metrics (`kured_reboot_required`) feed the alerts
`KuredRebootPending` and `MaintenanceReboot` of the `monitoring` module.

Privileged DaemonSet (nsenter into the host's PID 1 for the reboot) – its namespace gets PSA `privileged`.

<!-- BEGIN_TF_DOCS -->
## Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| <a name="input_alert_filter_regexp"></a> [alert\_filter\_regexp](#input\_alert\_filter\_regexp) | Alerts that don't block a reboot | `string` | `"^(Watchdog|InfoInhibitor|KuredRebootPending|HostRebootRequired|HostSecurityUpdatesNotInstalled|HostUpdateRunMissing|HostUptimeLong|MaintenanceReboot|KubeJobFailed|KubeJobCompletion|PodRestarting|ContainerMemoryRequestOverProvisioned)$"` | no |
| <a name="input_chart_version"></a> [chart\_version](#input\_chart\_version) | Version of the kured chart (https://kubereboot.github.io/charts) | `string` | n/a | yes |
| <a name="input_kube_config"></a> [kube\_config](#input\_kube\_config) | Kubeconfig of the cluster (output kube\_config of the cluster unit) | `string` | n/a | yes |
| <a name="input_monitoring_enabled"></a> [monitoring\_enabled](#input\_monitoring\_enabled) | Metrics Service + ServiceMonitor – needs the Prometheus Operator CRDs (monitoring.coreos.com) | `bool` | `true` | no |
| <a name="input_namespace"></a> [namespace](#input\_namespace) | n/a | `string` | `"kured"` | no |
| <a name="input_prometheus_url"></a> [prometheus\_url](#input\_prometheus\_url) | Prometheus that kured asks for firing alerts before a reboot; null = no alert check | `string` | `null` | no |
| <a name="input_reboot_window"></a> [reboot\_window](#input\_reboot\_window) | Time of day in which kured may drain and reboot nodes | <pre>object({<br/>    start     = string<br/>    end       = string<br/>    time_zone = string<br/>  })</pre> | <pre>{<br/>  "end": "05:30",<br/>  "start": "03:30",<br/>  "time_zone": "Europe/Berlin"<br/>}</pre> | no |
| <a name="input_resources"></a> [resources](#input\_resources) | Kubernetes resources (requests/limits) of the kured container | `any` | <pre>{<br/>  "limits": {<br/>    "memory": "96Mi"<br/>  },<br/>  "requests": {<br/>    "cpu": "10m",<br/>    "memory": "32Mi"<br/>  }<br/>}</pre> | no |

## Outputs

| Name | Description |
| ---- | ----------- |
| <a name="output_namespace"></a> [namespace](#output\_namespace) | Namespace of kured – pause reboots: kubectl -n <namespace> annotate ds kured weave.works/kured-node-lock='{"nodeID":"manual"}' |
<!-- END_TF_DOCS -->
