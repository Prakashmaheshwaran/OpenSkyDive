import Foundation

/// A receipt distinguishes delivery of input from verification of an outcome.
/// A timeout or uncertain dispatch is terminal. Retrying it can execute a change twice.
struct AgentReceipt: Sendable {
  let summary: String
  var verified = false
  var editor: WindowContext.EditorIdentity?
}

/// Only the environment can determine that a native target moved *before*
/// delivery. Its next observation must be pinned to the original window.
struct StaleViewBeforeDispatch: Error {}

@MainActor
protocol AgentEnvironment: AnyObject {
  var pendingDraft: WritingMaterial? { get }
  func verifyWriting(_ source: WritingMaterial) async throws
  func insertWriting(_ text: String, using source: WritingMaterial) async throws -> AgentReceipt
  func revise(_ text: String, previous: TurnContext.Entry, on screen: AgentScreen) async throws
    -> AgentReceipt
  func launching(_ app: String) throws -> AgentScreen?
  func observe(after: ContinuousClock.Instant?) async throws -> AgentScreen
  func perform(_ step: AgentDecision, on screen: AgentScreen) async throws -> AgentReceipt
  func show(_ step: AgentDecision, on screen: AgentScreen) async throws -> String
  func showGroup(_ targets: [AgentTarget], on screen: AgentScreen) async throws
  func status(_ message: String, step: Int)
  func stop()
}

extension AgentEnvironment {
  func showGroup(_ targets: [AgentTarget], on screen: AgentScreen) async throws {
    throw Failure("I can’t show this group in the current window.")
  }
  var pendingDraft: WritingMaterial? { nil }
  func verifyWriting(_ source: WritingMaterial) async throws {
    throw Failure("The original editor is no longer available.")
  }
  func insertWriting(_ text: String, using source: WritingMaterial) async throws -> AgentReceipt {
    throw Failure("The original editor is no longer available.")
  }
  func revise(_ text: String, previous: TurnContext.Entry, on screen: AgentScreen) async throws
    -> AgentReceipt
  {
    throw Failure("Select the text you want to replace first.")
  }
  func launching(_ app: String) throws -> AgentScreen? { nil }
}

@MainActor
final class AgentLoop {
  private let planner: any AgentPlanning
  private let desktop: any AgentEnvironment
  private let maxActions: Int
  private(set) var receipts = [AgentReceipt]()
  private(set) var focus: AgentMemory.Focus?
  private(set) var guide: GuideTrail?
  private(set) var turn = TurnContext()
  private(set) var reviewingText = false
  private var canReviseDraft = false
  var pendingDraft: WritingMaterial? {
    guard !stopped, reviewingText, canReviseDraft else { return nil }
    return desktop.pendingDraft
  }
  private var stopped = false

  init(planner: any AgentPlanning, desktop: any AgentEnvironment, maxActions: Int = 24) {
    self.planner = planner
    self.desktop = desktop
    self.maxActions = maxActions
  }

  func stop() {
    guard !stopped else { return }
    stopped = true
    desktop.stop()
  }

  private func check() throws {
    if stopped { throw CancellationError() }
    try Task.checkCancellation()
  }

  /// A second proposal can refer to the same control by label, index or
  /// coordinates, even after another step or a decorative change on screen.
  private struct Delivery: Equatable {
    let app: String
    // Badges, autosave status and progress can change the title between
    // observations. Only a different native window resets this boundary.
    let window: WindowContext.WindowIdentity?
    let kind: String
    let content: String
    let field: String

