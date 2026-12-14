import Foundation

func runFusionChecks() throws {
  // A shifted display and 2x Retina capture exercise both coordinate transforms.
  let display = CGRect(x: -800, y: 25, width: 800, height: 600)
  let size = CGSize(width: 1600, height: 1200)
  let control = Detection.found(CGRect(x: -720, y: 65, width: 120, height: 40))
  let text = Detection.found(CGRect(x: 220, y: 100, width: 120, height: 40))
  func resolve(_ ax: Detection, _ ocr: Detection) -> Detection {
    Fusion.combine(ax: ax, vision: ocr, bounds: display, pixels: size)
  }
  precondition(resolve(control, text) == control)
  precondition(
    Fusion.preview(control, bounds: display, pixels: size)
      == .found(CGRect(x: 160, y: 80, width: 240, height: 80)))
  for rejection in [Detection.ambiguous(2), .missing, .stale] {
    precondition(resolve(control, rejection) == rejection)
    precondition(resolve(rejection, text) == rejection)
    precondition(Fusion.preview(rejection, bounds: display, pixels: size) == rejection)
  }
  precondition(resolve(.ambiguous(2), .stale) == .stale)
  precondition(resolve(.found(display), text) == .missing)
  precondition(resolve(control, .found(.zero)) == .missing)
  precondition(resolve(.found(.null), text) == .missing)
  precondition(resolve(control, .found(.infinite)) == .missing)
  precondition(
    Fusion.combine(ax: control, vision: text, bounds: display, pixels: .zero) == .missing)
  // The label center is inside the button but the click would miss the text.
  precondition(resolve(control, .found(CGRect(x: 180, y: 100, width: 80, height: 40))) == .missing)

  let fixture = try MotionFixture(index: 0)
  let observation = try VisionGrounder().locate("Export", in: fixture.image)
  let frame = CGRect(x: 0, y: 0, width: fixture.image.width, height: fixture.image.height)
  let button = Detection.found(fixture.targets[0])
  precondition(
    Fusion.combine(ax: button, vision: observation, bounds: frame, pixels: frame.size) == button)
  let moved = try MotionFixture(index: 1)
  precondition(
    Fusion.combine(
      ax: .found(moved.targets[0]), vision: observation, bounds: frame, pixels: frame.size)
      == .missing)
}
