#!/usr/bin/env python3
"""Folds, splits and ranks native perf samples of any Godot game (deep mode's perf-*.data or perf_native_capture.sh's).

usage: perf_native.py PERF_SCRIPT.txt|perf.data --out DIR [--hz 66] [--freq 499] [--thread main|all|NAME] [--top 30]
                      [--svg-min-pct 0.05] [--title T]

Input is `perf script` text (or a perf.data, which it runs `perf script` on). Writes to DIR:
  stacks.folded     root;...;leaf count (flamegraph.pl, inferno and speedscope read it as it is)
  flame.svg         a self-contained flame graph (hover for name, samples, ms per tick)
  summary.json      totals, the category split, top self and inclusive functions, per thread
  summary.md        the same as tables
and prints the tables. Every sample is one CPU-time slice of 1/FREQ s; ms per tick = samples / FREQ * 1000 / (window * HZ),
the window being the first to last sample time, so the numbers read against a server's tick (HZ, default 66).

Categories (a sample's owner, walking from the leaf up past shared helpers):
  gdscript  the GDScript VM (GDScriptFunction::call, GDScript*), including the Variant work it does in place
  jolt      Jolt Physics (JPH::, JoltPhysics*, Jolt*)
  rust      GameSpice Sim and other Rust libraries (a lib*.so beside the game, a Rust symbol)
  engine    the rest of the engine (scene tree, servers, navigation, networking, resources)
  kernel    syscalls, scheduler, page faults ([kernel.kallsyms])
  libc      libc / libstdc++ / libm / ld.so with no owner above them
  other     unknown frames (no symbols)
Helpers (Variant, StringName, String, CowData, HashMap, memory, libc string/malloc) take the category of the frame above them,
so a malloc called by the VM counts as gdscript and one called by Jolt as jolt. GDScript function names are not native frames:
rank them with the engine's script profiler (gs_profiler `profiler_script_top`, needs -d) and scale by this run's gdscript share.
"""
import argparse
import html
import json
import os
import re
import subprocess
import sys
from collections import Counter, defaultdict

HELPER = re.compile(r"^(Variant|StringName|String|CowData|HashMap|HashSet|AHashMap|Vector<|LocalVector|List<|RBMap|RBSet|Ref<|"
                    r"Memory::|memalloc|memfree|memrealloc|DefaultAllocator|SafeRefCount|Object::cast_to|Callable::|Array::|"
                    r"Dictionary::|Packed|PagedAllocator|_GLOBAL__|operator new|operator delete|std::|__)")
LIBC = re.compile(r"/(libc|libm|libstdc\+\+|libgcc_s|ld-linux|libpthread)[.-]")
RUST_SYM = re.compile(r"(::h[0-9a-f]{16}$|^_R|^<.* as .*>::|^core::|^alloc::|^std::sys|^hashbrown::|^rayon)")


def frame_category(sym: str, dso: str) -> str:
    """Category of one frame, or '' for a helper that takes its caller's."""
    if dso == "[kernel.kallsyms]" or dso.startswith("[kernel"):
        return "kernel"
    base = os.path.basename(dso)
    if base.startswith("lib") and ".so" in base and not LIBC.search("/" + base):
        return "rust" if (RUST_SYM.search(sym) or "gs_" in base or "sim" in base or "net" in base) else "engine"
    if LIBC.search(dso if dso.startswith("/") else "/" + base):
        return ""
    if sym in ("[unknown]", "") or sym.startswith("0x"):
        return ""
    if sym.startswith(("GDScript", "GDScriptFunction", "GDScriptInstance", "GDScriptLanguage", "GDScriptUtilityFunctions",
                       "GDScriptLambda", "GDScriptRPCCallable")):
        return "gdscript"
    if sym.startswith(("JPH::", "Jolt")) or "JPH::" in sym[:60]:
        return "jolt"
    if RUST_SYM.search(sym):
        return "rust"
    if HELPER.search(sym):
        return ""
    return "engine"


def leaf_fallback(sym: str, dso: str) -> str:
    if dso.startswith("[kernel"):
        return "kernel"
    if LIBC.search(dso if dso.startswith("/") else "/" + os.path.basename(dso)):
        return "libc"
    if sym in ("[unknown]", "") or sym.startswith("0x"):
        return "other"
    return "engine"


def clean(sym: str) -> str:
    sym = re.sub(r"\+0x[0-9a-f]+$", "", sym)
    sym = re.sub(r"::h[0-9a-f]{16}$", "", sym)
    return sym.replace(";", ":")


def short(sym: str) -> str:
    """Drops argument lists so overloads fold together: `Foo::bar(int) const` -> `Foo::bar`."""
    depth = 0
    out = []
    for ch in sym:
        if ch == "(" and depth == 0 and out and not "".join(out).endswith("operator"):
            break
        if ch == "<":
            depth += 1
        elif ch == ">":
            depth = max(0, depth - 1)
        out.append(ch)
    return "".join(out).strip() or sym


