import CommunicationLineWire
import Foundation

/// One failed check of the preflight: what it says, and what the service did when the check was
/// a call to it.
public struct PreflightFailure: Equatable, Sendable {
  public let text: String
  public let cause: ServiceCause?

  public init(_ text: String, cause: ServiceCause? = nil) {
    self.text = text
    self.cause = cause
  }
}

public enum FamilyMigrationError: Error, Equatable {
  /// A check failed before anything was created. Every failed check is listed.
  case preflightFailed([PreflightFailure])
  /// An agent could not be made. `rolledBack` says what happened to every principal this run had
  /// created before it, with the files each one left.
  case createFailed(
    agent: String, cause: String, rolledBack: [String], grants: [RunGrant],
    serviceCause: ServiceCause?)
  /// A signal stopped the run while it created. `rolledBack` and `grants` say what was undone.
  case interrupted(signal: String, rolledBack: [String], grants: [RunGrant])
  /// A step of the proof did not hold. The principals were created and are left as they are; `agents` lists them with their files.
  case proofFailed(
    step: String, reason: String, agents: [CreatedAgent], serviceCause: ServiceCause?)
}

extension FamilyMigrationError {
  /// What the service did, when a call to it caused the failure. With several failed checks the
  /// first one that was caused by the service decides, in the order the checks ran.
  public var serviceCause: ServiceCause? {
    switch self {
    case .preflightFailed(let failures): return failures.lazy.compactMap(\.cause).first
    case .createFailed(_, _, _, _, let cause), .proofFailed(_, _, _, let cause): return cause
    case .interrupted: return nil
    }
  }

  /// Every read grant the run gave and whether it is revoked. A failed proof keeps them all.
  public var grants: [RunGrant] {
    switch self {
    case .preflightFailed: return []
    case .createFailed(_, _, _, let grants, _), .interrupted(_, _, let grants): return grants
    case .proofFailed(_, _, let agents, _):
      return agents.compactMap { agent in
        agent.grantID.map { RunGrant(id: $0, principalID: agent.principalID, revoked: false) }
      }
    }
  }
}

extension FamilyMigrationError: CustomStringConvertible {
  public var description: String {
    switch self {
    case .preflightFailed(let failures):
      return "nothing was created: " + failures.map(\.text).joined(separator: "; ")
    case .createFailed(let agent, let cause, let rolledBack, _, _):
      return "agent \(agent) was not created: \(cause); "
        + (rolledBack.isEmpty
          ? "no other principal was created in this run"
          : "undone: " + rolledBack.joined(separator: "; "))
    case .interrupted(let signal, let rolledBack, _):
      return "interrupted by \(signal); "
        + (rolledBack.isEmpty
          ? "nothing had been created" : "undone: " + rolledBack.joined(separator: "; "))
    case .proofFailed(let step, let reason, let agents, _):
      let left = agents.map {
        "\($0.name) principal \($0.principalID) (files: " + $0.files.joined(separator: ", ") + ")"
          + ($0.readsFamily ? " with a read grant on the family" : "")
          + ($0.grantID.map { " (grant \($0), not revoked)" } ?? "")
      }
      return "proof step \"\(step)\" failed: \(reason); the principals were created "
        + "and are still enabled: " + left.joined(separator: "; ")
    }
  }
}

/// A read grant of a run, as far as the run knows what became of it.
public struct RunGrant: Equatable, Sendable {
  public let id: Int64
  public let principalID: String
  public let revoked: Bool

  public init(id: Int64, principalID: String, revoked: Bool) {
    self.id = id
    self.principalID = principalID
    self.revoked = revoked
  }
}

/// An agent that exists after a run: its principal and the files that belong to it.
public struct CreatedAgent: Equatable, Sendable {
  public let name: String
  public let role: String?
  public let principalID: String
  public let tokenFile: String
  public let instructionFile: String
  public let commandFile: String?
  /// The plan asked for a read grant of this agent on its family.
  public let readsFamily: Bool
  /// The id of that grant, once the service has said it.
  public var grantID: Int64?

