import AppKit

/// Opt-in test. No screenshots, clipboard access or events targeting other apps.
@main @MainActor struct DirectExercise {
  static func main() {
    guard AXIsProcessTrusted(), CGPreflightPostEventAccess() else {
      print("This test needs Accessibility access for the terminal.")
      exit(1)
    }
    let app = NSApplication.shared
    app.setActivationPolicy(.prohibited)
    Task { @MainActor in
      do {
        try await exercise()
        try await exerciseWriting()
        print(
          "Verified direct input, selection editing, unsent drafts and stale targets in the disposable app."
        )
        exit(0)
      } catch {
        print("Direct input check failed: \(error)")
        exit(1)
      }
    }
    app.run()
  }

  static func exercise() async throws {
    let child = Process()
    let pipe = Pipe()
    child.standardOutput = pipe
    child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
      .deletingLastPathComponent().appendingPathComponent("DirectFixture")
    try child.run()
    defer { if child.isRunning { child.terminate() } }
    let pid = child.processIdentifier
    func checkFocus() throws {
      guard child.isRunning, Accessibility.frontmostPID() == pid else {
        throw Failure("Test window lost focus.")
      }
    }
    func observe() async throws -> WindowContext.Snapshot {
      try checkFocus()
      let snapshot = try await WindowContext.observe(pid: pid)
      try checkFocus()
      guard snapshot.pid == pid, snapshot.title == "OpenSkyDive direct input test" else {
        throw Failure("Unexpected test window.")
      }
      return snapshot
    }
    func perform(_ ticket: DesktopActions.Ticket) async throws {
      try checkFocus()
      try await ticket.perform()
      try await Task.sleep(for: .milliseconds(120))
      try checkFocus()
    }
    for _ in 0..<50 where Accessibility.frontmostPID() != pid {
      try await Task.sleep(for: .milliseconds(80))
    }
    try await Task.sleep(for: .milliseconds(250))
    let first = try await observe()
    try await perform(DirectInput.prepareKeys("Az 10+2=12 ~#%&*()_/?", in: first))
    // Only mapped physical keys are safe. Keep the Unicode assertion by
    // inserting the accented character directly into the same fixture field.
    try await perform(DesktopActions.prepareType("é", in: observe()))
    try await perform(DirectInput.prepareShortcut("left", in: observe()))
    try await perform(DirectInput.prepareKeys("!", in: observe()))
    try await perform(DirectInput.prepareShortcut("command+n", in: observe()))

    let beforeClick = try await observe()
    guard let button = beforeClick.controls.first(where: { $0.label == "Check input" }) else {
      throw Failure("Test button unavailable.")
    }
    let stale = try await DirectInput.prepareKeys("stale", in: beforeClick)
    try checkFocus()
    let center = CGPoint(x: button.frame.midX, y: button.frame.midY)
    try await perform(DirectInput.prepareClick(at: center, in: beforeClick))
    try checkFocus()
    do {
      try await stale.perform()
      throw UnexpectedDelivery()
    } catch is Failure {}

    let canvas = try await observe()
    let y = canvas.frame.maxY - 65
    try await perform(
      DirectInput.prepareDrag(
        from: CGPoint(x: canvas.frame.minX + 70, y: y),
        to: CGPoint(x: canvas.frame.minX + 310, y: y), in: canvas))
    try await perform(DirectInput.prepareScroll(down: true, in: observe()))
    try await perform(DirectInput.prepareScroll(down: false, in: observe()))
    child.terminate()
    child.waitUntilExit()
    let output = pipe.fileHandleForReading.readDataToEndOfFile()
    guard output == Data("shortcut\nclick Az 10+2=12 ~#%&*()_/?!é\ndrag\ndown\nup\n".utf8) else {
      throw Failure(
        "The fixture did not receive the expected text, shortcuts, click, drag and scrolling.")
    }
  }

