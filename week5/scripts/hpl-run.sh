#!/usr/bin/env bash
# hpl-run.sh — submit ONE HPL Kubernetes Job and capture its full evidence.
#
# RUN ON: WORKSTATION, from the repository root.  kubectl itself executes on
# k8s-cp-01 over ssh (course rule: no kubeconfig on the workstation).
#
# Usage (CP_SSH=local to run ON k8s-cp-01, see RUNBOOK "Running on k8s-cp-01"):
#   EXPERIMENT=baseline HPL_N=28000 HPL_NB=128 HPL_P=2 HPL_Q=2 CPU=4 MEM=8Gi \
#     week5/scripts/hpl-run.sh ghcr.io/chpc-tech-eval/cloud-hpl-scc26/hpl-runner@sha256:<64hex> [run-id]
#
# Optional env:
#   NODE=k8s-worker-01.novalocal  pin to a node (recommended: keep constant)
#   PULL_SECRET=ghcr-pull          imagePullSecret name, if the GHCR package is private
#   NAMESPACE=hpl-bench  CP_SSH=cp  TIMEOUT_S=3600  PROM_SETTLE_S=45  PAD_S=60
#   PROM_NS=monitoring PROM_SVC=monitoring-kube-prometheus-prometheus PROM_PORT=9090
#   HPL_PMAP HPL_PFACT HPL_NBMIN HPL_NDIV HPL_RFACT HPL_BCAST HPL_DEPTH HPL_SWAP
#                                  optional HPL.dat knobs (image defaults otherwise)
#
# Writes evidence/hpl/<run-id>/:
#   job.yaml (rendered, as submitted)  job.live.yaml  pod.yaml  describe-pod.txt  HPL.dat
#   placement.txt  node.txt  hpl.log  manifest.yaml (from the container)
#   capture.yaml (submitter-side provenance)  prom_*.json  checksums.sha256

set -euo pipefail

IMAGE="${1:?usage: $0 <image@sha256:...> [run-id]}"
EXPERIMENT="${EXPERIMENT:?set EXPERIMENT (e.g. baseline, nb-study, cpu-study)}"
HPL_N="${HPL_N:?set HPL_N}"; HPL_NB="${HPL_NB:?set HPL_NB}"
HPL_P="${HPL_P:?set HPL_P}"; HPL_Q="${HPL_Q:?set HPL_Q}"
CPU="${CPU:?set CPU (e.g. 4)}"; MEM="${MEM:?set MEM (e.g. 8Gi)}"
NAMESPACE="${NAMESPACE:-hpl-bench}"
CP_SSH="${CP_SSH:-cp}"
TIMEOUT_S="${TIMEOUT_S:-3600}"
PROM_SETTLE_S="${PROM_SETTLE_S:-45}"
PAD_S="${PAD_S:-60}"
PROM_NS="${PROM_NS:-monitoring}"
PROM_SVC="${PROM_SVC:-monitoring-kube-prometheus-prometheus}"
PROM_PORT="${PROM_PORT:-9090}"

[[ "$IMAGE" =~ @sha256:[0-9a-f]{64}$ ]] || { echo "refusing: image must be pinned by digest (…@sha256:<64 hex>)" >&2; exit 2; }
IMAGE_DIGEST="${IMAGE##*@}"
RANKS=$((HPL_P * HPL_Q))

TS="$(date -u +%Y%m%dT%H%M%SZ)"
RUN_ID="${2:-w5-${EXPERIMENT}-n${HPL_N}-nb${HPL_NB}-p${HPL_P}q${HPL_Q}-c${CPU}-${TS}}"
JOB="$(tr '[:upper:]_.' '[:lower:]--' <<<"$RUN_ID" | cut -c1-63 | sed 's/-*$//')"
OUT="evidence/hpl/${RUN_ID}"
mkdir -p "$OUT"

