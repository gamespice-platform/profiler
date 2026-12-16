#!/usr/bin/env python3
"""Checks sim_host_to_perf.py: python3 tools/sim_host_to_perf_test.py"""
import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import perf_report_check as chk  # noqa: E402
import sim_host_to_perf as sh  # noqa: E402


def win(rate, hz, sim, p50, p95, mx, over, n, budget, extra=""):
    return ("%sSIM_HOST %s ticks/s of %d | sim %s ms/tick send 0.012 ms/tick\nSIM_HOST_TICK_US 1,2\n"
            "SIM_HOST_TICK ms | p50 %s p95 %s max %s over %d/%d | budget %s ms | frame gap max 20 ms\n") % (extra, hz, rate, sim, p50, p95, mx, over, n, budget)


LOG = (win(66, 66.0, 6.1, 6.0, 8.5, 11.0, 0, 330, 15.15)
       + win(66, 66.0, 6.3, 6.1, 8.7, 12.0, 0, 330, 15.15)
       + "SIM_HOST grew to 64 bots\nSIM_HOST retier 66 -> 22 Hz for 64 players\n" + win(22, 27.5, 17.1, 16.5, 29.4, 44.7, 0, 138, 45.45)
       + win(22, 22.0, 15.0, 14.0, 28.0, 41.0, 1, 110, 45.45, "WRN hitscan rewinds fell back x3\nWRN gs.bot bot stranded: x\n")
       + win(22, 22.0, 16.0, 15.0, 30.0, 40.0, 0, 110, 45.45))


class T(unittest.TestCase):
    def test_parse_and_phases(self):
        w = sh.parse(LOG)
        self.assertEqual(len(w), 5)
        self.assertEqual(w[2]["retier"], (66, 22, 64))
        self.assertEqual(w[2]["grew"], 64)
        self.assertEqual(w[3]["rewind_falls"], 1)
        self.assertEqual(w[3]["stranded"], 1)
        ph = sh.phases(w)
        self.assertEqual([p["rate"] for p in ph], [66, 22])
        self.assertEqual((ph[1]["over"], ph[1]["n"], ph[1]["bots"]), (1, 358, 64))

    def test_settled_skips_transition(self):
        w = sh.parse(LOG)
        self.assertEqual(len(sh.settled(w)), 2)

    def test_report_valid(self):
        w = sh.parse(LOG)
        r = sh.report(w, "fc", "cp-orange-x3", 64, "staging02", "abc", "before")
        self.assertEqual(chk.validate(r), [])
        self.assertEqual((r["tick_rate"], r["bots"], r["frame"]["budget_ms"]), (22, 64, 45.45))
        self.assertEqual(r["frame"]["ms"]["p99"], 30.0)
        self.assertEqual(r["tags"]["retier"], "66>22")
        self.assertIn("rewind falls", sh.summary(w))

    def test_no_windows(self):
        self.assertEqual(sh.parse("nothing"), [])


if __name__ == "__main__":
    unittest.main()
