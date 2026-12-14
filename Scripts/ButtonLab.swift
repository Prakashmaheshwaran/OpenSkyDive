import AppKit

// A separate, disposable target process. It never reads the screen or sends input.
@main
@MainActor
final class ButtonLab: NSObject, NSApplicationDelegate {
  let window = NSWindow(
    contentRect: NSRect(x: 0, y: 0, width: 420, height: 220),
    styleMask: [.titled, .closable], backing: .buffered, defer: false)
  let counter = NSTextField(labelWithString: "Activations · 0")
  var count = 0

  func applicationDidFinishLaunching(_ notification: Notification) {
    window.title = "OpenSkyDive Test Window"
    window.isReleasedWhenClosed = false
    let button = NSButton(title: "Increment", target: self, action: #selector(increment))
    button.controlSize = .large
    button.font = .systemFont(ofSize: 16)
    button.frame = NSRect(x: 120, y: 90, width: 180, height: 44)
    counter.frame = NSRect(x: 20, y: 48, width: 380, height: 24)
    counter.alignment = .center
    counter.setAccessibilityLabel(counter.stringValue)
    window.contentView?.addSubview(button)
    window.contentView?.addSubview(counter)
    if CommandLine.arguments.contains("--check") {
      do {
        try checkLabel(button)
        let panel = try ReviewPanel.makePanel(
          app: "ButtonLab", label: button.title, action: "Click once", target: button.frame
        ) { _ in fatalError("Unexpected confirmation") }
        precondition(!panel.isVisible && !panel.canBecomeKey && !panel.canBecomeMain)
        precondition(panel.frame.width >= 340 && panel.frame.height > 100)
        button.performClick(nil)
        precondition(count == 1)
        print("Checked offscreen button targeting, review panel layout and local counter")
        exit(0)
      } catch {
        print("Button check failed", error)
        exit(1)
      }
    }
    window.center()
    window.makeKeyAndOrderFront(nil)
    window.makeFirstResponder(button)
    NSApp.activate()
  }

  // Exercise the actual AppKit button on a desktop-sized bitmap without capturing the screen.
  private func checkLabel(_ button: NSButton) throws {
    let size = CGSize(width: 1728, height: 1117)
    let bitmap = NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height),
      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
      colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let context = NSGraphicsContext(bitmapImageRep: bitmap)!
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = context
    NSColor.windowBackgroundColor.setFill()
    CGRect(origin: .zero, size: size).fill()
    context.cgContext.translateBy(x: 700, y: 500)
    button.displayIgnoringOpacity(button.bounds, in: context)
    let result = try VisionGrounder().locate(button.title, in: bitmap.cgImage!)
    let expected = Detection.found(
      CGRect(
        x: 700, y: size.height - 500 - button.bounds.height,
        width: button.bounds.width, height: button.bounds.height))
    guard
      Fusion.combine(
        ax: expected, vision: result,
        bounds: CGRect(origin: .zero, size: size), pixels: size) == expected
    else { throw Failure("Vision disagreed with the offscreen button frame: \(result)") }
  }

  @objc func increment() {
    count += 1
    counter.stringValue = "Activations · \(count)"
    counter.setAccessibilityLabel(counter.stringValue)
  }

  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

  static func main() {
    let application = NSApplication.shared
    let delegate = ButtonLab()
    application.delegate = delegate
    application.setActivationPolicy(
      CommandLine.arguments.contains("--check") ? .prohibited : .regular)
    withExtendedLifetime(delegate) { application.run() }
  }
}
