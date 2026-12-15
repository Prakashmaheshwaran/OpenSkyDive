import Darwin
import Foundation
import os

enum LocalRuntimeChecks {
  @MainActor static func run() async throws {
    // Missing state must never cause an implicit install, download, or daemon launch.
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let environment = LocalRuntime.environment(root: root, port: 53419)
    precondition(environment["OLLAMA_KV_CACHE_DISK_SIZE"] == "0")
    precondition(environment["OLLAMA_KV_CACHE_POLICY"] == "lean")
    precondition(environment["OLLAMA_NO_CLOUD"] == "1" && environment["OLLAMA_NOHISTORY"] == "1")
    precondition(environment["OLLAMA_HOST"] == "127.0.0.1:53419")
    precondition(environment["HOME"] == root.appending(path: "home").path)
    precondition(environment["OLLAMA_KV_CACHE_DIR"]?.hasPrefix(root.path + "/runtime-") == true)
    precondition(environment["HTTP_PROXY"] == nil && environment["HTTPS_PROXY"] == nil)
    let runtime = LocalRuntime(root: root)
    precondition(!runtime.installed && !runtime.installing && runtime.progress.isEmpty)
    precondition(!runtime.ready && runtime.readiness == .unchecked)
    precondition(LocalRuntime.Hardware.rosetta.guidance.contains("Rosetta"))
    precondition(LocalRuntime.Hardware.intel.guidance.contains("Intel"))
    try await checkReceipt()
    runtime.prepare()
    await Task.yield()
    precondition(!runtime.installing && !FileManager.default.fileExists(atPath: root.path))
    do {
      _ = try await runtime.start()
      fatalError("An uninstalled model was started")
    } catch is Failure {}
    let cancelled = Task {
      withUnsafeCurrentTask { $0?.cancel() }
      _ = try await runtime.start()
    }
    do {
      try await cancelled.value
      fatalError("A cancelled startup succeeded")
    } catch is CancellationError {}
    runtime.cancel()
    runtime.stop()
    do {
      try runtime.verify(port: 11434)
      fatalError("Accepted an unmanaged local endpoint")
    } catch is Failure {}
    precondition(!FileManager.default.fileExists(atPath: root.path))

    func tags(_ models: [[String: String]]) throws -> Bool {
      LocalModelTags.matches(try JSONSerialization.data(withJSONObject: ["models": models]))
    }
    let pinned = ["name": "qwen3.5:9b", "digest": LocalRuntime.digest]
    let merged = ["name": "qwen3.5:9b", "digest": LocalRuntime.mlxDigest]
    for model in [pinned, merged] {
      let allowed = try tags([model])
      precondition(allowed)
      for invalid in [
        ["digest": String(repeating: "a", count: 64)], ["name": "qwen3.5:9b-cloud"],
        ["remote_host": "https://example.org"], ["remote_model": "qwen3.5:9b"],
        ["model": "other:cloud"],
      ] {
        let accepted = try tags([model.merging(invalid) { _, new in new }])
        precondition(!accepted)
      }
    }
    for models in [[], [pinned, merged], [[:]]] {
      let accepted = try tags(models)
      precondition(!accepted)
    }
    precondition(!LocalModelTags.matches(Data("not JSON".utf8)))
    let loaded = #"{"model":"qwen3.5:9b","done":true,"done_reason":"load"}"#
    precondition(LocalModelTags.loaded(Data(loaded.utf8)))
    for response in [
      #"{"model":"qwen3.5:9b","done":false}"#,
      #"{"model":"qwen3.5:9b","done":true,"error":"out of memory"}"#,
      #"{"model":"other","done":true}"#, "{}", "invalid",
    ] { precondition(!LocalModelTags.loaded(Data(response.utf8))) }
    checkPull()
    try checkListener()
    try await checkStartup()
    try await checkLease()
  }

