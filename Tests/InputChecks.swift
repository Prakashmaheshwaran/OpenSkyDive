import ApplicationServices
import Foundation

@MainActor
func runInputChecks() async throws {
  typealias Button = ControlledInput.Button
  typealias Action = ControlledInput.Action
  // Construct opaque local AX references for identity tests. No attribute reads or live posts.
  let window = AXUIElementCreateApplication(10001)
  let element = AXUIElementCreateApplication(10002)
  let bounds = CGRect(x: 0, y: 0, width: 1280, height: 800)
  func button(
    pid: pid_t = 42, display: CGDirectDisplayID = 1, x: CGFloat = 30,
    focused: Bool = true, age: Duration = .zero, replaceWindow: Bool = false,
    replaceElement: Bool = false
  ) -> Button {
    Button(
      pid: pid, displayID: display, bounds: bounds,
      frame: CGRect(x: x, y: 30, width: 80, height: 40),
      window: replaceWindow ? element : window, element: replaceElement ? window : element,
      focused: focused, captured: .now - age)
  }

  var sent = [Action]()
  func ticket(
    age: Duration = .seconds(1), refresh: @escaping () async throws -> Button
  ) -> ControlledInput {
    ControlledInput(
      target: "Export", appName: "Mock", preview: button(age: age), refresh: refresh,
      post: { action, verified in
        precondition(verified.center == CGPoint(x: 70, y: 50))
        sent.append(action)
      })
  }

  func blocked(_ input: ControlledInput, _ action: Action = .click) async throws {
    let count = sent.count
    do {
      try await input.confirm(action)
      fatalError("Unexpected input")
    } catch is Failure {}
    precondition(count == sent.count)
  }

  let click = ticket { button(focused: false) }
  try await click.confirm(.click)
  try await blocked(click)
  try await ticket { button() }.confirm(.space)
  precondition(sent == [.click, .space])

  try await blocked(ticket(age: .seconds(31)) { fatalError("Expired preview refreshed") })
  try await blocked(ticket { button(focused: false) }, .space)
  for changed in [
    button(pid: 43), button(display: 2), button(x: 31), button(age: .milliseconds(500)),
    button(replaceWindow: true), button(replaceElement: true),
  ] {
    try await blocked(ticket { changed })
  }

  var attempts = 0
  let denied = ticket {
    attempts += 1
    throw Failure("Permission denied")
  }
  try await blocked(denied)
  try await blocked(denied)
  precondition(attempts == 1)

  let cancelled = ticket {
    withUnsafeCurrentTask { $0?.cancel() }
    return button()
  }
  let job = Task { try await cancelled.confirm(.click) }
  do {
    try await job.value
    fatalError("Expected cancellation")
  } catch is CancellationError {}
  precondition(sent == [.click, .space])

  let alreadyDone = Outcome(expected: "Done") { _ in .found(bounds) }
  let guarded = ticket { fatalError("Pre-existing result must block refresh") }
  do {
    try await guarded.confirm(.click, outcome: alreadyDone)
    fatalError("Should not send input for a completed task")
  } catch is Failure {}
  try await blocked(guarded)
  precondition(sent == [.click, .space])

  let absent = Outcome(expected: "Done", interval: .zero) { _ in .missing }
  let once = ticket { button() }
  try await once.confirm(.click, outcome: absent)
  let status = try await absent.verify()
  precondition(status == .missing)
  try await blocked(once)
  precondition(sent == [.click, .space, .click])
}
