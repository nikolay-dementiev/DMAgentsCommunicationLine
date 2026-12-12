import AgentMailDomain
import Foundation

/// A command line the user got wrong. Nothing was done; the exit status is 2.
public struct UsageError: Error, Equatable, CustomStringConvertible {
  public let message: String
  public init(_ message: String) { self.message = message }
  public var description: String { message }
}

public enum Command: Equatable, Sendable {
  case status
  case send(to: String, tag: String, subject: String, bodyFile: String)
  case resend(mailID: String)
  case inbox
  case read(key: String)
  case ack(key: String)
  case wait(running: Bool, pollSeconds: Double?)
}

public struct Invocation: Equatable, Sendable {
  public let agent: String
  public let json: Bool
  public let settingsDir: String?
  public let stateDir: String?
  public let channelTimeoutSeconds: Double
  public let command: Command
}

public enum ArgumentParser {
  public static func parse(_ arguments: [String], environment: [String: String]) throws
    -> Invocation
  {
    var agent: String?
    var json = false
    var settingsDir = environment["AGENT_MAIL_SETTINGS_DIR"].flatMap { $0.isEmpty ? nil : $0 }
    var stateDir = environment["AGENT_MAIL_STATE_DIR"].flatMap { $0.isEmpty ? nil : $0 }
    var timeout = 5.0
    var rest = arguments[...]

    while let next = rest.first, next.hasPrefix("--") {
      rest = rest.dropFirst()
      switch next {
      case "--json": json = true
      case "--as": agent = try value(of: next, &rest)
      case "--settings-dir": settingsDir = try value(of: next, &rest)
      case "--state-dir": stateDir = try value(of: next, &rest)
      case "--channel-timeout":
        timeout = try positiveNumber(of: next, try value(of: next, &rest))
      default: throw UsageError("unknown option \(next)")
      }
    }
    guard let name = agent else { throw UsageError("--as <name> is required") }
    guard !name.isEmpty, !name.contains("/"), !name.hasPrefix(".") else {
      throw UsageError("the agent name must not be empty, contain / or start with a dot")
    }
    guard let operation = rest.first else { throw UsageError("an operation is required") }
    rest = rest.dropFirst()
    let command = try parseCommand(operation, &rest)
    guard rest.isEmpty else { throw UsageError("unexpected argument \(rest.first ?? "")") }
    return Invocation(
      agent: name, json: json, settingsDir: settingsDir, stateDir: stateDir,
      channelTimeoutSeconds: timeout, command: command)
  }

  // MARK: - Operations

  private static func parseCommand(_ operation: String, _ rest: inout ArraySlice<String>) throws
    -> Command
  {
    switch operation {
    case "status": return .status
    case "inbox": return .inbox
    case "read": return .read(key: try positional("read", "<key>", &rest))
    case "ack": return .ack(key: try positional("ack", "<key>", &rest))
    case "resend": return .resend(mailID: try positional("resend", "<mail-id>", &rest))
    case "send": return try parseSend(&rest)
    case "wait": return try parseWait(&rest)
    default: throw UsageError("unknown operation \(operation)")
    }
  }

  private static func parseSend(_ rest: inout ArraySlice<String>) throws -> Command {
    var fields: [String: String] = [:]
    while let option = rest.first, option.hasPrefix("--") {
      rest = rest.dropFirst()
      guard ["--to", "--tag", "--subject", "--body-file"].contains(option) else {
        throw UsageError("unknown option \(option) for send")
      }
      guard fields[option] == nil else { throw UsageError("send takes \(option) only once") }
      fields[option] = try value(of: option, &rest)
    }
    for required in ["--to", "--tag", "--subject", "--body-file"] where fields[required] == nil {
      throw UsageError("send needs \(required)")
    }
    let tag = fields["--tag"] ?? ""
    let subject = fields["--subject"] ?? ""
    guard HeaderGrammar.isTag(tag) else { throw UsageError(HeaderGrammar.tagRule) }
    guard !subject.contains(where: \.isNewline) else {
      throw UsageError("the subject must be a single line")
    }
    return .send(
      to: fields["--to"] ?? "", tag: tag, subject: subject, bodyFile: fields["--body-file"] ?? "")
  }

  private static func parseWait(_ rest: inout ArraySlice<String>) throws -> Command {
    var running = false
    var poll: Double?
    while let option = rest.first, option.hasPrefix("--") {
      rest = rest.dropFirst()
      switch option {
      case "--running": running = true
      case "--poll-seconds": poll = try positiveNumber(of: option, try value(of: option, &rest))
      default: throw UsageError("unknown option \(option) for wait")
      }
    }
    return .wait(running: running, pollSeconds: poll)
  }

  // MARK: - Pieces

  private static func value(of option: String, _ rest: inout ArraySlice<String>) throws -> String {
    guard let next = rest.first else {
      throw UsageError("\(option) needs a value")
    }
    rest = rest.dropFirst()
    return next
  }

  private static func positional(
    _ operation: String, _ label: String, _ rest: inout ArraySlice<String>
  ) throws -> String {
    guard let next = rest.first, !next.hasPrefix("--") else {
      throw UsageError("\(operation) needs \(label)")
    }
    rest = rest.dropFirst()
    return next
  }

  private static func positiveNumber(of option: String, _ text: String) throws -> Double {
    guard let number = Double(text), number > 0, number.isFinite else {
      throw UsageError("\(option) needs a positive number, not \(text)")
    }
    return number
  }
}
