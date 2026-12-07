# Week 4 acceptance — Agent Control Plane + Hermes (4 Dec 2026)

**Result: 11/11 gates pass.** Inference uses an **in-cluster CPU model as a stand-in for the
A100/H200 route** (same authenticated OpenAI-compatible contract); no GPU endpoint was available.

Deployed through GitOps: PR #27 (ACP), the inference + UI PR, and the Hermes fix PR.
Raw evidence in this folder: `acp-smoke-*.log`, `restart-test-*.log`,
`after-restart-and-security-*.log`, `networkpolicy-test-*.log`, `task-history-*.txt`;
screenshot `evidence/screenshots/S5-acp-panel.png`.

## Acceptance gate

| Gate | Result | Proof |
|---|---|---|
| GitOps | ✅ | Argo CD apps `agent-control-plane`, `model-serving`, `acp-diagnostic-target`, `student-platform` Synced/Healthy. Only SealedSecrets in Git; plaintext stays in the workstation's private folder. |
| DB | ✅ | ACP PostgreSQL Ready on a 5 Gi retained Cinder PVC; schema v8 migrated (API `/ready` verifies DB + schema). |
| API | ✅ | `/health` + `/ready`; unauthenticated → **401**; signed request → **202**, task persisted as `queued` before the reply; a second click while a run is active → **429** (one active diagnostic). |
| Worker | ✅ | Singleton Hermes StatefulSet (1 replica) with a 2 Gi profile PVC; claims runs within ~2 s. |
| Inference | ✅ (stand-in) | Qwen2.5-1.5B-Instruct (Apache-2.0, GGUF Q4_K_M, sha256-verified) on llama.cpp (image pinned by digest), API-key protected, reachable only from Hermes. Run `3752c794…` **succeeded** in **23 s** on CPU. Not an A100/H200. |
| Evidence | ✅ | Fixed read-only diagnostic stored `counts {true: 1, false: 0, unknown: 0}` (event `diagnostic_completed`) before the model ran, in every run. |
| UI | ✅ | Student Platform "Agent Control Plane" panel: role check (`ACP_ADMIN_USERNAMES`), backend signs a 60-s EdDSA assertion (private key never in the browser or in ACP), shows history, evidence, explanation and events; model text rendered as text, never HTML. |
| Failure | ✅ | Unreachable model → `failed / hermes_timeout`, **`summary: null`**, evidence kept (runs `9a019be1…`, `03192273…`). No fabricated explanation. |
| Restart | ✅ | Hermes pod replaced (uid `d1c11001…` → `8fa6c320…`), same profile PVC; history intact in PostgreSQL; new tasks ran afterwards; event IDs continue (append-only ledger). |
| Security | ✅ | No service-account tokens, no hostPath, no RBAC bindings. Network policy test from the Hermes pod: Prometheus ✅ allowed, model ✅ allowed, Kubernetes API ⛔ blocked, Student Platform ⛔ blocked, internet ⛔ blocked (5/5 PASS). API holds only the public key; the private key exists only in `student-platform`. |
| PR | ✅ | All changes merged into `dev` via PRs. |

## Run history (PostgreSQL, canonical)

| Task | Model | Status | Why |
|---|---|---|---|
| `9a019be1…` | placeholder | failed / hermes_timeout | planned failure test: no model endpoint |
| `03192273…` | placeholder | failed / hermes_timeout | same, after the Hermes restart |
| `f0361314…` | qwen2.5-1.5b-instruct | failed / hermes_timeout | **bug found:** Hermes tried to `pip install boto3` at runtime; PyPI is blocked by our policy, so it hung until the 300-s limit |
| `3752c794…` | qwen2.5-1.5b-instruct | **succeeded** (23 s) | after the fix below |

Model explanation (run `3752c794…`, excerpt): reports 1 Ready / 0 not-Ready pods in
`quantum-platform`, the observation time, the query, and repeats that Ready counts do not
measure application health or scrape freshness. It makes no claim beyond the evidence.

## Two problems found and fixed

1. **Runtime package installs.** Building its OpenAI client, Hermes imports its Bedrock adapter,
   whose lazy-dependency feature runs `pip install` at runtime. Found with a stack dump of the real
   Hermes call inside the worker pod. Fix: operator-managed Hermes config (ConfigMap at
   `/etc/hermes`) with `security.allow_lazy_installs: false` — the immutable runtime stays immutable.
2. **Minimum context.** Hermes requires ≥ 64K context. The model server now runs `-c 65536` with
   YaRN ×2 over Qwen2.5's 32K training context (its documented extension), one slot, 4–5 Gi memory.

## Canonical vs runtime state

- **PostgreSQL (canonical):** tasks, runs, evidence, explanations, failure codes, ordered events.
- **Hermes profile PVC (runtime):** per-run sessions `acp-<run id>`; `SOUL.md` and `config.yaml`
  re-seeded from the image at each start by design; operator policy comes from `/etc/hermes`.

## Provenance

| Field | Value |
|---|---|
| ACP API image | `ghcr.io/nyameko/agent-control-plane@sha256:750b0ceb03fc3d09ef71063b5424716f14944df7be082485689dba6f2ff68f1c` |
| Hermes worker image | `ghcr.io/nyameko/agent-control-plane-hermes@sha256:6ec37a755e57ef868a2fcce6052535588d14742bc85df75ab973dae811f1bdda` |
| Hermes runtime revision | `a566d20d226a8e2ef0747639dc8a3fc1c43f9dba` |
| Student Platform image | `ghcr.io/chpc-tech-eval/cloud-hpl-scc26/student-platform@sha256:ab45969a682664334951c31a68ad2c302925d41bade1845ace6eba24067400fb` (built from `b4cddb1`) |
| Model server image | `ghcr.io/ggml-org/llama.cpp@sha256:274fd90110965ee3c3bf519894745d139eb537c2ea045225c86a9fec8601a21c` |
| Model | Qwen2.5-1.5B-Instruct GGUF Q4_K_M, sha256 `6a1a2eb6d15622bf3c96857206351ba97e1af16c30d7a74ee38970e434e9407e`; logical ID `qwen2.5-1.5b-instruct`; endpoint class: in-cluster CPU |
| ACP schema version | 8 |
| Tenant | `cput-cd-spears` |
| Successful run | task `3752c794-a998-4b9f-89fa-6ae167090936`, 20:14:05 → 20:14:30 UTC |

## Adaptations from the instructor reference

See `week4/DEPLOY.md`: existing Cinder class, kube-prometheus-stack URL, API reachable only from
`student-platform` pods labelled `acp-client=true`, migration handles a fresh database, a
`quantum-platform` namespace with one idle pod (the upstream diagnostic only queries that
namespace), in-cluster model service, Hermes managed config.

## Known limitations

- Inference runs on CPU in our cluster, not on an A100/H200; a 1.5B model is small (answers are
  correct but repetitive). Swapping in a GPU endpoint = ConfigMap URL/model, reseal `acp-model`,
  one egress rule.
- With an unreachable model the failure code is `hermes_timeout`, not a more specific code.
- The diagnostic measures Ready counts in one namespace only (its own stated limitation).
- Diagnostics are limited to usernames in `ACP_ADMIN_USERNAMES` (currently `poster-test`).
