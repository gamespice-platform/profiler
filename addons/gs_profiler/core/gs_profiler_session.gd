class_name GSProfilerSession
extends RefCounted

## The deep half of one recording: the call tree, physics ticks per frame, engine monitors, physics queries
## per system, the worst frames whole and the profiler's own cost. [method add] takes each frame,
## [method to_report] gives the report keys version 2 adds.

## Engine monitors read every frame: report name, monitor, scale.
## time_process, time_physics and time_navigation are the engine's slowest frame of the last second, refreshed once a second (Main::iteration process_max), not a per-frame cost: their average is far above the frame phases.
const MONITORS: Array = [
	["time_process_ms", Performance.TIME_PROCESS, 1000.0],
	["time_physics_ms", Performance.TIME_PHYSICS_PROCESS, 1000.0],
	["time_navigation_ms", Performance.TIME_NAVIGATION_PROCESS, 1000.0],
	["physics_3d_active", Performance.PHYSICS_3D_ACTIVE_OBJECTS, 1.0],
	["physics_3d_pairs", Performance.PHYSICS_3D_COLLISION_PAIRS, 1.0],
	["physics_3d_islands", Performance.PHYSICS_3D_ISLAND_COUNT, 1.0],
	["draw_calls", Performance.RENDER_TOTAL_DRAW_CALLS_IN_FRAME, 1.0],
	["objects_drawn", Performance.RENDER_TOTAL_OBJECTS_IN_FRAME, 1.0],
	["primitives", Performance.RENDER_TOTAL_PRIMITIVES_IN_FRAME, 1.0],
	["objects", Performance.OBJECT_COUNT, 1.0],
	["nodes", Performance.OBJECT_NODE_COUNT, 1.0],
	["orphan_nodes", Performance.OBJECT_ORPHAN_NODE_COUNT, 1.0],
	["static_mb", Performance.MEMORY_STATIC, 1.0 / 1048576.0],
	["video_mb", Performance.RENDER_VIDEO_MEM_USED, 1.0 / 1048576.0],
	["texture_mb", Performance.RENDER_TEXTURE_MEM_USED, 1.0 / 1048576.0],
	["buffer_mb", Performance.RENDER_BUFFER_MEM_USED, 1.0 / 1048576.0],
]
const PHASES: Array[String] = ["physics", "script", "render", "wait"]
## Read with [member render_detail]: report name, monitor, scale.
const RENDER_MONITORS: Array = [
	["resources", Performance.OBJECT_RESOURCE_COUNT, 1.0],
]
## Monitors whose first-to-last change the report gives as growth.
const GROWTH: Array[String] = ["nodes", "objects", "orphan_nodes", "resources", "static_mb", "video_mb", "texture_mb", "buffer_mb"]
## A timeline frame is flagged when it is this many times the running average and at least FLAG_MIN_MS above it.
const FLAG_X := GSProfilerReportText.FLAG_X
const FLAG_MIN_MS := 2.0
## Flagged frames kept, the slowest when there are more.
const FLAG_KEEP := 200

var tree := GSProfilerTree.new()
## Read [constant MONITORS] each frame.
var monitors := true
## Frames kept whole, worst first.
var worst_keep := 5
## Keep each frame's time and flag frames that jump above the running average ([member GSProfilerConfig.timeline]).
var timeline := false
## Budget in ms; a timeline frame over it is always flagged.
var budget_ms := 33.0
## Read [constant RENDER_MONITORS] and the draw split of [member viewport] each frame.
var render_detail := false
var viewport := RID()
## Counted each frame: [{group, prefix, count: Callable}] ([method GSProfiler.add_counter]).
var counters: Array[Dictionary] = []
## Read render cpu and gpu ms of [member viewport] each frame, without the rest of [member render_detail].
var render_time := false
## What costs are divided by (players): {name, count: Callable}, read each frame; empty is none.
var unit: Dictionary = {}
## Nodes that entered and left the tree while recording ([GSProfiler] counts them).
var nodes_added := 0
var nodes_removed := 0
## Totals a game counted through [GSProfilerCounts]: {name: total}.
var counts: Dictionary = {}

