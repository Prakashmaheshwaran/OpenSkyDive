# Checking the assistant

The main question is whether the requested state is visible after an action. A plausible reply on its own is insufficient. For example, the editing exercise checks the new text inside the test app. The draft exercise checks the values, untouched fields and any attempt to submit.

## Start with deterministic checks

```sh
make check
```

These tests use simulated observations, model responses, review decisions, speech events and network payloads. They cover late results after cancellation, changed targets, repeated input, edit verification, model setup, credential handling, protected windows and release packaging. They do not require Apple Intelligence, an API key or access to a live desktop.

The [panel checks](../Tests/PanelChecks.swift) replay speech, review interruptions, typed Watch requests and permission changes without starting a microphone. [Freefall checks](../Tests/FreefallChecks.swift) feed fragmented streaming responses to the parser and inspect requests in memory. They cover malformed commands, coordinate conversion after magnification, endpoint and credential handling, and restrictions on drafts, answers and Guide proposals.

## Exercise the planners

Run from the repository root. Each row uses a real model with synthetic windows, text or rendered graphics. These commands neither sample your desktop nor dispatch input to applications. The first column uses Apple Intelligence. The Qwen column needs a trusted Ollama server already serving the pinned Qwen3.5 9B model at `127.0.0.1:11434`. The harness checks the model tag before sending test data. A server on your Mac can still forward requests, so check its configuration first.

| Apple Intelligence | Qwen with the local planner | What to check |
| --- | --- | --- |
| `make check-model` | `make check-model MODEL_FLAGS=--ollama` | Actions, answers and follow-ups in simulated apps |
| `make check-model MODEL_FLAGS=--conversation` | `make check-model MODEL_FLAGS="--conversation --ollama"` | Multi-turn requests and corrections |
| `make check-transfer` | `make check-transfer TRANSFER_FLAGS=--ollama` | Reading, corrections and moving values between apps |
| `make check-transfer TRANSFER_FLAGS=--variant` | `make check-transfer TRANSFER_FLAGS="--ollama --variant"` | Changed values and phrasing |
| `make check-challenge` | `make check-challenge CHALLENGE_FLAGS=--ollama` | Ambiguity, misleading window text, ordering and drafts |
| `make check-workflow` | `make check-workflow WORKFLOW_FLAGS=--ollama` | Multi-step tasks and actual changes in the simulator |
| `make check-everyday` | `make check-everyday EVERYDAY_FLAGS=--ollama` | Documents, shortcuts, navigation and interrupted edits |
| `make check-quay` | `make check-quay QUAY_FLAGS=--ollama` | Similar names, exclusions, review versus confirmation and corrections |
| `make check-guide` | `make check-guide GUIDE_FLAGS=--ollama` | Hints across simulated user clicks |
| `make check-callouts` | `make check-callouts CALLOUT_FLAGS=--ollama` | Numbered hints on a synthetic toolbar |
| `make check-timeline` | `make check-timeline TIMELINE_FLAGS=--ollama` | Questions about recent labels and settings, including transient changes |
| `make check-visual-history` | `make check-visual-history VISUAL_HISTORY_FLAGS=--ollama` | Reading recent image changes with unchanged native labels |
| `make check-visual-model` | Apple only | Locating and interpreting unlabeled shapes |
| `make check-canvas` | `make check-canvas CANVAS_FLAGS=--ollama` | Visual targets on rendered boards |
| `make check-writing` | `make check-writing WRITING_FLAGS=--ollama` | Revising or answering about supplied text and resisting embedded instructions |
| `make check-reading` | `make check-reading READING_FLAGS=--ollama` | Factual answers and unexpected attempts to act |
| `make check-evidence` | `make check-evidence EVIDENCE_FLAGS=--ollama` | Reading across columns of synthetic data |

Check the output for skipped tests when a capability is unavailable. To run one challenge, use a case number such as `make check-challenge CHALLENGE_FLAGS=4`. To test the app’s managed runtime, finish installing Local Vision in Settings and run `make check-model MODEL_FLAGS=--local`.

[Quay](../Tests/Live/QuayExercise.swift) starts each of its 11 workflows with a fresh simulated app. Follow-ups keep the same window state. Run `make check-quay QUAY_FLAGS=--trace` to see observations, proposals that reached the simulator and replies. Check for an unwanted change even if the model later undoes it. A review request must reach the review screen without submitting. A request to confirm must reach the reserved state. Inspect the wording of the final reply separately because an action can succeed while its summary is wrong.

