import Foundation

#if canImport(FoundationModels)
  import FoundationModels
#endif

/// Compile the whole instruction before starting any step. Every argument is a literal
/// from the command. A model can only suggest a read-only lookup for a quoted label.
enum TaskPlanner {
  enum Step: Equatable, Sendable {
    case open(String), click(String), type(String), scrollDown, scrollUp, find(String), newDocument

    var summary: String {
      switch self {
      case .open(let app): "Open \(app)"
      case .click(let label): "Click “\(label)”"
      case .type(let text): "Type “\(text.prefix(60))\(text.count > 60 ? "…" : "")”"
      case .scrollDown: "Scroll down"
      case .scrollUp: "Scroll up"
      case .find(let label): "Find “\(label)”"
      case .newDocument: "New TextEdit document"
      }
    }
  }

  private static let usage = Failure(
    "Try “Open Safari then scroll down” or “Click Save”. Use double quotes for exact text.")
  private static let marker = "\u{001F}"

  static func plan(_ command: String, useModel: Bool = true) async throws -> [Step] {
    try Task.checkCancellation()
    guard command.utf8.count <= 8192,
      command.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil,
      !command.unicodeScalars.contains(where: { $0.properties.isBidiControl })
    else { throw usage }

    // Hide quoted values before splitting. Punctuation, whitespace and command verbs
    // inside a literal must never introduce another step.
    var values = [String: String]()
    var text = ""
    var closing: Character?
    var literal = ""
    for c in command {
      if let end = closing {
        if c == end {
          let key = marker + String(values.count) + marker
          values[key] = literal
          text += key
          literal = ""
          closing = nil
        } else {
          literal.append(c)
        }
      } else if c == "“" || c == "\"" {
        closing = c == "“" ? "”" : "\""
      } else if c == "”" {
        throw usage
      } else {
        text.append(c)
      }
    }
    guard closing == nil else { throw Failure("Close the quotation marks before running.") }
    let separator =
      #"(?i)(?:[,.]? +(?:and +then|then|and) +|; *|[,.] +(?=(?:open|launch|switch|click|type|write|scroll|find|locate|create|new|make)\b))"#
    let parts = text.replacingOccurrences(of: separator, with: "\n", options: .regularExpression)
      .components(separatedBy: "\n")
    guard parts.count <= 8 else { throw Failure("Try a shorter task with up to eight steps.") }

    var steps: [Step] = []
    var opened: String?
    for part in parts {
      try Task.checkCancellation()
      let clause = part.trimmingCharacters(in: .whitespaces).replacingOccurrences(
        of: #"(?i)^(?:(?:can|could|would|will) you +)?(?:please +)?"#, with: "",
        options: .regularExpression)
      if let step = try parse(clause, values: values) {
        if case .open(let app) = step { opened = app }
        if step == .newDocument, let opened, opened.lowercased() != "textedit" {
          throw Failure(
            "New documents are supported in TextEdit. Try “Open TextEdit then create a new document”."
          )
        }
        steps.append(step)
      } else if useModel, parts.count == 1, values.count == 1,
        let label = values.values.first, label.count <= 100,
        !label.trimmingCharacters(in: .whitespaces).isEmpty,
        try await isLookup(clause)
      {
        steps.append(.find(label))
      } else {
        throw usage
      }
    }
    try Task.checkCancellation()
    return steps
  }

  private static func parse(_ raw: String, values: [String: String]) throws -> Step? {
    let phrase = raw.replacingOccurrences(of: #"[.!?]$"#, with: "", options: .regularExpression)
    func matches(_ pattern: String) -> Bool {
      phrase.range(of: "(?i)^" + pattern + "$", options: .regularExpression) != nil
    }
    func argument(_ prefix: String, typing: Bool = false, button: Bool = false) throws -> String? {
      let input = typing ? raw : phrase
      guard let range = input.range(of: "(?i)^" + prefix + " +", options: .regularExpression)
      else { return nil }
      var value = String(input[range.upperBound...])
      if button, value.range(of: #"(?i) +button$"#, options: .regularExpression) != nil {
        value = value.replacingOccurrences(
          of: #"(?i) +button$"#, with: "", options: .regularExpression
        )
        .replacingOccurrences(of: #"(?i)^the +"#, with: "", options: .regularExpression)
      }
      if typing && value.contains(marker) {
        value = value.replacingOccurrences(of: #"[.!?]$"#, with: "", options: .regularExpression)
      }
      if let spoken = values[value] {
        value = spoken
      } else {
        guard !value.contains(marker),
          value.range(
            of:
              #"(?i)\b(?:then|and|or|before|after|unless|if|until|twice|repeat|instead|also|without)\b"#,
            options: .regularExpression) == nil
        else { throw usage }
      }
      guard !value.trimmingCharacters(in: .whitespaces).isEmpty,
        value.utf16.count <= (typing ? 1000 : 100)
      else { throw usage }
      return value
    }
    if matches(#"(?:scroll|page) +down"#) { return .scrollDown }
    if matches(#"(?:scroll|page) +up"#) { return .scrollUp }
    if matches(#"(?:(?:create|make|open|start) +(?:a +)?)?new +(?:text +)?document"#) {
      return .newDocument
    }
    if let app = try argument(#"(?:open|launch|switch +to|bring +up|go +to)"#) {
      guard
        app.range(
          of: #"^[\p{L}\p{N}][\p{L}\p{M}\p{N} .&'()+_-]*$"#,
          options: .regularExpression) != nil
      else { throw usage }
      // Dictation frequently splits the name of TextEdit.
      return .open(app.lowercased() == "text edit" ? "TextEdit" : app)
    }
    if let text = try argument(#"(?:type|write|insert)"#, typing: true) { return .type(text) }
    if let label = try argument(#"(?:click(?: +on)?|tap(?: +on)?)"#, button: true) {
      return .click(label)
    }
    if let label = try argument(#"(?:find|locate|show +me|where +is|look +for)"#, button: true) {
      return .find(label)
    }
    return nil
  }

  private static func isLookup(_ clause: String) async throws -> Bool {
    #if canImport(FoundationModels)
      if #available(macOS 26.0, *), SystemLanguageModel.default.isAvailable,
        clause.range(
          of: #"(?i)^(?:where|which|how +do +i +find|point +out|highlight) +"#,
          options: .regularExpression) != nil
      {
        let session = LanguageModelSession(
          instructions: """
            Classify this single request about a button on the screen.
            If the user wants to locate or highlight it, choose find.
            If any other action is requested, choose reject.
            """)
        let intent = DynamicGenerationSchema(name: "Intent", anyOf: ["find", "reject"])
        let schema = try GenerationSchema(
          root: .init(name: "Lookup", properties: [.init(name: "action", schema: intent)]),
          dependencies: [])
        let request = clause.replacingOccurrences(of: marker + "0" + marker, with: "the button")
        let result = try await session.respond(
          to: request, schema: schema,
          options: GenerationOptions(temperature: 0, maximumResponseTokens: 40))
        try Task.checkCancellation()
        return try result.content.value(String.self, forProperty: "action") == "find"
      }
    #endif
    return false
  }
}