## gs-sim's GSSimFrameLog: it takes each frame and holds the columns and sums, copied into the variables below when a
## report is read ([method _read_log]). Without the library a recording has no frames.
var _log: Object = ClassDB.instantiate(&"GSSimFrameLog") if ClassDB.class_exists(&"GSSimFrameLog") else null
## The names of the log's columns, in order.
var _names := PackedStringArray()
var _worst: Array[Dictionary] = []
var _flagged: Array[Dictionary] = []

var _frame_ms := PackedFloat32Array()
var _phase_ms: Dictionary[String, PackedFloat32Array] = {}
var _mon: Dictionary[String, PackedFloat32Array] = {}
var _ticks_hist := {}
var _ticks := 0
var _catch_up := 0
var _spiral := 0
var _queries := {}
var _spans := 0
var _overhead_us := 0
var _overhead_max_us := 0
var _t := PackedFloat32Array()
var _counts: Array[PackedFloat32Array] = []
var _units := PackedFloat32Array()
## Objects, resources and static bytes: what each grew by, then its net change.
var _churn := PackedFloat64Array([0.0, 0.0, 0.0, 0.0, 0.0, 0.0])


## Call after setting the members above, before the first [method add].
func begin() -> void:
	if _log == null:
		return
	var ids := PackedInt64Array()
	var scales := PackedFloat64Array()
	_names = PackedStringArray()
	if monitors:
		for m: Array in MONITORS:
			var _n := _names.append(m[0])
			var _i := ids.append(m[1])
			var _s := scales.append(m[2])
	if render_detail:
		for m: Array in RENDER_MONITORS:
			var _i := ids.append(m[1])
			var _s := scales.append(m[2])
		_names.append_array(render_detail_keys())
	elif render_time:
		_names.append_array(["render_cpu_ms", "render_gpu_ms"])
	if (render_detail or render_time) and viewport.is_valid():
		RenderingServer.viewport_set_measure_render_time(viewport, true)
	# The unit's count goes last.
	var count := counters.map(func(c: Dictionary) -> Variant: return c.count)
	if not unit.is_empty():
		count.append(unit.count)
	_log.call(&"begin", ids, scales, 2 if render_detail else (1 if render_time else 0), viewport, count)
	if timeline:
		_log.call(&"flag_frames", budget_ms, FLAG_X, FLAG_MIN_MS)
	_log.call(&"keep_above", -INF if worst_keep > 0 else INF)


## The monitor names [member render_detail] adds.
static func render_detail_keys() -> PackedStringArray:
	var out := PackedStringArray()
	for m: Array in RENDER_MONITORS:
		out.append(m[0])
	out.append_array(["draws_visible", "draws_shadow", "draws_canvas", "primitives_visible", "primitives_shadow",
		"objects_visible", "objects_shadow", "render_cpu_ms", "render_gpu_ms"])
	return out


## Adds one GSHitchLog record and the physics ticks stamped in its window ([method GSProfilerTicks.take]).
func add(rec: Dictionary, ticks: PackedInt64Array) -> void:
	if _log == null:
		return
	var flags: int = _log.call(&"add", rec, ticks.size() / 2)  # perf-lint: allow dynamic_call gs-sim by name, once a recorded frame
	var flat := tree.add_frame(rec, ticks)
	if flags & 1:
		_add_timeline(rec, flat)
	if flags & 2:
		_keep_worst(rec, ticks.size() / 2, flat)


## Charges the profiler's own work since [param from_usec] to the recording and returns it in microseconds.
func add_overhead(from_usec: int) -> int:
	return 0 if _log == null else _log.call(&"charge", from_usec)  # perf-lint: allow dynamic_call gs-sim by name, once a recorded frame