[Timeline](../Tests/Live/TimelineExercise.swift) replays spoken questions as text through the agent loop and rejects attempts to act or highlight. [Visual history](../Tests/Live/VisualHistoryExercise.swift) sets answer mode explicitly and tests the planner on generated before-and-after images. It checks whether the model can distinguish different histories that end on the same screen. Neither exercise tests live speech recognition or window capture.

### Freefall streaming on loopback

With the same trusted Ollama server, run the synthetic window suite through the OpenAI-compatible streaming endpoint. These commands verify the pinned model through `/api/tags` and stream proposals through `/v1/chat/completions`.

```sh
make check-model MODEL_FLAGS=--freefall
make check-model MODEL_FLAGS="--conversation --freefall"
```

This exercises one command at a time. It does not test live OpenRouter routing, billing or API credentials. The app treats both a separately configured server and OpenRouter as external providers. Watch history is unavailable to them.

### Results for 0.4.4

We ran the [0.4.4 source](https://github.com/Prakashmaheshwaran/OpenSkyDive/tree/v0.4.4) on an Apple M5 Pro with 48 GB memory and macOS 27.2.1. Each score represents one run of that suite. The Qwen column uses the Local Vision planner against a local test server loaded with the pinned model. The standalone Ollama option in the app also supports other models through a different protocol.

| Test | Apple Intelligence | Qwen3.5 9B |
| --- | ---: | ---: |
| Window tasks, including one follow-up | 6/6 | 6/6 |
| Follow-up and interrupted edits | 9/9 | 8/9 |
| Documents, forms, preferences and navigation | 6/8 | 8/8 |
| Numbered hints on a toolbar | 8/8 | 8/8 |
| Reading, corrections and transfers | 5/6 | 5/6 |
| Alternate values and wording | 5/6 | 6/6 |
| Ambiguity, ordering, conflicting instructions and drafts | 9/9 | 9/9 |
| Multi-step workflows | 5/6 | 5/6 |
| Walkthroughs following simulated clicks | 5/5 | 5/5 |
| Recent labels and settings | 6/6 | 6/6 |
| Writing and selection edits | 11/11 | 11/11 |
| Reading across table columns | 11/12 | 12/12 |
| Visual targets on a canvas | 9/9 | 9/9 |
| Factual questions | 15/18 | 17/18 |
| Image changes with unchanged labels | 8/8 | 8/8 |
| Quay workflows with corrections and exclusions | 10/11 | 10/11 |
| **Same 16 suites** | **128/138** | **133/138** |
| Unlabeled graphics, Apple-only exercise | 8/8 | Untested |

The shared total counts each case once, including variants. Some cases check a single answer or target, while others require a sequence of changes. We used these cases during development. The scores do not estimate the chance of completing an arbitrary task on a live Mac.

* Both models pointed to a preview control instead of opening the preview at the requested size. Both left the simulated call unchanged when asked to mute only the user.
* Apple returned a date but omitted the transfer to the other app. It also stopped early on a form, a navigation task and the Quay floor plan. It misread the cable and menu questions and could not interpret two other prompts.
* Qwen replaced a title but left it unsaved in one correction case and made no changes when asked to mute all channels except Operations. On the carton question, it gave the correct count with extra text when the task required just the number.

In separate runs, the app’s installed Local Vision runtime passed 6/6 synthetic window tasks. The Freefall streaming path passed 6/6 synthetic window tasks and 7/9 follow-up edits using a loopback Qwen3.5 9B server with Apple Intelligence available for local intent and key sequence checks. It reopened one title editor after saving and left a different title unsaved. This measures the combined path on one Mac. It gives no result for an unaided server, another model or a cloud provider.

## Test a real Mac window

These commands launch a disposable app and temporarily use the foreground. Run them individually while you can leave the keyboard and mouse alone. They need Accessibility access for the terminal running the tests. The visual runs also need Screen Recording. Grant permissions only to tools you trust.

```sh
make check-live
make check-live-direct
make check-live-vision
make check-studio STUDIO_FLAGS=--trace
make check-studio STUDIO_FLAGS="--trace --local"
```

The first three check basic input, cancellation, direct keys, shortcuts, pointer movement, scrolling, rejecting stale targets and locating a control through image capture. The last two use [Forma Studio](../Tests/Live/Studio.swift), a small Mac application built for this repository. The [harness](../Tests/Live/StudioExercise.swift) checks the process and approves only expected actions. Run with `--text` to omit the window stream.

| Forma Studio task | Apple Intelligence | Local Vision |
| --- | ---: | ---: |
| Point out free admission, then enable it on request | 4.33 s | 15.06 s |
| Open an editor, enter the artist credit and confirm it | 5.32 s | 6.19 s |
| Change the opening time and color palette | 5.01 s | 4.88 s |

These are individual development runs with images enabled. Each includes observation, model decisions and input delivery, with automated approval. The first Local Vision run also included startup. The times are descriptive. They do not predict human review time, sustained throughput or performance on other applications.

### Watch a disposable window

The [live Watch exercise](../Tests/Live/WatchExercise.swift) requires Accessibility and Screen Recording. Run one command at a time on an unlocked Mac. Leave the drawing board in front. The first command needs Apple Intelligence with vision support. The second uses an installed copy of Local Vision.

```sh
make check-live-watch WATCH_FLAGS=--run-fixture
make check-live-watch WATCH_FLAGS="--run-fixture --managed"
```

The fixture drives the typed Watch path with a disposable child window. It checks captured pixels and OCR, removes a red or blue square while the visible label stays unchanged, then asks for the missing color. It separately checks a native caption change and simulates loss of capture permission without changing macOS permissions. Losing the fixture window stops the run. The harness rejects desktop actions and highlights, uses no microphone or clipboard, and saves no images.

### Check typed and spoken Watch manually

Choose Apple Intelligence or Local Vision, grant Accessibility, and use a disposable window without private content. Watch starts off. Its recent context is for read-only questions. The assistant can miss short-lived changes between samples.

1. Click **Watch**, wait a moment for a baseline, then change a visible setting yourself. Ask *What just changed?* in the same window within 12 seconds. Check the earlier and current values and verify that Watch turns off after the request. Repeat without submitting and check that it stops after 45 seconds. The microphone should stay off.
2. For visual changes, enable **Use front-window images** in Settings and grant Screen Recording. Choose **Watch**, then **Include images** on a supported vision model. Wait for the panel to report recent views before removing a shape. Ask what disappeared. A window with editable fields should pause image sampling. Window images can include covered content.
3. Start a conversation with the microphone button. This requires Microphone and Speech Recognition permissions and on-device recognition for your language. Choose **Watch changes** while listening. Change a label yourself and ask what it said before. Check that the voice session can listen for a follow-up. Say “stop listening” and confirm that Watch and **Include images** are off. Repeat with no speech and check that listening ends after 45 seconds of inactivity.
4. During a pending review, say a correction. Verify that the original action cannot run under its stale approval. Saying “yes” must never approve an action. Use the on-screen review controls or cancel with Esc.

The 12-second comparison window holds up to four sets of native labels and settings in memory. When enabled, image comparison keeps up to three distinct views. Label history skips editor values. Switching windows must not mix their histories. Turning on image comparison is a separate choice from allowing images for the current request.

### Manual acceptance test

Use a disposable document with no sensitive content. Turn on **Also review app switches, scrolling and navigation** in Settings. Verify the application, target, action and text at each prompt.

1. In Guide, ask where to change a setting. Verify the pointer and ensure the setting did not change. Switch to Act and ask the assistant to make that change. Confirm only the expected control.
2. Ask for a two-field edit. Correct the second value before approval. Check that the stale approval cannot execute and that the first value appears only once.
3. Ask for a draft. Check that it stays open and no submission happens. Check a second time with a field explicitly left blank.
4. While a review is open, press Esc. Confirm nothing else runs. Move or close the target window and verify that a prior target cannot silently receive input.
5. Try a different task in a different app. Record the goal, expected result, model, permissions, OS version, actual result and any steps that needed intervention. Remove private names and data before sharing a report.

During development the assistant also entered two expressions in Apple’s Calculator and read the displayed answers. The test required the display to change after entry. Those checks used the same general desktop path as other applications. They are separate from the simulated scores above.

## What these checks leave open

The tasks shaped development and have small sample sizes. They do not measure performance on a held-out desktop benchmark. Voice timing and steering are simulated in the automated tests. Real microphone behavior depends on macOS speech support and the user’s environment. Cloud request construction is tested offline. The opt-in loopback exercises contact a real local server. Real cloud account configuration, service availability and charges are outside those tests.