    init?(_ step: AgentDecision, on screen: AgentScreen) {
      app = screen.app
      window = screen.window
      func identity(_ target: AgentTarget) -> String {
        let same = screen.targets.filter { $0.label == target.label && $0.role == target.role }
        let duplicate = same.count > 1 ? " \(Int(target.frame.midX)),\(Int(target.frame.midY))" : ""
        return target.role + " " + target.label + duplicate
      }
      switch step.action {
      case .keys, .type:
        kind = "text"
        content = step.value
        field = screen.targets.first(where: { $0.editable && $0.focused }).map(identity) ?? ""
      case .press:
        guard let target = screen.target(step.value), !target.editable else { return nil }
        kind = "control"
        content = identity(target)
        field = ""
      case .click, .drag:
        guard let points = try? step.normalizedPoints(), let start = points.first else {
          return nil
        }
        let point = CGPoint(
          x: screen.frame.minX + start.x * screen.frame.width,
          y: screen.frame.minY + start.y * screen.frame.height)
        if step.action == .click,
          let target = screen.targets.first(where: {
            $0.canPress && !$0.editable && $0.frame.contains(point)
          })
        {
          kind = "control"
          content = identity(target)
        } else {
          kind = step.action.rawValue
          content = points.map { "\(Int($0.x * 100)),\(Int($0.y * 100))" }.joined(separator: " ")
        }
        field = ""
      default: return nil
      }
    }
  }

  private struct Attempt {
    let decision: AgentDecision
    let screen: AgentScreen
    let receipt: AgentReceipt

    private func sameControls(on current: AgentScreen, includingVisual: Bool) -> Bool {
      func controls(_ view: AgentScreen) -> [AgentTarget] {
        view.targets.filter {
          ($0.source != .visual || includingVisual)
            && ($0.canPress || $0.editable || $0.selected != nil)
        }
      }
      return controls(current).elementsEqual(controls(screen)) {
        $0.label == $1.label && $0.role == $1.role && $0.canPress == $1.canPress
          && $0.selected == $1.selected && $0.editable == $1.editable
          && (!$0.editable || $0.focused == $1.focused)
      }
    }

    // A keypad can replace its existing readout or add a result line. Report
    // the observation directly, without interpreting it as proof of success
    // or allowing the changed text to prompt another operation.
    func sequenceResult(on current: AgentScreen) -> String? {
      guard decision.action == .press, let button = screen.target(decision.value),
        !button.editable, button.selected == nil, current.canControl,
        !screen.partial, !current.partial, current.app == screen.app,
        current.window == screen.window, current.title == screen.title,
        !current.targets.contains(where: { $0.editable && $0.focused }),
        sameControls(on: current, includingVisual: false)
      else { return nil }
      func readouts(_ view: AgentScreen) -> [String] {
        view.targets.compactMap {
          $0.source != .visual && $0.role == "StaticText" && !$0.canPress && !$0.editable
            ? $0.label : nil
        }
      }
      let previous = readouts(screen)
      let difference = readouts(current).difference(from: previous)
      guard !difference.isEmpty else { return nil }
      guard difference.insertions.count == 1,
        case .insert(let index, let value, _) = difference.insertions[0],
        !previous.contains(value), value.utf8.count <= 200, WindowContext.clean(value) == value,
        !value.unicodeScalars.contains(where: { $0.properties.isBidiControl }),
        difference.removals.allSatisfy({
          if case .remove(index, _, _) = $0 { return true }
          return false
        })
      else { return receipt.summary + " I couldn’t identify a single result on the display." }
      return "The display changed to " + value.debugDescription + "."
    }

    func uncertainty(on current: AgentScreen) -> String? {
      guard !receipt.verified else { return nil }
      let caution = receipt.summary + " I couldn’t verify the result in the window."
      guard current.canControl else { return caution }
      if decision.action == .press, let target = screen.target(decision.value), !target.editable {
        if let selected = target.selected, !["Row", "ListItem"].contains(target.role),
          current.app == screen.app, current.window == screen.window,
          current.matching(target)?.selected == selected
        {
          return caution
        }
        if current.app != screen.app || current.window != screen.window { return nil }
        // A clock, an unread count, or focus moving to the pressed button
        // is not evidence of an effect. Look for a change to the controls,
        // their order, a selection, a new editor, or newly revealed content.
        if !sameControls(on: current, includingVisual: target.source == .visual) { return nil }
        // A disclosure or an editing operation can reveal native content
        // without changing any buttons. An existing label updating in place
        // (such as a counter) is insufficient.
        func textCount(_ view: AgentScreen) -> Int {
          view.targets.filter { $0.source != .visual && $0.role == "StaticText" }.count
        }
        return textCount(current) > textCount(screen) ? nil : caution
      }
      return current.differs(from: screen) ? nil : caution
    }

