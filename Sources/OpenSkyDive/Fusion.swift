import AppKit
import ApplicationServices
import ScreenCaptureKit

enum Fusion {
  // The window reference is retained solely as an immutable identity for CFEqual.
  struct Result: Sendable {
    let image: CGImage
    let preview: Detection
    let global: Detection
    let pid: pid_t
    let captured: ContinuousClock.Instant
    nonisolated(unsafe) let window: AXUIElement
    let bounds: CGRect
    let displayID: CGDirectDisplayID

    var summary: String {
      global == .missing ? "No agreement between Accessibility and Vision" : global.summary
    }
  }

  static func find(_ target: String) async throws -> Result {
    try Task.checkCancellation()
    let query = target.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !query.isEmpty else { throw Failure("Enter a control label.") }
    guard AXIsProcessTrusted() else { throw Failure("Allow Accessibility in System Settings.") }
    let capture = try await Capture.mainDisplay()
    let displayID = capture.display.displayID
    let bounds = CGDisplayBounds(displayID)
    guard let pid = await Accessibility.frontmostPID(), pid != getpid() else {
      throw Failure("Switch to the app you want to inspect.")
    }
    try Task.checkCancellation()
    let window = try Accessibility.window(for: pid)
    let captured = ContinuousClock.now
    async let sight = recognize(query, capture: capture)
    let ax = try Accessibility.inspect(query, pid: pid, display: bounds, expectedWindow: window)
    let (image, vision) = try await sight
    try Task.checkCancellation()
    let size = CGSize(width: image.width, height: image.height)
    var global = combine(ax: ax, vision: vision, bounds: bounds, pixels: size)
    guard await Accessibility.frontmostPID() == pid, displayID == CGMainDisplayID(),
      bounds == CGDisplayBounds(displayID), CFEqual(window, try Accessibility.window(for: pid))
    else { throw Failure("Focus or display changed. Scan again.") }
    try Task.checkCancellation()
    global = global.checked(age: captured.duration(to: .now))
    let preview = preview(global, bounds: bounds, pixels: size)
    return Result(
      image: image, preview: preview, global: global, pid: pid, captured: captured,
      window: window, bounds: bounds, displayID: displayID)
  }

  private static func recognize(_ query: String, capture: Capture) async throws -> (
    CGImage, Detection
  ) {
    try Task.checkCancellation()
    let image = try await capture.screenshot()
    try Task.checkCancellation()
    return (image, try VisionGrounder().locate(query, in: image))
  }

  static func preview(_ global: Detection, bounds: CGRect, pixels: CGSize) -> Detection {
    guard case .found(let box) = global else { return global }
    return .found(
      box.offsetBy(dx: -bounds.minX, dy: -bounds.minY)
        .applying(.init(scaleX: pixels.width / bounds.width, y: pixels.height / bounds.height)))
  }

  // Vision reports top-left image pixels. AX and CGEvent use global points.
  // Require mutual center containment so even a large enclosing panel cannot
  // authorize a click far from the visible text.
  static func combine(ax: Detection, vision: Detection, bounds: CGRect, pixels: CGSize) -> Detection
  {
    switch (ax, vision) {
    case (.stale, _), (_, .stale): return .stale
    case (.ambiguous(let count), _), (_, .ambiguous(let count)): return .ambiguous(count)
    case (.missing, _), (_, .missing): return .missing
    case (.found(let control), .found(let text)):
      guard valid(bounds), valid(control), valid(text), valid(CGRect(origin: .zero, size: pixels)),
        bounds.contains(control), CGRect(origin: .zero, size: pixels).contains(text)
      else { return .missing }
      let label = text.applying(
        .init(scaleX: bounds.width / pixels.width, y: bounds.height / pixels.height)
      ).offsetBy(dx: bounds.minX, dy: bounds.minY)
      guard control.contains(CGPoint(x: label.midX, y: label.midY)),
        label.contains(CGPoint(x: control.midX, y: control.midY))
      else { return .missing }
      return .found(control)
    }
  }

  private static func valid(_ box: CGRect) -> Bool {
    box.size.width > 0 && box.size.height > 0 && box.minX.isFinite && box.minY.isFinite
      && box.maxX.isFinite && box.maxY.isFinite && !box.isInfinite
  }
}
