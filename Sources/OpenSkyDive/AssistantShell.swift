import AppKit
import Carbon.HIToolbox
import SwiftUI

/// A nonactivating panel can edit a command without changing the target app.
@MainActor
private final class AssistantPanel: NSPanel {
  var acceptingCommands = true
  override var canBecomeKey: Bool { acceptingCommands }
  override var canBecomeMain: Bool { false }

  override func sendEvent(_ event: NSEvent) {
    // A field editor normally consumes Escape before the panel receives cancelOperation.
    if event.type == .keyDown, event.keyCode == kVK_Escape,
      event.modifierFlags.intersection([.command, .option, .shift, .control]).isEmpty
    {
      if !event.isARepeat { AssistantShell.shared.dismissOrStop() }
      return
    }
    super.sendEvent(event)
  }

  override func cancelOperation(_ sender: Any?) {
    AssistantShell.shared.dismissOrStop()
  }

  // An accessory app has no standard Edit menu to route these shortcuts.
  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
    if flags == .command, let editor = firstResponder as? NSTextView {
      switch event.charactersIgnoringModifiers {
      case "a": editor.selectAll(nil)
      case "x": editor.cut(nil)
      case "c": editor.copy(nil)
      case "v": editor.paste(nil)
      case "z": editor.undoManager?.undo()
      default: return super.performKeyEquivalent(with: event)
      }
      return true
    }
    return super.performKeyEquivalent(with: event)
  }
}

private enum Shortcut: UInt32 {
  case command = 1
  case dictate, emergency, escape
  static let signature: UInt32 = 0x4F53_4456  // OSDV
}