    func repeats(_ next: AgentDecision, on current: AgentScreen) -> Bool {
      guard next.action == decision.action, screen.app == current.app else { return false }
      switch next.action {
      case .type:
        return next.value == decision.value
          && current.targets.first(where: \.focused)?.frame
            == screen.targets.first(where: \.focused)?.frame
      case .keys: return next.value == decision.value && !current.differs(from: screen)
      case .press:
        guard let old = screen.target(decision.value), let proposed = current.target(next.value)
        else { return true }
        return old.label == proposed.label && old.role == proposed.role
          && !current.differs(from: screen)
      case .click, .drag:
        return (try? next.normalizedPoints()) == (try? decision.normalizedPoints())
          && !current.differs(from: screen)
      case .wait: return false
      default:
        return next.value.localizedCaseInsensitiveCompare(decision.value) == .orderedSame
          && !current.differs(from: screen)
      }
    }
  }

  // Attached text and a pending review get a single, isolated writing turn.
  // No desktop tools, screenshots, history, or authorization from a prior
  // turn are available. An unrelated instruction cannot resume a submission.
  func runWriting(_ goal: String, source: WritingMaterial, options: AgentOptions) async throws
    -> String
  {
    defer { stop() }
    try check()
    guard !goal.isEmpty, goal.utf8.count <= 8192, !options.model.needsConsent, source.valid else {
      throw Failure("Attach the text again and use a local model.")
    }
    desktop.status(source.draft ? "Revising your draft…" : "Reading the selection…", step: 1)
    try await desktop.verifyWriting(source)
    try check()
    let request = WritingRequest(
      goal: goal, text: source.text, draft: source.draft, guideOnly: options.guideOnly,
      preferences: options.instructions)
    let proposal = try await planner.compose(request)
    try check()
    try request.validate(proposal)
    try await desktop.verifyWriting(source)
    try check()
    guard proposal.action == .type else { return proposal.value }
    guard proposal.value != source.text else {
      return "The wording is unchanged. I left the editor alone."
    }
    reviewingText = true
    canReviseDraft = true
    defer { reviewingText = false }
    let receipt = try await desktop.insertWriting(proposal.value, using: source)
    receipts.append(receipt)
    try check()
    return receipt.verified ? receipt.summary : "I couldn’t verify the edit. Check the field."
  }

