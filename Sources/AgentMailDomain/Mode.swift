/// Where mail addressed to an agent is delivered.
public enum Mode: String, Sendable, Codable {
  case file
  case dual
  case commline

  /// An unknown value is `nil`; callers route to `file` and report it.
  public init?(parsing value: String) {
    self.init(rawValue: value)
  }
}
