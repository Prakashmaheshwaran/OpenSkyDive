// Adapted from FreefallClient/KeyboardLayout.swift, walidboulanouar/freefall
// dc2e9f454c. Copyright (c) 2026 Freefall contributors. MIT license.
import Carbon.HIToolbox
import CoreGraphics
import Foundation

/// Virtual codes denote positions. On AZERTY, the ANSI A position types Q.
/// Freeze the source for one review instead of sharing a mutable global cache.
struct KeyboardLayout: Sendable {
  struct Source: Sendable, Equatable {
    let inputID: String
    let layoutID: String
    let keyboardType: UInt32
    let data: Data

    @MainActor static func current() throws -> Self {
      func identifier(_ source: TISInputSource) -> String? {
        guard let raw = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else {
          return nil
        }
        return Unmanaged<CFString>.fromOpaque(raw).takeUnretainedValue() as String
      }
      guard let input = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
        let layout = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
        let inputID = identifier(input), !inputID.isEmpty,
        let layoutID = identifier(layout), !layoutID.isEmpty
      else { throw Failure("Couldn’t identify the current keyboard layout.") }
      let bytes = TISGetInputSourceProperty(layout, kTISPropertyUnicodeKeyLayoutData).map {
        Unmanaged<CFData>.fromOpaque($0).takeUnretainedValue() as Data
      }
      return Self(
        inputID: inputID, layoutID: layoutID, keyboardType: UInt32(LMGetKbdType()),
        data: bytes ?? Data())
    }

    func validate(_ current: Self) throws {
      guard self == current else {
        throw Failure("The keyboard layout changed. Check the app before continuing.")
      }
    }

    func table() throws -> KeyboardLayout {
      // An input method can translate the underlying keyboard's characters
      // again. Its fallback layout alone cannot certify a reviewed letter.
      guard inputID == layoutID, data.count >= MemoryLayout<UCKeyboardLayout>.size else {
        throw Failure("Choose a keyboard layout without an input method, then try again.")
      }
      return try data.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
        guard let layout = buffer.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self)
        else { throw Failure("The keyboard layout is unavailable.") }
        return KeyboardLayout { code, layer in
          var dead: UInt32 = 0
          var chars = [UniChar](repeating: 0, count: 4)
          var length = 0
          // Detect actual dead keys. Requesting their spacing equivalent
          // would make a pending accent look like a complete keystroke.
          let error = UCKeyTranslate(
            layout, code, UInt16(kUCKeyActionDown), layer.modifiers, keyboardType, 0,
            &dead, chars.count, &length, &chars)
          guard error == noErr, dead == 0, length == 1, (32...126).contains(chars[0]),
            let scalar = UnicodeScalar(chars[0])
          else { return nil }
          return Character(scalar)
        }
      }
    }
  }

  enum Layer {
    case plain, shifted, command
    var modifiers: UInt32 {
      switch self {
      case .plain: 0
      case .shifted: UInt32(shiftKey >> 8)
      case .command: UInt32(cmdKey >> 8)
      }
    }
  }

  private(set) var literals = [Character: DirectInput.Stroke]()
  private(set) var commands = [Character: CGKeyCode]()

  init(translate: (CGKeyCode, Layer) -> Character?) {
    // Restrict positions to the ordinary printable section, excluding Return
    // and Tab. Never convert a function key or keypad alias into a shortcut.
    let positions = (CGKeyCode(0)...CGKeyCode(kVK_ANSI_Grave)).filter {
      $0 != kVK_Return && $0 != kVK_Tab
    }
    for layer in [Layer.plain, .shifted] {
      for code in positions {
        guard let char = translate(code, layer), literals[char] == nil else { continue }
        literals[char] = DirectInput.Stroke(
          Int(code), layer == .shifted ? .maskShift : [], literal: String(char))
      }
    }
    // Some layouts change alphabets under Command. Require agreement of
    // both layers and a unique key, even if an app ignores modifier flags.
    var ambiguous = Set<Character>()
    for code in positions {
      guard let char = translate(code, .command) else { continue }
      if commands[char] != nil || translate(code, .plain) != char { ambiguous.insert(char) }
      commands[char] = code
    }
    for char in ambiguous { commands[char] = nil }
  }
}
