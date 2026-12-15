import AppKit
import Combine
import CryptoKit
import Darwin
import Security
import os

/// Owns one private, opt-in runtime. Normal inference never installs or pulls anything.
@MainActor final class LocalRuntime: NSObject, ObservableObject {
  static let shared = LocalRuntime()
  // The server's default MLX cache writes prompt checkpoints to disk and can
  // grow to 10% of the volume. Never persist observations in that cache.
  nonisolated static func environment(root: URL, port: Int) -> [String: String] {
    let files = RuntimeFiles(root: root)
    return [
      "HOME": files.home.path, "PATH": "/usr/bin:/bin", "TMPDIR": files.runtime.path,
      "OLLAMA_HOST": "127.0.0.1:\(port)", "OLLAMA_MODELS": files.models.path,
      "OLLAMA_NO_CLOUD": "1", "OLLAMA_NOHISTORY": "1", "OLLAMA_KEEP_ALIVE": "2m",
      "OLLAMA_NUM_PARALLEL": "1", "OLLAMA_MAX_LOADED_MODELS": "1",
      "OLLAMA_KV_CACHE_DISK_SIZE": "0", "OLLAMA_KV_CACHE_POLICY": "lean",
      "OLLAMA_KV_CACHE_DIR": files.runtime.appending(path: "cache").path,
    ]
  }

  nonisolated static let model = "qwen3.5:9b"
  nonisolated static let digest = "d63f830f28d515fefea546f213fca7a75e9dd5176ef51a6deabc952d1c99a911"
  // Ollama on Apple Silicon adds the multi-platform index and original descriptor
  // to the local MLX manifest. After a restart /api/tags reports this outer hash.
  nonisolated static let mlxDigest =
    "80bf5246d9d1ad418cce10169bb1c61a030e4c62da402274ca1ed569efd76e36"

  enum Hardware: Sendable {
    case appleSilicon, rosetta, intel

    static var current: Self {
      #if arch(arm64)
        return .appleSilicon
      #else
        var translated: Int32 = 0
        var size = MemoryLayout.size(ofValue: translated)
        let status = sysctlbyname("sysctl.proc_translated", &translated, &size, nil, 0)
        return status == 0 && translated == 1 ? .rosetta : .intel
      #endif
    }

    var guidance: String {
      switch self {
      case .appleSilicon: "Local Vision runs on Apple silicon."
      case .rosetta:
        "OpenSkyDive is running under Rosetta. Quit, select the app in Finder, open Get Info and turn off “Open using Rosetta”, then reopen it."
      case .intel:
        "Apple Intelligence and Local Vision require Apple silicon. On Intel, choose a compatible Ollama server on this Mac or an OpenAI API key in Model settings. API charges apply."
      }
    }
  }

  // A receipt establishes that a download finished. Only a successful
  // prompt-free load establishes that this Mac can use it.
  enum Readiness: Equatable {
    case unchecked, loading, ready
    case failed(String)
  }
  let hardware = Hardware.current
  var supported: Bool { hardware == .appleSilicon }
  @Published private(set) var readiness: Readiness = .unchecked
  var ready: Bool { supported && installed && readiness == .ready }
  @Published private(set) var installed: Bool
  @Published private(set) var progress = ""
  @Published private(set) var installing = false

  private let files: RuntimeFiles
  private var installation: Task<Void, Never>?
  private var warming: Task<Void, Never>?
  private var warmPort: Int?
  private let startup = RuntimeStartup()
  private var idle: Task<Void, Never>?
  private var service: LocalService?

  init(root: URL? = nil) {
    let base = root ?? URL.applicationSupportDirectory.appending(path: "OpenSkyDive/LocalRuntime")
    files = RuntimeFiles(root: base)
    installed = files.hasReceipt
    super.init()
    NotificationCenter.default.addObserver(
      self, selector: #selector(willQuit),
      name: NSApplication.willTerminateNotification, object: nil)
  }

  @objc private func willQuit(_ notification: Notification) { stop() }

