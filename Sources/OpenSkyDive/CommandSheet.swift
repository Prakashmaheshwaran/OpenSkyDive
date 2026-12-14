import SwiftUI

struct CommandSheet: View {
  let apply: (Planner.Plan) -> Void
  @Environment(\.dismiss) private var dismiss
  @StateObject private var voice = Voice()
  @StateObject private var model = CommandDraft()

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text("Plan one step").font(.title2.bold())
      Text("Try “Find Export”, “Click Increment” or “Press Space on Increment”.")
      TextField("Type or dictate a command", text: $model.text, axis: .vertical)
        .lineLimit(2...4).textFieldStyle(.roundedBorder).disabled(voice.active || model.job != nil)
        .onChange(of: model.text) {
          model.plan = nil
          model.error = nil
        }
      HStack {
        if voice.active {
          Button("Finish") { voice.finish() }
          Button("Discard recording") {
            voice.cancel()
            model.text = ""
          }
        } else {
          Button("Dictate", systemImage: "mic") {
            model.text = ""
            model.plan = nil
            voice.start()
          }.disabled(model.job != nil)
        }
        Text(voice.status).font(.callout).foregroundStyle(.secondary)
      }
      Text("Dictation runs on this Mac. Say “Stop” to discard a recording.")
        .font(.callout).foregroundStyle(.secondary)
      Divider()
      if let plan = model.plan {
        LabeledContent("Action", value: plan.action?.rawValue ?? "Preview only")
        LabeledContent("Target", value: plan.target)
        if let expected = plan.expected { LabeledContent("Check afterward", value: expected) }
        Text(plan.source).font(.caption).foregroundStyle(.secondary)
      } else if let error = model.error {
        Text(error).foregroundStyle(.orange)
      } else {
        Text("Review the plan before loading it. No input is sent here.").foregroundStyle(
          .secondary)
      }
      HStack {
        Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
        Spacer()
        if let plan = model.plan {
          Button("Load plan") {
            apply(plan)
            dismiss()
          }.buttonStyle(.borderedProminent)
        } else if model.job != nil {
          ProgressView().controlSize(.small)
        } else {
          Button("Preview plan") {
            model.preview()
          }.disabled(
            voice.active || model.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
          )
          .buttonStyle(.borderedProminent)
        }
      }
    }.padding(24).frame(width: 520)
      .onChange(of: voice.transcript) { model.text = voice.transcript }
      .onDisappear {
        model.job?.cancel()
        voice.cancel()
      }
  }
}

@MainActor
final class CommandDraft: ObservableObject {
  @Published var text = ""
  @Published var plan: Planner.Plan?
  @Published var error: String?
  @Published var job: Task<Void, Never>?

  func preview() {
    guard job == nil else { return }
    error = nil
    let command = text
    job = Task {
      defer { job = nil }
      do {
        let proposed = try await Planner.plan(command)
        try Task.checkCancellation()
        if command == text { plan = proposed }
      } catch {
        if !Task.isCancelled { self.error = error.localizedDescription }
      }
    }
  }
}
