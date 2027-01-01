extends Node

## The opt-in detail options: config parsing, the timeline's flagged frames, growth, groups and cost per unit,
## the script function table, the node census, the noise-floor diff, and a live recording with them all on
## next to one with them off (the default report gains only growth).

const SECTIONS := 10
const CHECKS := 52
const DIR := "user://profiler_detail_selftest"
const SCRIPT_TABLE := """ACCUMULATED: total: 0.191661
0:res://bots/brain.gd::21::think
	total: 0.136697/71 % 	self: 0.100000/52 % tcalls: 600
1:res://bots/los.gd::13::can_see
	total: 0.054647/28 % 	self: 0.054647/28 % tcalls: 3000
2:res://player/motor.gd::26::move
	total: 0.003000/1 % 	self: 0.002000/1 % tcalls: 30
"""

var _sections := 0
var _checks := 0
var _failed := 0


func _ready() -> void:
	var _r := GSPaths.remove_tree(DIR)
	_config()
	_timeline()
	_groups_and_growth()
	_scripts()
	_compare()
	_native_calls()
	_native_lanes()
	_texture_census()
	_object_census()
	await _live()
	var _c := GSPaths.remove_tree(DIR)
	print("profiler_detail_selftest: %d of %d sections, %d checks (want %d), %d failed" % [_sections, SECTIONS, _checks, CHECKS, _failed])
	var ok := _failed == 0 and _sections == SECTIONS and _checks == CHECKS
	get_tree().quit(0 if ok else 1)


func _check(ok: bool, what: String) -> void:
	_checks += 1
	if not ok:
		_failed += 1
		printerr("FAIL: ", what)


func _config() -> void:
	var c := GSProfilerConfig.new()
	_check(not c.timeline and not c.render_detail and c.groups == "" and not c.census and c.script_top == 0, "every detail option is off by default")
	var g := GSProfilerConfig.parse_groups("bots:fc.bot, players:fc.p_,props")
	_check(g.size() == 3 and g[0].group == "bots" and g[0].prefix == "fc.bot" and g[2].prefix == "", "groups parse as name and system prefix")
	var b := GSProfilerConfig.parse_buckets("motor=motor|move,weapons=weapon")
	_check(b.size() == 2 and (b[0].match as PackedStringArray).size() == 2 and b[1].name == "weapons", "script buckets parse as name and parts")
	_check(c.set_text("script_top", "40").ok and c.script_top == 40, "script_top is set from console text")
	_check(not c.set_text("script_top", "-1").ok and c.script_top == 40, "a negative script_top is refused and put back")
	_check(not c.set_text("script_buckets", "=x").ok and not c.set_text("groups", ":fc.bot").ok, "a bucket or group without a name is refused")
	_sections += 1


## gs-sim's GSSimFrameWatch: it adds a frame to a session.
var _watch: RefCounted = ClassDB.instantiate(&"GSSimFrameWatch")


func _rec(i: int, ms: float, systems: Dictionary = {}) -> Dictionary:
	var start := 1000000 + i * 50000
	return {"t": i * 0.05, "ms": ms, "physics": 0.0, "script": ms, "render": 0.0, "wait": 0.0, "systems": systems,
		"queries": {}, "events": {}, "usec": PackedInt64Array([start, 0, 0, 0, start + int(ms * 1000.0)])}


