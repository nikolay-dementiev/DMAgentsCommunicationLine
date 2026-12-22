import Foundation

public enum SetupChannel: String, Sendable {
  case commline, file
}

/// What the person chose, as the answers file says it, version 1.
public struct SetupAnswers: Equatable, Sendable {
  public struct Agent: Equatable, Sendable {
    public let name: String
    public let client: ClientID
    public let folder: String
    public let label: String?
    public let instructionFile: String?
    /// Whether its client gets the hook that tells it of mail when a turn ends.
    public let hook: Bool
  }

  public struct Group: Equatable, Sendable {
    public let name: String
    public let agents: [Agent]
  }

  public enum Target: Equatable, Sendable {
    case agent(String)
    case group(String)
  }

  public struct Read: Equatable, Sendable {
    public let reader: String
    public let target: Target

    public init(reader: String, target: Target) {
      self.reader = reader
      self.target = target
    }
  }

  public struct SendsAcross: Equatable, Sendable {
    public let fromGroup: String
    public let toGroup: String
  }

  public struct Mailbox: Equatable, Sendable {
    public enum Use: String, Sendable {
      case register, leave
    }

    public let path: String
    public let group: String
    public let use: Use
    /// The address of each agent in the headers of this file.
    public let roles: [String: String]
  }

  /// The agents of a registered mailbox that stay on it. With commline only the agents the file
  /// is said to have do; with no roles given, all of the group.
  func staying(on mailbox: Mailbox) -> [Agent] {
    let members = groups.first { $0.name == mailbox.group }?.agents ?? []
    return members.filter {
      channel == .file || mailbox.roles.isEmpty || mailbox.roles[$0.name] != nil
    }
  }

  public let channel: SetupChannel
  public let groups: [Group]
  public let reads: [Read]
  public let sendsAcross: [SendsAcross]
  public let mailboxes: [Mailbox]
  public let mailboxFolder: String?
  public let roundTrip: Bool
}

/// Why an answers file was refused (exit status 13): which field and why.
public struct AnswersRefusal: Error, Equatable, CustomStringConvertible, Sendable {
  public enum Code: String, Sendable {
    case invalid = "answers_invalid"
    case unknownField = "unknown_field"
    case nameRefused = "name_refused"
    case labelRefused = "label_refused"
    case unknownReference = "unknown_group_or_agent"
    case channelMixed = "channel_mixed"
    case cursorShared = "cursor_shared"
  }

  public let code: Code
  public let field: String
  public let reason: String

  public var description: String { "\(field): \(reason)" }

  public init(code: Code, field: String, reason: String) {
    self.code = code
    self.field = field
    self.reason = reason
  }
}

extension SetupAnswers {
  public static func parse(_ data: Data) throws -> SetupAnswers {
    try AnswersReader().answers(from: data)
  }
}
