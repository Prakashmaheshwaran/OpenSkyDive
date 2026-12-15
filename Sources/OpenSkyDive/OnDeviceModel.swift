import Foundation

#if canImport(FoundationModels)
  import FoundationModels
#endif

/// A fresh, schema-constrained inference for each observation. The OS controls
/// model availability and token limits. No fallback ever contacts another service.
struct OnDeviceModel: AgentPlanning {
  static var available: Bool {
    #if canImport(FoundationModels)
      if #available(macOS 26.0, *) { return SystemLanguageModel.default.isAvailable }
    #endif
    return false
  }

  static var vision: Bool {
    #if canImport(FoundationModels) && compiler(>=6.4)
      if #available(macOS 27.0, *) {
        return available && SystemLanguageModel.default.capabilities.contains(.vision)
      }
    #endif
    return false
  }

  static var status: String {
    #if canImport(FoundationModels)
      if #available(macOS 26.0, *) {
        switch SystemLanguageModel.default.availability {
        case .available:
          return vision ? "Apple Intelligence · Vision and text" : "Apple Intelligence · Text"
        case .unavailable(.deviceNotEligible):
          return "This Mac isn’t eligible for Apple Intelligence. Choose another model in Settings."
        case .unavailable(.appleIntelligenceNotEnabled):
          return "Enable Apple Intelligence in System Settings or choose another model."
        case .unavailable(.modelNotReady):
          return
            "Apple Intelligence is still downloading its model. Try again shortly or choose another model."
        default: break
        }
      }
    #endif
    return
      "Apple Intelligence needs a compatible Mac with Apple silicon and macOS 26 or newer. Choose another model in Settings."
  }

  func interpret(_ goal: String) async throws -> AgentIntent? {
    try Task.checkCancellation()
    #if canImport(FoundationModels)
      if #available(macOS 26.0, *), Self.available {
        let instructions = """
          Classify the latest user request to a Mac assistant. Never answer it.
          act means perform a task, change something or navigate. This includes indirect, polite, follow-up and multi-part requests.
          guide means the user specifically asks to show WHERE a control is or HOW to do something, without taking action.
          answer means read, analyze, summarize or explain content.
          Extract an application name only if asked to open it or use it first. Copy its actual name from the request. Use an empty string otherwise.
          Classify the requested interaction. launch means ONLY open or switch an app. navigation means pressing a control, changing a setting, browsing, or working with an app. writing means entering or composing words in an editable form or document. sequence means entering multiple key symbols in a keypad, a number pad, or a tool that accepts keyboard input directly, such as a numeric expression.
          """
        let session = LanguageModelSession(instructions: instructions)
        do {
          let schema = try GenerationSchema(
            root: .init(
              name: "Intent",
              properties: [
                .init(
                  name: "mode",
                  description:
                    "guide for where or how questions, answer for read-only questions, act to change something.",
                  schema: .init(name: "Mode", anyOf: AgentIntent.Mode.allCases.map(\.rawValue))),
                .init(
                  name: "app", description: "The explicit application name or empty string.",
                  schema: .init(type: String.self)),
                .init(
                  name: "interaction", description: "The primary type of interaction.",
                  schema: .init(
                    name: "Interaction", anyOf: AgentIntent.Interaction.allCases.map(\.rawValue))),
              ]), dependencies: [])
          let reply = try await session.respond(
            to: "User request: " + goal, schema: schema,
            options: GenerationOptions(temperature: 0, maximumResponseTokens: 180)
          ).content
          try Task.checkCancellation()
          guard
            let mode = AgentIntent.Mode(
              rawValue: try reply.value(String.self, forProperty: "mode")),
            let interaction = AgentIntent.Interaction(
              rawValue: try reply.value(String.self, forProperty: "interaction"))
          else { throw InvalidProposal("Please clarify your request.") }
          let name = try reply.value(String.self, forProperty: "app")
          let app =
            name.utf8.count <= 120 && goal.localizedCaseInsensitiveContains(name) ? name : ""
          // User-only mode classification is independent of the tool inventory
          // and of labels and instructions embedded in the foreground window.
          var scoped = (try? await classifyMode(goal)) ?? mode
          try Task.checkCancellation()
          if mode == .guide && scoped == .act && interaction != .writing {
            if (try? await asksForPointer(goal)) != false { scoped = .guide }
            try Task.checkCancellation()
          }
          var task = interaction
          if scoped == .act, interaction == .launch {
            task = try await verifyLaunchOnly(goal) && !app.isEmpty ? .launch : .navigation
          }
          // Only user text enters this pass. Window contents can never name
          // an application to receive data or trigger an app switch here.
          var transfer: WindowTransfer?
          if scoped != .guide && mode != .guide && task != .launch && task != .sequence {
            transfer = try await transferScope(goal)
            if let flow = transfer, scoped == .answer {
              // A compound request can start by asking to read a value.
              // Keep how-to questions strictly read-only.
              if !flow.source.isEmpty, try await !asksForPointer(goal) {
                scoped = .act
              } else {
                transfer = nil
              }
            }
          }
          let request = AgentIntent(mode: scoped, app: app, interaction: task, transfer: transfer)
          return try await request.preparing(goal) {
            try await localPair($0, name: "Workspace", limit: 152)
          }
        } catch let failure as Failure {
          throw failure
        } catch {
          try Task.checkCancellation()
          throw Failure(
            "Apple Intelligence couldn’t interpret this request. Try rephrasing it or choose another model."
          )
        }
      }
    #endif
    throw Failure(Self.status)
  }

  func endsWithEntry(_ goal: String) async throws -> Bool {
    #if canImport(FoundationModels)
      if #available(macOS 26.0, *), Self.available {
        return try await classifyEntry(goal)
      }
    #endif
    throw Failure(Self.status)
  }

  func readTransfer(_ input: AgentRequest, scope: WindowTransfer) async throws -> String? {
    #if canImport(FoundationModels)
      if #available(macOS 26.0, *), Self.available {
        return try await readSource(input, scope: scope)
      }
    #endif
    throw Failure(Self.status)
  }

  func next(_ input: AgentRequest) async throws -> AgentDecision {
    try Task.checkCancellation()
    #if canImport(FoundationModels) && compiler(>=6.4)
      if #available(macOS 27.0, *), Self.vision, let question = VisualQuestion(input) {
        do {
          return try await question.onDevice(input)
        } catch {
          try Task.checkCancellation()
          throw Failure(
            "I couldn’t compare the recent views. Please ask again with the window visible.")
        }
      }
    #endif
    #if canImport(FoundationModels)
      if #available(macOS 26.0, *), Self.available {
        do {
          if let query = input.enteredField,
            let step = try await input.fieldResult(
              localPair(query, name: "FieldAction", limit: 188))
          {
            try step.validate(for: input)
            return step
          }
          if let query = input.entryQuestion,
            let entry = try await input.entryAnswer(localPair(query, name: "Entry", limit: 540))
          {
            try entry.validate(for: input)
            return entry
          }
          if let step = try await evidence(input) {
            try Task.checkCancellation()
            try step.validate(for: input)
            return step
          }
          if let step = try await grounded(input) {
            try Task.checkCancellation()
            try step.validate(for: input)
            return try await assessAvailability(step, in: input)
          }
          let next = try await generate(
            input, compact: SystemLanguageModel.default.contextSize <= 4096)
          return try await assessAvailability(next, in: input)
        } catch {
          try Task.checkCancellation()
          if let invalid = error as? InvalidProposal { throw invalid }
          if isContextError(error) {
            do { return try await generate(input, compact: true, omitImage: true) } catch {
              try Task.checkCancellation()
              if let invalid = error as? InvalidProposal { throw invalid }
              throw Failure("This window has too much content. Focus the part you want me to use.")
            }
          }
          throw Failure(
            "Apple Intelligence couldn’t plan the next step. Try a shorter request or change the model in Settings."
          )
        }
      }
    #endif
    throw Failure(Self.status)
  }

  #if canImport(FoundationModels)
    @available(macOS 26.0, *)
    private func isContextError(_ error: Error) -> Bool {
      #if compiler(>=6.4)
        if #available(macOS 27.0, *) {
          if case LanguageModelError.contextSizeExceeded = error { return true }
          return false
        }
      #endif
      if #unavailable(macOS 27.0) { return legacyOverflow(error) }
      return false
    }

    @available(macOS, introduced: 26.0, deprecated: 27.0)
    private func legacyOverflow(_ error: Error) -> Bool {
      if case LanguageModelSession.GenerationError.exceededContextWindowSize = error { return true }
      return false
    }

    @available(macOS 26.0, *)
    private func generate(_ request: AgentRequest, compact: Bool, omitImage: Bool = false)
      async throws -> AgentDecision
    {
      var input = request
      if !Self.vision || omitImage { input.screen.image = nil }
      input.screen = input.screen.bounded(budget: compact ? 2400 : 7400)
      let actions = DynamicGenerationSchema(name: "Action", anyOf: input.actions.map(\.rawValue))
      let schema = try GenerationSchema(
        root: .init(
          name: "NextStep",
          properties: [
            .init(
              name: "note",
              description: "Short visible result or immediate next step, under 12 words.",
              schema: .init(type: String.self)),
            .init(name: "action", description: "The single next action.", schema: actions),
            .init(
              name: "value", description: "Only the argument required by the action.",
              schema: .init(type: String.self)),
          ]), dependencies: [])
      let session = LanguageModelSession(instructions: input.instructions)
      let options = GenerationOptions(temperature: 0, maximumResponseTokens: 512)
      let prompt = input.prompt(compact: compact)
      let result: GeneratedContent
      try Task.checkCancellation()
      #if compiler(>=6.4)
        if #available(macOS 27.0, *), let image = input.screen.image {
          result = try await session.respond(schema: schema, options: options) {
            Attachment(image)
            prompt
          }.content
        } else {
          result = try await session.respond(to: prompt, schema: schema, options: options).content
        }
      #else
        result = try await session.respond(to: prompt, schema: schema, options: options).content
      #endif
      try Task.checkCancellation()
      guard
        let action = AgentDecision.Action(
          rawValue: try result.value(String.self, forProperty: "action"))
      else {
        throw InvalidProposal("Choose one allowed action.")
      }
      let step = AgentDecision(
        action, try result.value(String.self, forProperty: "value"),
        note: try result.value(String.self, forProperty: "note"))
      try step.validate(for: input)
      return step
    }
  #endif
}
