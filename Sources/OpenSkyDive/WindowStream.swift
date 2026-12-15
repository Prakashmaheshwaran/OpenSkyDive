import AppKit
import CoreImage
import ScreenCaptureKit
import Vision
import os

/// A stream follows a single foreground window. No display or app-wide capture is used,
/// including when the window stops producing updates and a fresh still is needed.
@MainActor
final class WindowStream: NSObject {
  struct Label: Sendable {
    let text: String
    let bounds: CGRect
  }

  private var capture: WindowCapture?
  private var revision: UInt64 = 0
  private struct WatchBinding: Equatable {
    let owner: WindowContext.WindowIdentity
    let title: String
    let generation: UInt64
  }
  private var lastWatch: (binding: WatchBinding, text: WatchText)?

  override init() {
    super.init()
    NSWorkspace.shared.notificationCenter.addObserver(
      self, selector: #selector(applicationChanged),
      name: NSWorkspace.didActivateApplicationNotification,
      object: nil)
  }

  deinit {
    let last = capture
    Task { @MainActor in last?.stop() }
  }

  @objc private func applicationChanged() {
    if let capture, capture.pid != NSWorkspace.shared.frontmostApplication?.processIdentifier {
      stop()
    }
  }

  func stop() {
    revision &+= 1
    lastWatch = nil
    capture?.stop()
    capture = nil
  }

  /// Opt-in read-only history. Always acquire a fresh image, even when its
  /// text is identical. No action or review can request a cached observation.
  func watchFrame(
    pid: pid_t, frame: CGRect, owner: WindowContext.WindowIdentity, title: String
  ) async -> (CGImage, [Label])? {
    guard let image = await acquire(pid: pid, frame: frame, after: nil, watching: true),
      let capture, capture.pid == pid, capture.frame == frame, !capture.output.needsRestart
    else { return nil }
    let request = revision
    let binding = WatchBinding(owner: owner, title: title, generation: capture.output.generation)
    if lastWatch?.binding != binding { lastWatch = nil }
    let text = await WatchText.read(image, previous: lastWatch?.text)
    guard request == revision, !Task.isCancelled, !capture.output.needsRestart,
      capture.output.generation == binding.generation,
      Self.foregroundWindow(pid: pid, frame: frame) == capture.id, let text
    else { return nil }
    lastWatch = (binding, text)
    return (image, text.labels)
  }

  func image(
    pid: pid_t, frame: CGRect, after: ContinuousClock.Instant? = nil
  ) async -> CGImage? {
    await acquire(pid: pid, frame: frame, after: after, watching: false)
  }

  private func acquire(
    pid: pid_t, frame: CGRect, after: ContinuousClock.Instant?, watching: Bool
  ) async -> CGImage? {
    guard !Task.isCancelled else { return nil }
    guard let id = Self.foregroundWindow(pid: pid, frame: frame) else {
      stop()
      return nil
    }
    if capture?.id != id || capture?.pid != pid || capture?.frame != frame { stop() }
    revision &+= 1
    let request = revision
    defer {
      // A suspended stream gets the full first-frame window to resume. If it
      // never does, the next request must discover a new stream. A superseded
      // request must never tear down its replacement.
      if request == revision && (Task.isCancelled || capture?.output.needsRestart == true) {
        stop()
      }
    }

    // Recheck the foreground and identity after every suspension that can return pixels.
    // A newer request or an explicit stop also invalidates an in-flight discovery or still.
    func valid() -> Bool {
      guard request == revision, !Task.isCancelled, capture?.output.stopped != true,
        capture?.output.suspended != true
      else {
        return false
      }
      guard Self.foregroundWindow(pid: pid, frame: frame) == id else {
        stop()
        return false
      }
      return true
    }
    if capture == nil {
      guard let window = await Self.window(id: id, pid: pid, frame: frame), valid() else {
        return nil
      }
      capture = try? WindowCapture(window: window, pid: pid, frame: frame)
    }
    guard let current = capture else { return nil }
    let deadline = ContinuousClock.now + .milliseconds(160)
    while request == revision, !current.output.stopped, !Task.isCancelled {
      let generation = current.output.generation
      if let sample = current.output.latest, Self.fresh(sample.time, after: after) {
        if let image = await sample.render(), current.accepts(image),
          current.output.generation == generation,
          Self.fresh(sample.time, after: after)
        {
          return valid() ? image : nil
        }
        break
      }
      // Adapted from Freefall Capture.swift's idle heartbeat. An established
      // idle watch can immediately request a new still. Never re-date its
      // previous sample, including when ScreenCaptureKit omits idle events.
      if watching && current.output.watchNeedsStill { break }
      if ContinuousClock.now >= deadline { break }
      try? await Task.sleep(for: .milliseconds(8))
    }
    // An unchanged window can stay idle indefinitely. Never reuse a pre-action frame.
    let generation = current.output.generation
    guard valid(), after.map({ $0 <= .now }) ?? true,
      let image = await current.still(), valid(), current.accepts(image),
      current.output.generation == generation
    else { return nil }
    return image
  }

