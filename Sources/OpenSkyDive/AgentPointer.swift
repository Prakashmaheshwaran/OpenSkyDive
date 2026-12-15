import AppKit

/// Geometry in global AppKit points. AX has one common top-left origin even when
/// a secondary display sits above or to the left of the primary display.
enum PointerLayout {
  static func convert(_ rect: CGRect, top: CGFloat) -> CGRect {
    CGRect(x: rect.minX, y: top - rect.maxY, width: rect.width, height: rect.height)
  }

  static func convert(_ point: CGPoint, top: CGFloat) -> CGPoint {
    CGPoint(x: point.x, y: top - point.y)
  }

  static func display(for target: CGRect, in frames: [CGRect]) -> Int? {
    var best: Int?
    var area: CGFloat = 0
    for (index, frame) in frames.enumerated() {
      let overlap = target.intersection(frame)
      if overlap.width * overlap.height > area {
        best = index
        area = overlap.width * overlap.height
      }
    }
    return best
  }

  /// A captured window can extend past a display, across a gap or under a
  /// floating window. Only draw at centers that are actually visible.
  static func visible(
    _ points: [CGPoint], in window: CGRect, displays: [CGRect], id: CGWindowID,
    windowAt: (CGPoint) -> Int
  ) -> Bool {
    guard let top = displays.first?.maxY, id != kCGNullWindowID, !points.isEmpty else {
      return false
    }
    let areas = displays.map { convert($0, top: top) }
    return points.allSatisfy { point in
      window.contains(point) && areas.contains(where: { $0.contains(point) })
        && CGWindowID(exactly: windowAt(convert(point, top: top))) == id
    }
  }

  /// Try corners first, then the gaps beside individual targets. Treating
  /// several distant targets as one large rectangle can cover the whole display.
  static func panelPosition(size: CGSize, visible: CGRect, avoiding boxes: [CGRect]) -> CGRect? {
    let area = visible.insetBy(dx: 16, dy: 16)
    guard !area.isEmpty, area.width >= size.width, area.height >= size.height else { return nil }
    for margin: CGFloat in [40, 12] {
      let blocked = boxes.map { $0.insetBy(dx: -margin, dy: -margin) }
      let xs = [area.maxX - size.width, area.minX]
      let ys = [area.maxY - size.height, area.minY]
      func clear(_ x: CGFloat, _ y: CGFloat) -> CGRect? {
        let rect = CGRect(origin: CGPoint(x: x, y: y), size: size)
        return area.contains(rect) && !blocked.contains(where: rect.intersects) ? rect : nil
      }
      for x in xs {
        for y in ys { if let corner = clear(x, y) { return corner } }
      }
      let edges = blocked.map { $0.maxX + 1 }
      let tops = blocked.map { $0.maxY + 1 }
      for x in [area.minX] + edges {
        for y in [area.minY] + tops { if let slot = clear(x, y) { return slot } }
      }
    }
    return nil
  }

  struct Arrow {
    let frame: CGRect
    let dx: CGFloat
    let dy: CGFloat
  }

  static func arrow(for box: CGRect, in area: CGRect, avoiding other: CGRect = .null) -> Arrow? {
    let side: CGFloat = 32
    for (dx, dy): (CGFloat, CGFloat) in [(1, -1), (-1, -1), (1, 1), (-1, 1)] {
      let x = dx > 0 ? box.maxX + 5 : box.minX - side - 5
      let y = dy > 0 ? box.maxY + 5 : box.minY - side - 5
      // A long row or full-height column may leave room on only one axis.
      for origin in [
        CGPoint(x: x, y: y),
        CGPoint(x: box.midX - (dx < 0 ? side : 0), y: y),
        CGPoint(x: x, y: box.midY - (dy < 0 ? side : 0)),
      ] {
        let frame = CGRect(origin: origin, size: CGSize(width: side, height: side))
        if area.contains(frame), !frame.intersects(other) {
          return Arrow(frame: frame, dx: dx, dy: dy)
        }
      }
    }
    return nil
  }

