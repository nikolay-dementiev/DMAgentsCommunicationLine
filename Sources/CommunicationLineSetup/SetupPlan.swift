import CommunicationLineWire
import Foundation

/// The rights the store already holds, as `grant list` and `rule list` say them.
public struct ExistingAccess: Equatable, Sendable {
  public struct Grant: Equatable, Sendable {
    public let readerKind: String
    public let reader: String
    public let targetKind: String
    public let target: String?
    /// The family of a principal that is the target.
    public let targetFamily: String?

    public init(
      readerKind: String, reader: String, targetKind: String, target: String?,
      targetFamily: String? = nil
    ) {
      self.targetFamily = targetFamily
      self.readerKind = readerKind
      self.reader = reader
      self.targetKind = targetKind
      self.target = target
    }
  }

  public struct Rule: Equatable, Sendable {
    public let from: String
    public let to: String

    public init(from: String, to: String) {
      self.from = from
      self.to = to
    }
  }

  /// An enabled principal of the store.
  public struct Member: Hashable, Sendable {
    public let family: String
    public let name: String

    public init(family: String, name: String) {
      self.family = family
      self.name = name
    }
  }

  public let grants: [Grant]
  public let rules: [Rule]
  public let members: [Member]

  public init(grants: [Grant] = [], rules: [Rule] = [], members: [Member] = []) {
    self.members = members
    self.grants = grants
    self.rules = rules
  }
}

/// A check the machine did not pass (exit status 14).
public struct CheckFailure: Equatable, Sendable {
  public enum Code: String, Sendable {
    case platformUnsupported = "platform_unsupported"
    case commlineUnreadable = "commline_unreadable"
    case masterUnreadable = "master_unreadable"
    case agentExists = "agent_exists"
    case mailboxUnsupported = "mailbox_unsupported"
    case mailboxOfAnotherGroup = "mailbox_of_another_group"
    case roleTaken = "role_taken"
    case stateFolderTaken = "state_dir_taken"
    case mailboxNamedTwice = "mailbox_named_twice"
    case commandFileExists = "command_file_exists"
    case instructionFileLinked = "instruction_file_linked"
    case instructionFileShared = "instruction_file_shared"
    case discoveryTruncated = "discovery_truncated"
    case mailboxFolderNeeded = "mailbox_folder_needed"
    case planFileExists = "plan_file_exists"
  }

  public let code: Code
  public let field: String
  public let reason: String

  public init(code: Code, field: String, reason: String) {
    self.code = code
    self.field = field
    self.reason = reason
  }
}

public struct PlanRefused: Error, Equatable, Sendable {
  public let failures: [CheckFailure]

  public init(failures: [CheckFailure]) {
    self.failures = failures
  }
}

/// What `setup apply` will do, version 1.
public struct SetupPlan: Equatable, Sendable {
  public struct Write: Equatable, Sendable {
    public let path: String
    /// The hash of the file as it is now; nil when there is none.
    public let before: String?

    public init(path: String, before: String?) {
      self.path = path
      self.before = before
    }
  }

  public struct Step: Equatable, Sendable {
    public let program: String
    public let arguments: [String]
    public let writes: [Write]
    /// The folders the step may add files to whose names are not known before it runs.
    public let createsIn: [String]

    public init(program: String, arguments: [String], writes: [Write], createsIn: [String] = []) {
      self.program = program
      self.arguments = arguments
      self.writes = writes
      self.createsIn = createsIn
    }
  }

  /// A file of the person that `setup link` adds to. `apply` does not touch it.
  public struct Link: Equatable, Sendable {
    public enum Kind: String, Sendable {
      case instruction
    }

    public let agent: String
    public let kind: Kind
    public let path: String
    /// The hash of the file as it is now; nil when there is none.
    public let before: String?

    public init(agent: String, kind: Kind, path: String, before: String?) {
      self.agent = agent
      self.kind = kind
      self.path = path
      self.before = before
    }
  }

  public struct Access: Equatable, Hashable, Sendable {
    public enum Kind: String, Sendable {
      case grant
      case sendRule = "send_rule"
      case mailboxReader = "mailbox_reader"
    }

    public let kind: Kind
    public let who: String
    public let whose: String
    /// The field of the answers that asks for it, or `existing`.
    public let source: String

    public init(kind: Kind, who: String, whose: String, source: String) {
      self.kind = kind
      self.who = who
      self.whose = whose
      self.source = source
    }
  }

  /// The text of the answers file, from which the plan can be made again.
  public let answers: String
  public let answersSHA256: String
  public let platform: PlatformFinding
  public let commline: CommlineFinding.State
  /// Nil when there is no mail master.
  public let masterSHA256: String?
  public let steps: [Step]
  public let links: [Link]
  public let access: [Access]
  public let notes: [String]
  public let commandsForYou: [String]
}
