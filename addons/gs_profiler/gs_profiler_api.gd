extends RefCounted

## GameSpice Profiler's API level. The rule for bumping it is on [GSAddonApi].

# 1: GSProfiler, GSProfilerConfig, GSProfilerPeriod, GSProfilerReport, GSProfilerOverlay, GSProfilerPanel.
# 2: GSProfilerTree, GSProfilerSession, GSProfilerTicks, GSProfilerCompare, GSProfilerDeep, GSProfilerReportText, report v2, capture key, profiler_capture/compare.
# 3: core/gs_profiler_lanes.gd (add_source, remove_source): what ran in native code and what in script, the report's native_split. Additive.
# 4: GSProfilerSession.add_overhead takes when the work began and returns what it took; a recording's frames are taken by gs-sim (level 340).
const LEVEL := 4
const OLDEST := 1
