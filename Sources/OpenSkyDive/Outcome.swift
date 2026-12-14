import ApplicationServices
import Foundation

/// Observe a new static label in the approved window. This type cannot send or retry input.
actor Outcome {
  enum Status: Equatable {
    case observed, missing, ambiguous, focusChanged, timedOut, unavailable

    var summary: String {
      switch self {
      case .observed: "Expected label appeared"
      case .missing: "Expected label did not appear"
      case .ambiguous: "Multiple results matched"
      case .focusChanged: "Window or display changed"
      case .timedOut: "Result check timed out"
      case .unavailable: "Could not check the result"
      }
    }
  }

  typealias Probe = @Sendable (ContinuousClock.Instant) async throws -> Detection

  nonisolated let expected: String
  private let probe: Probe
  private let interval: Duration
  private let budget: Duration
  private var prepared = false
  private var started = false

  init?(expected: String, result: Fusion.Result) throws {
    let label = expected.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !label.isEmpty else { return nil }
    guard case .found = result.global else { throw Failure("Inspect a unique target first.") }
    let context = Context(result)
    self.init(expected: label) { deadline in
      try await context.read(label, deadline: deadline)
    }
  }

  init(
    expected: String, interval: Duration = .milliseconds(150), budget: Duration = .seconds(2),
    probe: @escaping Probe
  ) {
    self.expected = expected
    self.interval = interval
    self.budget = budget
    self.probe = probe
  }

  /// Establish absence just before the caller rechecks and sends the approved action.
  func prepare() async throws {
    guard !started else { throw Failure("Result check already used. Inspect again.") }
    started = true
    let status = try await observe(until: .now + budget)
    switch status {
    case .missing: prepared = true
    case .observed, .ambiguous:
      throw Failure("Expected label already present. No input sent.")
    default: throw Failure(status.summary + ". No input sent.")
    }
  }

  func verify() async throws -> Status {
    guard prepared else { return .unavailable }
    prepared = false
    let deadline = ContinuousClock.now + budget
    for attempt in 0..<10 {
      if attempt > 0 {
        try await Task.sleep(until: min(.now + interval, deadline), clock: .continuous)
      }
      let status = try await observe(until: deadline)
      if status != .missing { return status }
    }
    return .missing
  }

  private func observe(until deadline: ContinuousClock.Instant) async throws -> Status {
    try Task.checkCancellation()
    guard ContinuousClock.now < deadline else { return .timedOut }
    do {
      let match = try await probe(deadline)
      try Task.checkCancellation()
      guard ContinuousClock.now < deadline else { return .timedOut }
      switch match {
      case .found: return .observed
      case .missing: return .missing
      case .ambiguous: return .ambiguous
      case .stale: return .focusChanged
      }
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      try Task.checkCancellation()
      return ContinuousClock.now >= deadline ? .timedOut : .unavailable
    }
  }

  // Keep only identity and geometry. Do not retain the preview image.
  private struct Context: Sendable {
    let pid: pid_t
    let displayID: CGDirectDisplayID
    let bounds: CGRect
    nonisolated(unsafe) let window: AXUIElement

    init(_ result: Fusion.Result) {
      pid = result.pid
      displayID = result.displayID
      bounds = result.bounds
      window = result.window
    }

    func active() async -> Bool {
      await Accessibility.frontmostPID() == pid && CGMainDisplayID() == displayID
        && CGDisplayBounds(displayID) == bounds
    }

    func read(_ label: String, deadline: ContinuousClock.Instant) async throws -> Detection {
      guard AXIsProcessTrusted() else { throw Failure("Accessibility permission required.") }
      guard await active() else { return .stale }
      let match = try Accessibility.inspect(
        label, pid: pid, display: bounds, expectedWindow: window,
        staticTextOnly: true, deadline: deadline)
      return await active() ? match : .stale
    }
  }
}