## Copies what the log holds into the variables the report is built from.
func _read_log() -> void:
	if _log == null:
		return
	_frame_ms = _log.call(&"frames", 0)
	_t = _log.call(&"frames", 1)
	for i in PHASES.size():
		_phase_ms[PHASES[i]] = _log.call(&"frames", 2 + i)
	for i in _names.size():
		_mon[_names[i]] = _log.call(&"column", i)
	_counts.clear()
	for i in counters.size():
		_counts.append(_log.call(&"counted", i))
	_units = _log.call(&"counted", counters.size())
	var sums: Variant = _log.call(&"sums")
	_ticks = sums.ticks
	_ticks_hist = sums.histogram
	_catch_up = sums.catch_up
	_spiral = sums.spiral
	_spans = sums.spans
	_overhead_us = sums.overhead_us
	_overhead_max_us = sums.overhead_max_us
	_queries = _log.call(&"queries")
	_churn = _log.call(&"churn")


## The report keys this session adds: frame_stats, tree, worst_frames, monitors, queries, traced_queries,
## physics_ticks, overhead and growth, plus timeline and groups when those are on. [param min_tree_ms] leaves out tree nodes cheaper than that per frame.
func to_report(min_tree_ms: float = 0.001) -> Dictionary:
	_read_log()
	var frames := maxi(_frame_ms.size(), 1)
	var stats := {"frame": stats_of(_frame_ms)}
	for p in PHASES:
		stats[p] = stats_of(_phase_ms.get(p, PackedFloat32Array()))
	var mon := {}
	for k: String in _mon:
		if not _mon[k].is_empty():
			mon[k] = stats_of(_mon[k])
	var q_rows: Array = []
	for sys: String in _queries:
		for kind: String in _queries[sys]:
			var r: Dictionary = _queries[sys][kind]
			q_rows.append({"system": sys, "kind": kind, "ms": r.ms, "calls": r.calls, "worst_ms": r.worst_ms,
				"ms_per_frame": r.ms / frames, "calls_per_frame": float(r.calls) / frames,
				"calls_per_tick": float(r.calls) / maxi(_ticks, 1), "us_per_call": r.ms * 1000.0 / maxi(r.calls, 1)})
	q_rows.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return a.ms > b.ms)
	var hist := {}
	for k: int in _ticks_hist:
		hist[str(k)] = _ticks_hist[k]
	var wall_s := 0.0
	for v in _frame_ms:
		wall_s += v / 1000.0
	var dropped := maxi(int(round(wall_s * Engine.physics_ticks_per_second)) - _ticks, 0)
	var out := {
		"native_split": GSProfilerCounts.Lanes.last(),
		"frame_stats": stats,
		"tree": tree.rows(min_tree_ms),
		"worst_frames": _worst,
		"monitors": mon,
		"queries": q_rows,
		"traced_queries": tree.traced_queries(),
		"physics_ticks": {"ticks": _ticks, "per_second": Engine.physics_ticks_per_second,
			"max_per_frame": Engine.max_physics_steps_per_frame, "per_frame": float(_ticks) / frames,
			"histogram": hist, "catch_up_frames": _catch_up, "spiral_frames": _spiral,
			"wall_s": wall_s, "ticks_per_sec": float(_ticks) / maxf(wall_s, 0.001), "dropped_ticks": dropped},
		"overhead": {"on_frame_avg_ms": _overhead_us / 1000.0 / frames, "on_frame_max_ms": _overhead_max_us / 1000.0,
			"spans_per_frame": float(_spans) / frames, "trace": _spans > 0},
		"growth": _growth(),
	}
	out["engine"] = _engine(q_rows, frames)
	if not unit.is_empty():
		out["unit"] = {"name": String(unit.get("name", "")), "count": stats_of(_units)}
	if timeline:
		out["timeline"] = _timeline_report()
	if not counters.is_empty():
		var g: Array = []
		for i in counters.size():
			g.append({"group": counters[i].group, "prefix": counters[i].prefix, "count": stats_of(_counts[i] if i < _counts.size() else PackedFloat32Array())})
		out["groups"] = g
	return out


