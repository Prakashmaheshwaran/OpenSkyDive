import AppKit

@main
struct Checks {
    static func main() throws {
        precondition(decision("click", age: .milliseconds(499)) == "click")
        precondition(decision("click", age: .milliseconds(500)) == "skip (stale)")
        let (stream, sink) = AsyncStream<Int>.makeStream(bufferingPolicy: .bufferingNewest(1))
        sink.yield(1)
        guard case .dropped(1) = sink.yield(2) else { fatalError("Expected oldest frame to drop") }
        sink.finish()
        withExtendedLifetime(stream) {}

        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 640, pixelsHigh: 320,
                                      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                      isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0,
                                      bitsPerPixel: 0)!
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: 640, height: 320).fill()
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 40),
                                                        .foregroundColor: NSColor.black]
        for y in [220, 40] {
            ("Continue" as NSString).draw(at: NSPoint(x: 80, y: y), withAttributes: attributes)
            let result = try locate("continue", in: NSGraphicsContext.current!.cgContext.makeImage()!)
            FileHandle.standardError.write(Data((result + "\n").utf8))
            if y == 220 {
                let coordinates = result.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
                precondition(coordinates.count == 2 && (140...200).contains(coordinates[0])
                             && (55...95).contains(coordinates[1]))
            } else { precondition(result == "skip (2 matches)") }
        }
        let missing = try locate("Cancel", in: NSGraphicsContext.current!.cgContext.makeImage()!)
        precondition(missing == "skip (0 matches)")
        print("Checks passed")
    }
}
