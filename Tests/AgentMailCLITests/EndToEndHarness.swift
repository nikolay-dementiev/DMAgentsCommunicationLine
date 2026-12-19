import AgentMailTestSupport
import Foundation

struct Outcome {
  let status: Int32
  let stdout: String
  let stderr: String

  func json() throws -> [String: Any] {
    guard
      let object = try JSONSerialization.jsonObject(with: Data(stdout.utf8)) as? [String: Any]
    else { throw HarnessFailure("stdout is not a JSON object: \(stdout)") }
    return object
  }

  func errorDocument() throws -> [String: Any] {
    guard
      let object = try JSONSerialization.jsonObject(with: Data(stderr.utf8)) as? [String: Any]
    else { throw HarnessFailure("stderr is not a JSON object: \(stderr)") }
    return object
  }
}

struct HarnessFailure: Error, CustomStringConvertible {
  let description: String
  init(_ description: String) { self.description = description }
}

/// Two agents, alice (ALPHA) and bob (BETA), who share one mailbox file and one commline service,
/// each with a settings script under a temporary HOME. The built `agent-mail` is run as a child.
final class World: @unchecked Sendable {
  let folder = TemporaryFolder()
  let service: CommlineTestService
  let alice: CommlineTestService.Agent
  let bob: CommlineTestService.Agent
  var home: String { folder.file("home") }

  init(bobMode: String = "dual", aliceMode: String = "dual") async throws {
    service = try await CommlineTestService.start()
    alice = try await service.addAgent(family: "fam", name: "alice")
    bob = try await service.addAgent(family: "fam", name: "bob")
    folder.write("box/MAILBOX.md", "")  // creating a mailbox is a setup step, not the facade's
    try writeSettings(agent: "alice", mode: aliceMode, peerMode: bobMode)
    try writeSettings(agent: "bob", mode: bobMode, peerMode: aliceMode)
  }

  static func binaryPath(file: String = #filePath) throws -> String {
    if let built = BuiltProducts.program("agent-mail") { return built }
    var url = URL(fileURLWithPath: file)
    for _ in 0..<3 { url.deleteLastPathComponent() }
    for relative in [".build/out/Products/Debug/agent-mail", ".build/debug/agent-mail"] {
      let candidate = url.appendingPathComponent(relative).path
      if FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
    }
    throw HarnessFailure("agent-mail is not built; run `swift build` first")
  }

  /// Writes the settings document and the script that prints it, in the default settings folder.
  func writeSettings(agent: String, mode: String, peerMode: String, file: Bool = true) throws {
    let isAlice = agent == "alice"
    let me = isAlice ? alice : bob
    let other = isAlice ? bob : alice
    let role = isAlice ? "ALPHA" : "BETA"
    let otherRole = isAlice ? "BETA" : "ALPHA"
    var document: [String: Any] = [
      "version": 1, "agent": agent, "family": "fam", "mode": mode,
      "state_dir": folder.file("state/\(agent)"),
      "file": [
        "format": "markdown-headers", "arrow": "->", "mailbox": folder.file("box/MAILBOX.md"),
        "role": role, "seen": folder.file("box/\(role).seen"),
        "lock": folder.file("box/append.lock"),
      ],
      "commline": [
        "binary": service.commlineBinary, "store": service.store, "principal_id": me.principalID,
        "token_file": me.tokenFile,
      ],
      "peers": [
        [
          "name": isAlice ? "bob" : "alice", "role": otherRole, "principal_id": other.principalID,
          "mode": peerMode,
        ]
      ],
    ]
    if !file { document["file"] = nil }
    let data = try JSONSerialization.data(withJSONObject: document, options: [.sortedKeys])
    let documentPath = folder.file("docs/\(agent).json")
    try FileManager.default.createDirectory(
      atPath: folder.file("docs"), withIntermediateDirectories: true)
    try data.write(to: URL(fileURLWithPath: documentPath))
    let settingsDir = "\(home)/.config/agent-mail"
    try FileManager.default.createDirectory(atPath: settingsDir, withIntermediateDirectories: true)
    let script = "\(settingsDir)/agents_settings_\(agent).sh"
    try "#!/bin/bash\ncat '\(documentPath)'\n".write(
      toFile: script, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script)
  }

