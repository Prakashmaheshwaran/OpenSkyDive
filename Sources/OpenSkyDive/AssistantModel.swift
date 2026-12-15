import AppKit
import Combine

extension AgentOptions {
  func sameDestination(as other: AgentOptions) -> Bool {
    guard model == other.model else { return false }
    switch model {
    case .openAI: return apiKey == other.apiKey
    case .ollama: return localModel == other.localModel
    case .server: return serverModel == other.serverModel && serverPort == other.serverPort
    case .openRouter: return routerModel == other.routerModel && routerKey == other.routerKey
    case .local, .apple: return true
    }
  }

  func requiresSetup(appleReady: Bool, localReady: Bool) -> Bool {
    switch model {
    case .apple: !appleReady
    case .local: !localReady
    case .ollama: localModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    case .openAI: apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    case .server:
      !FreefallPlanner.valid(port: serverPort)
        || !FreefallPlanner.valid(model: serverModel, local: true)
    case .openRouter:
      !FreefallPlanner.valid(key: routerKey)
        || !FreefallPlanner.valid(model: routerModel, local: false)
    }
  }
}

extension AgentMemory {
  mutating func record(
    _ request: String, _ outcome: String, focus: Focus?,
    provider: PlannerChoice, completed: Bool, turn: TurnContext = .init()
  ) {
    // This includes a rejected, interrupted or expired first sharing review.
    // A later approval cannot authorize a request that was previously denied.
    guard completed || !provider.needsConsent else {
      retireTurn()
      return
    }
    var state = turn
    state.interrupted = !completed
    append(request, outcome, focus: focus, turn: state)
  }
}

/// An approval belongs to one prompt. A late click cannot approve a replacement.
struct ReviewWindow: Equatable {
  let id = UUID()
  let deadline: ContinuousClock.Instant

  init(now: ContinuousClock.Instant = .now) {
    deadline = now + .seconds(25)
  }

  func secondsLeft(at now: ContinuousClock.Instant = .now) -> Int {
    let remaining = now.duration(to: deadline).components
    return max(0, Int(remaining.seconds) + (remaining.attoseconds > 0 ? 1 : 0))
  }
}

/// Effects at the boundary of a command. An in-memory panel can use the same
/// model, review continuations and agent loop without starting a desktop session.
@MainActor
protocol AssistantPlatform: AnyObject {
  var appleReady: Bool { get }
  var localReady: Bool { get }
  var localInstalled: Bool { get }
  var voicePanelVisible: Bool { get }
  func voiceActivityChanged(_ active: Bool)
  var marker: AgentPointer? { get }
  func avoid(_ frame: CGRect)
  func avoidGroup(_ frames: [CGRect])
  func restorePlacement()
  var activePID: pid_t? { get }
  func sampleWindow(images: WindowStream?) async -> AgentScreen?
  func captureSelection() async throws -> WritingMaterial
  func followClick(
    in globalFrame: CGRect, window: GuideWindow, action: @escaping @MainActor () -> Void
  ) -> Bool
  func cancelFollowClick()
  var permissions: (access: Bool, capture: Bool) { get }
  func preference(_ key: String) -> Any?
  func save(_ preferences: [String: Any])
  func beginTask(_ request: String, options: AgentOptions, interface: any AgentInterface)
    -> AgentLoop
  func resetPointer()
  func endWork()
  func show()
}

extension AssistantPlatform {
  var localInstalled: Bool { localReady }
  var marker: AgentPointer? { nil }
  func avoid(_ frame: CGRect) {}
  func avoidGroup(_ frames: [CGRect]) {}
  func restorePlacement() {}
  var activePID: pid_t? { nil }
  func captureSelection() async throws -> WritingMaterial {
    throw Failure("Select some text in an editor first.")
  }
}

