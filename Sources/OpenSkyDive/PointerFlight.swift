// Adapted from Freefall's FreefallClient/UI/Flight.swift and Theme.swift.
// Copyright (c) 2026 Freefall contributors. MIT License.
import Foundation

/// A short, self-contained flight in AppKit global points (Y up). The target is
/// already outlined and the cursor animation never gates approval or input.
struct PointerFlight {
  let start: CGPoint
  let control: CGPoint
  let end: CGPoint
  let duration: Double
  let frame: CGRect
  let heading: Double

  static func plan(
    from previous: CGPoint?, to arrow: PointerLayout.Arrow, in area: CGRect,
    avoiding obstacles: [CGRect], speed: ActionSpeed, reduceMotion: Bool
  ) -> Self? {
    guard !reduceMotion else { return nil }
    let t = CGPoint(x: arrow.frame.midX, y: arrow.frame.midY)
    let delay = speed.delay.components
    let budget = 0.85 * (Double(delay.seconds) + Double(delay.attoseconds) / 1e18)
    // Limit travel to the destination display and the time available. Never
    // sweep across display gaps or allocate a desktop-sized backing store.
    let reach = min(560, budget * 1500)
    var candidates: [CGPoint] = []
    if let previous, area.contains(previous) {
      let dx = previous.x - t.x
      let dy = previous.y - t.y
      let distance = hypot(dx, dy)
      guard distance > 8 else { return nil }
      let fraction = min(1, reach / distance)
      candidates.append(CGPoint(x: t.x + dx * fraction, y: t.y + dy * fraction))
    }
    // Enter from the outside of the arrow on first use or a display change.
    for offset: CGFloat in [min(88, reach * 0.7), 32] {
      candidates.append(CGPoint(x: t.x + arrow.dx * offset, y: t.y + arrow.dy * offset))
    }
    for s in candidates {
      let dx = t.x - s.x
      let dy = t.y - s.y
      let d = max(0.001, hypot(dx, dy))
      let mid = CGPoint(x: (s.x + t.x) / 2, y: (s.y + t.y) / 2)
      var n = CGPoint(x: -dy / d, y: dx / d)
      if n.y < 0 || (n.y == 0 && n.x > 0) { n = CGPoint(x: -n.x, y: -n.y) }
      let lift = min(d * 0.22, 110)
      let c = CGPoint(x: mid.x + n.x * lift, y: mid.y + n.y * lift)
      // The whole Bézier lies inside the hull of these three points. Include
      // the rotated, scaled cursor and stroke, not just its center.
      let frame = [s, c, t].reduce(CGRect.null) {
        $0.union(CGRect(x: $1.x - 20, y: $1.y - 20, width: 40, height: 40))
      }.integral
      guard area.contains(frame), !obstacles.contains(where: frame.intersects) else { continue }
      let duration = min(budget, max(Double(d) / 900, 0.55))
      return Self(
        start: s, control: c, end: t, duration: duration, frame: frame,
        heading: atan2(-arrow.dy, -arrow.dx))
    }
    return nil
  }

  static func easeInOutCubic(_ u: Double) -> Double {
    u < 0.5 ? 4 * u * u * u : 1 - pow(-2 * u + 2, 3) / 2
  }

  func point(_ e: Double) -> CGPoint {
    let a = (1 - e) * (1 - e)
    let b = 2 * (1 - e) * e
    let c = e * e
    return CGPoint(
      x: a * start.x + b * control.x + c * end.x,
      y: a * start.y + b * control.y + c * end.y)
  }

  func tangent(_ e: Double) -> CGPoint {
    CGPoint(
      x: 2 * (1 - e) * (control.x - start.x) + 2 * e * (end.x - control.x),
      y: 2 * (1 - e) * (control.y - start.y) + 2 * e * (end.y - control.y))
  }

  /// Sample normalized progress for Core Animation. A sine projection keeps
  /// tilt continuous even when the tangent passes behind the arrow.
  func pose(at u: Double) -> (point: CGPoint, tilt: Double, scale: Double) {
    let e = Self.easeInOutCubic(u)
    let tan = tangent(e)
    let w = sin(.pi * u)
    let tilt = sin(atan2(tan.y, tan.x) - heading) * w * (.pi / 18)
    return (point(e), tilt, 1 + 0.12 * w)
  }
}