func _timeline() -> void:
	var s := GSProfilerSession.new()
	s.monitors = false
	s.timeline = true
	s.budget_ms = 33.0
	s.begin()
	for i in 30:
		_watch.add_frame(s, _rec(i, 10.0), PackedInt64Array())
	_watch.add_frame(s, _rec(30, 25.0, {&"bots": {"ms": 14.0}}), PackedInt64Array())
	_watch.add_frame(s, _rec(31, 11.0), PackedInt64Array())
	for i in range(32, 40):
		_watch.add_frame(s, _rec(i, 40.0 if i == 35 else 10.0), PackedInt64Array())
	var tl: Dictionary = s.to_report().timeline
	var flagged: Array = tl.flagged
	_check(flagged.size() == 2 and is_equal_approx(flagged[0].ms, 25.0) and is_equal_approx(flagged[1].ms, 40.0),
		"a jump over twice the running average and a frame over budget are flagged, in time order")
	_check(flagged[0].systems[0].system == "bots" and is_equal_approx(flagged[0].systems[0].ms, 14.0), "a flagged frame names the systems that ran in it")
	_check((tl.frame_ms as Array).size() == 40 and (tl.seconds as Array).size() == 2 and int(tl.seconds[0].frames) == 20, "every frame time is kept and grouped per second")
	_check(int(tl.seconds[0].flagged) == 0 and int(tl.seconds[1].flagged) == 2, "each second counts its flagged frames")
	var plain := GSProfilerSession.new()
	plain.monitors = false
	plain.begin()
	_watch.add_frame(plain, _rec(0, 10.0), PackedInt64Array())
	var pr := plain.to_report()
	_check(not pr.has("timeline") and not pr.has("groups"), "with the options off the session adds no timeline or groups")
	_sections += 1


func _groups_and_growth() -> void:
	var s := GSProfilerSession.new()
	var n := [16]
	var counters: Array[Dictionary] = [{"group": "bots", "prefix": "fc.bot", "count": func() -> int: return n[0]}]
	s.counters = counters
	s.begin()
	for i in 10:
		n[0] = 16 if i < 5 else 32
		_watch.add_frame(s, _rec(i, 10.0), PackedInt64Array())
	var r := s.to_report()
	r["frames"] = 10
	r["systems"] = [{"system": "fc.bot_brain", "ms": 24.0, "calls": 240, "ms_per_frame": 2.4},
		{"system": "fc.p_motor", "ms": 5.0, "calls": 10, "ms_per_frame": 0.5}]
	GSProfilerSession.attach_group_systems(r)
	var g: Dictionary = r.groups[0]
	_check(is_equal_approx(g.count.avg, 24.0) and is_equal_approx(g.count.max, 32.0), "a counter is read every frame")
	_check((g.systems as Array).size() == 1 and is_equal_approx(g.systems[0].us_per_unit, 100.0) and is_equal_approx(g.systems[0].calls_per_frame, 24.0),
		"systems under the prefix get their cost per unit")
	_check((r.growth as Dictionary).has("nodes") and is_equal_approx(r.growth.nodes.delta, float(r.growth.nodes.last) - float(r.growth.nodes.first)),
		"growth gives first, last and the change of the node count")
	var diff := GSProfiler.census_diff({"Node3D": 10, "Bot": 16}, {"Node3D": 10, "Bot": 32, "Shot": 5})
	_check(diff.start_nodes == 26 and diff.end_nodes == 47 and diff.classes[0]["class"] == "Bot" and diff.classes[0].delta == 16, "the census diff lists the biggest change first")
	_check(diff.classes[1]["class"] == "Shot" and diff.classes[1].start == 0, "a class only at the end starts at 0")
	_sections += 1


