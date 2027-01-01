import AgentMailCommlineChannel
import AgentMailApplication
import AgentMailDomain
import Foundation

/// Reports what a session is doing to `commline`, on behalf of one hook run. A report that cannot
/// be made is logged once an hour and changes neither the answer nor the exit status.
final class PresenceTracker: @unchecked Sendable {
  private let app: HookApp
  private let arguments: HookArguments
  private let hook: HookInput
  private let binding: WakeBinding
  private let general: HookLog
  private let complaints: Complaints
  /// Known once the mail was counted; asked for otherwise.
  var channel: MailCounter.Reach?
  /// The address of the session's inbox socket. The variable with its token is never read.
  private let inbox: String?

  init(
    app: HookApp, arguments: HookArguments, hook: HookInput, binding: WakeBinding,
    general: HookLog, complaints: Complaints, environment: [String: String]
  ) {
    inbox =
      arguments.client == .claudeCode ? environment["CLAUDE_CODE_MESSAGING_SOCKET"] : nil
    self.app = app
    self.arguments = arguments
    self.hook = hook
    self.binding = binding
    self.general = general
    self.complaints = complaints
  }

  func report(_ moment: PresenceReport.Moment) async {
    let reach: MailCounter.Reach
    if ClientSpec.of(arguments.client).executableShapes.isEmpty {
      // Nothing can be reported, so the settings script is not asked either.
      reach = .fileOnly
    } else if let channel {
      reach = channel
    } else {
      reach = await app.counter(complaints).reach(binding)
      channel = reach
    }
    await app.send(
      moment, reach: reach, hook: hook, binding: binding, arguments: arguments, general: general,
      inbox: inbox)
  }
}

extension HookApp {
  /// The events other than the end of a turn: they print nothing, whatever happens.
  func presenceEvent(
    _ arguments: HookArguments, environment: [String: String],
    input: @Sendable () throws -> Data, complaints: Complaints
  ) async -> Result {
    let general = Self.general(arguments) { complaints.add($0) }
    let label = "\(arguments.client.rawValue) \(arguments.command.rawValue)"
    let hook: HookInput
    do {
      let event: HookEvent
      switch arguments.command {
      case .sessionStart: event = .sessionStart
      case .prompt: event = .prompt
      case .turnEnded: event = .turnEnded
      default: event = .sessionEnd
      }
      hook = try HookInput.event(input(), event: event, client: arguments.client)
    } catch {
      let ours =
        (error as? HookInput.Fault)?.description ?? (error as? BoundedInput.Fault)?.description
      general.record("\(label): \(ours ?? "the input cannot be read")")
      return Result()
    }
    let config: WakeConfig?
    do {
      config = try WakeConfigStore(path: arguments.config).load()
    } catch {
      general.record("\(label): wake.json is not usable: \(Self.stable(error))")
      return Result()
    }
    // A session start that follows a compaction of the context says nothing new: the turn that was
    // reported before it goes on.
    if hook.compaction { return Result() }
    guard let config else {
      general.record("\(label): \(arguments.config) does not exist")
      return Result()
    }
    guard let binding = config.binding(client: arguments.client, directory: hook.directory) else {
      if let above = config.binding(client: arguments.client, above: hook.directory) {
        general.record(
          "\(label): the session is below the folder bound to \(above.agent.name), not in it")
      }
      return Result()
    }
    let tracker = PresenceTracker(
      app: self, arguments: arguments, hook: hook, binding: binding, general: general,
      complaints: complaints, environment: environment)
    let moment: PresenceReport.Moment
    switch arguments.command {
    case .sessionStart: moment = .sessionStart
    case .prompt: moment = .prompt
    case .turnEnded: moment = .turnEnded
    default: moment = .sessionEnd
    }
    await tracker.report(moment)
    return Result()
  }

  func send(
    _ moment: PresenceReport.Moment, reach: MailCounter.Reach, hook: HookInput,
    binding: WakeBinding, arguments: HookArguments, general: HookLog, inbox: String?
  ) async {
    let label = "\(arguments.client.rawValue) presence \(binding.agent.name)"
    // Without a name to look for there is no process to find, and so no session to report.
    guard !ClientSpec.of(arguments.client).executableShapes.isEmpty else {
      switch moment {
      case .sessionStart, .prompt, .sessionEnd, .turnEnded:
        general.record("\(label) not reported: presence is not supported for this client")
      case .stopped, .stoppedAndForcedATurn: break
      }
      return
    }
    let channel: AgentSettings.CommlineChannel
    switch reach {
    case .fileOnly:
      // A stop of a file-only agent is the normal case and says nothing; the three events exist
      // only to report, so an entry for them that reports nothing is worth one line an hour.
      switch moment {
      case .sessionStart, .prompt, .sessionEnd, .turnEnded:
        general.record("\(label) not reported: the agent has no commline channel")
      case .stopped, .stoppedAndForcedATurn: break
      }
      return
    case .unusable(let reason):
      general.record("\(label) not reported: \(reason)")
      return
    case .commline(let value): channel = value
    }
    let pid = ClientProcessFinder.find(
      from: processID, client: arguments.client, ancestry: ancestry)
    let report = PresenceReport(
      moment: moment, client: arguments.client, sessionID: hook.sessionID, clientPID: pid,
      facts: hook.facts)
    guard let reportArguments = report.arguments else {
      general.record(
        "\(label) not reported: no process of the client was identified above the hook")
      return
    }
    var environment = ["PATH": "/usr/bin:/bin", "LC_ALL": "C"]
    // In the environment of the child and not among its arguments, which every account can read.
    if let inbox, report.moment != .sessionEnd {
      environment["CLAUDE_CODE_MESSAGING_SOCKET"] = inbox
    }
    do {
      let result = try await CommlineBinaryGuard(inner: runner).run(
        ProcessSpec(
          executable: channel.binary,
          arguments: ["--store", channel.store, "--token-file", channel.tokenFile]
            + reportArguments,
          environment: environment, outputLimit: 4096),
        timeout: presenceTimeout)
      if result.timedOut {
        general.record("\(label) not reported: the report ran out of time")
      } else if result.status != 0 {
        general.record(
          "\(label) not reported: commline answered with status \(result.status)"
            + Self.firstLine(of: result.stderr))
      }
    } catch {
      general.record("\(label) not reported: \(Self.stable(error))")
    }
  }

  /// The first line of what `commline` said, printable and short, so that causes do not look alike.
  private static func firstLine(of data: Data) -> String {
    let text = String(decoding: data, as: UTF8.self).split(separator: "\n").first.map(String.init)
    let kept = (text ?? "").unicodeScalars.filter { $0.value >= 0x20 && $0.value < 0x7F }
    let line = String(String.UnicodeScalarView(kept).prefix(100))
    return line.isEmpty ? "" : ": \(line)"
  }
}
