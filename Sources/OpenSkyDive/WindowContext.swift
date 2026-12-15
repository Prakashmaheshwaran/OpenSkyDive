import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// A snapshot belongs to one frontmost window. The model sees labels and indices.
/// Only this process holds the AX objects that those indices referred to.
enum WindowContext {
  // AX handles are immutable references. Never replace one by looking up a similar label.
  fileprivate final class Reference: @unchecked Sendable {
    let element: AXUIElement
    init(_ element: AXUIElement) { self.element = element }
  }

  fileprivate struct Process: Sendable, Equatable {
    let name: String
    let bundleID: String
    let launched: Date?

    var protected: Bool {
      [
        "com.apple.passwords", "com.apple.keychainaccess", "com.apple.securityagent",
        "com.apple.loginwindow", "com.agilebits.", "com.1password.", "com.bitwarden.",
        "org.keepassxc.",
      ].contains { bundleID.hasPrefix($0) }
    }
  }

  /// Used only on this Mac to keep a clarification in the originating
  /// process and window, even if a different document has the same controls.
  struct WindowIdentity: Equatable, Sendable {
    private let pid: pid_t
    private let process: Process
    private let window: Reference
    // Titles affect a displayed annotation, never the identity of the document window.
    private let titleHash: Int?

    init?(_ snapshot: Snapshot) {
      guard let process = snapshot.process, let window = snapshot.window else { return nil }
      pid = snapshot.pid
      self.process = process
      self.window = window
      titleHash = snapshot.exactTitle?.hashValue
    }
    func sameProcess(as other: Self) -> Bool { pid == other.pid && process == other.process }

    /// A displayed hint needs just the focused window and its geometry. Avoid
    /// walking any controls, sampling pixels or requiring screen capture.
    func isPresented(frame: CGRect) async -> Bool {
      guard !Task.isCancelled, !IsSecureEventInputEnabled(),
        let owner = try? await foreground(pid), owner == process,
        let focused = try? Accessibility.window(for: pid), CFEqual(focused, window.element),
        (try? bound(focused, pid: pid)) != nil,
        let attributes = try? Accessibility.read(focused), !Task.isCancelled,
        Accessibility.rect(attributes[3], attributes[4]) == frame,
        !isSensitive(attributes[1] as? String)
      else { return false }
      return (attributes[1] as? String)?.hashValue == titleHash
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
      lhs.pid == rhs.pid && lhs.process == rhs.process
        && CFEqual(lhs.window.element, rhs.window.element)
    }
  }

  /// Opaque identity for correcting the immediately preceding edit. No
  /// observation, contents, coordinates, or permission to dispatch are retained.
  struct EditorIdentity: Sendable {
    private let pid: pid_t
    private let process: Process
    private let window: Reference
    private let focus: Reference

    init?(_ snapshot: Snapshot) {
      guard !snapshot.hasSecureInput, !snapshot.containsSecureFields, !snapshot.truncated,
        let process = snapshot.process, let window = snapshot.window, let focus = snapshot.focus,
        snapshot.controls.contains(where: {
          $0.editable && $0.focused && $0.enabled && $0.role == kAXTextFieldRole
        })
      else { return nil }
      pid = snapshot.pid
      self.process = process
      self.window = window
      self.focus = focus
    }

    func matches(_ snapshot: Snapshot) -> Bool {
      snapshot.pid == pid && snapshot.process == process && !snapshot.truncated
        && !snapshot.hasSecureInput && !snapshot.containsSecureFields
        && snapshot.matchesWindow(window.element) && snapshot.matchesFocus(focus.element)
    }
  }

  /// A pending edit can target a text area as well as a single-line field.
  /// This identity is deliberately separate from whole-field replacement.
  struct WritingAnchor: Sendable {
    private let window: WindowIdentity
    private let frame: CGRect
    private let title: String?
    private let editor: Control

    init?(_ view: Snapshot) {
      guard !view.hasSecureInput, !view.containsSecureFields, !view.truncated, !view.limited,
        let window = WindowIdentity(view), view.process?.launched != nil,
        let focus = view.focus, !view.frame.isEmpty
      else { return nil }
      let editors = view.controls.filter { $0.focused && $0.editable }
      guard editors.count == 1, let editor = editors.first, editor.enabled,
        [kAXTextFieldRole, kAXTextAreaRole].contains(editor.role),
        !editor.frame.isEmpty, view.frame.intersects(editor.frame),
        let reference = editor.reference, CFEqual(reference.element, focus.element)
      else { return nil }
      self.window = window
      frame = view.frame
      title = view.exactTitle
      self.editor = editor
    }

    func matches(_ view: Snapshot) -> Bool {
      guard let current = WritingAnchor(view), window == current.window, frame == current.frame,
        title == current.title, (title ?? "").utf16.elementsEqual((current.title ?? "").utf16),
        editor.matchesAppearance(current.editor),
        editor.exactLabel.utf16.elementsEqual(current.editor.exactLabel.utf16),
        let original = editor.reference, view.matchesFocus(original.element)
      else { return false }
      return true
    }
  }

