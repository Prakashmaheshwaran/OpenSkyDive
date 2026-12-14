import AVFoundation
import Combine
import Speech

/// A short, explicit dictation session. Only text leaves this object.
@MainActor
final class Voice: ObservableObject {
  @Published private(set) var active = false
  @Published private(set) var transcript = ""
  @Published private(set) var status = ""

  enum Event: Sendable {
    case text(String, final: Bool)
    case failed
  }

  typealias Receiver = @MainActor @Sendable (Event) -> Void
  typealias Close = @MainActor () -> Void
  typealias Open = @MainActor (@escaping Receiver) async throws -> Close

  private let open: Open
  private let limit: Duration
  // The assistant opts into hands-free submission. The developer lab keeps draft-only behavior.
  var onCommand: ((String) -> Void)?
  private var pause: Task<Void, Never>?
  private var session: Task<Void, Never>?
  private var close: Close?
  private var generation = 0

  init(limit: Duration = .seconds(12), open: @escaping Open = Voice.microphone) {
    self.limit = limit
    self.open = open
  }

  func start() {
    guard !active else { return }
    transcript = ""
    status = "Checking speech and microphone access…"
    generation += 1
    let id = generation
    active = true
    session = Task { [weak self, open, limit] in
      do {
        try Task.checkCancellation()
        let shutdown = try await open { [weak self] event in
          guard let self, self.active, self.generation == id else { return }
          self.receive(event)
        }
        guard self?.generation == id, self?.active == true else {
          shutdown()
          return
        }
        self?.close = shutdown
        self?.status = "Listening on device · Say “stop listening” to cancel"
        try await Task.sleep(for: limit)
        if self?.generation == id {
          self?.end("Time limit reached. Review the text and press Return.", discard: false)
        }
      } catch {
        if self?.generation == id, self?.active == true {
          self?.end(error.localizedDescription, discard: true)
        }
      }
    }
  }

  func cancel() { end("Dictation cancelled", discard: true) }

  func finish() {
    guard active else { return }
    let text = transcript
    end(text.isEmpty ? "No speech detected" : "Review your draft", discard: false)
    if !text.isEmpty { onCommand?(text) }
  }

  private func end(_ message: String, discard: Bool) {
    generation += 1
    pause?.cancel()
    pause = nil
    session?.cancel()
    session = nil
    close?()
    close = nil
    if discard { transcript = "" }
    active = false
    status = message
  }

  private func receive(_ event: Event) {
    switch event {
    case .failed:
      end("On-device dictation failed. Try typing the command.", discard: true)
    case .text(let text, let final):
      let words = text.lowercased().split { !$0.isLetter && !$0.isNumber }
      if words == ["stop"] || words == ["cancel"] || words.suffix(2) == ["stop", "listening"]
        || words.suffix(2) == ["cancel", "dictation"]
      {
        cancel()
        return
      }
      transcript = text.trimmingCharacters(in: .whitespacesAndNewlines)
      pause?.cancel()
      if final {
        finish()
      } else if onCommand != nil && !transcript.isEmpty {
        pause = Task { [weak self] in
          do { try await Task.sleep(for: .milliseconds(1700)) } catch { return }
          self?.finish()
        }
      }
    }
  }

  private static func microphone(_ receive: @escaping Receiver) async throws -> Close {
    guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US")),
      recognizer.supportsOnDeviceRecognition
    else { throw Failure("On-device US English speech recognition is unavailable.") }
    let authorized = await withCheckedContinuation { continuation in
      SFSpeechRecognizer.requestAuthorization { @Sendable status in
        continuation.resume(returning: status == .authorized)
      }
    }
    try Task.checkCancellation()
    guard authorized else { throw Failure("Allow Speech Recognition in System Settings.") }
    guard await AVCaptureDevice.requestAccess(for: .audio) else {
      throw Failure("Allow Microphone access in System Settings.")
    }
    try Task.checkCancellation()
    guard recognizer.isAvailable, recognizer.supportsOnDeviceRecognition else {
      throw Failure("On-device speech recognition is unavailable.")
    }

    let engine = AVAudioEngine()
    let input = engine.inputNode
    let format = input.outputFormat(forBus: 0)
    guard format.sampleRate > 0, format.channelCount > 0 else {
      throw Failure("No microphone available.")
    }
    let request = SFSpeechAudioBufferRecognitionRequest()
    request.requiresOnDeviceRecognition = true
    request.shouldReportPartialResults = true
    request.taskHint = .confirmation
    let sink = VoiceBuffer(request)
    #if compiler(>=6.4)
      if #available(macOS 27.0, *) {
        try input.installAudioTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
          sink.append(AVAudioPCMBuffer(copying: buffer))
        }
      } else {
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { @Sendable buffer, _ in
          sink.append(buffer)
        }
      }
    #else
      input.installTap(onBus: 0, bufferSize: 1024, format: format) { @Sendable buffer, _ in
        sink.append(buffer)
      }
    #endif
    do {
      try engine.start()
    } catch {
      input.removeTap(onBus: 0)
      sink.end()
      throw error
    }
    let task = recognizer.recognitionTask(with: request) { @Sendable result, error in
      let event: Event
      if let result, error == nil {
        event = .text(result.bestTranscription.formattedString, final: result.isFinal)
      } else {
        event = .failed
      }
      Task { @MainActor in receive(event) }
    }
    return { [recognizer] in
      engine.stop()
      input.removeTap(onBus: 0)
      sink.end()
      task.cancel()
      withExtendedLifetime(recognizer) {}
    }
  }
}

// The audio tap runs off the main actor. Serialize the final append with teardown.
private final class VoiceBuffer: @unchecked Sendable {
  private let lock = NSLock()
  private var request: SFSpeechAudioBufferRecognitionRequest?

  init(_ request: SFSpeechAudioBufferRecognitionRequest) { self.request = request }

  func append(_ buffer: AVAudioPCMBuffer) {
    lock.withLock { request?.append(buffer) }
  }

  func end() {
    lock.withLock {
      request?.endAudio()
      request = nil
    }
  }
}
