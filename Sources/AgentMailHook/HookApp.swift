import AgentMailAdapters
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

  public init(home: String, programs: String, runner: any ProcessRunner) {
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
      return Result(output: Data("mail-hook \(AgentMailVersion.current)".utf8))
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
      // The only variable that is read, and it can only turn blocking off.
      if environment["AGENT_MAIL_HOOK"] == "off" { return Result() }
      result = await stop(parsed, input: input, commit: commit, complaints: complaints)
    case .check: result = await check(parsed, complaints: complaints)
    case .bind: result = await bind(parsed, complaints: complaints)
    case .unbind: result = unbind(parsed)
    }
    result.complaints += complaints.all
    return result
  }

  func counter(_ complaints: Complaints) -> MailCounter {
    MailCounter(home: home, runner: runner) { complaints.add($0) }
  }

  // MARK: - stop

  private func stop(
    _ arguments: HookArguments, input: @Sendable () throws -> Data, commit: @Sendable () -> Bool,
    complaints: Complaints
  ) async -> Result {
    let folder = (arguments.config as NSString).deletingLastPathComponent
    let general = HookLog(path: "\(folder)/hook-events.jsonl") { complaints.add($0) }
    func skip(_ reason: String) -> Result {
      general.record("\(arguments.client.rawValue) stop: \(reason)")
      return Result()
    }
    let hook: HookInput
    do {
      hook = try HookInput.stop(input(), client: arguments.client)
    } catch {
      // A parser's own message may quote the input.
      return skip((error as? HookInput.Fault)?.description ?? "the input cannot be read")
    }
    let config: WakeConfig?
    do {
      config = try WakeConfigStore(path: arguments.config).load()
    } catch {
      complaints.add("\(arguments.config) is not usable: \(Self.short(error))")
      return skip("wake.json is not usable")
    }
    guard let binding = config?.binding(client: arguments.client, directory: hook.directory),
      !hook.stopHookActive
    else { return Result() }

    let waiting: MailCounter.Waiting
    switch await counter(complaints).count(binding) {
    case .skipped(let reason): return skip(reason)
    case .waiting(let value): waiting = value
    }
    if !waiting.degraded.isEmpty {
      general.record("counted without a channel: \(waiting.degraded.joined(separator: "; "))")
    }
    guard !waiting.keys.isEmpty else { return Result() }
    let output: Data
    do {
      output = try WakeText.output(reason: reason(for: binding, waiting, complaints: complaints))
      guard commit() else { return skip("no time left") }
      let store = HookStateStore(stateDir: waiting.stateDir, client: arguments.client) {
        complaints.add($0)
      }
      switch try store.claim(
        session: hook.sessionID, binding: "\(binding.folder)\n\(binding.agent.name)",
        keys: waiting.keys)
      {
      case .block: break
      case .nothingNew: return Result()
      case .ceiling:
        HookLog(path: "\(waiting.stateDir)/events.jsonl") { complaints.add($0) }
          .record("the ceiling of forced turns is reached")
        return Result()
      }
    } catch {
      complaints.add("the hook state is not usable: \(error)")
      return skip("the hook state is not usable")
    }
    return Result(output: output)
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
        count: waiting.keys.count, name: name, program: binary, store: store,
        tokenFile: tokenFile, askForWaiter: wakes)
    }
  }

  /// A decoding error carries the whole context; one line of it is enough.
  static func short(_ error: any Error) -> String {
    String("\(error)".prefix(300))
  }
}
