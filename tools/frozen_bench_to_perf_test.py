#!/usr/bin/env python3
"""Checks frozen_bench_to_perf.py: python3 tools/frozen_bench_to_perf_test.py"""
import json
import os
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import frozen_bench_to_perf as fb  # noqa: E402
import perf_report_check as chk  # noqa: E402

LINE = "airdrift surf15 game-airdrift 20 60 1205 res://tools/perf_bench.tscn --map surf_mesa --bots 15 --seconds 200 --warmup 1 --profiler off"
RES = {"game": "airdrift", "preset": "surf15", "label": "x", "box": "staging02", "n": 3, "preset_line": LINE,
       "tick_p50_ms": 3.7, "tick_p99_ms": 23.8, "tick_mean_ms": 6.1, "cpu_ms_per_tick": 13.4, "tick_hz": 56.0, "rss_mb": 1650.0,
       "fingerprint": {"commit": "abc123"}, "logs": []}


class T(unittest.TestCase):
    def test_convert_valid(self):
        r = fb.convert(RES)
        self.assertEqual(chk.validate(r), [])
        self.assertEqual((r["game_id"], r["bots"], r["map"], r["role"]), ("airdrift", 15, "surf_mesa", "standalone"))
        self.assertEqual(r["frame"]["ms"]["max"], 23.8)
        self.assertEqual(r["tags"]["max_source"], "p99")
        self.assertEqual(r["build"]["commit"], "abc123")

    def test_role_and_tick_from_preset(self):
        res = dict(RES, preset_line="fc ded64 g 20 60 1 res://s.tscn --role server --bots 64 --tick 66")
        r = fb.convert(res)
        self.assertEqual((r["role"], r["tick_rate"], r["frame"]["budget_ms"]), ("server", 66, 15.152))

    def test_max_from_logs(self):
        with tempfile.TemporaryDirectory() as d:
            ps = []
            for i, m in enumerate((10.0, 30.0, 20.0)):
                p = os.path.join(d, "%d.log" % i)
                open(p, "w").write('noise\nTICK_PROBE {"tick_ms":{"max":%s}}\n' % m)
                ps.append(p)
            r = fb.convert(dict(RES, logs=ps))
        self.assertEqual(r["frame"]["ms"]["max"], 20.0)
        self.assertEqual(r["tags"]["max_source"], "log")

    def test_load_result(self):
        self.assertEqual(fb.load_result("x\nFROZEN_BENCH " + json.dumps(RES) + "\n")["preset"], "surf15")
        self.assertEqual(fb.load_result(json.dumps(RES))["game"], "airdrift")

    def test_cli(self):
        with tempfile.TemporaryDirectory() as d:
            i, o = os.path.join(d, "in"), os.path.join(d, "o.json")
            open(i, "w").write("FROZEN_BENCH " + json.dumps(RES))
            self.assertEqual(fb.main([i, "--out", o, "--role", "server"]), 0)
            self.assertEqual(json.load(open(o))["role"], "server")


if __name__ == "__main__":
    unittest.main()
