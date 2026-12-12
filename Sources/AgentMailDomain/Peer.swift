/// One entry of the address book: how another agent is reached on each channel.
public struct Peer: Sendable, Equatable, Codable {
  public let name: String
  /// Role tag used in file headers; `nil` when the peer has no file identity.
  public let role: String?
  /// Principal id on commline; `nil` when the peer has no commline identity.
  public let principalID: String?
  /// The mode the peer receives on; `nil` when the configured value is unknown.
  public let mode: Mode?

  public init(name: String, role: String?, principalID: String?, mode: Mode?) {
    self.name = name
    self.role = role
    self.principalID = principalID
    self.mode = mode
  }
}
