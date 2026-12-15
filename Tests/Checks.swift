import AppKit
import ApplicationServices

private struct FixedGrounder: Grounder {
  let result: Detection
  var cancelDuringLookup = false

  func locate(_ target: String, in image: CGImage) throws -> Detection {
    precondition(target == "Export")
    if cancelDuringLookup { withUnsafeCurrentTask { $0?.cancel() } }
    return result
  }
}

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
    checkAccessibility()
    try runFusionChecks()
    try await runInputChecks()
    try await runVoiceChecks()
    try await runDesktopActionChecks()
    try WindowContextChecks.run()
    try await DirectInputChecks.run()
    try await WindowStreamChecks.run()
    try await RemoteModelChecks.run()
    try await LocalRuntimeChecks.run()
    AgentPointerChecks.run()
    PointerChecks.run()
    try TimelineChecks.run()
    try VisualTimelineChecks.run()
    AssistantChecks.run()
    VisualRegionChecks.run()
    try await AgentChecks.run()
    try await NameChoiceChecks.run()
    try await ToggleScopeChecks.run()
    try await FreefallChecks.run()
    try await RefreshChecks.run()
    try await PanelChecks.run()
    try await runPlannerChecks()
    try await runOutcomeChecks()
    let screen = CGRect(x: 0, y: 0, width: 1000, height: 800)
    let size = CGSize(width: 340, height: 180)
    let button = CGRect(x: 760, y: 670, width: 120, height: 40)
    let panel = ReviewPanel.placement(size: size, visible: screen, avoiding: button)
    precondition(panel.map { screen.contains($0) && !$0.intersects(button) } == true)
    precondition(ReviewPanel.placement(size: size, visible: screen, avoiding: screen) == nil)
    try await checkMonitor()
    try await checkMotion()
    let lab = Lab()
    lab.source = .combined
    precondition(lab.action == nil)
    let plan = try await Planner.plan("Click Increment expect Done", useModel: false)
    lab.apply(plan)
    precondition(lab.action == .click && lab.query == "Increment" && lab.expected == "Done")
    precondition(!lab.busy && lab.image == nil)
    lab.inspect(target: lab.query)
    precondition(lab.busy && lab.action == nil && lab.expected.isEmpty)
    lab.stop()
    lab.source = .sample
    lab.scan(.single, target: "Export")
    lab.stop()
    try await Task.sleep(for: .milliseconds(20))
    precondition(!lab.busy && lab.status == "Stopped" && lab.image == nil)
    lab.watch(target: "Export")
    for _ in 0..<200 where lab.image == nil { try await Task.sleep(for: .milliseconds(10)) }
    precondition(lab.busy && lab.watching && lab.image != nil)
    lab.stop()
    try await Task.sleep(for: .milliseconds(700))
    precondition(!lab.busy && !lab.watching && lab.image == nil && lab.status.contains("scanned"))
    lab.scan(.single, target: "Export")
    lab.scan(.duplicate, target: "Export")
    for _ in 0..<200 where lab.busy { try await Task.sleep(for: .milliseconds(10)) }
    precondition(lab.detection == .ambiguous(2))
    lab.clear()
    precondition(lab.image == nil && lab.detection == nil)
    print(
      "Passed OCR, coordinates, ambiguity, missing targets, timing, buffering, cancellation, session replacement, AX matching, stream monitoring, moving targets, fusion, review placement, command cancellation, AI action validation, provider consent boundaries, local runtime, voice steering, verification and stream statistics"
    )
  }

  static func checkAccessibility() {
    let display = CGRect(x: 0, y: 0, width: 1280, height: 800)
    let box = CGRect(x: 120, y: 30, width: 140, height: 60)
    typealias Candidate = Accessibility.Candidate
    let visible = Candidate(title: " Export ", description: nil, subrole: nil, frame: box)
    let described = Candidate(
      title: nil, description: "Export", subrole: nil, frame: box.offsetBy(dx: 250, dy: 0))
    let excluded = [
      Candidate(title: "Export", description: nil, subrole: kAXSecureTextFieldSubrole, frame: box),
      Candidate(title: "Export", description: nil, subrole: nil, frame: .zero),
      Candidate(
        title: "Export", description: nil, subrole: nil, frame: box.offsetBy(dx: -130, dy: 0)),
    ]
    precondition(Accessibility.match("Export", candidates: excluded, in: display) == .missing)
    precondition(
      Accessibility.match(" export ", candidates: excluded + [visible], in: display) == .found(box))
    precondition(
      Accessibility.match("Export", candidates: [visible, described], in: display) == .ambiguous(2))
    precondition(Accessibility.match("Exp", candidates: [visible], in: display) == .missing)
    precondition(Accessibility.match(" ", candidates: [visible], in: display) == .missing)
  }

  static func checkMonitor() async throws {
    let fixture = try MotionFixture(index: 0)
    let expected = Detection.found(fixture.targets[0])
    let (frames, sink) = Monitor.Frames.makeStream()
    sink.yield(Frame(id: 1, captured: .now, image: nil))
    sink.yield(Frame(id: 2, captured: .now - .seconds(1), image: fixture.image))
    sink.yield(Frame(id: 4, captured: .now, image: fixture.image))
    sink.finish()

    let (observations, output) = AsyncStream<Observation>.makeStream()
    try await Monitor.consume(frames, target: "Export", model: FixedGrounder(result: expected)) {
      output.yield($0)
    }
    output.finish()
    var results = [Observation]()
    for await observation in observations { results.append(observation) }
    precondition(results.map { $0.frame.id } == [2, 4])
    precondition(results.map { $0.processed } == [1, 2])
    precondition(results.map { $0.result } == [.stale, expected])

    var window = StreamWindow()
    precondition(window.metrics == nil)
    results.forEach { window.record($0) }
    let metrics = window.metrics!
    precondition(metrics.scanned == 2 && metrics.skipped == 2 && metrics.stale == 1)
    precondition(metrics.p95Milliseconds >= 1000)

    // Cancel during inference, after the stream has already delivered a frame.
    let (pending, input) = Monitor.Frames.makeStream()
    input.yield(Frame(id: 1, captured: .now, image: fixture.image))
    input.finish()
    let job = Task {
      let model = FixedGrounder(result: expected, cancelDuringLookup: true)
      try await Monitor.consume(pending, target: "Export", model: model) { _ in
        fatalError("Published a cancelled result")
      }
    }
    do {
      try await job.value
      fatalError("Expected cancellation")
    } catch is CancellationError {}
  }

  static func checkMotion() async throws {
    let report = try await MotionBenchmark.run()
    precondition(report.samples == 40 && report.correct == 40)
    precondition(
      report.singleSamples == 24 && report.missingSamples == 8 && report.ambiguousSamples == 8)
    precondition(report.falseProposals == 0 && report.missedTargets == 0)
    precondition(report.firstMilliseconds >= 0 && report.p50Milliseconds <= report.p95Milliseconds)

    let wrong = try await MotionBenchmark.run(using: FixedGrounder(result: .found(.zero)))
    precondition(wrong.correct == 0 && wrong.missedTargets == 24 && wrong.falseProposals == 40)
  }
}