  private static func foregroundWindow(pid: pid_t, frame: CGRect) -> CGWindowID? {
    guard pid > 0, pid != getpid(), let front = NSWorkspace.shared.frontmostApplication,
      front.processIdentifier == pid,
      front.bundleIdentifier == nil || front.bundleIdentifier != Bundle.main.bundleIdentifier,
      CGPreflightScreenCaptureAccess(),
      let list = CGWindowListCopyWindowInfo(
        [.optionOnScreenOnly, .excludeDesktopElements],
        kCGNullWindowID) as? [[String: Any]]
    else { return nil }
    return identifier(pid: pid, frame: frame, in: list)
  }

  // AX bounds alone cannot disambiguate two overlapping windows with the same frame.
  nonisolated static func identifier(
    pid: pid_t, frame: CGRect, in list: [[String: Any]]
  ) -> CGWindowID? {
    guard !frame.isEmpty, !frame.isInfinite else { return nil }
    var match: CGWindowID?
    for info in list {
      guard info[kCGWindowOwnerPID as String] as? pid_t == pid,
        info[kCGWindowIsOnscreen as String] as? Bool != false,
        let id = info[kCGWindowNumber as String] as? CGWindowID, id != kCGNullWindowID,
        let bounds = info[kCGWindowBounds as String] as? NSDictionary,
        let rect = CGRect(dictionaryRepresentation: bounds),
        sameFrame(rect, frame)
      else { continue }
      guard match == nil else { return nil }
      match = id
    }
    return match
  }

  private nonisolated static func sameFrame(_ a: CGRect, _ b: CGRect) -> Bool {
    abs(a.minX - b.minX) < 1 && abs(a.minY - b.minY) < 1
      && abs(a.maxX - b.maxX) < 1 && abs(a.maxY - b.maxY) < 1
  }

  private nonisolated static func window(
    id: CGWindowID, pid: pid_t, frame: CGRect
  ) async -> sending SCWindow? {
    let content = try? await SCShareableContent.excludingDesktopWindows(
      true, onScreenWindowsOnly: true)
    return content?.windows.first {
      $0.windowID == id && $0.owningApplication?.processID == pid
        && $0.isOnScreen && sameFrame($0.frame, frame)
    }
  }

  nonisolated static func fresh(
    _ time: ContinuousClock.Instant, after: ContinuousClock.Instant?,
    now: ContinuousClock.Instant = .now
  ) -> Bool {
    time <= now && now - time < .milliseconds(250) && (after.map { time > $0 } ?? true)
  }

  nonisolated static func configuration(frame: CGRect, pixelScale: CGFloat) -> SCStreamConfiguration
  {
    let scale = min(max(1, pixelScale), 1280 / max(frame.width, frame.height))
    let config = SCStreamConfiguration()
    config.width = max(1, Int((frame.width * scale).rounded()))
    config.height = max(1, Int((frame.height * scale).rounded()))
    config.scalesToFit = true
    config.preservesAspectRatio = true
    config.colorSpaceName = CGColorSpace.sRGB
    config.ignoreShadowsSingleWindow = true
    config.ignoreGlobalClipSingleWindow = true
    if #available(macOS 14.2, *) { config.includeChildWindows = false }
    config.capturesAudio = false
    if #available(macOS 15, *) { config.captureMicrophone = false }
    config.showsCursor = false
    config.minimumFrameInterval = CMTime(value: 1, timescale: 30)
    config.queueDepth = 3
    return config
  }

