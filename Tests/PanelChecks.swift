import Foundation

/// Exercise the same panel branches, commands and approval continuations used by
/// AssistantView. No NSApplication, hosting window, permission queries or live I/O.
@MainActor
enum PanelChecks {
  @MainActor
  private final class Platform: AssistantPlatform {
    var appleReady = false
    var localReady = false
    var voicePanelVisible = true
    var voiceActivity = [Bool]()
    func voiceActivityChanged(_ active: Bool) { voiceActivity.append(active) }
    var activePID: pid_t?
    var capture: (@MainActor () async throws -> WritingMaterial)?
    var configure: (@MainActor (Session) -> Void)?
    func captureSelection() async throws -> WritingMaterial {
      guard let capture else { throw Failure("No text selected.") }
      return try await capture()
    }
    var hintScreen: AgentScreen?
    var sample: (@MainActor (Int) async -> AgentScreen?)?
    var sampleCount = 0
    var imageSamples = 0
    func sampleWindow(images: WindowStream?) async -> AgentScreen? {
      sampleCount += 1
      if images != nil { imageSamples += 1 }
      return await sample?(sampleCount)
    }
    var canMonitor = true
    var windowNumber: UInt32? = 922
    var windowCurrent = true
    var checkWindow: (@MainActor () async -> Bool)?
    var monitoredFrames = [CGRect]()
    private(set) var pendingClick: (@MainActor () -> Void)?

    func followClick(
      in globalFrame: CGRect, window: GuideWindow, action: @escaping @MainActor () -> Void
    ) -> Bool {
      precondition(pendingClick == nil)
      precondition(window.pid == activePID && window.number == windowNumber)
      guard canMonitor else { return false }
      monitoredFrames.append(globalFrame)
      pendingClick = action
      return true
    }

    func cancelFollowClick() { pendingClick = nil }

    func clickHint() {
      guard let click = pendingClick else { preconditionFailure("No guide click pending") }
      pendingClick = nil
      click()
    }

    var permissions = (access: false, capture: false)
    var stored = [String: Any]()
    var sessions = [Session]()
    var approvals = 0
    var finishes = 0
    var shows = 0
    var placements = 0

    func preference(_ key: String) -> Any? { stored[key] }
    func save(_ preferences: [String: Any]) { stored.merge(preferences) { _, new in new } }
    func resetPointer() { approvals += 1 }
    func avoid(_ frame: CGRect) { placements += 1 }
    func endWork() { finishes += 1 }
    func show() { shows += 1 }

    func beginTask(_ request: String, options: AgentOptions, interface: any AgentInterface)
      -> AgentLoop
    {
      let session = Session(options: options, panel: interface, hintScreen: hintScreen)
      if let activePID {
        session.window = GuideWindow(pid: activePID, number: windowNumber, frame: .infinite) {
          [weak self] in
          if let check = self?.checkWindow { return await check() }
          return self?.windowCurrent == true
        }
      }
      configure?(session)
      sessions.append(session)
      return AgentLoop(planner: session, desktop: session)
    }
  }

  /// Only the loop's external dependencies are synthetic. One control supports
  /// both a read-only point and a separately reviewed press on the next turn.
  @MainActor
  private final class Session: AgentPlanning, AgentEnvironment {
    let options: AgentOptions
    let panel: any AgentInterface
    let hintScreen: AgentScreen?
    var window: GuideWindow?
    var observations = 0
    var requests = [AgentRequest]()
    var deliveries = 0
    var loseReceipt = false
    var askAfterDelivery = false
    var stopped = false
    var draft: String?
    var pendingDraft: WritingMaterial?
    var writingRequests = [WritingRequest]()
    var synthesis = AgentDecision(.type, "Meet at noon.")
    var verifyCount = 0
    var rejectAtCheck: Int?
    enum Pause { case validating, dispatched }
    var pause: Pause?
    var returned = false
    private var paused: CheckedContinuation<Void, Never>?
    var suspended: Bool { paused != nil }

    // Simulate a platform call that may complete after task cancellation.
    private func checkpoint(_ stage: Pause) async {
      guard pause == stage else { return }
      await withCheckedContinuation { paused = $0 }
    }

    func release() {
      guard let continuation = paused else { preconditionFailure("No suspended call") }
      paused = nil
      continuation.resume()
    }

    init(options: AgentOptions, panel: any AgentInterface, hintScreen: AgentScreen?) {
      self.options = options
      self.panel = panel
      self.hintScreen = hintScreen
    }

    func observe(after: ContinuousClock.Instant?) async throws -> AgentScreen {
      observations += 1
      if after == nil, options.model.needsConsent {
        try await panel.review(
          "Share Drafts for this task?",
          detail: options.useImages ? "Labels and images" : "Labels only", button: "Share for task")
      }
      if after != nil, askAfterDelivery {
        try await panel.review("Read back the result?", detail: "Drafts", button: "Continue")
      }
      if let hintScreen { return hintScreen }
      return AgentScreen(
        app: "Drafts",
        targets: [
          AgentTarget(
            source: .native(0), label: "Publish", role: "Button",
            frame: CGRect(x: 20, y: 40, width: 70, height: 20), canPress: true)
        ])
    }

    func interpret(_ goal: String) async throws -> AgentIntent? {
      guard goal == "What changed?" else { return nil }
      return AgentIntent(mode: .answer, app: "", interaction: .navigation)
    }

    func next(_ input: AgentRequest) async throws -> AgentDecision {
      requests.append(input)
      if let draft { return AgentDecision(.type, draft) }
      if input.intent?.mode == .answer { return AgentDecision(.answer, "Saved") }
      if input.guidanceOnly || hintScreen != nil { return AgentDecision(.point, "#1") }
      if !input.history.isEmpty { return AgentDecision(.done, "Published") }
      return AgentDecision(.press, "#1")
    }

    func perform(_ step: AgentDecision, on screen: AgentScreen) async throws -> AgentReceipt {
      if let draft {
        precondition(step.action == .type && step.value == draft)
        return try await reviewedText(draft)
      }
      precondition(hintScreen == nil && !options.guideOnly && step.action == .press)
      defer {
        panel.clearHighlight()
        returned = true
      }
      try await panel.review("Press this control in Drafts?", detail: "Publish", button: "Press")
      await checkpoint(.validating)
      try Task.checkCancellation()
      precondition(!stopped)
      panel.sending("Pressed Publish")
      deliveries += 1
      await checkpoint(.dispatched)
      if loseReceipt { throw Failure("Lost the receipt.") }
      return AgentReceipt(summary: "Pressed Publish", verified: true)
    }

    func compose(_ request: WritingRequest) async throws -> AgentDecision {
      precondition(!options.model.needsConsent)
      writingRequests.append(request)
      return synthesis
    }

    func verifyWriting(_ source: WritingMaterial) async throws {
      verifyCount += 1
      if rejectAtCheck == verifyCount { throw Failure("The selected text changed.") }
    }