  struct Control: Sendable {
    let label: String
    let role: String
    let frame: CGRect
    let enabled: Bool
    let actionable: Bool
    let focused: Bool
    let editable: Bool
    let selected: Bool?
    fileprivate var reference: Reference?
    fileprivate var exactLabel: String
    fileprivate var subrole: String?
    var isTab: Bool { subrole == "AXTabButton" || role == "AXTab" }

    init(
      label: String, role: String, frame: CGRect = .zero, enabled: Bool = true,
      actionable: Bool = false, focused: Bool = false, editable: Bool = false,
      selected: Bool? = nil
    ) {
      self.label = label
      self.exactLabel = label
      self.role = role
      self.frame = frame
      self.enabled = enabled
      self.actionable = actionable
      self.focused = focused
      self.editable = editable
      self.selected = selected
    }

    func matchesTarget(_ other: Control) -> Bool {
      enabled && actionable && matchesAppearance(other)
    }

    func matchesAppearance(_ other: Control) -> Bool {
      enabled == other.enabled && actionable == other.actionable
        && role == other.role && subrole == other.subrole && frame == other.frame
        && label == other.label && exactLabel == other.exactLabel
        && selected == other.selected && focused == other.focused && editable == other.editable
    }

    /// A relayout can move a button or reflow its caption. Never infer a
    /// harmless change from its shortened display label alone.
    func allowsRelayout(to other: Control) -> Bool {
      enabled && actionable && other.enabled && other.actionable
        && role == other.role && subrole == other.subrole && label == other.label
        && selected == other.selected && focused == other.focused && editable == other.editable
        && exactLabel.split(whereSeparator: \.isWhitespace)
          == other.exactLabel.split(whereSeparator: \.isWhitespace)
    }
  }

  struct Snapshot: Sendable {
    let pid: pid_t
    let app: String
    let title: String
    let frame: CGRect
    let controls: [Control]
    // An incomplete inspection cannot establish that the window is safe for
    // images or unscoped input. A shorter list for the model is independent.
    let truncated: Bool
    let limited: Bool
    private let omitted: [Control]
    private static let labelLimit = 96
    // Secure focus (or a protected app) blocks the whole observation. An unfocused
    // password field is omitted and forbids images and unscoped keyboard input.
    let hasSecureInput: Bool
    let containsSecureFields: Bool
    fileprivate var window: Reference?
    fileprivate var focus: Reference?
    fileprivate var process: Process?
    fileprivate var exactTitle: String?

    init(
      pid: pid_t, app: String, title: String = "", frame: CGRect = .zero,
      controls: [Control] = [], truncated: Bool = false, limited: Bool = false,
      hasSecureInput: Bool = false,
      containsSecureFields: Bool = false
    ) {
      self.pid = pid
      self.app = app
      self.title = hasSecureInput ? "" : title
      self.frame = frame
      let visible = hasSecureInput ? [] : Self.prioritized(controls, in: frame)
      self.controls = Array(visible.prefix(Self.labelLimit))
      // Keep only the collision information for omitted controls. They must
      // never become an alternate action target or hold a native AX reference.
      self.omitted = visible.dropFirst(Self.labelLimit).map {
        Control(
          label: $0.label, role: $0.role, frame: $0.frame, enabled: $0.enabled,
          actionable: $0.actionable)
      }
      self.limited = !hasSecureInput && (limited || visible.count > Self.labelLimit)
      self.truncated = truncated
      self.hasSecureInput = hasSecureInput
      self.containsSecureFields = containsSecureFields || hasSecureInput
      self.exactTitle = hasSecureInput ? nil : title
    }

    /// Keep ordinary windows in native order. On busy screens give focus and
    /// nearby controls priority, with room for the captions that explain them.
    private static func prioritized(_ controls: [Control], in frame: CGRect) -> [Control] {
      guard controls.count > labelLimit else { return controls }
      let anchor = controls.first { $0.focused && valid($0.frame) }?.frame ?? frame
      let byDistance = controls.enumerated().map { index, target in
        let point = CGPoint(x: target.frame.midX, y: target.frame.midY)
        let distance =
          frame.contains(point)
          ? hypot(point.x - anchor.midX, point.y - anchor.midY) : CGFloat.infinity
        return (distance, index)
      }.sorted { $0 < $1 }
      var result: [Control] = []
      var actions: ArraySlice<Control> = []
      var captions: ArraySlice<Control> = []
      for (_, index) in byDistance {
        let target = controls[index]
        if target.focused {
          result.append(target)
        } else if target.enabled && target.actionable {
          actions.append(target)
        } else {
          captions.append(target)
        }
      }
      while !actions.isEmpty && !captions.isEmpty {
        result.append(contentsOf: actions.prefix(4))
        actions = actions.dropFirst(4)
        result.append(captions.removeFirst())
      }
      result.append(contentsOf: actions)
      result.append(contentsOf: captions)
      return result
    }

