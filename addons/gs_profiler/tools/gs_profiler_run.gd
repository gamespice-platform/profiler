extends Node

## Headless runner: loads a scene, warms up, records it and prints a `PERF {json}` line and a
## `PROFILER {json}` line naming spike causes. Flags: --profile-scene, -warmup, -seconds, -budget;
## --profile-hotpath adds a `HOTPATH {json}` line (every GDScript function and native call of the window) for
## tools/hotpath_capture.py; the rest pass through. Exit 0 once the report is written, 1 when it is not, 2 on bad arguments.

const CHANNEL := "gs.profiler"

var _scene := ""
var _warmup := 5.0
var _seconds := 20.0
var _budget := 33.0
var _out := "user://profiles"
var _quit := true
var _prof: GSProfiler = null
var _load_s := 0.0
## What the run was, for the perf report (docs/perf-report.md): game id, map, bots, role override (empty = by display server).
var _game := ""
var _map := ""
var _bots := -1
var _role := ""
## --profile-script-top N: the N costliest GDScript functions in the perf report (script.top_functions); needs godot -d.
var _script_top := 0
var _hotpath := false
## gs-sim's GSSimPhysicsTime, sampled every frame of a hot-path capture.
var _physics: RefCounted = null


func _ready() -> void:
	var args := OS.get_cmdline_user_args()
	for i in args.size() - 1:
		match args[i]:
			"--profile-scene": _scene = args[i + 1]
			"--profile-warmup": _warmup = args[i + 1].to_float()
			"--profile-seconds": _seconds = args[i + 1].to_float()
			"--profile-budget": _budget = args[i + 1].to_float()
			"--profile-out": _out = args[i + 1]
			"--profile-game": _game = args[i + 1]
			"--profile-map": _map = args[i + 1]
			"--profile-bots": _bots = args[i + 1].to_int()
			"--profile-role": _role = args[i + 1]
			"--profile-script-top": _script_top = args[i + 1].to_int()
	_quit = not ("--profile-stay" in args)
	_hotpath = "--profile-hotpath" in args
	if _hotpath:
		_script_top = 1000000
	if _scene == "" or not ResourceLoader.exists(_scene):
		printerr("gs_profiler_run: --profile-scene res://... is required and must exist (got '%s')" % _scene)
		get_tree().quit(2)
		return
	_run.call_deferred()


func _run() -> void:
	_prof = GSProfiler.new()
	_prof.config = GSProfilerConfig.new()
	_prof.config.budget_ms = _budget
	_prof.config.record_dir = _out
	_prof.config.keep_recordings = 200
	_prof.config.script_top = _script_top
	if _game != "":
		_prof.config.perf_game_id = _game
	if _role != "":
		_prof.config.perf_role = _role
	if _map != "":
		_prof.set_perf_option("map", _map)
	if _bots >= 0:
		_prof.set_perf_option("bots", _bots)
	get_tree().root.add_child(_prof)
	var t0 := Time.get_ticks_usec()
	var packed := load(_scene) as PackedScene
	if packed == null:
		printerr("gs_profiler_run: %s is not a scene" % _scene)
		get_tree().quit(2)
		return
	var inst := packed.instantiate()
	# Added beside this runner rather than through change_scene, which would free the runner with it.
	get_tree().root.add_child(inst)
	get_tree().current_scene = inst
	_load_s = (Time.get_ticks_usec() - t0) / 1.0e6
	GSLog.info(CHANNEL, "runner: %s loaded in %.2f s, warming up %.0f s" % [_scene, _load_s, _warmup])
	# By the clock and at least two frames: a SceneTreeTimer set before a long load frame fires at once.
	var until := Time.get_ticks_msec() + int(_warmup * 1000.0)
	var frames := 0
	while Time.get_ticks_msec() < until or frames < 2:
		await get_tree().process_frame
		frames += 1
	var started := _prof.start_recording(_seconds)
	if not started.ok:
		printerr("gs_profiler_run: ", started.error.message)
		get_tree().quit(1)
		return
	var tick0 := Engine.get_physics_frames()
	var usec0 := Time.get_ticks_usec()
	var counting := false
	if _hotpath:
		_physics = GSNativeHooks.make(&"GSSimPhysicsTime", "physics_ms reads 0")
		if _physics != null:
			get_tree().process_frame.connect(Callable(_physics, &"sample"))
		if not GSProfilerNativeCalls.running():
			counting = GSProfilerNativeCalls.begin()
	var res: GSResult = await _prof.recording_finished
	var ticks := Engine.get_physics_frames() - tick0
	var wall_s := (Time.get_ticks_usec() - usec0) / 1.0e6
	var native: Array[Dictionary] = []
	if counting:
		native = GSProfilerNativeCalls.end(0)
	if not res.ok:
		printerr("gs_profiler_run: report not written: ", res.error.message)
		get_tree().quit(1)
		return
	var r: Dictionary = (GSPaths.read_json(res.value) as GSResult).value
	print("PERF " + JSON.stringify(perf_line(r, _load_s)))
	print("PROFILER " + JSON.stringify({"report": ProjectSettings.globalize_path(res.value), "scene": _scene,
		"budget_ms": _budget, "spikes": r.get("spike_count", 0), "causes": r.get("causes", {}),
		"systems": (r.get("systems", []) as Array).slice(0, 8)}))
	if _hotpath:
		# Nothing else big: with -d the engine drops output past its characters-per-second limit.
		print("HOTPATH " + JSON.stringify(hotpath_line(r, ticks, wall_s, native, counting)))
	else:
		_print_perf_report()
		for line in GSProfilerReport.to_text(r, 10):
			print(line)
	if _quit:
		get_tree().quit(0)


