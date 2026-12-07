#!/usr/bin/env bash
# hpl-run-2node.sh — submit ONE two-node HPL run as a Kubeflow MPIJob and
# capture its evidence. Needs the MPI Operator (week5/k8s/mpi-operator-app.yaml).
#
# RUN ON: WORKSTATION, from the repository root. kubectl executes on k8s-cp-01.
#
# Usage (CP_SSH=local to run ON k8s-cp-01, see RUNBOOK "Running on k8s-cp-01"):
#   PULL_SECRET=ghcr-pull HPL_N=46272 HPL_NB=192 HPL_P=3 HPL_Q=4 CPU_PER_WORKER=6 MEM_PER_WORKER=10Gi \
#     week5/scripts/hpl-run-2node.sh ghcr.io/…/hpl-runner@sha256:<64hex> [run-id]
#
# Optional env: EXPERIMENT=2node  WORKERS=2  NODES=k8s-worker-01.novalocal,k8s-worker-02.novalocal
#   NAMESPACE=hpl-bench CP_SSH=cp TIMEOUT_S=3600 PROM_SETTLE_S=45 PAD_S=60 KEEP=0
#   HPL_PMAP HPL_PFACT HPL_NBMIN HPL_NDIV HPL_RFACT HPL_BCAST HPL_DEPTH HPL_SWAP
#
# One rank per CPU: P*Q must equal WORKERS*CPU_PER_WORKER. Worker pods are forced
# onto different nodes (pod anti-affinity) and restricted to NODES.
# Writes evidence/hpl/<run-id>/ like hpl-run.sh, plus per-worker placement.

set -euo pipefail

IMAGE="${1:?usage: $0 <image@sha256:...> [run-id]}"
EXPERIMENT="${EXPERIMENT:-2node}"
HPL_N="${HPL_N:?set HPL_N}"; HPL_NB="${HPL_NB:?set HPL_NB}"
HPL_P="${HPL_P:?set HPL_P}"; HPL_Q="${HPL_Q:?set HPL_Q}"
WORKERS="${WORKERS:-2}"
CPU_PER_WORKER="${CPU_PER_WORKER:?set CPU_PER_WORKER (integer, e.g. 6)}"
MEM_PER_WORKER="${MEM_PER_WORKER:?set MEM_PER_WORKER (e.g. 10Gi)}"
NODES="${NODES:-k8s-worker-01.novalocal,k8s-worker-02.novalocal}"
NAMESPACE="${NAMESPACE:-hpl-bench}"; CP_SSH="${CP_SSH:-cp}"
TIMEOUT_S="${TIMEOUT_S:-3600}"; PROM_SETTLE_S="${PROM_SETTLE_S:-45}"; PAD_S="${PAD_S:-60}"
PROM_NS="${PROM_NS:-monitoring}"; PROM_SVC="${PROM_SVC:-monitoring-kube-prometheus-prometheus}"; PROM_PORT="${PROM_PORT:-9090}"

[[ "$IMAGE" =~ @sha256:[0-9a-f]{64}$ ]] || { echo "refusing: image must be pinned by digest" >&2; exit 2; }
[[ "$CPU_PER_WORKER" =~ ^[1-9][0-9]*$ ]] || { echo "CPU_PER_WORKER must be an integer (one rank per CPU)" >&2; exit 2; }
IMAGE_DIGEST="${IMAGE##*@}"
RANKS=$((HPL_P * HPL_Q)); SLOTS="$CPU_PER_WORKER"
(( RANKS == WORKERS * SLOTS )) || { echo "refusing: P*Q=${RANKS} must equal WORKERS*CPU_PER_WORKER=$((WORKERS * SLOTS))" >&2; exit 2; }