  func install() {
    guard supported, !installed, !installing, !startup.busy else { return }
    progress = "Preparing private storage…"
    installing = true
    installation = Task {
      defer {
        installing = false
        installation = nil
        if installed && !Task.isCancelled { prepare() }
      }
      do {
        let server = try await launch(install: true)
        try await server.pull { [weak self] text in await self?.update(text) }
        progress = "Checking the model…"
        try await server.verifyModel()
        try await files.verifyManifest()
        try Task.checkCancellation()
        try files.confirm()
        installed = true
        progress = ""
      } catch {
        shutDown()
        progress =
          Task.isCancelled
          ? "Download cancelled. You can resume later."
          : (error as? RuntimeIntegrity)?.message ?? (error as? Failure)?.description
            ?? "Setup failed. Check your network and free space, then retry."
      }
    }
  }

  func cancel() { stop() }

  func stop() {
    warming?.cancel()
    installation?.cancel()
    startup.cancel()
    shutDown()
  }

  private func shutDown() {
    warmPort = nil
    idle?.cancel()
    idle = nil
    service?.stop()
    service = nil
  }

  /// Prepare only the installed, explicitly selected model while the user
  /// composes a request. No input, images or prior turns are sent. A real task
  /// still verifies the listener and model and can report any startup error.
  func prepare(retry: Bool = false) {
    guard supported, installed, !installing, !startup.busy, warming == nil else { return }
    if case .failed = readiness, !retry { return }
    if let service, service.process.isRunning, warmPort == service.port, ready { return }
    if !ready { readiness = .loading }
    warming = Task { [weak self] in
      guard let self else { return }
      defer { warming = nil }
      do {
        _ = try await start()
      } catch {
        // startVerified owns cleanup inside the serialized startup. A stopped
        // waiter must not clear a newer task's successful load.
        if readiness == .loading {
          readiness =
            Task.isCancelled || error is CancellationError
            ? .unchecked : .failed(error.localizedDescription)
        }
      }
    }
  }

  private func scheduleStop() {
    idle?.cancel()
    idle = Task { [weak self] in
      do { try await Task.sleep(for: .seconds(300)) } catch { return }
      guard !Task.isCancelled else { return }
      self?.shutDown()
    }
  }

  private func update(_ text: String) {
    if installing && !Task.isCancelled { progress = text }
  }

  private func launch(install: Bool) async throws -> LocalService {
    idle?.cancel()
    if let service, service.process.isRunning {
      try service.verifyOwner()
      return service
    }
    warmPort = nil
    let server = try await LocalService.launch(files, install: install) { [weak self] text in
      await self?.update(text)
    }
    service = server
    try Task.checkCancellation()
    return server
  }

  /// Recheck the listener and model before each request, including warm requests.
  func start() async throws -> Int {
    let port = try await startup.run { [self] in try await startVerified() }
    try verify(port: port)
    return port
  }

  private func startVerified() async throws -> Int {
    guard supported, installed, !installing else {
      throw Failure("Set up local vision in Settings first.")
    }
    do {
      let server = try await launch(install: false)
      try await server.verifyModel()
      try Task.checkCancellation()
      try server.verifyOwner()
      if warmPort != server.port {
        try await server.preload()
        try Task.checkCancellation()
        try server.verifyOwner()
        warmPort = server.port
      }
      if readiness != .ready { readiness = .ready }
      scheduleStop()
      return server.port
    } catch {
      shutDown()
      if Task.isCancelled { throw CancellationError() }
      if let error = error as? RuntimeIntegrity {
        installed = false
        readiness = .unchecked
        progress = error.message
        throw Failure(error.message)
      }
      if error is CancellationError { throw error }
      let message =
        (error as? Failure)?.description
        ?? "Local Vision couldn’t start. Check free storage and try again."
      if !files.hasReceipt {
        installed = false
        progress = message
        readiness = .unchecked
      } else if readiness != .loading {
        // During setup the warming task publishes the error only after
        // startup.run has released its slot, so Retry works immediately.
        readiness = .failed(message)
      }
      throw Failure(message)
    }
  }

