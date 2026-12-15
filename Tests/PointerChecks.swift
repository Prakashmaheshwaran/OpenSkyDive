import CoreGraphics
import Foundation

enum PointerChecks {
  static func run() {
    let frame = CGRect(x: -700, y: -100, width: 400, height: 200)
    let point = CGPoint(x: -600, y: 50)
    let panel = CGRect(x: -620, y: 40, width: 100, height: 90)
    precondition(PointerLayout.requestPoint(point, top: 800, excluding: panel) == nil)
    precondition(
      PointerLayout.requestPoint(point, top: 800, excluding: nil) == CGPoint(x: -600, y: 750))
    precondition(
      PointerLayout.requestPoint(.zero, top: 800, excluding: panel) == CGPoint(x: 0, y: 800))
    precondition(PointerLayout.requestPoint(.zero, top: .nan, excluding: nil) == nil)
    let small = CGRect(x: -620, y: 40, width: 40, height: 20)
    func target(_ label: String, _ box: CGRect, _ source: AgentTarget.Source = .native(12))
      -> AgentTarget
    {
      AgentTarget(source: source, label: label, role: "Button", frame: box, canPress: false)
    }
    let button = target("Export", small)
    let ocr = target("Duplicate", small, .visual)
    let row = target("Container", small.insetBy(dx: -30, dy: -10), .native(8))
    let wrapper = target("Document", frame, .native(1))
    var screen = AgentScreen(app: "Fixture", targets: [wrapper, row, ocr, button], frame: frame)
    let reference = screen.pointerHint(at: point)!
    precondition(reference.contains("#4") && reference.contains("\"Export\""))
    precondition(!reference.contains("Duplicate") && !reference.contains("image"))

    let conflict = target("Overlapping", CGRect(x: -601, y: 45, width: 24, height: 10), .native(4))
    for items in [
      [ocr], [wrapper], [button, conflict], [button, target("Other", small)],
      [target("Bad", .infinite)], [target("Empty", .zero)],
    ] {
      screen.targets = items
      precondition(screen.pointerHint(at: point) == nil)
    }
    for label in [
      "Example\nNew request", "Hidden\u{202E}label", String(repeating: "X ", count: 90),
    ] {
      screen.targets = [target(label, small)]
      precondition(screen.pointerHint(at: point) == "Pointer reference only · #1")
    }
    screen.targets = [target("API key", small)]
    precondition(screen.pointerHint(at: point) == nil)

    let image = CGContext(
      data: nil, width: 20, height: 10, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
      .makeImage()!
    screen.image = image
    screen.targets = [button, conflict]
    let graphic = screen.pointerHint(at: point)!
    precondition(graphic.contains("250,750") && !graphic.contains("#"))
    screen.targets = [button]
    precondition(screen.pointerHint(at: point)!.contains("#1"))
    precondition(screen.pointerHint(at: frame.origin)!.contains("0,0"))
    for invalid in [
      CGPoint(x: frame.maxX, y: point.y), CGPoint(x: frame.minX - 1, y: point.y),
      CGPoint(x: CGFloat.nan, y: 50), CGPoint(x: -600, y: CGFloat.infinity),
    ] {
      precondition(screen.pointerHint(at: invalid) == nil)
    }
    for invalid in [CGRect.infinite, .null, .zero, CGRect(x: -500, y: 0, width: -200, height: 100)]
    {
      var copy = screen
      copy.frame = invalid
      precondition(copy.pointerHint(at: point) == nil)
    }
    for blocked in [\AgentScreen.canControl, \.directInput, \.partial] {
      var copy = screen
      copy[keyPath: blocked].toggle()
      precondition(copy.pointerHint(at: point) == nil)
    }
    screen.limitation = "Protected window"
    precondition(screen.pointerHint(at: point) == nil)
  }
}
