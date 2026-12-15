import Foundation

/// A synthetic settings window. No model, accessibility or event services.
@MainActor
enum ToggleScopeChecks {
  private struct Planner: AgentPlanning {
    var group: String? = "rest"
    var exception: String? = "East"
    var state: String? = "checked"
    var keep: Set<String> = ["East"]
    var protection: String? = "preserve"
    var proposal: String?

    func textCheck(_ question: TextCheck, goal: String) async throws -> String? {
      switch question {
      case .group: return group
      case .preserve(let labels):
        precondition(!labels.contains("Select all"))
        return exception
      case .groupState(let choices):
        precondition(!choices.contains(exception ?? "") && !choices.contains("Select all"))
        return state
      case .groupAction(let verb):
        precondition(verb == "Enable")
        return state == "checked" ? verb : state == "unchecked" ? "undo" : nil
      case .setting(let label): return keep.contains(label) ? protection : "target"
      default: return nil
      }
    }

    func next(_ input: AgentRequest) async throws -> AgentDecision {
      guard let proposal else { throw Failure("Unexpected model proposal") }
      precondition(input.protectedSettings.isSuperset(of: keep))
      return .init(.press, proposal)
    }
  }

  private final class Desk: AgentEnvironment {
    var window: AgentScreen
    var delivered = [String]()
    init(_ input: AgentRequest) { window = input.screen }
    func observe(after: ContinuousClock.Instant?) async throws -> AgentScreen { window }
    func perform(_ step: AgentDecision, on screen: AgentScreen) async throws -> AgentReceipt {
      guard step.action == .press, let item = screen.target(step.value),
        let index = window.targets.firstIndex(of: item), let selected = item.selected
      else { throw Failure("Unexpected bulk or non-toggle action") }
      delivered.append(item.label)
      window.targets[index].selected = !selected
      return AgentReceipt(summary: "Pressed " + item.label, verified: false)
    }
    func show(_ step: AgentDecision, on screen: AgentScreen) async throws -> String {
      throw Failure("Unexpected guidance")
    }
    func status(_ message: String, step: Int) {}
    func stop() {}
  }

  private static func item(
    _ index: Int, _ label: String, _ selected: Bool?, role: String = "CheckBox",
    enabled: Bool = true
  ) -> AgentTarget {
    AgentTarget(
      source: .native(index), label: label, role: role,
      frame: CGRect(x: 12, y: index * 32, width: 100, height: 24),
      canPress: enabled, selected: selected)
  }

  private static func fixture(_ goal: String = "Turn on all except East") -> AgentRequest {
    let targets = [
      item(0, "North", false), item(1, "East", false),
      item(2, "West", false), item(3, "South", true), item(4, "Select all", nil, role: "Button"),
    ]
    var input = AgentRequest(
      goal: goal, screen: .init(app: "Studio", title: "Directions", targets: targets))
    input.scope(to: .init(mode: .act, app: "", interaction: .navigation))
    return input
  }

  private static func expect(_ result: Bool, line: Int = #line) throws {
    guard result else { throw Failure("Toggle scope check failed at line \(line)") }
  }

  private static func uncertain(
    _ input: AgentRequest, _ planner: Planner = Planner(), line: Int = #line
  ) async throws {
    do { _ = try await ToggleScope.resolve(input, with: planner) } catch let error as Failure {
      try expect(error.localizedDescription == ToggleScope.clarify, line: line)
      return
    }
    throw Failure("Expected clarification at line \(line)")
  }

