<img src="Design/Logos/Pilot.png" width="112" alt="OpenSkyDive app icon">

# OpenSkyDive

A local-first macOS experiment in computer use. The first milestone is a **read-only
perception lab**. It locates a text label in an image, outlines a unique match and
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
3. Choose **Run benchmark** for a repeatable local Vision test.
4. Optionally select **Main display**, enter a complete visible label and press
   **Scan**. macOS may ask for Screen Recording permission. The app excludes its
   own windows. Use **Clear** to discard the current preview.

The app takes one screenshot per explicit display scan. It keeps the image in
memory while showing it. It writes no screen images to disk and makes no network
requests. Use generated samples when working with sensitive information.

## Development commands

| Command | Purpose |
| --- | --- |
| `make app` | Build and ad-hoc sign the local bundle at `.build/OpenSkyDive.app` |
| `make run` | Build and open the app |
| `make check` | Compile and run permission-free checks, then validate the app manifest |
| `make benchmark` | Print release-mode OCR metrics as JSON |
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

The benchmark warms up once on each of three 960 × 400 generated images, then
runs ten rounds. It checks the target center against the expected button and
requires the expected missing or duplicate result on negative examples.
A false proposal is an incorrect positive location. A missed target is a
failure on the single-target image. A wrong location can count toward both.
p50 and p95 use nearest-rank timings for recognition and matching only.
Capture, rendering, model planning, user input and app response are excluded.
Repeated fixtures are a regression check, not an estimate of desktop accuracy.

## Where to contribute

- [Pipeline](Sources/OpenSkyDive/Pipeline.swift) defines the Grounder interface,
  typed detection results, capture and freshness check.
- [Benchmark](Sources/OpenSkyDive/Benchmark.swift) generates the fixtures and scores results.
- [App](Sources/OpenSkyDive/SkyApp.swift) manages preview sessions and cancellation.
- [CLI](Sources/OpenSkyDive/Runner.swift) exercises the latest-frame buffer.
- [Checks](Tests/Checks.swift) covers matching, timing and session replacement.

Next experiments include changed-frame capture latency, Accessibility target
verification and local model comparisons. Autonomous actions and voice control
are outside this milestone. Please run `make check` before submitting changes.
For performance results, include the chip, macOS version, input size, cache state
and what was timed. Avoid attaching private screenshots.

Independent project, unaffiliated with OpenAI. [MIT license](LICENSE).
