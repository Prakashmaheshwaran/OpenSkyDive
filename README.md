<img src="Design/Logos/Pilot.png" width="112" alt="OpenSkyDive app icon">

# OpenSkyDive

[![Latest release](https://img.shields.io/github/v/release/Prakashmaheshwaran/OpenSkyDive?label=release&color=00846e)](https://github.com/Prakashmaheshwaran/OpenSkyDive/releases/latest)
[![Download for macOS](https://img.shields.io/badge/macOS-Download%20DMG-345882)](https://github.com/Prakashmaheshwaran/OpenSkyDive/releases/download/v0.4.1/OpenSkyDive-0.4.1.dmg)

**An open-source, local-first alternative to OpenAI Skydive for macOS.**
Find a button by its label, review the match, then approve a single click or
Space press. OpenSkyDive uses Swift, Apple Vision and macOS Accessibility.
No ChatGPT account, API key or model download is required for the demo.

**[Download OpenSkyDive 0.4.1 for Mac (.dmg)](https://github.com/Prakashmaheshwaran/OpenSkyDive/releases/download/v0.4.1/OpenSkyDive-0.4.1.dmg)** · [Releases & checksums](https://github.com/Prakashmaheshwaran/OpenSkyDive/releases) · [Version tags](https://github.com/Prakashmaheshwaran/OpenSkyDive/tags) · [Build from source](#build-from-source)

## Install on Mac

Requires macOS 14 or later. The universal app includes Apple silicon and Intel builds.

1. Open the DMG and drag **OpenSkyDive** into **Applications**.
2. Eject the disk image and launch **OpenSkyDive** from Applications.
3. Try **Watch demo** to follow a moving button. The sample needs no permissions.
   Press **Stop** to see the frame timings.

> [!IMPORTANT]
> This community build is ad-hoc signed and has not been notarized by Apple.
> macOS may block the first launch. Only if you trust the download and have
> verified its checksum, follow [Apple’s first-launch instructions](https://support.apple.com/en-us/102445)
> under **System Settings → Privacy & Security → Open Anyway**.
> You can also build from source.

[Plan a command](#plan-a-command) · [Try a confirmed click](#try-a-confirmed-action) · [Compare benchmarks](#openskydive-vs-openai-skydive)

## How a click works

In **Combined** mode, type or dictate `Click Increment`. Review the plan, load
it, then choose **Inspect**. Apple Vision reads the screen while Accessibility
checks the focused window. Both must identify the same unique target.

[![A click on Increment requires agreement between Vision and Accessibility, your approval and a fresh target check. The app sends one click and can check for a new label.](Design/Diagrams/workflow.svg)](Design/Diagrams/workflow.svg)

Preview is the default. If the button moves, the window changes or the
confirmation expires, OpenSkyDive sends no input. You can also approve a
single Space press on a focused button.

## OpenSkyDive vs OpenAI Skydive

[OpenAI Skydive](https://openai.com/index/meet-skydive/) can navigate across
apps, type and respond to guidance during a task. OpenSkyDive is an independent,
MIT-licensed project focused on one supervised action at a time. It supports
typed commands and on-device US English dictation. You review each action
before it runs.

| Benchmark | What was measured | Reported result |
| --- | --- | --- |
| [OpenAI Skydive on OSWorld 2.1](https://openai.com/index/meet-skydive/) | Completing desktop tasks with GPT-6.1 Terra | About 2 minutes per task, compared with 11 minutes for OpenAI’s earlier ChatGPT computer use |
| [OpenSkyDive on changing frames](#changing-frames-and-local-models) | Apple Vision locating a label or identifying a missing or duplicate target on an M5 Pro | 40/40 correct, 5.5 ms warm median per image |
| OpenSkyDive stream replay | Frame age at detection for 120 generated frames on an M5 Pro | 11.2 ms median, 12.5 ms p95, 0 skipped |

OpenSkyDive has no OSWorld 2.1 result. Detecting a label measures just one part
of a desktop task, so these figures cannot establish which app is faster.

### How the local engines compare

[![Changing-screen benchmark on an M5 Pro. Apple Vision scored 40 of 40 at 5.5 ms, Dexter-1 scored 11 at 199.8 ms and UI-Venus scored 2 at 590 ms. Times are warm medians.](Design/Diagrams/benchmarks.svg)](Design/Diagrams/benchmarks.svg)

A correct answer locates the only **Export** button or identifies why there
is no single target. Dexter predicts a pointer position from two frames and
has no duplicate category. Vision and UI-Venus receive one frame each.
These scores cover this synthetic task only. Both optional models run
separately from desktop control.

[Benchmark methods](#changing-frames-and-local-models) · [Dexter with identical frames](Scripts/Dexter.md#does-the-preceding-frame-matter)

## Build from source

Use macOS 14 or newer with the Swift 6 toolchain and macOS SDK. No API keys,
model weights or third-party packages are required.

```sh
git clone https://github.com/Prakashmaheshwaran/OpenSkyDive.git
cd OpenSkyDive
make run
```

## Explore the app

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

The app writes no screen images to disk. Command planning and dictation use
on-device processing. There is no cloud fallback for speech.
The optional Python benchmarks download model files separately. They receive
only generated fixtures from the Makefile.

## Plan a command

In **Combined**, open **Plan command…**. Type a single command or choose
**Dictate**. Try `Find Export`, `Click Increment`, or `Press Space on Increment`.
Use double quotes around labels with punctuation or words like “and”.
**Preview plan** shows the action, exact target and optional expected text.
**Load plan** fills the controls. You can edit them before **Inspect**.
Editing the target resets the action and expectation.

The local parser accepts one step. On supported Macs with an available Apple
Foundation Model (macOS 26+), the model also classifies the verb using a
placeholder for the target. The parser supplies the labels. A disagreement
blocks the plan. When the model is unavailable, the parser works alone.
The CLI's `--plan` prints a proposal without inspecting or operating the desktop.

Dictation requires Microphone and Speech Recognition access and on-device
US English recognition. Partial text appears for up to 12 seconds. **Finish**
keeps the current text. **Discard recording** or saying “stop listening”
discards it. Voice cancellation only applies while dictating. The microphone
is off during inspection and execution. Use the review panel's **Cancel**
or **Stop** in the lab to interrupt a pending operation.

## Try a confirmed action

1. Run `make button-lab` in a second terminal. The separate test window has one
   **Increment** button and an in-memory counter. Keep it visible on the main display.
2. In OpenSkyDive, select **Combined**, enter **Increment** and leave **Preview only**
   selected. Click **Inspect** and switch to the test window within four seconds.
   Both Screen Recording and Accessibility permissions are required.
3. Inspect the preview. The outlined control must have one exact Accessibility
   match in the focused window and one matching Vision text line on the display.
   Each rectangle must contain the other's center after scaling.
4. To test a real click, choose **Review click**, inspect again and switch back.
   Check the app and label in the floating panel. Cancel or let it expire after
   20 seconds to send nothing. **Click once** requests a fresh scan and one click.
   Confirm that the counter increased by exactly one. **Review Space** also
   requires keyboard focus on that button. The next inspection defaults to preview.

To check the result on a fresh counter, plan
`Click "Increment" and expect "Activations · 1"` or enter `Activations · 1`
in the optional result field. Before sending input, the app checks that this
static Accessibility label is absent. After sending, it looks for one matching
title or description in the same focused window up to ten times over at most
two seconds. It reports missing, duplicate, changed-window and unavailable
results. Some apps expose text only as a value, which this check does not read.
Seeing the label cannot prove the action caused it. Stopping after dispatch
cancels verification only.

Input requires an enabled button under the center point. A changed app, window,
display, element or frame blocks execution. The fresh observation must be under
500 ms old at dispatch. The check and OS event delivery are separate operations,
so the screen can still change between them. Use the test window first. A sent
event does not verify the result, and the app never retries automatically.
The optional model benchmarks have no connection to the input path.

## Development commands

| Command | Purpose |
| --- | --- |
| `make dmg` | Package the universal app and SHA-256 checksum in `.build/dist/` |
| `make app` | Build and ad-hoc sign the local bundle at `.build/OpenSkyDive.app` |
| `make run` | Build and open the app |
| `make check` | Compile and run permission-free checks, then validate the app manifest |
| `make benchmark` | Print release-mode OCR metrics as JSON |
| `make benchmark-stream` | Replay 120 generated frames at a target of 30 fps and report age and skipped frames |
| `swift run OpenSkyDive --plan "Find Export"` | Preview a single local command as JSON |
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

The [Dexter-1 benchmark](Scripts/Dexter.md) measures one pointer prediction
from two frames. It scores unique hits and missing targets separately. Dexter
has no duplicate class. Its action sequence is discarded.

## Where to contribute

- [Pipeline](Sources/OpenSkyDive/Pipeline.swift) defines the Grounder interface,
  typed detection results, capture and freshness check.
- [Benchmark](Sources/OpenSkyDive/Benchmark.swift) generates the fixtures and scores results.
- [Fusion](Sources/OpenSkyDive/Fusion.swift) combines display OCR with focused-window controls.
- [Controlled input](Sources/OpenSkyDive/ControlledInput.swift) rechecks a single approved action.
- [App](Sources/OpenSkyDive/SkyApp.swift) manages preview sessions and cancellation.
- [CLI](Sources/OpenSkyDive/Runner.swift) exercises the latest-frame buffer.
- [Checks](Tests/Checks.swift) covers matching, timing and session replacement.

Next experiments include validating more real app outcomes and measuring
interruption latency during supervised input. Please run `make check` before submitting changes.
For performance results, include the chip, macOS version, input size, cache state
and what was timed. Avoid attaching private screenshots.

Independent project, unaffiliated with OpenAI. [MIT license](LICENSE).
