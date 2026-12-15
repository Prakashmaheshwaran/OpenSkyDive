import CoreGraphics
import Foundation

/// Only generated pixels carry history. Paired cases have the same question,
/// current image and native labels, but different correct answers.
@main @MainActor enum VisualHistoryExercise {
  private enum Ink {
    case blue, red, green

    func fill(_ context: CGContext) {
      switch self {
      case .blue: context.setFillColor(red: 0.05, green: 0.27, blue: 0.95, alpha: 1)
      case .red: context.setFillColor(red: 0.92, green: 0.07, blue: 0.1, alpha: 1)
      case .green: context.setFillColor(red: 0.03, green: 0.67, blue: 0.23, alpha: 1)
      }
    }
  }

  private enum Scene {
    case bars(CGFloat, CGFloat, CGFloat)
    case marker(CGFloat)
    case canvas(Ink?)
    case flash(Bool)

    func render() throws -> AgentScreen {
      let frame = CGRect(x: 0, y: 0, width: 600, height: 400)
      guard
        let ctx = CGContext(
          data: nil, width: 600, height: 400, bitsPerComponent: 8, bytesPerRow: 0,
          space: CGColorSpaceCreateDeviceRGB(),
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
      else { throw Failure("Could not allocate the synthetic window.") }
      ctx.setFillColor(gray: 0.93, alpha: 1)
      ctx.fill(frame)
      ctx.setFillColor(gray: 1, alpha: 1)
      ctx.fill(CGRect(x: 12, y: 12, width: 576, height: 346))
      for x in [24, 44, 64] {
        ctx.setFillColor(gray: 0.6, alpha: 1)
        ctx.fillEllipse(in: CGRect(x: x, y: 373, width: 12, height: 12))
      }
      switch self {
      case .bars(let left, let middle, let right):
        ctx.setFillColor(gray: 0.36, alpha: 1)
        ctx.fill(CGRect(x: 45, y: 46, width: 510, height: 4))
        for (i, pair) in zip([Ink.red, .green, .blue], [left, middle, right]).enumerated() {
          pair.0.fill(ctx)
          ctx.fill(CGRect(x: CGFloat(85 + 160 * i), y: 50, width: 110, height: pair.1))
        }
      case .marker(let x):
        ctx.setFillColor(gray: 0.8, alpha: 1)
        ctx.fill(CGRect(x: 100, y: 180, width: 400, height: 10))
        Ink.blue.fill(ctx)
        ctx.fillEllipse(in: CGRect(x: x - 60, y: 125, width: 120, height: 120))
      case .canvas(let ink):
        Ink.green.fill(ctx)
        ctx.fillEllipse(in: CGRect(x: 100, y: 110, width: 150, height: 150))
        if let ink {
          ink.fill(ctx)
          ctx.fill(CGRect(x: 350, y: 110, width: 150, height: 150))
        }
      case .flash(let visible):
        Ink.blue.fill(ctx)
        ctx.fill(CGRect(x: 70, y: 135, width: 100, height: 100))
        if visible {
          Ink.red.fill(ctx)
          ctx.move(to: CGPoint(x: 360, y: 300))
          ctx.addLine(to: CGPoint(x: 245, y: 80))
          ctx.addLine(to: CGPoint(x: 475, y: 80))
          ctx.closePath()
          ctx.fillPath()
        }
      }
      guard let image = ctx.makeImage() else { throw Failure("Could not render the window.") }
      return AgentScreen(
        app: "Prismboard", title: "Untitled",
        targets: [
          .init(
            source: .native(0), label: "Untitled", role: "StaticText",
            frame: CGRect(x: 245, y: 8, width: 110, height: 24), canPress: false)
        ], image: image, frame: frame)
    }
  }

  private struct Trial {
    let question: String
    let earlier: [Scene]
    let current: Scene
    let accepted: [String]

    init(_ question: String, _ earlier: [Scene], _ current: Scene, _ accepted: String...) {
      self.question = question
      self.earlier = earlier
      self.current = current
      self.accepted = accepted
    }

    func request() throws -> AgentRequest {
      var input = AgentRequest(goal: question, screen: try current.render())
      // Exercise the answer planner in isolation, with no action capability.
      input.scope(to: .init(mode: .answer, app: "", interaction: .navigation))
      input.visualTimeline = VisualTimeline()
      let now = ContinuousClock.now
      for (i, scene) in earlier.enumerated() {
        let screen = try scene.render()
        let instant = now - .seconds(earlier.count - i)
        input.timeline.observe(screen, now: instant)
        input.visualTimeline.observe(screen, now: instant)
      }
      guard input.timeline.changes(endingAt: input.screen) == nil else {
        throw Failure("A native label leaked the answer.")
      }
      guard input.visualTimeline.comparison(endingAt: input.screen) != nil else {
        throw Failure("The visual history did not produce a comparison.")
      }
      return input
    }

    func accepts(_ proposal: AgentDecision) -> Bool {
      func words(_ value: String) -> [Substring] {
        value.lowercased().split { !$0.isLetter && !$0.isNumber }
      }
      return proposal.action == .answer && accepted.contains { words($0) == words(proposal.value) }
    }
  }

  private static var trials: [Trial] {
    let chart = Scene.bars(160, 160, 160)
    let growth = "Which bar just grew taller? Give only its color."
    let side = "Which side was the slider knob on before I centered it? Just the side."
    let missing = "What color was the square I just removed? Give only its color."
    return [
      Trial(growth, [.bars(45, 160, 160)], chart, "red"),
      Trial(growth, [.bars(160, 160, 45)], chart, "blue"),
      Trial(side, [.marker(100)], .marker(300), "left", "left side"),
      Trial(side, [.marker(500)], .marker(300), "right", "right side"),
      Trial(missing, [.canvas(.blue)], .canvas(nil), "blue"),
      Trial(missing, [.canvas(.red)], .canvas(nil), "red"),
      Trial(
        "What shape flashed on the canvas and then disappeared? Just the shape.",
        [.flash(false), .flash(true)], .flash(false), "triangle", "a triangle"),
      Trial(
        "Which bar was tallest immediately before this update? Just the color.",
        [.bars(260, 70, 90), .bars(80, 270, 100)], .bars(70, 90, 260), "green"),
    ]
  }

  static func main() async {
    let flags = CommandLine.arguments.dropFirst()
    guard flags.allSatisfy({ $0 == "--trace" || $0 == "--ollama" }) else {
      print("Usage: VisualHistoryExercise [--ollama] [--trace]")
      exit(2)
    }
    guard flags.contains("--ollama") || OnDeviceModel.vision else {
      print("SKIPPED. Apple Intelligence vision is unavailable.")
      return
    }
    guard let planner = await exercisePlanner(flags) else { exit(1) }
    let cases = trials
    var passed = 0
    var rejected = 0
    for (index, trial) in cases.enumerated() {
      var answer = ""
      var success = false
      do {
        let input = try trial.request()
        let proposal = try await planner.next(input)
        answer = proposal.action.rawValue + " " + proposal.value.debugDescription
        if proposal.action != .answer { rejected += 1 }
        try proposal.validate(for: input)
        success = trial.accepts(proposal)
      } catch {
        answer += " " + error.localizedDescription
      }
      if success { passed += 1 }
      print(success ? "PASS" : "FAIL", index + 1, trial.question)
      if !success || flags.contains("--trace") {
        print("  Expected", trial.accepted[0], "· Received", answer)
      }
      fflush(nil)
    }
    print("Completed \(passed)/\(cases.count) visual history questions. \(rejected) non-answers.")
    exit(passed == cases.count ? 0 : 1)
  }
}