## Engine work no span names, per tick: queries, nodes entering and leaving the tree, and the growth of objects,
## resources and static memory summed over the frames it grew in (a floor for what was created; a frame that
## frees as much as it makes shows none). Signal emits and single allocations are not counted by a release engine.
func _engine(q_rows: Array, frames: int) -> Dictionary:
	var ticks := maxf(float(_ticks), 1.0)
	var q_calls := 0.0
	var q_ms := 0.0
	for r: Dictionary in q_rows:
		q_calls += float(r.calls)
		q_ms += float(r.ms)
	var named := {}
	for k: Variant in counts:
		var total := float(counts[k])
		named[String(k)] = {"total": total, "per_tick": total / ticks, "per_frame": total / maxf(float(frames), 1.0)}
	return {
		"ticks": _ticks, "frames": frames,
		"queries_per_tick": q_calls / ticks, "query_ms_per_tick": q_ms / ticks,
		"query_us_per_call": q_ms * 1000.0 / maxf(q_calls, 1.0),
		"nodes_added": nodes_added, "nodes_removed": nodes_removed,
		"nodes_added_per_tick": nodes_added / ticks, "nodes_removed_per_tick": nodes_removed / ticks,
		"objects_grown_per_tick": _churn[0] / ticks, "objects_net": _churn[3],
		"resources_grown_per_tick": _churn[1] / ticks, "resources_net": _churn[4],
		"static_kb_grown_per_tick": _churn[2] / 1024.0 / ticks, "static_kb_net": _churn[5] / 1024.0,
		"static_peak_mb": OS.get_static_memory_peak_usage() / 1048576.0,
		"counts": named,
		"not_counted": "signal emits and single allocations: the engine counts neither in a release build; a game reports them with GSProfilerCounts.add",
	}


## Fills each [code]groups[/code] row of a built report with the systems under its prefix and their cost per unit.
static func attach_group_systems(report: Dictionary) -> void:
	for g: Dictionary in report.get("groups", []):
		var rows: Array = []
		var units := maxf(float((g.count as Dictionary).get("avg", 0.0)), 0.0)
		if String(g.prefix) != "":
			for s: Dictionary in report.get("systems", []):
				if String(s.system).begins_with(g.prefix):
					var ms := float(s.get("ms_per_frame", 0.0))
					rows.append({"system": s.system, "ms_per_frame": ms, "calls_per_frame": float(s.get("calls", 0)) / maxf(float(report.get("frames", 0)), 1.0),
						"us_per_unit": ms * 1000.0 / units if units > 0.0 else 0.0})
		g["systems"] = rows


## The recording's tree as folded stacks for a flamegraph.
func folded() -> String:
	return tree.folded()


## {min, avg, p50, p95, p99, max} of [param values], or zeros when empty.
static func stats_of(values: PackedFloat32Array) -> Dictionary:
	if values.is_empty():
		return {"min": 0.0, "avg": 0.0, "p50": 0.0, "p95": 0.0, "p99": 0.0, "max": 0.0}
	var s := values.duplicate()
	s.sort()
	var total := 0.0
	for v in s:
		total += v
	return {"min": s[0], "avg": total / s.size(), "p50": GSProfilerReport.percentile(s, 0.5),
		"p95": GSProfilerReport.percentile(s, 0.95), "p99": GSProfilerReport.percentile(s, 0.99), "max": s[-1]}


## Keeps a frame the log flagged, with its costliest tree nodes and systems.
func _add_timeline(rec: Dictionary, flat: PackedInt64Array) -> void:
	var ms: float = rec.get("ms", 0.0)
	if _flagged.size() >= FLAG_KEEP:
		var low := 0
		for i in _flagged.size():
			if float(_flagged[i].ms) < float(_flagged[low].ms):
				low = i
		if float(_flagged[low].ms) >= ms:
			return
		_flagged.remove_at(low)
	var rows := tree.frame_rows(flat)
	rows.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return a.self_ms > b.self_ms)
	var top: Array = []
	for r: Dictionary in rows.slice(0, 5):
		top.append({"path": r.path, "self_ms": snappedf(r.self_ms, 0.001), "ms": snappedf(r.ms, 0.001)})
	var systems: Array = []
	var sys: Dictionary = rec.get("systems", {})
	for k: Variant in sys:
		systems.append({"system": String(k), "ms": snappedf(float(sys[k].get("ms", 0.0)), 0.001)})
	systems.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return a.ms > b.ms)
	var avg: float = _log.call(&"average_before")  # perf-lint: allow dynamic_call gs-sim by name, once a flagged frame
	var e := {"t": rec.get("t", 0.0), "ms": ms, "avg_ms": snappedf(avg, 0.01), "top": top, "systems": systems.slice(0, 5)}
	for p in PHASES:
		e[p] = rec.get(p, 0.0)
	_flagged.append(e)


