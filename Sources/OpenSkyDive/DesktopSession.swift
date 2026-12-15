import AppKit
import ApplicationServices

enum PlannerChoice: String, CaseIterable, Sendable {
  case apple = "Apple Intelligence"
  case local = "Local Vision"
  case ollama = "Ollama"
  case openAI = "OpenAI API"
  case server = "Local server"
  case openRouter = "OpenRouter"

  var cloud: Bool { self == .openAI || self == .openRouter }
  var needsConsent: Bool { cloud || self == .ollama || self == .server }

  var badge: String {
    switch self {
    case .apple: "On device"
    case .local: "Local Vision"
    case .ollama: "Ollama"
    case .openAI: "OpenAI API"
    case .server: "Local server"
    case .openRouter: "OpenRouter"
    }
  }
}

/// The managed service is never started for a different provider. Revalidate
/// the child process, its listener and the installed model before each request.
struct LocalVisionPlanner: AgentPlanning {
  func compose(_ request: WritingRequest) async throws -> AgentDecision {
    try await local().compose(request)
  }

  @MainActor func local() async throws -> LocalStrategy {
    let port = try await LocalRuntime.shared.start()
    try Task.checkCancellation()
    return LocalStrategy(
      model: RemoteModel(.ollama(model: LocalRuntime.model, port: port), runtime: .shared))
  }

  func interpret(_ goal: String) async throws -> AgentIntent? {
    try await local().interpret(goal)
  }

  func endsWithEntry(_ goal: String) async throws -> Bool {
    try await local().endsWithEntry(goal)
  }

  func readTransfer(_ input: AgentRequest, scope: WindowTransfer) async throws -> String? {
    try await local().readTransfer(input, scope: scope)
  }

  func next(_ input: AgentRequest) async throws -> AgentDecision {
    try await local().next(input)
  }
}

enum ActionSpeed: String, CaseIterable, Sendable {
  case deliberate = "Deliberate"
  case balanced = "Balanced"
  case fast = "Fast"

  var delay: Duration {
    switch self {
    case .deliberate: .milliseconds(680)
    case .balanced: .milliseconds(230)
    case .fast: .milliseconds(85)
    }
  }
}

struct AgentOptions: Sendable {
  var model = PlannerChoice.apple
  var localModel = "qwen3.5:9b"
  var serverModel = ""
  var serverPort = "1234"
  var routerModel = ""
  var routerKey = ""
  var apiKey = ""
  var instructions = ""
  var vision = true
  var sharedImages = false
  var useImages: Bool {
    get { model.needsConsent ? sharedImages : vision }
    set { if model.needsConsent { sharedImages = newValue } else { vision = newValue } }
  }
  var guideOnly = false
  var strictReview = false
  var speed = ActionSpeed.balanced

  var reviewNavigation: Bool { strictReview || model.needsConsent }

  func requiresSwitchReview(_ name: String, in goal: String) -> Bool {
    // A word in the prompt may be quoted or negated. External proposals
    // have no independently established authorization to launch an app.
    reviewNavigation || !DesktopSession.namesApp(name, in: goal)
  }

  func permitsObservation(_ snapshot: WindowContext.Snapshot, labels: [WindowStream.Label]? = nil)
    -> Bool
  {
    guard !snapshot.hasSecureInput else { return false }
    // A sensitive heading and its value can be separate AX or OCR nodes.
    // Dropping just the heading or image would still expose adjacent text.
    return !model.needsConsent
      || (!snapshot.truncated && !snapshot.containsSecureFields
        && labels?.contains(where: { WindowContext.isSensitive($0.text) }) != true)
  }

  var planner: any AgentPlanning {
    switch model {
    case .apple: OnDeviceModel()
    case .local: LocalVisionPlanner()
    case .ollama: RemoteModel(.ollama(model: localModel))
    case .openAI: RemoteModel(.openAI(apiKey: apiKey))
    case .server: FreefallPlanner(.loopback(port: serverPort), model: serverModel)
    case .openRouter: FreefallPlanner(.openRouter(apiKey: routerKey), model: routerModel)
    }
  }
}

@MainActor
protocol AgentInterface: AnyObject {
  func update(_ text: String, step: Int)
  func review(_ question: String, detail: String, button: String) async throws
  func highlight(_ frame: CGRect, message: String?)
  func highlightGroup(_ frames: [CGRect])
  func guide(_ frames: [CGRect], message: String?, in window: GuideWindow)
  func clearHighlight()
  func avoid(_ frame: CGRect)
  func avoidGroup(_ frames: [CGRect])
  func sending(_ description: String)
  func showPath(from start: CGPoint, to end: CGPoint)
}

