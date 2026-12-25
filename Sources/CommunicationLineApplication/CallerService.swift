import CommunicationLineDomain
import Foundation

public enum CallerKind: String, Equatable, Sendable {
  case owner, observer, starter, principal
}

/// What a valid token learns about itself. A principal has an identity, a mailbox, a wait and
/// rights; the owner and the observer are credentials, not principals, so for them those parts
/// are nil rather than made up.
public struct CallerDescription: Equatable, Sendable {
  public let kind: CallerKind
  public let principal: Principal?
  /// When the oldest parked wait of the principal started, or nil when none is parked.
  public let listeningSince: Date?
  public let pending: Int?
  public let rights: EffectiveRights?

  public init(
    kind: CallerKind, principal: Principal?, listeningSince: Date?, pending: Int?,
    rights: EffectiveRights?
  ) {
    self.kind = kind
    self.principal = principal
    self.listeningSince = listeningSince
    self.pending = pending
    self.rights = rights
  }
}

/// Answers a caller about itself and about nobody else. The caller is derived from the token, as
/// for every other decision; nothing the caller supplies chooses whom to describe.
public struct CallerService {
  private let identity: IdentityService
  private let rights: RightsService
  private let directory: any PrincipalDirectoryStore
  private let listening: any ListeningRegistry

  public init(
    identity: IdentityService, rights: RightsService, directory: any PrincipalDirectoryStore,
    listening: any ListeningRegistry
  ) {
    self.identity = identity
    self.rights = rights
    self.directory = directory
    self.listening = listening
  }

  /// - Throws: the refusals of ``IdentityService/authenticate(_:)``.
  public func describe(token: CredentialToken) throws -> CallerDescription {
    switch try identity.authenticate(token) {
    case .owner:
      return CallerDescription(
        kind: .owner, principal: nil, listeningSince: nil, pending: nil, rights: nil)
    case .observer:
      return CallerDescription(
        kind: .observer, principal: nil, listeningSince: nil, pending: nil, rights: nil)
    case .starter:
      return CallerDescription(
        kind: .starter, principal: nil, listeningSince: nil, pending: nil, rights: nil)
    case .principal(let principal):
      guard let summary = try directory.summary(of: principal.id) else {
        throw IdentityError.unknownPrincipal(principal.id)
      }
      return CallerDescription(
        kind: .principal, principal: summary.principal,
        listeningSince: listening.listeningSince(principal.id), pending: summary.pending,
        rights: try rights.effectiveRights(token: token))
    }
  }
}
