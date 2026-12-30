<p align="right"><a href="../README.md">← Back to README</a></p>

# The headless runner

`res://addons/gs_profiler/tools/gs_profiler_run.tscn` loads a scene beside itself, waits out a warm-up, records it with a `GSProfiler` and prints:

- `PERF {json}`: `p50_ms`, `p95_ms`, `p99_ms`, `stall_ms` (worst frame), `spikes`, `frames`, `load_s`, `rss_mb`, `gpu`, `resolution`, `source`. This is the line the nightly perf budget already parses, so a game's `tools/perf_budget.sh --post` sends it to the `/qa` board's `perf` kind unchanged.
- `PROFILER {json}`: the report path, the scene, the budget, the spike count, spikes per cause with their period, and the top eight systems.
- The text report.

```bash
heavy -- timeout 120 godot --headless --path . res://addons/gs_profiler/tools/gs_profiler_run.tscn -- \
    --profile-scene res://tools/client_bench.tscn --profile-warmup 10 --profile-seconds 20 --profile-budget 16.7 \
    <the scene's own arguments>
```

| Argument | Default | Meaning |
| --- | --- | --- |
| `--profile-scene` | (required) | The scene to profile. |
| `--profile-warmup` | 5 | Seconds before recording starts. |
| `--profile-seconds` | 20 | Recording length. |
| `--profile-budget` | 33 | Spike threshold in ms. |
| `--profile-out` | user://profiles | Report directory. |
| `--profile-stay` | off | Do not quit when done. |
| `--profile-game`, `--profile-map`, `--profile-bots`, `--profile-role` | (none) | What the run was, written into the perf report (`game_id`, `map`, `bots`, `role`). |

The perf report v1 of the run (docs/perf-report.md) is also printed on one line as `PERF_REPORT_V1 {json}`, so a caller on another box gets it from stdout.

The scene's own arguments pass through untouched. Exit 0 when the report is written, 1 when it is not, 2 on bad arguments.

The scene is added beside the runner and made `current_scene` by hand; `change_scene_to_*` would free the runner with the old scene.

Headless, `gpu` is empty and `resolution` is `0x0`: frame times there measure scripts and physics only. Render cost needs a real GPU (the GPU boxes, through a game's `gpu.sh`).

## Hot-path capture

```
python3 addons/gs_profiler/tools/hotpath_capture.py --all            # or repo names, or worktree paths
python3 addons/gs_profiler/tools/hotpath_capture.py game-zombie-zone --client
```

One short server scene per game through `hv ... scene -d` (`--parallel`, default 3; offloads to PH), reusing a `<repo>-perfcap` worktree of origin/main. Writes `report.txt` (per game: addons vs game, GDScript vs Rust-with-script-rows, native calls; then the ranked port list), `port.tsv` and per-game JSON and logs under `~/logs/perf/capture/<stamp>/`. The preset is the game's `tools/perf.sh` exports, plus optional `HOTPATH_BOTS` (32), `HOTPATH_MAP`, `HOTPATH_WARMUP` (20), `HOTPATH_SECONDS` (15), `HOTPATH_ARGS` (extra scene arguments; the scene must outlast warmup plus window) `HOTPATH_TICK_FN` (`res://script.gd::func` whose calls are the game ticks, for a harness that runs several per physics step) and `HOTPATH_RULES` (regex of game-rule scripts, kept off the port list). The runner's `--profile-hotpath` flag prints the raw `HOTPATH {json}` line.

`tools/soak.tscn` and `tools/load_server.tscn` get shared default arguments, and `gs_bot/soak/` counts as harness. A function called fewer than 3 times in the window is one-off work and is not ported or totalled; a window under 30 ticks is marked WEAK and not ranked.

Limits: ms are under the script profiler (read shares), a function's self time includes the native calls it makes, and native methods are counted, not timed. The kind column is read from the source text.

`examples/spiky.tscn` is the CI target: one system costing 30 ms every half second, which the runner must name with its 0.50 s beat.