TS="$(date -u +%Y%m%dT%H%M%SZ)"
RUN_ID="${2:-w5-${EXPERIMENT}-n${HPL_N}-nb${HPL_NB}-p${HPL_P}q${HPL_Q}-w${WORKERS}x${CPU_PER_WORKER}-${TS}}"
# Short unique name (pods become <job>-worker-N / <job>-launcher-xxxxx): keeps the full timestamp.
JOB="w5-2n-nb${HPL_NB}-$(tr '[:upper:]' '[:lower:]' <<<"$TS")"
[[ -z "${2:-}" ]] || JOB="$(tr '[:upper:]_.' '[:lower:]--' <<<"$2" | cut -c1-45 | sed 's/-*$//')"
OUT="evidence/hpl/${RUN_ID}"; mkdir -p "$OUT"
# On k8s-cp-01 there is no checkout: pass JOB_GIT_COMMIT / GIT_DIRTY from the workstation.
JOB_GIT_COMMIT="${JOB_GIT_COMMIT:-$(git rev-parse HEAD 2>/dev/null || echo unknown)}"
GIT_DIRTY="${GIT_DIRTY:-$( [[ -z "$(git status --porcelain -- . ':!evidence' 2>/dev/null)" ]] && echo false || echo true )}"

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

# --- memory sanity: each worker holds ~1/WORKERS of the matrix -------------
mem_bytes() { python3 - "$1" <<'PY'
import re,sys
m=re.fullmatch(r'(\d+(?:\.\d+)?)(Ki|Mi|Gi|Ti|K|M|G|T)?',sys.argv[1]); v=float(m[1])
print(int(v*{'Ki':2**10,'Mi':2**20,'Gi':2**30,'Ti':2**40,'K':1e3,'M':1e6,'G':1e9,'T':1e12,None:1}[m[2]]))
PY
}
PER_WORKER_B=$(( 8 * HPL_N * HPL_N / WORKERS ))
LIMIT_B="$(mem_bytes "$MEM_PER_WORKER")"
PCT=$(( 100 * PER_WORKER_B / LIMIT_B ))
echo "==> ${RUN_ID}: matrix ≈ $((8 * HPL_N * HPL_N / 1073741824)) GiB total, ≈ $((PER_WORKER_B / 1048576)) MiB per worker = ${PCT}% of ${MEM_PER_WORKER}"
(( PCT <= 85 )) || { echo "refusing: ${PCT}% of the per-worker memory limit (OOM risk). Lower HPL_N." >&2; exit 2; }
MEM_MI=$(( LIMIT_B / 1048576 ))

# --- optional HPL.dat knobs ------------------------------------------------------
KNOB_ENV=""
for k in PMAP PFACT NBMIN NDIV RFACT BCAST DEPTH SWAP; do
  v="HPL_$k"; [[ -n "${!v:-}" ]] && KNOB_ENV+="                - {name: $v, value: \"${!v}\"}"$'\n'
done
PULL=""; [[ -n "${PULL_SECRET:-}" ]] && PULL="          imagePullSecrets: [{name: \"${PULL_SECRET}\"}]"
NODE_LIST="$(tr ',' '\n' <<<"$NODES" | sed 's/^/                        - /')"

# --- render the MPIJob -------------------------------------------------------------
cat > "$OUT/mpijob.yaml" <<YAML
apiVersion: kubeflow.org/v2beta1
kind: MPIJob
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
  slotsPerWorker: ${SLOTS}
  sshAuthMountPath: /home/hpl/.ssh
  launcherCreationPolicy: WaitForWorkersReady
  mpiImplementation: OpenMPI
  runPolicy:
    cleanPodPolicy: None            # keep pods until evidence is captured; script deletes the job
    ttlSecondsAfterFinished: 3600   # safety net if the script is interrupted
    activeDeadlineSeconds: ${TIMEOUT_S}
    backoffLimit: 0
  mpiReplicaSpecs:
    Launcher:
      replicas: 1
      restartPolicy: Never
      template:
        metadata:
          labels: {scc.chpc/run: "${JOB}", scc.chpc/role: launcher}
        spec:
${PULL}
          securityContext: {runAsNonRoot: true, runAsUser: 1000}
          containers:
            - name: launcher
              image: "${IMAGE}"
              securityContext: {allowPrivilegeEscalation: false, capabilities: {drop: ["ALL"]}}
              resources:
                requests: {cpu: 500m, memory: 512Mi}
                limits:   {cpu: 500m, memory: 512Mi}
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
${KNOB_ENV}                - {name: WORKERS, value: "${WORKERS}"}
                - {name: CPU_PER_WORKER, value: "${CPU_PER_WORKER}"}
                - {name: MEMORY_PER_WORKER, value: "${MEM_PER_WORKER}"}
                # totals across all workers (what the ranks actually get)
                - {name: CPU_REQUEST_MILLI, value: "$((WORKERS * CPU_PER_WORKER * 1000))"}
                - {name: CPU_LIMIT_MILLI, value: "$((WORKERS * CPU_PER_WORKER * 1000))"}
                - {name: MEMORY_REQUEST_MI, value: "$((WORKERS * MEM_MI))"}
                - {name: MEMORY_LIMIT_MI, value: "$((WORKERS * MEM_MI))"}
                - name: NODE_NAME
                  valueFrom: {fieldRef: {fieldPath: spec.nodeName}}
                - name: POD_NAME
                  valueFrom: {fieldRef: {fieldPath: metadata.name}}
                - name: POD_NAMESPACE
                  valueFrom: {fieldRef: {fieldPath: metadata.namespace}}
    Worker:
      replicas: ${WORKERS}
      restartPolicy: Never
      template:
        metadata:
          labels: {scc.chpc/run: "${JOB}", scc.chpc/role: worker}
        spec:
${PULL}
          securityContext: {runAsNonRoot: true, runAsUser: 1000}
          affinity:
            nodeAffinity:
              requiredDuringSchedulingIgnoredDuringExecution:
                nodeSelectorTerms:
                  - matchExpressions:
                      - key: kubernetes.io/hostname
                        operator: In
                        values:
${NODE_LIST}
            podAntiAffinity:              # one worker per node
              requiredDuringSchedulingIgnoredDuringExecution:
                - topologyKey: kubernetes.io/hostname
                  labelSelector:
                    matchLabels: {scc.chpc/run: "${JOB}", scc.chpc/role: worker}
          containers:
            - name: hpl
              image: "${IMAGE}"
              command: ["/usr/sbin/sshd"]
              args: ["-De", "-f", "/home/hpl/.sshd_config"]
              securityContext: {allowPrivilegeEscalation: false, capabilities: {drop: ["ALL"]}}
              readinessProbe:              # launcher is created only after sshd answers
                tcpSocket: {port: 2222}
                periodSeconds: 2
              resources:                   # requests == limits -> Guaranteed QoS
                requests: {cpu: "${CPU_PER_WORKER}", memory: "${MEM_PER_WORKER}"}
                limits:   {cpu: "${CPU_PER_WORKER}", memory: "${MEM_PER_WORKER}"}
              volumeMounts:
                - {name: dshm, mountPath: /dev/shm}
          volumes:
            - name: dshm
              emptyDir: {medium: Memory, sizeLimit: 1Gi}
YAML
sed -i '/^$/d' "$OUT/mpijob.yaml"

# --- submit -------------------------------------------------------------------------
kc get crd mpijobs.kubeflow.org >/dev/null 2>&1 || { echo "MPI Operator CRD not found — sync week5/k8s/mpi-operator-app.yaml first" >&2; exit 1; }
kc_once apply -f - < "$OUT/mpijob.yaml"
SUBMITTED_AT="$(date -u +%FT%TZ)"