# On k8s-cp-01 there is no checkout: pass JOB_GIT_COMMIT / GIT_DIRTY from the workstation.
JOB_GIT_COMMIT="${JOB_GIT_COMMIT:-$(git rev-parse HEAD 2>/dev/null || echo unknown)}"
GIT_DIRTY="${GIT_DIRTY:-$( [[ -z "$(git status --porcelain -- . ':!evidence' 2>/dev/null)" ]] && echo false || echo true )}"  # evidence/ excluded

# kubectl on k8s-cp-01 over ssh. Every call has a hard timeout and keep-alives, so a
# dropped connection (e.g. through the edge jump host) fails fast instead of hanging.
# Calls that do not read stdin are retried up to 3 times on ssh/timeout failures.
SSH_OPTS=(-o BatchMode=yes -o ConnectTimeout=10 -o ServerAliveInterval=15 -o ServerAliveCountMax=3)
KC_TIMEOUT="${KC_TIMEOUT:-180}"
kc_once() { timeout "$KC_TIMEOUT" ssh "${SSH_OPTS[@]}" "$CP_SSH" "$(printf '%q ' kubectl "$@")"; }
kc() {
  local i rc=0
  for i in 1 2 3; do
    timeout "$KC_TIMEOUT" ssh "${SSH_OPTS[@]}" "$CP_SSH" "$(printf '%q ' kubectl "$@")" </dev/null && return 0
    rc=$?; [[ $rc -eq 124 || $rc -eq 255 ]] || return $rc
    echo "    (kubectl over ssh failed with rc=$rc, retry $i/3)" >&2; sleep 5
  done
  return $rc
}
# CP_SSH=local: the script itself runs on k8s-cp-01 (e.g. under nohup), so a flaky
# workstation connection cannot interrupt a benchmark. kubectl is called directly.
if [[ "$CP_SSH" == "local" ]]; then
  kc_once() { timeout "$KC_TIMEOUT" kubectl "$@"; }
  kc()      { timeout "$KC_TIMEOUT" kubectl "$@" </dev/null; }
fi

# --- sanity: matrix memory vs. pod memory -------------------------------------
mem_bytes() { python3 - "$1" <<'PY'
import re,sys
m=re.fullmatch(r'(\d+(?:\.\d+)?)(Ki|Mi|Gi|Ti|K|M|G|T)?',sys.argv[1]); v=float(m[1])
f={'Ki':2**10,'Mi':2**20,'Gi':2**30,'Ti':2**40,'K':1e3,'M':1e6,'G':1e9,'T':1e12,None:1}[m[2]]
print(int(v*f))
PY
}
MATRIX_B=$(( 8 * HPL_N * HPL_N ))
LIMIT_B="$(mem_bytes "$MEM")"
PCT=$(( 100 * MATRIX_B / LIMIT_B ))
echo "==> ${RUN_ID}: matrix ≈ $((MATRIX_B / 1048576)) MiB = ${PCT}% of ${MEM}"
(( PCT <= 85 )) || { echo "refusing: matrix uses ${PCT}% of the memory limit (OOM risk). Lower HPL_N." >&2; exit 2; }
(( RANKS <= ${CPU%%.*} )) || echo "WARN: ${RANKS} ranks > ${CPU} CPUs (oversubscribed run)" >&2
[[ "$GIT_DIRTY" == false ]] || echo "WARN: working tree is dirty — recorded in capture.yaml" >&2

# --- optional HPL algorithm knobs: passed through only if set -----------------
KNOB_ENV=""
for k in PMAP PFACT NBMIN NDIV RFACT BCAST DEPTH SWAP; do
  v="HPL_$k"; [[ -n "${!v:-}" ]] && KNOB_ENV+="            - {name: $v, value: \"${!v}\"}"$'\n'
done

# --- render the Job (this exact file is what gets applied and committed) ----
NODE_SELECTOR=""; [[ -n "${NODE:-}" ]] && NODE_SELECTOR="      nodeSelector:
        kubernetes.io/hostname: \"${NODE}\""
PULL=""; [[ -n "${PULL_SECRET:-}" ]] && PULL="      imagePullSecrets:
        - name: \"${PULL_SECRET}\""