  public init(
    name: String, role: String?, principalID: String, tokenFile: String, instructionFile: String,
    commandFile: String?, readsFamily: Bool = false
  ) {
    self.name = name
    self.role = role
    self.principalID = principalID
    self.tokenFile = tokenFile
    self.instructionFile = instructionFile
    self.commandFile = commandFile
    self.readsFamily = readsFamily
  }

  /// The files, for a message that says what was left behind.
  var files: [String] { [tokenFile, instructionFile] + (commandFile.map { [$0] } ?? []) }
}

extension CreatedAgent {
  /// The role, when the agent has one, and the name, as the text reports name an agent.
  var label: String { (role.map { "\($0) " } ?? "") + name }
}

/// Moves one family of agents to commline: its checks, its dry run, and the creation of its
/// agents. It builds on `AgentSetup` for each agent and adds nothing to the files it writes.
public struct FamilyMigration {
  /// What the service says to a token that is not the owner's, for an operation of the owner. The
  /// preflight words a `whoami` answer of another kind the same way; the end-to-end tests of the
  /// owner check compare this sentence with a real service.
  static let ownerRequiredMessage = "the owner token is required"

  private let layout: HostLayout
  private let storeFolder: URL
  private let manifest: any ManifestListing
  private let connect: (String) -> any ServiceConnection
  private let stop: any StopRequests

  public init(
    layout: HostLayout, storeFolder: URL, manifest: any ManifestListing,
    connect: @escaping (String) -> any ServiceConnection, stop: any StopRequests
  ) {
    self.layout = layout
    self.storeFolder = storeFolder
    self.manifest = manifest
    self.connect = connect
    self.stop = stop
  }

  // MARK: - Checks

  /// Every check that can run before the first principal exists. All failed checks are reported,
  /// so the owner fixes them in one round.
  public func preflight(_ plan: FamilyPlan, ownerToken: String) throws {
    var failures: [PreflightFailure] = []
    if !FileManager.default.fileExists(atPath: layout.manifestURL.path) {
      failures.append(PreflightFailure("\(AgentSetupError.notInstalled(layout.manifestURL.path))"))
    }
    failures += serviceFailures(plan, ownerToken: ownerToken)
    // Every agent, with or without a client: the proof refuses a file at the mail command of an
    // agent that has none, and by then the principals exist.
    failures += plan.agents.compactMap { agent in
      let file = AgentSetup.commandFile(named: agent.name, in: layout)
      guard AgentSetup.isTaken(file) else { return nil }
      return PreflightFailure(
        agent.client != nil
          ? "\(file.path) already exists: remove it or choose another name"
          : "\(file.path) already exists and would be taken for the mail command of "
            + "\(agent.name): move it aside or choose another name")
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
      let label = (agent.role.map { "\($0) " } ?? "") + agent.name
      let grant = agent.readsFamily ? ", read grant on family \(plan.family)" : ""
      lines.append(
        "\(label): principal, credential, token file, instruction file, \(command)\(grant)")
    }
    lines.append(
      "checks passed: the install, the service, the owner token, the files and the names")
    return lines
  }

  // MARK: - Migration

  /// The checks, then the agents, then the proof that each of them can send and receive. A failed
  /// check creates nothing; a failed creation disables what the run made; a failed proof leaves
  /// the principals as they are: the cause may be in the environment.
  public func migrate(_ plan: FamilyPlan, ownerToken: String) throws -> FamilyMigrationReport {
    try preflight(plan, ownerToken: ownerToken)
    let created = try create(plan, ownerToken: ownerToken)
    let proof = MigrationProof(
      layout: layout,
      service: connect(storeFolder.appendingPathComponent(ServiceFiles.socketName).path),
      family: plan.family, stop: stop)
    do {
      let counts = try proof.run(created, planned: plan.agents.count, ownerToken: ownerToken)
      return FamilyMigrationReport(family: plan.family, agents: created, counts: counts)
    } catch let failure as ProofFailure {
      throw FamilyMigrationError.proofFailed(
        step: failure.step, reason: failure.reason, agents: created, serviceCause: failure.cause)
    }
  }

