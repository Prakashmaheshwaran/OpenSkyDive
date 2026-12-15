import CoreGraphics
import Foundation

/// Entirely synthetic. No Screen Recording, desktop operations, external API or OCR.
/// Check how well the planner reads, points to and manipulates a canvas with no AX labels.
@main
enum VisualModelExercise {
  private static func canvas() throws -> AgentScreen {
    guard
      let context = CGContext(
        data: nil, width: 800, height: 520, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { throw Failure("Could not allocate the canvas.") }
    context.setFillColor(gray: 0.95, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: 800, height: 520))
    context.setFillColor(red: 0.05, green: 0.2, blue: 0.84, alpha: 1)
    context.fillEllipse(in: CGRect(x: 25, y: 315, width: 150, height: 150))
    context.setFillColor(red: 0.95, green: 0.12, blue: 0.03, alpha: 1)
    context.fill(CGRect(x: 295, y: 90, width: 125, height: 125))
    context.setFillColor(red: 0.20, green: 0.7, blue: 0.32, alpha: 1)
    context.fillEllipse(in: CGRect(x: 595, y: 255, width: 165, height: 165))
    guard let image = context.makeImage() else { throw Failure("Could not render the canvas.") }
    return AgentScreen(
      app: "Canvas", title: "Design", image: image,
      frame: CGRect(x: 0, y: 0, width: 800, height: 520), regions: VisualRegions.detect(in: image))
  }

  static func main() async throws {
    guard OnDeviceModel.vision else {
      print("SKIPPED. This test needs the Apple Intelligence vision model.")
      return
    }
    let model = OnDeviceModel()
    let screen = try canvas()
    let blue = CGPoint(x: 100, y: 130)
    let red = CGPoint(x: 357.5, y: 367.5)
    let green = CGPoint(x: 677.5, y: 182.5)
    let cases: [(String, AgentDecision.Action, [CGPoint], [String])] = [
      ("Show me the green dot.", .mark, [green], []),
      ("Point to the red square.", .mark, [red], []),
      ("Where is the blue circle?", .mark, [blue], []),
      ("What color is the only square?", .answer, [], ["red"]),
      ("How many circles are on this screen?", .answer, [], ["2", "two"]),
      ("What color is the circle on the right?", .answer, [], ["green"]),
      ("Move the square onto the green circle.", .drag, [red, green], []),
      ("Click the green circle.", .click, [green], []),
    ]
    var success = 0
    for (goal, action, centers, answers) in cases {
      do {
        var input = AgentRequest(goal: goal, screen: screen, shortcuts: DirectInput.shortcuts)
        if let intent = try await model.interpret(goal) { input.scope(to: intent) }
        let proposal = try await model.next(input)
        try proposal.validate(for: input)
        let coordinates = centers.isEmpty ? [] : try proposal.normalizedPoints()
        let words = proposal.value.lowercased().split { !$0.isLetter && !$0.isNumber }.map(
          String.init)
        let valid =
          proposal.action == action && coordinates.count == centers.count
          && zip(coordinates, centers).allSatisfy { p, center in
            hypot(p.x * screen.frame.width - center.x, p.y * screen.frame.height - center.y) < 50
          }
          && (answers.isEmpty || answers.contains(where: words.contains))
        if valid { success += 1 }
        print("\(valid ? "PASS" : "FAIL") \(goal) → \(proposal.action.rawValue) \(proposal.value)")
      } catch { print("FAIL \(goal) · \(error)") }
    }
    print("Completed \(success)/\(cases.count) visual proposals.")
    if success != cases.count { exit(1) }
  }
}
