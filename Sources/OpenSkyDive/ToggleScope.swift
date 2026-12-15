import Foundation

/// Ask about exclusions before choosing any changes. A group proposal
/// never grants permission to use a bulk button or infer another screen.
/// Each changed setting still has to pass review and come back verified.
struct ToggleScope {
  let initial: AgentScreen
  let items: [AgentTarget]
  let protected: Set<String>
  let desired: Bool?
  var individual: [String: Bool] = [:]

  static let clarify = "Which settings should be on, and which should I leave alone?"
  static func resolve(_ input: AgentRequest, with planner: any AgentPlanning) async throws -> Self?
  {
    let screen = input.screen
    guard input.wantsAction, input.actions.contains(.press), !input.entering,
      !input.editingDraft, input.sourceValue == nil, input.batch == nil,
      input.writtenFields.isEmpty,
      !screen.targets.contains(where: { $0.focused && $0.editable || $0.role == "RadioButton" }),
      input.memory.recent.isEmpty, input.settled.isEmpty, input.feedback.isEmpty
    else { return nil }
    let items = screen.targets.filter { ["CheckBox", "Switch", "Toggle"].contains($0.role) }
    guard (2...12).contains(items.count),
      items.allSatisfy({
        $0.canPress && $0.selected != nil && !$0.editable && !$0.label.hasPrefix("#")
          && !$0.label.isEmpty && $0.label.utf8.count <= 96 && !WindowContext.isSensitive($0.label)
          && screen.target($0.label) == $0
      })
    else { return nil }
    let terms = AgentTarget.terms(input.goal)
    let mentioned = items.filter { !terms.isDisjoint(with: AgentTarget.terms($0.label)) }
    guard !mentioned.isEmpty, let group = try await planner.textCheck(.group, goal: input.goal)
    else { return nil }
    try Task.checkCancellation()
    if group == "rest" {
      let labels = items.map(\.label)
      guard !screen.partial, Set(items.map(\.role)).count == 1,
        let exception = try await planner.textCheck(.preserve(labels), goal: input.goal),
        labels.contains(exception)
      else { throw Failure(clarify) }
      let common = items.dropFirst().reduce(AgentTarget.terms(items[0].label)) {
        $0.intersection(AgentTarget.terms($1.label))
      }
      let explicit = items.filter {
        !terms.subtracting(common).isDisjoint(with: AgentTarget.terms($0.label))
      }
      // Never let one guessed exception discard a second explicit name.
      guard explicit.map(\.label) == [exception] else { throw Failure(clarify) }
      let remaining = labels.filter { $0 != exception }
      let state: String?
      if let first = labels.first?.split(separator: " ").first, first.count > 1,
        labels.allSatisfy({ $0.hasPrefix(String(first) + " ") }),
        terms.contains(first.lowercased()[...])
      {
        guard !["undo", "unclear"].contains(first.lowercased()), first.allSatisfy(\.isLetter) else {
          throw Failure(clarify)
        }
        let direction = try await planner.textCheck(.groupAction(String(first)), goal: input.goal)
        state = direction == String(first) ? "checked" : direction == "undo" ? "unchecked" : nil
      } else {
        state = try await planner.textCheck(.groupState(remaining), goal: input.goal)
      }
      guard state == "checked" || state == "unchecked" else { throw Failure(clarify) }
      return Self(
        initial: screen, items: items, protected: [exception], desired: state == "checked")
    }
    guard group == "individual", (2...6).contains(input.referencedStates.count) else { return nil }
    var protected = Set(items.filter { !input.referencedStates.contains($0) }.map(\.label))
    for item in items where input.referencedStates.contains(item) {
      try Task.checkCancellation()
      guard let decision = try await planner.textCheck(.setting(item.label), goal: input.goal),
        ["target", "preserve"].contains(decision)
      else { throw Failure(clarify) }
      if decision == "preserve" {
        protected.insert(item.label)
      }
    }
    guard !protected.isEmpty else { return nil }
    var scope = Self(initial: screen, items: items, protected: protected, desired: nil)
    for item in items where !protected.contains(item.label) {
      try Task.checkCancellation()
      if let value = try await planner.textCheck(.desired(item.label), goal: input.goal),
        ["enable", "disable"].contains(value)
      {
        scope.individual[item.label] = value == "enable"
      }
    }
    return scope
  }

  func next(_ input: AgentRequest) throws -> AgentDecision? {
    let screen = input.screen
    guard screen.app == initial.app, screen.window == initial.window,
      screen.title == initial.title, screen.canControl,
      !screen.partial,
      items.allSatisfy({ item in
        guard let current = screen.target(item.label), current.role == item.role, current.canPress,
          current.frame == item.frame, let before = item.selected
        else { return false }
        return current.selected == (input.settled.contains(item.label) ? !before : before)
      }),
      screen.targets.filter({ ["CheckBox", "Switch", "Toggle"].contains($0.role) }).count
        == items.count
    else { throw Failure("The available settings changed. Please check the current window.") }
    guard let desired else {
      guard !individual.isEmpty, individual.count + protected.count == items.count else {
        return nil
      }
      if let item = items.first(where: {
        individual[$0.label] != nil && screen.target($0.label)?.selected != individual[$0.label]
      }) {
        guard !input.settled.contains(item.label) else { throw Failure(Self.clarify) }
        return AgentDecision(.press, item.label)
      }
      return AgentDecision(.done, input.observedSettings ?? "Those settings were already in place.")
    }
    if let item = items.first(where: {
      !protected.contains($0.label) && screen.target($0.label)?.selected != desired
    }) {
      guard !input.settled.contains(item.label) else { throw Failure(Self.clarify) }
      return AgentDecision(.press, item.label)
    }
    return AgentDecision(.done, input.observedSettings ?? "Those settings were already in place.")
  }
}

extension AgentRequest {
  var observedSettings: String? {
    guard !screen.partial, !settled.isEmpty else { return nil }
    let observed = screen.targets.filter {
      settled.contains($0.label)
        && ["CheckBox", "Switch", "Toggle", "RadioButton"].contains($0.role) && $0.selected != nil
        && screen.target($0.label) == $0 && !WindowContext.isSensitive($0.label)
    }
    guard observed.count == settled.count else { return nil }
    return observed.map {
      $0.label.debugDescription + ($0.selected == true ? " is on." : " is off.")
    }.joined(separator: " ")
  }
}
