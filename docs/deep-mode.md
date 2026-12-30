<p align="right"><a href="../README.md">← Back to README</a></p>

# Deep mode

The call tree stops where the game's own spans stop. When the time is inside the engine (the physics step, a query, the renderer) and the tree's `step` or `self_ms` is not enough, deep mode samples native stacks for the length of the recording.

## The choice

| Option | Gives | Cost | Verdict |
| --- | --- | --- | --- |
| Godot's built-in profiler | Script functions and the engine's frame phases, in the editor | Needs the editor's debugger attached; a custom `EngineProfiler` only runs with it | Not for players' or servers' builds, so not used. |
| Linux `perf` | Native stacks of every thread, engine and driver included, at a fixed rate | Nothing inside the game; needs perf installed and `kernel.perf_event_paranoid` 2 or less | Chosen: no engine change, attaches to any running build. |
| Tracy | Exact zones with a live viewer | A custom engine build with Tracy compiled in, and a viewer | Worth it only for a long engine investigation; the same symbols build below is the starting point. |

## Turning it on

Set `profiler_deep 1` (or `--profiler-deep=1`). Each recording then runs

```
perf record -g -F 999 -p <game pid> -o <record_dir>/perf-<time>.data -- sleep <seconds>
```

and perf stops on its own. The report's `deep` key and the `Deep mode:` text line name the file, or say why it could not start (not Linux, perf not installed, paranoid level too high).

Read the samples with:

```
perf report -i perf-<time>.data --no-children
perf script -i perf-<time>.data | inferno-collapse-perf | inferno-flamegraph > engine.svg
```

inferno is not on the boxes. `tools/perf_native.py` needs only Python and perf. It folds and categorises the samples, renders the flame graph, and gives the tables:

```
python3 tools/perf_native.py perf-<time>.data --out DIR [--hz 66] [--thread main|all|NAME] [--top 30]
```

| Output | What |
| --- | --- |
| `stacks.folded` | the folded stacks |
| `flame.svg` | the flame graph, coloured by category |
| `summary.md` and `summary.json` | ms per tick in each category (gdscript, engine, jolt, rust, kernel, libc), GDScript functions by inclusive time, top self and inclusive frames with their library, and threads |

Helper frames such as Variant, StringName and malloc are charged to the category of the frame that called them. A text input of `perf script -F comm,pid,tid,time,ip,sym,dso` works too, for a box without the binaries.

## Launch mode: a headless run from the start

`profiler_deep` records a game that is already running. To profile a headless bench or server from launch, use `tools/perf_native_capture.sh --out DIR [--freq 499] [--delay 20] [--seconds 60] [--callgraph fp|dwarf|lbr] -- COMMAND...`. It starts COMMAND, waits out the delay, then records the process and all its threads for the window. It writes `perf.data`, `run.log` and `capture.json` (rate, window, lost samples). It refuses when `kernel.perf_event_paranoid` is above 2 and never changes that setting. For named engine frames, run a release export with a symbols build (below):

```
<symbols template> --main-pack <export>/game.pck --headless -- <args>
```

To measure the sampling overhead, compare the same run with and without perf: gs-game's `gs_game_frozen_bench.sh` gives the run without perf.

## Symbols

The official engine binary is stripped, so its frames show as addresses. For named engine frames build the engine with symbols on the build VM, not a developer machine:

```
scons platform=linuxbsd target=template_release debug_symbols=yes production=yes
```

and run the game with that binary for the deep recording. The same source tree is where a Tracy build would start.

## Texture census

`GSProfilerTextureCensus.snapshot(top)` lists the textures the renderer holds, biggest first: path, size, format, MB, bits per pixel and whether the format is block-compressed, plus the compressed and uncompressed totals and a count of uncompressed textures with a side of 2048 px or more.
It reads `RenderingServer.texture_debug_usage`, so it needs a GPU renderer; a headless run returns `available: false`.
Mipmaps are inside the byte count, so an uncompressed RGBA8 texture with mips shows 42.7 bpp and a DXT5 one 10.7.
