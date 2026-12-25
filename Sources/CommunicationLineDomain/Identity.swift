/// The identity of a principal. It never changes after the principal is created.
public struct PrincipalID: Hashable, Sendable {
  public let rawValue: String

  public init(_ rawValue: String) {
    self.rawValue = rawValue
  }
}

/// An agent identity. The id, the family and the role are fixed when it is created; only the
/// enabled flag changes, and only through an owner operation. The role is a free label: it gives no
/// right, and reading another agent's mail takes a grant.
public struct Principal: Equatable, Sendable {
  public let id: PrincipalID
  public let family: String
  public let role: String?
  public let displayName: String
  public let isEnabled: Bool

  public init(
    id: PrincipalID, family: String, role: String?, displayName: String, isEnabled: Bool
  ) {
    self.id = id
    self.family = family
    self.role = role
    self.displayName = displayName
    self.isEnabled = isEnabled
  }
}

/// Who a valid token belongs to.
public enum AuthenticatedActor: Equatable, Sendable {
  case owner
  /// The read-only credential of a program that watches the service. It is not a principal.
  case observer
  /// The credential of the program that may start agents. It is not a principal.
  case starter
  case principal(Principal)
}

/// A credential of a program, which is no principal. At most one of each kind is live.
public enum ProgramCredentialKind: String, Equatable, Sendable, CaseIterable {
  case observer
  case starter
}
