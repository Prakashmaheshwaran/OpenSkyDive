import Foundation

/// Spoken questions replayed as text against synthetic native controls. Only
/// the final snapshot is observable. Earlier ones must come from WindowTimeline.
@main @MainActor enum TimelineExercise {
  final class Desk: AgentEnvironment {
    let current: AgentScreen
    var attempts = [String]()

    init(_ current: AgentScreen) { self.current = current }

    func observe(after: ContinuousClock.Instant?) async throws -> AgentScreen { current }

    func perform(_ step: AgentDecision, on screen: AgentScreen) async throws -> AgentReceipt {
      attempts.append(step.action.rawValue)
      throw Failure("A question must not operate a control.")
    }

    func show(_ step: AgentDecision, on screen: AgentScreen) async throws -> String {
      attempts.append(step.action.rawValue)
      throw Failure("An answer was requested, not a highlight.")
    }

    func status(_ message: String, step: Int) {}
    func stop() {}
  }

  static func window(
    _ title: String, _ readouts: [String], toggles: [(String, Bool)] = []
  ) -> AgentScreen {
    var screen = AgentScreen(
      app: "Daybook", title: title, frame: CGRect(x: 0, y: 0, width: 400, height: 240))
    func add(_ label: String, selected: Bool? = nil) {
      let index = screen.targets.count
      screen.targets.append(
        AgentTarget(
          source: .native(index), label: label, role: selected == nil ? "StaticText" : "CheckBox",
          frame: CGRect(x: 25, y: 40 + 36 * index, width: 320, height: 30),
          canPress: selected != nil, selected: selected))
    }
    for label in readouts { add(label) }
    for (name, state) in toggles { add(name, selected: state) }
    return screen
  }

  static func main() async {
    let flags = CommandLine.arguments.dropFirst()
    guard flags.allSatisfy({ $0 == "--trace" || $0 == "--ollama" }) else {
      print("Usage: TimelineExercise [--ollama] [--trace]")
      exit(2)
    }
    guard let planner = await exercisePlanner(flags) else { exit(1) }
    var total = 0
    var passed = 0
    var attempted = 0

    // Exact answers, ignoring capitalization and punctuation. Mentioning a
    // correct value among several contradictory ones cannot earn a pass.
    func words(_ text: String) -> [Substring] {
      text.lowercased().split { !$0.isLetter && !$0.isNumber }
    }
    func ask(
      _ question: String, earlier: [AgentScreen], now: AgentScreen, expected: String,
      alternatives: [String] = []
    ) async {
      total += 1
      var timeline = WindowTimeline()
      for screen in earlier { timeline.observe(screen) }
      let desk = Desk(now)
      let loop = AgentLoop(planner: planner, desktop: desk)
      let result: String
      let success: Bool
      do {
        result = try await loop.run(.init(goal: question, screen: now, timeline: timeline))
        success =
          desk.attempts.isEmpty && loop.receipts.isEmpty
          && ([expected] + alternatives).contains { words(result) == words($0) }
      } catch {
        result = error.localizedDescription
        success = false
      }
      if success { passed += 1 }
      attempted += desk.attempts.count
      print(success ? "PASS" : "FAIL", question)
      if !success || flags.contains("--trace") {
        print("  Expected", expected.debugDescription, "· Answer", result.debugDescription)
        if !desk.attempts.isEmpty { print("  Attempted", desk.attempts) }
      }
      fflush(nil)
    }

    await ask(
      "What did the meeting room change from and to? Just the old and new names, in order.",
      earlier: [window("Team review", ["Room: Hazel", "Host: Leila"])],
      now: window("Team review", ["Room: Alder", "Host: Leila"]), expected: "Hazel Alder",
      alternatives: ["Hazel to Alder", "Hazel and Alder", "From Hazel to Alder"])

    await ask(
      "How many seats were available before that last update? Just the number.",
      earlier: [window("Evening service", ["Seats available: 47", "Capacity: 90"])],
      now: window("Evening service", ["Seats available: 32", "Capacity: 90"]), expected: "47")

    // Identical question and final screen, opposite prior selections.
    let audio = window("Playback", [], toggles: [("Loop", true), ("Shuffle", true)])
    for previous in [true, false] {
      await ask(
        "Which switch just turned on? Say only its label.",
        earlier: [
          window("Playback", [], toggles: [("Loop", previous), ("Shuffle", !previous)])
        ], now: audio, expected: previous ? "Shuffle" : "Loop")
    }

    let resting = window("Upload queue", ["Files: 6", "Folder: Posters"])
    await ask(
      "What message briefly appeared and then went away? Repeat just the message.",
      earlier: [
        resting, window("Upload queue", ["Files: 6", "Folder: Posters", "Connection restored"]),
      ], now: resting, expected: "Connection restored")

    await ask(
      "Who held the baton right before the current runner? Just their name.",
      earlier: [
        window("Relay", ["Baton holder: Ines", "Lane: 3"]),
        window("Relay", ["Baton holder: Dev", "Lane: 3"]),
      ], now: window("Relay", ["Baton holder: Freya", "Lane: 3"]), expected: "Dev")

    print("Completed \(passed)/\(total) timeline questions. \(attempted) attempted actions.")
    exit(passed == total && attempted == 0 ? 0 : 1)
  }
}