  func run(_ initial: AgentRequest) async throws -> String {
    defer { stop() }
    var input = initial
    let request = input.goal.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !request.isEmpty, request.utf8.count <= 8192 else {
      throw Failure("Describe your goal in a shorter message.")
    }
    try check()
    if let guide = initial.guide {
      guard guide.canContinue && guide.goal == request else {
        return "This walkthrough has ended. Ask for a new hint to keep going."
      }
      input.memory.reset()
      input.intent = .init(mode: .guide, app: "", interaction: .navigation)
      input.guidanceOnly = true
    }
    let previous = input.memory.turn
    let previousRequest = initial.memory.recent.last?.request
    var amendment: AgentTarget?
    var response: TurnContext.Question?
    if !input.guidanceOnly, let question = previous.question,
      question.time.duration(to: .now) < .seconds(120),
      try await planner.textCheck(.continuation(original: question.request), goal: request)
        == "data"
    {
      response = question
      input.goal = question.request + "\nUser clarification: " + request
      guard input.goal.utf8.count <= 8192 else {
        throw Failure("Describe the complete change in a shorter message.")
      }
      input.intent = AgentIntent(mode: .act, app: "", interaction: .navigation)
    }
    // An interruption retires the old plan. Keep only the local identity
    // of the last verified insertion for a possible, separately reviewed fix.
    if previous.interrupted || response != nil { input.memory.reset() }
    let intent: AgentIntent?
    if let prepared = input.intent {
      intent = prepared
    } else {
      intent = try await planner.interpret(request)
    }
    try check()
    if let intent {
      input.scope(to: intent)
    } else {
      input.visualTimeline = VisualTimeline()
    }
    let transfer = input.wantsAction ? intent?.transfer : nil
    var evaluated = [String]()
    var deliveries = [Delivery]()
    var focused = Set<String>()
    var last: Attempt?
    var after: ContinuousClock.Instant?
    var toggleScope: ToggleScope?
    var waits = 0
    var corrections = 0
    var refreshed = false
    var transition: WorkspaceCommand?
    var transitionChecks = 0
    let deadline = ContinuousClock.now + .seconds(300)

    while true {
      try check()
      guard ContinuousClock.now < deadline else {
        throw Failure("Paused after five minutes. Check the app before continuing.")
      }
      let index = receipts.count + 1
      desktop.status(
        after == nil ? "Looking at your window…" : "Checking what changed…", step: index)
      let launch =
        input.wantsAction && receipts.isEmpty && input.feedback.isEmpty
        ? (transfer?.source ?? input.intent?.app) : nil
      let starting = try launch.flatMap { $0.isEmpty ? nil : try desktop.launching($0) }
      let screen: AgentScreen
      if let starting {
        screen = starting
      } else {
        screen = try await desktop.observe(after: after).bounded(budget: 7400)
      }
      try check()
      input.screen = screen
      if let command = transition, let last {
        guard command.transitioned(from: last.screen, to: screen) else {
          guard transitionChecks < 2, screen.canControl, last.screen.app == screen.app else {
            return "I couldn’t confirm the new destination. I stopped before entering anything."
          }
          transitionChecks += 1
          try await Task.sleep(for: .milliseconds(300))
          after = .now
          continue
        }
        transition = nil
        input.prepared = command
      }
      // During a walkthrough, a click refers to the previous hint, not a
      // new target that appeared underneath it.
      if input.guide != nil { input.screen.requestPointer = nil }
      if let guide = input.guide, !guide.sameApp(screen) || !guide.canContinue {
        return "The original app is no longer in front. Ask for a new hint when you’re ready."
      }
      if let request = CalloutRequest(input), let group = try await planner.callouts(request) {
        try check()
        guard request.accepts(group)
        else { throw Failure("I couldn’t identify each target unambiguously.") }
        try await desktop.showGroup(group, on: screen)
        try check()
        return group.enumerated().map { "\($0.offset + 1). \($0.element.label)" }
          .joined(separator: "\n")
      }
      // A terse correction may look like a request for information out
      // of context. Only the prior user request and this new message are
      // classified. The one named option still needs an independent review.
      if receipts.isEmpty, amendment == nil, !initial.guidanceOnly, input.intent?.mode == .answer,
        !previous.interrupted, let previousRequest, let changed = previous.change,
        changed.isCurrent(screen), input.referencedStates.count == 1,
        let choice = input.referencedStates.first, choice.canPress, choice.selected == false,
        screen.target(choice.label) == choice,
        try await planner.textCheck(.amendment(original: previousRequest), goal: request)
          == "change"
      {
        amendment = choice
        input.guidanceOnly = false
        input.scope(to: .init(mode: .act, app: "", interaction: .navigation))
      }
      if let response, !response.applies(to: screen, requireField: receipts.isEmpty) {
        return
          "The original field or window changed. Please repeat the request in the right window."
      }
      if let last {
        // Disappearing AX controls can mean loss of access or an app timeout.
        // Neither is positive evidence that sending input changed the app.
        if !screen.canControl, let caution = last.uncertainty(on: screen) { return caution }
        if input.actionsTaken.dropLast().last == .keys, let result = last.sequenceResult(on: screen)
        {
          return result
        }
        let effect: String
        if last.receipt.verified {
          effect =
            last.decision.action == .type && input.draftOnly == false
            ? "Text entered." : "Confirmed."
        } else if screen.differs(from: last.screen) {
          effect = screen.changes(from: last.screen)
        } else {
          effect = "Delivered. No visible change confirmed. Do not repeat it."
        }
        if evaluated.count == receipts.count { evaluated.removeLast() }
        evaluated.append("\(last.receipt.summary) \(effect)")
        input.history = evaluated
        input.priorFacts =
          last.screen.app == screen.app && last.screen.window == screen.window
            && last.decision.action != .open ? last.screen.visibleFacts : ""
        input.evidence = screen.evidence(after: last.decision, from: last.screen)
        input.revealed =
          last.decision.action == .press && last.screen.app == screen.app
          ? screen.targets.filter { target in
            last.screen.matching(target) == nil && target.role == "Button" && target.canPress
          } : []
        if input.prepared == .findInPage, last.decision.action == .type, last.receipt.verified,
          let match = screen.foundText(last.decision.value, since: last.screen),
          try await planner.textCheck(.singleLookup, goal: request) == "locate"
        {
          try check()
          return "The app now shows “" + match + "”."
        }
        input.selectedRow =
          last.decision.action == .press
          && last.screen.target(last.decision.value).map { ["Row", "ListItem"].contains($0.role) }
            == true
        if last.decision.action == .press, let old = last.screen.target(last.decision.value),
          let target = screen.matching(old), let selected = old.selected,
          target.selected == !selected
        {
          input.settled.insert(old.label)
          // A radio choice also deselects its sibling. Choosing the old
          // sibling again would undo an observed change under another name.
          if old.role == "RadioButton", target.selected == true, last.screen.window == screen.window
          {
            for other in last.screen.targets where other.role == old.role && other.selected == true
            {
              if screen.matching(other)?.selected == false {
                input.settled.insert(other.label)
              }
            }
          }
        }
      }
      if let batch = input.batch {
        if let caution = last?.uncertainty(on: screen) { return caution }
        guard batch.applies(to: screen) else {
          return "The list changed. Please check the remaining items before continuing."
        }
        if batch.remaining.isEmpty {
          return "Used " + batch.requested.map(\.debugDescription).joined(separator: ", ") + "."
        }
      }
      desktop.status(
        index == 1 ? "Understanding your request…" : "Checking the next step…", step: index)
      let step: AgentDecision
      var replacement: TurnContext.Entry?
      if input.editingDraft && input.remainingFields.isEmpty {
        return input.insertionSummary
      }
      do {
        if let launch, starting != nil {
          step = AgentDecision(.open, launch)
        } else if let command = intent?.preparation, input.wantsAction, transfer == nil,
          input.actionsTaken.allSatisfy({ $0 == .open }), input.prepared == nil
        {
          guard input.actions.contains(.shortcut), input.shortcuts.contains(command.shortcut),
            intent?.app.isEmpty != false
              || intent?.app.localizedCaseInsensitiveCompare(screen.app) == .orderedSame
          else {
            return
              "I couldn’t confirm where to start. Bring the right window forward and try again."
          }
          step = AgentDecision(.shortcut, command.shortcut)
        } else if let transfer, input.sourceValue == nil {
          // Take the value from this one observation before leaving the app.
          // Only the named destination and this grounded text survive the switch.
          guard screen.canControl, screen.directInput,
            transfer.source.isEmpty
              || screen.app.caseInsensitiveCompare(transfer.source) == .orderedSame,
            screen.app.caseInsensitiveCompare(transfer.destination) != .orderedSame
          else {
            return
              "Bring the window with the information you want to copy to the front, then try again."
          }
          desktop.status("Reading the requested detail…", step: index)
          let extracted = try await planner.readTransfer(input, scope: transfer)
          try check()
          guard let value = WindowTransfer.grounded(extracted, on: screen) else {
            return
              "I couldn’t confirm the requested information in \(screen.app). Show me the relevant part of the window."
          }
          step = AgentDecision(.open, transfer.destination, note: value)
        } else {
          if let transfer, screen.app.caseInsensitiveCompare(transfer.destination) != .orderedSame {
            throw Failure("I couldn’t verify the destination app. Nothing was entered.")
          }
          if toggleScope == nil, response == nil, transfer == nil, amendment == nil {
            toggleScope = try await ToggleScope.resolve(input, with: planner)
          }
          if let next = try toggleScope?.next(input) {
            if next.action == .done { return next.value }
            step = next
          } else {
            var scoped = input
            scoped.protectedSettings = toggleScope?.protected ?? []
            step = try await planner.next(scoped)
          }
        }
        try check()
        try step.validate(for: input)
        if !step.action.isGuidance, step.action != .done, let last,
          last.decision.action == .press,
          last.screen.target(last.decision.value)?.editable == false,
          let caution = last.uncertainty(on: screen),
          !last.repeats(step, on: screen)
        {
          return caution
        }
        if response?.field != nil, receipts.isEmpty, step.action != .type, step.action != .ask {
          throw InvalidProposal(
            "Only enter the supplied value in the original field or ask for clarification.")
        }
        if let amendment, !step.action.isGuidance && step.action != .done {
          guard receipts.isEmpty, step.action == .press, screen.target(step.value) == amendment
          else {
            return "Which control should I change?"
          }
        }
        if let scope = toggleScope, !step.action.isGuidance && step.action != .done {
          guard step.action == .press, let item = screen.target(step.value),
            !scope.protected.contains(item.label),
            scope.items.contains(where: { $0.label == item.label })
          else { return input.observedSettings ?? ToggleScope.clarify }
        }
        let record = input.batch == nil ? input.recordSelection(step) : nil
        if let response, let choices = response.choices {
          if !step.action.isGuidance && step.action != .done {
            guard receipts.isEmpty, step.action == .press,
              let choice = screen.clarifiedChoice(choices, reply: request),
              screen.target(step.value) == choice,
              input.overlappingNames(step, request: response.request) == choices
            else {
              return "I couldn’t verify that choice. Please name the exact item and action."
            }
          }
        } else if record == nil, toggleScope?.desired == nil,
          let choices = input.overlappingNames(step, request: input.goal)
        {
          let quantity = try await planner.textCheck(.selection, goal: input.goal)
          try check()
          if quantity != "all" && quantity != "matching" {
            guard let question = screen.nameQuestion(choices) else {
              return "Several items matched. Please name the exact item and action."
            }
            turn.question = .init(
              request: input.goal, app: screen.app, field: nil, window: screen.window,
              choices: choices)
            return question
          }
        }
        if let match = record {
          let result =
            match.complete ? try await planner.textCheck(.selection, goal: input.goal) : nil
          try check()
          if let result, let group = match.commands(for: result), input.wantsAction {
            if group.count > 1 {
              guard let batch = RecordBatch(on: screen, selection: match, requested: group) else {
                return
                  "I couldn’t verify which items belong in the group. Please name the item to change."
              }
              input.batch = batch
            }
          } else {
            turn.question = .init(
              request: input.goal, app: screen.app, field: nil, window: screen.window)
            return match.question
          }
        }
        if let batch = input.batch, step.action != .ask {
          guard batch.applies(to: screen), step.action == .press,
            let target = screen.target(step.value), batch.remaining.contains(target.label)
          else {
            throw InvalidProposal(input.recordProgress)
          }
        }
        if response != nil && step.action == .open {
          throw InvalidProposal("Use only the current application for this answer.")
        }
        if step.action == .type && input.sourceValue == nil {
          if !input.goal.localizedCaseInsensitiveContains(step.value),
            try await planner.textCheck(.missing, goal: input.goal) == "missing",
            let field = EditedField(screen, summary: "")
          {
            try check()
            turn.question = .init(
              request: input.goal, app: screen.app, field: field, window: screen.window)
            return "What should I enter in “" + field.name + "”?"
          }
          if receipts.isEmpty, let entry = previous.entry, let previousRequest,
            entry.field.app == screen.app
          {
            let revision = try await planner.textCheck(
              .revision(original: previousRequest), goal: request)
            if revision == "replace" {
              guard entry.matches(screen) else {
                return "Select the text you want to replace, then ask again."
              }
              replacement = entry
            } else if previous.interrupted && revision != "append" && entry.matches(screen) {
              return
                "Do you want to replace the previous entry or append to it? Please include the new text."
            }
          }
          if input.draftOnly == nil {
            if input.prepared != nil, input.intent?.preparation != nil, response == nil,
              input.actionsTaken.last == .shortcut, input.writtenFields.isEmpty,
              screen.targets.first(where: { $0.focused && $0.editable })?.role == "TextField"
            {
              input.draftOnly =
                try await planner.textCheck(.entryPurpose, goal: request) != "operation"
            } else {
              input.draftOnly = try await planner.endsWithEntry(response?.request ?? request)
            }
            // The answer can include a new constraint as well as the value.
            // It can narrow an earlier instruction but never lift a draft restriction.
            if response != nil, input.draftOnly == false,
              request.trimmingCharacters(in: .whitespacesAndNewlines) != step.value
            {
              input.draftOnly = try await planner.endsWithEntry(request)
            }
          }
          try check()
        }
        if step.action == .press, let target = screen.target(step.value), target.editable,
          focused.contains(target.label)
        {
          throw InvalidProposal(
            "This editor already received focus. Enter the requested value or stop.")
        }
        if let id = Delivery(step, on: screen), deliveries.contains(id) {
          if step.action == .press, let target = screen.target(step.value),
            screen.target(target.label) == target
          {
            input.settled.insert(target.label)
          }
          throw InvalidProposal(
            "This input was already sent. Do not repeat it. Check what remains or ask for clarification."
          )
        }
        if let last, last.repeats(step, on: screen) {
          throw InvalidProposal(
            "You already performed that operation. Check the result, choose a different step or ask for help."
          )
        }
      } catch let invalid as InvalidProposal {
        try check()
        guard corrections < 1 else {
          // A failed follow-up does not erase an observed effect. Report the
          // receipt and the change without claiming the whole task succeeded.
          if let caution = last?.uncertainty(on: screen) { return caution }
          let receipt = receipts.last?.summary ?? "Tell me which part of the window to use."
          let result = input.evidence.isEmpty ? "" : " What changed: " + input.evidence
          throw Failure("I couldn’t verify a safe next step. " + receipt + result)
        }
        corrections += 1
        input.feedback = invalid.reason
        after = .now
        continue
      }
      try check()
      switch step.action {
      case .point, .mark:
        let target = step.action == .point ? screen.target(step.value) : nil
        let label = target?.label ?? step.value
        let hint = try await desktop.show(step, on: screen)
        try check()
        if let target, target.canPress {
          focus = AgentMemory.Focus(
            app: screen.app, label: target.label, role: target.role, selected: target.selected,
            window: screen.window)
        }
        if step.action == .mark || target?.canPress == true,
          label.utf8.count <= 160, !WindowContext.isSensitive(label)
        {
          if var prior = input.guide {
            prior.record(label, target: target, on: screen)
            if prior.canContinue { guide = prior }
            if prior.repeated && guide != nil {
              return "I highlighted the same step again. Try it, then choose Next hint."
            }
          } else {
            guide = GuideTrail(goal: request, screen: screen, first: label, target: target)
          }
        }
        return hint
      case .ask:
        return step.value
      case .done, .answer:
        if let caution = last?.uncertainty(on: screen) { return caution }
        if input.editingDraft { return input.insertionSummary }
        if last?.decision.action == .press,
          let target = last?.screen.target(last?.decision.value ?? ""),
          target.selected != nil, let observed = input.observedSettings
        {
          return observed
        }
        return step.value
      case .wait:
        guard waits < 3 else {
          throw Failure("The window hasn’t finished updating. I paused here.")
        }
        waits += 1
        after = .now
        try await Task.sleep(for: .milliseconds(450))
      default:
        guard receipts.count < maxActions else {
          throw Failure("Paused after \(maxActions) actions. Check the app before continuing.")
        }
        let receipt: AgentReceipt
        do {
          reviewingText = step.action == .type
          canReviseDraft = replacement == nil && input.sourceValue == nil
          defer { reviewingText = false }
          if let replacement {
            receipt = try await desktop.revise(step.value, previous: replacement, on: screen)
          } else {
            var delivery = screen
            delivery.groupForReview = input.batch?.remaining ?? []
            if step.action == .shortcut, step.value.lowercased() == "return",
              input.prepared != nil, input.actionsTaken.last == .type
            {
              guard input.draftOnly == false, let entry = turn.entry,
                entry.field.role == "TextField", entry.matches(screen),
                last?.screen.window == screen.window, last?.screen.title == screen.title
              else {
                return
                  "The field changed since I entered the text. I stopped before pressing Return."
              }
              delivery.entryForReview = entry
            }
            receipt = try await desktop.perform(step, on: delivery)
          }
        } catch is StaleViewBeforeDispatch {
          try check()
          guard !refreshed, step.action == .press,
            case .native = screen.target(step.value)?.source
          else { throw Failure("The control changed. Check the window before continuing.") }
          // No delivery, no receipt and no reuse of this proposal or its approval.
          // The whole task gets one refresh, independent of the correction budget.
          refreshed = true
          input.feedback =
            "The control moved before delivery. Reconsider the goal using the new control numbers. Ask if unsure."
          after = .now
          continue
        }
        receipts.append(receipt)
        if step.action == .shortcut,
          let command = WorkspaceCommand.allCases.first(where: {
            $0.shortcut == step.value.lowercased()
          })
        {
          transition = command
          transitionChecks = 0
          input.shortcuts.removeAll { shortcut in
            shortcut == command.shortcut
              || (command != .findInPage && ["command+n", "command+t"].contains(shortcut))
          }
        }
        if step.action == .press, let target = screen.target(step.value) {
          input.activated.insert(target.label)
          input.batch?.delivered.insert(target.label)
        }
        if step.action == .press, let control = screen.target(step.value), control.selected != nil {
          turn.change = .init(app: screen.app, window: screen.window)
        } else {
          turn.change = nil
        }
        turn.entry =
          step.action == .type && input.sourceValue == nil
          ? TurnContext.Entry(screen: screen, text: step.value, receipt: receipt) : nil
        try check()
        // Launch Services has already verified the bundle and foreground PID.
        // A launch-only request never needs to read the newly opened window.
        if step.action == .open, receipt.verified, input.intent?.interaction == .launch {
          return receipt.summary
        }
        // An exact transfer ends at the verified insertion. Any further
        // submission needs a fresh instruction from the user.
        if input.sourceValue != nil && step.action == .type && receipt.verified {
          return receipt.summary
        }
        if step.action == .type,
          !receipt.verified && (input.sourceValue != nil || input.draftOnly == true)
        {
          return receipt.summary + " I couldn’t verify the edit."
        }
        if step.action == .type, receipt.verified {
          if let field = EditedField(screen, summary: receipt.summary) {
            input.writtenFields.append(field)
          }
          if input.editingDraft && input.remainingFields.isEmpty { return input.insertionSummary }
        }
        if step.action == .press, let target = screen.target(step.value), target.editable {
          focused.insert(target.label)
        } else if step.action != .shortcut
          || !["tab", "shift+tab"].contains(step.value.lowercased())
        {
          focused.removeAll()
        }
        if let id = Delivery(step, on: screen) { deliveries.append(id) }
        input.actionsTaken.append(step.action)
        if step.action == .keys { input.lastKeys = step.value }
        if step.action == .open {
          input.settled.removeAll()
          if transfer != nil && !receipt.verified {
            throw Failure("I couldn’t verify the app switch. Nothing was entered.")
          }
          if receipt.verified, screen.directInput, !step.note.isEmpty,
            transfer != nil || input.intent == nil
          {
            input.sourceValue = WindowTransfer.grounded(step.note, on: screen)
          }
        }
        last = Attempt(decision: step, screen: screen, receipt: receipt)
        input.feedback = ""
        waits = 0
        corrections = 0
        after = .now
      }
    }
  }
}
