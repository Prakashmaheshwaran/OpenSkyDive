import Foundation

enum AgentPointerChecks {
  // Pure, synthetic screen geometry. Never inspect NSScreen or create an NSPanel.
  static func run() {
    let primary = CGRect(x: 0, y: 0, width: 1440, height: 900)
    let left = CGRect(x: -1200, y: 100, width: 1200, height: 800)
    let above = CGRect(x: 150, y: 900, width: 900, height: 600)
    let below = CGRect(x: 0, y: -768, width: 1024, height: 768)
    let screens = [primary, left, above, below]
    let top = primary.maxY
    checkVisibleCenters(screens)
    checkPanelPlacement(in: primary)
    checkPanelPlacement(in: left)
    for (index, frame) in screens.enumerated() {
      let box = CGRect(x: frame.midX - 60, y: frame.midY - 15, width: 120, height: 30)
      let ax = CGRect(x: box.minX, y: top - box.maxY, width: box.width, height: box.height)
      let converted = PointerLayout.convert(ax, top: top)
      precondition(converted == box)
      precondition(PointerLayout.display(for: converted, in: screens) == index)
      let tip = PointerLayout.convert(CGPoint(x: ax.minX, y: ax.minY), top: top)
      precondition(tip == CGPoint(x: box.minX, y: box.maxY))
      check(box, in: frame)
      checkFlight(box, in: frame)
      for x in [frame.minX, frame.maxX - 100] {
        for y in [frame.minY, frame.maxY - 36] {
          check(CGRect(x: x, y: y, width: 100, height: 36), in: frame)
        }
      }
      check(CGRect(x: frame.minX, y: frame.midY, width: frame.width, height: 24), in: frame)
      check(CGRect(x: frame.midX, y: frame.minY, width: 40, height: frame.height), in: frame)
    }

    let seam = CGRect(x: -110, y: 190, width: 130, height: 42)
    precondition(PointerLayout.display(for: seam, in: screens) == 1)
    precondition(PointerLayout.display(for: .zero, in: screens) == nil)
    precondition(PointerLayout.display(for: primary.offsetBy(dx: 3000, dy: 0), in: screens) == nil)
    precondition(PointerLayout.arrow(for: primary, in: primary) == nil)
    let size = CGSize(width: 160, height: 34)
    precondition(
      PointerLayout.caption(for: primary, size: size, in: primary, avoiding: .null) == nil)
    let dragStart = CGRect(x: 128, y: 60, width: 32, height: 32)
    let dragEnd = CGRect(x: 100, y: 100, width: 20, height: 20)
    let arrow = PointerLayout.arrow(for: dragEnd, in: primary, avoiding: dragStart)!
    precondition(!arrow.frame.intersects(dragStart) && !arrow.frame.intersects(dragEnd))

    let areas = screens.map { $0.insetBy(dx: 4, dy: 4) }
    // Preserve a legend ordered across displays and across a window seam.
    let mixed = [
      seam, CGRect(x: 190, y: 1450, width: 104, height: 46),
      CGRect(x: 210, y: -763, width: 120, height: 36), CGRect(x: 92, y: 130, width: 84, height: 25),
    ]
    checkGroup(mixed, in: areas)
    checkGroup(Array(mixed.reversed()), in: areas + [areas[0], areas[0].offsetBy(dx: 20, dy: -35)])
    let first = PointerLayout.group(mixed, in: areas)[0]
    precondition(areas[1].contains(first.badge!))
    precondition(
      PointerLayout.group(mixed, in: areas + areas) == PointerLayout.group(mixed, in: areas))

    // A two-row toolbar against a screen corner can have fully enclosed controls.
    for area in areas {
      let toolbar = (0..<6).map { index in
        CGRect(x: area.midX - 60 + CGFloat(index) * 20, y: area.midY, width: 18, height: 18)
      }
      checkGroup(toolbar, in: areas)
      for x in [area.minX, area.maxX - 60] {
        for y in [area.minY, area.maxY - 40] {
          let dense = (0..<6).map { index in
            CGRect(
              x: x + CGFloat(index % 3) * 20, y: y + CGFloat(index / 3) * 20, width: 18, height: 18)
          }
          checkGroup(dense, in: areas, requireLeaders: false)
        }
      }
    }

    let row = CGRect(x: 0, y: 20, width: primary.width, height: 36)
    let button = CGRect(x: 500, y: 80, width: 95, height: 36)
    checkGroup([row, button], in: [primary])
    let impossible = PointerLayout.group([primary, button], in: [primary])
    precondition(impossible.allSatisfy { $0.badge == nil && $0.anchor == nil })
    precondition(PointerLayout.group([button], in: areas).isEmpty)
    precondition(PointerLayout.group([row, .zero], in: areas).isEmpty)
    precondition(PointerLayout.group([button, button], in: areas).isEmpty)
    precondition(PointerLayout.group([row, .infinite], in: areas).isEmpty)
    let tooMany = (0...6).map { button.offsetBy(dx: CGFloat($0) * 110, dy: 0) }
    precondition(PointerLayout.group(tooMany, in: areas).isEmpty)
  }

