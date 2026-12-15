import AVFoundation
import Combine
import Speech

/// One-shot dictation by default. A conversation keeps one microphone open and
/// starts a new on-device recognition request for each utterance.
@MainActor
final class Voice: ObservableObject {
  @Published private(set) var active = false {
    didSet {
      if active != oldValue { onActivityChange?(active) }
    }
  }
  @Published private(set) var conversational = false
  @Published private(set) var transcript = ""
  @Published private(set) var status = ""
  @Published private(set) var problem: (message: String, permission: Permission?)?

  // A session can be active while macOS is still asking for permission.
  private enum Hold { case pressed, ready, finishing }
  private var hold: Hold?
  var holding: Bool { hold != nil }
  var listening: Bool { active && close != nil && hold != .finishing && hold != .ready }

  var editableDraft: String? {
    guard active, !transcript.isEmpty, !Self.isConfirmation(transcript) else { return nil }
    return transcript
  }

  enum Permission: String, LocalizedError {
    case microphone = "Privacy_Microphone"
    case speech = "Privacy_SpeechRecognition"

    var errorDescription: String? {
      switch self {
      case .microphone: "Allow Microphone access for OpenSkyDive in System Settings."
      case .speech: "Allow Speech Recognition for OpenSkyDive in System Settings."
      }
    }
  }

  enum Event: Sendable {
    case text(String, final: Bool)
    case failed
  }

  typealias Receiver = @MainActor @Sendable (Event) -> Void
  typealias Close = @MainActor () -> Void
  typealias Open = @MainActor (@escaping Receiver) async throws -> Close

  var onDraft: ((String) -> Void)?
  var onCommand: ((String) -> Void)?
  var onSpeechStart: (() -> Void)?
  var onIgnoredConfirmation: (() -> Void)?
  var onActivityChange: ((Bool) -> Void)?
  var onListening: (() -> Void)?
  var onStop: (() -> Void)?

  private let open: Open?
  private let limit: Duration
  private let idleLimit: Duration
  private let utterancePause: Duration
  private var microphone: VoiceMicrophone?
  private var pause: Task<Void, Never>?
  private var timeout: Task<Void, Never>?
  private var deadline: ContinuousClock.Instant?
  private var session: Task<Void, Never>?
  private var close: Close?
  private var generation = 0

  init(
    limit: Duration = .seconds(12), idleLimit: Duration = .seconds(45),
    utterancePause: Duration = .milliseconds(1050), open: Open? = nil
  ) {
    self.limit = limit
    self.idleLimit = idleLimit
    self.utterancePause = utterancePause
    self.open = open
  }

  deinit {
    session?.cancel()
    timeout?.cancel()
    pause?.cancel()
    let stop = close
    let device = microphone
    Task { @MainActor in
      stop?()
      device?.stop()
    }
  }

  func start() { begin(conversation: false) }

  func startConversation() { begin(conversation: true) }

  // Like FreefallApp/AppState.swift's press/release flow (MIT, © 2026 Freefall
  // contributors), release ends audio immediately. Speech stays on this Mac.
  func startHold() {
    guard !active else { return }
    hold = .pressed
    begin(conversation: false)
  }

  func releaseHold() {
    guard active, holding, hold != .finishing else { return }
    if hold == .ready {
      complete()
    } else if !listening {
      cancel()  // Still authorizing. A late grant must not start the mic.
    } else {
      hold = .finishing
      status = "Microphone off · Finishing transcription…"
      scheduleTimeout(until: .now + .milliseconds(1500))
      stopCapture()
    }
  }

  private func stopCapture() {
    if let microphone {
      // End audio, retaining the recognition task for the last words.
      microphone.stop()
      self.microphone = nil
    } else {
      let shutdown = close
      close = nil
      shutdown?()
    }
  }

  func clearProblem() { problem = nil }

  private func begin(conversation: Bool) {
    guard !active else { return }
    clearProblem()
    transcript = ""
    status = "Checking speech and microphone access…"
    conversational = conversation
    active = true
    listen()
  }

