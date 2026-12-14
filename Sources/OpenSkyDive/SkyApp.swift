import SwiftUI

struct SkyApp: App {
  var body: some SwiftUI.Scene {
    Window("OpenSkyDive", id: "lab") {
      LabView()
    }.windowResizability(.contentMinSize)
  }
}

@MainActor
final class Lab: ObservableObject {
  @Published var scene = Scene.single
  enum Source: String, CaseIterable {
    case sample = "Sample"
    case display = "Main display"
    case controls = "Accessibility"
    case combined = "Combined"
  }
  @Published var source = Source.sample
  @Published var action: ControlledInput.Action?
  @Published var drafting = false
  @Published var expected = ""
  private var verifying = false
  private var review: ReviewPanel?
  private var stream = StreamWindow()
  @Published var watching = false
  @Published var moving = false
  @Published var motionReport: MotionBenchmark?
  @Published var query = "Export"
  @Published var image: CGImage?
  @Published var detection: Detection?
  @Published var status = "Ready"
  @Published var report: Benchmark?
  @Published var busy = false
  private var revision = 0
  private var job: Task<Void, Never>?

  func clear() {
    review?.orderOut(nil)
    review = nil
    action = nil
    expected = ""
    verifying = false
    job?.cancel()
    job = nil
    watching = false
    stream = StreamWindow()
    revision += 1
    busy = false
    image = nil
    detection = nil
    status = "Ready"
  }

  func apply(_ plan: Planner.Plan) {
    clear()
    query = plan.target
    action = plan.action
    expected = plan.expected ?? ""
    status = "Plan loaded · Inspect to locate the target"
  }

  func stop() {
    let metrics = watching ? stream.metrics : nil
    let sent = verifying
    clear()
    if let metrics {
      status = metrics.summary
      return
    }
    status = sent ? "Input sent · Verification stopped" : "Stopped"
  }

  func start(_ message: String, operation: @escaping @MainActor () async throws -> Void) {
    clear()
    let active = revision
    busy = true
    status = message
    job = Task {
      defer {
        if revision == active {
          busy = false
          watching = false
        }
      }
      do {
        try Task.checkCancellation()
        try await operation()
      } catch {
        if revision == active {
          image = nil
          detection = nil
          status = error.localizedDescription
        }
      }
    }
  }

  func scan(_ scene: Scene?, target: String) {
    start("Looking for a match…") {
      let start = ContinuousClock.now
      let frame: CGImage
      if let scene {
        frame = try scene.render()
      } else {
        let capture = try await Capture.mainDisplay()
        try Task.checkCancellation()
        frame = try await capture.screenshot()
      }
      let result = try await Self.detect(target, in: frame)
      try Task.checkCancellation()
      let elapsed = start.duration(to: .now)
      let checked = result.checked(age: elapsed)
      self.image = frame
      self.detection = checked
      self.status = checked.summary + " · " + String(milliseconds(elapsed)) + " ms"
    }
  }

  nonisolated static func detect(_ target: String, in image: CGImage) async throws -> Detection {
    try Task.checkCancellation()
    return try VisionGrounder().locate(target, in: image)
  }

  func watch(target: String) {
    let sample = source == .sample
    start("Starting stream…") {
      let consume: @Sendable (Monitor.Frames) async throws -> Void = { frames in
        try await Monitor.consume(frames, target: target) { observation in
          await MainActor.run {
            guard !Task.isCancelled else { return }
            self.stream.record(observation)
            self.image = observation.frame.image
            self.detection = observation.result
            self.status = observation.summary
          }
        }
      }
      if sample {
        try await consume(Monitor.samples())
      } else {
        try await DisplayStream.withFrames(consume)
      }
      try Task.checkCancellation()
      self.stop()
    }
    watching = true
  }

  func inspect(target: String) {
    let combined = source == .combined
    let requested = combined ? action : nil
    let expectation = expected
    start("Switch to the target window…") {
      for second in (1...4).reversed() {
        self.status = "Switch to the target window · \(second) s"
        try await Task.sleep(for: .seconds(1))
      }
      let start = ContinuousClock.now
      if combined {
        let result = try await Fusion.find(target)
        try Task.checkCancellation()
        self.image = result.image
        self.detection = result.preview
        self.status = result.summary
        if let requested, case .found(let frame) = result.global {
          do {
            let ticket = try ControlledInput(target: target, result: result)
            let outcome = try Outcome(expected: expectation, result: result)
            try await self.requestReview(ticket, action: requested, frame: frame, outcome: outcome)
          } catch is CancellationError {
            throw CancellationError()
          } catch {
            self.status = "Preview only · " + error.localizedDescription
          }
        }
        return
      }
      let result = try await Accessibility.find(target)
      try Task.checkCancellation()
      self.detection = result
      self.status = result.summary + " · " + String(milliseconds(start.duration(to: .now))) + " ms"
    }
  }

