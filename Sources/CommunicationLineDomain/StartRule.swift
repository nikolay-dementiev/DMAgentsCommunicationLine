import Foundation

/// What a right to start allows. A new way to start an agent needs a new case, and its own rules.
public enum StartKind: String, Sendable, Equatable, CaseIterable {
  case wake
}

/// Whose letters a rule counts: those of one principal or of one family.
public enum StartSource: Sendable, Equatable {
  case principal(PrincipalID)
  case family(String)
}

/// The owner's statement that letters of a source may be a reason to start an agent. A send rule or
/// a read grant never says so.
public struct StartRule: Sendable, Equatable {
  public let id: Int64
  public let agent: PrincipalID
  public let source: StartSource
  public let kind: StartKind
  public let createdAt: Date
  public let revokedAt: Date?

  public init(
    id: Int64, agent: PrincipalID, source: StartSource, kind: StartKind, createdAt: Date,
    revokedAt: Date?
  ) {
    self.id = id
    self.agent = agent
    self.source = source
    self.kind = kind
    self.createdAt = createdAt
    self.revokedAt = revokedAt
  }
}
