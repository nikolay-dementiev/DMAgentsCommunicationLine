/// The transports a mailbox can be read and written on.
public enum ChannelID: String, Sendable, CaseIterable, Codable {
  case file
  case commline
}
