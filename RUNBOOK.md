# Poster evidence kit — runbook

Copy this kit into the repo root (paths match the repo layout). Then work top to bottom.
Every step says where it runs.

```
week5/build/Dockerfile               HPL runner image (fixed)
week5/build/run_hpl.sh               entrypoint: HPL.dat from env, run, manifest
.github/workflows/week5-hpl.yml      build -> smoke test -> push (only if PASS)
week5/scripts/hpl-run.sh             submit one Job + capture all its evidence
scripts/evidence/collect-platform-evidence.sh   Weeks 1-5 sweep + SUMMARY.md
scripts/evidence/{redact.py,summarize_gates.py,make_poster_figures.py}
poster/EVIDENCE-MANIFEST.md          panel-by-panel: what we have / still need
```

## 0. Put the files in place (WORKSTATION)

```bash
cd ~/scc26/cloud-hpl-scc26
git switch week5/reproducible-hpl
unzip -o ~/Downloads/poster-evidence-kit.zip -d .        # or copy the files
git rm -q --ignore-unmatch week5/build/HPL.dat week5/k8s/hpl-baseline-job.yaml   # superseded
chmod +x week5/build/run_hpl.sh week5/scripts/hpl-run.sh scripts/evidence/*.sh scripts/evidence/*.py
```

## 1. Optional but fast: build and smoke-test locally first (WORKSTATION, needs Docker in WSL2)

```bash
docker build -f week5/build/Dockerfile -t hpl-runner:dev --progress=plain .
docker run --rm --shm-size=1g -e SMOKE=1 hpl-runner:dev      # must end with residual_check: PASS
```
About a minute per try instead of a push per try. If it fails, the error is right there in the output.

## 2. Push → CI (WORKSTATION, then GitHub)

```bash
git add week5 .github/workflows/week5-hpl.yml scripts/evidence poster/EVIDENCE-MANIFEST.md RUNBOOK.md
git commit -m "week5: reproducible HPL runner, CI smoke gate, evidence tooling"
git push
```
On GitHub → Actions → the new `week5-hpl-runner` run.
- **Green:** the run Summary shows `image …/hpl-runner@sha256:…`. Copy that full reference. Screenshot it (S5).
- **Red:** click **build-and-publish** (left side) → expand the red step (`Build (local)` or `Smoke test`) → copy ~30 lines above the error. That log, not the summary page, is what to paste back.

## 3. Make sure the cluster can pull from GHCR (the student-platform pod is likely stuck on the same thing)

Check: GitHub → org `chpc-tech-eval` → Packages → `cloud-hpl-scc26/hpl-runner` → Package settings → visibility.
- If you are allowed: make the package **public** (the image contains no credentials by design). Simplest.
- Otherwise: create a read-only `read:packages` token, build a `kubernetes.io/dockerconfigjson` Secret in your private dir, `kubeseal` it on the workstation, commit the SealedSecret, and pass `PULL_SECRET=<name>` to `hpl-run.sh`.

## 4. Pick the node and confirm headroom (k8s-cp-01)

```bash
ssh cp "kubectl describe node k8s-worker-01.novalocal | sed -n '/Allocated resources/,/Events/p'"
ssh cp "kubectl describe node k8s-worker-02.novalocal | sed -n '/Allocated resources/,/Events/p'"
```
Pick the worker with more free CPU and memory and use it for **every** run (`NODE=`). A 6-CPU run needs about 6 CPU free on that node.

## 5. Run the experiments (WORKSTATION; kubectl executes on k8s-cp-01)

```bash
IMG=ghcr.io/chpc-tech-eval/cloud-hpl-scc26/hpl-runner@sha256:<from step 2>
export NODE=k8s-worker-0X.novalocal MEM=8Gi

# E0 baseline: 3 repeats (N=28000 uses ~73% of 8Gi; a few minutes each)
for i in 1 2 3; do EXPERIMENT=baseline HPL_N=28000 HPL_NB=192 HPL_P=2 HPL_Q=2 CPU=4 week5/scripts/hpl-run.sh "$IMG"; done

# E1 block size: NB varies; N, grid, CPU fixed
for nb in 64 128 192 256; do for i in 1 2 3; do
  EXPERIMENT=nb HPL_N=20000 HPL_NB=$nb HPL_P=2 HPL_Q=2 CPU=4 week5/scripts/hpl-run.sh "$IMG"; done; done

# E2 CPU allocation: one rank per CPU; N, NB fixed
for spec in "2 1 2" "4 2 2" "6 2 3"; do set -- $spec; for i in 1 2 3; do
  EXPERIMENT=cpu HPL_N=20000 HPL_NB=192 HPL_P=$2 HPL_Q=$3 CPU=$1 week5/scripts/hpl-run.sh "$IMG"; done; done
```
Start with **one** baseline run. If it says `ACCEPTED run (residual PASS)`, run the rest.
Each run writes `evidence/hpl/<run-id>/` (Job as submitted, placement, logs, manifest, Prometheus window, checksums).
A FAIL run is kept automatically as engineering evidence. Take screenshot S2 (Grafana) during one baseline run.

### Tuning HPL.dat

There is no HPL.dat in the repo. `run_hpl.sh` writes it inside the pod for each run, from env vars passed to `hpl-run.sh`, and saves the exact file as `evidence/hpl/<run-id>/HPL.dat` (its sha256 is in the manifest):