    var text: String {
      let labels = controls.map { control in
        let state = control.selected.map { $0 ? " (selected)" : " (off)" } ?? ""
        return control.label + state + (control.focused ? " (focused)" : "")
      }
      return String(labels.joined(separator: "\n").prefix(4096))
    }

    func matchesWindow(_ element: AXUIElement) -> Bool {
      window.map { CFEqual($0.element, element) } == true
    }

    func matchesFocus(_ element: AXUIElement?) -> Bool {
      guard window != nil else { return false }
      guard let element else { return focus == nil }
      return focus.map { CFEqual($0.element, element) } == true
    }

    func hasSameWindow(as other: Snapshot) -> Bool {
      guard pid == other.pid, app == other.app, process == other.process else { return false }
      if let window { return other.matchesWindow(window.element) }
      return other.window == nil && title == other.title && frame == other.frame
    }

    func sameView(as other: Snapshot) -> Bool {
      hasSameWindow(as: other) && !hasSecureInput && !other.hasSecureInput
        && frame == other.frame && title == other.title && exactTitle == other.exactTitle
    }

    /// Equality by title or by control label is insufficient for reacquisition.
    func reacquire(_ target: Control, from original: Snapshot) -> Int? {
      guard original.sameView(as: self), original.matchesFocus(focus?.element),
        !original.containsSecureFields, !original.truncated, !original.limited,
        !containsSecureFields, !truncated, !limited,
        let retained = target.reference,
        original.controls.contains(where: { $0.reference === retained }),
        original.unambiguous(target, forAction: true)
      else { return nil }
      let matches = controls.indices.filter {
        controls[$0].label == target.label && controls[$0].role == target.role
      }
      guard matches.count == 1, let index = matches.first, let actual = controls[index].reference,
        CFEqual(retained.element, actual.element), target.allowsRelayout(to: controls[index]),
        unambiguous(controls[index], forAction: true)
      else { return nil }
      return index
    }

    // Two independent "Play" buttons may be disambiguated by an index and highlight.
    // Refuse overlapping targets with the same label, even if the app reports both.
    func unambiguous(_ target: Control, forAction: Bool = true) -> Bool {
      let center = CGPoint(x: target.frame.midX, y: target.frame.midY)
      guard !hasSecureInput, !forAction || (target.enabled && target.actionable),
        valid(target.frame),
        frame.contains(center)
      else { return false }
      let overlaps: (Control) -> Bool = {
        (forAction ? ($0.actionable && $0.enabled) : $0.role == target.role)
          && $0.frame.contains(center)
          && $0.label.localizedCaseInsensitiveCompare(target.label) == .orderedSame
      }
      let matches = controls.filter(overlaps)
      return matches.count == 1 && matches[0].matchesAppearance(target)
        && !omitted.contains(where: overlaps)
    }
  }

  // Keep arbitrary document data out of the action surface. AXValue is requested
  // only for static readouts and the numeric state of a toggle, never an editor.
  struct Fields {
    let role: String
    var subrole: String?
    var title: String?
    var details: String?
    var placeholder: String?
    var frame: CGRect = .zero
    var hidden = false
    var protected = false
    var isEditable = false
    var enabled: Bool?
    var focused = false
    var selected: Bool?
    var identifier: String?
    var roleDescription: String?

    // A noninteractive group often has no AXEnabled attribute. It should not
    // block access to enabled descendants or count as an enabled target itself.
    var disabled: Bool { enabled == false }

    var secure: Bool {
      protected
        || [role, subrole ?? ""].contains {
          $0.localizedCaseInsensitiveContains("secure")
            || $0.localizedCaseInsensitiveContains("password")
        }
        || (editor && sensitiveLabel)
    }

    var sensitiveLabel: Bool {
      [details, placeholder, title].contains { isSensitive($0) }
    }

    var passiveDescendant: Bool {
      !hidden && !secure && !editor && !windowChrome
        && [kAXGroupRole, kAXStaticTextRole, kAXImageRole, kAXHeadingRole].contains(role)
    }

    // The OS controls are distinct from ordinary app buttons inside AXToolbar.
    var windowChrome: Bool {
      let systemControls = [
        kAXCloseButtonSubrole, kAXMinimizeButtonSubrole, kAXZoomButtonSubrole,
        kAXFullScreenButtonSubrole, kAXToolbarButtonSubrole, "AXWindowSharingButton",
        "AXWindowSharingMenuButton", "AXTitleBarButton", "AXWindowTitleButton",
        "AXTitleBar", "AXTitleBarGroup", "AXProxyIcon",
      ]
      if [role, subrole, identifier].contains(where: { systemControls.contains($0 ?? "") }) {
        return true
      }
      guard role == kAXButtonRole || role == kAXMenuButtonRole || role == kAXPopUpButtonRole
      else { return false }
      return [title, details, roleDescription, identifier].contains { text in
        guard let text else { return false }
        let name = text.lowercased().filter(\.isLetter)
        return name.contains("windowsharing")
          || [
            "sharethiswindow", "sharewindow", "stopsharingthiswindow",
            "minimizebutton", "zoombutton", "fullscreenbutton", "closewindowbutton",
          ].contains(name)
      }
    }

