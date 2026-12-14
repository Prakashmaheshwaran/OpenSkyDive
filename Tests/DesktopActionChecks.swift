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

  var sends = 0
  let frame = CGRect(x: 0, y: 0, width: 100, height: 50)
  let ticket = DesktopActions.Ticket(frame: frame) { sends += 1 }
  precondition(ticket.frame == frame && sends == 0)
  try await ticket.perform()
  try await rejects { try await ticket.perform() }
  let expired = DesktopActions.Ticket(frame: frame, lifetime: .zero) { sends += 1 }
  try await rejects { try await expired.perform() }
  let changed = DesktopActions.Ticket(frame: frame) { throw Failure("Focus changed") }
  try await rejects { try await changed.perform() }
  try await rejects { try await changed.perform() }
  let cancelled = DesktopActions.Ticket(frame: frame) { sends += 1 }
  let job = Task {
    withUnsafeCurrentTask { $0?.cancel() }
    try await cancelled.perform()
  }
  do {
    try await job.value
    fatalError("Cancelled ticket delivered")
  } catch is CancellationError {}
  try await rejects { try await cancelled.perform() }
  precondition(sends == 1)
}
