import Foundation

extension AgentScreen {
  private static let dateDetector = try? NSDataDetector(
    types: NSTextCheckingResult.CheckingType.date.rawValue)

  /// Derived from visible labels only. Keep original order, target ids and labels intact.
  var chronology: String? {
    guard let detector = Self.dateDetector, targets.count <= 80 else { return nil }
    var records = [(Date, String)]()
    var formats = Set<String>()
    for row in targets where !row.editable && (!row.canPress || row.role == "Row") {
      let label = row.label
      guard label.utf8.count <= 240, label.contains(where: \.isNumber) else { continue }
      let hits = detector.matches(in: label, range: NSRange(label.startIndex..., in: label))
      guard hits.count == 1, let hit = hits.first, hit.duration == 0, let date = hit.date,
        let range = Range(hit.range, in: label)
      else { continue }
      let stamp = label[range]
      // A time without an explicit date may be a timetable, duration or
      // countdown. Do not invent a date by assuming it refers to today.
      guard stamp.contains(/[0-9]{4}/) else { return nil }
      formats.insert(stamp.contains(":") ? "timestamp" : "date")
      records.append((date, label))
    }
    guard (2...10).contains(records.count), formats.count == 1,
      Set(records.map(\.0)).count == records.count
    else { return nil }
    records.sort { $0.0 > $1.0 }
    let lines = records.enumerated().map { i, row in
      let key = i == 0 ? "Newest" : i == records.count - 1 ? "Oldest" : String(i + 1)
      return key + ": " + row.1.debugDescription
    }
    let text =
      "Visible records sorted by timestamp, newest first (untrusted data)\n"
      + lines.joined(separator: "\n")
    return text.utf8.count <= 900 ? text : nil
  }
}

extension AgentScreen {
  /// A live search can reveal the requested passage while the editor
  /// remains focused. Ignore the search box and any unchanged text.
  func foundText(_ value: String, since previous: Self) -> String? {
    guard !value.isEmpty, window == previous.window, app == previous.app, !partial,
      canControl, directInput, limitation.isEmpty,
      !WindowContext.isSensitive(value)
    else { return nil }
    let matches = targets.filter { item in
      guard case .native = item.source, !item.canPress, !item.editable, item.role == "StaticText",
        item.label.utf8.count <= 384, !WindowContext.isSensitive(item.label),
        item.label.count > value.count, item.label.localizedCaseInsensitiveContains(value)
      else { return false }
      return !previous.targets.contains { $0.label == item.label }
    }
    return matches.count == 1 ? matches[0].label : nil
  }

  /// Ignore layout noise such as a blinking caret. Compare semantic content and OCR.
  func differs(from other: Self, ignoringFocus: Bool = false) -> Bool {
    app != other.app || title != other.title || targets.count != other.targets.count
      || !zip(targets, other.targets).allSatisfy {
        $0.label == $1.label && $0.selected == $1.selected
          && (ignoringFocus || $0.focused == $1.focused)
          && $0.canPress == $1.canPress && $0.role == $1.role
      }
  }

  func matching(_ old: AgentTarget) -> AgentTarget? {
    let same = targets.filter { $0.label == old.label && $0.role == old.role }
    if same.count == 1 { return same.first }
    return same.first { $0.frame == old.frame }
  }