  /// Call just before sending if image encoding or another suspension follows start().
  func verify(port: Int) throws {
    try Task.checkCancellation()
    guard let service, port == service.port else { throw Failure("The private runtime stopped.") }
    try service.verifyOwner()
  }
}

/// A correction can arrive before cancellation has unwound. Finish all cleanup
/// in the owning task before another request can touch the service. A stop
/// invalidates queued requests as well as the one currently starting.
@MainActor final class RuntimeStartup {
  private var active: Task<Int, Error>?
  private var generation: UInt64 = 0
  var busy: Bool { active != nil }

  func cancel() {
    generation &+= 1
    active?.cancel()
  }

  func run(_ operation: @escaping @MainActor () async throws -> Int) async throws -> Int {
    let current = generation
    while let previous = active {
      try Task.checkCancellation()
      _ = await previous.result
      guard generation == current else { throw CancellationError() }
    }
    try Task.checkCancellation()
    let task = Task {
      defer { active = nil }
      try Task.checkCancellation()
      return try await operation()
    }
    active = task
    return try await withTaskCancellationHandler {
      let port = try await task.value
      try Task.checkCancellation()
      guard generation == current else { throw CancellationError() }
      return port
    } onCancel: {
      task.cancel()
    }
  }
}

private typealias RuntimeProgress = @Sendable (String) async -> Void

private enum RuntimeIntegrity: Error {
  case archive, signature, model
  var message: String {
    switch self {
    case .archive: "The local runtime failed integrity verification. Set it up again."
    case .signature: "The runtime didn’t pass Apple Developer ID verification."
    case .model: "The local model is incomplete or has changed. Set it up again."
    }
  }
}

private struct RuntimeFiles: Sendable {
  static let archiveHash = "52d17a0e4611b998c30aab437361a93503e0a9d0c9dc89e8f7eec21794aaa042"
  static let archiveSize: Int64 = 193_525_367
  static let download = URL(
    string: "https://github.com/ollama/ollama/releases/download/v0.40.22/ollama-darwin.tgz")!
  let root: URL
  let leased = OSAllocatedUnfairLock(initialState: false)
  var archive: URL { root.appending(path: "ollama-0.40.22.tgz") }
  var models: URL { root.appending(path: "models") }
  var home: URL { root.appending(path: "home") }
  var runtime: URL { root.appending(path: "runtime-0.40.22") }
  var binary: URL { runtime.appending(path: "ollama") }
  var manifest: URL { models.appending(path: "manifests/registry.ollama.ai/library/qwen3.5/9b") }
  private var receipt: URL { root.appending(path: "installed-0.40.22") }

  var hasReceipt: Bool {
    regular(archive, size: Self.archiveSize) && regular(manifest) && regular(receipt, size: 64)
      && (try? Data(contentsOf: receipt)) == Data(LocalRuntime.digest.utf8)
  }

  func confirm() throws {
    try Data(LocalRuntime.digest.utf8).write(to: receipt, options: .atomic)
    guard hasReceipt else { throw Failure("The model installation is incomplete.") }
  }

  private struct Manifest: Decodable {
    struct Layer: Decodable, Equatable {
      let digest: String
      let size: Int64
    }
    let config: Layer
    let layers: [Layer]
  }

  // Verify the same model on initial pull and after a restart. A matching name or
  // a reference to the pinned descriptor in an arbitrary manifest is insufficient.
  func verifyManifest() async throws {
    func verified(_ file: URL, hash: String) throws -> Manifest {
      guard regular(file), let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize,
        size < 1_048_576, let data = try? Data(contentsOf: file),
        SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == hash,
        let value = try? JSONDecoder().decode(Manifest.self, from: data)
      else { throw RuntimeIntegrity.model }
      return value
    }
    let all: Manifest
    if let original = try? verified(manifest, hash: LocalRuntime.digest) {
      all = original
    } else {
      all = try verified(manifest, hash: LocalRuntime.mlxDigest)
      let original = try verified(
        models.appending(path: "blobs/sha256-" + LocalRuntime.digest),
        hash: LocalRuntime.digest)
      guard all.config == original.config, all.layers.dropLast(2).elementsEqual(original.layers),
        all.layers.last?.digest == "sha256:" + LocalRuntime.digest
      else { throw RuntimeIntegrity.model }
    }
    for part in [all.config] + all.layers {
      try Task.checkCancellation()
      let path = "blobs/" + part.digest.replacingOccurrences(of: ":", with: "-")
      guard regular(models.appending(path: path), size: part.size) else {
        throw RuntimeIntegrity.model
      }
    }
  }

