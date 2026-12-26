import CommunicationLineApplication
import CommunicationLineDomain
import CommunicationLineService
import CommunicationLineStart
import CommunicationLineWire
import Foundation
import SQLite3
import Testing

/// Seven days with a real store, real admission and real rules. Only the agents are invented.
/// `COMMLINE_WEEK_SEED` runs another week by hand.
struct SimulatedWeekTests {
  private static var seed: UInt64 {
    ProcessInfo.processInfo.environment["COMMLINE_WEEK_SEED"].flatMap { UInt64($0) } ?? 1
  }

  @Test func test_aWeek_withTheDefaultLimits() throws {
    try check(limits: [:], label: "default limits")
  }

  @Test func test_aWeek_withLimitsOfAThousand() throws {
    let keys = [
      "warm.principal", "warm.global", "cold.principal", "cold.global", "pair", "root",
    ]
    var limits = Dictionary(
      uniqueKeysWithValues: keys.map { ("limits.starts.\($0)", Int64(1000)) })
    limits["limits.starts.budget.short"] = 10_000_000
    limits["limits.starts.budget.week"] = 10_000_000
    try check(limits: limits, label: "limits of 1000")
  }

  private func check(limits: [String: Int64], label: String) throws {
    let week = try SimulatedWeek(seed: Self.seed, limits: limits)

    try week.run(days: 7)

    let summary = try week.summary()
    print("week, seed \(Self.seed), \(label): \(summary.text)")
    #expect(summary.posted > 30, "the week does something: \(summary.text)")
    #expect(week.failures == [], "no request of the agents failed")
    #expect(try week.passedLimits() == [], "no limit was ever passed")
    #expect(week.askedTwice == [], "no agent was asked twice for the same mail")
    #expect(week.forgotten == [], "mail waiting past five minutes is never called ready")
  }
}

/// The agents, their sessions and the person, and the clock that moves them.
private final class SimulatedWeek {
  enum Character {
    case answers, ignores, hangs, fails, neverReports
  }

  private struct Session {
    let id: String
    let process: Int32
    var idle = true
    var quietSince: Date
  }

  private struct Agent {
    let principal: String
    let token: String
    let character: Character
    var session: Session?
    var seenByAStart: Set<String> = []
  }

  private let folder: URL
  private let clock: SimulatedClock
  private let processes = SimulatedProcesses()
  private let runtime: ServiceRuntime
  private let owner: String
  private let starterToken: String
  private var agents: [Agent] = []
  private var events: [(at: Date, run: () throws -> Void)] = []
  private var random: SplitMix
  private var lastEvent: Date
  private var nextProcess: Int32 = 1000
  private let memory = SimulatedFiles()

  private var database: OpaquePointer?
  private(set) var failures: [String] = []
  private(set) var deepest: Int64 = 0
  private(set) var askedTwice: [String] = []
  private(set) var forgotten: [String] = []

  init(seed: UInt64, limits: [String: Int64]) throws {
    random = SplitMix(state: seed)
    folder = URL(
      fileURLWithPath: "/tmp/clw-" + UUID().uuidString.prefix(8).lowercased(), isDirectory: true)
    let clock = SimulatedClock()
    self.clock = clock
    lastEvent = clock.now()
    runtime = try ServiceRuntime.open(
      storeFolder: folder, clock: clock, processes: processes, elapsed: clock)
    let dispatcher = runtime.dispatcher
    func answer(_ operation: String, _ token: String?, _ arguments: [String: WireValue] = [:])
      throws -> [String: WireValue]
    {
      let response = dispatcher.handle(
        WireRequest(token: token, operation: operation, arguments: arguments))
      guard case .object(let fields)? = response.result else {
        throw SimulationError(description: "\(operation): \(response)")
      }
      return fields
    }
    func text(_ fields: [String: WireValue], _ key: String) throws -> String {
      guard case .string(let value)? = fields[key] else {
        throw SimulationError(description: "no \(key)")
      }
      return value
    }
    let owner = try text(answer("owner.credential", nil), "token")
    self.owner = owner
    starterToken = try text(answer("starter.issue", owner), "token")
    let families = ["A", "B", "C"]
    let characters: [Character] =
      Array(repeating: .answers, count: 12) + [
        .ignores, .ignores, .hangs, .hangs, .fails, .fails, .neverReports, .neverReports,
      ]
    for (index, character) in characters.enumerated() {
      let created = try answer(
        "principal.create", owner,
        ["family": .string(families[index % 3]), "name": .string("agent\(index)")])
      let id = try text(created, "id")
      let token = try text(answer("credential.issue", owner, ["principal": .string(id)]), "token")
      agents.append(Agent(principal: id, token: token, character: character))
    }
    for from in families {
      for to in families where from != to {
        _ = try answer("rule.add", owner, ["from": .string(from), "to": .string(to)])
      }
    }
    for agent in agents {
      for family in families {
        _ = try answer(
          "start_rule.add", owner,
          [
            "agent": .string(agent.principal), "source_family": .string(family),
            "kind": .string("wake"),
          ])
      }
    }
    for (key, value) in limits {
      _ = try answer("setting.set", owner, ["key": .string(key), "value": .integer(value)])
    }
  }

