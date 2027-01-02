import CommunicationLineCLI
import CommunicationLineWire
import Darwin
import Foundation

/// A store folder with the key of one agent, removed by `remove()`.
struct AgentStoreFixture {
  static let token = "tok-agent-0123456789"

  let folder: String
  var agents: String { folder + "/agents" }
  var key: String { agents + "/a1.token" }

  init() throws {
    folder = "/tmp/cle-" + UUID().uuidString.prefix(8).lowercased()
    try FileManager.default.createDirectory(
      atPath: folder + "/agents", withIntermediateDirectories: true)
    try write(Self.token, to: key)
  }

  func write(_ token: String, to path: String) throws {
    try Data((token + "\n").utf8).write(to: URL(fileURLWithPath: path))
    guard chmod(path, 0o600) == 0 else { throw CocoaError(.fileWriteNoPermission) }
  }

  /// The four words a rule that allows the entry point fixes.
  func prefix(key: String? = nil) -> [String] {
    ["--store", folder, "--token-file", key ?? self.key]
  }

  func remove() {
    do {
      try FileManager.default.removeItem(atPath: folder)
    } catch {
      FileHandle.standardError.write(Data("cannot remove \(folder): \(error)\n".utf8))
    }
  }
}

/// The entry point on a fake connection that answers `whoami` with the given kind.
final class AgentEntryHarness: @unchecked Sendable {
  let connection: FakeConnection
  private(set) var standardOutput = ""
  private(set) var standardError = ""
  private let standardInput: String?
  private let away: Countdown

  init(
    kind: String = "principal", stdin: String? = nil, unreachableFor: Int = 0,
    answer: @escaping @Sendable (WireRequest) throws -> WireResponse = { _ in .success() }
  ) {
    standardInput = stdin
    let away = Countdown(unreachableFor)
    self.away = away
    connection = FakeConnection { request in
      if away.isStillAway() { throw ServiceConnectionError.unreachable("away") }
      return request.operation == "whoami"
        ? .success(.object(["kind": .string(kind)])) : try answer(request)
    }
  }

  var operations: [String] { connection.requests.map(\.operation) }

  func run(_ arguments: [String]) -> Int32 {
    let runner = CommandRunner(
      connect: { _ in self.connection },
      tokenReader: TokenReader(standardInput: { self.standardInput }),
      standardOutput: { self.standardOutput += $0 + "\n" },
      standardError: { self.standardError += $0 + "\n" }, host: FakeHost(),
      environment: RunnerEnvironment(pause: { _ in }, directoryExists: { _ in true }))
    return AgentEntry(runner: runner).run(arguments)
  }
}

/// Answers yes the given number of times.
final class Countdown: @unchecked Sendable {
  private let lock = NSLock()
  private var left: Int

  init(_ times: Int) { left = times }

  func isStillAway() -> Bool {
    lock.withLock {
      defer { left -= 1 }
      return left > 0
    }
  }
}
