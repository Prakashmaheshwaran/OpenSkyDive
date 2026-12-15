import CoreGraphics
import Foundation

/// Synthetic projections and mock tickets only. Never inspect or deliver to a real app.
@MainActor
enum RefreshChecks {
  private static let frame = CGRect(x: 30, y: 60, width: 75, height: 28)
  private static let button = WindowContext.Control(
    label: "Next", role: "AXButton", frame: frame, actionable: true)

  private static func screen(moved: Bool) -> AgentScreen {
    let labels = moved ? ["Cancel", "Next"] : ["Next", "Cancel"]
    return AgentScreen(
      app: "Reader", title: "Chapter",
      targets: labels.enumerated().map { i, label in
        AgentTarget(
          source: .native(i), label: label, role: "Button",
          frame: frame.offsetBy(dx: CGFloat(i * 90), dy: 0), canPress: true)
      })
  }

  @MainActor private final class Planner: AgentPlanning {
    var requests = [AgentRequest]()
    var choices = [AgentDecision]()
    func next(_ input: AgentRequest) async throws -> AgentDecision {
      requests.append(input)
      precondition(!choices.isEmpty, "Unexpected planning attempt")
      return choices.removeFirst()
    }
  }

  @MainActor private final class Desk: AgentEnvironment {
    enum Event { case move, cancel, fail, send }
    var events = [Event]()
    var reviews = [CGRect]()
    var sent = [String]()
    var reads = 0
    var stops = 0
    var rejectNextRead = false
    var results = [AgentScreen]()
    var verified = true

    func observe(after: ContinuousClock.Instant?) async throws -> AgentScreen {
      precondition((reads == 0) == (after == nil))
      reads += 1
      if rejectNextRead && reads > 1 { throw Failure("Window identity changed") }
      if !results.isEmpty { return results[min(reads - 1, results.count - 1)] }
      return screen(moved: reads > 1)
    }

    func perform(_ step: AgentDecision, on screen: AgentScreen) async throws -> AgentReceipt {
      let target = screen.target(step.value)
      let label = target?.label ?? step.value
      reviews.append(target?.frame ?? .zero)
      precondition(!events.isEmpty, "Unexpected delivery attempt")
      switch events.removeFirst() {
      case .move: throw StaleViewBeforeDispatch()
      case .cancel:
        withUnsafeCurrentTask { $0?.cancel() }
        throw StaleViewBeforeDispatch()
      case .fail: throw Failure("The control moved. Check the app before trying again.")
      case .send:
        sent.append(label)
        return AgentReceipt(summary: "Pressed \(label)", verified: verified)
      }
    }

    func show(_ step: AgentDecision, on screen: AgentScreen) async throws -> String {
      preconditionFailure("Unexpected guidance")
    }
    func status(_ message: String, step: Int) {}
    func stop() { stops += 1 }
  }

  private static func checkChangingTitle() async throws {
    func inbox(_ count: Int) -> AgentScreen {
      AgentScreen(
        app: "Station", title: "Inbox (\(count))",
        targets: [
          .init(source: .native(0), label: "Submit", role: "Button", frame: frame, canPress: true),
          .init(
            source: .native(1), label: "Reminders: \(count)", role: "StaticText", frame: .zero,
            canPress: false),
        ])
    }
    let request = AgentRequest(goal: "Submit once", screen: inbox(1))
    for verified in [true, false] {
      let desk = Desk()
      desk.results = [inbox(1), inbox(2), inbox(3)]
      desk.verified = verified
      desk.events = [.send]
      let plan = Planner()
      plan.choices = [.init(.press, "#1"), .init(.press, "Submit"), .init(.done, "Submitted")]
      let answer = try await AgentLoop(planner: plan, desktop: desk).run(request)
      precondition(desk.sent == ["Submit"])
      precondition(verified ? answer == "Submitted" : answer.contains("couldn’t verify"))
      if verified { precondition(plan.requests.last?.feedback.contains("already sent") == true) }
    }

    var before = screen(moved: false)
    before.targets[0].selected = false
    before.targets[1].selected = false
    var once = before
    once.title = "One selection"
    once.targets[0].selected = true
    var both = once
    both.title = "Two selections"
    both.targets[1].selected = true
    let desk = Desk()
    desk.results = [before, once, both]
    desk.verified = false
    desk.events = [.send, .send]
    let plan = Planner()
    plan.choices = [.init(.press, "#1"), .init(.press, "#2"), .init(.done, "Selected")]
    let answer = try await AgentLoop(planner: plan, desktop: desk).run(
      .init(goal: "Select both", screen: before))
    precondition(desk.sent == ["Next", "Cancel"] && answer == "Selected")
  }