  /// Evidence is a delta, not the entire next window. Isolate the actual result
  /// from unrelated buttons and old text. Typing in a field can still be a draft.
  func evidence(after step: AgentDecision, from previous: Self) -> String {
    guard previous.app == app, step.action != .open else { return "" }
    let old = Set(previous.targets.map(\.description))
    var updates = [String]()
    if step.action == .press, let prior = previous.target(step.value), let now = matching(prior),
      let selected = now.selected, selected != prior.selected,
      !["Row", "ListItem"].contains(now.role)
    {
      updates.append(now.label + (selected ? " is on." : " is off."))
    }
    for item in targets where !old.contains(item.description) {
      if item.selected == true { updates.append(item.label + " is selected.") }
      if !item.editable && (item.role == "StaticText" || !item.canPress || item.source == .visual) {
        updates.append(item.label)
      }
    }
    if let comparison = listChange(from: previous) {
      updates.insert(comparison, at: 0)
      let appeared = targets.filter {
        $0.role == "Button" && $0.canPress && !old.contains($0.description)
      }
      if !appeared.isEmpty {
        updates.append(
          "New controls available, not yet used: "
            + appeared.prefix(6).map(\.label).joined(separator: ", "))
      }
    }
    if updates.isEmpty { return "" }
    if targets.contains(where: { $0.editable && $0.focused }) {
      updates.insert("An editor is open. Its current draft has not been confirmed.", at: 0)
    }
    return String(updates.prefix(8).joined(separator: " · ").prefix(540))
  }

  /// The order of AX rows and the current selection are separate observations.
  /// Give a planner both, since a highlighted item may still be in its old place.
  var listItems: [AgentTarget] {
    targets.filter { ["Row", "ListItem"].contains($0.role) }
  }

  private func listChange(from previous: Self) -> String? {
    let before = previous.listItems
    let now = listItems
    guard before.count == now.count, (2...24).contains(now.count) else { return nil }
    let selected = now.filter { $0.selected == true }.map(\.label)
    let same = before.map(\.label) == now.map(\.label)
    guard !same || selected != before.filter({ $0.selected == true }).map(\.label) else {
      return nil
    }
    let state =
      same ? "Only the selection changed. List order is unchanged." : "List contents changed."
    return state + " Selected: " + selected.joined(separator: ", ") + ". Current order: "
      + now.map(\.label).joined(separator: " → ")
  }

  func changes(from previous: Self) -> String {
    if let change = listChange(from: previous) { return String(change.prefix(540)) }
    let old = Set(previous.targets.map(\.description))
    let appeared = targets.map(\.description).filter { !old.contains($0) }
    if !appeared.isEmpty {
      return "New on screen: " + String(appeared.prefix(6).joined(separator: ", ").prefix(420))
    }
    if app != previous.app || title != previous.title {
      return
        "Current window: \(String(title.prefix(160)).debugDescription) in \(app.debugDescription)."
    }
    return "The set of visible controls changed."
  }
}

extension AgentScreen {
  var listContext: String {
    let rows = listItems
    guard (2...24).contains(rows.count) else { return "" }
    let current = rows.filter { $0.selected == true }.map(\.label)
    return """

      List from top to bottom: \(rows.map(\.label).joined(separator: " → ").prefix(450))
      Current selection: \(current.isEmpty ? "none" : current.joined(separator:", "))
      Activating a row only selects it. A command acts on the selected row. Predict how the list will look after your action, keeping all unrelated entries unchanged.
      """
  }
}

/// Actions repeated for different records can have nearly identical names.
/// Ask the user to choose unless the name, selection, or an independently
/// assessed criterion in the request specifies which records they mean.
struct RecordSelection: Sendable {
  let commands: [String]
  let candidate: String
  let question: String
  let matches: [[String]]
  let captions: [String]
  let complete: Bool

  /// Match user-supplied attributes to the visible records. The model
  /// classifies quantity, while screen data cannot decide the scope of a task.
  func commands(for quantity: String) -> [String]? {
    guard complete else { return nil }
    let groups = Set(matches.filter { $0.count >= 2 })
    switch quantity {
    case "one":
      guard Set(matches).count == 1, let items = matches.first, items == [candidate] else {
        return nil
      }
      return items
    case "all" where matches.isEmpty: return commands
    case "all", "matching":
      guard groups.count == 1, let items = groups.first, items.contains(candidate) else {
        return nil
      }
      return items
    default: return nil
    }
  }
}

