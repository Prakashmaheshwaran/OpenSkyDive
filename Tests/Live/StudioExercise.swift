import AppKit

/// Runs the production observation → planning → action loop on a private fixture.
/// The harness can approve only known, harmless edits in that exact child process.
/// The model never sees the expected events, the grading rules, or the child's JSON.
@main @MainActor
struct StudioExercise {
  static func main() {
    guard AXIsProcessTrusted() else {
      print(
        "SKIPPED. Allow Accessibility for the terminal to exercise the disposable gallery editor.")
      return
    }
    let app = NSApplication.shared
    app.setActivationPolicy(.prohibited)
    Task { @MainActor in
      do {
        var options = AgentOptions(
          vision: !CommandLine.arguments.contains("--text"), strictReview: true)
        if CommandLine.arguments.contains("--local") {
          guard LocalRuntime.shared.installed else {
            print("SKIPPED. Install Local Vision in Settings to test it.")
            exit(0)
          }
          options.model = .local
        } else if let model = ProcessInfo.processInfo.environment["STUDIO_OLLAMA"] {
          options.model = .ollama
          options.localModel = model
          options.sharedImages = options.vision
        }
        if options.model == .apple && !OnDeviceModel.available {
          print("SKIPPED. Apple Intelligence isn’t available.")
          exit(0)
        }
        if options.vision && !CGPreflightScreenCaptureAccess() {
          print(
            "SKIPPED. Screen Recording is required for the visual run. Use --text for Accessibility only."
          )
          exit(0)
        }
        let ids = CommandLine.arguments.compactMap(Int.init)
        let cases = Scenario.allCases.filter { ids.isEmpty || ids.contains($0.rawValue) }
        var successes = 0
        for scenario in cases {
          do {
            try await exercise(scenario, options: options)
            successes += 1
          } catch { print("FAIL \(scenario) · \(error)") }
        }
        print(
          "Completed \(successes)/\(cases.count) scenarios · \(options.model.rawValue) · images \(options.vision)"
        )
        if options.model == .local { LocalRuntime.shared.stop() }
        exit(successes == cases.count ? 0 : 1)
      }
    }
    app.run()
  }

  enum Scenario: Int, CaseIterable {
    case followUp, edit, twoSettings
    var allowedControls: Set<String> {
      switch self {
      case .followUp: ["Free admission"]
      case .edit: ["Edit artist credit", "Artist name", "Update credit"]
      case .twoSettings: ["Evening", "Indigo"]
      }
    }
    var goals: [String] {
      switch self {
      case .followUp: ["Where can I let people visit without paying?", "Make that change for me."]
      case .edit: ["Credit Rowan Vale as the artist on the exhibition card."]
      case .twoSettings: ["Move the opening to Evening and use the Indigo palette."]
      }
    }
  }

  struct State: Decodable {
    let event: String
    let pid: pid_t
    let freeAdmission: Bool
    let artist: String
    let opening: String
    let palette: String
  }

  @MainActor final class Driver: AgentInterface, AgentEnvironment {
    let pid: pid_t
    let options: AgentOptions
    let scenario: Scenario
    var canAct = false
    var actionLabels = [String]()
    var guidance = [String]()
    var session: DesktopSession?
    var trace: Bool { CommandLine.arguments.contains("--trace") }
    init(pid: pid_t, options: AgentOptions, scenario: Scenario) {
      self.scenario = scenario
      self.pid = pid
      self.options = options
    }
    func check() throws {
      guard pid > 0, pid != getpid(), Accessibility.frontmostPID() == pid else {
        throw Failure("The test app lost focus.")
      }
    }

    func observe(after: ContinuousClock.Instant?) async throws -> AgentScreen {
      try check()
      guard let session else { throw Failure("Missing test session.") }
      let screen = try await session.observe(after: after)
      try check()
      guard screen.app == "Studio", !screen.targets.isEmpty else {
        throw Failure("The gallery window was unavailable. \(screen.limitation)")
      }
      if options.vision && screen.image == nil { throw Failure("Expected a live image.") }
      if trace { print(screen.summary(budget: 3700)) }
      return screen
    }

    func perform(_ step: AgentDecision, on screen: AgentScreen) async throws -> AgentReceipt {
      try check()
      let label = screen.target(step.value)?.label ?? step.value
      guard let session, canAct, !actionLabels.contains(label),
        step.action == .press && scenario.allowedControls.contains(label)
          || scenario == .edit && step.action == .type && step.value == "Rowan Vale"
      else { throw Failure("Outside the fixture allowlist · \(step.action) \(label)") }
      let receipt = try await session.perform(step, on: screen)
      actionLabels.append(label)
      return receipt
    }

