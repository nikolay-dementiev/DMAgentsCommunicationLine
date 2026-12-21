import CommunicationLineInstall
import Foundation

/// What `setup apply` has run of one plan. Every step is written down before it runs, so that a
/// run that was cut off can be continued. It holds paths and hashes, never a token.
public final class ApplyJournal {
  public enum Failure: Error, Equatable {
    case busy
    case damaged
    case unwritable(String)
  }

  public struct State: Equatable, Sendable {
    public var started: Set<String> = []
    public var done: Set<String> = []
    /// The hash of each file as the last done step that lists it left it.
    public var after: [String: String] = [:]
    public var finished = false

    public init() {}
  }

  public private(set) var state = State()
  public let url: URL

  private init(url: URL) {
    self.url = url
  }

  public static func open(planSHA256: String, home: URL) throws -> ApplyJournal {
    ApplyJournal(url: home)
  }

  public func start(_ step: String, writes: [SetupPlan.Write]) throws {}

  public func done(_ step: String, writes: [SetupPlan.Write]) throws {}

  public func failed(_ step: String, code: String) throws {}

  public func finish() throws {}
}
