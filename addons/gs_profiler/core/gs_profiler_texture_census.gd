class_name GSProfilerTextureCensus
extends RefCounted
## Per-texture video memory: what the renderer holds right now, biggest first, split into compressed and uncompressed.
## The numbers come from RenderingServer.texture_debug_usage (the editor's Video RAM profiler source); a headless or
## dummy renderer returns nothing, so run it on a GPU box. Used by the perf bench's `--tex-census` and the P6 memory work.

## A side at or above this many pixels is "big" (check-texture-memory.py's MIN_SIDE).
const BIG_SIDE := 2048


## {available, count, total_mb, compressed_mb, uncompressed_mb, big_uncompressed, rows: [{path, w, h, depth, format, mb, bpp, compressed}]}
## with at most [param top] rows, biggest first. [param big_uncompressed] counts uncompressed textures with a side >= BIG_SIDE.
static func snapshot(top: int = 40) -> Dictionary:
	var out := {"available": false, "count": 0, "total_mb": 0.0, "compressed_mb": 0.0, "uncompressed_mb": 0.0, "big_uncompressed": 0, "rows": []}
	if not RenderingServer.has_method("texture_debug_usage"):
		return out
	var usage: Array = RenderingServer.call("texture_debug_usage")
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