# --- wait: surface scheduling / image problems early --------------------------------
echo "==> waiting for mpijob/${JOB} (timeout ${TIMEOUT_S}s)"
deadline=$(( $(date +%s) + TIMEOUT_S + 180 )); warned=0; STATE=""
while (( $(date +%s) < deadline )); do
  STATE="$(kc -n "$NAMESPACE" get mpijob "$JOB" -o jsonpath='{.status.conditions[?(@.status=="True")].type}' 2>/dev/null || true)"
  [[ "$STATE" == *Succeeded* || "$STATE" == *Failed* ]] && break
  REASONS="$(kc -n "$NAMESPACE" get pods -l "scc.chpc/run=${JOB}" -o jsonpath='{range .items[*]}{.status.containerStatuses[0].state.waiting.reason}{" "}{end}' 2>/dev/null || true)"
  if [[ "$REASONS" =~ ImagePullBackOff|ErrImagePull|InvalidImageName ]]; then
    echo "ERROR: a pod cannot pull the image. Events:" >&2
    kc -n "$NAMESPACE" describe pods -l "scc.chpc/run=${JOB}" | tee "$OUT/describe-pods.txt" | grep -A12 'Events:' >&2
    exit 1
  fi
  if (( warned == 0 )) && (( $(date +%s) - $(date -d "$SUBMITTED_AT" +%s) > 150 )); then
    if kc -n "$NAMESPACE" get pods -l "scc.chpc/run=${JOB}" --no-headers 2>/dev/null | grep -q Pending; then
      echo "WARN: pods still Pending after 2.5 min:" >&2
      kc -n "$NAMESPACE" describe pods -l "scc.chpc/run=${JOB}" | grep -E 'Name:|FailedScheduling|Insufficient|didn' >&2; warned=1
    fi
  fi
  sleep 10
done
echo "==> mpijob state: ${STATE:-timeout}"

# --- collect ---------------------------------------------------------------------------
kc -n "$NAMESPACE" get mpijob "$JOB" -o yaml > "$OUT/mpijob.live.yaml"
kc -n "$NAMESPACE" get pods -l "scc.chpc/run=${JOB}" -o wide > "$OUT/placement.txt"
kc -n "$NAMESPACE" get pods -l "scc.chpc/run=${JOB}" -o yaml > "$OUT/pods.yaml"
kc -n "$NAMESPACE" describe pods -l "scc.chpc/run=${JOB}" > "$OUT/describe-pods.txt"
LAUNCHER="$(kc -n "$NAMESPACE" get pods -l "scc.chpc/run=${JOB},scc.chpc/role=launcher" -o jsonpath='{.items[0].metadata.name}')"
kc -n "$NAMESPACE" logs "$LAUNCHER" > "$OUT/hpl.log"
WROWS="$(kc -n "$NAMESPACE" get pods -l "scc.chpc/run=${JOB},scc.chpc/role=worker" \
          -o jsonpath='{range .items[*]}{.metadata.name}{" "}{.spec.nodeName}{" "}{.status.containerStatuses[0].imageID}{"\n"}{end}')"