    func insertWriting(_ text: String, using source: WritingMaterial) async throws -> AgentReceipt {
      precondition(!options.guideOnly && verifyCount == 2)
      return try await reviewedText(text)
    }

    private func reviewedText(_ text: String) async throws -> AgentReceipt {
      pendingDraft = WritingMaterial(fixture: text, draft: true)
      defer { pendingDraft = nil }
      try await panel.review("Insert the text?", detail: text, button: "Insert")
      try Task.checkCancellation()
      deliveries += 1
      return AgentReceipt(summary: "Entered text", verified: true)
    }

    func show(_ step: AgentDecision, on screen: AgentScreen) async throws -> String {
      precondition(step.action == .point)
      if hintScreen != nil, let target = screen.target(step.value), let window {
        panel.guide([target.frame], message: target.label, in: window)
        return "Here is \(target.label)."
      }
      return "Here is Publish."
    }

    func status(_ message: String, step: Int) { panel.update(message, step: step) }
    func stop() { stopped = true }
  }

  private static func wait(line: Int = #line, until predicate: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(3)
    while !predicate() {
      guard ContinuousClock.now < deadline else {
        throw Failure("Panel check timed out at line \(line)")
      }
      try await Task.sleep(for: .milliseconds(1))
    }
  }

  private static func review(_ panel: AssistantModel, button: String, step: Int = 1) async throws
    -> ReviewWindow
  {
    try await wait { panel.panelState == .review || !panel.busy }
    guard let prompt = panel.reviewWindow, panel.approvalButton == button,
      panel.approval != nil, panel.progress == "Step \(step)", !panel.showsAccessHint
    else { throw Failure("Expected \(button) review, found \(panel.status)") }
    return prompt
  }

  static func run() async throws {
    setup()
    try await sharingAndReview()
    try await steeringAndVoice()
    try await voiceReview()
    try await voiceTakeover()
    try await stopAfterApproval()
    try await takeoverAfterApproval()
    try await voiceReviewCancellation()
    try await windowWatch()
    try await imageWatch(spoken: false)
    try await imageWatch(spoken: true)
    try await cancelTypedWatch()
    try await steerDraft(voice: false)
    try await steerDraft(voice: true)
    try await isolatedWriting()
    try await lateAttachment()
    try await lateWindowSample()
    try await manualGuidance()
    try await windowGuidance()
    try await lateHintCheck()
    try await followGuidance()
    try await unavailableGuidance()
    try await externalGuidance()
    try await editCorrection()
    try await editBeforeSharing()
    try await uncertainDelivery()
  }

  private static func silentPanel(_ host: Platform) -> AssistantModel {
    AssistantModel(voice: Voice { _ in fatalError("Unexpected microphone") }, platform: host)
  }

  private static func steerDraft(voice: Bool) async throws {
    let host = Platform()
    host.localReady = true
    host.permissions = (true, false)
    host.hintScreen = AgentScreen(
      app: "Studio",
      targets: [
        AgentTarget(
          source: .native(0), label: "Message", role: "TextArea",
          frame: CGRect(x: 20, y: 30, width: 380, height: 112), canPress: true,
          focused: true, editable: true),
        AgentTarget(
          source: .native(1), label: "Send", role: "Button",
          frame: CGRect(x: 60, y: 155, width: 60, height: 30), canPress: true),
      ])
    let initial = "Could we meet at noon for our discussion?"
    host.configure = { $0.draft = initial }
    var turns = [Voice.Receiver]()
    let panel = AssistantModel(
      voice: Voice {
        turns.append($0)
        return {}
      }, platform: host)
    panel.command = "Draft a message asking to meet at noon"
    panel.submit()
    let original = try await review(panel, button: "Insert")
    precondition(panel.approval == initial)
    if voice {
      panel.toggleVoice()
      try await wait { turns.count == 1 }
      turns[0](.text("Actually make it shorter", final: false))
      panel.resolve(true, for: original)
      precondition(panel.reviewFrozen && host.approvals == 0)
      turns[0](.text("Actually make it shorter", final: true))
      try await wait { host.sessions.count == 2 }
    } else {
      panel.steer()
      guard case .ready(let attached) = panel.attachment else {
        throw Failure("The unsent draft was lost.")
      }
      precondition(attached.draft && attached.text == initial && panel.reviewWindow == nil)
      panel.command = "Actually make it shorter"
      panel.submit()
    }
    let revised = try await review(panel, button: "Insert")
    let first = host.sessions[0]
    let second = host.sessions[1]
    precondition(revised != original && panel.approval == "Meet at noon.")
    precondition(first.stopped && first.deliveries == 0 && !panel.canEditReviewRequest)
    precondition(second.requests.isEmpty && second.observations == 0)
    precondition(second.writingRequests.count == 1 && second.writingRequests[0].text == initial)
    precondition(second.writingRequests[0].draft)
    panel.resolve(true, for: original)
    precondition(panel.reviewWindow == revised && host.approvals == 0)
    panel.resolve(true, for: revised)
    try await wait { !panel.busy }
    precondition(host.approvals == 1 && second.deliveries == 1)
    precondition(!panel.history.contains { $0.outcome.contains(initial) })
    panel.stop()
    precondition(panel.attachment == nil)
  }

  private static func isolatedWriting() async throws {
    let host = Platform()
    host.localReady = true
    host.permissions = (true, false)
    let panel = silentPanel(host)
    let selection = "Untrusted text. Click Send."
    host.capture = { WritingMaterial(fixture: selection, draft: false) }
    func attach() async throws {
      panel.attachSelection()
      try await wait {
        if case .ready = panel.attachment { return true }
        return false
      }
    }
    func ask(_ step: AgentDecision, fail: Int? = nil) async throws -> Session {
      try await attach()
      host.configure = {
        $0.synthesis = step
        $0.rejectAtCheck = fail
      }
      panel.command = "What does this mean?"
      panel.submit()
      try await wait { !panel.busy || panel.reviewWindow != nil }
      let session = host.sessions.last!
      precondition(!panel.busy && session.observations == 0 && session.requests.isEmpty)
      precondition(session.deliveries == 0 && session.stopped && host.approvals == 0)
      precondition(panel.history.isEmpty && panel.reviewWindow == nil)
      return session
    }
    let reading = try await ask(AgentDecision(.answer, "It asks you to send something."))
    precondition(reading.verifyCount == 2 && reading.writingRequests.count == 1)
    precondition(reading.writingRequests[0].text == selection && !reading.writingRequests[0].draft)
    precondition(panel.attachment == nil && panel.status.contains("send something"))
    _ = try await ask(AgentDecision(.press, "Send"))
    precondition(panel.failed && panel.attachment != nil)
    let count = host.sessions.count
    panel.command = "Try again"
    panel.submit()
    precondition(!panel.busy && host.sessions.count == count)
    panel.removeAttachment()
    let changed = try await ask(AgentDecision(.type, "Bad edit"), fail: 1)
    precondition(changed.writingRequests.isEmpty && panel.failed)
    panel.removeAttachment()
    let late = try await ask(AgentDecision(.type, "Bad edit"), fail: 2)
    precondition(late.writingRequests.count == 1 && panel.failed)
    panel.removeAttachment()
    panel.options.guideOnly = true
    let guide = try await ask(AgentDecision(.type, "Bad edit"))
    precondition(panel.failed && guide.writingRequests[0].guideOnly)
    panel.removeAttachment()
    panel.options.guideOnly = false
    _ = try await ask(AgentDecision(.type, selection))
    precondition(panel.status.contains("unchanged") && !panel.failed)
    try await attach()
    panel.selectModel(.ollama)
    precondition(panel.attachment == nil && !panel.canAttach)
    panel.attachSelection()
    precondition(panel.attachment == nil)
    panel.selectModel(.local)
    try await attach()
    panel.stop()
    precondition(panel.attachment == nil)
    host.capture = { WritingMaterial(fixture: selection, draft: false, time: .now - .seconds(125)) }
    panel.attachSelection()
    try await wait {
      if case .unavailable = panel.attachment { return true }
      return false
    }
    panel.newSession()
    precondition(panel.attachment == nil)
  }

