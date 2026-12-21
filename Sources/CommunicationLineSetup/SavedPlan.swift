import CommunicationLineWire
import Foundation

public struct PlanInvalid: Error, Equatable {
  public let reason: String
}

/// A plan file read back. Nothing in it is run: the plan is made again from its answers, and the
/// file only has to say the same.
public struct SavedPlan: Sendable {
  public struct Step: Equatable, Sendable {
    public let id: String
    public let program: String
    public let arguments: [String]
    public let writes: [SetupPlan.Write]
  }

  public let answers: Data
  public private(set) var steps: [Step] = []
  /// True when the file hashes to the `plan_sha256` it names, so that it is the plan of that name.
  public private(set) var isIntact = false
  private let data: Data

  public init(_ data: Data) throws {
    let document = try Self.object(data)
    guard document["version"] as? Int == 1 else { throw PlanInvalid(reason: "is not version 1") }
    guard let text = document["answers"] as? String, document["plan_sha256"] is String else {
      throw PlanInvalid(reason: "has no answers or no plan_sha256")
    }
    answers = Data(text.utf8)
    self.data = data
  }

  /// The parts of the file that do not say what `rebuilt` says, sorted.
  public func differences(from rebuilt: SetupPlan, fileHashes: Bool = true) -> [String] {
    // Both encodings were read once already or are made of strings and lists, so neither fails;
    // if one did, every part of the other would be named and the plan refused.
    let saved = (try? Self.object(data)) ?? [:]
    let made = (try? Self.object(WireCoding.encode(rebuilt.jsonValue))) ?? [:]
    return Set(saved.keys).union(made.keys).subtracting(["commands_for_you"]).filter { key in
      guard let one = saved[key] as? NSObject, let other = made[key] else { return true }
      return !one.isEqual(other)
    }.sorted()
  }

  private static func object(_ data: Data) throws -> [String: Any] {
    let value: Any
    do {
      value = try JSONSerialization.jsonObject(with: data)
    } catch {
      throw PlanInvalid(reason: "is not JSON")
    }
    guard let object = value as? [String: Any] else {
      throw PlanInvalid(reason: "is not a JSON object")
    }
    return object
  }
}