  private func regular(_ file: URL, size: Int64? = nil) -> Bool {
    var info = stat()
    return lstat(file.path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFREG
      && info.st_uid == geteuid() && (size == nil || size == info.st_size)
  }

  func directory(_ url: URL) throws {
    if !FileManager.default.fileExists(atPath: url.path) {
      try FileManager.default.createDirectory(
        at: url, withIntermediateDirectories: true,
        attributes: [.posixPermissions: 0o700])
    }
    var info = stat()
    guard lstat(url.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR,
      info.st_uid == geteuid(), info.st_mode & (url == root ? 0o077 : 0o022) == 0
    else { throw Failure("Local vision needs a private Application Support folder.") }
  }

  /// Keep the pinned archive instead of trusting previously extracted support libraries.
  func extract(install: Bool, progress: RuntimeProgress) async throws {
    let fm = FileManager.default
    if try !verifiedArchive(archive) {
      guard install else { throw RuntimeIntegrity.archive }
      await progress("Downloading the local runtime (194 MB)…")
      let session = RuntimeNetwork.session(download: true)
      defer { session.invalidateAndCancel() }
      let (file, response) = try await session.download(from: Self.download)
      defer { try? fm.removeItem(at: file) }
      guard (response as? HTTPURLResponse)?.statusCode == 200, try verifiedArchive(file)
      else { throw RuntimeIntegrity.archive }
      try Task.checkCancellation()
      if fm.fileExists(atPath: archive.path) {
        guard regular(archive) else { throw RuntimeIntegrity.archive }
        try fm.removeItem(at: archive)
      }
      try fm.moveItem(at: file, to: archive)
    }
    await progress("Verifying the runtime and its signature…")
    try Task.checkCancellation()
    if fm.fileExists(atPath: runtime.path) { try fm.removeItem(at: runtime) }
    try directory(runtime)
    var verified = false
    defer { if !verified { try? fm.removeItem(at: runtime) } }
    let tar = Process()
    tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
    tar.arguments = ["-xzf", archive.path, "-C", runtime.path, "--no-same-owner"]
    tar.environment = ["PATH": "/usr/bin:/bin"]
    tar.standardInput = FileHandle.nullDevice
    tar.standardOutput = FileHandle.nullDevice
    tar.standardError = FileHandle.nullDevice
    try tar.run()
    do {
      while tar.isRunning { try await Task.sleep(for: .milliseconds(60)) }
    } catch {
      if tar.isRunning {
        tar.terminate()
        tar.waitUntilExit()
      }
      throw error
    }
    guard tar.terminationStatus == 0, regular(binary) else {
      throw Failure("Couldn’t unpack the local runtime.")
    }
    try Self.verifySignature(binary)
    verified = true
  }

  private func verifiedArchive(_ url: URL) throws -> Bool {
    guard regular(url, size: Self.archiveSize) else { return false }
    let stream = try FileHandle(forReadingFrom: url)
    defer { try? stream.close() }
    var hash = SHA256()
    while let block = try stream.read(upToCount: 1_048_576), !block.isEmpty {
      try Task.checkCancellation()
      hash.update(data: block)
    }
    return hash.finalize().map { String(format: "%02x", $0) }.joined() == Self.archiveHash
  }

  private static func verifySignature(_ url: URL) throws {
    let requirement = """
      anchor apple generic and identifier "ai.ollama.ollama" and certificate leaf[subject.OU] = "3MU9H2V9Y9"
      and certificate 1[field.1.2.840.113635.100.6.2.6] exists
      and certificate leaf[field.1.2.840.113635.100.6.1.13] exists
      """
    var code: SecStaticCode?
    var rule: SecRequirement?
    let options = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate).union(
      .noNetworkAccess)
    guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
      SecRequirementCreateWithString(requirement as CFString, [], &rule) == errSecSuccess, let rule,
      SecStaticCodeCheckValidity(code, options, rule) == errSecSuccess
    else { throw RuntimeIntegrity.signature }
  }
}

private final class RuntimeNetwork: NSObject, URLSessionTaskDelegate {
  let download: Bool
  init(download: Bool) { self.download = download }