  static func caption(
    for box: CGRect, size: CGSize, in area: CGRect, avoiding arrow: CGRect,
    panel: CGRect = .null
  ) -> CGRect? {
    let x = max(area.minX, min(box.midX - size.width / 2, area.maxX - size.width))
    let y = max(area.minY, min(box.midY - size.height / 2, area.maxY - size.height))
    for point in [
      CGPoint(x: x, y: box.maxY + 12), CGPoint(x: x, y: box.minY - 12 - size.height),
      CGPoint(x: box.maxX + 12, y: y), CGPoint(x: box.minX - 12 - size.width, y: y),
    ] {
      let frame = CGRect(origin: point, size: size)
      if area.contains(frame), !frame.intersects(arrow), !frame.intersects(panel) { return frame }
    }
    return nil
  }

  struct Callout: Equatable {
    let number: Int
    let outline: CGRect
    var badge: CGRect?
    var anchor: CGPoint?
    var radius: CGFloat { min(7, min(outline.width, outline.height) / 2) }
  }

  private struct Placement {
    let badge: CGRect
    let anchor: CGPoint
    let leader: CGRect
    let score: CGFloat

    func clears(_ other: Placement) -> Bool {
      !badge.insetBy(dx: -3, dy: -3).intersects(other.badge)
        && !leader.intersects(other.badge) && !other.leader.intersects(badge)
        && !leader.intersects(other.leader)
    }
  }

  /// Keep legend order even when the most constrained control is placed first.
  /// Never cover a control with a number if it fills the available viewport.
  static func group(_ boxes: [CGRect], in areas: [CGRect]) -> [Callout] {
    guard (2...6).contains(boxes.count),
      boxes.enumerated().allSatisfy({ index, box in
        !box.isEmpty && !box.isInfinite && !boxes[..<index].contains(box)
          && [box.minX, box.maxX, box.minY, box.maxY].allSatisfy(\.isFinite)
      })
    else { return [] }
    var entries = boxes.enumerated().map { index, box in
      // Tight toolbars need a finer outline with less breathing room.
      var margin: CGFloat = 3
      for other in boxes where other != box {
        let dx = max(box.minX - other.maxX, other.minX - box.maxX)
        let dy = max(box.minY - other.maxY, other.minY - box.maxY)
        margin = min(margin, max(0, (max(dx, dy) - 4) / 2))
      }
      return Callout(number: index + 1, outline: box.insetBy(dx: -margin, dy: -margin))
    }
    let choices = entries.map { placements(for: $0, peers: entries, in: areas) }
    var used = [Placement]()
    let available = choices.map { $0.filter { !$0.leader.isNull }.count }
    let order = entries.indices.sorted { available[$0] < available[$1] }
    // A corner inside a tightly packed grid may have no clear path to a
    // number. Keep its outline and number without drawing through a peer.
    for connected in [true, false] {
      for index in order where entries[index].badge == nil {
        for choice in choices[index] {
          let placement =
            connected
            ? choice
            : Placement(
              badge: choice.badge, anchor: choice.anchor, leader: .null, score: choice.score)
          if connected && placement.leader.isNull { continue }
          guard used.allSatisfy(placement.clears) else { continue }
          entries[index].badge = placement.badge
          entries[index].anchor = connected ? placement.anchor : nil
          used.append(placement)
          break
        }
      }
    }
    return entries
  }

