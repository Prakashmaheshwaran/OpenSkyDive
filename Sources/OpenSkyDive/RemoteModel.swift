import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Each consented observation is a standalone request to one fixed endpoint.
/// No automatic retries, server-side conversation IDs, or provider fallbacks.
struct RemoteModel: AgentPlanning {
  enum Provider: Sendable {
    case ollama(model: String, port: Int = 11434)
    case openAI(apiKey: String)
  }

  private let provider: Provider
  private let runtime: LocalRuntime?
  init(_ provider: Provider, runtime: LocalRuntime? = nil) {
    self.provider = provider
    self.runtime = runtime
  }

  private var endpoint: URL {
    switch provider {
    case .ollama(_, let port): URL(string: "http://127.0.0.1:\(port)/api/chat")!
    case .openAI: URL(string: "https://api.openai.com/v1/responses")!
    }
  }

  final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(
      _ session: URLSession, task: URLSessionTask,
      willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest
    ) async -> URLRequest? { nil }
  }

  func configuration() -> URLSessionConfiguration {
    let config = URLSessionConfiguration.ephemeral
    config.urlCache = nil
    config.requestCachePolicy = .reloadIgnoringLocalCacheData
    config.httpCookieStorage = nil
    config.httpCookieAcceptPolicy = .never
    config.httpShouldSetCookies = false
    config.urlCredentialStorage = nil
    config.timeoutIntervalForResource = 90
    // A system HTTP proxy must never receive loopback prompts or images.
    if case .ollama = provider { config.connectionProxyDictionary = [:] }
    return config
  }

  // Keep the user's read-only intent separate from untrusted page content
  // when the system model is available. Never contact a provider before consent.
  func interpret(_ goal: String) async throws -> AgentIntent? {
    guard OnDeviceModel.available,
      let intent = try? await OnDeviceModel().interpret(goal), intent.mode != .act
    else { return nil }
    return AgentIntent(mode: intent.mode, app: "", interaction: .navigation)
  }

  // A request for text can be ambiguous. Without a local intent decision,
  // finish at the draft. The user can request a submission in another turn.
  func endsWithEntry(_ goal: String) async throws -> Bool {
    guard OnDeviceModel.available else { return true }
    return (try? await OnDeviceModel().endsWithEntry(goal)) ?? true
  }

  func next(_ input: AgentRequest) async throws -> AgentDecision {
    try Task.checkCancellation()
    let request = try request(for: input)
    return try decision(from: await response(request), for: input)
  }

  private func response(_ request: URLRequest) async throws -> Data {
    try Task.checkCancellation()
    let session = URLSession(
      configuration: configuration(), delegate: NoRedirects(), delegateQueue: nil)
    defer { session.invalidateAndCancel() }
    do {
      if let runtime, case .ollama(_, let port) = provider { try await runtime.verify(port: port) }
      try Task.checkCancellation()
      let (bytes, response) = try await session.bytes(for: request)
      try check(response)
      var data = Data()
      for try await byte in bytes {
        guard data.count < 256 * 1024 else { throw Failure("The model response was too large.") }
        data.append(byte)
      }
      try Task.checkCancellation()
      return data
    } catch {
      try Task.checkCancellation()
      if error is InvalidProposal || error is Failure { throw error }
      // A provider error body or transport error may contain prompt text or credentials.
      if runtime != nil {
        throw Self.managedFailure(timeout: (error as? URLError)?.code == .timedOut)
      }
      switch provider {
      case .ollama: throw Failure("Couldn’t reach Ollama. Start Ollama on this Mac and try again.")
      case .openAI: throw Failure("Couldn’t reach OpenAI. Check your connection and try again.")
      }
    }
  }

  func request(for input: AgentRequest, local: LocalQuery? = nil) throws -> URLRequest {
    if case .ollama(_, let port) = provider, !(1024...65535).contains(port) {
      throw Failure("The local model service is unavailable.")
    }
    var request = URLRequest(
      url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
    request.httpMethod = "POST"
    request.httpShouldHandleCookies = false
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
    let schema: [String: Any] = [
      "type": "object", "additionalProperties": false,
      "required": ["note", "action", "value"],
      "properties": [
        "note": [
          "type": "string", "description": "Visible result or immediate next step under 12 words.",
        ],
        "action": ["type": "string", "enum": input.actions.map(\.rawValue)],
        "value": ["type": "string", "description": "Only the argument required by the action."],
      ],
    ]
    let body: [String: Any]
    switch provider {
    case .ollama(let model, _):
      // Ollama accepts cloud selectors even through its localhost API.
      guard model.utf8.count <= 128,
        model.wholeMatch(
          of: /(?:[A-Za-z0-9_-]+\/)?[A-Za-z0-9][A-Za-z0-9_.-]*(?::[A-Za-z0-9][A-Za-z0-9_.-]*)?/)
          != nil,
        !model.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).contains(
          "cloud")
      else {
        throw Failure("Choose a local Ollama model such as qwen3.5:4b. Cloud models are disabled.")
      }
      var user: [String: Any] = [
        "role": "user", "content": local?.prompt ?? input.prompt(includeTimeline: false),
      ]
      if let image = input.screen.image { user["images"] = [try Self.png(image)] }
      // Only the managed, pinned local model uses the dedicated grammar.
      // Keep the generic JSON protocol for user-managed Ollama installations.
      let format = """
        Reply with one JSON object containing three strings. Keep note under 12 words. Set action to one available name and value to its argument.
        Use this exact format: {"action":"press","value":"#1","note":"Select the most relevant control"}. Substitute appropriate values for this task. Do not repeat the action inside value. For any request to locate something, use point. Buttons have numbers. Key sequences use real keyboard symbols without separator spaces.
        """
      // The bundled planner can spend more time comparing evidence for a
      // read-only question. Keep interactive input and custom servers fast.
      // Ollama's separate thinking field is discarded by OllamaReply.
      let reading = local != nil && model == LocalRuntime.model && input.intent?.mode == .answer
      body = [
        "model": model, "stream": false, "think": reading,
        "format": local.map { $0.schema as Any } ?? "json",
        "options": [
          "temperature": 0, "seed": 42, "num_predict": reading ? 2600 : 768, "num_ctx": 8192,
        ],
        "messages": [
          ["role": "system", "content": local?.instructions ?? input.instructions + "\n" + format],
          user,
        ],
      ]
    case .openAI(let apiKey):
      let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !key.isEmpty, key.utf8.allSatisfy({ (33...126).contains($0) }) else {
        throw Failure("Enter an OpenAI API key in Settings.")
      }
      request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
      var parts = [["type": "input_text", "text": input.prompt(includeTimeline: false)]]
      if let image = input.screen.image {
        parts.append([
          "type": "input_image", "detail": "high",
          "image_url": "data:image/png;base64," + (try Self.png(image)),
        ])
      }
      body = [
        "model": "gpt-6.1-terra", "store": false, "stream": false,
        "reasoning": ["effort": "low"], "max_output_tokens": 2048,
        "instructions": input.instructions, "input": [["role": "user", "content": parts]],
        "text": [
          "format": [
            "type": "json_schema", "name": "next_operation",
            "strict": true, "schema": schema,
          ]
        ],
      ]
    }
    request.httpBody = try JSONSerialization.data(
      withJSONObject: body, options: [.sortedKeys, .withoutEscapingSlashes])
    return request
  }

  static func png(_ image: CGImage) throws -> String {
    let bytes = NSMutableData()
    let failure = Failure("Couldn’t prepare the window image. Try again.")
    guard
      let output = CGImageDestinationCreateWithData(
        bytes, UTType.png.identifier as CFString, 1, nil)
    else { throw failure }
    CGImageDestinationAddImage(output, image, nil)
    guard CGImageDestinationFinalize(output) else { throw failure }
    return bytes.base64EncodedString(options: [])
  }

  static func managedFailure(timeout: Bool) -> Failure {
    Failure(
      timeout
        ? "Local Vision took too long to respond. Try a shorter request or close memory-heavy apps."
        : "Lost contact with Local Vision. Retry the request or choose another model in Settings.")
  }

  func check(_ response: URLResponse) throws {
    guard let http = response as? HTTPURLResponse, http.url == endpoint else {
      throw Failure("Unexpected model endpoint. The request was stopped.")
    }
    switch (provider, http.statusCode) {
    case (_, 200): return
    case (_, 300..<400):
      throw Failure("The model tried to redirect the request. Redirects are disabled.")
    case (.openAI, 401), (.openAI, 403):
      throw Failure("Check the OpenAI API key and access to GPT-6.1 Terra.")
    case (.openAI, 429): throw Failure("OpenAI reached a usage or rate limit. Try again later.")
    case (.openAI, _): throw Failure("OpenAI couldn’t complete this request. Try again later.")
    case (.ollama, 404) where runtime != nil:
      throw Failure(
        "Local Vision couldn’t find Qwen. Reopen OpenSkyDive to check the installation.")
    case (.ollama, _) where runtime != nil:
      throw Failure(
        "Local Vision couldn’t complete the request. Close memory-heavy apps and retry, or choose another model."
      )
    case (.ollama, 404): throw Failure("Install the selected model in Ollama on this Mac.")
    case (.ollama, _):
      throw Failure("Check that the local Ollama model supports vision and structured output.")
    }
  }

  private func content(_ data: Data) throws -> String {
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    let text: String
    switch provider {
    case .ollama:
      guard let reply = try? decoder.decode(OllamaReply.self, from: data),
        reply.error == nil, reply.done, reply.doneReason == "stop",
        reply.message.role == "assistant", reply.message.toolCalls?.isEmpty != false
      else {
        throw Failure("Ollama didn’t return a complete answer. Check the model and try again.")
      }
      text = reply.message.content
    case .openAI:
      guard let reply = try? decoder.decode(OpenAIReply.self, from: data),
        reply.status == "completed", reply.error == nil, reply.incompleteDetails == nil
      else { throw Failure("OpenAI didn’t complete the request. Try again.") }
      let messages = reply.output.filter { $0.type != "reasoning" }
      guard messages.count == 1, let message = messages.first, message.type == "message",
        message.role == "assistant", message.status == nil || message.status == "completed",
        let parts = message.content
      else { throw Failure("OpenAI didn’t return a single complete answer.") }
      if parts.contains(where: { $0.type == "refusal" }) {
        throw Failure("OpenAI declined this request.")
      }
      guard parts.count == 1, let part = parts.first, part.type == "output_text",
        let result = part.text
      else { throw Failure("OpenAI returned an unexpected answer format.") }
      text = result
    }
    return text
  }

  func decision(from data: Data, for input: AgentRequest) throws -> AgentDecision {
    let text = try content(data)
    guard let fields = try? JSONDecoder().decode([String: String].self, from: Data(text.utf8)),
      fields.count == 3, let raw = fields["action"],
      let action = AgentDecision.Action(rawValue: raw),
      let value = fields["value"], let note = fields["note"]
    else {
      throw InvalidProposal("Return one JSON object with only note, action and value as strings.")
    }
    let proposal = AgentDecision(action, value, note: note)
    try proposal.validate(for: input)
    return proposal
  }

  private struct Unused: Decodable {}

  private struct OllamaReply: Decodable {
    struct Message: Decodable {
      let role, content: String
      let toolCalls: [Unused]?
    }
    let done: Bool
    let doneReason: String
    let message: Message
    let error: String?
  }

  private struct OpenAIReply: Decodable {
    struct Part: Decodable {
      let type: String
      let text: String?
    }
    struct Item: Decodable {
      let type: String
      let role, status: String?
      let content: [Part]?
    }
    let status: String
    let output: [Item]
    let error, incompleteDetails: Unused?
  }
}

extension RemoteModel {
  func localPair(_ query: LocalQuery, input: AgentRequest) async throws -> (String, String) {
    guard case .ollama = provider else { throw Failure("A local model is required.") }
    try Task.checkCancellation()
    let req = try request(for: input, local: query)
    let text = try content(await response(req))
    return try query.decode(text)
  }
}
