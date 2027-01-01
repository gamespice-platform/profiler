class_name GSProfilerMetrics
extends RefCounted

## The engine's own numbers a profiler reports beside its spikes: frame times, memory and object counts, network bytes.
##
## Engine monitors only, so it works on a headless server with nothing instrumented.


## Frame, process and physics times from the engine's monitors, in ms. process_ms and physics_ms are the slowest frame of the last second (the engine refreshes them once a second), so they read high against frame_ms.
static func frame() -> Dictionary:
	var fps := Performance.get_monitor(Performance.TIME_FPS)
	return {
		"fps": fps,
		"frame_ms": 1000.0 / fps if fps > 0.0 else 0.0,
		"process_ms": Performance.get_monitor(Performance.TIME_PROCESS) * 1000.0,
		"physics_ms": Performance.get_monitor(Performance.TIME_PHYSICS_PROCESS) * 1000.0,
		"physics_fps": Engine.physics_ticks_per_second,
	}


## Static memory in MB and the object, node, orphan and resource counts.
static func memory() -> Dictionary:  # hot-script: rules not on a traced tick path (events, setup or a script override). Per-tick work here: WRITE IT IN RUST.
	return ClassDB.class_call_static(&"GSSimProfilerMetrics", &"memory") if ClassDB.class_exists(&"GSSimProfilerMetrics") else {}


var _native: RefCounted = GSNativeHooks.make(&"GSSimProfilerMetrics", "network bytes are not read")


## Total bytes in and out on [param peer] and the rates since the last call, or {"metered": false} when it cannot be read.
## A [GSMeteredPeer] is read directly; an ENet peer's host statistics are drained and summed here, so nothing else may pop them.
func net(peer: MultiplayerPeer) -> Dictionary:
	return _native.net(peer) if _native != null else {"metered": false}
