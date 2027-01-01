import CommunicationLineApplication
import CommunicationLineCLI
import CommunicationLineInstall
import CommunicationLineSetup
import CommunicationLineWire
import Darwin
import Foundation

/// Records the requests it is given and answers from a script.
final class FakeConnection: ServiceConnection, @unchecked Sendable {
  private let lock = NSLock()
  private var recorded: [WireRequest] = []
  private let answer: @Sendable (WireRequest) throws -> WireResponse

  init(answer: @escaping @Sendable (WireRequest) throws -> WireResponse = { _ in .success() }) {
    self.answer = answer
  }

  private var recordedDeadlines: [Date] = []

  var requests: [WireRequest] { lock.withLock { recorded } }
  var deadlines: [Date] { lock.withLock { recordedDeadlines } }

  func exchange(_ request: WireRequest, deadline: Date) throws -> WireResponse {
    lock.withLock { recordedDeadlines.append(deadline) }
    return try exchange(request)
  }

  func exchange(_ request: WireRequest) throws -> WireResponse {
    lock.withLock { recorded.append(request) }
    return try answer(request)
  }
}

/// Records the host commands it is given and answers from a script.
final class FakeHost: HostCommands, @unchecked Sendable {
  func waking(home: String?) -> any WakeHost { NoWaking() }

  private let lock = NSLock()
  private var installRecords: [String?] = []
  private var mailOnlyRecords: [Bool] = []
  private let result: Result<[String], any Error>

  private let checkedAllSame: Bool

  init(result: Result<[String], any Error> = .success(["installed"]), allSame: Bool = true) {
    self.result = result
    checkedAllSame = allSame
  }

  struct CheckCall: Equatable {
    let store: String
    let home: String?
    let agentToken: String
    let client: AgentClient?
    let asJSON: Bool
  }
  private var checkRecords: [CheckCall] = []
  var checks: [CheckCall] { lock.withLock { checkRecords } }

  func checkAgent(
    storeFolder: String, home: String?, agentToken: String, client: AgentClient?, asJSON: Bool
  ) throws -> AgentCheckOutput {
    lock.withLock {
      checkRecords.append(
        CheckCall(
          store: storeFolder, home: home, agentToken: agentToken, client: client, asJSON: asJSON))
    }
    return AgentCheckOutput(lines: try result.get(), allSame: checkedAllSame)
  }

  struct AgentCall: Equatable {
    let store: String
    let home: String?
    let ownerToken: String
    let request: AgentRequest
  }
  private var agentRecords: [AgentCall] = []

  struct UninstallCall: Equatable {
    let home: String?
    let deleteData: Bool
  }
  private var uninstallRecords: [UninstallCall] = []

  struct MigrationCall: Equatable {
    let store: String
    let home: String?
    let ownerToken: String
    let planFile: String
    let dryRun: Bool
    let asJSON: Bool
  }
  private var migrationRecords: [MigrationCall] = []

  private var recoveryRecords: [String?] = []
  private var jsonRecords: [String: Bool] = [:]

  var installs: [String?] { lock.withLock { installRecords } }
  var mailOnlyInstalls: [Bool] { lock.withLock { mailOnlyRecords } }
  var agents: [AgentCall] { lock.withLock { agentRecords } }
  var uninstalls: [UninstallCall] { lock.withLock { uninstallRecords } }
  var recoveries: [String?] { lock.withLock { recoveryRecords } }
  var migrations: [MigrationCall] { lock.withLock { migrationRecords } }
  /// Whether the last call of each host command asked for JSON, by command name.
  var jsonAsked: [String: Bool] { lock.withLock { jsonRecords } }

  func migrateFamily(
    storeFolder: String, home: String?, ownerToken: String, planFile: String, dryRun: Bool,
    asJSON: Bool
  ) throws -> [String] {
    lock.withLock {
      migrationRecords.append(
        MigrationCall(
          store: storeFolder, home: home, ownerToken: ownerToken, planFile: planFile,
          dryRun: dryRun, asJSON: asJSON))
    }
    return try result.get()
  }