## The window's raw hot-path numbers: per-frame rows of [param r] plus the physics ticks they cover.
func hotpath_line(r: Dictionary, ticks: int, wall_s: float, native: Array[Dictionary], counted: bool) -> Dictionary:
	var sf: Dictionary = r.get("script_functions", {})
	# Compact, so thousands of functions fit on one line: [function, script index, line, calls, self ms] over the window.
	var frames: int = r.get("frames", 0)
	var paths: Array[String] = []
	var rows: Array = []
	for f: Dictionary in sf.get("functions", []):
		if f.calls_per_frame <= 0.0:
			continue  # thousands of loaded but never called functions would overflow the output
		var at := paths.find(f.script)
		if at < 0:
			at = paths.size()
			paths.append(f.script)
		rows.append([f.function, at, f.line, roundi(f.calls_per_frame * frames), snappedf(f.self_ms * frames, 0.001)])
	return {"frames": frames, "physics_ticks": ticks, "tick_rate": Engine.physics_ticks_per_second, "wall_s": wall_s,
		"physics_ms": _physics.average_ms() if _physics != null else 0.0, "script_ok": sf.get("ok", false), "script_note": sf.get("note", sf.get("error", "")),
		"scripts": paths, "rows": rows, "native_counted": counted, "native": native,
		# 0 means the box ran every script twin: the capture says nothing about the Rust paths.
		"sim_classes": Array(ClassDB.get_class_list()).filter(func(c: String) -> bool: return c.begins_with("GSSim")).size()}


## The perf budget's numbers from a report: p50/p95/p99, the worst frame as stall_ms, load time, memory and device.
static func perf_line(r: Dictionary, load_s: float) -> Dictionary:
	return {"p50_ms": r.get("p50_ms", 0.0), "p95_ms": r.get("p95_ms", 0.0), "p99_ms": r.get("p99_ms", 0.0),
		"stall_ms": r.get("worst_ms", 0.0), "spikes": r.get("spike_count", 0), "frames": r.get("frames", 0),
		"load_s": load_s, "rss_mb": rss_mb(), "gpu": RenderingServer.get_video_adapter_name(),
		"resolution": "%dx%d" % [DisplayServer.window_get_size().x, DisplayServer.window_get_size().y], "source": "gs-profiler"}


## Resident memory in MB where the OS reports it, else Godot's own static memory.
static func rss_mb() -> float:
	var f := FileAccess.open("/proc/self/status", FileAccess.READ)
	if f != null:
		for line in f.get_as_text().split("\n"):
			if line.begins_with("VmRSS:"):
				return line.split(":")[1].strip_edges().split(" ")[0].to_float() / 1024.0
	return OS.get_static_memory_usage() / 1048576.0


## `PERF_REPORT_V1 {json}`: the perf report of this run on one line, so a caller on another box (gpu.sh run, ssh) gets it from stdout.
func _print_perf_report() -> void:
	var path := _prof.last_perf_path()
	if path == "":
		printerr("gs_profiler_run: no perf report was written (profiler_perf_report off?)")
		return
	print("PERF_REPORT_V1 " + JSON.stringify(JSON.parse_string(FileAccess.get_file_as_string(path))))
