import ApplicationServices
import Foundation

enum WindowContextChecks {
  // Synthetic observations deliberately have no AX handle. These tests never read or
  // act on a real desktop and don't require Accessibility or Screen Recording access.
  static func run() throws {
    precondition(
      WindowContext.ignoresMissingSubrole(
        .failure, key: "AXSubrole", role: "AXButton", editable: false))
    for (key, role, editable) in [
      ("AXProtectedContent", "AXButton", false),
      ("AXSubrole", "AXTextField", false), ("AXSubrole", "AXButton", true),
    ] {
      precondition(
        !WindowContext.ignoresMissingSubrole(.failure, key: key, role: role, editable: editable))
    }
    precondition(
      !WindowContext.ignoresMissingSubrole(
        .cannotComplete, key: "AXSubrole", role: "AXButton", editable: false))

    typealias Fields = WindowContext.Fields
    typealias Snapshot = WindowContext.Snapshot
    typealias Control = WindowContext.Control
    let window = CGRect(x: -400, y: 40, width: 400, height: 600)
    let bounds = CGRect(x: -300, y: 100, width: 100, height: 28)
    let other = bounds.offsetBy(dx: 0, dy: 80)
    let display = Fields(role: kAXStaticTextRole, title: "Display", frame: bounds)
    let result = display.control(value: "  921\n", supportsAction: true)
    precondition(result?.label == "921" && result?.actionable == false)
    precondition(display.control(value: nil)?.label == "Display")
    precondition(Fields(role: "AXWebArea", title: "Page", frame: bounds).control() == nil)

    for role in [kAXTextAreaRole, kAXTextFieldRole, kAXComboBoxRole, "AXSearchField"] {
      var field = Fields(
        role: role, title: "Previous input", details: "Message", placeholder: "Write here",
        frame: bounds, enabled: true, focused: true)
      let target = field.control(value: "Private text", supportsAction: true)
      precondition(
        target?.editable == true && target?.focused == true && target?.actionable == true)
      precondition(target?.label == "Write here")
      field.placeholder = nil
      precondition(field.control(value: "Private text")?.label == "Message")
      field.details = nil
      precondition(field.control(value: "Private text")?.label.hasPrefix("Text") == true)
      field.subrole = kAXSecureTextFieldSubrole
      precondition(
        field.secure && field.control(value: "Private text", supportsAction: true) == nil)
    }
    for role in [kAXRowRole, kAXCellRole, "AXListItem", "AXLink", kAXScrollAreaRole, kAXGroupRole] {
      precondition(Fields(role: role, frame: bounds).traverseChildren)
    }
    for role in [
      kAXTextFieldRole, kAXTextAreaRole, kAXStaticTextRole, kAXCheckBoxRole, kAXButtonRole,
    ] {
      precondition(!Fields(role: role, frame: bounds).traverseChildren)
    }
    precondition(WindowContext.EditorIdentity(Snapshot(pid: 1, app: "Test", controls: [])) == nil)

    let embedded = Fields(
      role: kAXStaticTextRole, title: "Draft", frame: bounds, isEditable: true)
    precondition(embedded.editor && !embedded.readout)
    precondition(embedded.control(value: "Private text")?.label == "Text field")
    let password = Fields(role: kAXTextFieldRole, placeholder: "Password", frame: bounds)
    precondition(password.secure && password.control() == nil)
    var privateView = Fields(role: kAXGroupRole, frame: bounds, protected: true)
    precondition(privateView.secure && !privateView.disabled)
    privateView.enabled = false
    precondition(privateView.disabled)
    for secret in [
      "Password: abc", "API_KEY=123", "Your verification code is 222111", "Bearer abc",
      "••••", "4111 1111 1111 1111", "sk-abcdefghij", "ghp_abcdefghi", "a\u{202e}b",
    ] {
      precondition(WindowContext.clean(secret) == nil)
    }
    precondition(WindowContext.clean("  Café\n 🏖  ") == "Café 🏖")
    precondition(WindowContext.clean(String(repeating: "word ", count: 200))?.count == 200)

    for role in [
      kAXButtonRole, kAXMenuButtonRole, kAXPopUpButtonRole, kAXRadioButtonRole,
      kAXCheckBoxRole, kAXDisclosureTriangleRole, "AXTab", "AXLink", "AXSwitch",
      kAXRowRole, kAXCellRole, "AXListItem",
    ] {
      var info = Fields(role: role, title: "Play", frame: bounds, enabled: true)
      precondition(info.control(supportsAction: true)?.actionable == true)
      precondition(info.control()?.actionable == false)
      info.enabled = nil
      precondition(info.control(supportsAction: true)?.actionable == false)
      info.enabled = false
      precondition(info.control(supportsAction: true)?.actionable == false)
      info.hidden = true
      precondition(info.control(supportsAction: true) == nil)
      info.hidden = false
      info.frame = .zero
      precondition(info.control(supportsAction: true) == nil)
    }

    let button = Control(label: "Play", role: kAXButtonRole, frame: bounds, actionable: true)
    let second = Control(label: "Play", role: kAXButtonRole, frame: other, actionable: true)
    let snapshot = Snapshot(
      pid: 9, app: "Player", title: "Music", frame: window, controls: [button, second])
    precondition(snapshot.unambiguous(button) && snapshot.unambiguous(second))
    precondition(snapshot.hasSameWindow(as: snapshot) && snapshot.sameView(as: snapshot))
    precondition(
      !snapshot.hasSameWindow(as: Snapshot(pid: 10, app: "Player", title: "Music", frame: window)))
    precondition(
      !snapshot.hasSameWindow(as: Snapshot(pid: 9, app: "Player", title: "Other", frame: window)))
    precondition(
      !snapshot.sameView(as: Snapshot(pid: 9, app: "Finder", title: "Music", frame: window)))
    precondition(
      !snapshot.sameView(
        as: Snapshot(
          pid: 9, app: "Player", title: "Music", frame: window.offsetBy(dx: 2, dy: 0))))
    precondition(
      !snapshot.sameView(
        as: Snapshot(
          pid: 9, app: "Player", title: "Music", frame: window, hasSecureInput: true)))
    precondition(!snapshot.matchesFocus(nil))
    let overlap = Snapshot(pid: 9, app: "Player", frame: window, controls: [button, button])
    precondition(!overlap.unambiguous(button))
    precondition(button.matchesTarget(button))
    let prefix = String(repeating: "Track ", count: 40)
    var track = Fields(role: "AXLink", title: prefix + "A", frame: bounds, enabled: true)
    let previous = track.control(supportsAction: true)!
    track.title = prefix + "B"
    let changedTitle = track.control(supportsAction: true)!
    precondition(previous.label == changedTitle.label && !previous.matchesTarget(changedTitle))
    track.title = prefix + "A"
    track.subrole = "AXTab"
    precondition(!previous.matchesTarget(track.control(supportsAction: true)!))
    for changed in [
      second,
      Control(label: "Pause", role: kAXButtonRole, frame: bounds, actionable: true),
      Control(label: "Play", role: "AXLink", frame: bounds, actionable: true),
      Control(label: "Play", role: kAXButtonRole, frame: bounds, enabled: false, actionable: true),
      Control(label: "Play", role: kAXButtonRole, frame: bounds, actionable: false),
      Control(label: "Play", role: kAXButtonRole, frame: bounds, actionable: true, focused: true),
      Control(label: "Play", role: kAXButtonRole, frame: bounds, actionable: true, selected: true),
      Control(label: "Play", role: kAXButtonRole, frame: bounds, actionable: true, editable: true),
    ] {
      precondition(!button.matchesTarget(changed))
    }
    let longCaption = Control(
      label: "Open the navigation menu in the current window", role: kAXStaticTextRole)
    let long = Snapshot(
      pid: 9, app: "Player", controls: Array(repeating: longCaption, count: 1000), truncated: true)
    precondition(long.truncated && long.limited && long.text.count == 4096)

    // On a login page only the password and its revealing controls are omitted.
    // Once focus enters that field the entire observation must be discarded.
    var privacy = WindowContext.Privacy()
    let email = Fields(role: kAXTextFieldRole, placeholder: "Email", frame: bounds, enabled: true)
    var locked = Fields(
      role: kAXTextFieldRole, subrole: kAXSecureTextFieldSubrole, frame: other, enabled: true)
    let reveal = Fields(role: kAXButtonRole, title: "Show password", details: "Show", frame: other)
    let help = Fields(role: "AXLink", title: "Help", frame: other, enabled: true)
    precondition(privacy.permits(email) && !privacy.containsSecureFields)
    precondition(!privacy.permits(locked) && !privacy.permits(reveal))
    precondition(!privacy.blocked && privacy.containsSecureFields && privacy.permits(help))
    precondition(
      locked.control(supportsAction: true) == nil && reveal.control(supportsAction: true) == nil)
    let permitted = [email, locked, reveal, help].compactMap { $0.control(supportsAction: true) }
    let form = Snapshot(
      pid: 3, app: "Browser", title: "Account", frame: window, controls: permitted,
      hasSecureInput: privacy.blocked, containsSecureFields: privacy.containsSecureFields)
    precondition(form.containsSecureFields && !form.hasSecureInput)
    precondition(form.text == "Email\nHelp" && form.unambiguous(permitted[1]))
    locked.focused = true
    precondition(!privacy.permits(locked) && privacy.blocked && !privacy.permits(help))
    let blocked = Snapshot(
      pid: 3, app: "Browser", title: "Account", frame: window, controls: permitted,
      hasSecureInput: privacy.blocked)
    precondition(blocked.hasSecureInput && blocked.containsSecureFields)
    precondition(blocked.title.isEmpty && blocked.text.isEmpty && blocked.controls.isEmpty)
    precondition(!blocked.unambiguous(permitted[0]) && !blocked.sameView(as: form))
    var groupPrivacy = WindowContext.Privacy()
    let group = Fields(role: "AXGroup", title: "Verification code", frame: bounds)
    precondition(groupPrivacy.permits(group))
    precondition(groupPrivacy.containsSecureFields && !groupPrivacy.blocked)
    var readoutPrivacy = WindowContext.Privacy()
    precondition(!readoutPrivacy.permits(display, readout: "API key: abc"))
    precondition(readoutPrivacy.containsSecureFields && !readoutPrivacy.blocked)
    precondition(display.control(value: "API key: abc") == nil)
    precondition(display.passiveDescendant && !email.passiveDescendant && !locked.passiveDescendant)
    precondition(!privateView.passiveDescendant && !help.passiveDescendant)

    checkSwitches(in: bounds)
    checkWindowControls(in: bounds)
    checkGuidance(in: window, bounds: bounds)
    checkBusyWindow()
  }

