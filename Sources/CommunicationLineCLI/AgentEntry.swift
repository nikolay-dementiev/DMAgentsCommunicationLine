import CommunicationLineWire
import Darwin
import Foundation

/// `commline` as one agent may run it outside the sandbox of its client: a rule of the client
/// allows this program together with its first four words, the store and the agent's key. So it is
/// a security boundary. It does the mail of that agent, reads no file but the key and writes none,
/// and it refuses a whole command line before it opens anything.
public struct AgentEntry {
  private struct Shape {
    var values: Set<String> = []
    var flags: Set<String> = []
    var positionals = 0
  }

  private struct ParsedLine {
    let store: String
    let key: String
    let command: String
    let rest: [String]
    let flags: Set<String>
  }

  private static let commands: [String: Shape] = [
    "send": Shape(values: ["--to", "--subject", "--body", "--mail-id"], flags: ["--json"]),
    "inbox": Shape(values: ["--after"], flags: ["--all", "--json"]),
    "read": Shape(flags: ["--json"], positionals: 1),
    "acknowledge": Shape(flags: ["--json"], positionals: 1),
    "wait": Shape(values: ["--timeout"], flags: ["--until-mail", "--json"]),
    "whoami": Shape(flags: ["--json"]),
  ]

  private static let usage = [
    "usage: commline-agent --store <folder> --token-file <agent key> <command>",
    "  send --to <principal id> --subject <text> --body <text> [--mail-id <uuid>]",
    "  inbox [--after <cursor> | --all]    read <message-id>    acknowledge <message-id>",
    "  wait [--timeout <seconds> | --until-mail]    whoami    every command takes --json",
  ]

  private let runner: CommandRunner

  public init(runner: CommandRunner) { self.runner = runner }

  public func run(_ arguments: [String]) -> Int32 {
    let report = FailureReport(
      asJSON: Invocation(arguments: arguments).jsonAsked, write: runner.standardError,
      encode: runner.encode)
    do {
      let line = try parse(arguments)
      let words = [line.command] + line.rest + ["--store", line.store, "--token-file", line.key]
      do {
        try runner.validate(Invocation(arguments: words))
      } catch let error as UsageError {
        throw refusal(error.message)
      }
      if let status = try refusedKey(of: line, report: report) { return status }
      return runner.run(words)
    } catch let failure as CommandFailure {
      return report.report(failure)
    } catch let error as TokenInputError {
      return report.report(CommandFailure(.tokenInput, runner.describe(error)))
    } catch {
      return report.report(CommandFailure(.commlineFailed, "\(error)"))
    }
  }

  private func parse(_ arguments: [String]) throws -> ParsedLine {
    guard arguments.count > 4, arguments[0] == "--store", arguments[2] == "--token-file",
      arguments[1].hasPrefix("/"), arguments[3].hasPrefix("/")
    else { throw refusal("the store and the agent key come first, both as absolute paths") }
    let command = arguments[4]
    guard let shape = Self.commands[command] else {
      throw refusal("this program does not run \"\(command)\"")
    }
    let rest = Array(arguments.dropFirst(5))
    var seen: Set<String> = []
    var positionals = 0
    var index = 0
    while index < rest.count {
      let word = rest[index]
      index += 1
      if shape.values.contains(word) || shape.flags.contains(word) {
        guard seen.insert(word).inserted else {
          throw refusal("\(word) is given twice")
        }
        if shape.values.contains(word) {
          guard index < rest.count else { throw refusal("\(word) needs a value") }
          index += 1
        }
      } else if word.hasPrefix("-") {
        throw refusal("\(command) does not take \(word)")
      } else {
        positionals += 1
      }
    }
    guard positionals == shape.positionals else {
      throw refusal("\(command) takes \(shape.positionals) word(s) besides its options")
    }
    return ParsedLine(
      store: arguments[1], key: arguments[3], command: command, rest: rest, flags: seen)
  }

  /// The key must lie in this store's folder of agent keys, and the service must say that it is
  /// the key of a principal: the owner's, the observer's and the starter's are refused. Returns
  /// the exit status when the command is not to run, and nil when the key is an agent's.
  private func refusedKey(of line: ParsedLine, report: FailureReport) throws -> Int32? {
    let waiting = line.flags.contains("--until-mail")
    if waiting, !runner.environment.directoryExists(line.store) {
      return runner.notInstalled(line.store, report)
    }
    let parent = (line.key as NSString).deletingLastPathComponent
    guard let folder = resolved(parent), let store = resolved(line.store),
      folder == store + "/agents"
    else {
      throw CommandFailure(
        .tokenInput, "the key is not in the folder of agent keys of this store")
    }
    // The reader refuses a link, a file of another user and a file others can read.
    let request = WireRequest(
      token: try runner.tokenReader.read(tokenFile: line.key), operation: "whoami")
    let socket = (line.store as NSString).appendingPathComponent(ServiceFiles.socketName)
    let notAnAgent = CommandFailure(.tokenInput, "this is not the key of an agent")
    guard waiting else {
      guard kind(of: try runner.exchange(request, socket: socket)) == "principal" else {
        throw notAnAgent
      }
      return nil
    }
    // A waiter goes on while the service is away, and so does the question before it.
    var isAgent = false
    let status = runner.askUntilOver(request, socket: socket, report: report) { response in
      if let failure = response.failure { return .over(report.report(CommandFailure(failure))) }
      guard let kind = kind(of: response.result) else { return .unexpected(response.result) }
      isAgent = kind == "principal"
      return .over(isAgent ? CommandExitStatus.success.rawValue : report.report(notAnAgent))
    }
    return isAgent ? nil : status
  }

  private func kind(of answer: WireValue?) -> String? {
    guard case .object(let fields)? = answer, case .string(let kind)? = fields["kind"] else {
      return nil
    }
    return kind
  }

  private func resolved(_ path: String) -> String? {
    guard let real = realpath(path, nil) else { return nil }
    defer { free(real) }
    return String(cString: real)
  }

  private func refusal(_ reason: String) -> CommandFailure {
    CommandFailure(.usage, reason, text: ["commline-agent: \(reason)"] + Self.usage)
  }
}
