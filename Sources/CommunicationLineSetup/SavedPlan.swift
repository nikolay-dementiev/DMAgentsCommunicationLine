import CommunicationLineWire
import Foundation

public struct PlanInvalid: Error, Equatable {
  public let reason: String
  public init(reason: String) { self.reason = reason }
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
  /// The `plan_sha256` the file names.
  public private(set) var sha256 = ""
  public private(set) var steps: [Step] = []
  /// True when the file hashes to the `plan_sha256` it names, so that it is the plan of that name.
  public private(set) var isIntact = false
  private let data: Data
  /// The send rules the plan found in the store, as `from>to`.
  public private(set) var heldRules: Set<String> = []
  /// The state of commline the plan was made with.
  public private(set) var commline = ""

  public init(_ data: Data) throws {
    let document = try Self.object(data)
    guard document["version"] as? Int == 1 else { throw PlanInvalid(reason: "is not version 1") }
    guard let text = document["answers"] as? String, let named = document["plan_sha256"] as? String
    else {
      throw PlanInvalid(reason: "has no answers or no plan_sha256")
    }
    answers = Data(text.utf8)
    self.data = data
    steps = try Self.steps(document)
    sha256 = named
    commline = (document["discover"] as? [String: Any])?["commline"] as? String ?? ""
    for line in document["access"] as? [[String: Any]] ?? []
    where line["source"] as? String == "existing" && line["kind"] as? String == "send_rule" {
      let family = { (key: String) in
        (line[key] as? String ?? "").replacingOccurrences(of: "family ", with: "")
      }
      heldRules.insert(family("who") + ">" + family("whose"))
    }
    isIntact = Self.hash(data) == named
  }

  /// The parts of the file that do not say what `rebuilt` says, sorted.
  public func differences(from rebuilt: SetupPlan, fileHashes: Bool = true) -> [String] {
    // Both encodings were read once already or are made of strings and lists, so neither fails;
    // if one did, every part of the other would be named and the plan refused.
    let saved = (try? Self.object(data)) ?? [:]
    let made = (try? Self.object(WireCoding.encode(rebuilt.jsonValue))) ?? [:]
    // Without the file hashes, what follows from them is left out too: the hash of the master and
    // of the plan itself. The caller then holds the files against the journal.
    // `apply` changes no file of `links`, so how those files are now does not matter. The hash of
    // the plan covers theirs; a file that hashes to its name is not held to it a second time.
    var ignored: Set<String> = ["commands_for_you"]
    if isIntact { ignored.insert("plan_sha256") }
    if !fileHashes { ignored.formUnion(["plan_sha256", "discover"]) }
    return Set(saved.keys).union(made.keys).subtracting(ignored).filter { key in
      var one = saved[key]
      var other = made[key]
      if key == "notes" {
        one = Self.withoutLinkNotes(one)
        other = Self.withoutLinkNotes(other)
      }
      if key == "links" {
        one = Self.without("before", one)
        other = Self.without("before", other)
      }
      if !fileHashes, key == "steps" {
        one = Self.withoutHashes(one)
        other = Self.withoutHashes(other)
      }
      guard let left = one as? NSObject, let right = other else { return true }
      return !left.isEqual(right)
    }.sorted()
  }

  private static func withoutLinkNotes(_ notes: Any?) -> Any? {
    (notes as? [String])?.filter { !$0.hasPrefix(SetupPlanner.linkNote) } ?? notes
  }

  private static func without(_ field: String, _ list: Any?) -> Any? {
    (list as? [[String: Any]])?.map { $0.filter { $0.key != field } }
  }

  private static func withoutHashes(_ steps: Any?) -> Any? {
    (steps as? [[String: Any]])?.map { step in
      var step = step
      step["writes"] = (step["writes"] as? [[String: Any]])?.compactMap { $0["path"] }
      return step
    }
  }

  private static func steps(_ document: [String: Any]) throws -> [Step] {
    let damaged = PlanInvalid(reason: "has a step that cannot be read")
    guard let list = document["steps"] as? [[String: Any]] else { throw damaged }
    return try list.map { step in
      guard let id = step["id"] as? String, let program = step["program"] as? String,
        let arguments = step["arguments"] as? [String],
        let writes = step["writes"] as? [[String: String]]
      else { throw damaged }
      return Step(
        id: id, program: program, arguments: arguments,
        writes: try writes.map { write in
          guard let path = write["path"], let before = write["before"] else { throw damaged }
          return .init(path: path, before: before == "absent" ? nil : before)
        })
    }
  }

  /// Nil when the file cannot be encoded again; it then matches no name.
  private static func hash(_ data: Data) -> String? {
    guard case .object(var fields)? = try? JSONDecoder().decode(WireValue.self, from: data) else {
      return nil
    }
    fields["plan_sha256"] = nil
    fields["commands_for_you"] = nil
    return (try? WireCoding.encode(WireValue.object(fields))).map(PlanSteps.hex)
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