extension AssistantShell: AssistantPlatform {
  var activePID: pid_t? { Accessibility.frontmostPID() }
  func captureSelection() async throws -> WritingMaterial {
    guard voicePanelVisible, AXIsProcessTrusted(), let pid = activePID, pid != getpid() else {
      throw Failure("Select some text in an editor and allow Accessibility.")
    }
    let snapshot = try await WindowContext.observe(pid: pid)
    try Task.checkCancellation()
    guard activePID == pid, voicePanelVisible else { throw CancellationError() }
    return try await DesktopActions.captureSelection(in: snapshot)
  }
  func sampleWindow(images: WindowStream?) async -> AgentScreen? {
    guard voicePanelVisible, AXIsProcessTrusted(), let pid = activePID, pid != getpid(),
      let snapshot = try? await WindowContext.observe(pid: pid),
      !Task.isCancelled, !snapshot.hasSecureInput, !snapshot.containsSecureFields,
      !snapshot.truncated, !snapshot.limited,
      let owner = WindowContext.WindowIdentity(snapshot),
      await WindowContext.isCurrent(snapshot), pid == activePID, voicePanelVisible
    else {
      images?.stop()
      return nil
    }
    let screen = DesktopSession.describe(snapshot, image: nil, labels: nil)
    guard let images else { return screen }
    // A voice session never starts a capture until the user explicitly opts
    // in. Skip editors entirely. Check the same window again after OCR.
    guard CGPreflightScreenCaptureAccess(), !WindowContext.isSensitive(snapshot.title),
      !snapshot.controls.contains(where: \.editable),
      let (image, labels) = await images.watchFrame(
        pid: pid, frame: snapshot.frame, owner: owner, title: snapshot.title),
      !labels.contains(where: { WindowContext.isSensitive($0.text) }),
      !Task.isCancelled, voicePanelVisible, pid == activePID, AXIsProcessTrusted(),
      let current = try? await WindowContext.observe(pid: pid),
      !current.hasSecureInput, !current.containsSecureFields, !current.truncated, !current.limited,
      !current.controls.contains(where: \.editable),
      owner == WindowContext.WindowIdentity(current), current.title == snapshot.title,
      current.frame == snapshot.frame, await WindowContext.isCurrent(current),
      !Task.isCancelled, CGPreflightScreenCaptureAccess(), pid == activePID, voicePanelVisible
    else {
      images.stop()
      return Task.isCancelled || pid != activePID ? nil : screen
    }
    return DesktopSession.describe(current, image: image, labels: labels)
  }
  var appleReady: Bool { OnDeviceModel.available }
  var localInstalled: Bool { LocalRuntime.shared.supported && LocalRuntime.shared.installed }
  var localReady: Bool { LocalRuntime.shared.ready }
  var permissions: (access: Bool, capture: Bool) {
    (AXIsProcessTrusted(), CGPreflightScreenCaptureAccess())
  }
  func preference(_ key: String) -> Any? { UserDefaults.standard.object(forKey: key) }
  func save(_ preferences: [String: Any]) {
    for (key, value) in preferences { UserDefaults.standard.set(value, forKey: key) }
  }
  func beginTask(_ request: String, options: AgentOptions, interface: any AgentInterface)
    -> AgentLoop
  {
    let pointer: CGPoint? = options.model.needsConsent ? nil : requestPointer
    let desktop = DesktopSession(
      pid: beginWork(), goal: request, options: options, interface: interface,
      requestPointer: pointer)
    return AgentLoop(planner: options.planner, desktop: desktop)
  }
}

@MainActor
final class AssistantModel: ObservableObject, AgentInterface {
  @Published var command = "" {
    didSet { if !command.isEmpty && following { clearHighlight() } }
  }
  @Published var status = ""
  @Published var frontApp: String?
  @Published var options = AgentOptions() {
    didSet {
      if oldValue.guideOnly != options.guideOnly && hintWindow != nil { clearHighlight() }
      if oldValue.vision && !options.vision && watchingImages { endWindowWatch() }
      if !options.sameDestination(as: oldValue) {
        endWindowWatch()
        removeAttachment()
        if hintWindow != nil { clearHighlight() }
        // Changing credentials or a local endpoint changes who can receive
        // the conversation, even if the provider picker did not change.
        memory.reset()
        lastRequest = ""
        hasContext = false
        historyOpen = false
        lastModel = nil
        options.sharedImages = false
      }
    }
  }
  @Published private(set) var settingsOpen = false
  @Published private(set) var busy = false
  @Published private(set) var progress = ""
  @Published private(set) var approval: String?
  @Published private(set) var approvalButton = "Confirm"
  @Published private(set) var reviewFrozen = false
  private(set) var reviewWindow: ReviewWindow?
  @Published private(set) var failed = false
  @Published private(set) var hasContext = false
  @Published private(set) var historyOpen = false
  var history: [AgentMemory.Exchange] { memory.recent }
  var lastDelivery: String? { loop?.receipts.last?.summary }

  func toggleHistory() {
    guard panelState == .typing, hasContext else { return }
    if watchingWindow { endWindowWatch() }
    historyOpen.toggle()
  }