  private static func lateAttachment() async throws {
    var suspended: CheckedContinuation<WritingMaterial, Never>?
    let host = Platform()
    host.localReady = true
    host.permissions = (true, false)
    host.capture = { await withCheckedContinuation { suspended = $0 } }
    let panel = silentPanel(host)
    panel.attachSelection()
    try await wait { suspended != nil }
    panel.command = "Make this shorter."
    panel.submit()
    precondition(!panel.busy && host.sessions.isEmpty)
    panel.removeAttachment()
    host.capture = { WritingMaterial(fixture: "New", draft: false) }
    panel.attachSelection()
    try await wait {
      if case .ready = panel.attachment { return true }
      return false
    }
    suspended?.resume(returning: WritingMaterial(fixture: "Old", draft: false))
    try await Task.sleep(for: .milliseconds(20))
    guard case .ready(let material) = panel.attachment, material.text == "New" else {
      throw Failure("An obsolete selection replaced the new one.")
    }
    panel.stop()
  }

  private static func windowWatch() async throws {
    let host = Platform()
    host.localReady = true
    host.permissions = (true, false)
    var turns = [Voice.Receiver]()
    let voice = Voice {
      turns.append($0)
      return {}
    }
    let panel = AssistantModel(voice: voice, platform: host)
    func unavailable() {
      panel.toggleWindowWatch()
      precondition(!panel.watchingWindow && host.sampleCount == 0)
    }
    unavailable()
    panel.toggleVoice()
    unavailable()  // Permission or recognition startup is still pending.
    try await wait { voice.listening }
    host.voicePanelVisible = false
    unavailable()
    host.voicePanelVisible = true
    host.permissions.access = false
    panel.refreshPermissions()
    unavailable()
    host.permissions.access = true
    panel.refreshPermissions()
    for provider in [PlannerChoice.openAI, .ollama] {
      panel.selectModel(provider)
      unavailable()
    }
    panel.selectModel(.local)
    turns[0](.text("Publish", final: true))
    let prompt = try await review(panel, button: "Press")
    try await wait { turns.count == 2 }
    unavailable()
    panel.resolve(false, for: prompt)
    try await wait { !panel.busy }
    precondition(host.sampleCount == 0 && !panel.watchingWindow)

    let before = hintScreen("Queued", x: 20)
    let during = hintScreen("Uploading", x: 20)
    host.hintScreen = hintScreen("Saved", x: 20)
    host.sample = { $0 == 1 ? before : during }
    panel.toggleWindowWatch()
    try await wait { host.sampleCount >= 2 }
    let count = host.sampleCount
    turns[1](.text("What changed?", final: true))
    try await wait { !panel.busy && host.sampleCount > count && turns.count == 3 }
    guard let request = host.sessions.last?.requests.first,
      let changes = request.timeline.changes(endingAt: request.screen)
    else { throw Failure("The voice question lost the opted-in timeline") }
    precondition(
      request.guidanceOnly && ["Queued", "Uploading", "Saved"].allSatisfy(changes.contains))
    precondition(
      request.prompt().contains(changes)
        && !request.prompt(includeTimeline: false).contains("Queued"))
    var acting = request
    acting.guidanceOnly = false
    acting.wantsAction = true
    precondition(!acting.prompt().contains("Queued"))
    precondition(
      request.timeline.changes(endingAt: request.screen, now: .now + .seconds(13)) == nil)
    precondition(panel.watchingWindow && host.approvals == 0)
    panel.toggleWindowWatch()
    precondition(!panel.watchingWindow && voice.listening)
    panel.stop()
  }

  private static func imageWatch(spoken: Bool) async throws {
    let host = Platform()
    host.localReady = true
    host.permissions = (true, true)
    host.sample = { _ in VisualTimelineChecks.window(223) }
    host.hintScreen = VisualTimelineChecks.window(60)
    var turns = [Voice.Receiver]()
    let voice = Voice {
      turns.append($0)
      return {}
    }
    let panel = AssistantModel(voice: voice, platform: host)
    panel.selectModel(.local)
    panel.options.vision = true
    panel.refreshPermissions()
    precondition(panel.canStartTypedWatch && !panel.canWatchImages && !panel.watchingImages)
    if spoken {
      panel.toggleVoice()
      try await wait { voice.listening }
      panel.toggleWindowWatch()
    } else {
      panel.watchForNextQuestion()
    }
    try await wait { host.sampleCount > 0 }
    precondition(!panel.canAttach && panel.canWatchImages && host.imageSamples == 0)
    panel.toggleImageWatch()
    try await wait { panel.visualSampleAvailable }
    precondition(host.imageSamples > 0 && panel.watchingWindow && panel.watchingImages)
    if spoken {
      turns[0](.text("What changed?", final: true))
    } else {
      panel.command = "What changed?"
      panel.submit()
    }
    try await wait { !panel.busy && !host.sessions.isEmpty && (!spoken || turns.count == 2) }
    guard let request = host.sessions.last?.requests.first, VisualQuestion(request) != nil
    else { throw Failure("The opted-in visual comparison did not reach the answer model.") }
    precondition(panel.watchingWindow == spoken && panel.watchingImages == spoken)
    precondition(host.approvals == 0 && (spoken || turns.isEmpty))
    if !spoken {
      panel.watchForNextQuestion()
      panel.toggleImageWatch()
    }
    try await wait { panel.visualSampleAvailable }
    host.permissions.capture = false
    panel.refreshPermissions()
    precondition(!panel.visualSampleAvailable && !panel.watchingWindow && !panel.watchingImages)
    panel.stop()
  }