func _scripts() -> void:
	var rows := GSProfilerScripts.parse(SCRIPT_TABLE.split("\n"))
	_check(rows.size() == 3 and rows[0].script == "res://bots/brain.gd" and rows[0].line == 21 and rows[0].function == "think", "a table row gives script, line and function")
	_check(is_equal_approx(rows[1].self_ms, 54.647) and rows[1].calls == 3000 and is_equal_approx(rows[0].total_ms, 136.697), "seconds become ms and tcalls the call count")
	var buckets := GSProfilerConfig.parse_buckets("bots=bots/,motor=motor")
	var sum := GSProfilerScripts.summarize(rows, 2, 100, buckets)
	_check((sum.functions as Array).size() == 2 and sum.functions[0].function == "think" and is_equal_approx(sum.functions[0].self_ms, 1.0),
		"the top functions by self time, ms per frame")
	_check(is_equal_approx(sum.functions[1].us_per_call, 18.2157) and is_equal_approx(sum.functions[1].calls_per_frame, 30.0), "us per call and calls per frame")
	var by := {}
	for b: Dictionary in sum.buckets:
		by[b.bucket] = b
	_check(is_equal_approx(by.bots.self_ms, 1.54647) and int(by.bots.functions) == 2 and is_equal_approx(by.motor.self_ms, 0.02)
		and int(by.other.functions) == 0, "buckets sum the functions whose script matches")
	var own: Array[Dictionary] = rows.duplicate()
	own.append({"signature": "", "script": "res://addons/" + GSProfilerScripts.OWN_SCRIPT, "line": 34, "function": "start", "total_ms": 9000.0, "self_ms": 9000.0, "calls": 1})
	var without := GSProfilerScripts.summarize(own, 5, 100)
	_check(int(without.function_count) == 3 and without.functions[0].function == "think", "the profiler's own start call is left out")
	var res := GSProfilerScripts.new().start()
	_check(EngineDebugger.is_active() or (not res.ok and res.error.message.contains("-d")), "without -d the script profiler says how to turn it on")
	_sections += 1


func _compare() -> void:
	var a := {"frames": 10, "p50_ms": 10.0, "phases": {}, "systems": [{"system": "bots", "ms_per_frame": 2.0},
		{"system": "hud", "ms_per_frame": 1.0}], "monitors": {"draw_calls": {"avg": 1000.0}},
		"groups": [{"group": "bots", "count": {"avg": 32.0}, "systems": [{"system": "fc.bot_brain", "us_per_unit": 50.0}]}],
		"script_functions": {"functions": [{"function": "think", "script": "res://brain.gd", "line": 3, "self_ms": 1.0}]}}
	var b := {"frames": 10, "p50_ms": 10.2, "phases": {}, "systems": [{"system": "bots", "ms_per_frame": 2.5},
		{"system": "hud", "ms_per_frame": 1.02}], "monitors": {"draw_calls": {"avg": 1200.0}},
		"groups": [{"group": "bots", "count": {"avg": 32.0}, "systems": [{"system": "fc.bot_brain", "us_per_unit": 60.0}]}],
		"script_functions": {"functions": [{"function": "think", "script": "res://brain.gd", "line": 3, "self_ms": 1.3}]}}
	var rows := GSProfilerCompare.compare(a, b)
	_check(rows.any(func(x: Dictionary) -> bool: return x.section == "group" and String(x.name).contains("us/unit") and is_equal_approx(x.delta, 10.0)),
		"groups compare their cost per unit")
	_check(rows.any(func(x: Dictionary) -> bool: return x.section == "script" and x.name == "think brain.gd:3")
		and rows.any(func(x: Dictionary) -> bool: return x.section == "monitor" and is_equal_approx(x.delta, 200.0)), "script functions and monitors compare")
	var moved := GSProfilerCompare.changed(rows)
	var names := moved.map(func(x: Dictionary) -> String: return "%s %s" % [x.section, x.name])
	_check(names.has("system bots") and not names.has("system hud") and not names.has("frame p50") and not names.has("group bots count"),
		"the diff keeps changes over the 5% noise floor and drops the rest")
	_check(GSProfilerCompare.changed(rows, 50.0).is_empty(), "a wider floor drops them all")
	_sections += 1


