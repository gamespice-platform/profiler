# GameSpice Profiler

Names the system behind a frame spike, its period when it repeats, an overlay of top costs, recordings to `user://profiles`, and a headless runner for the perf budget.

**The distributable is `addons/gs_profiler/`.** It depends on gs-core only; gs-console (`bind_console`), gs-menu (`make_menu_panel(kit)`), gs-server and gs-server-query (`GSProfilerServer`) are duck-typed; the suite links gs-server and gs-server-query to run against a real console. Read the family [CLAUDE.md](../../CLAUDE.md) first.

## Read before

| Read | Before |
| --- | --- |
| [docs/design.md](docs/design.md) | changing attribution, periods, cvars or the report |
| [docs/runner.md](docs/runner.md) | changing the `PERF` / `PROFILER` lines (the nightly perf budget parses `PERF`) |
| [docs/menu.md](docs/menu.md) | changing the panel or how a menu finds it |
| [docs/server.md](docs/server.md) | changing `sv_profiler_*`, the server cvars or the query keys |

## Layout

| Path | What |
| --- | --- |
| `addons/gs_profiler/core/` | `gs_profiler_config.gd` (cvars, layers), `_period.gd` (the beat), `_report.gd` (JSON, text, list, prune), `gs_profiler_catalog.gd` (every recorded option as a toggleable row: label, group, cost; `strip` drops switched-off sections from a report), `gs_profiler_net.gd` (smoothed KB/s from the metered peer, for the merged graph) |
| `addons/gs_profiler/runtime/gs_profiler.gd` | the node: owns a `GSHitchLog`, attributes spikes, records, registers `&"gs_profiler"` |
| `addons/gs_profiler/runtime/gs_profiler_scripts.gd` | `profiler_script_top`: the engine's script profiler (needs `-d`), its accumulated table caught by a `Logger` and parsed into functions, scripts and buckets |
| `addons/gs_profiler/runtime/gs_profiler_server.gd` | `sv_profiler_*` on GameSpice Server's console and RCON, server samples, the query provider |
| `addons/gs_profiler/core/gs_profiler_native_calls.gd` | `GSProfilerNativeCalls`: calls per frame per native GameSpice Sim method (the gs_sim library's `GSSimCalls` counter, by name); off by default, nothing without the library; `begin`, then `end(top)` gives calls per process frame between them |
| `addons/gs_profiler/core/gs_profiler_lanes.gd` | The report's `native_split` (no class_name): native and script call totals per lane from sources a game registers (`add_source(key, callable)`), read at a recording's start and end only |
| `addons/gs_profiler/core/gs_profiler_metrics.gd` | engine monitors (frame, memory) and network bytes (a `GSMeteredPeer`, or ENet host statistics) |
| `addons/gs_profiler/ui/` | `gs_profiler_overlay.gd`, `gs_profiler_panel.gd`, `gs_profiler_graph.gd` (solid stacked area chart by band, Y legend of band start ms; cvars profiler_graph, _graph_height, _graph_scale_ms, _graph_frames, _graph_legend; data ring in core/gs_profiler_graph_data.gd), `gs_profiler_catalog_view.gd` (the list of everything it records), `gs_profiler_window.gd` (the panel over the game on Shift+F10, a gs_pointer_modal); look cvars `profiler_overlay_*`, `profiler_graph_col_px`, `profiler_overlay_merge_net` (net lines drawn in the profiler graph, GameSpice Menu's NetStat text hidden meanwhile); prefs saved to user://profiler_ui.cfg |
| `addons/gs_profiler/tools/gs_profiler_run.*` | the headless runner |
| `examples/` | `profiler_selftest` (the suite), `profiler_ui_selftest` (menu, catalog, look options, merge, prefs), `profiler_trace_selftest`, `profiler_detail_selftest` (timeline, groups, census, script functions, compare --diff), `profiler_demo` (what the screenshot renders), `spiky` (the runner's CI target) |
| `addons/gs_profiler/core/gs_profiler_perf_report.gd` (+ `_budget`, `_net_cost`, `_signals`, `_perf_baseline`, `_loads`) | the stable perf report v1.1 (additive `schema_minor`; v1 stays valid) (`perf-<stamp>.json`, [docs/perf-report.md](docs/perf-report.md), schema `docs/perf-report.schema.json`): changing a key means bumping `schema_version`; `examples/profiler_perf_selftest`, `tools/perf_report_check.py` |
| `addons/gs_profiler/core/gs_profiler_object_census.gd`, `runtime/gs_profiler_object_soak.gd` (use the statics directly; GSProfiler has no delegate, it is at its size limit) | non-node Objects by class: engine totals (objects, nodes, resources, other), the ones a script walk reaches by class (script variables, metas, containers, tweens), and the top growers per minute over a soak (`GSProfilerObjectSoak` node: `interval_sec`, `finish()` prints `OBJECT_GROWTH`); what the walk cannot reach is reported as `unreached_per_min` (a static or native holder); checked in `profiler_detail_selftest` |
| `addons/gs_profiler/core/gs_profiler_gpu_time.gd`, `_trace_art.gd`, `_upload.gd` | `render.gpu` (measured viewport/pass GPU ms, labelled fallback), the `.trace.html/.png` artifacts from folded stacks, the Nightly uploader (token from env/file only, never argv or logs); `tools/perf_upload.py` is the CLI twin |
| `addons/gs_profiler/tools/hotpath_capture.py` | the family's hot-path capture: every GDScript function per tick (and per frame on a GPU box with `--client`) across games, ranked port list ([runner](docs/runner.md)); tested by `hotpath_capture_test.py` beside it |
| `tools/perf_native.py`, `tools/perf_native_capture.sh` | launch-mode `perf record` of a headless run, and its fold, flame graph and per-category ms/tick tables ([deep-mode](docs/deep-mode.md)); tested by `tools/perf_native_test.py` |
| `tools/frozen_bench_to_perf.py` | a gs-game frozen-bench `FROZEN_BENCH` result as a perf report v1.1 for the ledger; tested by `tools/frozen_bench_to_perf_test.py` |
| `tools/sim_host_to_perf.py` | a game's sim-host bench log (`SIM_HOST` windows, growth and re-tier events) as per-rate phases, and with `--ingest` a perf report v1.1 plus `nightly perf ingest` (the ledger row); tested by `tools/sim_host_to_perf_test.py` |
| `tools/profile_compare.py` | compare two report JSONs; `--diff` for changes above the noise floor; tested by `tools/profile_compare_test.py` |
| `tools/screenshot.sh`, `tools/menu_tab_shot.gd` | render the demo, or (`menu`) GameSpice Menu's Advanced page with a profiler placed, under Xvfb |

## Rules that bite

- **Exactly one reader drains `GSFrameCost` per frame.** `GSHitchLog` does while enabled; never call `take()` elsewhere while a profiler runs.
- **`GSWeb.available()` is true on desktop** (the JavaScriptBridge singleton exists everywhere). Choose browser UI with `GSPlatform.is_web()`.
- **The runner adds the scene beside itself**; `change_scene_to_*` would free it.
- **`GSProfilerMetrics.net` drains ENet's host statistics** (`pop_statistic` resets them). Nothing else may pop them, and one `GSProfilerMetrics` per peer.
- Never name a GameSpice Server or GameSpice Server Query class in `addons/`; only the suite may.
- Headless frame times have no render cost; profile rendering on a GPU box.
- Every Godot run goes through `heavy -- timeout N`.
