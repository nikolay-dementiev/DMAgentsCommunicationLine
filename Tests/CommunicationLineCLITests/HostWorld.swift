import CommunicationLineCLI
import CommunicationLineInstall
import CommunicationLineSetup
import CommunicationLineWire
import Foundation

/// A temporary home and the real host commands on it, with everything that leaves the process
/// replaced: launchd only records, and no service is reached. The home is given to the host
/// commands as a value, because the home folder of the account does not follow `HOME`.
final class HostWorld {
  let root = "/tmp/clh-" + UUID().uuidString.prefix(8).lowercased()
  let launchd = CountingLaunchd()
  let host: RecordingHost
  private(set) var output = ""
  private(set) var errors = ""

  var home: String { root + "/home" }

  init(service: @escaping @Sendable () -> FakeConnection = { FakeConnection() }) throws {
    let programs = URL(fileURLWithPath: root + "/programs", isDirectory: true)
    try FileManager.default.createDirectory(at: programs, withIntermediateDirectories: true)
    // An install that did run would then get as far as launchd.
    for name in [
      HostLayout.clientName, HostLayout.serviceName, HostLayout.starterName,
      HostLayout.agentEntryName,
    ]
      + MailLayout.programNames
    {
      try Data().write(to: programs.appendingPathComponent(name))
    }
    try FileManager.default.createDirectory(
      atPath: root + "/home", withIntermediateDirectories: true)
    host = RecordingHost(
      forwardingTo: SystemHostCommands(
        executableFolder: programs, userID: 501,
        defaultHome: URL(fileURLWithPath: root + "/home", isDirectory: true), launchd: launchd,
        readiness: ImmediateReadiness(), connect: { _ in service() }))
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

private struct ImmediateReadiness: ServiceReadiness {
  func waitUntilAnswering(socket: URL, within seconds: TimeInterval) throws {}
}

final class CountingLaunchd: LaunchdControl, @unchecked Sendable {
  private let lock = NSLock()
  private var recorded: [String] = []

  private var job: LoadedJob?

  var calls: [String] { lock.withLock { recorded } }

  func holds(_ loadedJob: LoadedJob) { lock.withLock { job = loadedJob } }
  func forget() { lock.withLock { job = nil } }
  private var refuses = false
  func refuseBootstrap() { lock.withLock { refuses = true } }

  private func record(_ call: String) { lock.withLock { recorded.append(call) } }

  func loadedJob(label: String, userID: UInt32) throws -> LoadedJob? {
    record("print")
    return lock.withLock { job }
  }

  func bootstrap(plist: URL, userID: UInt32) throws {
    if lock.withLock({ refuses }) { throw InstallError.launchd("refused") }
    record("bootstrap")
  }

  func bootout(label: String, userID: UInt32) throws { record("bootout") }
}

/// Records which host command was asked for, then runs it.
final class RecordingHost: HostCommands {
  func installedStore(home: String?) -> String { "/tmp/cl-installed-store" }
  private let host: any HostCommands
  private(set) var calls: [String] = []

  init(forwardingTo host: any HostCommands) { self.host = host }

  func waking(home: String?) -> any WakeHost { host.waking(home: home) }

  func install(home: String?, mailOnly: Bool, asJSON: Bool) throws -> [String] {
    calls.append("install")
    return try host.install(home: home, mailOnly: mailOnly, asJSON: asJSON)
  }

  func uninstall(home: String?, deleteData: Bool, asJSON: Bool) throws -> [String] {
    calls.append("uninstall")
    return try host.uninstall(home: home, deleteData: deleteData, asJSON: asJSON)
  }

  func discover(
    home: String?, projects: [String], mailboxes: [String], asJSON: Bool
  ) throws -> [String] {
    calls.append("setup discover")
    return try host.discover(home: home, projects: projects, mailboxes: mailboxes, asJSON: asJSON)
  }

  func plan(
    home: String?, answersFile: String, planFile: String, ownerToken: (String) throws -> String,
    asJSON: Bool
  ) throws -> [String] {
    calls.append("setup plan")
    return try host.plan(
      home: home, answersFile: answersFile, planFile: planFile, ownerToken: ownerToken,
      asJSON: asJSON)
  }

  func apply(
    home: String?, planFile: String, ownerToken: (String) throws -> String, asJSON: Bool
  ) throws -> [String] {
    calls.append("setup apply")
    return try host.apply(
      home: home, planFile: planFile, ownerToken: ownerToken, asJSON: asJSON)
  }

  func link(home: String?, planFile: String, printOnly: Bool, asJSON: Bool) throws -> [String] {
    calls.append("setup link")
    return try host.link(home: home, planFile: planFile, printOnly: printOnly, asJSON: asJSON)
  }

  func undo(
    home: String?, planFile: String?, journalFile: String?, dryRun: Bool,
    ownerToken: (String) throws -> String, asJSON: Bool
  ) throws -> UndoOutput {
    calls.append("setup undo")
    return try host.undo(
      home: home, planFile: planFile, journalFile: journalFile, dryRun: dryRun,
      ownerToken: ownerToken, asJSON: asJSON)
  }

  func doctor(
    home: String?, roundTrip: Bool, ownerToken: (String) throws -> String, asJSON: Bool,
    also: () -> [DoctorCheck]
  ) throws -> DoctorOutput {
    calls.append("setup doctor")
    return try host.doctor(
      home: home, roundTrip: roundTrip, ownerToken: ownerToken, asJSON: asJSON, also: also)
  }

  func mailWake(enable: Bool, home: String?) throws -> [String] {
    calls.append(enable ? "mail-wake enable" : "mail-wake disable")
    return try host.mailWake(enable: enable, home: home)
  }

  func recoverOwner(home: String?, asJSON: Bool) throws -> [String] {
    calls.append("owner recover")
    return try host.recoverOwner(home: home, asJSON: asJSON)
  }

  func addAgent(
    storeFolder: String, home: String?, ownerToken: String, request: AgentRequest, asJSON: Bool
  ) throws -> [String] {
    calls.append("agent add")
    return try host.addAgent(
      storeFolder: storeFolder, home: home, ownerToken: ownerToken, request: request,
      asJSON: asJSON)
  }

  func checkAgent(
    storeFolder: String, home: String?, agentToken: String, client: AgentClient?, asJSON: Bool
  ) throws -> AgentCheckOutput {
    calls.append("agent check")
    return try host.checkAgent(
      storeFolder: storeFolder, home: home, agentToken: agentToken, client: client, asJSON: asJSON)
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
