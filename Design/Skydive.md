# What Skydive does and how OpenSkyDive approaches it

In **Guide**, ask “Where can I change the chart type?” OpenSkyDive can mark a control while you make the change. In **Act**, ask it to open the control and check the proposed target before agreeing. If you change your mind, press **⌥ Space** to steer or **Esc** to stop while work is in progress. Stopping cannot undo an action already delivered.

OpenSkyDive is an independent macOS project. The comparison below uses OpenAI’s published descriptions of Skydive and the code in this repository. It makes no claim of feature parity or equivalent performance.

## What OpenAI has disclosed

- [Meet Skydive](https://openai.com/index/meet-skydive/) describes GPT-6.1 Terra receiving ongoing desktop video and speech as the user and the agent work. That lets it see transitions, interpret timing and start responding before a complete turn has arrived. The article describes an optimized inference stack and desktop control software.
- [Using Skydive on your Mac](https://help.openai.com/en/articles/20001745-using-skydive-on-your-mac) describes guidance, a separate cursor, voice and text steering, taking over, speed controls, and permissions. A major part of the experience is knowing what the agent is about to do and being able to stop it.
- [OpenAI’s Skydive safety evaluation](https://deploymentsafety.openai.com/gpt-6-1-terra/skydive) covers risks specific to live desktop control and the safeguards OpenAI evaluated. In particular, messages and documents visible to an agent can contain hostile instructions.
- The public [GPT-6.1 Terra model page](https://developers.openai.com/api/docs/models/gpt-6.1-terra) lists text and image input. The [computer use guide](https://developers.openai.com/api/docs/guides/tools-computer-use) describes an application executing actions and returning a new observation to the model. Those interfaces let developers build a desktop agent. Neither page describes how to reproduce Skydive’s continuous speech and video pipeline.

OpenAI’s [published speed comparisons](https://openai.com/index/meet-skydive/) compare its own systems. OpenSkyDive has no corresponding OSWorld 2.1 result or matched reaction-time measurement. Its [development checks](Checks.md) test individual capabilities and workflows. They cannot establish which product is faster or more accurate.

## What runs on your Mac

![Comparison of context, models and control](Diagrams/comparison.svg)

1. **Choose how to speak.** Press **⌥⇧ Space** for a voice session. A pause sends each request. For a single request, enable **Hold ⌥⇧ Space to talk** in the menu bar. Release closes the microphone immediately. [Voice](../Sources/OpenSkyDive/Voice.swift) requires both release and a final on-device transcript before sending. An unfinished transcript expires after 1.5 seconds following release. If macOS asks for permission, press again after setup. A spoken “yes” cannot approve a review.
2. **Look at the active window.** [WindowContext](../Sources/OpenSkyDive/WindowContext.swift) reads a bounded Accessibility snapshot. With permission, [WindowStream](../Sources/OpenSkyDive/WindowStream.swift) uses [ScreenCaptureKit](https://developer.apple.com/documentation/screencapturekit/scstream) to follow that window during the task. It keeps the latest available frame. The planner sees selected observations at decision time. The app does not stream a live video feed to a model.
3. **Decide on one action.** The [Apple planner](../Sources/OpenSkyDive/OnDeviceModel.swift), [managed local planner](../Sources/OpenSkyDive/LocalStrategy.swift) or a configured provider can propose a [limited set of operations](../Sources/OpenSkyDive/Agent.swift). In local mode, “What’s this?” can use a [single pointer position](../Sources/OpenSkyDive/PointerContext.swift) sampled when the task begins. A point over the assistant panel is ignored. The hint alone never authorizes a click.
4. **Check the proposal.** The [desktop session](../Sources/OpenSkyDive/DesktopSession.swift) shows the target or text and checks the application, window and relevant focus or visibility before delivery. A review expires after 25 seconds. Clicks, drags, text, key sequences, shortcuts and ordinary button presses require review. Some navigation, including focusing an editor or scrolling, can proceed automatically. Turn on navigation review for more control. The model cannot run arbitrary scripts.
5. **Observe again.** The [agent loop](../Sources/OpenSkyDive/AgentLoop.swift) checks a new observation against the last one. It distinguishes posting input from confirming the requested result. It limits repeated operations and stops on uncertainty about delivery. It can still interpret a valid screen change incorrectly. Review what happened in the app.
6. **Continue or correct.** The panel keeps up to five short exchanges in memory. For a simple transfer it can carry a short, exact [value from a source window](../Sources/OpenSkyDive/WindowTransfer.swift) into an editable field in another application, with a review before entry. That operation ends at insertion. A follow-up can specify the next step.

## What stays live between steps?

- With Apple Intelligence or Local Vision, choose **Watch** before a typed question or **Watch changes** during a continuous voice session. Typed watch ends at the next request or after 45 seconds. While idle, the app waits about 650 milliseconds between samples. The [label history](../Sources/OpenSkyDive/WindowTimeline.swift) keeps up to four states from the last 12 seconds and omits editable fields. A change of window or title clears earlier context.
- **Include images** is a separate opt-in for supported local vision models with Screen Recording access. The [visual history](../Sources/OpenSkyDive/VisualTimeline.swift) keeps up to three recent views in memory over the same 12 seconds. It skips windows with detected editable fields. The [change detector](../Sources/OpenSkyDive/FrameGate.swift) uses brightness differences to locate likely edits, then the app checks pixel colors. Brief changes can fall between samples. Neither history grants permission to act.
- During a [guided walkthrough](../Sources/OpenSkyDive/Guidance.swift), the **Follow my clicks** option listens for your next click on the highlighted target. After a short delay the app reads the foreground again in Guide mode. Each hint expires after 18 seconds. A walkthrough ends after at most eight advances or three minutes. The next hint can use a dialog in the same app. It cannot click a control.
- Asking where several things are can produce [numbered highlights](../Sources/OpenSkyDive/Callouts.swift) for two to six targets. The model first interprets the request without seeing the window. It then matches the requested items to visible controls. The app checks the complete group again before showing it. The numbers indicate the order of the request. They do not authorize any clicks.
- [Writing assistance](../Sources/OpenSkyDive/WritingPlanner.swift) takes a different path for explicit text attachments and interrupted drafts. The planner receives the passage or proposed wording, your request and style preferences. It can ask a question, reply or offer replacement text. A new review is required before any edit. Switching providers or ending the session discards the attachment.

## What does streaming mean here?

OpenSkyDive adapts [Freefall code](../THIRD_PARTY_NOTICES.md) for push-to-talk, cursor animation, frame comparison, keyboard translation and a streaming command format. These features run in Swift. The [animated pointer](../Sources/OpenSkyDive/AgentPointer.swift) is a click-through drawing. It stays still with Reduce Motion enabled and can appear directly beside a target when an animation would cover a control or the review panel. Actual mouse input can move your system pointer.

**Local server** and **OpenRouter** use the [streaming planner](../Sources/OpenSkyDive/FreefallPlanner.swift). A compatible server returns text in pieces. The [parser](../Sources/OpenSkyDive/FreefallCommands.swift) takes one complete proposal for the current observation. It discards later commands and rejects an incomplete stream. If image sharing is enabled, a model can request one magnified crop of the same window image. The desktop executor still applies the usual review and target checks. This stream carries model replies. The app does not send continuous desktop video or microphone audio.

**Ollama** and **OpenAI API** use a separate [structured response path](../Sources/OpenSkyDive/RemoteModel.swift). All four externally configured destinations require a sharing review for each app during the task. A request can include recent conversation, custom instructions, results, visible text, controls and window title. External image sharing starts off. Watch history, selection editing, numbered hints and automatic walkthroughs require Apple Intelligence or managed Local Vision.

A local server must expose streaming Chat Completions at `http://127.0.0.1:<port>/v1/chat/completions`. A service on your Mac can still forward requests elsewhere. OpenRouter routes requests to a model provider. Check how each service handles data before approving access. API charges may apply.

## How does it know where to type?

[Keyboard translation](../Sources/OpenSkyDive/KeyboardLayout.swift) checks the active layout before delivering reviewed shortcuts or printable key sequences. A changed layout, an input method or an unmappable key can stop delivery. A sequence is limited to 128 printable ASCII keys. For other text, ask for an insertion in an editable field.

An editor may ignore a shortcut, update its title during autosave or open a dialog while the previous document remains active. [Workspace checks](../Sources/OpenSkyDive/Workspace.swift) compare the windows before and after a reviewed shortcut. A new document or tab needs evidence such as a new window in the same process or another selected tab. An in-page search needs a newly focused editor. A title and status update alone cannot authorize text entry. If a subsequent Return could submit a field, the app shows the text again and checks the original field, contents and insertion point around the review.

These checks cover a limited set of standard shortcuts. The app may pause if a custom editor or a busy browser window exposes too little information. Always check the highlighted destination before accepting an edit.

## Why combine labels with images?

A name, role and selected state can distinguish two similar controls precisely. An image can reveal canvas objects or custom controls that Accessibility misses. The [Microsoft Hybrid Computer Use project](https://github.com/microsoft/Hybrid-Computer-Use) also explores combining UI structure with vision. Apple describes the [Foundation Models framework](https://developer.apple.com/videos/play/wwdc2026/241/) for local inference. OpenSkyDive can also run [Qwen3.5 9B](https://ollama.com/library/qwen3.5:9b) through a private Ollama process with [cloud features disabled](https://docs.ollama.com/faq).

The older [perception lab](Lab.md) measures how quickly several methods can locate a control in a generated image. This helps evaluate observation quality. It says little about following a conversation, choosing the right action or recognizing when to stop.

## Limits worth testing

- Speech recognition can mishear names and numbers. A correction can stop pending steps, but a step already delivered may require a manual undo. The speed setting adjusts pauses and cursor movement. It cannot accelerate the model or another app.
- Occluded or inaccessible controls, rapidly changing layouts, multiple similar records and multi-window workflows are difficult. A short task is easier to inspect and correct. A run is limited to 24 actions and five minutes, checked between steps.
- The model may misread a number, choose the wrong item, miss an exception or stop early. A visible result shows what the app displayed. It can still be wrong. Check every proposed edit before approving it.
- **Use selection** requires a focused, editable field that exposes a writable Accessibility text selection. It reads up to 2,048 UTF-16 units and 4,096 UTF-8 bytes. The attachment expires in two minutes. The app rechecks the field, range and original selection. After an insertion, correction of an entire field is limited to an unchanged, short, single-line value the assistant just entered. Select the passage again when working in a document.
- App and window text can include private information and misleading instructions. The local checks can miss sensitive content. Keep secrets, purchases, account security changes and irreversible work under your own control. Use Guide when you only want an explanation.
- The optional OpenAI connection uses structured responses with storage disabled and can incur API charges. Review [OpenAI’s API data controls](https://developers.openai.com/api/docs/guides/your-data) before sharing a window.

See the [benchmarks and reproduction commands](../README.md#benchmarks) for the scope of the tests.