extension AgentInterface {
  func highlightGroup(_ frames: [CGRect]) {}
  func guide(_ frames: [CGRect], message: String?, in window: GuideWindow) {
    if frames.count == 1 { highlight(frames[0], message: message) } else { highlightGroup(frames) }
  }
  func avoidGroup(_ frames: [CGRect]) {}
  func sending(_ description: String) {}
  func showPath(from start: CGPoint, to end: CGPoint) {}
}

/// Owns the transient AX tree and live window stream for exactly one task. The model
/// gets a bounded description, never AX references or an executable closure.
@MainActor
final class DesktopSession: AgentEnvironment {
  private let options: AgentOptions
  private let goal: String
  private let interface: any AgentInterface
  private let stream = WindowStream()
  private var pid: pid_t?
  private var view: WindowContext.Snapshot?
  private(set) var pendingDraft: WritingMaterial?
  private var sharing = [pid_t: Bool]()
  private var stopped = false
  private var awaitingLaunch = false
  private var requestPointer: CGPoint?
  private struct Refresh {
    let original: WindowContext.Snapshot
    let control: WindowContext.Control
    let usedImages: Bool
  }
  private var refresh: Refresh?

  init(
    pid: pid_t?, goal: String, options: AgentOptions, interface: any AgentInterface,
    requestPointer: CGPoint? = nil
  ) {
    self.requestPointer = options.model.needsConsent ? nil : requestPointer
    self.pid = pid
    self.options = options
    self.goal = goal
    self.interface = interface
  }

  func stop() {
    stopped = true
    stream.stop()
    view = nil
    pendingDraft = nil
    refresh = nil
    sharing.removeAll()
  }

  func status(_ message: String, step: Int) { interface.update(message, step: step) }

  private func check() throws {
    if stopped { throw CancellationError() }
    try Task.checkCancellation()
  }

  private func ensureFrontmost(_ pid: pid_t) throws {
    try check()
    guard pid != getpid(), Accessibility.frontmostPID() == pid else {
      throw Failure("The active app changed. I stopped before the next step.")
    }
  }

  @discardableResult
  private func consent(app: String, images: Bool) async throws -> Bool {
    guard options.model.needsConsent else { return false }
    let key = pid ?? 0
    if let grantedImages = sharing[key], grantedImages || !images { return false }
    let material = images ? "visible text, controls and window images" : "visible text and controls"
    let cloud = options.model.cloud
    let destination: String =
      switch options.model {
      case .server: "127.0.0.1:\(options.serverPort) (\(options.serverModel))"
      case .openRouter: "OpenRouter and its provider (\(options.routerModel))"
      case .openAI: "OpenAI"
      case .ollama: "Ollama on port 11434"
      case .local, .apple: throw CancellationError()
      }
    let warning =
      cloud
      ? "API charges apply."
      : "Only proceed if you trust this service. It can forward requests to the cloud."
    try await interface.review(
      "Share \(app) with \(destination) for this task?",
      detail:
        "Sends your request, recent conversation, preferences, results, window title, \(material). \(warning)",
      button: "Share for task")
    try check()
    sharing[key] = images
    return true
  }

  // An explicit app switch can be prepared from the local user-only inference.
  // Do not inspect a private, unrelated window just to leave it.
  func launching(_ app: String) throws -> AgentScreen? {
    try check()
    guard !options.guideOnly, Self.namesApp(app, in: goal),
      let name = try? DesktopActions.appName(app),
      let target = try? DesktopActions.resolve(name, candidates: DesktopActions.applications())
    else { return nil }
    let active = pid.flatMap { NSRunningApplication(processIdentifier: $0) }
    if let pid { try ensureFrontmost(pid) }
    guard active?.bundleURL?.resolvingSymlinksInPath().standardizedFileURL != target,
      active?.localizedName?.localizedCaseInsensitiveCompare(name) != .orderedSame
    else { return nil }
    return AgentScreen(app: active?.localizedName ?? "Desktop", canControl: false)
  }

  private func checkPrivacy(_ snapshot: WindowContext.Snapshot, labels: [WindowStream.Label]? = nil)
    throws
  {
    guard options.permitsObservation(snapshot, labels: labels) else {
      stream.stop()
      throw Failure(
        "A protected field or window is visible. Take over here, then continue in another window.")
    }
  }

