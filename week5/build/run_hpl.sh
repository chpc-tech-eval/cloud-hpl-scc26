#!/usr/bin/env bash
# run-hpl — container entrypoint for the HPL runner image.
#
# 1. writes HPL.dat from environment variables (one image, many experiments)
# 2. runs xhpl under mpirun and streams its output
# 3. prints a machine-readable run manifest (Week-5 result contract) between
#        ===== BEGIN HPL RUN MANIFEST =====  /  ===== END HPL RUN MANIFEST =====
#    so it can be extracted from `kubectl logs` after the pod is gone
# 4. exits 0 only if mpirun succeeded AND the residual check PASSED
#
# Inputs (env):
#   HPL_N HPL_NB HPL_P HPL_Q     problem size, block size, process grid
#   HPL_PMAP HPL_PFACT HPL_NBMIN HPL_NDIV HPL_RFACT HPL_BCAST HPL_DEPTH HPL_SWAP
#                                optional algorithm knobs (defaults: 0 2 4 2 2 1 1 2)
#   MPI_RANKS                    defaults to P*Q (must equal P*Q)
#   MPI_EXTRA_ARGS               extra mpirun flags (recorded in the manifest)
#   RUN_ID EXPERIMENT            identifiers chosen by the submitter
#   IMAGE_DIGEST JOB_GIT_COMMIT  provenance passed in by the submitter
#   CPU_REQUEST_MILLI MEMORY_REQUEST_MI CPU_LIMIT_MILLI MEMORY_LIMIT_MI
#   NODE_NAME POD_NAME POD_NAMESPACE   (Kubernetes Downward API)
#   SMOKE=1                      tiny CI test (N=1000, NB=64, 1x2, oversubscribe)
#   OMPI_MCA_orte_default_hostfile   set by the MPI Operator on the launcher ->
#                                two-node mode: ranks start over ssh as `run-hpl --rank`
#   WORKERS CPU_PER_WORKER MEMORY_PER_WORKER   two-node bookkeeping (submitter)
#
# Nothing secret is read or printed: only the allowlisted values below.

set -uo pipefail

if [[ "${SMOKE:-0}" == "1" ]]; then
  : "${HPL_N:=1000}" "${HPL_NB:=64}" "${HPL_P:=1}" "${HPL_Q:=2}"
  : "${MPI_EXTRA_ARGS:=--oversubscribe}"
  : "${RUN_ID:=smoke-$(date -u +%Y%m%dT%H%M%SZ)}"
  : "${EXPERIMENT:=ci-smoke}"
fi

HPL_N="${HPL_N:-4096}"
HPL_NB="${HPL_NB:-128}"
HPL_P="${HPL_P:-2}"
HPL_Q="${HPL_Q:-2}"
# Algorithm knobs (HPL.dat lines 9, 15-24). Defaults = the values used so far.
HPL_PMAP="${HPL_PMAP:-0}"     # 0=row-major, 1=column-major process mapping
HPL_PFACT="${HPL_PFACT:-2}"   # panel factorisation 0=left 1=Crout 2=right
HPL_NBMIN="${HPL_NBMIN:-4}"   # recursive stopping criterion
HPL_NDIV="${HPL_NDIV:-2}"     # panels in recursion
HPL_RFACT="${HPL_RFACT:-2}"   # recursive factorisation 0=left 1=Crout 2=right
HPL_BCAST="${HPL_BCAST:-1}"   # broadcast 0=1rg 1=1rM 2=2rg 3=2rM 4=Lng 5=LnM
HPL_DEPTH="${HPL_DEPTH:-1}"   # look-ahead depth
HPL_SWAP="${HPL_SWAP:-2}"     # swapping 0=bin-exch 1=long 2=mix
MPI_RANKS="${MPI_RANKS:-$((HPL_P * HPL_Q))}"
# Two-node mode is detected from the hostfile the MPI Operator gives the launcher.
HOSTFILE="${OMPI_MCA_orte_default_hostfile:-}"
if [[ -n "$HOSTFILE" ]]; then
  MPI_EXTRA_ARGS="${MPI_EXTRA_ARGS:---bind-to none}"
