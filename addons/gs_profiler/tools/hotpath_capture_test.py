#!/usr/bin/env python3
"""Tests for hc.py: preset arguments, per-tick scaling, classification, report. No engine needed."""
import json
import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import hotpath_capture as hc  # noqa: E402

SRC = """extends Node
# hot-script: override game hook
func by_design() -> void:
\tpass

func twin() -> void:  # native-twin: move_all
\tpass

static func driver(n: int) -> void:
\t_kernel.step(n)

func plain() -> void:
\tpass  # GSSimNotReally
""".split("\n")


def row(fn, script="res://addons/gs_x/a.gd", calls=2.0, ms=1.0):
    return {"function": fn, "script": script, "line": 0, "calls_per_frame": calls, "self_ms": ms}


class HotpathTest(unittest.TestCase):
    def test_preset_to_runner_args(self):
        p = hc.parse_preset("export PERF_GAME=zz\nexport PERF_SERVER_SCENE=res://tools/s.tscn\n"
                            "export PERF_SERVER_BOTS_ARG='--n=%d'\nexport HOTPATH_ARGS='--ship --seconds=90'\n")
        a = hc.scene_args(p, "game-zz")
        self.assertIn("--n=32", a)
        self.assertEqual(a[-2:], ["--ship", "--seconds=90"])
        self.assertEqual(a[a.index("--profile-game") + 1], "zz")
        with self.assertRaises(ValueError):
            hc.scene_args({}, "x")

    def test_kinds_and_per_tick(self):
        rows = hc.classify([row("by_design"), row("twin"), row("driver"), row("plain")], 20, 10, lambda s: SRC)
        kinds = {r["function"]: r["kind"] for r in rows}
        self.assertEqual(kinds["by_design"], "GDScript (hot-script: override game hook)")
        self.assertEqual(kinds["twin"], "GDScript (twin fallback running)")
        self.assertEqual(kinds["driver"], "Rust-with-script-rows")
        self.assertEqual(kinds["plain"], "GDScript")
        self.assertEqual(rows[0]["calls_per_tick"], 1.0)
        self.assertEqual(rows[0]["ms_per_tick"], 0.5)

    def test_scope_totals_and_merge(self):
        rows = [row("a", ms=4), row("b", "res://game/hud_x.gd", ms=2), row("c", "res://game/duel_rules.gd", ms=1),
                row("d", "res://tools/soak.gd", ms=9), row("e", "res://game/x.gd", ms=3)]
        got = hc.classify(rows, 10, 10, lambda s: [])
        t = hc.totals(got)
        self.assertEqual((t["all"], t["addons"], t["game"], t["hud"], t["rules"], t["harness"]), (10, 4, 6, 2, 1, 9))
        results = [{"game": g, "server": {"about": "t", "rows": got}} for g in ("one", "two")]
        ports = hc.merge_ports(results)
        self.assertEqual([p["function"] for p in ports], ["a", "e", "e"])
        self.assertEqual(ports[0]["games"], ["one", "two"])
        self.assertIn("## Port list (3 functions", hc.render(results))

    def test_server_unit(self):
        line = json.dumps({"script_ok": True, "scripts": ["res://addons/gs_x/a.gd", "res://tools/soak.gd"],
                           "rows": [["plain", 0, 0, 20, 10.0], ["_step", 1, 0, 40, 1.0]], "frames": 10, "physics_ticks": 5,
                           "tick_rate": 64, "wall_s": 1.0, "native": [{"name": "GSSim.x", "calls": 50}]})
        u = hc.server_unit(line, lambda s: SRC, "")
        self.assertEqual(u["native"][0]["per_tick"], 10)
        self.assertEqual(u["rows"][0]["calls_per_tick"], 4)
        soak = hc.server_unit(line, lambda s: SRC, "", "res://tools/soak.gd::_step")
        self.assertEqual(soak["rows"][0]["calls_per_tick"], 1.0 if soak["rows"][0]["function"] == "_step" else 0.5)
        with self.assertRaises(ValueError):
            hc.server_unit(json.dumps({"script_ok": False}), lambda s: [], "")

    def test_one_off_calls_are_not_ported(self):
        rows = [{"function": "attach", "script": "res://game/a.gd", "calls_per_frame": 0.1, "self_ms": 9.0}]
        out = hc.classify(rows, 10, 10, lambda _s: [])
        self.assertEqual(out[0]["scope"], "setup")
        self.assertEqual(hc.totals(out)["all"], 0.0)
        self.assertEqual(hc.scope_of("res://addons/gs_bot/soak/gs_bot_soak.gd"), "harness")


if __name__ == "__main__":
    unittest.main()
