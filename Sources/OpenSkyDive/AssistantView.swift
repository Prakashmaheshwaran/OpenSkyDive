import SwiftUI

struct AssistantView: View {
  @ObservedObject var model: AssistantModel
  @ObservedObject private var voice: Voice
  @ObservedObject private var runtime = LocalRuntime.shared
  private let shell = AssistantShell.shared
  private let mint = Color(red: 0.41, green: 0.94, blue: 0.79)
  private let ink = Color(red: 0.055, green: 0.085, blue: 0.135)

  init(model: AssistantModel) {
    self.model = model
    voice = model.voice
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 15) {
      header
      switch model.panelState {
      case .settings: preferences
      case .working, .review: work
      case .setup: setup
      case .typing, .listening:
        if model.historyOpen { session }
        if let attachment = model.attachment { attachmentBanner(attachment) }
        composer
        if !model.historyOpen { feedback }
        if (voice.conversational || model.watchingWindow) && model.access
          && !model.options.model.needsConsent && model.attachment == nil
        {
          HStack(spacing: 8) {
            Button(action: model.toggleWindowWatch) {
              Label(
                model.watchingWindow ? "Watching changes" : "Watch changes",
                systemImage: model.watchingWindow ? "eye.fill" : "eye"
              )
              .foregroundStyle(model.watchingWindow ? ink : mint)
              .padding(.horizontal, 10).padding(.vertical, 5)
              .background(model.watchingWindow ? mint : mint.opacity(0.1), in: Capsule())
            }.disabled(!model.canWatchWindow && !model.watchingWindow)
              .help(
                model.watchingWindow
                  ? "Stop watching this window" : "Follow visible settings and labels during voice")
            if model.watchingWindow {
              Text(verbatim: model.frontApp ?? "This window").lineLimit(1).truncationMode(.middle)
              Spacer(minLength: 0)
              Text(voice.active ? "Last 12s · On this Mac" : "Last 12s · Next request only")
                .foregroundStyle(.secondary).fixedSize()
            } else {
              Text("Ask what just changed in this window").foregroundStyle(.secondary)
            }
          }.font(.system(size: 12))
          if model.canWatchImages || model.watchingImages {
            HStack(spacing: 8) {
              Button(action: model.toggleImageWatch) {
                Label(
                  "Include images",
                  systemImage: model.watchingImages ? "checkmark.square.fill" : "square"
                ).foregroundStyle(mint)
              }
              .accessibilityValue(model.watchingImages ? "On" : "Off")
              .help("Compare recent images of the front window on this Mac.")
              Text(
                model.watchingImages
                  ? (model.visualSampleAvailable
                    ? "Keeping recent views on this Mac"
                    : "Waiting for a window without text fields")
                  : "Compare visual changes on this Mac"
              ).foregroundStyle(.secondary).lineLimit(2)
            }.font(.system(size: 12))
          }
        }
        if voice.active {
          HStack {
            Text(voice.status).foregroundStyle(mint)
            Spacer()
            Button(action: model.stop) {
              Label("Stop" + (shell.stopShortcut.map { "  " + $0 } ?? ""), systemImage: "stop.fill")
            }.fixedSize().accessibilityLabel("Stop listening")
          }.font(.system(size: 12))
        } else {
          footer
        }
      }
    }
    .padding(.horizontal, 20).padding(.vertical, 16).frame(width: 556, alignment: .leading)
    .fixedSize(horizontal: false, vertical: true)
    .buttonStyle(.plain).foregroundStyle(.white).colorScheme(.dark)
    .background(
      LinearGradient(
        colors: [Color(red: 0.091, green: 0.165, blue: 0.218), ink],
        startPoint: .topLeading, endPoint: .bottomTrailing), in: RoundedRectangle(cornerRadius: 22)
    )
    .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(.white.opacity(0.16)))
    .onChange(of: model.requiresSetup) {
      if !model.requiresSetup { shell.focusComposer() }
    }
    .onChange(of: voice.active) {
      if !voice.active { shell.focusComposer() }
    }
    .onChange(of: model.command) {
      if !model.busy && !voice.active {
        model.prepare(model.command)
        if !model.command.isEmpty { model.clearFeedback() }
      }
    }
  }

  private var header: some View {
    HStack(spacing: 9) {
      Image(systemName: "cursorarrow.rays").foregroundStyle(mint)
        .font(.system(size: 16, weight: .semibold))
      Text("OpenSkyDive").font(.system(size: 13, weight: .semibold))
      if model.settingsOpen {
        Text("Settings").foregroundStyle(.secondary)
        Spacer()
        Button("Done", action: model.toggleSettings).foregroundStyle(mint)
      } else if model.panelState == .setup {
        Spacer()
        Button("Model settings", action: model.toggleSettings).foregroundStyle(mint)
        icon("xmark", "Hide OpenSkyDive", action: shell.hide)
      } else {
        HStack(spacing: 5) {
          Circle().fill(model.options.model.needsConsent ? Color.orange : mint).frame(
            width: 5, height: 5)
          Text(model.options.model.badge)
        }.foregroundStyle(.white.opacity(0.7)).font(.system(size: 11, weight: .medium))
        Spacer()
        if model.busy {
          Text(model.progress).monospacedDigit().foregroundStyle(.secondary)
          Button(action: model.stop) {
            HStack(spacing: 6) {
              Label("Stop", systemImage: "stop.fill")
              if let key = shell.stopShortcut { Text(key).opacity(0.83) }
            }.padding(.horizontal, 11).padding(.vertical, 5).background(
              .red.opacity(0.72), in: Capsule())
          }.help("Stop pending steps and end the voice session").accessibilityLabel("Stop task")
        } else {
          HStack(spacing: 0) {
            modeButton("Act", guide: false)
            modeButton("Guide", guide: true)
          }.padding(2).background(.white.opacity(0.065), in: Capsule())
          if model.hasContext {
            if !voice.active {
              icon(
                "clock.arrow.circlepath",
                model.historyOpen ? "Hide recent conversation" : "Show recent conversation",
                action: model.toggleHistory
              )
              .foregroundStyle(model.historyOpen ? mint : Color.white)
            }
            icon("plus.bubble", "New session", action: model.newSession)
          }
          icon("slider.horizontal.3", "Settings (⌘ ,)", action: model.toggleSettings)
          icon("xmark", "Hide OpenSkyDive", action: shell.hide)
        }
      }
    }.font(.system(size: 12, weight: .medium))
  }

  private func modeButton(_ title: String, guide: Bool) -> some View {
    let selected = model.options.guideOnly == guide
    return Button {
      model.options.guideOnly = guide
    } label: {
      Text(title).font(.system(size: 11, weight: .semibold))
        .padding(.horizontal, 10).padding(.vertical, 4)
        .foregroundStyle(selected ? .white : .white.opacity(0.55))
        .background(selected ? .white.opacity(0.15) : .clear, in: Capsule())
    }.help(
      guide ? "Point and explain without changing anything" : "Let the assistant operate your Mac"
    )
    .accessibilityAddTraits(selected ? .isSelected : [])
  }

  private func icon(_ name: String, _ description: String, action: @escaping () -> Void)
    -> some View
  {
    Button(action: action) {
      Image(systemName: name).font(.system(size: 13, weight: .medium))
        .frame(width: 22, height: 24).contentShape(Rectangle())
    }.help(description).accessibilityLabel(description)
  }

  private func primary(_ title: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Text(verbatim: title).font(.system(size: 13, weight: .semibold))
        .padding(.horizontal, 14).padding(.vertical, 8)
        .foregroundStyle(ink).background(mint, in: Capsule())
    }.fixedSize()
  }

  private var setup: some View {
    VStack(alignment: .leading, spacing: 12) {
      switch model.options.model {
      case .apple, .local:
        if model.options.model == .apple && runtime.supported {
          Text("Choose how to run OpenSkyDive").font(.system(size: 19, weight: .medium))
          HStack {
            Text(OnDeviceModel.status).foregroundStyle(.secondary)
            Spacer()
            icon(
              "arrow.clockwise", "Check Apple Intelligence again", action: model.refreshPermissions)
          }
        }
        if runtime.supported {
          if model.options.model == .apple { Divider() }
          localSetup
        } else {
          Text(runtime.hardware.guidance)
        }
      case .openAI:
        Text(
          "Add your OpenAI API key in Model settings, or choose another model. API charges apply.")
      case .ollama:
        Text("Enter the name of an installed Ollama model in Model settings.")
      case .server:
        Text("Enter your local server’s model ID and port (1024–65535) in Model settings.")
      case .openRouter:
        Text("Enter an OpenRouter model ID and its API key in Model settings. API charges apply.")
      }
    }.font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
  }

  @ViewBuilder private var localSetup: some View {
    if !runtime.supported {
      Text(runtime.hardware.guidance).foregroundStyle(.orange)
    } else if runtime.installed {
      HStack(spacing: 12) {
        switch runtime.readiness {
        case .unchecked:
          Text("Qwen3.5 9B is installed. Load it to check this Mac can run it.")
        case .loading:
          ProgressView().controlSize(.small)
          Text("Loading Qwen3.5 9B on this Mac…")
        case .ready:
          Label("Qwen3.5 9B · Ready on this Mac", systemImage: "checkmark.circle.fill")
            .foregroundStyle(mint)
        case .failed(let message):
          Text(message).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
        }
        Spacer(minLength: 0)
        if runtime.readiness == .loading {
          Button("Cancel", action: runtime.cancel).foregroundStyle(mint)
        } else if model.options.model != .local || !runtime.ready {
          let action = runtime.readiness == .unchecked ? "Load model" : "Retry loading"
          primary(model.options.model != .local ? "Use Local Vision" : action) {
            model.selectModel(.local)
            if !model.settingsOpen { model.savePreferences() }
            runtime.prepare(retry: true)
          }
        }
      }
    } else {
      HStack(spacing: 16) {
        VStack(alignment: .leading, spacing: 5) {
          Text("Local Vision · Qwen3.5 9B").font(.system(size: 14, weight: .semibold))
          Text(
            "No account needed. Downloads from GitHub and Ollama. Allow 9 GB of free storage. We recommend 16 GB or more of unified memory."
          )
          .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
          if ProcessInfo.processInfo.physicalMemory < 16 * 1_073_741_824 {
            Text("This Mac has less memory. Qwen may run slowly or fail to load.")
              .foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
          }
        }
        Spacer(minLength: 0)
        if runtime.installing {
          Button("Cancel download", action: runtime.cancel).foregroundStyle(mint).fixedSize()
        } else {
          primary("Download 7.8 GB", action: model.installLocalModel)
        }
      }
      if !runtime.progress.isEmpty {
        HStack {
          if runtime.installing { ProgressView().controlSize(.small) }
          Text(runtime.progress).foregroundStyle(runtime.installing ? .white : .orange)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
    }
  }

  private var microphone: some View {
    Button(action: model.toggleVoice) {
      Image(systemName: voice.active ? "waveform" : "mic.fill")
        .font(.system(size: 16, weight: .medium)).frame(width: 36, height: 36)
        .foregroundStyle(voice.active ? ink : .white)
        .background(voice.active ? mint : .white.opacity(0.10), in: Circle())
    }.help(
      voice.active
        ? "End voice session" : "Start a voice session with on-device dictation (⌘ D in this panel)"
    )
    .accessibilityLabel(voice.active ? "Stop listening" : "Start voice session")
  }

  private var prompt: String {
    if case .ready(let source) = model.attachment {
      return source.draft
        ? "How should I revise the draft?" : "Ask about the selection or rewrite it…"
    }
    if model.hasContext { return "Follow up or start another task…" }
    if model.options.guideOnly { return "What would you like me to show you?" }
    return "What would you like me to do?"
  }

  private func attachmentBanner(_ attachment: AssistantModel.TextAttachment) -> some View {
    HStack(spacing: 8) {
      switch attachment {
      case .reading:
        ProgressView().controlSize(.small)
        Text("Checking the selection…")
      case .ready(let source):
        Image(systemName: source.draft ? "square.and.pencil" : "text.quote")
        Text(verbatim: (source.draft ? "Unsent draft" : "Selected text") + " · " + source.app)
          .lineLimit(1).truncationMode(.middle)
        Text("· \(source.text.count) characters · On this Mac").fixedSize()
      case .unavailable(let message):
        Text(verbatim: message).foregroundStyle(.orange).fixedSize(
          horizontal: false, vertical: true)
      }
      Spacer(minLength: 0)
      icon("xmark.circle.fill", "Remove attached text", action: model.removeAttachment)
    }.font(.system(size: 12, weight: .medium)).foregroundStyle(mint)
      .padding(.horizontal, 10).padding(.vertical, 4)
      .background(mint.opacity(0.08), in: RoundedRectangle(cornerRadius: 9))
  }

  private var session: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Text("Recent conversation").fontWeight(.semibold)
        Spacer()
        Text("This session only").foregroundStyle(.secondary)
      }.font(.system(size: 12))
      ScrollView {
        VStack(alignment: .leading, spacing: 12) {
          ForEach(Array(model.history.enumerated().reversed()), id: \.offset) { index, item in
            VStack(alignment: .leading, spacing: 5) {
              Text(verbatim: item.request).foregroundStyle(mint).fontWeight(.medium)
              Text(verbatim: item.outcome).foregroundStyle(.white.opacity(0.86))
            }.fixedSize(horizontal: false, vertical: true).frame(
              maxWidth: .infinity, alignment: .leading)
            if index > 0 { Divider() }
          }
        }.font(.system(size: 14)).textSelection(.enabled)
      }.frame(height: min(200, CGFloat(model.history.count) * 76))
    }.padding(13).background(.black.opacity(0.2), in: RoundedRectangle(cornerRadius: 12))
  }

  private var composer: some View {
    let empty = model.command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    return HStack(spacing: 10) {
      if voice.active {
        let cue =
          voice.listening
          ? (voice.holding ? "Release to send…" : "Listening…") : "Starting microphone…"
        Text(voice.transcript.isEmpty ? cue : voice.transcript)
          .foregroundStyle(voice.transcript.isEmpty ? .secondary : .primary)
          .frame(maxWidth: .infinity, alignment: .leading)
          .font(.system(size: 19)).lineLimit(3).truncationMode(.head)
        let edit = voice.editableDraft != nil && model.command.isEmpty
        icon(
          "keyboard", edit ? "Edit transcript before sending" : "Switch to typing",
          action: model.steer)
      } else {
        TextField(prompt, text: $model.command)
          .textFieldStyle(.plain).font(.system(size: 19)).onSubmit { model.submit() }
      }
      microphone
      if !voice.active {
        Button(action: model.submit) {
          Image(systemName: "arrow.up").font(.system(size: 17, weight: .bold))
            .frame(width: 36, height: 36).foregroundStyle(ink).background(mint, in: Circle())
        }.disabled(empty).opacity(empty ? 0.45 : 1).accessibilityLabel("Send request")
      }
    }
  }

  private var speedMenu: some View {
    Menu {
      Picker("Action speed", selection: $model.options.speed) {
        ForEach(ActionSpeed.allCases, id: \.self) { Text($0.rawValue).tag($0) }
      }.pickerStyle(.inline)
      Divider()
      Toggle("Also review navigation", isOn: $model.options.strictReview)
    } label: {
      Label(
        model.options.speed.rawValue,
        systemImage: model.options.strictReview ? "checkmark.shield" : "speedometer")
    }.menuStyle(.borderlessButton).labelStyle(.titleAndIcon).fixedSize()
      .accessibilityLabel(
        "Action speed: \(model.options.speed.rawValue). Navigation review \(model.options.strictReview ? "on" : "off")."
      )
      .help("Set the pace and choose whether to review app switches, scrolling and focus changes")
      .onChange(of: model.options.speed) { model.savePreferences() }
      .onChange(of: model.options.strictReview) { model.savePreferences() }
  }

  private var contextSummary: String {
    if model.options.model.needsConsent { return "Review before sharing" }
    if !model.access { return "Open apps only" }
    if let name = model.frontApp { return name }
    if model.options.guideOnly { return "Point and explain only" }
    return model.captureAccess && model.options.useImages ? "Front window" : "Accessible controls"
  }

  private var footer: some View {
    HStack(spacing: 12) {
      if !model.options.guideOnly { speedMenu }
      Button(action: model.toggleSettings) {
        HStack(spacing: 5) {
          Image(systemName: model.options.model.needsConsent ? "hand.raised" : "macwindow")
          Text(verbatim: contextSummary).lineLimit(1).truncationMode(.middle)
        }
      }.help("Current app and permissions. Click to review what OpenSkyDive can see.")
      if model.canAttach {
        Button(action: model.attachSelection) {
          Label("Use selection", systemImage: "text.quote")
        }.help(
          "Attach up to 2,048 selected characters from the current editor for one local request"
        )
        .fixedSize()
        Button(action: model.watchForNextQuestion) {
          Label("Watch", systemImage: "eye")
        }
        .help("Remember visible labels for your next question. Stops after 45 seconds.")
        .accessibilityLabel("Watch changes for the next request")
        .fixedSize()
      }
      Spacer(minLength: 0)
      if let key = shell.commandShortcut, !model.canAttach { Text("\(key)  Toggle") }
      Text("\(shell.voiceShortcut ?? "⌘ D")  Voice")
    }.font(.system(size: 12, weight: .medium)).foregroundStyle(.white.opacity(0.64))
  }

  // Size the panel from the wrapped text. Keep long answers and review payloads
  // scrollable, even when a short string contains many line breaks.
  private func boundedText(_ value: String, lines: Int) -> some View {
    let text = Text(verbatim: value).lineSpacing(2).frame(maxWidth: .infinity, alignment: .leading)
      .fixedSize(horizontal: false, vertical: true)
    return text.lineLimit(lines).hidden().overlay {
      ScrollView { text }.scrollBounceBehavior(.basedOnSize)
    }
  }

  @ViewBuilder private var feedback: some View {
    if let problem = voice.problem {
      HStack(spacing: 9) {
        Text(problem.message).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
        Spacer()
        if let permission = problem.permission {
          Button("Open Settings") {
            if let url = URL(
              string: "x-apple.systempreferences:com.apple.preference.security?"
                + permission.rawValue)
            {
              NSWorkspace.shared.open(url)
            }
          }.foregroundStyle(mint).fixedSize()
        }
        icon("xmark.circle", "Dismiss voice alert", action: voice.clearProblem)
      }.font(.system(size: 13))
    }
    if !model.status.isEmpty {
      HStack(alignment: .top, spacing: 9) {
        boundedText(model.status, lines: 8).textSelection(.enabled).font(.system(size: 14))
          .foregroundStyle(model.failed ? Color.orange : .white.opacity(0.84))
          .id(model.status)
        if model.pointing { icon("xmark.circle", "Clear highlight", action: model.clearHighlight) }
        if model.canEditFailedRequest {
          Button("Edit") {
            model.command = model.lastRequest
            shell.show()
          }.foregroundStyle(mint)
        }
      }
    }
    if model.canFollow {
      HStack(spacing: 10) {
        if model.following {
          Label("Click the highlight for the next hint", systemImage: "cursorarrow.click")
            .foregroundStyle(mint)
          Spacer()
          Button("Stop guiding", action: model.clearHighlight)
        } else if model.canFollowClicks {
          Button(action: model.followHighlights) {
            Label("Follow my clicks", systemImage: "cursorarrow.click")
          }.foregroundStyle(mint)
            .help(
              "After you click a highlighted control, read this app again on your Mac and show the next step."
            )
          Spacer()
        } else {
          Button("Stop guiding", action: model.clearHighlight)
          Spacer()
        }
        Button("Next hint", action: model.nextHint).foregroundStyle(mint)
      }.font(.system(size: 13, weight: .medium))
    }
    if model.showsAccessHint {
      HStack(spacing: 8) {
        Text("Allow OpenSkyDive to read controls, click and type.")
        Spacer()
        permission(false, images: false)
        icon("arrow.clockwise", "Refresh permissions", action: model.refreshPermissions)
      }.font(.system(size: 12, weight: .medium)).foregroundStyle(.white.opacity(0.78))
    }
  }

  private var work: some View {
    VStack(alignment: .leading, spacing: 12) {
      if voice.active || model.approval != nil {
        HStack(alignment: .top, spacing: 9) {
          Text("You").fontWeight(.semibold).foregroundStyle(mint)
          boundedText(model.lastRequest, lines: 2).foregroundStyle(.white.opacity(0.85))
            .id(model.lastRequest)
          if let prompt = model.reviewWindow, model.canEditReviewRequest {
            Button("Edit") { model.editReviewRequest(for: prompt) }
              .foregroundStyle(mint).accessibilityLabel("Edit request")
              .help("Cancel this review and edit your request")
          }
        }.font(.system(size: 13))
      }
      if let detail = model.approval, let prompt = model.reviewWindow {
        boundedText(model.status, lines: 3).font(.system(size: 17, weight: .medium))
        boundedText(detail, lines: 6).font(.system(size: 15))
          .padding(10).background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
          .id(prompt.id)
        HStack(spacing: 16) {
          TimelineView(.periodic(from: .now, by: 1)) { _ in
            Text("Expires in \(prompt.secondsLeft())s").monospacedDigit().foregroundStyle(
              .secondary)
          }
          if voice.active {
            Text(model.reviewFrozen ? "Listening…" : "Click to approve").foregroundStyle(mint)
          }
          Spacer()
          Button("Cancel") { model.resolve(false, for: prompt) }
          primary(model.approvalButton) { model.resolve(true, for: prompt) }
            .disabled(model.reviewFrozen).opacity(model.reviewFrozen ? 0.42 : 1)
        }.font(.system(size: 13, weight: .medium))
      } else {
        HStack(spacing: 10) {
          ProgressView().controlSize(.small)
          Text(verbatim: model.status).font(.system(size: 17, weight: .medium)).lineLimit(3)
        }
      }
      if let last = model.lastDelivery {
        HStack(spacing: 6) {
          Image(systemName: "arrow.turn.down.right").foregroundStyle(mint)
          Text(verbatim: last).lineLimit(1).truncationMode(.middle)
        }.font(.system(size: 12)).foregroundStyle(.secondary)
          .accessibilityLabel("Previous step").accessibilityValue(last)
      }
      HStack(spacing: 10) {
        Button(action: model.steer) {
          Label(
            "Change direction" + (shell.commandShortcut.map { "  " + $0 } ?? ""),
            systemImage: "pencil"
          )
          .font(.system(size: 12, weight: .medium)).foregroundStyle(mint)
        }.fixedSize().help("Interrupt and type a correction")
        if voice.active || model.approval == nil {
          let cue = voice.listening ? "Listening for changes…" : "Starting microphone…"
          let draft = voice.transcript.isEmpty ? cue : voice.transcript
          Text(verbatim: voice.active ? draft : model.lastRequest)
            .font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
        }
        Spacer()
        microphone
      }
    }
  }

  private var preferences: some View {
    VStack(alignment: .leading, spacing: 12) {
      Picker("Model", selection: Binding(get: { model.options.model }, set: model.selectModel)) {
        ForEach(PlannerChoice.allCases, id: \.self) { Text($0.rawValue).tag($0) }
      }.pickerStyle(.menu)
      switch model.options.model {
      case .apple:
        Text(OnDeviceModel.status).foregroundStyle(OnDeviceModel.available ? mint : .orange)
      case .local:
        localSetup
      case .ollama:
        TextField("Local vision model", text: $model.options.localModel).textFieldStyle(
          .roundedBorder)
        Text(
          "Connects to Ollama at 127.0.0.1:11434. Use a trusted local server with a vision model such as qwen3.5:9b. Disable cloud access on that server."
        ).foregroundStyle(.secondary)
      case .openAI:
        SecureField("OpenAI API key", text: $model.options.apiKey).textFieldStyle(.roundedBorder)
        Text("GPT-6.1 Terra · API charges apply. The key stays in memory until you quit.")
          .foregroundStyle(.secondary)
      case .server:
        HStack {
          TextField("Loaded model ID", text: $model.options.serverModel)
          Text("127.0.0.1")
          TextField("Port", text: $model.options.serverPort).frame(width: 60)
        }.textFieldStyle(.roundedBorder)
        Text(
          "Freefall streaming · Use a trusted OpenAI-compatible server. LM Studio typically uses 1234, Ollama 11434 and vLLM 8000. The server may forward requests."
        )
        .foregroundStyle(.secondary)
      case .openRouter:
        TextField("Provider/model ID", text: $model.options.routerModel).textFieldStyle(
          .roundedBorder)
        SecureField("OpenRouter API key", text: $model.options.routerKey).textFieldStyle(
          .roundedBorder)
        Text(
          "Freefall streaming · OpenRouter routes requests to a model provider. API charges apply. The key stays in memory until you quit."
        ).foregroundStyle(.secondary)
      }
      if runtime.installing && model.options.model != .local {
        HStack {
          ProgressView().controlSize(.small)
          Text("Local Vision · \(runtime.progress)")
          Spacer()
          Button("Cancel download", action: runtime.cancel).foregroundStyle(mint).fixedSize()
        }
      }
      Divider()
      HStack {
        Text("Read controls, click and type")
        Spacer()
        permission(model.access, images: false)
      }
      HStack {
        Toggle(
          model.options.model.needsConsent
            ? "Share front-window images" : "Use front-window images",
          isOn: $model.options.useImages)
        Spacer()
        if model.options.useImages { permission(model.captureAccess, images: true) }
      }
      HStack {
        Text(windowAccessExplanation).foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
        Spacer()
        Button("Refresh", action: model.refreshPermissions).foregroundStyle(mint)
      }
      Divider()
      Picker("Action speed", selection: $model.options.speed) {
        ForEach(ActionSpeed.allCases, id: \.self) { Text($0.rawValue).tag($0) }
      }.pickerStyle(.segmented)
      Toggle(
        "Also review app switches, scrolling and navigation", isOn: $model.options.strictReview)
      TextField(
        "Custom instructions, like which apps you prefer", text: $model.options.instructions
      )
      .textFieldStyle(.roundedBorder)
      Text("Instructions are saved locally and shared with the selected model. Leave out secrets.")
        .foregroundStyle(.secondary)
    }.font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
  }

  private var windowAccessExplanation: String {
    let privacy = "Screen Recording is optional. Images can include covered parts of the window."
    if model.options.model.needsConsent {
      let material = model.options.useImages ? "labels and available images" : "labels"
      return
        "Review each app before sending your request, conversation and \(material) to \(model.options.model.badge)."
        + (model.options.useImages ? " " + privacy : "")
    }
    if !model.options.useImages { return "Only accessible controls and labels are used." }
    if model.options.model == .apple && !OnDeviceModel.vision {
      return "Images are used locally to read text. " + privacy
    }
    return privacy
  }

  @ViewBuilder private func permission(_ granted: Bool, images: Bool) -> some View {
    if granted {
      Label("Allowed", systemImage: "checkmark.circle.fill").foregroundStyle(mint)
    } else {
      Button(images ? "Allow Screen Recording" : "Allow Accessibility") {
        model.requestPermission(images: images)
      }.foregroundStyle(mint).fixedSize()
    }
  }
}
