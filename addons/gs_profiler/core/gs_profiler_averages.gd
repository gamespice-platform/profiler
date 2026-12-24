extends RefCounted

## The moving average of each system's ms per frame, for the overlay. A system that stops reporting fades out and is
## dropped once it is too small to show.

const DROP_BELOW_MS := 0.005

## System name to its average ms.
var by_system: Dictionary[Variant, float] = {}
var _faded: Array[Variant] = []


## Takes one frame's {system: {ms, ...}}; [param k] is the weight of the new frame.
func step(systems: Dictionary, k: float) -> void:
	# Writing a key that is there is safe while iterating; erasing is not, so the faded ones wait.
	_faded.clear()
	for s: Variant in by_system:
		if not systems.has(s):
			var left := by_system[s] * (1.0 - k)
			by_system[s] = left
			if left < DROP_BELOW_MS:
				_faded.append(s)
	for s: Variant in _faded:
		var _gone := by_system.erase(s)
	for s: Variant in systems:
		var was: float = by_system.get(s, 0.0)
		by_system[s] = lerpf(was, float(systems[s].ms), k)