  private static func placements(for entry: Callout, peers: [Callout], in areas: [CGRect])
    -> [Placement]
  {
    let radius: CGFloat = 12
    let ring = entry.outline
    let inner = ring.insetBy(dx: entry.radius, dy: entry.radius)
    let preferred = display(for: ring, in: areas)
    var result = [Placement]()
    let obstacles = peers.filter { $0.number != entry.number }.map {
      $0.outline.insetBy(dx: -2, dy: -2)
    }
    for (index, area) in areas.enumerated() where !areas[..<index].contains(area) {
      let visible = ring.intersection(area)
      guard !visible.isEmpty, area.width >= radius * 2, area.height >= radius * 2 else { continue }
      func add(_ x: CGFloat, _ y: CGFloat) {
        let center = CGPoint(
          x: min(area.maxX - radius, max(area.minX + radius, x)).rounded(),
          y: min(area.maxY - radius, max(area.minY + radius, y)).rounded())
        let badge = CGRect(
          x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
        guard area.contains(badge), !ring.insetBy(dx: -3, dy: -3).intersects(badge),
          !obstacles.contains(where: { $0.intersects(badge) })
        else { return }
        // A ray from the nearest corner center also meets a rounded corner
        // precisely. The inner rectangle may have zero width for a tiny target.
        let dx = center.x - max(inner.minX, min(center.x, inner.maxX))
        let dy = center.y - max(inner.minY, min(center.y, inner.maxY))
        let length = hypot(dx, dy)
        let distance = length - entry.radius
        guard distance > radius, distance - radius < 96 else { return }
        let anchor = CGPoint(
          x: center.x - distance * dx / length, y: center.y - distance * dy / length)
        let leader = CGRect(
          x: min(center.x, anchor.x), y: min(center.y, anchor.y),
          width: abs(center.x - anchor.x), height: abs(center.y - anchor.y)
        ).insetBy(dx: -2, dy: -2)
        let blocked =
          distance - radius > 60
          || obstacles.contains { obstacle in
            // A diagonal line may pass beside a button even if their bounding
            // boxes overlap. Compare projections normal to the line as well.
            guard obstacle.intersects(leader) else { return false }
            let separation = abs(dx * (obstacle.midY - center.y) - dy * (obstacle.midX - center.x))
            return 2 * separation <= abs(dx) * obstacle.height + abs(dy) * obstacle.width
          }
        let offset = hypot(anchor.x - visible.midX, anchor.y - visible.midY)
        let score = distance + offset * 0.04 + (index == preferred ? 0 : 16)
        result.append(
          Placement(badge: badge, anchor: anchor, leader: blocked ? .null : leader, score: score))
      }
      for step: CGFloat in [radius + 6, radius + 35, radius + 64, radius + 92] {
        for delta: CGFloat in [0, -8, 8, -16, 16, -28, 28, -42, 42, -56, 56] {
          add(visible.midX + delta, ring.maxY + step)
          add(visible.midX + delta, ring.minY - step)
          add(ring.minX - step, visible.midY + delta)
          add(ring.maxX + step, visible.midY + delta)
        }
      }
    }
    return result.sorted { $0.score < $1.score }
  }
}

@MainActor
final class AgentPointer {
  private var panels: [NSPanel] = []
  private var previous: CGPoint?
  private var speed = ActionSpeed.balanced
  private weak var assistant: NSWindow?
  private var obstruction: CGRect {
    guard let assistant, assistant.isVisible else { return .null }
    return assistant.frame
  }

  func beginTask(speed: ActionSpeed, avoiding panel: NSWindow?) {
    self.speed = speed
    assistant = panel
    previous = nil
  }

  func endTask() {
    previous = nil
    assistant = nil
  }

  private let mint = NSColor(srgbRed: 0.38, green: 1, blue: 0.81, alpha: 1)
  private let ink = NSColor(srgbRed: 0.035, green: 0.10, blue: 0.16, alpha: 0.97)

  func hide() {
    for panel in panels { panel.orderOut(nil) }
    panels.removeAll()
    // Keep the last landing through the input step, until endTask().
  }

  func show(_ box: CGRect, message: String?) {
    hide()
    let screens = NSScreen.screens
    guard let top = screens.first?.frame.maxY, !box.isEmpty, !box.isInfinite else { return }
    let target = PointerLayout.convert(box, top: top)
    guard let index = PointerLayout.display(for: target, in: screens.map(\.frame)) else { return }
    let ring = CGPath(
      roundedRect: target.insetBy(dx: -5, dy: -5), cornerWidth: 9, cornerHeight: 9, transform: nil)
    outline(ring, screens: screens)
    let area = screens[index].visibleFrame.insetBy(dx: 6, dy: 6)
    let arrow = PointerLayout.arrow(for: target, in: area, avoiding: obstruction)
    if let arrow { drawArrow(arrow, in: area, avoiding: target) }
    if let message, !message.isEmpty {
      callout(message, target: target, area: area, arrow: arrow?.frame ?? .null)
    }
  }

  func showGroup(_ boxes: [CGRect]) {
    hide()
    let screens = NSScreen.screens
    guard let top = screens.first?.frame.maxY, (2...6).contains(boxes.count) else { return }
    let targets = boxes.map { PointerLayout.convert($0, top: top) }
    let entries = PointerLayout.group(
      targets, in: screens.map { $0.visibleFrame.insetBy(dx: 4, dy: 4) })
    for entry in entries {
      let path = CGMutablePath()
      path.addRoundedRect(in: entry.outline, cornerWidth: entry.radius, cornerHeight: entry.radius)
      if let frame = entry.badge, let anchor = entry.anchor {
        path.move(to: anchor)
        path.addLine(to: CGPoint(x: frame.midX, y: frame.midY))
      }
      outline(path, screens: screens, width: 1.75)
    }
    for entry in entries {
      if let frame = entry.badge { badge(entry.number, in: frame) }
    }
  }

