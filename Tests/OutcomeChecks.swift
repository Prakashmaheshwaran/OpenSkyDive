import Foundation

private actor ScriptedLabels {
  private var responses: [Detection]
  private(set) var reads = 0

  init(_ responses: [Detection]) { self.responses = responses }

  func read() throws -> Detection {
    reads += 1
    guard !responses.isEmpty else { throw Failure("Window unavailable") }
    return responses.removeFirst()
  }
}

func runOutcomeChecks() async throws {
  let expected = "Activations · 1"
  let found = Detection.found(CGRect(x: 30, y: 20, width: 100, height: 20))
  func make(_ labels: ScriptedLabels) -> Outcome {
    Outcome(expected: expected, interval: .zero) { _ in try await labels.read() }
  }

  for initial in [found, .ambiguous(2), .stale] {
    let check = make(ScriptedLabels([initial]))
    do {
      try await check.prepare()
      fatalError("Unsafe initial result")
    } catch is Failure {}
    let invalid = try await check.verify()
    precondition(invalid == .unavailable)
  }

  let cases: [([Detection], Outcome.Status)] = [
    ([.missing, found], .observed), ([.ambiguous(2)], .ambiguous), ([.stale], .focusChanged),
    ([], .unavailable), (Array(repeating: .missing, count: 10), .missing),
  ]
  for (responses, status) in cases {
    let labels = ScriptedLabels([.missing] + responses)
    let check = make(labels)
    try await check.prepare()
    let actual = try await check.verify()
    precondition(actual == status)
    let repeated = try await check.verify()
    precondition(repeated == .unavailable)
    let calls = await labels.reads
    precondition(calls == 1 + max(1, responses.count))
  }

  let late = Outcome(expected: expected, interval: .seconds(1), budget: .milliseconds(50)) { _ in
    .missing
  }
  try await late.prepare()
  let timeout = try await late.verify()
  precondition(timeout == .timedOut)

  let labels = ScriptedLabels([.missing, found])
  let cancelled = Outcome(expected: expected) { _ in
    let result = try await labels.read()
    if result == found { withUnsafeCurrentTask { $0?.cancel() } }
    return result
  }
  try await cancelled.prepare()
  let task = Task { try await cancelled.verify() }
  do {
    _ = try await task.value
    fatalError("Published a cancelled result")
  } catch is CancellationError {}
}
