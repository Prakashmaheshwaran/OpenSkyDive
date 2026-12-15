// Adapted from FreefallCore/Commands.swift, Keys.swift and freefall/brain/prompt.py.
// Copyright (c) 2026 Freefall contributors. MIT, see Resources/Freefall-LICENSE.txt.
import Foundation

/// The planner writes Freefall command lines. Accept a single complete command
/// for the current observation. Never buffer a second operation for later use.
/// Unsupported holds, extra arguments, prose and broken strings fail closed.
enum FreefallCommands {
  enum Proposal: Equatable {
    case action(AgentDecision)
    case inspect(CGRect)
  }

  static func instructions(_ input: AgentRequest, canInspect: Bool) -> String {
    var lines = input.behaviorRules
    lines.append(
      """
      You are OpenSkyDive. Operate macOS by emitting a short command line. Reply with ONE command only, no prose, no numbering, no Markdown or code fences. You will get a fresh observation after the action. End the turn after issuing one command. Strings in quotes use JSON escaping.
      Use activate with the matching control number whenever possible. If the user asks for an action, do not point or give instructions. A follow-up may ask you to activate the exact control you just highlighted. When image coordinates are needed, use an integer 0-1000 grid over this image, origin top left. Click the center of targets. Never guess coordinates. A new dialog or a selection is not proof a task finished. Never send, delete, buy, post or submit anything without a clear request.
      Available commands:
      """)
    for action in input.actions {
      if input.wantsAction, input.actions.contains(.press), !input.entering,
        action == .keys || (action == .shortcut && input.intent?.interaction == .navigation)
      {
        continue
      }
      let syntax: String =
        switch action {
        case .open: #"open "name"           (launch or focus an installed app)"#
        case .press: "activate #N           (press numbered control or focus field)"
        case .type: #"type "text"           (insert in focused editor, \n for newline)"#
        case .keys: #"keys "symbols"        (whole printable keyboard sequence)"#
        case .shortcut: "press KEY             (one of \(input.shortcuts.joined(separator: ", ")))"
        case .scroll: "scroll up | scroll down"
        case .point: "point #N              (highlight numbered control)"
        case .mark: "move X Y              (highlight a spot on the image)"
        case .click: "click X Y"
        case .drag: "drag X1 Y1 X2 Y2"
        case .wait: "wait 450              (only while loading)"
        case .answer: #"say "reply"           (answer using the evidence)"#
        case .ask: #"ask "question"        (ask for clarification when unsure)"#
        case .done: #"done "summary"        (only after observing the requested outcome)"#
        }
      lines.append(syntax)
    }
    if input.canEnterSymbols {
      lines.append(
        "For direct symbolic input, use keys with the entire expression as printable punctuation and digits. Preserve the operands. No words or key names inside keys. If the window has a separate execution button, activate its number in the next turn."
      )
    } else if input.actionsTaken.last == .keys {
      lines.append(
        "The sequence is already entered. If the goal requires a result, activate the appropriate execution control. If the result is visible, report it with done."
      )
    }
    if input.wantsAction, input.history.isEmpty, let focus = input.memory.recent.last?.focus,
      let item = focus.resolve(on: input.screen),
      let index = input.screen.targets.firstIndex(of: item)
    {
      lines.append(
        "If asked to do what you just showed, activate #\(index + 1), the control highlighted on your previous turn. Otherwise ignore it."
      )
    }
    if canInspect { lines.append("inspect X Y W H       (magnify a small region once)") }
    return lines.joined(separator: "\n")
  }