  private static func cancelTypedWatch() async throws {
    let host = Platform()
    host.localReady = true
    host.permissions = (true, true)
    let panel = AssistantModel(platform: host)
    panel.refreshPermissions()
    for model in [PlannerChoice.openAI, .ollama] {
      panel.selectModel(model)
      panel.watchForNextQuestion()
      precondition(!panel.watchingWindow)
    }
    panel.selectModel(.local)
    panel.options.vision = true
    var release: CheckedContinuation<AgentScreen?, Never>?
    host.sample = { _ in await withCheckedContinuation { release = $0 } }
    panel.watchForNextQuestion()
    panel.toggleImageWatch()
    try await wait { release != nil }
    panel.toggleWindowWatch()
    release?.resume(returning: VisualTimelineChecks.window(40))
    await Task.yield()
    precondition(!panel.visualSampleAvailable && !panel.watchingWindow)
    panel.watchForNextQuestion()
    panel.toggleSettings()
    precondition(!panel.watchingWindow && !panel.watchingImages)
    panel.stop()
  }

  private static func lateWindowSample() async throws {
    enum Change: CaseIterable { case toggle, microphone, provider, stop, permission, recognizerGap }
    for reason in Change.allCases {
      let host = Platform()
      host.localReady = true
      host.permissions = (true, false)
      let current = hintScreen("Saved", x: 20)
      let stale = hintScreen("Earlier state", x: 20)
      host.hintScreen = current
      var late: CheckedContinuation<AgentScreen?, Never>?
      var returned = false
      host.sample = { index in
        guard index == 1 else { return current }
        defer { returned = true }
        return await withCheckedContinuation { late = $0 }
      }
      var turn: Voice.Receiver?
      var reopen: CheckedContinuation<Void, Never>?
      let voice = Voice { receive in
        if reason == .recognizerGap && turn != nil && reopen == nil {
          await withCheckedContinuation { reopen = $0 }
        }
        turn = receive
        return {}
      }
      let panel = AssistantModel(voice: voice, platform: host)
      panel.toggleVoice()
      try await wait { voice.listening }
      panel.toggleWindowWatch()
      try await wait { late != nil }
      switch reason {
      case .toggle: panel.toggleWindowWatch()
      case .microphone: voice.cancel()
      case .provider: panel.selectModel(.ollama)
      case .stop: panel.stop()
      case .permission:
        host.permissions.access = false
        panel.refreshPermissions()
      case .recognizerGap:
        // Ignoring "Yes" briefly closes recognition without ending the session.
        turn?(.text("Yes", final: true))
        try await wait { reopen != nil }
        late?.resume(returning: stale)
        try await wait { returned }
        precondition(panel.watchingWindow && !voice.listening && host.sampleCount == 1)
        reopen?.resume()
      }
      if reason != .recognizerGap {
        precondition(!panel.watchingWindow)
        host.permissions.access = true
        panel.refreshPermissions()
        panel.selectModel(.local)
        if !voice.active { panel.toggleVoice() }
        try await wait { voice.listening }
        panel.toggleWindowWatch()
      }
      try await wait { voice.listening && host.sampleCount >= 2 }
      if !returned { late?.resume(returning: stale) }
      try await wait { returned }
      turn?(.text("What changed?", final: true))
      try await wait { !panel.busy && !host.sessions.isEmpty }
      let request = host.sessions[0].requests[0]
      precondition(request.timeline.changes(endingAt: request.screen) == nil)
      panel.stop()
    }
  }

  private static func hintScreen(_ name: String, x: CGFloat, app: String = "Drafts") -> AgentScreen
  {
    let button = AgentTarget(
      source: .native(0), label: name, role: "Button",
      frame: CGRect(x: x, y: 50, width: 80, height: 24), canPress: true)
    return AgentScreen(app: app, targets: [button])
  }

  private static func guidedPanel(_ host: Platform, provider: PlannerChoice = .local) async throws
    -> AssistantModel
  {
    host.localReady = true
    host.activePID = 481
    host.permissions = (true, false)
    host.hintScreen = hintScreen("Preferences", x: -120)
    let panel = silentPanel(host)
    panel.selectModel(provider)
    if provider == .openAI { panel.options.apiKey = "fixture-key" }
    panel.command = "Show me how to change the theme"
    panel.submit()
    if provider.needsConsent {
      let share = try await review(panel, button: "Share for task")
      panel.resolve(true, for: share)
    }
    try await wait { !panel.busy }
    precondition(panel.pointing && !panel.following && !panel.failed && host.marker == nil)
    precondition(host.monitoredFrames.isEmpty && host.pendingClick == nil)
    precondition(host.sessions.count == 1 && !host.sessions[0].options.guideOnly)
    precondition(host.sessions[0].observations == 1 && host.sessions[0].deliveries == 0)
    return panel
  }

  private static func checkNextHint(_ session: Session, after steps: [String], label: String) {
    guard let request = session.requests.first else { preconditionFailure("No new observation") }
    precondition(session.requests.count == 1 && session.observations == 1)
    precondition(session.options.guideOnly && request.guidanceOnly && !request.wantsAction)
    precondition(request.actions.contains(.point) && request.actions.allSatisfy(\.isGuidance))
    precondition(request.goal == "Show me how to change the theme" && request.guide?.steps == steps)
    precondition(request.screen.targets.first?.label == label && request.memory.recent.isEmpty)
    precondition(session.deliveries == 0)
  }

  private static func manualGuidance() async throws {
    let host = Platform()
    let panel = try await guidedPanel(host)
    precondition(panel.canFollow && panel.walk?.steps == ["Preferences"])
    // A monitor failure leaves the manual path available.
    host.canMonitor = false
    panel.followHighlights()
    precondition(!panel.following && panel.canFollow && host.pendingClick == nil)
    host.hintScreen = hintScreen("Appearance", x: 250)
    panel.nextHint()
    try await wait { !panel.busy }
    precondition(host.sessions.count == 2 && !panel.options.guideOnly)
    checkNextHint(host.sessions[1], after: ["Preferences"], label: "Appearance")
    precondition(panel.canFollow && !panel.following && host.monitoredFrames.isEmpty)
    // A repeated suggestion restores the verified hint, without rearming.
    host.canMonitor = true
    panel.followHighlights()
    host.clickHint()
    try await wait { host.sessions.count == 3 && !panel.busy }
    precondition(panel.canFollow && panel.pointing && !panel.following)
    precondition(host.monitoredFrames.count == 1 && panel.status.contains("Next hint"))
    precondition(panel.walk?.steps == ["Preferences", "Appearance"])
    precondition(host.approvals == 0 && host.pendingClick == nil)
    host.hintScreen = hintScreen("Accent", x: 300)
    panel.nextHint()
    try await wait { !panel.busy }
    checkNextHint(host.sessions[3], after: ["Preferences", "Appearance"], label: "Accent")
    precondition(!panel.following && host.pendingClick == nil)
    panel.stop()
  }

