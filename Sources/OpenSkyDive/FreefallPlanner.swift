import CoreGraphics
// Swift port of Freefall's providers/openai_compatible.py, openrouter.py,
// providers/_http.py and single-step planning loop. © 2026 Freefall contributors.
// MIT, see Resources/Freefall-LICENSE.txt.
import Foundation

/// Stream directly in the signed app. No helper process has desktop access.
/// The executor reviews and revalidates the first complete proposal. Anything
/// after it is discarded because it would refer to an obsolete observation.
struct FreefallPlanner: AgentPlanning {
  enum Service: Sendable {
    case loopback(port: String)
    case openRouter(apiKey: String)
  }
  let service: Service
  let model: String

  init(_ service: Service, model: String) {
    self.service = service
    self.model = model
  }

  static func valid(port: String) -> Bool {
    guard let value = Int(port), (1024...65535).contains(value) else { return false }
    return String(value) == port
  }

  static func valid(model: String, local: Bool) -> Bool {
    guard model.utf8.count <= 128,
      model.wholeMatch(of: /[A-Za-z0-9_-][A-Za-z0-9_.:-]*(?:\/[A-Za-z0-9_-][A-Za-z0-9_.:-]*)*/)
        != nil
    else { return false }
    return !local
      || !model.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).contains(
        "cloud")
  }

  static func valid(key: String) -> Bool {
    !key.isEmpty && key.utf8.count <= 1024 && key.utf8.allSatisfy { (33...126).contains($0) }
  }

  // Intent checks run locally, including before the first sharing review.
  func interpret(_ goal: String) async throws -> AgentIntent? {
    guard OnDeviceModel.available, let intent = try? await OnDeviceModel().interpret(goal)
    else { return nil }
    return AgentIntent(mode: intent.mode, app: intent.app, interaction: intent.interaction)
  }

  func textCheck(_ question: TextCheck, goal: String) async throws -> String? {
    try await OnDeviceModel().textCheck(question, goal: goal)
  }

  func endsWithEntry(_ goal: String) async throws -> Bool {
    guard OnDeviceModel.available else { return true }
    return (try? await OnDeviceModel().endsWithEntry(goal)) ?? true
  }

  func request(for input: AgentRequest, region: CGRect? = nil) throws -> URLRequest {
    let endpoint: URL
    var key: String?
    switch service {
    case .loopback(let port):
      guard Self.valid(port: port), Self.valid(model: model, local: true),
        let url = URL(string: "http://127.0.0.1:\(port)/v1/chat/completions")
      else { throw Failure("Check the local model ID and port in Settings.") }
      endpoint = url
    case .openRouter(let token):
      guard Self.valid(key: token), Self.valid(model: model, local: false)
      else { throw Failure("Check the OpenRouter model ID and key in Settings.") }
      endpoint = URL(string: "https://openrouter.ai/api/v1/chat/completions")!
      key = token
    }
    let instructions = FreefallCommands.instructions(
      input, canInspect: input.screen.image != nil && region == nil)
    var prompt = input.prompt(includeTimeline: false)
    var image = input.screen.image
    if let region {
      guard let original = image, !region.isEmpty,
        CGRect(x: 0, y: 0, width: 1000, height: 1000).contains(region)
      else {
        throw InvalidProposal("Inspect a region entirely inside the current window.")
      }
      let area = region.applying(
        .init(scaleX: CGFloat(original.width) / 1000, y: CGFloat(original.height) / 1000)
      ).integral
      guard let cropped = original.cropping(to: area) else {
        throw Failure("Couldn’t magnify this part of the window.")
      }
      image = cropped
      prompt +=
        "\nThe attached image is a close-up of the requested region. Use 0–1000 coordinates relative to this crop. Numbered controls still refer to the entire original window."
    }
    var user: [String: Any] = ["role": "user", "content": prompt]
    if let image {
      let dataURL = "data:image/png;base64," + (try RemoteModel.png(image))
      let parts: [[String: Any]] = [
        ["type": "image_url", "image_url": ["url": dataURL]], ["type": "text", "text": prompt],
      ]
      user["content"] = parts
    }
    var request = URLRequest(
      url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
    request.httpMethod = "POST"
    request.httpShouldHandleCookies = false
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
    request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
    let messages: [[String: Any]] = [["role": "system", "content": instructions], user]
    var body: [String: Any] = [
      "model": model, "messages": messages, "stream": true, "max_tokens": 1024, "temperature": 0.0,
    ]
    if let key {
      request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
      request.setValue("OpenSkyDive", forHTTPHeaderField: "X-Title")
      body["reasoning"] = ["enabled": false]
    } else if case .loopback("11434") = service {
      body["reasoning_effort"] = "none"
    }
    request.httpBody = try JSONSerialization.data(
      withJSONObject: body, options: [.sortedKeys, .withoutEscapingSlashes])
    return request
  }

  /// Read Chat Completions server-sent events. Ignore role/usage events and
  /// private reasoning deltas. Stop before parsing a refused or truncated turn.
  struct Stream {
    private var commands = FreefallCommands.LineParser()
    private var event = Data()
    private var received = 0

    mutating func consume(_ byte: UInt8) throws -> String? {
      received += 1
      guard received <= 1024 * 1024, event.count < 64 * 1024 else {
        throw Failure("The model stream was too large.")
      }
      if byte == 13 { return nil }
      if byte != 10 {
        event.append(byte)
        return nil
      }
      defer { event.removeAll(keepingCapacity: true) }
      guard !event.isEmpty else { return nil }
      guard let line = String(data: event, encoding: .utf8) else {
        throw Failure("Invalid text in the model stream.")
      }
      if line.hasPrefix(":") || line.hasPrefix("id:") || line.hasPrefix("event:") { return nil }
      guard line.hasPrefix("data:") else {
        throw Failure("Expected a streaming Chat Completions response.")
      }
      let data = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
      if data == "[DONE]" { return try commands.flush() }
      guard let obj = (try? JSONSerialization.jsonObject(with: Data(data.utf8))) as? [String: Any],
        obj["error"] == nil, let choices = obj["choices"] as? [[String: Any]], choices.count <= 1
      else { throw Failure("The server could not complete the requested step.") }
      guard let choice = choices.first else { return nil }
      func optionalString(_ value: Any?) throws -> String? {
        guard let value, !(value is NSNull) else { return nil }
        guard let text = value as? String else {
          throw Failure("Invalid field in the model stream.")
        }
        return text
      }
      if let raw = choice["index"] {
        guard let index = raw as? NSNumber, CFGetTypeID(index) != CFBooleanGetTypeID(), index == 0
        else {
          throw Failure("Unexpected choice in the model stream.")
        }
      }
      let finish = try optionalString(choice["finish_reason"])
      let delta = choice["delta"] as? [String: Any]
      guard finish == nil || finish == "stop",
        delta != nil || (finish == "stop" && choice["delta"] == nil),
        (try optionalString(delta?["refusal"]) ?? "").isEmpty, delta?["tool_calls"] == nil,
        delta?["function_call"] == nil
      else { throw Failure("The model stopped without a complete command.") }
      if let text = try optionalString(delta?["content"]), let line = try commands.feed(text) {
        return line
      }
      return finish == "stop" ? try commands.flush() : nil
    }
  }

  func configuration() -> URLSessionConfiguration {
    let config = URLSessionConfiguration.ephemeral
    config.httpCookieAcceptPolicy = .never
    config.requestCachePolicy = .reloadIgnoringLocalCacheData
    config.urlCache = nil
    config.httpCookieStorage = nil
    config.urlCredentialStorage = nil
    config.httpShouldSetCookies = false
    config.timeoutIntervalForResource = 90
    if case .loopback = service { config.connectionProxyDictionary = [:] }
    return config
  }

  private func stream(_ request: URLRequest) async throws -> String {
    let session = URLSession(
      configuration: configuration(), delegate: RemoteModel.NoRedirects(), delegateQueue: nil)
    defer { session.invalidateAndCancel() }
    do {
      try Task.checkCancellation()
      let (bytes, response) = try await session.bytes(for: request)
      guard let http = response as? HTTPURLResponse, response.url == request.url,
        http.statusCode == 200
      else {
        throw Failure(
          "The provider rejected the request. Check the model, available features and credentials.")
      }
      var parser = Stream()
      for try await byte in bytes {
        try Task.checkCancellation()
        if let line = try parser.consume(byte) { return line }
      }
      throw Failure("The connection closed before the command was complete.")
    } catch {
      try Task.checkCancellation()
      if let failure = error as? Failure { throw failure }
      throw Failure("Couldn’t reach the model. Check the server in Settings.")
    }
  }

  func next(_ input: AgentRequest) async throws -> AgentDecision {
    #if canImport(FoundationModels)
      // Use the same local input verifier in front of every streaming provider.
      // Never deliver a partial expression a token at a time.
      if #available(macOS 26.0, *), OnDeviceModel.available, input.entering,
        let sequence = try await OnDeviceModel().keyboard(
          input, labels: input.screen.targets.filter(\.canPress).map(\.label))
      {
        try sequence.validate(for: input)
        return sequence
      }
    #endif
    var region: CGRect?
    for _ in 0..<2 {
      try Task.checkCancellation()
      let line = try await stream(request(for: input, region: region))
      try Task.checkCancellation()
      // CGImage.cropping uses whole pixels. Map the actual crop back to
      // the window, including any fraction added at either edge.
      var mapping = region
      if let image = input.screen.image, let region {
        let scale = CGAffineTransform(
          scaleX: CGFloat(image.width) / 1000, y: CGFloat(image.height) / 1000)
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        mapping = region.applying(scale).integral.intersection(bounds).applying(scale.inverted())
      }
      switch try FreefallCommands.parse(line, input: input, region: mapping) {
      case .action(let decision): return decision
      case .inspect(let frame): region = frame
      }
    }
    throw InvalidProposal("Choose an action from this view.")
  }
}
