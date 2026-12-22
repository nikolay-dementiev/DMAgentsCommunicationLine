import Foundation

/// Adds one entry to `hooks.<event>` of a client's settings and takes it out again, by splicing
/// text, so that every other byte of the file stays.
public enum HookFile {
  public enum Refusal: Error, Equatable {
    case notJSON, repeatedKey, tooDeep, notAnObject, otherShape, entryNotAlone
  }

  /// What the addition made besides the entry itself, so that taking it out removes that too.
  public enum Container: String, Sendable {
    case hooks, event
  }

  public struct Change: Equatable, Sendable {
    public let data: Data
    public let made: [Container]

    public init(data: Data, made: [Container]) {
      self.data = data
      self.made = made
    }
  }

  public static func adding(_ entry: Data, to data: Data, event: String) throws -> Change {
    throw Refusal.notJSON
  }

  public static func removing(_ entry: Data, from change: Change, event: String) throws -> Data {
    throw Refusal.notJSON
  }
}
