import AppKit
import Carbon.HIToolbox

enum DirectInputChecks {
  // Simulate physical positions only. Never select an input source or post an event.
  static func layoutChecks() throws {
    let normal = "abcdefghijklmnopqrstuvwxyz1234567890-=[]\\;',./` "
    let shifted = "ABCDEFGHIJKLMNOPQRSTUVWXYZ!@#$%^&*()_+{}|:\"<>?~ "
    let codes = [
      kVK_ANSI_A, kVK_ANSI_B, kVK_ANSI_C, kVK_ANSI_D, kVK_ANSI_E, kVK_ANSI_F, kVK_ANSI_G,
      kVK_ANSI_H, kVK_ANSI_I, kVK_ANSI_J, kVK_ANSI_K, kVK_ANSI_L, kVK_ANSI_M, kVK_ANSI_N,
      kVK_ANSI_O, kVK_ANSI_P, kVK_ANSI_Q, kVK_ANSI_R, kVK_ANSI_S, kVK_ANSI_T, kVK_ANSI_U,
      kVK_ANSI_V, kVK_ANSI_W, kVK_ANSI_X, kVK_ANSI_Y, kVK_ANSI_Z, kVK_ANSI_1, kVK_ANSI_2,
      kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5, kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9,
      kVK_ANSI_0, kVK_ANSI_Minus, kVK_ANSI_Equal, kVK_ANSI_LeftBracket, kVK_ANSI_RightBracket,
      kVK_ANSI_Backslash, kVK_ANSI_Semicolon, kVK_ANSI_Quote, kVK_ANSI_Comma, kVK_ANSI_Period,
      kVK_ANSI_Slash, kVK_ANSI_Grave, kVK_Space,
    ]
    let plain = Dictionary(uniqueKeysWithValues: zip(codes, normal))
    let upper = Dictionary(uniqueKeysWithValues: zip(codes, shifted))
    let us = KeyboardLayout { code, layer in (layer == .shifted ? upper : plain)[Int(code)] }
    let azerty = KeyboardLayout { code, layer in
      switch Int(code) {
      case kVK_ANSI_A: return layer == .shifted ? "Q" : "q"
      case kVK_ANSI_Q: return layer == .shifted ? "A" : "a"
      case kVK_ANSI_1: return layer == .shifted ? "1" : "&"
      default: return nil
      }
    }
    let select = try DirectInput.shortcut("command+a", using: azerty)
    precondition(select.code == kVK_ANSI_Q && select.flags == .maskCommand && select.literal == nil)
    let french = try DirectInput.strokes(for: "aQ&1", using: azerty)
    precondition(
      french.map(\.code) == [kVK_ANSI_Q, kVK_ANSI_A, kVK_ANSI_1, kVK_ANSI_1].map(CGKeyCode.init))
    precondition(french.map(\.flags) == [[], .maskShift, [], .maskShift])
    let unknown = KeyboardLayout { _, _ in nil }
    let conflict = KeyboardLayout { code, layer in
      guard code == kVK_ANSI_A else { return nil }
      return layer == .command ? "q" : "a"
    }
    let duplicate = KeyboardLayout { code, _ in
      code == kVK_ANSI_A || code == kVK_ANSI_Q ? "a" : nil
    }
    func rejects<T>(_ operation: () throws -> T) {
      do {
        _ = try operation()
        preconditionFailure("An unverified key plan was accepted")
      } catch is Failure {} catch { preconditionFailure("Unexpected key error") }
    }
    for layout in [unknown, conflict, duplicate] {
      rejects { try DirectInput.shortcut("command+a", using: layout) }
    }
    for name in ["command+q", "command+v", "command+shift+a", "cmd+a", "command+a\n"] {
      rejects { try DirectInput.shortcut(name, using: us) }
    }
    for name in DirectInput.shortcuts {
      let key = try DirectInput.shortcut(name, using: us)
      if name.hasPrefix("command+") {
        precondition(key.flags == .maskCommand && plain[Int(key.code)] == name.last)
      } else {
        let fixed = try DirectInput.shortcut(name, using: unknown)
        precondition(fixed.code == key.code && fixed.flags == key.flags)
      }
    }
    rejects { try DirectInput.strokes(for: "aZ", using: azerty) }
    rejects { try DirectInput.strokes(for: "x", using: unknown) }
    typealias Source = KeyboardLayout.Source
    let source = Source(inputID: "US", layoutID: "US", keyboardType: 40, data: Data([1]))
    try source.validate(source)
    for changed in [
      Source(inputID: "FR", layoutID: "FR", keyboardType: 40, data: Data([1])),
      Source(inputID: "IME", layoutID: "US", keyboardType: 40, data: Data([1])),
      Source(inputID: "US", layoutID: "US", keyboardType: 41, data: Data([1])),
      Source(inputID: "US", layoutID: "US", keyboardType: 40, data: Data([2])),
    ] {
      rejects { try source.validate(changed) }
      rejects { try changed.table() }
    }
    let alphabet = String((32...126).map { Character(UnicodeScalar($0)!) })
    let keys = try DirectInput.strokes(for: alphabet, using: us)
    precondition(keys.compactMap(\.literal).joined() == alphabet)
    precondition(keys.allSatisfy { $0.flags.subtracting(.maskShift).isEmpty })
    precondition(Set(keys.map(\.code)).count == 48)
    let samples = try DirectInput.strokes(for: "A 5+=!", using: us)
    precondition(
      samples.map(\.code)
        == [
          kVK_ANSI_A, kVK_Space, kVK_ANSI_5, kVK_ANSI_Equal,
          kVK_ANSI_Equal, kVK_ANSI_1,
        ].map(CGKeyCode.init))
    precondition(samples.map(\.flags) == [.maskShift, [], [], .maskShift, [], .maskShift])
    // Construct the event pair without ever posting to the host.
    for stroke in samples {
      for down in [true, false] {
        let event = try stroke.event(down: down)
        precondition(event.type == (down ? .keyDown : .keyUp))
        precondition(event.getIntegerValueField(.keyboardEventKeycode) == Int64(stroke.code))
        precondition(event.flags == stroke.flags)
        var buffer = [UniChar](repeating: 0, count: 16)
        var count = 0
        event.keyboardGetUnicodeString(
          maxStringLength: buffer.count, actualStringLength: &count,
          unicodeString: &buffer)
        precondition(String(decoding: buffer.prefix(count), as: UTF16.self) == stroke.literal)
      }
    }
    try DirectInput.validateKeys(String(repeating: "x", count: 128))
    for text in ["é", "e\u{301}", "🙂", "A🙂", "１", "×"] {
      try DesktopActions.validateText(text)
      do {
        _ = try DirectInput.strokes(for: text, using: us)
        fatalError("Unmapped glyph produced a physical key")
      } catch is Failure {}
    }
  }

