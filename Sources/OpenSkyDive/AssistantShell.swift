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
    if flags == .command, event.charactersIgnoringModifiers == "," {
      if !event.isARepeat && !AssistantShell.shared.model.settingsOpen {
        AssistantShell.shared.model.toggleSettings()
      }
      return true
    }
    if flags == .command, event.charactersIgnoringModifiers == "d",
      !AssistantShell.shared.model.settingsOpen
    {
      if !event.isARepeat { AssistantShell.shared.model.toggleVoice() }
      return true
    }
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
  let pressed = GetEventKind(event) == UInt32(kEventHotKeyPressed)
  MainActor.assumeIsolated { AssistantShell.shared.handle(shortcut, pressed: pressed) }
  return noErr
}

@MainActor
final class AssistantShell: NSObject, NSApplicationDelegate, NSWindowDelegate {
  static let shared = AssistantShell()
  let marker: AgentPointer? = AgentPointer()
  private(set) lazy var model = AssistantModel()
  private var panel: AssistantPanel?
  private var item: NSStatusItem?
  private var target: NSRunningApplication?
  private var keys: [Shortcut: EventHotKeyRef] = [:]
  private var handler: EventHandlerRef?
  private(set) var holdShortcutEnabled = false
  private var voiceKeyDown = false
  private var working = false
  private var inputMonitor: Any?
  private var clickFollow: (id: UUID, monitor: Any?)?
  private var pointerStart = CGPoint.zero
  private var obstructions = [CGRect]()
  private var home: CGPoint?  // Panel top center before avoiding a target.

  var commandShortcut: String? { keys[.command] == nil ? nil : "⌥ Space" }
  var voiceShortcut: String? { keys[.dictate] == nil ? nil : "⌥⇧ Space" }
  var voicePanelVisible: Bool {
    guard let panel else { return false }
    return panel.isVisible && !panel.isMiniaturized && panel.isOnActiveSpace
      && panel.occlusionState.contains(.visible)
  }

  /// Capture a single point before the command panel changes position.
  /// Sending from the panel does not refer to whatever happens to be behind it.
  var requestPointer: CGPoint? {
    guard let top = NSScreen.screens.first?.frame.maxY else { return nil }
    let panelFrame = panel?.isVisible == true ? panel?.frame : nil
    return PointerLayout.requestPoint(NSEvent.mouseLocation, top: top, excluding: panelFrame)
  }

  func voiceActivityChanged(_ active: Bool) {
    // The panel may have given keyboard focus back to another app. Keep
    // Escape available through work, listening and any pending guide click.
    if active || working || clickFollow != nil {
      register(.escape, key: kVK_Escape, flags: 0)
    } else {
      unregister(.escape)
    }
  }

  var stopShortcut: String? {
    if keys[.escape] != nil { return "Esc" }
    return keys[.emergency] == nil ? nil : "⌃⌥ Esc"
  }

