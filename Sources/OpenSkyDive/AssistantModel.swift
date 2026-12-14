import AppKit
import Combine

@MainActor
final class AssistantModel: ObservableObject {
  @Published var command = ""
  @Published var status = ""
  @Published private(set) var busy = false
  @Published private(set) var progress = ""
  @Published private(set) var approval: String?
  @Published private(set) var needsAccess = false
  @Published private(set) var failed = false
  let voice: Voice
  private var job: Task<Void, Never>?
  private var revision = 0
  private var pending: CheckedContinuation<Void, Error>?
  private var expiry: Task<Void, Never>?
  private var speech: AnyCancellable?
  private let marker = TargetMarker()

  init(voice: Voice = Voice()) {
    self.voice = voice
    voice.onCommand = { [weak self] text in
      self?.command = text
      self?.submit()
    }
    speech = voice.$transcript.sink { [weak self] text in
      if let self, self.voice.active { self.command = text }
    }
  }

  func clearFeedback() {
    status = ""
    failed = false
    needsAccess = false
  }

  func toggleVoice() {
    if busy { stop() }
    if voice.active {
      voice.finish()
    } else {
      status = ""
      failed = false
      needsAccess = false
      command = ""
      voice.start()
    }
  }

  func stop() {
    if voice.active { voice.cancel() }
    guard busy else {
      marker.hide()
      return
    }
    revision += 1
    job?.cancel()
    resolve(false)
    finish("Stopped")
  }

  func resolve(_ approved: Bool) {
    guard let continuation = pending else { return }
    pending = nil
    approval = nil
    expiry?.cancel()
    expiry = nil
    if approved {
      continuation.resume()
    } else {
      continuation.resume(throwing: CancellationError())
    }
  }

  private func review(_ label: String) async throws {
    try Task.checkCancellation()
    try await withCheckedThrowingContinuation { continuation in
      pending = continuation
      approval = label
      expiry = Task { [weak self] in
        do { try await Task.sleep(for: .seconds(20)) } catch { return }
        self?.resolve(false)
      }
    }
    try Task.checkCancellation()
  }

  private func finish(_ message: String) {
    marker.hide()
    busy = false
    progress = ""
    job = nil
    status = message
    AssistantShell.shared.endWork()
  }

  func submit() {
    if voice.active {
      voice.finish()
      return
    }
    let request = command.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !request.isEmpty, !busy else { return }
    failed = false
    needsAccess = false
    busy = true
    status = "Understanding your request…"
    revision += 1
    let current = revision
    let pid = AssistantShell.shared.beginWork()
    job = Task {
      do {
        let steps = try await TaskPlanner.plan(request)
        try Task.checkCancellation()
        guard !steps.isEmpty else { throw Failure("Try “Open Calculator”.") }
        var target = pid
        var message = ""
        for (index, step) in steps.enumerated() {
          try Task.checkCancellation()
          self.progress = steps.count > 1 ? "\(index+1) of \(steps.count)" : ""
          self.status = step.summary
          if case .open(let name) = step {
            target = try await DesktopActions.open(name)
            message = "Opened \(name)"
          } else {
            guard let target, target != getpid() else {
              throw Failure("Switch to the app you want to control, then press ⌥ Space.")
            }
            guard AXIsProcessTrusted() else {
              self.needsAccess = true
              throw Failure("Allow OpenSkyDive in Accessibility, then try again.")
            }
            message = try await self.execute(step, pid: target)
          }
          try Task.checkCancellation()
          if index + 1 < steps.count { try await Task.sleep(for: .milliseconds(520)) }
        }
        guard revision == current else { return }
        command = ""
        finish(message)
      } catch {
        guard revision == current else { return }
        failed = !(error is CancellationError)
        finish(failed ? error.localizedDescription : "Cancelled")
      }
    }
  }

  private func execute(_ step: TaskPlanner.Step, pid: pid_t) async throws -> String {
    let app = NSRunningApplication(processIdentifier: pid)?.localizedName ?? "app"
    guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else {
      throw Failure("The active app changed. Stopped before the next step.")
    }
    switch step {
    case .click(let label), .type(let label):
      let ticket: DesktopActions.Ticket
      let verb: String
      if case .click = step {
        ticket = try await DesktopActions.prepareClick(
          label, pid: pid, avoid: { AssistantShell.shared.avoid($0) })
        verb = "Click"
      } else {
        ticket = try await DesktopActions.prepareType(label, pid: pid)
        verb = "Type"
      }
      try Task.checkCancellation()
      AssistantShell.shared.avoid(ticket.frame)
      marker.show(ticket.frame)
      status = "\(verb) in \(app)?"
      try await review(label)
      marker.hide()
      status = "Checking the target…"
      try await ticket.perform()
      return verb == "Click" ? "Pressed “\(label)” in \(app)" : "Inserted text in \(app)"
    case .newDocument:
      try await DesktopActions.newDocument(pid: pid)
      return "Created a new document in \(app)"
    case .scrollDown, .scrollUp:
      try await DesktopActions.scroll(down: step == .scrollDown, pid: pid)
      return "Scrolled in \(app)"
    case .find(let label):
      let detection = try await Accessibility.find(label)
      try Task.checkCancellation()
      guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else {
        throw Failure("The active app changed.")
      }
      guard case .found(let rect) = detection else { throw Failure(detection.summary) }
      AssistantShell.shared.avoid(rect)
      marker.show(rect)
      status = "Found “\(label)” in \(app)"
      try await Task.sleep(for: .seconds(2))
      marker.hide()
      return status
    case .open: throw Failure("Unexpected app switch.")
    }
  }
}

/// Draw around the AX element without taking focus or intercepting mouse events.
@MainActor
private final class TargetMarker {
  private var panel: NSPanel?
  func hide() {
    panel?.orderOut(nil)
    panel = nil
  }
  func show(_ box: CGRect) {
    hide()
    guard let screen = NSScreen.screens.first, !box.isEmpty else { return }
    let rect = CGRect(
      x: box.minX, y: screen.frame.maxY - box.maxY,
      width: box.width, height: box.height
    ).insetBy(dx: -5, dy: -5)
    let panel = NSPanel(
      contentRect: rect, styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered, defer: false)
    panel.backgroundColor = .clear
    panel.isOpaque = false
    panel.ignoresMouseEvents = true
    panel.hidesOnDeactivate = false
    panel.hasShadow = false
    panel.level = .floating
    panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
    panel.contentView?.wantsLayer = true
    panel.contentView?.layer?.cornerRadius = 10
    panel.contentView?.layer?.borderWidth = 3
    panel.contentView?.layer?.borderColor = NSColor.systemMint.cgColor
    // Point at the control without taking the user's physical mouse away.
    if let layer = panel.contentView?.layer {
      let pulse = CABasicAnimation(keyPath: "opacity")
      pulse.fromValue = 0.4
      pulse.toValue = 1
      pulse.duration = 0.55
      pulse.autoreverses = true
      pulse.repeatCount = .infinity
      if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
        layer.add(pulse, forKey: "target")
      }
    }
    panel.orderFrontRegardless()
    self.panel = panel
  }
}