  /// The store folder of an installed commline, as this host answers it.
  var installedStoreFolder = "/tmp/cl-installed-store"
  private var storeRecords: [String?] = []
  var installedStoreAsked: [String?] { lock.withLock { storeRecords } }

  func installedStore(home: String?) -> String {
    lock.withLock {
      storeRecords.append(home)
      return installedStoreFolder
    }
  }

  struct MailWakeCall: Equatable {
    let enable: Bool
    let home: String?
  }
  private var mailWakeRecords: [MailWakeCall] = []
  var mailWakeCalls: [MailWakeCall] { lock.withLock { mailWakeRecords } }

  struct DiscoverCall: Equatable {
    let home: String?
    let projects: [String]
    let mailboxes: [String]
    let asJSON: Bool
  }
  private var discoverRecords: [DiscoverCall] = []
  var discoveries: [DiscoverCall] { lock.withLock { discoverRecords } }

  func discover(
    home: String?, projects: [String], mailboxes: [String], asJSON: Bool
  ) throws -> [String] {
    lock.withLock {
      discoverRecords.append(
        DiscoverCall(home: home, projects: projects, mailboxes: mailboxes, asJSON: asJSON))
    }
    return try result.get()
  }

  struct PlanCall: Equatable {
    let home: String?
    let answersFile: String
    let planFile: String
    let asJSON: Bool
  }
  private var planRecords: [PlanCall] = []
  var plans: [PlanCall] { lock.withLock { planRecords } }

  func plan(
    home: String?, answersFile: String, planFile: String, ownerToken: (String) throws -> String,
    asJSON: Bool
  ) throws -> [String] {
    lock.withLock {
      planRecords.append(
        PlanCall(home: home, answersFile: answersFile, planFile: planFile, asJSON: asJSON))
    }
    return try result.get()
  }

  func apply(
    home: String?, planFile: String, ownerToken: (String) throws -> String, asJSON: Bool
  ) throws -> [String] { try result.get() }

  func link(home: String?, planFile: String, printOnly: Bool, asJSON: Bool) throws -> [String] {
    try result.get()
  }

  func undo(
    home: String?, planFile: String?, journalFile: String?, dryRun: Bool,
    ownerToken: (String) throws -> String, asJSON: Bool
  ) throws -> UndoOutput {
    UndoOutput(lines: try result.get(), kept: false)
  }

  func doctor(
    home: String?, roundTrip: Bool, ownerToken: (String) throws -> String, asJSON: Bool,
    also: () -> [DoctorCheck]
  ) throws -> DoctorOutput {
    DoctorOutput(lines: try result.get(), problems: false)
  }

  func mailWake(enable: Bool, home: String?) throws -> [String] {
    lock.withLock { mailWakeRecords.append(MailWakeCall(enable: enable, home: home)) }
    return try result.get()
  }

  func recoverOwner(home: String?, asJSON: Bool) throws -> [String] {
    lock.withLock {
      recoveryRecords.append(home)
      jsonRecords["owner recover"] = asJSON
    }
    return try result.get()
  }

  func uninstall(home: String?, deleteData: Bool, asJSON: Bool) throws -> [String] {
    lock.withLock {
      uninstallRecords.append(UninstallCall(home: home, deleteData: deleteData))
      jsonRecords["uninstall"] = asJSON
    }
    return try result.get()
  }

  func install(home: String?, mailOnly: Bool, asJSON: Bool) throws -> [String] {
    lock.withLock {
      installRecords.append(home)
      mailOnlyRecords.append(mailOnly)
      jsonRecords["install"] = asJSON
    }
    return try result.get()
  }

  func addAgent(
    storeFolder: String, home: String?, ownerToken: String, request: AgentRequest, asJSON: Bool
  ) throws -> [String] {
    lock.withLock {
      agentRecords.append(
        AgentCall(store: storeFolder, home: home, ownerToken: ownerToken, request: request))
      jsonRecords["agent add"] = asJSON
    }
    return try result.get()
  }
}

