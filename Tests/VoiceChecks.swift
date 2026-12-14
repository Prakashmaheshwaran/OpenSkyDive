import Foundation

@MainActor
func runVoiceChecks() async throws {
  // No recognizer, audio engine or permission requests in these tests.
  var events = [Voice.Receiver]()
  var closed = 0
  let voice = Voice { receive in
    events.append(receive)
    return { closed += 1 }
  }
  func waitFor(_ condition: () -> Bool) async throws {
    for _ in 0..<200 where !condition() { try await Task.sleep(for: .milliseconds(5)) }
    precondition(condition(), "Voice state transition timed out")
  }

  precondition(!voice.active && events.isEmpty)
  voice.start()
  voice.start()
  try await waitFor { events.count == 1 }
  events[0](.text("Click", final: false))
  precondition(voice.active && voice.transcript == "Click")
  events[0](.text("Click Increment", final: false))
  voice.finish()
  precondition(!voice.active && closed == 1 && voice.transcript == "Click Increment")
  voice.start()
  try await waitFor { events.count == 2 }
  events[0](.text("Stale draft", final: true))
  precondition(voice.active && voice.transcript.isEmpty)
  events[1](.text("Click Stop", final: true))
  precondition(!voice.active && voice.transcript == "Click Stop" && closed == 2)

  for command in [
    "STOP!", "Cancel", "Click Increment. Stop listening.", "Find Export, cancel dictation",
  ] {
    let index = events.count
    voice.start()
    try await waitFor { events.count == index + 1 }
    events[index](.text("Find", final: false))
    events[index](.text(command, final: false))
    precondition(!voice.active && voice.transcript.isEmpty && closed == index + 1)
  }

  let index = events.count
  voice.start()
  try await waitFor { events.count == index + 1 }
  events[index](.text("Find Export", final: false))
  events[index](.failed)
  precondition(!voice.active && voice.transcript.isEmpty && closed == index + 1)

  let timeout = Voice(limit: .milliseconds(10)) { _ in return { closed += 1 } }
  timeout.start()
  try await waitFor { !timeout.active }
  precondition(closed == events.count + 1)

  var submitted = [String]()
  voice.onCommand = { submitted.append($0) }
  voice.start()
  try await waitFor { voice.active && events.count == index + 2 }
  events.last?(.text("Open Calculator", final: true))
  precondition(submitted == ["Open Calculator"] && !voice.active)
  voice.start()
  try await waitFor { events.count == index + 3 }
  events.last?(.text("Scroll down", final: false))
  events.last?(.text("Stop", final: true))
  precondition(submitted == ["Open Calculator"] && !voice.active)

  let denied = Voice { _ in throw Failure("Denied") }
  denied.start()
  try await waitFor { !denied.active }
  precondition(denied.status == "Denied")

  // A late permission callback must release its resources even if cancellation came first.
  var permission: CheckedContinuation<Void, Never>?
  var released = false
  let delayed = Voice { _ in
    await withCheckedContinuation { permission = $0 }
    return { released = true }
  }
  delayed.start()
  try await waitFor { permission != nil }
  delayed.cancel()
  permission?.resume()
  try await waitFor { released }
  precondition(!delayed.active && delayed.transcript.isEmpty)
}