  private static func checkSequenceResult() async throws {
    func display(_ lines: [String]) -> AgentScreen {
      var screen = AgentScreen(app: "Station", title: "Transit")
      screen.targets = lines.enumerated().map { i, line in
        .init(
          source: .native(i), label: line, role: "StaticText", frame: frame, canPress: false)
      }
      screen.targets.append(
        .init(
          source: .native(lines.count), label: "Look up", role: "Button", frame: frame,
          canPress: true))
      return screen
    }
    for result in [
      ["Platform 4"], ["Route 31", "Platform 4"], ["Platform 4", "Platform 6"], ["\u{202E}4"],
    ] {
      let desk = Desk()
      desk.results = [display(["Route"]), display(["Route 31"]), display(result)]
      desk.verified = false
      desk.events = [.send, .send]
      let plan = Planner()
      plan.choices = [.init(.keys, "31"), .init(.press, "Look up"), .init(.done, "Booked")]
      let answer = try await AgentLoop(planner: plan, desktop: desk).run(
        .init(goal: "Look up the platform for route 31", screen: display(["Route"])))
      if result.last == "Platform 4" {
        precondition(answer == "The display changed to \"Platform 4\".")
      } else {
        precondition(answer.contains("couldn’t identify") && !answer.contains(result.last!))
      }
      precondition(desk.sent == ["31", "Look up"] && plan.requests.count == 2)
    }
  }

  static func run() async throws {
    try await checkSequenceResult()
    try await checkChangingTitle()
    try checkIdentityAndPrivacy()
    try await checkObservation()
    try await checkDispatch()
    let request = AgentRequest(goal: "Continue reading", screen: screen(moved: false))
    let planner = Planner()
    planner.choices = [.init(.press, "#1"), .init(.press, "#2"), .init(.done, "Continued")]
    let desk = Desk()
    desk.events = [.move, .send]
    let loop = AgentLoop(planner: planner, desktop: desk, maxActions: 1)
    let result = try await loop.run(request)
    precondition(result == "Continued" && desk.sent == ["Next"] && desk.stops == 1)
    precondition(desk.reviews == [frame, frame.offsetBy(dx: 90, dy: 0)])
    precondition(planner.requests.count == 3 && loop.receipts.count == 1)
    let retry = planner.requests[1]
    precondition(retry.screen.target("#1")?.label == "Cancel" && !retry.feedback.isEmpty)
    precondition(retry.actionsTaken.isEmpty && retry.history.isEmpty)
    precondition(planner.requests.last?.actionsTaken == [.press])

    let changedMind = Planner()
    changedMind.choices = [.init(.press, "#1"), .init(.ask, "Which chapter?")]
    let changed = Desk()
    changed.events = [.move]
    let question = try await AgentLoop(planner: changedMind, desktop: changed).run(request)
    precondition(question == "Which chapter?" && changed.sent.isEmpty && changed.reviews.count == 1)

    // A refresh after a delivery retains the receipt and its repeat guard.
    // The same label at a new index is still the already delivered action.
    let prior = Desk()
    prior.events = [.send, .move, .send]
    let again = Planner()
    again.choices = [
      .init(.press, "#2"), .init(.press, "#2"), .init(.press, "#1"),
      .init(.press, "#2"), .init(.done, "Continued"),
    ]
    let existing = AgentLoop(planner: again, desktop: prior, maxActions: 2)
    _ = try await existing.run(request)
    precondition(prior.sent == ["Cancel", "Next"] && existing.receipts.count == 2)
    precondition(again.requests[2].history.count == 1 && again.requests[2].actionsTaken == [.press])
    precondition(again.requests[3].feedback.contains("already sent"))

    for (events, steps, failRead) in [
      ([Desk.Event.move, .move], [AgentDecision(.press, "#1"), .init(.press, "#2")], false),
      ([.move], [.init(.press, "#1")], true),
      ([.fail], [.init(.press, "#1")], false),
      ([.move], [.init(.keys, "ABC")], false),
    ] {
      let blocked = Desk()
      blocked.events = events
      blocked.rejectNextRead = failRead
      let plan = Planner()
      plan.choices = steps
      let loop = AgentLoop(planner: plan, desktop: blocked)
      do {
        _ = try await loop.run(request)
        preconditionFailure("An unsafe retry succeeded")
      } catch is Failure {}
      precondition(plan.requests.count == steps.count && blocked.reviews.count == events.count)
      precondition(loop.receipts.isEmpty && blocked.sent.isEmpty && blocked.stops == 1)
    }

    let interrupted = Desk()
    interrupted.events = [.cancel]
    let cancel = Planner()
    cancel.choices = [.init(.press, "#1")]
    let job = Task { try await AgentLoop(planner: cancel, desktop: interrupted).run(request) }
    do {
      _ = try await job.value
      preconditionFailure("Cancelled task resumed")
    } catch is CancellationError {}
    precondition(interrupted.reads == 1 && interrupted.stops == 1 && interrupted.sent.isEmpty)
  }

