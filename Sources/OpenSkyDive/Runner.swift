import Foundation

@main
struct Runner {
    static func main() async {
        do {
            let args = Array(CommandLine.arguments.dropFirst())
            if args.isEmpty { try await run(target: nil) }
            else if args.count == 2, args[0] == "--find", !args[1].isEmpty {
                try await run(target: args[1])
            } else {
                throw Failure("Usage: OpenSkyDive [--find 'Visible label']")
            }
        } catch {
            FileHandle.standardError.write(Data("OpenSkyDive: \(error)\n".utf8))
            exit(1)
        }
    }

    static func run(target: String?) async throws {
        let (frames, sink) = AsyncThrowingStream<Frame, Error>.makeStream(
            bufferingPolicy: .bufferingNewest(1))
        let producer = Task.detached {
            do {
                let capture = target == nil ? nil : try await Capture.mainDisplay()
                for id in 1...12 {
                    try Task.checkCancellation()
                    let start = ContinuousClock.now
                    let image = try await capture?.screenshot()
                    sink.yield(Frame(id: id, captured: start, image: image))
                    if id < 12 { try await Task.sleep(for: .milliseconds(80)) }
                }
                sink.finish()
            } catch { sink.finish(throwing: error) }
        }
        defer { producer.cancel() }
        var count = 0
        for try await frame in frames {
            let proposal: String
            if let image = frame.image, let target {
                proposal = try locate(target, in: image)
            } else {
                try await Task.sleep(for: .milliseconds(190))
                proposal = "would click (320, 180) [simulation]"
            }
            let age = frame.captured.duration(to: .now)
            print("frame \(frame.id) | \(milliseconds(age)) ms | \(decision(proposal, age: age))")
            count += 1
        }
        print("Processed \(count)/12 frames, dropped \(12 - count). No input sent.")
    }
}
