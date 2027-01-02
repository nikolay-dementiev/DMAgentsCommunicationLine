import AgentMailShared
import AgentMailApplication
import AgentMailDomain
import Foundation

/// The commands of `mail-hook`, with everything the process gives them handed in.
public struct HookApp: Sendable {
  public struct Result: Sendable {
    public var status: Int32 = 0
    /// What goes to standard output, without a newline.
    public var output: Data?
    public var complaints: [String] = []
  }

  let home: String
  /// The folder of the installed mail programs, where `agent-mail` is.
  let programs: String
  let runner: any ProcessRunner
  let scriptTimeout: Duration
  let channelTimeout: Duration
  let presenceTimeout: Duration
  let personTimeout: Duration
  let ancestry: any ProcessAncestry
  /// The hook's own process: the walk to the client starts at its parent.
  let processID: Int32

  public init(
    home: String, programs: String, runner: any ProcessRunner,
    scriptTimeout: Duration = HookLimits.scriptTimeout,
    channelTimeout: Duration = HookLimits.channelTimeout,
    presenceTimeout: Duration = HookLimits.presenceTimeout,
    personTimeout: Duration = HookLimits.personTimeout,
    ancestry: any ProcessAncestry = SystemProcessAncestry(), processID: Int32 = getpid()
  ) {
    self.presenceTimeout = presenceTimeout
    self.personTimeout = personTimeout
    self.ancestry = ancestry
    self.processID = processID
    self.scriptTimeout = scriptTimeout
    self.channelTimeout = channelTimeout
    self.home = home
    self.programs = programs
    self.runner = runner
  }

  /// `commit` is asked once, before a turn is recorded as forced: false means there is no time
  /// left to say it.
  public func run(
    _ arguments: [String], environment: [String: String],
    input: @Sendable () throws -> Data, commit: @Sendable () -> Bool
  ) async -> Result {
    if arguments == ["--version"] {
      return Result(output: Data(AgentMailVersion.current.utf8))
    }
    let parsed: HookArguments
    do {
      parsed = try HookArguments.parse(arguments)
    } catch {
      return Result(status: 1, complaints: ["\(error)"])
    }
    let complaints = Complaints()
    var result: Result
    switch parsed.command {
    case .stop:
      // It can only turn blocking off.
      if environment["AGENT_MAIL_HOOK"] == "off" { return Result() }
      result = await stop(
        parsed, environment: environment, input: input, commit: commit, complaints: complaints)
    case .sessionStart, .prompt, .sessionEnd, .turnEnded:
      if environment["AGENT_MAIL_HOOK"] == "off" { return Result() }
      result = await presenceEvent(
        parsed, environment: environment, input: input, complaints: complaints)
    case .check: result = await check(parsed, complaints: complaints)
    case .bind: result = await bind(parsed, complaints: complaints)
    case .unbind: result = unbind(parsed)
    }
    result.complaints += complaints.all
    return result
  }

  func counter(_ complaints: Complaints) -> MailCounter {
    MailCounter(
      home: home, runner: runner, scriptTimeout: scriptTimeout, channelTimeout: channelTimeout
    ) { complaints.add($0) }
  }

  /// For a command that a person waits for, which no hook deadline bounds.
  func patientCounter(_ complaints: Complaints) -> MailCounter {
    MailCounter(
      home: home, runner: runner, scriptTimeout: personTimeout, channelTimeout: personTimeout
    ) { complaints.add($0) }
  }

  // MARK: - stop

  /// Leaves the reason a turn was not forced in the log beside the configuration, for the caller
  /// that can no longer run the command: the deadline passed, or the answer was not taken.
  public static func record(_ reason: String, for arguments: [String]) {
    do {
      let parsed = try HookArguments.parse(arguments)
      // This is the last thing the process does: a failure to log has nowhere else to go.
      general(parsed) { complain($0) }
        .record("\(parsed.client.rawValue) \(parsed.command.rawValue): \(reason)")
    } catch {
      complain("\(reason); \(error)")
    }
  }

  /// Not `FileHandle`: it raises on a closed descriptor, and `stop` must still exit 0.
  private static func complain(_ text: String) {
    let line = Array("mail-hook: \(text)\n".utf8)
    // A standard error that cannot take it leaves nobody to tell.
    _ = line.withUnsafeBytes { Darwin.write(2, $0.baseAddress, $0.count) }
  }

  static func general(
    _ arguments: HookArguments, complain: @escaping @Sendable (String) -> Void
  ) -> HookLog {
    let folder = (arguments.config as NSString).deletingLastPathComponent
    return HookLog(path: "\(folder)/hook-events.jsonl", complain: complain)
  }

