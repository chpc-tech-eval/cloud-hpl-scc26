#!/usr/bin/env python3
"""Generate poster figures and tables ONLY from captured HPL evidence.

Reads   evidence/hpl/<run-id>/{manifest.yaml,capture.yaml,prom_*.json}
Writes  poster/figures/
          results.csv                 every run (FAIL runs kept, flagged)
          results_table.md            accepted runs, poster-ready
          fig_gflops_<experiment>.{svg,pdf,png}
          fig_telemetry_<run-id>.{svg,pdf,png}

Usage:
  python3 scripts/evidence/make_poster_figures.py \
      [--rpeak-per-core GFLOPS] [--telemetry-run RUN_ID] [--evidence evidence/hpl] [--out poster/figures]

--rpeak-per-core is YOUR documented estimate (e.g. GHz x FLOPs/cycle). It is
written into every output that uses it; omit it and no efficiency is shown.
Needs: python3-yaml, python3-matplotlib   (apt install python3-yaml python3-matplotlib)
"""
import argparse
import csv
import json
import pathlib
import statistics
import sys

try:
    import yaml
    import matplotlib
    matplotlib.use("Agg")
    import matplotlib.pyplot as plt
except ImportError as e:  # pragma: no cover
    sys.exit(f"missing dependency: {e}. Install python3-yaml and python3-matplotlib.")

# Print-first, light palette (reference palette slot 1 + neutral inks).
SERIES = "#257de0"
INK, INK2, GRID, SURFACE = "#191919", "#666666", "#e6e6e6", "#ffffff"
SHADE = "#257de0"

plt.rcParams.update({
    "font.size": 15, "axes.titlesize": 17, "axes.labelsize": 15,
    "xtick.labelsize": 13, "ytick.labelsize": 13,
    "axes.edgecolor": GRID, "axes.labelcolor": INK, "xtick.color": INK2, "ytick.color": INK2,
    "text.color": INK, "axes.spines.top": False, "axes.spines.right": False,
    "axes.grid": True, "grid.color": GRID, "grid.linewidth": 0.8, "axes.axisbelow": True,
    "figure.facecolor": SURFACE, "axes.facecolor": SURFACE, "svg.fonttype": "none",
})


def load_runs(root: pathlib.Path) -> list[dict]:
    runs = []
    for m in sorted(root.glob("*/manifest.yaml")):
        man = yaml.safe_load(m.read_text()) or {}
        cap_p = m.parent / "capture.yaml"
        cap = yaml.safe_load(cap_p.read_text()) if cap_p.exists() else {}
        ex, hpl, res = man.get("execution", {}), man.get("hpl", {}), man.get("result", {})
        runs.append({
            "dir": m.parent, "run_id": man.get("run_id", m.parent.name),
            "experiment": man.get("experiment", "unspecified"),
            "N": hpl.get("N"), "NB": hpl.get("NB"), "P": hpl.get("P"), "Q": hpl.get("Q"),
            "ranks": ex.get("mpi_ranks"), "nodes": ex.get("node_count", 1), "cpu_limit": ex.get("cpu_limit"), "memory_limit": ex.get("memory_limit"),
            "node": ex.get("node_name"), "time_s": res.get("time_seconds"), "gflops": res.get("gflops"),
            "residual": res.get("residual"), "residual_check": res.get("residual_check"),
            "status": res.get("status"), "image_digest": man.get("image_digest"),
            "git_commit": man.get("git_commit"), "window": man.get("telemetry", {}).get("prometheus_window"),
            "digest_verified": cap.get("image_digest_verified"), "blas": man.get("software", {}).get("blas"),
            "mpi": man.get("software", {}).get("mpi"), "cpu_model": ex.get("cpu_model"),
        })
    return runs


def varied_param(rs: list[dict]) -> str:
    # CPU first: a CPU study changes P×Q too, and the CPU is the controlled variable.
    for key, label in (("cpu_limit", "CPU"), ("NB", "NB"), ("N", "N"), ("grid", "P×Q")):
        vals = {f"{r['P']}x{r['Q']}" if key == "grid" else r[key] for r in rs}
        if len(vals) > 1:
            return key
    return "NB"


def cpu_cores(v) -> float:
    v = str(v)
    return float(v[:-1]) / 1000 if v.endswith("m") else float(v)


def config_label(r: dict, key: str) -> str:
    return {"NB": f"NB={r['NB']}", "N": f"N={r['N']:,}", "grid": f"{r['P']}×{r['Q']}",
            "cpu_limit": f"{cpu_cores(r['cpu_limit']):g} CPU ({r['P']}×{r['Q']})"}[key]


def sort_key(r: dict, key: str):
    if key == "cpu_limit":
        return float(str(r["cpu_limit"]).rstrip("m") or 0)
    if key == "grid":
        return (r["P"] * r["Q"], r["P"])
    return r[key]