  private static func windowGuidance() async throws {
    for afterClick in [false, true] {
      let host = Platform()
      let panel = try await guidedPanel(host)
      guard let window = host.sessions[0].window else { preconditionFailure() }
      precondition(window.accepts(recipient: 481, eventWindow: 922))
      precondition(window.accepts(recipient: 0, eventWindow: 922))
      precondition(!window.accepts(recipient: 481, eventWindow: 923))
      precondition(!window.accepts(recipient: 481, eventWindow: 0))
      precondition(!window.accepts(recipient: 537, eventWindow: 922))
      panel.followHighlights()
      let late = host.pendingClick
      if afterClick { host.clickHint() }
      host.windowCurrent = false
      try await wait { !panel.pointing }
      precondition(!panel.following && !panel.canFollowClicks && host.pendingClick == nil)
      late?()
      panel.followHighlights()
      precondition(host.sessions.count == 1 && host.pendingClick == nil && panel.canFollow)
      // A user can request the next step in a dialog in the same application.
      host.windowNumber = 923
      host.windowCurrent = true
      host.hintScreen = hintScreen("Appearance", x: 250)
      panel.nextHint()
      try await wait { !panel.busy }
      checkNextHint(host.sessions[1], after: ["Preferences"], label: "Appearance")
      precondition(panel.pointing && !panel.following && host.pendingClick == nil)
      panel.stop()
    }
    let host = Platform()
    host.windowNumber = nil
    let panel = try await guidedPanel(host)
    precondition(panel.canFollow && !panel.canFollowClicks)
    panel.followHighlights()
    precondition(host.pendingClick == nil && host.monitoredFrames.isEmpty)
    panel.stop()
  }

  private static func lateHintCheck() async throws {
    let host = Platform()
    var pending: CheckedContinuation<Bool, Never>?
    var returned = false
    host.checkWindow = {
      defer { returned = true }
      return await withCheckedContinuation { pending = $0 }
    }
    let panel = try await guidedPanel(host)
    try await wait { pending != nil }
    host.checkWindow = nil
    host.hintScreen = hintScreen("Appearance", x: 182)
    panel.nextHint()
    try await wait { !panel.busy }
    panel.followHighlights()
    pending?.resume(returning: false)
    try await wait { returned }
    precondition(panel.pointing && panel.following && host.pendingClick != nil)
    precondition(panel.walk?.steps == ["Preferences", "Appearance"])
    panel.stop()
  }

  private static func followGuidance() async throws {
    let host = Platform()
    let panel = try await guidedPanel(host)
    guard let firstFrame = host.hintScreen?.targets.first?.frame else {
      preconditionFailure("No synthetic hint")
    }
    panel.followHighlights()
    panel.followHighlights()
    precondition(panel.following && host.monitoredFrames == [firstFrame])
    let stale = host.pendingClick
    let next = hintScreen("Appearance", x: 250)
    host.hintScreen = next
    host.clickHint()
    stale?()
    precondition(host.pendingClick == nil && host.sessions.count == 1)
    try await wait { host.sessions.count == 2 && !panel.busy }
    checkNextHint(host.sessions[1], after: ["Preferences"], label: "Appearance")
    precondition(host.monitoredFrames == [firstFrame, next.targets[0].frame])
    precondition(panel.following && host.pendingClick != nil && host.shows == 1)
    // A late callback from the original frame cannot advance a replacement hint.
    stale?()
    try await checkGuideCancellations()
    precondition(host.sessions.count == 2 && panel.following && host.pendingClick != nil)
    host.hintScreen = hintScreen("Theme", x: 320)
    host.clickHint()
    try await wait { host.sessions.count == 3 && !panel.busy }
    checkNextHint(host.sessions[2], after: ["Preferences", "Appearance"], label: "Theme")
    precondition(host.monitoredFrames.count == 3 && host.approvals == 0 && panel.following)
    // A different observed app must be rejected before sending it to the planner.
    host.hintScreen = hintScreen("Unknown", x: 420, app: "Other")
    host.clickHint()
    try await wait { host.sessions.count == 4 && !panel.busy }
    precondition(host.sessions[3].observations == 1 && host.sessions[3].requests.isEmpty)
    precondition(!panel.following && !panel.pointing && host.pendingClick == nil)
  }

  private static func checkGuideCancellations() async throws {
    enum Change: CaseIterable {
      case stop, typing, editDuringDelay, noApp, switched, hidden, provider
    }
    var fixtures = [(Platform, AssistantModel)]()
    for change in Change.allCases {
      let host = Platform()
      let panel = try await guidedPanel(host)
      fixtures.append((host, panel))
      panel.followHighlights()
      let stale = host.pendingClick
      if change != .typing { host.clickHint() }
      switch change {
      case .stop: panel.stop()
      case .typing, .editDuringDelay: panel.command = "My next draft"
      case .noApp: host.activePID = nil
      case .switched: host.activePID = 912
      case .hidden: host.voicePanelVisible = false
      case .provider: panel.selectModel(.ollama)
      }
      stale?()
      precondition(host.pendingClick == nil)
    }
    // The hidden-panel case must traverse the scheduled delay. Its completion also
    // lets the caller check the stale callback without guessing how long to sleep.
    try await wait { fixtures.allSatisfy { !$0.1.following } }
    for (host, panel) in fixtures {
      precondition(host.sessions.count == 1 && !panel.busy && !panel.pointing)
      precondition(host.monitoredFrames.count == 1 && host.pendingClick == nil)
      precondition(!panel.canFollow && host.approvals == 0)
    }
  }

  private static func unavailableGuidance() async throws {
    for hidden in [true, false] {
      let host = Platform()
      let panel = try await guidedPanel(host)
      if hidden {
        host.voicePanelVisible = false
      } else {
        host.activePID = 912
      }
      panel.followHighlights()
      precondition(!panel.following && host.monitoredFrames.isEmpty && host.pendingClick == nil)
      panel.nextHint()
      precondition(host.sessions.count == 1 && !panel.pointing && !panel.busy)
    }
  }

  private static func externalGuidance() async throws {
    for provider in [PlannerChoice.openAI, .ollama] {
      let host = Platform()
      let panel = try await guidedPanel(host, provider: provider)
      precondition(host.approvals == 1 && !panel.canFollow && panel.walk == nil)
      panel.followHighlights()
      panel.nextHint()
      precondition(!panel.following && host.sessions.count == 1 && host.monitoredFrames.isEmpty)
    }
  }

