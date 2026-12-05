#!/usr/bin/env python3
"""Tests perf_native.py on a hand-written `perf script` text: categories, helper inheritance, ms per tick, the outputs."""
import contextlib
import io
import json
import os
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import perf_native  # noqa: E402

SCRIPT = """godot 100/100 [001] 10.000: 1 cycles:
\t55 GDScriptFunction::call(GDScriptInstance*, Variant const**, int, Callable::CallError&, GDScriptFunction::CallState*)+0x12 (/x/godot)
\t56 Node::_propagate(int)+0x1 (/x/godot)

godot 100/100 [001] 11.000: 1 cycles:
\t55 malloc+0x3 (/usr/lib/x86_64-linux-gnu/libc.so.6)
\t56 JPH::PhysicsSystem::Update(float)+0x1 (/x/godot)
\t57 GDScriptFunction::call(GDScriptInstance*)+0x1 (/x/godot)

WorkerThread 100/101 [002] 11.500: 1 cycles:
\t55 gs_sim::tick::h0123456789abcdef+0x3 (/x/libgs_sim.so)

godot 100/100 [001] 12.000: 1 cycles:
\t55 clear_page_erms+0x3 ([kernel.kallsyms])
\t56 Node::_propagate(int)+0x1 (/x/godot)

"""


class PerfNativeTest(unittest.TestCase):
    def run_tool(self, *extra):
        d = tempfile.mkdtemp()
        src = os.path.join(d, "s.txt")
        with open(src, "w") as f:
            f.write(SCRIPT)
        out = os.path.join(d, "out")
        with contextlib.redirect_stdout(io.StringIO()):
            rc = perf_native.main([src, "--out", out, "--freq", "100", "--hz", "1", *extra])
        self.assertEqual(rc, 0)
        with open(os.path.join(out, "summary.json")) as f:
            return out, json.load(f)

    def test_categories(self):
        out, s = self.run_tool()
        self.assertEqual(s["samples"], 4)
        cats = {c["name"]: c["samples"] for c in s["categories"]}
        # malloc under Jolt is Jolt's; the Rust symbol in a lib beside the game is rust; the page clear is kernel.
        self.assertEqual(cats.get("jolt"), 1)
        self.assertEqual(cats.get("gdscript"), 1)
        self.assertEqual(cats.get("rust"), 1)
        self.assertEqual(cats.get("kernel"), 1)
        # Two samples have a VM frame somewhere on the stack.
        self.assertEqual(s["gdscript_inclusive"]["samples"], 2)
        for name in ("stacks.folded", "flame.svg", "summary.md"):
            self.assertTrue(os.path.getsize(os.path.join(out, name)) > 0, name)

    def test_ms_per_tick(self):
        _, s = self.run_tool()
        # 4 samples at 100 Hz = 40 ms of CPU over a 2 s window at 1 tick/s: 20 ms per tick.
        self.assertAlmostEqual(s["window_s"], 2.0)
        self.assertAlmostEqual(s["cpu_ms_per_tick"], 20.0, places=2)

    def test_thread_filter(self):
        _, s = self.run_tool("--thread", "main")
        self.assertEqual(s["samples"], 3)
        self.assertNotIn("rust", {c["name"] for c in s["categories"]})


if __name__ == "__main__":
    unittest.main()
