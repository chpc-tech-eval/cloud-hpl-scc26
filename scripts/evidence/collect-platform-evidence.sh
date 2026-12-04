#!/usr/bin/env bash
# collect-platform-evidence.sh — one read-only sweep of Weeks 1–5 acceptance
# evidence for the poster, with an automatic gate summary.
#
# RUN ON: WORKSTATION, from the repo root, with the WireGuard tunnel up.
#   scripts/evidence/collect-platform-evidence.sh
#
# Env (defaults match the ssh aliases already used by the team):
#   EDGE_SSH=edge  LB_SSH=lb  CP_SSH=cp
#   INVENTORY=infrastructure/ansible/inventories/private/hosts.yml
#   TF=1           also run a read-only `terraform plan` drift check (needs OS creds)
#   OPENSTACK=1    also query OpenStack (needs OS_CLOUD / RC sourced)
#
# Output: evidence/poster-final/<UTC timestamp>/  (NN-*.txt + SUMMARY.md)
# Everything passes through a redaction filter: public IPv4 addresses,
# WireGuard/base64 keys and secret-looking lines are replaced before writing.
# It changes nothing on any host (no restarts, no deletes, no applies).

set -uo pipefail

EDGE_SSH="${EDGE_SSH:-edge}"; LB_SSH="${LB_SSH:-lb}"; CP_SSH="${CP_SSH:-cp}"
INVENTORY="${INVENTORY:-infrastructure/ansible/inventories/private/hosts.yml}"
STAMP="$(date -u +%Y%m%dT%H%M%SZ)"
OUT="evidence/poster-final/${STAMP}"
mkdir -p "$OUT"
HERE="$(cd "$(dirname "$0")" && pwd)"

redact() { python3 "$HERE/redact.py"; }

# local section: sec <file> <command string>
sec() {
  local f="$1"; shift
  { echo "\$ $*"; bash -c "$*" 2>&1; echo "[exit $?]"; echo; } | redact >> "$OUT/$f"
}
# remote section: rsec <ssh-host> <file>  (commands on stdin, one per line)
rsec() {
  local host="$1" f="$2"
  { echo "# host: ${host}   captured: $(date -u +%FT%TZ)"
    { cat <<'PRE'
run() { echo "\$ $*"; bash -c "$*" 2>&1; echo "[exit $?]"; echo; }
PRE
      sed 's/^/run /'
    } | ssh -o BatchMode=yes -o ConnectTimeout=10 "$host" bash -s 2>&1 \
      || echo "!! could not reach ${host} over ssh"
  } | redact >> "$OUT/$f"
}
q() { printf '%q' "$1"; }  # quote a command line for `run` on the remote side

echo "==> writing to ${OUT}"

# ---------------------------------------------------------------- Git ------
sec 00-git.txt "git rev-parse HEAD"
sec 00-git.txt "git rev-parse --abbrev-ref HEAD"
sec 00-git.txt "git status --porcelain | wc -l"
sec 00-git.txt "git log -n 15 --oneline --decorate"
sec 00-git.txt "git remote -v | sed -E 's#//[^@/]+@#//#'"

# ---------------------------------------------------------------- Week 1 ---
sec 10-workstation-tools.txt "terraform version | head -n2"
sec 10-workstation-tools.txt "grep -A1 'provider \"registry.terraform.io' infrastructure/terraform/environment/.terraform.lock.hcl"
sec 10-workstation-tools.txt "ansible --version | head -n1"
if [[ "${OPENSTACK:-0}" == 1 ]]; then
  sec 11-openstack.txt "openstack server list -f value -c Name -c Status -c Flavor | sort"
  sec 11-openstack.txt "openstack floating ip list -f value -c 'Floating IP Address' | wc -l"
  sec 11-openstack.txt "openstack security group list -f value -c Name | sort"
  sec 11-openstack.txt "openstack router list -f value -c Name -c Status"
  sec 11-openstack.txt "openstack volume list -f value -c Name -c Size -c Status | sort"
  sec 11-openstack.txt "openstack quota show -f value -c cores -c ram -c instances -c volumes -c floating-ips"
fi
if [[ "${TF:-0}" == 1 ]]; then
  sec 12-terraform-drift.txt "terraform -chdir=infrastructure/terraform/environment plan -lock=false -input=false -no-color -detailed-exitcode | grep -E 'No changes|Plan:|Error' ; echo \"plan exit code (0=no drift, 2=changes): \${PIPESTATUS[0]}\""
fi
sec 13-ansible.txt "cd infrastructure/ansible && ansible-inventory -i ${INVENTORY#infrastructure/ansible/} --graph"
sec 13-ansible.txt "cd infrastructure/ansible && ansible all -i ${INVENTORY#infrastructure/ansible/} -m ping -o | sed -E 's/=>.*//'"

