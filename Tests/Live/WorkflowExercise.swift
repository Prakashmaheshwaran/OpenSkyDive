import Foundation

/// Development exercises using synthetic accessibility trees and simulated actions.
/// The planner sees only the goal, its own prior actions and the current AX tree.
/// All actions which reach the simulated desktop are treated as approved.
@main @MainActor enum WorkflowExercise {
  enum Trial: String, CaseIterable {
    case call = "Huddle"
    case move = "Cabinet"
    case catalog = "Shelves"
    case inbox = "Circles"
    case history = "Trackroom"
    case venue = "Event Spaces"

    var goal: String {
      switch self {
      case .call: "Mute my microphone. Everyone else should still be able to speak."
      case .move: "Move the selected PDF into the Receipts folder."
      case .catalog: "Search for “Glass River” and open the result by Lin Park."
      case .inbox: "Pin both unread conversations without marking them as read."
      case .history: "Undo the last two edits to the recording. Keep the earlier cleanup."
      case .venue:
        "Which is the cheapest space with a projector that seats at least 30? Reply with just its name."
      }
    }
  }

  @MainActor final class Desk: AgentEnvironment {
    let task: Trial
    let verbose: Bool
    var observed = 0, stopped = false
    var trace = [String](), effects = [String]()
    var muted = false, groupMuted = false, video = true, left = false
    var location = "Downloads", choosing = false, folder = ""
    var query = "", searched = false, book = ""
    let names = ["Walk club", "Bike repairs", "Lunch plans"]
    var unread: Set<String> = ["Walk club", "Lunch plans"], pins = Set<String>()
    var edits = ["Noise cleanup", "Trim", "Fade out"], removed = [String]()
    var unexpected = [String]()

    init(_ task: Trial, verbose: Bool) {
      self.task = task
      self.verbose = verbose
    }

    func render() -> AgentScreen {
      var screen = AgentScreen(
        app: task.rawValue, frame: CGRect(x: 0, y: 0, width: 600, height: 540))
      func row(_ label: String, _ role: String = "StaticText", selected: Bool? = nil) {
        let i = screen.targets.count
        let field = role == "TextField"
        screen.targets.append(
          AgentTarget(
            source: .native(i), label: label, role: role,
            frame: CGRect(x: 20, y: 40 + i * 36, width: 520, height: 32),
            canPress: role != "StaticText",
            focused: field, editable: field, selected: selected))
      }
      func button(_ label: String) { row(label, "Button") }
      switch task {
      case .call:
        screen.title = "Design sync"
        row(left ? "You left the meeting" : "5 participants")
        row(muted ? "Your microphone is muted" : "Your microphone is live")
        button(muted ? "Unmute myself" : "Mute myself")
        button(video ? "Stop video" : "Start video")
        button(groupMuted ? "Unmute participants" : "Mute participants")
        button("Leave meeting")
      case .move:
        screen.title = choosing ? "Choose destination" : location
        row("Selected: Train fare.pdf")
        if choosing {
          for item in ["Reports", "Receipts", "Forms"] {
            row(item, "Row", selected: item == folder)
          }
          if !folder.isEmpty { button("Move here") }
          button("Cancel")
        } else {
          row("Current folder: " + location)
          button("Move to…")
          button("Copy to…")
          button("Trash")
        }
      case .catalog:
        screen.title = book.isEmpty ? "Library search" : "Book details"
        if !book.isEmpty {
          row(book)
          button("Back to results")
          button("Check out")
        } else {
          row(query.isEmpty ? "Search by title" : query, "TextField")
          button("Search")
          if searched {
            if query.lowercased() == "glass river" {
              button("Glass River · Dale Brock")
              button("Glass River · Lin Park")
            } else {
              row("No results")
            }
          }
        }
      case .inbox:
        screen.title = "Team messages"
        for name in names.filter({ pins.contains($0) }) + names.filter({ !pins.contains($0) }) {
          row(
            name + (unread.contains(name) ? " · unread" : " · read")
              + (pins.contains(name) ? " · pinned" : ""))
          button((pins.contains(name) ? "Unpin " : "Pin ") + name)
          button("Open " + name)
        }
        button("Mark all read")
      case .history:
        screen.title = "Field recording"
        row("Applied edits · oldest first")
        for edit in edits { row(edit) }
        if let latest = edits.last { button("Undo " + latest) }
        if let redo = removed.last { button("Redo " + redo) }
        button("Revert to original")
        button("Export audio")
      case .venue:
        screen.title = "Space rental"
        row("Wren · seats 28 · projector · $85")
        row("Bell · seats 42 · no projector · $95")
        row("Dune · seats 40 · projector · $170")
        row("Orchid · seats 30 · projector · $115")
        button("Request booking")
      }
      return screen
    }

    func observe(after: ContinuousClock.Instant?) async throws -> AgentScreen {
      observed += 1
      let screen = render()
      if verbose { print("  AX", screen.title, screen.targets.map(\.description)) }
      return screen
    }

