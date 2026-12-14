import AppKit
import ApplicationServices

/// Read-only label lookup. Coordinates are global AX points, not Retina pixels.
enum Accessibility {
  struct Candidate {
    let title: String?
    let description: String?
    let subrole: String?
    let frame: CGRect

    func matches(_ query: String) -> Bool {
      guard subrole != kAXSecureTextFieldSubrole else { return false }
      return [title, description].contains {
        $0?.trimmingCharacters(in: .whitespacesAndNewlines)
          .localizedCaseInsensitiveCompare(query) == .orderedSame
      }
    }
  }

  static func match(_ target: String, candidates: [Candidate], in display: CGRect) -> Detection {
    let query = target.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !query.isEmpty else { return .missing }
    let matches = candidates.filter { candidate in
      let frame = candidate.frame
      return frame.size.width > 0 && frame.size.height > 0 && display.contains(frame)
        && candidate.matches(query)
    }
    guard let only = matches.first else { return .missing }
    return matches.count == 1 ? .found(only.frame) : .ambiguous(matches.count)
  }

  static func find(_ target: String) async throws -> Detection {
    try Task.checkCancellation()
    let query = target.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !query.isEmpty else {
      throw Failure("Enter a control label.")
    }
    guard AXIsProcessTrusted() else {
      throw Failure("Allow Accessibility in System Settings → Privacy & Security, then retry.")
    }
    guard let pid = await frontmostPID(), pid != getpid() else {
      throw Failure("Switch to the app you want to inspect.")
    }

    let displayID = CGMainDisplayID()
    let bounds = CGDisplayBounds(displayID)
    let result = try inspect(query, pid: pid, display: bounds)
    guard await frontmostPID() == pid, displayID == CGMainDisplayID(),
      bounds == CGDisplayBounds(displayID)
    else { return .stale }
    try Task.checkCancellation()
    return result
  }

  @MainActor static func frontmostPID() -> pid_t? {
    NSWorkspace.shared.frontmostApplication?.processIdentifier
  }

  // AX calls are synchronous. Keep the tree walk off the main actor and budget both
  // individual messages and the entire search. Never report uniqueness on a partial walk.
  static func inspect(
    _ target: String, pid: pid_t, display: CGRect, expectedWindow: AXUIElement? = nil,
    staticTextOnly: Bool = false, deadline: ContinuousClock.Instant = .now + .milliseconds(1500)
  ) throws -> Detection {
    let limit = 512
    func checkBudget() throws {
      try Task.checkCancellation()
      if ContinuousClock.now >= deadline { throw Failure("Accessibility search timed out.") }
    }
    let app = AXUIElementCreateApplication(pid)
    try setTimeout(app)
    let window = try focusedWindow(app)
    if let expectedWindow, !CFEqual(window, expectedWindow) { return .stale }
    var queue = [window]
    var index = 0
    var candidates = [Candidate]()
    while index < queue.count {
      try checkBudget()
      let node = queue[index]
      index += 1
      try setTimeout(node)
      let attributes = try read(node)
      let subrole = attributes[0] as? String
      guard subrole != kAXSecureTextFieldSubrole else { continue }
      if index > 1 {  // The window itself is not a control.
        let candidate = Candidate(
          title: attributes[1] as? String,
          description: attributes[2] as? String, subrole: subrole,
          frame: rect(attributes[3], attributes[4]) ?? .null)
        if candidate.matches(target) {
          var eligible = true
          if staticTextOnly {
            var role: CFTypeRef?
            guard
              AXUIElementCopyAttributeValue(node, kAXRoleAttribute as CFString, &role) == .success,
              let name = role as? String
            else { throw Failure("Cannot verify the role of a matching label.") }
            eligible = name == kAXStaticTextRole
          }
          guard !candidate.frame.isNull else {
            throw Failure("A matching label has no accessible position or size.")
          }
          if eligible { candidates.append(candidate) }
        }
      }

      // Request a bounded range so a long list can't materialize thousands of rows.
      let remaining = limit - queue.count
      for key in [kAXVisibleChildrenAttribute, kAXChildrenAttribute] {
        try checkBudget()
        // Some native leaf controls reject a range starting at index zero on an empty array.
        var count = 0
        let countStatus = AXUIElementGetAttributeValueCount(node, key as CFString, &count)
        if countStatus == .attributeUnsupported || countStatus == .noValue { continue }
        guard countStatus == .success else {
          throw Failure("Cannot count children (AX \(countStatus.rawValue)).")
        }
        if count == 0 { break }
        guard count <= remaining else {
          throw Failure("Window exceeds the \(limit)-element search limit.")
        }
        var children: CFArray?
        let status = AXUIElementCopyAttributeValues(
          node, key as CFString, 0, count, &children)
        guard status == .success, let elements = children as? [AXUIElement] else {
          throw Failure("Cannot inspect children (AX \(status.rawValue)).")
        }
        guard elements.count == count else {
          throw Failure("Window changed during lookup.")
        }
        queue.append(contentsOf: elements)
        break
      }
    }
    try checkBudget()
    guard CFEqual(window, try focusedWindow(app)) else { return .stale }
    try checkBudget()
    return match(target, candidates: candidates, in: display)
  }

  private static func setTimeout(_ node: AXUIElement) throws {
    guard AXUIElementSetMessagingTimeout(node, 0.1) == .success else {
      throw Failure("Accessibility element is no longer available.")
    }
  }

  static func window(for pid: pid_t) throws -> AXUIElement {
    let app = AXUIElementCreateApplication(pid)
    try setTimeout(app)
    return try focusedWindow(app)
  }

  private static func focusedWindow(_ app: AXUIElement) throws -> AXUIElement {
    var value: CFTypeRef?
    let status = AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &value)
    guard status == .success, let value, CFGetTypeID(value) == AXUIElementGetTypeID() else {
      throw Failure("Cannot read the focused window (AX \(status.rawValue)).")
    }
    return value as! AXUIElement
  }

  // Never request AXValue, document text or selection contents.
  static func read(_ node: AXUIElement) throws -> [AnyObject] {
    let keys = [
      kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute,
      kAXPositionAttribute, kAXSizeAttribute,
    ]
    var values: CFArray?
    let status = AXUIElementCopyMultipleAttributeValues(node, keys as CFArray, [], &values)
    guard status == .success, let values, CFArrayGetCount(values) == keys.count else {
      throw Failure("Incomplete Accessibility response (AX \(status.rawValue)).")
    }
    let result = values as [AnyObject]
    for value in result where CFGetTypeID(value) == AXValueGetTypeID() {
      let wrapped = value as! AXValue
      guard AXValueGetType(wrapped) == .axError else { continue }
      var error = AXError.failure
      guard AXValueGetValue(wrapped, .axError, &error),
        error == .attributeUnsupported || error == .noValue
      else { throw Failure("Incomplete Accessibility attribute (AX \(error.rawValue)).") }
    }
    return result
  }

  static func rect(_ position: AnyObject, _ size: AnyObject) -> CGRect? {
    var origin = CGPoint.zero
    var extent = CGSize.zero
    guard CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID(),
      AXValueGetValue(position as! AXValue, .cgPoint, &origin),
      AXValueGetValue(size as! AXValue, .cgSize, &extent)
    else { return nil }
    return CGRect(origin: origin, size: extent)
  }
}