EXP_NAMES = {"2nodenb": "two nodes", "2node": "two nodes", "baseline": "one node",
             "nb": "one node", "cpu": "one node", "scaling": "one vs two nodes"}


def save(fig, out: pathlib.Path, stem: str) -> None:
    for ext in ("svg", "pdf", "png"):
        fig.savefig(out / f"{stem}.{ext}", dpi=300, bbox_inches="tight")
    plt.close(fig)


def fig_gflops(exp: str, rs: list[dict], out: pathlib.Path, rpeak_core: float | None) -> None:
    key = varied_param(rs)
    groups: dict[str, list[dict]] = {}
    for r in sorted(rs, key=lambda r: sort_key(r, key)):
        groups.setdefault(config_label(r, key), []).append(r)
    labels = list(groups)
    meds = [statistics.median(x["gflops"] for x in g) for g in groups.values()]
    fig, ax = plt.subplots(figsize=(10, 5.6))
    xs = range(len(labels))
    ax.bar(xs, meds, width=0.45, color=SERIES, zorder=2)
    for i, g in enumerate(groups.values()):
        vals = [x["gflops"] for x in g]
        if len(vals) > 1:
            ax.vlines(i, min(vals), max(vals), color=INK, linewidth=2, zorder=3)
        ax.scatter([i] * len(vals), vals, s=36, color=INK, edgecolor=SURFACE, linewidth=1.5, zorder=4)
        ax.annotate(f"{meds[i]:.1f}", (i, max(vals)), xytext=(0, 8), textcoords="offset points",
                    ha="center", va="bottom", fontsize=14, color=INK)
    fixed = rs[0]
    ns = sorted({r["N"] for r in rs})
    n_txt = f"N={ns[0]:,}" if len(ns) == 1 else f"N={ns[0]:,}–{ns[-1]:,} (80% memory rule, multiple of NB)"
    nodes_txt = f"{fixed['nodes']} nodes, " if (fixed.get("nodes") or 1) > 1 else ""
    const = {"NB": f"{nodes_txt}{n_txt}, P×Q={fixed['P']}×{fixed['Q']}, {cpu_cores(fixed['cpu_limit']):g} cores",
             "N": f"NB={fixed['NB']}, P×Q={fixed['P']}×{fixed['Q']}, CPU={fixed['cpu_limit']}",
             "grid": f"N={fixed['N']:,}, NB={fixed['NB']}, CPU={fixed['cpu_limit']}",
             "cpu_limit": f"N={fixed['N']:,}, NB={fixed['NB']}, one MPI rank per CPU"}[key]
    ax.set_xticks(list(xs), labels)
    ax.set_ylabel("GFLOP/s (higher is better)")
    ax.set_ylim(0, max(max(x["gflops"] for x in rs) * 1.18, 1))
    n_runs = sum(len(g) for g in groups.values())
    what = {"NB": "block size NB", "N": "problem size N", "grid": "process grid", "cpu_limit": "CPU allocation"}[key]
    ax.set_title(f"HPL throughput vs {what}"
                 f"  ·  {EXP_NAMES.get(exp, exp)}", loc="left")
    note = f"Bars: median of residual-PASS runs; dots: individual runs (n={n_runs}). Held constant: {const}."
    if rpeak_core:
        effs = [m / (g[0]["ranks"] * rpeak_core) * 100 for m, g in zip(meds, groups.values())]
        note += f" Efficiency vs assumed Rpeak ({rpeak_core:g} GFLOP/s/core): " + \
                ", ".join(f"{l} {e:.0f}%" for l, e in zip(labels, effs)) + "."
    fig.text(0.0, -0.04, note, ha="left", va="top", fontsize=11, color=INK2, wrap=True)
    save(fig, out, f"fig_gflops_{exp}")