func _native_calls() -> void:
	var rows := GSProfilerNativeCalls.rows({"GSSimA.few": 3, "GSSimB.many": 40, "GSSimA.many": 40}, 4)
	_check(rows.size() == 3 and rows[0].name == "GSSimA.many" and rows[1].name == "GSSimB.many" and is_equal_approx(rows[0].per_frame, 10.0)
		and int(rows[2].calls) == 3, "native calls sort most called first (ties by name), per frame over the frames counted")
	_check(GSProfilerNativeCalls.text(rows).split("\n")[0].ends_with("/frame  GSSimA.many"), "one text line per method")
	var on := GSProfilerNativeCalls.begin()
	var got := GSProfilerNativeCalls.end(1)
	_check(on == GSProfilerNativeCalls.available() and not GSProfilerNativeCalls.running() and got.size() <= 1,
		"without the gs_sim library the counter does nothing; with it, end stops it and keeps the top rows")
	_sections += 1


func _native_lanes() -> void:
	var lanes := GSProfilerCounts.Lanes
	var totals := {"lane": "selftest", "native": 10, "script": 5, "usec": 100, "why": ["selftest_switch 0"]}
	lanes.add_source("selftest", func() -> Array: return [totals.duplicate()])
	lanes.begin()
	totals.merge({"native": 16, "script": 7, "usec": 2100}, true)
	var split: Dictionary = lanes.end()
	lanes.remove_source("selftest")
	var row: Dictionary = split.lanes[0]
	_check(row.native == 6 and row.script == 2 and is_equal_approx(row.native_ms, 2.0), "a lane reports what it did since begin, not its totals")
	_check(split.fell_back == ["selftest: 2 of 8 calls in script: selftest_switch 0"], "a lane that ran in script is listed with its reason")
	_check("\n".join(lanes.lines(split)).contains("Fell back to script:\n  selftest: 2 of 8"), "the text section lists it too")
	_sections += 1


func _live() -> void:
	var dummy := Node3D.new()
	dummy.add_to_group(&"selftest_units")
	add_child(dummy)
	var prof := GSProfiler.new()
	prof.register_as_service = false
	prof.config = GSProfilerConfig.new()
	prof.config.record_dir = DIR
	prof.config.sample_hz = 0.0
	add_child(prof)
	prof.add_counter("made", func() -> int: return 7)
	prof.add_counter("unlisted", func() -> int: return 3)
	var base := await _record(prof)
	_check(base.has("growth") and not base.has("timeline") and not base.has("groups") and not base.has("census")
		and not base.has("script_functions") and (base.monitors as Dictionary).has("texture_mb") and (base.monitors as Dictionary).has("buffer_mb") and not (base.monitors as Dictionary).has("draws_visible"), "the default report gains growth and the texture/buffer split, registered counters included")
	prof.config.timeline = true
	prof.config.render_detail = true
	prof.config.census = true
	prof.config.script_top = 10
	prof.config.groups = "selftest_units,made:selftest."
	var r := await _record(prof)
	_check((r.timeline.frame_ms as Array).size() == int(r.frames) and (r.monitors as Dictionary).has("texture_mb")
		and (r.monitors as Dictionary).has("draws_visible"), "timeline and render detail are recorded")
	var g: Array = r.groups
	_check(g.size() == 2 and is_equal_approx(g[0].count.avg, 1.0) and g[1].group == "made" and is_equal_approx(g[1].count.avg, 7.0),
		"a SceneTree group and a listed game counter are counted, an unlisted one is not")
	_check(int(r.census.end_nodes) > 0 and (r.census.classes as Array).size() > 0, "the census counts nodes by class")
	_check((r.script_functions as Dictionary).has("ok"), "script functions report a table or why not")
	var text := "\n".join(GSProfilerReport.to_text(r))
	_check(text.contains("Timeline (per second") and text.contains("Groups (count") and text.contains("Growth over")
		and text.contains("Node census") and text.contains("Script functions") and text.contains(" p50 "), "the text has the new sections")
	prof.queue_free()
	dummy.queue_free()
	await get_tree().process_frame
	_sections += 1


func _record(prof: GSProfiler) -> Dictionary:
	var _s := prof.start_recording(0.3)
	var res: GSResult = await prof.recording_finished
	if not res.ok:
		return {}
	return GSPaths.read_json(res.value).value


