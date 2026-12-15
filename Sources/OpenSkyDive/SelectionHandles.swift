import CoreGraphics

extension VisualRegions.Raster {
  private typealias Pixel = VisualRegions.Pixel

  private struct Square {
    let x, y, size: Int
    let stroke: Pixel
  }

  /// An opaque, light square with a colored outline is weak evidence on its
  /// own. Require all eight squares on one continuous, thin rectangular frame.
  /// These are tentative image landmarks, never additional AX controls.
  func selectionHandles() -> [VisualRegions.Region] {
    guard min(width, height) >= 64 else { return [] }
    var squares = [Square]()
    for y in stride(from: 4, to: height - 4, by: 2) {
      guard !Task.isCancelled else { return [] }
      for x in 4..<(width - 4) {
        let index = y * width + x
        let stroke = pixels[index - 1]
        guard min(stroke.x, stroke.y, stroke.z) < 215, stroke.w >= 240,
          max(stroke.x, stroke.y, stroke.z) - min(stroke.x, stroke.y, stroke.z) >= 40,
          light(index), let square = square(start: x, row: y)
        else { continue }
        squares.append(square)
        // A dense grid of icons is both ambiguous and expensive to match.
        if squares.count > 32 { return [] }
      }
    }
    guard squares.count >= 8 else { return [] }
    var result = [VisualRegions.Region]()
    for first in squares {
      guard !Task.isCancelled else { return [] }
      let compatible = squares.filter {
        abs(first.size - $0.size) <= 2 && close($0.stroke, to: first.stroke, tolerance: 65)
      }
      for last in compatible
      where min(last.x - first.x, last.y - first.y) >= max(40, first.size * 5) {
        let frame = compatible.filter {
          (first.x - 2...last.x + 2).contains($0.x) && (first.y - 2...last.y + 2).contains($0.y)
        }
        guard frame.count == 8, let handles = grid(from: first, to: last, squares: frame) else {
          continue
        }
        guard result.isEmpty else { return [] }  // Two selections have ambiguous corners.
        result = handles
      }
    }
    return result
  }

  private func light(_ index: Int) -> Bool {
    let color = pixels[index]
    return color.w >= 240 && min(color.x, color.y, color.z) > 226
  }

  // Search a bounded white run and its perpendicular bisector. Only the
  // sampled row nearest the center of the square may contribute a candidate.
  private func square(start x: Int, row y: Int) -> Square? {
    var end = x + 1
    while end < width - 2 && end - x <= 24 && light(y * width + end) { end += 1 }
    let size = end - x
    guard (4...24).contains(size), end < width - 2 else { return nil }
    let midX = (x + end) / 2
    var top = y
    var bottom = y + 1
    while top > 2 && y - top <= size && light((top - 1) * width + midX) { top -= 1 }
    while bottom < height - 2 && bottom - y <= size && light(bottom * width + midX) { bottom += 1 }
    let midY = (top + bottom) / 2
    guard top > 2, bottom < height - 2, abs(bottom - top - size) <= 2,
      midY - midY % 2 == y
    else { return nil }
    // A half-pixel alignment can blend the inside edge with the white fill.
    let edge = pixels[y * width + x - 1]
    let outer = pixels[y * width + x - 2]
    func contrast(_ p: Pixel) -> UInt8 { max(p.x, p.y, p.z) - min(p.x, p.y, p.z) }
    let stroke = contrast(outer) > contrast(edge) ? outer : edge
    guard stroke.w >= 240, contrast(stroke) >= 74 else { return nil }
    func outlined(_ index: Int, step: Int) -> Bool {
      close(pixels[index], to: stroke, tolerance: 65)
        || close(pixels[index + step], to: stroke, tolerance: 65)
    }
    // Sample off-center as well, excluding outlines of glyphs and rounded icons.
    for offset in [-size / 4, 0, size / 4] {
      let row = (midY + offset) * width
      let column = midX + offset
      guard light(row + column),
        outlined(row + x - 1, step: -1), outlined(row + end, step: 1),
        outlined((top - 1) * width + column, step: -width),
        outlined(bottom * width + column, step: width)
      else { return nil }
    }
    return Square(x: midX, y: midY, size: size, stroke: stroke)
  }

  private func grid(
    from start: Square, to end: Square, squares: [Square]
  ) -> [VisualRegions.Region]? {
    var handles = [VisualRegions.Region]()
    let columns = [start.x, (start.x + end.x) / 2, end.x]
    let rows = [start.y, (start.y + end.y) / 2, end.y]
    for (row, y) in rows.enumerated() {
      for (column, x) in columns.enumerated() where row != 1 || column != 1 {
        guard let square = squares.first(where: { abs($0.x - x) <= 1 && abs($0.y - y) <= 1 })
        else { return nil }
        let location = [["top", "", "bottom"][row], ["left", "", "right"][column]]
          .filter { !$0.isEmpty }.joined(separator: " ")
        let side = CGFloat(square.size)
        handles.append(
          .init(
            name: "potential \(location) resize handle",
            bounds: CGRect(
              x: (CGFloat(square.x) - side / 2) / CGFloat(width),
              y: (CGFloat(square.y) - side / 2) / CGFloat(height),
              width: side / CGFloat(width), height: side / CGFloat(height))))
      }
    }
    for index in 0...1 {
      for side in [0, 2] {
        guard
          connected(
            from: columns[index], to: columns[index + 1], axis: rows[side],
            vertical: false, anchor: start),
          connected(
            from: rows[index], to: rows[index + 1], axis: columns[side],
            vertical: true, anchor: start)
        else { return nil }
      }
    }
    return handles
  }

  /// Check both the stroke and the surrounding contrast. An unconnected
  /// grid of icons or holes in a solid panel must not become resize targets.
  private func connected(from start: Int, to end: Int, axis: Int, vertical: Bool, anchor: Square)
    -> Bool
  {
    let inset = anchor.size / 2 + 3
    guard axis >= 4, axis + 4 < (vertical ? width : height), end - start > inset * 2 else {
      return false
    }
    let step = vertical ? 1 : width
    let positions = (start + inset)..<(end - inset)
    var misses = 0
    var gap = 0
    for point in positions {
      let index = vertical ? point * width + axis : axis * width + point
      func matches(_ offset: Int) -> Bool {
        close(pixels[index + offset * step], to: anchor.stroke, tolerance: 64)
      }
      if !(matches(-1) || matches(0) || matches(1)) || matches(-4) || matches(4) {
        misses += 1
        gap += 1
        if gap > 2 || misses > positions.count / 12 { return false }
      } else {
        gap = 0
      }
    }
    return true
  }
}