  // MARK: - Creation

  /// Creates the agents in plan order, each with its read grant when the plan asks for one. When
  /// that cannot be done for one of them, or a signal asks the run to stop, every grant of this run
  /// is revoked and every principal it made is disabled, so that nothing half-made stays enabled;
  /// the error names each one and the files it left. An agent whose setup failed was already
  /// disabled by `AgentSetup`.
  public func create(_ plan: FamilyPlan, ownerToken: String) throws -> [CreatedAgent] {
    let setup = AgentSetup(
      layout: layout, storeFolder: storeFolder, manifest: manifest, connect: connect)
    var created: [CreatedAgent] = []
    var current = ""
    do {
      for planned in plan.agents {
        current = planned.name
        try stopIfAsked()
        let report = try setup.add(
          AgentRequest(
            family: plan.family, role: planned.role, name: planned.name, client: planned.client),
          ownerToken: ownerToken)
        created.append(
          CreatedAgent(
            name: planned.name, role: planned.role, principalID: report.principalID,
            tokenFile: report.tokenFile, instructionFile: report.instructionFile,
            commandFile: report.commandFile, readsFamily: planned.readsFamily))
        if planned.readsFamily {
          try stopIfAsked()
          created[created.count - 1].grantID = try grantFamily(
            plan.family, to: report.principalID, ownerToken: ownerToken)
        }
      }
      // A signal during the last request: the run is not finished, so none of it stays.
      try stopIfAsked()
    } catch let stopped as Stopped {
      let undone = rollBack(created, family: plan.family, ownerToken: ownerToken)
      throw FamilyMigrationError.interrupted(
        signal: stopped.signal, rolledBack: undone.lines, grants: undone.grants)
    } catch {
      let cause = (error as? GrantFailure)?.cause ?? (error as? AgentSetupError)?.serviceCause
      let undone = rollBack(created, family: plan.family, ownerToken: ownerToken)
      throw FamilyMigrationError.createFailed(
        agent: current, cause: "\(error)", rolledBack: undone.lines, grants: undone.grants,
        serviceCause: cause)
    }
    return created
  }

  private struct Stopped: Error {
    let signal: String
  }

  private func stopIfAsked() throws {
    if let signal = try stop.pending() { throw Stopped(signal: signal) }
  }

  /// The grants first, then the principals. It asks for no stop: once begun it runs to its end.
  private func rollBack(_ created: [CreatedAgent], family: String, ownerToken: String)
    -> (lines: [String], grants: [RunGrant])
  {
    let revoked = revokeGrants(
      of: created.filter(\.readsFamily), family: family, ownerToken: ownerToken)
    return (revoked.lines + disable(created, ownerToken: ownerToken), revoked.grants)
  }

  // MARK: - Grants

  private struct GrantFailure: Error, CustomStringConvertible {
    let reason: String
    let cause: ServiceCause?

    var description: String { "grant.add for its family failed: \(reason)" }
  }

  private func grantFamily(_ family: String, to id: String, ownerToken: String) throws -> Int64 {
    let service = connect(storeFolder.appendingPathComponent(ServiceFiles.socketName).path)
    let response: WireResponse
    do {
      response = try service.exchange(
        WireRequest(
          token: ownerToken, operation: "grant.add",
          arguments: [
            "reader_kind": .string("principal"), "reader": .string(id),
            "target_kind": .string("family"), "target": .string(family),
          ]))
    } catch {
      throw GrantFailure(reason: "\(error)", cause: ServiceCause.of(connectionError: error))
    }
    if let failure = response.failure {
      let code = failure.code.rawValue
      throw GrantFailure(
        reason: "\(code): \(failure.message)",
        cause: .refused(code: code, message: failure.message))
    }
    guard case .object(let fields)? = response.result, case .integer(let grant)? = fields["id"]
    else {
      let what = "grant.add answered without a grant id"
      throw GrantFailure(reason: what, cause: .invalidReply(what))
    }
    return grant
  }