  private func stop(
    _ arguments: HookArguments, environment: [String: String],
    input: @Sendable () throws -> Data, commit: @Sendable () -> Bool, complaints: Complaints
  ) async -> Result {
    let general = Self.general(arguments) { complaints.add($0) }
    var agent = ""
    func skip(_ reason: String) -> Result {
      general.record("\(arguments.client.rawValue) stop\(agent): \(reason)")
      return Result()
    }
    let hook: HookInput
    do {
      hook = try HookInput.stop(input(), client: arguments.client)
    } catch {
      // A parser's own message may quote the input; ours do not.
      let ours =
        (error as? HookInput.Fault)?.description ?? (error as? BoundedInput.Fault)?.description
      return skip(ours ?? "the input cannot be read")
    }
    let config: WakeConfig?
    do {
      config = try WakeConfigStore(path: arguments.config).load()
    } catch {
      complaints.add("\(arguments.config) is not usable: \(Self.short(error))")
      return skip("wake.json is not usable: \(Self.stable(error))")
    }
    guard let config else { return skip("\(arguments.config) does not exist") }
    guard let binding = config.binding(client: arguments.client, directory: hook.directory) else {
      guard let above = config.binding(client: arguments.client, above: hook.directory) else {
        return Result()
      }
      return skip("the session is below the folder bound to \(above.agent.name), not in it")
    }
    agent = " \(binding.agent.name)"
    let tracker = PresenceTracker(
      app: self, arguments: arguments, hook: hook, binding: binding, general: general,
      complaints: complaints, environment: environment)
    switch hook.stopHookActive {
    case true?:
      await tracker.report(.stopped)
      return Result()
    case nil:
      await tracker.report(.stopped)
      return skip("stop_hook_active is missing or not a boolean")
    case false?: break
    }

    func decide() async -> Result {
      let waiting: MailCounter.Waiting
      switch await counter(complaints).count(binding) {
      case .skipped(let reason): return skip(reason)
      case .waiting(let value):
        waiting = value
        tracker.channel = value.commline.map { .commline($0) } ?? .fileOnly
      }
      if !waiting.degraded.isEmpty {
        general.record(
          "\(binding.agent.name) counted without a channel: \(waiting.degraded.joined(separator: "; "))"
        )
      }
      if let note = Self.ledgerNote(waiting) { general.record("\(binding.agent.name): \(note)") }
      guard !waiting.keys.isEmpty else { return Result() }
      let output: Data
      do {
        output = try WakeText.output(reason: reason(for: binding, waiting, complaints: complaints))
        let store = HookStateStore(stateDir: waiting.stateDir, client: arguments.client) {
          complaints.add($0)
        }
        let owner = "\(binding.folder)\n\(binding.agent.name)"
        // Asked first, so that a turn that will not be forced costs one report, not two: the
        // claim below stays the only decision that forces one.
        switch try store.preview(session: hook.sessionID, binding: owner, keys: waiting.keys) {
        case .block: break
        case .nothingNew: return Result()
        case .ceiling:
          HookLog(path: "\(waiting.stateDir)/events.jsonl") { complaints.add($0) }
            .record("the ceiling of forced turns is reached")
          return Result()
        }
        await tracker.report(.stoppedAndForcedATurn)
        guard commit() else { return skip("no time left, the session stays busy") }
        switch try store.claim(session: hook.sessionID, binding: owner, keys: waiting.keys) {
        case .block: break
        case .nothingNew: return Result()
        case .ceiling:
          HookLog(path: "\(waiting.stateDir)/events.jsonl") { complaints.add($0) }
            .record("the ceiling of forced turns is reached")
          return Result()
        }
      } catch {
        complaints.add("the hook state is not usable: \(error)")
        return skip("the hook state is not usable: \(Self.stable(error))")
      }
      return Result(output: output)
    }
    let result = await decide()
    // The turn ended without being forced, or the claim was refused after a busy report.
    if result.output == nil { await tracker.report(.stopped) }
    return result
  }

  static func ledgerNote(_ waiting: MailCounter.Waiting) -> String? {
    waiting.unreadableLines == 0
      ? nil
      : "the ledger of handled mail has \(waiting.unreadableLines) line(s) that cannot be read"
  }

  private func reason(
    for binding: WakeBinding, _ waiting: MailCounter.Waiting, complaints: Complaints
  ) -> String {
    let wakes = ClientSpec.of(binding.client).wakesOnBackgroundCommand
    switch binding.agent {
    case .facade(let name, _, let stateDir):
      var ask = false
      if wakes {
        do {
          ask = try !FlockWaiterLock(path: "\(waiting.stateDir)/waiter.lock").isHeld()
        } catch {
          complaints.add("cannot tell whether a waiter runs: \(error)")
        }
      }
      return WakeText.facade(
        count: waiting.keys.count, name: name, program: "\(programs)/agent-mail",
        settingsDir: waiting.settingsDir ?? "\(home)/.config/agent-mail", stateDir: stateDir,
        askForWaiter: ask)
    case .commline(let name, let binary, let store, let tokenFile, _):
      return WakeText.commline(
        count: waiting.keys.count, name: name, program: binding.agentEntry ?? binary,
        store: store, tokenFile: tokenFile, askForWaiter: wakes,
        commandStandsAlone: binding.agentEntry != nil)
    }
  }

  /// The same cause has to read the same each time, or it is logged on every turn: a temporary
  /// file name has a process and a random id in it.
  static func stable(_ error: any Error) -> String {
    short(error).replacingOccurrences(
      of: "[0-9]*[-.]?[0-9A-Fa-f]{8}(-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}", with: "*",
      options: .regularExpression)
  }

  /// A decoding error carries the whole context; one line of it is enough.
  static func short(_ error: any Error) -> String {
    String("\(error)".prefix(300))
  }
}
