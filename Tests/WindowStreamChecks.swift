import CoreGraphics
import CoreText
import Foundation
import ScreenCaptureKit

enum WindowStreamChecks {
  static func run() async throws {
    checkWindowIdentity()
    checkConfiguration()
    checkFreshness()
    try await checkSamples()
    try await checkImages()
    await checkWatchText()
  }

  private static func checkWindowIdentity() {
    let frame = CGRect(x: -770, y: 150, width: 720, height: 500)
    func window(_ id: UInt32, _ pid: pid_t, _ bounds: CGRect) -> [String: Any] {
      [
        kCGWindowOwnerPID as String: NSNumber(value: pid),
        kCGWindowNumber as String: NSNumber(value: id),
        kCGWindowBounds as String: bounds.dictionaryRepresentation,
      ]
    }
    let others = [
      window(1, 12, frame), window(2, 10, frame.offsetBy(dx: 1, dy: 0)),
      window(3, 10, frame.offsetBy(dx: 0, dy: -120)), window(4, 10, frame.insetBy(dx: 5, dy: 5)),
    ]
    let one = others + [window(5, 10, frame.offsetBy(dx: 0, dy: -0.5))]
    let ambiguous = one + [window(6, 10, frame)]
    var hidden = window(7, 10, frame)
    hidden[kCGWindowIsOnscreen as String] = false
    precondition(WindowStream.identifier(pid: 10, frame: frame, in: others) == nil)
    precondition(WindowStream.identifier(pid: 10, frame: frame, in: others + [hidden]) == nil)
    precondition(WindowStream.identifier(pid: 10, frame: frame, in: one) == 5)
    precondition(WindowStream.identifier(pid: 10, frame: frame, in: ambiguous) == nil)
    precondition(WindowStream.identifier(pid: 12, frame: frame, in: ambiguous) == 1)
    precondition(WindowStream.identifier(pid: 10, frame: .zero, in: [window(7, 10, .zero)]) == nil)
  }

  private static func checkConfiguration() {
    for (width, height, scale, expectedWidth, expectedHeight) in [
      (1920, 1080, 2, 1280, 720), (480, 720, 1, 480, 720),
      (600, 400, 2, 1200, 800), (600, 1200, 2, 640, 1280),
    ] {
      let config = WindowStream.configuration(
        frame: CGRect(x: 0, y: 0, width: width, height: height), pixelScale: CGFloat(scale))
      precondition(config.width == expectedWidth && config.height == expectedHeight)
      precondition(config.ignoreShadowsSingleWindow && config.preservesAspectRatio)
      precondition(config.ignoreGlobalClipSingleWindow && config.scalesToFit)
      precondition(!config.capturesAudio && !config.showsCursor)
      if #available(macOS 14.2, *) { precondition(!config.includeChildWindows) }
      if #available(macOS 15, *) { precondition(!config.captureMicrophone) }
    }
  }

  private static func checkFreshness() {
    let now = ContinuousClock.now
    let action = now - .milliseconds(70)
    precondition(WindowStream.fresh(now, after: nil, now: now))
    precondition(WindowStream.fresh(action + .milliseconds(1), after: action, now: now))
    precondition(!WindowStream.fresh(action, after: action, now: now))
    precondition(!WindowStream.fresh(action - .milliseconds(1), after: action, now: now))
    precondition(!WindowStream.fresh(now - .milliseconds(250), after: nil, now: now))
    precondition(!WindowStream.fresh(now + .milliseconds(1), after: nil, now: now))
  }

