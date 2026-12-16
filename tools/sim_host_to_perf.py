#!/usr/bin/env python3
"""Reads a sim-host bench log (a game's `--sim_server 1 --sim_bench_sec N` run: SIM_HOST report windows, `grew to` and `retier`
events) and prints the per-rate phases: ticks/s, tick p50/p95/max against the budget, ticks over budget, rewind fallbacks and
stranded bots. With --ingest it also writes a perf report v1.1 (the frame = the server tick of the settled windows) and runs
`nightly perf ingest - --game GAME --role server` (the report on stdin), which is the ledger row.

    python3 tools/sim_host_to_perf.py run.log --game fc --map cp-orange-x3 --bots 64 --box staging02 --commit abc123 --label before
    python3 tools/sim_host_to_perf.py run.log --game fc --ingest --label after

Settled windows = the windows after the last `grew to` event and the last rate change (a window that holds one is a transition and is
shown but not counted). frame.ms: avg = mean sim ms/tick, p50 = median of the window p50s, p99 = the worst window p95 (tags.p99_source
says so), max = the worst window max. fps_avg = mean ticks/s. Nothing is written to the ledger without --ingest.
"""
import argparse
import json
import os
import re
import statistics
import subprocess
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

RATE = re.compile(r"^SIM_HOST ([\d.]+) ticks/s of (\d+) \| sim ([\d.]+) ms/tick(?: send ([\d.]+) ms/tick)?")
TICK = re.compile(r"^SIM_HOST_TICK ms \| p50 ([\d.]+) p95 ([\d.]+) max ([\d.]+) over (\d+)/(\d+) \| budget ([\d.]+) ms")
GREW = re.compile(r"^SIM_HOST grew to (\d+) bots")
RETIER = re.compile(r"^SIM_HOST retier (\d+) -> (\d+) Hz for (\d+) players")


def parse(text):
    """The windows (dicts, in order). A window closes on its SIM_HOST_TICK line; the warnings and events seen since the previous
    close belong to it: `grew`/`retier` mark a transition, `rewind_falls` and `stranded` are counts of those log lines."""
    wins, cur, bots = [], {}, None
    for line in text.splitlines():
        m = RATE.match(line)
        if m:
            cur["hz"], cur["rate"], cur["sim_ms"] = float(m[1]), int(m[2]), float(m[3])
            continue
        m = TICK.match(line)
        if m and "rate" in cur:
            cur.update(p50=float(m[1]), p95=float(m[2]), max=float(m[3]), over=int(m[4]), n=int(m[5]), budget=float(m[6]), bots=bots)
            wins.append(cur)
            cur = {}
            continue
        m = GREW.match(line)
        if m:
            bots = int(m[1])
            cur["grew"] = bots
        m = RETIER.match(line)
        if m:
            cur["retier"] = (int(m[1]), int(m[2]), int(m[3]))
        if "hitscan rewinds fell back" in line:
            cur["rewind_falls"] = cur.get("rewind_falls", 0) + 1
        if "bot stranded" in line:
            cur["stranded"] = cur.get("stranded", 0) + 1
    return wins


def settled(wins):
    """The windows after the last transition (growth or rate change); all of them when there was none."""
    last = -1
    for i, w in enumerate(wins):
        if "grew" in w or "retier" in w or (i and w["rate"] != wins[i - 1]["rate"]):
            last = i
    return wins[last + 1:] if last + 1 < len(wins) else wins[-1:]


def phases(wins):
    """Wins grouped by consecutive (rate): one summary dict per run of equal rate."""
    out = []
    for w in wins:
        if out and out[-1]["rate"] == w["rate"]:
            out[-1]["w"].append(w)
        else:
            out.append({"rate": w["rate"], "w": [w]})
    res = []
    for p in out:
        w = p["w"]
        n = sum(x["n"] for x in w)
        res.append({"rate": p["rate"], "windows": len(w), "bots": w[-1]["bots"], "hz": round(statistics.mean(x["hz"] for x in w), 1),
                    "sim_ms": round(statistics.mean(x["sim_ms"] for x in w), 3), "p50": round(statistics.median(x["p50"] for x in w), 2),
                    "p95": round(max(x["p95"] for x in w), 2), "max": round(max(x["max"] for x in w), 2),
                    "over": sum(x["over"] for x in w), "n": n, "budget": w[-1]["budget"],
                    "rewind_falls": sum(x.get("rewind_falls", 0) for x in w), "stranded": sum(x.get("stranded", 0) for x in w)})
    return res