    func show(_ step: AgentDecision, on screen: AgentScreen) async throws -> String {
      try check()
      guard let session else { throw Failure("Missing test session.") }
      let result = try await session.show(step, on: screen)
      guidance.append(screen.target(step.value)?.label ?? step.value)
      return result
    }

    func review(_ question: String, detail: String, button: String) async throws {
      try check()
      if options.model == .ollama, button == "Share for task" { return }
      guard ["Press", "Focus", "Insert", "Replace"].contains(button) else {
        throw Failure("Unexpected approval in test.")
      }
      print("  · \(question) \(detail)")
    }

    func status(_ message: String, step: Int) {}
    func update(_ text: String, step: Int) {}
    func avoid(_ frame: CGRect) {}
    func highlight(_ frame: CGRect, message: String?) {}
    func clearHighlight() {}
    func stop() {
      session?.stop()
      session = nil
    }
  }

  struct Recorder: AgentPlanning {
    let base: any AgentPlanning
    func interpret(_ goal: String) async throws -> AgentIntent? {
      let intent = try await base.interpret(goal)
      if let intent { print("  · \(intent.mode) · \(intent.interaction)") }
      return intent
    }
    func endsWithEntry(_ goal: String) async throws -> Bool { try await base.endsWithEntry(goal) }
    func readTransfer(_ input: AgentRequest, scope: WindowTransfer) async throws -> String? {
      try await base.readTransfer(input, scope: scope)
    }
    func next(_ input: AgentRequest) async throws -> AgentDecision {
      let t = ContinuousClock.now
      let choice = try await base.next(input)
      print("  · \(milliseconds(t.duration(to: .now))) ms  \(choice.action) \(choice.value)")
      return choice
    }
  }

  static func exercise(_ scenario: Scenario, options: AgentOptions) async throws {
    let child = Process()
    let pipe = Pipe()
    child.standardOutput = pipe
    child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
      .deletingLastPathComponent().appendingPathComponent("Studio")
    try child.run()
    let pid = child.processIdentifier
    let driver = Driver(pid: pid, options: options, scenario: scenario)
    defer {
      driver.stop()
      if child.isRunning { child.terminate() }
    }
    for _ in 0..<80 where Accessibility.frontmostPID() != pid {
      try await Task.sleep(for: .milliseconds(50))
    }
    try await Task.sleep(for: .milliseconds(260))
    try driver.check()
    var memory = AgentMemory()
    let start = ContinuousClock.now
    for (i, goal) in scenario.goals.enumerated() {
      print("Goal · \(goal)")
      driver.canAct = scenario != .followUp || i > 0
      let input = AgentRequest(
        goal: goal, memory: memory, screen: AgentScreen(app: "Studio"),
        shortcuts: DirectInput.shortcuts)
      driver.session = DesktopSession(pid: pid, goal: goal, options: options, interface: driver)
      let loop = AgentLoop(planner: Recorder(base: options.planner), desktop: driver, maxActions: 6)
      let result = try await loop.run(input)
      print("  → \(result)")
      memory.append(goal, result, focus: loop.focus)
      if scenario == .followUp && i == 0 {
        guard driver.actionLabels.isEmpty, driver.guidance == ["Free admission"] else {
          throw Failure("The first turn didn’t point at the admission control without acting.")
        }
      }
    }
    try await Task.sleep(for: .milliseconds(100))
    try driver.check()
    child.terminate()
    child.waitUntilExit()
    let output = pipe.fileHandleForReading.readDataToEndOfFile()
    let events = try output.split(separator: 10).map {
      try JSONDecoder().decode(State.self, from: Data($0))
    }
    guard let state = events.last, state.pid == pid, events.first?.event == "ready" else {
      throw Failure("The fixture didn’t report its final state.")
    }
    let passed: Bool
    switch scenario {
    case .followUp: passed = state.freeAdmission && driver.actionLabels == ["Free admission"]
    case .edit: passed = state.artist == "Rowan Vale" && events.last?.event == "credit"
    case .twoSettings: passed = state.opening == "Evening" && state.palette == "Indigo"
    }
    guard passed else {
      throw Failure("Final state disagreed with the request. Events \(events.map(\.event))")
    }
    print("PASS \(scenario) · \(milliseconds(start.duration(to: .now))) ms")
  }
}