  func observe(after: ContinuousClock.Instant?) async throws -> AgentScreen {
    try check()
    // A gesture belongs only to the window where the request started.
    let pointer = after == nil && !awaitingLaunch ? requestPointer : nil
    requestPointer = nil
    if after != nil { try await Task.sleep(for: options.speed.delay) }
    view = nil
    if let refresh { return try await observeAgain(refresh) }
    let app =
      pid.flatMap { NSRunningApplication(processIdentifier: $0)?.localizedName } ?? "Desktop"
    if let pid { try ensureFrontmost(pid) }
    guard let pid, AXIsProcessTrusted() else {
      stream.stop()
      try await consent(app: app, images: false)
      return AgentScreen(
        app: app, canControl: false,
        limitation:
          "No window access. You can open applications. Other actions need Accessibility in Settings."
      )
    }
    var snapshot: WindowContext.Snapshot
    do {
      snapshot = try await inspect(pid: pid)
    } catch {
      try ensureFrontmost(pid)
      stream.stop()
      try await consent(app: app, images: false)
      return AgentScreen(
        app: app, canControl: false,
        limitation:
          "No readable foreground window. You can open applications or ask the user to bring a window forward."
      )
    }
    awaitingLaunch = false
    try ensureFrontmost(pid)
    try checkPrivacy(snapshot)
    var images =
      options.useImages && !snapshot.containsSecureFields && CGPreflightScreenCaptureAccess()
      && !snapshot.truncated
    if !images { stream.stop() }
    let newConsent = try await consent(app: snapshot.app, images: images)
    try ensureFrontmost(pid)
    if newConsent {
      // A review can take seconds. Never trust a pre-review privacy snapshot.
      let current = try await inspect(pid: pid)
      try checkPrivacy(current)
      guard snapshot.sameView(as: current) else {
        throw Failure("The window changed during review. Try again.")
      }
      snapshot = current
      images = images && !current.containsSecureFields && !current.truncated
    }
    let observation: Observation
    if images {
      observation = try await Self.stableObservation(
        starting: snapshot, after: after, acquire: acquire,
        reread: {
          self.stream.stop()
          try self.ensureFrontmost(pid)
          return try await self.inspect(pid: pid)
        }
      )
    } else {
      stream.stop()
      observation = Observation(snapshot: snapshot)
    }
    try check()
    var description = Self.describe(
      observation.snapshot, image: observation.image, labels: observation.labels)
    if let reviewed = description.image {
      description.regions = await Self.regions(in: reviewed)
    }
    if let pointer, await WindowContext.containsPointer(pointer, in: observation.snapshot) {
      description.requestPointer = pointer
    }
    guard await WindowContext.isCurrent(observation.snapshot) else {
      throw Failure("The window changed while I was reading it. Please try again.")
    }
    try ensureFrontmost(pid)
    view = observation.snapshot
    return description
  }

  struct Observation {
    let snapshot: WindowContext.Snapshot
    var image: CGImage?
    var labels: [WindowStream.Label]?
  }

  /// A page can finish loading while Vision reads its old pixels. Rebuild the
  /// entire observation once, pinned to the original AX window, without ever
  /// executing a step, changing the app or falling back to an app-only read.
  static func stableObservation(
    starting original: WindowContext.Snapshot, after: ContinuousClock.Instant?,
    acquire: (WindowContext.Snapshot, ContinuousClock.Instant?) async throws -> Observation?,
    reread: () async throws -> WindowContext.Snapshot
  ) async throws -> Observation {
    let changed = Failure("The window changed during capture. Try again.")
    var snapshot = original
    for attempt in 0...1 {
      try Task.checkCancellation()
      guard !snapshot.hasSecureInput, original.hasSameWindow(as: snapshot) else { throw changed }
      let read = try await acquire(snapshot, attempt == 0 ? after : .now)
      try Task.checkCancellation()
      if let read {
        let latest = read.snapshot
        guard !latest.hasSecureInput, original.hasSameWindow(as: latest) else { throw changed }
        if read.image == nil { return read }
        if snapshot.sameView(as: latest), snapshot.limited == latest.limited,
          snapshot.controls.count == latest.controls.count,
          zip(snapshot.controls, latest.controls).allSatisfy({ $0.matchesAppearance($1) })
        {
          return read
        }
      }
      guard attempt == 0 else { throw changed }
      snapshot = try await reread()
    }
    throw changed
  }

