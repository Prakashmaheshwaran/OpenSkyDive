import CoreImage
import Foundation
import ScreenCaptureKit

enum DisplayStream {
  /// Capture lasts only for the consumer's scope, even if it leaves the loop early.
  static func withFrames(
    _ consume: @Sendable (AsyncThrowingStream<Frame, Error>) async throws -> Void
  ) async throws {
    try Task.checkCancellation()
    let capture = try await Capture.mainDisplay()
    try Task.checkCancellation()
    let filter = SCContentFilter(
      display: capture.display, excludingApplications: capture.excluded, exceptingWindows: [])
    let config = SCStreamConfiguration()
    config.width = capture.display.width
    config.height = capture.display.height
    config.showsCursor = false
    config.capturesAudio = false
    config.minimumFrameInterval = CMTime(value: 1, timescale: 30)
    config.queueDepth = 3

    let (frames, sink) = AsyncThrowingStream<Frame, Error>.makeStream(
      bufferingPolicy: .bufferingNewest(1))
    let output = DisplayOutput(sink: sink)
    let stream = SCStream(filter: filter, configuration: config, delegate: output)
    let queue = DispatchQueue(label: "OpenSkyDive.capture", qos: .userInitiated)
    try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: queue)
    let lifetime = CaptureLifetime(stream: stream, output: output)
    sink.onTermination = { _ in lifetime.stop() }
    defer { sink.finish() }
    try await stream.startCapture()
    // Install after startup so stopCapture cannot race a pending startCapture.
    // Cancellation during synchronous OCR must not wait for the next iterator read.
    try await withTaskCancellationHandler {
      try Task.checkCancellation()
      try await consume(frames)
      try Task.checkCancellation()
    } onCancel: {
      sink.finish()
    }
  }
}

// The sequence's single termination callback owns teardown. Retain the delegate
// through stop completion even when the caller has already discarded the sequence.
private struct CaptureLifetime: @unchecked Sendable {
  let stream: SCStream
  let output: DisplayOutput

  func stop() {
    stream.stopCapture { _ in
      try? self.stream.removeStreamOutput(self.output, type: .screen)
    }
  }
}

// ScreenCaptureKit serializes sample callbacks on our queue. Only these callbacks touch
// the sequence counter. The delegate may finish the thread-safe continuation concurrently.
private final class DisplayOutput: NSObject, SCStreamOutput, SCStreamDelegate {
  private let sink: AsyncThrowingStream<Frame, Error>.Continuation
  private let context = CIContext(options: [.cacheIntermediates: false])
  private var sequence = 0

  init(sink: AsyncThrowingStream<Frame, Error>.Continuation) {
    self.sink = sink
  }

  func stream(_ stream: SCStream, didStopWithError error: Error) {
    sink.finish(throwing: error)
  }

  func stream(
    _ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType
  ) {
    guard type == .screen, sample.isValid,
      let attachments = CMSampleBufferGetSampleAttachmentsArray(
        sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
      let info = attachments.first, let raw = info[.status] as? Int,
      let status = SCFrameStatus(rawValue: raw)
    else { return }
    switch status {
    case .stopped:
      sink.finish()
      return
    case .blank, .suspended:
      sink.finish(
        throwing: Failure("Display capture suspended. Restart when the display is available."))
      return
    case .started, .complete:
      break
    default:
      return
    }
    guard let buffer = sample.imageBuffer else { return }

    // Include WindowServer and callback queue delay when checking a frame's age.
    var captured = ContinuousClock.now
    if let ticks = info[.displayTime] as? UInt64, ticks != 0 {
      let displayed = CMClockMakeHostTimeFromSystemUnits(ticks)
      let delay = CMClockGetTime(CMClockGetHostTimeClock()) - displayed
      if delay.seconds.isFinite, delay.seconds > 0 {
        captured -= .seconds(delay.seconds)
      }
    }
    let image = CIImage(cvPixelBuffer: buffer)
    guard let snapshot = context.createCGImage(image, from: image.extent) else {
      sink.finish(throwing: Failure("Could not convert the screen frame"))
      return
    }
    sequence += 1
    sink.yield(Frame(id: sequence, captured: captured, image: snapshot))
  }
}