HEAD = re.compile(r"^(\S.*?)\s+(\d+)(?:/(\d+))?\s+(?:\[\d+\]\s+)?([\d.]+):")
FRAME = re.compile(r"^\s+([0-9a-f]+)\s+(.*?)\s+\((.*)\)$")


def read_samples(lines):
    """Yields (comm, tid, time, [(sym, dso) leaf first])."""
    head = None
    frames = []
    for line in lines:
        line = line.rstrip("\n")
        if not line.strip():
            if head:
                yield head[0], head[1], head[2], frames
            head, frames = None, []
            continue
        if head is None:
            m = HEAD.match(line)
            if m:
                tid = m.group(3) or m.group(2)
                head = (m.group(1).strip(), int(tid), float(m.group(4)))
            continue
        m = FRAME.match(line)
        if m:
            frames.append((short(clean(m.group(2))), m.group(3)))
    if head:
        yield head[0], head[1], head[2], frames


def owner(frames) -> str:
    for sym, dso in frames:
        c = frame_category(sym, dso)
        if c:
            return c
    return leaf_fallback(*frames[0]) if frames else "other"


def analyse(samples, thread: str):
    folded = Counter()
    self_c, incl_c, cat_c = Counter(), Counter(), Counter()
    gd_incl = 0
    threads = Counter()
    tnames = {}
    t0 = t1 = None
    total = 0
    rows = list(samples)
    if not rows:
        return None
    # The main thread is the process's first tid (pid == tid); the busiest thread otherwise.
    by_tid = Counter(r[1] for r in rows)
    pid_tids = sorted(by_tid)
    main_tid = min(pid_tids)
    for comm, tid, t, frames in rows:
        threads[(comm, tid)] += 1
        tnames[tid] = comm
    for comm, tid, t, frames in rows:
        if thread == "main" and tid != main_tid:
            continue
        if thread not in ("main", "all") and comm != thread:
            continue
        if not frames:
            frames = [("[unknown]", "[unknown]")]
        total += 1
        t0 = t if t0 is None else min(t0, t)
        t1 = t if t1 is None else max(t1, t)
        stack = [s for s, _ in frames]
        folded[";".join([comm] + stack[::-1])] += 1
        self_c[(stack[0], os.path.basename(frames[0][1]))] += 1
        for s in set(stack):
            incl_c[s] += 1
        cat_c[owner(frames)] += 1
        if any(frame_category(s, d) == "gdscript" for s, d in frames):
            gd_incl += 1
    return {"folded": folded, "self": self_c, "incl": incl_c, "cat": cat_c, "gd_incl": gd_incl, "total": total,
            "window": (t1 - t0) if t0 is not None else 0.0, "threads": threads, "main_tid": main_tid}


