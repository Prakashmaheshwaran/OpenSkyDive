import AppKit

@main
struct Checks {
  @MainActor static func main() async throws {
    let good = Detection.found(.init(x: 5, y: 5, width: 10, height: 10))
    precondition(good.checked(age: .milliseconds(499)) == good)
    precondition(good.checked(age: .milliseconds(500)) == .stale)
    precondition(Benchmark.percentile([3, 2, 1], 50) == 2)
    precondition(Benchmark.percentile((1...30).map(Double.init), 95) == 29)
    let (stream, sink) = AsyncStream<Int>.makeStream(bufferingPolicy: .bufferingNewest(1))
    sink.yield(1)
    guard case .dropped(1) = sink.yield(2) else { fatalError("Expected oldest frame to drop") }
    sink.finish()
    var iterator = stream.makeAsyncIterator()
    let newest = await iterator.next()
    precondition(newest == 2)

    let vision = VisionGrounder()
    for scene in Scene.allCases {
      let image = try scene.render()
      let result = try vision.locate("export", in: image)
      precondition(scene.accepts(result), "Unexpected detection for \(scene): \(result)")
      let partial = try vision.locate("Exp", in: image)
      precondition(partial == .missing)
    }
    let report = try await Benchmark.run()
    precondition(report.samples == 30 && report.correct == 30 && report.falseProposals == 0)
    precondition(report.p50Milliseconds <= report.p95Milliseconds)
    let lab = Lab()
    lab.scan(.single, target: "Export")
    lab.stop()
    try await Task.sleep(for: .milliseconds(20))
    precondition(!lab.busy && lab.status == "Stopped" && lab.image == nil)
    lab.scan(.single, target: "Export")
    lab.scan(.duplicate, target: "Export")
    for _ in 0..<200 where lab.busy { try await Task.sleep(for: .milliseconds(10)) }
    precondition(lab.detection == .ambiguous(2))
    lab.clear()
    precondition(lab.image == nil && lab.detection == nil)
    print(
      "Passed OCR, coordinates, ambiguity, missing targets, timing, buffering, cancellation and session replacement"
    )
  }
}