  /// Revokes every live grant of these agents, which this run created, and says what became of
  /// each. The grants are asked from the service as well: one whose reply was lost is there all the
  /// same. When they cannot be listed, the ones whose id the run holds are revoked all the same.
  private func revokeGrants(of readers: [CreatedAgent], family: String, ownerToken: String)
    -> (lines: [String], grants: [RunGrant])
  {
    guard !readers.isEmpty else { return ([], []) }
    let service = connect(storeFolder.appendingPathComponent(ServiceFiles.socketName).path)
    var given: [(id: Int64, reader: String)] = readers.compactMap { agent in
      agent.grantID.map { (id: $0, reader: agent.principalID) }
    }
    var lines: [String] = []
    switch listedGrants(of: readers, service: service, ownerToken: ownerToken) {
    case .success(let listed):
      given += listed.filter { entry in !given.contains { $0.id == entry.id } }
    case .failure(let unlisted):
      lines = readers.filter { $0.grantID == nil }.map {
        "a read grant on family \(family) for principal \($0.principalID) may exist "
          + "(grant.list failed: \(unlisted.why)): check commline grant list"
      }
    }
    var grants: [RunGrant] = []
    for entry in given {
      let outcome = revoke(entry.id, service: service, ownerToken: ownerToken)
      lines.append(outcome.line)
      grants.append(RunGrant(id: entry.id, principalID: entry.reader, revoked: outcome.revoked))
    }
    return (lines, grants)
  }

  private struct Unlisted: Error {
    let why: String
  }

  private func listedGrants(
    of readers: [CreatedAgent], service: any ServiceConnection, ownerToken: String
  ) -> Result<[(id: Int64, reader: String)], Unlisted> {
    let ids = Set(readers.map(\.principalID))
    do {
      let response = try service.exchange(
        WireRequest(token: ownerToken, operation: "grant.list", arguments: [:]))
      guard case .object(let fields)? = response.result, case .array(let grants)? = fields["grants"]
      else {
        return .failure(Unlisted(why: response.failure?.message ?? "no list"))
      }
      return .success(
        grants.compactMap { item in
          guard case .object(let grant) = item, case .string(let reader)? = grant["reader"],
            ids.contains(reader), grant["revoked"] == .bool(false),
            case .integer(let id)? = grant["id"]
          else { return nil }
          return (id: id, reader: reader)
        })
    } catch {
      return .failure(Unlisted(why: "\(error)"))
    }
  }

  private func revoke(_ grant: Int64, service: any ServiceConnection, ownerToken: String)
    -> (line: String, revoked: Bool)
  {
    let kept = "read grant \(grant) is still there (revoking it failed: "
    do {
      let response = try service.exchange(
        WireRequest(
          token: ownerToken, operation: "grant.revoke", arguments: ["id": .integer(grant)]))
      if let failure = response.failure { return (kept + "\(failure.message))", false) }
      return ("read grant \(grant) revoked", true)
    } catch {
      return (kept + "\(error))", false)
    }
  }

  /// Disables each agent and says, for each, whether that worked and which files remain.
  private func disable(_ agents: [CreatedAgent], ownerToken: String) -> [String] {
    let service = connect(storeFolder.appendingPathComponent(ServiceFiles.socketName).path)
    return agents.map { agent in
      let files = "files left: " + agent.files.joined(separator: ", ")
      do {
        let response = try service.exchange(
          WireRequest(
            token: ownerToken, operation: "principal.disable",
            arguments: ["principal": .string(agent.principalID)]))
        if let failure = response.failure {
          throw AgentSetupError.serviceRefused(
            code: failure.code.rawValue, message: failure.message)
        }
        return "\(agent.name) principal \(agent.principalID) disabled; \(files)"
      } catch {
        return
          "\(agent.name) principal \(agent.principalID) is still enabled (disabling it failed: \(error)); \(files)"
      }
    }
  }

  // MARK: - Service checks

