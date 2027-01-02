import CommunicationLineDomain
import CommunicationLineInstall
import CommunicationLineSetup
import CommunicationLineWire
import Foundation

/// Runs one `commline` command line against a service and returns the exit status.
///
/// Standard output carries the result only; every diagnostic goes to standard error.
public struct CommandRunner {
  let connect: (String) -> any ServiceConnection
  let tokenReader: TokenReader
  let standardOutput: (String) -> Void
  let standardError: (String) -> Void
  let encode: (WireValue) throws -> Data
  let host: any HostCommands
  let environment: RunnerEnvironment

  public init(
    connect: @escaping (String) -> any ServiceConnection, tokenReader: TokenReader,
    standardOutput: @escaping (String) -> Void, standardError: @escaping (String) -> Void,
    host: any HostCommands, environment: RunnerEnvironment = .system,
    encode: @escaping (WireValue) throws -> Data = { try WireCoding.encode($0) }
  ) {
    self.host = host
    self.environment = environment
    self.encode = encode
    self.connect = connect
    self.tokenReader = tokenReader
    self.standardOutput = standardOutput
    self.standardError = standardError
  }

  public func run(_ arguments: [String]) -> Int32 {
    if arguments == ["--version"] {
      standardOutput(ProductVersion.current)
      return CommandExitStatus.success.rawValue
    }
    if arguments.count == 2, Set(arguments) == ["--version", "--json"] {
      return printVersionDocument()
    }
    let invocation = Invocation(arguments: arguments)
    let report = FailureReport(asJSON: invocation.jsonAsked, write: standardError, encode: encode)
    do {
      return try execute(invocation, report: report)
    } catch let failure as CommandFailure {
      return report.report(failure)
    } catch let error as UsageError {
      return report.report(
        CommandFailure(
          .usage, error.message,
          text: [
            "commline: \(error.message)",
            "commline: see \(Self.helpPointer(for: invocation.words))",
          ]))
    } catch let error as TokenInputError {
      return report.report(CommandFailure(.tokenInput, describe(error)))
    } catch TokenReservation.Failure.cannotCreate(let path, let reason) {
      return report.report(
        CommandFailure(.tokenFileNotCreated, "cannot create the token file \(path): \(reason)"))
    } catch {
      return report.report(CommandFailure(.commlineFailed, "\(error)"))
    }
  }

  /// `--version --json`: the program's version as one document of convention 1.
  private func printVersionDocument() -> Int32 {
    let body = WireValue.object([
      "program_version": .string(ProductVersion.current), "version": .integer(1),
    ])
    do {
      standardOutput(try Renderer.json(body, encode: encode))
      return CommandExitStatus.success.rawValue
    } catch {
      return FailureReport(asJSON: true, write: standardError, encode: encode).report(
        CommandFailure(.commlineFailed, "cannot encode the version: \(error)"))
    }
  }

  private func execute(_ invocation: Invocation, report: FailureReport) throws -> Int32 {
    if invocation.tokenGiven { try invocation.requireValidOptions() }
    if invocation.helpRequested || invocation.words.first == "help" {
      try answerHelp(invocation)
      return CommandExitStatus.success.rawValue
    }
    try invocation.requireValidOptions()
    if Self.autostartControls.contains(invocation.words) {
      try check(invocation, positionals: [])
      return try runAutostart(invocation)
    }
    if let status = try runHostCommand(invocation) { return status }
    let (command, positionals) = try resolve(invocation)
    let socket = try socketPath(of: invocation)
    let arguments = try command.arguments(invocation, positionals)
    let token = try command.needsToken ? readToken(invocation) : nil
    let request = WireRequest(token: token, operation: command.operation, arguments: arguments)
    if command.words == ["events"] {
      return try streamEvents(
        request, socket: socket, follow: invocation.flags.contains("follow"))
    }
    if command.words == ["wait"], invocation.flags.contains("until-mail") {
      return waitUntilMail(
        request, socket: socket, asJSON: invocation.flags.contains("json"), report: report)
    }
    if invocation.flags.contains("all"), let paging = Paging.of(command) {
      return try followAll(
        request, socket: socket, asJSON: invocation.flags.contains("json"), command: command,
        paging: paging)
    }
    if command.words == ["presence", "report"] {
      return try reportPresence(request, command: command, invocation: invocation, socket: socket)
    }
    let reservation = try reserveTokenFile(for: command, invocation)
    defer { reservation?.discard() }
    let status = try perform(
      request, command: command, asJSON: invocation.flags.contains("json"), socket: socket,
      reservation: reservation)
    if command.words == ["principal", "disable"], status == CommandExitStatus.success.rawValue {
      forgetDisabledAgents(
        home: nil, tokenFile: invocation.single("token-file"), token: request.token,
        ofSocket: socket)
    }
    return status
  }

