# Host & Container Metrics Architecture

## Summary

Metrics and dashboards come from
[kube-prometheus-stack](../deploy/cluster/observability/controllers/kube-prometheus-stack.yaml),
running in the cluster. Prometheus keeps 30 days of data, and Grafana serves the
dashboards at `metrics.${DOMAIN}`. Alerting is in
[`monitoring-alerting-architecture.md`](monitoring-alerting-architecture.md).

## What is scraped

| What | Exporter | How Prometheus reaches it |
| --- | --- | --- |
| Cluster nodes | node-exporter | installed and scraped by the chart |
| Containers | the kubelet's cAdvisor | scraped by the chart |
| Hyper-V hosts | `windows_exporter` | the `WINDOWS_EXPORTER_TARGETS` list |

Prometheus also takes pushed OTLP (OpenTelemetry protocol) metrics, from Hatch's
api, and only from inside the cluster: the receiver takes writes without
authentication, and no Ingress routes to Prometheus.

[`Install-RunnerDependencies.ps1`](../scripts/runner/Install-RunnerDependencies.ps1)
(`WindowsExporter`) installs `windows_exporter` natively on each Hyper-V host
from a pinned, hash-checked MSI and opens its port to the local subnet;
[`provision-0-new-node.yml`](../.github/workflows/provision-0-new-node.yml)
calls it, and so does an operator building a host by hand.
[`windows-exporter.yaml`](../deploy/cluster/observability/config/scrape/windows-exporter.yaml)
scrapes the hosts the operator lists in `WINDOWS_EXPORTER_TARGETS`. Their
dashboard is community dashboard 14510.

## Windows Server detour

`windows_exporter` is installed on the host itself, not run in a container. A
Docker Desktop container sees the WSL2 virtual machine, not the Windows host:
its `/proc`, `/sys` and root filesystem are the virtual machine's. An exporter
in a container could never report the host's own CPU, memory or disk.

## Logins

See
[Authentication and LAN trust](monitoring-alerting-architecture.md#authentication-and-lan-trust).
