import CommunicationLineDomain
import CommunicationLineInstall
import CommunicationLineWire
import Foundation

/// Runs one `commline` command line against a service and returns the exit status.
///
/// Standard output carries the result only; every diagnostic goes to standard error.
public struct CommandRunner {
  private let connect: (String) -> any ServiceConnection
  private let tokenReader: TokenReader
  private let standardOutput: (String) -> Void
  private let standardError: (String) -> Void
  private let encode: (WireValue) throws -> Data
  private let host: any HostCommands
  private let environment: RunnerEnvironment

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
    let invocation = Invocation(arguments: arguments)
    do {
      if invocation.tokenGiven { try invocation.requireValidOptions() }
      if invocation.helpRequested || invocation.words.first == "help" {
        try answerHelp(invocation)
        return CommandExitStatus.success.rawValue
      }
      try invocation.requireValidOptions()
      if let status = try runHostCommand(invocation) { return status }
      let (command, positionals) = try resolve(invocation)
      let socket = try socketPath(of: invocation)
      let arguments = try command.arguments(invocation, positionals)
      let token = try command.needsToken ? readToken(invocation) : nil
      let request = WireRequest(token: token, operation: command.operation, arguments: arguments)
      if command.words == ["wait"], invocation.flags.contains("until-mail") {
        return waitUntilMail(request, socket: socket)
      }
      let reservation = try reserveTokenFile(for: command, invocation)
      defer { reservation?.discard() }
      return perform(
        request, command: command, asJSON: invocation.flags.contains("json"), socket: socket,
        reservation: reservation)
    } catch let error as UsageError {
      standardError("commline: \(error.message)")
      standardError("commline: see \(Self.helpPointer(for: invocation.words))")
      return CommandExitStatus.usage.rawValue
    } catch let error as TokenInputError {
      standardError("commline: \(describe(error))")
      return CommandExitStatus.tokenInput.rawValue
    } catch TokenReservation.Failure.cannotCreate(let path, let reason) {
      standardError("commline: cannot create the token file \(path): \(reason)")
      return CommandExitStatus.failure.rawValue
    } catch {
      standardError("commline: \(error)")
      return CommandExitStatus.failure.rawValue
    }
  }

  // MARK: - Help

  /// Prints the help asked for by `--help`, `-h` or `help [words]`. It reads nothing and connects
  /// to nothing, so it works on a machine where commline is not installed.
  private func answerHelp(_ invocation: Invocation) throws {
    let words =
      invocation.words.first == "help" ? Array(invocation.words.dropFirst()) : invocation.words
    guard let lines = HelpText.lines(for: words) else {
      throw UsageError("no command or group of commands named \"\(words.joined(separator: " "))\"")
    }
    lines.forEach(standardOutput)
  }

  // MARK: - Host commands

  /// `install`, `uninstall`, `owner recover`, `agent add` and `family migrate` work on the host.
  /// Returns nil for every other command.
  private func runHostCommand(_ invocation: Invocation) throws -> Int32? {
    let lines: () throws -> [String]
    switch invocation.words {
    case ["install"]:
      try check(invocation, positionals: [])
      lines = { try host.install(home: invocation.single("home")) }
    case ["uninstall"]:
      try check(invocation, positionals: [])
      lines = {
        try host.uninstall(
          home: invocation.single("home"), deleteData: invocation.flags.contains("delete-data"))
      }
    case ["owner", "recover"]:
      try check(invocation, positionals: [])
      lines = { try host.recoverOwner(home: invocation.single("home")) }
    case ["agent", "add"]:
      let (store, request) = try agentRequest(invocation)
      let ownerToken = try readToken(invocation)
      lines = {
        try host.addAgent(
          storeFolder: store, home: invocation.single("home"), ownerToken: ownerToken,
          request: request)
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
      standardError("commline: family migrate: \(error)")
      standardError("commline: see \(Self.helpPointer(for: invocation.words))")
      return CommandExitStatus.usage.rawValue
    } catch {
      standardError("commline: \(invocation.words.joined(separator: " ")) failed: \(error)")
      return CommandExitStatus.failure.rawValue
    }
    return CommandExitStatus.success.rawValue
  }

  private func agentRequest(_ invocation: Invocation) throws -> (store: String, AgentRequest) {
    try check(invocation, positionals: [])
    let store = try CommandCatalog.required(invocation, "store")
    let role = try CommandCatalog.required(invocation, "role")
    guard role == "head" || role == "agent" else {
      throw UsageError("--role must be head or agent")
    }
    var client: AgentClient?
    if let name = invocation.single("client") {
      guard let known = AgentClient(rawValue: name) else {
        throw UsageError("--client must be claude-code")
      }
      client = known
    }
    let family = try CommandCatalog.required(invocation, "family")
    let name = try CommandCatalog.required(invocation, "name")
    for (option, value) in [("family", family), ("name", name)]
    where !AgentRequest.isAcceptedText(value) {
      throw UsageError("--\(option) must not contain control characters or backticks")
    }
    return (store, AgentRequest(family: family, role: role, name: name, client: client))
  }

  // MARK: - Waiter

  /// How long the waiter pauses before it tries the service again.
  private static let reconnectPause: TimeInterval = 1

  /// Repeats `wait` until mail is waiting. A timeout only starts the next cycle; a service that is
  /// restarting is tried again; a refusal ends the wait, and so does a store folder that is gone.
  private func waitUntilMail(_ request: WireRequest, socket: String) -> Int32 {
    let folder = (socket as NSString).deletingLastPathComponent
    while true {
      do {
        let started = environment.now()
        let response = try connect(socket).exchange(request)
        if let failure = response.failure {
          standardError("commline: \(failure.code.rawValue): \(failure.message)")
          return CommandExitStatus(failureClass: failure.code.errorClass).rawValue
        }
        if case .object(let fields)? = response.result, fields["outcome"] == .string("mail") {
          standardOutput("mail")
          return CommandExitStatus.success.rawValue
        }
        if case .object(let fields)? = response.result, fields["outcome"] == .string("timeout") {
          // A wait that returns at once (`messaging.wait` set to 0) must not become a busy loop.
          if environment.now().timeIntervalSince(started) < Self.reconnectPause {
            environment.pause(Self.reconnectPause)
          }
          continue
        }
        // An answer that is neither: do not spin on it.
        environment.pause(Self.reconnectPause)
      } catch ServiceConnectionError.unreachable(let reason) {
        guard environment.directoryExists(folder) else { return notInstalled(folder) }
        standardError("commline: the service is not reachable, trying again: \(reason)")
        environment.pause(Self.reconnectPause)
      } catch ServiceConnectionError.invalidResponse {
        guard environment.directoryExists(folder) else { return notInstalled(folder) }
        environment.pause(Self.reconnectPause)
      } catch ServiceConnectionError.pathTooLong(let path) {
        standardError(
          "commline: the socket path is too long and waiting longer will not help: \(path)")
        return CommandExitStatus.failure.rawValue
      } catch {
        standardError("commline: \(error)")
        return CommandExitStatus.failure.rawValue
      }
    }
  }

  private func notInstalled(_ folder: String) -> Int32 {
    standardError("commline: not installed here: the store folder \(folder) does not exist")
    return CommandExitStatus.notInstalled.rawValue
  }

  // MARK: - Steps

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

  private func perform(
    _ request: WireRequest, command: Command, asJSON: Bool, socket: String,
    reservation: (any ReservedTokenFile)?
  ) -> Int32 {
    let response: WireResponse
    do {
      response = try connect(socket).exchange(request)
    } catch ServiceConnectionError.unreachable(let reason) {
      standardError(
        asJSON
          ? Renderer.unreachableJSON(reason: reason, encode: encode)
          : "commline: the service is not reachable: \(reason)")
      return CommandExitStatus.unreachable.rawValue
    } catch ServiceConnectionError.invalidResponse {
      standardError("commline: the service answered with something that is not a response")
      return CommandExitStatus.protocolError.rawValue
    } catch {
      standardError("commline: \(error)")
      return CommandExitStatus.failure.rawValue
    }
    if let failure = response.failure {
      standardError(
        asJSON
          ? Renderer.failureJSON(failure, encode: encode)
          : "commline: \(failure.code.rawValue): \(failure.message)"
      )
      return CommandExitStatus(failureClass: failure.code.errorClass).rawValue
    }
    let result = response.result ?? .object([:])
    if let refusal = Self.unhonouredMailID(request: request, result: result) {
      standardError(refusal)
      return CommandExitStatus.protocolError.rawValue
    }
    if let reservation {
      return store(
        result, in: reservation, asJSON: asJSON,
        isOwnerCredential: command.operation == "owner.credential")
    }
    if asJSON {
      do {
        standardOutput(
          try Renderer.json(
            Renderer.jsonBody(result, as: command.presentation), encode: encode))
      } catch {
        standardError("commline: cannot encode the answer: \(error)")
        return CommandExitStatus.failure.rawValue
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
    return "commline: the message was stored under id \(Renderer.escaped(stored)) without the "
      + "Mail-Id \(Renderer.escaped(asked)): the service is older than this commline and does "
      + "not know Mail-Ids; the message was not sent again"
  }

  private func store(
    _ result: WireValue, in reservation: any ReservedTokenFile, asJSON: Bool,
    isOwnerCredential: Bool
  )
    -> Int32
  {
    guard case .object(let fields) = result, case .string(let token)? = fields["token"],
      !token.isEmpty
    else {
      standardError("commline: the service answered without a token")
      return CommandExitStatus.protocolError.rawValue
    }
    do {
      try reservation.commit(token: token)
    } catch {
      standardError(
        "commline: the credential was issued but the token could not be saved: \(error); "
          + (isOwnerCredential
            ? "run commline owner recover to get a new owner token" : "issue a new one"))
      return CommandExitStatus.failure.rawValue
    }
    if asJSON {
      do {
        let answer = WireValue.object(["token_file": .string(reservation.path)])
        standardOutput(try Renderer.json(answer, encode: encode))
      } catch {
        standardError(
          "commline: cannot encode the answer: \(error); the token is in \(reservation.path)")
        return CommandExitStatus.failure.rawValue
      }
    } else {
      standardOutput("token file: \(reservation.path)")
    }
    return CommandExitStatus.success.rawValue
  }

  private func describe(_ error: TokenInputError) -> String {
    switch error {
    case .unreadable(let path): return "cannot read the token file \(path)"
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