  private static let autostartControls: [[String]] = [
    ["autostart", "stop"], ["autostart", "resume"], ["autostart", "status"], ["autostart", "log"],
    ["autostart", "enable"], ["autostart", "disable"], ["autostart", "state"],
  ]

  // MARK: - Help

  /// Prints the help asked for by `--help`, `-h` or `help [words]`. It reads nothing and connects
  /// to nothing, so it works on a machine where commline is not installed.
  private func answerHelp(_ invocation: Invocation) throws {
    let words =
      invocation.words.first == "help" ? Array(invocation.words.dropFirst()) : invocation.words
    if invocation.flags.contains("json") {
      guard let document = HelpDocument.value(for: words) else {
        throw UsageError(
          "no command or group of commands named \"\(words.joined(separator: " "))\"")
      }
      do {
        standardOutput(try Renderer.json(document, encode: encode))
      } catch {
        throw CommandFailure(.commlineFailed, "cannot encode the answer: \(error)")
      }
      return
    }
    guard let lines = HelpText.lines(for: words) else {
      throw UsageError("no command or group of commands named \"\(words.joined(separator: " "))\"")
    }
    lines.forEach(standardOutput)
  }

  // MARK: - Host commands

  /// `install`, `uninstall`, `owner recover`, `agent add` and `family migrate` work on the host.
  /// Returns nil for every other command.
  private func runHostCommand(_ invocation: Invocation) throws -> Int32? {
    if invocation.words == ["agent", "check"] { return try runAgentCheck(invocation) }
    let lines: () throws -> [String]
    switch invocation.words {
    case ["install"]:
      try check(invocation, positionals: [])
      let asJSON = invocation.flags.contains("json")
      let mailOnly = invocation.flags.contains("mail-only")
      lines = {
        try host.install(home: invocation.single("home"), mailOnly: mailOnly, asJSON: asJSON)
      }
    case ["uninstall"]:
      try check(invocation, positionals: [])
      let asJSON = invocation.flags.contains("json")
      lines = {
        try host.uninstall(
          home: invocation.single("home"), deleteData: invocation.flags.contains("delete-data"),
          asJSON: asJSON)
      }
    case ["mail-wake", "enable"], ["mail-wake", "disable"]:
      try check(invocation, positionals: [])
      let enable = invocation.words == ["mail-wake", "enable"]
      lines = { try host.mailWake(enable: enable, home: invocation.single("home")) }
    case ["setup", "discover"]:
      try check(invocation, positionals: [])
      let asJSON = invocation.flags.contains("json")
      lines = {
        try host.discover(
          home: invocation.single("home"), projects: invocation.all("projects"),
          mailboxes: invocation.all("mailbox"), asJSON: asJSON)
      }
    case ["setup", "plan"]:
      try check(invocation, positionals: [])
      let answers = try CommandCatalog.required(invocation, "answers")
      let out = try CommandCatalog.required(invocation, "out")
      let asJSON = invocation.flags.contains("json")
      lines = {
        try host.plan(
          home: invocation.single("home"), answersFile: answers, planFile: out,
          ownerToken: { path in
            try tokenReader.read(tokenFile: invocation.single("token-file") ?? path)
          }, asJSON: asJSON)
      }
    case ["setup", "apply"]:
      try check(invocation, positionals: [])
      let plan = try CommandCatalog.required(invocation, "plan")
      let asJSON = invocation.flags.contains("json")
      lines = {
        try host.apply(
          home: invocation.single("home"), planFile: plan,
          ownerToken: { path in
            try tokenReader.read(tokenFile: invocation.single("token-file") ?? path)
          }, asJSON: asJSON)
      }
    case ["setup", "link"]:
      try check(invocation, positionals: [])
      let plan = try CommandCatalog.required(invocation, "plan")
      let printOnly = invocation.flags.contains("print")
      let asJSON = invocation.flags.contains("json")
      lines = {
        try host.link(
          home: invocation.single("home"), planFile: plan, printOnly: printOnly, asJSON: asJSON)
      }
    case ["setup", "undo"]:
      return try runUndo(invocation)
    case ["setup", "doctor"]:
      return try runDoctor(invocation)
    case ["owner", "recover"]:
      try check(invocation, positionals: [])
      let asJSON = invocation.flags.contains("json")
      lines = { try host.recoverOwner(home: invocation.single("home"), asJSON: asJSON) }
    case ["agent", "add"]:
      let (store, request) = try agentRequest(invocation)
      let ownerToken = try readToken(invocation)
      let asJSON = invocation.flags.contains("json")
      lines = {
        try host.addAgent(
          storeFolder: store, home: invocation.single("home"), ownerToken: ownerToken,
          request: request, asJSON: asJSON)
      }
    case ["family", "migrate"]:
      try check(invocation, positionals: [])
      let store = try CommandCatalog.required(invocation, "store")
      let plan = try CommandCatalog.required(invocation, "plan")
      let dryRun = invocation.flags.contains("dry-run")
      let asJSON = invocation.flags.contains("json")
      guard !(dryRun && asJSON) else {
        throw UsageError("--dry-run prints a list of what would be created; it takes no --json")
      }
      let ownerToken = try readToken(invocation)
      lines = {
        try host.migrateFamily(
          storeFolder: store, home: invocation.single("home"), ownerToken: ownerToken,
          planFile: plan, dryRun: dryRun, asJSON: asJSON)
      }
    default:
      return nil
    }
    do {
      try lines().forEach(standardOutput)
    } catch let error as FamilyPlanError {
      throw CommandFailure(
        .planRefused, "family migrate: \(error)",
        text: [
          "commline: family migrate: \(error)",
          "commline: see \(Self.helpPointer(for: invocation.words))",
        ])
    } catch let error as AnswersRefusal {
      throw SetupFailure.answers(error, file: invocation.single("answers") ?? "")
    } catch let error as PlanRefused {
      throw SetupFailure.checks(error)
    } catch let error as PlanInvalid {
      throw SetupFailure.plan(
        error, file: invocation.single("plan") ?? "", command: invocation.words)
    } catch let error as ApplyRefused {
      throw SetupFailure.refused(
        error, file: invocation.single("plan") ?? "", command: invocation.words)
    } catch let error as ApplyIncomplete {
      throw SetupFailure.incomplete(
        error, file: invocation.single("plan") ?? "", command: invocation.words)
    } catch let error as TokenInputError {
      throw error
    } catch {
      throw HostFailure.command(invocation.words, error, home: invocation.single("home"))
    }
    return CommandExitStatus.success.rawValue
  }

