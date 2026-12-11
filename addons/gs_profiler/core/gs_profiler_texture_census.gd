class_name GSProfilerTextureCensus
extends RefCounted
## Per-texture video memory: what the renderer holds right now, biggest first, split into compressed and uncompressed.
## The numbers come from RenderingServer.texture_debug_usage (the editor's Video RAM profiler source); a headless or
## dummy renderer returns nothing, so run it on a GPU box. Used by the perf bench's `--tex-census` and the P6 memory work.

## A side at or above this many pixels is "big" (check-texture-memory.py's MIN_SIDE).
const BIG_SIDE := 2048


## {available, count, total_mb, compressed_mb, uncompressed_mb, big_uncompressed, rows: [{path, w, h, depth, format, mb, bpp, compressed}]}
## with at most [param top] rows (source: the renderer's own list, else, with a [param root], the textures its nodes reference), biggest first. [param big_uncompressed] counts uncompressed textures with a side >= BIG_SIDE.
static func snapshot(top: int = 40, root: Node = null) -> Dictionary:
	var out := {"available": false, "source": "none", "count": 0, "total_mb": 0.0, "compressed_mb": 0.0, "uncompressed_mb": 0.0, "big_uncompressed": 0, "rows": []}
	var usage: Array = []
	if RenderingServer.has_method("texture_debug_usage"):
		usage = RenderingServer.call("texture_debug_usage")
		out.source = "renderer"
	if usage.is_empty() and root != null and DisplayServer.get_name() != "headless":
		usage = tree_textures(root)
		out.source = "tree"
	if usage.is_empty():
		return out
	out.available = true
	var rows: Array = []
	var total := 0
	var comp := 0
	for u: Variant in usage:
		var d: Dictionary = u
		var bytes: int = d.get("bytes", 0)
		var w: int = d.get("width", 0)
		var h: int = d.get("height", 0)
		var depth: int = maxi(1, d.get("depth", 1))
		var fmt: int = d.get("format", 0)
		var compressed := is_compressed(fmt)
		total += bytes
		if compressed:
			comp += bytes
		elif maxi(w, h) >= BIG_SIDE:
			out.big_uncompressed += 1
		rows.append({
			"path": String(d.get("path", "")), "w": w, "h": h, "depth": depth, "format": format_name(fmt),
			"mb": snappedf(bytes / 1048576.0, 0.01), "bpp": snappedf(bytes * 8.0 / maxf(1.0, float(w * h * depth)), 0.1),
			"compressed": compressed})
	rows.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return a.mb > b.mb)
	out.count = rows.size()
	out.total_mb = snappedf(total / 1048576.0, 0.1)
	out.compressed_mb = snappedf(comp / 1048576.0, 0.1)
	out.uncompressed_mb = snappedf((total - comp) / 1048576.0, 0.1)
	out.rows = rows.slice(0, top) if top > 0 else rows
	return out


## True for the block-compressed formats (DXT, RGTC, BPTC, ETC, ASTC).
static func is_compressed(fmt: int) -> bool:
	return fmt >= Image.FORMAT_DXT1


## The Image.Format constant's name without the FORMAT_ prefix, or the number.
static func format_name(fmt: int) -> String:
	for k: String in ClassDB.class_get_integer_constant_list("Image"):
		if k.begins_with("FORMAT_") and not k.ends_with("_MAX") and ClassDB.class_get_integer_constant("Image", k) == fmt:
			return k.trim_prefix("FORMAT_")
	return str(fmt)


## One line per row: "TEXCENSUS 12.0MB 4096x4096 DXT5 path", after a totals line.
static func lines(snap: Dictionary) -> PackedStringArray:
	var out := PackedStringArray()
	out.append("TEXCENSUS total %.1f MB in %d textures: compressed %.1f, uncompressed %.1f, %d uncompressed with a side >= %d" % [
		snap.total_mb, snap.count, snap.compressed_mb, snap.uncompressed_mb, snap.big_uncompressed, BIG_SIDE])
	for r: Dictionary in snap.rows:
		out.append("TEXCENSUS %.2fMB %dx%d %s %.1fbpp%s %s" % [r.mb, r.w, r.h, r.format, r.bpp, "" if r.compressed else " UNCOMPRESSED", r.path])
	return out


## The textures a node tree references, each once: [{path, width, height, depth, format, bytes}] from mesh materials, sprites and UI.
static func tree_textures(root: Node) -> Array:
	var seen := {}
	var rows: Array = []
	var stack: Array[Node] = [root]
	while not stack.is_empty():
		var n: Node = stack.pop_back()
		stack.append_array(n.get_children(true))
		for res: Variant in node_resources(n):
			_add_textures(res, seen, rows)
	return rows


static func node_resources(n: Node) -> Array:
	var out: Array = []
	if n is GeometryInstance3D:
		out.append((n as GeometryInstance3D).material_override)
		if n is MeshInstance3D:
			var mi := n as MeshInstance3D
			for i in mi.get_surface_override_material_count():
				out.append(mi.get_active_material(i))
	elif n is Sprite3D:
		out.append((n as Sprite3D).texture)
	elif n is Sprite2D:
		out.append((n as Sprite2D).texture)
	elif n is TextureRect:
		out.append((n as TextureRect).texture)
	return out


static func _add_textures(res: Variant, seen: Dictionary, rows: Array) -> void:
	if res == null:
		return
	if res is Texture2D:
		var t := res as Texture2D
		var id := t.get_instance_id()
		if seen.has(id):
			return
		seen[id] = true
		var img := t.get_image()
		if img == null:
			return
		rows.append({"path": t.resource_path if t.resource_path != "" else "%s#%d" % [t.get_class(), id], "width": img.get_width(), "height": img.get_height(),
				"depth": 1, "format": img.get_format(), "bytes": img.get_data().size()})
	elif res is BaseMaterial3D:
		var m := res as BaseMaterial3D
		for slot in BaseMaterial3D.TEXTURE_MAX:
			_add_textures(m.get_texture(slot as BaseMaterial3D.TextureParam), seen, rows)
	elif res is ShaderMaterial:
		var sm := res as ShaderMaterial
		var id := sm.get_instance_id()
		if seen.has(id):
			return
		seen[id] = true
		for u: Dictionary in sm.shader.get_shader_uniform_list() if sm.shader != null else []:
			if u.type == TYPE_OBJECT:
				_add_textures(sm.get_shader_parameter(u.name), seen, rows)


## Hands every census line to [param sink] (a Callable taking a String): the one-call form for a bench's end of run.
static func report(top: int, root: Node, sink: Callable) -> void:
	for line: String in lines(snapshot(top, root)):
		sink.call(line)
