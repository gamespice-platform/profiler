#!/usr/bin/env python3
"""Hot-path capture: what GDScript still runs every tick (server) or frame (client), ranked, across games.

    python3 addons/gs_profiler/tools/hotpath_capture.py game-fatal-contact game-zombie-zone [--client]
    python3 addons/gs_profiler/tools/hotpath_capture.py --all

A bare name is a repository under --repos; the tool keeps one detached worktree of origin/main per game
(<wt-root>/<name>-perfcap) so imports and native builds are reused. A path is used as it is. The server pass is
gs_profiler_run.tscn with --profile-hotpath through `hv ... scene -d` (PH when offloaded). Writes report.txt,
port.tsv and one JSON and log per game under --out. Preset: the exports in the game's tools/perf.sh, plus
optional HOTPATH_BOTS, HOTPATH_MAP, HOTPATH_WARMUP, HOTPATH_SECONDS, HOTPATH_ARGS, HOTPATH_RULES (regex),
HOTPATH_TICK_FN (res://script.gd::func whose calls are the game ticks, when not the physics ticks).
"""
import argparse
import concurrent.futures
import json
import os
import pwd
import re
import subprocess
import sys
import time

RUNNER = "res://addons/gs_profiler/tools/gs_profiler_run.tscn"
HARNESS = re.compile(r"^res://(?:tools|tests?|examples)/|/(?:examples|tests)/|^res://addons/gs_(?:profiler|bot/soak)/")
HUD = re.compile(r"(?:^|[/_])hud(?=[_./])")
RULES = re.compile(r"rules[^/]*\.gd$|/modes/|_mode\.gd$")
MARKER = re.compile(r"#\s*(native-twin:\s*[\w.]*\w|hot-script:\s*\S+\s+.+)")
NATIVE = re.compile(r"\bGSSim\w+|\b_?(?:native|kernel)\w*\s*\.")
PRESET = re.compile(r"""^\s*export\s+((?:PERF|HOTPATH)_\w+)=(?:'([^']*)'|"([^"]*)"|(\S*))""", re.M)
# A row under both of these per tick is not on the hot path (kept in the JSON).
MIN_CALLS = 0.02
MIN_MS = 0.02
# Fewer calls than this in the whole window is one-off work (a late spawn, an attach), not the tick.
MIN_WINDOW_CALLS = 3
# A window with fewer ticks than this is mostly load work: shown per game, left out of the ranking.
MIN_TICKS = 30


def parse_preset(text):
    return {m.group(1): next(g for g in m.groups()[1:] if g is not None) for m in PRESET.finditer(text)}


# What the two shared server harnesses need, so their games carry no HOTPATH_ lines. The bot soak runs many game ticks per
# physics step (counted by GSBotSoak.advance) and ends by simulated minutes; the load server ends by --run seconds.
HARNESS_DEFAULTS = {
    "res://tools/soak.tscn": {"HOTPATH_ARGS": "--minutes 10", "HOTPATH_TICK_FN": "res://addons/gs_bot/soak/gs_bot_soak.gd::advance"},
    "res://tools/load_server.tscn": {"HOTPATH_ARGS": "--run 150"},
}


def with_defaults(preset):
    return {**HARNESS_DEFAULTS.get(preset.get("PERF_SERVER_SCENE", ""), {}), **preset}


def scene_args(preset, game):
    """The runner's arguments for one game. Raises ValueError without a server scene."""
    scene = preset.get("PERF_SERVER_SCENE", "")
    if not scene:
        raise ValueError("no PERF_SERVER_SCENE in tools/perf.sh")
    bots = preset.get("HOTPATH_BOTS", "32")
    out = ["--profile-scene", scene, "--profile-warmup", preset.get("HOTPATH_WARMUP", "20"),
           "--profile-seconds", preset.get("HOTPATH_SECONDS", "15"), "--profile-role", "server",
           "--profile-game", preset.get("PERF_GAME", game), "--profile-hotpath"]
    if preset.get("PERF_SERVER_BOTS_ARG"):
        out += ["--profile-bots", bots] + (preset["PERF_SERVER_BOTS_ARG"] % int(bots)).split()
    if preset.get("HOTPATH_MAP") and preset.get("PERF_SERVER_MAP_ARG"):
        out += ["--profile-map", preset["HOTPATH_MAP"]] + (preset["PERF_SERVER_MAP_ARG"] % preset["HOTPATH_MAP"]).split()
    return out + preset.get("HOTPATH_ARGS", "").split()