  /// Exercise the production retry boundary with in-memory frames only.
  private static func checkObservation() async throws {
    typealias Snapshot = WindowContext.Snapshot
    typealias Observation = DesktopSession.Observation
    let window = CGRect(x: 0, y: 0, width: 400, height: 240)
    func page(_ text: String, pid: pid_t = 11, protected: Bool = false) -> Snapshot {
      Snapshot(
        pid: pid, app: "Reader", title: "Article", frame: window,
        controls: [.init(label: text, role: "AXStaticText", frame: frame)],
        hasSecureInput: protected)
    }
    func pixels(_ size: Int) -> CGImage {
      CGContext(
        data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!.makeImage()!
    }
    let initial = page("Loading")
    let settled = page("Ready")
    let action = ContinuousClock.now - .seconds(1)
    let stale = Observation(
      snapshot: page("Rendering"), image: pixels(8), labels: [.init(text: "Old", bounds: frame)])
    let fresh = Observation(
      snapshot: settled, image: pixels(16), labels: [.init(text: "New", bounds: frame)])

    // A changing caption and a lost focus pin both discard the first frame.
    // A separate reread must provide the baseline for the new pixels.
    for first in [stale, nil] {
      var passes = 0
      var rereads = 0
      var cutoff = action
      let result = try await DesktopSession.stableObservation(
        starting: initial, after: action,
        acquire: { snapshot, after in
          passes += 1
          if passes == 1 {
            precondition(snapshot.text == "Loading" && after == action)
            return first
          }
          precondition(snapshot.text == "Ready" && (after ?? action) >= cutoff)
          return fresh
        },
        reread: {
          rereads += 1
          cutoff = .now
          return settled
        })
      precondition(passes == 2 && rereads == 1 && result.snapshot.text == "Ready")
      precondition(result.image?.width == 16 && result.labels?.first?.text == "New")
    }

    // No pixels after an incomplete OCR result is a final native-only read.
    let native = try await DesktopSession.stableObservation(
      starting: initial, after: nil, acquire: { _, _ in Observation(snapshot: settled) },
      reread: { preconditionFailure("Retried an unavailable image") })
    precondition(native.image == nil && native.labels == nil)

    for unsafe in [
      page("Other app", pid: 12), page("Protected", protected: true),
      Snapshot(pid: 11, app: "Reader", title: "Other", frame: window),
    ] {
      var passes = 0
      do {
        _ = try await DesktopSession.stableObservation(
          starting: initial, after: nil,
          acquire: { _, _ in
            passes += 1
            return nil
          }, reread: { unsafe })
        preconditionFailure("Retried a different or protected window")
      } catch is Failure {}
      precondition(passes == 1)
    }
    var attempts = 0
    do {
      _ = try await DesktopSession.stableObservation(
        starting: initial, after: nil,
        acquire: { _, _ in
          attempts += 1
          return stale
        }, reread: { settled })
      preconditionFailure("Allowed two consecutive layout changes")
    } catch is Failure {}
    precondition(attempts == 2)
    do {
      _ = try await DesktopSession.stableObservation(
        starting: initial, after: nil,
        acquire: { _, _ in throw Failure("Authorization revoked") },
        reread: { preconditionFailure("Retried after denied authorization") })
      preconditionFailure("Ignored revoked authorization")
    } catch is Failure {}
    let job = Task {
      try await DesktopSession.stableObservation(
        starting: initial, after: nil,
        acquire: { _, _ in
          withUnsafeCurrentTask { $0?.cancel() }
          return stale
        }, reread: { preconditionFailure("Reread after cancellation") })
    }
    do {
      _ = try await job.value
      preconditionFailure("Returned a cancelled frame")
    } catch is CancellationError {}
  }

  private static func checkDispatch() async throws {
    var sends = 0
    for posted in [false, true] {
      let ticket = DesktopActions.Ticket(frame: frame) { sending in
        if posted { sending() }
        throw WindowContext.Relayout(original: button)
      }
      do {
        try await DesktopSession.deliver(ticket) { sends += 1 }
        preconditionFailure("Expected target motion")
      } catch is WindowContext.Relayout { precondition(!posted) } catch is Failure {
        precondition(posted)
      }
      do {
        try await ticket.perform()
        preconditionFailure("Reused a stale authorization")
      } catch is Failure {}
    }
    precondition(sends == 1)
  }

  private static func checkIdentityAndPrivacy() throws {
    typealias Control = WindowContext.Control
    let moved = frame.offsetBy(dx: 90, dy: 0)
    let other = Control(label: "Next", role: "AXButton", frame: moved, actionable: true)
    precondition(button.allowsRelayout(to: other) && !button.matchesTarget(other))
    let prefix = String(repeating: "Chapter ", count: 30)
    func caption(_ value: String) -> Control {
      WindowContext.Fields(role: "AXButton", title: value, frame: frame, enabled: true)
        .control(supportsAction: true)!
    }
    precondition(caption("Next page").allowsRelayout(to: caption("Next\npage")))
    precondition(!caption(prefix + "1").allowsRelayout(to: caption(prefix + "2")))
    for changed in [
      Control(label: "Delete", role: "AXButton", frame: moved, actionable: true),
      Control(label: "Next", role: "AXLink", frame: moved, actionable: true),
      Control(label: "Next", role: "AXButton", frame: moved, enabled: false, actionable: true),
      Control(label: "Next", role: "AXButton", frame: moved, actionable: true, focused: true),
      Control(label: "Next", role: "AXButton", frame: moved, actionable: true, selected: true),
      Control(label: "Next", role: "AXButton", frame: moved, actionable: true, editable: true),
    ] { precondition(!button.allowsRelayout(to: changed)) }
    let snapshot = WindowContext.Snapshot(
      pid: 11, app: "Reader", title: "Chapter",
      frame: CGRect(x: 0, y: 0, width: 400, height: 240), controls: [button])
    // Synthetic snapshots have no retained AX window. Identical metadata is never enough.
    precondition(snapshot.reacquire(button, from: snapshot) == nil)
    guard
      let image = CGContext(
        data: nil, width: 12, height: 12, bitsPerComponent: 8,
        bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage()
    else { throw Failure("Could not create an offline test fixture.") }
    let failed = DesktopSession.describe(snapshot, image: image, labels: nil)
    let blank = DesktopSession.describe(snapshot, image: image, labels: [])
    precondition(failed.image == nil && failed.target("Next") != nil)
    precondition(blank.image != nil && blank.targets == failed.targets)
    let sensitive = DesktopSession.describe(
      snapshot, image: image,
      labels: [
        .init(text: "API key", bounds: CGRect(x: 0.1, y: 0.2, width: 0.3, height: 0.1))
      ])
    precondition(sensitive.image == nil && sensitive.targets == failed.targets)
  }
}
