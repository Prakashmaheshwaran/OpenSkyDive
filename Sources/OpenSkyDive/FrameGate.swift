// Adapted from Freefall's app/Sources/FreefallClient/FrameGate.swift and
// Capture.swift at dc2e9f454c8125ddbcc7c9828c68d53159d7dcc0.
// https://github.com/walidboulanouar/freefall
// Copyright (c) 2026 Freefall contributors. MIT license.

import CoreGraphics
import CryptoKit
import Foundation

/// Sample luma at cell centers to locate likely changes cheaply. The watch
/// timeline uses this to choose where to look first, never to certify equality.
struct FrameGate: Sendable {
  private static let cols = 256, rows = 160
  private let grid: [UInt8]
  private let width: Int
  private let height: Int

  /// The timeline draws opaque 8-bit RGBX, so the red and blue weights
  /// are swapped from Freefall's native BGRA capture.
  init?(rgbx bytes: UnsafeRawBufferPointer, width: Int, height: Int, bytesPerRow: Int) {
    guard width > 0, height > 0, width <= bytesPerRow / 4,
      height <= bytes.count / bytesPerRow, let base = bytes.baseAddress
    else { return nil }
    self.width = width
    self.height = height
    let cols = min(width, Self.cols)
    let rows = min(height, Self.rows)
    var out = [UInt8](repeating: 0, count: cols * rows)
    let p = base.assumingMemoryBound(to: UInt8.self)
    let xs = (0..<cols).map { min(width - 1, ($0 * width + width / 2) / cols) * 4 }
    for r in 0..<rows {
      let row = p + min(height - 1, (r * height + height / 2) / rows) * bytesPerRow
      for c in 0..<cols {
        let o = xs[c]
        out[r * cols + c] = UInt8(
          (Int(row[o]) * 77 + Int(row[o + 1]) * 150 + Int(row[o + 2]) * 29) >> 8)
      }
    }
    grid = out
  }

  /// Outward rounding covers at least one real pixel, even in tiny windows.
  func changedRegion(from previous: Self, threshold: Int = 6) -> CGRect? {
    guard width == previous.width, height == previous.height else {
      return CGRect(x: 0, y: 0, width: width, height: height)
    }
    let cols = min(width, Self.cols)
    let rows = min(height, Self.rows)
    var minC = cols
    var minR = rows
    var maxC = -1
    var maxR = -1
    for i in grid.indices where abs(Int(grid[i]) - Int(previous.grid[i])) > threshold {
      let r = i / cols
      let c = i % cols
      minC = min(minC, c)
      maxC = max(maxC, c)
      minR = min(minR, r)
      maxR = max(maxR, r)
    }
    guard maxC >= 0 else { return nil }
    let cw = Double(width) / Double(cols)
    let rh = Double(height) / Double(rows)
    let x = floor(Double(minC) * cw)
    let y = floor(Double(minR) * rh)
    return CGRect(
      x: x, y: y, width: ceil(Double(maxC + 1) * cw) - x,
      height: ceil(Double(maxR + 1) * rh) - y)
  }
}

/// WindowStream owns one of these only during an explicit image watch.
/// Retain a digest and vetted OCR, never raw pixels or a capture surface.
/// A sparse luma grid cannot prove that no new sensitive text has appeared.
struct WatchText: Sendable {
  private struct Pixels: Sendable, Equatable {
    let width: Int
    let height: Int
    let layout: CGBitmapInfo
    let digest: SHA256.Digest

    init?(_ image: CGImage) {
      width = image.width
      height = image.height
      layout = image.bitmapInfo
      let stride = image.bytesPerRow
      guard (1...1280).contains(width), (1...1280).contains(height),
        !image.isMask, image.bitsPerPixel == 32, image.bitsPerComponent == 8,
        image.colorSpace?.name == CGColorSpace.sRGB, image.decode == nil, stride >= width * 4,
        let data = image.dataProvider?.data, stride <= Int.max / height,
        CFDataGetLength(data) == height * stride,
        let base = CFDataGetBytePtr(data)
      else { return nil }
      defer { withExtendedLifetime(data) {} }
      var hash = SHA256()
      if stride == width * 4 {
        hash.update(bufferPointer: UnsafeRawBufferPointer(start: base, count: stride * height))
      } else {
        // Skip only row padding, which may differ even in a static window.
        for y in 0..<height {
          hash.update(
            bufferPointer: UnsafeRawBufferPointer(start: base + y * stride, count: width * 4))
        }
      }
      digest = hash.finalize()
    }
  }

  let labels: [WindowStream.Label]
  private let pixels: Pixels?
  private let recognized: ContinuousClock.Instant

  static func read(
    _ image: CGImage, previous: Self?, now: ContinuousClock.Instant = .now,
    recognize: @Sendable (CGImage) async -> [WindowStream.Label]? = {
      await WindowStream.text(in: $0)
    }
  ) async -> Self? {
    guard !Task.isCancelled else { return nil }
    let pixels = Pixels(image)
    guard !Task.isCancelled else { return nil }
    if let pixels, let previous, previous.pixels == pixels,
      previous.recognized <= now, now - previous.recognized < .seconds(4)
    {
      // Do not extend the OCR lifetime on a cache hit.
      return previous
    }
    guard let labels = await recognize(image), !Task.isCancelled,
      !labels.contains(where: { WindowContext.isSensitive($0.text) })
    else { return nil }
    return Self(labels: labels, pixels: pixels, recognized: now)
  }
}
