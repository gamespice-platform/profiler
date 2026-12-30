class_name GSProfilerTicks
extends Node

## Stamps each physics tick: its start at SceneTree.physics_frame and the end of every script's
## _physics_process, by running last of all. What follows the end, up to the next tick, is the engine's step.

## gs-sim's list of the stamps; without the library there are none.
var _stamps: Object = ClassDB.instantiate(&"GSSimTickStamps") if ClassDB.class_exists(&"GSSimTickStamps") else null


func _init() -> void:
	name = "GSProfilerTicks"
	process_physics_priority = 1_000_000_000
	process_mode = Node.PROCESS_MODE_ALWAYS


func _enter_tree() -> void:
	if _stamps != null:
		var _c := get_tree().physics_frame.connect(Callable(_stamps, &"begin"))


func _ready() -> void:
	set_physics_process(_stamps != null)


func _exit_tree() -> void:
	if _stamps != null:
		get_tree().physics_frame.disconnect(Callable(_stamps, &"begin"))


# native-twin: GSSimTickStamps.end
func _physics_process(_delta: float) -> void:
	_stamps.end()


## The ticks stamped since the last call, and forgets them.
# native-twin: GSSimTickStamps.take
func take() -> PackedInt64Array:
	return PackedInt64Array() if _stamps == null else _stamps.take()