  /// Nil means the original observation went stale. An AX-only result is
  /// final, including when OCR failed or images became unavailable.
  private func acquire(
    _ snapshot: WindowContext.Snapshot, after: ContinuousClock.Instant?
  ) async throws -> Observation? {
    let pid = snapshot.pid
    try ensureFrontmost(pid)
    try checkPrivacy(snapshot)
    guard self.pid == pid, !options.model.needsConsent || sharing[pid] == true else {
      throw Failure("Window image sharing is no longer authorized.")
    }
    guard options.useImages, !snapshot.containsSecureFields, !snapshot.truncated,
      CGPreflightScreenCaptureAccess()
    else {
      stream.stop()
      return Observation(snapshot: snapshot)
    }
    var image = await stream.image(pid: pid, frame: snapshot.frame, after: after)
    if image == nil, await WindowContext.isCurrent(snapshot) {
      // A timed-out suspended stream was retired. Check the AX window again
      // before discovering its replacement, even for another window in this app.
      try await Task.sleep(for: .milliseconds(60))
      try ensureFrontmost(pid)
      guard await WindowContext.isCurrent(snapshot) else { return nil }
      image = await stream.image(pid: pid, frame: snapshot.frame, after: after)
    }
    guard let image else {
      return await WindowContext.isCurrent(snapshot) ? Observation(snapshot: snapshot) : nil
    }
    let sparse = snapshot.controls.lazy.filter { $0.actionable && $0.enabled }.prefix(5).count < 5
    let labels = await WindowStream.text(in: image, refining: sparse)
    try ensureFrontmost(pid)
    try checkPrivacy(snapshot, labels: labels)
    let safe = labels?.contains(where: { WindowContext.isSensitive($0.text) }) == false
    if !safe { stream.stop() }
    let revised: WindowContext.Snapshot
    do {
      revised = try await WindowContext.observe(pid: pid)
    } catch let error as Failure {
      try ensureFrontmost(pid)
      guard safe else { throw error }
      return nil
    }
    try ensureFrontmost(pid)
    try checkPrivacy(revised, labels: labels)
    guard snapshot.hasSameWindow(as: revised) else {
      throw Failure("The active window changed during capture.")
    }
    guard safe, !revised.containsSecureFields, !revised.truncated else {
      stream.stop()
      return Observation(snapshot: revised)
    }
    // isCurrent checks the retained focus identity as well as title and bounds.
    guard await WindowContext.isCurrent(snapshot) else { return nil }
    return Observation(snapshot: revised, image: image, labels: labels)
  }

  /// A refresh gets one strict native read. Do not fall back to app launch,
  /// a partial snapshot, old pixels or coordinates after a layout change.
  private func observeAgain(_ refresh: Refresh) async throws -> AgentScreen {
    let original = refresh.original
    try ensureFrontmost(original.pid)
    guard pid == original.pid, !refresh.usedImages || CGPreflightScreenCaptureAccess(),
      !options.model.needsConsent || sharing[original.pid] != nil,
      await WindowContext.isCurrent(original)
    else { throw Failure("The original window is no longer available.") }
    let updated = try await WindowContext.observe(pid: original.pid)
    try checkPrivacy(updated)
    guard let index = updated.reacquire(refresh.control, from: original),
      await WindowContext.isCurrent(updated.controls[index], in: updated)
    else { throw Failure("I couldn’t verify the same control in the original window.") }
    try ensureFrontmost(original.pid)
    view = updated
    var screen = Self.describe(updated, image: nil, labels: nil)
    screen.directInput = false
    return screen
  }

  private nonisolated static func regions(in image: CGImage) async -> [VisualRegions.Region] {
    VisualRegions.detect(in: image)
  }

  private func inspect(pid: pid_t) async throws -> WindowContext.Snapshot {
    // Launch Services can report activation before the first window is on screen.
    let deadline = ContinuousClock.now + (awaitingLaunch ? .seconds(2) : .milliseconds(320))
    while true {
      try ensureFrontmost(pid)
      do {
        let snapshot = try await WindowContext.observe(pid: pid)
        if !awaitingLaunch || !snapshot.controls.isEmpty || snapshot.hasSecureInput
          || ContinuousClock.now >= deadline
        {
          return snapshot
        }
      } catch {
        if ContinuousClock.now >= deadline { throw error }
      }
      try await Task.sleep(for: .milliseconds(75))
    }
  }

