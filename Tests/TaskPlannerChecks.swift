import Foundation

func runTaskPlannerChecks() async throws {
  typealias Step = TaskPlanner.Step
  let examples: [(String, [Step])] = [
    ("Open Text Edit then make a new document", [.open("TextEdit"), .newDocument]),
    ("Click the “Save” button", [.click("Save")]),
    ("Find the Export button", [.find("Export")]),
    ("Open TextEdit and type hello", [.open("TextEdit"), .type("hello")]),
    ("Please open Safari, then scroll down.", [.open("Safari"), .scrollDown]),
    (
      "Open TextEdit and create a new document then type \"Hello\"",
      [.open("TextEdit"), .newDocument, .type("Hello")]
    ),
    (
      "Could you switch to Google Chrome and then find “Save and Close”?",
      [.open("Google Chrome"), .find("Save and Close")]
    ),
    ("Click on Allow, scroll up, click Save", [.click("Allow"), .scrollUp, .click("Save")]),
    ("Type “  Café 🛩️; then click Send.  ”", [.type("  Café 🛩️; then click Send.  ")]),
    ("Write Hello, world!", [.type("Hello, world!")]),
    ("Find \"Export\" then click \"Export\"", [.find("Export"), .click("Export")]),
    (
      "Launch TextEdit. Open a new document. Type \"First, second and third.\".",
      [.open("TextEdit"), .newDocument, .type("First, second and third.")]
    ),
  ]
  for (command, wanted) in examples {
    let steps = try await TaskPlanner.plan(command, useModel: false)
    precondition(steps == wanted, "Wrong plan for \(command): \(steps)")
    precondition(steps.allSatisfy { !$0.summary.isEmpty })
  }
  for unsupported in [
    "Open Safari then create a new document", "", " ", "run whoami", "open /tmp/file",
    "open https://example.com",
    "open TextEdit then delete everything", "click Save twice", "click Save; quit",
    "click \"Save\" now", "type \"hello\" then press Enter", "type \" \"",
    "click \"missing quote", "Open Finder\nclick Delete", "type a\u{202E}b",
    "type " + String(repeating: "a", count: 1001),
    Array(repeating: "scroll down", count: 9).joined(separator: " then "),
  ] {
    do {
      _ = try await TaskPlanner.plan(unsupported, useModel: false)
      fatalError("Unexpected supported command: \(unsupported)")
    } catch is Failure {}
  }
  let cancelled = Task {
    withUnsafeCurrentTask { $0?.cancel() }
    return try await TaskPlanner.plan("Open Finder", useModel: false)
  }
  do {
    _ = try await cancelled.value
    fatalError("Cancelled command returned a plan")
  } catch is CancellationError {}
}