  /// `setup doctor` ends with 18 when it found a problem. The report is the output of either end.
  private func runDoctor(_ invocation: Invocation) throws -> Int32 {
    try check(invocation, positionals: [])
    let output: DoctorOutput
    do {
      output = try host.doctor(
        home: invocation.single("home"), roundTrip: invocation.flags.contains("round-trip"),
        ownerToken: { path in
          try tokenReader.read(tokenFile: invocation.single("token-file") ?? path)
        }, asJSON: invocation.flags.contains("json"),
        also: {
          let home = invocation.single("home")
          return WakeSwitch(
            runner: self, host: host.waking(home: home),
            tokenFile: invocation.single("token-file")
          ).doctorChecks()
        })
    } catch let error as ApplyRefused {
      throw SetupFailure.refused(error, file: "doctor", command: invocation.words)
    } catch {
      throw HostFailure.command(invocation.words, error, home: invocation.single("home"))
    }
    output.lines.forEach(standardOutput)
    return output.problems
      ? CommandExitStatus.problemsFound.rawValue : CommandExitStatus.success.rawValue
  }

  /// `setup undo` ends with 17 when something was kept. The report is the output of either ending.
  private func runUndo(_ invocation: Invocation) throws -> Int32 {
    try check(invocation, positionals: [])
    let plan = invocation.single("plan")
    let file = plan ?? invocation.single("journal") ?? ""
    let output: UndoOutput
    do {
      output = try host.undo(
        home: invocation.single("home"), planFile: plan,
        journalFile: invocation.single("journal"), dryRun: invocation.flags.contains("dry-run"),
        ownerToken: { path in
          try tokenReader.read(tokenFile: invocation.single("token-file") ?? path)
        }, asJSON: invocation.flags.contains("json"))
    } catch let error as PlanInvalid {
      throw SetupFailure.plan(error, file: file, command: invocation.words)
    } catch let error as ApplyRefused {
      throw SetupFailure.refused(error, file: file, command: invocation.words)
    } catch let error as ApplyIncomplete {
      throw SetupFailure.incomplete(error, file: file, command: invocation.words)
    } catch {
      throw HostFailure.command(invocation.words, error, home: invocation.single("home"))
    }
    output.lines.forEach(standardOutput)
    if !invocation.flags.contains("dry-run") {
      forgetDisabledAgents(
        home: invocation.single("home"), tokenFile: invocation.single("token-file"))
    }
    return output.kept
      ? CommandExitStatus.undoKept.rawValue : CommandExitStatus.success.rawValue
  }