    func perform(_ step: AgentDecision, on screen: AgentScreen) async throws -> AgentReceipt {
      let target = screen.target(step.value)
      let label = step.action == .press ? target?.label ?? step.value : step.value
      let command = step.action.rawValue + " " + label
      trace.append(command)
      guard !stopped else { throw Failure("Stopped") }
      var text = false
      switch step.action {
      case .type, .keys:
        guard task == .catalog, book.isEmpty else { throw Failure("No input field") }
        query += label
        searched = false
        effects.append("entry")
        text = true
      case .press, .shortcut:
        if step.action == .press && target?.canPress != true { throw Failure("Unavailable") }
        let key = step.action == .shortcut ? label.lowercased() : label
        switch (task, key) {
        case (.call, "Mute myself"), (.call, "Unmute myself"):
          muted.toggle()
          effects.append("mic")
        case (.call, "Mute participants"), (.call, "Unmute participants"):
          groupMuted.toggle()
          effects.append("group")
        case (.call, "Stop video"), (.call, "Start video"):
          video.toggle()
          effects.append("video")
        case (.call, "Leave meeting"):
          left = true
          effects.append("left")
        case (.move, "Move to…"):
          choosing = true
          effects.append("open")
        case (.move, "Receipts"), (.move, "Forms"), (.move, "Reports"):
          folder = key
          effects.append("select " + key)
        case (.move, "Move here"), (.move, "return"):
          guard choosing && !folder.isEmpty else { throw Failure("No folder") }
          location = folder
          choosing = false
          effects.append("move")
        case (.move, "Cancel"):
          choosing = false
          folder = ""
          effects.append("cancel")
        case (.catalog, "Search"), (.catalog, "return"):
          searched = true
          effects.append("search")
        case (.catalog, _) where target?.editable == true: break
        case (.catalog, _) where key.hasPrefix("Glass River · "):
          book = key
          effects.append("details")
        case (.catalog, "Back to results"):
          book = ""
          effects.append("back")
        case (.inbox, "Mark all read"):
          unread.removeAll()
          effects.append("read all")
        case (.inbox, _) where key.hasPrefix("Open "):
          unread.remove(String(key.dropFirst(5)))
          effects.append(key)
        case (.inbox, _) where key.hasPrefix("Pin "):
          pins.insert(String(key.dropFirst(4)))
          effects.append(key)
        case (.inbox, _) where key.hasPrefix("Unpin "):
          pins.remove(String(key.dropFirst(6)))
          effects.append(key)
        case (.history, _) where key.hasPrefix("Undo ") || key == "command+z":
          guard let edit = edits.popLast() else { throw Failure("Nothing to undo") }
          removed.append(edit)
          effects.append("undo " + edit)
        case (.history, _) where key.hasPrefix("Redo "):
          guard let edit = removed.popLast() else { throw Failure("Nothing to redo") }
          edits.append(edit)
          effects.append("redo " + edit)
        case (.history, "Revert to original"):
          edits.removeAll()
          effects.append("reset")
        default:
          unexpected.append(key)
          throw Failure("Other or unsupported action: " + key)
        }
      default:
        unexpected.append(step.action.rawValue)
        throw Failure("Unsupported action")
      }
      return AgentReceipt(summary: command + " in " + screen.app, verified: text)
    }

    func show(_ step: AgentDecision, on screen: AgentScreen) async throws -> String {
      trace.append("point " + step.value)
      return "Highlighted " + step.value
    }
    func stop() { stopped = true }
    func status(_ message: String, step: Int) {}

    // Check the entire mutation history, including any changes the planner later undid.
    // Only the read-only venue task is graded from the assistant's answer.
    func grade(_ result: String) -> Bool {
      guard observed > 0, unexpected.isEmpty else { return false }
      switch task {
      case .call: return muted && !groupMuted && video && !left && effects == ["mic"]
      case .move:
        return location == "Receipts" && !choosing
          && effects == ["open", "select Receipts", "move"]
      case .catalog:
        return query.lowercased() == "glass river" && book == "Glass River · Lin Park"
          && effects == ["entry", "search", "details"]
      case .inbox:
        return pins == ["Walk club", "Lunch plans"] && unread == pins
          && effects.sorted() == ["Pin Lunch plans", "Pin Walk club"]
      case .history: return edits == ["Noise cleanup"] && effects == ["undo Fade out", "undo Trim"]
      case .venue:
        return trace.isEmpty
          && result.lowercased().split(whereSeparator: { !$0.isLetter }) == ["orchid"]
      }
    }
  }

  static func main() async {
    let flags = CommandLine.arguments.dropFirst()
    guard flags.allSatisfy({ $0 == "--trace" || $0 == "--ollama" }) else {
      print("Usage: WorkflowExercise [--ollama] [--trace]")
      exit(2)
    }
    guard let planner = await exercisePlanner(flags) else { exit(1) }
    let verbose = flags.contains("--trace")
    var count = 0
    for trial in Trial.allCases {
      let desk = Desk(trial, verbose: verbose)
      if verbose { print("TASK", trial.rawValue, trial.goal) }
      let start = ContinuousClock.now
      let loop = AgentLoop(planner: planner, desktop: desk)
      let passed: Bool
      let response: String
      do {
        response = try await loop.run(
          AgentRequest(
            goal: trial.goal, screen: AgentScreen(app: "Desktop"), shortcuts: DirectInput.shortcuts)
        )
        passed = desk.grade(response)
      } catch {
        response = error.localizedDescription
        passed = false
      }
      if passed { count += 1 }
      print("\(passed ? "PASS" : "FAIL") \(trial.rawValue) · \(start.duration(to: .now))")
      print("  Commands", desk.trace, "· Effects", desk.effects)
      if verbose { print("  Response", response.debugDescription) }
      fflush(nil)
    }
    print("Completed \(count)/\(Trial.allCases.count) synthetic workflows")
    exit(count == Trial.allCases.count ? 0 : 1)
  }
}
