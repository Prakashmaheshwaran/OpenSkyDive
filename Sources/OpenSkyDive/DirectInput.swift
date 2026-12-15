import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// Each ticket contains one immutable, reviewed input. Events go only to the observed PID.
enum DirectInput {
  private typealias Snapshot = WindowContext.Snapshot

  struct Stroke: Sendable {
    let code: CGKeyCode
    let flags: CGEventFlags
    let literal: String?

    init(_ code: Int, _ flags: CGEventFlags = [], literal: String? = nil) {
      self.code = CGKeyCode(code)
      self.flags = flags
      self.literal = literal
    }

    func event(down: Bool) throws -> CGEvent {
      guard let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)
      else { throw Failure("Couldn’t create a keyboard event.") }
      event.flags = flags
      if let literal {
        let units = Array(literal.utf16)
        event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
      }
      return event
    }
  }

  // Restricted key grammar and paired strokes adapted from FreefallCore
  // Keys.swift and EventPlan.swift (walidboulanouar/freefall dc2e9f454c,
  // copyright 2026 Freefall contributors, MIT). No aliases or held modifiers.
  private static let fixed: [String: Int] = [
    "return": kVK_Return, "escape": kVK_Escape, "space": kVK_Space,
    "tab": kVK_Tab, "left": kVK_LeftArrow, "right": kVK_RightArrow,
    "up": kVK_UpArrow, "down": kVK_DownArrow,
  ]

  static let shortcuts =
    (Array(fixed.keys) + [
      "shift+tab", "command+a", "command+f", "command+l", "command+n", "command+t",
    ]).sorted()

  static func shortcut(
    _ name: String, using layout: @autoclosure () throws -> KeyboardLayout
  ) throws -> Stroke {
    let key = name.lowercased()
    guard shortcuts.contains(key) else { throw Failure("Unsupported keyboard shortcut.") }
    if let code = fixed[key] { return Stroke(code) }
    if key == "shift+tab" { return Stroke(kVK_Tab, .maskShift) }
    let parts = key.components(separatedBy: "+")
    guard parts.count == 2, parts[0] == "command", parts[1].count == 1,
      let letter = parts[1].first, let code = try layout().commands[letter]
    else { throw Failure("Can’t verify this shortcut on the current keyboard layout.") }
    return Stroke(Int(code), .maskCommand)
  }

  static func validateKeys(_ keys: String) throws {
    // The grammar is layout independent. Resolve the whole sequence to
    // physical keys before review, without a default code for missing glyphs.
    guard !keys.isEmpty, keys.utf8.count <= 128,
      keys.utf8.allSatisfy({ (32...126).contains($0) })
    else {
      throw Failure("Use up to 128 printable ASCII keys. Insert other text into an editable field.")
    }
  }

  static func strokes(for keys: String, using layout: KeyboardLayout) throws -> [Stroke] {
    try validateKeys(keys)
    return try keys.map {
      guard let stroke = layout.literals[$0] else {
        throw Failure("This keyboard layout can’t type those keys directly. Use an editable field.")
      }
      return stroke
    }
  }

  static func prepareKeys(_ keys: String, in snapshot: WindowContext.Snapshot) async throws
    -> DesktopActions.Ticket
  {
    try validateKeys(keys)
    return try await prepare(in: snapshot) { source in
      try strokes(for: keys, using: source.table())
    }
  }

  static func prepareShortcut(_ name: String, in snapshot: WindowContext.Snapshot) async throws
    -> DesktopActions.Ticket
  {
    try await prepare(in: snapshot) { source in [try shortcut(name, using: source.table())] }
  }

  // A missing selection is normal on a keypad, but cannot prove that an
  // editable field is safe to type into. Never continue after a caret jump.
  struct KeyboardPosition: Equatable {
    let editor: Bool
    let selection: NSRange?

    func afterTyping(_ literal: String) throws -> KeyboardPosition {
      guard (selection?.length ?? 0) == 0, !editor || selection != nil else {
        throw Failure("Place the caret in the field without selecting text.")
      }
      guard let selection else { return self }
      let (position, overflow) = selection.location.addingReportingOverflow(literal.utf16.count)
      guard !overflow else { throw Failure("The app returned an invalid insertion point.") }
      return KeyboardPosition(editor: editor, selection: NSRange(location: position, length: 0))
    }
  }

  private static func prepare(
    in snapshot: Snapshot, plan: (KeyboardLayout.Source) throws -> [Stroke]
  ) async throws -> DesktopActions.Ticket {
    let preview = try await inspect(snapshot)
    let source = try await KeyboardLayout.Source.current()
    let strokes = try plan(source)
    if let first = strokes.first?.literal { _ = try preview.position.afterTyping(first) }
    return await DesktopActions.Ticket(frame: preview.frame) { @MainActor sending in
      var expected = preview.position
      for (index, stroke) in strokes.enumerated() {
        if index > 0 { try await Task.sleep(for: .milliseconds(15)) }
        let fresh = try await inspect(snapshot)
        guard fresh.position == expected else {
          throw Failure("The insertion point changed. Ask again.")
        }
        if let literal = stroke.literal { expected = try expected.afterTyping(literal) }
        try post(
          stroke.event(down: true), stroke.event(down: false), to: snapshot.pid,
          keyboard: source, sending: sending)
      }
    }
  }

  static func prepareClick(at point: CGPoint, in snapshot: WindowContext.Snapshot) async throws
    -> DesktopActions.Ticket
  {
    try await prepare(.click, at: point, in: snapshot)
  }

  static func prepareScroll(down: Bool, in snapshot: WindowContext.Snapshot) async throws
    -> DesktopActions.Ticket
  {
    let point = CGPoint(x: snapshot.frame.midX, y: snapshot.frame.midY)
    return try await prepare(.scroll(down: down), at: point, in: snapshot)
  }

  private enum PointerAction: Sendable {
    case click, scroll(down: Bool)
  }

  private static func prepare(_ action: PointerAction, at point: CGPoint, in snapshot: Snapshot)
    async throws -> DesktopActions.Ticket
  {
    let preview = try await inspect(snapshot, at: point)
    return await DesktopActions.Ticket(frame: preview.frame) { @MainActor sending in
      let fresh = try await inspect(snapshot, at: point)
      guard let hit = fresh.hit, let previous = preview.hit, hit.matches(previous)
      else { throw Failure("The control under the pointer changed. Ask again.") }
      switch action {
      case .click:
        try post(
          hit.window.event(.leftMouseDown, at: point), hit.window.event(.leftMouseUp, at: point),
          to: snapshot.pid, sending: sending)
      case .scroll(let down):
        let event = try hit.window.wheel(down: down, at: point)
        try ready(snapshot.pid)
        sending()
        event.postToPid(snapshot.pid)
      }
    }
  }

  static func dragPath(from start: CGPoint, to end: CGPoint, in bounds: CGRect) throws -> [CGPoint]
  {
    let dx = end.x - start.x
    let dy = end.y - start.y
    let distance = hypot(dx, dy)
    guard bounds.contains(start), bounds.contains(end), (4...1_536).contains(distance) else {
      throw Failure("Choose a short drag inside the current window.")
    }
    let steps = max(2, Int(ceil(distance / 24)))
    return (1...steps).map { i in
      let t = CGFloat(i) / CGFloat(steps)
      return CGPoint(x: start.x + dx * t, y: start.y + dy * t)
    }
  }

  /// A drag stays inside one surface. Never drop into a different control, file or window.
  static func prepareDrag(from start: CGPoint, to end: CGPoint, in snapshot: WindowContext.Snapshot)
    async throws -> DesktopActions.Ticket
  {
    let path = try dragPath(from: start, to: end, in: snapshot.frame)
    let preview = try await inspect(snapshot, at: start)
    guard let hit = preview.hit, hit.fields.role != kAXWindowRole else {
      throw Failure("Drag inside a control or canvas.")
    }
    try await verifyPath(path, on: hit)
    let frame = preview.frame.union(
      preview.frame.offsetBy(dx: end.x - start.x, dy: end.y - start.y))
    return await DesktopActions.Ticket(frame: frame) { @MainActor sending in
      try await verifyPath(path, on: hit)
      let fresh = try await inspect(snapshot, at: start)
      guard fresh.hit?.matches(hit) == true else { throw Failure("Drag target changed.") }
      let down = try hit.window.event(.leftMouseDown, at: start)
      var up = try hit.window.event(.leftMouseUp, at: start)
      try ready(snapshot.pid)
      sending()
      down.postToPid(snapshot.pid)
      // Even on cancellation, balance the down event at the last verified location.
      defer { up.postToPid(snapshot.pid) }
      for point in path {
        try await Task.sleep(for: .milliseconds(10))
        let current = try await inspect(snapshot, at: point)
        guard current.hit?.matches(hit) == true else { throw Failure("Drag interrupted.") }
        let movement = try hit.window.event(.leftMouseDragged, at: point)
        let release = try hit.window.event(.leftMouseUp, at: point)
        try ready(snapshot.pid)
        movement.postToPid(snapshot.pid)
        up = release
      }
    }
  }

  private static func verifyPath(_ path: [CGPoint], on hit: Hit) async throws {
    for point in path {
      try Task.checkCancellation()
      guard CFEqual(try hitTest(point, in: hit.fields.frame), hit.element) else {
        throw Failure("The drag must stay on a single unobstructed surface.")
      }
    }
  }

  struct PointerWindow: Sendable, Equatable {
    let number: Int
    let frame: CGRect
    let primaryHeight: CGFloat

    // A bare CGEvent posted to a PID arrives with window number zero. Build an AppKit
    // event bound to the destination. In this process the window is foreign, so use
    // window-relative Quartz coordinates and flip Y for the NSEvent initializer.
    @MainActor func event(_ type: NSEvent.EventType, at point: CGPoint) throws -> CGEvent {
      let local = CGPoint(x: point.x - frame.minX, y: primaryHeight - (point.y - frame.minY))
      guard [.leftMouseDown, .leftMouseUp, .leftMouseDragged, .mouseMoved].contains(type),
        frame.contains(point),
        let event = NSEvent.mouseEvent(
          with: type, location: local, modifierFlags: [],
          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: number, context: nil,
          eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)?.cgEvent
      else { throw Failure("Couldn’t create a pointer event.") }
      event.flags = []
      event.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(number))
      event.setIntegerValueField(
        .mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(number))
      event.setIntegerValueField(.mouseEventClickState, value: 1)
      return event
    }

    @MainActor func wheel(down: Bool, at point: CGPoint) throws -> CGEvent {
      guard
        let deltas = CGEvent(
          scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
          wheel1: down ? -420 : 420, wheel2: 0, wheel3: 0)
      else {
        throw Failure("Couldn’t create a scroll event.")
      }
      // Preserve the verified window number and local position. Only the converted
      // scroll event is posted. The system pointer never moves.
      let wheel = try event(.mouseMoved, at: point)
      wheel.type = .scrollWheel
      for field: CGEventField in [
        .scrollWheelEventIsContinuous, .scrollWheelEventDeltaAxis1,
        .scrollWheelEventPointDeltaAxis1, .scrollWheelEventFixedPtDeltaAxis1,
      ] {
        wheel.setIntegerValueField(field, value: deltas.getIntegerValueField(field))
      }
      guard wheel.type == .scrollWheel,
        wheel.getIntegerValueField(.scrollWheelEventPointDeltaAxis1) == (down ? -420 : 420)
      else { throw Failure("Couldn’t verify the scroll direction.") }
      return wheel
    }
  }

  @MainActor
  private static func pointerWindow(at point: CGPoint, in snapshot: Snapshot) throws
    -> PointerWindow
  {
    let height = CGDisplayBounds(CGMainDisplayID()).height
    let location = CGPoint(x: point.x, y: height - point.y)
    let number = NSWindow.windowNumber(at: location, belowWindowWithWindowNumber: 0)
    guard number > 0, let id = CGWindowID(exactly: number),
      let metadata =
        (CGWindowListCopyWindowInfo(.optionIncludingWindow, id)
        as? [[String: Any]])?.first,
      metadata[kCGWindowOwnerPID as String] as? pid_t == snapshot.pid,
      let bounds = metadata[kCGWindowBounds as String] as? [String: Double],
      let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary), frame == snapshot.frame
    else { throw Failure("The target window is covered or has moved.") }
    return PointerWindow(number: number, frame: frame, primaryHeight: height)
  }

  @MainActor
  private static func post(
    _ down: CGEvent, _ up: CGEvent, to pid: pid_t, keyboard: KeyboardLayout.Source? = nil,
    sending: @MainActor () -> Void
  ) throws {
    try ready(pid)
    if let keyboard {
      try keyboard.validate(.current())
      guard !CGEventSource.flagsState(.hidSystemState).contains(.maskAlphaShift) else {
        throw Failure("Turn off Caps Lock before sending keys.")
      }
    }
    sending()
    down.postToPid(pid)
    up.postToPid(pid)
  }

  @MainActor
  private static func ready(_ pid: pid_t) throws {
    let modifiers: CGEventFlags = [
      .maskCommand, .maskAlternate, .maskControl, .maskShift, .maskSecondaryFn,
    ]
    guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
      AXIsProcessTrusted(), CGPreflightPostEventAccess(), !IsSecureEventInputEnabled(),
      CGEventSource.flagsState(.hidSystemState).intersection(modifiers).isEmpty,
      !CGEventSource.buttonState(.hidSystemState, button: .left),
      !CGEventSource.buttonState(.hidSystemState, button: .right)
    else { throw Failure("Input stopped. Check focus, permissions and held keys.") }
    try Task.checkCancellation()
  }

  // A window may host a terminal even when the application itself is an editor or browser.
  static func isTerminal(_ label: String) -> Bool {
    let words = label.lowercased().split { !$0.isLetter && !$0.isNumber }
    let terminalWords: Set<Substring> = [
      "terminal", "iterm", "iterm2", "xterm", "wezterm", "ghostty", "alacritty", "kitty",
      "hyper", "warpdotdev", "warp", "shell", "console", "zsh", "bash", "repl", "ssh", "tty",
    ]
    return words.contains { terminalWords.contains($0) || $0.contains("terminal") }
  }

  private struct Hit: Sendable {
    nonisolated(unsafe) let element: AXUIElement
    let fields: WindowContext.Fields
    let window: PointerWindow

    func matches(_ previous: Hit) -> Bool {
      let before = previous.fields
      return window == previous.window && CFEqual(element, previous.element)
        && fields.frame == before.frame
        && fields.role == before.role && fields.subrole == before.subrole
        && fields.title == before.title && fields.details == before.details
        && fields.selected == before.selected
    }
  }

  private struct Target: Sendable {
    let frame: CGRect
    let position: KeyboardPosition
    let hit: Hit?
  }

  private static func inspect(_ snapshot: Snapshot, at point: CGPoint? = nil) async throws -> Target
  {
    try Task.checkCancellation()
    guard snapshot.pid > 0, snapshot.pid != getpid(), !snapshot.hasSecureInput,
      !snapshot.containsSecureFields, !snapshot.truncated,
      !isTerminal(snapshot.app), !isTerminal(snapshot.title),
      await WindowContext.isCurrent(snapshot), CGPreflightPostEventAccess(),
      !IsSecureEventInputEnabled(), let app = NSRunningApplication(processIdentifier: snapshot.pid),
      !isTerminal(app.bundleIdentifier ?? ""), !isTerminal(app.localizedName ?? "")
    else { throw Failure("Direct input needs the original, non-secure window outside a terminal.") }
    let deadline = ContinuousClock.now + .milliseconds(500)
    let window = try Accessibility.window(for: snapshot.pid)
    let application = AXUIElementCreateApplication(snapshot.pid)
    try WindowContext.bound(application, pid: snapshot.pid)
    let focus = try WindowContext.related(application, kAXFocusedUIElementAttribute)
    guard snapshot.matchesWindow(window), snapshot.matchesFocus(focus) else {
      throw Failure("Window or keyboard focus changed. Ask again.")
    }
    var rect = snapshot.frame
    var selection: NSRange?
    var editor = false
    guard focus != nil || point != nil else {
      throw Failure("Focus a control in the target window before using keys.")
    }
    if let focus {
      let fields = try check(focus, in: window, pid: snapshot.pid)
      editor = fields.editor
      if !fields.frame.isEmpty { rect = fields.frame }
      if point == nil, let raw = try WindowContext.attribute(focus, kAXSelectedTextRangeAttribute) {
        var range = CFRange()
        guard CFGetTypeID(raw) == AXValueGetTypeID(),
          AXValueGetValue(raw as! AXValue, .cfRange, &range), range.location >= 0, range.length >= 0
        else { throw Failure("Couldn’t check the text selection.") }
        selection = NSRange(location: range.location, length: range.length)
      }
    }
    var hit: Hit?
    if let point {
      let target = try hitTest(point, in: snapshot.frame)
      let fields = try check(target, in: window, pid: snapshot.pid)
      guard fields.frame.contains(point) else {
        throw Failure("Couldn’t confirm the control under the pointer.")
      }
      let pointer = try await pointerWindow(at: point, in: snapshot)
      hit = Hit(element: target, fields: fields, window: pointer)
      rect = CGRect(x: point.x - 8, y: point.y - 8, width: 16, height: 16)
    }
    // A slow accessibility walk can outlive either a focus change or a covering panel.
    guard snapshot.matchesWindow(try Accessibility.window(for: snapshot.pid)),
      snapshot.matchesFocus(try WindowContext.related(application, kAXFocusedUIElementAttribute)),
      ContinuousClock.now < deadline
    else { throw Failure("Window or focus changed during inspection. Ask again.") }
    if let point, let hit, !CFEqual(try hitTest(point, in: snapshot.frame), hit.element) {
      throw Failure("The target is covered. Bring the window forward.")
    }
    try Task.checkCancellation()
    return Target(
      frame: rect, position: KeyboardPosition(editor: editor, selection: selection), hit: hit)
  }

  private static func hitTest(_ point: CGPoint, in frame: CGRect) throws -> AXUIElement {
    var count: UInt32 = 0
    var target: AXUIElement?
    guard point.x.isFinite, point.y.isFinite, frame.contains(point),
      CGGetDisplaysWithPoint(point, 1, nil, &count) == .success, count == 1,
      AXUIElementCopyElementAtPosition(
        AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &target
      ) == .success, let target
    else { throw Failure("Choose an unobstructed point in the active window.") }
    return target
  }

  // A child can be nested inside an embedded terminal or a secure field. Verify the
  // entire path to the original window without reading AXValue or selected text.
  static func allowsInput(_ fields: WindowContext.Fields, classes: [String]) -> Bool {
    let hints = [
      fields.title, fields.details, fields.placeholder, fields.role, fields.subrole,
      fields.identifier, fields.roleDescription,
    ]
    return !fields.hidden && !fields.secure && !fields.disabled && !fields.windowChrome
      && !hints.compactMap({ $0 }).contains(where: isTerminal)
      && !classes.contains(where: isTerminal)
  }

  static func check(_ element: AXUIElement, in window: AXUIElement, pid: pid_t) throws
    -> WindowContext.Fields
  {
    var node = element
    var first: WindowContext.Fields?
    let deadline = ContinuousClock.now + .milliseconds(350)
    for _ in 0..<32 {
      try WindowContext.bound(node, pid: pid)
      let fields = try WindowContext.fields(node)
      let classes = try WindowContext.attribute(node, "AXDOMClassList") as? [String] ?? []
      guard allowsInput(fields, classes: classes), ContinuousClock.now < deadline else {
        throw Failure("The input target is protected, disabled or unavailable.")
      }
      if first == nil { first = fields }
      if CFEqual(node, window), let first { return first }
      guard let parent = try WindowContext.related(node, kAXParentAttribute) else { break }
      node = parent
    }
    throw Failure("Couldn’t verify the control belongs to the original window.")
  }
}