W_NODES="$(awk '{print $2}' <<<"$WROWS" | sort -u | paste -sd, -)"
N_DISTINCT="$(awk '{print $2}' <<<"$WROWS" | sort -u | grep -c .)"
DIGEST_OK=true; while read -r _ _ iid; do [[ "$iid" == *"$IMAGE_DIGEST"* ]] || DIGEST_OK=false; done <<<"$WROWS"
NODE_IPS=""
for n in ${W_NODES//,/ }; do
  ip="$(kc get node "$n" -o jsonpath='{.status.addresses[?(@.type=="InternalIP")].address}')"
  NODE_IPS+="${NODE_IPS:+|}${ip}:9100"
  kc describe node "$n" | sed -n '/^Capacity:/,/^Events:/p' > "$OUT/node-${n%%.*}.txt"
done

sed -n '/===== BEGIN HPL.dat =====/,/===== END HPL.dat =====/p' "$OUT/hpl.log" | sed '1d;$d' > "$OUT/HPL.dat"
sed -n '/===== BEGIN HPL RUN MANIFEST =====/,/===== END HPL RUN MANIFEST =====/p' "$OUT/hpl.log" | sed '1d;$d' > "$OUT/manifest.yaml"
[[ -s "$OUT/manifest.yaml" ]] || echo "WARN: no manifest in launcher log (run crashed before finishing?)" >&2

# --- Prometheus over the run window ------------------------------------------------------
WINDOW="$(sed -n 's/^  prometheus_window: "\(.*\)"$/\1/p' "$OUT/manifest.yaml")"
if [[ -n "$WINDOW" ]]; then
  T0=$(( $(date -d "${WINDOW%/*}" +%s) - PAD_S )); T1=$(( $(date -d "${WINDOW#*/}" +%s) + PAD_S ))
else
  T0=$(( $(date -d "$SUBMITTED_AT" +%s) - PAD_S )); T1=$(date +%s)
fi
echo "==> waiting ${PROM_SETTLE_S}s for the last scrapes, then querying Prometheus"
sleep "$PROM_SETTLE_S"
PROXY="/api/v1/namespaces/${PROM_NS}/services/http:${PROM_SVC}:${PROM_PORT}/proxy/api/v1/query_range"
prom() {
  local qs; qs="$(python3 -c 'import sys,urllib.parse as u; print(u.urlencode({"query":sys.argv[1],"start":sys.argv[2],"end":sys.argv[3],"step":"15"}))' "$2" "$T0" "$T1")"
  if kc get --raw "${PROXY}?${qs}" > "$OUT/prom_$1.json" 2>/dev/null && grep -q '"status":"success"' "$OUT/prom_$1.json"; then
    echo "    prom_$1: ok"; else echo "    WARN: prom_$1 failed" >&2; fi
}
SEL="namespace=\"${NAMESPACE}\",pod=~\"${JOB}-worker-.*\",container=\"hpl\""
NSEL="instance=~\"${NODE_IPS}\""
prom pod_cpu_cores           "sum(rate(container_cpu_usage_seconds_total{${SEL}}[1m]))"
prom pod_cpu_cores_by_pod    "sum by (pod) (rate(container_cpu_usage_seconds_total{${SEL}}[1m]))"
prom pod_memory_bytes        "sum(container_memory_working_set_bytes{${SEL}})"
prom pod_cpu_throttled       "sum(rate(container_cpu_cfs_throttled_periods_total{${SEL}}[1m])) / clamp_min(sum(rate(container_cpu_cfs_periods_total{${SEL}}[1m])), 1)"
prom pod_net_rx_bytes_by_pod "sum by (pod) (rate(container_network_receive_bytes_total{namespace=\"${NAMESPACE}\",pod=~\"${JOB}-worker-.*\"}[1m]))"
prom node_busy_cores         "sum by (instance) (rate(node_cpu_seconds_total{${NSEL},mode!~\"idle|iowait|steal\"}[1m]))"
prom node_steal_cores        "sum(rate(node_cpu_seconds_total{${NSEL},mode=\"steal\"}[1m]))"

cat > "$OUT/capture.yaml" <<YAML
run_id: "${RUN_ID}"
experiment: "${EXPERIMENT}"
kind: MPIJob
captured_at: "$(date -u +%FT%TZ)"
submitted_at: "${SUBMITTED_AT}"
job: "${NAMESPACE}/${JOB}"
job_state: "${STATE:-timeout}"
launcher_pod: "${LAUNCHER}"
workers: ${WORKERS}
worker_nodes: "${W_NODES}"
workers_on_distinct_nodes: $( (( N_DISTINCT == WORKERS )) && echo true || echo false )
cpu_per_worker: "${CPU_PER_WORKER}"
memory_per_worker: "${MEM_PER_WORKER}"
image_requested: "${IMAGE}"
image_digest_verified: ${DIGEST_OK}
job_git_commit: "${JOB_GIT_COMMIT}"
job_git_dirty: ${GIT_DIRTY}
prometheus:
  window_epoch: [${T0}, ${T1}]
  step_seconds: 15
  node_exporter_instances: "${NODE_IPS}"
YAML
( cd "$OUT" && rm -f checksums.sha256 && sha256sum -- * > ../.checksums.tmp && mv ../.checksums.tmp checksums.sha256 )

if [[ "${KEEP:-0}" != 1 ]]; then kc -n "$NAMESPACE" delete mpijob "$JOB" --wait=false >/dev/null && echo "==> mpijob deleted (pods freed); evidence kept"; fi

echo "==> evidence in ${OUT}"
grep -E '^  (node_count|time_seconds|gflops|residual_check|status):' "$OUT/manifest.yaml" || true
grep -E 'worker_nodes|workers_on_distinct_nodes|image_digest_verified' "$OUT/capture.yaml"
grep -q '^  residual_check: PASS$' "$OUT/manifest.yaml" \
  && echo "==> ACCEPTED run (residual PASS)" \
  || { echo "==> NOT a valid performance result (keep as engineering evidence)"; exit 1; }
