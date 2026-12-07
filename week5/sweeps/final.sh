# Final sweep (runs ON k8s-cp-01). Rounds interleave everything so drift can't favour one config.
#  - 2-node NB repeats (P x Q = 3 x 4, 2 workers x 6 CPU x 10Gi, N = 80% rule per NB)
#  - 1-node vs 2-node at the same per-node setup (6 CPU, 10Gi, NB=224)
set -u
for round in 1 2; do
  echo "######## round $round $(date -u +%FT%TZ)"
  for spec in "256 46336" "224 46144" "192 46272" "160 46240" "128 46336"; do set -- $spec
    EXPERIMENT=2nodenb HPL_NB=$1 HPL_N=$2 HPL_P=3 HPL_Q=4 CPU_PER_WORKER=6 MEM_PER_WORKER=10Gi \
      week5/scripts/hpl-run-2node.sh "$IMG" || true
  done
done
for round in 1 2 3; do
  EXPERIMENT=scaling NODE=k8s-worker-01.novalocal HPL_N=32704 HPL_NB=224 HPL_P=2 HPL_Q=3 CPU=6 MEM=10Gi \
    week5/scripts/hpl-run.sh "$IMG" || true
done
echo "SWEEP DONE $(date -u +%FT%TZ)"
