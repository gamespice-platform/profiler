class_name GSProfilerCompanion
extends Node
## Profiles a server process this client started (a solo listen server) over the same window as the client's own
## recording, and brings the server's report beside the client's as `server-<client file name>` (.json, .txt, .folded).
## It drives the server's `sv_profiler_*` ([GSProfilerServer]) through [member send]; both processes share one disk.
## Signals only, so it costs nothing while no recording runs.

## The server's report is in place (the value is its JSON path), or why there is none.
signal collected(result: GSResult)

const CHANNEL := "profiler.companion"
const PREFIX := GSProfilerServer.FILE_PREFIX

var profiler: GSProfiler = null
## `func(line: String) -> GSResult`, may be a coroutine: runs one console line on the server, the value is its reply text.
var send := Callable()

## Between asking the server to start and hearing its answer.
var _starting := false
## The server is recording because this asked it to; a recording somebody else started is left alone.
var _ours := false


## The engine flags a server child needs to time its GDScript functions as this process does; they go before `--`.
## Empty unless this is a debug build under -d. `--ignore-error-breaks` keeps a script error from stopping the child at a prompt.
static func child_args() -> PackedStringArray:
	if GSProfilerScripts.unavailable() != "":
		return PackedStringArray()
	return PackedStringArray(["-d", "--ignore-error-breaks"])


## All a game's listen-server client needs: once the profiler service is up, a companion under [param parent] linked to it.
static func attach(parent: Node, send_fn: Callable) -> void:
	var found: Object = GSRegistry.get_service(&"gs_profiler")
	while found == null:
		var registered: Array = await GSRegistry.signals().service_registered
		if registered[0] == &"gs_profiler":
			found = registered[1]
	if not is_instance_valid(parent):
		return
	var companion := GSProfilerCompanion.new()
	companion.name = "ProfilerCompanion"
	parent.add_child(companion)
	companion.link(found as GSProfiler, send_fn)


func link(with_profiler: GSProfiler, send_fn: Callable) -> void:
	profiler = with_profiler
	send = send_fn
	profiler.recording_started.connect(_on_started)
	profiler.recording_finished.connect(_on_finished)


func _on_started(_seconds: float) -> void:
	_starting = true
	var res: GSResult = await send.call("sv_profiler_record open")
	_ours = res.ok
	_starting = false
	if not res.ok:
		GSLog.warn(CHANNEL, "the server is not being profiled: %s" % res.error.message)


func _on_finished(client: GSResult) -> void:
	# Read now: the awaits below outlast the signal.
	var beside := String(client.value) if client.ok else ""
	var keep := profiler.config.keep_recordings
	while _starting:
		await get_tree().process_frame
	if not _ours:
		collected.emit(GSResult.fail(GSError.CODE_STATE, "The server was not profiled."))
		return
	_ours = false
	var res: GSResult = await send.call("sv_profiler_stop")
	var out := collect(str(res.value), beside, keep) if res.ok else res
	if out.ok:
		GSLog.info(CHANNEL, "server profile saved to %s" % ProjectSettings.globalize_path(String(out.value)))
	else:
		GSLog.warn(CHANNEL, "no server profile: %s" % out.error.message)
	collected.emit(out)


## Moves the report named in [param reply] ("Saved to <path>.") beside [param client_json] and keeps the newest
## [param keep] there. With no client file it stays where the server wrote it. The value is the server JSON's path.
static func collect(reply: String, client_json: String, keep: int) -> GSResult:
	var from := ""
	for line: String in reply.split("\n", false):
		if line.begins_with("Saved to ") and line.ends_with(".json."):
			from = line.trim_prefix("Saved to ").trim_suffix(".")
	if from == "" or not FileAccess.file_exists(from):
		return GSResult.fail(GSError.CODE_STATE, "No server report in the reply '%s'." % reply)
	if client_json == "":
		return GSResult.success(from)
	var dir := client_json.get_base_dir()
	var to := dir.path_join(PREFIX + client_json.get_file())
	for ext: String in [".json", ".txt", ".folded"]:
		var src := from.get_basename() + ext
		if not FileAccess.file_exists(src):
			continue
		var dst := to.get_basename() + ext
		if DirAccess.rename_absolute(src, dst) != OK:
			var err := DirAccess.copy_absolute(src, dst)
			if err != OK:
				return GSResult.fail(GSError.CODE_STATE, "Cannot copy %s to %s: %s" % [src, dst, error_string(err)])
			var _gone := DirAccess.remove_absolute(src)
	GSProfilerReport.prune(dir, keep, PREFIX + "profile-")
	return GSResult.success(to)
