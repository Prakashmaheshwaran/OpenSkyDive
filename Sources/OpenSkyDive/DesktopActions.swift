import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// Local context only. A revised draft retains the original selection and
/// deadline, never a ticket, approval, or access to the rest of the document.
struct WritingMaterial: Sendable {
  let text: String
  let draft: Bool
  let app: String
  let time: ContinuousClock.Instant
  fileprivate let anchor: WindowContext.WritingAnchor?
  fileprivate let range: NSRange
  fileprivate let original: String?

  var valid: Bool {
    let age = time.duration(to: .now)
    return age >= .zero && age < .seconds(120) && Self.accepts(text, draft: draft)
  }

  func matches(_ view: WindowContext.Snapshot) -> Bool {
    valid && app == view.app && anchor?.matches(view) == true
  }

  static func accepts(_ text: String, draft: Bool) -> Bool {
    text.utf16.count <= (draft ? 4095 : 2048) && text.utf8.count <= 4096
      && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      && !WindowContext.isSensitive(text)
      && (try? DesktopActions.validateText(text, multiline: true)) != nil
  }

  fileprivate init?(
    _ text: String, draft: Bool, view: WindowContext.Snapshot, range: NSRange,
    revising prior: WritingMaterial? = nil
  ) {
    guard Self.accepts(text, draft: draft), let anchor = WindowContext.WritingAnchor(view),
      range.location >= 0, range.location < NSNotFound, range.length >= 0,
      range.length <= Int.max - range.location
    else { return nil }
    if let prior {
      guard draft, prior.matches(view), prior.range == range else { return nil }
    } else if draft {
      guard range.length == 0 else { return nil }
    } else {
      guard range.length == text.utf16.count else { return nil }
    }
    self.text = text
    self.draft = draft
    app = view.app
    time = prior?.time ?? .now
    self.anchor = anchor
    self.range = range
    original = draft ? prior?.original : text
  }

  // For simulated desktops. A fixture cannot authorize a native read or write.
  init(
    fixture text: String, draft: Bool, app: String = "Studio", time: ContinuousClock.Instant = .now
  ) {
    self.text = text
    self.draft = draft
    self.app = app
    self.time = time
    anchor = nil
    range = NSRange(location: NSNotFound, length: 0)
    original = nil
  }
}

/// Targeted application, text and scrolling operations. No global keyboard events or clipboard.
enum DesktopActions {
  @MainActor
  final class Ticket {
    let frame: CGRect
    let replacesSelection: Bool
    let draft: WritingMaterial?
    var onDispatch: (@MainActor () -> Void)?
    private var action: (@MainActor (@MainActor () -> Void) async throws -> Void)?
    private let deadline: ContinuousClock.Instant

    convenience init(
      frame: CGRect, lifetime: Duration = .seconds(30), replacesSelection: Bool = false,
      action: @escaping @MainActor () async throws -> Void
    ) {
      // A native action may already have been delivered when AX times out.
      self.init(frame: frame, lifetime: lifetime, replacesSelection: replacesSelection) { sending in
        sending()
        try await action()
      }
    }

    init(
      frame: CGRect, lifetime: Duration = .seconds(30), replacesSelection: Bool = false,
      draft: WritingMaterial? = nil,
      dispatch: @escaping @MainActor (@MainActor () -> Void) async throws -> Void
    ) {
      self.frame = frame
      self.replacesSelection = replacesSelection
      self.draft = draft
      self.action = dispatch
      deadline = .now + lifetime
    }