def function_source(lines, name, line):
    """(marker comment or '', body) of func `name`; `line` is 1-based, 0 = search."""
    pat = re.compile(r"^\s*(?:static\s+)?func\s+%s\s*\(" % re.escape(name))
    at = line - 1
    if not (0 <= at < len(lines) and pat.match(lines[at])):
        at = next((i for i, l in enumerate(lines) if pat.match(l)), -1)
    if at < 0:
        return "", ""
    indent = len(lines[at]) - len(lines[at].lstrip())
    body = [lines[at]]
    for l in lines[at + 1:]:
        s = l.strip()
        if s and not s.startswith("#") and len(l) - len(l.lstrip()) <= indent:
            break
        body.append(l.split("#")[0])
    mark = MARKER.search(lines[at])
    i = at - 1
    while not mark and i >= 0 and lines[i].strip().startswith(("#", "@")):
        mark = MARKER.search(lines[i])
        i -= 1
    return (mark.group(1) if mark else ""), "\n".join(body)


def kind_of(marker, body):
    if NATIVE.search(body):
        return "Rust-with-script-rows"
    if marker.startswith("native-twin"):
        return "GDScript (twin fallback running)"
    if marker:
        return "GDScript (%s)" % marker
    return "GDScript"


def scope_of(script, extra_rules=""):
    """'harness', 'hud', 'rules' (cost shown, not to port) or 'port'."""
    if HARNESS.search(script):
        return "harness"
    if HUD.search(script):
        return "hud"
    if RULES.search(script) or (extra_rules and re.search(extra_rules, script)):
        return "rules"
    return "port"


def owner_of(script):
    m = re.match(r"res://addons/([^/]+)/", script)
    return "addon:" + m.group(1) if m else "game"


def classify(rows, ticks, frames, read_lines, extra_rules=""):
    """Per-frame profiler rows as per-tick rows, ranked by self ms per tick."""
    scale = max(frames, 1) / max(ticks, 1)
    out = []
    for r in rows:
        script = r["script"]
        marker, body = function_source(read_lines(script), r["function"].split(".")[-1], int(r.get("line", 0)))
        calls, ms = r["calls_per_frame"] * scale, r["self_ms"] * scale
        out.append({"function": r["function"], "script": script, "line": r.get("line", 0), "owner": owner_of(script),
                    "scope": "setup" if r["calls_per_frame"] * frames < MIN_WINDOW_CALLS else scope_of(script, extra_rules), "kind": kind_of(marker, body),
                    "calls_per_tick": calls, "ms_per_tick": ms, "hot": calls >= MIN_CALLS or ms >= MIN_MS})
    out.sort(key=lambda x: -x["ms_per_tick"])
    return out


def totals(rows):
    t = {"all": 0.0, "harness": 0.0, "hud": 0.0, "rules": 0.0, "setup": 0.0, "addons": 0.0, "game": 0.0, "script_only": 0.0, "with_rust": 0.0}
    for r in rows:
        if r["scope"] in ("harness", "setup"):
            t[r["scope"]] += r["ms_per_tick"]
            continue
        t["all"] += r["ms_per_tick"]
        t["game" if r["owner"] == "game" else "addons"] += r["ms_per_tick"]
        t["with_rust" if r["kind"] == "Rust-with-script-rows" else "script_only"] += r["ms_per_tick"]
        if r["scope"] in ("hud", "rules"):
            t[r["scope"]] += r["ms_per_tick"]
    return t


