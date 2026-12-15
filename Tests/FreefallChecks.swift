import CoreGraphics
import Foundation
import ImageIO

/// In-memory protocol checks only. Never call a planner, resume a URLSession
/// task, inspect a real window, read credentials, or construct desktop events.
enum FreefallChecks {
  private typealias Object = [String: Any]
  private typealias Proposal = FreefallCommands.Proposal
  private static let secret = "fixture-only-key-407"
  private static let local = FreefallPlanner(.loopback(port: "4321"), model: "studio/test-7b:q4")
  private static let cloud = FreefallPlanner(.openRouter(apiKey: secret), model: "lab/model:v1")

  private static func expect(_ ok: @autoclosure () throws -> Bool, line: Int = #line) throws {
    guard try ok() else { throw Failure("Freefall check failed at line \(line)") }
  }

  private static func reject<T>(line: Int = #line, _ run: () throws -> T) throws {
    do { _ = try run() } catch let error as Failure {
      try expect(!error.localizedDescription.contains(secret), line: line)
      return
    } catch let error as InvalidProposal {
      try expect(!error.reason.contains(secret), line: line)
      return
    }
    throw Failure("Expected rejection at line \(line)")
  }

  static func run() async throws {
    let input = try fixture()
    try commands(input)
    try streams()
    try destinations(input)
    try await requests(input)
  }