  private static func checkVisibleCenters(_ screens: [CGRect]) {
    let frame = CGRect(x: -480, y: -440, width: 1_550, height: 1_600)
    let points = [
      CGPoint(x: 20, y: 55), CGPoint(x: -380, y: 700),
      CGPoint(x: 170, y: -75), CGPoint(x: 260, y: 1_010),
    ]
    var hits = [CGPoint]()
    let visible = PointerLayout.visible(points, in: frame, displays: screens, id: 7) {
      hits.append($0)
      return 7
    }
    precondition(visible)
    precondition(
      hits == [
        CGPoint(x: 20, y: 845), CGPoint(x: -380, y: 200),
        CGPoint(x: 170, y: 975), CGPoint(x: 260, y: -110),
      ])
    // One floating window or another document of the same app hides a member.
    precondition(
      !PointerLayout.visible(points, in: frame, displays: screens, id: 7) { $0.x < 0 ? 8 : 7 })
    for point in [CGPoint(x: -120, y: -55), CGPoint(x: 1200, y: 220)] {
      // In the gap between monitors, or on a display but outside the window.
      precondition(
        !PointerLayout.visible([point], in: frame, displays: screens, id: 7) { _ in
          preconditionFailure("Hit-tested an invisible target")
        })
    }
    precondition(!PointerLayout.visible(points, in: frame, displays: [], id: 7) { _ in 7 })
  }

  private static func checkPanelPlacement(in area: CGRect) {
    let size = CGSize(width: 556, height: 214)
    var boxes = [CGRect(x: area.midX - 40, y: area.maxY - 65, width: 80, height: 32)]
    for x in [area.minX + 24, area.maxX - 104] {
      for y in [area.minY + 28, area.maxY - 65] {
        boxes.append(CGRect(x: x, y: y, width: 80, height: 32))
      }
    }
    let union = boxes.reduce(CGRect.null) { $0.union($1) }
    precondition(PointerLayout.panelPosition(size: size, visible: area, avoiding: [union]) == nil)
    let slot = PointerLayout.panelPosition(size: size, visible: area, avoiding: boxes)!
    precondition(area.contains(slot) && slot.size == size)
    precondition(boxes.allSatisfy { !slot.intersects($0.insetBy(dx: -40, dy: -40)) })
    precondition(PointerLayout.panelPosition(size: size, visible: .zero, avoiding: boxes) == nil)
  }

