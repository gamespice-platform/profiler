<p align="right"><a href="../README.md">← Back to README</a></p>

# The profiler on a dedicated server

A headless server has no menu and no overlay, so its profiler is driven from GameSpice Server's console: the server's stdin, `server.cfg`, or RCON.

```gdscript
var prof := GSProfiler.new()
prof.config = GSProfilerConfig.new()
add_child(prof)
var res := GSProfilerServer.new().install(prof)   # finds gs_console, gs_server, gs_query_source in GSRegistry
```

`install` parents the controls under the profiler, so freeing the profiler takes the commands, cvars and query provider away again. Pass the console, server and query source explicitly when they are not registered. It fails with `CODE_UNSUPPORTED` when no gs-server console is found.

## Commands

All are registered through `GSConsole.add_source` with the `config` admin flag, the same gate as other `sv_` settings, so they work from the console and over RCON for an admin with that flag and are refused for everyone else. None is a chat command. Setting a `profiler_*` cvar needs the `cvar` admin flag, as every server cvar does.

| Command | Answers |
| --- | --- |
| `sv_profiler_record [seconds\|open]` | Starts a recording (default `profiler_record_seconds`); it stops itself when the time is up. `open` records until `sv_profiler_stop`. The reply names the directory, the stop reply names the file. |
| `sv_profiler_stop` | Stops it and writes `server-profile-<stamp>.json` and `.txt`, the same format as a client's. Replies with the absolute path. |
| `sv_profiler_status` | Watching, recording, elapsed, spikes, smoothed frame ms, the repeating beat, the directory and the last saved report. |
| `sv_profiler_frame` | FPS, frame, process and physics ms from the engine monitors, and the smoothed physics, script, render and wait phases. |
| `sv_profiler_hitches` | Spikes per cause, worst first, with the beat each repeats on. Empty until `profiler_enabled 1` or a recording. |
| `sv_profiler_systems [n]` | The n costliest systems reported through `GSFrameCost`. |
| `sv_profiler_memory` | Static memory, object, node, orphan and resource counts. |
| `sv_profiler_net` | Bytes in and out, rates since the last call, players and bots. |
| `sv_profiler_metrics` | Everything above as one JSON line, for a tool reading over RCON. |

Network bytes come from a `GSMeteredPeer` when the peer is one, otherwise from the ENet host's statistics, which this drains and sums; the plain ENet server peer has no other reader. `metered: false` means neither could be read (a WebSocket peer).

## Cvars

Every `profiler_*` setting in [design.md](design.md#configuration) is also a server cvar, so `server.cfg` can set them. The two that matter most on a server:

- `profiler_record_dir`: `user://profiles` unless set, the same as a client's; an absolute path is accepted. Everything a server writes is named `server-*` (`server-profile-<stamp>.json`, `server-perf-<stamp>.json`), so a solo server shares the client's directory and each keeps its own `profiler_keep_recordings`.
- `profiler_sample_hz`: metric samples per second in a recording's `samples`. On a server each sample has memory and counts, bytes in and out, players and bots.

## Remote reading

Over RCON every command above works as on the console. For a query client, `profiler_query 1` adds `profiler_ms`, `profiler_spikes`, `profiler_period`, `profiler_static_mb` and `profiler_nodes` to the GameSpice Server Query game section. It is off by default because the query answers anyone.

## Tested

`examples/profiler_selftest`'s server section installs on a real `GSConsole`, refuses RCON and chat callers without `config`, records and stops over RCON into an absolute directory, reads every metric command and the JSON line, checks the samples in the report, the query keys with `profiler_query` off and on, and that freeing the profiler removes everything.

## A solo listen server

A client that runs its server as a child process adds `GSProfilerCompanion` and calls `link(profiler, send)`, where `send` runs one console line on that server and returns the reply (`GSResult`, may be a coroutine). Every client recording (F10, `profiler_capture`, `record`) then records the server over the same window, and the server's report lands beside the client's as `server-profile-<stamp>.json/.txt/.folded`. The server needs `GSProfilerServer` installed and both processes must share a disk. Load the script by path (`res://addons/gs_profiler/runtime/gs_profiler_companion.gd`) so a build without it still parses.

A game wires both halves with two calls: `GSProfilerCompanion.child_args()` when it spawns the server process (before `--`) and `GSProfilerCompanion.attach(node, send_fn)` in the client.

## GDScript function times

Every report has the named sections and native timers. Per-function GDScript times (`script_functions`) come only from a **debug build started with `-d`**: the editor binary or a debug export. Such a process records them in every recording (`profiler_script_top` rows, 100 when 0); `child_args()` passes `-d` on to the server process. A dedicated server is started as `godot --headless -d --ignore-error-breaks ...`.

A release export cannot give them: `GDScriptLanguage::profiling_start` and `profiling_get_accumulated_data` (`modules/gdscript/gdscript.cpp`) are compiled only with `DEBUG_ENABLED`, so `-d` yields an empty table. That holds for client and server alike.
