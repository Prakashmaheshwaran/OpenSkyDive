<img src="Design/Logos/Pilot.png" width="112" alt="OpenSkyDive app icon">

# OpenSkyDive

[![Latest release](https://img.shields.io/github/v/release/Prakashmaheshwaran/OpenSkyDive?label=release&color=00846e)](https://github.com/Prakashmaheshwaran/OpenSkyDive/releases/latest)
[![Download for macOS](https://img.shields.io/badge/macOS-Download%20DMG-345882)](https://github.com/Prakashmaheshwaran/OpenSkyDive/releases/download/v0.4.3/OpenSkyDive-0.4.3.dmg)

**A local, open-source command bar for macOS.** Press **Option + Space** over
any app and tell OpenSkyDive what to do. Open an app, find a control, scroll,
press a button or insert text without leaving the window you’re working in.

<img src="Design/Assistant.png" width="540" alt="OpenSkyDive floating command bar with a microphone, text entry and example requests">

**[Download OpenSkyDive 0.4.3 for Mac (.dmg)](https://github.com/Prakashmaheshwaran/OpenSkyDive/releases/download/v0.4.3/OpenSkyDive-0.4.3.dmg)** · [ZIP](https://github.com/Prakashmaheshwaran/OpenSkyDive/releases/download/v0.4.3/OpenSkyDive-0.4.3.zip) · [Releases & checksums](https://github.com/Prakashmaheshwaran/OpenSkyDive/releases) · [Version tags](https://github.com/Prakashmaheshwaran/OpenSkyDive/tags) · [Build from source](#build-from-source)

## Install on Mac

Requires macOS 14 or later. The universal app includes Apple silicon and Intel builds.

1. Quit any older copy of OpenSkyDive from its menu bar icon.
2. Open the DMG, drag **OpenSkyDive** into **Applications** and choose
   **Replace** if prompted. Eject the disk image.
3. Launch **OpenSkyDive** from Applications. If macOS asks whether to open
   an app downloaded from the internet, check the name and choose **Open**.
4. Type `Open Calculator` and press Return. This works without Accessibility
   permission. Use **Option + Space** to bring back the command bar.

OpenSkyDive 0.4.3 is signed with Developer ID and notarized by Apple.
If you see “Apple could not verify” on an older version, download the current
release and make sure you open the copy in Applications. You can also unzip
the ZIP and drag the same app into Applications.

## Try a task

| Say or type | What happens |
| --- | --- |
| `Open TextEdit then create a new document then type “Hello, world!”` | Opens TextEdit, checks for a new document and asks before inserting the text. |
| `Switch to Safari then scroll down` | Brings Safari forward and scrolls at the center of its window. |
| `Find the Export button` | Highlights a matching accessible label on the main display. |
| `Click “Save”` | Highlights the button and asks you to confirm. |

**Option + Space** shows the command bar. Press **Option + Shift + Space** or
click the microphone to speak. A final transcript or about 1.7 seconds of
silence starts the task. Tap the mic again to finish early. Say “stop listening”
during dictation to discard it. Dictation uses on-device US English recognition
and requires Microphone and Speech Recognition permissions.

**Escape** or **Control + Option + Escape** stops pending steps. Option + Space
during a task interrupts it for a new command. If another app owns a shortcut,
use the menu bar. Actions already delivered cannot be undone by Stop.

### What the assistant can control

Grant **Accessibility** to OpenSkyDive when prompted for desktop control.
The command bar does not require Screen Recording. The assistant checks up to
eight steps before starting. Opening apps, scrolling, finding controls and
creating a TextEdit document run immediately. Button presses and text insertion
require a separate confirmation per action, which expires after 20 seconds.
OpenSkyDive checks the target again before acting. The highlight leaves your
mouse pointer in place.

Use exact labels and double quotes for text containing “and” or “then”.
Place the caret in a supported editable field with no selection. Secure fields,
custom controls without Accessibility support, and ambiguous matches can block
a task. If a step fails, check the app before repeating the request.

## OpenSkyDive vs OpenAI Skydive

OpenSkyDive is an independent, MIT-licensed alternative for a limited set of
desktop tasks. [OpenAI Skydive](https://openai.com/index/meet-skydive/)
supports broader navigation and live spoken guidance. OpenSkyDive follows
explicit commands. It can use Apple’s on-device model for some read-only
lookup questions. It does not continuously listen, reason about arbitrary
screens or infer a workflow from an open-ended goal.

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

### Signing a release

Open **Xcode → Settings → Apple Accounts** and sign in to a team with
[Developer ID signing access](https://developer.apple.com/help/account/certificates/create-developer-id-certificates/).
Run `make notarized-dmg` with full Xcode installed. If there are multiple teams
or no local distribution identity, pass `DEVELOPMENT_TEAM=YOURTEAMID` to make.
Xcode can use the team’s cloud-managed Developer ID. The build does not need
a private key file, a password in the repository, or an App Store submission.

The command builds a universal app with the hardened runtime and microphone
access, then asks Xcode to sign it and submit it to Apple. If you interrupt
the wait, run the same command again with the same build. It resumes the
submission saved in `.build/notary/`. Keep that archive until Apple responds.

After Apple approves the app, Xcode exports it with a stapled ticket. The
script packages that app in a DMG and a ZIP, checks both copies with Gatekeeper
and writes SHA-256 checksums in `.build/dist/notarized/`. The signature and
ticket cover the app inside each download. Publishing is a separate step.

## Developer lab

Run `swift run OpenSkyDive --lab` to open the earlier perception lab for
generated scenes, OCR, display streaming and combined Vision and Accessibility
experiments. Only lab features that capture the display require Screen Recording.
The following diagram describes the lab’s combined check.

[![Lab workflow from OCR and Accessibility through review and a confirmed click](Design/Diagrams/workflow.svg)](Design/Diagrams/workflow.svg)

## Development commands

| Command | Purpose |
| --- | --- |
| `make dmg` | Build an ad-hoc test image in `.build/dist/local/` |
| `make notarized-dmg` | Sign and notarize the app, then verify and package the DMG and ZIP |
| `make app` | Build and ad-hoc sign the local bundle at `.build/OpenSkyDive.app` |
| `make run` | Build and open the app |
| `make check-live` | Run a real typing and button test in a disposable process with terminal Accessibility access |
| `swift run OpenSkyDive --task "Open Safari then scroll down"` | Print assistant steps without executing |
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
- [Command bar](Sources/OpenSkyDive/AssistantView.swift) shows requests, progress and approval prompts.
- [Task planner](Sources/OpenSkyDive/TaskPlanner.swift) parses explicit steps.
- [Assistant](Sources/OpenSkyDive/AssistantModel.swift) manages execution and cancellation.
- [Desktop actions](Sources/OpenSkyDive/DesktopActions.swift) validates and controls native elements.
- [CLI](Sources/OpenSkyDive/Runner.swift) exercises the latest-frame buffer.
- [Checks](Tests/Checks.swift) covers matching, timing and session replacement.

Next experiments include validating more real app outcomes and measuring
interruption latency during supervised input. Please run `make check` before submitting changes.
For performance results, include the chip, macOS version, input size, cache state
and what was timed. Avoid attaching private screenshots.

Independent project, unaffiliated with OpenAI. [MIT license](LICENSE).