  func showPath(from: CGPoint, to: CGPoint) {
    hide()
    let screens = NSScreen.screens
    guard let top = screens.first?.frame.maxY else { return }
    let a = PointerLayout.convert(from, top: top)
    let b = PointerLayout.convert(to, top: top)
    let length = hypot(b.x - a.x, b.y - a.y)
    guard length.isFinite else { return }
    func ring(_ point: CGPoint) -> CGRect {
      CGRect(x: point.x - 8, y: point.y - 8, width: 16, height: 16)
    }
    let route = CGMutablePath()
    if length > 18 {
      let dx = (b.x - a.x) / length
      let dy = (b.y - a.y) / length
      func point(_ distance: CGFloat, _ normal: CGFloat = 0) -> CGPoint {
        CGPoint(x: a.x + dx * distance - dy * normal, y: a.y + dy * distance + dx * normal)
      }
      route.move(to: point(9))
      route.addLine(to: point(length - 9))
      if length > 42 {
        route.move(to: point(length - 20, 6))
        route.addLine(to: point(length - 10))
        route.addLine(to: point(length - 20, -6))
      }
      route.addEllipse(in: ring(a))
    }
    route.addEllipse(in: ring(b))
    outline(route, screens: screens)
    if let screen = screens.first(where: { $0.frame.contains(b) }),
      let arrow = PointerLayout.arrow(
        for: ring(b), in: screen.visibleFrame, avoiding: ring(a).union(ring(b)))
    {
      guard !arrow.frame.intersects(obstruction) else { return }
      drawArrow(arrow, in: screen.visibleFrame, avoiding: ring(a).union(ring(b)))
    }
  }

  private func panel(_ rect: CGRect) -> NSPanel {
    let window = NSPanel(
      contentRect: rect, styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered, defer: false)
    window.isOpaque = false
    window.backgroundColor = .clear
    // Freefall UI/Overlay.swift (MIT, © 2026 Freefall contributors).
    // Keep our marker permanently click-through, including during review.
    window.ignoresMouseEvents = true
    window.becomesKeyOnlyIfNeeded = true
    window.hidesOnDeactivate = false
    window.hasShadow = false
    window.level = .floating
    window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .ignoresCycle]
    window.contentView?.wantsLayer = true
    window.contentView?.setAccessibilityElement(false)
    panels.append(window)
    return window
  }

  /// Clip the same global path per display so crossing a seam adds no false edge.
  private func outline(_ path: CGPath, screens: [NSScreen], width: CGFloat = 2.5) {
    let extent = path.boundingBoxOfPath.insetBy(dx: -4, dy: -4).integral
    var drawn = [CGRect]()
    for screen in screens {
      let frame = extent.intersection(screen.frame)
      guard !frame.isEmpty, !drawn.contains(where: { $0.contains(frame) }) else { continue }
      drawn.append(frame)
      let window = panel(frame)
      var offset = CGAffineTransform(translationX: -frame.minX, y: -frame.minY)
      let local = path.copy(using: &offset)
      for (color, width) in [(ink, width + 2.5), (mint, width)] {
        let layer = CAShapeLayer()
        layer.frame = CGRect(origin: .zero, size: frame.size)
        layer.path = local
        layer.fillColor = nil
        layer.strokeColor = color.cgColor
        layer.lineWidth = width
        layer.lineJoin = .round
        layer.lineCap = .round
        window.contentView?.layer?.addSublayer(layer)
      }
      window.orderFrontRegardless()
    }
  }

  private func badge(_ number: Int, in frame: CGRect) {
    let window = panel(frame)
    let layer = window.contentView?.layer
    layer?.cornerRadius = frame.width / 2
    layer?.backgroundColor = mint.cgColor
    layer?.borderColor = ink.cgColor
    layer?.borderWidth = 2
    let label = NSTextField(labelWithString: String(number))
    label.font = .monospacedDigitSystemFont(ofSize: 14, weight: .bold)
    label.textColor = ink
    label.alignment = .center
    label.setAccessibilityElement(false)
    let height = ceil(label.fittingSize.height)
    label.frame = CGRect(
      x: 0, y: ((frame.height - height) / 2).rounded(), width: frame.width, height: height)
    window.contentView?.addSubview(label)
    window.orderFrontRegardless()
  }