rsec "$EDGE_SSH" 14-edge.txt <<EOF
$(q "hostnamectl | grep -E 'Operating System|Kernel'")
$(q "ip -brief address | awk '{print \$1, \$2}'")
$(q "sudo -n wg show interfaces")
$(q "sudo -n wg show all latest-handshakes | awk '{printf \"peer %d last-handshake-epoch %s (age %ss)\\n\", NR, \$3, systime()-\$3}'")
$(q "sudo -n nft list tables")
$(q "systemctl list-units --type=service --state=running --no-pager | grep -Ei 'wg-quick|pihole|FTL|wazuh|suricata|chrony|nftables|filebeat' | awk '{print \$1, \$3, \$4}'")
$(q "systemctl --no-pager --type=service --state=failed | head -n 20")
$(q "chronyc tracking | head -n 4")
$(q "getent hosts k8s-cp-01 k8s-worker-01 k8s-worker-02 api-lb-01 | awk '{print \$2, \$1}'")
EOF

rsec "$LB_SSH" 15-api-lb.txt <<EOF
$(q "sudo -n haproxy -c -f /etc/haproxy/haproxy.cfg")
$(q "systemctl is-active haproxy")
$(q "sudo -n ss -lntp | grep ':6443'")
$(q "getenforce")
$(q "getsebool haproxy_connect_any")
EOF

# ---------------------------------------------------------------- Week 2 ---
rsec "$CP_SSH" 20-k8s-core.txt <<EOF
$(q "kubectl version 2>/dev/null | grep -i server")
$(q "kubectl get nodes -o custom-columns='NAME:.metadata.name,READY:.status.conditions[?(@.type==\"Ready\")].status,KUBELET:.status.nodeInfo.kubeletVersion,RUNTIME:.status.nodeInfo.containerRuntimeVersion,OS:.status.nodeInfo.osImage,KERNEL:.status.nodeInfo.kernelVersion,CPU:.status.allocatable.cpu,MEM:.status.allocatable.memory'")
$(q "kubectl config view --minify -o jsonpath='{.clusters[0].cluster.server}'; echo '   <- API endpoint used by kubectl (should be the HAProxy front end)'")
$(q "kubectl get --raw='/readyz?verbose' | tail -n 3")
$(q "curl -sk \"\$(kubectl config view --minify -o jsonpath='{.clusters[0].cluster.server}')/healthz\"; echo")
$(q "kubectl get pods -A --no-headers | awk '{print \$4}' | sort | uniq -c")
EOF
rsec "$CP_SSH" 21-cilium.txt <<EOF
$(q "cilium version 2>/dev/null | head -n 3")
$(q "cilium status 2>/dev/null | sed -n '1,25p'")
$(q "kubectl -n kube-system get ds cilium -o wide")
EOF
rsec "$CP_SSH" 22-argocd.txt <<EOF
$(q "kubectl -n argocd get applications -o custom-columns='APP:.metadata.name,SYNC:.status.sync.status,HEALTH:.status.health.status,REVISION:.status.sync.revision,TARGET:.spec.source.targetRevision,PATH:.spec.source.path'")
$(q "kubectl -n argocd get applications -o jsonpath='{range .items[*]}{.metadata.name}{\" repo=\"}{.spec.source.repoURL}{\"\\n\"}{end}' | sort -u")
$(q "kubectl -n argocd get pods")
EOF
rsec "$CP_SSH" 23-secrets-storage.txt <<EOF
$(q "kubectl -n kube-system get deploy sealed-secrets-controller")
$(q "kubectl get sealedsecrets -A --no-headers 2>/dev/null | awk '{print \$1\"/\"\$2}'")
$(q "kubectl get storageclass")
$(q "kubectl get pvc -A")
$(q "kubectl -n kube-system get pods | grep -i cinder")
EOF
rsec "$CP_SSH" 24-ingress-tls.txt <<EOF
$(q "kubectl get pods -A | grep -Ei 'traefik|cert-manager'")
$(q "kubectl get svc -A | grep -i traefik")
$(q "kubectl get ingress -A")
$(q "kubectl get certificate -A 2>/dev/null")
$(q "kubectl get clusterissuer 2>/dev/null")
EOF