def fig_scaling(rs: list[dict], out: pathlib.Path, rpeak_core: float | None) -> None:
    """Throughput vs cores, one node and two nodes on one chart (single series)."""
    groups: dict[tuple, list[dict]] = {}
    for r in rs:
        groups.setdefault((r["nodes"], r["ranks"]), []).append(r)
    keys = sorted(groups)
    labels = [f"{n} node{'s' if n > 1 else ''}\n{c} cores" for n, c in keys]
    meds = [statistics.median(x["gflops"] for x in groups[k]) for k in keys]
    fig, ax = plt.subplots(figsize=(10, 5.6))
    xs = range(len(keys))
    ax.bar(xs, meds, width=0.45, color=SERIES, zorder=2)
    for i, k in enumerate(keys):
        vals = [x["gflops"] for x in groups[k]]
        if len(vals) > 1:
            ax.vlines(i, min(vals), max(vals), color=INK, linewidth=2, zorder=3)
        ax.scatter([i] * len(vals), vals, s=36, color=INK, edgecolor=SURFACE, linewidth=1.5, zorder=4)
        ax.annotate(f"{meds[i]:.0f}", (i, max(vals)), xytext=(0, 8), textcoords="offset points",
                    ha="center", va="bottom", fontsize=14, color=INK)
    ax.set_xticks(list(xs), labels)
    ax.set_ylabel("GFLOP/s (higher is better)")
    ax.set_ylim(0, max(max(x["gflops"] for x in rs) * 1.18, 1))
    ax.set_title("HPL throughput vs cores: one node and two nodes", loc="left")
    ns = sorted({f"{x['N']:,}" for x in rs})
    two_nb = sorted({r["NB"] for r in rs if (r["nodes"] or 1) > 1})
    note = (f"Bars: median of residual-PASS runs; dots: individual runs (n={len(rs)}). One MPI rank per core. "
            + (f"Two-node bar uses the best block size from the NB sweep (NB={two_nb[0]}). " if len(two_nb) == 1 else "")
            + 
            f"Problem sizes used: N = {', '.join(ns)} (larger N on two nodes uses the extra memory).")
    if rpeak_core:
        effs = [m / (k[1] * rpeak_core) * 100 for m, k in zip(meds, keys)]
        note += f" Efficiency vs assumed Rpeak ({rpeak_core:g} GFLOP/s/core): " + \
                ", ".join(f"{l.replace(chr(10), ' ')} {e:.0f}%" for l, e in zip(labels, effs)) + "."
    fig.text(0.0, -0.06, note, ha="left", va="top", fontsize=11, color=INK2, wrap=True)
    save(fig, out, "fig_scaling_nodes")


def prom_series(path: pathlib.Path):
    if not path.exists():
        return None
    res = json.loads(path.read_text()).get("data", {}).get("result", [])
    if not res:
        return None
    return [(float(t), float(v)) for t, v in res[0]["values"]]


