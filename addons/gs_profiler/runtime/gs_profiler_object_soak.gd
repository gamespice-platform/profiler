class_name GSProfilerObjectSoak
extends Node
## Samples [GSProfilerObjectCensus] every few seconds while it is in the tree; [method finish] gives the top growers and prints one OBJECT_GROWTH line.
##
## [codeblock]
## var soak := GSProfilerObjectSoak.new()
## soak.interval_sec = 30.0
## add_child(soak)       # samples now and every 30 s, from the scene root
## # ...ten minutes later
## var g := soak.finish() # {minutes, totals, classes, unreached_per_min}
## [/codeblock]

signal sampled(sample: Dictionary)

## Seconds between samples; the first is taken on entering the tree.
@export var interval_sec: float = 30.0
## Rows kept in the growers list.
@export var top: int = 12
## Samples to wait out before the series starts (lazy caches fill in the first minute).
@export var warmup_samples: int = 2

var samples: Array = []
var _t0_usec := 0
var _timer: Timer = null
var _skipped := 0


## Adds a soak under [param parent] sampling every [param every] seconds; null when [param every] is 0 or less.
static func attach(parent: Node, every: float) -> Node:
	if every <= 0.0:
		return null
	var s := GSProfilerObjectSoak.new()
	s.interval_sec = every
	parent.add_child(s)
	return s


func _ready() -> void:
	_t0_usec = Time.get_ticks_usec()
	_take()
	_timer = Timer.new()
	_timer.wait_time = maxf(interval_sec, 0.05)
	_timer.autostart = true
	var _c := _timer.timeout.connect(_take)
	add_child(_timer)


func _take() -> void:
	var s := GSProfilerObjectCensus.sample(get_tree().root, float(Time.get_ticks_usec() - _t0_usec) / 1.0e6)
	if _skipped < warmup_samples:
		_skipped += 1
		return
	samples.append(s)
	sampled.emit(s)


## Takes a last sample and returns [method GSProfilerObjectCensus.growth]; prints the text and an OBJECT_GROWTH JSON line.
func finish() -> Dictionary:
	_take()
	if _timer != null:
		_timer.stop()
	var g := GSProfilerObjectCensus.growth(samples, top)
	print(GSProfilerObjectCensus.text(g))
	print("OBJECT_GROWTH ", JSON.stringify(g))
	return g