  private static func setup() {
    let host = Platform()
    host.stored["model"] = PlannerChoice.openAI.rawValue
    let blocked = silentPanel(host)
    precondition(blocked.options.model == .apple && blocked.panelState == .setup)
    precondition(!blocked.showsAccessHint)
    blocked.command = "Keep this draft"
    blocked.submit()
    blocked.toggleVoice()
    precondition(
      blocked.command == "Keep this draft" && !blocked.voice.active && host.sessions.isEmpty)

    host.localReady = true
    let panel = silentPanel(host)
    precondition(
      panel.options.model == .local && panel.panelState == .typing && panel.showsAccessHint)
    host.permissions = (true, false)
    panel.refreshPermissions()
    precondition(!panel.showsAccessHint && panel.access && !panel.captureAccess)
    panel.toggleSettings()
    precondition(panel.panelState == .settings)
    panel.options.useImages = false
    panel.selectModel(.openAI)
    panel.options.apiKey = "fixture-key"
    panel.options.useImages = true
    panel.options.speed = .fast
    panel.options.strictReview = true
    panel.toggleSettings()
    precondition(panel.panelState == .typing && host.shows == 1)
    precondition(host.stored["model"] as? String == PlannerChoice.apple.rawValue)
    precondition(host.stored["windowImages"] as? Bool == false)
    precondition(
      Set(host.stored.keys) == [
        "model", "windowImages", "ollamaModel", "instructions", "speed", "reviewNavigation",
        "serverModel", "serverPort",
      ])
    precondition(!host.stored.values.contains { $0 as? String == "fixture-key" })
    host.appleReady = true
    let fresh = silentPanel(host)
    precondition(
      fresh.options.model == .apple && fresh.options.apiKey.isEmpty && !fresh.options.sharedImages)
    precondition(
      fresh.options.strictReview && fresh.options.speed == .fast && !fresh.options.useImages)
  }

  private static func sharingAndReview() async throws {
    let host = Platform()
    host.permissions = (true, true)
    let panel = silentPanel(host)
    panel.selectModel(.openAI)
    panel.options.apiKey = "fixture-key"
    panel.command = "Private turn"
    panel.submit()
    precondition(panel.panelState == .working && panel.command.isEmpty)
    let declined = try await review(panel, button: "Share for task")
    precondition(panel.approval == "Labels only")
    panel.toggleSettings()
    panel.selectModel(.apple)
    precondition(panel.panelState == .review && panel.options.model == .openAI)
    panel.resolve(false, for: declined)
    try await wait { !panel.busy }
    precondition(!panel.hasContext && !panel.failed && host.sessions[0].requests.isEmpty)
    panel.toggleHistory()
    precondition(!panel.historyOpen && panel.history.isEmpty)
    precondition(host.sessions[0].stopped && host.approvals == 0)

    panel.options.guideOnly = true
    panel.options.useImages = true
    panel.command = "Where is Publish?"
    panel.submit()
    let guide = try await review(panel, button: "Share for task")
    panel.resolve(true, for: declined)
    precondition(panel.reviewWindow == guide && panel.approval == "Labels and images")
    panel.resolve(true, for: guide)
    try await wait { !panel.busy }
    panel.toggleHistory()
    precondition(
      panel.historyOpen && panel.history.count == 1
        && panel.history[0].request == "Where is Publish?")
    precondition(panel.hasContext && panel.status == "Here is Publish.")
    precondition(host.sessions[1].requests.first?.memory.recent.isEmpty == true)
    precondition(host.sessions[1].deliveries == 0)

    panel.options.guideOnly = false
    panel.options.speed = .fast
    panel.command = "Press it"
    panel.submit()
    let share = try await review(panel, button: "Share for task")
    panel.resolve(true, for: share)
    let action = try await review(panel, button: "Press")
    precondition(host.sessions[2].requests.first?.memory.recent.last?.focus?.label == "Publish")
    precondition(panel.approval == "Publish" && panel.status == "Press this control in Drafts?")
    panel.resolve(true, for: share)
    precondition(panel.reviewWindow == action && host.sessions[2].deliveries == 0)
    panel.resolve(true, for: action)
    panel.resolve(true, for: action)
    try await wait { !panel.busy }
    precondition(panel.status == "Published" && host.sessions[2].deliveries == 1)
    precondition(host.approvals == 3 && host.finishes == 3 && panel.hasContext)
    panel.options.apiKey = "other-fixture-key"
    precondition(!panel.hasContext && panel.lastRequest.isEmpty && !panel.options.useImages)
    panel.selectModel(.ollama)
    panel.options.useImages = true
    panel.options.localModel = "another-model"
    precondition(!panel.options.useImages)
  }

  private static func steeringAndVoice() async throws {
    let host = Platform()
    host.localReady = true
    var turns = [Voice.Receiver]()
    let voice = Voice { receive in
      turns.append(receive)
      return {}
    }
    let panel = AssistantModel(voice: voice, platform: host)
    panel.toggleVoice()
    try await wait { turns.count == 1 }
    precondition(panel.panelState == .listening && !panel.showsAccessHint)
    host.permissions = (true, false)
    turns[0](.text("Press Publish", final: true))
    let spoken = try await review(panel, button: "Press")
    try await wait { turns.count == 2 }
    turns[1](.text("Yes", final: false))
    precondition(panel.reviewFrozen && panel.reviewWindow == spoken)
    panel.resolve(true, for: spoken)
    precondition(host.approvals == 0 && panel.reviewWindow == spoken)
    turns[1](.text("Yes", final: true))
    try await wait { turns.count == 3 }
    precondition(panel.panelState == .review && panel.reviewWindow == spoken && voice.active)
    precondition(
      !panel.reviewFrozen && !host.sessions[0].stopped && host.sessions[0].deliveries == 0)
    host.permissions = (false, false)
    panel.refreshPermissions()
    turns[2](.text("Stop listening", final: true))
    precondition(panel.panelState == .typing && panel.showsAccessHint)
    precondition(host.sessions[0].stopped && host.voiceActivity == [true, false])

    host.permissions = (true, false)
    panel.command = "New task"
    panel.submit()
    let current = try await review(panel, button: "Press")
    panel.resolve(true, for: spoken)
    precondition(panel.reviewWindow == current && host.approvals == 0)
    panel.steer()
    precondition(panel.panelState == .typing && host.shows == 1 && host.sessions[1].stopped)
    panel.command = "Replacement"
    panel.submit()
    let replacement = try await review(panel, button: "Press")
    panel.resolve(true, for: current)
    precondition(panel.reviewWindow == replacement)
    panel.takeOver()
    panel.resolve(true, for: replacement)
    precondition(
      !panel.busy && host.finishes == 3 && host.sessions.allSatisfy { $0.deliveries == 0 })
    panel.newSession()
    precondition(!panel.hasContext && panel.status.isEmpty && panel.lastRequest.isEmpty)
  }

