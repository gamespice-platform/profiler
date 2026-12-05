#!/usr/bin/env python3
"""Turns a gs_game_frozen_bench.sh result (the FROZEN_BENCH json line) into a perf report v1.1, so a frozen-bench baseline
can be ingested into Nightly's PerfRun ledger by the normal path (perf_upload.py, or `nightly perf ingest`).

    python3 tools/frozen_bench_to_perf.py run.out > perf-airdrift-surf15.json     (the file holds a FROZEN_BENCH line, or the json)
    python3 tools/frozen_bench_to_perf.py run.out --out perf.json --game-id airdrift --role server

The frame is the server tick: frame.ms = tick_ms (avg = tick mean, p50, p99 medians of the runs, max = the median of the runs'
tick max when the logs are still readable, else p99), fps_avg = tick_hz, budget_ms = 1000 / the preset's --tick (or 60). The
report passes tools/perf_report_check.py; nothing is written to the ledger here.
"""
import argparse
import json
import os
import statistics
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))


def load_result(text):
    """The FROZEN_BENCH json from a log: the last 'FROZEN_BENCH {...}' line, or the whole text as json."""
    last = None
    for line in text.splitlines():
        if line.startswith("FROZEN_BENCH "):
            last = line[len("FROZEN_BENCH "):]
    return json.loads(last if last is not None else text)


def preset_args(line):
    """(scene, {flag: value}) of a presets line: game preset repo warmup seconds seed scene [--flag value ...]."""
    f = line.split()
    scene, rest = (f[6] if len(f) > 6 else ""), f[7:]
    flags = {}
    i = 0
    while i < len(rest):
        if rest[i].startswith("--"):
            flags[rest[i][2:]] = rest[i + 1] if i + 1 < len(rest) and not rest[i + 1].startswith("--") else "1"
            i += 2 if rest[i] and i + 1 < len(rest) and not rest[i + 1].startswith("--") else 1
        else:
            i += 1
    return scene, flags


def log_tick_max(logs):
    """Median over the readable logs of the TICK_PROBE tick_ms max, or None."""
    vals = []
    for p in logs:
        try:
            for l in open(p, errors="replace"):
                if l.startswith("TICK_PROBE "):
                    vals.append(float(json.loads(l[11:])["tick_ms"]["max"]))
        except (OSError, ValueError, KeyError):
            continue
    return round(statistics.median(vals), 3) if vals else None


def convert(res, game_id=None, role=None, platform="native"):
    scene, flags = preset_args(res.get("preset_line", ""))
    fp = res.get("fingerprint") or {}
    p99 = float(res["tick_p99_ms"])
    tmax = log_tick_max(res.get("logs", []))
    tick = int(flags.get("tick", 60) or 60)
    seconds = float(flags.get("seconds", 0) or 0)
    rep = {
        "schema": "gamespice.perf-report", "schema_version": 1, "schema_minor": 1,
        "game_id": game_id or res["game"],
        "build": {"commit": str(fp.get("commit") or "unknown"), "source": "git" if fp.get("commit") else "unknown",
                  "debug_build": False},
        "platform": platform, "role": role or flags.get("role", "standalone"),
        "scene": scene or res.get("preset", ""),
        "bots": int(flags.get("bots", 0) or 0), "tick_rate": tick,
        "duration_s": float(res.get("duration_s") or seconds),
        "frame": {"count": 0,
                  "ms": {"avg": float(res["tick_mean_ms"]), "p50": float(res["tick_p50_ms"]), "p99": p99,
                         "max": tmax if tmax is not None else p99},
                  "fps_avg": float(res["tick_hz"]), "budget_ms": round(1000.0 / tick, 3)},
        "tags": {"source": "frozen-bench", "preset": str(res.get("preset", "")), "label": str(res.get("label", "")),
                 "box": str(res.get("box", "")), "runs": str(res.get("n", "")),
                 "cpu_ms_per_tick": str(res.get("cpu_ms_per_tick", "")), "rss_mb": str(res.get("rss_mb", "")),
                 "max_source": "log" if tmax is not None else "p99"},
    }
    if flags.get("map"):
        rep["map"] = flags["map"]
    return rep


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("input", help="file with a FROZEN_BENCH line or json ('-' = stdin)")
    ap.add_argument("--out", default="-")
    ap.add_argument("--game-id", default=None)
    ap.add_argument("--role", default=None, choices=["client", "server", "standalone"])
    ap.add_argument("--platform", default="native", choices=["web", "native"])
    a = ap.parse_args(argv)
    text = sys.stdin.read() if a.input == "-" else open(a.input, encoding="utf-8", errors="replace").read()
    rep = convert(load_result(text), a.game_id, a.role, a.platform)
    import perf_report_check as chk
    bad = chk.validate(rep)
    if bad:
        print("\n".join(bad), file=sys.stderr)
        return 1
    out = json.dumps(rep, indent=1, sort_keys=True) + "\n"
    if a.out == "-":
        sys.stdout.write(out)
    else:
        with open(a.out, "w", encoding="utf-8") as f:
            f.write(out)
    return 0


if __name__ == "__main__":
    sys.exit(main())
