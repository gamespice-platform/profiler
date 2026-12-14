class_name GSProfilerObjectCensus
extends RefCounted
## Objects that are not nodes, by class: the engine's totals, the ones reachable from the scene tree by class, and the top growers over a soak.
##
## The engine lists no Object by class, so [method reach] walks what a script can see: the script variables, metas, dictionaries and arrays of
## every node and every object found that way, plus the running tweens. What the walk cannot reach (a static variable, a native cache, a
## signal's callable) is the gap [method growth] reports as [code]unreached[/code]: if that is where the rise is, it is not a GDScript container.

## Objects visited at most, so one walk of a huge scene stays bounded.
const MAX_VISIT := 500000
## Container nesting followed below an object.
const MAX_DEPTH := 6
const _SCRIPT_VARIABLE := 4096

static var _vars: Dictionary = {}


## The engine's counters: {objects, nodes, resources, other (neither node nor resource), orphans}.
static func totals() -> Dictionary:
	var objects := int(Performance.get_monitor(Performance.OBJECT_COUNT))
	var nodes := int(Performance.get_monitor(Performance.OBJECT_NODE_COUNT))
	var resources := int(Performance.get_monitor(Performance.OBJECT_RESOURCE_COUNT))
	return {"objects": objects, "nodes": nodes, "resources": resources, "other": objects - nodes - resources,
		"orphans": int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT))}


## The class name used for [param obj]: its script's class_name, else the script's file name, else the native class.
static func class_key(obj: Object) -> String:
	var sc := obj.get_script() as Script
	if sc != null:
		if sc.get_global_name() != &"":
			return String(sc.get_global_name())
		if sc.resource_path != "":
			return sc.resource_path.get_file()
	return obj.get_class()


## Non-node objects reachable from [param root] and its running tweens:
## {other: {class: count}, resources: {class: count}, visited, truncated}. [code]other[/code] is RefCounted and plain Objects, [code]resources[/code] Resources.
static func reach(root: Node, max_visit: int = MAX_VISIT) -> Dictionary:
	var other: Dictionary = {}
	var resources: Dictionary = {}
	var seen: Dictionary = {}
	var stack: Array = [root]
	var tree := root.get_tree()
	if tree != null:
		for tw: Tween in tree.get_processed_tweens():
			stack.append(tw)
	var visited := 0
	while not stack.is_empty() and visited < max_visit:
		var obj := stack.pop_back() as Object
		if obj == null or not is_instance_valid(obj):
			continue
		var id := obj.get_instance_id()
		if seen.has(id):
			continue
		seen[id] = true
		visited += 1
		if obj is Node:
			stack.append_array((obj as Node).get_children(true))
		elif obj is Resource:
			var rk := class_key(obj)
			resources[rk] = int(resources.get(rk, 0)) + 1
		else:
			var key := class_key(obj)
			other[key] = int(other.get(key, 0)) + 1
		_push_members(obj, stack, seen)
	return {"other": other, "resources": resources, "visited": visited, "truncated": not stack.is_empty()}


static func _push_members(obj: Object, stack: Array, seen: Dictionary) -> void:
	var sc := obj.get_script() as Script
	if sc != null:
		var names := _script_vars(sc)
		for name: String in names:
			_push_value(obj.get(name), stack, seen, 0)
	for m: StringName in obj.get_meta_list():
		_push_value(obj.get_meta(m), stack, seen, 0)


static func _script_vars(sc: Script) -> PackedStringArray:
	var id := sc.get_instance_id()
	if _vars.has(id):
		return _vars[id]
	var out := PackedStringArray()
	for p: Dictionary in sc.get_script_property_list():
		if (int(p.usage) & _SCRIPT_VARIABLE) != 0 and int(p.type) in [TYPE_OBJECT, TYPE_DICTIONARY, TYPE_ARRAY, TYPE_NIL]:
			out.append(String(p.name))
	_vars[id] = out
	return out


static func _push_value(v: Variant, stack: Array, seen: Dictionary, depth: int) -> void:
	match typeof(v):
		TYPE_OBJECT:
			# A variable can hold a freed object; casting it errors, so test the Variant first.
			if is_instance_valid(v):
				var o := v as Object
				if not seen.has(o.get_instance_id()):
					stack.append(o)
		TYPE_DICTIONARY:
			if depth < MAX_DEPTH:
				var d := v as Dictionary
				for k: Variant in d:
					_push_value(k, stack, seen, depth + 1)
					_push_value(d[k], stack, seen, depth + 1)
		TYPE_ARRAY:
			if depth < MAX_DEPTH:
				for e: Variant in (v as Array):
					_push_value(e, stack, seen, depth + 1)