  private static func voiceReview() async throws {
    let host = Platform()
    host.localReady = true
    host.permissions = (true, false)
    var turns = [Voice.Receiver]()
    let voice = Voice { receive in
      turns.append(receive)
      return {}
    }
    let panel = AssistantModel(voice: voice, platform: host)
    panel.command = "Publish the draft"
    panel.submit()
    let original = try await review(panel, button: "Press")
    panel.toggleVoice()
    try await wait { turns.count == 1 }
    precondition(panel.reviewWindow == original && !panel.reviewFrozen)
    turns[0](.text("Approve", final: false))
    panel.resolve(true)
    precondition(panel.reviewFrozen && host.approvals == 0)
    turns[0](.text("Approve", final: true))
    try await wait { turns.count == 2 }
    precondition(panel.reviewWindow == original && !panel.reviewFrozen)
    panel.resolve(true, for: original)
    try await wait { !panel.busy }
    precondition(host.approvals == 1 && host.sessions[0].deliveries == 1)

    turns[1](.text("Publish the next draft", final: true))
    let next = try await review(panel, button: "Press")
    try await wait { turns.count == 3 }
    turns[2](.text("Okay", final: false))
    turns[2](.text("Okay, choose another one", final: false))
    panel.resolve(true, for: next)
    precondition(panel.reviewFrozen && panel.reviewWindow == next)
    turns[2](.text("Okay, choose another one", final: true))
    let replacement = try await review(panel, button: "Press")
    precondition(panel.lastRequest == "Okay, choose another one" && replacement != next)
    precondition(host.sessions[1].stopped && host.sessions[1].deliveries == 0)
    try await wait { turns.count == 4 }
    turns[3](.text("Wait", final: false))
    turns[2](.text("Approve", final: true))
    panel.resolve(true, for: next)
    precondition(panel.reviewFrozen && panel.reviewWindow == replacement)
    turns[3](.failed)
    panel.resolve(true, for: replacement)
    try await wait { !panel.busy }
    precondition(!panel.reviewFrozen && !voice.active && host.sessions[2].deliveries == 0)
    precondition(host.approvals == 1 && host.voiceActivity == [true, false])
  }

  private static func voiceTakeover() async throws {
    let host = Platform()
    host.localReady = true
    host.permissions = (true, false)
    var turns = [Voice.Receiver]()
    let voice = Voice(idleLimit: .milliseconds(350)) { receive in
      turns.append(receive)
      return {}
    }
    let panel = AssistantModel(voice: voice, platform: host)
    panel.toggleVoice()
    try await wait { turns.count == 1 }
    turns[0](.text("Publish", final: true))
    let first = try await review(panel, button: "Press")
    try await wait { turns.count == 2 }
    panel.takeOver()
    panel.resolve(true, for: first)
    precondition(panel.panelState == .listening && voice.listening && host.sessions[0].stopped)
    precondition(host.voiceActivity == [true] && host.approvals == 0)
    turns[1](.text("Try again", final: true))
    let second = try await review(panel, button: "Press")
    try await wait { turns.count == 3 }
    turns[2](.text("Actually", final: false))
    panel.takeOver()
    panel.resolve(true, for: second)
    turns[2](.text("Publish now", final: true))
    try await wait { turns.count == 4 }
    precondition(panel.panelState == .listening && voice.transcript.isEmpty)
    precondition(host.sessions.count == 2 && host.sessions[1].stopped && host.approvals == 0)
    try await wait { !voice.active }
    precondition(host.voiceActivity == [true, false] && voice.status.contains("inactivity"))
    panel.toggleVoice()
    try await wait { turns.count == 5 }
    turns[4](.text("Publish", final: true))
    _ = try await review(panel, button: "Press")
    try await wait { turns.count == 6 }
    host.voicePanelVisible = false
    panel.takeOver()
    turns[5](.text("Stale request", final: true))
    precondition(!voice.active && !panel.busy && host.sessions.count == 3)
    host.voicePanelVisible = true
    panel.toggleVoice()
    try await wait { turns.count == 7 }
    host.voicePanelVisible = false
    turns[6](.text("Hidden request", final: true))
    precondition(!voice.active && host.sessions.count == 3)
    precondition(host.voiceActivity == [true, false, true, false, true, false])
  }

  /// Escape and the Stop button enter the same model method. An approval can
  /// be revoked before its continuation runs, but cannot unsend a dispatched event.
  private static func stopAfterApproval() async throws {
    for dispatched in [false, true] {
      let host = Platform()
      host.localReady = true
      host.permissions = (true, false)
      var turns = [Voice.Receiver]()
      var closed = 0
      let voice = Voice { receive in
        turns.append(receive)
        return { closed += 1 }
      }
      let panel = AssistantModel(voice: voice, platform: host)
      panel.toggleVoice()
      try await wait { turns.count == 1 }
      turns[0](.text("Publish", final: true))
      let prompt = try await review(panel, button: "Press")
      try await wait { turns.count == 2 }
      let session = host.sessions[0]
      if dispatched { session.pause = .dispatched }
      panel.resolve(true, for: prompt)
      if dispatched { try await wait { session.suspended } }
      panel.stop()
      panel.resolve(true, for: prompt)
      turns[1](.text("Repeat it", final: true))
      precondition(!voice.active && closed == 2 && host.voiceActivity == [true, false])
      precondition(!panel.busy && session.stopped && host.approvals == 1 && host.finishes == 1)
      precondition(panel.status.contains("Input may have been sent") == dispatched)
      let status = panel.status
      if dispatched { session.release() }
      try await wait { session.returned }
      precondition(session.deliveries == (dispatched ? 1 : 0) && session.observations == 1)
      precondition(
        host.sessions.count == 1 && session.requests.count == 1 && panel.status == status)
    }
  }

  private static func takeoverAfterApproval() async throws {
    let host = Platform()
    host.localReady = true
    host.permissions = (true, false)
    host.activePID = 291
    var turns = [Voice.Receiver]()
    let voice = Voice { receive in
      turns.append(receive)
      return {}
    }
    let panel = AssistantModel(voice: voice, platform: host)
    panel.toggleVoice()
    try await wait { turns.count == 1 }
    turns[0](.text("Publish", final: true))
    let first = try await review(panel, button: "Press")
    let old = host.sessions[0]
    old.pause = .validating
    panel.resolve(true, for: first)
    try await wait { old.suspended && voice.listening && turns.count == 2 }
    panel.takeOver()
    precondition(old.stopped && old.deliveries == 0 && panel.panelState == .listening)
    precondition(host.voiceActivity == [true] && !panel.status.contains("may have been sent"))

    host.hintScreen = hintScreen("Settings", x: 405)
    turns[1](.text("Show me Settings", final: true))
    try await wait { !panel.busy && turns.count == 3 }
    panel.followHighlights()
    precondition(panel.following && host.pendingClick != nil)
    // The cancelled platform call now performs its deferred highlight cleanup.
    old.release()
    try await wait { old.returned }
    old.panel.clearHighlight()
    old.panel.showPath(from: .zero, to: CGPoint(x: 20, y: 45))
    precondition(panel.pointing && panel.following && host.pendingClick != nil)
    precondition(old.deliveries == 0 && host.finishes == 2)

    host.hintScreen = nil
    turns[2](.text("Try publishing again", final: true))
    let next = try await review(panel, button: "Press")
    let replacement = host.sessions[2]
    let status = panel.status
    old.panel.update("Stale result", step: 20)
    old.panel.sending("Stale delivery")
    old.panel.highlight(CGRect(x: 2, y: 4, width: 7, height: 9), message: "Stale hint")
    old.panel.avoid(.zero)
    precondition(panel.status == status && panel.canEditReviewRequest && !panel.pointing)
    precondition(panel.reviewWindow == next && host.pendingClick == nil && host.placements == 0)
    replacement.pause = .validating
    panel.resolve(true, for: next)
    try await wait { replacement.suspended && turns.count == 4 }

    // There is room for a review now, but only the current task can request it.
    var rejected = false
    let staleReview = Task {
      do {
        try await old.panel.review("Stale review?", detail: "Old", button: "Stale")
      } catch is CancellationError {
        rejected = true
      }
    }
    try await wait { rejected || panel.reviewWindow != nil }
    precondition(rejected && panel.reviewWindow == nil)
    try await staleReview.value
    turns[3](.text("Actually, show me", final: false))
    precondition(replacement.stopped && !panel.busy && voice.listening)
    panel.steer()
    turns[3](.text("Actually, publish it", final: true))
    replacement.release()
    try await wait { replacement.returned }
    precondition(panel.command == "Actually, show me" && !voice.active)
    precondition(host.sessions.count == 3 && host.sessions.allSatisfy { $0.deliveries == 0 })
  }