  private static func checkSamples() async throws {
    let output = WindowStreamOutput()
    precondition(!output.needsRestart && !output.watchNeedsStill)
    let firstBinding = output.generation
    try output.receive(sample(.suspended))
    precondition(output.generation != firstBinding && output.suspended)
    precondition(!output.stopped && output.latest == nil)
    try output.receive(sample(.idle))
    precondition(output.needsRestart && !output.watchNeedsStill)
    try output.receive(sample(.complete, age: 1))
    precondition(output.latest == nil && output.needsRestart)
    try output.receive(sample(.started, age: 0.1))
    precondition(!output.suspended && !output.needsRestart)
    guard let first = output.latest else { preconditionFailure("No first sample") }
    try output.receive(sample(.complete))
    guard let newest = output.latest else { preconditionFailure("No second sample") }
    precondition(newest.time > first.time)
    try output.receive(sample(.complete, age: 0.15))
    try output.receive(sample(.idle))
    precondition(output.watchNeedsStill && output.latest?.time == newest.time)
    let snapshot = await newest.render()
    precondition(snapshot?.width == 16 && snapshot?.height == 8)
    try output.receive(sample(.suspended))
    precondition(output.needsRestart && !output.stopped && output.latest == nil)
    try output.receive(sample(.complete))
    precondition(!output.suspended && output.latest != nil && !output.watchNeedsStill)
    try output.receive(sample(.blank))
    precondition(output.stopped && output.latest == nil && output.needsRestart)
    try output.receive(sample(.complete))
    precondition(output.latest == nil)
    let cancelled = WindowStreamOutput()
    try cancelled.receive(sample(.complete))
    cancelled.invalidate()
    try cancelled.receive(sample(.complete))
    precondition(cancelled.stopped && cancelled.latest == nil)
  }

  private static func checkWatchText() async {
    // Separate allocations with exactly matching rendered contents must hit.
    // A one-channel, single-level change anywhere must force new recognition.
    let now = ContinuousClock.now
    let image = VisualTimelineChecks.window(80, width: 901, height: 507).image!
    let copy = VisualTimelineChecks.window(80, width: 901, height: 507).image!
    let faint = VisualTimelineChecks.window(81, width: 901, height: 507).image!
    let tiny = VisualTimelineChecks.window(80, width: 901, height: 507, patch: 1).image!
    let previous = await WatchText.read(image, previous: nil, now: now) { _ in
      [.init(text: "Ready", bounds: CGRect(x: 0, y: 0, width: 1, height: 1))]
    }
    precondition(previous != nil)
    let same = await WatchText.read(copy, previous: previous, now: now + .seconds(3)) { _ in
      preconditionFailure("Repeated recognition for identical watch pixels")
    }
    precondition(same?.labels.first?.text == "Ready")
    for (frame, time) in [
      (tiny, now), (faint, now), (copy, now - .milliseconds(1)), (copy, now + .seconds(4)),
    ] {
      let refreshed = await WatchText.read(frame, previous: same, now: time) { _ in [] }
      precondition(refreshed?.labels.isEmpty == true)
    }
    let failed = await WatchText.read(tiny, previous: previous) { _ in nil }
    let sensitive = await WatchText.read(tiny, previous: previous) { _ in
      [.init(text: "API key", bounds: .zero)]
    }
    let rebound = await WatchText.read(copy, previous: nil) { _ in [] }
    precondition(failed == nil && sensitive == nil && rebound?.labels.isEmpty == true)
    let cancelled = await Task {
      withUnsafeCurrentTask { $0?.cancel() }
      return await WatchText.read(copy, previous: previous) { _ in [] }
    }.value
    precondition(cancelled == nil)
  }

