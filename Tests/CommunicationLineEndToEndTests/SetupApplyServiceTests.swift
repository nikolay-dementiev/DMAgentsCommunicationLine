import CommunicationLineCLI
import CommunicationLineInstall
import CommunicationLineWire
import Foundation
import Testing

/// Does the first request of one operation and loses its answer.
private final class LosingConnection: ServiceConnection, @unchecked Sendable {
  private let inner: any ServiceConnection
  private let operation: String
  private let once: Once

  init(_ inner: any ServiceConnection, losing operation: String, once: Once) {
    self.inner = inner
    self.operation = operation
    self.once = once
  }

  func exchange(_ request: WireRequest) throws -> WireResponse {
    let response = try inner.exchange(request)
    if request.operation == operation, once.first() {
      throw ServiceConnectionError.unreachable("the answer was lost")
    }
    return response
  }
}

private final class Screen: @unchecked Sendable {
  var text = ""
}

/// `commline setup` against the installed service process. The person and the mail tool are
/// played by the test; no terminal and no mail program is started.
private struct SetupWorld {
  let installed: InstalledWorld
  let token: String
  var layout: HostLayout { installed.layout }
  private var home: URL { layout.home }

  init() async throws {
    installed = try InstalledWorld(subfolder: "fixture-home")
    _ = try await installed.install()
    token = try String(contentsOf: installed.layout.ownerTokenURL, encoding: .utf8)
      .trimmingCharacters(in: .newlines)
  }

  func run(_ arguments: [String], losing operation: String = "") throws -> (
    Int32, String, String
  ) {
    let once = Once()
    let connect: @Sendable (String) -> any ServiceConnection = {
      LosingConnection(SocketServiceConnection(socketPath: $0), losing: operation, once: once)
    }
    var errors = ""
    let screen = Screen()
    let host = SystemHostCommands(
      executableFolder: try builtExecutable("commline").deletingLastPathComponent(), userID: 501,
      defaultHome: home, launchd: installed.launchd, connect: connect, hasTerminal: { true },
      askPerson: {
        screen.text += $0
        return "y"
      }, runTool: { _, _, _ in 0 })
    let status = CommandRunner(
      connect: connect, tokenReader: TokenReader(standardInput: { nil }),
      standardOutput: { _ in }, standardError: { errors += $0 + "\n" }, host: host
    ).run(arguments)
    return (status, errors, screen.text)
  }

  /// Writes the answers and the plan made from them.
  func plan() throws {
    let agents = { (names: [String]) in
      names.map { #"{"name":""# + $0 + #"","client":"claude-code","folder":"/tmp/p"}"# }
        .joined(separator: ",")
    }
    let answers =
      #"{"version":1,"channel":"commline","groups":[{"name":"demo","agents":["#
      + agents(["writer", "reader"]) + #"]},{"name":"other","agents":["# + agents(["peer"])
      + #"]}],"reads":[{"reader":"reader","agent":"writer"}],"#
      + #""sends_across":[{"from_group":"demo","to_group":"other"}]}"#
    try Data(answers.utf8).write(to: home.appendingPathComponent("answers.json"))
    let (status, errors, _) = try run([
      "setup", "plan", "--answers", home.appendingPathComponent("answers.json").path,
      "--out", planPath, "--token-file", layout.ownerTokenURL.path,
    ])
    #expect(status == 0, "a plan: \(errors)")
  }

  private var planPath: String { home.appendingPathComponent("plan.json").path }

  func apply(losing operation: String = "") throws -> (Int32, String, String) {
    try run(["setup", "apply", "--plan", planPath], losing: operation)
  }

  func list(_ operation: String, _ key: String) throws -> [[String: WireValue]] {
    let response = try SocketServiceConnection(socketPath: layout.socketURL.path).exchange(
      WireRequest(token: token, operation: operation, arguments: [:]))
    guard case .object(let fields)? = response.result, case .array(let items)? = fields[key]
    else { throw ProcessError.didNotStart("\(operation) answered: \(response)") }
    return items.compactMap { if case .object(let item) = $0 { item } else { nil } }
  }
}

struct SetupApplyServiceTests {
  @Test(arguments: ["", "principal.create", "credential.issue", "grant.add", "rule.add"])
  func test_theStoreSteps_doneByTheService_areNotDoneTwice(lost: String) async throws {
    let world = try await SetupWorld()

    try await offPool {
      try world.plan()
      if !lost.isEmpty {
        let (status, errors, _) = try world.apply(losing: lost)
        #expect(status != 0, "stopped at \(lost): \(errors)")
      }
      let (status, errors, screen) = try world.apply()

      #expect(status == 0, "applied: \(errors)")
      // Only an agent that a lost answer left enabled is named to be disabled.
      #expect(screen.contains("Disable principal") == (lost == "principal.create"), "\(screen)")
      let principals = try world.list("principal.list", "principals")
      let enabled = principals.filter { $0["enabled"] != .bool(false) }
        .compactMap { if case .string(let name)? = $0["name"] { name } else { nil } }
      for name in ["writer", "reader", "peer"] {
        #expect(enabled.filter { $0 == name }.count == 1, "one \(name): \(enabled)")
      }
      let off = principals.filter { $0["enabled"] == .bool(false) }.count
      let cut = ["principal.create", "credential.issue"].contains(lost)
      #expect(off == (cut ? 1 : 0), "only the cut one is off: \(principals)")
      let grants = try world.list("grant.list", "grants").filter {
        $0["target_kind"] == .string("principal") && $0["revoked"] != .bool(true)
      }
      #expect(grants.count == 1, "one grant: \(grants)")
      #expect(try world.list("rule.list", "rules").count == 1, "one rule")
    }
  }
}
