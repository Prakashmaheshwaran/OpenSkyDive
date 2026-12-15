import AppKit

@main
struct Runner {
  static func main() async {
    do {
      let args = Array(CommandLine.arguments.dropFirst())
      if args == ["--lab"] {
        SkyApp.main()
        return
      }
      if args.count == 2, args[0] == "--task" {
        // A permission-free dry run. No desktop access, launch, or event delivery.
        var request = AgentRequest(
          goal: args[1],
          screen: AgentScreen(
            app: "Desktop", canControl: false, limitation: "Dry run. No window supplied."))
        let model = OnDeviceModel()
        if let intent = try await model.interpret(request.goal) { request.scope(to: intent) }
        let step = try await model.next(request)
        try step.validate(for: request)
        print(String(decoding: try JSONEncoder().encode(step), as: UTF8.self))
        return
      }
      if args == ["--app"] || Bundle.main.bundleURL.pathExtension == "app" {
        AssistantShell.run()
        return
      }
      if args == ["--benchmark-stream"] {
        let result = try await StreamBenchmark.run()
        print(String(decoding: try JSONEncoder().encode(result), as: UTF8.self))
        return
      }
      if args.count == 2, args[0] == "--plan" {
        let plan = try await Planner.plan(args[1])
        let fields = [
          "source": plan.source, "target": plan.target,
          "action": plan.action?.rawValue ?? "Preview", "expected": plan.expected ?? "",
        ]
        print(String(decoding: try JSONEncoder().encode(fields), as: UTF8.self))
        return
      }
      if args == ["--benchmark"] {
        let result = try await Benchmark.run()
        print(String(decoding: try JSONEncoder().encode(result), as: UTF8.self))
        return
      }
      if args == ["--benchmark-motion"] {
        let result = try await MotionBenchmark.run()
        print(String(decoding: try JSONEncoder().encode(result), as: UTF8.self))
        return
      }
      if args == ["--fixtures"] {
        for index in 0..<40 {
          let fixture = try MotionFixture(index: index)
          guard
            let data = NSBitmapImageRep(cgImage: fixture.image).representation(
              using: .png, properties: [:])
          else { throw Failure("Failed to encode fixture") }
          let record: [String: Any] = [
            "png": data.base64EncodedString(),
            "targets": fixture.targets.map { [$0.minX, $0.minY, $0.maxX, $0.maxY] },
          ]
          print(String(decoding: try JSONSerialization.data(withJSONObject: record), as: UTF8.self))
        }
        return
      }
      if args.count == 2, args[0] == "--ax" {
        print("Switch to the target app within four seconds.")
        try await Task.sleep(for: .seconds(4))
        print(try await Accessibility.find(args[1]).summary)
        return
      }
      if args.isEmpty {
        try await run(target: nil)
      } else if args.count == 2, args[0] == "--find", !args[1].isEmpty {
        try await run(target: args[1])
      } else {
        throw Failure(
          "Usage: OpenSkyDive [--find 'Visible label' | --ax LABEL | --benchmark | --benchmark-motion | --benchmark-stream | --plan COMMAND | --fixtures | --app | --lab | --task COMMAND]"
        )
      }
    } catch {
      FileHandle.standardError.write(Data("OpenSkyDive: \(error)\n".utf8))
      exit(1)
    }
  }

  static func run(target: String?) async throws {
    let (frames, sink) = AsyncThrowingStream<Frame, Error>.makeStream(
      bufferingPolicy: .bufferingNewest(1))
    let producer = Task.detached {
      do {
        let capture = target == nil ? nil : try await Capture.mainDisplay()
        for id in 1...12 {
          try Task.checkCancellation()
          let start = ContinuousClock.now
          let image = try await capture?.screenshot()
          sink.yield(Frame(id: id, captured: start, image: image))
          if id < 12 { try await Task.sleep(for: .milliseconds(80)) }
        }
        sink.finish()
      } catch { sink.finish(throwing: error) }
    }
    defer { producer.cancel() }
    if target == nil { print("Simulated workload") }
    var count = 0
    for try await frame in frames {
      let proposal: Detection
      if let image = frame.image, let target {
        proposal = try VisionGrounder().locate(target, in: image)
      } else {
        try await Task.sleep(for: .milliseconds(190))
        proposal = .found(.init(x: 310, y: 170, width: 20, height: 20))
      }
      let age = frame.captured.duration(to: .now)
      print("frame \(frame.id) | \(milliseconds(age)) ms | \(proposal.checked(age: age).summary)")
      count += 1
    }
    print("Processed \(count)/12 frames, dropped \(12 - count). No input sent.")
  }
}
