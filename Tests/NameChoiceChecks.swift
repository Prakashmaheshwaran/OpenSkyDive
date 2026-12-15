import Foundation

@MainActor enum NameChoiceChecks {
  private struct Planner: AgentPlanning {
    let label: String
    var quantity = "one"
    func interpret(_ goal: String) async throws -> AgentIntent? {
      AgentIntent(mode: .act, app: "", interaction: .navigation)
    }
    func textCheck(_ question: TextCheck, goal: String) async throws -> String? {
      switch question {
      case .selection: quantity
      case .continuation: "data"
      default: nil
      }
    }
    func next(_ input: AgentRequest) async throws -> AgentDecision {
      input.history.isEmpty ? .init(.press, label) : .init(.done, "Changed")
    }
  }

  private final class Desk: AgentEnvironment {
    var inputs = [String]()
    var screen = AgentScreen(app: "Demo", frame: CGRect(x: 0, y: 0, width: 300, height: 300))
    init() {
      for (index, label) in ["Follow Casey Lin", "Follow Casey Cole", "Follow Devon"].enumerated() {
        screen.targets.append(
          .init(
            source: .native(index), label: label, role: "CheckBox",
            frame: CGRect(x: 0, y: index * 100, width: 300, height: 100), canPress: true,
            selected: false))
      }
    }
    func observe(after: ContinuousClock.Instant?) async throws -> AgentScreen { screen }
    func perform(_ step: AgentDecision, on view: AgentScreen) async throws -> AgentReceipt {
      inputs.append(step.value)
      if let index = screen.targets.firstIndex(where: { $0.label == step.value }) {
        screen.targets[index].selected = true
      }
      return .init(summary: step.value)
    }
    func show(_ step: AgentDecision, on screen: AgentScreen) async throws -> String { "" }
    func status(_ message: String, step: Int) {}
    func stop() {}
  }

  static func run() async throws {
    let desk = Desk()
    let goal = "Follow Casey"
    let request = AgentRequest(goal: goal, screen: desk.screen)
    let choices = ["Follow Casey Lin", "Follow Casey Cole"]
    let first = AgentLoop(planner: Planner(label: choices[0]), desktop: desk)
    let question = try await first.run(request)
    precondition(first.turn.question?.choices == choices && desk.inputs.isEmpty)
    precondition(request.overlappingNames(.init(.click, "500,120"), request: goal) == choices)
    precondition(request.overlappingNames(.init(.press, "#1"), request: "Follow Casey Lin") == nil)
    precondition(request.overlappingNames(.init(.press, "#1"), request: "Follow Devon") == nil)
    precondition(desk.screen.clarifiedChoice(choices, reply: "Casey") == nil)
    precondition(desk.screen.clarifiedChoice(choices, reply: "Not Cole") == nil)
    precondition(desk.screen.clarifiedChoice(choices, reply: "Lin or Cole") == nil)
    precondition(desk.screen.clarifiedChoice(choices, reply: "Cole")?.label == choices[1])
    var memory = AgentMemory()
    memory.append(goal, question, turn: first.turn)
    func attempt(_ label: String, reply: String = "Casey Cole") async throws {
      _ = try await AgentLoop(planner: Planner(label: label), desktop: desk).run(
        .init(
          goal: reply, memory: memory, screen: desk.screen))
    }
    try await attempt(choices[0])
    try await attempt("Follow Devon")
    try await attempt(choices[1], reply: "Casey")
    desk.screen.partial = true
    try await attempt(choices[1])
    desk.screen.partial = false
    let removed = desk.screen.targets.removeFirst()
    try await attempt(choices[1])
    desk.screen.targets.insert(removed, at: 0)
    precondition(desk.inputs.isEmpty)
    try await attempt(choices[1])
    precondition(desk.inputs == [choices[1]])
    let bulk = Desk()
    let batch = AgentLoop(planner: Planner(label: choices[0], quantity: "matching"), desktop: bulk)
    _ = try await batch.run(.init(goal: "Follow both people named Casey", screen: bulk.screen))
    precondition(bulk.inputs == [choices[0]] && batch.turn.question == nil)
  }
}
