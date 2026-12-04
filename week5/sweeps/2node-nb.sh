# Two-node NB sweep (runs ON k8s-cp-01 via week5/scripts/cp-remote.sh).
# Fixed: 2 workers x 6 CPU x 10Gi, P x Q = 3 x 4 (closest to square, Q > P).
# N = largest multiple of NB <= sqrt(0.1 x 20 GiB) = 46,341  (80% of the pods' memory).
# Repeats are interleaved (round-robin) so slow drift cannot favour one NB.
set -u
export HPL_P=3 HPL_Q=4 CPU_PER_WORKER=6 MEM_PER_WORKER=10Gi EXPERIMENT=2nodenb
for round in 1 2 3; do
  echo "######## round $round $(date -u +%FT%TZ)"
  for spec in "256 46336" "224 46144" "192 46272" "160 46240" "128 46336"; do
    set -- $spec
    HPL_NB=$1 HPL_N=$2 week5/scripts/hpl-run-2node.sh "$IMG" || true
  done
done
echo "SWEEP DONE $(date -u +%FT%TZ)"
