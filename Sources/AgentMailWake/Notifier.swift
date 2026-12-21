import AgentMailApplication
import AgentMailNotifierExchange
import AgentMailWakeState
import Foundation

public enum NotifyOutcome: Equatable, Sendable {
  case shown
  /// A fixed word; what the notification said is never part of it.
  case failed(category: String)
}

/// Shows one notification to the person. Everything that decides whether to show is elsewhere.
public protocol Notifier: Sendable {
  func show(_ notice: WakeNotice) async -> NotifyOutcome
  /// Whether the system was seen to allow notifications later than `date`.
  func allowedSince(_ date: Date) -> Bool
}

/// Notifications from the program of this product. The text goes to it in a private file, never in
/// arguments, which every user of the Mac can read in the process list.
public struct ProgramNotifier: Notifier {
  /// How long the person has to answer the question of the system.
  public static let askTimeout = Duration.seconds(120)
  private static let step = Duration.milliseconds(100)

  private let paths: NotifierPaths
  private let runner: any ProcessRunner
  private let now: @Sendable () -> Date
  private let pause: @Sendable (Duration) async -> Void

  public init(
    paths: NotifierPaths, runner: any ProcessRunner,
    now: @escaping @Sendable () -> Date = { Date() },
    pause: @escaping @Sendable (Duration) async -> Void = { duration in
      // A cancelled wait only makes the next look for the answer come sooner.
      do { try await Task.sleep(for: duration) } catch {}
    }
  ) {
    self.paths = paths
    self.runner = runner
    self.now = now
    self.pause = pause
  }

  private var folder: ExchangeFolder { ExchangeFolder(path: paths.exchange) }

  public func show(_ notice: WakeNotice) async -> NotifyOutcome {
    let snapshot = WaitingSnapshot(
      asOfMs: Self.milliseconds(now()),
      agents: notice.waiting.map {
        WaitingAgent(
          name: $0.name, family: $0.family, count: $0.count, sinceMs: Self.milliseconds($0.since))
      })
    let request = NotifierRequest(
      kind: .post, createdAtMs: Self.milliseconds(now()), title: notice.title,
      countsTitle: notice.countsTitle, body: notice.body, id: notice.id, thread: "commline",
      agents: snapshot.agents)
    return await send(request, snapshot: snapshot, timeout: WakeLimits.notifierTimeout)
  }

  /// Has the program ask for the permission. Only for a command with a person at it.
  public func ask() async -> NotifyOutcome {
    let request = NotifierRequest(
      kind: .ask, createdAtMs: Self.milliseconds(now()), title: "", countsTitle: "", body: "",
      id: "", thread: "commline", agents: [])
    return await send(request, snapshot: nil, timeout: Self.askTimeout)
  }

  /// What the program last read from the system; nil when it never ran.
  public func permission() throws -> NotificationPermission? {
    guard FileManager.default.fileExists(atPath: "\(paths.exchange)/\(ExchangeFolder.settingsName)")
    else { return nil }
    return try folder.read(NotificationPermission.self, from: ExchangeFolder.settingsName)
  }

  public func allowedSince(_ date: Date) -> Bool {
    do {
      guard let read = try permission() else { return false }
      return read.shows && read.readAtMs > Self.milliseconds(date)
    } catch {
      // Unreadable is not allowed; the next attempt after the hour says what is wrong.
      return false
    }
  }

  private func send(
    _ request: NotifierRequest, snapshot: WaitingSnapshot?, timeout: Duration
  ) async -> NotifyOutcome {
    guard FileManager.default.fileExists(atPath: paths.app) else {
      return .failed(category: "not_installed")
    }
    let id = UUID()
    let outcome: NotifyOutcome
    do {
      try folder.create()
      try folder.sweep(now: now())
      if let snapshot { try folder.write(snapshot, to: ExchangeFolder.windowName) }
      try folder.write(request, to: ExchangeFolder.requestName(id))
      outcome = try await start(id, timeout: timeout)
    } catch {
      outcome = .failed(category: "not_started")
    }
    // A program that comes late finds no request, so the next attempt cannot post twice.
    do {
      try folder.remove(ExchangeFolder.requestName(id))
      try folder.remove(ExchangeFolder.resultName(id))
    } catch {
      return outcome == .shown ? outcome : .failed(category: "not_started")
    }
    return outcome
  }

  private func start(_ id: UUID, timeout: Duration) async throws -> NotifyOutcome {
    let opened = try await runner.run(
      ProcessSpec(
        executable: "/usr/bin/open", arguments: ["-n", "-g", "-j", "-a", paths.app, "--args", "--handle-request"],
        environment: [:], outputLimit: WakeLimits.childErrorBytes),
      timeout: WakeLimits.notifierTimeout)
    guard !opened.timedOut, opened.status == 0 else { return .failed(category: "not_started") }
    let result = "\(paths.exchange)/\(ExchangeFolder.resultName(id))"
    var waited = Duration.zero
    while !FileManager.default.fileExists(atPath: result) {
      guard waited < timeout else { return .failed(category: "not_started") }
      await pause(Self.step)
      waited += Self.step
    }
    let read = try folder.read(NotifierResult.self, from: ExchangeFolder.resultName(id))
    return read.outcome == .shown ? .shown : .failed(category: read.outcome.rawValue)
  }

  private static func milliseconds(_ date: Date) -> Int64 {
    Int64(date.timeIntervalSince1970 * 1000)
  }
}
