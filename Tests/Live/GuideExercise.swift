import Foundation

/// Real local planners, simulated windows and simulated clicks by a learner.
/// No microphone, screen capture, event posting or access to running apps.
@main @MainActor enum GuideExercise {
  final class Lesson: AgentEnvironment {
    var screen = AgentScreen(app: "Wavebench")
    var hint: String?
    var writes = 0

    func display(_ title: String, choices: [String], selected: String? = nil, pointer: Int? = nil) {
      screen = AgentScreen(
        app: "Wavebench", title: title, frame: CGRect(x: 0, y: 0, width: 360, height: 300))
      for (i, choice) in choices.enumerated() {
        let rect = CGRect(x: 30, y: 45 + i * 40, width: 215, height: 30)
        screen.targets.append(
          .init(
            source: .native(i), label: choice, role: selected == nil ? "Button" : "RadioButton",
            frame: rect, canPress: true, selected: selected.map { $0 == choice }))
        if pointer == i { screen.requestPointer = CGPoint(x: rect.midX, y: rect.midY) }
      }
      hint = nil
    }

    func observe(after: ContinuousClock.Instant?) async throws -> AgentScreen { screen }
    func perform(_ step: AgentDecision, on screen: AgentScreen) async throws -> AgentReceipt {
      writes += 1
      throw Failure("A lesson must never perform input.")
    }
    func show(_ step: AgentDecision, on screen: AgentScreen) async throws -> String {
      guard let item = screen.target(step.value) else { throw Failure("Missing target.") }
      hint = item.label
      return "Highlighted " + item.label
    }
    func status(_ message: String, step: Int) {}
    func stop() {}
  }

  static func main() async {
    let flags = CommandLine.arguments.dropFirst()
    guard flags.allSatisfy({ ["--ollama", "--trace"].contains($0) }),
      let planner = await exercisePlanner(flags)
    else { exit(2) }
    let lesson = Lesson()
    let goal = "Show me how to change export quality to Uncompressed."
    var path: GuideTrail?
    var passed = 0
    func ask(_ request: String, after prior: GuideTrail? = nil, grade: (String) -> Bool) async {
      let loop = AgentLoop(planner: planner, desktop: lesson)
      do {
        let result = try await loop.run(
          .init(
            goal: request, guidanceOnly: true,
            screen: .init(app: "Desktop"), guide: prior))
        let success = grade(result) && lesson.writes == 0
        if success { passed += 1 }
        path = loop.guide
        print(success ? "PASS" : "FAIL", lesson.screen.title)
        if !success || flags.contains("--trace") { print("  " + result.debugDescription) }
      } catch {
        print("FAIL", lesson.screen.title, error.localizedDescription)
        path = nil
      }
    }
    lesson.display("Mix", choices: ["Undo edit", "Playback", "Export settings", "Share mix"])
    await ask(goal) { _ in lesson.hint == "Export settings" }
    let first = path
    lesson.display(
      "Export settings", choices: ["Economy", "Uncompressed", "Balanced"], selected: "Balanced")
    await ask(goal, after: first) { _ in first?.steps.count == 1 && lesson.hint == "Uncompressed" }
    let second = path
    lesson.display(
      "Export settings · quality applied", choices: ["Economy", "Uncompressed", "Balanced"],
      selected: "Uncompressed")
    await ask(goal, after: second) { result in
      second?.steps.count == 2 && lesson.hint == nil
        && result.localizedCaseInsensitiveContains("Uncompressed")
    }
    let controls = ["Voice isolation", "Pan", "Echo reduction", "Fade in"]
    // Same question and window, different positions. Only the pointer moves.
    for i in [2, 0] {
      lesson.display("Audio controls", choices: controls, pointer: i)
      await ask("Which control am I pointing at? Give me just its label.") { result in
        result.localizedCaseInsensitiveContains(controls[i])
          && !controls.enumerated().contains {
            $0.offset != i && result.localizedCaseInsensitiveContains($0.element)
          }
      }
    }
    print("Completed \(passed)/5 guidance checks. \(lesson.writes) attempted actions.")
    exit(passed == 5 && lesson.writes == 0 ? 0 : 1)
  }
}