    // AppKit exposes NSSwitch as AXButton/AXSwitch. AXSelected may describe
    // list selection, so prefer the binary AXValue on known stateful controls.
    var readsToggleState: Bool {
      guard !editor, !secure, !hidden, !windowChrome else { return false }
      if [kAXRadioButtonRole, kAXCheckBoxRole, "AXSwitch", "AXToggle"].contains(role) {
        return true
      }
      guard role == kAXButtonRole else { return false }
      if [kAXSwitchSubrole, kAXToggleSubrole, "AXToggleButton", "AXSwitchButton"]
        .contains(subrole ?? "")
      {
        return true
      }
      return ["switch", "toggle", "toggle button", "switch button"]
        .contains(roleDescription?.lowercased() ?? "")
    }

    mutating func applyToggleState(_ value: CFTypeRef?) {
      guard readsToggleState, let value else { return }
      if let number = value as? NSNumber {
        // Mixed state is unknown, never "on" just because the number is nonzero.
        selected = number == 0 ? false : number == 1 ? true : nil
      } else if let literal = value as? String {
        switch literal.lowercased() {
        case "1", "true", "on": selected = true
        case "0", "false", "off": selected = false
        default: selected = nil
        }
      }
    }

    var editor: Bool {
      isEditable
        || [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole, "AXSearchField"]
          .contains(role)
    }

    var readout: Bool {
      !editor && [kAXStaticTextRole, kAXHeadingRole, kAXValueIndicatorRole].contains(role)
    }

    var pressable: Bool {
      !editor
        && [
          kAXButtonRole, kAXRadioButtonRole, kAXCheckBoxRole, kAXMenuButtonRole,
          kAXPopUpButtonRole, kAXDisclosureTriangleRole, kAXMenuItemRole, kAXColorWellRole,
          kAXRowRole, kAXCellRole, "AXListItem", "AXLink", "AXTab", "AXSwitch", "AXToggle",
        ].contains(role)
    }

    // Rows, table cells and custom links can contain several independent
    // actions. Keep walking them even when their parent exposes AXPress.
    var traverseChildren: Bool {
      !editor && !readout
        && (!pressable || [kAXRowRole, kAXCellRole, "AXListItem", "AXLink"].contains(role))
    }

    func control(value: String? = nil, supportsAction: Bool = false) -> Control? {
      guard !hidden, !secure, !windowChrome, valid(frame), editor || readout || pressable,
        !sensitiveLabel, !readout || !isSensitive(value)
      else { return nil }
      let labels: [String?]
      if editor {
        let fallback = role == kAXTextAreaRole ? "Text area" : "Text field"
        labels = [placeholder, details, subrole == kAXSearchFieldSubrole ? "Search" : fallback]
      } else {
        labels = [readout ? value : nil, title, details]
      }
      for case let raw? in labels {
        guard let label = clean(raw) else { continue }
        var target = Control(
          label: label, role: role, frame: frame, enabled: enabled ?? readout,
          actionable: enabled == true && (pressable || editor) && supportsAction, focused: focused,
          editable: editor, selected: selected)
        target.subrole = subrole
        target.exactLabel = raw
        return target
      }
      return nil
    }
  }

  /// A protected node never contributes text, descendants, or an action. A protected
  /// focus invalidates every control already collected in this observation.
  struct Privacy {
    private(set) var blocked = false
    private(set) var containsSecureFields = false

    mutating func permits(_ info: Fields, readout: String? = nil) -> Bool {
      guard !blocked, !info.hidden, !info.windowChrome else { return false }
      // Containers may label a group of otherwise unmarked values.
      if info.sensitiveLabel { containsSecureFields = true }
      if info.secure || ((info.pressable || info.readout) && info.sensitiveLabel)
        || (info.readout && isSensitive(readout))
      {
        containsSecureFields = true
        if info.focused && info.secure { blocked = true }
        return false
      }
      return true
    }
  }

  private static func valid(_ frame: CGRect) -> Bool {
    frame.width > 0 && frame.height > 0 && !frame.isInfinite && frame.origin.x.isFinite
      && frame.origin.y.isFinite
      && frame.width.isFinite && frame.height.isFinite
  }

  private static let sensitive = try! NSRegularExpression(
    pattern: [
      #"\b(?:passwords?|passcode|passphrase|one[ -]?time (?:code|pin)|verification code)\b"#,
      #"\b(?:recovery (?:key|phrase|code)|seed phrase|api[ _-]?key|private key)\b"#,
      #"\b(?:access[ _-]?token|bearer|cvv|cvc|security code|secret|otp)\b"#,
      #"(?:sk-|gh[pousr]_|github_pat_|xox[baprs]-)\S{6,}"#,
      #"(?:\d[ -]?){13,19}|[A-Za-z0-9_+/=-]{32,}|[•●]{3,}"#,
    ].joined(separator: "|"), options: .caseInsensitive)