  private func listen(
    ignoredConfirmation: Bool = false, until priorDeadline: ContinuousClock.Instant? = nil
  ) {
    let id = generation
    if conversational || holding { scheduleTimeout(until: priorDeadline) }
    session = Task { [weak self, open] in
      do {
        try Task.checkCancellation()
        let receive: Receiver = { [weak self] event in
          guard let self, self.active, self.generation == id else { return }
          self.receive(event)
        }
        let shutdown: Close
        if let open {
          shutdown = try await open(receive)
        } else {
          let device: VoiceMicrophone
          if let current = self?.microphone {
            device = current
          } else {
            guard let authorized = try await VoiceMicrophone.authorized(hold: self?.holding == true)
            else {
              if self?.generation == id {
                self?.end("Access granted. Hold the shortcut again to speak.", discard: true)
              }
              return
            }
            device = authorized
            guard self?.generation == id, self?.active == true else {
              device.stop()
              return
            }
            self?.microphone = device
          }
          shutdown = try device.recognize(conversation: self?.conversational == true, receive)
        }
        // Permission or setup can finish after a cancel, timeout, or even a final result.
        guard let self, self.generation == id, self.active else {
          shutdown()
          return
        }
        self.close = shutdown
        if self.holding {
          self.status = "Hold to speak · Release to send"
        } else if ignoredConfirmation {
          self.status = "Voice can’t approve actions. Say another request or “stop listening”."
        } else {
          self.status =
            self.conversational
            ? "On-device dictation · Pause to send · Say “stop listening” to end"
            : "Listening on this Mac · Say “stop listening” to end"
        }
        self.scheduleTimeout(until: priorDeadline)
        if !self.holding { self.onListening?() }
      } catch {
        if self?.generation == id, self?.active == true {
          self?.fail(error)
        }
      }
    }
  }

  private func scheduleTimeout(until priorDeadline: ContinuousClock.Instant? = nil) {
    timeout?.cancel()
    let delay = conversational ? idleLimit : limit
    let expires = priorDeadline ?? (.now + delay)
    deadline = expires
    let id = generation
    timeout = Task { [weak self] in
      do { try await Task.sleep(until: expires, clock: .continuous) } catch { return }
      guard let self, self.active, self.generation == id, !Task.isCancelled else { return }
      if self.holding {
        self.fail(Failure("Voice request timed out. Hold the shortcut and try again."))
      } else if self.conversational {
        self.end("Microphone off after inactivity", discard: true)
      } else {
        self.end("Time limit reached. Review the text and press Return.", discard: false)
      }
    }
  }

  func cancel() { end("Dictation cancelled", discard: true) }

  /// Drop an unfinished correction along with its old recognition request. A
  /// manual takeover or cancellation must not send it or extend the mic timer.
  func discardDraft() {
    if holding {
      cancel()
      return
    }
    guard active, conversational, !transcript.isEmpty else { return }
    let expires = deadline
    closeTurn()
    transcript = ""
    listen(until: expires)
  }

  func finish() {
    if !holding { complete() }
  }

  private func complete() {
    guard active else { return }
    let text = transcript
    let approval = (conversational || holding) && Self.isConfirmation(text)
    let message =
      approval
      ? "Use the on-screen controls to approve."
      : text.isEmpty ? "No speech detected" : "Review your draft"
    if approval { onIgnoredConfirmation?() }
    end(message, discard: approval)
    if !text.isEmpty && !approval { onCommand?(text) }
  }

  private func closeTurn() {
    // Silence timers and late recognition callbacks belong to exactly one utterance.
    generation += 1
    pause?.cancel()
    pause = nil
    timeout?.cancel()
    timeout = nil
    session?.cancel()
    session = nil
    let shutdown = close
    close = nil
    shutdown?()
  }

  private func end(_ message: String, discard: Bool) {
    closeTurn()
    microphone?.stop()
    microphone = nil
    if discard { transcript = "" }
    hold = nil
    active = false
    conversational = false
    status = message
  }

  private func fail(_ error: Error) {
    if conversational || holding { problem = (error.localizedDescription, error as? Permission) }
    end(error.localizedDescription, discard: true)
  }

  private func submitTurn() {
    guard conversational else {
      finish()
      return
    }
    let text = transcript
    closeTurn()
    transcript = ""
    let id = generation
    let ignored = Self.isConfirmation(text)
    if ignored {
      onIgnoredConfirmation?()
    } else {
      onCommand?(text)
    }
    // The client may have cancelled listening while accepting the command.
    guard generation == id, active, conversational else { return }
    listen(ignoredConfirmation: ignored)
  }

  private static func words(_ text: String) -> String {
    text.lowercased().split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
  }

  private static func isConfirmation(_ text: String) -> Bool {
    [
      "yes", "yes please", "ok", "okay", "sure", "confirm", "approve", "approved",
      "i approve", "i confirm", "proceed",
    ].contains(words(text))
  }