| HPL.dat line | env var | default |
|---|---|---|
| Ns / NBs / Ps / Qs | `HPL_N` `HPL_NB` `HPL_P` `HPL_Q` | required |
| PMAP | `HPL_PMAP` | 0 (row-major) |
| PFACTs / RFACTs | `HPL_PFACT` `HPL_RFACT` | 2 / 2 (right) |
| NBMINs / NDIVs | `HPL_NBMIN` `HPL_NDIV` | 4 / 2 |
| BCASTs | `HPL_BCAST` | 1 (1rM) |
| DEPTHs | `HPL_DEPTH` | 1 |
| SWAP | `HPL_SWAP` | 2 (mix) |

Example: `HPL_BCAST=3 HPL_DEPTH=0 EXPERIMENT=bcast ... week5/scripts/hpl-run.sh "$IMG"`. Same image digest, no rebuild.

## 6. Sweep Weeks 1–5 (WORKSTATION, VPN up)

```bash
scripts/evidence/collect-platform-evidence.sh                 # add TF=1 OPENSTACK=1 if credentials are loaded
```
Read `evidence/poster-final/<stamp>/SUMMARY.md`. Every CHECK or MISSING row is either fixed, or it becomes a line in Panel 7.

## 7. Figures and table (WORKSTATION)

```bash
sudo apt install -y python3-yaml python3-matplotlib   # once
python3 scripts/evidence/make_poster_figures.py --rpeak-per-core <your estimate>
```
Get the Rpeak estimate from `cpu_model` / `cpu_flags` in any manifest (see `poster/EVIDENCE-MANIFEST.md`). If you'd rather not install anything, zip `evidence/` and send it to Claude.

## 8. Commit the evidence

```bash
git status            # review: no public IPs, no tokens (redaction is automatic but not a substitute for reading)
git add evidence poster/figures
git commit -m "evidence: week5 HPL runs + platform sweep for poster"
git push
```

## Two-node HPL (MPI Operator)

**What changed:** the image now also contains an unprivileged sshd (uid 1000, port 2222, no keys baked in), and `run-hpl` has a rank mode. CI runs a **two-container smoke test** (two "workers" running sshd, a "launcher" with a hostfile), the same way the MPI Operator runs it, before publishing. One image digest serves single-node and two-node runs.

### A. Build the new image (WORKSTATION → GitHub)
Push. CI must show both smoke rows `residual_check: PASS` (the second one with `node_count: 2`). Use the **new digest** for everything from here on: single-node and two-node.

### B. Install the operator through Argo (GitOps)
```bash
# where does the root app look for child Applications? which repos may the project use?
ssh cp "kubectl -n argocd get application root -o jsonpath='{.spec.source.repoURL} {.spec.source.targetRevision} {.spec.source.path}{\"\n\"}'"
ssh cp "kubectl -n argocd get appproject default -o jsonpath='{.spec.sourceRepos}{\"\n\"}'"
```
Copy `week5/k8s/mpi-operator-app.yaml` into that path. `sourceRepos` must allow `https://github.com/kubeflow/mpi-operator.git` (or `*`). Root tracks `dev`, so open a PR from `week5/reproducible-hpl` into `dev` and merge it. Then verify:
```bash
ssh cp "kubectl -n argocd get application mpi-operator; kubectl -n mpi-operator get deploy; kubectl get crd mpijobs.kubeflow.org"
```

### C. Run (WORKSTATION)
```bash
export IMG=ghcr.io/chpc-tech-eval/cloud-hpl-scc26/hpl-runner@sha256:<new digest>
PULL_SECRET=ghcr-pull HPL_N=46272 HPL_NB=192 HPL_P=3 HPL_Q=4 CPU_PER_WORKER=6 MEM_PER_WORKER=10Gi \
  week5/scripts/hpl-run-2node.sh "$IMG"
```
Sizing: 2 workers × (6 CPU, 10Gi). N=46,272 puts ≈ 79% of each worker pod's memory into the matrix (≈ 8 GiB per worker). One MPI rank per CPU → 12 ranks, P×Q = 3×4. The worker pods are forced onto different nodes. The MPIJob is deleted after capture, which frees the CPUs. Evidence goes to `evidence/hpl/w5-2node-…/` (mpijob.yaml, placement, per-node files, HPL.dat, manifest, Prometheus incl. network bytes).

Figures: `make_poster_figures.py` draws `fig_scaling_nodes` (1 node × 2/4/6 cores vs 2 nodes × 12 cores) once a two-node run exists.

## Running on k8s-cp-01 (flaky workstation network)

Long sweeps run **on k8s-cp-01** under `nohup`, so a laptop disconnect cannot interrupt a benchmark. kubectl stays on cp, which follows the course rule. The workstation only starts the sweep, checks on it and fetches the evidence.

```bash
export IMG=ghcr.io/chpc-tech-eval/cloud-hpl-scc26/hpl-runner@sha256:<digest>
week5/scripts/cp-remote.sh start 2node-nb week5/sweeps/2node-nb.sh   # copies scripts + sweep, starts it
week5/scripts/cp-remote.sh status 2node-nb                           # any time; safe to repeat
week5/scripts/cp-remote.sh fetch                                     # copy evidence/hpl back (repeatable)
week5/scripts/cp-remote.sh stop 2node-nb                             # only if you must abort
```
The Git commit and dirty state are taken from the workstation at `start` and recorded in every run's `capture.yaml`. A sweep file is plain bash: see `week5/sweeps/2node-nb.sh`.
