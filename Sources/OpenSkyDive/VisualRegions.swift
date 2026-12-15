import CoreGraphics
import Foundation

/// Purely visual hints for colored objects and selection frames. There is no
/// implication that an object can be clicked or that it performs a given action.
enum VisualRegions {
  struct Region: Sendable, Equatable {
    let name: String
    /// Normalized image coordinates with the origin at the top left.
    let bounds: CGRect
  }

  typealias Pixel = SIMD4<UInt8>
  private static let longestSide = 512
  private static let maximumRegions = 16

  static func detect(in image: CGImage) -> [Region] {
    // Bound the solid shape search to a 512² thumbnail. Thin outlines and
    // arrowheads can disappear here, so inspect these at capture resolution.
    guard let thumbnail = render(image, longestSide: longestSide) else { return [] }
    let shapes = thumbnail.regions()
    guard !Task.isCancelled else { return [] }
    guard shapes.count < maximumRegions, min(image.width, image.height) >= 64 else {
      return shapes
    }
    let full =
      max(image.width, image.height) <= longestSide
      ? thumbnail : render(image, longestSide: 1280)
    guard let raster = full else { return Task.isCancelled ? [] : shapes }
    let handles = shapes.count + 8 <= maximumRegions ? raster.selectionHandles() : []
    let remaining = maximumRegions - shapes.count - handles.count
    let arrows = remaining > 0 ? raster.arrows() : []
    guard !Task.isCancelled else { return [] }
    return shapes + handles + (arrows.count <= remaining ? arrows : [])
  }

  private static func render(_ image: CGImage, longestSide: Int) -> Raster? {
    guard !Task.isCancelled, !image.isMask, image.width > 0, image.height > 0,
      let space = CGColorSpace(name: CGColorSpace.sRGB)
    else { return nil }
    let scale = min(1, Double(longestSide) / Double(max(image.width, image.height)))
    let width = Int((Double(image.width) * scale).rounded())
    let height = Int((Double(image.height) * scale).rounded())
    guard min(width, height) >= 16 else { return nil }
    var pixels = [Pixel](repeating: .zero, count: width * height)
    let rendered = pixels.withUnsafeMutableBytes { bytes in
      guard
        let context = CGContext(
          data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8,
          bytesPerRow: width * 4, space: space,
          bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue
            | CGImageAlphaInfo.premultipliedLast.rawValue)
      else { return false }
      context.setBlendMode(.copy)
      context.interpolationQuality = .low
      context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
      return true
    }
    guard rendered else { return nil }
    return Raster(pixels: pixels, width: width, height: height)
  }

  struct Raster {
    let pixels: [Pixel]
    let width: Int
    let height: Int

    // Compare each candidate with a fixed seed. A chain of small changes across
    // a gradient must not join a whole illustration into a single shape.
    func close(_ pixel: Pixel, to seed: Pixel, tolerance: Int = 14) -> Bool {
      pixel.w >= 240 && abs(Int(pixel.x) - Int(seed.x)) <= tolerance
        && abs(Int(pixel.y) - Int(seed.y)) <= tolerance
        && abs(Int(pixel.z) - Int(seed.z)) <= tolerance
    }

    private func flatSeed(at index: Int) -> Bool {
      let p = pixels[index]
      let high = Int(max(p.x, p.y, p.z))
      let low = Int(min(p.x, p.y, p.z))
      return p.w >= 240 && high >= 80 && high - low >= max(45, high / 4)
        && close(pixels[index - 2], to: p, tolerance: 5)
        && close(pixels[index + 2], to: p, tolerance: 5)
        && close(pixels[index - width * 2], to: p, tolerance: 5)
        && close(pixels[index + width * 2], to: p, tolerance: 5)
    }

    func regions() -> [Region] {
      var visited = [Bool](repeating: false, count: pixels.count)
      var queue = [Int]()
      var result = [Region]()
      // A 4-pixel sampling grid finds the interior of any supported shape. A
      // flood then uses native thumbnail pixels for an accurate bounding box.
      for y in stride(from: 2, to: height - 2, by: 4) {
        guard !Task.isCancelled else { return [] }
        for x in stride(from: 2, to: width - 2, by: 4) {
          let origin = y * width + x
          guard !visited[origin], flatSeed(at: origin) else { continue }
          let seed = pixels[origin]
          var left = x
          var right = x
          var top = y
          var bottom = y
          queue.removeAll(keepingCapacity: true)
          func add(_ index: Int) {
            if !visited[index] && close(pixels[index], to: seed) {
              visited[index] = true
              queue.append(index)
            }
          }
          add(origin)
          var cursor = 0
          while cursor < queue.count {
            if cursor & 4095 == 4095, Task.isCancelled { return [] }
            let index = queue[cursor]
            cursor += 1
            let row = index / width
            let column = index - row * width
            left = min(left, column)
            right = max(right, column)
            top = min(top, row)
            bottom = max(bottom, row)
            if column > 0 { add(index - 1) }
            if column + 1 < width { add(index + 1) }
            if row > 0 { add(index - width) }
            if row + 1 < height { add(index + width) }
          }
          let box = CGRect(x: left, y: top, width: right - left + 1, height: bottom - top + 1)
          if let region = classify(box, component: queue, seed: seed) {
            result.append(region)
            // Don't return an arbitrary subset of a crowded grid of swatches.
            if result.count > maximumRegions { return [] }
          }
        }
      }
      guard !Task.isCancelled else { return [] }
      return result.sorted { ($0.bounds.minY, $0.bounds.minX) < ($1.bounds.minY, $1.bounds.minX) }
    }

