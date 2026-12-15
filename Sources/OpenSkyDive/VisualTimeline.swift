import CoreGraphics
import Foundation

/// A local question or voice session owns this value. Only pass vetted front-window
/// captures. Never put these samples in an action target, transcript or cache.
struct VisualTimeline: Sendable {
  private struct Sample: Sendable {
    let app: String
    let title: String
    let window: WindowContext.WindowIdentity?
    let frame: CGRect
    let seen: ContinuousClock.Instant
    let image: CGImage

    init?(_ screen: AgentScreen, now: ContinuousClock.Instant) {
      guard !Task.isCancelled, screen.canControl, screen.directInput, !screen.partial,
        screen.limitation.isEmpty, !screen.app.isEmpty, screen.app.utf8.count <= 256,
        screen.title.utf8.count <= 256, !WindowContext.isSensitive(screen.app),
        !WindowContext.isSensitive(screen.title), screen.frame.origin.x.isFinite,
        screen.frame.origin.y.isFinite, screen.frame.size.width > 0, screen.frame.size.height > 0,
        screen.frame.width.isFinite, screen.frame.height.isFinite, !screen.frame.isInfinite,
        let source = screen.image, !source.isMask,
        !screen.targets.contains(where: {
          $0.editable || $0.role.localizedCaseInsensitiveContains("secure")
            || WindowContext.isSensitive($0.label) || WindowContext.isSensitive($0.role)
        })
      else { return nil }

      // Materialize pixels while the source is current. Neither a crop nor a
      // deferred image should keep the underlying screen capture alive.
      let scale = min(1, 750.0 / Double(max(source.width, source.height)))
      let width = max(1, Int((Double(source.width) * scale).rounded()))
      let height = max(1, Int((Double(source.height) * scale).rounded()))
      guard let context = VisualTimeline.bitmap(width, height) else { return nil }
      let bounds = CGRect(x: 0, y: 0, width: width, height: height)
      context.setFillColor(gray: 1, alpha: 1)
      context.fill(bounds)
      context.interpolationQuality = .medium
      context.draw(source, in: bounds)
      guard let copy = context.makeImage() else { return nil }
      image = copy
      app = screen.app
      title = screen.title
      window = screen.window
      frame = screen.frame
      seen = now
    }

    func matches(_ other: Sample) -> Bool {
      app == other.app && title == other.title && window == other.window && frame == other.frame
        && image.width == other.image.width && image.height == other.image.height
    }

    // Both inputs are opaque, identically sized RGBX copies. Ignore tiny color
    // fluctuations and isolated pixels, while preserving localized UI changes.
    func difference(from previous: Sample, full: Bool = false) -> CGRect? {
      guard let a = image.dataProvider?.data, let b = previous.image.dataProvider?.data,
        image.bytesPerRow == previous.image.bytesPerRow,
        min(CFDataGetLength(a), CFDataGetLength(b)) >= image.bytesPerRow * image.height,
        let left = CFDataGetBytePtr(a), let right = CFDataGetBytePtr(b)
      else { return nil }
      defer { withExtendedLifetime((a, b)) {} }
      if memcmp(left, right, image.bytesPerRow * image.height) == 0 { return nil }
      let threshold = min(64, max(4, image.width * image.height / 8_000))
      let stride = image.bytesPerRow
      // Freefall's luma gate locates likely edits. Verify in RGB before
      // counting a change. An empty grid result, a single blinking pixel,
      // or a request for exact bounds always gets the full comparison.
      if !full, image.width > 256 || image.height > 160 {
        func gate(_ p: UnsafePointer<UInt8>) -> FrameGate? {
          FrameGate(
            rgbx: UnsafeRawBufferPointer(start: p, count: stride * image.height),
            width: image.width, height: image.height, bytesPerRow: stride)
        }
        if let old = gate(right), let region = gate(left)?.changedRegion(from: old),
          changes(in: region) != nil
        {
          return .zero
        }
      }
      return changes(in: CGRect(x: 0, y: 0, width: image.width, height: image.height))

      func changes(in area: CGRect) -> CGRect? {
        let xMin = max(0, Int(area.minX))
        let xMax = min(image.width, Int(area.maxX))
        var changed = 0
        var x0 = image.width
        var y0 = image.height
        var x1 = 0
        var y1 = 0
        for y in max(0, Int(area.minY))..<min(image.height, Int(area.maxY)) {
          if Task.isCancelled { return nil }
          let row = y * stride
          let start = row + 4 * xMin
          if memcmp(left + start, right + start, 4 * (xMax - xMin)) == 0 { continue }
          for x in xMin..<xMax {
            let i = row + 4 * x
            if abs(Int(left[i]) - Int(right[i])) >= 24
              || abs(Int(left[i + 1]) - Int(right[i + 1])) >= 24
              || abs(Int(left[i + 2]) - Int(right[i + 2])) >= 24
            {
              changed += 1
              if !full && changed >= threshold { return .zero }
              x0 = min(x0, x)
              y0 = min(y0, y)
              x1 = max(x1, x + 1)
              y1 = max(y1, y + 1)
            }
          }
        }
        guard changed >= threshold else { return nil }
        return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
      }
    }
  }

