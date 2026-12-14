import Foundation

struct Observation: Sendable {
  let frame: Frame
  let result: Detection
  let elapsed: Duration
  let processed: Int
  var summary: String {
    "\(result.summary) · \(milliseconds(elapsed)) ms · \(processed) scanned · \(frame.id - processed) skipped"
  }
}

enum Monitor {
  typealias Frames = AsyncThrowingStream<Frame, Error>

  // Rehearse the same consumer and cancellation path without screen permissions.
  static func samples() -> Frames {
    let (frames, sink) = Frames.makeStream(bufferingPolicy: .bufferingNewest(1))
    let producer = Task.detached {
      do {
        var id = 0
        while !Task.isCancelled {
          let fixture = try MotionFixture(index: id % 40)
          id += 1
          sink.yield(Frame(id: id, captured: .now, image: fixture.image))
          try await Task.sleep(for: .milliseconds(650))
        }
        sink.finish()
      } catch { sink.finish(throwing: error) }
    }
    sink.onTermination = { _ in producer.cancel() }
    return frames
  }

  static func consume(
    _ frames: Frames, target: String, model: any Grounder = VisionGrounder(),
    publish: @Sendable (Observation) async -> Void
  ) async throws {
    var processed = 0
    for try await frame in frames {
      try Task.checkCancellation()
      guard let image = frame.image else { continue }
      let result = try model.locate(target, in: image)
      try Task.checkCancellation()
      let age = frame.captured.duration(to: .now)
      processed += 1
      await publish(
        Observation(
          frame: frame, result: result.checked(age: age), elapsed: age, processed: processed))
    }
  }
}
