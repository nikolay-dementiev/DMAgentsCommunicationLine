import CommunicationLineDomain
import Foundation

/// The files and the clock a runner works with.
public struct StartRunnerFiles {
  let journal: any StartJournal
  let state: any StartStateWriting
  let log: any StartLogging
  let isStopped: () -> Bool
  /// False once this runner no longer is the one of its store.
  let isCurrent: () -> Bool

  public init(
    journal: any StartJournal, state: any StartStateWriting, log: any StartLogging,
    isStopped: @escaping () -> Bool, isCurrent: @escaping () -> Bool = { true }
  ) {
    self.journal = journal
    self.state = state
    self.log = log
    self.isStopped = isStopped
    self.isCurrent = isCurrent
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
  /// The starts of the last look that had the service, for a stop set while it is away.
  private var lastStarts: [PastStartSummary] = []
  private var states: [PrincipalID: AgentStatus] = [:]
  /// Why the last line of an agent was not posted. The service keeps only that it was not.
  private var unposted: [PrincipalID: String] = [:]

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
    while !isCancelled(), files.isCurrent() {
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
      if files.isStopped() { stopOpenStarts(lastStarts) }
      states = [:]
      files.log.note(category(of: error), agent: nil, start: nil)
      writeState(known: false)
      return now().addingTimeInterval(StartTimes.look)
    }
  }

  private func lookOrFail() throws -> Date {
    let noteLost = try finishEarlierStarts()
    var starts = try service.latestStarts()
    if try closeUnpostedStarts(starts, noteLost: noteLost) { starts = try service.latestStarts() }
    lastStarts = starts
    let pending = try service.pending()
    let stopped = files.isStopped()
    if stopped { stopOpenStarts(starts) }
    let plan = StartRules.plan(
      StartInput(
        now: now(), stopped: stopped, kind: starter.kind, pending: pending, starts: starts,
        readiness: stopped ? [:] : readiness(of: pending, besides: starts), refusals: refusals))
    refusals = plan.refusals
    states = plan.states
    for (agent, reason) in unposted where states[agent] == AgentStatus(.held, "not_posted") {
      states[agent] = AgentStatus(.held, reason)
    }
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
    switch try reserve(agent, sessionID: sessionID) {
    case .refused(let reason, let retryAt):
      let refusal = Refusal(
        reason: reason, retryAt: retryAt, at: now(), sessionID: sessionID, count: letters.count,
        oldestAt: letters.oldestAt)
      // A stop can be taken back at any moment, and mail that did not count can count again: the
      // next look sees both.
      if reason != "stopped", reason != "nothing_waits" { refusals[agent] = refusal }
      states[agent] = StartRules.status(after: refusal)
      return
    case .admitted(let admitted):
      start = admitted
    }
    let failure = post(Reservation(start: start, agent: agent, sessionID: sessionID))
    unposted[agent] = failure
    let posted = failure == nil
    // A start does not make mail that has waited long handled.
    let late = now().timeIntervalSince(waitingSince) > StartTimes.late
    states[agent] =
      !posted
      ? AgentStatus(.held, failure ?? "not_posted")
      : late ? AgentStatus(.held, "late") : AgentStatus(.ready)
    try report(start, posted: posted)
  }

  /// An error about one agent holds that agent only: it would meet the same agent first at every
  /// look, and nobody after it would ever be asked for.
  private func reserve(_ agent: PrincipalID, sessionID: String) throws -> ReserveAnswer {
    do {
      return try service.reserve(agent: agent, kind: starter.kind, sessionID: sessionID)
    } catch StartServiceError.refused(let code) {
      files.log.note("reserve_refused", agent: agent, start: nil)
      return .refused(reason: code, retryAt: nil)
    }
  }

  /// Nil when the line may be in the session, else why it is not. The note is on the disk before
  /// the post, so that an interrupted runner does not post it again.
  private func post(_ reservation: Reservation) -> String? {
    do {
      try files.journal.write(reservation.start)
    } catch {
      files.log.note("journal_failed", agent: reservation.agent, start: reservation.start)
      return "journal_failed"
    }
    // The stop may have been set while the service admitted the start.
    guard !files.isStopped(), files.isCurrent() else { return "not_posted" }
    switch starter.start(reservation) {
    case .posted: return nil
    case .notKnown:
      files.log.note("outcome_not_known", agent: reservation.agent, start: reservation.start)
      return nil
    case .notPosted(let reason):
      files.log.note("not_posted.\(reason)", agent: reservation.agent, start: reservation.start)
      return reason
    }
  }

  // MARK: - Reports

  /// The service takes the first word about a start. These say that it will never take this one;
  /// every other failure is for the moment.
  private static let finalRefusals: Set<String> = ["unknown_start", "start_ended", "bad_request"]

  private func report(_ start: Int64, posted: Bool) throws {
    unsent = (start, posted)
    do {
      try service.report(start: start, posted: posted)
    } catch StartServiceError.refused(let code) where Self.finalRefusals.contains(code) {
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

  /// Whether a note is there that cannot be read, so that any open start may be the one it names.
  private func finishEarlierStarts() throws -> Bool {
    if let unsent {
      try report(unsent.start, posted: unsent.posted)
      return false
    }
    do {
      // Noted and not reported: the line may be there.
      if let noted = try files.journal.read() { try report(noted, posted: true) }
      return false
    } catch is StartFileError {
      files.log.note("journal_unreadable", agent: nil, start: nil)
      return true
    }
  }

  /// An open start without a word and without a note was never posted.
  private func closeUnpostedStarts(_ starts: [PastStartSummary], noteLost: Bool) throws -> Bool {
    let silent = starts.filter { $0.endedAt == nil && $0.postedAt == nil }
    for start in silent {
      files.log.note(
        noteLost ? "outcome_not_known" : "never_posted", agent: start.agent, start: start.id)
      try report(start.id, posted: noteLost)
    }
    // With no start left to speak for, a note that cannot be read says nothing.
    if noteLost, silent.isEmpty { try files.journal.clear() }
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

  private func writeState(known: Bool = true) {
    do {
      try files.state.write(known ? states : nil, stopped: files.isStopped(), at: now())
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
