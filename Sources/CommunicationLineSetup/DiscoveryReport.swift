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

/// What `setup discover` found, version 1.
public struct DiscoveryReport: Equatable, Sendable {
  public static let version = 1

  public let platform: PlatformFinding
  public let commline: CommlineFinding
  public let unknown: [UnknownFinding]
}