  static func run() async throws {
    var input = fixture()
    guard let scope = try await ToggleScope.resolve(input, with: Planner()) else {
      throw Failure("Missing group plan")
    }
    try expect(scope.protected == ["East"] && scope.items.count == 4)
    try expect(try scope.next(input) == .init(.press, "North"))
    try expect(input.observedSettings == nil)

    func stale(_ mutate: (inout AgentRequest) -> Void, line: Int = #line) throws {
      var changed = input
      mutate(&changed)
      do { _ = try scope.next(changed) } catch is Failure { return }
      throw Failure("Expected stale group at line \(line)")
    }
    try stale { $0.screen.title = "Other" }
    try stale { $0.screen.app = "Elsewhere" }
    try stale { $0.screen.canControl = false }
    try stale { $0.screen.partial = true }
    try stale { $0.screen.targets.remove(at: 1) }
    try stale { $0.screen.targets.append(item(5, "Center", true)) }
    try stale { $0.screen.targets[1].selected = true }
    try stale { $0.screen.targets[1] = item(6, "East", false) }
    try stale { $0.screen.targets[1] = item(1, "East", false, enabled: false) }
    try stale { $0.screen.targets[0] = item(0, "North", false, role: "Switch") }
    try stale { $0.settled = ["North"] }
    input.screen.targets[0].selected = true
    input.settled = ["North"]
    try expect(try scope.next(input) == .init(.press, "West"))
    try stale { $0.screen.targets[0].selected = false }
    input.screen.targets[2].selected = true
    input.settled.insert("West")
    try expect(input.observedSettings == "\"North\" is on. \"West\" is on.")
    try expect(try scope.next(input) == .init(.done, input.observedSettings!))
    input.screen.targets[2].selected = false
    try expect(input.observedSettings == "\"North\" is on. \"West\" is off.")
    for replacement in [
      item(2, "West", nil), item(2, "West", true, role: "Button"),
      item(2, "Other", true), item(2, "North", true),
    ] {
      var changed = input
      changed.screen.targets[2] = replacement
      try expect(changed.observedSettings == nil)
    }
    input.screen.targets[0] = item(0, "API key", true)
    input.settled = ["API key"]
    try expect(input.observedSettings == nil)
    input.screen.targets[0] = item(0, "North", true, role: "RadioButton")
    input.settled = ["North"]
    try expect(input.observedSettings == "\"North\" is on.")
    input.screen.partial = true
    try expect(input.observedSettings == nil)
    input = fixture()
    var guide = input
    guide.scope(to: .init(mode: .guide, app: "", interaction: .navigation))
    try expect(try await ToggleScope.resolve(guide, with: Planner()) == nil)
    try await uncertain(fixture("Turn off all except East and North"))
    try await uncertain(input, Planner(exception: "West"))
    try await uncertain(input, Planner(exception: nil))
    try await uncertain(input, Planner(state: "unclear"))
    try await uncertain(input, Planner(state: nil))
    var partial = input
    partial.screen.partial = true
    try await uncertain(partial)
    var mixed = input
    mixed.screen.targets[0] = item(0, "North", true, role: "Switch")
    try await uncertain(mixed)
    for bad in [
      item(0, "East", true), item(0, "Password", false), item(0, "North", nil),
      item(0, "North", true, role: "RadioButton"), item(0, "North", false, enabled: false),
    ] {
      var invalid = input
      invalid.screen.targets[0] = bad
      try expect(try await ToggleScope.resolve(invalid, with: Planner()) == nil)
    }
    try expect(try await ToggleScope.resolve(input, with: Planner(group: nil)) == nil)
    var prefixed = fixture("Enable everything except East")
    prefixed.screen.targets = [item(0, "Enable North", false), item(1, "Enable East", false)]
    let shared = try await ToggleScope.resolve(prefixed, with: Planner(exception: "Enable East"))
    try expect(try shared?.next(prefixed) == .init(.press, "Enable North"))

    let desk = Desk(input)
    _ = try await AgentLoop(planner: Planner(), desktop: desk).run(input)
    try expect(desk.delivered == ["North", "West"])
    var satisfied = input
    satisfied.screen = desk.window
    let unchanged = Desk(satisfied)
    let reported = try await AgentLoop(planner: Planner(), desktop: unchanged).run(satisfied)
    try expect(unchanged.delivered.isEmpty && !reported.isEmpty)
    let off = fixture("Disable all except East")
    let other = Desk(off)
    _ = try await AgentLoop(planner: Planner(state: "unchecked"), desktop: other).run(off)
    try expect(other.delivered == ["South"])

    let single = fixture("Turn on North but leave East unchanged")
    try await uncertain(single, Planner(group: "individual", protection: nil))
    try await uncertain(single, Planner(group: "individual", protection: "ambiguous"))
    let individual = Planner(group: "individual")
    let plan = try await ToggleScope.resolve(single, with: individual)
    try expect(plan?.protected == ["East", "West", "South"] && plan?.desired == nil)
    try expect(try plan?.next(single) == nil)
    for proposed in ["#2", "#3", "#5"] {
      let isolated = Desk(single)
      var rogue = individual
      rogue.proposal = proposed
      _ = try await AgentLoop(planner: rogue, desktop: isolated).run(single)
      try expect(isolated.delivered.isEmpty)
    }
  }
}