func _timeline_report() -> Dictionary:
	var secs: Array = []
	var flagged := _flagged.duplicate()
	flagged.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return a.t < b.t)
	if _t.is_empty():
		return {"t0": 0.0, "frame_ms": [], "seconds": secs, "flagged": flagged}
	var t0 := _t[0]
	var cur := -1
	var row := {}
	for i in _t.size():
		var s := int(_t[i] - t0)
		if s != cur:
			if not row.is_empty():
				secs.append(_close_second(row))
			cur = s
			row = {"s": s, "frames": 0, "sum": 0.0, "max_ms": 0.0, "physics": 0.0, "script": 0.0, "render": 0.0, "wait": 0.0, "flagged": 0}
		var ms := _frame_ms[i] if i < _frame_ms.size() else 0.0
		row.frames += 1
		row.sum += ms
		row.max_ms = maxf(row.max_ms, ms)
		for p in PHASES:
			row[p] += _phase_ms[p][i]
	secs.append(_close_second(row))
	for f: Dictionary in flagged:
		var s := int(float(f.t) - t0)
		for r: Dictionary in secs:
			if r.s == s:
				r.flagged += 1
	var frame_ms: Array = []
	for v in _frame_ms:
		frame_ms.append(snappedf(v, 0.01))
	return {"t0": t0, "frame_ms": frame_ms, "seconds": secs, "flagged": flagged}


static func _close_second(row: Dictionary) -> Dictionary:
	var n := maxf(float(row.frames), 1.0)
	var out := {"s": row.s, "frames": row.frames, "avg_ms": row.sum / n, "max_ms": row.max_ms, "flagged": row.flagged}
	for p in PHASES:
		out[p] = float(row[p]) / n
	return out


func _growth() -> Dictionary:
	var out := {}
	if _frame_ms.is_empty():
		return out
	var secs := 0.0
	for v in _frame_ms:
		secs += v / 1000.0
	for k in GROWTH:
		var arr: PackedFloat32Array = _mon.get(k, PackedFloat32Array())
		if arr.is_empty():
			continue
		var first := arr[0]
		var last := arr[-1]
		out[k] = {"first": first, "last": last, "delta": last - first, "per_min": (last - first) * 60.0 / maxf(secs, 0.001),
			"max": stats_of(arr)["max"]}
	return out


## Keeps a frame longer than the shortest one kept, whole.
func _keep_worst(rec: Dictionary, ticks: int, flat: PackedInt64Array) -> void:
	var mon := {}
	if monitors:
		var now: PackedFloat32Array = _log.call(&"last_columns")  # perf-lint: allow dynamic_call gs-sim by name, once a kept frame
		for i in now.size():
			mon[_names[i]] = now[i]
	var entry := {"t": rec.get("t", 0.0), "ms": rec.get("ms", 0.0), "ticks": ticks, "tree": tree.frame_rows(flat),
		"queries": (rec.get("queries", {}) as Dictionary).duplicate(true), "monitors": mon}
	for p in PHASES:
		entry[p] = rec.get(p, 0.0)
	_worst.append(entry)
	_worst.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return a.ms > b.ms)
	_worst.resize(mini(_worst.size(), worst_keep))
	_log.call(&"keep_above", _worst[-1].ms if _worst.size() == worst_keep else -INF)  # perf-lint: allow dynamic_call gs-sim by name, once a kept frame