  func hideHistory() { historyOpen = false }
  @Published private(set) var pointing = false
  @Published private(set) var watchingWindow = false
  @Published private(set) var watchingImages = false
  @Published private(set) var visualSampleAvailable = false
  @Published private(set) var attachment: TextAttachment?
  private var attachmentJob: Task<Void, Never>?
  private var writingTurn = false
  private var timeline = WindowTimeline()
  private var visualTimeline = VisualTimeline()
  private var watchStream: WindowStream?
  private var typedWatchExpiry: Task<Void, Never>?
  private var watcher: Task<Void, Never>?
  @Published private(set) var following = false
  @Published private(set) var walk: GuideTrail?
  private var hintFrame: CGRect?
  private var hintWindow: GuideWindow?
  private var advanceHint: Task<Void, Never>?
  private var guideToken = UUID()
  @Published private(set) var lastRequest = ""
  @Published private(set) var access = false
  @Published private(set) var captureAccess = false
  let voice: Voice
  private let platform: any AssistantPlatform
  private var memory = AgentMemory()
  private let preview = IntentPreview()
  private var job: Task<Void, Never>?
  private var loop: AgentLoop?
  private var revision = 0

  /// A suspended desktop operation can resume after the user has moved on.
  /// Keep every callback, including deferred cleanup, with its original task.
  @MainActor
  private final class TaskPanel: AgentInterface {
    private weak var owner: AssistantModel?
    private let revision: Int

    init(_ owner: AssistantModel) {
      self.owner = owner
      revision = owner.revision
    }

    private var current: AssistantModel? {
      guard let owner, owner.revision == revision, owner.busy, !Task.isCancelled else { return nil }
      return owner
    }

    func update(_ text: String, step: Int) { current?.update(text, step: step) }
    func highlight(_ frame: CGRect, message: String?) {
      current?.highlight(frame, message: message)
    }
    func highlightGroup(_ frames: [CGRect]) { current?.highlightGroup(frames) }
    func guide(_ frames: [CGRect], message: String?, in window: GuideWindow) {
      current?.guide(frames, message: message, in: window)
    }
    func clearHighlight() { current?.clearHighlight() }
    func avoid(_ frame: CGRect) { current?.avoid(frame) }
    func avoidGroup(_ frames: [CGRect]) { current?.avoidGroup(frames) }
    func sending(_ description: String) { current?.sending(description) }
    func showPath(from start: CGPoint, to end: CGPoint) { current?.showPath(from: start, to: end) }
    func review(_ question: String, detail: String, button: String) async throws {
      guard let current else { throw CancellationError() }
      try await current.review(question, detail: detail, button: button)
    }
  }
  private var pending: CheckedContinuation<Void, Error>?
  private var expiry: Task<Void, Never>?
  private var hideHint: Task<Void, Never>?
  private var lastModel: PlannerChoice?
  private var pendingDelivery: String?

  init(voice: Voice = Voice(), platform: any AssistantPlatform = AssistantShell.shared) {
    self.platform = platform
    self.voice = voice
    refreshPermissions()
    if let last = PlannerChoice(rawValue: platform.preference("model") as? String ?? ""),
      !last.cloud
    {
      options.model = last
    }
    if options.model == .apple && !platform.appleReady && platform.localInstalled {
      options.model = .local
    }
    options.localModel = platform.preference("ollamaModel") as? String ?? options.localModel
    options.serverModel = platform.preference("serverModel") as? String ?? options.serverModel
    options.serverPort = platform.preference("serverPort") as? String ?? options.serverPort
    options.instructions = platform.preference("instructions") as? String ?? ""
    options.speed =
      ActionSpeed(rawValue: platform.preference("speed") as? String ?? "") ?? .balanced
    options.vision = platform.preference("windowImages") as? Bool ?? true
    options.strictReview = platform.preference("reviewNavigation") as? Bool ?? false
    voice.onDraft = { [weak self] text in self?.prepare(text) }
    voice.onCommand = { [weak self] text in
      guard let self else { return }
      guard self.platform.voicePanelVisible else {
        self.stop()
        return
      }
      self.start(text)
    }
    voice.onSpeechStart = { [weak self] in
      guard let self else { return }
      // A pending review is already stopped before delivery. Keep its original
      // deadline and block clicks until we know whether this is a correction.
      if self.reviewWindow != nil {
        self.reviewFrozen = true
      } else {
        self.interrupt(message: "Previous task stopped.")
      }
    }
    voice.onIgnoredConfirmation = { [weak self] in
      guard let self, self.reviewFrozen, let prompt = self.reviewWindow else { return }
      if prompt.secondsLeft() > 0 {
        self.reviewFrozen = false
      } else {
        self.resolve(false, for: prompt)
      }
    }
    voice.onActivityChange = { [weak self] active in
      guard let self else { return }
      if !active { self.endWindowWatch() }
      self.platform.voiceActivityChanged(active)
      // An interrupted or failed correction must never restore the prior action.
      if !active && self.reviewFrozen { self.resolve(false) }
    }
    voice.onListening = { [weak self] in self?.resumeWindowWatch() }
    voice.onStop = { [weak self] in self?.stop() }
  }