  private func drawArrow(
    _ arrow: PointerLayout.Arrow, in area: CGRect, avoiding box: CGRect
  ) {
    let flight = PointerFlight.plan(
      from: previous, to: arrow, in: area, avoiding: [box, obstruction], speed: speed,
      reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    let frame = flight?.frame ?? arrow.frame
    let window = panel(frame)
    let shape = CAShapeLayer()
    let path = CGMutablePath()
    let x: CGFloat = arrow.dx > 0 ? 2 : 30
    let y: CGFloat = arrow.dy > 0 ? 2 : 30
    path.move(to: CGPoint(x: x, y: y))
    for (u, v): (CGFloat, CGFloat) in [(9, 26), (13, 17), (22, 27), (27, 22), (17, 13), (26, 9)] {
      path.addLine(to: CGPoint(x: x + u * arrow.dx, y: y + v * arrow.dy))
    }
    path.closeSubpath()
    shape.path = path
    shape.lineJoin = .round
    shape.lineWidth = 2.5
    shape.strokeColor = ink.cgColor
    shape.fillColor = mint.cgColor
    shape.frame = arrow.frame.offsetBy(dx: -frame.minX, dy: -frame.minY)
    window.contentView?.layer?.addSublayer(shape)
    if let flight {
      // Core Animation owns a finite set of keyframes. No event monitor,
      // display timer, system cursor manipulation or completion callback.
      let samples = 36
      let poses = (0...samples).map { flight.pose(at: Double($0) / Double(samples)) }
      func animate(_ layer: CALayer, _ key: String, _ values: [Any]) {
        let animation = CAKeyframeAnimation(keyPath: key)
        animation.values = values
        animation.duration = flight.duration
        layer.add(animation, forKey: key)
      }
      let positions = poses.map {
        NSValue(point: CGPoint(x: $0.point.x - frame.minX, y: $0.point.y - frame.minY))
      }
      animate(shape, "position", positions)
      animate(
        shape, "transform",
        poses.map {
          NSValue(
            caTransform3D: CATransform3DScale(
              CATransform3DMakeRotation($0.tilt, 0, 0, 1), $0.scale, $0.scale, 1))
        })
      // Freefall UI/Flight.swift trail, sampled from the same curve. Only
      // show trailing dots when there is time for them to fade before input.
      if flight.duration > 0.15 {
        for index in 1...4 {
          let k = Double(index - 1) / 4
          let size = 7 - 6 * k
          let dot = CALayer()
          dot.bounds = CGRect(x: 0, y: 0, width: size, height: size)
          dot.cornerRadius = size / 2
          dot.backgroundColor = mint.cgColor
          dot.opacity = 0
          shape.superlayer?.insertSublayer(dot, below: shape)
          let lag = Int((Double(index) * 0.022 / flight.duration * Double(samples)).rounded())
          animate(dot, "position", positions.indices.map { positions[max(0, $0 - lag)] })
          let alpha = 0.45 * (1 - k)
          animate(dot, "opacity", [0, alpha, alpha, 0])
        }
      }
    }
    window.orderFrontRegardless()
    previous = CGPoint(x: arrow.frame.midX, y: arrow.frame.midY)
  }

  private func callout(_ message: String, target: CGRect, area: CGRect, arrow: CGRect) {
    let label = NSTextField(labelWithString: message)
    label.font = .systemFont(ofSize: 13, weight: .semibold)
    label.textColor = .white
    label.lineBreakMode = .byTruncatingTail
    let size = CGSize(width: min(420, ceil(label.fittingSize.width) + 24), height: 34)
    guard
      let frame = PointerLayout.caption(
        for: target, size: size, in: area, avoiding: arrow, panel: obstruction)
    else { return }
    let note = panel(frame)
    note.contentView?.layer?.cornerRadius = 11
    note.contentView?.layer?.backgroundColor = ink.cgColor
    note.contentView?.layer?.borderWidth = 1
    note.contentView?.layer?.borderColor = mint.cgColor
    label.frame = CGRect(x: 12, y: 8, width: size.width - 24, height: 18)
    note.contentView?.addSubview(label)
    note.orderFrontRegardless()
  }
}
