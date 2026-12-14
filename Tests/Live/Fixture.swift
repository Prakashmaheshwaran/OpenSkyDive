import AppKit

@main @MainActor final class Fixture: NSObject, NSApplicationDelegate {
  let window = NSWindow(
    contentRect: NSRect(x: 0, y: 0, width: 440, height: 240), styleMask: [.titled, .closable],
    backing: .buffered, defer: false)
  let field = NSTextField(frame: NSRect(x: 30, y: 150, width: 380, height: 30))
  func applicationDidFinishLaunching(_ n: Notification) {
    window.title = "OpenSkyDive isolated action test"
    let button = NSButton(title: "Increment", target: self, action: #selector(test))
    button.frame = NSRect(x: 130, y: 60, width: 180, height: 38)
    window.contentView!.addSubview(field)
    window.contentView!.addSubview(button)
    window.center()
    window.makeKeyAndOrderFront(nil)
    window.makeFirstResponder(field)
    NSApp.activate(ignoringOtherApps: true)
  }
  @objc func test() {
    let result = field.stringValue == "Hello from OpenSkyDive" ? "OK" : "unexpected press"
    FileHandle.standardOutput.write(Data(result.utf8))
  }
  static func main() {
    let app = NSApplication.shared
    let f = Fixture()
    app.setActivationPolicy(.regular)
    app.delegate = f
    withExtendedLifetime(f) { app.run() }
  }
}
