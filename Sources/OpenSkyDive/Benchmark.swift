import AppKit

enum Scene: String, CaseIterable, Sendable {
  case single = "One target"
  case duplicate = "Duplicate"
  case absent = "Missing"

  var labels: [String] {
    switch self {
    case .single: ["Archive", "Review", "Export"]
    case .duplicate: ["Export", "Review", "Export"]
    case .absent: ["Archive", "Review", "Publish"]
    }
  }

  static func button(_ i: Int) -> CGRect {
    CGRect(x: 48 + 300 * i, y: 240, width: 264, height: 96)
  }

  @MainActor func render() throws -> CGImage {
    guard
      let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: 960, pixelsHigh: 400,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
      let context = NSGraphicsContext(bitmapImageRep: bitmap)
    else { throw Failure("Cannot create sample") }
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = context
    NSColor(white: 0.97, alpha: 1).setFill()
    CGRect(x: 0, y: 0, width: 960, height: 400).fill()
    func label(_ string: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat, _ color: NSColor) {
      (string as NSString).draw(
        at: CGPoint(x: x, y: y),
        withAttributes: [
          .font: NSFont.systemFont(ofSize: size, weight: .medium), .foregroundColor: color,
        ])
    }
    label("Project files", 48, 275, 52, .black)
    label("Select an action for this document", 48, 204, 32, .darkGray)
    for (i, title) in labels.enumerated() {
      let box = Self.button(i)
      let rect = CGRect(x: box.minX, y: 400 - box.maxY, width: box.width, height: box.height)
      NSColor(white: 0.16, alpha: 1).setFill()
      NSBezierPath(roundedRect: rect, xRadius: 18, yRadius: 18).fill()
      let font = NSFont.systemFont(ofSize: 40, weight: .medium)
      let width = (title as NSString).size(withAttributes: [.font: font]).width
      label(title, rect.midX - width / 2, rect.midY - 24, 40, .white)
    }
    guard let image = context.cgContext.makeImage() else { throw Failure("Cannot draw sample") }
    return image
  }

  func accepts(_ result: Detection) -> Bool {
    switch (self, result) {
    case (.single, .found(let box)): Self.button(2).contains(CGPoint(x: box.midX, y: box.midY))
    case (.duplicate, .ambiguous(2)), (.absent, .missing): true
    default: false
    }
  }
}

struct Benchmark: Codable, Sendable {
  let samples: Int
  let correct: Int
  let p50Milliseconds: Double
  let p95Milliseconds: Double
  let missedTargets: Int
  let falseProposals: Int

  static func percentile(_ values: [Double], _ percent: Int) -> Double {
    let sorted = values.sorted()
    return sorted[(sorted.count * percent + 99) / 100 - 1]
  }

  static func run(using model: any Grounder = VisionGrounder()) async throws -> Self {
    let cases = try await MainActor.run { try Scene.allCases.map { ($0, try $0.render()) } }
    var timings = [Double]()
    var correct = 0
    var missed = 0
    var wrong = 0
    let clock = ContinuousClock()
    for round in 0...10 {
      for (scene, image) in cases {
        try Task.checkCancellation()
        let start = clock.now
        let result = try model.locate("Export", in: image)
        let elapsed = start.duration(to: clock.now)
        if round == 0 { continue }  // warm-up
        timings.append(
          Double(elapsed.components.seconds) * 1000 + Double(elapsed.components.attoseconds) / 1e15)
        if scene.accepts(result) {
          correct += 1
        } else {
          if scene == .single { missed += 1 }
          if case .found = result { wrong += 1 }
        }
      }
    }
    return Self(
      samples: timings.count, correct: correct, p50Milliseconds: percentile(timings, 50),
      p95Milliseconds: percentile(timings, 95), missedTargets: missed, falseProposals: wrong)
  }
}