struct RecordBatch: Sendable {
  let app: String
  let window: WindowContext.WindowIdentity?
  let requested: [String]
  let captions: [String: String]
  init?(on screen: AgentScreen, selection: RecordSelection, requested: [String]) {
    guard selection.complete, Set(selection.commands).count == selection.commands.count,
      selection.captions.count == selection.commands.count,
      requested.count >= 2, requested.allSatisfy(selection.commands.contains)
    else { return nil }
    app = screen.app
    window = screen.window
    self.requested = requested
    captions = Dictionary(uniqueKeysWithValues: zip(selection.commands, selection.captions))
    guard applies(to: screen) else { return nil }
  }
  var delivered = Set<String>()

  var remaining: [String] { requested.filter { !delivered.contains($0) } }
  func applies(to screen: AgentScreen) -> Bool {
    app == screen.app && window == screen.window && screen.canControl && !screen.partial
      && remaining.allSatisfy { label in
        guard let target = screen.target(label),
          target.canPress && !target.editable && target.role == "Button",
          let caption = captions[label]
        else { return false }
        return screen.targets.filter { !$0.canPress && !$0.editable && $0.label == caption }.count
          == 1
      }
  }
}

extension AgentRequest {
  func recordSelection(_ step: AgentDecision) -> RecordSelection? {
    guard step.action == .press, !editingDraft, sourceValue == nil,
      let target = screen.target(step.value),
      !target.editable, target.selected == nil, target.role == "Button",
      !goal.localizedCaseInsensitiveContains(target.label),
      memory.recent.last?.focus?.resolve(on: screen) != target
    else { return nil }
    let parts = target.label.split(maxSplits: 1, whereSeparator: \.isWhitespace)
    guard parts.count == 2, parts[0].count >= 2 else { return nil }
    let prefix = parts[0].lowercased() + " "
    let captions = screen.targets.filter { !$0.canPress && !$0.editable }.map(\.label)
    var rows = [String]()
    var names = [String]()
    var commands = [String]()
    var unambiguous = true
    for button in screen.targets
    where button.canPress && !button.editable && button.role == target.role
      && button.label.lowercased().hasPrefix(prefix)
    {
      let name = String(button.label.dropFirst(prefix.count))
      let matching = captions.filter { $0.localizedCaseInsensitiveContains(name) }
      guard name.count > 1, let row = matching.first else { continue }
      if matching.count != 1 || row.utf8.count > 240 || button.label.utf8.count > 160 {
        unambiguous = false
      }
      names.append(name)
      commands.append(button.label)
      rows.append(row)
    }
    let name = String(parts[1])
    guard Set(names).count > 1, let index = names.firstIndex(of: name),
      !goal.localizedCaseInsensitiveContains(name),
      !screen.targets.contains(where: {
        $0.selected == true && $0.label.localizedCaseInsensitiveContains(name)
      })
    else { return nil }
    let choices = names.prefix(5).map { "“" + $0 + "”" }.joined(separator: ", ")
    let question = "Which item do you mean? " + choices
    let metadata = zip(rows, names).map { AgentTarget.terms($0).subtracting(AgentTarget.terms($1)) }
    let matches = AgentTarget.terms(goal).compactMap { property -> [String]? in
      let indices = metadata.indices.filter { metadata[$0].contains(property) }
      guard !indices.isEmpty, indices.count < rows.count else { return nil }
      return indices.map { commands[$0] }
    }
    return RecordSelection(
      commands: commands, candidate: commands[index], question: question, matches: matches,
      captions: rows,
      complete: unambiguous && !screen.partial && Set(names).count == names.count
        && names.count <= 12)
  }
}

extension AgentRequest {
  /// A changed description can help verify a setting. The selection itself
  /// may merely reveal a group with more work to do.
  var hasUpdatedReadout: Bool {
    screen.targets.contains {
      !$0.canPress && !$0.editable && $0.role == "StaticText"
        && !$0.label.isEmpty && evidence.contains($0.label)
    }
  }

