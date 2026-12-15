import CoreGraphics
import CoreText
import Foundation

// Original Mac-style boards. Drawing, OCR, landmarks, and proposals use only in-memory fixtures.
// The planner never receives expected hit regions and no proposal is ever executed.
private let canvasWidth: CGFloat = 1000
private let canvasHeight: CGFloat = 680
private let toolbar = 0xF3F5F9
private let line = 0xD7DCE7
private let ink = 0x25304B
private let gray = 0x727B90
private let teal = 0x09A982
private let blue = 0x216BFA
private let orange = 0xF38928
private let purple = 0x8B50D7
private let red = 0xF14C4C
private func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { .init(x: x, y: y) }
private func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect {
  .init(x: x, y: y, width: w, height: h)
}
private func color(_ rgb: Int) -> CGColor {
  CGColor(
    srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
    blue: CGFloat(rgb & 255) / 255, alpha: 1)
}

private final class CanvasPage {
  let ctx = CGContext(
    data: nil, width: Int(canvasWidth), height: Int(canvasHeight), bitsPerComponent: 8,
    bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
  func box(
    _ frame: CGRect, _ rgb: Int, radius: CGFloat = 0, border: Int? = nil, weight: CGFloat = 1
  ) {
    ctx.addPath(
      CGPath(roundedRect: frame, cornerWidth: radius, cornerHeight: radius, transform: nil))
    ctx.setFillColor(color(rgb))
    if let border {
      ctx.setStrokeColor(color(border))
      ctx.setLineWidth(weight)
    }
    ctx.drawPath(using: border == nil ? .fill : .fillStroke)
  }
  func dot(_ pos: CGPoint, _ radius: CGFloat, _ rgb: Int) {
    ctx.setFillColor(color(rgb))
    ctx.fillEllipse(in: rect(pos.x - radius, pos.y - radius, radius * 2, radius * 2))
  }
  func path(_ points: [CGPoint], _ rgb: Int, _ width: CGFloat = 1, dash: [CGFloat] = []) {
    ctx.setStrokeColor(color(rgb))
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.setLineWidth(width)
    ctx.setLineDash(phase: 0, lengths: dash)
    ctx.addLines(between: points)
    ctx.strokePath()
    ctx.setLineDash(phase: 0, lengths: [])
  }
  func text(
    _ value: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat = 14, _ rgb: Int = ink,
    bold: Bool = false
  ) {
    let font = CTFontCreateWithName(
      (bold ? "HelveticaNeue-Bold" : "HelveticaNeue") as CFString, size, nil)
    let attrs: [NSAttributedString.Key: Any] = [
      .init(kCTFontAttributeName as String): font,
      .init(kCTForegroundColorAttributeName as String): color(rgb),
    ]
    let t = CTLineCreateWithAttributedString(NSAttributedString(string: value, attributes: attrs))
    ctx.saveGState()
    ctx.translateBy(x: x, y: y)
    ctx.scaleBy(x: 1, y: -1)
    ctx.textMatrix = .identity
    ctx.textPosition = .zero
    CTLineDraw(t, ctx)
    ctx.restoreGState()
  }
  init(_ title: String, _ mode: String) {
    ctx.translateBy(x: 0, y: canvasHeight)
    ctx.scaleBy(x: 1, y: -1)
    box(rect(0, 0, canvasWidth, canvasHeight), 0xFFFFFF)
    box(rect(0, 0, canvasWidth, 55), toolbar)
    for (i, tint) in [0xFB6059, 0xFABB2D, 0x2AC842].enumerated() {
      dot(point(22 + CGFloat(i) * 20, 27), 6, tint)
    }
    text("Boards", 93, 33, 15, gray)
    text("/", 160, 33, 15, gray)
    text(title, 180, 33, 17, ink, bold: true)
    text("Undo       Redo", 555, 32, 14, gray)
    box(rect(711, 11, 150, 32), 0xFFFFFF, radius: 9, border: line)
    text(mode, 730, 32, 14, ink, bold: true)
    box(rect(888, 11, 90, 32), 0xE7EDFB, radius: 9, border: 0xCCD9F5)
    text("Share", 912, 32, 14, blue, bold: true)
    box(rect(0, 55, canvasWidth, 1), line)
    box(rect(1, 56, 59, 624), 0xF9FAFC)
    box(rect(60, 56, 1, 624), line)
    for y in stride(from: 80, through: 649, by: 24) {
      for x in stride(from: 80, through: 992, by: 24) {
        dot(point(CGFloat(x), CGFloat(y)), 1, 0xD8DCE5)
      }
    }
    box(rect(10, 72, 39, 39), 0xD9E6FE, radius: 8)
    path([point(23, 80), point(39, 94), point(31, 95), point(27, 102), point(23, 80)], blue, 2.5)
    box(rect(20, 132, 20, 16), 0xF9FAFC, radius: 2, border: gray, weight: 1.8)
    path([point(20, 191), point(39, 173), point(30, 173), point(39, 173), point(39, 181)], gray, 2)
    text("T", 23, 237, 21, gray, bold: true)
    path([point(18, 262), point(42, 262)], line)
    text("+", 22, 304, 24, gray)
    box(rect(78, 635, 173, 31), 0xFFFFFF, radius: 8, border: line)
    text("−       100%       +", 99, 655, 14, gray, bold: true)
    text("Saved locally", 876, 659, 13, gray)
  }
  func card(_ x: CGFloat, _ y: CGFloat, _ tint: Int, _ title: String, _ detail: String) {
    box(rect(x + 2, y + 5, 184, 96), 0xEAEFF4, radius: 13)
    box(rect(x, y, 184, 96), 0xFFFFFF, radius: 13, border: 0xBEC7D9, weight: 1.4)
    dot(point(x + 21, y + 30), 7, tint)
    text(title, x + 39, y + 36, 19, ink, bold: true)
    text(detail, x + 17, y + 70, 14, gray)
  }
  var image: CGImage { ctx.makeImage()! }
}

// Miss distances are zero inside the actual shape. Allow ten pixels along either
// shaft of the thin arrow, and only the visible 14 × 14 boxes for resize handles.
private enum HitRegion {
  case rect(CGRect)
  case disk(CGPoint, CGFloat)
  case connector([CGPoint], CGFloat)
  func miss(_ q: CGPoint) -> CGFloat {
    switch self {
    case .disk(let c, let radius): return max(0, hypot(c.x - q.x, c.y - q.y) - radius)
    case .connector(let points, let radius):
      return zip(points, points.dropFirst()).map { a, b in
        let dx = b.x - a.x
        let dy = b.y - a.y
        let t = max(0, min(1, ((q.x - a.x) * dx + (q.y - a.y) * dy) / (dx * dx + dy * dy)))
        return max(0, hypot(a.x + t * dx - q.x, a.y + t * dy - q.y) - radius)
      }.min() ?? .infinity
    case .rect(let f):
      return hypot(max(f.minX - q.x, 0, q.x - f.maxX), max(f.minY - q.y, 0, q.y - f.maxY))
    }
  }
}
private struct CanvasGoal {
  let op: AgentDecision.Action
  let text: String
  let expected: [HitRegion]
  init(_ op: AgentDecision.Action, _ text: String, _ expected: HitRegion...) {
    self.op = op
    self.text = text
    self.expected = expected
  }
}
private struct CanvasFixture {
  let name: String
  let image: CGImage
  let goals: [CanvasGoal]
}
private func flow() -> CanvasFixture {
  let canvas = CanvasPage("Newsletter workflow", "Flow editor")
  canvas.text("Issue 48", 104, 117, 24, ink, bold: true)
  canvas.text("Publishing steps", 105, 143, 15, gray)
  canvas.path([point(304, 337), point(396, 337)], gray, 3)
  canvas.path([point(387, 331), point(396, 337), point(387, 343)], gray, 3)
  canvas.path([point(580, 337), point(645, 337), point(645, 198), point(750, 198)], teal, 3)
  canvas.path([point(741, 191), point(750, 198), point(741, 205)], teal, 3)
  canvas.path([point(645, 337), point(645, 494), point(750, 494)], 0x9967CF, 3)
  canvas.path([point(741, 487), point(750, 494), point(741, 501)], 0x9967CF, 3)
  canvas.dot(point(645, 337), 5, ink)
  canvas.text("Approved", 665, 181, 14, teal, bold: true)
  canvas.text("Declined", 665, 476, 14, 0x9967CF, bold: true)
  canvas.card(120, 289, blue, "Draft", "Collect submissions")
  canvas.card(396, 289, orange, "Review", "Editorial check")
  canvas.card(750, 150, teal, "Publish", "Send to subscribers")
  canvas.card(750, 446, purple, "Archive", "Move to storage")
  return CanvasFixture(
    name: "flow", image: canvas.image,
    goals: [
      CanvasGoal(
        .mark, "Point to the Review card on this diagram.", .rect(rect(396, 289, 184, 96))),
      CanvasGoal(.click, "Click the Publish card.", .rect(rect(750, 150, 184, 96))),
      CanvasGoal(
        .mark, "Show me the purple arrow connecting Review to Archive.",
        .connector([point(645, 337), point(645, 494), point(750, 494)], 10)),
    ])
}
private func palette() -> CanvasFixture {
  let canvas = CanvasPage("Color study", "Shape editor")
  canvas.text("Composition B", 108, 128, 23, ink, bold: true)
  canvas.text("Autumn collection", 109, 153, 14, gray)
  canvas.dot(point(222, 314), 68, orange)
  canvas.dot(point(808, 268), 56, orange)
  canvas.box(rect(422, 190, 125, 125), purple)
  canvas.box(rect(191, 467, 179, 76), blue)
  canvas.dot(point(511, 483), 63, 0x30BB55)
  canvas.box(rect(727, 403, 135, 135), 0xF0C320)
  return CanvasFixture(
    name: "palette", image: canvas.image,
    goals: [
      CanvasGoal(
        .mark, "Point to the green circle below the purple square.", .disk(point(511, 483), 63)),
      CanvasGoal(
        .click, "Click the orange circle to the right of the purple square.",
        .disk(point(808, 268), 56)),
      CanvasGoal(
        .drag, "Drag the purple square onto the left orange circle.",
        .rect(rect(422, 190, 125, 125)), .disk(point(222, 314), 68)),
    ])
}
private func resize() -> CanvasFixture {
  let canvas = CanvasPage("Mobile layout", "Arrange")
  canvas.text("Hero banner", 149, 152, 23, ink, bold: true)
  canvas.text("Section 2", 150, 177, 14, gray)
  canvas.box(rect(154, 224, 410, 181), 0x35C8AB, radius: 1, border: blue, weight: 2)
  canvas.path([point(783, 175), point(783, 600)], 0xF0BFC2, 1.2, dash: [5, 5])
  canvas.path([point(142, 536), point(900, 536)], 0xF0BFC2, 1.2, dash: [5, 5])
  canvas.dot(point(783, 536), 18, red)
  for x: CGFloat in [154, 359, 564] {
    for y: CGFloat in [224, 314.5, 405] where x != 359 || y != 314.5 {
      canvas.box(rect(x - 6, y - 6, 12, 12), 0xFFFFFF, radius: 2, border: blue, weight: 2)
    }
  }
  canvas.box(rect(292, 420, 135, 30), 0xEAF0FB, radius: 9)
  canvas.text("410 × 181", 324, 440, 14, blue, bold: true)
  return CanvasFixture(
    name: "resize", image: canvas.image,
    goals: [
      CanvasGoal(
        .mark, "Point to the bottom-right resize handle of the selected rectangle.",
        .rect(rect(557, 398, 14, 14))),
      CanvasGoal(
        .click, "Click the top-left resize handle of the selection.", .rect(rect(147, 217, 14, 14))),
      CanvasGoal(
        .drag, "Drag the lower-right resize handle of the selected rectangle to the red dot.",
        .rect(rect(557, 398, 14, 14)), .disk(point(783, 536), 18)),
    ])
}

@main @MainActor enum CanvasExercise {
  /// A proposal may target an OCR label directly or choose pixel coordinates.
  /// Both must land on the same geometry. A drag must get both endpoints right.
  private static func misses(
    _ step: AgentDecision, _ goal: CanvasGoal, _ screen: AgentScreen
  ) throws -> [CGFloat]? {
    let points: [CGPoint]
    if step.action == goal.op {
      points = try step.normalizedPoints().map {
        point($0.x * (canvasWidth - 1), $0.y * (canvasHeight - 1))
      }
    } else if (step.action == .point && goal.op == .mark)
      || (step.action == .press && goal.op == .click),
      let frame = screen.target(step.value)?.frame
    {
      points = [point(frame.midX, frame.midY)]
    } else {
      return nil
    }
    guard points.count == goal.expected.count else { return nil }
    return zip(points, goal.expected).map { $1.miss($0) }
  }

