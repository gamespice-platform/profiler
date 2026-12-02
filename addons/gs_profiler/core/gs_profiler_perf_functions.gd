class_name GSProfilerPerfFunctions
extends RefCounted

## The profile report's script_functions as the perf report's script.top_functions (docs/perf-report.md). Cold: runs once per report.


## Adds top_functions and functions_note to [param script] when [param report] holds script_functions that ran (a -d recording with profiler_script_top).
static func attach(script: Dictionary, report: Dictionary) -> void:
	var sf: Dictionary = report.get("script_functions", {})
	if not bool(sf.get("ok", false)):
		return
	var rows: Array = sf.get("functions", [])
	var out: Array[Dictionary] = []
	for f: Dictionary in rows:
		var path: String = String(f.get("script", "")) + ":" + str(int(f.get("line", 0)))
		out.append({"name": String(f.get("function", "")), "path": path,
			"self_ms_per_frame": float(f.get("self_ms", 0.0)), "total_ms_per_frame": float(f.get("total_ms", 0.0)),
			"calls_per_frame": float(f.get("calls_per_frame", 0.0)), "us_per_call": float(f.get("us_per_call", 0.0))})
	script["top_functions"] = out
	script["functions_note"] = "engine script profiler (run with -d): self ms per frame, inflated for small functions; read shares"