  private func requestReview(
    _ ticket: ControlledInput, action: ControlledInput.Action, frame: CGRect, outcome: Outcome?
  ) async throws {
    let active = revision
    let deadline = ContinuousClock.now + .seconds(20)
    review = try ReviewPanel.makePanel(
      app: ticket.appName, label: ticket.target,
      action: action == .click ? "Click once" : "Press Space",
      target: frame, expected: outcome?.expected
    ) { [weak self] approved in
      guard let self, self.revision == active, self.review != nil else { return }
      if !approved || ContinuousClock.now >= deadline {
        self.stop()
        return
      }
      self.start("Rechecking the button…") {
        try await ticket.confirm(action, outcome: outcome)
        if let outcome {
          self.verifying = true
          self.status = "Input sent · Checking for “\(outcome.expected)”…"
          let result = try await outcome.verify()
          try Task.checkCancellation()
          self.verifying = false
          self.status = "Input sent · " + result.summary
          return
        }
        self.status = "Sent \(action.rawValue) to \(ticket.appName) · \(ticket.target)"
      }
    }
    review?.orderFrontRegardless()
    status = "Waiting for confirmation · \(ticket.appName)"
    try await Task.sleep(until: deadline, clock: .continuous)
    try Task.checkCancellation()
    review?.orderOut(nil)
    review = nil
    status = "Confirmation expired · No input sent"
  }

  func benchmark() {
    if moving {
      motionReport = nil
      start("Benchmarking moving targets…") {
        let result = try await MotionBenchmark.run()
        try Task.checkCancellation()
        self.motionReport = result
        self.status =
          "Changing frames · \(result.falseProposals) false proposals · \(result.missedTargets) missed"
      }
      return
    }
    report = nil
    start("Benchmarking Vision…") {
      let metrics = try await Benchmark.run()
      try Task.checkCancellation()
      self.report = metrics
      self.status = "Benchmark complete"
    }
  }
}

