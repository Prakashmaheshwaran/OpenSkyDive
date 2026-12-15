import CoreGraphics
import Foundation

extension PointerLayout {
  static func requestPoint(_ point: CGPoint, top: CGFloat, excluding panel: CGRect?) -> CGPoint? {
    guard top.isFinite, point.x.isFinite, point.y.isFinite,
      panel?.insetBy(dx: -1, dy: -1).contains(point) != true
    else { return nil }
    return convert(point, top: top)
  }
}

extension AgentScreen {
  /// A transient reference in the current observation, never a hit test or
  /// authorization to act. Both the window and the point use global AX space.
  func pointerHint(at globalPoint: CGPoint) -> String? {
    func valid(_ rect: CGRect) -> Bool {
      !rect.isInfinite && !rect.isNull && rect.size.width > 0 && rect.size.height > 0
        && rect.minX.isFinite && rect.minY.isFinite && rect.maxX.isFinite && rect.maxY.isFinite
    }
    // Protected fields and incomplete accessibility walks disable directInput.
    guard canControl, directInput, !partial, limitation.isEmpty,
      globalPoint.x.isFinite, globalPoint.y.isFinite, valid(frame), frame.contains(globalPoint)
    else { return nil }

    let hits = targets.indices.filter { index in
      let target = targets[index]
      guard case .native = target.source else { return false }
      let box = target.frame
      // A document or other window-sized wrapper is not a useful referent.
      return valid(box) && box.contains(globalPoint) && frame.contains(box)
        && (box.width / frame.width) * (box.height / frame.height) < 0.5
    }
    var parts = [String]()
    // Area alone cannot disambiguate overlapping siblings. A specific target
    // must be strictly inside every other match, with no coincident peer.
    if let index = hits.first(where: { candidate in
      let box = targets[candidate].frame
      return hits.allSatisfy { other in
        let parent = targets[other].frame
        return candidate == other || (parent != box && parent.contains(box))
      }
    }) {
      let label = targets[index].label
      guard !WindowContext.isSensitive(label) else { return nil }
      // Never splice raw AX strings or a partial label into the prompt.
      // The number refers to the displayed list, not the AX source index.
      parts.append("#\(index + 1)")
      if label.utf8.count <= 80, WindowContext.clean(label) == label,
        !label.unicodeScalars.contains(where: { $0.properties.isBidiControl })
      {
        parts.append("untrusted label " + label.debugDescription)
      }
    }
    if image != nil {
      let x = (globalPoint.x - frame.minX) / frame.width
      let y = (globalPoint.y - frame.minY) / frame.height
      guard (0...1).contains(x), (0...1).contains(y) else { return nil }
      parts.append(
        "image \(Int((x * 1000).rounded())),\(Int((y * 1000).rounded())) (0–1000, top left)")
    }
    return parts.isEmpty ? nil : "Pointer reference only · " + parts.joined(separator: " · ")
  }
}
