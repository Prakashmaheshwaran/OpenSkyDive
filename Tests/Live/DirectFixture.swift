import AppKit

/// Disposable, local event receiver. Reports only this fixture's test events to its parent.
@main @MainActor final class DirectFixture: NSObject, NSApplicationDelegate {
  private final class Page: NSView {
    override var isFlipped: Bool { true }
  }
  private final class Scroller: NSScrollView {
    private var pending: (origin: CGFloat, down: Bool)?

    override func scrollWheel(with event: NSEvent) {
      guard let window, event.window === window,
        bounds.contains(convert(event.locationInWindow, from: nil)),
        event.scrollingDeltaX == 0, event.scrollingDeltaY != 0
      else { return }
      pending = (contentView.bounds.minY, event.scrollingDeltaY < 0)
      super.scrollWheel(with: event)
    }

    // The clip view can move on a subsequent AppKit run-loop pass.
    override func reflectScrolledClipView(_ clip: NSClipView) {
      super.reflectScrolledClipView(clip)
      guard let expected = pending, clip === contentView else { return }
      let movement = clip.bounds.minY - expected.origin
      guard expected.down ? movement > 0 : movement < 0 else { return }
      pending = nil
      DirectFixture.report(expected.down ? "down" : "up")
    }
  }

  private final class Surface: NSView {
    override var acceptsFirstResponder: Bool { true }
    var start: CGPoint?
    var movements = 0
    override func mouseDown(with event: NSEvent) {
      start = convert(event.locationInWindow, from: nil)
      movements = 0
    }
    override func mouseDragged(with event: NSEvent) {
      movements += 1
    }
    override func mouseUp(with event: NSEvent) {
      let end = convert(event.locationInWindow, from: nil)
      if let start, abs(start.x - 40) < 2, abs(end.x - 280) < 2, movements >= 2 {
        DirectFixture.report("drag")
      } else {
        DirectFixture.report("unexpected drag")
      }
    }
  }

  private let window = NSWindow(
    contentRect: NSRect(x: 0, y: 0, width: 460, height: 280), styleMask: [.titled, .closable],
    backing: .buffered, defer: false)
  private let field = NSTextField(frame: NSRect(x: 30, y: 210, width: 400, height: 30))
  private let surface = Surface(frame: NSRect(x: 30, y: 30, width: 400, height: 70))

  func applicationDidFinishLaunching(_ notification: Notification) {
    if CommandLine.arguments.dropFirst() == ["--writing"] {
      startWriting()
      return
    }
    window.title = "OpenSkyDive direct input test"
    let menu = NSMenu()
    let items = NSMenu()
    menu.addItem(withTitle: "Fixture", action: nil, keyEquivalent: "").submenu = items
    items.addItem(withTitle: "Test shortcut", action: #selector(shortcut), keyEquivalent: "n")
      .target = self
    NSApp.mainMenu = menu
    field.isAutomaticTextCompletionEnabled = false
    let button = NSButton(title: "Check input", target: self, action: #selector(checkInput))
    button.frame = NSRect(x: 290, y: 130, width: 140, height: 40)
    let scroll = Scroller(frame: NSRect(x: 30, y: 110, width: 250, height: 80))
    scroll.hasVerticalScroller = true
    scroll.documentView = Page(frame: NSRect(x: 0, y: 0, width: 210, height: 1200))
    surface.wantsLayer = true
    surface.layer?.backgroundColor = NSColor.systemTeal.cgColor
    surface.setAccessibilityElement(true)
    surface.setAccessibilityRole(.group)
    surface.setAccessibilityLabel("Drag area")
    for view in [field, button, surface, scroll] { window.contentView?.addSubview(view) }
    window.center()
    window.makeKeyAndOrderFront(nil)
    window.makeFirstResponder(field)
    NSApp.activate(ignoringOtherApps: true)
    // Close even if the parent test process is interrupted.
    DispatchQueue.main.asyncAfter(deadline: .now() + 20) { NSApp.terminate(nil) }
  }

  /// The parent can select only fixed test states, never supply arbitrary
  /// contents or retrieve the editor's text. All mutations stay in this view.
  private func startWriting() {
    window.title = "OpenSkyDive selection test"
    let editor = NSTextView(frame: NSRect(x: 20, y: 20, width: 420, height: 240))
    editor.isRichText = false
    editor.isAutomaticTextReplacementEnabled = false
    editor.isAutomaticSpellingCorrectionEnabled = false
    editor.setAccessibilityLabel("Draft")
    window.contentView?.addSubview(editor)
    window.center()
    window.makeKeyAndOrderFront(nil)
    window.makeFirstResponder(editor)
    NSApp.activate(ignoringOtherApps: true)
    DispatchQueue.main.asyncAfter(deadline: .now() + 30) { NSApp.terminate(nil) }
    Task { @MainActor in
      do {
        for try await command in FileHandle.standardInput.bytes.lines {
          guard window.isKeyWindow, window.firstResponder === editor,
            Self.configure(command, editor)
          else {
            Self.report("mismatch")
            break
          }
          Self.report("ok")
        }
      } catch {}
      NSApp.terminate(nil)
    }
  }

  private static func configure(_ command: String, _ editor: NSTextView) -> Bool {
    let selected = "café 🌱"
    let sentence = "👋 | café 🌱 | café 🌱 | end"
    let altered = "👋 | café 🌿 | café 🌱 | end"
    let first = (sentence as NSString).range(of: selected)
    let second = (sentence as NSString).range(of: selected, options: .backwards)
    let prefix = "Note: "
    func matches(_ expected: String) -> Bool {
      editor.string.utf16.elementsEqual(expected.utf16)
    }
    func caret(_ text: String) -> NSRange { NSRange(location: text.utf16.count, length: 0) }
    switch command {
    case "begin":
      editor.string = sentence
      editor.setSelectedRange(first)
    case "shift":
      guard matches(sentence), editor.selectedRange() == first else { return false }
      editor.setSelectedRange(second)
    case "restore":
      guard matches(sentence), editor.selectedRange() == second else { return false }
      editor.setSelectedRange(first)
    case "alter":
      guard matches(sentence), editor.selectedRange() == first else { return false }
      editor.string = altered
      editor.setSelectedRange(first)
    case "reset":
      guard matches(altered), editor.selectedRange() == first else { return false }
      editor.string = sentence
      editor.setSelectedRange(first)
    case "caret":
      guard matches("👋 | green\nleaf | café 🌱 | end") else { return false }
      editor.string = prefix
      editor.setSelectedRange(caret(prefix))
    case "move":
      guard matches(prefix), editor.selectedRange() == caret(prefix) else { return false }
      editor.setSelectedRange(NSRange(location: 0, length: 0))
    case "end":
      guard matches(prefix), editor.selectedRange().location == 0 else { return false }
      editor.setSelectedRange(caret(prefix))
    case "pending": return matches(prefix) && editor.selectedRange() == caret(prefix)
    case "revised":
      return matches(prefix + "Revised") && editor.selectedRange() == caret(prefix + "Revised")
    case "finish": return matches(prefix + "Revised!")
    default: return false
    }
    return true
  }

  private static func report(_ message: String) {
    FileHandle.standardOutput.write(Data((message + "\n").utf8))
  }

  @objc private func shortcut() {
    Self.report("shortcut")
  }

  @objc private func checkInput() {
    Self.report("click " + field.stringValue)
    window.makeFirstResponder(surface)
  }

  static func main() {
    let app = NSApplication.shared
    let fixture = DirectFixture()
    app.setActivationPolicy(.regular)
    app.delegate = fixture
    withExtendedLifetime(fixture) { app.run() }
  }
}
