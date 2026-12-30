class_name GSProfilerTree
extends RefCounted

## A call tree summed over a recording, rebuilt each frame from GSFrameCost's traced spans by time containment,
## under engine roots: frame > process | render | wait | physics > scripts | step (one scripts and step per tick).
## Paths are ";"-joined names, so [method folded] is flamegraph-ready as it is.

const ROOTS: Array[String] = ["frame", "physics", "scripts", "step", "process", "render", "wait"]
const FRAME := 0
const PHYSICS := 1
const SCRIPTS := 2
const STEP := 3
const PROCESS := 4
const RENDER := 5
const WAIT := 6
## Traced span names have keys from here up; below are [constant ROOTS].
const OFFSET := 16

var frames := 0
var paths := PackedStringArray()
var parents := PackedInt32Array()
var incl_us := PackedInt64Array()
var excl_us := PackedInt64Array()
var calls := PackedInt64Array()
var present := PackedInt64Array()
var max_us := PackedInt64Array()

## gs-sim's GSSimFrameTree: it does [method add_frame]'s work and holds the sums, copied into the arrays above when a
## report is read ([method _pull]). Without the library there is no tree.
var _native: Object = ClassDB.instantiate(&"GSSimFrameTree") if ClassDB.class_exists(&"GSSimFrameTree") else null
var _stale := false
var _span_names: Array = []


## Adds one frame. [param rec] is a GSHitchLog record (usec, events); [param ticks] the frame's physics ticks
## as pairs [tick start, scripts end] (0 when the end was not seen). Returns the frame flat as pid, incl, excl, calls.
func add_frame(rec: Dictionary, ticks: PackedInt64Array) -> PackedInt64Array:
	var w: PackedInt64Array = rec.get("usec", PackedInt64Array())
	if w.size() < 5 or w[0] <= 0 or w[4] <= w[0]:
		return PackedInt64Array()
	var ev: Dictionary = rec.get("events", {})
	_span_names = ev.get("names", _span_names)
	var events: PackedInt64Array = ev.get("events", PackedInt64Array())
	return PackedInt64Array() if _native == null else _add_native(w, events, ticks)


func _add_native(w: PackedInt64Array, events: PackedInt64Array, ticks: PackedInt64Array) -> PackedInt64Array:
	var flat: PackedInt64Array = _native.call(&"add_frame", w, events, ticks)  # perf-lint: allow dynamic_call gs-sim by name, once a recorded frame
	if flat.is_empty():
		return flat
	frames += 1
	_stale = true
	var known := paths.size()
	if int(_native.call(&"size")) > known:  # perf-lint: allow dynamic_call once a recorded frame
		var links: PackedInt64Array = _native.call(&"links", known)  # perf-lint: allow dynamic_call only when a new path appears
		for i in range(0, links.size(), 2):
			_name_node(links[i], links[i + 1])
	return flat


## Copies the native sums into the public arrays, if frames were added since the last time.
func _pull() -> void:
	if not _stale:
		return
	_stale = false
	incl_us = _native.call(&"totals", 0)  # perf-lint: allow dynamic_call when a report is read
	excl_us = _native.call(&"totals", 1)  # perf-lint: allow dynamic_call when a report is read
	calls = _native.call(&"totals", 2)  # perf-lint: allow dynamic_call when a report is read
	max_us = _native.call(&"totals", 3)  # perf-lint: allow dynamic_call when a report is read
	present = _native.call(&"totals", 4)  # perf-lint: allow dynamic_call when a report is read


func _name_node(ppid: int, key: int) -> void:
	var name := ROOTS[key] if key < OFFSET else String(_span_names[key - OFFSET]) if key - OFFSET < _span_names.size() else "?"
	var _a := paths.append(name if ppid < 0 else paths[ppid] + ";" + name)  # perf-lint: allow string_build once a new path
	var _b := parents.append(ppid)


## The [param p]th percentile (0..1) of node [param id]'s per-frame inclusive ms over every frame.
func percentile(id: int, p: float) -> float:
	var idx := clampi(int(p * (frames - 1)), 0, maxi(frames - 1, 0))
	var us: PackedInt64Array = _native.call(&"samples_of", id)  # perf-lint: allow dynamic_call when a report is read
	us.sort()
	var missed := frames - us.size()
	return 0.0 if idx < missed or us.is_empty() else us[mini(idx - missed, us.size() - 1)] / 1000.0


## The tree as rows in depth-first order, costliest child first: {path, name, depth, ms, self_ms, calls,
## p95_ms, max_ms, frames} with ms, self_ms and calls per frame. Nodes under [param min_ms] per frame are left out.
func rows(min_ms: float = 0.0) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	if frames == 0 or paths.is_empty():
		return out
	_pull()
	var kids := {}
	for id in paths.size():
		if parents[id] >= 0:
			var list: Array = kids.get(parents[id], [])
			list.append(id)
			kids[parents[id]] = list
	var todo: Array = [[0, 0]]
	while not todo.is_empty():
		var top: Array = todo.pop_back()
		var id: int = top[0]
		var ms := incl_us[id] / 1000.0 / frames
		if ms < min_ms and id != 0:
			continue
		out.append({"path": paths[id], "name": paths[id].get_slice(";", paths[id].count(";")), "depth": top[1],
			"ms": ms, "self_ms": excl_us[id] / 1000.0 / frames, "calls": float(calls[id]) / frames,
			"p95_ms": percentile(id, 0.95), "max_ms": max_us[id] / 1000.0, "frames": present[id]})
		var list: Array = kids.get(id, [])
		list.sort_custom(func(a: int, b: int) -> bool: return incl_us[a] < incl_us[b])
		for c: int in list:
			todo.append([c, int(top[1]) + 1])
	return out


## One frame from [method add_frame]'s flat value as rows {path, ms, self_ms, calls}, in path order.
func frame_rows(flat: PackedInt64Array) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for i in range(0, flat.size(), 4):
		out.append({"path": paths[flat[i]], "ms": flat[i + 1] / 1000.0, "self_ms": flat[i + 2] / 1000.0, "calls": flat[i + 3]})
	out.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return a.path < b.path)
	return out


## Folded stacks: "frame;physics;scripts;fc.physics 12345" per node, its exclusive microseconds over the recording.
## flamegraph.pl, speedscope and inferno read it as it is.
func folded() -> String:
	_pull()
	var lines := PackedStringArray()
	for id in paths.size():
		if excl_us[id] > 0:
			var _a := lines.append("%s %d" % [paths[id], excl_us[id]])
	return "\n".join(lines) + ("\n" if not lines.is_empty() else "")


## Queries seen in the tree by caller: {caller: {kind: {ms, calls}}}, the caller being the span a q.<kind> ran in.
func traced_queries() -> Dictionary:
	_pull()
	var out := {}
	for id in paths.size():
		var leaf := paths[id].get_slice(";", paths[id].count(";"))
		if not leaf.begins_with("q.") or parents[id] < 0:
			continue
		var p := paths[parents[id]]
		var caller := p.get_slice(";", p.count(";"))
		var by_kind: Dictionary = out.get(caller, {})
		var row: Dictionary = by_kind.get(leaf.substr(2), {"ms": 0.0, "calls": 0})
		row.ms += incl_us[id] / 1000.0
		row.calls += calls[id]
		by_kind[leaf.substr(2)] = row
		out[caller] = by_kind
	return out
