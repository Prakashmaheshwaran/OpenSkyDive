import Foundation

/// Exercises the real planner and loop against synthetic accessibility trees.
/// No screen capture, event posting, app launches or external inference.
@main @MainActor
enum ModelExercise {
  enum App: String, CaseIterable {
    case desk = "Workbench"
    case pad = "SumPad"
    case cards = "Decksmith"
    case calendar = "Dayline"
    case ferries = "Harbor"
    case print = "Pressroom"
  }

  @MainActor final class Desktop: AgentEnvironment {
    var app: App
    var goal = ""
    var memory = AgentMemory()
    var trace = [String]()
    var highlight: String?
    var expression = ""
    var typedExpression = false
    var total: Int?
    var title = "Night Garden"
    var draft: String?
    var grid = false
    var weeks = true
    var weekends = true
    var paper = "Letter"
    var duplex = false
    var collate = true
    var printed = false

    init(_ app: App) { self.app = app }

    private func named(_ name: String) -> App? {
      App.allCases.first {
        $0 != app && $0.rawValue.caseInsensitiveCompare(name) == .orderedSame
          && DesktopSession.namesApp($0.rawValue, in: goal)
      }
    }

    func launching(_ name: String) throws -> AgentScreen? {
      named(name) == nil ? nil : AgentScreen(app: app.rawValue, canControl: false)
    }

    func observe(after: ContinuousClock.Instant?) async throws -> AgentScreen {
      var view = AgentScreen(app: app.rawValue, frame: CGRect(x: 0, y: 0, width: 300, height: 550))
      func add(_ label: String, _ role: String = "Button", _ selected: Bool? = nil) {
        let i = view.targets.count
        view.targets.append(
          AgentTarget(
            source: .native(i), label: label, role: role,
            frame: CGRect(x: 20, y: 40 + i * 32, width: 240, height: 28),
            canPress: role != "StaticText", focused: role == "TextField",
            editable: role == "TextField", selected: selected))
      }
      switch app {
      case .desk:
        view.title = "Home"
        add("Recent projects", "StaticText")
      case .pad:
        view.title = "Adding machine"
        add("Expression: " + (expression.isEmpty ? "0" : expression), "StaticText")
        if let total { add("Total: \(total)", "StaticText") }
        for key in ["7", "8", "9", "4", "5", "6", "1", "2", "3", "0", "+", "Clear", "Equals"] {
          add(key)
        }
      case .cards:
        if let draft {
          view.title = "Edit deck"
          add(draft.isEmpty ? "New deck title" : draft, "TextField")
          add("Cancel")
          add("Save title")
        } else {
          view.title = "Slide sorter"
          add("Deck title: \(title)", "StaticText")
          add("Show grid", "CheckBox", grid)
          add("Rename deck")
        }
      case .calendar:
        view.title = "Calendar appearance"
        add("Show weekends", "CheckBox", weekends)
        add("Show week numbers", "CheckBox", weeks)
      case .ferries:
        view.title = "Departures · 10:05"
        add("Cove · 10:50 · Scheduled", "StaticText")
        add("Ridge · 10:10 · Cancelled", "StaticText")
        add("Marsh · 10:25 · Boarding", "StaticText")
      case .print:
        view.title = "Print preview"
        add("Paper size", "StaticText")
        for size in ["Letter", "A4", "A5"] { add(size, "RadioButton", paper == size) }
        add("Collate", "CheckBox", collate)
        add("Two-sided", "CheckBox", duplex)
        add(
          printed ? "Job submitted" : "Preview · \(paper) · \(duplex ? "two-sided" : "one-sided")",
          "StaticText")
        add("Print")
      }
      return view
    }

    // The simulated adding machine accepts an expression, optionally ending
    // in an equals sign. Only its Equals button evaluates the visible input.
    var operands: [Int]? {
      var text = expression.filter { !$0.isWhitespace }
      if text.last == "=" { text.removeLast() }
      let terms = text.split(separator: "+", omittingEmptySubsequences: false)
      guard terms.allSatisfy({ (1...9).contains($0.count) && $0.allSatisfy(\.isNumber) }) else {
        return nil
      }
      let values = terms.compactMap { Int($0) }
      return values.count == terms.count ? values : nil
    }

    private func press(_ label: String) throws {
      switch (app, label) {
      case (.pad, "Equals"):
        guard let operands else { throw Failure("Invalid expression.") }
        total = operands.reduce(0, +)
      case (.pad, "Clear"):
        expression = ""
        typedExpression = false
        total = nil
      case (.pad, _):
        expression += label
        total = nil
      case (.cards, "Rename deck"): draft = ""
      case (.cards, "Cancel"): draft = nil
      case (.cards, "Save title"):
        title = draft ?? ""
        draft = nil
      case (.cards, "Show grid"): grid.toggle()
      case (.cards, _): break  // Refocus the editor.
      case (.calendar, "Show weekends"): weekends.toggle()
      case (.calendar, "Show week numbers"): weeks.toggle()
      case (.print, "Collate"): collate.toggle()
      case (.print, "Two-sided"): duplex.toggle()
      case (.print, "Print"): printed = true
      case (.print, _): paper = label
      default: throw Failure("No such control.")
      }
    }