else
  MPI_EXTRA_ARGS="${MPI_EXTRA_ARGS:---bind-to none --use-hwthread-cpus}"
fi
MPI_IFACE="${MPI_IFACE:-eth0}"        # pod network interface used for MPI traffic
RUN_ID="${RUN_ID:-hpl-$(date -u +%Y%m%dT%H%M%SZ)}"
EXPERIMENT="${EXPERIMENT:-unspecified}"
WORK_DIR="${WORK_DIR:-/work}"
XHPL="${XHPL:-/opt/hpl/bin/xhpl}"

die() { echo "run-hpl: $*" >&2; exit 2; }
for v in HPL_N HPL_NB HPL_P HPL_Q MPI_RANKS HPL_NBMIN HPL_NDIV; do
  [[ "${!v}" =~ ^[1-9][0-9]*$ ]] || die "$v must be a positive integer (got '${!v}')"
done
rng() { [[ "${!1}" =~ ^[0-9]+$ ]] && (( ${!1} >= $2 && ${!1} <= $3 )) || die "$1 must be $2..$3 (got '${!1}')"; }
rng HPL_PMAP 0 1; rng HPL_PFACT 0 2; rng HPL_RFACT 0 2; rng HPL_BCAST 0 5; rng HPL_DEPTH 0 9; rng HPL_SWAP 0 2
(( MPI_RANKS == HPL_P * HPL_Q )) || die "MPI_RANKS ($MPI_RANKS) must equal P*Q ($((HPL_P * HPL_Q)))"
[[ -x "$XHPL" ]] || die "xhpl not found at $XHPL"

mkdir -p "$WORK_DIR" && cd "$WORK_DIR" || die "cannot use work dir $WORK_DIR"

write_hpl_dat() {
cat > HPL.dat <<EOF
HPLinpack benchmark input file
Innovative Computing Laboratory, University of Tennessee
HPL.out      output file name (if any)
6            device out (6=stdout,7=stderr,file)
1            # of problems sizes (N)
${HPL_N}     Ns
1            # of NBs
${HPL_NB}    NBs
${HPL_PMAP}            PMAP process mapping (0=Row-,1=Column-major)
1            # of process grids (P x Q)
${HPL_P}     Ps
${HPL_Q}     Qs
16.0         threshold
1            # of panel fact
${HPL_PFACT}            PFACTs (0=left, 1=Crout, 2=Right)
1            # of recursive stopping criterium
${HPL_NBMIN}            NBMINs (>= 1)
1            # of panels in recursion
${HPL_NDIV}            NDIVs
1            # of recursive panel fact
${HPL_RFACT}            RFACTs (0=left, 1=Crout, 2=Right)
1            # of broadcast
${HPL_BCAST}            BCASTs (0=1rg,1=1rM,2=2rg,3=2rM,4=Lng,5=LnM)
1            # of lookahead depth
${HPL_DEPTH}            DEPTHs (>=0)
${HPL_SWAP}            SWAP (0=bin-exch,1=long,2=mix)
64           swapping threshold
0            L1 in (0=transposed,1=no-transposed) form
0            U  in (0=transposed,1=no-transposed) form
1            Equilibration (0=no,1=yes)
8            memory alignment in double (> 0)
EOF
}

# --- rank mode (two-node runs) -------------------------------------------------
# mpirun starts every rank as `run-hpl --rank` with the HPL_* variables forwarded.
# HPL only reads HPL.dat on rank 0, so rank 0 writes it into its own working
# directory (on whichever pod it landed) and every rank then becomes xhpl.
if [[ "${1:-}" == "--rank" ]]; then
  [[ "${OMPI_COMM_WORLD_RANK:-0}" == "0" ]] && write_hpl_dat
  exec "$XHPL"
fi

write_hpl_dat

