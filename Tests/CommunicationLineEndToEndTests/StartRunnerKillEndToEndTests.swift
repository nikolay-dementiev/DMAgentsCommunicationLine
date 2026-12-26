import CommunicationLineDomain
import CommunicationLineStart
import CommunicationLineWire
import Foundation
import Testing

/// The steps of one start, after which a runner can be killed.
enum RunnerStep: CaseIterable {
  case beforeReserve, afterReserve, afterNote, afterPost, reportLost, afterReport, afterClear
}

/// Everything a runner reaches the world through. From the step on at which it dies, nothing it
/// does arrives anywhere, which is all that a killed process leaves behind.
private final class Mortal: StartService, Starter, StartJournal, StartStateWriting, StartLogging {
  struct Dead: Error {}

  /// What outlives every runner: the lines that reached the session.
  final class Session {
    var lines: [Int64] = []
  }

  private let service: ServiceStartClient
  private let folder: StartFolder
  private let session: Session
  private let diesAt: RunnerStep?
  private let quietSince: Date
  private var dead = false
  private(set) var states: [PrincipalID: AgentStatus] = [:]

  init(
    service: ServiceStartClient, folder: StartFolder, session: Session, diesAt: RunnerStep?,
    quietSince: Date = Date(timeIntervalSince1970: 0)
  ) {
    self.quietSince = quietSince
    self.service = service
    self.folder = folder
    self.session = session
    self.diesAt = diesAt
  }

  private func alive() throws {
    if dead { throw StartServiceError.unreachable }
  }

  private func die(at step: RunnerStep) {
    if diesAt == step { dead = true }
  }

  func pending() throws -> [PendingAgent] {
    try alive()
    return try service.pending()
  }

  func latestStarts() throws -> [PastStartSummary] {
    try alive()
    return try service.latestStarts()
  }

  func reserve(agent: PrincipalID, kind: StartKind, sessionID: String) throws -> ReserveAnswer {
    die(at: .beforeReserve)
    try alive()
    let answer = try service.reserve(agent: agent, kind: kind, sessionID: sessionID)
    die(at: .afterReserve)
    try alive()
    return answer
  }

  func report(start: Int64, posted: Bool) throws {
    die(at: .reportLost)
    try alive()
    try service.report(start: start, posted: posted)
    die(at: .afterReport)
    try alive()
  }

  var kind: StartKind { .wake }

  func readiness(of agent: PrincipalID) -> Readiness {
    .ready(sessionID: "s", quietSince: quietSince)
  }

  func start(_ reservation: Reservation) -> PostOutcome {
    guard !dead else { return .notPosted(reason: "dead") }
    session.lines.append(reservation.start)
    die(at: .afterPost)
    return .posted
  }

  func stop(start: Int64) -> StopOutcome { .cannotBeStopped }

  func read() throws -> Int64? { dead ? nil : try folder.read() }

  func write(_ start: Int64) throws {
    if dead { throw Dead() }
    try folder.write(start)
    die(at: .afterNote)
  }

  func clear() throws {
    if dead { throw Dead() }
    try folder.clear()
    die(at: .afterClear)
  }

  func write(_ states: [PrincipalID: AgentStatus]?, stopped: Bool, at: Date) throws {
    if dead { throw Dead() }
    self.states = states ?? [:]
    try folder.write(states, stopped: stopped, at: at)
  }

  func note(_ category: String, agent: PrincipalID?, start: Int64?) {
    if !dead { folder.note(category, agent: agent, start: start) }
  }
}

