import CoreGraphics
import CoreText
import Foundation

enum VisualRegionChecks {
  static func run() {
    for scale: CGFloat in [0.5, 1, 2] { canvas(scale: scale) }
    portrait()
    colorSwatches()
    selectionHandles()
    arrows()
    connectors()
    visualReferences()
    nonTargets()
    unusualOutlines()
    noise()
  }

  // Every fixture is drawn in memory. Top-left coordinates match screen capture
  // and exercise the inversion between Quartz drawing and CGImage pixel rows.
  private static func context(_ width: Int, _ height: Int, scale: CGFloat = 1) -> CGContext {
    let context = CGContext(
      data: nil, width: Int(CGFloat(width) * scale), height: Int(CGFloat(height) * scale),
      bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    context.translateBy(x: 0, y: CGFloat(context.height))
    context.scaleBy(x: scale, y: -scale)
    return context
  }

  private static func canvas(scale: CGFloat) {
    let ctx = context(800, 520, scale: scale)
    ctx.setFillColor(gray: 0.96, alpha: 1)
    ctx.fill(CGRect(x: 0, y: 0, width: 800, height: 520))
    ctx.setFillColor(red: 0.05, green: 0.2, blue: 0.84, alpha: 1)
    ctx.fillEllipse(in: CGRect(x: 25, y: 55, width: 150, height: 150))
    ctx.setFillColor(red: 0.95, green: 0.12, blue: 0.03, alpha: 1)
    ctx.fill(CGRect(x: 295, y: 305, width: 125, height: 125))
    ctx.setFillColor(red: 0.20, green: 0.7, blue: 0.32, alpha: 1)
    ctx.fillEllipse(in: CGRect(x: 595, y: 100, width: 165, height: 165))
    ctx.setFillColor(red: 1, green: 0.55, blue: 0.05, alpha: 1)
    ctx.fill(CGRect(x: 104, y: 400, width: 124, height: 48))

    let image = ctx.makeImage()!
    let regions = VisualRegions.detect(in: image)
    precondition(regions == VisualRegions.detect(in: image))
    precondition(
      regions.map(\.name) == [
        "blue circle", "green circle", "red square", "orange rectangle",
      ], "Unexpected detections at \(scale)x: \(regions)")
    let expected = [
      CGRect(x: 25, y: 55, width: 150, height: 150),
      CGRect(x: 595, y: 100, width: 165, height: 165),
      CGRect(x: 295, y: 305, width: 125, height: 125),
      CGRect(x: 104, y: 400, width: 124, height: 48),
    ]
    for (region, box) in zip(regions, expected) {
      let bounds = region.bounds
      precondition(CGRect(x: 0, y: 0, width: 1, height: 1).contains(bounds))
      precondition(abs(bounds.minX * 800 - box.minX) < 3 && abs(bounds.minY * 520 - box.minY) < 3)
      precondition(abs(bounds.maxX * 800 - box.maxX) < 3 && abs(bounds.maxY * 520 - box.maxY) < 3)
    }
  }

  private static func portrait() {
    let ctx = context(260, 620)
    ctx.setFillColor(red: 0.06, green: 0.07, blue: 0.22, alpha: 1)
    ctx.fill(CGRect(x: 0, y: 0, width: 260, height: 620))
    ctx.setFillColor(red: 0.15, green: 0.44, blue: 0.98, alpha: 1)
    ctx.fill(CGRect(x: 64, y: 80, width: 133, height: 41))
    ctx.setFillColor(red: 0.66, green: 0.17, blue: 0.98, alpha: 1)
    for x in [42, 178] { ctx.fillEllipse(in: CGRect(x: x, y: 500, width: 32, height: 32)) }
    let regions = VisualRegions.detect(in: ctx.makeImage()!)
    precondition(regions.map(\.name) == ["blue rectangle", "purple circle", "purple circle"])
    precondition(abs(regions[0].bounds.midY - 100.5 / 620) < 0.005)
    precondition(regions[1].bounds.midX < 0.25 && regions[2].bounds.midX > 0.7)
  }

  private static func colorSwatches() {
    // Match the BGRA byte order used by captured window frames.
    let ctx = CGContext(
      data: nil, width: 480, height: 96, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue
        | CGImageAlphaInfo.premultipliedFirst.rawValue)!
    let swatches = [
      ("red", 0xF54030), ("orange", 0xFF7F00), ("yellow", 0xFFD008),
      ("green", 0x1DB950), ("cyan", 0x00E4F0), ("teal", 0x008080),
      ("blue", 0x1265FF), ("purple", 0x9F3FCF), ("pink", 0xFF50A4),
    ]
    for (index, swatch) in swatches.enumerated() {
      let rgb = swatch.1
      ctx.setFillColor(
        red: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
        blue: CGFloat(rgb & 255) / 255, alpha: 1)
      ctx.fill(CGRect(x: 18 + index * 52, y: 11, width: 18, height: 18))
    }
    let regions = VisualRegions.detect(in: ctx.makeImage()!)
    precondition(regions.map(\.name) == swatches.map { $0.0 + " square" })
  }

  private enum Frame: CaseIterable {
    case selection, missing, detached, broken, filled, wrongColor, shifted, extra, duplicate,
      clipped
  }

  private static func selectionHandles() {
    let width = 620
    let height = 376
    let box = CGRect(x: 54, y: 80, width: 226, height: 177)
    func draw(_ variant: Frame, scale: CGFloat = 1) -> [VisualRegions.Region] {
      let ctx = context(width, height, scale: scale)
      ctx.setFillColor(gray: 0.98, alpha: 1)
      ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
      let outline =
        scale > 1
        ? CGColor(srgbRed: 0.67, green: 0.12, blue: 0.79, alpha: 1)
        : CGColor(srgbRed: 0.09, green: 0.4, blue: 0.91, alpha: 1)
      func selection(_ area: CGRect) {
        ctx.setLineWidth(2)
        ctx.setStrokeColor(outline)
        if variant == .filled {
          ctx.setFillColor(outline)
          ctx.fill(area)
        }
        if variant != .detached { ctx.stroke(area) }
        if variant == .broken {
          // A short, contiguous break in one edge can mean the frame is occluded.
          ctx.clear(CGRect(x: area.minX + 24, y: area.minY - 3, width: 4, height: 6))
        }
        for x in [area.minX, area.midX, area.maxX] {
          for y in [area.minY, area.midY, area.maxY] {
            if x == area.midX && y == area.midY && variant != .extra { continue }
            let corner = x == area.maxX && y == area.maxY
            if corner && variant == .missing { continue }
            let shift: CGFloat = corner && variant == .shifted ? 6 : 0
            let square = CGRect(x: x - 6 + shift, y: y - 6, width: 12, height: 12)
            ctx.setFillColor(gray: 1, alpha: 1)
            ctx.fill(square)
            if corner && variant == .wrongColor {
              ctx.setStrokeColor(red: 1, green: 0.15, blue: 0.08, alpha: 1)
            }
            ctx.stroke(square)
          }
        }
      }
      selection(variant == .clipped ? box.offsetBy(dx: -50, dy: 0) : box)
      if variant == .duplicate { selection(box.offsetBy(dx: 300, dy: 0)) }
      return VisualRegions.detect(in: ctx.makeImage()!).filter {
        $0.name.hasSuffix("resize handle")
      }
    }

    for scale: CGFloat in [0.75, 1, 1.5, 2] {
      let handles = draw(.selection, scale: scale)
      let names = [
        "top left", "top", "top right", "left", "right", "bottom left", "bottom", "bottom right",
      ]
      precondition(
        handles.map(\.name) == names.map { "potential \($0) resize handle" },
        "Missing or displaced selection handles at \(scale)x: \(handles)")
      let centers = [box.minY, box.midY, box.maxY].flatMap { y in
        [box.minX, box.midX, box.maxX].compactMap { x in
          x == box.midX && y == box.midY ? nil : CGPoint(x: x, y: y)
        }
      }
      for (region, expected) in zip(handles, centers) {
        let actual = region.bounds
        precondition(CGRect(x: 0, y: 0, width: 1, height: 1).contains(actual))
        precondition(abs(actual.midX * CGFloat(width) - expected.x) < 1.5)
        precondition(abs(actual.midY * CGFloat(height) - expected.y) < 1.5)
      }
    }
    for variant in Frame.allCases where variant != .selection {
      precondition(draw(variant).isEmpty, "Unexpected resize landmarks in \(variant)")
    }
  }

  private static func arrows() {
    // Separate geometry and normalized locations from the model's choice of
    // a landmark. Mix filled and open heads, unaligned axes, and dark mode.
    let directions = [
      "right", "down right", "down", "down left", "left", "up left", "up", "up right",
    ]
    let angles = [10, 39, 85, 138, 177, 217, 275, 322]
    for scale: CGFloat in [0.75, 1, 2] {
      let ctx = context(480, 450, scale: scale)
      ctx.setFillColor(gray: scale == 1 ? 0.1 : 0.95, alpha: 1)
      ctx.fill(CGRect(x: 0, y: 0, width: 480, height: 450))
      let centers = directions.indices.map {
        CGPoint(x: 80 + 160 * ($0 % 3), y: 75 + 150 * ($0 / 3))
      }
      for (index, center) in centers.enumerated() {
        ctx.saveGState()
        ctx.translateBy(x: center.x, y: center.y)
        ctx.rotate(by: CGFloat(angles[index]) * .pi / 180)
        let filled = index.isMultiple(of: 2)
        let color =
          filled
          ? CGColor(srgbRed: 0.15, green: 0.42, blue: 0.97, alpha: 1)
          : CGColor(srgbRed: 0.97, green: 0.55, blue: 0.12, alpha: 1)
        ctx.setFillColor(color)
        ctx.setStrokeColor(color)
        ctx.setLineWidth(3.5)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.strokeLineSegments(between: [CGPoint(x: -57, y: 0), CGPoint(x: 57, y: 0)])
        ctx.addLines(between: [CGPoint(x: 41, y: -10), CGPoint(x: 57, y: 0), CGPoint(x: 41, y: 10)])
        ctx.drawPath(using: filled ? .fill : .stroke)
        ctx.restoreGState()
      }
      let regions = VisualRegions.detect(in: ctx.makeImage()!)
      precondition(regions.count == centers.count, "Incorrect arrow count at \(scale)x: \(regions)")
      for (index, center) in centers.enumerated() {
        let color = index.isMultiple(of: 2) ? "blue" : "orange"
        let expected = "\(color) arrow pointing \(directions[index])"
        precondition(
          regions.contains {
            $0.name == expected
              && hypot($0.bounds.midX * 480 - center.x, $0.bounds.midY * 450 - center.y) < 2
          }, "Wrong location for \(expected) at \(scale)x")
      }
    }

    let ctx = context(350, 420)
    ctx.setFillColor(gray: 0.96, alpha: 1)
    ctx.fill(CGRect(x: 0, y: 0, width: 350, height: 420))
    ctx.setStrokeColor(red: 0.13, green: 0.68, blue: 0.47, alpha: 1)
    ctx.setLineWidth(3)
    // Plain shaft, axes, elbow, asymmetric tip, diamond, and double-ended line.
    for y in [40, 110, 180, 250, 320, 390] {
      ctx.strokeLineSegments(between: [CGPoint(x: 65, y: y), CGPoint(x: 270, y: y)])
    }
    ctx.strokeLineSegments(between: [CGPoint(x: 90, y: 85), CGPoint(x: 90, y: 135)])
    ctx.strokeLineSegments(between: [CGPoint(x: 270, y: 180), CGPoint(x: 270, y: 206)])
    ctx.strokeLineSegments(between: [CGPoint(x: 270, y: 250), CGPoint(x: 254, y: 240)])
    ctx.addLines(between: [
      CGPoint(x: 270, y: 320), CGPoint(x: 254, y: 310), CGPoint(x: 238, y: 320),
      CGPoint(x: 254, y: 330),
    ])
    ctx.closePath()
    ctx.strokePath()
    for (tip, wing) in [(65, 81), (270, 254)] {
      ctx.addLines(between: [
        CGPoint(x: wing, y: 380), CGPoint(x: tip, y: 390), CGPoint(x: wing, y: 400),
      ])
      ctx.strokePath()
    }
    precondition(VisualRegions.detect(in: ctx.makeImage()!).isEmpty)
  }

  private static func connectors() {
    enum Route { case elbow, stair, curved, returning, fork, twoHeads, diamond, clipped }
    func check(_ route: Route, angle: CGFloat, scale: CGFloat, direction: String? = nil) {
      let ctx = context(420, 420, scale: scale)
      ctx.setFillColor(gray: scale > 1 ? 0.08 : 0.98, alpha: 1)
      ctx.fill(CGRect(x: 0, y: 0, width: 420, height: 420))
      ctx.translateBy(x: 210, y: 210)
      ctx.rotate(by: angle)
      let color =
        scale > 1
        ? CGColor(srgbRed: 0.12, green: 0.74, blue: 0.84, alpha: 1)
        : CGColor(srgbRed: 0.88, green: 0.14, blue: 0.12, alpha: 1)
      ctx.setStrokeColor(color)
      ctx.setFillColor(color)
      ctx.setLineWidth(3)
      ctx.setLineCap(.round)
      ctx.setLineJoin(.round)
      let source = CGPoint(x: route == .returning ? 116 : -116, y: -106)
      let corner = CGPoint(x: 0, y: -106)
      let tip = CGPoint(x: 124, y: 0)
      if route == .curved {
        ctx.move(to: source)
        ctx.addArc(tangent1End: corner, tangent2End: .zero, radius: 12)
        ctx.addArc(tangent1End: .zero, tangent2End: tip, radius: 12)
        ctx.addLine(to: tip)
      } else {
        let start = route == .clipped ? CGPoint(x: -225, y: -106) : source
        ctx.addLines(
          between: route == .elbow ? [corner, .zero, tip] : [start, corner, .zero, tip])
      }
      ctx.strokePath()
      if route == .fork {
        ctx.strokeLineSegments(between: [CGPoint(x: 0, y: -60), CGPoint(x: 84, y: -60)])
      }
      if route == .twoHeads {
        ctx.addLines(between: [CGPoint(x: -100, y: -96), source, CGPoint(x: -100, y: -116)])
        ctx.strokePath()
      }
      ctx.addLines(between: [CGPoint(x: 109, y: -10), tip, CGPoint(x: 109, y: 10)])
      if route == .diamond { ctx.addLine(to: CGPoint(x: 94, y: 0)) }
      ctx.drawPath(using: route == .returning || route == .diamond ? .fill : .stroke)
      let regions = VisualRegions.detect(in: ctx.makeImage()!)
      guard let direction else {
        precondition(regions.isEmpty, "Ambiguous connector in \(route) was labeled \(regions)")
        return
      }
      let expected = (scale > 1 ? "cyan" : "red") + " arrow pointing " + direction
      precondition(regions.map(\.name) == [expected], "Unexpected \(route) detection: \(regions)")
      // A bounding-box center falls in empty space. The mark must touch the final shaft.
      let dx = regions[0].bounds.midX * 420 - 210
      let dy = regions[0].bounds.midY * 420 - 210
      precondition((0...124).contains(dx * cos(angle) + dy * sin(angle)))
      precondition(abs(dy * cos(angle) - dx * sin(angle)) <= 1.5)
    }
    check(.elbow, angle: .pi / 2, scale: 1, direction: "down")
    check(.stair, angle: .pi, scale: 2, direction: "left")
    check(.curved, angle: .pi / 4, scale: 1.5, direction: "down right")
    check(.returning, angle: 0, scale: 1, direction: "right")
    for route in [Route.fork, .twoHeads, .diamond, .clipped] {
      check(route, angle: 0, scale: 1)
    }
  }

  private static func visualReferences() {
    // A wide window on the left display. The lower graphic is 80 points
    // away. The one to the right is 140 points away, despite appearing
    // closer when measuring in normalized image coordinates.
    let frame = CGRect(x: -1400, y: 100, width: 1000, height: 400)
    func label(_ name: String) -> AgentTarget {
      AgentTarget(
        source: .visual, label: name, role: "visible text",
        frame: CGRect(x: -1220, y: 190, width: 40, height: 20), canPress: true)
    }
    func graphic(_ name: String, _ x: CGFloat, _ y: CGFloat) -> VisualRegions.Region {
      .init(name: name, bounds: CGRect(x: x - 0.01, y: y - 0.01, width: 0.02, height: 0.02))
    }
    let item = label("Status.")
    let lower = graphic("blue square", 0.2, 0.45)
    let right = graphic("yellow circle", 0.34, 0.25)
    let other = graphic("green triangle", 0.29, 0.25)
    var screen = AgentScreen(app: "Board", targets: [item], frame: frame)
    precondition(screen.nearbyGraphic(to: item, among: [right, lower]) == lower.location)
    precondition(screen.nearbyGraphic(to: item, among: [other, lower]) == nil)
    precondition(screen.nearbyGraphic(to: item, among: [right]) == nil)
    precondition(screen.nearbyGraphic(to: item, among: []) == nil)

    // A trailing OCR period is optional in speech. Preserve the real label
    // and exclude competing names, substrings and duplicates.
    let goal = "Show the shape below status"
    precondition(screen.visualLabel(item, mentionedIn: goal) == "text \"Status.\" · top left")
    precondition(screen.visualLabel(item, mentionedIn: "Show Status2") == nil)
    precondition(screen.visualLabel(item, mentionedIn: "Show all statuses") == nil)
    screen.targets.append(label("Status"))
    precondition(screen.visualLabel(item, mentionedIn: goal) == nil)
    precondition(screen.visualLabel(screen.targets[1], mentionedIn: goal) != nil)
    screen.targets = [item, label("Status?")]
    precondition(screen.visualLabel(item, mentionedIn: goal) == nil)
    screen.targets = [item, item]
    precondition(screen.visualLabel(item, mentionedIn: "Locate Status.") == nil)
  }

  private static func nonTargets() {
    let ctx = context(500, 340)
    ctx.setFillColor(red: 0.16, green: 0.31, blue: 0.77, alpha: 1)
    ctx.fill(CGRect(x: 0, y: 0, width: 500, height: 340))
    ctx.setFillColor(red: 0.25, green: 0.32, blue: 0.79, alpha: 1)
    ctx.fill(CGRect(x: 12, y: 12, width: 74, height: 56))  // low contrast
    ctx.setFillColor(red: 1, green: 0.62, blue: 0.01, alpha: 1)
    ctx.fill(CGRect(x: 22, y: 100, width: 350, height: 6))
    ctx.fill(CGRect(x: -8, y: 141, width: 44, height: 44))  // clipped
    ctx.fill(CGRect(x: 98, y: 124, width: 345, height: 190))  // panel
    let text = NSAttributedString(
      string: "Activity log  •  Undo",
      attributes: [
        NSAttributedString.Key(kCTFontAttributeName as String):
          CTFontCreateWithName("Helvetica" as CFString, 28, nil),
        NSAttributedString.Key(kCTForegroundColorAttributeName as String):
          CGColor(red: 1, green: 0.8, blue: 0, alpha: 1),
      ])
    ctx.textPosition = CGPoint(x: 101, y: 18)
    CTLineDraw(CTLineCreateWithAttributedString(text), ctx)
    precondition(VisualRegions.detect(in: ctx.makeImage()!).isEmpty)
    let empty = context(10, 64)
    precondition(VisualRegions.detect(in: empty.makeImage()!).isEmpty)
    let alpha = context(128, 128)
    alpha.setFillColor(red: 0.08, green: 0.82, blue: 0.18, alpha: 0.4)
    alpha.fill(CGRect(x: 15, y: 15, width: 44, height: 44))
    precondition(VisualRegions.detect(in: alpha.makeImage()!).isEmpty)
  }

  private static func unusualOutlines() {
    let ctx = context(500, 330)
    ctx.setFillColor(red: 1, green: 0.13, blue: 0.07, alpha: 1)
    let polygons: [(Int, CGFloat, CGFloat)] = [
      (3, 77, 58), (4, 220, 58), (6, 321, 12), (8, 412, 20),
    ]
    for (sides, center, radius) in polygons {
      for vertex in 0..<sides {
        let angle = CGFloat(vertex) * 2 * .pi / CGFloat(sides)
        let p = CGPoint(x: center + radius * cos(angle), y: 80 + radius * sin(angle))
        if vertex == 0 { ctx.move(to: p) } else { ctx.addLine(to: p) }
      }
      ctx.fillPath()
    }
    ctx.fillEllipse(in: CGRect(x: 20, y: 200, width: 118, height: 68))
    ctx.fillEllipse(in: CGRect(x: 175, y: 175, width: 120, height: 120))
    ctx.clear(CGRect(x: 223, y: 222, width: 24, height: 24))
    ctx.fill(CGRect(x: 340, y: 200, width: 120, height: 64))
    ctx.fill(CGRect(x: 368, y: 172, width: 64, height: 120))
    let regions = VisualRegions.detect(in: ctx.makeImage()!)
    precondition(regions.isEmpty, "Unexpected irregular shape: \(regions)")
  }

  private static func noise() {
    let ctx = context(640, 480)
    let bytes = ctx.data!.assumingMemoryBound(to: UInt8.self)
    var state: UInt32 = 0xCC620A
    for y in 0..<ctx.height {
      for x in 0..<ctx.width {
        let pixel = y * ctx.bytesPerRow + x * 4
        state = 1_664_525 &* state &+ 1_013_904_223
        for channel in 0..<3 {
          bytes[pixel + channel] = UInt8(truncatingIfNeeded: state >> (8 * (channel + 1)))
        }
        bytes[pixel + 3] = 255
      }
    }
    precondition(VisualRegions.detect(in: ctx.makeImage()!).isEmpty)
    let grid = context(400, 360)
    grid.setFillColor(red: 0.1, green: 0.8, blue: 0.2, alpha: 1)
    for y in 0..<4 {
      for x in 0..<6 {
        grid.fill(CGRect(x: 20 + 58 * x, y: 20 + 65 * y, width: 30, height: 30))
      }
    }
    precondition(VisualRegions.detect(in: grid.makeImage()!).isEmpty)
  }
}