  static func run() {
    let app = NSApplication.shared
    app.delegate = shared
    app.setActivationPolicy(.accessory)
    app.run()
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    NSWorkspace.shared.notificationCenter.addObserver(
      self, selector: #selector(applicationChanged),
      name: NSWorkspace.didActivateApplicationNotification, object: nil)
    for name in [
      NSWorkspace.screensDidSleepNotification, NSWorkspace.willSleepNotification,
      NSWorkspace.sessionDidResignActiveNotification,
    ] {
      NSWorkspace.shared.notificationCenter.addObserver(
        self, selector: #selector(suspendSession), name: name, object: nil)
    }
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    self.item = item
    item.button?.image = NSImage(
      systemSymbolName: "cursorarrow.rays", accessibilityDescription: "OpenSkyDive")
    item.button?.toolTip = "OpenSkyDive"
    let menu = NSMenu()
    func add(_ title: String, _ action: Selector) {
      menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self
    }
    // Adapted from FreefallApp/main.swift Hotkey (MIT, © 2026 Freefall contributors).
    // Listen for both edges of our existing key without a global input monitor.
    var types = [
      EventTypeSpec(
        eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
      EventTypeSpec(
        eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased)),
    ]
    let installed = InstallEventHandler(
      GetApplicationEventTarget(), handleShortcut, 2, &types, nil, &handler)
    if installed == noErr {
      register(.command, key: kVK_Space, flags: optionKey)
      register(.dictate, key: kVK_Space, flags: optionKey | shiftKey)
      register(.emergency, key: kVK_Escape, flags: controlKey | optionKey)
    }
    if keys.count != 3 {
      model.status = "A shortcut is unavailable. Use the OpenSkyDive menu bar icon."
    }
    add("Show or steer" + (commandShortcut.map { "   " + $0 } ?? ""), #selector(newCommand))
    add("New session", #selector(resetSession))
    add("Voice session", #selector(dictate))
    if let voiceShortcut {
      holdShortcutEnabled = preference("holdToTalk") as? Bool ?? false
      let hold = menu.addItem(
        withTitle: "Hold " + voiceShortcut + " to talk", action: #selector(toggleHold(_:)),
        keyEquivalent: "")
      hold.target = self
      hold.state = holdShortcutEnabled ? .on : .off
    }
    add("Stop" + (stopShortcut.map { "   " + $0 } ?? ""), #selector(stop))
    menu.addItem(.separator())
    add("Settings…", #selector(settings))
    add("Hide OpenSkyDive", #selector(hide))
    add("Quit OpenSkyDive", #selector(quit))
    item.menu = menu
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

  @objc private func toggleHold(_ sender: NSMenuItem) {
    if model.voice.active { model.voice.cancel() }
    holdShortcutEnabled.toggle()
    save(["holdToTalk": holdShortcutEnabled])
    sender.state = holdShortcutEnabled ? .on : .off
    model.objectWillChange.send()
  }

  fileprivate func handle(_ shortcut: Shortcut, pressed: Bool) {
    guard pressed else {
      if shortcut == .dictate {
        voiceKeyDown = false
        model.voice.releaseHold()
      }
      return
    }
    switch shortcut {
    case .command:
      if model.busy || model.voice.active || model.settingsOpen || panel?.isKeyWindow != true {
        newCommand()
      } else {
        hide()
      }
    case .dictate:
      guard !voiceKeyDown else { return }
      voiceKeyDown = true
      show()
      model.toggleVoice(pushToTalk: holdShortcutEnabled)
    case .emergency, .escape: stop()
    }
  }

  @objc private func newCommand() {
    if model.settingsOpen {
      model.toggleSettings()
    } else if model.busy || model.voice.active {
      model.steer()
    } else {
      show()
    }
  }

  @objc private func resetSession() {
    model.newSession()
    newCommand()
  }

  @objc private func settings() {
    model.stop()
    if !model.settingsOpen { model.toggleSettings() }
    show()
  }

  @objc private func dictate() {
    show()
    model.toggleVoice()
  }

  @objc private func stop() {
    cancelFollowClick()
    model.stop()
  }

  @objc private func suspendSession(_ notification: Notification) {
    voiceKeyDown = false
    stop()
    model.frontApp = nil
    panel?.orderOut(nil)
  }

  @objc private func applicationChanged(_ notification: Notification) {
    guard panel?.isVisible == true else { return }
    refreshAppName()
  }

  private func refreshAppName() {
    // Only the display name belongs on the panel. Document titles, process
    // identifiers and window data have no part in this indicator.
    let app = foreground ?? target
    if let app, !app.isTerminated, let name = WindowContext.clean(app.localizedName),
      !name.unicodeScalars.contains(where: { $0.properties.isBidiControl })
    {
      model.frontApp = String(name.prefix(64))
    } else {
      model.frontApp = nil
    }
  }

  fileprivate func dismissOrStop() {
    if model.busy || model.voice.active || clickFollow != nil {
      stop()
    } else if model.settingsOpen {
      model.toggleSettings()
    } else {
      hide()
    }
  }

  @objc func hide() {
    stop()
    model.frontApp = nil
    model.hideHistory()
    if model.settingsOpen { model.savePreferences() }
    panel?.orderOut(nil)
  }

  @objc private func quit() { NSApp.terminate(nil) }

  func applicationWillTerminate(_ notification: Notification) {
    NSWorkspace.shared.notificationCenter.removeObserver(self)
    stop()
    if model.settingsOpen { model.savePreferences() }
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
    panel.delegate = self
    return panel
  }

  func windowDidBecomeKey(_ notification: Notification) {
    // Recheck after the user returns from macOS Privacy & Security.
    if !working { model.refreshPermissions() }
  }

  func windowDidChangeOcclusionState(_ notification: Notification) {
    guard !voicePanelVisible else { return }
    if clickFollow != nil {
      cancelFollowClick()
      model.clearHighlight()
    }
    guard model.voice.active || model.watchingWindow else { return }
    // beginWork briefly orders the panel out to release its field editor.
    DispatchQueue.main.async { [weak self] in
      guard let self, self.model.voice.active || self.model.watchingWindow,
        !self.voicePanelVisible
      else { return }
      self.model.stop()
    }
  }

  nonisolated static func placed(size: CGSize, anchor: CGPoint, visible: CGRect) -> CGRect {
    let x = max(visible.minX, min(anchor.x - size.width / 2, visible.maxX - size.width))
    let y = max(visible.minY, min(anchor.y, visible.maxY) - size.height)
    return CGRect(origin: CGPoint(x: x, y: y), size: size)
  }

  private func resize(_ size: CGSize) {
    guard let panel, size.width > 0, size.height > 0 else { return }
    let prior = panel.frame
    let size = CGSize(width: ceil(size.width), height: ceil(size.height))
    guard size != prior.size else { return }
    let frame = Self.placed(
      size: size, anchor: CGPoint(x: prior.midX, y: prior.maxY),
      visible: panel.screen?.visibleFrame ?? .infinite)
    panel.setFrame(frame, display: true)
    panel.invalidateShadow()
    if !obstructions.isEmpty { avoidGroup(obstructions) }
  }

  private var foreground: NSRunningApplication? {
    guard let current = NSWorkspace.shared.frontmostApplication,
      current.processIdentifier != getpid()
    else { return nil }
    return current
  }

  func show() {
    model.refreshPermissions()
    if let foreground { target = foreground }
    refreshAppName()
    let window = panel ?? makePanel()
    panel = window
    if !window.isVisible || window.screen == nil {
      let screen =
        NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
      if let visible = screen?.visibleFrame {
        window.setFrameOrigin(
          CGPoint(
            x: floor(visible.midX - window.frame.width / 2),
            y: visible.maxY - window.frame.height - 18))
      }
    }
    if working {
      window.orderFrontRegardless()
      return
    }
    window.makeKeyAndOrderFront(nil)
    window.orderFrontRegardless()
    focusComposer()
    if model.options.model == .local && !model.settingsOpen { LocalRuntime.shared.prepare() }
  }

  func focusComposer() {
    DispatchQueue.main.async { [weak self] in
      guard let self, !self.working, let window = self.panel,
        window.isVisible, window.isKeyWindow
      else { return }
      if !self.model.settingsOpen, let content = window.contentView,
        let field = self.firstField(content)
      {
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
    marker?.beginTask(speed: model.options.speed, avoiding: panel)
    cancelFollowClick()
    watchForTakeover()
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
    avoidGroup([target])
  }

  func avoidGroup(_ targets: [CGRect]) {
    obstructions = targets
    guard let panel, let top = NSScreen.screens.first?.frame.maxY,
      let screen = panel.screen
    else { return }
    let boxes = targets.map { PointerLayout.convert($0, top: top) }
    guard boxes.contains(where: { panel.frame.intersects($0.insetBy(dx: -40, dy: -40)) }),
      let position = PointerLayout.panelPosition(
        size: panel.frame.size, visible: screen.visibleFrame, avoiding: boxes)
    else { return }
    if home == nil { home = CGPoint(x: panel.frame.midX, y: panel.frame.maxY) }
    panel.setFrameOrigin(position.origin)
  }

  /// Watch event kinds only. Never read keystrokes or retain a user input stream.
  func resetPointer() { pointerStart = NSEvent.mouseLocation }

  /// Watch only the mouse-up for this hint. Do not retain the click or sample
  /// the cursor later, when it may already have moved to another window.
  func followClick(
    in globalFrame: CGRect, window: GuideWindow, action: @escaping @MainActor () -> Void
  ) -> Bool {
    cancelFollowClick()
    guard model.pointing, voicePanelVisible,
      let app = foreground, app.isActive, !app.isTerminated,
      app.processIdentifier == window.pid, window.identifiable,
      window.frame.contains(CGPoint(x: globalFrame.midX, y: globalFrame.midY)),
      !globalFrame.isEmpty, !globalFrame.isInfinite,
      let top = NSScreen.screens.first?.frame.maxY,
      PointerLayout.display(
        for: PointerLayout.convert(globalFrame, top: top), in: NSScreen.screens.map(\.frame)) != nil
    else { return false }
    let pid = app.processIdentifier
    let id = UUID()
    let started = ProcessInfo.processInfo.systemUptime
    let handle: (NSEvent) -> Void = { [weak self] event in
      MainActor.assumeIsolated {
        guard let self, self.clickFollow?.id == id, let monitor = self.clickFollow?.monitor,
          event.timestamp >= started, event.clickCount == 1,
          let click = event.cgEvent, Self.matchesHint(click, in: globalFrame, window: window),
          self.model.pointing, self.voicePanelVisible, !app.isTerminated, app.isActive,
          self.foreground?.processIdentifier == pid
        else { return }
        // Retire the one-shot monitor, but keep Escape and visibility checks
        // active while the application reacts to the click.
        self.clickFollow = (id, nil)
        NSEvent.removeMonitor(monitor)
        action()
      }
    }
    guard let monitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp, handler: handle)
    else { return false }
    clickFollow = (id, monitor)
    voiceActivityChanged(model.voice.active)
    return true
  }

  private static func matchesHint(_ click: CGEvent, in frame: CGRect, window: GuideWindow) -> Bool {
    // CGEvent locations already use the same global, top-left coordinates as AX.
    guard click.type == .leftMouseUp, frame.contains(click.location),
      click.getIntegerValueField(.eventSourceUnixProcessID) == 0,
      click.getIntegerValueField(.eventSourceStateID)
        == Int64(CGEventSourceStateID.hidSystemState.rawValue)
    else { return false }
    // A second document can share both the process and the target coordinates.
    // Match the recipient window carried by the event, ignoring our overlay.
    return window.accepts(
      recipient: click.getIntegerValueField(.eventTargetUnixProcessID),
      eventWindow: click.getIntegerValueField(
        .mouseEventWindowUnderMousePointerThatCanHandleThisEvent))
  }

  func cancelFollowClick() {
    guard let follow = clickFollow else { return }
    clickFollow = nil
    if let monitor = follow.monitor { NSEvent.removeMonitor(monitor) }
    voiceActivityChanged(model.voice.active)
  }

  private func watchForTakeover() {
    if let inputMonitor { NSEvent.removeMonitor(inputMonitor) }
    pointerStart = NSEvent.mouseLocation
    inputMonitor = NSEvent.addGlobalMonitorForEvents(
      matching: [
        .mouseMoved, .leftMouseDown, .rightMouseDown, .scrollWheel, .keyDown, .leftMouseDragged,
      ]
    ) { [weak self] event in
      MainActor.assumeIsolated {
        guard let self, self.working,
          event.cgEvent?.getIntegerValueField(.eventSourceUnixProcessID) != Int64(getpid())
        else { return }
        if event.type == .mouseMoved {
          let point = NSEvent.mouseLocation
          guard self.model.approval == nil,
            self.panel?.frame.insetBy(dx: -20, dy: -20).contains(point) != true,
            hypot(point.x - self.pointerStart.x, point.y - self.pointerStart.y) > 22
          else { return }
        }
        self.model.takeOver()
      }
    }
  }

  func endWork() {
    marker?.endTask()
    working = false
    if let inputMonitor { NSEvent.removeMonitor(inputMonitor) }
    inputMonitor = nil
    voiceActivityChanged(model.voice.active)
    if panel?.isVisible == true { refreshAppName() }
    panel?.acceptingCommands = true
    if !model.pointing { restorePlacement() }
  }

  func restorePlacement() {
    guard !working else { return }
    obstructions.removeAll()
    if let home, let panel, let screen = panel.screen {
      panel.setFrameOrigin(
        Self.placed(size: panel.frame.size, anchor: home, visible: screen.visibleFrame).origin)
    }
    home = nil
  }
}
