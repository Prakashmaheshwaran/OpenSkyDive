# Third-party notices

## Freefall

OpenSkyDive adapts code from [walidboulanouar/freefall at commit `dc2e9f454c8125ddbcc7c9828c68d53159d7dcc0`](https://github.com/walidboulanouar/freefall/tree/dc2e9f454c8125ddbcc7c9828c68d53159d7dcc0).

Copyright (c) 2026 Freefall contributors. The [original MIT license](https://github.com/walidboulanouar/freefall/blob/dc2e9f454c8125ddbcc7c9828c68d53159d7dcc0/LICENSE) is reproduced in [Resources/Freefall-LICENSE.txt](Resources/Freefall-LICENSE.txt) and included in the app under `Contents/Resources/Freefall-LICENSE.txt`.

| Adaptation | Freefall sources at the pinned revision | OpenSkyDive implementation |
| --- | --- | --- |
| Press and release for push-to-talk | [FreefallApp](https://github.com/walidboulanouar/freefall/tree/dc2e9f454c8125ddbcc7c9828c68d53159d7dcc0/app/Sources/FreefallApp) · `main.swift`, `AppState.swift` | [AssistantShell](Sources/OpenSkyDive/AssistantShell.swift), [Voice](Sources/OpenSkyDive/Voice.swift) |
| Cursor trajectory, easing, trail and overlay panel | [FreefallClient/UI](https://github.com/walidboulanouar/freefall/tree/dc2e9f454c8125ddbcc7c9828c68d53159d7dcc0/app/Sources/FreefallClient/UI) · `Flight.swift`, `Theme.swift`, `Overlay.swift` | [PointerFlight](Sources/OpenSkyDive/PointerFlight.swift), [AgentPointer](Sources/OpenSkyDive/AgentPointer.swift) |
| Window change detection and handling idle capture | [FreefallClient](https://github.com/walidboulanouar/freefall/tree/dc2e9f454c8125ddbcc7c9828c68d53159d7dcc0/app/Sources/FreefallClient) · `FrameGate.swift`, `Capture.swift` and [ClientTests.swift](https://github.com/walidboulanouar/freefall/blob/dc2e9f454c8125ddbcc7c9828c68d53159d7dcc0/app/Tests/FreefallClientTests/ClientTests.swift) | [FrameGate](Sources/OpenSkyDive/FrameGate.swift), [WindowStream](Sources/OpenSkyDive/WindowStream.swift), [VisualTimeline](Sources/OpenSkyDive/VisualTimeline.swift), [tests](Tests/VisualTimelineChecks.swift) |
| Keyboard layout translation and paired key events | [KeyboardLayout.swift](https://github.com/walidboulanouar/freefall/blob/dc2e9f454c8125ddbcc7c9828c68d53159d7dcc0/app/Sources/FreefallClient/KeyboardLayout.swift) and [FreefallCore](https://github.com/walidboulanouar/freefall/tree/dc2e9f454c8125ddbcc7c9828c68d53159d7dcc0/app/Sources/FreefallCore) · `Keys.swift`, `EventPlan.swift` | [KeyboardLayout](Sources/OpenSkyDive/KeyboardLayout.swift), [DirectInput](Sources/OpenSkyDive/DirectInput.swift) |
| Command syntax, incremental parsing and planning prompts | [FreefallCore](https://github.com/walidboulanouar/freefall/tree/dc2e9f454c8125ddbcc7c9828c68d53159d7dcc0/app/Sources/FreefallCore) · `Commands.swift`, `Keys.swift` and [brain](https://github.com/walidboulanouar/freefall/tree/dc2e9f454c8125ddbcc7c9828c68d53159d7dcc0/src/freefall/brain) · `prompt.py`, `loop.py` | [FreefallCommands](Sources/OpenSkyDive/FreefallCommands.swift), [FreefallPlanner](Sources/OpenSkyDive/FreefallPlanner.swift) |
| Streaming Chat Completions support | [providers](https://github.com/walidboulanouar/freefall/tree/dc2e9f454c8125ddbcc7c9828c68d53159d7dcc0/src/freefall/providers) · `openai_compatible.py`, `openrouter.py`, `_http.py` | [FreefallPlanner](Sources/OpenSkyDive/FreefallPlanner.swift) |

These are Swift adaptations inside OpenSkyDive. The app uses on-device speech recognition and its own desktop executor. It does not launch Freefall’s Python service or queue a stream of actions for automatic execution.