cat > "$OUT/job.yaml" <<YAML
apiVersion: batch/v1
kind: Job
metadata:
  name: ${JOB}
  namespace: ${NAMESPACE}
  labels:
    app.kubernetes.io/name: hpl-runner
    scc.chpc/experiment: "${EXPERIMENT}"
  annotations:
    scc.chpc/run-id: "${RUN_ID}"
    scc.chpc/job-git-commit: "${JOB_GIT_COMMIT}"
    scc.chpc/git-dirty: "${GIT_DIRTY}"
spec:
  backoffLimit: 0
  activeDeadlineSeconds: ${TIMEOUT_S}
  ttlSecondsAfterFinished: 86400
  template:
    metadata:
      labels:
        app.kubernetes.io/name: hpl-runner
        scc.chpc/experiment: "${EXPERIMENT}"
    spec:
      restartPolicy: Never
${NODE_SELECTOR}
${PULL}
      securityContext:
        runAsNonRoot: true
        runAsUser: 1000
      containers:
        - name: hpl
          image: "${IMAGE}"
          imagePullPolicy: IfNotPresent
          securityContext:
            allowPrivilegeEscalation: false
            capabilities: {drop: ["ALL"]}
          resources:              # requests == limits -> Guaranteed QoS
            requests: {cpu: "${CPU}", memory: "${MEM}"}
            limits:   {cpu: "${CPU}", memory: "${MEM}"}
          env:
            - {name: RUN_ID, value: "${RUN_ID}"}
            - {name: EXPERIMENT, value: "${EXPERIMENT}"}
            - {name: IMAGE_DIGEST, value: "${IMAGE_DIGEST}"}
            - {name: JOB_GIT_COMMIT, value: "${JOB_GIT_COMMIT}"}
            - {name: HPL_N, value: "${HPL_N}"}
            - {name: HPL_NB, value: "${HPL_NB}"}
            - {name: HPL_P, value: "${HPL_P}"}
            - {name: HPL_Q, value: "${HPL_Q}"}
            - {name: MPI_RANKS, value: "${RANKS}"}
${KNOB_ENV}            - name: NODE_NAME
              valueFrom: {fieldRef: {fieldPath: spec.nodeName}}
            - name: POD_NAME
              valueFrom: {fieldRef: {fieldPath: metadata.name}}
            - name: POD_NAMESPACE
              valueFrom: {fieldRef: {fieldPath: metadata.namespace}}
            - name: CPU_REQUEST_MILLI
              valueFrom: {resourceFieldRef: {containerName: hpl, resource: requests.cpu, divisor: 1m}}
            - name: CPU_LIMIT_MILLI
              valueFrom: {resourceFieldRef: {containerName: hpl, resource: limits.cpu, divisor: 1m}}
            - name: MEMORY_REQUEST_MI
              valueFrom: {resourceFieldRef: {containerName: hpl, resource: requests.memory, divisor: 1Mi}}
            - name: MEMORY_LIMIT_MI
              valueFrom: {resourceFieldRef: {containerName: hpl, resource: limits.memory, divisor: 1Mi}}
          volumeMounts:
            - {name: dshm, mountPath: /dev/shm}
      volumes:
        - name: dshm             # Open MPI shared-memory transport; default /dev/shm is 64 MiB
          emptyDir: {medium: Memory, sizeLimit: 512Mi}
YAML
sed -i '/^$/d' "$OUT/job.yaml"

# --- submit -------------------------------------------------------------------
kc create namespace "$NAMESPACE" --dry-run=client -o yaml | kc_once apply -f - >/dev/null
kc_once apply -f - < "$OUT/job.yaml"
SUBMITTED_AT="$(date -u +%FT%TZ)"