  nonisolated static func describe(
    _ snapshot: WindowContext.Snapshot, image: CGImage?, labels: [WindowStream.Label]?
  ) -> AgentScreen {
    guard !snapshot.hasSecureInput else {
      return AgentScreen(app: snapshot.app, canControl: false, limitation: "Protected window")
    }
    let image =
      snapshot.containsSecureFields || snapshot.truncated
        || labels?.contains(where: { WindowContext.isSensitive($0.text) }) != false ? nil : image
    let window = snapshot.frame
    var targets = snapshot.controls.enumerated().map { index, control in
      AgentTarget(
        source: .native(index), label: control.label,
        role: control.isTab
          ? "Tab" : String(control.role.dropFirst(control.role.hasPrefix("AX") ? 2 : 0)),
        frame: control.frame, canPress: control.actionable && control.enabled,
        focused: control.focused, editable: control.editable, selected: control.selected)
    }
    // Native labels frequently duplicate nearby static captions. Preserve their
    // source indices and prefer the actual control when the two share a row.
    let controls = targets.filter(\.canPress)
    targets.removeAll { item in
      !item.canPress && item.role == "StaticText"
        && controls.contains { control in
          control.label == item.label && abs(item.frame.midY - control.frame.midY) < 12
        }
    }
    if image != nil, let labels {
      for label in labels {
        guard targets.count < 144, let text = WindowContext.clean(label.text) else { continue }
        let rect = CGRect(
          x: window.minX + label.bounds.minX * window.width,
          y: window.minY + label.bounds.minY * window.height,
          width: label.bounds.width * window.width, height: label.bounds.height * window.height)
        guard !rect.isEmpty, window.contains(rect),
          !targets.contains(where: {
            ($0.frame.intersects(rect) && $0.canPress)
              || ($0.label.localizedCaseInsensitiveCompare(text) == .orderedSame
                && ($0.frame.intersects(rect) || abs($0.frame.midY - rect.midY) < 12))
          })
        else { continue }
        targets.append(
          AgentTarget(
            source: .visual, label: text,
            role: "visible text", frame: rect, canPress: true))
      }
    }
    return AgentScreen(
      app: snapshot.app, title: snapshot.title, targets: targets,
      partial: snapshot.truncated || snapshot.limited, image: image,
      directInput: !snapshot.containsSecureFields && !snapshot.truncated,
      frame: window, window: WindowContext.WindowIdentity(snapshot))
  }

  private func current() async throws -> WindowContext.Snapshot {
    try check()
    guard let view, await WindowContext.isCurrent(view) else {
      throw Failure("The window changed. I stopped before sending input.")
    }
    try check()
    return view
  }

  private func position(_ normalized: CGPoint, in view: WindowContext.Snapshot) throws -> CGPoint {
    let point = CGPoint(
      x: view.frame.minX + normalized.x * max(0, view.frame.width - 1),
      y: view.frame.minY + normalized.y * max(0, view.frame.height - 1))
    guard view.frame.contains(point) else { throw Failure("The target is outside the window.") }
    return point
  }

