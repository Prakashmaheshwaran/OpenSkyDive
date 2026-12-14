import AppKit

/// Opt-in test. Only approve the two known requests while our own child is in front.
@main struct Exercise {
  @MainActor static func main() {
    guard AXIsProcessTrusted() else {
      print("This test needs Accessibility access for the terminal.")
      exit(1)
    }
    Task { @MainActor in
      do {
        try await exercise()
        print("Verified cancellation, text insertion and button activation in a disposable window.")
        exit(0)
      } catch {
        print("Live check failed: \(error)")
        exit(1)
      }
    }
    AssistantShell.run()
  }

  @MainActor static func exercise() async throws {
    let child = Process()
    let pipe = Pipe()
    child.standardOutput = pipe
    child.executableURL = URL(fileURLWithPath: ".build/LiveFixture")
    try child.run()
    defer { if child.isRunning { child.terminate() } }
    let pid = child.processIdentifier
    let shell = AssistantShell.shared
    let model = shell.model
    func checkFocus() throws {
      guard child.isRunning, Accessibility.frontmostPID() == pid else {
        model.stop()
        throw Failure("Test window lost focus.")
      }
    }

    try await Task.sleep(for: .seconds(1))
    try checkFocus()
    shell.show()
    try await Task.sleep(for: .milliseconds(250))
    try checkFocus()
    model.command = "Click Increment"
    model.submit()
    for _ in 0..<50 where model.busy && model.approval == nil {
      try await Task.sleep(for: .milliseconds(50))
    }
    guard model.approval == "Increment" else { throw Failure(model.status) }
    model.stop()
    guard !model.busy, model.approval == nil else { throw Failure("Cancellation failed.") }
    try checkFocus()
    shell.show()
    try await Task.sleep(for: .milliseconds(250))
    try checkFocus()
    model.command = "Type “Hello from OpenSkyDive” then click Increment"
    model.submit()
    var pending = ["Hello from OpenSkyDive", "Increment"]
    for _ in 0..<160 where model.busy {
      try await Task.sleep(for: .milliseconds(50))
      if let label = model.approval {
        try checkFocus()
        guard pending.first == label else { throw Failure("Unexpected approval.") }
        pending.removeFirst()
        model.resolve(true)
      }
    }
    guard !model.busy, !model.failed, pending.isEmpty else { throw Failure(model.status) }
    try await Task.sleep(for: .milliseconds(250))
    child.terminate()
    child.waitUntilExit()
    guard pipe.fileHandleForReading.readDataToEndOfFile() == Data("OK".utf8) else {
      throw Failure("Test window did not receive the expected actions.")
    }
  }
}