# ---------------------------------------------------------------- Week 3 ---
PROM="/api/v1/namespaces/monitoring/services/http:monitoring-kube-prometheus-prometheus:9090/proxy/api/v1/query?query=up"
ssh -o BatchMode=yes "$CP_SSH" "kubectl get --raw '$PROM'" > "$OUT/.prom-up.json" 2>/dev/null
python3 - "$OUT/.prom-up.json" <<'PY' | redact >> "$OUT/30-prometheus.txt"
import json,sys,collections
try: d=json.load(open(sys.argv[1]))
except Exception as e: print("could not read Prometheus up query:",e); sys.exit()
r=d["data"]["result"]; ts=r[0]["value"][0] if r else None
import datetime
print("query: up   evaluated_at:", datetime.datetime.fromtimestamp(float(ts), datetime.timezone.utc).isoformat() if ts else "n/a")
up=[x for x in r if x["value"][1]=="1"]; down=[x for x in r if x["value"][1]!="1"]
print(f"targets: {len(r)}   up=1: {len(up)}   up=0: {len(down)}")
c=collections.Counter(x["metric"].get("job") for x in up)
print("\nup=1 by job:"); [print(f"  {j}: {n}") for j,n in sorted(c.items())]
print("\nup=0 targets:"); [print(f"  {x['metric'].get('job')}  {x['metric'].get('instance')}") for x in down]
PY
rm -f "$OUT/.prom-up.json"
rsec "$CP_SSH" 30-prometheus.txt <<EOF
$(q "kubectl -n monitoring get pods,pvc")
$(q "kubectl -n monitoring get configmap -l grafana_dashboard=1 --no-headers 2>/dev/null | awk '{print \"dashboard configmap:\", \$1}'")
EOF
rsec "$EDGE_SSH" 31-security-edge.txt <<EOF
$(q "systemctl is-active wazuh-manager suricata")
$(q "sudo -n /var/ossec/bin/agent_control -l")
$(q "sudo -n suricata -T -c /etc/suricata/suricata.yaml 2>&1 | tail -n 3")
$(q "suricata -V")
$(q "sudo -n grep -hE 'rules successfully loaded|signatures processed' /var/log/suricata/suricata.log | tail -n 2")
$(q "sudo -n tail -n 5000 /var/log/suricata/eve.json | grep -o '\"event_type\":\"[a-z_]*\"' | sort | uniq -c | sort -rn")
$(q "sudo -n tail -n 1 /var/log/suricata/eve.json | grep -o '\"timestamp\":\"[^\"]*\"'")
EOF
rsec "$CP_SSH" 32-wazuh-k8s.txt <<EOF
$(q "kubectl -n wazuh get pods,svc,pvc")
EOF
rsec "$CP_SSH" 33-student-platform.txt <<EOF
$(q "kubectl -n student-platform get pods -o wide")
$(q "kubectl -n student-platform get pods -o jsonpath='{range .items[*]}{.metadata.name}{\"  \"}{.spec.containers[*].image}{\"\\n\"}{end}'")
$(q "kubectl -n student-platform get svc,pvc,ingress")
$(q "for p in \$(kubectl -n student-platform get pods --no-headers | awk '\$3!=\"Running\"{print \$1}'); do echo \"--- \$p\"; kubectl -n student-platform describe pod \$p | sed -n '/Conditions:/,\$p'; done")
$(q "kubectl -n argocd get application student-platform -o jsonpath='{.status.health.message}{\"\\n\"}{.status.conditions}{\"\\n\"}' 2>/dev/null")
$(q "kubectl -n student-platform get secret -o custom-columns=NAME:.metadata.name,TYPE:.type | grep -i dockerconfig || echo 'no imagePullSecret in namespace'")
EOF

# ---------------------------------------------------------------- Week 4 ---
rsec "$CP_SSH" 40-acp-hermes.txt <<EOF
$(q "kubectl get ns | grep -Ei 'agent|acp|hermes' || echo 'no ACP/Hermes namespace found'")
$(q "kubectl -n agent-control-plane get all,pvc 2>&1 | head -n 40")
$(q "kubectl -n argocd get applications --no-headers | grep -Ei 'agent|acp|hermes' || echo 'no ACP Argo application'")
EOF

# ---------------------------------------------------------------- Week 5 ---
rsec "$CP_SSH" 50-hpl-cluster.txt <<EOF
$(q "kubectl -n hpl-bench get jobs,pods -o wide 2>&1")
EOF
{
  echo "# accepted/failed HPL runs captured under evidence/hpl/"
  for m in evidence/hpl/*/manifest.yaml; do
    [[ -f "$m" ]] || continue
    printf '%s  ' "$(basename "$(dirname "$m")")"
    grep -E '^  (N|NB|P|Q|gflops|residual_check):' "$m" | tr -s ' ' | paste -sd' ' -
  done
} > "$OUT/51-hpl-runs.txt" 2>/dev/null

# ---------------------------------------------------------------- gates ----
python3 "$HERE/summarize_gates.py" "$OUT" > "$OUT/SUMMARY.md"
( cd "$OUT" && sha256sum -- *.txt SUMMARY.md > checksums.sha256 )
echo "==> done. Review ${OUT}/SUMMARY.md, then commit the folder."
sed -n '1,200p' "$OUT/SUMMARY.md"