  private static func fixture() throws -> AgentRequest {
    let bounds = CGRect(x: 0, y: 0, width: 200, height: 100)
    guard
      let ctx = CGContext(
        data: nil, width: 200, height: 100, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { throw Failure("Missing synthetic bitmap") }
    ctx.setFillColor(gray: 1, alpha: 1)
    ctx.fill(bounds)
    // The top-right quarter is black in image coordinates.
    ctx.setFillColor(gray: 0, alpha: 1)
    ctx.fill(CGRect(x: 100, y: 50, width: 100, height: 50))
    guard let image = ctx.makeImage() else { throw Failure("Missing synthetic image") }
    let screen = AgentScreen(
      app: "Workshop", title: "Notebook",
      targets: [
        .init(source: .native(0), label: "Apply", role: "Button", frame: bounds, canPress: true),
        .init(
          source: .native(1), label: "Name", role: "TextField", frame: bounds,
          canPress: true, focused: true, editable: true),
        .init(
          source: .native(2), label: "Ready", role: "StaticText", frame: bounds, canPress: false),
      ], image: image, frame: bounds)
    var input = AgentRequest(
      goal: "Change the name", screen: screen, shortcuts: DirectInput.shortcuts)
    input.scope(to: .init(mode: .act, app: "", interaction: .navigation))
    return input
  }

  private static func commands(_ acting: AgentRequest) throws {
    func parse(_ raw: String, _ request: AgentRequest, _ crop: CGRect? = nil) throws -> Proposal {
      try FreefallCommands.parse(raw, input: request, region: crop)
    }
    let valid: [(String, AgentDecision)] = [
      (#"open "Notes""#, .init(.open, "Notes")), ("activate #1", .init(.press, "#1")),
      (#"type "A\n\"café\"""#, .init(.type, "A\n\"café\"")),
      (#"keys "2+3=""#, .init(.keys, "2+3=")), ("press CMD+a", .init(.shortcut, "command+a")),
      ("press enter", .init(.shortcut, "return")), ("press ESC", .init(.shortcut, "escape")),
      ("scroll DOWN", .init(.scroll, "down")), ("click 0 1000", .init(.click, "0,1000")),
      ("drag 1 2 3 4", .init(.drag, "1,2,3,4")), (#"ask "Which?""#, .init(.ask, "Which?")),
    ]
    var sequence = acting
    sequence.scope(to: .init(mode: .act, app: "", interaction: .sequence))
    sequence.screen.targets.removeAll(where: \.editable)
    for (line, step) in valid {
      let request = step.action == .keys || step.action == .shortcut ? sequence : acting
      try expect(parse(line, request) == .action(step))
    }
    for name in DirectInput.shortcuts {
      try expect(parse("press " + name, sequence) == .action(.init(.shortcut, name)))
    }
    for raw in [
      "", "activate", "activate #0", "activate #01", "activate #4", "activate Apply",
      "activate #3", "activate #1 #2", "activate #1\npress return", "1. activate #1",
      "click 10 20 extra", "click 12.5 21", "click -1 0", "click 3 1001", "drag 1 2 3",
      "click 50 NaN", "drag 0 10 20 30 40", "scroll left", "move 5 6", "point #1",
      "press command+q", "press cmd+v", "press cmd+shift+a", "press return tab", "press cmd++a",
      "hold cmd", "release cmd", "double 4 5", "hold_mouse left", "task_add 1", "inspect",
      "wait 450", "wait 999", "done \"Already done\"", "say \"OK\"", "type hello",
      #"type "bad\q""#, #"type "broken"#, #"type "ok" "extra""#, #"type "name\t""#,
      #"type "a\u202eb""#, #"keys "é""#, #"keys "a\nb""#, #"open "../Notes""#,
      #"open "https://example.invalid""#, "keys \"" + String(repeating: "a", count: 129) + "\"",
      "ask \"" + String(repeating: "x", count: 12_289) + "\"",
    ] { try reject { try parse(raw, acting) } }

    var guide = acting
    guide.scope(to: .init(mode: .guide, app: "", interaction: .navigation))
    try expect(parse("point #3", guide) == .action(.init(.point, "#3")))
    try expect(parse("move 90 45", guide) == .action(.init(.mark, "90,45")))
    var answer = acting
    answer.scope(to: .init(mode: .answer, app: "", interaction: .navigation))
    try expect(parse(#"say "Ready""#, answer) == .action(.init(.answer, "Ready")))
    try reject { try parse("point #1", answer) }
    for (line, step) in valid where !step.action.isGuidance {
      try reject { try parse(line, guide) }
      try reject { try parse(line, answer) }
    }
    var completed = acting
    completed.history = ["Pressed Apply"]
    try expect(parse("wait 450", completed) == .action(.init(.wait)))
    try expect(parse(#"done "Applied""#, completed) == .action(.init(.done, "Applied")))
    completed.settled.insert("Apply")
    try reject { try parse("activate #1", completed) }
    var draft = acting
    draft.draftOnly = true
    draft.writtenFields = [EditedField(acting.screen, summary: "Entered the name")!]
    for raw in ["activate #1", "press return", #"type "extra""#, #"keys "x""#, "click 50 60"] {
      try reject { try parse(raw, draft) }
    }
    var transfer = acting
    transfer.sourceValue = "Approved"
    try expect(parse(#"type "Approved""#, transfer) == .action(.init(.type, "Approved")))
    for raw in [#"type "Altered""#, #"keys "Approved""#, "press return", "activate #1"] {
      try reject { try parse(raw, transfer) }
    }

    let area = CGRect(x: 100, y: 250, width: 400, height: 200)
    try expect(parse("inspect 100 250 400 200", guide) == .inspect(area))
    try expect(parse("move 500 500", guide, area) == .action(.init(.mark, "300,350")))
    try expect(parse("click 0 1000", acting, area) == .action(.init(.click, "100,450")))
    try expect(
      parse("drag 250 750 1000 0", acting, area) == .action(.init(.drag, "200,400,500,250")))
    try expect(parse("activate #1", acting, area) == .action(.init(.press, "#1")))
    try reject { try parse("inspect 0 0 50 50", guide, area) }
    for raw in [
      "inspect 1 1 29 30", "inspect 1 1 30 0", "inspect 990 0 40 40", "inspect 0 500 50 501",
    ] {
      try reject { try parse(raw, acting) }
    }
    var bare = acting
    bare.screen.image = nil
    for raw in ["inspect 0 0 300 400", "click 1 2", "drag 0 0 1 1"] {
      try reject { try parse(raw, bare) }
    }
    bare.screen.canControl = false
    for raw in ["activate #1", "press return", #"type "text""#, #"keys "x""#, "scroll up"] {
      try reject { try parse(raw, bare) }
    }
  }

  private static func streams() throws {
    func event(_ delta: Object, finish: Any = NSNull(), index: Any = 0) throws -> String {
      let choice: Object = ["delta": delta, "index": index, "finish_reason": finish]
      let json = try JSONSerialization.data(withJSONObject: ["choices": [choice]])
      return "data: " + String(decoding: json, as: UTF8.self) + "\r\n\r\n"
    }
    func first(_ bytes: Data) throws -> String? {
      var stream = FreefallPlanner.Stream()
      for byte in bytes {
        if let command = try stream.consume(byte) { return command }
      }
      return nil
    }
    func read(_ data: String) throws -> String? { try first(Data(data.utf8)) }
    let prefix = ": heartbeat\r\nid: 1\nevent: message\ndata: {\"choices\":[]}\n"
    let opening = try event(["role": "assistant", "content": NSNull()])
    let hidden = try event(["reasoning_content": "activate #1\n"])
    let fragments = try ["ty", "pe \"ca", "fé 🤝", "\""].map { try event(["content": $0]) }.joined()
    let turn = prefix + opening + hidden + fragments
    let stop = try event([:], finish: "stop")
    try expect(read(turn) == nil)
    try expect(read(turn + stop) == #"type "café 🤝""#)
    try expect(read(turn + "data: [DONE]\n") == #"type "café 🤝""#)
    // A fresh observation is required before a second proposal. Never
    // replay a trailing operation, even when it shares the same text delta.
    let lines = try event(["content": "\n   \nactivate #1\npress return\n"])
    try expect(read(lines) == "activate #1")
    let incomplete = try event(["content": "click 120 3"])
    try expect(read(incomplete) == nil)
    try expect(first(Data(lines.utf8.dropLast(4))) == nil)
    let oversized = String(repeating: "x", count: 12_289)
    try reject { try read("data: [DONE]\n") }
    let broken = [
      "not SSE\n", "data: {\n", "data: {\"error\":\"" + secret + "\"}\n",
      "data: {\"choices\":[{},{}]}\n", try event(["content": oversized]),
      try event(["content": "activate #1\n"], finish: "length"),
      try event(["content": "click 1 2\n", "refusal": "Declined"]),
      try event(["tool_calls": [["id": "unused"]]]), try event(["function_call": [:] as Object]),
      try event([:], finish: "content_filter"), try event([:], finish: "tool_calls"),
      try event([:], index: 1), try event([:], index: false), try event([:], index: "bad"),
      #"data: {"choices":[{"delta":"unexpected"}]}"# + "\n",
      try event(["content": "click 1 2\n"], finish: 4), try event(["refusal": true]),
      try event(["content": ["partial"]]), String(repeating: "x", count: 65_537),
    ]
    for item in broken { try reject { try read(incomplete + item + stop) } }
    try reject { try first(Data([0x64, 0x61, 0x74, 0x61, 0x3a, 0xff, 10])) }
    try reject { try read(String(repeating: ": keepalive\n", count: 90_000)) }
  }

  private static func destinations(_ input: AgentRequest) throws {
    for port in ["1024", "1234", "65535"] { try expect(FreefallPlanner.valid(port: port)) }
    for port in ["", "0", "443", "65536", "+1234", "01234", "1234/", "1234\r\n", "1234@host"] {
      try reject { try FreefallPlanner(.loopback(port: port), model: "local").request(for: input) }
    }
    for model in [
      "", "../model", "a//b", "a b", "a\nb", "https://host", String(repeating: "z", count: 129),
    ] {
      try reject { try FreefallPlanner(.loopback(port: "4000"), model: model).request(for: input) }
      try reject {
        try FreefallPlanner(.openRouter(apiKey: secret), model: model).request(for: input)
      }
    }
    for model in ["test:cloud", "org/CLOUD", "org/test-7B_cloud:q4"] {
      try reject { try FreefallPlanner(.loopback(port: "4321"), model: model).request(for: input) }
    }
    for key in [
      "", " ", "bad key", secret + "\r\nX-Other: x", "🔑", String(repeating: "k", count: 1025),
    ] {
      try reject {
        try FreefallPlanner(.openRouter(apiKey: key), model: "lab/test").request(for: input)
      }
    }
    let server = AgentOptions(model: .server, serverModel: local.model, serverPort: "4321")
    let router = AgentOptions(model: .openRouter, routerModel: cloud.model, routerKey: secret)
    try expect(!server.sameDestination(as: router))
    for options in [server, router] {
      try expect(options.model.needsConsent && !options.useImages)
      try expect(options.requiresSwitchReview("Notes", in: "Open Notes"))
      try expect(!options.requiresSetup(appleReady: false, localReady: false))
      try expect(!options.permitsObservation(.init(pid: 42, app: "Fixture", truncated: true)))
      try expect(
        !options.permitsObservation(.init(pid: 42, app: "Fixture", containsSecureFields: true)))
      var changed = options
      if options.model == .server {
        changed.serverPort = "5050"
      } else {
        changed.routerKey = "different"
      }
      try expect(!options.sameDestination(as: changed))
      changed = options
      if options.model == .server {
        changed.serverModel = "new"
      } else {
        changed.routerModel = "new"
      }
      try expect(!options.sameDestination(as: changed))
    }
  }

  private static func messages(_ request: URLRequest) throws -> [Object] {
    guard let data = request.httpBody, !String(decoding: data, as: UTF8.self).contains(secret),
      let object = try JSONSerialization.jsonObject(with: data) as? Object,
      object["stream"] as? Bool == true, object["tools"] == nil,
      let messages = object["messages"] as? [Object], messages.count == 2,
      messages[0]["role"] as? String == "system", messages[1]["role"] as? String == "user"
    else { throw Failure("Unexpected streaming request") }
    return messages
  }

  private static func attached(_ request: URLRequest) throws -> CGImage {
    let prefix = "data:image/png;base64,"
    guard let parts = try messages(request)[1]["content"] as? [Object], parts.count == 2,
      parts[0]["type"] as? String == "image_url", parts[1]["type"] as? String == "text",
      let url = (parts[0]["image_url"] as? Object)?["url"] as? String, url.hasPrefix(prefix),
      let data = Data(base64Encoded: String(url.dropFirst(prefix.count))),
      let source = CGImageSourceCreateWithData(data as CFData, nil),
      let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
    else { throw Failure("Expected one embedded PNG") }
    return image
  }

  private static func requests(_ input: AgentRequest) async throws {
    var current = input
    current.scope(to: .init(mode: .answer, app: "", interaction: .navigation))
    current.screen.targets.removeAll(where: \.editable)
    var watched = current
    var earlier = current.screen
    let white = CGContext(
      data: nil, width: 200, height: 100, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    white.setFillColor(gray: 1, alpha: 1)
    white.fill(earlier.frame)
    earlier.image = white.makeImage()
    earlier.targets.removeLast()
    watched.visualTimeline.observe(earlier)
    watched.timeline.observe(earlier)
    try expect(
      VisualQuestion(watched) != nil && watched.timeline.changes(endingAt: current.screen) != nil)
    let region = CGRect(x: 500, y: 0, width: 500, height: 500)
    for (planner, endpoint, token) in [
      (local, "http://127.0.0.1:4321/v1/chat/completions", nil),
      (cloud, "https://openrouter.ai/api/v1/chat/completions", "Bearer " + secret),
    ] {
      let request = try planner.request(for: current)
      try expect(request.url?.absoluteString == endpoint && request.httpMethod == "POST")
      try expect(
        !request.httpShouldHandleCookies && request.cachePolicy == .reloadIgnoringLocalCacheData)
      try expect(request.value(forHTTPHeaderField: "Authorization") == token)
      try expect(request.value(forHTTPHeaderField: "Cache-Control") == "no-store")
      try expect(request.value(forHTTPHeaderField: "Accept") == "text/event-stream")
      try expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
      try expect(planner.request(for: watched).httpBody == request.httpBody)
      let full = try attached(request)
      try expect(full.width == 200 && full.height == 100)
      let zoomed = try planner.request(for: current, region: region)
      try expect(planner.request(for: watched, region: region).httpBody == zoomed.httpBody)
      let crop = try attached(zoomed)
      try expect(crop.width == 100 && crop.height == 50)
      let probe = CGContext(
        data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 1,
        space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
      probe.draw(crop, in: CGRect(x: 0, y: 0, width: 1, height: 1))
      try expect(probe.data!.load(as: UInt8.self) == 0)
      try expect((messages(request)[0]["content"] as? String)?.contains("inspect X Y W H") == true)
      try expect((messages(zoomed)[0]["content"] as? String)?.contains("inspect X Y W H") == false)
      var text = watched
      text.screen.image = nil
      let bare = try messages(planner.request(for: text))
      try expect((bare[1]["content"] as? String)?.contains(input.goal) == true)
      try expect((bare[0]["content"] as? String)?.contains("inspect X Y W H") == false)
      try reject { try planner.request(for: text, region: region) }
      try reject { try planner.request(for: current, region: .zero) }
      try reject { try planner.request(for: current, region: region.offsetBy(dx: 1, dy: 0)) }

      let config = planner.configuration()
      try expect(config.urlCache == nil && config.urlCredentialStorage == nil)
      try expect(config.httpCookieStorage == nil && !config.httpShouldSetCookies)
      try expect(
        config.httpCookieAcceptPolicy == .never
          && config.requestCachePolicy == .reloadIgnoringLocalCacheData)
      if token == nil { try expect(config.connectionProxyDictionary?.isEmpty == true) }
      let delegate = RemoteModel.NoRedirects()
      let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
      defer { session.invalidateAndCancel() }
      let task = session.dataTask(with: request)  // Deliberately never resumed.
      for code in [301, 302, 307, 308] {
        let redirect = HTTPURLResponse(
          url: request.url!, statusCode: code, httpVersion: nil, headerFields: nil)!
        let blocked = await delegate.urlSession(
          session, task: task, willPerformHTTPRedirection: redirect,
          newRequest: URLRequest(url: URL(string: "https://example.invalid/other")!))
        try expect(blocked == nil && task.state == .suspended)
      }
    }
  }
}