  deinit {
    sqlite3_close(database)
    runtime.close()
    // A folder in /tmp that stays behind harms nothing and fails no claim of the test.
    try? FileManager.default.removeItem(at: folder)
  }

  // MARK: - The week

  func run(days: Int) throws {
    // The events hold the week, which would keep it alive.
    defer { events = [] }
    let end = clock.now().addingTimeInterval(Double(days) * 86_400)
    for index in agents.indices { try open(index) }
    schedule(after: chance(5400)) { try self.personTypes() }
    schedule(after: chance(7200)) { try self.someSessionCloses() }
    schedule(after: 86_400) { try self.reboot() }
    var runner = makeRunner()
    var generation = memory.reboots
    while clock.now() < end {
      while let due = events.indices.filter({ events[$0].at <= clock.now() })
        .min(by: { events[$0].at < events[$1].at })
      {
        let event = events.remove(at: due)
        lastEvent = clock.now()
        try event.run()
      }
      if generation != memory.reboots {
        generation = memory.reboots
        runner = makeRunner()
      }
      var next = runner.look()
      try lookForForgottenMail()
      // Looked at less often than a runner looks, to keep the week short. The times of the rules
      // are held exactly by their own tests.
      let idle = clock.now().timeIntervalSince(lastEvent) > 600
      next = max(next, clock.now() + (idle ? 900 : 120))
      if let event = events.map(\.at).min() { next = min(next, event) }
      clock.move(to: max(next, clock.now() + 1))
    }
  }

  private func makeRunner() -> StartRunner {
    StartRunner(
      service: ServiceStartClient(
        connection: InProcess(dispatcher: runtime.dispatcher), token: starterToken),
      starter: self,
      files: StartRunnerFiles(
        journal: memory, state: memory, log: memory, isStopped: { false }),
      now: { self.clock.now() })
  }

  private func schedule(after seconds: TimeInterval, _ run: @escaping () throws -> Void) {
    events.append((clock.now() + seconds, run))
  }

  private func chance(_ mean: TimeInterval) -> TimeInterval {
    1 + TimeInterval(random.next() % UInt64(mean * 2))
  }

  private func roll(_ percent: UInt64) -> Bool { random.next() % 100 < percent }

  private func pick() -> Int { Int(random.next() % UInt64(agents.count)) }

  // MARK: - Sessions

  private func open(_ index: Int) throws {
    guard agents[index].character != .neverReports, agents[index].session == nil else { return }
    nextProcess += 1
    processes.add(nextProcess)
    agents[index].session = Session(
      id: "s\(nextProcess)", process: nextProcess, quietSince: clock.now())
    try report(index, state: "open", turn: "idle")
  }

  private func report(_ index: Int, state: String, turn: String) throws {
    guard let session = agents[index].session else { return }
    try call(
      "presence.report", agents[index].token,
      [
        "client": .string("c"), "coverage": .string("turn_end"), "session_id": .string(session.id),
        "state": .string(state), "turn": .string(turn),
        "client_pid": .integer(Int64(session.process)),
      ])
  }

  private func busy(_ index: Int) throws {
    agents[index].session?.idle = false
    try report(index, state: "open", turn: "busy")
  }

  private func idle(_ index: Int) throws {
    agents[index].session?.idle = true
    agents[index].session?.quietSince = clock.now()
    try report(index, state: "open", turn: "idle")
  }

  private func someSessionCloses() throws {
    schedule(after: chance(7200)) { try self.someSessionCloses() }
    let index = pick()
    guard let session = agents[index].session else { return }
    try report(index, state: "ended", turn: "idle")
    processes.remove(session.process)
    agents[index].session = nil
    schedule(after: chance(3600)) { try self.open(index) }
  }

