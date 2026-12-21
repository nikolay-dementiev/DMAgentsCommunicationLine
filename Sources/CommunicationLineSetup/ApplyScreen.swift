import Foundation

/// What the person reads before answering, in one place.
public struct ApplyScreen {
  public init(home: URL, exists: @escaping (String) -> Bool, clean: @escaping (String) -> String) {}

  public func text(_ plan: SetupPlan, path: String, done: Set<String>) -> String { "" }
}