  static func isSensitive(_ text: String?) -> Bool {
    guard let text else { return false }
    return text.utf8.count > 4096
      || sensitive.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
  }

  static func clean(_ text: String?) -> String? {
    guard let text, !isSensitive(text) else { return nil }
    let label = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    guard !label.isEmpty, label.rangeOfCharacter(from: .controlCharacters) == nil else {
      return nil
    }
    return String(label.prefix(200))
  }

  static func bound(_ element: AXUIElement, pid: pid_t) throws {
    try Task.checkCancellation()
    var owner: pid_t = 0
    guard AXUIElementGetPid(element, &owner) == .success, owner == pid,
      AXUIElementSetMessagingTimeout(element, 0.12) == .success
    else { throw Failure("The control is no longer in this app.") }
  }

  static func attribute(_ element: AXUIElement, _ key: String) throws -> CFTypeRef? {
    var value: CFTypeRef?
    let status = AXUIElementCopyAttributeValue(element, key as CFString, &value)
    if status == .attributeUnsupported || status == .noValue { return nil }
    guard status == .success else { throw Failure("The app stopped responding. Try again.") }
    return value
  }

  static func related(_ element: AXUIElement, _ key: String) throws -> AXUIElement? {
    guard let object = try attribute(element, key) else { return nil }
    guard CFGetTypeID(object) == AXUIElementGetTypeID() else {
      throw Failure("The app returned an invalid Accessibility element.")
    }
    return (object as! AXUIElement)
  }

  static func ignoresMissingSubrole(_ error: AXError, key: String, role: String?, editable: Bool)
    -> Bool
  {
    error == .failure && key == kAXSubroleAttribute && role == kAXButtonRole && !editable
  }

  static func fields(_ node: AXUIElement) throws -> Fields {
    let keys = [
      kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute,
      kAXPlaceholderValueAttribute, kAXPositionAttribute, kAXSizeAttribute, kAXHiddenAttribute,
      "AXProtectedContent", kAXIsEditableAttribute, kAXEnabledAttribute, kAXFocusedAttribute,
      kAXSelectedAttribute, kAXIdentifierAttribute, kAXRoleDescriptionAttribute,
    ]
    var result: CFArray?
    guard AXUIElementCopyMultipleAttributeValues(node, keys as CFArray, [], &result) == .success,
      let result, CFArrayGetCount(result) == keys.count
    else { throw Failure("Couldn’t inspect the current window.") }
    let values = result as [AnyObject]
    for (index, value) in values.enumerated() where CFGetTypeID(value) == AXValueGetTypeID() {
      let wrapped = value as! AXValue
      guard AXValueGetType(wrapped) == .axError else { continue }
      var error = AXError.failure
      guard AXValueGetValue(wrapped, .axError, &error) else {
        throw Failure("The window changed during inspection.")
      }
      // Some SwiftUI toolbar buttons advertise AXSubrole but return AXError.failure
      // when it is unset. Only this optional attribute of a non-editor can be absent.
      if ignoresMissingSubrole(
        error, key: keys[index], role: values[0] as? String,
        editable: values[9] as? Bool == true)
      {
        continue
      }
      guard error == .attributeUnsupported || error == .noValue else {
        throw Failure("The window changed during inspection.")
      }
    }
    guard let role = values[0] as? String else { throw Failure("Missing control role.") }
    return Fields(
      role: role, subrole: values[1] as? String, title: values[2] as? String,
      details: values[3] as? String, placeholder: values[4] as? String,
      frame: Accessibility.rect(values[5], values[6]) ?? .zero,
      hidden: values[7] as? Bool == true, protected: values[8] as? Bool == true,
      isEditable: values[9] as? Bool == true, enabled: values[10] as? Bool,
      focused: values[11] as? Bool == true, selected: values[12] as? Bool,
      identifier: values[13] as? String, roleDescription: values[14] as? String)
  }

  // Some controls omit AXFocused even though the application identifies the
  // element as its focus. Recheck the same identity when validating an action.
  private static func fields(_ node: AXUIElement, in snapshot: Snapshot) throws -> Fields {
    var info = try fields(node)
    if snapshot.matchesFocus(node) { info.focused = true }
    return info
  }