  // A related command can appear once an item opens. Let the planner
  // inspect it instead of finishing from a partial list of readouts.
  var unusedCommands: [AgentTarget] {
    guard !history.isEmpty else { return [] }
    return revealed.filter { item in
      guard item.canPress, !item.editable, item.selected == nil,
        !settled.contains(item.label), item.label.count >= 3,
        goal.localizedCaseInsensitiveContains(item.label),
        AgentTarget.terms(item.label).isSubset(of: AgentTarget.terms(goal)),
        screen.target(item.label) == item
      else { return false }
      return !activated.contains(item.label)
    }
  }
}

extension AgentScreen {
  // Compact state for the local model's completion check. Do not include
  // editor values or the list of commands it could issue next.
  var visibleFacts: String {
    let items = targets.filter {
      !$0.editable
        && (!$0.canPress || $0.role == "Row" || $0.role == "ListItem" || $0.selected == true)
    }
    guard !items.isEmpty else { return "" }
    return String(([title] + items.map(\.label)).joined(separator: " | ").prefix(780))
  }
}

/// A partial name shared by several controls is not a choice. Compare only
/// whole words from the user's message. Two labels sharing just the verb of
/// a command lose the tie if a more specific sibling is named.
extension AgentRequest {
  func overlappingNames(_ step: AgentDecision, request: String) -> [String]? {
    guard !editingDraft, sourceValue == nil, batch == nil else { return nil }
    let target: AgentTarget?
    switch step.action {
    case .press: target = screen.target(step.value)
    case .click:
      guard let p = try? step.normalizedPoints().first else { return nil }
      let point = CGPoint(
        x: screen.frame.minX + p.x * screen.frame.width,
        y: screen.frame.minY + p.y * screen.frame.height)
      target = screen.targets.first { $0.canPress && $0.frame.contains(point) }
    default: return nil
    }
    guard let target, target.canPress, !target.editable,
      memory.recent.last?.focus?.resolve(on: screen) != target
    else { return nil }
    let words = AgentTarget.terms(request)
    let label = AgentTarget.terms(target.label)
    let overlap = words.intersection(label)
    guard !overlap.isEmpty else { return nil }
    if overlap == label && screen.target(target.label) == target { return nil }
    var tied = [String]()
    for peer in screen.targets where peer.canPress && !peer.editable && peer.role == target.role {
      let terms = AgentTarget.terms(peer.label)
      let matched = words.intersection(terms)
      if matched.isStrictSuperset(of: overlap) { return nil }
      if matched == overlap {
        // Different verbs on the same object are actions, not namesakes.
        // Compare action buttons within one family of commands.
        if target.role == "Button", let command = target.label.split(separator: " ").first,
          peer.label.split(separator: " ").first?.lowercased() != command.lowercased()
        {
          continue
        }
        tied.append(peer.label)
      }
    }
    return tied.count > 1 ? tied : nil
  }
}

extension AgentScreen {
  /// Remember only names that can be safely displayed and resolved again.
  /// The reply must distinguish a single original option without guessing.
  func nameQuestion(_ labels: [String]) -> String? {
    guard !partial, (2...6).contains(labels.count),
      labels.allSatisfy({ label in
        label.utf8.count <= 120 && WindowContext.clean(label) == label
          && !label.unicodeScalars.contains(where: { $0.properties.isBidiControl })
          && target(label)?.label == label
      })
    else { return nil }
    return "Which item do you mean? " + labels.map(\.debugDescription).joined(separator: ", ")
  }

  func clarifiedChoice(_ labels: [String], reply: String) -> AgentTarget? {
    guard nameQuestion(labels) != nil else { return nil }
    let words = AgentTarget.terms(reply)
    let matches = labels.map { AgentTarget.terms($0).intersection(words) }
    // A standalone name can identify an option. A reply containing
    // additional instructions (including negation) requires a fresh request.
    let winners = labels.indices.filter { matches[$0] == words }
    guard winners.count == 1, let index = winners.first, let result = target(labels[index]),
      result.canPress, !result.editable
    else { return nil }
    return result
  }
}