  static func session(download: Bool = false) -> URLSession {
    let config = URLSessionConfiguration.ephemeral
    config.urlCache = nil
    config.httpCookieStorage = nil
    config.urlCredentialStorage = nil
    config.httpShouldSetCookies = false
    config.timeoutIntervalForRequest = 120
    config.timeoutIntervalForResource = 14_400
    if !download { config.connectionProxyDictionary = [:] }
    return URLSession(
      configuration: config, delegate: RuntimeNetwork(download: download), delegateQueue: nil)
  }

  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest
  ) async -> URLRequest? {
    guard download, let url = request.url, url.scheme == "https",
      url.port == nil || url.port == 443,
      let host = url.host,
      ["github.com", "release-assets.githubusercontent.com", "objects.githubusercontent.com"]
        .contains(host)
    else { return nil }
    return request
  }
}

/// A second app instance must not unpack over a live runtime or share its model store.
final class RuntimeLease: Sendable {
  private let fd: Int32
  private let leased: OSAllocatedUnfairLock<Bool>

  init(root: URL, leased: OSAllocatedUnfairLock<Bool>) async throws {
    // Only wait for our own previous server, including its termination handler.
    // A different app instance still fails the nonblocking exclusive lock.
    // Allow the three-second forced shutdown and filesystem cleanup. Never
    // strand a new command if the OS cannot reap the previous child.
    let deadline = ContinuousClock.now + .seconds(6)
    while leased.withLock({ $0 }) {
      guard ContinuousClock.now < deadline else {
        throw Failure("The previous local runtime is still closing. Try again shortly.")
      }
      try await Task.sleep(for: .milliseconds(25))
    }
    try Task.checkCancellation()
    let fd = Darwin.open(
      root.appending(path: "service.lock").path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
    guard fd >= 0, flock(fd, LOCK_EX | LOCK_NB) == 0 else {
      if fd >= 0 { Darwin.close(fd) }
      throw Failure("Local vision is already in use or storage is unavailable.")
    }
    self.fd = fd
    self.leased = leased
    leased.withLock { $0 = true }
  }

  deinit {
    Darwin.close(fd)
    leased.withLock { $0 = false }
  }
}

private final class LocalService: Sendable {
  let process: Process
  let port: Int
  private init(process: Process, port: Int) {
    self.process = process
    self.port = port
  }

  static func launch(_ files: RuntimeFiles, install: Bool, progress: RuntimeProgress) async throws
    -> LocalService
  {
    try Task.checkCancellation()
    try files.directory(files.root)
    let lease = try await RuntimeLease(root: files.root, leased: files.leased)
    try files.directory(files.home)
    try files.directory(files.models)
    if !install { try await files.verifyManifest() }
    try await files.extract(install: install, progress: progress)
    try Task.checkCancellation()
    let port = try LocalListener.port()
    let process = Process()
    process.executableURL = files.binary
    process.arguments = ["serve"]
    process.currentDirectoryURL = files.runtime
    process.environment = LocalRuntime.environment(root: files.root, port: port)
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    process.terminationHandler = { _ in
      withExtendedLifetime(lease) { try? FileManager.default.removeItem(at: files.runtime) }
    }
    do {
      try Task.checkCancellation()
      try process.run()
    } catch {
      try? FileManager.default.removeItem(at: files.runtime)
      throw error
    }
    let server = LocalService(process: process, port: port)
    return try await withTaskCancellationHandler {
      for _ in 0..<150 {
        try Task.checkCancellation()
        guard process.isRunning else { break }
        if LocalListener.owned(by: process.processIdentifier, port: port) { return server }
        try await Task.sleep(for: .milliseconds(100))
      }
      server.stop()
      throw Failure("Couldn’t confirm the local runtime’s private listener.")
    } onCancel: {
      server.stop()
    }
  }

