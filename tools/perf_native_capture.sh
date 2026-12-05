#!/usr/bin/env bash
# Samples every native stack (engine, GDScript VM, Jolt, Rust libraries, kernel) of a running Godot command with Linux perf, for
# tools/perf_native.py. Run it on the box that runs the game (a GPU box: `gpu.sh exec bash tools/perf_native_capture.sh ...`
# after syncing it there, or over ssh):
#   perf_native_capture.sh --out DIR [--freq 499] [--delay 20] [--seconds 60] [--callgraph fp|dwarf|lbr] -- COMMAND...
# It starts COMMAND, waits --delay s (the game's warmup), records --seconds s of its pid and all its threads, then waits for
# COMMAND to end and writes DIR/perf.data, DIR/run.log (COMMAND's output) and DIR/capture.json (rate, window, perf's own
# lost/overhead counts). For named engine frames run COMMAND with an engine built with symbols and frame pointers (gs-profiler
# docs/deep-mode.md); the shipped template is stripped. A release export runs with that binary as
#   <symbols template> --main-pack <export>/game.pck --headless -- <args>
# perf needs kernel.perf_event_paranoid <= 2 (1 for kernel frames); this script reads it and refuses, it never changes it.
# --callgraph fp is cheapest and needs frame pointers (Godot built with -fno-omit-frame-pointer); dwarf copies 8 KB of stack
# per sample (overhead ~10x, use --freq 99); lbr is Intel's last-branch call stack (user frames only, short).
set -euo pipefail

out="" freq=499 delay=20 seconds=60 cg=fp
while [[ $# -gt 0 ]]; do
	case $1 in
		--out) out=$2; shift 2 ;;
		--freq) freq=$2; shift 2 ;;
		--delay) delay=$2; shift 2 ;;
		--seconds) seconds=$2; shift 2 ;;
		--callgraph) cg=$2; shift 2 ;;
		--) shift; break ;;
		*) echo "perf_native_capture: unknown option $1" >&2; exit 2 ;;
	esac
done
[[ -n $out && $# -gt 0 ]] || { sed -n '5p' "$0" >&2; exit 2; }
command -v perf >/dev/null || { echo "perf_native_capture: perf is not installed" >&2; exit 2; }
par=$(cat /proc/sys/kernel/perf_event_paranoid)
(( par <= 2 )) || { echo "perf_native_capture: kernel.perf_event_paranoid is $par; needs <= 2 (root: sysctl kernel.perf_event_paranoid=1, restore after)" >&2; exit 3; }
mkdir -p "$out"
case $cg in
	fp) cgargs=(--call-graph fp) ;;
	dwarf) cgargs=(--call-graph dwarf,8192) ;;
	lbr) cgargs=(--call-graph lbr) ;;
	*) echo "perf_native_capture: --callgraph fp|dwarf|lbr" >&2; exit 2 ;;
esac

"$@" > "$out/run.log" 2>&1 &
pid=$!
sleep "$delay"
kill -0 "$pid" 2>/dev/null || { echo "perf_native_capture: the command ended before the delay; tail of $out/run.log:" >&2; tail -15 "$out/run.log" >&2; exit 1; }
t0=$(date +%s.%N)
perf record -F "$freq" "${cgargs[@]}" -p "$pid" -o "$out/perf.data" -- sleep "$seconds" > "$out/perf-record.log" 2>&1 || true
t1=$(date +%s.%N)
rc=0
wait "$pid" || rc=$?
lost=$(command grep -aoE 'lost [0-9]+|[0-9]+ lost' "$out/perf-record.log" | command grep -oE '[0-9]+' | head -1 || true)
size=$(stat -c %s "$out/perf.data" 2>/dev/null || echo 0)
printf '{"freq": %s, "callgraph": "%s", "delay_s": %s, "window_s": %.2f, "paranoid": %s, "exit": %s, "lost": %s, "perf_data_bytes": %s}\n' \
	"$freq" "$cg" "$delay" "$(awk -v a="$t0" -v b="$t1" 'BEGIN {print b - a}')" "$par" "$rc" "${lost:-0}" "$size" > "$out/capture.json"
cat "$out/capture.json"
