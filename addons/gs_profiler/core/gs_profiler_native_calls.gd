class_name GSProfilerNativeCalls
extends RefCounted

## Calls per frame per native GameSpice Sim method ("Class.method"), to see where many tiny script-to-Rust calls cost more than the work they do.
## The counter lives in the gs_sim library (GSSimCalls); this asks it by name, so it does nothing without the library (web, no build).
## Off by default and free while off: the library tests one relaxed atomic per call. [method begin] starts counting, [method frame] marks one frame, [method end] reports.

const NATIVE_CLASS := &"GSSimCalls"

static var _frames: int = 0
static var _running: bool = false


## True when the gs_sim library is loaded and has the counter.
static func available() -> bool:
	return ClassDB.class_exists(NATIVE_CLASS)


## Whether a count runs.
static func running() -> bool:
	return _running


## Starts counting from zero; false without the library.
static func begin() -> bool:
	if not available():
		return false
	ClassDB.class_call_static(NATIVE_CLASS, &"take")
	ClassDB.class_call_static(NATIVE_CLASS, &"set_enabled", true)
	_frames = 0
	_running = true
	return true


## Marks one frame counted; call once per frame while running.
static func frame() -> void:
	if _running:
		_frames += 1


## Stops counting and returns the [param top] most called methods (0 = all), most first: [{name, calls, per_frame}].
static func end(top: int = 0) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	if not _running:
		return out
	_running = false
	ClassDB.class_call_static(NATIVE_CLASS, &"set_enabled", false)
	var counts: Dictionary = ClassDB.class_call_static(NATIVE_CLASS, &"take")
	out = rows(counts, _frames)
	if top > 0 and out.size() > top:
		out.resize(top)
	return out


## {name: calls} as rows sorted by calls (then name), per frame over [param frames] (at least 1).
static func rows(counts: Dictionary, frames: int) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var n := maxi(frames, 1)
	for k: Variant in counts:
		var calls := int(counts[k])
		out.append({"name": String(k), "calls": calls, "per_frame": float(calls) / float(n)})
	out.sort_custom(_more_calls)
	return out


## One line per row: "  12.50/frame  GSSimFigureBatch.restore".
static func text(rows_in: Array[Dictionary]) -> String:
	var lines := PackedStringArray()
	for r: Dictionary in rows_in:
		lines.append("%10.2f/frame  %s" % [float(r.per_frame), String(r.name)])
	return "\n".join(lines)


static func _more_calls(a: Dictionary, b: Dictionary) -> bool:
	if int(a.calls) != int(b.calls):
		return int(a.calls) > int(b.calls)
	return String(a.name) < String(b.name)