struct LabView: View {
  @StateObject private var lab = Lab()
  private var target: String { lab.query.trimmingCharacters(in: .whitespacesAndNewlines) }

  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      HStack {
        Image(systemName: "scope").font(.largeTitle).foregroundStyle(.teal)
        VStack(alignment: .leading) {
          Text("Perception lab").font(.title2.bold())
          Text(
            lab.source == .combined
              ? "Accessibility + Vision · Local processing"
              : lab.source == .controls
                ? "Accessibility · Local processing" : "Apple Vision · Local processing"
          ).foregroundStyle(.secondary)
        }
        Spacer()
        Label(
          lab.watching
            ? (lab.source == .sample ? "Sample running" : "Screen capture on")
            : (lab.source == .combined ? "Confirm before input" : "Preview only"),
          systemImage: lab.watching ? "record.circle" : "eye"
        )
        .foregroundStyle(lab.watching ? Color.orange : Color.secondary)
      }
      Picker("Source", selection: $lab.source) {
        ForEach(Lab.Source.allCases, id: \.self) { Text($0.rawValue).tag($0) }
      }.pickerStyle(.segmented).labelsHidden().disabled(lab.busy)
      switch lab.source {
      case .display:
        Text(
          "Scan once or watch the main display until Stop. Requires Screen Recording. This app is excluded."
        ).font(.callout)
      case .controls:
        Text(
          "Select Inspect, then switch apps within four seconds. Reads control labels in the focused window with Accessibility permission."
        ).font(.callout)
      case .combined:
        VStack(alignment: .leading, spacing: 8) {
          HStack {
            Button("Plan command…", systemImage: "text.bubble") {
              lab.drafting = true
            }.disabled(lab.busy)
            Picker("After matching", selection: $lab.action) {
              Text("Preview only").tag(ControlledInput.Action?.none)
              Text("Review click").tag(ControlledInput.Action?.some(.click))
              Text("Review Space").tag(ControlledInput.Action?.some(.space))
            }.pickerStyle(.segmented).labelsHidden().disabled(lab.busy)
          }
          if lab.action != nil {
            TextField("Optional new text to check after input", text: $lab.expected)
              .textFieldStyle(.roundedBorder)
          }
          Text(
            "Inspect, then switch apps within four seconds. Requires Screen Recording and Accessibility. Space requires a focused button."
          )
          .font(.callout)
        }
      case .sample:
        Picker("Sample", selection: $lab.scene) {
          ForEach(Scene.allCases, id: \.self) { option in Text(option.rawValue).tag(option) }
        }.disabled(lab.busy)
      }
      HStack {
        TextField(
          "Exact label",
          text: Binding(
            get: { lab.query },
            set: { value in
              lab.clear()
              lab.query = value
            })
        ).textFieldStyle(.roundedBorder).disabled(lab.busy)
        if lab.busy {
          Button("Stop", action: lab.stop).keyboardShortcut(.cancelAction)
        } else {
          if lab.source == .controls || lab.source == .combined {
            Button("Inspect") { lab.inspect(target: target) }.keyboardShortcut(.defaultAction)
              .disabled(target.isEmpty)
          } else {
            Button("Scan") { lab.scan(lab.source == .display ? nil : lab.scene, target: target) }
              .keyboardShortcut(.defaultAction).disabled(target.isEmpty)
            Button(lab.source == .sample ? "Watch demo" : "Watch") { lab.watch(target: target) }
              .disabled(target.isEmpty)
          }
        }
        Button("Clear", action: lab.clear).disabled(lab.busy)
      }.controlSize(.large)
      ZStack {
        RoundedRectangle(cornerRadius: 12).fill(.black.opacity(0.08))
        if let image = lab.image {
          Image(decorative: image, scale: 1)
            .resizable().scaledToFit()
            .overlay {
              if case .found(let box) = lab.detection {
                GeometryReader { geo in
                  let sx = geo.size.width / CGFloat(image.width)
                  let sy = geo.size.height / CGFloat(image.height)
                  RoundedRectangle(cornerRadius: 5)
                    .stroke(.mint, lineWidth: 3)
                    .frame(width: box.width * sx + 10, height: box.height * sy + 8)
                    .position(x: box.midX * sx, y: box.midY * sy)
                }
              }
            }.padding(12)
        } else if lab.source == .controls {
          ContentUnavailableView(
            lab.detection?.summary ?? "Inspect a window", systemImage: "accessibility",
            description: Text("Main display · Global points · No screen capture"))
        } else if lab.busy {
          ProgressView()
        } else {
          ContentUnavailableView(
            "Ready to scan", systemImage: "viewfinder",
            description: Text("Find a visible label without sending input."))
        }
      }.frame(minHeight: 235)
      Label(lab.status, systemImage: "viewfinder").font(.body.monospacedDigit()).textSelection(
        .enabled)
      Divider()
      HStack {
        VStack(alignment: .leading, spacing: 4) {
          Picker("Benchmark", selection: $lab.moving) {
            Text("Repeated frames").tag(false)
            Text("Changing frames").tag(true)
          }.pickerStyle(.segmented).labelsHidden().disabled(lab.busy).frame(width: 300)
          if lab.moving {
            if let r = lab.motionReport {
              Text(
                String(
                  format: "%d/%d correct · p50 %.1f ms · p95 %.1f ms", r.correct, r.samples,
                  r.p50Milliseconds, r.p95Milliseconds)
              ).monospacedDigit()
            } else {
              Text("40 generated frames · Moving, duplicate and missing targets").foregroundStyle(
                .secondary)
            }
          } else if let r = lab.report {
            Text(
              String(
                format: "%d/%d correct · p50 %.1f ms · p95 %.1f ms", r.correct, r.samples,
                r.p50Milliseconds, r.p95Milliseconds)
            ).monospacedDigit()
          } else {
            Text("3 generated scenes · 30 measured scans").foregroundStyle(.secondary)
          }
        }
        Spacer()
        Button("Run benchmark", action: lab.benchmark).disabled(lab.busy)
      }
    }.padding(24).frame(minWidth: 580, idealWidth: 720, minHeight: 560, idealHeight: 640)
      .onAppear { if lab.source == .sample { lab.scan(lab.scene, target: target) } }
      .onChange(of: lab.source) { lab.clear() }
      .onChange(of: lab.scene) { if lab.source == .sample { lab.scan(lab.scene, target: target) } }
      .sheet(isPresented: $lab.drafting) { CommandSheet(apply: lab.apply) }
      .onDisappear { lab.clear() }
  }
}