  /// Separate child so no earlier keyboard, drag or scroll event can affect the
  /// selection test. The fixture acknowledges exact states without echoing text.
  static func exerciseWriting() async throws {
    let child = Process()
    let commands = Pipe()
    let replies = Pipe()
    child.standardInput = commands
    child.standardOutput = replies
    child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
      .deletingLastPathComponent().appendingPathComponent("DirectFixture")
    child.arguments = ["--writing"]
    try child.run()
    defer { if child.isRunning { child.terminate() } }
    let pid = child.processIdentifier
    func checkFocus() throws {
      guard child.isRunning, Accessibility.frontmostPID() == pid else {
        throw Failure("Selection fixture lost focus.")
      }
    }
    func observe() async throws -> WindowContext.Snapshot {
      try checkFocus()
      let view = try await WindowContext.observe(pid: pid)
      try checkFocus()
      guard view.pid == pid, view.title == "OpenSkyDive selection test" else {
        throw Failure("Unexpected selection fixture window.")
      }
      return view
    }
    func fixture(_ command: String) async throws {
      try checkFocus()
      try commands.fileHandleForWriting.write(contentsOf: Data((command + "\n").utf8))
      let reader = replies.fileHandleForReading
      let result = await Task.detached { reader.availableData }.value
      guard result == Data("ok\n".utf8) else { throw Failure("Fixture mismatch at \(command).") }
      try checkFocus()
    }
    func stale(_ ticket: DesktopActions.Ticket, _ material: WritingMaterial) async throws {
      let view = try await observe()
      guard material.matches(view) else {
        throw Failure("The fixture changed more than its text or selection.")
      }
      do {
        try await DesktopActions.validateMaterial(material, in: view)
        throw UnexpectedValidation()
      } catch is Failure {}
      var dispatched = false
      ticket.onDispatch = { dispatched = true }
      try checkFocus()
      do {
        try await ticket.perform()
        throw UnexpectedDelivery()
      } catch is Failure {}
      guard !dispatched else { throw UnexpectedDelivery() }
      try checkFocus()
    }
    func attachment() async throws -> WritingMaterial {
      let material = try await DesktopActions.captureSelection(in: observe())
      guard material.valid, !material.draft, material.text.utf16.elementsEqual("café 🌱".utf16)
      else { throw Failure("Unexpected selected text.") }
      return material
    }
    func draft(_ material: WritingMaterial? = nil) async throws
      -> (DesktopActions.Ticket, WritingMaterial)
    {
      let ticket = try await DesktopActions.prepareType(
        "Unsent draft", in: observe(), material: material)
      guard let pending = ticket.draft, pending.draft, pending.text == "Unsent draft",
        ticket.replacesSelection == (material != nil),
        material == nil || pending.time == material?.time
      else { throw Failure("Expected a draft bound to the original insertion point.") }
      try await DesktopActions.validateMaterial(pending, in: observe())
      return (ticket, pending)
    }

    for _ in 0..<50 where Accessibility.frontmostPID() != pid {
      try await Task.sleep(for: .milliseconds(80))
    }
    try await Task.sleep(for: .milliseconds(250))
    try await fixture("begin")
    let unbound = try await DesktopActions.prepareType("Unused", in: observe())
    guard unbound.replacesSelection, unbound.draft == nil else {
      throw Failure("An unattached selection must not become a steerable draft.")
    }
    let (shifted, prior) = try await draft(attachment())
    try await fixture("shift")  // Same text and length, different range.
    try await stale(shifted, prior)
    try await fixture("restore")
    let (changed, pending) = try await draft(attachment())
    try await fixture("alter")  // Same position and UTF-16 length, different text.
    try await stale(changed, pending)
    try await fixture("reset")
    let (_, revision) = try await draft(attachment())
    let rewrite = try await DesktopActions.prepareType(
      "green\nleaf", in: observe(), material: revision)
    guard rewrite.replacesSelection else { throw Failure("Expected selection replacement.") }
    try checkFocus()
    try await rewrite.perform()

    try await fixture("caret")
    let (moved, caret) = try await draft()
    try await fixture("move")
    try await stale(moved, caret)
    try await fixture("end")
    let (_, proposal) = try await draft()
    let revised = try await DesktopActions.prepareType("Revised", in: observe(), material: proposal)
    try await fixture("pending")  // No text sent while previewing either draft.
    try await revised.perform()
    try await fixture("revised")
    let ordinary = try await DesktopActions.prepareType("!", in: observe())
    try checkFocus()
    try await ordinary.perform()
    try await fixture("finish")
  }

  private struct UnexpectedValidation: Error {}
  private struct UnexpectedDelivery: Error {}
}
