import SwiftUI

/// Keep the target app focused while the user reviews a single proposed action.
@MainActor
final class ReviewPanel: NSPanel {
  override var canBecomeKey: Bool { false }
  override var canBecomeMain: Bool { false }

  static func placement(size: CGSize, visible: CGRect, avoiding target: CGRect) -> CGRect? {
    let area = visible.insetBy(dx: 16, dy: 16)
    for x in [area.maxX - size.width, area.minX] {
      for y in [area.maxY - size.height, area.minY] {
        let rect = CGRect(origin: CGPoint(x: x, y: y), size: size)
        if area.contains(rect), !rect.intersects(target.insetBy(dx: -12, dy: -12)) {
          return rect
        }
      }
    }
    return nil
  }

  static func makePanel(
    app: String, label: String, action: String, target: CGRect, expected: String? = nil,
    respond: @escaping @MainActor (Bool) -> Void
  ) throws -> ReviewPanel {
    let content = NSHostingView(
      rootView:
        VStack(alignment: .leading, spacing: 10) {
          Label("OpenSkyDive · Review once", systemImage: "scope").font(.headline)
          Text(app).bold()
          Text("Button “\(label)”").textSelection(.disabled)
          if let expected { Text("Check for “\(expected)” afterward") }
          Text("Keep the target window focused. Expires in 20 seconds.")
            .font(.callout).foregroundStyle(.secondary)
          HStack {
            Button("Cancel") { respond(false) }
            Spacer()
            Button(action) { respond(true) }.buttonStyle(.borderedProminent)
          }.controlSize(.large)
        }.padding(18).frame(width: 340).fixedSize(horizontal: false, vertical: true))
    // The primary screen is first in NSScreen.screens. AX uses its upper-left origin.
    guard let screen = NSScreen.screens.first,
      let rect = placement(
        size: content.fittingSize, visible: screen.visibleFrame,
        avoiding: CGRect(
          x: target.minX, y: screen.frame.maxY - target.maxY,
          width: target.width, height: target.height))
    else { throw Failure("No space for confirmation away from the target.") }
    let panel = ReviewPanel(
      contentRect: rect, styleMask: [.nonactivatingPanel, .borderless],
      backing: .buffered, defer: false)
    panel.level = .floating
    panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
    panel.hidesOnDeactivate = false
    panel.isReleasedWhenClosed = false
    panel.contentView = content
    return panel
  }
}
