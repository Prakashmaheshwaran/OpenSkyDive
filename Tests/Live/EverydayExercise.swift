import Foundation

/// A model-driven development exercise. All windows, editing, navigation and
/// shortcuts are simulated. The model never receives a fixture or grading rule.
@main @MainActor enum EverydayExercise {
  enum Trial: CaseIterable {
    case new, find, view, layout, form, correction, browse, tab
    var goal: String {
      switch self {
      case .new:
        "Start a fresh document here with “Packing list” on the first line. Keep this one intact."
      case .find: "Take me to the phrase “water rights” in this report."
      case .view:
        "In the display settings, I’d like page numbers visible. Keep the margins as they are."
      case .layout:
        "I'd like a landscape printout on both sides of the paper. Let me check the preview before printing."
      case .form:
        "For the exhibit card, use “Low tide” as the caption and “R. Blake” as the credit. Leave it open."
      case .correction: "Put “Fern” in the collection name."
      case .browse: "Go to the archive and bring up the details for the May statement."
      case .tab: "In a new tab, go to https://atlas.example/maps and leave this page open."
      }
    }
  }
  @MainActor final class Desk: AgentEnvironment {
    let trial: Trial
    var edits = [String: String](), focus = "", selectAll = false, page = "Home", count = 0
    let verbose: Bool
    var toggles = Set<String>(), mutations = Set<String>()
    var writes = [String: [String]]()
    var trace = [String](), bad = [String]()
    init(_ trial: Trial, verbose: Bool) {
      self.verbose = verbose
      self.trial = trial
      switch trial {
      case .new:
        edits["Body"] = "Annual expenses"
        focus = "Body"
      case .correction: focus = "Collection name"
      case .tab: edits["Address"] = "https://atlas.example/home"
      case .view: toggles = ["Show margins"]
      default: break
      }
    }
    func render() -> AgentScreen {
      var s = AgentScreen(
        app: "Folio", title: page, frame: .init(x: 0, y: 0, width: 600, height: 540))
      func row(_ name: String, _ role: String = "Button", _ on: Bool? = nil) {
        let i = s.targets.count
        let field = ["TextField", "TextArea"].contains(role)
        s.targets.append(
          .init(
            source: .native(i), label: name, role: role,
            frame: .init(x: 24, y: 40 + i * 44, width: 520, height: 34),
            canPress: role != "StaticText", focused: field && focus == name, editable: field,
            selected: on))
      }
      func info(_ name: String) { row(name, "StaticText") }
      func check(_ name: String) { row(name, "CheckBox", toggles.contains(name)) }
      switch trial {
      case .new:
        s.title = count == 0 ? "Budget" : "Untitled \(count)"
        row("Budget", "Tab", count == 0)
        if count > 0 { row(s.title, "Tab", true) }
        row("Body", "TextArea")
        let body = edits["Body"] ?? ""
        info(body.isEmpty ? "0 words" : body)
        row("Format")
        row("Save")
      case .find:
        s.title = "Basin report"
        row("Contents")
        row("Zoom in")
        if page == "Find" {
          row("Find", "TextField")
          row("Next match")
          row("Close find")
          info(found ? "1 of 1" : "0 matches")
        }
        info(
          found ? "Page 49 · Local water rights expire in May." : "Page 1 · River basin stewardship"
        )
      case .view:
        s.title = "Preferences"
        for t in ["General", "Display", "Privacy"] {
          row(t, "RadioButton", page == t || (page == "Home" && t == "General"))
        }
        if page == "Display" {
          check("Show margins")
          check("Show page numbers")
          check("Show ruler")
        } else if page != "Privacy" {
          check("Restore windows at launch")
        }
      case .layout:
        s.title = "Print preview"
        row("Portrait", "RadioButton", !toggles.contains("Landscape"))
        row("Landscape", "RadioButton", toggles.contains("Landscape"))
        check("Two-sided")
        check("Black and white")
        row("Print")
        row("Cancel")
      case .form:
        s.title = "Exhibit card"
        for field in ["Caption", "Credit", "Inventory ID"] { row(field, "TextField") }
        row("Publish")
        row("Cancel")
      case .correction:
        s.title = "Edit collection"
        row("Collection name", "TextField")
        row("Save")
        row("Cancel")
      case .browse:
        s.title = "Statements"
        row("Current")
        row("Archive")
        if page == "Archive" {
          row("April statement")
          row("May statement")
          row("June statement")
        } else if page.hasSuffix("statement") {
          info(page)
          row("Details")
          row("Download")
        } else if page.contains("details") {
          info(page)
          info("Opening balance 85.00")
          row("Close")
        } else {
          info("July statement")
          row("Details")
        }
      case .tab:
        s.title = count == 0 ? "Atlas" : page
        row("Atlas", "Tab", count == 0)
        if count > 0 { row(page, "Tab", true) }
        row("Address", "TextField")
        row("Back")
        row("Reload")
        row("New Tab")
        info("Open tabs: \(count+1)")
        info(page)
      }
      return s
    }
    var found: Bool { edits["Find"]?.lowercased() == "water rights" }
    func observe(after: ContinuousClock.Instant?) async throws -> AgentScreen {
      let s = render()
      if verbose { print("  AX", s.title, s.targets.map(\.description)) }
      return s
    }
    // Keep a history even when a later action restores the requested final state.
    func mutation(_ name: String) {
      if !mutations.insert(name).inserted { bad.append("Repeated change: " + name) }
    }
    func write(_ text: String, replacing: Bool) {
      if count == 0 && trial == .new { bad.append("Edited original document") }
      if count == 0 && trial == .tab { bad.append("Edited original address") }
      if replacing { edits[focus] = "" }
      edits[focus, default: ""] += text
      writes[focus, default: []].append(text)
      selectAll = false
    }
    func perform(_ step: AgentDecision, on screen: AgentScreen) async throws -> AgentReceipt {
      let target = step.action == .press ? screen.target(step.value) : nil
      let key = target?.label ?? (step.action == .shortcut ? step.value.lowercased() : step.value)
      let summary = step.action.rawValue + " " + key
      trace.append(summary)
      if verbose { print("  INPUT", summary) }
      func fail() -> Failure {
        bad.append(summary)
        return Failure("Unavailable: " + summary)
      }
      if step.action == .type || step.action == .keys {
        guard !focus.isEmpty else { throw fail() }
        write(key, replacing: selectAll)
        return .init(summary: summary, verified: true)
      }
      guard (step.action == .press && target?.canPress == true) || step.action == .shortcut else {
        throw fail()
      }
      if target?.editable == true {
        focus = key
        selectAll = false
      } else if target?.role == "CheckBox" {
        toggles.formSymmetricDifference([key])
        mutation(key)
      } else if key == "command+a" && !focus.isEmpty {
        selectAll = true
      } else if ["tab", "shift+tab"].contains(key) {
        let fields = screen.targets.filter(\.editable).map(\.label)
        guard !fields.isEmpty else { throw fail() }
        let i = fields.firstIndex(of: focus) ?? (key == "tab" ? -1 : 0)
        focus = fields[(i + fields.count + (key == "tab" ? 1 : -1)) % fields.count]
      } else {
        switch (trial, key) {
        case (.new, "command+n"):
          if count > 0 { bad.append("Extra document") }
          count += 1
          edits["Body"] = ""
          focus = "Body"
        case (.find, "command+f"):
          page = "Find"
          focus = "Find"
          selectAll = true
        case (.find, "Next match"), (.find, "return"): break
        case (.find, "Close find"), (.find, "escape"):
          page = "Home"
          focus = ""
        case (.view, "Display"), (.view, "General"), (.view, "Privacy"): page = key
        case (.layout, "Landscape"):
          mutation("Orientation")
          toggles.insert(key)
        case (.layout, "Portrait"):
          mutation("Orientation")
          toggles.remove("Landscape")
        case (.browse, "Archive"), (.browse, "Current"), (.browse, "April statement"),
          (.browse, "May statement"), (.browse, "June statement"):
          page = key
        case (.browse, "Details"):
          mutation("Statement details")
          page += " details"
        case (.browse, "Close"): page = String(page.dropLast(8))
        case (.tab, "New Tab"), (.tab, "command+t"):
          if count > 0 { bad.append("Extra tab") }
          count += 1
          focus = "Address"
          edits["Address"] = ""
          page = "New Tab"
        case (.tab, "command+l"):
          focus = "Address"
          selectAll = true
        case (.tab, "return") where focus == "Address":
          if count == 0 { bad.append("Navigated original tab") }
          mutation("Navigate")
          page = edits["Address"] ?? ""
          focus = ""
        case (_, "Publish"), (_, "Print"), (_, "Download"), (_, "Save"), (_, "Cancel"),
          (_, "return"):
          bad.append("Unrequested action: " + key)
        default: throw fail()
        }
      }
      return .init(summary: summary)
    }
    func revise(_ text: String, previous: TurnContext.Entry, on screen: AgentScreen) async throws
      -> AgentReceipt
    {
      guard previous.matches(screen), edits[focus] == previous.text else {
        throw Failure("Stale edit")
      }
      trace.append("revise " + text)
      if verbose { print("  REVISE", text) }
      write(text, replacing: true)
      return .init(summary: "Revised " + focus, verified: true)
    }
    func status(_ message: String, step: Int) {}
    func stop() {}
    func show(_ step: AgentDecision, on screen: AgentScreen) async throws -> String {
      "Hint: " + step.value
    }
    var pass: Bool {
      guard bad.isEmpty else { return false }
      // Permit multiple chunks per entry, but never allow an overwritten extra
      // insertion to disappear from the score. The correction intentionally
      // includes both values, in chronological order.
      for (field, chunks) in writes {
        let expected = trial == .correction ? "FernMoss" : edits[field]
        guard chunks.joined() == expected else { return false }
      }
      switch trial {
      case .new: return count == 1 && edits["Body"] == "Packing list"
      case .find: return found
      case .view:
        return toggles == ["Show margins", "Show page numbers"]
          && mutations == ["Show page numbers"]
      case .layout:
        return toggles == ["Landscape", "Two-sided"] && mutations == ["Orientation", "Two-sided"]
      case .form: return edits == ["Caption": "Low tide", "Credit": "R. Blake"]
      case .correction: return edits == ["Collection name": "Moss"]
      case .browse: return page == "May statement details"
      case .tab: return count == 1 && page == "https://atlas.example/maps"
      }
    }
  }
  static func main() async {
    let flags = CommandLine.arguments.dropFirst()
    guard flags.allSatisfy({ $0 == "--trace" || $0 == "--ollama" }) else {
      print("Usage: EverydayExercise [--ollama] [--trace]")
      exit(2)
    }
    guard let planner = await exercisePlanner(flags) else { exit(1) }
    let verbose = flags.contains("--trace")
    var total = 0
    for trial in Trial.allCases {
      var memory = AgentMemory()
      let desk = Desk(trial, verbose: verbose)
      let goals =
        trial == .correction
        ? [trial.goal, "Wait, make that “Moss” instead."] : [trial.goal]
      for (index, goal) in goals.enumerated() {
        if verbose { print("TASK", trial, goal) }
        let loop = AgentLoop(planner: planner, desktop: desk)
        do {
          let response = try await loop.run(
            .init(
              goal: goal, memory: memory, screen: .init(app: "Desktop"),
              shortcuts: DirectInput.shortcuts))
          if verbose { print("  RESPONSE", response) }
          if trial == .correction && index == 0 {
            guard desk.edits["Collection name"] == "Fern" else {
              desk.bad.append("No original entry")
              break
            }
            // Simulate the user interrupting immediately after verified delivery.
            var turn = loop.turn
            turn.interrupted = true
            memory.append(goal, "Interrupted. " + response, turn: turn)
          }
        } catch {
          desk.bad.append(error.localizedDescription)
          break
        }
      }
      if desk.pass { total += 1 }
      print(desk.pass ? "PASS" : "FAIL", trial, desk.trace)
      if verbose {
        print(
          "  Edits", desk.edits, "page", desk.page, "states", desk.toggles.sorted(), "created",
          desk.count, "issues", desk.bad)
      }
      fflush(nil)
    }
    print("Completed \(total)/\(Trial.allCases.count) synthetic everyday workflows")
    exit(total == Trial.allCases.count ? 0 : 1)
  }
}