  /// `agent check` ends with 12 when a file is not the same. The report is the output of either
  /// ending, so a script reads one place and the exit status says which.
  private func runAgentCheck(_ invocation: Invocation) throws -> Int32 {
    try check(invocation, positionals: [])
    let store = try CommandCatalog.required(invocation, "store")
    var client: AgentClient?
    if let name = invocation.single("client") {
      guard let known = AgentClient(rawValue: name) else {
        throw UsageError("--client must be claude-code")
      }
      client = known
    }
    let agentToken = try readToken(invocation)
    let output: AgentCheckOutput
    do {
      output = try host.checkAgent(
        storeFolder: store, home: invocation.single("home"), agentToken: agentToken,
        client: client, asJSON: invocation.flags.contains("json"))
    } catch {
      throw HostFailure.command(invocation.words, error, home: invocation.single("home"))
    }
    output.lines.forEach(standardOutput)
    return output.allSame
      ? CommandExitStatus.success.rawValue : CommandExitStatus.filesDiffer.rawValue
  }

  private func agentRequest(_ invocation: Invocation) throws -> (store: String, AgentRequest) {
    try check(invocation, positionals: [])
    let store = try CommandCatalog.required(invocation, "store")
    let role = invocation.single("role")
    var client: AgentClient?
    if let name = invocation.single("client") {
      guard let known = AgentClient(rawValue: name) else {
        throw UsageError("--client must be claude-code")
      }
      client = known
    }
    let family = try CommandCatalog.required(invocation, "family")
    let name = try CommandCatalog.required(invocation, "name")
    for (option, value) in [("family", family), ("name", name), ("role", role ?? "")] {
      if let refusal = AgentRequest.refusal(of: value) {
        throw UsageError("--\(option) \(refusal)")
      }
    }
    return (store, AgentRequest(family: family, role: role, name: name, client: client))
  }