private func handleShortcut(
  _ next: EventHandlerCallRef?, _ event: EventRef?, _ context: UnsafeMutableRawPointer?
) -> OSStatus {
  var id = EventHotKeyID()
  guard let event,
    GetEventParameter(
      event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
      nil, MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr,
    id.signature == Shortcut.signature, let shortcut = Shortcut(rawValue: id.id)
  else { return OSStatus(eventNotHandledErr) }
  // Carbon dispatches application events on the main event loop.
  MainActor.assumeIsolated { AssistantShell.shared.handle(shortcut) }
  return noErr
}

@MainActor
final class AssistantShell: NSObject, NSApplicationDelegate {
  static let shared = AssistantShell()
  private(set) lazy var model = AssistantModel()
  private var panel: AssistantPanel?
  private var item: NSStatusItem?
  private var target: NSRunningApplication?
  private var keys: [Shortcut: EventHotKeyRef] = [:]
  private var handler: EventHandlerRef?
  private var working = false
  private var obstruction: CGRect?
  private var home: CGPoint?

  static func run() {
    let app = NSApplication.shared
    app.delegate = shared
    app.setActivationPolicy(.accessory)
    app.run()
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    self.item = item
    item.button?.image = NSImage(
      systemSymbolName: "cursorarrow.rays", accessibilityDescription: "OpenSkyDive")
    item.button?.toolTip = "OpenSkyDive"
    let menu = NSMenu()
    func add(_ title: String, _ action: Selector) {
      menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self
    }
    add("New Command   ⌥Space", #selector(newCommand))
    add("Dictate   ⌥⇧Space", #selector(dictate))
    add("Stop   ⌃⌥Esc", #selector(stop))
    menu.addItem(.separator())
    add("Hide OpenSkyDive", #selector(hide))
    add("Quit OpenSkyDive", #selector(quit))
    item.menu = menu

    var type = EventTypeSpec(
      eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
    let installed = InstallEventHandler(
      GetApplicationEventTarget(), handleShortcut, 1, &type, nil, &handler)
    if installed == noErr {
      register(.command, key: kVK_Space, flags: optionKey)
      register(.dictate, key: kVK_Space, flags: optionKey | shiftKey)
      register(.emergency, key: kVK_Escape, flags: controlKey | optionKey)
    }
    if keys.count != 3 {
      model.status = "A shortcut is unavailable. Use the OpenSkyDive menu bar icon."
    }
    show()
  }

  private func register(_ shortcut: Shortcut, key: Int, flags: Int) {
    guard handler != nil, keys[shortcut] == nil else { return }
    var keyRef: EventHotKeyRef?
    let id = EventHotKeyID(signature: Shortcut.signature, id: shortcut.rawValue)
    if RegisterEventHotKey(UInt32(key), UInt32(flags), id, GetApplicationEventTarget(), 0, &keyRef)
      == noErr
    {
      keys[shortcut] = keyRef
    }
  }

  private func unregister(_ shortcut: Shortcut) {
    if let ref = keys.removeValue(forKey: shortcut) { UnregisterEventHotKey(ref) }
  }

  fileprivate func handle(_ shortcut: Shortcut) {
    switch shortcut {
    case .command:
      if model.busy || model.voice.active || panel?.isKeyWindow != true {
        newCommand()
      } else {
        hide()
      }
    case .dictate: dictate()
    case .emergency, .escape: stop()
    }
  }

  @objc private func newCommand() {
    stop()
    show()
  }

  @objc private func dictate() {
    if model.busy { model.stop() }
    show()
    model.toggleVoice()
  }

  @objc private func stop() {
    if model.voice.active { model.voice.cancel() }
    if model.busy { model.stop() }
  }

  fileprivate func dismissOrStop() {
    if model.busy || model.voice.active { stop() } else { hide() }
  }

  @objc func hide() {
    stop()
    panel?.orderOut(nil)
  }

  @objc private func quit() { NSApp.terminate(nil) }

  func applicationWillTerminate(_ notification: Notification) {
    stop()
    for shortcut in Array(keys.keys) { unregister(shortcut) }
    if let handler { RemoveEventHandler(handler) }
  }

  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool
  {
    show()
    return true
  }

  private func makePanel() -> AssistantPanel {
    let root = AssistantView(model: model)
      .fixedSize(horizontal: false, vertical: true)
      .onGeometryChange(for: CGSize.self) {
        $0.size
      } action: { [weak self] size in
        self?.resize(size)
      }
    let content = NSHostingView(rootView: root)
    let panel = AssistantPanel(
      contentRect: CGRect(origin: .zero, size: content.fittingSize),
      styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
    content.sizingOptions = []
    panel.title = "OpenSkyDive"
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = true
    panel.isMovableByWindowBackground = true
    panel.isReleasedWhenClosed = false
    panel.hidesOnDeactivate = false
    panel.level = .floating
    panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
    panel.contentView = content
    return panel
  }

  private func resize(_ size: CGSize) {
    guard let panel, size.width > 0, size.height > 0 else { return }
    let prior = panel.frame
    let size = CGSize(width: ceil(size.width), height: ceil(size.height))
    guard size != prior.size else { return }
    var frame = CGRect(
      x: prior.midX - size.width / 2, y: prior.minY, width: size.width, height: size.height)
    frame = panel.constrainFrameRect(frame, to: panel.screen)
    panel.setFrame(frame, display: true)
    panel.invalidateShadow()
    if let obstruction { avoid(obstruction) }
  }

  private var foreground: NSRunningApplication? {
    guard let current = NSWorkspace.shared.frontmostApplication,
      current.processIdentifier != getpid()
    else { return nil }
    return current
  }

  func show() {
    if let foreground { target = foreground }
    let window = panel ?? makePanel()
    panel = window
    if !window.isVisible || window.screen == nil {
      let screen =
        NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
      if let visible = screen?.visibleFrame {
        window.setFrameOrigin(
          CGPoint(x: floor(visible.midX - window.frame.width / 2), y: visible.minY + 44))
      }
    }
    if working {
      window.orderFrontRegardless()
      return
    }
    window.makeKeyAndOrderFront(nil)
    window.orderFrontRegardless()
    DispatchQueue.main.async { [weak self] in
      guard let self, !self.working, window.isVisible else { return }
      if let content = window.contentView, let field = self.firstField(content) {
        window.makeFirstResponder(field)
      }
    }
  }

  private func firstField(_ view: NSView) -> NSTextField? {
    if let field = view as? NSTextField, field.isEditable, field.isEnabled { return field }
    for child in view.subviews {
      if let field = firstField(child) { return field }
    }
    return nil
  }

  /// Relinquish the panel's text editor before reading or sending input to the target app.
  func beginWork() -> pid_t? {
    if let foreground { target = foreground }
    working = true
    panel?.acceptingCommands = false
    panel?.makeFirstResponder(nil)
    if panel?.isKeyWindow == true {
      panel?.orderOut(nil)
      panel?.orderFrontRegardless()
    }
    register(.escape, key: kVK_Escape, flags: 0)
    guard let target, !target.isTerminated else { return nil }
    if NSWorkspace.shared.frontmostApplication?.processIdentifier == getpid() {
      target.activate()
    }
    return target.processIdentifier
  }

  /// Keep the status panel from covering the next click. Input still performs its own hit test.
  func avoid(_ target: CGRect) {
    obstruction = target
    guard let panel, let screen = NSScreen.screens.first else { return }
    let local = CGRect(
      x: target.minX, y: screen.frame.maxY - target.maxY,
      width: target.width, height: target.height)
    guard panel.frame.intersects(local.insetBy(dx: -12, dy: -12)),
      let position = ReviewPanel.placement(
        size: panel.frame.size, visible: screen.visibleFrame, avoiding: local)
    else { return }
    if home == nil { home = panel.frame.origin }
    panel.setFrameOrigin(position.origin)
  }

  func endWork() {
    working = false
    unregister(.escape)
    obstruction = nil
    panel?.acceptingCommands = true
    if let home { panel?.setFrameOrigin(home) }
    home = nil
  }
}