  var requiresSetup: Bool {
    options.requiresSetup(
      appleReady: options.model == .apple && platform.appleReady,
      localReady: options.model == .local && platform.localReady)
  }

  enum PanelState { case settings, setup, typing, listening, working, review }

  var panelState: PanelState {
    if settingsOpen { return .settings }
    if busy { return approval == nil ? .working : .review }
    if voice.active { return .listening }
    return requiresSetup ? .setup : .typing
  }

  var showsAccessHint: Bool { !access && panelState == .typing }

  func installLocalModel() {
    guard !busy, LocalRuntime.shared.supported else { return }
    selectModel(.local)
    if !settingsOpen { savePreferences() }
    LocalRuntime.shared.install()
  }

  func selectModel(_ model: PlannerChoice) {
    guard !busy, model != options.model else { return }
    options.sharedImages = false
    options.model = model
    preview.cancel()
    clearFeedback()
  }

  func toggleSettings() {
    guard !busy else { return }
    endWindowWatch()
    removeAttachment()
    hideHistory()
    if voice.active { voice.cancel() }
    preview.cancel()
    clearHighlight()
    if settingsOpen {
      savePreferences()
      clearFeedback()
    }
    settingsOpen.toggle()
    refreshPermissions()
    if !settingsOpen { platform.show() }
  }

  func savePreferences() {
    // Cloud use and API credentials expire on quit. Never put them in preferences.
    platform.save([
      "model": options.model.cloud ? PlannerChoice.apple.rawValue : options.model.rawValue,
      "serverModel": options.serverModel, "serverPort": options.serverPort,
      "ollamaModel": options.localModel, "instructions": options.instructions,
      "speed": options.speed.rawValue, "windowImages": options.vision,
      "reviewNavigation": options.strictReview,
    ])
  }

  func refreshPermissions() {
    (access, captureAccess) = platform.permissions
    if !access || (watchingImages && !captureAccess) { endWindowWatch() }
  }

  var canWatchWindow: Bool {
    watchSessionActive && (voice.listening || typedWatchExpiry != nil)
  }

  var canStartTypedWatch: Bool {
    canAttach && !watchingWindow && platform.voicePanelVisible
  }

  /// A typed question can use a short observation without starting the
  /// microphone. The permission lasts for one request or 45 seconds.
  func watchForNextQuestion() {
    guard canStartTypedWatch, platform.permissions.access else { return }
    clearHighlight()
    typedWatchExpiry = Task { [weak self] in
      do { try await Task.sleep(for: .seconds(45)) } catch { return }
      guard !Task.isCancelled else { return }
      self?.endWindowWatch()
    }
    watchingWindow = true
    resumeWindowWatch()
  }

  var canWatchImages: Bool {
    watchingWindow && canWatchWindow && options.vision && captureAccess
      && (options.model == .local || (options.model == .apple && OnDeviceModel.vision))
  }

  func toggleImageWatch() {
    guard watchingImages || (canWatchImages && platform.permissions.capture) else { return }
    pauseWindowWatch()
    watchingImages.toggle()
    resumeWindowWatch()
  }

  private var watchSessionActive: Bool {
    access && !busy && !settingsOpen && !historyOpen && attachment == nil
      && ((voice.active && voice.conversational) || typedWatchExpiry != nil)
      && !options.model.needsConsent && platform.voicePanelVisible
  }

  private func readyForSample() -> Bool {
    guard watchSessionActive, platform.permissions.access,
      !watchingImages || (options.vision && platform.permissions.capture)
    else {
      endWindowWatch()
      return false
    }
    // The recognizer may briefly close between utterances. Drop an in-flight
    // sample and resume on the next listening callback in this same session.
    guard voice.listening || typedWatchExpiry != nil else {
      watchStream?.stop()
      watchStream = nil
      watcher = nil
      return false
    }
    return true
  }

  func toggleWindowWatch() {
    if watchingWindow {
      endWindowWatch()
    } else if canWatchWindow {
      watchingWindow = true
      resumeWindowWatch()
    }
  }

