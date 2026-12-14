import CoreGraphics
import Foundation
import ScreenCaptureKit
import Vision

struct Frame: Sendable {
  let id: Int
  let captured: ContinuousClock.Instant
  let image: CGImage?
}

struct Capture {
  let display: SCDisplay
  let excluded: [SCRunningApplication]

  static func mainDisplay() async throws -> Capture {
    let content = try await SCShareableContent.excludingDesktopWindows(
      false, onScreenWindowsOnly: true)
    guard let display = content.displays.first(where: { $0.displayID == CGMainDisplayID() })
    else { throw Failure("Main display unavailable") }
    let excluded = content.applications.filter { $0.processID == getpid() }
    if excluded.isEmpty
      && (Bundle.main.bundleURL.pathExtension == "app" || CommandLine.arguments.contains("--app"))
    {
      throw Failure("Cannot exclude OpenSkyDive from capture. Try again with the window visible.")
    }
    return Capture(display: display, excluded: excluded)
  }

  func screenshot() async throws -> CGImage {
    let config = SCStreamConfiguration()
    config.width = display.width
    config.height = display.height
    config.showsCursor = false
    let filter = SCContentFilter(
      display: display, excludingApplications: excluded, exceptingWindows: [])
    return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
  }
}

struct Failure: LocalizedError, CustomStringConvertible {
  let description: String
  var errorDescription: String? { description }
  init(_ message: String) { description = message }
}

enum Detection: Equatable, Sendable {
  case found(CGRect)
  case missing
  case ambiguous(Int)
  case stale

  var summary: String {
    switch self {
    case .found(let rect): return "Target at (\(Int(rect.midX)), \(Int(rect.midY)))"
    case .missing: return "No exact match"
    case .ambiguous(let count): return "\(count) matches · choose a unique label"
    case .stale: return "Skipped stale frame"
    }
  }

  func checked(age: Duration) -> Detection {
    age >= .milliseconds(500) ? .stale : self
  }
}

protocol Grounder: Sendable {
  func locate(_ target: String, in image: CGImage) throws -> Detection
}

struct VisionGrounder: Grounder {
  func locate(_ target: String, in image: CGImage) throws -> Detection {
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .fast
    request.usesLanguageCorrection = false
    try VNImageRequestHandler(cgImage: image).perform([request])
    let matches = (request.results ?? []).filter {
      $0.topCandidates(1).first?.string.localizedCaseInsensitiveCompare(target) == .orderedSame
    }
    if matches.isEmpty { return .missing }
    guard matches.count == 1 else { return .ambiguous(matches.count) }
    let box = matches[0].boundingBox
    return .found(
      CGRect(
        x: box.minX * CGFloat(image.width), y: (1 - box.maxY) * CGFloat(image.height),
        width: box.width * CGFloat(image.width), height: box.height * CGFloat(image.height)))
  }
}

func milliseconds(_ time: Duration) -> Int {
  let parts = time.components
  return Int(parts.seconds * 1000 + parts.attoseconds / 1_000_000_000_000_000)
}
