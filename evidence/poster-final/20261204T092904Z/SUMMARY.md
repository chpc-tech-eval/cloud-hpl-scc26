# Poster evidence — acceptance gate summary

Snapshot folder: `20261204T092904Z` (UTC). Generated automatically; review every CHECK/MISSING before using a claim on the poster.

| Week | Gate | Status | Detail |
|---|---|---|---|
| — | Git commit recorded | **PASS** | 4faf9b04fd679156b140e9cb4beef7ee7af48119 |
| — | Working tree clean | **CHECK** | 1 uncommitted paths |
| W1 | Ansible reaches all 5 hosts | **PASS** | 5/5 SUCCESS |
| W1 | WireGuard peer handshake | **CHECK** | 1 peer(s), no handshake |
| W1 | HAProxy config valid + active | **PASS** | SELinux Enforcing |
| W2 | Nodes Ready (1 CP + 2 workers) | **PASS** | 3/3 Ready; v1.36.4 containerd://2.4.2 |
| W2 | API healthy through stable endpoint | **PASS** | server https://10.83.0.225:6443 |
| W2 | Cilium healthy | **CHECK** | see 21-cilium.txt (connectivity test = manual) |
| W2 | Argo apps Synced+Healthy | **CHECK** | 11/14 ok; ingress-test=Synced/Progressing; student-platform=Synced/Progressing; traefik=Synced/Progressing |
| W2 | Sealed Secrets controller ready | **PASS** |  |
| W2 | PVCs Bound (Cinder CSI) | **PASS** | 5/5 Bound |
| W2 | TLS certificates Ready | **PASS** | 3/3 Ready |
| W3 | Prometheus targets scraped | **PASS** | 20/26 up; 6 down (control-plane/kube-proxy endpoints — document) |
| W3 | Git-managed Grafana dashboards | **PASS** | 1 dashboard ConfigMap(s) (label grafana_dashboard=1) |
| W3 | Wazuh manager + agents active | **PASS** | 4/4 agents Active |
| W3 | Suricata config valid | **PASS** | Suricata version 7.0.17 |
| W3 | Wazuh indexer/dashboard Running | **PASS** |  |
| W3 | Student Platform pods Running | **PASS** | all Running |
| W4 | ACP/Hermes deployed | **CHECK** | not deployed — report as limitation |
| W5 | ≥1 residual-PASS HPL run captured | **PASS** | 9/9 runs PASS |
| W5 | ≥2 controlled experiments | **PASS** | 2node, 2nodenb, baseline |

## Manual gates (a snapshot cannot prove these — attach the evidence file)

| Week | Gate | Evidence to attach |
|---|---|---|
| W1 | Second Ansible bootstrap run converges | recap line of the 2nd run (`changed=0` or explained) |
| W1 | Public SSH removed after WireGuard proven | security-group rule list + `terraform plan` diff |
| W2 | `cilium connectivity test` | final summary line (`✅ All N tests successful`) |
| W2 | PVC write → pod replace → read | marker value before/after + timestamps |
| W2 | GitOps drift/reconcile | PR link + Argo sync time for the change |
| W3 | Fresh benign detection drill | `evidence/week3/detection-drill.md` (exists, 27 Oct) |
| W3 | Student Platform browser login + DB survives pod delete | screenshots + record id |
| W4 | ACP diagnostic end-to-end | task id, run status, Hermes logs (if deployed) |
| W6 | Tear-down / rebuild | stage timings + list of manual interventions |