def merge_ports(results):
    """The port list across games: an addon function is one row (worst game first), a game's own stays its own."""
    merged = {}
    for res in results:
        for unit in ("server", "client"):
            u = res.get(unit, {})
            for r in [] if u.get("weak") else u.get("rows", []):
                if r["scope"] != "port" or not r["hot"]:
                    continue
                where = r["owner"] if r["owner"] != "game" else res["game"]
                key = (unit, where, r["script"], r["function"])
                m = merged.setdefault(key, {"unit": unit, "where": where, "script": r["script"], "function": r["function"],
                                            "kind": r["kind"], "ms": 0.0, "calls": 0.0, "games": []})
                m["ms"] = max(m["ms"], r["ms_per_tick"])
                m["calls"] = max(m["calls"], r["calls_per_tick"])
                m["games"].append(res["game"])
    return sorted(merged.values(), key=lambda m: (m["unit"] != "server", -m["ms"] * len(m["games"])))


def short(script):
    return script.replace("res://addons/", "").replace("res://", "")


def render(results, top=60):
    out = ["# Hot-path capture", "",
           "ms are self time under the engine script profiler (godot -d): inflated for small functions, and they include the",
           "native calls a function makes, so read shares. Client rows are per frame, server rows per physics tick.", ""]
    for res in results:
        out.append("## %s" % res["game"])
        for unit in ("server", "client"):
            u = res.get(unit)
            if not u:
                continue
            if u.get("error"):
                out.append("%s: NOT CAPTURED: %s" % (unit, u["error"]))
                continue
            t = totals(u["rows"])
            all_ms = t["all"] or 1.0
            out.append("%s: %s; script %.2f ms (addons %.0f%%, game %.0f%%); pure GDScript %.0f%%, Rust-with-script-rows %.0f%%; "
                       "HUD %.2f ms, rules %.2f ms, harness %.2f ms and one-off %.2f ms (both not in the total)" % (
                           unit, u["about"], t["all"], 100 * t["addons"] / all_ms, 100 * t["game"] / all_ms,
                           100 * t["script_only"] / all_ms, 100 * t["with_rust"] / all_ms, t["hud"], t["rules"], t["harness"], t["setup"]))
            if u.get("native"):
                n = u["native"]
                out.append("Rust: %.0f native calls/tick (not timed). Top: %s" % (
                    sum(x["per_tick"] for x in n), ", ".join("%s %.1f" % (x["name"], x["per_tick"]) for x in n[:8])))
        out.append("")
    ports = merge_ports(results)
    out += ["## Port list (%d functions, top %d; all in port.tsv)" % (len(ports), min(top, len(ports))), "",
            "| # | unit | where | function | kind | calls | ms | games |", "|---|---|---|---|---|---|---|---|"]
    for i, m in enumerate(ports[:top]):
        out.append("| %d | %s | %s | %s %s | %s | %.1f | %.3f | %s |" % (
            i + 1, m["unit"], m["where"], short(m["script"]), m["function"], m["kind"], m["calls"], m["ms"], ",".join(m["games"])))
    out.append("")
    for res in results:
        rows = res.get("server", {}).get("rows", [])
        if not rows:
            continue
        out += ["## %s: 25 costliest server functions, excluded ones included" % res["game"], "",
                "| function | scope | kind | calls/tick | ms/tick |", "|---|---|---|---|---|"]
        for r in [x for x in rows if x["scope"] != "harness"][:25]:
            out.append("| %s %s | %s | %s | %.1f | %.3f |" % (short(r["script"]), r["function"], r["scope"], r["kind"],
                                                           r["calls_per_tick"], r["ms_per_tick"]))
        out.append("")
    return "\n".join(out)


class Box:
    """Commands as the user who owns the checkouts and the ssh keys (--run-as)."""

    def __init__(self, user):
        me = pwd.getpwuid(os.getuid()).pw_name
        self.prefix = ["sudo", "-u", user] if user and user != me else []

    def run(self, cmd, env=None, **kw):
        pre = self.prefix + (["env"] + ["%s=%s" % kv for kv in env.items()] if env else [])
        kw.setdefault("stdin", subprocess.DEVNULL)
        return subprocess.run(pre + cmd, text=True, errors="replace", **kw)

    def out(self, cmd):
        p = self.run(cmd, capture_output=True)
        if p.returncode != 0:
            raise RuntimeError("%s: %s" % (" ".join(cmd), p.stderr.strip()[-300:]))
        return p.stdout


