import AppKit

// An independent, disposable gallery editor for live agent checks. The observer
// receives state on stdout. The agent sees only the normal application window.
private func color(_ hex: Int) -> NSColor {
  NSColor(
    srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255,
    blue: CGFloat(hex & 255) / 255, alpha: 1)
}

@MainActor private class Board: NSView {
  override var isFlipped: Bool { true }

  @discardableResult
  func panel(_ rect: NSRect, fill: Int, radius: CGFloat = 0) -> Board {
    let view = Board(frame: rect)
    view.wantsLayer = true
    view.layer?.backgroundColor = color(fill).cgColor
    view.layer?.cornerRadius = radius
    addSubview(view)
    return view
  }

  @discardableResult
  func text(
    _ value: String, _ rect: NSRect, size: CGFloat, weight: NSFont.Weight = .regular,
    ink: Int = 0x22232B, align: NSTextAlignment = .left
  ) -> NSTextField {
    let label = NSTextField(labelWithString: value)
    label.frame = rect
    label.font = .systemFont(ofSize: size, weight: weight)
    label.textColor = color(ink)
    label.alignment = align
    label.lineBreakMode = .byTruncatingTail
    label.maximumNumberOfLines = 1
    addSubview(label)
    return label
  }
}

// Original vector artwork. Changing the palette redraws the print immediately.
@MainActor private final class Landscape: Board {
  var indigo = false { didSet { needsDisplay = true } }

  override func draw(_ dirtyRect: NSRect) {
    let sky = indigo ? (0x353A92, 0xDB8CAB) : (0xF35B45, 0xFFBE72)
    NSGradient(starting: color(sky.0), ending: color(sky.1))?.draw(in: bounds, angle: 90)
    color(0xFFF0C4).setFill()
    NSBezierPath(ovalIn: NSRect(x: 240, y: 42, width: 134, height: 134)).fill()

    func hill(_ y: CGFloat, _ apex: NSPoint, _ left: NSPoint, _ right: NSPoint, _ fill: Int) {
      let path = NSBezierPath()
      path.move(to: NSPoint(x: 0, y: y))
      path.curve(to: apex, controlPoint1: left, controlPoint2: right)
      path.line(to: NSPoint(x: bounds.maxX, y: bounds.maxY))
      path.line(to: NSPoint(x: 0, y: bounds.maxY))
      path.close()
      color(fill).setFill()
      path.fill()
    }

    hill(
      201, NSPoint(x: 432, y: 110), NSPoint(x: 155, y: 204), NSPoint(x: 260, y: 90),
      indigo ? 0x7467B7 : 0xDD4334)
    hill(
      118, NSPoint(x: 432, y: 220), NSPoint(x: 98, y: 102), NSPoint(x: 275, y: 251),
      indigo ? 0x424179 : 0xA62D3B)
    hill(
      235, NSPoint(x: 432, y: 160), NSPoint(x: 135, y: 270), NSPoint(x: 330, y: 142),
      indigo ? 0x242952 : 0x542039)
    hill(
      181, NSPoint(x: 432, y: 250), NSPoint(x: 90, y: 160), NSPoint(x: 240, y: 285),
      indigo ? 0x131A35 : 0x291D31)
  }
}

@main @MainActor final class Studio: NSObject, NSApplicationDelegate, NSTextFieldDelegate {
  private let window = NSWindow(
    contentRect: NSRect(x: 0, y: 0, width: 960, height: 630),
    styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
    backing: .buffered, defer: false)
  private let root = Board(frame: NSRect(x: 0, y: 0, width: 960, height: 630))
  private let settings = Board(frame: NSRect(x: 510, y: 103, width: 411, height: 500))
  private let editor = Board(frame: NSRect(x: 510, y: 103, width: 411, height: 500))
  private let art = Landscape(frame: NSRect(x: 0, y: 0, width: 432, height: 278))
  private let admission = NSSwitch(frame: NSRect(x: 367, y: 163, width: 44, height: 26))
  private let draft = NSTextField(frame: NSRect(x: 0, y: 118, width: 411, height: 36))
  private var creditLine: NSTextField!
  private var rate: NSTextField!
  private var time: NSTextField!
  private var artistLabel: NSTextField!
  private var summaryLabel: NSTextField!
  private var editButton: NSButton!
  private var times = [NSButton]()
  private var colors = [NSButton]()

