import CommunicationLineDomain
import Foundation

/// Why a change of the rights to start was refused. Nothing is stored when one of these is thrown.
public enum StartRuleError: Error, Equatable {
  case unsupportedKind(String)
  case ownSource
  case unknownRule(Int64)
}

/// What the rights to start need from persistence.
public protocol StartRuleStore {
  /// Answers the id of the live rule of this agent, source and kind, and makes it only when there is
  /// none. A new rule counts the letters stored after this moment.
  func add(agent: PrincipalID, source: StartSource, kind: StartKind, at instant: Date) throws
    -> Int64
  /// Revoking a revoked rule changes nothing.
  func revoke(id: Int64, at instant: Date) throws
  /// Every rule, revoked ones too, or with `agent` only those of that agent.
  func rules(agent: PrincipalID?) throws -> [StartRule]
  func hasPrincipals(inFamily family: String) throws -> Bool
}

/// The owner's rules of who may be started by whose letters. Owner only.
public struct StartRuleService {
  private let rules: any StartRuleStore
  private let principals: any IdentityStore
  private let authenticator: any Authenticating
  private let clock: any WallClock

  public init(
    rules: any StartRuleStore, principals: any IdentityStore,
    authenticator: any Authenticating, clock: any WallClock
  ) {
    self.rules = rules
    self.principals = principals
    self.authenticator = authenticator
    self.clock = clock
  }

  /// The kind arrives as text, so that an unknown one is refused with its own reason.
  public func allow(
    agent: PrincipalID, source: StartSource, kind: String, ownerToken: CredentialToken
  ) throws -> Int64 {
    try requireOwner(ownerToken)
    guard let kind = StartKind(rawValue: kind) else { throw StartRuleError.unsupportedKind(kind) }
    try requirePrincipal(agent)
    switch source {
    case .principal(let id):
      guard id != agent else { throw StartRuleError.ownSource }
      try requirePrincipal(id)
    case .family(let family):
      guard try rules.hasPrincipals(inFamily: family) else {
        throw IdentityError.unknownFamily(family)
      }
    }
    return try rules.add(agent: agent, source: source, kind: kind, at: clock.now())
  }

  public func disallow(id: Int64, ownerToken: CredentialToken) throws {
    try requireOwner(ownerToken)
    guard try rules.rules(agent: nil).contains(where: { $0.id == id }) else {
      throw StartRuleError.unknownRule(id)
    }
    try rules.revoke(id: id, at: clock.now())
  }

  public func list(agent: PrincipalID?, ownerToken: CredentialToken) throws -> [StartRule] {
    try requireOwner(ownerToken)
    if let agent { try requirePrincipal(agent) }
    return try rules.rules(agent: agent)
  }

  private func requirePrincipal(_ id: PrincipalID) throws {
    guard try principals.principal(id: id) != nil else { throw IdentityError.unknownPrincipal(id) }
  }

  private func requireOwner(_ token: CredentialToken) throws {
    guard case .owner = try authenticator.authenticate(token) else {
      throw IdentityError.ownerCredentialRequired
    }
  }
}
