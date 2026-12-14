import Foundation
import CoreGraphics
import ScreenCaptureKit
import Vision

struct Frame: Sendable {
    let id: Int
    let captured: ContinuousClock.Instant
    let image: CGImage?
}

struct Capture {
    let display: SCDisplay

    static func mainDisplay() async throws -> Capture {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == CGMainDisplayID() })
        else { throw Failure("Main display unavailable") }
        return Capture(display: display)
    }

    func screenshot() async throws -> CGImage {
        let config = SCStreamConfiguration()
        config.width = display.width
        config.height = display.height
        config.showsCursor = false
        let filter = SCContentFilter(display: display, excludingWindows: [])
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }
}

struct Failure: Error, CustomStringConvertible {
    let description: String
    init(_ message: String) { description = message }
}

func locate(_ target: String, in image: CGImage) throws -> String {
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .fast
    request.usesLanguageCorrection = false
    try VNImageRequestHandler(cgImage: image).perform([request])
    let matches = (request.results ?? []).filter {
        $0.topCandidates(1).first?.string.localizedCaseInsensitiveCompare(target) == .orderedSame
    }
    guard matches.count == 1 else { return "skip (\(matches.count) matches)" }
    let box = matches[0].boundingBox
    let x = Int(box.midX * CGFloat(image.width))
    let y = Int((1 - box.midY) * CGFloat(image.height))
    return "would click (\(x), \(y))"
}

func decision(_ proposal: String, age: Duration) -> String {
    age >= .milliseconds(500) ? "skip (stale)" : proposal
}

func milliseconds(_ time: Duration) -> Int {
    let parts = time.components
    return Int(parts.seconds * 1000 + parts.attoseconds / 1_000_000_000_000_000)
}
