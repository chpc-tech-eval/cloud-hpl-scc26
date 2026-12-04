# Week 5 — Reproducible Kubernetes HPL: results

All numbers below come from run folders under `evidence/hpl/` (each has `manifest.yaml`,
`HPL.dat`, `hpl.log`, `capture.yaml`, the submitted Job/MPIJob, placement, Prometheus
series and `checksums.sha256`). Figures and the full table are generated from that evidence
by `scripts/evidence/make_poster_figures.py` into `poster/figures/`.

## Headline

| Claim | Value | Run | Configuration |
|---|---|---|---|
| **Rmax (best run)** | **659.0 GFLOP/s** (71.5 % of Rpeak) | `w5-2nodenb-n46144-nb224-p3q4-w2x6-20261204T083003Z` | 2 nodes, 12 ranks (3×4), N = 46,144, NB = 224 |
| **Best efficiency** | **85.3 %** of Rpeak (261.9 GFLOP/s) | `w5-baseline-n28000-nb192-p2q2-c4-20261204T070049Z` | 1 node, 4 ranks (2×2), N = 28,000, NB = 192 |

The two rows are different configurations. Moving to two nodes gives **2.5× the
throughput**, and efficiency drops by about 14 percentage points.

## Platform and software

| Item | Value | Source |
|---|---|---|
| Workers used | 2 × `k8s-worker-0{1,2}`: KVM VM, 8 vCPU (8 sockets × 1 core × 1 thread), `Intel Xeon Processor (Cascadelake)`, family 6 model 85, `cpu MHz 2394`, AVX-512 + FMA, 15,735 MiB RAM | `evidence/hpl/worker-specs.txt` |
| Kubernetes | v1.36.4, containerd 2.4.2, Rocky Linux 9.5 | `evidence/poster-final/*/20-k8s-core.txt` |
| Two-node launcher | Kubeflow MPI Operator v0.8.2 (Argo `gitops/applications/mpi-operator.yaml`) | Argo app `mpi-operator` Synced/Healthy |
| HPL | 2.3, tarball sha256 `32c5c17d…a612830` verified at build | `evidence/ci/run14-f973f14/build-info.txt` |
| BLAS / MPI / compiler | `openblas-serial-0.3.29-1.el9` (1 thread per rank), `openmpi-4.1.1-7.el9`, GCC 11.5.0 | same |
| Base image | `rockylinux@sha256:03303863808e9cd79f0c58c833db3e5f9cde9f2abe16804a267b05dc54af86e4` | same |
| Runner image (2-node runs) | `ghcr.io/chpc-tech-eval/cloud-hpl-scc26/hpl-runner@sha256:d91fe12e51a2018d9244f3a2a1b6223b9b8582103695d09e8bd66e40a43a259f` (CI run #14, commit `f973f14`) | `capture.yaml: image_digest_verified: true` |

## Theoretical peak (Rpeak) model, which is an assumption

`Rpeak = ranks × 2.4 GHz × 32 FLOP/cycle = ranks × 76.8 GFLOP/s`

- **2.4 GHz** is the nominal clock the VM reports (`cpu MHz 2394`). The exact host SKU is hidden by KVM.
- **32 double-precision FLOP/cycle** assumes AVX-512 with two FMA units. This is supported by our own
  measurement: 261.9 GFLOP/s ÷ 4 cores = 65.5 GFLOP/s per core, which is impossible with one FMA unit
  (16 FLOP/cycle) at any realistic clock.
- **Caveats:** the AVX-512 clock can be lower than nominal and turbo higher; the VM cannot show
  whether a vCPU is a full physical core or a hyperthread; noisy neighbours are possible (steal
  was 0.00 in every run). Efficiencies below are relative to this model, not to a measured peak.

| Scope | Ranks | Rpeak |
|---|---|---|
| 1-node baseline | 4 | 307.2 GFLOP/s |
| 2-node runs | 12 | 921.6 GFLOP/s |
| Both workers fully (not run) | 16 | 1,228.8 GFLOP/s |

## Problem size, grid and block size

- **N**: 80 % of the memory available to the HPL pods, `N = √(0.1 × M)` with M = total pod memory
  limit in bytes, rounded down to a multiple of NB. The pods' memory is used, not the nodes' RAM: worker-01
  had only ~11.0 GiB available, so 80 % of physical RAM (N ≈ 57,445) would risk OOM.
  2 pods × 10 GiB gives N ≈ 46,341 (46,144–46,336 depending on NB). The 1-node baseline used one 8 GiB pod with N = 28,000 (73 %).
- **P × Q**: as square as possible with Q ≥ P: 2×2 for 4 ranks, 3×4 for 12 ranks.
- **One MPI rank per CPU**, `requests == limits` (Guaranteed QoS). 2-node workers were forced onto
  different nodes (pod anti-affinity) and never shared a node.

## Results (all residual PASS)

| Run (UTC) | Nodes | Ranks | N | NB | P×Q | Time (s) | GFLOP/s | % Rpeak | Image |
|---|---|---|---|---|---|---|---|---|---|
| 064243Z | 1 | 4 | 28,000 | 192 | 2×2 | 56.44 | 259.31 | 84.4 | `c18b4bae…` |
| 070049Z | 1 | 4 | 28,000 | 192 | 2×2 | 55.88 | 261.92 | 85.3 | `b98dc81e…` |
| 074234Z | 2 | 12 | 46,272 | 192 | 3×4 | 108.41 | 609.28 | 66.1 | `d91fe12e…` |
| 081709Z | 2 | 12 | 46,336 | 128 | 3×4 | 106.59 | 622.28 | 67.5 | `d91fe12e…` |
| 081348Z | 2 | 12 | 46,240 | 160 | 3×4 | 103.96 | 634.04 | 68.8 | `d91fe12e…` |
| 081034Z | 2 | 12 | 46,144 | 224 | 3×4 | 101.69 | 644.15 | 69.9 | `d91fe12e…` |
| **083003Z** | 2 | 12 | 46,144 | **224** | 3×4 | **99.40** | **659.01** | **71.5** | `d91fe12e…` |
| 075205Z | 2 | 12 | 46,336 | 256 | 3×4 | 108.16 | 613.25 | 66.5 | `d91fe12e…` |
| 082713Z | 2 | 12 | 46,336 | 256 | 3×4 | 106.46 | 623.02 | 67.6 | `d91fe12e…` |

Residuals (`||Ax-b||` scaled) were 1.4e-03 to 1.9e-03, against the pass threshold of 16.0.

## Telemetry (Prometheus, 15 s step, run window ±60 s)

| Run | Pod CPU max (cores) | CPU throttled max | Memory max | Steal | MPI receive per pod (max) |
|---|---|---|---|---|---|
| 1-node 070049Z | 3.94 of 4 | 6 % | 6.50 GiB of 8 | 0.00 | n/a (all ranks in one pod) |
| 2-node 074234Z | 11.79 of 12 | 7 % | 17.36 GiB of 20 | 0.00 | 117 / 120 MB/s |
| 2-node 081034Z | 11.78 of 12 | 4 % | 17.35 GiB of 20 | 0.00 | 113 / 135 MB/s |
| 2-node 083003Z | 11.77 of 12 | 8 % | 17.35 GiB of 20 | 0.00 | 122 / 123 MB/s |

## Analysis: measured vs theoretical

1. **One node gets close to the model peak (84–85 %).** All ranks share memory inside one pod,
   so communication is cheap; the remaining ~15 % is the usual HPL overhead (panel factorisation,
   pivoting, start-up) plus our nominal-clock assumption.
2. **Two nodes: more throughput, lower efficiency (66–72 %).** Throughput per core falls from
   65.5 to 54.9 GFLOP/s (best runs). Each worker pod received roughly **1 Gbit/s of MPI traffic**
   (113–135 MB/s) over the pod network (Cilium VXLAN between the VMs) during the runs, which
   shared memory avoids on one node. We did not measure the link's capacity (no iperf3), so we
   attribute the loss to inter-node communication but do not claim a specific bandwidth ceiling.
3. **CPU "busy" ≠ useful work.** The 2-node pods were at ~11.8 of 12 cores throughout, yet
   efficiency fell. Open MPI ranks busy-poll while waiting for messages, so CPU utilisation hides
   communication time; only GFLOP/s against Rpeak reveals it.
4. **Block size matters by ~8 %.** NB = 224 was best in both of its runs (644.2, 659.0). Even its
   lower run beats every other NB. Repeat-to-repeat spread was 1.6 % (NB 256) and 2.3 % (NB 224),
   smaller than the NB effect. NB = 192, our starting value, was the worst (609.3).
5. **A Kubernetes CPU limit is a time budget, not dedicated cores.** The 4-CPU pod could run on all
   8 vCPUs (`Cpus_allowed_list 0-7`) but CFS capped it at 4 cores' worth (`cpu.max 400000 100000`);
   throttling stayed ≤ 8 %.

## Deviations and limitations (report honestly)

- **Small sample:** 1–2 runs per configuration. The planned 6-core 1-node runs (for a like-for-like
  1-node vs 2-node comparison) and the remaining repeats were dropped for time. The 1-node vs
  2-node comparison therefore differs in ranks (4 vs 12) and N (28,000 vs 46,144).
- **Three image builds.** The two 1-node baselines used earlier digests (`c18b4bae…`, `b98dc81e…`);
  all 2-node runs used `d91fe12e…`. HPL, OpenBLAS, Open MPI and GCC versions are identical in all
  three (`evidence/ci/*/build-info.txt`); the builds differ only in the run script and the added
  unprivileged sshd.
- **`job_git_dirty: true`** on most runs: untracked/uncommitted files in the working tree at submit
  time. The scripts used were committed (`job_git_commit` in `capture.yaml`).
- **Incomplete runs kept as engineering evidence, excluded from results:**
  `w5-baseline-…T063423Z` (image pull 401 before the GHCR pull secret existed) and
  `w5-2nodenb-…nb192…T083252Z` (stopped mid-run when the sweep was ended).
- **Cluster-wide component added:** Kubeflow MPI Operator v0.8.2 (CRD + controller; its ClusterRole
  can create `pods/exec`). Added only for two-node HPL; to be reviewed in Week 7.
- **Virtualised, shared hardware;** Rpeak is a model; only 12 of 16 worker vCPUs used (headroom for
  system pods).

## How to reproduce

```bash
# image: CI builds, smoke-tests (1 and 2 containers) and publishes; pin by digest
export IMG=ghcr.io/chpc-tech-eval/cloud-hpl-scc26/hpl-runner@sha256:d91fe12e51a2018d9244f3a2a1b6223b9b8582103695d09e8bd66e40a43a259f
# best 2-node configuration (runs on k8s-cp-01 so a flaky workstation link cannot interrupt it)
cat > /tmp/rmax.sh <<'EOF'
EXPERIMENT=2nodenb HPL_N=46144 HPL_NB=224 HPL_P=3 HPL_Q=4 CPU_PER_WORKER=6 MEM_PER_WORKER=10Gi \
  week5/scripts/hpl-run-2node.sh "$IMG"
EOF
week5/scripts/cp-remote.sh start rmax /tmp/rmax.sh
week5/scripts/cp-remote.sh status rmax      # until FINISHED
week5/scripts/cp-remote.sh fetch
# 1-node baseline
PULL_SECRET=ghcr-pull NODE=k8s-worker-01.novalocal EXPERIMENT=baseline HPL_N=28000 HPL_NB=192 HPL_P=2 HPL_Q=2 CPU=4 MEM=8Gi \
  week5/scripts/hpl-run.sh "$IMG"
# figures + table from evidence
python3 scripts/evidence/make_poster_figures.py --rpeak-per-core 76.8 \
  --telemetry-run w5-2nodenb-n46144-nb224-p3q4-w2x6-20261204T083003Z
```

Prerequisites: sealed pull secret `week5/k8s/ghcr-pull-sealed.yaml` applied in `hpl-bench`;
MPI Operator synced by Argo. See `RUNBOOK.md`.

## Week-5 exit gate

| Gate | Status |
|---|---|
| ≥ 1 residual-PASS single-node baseline | ✅ 2 runs (259.3, 261.9) |
| Small controlled parameter/resource study | ✅ NB sweep (5 values, 7 runs) + 1-node vs 2-node |
| Every plotted result traces to an immutable image + run manifest | ✅ digest verified per run (`capture.yaml`) |
| Prometheus evidence covers the benchmark windows | ✅ `prom_*.json` per run |
