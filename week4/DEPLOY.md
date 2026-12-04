# Week 4 — ACP + Hermes deployment (team notes)

Scope tonight: ACP PostgreSQL → migration → API → singleton Hermes worker via GitOps,
then the restart and failure tests. Student Platform ACP panel: later.
Model: **placeholder** (`model-endpoint.invalid`) until the instructor provides the
approved A100/H200 endpoint → every run fails explicitly at the model step.

## What we changed from the reference (nyameko/infra-hpc-qc-k8s)
| Reference | Ours | Why |
|---|---|---|
| new `cinder-agent-retain` (type SSD) | existing `csi-cinder-sc-retain`; PVCs 5 Gi (DB) / 2 Gi (Hermes) | reuse a proven class; small POC |
| Prometheus `prometheus-server:80` | `monitoring-kube-prometheus-prometheus:9090` | kube-prometheus-stack |
| API reachable from `quantum-platform` user-api | only `student-platform` pods labelled `acp-client=true` | our platform |
| LiteLLM model egress | **no model egress** | endpoint not approved yet |
| tenant `nyameko` | `cput-cd-spears` | |
| migration reads `acp1.schema_version` | also handles a fresh, empty database | first install |
| — | `quantum-platform` namespace with one idle pod | the fixed diagnostic only queries that namespace |

## Steps
1. WORKSTATION: `week4/scripts/make-acp-secrets.sh ~/.config/scc26-secrets/<team>-sealed-secrets.cert`
2. WORKSTATION: commit the 5 `*-sealed.yaml` files + manifests → PR → merge to `dev`.
3. Argo CD creates `acp-diagnostic-target` and `agent-control-plane`; waves: namespace →
   sealed secrets → config/policies → PostgreSQL → migration hook → API + Hermes.
4. k8s-cp-01: check pods/PVCs, then run `week4/k8s/acp-smoke-job.yaml`.
5. Restart test: delete the Hermes pod only; history must remain; a new task must run.

## Expected result with the placeholder model
Run `failed` with a model failure code **after** the Prometheus evidence was stored —
the "evidence collected, inference failed" case. Never a fabricated success.