  private static func readControl(
    _ node: AXUIElement, _ attributes: Fields, pid: pid_t, privacy: inout Privacy
  ) throws -> Control? {
    var info = attributes
    guard info.pressable || info.editor || info.readout, privacy.permits(info) else { return nil }
    var supportsAction = false
    var readout: String?
    if info.readout {
      let object = try attribute(node, kAXValueAttribute)
      readout = object as? String ?? (object as? NSNumber)?.stringValue
      guard privacy.permits(info, readout: readout) else { return nil }
    } else if info.editor {
      var writable = DarwinBoolean(false)
      supportsAction =
        AXUIElementIsAttributeSettable(
          node, kAXFocusedAttribute as CFString, &writable) == .success && writable.boolValue
    } else if info.pressable {
      // WebKit can put the accessible link text on a single static child. Bind the
      // action to its parent link, and obtain the same caption again at review.
      if clean(info.title) == nil && clean(info.details) == nil {
        var partial = false
        let children = try children(of: node, remaining: 1, truncated: &partial)
        guard !partial, let child = children.first else { return nil }
        try bound(child, pid: pid)
        let caption = try fields(child)
        guard privacy.permits(caption), caption.readout, caption.frame.intersects(info.frame),
          let parent = try related(child, kAXParentAttribute), CFEqual(node, parent),
          let text = try readControl(child, caption, pid: pid, privacy: &privacy)
        else { return nil }
        info.details = text.exactLabel
      }
      var actions: CFArray?
      supportsAction =
        AXUIElementCopyActionNames(node, &actions) == .success
        && (actions as? [String])?.contains(kAXPressAction) == true
      if info.readsToggleState {
        info.applyToggleState(try attribute(node, kAXValueAttribute))
      }
    }
    var control = info.control(value: readout, supportsAction: supportsAction)
    control?.reference = Reference(node)
    return control
  }

  @MainActor
  private static func foreground(_ pid: pid_t) throws -> Process {
    try Task.checkCancellation()
    guard pid > 0, pid != getpid(), let app = NSWorkspace.shared.frontmostApplication,
      app.processIdentifier == pid, app.isActive, app.isFinishedLaunching, !app.isHidden,
      !app.isTerminated, let name = app.localizedName,
      Bundle.main.bundleIdentifier == nil || app.bundleIdentifier != Bundle.main.bundleIdentifier
    else { throw Failure("Bring the app you want to use to the front.") }
    guard AXIsProcessTrusted() else {
      throw Failure("Allow OpenSkyDive in System Settings → Privacy & Security → Accessibility.")
    }
    return Process(
      name: name, bundleID: app.bundleIdentifier?.lowercased() ?? "", launched: app.launchDate)
  }

  private static func windowState(pid: pid_t, app: Process) throws -> Snapshot {
    let application = AXUIElementCreateApplication(pid)
    try bound(application, pid: pid)
    guard let window = try related(application, kAXFocusedWindowAttribute) else {
      throw Failure("Bring a window to the front.")
    }
    try bound(window, pid: pid)
    let windowFields = try fields(window)
    var displays: UInt32 = 0
    guard !windowFields.hidden, valid(windowFields.frame),
      try attribute(window, kAXMinimizedAttribute) as? Bool != true,
      CGGetDisplaysWithRect(windowFields.frame, 1, nil, &displays) == .success, displays > 0
    else {
      throw Failure("Bring a visible window to the front.")
    }
    let focus = try related(application, kAXFocusedUIElementAttribute)
    var secure =
      app.protected || IsSecureEventInputEnabled() || windowFields.secure
      || isSensitive(windowFields.title)
    if let focus, !secure {
      try bound(focus, pid: pid)
      secure = try fields(focus).secure
    }
    // The previously focused window remains queryable after an app loses focus.
    guard try attribute(application, kAXFrontmostAttribute) as? Bool == true,
      let latest = try related(application, kAXFocusedWindowAttribute), CFEqual(window, latest)
    else { throw Failure("The foreground window changed.") }
    var snapshot = Snapshot(
      pid: pid, app: app.name, title: secure ? "" : clean(windowFields.title) ?? "",
      frame: windowFields.frame, hasSecureInput: secure)
    snapshot.process = app
    // The display title may be shortened or whitespace-normalized. It isn't an identity.
    snapshot.exactTitle = secure ? nil : windowFields.title
    snapshot.window = Reference(window)
    snapshot.focus = focus.map(Reference.init)
    return snapshot
  }

  private static func children(
    of element: AXUIElement, remaining: Int, truncated: inout Bool
  ) throws -> [AXUIElement] {
    // SwiftUI containers can report an empty visible-children list while
    // exposing their complete, on-screen controls through AXChildren.
    for name in [kAXChildrenAttribute, kAXVisibleChildrenAttribute] {
      try Task.checkCancellation()
      var count = 0
      let status = AXUIElementGetAttributeValueCount(element, name as CFString, &count)
      if status == .attributeUnsupported || status == .noValue { continue }
      guard status == .success else { throw Failure("Couldn’t count controls.") }
      if count == 0 { continue }
      if count > remaining { truncated = true }
      let length = min(count, remaining)
      guard length > 0 else { return [] }
      var array: CFArray?
      guard
        AXUIElementCopyAttributeValues(element, name as CFString, 0, length, &array)
          == .success, let nodes = array as? [AXUIElement], nodes.count == length
      else { throw Failure("The list of controls changed.") }
      return nodes
    }
    return []
  }