  // MARK: - Steps

  /// Refuses what a service command would refuse about its own line, and does nothing else: no
  /// token is read and nothing is connected to.
  func validate(_ invocation: Invocation) throws {
    try invocation.requireValidOptions()
    let (command, positionals) = try resolve(invocation)
    _ = try command.arguments(invocation, positionals)
  }

  private func resolve(_ invocation: Invocation) throws -> (Command, [String]) {
    guard let (command, positionals) = CommandCatalog.find(in: invocation.words) else {
      throw UsageError(
        invocation.words.isEmpty
          ? "no command given" : "unknown command \(invocation.words.joined(separator: " "))")
    }
    try check(invocation, positionals: positionals)
    return (command, positionals)
  }

  /// The declared shape of the command: its positionals, its options, the ones it requires and the
  /// groups of which exactly one is needed.
  private func check(_ invocation: Invocation, positionals: [String]) throws {
    guard let (spec, _) = CommandSpecs.find(in: invocation.words) else { return }
    guard positionals.count == spec.positionals.count else {
      throw UsageError("usage: \(spec.usageLine)")
    }
    let accepted = spec.acceptedOptions
    if let stray = invocation.optionNames.subtracting(accepted.map(\.name)).sorted().first {
      throw UsageError("--\(stray) does not apply to \(spec.name); usage: \(spec.usageLine)")
    }
    for option in accepted where option.required && !invocation.has(option.name) {
      throw UsageError(
        "--\(option.name) <\(option.placeholder ?? "")> is required: \(option.summary)")
    }
    for group in spec.exactlyOneOf where group.filter(invocation.has).count != 1 {
      throw UsageError("give exactly one of " + group.map { "--\($0)" }.joined(separator: ", "))
    }
  }

  /// What to run for more help: the command's own help, or the whole tree when no command is named.
  static func helpPointer(for words: [String]) -> String {
    guard let (spec, _) = CommandSpecs.find(in: words) else { return "commline --help" }
    return "commline \(spec.name) --help"
  }

  private func socketPath(of invocation: Invocation) throws -> String {
    switch (invocation.single("store"), invocation.single("socket")) {
    case (let folder?, nil):
      return (folder as NSString).appendingPathComponent(ServiceFiles.socketName)
    case (nil, let path?): return path
    default: throw UsageError("give exactly one of --store <folder> and --socket <path>")
    }
  }

  private func readToken(_ invocation: Invocation) throws -> String {
    try tokenReader.read(tokenFile: invocation.single("token-file"))
  }

  /// The commands that issue a credential never print it: the token goes to a file the caller
  /// names, which is created first so that a bad path stops the command before anything changes.
  private func reserveTokenFile(for command: Command, _ invocation: Invocation) throws
    -> (any ReservedTokenFile)?
  {
    guard command.presentation == .token else { return nil }
    let path = try CommandCatalog.required(invocation, "token-out")
    return try environment.reserveTokenFile(path)
  }

  /// Sends one request and returns its result; a refusal or a broken answer is a failure.
  func exchange(_ request: WireRequest, socket: String, deadline: Date? = nil) throws -> WireValue {
    let response: WireResponse
    do {
      let connection = connect(socket)
      response =
        try deadline.map { try connection.exchange(request, deadline: $0) }
        ?? connection.exchange(request)
    } catch ServiceConnectionError.unreachable(let reason) {
      throw CommandFailure(.serviceUnreachable, "the service is not reachable: \(reason)")
    } catch ServiceConnectionError.invalidResponse {
      throw CommandFailure(
        .invalidResponse, "the service answered with something that is not a response")
    } catch ServiceConnectionError.pathTooLong(let path) {
      throw CommandFailure(
        .socketPathTooLong, "the socket path is too long: \(path)",
        text: ["commline: \(ServiceConnectionError.pathTooLong(path))"])
    } catch {
      throw CommandFailure(.commlineFailed, "\(error)")
    }
    if let failure = response.failure { throw CommandFailure(failure) }
    let result = response.result ?? .object([:])
    return result
  }

