import Foundation

/// Remember the boundaries of edits during this task only. Many controls expose
/// their new value as a label, so a label by itself is not a stable identity.
struct EditedField: Sendable {
  let app: String
  let name: String
  let role: String
  let frame: CGRect
  let index: Int
  let summary: String

  init?(_ screen: AgentScreen, summary: String) {
    guard let index = screen.targets.firstIndex(where: { $0.focused && $0.editable }) else {
      return nil
    }
    let field = screen.targets[index]
    self.app = screen.app
    self.name = field.label
    self.role = field.role
    self.frame = field.frame
    self.index = index
    self.summary = summary
  }

  func matches(_ item: AgentTarget, in screen: AgentScreen) -> Bool {
    guard app == screen.app, item.role == role, item.editable else { return false }
    if !frame.isEmpty && item.frame == frame { return true }
    if !name.isEmpty, item.label == name,
      screen.targets.filter({ $0.editable && $0.label == name }).count == 1
    {
      return true
    }
    return frame.isEmpty && screen.targets.firstIndex(of: item) == index
  }

  static let instructions = """
    Decide when to stop after text entry. draft means leave text in place for the user. task means perform a further operation, including applying a rename or doing a search. If the user says to keep editing, leave an editor open or avoid saving, sending or submitting, choose draft. Writing, editing text or filling fields alone is draft. An explicit request to save, send or submit is task.
    """
}

extension AgentRequest {
  var remainingFields: [AgentTarget] {
    screen.targets.filter { target in
      target.editable && (target.focused || target.canPress)
        && !writtenFields.contains(where: { $0.matches(target, in: screen) })
    }
  }

  var editingDraft: Bool { draftOnly == true && !writtenFields.isEmpty }

  var insertionSummary: String {
    writtenFields.map(\.summary).joined(separator: " ")
  }

  var fieldContext: String {
    let filled = writtenFields.map(\.name)
    return """
      User request: \(goal)
      Already filled: \(filled.isEmpty ? "none" : filled.joined(separator: ", "))
      Remaining fields: \(remainingFields.map(\.label).joined(separator: ", "))
      Which field still requires a user-specified value?
      """
  }
}
