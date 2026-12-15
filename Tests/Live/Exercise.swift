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
        try await exerciseReplacement()
        try await exercise()
        print(
          "Verified cancellation, insertion, replacement, stale edits and button activation in disposable windows."
        )
        exit(0)
      } catch {
        print("Live check failed: \(error)")
        exit(1)
      }
    }
    AssistantShell.run()
  }

  // Give the direct ticket checks their own copy of the fixture. Never look
  // up a replacement editor if the original child or its field loses focus.
  @MainActor private static func exerciseReplacement() async throws {
    let child = Process()
    child.executableURL = URL(fileURLWithPath: ".build/LiveFixture")
    try child.run()
    defer {
      if child.isRunning { child.terminate() }
      child.waitUntilExit()
    }
    let pid = child.processIdentifier
    func checkFocus() throws {
      guard child.isRunning, Accessibility.frontmostPID() == pid else {
        throw Failure("Replacement fixture lost focus.")
      }
    }
    for _ in 0..<50 where Accessibility.frontmostPID() != pid {
      try await Task.sleep(for: .milliseconds(80))
    }
    try await Task.sleep(for: .milliseconds(250))
    try checkFocus()
    let view = try await WindowContext.observe(pid: pid)
    let app = AXUIElementCreateApplication(pid)
    guard view.title == "OpenSkyDive isolated action test",
      let field = try WindowContext.related(app, kAXFocusedUIElementAttribute),
      view.matchesFocus(field), try WindowContext.fields(field).role == kAXTextFieldRole
    else { throw Failure("Unexpected replacement fixture.") }
    try WindowContext.bound(field, pid: pid)
    func checkValue(_ expected: String) throws {
      try checkFocus()
      guard view.matchesFocus(try WindowContext.related(app, kAXFocusedUIElementAttribute)),
        try WindowContext.attribute(field, kAXValueAttribute) as? String == expected
      else { throw Failure("Unexpected fixture field or contents.") }
    }
    func setCaret(_ location: Int) throws {
      try checkFocus()
      var selection = CFRange(location: location, length: 0)
      guard view.matchesFocus(try WindowContext.related(app, kAXFocusedUIElementAttribute)),
        let value = AXValueCreate(.cfRange, &selection),
        AXUIElementSetAttributeValue(field, kAXSelectedTextRangeAttribute as CFString, value)
          == .success,
        let raw = try WindowContext.attribute(field, kAXSelectedTextRangeAttribute),
        CFGetTypeID(raw) == AXValueGetTypeID(),
        AXValueGetValue(raw as! AXValue, .cfRange, &selection),
        selection.location == location, selection.length == 0
      else { throw Failure("Cannot set the test caret.") }
    }
    func expectRejected(_ ticket: DesktopActions.Ticket, keeping value: String) async throws {
      var dispatched = false
      ticket.onDispatch = { dispatched = true }
      try checkValue(value)
      do {
        try await ticket.perform()
      } catch is Failure {
        guard !dispatched else { throw Failure("Stale edit reached dispatch.") }
        try checkValue(value)
        return
      }
      throw Failure("Stale replacement was accepted.")
    }

    try checkValue("")
    let seed = try await DesktopActions.prepareType("Dawn", in: view)
    try checkFocus()
    try await seed.perform()
    try checkValue("Dawn")
    let moved = try await DesktopActions.prepareReplacement("Noon", replacing: "Dawn", in: view)
    try setCaret(1)
    try await expectRejected(moved, keeping: "Dawn")
    try setCaret(4)

    let stale = try await DesktopActions.prepareReplacement("Noon", replacing: "Dawn", in: view)
    let approved = try await DesktopActions.prepareReplacement("Dusk", replacing: "Dawn", in: view)
    var sends = 0
    approved.onDispatch = { sends += 1 }
    try checkValue("Dawn")
    try await approved.perform()
    guard sends == 1 else { throw Failure("Replacement dispatch count was incorrect.") }
    try checkValue("Dusk")
    // Same length and caret as the approved preview. Only the value differs.
    try setCaret(4)
    try await expectRejected(stale, keeping: "Dusk")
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
    model.options = AgentOptions(vision: true, strictReview: true)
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
    for _ in 0..<300 where model.busy && model.approval == nil {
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
    for _ in 0..<800 where model.busy {
      try await Task.sleep(for: .milliseconds(50))
      if let label = model.approval {
        try checkFocus()
        guard pending.first == label else {
          throw Failure("Unexpected approval for \(model.status) \(label)")
        }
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
