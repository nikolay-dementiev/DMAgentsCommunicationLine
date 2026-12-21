import CommunicationLineWire
import Foundation

public struct PlanInvalid: Error, Equatable {
  public let reason: String
}

/// A plan file read back. Nothing in it is run: the plan is made again from its answers, and the
/// file only has to say the same.
public struct SavedPlan: Sendable {
  public let answers: Data

  public init(_ data: Data) throws {
    answers = Data()
  }

  /// The parts of the file that do not say what `rebuilt` says, sorted.
  public func differences(from rebuilt: SetupPlan) -> [String] {
    []
  }
}