  func stop() {
    guard process.isRunning else { return }
    process.terminate()
    Task.detached { [process] in
      try? await Task.sleep(for: .seconds(3))
      if process.isRunning { Darwin.kill(process.processIdentifier, SIGKILL) }
    }
  }

  func verifyOwner() throws {
    try Task.checkCancellation()
    guard process.isRunning, LocalListener.owned(by: process.processIdentifier, port: port) else {
      throw Failure("Lost the connection to the private runtime. No data was sent.")
    }
  }

  private func request(_ route: String) throws -> URLRequest {
    try verifyOwner()
    return URLRequest(url: URL(string: "http://127.0.0.1:\(port)/api/\(route)")!)
  }

  func verifyModel() async throws {
    let session = RuntimeNetwork.session()
    defer { session.invalidateAndCancel() }
    var tags = try request("tags")
    tags.timeoutInterval = 10
    let (data, response) = try await session.data(for: tags)
    guard (response as? HTTPURLResponse)?.statusCode == 200
    else { throw Failure("Couldn’t check the local model. Try again.") }
    guard LocalModelTags.matches(data) else { throw RuntimeIntegrity.model }
    try verifyOwner()
  }

  func preload() async throws {
    var empty = try request("chat")
    empty.httpMethod = "POST"
    empty.setValue("application/json", forHTTPHeaderField: "Content-Type")
    empty.httpBody = try JSONSerialization.data(withJSONObject: [
      "model": LocalRuntime.model, "stream": false, "options": ["num_ctx": 8192],
    ])
    let session = RuntimeNetwork.session()
    defer { session.invalidateAndCancel() }
    empty.timeoutInterval = 120
    do {
      let (data, response) = try await session.data(for: empty)
      guard (response as? HTTPURLResponse)?.statusCode == 200, LocalModelTags.loaded(data) else {
        throw Failure(
          "Local Vision couldn’t load Qwen. Close memory-heavy apps and retry, or choose another model."
        )
      }
    } catch let error as URLError {
      try Task.checkCancellation()
      throw Failure(
        error.code == .timedOut
          ? "Local Vision took too long to load. Close memory-heavy apps and retry."
          : "Local Vision stopped while loading. Retry or choose another model.")
    }
    try verifyOwner()
  }

  func pull(progress: RuntimeProgress) async throws {
    var request = try request("pull")
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.httpBody = try JSONSerialization.data(withJSONObject: [
      "model": LocalRuntime.model, "stream": true,
    ])
    let session = RuntimeNetwork.session()
    defer { session.invalidateAndCancel() }
    await progress("Downloading Qwen3.5 9B (7.64 GB)…")
    let (bytes, response) = try await session.bytes(for: request)
    let failed = Failure(
      "The model download was interrupted. Check your network and free space, then retry.")
    guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw failed }
    var download = LocalModelDownload()
    for try await line in bytes.lines {
      try Task.checkCancellation()
      switch download.receive(line) {
      case .complete: return
      case .failed: throw failed
      case .pending: continue
      case .progress(let bytes):
        await progress(
          String(format: "Downloading Qwen3.5 9B · %.2f of 7.64 GB", min(7.64, Double(bytes) / 1e9))
        )
      }
    }
    throw failed
  }
}

/// Ollama interleaves cumulative progress for hundreds of layers. Never display raw server text.
struct LocalModelDownload {
  enum Update: Equatable {
    case complete, failed, pending
    case progress(Int64)
  }
  private var totals = [String: Int64]()
  private var completed: Int64 = 0
  private var lastUpdate: Int64 = 0