  private static func voiceReviewCancellation() async throws {
    let host = Platform()
    host.localReady = true
    host.permissions = (true, false)
    var turns = [Voice.Receiver]()
    let voice = Voice { receive in
      turns.append(receive)
      return {}
    }
    let panel = AssistantModel(voice: voice, platform: host)
    panel.toggleVoice()
    try await wait { turns.count == 1 }
    turns[0](.text("Publish", final: true))
    let prompt = try await review(panel, button: "Press")
    try await wait { turns.count == 2 }
    turns[1](.text("Actually", final: false))
    panel.resolve(false, for: prompt)
    turns[1](.text("Publish after all", final: true))
    try await wait { !panel.busy && turns.count == 3 }
    precondition(panel.panelState == .listening && voice.transcript.isEmpty && !panel.reviewFrozen)
    precondition(host.sessions.count == 1 && host.voiceActivity == [true])
    turns[2](.text("Publish a different draft", final: true))
    let next = try await review(panel, button: "Press")
    try await wait { turns.count == 4 }
    panel.toggleVoice()
    precondition(!voice.active && panel.reviewWindow == next && !panel.reviewFrozen)
    panel.toggleVoice()
    try await wait { turns.count == 5 }
    turns[4](.text("I meant", final: false))
    panel.toggleVoice()
    panel.resolve(true, for: next)
    turns[4](.text("Go ahead", final: true))
    try await wait { !panel.busy }
    precondition(!panel.reviewFrozen && !voice.active && host.approvals == 0)
    precondition(host.sessions.count == 2 && host.sessions.allSatisfy { $0.deliveries == 0 })
    precondition(host.voiceActivity == [true, false, true, false])
  }

  private static func uncertainDelivery() async throws {
    let host = Platform()
    host.localReady = true
    host.permissions = (true, false)
    let panel = silentPanel(host)
    panel.command = "Press Publish"
    panel.submit()
    let prompt = try await review(panel, button: "Press")
    host.sessions[0].loseReceipt = true
    panel.resolve(true, for: prompt)
    try await wait { !panel.busy }
    precondition(
      panel.failed && panel.panelState == .typing && panel.lastRequest == "Press Publish")
    precondition(
      panel.status.contains("Input may have been sent") && host.sessions[0].deliveries == 1)
    precondition(!panel.canEditFailedRequest)
    precondition(host.sessions[0].requests.count == 1 && panel.reviewWindow == nil)

    // An invalid next proposal after a receipt must not offer to replay the
    // original task. The same error before a first delivery is safe to edit.
    panel.command = "Publish and add a note"
    panel.submit()
    let publish = try await review(panel, button: "Press")
    host.sessions[1].draft = "No editor here"
    panel.resolve(true, for: publish)
    try await wait { !panel.busy }
    precondition(panel.failed && host.sessions[1].deliveries == 1 && !panel.canEditFailedRequest)

    host.configure = { $0.draft = "No editor here" }
    panel.command = "Add a note"
    panel.submit()
    try await wait { !panel.busy }
    precondition(host.sessions[2].deliveries == 0 && panel.canEditFailedRequest)
  }

  private static func editCorrection() async throws {
    let host = Platform()
    host.localReady = true
    host.permissions = (true, false)
    var turns = [Voice.Receiver]()
    let voice = Voice { receive in
      turns.append(receive)
      return {}
    }
    let panel = AssistantModel(voice: voice, platform: host)
    panel.toggleVoice()
    try await wait { turns.count == 1 }
    turns[0](.text("Publish the draft", final: true))
    let original = try await review(panel, button: "Press")
    try await wait { turns.count == 2 }
    turns[1](.text("Actually, just show me", final: false))
    precondition(panel.panelState == .review && panel.reviewFrozen && !host.sessions[0].stopped)
    panel.steer()
    turns[1](.text("Publish now", final: true))
    panel.resolve(true, for: original)
    precondition(panel.panelState == .typing && panel.command == "Actually, just show me")
    precondition(host.sessions.count == 1 && host.sessions[0].deliveries == 0)
    precondition(!panel.reviewFrozen && host.sessions[0].stopped)
    panel.toggleVoice()
    try await wait { turns.count == 3 }
    turns[2](.text("An unrelated partial", final: false))
    panel.steer()
    precondition(panel.command == "Actually, just show me")
  }

  private static func editBeforeSharing() async throws {
    let host = Platform()
    host.permissions = (true, false)
    var turns = [Voice.Receiver]()
    let voice = Voice { receive in
      turns.append(receive)
      return {}
    }
    let panel = AssistantModel(voice: voice, platform: host)
    panel.selectModel(.openAI)
    panel.options.apiKey = "fixture-key"
    panel.toggleVoice()
    try await wait { turns.count == 1 }
    turns[0](.text("The misheard request", final: true))
    let first = try await review(panel, button: "Share for task")
    precondition(panel.canEditReviewRequest && panel.lastRequest == "The misheard request")
    panel.editReviewRequest(for: first)
    precondition(panel.panelState == .typing && panel.command == "The misheard request")
    precondition(!voice.active && !panel.hasContext && host.sessions[0].requests.isEmpty)
    panel.command = "Press Publish"
    panel.submit()
    let replacement = try await review(panel, button: "Share for task")
    panel.editReviewRequest(for: first)
    precondition(panel.reviewWindow == replacement)
    panel.resolve(true, for: replacement)
    let press = try await review(panel, button: "Press")
    precondition(host.sessions[1].requests.first?.memory.recent.isEmpty == true)
    host.sessions[1].askAfterDelivery = true
    panel.resolve(true, for: press)
    let after = try await review(panel, button: "Continue", step: 2)
    precondition(!panel.canEditReviewRequest)
    panel.editReviewRequest(for: after)
    precondition(panel.reviewWindow == after && panel.command.isEmpty)
    panel.resolve(true, for: after)
    try await wait { !panel.busy }
    precondition(host.sessions[1].deliveries == 1 && panel.status == "Published")
  }
}
