class_name GSProfilerPeriod
extends RefCounted

## Finds the fixed interval spikes repeat on, so "lag every second" points at a timer, not load.
## [method add] spike times, then [method detect] returns {period_s, beats, spikes, phase_s} or {}.
## Spikes may skip beats, so a gap of two or three periods still counts.

## Spike times kept, newest last.
var keep := 64
## How far from a whole number of periods a gap may be, as a fraction of the period.
var tolerance := 0.12
## Spikes needed before a period is named.
var min_spikes := 4

## gs-sim's GSSimSpikePeriod: the times and the search. Without the library no beat is found.
var _native: RefCounted = GSNativeHooks.make(&"GSSimSpikePeriod", "no repeating beat is found")


## Records a spike at [param t_s] seconds.
func add(t_s: float) -> void:
	if _native != null:
		_native.add(t_s, keep)


func clear() -> void:
	if _native != null:
		_native.clear()


func count() -> int:
	return _native.count() if _native != null else 0


## {period_s, beats, spikes, phase_s} for the interval most gaps are a whole multiple of, or {}.
## [code]beats[/code] is how many gaps landed on it out of [code]spikes - 1[/code].
func detect() -> Dictionary:
	return _native.detect(tolerance, min_spikes) if _native != null else {}


## "every 1.00 s (8 of 9 gaps)" for a [method detect] result, or "".
static func describe_found(found: Dictionary) -> String:
	if found.is_empty():
		return ""
	return "every %.2f s (%d of %d gaps)" % [found.period_s, found.beats, int(found.spikes) - 1]


func describe() -> String:
	return "GSProfilerPeriod spikes=%d %s" % [count(), describe_found(detect())]