  private static func checkBusyWindow() {
    typealias Control = WindowContext.Control
    typealias Snapshot = WindowContext.Snapshot
    let frame = CGRect(x: 0, y: 0, width: 1200, height: 800)
    let controls = (0..<160).map { index in
      Control(
        label: "Track \(index)", role: kAXButtonRole,
        frame: CGRect(x: 10 + (index % 10) * 65, y: 10 + (index / 10) * 35, width: 60, height: 28),
        actionable: true)
    }
    let captions = (0..<36).map { index in
      Control(label: "Caption \(index)", role: kAXStaticTextRole, frame: controls[index].frame)
    }
    let focus = Control(
      label: "Search", role: kAXTextFieldRole,
      frame: CGRect(x: 900, y: 700, width: 160, height: 26), actionable: true, focused: true,
      editable: true)
    let next = Control(
      label: "Find next", role: kAXButtonRole,
      frame: CGRect(x: 1070, y: 700, width: 88, height: 26), actionable: true)
    let caption = Control(
      label: "3 matches", role: kAXStaticTextRole,
      frame: CGRect(x: 935, y: 730, width: 100, height: 24))
    let all = controls + captions + [caption, next, focus]
    let busy = Snapshot(pid: 9, app: "Player", frame: frame, controls: all)
    precondition(!busy.truncated && busy.limited && busy.controls.count == 96)
    precondition(busy.controls.first?.focused == true && busy.controls[1].label == next.label)
    precondition(busy.controls.prefix(6).contains { $0.label == caption.label })
    precondition(busy.unambiguous(next) && busy.unambiguous(caption, forAction: false))
    precondition(!busy.unambiguous(controls[0]))
    let again = Snapshot(pid: 9, app: "Player", frame: frame, controls: all)
    precondition(busy.controls.map(\.label) == again.controls.map(\.label))
    let exact = Snapshot(pid: 9, app: "Player", frame: frame, controls: Array(all.prefix(96)))
    precondition(!exact.truncated && !exact.limited && exact.controls[0].label == controls[0].label)
    let interrupted = Snapshot(
      pid: 9, app: "Player", frame: frame,
      controls: [focus], truncated: true)
    precondition(interrupted.truncated && !interrupted.limited)

    // An omitted overlapping copy still invalidates the target that was kept.
    let first = controls[0]
    let sameArea = (0..<95).map { index in
      Control(label: "Other \(index)", role: kAXButtonRole, frame: first.frame, actionable: true)
    }
    let overlap = Snapshot(
      pid: 9, app: "Player", frame: frame,
      controls: [first] + sameArea + [first])
    precondition(overlap.controls.filter { $0.label == first.label }.count == 1)
    precondition(!overlap.unambiguous(first) && !overlap.unambiguous(first, forAction: false))

    // Encountering a credential after the model's label limit still blocks images.
    var privacy = WindowContext.Privacy()
    let late = WindowContext.Fields(
      role: kAXTextFieldRole, subrole: kAXSecureTextFieldSubrole,
      frame: next.frame)
    precondition(!privacy.permits(late))
    let sensitive = Snapshot(
      pid: 9, app: "Player", frame: frame, controls: all,
      containsSecureFields: privacy.containsSecureFields)
    precondition(sensitive.limited && !sensitive.truncated && sensitive.containsSecureFields)
    let blocked = Snapshot(pid: 9, app: "Player", frame: frame, controls: all, hasSecureInput: true)
    precondition(blocked.controls.isEmpty && !blocked.limited && blocked.text.isEmpty)
  }

