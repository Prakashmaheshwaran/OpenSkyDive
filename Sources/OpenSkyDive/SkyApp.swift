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
  @Published var live = false
  @Published var query = "Export"
  @Published var image: CGImage?
  @Published var detection: Detection?
  @Published var status = "Ready"
  @Published var report: Benchmark?
  @Published var busy = false
  private var revision = 0
  private var job: Task<Void, Never>?

  func clear() {
    job?.cancel()
    job = nil
    revision += 1
    busy = false
    image = nil
    detection = nil
    status = "Ready"
  }

  func stop() {
    clear()
    status = "Stopped"
  }

  func start(_ message: String, operation: @escaping @MainActor () async throws -> Void) {
    clear()
    let active = revision
    busy = true
    status = message
    job = Task {
      defer { if revision == active { busy = false } }
      do {
        try Task.checkCancellation()
        try await operation()
      } catch {
        if revision == active { status = error.localizedDescription }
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

  func benchmark() {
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
          Text("Apple Vision · Local processing").foregroundStyle(.secondary)
        }
        Spacer()
        Label("Preview only", systemImage: "eye").foregroundStyle(.secondary)
      }
      Picker("Source", selection: $lab.live) {
        Text("Sample").tag(false)
        Text("Main display").tag(true)
      }.pickerStyle(.segmented).labelsHidden().disabled(lab.busy)
      if lab.live {
        Text(
          "Scan captures the main display once, excluding this app. Screen Recording access is required. Clear removes the preview."
        ).font(.callout)
      } else {
        Picker("Sample", selection: $lab.scene) {
          ForEach(Scene.allCases, id: \.self) { option in Text(option.rawValue).tag(option) }
        }.disabled(lab.busy)
      }
      HStack {
        TextField("Exact label", text: $lab.query).textFieldStyle(.roundedBorder).disabled(lab.busy)
        if lab.busy {
          Button("Stop", action: lab.stop).keyboardShortcut(.cancelAction)
        } else {
          Button("Scan") { lab.scan(lab.live ? nil : lab.scene, target: target) }
            .keyboardShortcut(.defaultAction).disabled(target.isEmpty)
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
          Text("Synthetic OCR benchmark").font(.headline)
          if let r = lab.report {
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
      .onAppear { lab.scan(lab.scene, target: target) }
      .onChange(of: lab.live) { lab.clear() }
      .onChange(of: lab.scene) { if !lab.live { lab.scan(lab.scene, target: target) } }
      .onChange(of: lab.query) { lab.clear() }
      .onDisappear { lab.clear() }
  }
}