  // A receipt alone must never be displayed as a successfully loaded model.
  // Sparse placeholder files, no extraction, model requests or network access.
  @MainActor private static func checkReceipt() async throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? fm.removeItem(at: root) }
    try fm.createDirectory(
      at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    let manifest = root.appending(path: "models/manifests/registry.ollama.ai/library/qwen3.5/9b")
    try fm.createDirectory(
      at: manifest.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data().write(to: manifest)
    try Data(LocalRuntime.digest.utf8).write(to: root.appending(path: "installed-0.40.22"))
    let archive = root.appending(path: "ollama-0.40.22.tgz")
    try Data().write(to: archive)
    let handle = try FileHandle(forWritingTo: archive)
    try handle.truncate(atOffset: 193_525_367)
    try handle.close()
    let runtime = LocalRuntime(root: root)
    precondition(runtime.installed && !runtime.ready && runtime.readiness == .unchecked)
    guard runtime.supported else { return }
    // A busy store fails before extraction. Retry after releasing it, then
    // fail at the empty manifest. Neither path can run a model or download.
    var lock: RuntimeLease? = try await RuntimeLease(root: root, leased: .init(initialState: false))
    runtime.prepare()
    precondition(runtime.readiness == .loading)
    while runtime.readiness == .loading { await Task.yield() }
    guard case .failed = runtime.readiness else { fatalError("Expected a retryable setup failure") }
    precondition(lock != nil && runtime.installed && !runtime.ready)
    runtime.prepare()
    guard case .failed = runtime.readiness else {
      fatalError("An automatic retry replaced the error")
    }
    lock = nil
    runtime.prepare(retry: true)
    precondition(runtime.readiness == .loading)
    while runtime.readiness == .loading { await Task.yield() }
    precondition(!runtime.installed && !runtime.ready && !runtime.progress.isEmpty)
    precondition(!fm.fileExists(atPath: root.appending(path: "runtime-0.40.22").path))
  }

  @MainActor private static func checkStartup() async throws {
    let startup = RuntimeStartup()
    for stop in [false, true] {
      var release: CheckedContinuation<Void, Never>?
      var cleanedUp = false
      let first = Task {
        try await startup.run {
          defer { cleanedUp = true }
          await withCheckedContinuation { release = $0 }
          try Task.checkCancellation()
          return 1
        }
      }
      while release == nil { await Task.yield() }
      precondition(startup.busy)
      first.cancel()
      var waiting = false
      let replacement = Task {
        waiting = true
        return try await startup.run {
          precondition(cleanedUp && !stop)
          return 2
        }
      }
      while !waiting { await Task.yield() }
      // An explicit Stop also invalidates the correction already in the queue.
      if stop { startup.cancel() }
      release?.resume()
      do {
        _ = try await first.value
        fatalError("Cancelled startup returned a port")
      } catch is CancellationError {}
      do {
        let value = try await replacement.value
        precondition(!stop && value == 2)
      } catch is CancellationError { precondition(stop) }
      precondition(cleanedUp && !startup.busy)
      let fresh = try await startup.run { 3 }
      precondition(fresh == 3)
    }
  }

  // A private empty directory exercises the real file lock, without a model or daemon.
  @MainActor private static func checkLease() async throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appending(path: UUID().uuidString)
    try fm.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: root) }
    let leased = OSAllocatedUnfairLock(initialState: false)
    var held: RuntimeLease? = try await RuntimeLease(root: root, leased: leased)
    do {
      _ = try await RuntimeLease(root: root, leased: .init(initialState: false))
      fatalError("A second runtime acquired the live store")
    } catch is Failure {}
    let cancelled = Task { try await RuntimeLease(root: root, leased: leased) }
    let replacement = Task { try await RuntimeLease(root: root, leased: leased) }
    try await Task.sleep(for: .milliseconds(30))
    cancelled.cancel()
    do {
      _ = try await cancelled.value
      fatalError("A cancelled waiter acquired the store")
    } catch is CancellationError {}
    precondition(held != nil && leased.withLock { $0 })
    held = nil
    _ = try await replacement.value
  }

  private static func checkPull() {
    var download = LocalModelDownload()
    let first = #"{"status":"pulling","digest":"a","completed":30000000}"#
    precondition(download.receive(first) == .progress(30_000_000))
    precondition(download.receive(first) == .pending)
    precondition(
      download.receive(#"{"status":"pulling","digest":"b","completed":12000000}"#) == .pending)
    precondition(
      download.receive(#"{"status":"pulling","digest":"a","completed":39000000}"#)
        == .progress(51_000_000))
    precondition(download.receive(#"{"status":"verifying sha256 digest"}"#) == .pending)
    precondition(download.receive(#"{"status":"success"}"#) == .complete)
    precondition(download.receive(#"{"status":"success","error":"failed"}"#) == .failed)
    precondition(download.receive("broken JSON") == .failed)
  }

  // This socket is ours. Never probe the user's existing Ollama port or another process.
  private static func checkListener() throws {
    let port = try LocalListener.port()
    let pid = getpid()
    precondition(port > 0 && port != 11434)
    precondition(!LocalListener.owned(by: pid, port: port))
    precondition(!LocalListener.owned(by: 0, port: port))
    let descriptor = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
    guard descriptor >= 0 else { throw Failure("Couldn’t create the test socket.") }
    defer { Darwin.close(descriptor) }
    var address = sockaddr_in()
    address.sin_family = sa_family_t(AF_INET)
    address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    address.sin_addr.s_addr = inet_addr("127.0.0.1")
    address.sin_port = UInt16(port).bigEndian
    let bound = withUnsafePointer(to: &address) { pointer in
      pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
      }
    }
    guard bound == 0 else { throw Failure("Test port unavailable.") }
    precondition(!LocalListener.owned(by: pid, port: port))
    guard listen(descriptor, 1) == 0 else { throw Failure("Test listener unavailable.") }
    precondition(LocalListener.owned(by: pid, port: port))
    precondition(!LocalListener.owned(by: pid, port: 65536))
  }
}
