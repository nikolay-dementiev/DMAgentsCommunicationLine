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

  public init(name: String, family: String, mode: String, mailbox: String?) {
    self.name = name
    self.family = family
    self.mode = mode
    self.mailbox = mailbox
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
}

public struct InstructionFile: Equatable, Sendable {
  public enum Scope: String, Sendable {
    case user, project
  }

  public let path: String
  public let scope: Scope
  public let bytes: Int
  public let hasMailBlock: Bool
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

/// What `setup discover` found, version 1.
public struct DiscoveryReport: Equatable, Sendable {
  public static let version = 1

  public let platform: PlatformFinding
  public let commline: CommlineFinding
  public let mailKit: MailKitFinding
  public let clients: [ClientFinding]
  public let unknown: [UnknownFinding]
}