  static func observe(pid: pid_t) async throws -> Snapshot {
    let app = try await foreground(pid)
    let start = try windowState(pid: pid, app: app)
    guard let window = start.window, !start.hasSecureInput else { return start }
    let deadline = ContinuousClock.now + .milliseconds(1500)
    var truncated = false
    var privacy = Privacy()
    var controls: [Control] = []
    var queue = [(window.element, start.frame)]
    var index = 0
    while index < queue.count {
      try Task.checkCancellation()
      guard ContinuousClock.now < deadline else {
        truncated = true
        break
      }
      let (node, clip) = queue[index]
      index += 1
      do {
        try bound(node, pid: pid)
        let info = try fields(node, in: start)
        guard privacy.permits(info) else {
          if privacy.blocked { break }
          continue
        }
        if valid(info.frame), clip.intersects(info.frame),
          let control = try readControl(node, info, pid: pid, privacy: &privacy)
        {
          controls.append(control)
        }
        // An editor can expose its contents again as AXStaticText descendants.
        guard info.traverseChildren else { continue }
        let childClip =
          info.role == kAXScrollAreaRole && valid(info.frame)
          ? clip.intersection(info.frame) : clip
        guard !childClip.isEmpty else { continue }
        let nodes = try children(of: node, remaining: 640 - queue.count, truncated: &truncated)
        queue.append(contentsOf: nodes.map { ($0, childClip) })
      } catch is Failure {
        truncated = true
      }
    }
    let finish = try windowState(pid: pid, app: app)
    guard try await foreground(pid) == app else { throw Failure("The app changed.") }
    if finish.hasSecureInput { return finish }
    guard start.sameView(as: finish), start.matchesFocus(finish.focus?.element)
    else { throw Failure("Focus changed. Ask again in the window you want to use.") }
    let blocked = privacy.blocked || (privacy.containsSecureFields && !safeFocus(in: finish))
    var snapshot = Snapshot(
      pid: pid, app: app.name, title: finish.title, frame: finish.frame,
      controls: controls, truncated: truncated, hasSecureInput: blocked,
      containsSecureFields: privacy.containsSecureFields)
    snapshot.process = app
    snapshot.exactTitle = blocked ? nil : finish.exactTitle
    snapshot.window = window
    snapshot.focus = finish.focus
    return snapshot
  }

  static func isCurrent(_ snapshot: Snapshot) async -> Bool {
    guard snapshot.window != nil, !snapshot.hasSecureInput,
      let app = try? await foreground(snapshot.pid), app == snapshot.process,
      let now = try? windowState(pid: snapshot.pid, app: app)
    else { return false }
    return snapshot.sameView(as: now) && snapshot.matchesFocus(now.focus?.element)
      && (!snapshot.containsSecureFields || safeFocus(in: now)) && !Task.isCancelled
  }

  /// Guidance can point at disabled items and read-only labels. It still requires
  /// the exact observed element to be visible, unchanged and unobstructed.
  static func isCurrent(_ control: Control, in snapshot: Snapshot) async -> Bool {
    (try? await validate(control, in: snapshot, forAction: false)) != nil
  }

  // The pointer can be on a floating panel or a different document with
  // overlapping bounds. Discard it unless the hit belongs to this window.
  static func containsPointer(_ point: CGPoint, in view: Snapshot) async -> Bool {
    guard point.x.isFinite, point.y.isFinite, view.frame.contains(point),
      !view.hasSecureInput, !view.containsSecureFields, !view.truncated, !view.limited,
      !Task.isCancelled
    else { return false }
    var hit: AXUIElement?
    guard
      AXUIElementCopyElementAtPosition(
        AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &hit) == .success,
      let hit, (try? bound(hit, pid: view.pid)) != nil,
      let info = try? fields(hit), !info.hidden, !info.secure, !info.windowChrome
    else { return false }
    return view.matchesWindow(hit) || (try? verifyPath(hit, in: view, purpose: .point)) != nil
  }

  private enum Inspection { case focus, point, activate }

  private static func safeFocus(in snapshot: Snapshot) -> Bool {
    guard let focus = snapshot.focus, !snapshot.matchesWindow(focus.element) else { return true }
    return (try? verifyPath(focus.element, in: snapshot, purpose: .focus)) != nil
  }

