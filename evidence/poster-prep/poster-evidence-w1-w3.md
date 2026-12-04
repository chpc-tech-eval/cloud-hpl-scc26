# Poster Evidence (Weeks 1–3)

- **Repository & Base Commit:** `chpc-tech-eval/cloud-hpl-scc26` at `1770740004d916a685f668f88867cf5852d89993` (`1770740`, PR #19), following `2fde5bf` (PR #17 `week3-c`) and `19a2565` (`feat(gitops): deploy postgres and student platform`).
- **Working Branch:** `evidence/w1-w3-poster-prep` (local staging files in `evidence/poster-prep/01`–`03` and `evidence/week3/README.md`, `detection-drill.md`, `monitoring-health.md`).
- **IaC & Workstation Tools:** `Terraform v1.17.3` (`linux_amd64`, provider `registry.terraform.io/terraform-provider-openstack/openstack v3.4.0`), `ansible [core 2.16.3]`.

## Edge & Load Balancer (`02-edge-and-lb.txt`, `wazuh-suricata-check.txt`)
- **Host Baseline:** All inspected nodes run **Rocky Linux 9.5 (Blue Onyx)** on kernel `5.14.0-503.14.1.el9_5.x86_64`.
- **`edge-01.novalocal`:** `eth0` `10.83.0.110/24` (floating IP `154.114.52.16` in topology), `wg0` `10.99.0.1/24` active; `wazuh-manager` and `suricata` (`7.0.17 RELEASE`, `SYSTEM` mode, config valid) both `active`.
- **Wazuh Agents:** Agent `000` (`edge-01.novalocal`, server `127.0.0.1`, Active/Local), `001` (`k8s-worker-02.novalocal`, Active), `002` (`k8s-cp-01.novalocal`, Active), `003` (`k8s-worker-01.novalocal`, Active).
- **Suricata `eve.json` Sample:** TLS 1.3 flows (`sni: "indexer"`) from `10.83.0.110` to `10.83.0.251:30200` (`k8s-worker-01`), plus a UDP flow from `10.83.0.68` (`k8s-cp-01`) to `10.83.0.160:8472` (`k8s-worker-02`) with `app_proto: "failed"` and `reason: "timeout"` (`alerted: false`).
- **`api-lb-01.novalocal`:** `eth0` `10.83.0.225/24`, `haproxy` configuration valid and service `active`, SELinux `Enforcing`.

## Kubernetes, Storage, Telemetry & Platform (`03-k8s-and-platform.txt`, `prometheus-check.txt`, `ci-platform-provenance.txt`)
- **Nodes & Runtime:** `k8s-cp-01.novalocal` (`10.83.0.68`, control-plane), `k8s-worker-01.novalocal` (`10.83.0.251`), `k8s-worker-02.novalocal` (`10.83.0.160`) all `Ready` on Kubernetes `v1.36.4` and `containerd://2.4.2`.
- **Argo CD:** `cert-manager`, `cert-manager-config`, `cinder-csi`, `cinder-csi-config`, `monitoring`, `monitoring-secrets`, `root`, `wazuh-dashboard`, `wazuh-indexer`, and `wazuh-secrets` are `Synced` and `Healthy`; `ingress-test` and `traefik` are `Synced` and `Progressing`; `student-platform` is `Synced` and `Degraded`.
- **`monitoring` Namespace:** `monitoring-grafana` (`ClusterIP 10.108.11.43:80`), `monitoring-kube-prometheus-prometheus` (`ClusterIP 10.101.243.83:9090`), `monitoring-kube-state-metrics` (`10.108.220.59:8080`), and `monitoring-prometheus-node-exporter` (`10.103.26.173:9100`); `Bound` PVCs via `csi-cinder-sc-retain` (`RWO`): `monitoring-grafana` (`5Gi`) and `prometheus-monitoring-kube-prometheus-prometheus-db-prometheus-monitoring-kube-prometheus-prometheus-0` (`10Gi`).
- **`wazuh` Namespace:** `wazuh-indexer-0` (`5Gi` `Bound` Cinder PVC `data-wazuh-indexer-0`, `indexer-nodeport` `9200:30200/TCP`) and `wazuh-dashboard` (`1/1` Running).
- **`student-platform` Namespace:** `postgres-0` (`postgres:16-alpine`) `Running` with `Bound` Cinder PVC `data-postgres-0` (`5Gi`); `student-platform-66d9d5ccb8-7bjmv` (`ghcr.io/chpc-tech-eval/cloud-hpl-scc26/student-platform@sha256:dda2796eebb8ee89f80fe2b679f22c9cac2ee85ccf12b6593cf1cde5d0245bb6`) in `Pending` / `ImagePullBackOff`; Ingress `student-platform` (`traefik`, host `student-platform.local`, ports `80, 443`).

## Live Prometheus `up` Snapshot (`prometheus-check.txt`)
- **Targets with `up = 1`:** `node-exporter` (`10.83.0.68:9100`, `10.83.0.251:9100`, `10.83.0.160:9100`), `kubelet` (`metrics`, `cadvisor`, `probes` across all three nodes), `apiserver` (`10.83.0.68:6443`), `coredns` (`:9153`), `kube-prometheus-operator`, `kube-state-metrics`, `prometheus`, `config-reloader`, and `grafana`.
- **Targets with `up = 0`:** `kube-controller-manager` (`:10257`), `kube-scheduler` (`:10259`), `kube-etcd` (`:2381`), and `kube-proxy` (`:10249` on `k8s-cp-01`, `k8s-worker-01`, `k8s-worker-02`).
- **ACP Task Records:** None collected in Weeks 1–3 snapshots.

## Week 3 Monitoring & Detection Drill (`evidence/week3/`)
- **Prometheus Baseline (`2026-10-27T22:41:29Z`):** `20` scrape targets reported `up=1` and `6` reported `up=0` (`kube-controller-manager:10257`, `etcd:2381`, `kube-scheduler:10259`, and `kube-proxy:10249` on all three nodes); `up=0` reflects observed scrape results rather than automatic proof of component downtime.
- **Detection Drill Pipeline (`2026-10-27` UTC):** Benign SSH connection to `10.83.0.110:22` (from `169.0.118.159:48316`) triggered temporary Suricata SID `1000001` (`22:41:28.872750Z`), followed by Wazuh alert rule `86601` (level `3`) and indexer document `fzSGf6EB8iqDhe5wpHF_` in `wazuh-alerts-4.x-2026.10.27` (`22:41:29.825Z`).
- **Rule Cleanup:** Temporary SID `1000001` was removed after the drill, restoring Suricata to `53,256` loaded rules with `0` failed.
- **Handoff Note:** Week 3 Parts A–B recorded `2026-10-27`; subsequent platform/handoff work (`19a2565` and PR `#17`–`#19`) left `student-platform` with `postgres-0` running and `student-platform-66d9d5ccb8-7bjmv` in `Pending` / `ImagePullBackOff`.
