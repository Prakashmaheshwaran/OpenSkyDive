import CoreGraphics
import CoreText
import Foundation

/// Scores a sequence of distinct synthetic frames without reading the display.
/// The first call may already benefit from a warm Vision runtime in this process.
struct MotionBenchmark: Codable, Sendable {
  let samples: Int
  let correct: Int
  let missedTargets: Int
  let falseProposals: Int
  let singleSamples: Int
  let ambiguousSamples: Int
  let missingSamples: Int
  let firstMilliseconds: Double
  let p50Milliseconds: Double
  let p95Milliseconds: Double

  static func run(using model: any Grounder = VisionGrounder()) async throws -> Self {
    var correct = 0
    var missed = 0
    var wrong = 0
    var counts = [0, 0, 0]
    var timings: [Double] = []
    let clock = ContinuousClock()
    for index in 0..<40 {
      try Task.checkCancellation()
      let fixture = try MotionFixture(index: index)
      let start = clock.now
      let result = try model.locate("Export", in: fixture.image)
      let elapsed = start.duration(to: clock.now).components
      timings.append(Double(elapsed.seconds) * 1000 + Double(elapsed.attoseconds) / 1e15)
      try Task.checkCancellation()

      counts[fixture.targets.count] += 1
      if fixture.accepts(result) {
        correct += 1
      } else {
        if fixture.targets.count == 1 { missed += 1 }
        if case .found = result { wrong += 1 }
      }
    }
    // Nearest rank, excluding the separately reported first inference.
    let warm = timings.dropFirst().sorted()
    func percentile(_ percent: Int) -> Double {
      warm[(warm.count * percent + 99) / 100 - 1]
    }
    return Self(
      samples: timings.count, correct: correct, missedTargets: missed, falseProposals: wrong,
      singleSamples: counts[1], ambiguousSamples: counts[2], missingSamples: counts[0],
      firstMilliseconds: timings[0], p50Milliseconds: percentile(50),
      p95Milliseconds: percentile(95))
  }
}

struct MotionFixture {
  let image: CGImage
  let targets: [CGRect]

  func accepts(_ result: Detection) -> Bool {
    switch (targets.count, result) {
    case (0, .missing), (2, .ambiguous(2)): true
    case (1, .found(let box)): targets[0].contains(CGPoint(x: box.midX, y: box.midY))
    default: false
    }
  }

  init(index: Int) throws {
    let width = 1280
    let height = 800
    guard
      let canvas = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { throw Failure("Cannot allocate motion fixture") }
    canvas.setFillColor(gray: 0.95, alpha: 1)
    canvas.fill(CGRect(x: 0, y: 0, width: width, height: height))

    // Each group traverses three different cells, duplicates the label, then removes it.
    let primary = (index * 5) % 12
    let font = CTFontCreateWithName("Helvetica" as CFString, 40, nil)
    var hits = [CGRect]()
    for (offset, fallback) in [(0, "Publish"), (4, "Archive"), (8, "Review")] {
      let slot = (primary + offset) % 12
      let x = 64 + (slot % 4) * 310 + (index * 13) % 43
      let y = 76 + (slot / 4) * 248 + (index * 17) % 53
      let rect = CGRect(x: x, y: y, width: 220, height: 88)
      let target = (offset == 0 && index % 5 != 4) || (offset == 4 && index % 5 == 3)
      if target { hits.append(rect) }

      // The model returns top-left image coordinates. Core Graphics draws from bottom left.
      let box = CGRect(
        x: rect.minX, y: CGFloat(height) - rect.maxY, width: rect.width, height: rect.height)
      canvas.setFillColor(gray: 0.15, alpha: 1)
      canvas.fill(box)
      let label = NSAttributedString(
        string: target ? "Export" : fallback,
        attributes: [
          NSAttributedString.Key(kCTFontAttributeName as String): font,
          NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(
            gray: 1, alpha: 1),
        ])
      let line = CTLineCreateWithAttributedString(label)
      let bounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
      canvas.textPosition = CGPoint(x: box.midX - bounds.midX, y: box.midY - bounds.midY)
      CTLineDraw(line, canvas)
    }
    guard let snapshot = canvas.makeImage() else { throw Failure("Cannot draw motion fixture") }
    image = snapshot
    targets = hits
  }
}
