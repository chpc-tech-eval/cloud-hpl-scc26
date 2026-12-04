# Week 4 acceptance — Agent Control Plane + Hermes (4 Dec 2026)

Deployed through GitOps (PR #27, `dev` @ `ba51fbb`). The model endpoint is a **placeholder**
(`model-endpoint.invalid`) because no approved A100/H200 endpoint has been issued yet.
Raw logs in this folder: `acp-smoke-*.log`, `restart-test-*.log`, `after-restart-and-security-*.log`.

## Acceptance gate

| Gate | Result | Proof |
|---|---|---|
| GitOps | ✅ | Argo CD `agent-control-plane` Synced/Healthy; waves namespace → SealedSecrets → config/policies → PostgreSQL → migration hook → API + Hermes. Only SealedSecrets in Git. |
| DB | ✅ | `agent-control-plane-postgres-0` Ready on a 5 Gi retained Cinder PVC; migration to schema v8 completed (API `/ready` checks DB + schema). |
| API | ✅ | `/health` + `/ready` passing; unauthenticated request → **401**; signed request → **202**, task persisted as `queued` before the reply. |
| Worker | ✅ | Singleton StatefulSet `agent-control-plane-hermes` (1 replica) with a 2 Gi profile PVC; claims a run within ~1 s. |
| Inference | ⛔ pending | No approved A100/H200 endpoint yet; model egress is closed. Swap the ConfigMap + `acp-model` SealedSecret and add one IP/32 egress rule when issued. |
| Evidence | ✅ | Fixed read-only diagnostic queried Prometheus and stored `counts {true: 1, false: 0, unknown: 0}` (event `diagnostic_completed`) **before** the model step. |
| UI | ❌ deferred | Student Platform ACP panel not built yet; `week4/k8s/acp-smoke-job.yaml` plays the platform backend (signs a 60-s EdDSA assertion with the platform key). |
| Failure | ✅ | Unreachable model → run `failed`, `failure_code: hermes_timeout` after the 180-s run limit, **`summary: null`** (no fabricated explanation), evidence retained. |
| Restart | ✅ | Hermes pod deleted: uid `d1c11001…` → `8fa6c320…`, same profile PVC `pvc-58bb5159…`; task `9a019be1…` still in PostgreSQL; a **new** task `03192273…` ran afterwards; event IDs continue 1–4 → 5–8 (append-only ledger). |
| Security | ✅ | All ACP pods `automountServiceAccountToken: false`, no hostPath, no RBAC bindings. API holds only the **public** verification key + app DB credential; Hermes holds the app DB credential + model key; the platform's **private** signing key exists only in `student-platform`. No shell tool, no Docker socket, no OpenStack credential, no plaintext secret in Git. |
| PR | ✅ | #27 merged into `dev`. |

## Canonical vs runtime state

- **PostgreSQL (canonical):** tasks, runs, evidence, status, failure codes, ordered events — survived the worker restart.
- **Hermes profile PVC (runtime):** profile directories created at 19:01 were still present after the 19:08 restart; `SOUL.md` and `config.yaml` are re-seeded from the image at each start by design. Per-run sessions are named `acp-<run id>`.

## Provenance (run manifest)

| Field | Value |
|---|---|
| Team Git SHA | `ba51fbb` (merge of PR #27) |
| ACP API image | `ghcr.io/nyameko/agent-control-plane@sha256:750b0ceb03fc3d09ef71063b5424716f14944df7be082485689dba6f2ff68f1c` |
| Hermes worker image | `ghcr.io/nyameko/agent-control-plane-hermes@sha256:6ec37a755e57ef868a2fcce6052535588d14742bc85df75ab973dae811f1bdda` |
| Hermes runtime revision | `a566d20d226a8e2ef0747639dc8a3fc1c43f9dba` |
| Student Platform image | `ghcr.io/chpc-tech-eval/cloud-hpl-scc26/student-platform@sha256:1f22ef7f95d836fec16f018c855cbf9f533aa22c60278ab0313698f479bbbbd9` |
| ACP schema version | 8 |
| Model logical ID / endpoint class | `placeholder-no-approved-endpoint` / none (unresolvable placeholder) |
| Tenant | `cput-cd-spears` |
| Run 1 | task `9a019be1-b75a-4a2e-a71d-a23423fe1229`, run `dcbde41b-…`, 19:01:00 → 19:04:02 UTC, `failed / hermes_timeout` |
| Run 2 (after restart) | task `03192273-321d-4d2b-8ddf-086e9be439ca`, run `d4d0b766-…`, 19:10:39 → 19:13:41 UTC, `failed / hermes_timeout` |

## Adaptations from the instructor reference

See `week4/DEPLOY.md`. Notable: a `quantum-platform` namespace with one idle pod exists only
because the upstream diagnostic's PromQL is hard-wired to that namespace; the migration job
was extended to handle a fresh, empty database.

## Known limitations

- No remote inference yet (placeholder endpoint) → no model-written explanation.
- With an unresolvable host the failure is reported as `hermes_timeout`, not a more specific
  "model unavailable" code.
- No Student Platform UI for ACP yet.
- The diagnostic measures Ready counts in one namespace only (its own stated limitation).
