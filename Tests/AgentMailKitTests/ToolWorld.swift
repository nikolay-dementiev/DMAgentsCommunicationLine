import AgentMailCommlineChannel
import AgentMailShared
import AgentMailApplication
import AgentMailDomain
import AgentMailKit
import AgentMailTestSupport
import Foundation

final class ScriptedTerminal: Terminal, @unchecked Sendable {
  private let lock = NSLock()
  private var queue: [String?]
  private var questions: [String] = []
  let isInteractive: Bool

  init(interactive: Bool = true, answers: [String?] = []) {
    isInteractive = interactive
    queue = answers
  }

  func ask(_ question: String) -> String? {
    lock.withLock {
      questions.append(question)
      return queue.isEmpty ? nil : queue.removeFirst()
    }
  }

  var asked: [String] { lock.withLock { questions } }
}

final class StubDirectory: CommlineDirectory, @unchecked Sendable {
  private let lock = NSLock()
  private var count = 0
  var principals: [PrincipalInfo] = []
  var failure: KitFailure?
  var starts: Result<StartStates, KitFailure> = .success(StartStates(known: false))
  var calls: Int { lock.withLock { count } }

  func startStates(channel: AgentSettings.CommlineChannel) async throws -> StartStates {
    try starts.get()
  }

  func principals(
    family: String?, channel: AgentSettings.CommlineChannel, observerTokenFile: String
  ) async throws -> [PrincipalInfo] {
    lock.withLock { count += 1 }
    if let failure { throw failure }
    return principals
  }
}

/// A settings folder with a master file, generated scripts, token files and a fixed clock.
final class ToolWorld: @unchecked Sendable {
  let folder = TemporaryFolder()
  var root: String { folder.path }
  var settingsDir: String { folder.file("settings") }
  let directory = StubDirectory()

  init(mutate: (inout [String: Any]) -> Void = { _ in }, generate: Bool = true) throws {
    try FileManager.default.createDirectory(
      atPath: settingsDir, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    for id in ["pid-alice", "pid-bob"] {
      folder.write("tokens/\(id).token", "secret", mode: 0o600)
    }
    folder.write("observer.token", "obs", mode: 0o600)
    folder.write("box/MAILBOX.md", "")  // creating a mailbox is a setup step, not the facade's
    let data = MasterFixture.data(root: root, mutate: mutate)
    try data.write(to: URL(fileURLWithPath: "\(settingsDir)/agents_settings.json"))
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o600], ofItemAtPath: "\(settingsDir)/agents_settings.json")
    directory.principals = [
      PrincipalInfo(
        id: "pid-alice", family: "fam", role: "agent", name: "alice", enabled: true, pending: 0,
        listeningSinceMs: nil),
      PrincipalInfo(
        id: "pid-bob", family: "fam", role: "agent", name: "bob", enabled: true, pending: 2,
        listeningSinceMs: nil),
    ]
    if generate {
      for name in ["alice", "bob"] {
        let path = "\(settingsDir)/agents_settings_\(name).sh"
        try ViewScript.text(agent: name).write(toFile: path, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path)
      }
    }
  }

  var masterBytes: Data {
    (try? Data(contentsOf: URL(fileURLWithPath: "\(settingsDir)/agents_settings.json"))) ?? Data()
  }

  func mode(of agent: String) throws -> Mode? {
    try MasterFile.parse(masterBytes).agents[agent]?.mode
  }

  func dependencies(terminal: any Terminal, clock: any WallClock = TickClock()) -> KitDependencies {
    KitDependencies(
      clock: clock, writer: AtomicMasterWriter(), terminal: terminal,
      runner: FoundationProcessRunner(), directory: directory)
  }

  func logLines() -> [[String: Any]] {
    (folder.read("settings/flips.log") ?? "").split(separator: "\n").compactMap {
      (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any]
    }
  }

  func run(
    _ tool: KitTool, _ arguments: [String], terminal: any Terminal,
    clock: any WallClock = TickClock()
  ) async -> KitResult {
    await KitMain.execute(
      tool: tool, arguments: arguments + ["--settings-dir", settingsDir] + patientChannels,
      environment: [:],
      dependencies: dependencies(terminal: terminal, clock: clock))
  }

  /// Writes one line the way the facade's event log does.
  func plantEvent(agent: String, atMs: Int, kind: String, detail: String, op: String = "status") {
    let line: [String: Any] = [
      "v": 1, "at_ms": atMs, "op": op, "kind": kind, "channel": NSNull(), "detail": detail,
      "mail_id": NSNull(),
    ]
    let data = (try? JSONSerialization.data(withJSONObject: line, options: [.sortedKeys])) ?? Data()
    let path = "\(root)/state/\(agent)/events.jsonl"
    try? FileManager.default.createDirectory(
      atPath: "\(root)/state/\(agent)", withIntermediateDirectories: true)
    let existing = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
    try? (existing + String(decoding: data, as: UTF8.self) + "\n").write(
      toFile: path, atomically: true, encoding: .utf8)
  }
}

struct TickClock: WallClock {
  func nowMs() -> Int64 { Int64(Date().timeIntervalSince1970 * 1000) }
}

final class ManualClock: WallClock, @unchecked Sendable {
  private let lock = NSLock()
  private var value: Int64
  init(_ start: Int64) { value = start }
  func nowMs() -> Int64 { lock.withLock { value } }
  func set(_ new: Int64) { lock.withLock { value = new } }
}
