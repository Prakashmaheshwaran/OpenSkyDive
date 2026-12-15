import Foundation

/// Runs isolated fixtures. External mode uses the pinned model on loopback only.
@MainActor
func exercisePlanner(_ flags: ArraySlice<String>) async -> (any AgentPlanning)? {
  if flags.contains("--ollama") {
    let local = RemoteModel(.ollama(model: LocalRuntime.model, port: 11434))
    let session = URLSession(
      configuration: local.configuration(), delegate: RemoteModel.NoRedirects(),
      delegateQueue: nil)
    defer { session.invalidateAndCancel() }
    let url = URL(string: "http://127.0.0.1:11434/api/tags")!
    guard
      let (data, response) = try? await session.data(
        for: URLRequest(url: url, timeoutInterval: 5)),
      response.url == url, (response as? HTTPURLResponse)?.statusCode == 200,
      LocalModelTags.matches(data)
    else {
      print("Cannot verify the pinned model at 127.0.0.1:11434.")
      exit(2)
    }
    print("\(LocalRuntime.model) · synthetic controls only")
    return LocalStrategy(model: local)
  } else {
    guard OnDeviceModel.available else {
      print("SKIPPED. \(OnDeviceModel.status)")
      return nil
    }
    print("Apple Intelligence · synthetic controls only")
    return OnDeviceModel()
  }
}
