import Foundation

/// A bounded window for both the app's live stream and the permission-free CLI replay.
struct StreamMetrics: Encodable {
  let received: Int
  let scanned: Int
  let skipped: Int
  let stale: Int
  let p50Milliseconds: Double
  let p95Milliseconds: Double

  var summary: String {
    String(
      format: "%d scanned · %d skipped · %d stale · p50 %.1f ms · p95 %.1f ms",
      scanned, skipped, stale, p50Milliseconds, p95Milliseconds)
  }
}

struct StreamWindow {
  private var ages: [Double] = []
  private var received = 0
  private var scanned = 0
  private var stale = 0

  mutating func record(_ observation: Observation) {
    received = observation.frame.id
    scanned = observation.processed
    if observation.result == .stale { stale += 1 }
    let duration = observation.elapsed.components
    let age = Double(duration.seconds) * 1000 + Double(duration.attoseconds) / 1e15
    if ages.count < 120 { ages.append(age) } else { ages[(scanned - 1) % 120] = age }
  }

  var metrics: StreamMetrics? {
    guard !ages.isEmpty else { return nil }
    let sorted = ages.sorted()
    return StreamMetrics(
      received: received, scanned: scanned, skipped: received - scanned,
      stale: stale, p50Milliseconds: Benchmark.percentile(sorted, 50),
      p95Milliseconds: Benchmark.percentile(sorted, 95))
  }
}

actor StreamBenchmark {
  private var window = StreamWindow()
  private func record(_ observation: Observation) { window.record(observation) }

  static func run() async throws -> StreamMetrics {
    let recorder = StreamBenchmark()
    let frames = Monitor.samples(limit: 120, interval: .nanoseconds(33_333_333))
    try await Monitor.consume(frames, target: "Export") { await recorder.record($0) }
    guard let metrics = await recorder.window.metrics, metrics.received == 120 else {
      throw Failure("Incomplete stream benchmark")
    }
    return metrics
  }
}