def flame_svg(folded: Counter, title: str, per_sample_ms: float, min_pct: float) -> str:
    tree = {"n": 0, "c": {}}
    for stack, n in folded.items():
        node = tree
        node["n"] += n
        for f in stack.split(";"):
            node = node["c"].setdefault(f, {"n": 0, "c": {}})
            node["n"] += n
    total = tree["n"] or 1
    width, row = 1600, 16
    rects = []
    depth_max = [0]

    def walk(node, x, depth):
        for name, ch in sorted(node["c"].items()):
            w = ch["n"] / total * width
            if ch["n"] / total * 100 >= min_pct:
                rects.append((x, depth, w, name, ch["n"]))
                depth_max[0] = max(depth_max[0], depth)
                walk(ch, x, depth + 1)
            x += w

    walk(tree, 0.0, 0)
    height = (depth_max[0] + 3) * row
    out = ['<svg xmlns="http://www.w3.org/2000/svg" width="%d" height="%d" font-family="monospace" font-size="11">' % (width, height),
           '<rect width="100%%" height="100%%" fill="#f8f8f8"/><text x="4" y="12">%s (%d samples; width = CPU time; hover)</text>'
           % (html.escape(title), total)]
    for x, d, w, name, n in rects:
        y = height - (d + 2) * row
        c = frame_category(name, "")
        col = {"gdscript": "#e8a33d", "jolt": "#5aa0d8", "rust": "#c4562b", "kernel": "#999999"}.get(c, "#d8c86a")
        label = html.escape(name[: int(w / 6.6)]) if w > 30 else ""
        out.append('<g><title>%s: %d samples, %.2f%%, %.3f ms/tick</title><rect x="%.1f" y="%d" width="%.1f" height="%d" fill="%s" '
                   'stroke="#fff" stroke-width="0.5"/><text x="%.1f" y="%d">%s</text></g>'
                   % (html.escape(name), n, n * 100 / total, n * per_sample_ms, x, y, max(w, 0.5), row - 1, col, x + 2, y + 11, label))
    out.append("</svg>")
    return "\n".join(out)


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("input")
    ap.add_argument("--out", required=True)
    ap.add_argument("--hz", type=float, default=66.0, help="ticks per second the ms-per-tick figures divide by")
    ap.add_argument("--freq", type=float, default=0.0, help="perf sampling rate (-F); read from the header line when 0")
    ap.add_argument("--thread", default="all", help="main (the process's first thread), all, or a thread name")
    ap.add_argument("--top", type=int, default=30)
    ap.add_argument("--svg-min-pct", type=float, default=0.05)
    ap.add_argument("--title", default="")
    a = ap.parse_args(argv)
    freq = a.freq
    if a.input.endswith(".data"):
        p = subprocess.run(["perf", "script", "-i", a.input, "-F", "comm,pid,tid,time,ip,sym,dso"], capture_output=True, text=True,
                           errors="replace")
        if p.returncode != 0:
            print(p.stderr[-2000:], file=sys.stderr)
            return 1
        lines = p.stdout.splitlines()
        if not freq:
            hdr = subprocess.run(["perf", "report", "-i", a.input, "--header-only"], capture_output=True, text=True, errors="replace").stdout
            m = re.search(r"sample_freq = (\d+)", hdr) or re.search(r" -F (\d+)", hdr)
            freq = float(m.group(1)) if m else 0.0
    else:
        with open(a.input, errors="replace") as f:
            lines = f.read().splitlines()
    if not freq:
        print("perf_native: pass --freq (the perf -F rate)", file=sys.stderr)
        return 2
    r = analyse(read_samples(lines), a.thread)
    if not r or not r["total"]:
        print("perf_native: no samples", file=sys.stderr)
        return 1
    os.makedirs(a.out, exist_ok=True)
    ticks = r["window"] * a.hz
    per_ms = 1000.0 / freq / ticks if ticks > 0 else 0.0
    total = r["total"]

    def row(name, n, extra=None):
        d = {"name": name, "samples": n, "pct": round(n * 100 / total, 2), "ms_per_tick": round(n * per_ms, 3)}
        if extra:
            d.update(extra)
        return d

    summary = {
        "input": a.input, "thread": a.thread, "freq": freq, "hz": a.hz, "window_s": round(r["window"], 2), "samples": total,
        "cpu_ms_per_tick": round(total * per_ms, 3),
        "categories": [row(k, v) for k, v in r["cat"].most_common()],
        "gdscript_inclusive": row("gdscript (any VM frame on the stack)", r["gd_incl"]),
        "top_self": [row(s, n, {"dso": d}) for (s, d), n in r["self"].most_common(a.top)],
        "top_inclusive": [row(s, n, {"category": frame_category(s, "") or "helper"}) for s, n in r["incl"].most_common(a.top + 5)
                          if s not in ("[unknown]",)][: a.top],
        "threads": [{"comm": c, "tid": t, "samples": n, "ms_per_tick": round(n * 1000.0 / freq / ticks, 3) if ticks else 0.0}
                    for (c, t), n in r["threads"].most_common(20)],
    }
    with open(os.path.join(a.out, "stacks.folded"), "w") as f:
        for stack, n in sorted(r["folded"].items()):
            f.write("%s %d\n" % (stack, n))
    with open(os.path.join(a.out, "flame.svg"), "w") as f:
        f.write(flame_svg(r["folded"], a.title or os.path.basename(a.input), per_ms, a.svg_min_pct))
    with open(os.path.join(a.out, "summary.json"), "w") as f:
        json.dump(summary, f, indent=1)
    md = ["%s: %d samples at %g Hz over %.1f s, thread %s; CPU %.2f ms per %g Hz tick" % (
        a.title or a.input, total, freq, r["window"], a.thread, total * per_ms, a.hz), "",
        "| Category | ms/tick | % |", "| --- | ---: | ---: |"]
    md += ["| %s | %.2f | %.1f |" % (c["name"], c["ms_per_tick"], c["pct"]) for c in summary["categories"]]
    g = summary["gdscript_inclusive"]
    md += ["| (gdscript inclusive) | %.2f | %.1f |" % (g["ms_per_tick"], g["pct"]), "",
           "| # | Self | ms/tick | % | DSO |", "| ---: | --- | ---: | ---: | --- |"]
    md += ["| %d | `%s` | %.3f | %.1f | %s |" % (i + 1, x["name"][:110], x["ms_per_tick"], x["pct"], x["dso"])
           for i, x in enumerate(summary["top_self"])]
    md += ["", "| # | Inclusive | ms/tick | % | Category |", "| ---: | --- | ---: | ---: | --- |"]
    md += ["| %d | `%s` | %.3f | %.1f | %s |" % (i + 1, x["name"][:110], x["ms_per_tick"], x["pct"], x["category"])
           for i, x in enumerate(summary["top_inclusive"])]
    md += ["", "| Thread | tid | ms/tick |", "| --- | ---: | ---: |"]
    md += ["| %s | %d | %.3f |" % (t["comm"], t["tid"], t["ms_per_tick"]) for t in summary["threads"]]
    with open(os.path.join(a.out, "summary.md"), "w") as f:
        f.write("\n".join(md) + "\n")
    print("\n".join(md))
    return 0


if __name__ == "__main__":
    sys.exit(main())