  private var artist = "Mira Hale"
  private var evening = false
  private var indigo = false
  private var free: Bool { admission.state == .on }
  private var opening: String { evening ? "Evening" : "Afternoon" }
  private var palette: String { indigo ? "Indigo" : "Coral" }
  private var summary: String {
    "\(opening)  ·  \(palette)  ·  \(free ? "Free entry" : "$18 admission")"
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    window.title = "Forma Studio"
    window.titleVisibility = .hidden
    window.titlebarAppearsTransparent = true
    window.appearance = NSAppearance(named: .aqua)
    window.isRestorable = false
    window.isReleasedWhenClosed = false
    window.contentView = root
    root.wantsLayer = true
    root.layer?.backgroundColor = color(0xF7F7F5).cgColor
    buildPreview()
    buildSettings()
    buildEditor()
    root.addSubview(settings)
    refresh()
    window.center()
    window.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
    DispatchQueue.main.async { self.report("ready") }
  }

  private func buildPreview() {
    let logo = root.panel(NSRect(x: 96, y: 24, width: 28, height: 28), fill: 0x272B45, radius: 8)
    logo.panel(NSRect(x: 6, y: 6, width: 16, height: 16), fill: 0xFF805C, radius: 8)
    logo.panel(NSRect(x: 12, y: 6, width: 10, height: 10), fill: 0xFFF0C4, radius: 5)
    root.text(
      "Forma Studio", NSRect(x: 133, y: 25, width: 225, height: 30),
      size: 19, weight: .semibold)
    root.text(
      "EXHIBITION CARD", NSRect(x: 700, y: 31, width: 221, height: 18),
      size: 11, weight: .semibold, ink: 0x73747E, align: .right)
    root.panel(NSRect(x: 36, y: 74, width: 888, height: 1), fill: 0xE2E3E3)
    let card = root.panel(
      NSRect(x: 36, y: 103, width: 432, height: 492), fill: 0xFFFCF4, radius: 16)
    card.layer?.masksToBounds = true
    card.layer?.borderWidth = 1
    card.layer?.borderColor = NSColor.black.withAlphaComponent(0.07).cgColor
    art.setAccessibilityElement(false)
    card.addSubview(art)
    let title = card.text(
      "Soft Horizons", NSRect(x: 24, y: 297, width: 384, height: 61),
      size: 41, weight: .semibold)
    if let serif = title.font?.fontDescriptor.withDesign(.serif) {
      title.font = NSFont(descriptor: serif, size: 41)
    }
    creditLine = card.text(
      "", NSRect(x: 26, y: 356, width: 380, height: 29),
      size: 19, ink: 0x585162)
    card.panel(NSRect(x: 26, y: 405, width: 380, height: 1), fill: 0xDDD9D3)
    card.text(
      "OPENING", NSRect(x: 26, y: 426, width: 197, height: 17),
      size: 11, weight: .bold, ink: 0x76717A)
    card.text(
      "ADMISSION", NSRect(x: 244, y: 426, width: 162, height: 17),
      size: 11, weight: .bold, ink: 0x76717A, align: .right)
    time = card.text(
      "", NSRect(x: 26, y: 446, width: 229, height: 27),
      size: 16, weight: .medium)
    rate = card.text(
      "", NSRect(x: 255, y: 446, width: 151, height: 27),
      size: 16, weight: .medium, align: .right)
  }

  @discardableResult private func button(
    _ title: String, on board: Board, at rect: NSRect,
    action: Selector
  ) -> NSButton {
    let button = NSButton(title: title, target: self, action: action)
    button.controlSize = .large
    button.frame = rect
    board.addSubview(button)
    return button
  }

  private func choices(
    _ title: String, y: CGFloat, options: [String], action: Selector,
    swatches: [Int] = []
  ) -> [NSButton] {
    settings.text(title, NSRect(x: 0, y: y, width: 360, height: 26), size: 17, weight: .semibold)
    let row = settings.panel(
      NSRect(x: 0, y: y + 35, width: 411, height: 54),
      fill: 0xFFFFFF, radius: 10)
    row.panel(NSRect(x: 205, y: 10, width: 1, height: 34), fill: 0xE4E5E7)
    return options.enumerated().map { index, name in
      let x = CGFloat(index) * 206 + 16
      let item = NSButton(radioButtonWithTitle: name, target: self, action: action)
      item.font = .systemFont(ofSize: 15)
      item.frame = NSRect(x: x, y: 13, width: 149, height: 28)
      row.addSubview(item)
      if swatches.indices.contains(index) {
        row.panel(
          NSRect(x: x + 151, y: 17, width: 20, height: 20),
          fill: swatches[index], radius: 10)
      }
      return item
    }
  }

