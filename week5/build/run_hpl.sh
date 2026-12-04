#!/usr/bin/env bash
set -euo pipefail

RUN_ID="${RUN_ID:-hpl-$(date -u +%Y%m%dT%H%M%SZ)}"
GIT_COMMIT="${GIT_COMMIT:-unknown}"
IMAGE_DIGEST="${IMAGE_DIGEST:-unknown}"
CPU_REQUEST="${CPU_REQUEST:-4}"
MEMORY_REQUEST="${MEMORY_REQUEST:-8Gi}"
PROMETHEUS_WINDOW="${PROMETHEUS_WINDOW:-unknown}"
MPI_RANKS="${MPI_RANKS:-4}"
OUT_DIR="${OUT_DIR:-/tmp/hpl-results/${RUN_ID}}"

mkdir -p "$OUT_DIR"
cd /opt/hpl/bin/Linux_OpenBLAS

START_TS="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
mpirun --allow-run-as-root -np "$MPI_RANKS" ./xhpl | tee "$OUT_DIR/HPL.out"
END_TS="$(date -u +%Y-%m-%dT%H:%M:%SZ)"

if [ "$PROMETHEUS_WINDOW" = "unknown" ]; then
  PROMETHEUS_WINDOW="${START_TS}/${END_TS}"
fi

RESULT_LINE="$(awk '/^(WR|WC)[0-9A-Za-z_]*[[:space:]]+[0-9]+/ {line=$0} END {print line}' "$OUT_DIR/HPL.out")"
N_VAL="$(echo "$RESULT_LINE" | awk '{print $2}')"
NB_VAL="$(echo "$RESULT_LINE" | awk '{print $3}')"
P_VAL="$(echo "$RESULT_LINE" | awk '{print $4}')"
Q_VAL="$(echo "$RESULT_LINE" | awk '{print $5}')"
TIME_VAL="$(echo "$RESULT_LINE" | awk '{print $(NF-1)}')"
GFLOPS_VAL="$(echo "$RESULT_LINE" | awk '{print $NF}')"

if grep -qE "PASSED|residual.*<=.*16\.0.*PASS" "$OUT_DIR/HPL.out" && ! grep -q "FAILED" "$OUT_DIR/HPL.out"; then
  RESIDUAL="PASS"
else
  RESIDUAL="FAIL"
fi

cat << YAML > "$OUT_DIR/manifest.yaml"
run_id: ${RUN_ID}
git_commit: ${GIT_COMMIT}
image_digest: ${IMAGE_DIGEST}
execution:
  platform: kubernetes
  node_count: 1
  cpu_request: ${CPU_REQUEST}
  memory_request: ${MEMORY_REQUEST}
hpl:
  N: ${N_VAL:-4096}
  NB: ${NB_VAL:-128}
  P: ${P_VAL:-2}
  Q: ${Q_VAL:-2}
software:
  hpl: 2.3
  blas: OpenBLAS-0.3.28
  mpi: OpenMPI-4.1.6
result:
  time_seconds: ${TIME_VAL:-0}
  gflops: ${GFLOPS_VAL:-0}
  residual_check: ${RESIDUAL}
telemetry:
  prometheus_window: ${PROMETHEUS_WINDOW}
YAML

echo "=== HPL MANIFEST ==="
cat "$OUT_DIR/manifest.yaml"
