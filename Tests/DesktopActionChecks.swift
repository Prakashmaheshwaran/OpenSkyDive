import Foundation

@MainActor
func runDesktopActionChecks() async throws {
  func rejects(_ operation: () async throws -> Void) async throws {
    do {
      try await operation()
      fatalError("Expected an unsafe or unsupported action to fail")
    } catch is Failure {}
  }

  let name = try DesktopActions.appName("  chrome ")
  precondition(name == "Google Chrome")
  for invalid in ["", "../Safari", "file:///Applications", "a:b", "one\ntwo", ".hidden"] {
    try await rejects { _ = try DesktopActions.appName(invalid) }
  }
  let candidate = URL(fileURLWithPath: "/mock/Editor.app", isDirectory: true)
  let other = URL(fileURLWithPath: "/mock2/Editor.app", isDirectory: true)
  let selected = try DesktopActions.resolve("editor", candidates: [candidate, candidate])
  precondition(selected.path == candidate.path)
  try await rejects { _ = try DesktopActions.resolve("Editor", candidates: [candidate, other]) }
  try await rejects { _ = try DesktopActions.resolve("Edit", candidates: [candidate]) }
  try DesktopActions.validateText("Test 🙂")
  for invalid in ["", "\r", "a\nb", "\t", String(repeating: "🙂", count: 2049)] {
    try await rejects { try DesktopActions.validateText(invalid) }
  }

  let passage = "First line\nSecond line 🙂"
  let selection = NSRange(location: 18, length: passage.utf16.count)
  let read = try DesktopActions.checkedSelection(selection, matching: passage) { passage }
  precondition(read == passage)
  for invalid in [
    NSRange(location: 0, length: 0), NSRange(location: 0, length: 2049),
    NSRange(location: -1, length: 1), NSRange(location: NSNotFound, length: 2),
  ] {
    try await rejects {
      _ = try DesktopActions.checkedSelection(invalid) {
        fatalError("Read outside selection bounds")
      }
    }
  }
  try await rejects {
    _ = try DesktopActions.checkedSelection(selection, matching: "Other") {
      fatalError("Read after length changed")
    }
  }
  for mismatch: String? in [nil, "short", "Other line\nSecond line 🙂"] {
    try await rejects {
      _ = try DesktopActions.checkedSelection(selection, matching: passage) { mismatch }
    }
  }
  // Canonically equivalent strings can have different UTF-16 code units.
  let combined = "a\u{301}\u{323}"
  let reordered = "a\u{323}\u{301}"
  precondition(combined == reordered)
  try await rejects {
    _ = try DesktopActions.checkedSelection(
      NSRange(location: 0, length: 3), matching: combined
    ) { reordered }
  }
  let full = String(repeating: "🙂", count: 1024)
  precondition(WritingMaterial.accepts(full, draft: false))
  precondition(!WritingMaterial.accepts(full + "a", draft: false))
  precondition(!WritingMaterial.accepts(String(repeating: "界", count: 1400), draft: false))
  let longDraft = String(repeating: "a ", count: 2047) + "a"
  precondition(WritingMaterial.accepts(longDraft, draft: true))
  precondition(!WritingMaterial.accepts(longDraft + " ", draft: true))
  precondition(!WritingMaterial.accepts(longDraft, draft: false))
  for unsafe in ["", "  ", "one\rtwo", "one\ttwo", "a\u{202e}b", "API key: example"] {
    precondition(!WritingMaterial.accepts(unsafe, draft: false))
    precondition(!WritingMaterial.accepts(unsafe, draft: true))
  }
  let fixture = WritingMaterial(fixture: passage, draft: false)
  precondition(fixture.valid)
  precondition(!WritingMaterial(fixture: passage, draft: true, time: .now - .seconds(120)).valid)
  precondition(!WritingMaterial(fixture: passage, draft: true, time: .now + .seconds(60)).valid)
  for view in [
    WindowContext.Snapshot(pid: 0, app: "Studio"),
    WindowContext.Snapshot(pid: 0, app: "Studio", truncated: true),
    WindowContext.Snapshot(pid: 0, app: "Studio", limited: true),
    WindowContext.Snapshot(pid: 0, app: "Studio", containsSecureFields: true),
    WindowContext.Snapshot(pid: 0, app: "Studio", hasSecureInput: true),
  ] {
    precondition(!fixture.matches(view))
    try await rejects { _ = try await DesktopActions.captureSelection(in: view) }
    try await rejects { try await DesktopActions.validateMaterial(fixture, in: view) }
    try await rejects {
      _ = try await DesktopActions.prepareType("New", in: view, material: fixture)
    }
  }

  let previous = "Cafe\u{301} 🙂"
  let end = previous.utf16.count
  let caret = NSRange(location: end, length: 0)
  let limit = String(repeating: "🙂", count: 256)
  try DesktopActions.validateReplacement("New value", replacing: limit)
  try DesktopActions.validateReplacement(limit, replacing: previous)
  for invalid in ["", " ", "a\nb", "one\rtwo", "a\u{202e}b", "API key: example", limit + "x"] {
    try await rejects { try DesktopActions.validateReplacement("New", replacing: invalid) }
    try await rejects { try DesktopActions.validateReplacement(invalid, replacing: previous) }
  }
  try await rejects { try DesktopActions.validateReplacement(previous, replacing: previous) }
  precondition(DesktopActions.matchesReplacement(previous, count: end, caret: caret) { previous })
  precondition(DesktopActions.matchesReplacement(previous, count: end, caret: nil) { previous })
  for changed: String? in [nil, "Café 🙂", "Case\u{301} 🙂", previous + " "] {
    precondition(!DesktopActions.matchesReplacement(previous, count: end, caret: caret) { changed })
  }
  for wrong in [
    NSRange(location: 0, length: end), NSRange(location: end - 1, length: 0),
    NSRange(location: end, length: 1),
  ] {
    precondition(
      !DesktopActions.matchesReplacement(previous, count: end, caret: wrong) {
        fatalError("Read despite changed selection")
      })
  }
  for wrong in [-1, 0, end - 1, end + 1, Int.max] {
    precondition(
      !DesktopActions.matchesReplacement(previous, count: wrong, caret: caret) {
        fatalError("Read before confirming the field length")
      })
  }
  for view in [
    WindowContext.Snapshot(pid: 0, app: "Fixture", truncated: true),
    WindowContext.Snapshot(pid: 0, app: "Fixture", containsSecureFields: true),
  ] {
    try await rejects {
      _ = try await DesktopActions.prepareReplacement("New", replacing: previous, in: view)
    }
  }

  var sends = 0
  var dispatches = 0
  let frame = CGRect(x: 0, y: 0, width: 100, height: 50)
  let ticket = DesktopActions.Ticket(frame: frame) {
    precondition(dispatches == 1)
    sends += 1
  }
  ticket.onDispatch = { dispatches += 1 }
  precondition(ticket.frame == frame && sends == 0)
  try await ticket.perform()
  try await rejects { try await ticket.perform() }
  let expired = DesktopActions.Ticket(frame: frame, lifetime: .zero) { sends += 1 }
  expired.onDispatch = { fatalError("Expired ticket entered dispatch") }
  try await rejects { try await expired.perform() }
  let changed = DesktopActions.Ticket(frame: frame) { _ in throw Failure("Focus changed") }
  changed.onDispatch = { fatalError("Rejected target entered dispatch") }
  try await rejects { try await changed.perform() }
  try await rejects { try await changed.perform() }
  let cancelled = DesktopActions.Ticket(frame: frame) { sends += 1 }
  cancelled.onDispatch = { fatalError("Cancelled ticket entered dispatch") }
  let job = Task {
    withUnsafeCurrentTask { $0?.cancel() }
    try await cancelled.perform()
  }
  do {
    try await job.value
    fatalError("Cancelled ticket delivered")
  } catch is CancellationError {}
  try await rejects { try await cancelled.perform() }
  precondition(sends == 1 && dispatches == 1)

  // Model a partial sequence. A failed second key must not erase the first delivery.
  let partial = DesktopActions.Ticket(frame: frame) { sending in
    sending()
    precondition(dispatches == 2)
    sending()
    throw Failure("Interrupted")
  }
  partial.onDispatch = { dispatches += 1 }
  try await rejects { try await partial.perform() }
  try await rejects { try await partial.perform() }
  precondition(dispatches == 2 && partial.onDispatch == nil)
}