  /// The service answers, the token is the owner's, and no enabled principal of the family has a
  /// name of the plan. A disabled one does not block, so a run that was rolled back can be run
  /// again.
  private func serviceFailures(_ plan: FamilyPlan, ownerToken: String) -> [PreflightFailure] {
    let service = connect(storeFolder.appendingPathComponent(ServiceFiles.socketName).path)
    do {
      // `whoami` answers for every kind of token, so the kind in the answer is what decides: a token
      // that is not the owner's is refused here in the words the service uses for an owner-only
      // operation.
      let owner = try service.exchange(
        WireRequest(token: ownerToken, operation: "whoami", arguments: [:]))
      if let failure = owner.failure, failure.code == .badRequest {
        return [
          PreflightFailure(
            "the service does not know whoami: it is older than this commline; restart it "
              + "with the version that was installed with this commline",
            cause: .refused(code: failure.code.rawValue, message: failure.message))
        ]
      }
      if let failure = owner.failure {
        return [
          PreflightFailure(
            "the owner token was refused: \(failure.code.rawValue): \(failure.message)",
            cause: .refused(code: failure.code.rawValue, message: failure.message))
        ]
      }
      guard case .object(let who)? = owner.result, case .string(let kind)? = who["kind"] else {
        return [
          PreflightFailure(
            "the service answered with something unexpected: the whoami answer has no kind",
            cause: .invalidReply("the whoami answer has no kind"))
        ]
      }
      guard ["owner", "observer", "starter", "principal"].contains(kind) else {
        return [
          PreflightFailure(
            "the service answered with something unexpected: the whoami answer has an unknown kind: \(kind)",
            cause: .invalidReply("the whoami answer has an unknown kind: \(kind)"))
        ]
      }
      if kind != "owner" {
        return [
          PreflightFailure(
            "the owner token was refused: \(WireErrorCode.ownerRequired.rawValue): \(Self.ownerRequiredMessage)",
            cause: .refused(
              code: WireErrorCode.ownerRequired.rawValue, message: Self.ownerRequiredMessage))
        ]
      }
      let listed = try service.exchange(
        WireRequest(
          token: ownerToken, operation: "principal.list",
          arguments: ["family": .string(plan.family)]))
      // A family with no principal yet is unknown to the service: for a new family that is the
      // normal state, and nothing can clash.
      if listed.failure?.code == .unknownFamily { return [] }
      if let failure = listed.failure {
        return [
          PreflightFailure(
            "the principals could not be listed: \(failure.code.rawValue): \(failure.message)",
            cause: .refused(code: failure.code.rawValue, message: failure.message))
        ]
      }
      return enabledNameClashes(in: listed.result, plan: plan)
    } catch ServiceConnectionError.unreachable(let reason) {
      return [
        PreflightFailure("the service is not reachable: \(reason)", cause: .unreachable(reason))
      ]
    } catch ServiceConnectionError.pathTooLong(let path) {
      return [
        PreflightFailure(
          "the socket path is too long and no retry can help: \(path)",
          cause: .pathTooLong(path))
      ]
    } catch {
      return [
        PreflightFailure(
          "the service answered with something unexpected: \(error)",
          cause: .invalidReply("\(error)"))
      ]
    }
  }

  private func enabledNameClashes(in result: WireValue?, plan: FamilyPlan) -> [PreflightFailure] {
    guard case .object(let fields)? = result, case .array(let items)? = fields["principals"] else {
      return [
        PreflightFailure(
          "the principal list has an unexpected shape",
          cause: .invalidReply("the principal list has an unexpected shape"))
      ]
    }
    let planned = Set(plan.agents.map(\.name))
    return items.compactMap { item in
      guard case .object(let entry) = item, case .string(let name)? = entry["name"],
        entry["enabled"] == .bool(true), planned.contains(name)
      else { return nil }
      return PreflightFailure(
        "an enabled principal named \(name) already exists in family \(plan.family); "
          + "if an earlier run was interrupted, revoke its grants and disable it first")
    }
  }
}
