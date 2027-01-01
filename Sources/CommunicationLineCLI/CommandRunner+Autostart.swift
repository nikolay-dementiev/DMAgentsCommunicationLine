import CommunicationLineWire
import Foundation

/// The person's stop and the view of what was started. They work on the store folder itself, so
/// that stopping needs neither the service nor a token.
extension CommandRunner {
  private static let patience: TimeInterval = 10
  private static let notABill = "covers the starts that clean-up still keeps, about 8 days"

  private struct AutostartStore {
    let folder: String
    let stop: StopFile
    var socket: String {
      (folder as NSString).appendingPathComponent(ServiceFiles.socketName)
    }
  }

  private struct ListedStart {
    let id: Int64
    let agent: String
    let warm: Bool
    let letters: Int64
    let cents: Int64
    let left: Int64
    let reservedAt: Int64
  }

  func runAutostart(_ invocation: Invocation) throws -> Int32 {
    if ["enable", "disable"].contains(invocation.words.last) {
      return try runWakeSwitch(invocation)
    }
    let folder =
      invocation.single("store") ?? host.installedStore(home: invocation.single("home"))
    let store = AutostartStore(
      folder: folder,
      stop: StopFile(storeFolder: URL(fileURLWithPath: folder, isDirectory: true)))
    // A stop written anywhere else would be reported as done while the real store goes on.
    let database = (folder as NSString).appendingPathComponent(ServiceFiles.databaseName)
    guard environment.fileExists(database) else {
      throw CommandFailure(.commlineFailed, "there is no store at \(folder), or it cannot be read")
    }
    switch invocation.words.last {
    case "stop": try stopStarts(store, invocation)
    case "resume": try resumeStarts(store, invocation)
    case "status": try showStartStatus(store, invocation)
    case "state": try showWakeState(store: folder, json: invocation.flags.contains("json"))
    default: try showStartLog(store, invocation)
    }
    return CommandExitStatus.success.rawValue
  }

  private func stopStarts(_ store: AutostartStore, _ invocation: Invocation) throws {
    // The file comes first: nothing that can fail afterwards may undo or delay the stop.
    try change { try store.stop.set() }
    standardOutput(
      "stopped: no agent is started until \"commline autostart resume\"")
    standardOutput("a turn that has already begun goes on in its session")
    do {
      let open = try listedStarts(store, invocation, arguments: ["open": .bool(true)])
      standardOutput("open starts: \(open.count)")
      if open.isEmpty { return }
      let names = agentNames(store, invocation)
      for start in open {
        standardOutput(
          Renderer.escaped(
            "  start \(start.id) of \(named(start.agent, names)), "
              + "reserved \(localTime(start.reservedAt))"))
      }
    } catch {
      standardOutput("open starts: not known, \(reason(of: error))")
    }
  }

  private func resumeStarts(_ store: AutostartStore, _ invocation: Invocation) throws {
    let request = WireRequest(token: try ownerToken(store, invocation), operation: "whoami")
    guard case .object(let fields) = try ask(request, store),
      fields["kind"] == .string("owner")
    else {
      throw CommandFailure(wire: .ownerRequired, "the owner token is required")
    }
    try change { try store.stop.clear() }
    standardOutput("resumed: agents may be started again")
  }

  private func showStartStatus(_ store: AutostartStore, _ invocation: Invocation) throws {
    let stopped = store.stop.isPresent()
    let since = store.stop.since().map { Int64($0.timeIntervalSince1970 * 1000) }
    var open: Int?
    var unknown = ""
    do {
      open = try listedStarts(store, invocation, arguments: ["open": .bool(true)]).count
    } catch {
      // The stop is a file: no answer of the service may hide it.
      unknown = reason(of: error)
    }
    let waking = try wakeRows(store: store.folder)
    if invocation.flags.contains("json") {
      // The document has no place for a reason.
      if open == nil { standardError("open starts: not known, \(unknown)") }
      try printDocument([
        "stopped": .bool(stopped), "stopped_since_ms": since.map { .integer($0) } ?? .null,
        "open_starts": open.map { .integer(Int64($0)) } ?? .null,
        "agents": .array(
          waking.map { row in
            .object([
              "agent": .string(row.agent), "state": .string(row.state),
              "reason": row.reason.map { .string($0) } ?? .null, "todo": .string(row.todo),
            ])
          }),
      ])
      return
    }
    standardOutput(
      stopped ? "stopped: since \(since.map(localTime) ?? "a time not known")" : "stopped: no")
    standardOutput("open starts: " + (open.map(String.init) ?? "not known, \(unknown)"))
    let names = waking.isEmpty ? [:] : agentNames(store, invocation)
    for row in waking {
      // The tabs separate the fields, so only what came from outside is escaped.
      standardOutput(
        "\(Renderer.escaped(named(row.agent, names)))\t\(row.state)\t"
          + "\(Renderer.escaped(row.reason ?? "-"))\t\(row.todo)")
    }
  }