  /// The commands that follow a cursor with `--all`: the key of their list and how their messages
  /// name them.
  private struct Paging {
    let listKey: String
    /// "an inbox" or "a setting audit"
    let article: String
    let noun: String
    /// "an inbox entry" or "a setting audit record"
    let item: String

    static func of(_ command: Command) -> Paging? {
      switch command.words {
      case ["inbox"]:
        return Paging(
          listKey: "entries", article: "an inbox", noun: "inbox", item: "an inbox entry")
      case ["setting", "audit"]:
        return Paging(
          listKey: "records", article: "a setting audit", noun: "setting audit",
          item: "a setting audit record")
      default: return nil
      }
    }
  }

  /// `--all`: asks page after page and prints once, when every page has come. A failure on a later
  /// page therefore prints nothing, and a service whose cursor does not move cannot keep the
  /// command running.
  private func followAll(
    _ request: WireRequest, socket: String, asJSON: Bool, command: Command, paging: Paging
  ) throws -> Int32 {
    var collected: [WireValue] = []
    var version = WireValue.integer(1)
    var cursor: Int64?
    while true {
      var arguments = request.arguments
      if let cursor { arguments["after"] = .integer(cursor) }
      let page = try exchange(
        WireRequest(token: request.token, operation: request.operation, arguments: arguments),
        socket: socket)
      guard case .object(let fields) = page, case .array(let items)? = fields[paging.listKey]
      else {
        throw CommandFailure(
          .invalidResponse, "the service answered \(paging.article) without \(paging.listKey)")
      }
      if items.contains(where: { if case .object = $0 { return false } else { return true } }) {
        throw CommandFailure(
          .invalidResponse, "the service listed \(paging.item) that is not an object")
      }
      if command.presentation == .settingAudit, let problem = Renderer.settingAuditProblem(page) {
        throw CommandFailure(
          .invalidResponse,
          "the service answered a setting audit document that is not understood: \(problem)")
      }
      collected += items
      if let answered = fields["version"] { version = answered }
      if items.isEmpty, case .integer? = fields["next"] {
        throw CommandFailure(
          .invalidResponse, "the service sent an empty \(paging.noun) page with a cursor")
      }
      let next: Int64
      switch fields["next"] {
      case nil, .null?: return try finishAll(collected, version, asJSON, command, paging)
      case .integer(let value)?: next = value
      default: throw CommandFailure(.invalidResponse, "the \(paging.noun) cursor is not an integer")
      }
      if let cursor, next <= cursor {
        throw CommandFailure(
          .invalidResponse, "the service did not advance the \(paging.noun) cursor")
      }
      cursor = next
    }
  }

  private func finishAll(
    _ collected: [WireValue], _ version: WireValue, _ asJSON: Bool, _ command: Command,
    _ paging: Paging
  ) throws -> Int32 {
    let result = WireValue.object([
      "version": version, paging.listKey: .array(collected), "next": .null,
    ])
    if asJSON {
      do {
        standardOutput(try Renderer.json(result, encode: encode))
      } catch {
        throw CommandFailure(.commlineFailed, "cannot encode the answer: \(error)")
      }
    } else {
      Renderer.text(result, as: command.presentation).forEach(standardOutput)
    }
    return CommandExitStatus.success.rawValue
  }