# --- wait (and surface Pending / ImagePullBackOff early) ----------------------
echo "==> waiting for job/${JOB} (timeout ${TIMEOUT_S}s)"
deadline=$(( $(date +%s) + TIMEOUT_S + 120 )); warned=0; STATE=""
while (( $(date +%s) < deadline )); do
  STATE="$(kc -n "$NAMESPACE" get job "$JOB" -o jsonpath='{.status.conditions[?(@.status=="True")].type}' 2>/dev/null || true)"
  [[ "$STATE" == *Complete* || "$STATE" == *Failed* ]] && break
  WAITING="$(kc -n "$NAMESPACE" get pods -l "job-name=${JOB}" -o jsonpath='{.items[0].status.containerStatuses[0].state.waiting.reason}' 2>/dev/null || true)"
  if [[ "$WAITING" =~ ImagePullBackOff|ErrImagePull|InvalidImageName ]]; then
    echo "ERROR: pod cannot pull the image (${WAITING}). Events:" >&2
    kc -n "$NAMESPACE" describe pods -l "job-name=${JOB}" | tee "$OUT/describe-pod.txt" | sed -n '/Events:/,$p' >&2
    echo "Hint: make the GHCR package visible to the cluster or set PULL_SECRET." >&2
    exit 1
  fi
  if (( warned == 0 )) && (( $(date +%s) - $(date -d "$SUBMITTED_AT" +%s) > 120 )); then
    PHASE="$(kc -n "$NAMESPACE" get pods -l "job-name=${JOB}" -o jsonpath='{.items[0].status.phase}' 2>/dev/null || true)"
    [[ "$PHASE" == Pending ]] && { echo "WARN: still Pending after 2 min:" >&2; kc -n "$NAMESPACE" describe pods -l "job-name=${JOB}" | sed -n '/Events:/,$p' >&2; warned=1; }
  fi
  sleep 10
done
echo "==> job state: ${STATE:-timeout}"

# --- collect placement / provenance -------------------------------------------
POD="$(kc -n "$NAMESPACE" get pods -l "job-name=${JOB}" -o jsonpath='{.items[0].metadata.name}')"
NODE_RAN="$(kc -n "$NAMESPACE" get pod "$POD" -o jsonpath='{.spec.nodeName}')"
IMAGE_ID="$(kc -n "$NAMESPACE" get pod "$POD" -o jsonpath='{.status.containerStatuses[0].imageID}')"
QOS="$(kc -n "$NAMESPACE" get pod "$POD" -o jsonpath='{.status.qosClass}')"
NODE_IP="$(kc get node "$NODE_RAN" -o jsonpath='{.status.addresses[?(@.type=="InternalIP")].address}')"

kc -n "$NAMESPACE" get job "$JOB" -o yaml        > "$OUT/job.live.yaml"
kc -n "$NAMESPACE" get pod "$POD" -o yaml        > "$OUT/pod.yaml"
kc -n "$NAMESPACE" describe pod "$POD"           > "$OUT/describe-pod.txt"
kc -n "$NAMESPACE" get job,pod -l "app.kubernetes.io/name=hpl-runner" -o wide > "$OUT/placement.txt"
kc -n "$NAMESPACE" logs "$POD"                   > "$OUT/hpl.log"
kc describe node "$NODE_RAN" | sed -n '/^Capacity:/,/^Events:/p' > "$OUT/node.txt"

sed -n '/===== BEGIN HPL.dat =====/,/===== END HPL.dat =====/p' "$OUT/hpl.log" | sed '1d;$d' > "$OUT/HPL.dat"
sed -n '/===== BEGIN HPL RUN MANIFEST =====/,/===== END HPL RUN MANIFEST =====/p' "$OUT/hpl.log" \
  | sed '1d;$d' > "$OUT/manifest.yaml"
[[ -s "$OUT/manifest.yaml" ]] || echo "WARN: no manifest in pod log (run crashed before finishing?)" >&2

# --- Prometheus: query the run window ±PAD_S through the API-server proxy -----
WINDOW="$(sed -n 's/^  prometheus_window: "\(.*\)"$/\1/p' "$OUT/manifest.yaml")"
if [[ -n "$WINDOW" ]]; then
  T0=$(( $(date -d "${WINDOW%/*}" +%s) - PAD_S )); T1=$(( $(date -d "${WINDOW#*/}" +%s) + PAD_S ))
