import Foundation

/// One agent of a plan, as the plan file names it.
public struct PlannedAgent: Equatable, Sendable {
  public let role: String?
  public let name: String
  public let client: AgentClient?
  /// Ask for a read grant of this agent on its own family.
  public let readsFamily: Bool

  public init(role: String?, name: String, client: AgentClient?, readsFamily: Bool = false) {
    self.role = role
    self.name = name
    self.client = client
    self.readsFamily = readsFamily
  }
}

/// A plan file that was refused: the file, the field and the reason, so the owner can find the
/// line to change.
public struct FamilyPlanError: Error, Equatable, CustomStringConvertible, Sendable {
  public let file: String
  public let field: String
  public let reason: String

  public var description: String { "\(file): \(field): \(reason)" }

  public init(file: String, field: String, reason: String) {
    self.file = file
    self.field = field
    self.reason = reason
  }
}

/// The plan file of `family migrate`: one family and its agents, none of them special.
///
/// ```json
/// {"family": "example", "agents": [
///   {"role": "planner", "name": "example-planner", "client": "claude-code", "reads_family": true},
///   {"name": "example-builder"}]}
/// ```
public struct FamilyPlan: Equatable, Sendable {
  public let family: String
  public let agents: [PlannedAgent]

  /// Reads the plan file at `path`. A file that cannot be read is refused like any other fault of
  /// the plan, with the path in the message.
  public static func load(from path: String) throws -> FamilyPlan {
    let data: Data
    do {
      data = try Data(contentsOf: URL(fileURLWithPath: path))
    } catch {
      throw FamilyPlanError(
        file: path, field: "(plan)", reason: "cannot be read: \(error.localizedDescription)")
    }
    return try parse(data, file: path)
  }

  public static func parse(_ data: Data, file: String) throws -> FamilyPlan {
    try Reader(file: file).plan(from: data)
  }

  private struct Reader {
    let file: String

    func refuse(_ field: String, _ reason: String) -> FamilyPlanError {
      FamilyPlanError(file: file, field: field, reason: reason)
    }

    func plan(from data: Data) throws -> FamilyPlan {
      let parsed: Any
      do { parsed = try JSONSerialization.jsonObject(with: data) } catch {
        let detail =
          (error as NSError).userInfo[NSDebugDescriptionErrorKey] as? String
          ?? error.localizedDescription
        throw refuse("(plan)", "is not valid JSON: \(detail)")
      }
      guard let fields = parsed as? [String: Any] else {
        throw refuse("(plan)", "must be a JSON object")
      }
      try refuseUnknown(in: fields, allowed: ["family", "agents"], path: "")
      let family = try text(fields["family"], at: "family")
      guard let entries = fields["agents"] as? [Any] else {
        throw refuse("agents", "must be a list of agents")
      }
      var agents: [PlannedAgent] = []
      for (index, entry) in entries.enumerated() {
        agents.append(try agent(entry, at: "agents[\(index)]"))
      }
      try checkShape(of: agents)
      return FamilyPlan(family: family, agents: agents)
    }

    private func agent(_ entry: Any, at path: String) throws -> PlannedAgent {
      guard let fields = entry as? [String: Any] else {
        throw refuse(path, "must be an object with name and optionally role, client, reads_family")
      }
      try refuseUnknown(
        in: fields, allowed: ["role", "name", "client", "reads_family"], path: path + ".")
      let role = try fields["role"].map { try text($0, at: "\(path).role") }
      let name = try text(fields["name"], at: "\(path).name")
      let client = try client(fields["client"], path: path)
      let readsFamily = try flag(fields["reads_family"], at: "\(path).reads_family")
      // Up to 0.1 the role `head` gave the right to read the family. A plan written then must not
      // lose that right without its owner saying so.
      if role == "head" && readsFamily == nil {
        throw refuse(
          "\(path).reads_family",
          "the role head gives no right: add \"reads_family\": true so that this agent reads its "
            + "family, or false to leave it without that right")
      }
      return PlannedAgent(
        role: role, name: name, client: client, readsFamily: readsFamily ?? false)
    }

    /// A JSON boolean, or nil when the field is left out. A number is not taken for one.
    private func flag(_ value: Any?, at field: String) throws -> Bool? {
      guard let value else { return nil }
      guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else {
        throw refuse(field, "must be true or false, or be left out")
      }
      return number.boolValue
    }

    private func client(_ value: Any?, path: String) throws -> AgentClient? {
      guard let value else { return nil }
      guard let name = value as? String, let known = AgentClient(rawValue: name) else {
        throw refuse("\(path).client", "must be claude-code, or be left out")
      }
      return known
    }

    private func checkShape(of agents: [PlannedAgent]) throws {
      guard !agents.isEmpty else { throw refuse("agents", "needs at least one agent") }
      var seen: [String: String] = [:]
      for (index, agent) in agents.enumerated() {
        let fileName = AgentSetup.fileSafe(agent.name)
        if let first = seen[fileName] {
          throw refuse(
            "agents[\(index)].name",
            "gives the same mail command file name (commline-\(fileName).md) as \(first)")
        }
        seen[fileName] = agent.name
      }
    }

    private func refuseUnknown(in fields: [String: Any], allowed: Set<String>, path: String) throws
    {
      if let stray = Set(fields.keys).subtracting(allowed).sorted().first {
        throw refuse(path + stray, "is not a field of the plan")
      }
    }

    private func text(_ value: Any?, at field: String) throws -> String {
      guard let text = value as? String else { throw refuse(field, "must be a string") }
      let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
      if trimmed.isEmpty { throw refuse(field, "must not be empty") }
      // The service stores family and names trimmed; a padded value would pass the same-name
      // check as a different name and then become a second principal with the same name.
      if trimmed != text {
        throw refuse(field, "must not start or end with whitespace")
      }
      guard AgentRequest.isAcceptedText(text) else {
        throw refuse(
          field, "must not contain control, format or line separator characters, or backticks")
      }
      return text
    }
  }
}
