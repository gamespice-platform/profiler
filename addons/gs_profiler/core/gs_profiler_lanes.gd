extends RefCounted

## What ran in native code and what ran in script during a recording: the report's [code]native_split[/code].
## A game or an addon registers a source once ([method add_source]); it is asked for running totals at the recording's
## start and end only, so a lane pays nothing beyond the counters it keeps anyway. No class_name: preload it by path.

const NativeCalls := preload("gs_profiler_native_calls.gd")
## Native methods listed, most called first.
const TOP_METHODS := 40

## Counts every gs-sim method's calls too while a recording runs (a lock and a map entry per call).
static var count_methods := true

static var _sources: Dictionary[String, Callable] = {}
static var _start: Dictionary[String, Dictionary] = {}
static var _last: Dictionary = {}
static var _held: Dictionary[String, int] = {}
static var _frame0: int = 0
static var _tick0: int = 0
static var _counting := false


## Registers [param rows] under [param key] (the same key again replaces it). It answers one Dictionary per lane:
## [code]{lane, native, script, usec, why}[/code]. native and script are running totals of calls, usec (optional) the running
## total of microseconds inside the native calls, why (optional) the reasons a call may run in script now, as strings.
static func add_source(key: String, rows: Callable) -> void:
	_sources[key] = rows


static func remove_source(key: String) -> void:
	_sources.erase(key)


## Remembers every lane's totals and starts the native method counter. One already running is left to its owner.
static func begin() -> void:
	_start = {}
	for row in _read():
		_start[String(row["lane"])] = row
	_last = {}
	_held = {}
	_frame0 = Engine.get_process_frames()
	_tick0 = Engine.get_physics_frames()
	_counting = count_methods and not NativeCalls.running() and NativeCalls.begin()


## The split since [method begin], kept for [method last]; the recording goes on.
static func peek() -> Dictionary:
	if _counting:
		_drain()
	_last = _split()
	return _last


## [method peek], and the native method counter stops.
static func end() -> Dictionary:
	if _counting:
		_hold(NativeCalls.end())
	_last = _split()
	_counting = false
	return _last


## The last split [method peek] or [method end] made; empty before one.
# hot-script: rules runs at load, on an event or for tools. Per-tick work here: WRITE IT IN RUST.
static func last() -> Dictionary:
	return _last


static func _read() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for key in _sources:
		var source := _sources[key]
		if not source.is_valid():
			continue
		var rows: Variant = source.call()
		if rows is Array:
			for row: Variant in rows:
				if row is Dictionary and (row as Dictionary).has("lane"):
					out.append(row)
	return out


## The counter hands its counts over and starts again, so what a look takes is held for the end.
static func _drain() -> void:
	_hold(NativeCalls.end())
	_counting = NativeCalls.begin()


static func _hold(rows: Array[Dictionary]) -> void:
	for row in rows:
		var name := String(row["name"])
		_held[name] = _held.get(name, 0) + int(row["calls"])


static func _split() -> Dictionary:
	var ticks := maxi(Engine.get_physics_frames() - _tick0, 1)
	var lanes: Array[Dictionary] = []
	var fell_back: Array[String] = []
	for row in _read():
		var lane := String(row["lane"])
		var was: Dictionary = _start.get(lane, {})
		var native := _since(row, was, "native")
		var script := _since(row, was, "script")
		var why := PackedStringArray()
		for reason: Variant in row.get("why", []):
			why.append(String(reason))
		var out := {"lane": lane, "native": native, "script": script, "native_per_tick": float(native) / ticks,
			"script_per_tick": float(script) / ticks, "why": Array(why)}
		if row.has("usec"):
			var usec := _since(row, was, "usec")
			out["native_ms"] = usec / 1000.0
			out["native_ms_per_tick"] = usec / 1000.0 / ticks
		lanes.append(out)
		if script > 0:
			fell_back.append("%s: %d of %d calls in script: %s" % [lane, script, native + script,
				"; ".join(why) if not why.is_empty() else "no reason given by the lane"])
		elif native == 0 and not why.is_empty():
			fell_back.append("%s: not run natively: %s" % [lane, "; ".join(why)])
	var methods := NativeCalls.rows(_held, Engine.get_process_frames() - _frame0)
	if methods.size() > TOP_METHODS:
		methods.resize(TOP_METHODS)
	return {"library": NativeCalls.available(), "ticks": ticks, "lanes": lanes, "fell_back": fell_back, "native_calls": methods}


## A total that went back was reset during the recording: what it holds now is what is known.
static func _since(row: Dictionary, was: Dictionary, key: String) -> int:
	var now := int(row.get(key, 0))
	var before := int(was.get(key, 0))
	return now - before if now >= before else now


## The text report's section of [param split]; nothing when a report has none.
static func lines(split: Dictionary) -> PackedStringArray:
	var out := PackedStringArray()
	if split.is_empty():
		return out
	out.append("")
	out.append("Native vs script (%d ticks):" % int(split.get("ticks", 0)))
	if not bool(split.get("library", false)):
		out.append("  the gs-sim library is not loaded or has no call counter")
	var lanes: Array = split.get("lanes", [])
	if lanes.is_empty():
		out.append("  no lanes registered by this game")
	else:
		out.append("  %-26s %10s %10s %8s %12s" % ["lane", "native", "script", "native%", "native ms/t"])
	for row: Dictionary in lanes:
		var native := int(row.get("native", 0))
		var all := native + int(row.get("script", 0))
		out.append("  %-26s %10d %10d %8s %12s" % [String(row.get("lane", "")).left(26), native, int(row.get("script", 0)),
			"%.1f" % (100.0 * native / all) if all > 0 else "-",
			"%.4f" % float(row["native_ms_per_tick"]) if row.has("native_ms_per_tick") else "-"])
	var fell: Array = split.get("fell_back", [])
	out.append("Fell back to script:" if not fell.is_empty() else "Fell back to script: nothing the lanes counted")
	for line: Variant in fell:
		out.append("  " + String(line))
	var methods: Array = split.get("native_calls", [])
	if not methods.is_empty():
		out.append("Native methods called most:")
	for row: Dictionary in methods:
		out.append("  %10.2f/frame  %s" % [float(row.get("per_frame", 0.0)), String(row.get("name", ""))])
	return out