/// A machine on which no process runs.
struct NoProcesses: ProcessInspecting {
  func process(of id: Int32) -> RunningProcess? { nil }
}

/// A runner on a fake connection, with its captured output.
final class CLIHarness: @unchecked Sendable {
  let connection: FakeConnection
  private(set) var standardOutput = ""
  private(set) var standardError = ""
  private(set) var connectedSockets: [String] = []
  private(set) var pauses: [TimeInterval] = []
  /// Folders that exist, as far as the waiter can tell. Everything exists unless a test says not.
  var missingFolders: Set<String> = []
  /// How far the clock moves on each reading; zero means requests come back instantly.
  var secondsPerReading: TimeInterval = 0
  private var elapsed: TimeInterval = 0
  /// After this many requests the reader of standard output is gone, as a closed pipe shows.
  var outputClosedAfterRequests: Int?
  private var standardInput: String?
  /// The user a token file must belong to.
  private let userID: UInt32
  private let encode: @Sendable (WireValue) throws -> Data
  private let reserveTokenFile: @Sendable (String) throws -> any ReservedTokenFile
  let host: FakeHost
  private let inbox: String?
  private let processes: any ProcessInspecting

  init(
    stdin: String? = nil, host: FakeHost = FakeHost(), userID: UInt32 = UInt32(geteuid()),
    encode: @escaping @Sendable (WireValue) throws -> Data = { try WireCoding.encode($0) },
    reserveTokenFile: @escaping @Sendable (String) throws -> any ReservedTokenFile = {
      try RunnerEnvironment.privateTokenFile($0)
    },
    inbox: String? = nil, processes: any ProcessInspecting = NoProcesses(),
    answer: @escaping @Sendable (WireRequest) throws -> WireResponse = { _ in .success() }
  ) {
    connection = FakeConnection(answer: answer)
    standardInput = stdin
    self.userID = userID
    self.encode = encode
    self.reserveTokenFile = reserveTokenFile
    self.host = host
    self.inbox = inbox
    self.processes = processes
  }

  func run(_ arguments: [String]) -> Int32 {
    let runner = CommandRunner(
      connect: { path in
        self.connectedSockets.append(path)
        return self.connection
      },
      tokenReader: TokenReader(standardInput: { self.standardInput }, userID: userID),
      standardOutput: { self.standardOutput += $0 + "\n" },
      standardError: { self.standardError += $0 + "\n" }, host: host,
      environment: RunnerEnvironment(
        pause: { self.pauses.append($0) },
        directoryExists: { !self.missingFolders.contains($0) },
        now: {
          self.elapsed += self.secondsPerReading
          return Date(timeIntervalSince1970: self.elapsed)
        },
        reserveTokenFile: reserveTokenFile,
        outputClosed: {
          guard let limit = self.outputClosedAfterRequests else { return false }
          return self.connection.requests.count >= limit
        },
        runIdentifier: { "run-under-test" }, timeZone: TimeZone(secondsFromGMT: 3600) ?? .gmt,
        processes: processes, inboxAddress: inbox),
      encode: encode)
    return runner.run(arguments)
  }
}

/// A private token file, removed by `remove()`.
struct TokenFileFixture {
  let path: String

  init(mode: mode_t = 0o600, token: String = "tok-0123456789") {
    path = "/tmp/clt-" + UUID().uuidString.prefix(8).lowercased()
    FileManager.default.createFile(atPath: path, contents: Data((token + "\n").utf8))
    chmod(path, mode)
  }

  func remove() { unlink(path) }
}

/// A machine on which nothing can be switched.
struct NoWaking: WakeHost {
  var storeFolder: String { "/tmp/cl-installed-store" }
  var isInteractive: Bool { false }
  var mailWakeEnabled: Bool { false }
  func ask(_ question: String) -> String? { nil }
  func requireReady(
    agentID: String, name: String, identify: (String) throws -> String
  ) throws -> [String] { [] }
  func starterLoaded() throws -> Bool { false }
  func loadStarter() throws {}
  func unloadStarter() throws {}
}