## One sample for a soak: {t (seconds), totals, other, resources, visited, truncated}.
static func sample(root: Node, t_sec: float, max_visit: int = MAX_VISIT) -> Dictionary:
	var r := reach(root, max_visit)
	return {"t": t_sec, "totals": totals(), "other": r.other, "resources": r.resources, "visited": r.visited, "truncated": r.truncated}


## Least-squares slope of [param ys] over [param xs] (minutes), per minute.
static func slope(xs: PackedFloat64Array, ys: PackedFloat64Array) -> float:
	var n := xs.size()
	if n < 2:
		return 0.0
	var mx := 0.0
	var my := 0.0
	for i in n:
		mx += xs[i]
		my += ys[i]
	mx /= n
	my /= n
	var num := 0.0
	var den := 0.0
	for i in n:
		num += (xs[i] - mx) * (ys[i] - my)
		den += (xs[i] - mx) * (xs[i] - mx)
	return num / den if den > 0.0 else 0.0


## The rise over a series of [method sample] results (at least two, ordered by time):
## {minutes, totals: {name: {start, end, per_min}}, classes: [{kind, class, start, end, delta, per_min}] (largest per_min first, at most [param top]), unreached_per_min}.
## [code]unreached_per_min[/code] is the slope of engine "other" objects minus the slope of those the walk reached.
static func growth(samples: Array, top: int = 12) -> Dictionary:
	var out := {"minutes": 0.0, "totals": {}, "classes": [], "unreached_per_min": 0.0}
	if samples.size() < 2:
		return out
	var ts := PackedFloat64Array()
	for s: Dictionary in samples:
		ts.append(float(s.t) / 60.0)
	out.minutes = ts[ts.size() - 1] - ts[0]
	var first: Dictionary = samples[0]
	var last: Dictionary = samples[samples.size() - 1]
	for name: String in ["objects", "nodes", "resources", "other", "orphans"]:
		var ys := PackedFloat64Array()
		for s: Dictionary in samples:
			ys.append(float(s.totals[name]))
		out.totals[name] = {"start": int(first.totals[name]), "end": int(last.totals[name]), "per_min": snappedf(slope(ts, ys), 0.1)}
	var rows: Array = []
	var reached_other := PackedFloat64Array()
	for s: Dictionary in samples:
		var sum := 0
		for k: String in s.other:
			sum += int(s.other[k])
		reached_other.append(float(sum))
	for kind: String in ["other", "resources"]:
		var names: Dictionary = {}
		for s: Dictionary in samples:
			for k: String in s[kind]:
				names[k] = true
		for k: String in names:
			var ys := PackedFloat64Array()
			for s: Dictionary in samples:
				ys.append(float(int(s[kind].get(k, 0))))
			rows.append({"kind": kind, "class": k, "start": int(ys[0]), "end": int(ys[ys.size() - 1]),
				"delta": int(ys[ys.size() - 1] - ys[0]), "per_min": snappedf(slope(ts, ys), 0.1)})
	rows.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return a.per_min > b.per_min)
	if top > 0 and rows.size() > top:
		rows.resize(top)
	out.classes = rows
	out.unreached_per_min = snappedf(float(out.totals.other.per_min) - slope(ts, reached_other), 0.1)
	return out


## [param g] ([method growth]) as text lines, for a log.
static func text(g: Dictionary) -> String:
	var lines := PackedStringArray()
	lines.append("Object growth over %.1f min" % float(g.minutes))
	for name: String in g.totals:
		var t: Dictionary = g.totals[name]
		lines.append("  %-10s %7d -> %7d  %+9.1f/min" % [name, t.start, t.end, t.per_min])
	lines.append("  unreached by the walk (non-GDScript or static): %+.1f/min" % float(g.unreached_per_min))
	for c: Dictionary in g.classes:
		lines.append("  %-9s %-40s %6d -> %6d  %+8.1f/min" % [c.kind, c["class"], c.start, c.end, c.per_min])
	return "\n".join(lines)