  /// Only a completed recognition pass may return an empty list. A failed or
  /// incomplete pass cannot establish that the image is safe to share.
  nonisolated static func text(in image: CGImage, refining: Bool = false) async -> [Label]? {
    guard let first = recognize(image, level: .fast) else { return nil }
    guard refining, !first.contains(where: { WindowContext.isSensitive($0.text) }) else {
      return first
    }
    // On a canvas, the fast recognizer often merges neighboring labels. Both
    // passes see exactly the same pixels. A sensitive first pass or failed
    // second pass must never be erased by a less restrictive interpretation.
    return recognize(image, level: .accurate)
  }

  private nonisolated static func recognize(
    _ image: CGImage, level: VNRequestTextRecognitionLevel
  ) -> [Label]? {
    guard !Task.isCancelled else { return nil }
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = level
    request.usesLanguageCorrection = false
    do {
      try VNImageRequestHandler(cgImage: image).perform([request])
    } catch { return nil }
    guard !Task.isCancelled, let results = request.results else { return nil }
    var labels = [Label]()
    for observation in results {
      guard !Task.isCancelled, let text = observation.topCandidates(1).first?.string,
        !text.isEmpty
      else { return nil }
      let box = observation.boundingBox
      let bounds = CGRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height)
        .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
      guard !bounds.isEmpty else { return nil }
      labels.append(Label(text: text, bounds: bounds))
    }
    return labels
  }

  /// Compare the reviewed control in sRGB, allowing small color conversion differences.
  /// Ignore animations elsewhere in the window. Both points and crops start at top left.
  nonisolated static func matches(
    _ before: CGImage, _ after: CGImage, near point: CGPoint
  ) -> Bool {
    guard before.width == after.width, before.height == after.height,
      (0...1).contains(point.x), (0...1).contains(point.y)
    else { return false }
    let size = CGRect(x: 0, y: 0, width: before.width, height: before.height)
    let crop = CGRect(
      x: floor(point.x * size.width) - 48, y: floor(point.y * size.height) - 32,
      width: 96, height: 64
    ).intersection(size)
    guard let a = pixels(before, in: crop), let b = pixels(after, in: crop) else { return false }
    var changed = 0
    for offset in stride(from: 0, to: a.count, by: 4) {
      for i in offset..<(offset + 4) where abs(Int(a[i]) - Int(b[i])) > 12 {
        changed += 1
        if abs(Int(a[i]) - Int(b[i])) > 48 || changed >= 6 { return false }
        break
      }
    }
    return true
  }

  private nonisolated static func pixels(_ image: CGImage, in crop: CGRect) -> [UInt8]? {
    let width = Int(crop.width)
    let height = Int(crop.height)
    guard let region = image.cropping(to: crop), let space = CGColorSpace(name: CGColorSpace.sRGB),
      let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8,
        bytesPerRow: width * 4, space: space,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
      let data = context.data
    else { return nil }
    context.setBlendMode(.copy)
    context.draw(region, in: CGRect(origin: .zero, size: crop.size))
    return Array(
      UnsafeBufferPointer(
        start: data.assumingMemoryBound(to: UInt8.self),
        count: width * height * 4))
  }
}

@MainActor
private final class WindowCapture {
  let id: CGWindowID
  let pid: pid_t
  let frame: CGRect
  let output = WindowStreamOutput()
  private let filter: SCContentFilter
  private let config: SCStreamConfiguration
  private let stream: SCStream
  private var started = false

  init(window: SCWindow, pid: pid_t, frame: CGRect) throws {
    id = window.windowID
    self.pid = pid
    self.frame = frame
    filter = SCContentFilter(desktopIndependentWindow: window)
    config = WindowStream.configuration(frame: frame, pixelScale: CGFloat(filter.pointPixelScale))
    stream = SCStream(filter: filter, configuration: config, delegate: output)
    try stream.addStreamOutput(
      output, type: .screen,
      sampleHandlerQueue:
        DispatchQueue(label: "OpenSkyDive.window", qos: .userInitiated))
    stream.startCapture { @Sendable [self] error in
      Task { @MainActor in
        guard error == nil else {
          output.invalidate()
          return
        }
        started = true
        // Stop can arrive while ScreenCaptureKit is starting asynchronously.
        if output.stopped { stop() }
      }
    }
  }