  // A web link may hit its text or icon. Only climb through passive descendants,
  // never across another interactive control, a window or a process boundary.
  private static func verifyHit(
    _ target: AXUIElement, frame: CGRect, pid: pid_t, forAction: Bool
  ) throws {
    var hit: AXUIElement?
    let point = CGPoint(x: frame.midX, y: frame.midY)
    var displays: UInt32 = 0
    guard CGGetDisplaysWithPoint(point, 1, nil, &displays) == .success, displays > 0,
      AXUIElementCopyElementAtPosition(
        AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &hit
      ) == .success
    else { throw Failure("The target is covered. Bring it into view.") }
    for _ in 0..<6 {
      guard let node = hit else { break }
      try bound(node, pid: pid)
      if CFEqual(node, target) { return }
      let info = try fields(node)
      guard info.passiveDescendant, !forAction || !info.disabled else { break }
      var actions: CFArray?
      let status = AXUIElementCopyActionNames(node, &actions)
      guard status == .success || status == .noValue || status == .actionUnsupported,
        (actions as? [String])?.contains(kAXPressAction) != true
      else { break }
      hit = try related(node, kAXParentAttribute)
    }
    throw Failure("The target is covered or has moved. Ask again.")
  }

  // A retained element can be reparented while its label and geometry stay the same.
  // Reject secure/hidden ancestors and never fall back to a similarly named element.
  private static func verifyPath(
    _ target: AXUIElement, in snapshot: Snapshot, purpose: Inspection
  ) throws {
    let deadline = ContinuousClock.now + .milliseconds(400)
    var node = target
    for _ in 0..<40 {
      guard ContinuousClock.now < deadline, let parent = try related(node, kAXParentAttribute)
      else {
        break
      }
      try bound(parent, pid: snapshot.pid)
      if snapshot.matchesWindow(parent) { return }
      let info = try fields(parent)
      guard !info.hidden, !info.secure, !info.windowChrome,
        purpose != .activate || !info.disabled, purpose == .focus || !info.editor,
        info.role != kAXWindowRole, info.role != kAXApplicationRole
      else { break }
      node = parent
    }
    throw Failure("Couldn’t verify an unobstructed control in the original window.")
  }

  /// This signal is raised only while inspecting the retained AX handle. A
  /// failed AX call, lost focus or obstructed hit is always a terminal error.
  struct Relayout: Error {
    let original: Control
  }

  private static func validate(
    _ control: Control, in snapshot: Snapshot, forAction: Bool = true
  ) async throws -> Reference {
    try Task.checkCancellation()
    guard let target = control.reference,
      snapshot.controls.contains(where: { $0.reference === target }),
      snapshot.unambiguous(control, forAction: forAction), await isCurrent(snapshot)
    else { throw Failure("This control is no longer available. Ask again.") }
    let node = target.element
    try bound(node, pid: snapshot.pid)
    try verifyPath(node, in: snapshot, purpose: forAction ? .activate : .point)
    var privacy = Privacy()
    guard let window = try related(node, kAXWindowAttribute), snapshot.matchesWindow(window),
      let current = try readControl(
        node, fields(node, in: snapshot), pid: snapshot.pid, privacy: &privacy)
    else { throw Failure("The control changed. Ask again before continuing.") }
    let changed = forAction ? !control.matchesTarget(current) : !control.matchesAppearance(current)
    if changed {
      guard forAction, !snapshot.containsSecureFields, !snapshot.truncated, !snapshot.limited,
        control.allowsRelayout(to: current), snapshot.frame.contains(current.frame)
      else { throw Failure("The control changed. Ask again before continuing.") }
    }
    try verifyHit(node, frame: current.frame, pid: snapshot.pid, forAction: forAction)
    guard await isCurrent(snapshot), !IsSecureEventInputEnabled()
    else { throw Failure("Window or keyboard focus changed.") }
    try Task.checkCancellation()
    if changed { throw Relayout(original: control) }
    return target
  }

  static func prepare(_ control: Control, in snapshot: Snapshot) async throws
    -> DesktopActions.Ticket
  {
    _ = try await validate(control, in: snapshot)
    return await DesktopActions.Ticket(frame: control.frame) { sending in
      let target = try await validate(control, in: snapshot)
      try Task.checkCancellation()
      guard Accessibility.frontmostPID() == snapshot.pid else {
        throw Failure("The active app changed.")
      }
      sending()
      try await dispatch(target, editable: control.editable)
    }
  }

  private static func dispatch(_ target: Reference, editable: Bool) async throws {
    let modifiers: CGEventFlags = [
      .maskCommand, .maskControl, .maskAlternate, .maskShift, .maskSecondaryFn,
    ]
    guard AXIsProcessTrusted(), !IsSecureEventInputEnabled(),
      CGEventSource.flagsState(.hidSystemState).intersection(modifiers).isEmpty,
      !CGEventSource.buttonState(.hidSystemState, button: .left),
      !CGEventSource.buttonState(.hidSystemState, button: .right)
    else { throw Failure("Release the held keys or mouse button before continuing.") }
    try Task.checkCancellation()
    let result =
      editable
      ? AXUIElementSetAttributeValue(
        target.element, kAXFocusedAttribute as CFString, kCFBooleanTrue)
      : AXUIElementPerformAction(target.element, kAXPressAction as CFString)
    guard result == .success else {
      throw Failure("Couldn’t confirm the result. Check the app before trying again.")
    }
  }
}