  func environment(extra: [String: String] = [:]) -> [String: String] {
    ["HOME": home, "PATH": "/usr/bin:/bin", "LC_ALL": "C"].merging(extra) { _, new in new }
  }

  func run(_ arguments: [String], umask: String) async throws -> Outcome {
    try await start(arguments, umask: umask).finish()
  }

  @discardableResult
  func run(
    _ arguments: [String], stdin: String? = nil, extraEnvironment: [String: String] = [:]
  ) async throws -> Outcome {
    let process = try start(arguments, stdin: stdin, extraEnvironment: extraEnvironment)
    return await process.finish()
  }

  func start(
    _ arguments: [String], stdin: String? = nil, extraEnvironment: [String: String] = [:],
    keepStdinOpen: Bool = false, umask: String? = nil
  ) throws -> RunningProcess {
    let process = Process()
    if let umask {
      // The mask of a test process is shared by every test, so only a child gets another one.
      process.executableURL = URL(fileURLWithPath: "/bin/sh")
      process.arguments =
        ["-c", "umask \(umask); exec \"$0\" \"$@\"", try Self.binaryPath()] + arguments
    } else {
      process.executableURL = URL(fileURLWithPath: try Self.binaryPath())
      process.arguments = arguments
    }
    process.environment = environment(extra: extraEnvironment)
    let out = Pipe()
    let err = Pipe()
    let input = Pipe()
    process.standardOutput = out
    process.standardError = err
    process.standardInput = input
    try process.run()
    if let stdin { input.fileHandleForWriting.write(Data(stdin.utf8)) }
    if !keepStdinOpen { try? input.fileHandleForWriting.close() }
    let running = RunningProcess(process: process, out: out, err: err)
    if keepStdinOpen { running.heldInput = input }
    return running
  }

  func commlineWaitProcesses() async -> Int {
    (try? await service.waitProcessCount()) ?? -1
  }
}

final class RunningProcess: @unchecked Sendable {
  let process: Process
  private let out: Pipe
  private let err: Pipe
  private let lock = NSLock()
  private var outData = Data()
  private var errData = Data()
  private let group = DispatchGroup()
  /// The write end of standard input, kept open so that the child blocks reading it.
  var heldInput: Pipe?

  init(process: Process, out: Pipe, err: Pipe) {
    self.process = process
    self.out = out
    self.err = err
    drain(out) { [self] data in lock.withLock { outData.append(data) } }
    drain(err) { [self] data in lock.withLock { errData.append(data) } }
  }

  private func drain(_ pipe: Pipe, _ sink: @escaping @Sendable (Data) -> Void) {
    group.enter()
    Thread.detachNewThread {
      Blocking.drain(pipe.fileHandleForReading, into: sink)
      self.group.leave()
    }
  }

  var isRunning: Bool { process.isRunning }

  func terminate() { process.terminate() }

  /// Waits up to `seconds` for the process to end; `nil` when it is still running.
  func outcomeOnExit(seconds: Double = hangGuard) async -> Outcome? {
    let process = process
    let ended = await OffPool.blocking { Blocking.waitForExit(process, seconds: seconds) }
    return ended ? await finish() : nil
  }

  func finish() async -> Outcome {
    let process = process
    let group = group
    await OffPool.blocking {
      _ = Blocking.waitForExit(process, seconds: hangGuard)
      _ = Blocking.join(group, seconds: hangGuard)
    }
    return lock.withLock {
      Outcome(
        status: process.terminationStatus, stdout: String(decoding: outData, as: UTF8.self),
        stderr: String(decoding: errData, as: UTF8.self))
    }
  }
}