  func stop() {
    output.invalidate()
    if started {
      started = false
      stream.stopCapture { @Sendable [self] _ in
        Task { @MainActor in try? stream.removeStreamOutput(output, type: .screen) }
      }
    }
  }

  func accepts(_ image: CGImage) -> Bool {
    image.width == config.width && image.height == config.height
  }

  func still() async -> CGImage? {
    await withCheckedContinuation { continuation in
      SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) { image, _ in
        continuation.resume(returning: image)
      }
    }
  }
}

/// Hold just the newest surface. Convert to a standalone CGImage only when requested.
final class WindowStreamOutput: NSObject, SCStreamOutput, SCStreamDelegate, Sendable {
  struct Sample: Sendable {
    let time: ContinuousClock.Instant
    let image: CIImage
    private static let context = CIContext(options: [.cacheIntermediates: false])

    func render() async -> CGImage? {
      Self.context.createCGImage(
        image, from: image.extent, format: .BGRA8,
        colorSpace: CGColorSpace(name: CGColorSpace.sRGB), deferred: false)
    }
  }

  private struct State: Sendable {
    var latest: Sample?
    var stopped = false
    var suspended = false
    var idle = false
    var generation: UInt64 = 0
  }

  private let state = OSAllocatedUnfairLock(initialState: State())
  var latest: Sample? { state.withLock { $0.latest } }
  var stopped: Bool { state.withLock { $0.stopped } }
  var suspended: Bool { state.withLock { $0.suspended } }
  var needsRestart: Bool { state.withLock { $0.stopped || $0.suspended } }
  var generation: UInt64 { state.withLock { $0.generation } }
  var watchNeedsStill: Bool {
    state.withLock { state in
      !state.stopped && !state.suspended
        && (state.idle || state.latest.map { !WindowStream.fresh($0.time, after: nil) } == true)
    }
  }

  func invalidate() {
    state.withLock { $0 = State(stopped: true) }
  }

  func stream(_ stream: SCStream, didStopWithError error: Error) { invalidate() }

  func stream(
    _ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType
  ) {
    if type == .screen { receive(sample) }
  }

  func receive(_ sample: CMSampleBuffer) {
    guard sample.isValid, !stopped,
      let attachments = CMSampleBufferGetSampleAttachmentsArray(
        sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
      let info = attachments.first, let raw = info[.status] as? Int,
      let status = SCFrameStatus(rawValue: raw)
    else { return }
    switch status {
    case .complete, .started: break
    case .idle:
      state.withLock { $0.idle = true }
      return
    case .suspended:
      // A single-window stream can start suspended and then send its first complete
      // frame. Drop the old surface and keep listening within the normal time limit.
      state.withLock {
        $0.latest = nil
        $0.suspended = true
        $0.idle = false
        $0.generation &+= 1
      }
      return
    default:
      invalidate()
      return
    }
    // WindowServer's display time includes queue delay. Callback time alone can make
    // a frame submitted before an input event appear to be newer than that input.
    guard let buffer = sample.imageBuffer, let ticks = info[.displayTime] as? UInt64,
      ticks != 0
    else {
      state.withLock { $0.latest = nil }
      return
    }
    let display = CMClockMakeHostTimeFromSystemUnits(ticks)
    let received = ContinuousClock.now
    let delay = (CMClockGetTime(CMClockGetHostTimeClock()) - display).seconds
    guard delay.isFinite, delay >= 0, delay < 0.25 else { return }
    let latest = Sample(time: received - .seconds(delay), image: CIImage(cvPixelBuffer: buffer))
    state.withLock { state in
      guard !state.stopped else { return }
      if let previous = state.latest, previous.time >= latest.time { return }
      state.suspended = false
      state.idle = false
      state.latest = latest
    }
  }
}