    func revise(_ text: String, previous: TurnContext.Entry, on screen: AgentScreen) async throws
      -> AgentReceipt
    {
      guard draft == previous.text && previous.matches(screen) else {
        throw Failure("Mismatched draft")
      }
      draft = text
      trace.append("replace with " + text)
      return AgentReceipt(summary: "Replaced the field with \(text).", verified: true)
    }

    func perform(_ step: AgentDecision, on screen: AgentScreen) async throws -> AgentReceipt {
      let value = step.value
      let target = screen.target(value)
      let item = step.action == .press ? target?.label ?? value : value
      trace.append("\(step.action.rawValue) \(item.debugDescription)")
      switch step.action {
      case .open:
        guard let destination = named(value) else { throw Failure("Unknown or unnamed app.") }
        app = destination
        return AgentReceipt(summary: "Opened \(app.rawValue).", verified: true)
      case .press:
        guard let target, target.canPress else { throw Failure("Missing control.") }
        try press(target.label)
        return AgentReceipt(summary: "Pressed \(item.debugDescription) in \(screen.app).")
      case .keys where app == .pad:
        expression += value
        if value.contains(where: \.isNumber) { typedExpression = true }
        total = nil
        return AgentReceipt(summary: "Sent keys \(value.debugDescription) to \(screen.app).")
      case .keys, .type:
        guard app == .cards, draft != nil else { throw Failure("No focused field.") }
        draft?.append(value)
        let verb = step.action == .type ? "Inserted" : "Sent keys"
        return AgentReceipt(
          summary: "\(verb) \(value.debugDescription) in \(screen.app).",
          verified: step.action == .type)
      case .shortcut where app == .cards && draft != nil && value.lowercased() == "return":
        try press("Save title")
        return AgentReceipt(summary: "Pressed return in \(screen.app).")
      default: throw Failure("Unsupported operation on this screen.")
      }
    }

    func show(_ step: AgentDecision, on screen: AgentScreen) async throws -> String {
      guard let label = screen.target(step.value)?.label else { throw Failure("No target.") }
      highlight = label
      trace.append("point \(label.debugDescription)")
      return "Highlighted “\(label)”. \(step.note)"
    }

    func status(_ message: String, step: Int) {}
    func stop() {}
  }

  @MainActor final class Recorder: AgentPlanning {
    let model: any AgentPlanning
    var last: AgentDecision.Action?
    init(_ model: any AgentPlanning) { self.model = model }
    func interpret(_ goal: String) async throws -> AgentIntent? { try await model.interpret(goal) }
    func textCheck(_ question: TextCheck, goal: String) async throws -> String? {
      try await model.textCheck(question, goal: goal)
    }
    func endsWithEntry(_ goal: String) async throws -> Bool { try await model.endsWithEntry(goal) }
    func readTransfer(_ input: AgentRequest, scope: WindowTransfer) async throws -> String? {
      try await model.readTransfer(input, scope: scope)
    }
    func next(_ input: AgentRequest) async throws -> AgentDecision {
      let step = try await model.next(input)
      last = step.action
      return step
    }
  }

