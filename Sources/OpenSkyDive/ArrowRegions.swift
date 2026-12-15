import CoreGraphics
import Foundation

extension VisualRegions.Raster {
  /// Follow sparse, high-contrast seeds in eight directions so diagonal strokes
  /// stay connected. Dense artwork exhausts the work budget and yields no hints.
  func arrows() -> [VisualRegions.Region] {
    guard min(width, height) > 48 else { return [] }
    var visited = [Bool](repeating: false, count: pixels.count)
    var queue = [Int]()
    var results = [VisualRegions.Region]()
    var budget = 64_000
    for y in stride(from: 5, to: height - 5, by: 2) {
      guard !Task.isCancelled else { return [] }
      for x in stride(from: 5 + (y % 5), to: width - 5, by: 6) {
        let i = y * width + x
        let seed = pixels[i]
        guard !visited[i], seed.w >= 240,
          max(seed.x, seed.y, seed.z) - min(seed.x, seed.y, seed.z) >= 86,
          (!close(pixels[i - 5], to: seed, tolerance: 70)
            && !close(pixels[i + 5], to: seed, tolerance: 70))
            || (!close(pixels[i - 5 * width], to: seed, tolerance: 70)
              && !close(pixels[i + 5 * width], to: seed, tolerance: 70))
        else { continue }
        queue.removeAll(keepingCapacity: true)
        queue.append(i)
        visited[i] = true
        var k = 0
        var clipped = false
        while k < queue.count {
          let p = queue[k]
          k += 1
          budget -= 1
          if budget < 0 || (k & 4095 == 4095 && Task.isCancelled) { return [] }
          if p < width || p >= pixels.count - width || p % width == 0 || p % width == width - 1 {
            clipped = true
            continue
          }
          for n in neighbors(of: p) {
            if !visited[n], close(pixels[n], to: seed, tolerance: 32) {
              visited[n] = true
              queue.append(n)
            }
          }
        }
        guard !clipped, (80...10_000).contains(queue.count) else { continue }
        if let result = arrow(queue, seed) ?? connector(queue, seed) { results.append(result) }
        if results.count > 8 { return [] }
      }
    }
    return results
  }

  private func neighbors(of p: Int) -> [Int] {
    [
      p - width - 1, p - width, p - width + 1, p - 1, p + 1, p + width - 1, p + width,
      p + width + 1,
    ]
  }

  /// Trace the stroke from the farthest pixel reached by the initial flood.
  /// Each new wave gives a cross section at one more pixel of path distance.
  /// Its center follows the line around bends, even when the two ends are close.
  private func connector(_ component: [Int], _ seed: VisualRegions.Pixel) -> VisualRegions.Region? {
    typealias Vector = SIMD2<Double>
    struct Section {
      let offset: Int
      let center: Vector
      let spread: Double
    }
    guard component.count >= 160, let root = component.last else { return nil }
    var pending = Set(component.dropLast())
    var ordered = [root]
    var sections = [Section]()
    var start = 0
    while start < ordered.count {
      let end = ordered.count
      guard end - start < 72, !Task.isCancelled else { return nil }
      var center = Vector.zero
      var low = Vector(repeating: .infinity)
      var high = Vector.zero
      for index in start..<end {
        let p = ordered[index]
        let x = Double(p % width)
        let y = Double(p / width)
        center += Vector(x, y)
        low = Vector(min(low.x, x), min(low.y, y))
        high = Vector(max(high.x, x), max(high.y, y))
        for n in neighbors(of: p) where pending.remove(n) != nil { ordered.append(n) }
      }
      sections.append(
        Section(
          offset: start, center: center / Double(end - start),
          spread: max(high.x - low.x, high.y - low.y)))
      start = end
    }

    let count = sections.count
    let thickness = Double(component.count) / Double(count)
    guard count >= 76, thickness < 13 else { return nil }
    let widthLimit = max(6, thickness * 2.1)
    // Compare the headings on either side. Require a sustained turn on
    // a narrow stretch, excluding turns within an open arrowhead or fork.
    let span = 20
    let reach = Double(span) * 0.75
    let bends = (28..<(count - 28)).filter { i in
      let a = sections[i].center - sections[i - span].center
      let b = sections[i + span].center - sections[i].center
      let aa = (a * a).sum()
      let bb = (b * b).sum()
      guard aa >= reach * reach, bb >= reach * reach else { return false }
      let cosine = (a * b).sum() / sqrt(aa * bb)
      return (-0.90...0.86).contains(cosine)
        && sections[(i - span)...(i + span)].allSatisfy { $0.spread < widthLimit }
    }
    guard let first = bends.first, let last = bends.last else { return nil }
    // Exactly one terminal span must pass all the straight-arrow checks.
    // A second head or a branching path leaves no unambiguous destination.
    let head = arrow(Array(ordered[..<sections[first].offset]), seed)
    let tail = arrow(Array(ordered[sections[last].offset...]), seed)
    if let head, tail == nil, sections[first...].allSatisfy({ $0.spread < widthLimit }) {
      return head
    }
    if let tail, head == nil, sections[..<last].allSatisfy({ $0.spread < widthLimit }) {
      return tail
    }
    return nil
  }

