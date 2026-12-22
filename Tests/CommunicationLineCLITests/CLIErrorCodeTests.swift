import CommunicationLineCLI
import CommunicationLineWire
import Testing

/// The codes a `--json` failure carries when the service did not name one. Scripts test them.
struct CLIErrorCodeTests {
  private static let contract: [(code: String, status: CommandExitStatus)] = [
    ("usage", .usage), ("plan_refused", .usage), ("answers_refused", .answersRefused),
    ("plan_checks_failed", .planChecksFailed), ("apply_refused", .applyRefused),
    ("apply_incomplete", .applyIncomplete), ("undo_refused", .applyRefused),
    ("undo_incomplete", .applyIncomplete), ("token_input", .tokenInput),
    ("token_file_not_created", .failure), ("token_not_saved", .failure),
    ("service_unreachable", .unreachable), ("invalid_response", .protocolError),
    ("mail_id_not_honoured", .protocolError), ("socket_path_too_long", .failure),
    ("not_installed", .notInstalled), ("host_command_failed", .failure),
    ("commline_failed", .failure),
  ]

  @Test func test_everyCode_hasItsSpellingAndStatus() {
    #expect(
      CLIErrorCode.allCases.map(\.rawValue) == Self.contract.map(\.code),
      "the codes, none missing and none added")
    for (code, status) in Self.contract {
      #expect(CLIErrorCode(rawValue: code)?.exitStatus == status, "\(code): exit status")
    }
  }

  @Test func test_noCode_isSpelledLikeAWireCode() {
    let shared = Set(WireErrorCode.allCases.map(\.rawValue))
      .intersection(CLIErrorCode.allCases.map(\.rawValue))

    #expect(shared.isEmpty, "a code names the command line or the service, never both: \(shared)")
  }
}
