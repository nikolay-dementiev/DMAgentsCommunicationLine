/// One entry of the address book: how another agent is reached on each channel.
public struct Peer: Sendable, Equatable, Codable {
  public let name: String
  /// Role tag used in file headers; `nil` when the peer has no file identity.
  public let role: String?
  /// Principal id on commline; `nil` when the peer has no commline identity.
  public let principalID: String?
  /// The mode the peer receives on; `nil` when the configured value is unknown.
  public let mode: Mode?
  /// The family the peer belongs to; `nil` in a settings document written before families were
  /// printed, which only ever held peers of the agent's own family.
  public let family: String?

  public init(
    name: String, role: String?, principalID: String?, mode: Mode?, family: String? = nil
  ) {
    self.name = name
    self.family = family
    self.role = role
    self.principalID = principalID
    self.mode = mode
  }
}