  private static func sample(_ status: SCFrameStatus, age: Double = 0) throws -> CMSampleBuffer {
    var pixels: CVImageBuffer?
    var format: CMVideoFormatDescription?
    var sample: CMSampleBuffer?
    let time =
      CMClockGetTime(CMClockGetHostTimeClock()) - CMTime(seconds: age, preferredTimescale: 1000)
    var timing = CMSampleTimingInfo(
      duration: .invalid, presentationTimeStamp: time, decodeTimeStamp: .invalid)
    guard
      CVPixelBufferCreate(kCFAllocatorDefault, 16, 8, kCVPixelFormatType_32BGRA, nil, &pixels)
        == kCVReturnSuccess, let pixels,
      CMVideoFormatDescriptionCreateForImageBuffer(
        allocator: kCFAllocatorDefault,
        imageBuffer: pixels, formatDescriptionOut: &format) == noErr, let format,
      CMSampleBufferCreateReadyWithImageBuffer(
        allocator: kCFAllocatorDefault, imageBuffer: pixels,
        formatDescription: format, sampleTiming: &timing, sampleBufferOut: &sample) == noErr,
      let sample,
      let info =
        (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true)
        as? [NSMutableDictionary])?.first
    else { throw FixtureError.rendering }
    info[SCStreamFrameInfo.status] = status.rawValue
    info[SCStreamFrameInfo.displayTime] = CMClockConvertHostTimeToSystemUnits(time)
    return sample
  }

  private static func checkImages() async throws {
    let reviewed = try fixture()
    let changed = try fixture(marker: CGRect(x: 78, y: 38, width: 7, height: 7))
    let p = CGPoint(x: 0.2, y: 0.2)
    precondition(WindowStream.matches(reviewed, reviewed, near: p))
    precondition(!WindowStream.matches(reviewed, changed, near: p))
    precondition(WindowStream.matches(reviewed, changed, near: CGPoint(x: 0.2, y: 0.8)))
    precondition(!WindowStream.matches(reviewed, changed, near: CGPoint(x: 1.2, y: 0.5)))
    precondition(!WindowStream.matches(reviewed, changed, near: CGPoint(x: CGFloat.nan, y: 0.7)))
    let corner = try fixture(marker: CGRect(x: 396, y: 196, width: 4, height: 4))
    precondition(!WindowStream.matches(reviewed, corner, near: CGPoint(x: 1, y: 1)))
    precondition(WindowStream.matches(reviewed, corner, near: .zero))
    let resized = try fixture(width: 399)
    precondition(!WindowStream.matches(reviewed, resized, near: .zero))

    let cancelled = Task {
      withUnsafeCurrentTask { $0?.cancel() }
      return await WindowStream.text(in: reviewed)
    }
    let incomplete = await cancelled.value
    precondition(incomplete == nil)
    let blank = try fixture(blank: true)
    let empty = await WindowStream.text(in: blank)
    precondition(empty?.isEmpty == true)
    let refined = await WindowStream.text(in: reviewed, refining: true)
    precondition(refined?.contains { $0.text.localizedCaseInsensitiveContains("export") } == true)
    guard let labels = await WindowStream.text(in: reviewed),
      let label = labels.first(where: { $0.text.lowercased().contains("export") })
    else {
      preconditionFailure("Expected Vision to read the synthetic Export label")
    }
    precondition(CGRect(x: 0, y: 0, width: 1, height: 1).contains(label.bounds))
    precondition(label.bounds.midY < 0.5 && label.bounds.midX < 0.5)
  }

  private enum FixtureError: Error { case rendering }

  // Synthetic pixels only. No permission, window enumeration, or live capture is needed.
  private static func fixture(width: Int = 400, marker: CGRect? = nil, blank: Bool = false) throws
    -> CGImage
  {
    guard
      let ctx = CGContext(
        data: nil, width: width, height: 200, bitsPerComponent: 8,
        bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { throw FixtureError.rendering }
    ctx.setFillColor(CGColor(gray: 1, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: 200))
    let string = NSAttributedString(
      string: "Export",
      attributes: [
        NSAttributedString.Key(kCTFontAttributeName as String):
          CTFontCreateWithName("Helvetica-Bold" as CFString, 34, nil),
        NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(
          gray: 0, alpha: 1),
      ])
    ctx.textPosition = CGPoint(x: 24, y: 140)
    if !blank { CTLineDraw(CTLineCreateWithAttributedString(string), ctx) }
    if let marker {
      ctx.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
      ctx.fill(
        CGRect(x: marker.minX, y: 200 - marker.maxY, width: marker.width, height: marker.height))
    }
    guard let image = ctx.makeImage() else { throw FixtureError.rendering }
    return image
  }
}
