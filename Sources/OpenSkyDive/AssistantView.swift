import SwiftUI

struct AssistantView: View {
  @ObservedObject var model: AssistantModel
  @ObservedObject private var voice: Voice
  private let mint = Color(red: 0.41, green: 0.94, blue: 0.79)
  private let ink = Color(red: 0.055, green: 0.085, blue: 0.135)

  init(model: AssistantModel) {
    self.model = model
    voice = model.voice
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack(spacing: 8) {
        Image(systemName: "cursorarrow.rays").foregroundStyle(mint).font(
          .system(size: 16, weight: .semibold))
        Text("OpenSkyDive").font(.system(size: 13, weight: .semibold))
        Spacer()
        if model.busy {
          Text(model.progress).monospacedDigit()
          Button("Stop  ⎋", action: model.stop).foregroundStyle(.orange)
            .accessibilityLabel("Stop task")
        } else {
          Text(voice.active ? "Listening on this Mac" : "⌥ Space").foregroundStyle(.secondary)
          Button {
            AssistantShell.shared.hide()
          } label: {
            Image(systemName: "xmark").frame(width: 20, height: 20)
          }.accessibilityLabel("Hide OpenSkyDive")
        }
      }.font(.system(size: 12, weight: .medium))
      if model.busy {
        HStack(spacing: 12) {
          if model.approval == nil { ProgressView().controlSize(.small) }
          Text(model.status).font(.system(size: 19, weight: .medium)).lineLimit(2)
          Spacer()
          if model.approval != nil {
            Button("Confirm") { model.resolve(true) }
              .buttonStyle(.borderedProminent).tint(mint).foregroundStyle(ink)
              .controlSize(.large)
          }
        }
        if let detail = model.approval {
          ScrollView { Text(verbatim: detail).frame(maxWidth: .infinity, alignment: .leading) }
            .frame(height: detail.count > 55 ? 80 : 24)
            .font(.system(size: 15)).foregroundStyle(.secondary)
        }
      } else {
        HStack(spacing: 10) {
          TextField("What would you like to do?", text: $model.command)
            .textFieldStyle(.plain).font(.system(size: 19)).onSubmit { model.submit() }
            .disabled(voice.active)
          Button {
            model.toggleVoice()
          } label: {
            Image(systemName: voice.active ? "waveform" : "mic.fill")
              .font(.system(size: 17, weight: .medium)).frame(width: 36, height: 36)
              .foregroundStyle(voice.active ? mint : .white)
              .background(.white.opacity(0.10), in: Circle())
          }.help("Dictate a command (⌥⇧Space)").accessibilityLabel(
            voice.active ? "Finish dictation" : "Dictate")
          if voice.active {
            Button {
              voice.cancel()
            } label: {
              Image(systemName: "stop.fill").frame(width: 36, height: 36)
                .background(.red.opacity(0.7), in: Circle())
            }.accessibilityLabel("Cancel dictation")
          } else {
            Button {
              model.submit()
            } label: {
              Image(systemName: "arrow.up").font(.system(size: 17, weight: .bold))
                .frame(width: 36, height: 36).foregroundStyle(ink).background(mint, in: Circle())
            }.disabled(model.command.isEmpty).opacity(model.command.isEmpty ? 0.45 : 1)
              .accessibilityLabel("Run command")
          }
        }
        if voice.active || !model.status.isEmpty {
          HStack {
            Text(voice.active ? voice.status : model.status)
              .font(.system(size: 13)).foregroundStyle(
                model.failed ? Color.orange : .white.opacity(0.76)
              )
              .fixedSize(horizontal: false, vertical: true)
            if model.needsAccess {
              Spacer()
              Button("Open Settings") {
                // Register the running app with macOS only after an explicit user request.
                _ = AXIsProcessTrustedWithOptions(
                  ["AXTrustedCheckOptionPrompt": true] as CFDictionary)
                if let url = URL(
                  string:
                    "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
                {
                  NSWorkspace.shared.open(url)
                }
              }.foregroundStyle(mint)
            }
          }
        } else if model.command.isEmpty {
          HStack(spacing: 7) {
            ForEach(["Open Calculator", "Scroll down", "Find “Export”"], id: \.self) { example in
              Button {
                model.command = example
              } label: {
                Text(example).font(.system(size: 12, weight: .medium))
                  .padding(.horizontal, 11).padding(.vertical, 6)
                  .background(.white.opacity(0.07), in: Capsule())
              }
            }
          }.foregroundStyle(.white.opacity(0.8))
        }
      }
    }
    .padding(.horizontal, 20).padding(.vertical, 16).frame(width: 540, alignment: .leading)
    .fixedSize(horizontal: false, vertical: true)
    .buttonStyle(.plain).foregroundStyle(.white).colorScheme(.dark)
    .background(
      LinearGradient(
        colors: [Color(red: 0.10, green: 0.17, blue: 0.24), ink],
        startPoint: .topLeading, endPoint: .bottomTrailing), in: RoundedRectangle(cornerRadius: 22)
    )
    .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(.white.opacity(0.16)))
    .onChange(of: voice.active) {
      if !voice.active && !model.busy {
        model.status = voice.status
      }
    }
    .onChange(of: model.command) {
      if !model.busy && !voice.active && !model.command.isEmpty { model.clearFeedback() }
    }
  }
}
