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
  precondition(voice.listening)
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

  let blocked = Voice { _ in throw Voice.Permission.microphone }
  blocked.startConversation()
  try await waitFor { !blocked.active }
  precondition(blocked.problem?.permission == .microphone)
  precondition(blocked.problem?.message == blocked.status)
  blocked.clearProblem()
  precondition(blocked.problem == nil)

  // A late permission callback must release its resources even if cancellation came first.
  var permission: CheckedContinuation<Void, Never>?
  var released = false
  let delayed = Voice { _ in
    await withCheckedContinuation { permission = $0 }
    return { released = true }
  }
  delayed.start()
  try await waitFor { permission != nil }
  precondition(delayed.active && !delayed.listening)
  delayed.cancel()
  permission?.resume()
  try await waitFor { released }
  precondition(!delayed.active && !delayed.listening && delayed.transcript.isEmpty)

  // Push-to-talk requires both a release and a final. Partial results never
  // reach model preview or auto-submit, and the key does not open a watch.
  var heldEvents = [Voice.Receiver]()
  var heldCommands = [String]()
  var heldClosed = 0
  var heldIgnored = 0
  var heldStops = 0
  let held = Voice { receive in
    heldEvents.append(receive)
    return { heldClosed += 1 }
  }
  held.onCommand = { heldCommands.append($0) }
  held.onDraft = { _ in preconditionFailure("Held drafts must not run preview") }
  held.onListening = { preconditionFailure("A hold must not open a window watch") }
  held.onIgnoredConfirmation = { heldIgnored += 1 }
  held.onStop = { heldStops += 1 }
  held.startHold()
  held.startHold()
  try await waitFor { held.listening }
  precondition(held.holding && !held.conversational && heldEvents.count == 1)
  heldEvents[0](.text("Open", final: false))
  held.releaseHold()
  held.releaseHold()
  precondition(!held.listening && heldClosed == 1 && held.active && heldCommands.isEmpty)
  heldEvents[0](.text("Open Notes", final: true))
  heldEvents[0](.text("Late final", final: true))
  precondition(!held.holding && !held.active && heldCommands == ["Open Notes"])
  held.startHold()
  try await waitFor { held.listening }
  heldEvents[1](.text("Select all", final: true))
  held.finish()
  precondition(!held.listening && heldClosed == 2 && heldCommands.count == 1)
  held.releaseHold()
  held.releaseHold()
  precondition(heldCommands == ["Open Notes", "Select all"])
  held.startHold()
  try await waitFor { held.listening }
  heldEvents[2](.text("Yes, please", final: true))
  held.releaseHold()
  precondition(heldIgnored == 1 && heldCommands.count == 2 && held.transcript.isEmpty)
  held.startHold()
  try await waitFor { held.listening }
  heldEvents[3](.text("Cancel", final: false))
  held.releaseHold()
  heldEvents[3](.text("Cancelled request", final: true))
  precondition(heldStops == 1 && heldClosed == 4 && !held.active && heldCommands.count == 2)
  held.startHold()
  try await waitFor { held.listening }
  held.releaseHold()
  held.cancel()
  heldEvents[4](.text("Ignore this", final: true))
  precondition(!held.active && heldClosed == 5 && heldCommands.count == 2)
  held.startHold()
  try await waitFor { held.listening }
  heldEvents[5](.text("Correction", final: true))
  held.discardDraft()
  held.releaseHold()
  precondition(!held.active && heldClosed == 6 && heldCommands.count == 2)

  var authorization: CheckedContinuation<Void, Never>?
  var lateHold: Voice.Receiver?
  var lateClosed = 0
  let authorizing = Voice { receive in
    lateHold = receive
    await withCheckedContinuation { authorization = $0 }
    return { lateClosed += 1 }
  }
  authorizing.onCommand = { _ in preconditionFailure("Sent after release during permission") }
  authorizing.startHold()
  try await waitFor { authorization != nil }
  authorizing.releaseHold()
  authorization?.resume()
  try await waitFor { lateClosed == 1 }
  lateHold?(.text("Never send", final: true))
  precondition(!authorizing.active && !authorizing.listening && authorizing.transcript.isEmpty)

  let lostRelease = Voice(limit: .milliseconds(20)) { _ in return {} }
  lostRelease.startHold()
  try await waitFor { !lostRelease.active }
  precondition(!lostRelease.holding && lostRelease.problem != nil)

  // Each receiver is one recognition task. The conversation stays active across turns.
  var turns = [Voice.Receiver]()
  var releases = 0
  var commands = [String]()
  var starts = 0
  var stops = 0
  let chat = Voice(utterancePause: .milliseconds(25)) { receive in
    turns.append(receive)
    return { releases += 1 }
  }
  chat.onCommand = { commands.append($0) }
  chat.onSpeechStart = { starts += 1 }
  chat.onStop = { stops += 1 }
  chat.startConversation()
  chat.startConversation()
  chat.start()
  precondition(chat.active && chat.conversational)
  try await waitFor { turns.count == 1 }
  turns[0](.text("  ...  ", final: false))
  precondition(starts == 0 && chat.transcript.isEmpty)
  turns[0](.text("Open", final: false))
  precondition(chat.editableDraft == "Open")
  precondition(starts == 1 && commands.isEmpty && chat.transcript == "Open")
  turns[0](.text("Open Calculator", final: false))
  turns[0](.text("Open Calculator.", final: true))
  precondition(chat.active && chat.conversational && chat.transcript.isEmpty)
  precondition(starts == 1 && releases == 1 && commands == ["Open Calculator."])
  turns[0](.failed)
  turns[0](.text("Another command", final: true))
  try await waitFor { turns.count == 2 }
  precondition(chat.active && starts == 1 && commands.count == 1)
  turns[1](.text("Add 45 and 876", final: false))
  turns[1](.text("Add 45 and 876", final: false))
  try await waitFor { turns.count == 3 }
  turns[1](.text("Wrong late final", final: true))
  precondition(starts == 2 && commands == ["Open Calculator.", "Add 45 and 876"])
  precondition(chat.active && chat.transcript.isEmpty && releases == 2)
  turns[2](.text("Yes, please.", final: false))
  precondition(chat.editableDraft == nil)
  turns[2](.text("Yes, please.", final: true))
  try await waitFor { turns.count == 4 }
  precondition(chat.status.contains("can’t approve"))
  precondition(starts == 3 && releases == 3 && commands.count == 2)
  turns[3](.text("Click Stop", final: false))
  chat.finish()
  chat.finish()
  turns[3](.text("Click Stop", final: true))
  precondition(!chat.active && !chat.conversational && releases == 4)
  precondition(commands.count == 3 && commands.last == "Click Stop" && stops == 0)

  chat.startConversation()
  try await waitFor { turns.count == 5 }
  turns[4](.text("Stop listening!", final: false))
  turns[4](.text("Stop listening!", final: true))
  precondition(!chat.active && !chat.conversational && chat.transcript.isEmpty)
  precondition(stops == 1 && releases == 5 && commands.count == 3)
  chat.startConversation()
  try await waitFor { turns.count == 6 }
  turns[5](.text("Find the", final: false))
  turns[5](.text("Cancel", final: true))
  precondition(!chat.active && stops == 2 && releases == 6 && commands.count == 3)
  chat.startConversation()
  try await waitFor { turns.count == 7 }
  turns[6](.text("Unfinished", final: false))
  turns[6](.failed)
  precondition(!chat.active && !chat.conversational && releases == 7)
  precondition(chat.problem != nil)
  chat.startConversation()
  precondition(chat.problem == nil)
  try await waitFor { turns.count == 8 }
  turns[7](.text("Never send", final: false))
  chat.cancel()
  precondition(!chat.active && chat.transcript.isEmpty && releases == 8)
  try await Task.sleep(for: .milliseconds(50))
  precondition(commands.count == 3 && stops == 2 && turns.count == 8)

  // Callbacks can synchronously cancel the conversation, including while accepting a final.
  chat.onSpeechStart = { [weak chat] in chat?.cancel() }
  chat.startConversation()
  try await waitFor { turns.count == 9 }
  turns[8](.text("Ignore me", final: true))
  precondition(!chat.active && commands.count == 3 && releases == 9)
  chat.onSpeechStart = nil
  chat.onCommand = { [weak chat] _ in chat?.cancel() }
  chat.startConversation()
  try await waitFor { turns.count == 10 }
  turns[9](.text("Stop after this", final: true))
  precondition(!chat.active && releases == 10)

  var idleOpens = 0
  var idleCloses = 0
  let quiet = Voice(idleLimit: .milliseconds(20)) { _ in
    idleOpens += 1
    return { idleCloses += 1 }
  }
  quiet.startConversation()
  try await waitFor { !quiet.active }
  precondition(!quiet.conversational && idleOpens == 1 && idleCloses == 1)
  precondition(quiet.status.contains("Microphone off") && turns.count == 10)

  var waiting: CheckedContinuation<Void, Never>?
  var pendingClosed = 0
  let pending = Voice(idleLimit: .milliseconds(25)) { _ in
    await withCheckedContinuation { waiting = $0 }
    return { pendingClosed += 1 }
  }
  pending.startConversation()
  try await waitFor { waiting != nil }
  try await waitFor { !pending.active }
  waiting?.resume()
  try await waitFor { pendingClosed == 1 }
  precondition(!pending.active && !pending.conversational)

  var attempts = 0
  var first: Voice.Receiver?
  let failsOnRestart = Voice { receive in
    attempts += 1
    if attempts == 1 {
      first = receive
      return {}
    }
    throw Failure("Unavailable")
  }
  failsOnRestart.startConversation()
  try await waitFor { first != nil }
  first?(.text("Hello", final: true))
  try await waitFor { !failsOnRestart.active }
  precondition(attempts == 2 && failsOnRestart.status == "Unavailable")

  // A follow-up creates a new command, even when the assistant just pointed to a
  // control. Bare approvals must never be forwarded to accept a pending ticket.
  var followUpTurns = [Voice.Receiver]()
  var followUps = [String]()
  var interruptions = 0
  var ignored = 0
  var activity = [Bool]()
  let guided = Voice { receive in
    followUpTurns.append(receive)
    return {}
  }
  guided.onSpeechStart = { interruptions += 1 }
  guided.onCommand = { followUps.append($0) }
  guided.onIgnoredConfirmation = { ignored += 1 }
  guided.onActivityChange = { activity.append($0) }
  guided.startConversation()
  let utterances = ["Where is it?", "Do it.", "Go ahead", "Yes", "Confirm", "Approve"]
  for (i, text) in utterances.enumerated() {
    try await waitFor { followUpTurns.count == i + 1 }
    followUpTurns[i](.text(text, final: true))
    precondition(guided.active && guided.conversational && interruptions == i + 1)
  }
  try await waitFor { followUpTurns.count == 7 }
  precondition(ignored == 3 && activity == [true])
  followUpTurns[6](.text("Yes", final: false))
  guided.finish()
  precondition(ignored == 4 && !guided.active && activity == [true, false])
  guided.startConversation()
  try await waitFor { followUpTurns.count == 8 }
  followUpTurns[7](.text("Another draft", final: false))
  guided.discardDraft()
  try await waitFor { followUpTurns.count == 9 }
  followUpTurns[7](.text("Yes", final: true))
  precondition(ignored == 4 && guided.transcript.isEmpty && guided.listening)
  guided.cancel()
  followUpTurns[8](.text("Stale", final: true))
  precondition(activity == [true, false, true, false])
  precondition(followUps == ["Where is it?", "Do it.", "Go ahead"])

  // A cancelled review can be opening a replacement recognizer when Escape
  // arrives. Its late completion must not close or steer a new conversation.
  var restarting = [Voice.Receiver]()
  var releasedTurns = [Int]()
  var reopen: CheckedContinuation<Void, Never>?
  var accepted = [String]()
  let steered = Voice { receive in
    let index = restarting.count
    restarting.append(receive)
    if index == 1 { await withCheckedContinuation { reopen = $0 } }
    return { releasedTurns.append(index) }
  }
  steered.onCommand = { accepted.append($0) }
  steered.startConversation()
  try await waitFor { restarting.count == 1 && steered.listening }
  restarting[0](.text("Change it", final: false))
  steered.discardDraft()
  try await waitFor { reopen != nil }
  precondition(steered.active && !steered.listening && releasedTurns == [0])
  steered.cancel()
  steered.startConversation()
  try await waitFor { restarting.count == 3 && steered.listening }
  restarting[2](.text("Show me", final: false))
  reopen?.resume()
  try await waitFor { releasedTurns == [0, 1] }
  restarting[0](.text("Send it", final: true))
  restarting[1](.text("Stop", final: true))
  restarting[1](.failed)
  precondition(steered.listening && steered.transcript == "Show me" && accepted.isEmpty)
  steered.finish()
  precondition(accepted == ["Show me"] && !steered.active && releasedTurns == [0, 1, 2])
}
