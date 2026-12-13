import CommunicationLineDomain

/// What each principal's client session last reported, one entry per principal.
public protocol PresenceStore {
  /// Stores `presence` for `principal`, replacing what was there.
  func save(_ presence: Presence, of principal: PrincipalID) throws
  func presence(of principal: PrincipalID) throws -> Presence?
  func presences() throws -> [PrincipalID: Presence]
}
