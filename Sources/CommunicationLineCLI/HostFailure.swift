import CommunicationLineInstall
import CommunicationLineSetup
import CommunicationLineWire

/// How a failed host command ends. A failure that the service caused ends with the code and the
/// status of what the service did; a failure of this machine stays `host_command_failed`.
enum HostFailure {
  /// `home` is the one the command was given, so that what it says to run next names it too.
  static func command(_ words: [String], _ error: any Error, home: String? = nil)
    -> CommandFailure
  {
    var failure = classified(words, error, home: home)
    if let grants = (error as? FamilyMigrationError)?.grants, !grants.isEmpty {
      failure.fields["grants"] = .array(
        grants.map { grant in
          .object([
            "id": .integer(grant.id), "principal_id": .string(grant.principalID),
            "revoked": .bool(grant.revoked),
          ])
        })
    }
    return failure
  }

  private static func classified(_ words: [String], _ error: any Error, home: String?)
    -> CommandFailure
  {
    let option = home.map { " " + ShellLine.of(["--home", $0]) } ?? ""
    let said = (error as? InstallError)?.message(naming: option) ?? "\(error)"
    let message = "\(words.joined(separator: " ")) failed: \(said)"
    guard let cause = serviceCause(of: error) else {
      return CommandFailure(.hostCommandFailed, message)
    }
    switch cause {
    case .refused(let code, _):
      // A code this version does not know is an answer it cannot use, not a refusal it can name.
      guard let known = WireErrorCode(rawValue: code) else {
        return CommandFailure(.invalidResponse, message)
      }
      return CommandFailure(wire: known, message)
    case .unreachable: return CommandFailure(.serviceUnreachable, message)
    case .pathTooLong: return CommandFailure(.socketPathTooLong, message)
    case .invalidReply: return CommandFailure(.invalidResponse, message)
    }
  }

  private static func serviceCause(of error: any Error) -> ServiceCause? {
    switch error {
    case let setup as AgentSetupError: return setup.serviceCause
    case let check as AgentCheckError: return check.serviceCause
    case let migration as FamilyMigrationError: return migration.serviceCause
    default: return nil
    }
  }
}
