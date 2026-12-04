#!/usr/bin/env python3
"""Build SUMMARY.md (week-by-week acceptance gates) from a collector folder.

Each automatic gate is PASS, CHECK (looked at but not clearly passing) or
MISSING (the evidence file/command produced nothing). Gates that cannot be
proven by a read-only snapshot (drills, persistence tests, browser login)
are listed separately as MANUAL with the evidence the team must attach.
"""
import pathlib
import re
import sys

d = pathlib.Path(sys.argv[1])
rows: list[tuple[str, str, str, str]] = []


def text(name: str) -> str:
    p = d / name
    return p.read_text(errors="replace") if p.exists() else ""


def gate(week: str, name: str, ok: bool | None, detail: str) -> None:
    status = "MISSING" if ok is None else ("PASS" if ok else "CHECK")
    rows.append((week, name, status, detail.replace("|", "/")))


def block(t: str, cmd_fragment: str) -> str:
    """Output of the first command whose `$ ...` line contains cmd_fragment."""
    m = re.search(r"^\$ [^\n]*" + re.escape(cmd_fragment) + r"[^\n]*\n(.*?)\n\[exit", t, re.S | re.M)
    return m.group(1) if m else ""


# ---------------- Git
g = text("00-git.txt")
head = re.search(r"\b[0-9a-f]{40}\b", g)
gate("—", "Git commit recorded", bool(head) if g else None, head.group(0) if head else "")
dirty = block(g, "status --porcelain").strip()
gate("—", "Working tree clean", dirty == "0" if dirty else None, f"{dirty or '?'} uncommitted paths")

# ---------------- Week 1
a = text("13-ansible.txt")
ok_hosts = len(re.findall(r"\| SUCCESS", a))
gate("W1", "Ansible reaches all 5 hosts", (ok_hosts == 5) if a else None, f"{ok_hosts}/5 SUCCESS")
tf = text("12-terraform-drift.txt")
if tf:
    gate("W1", "Terraform: no drift", "No changes" in tf, "second plan: " + ("No changes" if "No changes" in tf else "changes/err"))
e = text("14-edge.txt")
peers = re.findall(r"peer \d+ last-handshake-epoch (\d+) \(age (-?\d+)s\)", e)
recent = [int(age) for ep, age in peers if int(ep) > 0]
gate("W1", "WireGuard peer handshake", (len(recent) > 0) if e else None,
     f"{len(peers)} peer(s); youngest handshake {min(recent)}s ago" if recent else f"{len(peers)} peer(s), no handshake")
lb = text("15-api-lb.txt")
gate("W1", "HAProxy config valid + active",
     ("Configuration file is valid" in lb and "\nactive" in lb) if lb and "could not reach" not in lb else None,
     "SELinux " + (re.search(r"(Enforcing|Permissive|Disabled)", lb).group(1) if re.search(r"(Enforcing|Permissive|Disabled)", lb) else "?"))

# ---------------- Week 2
k = text("20-k8s-core.txt")
nodes = re.findall(r"^(k8s-\S+)\s+(True|False|Unknown)\s+(\S+)\s+(\S+)", k, re.M)
ready = [n for n in nodes if n[1] == "True"]
gate("W2", "Nodes Ready (1 CP + 2 workers)", (len(ready) == 3) if nodes else None,
     f"{len(ready)}/{len(nodes)} Ready; " + ", ".join(sorted({f'{n[2]} {n[3]}' for n in nodes})))
gate("W2", "API healthy through stable endpoint", ("\nok" in block(k, "/healthz") or block(k, "/healthz").strip() == "ok") if k else None,
     "server " + (re.search(r"https://\S+?(?=\s|$)", block(k, "config view")).group(0) if re.search(r"https://\S+", block(k, "config view")) else "?"))
c = text("21-cilium.txt")
cil_ok = bool(re.search(r"Cilium:\s+OK", c))
gate("W2", "Cilium healthy", cil_ok if c else None, "cilium status OK" if cil_ok else "see 21-cilium.txt (connectivity test = manual)")
ar = text("22-argocd.txt")
apps = re.findall(r"^(\S+)\s+(Synced|OutOfSync|Unknown)\s+(\S+)", ar, re.M)
bad = [f"{n}={s}/{h}" for n, s, h in apps if not (s == "Synced" and h == "Healthy")]
gate("W2", "Argo apps Synced+Healthy", (not bad) if apps else None, f"{len(apps)-len(bad)}/{len(apps)} ok; " + ("; ".join(bad) or "all ok"))
st = text("23-secrets-storage.txt")
gate("W2", "Sealed Secrets controller ready", bool(re.search(r"sealed-secrets-controller\s+1/1", st)) if st else None, "")
pvcs = re.findall(r"^\S+\s+\S+\s+(Bound|Pending|Lost)\s", st, re.M)
gate("W2", "PVCs Bound (Cinder CSI)", (pvcs and all(p == "Bound" for p in pvcs)) if st else None,
     f"{pvcs.count('Bound')}/{len(pvcs)} Bound")