else
  T0=$(( $(date -d "$SUBMITTED_AT" +%s) - PAD_S )); T1=$(( $(date +%s) ))
fi
echo "==> waiting ${PROM_SETTLE_S}s for the last scrapes, then querying Prometheus"
sleep "$PROM_SETTLE_S"
PROXY="/api/v1/namespaces/${PROM_NS}/services/http:${PROM_SVC}:${PROM_PORT}/proxy/api/v1/query_range"
prom() {  # prom <name> <promql>
  local qs; qs="$(python3 -c 'import sys,urllib.parse as u; print(u.urlencode({"query":sys.argv[1],"start":sys.argv[2],"end":sys.argv[3],"step":"15"}))' "$2" "$T0" "$T1")"
  if kc get --raw "${PROXY}?${qs}" > "$OUT/prom_$1.json" 2>/dev/null && grep -q '"status":"success"' "$OUT/prom_$1.json"; then
    echo "    prom_$1: ok"
  else
    echo "    WARN: prom_$1 failed" >&2
  fi
}
SEL="namespace=\"${NAMESPACE}\",pod=\"${POD}\",container=\"hpl\""
NSEL="instance=\"${NODE_IP}:9100\""
prom pod_cpu_cores        "sum(rate(container_cpu_usage_seconds_total{${SEL}}[1m]))"
prom pod_memory_bytes     "sum(container_memory_working_set_bytes{${SEL}})"
prom pod_cpu_throttled    "sum(rate(container_cpu_cfs_throttled_periods_total{${SEL}}[1m])) / clamp_min(sum(rate(container_cpu_cfs_periods_total{${SEL}}[1m])), 1)"
prom node_busy_cores      "sum(rate(node_cpu_seconds_total{${NSEL},mode!~\"idle|iowait|steal\"}[1m]))"
prom node_steal_cores     "sum(rate(node_cpu_seconds_total{${NSEL},mode=\"steal\"}[1m]))"
prom node_mem_avail_bytes "node_memory_MemAvailable_bytes{${NSEL}}"

# --- submitter-side provenance --------------------------------------------------
cat > "$OUT/capture.yaml" <<YAML
run_id: "${RUN_ID}"
experiment: "${EXPERIMENT}"
captured_at: "$(date -u +%FT%TZ)"
submitted_at: "${SUBMITTED_AT}"
job: "${NAMESPACE}/${JOB}"
pod: "${POD}"
job_state: "${STATE:-timeout}"
node: "${NODE_RAN}"
node_pinned: "${NODE:-}"
qos_class: "${QOS}"
image_requested: "${IMAGE}"
image_id_running: "${IMAGE_ID}"
image_digest_verified: $( [[ "$IMAGE_ID" == *"$IMAGE_DIGEST"* ]] && echo true || echo false )
job_git_commit: "${JOB_GIT_COMMIT}"
job_git_dirty: ${GIT_DIRTY}
prometheus:
  window_epoch: [${T0}, ${T1}]
  step_seconds: 15
  node_exporter_instance: "${NODE_IP}:9100"
YAML
( cd "$OUT" && rm -f checksums.sha256 && sha256sum -- * > ../.checksums.tmp && mv ../.checksums.tmp checksums.sha256 )

# --- verdict ---------------------------------------------------------------------
echo "==> evidence in ${OUT}"
grep -E '^  (time_seconds|gflops|residual_check|status):' "$OUT/manifest.yaml" || true
grep -E 'image_digest_verified|node:|qos_class' "$OUT/capture.yaml"
grep -q '^  residual_check: PASS$' "$OUT/manifest.yaml" \
  && echo "==> ACCEPTED run (residual PASS)" \
  || { echo "==> NOT a valid performance result (keep as engineering evidence)"; exit 1; }
