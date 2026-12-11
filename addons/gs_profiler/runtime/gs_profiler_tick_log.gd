class_name GSProfilerTickLog
extends Node

## One `TICK_HIST {...}` log line every `seconds` of the tick cost a server really pays: the wall time from the start of a physics tick to the end of every script's
## _physics_process (GSProfilerTicks stamps both), p50/p95/p99/max in ms, beside the interval between tick starts (pacing) and how many ticks ran longer than the tick is.
## The perf report's frame time is the idle frame of a headless server (5 nodes, 6.9 ms of sleeping in run #97); this line is the cost of the sim tick itself, without a recording.
## Cvar `profiler_tick_log` (env GS_PROFILER_TICK_LOG, `--profiler-tick-log N`): seconds between lines, 0 = off, -1 (default) = 30 on a headless or dedicated server, off elsewhere.

const CHANNEL := "gs.profiler"
const AUTO_SECONDS := 30.0

var seconds := 30.0
var _ticks: GSProfilerTicks = null
var _last_line := {}


func _init() -> void:
	name = "GSProfilerTickLog"
	process_mode = Node.PROCESS_MODE_ALWAYS


## Adds the log under [param parent] when [param configured] (the profiler_tick_log cvar) and this process ask for it.
static func start(parent: Node, configured: float) -> void:
	var secs := resolve_seconds(configured, headless_server())
	if secs <= 0.0:
		return
	var node := GSProfilerTickLog.new()
	node.seconds = secs
	parent.add_child(node)


func _ready() -> void:
	_ticks = GSProfilerTicks.new()
	add_child(_ticks)
	var timer := Timer.new()
	timer.wait_time = maxf(seconds, 1.0)
	timer.autostart = true
	var _c := timer.timeout.connect(emit_line)
	add_child(timer)


## The seconds a config value asks for here: its own when positive, the auto rule for -1, 0 for off.
static func resolve_seconds(configured: float, headless_server: bool) -> float:
	if configured < 0.0:
		return AUTO_SECONDS if headless_server else 0.0
	return configured


static func headless_server() -> bool:
	return OS.has_feature("dedicated_server") or DisplayServer.get_name() == "headless"


## p50, p95, p99 and max of [param values_ms] (any order), rounded to 0.01 ms; zeros for no values.
static func stats(values_ms: PackedFloat64Array) -> Dictionary:
	var n := values_ms.size()
	if n == 0:
		return {"p50": 0.0, "p95": 0.0, "p99": 0.0, "max": 0.0}
	var v := values_ms
	v.sort()
	return {"p50": snappedf(v[mini(n - 1, int(n * 0.50))], 0.01), "p95": snappedf(v[mini(n - 1, int(n * 0.95))], 0.01),
		"p99": snappedf(v[mini(n - 1, int(n * 0.99))], 0.01), "max": snappedf(v[n - 1], 0.01)}


## The line's payload from stamp pairs (start, scripts end; an end of 0 was not seen) at [param tick_hz].
static func summarize(stamps: PackedInt64Array, tick_hz: float) -> Dictionary:
	var cost := PackedFloat64Array()
	var gap := PackedFloat64Array()
	var period_ms := 1000.0 / maxf(tick_hz, 1.0)
	var over := 0
	var i := 0
	while i + 1 < stamps.size():
		var start := stamps[i]
		var stop := stamps[i + 1]
		if stop > start:
			var ms := (stop - start) / 1000.0
			var _a := cost.append(ms)
			if ms > period_ms:
				over += 1
		if i >= 2 and start > stamps[i - 2]:
			var _b := gap.append((start - stamps[i - 2]) / 1000.0)
		i += 2
	return {"ticks": cost.size(), "tick_hz": tick_hz, "tick_ms": stats(cost), "interval_ms": stats(gap), "over_period": over}


## The last summary logged (empty before the first).
func last_line() -> Dictionary:
	return _last_line


## Logs the line for the ticks since the last one and returns its payload.
func emit_line() -> Dictionary:
	var stamps := _ticks.take()
	# The newest pair may still be open (its end not stamped yet): leave it out.
	if stamps.size() >= 2 and stamps[stamps.size() - 1] == 0:
		stamps.resize(stamps.size() - 2)
	_last_line = summarize(stamps, float(Engine.physics_ticks_per_second))
	GSLog.info(CHANNEL, "TICK_HIST %s" % JSON.stringify(_last_line))
	return _last_line
