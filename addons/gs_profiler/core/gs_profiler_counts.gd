class_name GSProfilerCounts
extends RefCounted

## Counts of things that are not a time, reported per tick under the report's [code]engine.counts[/code]: signal emits, node lookups, arrays built, anything a game suspects of churn.
## A release build keeps no such counts, so the code that does the work says so: [code]GSProfilerCounts.add(&"emit.hit")[/code]. Main thread only; one bool test while no recording runs.

const Lanes := preload("gs_profiler_lanes.gd")

## True while a recording runs; [method add] does nothing otherwise.
static var enabled: bool = false

static var _counts: Dictionary = {}


## Adds [param amount] to [param name]; free unless a recording runs.
static func add(name: StringName, amount: int = 1) -> void:
	if enabled:
		_counts[name] = int(_counts.get(name, 0)) + amount


## Starts counting from zero, and the native and script split ([code]gs_profiler_lanes.gd[/code]) with it.
static func begin() -> void:
	_counts = {}
	Lanes.begin()
	enabled = true


## Stops counting and returns {name: total}.
static func end() -> Dictionary:
	enabled = false
	var _split := Lanes.end()
	var out := {}
	for k: Variant in _counts:
		out[String(k)] = _counts[k]
	return out


## What was counted so far: {name: total}.
static func peek() -> Dictionary:
	var _split := Lanes.peek()
	var out := {}
	for k: Variant in _counts:
		out[String(k)] = _counts[k]
	return out
