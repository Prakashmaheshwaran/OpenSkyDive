import CoreGraphics
import Foundation
import ImageIO

/// Request construction, in-memory fixtures and the redirect delegate only.
/// None of these checks sends a request or requires a running model.
enum RemoteModelChecks {
  private typealias Object = [String: Any]
  private static let local = RemoteModel(.ollama(model: "qwen3.5:4b"))
  private static let cloud = RemoteModel(.openAI(apiKey: "fixture-only"))

  static func run() async throws {
    guard
      let context = CGContext(
        data: nil, width: 32, height: 18, bitsPerComponent: 8,
        bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
      let image = context.makeImage()
    else { throw Failure("Couldn’t create test image.") }
    var input = AgentRequest(
      goal: "Where is Export?", guidanceOnly: true,
      screen: AgentScreen(app: "Fixture", image: image))
    try checkRequests(input)
    try checkImageHistory()
    try checkResponses(input)
    try checkReadingBudget(input)
    try checkRestrictedArguments()
    try checkLocalSourceQuery()
    checkObservationPolicy()
    try await checkPrivacy(input)
    try await checkManagedErrors(input)
    input.screen.image = nil
    input.guidanceOnly = false
    try checkRequests(input)
  }

  private static func checkImageHistory() throws {
    var bare = AgentRequest(goal: "What changed?", screen: VisualTimelineChecks.window(10))
    bare.scope(to: .init(mode: .answer, app: "", interaction: .navigation))
    var watched = bare
    watched.visualTimeline.observe(VisualTimelineChecks.window(210))
    precondition(VisualQuestion(watched) != nil && VisualQuestion(bare) == nil)
    for planner in [local, cloud] {
      let withHistory = try planner.request(for: watched)
      let withoutHistory = try planner.request(for: bare)
      precondition(withHistory.httpBody != nil && withHistory.httpBody == withoutHistory.httpBody)
    }
    for mode in [AgentIntent.Mode.guide, .act] {
      var command = watched
      command.guidanceOnly = false
      command.scope(to: .init(mode: mode, app: "", interaction: .navigation))
      precondition(!command.visualTimeline.hasSamples)
      command.visualTimeline = watched.visualTimeline
      precondition(VisualQuestion(command) == nil)
    }
    watched.actionsTaken.append(.press)
    precondition(VisualQuestion(watched) == nil)
  }

  private static func checkRestrictedArguments() throws {
    let query = LocalQuery(
      key: "operation", options: ["point", "other"], argument: "source",
      instructions: "Identify an object.", prompt: "Find it.", argumentChoices: ["none", "badge"])
    let properties = query.schema["properties"] as! [String: Object]
    precondition(properties["source"]?["enum"] as? [String] == ["none", "badge"])
    let match = try query.decode(#"{"operation":"point","source":"badge"}"#)
    precondition(match == ("point", "badge"))
    for other in [
      #"{"operation":"click","source":"badge"}"#, #"{"operation":"point","source":"200,100"}"#,
      #"{"operation":"point","source":"badge","destination":"anywhere"}"#,
    ] { precondition((try? query.decode(other)) == nil) }
  }

  private static func checkReadingBudget(_ input: AgentRequest) throws {
    let pinned = RemoteModel(.ollama(model: LocalRuntime.model))
    let query = LocalQuery(
      key: "step", options: ["answer", "ask"], argument: "value",
      instructions: "Read the window.", prompt: input.goal)
    var read = input
    read.scope(to: AgentIntent(mode: .answer, app: "", interaction: .navigation))
    let readOnly = try pinned.request(for: read, local: query)
    let body = try JSONSerialization.jsonObject(with: readOnly.httpBody!) as! Object
    precondition(body["think"] as? Bool == true)
    precondition((body["options"] as? Object)?["num_predict"] as? Int == 2600)
    for regular in [
      try pinned.request(for: read), try pinned.request(for: input, local: query),
      try local.request(for: read, local: query),
    ] {
      let value = try JSONSerialization.jsonObject(with: regular.httpBody!) as! Object
      precondition(value["think"] as? Bool == false)
      precondition((value["options"] as? Object)?["num_predict"] as? Int == 768)
    }
  }

  private static func checkRequests(_ input: AgentRequest) throws {
    let ollama = try local.request(for: input)
    let openAI = try cloud.request(for: input)
    precondition(ollama.url?.absoluteString == "http://127.0.0.1:11434/api/chat")
    precondition(openAI.url?.absoluteString == "https://api.openai.com/v1/responses")
    for request in [ollama, openAI] {
      precondition(request.httpMethod == "POST" && !request.httpShouldHandleCookies)
      precondition(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
      precondition(request.value(forHTTPHeaderField: "Cache-Control") == "no-store")
      precondition(!String(decoding: request.httpBody!, as: UTF8.self).contains("fixture-only"))
    }
    precondition(ollama.value(forHTTPHeaderField: "Authorization") == nil)
    precondition(openAI.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-only")
    let a = try JSONSerialization.jsonObject(with: ollama.httpBody!) as! Object
    let b = try JSONSerialization.jsonObject(with: openAI.httpBody!) as! Object
    precondition(a["model"] as? String == "qwen3.5:4b")
    precondition(a["stream"] as? Bool == false && a["think"] as? Bool == false)
    let options = a["options"] as! Object
    precondition(options["temperature"] as? Int == 0 && options["seed"] as? Int != nil)
    let messages = a["messages"] as! [Object]
    precondition(messages.count == 2 && messages[0]["role"] as? String == "system")
    precondition((messages[0]["content"] as! String).hasPrefix(input.instructions))
    precondition(messages[1]["role"] as? String == "user")
    precondition(messages[1]["content"] as? String == input.prompt())
    precondition(b["model"] as? String == "gpt-6.1-terra")
    precondition(b["store"] as? Bool == false && b["stream"] as? Bool == false)
    precondition(b["previous_response_id"] == nil && b["tools"] == nil)
    precondition((b["reasoning"] as? Object)?["effort"] as? String == "low")
    precondition(b["instructions"] as? String == input.instructions)
    let turns = b["input"] as! [Object]
    precondition(turns.count == 1 && turns[0]["role"] as? String == "user")
    let parts = turns[0]["content"] as! [Object]
    precondition(
      parts[0]["type"] as? String == "input_text" && parts[0]["text"] as? String == input.prompt())
    let format = (b["text"] as! Object)["format"] as! Object
    precondition(format["type"] as? String == "json_schema" && format["strict"] as? Bool == true)
    precondition(a["format"] as? String == "json")
    if let schema = format["schema"] as? Object {
      precondition(schema["additionalProperties"] as? Bool == false)
      precondition(schema["required"] as? [String] == ["note", "action", "value"])
      let properties = schema["properties"] as! [String: Object]
      precondition(
        properties.count == 3 && properties.values.allSatisfy { $0["type"] as? String == "string" })
      precondition(properties["action"]?["enum"] as? [String] == input.actions.map(\.rawValue))
    } else {
      preconditionFailure("Missing schema")
    }
    if let image = input.screen.image {
      let images = messages[1]["images"] as! [String]
      precondition(images.count == 1 && parts.count == 2)
      precondition(parts[1]["type"] as? String == "input_image")
      precondition(parts[1]["image_url"] as? String == "data:image/png;base64," + images[0])
      let bytes = Data(base64Encoded: images[0])!
      let source = CGImageSourceCreateWithData(bytes as CFData, nil)!
      let decoded = CGImageSourceCreateImageAtIndex(source, 0, nil)!
      precondition(decoded.width == image.width && decoded.height == image.height)
    } else {
      precondition(messages[1]["images"] == nil && parts.count == 1)
    }
  }

  private static func checkLocalSourceQuery() throws {
    let goal = "Copy the distance from Trail to Logbook."
    let scope = WindowTransfer(source: "Trail", destination: "Logbook", detail: "", goal: goal)!
    let row = AgentTarget(
      source: .native(0), label: "Distance · 12.5 km", role: "StaticText",
      frame: .zero, canPress: false)
    let screen = AgentScreen(app: "Trail", title: "Elevation · 90 m", targets: [row, row])
    let input = AgentRequest(goal: goal, screen: screen)
    let query = LocalStrategy.sourceQuery(input, scope: scope)
    let request = try local.request(for: input, local: query)
    let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! Object
    let schema = body["format"] as! Object
    let properties = schema["properties"] as! [String: Object]
    precondition(properties["line"]?["enum"] as? [String] == [screen.title, row.label, ""])
    let (_, value) = try query.decode(#"{"line":"Distance · 12.5 km","value":"12.5 km"}"#)
    precondition(value == "12.5 km")
    let (_, missing) = try query.decode(#"{"line":"","value":""}"#)
    precondition(missing.isEmpty)
    rejects { try query.decode(#"{"line":"Distance · 12.5 km","value":"90 m"}"#) }
    rejects { try query.decode(#"{"line":"Distance · 12.5 km","value":"12.5km"}"#) }
    rejects { try query.decode(#"{"line":"Invented · 5 km","value":"5 km"}"#) }
    rejects { try query.decode(#"{"line":"","value":"5 km"}"#) }

    // A model can normalize Unicode. Carry the original code units forward.
    var alternate = input
    alternate.screen.title = "Cafe\u{301}"
    let normalized = LocalStrategy.sourceQuery(alternate, scope: scope)
    let (_, original) = try normalized.decode(#"{"line":"Café","value":"Café"}"#)
    precondition(original.utf8.elementsEqual(alternate.screen.title.utf8))

    alternate.screen.title = String(repeating: "x", count: 3590)
    let clipped = LocalStrategy.sourceQuery(alternate, scope: scope)
    precondition(!clipped.options.contains(row.label) && !clipped.prompt.contains(row.label))
  }

  private static func checkResponses(_ input: AgentRequest) throws {
    let text = #"{"note":"Look here","action":"mark","value":"250,125"}"#
    let localMessage: Object = ["role": "assistant", "content": text]
    let localReply: Object = ["done": true, "done_reason": "stop", "message": localMessage]
    let part: Object = ["type": "output_text", "text": text]
    let message: Object = [
      "type": "message", "status": "completed", "role": "assistant", "content": [part],
    ]
    let cloudReply: Object = [
      "status": "completed", "error": NSNull(), "incomplete_details": NSNull(),
      "output": [["type": "reasoning"], message],
    ]
    let expected = AgentDecision(.mark, "250,125", note: "Look here")
    func decode(_ model: RemoteModel, _ body: Object) throws -> AgentDecision {
      try model.decision(from: JSONSerialization.data(withJSONObject: body), for: input)
    }
    let a = try decode(local, localReply)
    let b = try decode(cloud, cloudReply)
    precondition(a == expected && b == expected)
    let refusal = ["type": "refusal", "refusal": "private-provider-details"]
    for update: Object in [
      ["status": "incomplete"], ["error": ["message": "private-provider-details"]],
      ["output": [message, message]], ["output": [["type": "function_call"], message]],
      ["output": [message.merging(["content": [refusal, part]]) { _, new in new }]],
      ["output": [message.merging(["status": "incomplete"]) { _, new in new }]],
    ] {
      rejects { try decode(cloud, cloudReply.merging(update) { _, new in new }) }
    }
    for update: Object in [
      ["done": false], ["done_reason": "length"], ["error": "private-provider-details"],
      ["message": ["role": "user", "content": text]],
      ["message": ["role": "assistant", "content": text, "tool_calls": [["id": 1]]]],
    ] {
      rejects { try decode(local, localReply.merging(update) { _, new in new }) }
    }
    for malformed in [
      #"{"action":"mark","value":"250,125"}"#,
      #"{"note":"","action":"mark","value":"1001,125"}"#,
      #"{"note":"","action":"click","value":"250,125"}"#,
      #"{"note":"","action":"answer","value":"ok","extra":"hidden"}"#,
      #"{"note":"","action":"answer","value":7}"#,
      "Markdown or free text", text + text,
    ] {
      var invalid = localReply
      invalid["message"] = ["role": "assistant", "content": malformed]
      rejects { try decode(local, invalid) }
    }
  }

  private static func checkObservationPolicy() {
    // The heading is filtered, but its sibling value is a normal AX readout.
    let node = WindowContext.Fields(
      role: "AXStaticText", frame: CGRect(x: 5, y: 6, width: 80, height: 14))
    var privacy = WindowContext.Privacy()
    precondition(!privacy.permits(node, readout: "Verification code"))
    precondition(privacy.permits(node, readout: "479205"))
    let code = node.control(value: "479205")!
    let split = WindowContext.Snapshot(
      pid: 7, app: "Fixture", controls: [code],
      containsSecureFields: privacy.containsSecureFields)
    let plain = WindowContext.Snapshot(pid: 7, app: "Fixture", controls: [code])
    let truncated = WindowContext.Snapshot(
      pid: 7, app: "Fixture", controls: [code], truncated: true)
    let protected = WindowContext.Snapshot(pid: 7, app: "Fixture", hasSecureInput: true)
    let heading = WindowStream.Label(text: "Verification code", bounds: .zero)
    for model in PlannerChoice.allCases {
      var options = AgentOptions(model: model)
      let external = [PlannerChoice.ollama, .openAI, .server, .openRouter].contains(model)
      precondition(options.permitsObservation(plain))
      precondition(options.permitsObservation(truncated) == !external)
      precondition(!options.permitsObservation(protected))
      precondition(options.permitsObservation(split) == !external)
      precondition(options.permitsObservation(plain, labels: [heading]) == !external)
      precondition(options.reviewNavigation == external)
      precondition(options.requiresSwitchReview("Notes", in: "Open Notes") == external)
      precondition(options.requiresSwitchReview("Calendar", in: "Open Notes"))
      if external {
        precondition(options.requiresSwitchReview("Notes", in: "Where are my notes?"))
        precondition(options.requiresSwitchReview("Notes", in: "Do not open Notes."))
      }
      options.strictReview = true
      precondition(options.reviewNavigation)
      precondition(options.requiresSwitchReview("Notes", in: "Open Notes"))
    }
  }

  @MainActor private static func checkManagedErrors(_ input: AgentRequest) throws {
    let runtime = LocalRuntime(
      root: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    let managed = RemoteModel(.ollama(model: LocalRuntime.model, port: 53419), runtime: runtime)
    let url = try managed.request(for: input).url!
    for status in [404, 500] {
      let reply = HTTPURLResponse(
        url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
      do {
        try managed.check(reply)
        fatalError("Accepted failed managed request")
      } catch let error as Failure {
        precondition(error.description.contains("Local Vision"))
        precondition(!error.description.contains("Ollama"))
        precondition(error.description.contains("Qwen") == (status == 404))
      }
    }
    for timeout in [true, false] {
      let message = RemoteModel.managedFailure(timeout: timeout).description
      precondition(message.contains("Local Vision") && !message.contains("Ollama"))
      precondition(message.contains("too long") == timeout)
    }
  }

  private static func checkPrivacy(_ input: AgentRequest) async throws {
    precondition(local.configuration().connectionProxyDictionary?.isEmpty == true)
    for name in [
      "", "x:cloud", "x:4b-CLOUD", "x:cloud:tag", "x:cloud ", "x\n", "https://host/name",
    ] {
      rejects { try RemoteModel(.ollama(model: name)).request(for: input) }
    }
    for key in [" ", "x\r\nX-Another: credential"] {
      rejects { try RemoteModel(.openAI(apiKey: key)).request(for: input) }
    }
    for model in [local, cloud] {
      let config = model.configuration()
      precondition(config.urlCache == nil && config.urlCredentialStorage == nil)
      precondition(config.httpCookieStorage == nil && config.httpCookieAcceptPolicy == .never)
      precondition(
        !config.httpShouldSetCookies && config.requestCachePolicy == .reloadIgnoringLocalCacheData)
      let request = try model.request(for: input)
      let delegate = RemoteModel.NoRedirects()
      precondition(
        delegate.responds(
          to: NSSelectorFromString(
            "URLSession:task:willPerformHTTPRedirection:newRequest:completionHandler:")))
      let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
      defer { session.invalidateAndCancel() }
      let task = session.dataTask(with: request)  // Never resumed.
      let destination = URL(string: "https://example.invalid/disallowed")!
      let redirect = HTTPURLResponse(
        url: request.url!, statusCode: 307, httpVersion: nil, headerFields: nil)!
      let newRequest = await delegate.urlSession(
        session, task: task, willPerformHTTPRedirection: redirect,
        newRequest: URLRequest(url: destination))
      precondition(newRequest == nil && task.state == .suspended)
      for code in [301, 307, 401, 403, 404, 429, 500] {
        rejects {
          try model.check(
            HTTPURLResponse(
              url: request.url!, statusCode: code, httpVersion: nil, headerFields: nil)!)
        }
      }
      rejects {
        try model.check(
          HTTPURLResponse(url: destination, statusCode: 200, httpVersion: nil, headerFields: nil)!)
      }
    }
  }

  private static func rejects<T>(_ operation: () throws -> T) {
    do {
      _ = try operation()
      preconditionFailure("Unexpectedly accepted an invalid request or response")
    } catch {
      precondition(error is Failure || error is InvalidProposal)
      precondition(!error.localizedDescription.contains("private-provider-details"))
    }
  }
}