  private func resumeWindowWatch() {
    guard watchingWindow, watcher == nil, canWatchWindow else { return }
    if watchingImages && canWatchImages { watchStream = WindowStream() }
    watcher = Task { [weak self] in
      while !Task.isCancelled {
        guard let self, self.readyForSample() else { return }
        let sample = await self.platform.sampleWindow(images: self.watchStream)
        guard !Task.isCancelled, self.readyForSample() else { return }
        if let sample {
          self.timeline.observe(sample)
          if self.watchingImages, sample.image != nil {
            let updated = await self.visualTimeline.adding(sample)
            guard !Task.isCancelled, self.readyForSample(), self.watchingImages else { return }
            self.visualTimeline = updated
            self.visualSampleAvailable = updated.hasSamples
          } else {
            self.visualTimeline = VisualTimeline()
            self.visualSampleAvailable = false
          }
        } else {
          self.timeline = WindowTimeline()
          self.visualTimeline = VisualTimeline()
          self.visualSampleAvailable = false
        }
        do { try await Task.sleep(for: .milliseconds(650)) } catch { return }
      }
    }
  }

  private func pauseWindowWatch() {
    watcher?.cancel()
    watcher = nil
    watchStream?.stop()
    watchStream = nil
    visualTimeline = VisualTimeline()
    visualSampleAvailable = false
    timeline = WindowTimeline()
  }

  private func endWindowWatch() {
    typedWatchExpiry?.cancel()
    typedWatchExpiry = nil
    pauseWindowWatch()
    watchingWindow = false
    watchingImages = false
  }

