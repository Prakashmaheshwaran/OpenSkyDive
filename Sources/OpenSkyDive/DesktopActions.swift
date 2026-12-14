import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// One foreground app per step. Only the two prepare methods create approvals.
enum DesktopActions {
  @MainActor
  final class Ticket {
    let frame: CGRect
    private var action: (() async throws -> Void)?
    private let deadline: ContinuousClock.Instant

    init(
      frame: CGRect, lifetime: Duration = .seconds(30),
      action: @escaping () async throws -> Void
    ) {
      self.frame = frame
      self.action = action
      deadline = .now + lifetime
    }

    func perform() async throws {
      guard let action else { throw Failure("Already reviewed. Ask again.") }
      self.action = nil
      try Task.checkCancellation()
      guard ContinuousClock.now < deadline else { throw Failure("Approval expired. Ask again.") }
      try await action()
    }
  }

  static func appName(_ input: String) throws -> String {
    let name = input.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty, name.count <= 100, !name.hasPrefix("."),
      name.rangeOfCharacter(from: CharacterSet(charactersIn: "/:\\").union(.controlCharacters))
        == nil
    else { throw Failure("Use an installed app name, such as TextEdit.") }
    return name.lowercased() == "chrome" ? "Google Chrome" : name
  }

  static func resolve(_ name: String, candidates: [URL]) throws -> URL {
    let matches = Set(
      candidates.filter {
        $0.pathExtension.lowercased() == "app"
          && $0.deletingPathExtension().lastPathComponent.localizedCaseInsensitiveCompare(name)
            == .orderedSame
      }.map { $0.resolvingSymlinksInPath().standardizedFileURL })
    guard matches.count == 1, let url = matches.first else {
      throw Failure(
        matches.isEmpty
          ? "Couldn’t find \(name) in Applications." : "More than one app named \(name).")
    }
    return url
  }

