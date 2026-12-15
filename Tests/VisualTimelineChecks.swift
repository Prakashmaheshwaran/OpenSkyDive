import CoreGraphics
import Foundation

/// Only generated sRGB images and synthetic window descriptions. No capture.
enum VisualTimelineChecks {
  static func window(_ red: Int, width: Int = 96, height: Int = 64, patch: Int = 0)
    -> AgentScreen
  {
    let context = CGContext(
      data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
      space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    context.setFillColor(red: CGFloat(red) / 255, green: 0, blue: 0, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    if patch > 0 {
      context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
      context.fill(CGRect(x: 10, y: 10, width: patch, height: patch))
    }
    return AgentScreen(
      app: "Mock", title: "Status board", image: context.makeImage(),
      frame: CGRect(x: 8, y: 16, width: width, height: height))
  }

  private static func red(_ sheet: CGImage, at x: Int) -> Int {
    let bytes = sheet.dataProvider!.data!
    return withExtendedLifetime(bytes) {
      Int(CFDataGetBytePtr(bytes)![sheet.bytesPerRow * (sheet.height / 2) + x * 4])
    }
  }

  static func run() throws {
    checkFrameGate()
    let time = ContinuousClock.now
    let a = window(0)
    let b = window(80)
    let c = window(160)
    let d = window(240)
    var history = VisualTimeline()
    precondition(!history.hasSamples && history.comparison(endingAt: b, now: time) == nil)
    history.observe(a, now: time)
    precondition(history.hasSamples)
    precondition(history.comparison(endingAt: a, now: time) == nil)
    precondition(history.comparison(endingAt: window(3, patch: 1), now: time) == nil)
    precondition(history.comparison(endingAt: window(0, patch: 8), now: time) != nil)
    precondition(history.comparison(endingAt: b, now: time - .milliseconds(1)) == nil)
    precondition(history.comparison(endingAt: b, now: time + .seconds(12)) != nil)
    precondition(history.comparison(endingAt: b, now: time + .milliseconds(12001)) == nil)
    let pair = history.comparison(endingAt: b, now: time)!
    precondition(pair.width == 204 && pair.height == 64)
    precondition(pair.colorSpace?.name == CGColorSpace.sRGB)
    precondition(red(pair, at: 48) == 0 && red(pair, at: 156) == 80)
    precondition((1..<80).contains(red(pair, at: 102)))

    func reject(_ change: (inout AgentScreen) -> Void) {
      var bad = b
      change(&bad)
      precondition(history.comparison(endingAt: bad, now: time) == nil)
      var separated = history
      separated.observe(bad, now: time)
      precondition(separated.comparison(endingAt: c, now: time) == nil)
    }
    reject { $0.app = "Another" }
    reject { $0.title = "Other" }
    reject { $0.frame.origin.x += 1 }
    reject { $0.frame.size.height += 1 }
    reject { $0.frame = .zero }
    reject { $0.image = nil }
    reject { $0.image = window(80, width: 70).image }
    reject { $0.partial = true }
    reject { $0.canControl = false }
    reject { $0.directInput = false }
    reject { $0.limitation = "Unknown content" }
    reject { $0.title = "Passwords" }
    reject {
      $0.targets = [
        .init(
          source: .native(2), label: "Input", role: "SecureTextField", frame: .zero, canPress: false
        )
      ]
    }
    for source: AgentTarget.Source in [.native(0), .visual] {
      reject {
        $0.targets = [
          .init(source: source, label: "API key", role: "StaticText", frame: .zero, canPress: false)
        ]
      }
    }
    reject {
      $0.targets = [
        .init(
          source: .native(1), label: "Notes", role: "TextArea", frame: .zero,
          canPress: true, focused: false, editable: true)
      ]
    }

    history.observe(b, now: time + .seconds(1))
    let updated = history.comparison(endingAt: window(82), now: time + .seconds(2))!
    precondition(updated.width == pair.width && red(updated, at: 156) == 82)
    let flashed = history.comparison(endingAt: a, now: time + .seconds(2))!
    precondition([48, 156, 264].map { red(flashed, at: $0) } == [0, 80, 0])
    history.observe(c, now: time + .seconds(2))
    let limited = history.comparison(endingAt: d, now: time + .seconds(3))!
    precondition(limited.width == 312)
    precondition([48, 156, 264].map { red(limited, at: $0) } == [80, 160, 240])
    let expired = history.comparison(endingAt: d, now: time + .seconds(14))!
    precondition(expired.width == pair.width && red(expired, at: 48) == 160)
    var large = VisualTimeline()
    large.observe(window(0, width: 1200, height: 600), now: time)
    let wide = large.comparison(endingAt: window(80, width: 1200, height: 600), now: time)!
    precondition(wide.width == 1512 && wide.height == 375)
    large.observe(window(80, width: 1200, height: 600), now: time)
    let strip = large.comparison(endingAt: window(160, width: 1200, height: 600), now: time)!
    precondition(strip.width == 1524 && strip.height == 250)
    precondition([250, 762, 1274].map { red(strip, at: $0) } == [0, 80, 160])
  }

  // Adapted from Freefall app/Tests/FreefallClientTests/ClientTests.swift
  // (MIT, Copyright (c) 2026 Freefall contributors).
  private static func checkFrameGate() {
    let width = 872
    let height = 576
    let stride = width * 4 + 12
    var pixels = [UInt8](repeating: 240, count: stride * height)
    func gate() -> FrameGate {
      pixels.withUnsafeBytes {
        FrameGate(rgbx: $0, width: width, height: height, bytesPerRow: stride)!
      }
    }
    let blank = gate()
    pixels[width * 4] = 0  // ignored row padding
    precondition(gate().changedRegion(from: blank) == nil)
    for stroke in 0..<3 {
      for y in 130..<150 {
        for x in (60 + stroke * 8)..<(62 + stroke * 8) {
          let i = y * stride + x * 4
          pixels[i] = 20
          pixels[i + 1] = 20
          pixels[i + 2] = 20
        }
      }
    }
    let local = gate().changedRegion(from: blank)!
    precondition(local.intersects(CGRect(x: 60, y: 130, width: 18, height: 20)))
    precondition(local.width < 60 && local.height < 40)
    let invalid = pixels.withUnsafeBytes {
      FrameGate(rgbx: $0, width: width, height: height + 1, bytesPerRow: stride)
    }
    precondition(invalid == nil)

    // A blue/red substitution at equal luma is invisible to the grid. The
    // full comparison must still preserve A → B → A in chronological order.
    let time = ContinuousClock.now
    let a = window(29, width: 600, height: 440)
    var b = a
    let ctx = CGContext(
      data: nil, width: 600, height: 440, bitsPerComponent: 8, bytesPerRow: 600 * 4,
      space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    ctx.draw(a.image!, in: CGRect(x: 0, y: 0, width: 600, height: 440))
    ctx.setFillColor(red: 0, green: 0, blue: 77.0 / 255, alpha: 1)
    ctx.fill(CGRect(x: 540, y: 25, width: 32, height: 15))
    b.image = ctx.makeImage()
    var history = VisualTimeline()
    history.observe(a, now: time)
    history.observe(b, now: time + .seconds(1))
    let recent = history.ending(at: a, now: time + .seconds(2))
    precondition(recent?.frames.count == 3)
    precondition(recent?.changeLocations.contains("lower right") == true)
  }
}