/// The runner against a real `commline-service`, killed after each step of a start.
@Suite(.timeLimit(.minutes(10))) struct StartRunnerKillEndToEndTests {
  private struct Scene {
    let world: EndToEndWorld
    let agent: PrincipalID
    let starterToken: String

    var folder: URL { URL(fileURLWithPath: world.store.path, isDirectory: true) }

    var service: ServiceStartClient {
      ServiceStartClient(
        connection: SocketServiceConnection(socketPath: world.socketPath), token: starterToken,
        patience: hangGuard)
    }

    /// Looks twice with a new runner, which is gone when this returns. The clock of the runner is
    /// ahead, so that the letter has waited long enough.
    func run(
      _ session: Mortal.Session, diesAt: RunnerStep?, ahead: TimeInterval = 600,
      quietSince: Date = Date(timeIntervalSince1970: 0)
    ) throws -> [PrincipalID: AgentStatus] {
      let opened = try StartFolder.open(storeFolder: folder, complain: { _ in })
      let files = try #require(opened, "the runner before is gone")
      let mortal = Mortal(
        service: service, folder: files, session: session, diesAt: diesAt, quietSince: quietSince)
      let runner = StartRunner(
        service: mortal, starter: mortal,
        files: StartRunnerFiles(
          journal: mortal, state: mortal, log: mortal, isStopped: { false }),
        now: { Date() + ahead })
      _ = runner.look()
      _ = runner.look()
      return mortal.states
    }
  }

  private func scene() async throws -> Scene {
    let world = try await EndToEndWorld.make()
    let sender = try await world.enrol(family: "A", name: "writer")
    let reader = try await world.enrol(family: "A", name: "reader")
    let owner = world.ownerTokenValue
    let starterToken: String = try await offPool {
      let connection = SocketServiceConnection(socketPath: world.socketPath)
      func ask(_ operation: String, _ token: String, _ arguments: [String: WireValue]) throws
        -> [String: WireValue]
      {
        let response = try connection.exchange(
          WireRequest(token: token, operation: operation, arguments: arguments))
        guard case .object(let fields)? = response.result else {
          throw ProcessError.didNotStart("\(operation): \(response)")
        }
        return fields
      }
      _ = try ask(
        "start_rule.add", owner,
        [
          "agent": .string(reader.id), "source_principal": .string(sender.id),
          "kind": .string("wake"),
        ])
      _ = try ask(
        "presence.report", reader.token,
        [
          "client": .string("c"), "coverage": .string("turn_end"), "session_id": .string("s"),
          "state": .string("open"), "turn": .string("idle"),
          "client_pid": .integer(Int64(getpid())),
        ])
      guard case .string(let token)? = try ask("starter.issue", owner, [:])["token"] else {
        throw ProcessError.didNotStart("no starter token")
      }
      return token
    }
    _ = try await world.send(from: sender, to: reader, subject: "one letter")
    return Scene(world: world, agent: PrincipalID(reader.id), starterToken: starterToken)
  }

  @Test(arguments: RunnerStep.allCases)
  func test_killedAfterAnyStep_nobodyIsStartedTwice_andNoStartIsLeftUnexplained(
    step: RunnerStep
  ) async throws {
    let scene = try await scene()

    try await offPool {
      let session = Mortal.Session()
      _ = try scene.run(session, diesAt: step)

      // The session has had a turn since, so mail whose line never arrived may be asked for again.
      let turn = Date() + 60
      let states = try scene.run(session, diesAt: nil, quietSince: turn)
      let later = try scene.run(session, diesAt: nil, ahead: 1200, quietSince: turn)
      let starts = try scene.service.latestStarts()

      #expect(session.lines.count <= 1, "one letter, at most one line: \(session.lines)")
      #expect(
        !starts.contains { $0.endedAt == nil && $0.postedAt == nil },
        "no start without a word: \(starts)")
      #expect(states[scene.agent] != nil, "the letter waits, and its agent has a state")
      let shown = later[scene.agent]
      #expect(
        shown?.state == .held && shown?.reason != nil,
        "ten minutes on the person is told why: \(String(describing: shown))")
      // Once the note is written the line may be there, so its start is never called unposted.
      // A start admitted and not noted was never posted, and it counts for the limit of its sender.
      let neverSent: Set<RunnerStep> = [.afterReserve, .afterNote]
      #expect(session.lines.count == (neverSent.contains(step) ? 0 : 1), "after \(step)")
      if step != .afterReserve {
        #expect(!starts.contains { $0.outcome == "not_posted" }, "after \(step): \(starts)")
      }
    }
  }

  @Test func test_aSecondRunnerOnTheStore_endsAtOnce_andTouchesNothing() async throws {
    let scene = try await scene()

    try await offPool {
      let session = Mortal.Session()
      let opened = try StartFolder.open(storeFolder: scene.folder, complain: { _ in })
      let first = try #require(opened, "the first")
      try first.write(41)

      let second = try StartRunner.open(
        storeFolder: scene.folder,
        starter: Mortal(service: scene.service, folder: first, session: session, diesAt: nil),
        token: scene.starterToken, complain: { _ in })

      #expect(second == nil, "one runner a store")
      #expect(try first.read() == 41, "the note is as it was")
      #expect(session.lines.isEmpty, "nobody was started")
    }
  }
}