  /// Every process is gone without a word, and the runner starts again.
  private func reboot() throws {
    for index in agents.indices {
      if let process = agents[index].session?.process { processes.remove(process) }
      agents[index].session = nil
      schedule(after: chance(1800)) { try self.open(index) }
    }
    memory.reboots += 1
    schedule(after: 86_400) { try self.reboot() }
  }

  private func personTypes() throws {
    schedule(after: chance(5400)) { try self.personTypes() }
    let index = pick()
    guard let session = agents[index].session, session.idle else { return }
    try busy(index)
    schedule(after: chance(300)) {
      guard self.agents[index].session?.id == session.id else { return }
      let other = (index + 1 + Int(self.random.next() % 19)) % self.agents.count
      try self.send(from: index, to: self.agents[other].principal)
      if self.roll(50) { try self.answerMail(index) }
      try self.idle(index)
    }
  }

  // MARK: - Mail

  @discardableResult
  private func call(
    _ operation: String, _ token: String, _ arguments: [String: WireValue] = [:]
  ) throws -> [String: WireValue] {
    let response = runtime.dispatcher.handle(
      WireRequest(token: token, operation: operation, arguments: arguments))
    guard case .object(let fields)? = response.result else {
      failures.append("\(operation): \(response.failure?.code.rawValue ?? "no result")")
      return [:]
    }
    return fields
  }

  private func send(from index: Int, to recipient: String) throws {
    try call(
      "send", agents[index].token,
      ["to": .array([.string(recipient)]), "subject": .string("s"), "body": .string("b")])
  }

  private func inbox(_ index: Int) throws -> [(id: String, sender: String)] {
    guard case .array(let entries)? = try call("inbox", agents[index].token)["entries"] else {
      return []
    }
    return entries.compactMap { entry in
      guard case .object(let fields) = entry, case .string(let id)? = fields["id"],
        case .string(let sender)? = fields["sender"]
      else { return nil }
      return (id, sender)
    }
  }

  /// Reads everything and answers each sender once, at once.
  private func answerMail(_ index: Int) throws {
    let letters = try inbox(index)
    for letter in letters {
      try call("acknowledge", agents[index].token, ["id": .string(letter.id)])
    }
    for sender in Set(letters.map(\.sender)).sorted() { try send(from: index, to: sender) }
  }

  // MARK: - What must hold

  /// The letters are those the service counts for a start: not one of a chain that is used up,
  /// which no start is made for and no state speaks of.
  private func lookForForgottenMail() throws {
    let ready = memory.states.filter { $0.value.state == .ready }.map(\.key)
    guard !ready.isEmpty else { return }
    let service = ServiceStartClient(
      connection: InProcess(dispatcher: runtime.dispatcher), token: starterToken)
    let pending = try service.pending()
    let starts = try service.latestStarts()
    for agent in ready {
      // A start of this very look takes older mail with it, which the next look calls late.
      if starts.contains(where: { $0.agent == agent && $0.reservedAt == clock.now() }) { continue }
      let letters =
        pending.filter { $0.agent == agent }.map(\.oldestAt)
        + starts.filter { $0.agent == agent }.compactMap(\.leftOldestAt)
      guard let oldest = letters.min() else { continue }
      let session = agents.first { $0.principal == agent.rawValue }?.session
      let since = max(oldest, session?.quietSince ?? oldest)
      let waited = clock.now().timeIntervalSince(since)
      if waited > 300 { forgotten.append("\(agent.rawValue) at \(Int(waited)) s") }
    }
  }

  func summary() throws -> (posted: Int, text: String) {
    let row = try rows(
      """
      SELECT count(*), sum(outcome IS NOT 'not_posted'),
        sum(CASE WHEN outcome IS 'not_posted' THEN 0 ELSE reserved_cents END) FROM starts
      """)[0]
    return (
      Int(row[1]) ?? 0,
      "\(row[0]) starts admitted, \(row[1]) posted or open, \(row[2]) cents reserved"
    )
  }

