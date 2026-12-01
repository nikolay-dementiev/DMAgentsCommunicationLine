/// Why a command line failed when the service did not name a code: the codes of the JSON error
/// document that belong to the command line. Each has exactly one exit status, and none is spelled
/// like a wire code. The spellings are a contract: scripts test them.
public enum CLIErrorCode: String, CaseIterable, Sendable {
  case usage
  /// `family migrate` refused its plan file.
  case planRefused = "plan_refused"
  case tokenInput = "token_input"
  case tokenFileNotCreated = "token_file_not_created"
  /// The credential was issued and its token could not be saved.
  case tokenNotSaved = "token_not_saved"
  case serviceUnreachable = "service_unreachable"
  /// The answer was not a response, or a credential answer carried no token.
  case invalidResponse = "invalid_response"
  case mailIDNotHonoured = "mail_id_not_honoured"
  case socketPathTooLong = "socket_path_too_long"
  case notInstalled = "not_installed"
  case hostCommandFailed = "host_command_failed"
  case commlineFailed = "commline_failed"

  public var exitStatus: CommandExitStatus {
    switch self {
    case .usage, .planRefused: return .usage
    case .tokenInput: return .tokenInput
    case .serviceUnreachable: return .unreachable
    case .invalidResponse, .mailIDNotHonoured: return .protocolError
    case .notInstalled: return .notInstalled
    case .tokenFileNotCreated, .tokenNotSaved, .socketPathTooLong, .hostCommandFailed,
      .commlineFailed:
      return .failure
    }
  }
}
