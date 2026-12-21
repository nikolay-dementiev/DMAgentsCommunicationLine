import AgentMailAdapters
import AgentMailCommlineChannel
import AgentMailShared
import AgentMailApplication
import AgentMailDomain
import Foundation

/// Which unhandled items wait for the agent of a binding. It acknowledges nothing and moves no
/// cursor. Whatever leaves a doubt about an item being handled, or about whose mail this is,
/// is a skip.
public struct MailCounter: Sendable {
  public struct Waiting: Sendable {
    /// One sender-qualified identity per item; never mail text.
    public let keys: [String]
    /// Channels that did not answer.
    public let degraded: [String]
    /// Lines of the ledger of handled mail that could not be read.
    public let unreadableLines: Int
    public let stateDir: String
    /// Nil for a commline entry, which has no settings script.
    public let settingsDir: String?
    /// The agent's commline channel, when it has one: presence is reported through it.
    public let commline: AgentSettings.CommlineChannel?
  }

  /// Where an agent's commline channel is, or why it has none for the hook.
  public enum Reach: Sendable, Equatable {
    case commline(AgentSettings.CommlineChannel)
    /// A file-only agent: nothing is reported for it.
    case fileOnly
    case unusable(String)
  }

  public enum Outcome: Sendable {
    case waiting(Waiting)
    case skipped(String)
  }

  private let home: String
  private let runner: any ProcessRunner
  private let scriptTimeout: Duration
  private let channelTimeout: Duration
  private let complain: @Sendable (String) -> Void

  public init(
    home: String, runner: any ProcessRunner, scriptTimeout: Duration = HookLimits.scriptTimeout,
    channelTimeout: Duration = HookLimits.channelTimeout,
    complain: @escaping @Sendable (String) -> Void
  ) {
    self.scriptTimeout = scriptTimeout
    self.channelTimeout = channelTimeout
    self.home = home
    self.runner = runner
    self.complain = complain
  }

  /// The commline channel of an agent, for the events that report presence. A facade agent's
  /// settings are read from the script, as for a count.
  public func reach(_ binding: WakeBinding) async -> Reach {
    switch binding.agent {
    case .commline(_, let binary, let store, let tokenFile, _):
      return .commline(
        AgentSettings.CommlineChannel(
          binary: binary, store: store, principalID: "", tokenFile: tokenFile))
    case .facade(let name, let settingsDir, let stateDir):
      let bootstrap = stateDir ?? "\(home)/.local/state/agent-mail/\(name)"
      if let reason = Self.unfit(stateDir: bootstrap) { return .unusable(reason) }
      let request = AgentStackLoader.Request(
        agent: name, home: home, settingsDir: settingsDir, stateDir: stateDir, operation: "hook",
        scriptTimeout: scriptTimeout, channelTimeout: channelTimeout,
        commlinePageLimit: 1, strictCursor: true)
      switch await AgentStackLoader(runner: runner, complain: complain).load(request) {
      case .untrustedState(let reason): return .unusable(reason)
      case .noSettings(let reason, _): return .unusable("no settings: \(reason)")
      case .loaded(let loaded):
        guard loaded.resolution.source == .script else {
          return .unusable("the settings did not come from the script")
        }
        return loaded.settings.commline.map { .commline($0) } ?? .fileOnly
      }
    }
  }

  public func count(_ binding: WakeBinding) async -> Outcome {
    switch binding.agent {
    case .facade(let name, let settingsDir, let stateDir):
      return await facade(name: name, settingsDir: settingsDir, stateDir: stateDir)
    case .commline(_, let binary, let store, let tokenFile, let stateDir):
      let settings = AgentSettings(
        agent: binding.agent.name, family: "-", mode: .commline, stateDir: stateDir, file: nil,
        commline: .init(binary: binary, store: store, principalID: "", tokenFile: tokenFile),
        peers: [])
      return await commline(settings)
    }
  }

  private func facade(name: String, settingsDir: String?, stateDir: String?) async -> Outcome {
    // The loader writes into the bootstrap folder before it knows anything else.
    let bootstrap = stateDir ?? "\(home)/.local/state/agent-mail/\(name)"
    if let reason = Self.unfit(stateDir: bootstrap) { return .skipped(reason) }
    let loader = AgentStackLoader(runner: runner, complain: complain)
    let request = AgentStackLoader.Request(
      agent: name, home: home, settingsDir: settingsDir, stateDir: stateDir, operation: "hook",
      scriptTimeout: scriptTimeout, channelTimeout: channelTimeout,
      commlinePageLimit: 1, strictCursor: true)
    switch await loader.load(request) {
    case .untrustedState(let reason):
      return .skipped(reason)
    case .noSettings(let reason, _):
      return .skipped("no settings: \(reason)")
    case .loaded(let loaded):
      guard loaded.resolution.source == .script else {
        let cause = loaded.resolution.fallbackReason.map { ": \($0)" } ?? ""
        return .skipped("the settings did not come from the script\(cause)")
      }
      if let mailbox = loaded.settings.file?.mailbox,
        let reason = Self.unfit(mailbox, limit: HookLimits.mailboxBytes)
      {
        return .skipped(reason)
      }
      return await peek(
        loaded.stack, stateDir: loaded.settings.stateDir, settingsDir: loaded.settingsDir,
        commline: loaded.settings.commline)
    }
  }

  private func commline(_ settings: AgentSettings) async -> Outcome {
    if let reason = Self.unfit(stateDir: settings.stateDir) { return .skipped(reason) }
    let events = JSONLEventLog(
      path: "\(settings.stateDir)/events.jsonl", op: "hook", complain: complain)
    let stack = ChannelSetBuilder(
      runner: runner, timeout: channelTimeout, commlinePageLimit: 1, complain: complain
    ).build(settings: settings, events: events, routeOverride: nil)
    return await peek(
      stack, stateDir: settings.stateDir, settingsDir: nil, commline: settings.commline)
  }

  private func peek(
    _ stack: ChannelStack, stateDir: String, settingsDir: String?,
    commline: AgentSettings.CommlineChannel?
  ) async -> Outcome {
    if let reason = Self.unfit(stateDir: stateDir) { return .skipped(reason) }
    // Counted as `agent-mail inbox` counts: a torn line stays for good and must not end the hook.
    let ledger = stack.ledger.snapshot()
    if let reason = ledger.unreadableReason { return .skipped(reason) }
    let report = await stack.set.peek()
    return .waiting(
      Waiting(
        keys: report.items.map(\.key.qualified), degraded: report.degraded.map(\.reason),
        unreadableLines: ledger.unreadableLines,
        stateDir: stateDir, settingsDir: settingsDir, commline: commline))
  }

  /// Why the files in a state folder cannot be used within the limits of the hook.
  private static func unfit(stateDir: String) -> String? {
    AgentStackLoader.refusal(ofStateFolder: stateDir)
      ?? unfit("\(stateDir)/events.jsonl", limit: nil)
      ?? unfit("\(stateDir)/ledger.jsonl", limit: HookLimits.ledgerBytes)
  }

  /// A file that is there must be a regular one, and not larger than the limit: a pipe would be
  /// waited for.
  private static func unfit(_ path: String, limit: Int?) -> String? {
    var info = stat()
    guard lstat(path, &info) == 0 else {
      return errno == ENOENT ? nil : "\(path) cannot be examined (errno \(errno))"
    }
    guard info.st_mode & S_IFMT == S_IFREG else { return "\(path) is not a regular file" }
    if let limit, info.st_size > limit { return "\(path) is over \(limit) bytes" }
    return nil
  }
}