def checkout(box, a, spec):
    """(worktree, source root for reading, game name)."""
    if os.sep in spec:
        common = box.out(["git", "-C", spec, "rev-parse", "--path-format=absolute", "--git-common-dir"]).strip()
        return spec, os.path.dirname(common), os.path.basename(os.path.dirname(common))
    repo = os.path.join(a.repos, spec)
    wt = os.path.join(a.wt_root, spec + "-perfcap")
    box.out(["git", "-C", repo, "fetch", "-q", "origin"])
    if box.run(["test", "-d", wt]).returncode != 0:
        box.out(["git", "-C", repo, "worktree", "add", "-q", "--detach", wt, "origin/main"])
    elif not box.out(["git", "-C", wt, "status", "--porcelain", "--untracked-files=no"]).strip():
        box.out(["git", "-C", wt, "checkout", "-q", "--detach", "origin/main"])
    return wt, repo, spec


def reader(root):
    cache = {}

    def read_lines(script):
        if script not in cache:
            try:
                with open(os.path.join(root, script.replace("res://", "", 1)), encoding="utf-8", errors="replace") as f:
                    cache[script] = f.read().split("\n")
            except OSError:
                cache[script] = []
        return cache[script]
    return read_lines


def server_unit(line, read_lines, extra_rules, tick_fn=""):
    d = json.loads(line)
    if not d.get("script_ok") or not d.get("rows"):
        raise ValueError("no script functions: %s" % d.get("script_note", ""))
    frames = max(d["frames"], 1)
    functions = [{"function": f, "script": d["scripts"][s], "line": line, "calls_per_frame": calls / frames,
                  "self_ms": ms / frames} for f, s, line, calls, ms in d["rows"]]
    ticks, what = d["physics_ticks"], "physics ticks"
    if tick_fn:
        # A harness that runs several game ticks per physics step (a bot soak) is counted by its own step function.
        script, _, name = tick_fn.rpartition("::")
        ticks = sum(r[3] for r in d["rows"] if r[0].split(".")[-1] == name and d["scripts"][r[1]] == script)
        what = "game ticks (%s calls)" % name
    if ticks <= 0:
        raise ValueError("no %s in the window" % what)
    native = sorted(({"name": n["name"], "per_tick": n["calls"] / ticks} for n in d.get("native", [])), key=lambda n: -n["per_tick"])
    about = "%d %s in %.1f s (%.0f/s of %d) under -d" % (
        ticks, what, d["wall_s"], ticks / max(d["wall_s"], 0.001), d["tick_rate"])
    about += "; %d native GSSim classes loaded%s" % (
        d.get("sim_classes", 0), "" if d.get("sim_classes") else " (INVALID: script fallbacks measured)")
    if ticks < MIN_TICKS:
        about += "; WEAK: under %d ticks, not ranked" % MIN_TICKS
    return {"about": about, "weak": ticks < MIN_TICKS, "native": native, "rows": classify(functions, ticks, frames, read_lines, extra_rules)}


def capture(box, a, spec):
    res = {"game": spec}
    try:
        wt, src, name = checkout(box, a, spec)
        res["game"] = name
        preset = with_defaults(parse_preset(box.out(["cat", os.path.join(wt, "tools/perf.sh")])))
        read_lines, rules = reader(src), preset.get("HOTPATH_RULES", "")
        cmd = [a.hv, wt, "scene", "-d", RUNNER, "--"] + scene_args(preset, name)
        log = os.path.join(a.out, name + ".log")
        print("%s: server capture, log %s" % (name, log), flush=True)
        with open(log, "w") as f:
            p = box.run(["timeout", str(a.timeout)] + cmd, env={"HV_TIMEOUT": str(a.run_timeout)}, stdout=f, stderr=subprocess.STDOUT)
        with open(log, errors="replace") as f:
            found = [l for l in f if l.startswith("HOTPATH ")]
        if not found:
            raise ValueError("no HOTPATH line, exit %d, see %s" % (p.returncode, log))
        res["server"] = server_unit(found[-1][8:], read_lines, rules, preset.get("HOTPATH_TICK_FN", ""))
    except (RuntimeError, ValueError, OSError, KeyError) as e:
        res["server"] = {"error": str(e)}
        return res
    if a.client:
        res["client"] = client_unit(box, a, wt, name, read_lines, rules)
    return res