  mutating func receive(_ line: String) -> Update {
    guard line.utf8.count <= 65_536,
      let update = try? JSONDecoder().decode(PullUpdate.self, from: Data(line.utf8)),
      update.error == nil
    else { return .failed }
    if update.status == "success" { return .complete }
    guard let digest = update.digest, let value = update.completed else { return .pending }
    guard digest.utf8.count <= 128, (0...8_000_000_000).contains(value), totals.count < 4096
    else { return .failed }
    let previous = totals[digest, default: 0]
    guard value > previous else { return .pending }
    totals[digest] = value
    completed += value - previous
    guard completed - lastUpdate >= 20_000_000 else { return .pending }
    lastUpdate = completed
    return .progress(completed)
  }

  private struct PullUpdate: Decodable {
    let status: String
    let digest: String?
    let completed: Int64?
    let error: String?
  }
}

enum LocalModelTags {
  static func loaded(_ data: Data) -> Bool {
    struct Load: Decodable {
      let model: String
      let done: Bool
      let error: String?
    }
    guard data.count <= 65_536, let response = try? JSONDecoder().decode(Load.self, from: data)
    else { return false }
    return response.done && response.model == LocalRuntime.model && response.error == nil
  }

  private struct Tags: Decodable {
    struct Model: Decodable {
      let name: String
      let model: String?
      let digest: String
      let remoteModel: String?
      let remoteHost: String?
    }
    let models: [Model]
  }

  static func matches(_ data: Data) -> Bool {
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    guard let tags = try? decoder.decode(Tags.self, from: data) else { return false }
    let matches = tags.models.filter { $0.name == LocalRuntime.model }
    guard matches.count == 1, let tag = matches.first else { return false }
    return (tag.model == nil || tag.model == LocalRuntime.model)
      && [LocalRuntime.digest, LocalRuntime.mlxDigest].contains(tag.digest)
      && tag.remoteModel == nil && tag.remoteHost == nil
  }
}

enum LocalListener {
  /// Let the kernel select an available loopback port. Never fall back to a preexisting endpoint.
  static func port() throws -> Int {
    let descriptor = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
    let failure = Failure("Couldn’t reserve a private local port.")
    guard descriptor >= 0 else { throw failure }
    defer { Darwin.close(descriptor) }
    var address = sockaddr_in()
    address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    address.sin_family = sa_family_t(AF_INET)
    address.sin_addr.s_addr = inet_addr("127.0.0.1")
    var length = socklen_t(MemoryLayout<sockaddr_in>.size)
    let success = withUnsafeMutablePointer(to: &address) { pointer in
      pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        bind(descriptor, $0, length) == 0 && getsockname(descriptor, $0, &length) == 0
      }
    }
    guard success, address.sin_port != 0 else { throw failure }
    return Int(UInt16(bigEndian: address.sin_port))
  }

  /// The port could have been taken between bind and launch. Check the actual child’s
  /// listening TCP socket, not just a plausible HTTP response from an arbitrary service.
  static func owned(by pid: pid_t, port: Int) -> Bool {
    guard pid > 0, (1...65535).contains(port) else { return false }
    var descriptors = [proc_fdinfo](repeating: proc_fdinfo(), count: 1024)
    let bytes = descriptors.withUnsafeMutableBytes {
      proc_pidinfo(pid, PROC_PIDLISTFDS, 0, $0.baseAddress, Int32($0.count))
    }
    guard bytes > 0 else { return false }
    for fd in descriptors.prefix(Int(bytes) / MemoryLayout<proc_fdinfo>.stride)
    where fd.proc_fdtype == PROX_FDTYPE_SOCKET {
      var record = socket_fdinfo()
      let size = Int32(MemoryLayout<socket_fdinfo>.size)
      guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDSOCKETINFO, &record, size) == size,
        record.psi.soi_family == AF_INET, record.psi.soi_kind == SOCKINFO_TCP
      else { continue }
      let tcp = record.psi.soi_proto.pri_tcp
      let local = tcp.tcpsi_ini
      if tcp.tcpsi_state == TSI_S_LISTEN,
        local.insi_laddr.ina_46.i46a_addr4.s_addr == inet_addr("127.0.0.1"),
        local.insi_lport == Int32(UInt16(port).bigEndian)
      {
        return true
      }
    }
    return false
  }
}
