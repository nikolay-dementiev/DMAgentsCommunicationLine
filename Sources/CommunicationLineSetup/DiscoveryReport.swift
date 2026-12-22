import Foundation

/// Something that was found but could not be understood, with the reason. A thing listed here is
/// never reported as absent.
public struct UnknownFinding: Equatable, Sendable {
  public let path: String
  public let why: String

  public init(path: String, why: String) {
    self.path = path
    self.why = why
  }
}

public struct PlatformFinding: Equatable, Sendable {
  public static let minimumMajorVersion = 26

  public let os: String
  public let supported: Bool
}

public struct CommlineFinding: Equatable, Sendable {
  public enum State: String, Sendable {
    case running, stopped, absent, unknown
    /// launchd holds one commline for an account, and this one belongs to another home.
    case otherHome = "other_home"
  }

  public let state: State
  public let binary: String?
  public let store: String?
  /// Nil when it could not be found out.
  public let ownerTokenPresent: Bool?
}

public struct MailAgentFinding: Equatable, Sendable {
  public let name: String
  public let family: String
  public let mode: String
  /// Nil for an agent with no file mailbox.
  public let mailbox: String?
  /// The address on that mailbox, and where the agent keeps its read position. The plan checks
  /// them; the discover document does not print them.
  public let role: String?
  public let stateFolder: String?

  public init(
    name: String, family: String, mode: String, mailbox: String?, role: String? = nil,
    stateFolder: String? = nil
  ) {
    self.name = name
    self.family = family
    self.mode = mode
    self.mailbox = mailbox
    self.role = role
    self.stateFolder = stateFolder
  }
}

public struct MailKitFinding: Equatable, Sendable {
  public enum State: String, Sendable {
    case absent, present, unknown
  }

  public enum Master: String, Sendable {
    case absent, readable, invalid, unknown
    case unknownVersion = "unknown_version"
  }

  public let state: State
  public let master: Master
  /// Sorted by name; empty unless the master is readable.
  public let agents: [MailAgentFinding]
  /// The master the mail programs use. The discover document does not print it.
  public let masterPath: String
}

public struct InstructionFile: Equatable, Sendable {
  public enum Scope: String, Sendable {
    case user, project
  }

  public let path: String
  public let scope: Scope
  public let bytes: Int
  public let hasMailBlock: Bool
  public let inGitRepository: Bool
}

public struct ClientFinding: Equatable, Sendable {
  public enum State: String, Sendable {
    case found, unknown
    case notFound = "not_found"
  }

  public let id: ClientID
  public let state: State
  public let files: [InstructionFile]
}

public struct MailboxFinding: Equatable, Sendable {
  public enum Format: String, Sendable {
    case supported, unsupported
    case supportedWithUnparsed = "supported_with_unparsed"
  }

  public let path: String
  public let format: Format
  /// Why the format is unsupported; nil otherwise.
  public let reason: String?
  public let addresses: [String]
  public let entries: Int
  /// The agents of the mail master that use this file.
  public let agents: [String]
}

/// What `setup discover` was asked to look at, besides the home.
public struct DiscoveryRequest: Sendable {
  public let projects: [URL]
  public let mailboxes: [URL]

  public init(projects: [URL] = [], mailboxes: [URL] = []) {
    self.projects = projects
    self.mailboxes = mailboxes
  }
}

/// What `setup discover` found, version 1.
public struct DiscoveryReport: Equatable, Sendable {
  public static let version = 1

  public let platform: PlatformFinding
  public let commline: CommlineFinding
  public let mailKit: MailKitFinding
  public let clients: [ClientFinding]
  /// Project instruction files that several clients read, so they belong to none.
  public let sharedFiles: [InstructionFile]
  public let mailboxes: [MailboxFinding]
  /// True when a bound stopped the walk, so that not found does not mean not there.
  public let truncated: Bool
  public let unknown: [UnknownFinding]
}
