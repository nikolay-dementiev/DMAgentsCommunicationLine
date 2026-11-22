import CommunicationLineWire
import Foundation

public enum FamilyMigrationError: Error, Equatable {
  /// A check failed before anything was created. Every failed check is listed.
  case preflightFailed([String])
}

extension FamilyMigrationError: CustomStringConvertible {
  public var description: String {
    switch self {
    case .preflightFailed(let failures):
      return "nothing was created: " + failures.joined(separator: "; ")
    }
  }
}

/// Moves one family of agents to commline: its checks, its dry run, and the creation of its
/// agents. It builds on `AgentSetup` for each agent and adds nothing to the files it writes.
public struct FamilyMigration {
  private let layout: HostLayout
  private let storeFolder: URL
  private let manifest: any ManifestListing
  private let connect: (String) -> any ServiceConnection

  public init(
    layout: HostLayout, storeFolder: URL, manifest: any ManifestListing,
    connect: @escaping (String) -> any ServiceConnection
  ) {
    self.layout = layout
    self.storeFolder = storeFolder
    self.manifest = manifest
    self.connect = connect
  }

  // MARK: - Checks

  /// Every check that can run before the first principal exists. All failed checks are reported,
  /// so the owner fixes them in one round.
  public func preflight(_ plan: FamilyPlan, ownerToken: String) throws {
    var failures: [String] = []
    if !FileManager.default.fileExists(atPath: layout.manifestURL.path) {
      failures.append("\(AgentSetupError.notInstalled(layout.manifestURL.path))")
    }
    failures += serviceFailures(plan, ownerToken: ownerToken)
    failures += plan.agents.compactMap { agent in
      guard agent.client != nil else { return nil }
      let file = AgentSetup.commandFile(named: agent.name, in: layout)
      return AgentSetup.isTaken(file)
        ? "\(file.path) already exists: remove it or choose another name" : nil
    }
    guard failures.isEmpty else { throw FamilyMigrationError.preflightFailed(failures) }
  }

  /// What the run would create, after the same checks.
  public func dryRun(_ plan: FamilyPlan, ownerToken: String) throws -> [String] {
    try preflight(plan, ownerToken: ownerToken)
    var lines = ["dry run for family \(plan.family): nothing is created"]
    for agent in plan.agents {
      let command =
        agent.client == nil
        ? "no mail command (no client)"
        : "mail command \(AgentSetup.commandFile(named: agent.name, in: layout).path)"
      lines.append(
        "\(agent.role) \(agent.name): principal, credential, token file, instruction file, \(command)"
      )
    }
    lines.append(
      "checks passed: the install, the service, the owner token, the files and the names")
    return lines
  }

  /// The service answers, the token is the owner's, and no enabled principal of the family has a
  /// name of the plan. A disabled one does not block, so a run that was rolled back can be run
  /// again.
  private func serviceFailures(_ plan: FamilyPlan, ownerToken: String) -> [String] {
    let service = connect(storeFolder.appendingPathComponent(ServiceFiles.socketName).path)
    do {
      // An owner-only read: an agent or observer token that can list principals is refused here.
      let owner = try service.exchange(
        WireRequest(token: ownerToken, operation: "rule.list", arguments: [:]))
      if let failure = owner.failure {
        return ["the owner token was refused: \(failure.code.rawValue): \(failure.message)"]
      }
      let listed = try service.exchange(
        WireRequest(
          token: ownerToken, operation: "principal.list",
          arguments: ["family": .string(plan.family)]))
      // A family with no principal yet is unknown to the service: for a new family that is the
      // normal state, and nothing can clash.
      if listed.failure?.code == .unknownFamily { return [] }
      if let failure = listed.failure {
        return ["the principals could not be listed: \(failure.code.rawValue): \(failure.message)"]
      }
      return enabledNameClashes(in: listed.result, plan: plan)
    } catch ServiceConnectionError.unreachable(let reason) {
      return ["the service is not reachable: \(reason)"]
    } catch {
      return ["the service answered with something unexpected: \(error)"]
    }
  }

  private func enabledNameClashes(in result: WireValue?, plan: FamilyPlan) -> [String] {
    guard case .object(let fields)? = result, case .array(let items)? = fields["principals"] else {
      return ["the principal list has an unexpected shape"]
    }
    let planned = Set(plan.agents.map(\.name))
    return items.compactMap { item in
      guard case .object(let entry) = item, case .string(let name)? = entry["name"],
        entry["enabled"] == .bool(true), planned.contains(name)
      else { return nil }
      return "an enabled principal named \(name) already exists in family \(plan.family)"
    }
  }
}
