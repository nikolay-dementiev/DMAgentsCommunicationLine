import CommunicationLineInstall
import CommunicationLineSetup
import CommunicationLineWire
import Foundation

/// What `agent check` found: the lines to print and whether every checked file is the same.
/// What `setup doctor` says; `problems` when it found one.
public struct DoctorOutput: Equatable, Sendable {
  public let lines: [String]
  public let problems: Bool

  public init(lines: [String], problems: Bool) {
    self.lines = lines
    self.problems = problems
  }
}

/// What `setup undo` says; `kept` when it left something it was to take back.
public struct UndoOutput: Equatable, Sendable {
  public let lines: [String]
  public let kept: Bool

  public init(lines: [String], kept: Bool) {
    self.lines = lines
    self.kept = kept
  }
}

public struct AgentCheckOutput: Equatable, Sendable {
  public let lines: [String]
  public let allSame: Bool

  public init(lines: [String], allSame: Bool) {
    self.lines = lines
    self.allSame = allSame
  }
}

/// The commands that act on the host instead of asking the service: install, uninstall and the
/// setup of an agent.
/// Each returns the lines to print.
public protocol HostCommands {
  /// The store folder of the commline installed under `home`, or under the home folder of the
  /// caller when nil.
  func installedStore(home: String?) -> String
  /// Installs under `home`, or under the home folder of the caller when nil. Returns the one JSON
  /// line of the document when `asJSON`. With `mailOnly` it places only the mail programs: no
  /// service, store or owner token.
  func install(home: String?, mailOnly: Bool, asJSON: Bool) throws -> [String]
  /// Removes what the install wrote under `home`, or under the home folder of the caller when nil.
  /// The store stays unless `deleteData` is set and no mail is pending.
  func uninstall(home: String?, deleteData: Bool, asJSON: Bool) throws -> [String]
  /// Loads (`enable`) or unloads (`disable`) the login item of `mail-wake` under `home`, or under
  /// the home folder of the caller when nil.
  func mailWake(enable: Bool, home: String?) throws -> [String]
  /// What `autostart enable` and `disable` use under `home`, or under the home folder of the caller
  /// when nil.
  func waking(home: String?) -> any WakeHost
  /// Says what is already set up under `home`, in the named project folders and mailbox files. It
  /// writes nothing. Returns the report as short lines, or as one JSON line when `asJSON`.
  func discover(
    home: String?, projects: [String], mailboxes: [String], asJSON: Bool
  ) throws -> [String]
  /// Turns the answers file into a plan of what `setup apply` will do and writes it to `planFile`,
  /// which must not be there. `ownerToken` is asked only when the service runs, to list the rights
  /// it holds. Returns the plan as short lines, or as one JSON line when `asJSON`.
  func plan(
    home: String?, answersFile: String, planFile: String, ownerToken: (String) throws -> String,
    asJSON: Bool
  ) throws -> [String]
  /// Runs an approved plan after one question on the terminal of the person. `ownerToken` reads
  /// the token file at the given path unless the command line names another.
  func apply(
    home: String?, planFile: String, ownerToken: (String) throws -> String, asJSON: Bool
  ) throws -> [String]
  /// Adds the mail section to the instruction files of an applied plan after one question on the
  /// terminal of the person. With `printOnly` it writes nothing and returns the text to paste.
  func link(home: String?, planFile: String, printOnly: Bool, asJSON: Bool) throws -> [String]
  /// Takes back what the run of one plan made, after one question. With neither file, the one
  /// record there is. With `dryRun` it changes nothing.
  func undo(
    home: String?, planFile: String?, journalFile: String?, dryRun: Bool,
    ownerToken: (String) throws -> String, asJSON: Bool
  ) throws -> UndoOutput
  /// Says whether mail reaches every agent `setup` made, and changes nothing. With `roundTrip`
  /// it sends a test message to each after one question.
  /// `also` holds the checks of what setup does not know of, such as waking.
  func doctor(
    home: String?, roundTrip: Bool, ownerToken: (String) throws -> String, asJSON: Bool,
    also: () -> [DoctorCheck]
  ) throws -> DoctorOutput
  /// Gives the owner a new token without the old one, for a lost or never written token file. It
  /// stops the service while the database changes and starts it again.
  func recoverOwner(home: String?, asJSON: Bool) throws -> [String]
  /// Creates an agent with the owner's token. Its files go inside `storeFolder`; a mail command for
  /// a client goes under `home`, or under the home folder of the caller when nil.
  func addAgent(
    storeFolder: String, home: String?, ownerToken: String, request: AgentRequest, asJSON: Bool
  ) throws -> [String]
  /// Compares the files of the agent that owns `agentToken` with what the current templates
  /// produce. It reads files and asks the service one question, and writes nothing. Returns the
  /// report as text lines, or as one JSON line when `asJSON`.
  func checkAgent(
    storeFolder: String, home: String?, agentToken: String, client: AgentClient?, asJSON: Bool
  ) throws -> AgentCheckOutput
  /// Moves one family to commline as its plan file says: checks, creates its agents, proves their
  /// mail and returns the report, as one JSON line when `asJSON`. With `dryRun` it returns what it
  /// would create and creates nothing.
  func migrateFamily(
    storeFolder: String, home: String?, ownerToken: String, planFile: String, dryRun: Bool,
    asJSON: Bool
  ) throws -> [String]
}