  /// Every start, held against the limits in the window that ends with it.
  func passedLimits() throws -> [String] {
    var passed: [String] = []
    func check(_ key: String, _ sql: String) throws {
      guard
        case .integer(let limit)? = try call(
          "setting.get", owner, ["key": .string("limits.starts.\(key)")])["value"]
      else { throw SimulationError(description: "no setting \(key)") }
      let most = Int64(try rows(sql)[0][0]) ?? 0
      if most > limit { passed.append("\(key): \(most) of \(limit)") }
    }
    for warmth in ["warm", "cold"] {
      for (scope, same) in [("principal", "AND w.agent = s.agent"), ("global", "")] {
        try check(
          "\(warmth).\(scope)",
          """
          SELECT coalesce(max(n), 0) FROM (SELECT (SELECT count(*) FROM starts w
            WHERE w.warmth = s.warmth \(same) AND w.id <= s.id
              AND w.reserved_at_ms > s.reserved_at_ms - 18000000) AS n
          FROM starts s WHERE s.warmth = '\(warmth)')
          """)
      }
    }
    for (key, window) in [("budget.short", 18_000_000), ("budget.week", 604_800_000)] {
      try check(
        key,
        """
        SELECT coalesce(max(n), 0) FROM (SELECT (SELECT sum(CASE WHEN w.outcome IS 'not_posted'
            THEN 0 ELSE w.reserved_cents END) FROM starts w
          WHERE w.id <= s.id AND w.reserved_at_ms > s.reserved_at_ms - \(window)) AS n
        FROM starts s WHERE s.outcome IS NOT 'not_posted')
        """)
    }
    try check(
      "pair",
      """
      SELECT coalesce(max(n), 0) FROM (SELECT (SELECT count(*) FROM starts w
        JOIN start_senders v ON v.start_id = w.id
        WHERE w.agent = s.agent AND v.sender = p.sender AND w.id <= s.id
          AND w.reserved_at_ms > s.reserved_at_ms - 86400000) AS n
      FROM starts s JOIN start_senders p ON p.start_id = s.id)
      """)
    try check(
      "root",
      """
      SELECT coalesce(max(n), 0) FROM (SELECT count(*) AS n FROM start_roots r
        JOIN starts s ON s.id = r.start_id
        WHERE r.charged = 1 AND s.outcome IS NOT 'not_posted' GROUP BY r.root)
      """)
    // As admitted: a letter that arrives during a start may raise its depth afterwards.
    try check("depth", "SELECT \(deepest)")
    return passed
  }

  private func rows(_ sql: String) throws -> [[String]] {
    if database == nil {
      let path = folder.appendingPathComponent(ServiceRuntime.databaseName).path
      guard sqlite3_open_v2(path, &database, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else {
        throw SimulationError(description: "cannot open the store")
      }
    }
    var statement: OpaquePointer?
    guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK else {
      throw SimulationError(description: String(cString: sqlite3_errmsg(database)))
    }
    defer { sqlite3_finalize(statement) }
    var result: [[String]] = []
    while sqlite3_step(statement) == SQLITE_ROW {
      result.append(
        (0..<sqlite3_column_count(statement)).map { column in
          sqlite3_column_text(statement, column).map { String(cString: $0) } ?? "0"
        })
    }
    return result
  }
}

// MARK: - The invented starter

extension SimulatedWeek: Starter {
  var kind: StartKind { .wake }

  func readiness(of agent: PrincipalID) -> Readiness {
    guard let found = agents.first(where: { $0.principal == agent.rawValue }),
      let session = found.session
    else { return .notReady(reason: "session_closed") }
    guard session.idle else { return .notReady(reason: "session_busy") }
    return .ready(sessionID: session.id, quietSince: session.quietSince)
  }

  func start(_ reservation: Reservation) -> PostOutcome {
    guard let index = agents.firstIndex(where: { $0.principal == reservation.agent.rawValue }),
      agents[index].session?.id == reservation.sessionID
    else { return .notPosted(reason: "gone") }
    if agents[index].character == .fails, roll(30) { return .notPosted(reason: "refused") }
    do {
      let letters = Set(try inbox(index).map(\.id))
      if letters.subtracting(agents[index].seenByAStart).isEmpty {
        askedTwice.append("start \(reservation.start)")
      }
      agents[index].seenByAStart.formUnion(letters)
      lastEvent = clock.now()
      let depth = try rows("SELECT depth FROM starts WHERE id = \(reservation.start)")
      deepest = max(deepest, Int64(depth.first?.first ?? "") ?? 0)
      // A line that wakes nobody.
      if agents[index].character == .hangs, roll(30) { return .posted }
      try busy(index)
      // A turn that never ends; only closing the session or a reboot ends it.
      if agents[index].character == .hangs, roll(20) { return .posted }
      let ignores = agents[index].character == .ignores
      schedule(after: chance(120)) {
        guard self.agents[index].session?.id == reservation.sessionID else { return }
        if !ignores { try self.answerMail(index) }
        try self.idle(index)
      }
    } catch {
      failures.append("start: \(error)")
    }
    return roll(5) ? .notKnown : .posted
  }

  func stop(start: Int64) -> StopOutcome { .cannotBeStopped }
}