  @MainActor
  static func open(_ name: String) async throws -> pid_t {
    try Task.checkCancellation()
    let requested = try appName(name)
    let fm = FileManager.default
    let directories = [
      "/Applications", "/Applications/Utilities", "/System/Applications",
      "/System/Applications/Utilities",
      fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path,
    ]
    var candidates = [URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app")]
    for path in directories {
      candidates +=
        (try? fm.contentsOfDirectory(
          at: URL(fileURLWithPath: path),
          includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
    }
    let url = try resolve(requested, candidates: candidates)
    guard let bundle = Bundle(url: url), let id = bundle.bundleIdentifier,
      id != Bundle.main.bundleIdentifier, bundle.executableURL != nil,
      bundle.object(forInfoDictionaryKey: "CFBundlePackageType") as? String == "APPL"
    else { throw Failure("Choose a different installed application.") }
    try Task.checkCancellation()
    let configuration = NSWorkspace.OpenConfiguration()
    configuration.activates = true
    let app = try await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
    guard app.bundleIdentifier == id,
      app.bundleURL?.resolvingSymlinksInPath().standardizedFileURL.path == url.path
    else { throw Failure("The launched app did not match the selected application.") }
    for _ in 0..<60 {
      try Task.checkCancellation()
      if app.isActive && app.isFinishedLaunching && !app.isTerminated {
        return app.processIdentifier
      }
      try await Task.sleep(for: .milliseconds(50))
    }
    throw Failure("Switch to \(requested) and try again.")
  }

  private static func foreground(_ pid: pid_t) async throws {
    try Task.checkCancellation()
    guard pid > 0, pid != getpid(), await Accessibility.frontmostPID() == pid else {
      throw Failure("The active app changed. Ask again.")
    }
    guard AXIsProcessTrusted() else {
      throw Failure("Allow OpenSkyDive in System Settings → Privacy & Security → Accessibility.")
    }
    try Task.checkCancellation()
  }

  private static func attribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
    var result: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, key as CFString, &result) == .success else {
      return nil
    }
    return result
  }

  private static func belongs(_ element: AXUIElement, to pid: pid_t, window: AXUIElement) -> Bool {
    var owner: pid_t = 0
    guard AXUIElementGetPid(element, &owner) == .success, owner == pid,
      AXUIElementSetMessagingTimeout(element, 0.15) == .success
    else { return false }
    return CFEqual(element, window)
      || attribute(element, kAXWindowAttribute).map { CFEqual($0, window) } == true
  }

  private static func hit(_ frame: CGRect, pid: pid_t, window: AXUIElement) throws -> AXUIElement {
    var target: AXUIElement?
    guard
      AXUIElementCopyElementAtPosition(
        AXUIElementCreateSystemWide(), Float(frame.midX),
        Float(frame.midY), &target) == .success, let target,
      belongs(target, to: pid, window: window)
    else { throw Failure("The target is covered. Bring the window forward.") }
    return target
  }

  private struct Target: Sendable {
    let frame: CGRect
    let caret: Int?
    nonisolated(unsafe) let window: AXUIElement
    nonisolated(unsafe) let element: AXUIElement
    func matches(_ other: Target) -> Bool {
      frame == other.frame && caret == other.caret && CFEqual(window, other.window)
        && CFEqual(element, other.element)
    }
  }

  private enum Request: Sendable {
    case click(String, (@MainActor @Sendable (CGRect) -> Void)?)
    case type(String)
  }

  static func validateText(_ value: String) throws {
    guard !value.isEmpty, value.utf16.count <= 4096,
      value.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil
    else { throw Failure("Use one line of text up to 4,096 characters.") }
  }

  private static func focused(_ pid: pid_t) throws -> AXUIElement {
    let app = AXUIElementCreateApplication(pid)
    guard AXUIElementSetMessagingTimeout(app, 0.15) == .success,
      let object = attribute(app, kAXFocusedUIElementAttribute),
      CFGetTypeID(object) == AXUIElementGetTypeID()
    else { throw Failure("Place the insertion point in a text field.") }
    return object as! AXUIElement
  }

  private static func inspect(_ request: Request, pid: pid_t) async throws -> Target {
    try await foreground(pid)
    let window = try Accessibility.window(for: pid)
    let element: AXUIElement
    let frame: CGRect
    var caret: Int?
    switch request {
    case .click(let label, let avoid):
      guard !label.isEmpty else { throw Failure("Name a button to click.") }
      let match = try Accessibility.inspect(
        label, pid: pid, display: CGDisplayBounds(CGMainDisplayID()),
        expectedWindow: window)
      guard case .found(let rect) = match else { throw Failure(match.summary) }
      frame = rect
      if let avoid {
        try Task.checkCancellation()
        await avoid(frame)
        try await foreground(pid)
      }
      element = try hit(frame, pid: pid, window: window)
      let fields = try Accessibility.read(element)
      let candidate = Accessibility.Candidate(
        title: fields[1] as? String,
        description: fields[2] as? String, subrole: fields[0] as? String, frame: frame)
      guard attribute(element, kAXRoleAttribute) as? String == kAXButtonRole,
        Accessibility.rect(fields[3], fields[4]) == frame, candidate.matches(label)
      else { throw Failure("The label must be on an uncovered button.") }
    case .type(let text):
      try validateText(text)
      element = try focused(pid)
      guard belongs(element, to: pid, window: window), !IsSecureEventInputEnabled(),
        let role = attribute(element, kAXRoleAttribute) as? String,
        role == kAXTextFieldRole || role == kAXTextAreaRole
      else { throw Failure("Focus an editable, non-password text field.") }
      let fields = try Accessibility.read(element)
      var writable = DarwinBoolean(false)
      guard fields[0] as? String != kAXSecureTextFieldSubrole,
        let rect = Accessibility.rect(fields[3], fields[4]), !rect.isEmpty,
        AXUIElementIsAttributeSettable(element, kAXSelectedTextAttribute as CFString, &writable)
          == .success,
        writable.boolValue
      else { throw Failure("This field doesn’t support direct text insertion.") }
      var range = CFRange()
      guard let selection = attribute(element, kAXSelectedTextRangeAttribute),
        CFGetTypeID(selection) == AXValueGetTypeID(),
        AXValueGetValue(selection as! AXValue, .cfRange, &range),
        range.location >= 0, range.length == 0
      else { throw Failure("Place the caret without selecting text, then try again.") }
      frame = rect
      caret = range.location
    }
    guard attribute(element, kAXEnabledAttribute) as? Bool == true,
      CFEqual(try Accessibility.window(for: pid), window)
    else { throw Failure("Control disabled or window changed.") }
    try await foreground(pid)
    return Target(frame: frame, caret: caret, window: window, element: element)
  }

  static func prepareClick(
    _ label: String, pid: pid_t, avoid: (@MainActor @Sendable (CGRect) -> Void)? = nil
  ) async throws -> Ticket {
    try await prepare(
      .click(label.trimmingCharacters(in: .whitespacesAndNewlines), avoid), pid: pid)
  }

  static func prepareType(_ text: String, pid: pid_t) async throws -> Ticket {
    try await prepare(.type(text), pid: pid)
  }

  private static func prepare(_ request: Request, pid: pid_t) async throws -> Ticket {
    let preview = try await inspect(request, pid: pid)
    return await Ticket(frame: preview.frame) {
      try await dispatch(request, pid: pid, preview: preview)
    }
  }

  private static func dispatch(_ request: Request, pid: pid_t, preview: Target) async throws {
    let fresh = try await inspect(request, pid: pid)
    guard fresh.matches(preview) else { throw Failure("Target changed. Ask again.") }
    try Task.checkCancellation()
    let result: AXError
    switch request {
    case .click:
      guard CFEqual(try hit(fresh.frame, pid: pid, window: fresh.window), fresh.element)
      else { throw Failure("Button moved.") }
      try Task.checkCancellation()
      result = AXUIElementPerformAction(fresh.element, kAXPressAction as CFString)
    case .type(let text):
      guard !IsSecureEventInputEnabled(), CFEqual(try focused(pid), fresh.element)
      else { throw Failure("Insertion point changed.") }
      try Task.checkCancellation()
      result = AXUIElementSetAttributeValue(
        fresh.element, kAXSelectedTextAttribute as CFString, text as CFString)
    }
    guard result == .success else {
      throw Failure("Couldn’t confirm delivery. Check the app before trying again.")
    }
  }

  static func scroll(down: Bool, pid: pid_t) async throws {
    try await foreground(pid)
    let window = try Accessibility.window(for: pid)
    let fields = try Accessibility.read(window)
    guard let frame = Accessibility.rect(fields[3], fields[4]), !frame.isEmpty,
      let event = CGEvent(
        scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
        wheel1: down ? -420 : 420, wheel2: 0, wheel3: 0)
    else { throw Failure("No window available to scroll.") }
    event.location = CGPoint(x: frame.midX, y: frame.midY)
    event.flags = []
    _ = try hit(frame, pid: pid, window: window)
    try await foreground(pid)
    guard CGPreflightPostEventAccess(), CFEqual(try Accessibility.window(for: pid), window)
    else { throw Failure("Window changed or input unavailable.") }
    try Task.checkCancellation()
    event.postToPid(pid)
  }

  @MainActor
  static func newDocument(pid: pid_t) async throws {
    try await foreground(pid)
    guard let app = NSRunningApplication(processIdentifier: pid),
      app.bundleIdentifier == "com.apple.TextEdit",
      app.bundleURL?.path == "/System/Applications/TextEdit.app",
      CGPreflightPostEventAccess(),
      let down = CGEvent(keyboardEventSource: nil, virtualKey: 45, keyDown: true),
      let up = CGEvent(keyboardEventSource: nil, virtualKey: 45, keyDown: false)
    else { throw Failure("New document requires TextEdit in front.") }
    let previous = try? Accessibility.window(for: pid)
    down.flags = .maskCommand
    up.flags = .maskCommand
    try Task.checkCancellation()
    down.postToPid(pid)
    up.postToPid(pid)
    // Never type into the old document if the app ignored the shortcut.
    for _ in 0..<25 {
      try await Task.sleep(for: .milliseconds(80))
      try await foreground(pid)
      if let window = try? Accessibility.window(for: pid),
        previous.map({ !CFEqual(window, $0) }) ?? true,
        let editor = try? focused(pid), belongs(editor, to: pid, window: window),
        attribute(editor, kAXRoleAttribute) as? String == kAXTextAreaRole
      {
        return
      }
    }
    throw Failure("Couldn’t verify a new TextEdit document. Stopped.")
  }
}