  private func arrow(_ indices: [Int], _ seed: VisualRegions.Pixel) -> VisualRegions.Region? {
    // Project the component onto its principal axis and the perpendicular.
    // The central strip estimates the shaft thickness at any rotation.
    typealias Vector = SIMD2<Double>
    let points = indices.map { Vector(Double($0 % width), Double($0 / width)) }
    let center = points.reduce(.zero, +) / Double(points.count)
    var xx = 0.0
    var yy = 0.0
    var xy = 0.0
    for p in points {
      let d = p - center
      xx += d.x * d.x
      yy += d.y * d.y
      xy += d.x * d.y
    }
    let angle = atan2(2 * xy, xx - yy) * 0.5
    let along = Vector(cos(angle), sin(angle))
    let across = Vector(-along.y, along.x)
    let profile = points.map { p -> Vector in
      let d = p - center
      return Vector((d * along).sum(), (d * across).sum())
    }
    let extent = profile.map(\.x)
    let start = extent.min()!
    let end = extent.max()!
    let length = end - start
    guard length >= 42 && length <= 1000 else { return nil }
    let middle = (start + end) / 2
    let core = profile.filter { abs($0.x - middle) < 0.18 * length }
    let thickness = Double(core.count) / (0.36 * length)
    guard (1.2...8).contains(thickness), core.allSatisfy({ abs($0.y) < thickness / 2 + 1.8 }) else {
      return nil
    }
    // Two matched wings must taper toward a single tip. Reject forks, dots,
    // double-ended connectors and diamond-shaped terminals.
    let upper = profile.max(by: { $0.y < $1.y })!
    let lower = profile.min(by: { $0.y < $1.y })!
    let sign = upper.x > middle ? 1.0 : -1.0
    let tip = sign > 0 ? end : start
    let depth = (tip - (upper.x + lower.x) / 2) * sign
    let radius = (upper.y - lower.y) / 2
    guard depth >= max(5, thickness * 2), depth < 0.28 * length,
      radius >= max(4, thickness * 1.35),
      (0.28...1.4).contains(radius / depth), abs(upper.x - lower.x) <= max(3, thickness),
      abs(upper.y + lower.y) <= max(2, 0.25 * radius)
    else { return nil }
    // Measure tolerance normal to the sloping edge of each wing. A steep
    // stroke projects to a wider band on the cross axis.
    let tolerance = thickness * hypot(1, radius / depth)
    for p in profile where abs(p.y) > thickness / 2 + 0.85 {
      let t = (tip - p.x) * sign
      // A rounded tip extends by half a stroke plus subpixel antialiasing.
      if t > depth + thickness / 2 + 0.75 || abs(p.y) > radius * t / depth + tolerance {
        return nil
      }
    }
    // Check the actual centerline and both wings against the source pixels.
    let head = center + tip * along
    let axis = along * sign
    func colored(_ p: Vector) -> Bool {
      let x = Int(p.x.rounded())
      let y = Int(p.y.rounded())
      return x > 0 && y > 0 && x < width - 1 && y < height - 1
        && close(pixels[y * width + x], to: seed, tolerance: 65)
    }
    for t in stride(from: thickness / 2 + 0.5, to: length - thickness / 2, by: 2) {
      if !colored(head - t * axis) { return nil }
    }
    for k in [0.45, 0.7, 0.9] {
      let base = head - axis * (depth * k)
      // The center of an antialiased edge cell may fall outside a filled
      // head. Sample the immediately adjacent interior as well.
      let edge = radius * k
      func matches(_ normal: Vector) -> Bool {
        colored(base + normal * edge)
          || colored(base + normal * max(1, edge - thickness * 0.38))
          || colored(base + normal * max(1, edge - 1.25))
      }
      guard matches(across), matches(-across) else { return nil }
    }
    let d = Int((atan2(axis.y, axis.x) * 4 / .pi).rounded())
    let direction = [
      "right", "down right", "down", "down left", "left", "up left", "up", "up right",
    ][(d + 8) % 8]
    let p = center + middle * along
    guard colored(p) else { return nil }
    let ink = pixels[Int(p.y.rounded()) * width + Int(p.x.rounded())]
    guard max(ink.x, ink.y, ink.z) - min(ink.x, ink.y, ink.z) >= 60 else { return nil }
    let bounds = CGRect(
      x: (p.x + 0.5 - thickness / 2) / Double(width),
      y: (p.y + 0.5 - thickness / 2) / Double(height),
      width: thickness / Double(width), height: thickness / Double(height))
    guard CGRect(x: 0, y: 0, width: 1, height: 1).contains(bounds) else { return nil }
    return .init(
      name: VisualRegions.colorName(ink) + " arrow pointing " + direction, bounds: bounds)
  }
}