  private static func checkGroup(_ boxes: [CGRect], in areas: [CGRect], requireLeaders: Bool = true)
  {
    let entries = PointerLayout.group(boxes, in: areas)
    precondition(entries.count == boxes.count)
    precondition(entries == PointerLayout.group(boxes, in: areas))
    for (index, entry) in entries.enumerated() {
      precondition(entry.number == index + 1 && entry.outline.contains(boxes[index]))
      guard let badge = entry.badge else {
        preconditionFailure("Missing number \(entry.number) in \(boxes)")
      }
      precondition(areas.contains { $0.contains(badge) })
      for peer in entries {
        precondition(!badge.intersects(peer.outline))
        if peer.number != entry.number, let other = peer.badge {
          precondition(!badge.intersects(other))
        }
      }
      guard let anchor = entry.anchor else {
        precondition(!requireLeaders, "Unexpected detached number \(entry.number) in \(boxes)")
        continue
      }
      precondition(entry.outline.insetBy(dx: -0.01, dy: -0.01).contains(anchor))
      precondition(hypot(anchor.x - badge.midX, anchor.y - badge.midY) <= 72)
      for step in 0...72 {
        let fraction = CGFloat(step) / 72
        let point = CGPoint(
          x: anchor.x + (badge.midX - anchor.x) * fraction,
          y: anchor.y + (badge.midY - anchor.y) * fraction)
        for peer in entries where peer.number != entry.number {
          precondition(!peer.outline.contains(point) && peer.badge?.contains(point) != true)
        }
      }
    }
  }

  private static func checkFlight(_ box: CGRect, in screen: CGRect) {
    let arrow = PointerLayout.arrow(for: box, in: screen)!
    let end = CGPoint(x: arrow.frame.midX, y: arrow.frame.midY)
    let prior = CGPoint(x: end.x + 74, y: end.y - 41)
    func plan(
      _ previous: CGPoint?, speed: ActionSpeed = .balanced, reduced: Bool = false,
      panel: CGRect = .null
    ) -> PointerFlight? {
      PointerFlight.plan(
        from: previous, to: arrow, in: screen, avoiding: [box, panel], speed: speed,
        reduceMotion: reduced)
    }

    precondition(plan(prior, reduced: true) == nil)
    precondition(plan(prior, panel: screen) == nil)
    precondition(plan(end) == nil)
    precondition(plan(prior)!.start == prior)
    // A first target and a jump from a different monitor both enter locally.
    let first = plan(nil)!
    precondition(plan(CGPoint(x: screen.minX - 20, y: end.y))!.start == first.start)
    let blocker = CGRect(x: prior.x - 5, y: prior.y - 5, width: 10, height: 10)
    precondition(plan(prior, panel: blocker)?.frame.intersects(blocker) != true)
    let size = CGSize(width: 160, height: 34)
    let label = PointerLayout.caption(for: box, size: size, in: screen, avoiding: arrow.frame)!
    let moved = PointerLayout.caption(
      for: box, size: size, in: screen, avoiding: arrow.frame, panel: label)!
    precondition(!moved.intersects(label) && !moved.intersects(arrow.frame))

    var duration = Double.infinity
    for speed in [ActionSpeed.deliberate, .balanced, .fast] {
      let flight = plan(nil, speed: speed)!
      precondition(flight.duration > 0 && flight.duration < duration)
      precondition(Duration.seconds(flight.duration) < speed.delay)
      duration = flight.duration
      precondition(screen.contains(flight.frame) && !flight.frame.intersects(box))
      precondition(flight.pose(at: 0).point == flight.start && flight.pose(at: 1).point == end)
      precondition(flight.pose(at: 0.5).point.y > (flight.start.y + end.y) / 2)
      for step in 0...72 {
        let pose = flight.pose(at: Double(step) / 72)
        precondition(abs(pose.tilt) <= .pi / 18 && (1...1.12).contains(pose.scale))
        let bounds = CGRect(x: pose.point.x - 20, y: pose.point.y - 20, width: 40, height: 40)
        precondition(flight.frame.contains(bounds))
      }
    }
  }

  private static func check(_ box: CGRect, in screen: CGRect) {
    let arrow = PointerLayout.arrow(for: box, in: screen)!
    precondition(screen.contains(arrow.frame) && !box.intersects(arrow.frame))
    let caption = PointerLayout.caption(
      for: box, size: CGSize(width: 160, height: 34), in: screen, avoiding: arrow.frame)!
    precondition(
      screen.contains(caption) && !caption.intersects(box) && !caption.intersects(arrow.frame))
  }
}
