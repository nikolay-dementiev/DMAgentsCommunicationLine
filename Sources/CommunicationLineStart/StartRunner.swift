import CommunicationLineDomain
import Foundation

/// The files and the clock a runner works with.
public struct StartRunnerFiles {
  let journal: any StartJournal
  let state: any StartStateWriting
  let log: any StartLogging
  let isStopped: () -> Bool

  public init(
    journal: any StartJournal, state: any StartStateWriting, log: any StartLogging,
    isStopped: @escaping () -> Bool
  ) {
    self.journal = journal
    self.state = state
    self.log = log
    self.isStopped = isStopped
  }
}

/// Looks at what waits and starts one agent after the other. Everything it remembers can be lost:
/// the service and the journal hold what matters.
public final class StartRunner {
  private let service: any StartService
  private let starter: any Starter
  private let files: StartRunnerFiles
  private let now: () -> Date
  private var refusals: [PrincipalID: Refusal] = [:]
  /// A report the service has not taken yet. Nothing else is started before it has.
  private var unsent: (start: Int64, posted: Bool)?
  private var toldToStop: Set<Int64> = []
  private var states: [PrincipalID: AgentStatus] = [:]

  public init(
    service: any StartService, starter: any Starter, files: StartRunnerFiles,
    now: @escaping () -> Date
  ) {
    self.service = service
    self.starter = starter
    self.files = files
    self.now = now
  }

  /// Looks until told to end. It ends between two looks, never inside a start.
  public func run(until isCancelled: () -> Bool, pause: (TimeInterval) -> Void) {
    while !isCancelled() {
      let next = look().timeIntervalSince(now())
      pause(min(max(next, 1), StartTimes.look))
    }
  }

  /// One look; returns when to look again.
  public func look() -> Date {
    do {
      return try lookOrFail()
    } catch {
      // Without the service nothing is known about anybody, except that a stop is a stop.
      let status =
        files.isStopped() ? AgentStatus(.off, "stopped") : AgentStatus(.unknown)
      states = states.mapValues { _ in status }
      files.log.note(category(of: error), agent: nil, start: nil)
      writeState()
      return now().addingTimeInterval(StartTimes.look)
    }
  }

  private func lookOrFail() throws -> Date {
    try finishEarlierStarts()
    var starts = try service.latestStarts()
    if try closeUnpostedStarts(starts) { starts = try service.latestStarts() }
    let pending = try service.pending()
    let stopped = files.isStopped()
    if stopped { stopOpenStarts(starts) }
    let plan = StartRules.plan(
      StartInput(
        now: now(), stopped: stopped, kind: starter.kind, pending: pending, starts: starts,
        readiness: stopped ? [:] : readiness(of: pending, besides: starts), refusals: refusals))
    refusals = plan.refusals
    states = plan.states
    // Everyone to ask is known before the first is asked, so none is lost from the state.
    for agent in plan.ask {
      guard let letters = pending.first(where: { $0.agent == agent }) else { continue }
      // Mail an earlier start saw and left is older than what counts for this one.
      let left = starts.filter { $0.agent == agent }.compactMap(\.leftOldestAt).min()
      try startOne(letters, waitingSince: min(letters.oldestAt, left ?? letters.oldestAt))
    }
    writeState()
    return plan.lookAt
  }

  private func readiness(
    of pending: [PendingAgent], besides starts: [PastStartSummary]
  ) -> [PrincipalID: Readiness] {
    let busy = Set(starts.filter { $0.endedAt == nil }.map(\.agent))
    let asked = pending.filter {
      $0.kinds.contains(starter.kind.rawValue) && !busy.contains($0.agent)
    }
    return Dictionary(
      asked.map { ($0.agent, starter.readiness(of: $0.agent)) },
      uniquingKeysWith: { first, _ in first })
  }

  // MARK: - One start