tls = text("24-ingress-tls.txt")
certs = re.findall(r"^\S+\s+\S+\s+(True|False)\s", block(tls, "get certificate"), re.M)
gate("W2", "TLS certificates Ready", (bool(certs) and all(x == "True" for x in certs)) if tls else None,
     f"{certs.count('True')}/{len(certs)} Ready" if certs else "no Certificate objects found")

# ---------------- Week 3
p = text("30-prometheus.txt")
m = re.search(r"targets: (\d+)\s+up=1: (\d+)\s+up=0: (\d+)", p)
gate("W3", "Prometheus targets scraped", (m is not None and int(m.group(2)) > 0) if p else None,
     f"{m.group(2)}/{m.group(1)} up; {m.group(3)} down (control-plane/kube-proxy endpoints — document)" if m else "query failed")
dash = len(re.findall(r"dashboard configmap:", p))
gate("W3", "Git-managed Grafana dashboards", dash > 0 if p else None, f"{dash} dashboard ConfigMap(s) (label grafana_dashboard=1)")
s = text("31-security-edge.txt")
agents = re.findall(r"Name: (\S+?)(?:\.novalocal)?[ ,].*?(Active|Disconnected|Never connected|Pending)", s)
active = [x for x in agents if x[1] == "Active"]
gate("W3", "Wazuh manager + agents active",
     ("active" in block(s, "is-active") and len(active) >= 4) if s else None, f"{len(active)}/{len(agents)} agents Active")
gate("W3", "Suricata config valid", ("successfully loaded" in s) if s else None,
     (re.search(r"Suricata version \S+", s).group(0) if re.search(r"Suricata version \S+", s) else ""))
wz = text("32-wazuh-k8s.txt")
gate("W3", "Wazuh indexer/dashboard Running", (len(re.findall(r"pod/wazuh-\S+\s+1/1\s+Running", wz)) >= 2) if wz else None, "")
sp = text("33-student-platform.txt")
sp_pods = re.findall(r"^(\S+)\s+(\d+/\d+)\s+(\S+)", block(sp, "get pods -o wide"), re.M)
sp_bad = [f"{n} {st_}" for n, r_, st_ in sp_pods if n != "NAME" and st_ != "Running"]
gate("W3", "Student Platform pods Running", (not sp_bad) if sp_pods else None, "; ".join(sp_bad) or "all Running")

# ---------------- Week 4
ac = text("40-acp-hermes.txt")
gate("W4", "ACP/Hermes deployed", ("no ACP/Hermes namespace" not in ac) if ac else None,
     "not deployed — report as limitation" if "no ACP/Hermes namespace" in ac else "namespace present — check 40-acp-hermes.txt")

# ---------------- Week 5
h = text("51-hpl-runs.txt")
runs = [l for l in h.splitlines() if l and not l.startswith("#")]
passed = [l for l in runs if "residual_check: PASS" in l]
gate("W5", "≥1 residual-PASS HPL run captured", bool(passed) if h else None, f"{len(passed)}/{len(runs)} runs PASS")
exps = set()
for l in runs:
    mm = re.match(r"w5-([a-z0-9]+)-", l)
    if mm:
        exps.add(mm.group(1))
gate("W5", "≥2 controlled experiments", len(exps - {"baseline"}) >= 2 if runs else None, ", ".join(sorted(exps)) or "none")

# ---------------- render
out = ["# Poster evidence — acceptance gate summary", "",
       f"Snapshot folder: `{d.name}` (UTC). Generated automatically; review every CHECK/MISSING before using a claim on the poster.", "",
       "| Week | Gate | Status | Detail |", "|---|---|---|---|"]
out += [f"| {w} | {n} | **{s}** | {det} |" for w, n, s, det in rows]
out += ["", "## Manual gates (a snapshot cannot prove these — attach the evidence file)", "",
        "| Week | Gate | Evidence to attach |", "|---|---|---|",
        "| W1 | Second Ansible bootstrap run converges | recap line of the 2nd run (`changed=0` or explained) |",
        "| W1 | Public SSH removed after WireGuard proven | security-group rule list + `terraform plan` diff |",
        "| W2 | `cilium connectivity test` | final summary line (`✅ All N tests successful`) |",
        "| W2 | PVC write → pod replace → read | marker value before/after + timestamps |",
        "| W2 | GitOps drift/reconcile | PR link + Argo sync time for the change |",
        "| W3 | Fresh benign detection drill | `evidence/week3/detection-drill.md` (exists, 27 Oct) |",
        "| W3 | Student Platform browser login + DB survives pod delete | screenshots + record id |",
        "| W4 | ACP diagnostic end-to-end | task id, run status, Hermes logs (if deployed) |",
        "| W6 | Tear-down / rebuild | stage timings + list of manual interventions |"]
print("\n".join(out))
