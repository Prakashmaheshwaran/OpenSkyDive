import Foundation

enum AssistantChecks {
  // Pure state and geometry only. No AX, microphone, model, or real window access.
  static func run() {
    var options = AgentOptions(model: .apple)
    precondition(!options.requiresSetup(appleReady: true, localReady: false))
    precondition(options.requiresSetup(appleReady: false, localReady: true))
    options.model = .local
    precondition(options.requiresSetup(appleReady: true, localReady: false))
    precondition(!options.requiresSetup(appleReady: false, localReady: true))
    options.model = .ollama
    options.localModel = "  \n"
    precondition(options.requiresSetup(appleReady: true, localReady: true))
    options.localModel = "example"
    precondition(!options.requiresSetup(appleReady: false, localReady: false))
    options.model = .openAI
    options.apiKey = " \t"
    precondition(options.requiresSetup(appleReady: true, localReady: true))
    options.apiKey = "placeholder"
    precondition(!options.requiresSetup(appleReady: false, localReady: false))
    precondition(!options.useImages)

    var changed = options
    changed.apiKey = "different"
    precondition(!options.sameDestination(as: changed))
    changed = options
    changed.speed = .fast
    precondition(options.sameDestination(as: changed))
    changed.model = .ollama
    precondition(!options.sameDestination(as: changed))
    options = changed
    changed.localModel = "other-model"
    precondition(!options.sameDestination(as: changed))
    for provider in [PlannerChoice.openAI, .ollama] {
      var memory = AgentMemory()
      memory.record(
        "declined_private_turn", "expired", focus: nil, provider: provider, completed: false)
      memory.record(
        "next_question", "public answer", focus: nil, provider: provider, completed: true)
      precondition(memory.recent.count == 1 && !memory.text.contains("declined_private_turn"))
      precondition(memory.text.contains("next_question"))
      var turn = TurnContext()
      turn.question = .init(request: "Rename this item", app: "Fixture", field: nil)
      memory.record(
        "Rename", "Which one?",
        focus: .init(app: "Fixture", label: "Rename", role: "Button", selected: nil),
        provider: provider, completed: true, turn: turn)
      memory.record("unshared", "cancelled", focus: nil, provider: provider, completed: false)
      precondition(!memory.text.contains("unshared") && memory.recent.last?.focus == nil)
      precondition(memory.turn.question == nil && memory.turn.interrupted)
    }

    let now = ContinuousClock.now
    let prompt = ReviewWindow(now: now)
    precondition(prompt != ReviewWindow(now: now))
    precondition(prompt.secondsLeft(at: now) == 25)
    precondition(prompt.secondsLeft(at: now + .milliseconds(24_999)) == 1)
    precondition(prompt.secondsLeft(at: now + .seconds(25)) == 0)
    precondition(prompt.secondsLeft(at: now + .seconds(90)) == 0)

    let display = CGRect(x: -1440, y: -300, width: 1440, height: 900)
    let size = CGSize(width: 556, height: 458)
    let anchor = CGPoint(x: display.midX, y: display.maxY - 16)
    let frame = AssistantShell.placed(size: size, anchor: anchor, visible: display)
    precondition(frame.midX == anchor.x && frame.maxY == anchor.y)
    for point in [CGPoint(x: -10, y: -180), CGPoint(x: -1500, y: 700)] {
      let frame = AssistantShell.placed(size: size, anchor: point, visible: display)
      precondition(display.contains(frame) && frame.size == size)
    }
  }
}