  func requestPermission(images: Bool) {
    if images {
      _ = CGRequestScreenCaptureAccess()
    } else {
      _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }
    refreshPermissions()
    if images ? !captureAccess : !access,
      let url = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?"
          + (images ? "Privacy_ScreenCapture" : "Privacy_Accessibility"))
    {
      NSWorkspace.shared.open(url)
    }
  }

  func clearFeedback() {
    status = ""
    failed = false
    voice.clearProblem()
  }

  enum TextAttachment {
    case reading
    case ready(WritingMaterial)
    case unavailable(String)
  }

  var canAttach: Bool {
    access && !busy && !settingsOpen && !requiresSetup && !options.model.needsConsent
      && attachment == nil && !historyOpen && !voice.active && !watchingWindow
  }

  func removeAttachment() {
    attachmentJob?.cancel()
    attachmentJob = nil
    attachment = nil
  }

  private func attach(_ material: WritingMaterial) {
    removeAttachment()
    guard material.valid, !options.model.needsConsent else {
      attachment = .unavailable("Text expired. Select it again.")
      return
    }
    attachment = .ready(material)
    let until = material.time + .seconds(120)
    attachmentJob = Task { [weak self] in
      do { try await Task.sleep(until: until, clock: .continuous) } catch { return }
      guard !Task.isCancelled else { return }
      self?.attachment = .unavailable("Text expired. Select it again.")
    }
  }

  // Reading editor contents is a deliberate, one-turn action. While the
  // attachment is unavailable the request cannot become a general task.
  func attachSelection() {
    guard canAttach, platform.voicePanelVisible else { return }
    clearHighlight()
    clearFeedback()
    preview.cancel()
    attachment = .reading
    attachmentJob = Task { [weak self] in
      guard let self else { return }
      do {
        let material = try await platform.captureSelection()
        try Task.checkCancellation()
        guard !options.model.needsConsent, platform.voicePanelVisible, !material.draft else {
          throw Failure("Select the text again in the original editor.")
        }
        attach(material)
      } catch {
        guard !Task.isCancelled else { return }
        attachment = .unavailable(error.localizedDescription)
      }
    }
  }

  // Only the proposed text can cross this boundary. The old approval and
  // action plan are abandoned before a replacement can be shown.
  private func keepDraftForCorrection() {
    guard let reviewWindow, let loop, loop.reviewingText else { return }
    removeAttachment()
    guard reviewWindow.secondsLeft() > 0, !options.model.needsConsent,
      pendingDelivery == nil, let draft = loop.pendingDraft, draft.draft
    else {
      attachment = .unavailable("That draft is unavailable. Remove it to start a new task.")
      return
    }
    attach(draft)
  }

  func newSession() {
    stop()
    hideHistory()
    memory.reset()
    hasContext = false
    lastRequest = ""
    command = ""
    clearFeedback()
  }

  func toggleVoice() { toggleVoice(pushToTalk: false) }

  func toggleVoice(pushToTalk: Bool) {
    if typedWatchExpiry != nil { endWindowWatch() }
    hideHistory()
    if voice.active {
      voice.cancel()
      if !busy { platform.show() }
    } else {
      if settingsOpen { toggleSettings() }
      if !busy {
        clearFeedback()
        clearHighlight()
      } else if reviewWindow == nil {
        interrupt(message: "Previous task stopped.")
      }
      guard !requiresSetup else { return }
      preview.cancel()
      if pushToTalk { voice.startHold() } else { voice.startConversation() }
    }
  }

  func steer() {
    keepDraftForCorrection()
    let draft = voice.editableDraft
    if voice.active { voice.cancel() }
    interrupt(message: "Tell me what to change.")
    if let draft, command.isEmpty { command = draft }
    platform.show()
  }

  // A correction should never offer to resubmit earlier, already-delivered steps.
  private var failedBeforeDelivery = false
  var canEditFailedRequest: Bool {
    failed && failedBeforeDelivery && !lastRequest.isEmpty && command.isEmpty && !voice.active
  }

  var canEditReviewRequest: Bool {
    !writingTurn && reviewWindow != nil && loop?.receipts.isEmpty == true && pendingDelivery == nil
  }

  func editReviewRequest(for prompt: ReviewWindow) {
    guard canEditReviewRequest, prompt == reviewWindow else { return }
    let draft = lastRequest
    if voice.active { voice.cancel() }
    interrupt(message: "")
    command = draft
    platform.show()
  }

  func takeOver() {
    guard busy else { return }
    if voice.active && !(voice.conversational && voice.listening && platform.voicePanelVisible) {
      voice.cancel()
    }
    preview.cancel()
    interrupt(message: "Paused for you. Tell me how to continue.")
  }

  func stop() {
    removeAttachment()
    endWindowWatch()
    preview.cancel()
    if voice.active { voice.cancel() }
    interrupt(message: "Stopped")
  }

  private func interrupt(message: String) {
    clearHighlight()
    guard busy else { return }
    revision &+= 1
    job?.cancel()
    loop?.stop()
    // Cancelling the request also cancels its URLSession task. Keep the managed
    // engine warm so a correction can start immediately on the same listener.
    let delivered = loop?.receipts.suffix(4).map(\.summary).joined(separator: " ") ?? ""
    let caution = deliveryCaution()
    remember("Interrupted. \(delivered)\(caution)", completed: false)
    resolve(false)
    finish(message + caution, refocus: false)
  }

  func resolve(_ approved: Bool, for prompt: ReviewWindow? = nil) {
    guard !approved || !reviewFrozen, let continuation = pending, let reviewWindow,
      prompt == nil || prompt == reviewWindow
    else { return }
    pending = nil
    self.reviewWindow = nil
    approval = nil
    if reviewFrozen {
      reviewFrozen = false
      voice.discardDraft()
    }
    expiry?.cancel()
    expiry = nil
    if reviewWindow.secondsLeft() == 0 {
      continuation.resume(throwing: Failure("Review expired. I stopped before this step."))
    } else if approved {
      platform.resetPointer()
      continuation.resume()
    } else {
      continuation.resume(throwing: CancellationError())
    }
  }

  func review(_ question: String, detail: String, button: String) async throws {
    try Task.checkCancellation()
    guard pending == nil, busy else { throw CancellationError() }
    status = question
    approvalButton = button
    let prompt = ReviewWindow()
    reviewWindow = prompt
    try await withCheckedThrowingContinuation { continuation in
      pending = continuation
      approval = detail
      expiry = Task { [weak self] in
        do { try await Task.sleep(until: prompt.deadline, clock: .continuous) } catch { return }
        self?.resolve(false, for: prompt)
      }
    }
    try Task.checkCancellation()
    status = "Checking the target…"
  }

  func sending(_ description: String) { pendingDelivery = description }

  private func deliveryCaution() -> String {
    pendingDelivery == nil ? "" : " Input may have been sent. Check the app before continuing."
  }

  func update(_ text: String, step: Int) {
    guard busy, !Task.isCancelled else { return }
    pendingDelivery = nil
    progress = "Step \(step)"
    status = text
  }

  func avoid(_ frame: CGRect) { platform.avoid(frame) }
  func avoidGroup(_ frames: [CGRect]) { platform.avoidGroup(frames) }

  func guide(_ frames: [CGRect], message: String?, in window: GuideWindow) {
    guard !Task.isCancelled, platform.activePID == window.pid, (1...6).contains(frames.count)
    else { return }
    hintWindow = window
    if frames.count == 1 { highlight(frames[0], message: message) } else { highlightGroup(frames) }
  }

  func highlight(_ frame: CGRect, message: String?) {
    guard !Task.isCancelled else { return }
    // show() replaces existing panels and can animate from the preceding arrow.
    hideHint?.cancel()
    hideHint = nil
    platform.marker?.show(frame, message: message)
    pointing = message != nil
    if pointing { expireHighlight(frame) }
  }

  func highlightGroup(_ frames: [CGRect]) {
    guard !Task.isCancelled else { return }
    hideHint?.cancel()
    platform.marker?.showGroup(frames)
    pointing = true
    expireHighlight(nil)
  }

  private func expireHighlight(_ frame: CGRect?) {
    guard let window = hintWindow else {
      clearHighlight()
      return
    }
    hintFrame = frame
    let deadline = ContinuousClock.now + .seconds(18)
    hideHint = Task { [weak self] in
      var nextCheck = ContinuousClock.now
      while ContinuousClock.now < deadline {
        do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
        guard let self, !Task.isCancelled else { return }
        if self.platform.activePID != window.pid {
          self.clearHighlight()
          if !self.busy && !self.status.isEmpty {
            self.status = "The active app changed. Ask for a new hint when you’re ready."
          }
          return
        }
        guard self.pointing, self.advanceHint == nil, ContinuousClock.now >= nextCheck else {
          continue
        }
        let valid = await window.isCurrent()
        guard !Task.isCancelled else { return }
        nextCheck = .now + .milliseconds(400)
        if !valid && self.advanceHint == nil { self.retirePosition(changed: true) }
      }
      self?.clearHighlight()
    }
  }

  func showPath(from start: CGPoint, to end: CGPoint) {
    guard !Task.isCancelled else { return }
    clearHighlight()
    platform.marker?.showPath(from: start, to: end)
  }

  func clearHighlight() {
    retirePosition()
    walk = nil
    hintWindow = nil
    hideHint?.cancel()
    hideHint = nil
  }

  // A new dialog in the same app may be exactly where the user intended
  // to go. Retire stale coordinates but keep a manual read-only continuation.
  private func retirePosition(changed: Bool = false) {
    guideToken = UUID()
    advanceHint?.cancel()
    advanceHint = nil
    platform.cancelFollowClick()
    following = false
    hintFrame = nil
    if pointing { platform.restorePlacement() }
    pointing = false
    platform.marker?.hide()
    if changed && !busy {
      status =
        canFollow
        ? "The window changed. Choose Next hint to check the new view."
        : "The window changed. Ask again to locate the controls."
    }
  }

  /// Following is opt-in for this one walkthrough. Listen for a click on
  /// the highlighted control only. The same request then runs in Guide mode.
  var canFollow: Bool {
    guard let walk, walk.canContinue, !busy, !settingsOpen, !options.model.needsConsent,
      !historyOpen, command.isEmpty, lastModel == options.model, hintWindow != nil
    else { return false }
    return true
  }

  var canFollowClicks: Bool {
    canFollow && pointing && hintFrame != nil && hintWindow?.identifiable == true
  }

  func followHighlights() {
    guard canFollowClicks, !following, let frame = hintFrame, let window = hintWindow,
      window.pid == platform.activePID,
      platform.voicePanelVisible
    else { return }
    let token = UUID()
    guideToken = token
    following = platform.followClick(in: frame, window: window) { [weak self] in
      guard let self, self.guideToken == token, self.following, self.advanceHint == nil else {
        return
      }
      self.advanceHint = Task { [weak self] in
        do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
        let valid = await window.isCurrent()
        guard let self, !Task.isCancelled, self.guideToken == token, self.following else { return }
        self.advanceHint = nil
        guard valid else {
          self.retirePosition(changed: true)
          return
        }
        self.continueGuide(automatic: true)
      }
    }
    if !following { status = "When you’ve tried this step, choose Next hint." }
  }

  func nextHint() { continueGuide(automatic: false) }

  private func continueGuide(automatic: Bool) {
    guard canFollow, let walk, platform.voicePanelVisible, hintWindow?.pid == platform.activePID
    else {
      clearHighlight()
      return
    }
    start(walk.goal, guide: walk, continueFollowing: automatic)
  }

  private func remember(_ outcome: String, completed: Bool = true) {
    // A selection can contain private information. Its answer is visible
    // in the panel, but is not context for later, unrelated requests.
    guard !writingTurn else { return }
    guard let lastModel, lastModel == options.model else { return }
    memory.record(
      lastRequest, outcome, focus: loop?.focus, provider: lastModel, completed: completed,
      turn: loop?.turn ?? TurnContext())
    hasContext = !memory.recent.isEmpty
  }

  private func finish(_ message: String, refocus: Bool) {
    if !pointing { clearHighlight() }
    busy = false
    writingTurn = false
    pendingDelivery = nil
    progress = ""
    job = nil
    loop = nil
    status = message
    platform.endWork()
    resumeWindowWatch()
    if refocus && !voice.active { platform.show() }
  }

  func prepare(_ draft: String) {
    guard attachment == nil, !busy, !settingsOpen, options.model == .apple, platform.appleReady
    else {
      preview.cancel()
      return
    }
    preview.update(draft)
  }

  func submit() {
    if voice.active { voice.cancel() }
    voice.clearProblem()
    start(command)
  }

  private func start(
    _ requestText: String, guide: GuideTrail? = nil, continueFollowing: Bool = false
  ) {
    let request = requestText.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !request.isEmpty else { return }
    keepDraftForCorrection()
    interrupt(message: "")
    let material: WritingMaterial?
    switch attachment {
    case .reading, .unavailable:
      command = request
      return
    case .ready(let selection):
      material = selection
      removeAttachment()
    case nil:
      material = nil
    }
    let useWatch =
      watchingWindow && (voice.active || typedWatchExpiry != nil) && !options.model.needsConsent
      && guide == nil
      && material == nil && platform.voicePanelVisible && platform.permissions.access
    let prior = useWatch ? timeline : WindowTimeline()
    let visuals =
      useWatch && watchingImages && platform.permissions.capture && options.vision
      ? visualTimeline : VisualTimeline()
    if typedWatchExpiry != nil { endWindowWatch() } else { pauseWindowWatch() }
    hideHistory()
    guard !requiresSetup else {
      if voice.active { voice.cancel() }
      command = request
      preview.cancel()
      if material != nil {
        attachment = .unavailable("Choose a local model and reattach the text.")
      }
      clearFeedback()
      return
    }
    if lastModel != options.model {
      memory.reset()
      hasContext = false
    }
    let prepared = preview.take(request)
    lastModel = options.model
    lastRequest = request
    writingTurn = material != nil
    if writingTurn {
      memory.retireTurn()
      preview.cancel()
    }
    refreshPermissions()
    command = ""
    failed = false
    busy = true
    status = "Understanding your request…"
    revision &+= 1
    let current = revision
    var options = self.options
    if guide != nil { options.guideOnly = true }
    let loop = platform.beginTask(request, options: options, interface: TaskPanel(self))
    self.loop = loop
    let input = AgentRequest(
      goal: request, memory: memory, guidanceOnly: options.guideOnly,
      preferences: options.instructions, screen: AgentScreen(app: "Desktop"),
      shortcuts: DirectInput.shortcuts, guide: guide, timeline: prior, visualTimeline: visuals)
    job = Task {
      do {
        var scoped = input
        if material == nil, options.model == .apple, let prepared {
          scoped.intent = await withTaskCancellationHandler {
            await prepared.value
          } onCancel: {
            prepared.cancel()
          }
        }
        try Task.checkCancellation()
        let message: String
        if let material {
          message = try await loop.runWriting(request, source: material, options: options)
        } else {
          message = try await loop.run(scoped)
        }
        try Task.checkCancellation()
        guard revision == current else { return }
        remember(message)
        if pointing && !options.model.needsConsent { walk = loop.guide }
        finish(message, refocus: !continueFollowing)
        if continueFollowing, canFollow, walk?.repeated != true { followHighlights() }
      } catch {
        guard revision == current else { return }
        failedBeforeDelivery = !writingTurn && loop.receipts.isEmpty && pendingDelivery == nil
        failed = !(error is CancellationError)
        if material != nil, failed {
          lastRequest = ""
          attachment = .unavailable(
            "Text detached. Reattach it or remove this to start a new task.")
        }
        let delivered = loop.receipts.suffix(4).map(\.summary).joined(separator: " ")
        let caution = deliveryCaution()
        remember("Stopped. \(delivered)\(caution)", completed: false)
        finish((failed ? error.localizedDescription : "Cancelled") + caution, refocus: true)
      }
    }
  }
}

/// Speculate only about intent, only on device. A partial transcript or edit can
/// never access a window or perform an operation. Resolve only an exact final match.
@MainActor
final class IntentPreview {
  private var draft = ""
  private var work: Task<AgentIntent?, Never>?

  func update(
    _ value: String, planner: any AgentPlanning = OnDeviceModel(),
    delay: Duration = .milliseconds(320)
  ) {
    let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
    guard text != draft else { return }
    cancel()
    guard text.count > 4, text.utf8.count <= 8192 else { return }
    draft = text
    work = Task {
      do {
        try await Task.sleep(for: delay)
        try Task.checkCancellation()
        let result = try await planner.interpret(text)
        try Task.checkCancellation()
        return result
      } catch { return nil }
    }
  }

  func take(_ final: String) -> Task<AgentIntent?, Never>? {
    guard final == draft else {
      cancel()
      return nil
    }
    draft = ""
    defer { work = nil }
    return work
  }

  func cancel() {
    work?.cancel()
    work = nil
    draft = ""
  }
}