    func perform() async throws {
      guard let action else { throw Failure("Already reviewed. Ask again.") }
      self.action = nil
      defer { onDispatch = nil }
      try Task.checkCancellation()
      guard ContinuousClock.now < deadline else { throw Failure("Approval expired. Ask again.") }
      try await action {
        let callback = self.onDispatch
        self.onDispatch = nil
        callback?()
      }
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

  static func applications() -> [URL] {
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
    return candidates.filter { $0.pathExtension.lowercased() == "app" }
  }

  @MainActor
  static func open(_ name: String) async throws -> pid_t {
    try Task.checkCancellation()
    let requested = try appName(name)
    let url = try resolve(requested, candidates: applications())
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

  private struct Target: Sendable {
    let frame: CGRect
    let selection: NSRange
    nonisolated(unsafe) let window: AXUIElement
    nonisolated(unsafe) let element: AXUIElement
    func matches(_ other: Target) -> Bool {
      frame == other.frame && selection == other.selection && CFEqual(window, other.window)
        && CFEqual(element, other.element)
    }
  }

  static func validateText(_ value: String, multiline: Bool = false) throws {
    guard !value.isEmpty, value.utf16.count <= 4096,
      !value.unicodeScalars.contains(where: {
        $0.properties.isBidiControl
          || (CharacterSet.controlCharacters.union(.newlines).contains($0)
            && !(multiline && $0 == "\n"))
      })
    else { throw Failure("Use up to 4,096 characters. Line breaks need a document or text area.") }
  }

  private static func focused(_ pid: pid_t) throws -> AXUIElement {
    let app = AXUIElementCreateApplication(pid)
    guard AXUIElementSetMessagingTimeout(app, 0.15) == .success,
      let object = attribute(app, kAXFocusedUIElementAttribute),
      CFGetTypeID(object) == AXUIElementGetTypeID()
    else { throw Failure("Place the insertion point in a text field.") }
    return object as! AXUIElement
  }

  private static func selection(_ element: AXUIElement) throws -> NSRange {
    guard let raw = attribute(element, kAXSelectedTextRangeAttribute),
      let range = decodedRange(raw)
    else { throw Failure("I couldn’t check this field’s selection.") }
    return range
  }

  private static func decodedRange(_ raw: CFTypeRef) -> NSRange? {
    var range = CFRange()
    guard CFGetTypeID(raw) == AXValueGetTypeID(),
      AXValueGetValue(raw as! AXValue, .cfRange, &range),
      range.location >= 0, range.location < NSNotFound,
      range.length >= 0, range.length <= Int.max - range.location
    else { return nil }
    return NSRange(location: range.location, length: range.length)
  }

  private static func insertionPoint(_ text: String?, in view: WindowContext.Snapshot) async throws
    -> Target
  {
    let pid = view.pid
    try await foreground(pid)
    let window = try Accessibility.window(for: pid)
    let element = try focused(pid)
    guard view.matchesWindow(window), view.matchesFocus(element),
      !view.hasSecureInput, !IsSecureEventInputEnabled(), belongs(element, to: pid, window: window),
      let role = attribute(element, kAXRoleAttribute) as? String,
      role == kAXTextFieldRole || role == kAXTextAreaRole,
      let editor = view.controls.first(where: { $0.editable && $0.focused && $0.enabled }),
      let app = NSRunningApplication(processIdentifier: pid),
      !DirectInput.isTerminal(app.bundleIdentifier ?? ""),
      !DirectInput.isTerminal(view.app), !DirectInput.isTerminal(view.title),
      !DirectInput.isTerminal(editor.label)
    else { throw Failure("Focus an editable, non-password text field, then try again.") }
    if let text { try validateText(text, multiline: role == kAXTextAreaRole) }
    // Editors inside an embedded terminal or protected group can themselves
    // look like ordinary text areas. Walk the same ancestry as keyboard input.
    let fields = try DirectInput.check(element, in: window, pid: pid)
    var writable = DarwinBoolean(false)
    guard fields.role == role, fields.enabled == true, !fields.frame.isEmpty,
      fields.frame == editor.frame, fields.control(supportsAction: true)?.label == editor.label,
      AXUIElementIsAttributeSettable(element, kAXSelectedTextAttribute as CFString, &writable)
        == .success,
      writable.boolValue
    else { throw Failure("This field doesn’t support direct text insertion.") }
    let range = try selection(element)
    guard await WindowContext.isCurrent(view) else { throw Failure("The window changed.") }
    return Target(frame: fields.frame, selection: range, window: window, element: element)
  }

  /// Check the AX range before asking the application for any text. Never fall
  /// back to AXValue, a slice of the document, simulated keys or the clipboard.
  static func checkedSelection(
    _ range: NSRange, matching expected: String? = nil, read: () -> String?
  ) throws -> String {
    guard range.location >= 0, (1...2048).contains(range.length),
      range.location <= Int.max - range.length
    else { throw Failure("Select up to 2,048 characters in an editable field.") }
    guard expected == nil || expected?.utf16.count == range.length,
      let value = read(), value.utf16.count == range.length,
      WritingMaterial.accepts(value, draft: false)
    else { throw Failure("Select a shorter, non-sensitive passage of plain text.") }
    if let expected, !value.utf16.elementsEqual(expected.utf16) {
      throw Failure("The selected text changed. Please select it again.")
    }
    return value
  }

  private static func checkRange(_ target: Target) throws {
    try Task.checkCancellation()
    guard AXIsProcessTrusted(), !IsSecureEventInputEnabled(),
      try selection(target.element) == target.selection
    else { throw Failure("The selection changed. Select the passage again.") }
    if let ranges = try WindowContext.attribute(target.element, kAXSelectedTextRangesAttribute) {
      guard let list = ranges as? [AnyObject], list.count == 1,
        decodedRange(list[0]) == target.selection
      else {
        throw Failure("Use just one selection or insertion point.")
      }
    }
  }

  private static func selectedText(_ target: Target, matching expected: String? = nil) throws
    -> String
  {
    try checkRange(target)
    let value = try checkedSelection(target.selection, matching: expected) {
      attribute(target.element, kAXSelectedTextAttribute) as? String
    }
    try checkRange(target)
    return value
  }

  static func captureSelection(in view: WindowContext.Snapshot) async throws -> WritingMaterial {
    try Task.checkCancellation()
    guard WindowContext.WritingAnchor(view) != nil else {
      throw Failure("Select text in a visible, editable, non-protected field.")
    }
    let target = try await insertionPoint(nil, in: view)
    let text = try selectedText(target)
    guard await WindowContext.isCurrent(view),
      let material = WritingMaterial(text, draft: false, view: view, range: target.selection)
    else { throw Failure("The field changed. Select the passage again.") }
    try checkRange(target)
    return material
  }

  static func validateMaterial(_ material: WritingMaterial, in view: WindowContext.Snapshot)
    async throws
  {
    _ = try await writingTarget(nil, material: material, in: view)
  }

  private static func writingTarget(
    _ text: String?, material: WritingMaterial?, in view: WindowContext.Snapshot
  ) async throws -> Target {
    guard let material else { return try await insertionPoint(text, in: view) }
    try Task.checkCancellation()
    let changed = Failure("The field or selection changed or expired. Please select it again.")
    guard material.matches(view) else { throw changed }
    let current = try await WindowContext.observe(pid: view.pid)
    guard material.matches(current) else { throw changed }
    let target = try await insertionPoint(text, in: current)
    try checkMaterial(material, at: target)
    return target
  }

  private static func checkMaterial(_ material: WritingMaterial, at target: Target) throws {
    guard material.valid, target.selection == material.range else {
      throw Failure("The selection changed or expired. Please select it again.")
    }
    if let original = material.original {
      _ = try selectedText(target, matching: original)
    } else {
      try checkRange(target)
    }
  }

  static func prepareType(
    _ text: String, in view: WindowContext.Snapshot, material: WritingMaterial? = nil
  ) async throws -> Ticket {
    let preview = try await writingTarget(text, material: material, in: view)
    let draft = WritingMaterial(
      text, draft: true, view: view, range: preview.selection, revising: material)
    return await Ticket(
      frame: preview.frame, replacesSelection: preview.selection.length > 0, draft: draft
    ) { sending in
      let fresh = try await writingTarget(text, material: material, in: view)
      guard fresh.matches(preview), Accessibility.frontmostPID() == view.pid else {
        throw Failure("The insertion point changed. Ask again.")
      }
      try Task.checkCancellation()
      sending()
      try await insert(text, in: view, fresh: fresh, material: material)
    }
  }

  static func validateReplacement(_ text: String, replacing previous: String) throws {
    for value in [previous, text] {
      try validateText(value)
      guard value.utf16.count <= 512, !WindowContext.isSensitive(value),
        !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      else { throw Failure("Only short, non-sensitive field entries can be corrected.") }
    }
    guard previous != text else { throw Failure("The requested entry is unchanged.") }
  }

  static func matchesReplacement(
    _ expected: String, count: Int, caret: NSRange?, read: () -> String?
  ) -> Bool {
    // Do not fetch an unrelated document just to find out it is too long.
    guard count == expected.utf16.count, (1...512).contains(count),
      caret == nil || caret == NSRange(location: count, length: 0),
      let value = read()
    else { return false }
    // Swift String equality treats canonically equivalent spellings as equal.
    return value.utf16.elementsEqual(expected.utf16)
  }

  // The only read of an editor's value is a local, bounded equality check.
  // Reject text areas, document editors and attributed values. Do not select
  // text or move the caret to make an otherwise unsupported field writable.
  private static func replacementPoint(
    _ expected: String, in view: WindowContext.Snapshot, beforeWrite: Bool
  ) async throws -> Target {
    guard !view.containsSecureFields, !view.truncated else {
      throw Failure("A correction needs a fully inspected, non-protected field.")
    }
    let target = try await insertionPoint(expected, in: view)
    let element = target.element
    let fields = try DirectInput.check(element, in: target.window, pid: view.pid)
    var writable = DarwinBoolean(false)
    guard fields.role == kAXTextFieldRole,
      fields.subrole == nil || fields.subrole == kAXSearchFieldSubrole,
      fields.enabled == true, fields.frame == target.frame,
      AXUIElementIsAttributeSettable(element, kAXValueAttribute as CFString, &writable) == .success,
      writable.boolValue, !IsSecureEventInputEnabled(),
      CFEqual(try focused(view.pid), element),
      let count = attribute(element, kAXNumberOfCharactersAttribute) as? Int,
      matchesReplacement(
        expected, count: count, caret: beforeWrite ? target.selection : nil,
        read: { attribute(element, kAXValueAttribute) as? String }),
      try selection(element) == target.selection
    else {
      throw Failure(
        "I couldn’t verify the entire field. Select the text and ask me to type the new value.")
    }
    try Task.checkCancellation()
    return target
  }

  static func verifyEntry(_ entry: TurnContext.Entry, in view: WindowContext.Snapshot) async throws
  {
    guard let id = entry.identity, id.matches(view) else {
      throw Failure("The original field is no longer active. I stopped before pressing Return.")
    }
    _ = try await replacementPoint(entry.text, in: view, beforeWrite: true)
  }

  static func prepareReplacement(
    _ text: String, replacing previous: String, in view: WindowContext.Snapshot
  ) async throws -> Ticket {
    try validateReplacement(text, replacing: previous)
    let preview = try await replacementPoint(previous, in: view, beforeWrite: true)
    return await Ticket(frame: preview.frame, replacesSelection: true) { sending in
      let fresh = try await replacementPoint(previous, in: view, beforeWrite: true)
      guard fresh.matches(preview), Accessibility.frontmostPID() == view.pid,
        AXIsProcessTrusted(), !IsSecureEventInputEnabled()
      else { throw Failure("The field changed during review. Ask again.") }
      try Task.checkCancellation()
      sending()
      // One direct write. A timeout, changed target or failed readback is
      // terminal even if the app might have applied the replacement.
      guard
        AXUIElementSetAttributeValue(
          fresh.element, kAXValueAttribute as CFString, text as CFString) == .success,
        let result = try? await replacementPoint(text, in: view, beforeWrite: false),
        CFEqual(result.element, fresh.element), CFEqual(result.window, fresh.window)
      else {
        try Task.checkCancellation()
        throw Failure("I couldn’t confirm the replacement. Check the field before continuing.")
      }
    }
  }

  private static func insert(
    _ text: String, in view: WindowContext.Snapshot, fresh: Target, material: WritingMaterial?
  ) async throws {
    if let material {
      guard await WindowContext.isCurrent(view) else {
        throw Failure("The field changed before insertion. Ask again.")
      }
      try checkMaterial(material, at: fresh)
    }
    guard !IsSecureEventInputEnabled(),
      CFEqual(try focused(view.pid), fresh.element),
      try selection(fresh.element) == fresh.selection,
      material?.valid != false
    else { throw Failure("The insertion point changed. Ask again.") }
    try Task.checkCancellation()
    guard
      AXUIElementSetAttributeValue(
        fresh.element, kAXSelectedTextAttribute as CFString,
        text as CFString) == .success
    else {
      throw Failure("Couldn’t confirm text delivery. Check the app before trying again.")
    }
    // Check the insertion point, without reading the document or password contents.
    for _ in 0..<6 {
      try Task.checkCancellation()
      if let caret = try? selection(fresh.element), caret.length == 0,
        caret.location - fresh.selection.location == text.utf16.count
      {
        return
      }
      try await Task.sleep(for: .milliseconds(35))
    }
    throw Failure(
      "I sent the text but couldn’t verify the insertion. Check the field before continuing.")
  }
}
