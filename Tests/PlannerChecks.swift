import Foundation

func runPlannerChecks() async throws {
  let preview = try await Planner.plan("Please find Export", useModel: false)
  precondition(preview.action == nil && preview.target == "Export" && preview.expected == nil)
  let click = try await Planner.plan(
    "Click \"Increment\" and expect \"Activations · 1\"", useModel: false)
  precondition(
    click.action == .click && click.target == "Increment" && click.expected == "Activations · 1")
  let key = try await Planner.plan("Could you press Space on “Save and Close”?", useModel: false)
  precondition(key.action == .space && key.target == "Save and Close")
  let spoken = try await Planner.plan("click on Save As then expect Done.", useModel: false)
  precondition(spoken.action == .click && spoken.target == "Save As" && spoken.expected == "Done")
  let space = try Planner.checked(key, classification: "pressSpace")
  precondition(space.action == .space && space.target == key.target)
  let checked = try Planner.checked(click, classification: "click\n")
  precondition(checked.target == click.target && checked.expected == click.expected)
  for invalid in ["CLICK", "find another label", "SPACE", "FIND CLICK", "REJECT", ""] {
    do {
      _ = try Planner.checked(preview, classification: invalid)
      fatalError("Unexpected model acceptance")
    } catch is Failure {}
  }
  for invalid in [
    "", "Click", "Click \"\"", "Click “ ”", "Open Export", "Click Save and click Send",
    "Click Save then Close", "Find Save expect Done", "Click Save; delete all",
    "Press Return on Send",
    "Click Save twice", "click \"Save\" and expect \"Done\" then click Yes", "Find A\nClick B",
    "Click \"Save", "Find " + String(repeating: "a", count: 101),
  ] {
    do {
      _ = try await Planner.plan(invalid, useModel: false)
      fatalError("Unexpected request accepted: \(invalid)")
    } catch is Failure {}
  }
  let task = Task {
    withUnsafeCurrentTask { $0?.cancel() }
    return try await Planner.plan("Click Save", useModel: false)
  }
  do {
    _ = try await task.value
    fatalError("Cancelled plan returned")
  } catch is CancellationError {}
}
