import Foundation

/// Synthetic labels and in-memory requests only. No display or server access.
enum TimelineChecks {
  static func run() throws {
    let now = ContinuousClock.now
    func window(_ labels: [String], title: String = "Practice") -> AgentScreen {
      AgentScreen(
        app: "Example", title: title,
        targets: labels.enumerated().map { i, label in
          AgentTarget(
            source: .native(i), label: label, role: "StaticText", frame: .zero,
            canPress: false)
        })
    }
    let start = window(["Original value", "Unchanged"])
    let end = window(["Current value", "Unchanged"])
    var timeline = WindowTimeline()
    timeline.observe(start, now: now)
    let change = timeline.changes(endingAt: end, now: now)!
    precondition(change.contains("Original value") && change.contains("Current value"))
    precondition(!change.contains("Unchanged"))
    precondition(timeline.changes(endingAt: start, now: now) == nil)
    precondition(timeline.changes(endingAt: end, now: now + .seconds(13)) == nil)
    precondition(timeline.changes(endingAt: end, now: now - .seconds(1)) == nil)
    precondition(
      timeline.changes(endingAt: window(["Current value"], title: "Other"), now: now) == nil)
    var blocked = end
    blocked.app = "Other"
    precondition(timeline.changes(endingAt: blocked, now: now) == nil)
    for key in [\AgentScreen.partial, \AgentScreen.directInput, \AgentScreen.canControl] {
      var privateScreen = end
      privateScreen[keyPath: key].toggle()
      var copy = timeline
      copy.observe(privateScreen)
      precondition(copy.changes(endingAt: end) == nil)
    }
    var privateScreen = start
    privateScreen.targets.append(
      AgentTarget(
        source: .native(2), label: "Private draft",
        role: "TextField", frame: .zero, canPress: true, editable: true))
    privateScreen.targets.append(
      AgentTarget(
        source: .visual, label: "OCR detail",
        role: "visible text", frame: .zero, canPress: true))
    var protected = WindowTimeline()
    protected.observe(privateScreen)
    let text = protected.changes(endingAt: end)!
    precondition(!text.contains("Private draft") && !text.contains("OCR detail"))
    protected.observe(window(["API key", "Secret value"]))
    precondition(protected.changes(endingAt: end) == nil)
    var many = WindowTimeline()
    for index in 1...12 { many.observe(window(["State-\(index)-"])) }
    let limited = many.changes(endingAt: end)!
    precondition(!limited.contains("State-9-") && limited.contains("State-10-"))
    var request = AgentRequest(goal: "Which value changed?", screen: end, timeline: timeline)
    precondition(!request.prompt().contains("Original value"))
    request.scope(to: .init(mode: .answer, app: "", interaction: .navigation))
    precondition(request.prompt().contains("Original value"))
    for provider in [RemoteModel(.openAI(apiKey: "fixture")), RemoteModel(.ollama(model: "local"))]
    {
      let payload = try provider.request(for: request)
      let bytes = String(decoding: payload.httpBody!, as: UTF8.self)
      precondition(!bytes.contains("Original value") && bytes.contains("Current value"))
    }
    request.history = ["Operation"]
    precondition(!request.prompt().contains("Original value"))
  }
}