/// The host commands on one account: its home, its launchd, and the programs next to the running
/// `commline`. The home and launchd have no default, so that only the entry point of the program
/// names the real ones.
public struct SystemHostCommands: HostCommands {
  private let executableFolder: URL
  private let userID: UInt32
  private let defaultHome: URL
  private let launchd: any LaunchdControl
  private let readiness: any ServiceReadiness
  let connect: (String) -> any ServiceConnection
  private let pendingMail: any PendingMailCounter
  private let hasTerminal: @Sendable () -> Bool
  private let environment: [String: String]
  let askPerson: @Sendable (String) -> String?
  let runTool: MailHook.Run
  let sayError: @Sendable (Data) throws -> Void
  var interactive: Bool { hasTerminal() }
  var programs: URL { executableFolder }
  var user: UInt32 { userID }
  var control: any LaunchdControl { launchd }
  var probe: any ServiceReadiness { readiness }

  public init(
    executableFolder: URL, userID: UInt32 = UInt32(geteuid()),
    defaultHome: URL, launchd: any LaunchdControl,
    readiness: any ServiceReadiness = SocketReadiness(),
    connect: @escaping (String) -> any ServiceConnection = {
      WholeListConnection(SocketServiceConnection(socketPath: $0))
    },
    pendingMail: any PendingMailCounter = StorePendingMailCounter(),
    hasTerminal: @escaping @Sendable () -> Bool = { false },
    environment: [String: String] = [:],
    askPerson: @escaping @Sendable (String) -> String? = { _ in nil },
    runTool: @escaping MailHook.Run = { try ForegroundProgram.run($0, $1, errors: $2) },
    sayError: @escaping @Sendable (Data) throws -> Void = {
      try FileHandle.standardError.write(contentsOf: $0)
    }
  ) {
    self.askPerson = askPerson
    self.runTool = runTool
    self.sayError = sayError
    self.environment = environment
    self.executableFolder = executableFolder
    self.userID = userID
    self.defaultHome = defaultHome
    self.launchd = launchd
    self.readiness = readiness
    self.connect = connect
    self.pendingMail = pendingMail
    self.hasTerminal = hasTerminal
  }

  /// The one place that decides which home a command works in. `defaultHome` is injected, so a
  /// test never has to reach the home of the account that runs it.
  func layout(for home: String?) -> HostLayout {
    HostLayout(home: home.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? defaultHome)
  }