  func perform(
    _ request: WireRequest, command: Command, asJSON: Bool, socket: String,
    reservation: (any ReservedTokenFile)?
  ) throws -> Int32 {
    let result = try exchange(request, socket: socket)
    let checked: (name: String, problem: String?)?
    switch command.presentation {
    case .caller: checked = ("whoami", Renderer.callerProblem(result))
    case .settingList: checked = ("setting list", Renderer.settingListProblem(result))
    case .settingAudit: checked = ("setting audit", Renderer.settingAuditProblem(result))
    default: checked = nil
    }
    if let checked, let problem = checked.problem {
      throw CommandFailure(
        .invalidResponse,
        "the service answered a \(checked.name) document that is not understood: \(problem)")
    }
    if let refusal = Self.unhonouredMailID(request: request, result: result) {
      throw CommandFailure(.mailIDNotHonoured, refusal)
    }
    if let reservation {
      return try store(
        result, in: reservation, asJSON: asJSON,
        isOwnerCredential: command.operation == "owner.credential")
    }
    if asJSON {
      do {
        standardOutput(
          try Renderer.json(
            Renderer.jsonBody(result, as: command.presentation), encode: encode))
      } catch {
        throw CommandFailure(.commlineFailed, "cannot encode the answer: \(error)")
      }
    } else {
      Renderer.text(result, as: command.presentation).forEach(standardOutput)
    }
    if command.presentation == .outcome, case .object(let fields) = result,
      fields["outcome"] == .string("timeout")
    {
      return CommandExitStatus.timedOut.rawValue
    }
    return CommandExitStatus.success.rawValue
  }

  /// A service older than this command ignores `mail_id` and stores the message under its own id
  /// alone. The caller asked for a name it can later quote, so the answer must carry it back.
  private static func unhonouredMailID(request: WireRequest, result: WireValue) -> String? {
    guard request.operation == "send", case .string(let asked)? = request.arguments["mail_id"]
    else { return nil }
    var stored = "unknown"
    if case .object(let fields) = result {
      if case .string(let answered)? = fields["mail_id"], answered == asked.lowercased() {
        return nil
      }
      if case .string(let id)? = fields["id"] { stored = id }
    }
    return "the message was stored under id \(Renderer.escaped(stored)) without the "
      + "Mail-Id \(Renderer.escaped(asked)): the service is older than this commline and does "
      + "not know Mail-Ids; the message was not sent again"
  }

  private func store(
    _ result: WireValue, in reservation: any ReservedTokenFile, asJSON: Bool,
    isOwnerCredential: Bool
  ) throws -> Int32 {
    guard case .object(let fields) = result, case .string(let token)? = fields["token"],
      !token.isEmpty
    else {
      throw CommandFailure(.invalidResponse, "the service answered without a token")
    }
    do {
      try reservation.commit(token: token)
    } catch {
      throw CommandFailure(
        .tokenNotSaved,
        "the credential was issued but the token could not be saved: \(error); "
          + (isOwnerCredential
            ? "run commline owner recover to get a new owner token" : "issue a new one"))
    }
    if asJSON {
      do {
        let answer = WireValue.object(["token_file": .string(reservation.path)])
        standardOutput(try Renderer.json(answer, encode: encode))
      } catch {
        throw CommandFailure(
          .commlineFailed,
          "cannot encode the answer: \(error); the token is in \(reservation.path)")
      }
    } else {
      standardOutput("token file: \(reservation.path)")
    }
    return CommandExitStatus.success.rawValue
  }

  func describe(_ error: TokenInputError) -> String {
    switch error {
    case .unreadable(let path, let reason): return "cannot read the token file \(path): \(reason)"
    case .notRegularFile(let path): return "the token file \(path) is not a regular file"
    case .notOwnedByUser(let path): return "the token file \(path) belongs to another user"
    case .insecureMode(let path, let mode):
      return
        "the token file \(path) has mode \(String(mode, radix: 8)); it must allow only its owner (0600)"
    case .empty: return "the token is empty"
    case .notSupplied: return "no token: give --token-file <path> or send it on standard input"
    }
  }
}