  private static func checkSwitches(in frame: CGRect) {
    typealias Fields = WindowContext.Fields
    for subrole in [kAXSwitchSubrole, kAXToggleSubrole, "AXSwitchButton", "AXToggleButton"] {
      var toggle = Fields(
        role: kAXButtonRole, subrole: subrole, title: "Admission", frame: frame, enabled: true)
      precondition(toggle.readsToggleState)
      toggle.applyToggleState(NSNumber(value: 0))
      let off = toggle.control(supportsAction: true)!
      precondition(off.actionable && off.selected == false)
      toggle.applyToggleState(kCFBooleanTrue)
      let on = toggle.control(supportsAction: true)!
      precondition(on.selected == true && !off.matchesTarget(on) && !off.matchesAppearance(on))
      toggle.applyToggleState("off" as CFString)
      precondition(off.matchesTarget(toggle.control(supportsAction: true)!))
      toggle.applyToggleState(NSNumber(value: 2))
      precondition(toggle.selected == nil)
      toggle.applyToggleState("unrecognized text" as CFString)
      precondition(toggle.selected == nil)
    }
    let described = Fields(role: kAXButtonRole, frame: frame, roleDescription: "switch")
    precondition(described.readsToggleState)
    for var field in [
      Fields(role: kAXButtonRole, title: "Add", frame: frame),
      Fields(role: kAXTextFieldRole, subrole: kAXSwitchSubrole, frame: frame),
      Fields(role: kAXStaticTextRole, subrole: kAXToggleSubrole, frame: frame),
      Fields(role: kAXButtonRole, frame: frame, isEditable: true, roleDescription: "switch"),
      Fields(role: kAXCheckBoxRole, frame: frame, protected: true),
      Fields(role: kAXRadioButtonRole, frame: frame, hidden: true),
    ] {
      precondition(!field.readsToggleState)
      field.applyToggleState(kCFBooleanTrue)
      precondition(field.selected == nil)
    }
  }