func _texture_census() -> void:
	_check(not GSProfilerTextureCensus.is_compressed(Image.FORMAT_RGBA8) and GSProfilerTextureCensus.is_compressed(Image.FORMAT_DXT5)
		and GSProfilerTextureCensus.is_compressed(Image.FORMAT_ASTC_4x4), "RGBA8 is uncompressed; DXT5 and ASTC are compressed")
	_check(GSProfilerTextureCensus.format_name(Image.FORMAT_DXT5) == "DXT5", "a format is named without its prefix")
	var snap := GSProfilerTextureCensus.snapshot(5)
	_check((snap.rows as Array).size() <= 5 and GSProfilerTextureCensus.lines(snap).size() >= 1, "a snapshot is capped to its top rows and has a totals line")
	_sections += 1


class Held:
	extends RefCounted
	var kept: Array = []
	var table: Dictionary = {}
	var loop: Array = []


## Non-node objects by class: reachable ones counted through script variables, dictionaries, arrays and metas, the engine totals, and the growth ranking.
func _object_census() -> void:
	var holder := Node.new()
	add_child(holder)
	var h := Held.new()
	h.kept.append_array([Object.new(), Object.new(), Object.new()])
	for i in 5:
		h.table[i] = Held.new()
	h.loop.append(h.loop)
	var dead := Object.new()
	h.kept.append(dead)
	dead.free()
	holder.set_meta("held", h)
	var res := Resource.new()
	holder.set_meta("res", res)
	var before := GSProfilerObjectCensus.totals()
	var r := GSProfilerObjectCensus.reach(self)
	var key := GSProfilerObjectCensus.class_key(h)
	_check(int(r.other.get("Object", 0)) == 3, "reach counts three plain Objects held in an array and skips a freed one without a cast error")
	_check(int(r.other.get(key, 0)) == 6, "reach counts the held object and the five in a dictionary under one class (%s)" % key)
	_check(int(r.resources.get("Resource", 0)) == 1, "reach counts a Resource under resources, not other")
	_check(not r.truncated and int(r.visited) > 10, "a cyclic array does not stop or loop the walk")
	var small := GSProfilerObjectCensus.reach(self, 3)
	_check(small.truncated and int(small.visited) == 3, "a walk past its visit cap says it was truncated")
	var more: Array = []
	for i in 40:
		more.append(RefCounted.new())
	var after := GSProfilerObjectCensus.totals()
	_check(int(after.other) - int(before.other) >= 40 and int(after.nodes) == int(before.nodes), "the engine's other count rises by the 40 RefCounted held, nodes unchanged")
	var samples: Array = []
	for i in 6:
		samples.append({"t": i * 60.0, "totals": {"objects": 100 + 30 * i, "nodes": 50, "resources": 10, "other": 40 + 30 * i, "orphans": 0},
			"other": {"Grower": 10 + 20 * i, "Flat": 7}, "resources": {"Res": 3}})
	var g := GSProfilerObjectCensus.growth(samples, 2)
	_check(is_equal_approx(float(g.minutes), 5.0) and is_equal_approx(float(g.totals.other.per_min), 30.0), "growth reads 30 other objects per minute over 5 minutes")
	_check((g.classes as Array).size() == 2 and g.classes[0]["class"] == "Grower" and is_equal_approx(float(g.classes[0].per_min), 20.0), "the top grower is first at 20 per minute")
	_check(is_equal_approx(float(g.unreached_per_min), 10.0), "the rise the walk did not reach is the engine slope minus the reached slope")
	_check(GSProfilerObjectCensus.text(g).contains("Grower") and (GSProfilerObjectCensus.growth([], 3).classes as Array).is_empty(), "the text names the grower; fewer than two samples give an empty ranking")
	holder.free()
	more.clear()
	for o: Variant in h.kept:
		if is_instance_valid(o):
			(o as Object).free()
	_sections += 1