# --- facts about the software and the CPU this run actually saw -------------
pkg() { rpm -q --qf '%{NAME}-%{VERSION}-%{RELEASE}' "$1" 2>/dev/null || echo "unknown"; }
SW_MPI="$(pkg openmpi)"
SW_BLAS="$(pkg openblas-serial)"
SW_MPIRUN="$(mpirun --version 2>/dev/null | head -n1 || echo unknown)"
CPU_MODEL="$(lscpu 2>/dev/null | sed -n 's/^Model name:[[:space:]]*//p' | head -n1)"
CPU_FLAGS="$(lscpu 2>/dev/null | sed -n 's/^Flags:[[:space:]]*//p')"
has_flag() { [[ " $CPU_FLAGS " == *" $1 "* ]] && echo true || echo false; }
CGROUP_CPU_MAX="$(cat /sys/fs/cgroup/cpu.max 2>/dev/null || echo unknown)"
# CPUs this process may run on (nproc would report OMP_NUM_THREADS instead)
VISIBLE_CPUS="$(awk '/^Cpus_allowed_list/{print $2}' /proc/self/status 2>/dev/null || echo unknown)"

if [[ -n "$HOSTFILE" ]]; then
  [[ -r "$HOSTFILE" ]] || die "hostfile $HOSTFILE not readable"
  NODE_COUNT="$(grep -cvE '^[[:space:]]*(#|$)' "$HOSTFILE")"
  HOSTS="$(awk '!/^[[:space:]]*(#|$)/{print $1}' "$HOSTFILE" | paste -sd, -)"
  FWD=()
  for v in OPENBLAS_NUM_THREADS OMP_NUM_THREADS \
           HPL_N HPL_NB HPL_P HPL_Q HPL_PMAP HPL_PFACT HPL_NBMIN HPL_NDIV HPL_RFACT HPL_BCAST HPL_DEPTH HPL_SWAP; do
    export "$v"; FWD+=(-x "$v")
  done
  MPI_CMD=(mpirun --prefix /usr/lib64/openmpi --wdir "$WORK_DIR" "${FWD[@]}"
           --mca btl tcp,self,vader --mca btl_vader_single_copy_mechanism none --mca btl_tcp_if_include "$MPI_IFACE" --mca oob_tcp_if_include "$MPI_IFACE"
           ${MPI_EXTRA_ARGS} -np "$MPI_RANKS" /usr/local/bin/run-hpl --rank)
else
  NODE_COUNT=1; HOSTS="localhost"
  MPI_CMD=(mpirun ${MPI_EXTRA_ARGS} -np "$MPI_RANKS" "$XHPL")
fi
HPL_DAT_SHA256="$(sha256sum HPL.dat | cut -d" " -f1)"
echo "===== BEGIN HPL.dat ====="; cat HPL.dat; echo "===== END HPL.dat ====="

echo "run-hpl: run_id=${RUN_ID} N=${HPL_N} NB=${HPL_NB} PxQ=${HPL_P}x${HPL_Q} ranks=${MPI_RANKS}"
echo "run-hpl: ${MPI_CMD[*]}"

START_TS="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
"${MPI_CMD[@]}" 2>&1 | tee hpl.out
MPI_RC=${PIPESTATUS[0]}
END_TS="$(date -u +%Y-%m-%dT%H:%M:%SZ)"

# --- parse HPL output ---------------------------------------------------------
# Result line, e.g.:  WR11C2R4  20000  128  2  2  52.31  1.0198e+02
RESULT_LINE="$(grep -E '^W[RC][0-9A-Z]+[[:space:]]+[0-9]+[[:space:]]+[0-9]+' hpl.out | head -n1)"
read -r R_TV R_N R_NB R_P R_Q R_TIME R_GFLOPS _ <<<"${RESULT_LINE:-x x x x x x x}"
# Residual line, e.g.: ||Ax-b||_oo/(eps*(||A||_oo*||x||_oo+||b||_oo)*N)= 3.97e-03 ...... PASSED
RESID_LINE="$(grep -E 'Ax-b' hpl.out | grep -E 'PASSED|FAILED' | head -n1)"
RESID_VALUE="$(sed -E 's/.*=[[:space:]]*([0-9.eE+-]+).*/\1/' <<<"$RESID_LINE")"
HPL_BANNER="$(grep -m1 -oE 'HPLinpack [0-9.]+' hpl.out || true)"

if [[ -z "$RESULT_LINE" ]]; then
  RESIDUAL_CHECK="FAIL"; STATUS="incomplete"      # no result line: crashed/killed
