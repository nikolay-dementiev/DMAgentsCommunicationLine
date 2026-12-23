import AgentMailApplication
import AgentMailDomain
import AgentMailShared
import Foundation

/// What `mail-hook` does once its process is set up: run, answer, and keep a trace of an answer
/// that could not be given. The limits and the descriptor are arguments, so that the steps can be
/// proven without the clock of a hook event.
public enum HookProgram {
  public struct Limits: Sendable {
    let script: Duration
    let channel: Duration
    let presence: Duration

    public init(script: Duration, channel: Duration, presence: Duration) {
      self.script = script
      self.channel = channel
      self.presence = presence
    }
  }

  /// Returns the exit status. Complaints go to standard error.
  public static func run(
    _ arguments: [String], home: String, programs: String, runner: any ProcessRunner,
    limits: Limits, output: Int32, environment: [String: String],
    input: @Sendable () throws -> Data, commit: @Sendable () -> Bool
  ) async -> Int32 {
    let app = HookApp(
      home: home, programs: programs, runner: runner, scriptTimeout: limits.script,
      channelTimeout: limits.channel, presenceTimeout: limits.presence)
    let result = await app.run(
      arguments, environment: environment, input: input, commit: commit)
    say(result.complaints)
    let isStop = HookArguments.Command(rawValue: arguments.first ?? "")?.isHookEvent ?? false
    if let answer = result.output, !write(answer + Data("\n".utf8), to: output), isStop {
      HookApp.record("the answer could not be written; the turn is not forced", for: arguments)
    }
    return result.status
  }

  public static func say(_ lines: [String]) {
    for line in lines { _ = write(Data("mail-hook: \(line)\n".utf8), to: 2) }
  }

  /// False when the reader is gone or the descriptor cannot take it. Not `FileHandle`: it raises
  /// on a closed descriptor, and `stop` must still exit 0.
  private static func write(_ data: Data, to descriptor: Int32) -> Bool {
    var rest = data[...]
    while !rest.isEmpty {
      let count = rest.withUnsafeBytes { Darwin.write(descriptor, $0.baseAddress, $0.count) }
      if count < 0, errno == EINTR { continue }
      guard count > 0 else { return false }
      rest = rest.dropFirst(count)
    }
    return true
  }
}
