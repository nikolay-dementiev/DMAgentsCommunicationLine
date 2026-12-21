import AgentMailDomain
import AgentMailShared
import Foundation

/// The master entry of a commline agent. The owner made its principal and token file with
/// `commline agent add`; the kit holds no owner token, changes no store and only looks.
enum CommlineAgentRequest {
  static func make(
    _ name: String, family: String, options: KitArguments, master: MasterFile
  ) throws -> AddAgentTool.Request {
    guard let principal = options.values["--principal"],
      let tokenFile = options.values["--token-file"]
    else { throw KitUsage("a commline agent needs --principal and --token-file") }
    let installed = options.home.map { "\($0)/Library/Application Support/commline" }
    guard
      let binary = options.values["--binary"] ?? installed.map({ "\($0)/bin/commline" }),
      let store = options.values["--store"] ?? installed.map({ "\($0)/store" })
    else { throw KitUsage("give --binary and --store, or set HOME") }
    do {
      try FileTrust.check(
        path: binary, kind: .regularFile, label: "the commline program", callerID: getuid(),
        follow: true, rootMayOwn: true, mustExecute: true)
    } catch {
      throw KitFailure(code: "binary_untrusted", message: "\(error)")
    }
    if let problem = TokenFile.problem(tokenFile, callerID: getuid()) {
      throw KitFailure(code: problem.code, message: problem.message)
    }

    var notes: [String] = []
    let observer =
      options.values["--observer-token-file"] ?? master.families[family]?.observerTokenFile
    if observer == nil {
      notes.append("commline was not asked about \(principal): not checked, no observer token file")
    }
    return AddAgentTool.Request(
      mode: .commline,
      fields: [
        "family": family, "mode": "commline",
        "state_dir": try AddAgentTool.stateDir(of: name, options: options),
        "commline": [
          "binary": binary, "store": store, "principal_id": principal, "token_file": tokenFile,
        ],
      ], notes: notes)
  }

  /// Asks commline about the principal. It runs the named program, so only after the person agreed.
  static func look(
    for fields: [String: Any], family: String, observer: String, options: KitArguments,
    dependencies: KitDependencies
  ) async throws {
    guard let values = fields["commline"] as? [String: String], let binary = values["binary"],
      let store = values["store"], let principal = values["principal_id"],
      let tokenFile = values["token_file"]
    else { throw KitFailure(code: "agent_invalid", message: "no commline channel to look at") }
    let channel = AgentSettings.CommlineChannel(
      binary: binary, store: store, principalID: principal, tokenFile: tokenFile)
    let directory = dependencies.commlineDirectory(
      timeout: .seconds(options.channelTimeoutSeconds))
    let list: [PrincipalInfo]
    do {
      list = try await directory.principals(
        family: family, channel: channel, observerTokenFile: observer)
    } catch {
      throw KitFailure(code: "commline_unreadable", message: "\(error)")
    }
    guard let found = list.first(where: { $0.id == channel.principalID }) else {
      throw KitFailure(
        code: "principal_unknown",
        message: "commline knows no principal \(channel.principalID) in family \(family)")
    }
    guard found.enabled else {
      throw KitFailure(
        code: "principal_disabled", message: "principal \(channel.principalID) is disabled")
    }
  }
}