  public func install(home: String?, mailOnly: Bool, asJSON: Bool) throws -> [String] {
    let installer = Installer(
      layout: layout(for: home), executableFolder: executableFolder, userID: userID,
      launchd: launchd, readiness: readiness, connect: connect)
    if mailOnly {
      let report = try installer.installMailPrograms()
      if asJSON { return [try Self.line(report.jsonValue)] }
      return [report.upgraded ? "upgraded" : "installed"] + Self.lines(report)
        + [Self.enableLine(home: home)]
    }
    let report = try installer.install()
    if asJSON { return [try Self.line(report.jsonValue)] }
    return [
      report.upgraded ? "upgraded" : "installed",
      "programs: \(report.binFolder)",
      "store: \(report.storeFolder)",
      report.ownerTokenIssued
        ? "owner token file: \(report.ownerTokenPath)"
        : "owner token file kept: \(report.ownerTokenPath)",
    ]
      + (report.mail.map(Self.lines) ?? [
        "mail programs: left as they are; run install of a release to place them"
      ]) + [Self.enableLine(home: home)]
  }

  /// The last line of an install: mail-wake is placed but never started by it.
  private static func enableLine(home: String?) -> String {
    let option = home.map { " " + ShellLine.of(["--home", $0]) } ?? ""
    return "to start mail-wake, run: \(MailWakeJob.enableCommand)\(option)"
  }

  private static func lines(_ mail: MailInstallReport) -> [String] {
    ["mail programs: \(mail.programsFolder)"]
      + (mail.rollbackFolder.map { ["mail rollback: \($0)"] } ?? [])
      + [Self.notifierLine(mail.notifier)]
  }

  private static func notifierLine(_ notifier: NotifierInstall) -> String {
    switch notifier {
    case .installed(let path):
      return "notification program: \(path) (allow it with: \(MailWakeJob.enableCommand))"
    case .notInstalled(let reason):
      return "notification program not installed, so mail-wake can show nothing: \(reason)"
    }
  }

  public func uninstall(home: String?, deleteData: Bool, asJSON: Bool) throws -> [String] {
    let report = try Uninstaller(
      layout: layout(for: home), userID: userID, launchd: launchd, pendingMail: pendingMail
    ).uninstall(deleteData: deleteData)
    if asJSON { return [try Self.line(report.jsonValue)] }
    let store = report.storeFolder.map {
      report.storeDeleted ? "store deleted: \($0)" : "store kept: \($0)"
    }
    return ["uninstalled"] + [store].compactMap { $0 }
      + report.mailRollbacks.map { "mail rollback kept: \($0)" }
      + report.left.map { "left in place: \($0)" }
      // Uninstall cannot edit a client's configuration.
      + (report.removed.contains { $0.hasSuffix("/bin/mail-hook") }
        ? ["remove the client hook entries that name mail-hook"] : [])
  }

  public func discover(
    home: String?, projects: [String], mailboxes: [String], asJSON: Bool
  ) throws -> [String] {
    let report = discovery(home: home, projects: projects, mailboxes: mailboxes)
    if asJSON { return [Self.terminalSafe(try Self.line(report.jsonValue))] }
    return Self.lines(report)
  }

  /// The variables describe the account of the caller, not another home.
  func moved(_ home: String?) -> Set<ClientID> {
    home == nil ? ClientID.moved(in: environment) : []
  }

  func discovery(home: String?, projects: [String], mailboxes: [String]) -> DiscoveryReport {
    SetupDiscovery(
      home: layout(for: home).home, userID: userID, launchd: launchd,
      system: ProcessInfo.processInfo.operatingSystemVersion,
      // The variables describe the account of the caller, not another home.
      environment: home == nil ? environment : [:]
    ).run(
      DiscoveryRequest(
        projects: projects.map { URL(fileURLWithPath: $0, isDirectory: true) },
        mailboxes: mailboxes.map { URL(fileURLWithPath: $0) }))
  }

  /// The encoder leaves DEL, the C1 controls, the direction marks and the line separators as they
  /// are. They occur only inside strings, where their escape means the same.
  static func terminalSafe(_ json: String) -> String {
    json.unicodeScalars.reduce(into: "") { out, scalar in
      switch scalar.value {
      case 0x7F...0x9F, 0x200E, 0x200F, 0x2028...0x202E, 0x2066...0x2069:
        let hex = String(scalar.value, radix: 16, uppercase: true)
        out += "\\u" + String(repeating: "0", count: 4 - hex.count) + hex
      default:
        out.unicodeScalars.append(scalar)
      }
    }
  }

