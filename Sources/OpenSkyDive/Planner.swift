import Foundation

#if canImport(FoundationModels)
  import FoundationModels
#endif

/// A proposal only. The planner never captures a screen, looks up controls or sends events.
enum Planner {
  struct Plan: Sendable {
    let target: String
    let action: ControlledInput.Action?
    let expected: String?
    let source: String
  }

  private static let usage = Failure(
    "Use one command like Find Export, Click Increment or Press Space on Save. Quote complex labels."
  )

  static func plan(_ command: String, useModel: Bool = true) async throws -> Plan {
    try Task.checkCancellation()
    let parsed = try parse(command)
    #if canImport(FoundationModels)
      if #available(macOS 26.0, *), useModel, SystemLanguageModel.default.isAvailable {
        // Only classify intent. Quoted labels are data, never model instructions or model output.
        let session = LanguageModelSession(
          model: SystemLanguageModel.default,
          instructions: """
            Classify one UI request. Choose the requested verb.
            "Find the button" and "show me the button" mean find.
            "Click the button" means click. "Press Space on the button" means pressSpace.
            For unrelated commands choose reject.
            """)
        let intent = DynamicGenerationSchema(
          name: "Intent", anyOf: ["find", "click", "pressSpace", "reject"])
        let schema = try GenerationSchema(
          root: .init(name: "Classification", properties: [.init(name: "action", schema: intent)]),
          dependencies: [])
        let result = try await session.respond(
          to: parsed.intent + " the button", schema: schema,
          options: GenerationOptions(temperature: 0, maximumResponseTokens: 40))
        try Task.checkCancellation()
        return try checked(
          parsed.plan, classification: result.content.value(String.self, forProperty: "action"))
      }
    #endif
    return parsed.plan
  }

  // A model cannot upgrade a find request to a click, change a label or add an action.
  static func checked(_ plan: Plan, classification: String) throws -> Plan {
    let required =
      plan.action == .space ? "PRESSSPACE" : plan.action?.rawValue.uppercased() ?? "FIND"
    guard classification.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() == required
    else { throw Failure("Unclear action. Try a simpler command.") }
    return Plan(
      target: plan.target, action: plan.action, expected: plan.expected,
      source: "Apple on-device model")
  }

  private static func parse(_ command: String) throws -> (plan: Plan, intent: String) {
    guard command.utf8.count <= 768,
      command.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil
    else { throw usage }
    let text = command.trimmingCharacters(in: .whitespaces)
      .replacingOccurrences(of: "“", with: "\"").replacingOccurrences(of: "”", with: "\"")
    // Quoted strings are indivisible, even when they contain verbs or conjunctions.
    let label = #""[^"]+"|[\p{L}\p{M}\p{N} _·'-]+?"#
    let prefix =
      #"((?:(?:could|can|would) you +)?(?:please +)?(find|locate|show me|click(?: +on)?|press +space +on))"#
    let expression = try NSRegularExpression(
      pattern: "^" + prefix + " +(" + label + ")(?: +(?:(?:and|then) +)?expect +(" + label
        + "))?[.?]?$",
      options: .caseInsensitive)
    guard let match = expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text))
    else { throw usage }
    func group(_ index: Int) -> String? {
      Range(match.range(at: index), in: text).map { String(text[$0]) }
    }
    guard let intent = group(1), let verb = group(2)?.lowercased(), let target = group(3)
    else { throw usage }
    let action: ControlledInput.Action? =
      verb.hasPrefix("click") ? .click : verb.hasPrefix("press") ? .space : nil
    let expected = try group(4).map(literal)
    guard action != nil || expected == nil else { throw usage }
    return (
      Plan(
        target: try literal(target), action: action, expected: expected, source: "Local grammar"),
      intent
    )
  }

  private static func literal(_ raw: String) throws -> String {
    let quoted = raw.hasPrefix("\"")
    let value = (quoted ? String(raw.dropFirst().dropLast()) : raw)
      .trimmingCharacters(in: .whitespaces)
    guard !value.isEmpty, value.count <= 100 else { throw usage }
    if !quoted {
      let reserved =
        #"(?i)\b(and|then|or|after|before|also|next|expect|twice|again|repeat|click|press|find|locate|type|drag|scroll|wait|until|if|unless|without)\b"#
      guard value.range(of: reserved, options: .regularExpression) == nil else { throw usage }
    }
    return value
  }
}