  static func parse(_ raw: String, input: AgentRequest, region: CGRect? = nil) throws -> Proposal {
    let line = raw.trimmingCharacters(in: .whitespaces)
    let invalid = InvalidProposal("Reply with exactly one available command and its arguments.")
    guard line.utf8.count <= 12_288, !line.contains(where: \.isNewline),
      let end = line.firstIndex(where: \.isWhitespace)
    else { throw invalid }
    let verb = line[..<end].lowercased()
    let rest = String(line[end...]).trimmingCharacters(in: .whitespaces)
    let tokens = rest.split(whereSeparator: \.isWhitespace)
    func argument() throws -> String {
      guard let value = try? JSONDecoder().decode(String.self, from: Data(rest.utf8)) else {
        throw invalid
      }
      return value
    }
    func nums(_ n: Int) throws -> [Int] {
      let numbers = tokens.compactMap { Int($0) }
      guard tokens.count == n, numbers.count == n, numbers.allSatisfy({ (0...1000).contains($0) })
      else { throw invalid }
      return numbers
    }
    func coordinates(_ count: Int) throws -> String {
      let values = try nums(count)
      let view = region ?? CGRect(x: 0, y: 0, width: 1000, height: 1000)
      return values.enumerated().map { i, value in
        let scaled = CGFloat(value) / 1000
        let global =
          i.isMultiple(of: 2) ? view.minX + scaled * view.width : view.minY + scaled * view.height
        return String(Int(global.rounded()))
      }.joined(separator: ",")
    }
    let decision: AgentDecision
    switch verb {
    case "activate", "point":
      guard rest.wholeMatch(of: /#[1-9][0-9]{0,2}/) != nil else { throw invalid }
      decision = AgentDecision(verb == "activate" ? .press : .point, rest)
    case "open": decision = try AgentDecision(.open, argument())
    case "type": decision = try AgentDecision(.type, argument())
    case "keys":
      let text = try argument()
      try DirectInput.validateKeys(text)
      decision = AgentDecision(.keys, text)
    case "press":
      let aliases = ["cmd": "command", "enter": "return", "ret": "return", "esc": "escape"]
      let combo = rest.lowercased().components(separatedBy: "+").map { aliases[$0] ?? $0 }
      decision = AgentDecision(.shortcut, combo.joined(separator: "+"))
    case "scroll": decision = AgentDecision(.scroll, rest.lowercased())
    case "move": decision = try AgentDecision(.mark, coordinates(2))
    case "click": decision = try AgentDecision(.click, coordinates(2))
    case "drag": decision = try AgentDecision(.drag, coordinates(4))
    case "inspect":
      let v = try nums(4)
      guard input.screen.image != nil, region == nil, v[2] >= 30, v[3] >= 30,
        v[0] + v[2] <= 1000, v[1] + v[3] <= 1000
      else { throw invalid }
      return .inspect(CGRect(x: v[0], y: v[1], width: v[2], height: v[3]))
    case "wait" where rest == "450": decision = AgentDecision(.wait)
    case "say": decision = try AgentDecision(.answer, argument())
    case "ask": decision = try AgentDecision(.ask, argument())
    case "done": decision = try AgentDecision(.done, argument())
    default: throw invalid
    }
    try decision.validate(for: input)
    return .action(decision)
  }

  /// Adapted from Freefall's LineParser. A stream ending mid-command must
  /// never publish a partial key sequence, text edit or coordinate.
  struct LineParser {
    private(set) var buffer = ""
    mutating func feed(_ chunk: String) throws -> String? {
      guard buffer.utf8.count + chunk.utf8.count <= 12_288 else {
        throw Failure("The model returned too much text for one step.")
      }
      buffer += chunk
      while let separator = buffer.firstIndex(where: \.isNewline) {
        let line = String(buffer[..<separator])
        buffer = String(buffer[buffer.index(after: separator)...])
        if !line.trimmingCharacters(in: .whitespaces).isEmpty { return line }
      }
      return nil
    }

    mutating func flush() throws -> String {
      let line = buffer.trimmingCharacters(in: .whitespaces)
      buffer = ""
      guard !line.isEmpty else {
        throw Failure("The model returned no command. Check the selected model.")
      }
      return line
    }
  }
}
