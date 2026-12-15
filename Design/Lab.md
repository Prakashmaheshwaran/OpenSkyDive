# Perception lab

Run `swift run OpenSkyDive --lab` to open the earlier perception lab for
generated scenes, OCR, display streaming and combined Vision and Accessibility
experiments. Only lab features that capture the display require Screen Recording.
The following diagram describes the lab’s combined check.

[![Lab workflow from OCR and Accessibility through review and a confirmed click](Diagrams/lab.svg)](Diagrams/lab.svg)

## How the local engines compare

[![Changing-screen benchmark on an M5 Pro. Apple Vision scored 40 of 40 at 5.5 ms, Dexter-1 scored 11 at 199.8 ms and UI-Venus scored 2 at 590 ms. Times are warm medians.](Diagrams/benchmarks.svg)](Diagrams/benchmarks.svg)

A correct answer locates the only **Export** button or identifies why there
is no single target. Dexter predicts a pointer position from two frames and
has no duplicate category. Vision and UI-Venus receive one frame each.
These scores cover this synthetic task only. Both optional models run
separately from desktop control.

[Benchmark methods](#changing-frames-and-local-models) · [Dexter with identical frames](../Scripts/Dexter.md#does-the-preceding-frame-matter)

## Development commands

| Command | Purpose |
| --- | --- |
| `make dmg` | Build an ad-hoc test image in `.build/dist/local/` |
| `make notarized-dmg` | Sign and notarize the app, then verify and package the DMG and ZIP |
| `make app` | Build and ad-hoc sign the local bundle at `.build/OpenSkyDive.app` |
| `make run` | Build and open the app |
| `make check-live` | Run a real typing and button test in a disposable process with terminal Accessibility access |
| `swift run OpenSkyDive --task "Open Safari then scroll down"` | Ask Apple Intelligence for a first proposal with no desktop access |
| `make check` | Compile and run permission-free checks, then validate the app manifest |
| `make benchmark` | Print release-mode OCR metrics as JSON |
| `make benchmark-stream` | Replay 120 generated frames at a target of 30 fps and report age and skipped frames |
| `swift run OpenSkyDive --plan "Find Export"` | Preview one developer lab command as JSON |
| `make benchmark-motion` | Run Vision on 40 distinct generated images |
| `make button-lab` | Open a disposable counter window for manual input tests |
| `make benchmark-dexter` | Measure Dexter-1 pointer predictions with uv and Apple silicon |
| `make benchmark-venus` | Run UI-Venus locally on the same 40 images with uv and Apple silicon |
| `swift run OpenSkyDive --ax "Export"` | Inspect another app after a four-second delay |
| `swift run OpenSkyDive` | Simulate a slow consumer and a producer of 12 frames |
| `swift run OpenSkyDive --find "Continue"` | Sample the main display 12 times from the CLI |

The CLI can see its terminal window. Hide it or use another display to avoid
matching the command itself. The CLI retains only the newest waiting frame.
The simulation uses an artificial delay and does not measure model performance.

## How to interpret the results

Apple Vision matches the top recognition candidate for a complete line,
ignoring case. Coordinates refer to the image in pixels from the upper left.
A text match alone cannot establish that the target is a clickable control.
Scans suppress proposals at 500 ms or older. Stop invalidates pending results,
although an in-flight Vision request may finish computing.

The repeated-frame benchmark warms up once on each of three 960 × 400 generated images, then
runs ten rounds. It checks the target center against the expected button and
requires the expected missing or duplicate result on negative examples.
A false proposal is an incorrect positive location. A missed target is a
failure on the single-target image. A wrong location can count toward both.
p50 and p95 use nearest-rank timings for recognition and matching only.
Capture, rendering, model planning, user input and app response are excluded.
Repeated fixtures are a regression check, not an estimate of desktop accuracy.

### Changing frames and local models

The stream requests up to 30 frames per second and keeps one waiting frame.
The skipped count covers frames delivered to the buffer that OCR didn't process.
The lab reports frame age at detection, including delivery delay when a display
timestamp is available. Idle periods may produce no updates. Stop shows
session totals and median and p95 frame age for the last 120 scans. The
synthetic stream benchmark uses this same buffer and consumer. It includes
the first scan and waiting time after rendering. It excludes display capture,
fixture rendering, UI drawing and event delivery.

The changing-frame benchmarks use 1280 × 800 images with 24 unique targets,
8 duplicates and 8 absent targets. The first inference is timed separately.
The remaining 39 supply p50 and p95. All 40 count toward accuracy. An answer
must land inside the single button or identify the correct reason to abstain.

The optional [UI-Venus benchmark](../Scripts/venus.py) requires [uv](https://docs.astral.sh/uv/).
It fetches a pinned [6-bit MLX checkpoint](https://huggingface.co/mlx-community/UI-Venus-1.5-2B-6bit)
(about 2.3 GiB) and Python dependencies into local caches. It times preprocessing
and greedy generation after loading the model and decoding each PNG. Per-case
answers go to stderr. Malformed JSON counts as incorrect. This evaluates one
prompt on simple text buttons. It cannot establish general GUI accuracy or
end-to-end interaction latency.

On an M5 Pro with 48 GB (macOS 27.2.1), one release run of Vision scored
40/40 with a 5.5 ms warm median and 6.0 ms p95. UI-Venus scored 2/40 with
a 590 ms warm median and 617 ms p95. It returned a point in all 16 negative
cases. A second run reproduced the score. Keep this adapter experimental until
the prompt, image preprocessing and quantization have been independently
checked against the original checkpoint.

The [Dexter-1 benchmark](../Scripts/Dexter.md) measures one pointer prediction
from two frames. It scores unique hits and missing targets separately. Dexter
has no duplicate class. Its action sequence is discarded.

## Source files

The lab uses [Pipeline](../Sources/OpenSkyDive/Pipeline.swift), [Benchmark](../Sources/OpenSkyDive/Benchmark.swift) and [Fusion](../Sources/OpenSkyDive/Fusion.swift). [Runner](../Sources/OpenSkyDive/Runner.swift) selects the command-line mode. See the [desktop assistant](../README.md) for the end-user experience.
