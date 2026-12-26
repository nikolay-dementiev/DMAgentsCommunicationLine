import CommunicationLineDomain
import CommunicationLineStart
import Foundation

/// Everything a runner meets, in one place and in memory, with the order of what was done.
final class RunnerWorld {
  var now = Date(timeIntervalSince1970: 1_800_000_000)
  var events: [String] = []
  var stopped = false

  // The service.
  var waiting: [PendingAgent] = []
  var starts: [PastStartSummary] = []
  var answers: [PrincipalID: ReserveAnswer] = [:]
  var nextStart: Int64 = 0
  var serviceError: StartServiceError?
  var reportError: StartServiceError?
  /// The agents whose reservation the service answers with an error.
  var reserveErrors: [PrincipalID: StartServiceError] = [:]

  // The starter.
  var readiness: [PrincipalID: Readiness] = [:]
  var outcome: PostOutcome = .posted
  /// Run when the starter is about to post, or has been asked about an agent.
  var onStart: () -> Void = {}
  var onReadiness: () -> Void = {}

  // The files.
  var journalled: Int64?
  var journalFails = false
  var states: [PrincipalID: AgentStatus] = [:]
  var known = true
  var notes: [String] = []

  let alpha = PrincipalID("alpha")
  let beta = PrincipalID("beta")

  /// An agent with an old enough letter and a session quiet for long enough.
  func waits(_ agent: PrincipalID, waited: TimeInterval = 90) {
    waiting.append(
      PendingAgent(
        agent: agent, kinds: ["wake"], count: 1, oldestAt: now.addingTimeInterval(-waited)))
    readiness[agent] = .ready(sessionID: "s", quietSince: now.addingTimeInterval(-600))
  }

  func open(_ id: Int64, _ agent: PrincipalID, posted: Bool = false) {
    starts.append(
      PastStartSummary(
        id: id, agent: agent, reservedAt: now.addingTimeInterval(-5),
        postedAt: posted ? now.addingTimeInterval(-5) : nil, left: 1))
  }

  func runner() -> StartRunner {
    StartRunner(
      service: self, starter: self,
      files: StartRunnerFiles(
        journal: self, state: self, log: self, isStopped: { self.stopped }),
      now: { self.now })
  }
}

extension RunnerWorld: StartService {
  func pending() throws -> [PendingAgent] {
    if let serviceError { throw serviceError }
    return waiting
  }

  func latestStarts() throws -> [PastStartSummary] {
    if let serviceError { throw serviceError }
    return starts
  }

  func reserve(agent: PrincipalID, kind: StartKind, sessionID: String) throws -> ReserveAnswer {
    events.append("reserve \(agent.rawValue)")
    if let error = reserveErrors[agent] { throw error }
    if let answer = answers[agent] { return answer }
    nextStart += 1
    return .admitted(start: nextStart)
  }

  func report(start: Int64, posted: Bool) throws {
    if let reportError { throw reportError }
    events.append("report \(start) \(posted ? "posted" : "not_posted")")
    // The service keeps the word, so the start is not without one any more.
    starts = starts.map { old in
      guard old.id == start else { return old }
      return PastStartSummary(
        id: old.id, agent: old.agent, reservedAt: old.reservedAt, postedAt: posted ? now : nil,
        endedAt: posted ? nil : now, outcome: posted ? nil : "not_posted", left: old.left)
    }
  }
}

extension RunnerWorld: Starter {
  var kind: StartKind { .wake }

  func readiness(of agent: PrincipalID) -> Readiness {
    let answer = readiness[agent] ?? .noAnswer
    onReadiness()
    return answer
  }

  func start(_ reservation: Reservation) -> PostOutcome {
    onStart()
    events.append("post \(reservation.start) to \(reservation.sessionID)")
    return outcome
  }

  func stop(start: Int64) -> StopOutcome {
    events.append("stop \(start)")
    return .cannotBeStopped
  }
}

extension RunnerWorld: StartJournal, StartStateWriting, StartLogging {
  struct Full: Error {}

  func read() -> Int64? { journalled }

  func write(_ start: Int64) throws {
    if journalFails { throw Full() }
    journalled = start
    events.append("journal \(start)")
  }

  func clear() throws {
    journalled = nil
    events.append("clear")
  }

  func write(_ states: [PrincipalID: AgentStatus]?, stopped: Bool, at: Date) throws {
    self.states = states ?? [:]
    known = states != nil
  }

  func note(_ category: String, agent: PrincipalID?, start: Int64?) { notes.append(category) }
}