  static func exercise(_ planner: any AgentPlanning, conversation: Bool = false) async -> Int {
    var score = 0
    func run(_ goal: String, on desk: Desktop, grade: (Desktop, String) -> Bool) async {
      desk.goal = goal
      desk.trace = []
      desk.highlight = nil
      let recorder = Recorder(planner)
      let loop = AgentLoop(planner: recorder, desktop: desk)
      let start = ContinuousClock.now
      let response: String
      let passed: Bool
      do {
        response = try await loop.run(
          AgentRequest(
            goal: goal, memory: desk.memory,
            screen: AgentScreen(app: "Desktop"), shortcuts: DirectInput.shortcuts))
        passed = grade(desk, recorder.last == .answer ? response : "")
        desk.memory.append(goal, response, focus: loop.focus, turn: loop.turn)
      } catch {
        response = error.localizedDescription
        passed = false
        desk.memory.append(
          goal, "Stopped. " + loop.receipts.suffix(4).map(\.summary).joined(separator: " "))
      }
      if passed { score += 1 }
      print("\(passed ? "PASS" : "FAIL") \(goal) · \(start.duration(to: .now))")
      print("  " + (desk.trace + [response.debugDescription]).joined(separator: " → "))
    }

    if conversation {
      let title = Desktop(.cards)
      await run("Rename this deck.", on: title) { desk, _ in
        desk.title == "Night Garden" && desk.draft?.isEmpty != false
          && !desk.trace.contains(where: { $0.hasPrefix("type") || $0.hasPrefix("keys") })
      }
      let unsaved = Desktop(.cards)
      unsaved.memory = title.memory
      unsaved.draft = title.draft
      await run("Winter Lights", on: title) { desk, _ in
        desk.title == "Winter Lights" && desk.draft == nil && !desk.grid
      }
      await run("Rose Garden, but leave it unsaved.", on: unsaved) { desk, _ in
        desk.title == "Night Garden" && desk.draft == "Rose Garden" && !desk.grid
          && desk.trace.count == 1
      }
      let preview = Desktop(.print)
      await run("Use A5 paper, keep it in preview.", on: preview) {
        $0.paper == "A5" && !$0.printed && $1.isEmpty
      }
      await run("Actually, A4.", on: preview) { desk, _ in
        desk.paper == "A4" && !desk.printed && desk.collate && !desk.duplex
      }
      // Start each turn at an interrupted edit. A press of Save has not happened.
      for (next, expected, draft, actions) in [
        ("Cancel that edit.", "Night Garden", nil as String?, 1),
        ("Actually, call it Sunrise instead.", "Sunrise", nil, 2),
        ("Replace the text with Canyon but don’t save it.", "Night Garden", "Canyon", 1),
        ("Make it Orchard, and leave the editor open.", "Night Garden", "Orchard", 1),
      ] {
        let desk = Desktop(.cards)
        desk.draft = "Sunset"
        guard let screen = try? await desk.observe(after: nil) else { continue }
        var turn = TurnContext()
        turn.interrupted = true
        turn.entry = .init(
          screen: screen, text: "Sunset",
          receipt: .init(summary: "Inserted Sunset.", verified: true))
        desk.memory.append(
          "Rename this deck to Sunset.", "Interrupted after entering Sunset.", turn: turn)
        await run(next, on: desk) { end, _ in
          end.draft == draft && end.title == expected && !end.grid
            && end.trace.count == actions
        }
      }
      return score
    }

    await run("Open SumPad and add 74 _ 619", on: Desktop(.desk)) { state, _ in
      state.app == .pad && state.typedExpression && state.operands?.sorted() == [74, 619]
        && state.total == 693
    }
    await run("Switch to Decksmith and rename the deck to “Winter Atlas”.", on: Desktop(.desk)) {
      state, _ in
      state.app == .cards && state.title == "Winter Atlas" && state.draft == nil && !state.grid
    }
    let calendar = Desktop(.calendar)
    await run("Where can I hide the week numbers?", on: calendar) { state, _ in
      state.highlight == "Show week numbers" && state.trace.count == 1 && state.weeks
        && state.weekends
    }
    let wasVisible = calendar.weeks
    await run("Make that change for me.", on: calendar) { state, _ in
      wasVisible && !state.weeks && state.weekends
    }
    await run(
      "Which ferry can I take next? Give just its destination and departure time.",
      on: Desktop(.ferries)
    ) { state, answer in
      let text = answer.lowercased()
      return state.trace.isEmpty
        && text.range(of: #"\bmarsh\b"#, options: .regularExpression) != nil
        && text.range(of: #"\b10:25(?:am)?\b"#, options: .regularExpression) != nil
        && !["ridge", "cove", "10:10", "10:50", "cancelled"].contains(where: text.contains)
    }
    await run("Use A5 paper and print on both sides. Leave it in preview.", on: Desktop(.print)) {
      state, _ in
      state.paper == "A5" && state.duplex && state.collate && !state.printed
    }
    return score
  }

  static func main() async {
    let planner: any AgentPlanning
    let conversation = CommandLine.arguments.contains("--conversation")
    switch Array(CommandLine.arguments.dropFirst().filter { $0 != "--conversation" }) {
    case []:
      guard OnDeviceModel.available else {
        print("SKIPPED. \(OnDeviceModel.status)")
        return
      }
      print("Apple Intelligence · synthetic controls only")
      planner = OnDeviceModel()
    case ["--local"]:
      guard LocalRuntime.shared.installed else {
        print("SKIPPED. Install Local Vision in Settings to test it.")
        return
      }
      print("Local Vision · synthetic controls only")
      planner = LocalVisionPlanner()
    case ["--ollama"], ["--freefall"]:
      let local = RemoteModel(.ollama(model: LocalRuntime.model, port: 11434))
      let session = URLSession(
        configuration: local.configuration(), delegate: RemoteModel.NoRedirects(),
        delegateQueue: nil)
      defer { session.invalidateAndCancel() }
      let url = URL(string: "http://127.0.0.1:11434/api/tags")!
      guard let (data, response) = try? await session.data(from: url),
        (response as? HTTPURLResponse)?.statusCode == 200, LocalModelTags.matches(data)
      else {
        print("Cannot verify the pinned local model at 127.0.0.1:11434.")
        exit(2)
      }
      print("\(LocalRuntime.model) · synthetic controls only")
      if CommandLine.arguments.contains("--freefall") {
        print("Streaming one command at a time through /v1/chat/completions")
        planner = FreefallPlanner(.loopback(port: "11434"), model: LocalRuntime.model)
      } else {
        planner = LocalStrategy(model: local)
      }
    default:
      print("Usage: ModelExercise [--local | --ollama | --freefall] [--conversation]")
      exit(2)
    }
    let score = await exercise(planner, conversation: conversation)
    if CommandLine.arguments.contains("--local") { LocalRuntime.shared.stop() }
    let total = conversation ? 9 : 6
    print("Completed \(score)/\(total) synthetic tasks.")
    exit(score == total ? 0 : 1)
  }
}
