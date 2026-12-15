<img src="Design/Logos/Pilot.png" width="96" alt="OpenSkyDive app icon">

# OpenSkyDive

[![Release](https://img.shields.io/github/v/release/Prakashmaheshwaran/OpenSkyDive?label=release&color=00846e)](https://github.com/Prakashmaheshwaran/OpenSkyDive/releases/latest)
[![Download for macOS](https://img.shields.io/badge/macOS-Download%20DMG-345882)](https://github.com/Prakashmaheshwaran/OpenSkyDive/releases/download/v0.4.4/OpenSkyDive-0.4.4.dmg)
[![License](https://img.shields.io/badge/license-MIT-465365)](LICENSE)

**Press ⌥ Space and tell your Mac what you want to do.** Ask a question about the window in front of you, get a pointer to the right control, or ask the assistant to carry out a task. You can speak or type, interrupt, and correct it along the way.

OpenSkyDive is an independent, open-source alternative to [OpenAI Skydive](https://openai.com/index/meet-skydive/). It can work entirely on your Mac. It is experimental and has a [different set of capabilities and limits](#openskydive-vs-openai-skydive).

<img src="Design/Assistant.png" width="556" alt="OpenSkyDive on-device panel with Act and Guide modes and a user asking where to change a chart type">

**[Download OpenSkyDive 0.4.4 for Mac (.dmg)](https://github.com/Prakashmaheshwaran/OpenSkyDive/releases/download/v0.4.4/OpenSkyDive-0.4.4.dmg)** · [ZIP](https://github.com/Prakashmaheshwaran/OpenSkyDive/releases/download/v0.4.4/OpenSkyDive-0.4.4.zip) · [Release notes and checksums](https://github.com/Prakashmaheshwaran/OpenSkyDive/releases/tag/v0.4.4) · [Tags](https://github.com/Prakashmaheshwaran/OpenSkyDive/tags)

## Get started

1. Quit any older copy from the menu bar. Open the DMG, drag **OpenSkyDive** into **Applications**, eject the disk image and launch the app from Applications. The universal app supports macOS 14 or later on Apple silicon and Intel. The app inside both downloads is signed with Developer ID and notarized by Apple.
2. Look for **On device**. If Apple Intelligence is available on macOS 26 or later, you can start without an account or API key. On other Apple silicon Macs, you can download **Local Vision** from the setup panel. Intel Macs need a [separate model provider](#choose-a-model).
3. Enable **Accessibility** in System Settings → Privacy & Security so the assistant can read controls and act. **Screen Recording** is optional. It adds front-window text recognition and, with a compatible model, image understanding. Open the panel’s **Settings** and click **Refresh**. Reopen the app if macOS asks you to.
4. Type or say *Could you work out 37 times 12 in Calculator?* in the panel. If the panel is hidden, press **⌥ Space**. Review the input and target. Check the display for **444**.

## Work with it

| When you want to… | Try this |
| --- | --- |
| Understand a window | Ask *What changed on this screen?* with **Watch changes** on, or *Which of these events overlaps my design review?* |
| Find something without changing it | Choose **Guide** and ask *Where do I change the chart type?* |
| See several controls together | Try *Show me where to crop, rotate and export.* A local model can number up to six targets in one window. |
| Use a highlighted control | Switch to **Act** and say *Make that change for me.* |
| Give a task with constraints | Ask *Draft a reply accepting the invitation and offering to bring tea. Don’t send it.* |
| Start somewhere new | In a text editor, try *Start a fresh document with “Packing list” on the first line. Keep this one intact.* |
| Work with selected text | Select a paragraph in an editor. Choose **Use selection** and ask *Rewrite this in two sentences and keep the numbers.* |
| Correct the task | Press **⌥ Space** while it works, or speak again in a voice session. Try *Keep the wording and change the date to Friday.* |
| Take over | Use **Stop**, press **Esc** during the task, or use **⌃ ⌥ Esc**. You can also take control with the keyboard or mouse. |

**Voice** starts with **⌥ ⇧ Space** or the microphone button. Allow Microphone and Speech Recognition when asked. Speak naturally, then pause. On-device recognition must support your language. The session stays open for follow-ups and closes after 45 seconds of silence. You can edit a misheard request before its first action. For push-to-talk, select **Hold ⌥⇧ Space to talk** from the menu bar. Hold the keys while speaking and release to finish. If macOS prompts for access, grant it and press the shortcut again.

**Guide** shows you where to go. Try the highlighted step yourself, then choose **Next hint** to check the new window. With a local model, **Follow my clicks** can advance the walkthrough after you click the highlighted control. If the same hint appears again, follow along manually. You can switch to Act when you want the assistant to take over.

**Watch** follows one window for your next typed request. During a local voice session, use **Watch changes**. Turn it on before trying something, then ask *What did that notice say?* It keeps up to four recent sets of visible labels and settings for 12 seconds in memory on your Mac. For visual changes, select **Include images** on a supported local vision model. It can compare up to three views. Watch is optional, for read-only help, and can miss quick changes. Keep sensitive windows closed.

**Use selection** attaches text from a supported editor to one request on this Mac. Ask for an explanation in Guide or request a replacement in Act. To revise an unsent draft during review, press **⌥ Space** or speak again. For example, say *Make it shorter and keep the time.* The revised text needs a new approval. Use **Stop** to discard a proposal.

**Review** the highlighted target and exact proposed text. A prompt expires after 25 seconds. Button presses, text, key sequences, shortcuts, clicks and drags require confirmation. Click to approve. A spoken “yes” cannot approve a step. External providers also require review for app switches, focus changes and scrolling. With an on-device model you can enable that extra review in Settings. Stopping cancels pending steps. It cannot undo input already delivered.

**New session** in the menu bar clears recent conversation context. If another app owns a shortcut, the menu bar also gives you direct access to the assistant, voice, settings and stop controls.

## How it works

![A spoken or typed goal becomes a loop of observing the window, deciding on one step, reviewing the target and checking the result.](Design/Diagrams/workflow.svg)

The model chooses from the actions available in the current window. It can use native controls, visible text, keyboard input, scrolling and image coordinates. It gets a fresh observation after a step, so the next decision can depend on a new dialog, selection or result. There’s no vocabulary of app-specific commands to memorize.

When two applications are involved, it can carry a short, exact value from a visible source to an editable field in a named destination. For example, you can ask for the room on a class listing to be entered into the Location field of an open calendar draft. Check both the value and the destination before approving.

Some tasks need a fresh document, a separate tab or a search within the page. The local models can propose standard Mac shortcuts for these requests. OpenSkyDive waits for evidence of the new destination before offering to type. In apps that don’t expose the change, it stops and leaves the next step to you.

## Choose a model

| Setting | What you need | Where the task runs |
| --- | --- | --- |
| **Apple Intelligence** | A supported Mac with Apple Intelligence enabled on macOS 26+. Native image input needs a vision-capable system model on macOS 27+. | On this Mac. Earlier supported systems can use controls and recognized text. |
| **Local Vision** | Apple silicon and about 9 GB free. We recommend 16 GB or more of unified memory. Choose **Download 7.8 GB** for the private Ollama runtime and Qwen3.5 9B. | On this Mac after download. No account or API key. The first load can take a little longer. Use **Retry loading** after a temporary startup failure. |
| **Ollama** | A trusted local server at `127.0.0.1:11434` with your chosen model. Disable cloud access on that server. | Your own server controls how it processes and forwards data. |
| **Local server** | A trusted server with streaming Chat Completions at `127.0.0.1`. Enter the model ID and port, such as 1234 for LM Studio or 11434 for Ollama. | Uses the Freefall command format. Check what the server forwards. It must accept requests without a key. |
| **OpenRouter** | A provider/model ID and your own OpenRouter API key. API charges apply. | OpenRouter and the selected provider receive approved context. The key stays in memory until you quit the app. |
| **OpenAI API** | An API key with access to GPT-6.1 Terra. API charges apply. | OpenAI receives the approved context. The key stays in memory until you quit the app. |

**Privacy.** The default model runs locally. The panel keeps up to five recent exchanges in memory. Preferences and custom instructions are saved locally. With a separate server or cloud service, the app asks before sharing each app’s context for the task. This can include the request, conversation, instructions, window title, labels and visible text. External image sharing starts off. Images can show covered parts of a window. Sensitive-content detection is imperfect. Keep passwords, private records and irreversible actions under your control.

**Provider differences.** Watch changes, selection editing, numbered hints and automatic walkthroughs require Apple Intelligence or Local Vision. With an external provider and no Apple Intelligence, the assistant stops after filling fields. Ask for a separate step if you want to continue.

### Freefall integration

OpenSkyDive adapts [Freefall](https://github.com/walidboulanouar/freefall/tree/dc2e9f454c8125ddbcc7c9828c68d53159d7dcc0) for streaming commands, window change detection, keyboard layout handling, the animated pointer and push-to-talk. Choose **Local server** or **OpenRouter** to try its streaming approach. OpenSkyDive reads one complete command, checks it against the current window and asks for review before acting. The next decision uses a fresh view. A vision model can request a closer look at one region of an approved image. The app runs this in Swift without a separate Python installation. [Source credits and MIT license](THIRD_PARTY_NOTICES.md)

## OpenSkyDive vs OpenAI Skydive

![Skydive uses streaming audio and video with Terra. OpenSkyDive uses a transcript, controls and selected window images with a local model or a chosen provider.](Design/Diagrams/comparison.svg)

Both support spoken and typed requests, on-screen guidance, actions and corrections. OpenAI describes continuous audio and video inference with a separate agent cursor. OpenSkyDive transcribes speech, samples the front window at decision points or during Watch, and uses macOS input. It can miss transitions, choose a wrong control or stop early. Its pointer overlay is a visual guide, and mouse input can move your system pointer.

[Research, sources and design decisions](Design/Skydive.md) · [How OpenAI describes Skydive](https://help.openai.com/en/articles/20001745-using-skydive-on-your-mac)

## Benchmarks

OpenAI [reports](https://openai.com/index/meet-skydive/) that Skydive took about **2 minutes per OSWorld 2.1 task** versus about **11 minutes** for its previous ChatGPT computer use implementation with the same model and similar accuracy. In a separate visual reaction test, OpenAI reported a **17×** speedup at Default and **26×** at Fastest against GPT-6.1 Terra on the earlier Fast tier.

OpenSkyDive has no OSWorld 2.1 score or comparable reaction-time measurement. The results below are development checks on one M5 Pro Mac with 48 GB memory and macOS 27.2.1. They measure different things. There is no head-to-head speed or accuracy claim.

| OpenSkyDive check | Result | What was measured |
| --- | --- | --- |
| [Unfamiliar Mac app](Tests/Live/StudioExercise.swift) | 3/3 with Apple Intelligence and 3/3 with Local Vision | A real, disposable app. Point and act on a follow-up, edit a credit, change two settings. The harness approved only expected actions. |
| [16 shared regression suites](Design/Checks.md#results-for-044) | **128/138 Apple, 133/138 Qwen** | One run on simulated windows, text and generated images. The next rows show examples from this total. |
| [Synthetic windows](Tests/Live/ModelExercise.swift) | 6/6 Apple, 6/6 Qwen | App switching, keyboard entry, renaming, a follow-up, timetable reading and settings. |
| [Source and destination windows](Tests/Live/TransferExercise.swift) | 10/12 Apple, 11/12 Qwen | Simulated controls, changed values and corrections. The grader checks which fields changed and whether anything was submitted. |
| [Follow-up edits](Tests/Live/ModelExercise.swift) | 9/9 Apple, 8/9 Qwen | Corrections, interrupted edits and requests to leave work unsaved. |
| [Everyday workflows](Tests/Live/EverydayExercise.swift) | 6/8 Apple, 8/8 Qwen | New documents, searches, preferences, forms and navigation. |
| [Multi-step workflows](Tests/Live/WorkflowExercise.swift) | 5/6 Apple, 5/6 Qwen | Checks which actions took effect. Both models left the simulated call unchanged when asked to mute only the user. |
| [Quay](Tests/Live/QuayExercise.swift) | 10/11 Apple, 10/11 Qwen | Review versus submission, corrections, similar names and exceptions. |
| [Factual questions](Tests/Live/ReadingExercise.swift) | 15/18 Apple, 17/18 Qwen | Reading with constraints, including requests for a specific answer format. |
| [Recent image changes](Tests/Live/VisualHistoryExercise.swift) | 8/8 Apple, 8/8 Qwen | Comparing generated images with identical control labels. |

Apple means Apple Intelligence. Qwen means the Local Vision planner with Qwen3.5 9B running on this Mac. Both sometimes stopped early. For example, both highlighted a preview button when asked to display a document at actual size. The separate Freefall streaming option passed **6/6** synthetic window tasks and **7/9** follow-up edits with the same Qwen model and local Apple intent and keyboard checks.

These cases were used to improve the app. They are small regression suites, and results can vary with model and OS versions. The optional cloud path has offline request and response tests. This run did not exercise a paid API. [Reproduce the checks and see limitations](Design/Checks.md) or explore the [separate OCR and pointer benchmarks](Design/Lab.md).

## Build from source

Use a Swift 6 toolchain and a recent macOS SDK. Build with the macOS 27 SDK for the full Apple vision path.

```sh
git clone https://github.com/Prakashmaheshwaran/OpenSkyDive.git
cd OpenSkyDive
make check
make run
```

To contribute, start with the [agent loop](Sources/OpenSkyDive/AgentLoop.swift), [model interface](Sources/OpenSkyDive/Agent.swift), [desktop session](Sources/OpenSkyDive/DesktopSession.swift) or [assistant panel](Sources/OpenSkyDive/AssistantView.swift). Include a reproducible task with any behavior change. Please use synthetic examples that contain no private data.

<details>
<summary>Build and sign a distribution package</summary>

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

</details>