elif grep -q 'FAILED' hpl.out || [[ "$RESID_LINE" != *PASSED* ]]; then
  RESIDUAL_CHECK="FAIL"; STATUS="completed"
else
  RESIDUAL_CHECK="PASS"; STATUS="completed"
fi
[[ $MPI_RC -ne 0 && "$STATUS" == "completed" ]] && STATUS="completed_nonzero_exit"

q() { printf '"%s"' "${1//\"/\\\"}"; }   # YAML-safe double-quoted scalar
num() { [[ "$1" =~ ^[0-9.eE+-]+$ ]] && printf '%s' "$1" || printf 'null'; }

echo "===== BEGIN HPL RUN MANIFEST ====="
cat <<YAML
schema_version: "1.0"
run_id: $(q "$RUN_ID")
experiment: $(q "$EXPERIMENT")
git_commit: $(q "${HPL_IMAGE_GIT_COMMIT:-unknown}")
job_git_commit: $(q "${JOB_GIT_COMMIT:-unknown}")
image_digest: $(q "${IMAGE_DIGEST:-unknown}")
execution:
  platform: kubernetes
  node_count: ${NODE_COUNT}
  mpi_hosts: $(q "$HOSTS")
  workers: ${WORKERS:-1}
  cpu_per_worker: $(q "${CPU_PER_WORKER:-}")
  memory_per_worker: $(q "${MEMORY_PER_WORKER:-}")
  node_name: $(q "${NODE_NAME:-unknown}")
  pod_name: $(q "${POD_NAME:-unknown}")
  namespace: $(q "${POD_NAMESPACE:-unknown}")
  cpu_request: $(q "${CPU_REQUEST_MILLI:+${CPU_REQUEST_MILLI}m}")
  memory_request: $(q "${MEMORY_REQUEST_MI:+${MEMORY_REQUEST_MI}Mi}")
  cpu_limit: $(q "${CPU_LIMIT_MILLI:+${CPU_LIMIT_MILLI}m}")
  memory_limit: $(q "${MEMORY_LIMIT_MI:+${MEMORY_LIMIT_MI}Mi}")
  mpi_ranks: ${MPI_RANKS}
  mpirun_command: $(q "${MPI_CMD[*]}")
  visible_cpus: $(q "$VISIBLE_CPUS")
  cgroup_cpu_max: $(q "$CGROUP_CPU_MAX")
  cpu_model: $(q "$CPU_MODEL")
  cpu_flags: {avx: $(has_flag avx), avx2: $(has_flag avx2), fma: $(has_flag fma), avx512f: $(has_flag avx512f)}
hpl:
  N: ${HPL_N}
  NB: ${HPL_NB}
  P: ${HPL_P}
  Q: ${HPL_Q}
  PMAP: ${HPL_PMAP}
  PFACT: ${HPL_PFACT}
  NBMIN: ${HPL_NBMIN}
  NDIV: ${HPL_NDIV}
  RFACT: ${HPL_RFACT}
  BCAST: ${HPL_BCAST}
  DEPTH: ${HPL_DEPTH}
  SWAP: ${HPL_SWAP}
  variant: $(q "${R_TV}")
  hpl_dat_sha256: $(q "$HPL_DAT_SHA256")
software:
  hpl: $(q "${HPL_BANNER:-HPLinpack ${HPL_VERSION:-unknown}}")
  blas: $(q "$SW_BLAS")
  mpi: $(q "$SW_MPI")
  mpirun_version: $(q "$SW_MPIRUN")
result:
  status: $(q "$STATUS")
  mpirun_exit_code: ${MPI_RC}
  time_seconds: $(num "$R_TIME")
  gflops: $(num "$R_GFLOPS")
  residual: $(num "$RESID_VALUE")
  residual_check: ${RESIDUAL_CHECK}
telemetry:
  prometheus_window: $(q "${START_TS}/${END_TS}")
YAML
echo "===== END HPL RUN MANIFEST ====="

[[ $MPI_RC -eq 0 && "$RESIDUAL_CHECK" == "PASS" ]] && exit 0 || exit 1