    private func classify(_ box: CGRect, component: [Int], seed: Pixel) -> Region? {
      let short = min(box.width, box.height)
      let long = max(box.width, box.height)
      let area = box.width * box.height
      guard short >= 12, long <= 4 * short, area <= CGFloat(pixels.count) * 0.28,
        box.minX >= 2, box.minY >= 2, box.maxX <= CGFloat(width - 2),
        box.maxY <= CGFloat(height - 2)
      else { return nil }
      // Antialiased edges reduce a small disk's ideal pi/4 fill ratio.
      // Only nearly solid boxes qualify as rectangles.
      let filled = CGFloat(component.count) / area
      let square = long - short <= max(1, short * 0.075)
      let round = square && (0.66...0.84).contains(filled)
      guard round || filled >= 0.965, fits(box, seed: seed, round: round) else { return nil }
      if round && !disk(box, component: component, seed: seed) { return nil }
      let shape = round ? "circle" : (square ? "square" : "rectangle")
      return Region(
        name: "\(colorName(seed)) \(shape)",
        bounds: CGRect(
          x: box.minX / CGFloat(width), y: box.minY / CGFloat(height),
          width: box.width / CGFloat(width), height: box.height / CGFloat(height)))
    }

    // A regular polygon can have the fill ratio of a circle. Around the actual
    // centroid of a solid disk, all matching pixels should fall closer than
    // all nonmatching pixels, allowing a fraction of a pixel for resampling.
    private func disk(_ box: CGRect, component: [Int], seed: Pixel) -> Bool {
      var xSum = 0
      var ySum = 0
      for index in component {
        xSum += index % width
        ySum += index / width
      }
      let centerX = CGFloat(xSum) / CGFloat(component.count)
      let centerY = CGFloat(ySum) / CGFloat(component.count)
      var furthestInside: CGFloat = 0
      var nearestOutside: CGFloat = .infinity
      for y in (Int(box.minY) - 1)...Int(box.maxY) {
        for x in (Int(box.minX) - 1)...Int(box.maxX) {
          let dx = CGFloat(x) - centerX
          let dy = CGFloat(y) - centerY
          let squared = dx * dx + dy * dy
          if close(pixels[y * width + x], to: seed) {
            furthestInside = max(furthestInside, squared)
          } else {
            nearestOutside = min(nearestOutside, squared)
          }
        }
      }
      let tolerance = min(0.60, max(0.16, box.width * 0.016))
      return sqrt(furthestInside) - sqrt(nearestOutside) <= tolerance
    }

    // A bounding box and fill ratio alone also fit glyphs and some polygons.
    // Require a solid center, a matching outline, and contrast just outside it.
    private func fits(_ box: CGRect, seed: Pixel, round: Bool) -> Bool {
      func sample(_ x: CGFloat, _ y: CGFloat) -> Pixel {
        pixels[Int(y) * width + Int(x)]
      }
      guard close(sample(box.midX, box.midY), to: seed) else { return false }
      var interior = 0
      var exterior = 0
      for ray in rays {
        let scale = round ? 1 : max(abs(ray.x), abs(ray.y))
        let dx = ray.x / scale
        let dy = ray.y / scale
        let inner = sample(
          box.midX + dx * (box.width / 2 - 1.5),
          box.midY + dy * (box.height / 2 - 1.5))
        let outer = sample(
          box.midX + dx * (box.width / 2 + 1.5),
          box.midY + dy * (box.height / 2 + 1.5))
        if close(inner, to: seed) { interior += 1 }
        if !close(outer, to: seed, tolerance: 38) { exterior += 1 }
      }
      return interior >= rays.count - 2 && exterior >= rays.count - 2
    }
  }

  private static let rays = (0..<24).map { index in
    let angle = CGFloat(index) * .pi / 12
    return CGPoint(x: cos(angle), y: sin(angle))
  }

  static func colorName(_ pixel: Pixel) -> String {
    let r = Int(pixel.x)
    let g = Int(pixel.y)
    let b = Int(pixel.z)
    let high = max(r, g, b)
    let range = high - min(r, g, b)
    let hue: Int
    if high == r {
      hue = (360 + 60 * (g - b) / range) % 360
    } else if high == g {
      hue = 120 + 60 * (b - r) / range
    } else {
      hue = 240 + 60 * (r - g) / range
    }
    switch hue {
    case 15..<43: return "orange"
    case 43..<69: return "yellow"
    case 69..<165: return "green"
    case 165..<194: return high > 175 ? "cyan" : "teal"
    case 194..<255: return "blue"
    case 255..<293: return "purple"
    case 293..<343: return "pink"
    default: return "red"
    }
  }
}
