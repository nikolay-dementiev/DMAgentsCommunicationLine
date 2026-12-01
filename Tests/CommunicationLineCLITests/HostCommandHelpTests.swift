import CommunicationLineCLI
import CommunicationLineInstall
import CommunicationLineWire
import Foundation
import Testing

/// The help of the commands that act on the host. It is tested in process, so that a defect which
/// runs the command instead of printing its help meets a recording launchd and a temporary home,
/// never the account that runs the tests.
struct HostCommandHelpTests {
  private static let commands = [
    ["install"], ["uninstall"], ["owner", "recover"], ["agent", "add"], ["family", "migrate"],
  ]

  @Test func test_help_ofEveryHostCommand_printsTheHelpAndReachesNeitherHostNorLaunchd() throws {
    for words in Self.commands {
      for form in 0..<4 {
        let world = try HelpWorld()
        let arguments = [
          words + ["--help"], words + ["-h"], ["help"] + words,
          words + world.options(for: words) + ["--help"],
        ][form]

        let status = world.run(arguments)

        let name = "\(words.joined(separator: " ")), form \(form)"
        #expect(status == 0, "\(name) exits 0: \(world.errors)")
        #expect(
          world.output.contains("commline \(words.joined(separator: " "))"),
          "\(name) prints the help: \(world.output)")
        #expect(world.errors.isEmpty, "\(name) writes nothing to stderr")
        #expect(world.host.calls.isEmpty, "\(name) makes no host call: \(world.host.calls)")
        #expect(
          world.launchd.calls.isEmpty, "\(name) asks nothing of launchd: \(world.launchd.calls)")
        let left = try FileManager.default.contentsOfDirectory(atPath: world.home)
        #expect(left.isEmpty, "\(name) leaves the home folder empty: \(left)")
      }
    }
  }
}

/// A temporary home and the real host commands on it, with everything that leaves the process
/// replaced: launchd only records, and no service is reached. The home is given to the host
/// commands as a value, because the home folder of the account does not follow `HOME`.
private final class HelpWorld {
  let root = "/tmp/clh-" + UUID().uuidString.prefix(8).lowercased()
  let launchd = CountingLaunchd()
  let host: RecordingHost
  private(set) var output = ""
  private(set) var errors = ""

  var home: String { root + "/home" }

  init() throws {
    let programs = URL(fileURLWithPath: root + "/programs", isDirectory: true)
    try FileManager.default.createDirectory(at: programs, withIntermediateDirectories: true)
    // An install that did run would then get as far as launchd.
    for name in [HostLayout.clientName, HostLayout.serviceName] {
      try Data().write(to: programs.appendingPathComponent(name))
    }
    try FileManager.default.createDirectory(
      atPath: root + "/home", withIntermediateDirectories: true)
    host = RecordingHost(
      forwardingTo: SystemHostCommands(
        executableFolder: programs, userID: 501,
        defaultHome: URL(fileURLWithPath: root + "/home", isDirectory: true), launchd: launchd,
        readiness: ImmediateReadiness(), connect: { _ in FakeConnection() }))
  }

  deinit { try? FileManager.default.removeItem(atPath: root) }

  func options(for words: [String]) -> [String] {
    let owner = ["--store", root + "/store", "--token-file", root + "/owner.token"]
    switch words {
    case ["uninstall"]: return ["--home", home, "--delete-data"]
    case ["agent", "add"]:
      return owner + ["--family", "f", "--role", "agent", "--name", "a", "--home", home]
    case ["family", "migrate"]: return owner + ["--plan", root + "/plan.json", "--home", home]
    default: return ["--home", home]
    }
  }

  func run(_ arguments: [String]) -> Int32 {
    CommandRunner(
      connect: { _ in FakeConnection() }, tokenReader: TokenReader(standardInput: { nil }),
      standardOutput: { self.output += $0 + "\n" }, standardError: { self.errors += $0 + "\n" },
      host: host
    ).run(arguments)
  }
}

/// The home the host commands work in without `--home` is the one they are given.
struct HostCommandHomeTests {
  @Test func test_withoutAHomeOption_theCommandsWorkInTheHomeTheyWereGiven() throws {
    let world = try HelpWorld()
    // A job of another home makes the install stop before its first write, wherever it looks.
    world.launchd.holds(
      LoadedJob(plistPath: "/tmp/clh-other/l.plist", programPath: "/tmp/clh-other/service"))

    let status = world.run(["install"])

    #expect(status == CommandExitStatus.failure.rawValue, "refused with the failure status")
    #expect(
      world.errors.contains("this home is \(world.home)"),
      "the home that was given, not the one of the account: \(world.errors)")
    #expect(world.launchd.calls == ["print"], "launchd is only asked")
    let left = try FileManager.default.contentsOfDirectory(atPath: world.home)
    #expect(left.isEmpty, "nothing was written: \(left)")
  }
}

private struct ImmediateReadiness: ServiceReadiness {
  func waitUntilAnswering(socket: URL, within seconds: TimeInterval) throws {}
}

private final class CountingLaunchd: LaunchdControl, @unchecked Sendable {
  private let lock = NSLock()
  private var recorded: [String] = []

  private var job: LoadedJob?

  var calls: [String] { lock.withLock { recorded } }

  func holds(_ loadedJob: LoadedJob) { lock.withLock { job = loadedJob } }

  private func record(_ call: String) { lock.withLock { recorded.append(call) } }

  func loadedJob(label: String, userID: UInt32) throws -> LoadedJob? {
    record("print")
    return lock.withLock { job }
  }

  func bootstrap(plist: URL, userID: UInt32) throws { record("bootstrap") }

  func bootout(label: String, userID: UInt32) throws { record("bootout") }
}

/// Records which host command was asked for, then runs it.
private final class RecordingHost: HostCommands {
  private let host: any HostCommands
  private(set) var calls: [String] = []

  init(forwardingTo host: any HostCommands) { self.host = host }

  func install(home: String?) throws -> [String] {
    calls.append("install")
    return try host.install(home: home)
  }

  func uninstall(home: String?, deleteData: Bool) throws -> [String] {
    calls.append("uninstall")
    return try host.uninstall(home: home, deleteData: deleteData)
  }

  func recoverOwner(home: String?) throws -> [String] {
    calls.append("owner recover")
    return try host.recoverOwner(home: home)
  }

  func addAgent(storeFolder: String, home: String?, ownerToken: String, request: AgentRequest)
    throws -> [String]
  {
    calls.append("agent add")
    return try host.addAgent(
      storeFolder: storeFolder, home: home, ownerToken: ownerToken, request: request)
  }

  func migrateFamily(
    storeFolder: String, home: String?, ownerToken: String, planFile: String, dryRun: Bool,
    asJSON: Bool
  ) throws -> [String] {
    calls.append("family migrate")
    return try host.migrateFamily(
      storeFolder: storeFolder, home: home, ownerToken: ownerToken, planFile: planFile,
      dryRun: dryRun, asJSON: asJSON)
  }
}
