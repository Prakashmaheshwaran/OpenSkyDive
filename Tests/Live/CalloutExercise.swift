import Foundation

/// Laptop-scale synthetic toolbar. No windows or input events are created.
@main @MainActor enum CalloutExercise {
  static func main() async throws {
    let flags = CommandLine.arguments.dropFirst()
    guard flags.allSatisfy({ ["--ollama", "--trace"].contains($0) }),
      let planner = await exercisePlanner(flags)
    else { exit(2) }
    let names = [
      "Insert", "Trim", "Arrange", "Replace", "Color balance", "Rotate", "Restore", "Export",
      "Search",
    ]
    let controls: [AgentTarget] = names.enumerated().map { i, name in
      AgentTarget(
        source: .native(i), label: name, role: "Button",
        frame: CGRect(x: 15 + i * 106, y: 42, width: 96, height: 28), canPress: true)
    }
    let screen = AgentScreen(
      app: "Studio", title: "Poster", targets: controls,
      frame: CGRect(x: 0, y: 0, width: 1024, height: 700))
    let cases: [(String, [String])] = [
      ("Where are Rotate and Trim?", ["Rotate", "Trim"]),
      ("Show me both Search and Export at the same time.", ["Search", "Export"]),
      ("Point out Arrange, Replace and Insert in that order.", ["Arrange", "Replace", "Insert"]),
      ("Highlight the controls for cropping and adjusting colors.", ["Trim", "Color balance"]),
      ("Where do I change the colors?", []),
      ("Point out the button to the right of Insert.", []),
      ("How do I rotate this and then export it?", []),
      ("Show me Rotate and the missing Layers panel.", []),
    ]
    var passed = 0
    for (goal, expected) in cases {
      do {
        var input = AgentRequest(goal: goal, guidanceOnly: true, screen: screen)
        if let intent = try await planner.interpret(goal) { input.scope(to: intent) }
        var labels = [String]()
        if let request = CalloutRequest(input) {
          labels = try await planner.callouts(request)?.map(\.label) ?? []
        }
        let ok = labels == expected
        if ok { passed += 1 }
        print(ok ? "PASS" : "FAIL", goal)
        if !ok || flags.contains("--trace") {
          print("  Mode", input.intent?.mode.rawValue ?? "?", "expected", expected, "shown", labels)
        }
      } catch { print("FAIL", goal, error.localizedDescription) }
    }
    print("Completed \(passed)/\(cases.count) callout checks. No desktop input.")
    exit(passed == cases.count ? 0 : 1)
  }
}
