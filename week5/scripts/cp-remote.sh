#!/usr/bin/env bash
# cp-remote.sh — run HPL sweeps ON k8s-cp-01 so a flaky workstation network
# cannot interrupt them. Benchmarks keep running if your laptop disconnects;
# you only reconnect to check progress and to fetch the evidence.
#
# RUN ON: WORKSTATION, from the repository root.
#
#   week5/scripts/cp-remote.sh start  <name> <sweep-file>   copy scripts + sweep, start it under nohup
#   week5/scripts/cp-remote.sh status <name>                last lines of its log + running HPL jobs
#   week5/scripts/cp-remote.sh stop   <name>                stop the sweep (current job finishes on its own TTL)
#   week5/scripts/cp-remote.sh fetch                        copy evidence + logs back into ./evidence/hpl
#
# <sweep-file> is a plain bash file of hpl-run*.sh calls, e.g. week5/sweeps/2node-nb.sh.
# It runs with CP_SSH=local, IMG, PULL_SECRET, JOB_GIT_COMMIT and GIT_DIRTY set from here.
#
# Env: CP_SSH=cp  REMOTE_DIR=hpl-work  IMG (required for start)  PULL_SECRET=ghcr-pull

set -euo pipefail
CP_SSH="${CP_SSH:-cp}"; REMOTE_DIR="${REMOTE_DIR:-hpl-work}"
SSH=(ssh -o BatchMode=yes -o ConnectTimeout=10 -o ServerAliveInterval=15 -o ServerAliveCountMax=3 "$CP_SSH")
cmd="${1:?usage: $0 start|status|stop|fetch ...}"
# pgrep/pkill pattern that cannot match the ssh command line that carries it ([x]yz trick)
pat() { printf 'bash sweeps/[%s]%s[.]sh' "${1:0:1}" "${1:1}"; }

case "$cmd" in
  start)
    name="${2:?name}"; sweep="${3:?sweep file}"
    IMG="${IMG:?export IMG=ghcr.io/...@sha256:...}"
    [[ "$IMG" =~ @sha256:[0-9a-f]{64}$ ]] || { echo "IMG must be pinned by digest" >&2; exit 2; }
    [[ "$name" =~ ^[A-Za-z0-9._-]+$ ]] || { echo "name: letters, digits, . _ - only" >&2; exit 2; }
    [[ -f "$sweep" ]] || { echo "no such sweep file: $sweep" >&2; exit 2; }
    commit="$(git rev-parse HEAD)"
    dirty="$( [[ -z "$(git status --porcelain -- . ':!evidence')" ]] && echo false || echo true )"
    "${SSH[@]}" "mkdir -p ~/${REMOTE_DIR}/week5/scripts ~/${REMOTE_DIR}/sweeps ~/${REMOTE_DIR}/evidence/hpl/logs"
    tar -cf - week5/scripts/hpl-run.sh week5/scripts/hpl-run-2node.sh \
      | "${SSH[@]}" "tar -xf - -C ~/${REMOTE_DIR}"
    "${SSH[@]}" "cat > ~/${REMOTE_DIR}/sweeps/${name}.sh" < "$sweep"
    "${SSH[@]}" "cd ~/${REMOTE_DIR} && chmod +x week5/scripts/*.sh && \
      nohup env CP_SSH=local IMG='${IMG}' PULL_SECRET='${PULL_SECRET:-ghcr-pull}' \
        JOB_GIT_COMMIT='${commit}' GIT_DIRTY='${dirty}' \
        bash sweeps/${name}.sh > evidence/hpl/logs/${name}.log 2>&1 < /dev/null & echo started pid \$!"
    echo "==> '${name}' running on ${CP_SSH} (commit ${commit:0:7}, dirty=${dirty}). Your laptop can disconnect now."
    echo "    check: $0 status ${name}      fetch results: $0 fetch"
    ;;
  status)
    name="${2:?name}"
    "${SSH[@]}" "tail -n 25 ~/${REMOTE_DIR}/evidence/hpl/logs/${name}.log; echo '--- jobs'; \
      kubectl -n hpl-bench get mpijob,jobs --no-headers 2>/dev/null | tail -n 5; \
      echo '--- accepted so far:' \$(grep -c 'ACCEPTED' ~/${REMOTE_DIR}/evidence/hpl/logs/${name}.log)  \
           ' rejected:' \$(grep -c 'NOT a valid' ~/${REMOTE_DIR}/evidence/hpl/logs/${name}.log); \
      pgrep -f '$(pat "$name")' >/dev/null && echo 'sweep: RUNNING' || echo 'sweep: FINISHED'"
    ;;
  stop)
    name="${2:?name}"
    "${SSH[@]}" "pkill -f '$(pat "$name")' && echo stopped || echo 'not running'"
    ;;
  fetch)
    mkdir -p evidence/hpl
    "${SSH[@]}" "tar -C ~/${REMOTE_DIR}/evidence/hpl -cf - ." | tar -xf - -C evidence/hpl
    echo "==> fetched into evidence/hpl/ :"; ls -1t evidence/hpl | head -n 15
    ;;
  *) echo "unknown command: $cmd" >&2; exit 2;;
esac