  /// The short form of the report. Paths come from files of the machine, so they are escaped.
  static func lines(_ report: DiscoveryReport) -> [String] {
    let found = report.clients.filter { $0.state == .found }.map(\.id.rawValue)
    let mailKit = report.mailKit
    return [
      "platform: \(report.platform.os)\(report.platform.supported ? "" : " (not supported)")",
      "commline: \(report.commline.state.rawValue)",
      "mail kit: \(mailKit.state.rawValue), \(mailKit.agents.count) agent(s)",
      "clients: \(found.isEmpty ? "none found" : found.joined(separator: ", "))",
      "mailboxes: \(report.mailboxes.count)",
      "channel: \(report.channel.recommended.rawValue) (\(report.channel.reason))",
    ]
      + report.unknown.map { Renderer.escaped("unknown: \($0.path): \($0.why)") }
      + (report.truncated ? ["some folders were not looked through"] : [])
      + ["for the whole report add --json"]
  }

  public func installedStore(home: String?) -> String {
    layout(for: home).storeFolder.path
  }

  public func mailWake(enable: Bool, home: String?) throws -> [String] {
    let job = MailWakeJob(home: layout(for: home).home, userID: userID, launchd: launchd)
    guard enable else { return try job.disable() }
    let lines = try job.enable()
    // The program asks and answers in the account's own home, so another home is not asked about.
    guard home == nil else { return lines }
    return lines + NotificationPermissionStep(home: defaultHome).run(hasTerminal: hasTerminal())
  }

  public func recoverOwner(home: String?, asJSON: Bool) throws -> [String] {
    let report = try OwnerRecovery(
      layout: layout(for: home), userID: userID, launchd: launchd, readiness: readiness
    ).recover()
    if asJSON { return [try Self.line(report.jsonValue)] }
    return "\(report)".split(separator: "\n").map(String.init)
  }

  public func addAgent(
    storeFolder: String, home: String?, ownerToken: String, request: AgentRequest, asJSON: Bool
  ) throws -> [String] {
    let layout = layout(for: home)
    let report = try AgentSetup(
      layout: layout, storeFolder: URL(fileURLWithPath: storeFolder, isDirectory: true),
      manifest: FileManifestListing(manifestURL: layout.manifestURL), connect: connect
    ).add(request, ownerToken: ownerToken)
    if asJSON { return [try Self.line(report.jsonValue)] }
    return [
      "agent: \(report.principalID)", "token file: \(report.tokenFile)",
      "instructions: \(report.instructionFile)",
    ] + (report.commandFile.map { ["command: \($0)"] } ?? [])
  }

  public func checkAgent(
    storeFolder: String, home: String?, agentToken: String, client: AgentClient?, asJSON: Bool
  ) throws -> AgentCheckOutput {
    let report = try AgentCheck(
      layout: layout(for: home), storeFolder: URL(fileURLWithPath: storeFolder, isDirectory: true),
      connect: connect
    ).check(token: agentToken, client: client)
    return AgentCheckOutput(
      lines: asJSON ? [try Self.line(report.jsonValue)] : report.textLines,
      allSame: report.allSame)
  }

  public func migrateFamily(
    storeFolder: String, home: String?, ownerToken: String, planFile: String, dryRun: Bool,
    asJSON: Bool
  ) throws -> [String] {
    let plan = try FamilyPlan.load(from: planFile)
    let layout = layout(for: home)
    // A dry run creates nothing, so there is nothing a signal could leave behind.
    let stop: any StopRequests = dryRun ? NoStopRequests() : try SignalStopRequests()
    let migration = FamilyMigration(
      layout: layout, storeFolder: URL(fileURLWithPath: storeFolder, isDirectory: true),
      manifest: FileManifestListing(manifestURL: layout.manifestURL), connect: connect, stop: stop)
    if dryRun { return try migration.dryRun(plan, ownerToken: ownerToken) }
    let report = try migration.migrate(plan, ownerToken: ownerToken)
    guard asJSON else { return report.textLines }
    return [try Self.line(report.jsonValue)]
  }

  static func line(_ document: WireValue) throws -> String {
    String(decoding: try WireCoding.encode(document), as: UTF8.self)
  }
}
