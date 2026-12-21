import Foundation

/// The section `setup link` adds to an instruction file. Its words are here and nowhere else.
public enum MailBlock {
  public enum State: Equatable, Sendable {
    case absent, present
    /// A marker is there, and what follows is not what `link` writes.
    case differs
  }

  static let begin = "<!-- commline-mail:begin -->"
  static let end = "<!-- commline-mail:end -->"

  public static func commline(agent: String, group: String, instructions: String) -> String {
    ""
  }

  public static func mailbox(agent: String, group: String, program: String) -> String { "" }

  /// The bytes to add at the end of `old`; nil when its line endings are mixed.
  public static func addition(of block: String, to old: Data?) -> Data? { nil }

  public static func state(of block: String, in data: Data) -> State { .absent }
}