  private static func bitmap(_ width: Int, _ height: Int) -> CGContext? {
    guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
    return CGContext(
      data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
      space: space,
      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
  }

  private var samples = [Sample]()
  var hasSamples: Bool { !samples.isEmpty }

  /// Render away from the panel. The caller must recheck its session before
  /// accepting this copy, since a user can stop watching during capture.
  nonisolated func adding(_ screen: AgentScreen) async -> Self {
    var updated = self
    updated.observe(screen)
    return updated
  }

  mutating func observe(_ screen: AgentScreen, now: ContinuousClock.Instant = .now) {
    guard let next = Sample(screen, now: now) else {
      samples.removeAll()
      return
    }
    if let last = samples.last, !last.matches(next) || last.seen > now { samples.removeAll() }
    samples.removeAll { $0.seen.duration(to: now) > .seconds(12) }
    while let last = samples.last, next.difference(from: last) == nil {
      // Keep the actual latest capture. Never extend the life of old pixels.
      samples.removeLast()
    }
    samples.append(next)
    if samples.count > 3 { samples.removeFirst() }
  }

  /// Two or three complete views. The last view always comes from this
  /// request, even when it duplicates the last observation.
  func ending(at screen: AgentScreen, now: ContinuousClock.Instant = .now) -> VisualTimeline? {
    guard !samples.isEmpty else { return nil }
    var recent = self
    recent.observe(screen, now: now)
    guard recent.samples.count >= 2, !Task.isCancelled else { return nil }
    return recent
  }

  var frames: [CGImage] { samples.map(\.image) }

  /// Report only a rough area containing changed pixels, without assigning
  /// meaning to the movement. A whole-window change gives no useful clue.
  var changeLocations: String {
    zip(samples, samples.dropFirst()).enumerated().compactMap { i, pair in
      let (before, after) = pair
      guard let rect = after.difference(from: before, full: true) else { return nil }
      func location(_ start: CGFloat, _ end: CGFloat, _ length: Int, _ low: String, _ high: String)
        -> String?
      {
        let total = CGFloat(length)
        if end <= 0.48 * total { return low }
        if start >= 0.52 * total { return high }
        return nil
      }
      let regions = [
        location(rect.minY, rect.maxY, after.image.height, "upper", "lower"),
        location(rect.minX, rect.maxX, after.image.width, "left", "right"),
      ].compactMap { $0 }
      guard !regions.isEmpty else { return nil }
      return
        "Between view \(i+1) and \(i+2), pixels changed in the \(regions.joined(separator: " ")) part of the window."
    }.joined(separator: "\n")
  }

  func comparison(endingAt screen: AgentScreen, now: ContinuousClock.Instant = .now) -> CGImage? {
    ending(at: screen, now: now)?.sheet()
  }

  func sheet() -> CGImage? {
    let views = samples
    guard views.count >= 2, let last = views.last, !Task.isCancelled else { return nil }
    let gap = 12
    let width = min(last.image.width, 1500 / views.count)
    let height = max(
      1, Int((Double(width) * Double(last.image.height) / Double(last.image.width)).rounded()))
    let total = width * views.count + gap * (views.count - 1)
    guard let context = Self.bitmap(total, height) else { return nil }
    context.setFillColor(gray: 0.11, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: total, height: height))
    context.interpolationQuality = .medium
    for (i, view) in views.enumerated() {
      context.draw(view.image, in: CGRect(x: i * (width + gap), y: 0, width: width, height: height))
    }
    return context.makeImage()
  }
}
