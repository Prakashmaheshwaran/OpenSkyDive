import AppKit
import ApplicationServices

/// Explicit opt-in. The same executable runs as either an observer or a
/// disposable one-window child. No input events, clipboard, or saved images.
@main @MainActor enum WatchExercise {
  private static let title = "OpenSkyDive watch fixture"
  private static let caption = "Drawing board"
  private static let question = "What color was the square I just removed? Give only its color."

  private final class Board: NSView {
    var square: NSColor? = .red
    override func draw(_ dirtyRect: NSRect) {
      NSColor.white.setFill()
      bounds.fill()
      NSColor.systemGreen.setFill()
      NSBezierPath(ovalIn: CGRect(x: 42, y: 130, width: 120, height: 120)).fill()
      if let square {
        square.setFill()
        CGRect(x: 215, y: 100, width: 170, height: 170).fill()
      }
    }
  }

  @MainActor private final class Fixture: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let window = NSWindow(
      contentRect: CGRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled],
      backing: .buffered, defer: false)

    func applicationDidFinishLaunching(_ notification: Notification) {
      let board = Board(frame: CGRect(x: 0, y: 0, width: 600, height: 400))
      let label = NSTextField(labelWithString: caption)
      label.font = .systemFont(ofSize: 24, weight: .medium)
      label.textColor = .black
      label.frame = CGRect(x: 25, y: 340, width: 400, height: 38)
      board.addSubview(label)
      window.contentView = board
      window.title = title
      window.delegate = self
      window.center()
      window.makeKeyAndOrderFront(nil)
      if #available(macOS 14.0, *) {
        NSApp.activate()
      } else {
        NSApp.activate(ignoringOtherApps: true)
      }
      DispatchQueue.main.asyncAfter(deadline: .now() + 150) { NSApp.terminate(nil) }
      Task { @MainActor in
        do {
          for try await command in FileHandle.standardInput.bytes.lines {
            try await Task.sleep(for: .milliseconds(180))
            guard NSApp.isActive, window.isKeyWindow else { break }
            switch command {
            case "clear": board.square = nil
            case "blue": board.square = .blue
            case "caption": label.stringValue = "Finished board"
            default: NSApp.terminate(nil)
            }
            board.needsDisplay = true
          }
        } catch {}
        NSApp.terminate(nil)
      }
    }

    func windowDidResignKey(_ notification: Notification) { NSApp.terminate(nil) }
  }

  private enum Patch {
    case red, blue, blank

    // Grade the real stream independently of the model. The middle pixel
    // lies inside the square at any display scale, away from the title bar.
    init?(_ image: CGImage) {
      guard let space = CGColorSpace(name: CGColorSpace.sRGB),
        let ctx = CGContext(
          data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: space,
          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
        let pixel = ctx.data?.assumingMemoryBound(to: UInt8.self)
      else { return nil }
      defer { withExtendedLifetime(ctx) {} }
      ctx.draw(
        image,
        in: CGRect(
          x: -image.width / 2, y: -image.height / 2, width: image.width, height: image.height))
      if pixel[0] > 200 && pixel[1] < 65 && pixel[2] < 65 {
        self = .red
      } else if pixel[2] > 200 && pixel[0] < 65 && pixel[1] < 65 {
        self = .blue
      } else if pixel[0] > 235 && pixel[1] > 235 && pixel[2] > 235 {
        self = .blank
      } else {
        return nil
      }
    }
  }

  /// Supply only the child process to the panel. Never call the general
  /// frontmost-app sampler or let a planner proposal reach a dispatcher.
  @MainActor private final class Host: AssistantPlatform, AgentEnvironment, AgentPlanning {
    let child: Process
    let anchor: WindowContext.Snapshot
    let planner: any AgentPlanning
    let choice: PlannerChoice
    var captureEnabled = true
    var sample: Patch?
    var expected: Patch = .red
    var problem: Error?
    var session: DesktopSession?
    var answered = false
    var activePID: pid_t? { child.processIdentifier }
    var appleReady: Bool { choice == .apple && OnDeviceModel.vision }
    var localReady: Bool { choice == .local && LocalRuntime.shared.ready }
    var voicePanelVisible: Bool { true }
    var permissions: (access: Bool, capture: Bool) {
      (AXIsProcessTrusted(), captureEnabled && CGPreflightScreenCaptureAccess())
    }

    init(_ child: Process, _ anchor: WindowContext.Snapshot, _ choice: PlannerChoice) {
      self.child = child
      self.anchor = anchor
      self.choice = choice
      planner = AgentOptions(model: choice).planner
    }

    func check() throws {
      try Task.checkCancellation()
      guard child.isRunning, child.processIdentifier == anchor.pid, anchor.pid > 0,
        Accessibility.frontmostPID() == anchor.pid, permissions.access, permissions.capture
      else { throw Failure("Lost the fixture or a required permission.") }
      if let problem { throw problem }
    }

    func inspect() async throws -> WindowContext.Snapshot {
      try check()
      let view = try await WindowContext.observe(pid: anchor.pid)
      guard view.hasSameWindow(as: anchor), view.frame == anchor.frame, view.title == title,
        !view.hasSecureInput, !view.containsSecureFields, !view.truncated, !view.limited,
        !view.controls.contains(where: { $0.editable }), await WindowContext.isCurrent(view)
      else { throw Failure("The original fixture window is no longer available.") }
      try check()
      return view
    }

    func sampleWindow(images: WindowStream?) async -> AgentScreen? {
      do {
        let view = try await inspect()
        guard let images else { return DesktopSession.describe(view, image: nil, labels: nil) }
        guard view.controls.contains(where: { $0.label == caption }),
          let image = await images.image(pid: view.pid, frame: view.frame, after: .now),
          let patch = Patch(image), let labels = await WindowStream.text(in: image),
          !labels.contains(where: { WindowContext.isSensitive($0.text) }),
          labels.map(\.text).joined().lowercased().filter(\.isLetter).contains("drawingboard"),
          await WindowContext.isCurrent(view)
        else { throw Failure("Missing fixture pixels, AX caption or OCR confirmation.") }
        try check()
        sample = patch
        return DesktopSession.describe(view, image: image, labels: labels)
      } catch {
        images?.stop()
        if !Task.isCancelled { problem = error }
        return nil
      }
    }

    func beginTask(_ request: String, options: AgentOptions, interface: any AgentInterface)
      -> AgentLoop
    {
      session = DesktopSession(
        pid: anchor.pid, goal: request, options: options, interface: interface)
      return AgentLoop(planner: self, desktop: self)
    }

    func interpret(_ goal: String) async throws -> AgentIntent? {
      try check()
      guard goal == question, let intent = try await planner.interpret(goal), intent.mode == .answer
      else { throw Failure("The question was not interpreted as read-only.") }
      return intent
    }

    func observe(after: ContinuousClock.Instant?) async throws -> AgentScreen {
      _ = try await inspect()
      guard let session, after == nil else { throw Failure("Unexpected follow-up.") }
      let screen = try await session.observe(after: nil)
      guard screen.window == WindowContext.WindowIdentity(anchor), screen.title == title,
        screen.frame == anchor.frame, let image = screen.image, Patch(image) == .blank
      else { throw Failure("The task did not read the final board.") }
      _ = try await inspect()
      return screen
    }

    func next(_ input: AgentRequest) async throws -> AgentDecision {
      try check()
      guard !answered, input.timeline.changes(endingAt: input.screen) == nil,
        VisualQuestion(input) != nil, let history = input.visualTimeline.ending(at: input.screen),
        let first = history.frames.first, Patch(first) == expected,
        let last = history.frames.last, Patch(last) == .blank
      else { throw Failure("Expected a visual comparison with unchanged AX labels.") }
      let proposal = try await planner.next(input)
      _ = try await inspect()
      guard proposal.action == .answer else { throw Failure("Rejected a non-answer.") }
      answered = true
      return proposal
    }

    func perform(_ step: AgentDecision, on screen: AgentScreen) async throws -> AgentReceipt {
      throw Failure("Desktop actions are forbidden in this exercise.")
    }
    func show(_ step: AgentDecision, on screen: AgentScreen) async throws -> String {
      throw Failure("Unexpected highlight.")
    }
    func stop() {
      session?.stop()
      session = nil
    }
    func status(_ message: String, step: Int) {}
    func preference(_ key: String) -> Any? { key == "model" ? choice.rawValue : nil }
    func save(_ preferences: [String: Any]) {}
    func voiceActivityChanged(_ active: Bool) {}
    func followClick(
      in globalFrame: CGRect, window: GuideWindow, action: @escaping @MainActor () -> Void
    ) -> Bool { false }
    func cancelFollowClick() {}
    func resetPointer() {}
    func endWork() { stop() }
    func show() {}

    func wait(seconds: Int = 8, until done: () -> Bool) async throws {
      let end = ContinuousClock.now + .seconds(seconds)
      while !done() {
        try check()
        guard ContinuousClock.now < end else { throw Failure("Timed out waiting for the fixture.") }
        try await Task.sleep(for: .milliseconds(50))
      }
      try check()
    }
  }

  static func main() {
    let flags = CommandLine.arguments.dropFirst()
    guard flags.contains("--run-fixture") else {
      print("Usage: WatchExercise --run-fixture [--managed]")
      exit(2)
    }
    if flags.elementsEqual(["--run-fixture", "--board"]) {
      let app = NSApplication.shared
      app.setActivationPolicy(.regular)
      let fixture = Fixture()
      app.delegate = fixture
      withExtendedLifetime(fixture) { app.run() }
      return
    }
    guard flags.allSatisfy({ ["--run-fixture", "--managed"].contains($0) }) else { exit(2) }
    guard AXIsProcessTrusted(), CGPreflightScreenCaptureAccess() else {
      print("Accessibility and Screen Recording are required.")
      exit(1)
    }
    let app = NSApplication.shared
    app.setActivationPolicy(.prohibited)
    Task { @MainActor in
      let managed = flags.contains("--managed")
      do {
        if managed {
          _ = try await LocalRuntime.shared.start()
        } else if !OnDeviceModel.vision {
          throw Failure("Apple Intelligence vision is unavailable.")
        }
        try await run(managed ? .local : .apple)
        if managed { LocalRuntime.shared.stop() }
        print("PASS 2/2 visual answers, AX transition and simulated permission loss.")
        exit(0)
      } catch {
        if managed { LocalRuntime.shared.stop() }
        print("FAIL \(error)")
        exit(1)
      }
    }
    app.run()
  }

  private static func run(_ choice: PlannerChoice) async throws {
    let child = Process()
    let commands = Pipe()
    child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
    child.arguments = ["--run-fixture", "--board"]
    child.standardInput = commands
    try child.run()
    defer { if child.isRunning { child.terminate() } }
    let pid = child.processIdentifier
    let deadline = ContinuousClock.now + .seconds(6)
    while child.isRunning, Accessibility.frontmostPID() != pid, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(60))
    }
    guard child.isRunning, pid > 0, Accessibility.frontmostPID() == pid else {
      throw Failure("The child did not become active.")
    }
    try await Task.sleep(for: .milliseconds(300))
    let anchor = try await WindowContext.observe(pid: pid)
    guard anchor.pid == pid, anchor.title == title, WindowContext.WindowIdentity(anchor) != nil,
      anchor.controls.contains(where: { $0.label == caption })
    else { throw Failure("Unexpected fixture window.") }
    let host = Host(child, anchor, choice)
    func send(_ command: String) throws {
      try host.check()
      try commands.fileHandleForWriting.write(contentsOf: Data((command + "\n").utf8))
    }
    for expected in [Patch.red, .blue] {
      if expected == .blue {
        try send("blue")
        try await Task.sleep(for: .milliseconds(450))
      }
      let panel = AssistantModel(platform: host)
      defer { panel.stop() }
      host.sample = nil
      host.answered = false
      host.expected = expected
      panel.watchForNextQuestion()
      panel.toggleImageWatch()
      try await host.wait { panel.visualSampleAvailable && host.sample == expected }
      if expected == .red {
        // Simulate revocation at the platform boundary. Never change OS permissions.
        host.captureEnabled = false
        panel.refreshPermissions()
        guard !panel.visualSampleAvailable, !panel.watchingImages, !panel.watchingWindow else {
          throw Failure("Capture permission loss did not clear the watch.")
        }
        host.captureEnabled = true
        host.sample = nil
        panel.refreshPermissions()
        panel.watchForNextQuestion()
        panel.toggleImageWatch()
        try await host.wait { panel.visualSampleAvailable && host.sample == expected }
      }
      try send("clear")
      try await host.wait { host.sample == .blank }
      panel.command = question
      panel.submit()
      try await host.wait(seconds: 45) { !panel.busy }
      let words = panel.status.lowercased().split { !$0.isLetter && !$0.isNumber }
      print("Expected \(expected) · \(panel.status)")
      guard !panel.failed, !panel.watchingWindow, !panel.visualSampleAvailable, host.answered,
        words == [expected == .red ? "red" : "blue"]
      else { throw Failure("Incorrect or unverified answer.") }
    }
    var labels = WindowTimeline()
    labels.observe(DesktopSession.describe(try await host.inspect(), image: nil, labels: nil))
    try send("caption")
    let timeout = ContinuousClock.now + .seconds(4)
    repeat {
      try await Task.sleep(for: .milliseconds(100))
      let end = DesktopSession.describe(try await host.inspect(), image: nil, labels: nil)
      if let change = labels.changes(endingAt: end), change.contains("Finished board"),
        change.contains(caption)
      {
        return
      }
    } while ContinuousClock.now < timeout
    throw Failure("The native caption change was not observed.")
  }
}