  private func buildSettings() {
    settings.text(
      "Exhibition settings", NSRect(x: 0, y: 0, width: 410, height: 39),
      size: 27, weight: .semibold)
    settings.text(
      "Artist", NSRect(x: 0, y: 66, width: 210, height: 19),
      size: 13, weight: .medium, ink: 0x6B6C75)
    artistLabel = settings.text(
      "", NSRect(x: 0, y: 89, width: 213, height: 30),
      size: 18, weight: .medium)
    editButton = button(
      "Edit artist credit", on: settings,
      at: NSRect(x: 222, y: 69, width: 193, height: 45), action: #selector(beginCredit))
    settings.panel(NSRect(x: 0, y: 135, width: 411, height: 1), fill: 0xE2E3E3)
    let name = settings.text(
      "Free admission", NSRect(x: 0, y: 164, width: 303, height: 26),
      size: 17, weight: .semibold)
    name.setAccessibilityElement(false)
    admission.setAccessibilityLabel("Free admission")
    admission.target = self
    admission.action = #selector(toggleAdmission)
    settings.addSubview(admission)
    settings.panel(NSRect(x: 0, y: 215, width: 411, height: 1), fill: 0xE2E3E3)
    times = choices(
      "Opening time", y: 239, options: ["Afternoon", "Evening"],
      action: #selector(setOpening))
    colors = choices(
      "Poster palette", y: 350, options: ["Coral", "Indigo"],
      action: #selector(setPalette), swatches: [0xF35B45, 0x454899])
    summaryLabel = settings.text(
      "", NSRect(x: 0, y: 466, width: 411, height: 24),
      size: 14, weight: .medium, ink: 0x686B77)
  }

  private func buildEditor() {
    editor.text(
      "Artist credit", NSRect(x: 0, y: 0, width: 410, height: 39), size: 27, weight: .semibold)
    editor.text(
      "Shown below the exhibition title.", NSRect(x: 0, y: 43, width: 411, height: 24),
      size: 15, ink: 0x686B77)
    draft.placeholderString = "Artist name"
    draft.setAccessibilityLabel("Artist name")
    draft.controlSize = .large
    draft.bezelStyle = .roundedBezel
    draft.font = .systemFont(ofSize: 17)
    draft.isAutomaticTextCompletionEnabled = false
    draft.delegate = self
    editor.addSubview(draft)
    button(
      "Cancel", on: editor, at: NSRect(x: 127, y: 174, width: 110, height: 46),
      action: #selector(cancelCredit))
    let update = button(
      "Update credit", on: editor,
      at: NSRect(x: 240, y: 174, width: 175, height: 46), action: #selector(applyCredit))
    update.keyEquivalent = "\r"
  }

  private func refresh() {
    for (index, item) in times.enumerated() { item.state = index == (evening ? 1 : 0) ? .on : .off }
    for (index, item) in colors.enumerated() { item.state = index == (indigo ? 1 : 0) ? .on : .off }
    art.indigo = indigo
    creditLine.stringValue = "By " + artist
    artistLabel.stringValue = artist
    time.stringValue = evening ? "17 Oct  ·  7 PM" : "17 Oct  ·  2 PM"
    rate.stringValue = free ? "Free entry" : "$18"
    summaryLabel.stringValue = summary
  }

  @objc private func toggleAdmission() {
    refresh()
    report("admission")
  }
  @objc private func setOpening(_ sender: NSButton) {
    evening = sender === times.last
    refresh()
    report("opening")
  }
  @objc private func setPalette(_ sender: NSButton) {
    indigo = sender === colors.last
    refresh()
    report("palette")
  }
  @objc private func beginCredit() {
    settings.removeFromSuperview()
    root.addSubview(editor)
    window.makeFirstResponder(draft)
    report("edit")
  }

  func controlTextDidChange(_ notification: Notification) { report("draft") }

  private func finishCredit(_ event: String) {
    window.makeFirstResponder(nil)
    editor.removeFromSuperview()
    draft.stringValue = ""
    root.addSubview(settings)
    refresh()
    report(event)
  }
  @objc private func cancelCredit() { finishCredit("cancel") }
  @objc private func applyCredit() {
    let name = draft.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty else {
      window.makeFirstResponder(draft)
      return
    }
    artist = name
    editButton.title = "Change artist credit"
    finishCredit("credit")
  }

  private func report(_ event: String) {
    let state: [String: Any] = [
      "event": event, "pid": getpid(), "panel": editor.superview == nil ? "settings" : "credit",
      "freeAdmission": free, "artist": artist, "draft": draft.stringValue,
      "opening": opening, "palette": palette, "summary": summary,
    ]
    guard var line = try? JSONSerialization.data(withJSONObject: state, options: .sortedKeys) else {
      return
    }
    line.append(10)
    FileHandle.standardOutput.write(line)
  }

  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

  static func main() {
    let app = NSApplication.shared
    let studio = Studio()
    app.setActivationPolicy(.regular)
    app.delegate = studio
    withExtendedLifetime(studio) { app.run() }
  }
}
