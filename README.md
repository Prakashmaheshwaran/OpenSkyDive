<img src="Design/Logos/Pilot.png" width="112" alt="OpenSkyDive app icon">

# OpenSkyDive

A local-first macOS experiment in computer use. The **read-only perception lab** combines
Apple Vision, ScreenCaptureKit and Accessibility. It locates a text label in an image, outlines a unique match and
measures the time it took. It never moves the pointer, clicks or types.

## Launch the Mac app

Use macOS 14 or newer with the Swift 6 toolchain and macOS SDK. No API keys,
model weights or third-party packages are required.

```sh
git clone https://github.com/Prakashmaheshwaran/OpenSkyDive.git
cd OpenSkyDive
make run
```

1. The app starts with a generated document and outlines **Export**.
2. Switch the sample to **Duplicate** or **Missing**. Both should suppress the outline.
3. Press **Watch demo** for a moving target. Press **Stop** or Escape in the lab
   to cancel and clear the preview. No permissions are needed for the demo.
4. Choose **Changing frames** and **Run benchmark** to score the same sequence.
5. Optionally choose **Main display** and enter a visible label. **Scan** takes one
   screenshot. **Watch** streams changes until stopped. Both require Screen
   Recording. The app excludes itself and keeps previews in memory. It captures
   neither audio nor the cursor. Use **Clear** to discard a still image.
6. For a screen-free lookup choose **Accessibility** and **Inspect**, then switch
   to the target app within four seconds. This needs Accessibility permission
   in System Settings. The lab checks the focused window's titles and descriptions,
   skips secure fields and never requests field values. Results use global points
   from the upper left, restricted to the main display. Large or slow windows
   can exceed the 512-element or 1.5-second search budget.

The app writes no screen images to disk and makes no network requests.
The optional Python benchmark downloads model files separately. It only receives
generated fixtures from the Makefile.

## Development commands

| Command | Purpose |
| --- | --- |
| `make app` | Build and ad-hoc sign the local bundle at `.build/OpenSkyDive.app` |
| `make run` | Build and open the app |
| `make check` | Compile and run permission-free checks, then validate the app manifest |
| `make benchmark` | Print release-mode OCR metrics as JSON |
| `make benchmark-motion` | Run Vision on 40 distinct generated images |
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
timestamp is available. Idle periods may produce no updates.

Both changing-frame benchmarks use 1280 × 800 images with 24 unique targets,
8 duplicates and 8 absent targets. The first inference is timed separately.
The remaining 39 supply p50 and p95. All 40 count toward accuracy. An answer
must land inside the single button or identify the correct reason to abstain.

The optional [UI-Venus benchmark](Scripts/venus.py) requires [uv](https://docs.astral.sh/uv/).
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

## Where to contribute

- [Pipeline](Sources/OpenSkyDive/Pipeline.swift) defines the Grounder interface,
  typed detection results, capture and freshness check.
- [Benchmark](Sources/OpenSkyDive/Benchmark.swift) generates the fixtures and scores results.
- [App](Sources/OpenSkyDive/SkyApp.swift) manages preview sessions and cancellation.
- [CLI](Sources/OpenSkyDive/Runner.swift) exercises the latest-frame buffer.
- [Checks](Tests/Checks.swift) covers matching, timing and session replacement.

Next experiments include live capture latency, comparing Accessibility and
Vision on the same window, and a separate Dexter gesture benchmark. Autonomous actions and voice control
are outside this milestone. Please run `make check` before submitting changes.
For performance results, include the chip, macOS version, input size, cache state
and what was timed. Avoid attaching private screenshots.

Independent project, unaffiliated with OpenAI. [MIT license](LICENSE).