def summary(wins):
    lines = ["rate Hz | windows | bots | ticks/s | sim ms | p50 | worst p95 | max | over budget | budget ms | rewind falls | stranded"]
    for p in phases(wins):
        lines.append("%7d | %7d | %4s | %7.1f | %6.2f | %5.2f | %9.2f | %6.2f | %5d/%-5d | %9.2f | %12d | %d" % (
            p["rate"], p["windows"], p["bots"] if p["bots"] is not None else "-", p["hz"], p["sim_ms"], p["p50"], p["p95"], p["max"],
            p["over"], p["n"], p["budget"], p["rewind_falls"], p["stranded"]))
    for w in wins:
        if "retier" in w:
            lines.append("retier %d -> %d Hz for %d players" % w["retier"])
    return "\n".join(lines)


def report(wins, game, map_name, bots, box, commit, label, duration_s=None):
    """A perf report v1.1 for the settled windows (the steady state at the final rate and bot count)."""
    s = settled(wins)
    last = s[-1]
    ph = phases(s)[-1]
    rep = {
        "schema": "gamespice.perf-report", "schema_version": 1, "schema_minor": 1, "game_id": game,
        "build": {"commit": commit or "unknown", "source": "git" if commit else "unknown", "debug_build": False},
        "platform": "native", "role": "server", "scene": "sim_host", "map": map_name,
        "bots": int(bots if bots is not None else (last["bots"] or 0)), "tick_rate": last["rate"],
        "duration_s": float(duration_s if duration_s is not None else 5 * len(wins)),
        "frame": {"count": sum(w["n"] for w in s),
                  "ms": {"avg": round(statistics.mean(w["sim_ms"] for w in s), 3), "p50": ph["p50"], "p99": ph["p95"], "max": ph["max"]},
                  "fps_avg": ph["hz"], "budget_ms": last["budget"]},
        "tags": {"source": "sim-host-bench", "label": label or "", "box": box or "", "windows": str(len(s)),
                 "p99_source": "worst window p95", "over_budget": "%d/%d" % (ph["over"], ph["n"]),
                 "rewind_falls": str(ph["rewind_falls"]), "stranded": str(ph["stranded"]),
                 "retier": ",".join("%d>%d" % (w["retier"][0], w["retier"][1]) for w in wins if "retier" in w)},
    }
    return rep


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("log")
    ap.add_argument("--game", default="fc")
    ap.add_argument("--map", default="")
    ap.add_argument("--bots", type=int, default=None)
    ap.add_argument("--box", default="")
    ap.add_argument("--commit", default="")
    ap.add_argument("--label", default="")
    ap.add_argument("--out", default="", help="write the report json here (default: a temp file beside the log with --ingest)")
    ap.add_argument("--ingest", action="store_true", help="run `nightly perf ingest` on the report")
    a = ap.parse_args(argv)
    wins = parse(open(a.log, encoding="utf-8", errors="replace").read())
    if not wins:
        print("sim_host_to_perf: no SIM_HOST report windows in %s" % a.log, file=sys.stderr)
        return 1
    print(summary(wins))
    if not (a.ingest or a.out):
        return 0
    import perf_report_check as chk
    rep = report(wins, a.game, a.map, a.bots, a.box, a.commit, a.label)
    bad = chk.validate(rep)
    if bad:
        print("\n".join(bad), file=sys.stderr)
        return 1
    path = a.out or a.log + ".perf.json"
    with open(path, "w", encoding="utf-8") as f:
        f.write(json.dumps(rep, indent=1, sort_keys=True) + "\n")
    if a.ingest:
        # nightly runs as another user (core) that cannot open the box user's files, so the report goes in on stdin.
        with open(path, "rb") as fh:
            return subprocess.call(["nightly", "perf", "ingest", "-", "--game", a.game, "--role", "server"], stdin=fh)
    return 0


if __name__ == "__main__":
    sys.exit(main())
