import AgentMailDomain
import Foundation

public struct FlipRefusal: Equatable, Sendable {
  public let code: String
  public let message: String
}

public struct FlipVerdict: Equatable, Sendable {
  public let refusal: FlipRefusal?
  /// Mail waiting for the agent on commline: advisory, never a reason to refuse.
  public let commlinePending: Int?
}

/// The checks before a flip. A flip to `file` has none: it is the way back, and it must work with
/// commline down. A flip to `dual` or `commline` is refused when mail could be lost or hidden.
public struct FlipChecks: Sendable {
  private let directory: any CommlineDirectory
  private let callerID: UInt32

  public init(directory: any CommlineDirectory, callerID: UInt32 = getuid()) {
    self.directory = directory
    self.callerID = callerID
  }

  public func verdict(master: MasterFile, agent name: String, to mode: Mode) async throws
    -> FlipVerdict
  {
    guard mode != .file else { return FlipVerdict(refusal: nil, commlinePending: nil) }
    guard let agent = master.agents[name] else {
      throw KitFailure(code: "unknown_agent", message: "no agent named \(name)")
    }
    guard let channel = agent.commline else {
      return refuse("commline_entry_missing", "\(name) has no commline entry in the master file")
    }
    guard agent.facade?.verifiedMs != nil else {
      return refuse(
        "facade_marker_missing",
        "\(name) has no facade marker: run agent-mail for it and then mail-settings mark-facade")
    }
    if let problem = tokenFileProblem(channel.tokenFile) {
      return refuse(problem.code, problem.message)
    }
    guard let observer = master.families[agent.family]?.observerTokenFile else {
      return refuse(
        "observer_token_missing",
        "family \(agent.family) has no observer_token_file, so the principal cannot be checked")
    }
    let list = try await directory.principals(
      family: agent.family, channel: channel, observerTokenFile: observer)
    guard let principal = list.first(where: { $0.id == channel.principalID }) else {
      return refuse("principal_unknown", "commline does not know principal \(channel.principalID)")
    }
    guard principal.enabled else {
      return refuse("principal_disabled", "principal \(channel.principalID) is disabled")
    }
    return FlipVerdict(refusal: nil, commlinePending: principal.pending)
  }

  private func refuse(_ code: String, _ message: String) -> FlipVerdict {
    FlipVerdict(refusal: FlipRefusal(code: code, message: message), commlinePending: nil)
  }

  /// Exactly 0600, a regular file (never a link), owned by the caller.
  private func tokenFileProblem(_ path: String) -> FlipRefusal? {
    var info = stat()
    guard lstat(path, &info) == 0 else {
      return FlipRefusal(
        code: "token_file_missing", message: "the token file of the agent does not exist")
    }
    guard info.st_mode & S_IFMT == S_IFREG, info.st_mode & 0o777 == 0o600, info.st_uid == callerID
    else {
      return FlipRefusal(
        code: "token_file_mode",
        message:
          "the token file of the agent must be a regular file of mode 0600 owned by the caller")
    }
    return nil
  }
}