  private func receive(_ event: Event) {
    if holding && !listening && hold != .finishing { return }
    switch event {
    case .failed:
      fail(Failure("On-device dictation failed. Try typing the command."))
    case .text(let text, let final):
      let phrase = Self.words(text)
      guard !phrase.isEmpty else {
        if final { end("No speech detected", discard: true) }
        return
      }
      if ["stop", "cancel", "please stop", "please cancel", "stop now"].contains(phrase)
        || (" " + phrase).hasSuffix(" stop listening")
        || (" " + phrase).hasSuffix(" cancel dictation")
      {
        cancel()
        onStop?()
        return
      }
      let id = generation
      if transcript.isEmpty {
        onSpeechStart?()
        guard active, generation == id else { return }
      }
      let draft = text.trimmingCharacters(in: .whitespacesAndNewlines)
      guard final || transcript != draft else { return }
      transcript = draft
      pause?.cancel()
      if holding {
        // A pause, a partial result or even a final result while pressed
        // cannot deliver an action. Wait for both a final and the release.
        guard final else { return }
        let released = hold == .finishing
        hold = .ready
        if released {
          complete()
        } else {
          status = "Microphone off · Release to send"
          stopCapture()
        }
      } else if final {
        submitTurn()
      } else if conversational || onCommand != nil {
        if conversational {
          scheduleTimeout()
          onDraft?(draft)
        }
        let delay = conversational ? utterancePause : .milliseconds(1700)
        pause = Task { [weak self] in
          do { try await Task.sleep(for: delay) } catch { return }
          guard let self, self.active, self.generation == id, !Task.isCancelled else { return }
          self.submitTurn()
        }
      }
    }
  }
}

@MainActor
private final class VoiceMicrophone {
  private let engine = AVAudioEngine()
  private let recognizer: SFSpeechRecognizer
  private let sink = VoiceBuffer()

  static func authorized(hold: Bool) async throws -> VoiceMicrophone? {
    // A system prompt can take focus away from the held shortcut. Require a
    // fresh press after setup instead of trusting an old key-down event.
    let needsPrompt =
      hold
      && (SFSpeechRecognizer.authorizationStatus() != .authorized
        || AVCaptureDevice.authorizationStatus(for: .audio) != .authorized)
    let languages = Locale.preferredLanguages + [Locale.current.identifier, "en-US"]
    guard
      let recognizer = languages.lazy.compactMap({
        SFSpeechRecognizer(locale: Locale(identifier: $0))
      }).first(where: { $0.supportsOnDeviceRecognition })
    else { throw Failure("On-device speech recognition is unavailable for this language.") }

    let authorized = await withCheckedContinuation { continuation in
      SFSpeechRecognizer.requestAuthorization { @Sendable status in
        continuation.resume(returning: status == .authorized)
      }
    }
    try Task.checkCancellation()
    guard authorized else { throw Voice.Permission.speech }
    guard await AVCaptureDevice.requestAccess(for: .audio) else {
      throw Voice.Permission.microphone
    }
    try Task.checkCancellation()
    guard recognizer.isAvailable, recognizer.supportsOnDeviceRecognition else {
      throw Failure("On-device speech recognition is unavailable.")
    }
    if needsPrompt { return nil }
    return try VoiceMicrophone(recognizer)
  }

  private init(_ recognizer: SFSpeechRecognizer) throws {
    self.recognizer = recognizer
    let input = engine.inputNode
    let format = input.outputFormat(forBus: 0)
    guard format.sampleRate > 0, format.channelCount > 0 else {
      throw Failure("No microphone available.")
    }
    let sink = self.sink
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
      throw error
    }
  }

  func recognize(conversation: Bool, _ receive: @escaping Voice.Receiver) throws -> Voice.Close {
    guard engine.isRunning, recognizer.isAvailable, recognizer.supportsOnDeviceRecognition else {
      throw Failure("On-device speech recognition is unavailable.")
    }
    let request = SFSpeechAudioBufferRecognitionRequest()
    request.requiresOnDeviceRecognition = true
    request.shouldReportPartialResults = true
    request.taskHint = conversation ? .dictation : .confirmation
    sink.begin(request)
    let task = recognizer.recognitionTask(with: request) { @Sendable result, error in
      let event: Voice.Event
      if let result, error == nil {
        event = .text(result.bestTranscription.formattedString, final: result.isFinal)
      } else {
        event = .failed
      }
      Task { @MainActor in receive(event) }
    }
    return { [sink] in
      sink.end()
      task.cancel()
    }
  }

  func stop() {
    engine.stop()
    engine.inputNode.removeTap(onBus: 0)
    sink.end()
  }
}

// The tap runs off the main actor. Never append to a request after ending it.
private final class VoiceBuffer: @unchecked Sendable {
  private let lock = NSLock()
  private var request: SFSpeechAudioBufferRecognitionRequest?

  func begin(_ request: SFSpeechAudioBufferRecognitionRequest) {
    lock.withLock { self.request = request }
  }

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