  private static func checkWindowControls(in frame: CGRect) {
    typealias Fields = WindowContext.Fields
    for subrole in [
      kAXCloseButtonSubrole, kAXMinimizeButtonSubrole, kAXZoomButtonSubrole,
      kAXToolbarButtonSubrole, kAXFullScreenButtonSubrole, "AXWindowSharingButton",
      "AXWindowSharingMenuButton", "AXTitleBarButton",
    ] {
      let chrome = Fields(
        role: kAXButtonRole, subrole: subrole, title: "Button", frame: frame, enabled: true)
      precondition(chrome.windowChrome && chrome.control(supportsAction: true) == nil)
    }
    var sharing = Fields(role: kAXButtonRole, details: "Window sharing menu", frame: frame)
    precondition(sharing.windowChrome)
    sharing.details = "Share"
    sharing.identifier = "NSWindowSharingButton"
    precondition(sharing.windowChrome)
    sharing.identifier = "DocumentShare"
    sharing.enabled = true
    precondition(!sharing.windowChrome && sharing.control(supportsAction: true)?.actionable == true)
    precondition(!Fields(role: kAXToolbarRole).windowChrome)
  }

  private static func checkGuidance(in frame: CGRect, bounds: CGRect) {
    typealias Fields = WindowContext.Fields
    let label = Fields(role: kAXStaticTextRole, frame: bounds).control(value: "Visible text")!
    let disabled = Fields(
      role: kAXButtonRole, title: "Later", frame: bounds, enabled: false
    ).control(supportsAction: true)!
    let observation = WindowContext.Snapshot(
      pid: 8, app: "Preview", frame: frame, controls: [label, disabled])
    for target in [label, disabled] {
      precondition(observation.unambiguous(target, forAction: false))
      precondition(!observation.unambiguous(target) && !target.matchesTarget(target))
      precondition(target.matchesAppearance(target))
    }
    let newer = Fields(role: kAXStaticTextRole, frame: bounds).control(value: "Changed text")!
    let moved = Fields(role: kAXStaticTextRole, frame: bounds.offsetBy(dx: 1, dy: 0))
      .control(value: "Visible text")!
    precondition(!label.matchesAppearance(newer) && !label.matchesAppearance(moved))
    precondition(!observation.unambiguous(moved, forAction: false))
    let overlap = WindowContext.Snapshot(
      pid: 8, app: "Preview", frame: frame, controls: [label, label])
    precondition(!overlap.unambiguous(label, forAction: false))
  }
}