def client_unit(box, a, wt, name, read_lines, rules):
    tmp = "/tmp/hotpath-%d-%s.json" % (os.getpid(), name)
    with open(os.path.join(a.out, name + ".client.log"), "w") as f:
        p = box.run(["timeout", str(a.timeout), "bash", os.path.join(wt, "tools/perf.sh"), "--platform", "native", "--role", "client",
                     "--functions", "--box", a.box, "--duration", "20", "--out", tmp],
                    env={"PERF_FUNCTIONS_TOP": "100000"}, stdout=f, stderr=subprocess.STDOUT, cwd=wt)
    try:
        report = json.loads(box.out(["cat", tmp]))
        rows = [{"function": r["name"], "script": r["path"], "line": r.get("line", 0), "calls_per_frame": r["calls_per_frame"],
                 "self_ms": r["self_ms_per_frame"]} for r in report["functions"]["top"]]
        return {"about": "frames on %s" % a.box, "rows": classify(rows, 1, 1, read_lines, rules)}
    except (RuntimeError, ValueError, KeyError, TypeError) as e:
        return {"error": "exit %d, %s" % (p.returncode, str(e)[:200])}
    finally:
        box.run(["rm", "-f", tmp])


def all_games(repos):
    out = []
    for d in sorted(os.listdir(repos)):
        path = os.path.join(repos, d)
        perf = os.path.join(path, "tools/perf.sh")
        if d.startswith(("game-", "mg-")) and not os.path.islink(path) and os.path.isfile(perf):
            with open(perf) as f:
                if "PERF_SERVER_SCENE" in parse_preset(f.read()):
                    out.append(d)
    return out


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("games", nargs="*")
    ap.add_argument("--all", action="store_true", help="every game-*/mg-* repo with a server preset")
    ap.add_argument("--client", action="store_true", help="also the client frame on --box, through tools/perf.sh")
    ap.add_argument("--box", default="staging")
    ap.add_argument("--parallel", type=int, default=3)
    ap.add_argument("--out", default=os.path.expanduser("~/logs/perf/capture/" + time.strftime("%Y-%m-%d-%H%M")))
    ap.add_argument("--repos", default="/home/gamedev/projects/godot")
    ap.add_argument("--wt-root", default="/home/gamedev/wt")
    ap.add_argument("--hv", default="/home/gamedev/bin/hv")
    ap.add_argument("--run-as", default="gamedev")
    ap.add_argument("--run-timeout", type=int, default=900, help="seconds for one scene")
    ap.add_argument("--timeout", type=int, default=5400, help="seconds for one game, queue wait included")
    ap.add_argument("--report-only", action="store_true", help="render --out again from its JSON files")
    a = ap.parse_args(argv)
    os.makedirs(a.out, exist_ok=True)
    if not a.report_only:
        games = a.games or (all_games(a.repos) if a.all else [])
        if not games:
            ap.error("name the games, or --all")
        box = Box(a.run_as)
        with concurrent.futures.ThreadPoolExecutor(max(a.parallel, 1)) as pool:
            for res in pool.map(lambda g: capture(box, a, g), games):
                with open(os.path.join(a.out, res["game"] + ".json"), "w") as f:
                    json.dump(res, f)
                print("%s: %s" % (res["game"], res["server"].get("error") or res["server"]["about"]), flush=True)
    results = []
    for n in sorted(os.listdir(a.out)):
        if n.endswith(".json"):
            with open(os.path.join(a.out, n)) as f:
                results.append(json.load(f))
    with open(os.path.join(a.out, "report.txt"), "w") as f:
        f.write(render(results) + "\n")
    with open(os.path.join(a.out, "port.tsv"), "w") as f:
        f.write("unit\twhere\tscript\tfunction\tkind\tcalls\tms\tgames\n")
        for m in merge_ports(results):
            f.write("%s\t%s\t%s\t%s\t%s\t%.2f\t%.4f\t%s\n" % (m["unit"], m["where"], m["script"], m["function"], m["kind"],
                                                           m["calls"], m["ms"], ",".join(m["games"])))
    print(os.path.join(a.out, "report.txt"))
    return 0 if results and all(not r["server"].get("error") for r in results) else 1


if __name__ == "__main__":
    sys.exit(main())