  private nonisolated static func guideNumber(pid: pid_t, frame: CGRect) async -> CGWindowID? {
    guard
      let windows = CGWindowListCopyWindowInfo(
        [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
    else { return nil }
    return WindowStream.identifier(pid: pid, frame: frame, in: windows)
  }

  /// Window captures also contain covered and off-display pixels. Verify the
  /// focused AX window after capture, then check each visual point before drawing.
  private func guideWindow(
    _ points: [CGPoint], on screen: AgentScreen, in snapshot: WindowContext.Snapshot
  ) async throws -> GuideWindow {
    let frame = snapshot.frame
    if !points.isEmpty {
      let relative = points.map {
        CGPoint(x: ($0.x - frame.minX) / frame.width, y: ($0.y - frame.minY) / frame.height)
      }
      guard let before = screen.image,
        let now = await stream.image(pid: snapshot.pid, frame: frame, after: .now),
        relative.allSatisfy({ WindowStream.matches(before, now, near: $0) })
      else { throw Failure("That area changed. Ask again to locate it.") }
    }
    let number = await Self.guideNumber(pid: snapshot.pid, frame: frame)
    guard let identity = WindowContext.WindowIdentity(snapshot),
      await WindowContext.isCurrent(snapshot)
    else { throw Failure("The window changed. Ask again to locate the target.") }
    try ensureFrontmost(snapshot.pid)
    let displays = NSScreen.screens.map(\.frame)
    if !points.isEmpty {
      guard let number,
        PointerLayout.visible(
          points, in: frame, displays: displays, id: number,
          windowAt: { NSWindow.windowNumber(at: $0, belowWindowWithWindowNumber: 0) })
      else { throw Failure("The target is covered or off screen. Bring it into view.") }
    }
    return GuideWindow(pid: snapshot.pid, number: number, frame: frame) {
      guard displays == NSScreen.screens.map(\.frame) else { return false }
      return await identity.isPresented(frame: frame)
    }
  }

  func showGroup(_ targets: [AgentTarget], on screen: AgentScreen) async throws {
    let snapshot = try await current()
    guard !options.model.needsConsent, (2...6).contains(targets.count) else {
      throw Failure("Choose a local model for multiple highlights.")
    }
    let frames = targets.map(\.frame)
    interface.avoidGroup(frames)
    var visualCenters = [CGPoint]()
    let changed = Failure("One of the controls moved. Ask again to locate the group.")
    for target in targets {
      try check()
      guard screen.target(target.label) == target, snapshot.frame.contains(target.frame)
      else { throw changed }
      switch target.source {
      case .native(let index):
        guard snapshot.controls.indices.contains(index),
          await WindowContext.isCurrent(snapshot.controls[index], in: snapshot)
        else { throw changed }
      case .visual:
        visualCenters.append(CGPoint(x: target.frame.midX, y: target.frame.midY))
      }
    }
    let window = try await guideWindow(visualCenters, on: screen, in: snapshot)
    try check()
    interface.guide(frames, message: nil, in: window)
  }

  func show(_ step: AgentDecision, on screen: AgentScreen) async throws -> String {
    let view = try await current()
    let box: CGRect
    let label: String
    if step.action == .point, let target = screen.target(step.value) {
      interface.avoid(target.frame)
      if case .native(let index) = target.source {
        guard view.controls.indices.contains(index),
          await WindowContext.isCurrent(view.controls[index], in: view)
        else { throw Failure("That item moved. Ask again to locate it.") }
      }
      box = target.frame
      label = target.label
    } else if step.action == .mark, screen.image != nil,
      let coord = try step.normalizedPoints().first
    {
      let p = try position(coord, in: view)
      box = CGRect(x: p.x - 16, y: p.y - 16, width: 32, height: 32)
      interface.avoid(box)
      label = "Here"
    } else {
      throw Failure("The requested item is no longer visible.")
    }
    let visual = step.action == .mark || screen.target(step.value)?.source == .visual
    let points = visual ? [CGPoint(x: box.midX, y: box.midY)] : []
    let window = try await guideWindow(points, on: screen, in: view)
    try check()
    interface.guide([box], message: String(label.prefix(65)), in: window)
    let explanation = step.note.trimmingCharacters(in: .whitespacesAndNewlines)
    return explanation.isEmpty
      ? "Highlighted “\(label)” in \(screen.app)." : "Highlighted “\(label)”. \(explanation)"
  }

  func perform(_ step: AgentDecision, on screen: AgentScreen) async throws -> AgentReceipt {
    try check()
    guard !options.guideOnly else { throw Failure("Switch to Act to make changes.") }
    if let refresh {
      guard step.action == .press, let view,
        !refresh.usedImages || CGPreflightScreenCaptureAccess(),
        let index = view.reacquire(refresh.control, from: refresh.original),
        screen.target(step.value)?.source == .native(index)
      else { throw Failure("The proposed action changed after the control moved. Ask again.") }
    }
    if step.action == .open { return try await open(step.value, from: screen) }
    let snapshot = try await current()
    do {
      let receipt = try await attempt(step, on: screen, in: snapshot)
      refresh = nil
      return receipt
    } catch let moved as WindowContext.Relayout {
      try check()
      guard refresh == nil, step.action == .press, pid == snapshot.pid,
        await WindowContext.isCurrent(snapshot)
      else { throw Failure("The control changed again. Check the window before continuing.") }
      try ensureFrontmost(snapshot.pid)
      stream.stop()
      refresh = Refresh(
        original: snapshot, control: moved.original, usedImages: screen.image != nil)
      view = nil
      throw StaleViewBeforeDispatch()
    }
  }

  func revise(_ text: String, previous: TurnContext.Entry, on screen: AgentScreen) async throws
    -> AgentReceipt
  {
    try check()
    let snapshot = try await current()
    guard !options.guideOnly, refresh == nil, previous.matches(screen),
      let identity = previous.identity,
      identity.matches(snapshot)
    else {
      throw Failure(
        "I can’t confirm this is the same field. Select the text to replace, then make a new request."
      )
    }
    let ticket = try await DesktopActions.prepareReplacement(
      text, replacing: previous.text, in: snapshot)
    interface.avoid(ticket.frame)
    interface.highlight(ticket.frame, message: nil)
    defer { interface.clearHighlight() }
    try await interface.review(
      "Replace the entire field in " + snapshot.app + "?",
      detail: previous.text.debugDescription + " → " + text.debugDescription, button: "Replace")
    try check()
    interface.clearHighlight()
    guard previous.matches(screen), identity.matches(try await current()) else {
      throw Failure("The previous edit is no longer current. No replacement was sent.")
    }
    let receipt = AgentReceipt(
      summary: "Replaced the field with " + String(text.prefix(200)).debugDescription + " in "
        + snapshot.app + ".", verified: true, editor: identity)
    try await Self.deliver(ticket) { [weak self] in self?.interface.sending(receipt.summary) }
    return receipt
  }

  func verifyWriting(_ source: WritingMaterial) async throws {
    guard !options.model.needsConsent, let pid, source.valid else {
      throw Failure("This text is no longer attached. Select it again.")
    }
    try ensureFrontmost(pid)
    let snapshot = try await WindowContext.observe(pid: pid)
    try ensureFrontmost(pid)
    try await DesktopActions.validateMaterial(source, in: snapshot)
    try ensureFrontmost(pid)
    view = snapshot
  }

  func insertWriting(_ text: String, using source: WritingMaterial) async throws -> AgentReceipt {
    let snapshot = try await current()
    guard !options.model.needsConsent, !options.guideOnly, source.matches(snapshot) else {
      throw Failure("The original editor changed. Select the text again.")
    }
    return try await attempt(
      AgentDecision(.type, text), on: AgentScreen(app: snapshot.app), in: snapshot,
      material: source)
  }

  private func attempt(
    _ step: AgentDecision, on screen: AgentScreen, in snapshot: WindowContext.Snapshot,
    material: WritingMaterial? = nil
  )
    async throws -> AgentReceipt
  {
    let app = snapshot.app
    var visualPoints = [CGPoint]()
    let ticket: DesktopActions.Ticket
    let question: String
    let detail: String
    let receipt: AgentReceipt
    let verb: String
    var review = true
    switch step.action {
    case .press:
      guard let control = screen.target(step.value), control.canPress else {
        throw Failure("The target is no longer actionable.")
      }
      interface.avoid(control.frame)
      if case .native(let index) = control.source, snapshot.controls.indices.contains(index) {
        let native = snapshot.controls[index]
        ticket = try await WindowContext.prepare(native, in: snapshot)
        review =
          refresh != nil || options.reviewNavigation
          || !(native.editable || ["AXDisclosureTriangle", "AXTab"].contains(native.role))
      } else {
        let p = CGPoint(x: control.frame.midX, y: control.frame.midY)
        visualPoints = [
          CGPoint(
            x: (p.x - snapshot.frame.minX) / snapshot.frame.width,
            y: (p.y - snapshot.frame.minY) / snapshot.frame.height)
        ]
        ticket = try await DirectInput.prepareClick(at: p, in: snapshot)
      }
      question = control.editable ? "Focus this field in \(app)?" : "Press this control in \(app)?"
      if !screen.groupForReview.isEmpty {
        review = true
        let proposed = screen.groupForReview.map(\.debugDescription).joined(separator: ", ")
        detail =
          control.label.debugDescription + "\n\nRemaining group · " + proposed
          + "\nThis approves only the highlighted control. Stop if any item is wrong."
      } else {
        detail = control.label
      }
      verb = control.editable ? "Focus" : "Press"
      receipt = AgentReceipt(
        summary:
          "\(control.editable ? "Focused" : "Pressed") \(control.label.debugDescription) in \(app)."
      )
    case .type:
      ticket = try await DesktopActions.prepareType(step.value, in: snapshot, material: material)
      verb = ticket.replacesSelection ? "Replace" : "Insert"
      question =
        ticket.replacesSelection
        ? "Replace selected text in \(app)?" : "Insert this text in \(app)?"
      detail = step.value
      receipt = AgentReceipt(
        summary: "Inserted \(String(step.value.prefix(200)).debugDescription) in \(app).",
        verified: true, editor: WindowContext.EditorIdentity(snapshot))
    case .keys:
      ticket = try await DirectInput.prepareKeys(step.value, in: snapshot)
      verb = "Send keys"
      question = "Send these keystrokes to \(app)?"
      detail = step.value
      receipt = AgentReceipt(summary: "Sent keys \(step.value.debugDescription) to \(app).")
    case .shortcut:
      let shortcut = step.value.lowercased()
      ticket = try await DirectInput.prepareShortcut(shortcut, in: snapshot)
      if let entry = screen.entryForReview {
        guard shortcut == "return", entry.matches(screen) else {
          throw Failure("The field changed.")
        }
        try await DesktopActions.verifyEntry(entry, in: snapshot)
        verb = "Press Return"
        question = "Press Return in “" + entry.field.name + "” in " + app + "?"
        detail = entry.text.debugDescription + "\nThis can submit the field."
      } else {
        verb = "Use shortcut"
        question = "Use this shortcut in \(app)?"
        detail = WorkspaceCommand.describe(shortcut)
      }
      // Even tab can replace a selection or indent a document.
      review = true
      receipt = AgentReceipt(summary: "Pressed \(shortcut) in \(app).")
    case .scroll:
      let down = step.value.lowercased() == "down"
      let direction = down ? "down" : "up"
      let center = CGRect(
        x: snapshot.frame.midX - 8, y: snapshot.frame.midY - 8, width: 16, height: 16)
      interface.avoid(center)
      ticket = try await DirectInput.prepareScroll(down: down, in: snapshot)
      verb = "Scroll"
      question = "Scroll in \(app)?"
      detail = direction
      review = options.reviewNavigation
      receipt = AgentReceipt(summary: "Sent a scroll \(direction) in \(app).")
    case .click, .drag:
      visualPoints = try step.normalizedPoints()
      let points = try visualPoints.map { try position($0, in: snapshot) }
      let start = points[0]
      interface.avoid(CGRect(x: start.x - 20, y: start.y - 20, width: 40, height: 40))
      if step.action == .drag {
        ticket = try await DirectInput.prepareDrag(from: start, to: points[1], in: snapshot)
        verb = "Drag"
        question = "Drag between these points in \(app)?"
      } else {
        ticket = try await DirectInput.prepareClick(at: start, in: snapshot)
        verb = "Click"
        question = "Click this spot in \(app)?"
      }
      detail = points.map { "(\(Int($0.x)), \(Int($0.y)))" }.joined(separator: " → ")
      receipt = AgentReceipt(summary: "Sent \(step.action.rawValue) at \(detail) in \(app).")
    default:
      throw Failure("Unsupported action.")
    }
    try check()
    interface.avoid(ticket.frame)
    if step.action == .drag {
      interface.showPath(
        from: try position(visualPoints[0], in: snapshot),
        to: try position(visualPoints[1], in: snapshot))
    } else {
      interface.highlight(ticket.frame, message: nil)
    }
    defer { interface.clearHighlight() }
    if review {
      if step.action == .type && !options.model.needsConsent { pendingDraft = ticket.draft }
      defer { pendingDraft = nil }
      try await interface.review(question, detail: detail, button: verb)
    } else {
      try await Task.sleep(for: options.speed.delay)
    }
    try check()
    interface.clearHighlight()
    if !visualPoints.isEmpty {
      guard let before = screen.image,
        let now = await stream.image(pid: snapshot.pid, frame: snapshot.frame, after: .now),
        visualPoints.allSatisfy({ WindowStream.matches(before, now, near: $0) })
      else { throw Failure("The image under the target changed. I stopped before clicking.") }
    }
    let fresh = try await current()
    if let entry = screen.entryForReview {
      guard entry.matches(screen) else {
        throw Failure("The entry expired. I stopped before pressing Return.")
      }
      try await DesktopActions.verifyEntry(entry, in: fresh)
    }
    try check()
    try await Self.deliver(ticket) { [weak self] in self?.interface.sending(receipt.summary) }
    return receipt
  }

  /// Even if a future ticket reports motion after its first event, it cannot
  /// turn a possible delivery into a fresh attempt.
  static func deliver(_ ticket: DesktopActions.Ticket, sending: @escaping @MainActor () -> Void)
    async throws
  {
    var dispatched = false
    ticket.onDispatch = {
      dispatched = true
      sending()
    }
    do {
      try await ticket.perform()
    } catch is WindowContext.Relayout where dispatched {
      throw Failure("Delivery is uncertain. Check the app before continuing.")
    }
  }

  private func open(_ name: String, from screen: AgentScreen) async throws -> AgentReceipt {
    let requested = try DesktopActions.appName(name)
    guard screen.app.localizedCaseInsensitiveCompare(requested) != .orderedSame else {
      throw Failure("\(requested) is already in front. Tell me what you’d like to change there.")
    }
    if options.requiresSwitchReview(requested, in: goal) {
      try await interface.review("Switch applications?", detail: requested, button: "Open")
    }
    if let pid { try ensureFrontmost(pid) }
    try check()
    stream.stop()
    interface.sending("Switch to \(requested).")
    let newPID = try await DesktopActions.open(requested)
    try ensureFrontmost(newPID)
    pid = newPID
    awaitingLaunch = true
    return AgentReceipt(summary: "Opened \(requested).", verified: true)
  }

  nonisolated static func namesApp(_ name: String, in goal: String) -> Bool {
    let escaped = NSRegularExpression.escapedPattern(for: name)
    return goal.range(
      of: "(?i)(?<![\\p{L}\\p{N}])" + escaped + "(?![\\p{L}\\p{N}])", options: .regularExpression)
      != nil
  }
}