  private func showStartLog(_ store: AutostartStore, _ invocation: Invocation) throws {
    struct Total {
      var warm: Int64 = 0
      var cold: Int64 = 0
      var letters: Int64 = 0
      var left: Int64 = 0
      var cents: Int64 = 0
    }
    var totals: [String: Total] = [:]
    for start in try listedStarts(store, invocation, arguments: [:]) {
      var total = totals[start.agent, default: Total()]
      if start.warm { total.warm += 1 } else { total.cold += 1 }
      total.letters += start.letters
      total.left += start.left
      total.cents += start.cents
      totals[start.agent] = total
    }
    let agents = totals.sorted { $0.key < $1.key }
    if invocation.flags.contains("json") {
      let rows = agents.map { agent, total in
        WireValue.object([
          "agent": .string(agent), "starts": .integer(total.warm + total.cold),
          "warm": .integer(total.warm), "cold": .integer(total.cold),
          "letters": .integer(total.letters), "letters_left": .integer(total.left),
          "estimated_cents": .integer(total.cents),
        ])
      }
      try printDocument(["agents": .array(rows)])
      return
    }
    let names = agents.isEmpty ? [:] : agentNames(store, invocation)
    for (agent, total) in agents {
      // The tabs separate the fields, so only what the service named is escaped.
      standardOutput(
        "\(Renderer.escaped(named(agent, names)))\tstarts \(total.warm + total.cold)"
          + " (warm \(total.warm), cold \(total.cold))\tletters \(total.letters)"
          + "\tleft \(total.left)\testimated \(total.cents) cents reserved")
    }
    standardOutput(agents.isEmpty ? "no starts; this \(Self.notABill)" : "this \(Self.notABill)")
  }

  // MARK: - Steps

  /// With an end: a person waits, and a service that accepts and then says nothing must not keep
  /// these commands from saying what they know.
  private func ask(_ request: WireRequest, _ store: AutostartStore) throws -> WireValue {
    try exchange(request, socket: store.socket, deadline: Date().addingTimeInterval(Self.patience))
  }

  /// Every page of `start.list`.
  private func listedStarts(
    _ store: AutostartStore, _ invocation: Invocation, arguments: [String: WireValue]
  ) throws -> [ListedStart] {
    let token = try ownerToken(store, invocation)
    var starts: [ListedStart] = []
    var asked = arguments
    var after: Int64?
    while true {
      let request = WireRequest(token: token, operation: "start.list", arguments: asked)
      guard case .object(let page) = try ask(request, store),
        case .array(let rows)? = page["starts"]
      else { throw Self.unreadableList }
      for row in rows {
        guard let start = Self.listedStart(row) else { throw Self.unreadableList }
        starts.append(start)
      }
      guard case .integer(let next)? = page["next"] else { return starts }
      // A cursor that does not go down would keep the command running for ever.
      if let after, next >= after { throw Self.unreadableList }
      after = next
      asked["after"] = .integer(next)
    }
  }

  /// `family/name` of every agent by id, or nothing: the ids still say who is meant, so the command
  /// goes on and says why the names are missing.
  private func agentNames(_ store: AutostartStore, _ invocation: Invocation) -> [String: String] {
    do {
      let request = WireRequest(
        token: try ownerToken(store, invocation), operation: "principal.list")
      guard case .object(let fields) = try ask(request, store),
        case .array(let rows)? = fields["principals"]
      else { throw CommandFailure(.invalidResponse, "the list of agents cannot be read") }
      let named = rows.compactMap { row -> (String, String)? in
        guard case .object(let agent) = row, case .string(let id)? = agent["id"],
          case .string(let family)? = agent["family"], case .string(let name)? = agent["name"]
        else { return nil }
        return (id, "\(family)/\(name)")
      }
      return Dictionary(named, uniquingKeysWith: { first, _ in first })
    } catch {
      standardError("the names of the agents are not known, \(reason(of: error))")
      return [:]
    }
  }

  private func named(_ agent: String, _ names: [String: String]) -> String {
    names[agent].map { "\($0) (\(agent))" } ?? agent
  }

  private func localTime(_ milliseconds: Int64) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = environment.timeZone
    formatter.dateFormat = "yyyy-MM-dd HH:mm"
    return formatter.string(from: Date(timeIntervalSince1970: Double(milliseconds) / 1000))
  }

  private static var unreadableList: CommandFailure {
    CommandFailure(.invalidResponse, "the list of starts cannot be read")
  }

  private static func listedStart(_ row: WireValue) -> ListedStart? {
    guard case .object(let fields) = row, case .integer(let id)? = fields["start"],
      case .string(let agent)? = fields["agent"], case .string(let warmth)? = fields["warmth"],
      case .integer(let letters)? = fields["letters"],
      case .integer(let cents)? = fields["reserved_cents"],
      case .integer(let reservedAt)? = fields["reserved_at_ms"]
    else { return nil }
    var left: Int64 = 0
    if case .integer(let value)? = fields["left"] { left = value }
    // A start that was not posted costs nothing.
    let spent = fields["outcome"] == .string("not_posted") ? 0 : cents
    return ListedStart(
      id: id, agent: agent, warm: warmth == "warm", letters: letters, cents: spent, left: left,
      reservedAt: reservedAt)
  }

  /// The named token file, else the owner's in the store. Standard input is never read: a stop
  /// typed in a hurry must not wait for a line.
  private func ownerToken(_ store: AutostartStore, _ invocation: Invocation) throws -> String {
    let file =
      invocation.single("token-file")
      ?? (store.folder as NSString).appendingPathComponent("owner.token")
    return try tokenReader.read(tokenFile: file)
  }

  private func change(_ file: () throws -> Void) throws {
    do {
      try file()
    } catch let failure as StopFile.Failure {
      throw CommandFailure(.commlineFailed, failure.description)
    }
  }

  private func reason(of error: any Error) -> String {
    switch error {
    case let failure as CommandFailure: return failure.message
    case is TokenInputError: return "no owner token was read"
    default: return "\(error)"
    }
  }

  func printDocument(_ fields: [String: WireValue]) throws {
    var document = fields
    document["version"] = .integer(1)
    standardOutput(try Renderer.json(.object(document), encode: encode))
  }
}