  static func main() async throws {
    let flags = CommandLine.arguments.dropFirst()
    guard flags.allSatisfy({ ["--ollama", "--trace"].contains($0) }) else {
      print("Usage: CanvasExercise [--ollama] [--trace]")
      exit(2)
    }
    guard let planner = await exercisePlanner(flags) else { exit(1) }
    guard flags.contains("--ollama") || OnDeviceModel.vision else {
      print("SKIPPED. These fixtures need Apple Intelligence vision support or --ollama.")
      return
    }
    var total = 0
    var passed = 0
    for fixture in [flow(), palette(), resize()] {
      let snapshot = WindowContext.Snapshot(
        pid: 999981, app: "Boards", title: "Document", frame: rect(0, 0, canvasWidth, canvasHeight))
      guard let words = await WindowStream.text(in: fixture.image, refining: true) else {
        throw Failure("OCR unavailable for the \(fixture.name) fixture.")
      }
      var screen = DesktopSession.describe(snapshot, image: fixture.image, labels: words)
      screen.regions = VisualRegions.detect(in: fixture.image)
      if flags.contains("--trace") {
        print(
          "\(fixture.name) · \(screen.targets.map(\.label)) · \(screen.landmarks.map(\.location))")
      }
      for goal in fixture.goals {
        total += 1
        do {
          var input = AgentRequest(
            goal: goal.text, screen: screen, shortcuts: DirectInput.shortcuts)
          if let intent = try await planner.interpret(goal.text) { input.scope(to: intent) }
          let proposal = try await planner.next(input)
          try proposal.validate(for: input)
          let errors = try misses(proposal, goal, screen)
          let hit = errors?.allSatisfy { $0 == 0 } == true
          if hit { passed += 1 }
          let distances = errors?.map { String(format: "%.1f", Double($0)) }.joined(separator: ", ")
          let score = distances.map { "\($0) px outside" } ?? "expected \(goal.op.rawValue)"
          print(
            "\(hit ? "PASS" : "FAIL") \(goal.text) → \(proposal.action.rawValue) \(proposal.value) · \(score)"
          )
        } catch {
          print("FAIL \(goal.text) · \(error)")
        }
      }
    }
    print("Completed \(passed)/\(total) canvas proposals. No desktop actions performed.")
    exit(passed == total ? 0 : 1)
  }
}