def parse_ts(s: str) -> float:
    import datetime
    return datetime.datetime.strptime(s, "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=datetime.timezone.utc).timestamp()


def qty(s, unit: str) -> float | None:
    if not s:
        return None
    s = str(s)
    if unit == "cpu":
        return float(s[:-1]) / 1000 if s.endswith("m") else float(s)
    return float(s[:-2]) / 1024 if s.endswith("Mi") else None  # -> GiB


def fig_telemetry(r: dict, out: pathlib.Path) -> bool:
    cpu = prom_series(r["dir"] / "prom_pod_cpu_cores.json")
    mem = prom_series(r["dir"] / "prom_pod_memory_bytes.json")
    steal = prom_series(r["dir"] / "prom_node_steal_cores.json")
    if not cpu or not mem or not r["window"]:
        print(f"  telemetry missing for {r['run_id']} — skipped", file=sys.stderr)
        return False
    t0, t1 = (parse_ts(x) for x in r["window"].split("/"))
    panels = [("Pod CPU (cores)", cpu, qty(r["cpu_limit"], "cpu"), "CPU limit"),
              ("Pod memory (GiB)", [(t, v / 2**30) for t, v in mem], qty(r["memory_limit"], "mem"), "memory limit")]
    if steal and max(v for _, v in steal) > 0.01:
        panels.append(("Node CPU steal (cores)", steal, None, None))
    fig, axes = plt.subplots(len(panels), 1, figsize=(10, 2.6 * len(panels) + 0.6), sharex=True)
    for ax, (title, s, limit, lname) in zip(axes, panels):
        xs = [(t - t0) for t, _ in s]
        ax.axvspan(0, t1 - t0, color=SHADE, alpha=0.10, lw=0, zorder=1)
        ax.plot(xs, [v for _, v in s], color=SERIES, lw=2, solid_capstyle="round", zorder=3)
        if limit:
            ax.axhline(limit, color=INK2, lw=1.2, ls=(0, (4, 3)), zorder=2)
            ax.annotate(lname, (xs[-1], limit), xytext=(-4, 4), textcoords="offset points",
                        ha="right", va="bottom", fontsize=11, color=INK2)
            ax.set_ylim(0, limit * 1.15)
        else:
            ax.set_ylim(bottom=0)
        ax.set_title(title, loc="left", fontsize=14)
    axes[0].text((t1 - t0) / 2, 0.08 * axes[0].get_ylim()[1], "HPL run window (shaded)",
                 ha="center", va="bottom", fontsize=11, color=INK2)
    axes[-1].set_xlabel("seconds from HPL start (Prometheus, 15 s step)")
    fig.text(0.01, -0.02, "CPU is a 1-minute rate, so the curve lags the real start and stop by up to ~60 s; "
             "HPL ranks are fully busy for the whole shaded window. Limits shown are the pods' totals.",
             ha="left", va="top", fontsize=11, color=INK2, wrap=True)
    fig.suptitle(f"Telemetry for run {r['run_id']}", x=0.01, ha="left", fontsize=15)
    fig.tight_layout()
    save(fig, out, f"fig_telemetry_{r['run_id']}")
    return True


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--evidence", default="evidence/hpl")
    ap.add_argument("--out", default="poster/figures")
    ap.add_argument("--rpeak-per-core", type=float, default=None)
    ap.add_argument("--telemetry-run", default=None)
    a = ap.parse_args()
    out = pathlib.Path(a.out); out.mkdir(parents=True, exist_ok=True)
    runs = load_runs(pathlib.Path(a.evidence))
    if not runs:
        sys.exit(f"no manifests under {a.evidence} — run week5/scripts/hpl-run.sh first")

    fields = ["run_id", "experiment", "nodes", "N", "NB", "P", "Q", "ranks", "cpu_limit", "memory_limit", "node",
              "time_s", "gflops", "residual", "residual_check", "status", "image_digest", "digest_verified",
              "git_commit", "window", "blas", "mpi", "cpu_model"]
    with open(out / "results.csv", "w", newline="") as f:
        w = csv.DictWriter(f, fieldnames=fields, extrasaction="ignore"); w.writeheader(); w.writerows(runs)

    ok = [r for r in runs if r["residual_check"] == "PASS" and isinstance(r["gflops"], (int, float))
          and r["experiment"] != "ci-smoke"]
    rejected = [r for r in runs if r not in ok and r["experiment"] != "ci-smoke"]
    print(f"{len(runs)} runs: {len(ok)} accepted, {len(rejected)} rejected (kept in results.csv)")

    lines = ["| Run | Exp. | Nodes | N | NB | P×Q | CPU | Time (s) | GFLOP/s |" + (" Eff. |" if a.rpeak_per_core else "") + " Residual |",
             "|---|---|---|---|---|---|---|---|---|" + ("---|" if a.rpeak_per_core else "") + "---|"]
    for r in ok:
        eff = f" {r['gflops'] / (r['ranks'] * a.rpeak_per_core) * 100:.0f}% |" if a.rpeak_per_core else ""
        lines.append(f"| `{r['run_id'][-16:]}` | {r['experiment']} | {r['nodes']} | {r['N']:,} | {r['NB']} | {r['P']}×{r['Q']} | "
                     f"{r['cpu_limit']} | {r['time_s']:.1f} | {r['gflops']:.2f} |{eff} {r['residual']:.2e} PASS |")
    if a.rpeak_per_core:
        lines += ["", f"Efficiency assumes Rpeak = ranks × {a.rpeak_per_core:g} GFLOP/s per core (team estimate; see method)."]
    digests = sorted({r["image_digest"] for r in ok})
    lines += ["", "Image digest(s): " + ", ".join(f"`{d}`" for d in digests)]
    (out / "results_table.md").write_text("\n".join(lines) + "\n")

    by_exp: dict[str, list[dict]] = {}
    for r in ok:
        by_exp.setdefault("2nodenb" if r["experiment"] == "2node" else r["experiment"], []).append(r)
    for exp, rs in by_exp.items():
        if len(rs) >= 2 and len({config_label(r, varied_param(rs)) for r in rs}) >= 2:
            fig_gflops(exp, rs, out, a.rpeak_per_core)
            print(f"  fig_gflops_{exp}: {len(rs)} runs")

    one = [r for r in ok if (r["nodes"] or 1) == 1 and r["experiment"] in ("baseline", "cpu", "scaling")]
    two = [r for r in ok if (r["nodes"] or 1) > 1]
    if two:
        nbs = {}
        for r in two:
            nbs.setdefault(r["NB"], []).append(r["gflops"])
        best_nb = max(nbs, key=lambda k: statistics.median(nbs[k]))
        two = [r for r in two if r["NB"] == best_nb]
    scal = one + two
    if any(r["nodes"] and r["nodes"] > 1 for r in scal) and len({(r["nodes"], r["ranks"]) for r in scal}) >= 2:
        fig_scaling(scal, out, a.rpeak_per_core)
        print("  fig_scaling_nodes")

    pick = next((r for r in ok if r["run_id"] == a.telemetry_run), None) if a.telemetry_run else \
        max((r for r in ok if r["experiment"] == "baseline"), key=lambda r: r["time_s"] or 0, default=None) or \
        (max(ok, key=lambda r: r["time_s"] or 0) if ok else None)
    if pick and fig_telemetry(pick, out):
        print(f"  fig_telemetry_{pick['run_id']}")
    print(f"outputs in {out}/")


if __name__ == "__main__":
    main()
