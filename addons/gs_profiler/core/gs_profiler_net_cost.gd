class_name GSProfilerNetCost
extends RefCounted

## Network bytes per message class, reported under the perf report's [code]network.by_class[/code]; Source's net_graph and [code]net_showmsg[/code] answer the same question.
## The sender or receiver says what a message is: [code]GSProfilerNetCost.add(&"snapshot", GSProfilerNetCost.OUT, packet.size())[/code]. Main thread only; one bool test while no recording runs.

const IN := 0
const OUT := 1

## True while a recording runs; [method add] does nothing otherwise.
static var enabled: bool = false

const _NATIVE := &"GSSimNetCost"


## Counts one message of [param bytes] in direction [param dir] ([constant IN] or [constant OUT]) for [param cls].
static func add(cls: StringName, dir: int, bytes: int) -> void:
	if not enabled:
		return
	ClassDB.class_call_static(_NATIVE, &"add", cls, dir == OUT, bytes)


## Starts counting from zero.
static func begin() -> void:
	enabled = ClassDB.class_exists(_NATIVE)
	if enabled:
		ClassDB.class_call_static(_NATIVE, &"begin")


## Stops counting and returns [method rows] over [param seconds].
# hot-script: rules for the profiler, off in a normal match. Per-tick work here: WRITE IT IN RUST.
static func end(seconds: float, top: int = 0) -> Array:
	if enabled:
		ClassDB.class_call_static(_NATIVE, &"end")
	enabled = false
	return rows(seconds, top)


## [{class, dir "in"|"out", bytes, messages, bytes_per_s, messages_per_s, max_bytes}], biggest first; [param top] 0 keeps all.
static func rows(seconds: float, top: int = 0) -> Array:
	if not ClassDB.class_exists(_NATIVE):
		return []
	var out: Array = ClassDB.class_call_static(_NATIVE, &"rows", seconds)
	return out.slice(0, top) if top > 0 else out