  private func startOne(_ letters: PendingAgent, waitingSince: Date) throws {
    let agent = letters.agent
    guard !files.isStopped(), case .ready(let sessionID, let since) = starter.readiness(of: agent),
      now().timeIntervalSince(since) >= StartTimes.quiet
    else { return }
    let start: Int64
    switch try service.reserve(agent: agent, kind: starter.kind, sessionID: sessionID) {
    case .refused(let reason, let retryAt):
      let refusal = Refusal(
        reason: reason, retryAt: retryAt, at: now(), sessionID: sessionID, count: letters.count,
        oldestAt: letters.oldestAt)
      refusals[agent] = refusal
      states[agent] = StartRules.status(after: refusal)
      return
    case .admitted(let admitted):
      start = admitted
    }
    let posted = post(Reservation(start: start, agent: agent, sessionID: sessionID))
    // A start does not make mail that has waited long handled.
    let late = now().timeIntervalSince(waitingSince) > StartTimes.late
    states[agent] =
      !posted
      ? AgentStatus(.held, "not_posted")
      : late ? AgentStatus(.held, "late") : AgentStatus(.ready)
    try report(start, posted: posted)
  }

  /// Whether the line may be in the session. The note is on the disk before the post, so that an
  /// interrupted runner does not post it again.
  private func post(_ reservation: Reservation) -> Bool {
    do {
      try files.journal.write(reservation.start)
    } catch {
      files.log.note("journal_failed", agent: reservation.agent, start: reservation.start)
      return false
    }
    // The stop may have been set while the service admitted the start.
    guard !files.isStopped() else { return false }
    switch starter.start(reservation) {
    case .posted: return true
    case .notKnown:
      files.log.note("outcome_not_known", agent: reservation.agent, start: reservation.start)
      return true
    case .notPosted:
      files.log.note("not_posted", agent: reservation.agent, start: reservation.start)
      return false
    }
  }

  // MARK: - Reports

  /// The service takes the first word about a start. A refusal of it is final.
  private func report(_ start: Int64, posted: Bool) throws {
    unsent = (start, posted)
    do {
      try service.report(start: start, posted: posted)
    } catch StartServiceError.refused {
      files.log.note("report_refused", agent: nil, start: start)
    }
    unsent = nil
    do {
      try files.journal.clear()
    } catch {
      // The start would be reported again, which the service takes as the same word or refuses.
      files.log.note("journal_failed", agent: nil, start: start)
    }
  }

  private func finishEarlierStarts() throws {
    if let unsent {
      try report(unsent.start, posted: unsent.posted)
    } else if let noted = files.journal.read() {
      // Noted and not reported: the line may be there.
      try report(noted, posted: true)
    }
  }

  /// An open start without a word and without a note was never posted.
  private func closeUnpostedStarts(_ starts: [PastStartSummary]) throws -> Bool {
    let silent = starts.filter { $0.endedAt == nil && $0.postedAt == nil }
    for start in silent {
      files.log.note("never_posted", agent: start.agent, start: start.id)
      try report(start.id, posted: false)
    }
    return !silent.isEmpty
  }

  // MARK: - Helpers

  private func stopOpenStarts(_ starts: [PastStartSummary]) {
    for start in starts where start.endedAt == nil && !toldToStop.contains(start.id) {
      toldToStop.insert(start.id)
      if starter.stop(start: start.id) == .cannotBeStopped {
        files.log.note("cannot_stop", agent: start.agent, start: start.id)
      }
    }
  }

  private func writeState() {
    do {
      try files.state.write(states, stopped: files.isStopped(), at: now())
    } catch {
      // A reader takes an old file as unknown.
      files.log.note("state_failed", agent: nil, start: nil)
    }
  }

  private func category(of error: any Error) -> String {
    switch error {
    case StartServiceError.unreachable: return "service_unreachable"
    case StartServiceError.refused: return "service_refused"
    default: return "service_unreadable"
    }
  }
}
