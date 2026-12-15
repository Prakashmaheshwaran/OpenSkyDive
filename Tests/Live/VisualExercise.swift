import AppKit
import ApplicationServices

/// Opt-in. Only the disposable child is observed or edited. No global events or saved images.
@main @MainActor struct VisualExercise {
  static func main() {
    guard AXIsProcessTrusted(), CGPreflightScreenCaptureAccess() else {
      print("SKIPPED visual check. The test needs Accessibility and Screen Recording.")
      return
    }
    let app = NSApplication.shared
    app.setActivationPolicy(.prohibited)
    Task { @MainActor in
      do {
        try await exercise()
        print("Verified single-window capture, local OCR and a fresh frame after a fixture edit.")
        exit(0)
      } catch {
        print("Visual check failed. \(error)")
        exit(1)
      }
    }
    app.run()
  }

  private static func exercise() async throws {
    let child = Process()
    child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
      .deletingLastPathComponent().appendingPathComponent("DirectFixture")
    child.standardOutput = FileHandle.nullDevice
    try child.run()
    defer { if child.isRunning { child.terminate() } }
    let pid = child.processIdentifier
    func checkFocus() throws {
      guard child.isRunning, pid > 0, Accessibility.frontmostPID() == pid else {
        throw Failure("The test window lost focus.")
      }
    }
    let deadline = ContinuousClock.now + .seconds(5)
    while child.isRunning, Accessibility.frontmostPID() != pid, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(60))
    }
    try await Task.sleep(for: .milliseconds(250))
    try checkFocus()
    let snapshot = try await WindowContext.observe(pid: pid)
    guard snapshot.pid == pid, snapshot.title == "OpenSkyDive direct input test",
      !snapshot.hasSecureInput, snapshot.controls.contains(where: { $0.label == "Check input" })
    else { throw Failure("Unexpected fixture window.") }

    let stream = WindowStream()
    defer { stream.stop() }
    func capture(after: ContinuousClock.Instant? = nil) async throws -> CGImage {
      try checkFocus()
      guard await WindowContext.isCurrent(snapshot) else { throw Failure("Test window changed.") }
      try checkFocus()
      guard let image = await stream.image(pid: pid, frame: snapshot.frame, after: after),
        max(image.width, image.height) <= 1280, await WindowContext.isCurrent(snapshot)
      else { throw Failure("Couldn’t capture the fixture window.") }
      try checkFocus()
      return image
    }

    let before = try await capture()
    // The existing AX text ticket is bound to the exact window, field, PID and selection.
    let edit = try await DesktopActions.prepareType("Visual test update", in: snapshot)
    guard !edit.replacesSelection else { throw Failure("Unexpected selection in the fixture.") }
    try checkFocus()
    try await edit.perform()
    let after = try await capture(after: .now)
    let field = CGPoint(
      x: (edit.frame.minX + 70 - snapshot.frame.minX) / snapshot.frame.width,
      y: (edit.frame.midY - snapshot.frame.minY) / snapshot.frame.height)
    guard before.width == after.width, before.height == after.height,
      !WindowStream.matches(before, after, near: field)
    else { throw Failure("The edited field didn’t change in the next observation.") }

    guard let labels = await WindowStream.text(in: after) else {
      throw Failure("OCR could not inspect the test image.")
    }
    let text = labels.map(\.text).joined().lowercased().filter(\.isLetter)
    guard ["checkinput", "directinputtest", "visualtestupdate"].contains(where: text.contains)
    else { throw Failure("OCR didn’t recognize the fixture’s visible text.") }
    try checkFocus()
  }
}