  @MainActor static func run() async throws {
    try layoutChecks()
    typealias Position = DirectInput.KeyboardPosition
    let keypad = Position(editor: false, selection: nil)
    let nextKeypad = try keypad.afterTyping("1")
    precondition(nextKeypad == keypad)
    let editor = Position(editor: true, selection: NSRange(location: 4, length: 0))
    let next = try editor.afterTyping("🙂")
    precondition(next.selection == NSRange(location: 6, length: 0))
    precondition(next != editor && next != keypad)
    for unsafe in [
      Position(editor: true, selection: nil),
      Position(editor: true, selection: NSRange(location: 0, length: 1)),
      Position(editor: false, selection: NSRange(location: 1, length: 10)),
      Position(editor: true, selection: NSRange(location: .max, length: 0)),
    ] {
      do {
        _ = try unsafe.afterTyping("x")
        fatalError("Continued in a field with an unsafe selection")
      } catch is Failure {}
    }
    for invalid in [
      "", "a\nb", "\r", "\t", "\0", "\u{1b}", "\u{7f}", "\u{85}",
      "\u{2028}", "\u{2029}", "\u{200B}", "\u{202E}", "\u{f700}", "\u{feff}",
      "a" + String(repeating: "\u{301}", count: 16), String(repeating: "x", count: 129),
    ] {
      do {
        try DirectInput.validateKeys(invalid)
        fatalError("Unsafe literal input")
      } catch is Failure {}
    }
    for label in [
      "com.apple.Terminal", "com.googlecode.iterm2", "xterm-screen", "Terminal 1",
      "zsh (SSH)", "integratedTerminal", "com.mitchellh.ghostty",
    ] {
      precondition(DirectInput.isTerminal(label))
    }
    precondition(!DirectInput.isTerminal("Text Editor"))
    let group = WindowContext.Fields(role: "AXGroup")
    precondition(DirectInput.allowsInput(group, classes: ["document"]))
    precondition(!DirectInput.allowsInput(group, classes: ["xterm-screen"]))
    for parent in [
      WindowContext.Fields(role: "AXGroup", protected: true),
      WindowContext.Fields(role: "AXGroup", enabled: false),
      WindowContext.Fields(role: "AXGroup", identifier: "integratedTerminal"),
      WindowContext.Fields(role: "AXGroup", roleDescription: "SSH console"),
      WindowContext.Fields(role: "AXTextField", subrole: "AXSecureTextField"),
    ] {
      precondition(!DirectInput.allowsInput(parent, classes: []))
    }
    precondition(DirectInput.shortcuts.contains("command+n"))
    for disallowed in ["command+q", "command+v", "command+delete", "tab return", "return\n"] {
      precondition(!DirectInput.shortcuts.contains(disallowed))
    }
    let area = CGRect(x: -800, y: -100, width: 1200, height: 800)
    let start = CGPoint(x: -750, y: 140)
    let end = CGPoint(x: -150, y: 380)
    let path = try DirectInput.dragPath(from: start, to: end, in: area)
    precondition(path.last == end && path.first != start && path.count <= 64)
    for (previous, point) in zip([start] + path, path) {
      precondition(area.contains(point) && hypot(point.x - previous.x, point.y - previous.y) <= 24)
    }
    let window = DirectInput.PointerWindow(
      number: 0, frame: area, primaryHeight: CGDisplayBounds(CGMainDisplayID()).height)
    for type in [NSEvent.EventType.leftMouseDown, .leftMouseDragged, .leftMouseUp] {
      let event = try window.event(type, at: end)
      precondition(event.location == CGPoint(x: end.x - area.minX, y: end.y - area.minY))
      precondition(event.flags.isEmpty && event.type.rawValue == type.rawValue)
      precondition(event.getIntegerValueField(.mouseEventClickState) == 1)
    }
    for down in [true, false] {
      let wheel = try window.wheel(down: down, at: end)
      precondition(wheel.type == .scrollWheel && wheel.flags.isEmpty)
      precondition(wheel.location == CGPoint(x: end.x - area.minX, y: end.y - area.minY))
      precondition(
        wheel.getIntegerValueField(.scrollWheelEventPointDeltaAxis1) == (down ? -420 : 420))
      precondition(wheel.getIntegerValueField(.scrollWheelEventPointDeltaAxis2) == 0)
      precondition(wheel.getIntegerValueField(.scrollWheelEventIsContinuous) == 1)
    }
    for point in [
      start, CGPoint(x: 400, y: 0), CGPoint(x: CGFloat.nan, y: 0),
      CGPoint(x: 1, y: CGFloat.infinity),
    ] {
      do {
        _ = try DirectInput.dragPath(from: start, to: point, in: area)
        fatalError("Accepted an invalid drag")
      } catch is Failure {}
    }
    let snapshot = WindowContext.Snapshot(pid: 0, app: "Fixture")
    do {
      _ = try await DirectInput.prepareKeys("a", in: snapshot)
      fatalError("Accepted a synthetic keyboard target")
    } catch is Failure {}
    do {
      _ = try await DirectInput.prepareShortcut("return", in: snapshot)
      fatalError("Accepted a synthetic shortcut target")
    } catch is Failure {}
    do {
      _ = try await DirectInput.prepareClick(at: .zero, in: snapshot)
      fatalError("Accepted a synthetic pointer target")
    } catch is Failure {}
    do {
      _ = try await DirectInput.prepareScroll(down: true, in: snapshot)
      fatalError("Accepted a synthetic scroll target")
    } catch is Failure {}
    do {
      let synthetic = WindowContext.Snapshot(pid: 0, app: "Fixture", frame: area)
      _ = try await DirectInput.prepareDrag(from: start, to: end, in: synthetic)
      fatalError("Accepted a synthetic drag")
    } catch is Failure {}
    let job = Task {
      withUnsafeCurrentTask { $0?.cancel() }
      _ = try await DirectInput.prepareKeys("a", in: snapshot)
    }
    do {
      try await job.value
      fatalError("Prepared a cancelled action")
    } catch is CancellationError {}
  }
}
